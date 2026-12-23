open Ufd_core
open Json
open Lwt.Syntax

type reply = { text : string; model : string }

type writer =
  Otel.t ->
  history:(string * string) list ->
  input:string ->
  finding:string ->
  (string -> unit Lwt.t) ->
  reply Lwt.t

type assignment = { task : string; execute : unit -> Json.t Lwt.t }
type plan = { answer : string; delegate : assignment option }

type workflow = {
  name : string;
  version : string;
  tool : string;
  lookup : input:string -> string list Lwt.t;
  evidence : string -> Json.t;
  route : string -> plan;
}

type t = {
  writer : writer option;
  db : Journal_store.t;
  workflow : workflow;
  provider : Decision.provider;
  decision : Decision.t;
  release : string;
  retain : bool;
}

let tool t = t.workflow.tool
let streaming t = Option.is_some t.writer

let create ?writer ?(retain = false) db provider workflow doc =
  Id.validate workflow.name;
  Id.validate workflow.tool;
  let decision = Decision.compile doc in
  Id.validate (Decision.name decision);
  require (Decision.name decision <> workflow.name);
  let release = sha (workflow.version ^ "/" ^ to_string (sort doc)) in
  { writer; db; workflow; provider; decision; release; retain }

let name t = t.workflow.name
let decision_name t = Decision.name t.decision
let inputs t = Decision.inputs t.decision
let status t ctx id = Journal_store.read t.db ctx "run" id

let history t ctx thread =
  Id.validate thread;
  Journal_store.history t.db ctx thread

let evaluate t ctx input =
  let* e = Decision.evaluate ctx t.provider t.decision input in
  let id = random 16 in
  let result =
    `Assoc
      ([ ("evaluation_id", `String id); ("release", `String t.release) ]
      @ fields e)
  in
  let* () =
    Journal.commit t.db ctx [ Journal_store.row "evaluation" id "" result ]
  in
  Lwt.return result

type failure = Lookup | Too_large | Evaluation | Delegation | Answer

let code = function
  | Lookup -> "lookup_failed"
  | Too_large -> "size_limit"
  | Evaluation -> "evaluation_failed"
  | Delegation -> "delegation_failed"
  | Answer -> "answer_failed"

let protect stage f =
  Lwt.try_bind f Lwt.return_ok (function
    | Lwt.Canceled -> Lwt.fail Lwt.Canceled
    | (Out_of_memory | Stack_overflow) as e -> Lwt.fail e
    | _ -> Lwt.return_error stage)

let lookup t ctx (a : Journal.attempt) input =
  let* result =
    protect Lookup (fun () ->
        Otel.span ctx History (fun span ->
            let* chunks = t.workflow.lookup ~input in
            let raw, receipt =
              Journal_store.Retention.receive ~store_large_tool_results:t.retain
                a.call chunks
            in
            if string receipt "retention" = "omitted_size" then
              Otel.omitted span (Util.to_int (get receipt "bytes"));
            Lwt.return (raw, receipt)))
  in
  let raw, receipt =
    match result with
    | Ok (Some text, r) -> (Ok text, r)
    | Ok (None, r) -> (Error Too_large, r)
    | Error err ->
        ( Error err,
          `Assoc
            [
              ("call_id", `String a.call);
              ("status", `String (code err));
              ("retention", `String "rejected");
              ("body", `Null);
            ] )
  in
  let* public = Journal.record t.db ctx a receipt in
  Lwt.return (raw, public)

let classify t ctx = function
  | Error err -> Lwt.return_error err
  | Ok text ->
      protect Evaluation (fun () ->
          Decision.evaluate ctx t.provider t.decision (t.workflow.evidence text))

let delegate ctx (a : Journal.attempt) = function
  | None -> Lwt.return ([], [])
  | Some d ->
      Delegation.stage ctx ~parent:a.id ~release:a.release_id ~task:d.task
        d.execute

let answer t ctx (a : Journal.attempt) ~input ~on_text ~metadata answer =
  match t.writer with
  | None -> Lwt.return_ok (answer, [])
  | Some write ->
      let* history = Session.context t.db ctx ~thread:a.thread ~before:a.id in
      protect Answer (fun () ->
          let* r =
            write ctx ~history ~input ~finding:answer
              (on_text (`Assoc metadata))
          in
          Lwt.return (r.text, [ ("model", `String r.model) ]))

let complete t ctx (a : Journal.attempt) public ~input ~on_text outcome =
  let finish = Journal.finish t.db ctx a public in
  let fail_run err details rows =
    finish "failed" (("error", `String (code err)) :: details) rows
  in
  match outcome with
  | Error err -> fail_run err [] []
  | Ok evaluation -> (
      let row =
        Journal_store.row "evaluation" ("run." ^ a.id) a.thread
          (`Assoc (("release", `String a.release_id) :: fields evaluation))
      in
      let details = [ ("decision", evaluation) ] in
      let* planned =
        protect Delegation (fun () ->
            let plan = t.workflow.route (string evaluation "outcome") in
            let* child, rows = delegate ctx a plan.delegate in
            Lwt.return (plan, child, rows))
      in
      match planned with
      | Error err -> fail_run err details [ row ]
      | Ok (plan, child, rows) -> (
          let metadata = ("receipt", public) :: child in
          let* reply = answer t ctx a ~input ~on_text ~metadata plan.answer in
          match reply with
          | Error err -> fail_run err (details @ child) (row :: rows)
          | Ok (text, model) ->
              finish "finished"
                ((("answer", `String text) :: model) @ details @ child)
                ((row :: rows) @ [ Journal.msg a "assistant" (`String text) ])))

let run ?message_id ?(on_text = fun _ _ -> Lwt.return_unit) t ctx ~thread ~id
    ~input =
  Id.validate thread;
  Id.validate id;
  Option.iter Id.validate message_id;
  require (String.trim input <> "" && String.length input <= 8192);
  Otel.span ctx Run @@ fun ctx ->
  let user_id = Option.value ~default:(id ^ ".user") message_id in
  let a : Journal.attempt =
    {
      id;
      thread;
      user_id;
      trace_id = Otel.trace_id ctx;
      release_id = t.release;
      call = t.workflow.tool ^ "." ^ id;
      fingerprint = sha (thread ^ "\000" ^ user_id ^ "\000" ^ input);
    }
  in
  let* fresh =
    Journal.begin_run t.db ctx ~tool:t.workflow.tool ~retain:t.retain a input
  in
  if fresh then
    let* raw, receipt = lookup t ctx a input in
    let* outcome = classify t ctx raw in
    complete t ctx a receipt ~input ~on_text outcome
  else
    let* previous = status t ctx id in
    if previous = `Null || string previous "fingerprint" <> a.fingerprint then
      fail "conflict";
    Lwt.return previous

let inspect_evaluation t ctx id inspect =
  Id.validate id;
  let* saved = Journal_store.read t.db ctx "evaluation" id in
  if saved = `Null then Lwt.return `Null
  else (
    if string saved "release" <> t.release then fail "conflict";
    let* result = inspect saved in
    Lwt.return
      (`Assoc
         ([ ("evaluation_id", `String id); ("release", `String t.release) ]
         @ fields result)))

let replay_evaluation t ctx id =
  inspect_evaluation t ctx id (Decision.replay_trace ctx t.decision)

let simulate t ctx id thresholds =
  inspect_evaluation t ctx id (fun saved ->
      Decision.simulate ctx t.decision saved thresholds)
