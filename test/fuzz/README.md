# Fuzz testing

This part of the codebase is experimental, and only exists to help detect bugs.  It does NOT set the tone for quality, conciseness, or any property of code that actually runs during production.


To create a new seed run:

```sh
dune build @fuzz
```

To replay a long run, pass an explicit seed:

```sh
dune exec test/fuzz/codec_properties.exe -- --long --seed 12345
```
