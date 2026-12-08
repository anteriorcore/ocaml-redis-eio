module R = Redis_eio

let ok = function Ok v -> v | Error e -> failwith (R.Error.to_string e)

let expect expected response = assert (ok response = expected)

let request args =
  let bulk s = Printf.sprintf "$%d\r\n%s\r\n" (String.length s) s in
  Printf.sprintf "*%d\r\n%s" (List.length args)
    (String.concat "" (List.map bulk args))

let pool_test env sw =
  let net = Eio.Stdenv.net env in
  let listen =
    Eio.Net.listen net ~sw ~backlog:5 (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr listen with
    | `Tcp (_, p) ->
        p
    | _ ->
        assert false
  in
  let url = Printf.sprintf "redis://127.0.0.1:%d" port in
  let client = ok (R.create ~sw ~net ~mode:Direct ~pool_size:1 url) in
  let blocked, signal_blocked = Eio.Promise.create () in
  let read r args = Eio.Buf_read.string (request args) r in
  let accept () =
    let flow, _ = Eio.Net.accept ~sw listen in
    let r = Eio.Buf_read.of_flow ~max_size:1024 flow in
    read r ["HELLO"; "3"] ;
    Eio.Flow.copy_string "%1\r\n+proto\r\n:3\r\n" flow ;
    (flow, r)
  in
  Eio.Fiber.both
    (fun () ->
      let flow, r = accept () in
      read r ["INCR"; "counter"] ;
      Eio.Flow.copy_string "-ERR not an integer\r\n" flow ;
      (* A server error ends the reply and leaves the connection usable. *)
      read r ["GET"; "key"] ;
      Eio.Flow.copy_string "-MOVED 12539 127.0.0.1:1\r\n" flow ;
      read r ["BLPOP"; "queue"; "0"] ;
      Eio.Promise.resolve signal_blocked () ;
      Eio.Buf_read.end_of_input r ;
      let flow, r = accept () in
      read r ["PING"] ;
      Eio.Flow.copy_string "+PONG\r\n" flow ;
      read r ["INCR"; "counter"] ;
      Eio.Resource.close flow ;
      (* A lost mutation reply is never retried. *)
      let flow, r = accept () in
      read r ["PING"] ;
      Eio.Flow.copy_string "+PONG\r\n" flow )
    (fun () ->
      ( match R.incr client "counter" with
      | Error (R.Error.Server {code= "ERR"; _}) ->
          ()
      | _ ->
          failwith "expected server error" ) ;
      ( match R.get client "key" with
      | Error (R.Error.Server {code= "MOVED"; _}) ->
          ()
      | _ ->
          failwith "direct mode should surface MOVED" ) ;
      Eio.Fiber.first
        (fun () ->
          ignore (R.blpop client ["queue"] ~timeout:0.) ;
          failwith "expected cancellation" )
        (fun () -> Eio.Promise.await blocked) ;
      expect "PONG" (R.ping client) ;
      ( match R.incr client "counter" with
      | Error (R.Error.Connection _) ->
          ()
      | _ ->
          failwith "expected lost connection" ) ;
      expect "PONG" (R.ping client) )

let live_commands env sw url =
  let client =
    ok (R.create ~sw ~net:(Eio.Stdenv.net env) ~mode:Direct ~pool_size:2 url)
  in
  let prefix =
    Printf.sprintf "redis-eio-test:%08x:"
      (Random.State.bits (Random.State.make_self_init ()))
  in
  let key = prefix ^ "counter" and list = prefix ^ "list" in
  let value = "a\000\r\nb" in
  Fun.protect
    ~finally:(fun () -> ignore (R.del client [key; list]))
    (fun () ->
      expect "PONG" (R.ping client) ;
      expect value (R.ping ~message:value client) ;
      expect None (R.get client key) ;
      expect () (R.set client key value) ;
      expect (Some value) (R.get client key) ;
      expect () (R.set client key "9007199254740992") ;
      expect 9007199254740993L (R.incr client key) ;
      expect true (R.expire client key ~seconds:60) ;
      expect true (R.pexpire client key ~milliseconds:0) ;
      expect false (R.expire client key ~seconds:60) ;
      expect None (R.get client key) ;
      expect None (R.lpop client list) ;
      expect 2L (R.lpush client list ["b"; "a"]) ;
      expect 4L (R.rpush client list ["c"; "d"]) ;
      expect 4L (R.llen client list) ;
      expect (Some "a") (R.lpop client list) ;
      expect (Some "d") (R.rpop client list) ;
      expect (Some ["c"; "b"]) (R.rpop_count client list ~count:2) ;
      expect None (R.lpop_count client list ~count:1) ;
      Eio.Fiber.both
        (fun () ->
          expect (Some (list, value)) (R.blpop client [key; list] ~timeout:2.) )
        (fun () -> expect 1L (R.rpush client list [value])) ;
      expect None (R.brpop client [list] ~timeout:0.05) ;
      expect 1L (R.rpush client list ["x"]) ;
      expect (Some (list, "x")) (R.brpop client [list] ~timeout:0.) ;
      expect 1L (R.incr client key) ;
      expect 1L (R.del client [key; list]) )

let url_tests ~sw ~net =
  let module Transport = Redis_eio__Transport in
  let authenticator ?ip:_ ~host:_ _ = failwith "unexpected TLS handshake" in
  List.iter
    (fun (url, host, port) ->
      match Transport.create ~sw ~net ~authenticator url with
      | Ok t when Transport.seed t = {Transport.host; port} ->
          ()
      | _ ->
          failwith ("incorrect seed for " ^ url) )
    [ ("redis://localhost", "localhost", 6379)
    ; ("redis://localhost:", "localhost", 6379)
    ; ("redis://127.0.0.1:1234", "127.0.0.1", 1234)
    ; ("rediss://[2001:db8::1]:65535/", "2001:db8::1", 65535) ] ;
  List.iter
    (fun url ->
      match R.create ~net ~sw ~mode:Direct url with
      | Error (R.Error.Invalid_url _) ->
          ()
      | _ ->
          failwith (Printf.sprintf "expected invalid URL: %S" url) )
    [ "http://localhost"
    ; "redis://"
    ; "redis://localhost:0"
    ; "redis://localhost:65536"
    ; "redis://host/db"
    ; "redis://user@host"
    ; "redis://host?db=1"
    ; "redis://host#fragment" ]

let () =
  Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
          Eio.Switch.run (fun sw ->
              url_tests ~sw ~net:(Eio.Stdenv.net env) ;
              match Array.to_list Sys.argv with
              | [_] ->
                  pool_test env sw
              | [_; url] ->
                  live_commands env sw url
              | _ ->
                  failwith "expected zero arguments or a disposable Redis URL" ) ) )
