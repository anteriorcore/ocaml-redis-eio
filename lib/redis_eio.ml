module Error = Error

type mode = Direct | Cluster

type t = Standalone of Transport.t | Clustered of Cluster.t

type 'a reply = ('a, Error.t) result

let ( let* ) = Result.bind

let create ~sw ~net ~mode ?pool_size ?authenticator url =
  let* transport = Transport.create ~sw ~net ?pool_size ?authenticator url in
  match mode with
  | Direct ->
      Ok (Standalone transport)
  | Cluster ->
      let* cluster = Cluster.create transport in
      Ok (Clustered cluster)

let command client ~keys args =
  match client with
  | Standalone t ->
      Transport.execute t (Transport.seed t) args
  | Clustered t ->
      Cluster.execute t ~keys args

let unexpected command expected =
  Error (Error.Protocol (command ^ " expected " ^ expected))

let integer client ~keys name args =
  let* reply = command client ~keys (name :: args) in
  match reply with Resp.Integer n -> Ok n | _ -> unexpected name "an integer"

let ping ?message client =
  let* reply = command client ~keys:[] ("PING" :: Option.to_list message) in
  match (message, reply) with
  | None, Resp.Simple "PONG" ->
      Ok "PONG"
  | Some _, Resp.Blob s ->
      Ok s
  | _ ->
      unexpected "PING" "PONG or the echoed message"

let set client key value =
  let* reply = command client ~keys:[key] ["SET"; key; value] in
  match reply with Resp.Simple "OK" -> Ok () | _ -> unexpected "SET" "OK"

let optional_string name client key =
  let* reply = command client ~keys:[key] [name; key] in
  match reply with
  | Resp.Null ->
      Ok None
  | Resp.Blob s ->
      Ok (Some s)
  | _ ->
      unexpected name "a blob string or null"

let get = optional_string "GET"

let lpop = optional_string "LPOP"

let rpop = optional_string "RPOP"

let incr client key = integer client ~keys:[key] "INCR" [key]

let llen client key = integer client ~keys:[key] "LLEN" [key]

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

let parse_client_list listing =
  let exception Invalid_listing of string in
  let invalid message = raise (Invalid_listing message) in
  let parse_line line =
    let fields = Hashtbl.create 40 in
    let add token =
      if token <> "" then
        match String.index_opt token '=' with
        | None | Some 0 ->
            invalid "expected a key=value field"
        | Some i ->
            let key = String.sub token 0 i in
            let value =
              String.sub token (i + 1) (String.length token - i - 1)
            in
            Hashtbl.replace fields key value
    in
    String.split_on_char ' ' line |> List.iter add ;
    let optional = Hashtbl.find_opt fields in
    let required key =
      match optional key with
      | Some value ->
          value
      | None ->
          invalid ("missing field " ^ key)
    in
    let number key value =
      match Resp.int64_of_decimal value with
      | Some n ->
          n
      | None ->
          invalid ("invalid integer in field " ^ key)
    in
    let int64 key = number key (required key) in
    let optional_int64 key = Option.map (number key) (optional key) in
    (* Redis 8.8 emits avg-pipeline-len-* for the documented parse-batch-* counters. *)
    let batch_counter key wire_key =
      match optional_int64 key with
      | Some _ as value ->
          value
      | None ->
          optional_int64 wire_key
    in
    { id= int64 "id"
    ; addr= required "addr"
    ; fd= int64 "fd"
    ; name= required "name"
    ; age= int64 "age"
    ; idle= int64 "idle"
    ; flags= required "flags"
    ; db= int64 "db"
    ; sub= int64 "sub"
    ; psub= int64 "psub"
    ; multi= int64 "multi"
    ; qbuf= int64 "qbuf"
    ; qbuf_free= int64 "qbuf-free"
    ; obl= int64 "obl"
    ; oll= int64 "oll"
    ; omem= int64 "omem"
    ; events= required "events"
    ; cmd= required "cmd"
    ; user= optional "user"
    ; argv_mem= optional_int64 "argv-mem"
    ; tot_mem= optional_int64 "tot-mem"
    ; laddr= optional "laddr"
    ; redir= optional_int64 "redir"
    ; resp= optional_int64 "resp"
    ; multi_mem= optional_int64 "multi-mem"
    ; rbs= optional_int64 "rbs"
    ; rbp= optional_int64 "rbp"
    ; ssub= optional_int64 "ssub"
    ; lib_name= optional "lib-name"
    ; lib_ver= optional "lib-ver"
    ; watch= optional_int64 "watch"
    ; io_thread= optional_int64 "io-thread"
    ; tot_net_in= optional_int64 "tot-net-in"
    ; tot_net_out= optional_int64 "tot-net-out"
    ; tot_cmds= optional_int64 "tot-cmds"
    ; read_events= optional_int64 "read-events"
    ; parse_batch_cmd_sum=
        batch_counter "parse-batch-cmd-sum" "avg-pipeline-len-sum"
    ; parse_batch_cnt= batch_counter "parse-batch-cnt" "avg-pipeline-len-cnt" }
  in
  try
    Ok
      ( String.split_on_char '\n' listing
      |> List.filter_map (fun line ->
          let line = String.trim line in
          if line = "" then None else Some (parse_line line) ) )
  with Invalid_listing message ->
    Error (Error.Protocol ("CLIENT LIST: " ^ message))

let client_list ?filter client =
  let args =
    match filter with
    | None ->
        []
    | Some (Type kind) ->
        let name =
          match kind with
          | Normal ->
              "NORMAL"
          | Master ->
              "MASTER"
          | Replica ->
              "REPLICA"
          | Pubsub ->
              "PUBSUB"
        in
        ["TYPE"; name]
    | Some (Ids ids) ->
        "ID" :: List.map Int64.to_string ids
  in
  let* reply = command client ~keys:[] ("CLIENT" :: "LIST" :: args) in
  match reply with
  | Resp.Verbatim ("txt", s) | Resp.Blob s ->
      parse_client_list s
  | _ ->
      unexpected "CLIENT LIST" "a text listing"

let del client keys = integer client ~keys "DEL" keys

let expiry name client key duration =
  let* n = integer client ~keys:[key] name [key; string_of_int duration] in
  match n with 0L -> Ok false | 1L -> Ok true | _ -> unexpected name "0 or 1"

let expire client key ~seconds = expiry "EXPIRE" client key seconds

let pexpire client key ~milliseconds = expiry "PEXPIRE" client key milliseconds

let push name client key values = integer client ~keys:[key] name (key :: values)

let lpush = push "LPUSH"

let rpush = push "RPUSH"

let pop_count name client key ~count =
  let* reply = command client ~keys:[key] [name; key; string_of_int count] in
  let rec strings acc = function
    | [] ->
        Ok (Some (List.rev acc))
    | Resp.Blob s :: rest ->
        strings (s :: acc) rest
    | _ ->
        unexpected name "an array of blob strings"
  in
  match reply with
  | Resp.Null ->
      Ok None
  | Resp.Array items ->
      strings [] items
  | _ ->
      unexpected name "an array or null"

let lpop_count = pop_count "LPOP"

let rpop_count = pop_count "RPOP"

let blocking_pop name client keys ~timeout =
  (* Redis can round a negative sub-millisecond timeout to zero (wait forever). *)
  if timeout < 0. then
    Error (Error.Invalid_argument (name ^ " timeout must be non-negative"))
  else
    let args = (name :: keys) @ [Printf.sprintf "%.17g" timeout] in
    let* reply = command client ~keys args in
    match reply with
    | Resp.Null ->
        Ok None
    | Resp.Array [Resp.Blob key; Resp.Blob value] ->
        Ok (Some (key, value))
    | _ ->
        unexpected name "a key/element pair or null"

let blpop = blocking_pop "BLPOP"

let brpop = blocking_pop "BRPOP"
