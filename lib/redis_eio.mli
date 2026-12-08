(** A binary-safe, pooled RESP3 client. *)

module Error = Error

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

type client_info =
  { id: int64
  ; addr: string
  ; fd: int64
  ; name: string
  ; age: int64
  ; idle: int64
  ; flags: string
  ; db: int64
  ; sub: int64
  ; psub: int64
  ; multi: int64
  ; qbuf: int64
  ; qbuf_free: int64
  ; obl: int64
  ; oll: int64
  ; omem: int64
  ; events: string
  ; cmd: string
  ; user: string option
  ; argv_mem: int64 option
  ; tot_mem: int64 option
  ; laddr: string option
  ; redir: int64 option
  ; resp: int64 option
  ; multi_mem: int64 option
  ; rbs: int64 option
  ; rbp: int64 option
  ; ssub: int64 option
  ; lib_name: string option
  ; lib_ver: string option
  ; watch: int64 option
  ; io_thread: int64 option
  ; tot_net_in: int64 option
  ; tot_net_out: int64 option
  ; tot_cmds: int64 option
  ; read_events: int64 option
  ; parse_batch_cmd_sum: int64 option
  ; parse_batch_cnt: int64 option }

val client_list : ?filter:client_list_filter -> t -> client_info list reply
(** Returns one record per matching connection, in server order. Field names
    follow {{:https://redis.io/docs/latest/commands/client-list/}CLIENT LIST},
    with hyphens replaced by underscores. Fields introduced in Redis 6.0 or
    later are [None] when absent. A present empty string is preserved.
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
