module R = Redis_eio

let ok = function Ok v -> v | Error e -> failwith (R.Error.to_string e)

let expect expected response = assert (ok response = expected)

let live_commands url env sw =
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

let () =
  match Sys.argv with
  | [|_; url|] ->
      Eio_main.run (fun env ->
          Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
              Eio.Switch.run (live_commands url env) ) )
  | _ ->
      Printf.eprintf "Usage: %s <disposable-redis-url>\n" Sys.argv.(0) ;
      exit 2
