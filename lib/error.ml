type t =
  | Invalid_url of string
  | Invalid_argument of string
  | Connection of string
  | Tls of string
  | Protocol of string
  | Server of {code: string; message: string}
  | Cross_slot
  | Too_many_redirects of int

let server reply =
  match String.index_opt reply ' ' with
  | None ->
      Server {code= reply; message= ""}
  | Some i ->
      Server
        { code= String.sub reply 0 i
        ; message= String.sub reply (i + 1) (String.length reply - i - 1) }

let to_string = function
  | Invalid_url msg ->
      "Invalid Redis URL: " ^ msg
  | Invalid_argument msg ->
      "Invalid argument: " ^ msg
  | Connection msg ->
      "Connection error: " ^ msg
  | Tls msg ->
      "TLS error: " ^ msg
  | Protocol msg ->
      "RESP3 error: " ^ msg
  | Server {code; message= ""} ->
      code
  | Server {code; message} ->
      code ^ " " ^ message
  | Cross_slot ->
      "All keys in a cluster command must hash to the same slot"
  | Too_many_redirects limit ->
      Printf.sprintf "Redis exceeded %d redirects" limit
