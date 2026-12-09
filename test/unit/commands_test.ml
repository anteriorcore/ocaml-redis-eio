module R = Redis_eio

let ok = function Ok v -> v | Error e -> failwith (R.Error.to_string e)

let expect expected response = assert (ok response = expected)

let bulk s = Printf.sprintf "$%d\r\n%s\r\n" (String.length s) s

let request args =
  Printf.sprintf "*%d\r\n%s" (List.length args)
    (String.concat "" (List.map bulk args))

let client_fields =
  "addr=127.0.0.1:6379 fd=7 name= age=42 idle=2 flags=N db=0 sub=0 psub=0 \
   multi=-1 qbuf=0 qbuf-free=20474 obl=0 oll=0 omem=0 events=r cmd=get"

let check_client_listing = function
  | [(older : R.client_info); newer] ->
      assert (older.id = 42L && older.multi = -1L && older.name = "") ;
      assert (older.user = None && older.laddr = None && older.ssub = None) ;
      assert (older.lib_ver = None && older.io_thread = None) ;
      assert (newer.id = 9007199254740993L && newer.user = Some "app") ;
      assert (newer.redir = Some (-1L) && newer.resp = Some 3L) ;
      assert (newer.lib_name = Some "a=b" && newer.lib_ver = Some "") ;
      assert (newer.watch = Some 4L && newer.io_thread = Some 1L) ;
      assert (newer.tot_net_in = Some 9876543210L && newer.read_events = Some 8L) ;
      assert (
        newer.parse_batch_cmd_sum = Some 10L && newer.parse_batch_cnt = Some 7L )
  | _ ->
      failwith "expected two clients in server order"

let listen ~sw net =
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
  (listen, Printf.sprintf "redis://127.0.0.1:%d" port)

let read r args = Eio.Buf_read.string (request args) r

let accept ~sw listen () =
  let flow, _ = Eio.Net.accept ~sw listen in
  let r = Eio.Buf_read.of_flow ~max_size:1024 flow in
  read r ["HELLO"; "3"] ;
  Eio.Flow.copy_string "%1\r\n+proto\r\n:3\r\n" flow ;
  (flow, r)

let commands env sw =
  let net = env#net in
  let listen, url = listen ~sw net in
  ( match
      R.with_client ~net ~mode:Direct ~pool_size:0 url (fun _ -> assert false)
    with
  | Error (R.Error.Invalid_argument _) ->
      ()
  | _ ->
      failwith "expected invalid pool size" ) ;
  let blocked, signal_blocked = Eio.Promise.create () in
  let accept = accept ~sw listen in
  Eio.Fiber.both
    (fun () ->
      let flow, r = accept () in
      read r ["CLIENT"; "LIST"; "ID"] ;
      Eio.Flow.copy_string "-ERR syntax error\r\n" flow ;
      read r ["CLIENT"; "LIST"; "ID"; "42"; "9007199254740993"] ;
      let blob text = Eio.Flow.copy_string (bulk text) flow in
      blob
        (String.concat "\n"
           [ "id=42 " ^ client_fields
           ; client_fields
             ^ " id=9007199254740993 user=app redir=-1 resp=3 lib-name=a=b \
                lib-ver= watch=4 io-thread=1 tot-net-in=9876543210 \
                read-events=8 parse-batch-cmd-sum=10 parse-batch-cnt=7 \
                future=x"
           ; "" ] ) ;
      read r ["CLIENT"; "LIST"] ;
      blob "id=42" ;
      read r ["CLIENT"; "LIST"] ;
      blob ("id=42 " ^ client_fields ^ " watch=bad") ;
      read r ["CLIENT"; "LIST"] ;
      Eio.Flow.copy_string ":1\r\n" flow ;
      List.iter
        (fun reply ->
          read r ["TTL"; "key"] ;
          Eio.Flow.copy_string reply flow )
        [ ":42\r\n"
        ; ":0\r\n"
        ; ":-1\r\n"
        ; ":-2\r\n"
        ; ":-3\r\n"
        ; ":9223372036854775807\r\n"
        ; "+OK\r\n" ] ;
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
      Eio.Flow.copy_string "+PONG\r\n" flow ;
      Eio.Buf_read.end_of_input r )
    (fun () ->
      expect "PONG"
      @@ R.with_client ~net ~mode:Direct ~pool_size:1 url
      @@ fun client ->
      ( match R.client_list ~filter:(Ids []) client with
      | Error (R.Error.Server {code= "ERR"; message= "syntax error"}) ->
          ()
      | _ ->
          failwith "expected server error for CLIENT LIST ID" ) ;
      check_client_listing
        (ok (R.client_list ~filter:(Ids [42L; 9007199254740993L]) client)) ;
      for _case = 1 to 3 do
        match R.client_list client with
        | Error (R.Error.Protocol _) ->
            ()
        | _ ->
            failwith "expected CLIENT LIST protocol error"
      done ;
      List.iter
        (fun expected -> expect expected (R.ttl client "key"))
        [R.Expiry 42; R.Expiry 0; R.No_expiry; R.No_key] ;
      for _case = 1 to 3 do
        match R.ttl client "key" with
        | Error (R.Error.Protocol _) ->
            ()
        | _ ->
            failwith "expected TTL protocol error"
      done ;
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
      R.ping client )

let disconnect env sw =
  let net = env#net in
  let listen, url = listen ~sw net in
  let create () = ok (R.create ~sw ~net ~mode:Direct ~pool_size:1 url) in
  let client = create () and other = create () in
  let blocked, signal_blocked = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
      let _, r = accept ~sw listen () in
      read r ["BLPOP"; "queue"; "0"] ;
      Eio.Promise.resolve signal_blocked () ;
      Eio.Buf_read.end_of_input r ;
      let flow, r = accept ~sw listen () in
      read r ["PING"] ;
      Eio.Flow.copy_string "+PONG\r\n" flow ) ;
  let expect_disconnected = function
    | Error (R.Error.Connection _) ->
        ()
    | _ ->
        failwith "expected a disconnected client"
  in
  let pop =
    Eio.Fiber.fork_promise ~sw (fun () -> R.blpop client ["queue"] ~timeout:0.)
  in
  Eio.Promise.await blocked ;
  let queued = Eio.Fiber.fork_promise ~sw (fun () -> R.ping client) in
  R.disconnect client ;
  R.disconnect client ;
  expect_disconnected (Eio.Promise.await_exn pop) ;
  expect_disconnected (Eio.Promise.await_exn queued) ;
  expect_disconnected (R.ping client) ;
  expect "PONG" (R.ping other)

let run run_case = run_case commands ; run_case disconnect
