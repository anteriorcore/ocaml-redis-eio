val parse : string -> (bool * Address.t, Error.t) result
(** [parse url] returns whether to use TLS and the server address. *)
