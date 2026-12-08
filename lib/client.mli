type t = Standalone of Endpoint.t | Clustered of Cluster.t

val node_of_key : t -> string -> (Endpoint.t, Error.t) result
