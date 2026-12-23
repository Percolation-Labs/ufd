open Ufd_core
open Json
open Lwt.Syntax

let run t ctx j =
  let id = string j "idempotency_key" in
  Agent.run t ctx ~id ~thread:(Id.chat j id) ~input:(string j "input")

let schema name props =
  `Assoc
    [
      ("name", `String name);
      ( "inputSchema",
        `Assoc
          [
            ("type", `String "object");
            ( "properties",
              `Assoc
                (List.map
                   (fun (k, typ) -> (k, `Assoc [ ("type", `String typ) ]))
                   props) );
            ( "required",
              `List
                (List.filter_map
                   (fun (k, _) ->
                     if k = "conversation_id" then None else Some (`String k))
                   props) );
          ] );
    ]

let tools t =
  let inputs =
    List.map
      (fun (k, typ) ->
        ( k,
          match typ with
          | "bool" -> "boolean"
          | "int" -> "integer"
          | _ -> "string" ))
      (Agent.inputs t)
  in
  [
    schema (Agent.name t)
      [
        ("conversation_id", "string");
        ("idempotency_key", "string");
        ("input", "string");
      ];
    schema (Agent.decision_name t) inputs;
  ]

let call t ctx p =
  let args = get p "arguments" in
  let name = string p "name" in
  if name = Agent.name t then run t ctx args
  else if name = Agent.decision_name t then Agent.evaluate t ctx args
  else fail "unknown_tool"

let invoke call t ctx j success error =
  Lwt.catch
    (fun () ->
      let* result = call t ctx (get j "params") in
      success
        [
          ( "content",
            `List
              [
                `Assoc
                  [
                    ("type", `String "text");
                    ("text", `String (to_string result));
                  ];
              ] );
        ])
    (function Invalid _ -> error (-32602) | e -> Lwt.fail e)

let route tools call t ctx j =
  require (string j "jsonrpc" = "2.0");
  let method_ = string j "method" in
  if method_ = "notifications/initialized" then Lwt.return_none
  else
    let id = get j "id" in
    let reply k v =
      Lwt.return_some
        (`Assoc [ ("jsonrpc", `String "2.0"); ("id", id); (k, v) ])
    in
    let success items = reply "result" (`Assoc items) in
    let error code =
      reply "error"
        (`Assoc
           [
             ("code", `Int code);
             ("message", `String "Unsupported or invalid request");
           ])
    in
    match method_ with
    | "initialize" ->
        success
          [
            ("protocolVersion", `String "2025-03-26");
            ("capabilities", `Assoc [ ("tools", `Assoc []) ]);
            ( "serverInfo",
              `Assoc [ ("name", `String "ufd"); ("version", `String "0.1") ] );
          ]
    | "ping" -> success []
    | "tools/list" ->
        let* items = tools t ctx in
        success [ ("tools", `List items) ]
    | "tools/call" -> invoke call t ctx j success error
    | _ -> error (-32601)

let handle = route (fun t _ -> Lwt.return (tools t)) call
let agents = route (Agents.tools schema) Agents.call
