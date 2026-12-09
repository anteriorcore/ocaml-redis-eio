(* Two scripted Redis nodes check the exact connection and command order during
   discovery and migration. The test uses real Eio TCP connections. *)
let blob s = Printf.sprintf "$%d\r\n%s\r\n" (String.length s) s

let number i = Printf.sprintf ":%d\r\n" i

let array items =
  Printf.sprintf "*%d\r\n%s" (List.length items) (String.concat "" items)

let hello = (["HELLO"; "3"], "%1\r\n+proto\r\n:3\r\n")

let listen ~sw net =
  let socket =
    Eio.Net.listen ~sw ~backlog:4 net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) ->
      (socket, port)
  | _ ->
      failwith "expected TCP"

let serve ?blocked_request ~sw socket script =
  Eio.Fiber.fork ~sw (fun () ->
      let flow, _ = Eio.Net.accept ~sw socket in
      let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
      let read command =
        let expected = array (List.map blob command) in
        let actual = Eio.Buf_read.take (String.length expected) reader in
        if actual <> expected then
          failwith (Printf.sprintf "expected %S, got %S" expected actual)
      in
      List.iter
        (fun (command, reply) ->
          read command ;
          Eio.Flow.copy_string reply flow )
        script ;
      Option.iter
        (fun (command, received) ->
          read command ;
          Eio.Promise.resolve received () )
        blocked_request ;
      Eio.Buf_read.end_of_input reader )

let ok = function
  | Ok v ->
      v
  | Error e ->
      failwith (Redis_eio.Error.to_string e)

let failed_discovery env sw =
  let net = env#net in
  let socket, port = listen ~sw net in
  serve ~sw socket [hello; (["CLUSTER"; "SLOTS"], "+OK\r\n")] ;
  let url = Printf.sprintf "redis://127.0.0.1:%d" port in
  match Redis_eio.create ~sw ~net ~mode:Cluster url with
  | Error (Redis_eio.Error.Protocol _) ->
      ()
  | _ ->
      failwith "expected malformed cluster discovery to fail"

let disconnect ~sw client key blocked =
  let get () = Redis_eio.get client key in
  let pending = Eio.Fiber.fork_promise ~sw get in
  Eio.Promise.await blocked ;
  Redis_eio.disconnect client ;
  let expect_disconnected = function
    | Error (Redis_eio.Error.Connection _) ->
        ()
    | _ ->
        failwith "expected a disconnected cluster"
  in
  expect_disconnected (Eio.Promise.await_exn pending) ;
  expect_disconnected (Redis_eio.ping client) ;
  expect_disconnected (get ())

let routing_and_disconnect env sw =
  let net = env#net in
  let seed, seed_port = listen ~sw net in
  let target, target_port = listen ~sw net in
  let range lo hi port =
    array [number lo; number hi; array ["_\r\n"; number port; blob "primary-id"]]
  in
  (* "foo" hashes to 12182. CRC-16/XMODEM of "123456789" is 0x31c3. *)
  let ranges =
    array
      [ range 0 12181 seed_port
      ; range 12182 12182 target_port
      ; range 12183 16383 seed_port ]
  in
  let a = "a{123456789}" and b = "b{123456789}" in
  let get = ["GET"; a] in
  let redirect kind port = Printf.sprintf "-%s 12739 :%d\r\n" kind port in
  let ask = (get, redirect "ASK" target_port) in
  let asking = (["ASKING"], "+OK\r\n") in
  let found = (get, blob "value") in
  serve ~sw seed
    [ hello
    ; (["CLUSTER"; "SLOTS"], ranges)
    ; ask
    ; ask
    ; (get, redirect "MOVED" target_port) ] ;
  let blocked, signal_blocked = Eio.Promise.create () in
  serve ~sw ~blocked_request:(get, signal_blocked) target
    ( [ hello
      ; (["GET"; "foo"], "_\r\n")
      ; ( ["DEL"; "foo"; a]
        , "-CROSSSLOT Keys in request don't hash to the same slot\r\n" )
      ; asking
      ; found
      ; asking
      ; found
      ; found
      ; found
      ; (["DEL"; a; b], number 2) ]
    @ List.init 6 (fun _ -> (get, redirect "MOVED" target_port)) ) ;
  let url = Printf.sprintf "redis://127.0.0.1:%d" seed_port in
  let client = ok (Redis_eio.create ~sw ~net ~mode:Cluster ~pool_size:1 url) in
  assert (ok (Redis_eio.get client "foo") = None) ;
  assert (Redis_eio.del client ["foo"; a] = Error Redis_eio.Error.Cross_slot) ;
  for _ = 1 to 4 do
    assert (ok (Redis_eio.get client a) = Some "value")
  done ;
  assert (ok (Redis_eio.del client [a; b]) = 2L) ;
  assert (Redis_eio.get client a = Error (Redis_eio.Error.Too_many_redirects 5)) ;
  disconnect ~sw client a blocked

let run run_case =
  run_case failed_discovery ;
  run_case routing_and_disconnect
