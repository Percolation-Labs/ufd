open Ufd_core
open Json
open Catalog
open Lwt.Syntax

type turn = {
  t : Ports.t;
  ctx : Otel.t;
  agent : Json.t;
  thread : string;
  id : string;
  chat : Json.t;
  run : Json.t;
  emit : Ports.emit;
  history : Json.t list;
}

let message turn j =
  let id = string j "id" in
  let refs =
    [
      Ontology.ref_edge ~edge_kind:"in_conversation" ~target_type:"conversation"
        ~target_key:turn.thread ();
      Ontology.ref_edge ~edge_kind:"produced_by_run" ~target_type:"run"
        ~target_key:turn.id ();
    ]
  in
  Journal_store.row ~refs "message"
    (sha (turn.thread ^ "/" ^ id))
    turn.thread
    (put j [ ("run_id", `String turn.id); ("thread_id", `String turn.thread) ])

let initial name thread =
  `Assoc
    [
      ("thread_id", `String thread);
      ("agent", `String name);
      ("version", `Int 0);
      ("title", `String "New chat");
      ("archived", `Bool false);
      ("active", `Null);
      ("pending", `Null);
    ]

let chat_refs turn =
  let name = string turn.agent "name" and rev = version turn.agent in
  [
    Ontology.ref_edge ~rev ~edge_kind:"uses_agent" ~target_type:"agent"
      ~target_key:name ();
  ]

let run_refs turn rev =
  let name = string turn.agent "name" and arev = version turn.agent in
  [
    Ontology.ref_edge ~rev ~edge_kind:"in_conversation"
      ~target_type:"conversation" ~target_key:turn.thread ();
    Ontology.ref_edge ~rev:arev ~edge_kind:"executed_agent" ~target_type:"agent"
      ~target_key:name ();
  ]

let reserve turn user =
  let rev = version turn.chat + 1 in
  let chat =
    put turn.chat
      [ ("active", `String turn.id); ("pending", `Null); ("version", `Int rev) ]
  in
  let rows =
    [
      Journal_store.row ~rev ~refs:(chat_refs turn) "chat" turn.thread
        turn.thread chat;
      Journal_store.row ~refs:(run_refs turn rev) "chat_run" turn.id turn.thread
        turn.run;
    ]
  in
  let* () = commit turn.t turn.ctx (rows @ List.map (message turn) user) in
  { turn with chat; history = turn.history @ user } |> Lwt.return

let finish turn status pending answer messages =
  let rev = version turn.chat + 1 in
  let chat =
    put turn.chat
      [ ("active", `Null); ("version", `Int rev); ("pending", pending) ]
  in
  let run =
    put turn.run
      [
        ("status", `String status);
        ("pending", pending);
        ("answer", answer);
        ("state", chat);
      ]
  in
  let rows =
    [
      Journal_store.row ~rev ~refs:(chat_refs turn) "chat" turn.thread
        turn.thread chat;
      Journal_store.row ~rev:2 ~refs:(run_refs turn rev) "chat_run" turn.id
        turn.thread run;
    ]
  in
  let* () = commit turn.t turn.ctx (rows @ List.map (message turn) messages) in
  Lwt.return run

let history_for_resume t ctx past =
  let rec loop acc = function
    | [] -> Lwt.return acc
    | m :: rest when string m "role" = "user" ->
        Lwt.return (List.rev_append rest (m :: acc))
    | m :: rest ->
        let* j = hydrate t ctx m in
        loop (j :: acc) rest
  in
  loop [] (List.rev past)

let audit pending = function
  | None -> `Null
  | Some (call, approved) ->
      `Assoc
        [
          ("interruptId", get pending "id");
          ("toolCallId", get call "id");
          ("approved", `Bool approved);
        ]

let make_run ctx agent name thread id fingerprint chat decision =
  `Assoc
    [
      ("agent", `String name);
      ("version", get agent "version");
      ("run_id", `String id);
      ("chat_id", `String thread);
      ("thread_id", `String thread);
      ("status", `String "running");
      ("fingerprint", `String fingerprint);
      ("decision", audit (get chat "pending") decision);
      ("custom_event", get agent "custom_event");
      ("trace_id", `String (Otel.trace_id ctx));
    ]

let start t ctx ~emit ~authorized name thread id fingerprint user resume =
  let* resolved = Ontology.resolve t ctx name in
  let agent =
    put resolved.agent
      [
        ("instructions", `String resolved.effective_instructions);
        ("tools", `List (List.map (fun s -> `String s) resolved.effective_tools));
      ]
  in
  let* prev = read t ctx "chat" thread in
  let chat = if prev = `Null then initial name thread else prev in
  if
    string chat "agent" <> name
    || get chat "active" <> `Null
    || get chat "archived" = `Bool true
  then fail "conflict";
  let decision =
    Approval.decision ~authorized agent (get chat "pending") resume
  in
  if get agent "enabled" <> `Bool true && Option.map snd decision <> Some false
  then fail "disabled";
  let* past = Journal_store.history t.Ports.db ctx thread in
  let history = Util.to_list past in
  require (prev <> `Null || history = []);
  let* history =
    if decision = None then Lwt.return history
    else history_for_resume t ctx history
  in
  let run = make_run ctx agent name thread id fingerprint chat decision in
  let turn = { t; ctx; agent; thread; id; chat; run; emit; history } in
  let* turn = reserve turn user in
  Lwt.return (turn, decision)
