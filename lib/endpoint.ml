open Redis_eio_private

type flow = [Eio.Flow.two_way_ty | Eio.Resource.close_ty] Eio.Resource.t

type connection = {flow: flow; reader: Eio.Buf_read.t}

type lifetime = {closing: unit Eio.Promise.t; disconnect: unit -> unit}

type factory =
  { connect_to: Address.t -> (connection, Error.t) result
  ; pool_size: int
  ; lifetime: lifetime }

type t =
  { address: Address.t
  ; pool: (connection, Error.t) Result_pool.t
  ; lifetime: lifetime }

let address t = t.address

let disconnect t = t.lifetime.disconnect ()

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

let dns_name host = Result.bind (Domain_name.of_string host) Domain_name.host

let tls_config authenticator =
  guard tls_error
  @@ fun () ->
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
  tls_result (Tls.Config.client ~authenticator ())

let open_tcp ~sw ~net address =
  let addresses =
    Eio.Net.getaddrinfo_stream
      ~service:(string_of_int address.Address.port)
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
  guard tls_error
  @@ fun () ->
  match Ipaddr.of_string host with
  | Ok ip ->
      Ok (Tls_eio.client_of_flow config ~ip socket :> flow)
  | Error _ -> (
    match dns_name host with
    | Ok host ->
        Ok (Tls_eio.client_of_flow config ~host socket :> flow)
    | Error (`Msg msg) ->
        Error (Error.Tls msg) )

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

(* All endpoints of a client share this socket switch. The daemon releases it
   on disconnect or when the caller's switch finishes. *)
let connection_scope ~sw =
  let ready, set_ready = Eio.Promise.create () in
  let closing, request_close = Eio.Promise.create () in
  let closed, set_closed = Eio.Promise.create () in
  Eio.Switch.check sw ;
  Eio.Fiber.fork_daemon ~sw (fun () ->
      Fun.protect
        ~finally:(fun () ->
          ignore (Eio.Promise.try_resolve request_close ()) ;
          Eio.Promise.resolve set_closed () )
        (fun () ->
          Eio.Switch.run ~name:"redis connections" (fun sockets ->
              Eio.Promise.resolve set_ready sockets ;
              Eio.Promise.await closing ) ) ;
      `Stop_daemon ) ;
  let disconnect () =
    ignore (Eio.Promise.try_resolve request_close ()) ;
    Eio.Cancel.protect (fun () -> Eio.Promise.await closed)
  in
  (Eio.Promise.await ready, {closing; disconnect})

let make_factory ~sw ~net ~pool_size ~authenticator ~tls =
  let* config =
    if tls then Result.map Option.some (tls_config authenticator) else Ok None
  in
  let sw, lifetime = connection_scope ~sw in
  Ok {connect_to= open_connection ~sw ~net config; pool_size; lifetime}

let create factory address =
  { address
  ; lifetime= factory.lifetime
  ; pool=
      Result_pool.create
        ~dispose:(fun c -> Eio.Resource.close c.flow)
        factory.pool_size
        (fun () -> factory.connect_to address) }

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

let reuse = function Ok _ | Error (Error.Server _) -> true | Error _ -> false

let execute t ?(asking = false) args =
  let disconnected = Error (Error.Connection "client is disconnected") in
  if Eio.Promise.is_resolved t.lifetime.closing then disconnected
  else
    Eio.Fiber.first
      (fun () ->
        guard network_error
        @@ fun () ->
        Result_pool.use t.pool
        @@ fun conn ->
        let result = send conn ~asking args in
        (reuse result, result) )
      (fun () ->
        Eio.Promise.await t.lifetime.closing ;
        disconnected )
