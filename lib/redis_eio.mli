(** A binary-safe, pooled RESP3 client. *)

module Error = Error

include module type of Client

include module type of Commands

type mode = Direct | Cluster

val create :
     sw:Eio.Switch.t
  -> net:_ Eio.Net.t
  -> mode:mode
  -> ?pool_size:int
  -> ?authenticator:X509.Authenticator.t
  -> string
  -> t reply
(** [create ~sw ~net ~mode url] accepts redis:// and rediss:// URLs.
    [pool_size] bounds the number of connections to each node. Direct mode
    opens connections on demand. Cluster mode also discovers slots at creation.
    Call [create] in the domain that owns [sw]. The sockets close when [sw]
    finishes or when {!disconnect} is called. TLS uses the system trust store
    by default. Eio fiber cancellation propagates to the calling scope. *)

val with_client :
     net:_ Eio.Net.t
  -> mode:mode
  -> ?pool_size:int
  -> ?authenticator:X509.Authenticator.t
  -> string
  -> (t -> 'a reply)
  -> 'a reply
(** [with_client ~net ~mode url f] creates a client as in {!create} and returns
    the reply from [f client]. If creation fails, it returns the error without
    calling [f]. Use the client only within [f]. Its switch closes the sockets
    when [f] returns or raises. *)
