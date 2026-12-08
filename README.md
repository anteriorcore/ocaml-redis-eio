# redis-eio

A Redis client for OCaml in Eio.  Supports TLS and clusters.

## Usage

Add `redis-eio` to your Dune libraries.

```ocaml
let ( let* ) = Result.bind

let run env sw =
  let* client =
    Redis_eio.create ~sw ~net:(Eio.Stdenv.net env) ~mode:Direct
      "redis://localhost:6379"
  in
  let* () = Redis_eio.set client "counter" "41" in
  Redis_eio.incr client "counter"

let () =
  match Eio_main.run (fun env -> Eio.Switch.run (run env)) with
  | Ok count -> Printf.printf "%Ld\n" count
  | Error e -> prerr_endline (Redis_eio.Error.to_string e)
```

Use `~mode:Cluster` for clusters.

Use `rediss://some.host.example:4321` for TLS. Supply `~authenticator` to configure private trust roots.

## Commands and connections

The [public interface](lib/redis_eio.mli) includes all command signatures. Missing values and blocking-pop timeouts return `Ok None`. Redis integer replies use `int64`, and expiry commands return a boolean indicating whether Redis applied the expiry.

Share a client across fibers within its switch. The default pool size is eight connections per node. A blocking pop holds one lease until it completes, so allow capacity for a producer if it uses the same client. When the pool is full, callers wait for a lease. The switch closes the sockets when it exits.

Server, protocol, connection, TLS, and configuration errors use `result`. After a lost connection the server may already have applied the command. The client discards that socket and returns the error without replaying the request. Eio cancellation propagates after the interrupted lease is cleaned up.

## Verification

```sh
dune build @install
dune runtest
```

`dune runtest` runs only the unit tests. To run the integration tests, pass the URL of a disposable Redis instance.

```sh
dune exec test/integration/integration_test.exe -- redis://localhost:6379
```

To start a local redis server, run:

```sh
nix run .#redis
```
