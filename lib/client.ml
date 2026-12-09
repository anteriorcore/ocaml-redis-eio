type t = Standalone of Endpoint.t | Clustered of Cluster.t

let disconnect = function
  | Standalone t ->
      Endpoint.disconnect t
  | Clustered t ->
      Cluster.disconnect t

let node_of_key c key =
  match c with Standalone x -> Ok x | Clustered c -> Cluster.node_of_key c key
