open Ufd_core
open Json
open Lwt.Syntax

let json ?(status = `OK) j = Dream.json ~status (to_string j)

let run t ctx j =
  let id = string j "idempotency_key" in
  Agent.run t ctx ~id ~thread:(Id.chat j id) ~input:(string j "input")

let rpc t ctx j =
  let* response = Mcp.handle t ctx j in
  match response with
  | None -> Dream.respond ~status:`Accepted ""
  | Some result -> json result

let body req f =
  let* s = Dream.body req in
  require (String.length s <= 1048576);
  f (from_string s)

let respond f =
  let* r = f in
  if r = `Null then json ~status:`Not_Found `Null else json r

let routes t req ctx =
  Dream.router
    [
      Dream.post
        ("/agents/" ^ Agent.name t ^ "/runs")
        (fun _ -> body req (fun j -> respond (run t ctx j)));
      Dream.post
        ("/decisions/" ^ Agent.decision_name t ^ "/evaluate")
        (fun _ -> body req (fun j -> respond (Agent.evaluate t ctx j)));
      Dream.post
        ("/decisions/" ^ Agent.decision_name t ^ "/evaluations/:id/replay")
        (fun req ->
          respond (Agent.replay_evaluation t ctx (Dream.param req "id")));
      Dream.post
        ("/decisions/" ^ Agent.decision_name t ^ "/evaluations/:id/simulate")
        (fun req ->
          body req (fun j ->
              respond (Agent.simulate t ctx (Dream.param req "id") j)));
      Dream.get "/runs/:id" (fun req ->
          respond (Agent.status t ctx (Dream.param req "id")));
      Dream.get "/threads/:id/messages" (fun req ->
          respond (Agent.history t ctx (Dream.param req "id")));
      Dream.post "/mcp" (fun _ -> body req (rpc t ctx));
    ]
    req

let handler ?send ~token t =
  require (token <> "");
  fun req ->
    let parent = Dream.header req "traceparent" in
    let error status s = json ~status (`Assoc [ ("error", `String s) ]) in
    if Dream.header req "authorization" <> Some ("Bearer " ^ token) then
      error `Unauthorized "unauthorized"
    else
      Lwt.catch
        (fun () ->
          if
            Dream.method_ req = `POST
            && Dream.target req = "/ag-ui/" ^ Agent.name t
          then body req (Ag_ui.handle ?send ?parent t)
          else Otel.trace ?send ?parent (routes t req))
        (function
          | Invalid "conflict" -> error `Conflict "conflict"
          | Invalid s -> error `Bad_Request s
          | Yojson.Json_error _ -> error `Bad_Request "invalid_json"
          | _ -> error `Internal_Server_Error "execution_failed")

let management = Management.handler
