open Redis_eio_private

let ( let* ) = Result.bind

let slot_count = 16384

let max_redirects = 5

module Crc16 = Pcrc.CRC16.Make (Pcrc.CRC16.XMODEM)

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
  (Crc16.string ~pos:start ~len:(stop - start) key :> int) mod slot_count

type t =
  { seed: Endpoint.t
  ; factory: Endpoint.factory
  ; endpoints: (Address.t, Endpoint.t) Hashtbl.t
  ; mutex: Eio.Mutex.t
  ; slots: Endpoint.t option Atomic.t array }

let endpoint_for t address =
  Eio.Mutex.use_rw ~protect:true t.mutex (fun () ->
      match Hashtbl.find_opt t.endpoints address with
      | Some endpoint ->
          endpoint
      | None ->
          let endpoint = Endpoint.create t.factory address in
          Hashtbl.add t.endpoints address endpoint ;
          endpoint )

let topology_error message =
  Error (Error.Protocol ("invalid CLUSTER SLOTS response: " ^ message))

let node_host ~source = function
  | Resp.Null | Resp.Simple "" | Resp.Blob "" ->
      Ok source.Address.host
  | Resp.Blob "?" | Resp.Simple "?" ->
      topology_error "unknown primary endpoint"
  | Resp.Blob host | Resp.Simple host ->
      Ok host
  | _ ->
      topology_error "expected a primary hostname"

let load_slots t ranges =
  let source = Endpoint.address t.seed in
  let rec add_ranges = function
    | [] ->
        Ok ()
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
        let owner =
          Some (endpoint_for t {Address.host; port= Int64.to_int port})
        in
        let stop = Int64.to_int last in
        let rec fill i =
          if i > stop then add_ranges rest
          else if Option.is_some (Atomic.get t.slots.(i)) then
            topology_error "overlapping slot ranges"
          else (
            Atomic.set t.slots.(i) owner ;
            fill (i + 1) )
        in
        fill (Int64.to_int first)
    | _ ->
        topology_error "invalid slot range or primary address"
  in
  add_ranges ranges

let discover factory seed =
  let* reply = Endpoint.execute seed ["CLUSTER"; "SLOTS"] in
  match reply with
  | Resp.Array ranges ->
      let endpoints = Hashtbl.create 4 in
      Hashtbl.add endpoints (Endpoint.address seed) seed ;
      let t =
        { seed
        ; factory
        ; endpoints
        ; mutex= Eio.Mutex.create ()
        ; slots= Array.init slot_count (fun _ -> Atomic.make None) }
      in
      let* () = load_slots t ranges in
      Ok t
  | _ ->
      topology_error "expected an array of slot ranges"

let create factory address =
  let seed = Endpoint.create factory address in
  match discover factory seed with
  | Ok _ as result ->
      result
  | Error _ as result ->
      Endpoint.disconnect seed ; result
  | exception exn ->
      Endpoint.disconnect seed ; raise exn

let disconnect t = Endpoint.disconnect t.seed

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
          if host = "" then Ok {source with Address.port}
          else if length > 2 && host.[0] = '[' && host.[length - 1] = ']' then
            Ok {Address.host= String.sub host 1 (length - 2); port}
          else if
            String.contains host '[' || String.contains host ']' || host = "?"
          then redirect_error
          else Ok {Address.host; port}
      | _ ->
          redirect_error )

let parse_redirect ~source ~slot message =
  match String.split_on_char ' ' message with
  | [raw_slot; address] -> (
    match decimal raw_slot with
    | Some n when n >= 0 && n < slot_count && (slot = None || slot = Some n) ->
        let* address = redirect_target ~source address in
        Ok (n, address)
    | _ ->
        redirect_error )
  | _ ->
      redirect_error

let node_of_key t key =
  let n = key_slot key in
  match Atomic.get t.slots.(n) with
  | None ->
      Error (Error.Slot_not_covered key)
  | Some x ->
      Ok x

let execute t ~keys command =
  let slot =
    match keys with [] -> None | first :: _ -> Some (key_slot first)
  in
  let initial =
    match slot with
    | None ->
        t.seed
    | Some n ->
        Option.value ~default:t.seed (Atomic.get t.slots.(n))
  in
  let rec send ~remaining ~asking endpoint =
    match Endpoint.execute endpoint ~asking command with
    | Error (Error.Server {code= "CROSSSLOT"; _}) ->
        Error Error.Cross_slot
    | Error (Error.Server {code= ("ASK" | "MOVED") as code; message}) ->
        let* n, address =
          parse_redirect ~source:(Endpoint.address endpoint) ~slot message
        in
        if remaining = 0 then Error (Error.Too_many_redirects max_redirects)
        else
          let target = endpoint_for t address in
          if code = "MOVED" then Atomic.set t.slots.(n) (Some target) ;
          send ~remaining:(remaining - 1) ~asking:(code = "ASK") target
    | result ->
        result
  in
  send ~remaining:max_redirects ~asking:false initial
