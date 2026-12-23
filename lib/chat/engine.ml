open Ufd_core
open Json
open Lwt.Syntax
open Turns
open Transcript

let persist turn j rows =
  let* () = Catalog.commit turn.t turn.ctx (message turn j :: rows) in
  publish turn j

let generate turn tools input =
  let id = "answer_" ^ random 16 and buffer = Buffer.create 128 in
  let send typ pair =
    turn.emit (event typ [ ("messageId", `String id); pair ])
  in
  let delta s =
    let* () =
      if Buffer.length buffer = 0 then
        send "TEXT_MESSAGE_START" ("role", `String "assistant")
      else Lwt.return_unit
    in
    Buffer.add_string buffer s;
    send "TEXT_MESSAGE_CONTENT" ("delta", `String s)
  in
  let* step =
    turn.t.model turn.ctx ~agent:turn.agent
      ~tools:(List.map Tools.visible tools)
      ~input delta
  in
  let* () =
    match step with
    | Ports.Final s when Buffer.length buffer = 0 -> delta s
    | _ -> Lwt.return_unit
  in
  let* () =
    if Buffer.length buffer > 0 then
      turn.emit (event "TEXT_MESSAGE_END" [ ("messageId", `String id) ])
    else Lwt.return_unit
  in
  Lwt.return (step, text "assistant" id (Buffer.contents buffer))

let execute turn call =
  let* raw, receipt =
    Lwt.catch
      (fun () -> Tools.dispatch turn.t turn.ctx turn.agent call)
      (fun _ ->
        let failure =
          `Assoc
            [
              ("call_id", get call "id");
              ("status", `String "unconfirmed");
              ("body", `Null);
            ]
        in
        Lwt.return (None, failure))
  in
  let summary =
    match get receipt "body" with `String s -> s | _ -> to_string receipt
  in
  let j = result call summary in
  let row =
    Journal_store.row "tool_result" (string call "id") turn.thread receipt
  in
  let reference =
    if get receipt "body" = `Null then j
    else Catalog.put j [ ("content", `Null) ]
  in
  let* () = Catalog.commit turn.t turn.ctx [ message turn reference; row ] in
  let* () = publish turn j in
  match raw with
  | None -> fail "result_limit"
  | Some s -> Lwt.return (result call s)

let rec loop ?evaluator turn step =
  let* tools =
    if step >= Catalog.int turn.agent "max_steps" then Lwt.return []
    else Tools.discover turn.t turn.ctx turn.agent
  in
  let* choice, reply = generate turn tools (input turn) in
  match choice with
  | Ports.Final s ->
      require (s <> "" && string reply "content" = s);
      finish turn "completed" `Null (`String s) [ reply ]
  | Ports.Call (name, args) -> (
      let call = Tools.propose tools name args (step + 1) in
      let* () =
        if string reply "content" = "" then Lwt.return_unit
        else Catalog.commit turn.t turn.ctx [ message turn reply ]
      in
      let j = request call in
      let* () = persist turn j [] in
      let* verdict = Approval.gate ?evaluator turn.t turn.ctx turn.agent call in
      let items = if string reply "content" = "" then [ j ] else [ reply; j ] in
      match verdict with
      | Approval.Deny ->
          let* () = persist turn (result call {|{"status":"denied"}|}) [] in
          finish turn "denied" `Null `Null []
      | Approval.Approve ->
          finish turn "interrupted"
            (Approval.interrupt turn.agent call)
            `Null []
      | Approval.Allow ->
          continue ?evaluator { turn with history = turn.history @ items } call)

and continue ?evaluator turn call =
  let* j = execute turn call in
  loop ?evaluator
    { turn with history = turn.history @ [ j ] }
    (Catalog.int call "step")

let run ?evaluator turn decision =
  Lwt.catch
    (fun () ->
      match decision with
      | None -> loop ?evaluator turn 0
      | Some (call, true) -> continue ?evaluator turn call
      | Some (call, false) ->
          let* () = persist turn (result call {|{"status":"denied"}|}) [] in
          finish turn "denied" `Null `Null [])
    (fun _ -> finish turn "failed" `Null `Null [])
