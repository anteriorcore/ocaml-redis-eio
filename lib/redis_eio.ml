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

let invalid reason = Error (Error.Invalid_argument reason)

type client_type = Normal | Master | Replica | Pubsub

type client_list_filter = Type of client_type | Ids of int64 list

let client_list ?filter client =
  let* args =
    match filter with
    | None ->
        Ok []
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
        Ok ["TYPE"; name]
    | Some (Ids []) ->
        invalid "CLIENT LIST ID requires at least one client ID"
    | Some (Ids ids) ->
        Ok ("ID" :: List.map Int64.to_string ids)
  in
  let* reply = command client ~keys:[] ("CLIENT" :: "LIST" :: args) in
  match reply with
  | Resp.Verbatim ("txt", s) | Resp.Blob s ->
      Ok s
  | _ ->
      unexpected "CLIENT LIST" "a text listing"

let del client keys =
  if keys = [] then invalid "DEL requires at least one key"
  else integer client ~keys "DEL" keys

let expiry name client key duration =
  let* n = integer client ~keys:[key] name [key; string_of_int duration] in
  match n with 0L -> Ok false | 1L -> Ok true | _ -> unexpected name "0 or 1"

let expire client key ~seconds = expiry "EXPIRE" client key seconds

let pexpire client key ~milliseconds = expiry "PEXPIRE" client key milliseconds

let push name client key values =
  if values = [] then invalid (name ^ " requires at least one element")
  else integer client ~keys:[key] name (key :: values)

let lpush = push "LPUSH"

let rpush = push "RPUSH"

let pop_count name client key ~count =
  if count < 0 then invalid (name ^ " count must be non-negative")
  else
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
  if keys = [] then invalid (name ^ " requires at least one key")
  else if (not (Float.is_finite timeout)) || timeout < 0. then
    invalid (name ^ " timeout must be finite and non-negative")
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
