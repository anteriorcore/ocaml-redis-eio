module R = Redis_eio

let ok = function Ok v -> v | Error e -> failwith (R.Error.to_string e)

let expect expected response = assert (ok response = expected)

let test_argument_errors client key =
  let expect_server_error = function
    | Error (R.Error.Server {code= "ERR"; _}) ->
        ()
    | _ ->
        failwith "expected Redis to reject the command arguments"
  in
  expect_server_error (R.del client []) ;
  List.iter
    (fun push -> expect_server_error (push client key []))
    [R.lpush; R.rpush] ;
  List.iter
    (fun pop -> expect_server_error (pop client key ~count:(-1)))
    [R.lpop_count; R.rpop_count] ;
  List.iter
    (fun pop ->
      expect_server_error (pop client [] ~timeout:0.) ;
      expect_server_error (pop client [key] ~timeout:Float.nan) ;
      expect_server_error (pop client [key] ~timeout:Float.infinity) ;
      match pop client [key] ~timeout:(-0.0005) with
      | Error (R.Error.Invalid_argument _) ->
          ()
      | _ ->
          failwith "expected local rejection of negative timeout" )
    [R.blpop; R.brpop]

let test_client_list client =
  let has_client =
    List.exists (fun (c : R.client_info) -> c.id > 0L && c.addr <> "")
  in
  assert (has_client (ok (R.client_list client))) ;
  assert (has_client (ok (R.client_list ~filter:(Type Normal) client))) ;
  expect [] (R.client_list ~filter:(Ids [Int64.max_int]) client)

let test_pop_wait_and_wake clock client command pop key values =
  let waiter_count = List.length values in
  expect 0L (R.llen client key) ;
  (* CLIENT LIST is local to the node on which the pop blocks. *)
  let control = R.Standalone (ok (R.node_of_key client key)) in
  let blocked_ids () =
    ok (R.client_list control)
    |> List.filter_map (fun (c : R.client_info) ->
        if c.cmd = command && String.contains c.flags 'b' then Some c.id
        else None )
  in
  let already_blocked = blocked_ids () in
  let rec wait_for_consumers () =
    let newly_blocked =
      List.filter (fun id -> not (List.mem id already_blocked)) (blocked_ids ())
    in
    if List.length newly_blocked < waiter_count then (
      Eio.Time.sleep clock 0.01 ; wait_for_consumers () )
  in
  let consume _ =
    match ok (pop client [key] ~timeout:0.) with
    | Some (popped_key, value) when popped_key = key ->
        value
    | _ ->
        failwith (command ^ " did not return a value from the expected key")
  in
  let produce () =
    wait_for_consumers () ;
    expect (Int64.of_int waiter_count) (R.rpush control key values)
  in
  let received, () =
    Eio.Time.with_timeout_exn clock 5. (fun () ->
        Eio.Fiber.pair (fun () -> Eio.Fiber.List.map consume values) produce )
  in
  assert (List.sort String.compare received = List.sort String.compare values)

let test_blocking_pop client pop a b c ~from_b ~from_a =
  expect 2L (R.rpush client a ["1"; "2"]) ;
  expect 2L (R.rpush client b ["3"; "4"]) ;
  let keys = [b; a] in
  let expect_pop key value =
    expect (Some (key, value)) (pop client keys ~timeout:1.)
  in
  List.iter (expect_pop b) from_b ;
  List.iter (expect_pop a) from_a ;
  expect None (pop client keys ~timeout:0.1) ;
  expect 1L (R.rpush client c ["1"]) ;
  expect (Some (c, "1")) (pop client [c] ~timeout:1.)

let test_blpop client a b c =
  test_blocking_pop client R.blpop a b c ~from_b:["3"; "4"] ~from_a:["1"; "2"]

let test_brpop client a b c =
  test_blocking_pop client R.brpop a b c ~from_b:["4"; "3"] ~from_a:["2"; "1"]

let test_lpop_count client key =
  expect 3L (R.rpush client key ["1"; "2"; "3"]) ;
  expect (Some ["1"; "2"]) (R.lpop_count client key ~count:2) ;
  expect (Some ["3"]) (R.lpop_count client key ~count:1) ;
  expect None (R.lpop client key) ;
  expect None (R.lpop_count client key ~count:3)

let test_rpop_count client key =
  expect 3L (R.rpush client key ["1"; "2"; "3"]) ;
  expect (Some ["3"; "2"]) (R.rpop_count client key ~count:2) ;
  expect (Some ["1"]) (R.rpop_count client key ~count:1) ;
  expect None (R.rpop client key) ;
  expect None (R.rpop_count client key ~count:3)

let test_delete_with_multiple_keys client a b =
  expect () (R.set client a "foo") ;
  expect () (R.set client b "bar") ;
  expect 2L (R.del client [a; b]) ;
  expect None (R.get client a) ;
  expect None (R.get client b)

let fresh_key_prefix () =
  Printf.sprintf "redis-eio-test:{%08x}:"
    (Random.State.bits (Random.State.make_self_init ()))

let test_queue_stress ~mode url env =
  let workers_per_side = 50 and values_per_worker = 1_000 in
  let key = fresh_key_prefix () ^ "queue" in
  let sum = Atomic.make 0 in
  Eio.Switch.run (fun sw ->
      let client = ok (R.create ~sw ~net:env#net ~mode ~pool_size:100 url) in
      let consume () =
        for _i = 1 to values_per_worker do
          match ok (R.blpop client [key] ~timeout:0.) with
          | Some (k, value) when k = key ->
              ignore (Atomic.fetch_and_add sum (int_of_string value))
          | _ ->
              failwith "BLPOP did not return a value from the stress queue"
        done
      in
      let produce id () =
        for i = 0 to values_per_worker - 1 do
          let value = string_of_int ((id * values_per_worker) + i) in
          ignore (ok (R.rpush client key [value]))
        done
      in
      Fun.protect
        ~finally:(fun () -> ignore (R.del client [key]))
        (fun () ->
          Eio.Switch.run (fun workers ->
              for id = 0 to workers_per_side - 1 do
                Eio.Fiber.fork ~sw:workers consume ;
                Eio.Fiber.fork ~sw:workers (produce id)
              done ) ) ) ;
  let expected = 1_249_975_000 and actual = Atomic.get sum in
  if actual <> expected then
    failwith
      (Printf.sprintf "Queue sum: expected %d, received %d" expected actual)

let live_commands ~mode url env sw =
  let value = "a\000\r\nb" in
  let blpop_values = [value; "second"; "third"; "fourth"] in
  (* Each blocked consumer holds a connection. Reserve one for the producer. *)
  let pool_size = List.length blpop_values + 1 in
  let client = ok (R.create ~sw ~net:env#net ~mode ~pool_size url) in
  let prefix = fresh_key_prefix () in
  let key = prefix ^ "counter" and list = prefix ^ "list" in
  let a = prefix ^ "a" and b = prefix ^ "b" and c = prefix ^ "c" in
  Fun.protect
    ~finally:(fun () -> ignore (R.del client [key; list; a; b; c]))
    (fun () ->
      expect "PONG" (R.ping client) ;
      expect value (R.ping ~message:value client) ;
      test_client_list client ;
      test_argument_errors client key ;
      expect None (R.get client key) ;
      expect () (R.set client key value) ;
      expect (Some value) (R.get client key) ;
      expect () (R.set client key "9007199254740992") ;
      expect 9007199254740993L (R.incr client key) ;
      expect R.No_expiry (R.ttl client key) ;
      expect true (R.expire client key ~seconds:60) ;
      ( match ok (R.ttl client key) with
      | R.Expiry seconds ->
          assert (seconds > 0 && seconds <= 60)
      | _ ->
          failwith "expected TTL to return the remaining seconds" ) ;
      expect true (R.pexpire client key ~milliseconds:0) ;
      expect R.No_key (R.ttl client key) ;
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
      let clock = env#clock in
      test_pop_wait_and_wake clock client "blpop" R.blpop list blpop_values ;
      test_pop_wait_and_wake clock client "brpop" R.brpop list [value] ;
      expect None (R.brpop client [list] ~timeout:0.05) ;
      expect 1L (R.rpush client list ["x"]) ;
      expect (Some (list, "x")) (R.brpop client [list] ~timeout:0.) ;
      expect 1L (R.incr client key) ;
      expect 1L (R.del client [key; list]) ;
      test_blpop client a b c ;
      test_brpop client a b c ;
      test_lpop_count client a ;
      test_rpop_count client a ;
      test_delete_with_multiple_keys client a b )

let () =
  let cluster = ref false and url = ref None in
  let options = [("--cluster", Arg.Set cluster, "Use Redis cluster mode")] in
  let usage =
    Printf.sprintf "Usage: %s [--cluster] <disposable-redis-url>" Sys.argv.(0)
  in
  let set_url value =
    match !url with
    | None ->
        url := Some value
    | Some _ ->
        raise (Arg.Bad "expected a single Redis URL")
  in
  Arg.parse options set_url usage ;
  match !url with
  | Some url ->
      let mode = if !cluster then R.Cluster else R.Direct in
      Eio_main.run (fun env ->
          Eio.Time.with_timeout_exn env#clock 10. (fun () ->
              Eio.Switch.run (live_commands ~mode url env) ) ;
          test_queue_stress ~mode url env )
  | None ->
      Arg.usage options usage ; exit 2
