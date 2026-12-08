module Error = Error
include Client
include Commands

type mode = Direct | Cluster

let ( let* ) = Result.bind

let create ~sw ~net ~mode ?pool_size ?authenticator url =
  let* config, address =
    Endpoint.config_of_url ~sw ~net ?pool_size ?authenticator url
  in
  match mode with
  | Direct ->
      Ok (Standalone (Endpoint.create config address))
  | Cluster ->
      let* cluster = Cluster.create config address in
      Ok (Clustered cluster)

let with_client ~net ~mode ?pool_size ?authenticator url f =
  Eio.Switch.run ~name:"redis-eio" (fun sw ->
      let* client = create ~sw ~net ~mode ?pool_size ?authenticator url in
      f client )
