type t

val create : Transport.t -> (t, Error.t) result
(** Discover primary nodes using CLUSTER SLOTS on the seed connection. *)

val execute : t -> keys:string list -> string list -> (Resp.t, Error.t) result
(** Route a command using the keys in the order they appear in the command. *)
