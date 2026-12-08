(** RESP3 values returned by Redis. Attributes and out-of-band push messages
    are consumed while waiting for the application's reply. *)
type t =
  | Simple of string
  | Blob of string
  | Integer of int64
  | Null
  | Server_error of string
  | Array of t list
  | Map of (t * t) list
  | Set of t list
  | Boolean of bool
  | Double of float
  | Big_number of string
  | Verbatim of string * string

val int64_of_decimal : string -> int64 option

val encode : string list -> string
(** Encode the command and its arguments as an array of byte strings. *)

val read_reply : Eio.Buf_read.t -> (t, string) result
(** Consume one complete command reply. A framing error invalidates the
    stream. EOF, transport exceptions, and Eio cancellation propagate to the
    owner of the connection. The reader should buffer at least 32 KiB. *)
