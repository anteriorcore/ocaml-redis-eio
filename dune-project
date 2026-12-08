(lang dune 3.24)

(name my_app)

(authors "Anterior <tech@anterior.com>")

(license LICENSE)

(package
 (name my_app)
 (depends
  (ocaml
   (>= 5.5.0))
  relocatable
  ; keep-sorted start
  (alcotest :with-test)
  core
  core_unix
  eio_main
  ; keep-sorted end
  ))
