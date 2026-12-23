open Lwt.Syntax

let rows ctx id release task finding =
  let child = "child." ^ id in
  let msg role content =
    Journal_store.row "message"
      (child ^ "." ^ role)
      child
      (`Assoc
         [
           ("role", `String role);
           ("content", content);
           ("run_id", `String child);
         ])
  in

  ( [ ("child_id", `String child); ("finding", finding) ],
    [
      Journal_store.row "run" child child
        (`Assoc
           [
             ("run_id", `String child);
             ("parent", `String id);
             ("trace_id", `String (Otel.trace_id ctx));
             ("release", `String release);
             ("task", `String task);
             ("finding", finding);
             ("status", `String "finished");
           ]);
      msg "user" (`String task);
      msg "assistant" finding;
    ] )

let stage ctx ~parent ~release ~task execute =
  Otel.span ctx Specialist @@ fun child ->
  let* finding = execute () in
  Lwt.return (rows child parent release task finding)
