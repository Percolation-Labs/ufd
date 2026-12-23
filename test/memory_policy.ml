open Ufd
open Lwt.Syntax

let policy =
  Decision.compile (Json.from_file "../examples/memory/admission.json")

let no_model _ _ = failwith "memory admission must not call a model"

let check ctx (source, personal, age, quality, expected) =
  let input =
    `Assoc
      [
        ("has_source", `Bool source);
        ("personal", `Bool personal);
        ("age_days", `Int age);
        ("quality", `Int quality);
      ]
  in
  let* trace = Decision.evaluate ctx no_model policy input in
  assert (Json.string trace "outcome" = expected);
  let+ replayed = Decision.replay_trace ctx policy trace in
  assert (Json.string replayed "outcome" = expected)

let () =
  Lwt_main.run
    (Otel.trace (fun ctx ->
         Lwt_list.iter_s (check ctx)
           [
             (true, false, 30, 80, "retain_candidate");
             (false, false, 0, 100, "reject");
             (true, true, 0, 100, "human_review");
             (true, false, 31, 100, "human_review");
             (true, false, -1, 100, "human_review");
             (true, false, 0, 79, "human_review");
           ]));
  print_endline "Memory admission boundaries and model-free replay passed"
