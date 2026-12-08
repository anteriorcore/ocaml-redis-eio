val parse : string -> ((string, string) Hashtbl.t, string) result
(** Parse one line of space-separated [key=value] fields. Repeated spaces are
    ignored. Keys must be nonempty. Values may be empty or contain [=]. If a
    key occurs more than once, its last value wins. *)
