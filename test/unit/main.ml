let () =
  Codec_test.run () ;
  Eio_main.run (fun env ->
      let run test =
        Eio.Time.with_timeout_exn env#clock 10. (fun () ->
            Eio.Switch.run (test env) )
      in
      run Commands_test.run ;
      run Commands_test.disconnect ;
      run Cluster_test.failed_discovery ;
      run Cluster_test.run )
