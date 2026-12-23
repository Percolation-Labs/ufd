open Ufd_core.Json

type t = Ast.t

type query = Interpreter.query = {
  question : string;
  labels : string list;
  evidence : string;
}

type provider = Interpreter.provider

let name (t : t) = t.name
let outputs (t : t) = t.outputs
let inputs (t : t) = t.inputs
let compile = Compiler.compile
let evaluate = Interpreter.evaluate

let replay evaluation =
  let judgments =
    match get evaluation "nodes" with
    | `List nodes ->
        List.filter_map
          (fun n ->
            match List.assoc_opt "outcome" (fields n) with
            | Some (`Assoc _ as j)
              when not (List.mem_assoc "reference" (fields n)) ->
                Some j
            | _ -> None)
          nodes
    | _ -> fail "invalid_trace"
  in
  let rest = ref judgments in
  fun _ _ ->
    match !rest with
    | [] -> fail "missing_judgment"
    | j :: js ->
        rest := js;
        Lwt.return j

let replay_trace = Replay.check
let simulate = Replay.simulate
