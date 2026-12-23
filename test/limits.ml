(* Use parser locations so nested definitions and intervening comments count. *)
let check_location file (loc : Location.t) =
  let first = loc.loc_start.pos_lnum in
  let lines = loc.loc_end.pos_lnum - first + 1 in
  if lines > 40 then
    failwith (Printf.sprintf "%s:%d spans %d lines (limit 40)" file first lines)

let check file =
  let base = Ast_iterator.default_iterator in
  let iterator =
    {
      base with
      value_binding =
        (fun self v ->
          (match v.pvb_expr.pexp_desc with
          | Pexp_function _ -> check_location file v.pvb_loc
          | _ -> ());
          base.value_binding self v);
      expr =
        (fun self e ->
          (match e.pexp_desc with
          | Pexp_function _ -> check_location file e.pexp_loc
          | _ -> ());
          base.expr self e);
    }
  in
  let lexbuf =
    Lexing.from_string (In_channel.with_open_bin file In_channel.input_all)
  in
  Location.init lexbuf file;
  iterator.structure iterator (Parse.implementation lexbuf)

let () = Array.iteri (fun i path -> if i > 0 then check path) Sys.argv
