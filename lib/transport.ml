type endpoint = {host: string; port: int}

type flow = [Eio.Flow.two_way_ty | Eio.Resource.close_ty] Eio.Resource.t

type connection = {flow: flow; reader: Eio.Buf_read.t}

type t =
  { seed: endpoint
  ; connect: endpoint -> (connection, Error.t) result
  ; pool_size: int
  ; pools: (endpoint, connection option ref Eio.Pool.t) Hashtbl.t
  ; mutex: Eio.Mutex.t }

let seed t = t.seed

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

let suffix s pos = String.sub s pos (String.length s - pos)

let parse_port text =
  let decimal =
    String.for_all (function '0' .. '9' -> true | _ -> false) text
  in
  match int_of_string_opt text with
  | Some n when decimal && n > 0 && n <= 65535 ->
      Ok n
  | _ ->
      invalid_url "expected a decimal TCP port between 1 and 65535"

let dns_name host = Result.bind (Domain_name.of_string host) Domain_name.host

let parse_authority authority =
  if String.starts_with ~prefix:"[" authority then
    match String.index_opt authority ']' with
    | None ->
        invalid_url "unterminated IPv6 address"
    | Some i ->
        let host = String.sub authority 1 (i - 1) in
        let rest = suffix authority (i + 1) in
        if Result.is_error (Ipaddr.V6.of_string host) then
          invalid_url "invalid IPv6 address"
        else
          let* port =
            if rest = "" then Ok 6379
            else if rest.[0] = ':' then parse_port (suffix rest 1)
            else invalid_url "expected a port after the IPv6 address"
          in
          Ok {host; port}
  else
    let* host, port =
      match String.index_opt authority ':' with
      | None ->
          Ok (authority, 6379)
      | Some i ->
          let* port = parse_port (suffix authority (i + 1)) in
          Ok (String.sub authority 0 i, port)
    in
    if
      host = "" || host = "."
      || Result.is_error (Ipaddr.V4.of_string host)
         && Result.is_error (dns_name host)
    then invalid_url "expected a DNS hostname or an IP address"
    else Ok {host; port}

let parse_url url =
  let* tls, authority =
    if String.starts_with ~prefix:"redis://" url then Ok (false, suffix url 8)
    else if String.starts_with ~prefix:"rediss://" url then
      Ok (true, suffix url 9)
    else invalid_url "expected a redis:// or rediss:// URL"
  in
  let authority =
    if String.ends_with ~suffix:"/" authority then
      String.sub authority 0 (String.length authority - 1)
    else authority
  in
  let* endpoint = parse_authority authority in
  Ok (tls, endpoint)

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

let open_tcp ~sw ~net endpoint =
  let addresses =
    Eio.Net.getaddrinfo_stream
      ~service:(string_of_int endpoint.port)
      net endpoint.host
  in
  let rec connect = function
    | [] ->
        Error (Error.Connection ("no TCP address for " ^ endpoint.host))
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

let open_connection ~sw ~net tls endpoint =
  let* socket = open_tcp ~sw ~net endpoint in
  let keep = ref false in
  Fun.protect
    ~finally:(fun () -> if not !keep then Eio.Resource.close socket)
    (fun () ->
      let* flow =
        match tls with
        | None ->
            Ok (socket :> flow)
        | Some config ->
            secure_flow config endpoint.host socket
      in
      let reader = Eio.Buf_read.of_flow ~max_size:65536 flow in
      let* conn = hello {flow; reader} in
      keep := true ;
      Ok conn )

let create ~sw ~net ?(pool_size = 8) ?authenticator url =
  if pool_size <= 0 then
    Error (Error.Invalid_argument "pool_size must be positive")
  else
    let* tls, seed = parse_url url in
    let* config =
      if tls then Result.map Option.some (tls_config authenticator) else Ok None
    in
    Ok
      { seed
      ; connect= open_connection ~sw ~net config
      ; pool_size
      ; pools= Hashtbl.create 4
      ; mutex= Eio.Mutex.create () }

let pool_for t node =
  Eio.Mutex.use_rw ~protect:true t.mutex (fun () ->
      match Hashtbl.find_opt t.pools node with
      | Some pool ->
          pool
      | None ->
          let pool = Eio.Pool.create t.pool_size (fun () -> ref None) in
          Hashtbl.add t.pools node pool ;
          pool )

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

let execute t node ?(asking = false) args =
  guard network_error (fun () ->
      Eio.Pool.use (pool_for t node) (fun slot ->
          let* conn =
            match !slot with Some c -> Ok c | None -> t.connect node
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
