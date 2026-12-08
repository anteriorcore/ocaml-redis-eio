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
    [sw] owns the sockets and must outlive all calls. TLS uses the system trust
    store by default. Eio fiber cancellation propagates to the calling scope. *)
