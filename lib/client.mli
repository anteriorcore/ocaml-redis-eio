type t = Standalone of Endpoint.t | Clustered of Cluster.t

val disconnect : t -> unit
(** [disconnect client] closes the client's sockets on every node and interrupts
    pending requests, including those waiting for a pooled connection. Subsequent
    attempts to use a connection return [Error.Connection _]. Repeated calls are
    safe. A [Standalone] handle built from {!node_of_key} shares the original
    client's lifetime. *)

val node_of_key : t -> string -> (Endpoint.t, Error.t) result
