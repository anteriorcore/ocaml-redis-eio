type t =
  | Invalid_url of string
  | Invalid_argument of string
  | Connection of string
  | Tls of string
  | Protocol of string
  | Server of {code: string; message: string}
  | Slot_not_covered of string
  | Cross_slot
  | Too_many_redirects of int

val server : string -> t
(** Split a Redis error reply at the first space into its code and message.
    A reply containing only a code has an empty message. *)

val to_string : t -> string
(** Return a human-readable description of the error. *)
