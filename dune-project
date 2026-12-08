(lang dune 3.24)

(name redis-eio)

(authors "Anterior <tech@anterior.com>")

(license GPL-3.0-or-later)

(package
 (name redis-eio)
 (synopsis "Pooled RESP3 Redis client for Eio")
 (depends
  (ocaml (>= 5.5.0))
  relocatable
  ca-certs
  domain-name
  eio
  (eio_main :with-test)
  ipaddr
  mirage-crypto-rng
  pcrc
  ppx_inline_test_nobase
  (qcheck-core (and :with-test (>= 0.90)))
  tls
  (tls-eio (>= 2.1.4))
  (uri (>= 4.4.0))
  x509))
