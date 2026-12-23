open Ufd_core.Json
open Lwt.Syntax

let index (t : Ast.t) evaluation =
  if t.format = 2 && get evaluation "definition" <> `String t.digest then
    fail "definition_mismatch";
  let rows =
    match get evaluation "nodes" with
    | `List nodes -> List.map (fun n -> (string n "id", n)) nodes
    | _ -> fail "invalid_trace"
  in
  if List.sort compare (List.map fst rows) <> List.sort compare t.ids then
    fail "invalid_trace";
  rows

let outcomes rows =
  List.filter_map
    (fun (id, n) ->
      match (Util.member "skipped" n, Util.member "outcome" n) with
      | `Bool true, `Null -> None
      | `Null, ((`Bool _ | `String _ | `Assoc _ | `Float _ | `Int _) as v) ->
          Some (id, sort v)
      | _ -> fail "invalid_trace")
    rows

let details rows =
  List.map
    (fun (id, n) ->
      (id, sort (`Assoc (List.remove_assoc "elapsed_us" (fields n)))))
    rows

let check ctx t evaluation =
  let rows = index t evaluation in
  let* result = Interpreter.recorded ctx t rows [] in
  if
    (t.format = 2 && details rows <> details (index t result))
    || outcomes rows <> outcomes (index t result)
    || get evaluation "outcome" <> get result "outcome"
  then fail "trace_mismatch";
  Lwt.return result

let simulate ctx (t : Ast.t) evaluation thresholds =
  let overrides =
    List.map
      (fun (id, value) ->
        if not (List.mem id t.thresholds) then fail "unknown_threshold";
        (id, prob value))
      (fields thresholds)
  in
  require (overrides <> []);
  let* _ = check ctx t evaluation in
  let rows = index t evaluation in
  let* alternative = Interpreter.recorded ctx t rows overrides in
  let previous = outcomes rows and now = outcomes (index t alternative) in
  let changed =
    List.filter_map
      (fun id ->
        let before = List.assoc_opt id previous
        and after = List.assoc_opt id now in
        if before = after then None
        else
          Some
            (`Assoc
               [
                 ("id", `String id);
                 ("before", Option.value ~default:`Null before);
                 ("after", Option.value ~default:`Null after);
               ]))
      t.ids
  in
  Lwt.return
    (`Assoc
       [
         ("original", get evaluation "outcome");
         ("thresholds", thresholds);
         ("changes", `List changed);
         ("simulation", alternative);
       ])
