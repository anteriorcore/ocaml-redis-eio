let () =
  Codec_test.run () ;
  Eio_main.run (fun env ->
      let run test =
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
            Eio.Switch.run (test env) )
      in
      run Commands_test.run ; run Cluster_test.run )
