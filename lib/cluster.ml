let ( let* ) = Result.bind

let slot_count = 16384

let max_redirects = 5

(* Redis uses CRC-16/XMODEM over the first nonempty {...} tag, or over the
   entire key if the first opening brace has no nonempty matching tag. *)
let key_slot key =
  let length = String.length key in
  let start, stop =
    match String.index_opt key '{' with
    | None ->
        (0, length)
    | Some left -> (
        let start = left + 1 in
        match String.index_from_opt key start '}' with
        | Some stop when start < stop ->
            (start, stop)
        | _ ->
            (0, length) )
  in
  let crc = ref 0 in
  for i = start to stop - 1 do
    crc := !crc lxor (Char.code key.[i] lsl 8) ;
    for _ = 1 to 8 do
      let polynomial = if !crc land 0x8000 = 0 then 0 else 0x1021 in
      crc := (!crc lsl 1) lxor polynomial land 0xffff
    done
  done ;
  !crc mod slot_count

let command_slot = function
  | [] ->
      Ok None
  | first :: rest ->
      let slot = key_slot first in
      if List.for_all (fun key -> key_slot key = slot) rest then Ok (Some slot)
      else Error Error.Cross_slot

type t =
  {transport: Transport.t; slots: Transport.endpoint option Atomic.t array}

let topology_error message =
  Error (Error.Protocol ("invalid CLUSTER SLOTS response: " ^ message))

let node_host ~source = function
  | Resp.Null | Resp.Simple "" | Resp.Blob "" ->
      Ok source.Transport.host
  | Resp.Blob "?" | Resp.Simple "?" ->
      topology_error "unknown primary endpoint"
  | Resp.Blob host | Resp.Simple host ->
      Ok host
  | _ ->
      topology_error "expected a primary hostname"

let load_slots ~source ranges =
  let slots = Array.init slot_count (fun _ -> Atomic.make None) in
  let rec add_ranges = function
    | [] ->
        Ok slots
    | Resp.Array
        ( Resp.Integer first
        :: Resp.Integer last
        :: Resp.Array (host :: Resp.Integer port :: _)
        :: _ )
      :: rest
      when first >= 0L && first <= last
           && last < Int64.of_int slot_count
           && port > 0L && port <= 65535L ->
        let* host = node_host ~source host in
        let owner = Some {Transport.host; port= Int64.to_int port} in
        let stop = Int64.to_int last in
        let rec fill i =
          if i > stop then add_ranges rest
          else if Atomic.get slots.(i) <> None then
            topology_error "overlapping slot ranges"
          else (
            Atomic.set slots.(i) owner ;
            fill (i + 1) )
        in
        fill (Int64.to_int first)
    | _ ->
        topology_error "invalid slot range or primary address"
  in
  add_ranges ranges

let create transport =
  let source = Transport.seed transport in
  let* reply = Transport.execute transport source ["CLUSTER"; "SLOTS"] in
  match reply with
  | Resp.Array ranges ->
      let* slots = load_slots ~source ranges in
      Ok {transport; slots}
  | _ ->
      topology_error "expected an array of slot ranges"

let decimal s =
  if s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s then
    int_of_string_opt s
  else None

let redirect_error = Error (Error.Protocol "invalid Redis cluster redirect")

let redirect_target ~source address =
  (* Split at the last colon to allow both bare and bracketed IPv6. An empty
     hostname refers to the node that sent this particular redirect. *)
  match String.rindex_opt address ':' with
  | None ->
      redirect_error
  | Some colon -> (
      let port =
        String.sub address (colon + 1) (String.length address - colon - 1)
      in
      match decimal port with
      | Some port when port > 0 && port <= 65535 ->
          let host = String.sub address 0 colon in
          let length = String.length host in
          if host = "" then Ok {source with Transport.port}
          else if length > 2 && host.[0] = '[' && host.[length - 1] = ']' then
            Ok {Transport.host= String.sub host 1 (length - 2); port}
          else if
            String.contains host '[' || String.contains host ']' || host = "?"
          then redirect_error
          else Ok {Transport.host; port}
      | _ ->
          redirect_error )

let parse_redirect ~source ~slot message =
  match String.split_on_char ' ' message with
  | [raw_slot; address] -> (
    match decimal raw_slot with
    | Some n when n >= 0 && n < slot_count && (slot = None || slot = Some n) ->
        let* endpoint = redirect_target ~source address in
        Ok (n, endpoint)
    | _ ->
        redirect_error )
  | _ ->
      redirect_error

let execute t ~keys command =
  let* slot = command_slot keys in
  let seed = Transport.seed t.transport in
  let initial =
    match slot with
    | None ->
        seed
    | Some n ->
        Option.value ~default:seed (Atomic.get t.slots.(n))
  in
  let rec send ~remaining ~asking endpoint =
    match Transport.execute t.transport endpoint ~asking command with
    | Error (Error.Server {code= ("ASK" | "MOVED") as code; message}) ->
        let* n, target = parse_redirect ~source:endpoint ~slot message in
        if remaining = 0 then Error (Error.Too_many_redirects max_redirects)
        else (
          if code = "MOVED" then Atomic.set t.slots.(n) (Some target) ;
          send ~remaining:(remaining - 1) ~asking:(code = "ASK") target )
    | result ->
        result
  in
  send ~remaining:max_redirects ~asking:false initial
