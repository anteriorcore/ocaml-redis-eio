type address = {host: string; port: int}

type flow = [Eio.Flow.two_way_ty | Eio.Resource.close_ty] Eio.Resource.t

type connection = {flow: flow; reader: Eio.Buf_read.t}

type config =
  {connect_to: address -> (connection, Error.t) result; pool_size: int}

type t =
  { address: address
  ; connect: unit -> (connection, Error.t) result
  ; pool: connection option ref Eio.Pool.t }

let address t = t.address

let ( let* ) = Result.bind

let network_error exn = Error.Connection (Printexc.to_string exn)

let tls_error exn = Error.Tls (Printexc.to_string exn)

(* Eio cancellation must unwind the lease before reaching the enclosing switch. *)
let guard classify f =
  try f () with
  | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn
    ->
      raise exn
  | (Tls_eio.Tls_alert _ | Tls_eio.Tls_failure _) as exn ->
      Error (tls_error exn)
  | exn ->
      Error (classify exn)

let invalid_url reason = Error (Error.Invalid_url reason)

let dns_name host = Result.bind (Domain_name.of_string host) Domain_name.host

let parse_url url =
  let* uri =
    try Ok (Uri.of_string url) with Failure _ -> invalid_url "invalid URI"
  in
  let* tls =
    match Uri.scheme uri with
    | Some "redis" ->
        Ok false
    | Some "rediss" ->
        Ok true
    | _ ->
        invalid_url "expected a redis:// or rediss:// URL"
  in
  let host = Uri.host_with_default ~default:"" uri in
  let port = Option.value (Uri.port uri) ~default:6379 in
  if host = "" then invalid_url "expected a hostname"
  else if port < 1 || port > 65535 then
    invalid_url "expected a TCP port between 1 and 65535"
  else if
    Uri.userinfo uri <> None
    || Uri.verbatim_query uri <> None
    || Uri.fragment uri <> None
    || not (List.mem (Uri.path uri) [""; "/"])
  then invalid_url "expected only a hostname and optional port"
  else Ok (tls, {host; port})

let%test "redis://localhost" =
  parse_url "redis://localhost" = Ok (false, {host= "localhost"; port= 6379})

let%test "redis://localhost:" =
  parse_url "redis://localhost:" = Ok (false, {host= "localhost"; port= 6379})

let%test "redis://127.0.0.1:1234" =
  parse_url "redis://127.0.0.1:1234"
  = Ok (false, {host= "127.0.0.1"; port= 1234})

let%test "rediss://[2001:db8::1]:65535/" =
  parse_url "rediss://[2001:db8::1]:65535/"
  = Ok (true, {host= "2001:db8::1"; port= 65535})

let%test "http://localhost" =
  match parse_url "http://localhost" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://" =
  match parse_url "redis://" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://localhost:0" =
  match parse_url "redis://localhost:0" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://localhost:65536" =
  match parse_url "redis://localhost:65536" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://host/db" =
  match parse_url "redis://host/db" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://user@host" =
  match parse_url "redis://user@host" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://host?db=1" =
  match parse_url "redis://host?db=1" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let%test "redis://host#fragment" =
  match parse_url "redis://host#fragment" with
  | Error (Error.Invalid_url _) ->
      true
  | _ ->
      false

let tls_config authenticator =
  guard tls_error (fun () ->
      ( try ignore (Mirage_crypto_rng.default_generator ())
        with Mirage_crypto_rng.No_default_generator ->
          Mirage_crypto_rng_unix.use_default () ) ;
      let tls_result r = Result.map_error (fun (`Msg msg) -> Error.Tls msg) r in
      let* authenticator =
        match authenticator with
        | Some a ->
            Ok a
        | None ->
            tls_result (Ca_certs.authenticator ())
      in
      tls_result (Tls.Config.client ~authenticator ()) )

let open_tcp ~sw ~net address =
  let addresses =
    Eio.Net.getaddrinfo_stream
      ~service:(string_of_int address.port)
      net address.host
  in
  let rec connect = function
    | [] ->
        Error (Error.Connection ("no TCP address for " ^ address.host))
    | addr :: rest -> (
      match
        guard network_error (fun () -> Ok (Eio.Net.connect ~sw net addr))
      with
      | Error _ when rest <> [] ->
          connect rest
      | result ->
          result )
  in
  connect addresses

let secure_flow config host socket =
  guard tls_error (fun () ->
      match Ipaddr.of_string host with
      | Ok ip ->
          Ok (Tls_eio.client_of_flow config ~ip socket :> flow)
      | Error _ -> (
        match dns_name host with
        | Ok host ->
            Ok (Tls_eio.client_of_flow config ~host socket :> flow)
        | Error (`Msg msg) ->
            Error (Error.Tls msg) ) )

let exchange conn args =
  Eio.Flow.copy_string (Resp.encode args) conn.flow ;
  match Resp.read_reply conn.reader with
  | Ok (Resp.Server_error raw) ->
      Error (Error.server raw)
  | Ok reply ->
      Ok reply
  | Error msg ->
      Error (Error.Protocol msg)

let hello conn =
  let* reply = exchange conn ["HELLO"; "3"] in
  match reply with
  | Resp.Map fields
    when List.exists
           (function
             | (Resp.Simple "proto" | Resp.Blob "proto"), Resp.Integer 3L ->
                 true
             | _ ->
                 false )
           fields ->
      Ok conn
  | _ ->
      Error (Error.Protocol "HELLO 3 did not confirm RESP3")

let open_connection ~sw ~net tls address =
  let* socket = open_tcp ~sw ~net address in
  let keep = ref false in
  Fun.protect
    ~finally:(fun () -> if not !keep then Eio.Resource.close socket)
    (fun () ->
      let* flow =
        match tls with
        | None ->
            Ok (socket :> flow)
        | Some config ->
            secure_flow config address.host socket
      in
      let reader = Eio.Buf_read.of_flow ~max_size:65536 flow in
      let* conn = hello {flow; reader} in
      keep := true ;
      Ok conn )

let config_of_url ~sw ~net ?(pool_size = 8) ?authenticator url =
  if pool_size <= 0 then
    Error (Error.Invalid_argument "pool_size must be positive")
  else
    let* tls, address = parse_url url in
    let* config =
      if tls then Result.map Option.some (tls_config authenticator) else Ok None
    in
    Ok ({connect_to= open_connection ~sw ~net config; pool_size}, address)

let create config address =
  { address
  ; connect= (fun () -> config.connect_to address)
  ; pool= Eio.Pool.create config.pool_size (fun () -> ref None) }

let send conn ~asking args =
  let* () =
    if asking then
      let* ack = exchange conn ["ASKING"] in
      match ack with
      | Resp.Simple "OK" ->
          Ok ()
      | _ ->
          Error (Error.Protocol "expected OK from ASKING")
    else Ok ()
  in
  exchange conn args

let execute t ?(asking = false) args =
  guard network_error (fun () ->
      Eio.Pool.use t.pool (fun slot ->
          let* conn =
            match !slot with Some c -> Ok c | None -> t.connect ()
          in
          (* A partially written request or unread response makes reuse unsafe.
             Restore the socket only after consuming a complete command reply. *)
          slot := None ;
          Fun.protect
            ~finally:(fun () ->
              if Option.is_none !slot then Eio.Resource.close conn.flow )
            (fun () ->
              let result = send conn ~asking args in
              ( match result with
              | Ok _ | Error (Error.Server _) ->
                  slot := Some conn
              | Error _ ->
                  () ) ;
              result ) ) )
