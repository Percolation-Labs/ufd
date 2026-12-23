open Ufd_core
open Json
open Lwt.Syntax

type attempt = {
  id : string;
  thread : string;
  fingerprint : string;
  trace_id : string;
  release_id : string;
  user_id : string;
  call : string;
}

let commit db ctx rows =
  let* ok = Journal_store.append db ctx rows in
  if ok then Lwt.return_unit else fail "conflict"

let state a status extras =
  `Assoc
    ([
       ("run_id", `String a.id);
       ("thread_id", `String a.thread);
       ("chat_id", `String a.thread);
       ("trace_id", `String a.trace_id);
       ("fingerprint", `String a.fingerprint);
       ("release", `String a.release_id);
       ("status", `String status);
     ]
    @ extras)

let msg a role content =
  let key = if role = "user" then a.user_id else a.id ^ "." ^ role in
  Journal_store.row "message"
    (a.thread ^ "." ^ key)
    a.thread
    (`Assoc
       [
         ("id", `String key);
         ("run_id", `String a.id);
         ("role", `String role);
         ("content", content);
       ])

let begin_run db ctx ~tool ~retain a input =
  let request =
    `Assoc
      [
        ("call_id", `String a.call);
        ("name", `String tool);
        ("inline_bytes", `Int Journal_store.Retention.inline_bytes);
        ("store_large_tool_results", `Bool retain);
      ]
  in
  Journal_store.append db ctx
    [
      Journal_store.row "run" a.id a.thread (state a "pending" []);
      msg a "user" (`String input);
      msg a "tool_call" request;
    ]

let record db ctx a receipt =
  let public =
    `Assoc (("body", `Null) :: List.remove_assoc "body" (fields receipt))
  in
  let* () =
    commit db ctx
      [
        Journal_store.row "tool_result" a.call a.thread receipt;
        msg a "tool_result" public;
        Journal_store.row ~rev:2 "run" a.id a.thread
          (state a "evaluating" [ ("receipt", public) ]);
      ]
  in
  Lwt.return public

let finish db ctx a public status extra rows =
  let result = state a status (("receipt", public) :: extra) in
  let* () =
    commit db ctx
      (rows @ [ Journal_store.row ~rev:3 "run" a.id a.thread result ])
  in
  Lwt.return result
