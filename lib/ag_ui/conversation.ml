open Ufd_core
open Json
open Lwt.Syntax

let event typ fields = `Assoc (("type", `String typ) :: fields)

let terminal emit t ctx run =
  let* snapshot = Chat.snapshot t ctx run in
  let* () = emit (event "MESSAGES_SNAPSHOT" [ ("messages", snapshot) ]) in
  let* () = emit (event "STATE_SNAPSHOT" [ ("snapshot", get run "state") ]) in
  if string run "status" = "failed" then
    emit (event "RUN_ERROR" [ ("message", `String "execution_failed") ])
  else
    let outcome =
      match get run "pending" with
      | `Null -> `Assoc [ ("type", `String "success") ]
      | pending ->
          `Assoc
            [ ("type", `String "interrupt"); ("interrupts", `List [ pending ]) ]
    in
    emit
      (event "RUN_FINISHED"
         [
           ("threadId", get run "thread_id");
           ("runId", get run "run_id");
           ("outcome", outcome);
           ("result", get run "status");
         ])

let execute t ctx ~emit ~authorized name j id thread =
  let base =
    [ ("thread_id", `String thread); ("idempotency_key", `String id) ]
  in
  let invoke fields =
    Chat.run ~emit ~authorized t ctx name (`Assoc (fields @ base))
  in
  match
    (Util.member "resume" j, List.rev (Util.to_list (get j "messages")))
  with
  | (`Null | `List []), [] ->
      let* run = Chat.fetch t ctx "chat_run" id in
      require (string run "thread_id" = thread && string run "agent" = name);
      Chat.replay t ctx ~emit run
  | (`Null | `List []), m :: _ ->
      require (string m "role" = "user");
      invoke [ ("input", get m "content"); ("message_id", get m "id") ]
  | resume, _ -> invoke [ ("resume", resume) ]

let sender stream =
  let attached = ref true in
  fun j ->
    if not !attached then Lwt.return_unit
    else
      Lwt.catch
        (fun () ->
          let* () = Dream.write stream ("data: " ^ to_string j ^ "\n\n") in
          Dream.flush stream)
        (fun _ ->
          attached := false;
          Lwt.return_unit)

let handle ?send ?parent ~authorized t name j =
  let id = string j "runId" in
  let thread = Id.chat j id in
  Id.validate id;
  Id.validate thread;
  require (List.mem (Util.member "tools" j) [ `Null; `List [] ]);
  let headers =
    [ ("Content-Type", "text/event-stream"); ("Cache-Control", "no-store") ]
  in
  Dream.stream ~headers @@ fun stream ->
  let emit = sender stream in
  let* () =
    emit
      (event "RUN_STARTED"
         [ ("threadId", `String thread); ("runId", `String id) ])
  in
  Lwt.catch
    (fun () ->
      Otel.trace ?send ?parent @@ fun ctx ->
      let* run = execute t ctx ~emit ~authorized name j id thread in
      terminal emit t ctx run)
    (fun exn ->
      let code = match exn with Invalid s -> s | _ -> "execution_failed" in
      emit (event "RUN_ERROR" [ ("message", `String code) ]))
