let () =
  Codec_test.run () ;
  Eio_main.run (fun env ->
      let run_case test =
        Eio.Time.with_timeout_exn env#clock 10. (fun () ->
            Eio.Switch.run (test env) )
      in
      Commands_test.run run_case ; Cluster_test.run run_case )
