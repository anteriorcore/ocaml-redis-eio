type t =
  | Invalid_url of string
  | Invalid_argument of string
  | Connection of string
  | Tls of string
  | Protocol of string
  | Server of {code: string; message: string}
  | Cross_slot
  | Too_many_redirects of int

let split reply =
  match String.index_opt reply ' ' with
  | None ->
      (reply, "")
  | Some i ->
      ( String.sub reply 0 i
      , String.sub reply (i + 1) (String.length reply - i - 1) )

let%test "split foo bar" = split "foo bar" = ("foo", "bar")

let%test "split foo bar baz" = split "foo bar baz" = ("foo", "bar baz")

let%test "split foo" = split "foo" = ("foo", "")

let server reply =
  let code, message = split reply in
  Server {code; message}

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
