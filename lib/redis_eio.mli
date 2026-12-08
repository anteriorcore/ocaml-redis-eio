(** A binary-safe, pooled RESP3 client. *)

module Error : sig
  type t =
    | Invalid_url of string
    | Invalid_argument of string
    | Connection of string
    | Tls of string
    | Protocol of string
    | Server of {code: string; message: string}
    | Cross_slot
    | Too_many_redirects of int

  val to_string : t -> string
end

type t

type mode = Direct | Cluster

type 'a reply = ('a, Error.t) result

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

val ping : ?message:string -> t -> string reply

type client_type = Normal | Master | Replica | Pubsub

type client_list_filter = Type of client_type | Ids of int64 list

val client_list : ?filter:client_list_filter -> t -> string reply
(** Returns the server's text listing, with one line per matching connection.
    In cluster mode this queries the seed node. Redis validates the ID list. *)

val get : t -> string -> string option reply

val set : t -> string -> string -> unit reply

val incr : t -> string -> int64 reply

val del : t -> string list -> int64 reply

val expire : t -> string -> seconds:int -> bool reply

val pexpire : t -> string -> milliseconds:int -> bool reply

val llen : t -> string -> int64 reply

val lpush : t -> string -> string list -> int64 reply

val rpush : t -> string -> string list -> int64 reply

val lpop : t -> string -> string option reply

val rpop : t -> string -> string option reply

val lpop_count : t -> string -> count:int -> string list option reply

val rpop_count : t -> string -> count:int -> string list option reply

val blpop : t -> string list -> timeout:float -> (string * string) option reply

val brpop : t -> string list -> timeout:float -> (string * string) option reply
(** Blocking pops return the key and element, or [None] on Redis timeout.
    [timeout] is in seconds. Zero waits indefinitely. The client rejects
    negative timeouts before Redis can round them up to zero. Multi-key
    commands in cluster mode require all keys to hash to one slot. *)
