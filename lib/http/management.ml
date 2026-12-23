open Ufd_core
open Json
open Lwt.Syntax

let json j = Dream.json (to_string j)

let respond f =
  let* j = f in
  json j

let body req f =
  let* s = Dream.body req in
  require (String.length s <= 1048576);
  f (from_string s)

let page t ctx kind thread req =
  let param name default =
    match Dream.query req name with
    | None -> default
    | Some s -> (
        match int_of_string_opt s with Some n -> n | _ -> fail "invalid_page")
  in
  respond (Chat.page t ctx kind thread (param "after" 0) (param "limit" 50))

let opt_valid_at req =
  match Dream.query req "valid_at" with
  | None -> None
  | Some s -> (
      match Int64.of_string_opt s with
      | Some n -> Some n
      | None -> fail "invalid_valid_at")

let ontology_routes ?evaluator t ctx guard id get =
  let save_skill path req =
    body req (fun j -> respond (Chat.save_skill t ctx path j))
  in
  let save_dm path req =
    body req (fun j -> respond (Chat.save_decision_model t ctx path j))
  in
  let eval_dm req =
    body req (fun j ->
        respond (Chat.evaluate_decision_model ?evaluator t ctx (id req) j))
  in
  [
    Dream.get "/skills" (guard (page t ctx "skill" ""));
    Dream.post "/skills" (guard (save_skill None));
    Dream.put "/skills/:id" (guard (fun req -> save_skill (Some (id req)) req));
    Dream.get "/skills/:id" (guard (get "skill"));
    Dream.get "/decision-models" (guard (page t ctx "decision_model" ""));
    Dream.post "/decision-models" (guard (save_dm None));
    Dream.put "/decision-models/:id"
      (guard (fun req -> save_dm (Some (id req)) req));
    Dream.get "/decision-models/:id" (guard (get "decision_model"));
    Dream.post "/decision-models/:id/evaluate" eval_dm;
    Dream.post "/ontology/sync"
      (guard (fun _ ->
           let* l = Chat.sync_tools t ctx in
           json (`List l)));
    Dream.get "/ontology/agents/:id/resolved"
      (guard (fun req ->
           respond
             (Chat.resolve_agent ?valid_at:(opt_valid_at req) t ctx (id req))));
    Dream.get "/ontology/tools/:id/dependents"
      (guard (fun req ->
           respond
             (Chat.dependents ?valid_at:(opt_valid_at req) t ctx "tool" (id req))));
  ]

let routes ?evaluator t ctx admin authorized =
  let id req = Dream.param req "id" in
  let guard f req = if admin then f req else fail "forbidden" in
  let save path req = body req (fun j -> respond (Chat.save t ctx path j)) in
  let get kind req = respond (Chat.fetch t ctx kind (id req)) in
  let chat req =
    body req (fun j ->
        respond (Chat.run ~authorized ?evaluator t ctx (id req) j))
  in
  let messages req =
    let* _ = Chat.fetch t ctx "chat" (id req) in
    page t ctx "message" (id req) req
  in
  let rpc req =
    body req @@ fun j ->
    let* r = Mcp.agents t ctx j in
    match r with None -> Dream.respond ~status:`Accepted "" | Some x -> json x
  in
  Dream.router
    (ontology_routes ?evaluator t ctx guard id get
    @ [
        Dream.get "/tools"
          (guard (fun _ ->
               let* l = t.Chat.Ports.backend.list ctx in
               json (`List l)));
        Dream.get "/agents" (guard (page t ctx "agent" ""));
        Dream.post "/agents" (guard (save None));
        Dream.put "/agents/:id" (guard (fun req -> save (Some (id req)) req));
        Dream.get "/agents/:id" (guard (get "agent"));
        Dream.post "/agents/:id/runs" chat;
        Dream.get "/runs/:id" (get "chat_run");
        Dream.get "/threads" (page t ctx "chat" "");
        Dream.get "/threads/:id" (get "chat");
        Dream.patch "/threads/:id" (fun req ->
            body req (fun j -> respond (Chat.patch t ctx (id req) j)));
        Dream.get "/threads/:id/messages" messages;
        Dream.post "/mcp" rpc;
      ])

let error code status =
  Dream.json ~status (to_string (`Assoc [ ("error", `String code) ]))

let failure = function
  | Invalid "forbidden" -> error "forbidden" `Forbidden
  | Invalid "not_found" -> error "not_found" `Not_Found
  | Invalid "conflict" -> error "conflict" `Conflict
  | Invalid code -> error code `Bad_Request
  | Yojson.Json_error _ | Util.Type_error _ -> error "invalid_json" `Bad_Request
  | _ -> error "execution_failed" `Internal_Server_Error

let handler ?send ?evaluator ~token ~admin ~approval t =
  unique [ token; admin; approval ];
  require (not (List.mem "" [ token; admin; approval ]));
  fun req ->
    let parent = Dream.header req "traceparent" in
    let authorized = Dream.header req "x-approval-token" = Some approval in
    let operator = Dream.header req "x-agent-admin" = Some admin in
    let stream req =
      body req
        (Ag_ui.conversation ?send ?parent ?evaluator ~authorized t
           (Dream.param req "id"))
    in
    if Dream.header req "authorization" <> Some ("Bearer " ^ token) then
      error "unauthorized" `Unauthorized
    else
      Lwt.catch
        (fun () ->
          if String.starts_with ~prefix:"/ag-ui/" (Dream.target req) then
            Dream.router [ Dream.post "/ag-ui/:id" stream ] req
          else
            Otel.trace ?send ?parent (fun ctx ->
                routes ?evaluator t ctx operator authorized req))
        failure
