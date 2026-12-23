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
