let ( let* ) = Result.bind

let invalid_url reason = Error (Error.Invalid_url reason)

let parse url =
  let* uri =
    try Ok (Uri.of_string url) with Failure _ -> invalid_url "invalid URI"
  in
  let* tls =
    match Uri.scheme uri with
    | Some "redis" ->
        Ok false
    | Some "rediss" ->
        Ok true
    | _ ->
        invalid_url "expected a redis:// or rediss:// URL"
  in
  let host = Uri.host_with_default ~default:"" uri in
  let port = Option.value (Uri.port uri) ~default:6379 in
  if host = "" then invalid_url "expected a hostname"
  else if port < 1 || port > 65535 then
    invalid_url "expected a TCP port between 1 and 65535"
  else if
    Uri.userinfo uri <> None
    || Uri.verbatim_query uri <> None
    || Uri.fragment uri <> None
    || not (List.mem (Uri.path uri) [""; "/"])
  then invalid_url "expected only a hostname and optional port"
  else Ok (tls, {Address.host; port})

let is_invalid_url = function Error (Error.Invalid_url _) -> true | _ -> false

let%test "redis://localhost" =
  parse "redis://localhost" = Ok (false, {Address.host= "localhost"; port= 6379})

let%test "redis://localhost:" =
  parse "redis://localhost:"
  = Ok (false, {Address.host= "localhost"; port= 6379})

let%test "redis://127.0.0.1:1234" =
  parse "redis://127.0.0.1:1234"
  = Ok (false, {Address.host= "127.0.0.1"; port= 1234})

let%test "rediss://[2001:db8::1]:65535/" =
  parse "rediss://[2001:db8::1]:65535/"
  = Ok (true, {Address.host= "2001:db8::1"; port= 65535})

let%test "http://localhost" = parse "http://localhost" |> is_invalid_url

let%test "redis://" = parse "redis://" |> is_invalid_url

let%test "redis://localhost:0" = parse "redis://localhost:0" |> is_invalid_url

let%test "redis://localhost:65536" =
  parse "redis://localhost:65536" |> is_invalid_url

let%test "redis://host/db" = parse "redis://host/db" |> is_invalid_url

let%test "redis://user@host" = parse "redis://user@host" |> is_invalid_url

let%test "redis://host?db=1" = parse "redis://host?db=1" |> is_invalid_url

let%test "redis://host#fragment" =
  parse "redis://host#fragment" |> is_invalid_url
