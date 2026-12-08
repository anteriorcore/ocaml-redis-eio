module Resp = Redis_eio_private.Resp

let run () =
  let payload = "\r\n\000\255" in
  assert (
    Resp.encode ["SET"; ""; payload]
    = "*3\r\n$3\r\nSET\r\n$0\r\n\r\n$4\r\n" ^ payload ^ "\r\n" ) ;
  let wire =
    ">2\r\n+invalidate\r\n*1\r\n$1\r\nk\r\n"
    ^ "|1\r\n+ttl\r\n:25\r\n%2\r\n+proto\r\n:3\r\n+modules\r\n*0\r\n"
    ^ "*2\r\n|0\r\n_\r\n$4\r\n" ^ payload ^ "\r\n" ^ "!8\r\nERR oops\r\n"
  in
  let reader = Eio.Buf_read.of_string wire in
  let next () = Resp.read_reply reader in
  assert (
    next ()
    = Ok (Map [(Simple "proto", Integer 3L); (Simple "modules", Array [])]) ) ;
  assert (next () = Ok (Array [Null; Blob payload])) ;
  assert (next () = Ok (Server_error "ERR oops")) ;
  assert (Eio.Buf_read.at_end_of_input reader) ;
  let large = String.make 100_000 'a' in
  let source = Eio.Flow.string_source ("$100000\r\n" ^ large ^ "\r\n") in
  let reader = Eio.Buf_read.of_flow ~max_size:32768 source in
  assert (Resp.read_reply reader = Ok (Blob large)) ;
  List.iter
    (fun invalid ->
      assert (Result.is_error (Resp.read_reply (Eio.Buf_read.of_string invalid))) )
    [ "$-1\r\n"
    ; "*-1\r\n"
    ; ":0xff\r\n"
    ; ":9223372036854775808\r\n"
    ; "+bad\n"
    ; "$1\r\na.."
    ; "#yes\r\n"
    ; "_x\r\n" ]
