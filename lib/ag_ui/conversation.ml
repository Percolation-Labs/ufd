open Ufd_core
open Json
open Lwt.Syntax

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

let handle ?send ?parent ?evaluator ~authorized t name j =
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
  Otel.trace ?send ?parent @@ fun ctx ->
  let events = Chat.stream_ag_ui ~authorized ?evaluator t ctx name j in
  Lwt_stream.iter_s emit events
