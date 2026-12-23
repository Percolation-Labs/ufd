open Ufd_core.Json

let event name args =
  "data: " ^ to_string (`Assoc (("type", `String name) :: args)) ^ "\n\n"

let ids thread id = [ ("threadId", `String thread); ("runId", `String id) ]
let msg id = [ ("messageId", `String (id ^ ".assistant")) ]

let prelude t id result =
  let step name =
    let fields = [ ("stepName", `String name) ] in
    event "STEP_STARTED" fields ^ event "STEP_FINISHED" fields
  in
  let receipt = get result "receipt" in
  let call = [ ("toolCallId", get receipt "call_id") ] and msg = msg id in
  event "TOOL_CALL_START" (("toolCallName", `String (Agent.tool t)) :: call)
  ^ event "TOOL_CALL_ARGS" (("delta", `String "{}") :: call)
  ^ event "TOOL_CALL_END" call
  ^ event "TOOL_CALL_RESULT"
      ([
         ("messageId", `String (id ^ ".tool_result"));
         ("role", `String "tool");
         ("content", `String (to_string receipt));
       ]
      @ call)
  ^ step (Agent.decision_name t)
  ^ (if List.mem_assoc "child_id" (fields result) then step "specialist" else "")
  ^ event "TEXT_MESSAGE_START" (("role", `String "assistant") :: msg)

let content id delta = event "TEXT_MESSAGE_CONTENT" (("delta", delta) :: msg id)

let terminal t thread id started result =
  match string result "status" with
  | "finished" ->
      (if started then ""
       else prelude t id result ^ content id (get result "answer"))
      ^ event "TEXT_MESSAGE_END" (msg id)
      ^ event "RUN_FINISHED" (ids thread id)
  | status -> event "RUN_ERROR" [ ("message", `String status) ]
