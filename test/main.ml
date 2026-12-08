let () =
  let redis_url =
    match Array.to_list Sys.argv with
    | [_] ->
        None
    | [_; url] ->
        Some url
    | _ ->
        failwith "expected zero arguments or a disposable Redis URL"
  in
  Codec_test.run () ;
  Eio_main.run (fun env ->
      let run test =
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
            Eio.Switch.run (test env) )
      in
      run Commands_test.run ;
      run Cluster_test.run ;
      Option.iter (fun url -> run (Commands_test.live_commands url)) redis_url )
