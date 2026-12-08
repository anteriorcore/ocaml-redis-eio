let parse line =
  let tokens = String.split_on_char ' ' line in
  let fields = Hashtbl.create (List.length tokens) in
  let rec add_fields = function
    | [] ->
        Ok fields
    | "" :: rest ->
        add_fields rest
    | token :: rest -> (
      match String.index_opt token '=' with
      | None | Some 0 ->
          Error "expected a key=value field"
      | Some i ->
          let key = String.sub token 0 i in
          let value = String.sub token (i + 1) (String.length token - i - 1) in
          Hashtbl.replace fields key value ;
          add_fields rest )
  in
  add_fields tokens

let%test "repeated fields use the last value" =
  match parse " name=old  name=a=b " with
  | Ok fields ->
      Hashtbl.length fields = 1 && Hashtbl.find_opt fields "name" = Some "a=b"
  | Error _ ->
      false

let%test "reject malformed fields" =
  List.for_all (fun line -> Result.is_error (parse line)) ["a=b broken"; "=x"]
