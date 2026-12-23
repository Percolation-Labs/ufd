open Ufd_core
open Json
open Lwt.Syntax
open Events

let headers =
  [ ("Content-Type", "text/event-stream"); ("Cache-Control", "no-store") ]

let sse t result =
  let thread = string result "thread_id" and id = string result "run_id" in
  Dream.respond ~headers
    (event "RUN_STARTED" (ids thread id) ^ terminal t thread id false result)

let live_stream ?send ?parent t j thread id =
  Id.validate thread;
  Id.validate id;
  let message =
    match get j "messages" with
    | `List [ m ] when string m "role" = "user" -> m
    | _ -> fail "invalid_history"
  in
  let input = string message "content" and message_id = string message "id" in
  Id.validate message_id;
  require (String.trim input <> "" && String.length input <= 8192);
  Dream.stream ~headers @@ fun stream ->
  let attached = ref true and started = ref false in
  let write data =
    if not !attached then Lwt.return_unit
    else
      Lwt.catch
        (fun () ->
          let* () = Dream.write stream data in
          Dream.flush stream)
        (fun _ ->
          attached := false;
          Lwt.return_unit)
  in
  let on_text result delta =
    let prefix = if !started then "" else prelude t id result in
    started := true;
    write (prefix ^ content id (`String delta))
  in
  let* () = write (event "RUN_STARTED" (ids thread id)) in
  Lwt.catch
    (fun () ->
      Otel.trace ?send ?parent @@ fun ctx ->
      let* r = Agent.run ~on_text ~message_id t ctx ~thread ~id ~input in
      write (terminal t thread id !started r))
    (fun _ ->
      write (event "RUN_ERROR" [ ("message", `String "execution_failed") ]))

let handle ?send ?parent t j =
  let id = string j "runId" in
  let thread = Id.chat j id in
  (match List.assoc_opt "tools" (fields j) with
  | None | Some (`List []) -> ()
  | _ -> fail "unsupported_tools");
  if Agent.streaming t && get j "messages" <> `List [] then
    live_stream ?send ?parent t j thread id
  else
    Otel.trace ?send ?parent @@ fun ctx ->
    let* result =
      match get j "messages" with
      | `List [ m ] when string m "role" = "user" ->
          let message_id = string m "id" in
          Id.validate message_id;
          Agent.run ~message_id t ctx ~thread ~id ~input:(string m "content")
      | `List [] ->
          Id.validate id;
          let* r = Agent.status t ctx id in
          require (string r "thread_id" = thread);
          Lwt.return r
      | _ -> fail "invalid_history"
    in
    sse t result

let conversation = Conversation.handle
