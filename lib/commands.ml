open Redis_eio_private

type 'a reply = ('a, Error.t) result

let ( let* ) = Result.bind

let command client ~keys args =
  match client with
  | Client.Standalone t ->
      Endpoint.execute t args
  | Client.Clustered t ->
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

include Client_list.Types

let client_list ?filter client =
  Client_list.run ?filter (command client ~keys:[])

let del client keys = integer client ~keys "DEL" keys

let expiry name client key duration =
  let* n = integer client ~keys:[key] name [key; string_of_int duration] in
  match n with 0L -> Ok false | 1L -> Ok true | _ -> unexpected name "0 or 1"

let expire client key ~seconds = expiry "EXPIRE" client key seconds

let pexpire client key ~milliseconds = expiry "PEXPIRE" client key milliseconds

type ttl = Expiry of int | No_expiry | No_key

let ttl client key =
  let* n = integer client ~keys:[key] "TTL" [key] in
  match n with
  | -2L ->
      Ok No_key
  | -1L ->
      Ok No_expiry
  | seconds when seconds >= 0L && seconds <= Int64.of_int max_int ->
      Ok (Expiry (Int64.to_int seconds))
  | _ ->
      unexpected "TTL" "-2, -1, or a non-negative OCaml int"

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
