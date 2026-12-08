module Error = Error
include Client
include Commands

type mode = Direct | Cluster

let ( let* ) = Result.bind

let create ~sw ~net ~mode ?pool_size ?authenticator url =
  let* transport = Transport.create ~sw ~net ?pool_size ?authenticator url in
  match mode with
  | Direct ->
      Ok (Standalone transport)
  | Cluster ->
      let* cluster = Cluster.create transport in
      Ok (Clustered cluster)
