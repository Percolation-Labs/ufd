open Ufd_core
open Lwt.Syntax

let exporter base path payload =
  let variable =
    if path = "/v1/traces" then "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"
    else "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"
  in
  match Sys.getenv_opt variable with
  | Some url -> Otlp.http url "" payload
  | None -> Otlp.http base path payload

let send = Option.map exporter (Sys.getenv_opt "OTEL_EXPORTER_OTLP_ENDPOINT")

(* Keep instrumenting when there is no local collector. Give it time to
   start before the next attempt instead of warning twice on every turn. *)
let server_exporter () =
  let local = exporter "http://127.0.0.1:4318" in
  match
    ( send,
      Sys.getenv_opt "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT",
      Sys.getenv_opt "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT" )
  with
  | Some f, _, _ -> f
  | None, None, None ->
      let retry = ref 0. in
      fun path payload ->
        if Otel.now () < !retry then Lwt.return_unit
        else
          Lwt.catch
            (fun () -> local path payload)
            (function
              | Lwt.Canceled -> Lwt.fail Lwt.Canceled
              | _ ->
                  if Otel.now () >= !retry then
                    prerr_endline
                      "No OTLP collector at 127.0.0.1:4318. Continuing locally.";
                  retry := Otel.now () +. 30.;
                  Lwt.return_unit)
  | _ -> local

let db = Journal_store.default ()

let provider () =
  match
    (Sys.getenv_opt "EVALUATOR_URL", Sys.getenv_opt "UFD_DECISION_MODEL")
  with
  | Some url, None -> Providers.Evaluator.live url
  | None, Some model ->
      Json.require (String.trim model <> "");
      Providers.Evaluator.jev ~key:(Sys.getenv "JEV_API_KEY") ~model
  | Some _, Some _ -> Json.fail "conflicting_evaluators"
  | None, None -> Finance.fake 0.85

let writer () =
  Option.map
    (fun model ->
      Providers.Openai.responses ~instructions:Finance.instructions
        ~key:(Sys.getenv "OPENAI_API_KEY")
        ~model)
    (Sys.getenv_opt "UFD_OPENAI_MODEL")

let setup ctx =
  let provider = provider () and writer = writer () in
  let* doc = Journal_store.read db ctx "decision" Finance.decision_name in
  let* doc =
    if doc <> `Null then Lwt.return doc
    else
      let d = Finance.definition () in
      ignore (Finance.create db provider d);
      let* _ =
        Journal_store.append db ctx
          [ Journal_store.row "decision" Finance.decision_name "" d ]
      in
      Journal_store.read db ctx "decision" Finance.decision_name
  in
  Lwt.return
    (Finance.create ?writer
       ~retain:(Sys.getenv_opt "STORE_LARGE_TOOL_RESULTS" = Some "true")
       db provider doc)

let traced f = Lwt_main.run (Otel.trace ?send f)

let configured_provider ctx q =
  if
    Sys.getenv_opt "UFD_DECISION_MODEL" = None
    && Sys.getenv_opt "EVALUATOR_URL" = None
  then Json.fail "missing_evaluator";
  provider () ctx q

let inspect path input mode =
  let tree = Decision.compile (Json.from_file path)
  and data = Json.from_file input in
  let run ctx =
    match mode with
    | "evaluate", _ -> Decision.evaluate ctx configured_provider tree data
    | "replay", _ -> Decision.replay_trace ctx tree data
    | _, file -> Decision.simulate ctx tree data (Json.from_file file)
  in
  print_endline (Json.pretty_to_string (traced run))

let () =
  try
    match Array.to_list Sys.argv with
    | [ _; "install" ] -> Lwt_main.run (Journal_store.install ())
    | [ _; "validate"; path ] ->
        print_endline (Decision.name (Decision.compile (Json.from_file path)))
    | [ _; (("evaluate" | "replay") as cmd); path; input ] ->
        inspect path input (cmd, "")
    | [ _; "simulate"; path; input; thresholds ] ->
        inspect path input ("simulate", thresholds)
    | [ _; "demo" ] ->
        let result =
          traced (fun ctx ->
              let* t = setup ctx in
              Agent.run t ctx ~thread:"demo" ~id:(Json.random 16)
                ~input:Finance.question)
        in
        print_endline (Json.pretty_to_string result)
    | ([ _; "serve" ] | [ _; "serve"; "--finance" ]) as args ->
        let send = server_exporter () in
        let port =
          Option.fold ~none:8080 ~some:int_of_string (Sys.getenv_opt "PORT")
        in
        Dream.run ~interface:"127.0.0.1" ~port
          (Startup.handler ~send ~port
             ~finance_only:(List.mem "--finance" args)
             ~db ~setup)
    | _ ->
        prerr_endline
          "ufd install | validate FILE | evaluate FILE INPUT | replay FILE \
           TRACE | simulate FILE TRACE THRESHOLDS | demo | serve [--finance]";
        exit 2
  with
  | Json.Invalid code ->
      prerr_endline code;
      exit 1
  | _ ->
      prerr_endline
        "Operation failed. Check configuration, database and definition.";
      exit 1
