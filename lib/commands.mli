type 'a reply = ('a, Error.t) result

val ping : ?message:string -> Client.t -> string reply

include module type of Client_list.Types

val client_list :
  ?filter:client_list_filter -> Client.t -> client_info list reply
(** Returns one record per matching connection, in server order. Field names
    follow {{:https://redis.io/docs/latest/commands/client-list/}CLIENT LIST},
    with hyphens replaced by underscores. Fields introduced in Redis 6.0 or
    later are [None] when absent. A present empty string is preserved.
    In cluster mode this queries the seed node. Redis validates the ID list. *)

val get : Client.t -> string -> string option reply

val set : Client.t -> string -> string -> unit reply

val incr : Client.t -> string -> int64 reply

val del : Client.t -> string list -> int64 reply

val expire : Client.t -> string -> seconds:int -> bool reply

val pexpire : Client.t -> string -> milliseconds:int -> bool reply

type ttl = Expiry of int | No_expiry | No_key

val ttl : Client.t -> string -> ttl reply

val llen : Client.t -> string -> int64 reply

val lpush : Client.t -> string -> string list -> int64 reply

val rpush : Client.t -> string -> string list -> int64 reply

val lpop : Client.t -> string -> string option reply

val rpop : Client.t -> string -> string option reply

val lpop_count : Client.t -> string -> count:int -> string list option reply

val rpop_count : Client.t -> string -> count:int -> string list option reply

val blpop :
  Client.t -> string list -> timeout:float -> (string * string) option reply

val brpop :
  Client.t -> string list -> timeout:float -> (string * string) option reply
(** Blocking pops return the key and element, or [None] on Redis timeout.
    [timeout] is in seconds. Zero waits indefinitely. The client rejects
    negative timeouts before Redis can round them up to zero. Multi-key
    commands in cluster mode require all keys to hash to one slot. *)
