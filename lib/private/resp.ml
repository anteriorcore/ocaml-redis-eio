type t =
  | Simple of string
  | Blob of string
  | Integer of int64
  | Null
  | Server_error of string
  | Array of t list
  | Map of (t * t) list
  | Set of t list
  | Boolean of bool
  | Double of float
  | Big_number of string
  | Verbatim of string * string

let encode args =
  let buf = Buffer.create 128 in
  let length_header tag length =
    Buffer.add_char buf tag ;
    Buffer.add_string buf (string_of_int length) ;
    Buffer.add_string buf "\r\n"
  in
  length_header '*' (List.length args) ;
  List.iter
    (fun arg ->
      length_header '$' (String.length arg) ;
      Buffer.add_string buf arg ;
      Buffer.add_string buf "\r\n" )
    args ;
  Buffer.contents buf

module Read = Eio.Buf_read

let ( let* ) = Result.bind

let is_digit c = c >= '0' && c <= '9'

let signed_decimal s =
  let start =
    if String.starts_with ~prefix:"+" s || String.starts_with ~prefix:"-" s then
      1
    else 0
  in
  let rec digits i =
    i = String.length s || (is_digit s.[i] && digits (i + 1))
  in
  start < String.length s && digits start

let int64_of_decimal s =
  if signed_decimal s then Int64.of_string_opt s else None

let length s =
  if String.length s > 0 && String.for_all is_digit s then
    match int_of_string_opt s with
    | Some n when n >= 0 ->
        Ok n
    | _ ->
        Error "RESP3 length exceeds integer range"
  else Error "expected an unsigned decimal RESP3 length"

let crlf reader =
  if Read.any_char reader = '\r' && Read.any_char reader = '\n' then Ok ()
  else Error "expected CRLF in RESP3 frame"

let line reader =
  let value =
    Read.take_while (function '\r' | '\n' -> false | _ -> true) reader
  in
  let* () = crlf reader in
  Ok value

let blob reader header =
  let* size = length header in
  if size > 512 * 1024 * 1024 then Error "RESP3 blob exceeds 512 MiB"
  else
    (* Keep large payloads out of the connection's long-lived read buffer.
       Allocate storage as bytes arrive, even if the length is overstated. *)
    let chunk_size = 32 * 1024 in
    let rec chunks remaining acc =
      if remaining = 0 then String.concat "" (List.rev acc)
      else
        let n = min remaining chunk_size in
        chunks (remaining - n) (Read.take n reader :: acc)
    in
    let payload =
      if size <= chunk_size then Read.take size reader else chunks size []
    in
    let* () = crlf reader in
    Ok payload

let collect count read =
  let rec loop remaining acc =
    if remaining = 0 then Ok (List.rev acc)
    else
      let* item = read () in
      loop (remaining - 1) (item :: acc)
  in
  loop count []

let double s =
  match s with
  | "inf" ->
      Ok (Double infinity)
  | "-inf" ->
      Ok (Double neg_infinity)
  | "nan" ->
      Ok (Double nan)
  | _ -> (
      let numeric = function
        | '0' .. '9' | '+' | '-' | '.' | 'e' | 'E' ->
            true
        | _ ->
            false
      in
      match float_of_string_opt s with
      | Some value when String.for_all numeric s ->
          Ok (Double value)
      | _ ->
          Error "invalid RESP3 double" )

let rec read_value depth reader =
  if depth > 128 then Error "RESP3 nesting exceeds 128 levels"
  else
    let tag = Read.any_char reader in
    let* header = line reader in
    let item () = read_value (depth + 1) reader in
    let items () =
      let* count = length header in
      collect count item
    in
    let pairs () =
      let* count = length header in
      collect count (fun () ->
          let* key = item () in
          let* value = item () in
          Ok (key, value) )
    in
    match tag with
    | '+' ->
        Ok (Simple header)
    | '-' ->
        Ok (Server_error header)
    | ':' -> (
      match int64_of_decimal header with
      | Some value ->
          Ok (Integer value)
      | _ ->
          Error "invalid RESP3 integer" )
    | '_' when header = "" ->
        Ok Null
    | '#' when header = "t" ->
        Ok (Boolean true)
    | '#' when header = "f" ->
        Ok (Boolean false)
    | ',' ->
        double header
    | '(' when signed_decimal header ->
        Ok (Big_number header)
    | '$' ->
        Result.map (fun s -> Blob s) (blob reader header)
    | '!' ->
        Result.map (fun s -> Server_error s) (blob reader header)
    | '=' ->
        let* payload = blob reader header in
        if String.length payload < 4 || payload.[3] <> ':' then
          Error "invalid RESP3 verbatim string"
        else
          Ok
            (Verbatim
               ( String.sub payload 0 3
               , String.sub payload 4 (String.length payload - 4) ) )
    | '*' ->
        Result.map (fun xs -> Array xs) (items ())
    | '~' ->
        Result.map (fun xs -> Set xs) (items ())
    | '%' ->
        Result.map (fun xs -> Map xs) (pairs ())
    | '|' ->
        let* _attributes = pairs () in
        read_value depth reader
    | '>' when depth = 0 ->
        let* _push = items () in
        read_value depth reader
    | _ ->
        Error (Printf.sprintf "invalid RESP3 frame (type %C)" tag)

let read_reply reader =
  try read_value 0 reader
  with Read.Buffer_limit_exceeded -> Error "RESP3 header exceeds buffer limit"
