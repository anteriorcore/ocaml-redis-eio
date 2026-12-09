module Error = Error
include Client
include Commands

type mode = Direct | Cluster

let ( let* ) = Result.bind

let create ~sw ~net ~mode ?(pool_size = 8) ?authenticator url =
  if pool_size <= 0 then
    Error (Error.Invalid_argument "pool_size must be positive")
  else
    let* tls, address = Redis_url.parse url in
    let* factory =
      Endpoint.make_factory ~sw ~net ~pool_size ~authenticator ~tls
    in
    match mode with
    | Direct ->
        Ok (Standalone (Endpoint.create factory address))
    | Cluster ->
        let* cluster = Cluster.create factory address in
        Ok (Clustered cluster)

let with_client ~net ~mode ?pool_size ?authenticator url f =
  Eio.Switch.run ~name:"redis-eio" (fun sw ->
      let* client = create ~sw ~net ~mode ?pool_size ?authenticator url in
      f client )
