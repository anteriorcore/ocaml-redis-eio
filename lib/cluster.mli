open Redis_eio_private

type t

val create : Endpoint.factory -> Address.t -> (t, Error.t) result
(** Discover primary nodes using CLUSTER SLOTS on the seed connection. *)

val execute : t -> keys:string list -> string list -> (Resp.t, Error.t) result
(** Route a command using the keys in the order they appear in the command. *)

val node_of_key : t -> string -> (Endpoint.t, Error.t) result

val disconnect : t -> unit
