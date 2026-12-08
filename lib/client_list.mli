open Redis_eio_private

module Types : sig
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
end

val run :
     ?filter:Types.client_list_filter
  -> (string list -> (Resp.t, Error.t) result)
  -> (Types.client_info list, Error.t) result
