module Resp = Redis_eio_private.Resp
module Read = Eio.Buf_read
module Gen = QCheck2.Gen
module Print = QCheck2.Print

let property name ~print gen check =
  QCheck2.Test.make ~name ~count:200 ~long_factor:50 ~print gen check

let bytes = Gen.string_size (Gen.int_range 0 128)

let payload =
  Gen.oneof_weighted
    [(4, bytes); (1, Gen.oneof_list [""; "\000"; "\r\n"; "\255\r\n\000"])]

let command =
  property "command arguments round-trip as byte strings"
    ~print:(Print.list (Printf.sprintf "%S"))
    (Gen.list_size (Gen.int_range 0 12) payload)
    (fun args ->
      let reader = Read.of_string (Resp.encode args) in
      Resp.read_reply reader
      = Ok (Resp.Array (List.map (fun s -> Resp.Blob s) args))
      && Read.at_end_of_input reader )

(* Generate the wire and expected value together, independently of Resp.encode. *)
let scalar =
  Gen.oneof
    [ Gen.map
        (fun s ->
          (Printf.sprintf "$%d\r\n%s\r\n" (String.length s) s, Resp.Blob s) )
        payload
    ; Gen.map (fun n -> (Printf.sprintf ":%Ld\r\n" n, Resp.Integer n)) Gen.int64
    ; Gen.oneof_list
        [ ("_\r\n", Resp.Null)
        ; ("#t\r\n", Resp.Boolean true)
        ; ("+OK\r\n", Resp.Simple "OK")
        ; ("-ERR\r\n", Resp.Server_error "ERR") ] ]

let rec frame depth =
  if depth = 0 then scalar
  else
    let array items =
      let wires, values = List.split items in
      ( Printf.sprintf "*%d\r\n%s" (List.length items) (String.concat "" wires)
      , Resp.Array values )
    in
    Gen.oneof
      [ scalar
      ; Gen.map array (Gen.list_size (Gen.int_range 0 3) (frame (depth - 1))) ]

let reply =
  let prefix =
    Gen.oneof_list [">2\r\n+notice\r\n:1\r\n"; "|1\r\n+ttl\r\n:25\r\n"]
  in
  Gen.map2
    (fun prefixes (wire, value) -> (String.concat "" prefixes ^ wire, value))
    (Gen.list_size (Gen.int_range 0 3) prefix)
    (frame 3)

let print_reply (wire, _) = Printf.sprintf "%S" wire

let consecutive =
  property "fragmented reads preserve consecutive replies"
    ~print:(Print.triple Print.int print_reply print_reply)
    (Gen.triple (Gen.int_range 1 64) reply reply)
    (fun (chunk_size, (first, a), (second, b)) ->
      (* The inner buffer limits each transport read. The parser's own buffer
         retains its normal capacity. *)
      let chunks =
        Eio.Flow.string_source (first ^ second)
        |> Read.of_flow ~max_size:chunk_size
        |> Read.as_flow
      in
      let reader = Read.of_flow ~max_size:32768 chunks in
      Resp.read_reply reader = Ok a
      && Resp.read_reply reader = Ok b
      && Read.at_end_of_input reader )

let truncated =
  let prefix =
    Gen.bind reply (fun (wire, _) ->
        Gen.map (String.sub wire 0) (Gen.int_range 0 (String.length wire - 1)) )
  in
  property "proper prefixes of a reply end in EOF" ~print:(Printf.sprintf "%S")
    prefix (fun wire ->
      match Resp.read_reply (Read.of_string wire) with
      | exception End_of_file ->
          true
      | Ok _ | Error _ ->
          false )

let malformed =
  let bad_terminator (wire, _) =
    String.sub wire 0 (String.length wire - 1) ^ "."
  in
  property "a malformed final CRLF is a framing error"
    ~print:(Printf.sprintf "%S") (Gen.map bad_terminator reply) (fun wire ->
      Result.is_error (Resp.read_reply (Read.of_string wire)) )

let arbitrary_bytes =
  property "arbitrary bytes produce a reply, a framing error, or EOF"
    ~print:(Printf.sprintf "%S") bytes (fun wire ->
      match Resp.read_reply (Read.of_string wire) with
      | Ok _ | Error _ ->
          true
      | exception End_of_file ->
          true )

let () =
  QCheck_base_runner.run_tests_main
    [command; consecutive; truncated; malformed; arbitrary_bytes]
