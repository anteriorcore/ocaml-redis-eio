(** Like {!Eio.Pool} but focussed on [result] types and with a post-use check *)

type ('a, 'e) t

val create :
  ?dispose:('a -> unit) -> int -> (unit -> ('a, 'e) result) -> ('a, 'e) t

val use : ('a, 'e) t -> ('a -> bool * ('b, 'e) result) -> ('b, 'e) result
(** Use callback is expected to return the same error as constructor *)
