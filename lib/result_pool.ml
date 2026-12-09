type ('a, 'e) t =
  {pool: ('a, 'e) result option ref Eio.Pool.t; dispose: 'a -> unit}

let create ?(dispose = fun _ -> ()) n create =
  let dispose' x = match !x with Some (Ok v) -> dispose v | _ -> ()
  and create () = ref (Some (create ()))
  and validate v = match !v with Some (Ok _) -> true | _ -> false in
  {pool= Eio.Pool.create ~dispose:dispose' ~validate n create; dispose}

let use t f =
  let ( let* ) = Result.bind in
  Eio.Pool.use t.pool
  @@ fun wrap ->
  let deopt =
    match !wrap with Some x -> x | _ -> failwith "Invariant violated"
  in
  wrap := None ;
  let* inner = deopt in
  Fun.protect
    ~finally:(fun () -> if Option.is_none !wrap then t.dispose inner)
    (fun () ->
      let reuse, res = f inner in
      if reuse then wrap := Some (Ok inner) ;
      res )
