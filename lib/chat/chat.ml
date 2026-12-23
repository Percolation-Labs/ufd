open Ufd_core
open Json
open Lwt.Syntax
module Ports = Ports

let save = Catalog.save
let save_skill = Ontology.save_skill
let sync_tools = Ontology.sync_tools
let resolve_agent = Ontology.resolve_json
let dependents = Ontology.dependents
let patch = Catalog.patch
let page = Catalog.page
let fetch = Catalog.fetch

let decision_def doc =
  match Util.member "definition" doc with `Assoc _ as d -> d | _ -> doc

let save_decision_model t ctx existing j =
  let def = decision_def j in
  ignore (Decision.compile def);
  let name = string def "name" in
  Id.validate name;
  Option.iter (fun n -> require (n = name)) existing;
  let rev =
    match existing with
    | None -> 1
    | Some _ ->
        require (Catalog.version j > 0);
        Catalog.version j + 1
  in
  let doc =
    match Util.member "definition" j with
    | `Assoc _ ->
        Catalog.put j [ ("name", `String name); ("version", `Int rev) ]
    | _ ->
        `Assoc
          [ ("name", `String name); ("version", `Int rev); ("definition", def) ]
  in
  let* () =
    Catalog.commit t ctx [ Journal_store.row ~rev "decision_model" name "" doc ]
  in
  Lwt.return doc

let evaluate_decision_model ?evaluator t ctx name input =
  let* doc = fetch t ctx "decision_model" name in
  let tree = Decision.compile (decision_def doc) in
  let provider = Option.value evaluator ~default:Approval.local_only in
  Decision.evaluate ctx provider tree input

let messages t ctx thread =
  let* _ = fetch t ctx "chat" thread in
  let* past = Journal_store.history t.Ports.db ctx thread in
  Lwt.return (Util.to_list past)

let replay t ctx ~emit run =
  if string run "status" = "running" then fail "conflict";
  let* history = messages t ctx (string run "thread_id") in
  let current =
    List.filter (fun m -> get m "run_id" = get run "run_id") history
  in
  let* current = Lwt_list.map_s (Catalog.hydrate t ctx) current in
  let* () =
    Lwt_list.iter_s emit
      (List.concat_map (Transcript.events (get run "custom_event")) current)
  in
  Lwt.return run

let user_message j resume =
  let id = string j "idempotency_key" in
  match (Util.member "input" j, resume) with
  | `String s, `Null ->
      require (String.trim s <> "" && String.length s <= 8192);
      let mid =
        match Util.member "message_id" j with
        | `Null -> "user_" ^ String.sub (sha id) 7 32
        | m -> str m
      in
      Id.validate mid;
      [ Transcript.text "user" mid s ]
  | `Null, `List [ _ ] -> []
  | _ -> fail "invalid_turn"

let run ?(emit = fun _ -> Lwt.return_unit) ?(authorized = false) ?evaluator t
    ctx name j =
  Otel.span ctx Run @@ fun ctx ->
  let id = string j "idempotency_key" in
  let thread = Id.chat j id in
  Id.validate thread;
  Id.validate name;
  Id.validate id;
  let resume = match Util.member "resume" j with `List [] -> `Null | r -> r in
  let user = user_message j resume in
  let fingerprint =
    sha (to_string (`List [ `String name; `String thread; `List user; resume ]))
  in
  let* old = Catalog.read t ctx "chat_run" id in
  if old <> `Null then (
    if string old "fingerprint" <> fingerprint then fail "conflict";
    replay t ctx ~emit old)
  else
    let* turn, decision =
      Turns.start t ctx ~emit ~authorized name thread id fingerprint user resume
    in
    Engine.run ?evaluator turn decision

let snapshot t ctx run =
  let* history = messages t ctx (string run "thread_id") in
  let* rows = Lwt_list.map_s (Catalog.hydrate t ctx) history in
  Lwt.return (`List (List.map Transcript.public rows))

let ag_event typ fields = `Assoc (("type", `String typ) :: fields)

let ag_terminal emit t ctx run =
  let* snap = snapshot t ctx run in
  let* () = emit (ag_event "MESSAGES_SNAPSHOT" [ ("messages", snap) ]) in
  let* () =
    emit (ag_event "STATE_SNAPSHOT" [ ("snapshot", get run "state") ])
  in
  if string run "status" = "failed" then
    emit (ag_event "RUN_ERROR" [ ("message", `String "execution_failed") ])
  else
    let outcome =
      match get run "pending" with
      | `Null -> `Assoc [ ("type", `String "success") ]
      | pending ->
          `Assoc
            [ ("type", `String "interrupt"); ("interrupts", `List [ pending ]) ]
    in
    emit
      (ag_event "RUN_FINISHED"
         [
           ("threadId", get run "thread_id");
           ("runId", get run "run_id");
           ("outcome", outcome);
           ("result", get run "status");
         ])

let ag_execute ?evaluator ~emit ~authorized t ctx name j id thread =
  let base =
    [ ("thread_id", `String thread); ("idempotency_key", `String id) ]
  in
  let invoke fields =
    run ~emit ~authorized ?evaluator t ctx name (`Assoc (fields @ base))
  in
  match
    (Util.member "resume" j, List.rev (Util.to_list (get j "messages")))
  with
  | (`Null | `List []), [] ->
      let* r = fetch t ctx "chat_run" id in
      require (string r "thread_id" = thread && string r "agent" = name);
      replay t ctx ~emit r
  | (`Null | `List []), m :: _ ->
      require (string m "role" = "user");
      invoke [ ("input", get m "content"); ("message_id", get m "id") ]
  | resume, _ -> invoke [ ("resume", resume) ]

let stream_ag_ui ?(authorized = false) ?evaluator t ctx name j =
  let id = string j "runId" in
  let thread = Id.chat j id in
  Id.validate id;
  Id.validate thread;
  require (List.mem (Util.member "tools" j) [ `Null; `List [] ]);
  let stream, push = Lwt_stream.create () in
  let emit ev =
    push (Some ev);
    Lwt.return_unit
  in
  Lwt.async (fun () ->
      Lwt.finalize
        (fun () ->
          let* () =
            emit
              (ag_event "RUN_STARTED"
                 [ ("threadId", `String thread); ("runId", `String id) ])
          in
          Lwt.catch
            (fun () ->
              let* r =
                ag_execute ?evaluator ~emit ~authorized t ctx name j id thread
              in
              ag_terminal emit t ctx r)
            (fun exn ->
              let code =
                match exn with Invalid s -> s | _ -> "execution_failed"
              in
              emit (ag_event "RUN_ERROR" [ ("message", `String code) ])))
        (fun () ->
          push None;
          Lwt.return_unit));
  stream
