# redis-eio

A Redis client for OCaml in Eio.  Supports TLS and clusters.

## Usage

Add `redis-eio` to your Dune libraries.

```ocaml
let ( let* ) = Result.bind

let run env =
  Redis_eio.with_client ~net:env#net ~mode:Direct "redis://localhost:6379"
  @@ fun r ->
  let* () = Redis_eio.set r "counter" "41" in
  Redis_eio.incr r "counter"

let () =
  match Eio_main.run run with
  | Ok count -> Printf.printf "%Ld\n" count
  | Error e -> prerr_endline (Redis_eio.Error.to_string e)
```

Use `~mode:Cluster` for clusters.

Use `rediss://some.host.example:4321` for TLS. Supply `~authenticator` to configure private trust roots.

## Connection pooling

Operations transparently lease a connection from a connection pool until a result is received. The default pool size is eight connections per node. `with_client` closes the sockets when its callback returns or raises. Use `Redis_eio.create ~sw` to tie the client to an existing switch.

## Verification

```sh
dune build @install
dune runtest
```

`dune runtest` runs the unit tests, including 200 fixed-seed cases per RESP3 codec property. For 10,000 cases per property with a fresh seed, run the fuzz suite.

```sh
dune build @fuzz
```

To replay a long run, replace `12345` with the seed printed by QCheck.

```sh
dune exec test/fuzz/codec_properties.exe -- --long --seed 12345
```

To run the integration tests, pass the URL of a disposable Redis instance.

```sh
dune exec test/integration/integration_test.exe -- redis://localhost:6379
```

To start a local redis server, run:

```sh
nix run .#redis
```

## License

Licensed under GPLv3.  See LICENSE for details.
