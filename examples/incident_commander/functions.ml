open Lwt.Syntax

(* Incident state persisted in embedded Recollect (.ufs/). *)
type incident_in = {
  incident_id : string;
  service : string;
  severity : string;
  summary : string;
}

type rollback_in = { service : string; target_release : string }

let incident_log =
  Recollect.Log.define ~name:"incidents" ~version:1
    ~encode:incident_in_to_yojson ~decode:incident_in_of_yojson ()

let rollback_log =
  Recollect.Log.define ~name:"rollbacks" ~version:1
    ~encode:rollback_in_to_yojson ~decode:rollback_in_of_yojson ()

type incident_out = { incident_id : string; rev : int; service : string }

let do_report (q : incident_in) =
  let+ res = Recollect.Log.append incident_log ~key:q.incident_id q in
  match res with
  | Ok r ->
      Ok
        {
          incident_id = q.incident_id;
          rev = Int64.to_int r.rev;
          service = q.service;
        }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal report_incident :
    incident_in -> (incident_out, string) result Lwt.t =
 fun q -> do_report q
[@@description "Record an active production incident in Recollect."]
[@@scope "ops:write"]

type health_in = { incident_id : string }
type health_out = { found : bool; incident : incident_in option }

let do_health (q : health_in) =
  let+ res = Recollect.Log.latest incident_log ~key:q.incident_id in
  Result.map
    (function
      | None -> { found = false; incident = None }
      | Some (e : incident_in Recollect.Log.entry) ->
          { found = true; incident = Some e.value })
    res

let%universal check_service_health :
    health_in -> (health_out, string) result Lwt.t =
 fun q -> do_health q
[@@description "Inspect the latest incident state for an incident ID."]
[@@scope "ops:read"]

type rollback_out = {
  service : string;
  target_release : string;
  rev : int;
  status : string;
}

let do_rollback (q : rollback_in) =
  let+ res = Recollect.Log.append rollback_log ~key:q.service q in
  match res with
  | Ok r ->
      Ok
        {
          service = q.service;
          target_release = q.target_release;
          rev = Int64.to_int r.rev;
          status = "rolled_back";
        }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal trigger_rollback :
    rollback_in -> (rollback_out, string) result Lwt.t =
 fun q -> do_rollback q
[@@description "Roll back a service to a prior known-good release."]
[@@scope "ops:rollback"]

module Wire = struct
  type json_obj = Yojson.Safe.t

  let json_obj_to_yojson (j : json_obj) = j
  let json_obj_of_yojson (j : Yojson.Safe.t) = Ok j

  let json_obj_jsonschema =
    `Assoc
      [
        ("type", `String "object");
        ("properties", `Assoc []);
        ("required", `List []);
      ]

  let to_basic (j : Yojson.Safe.t) : Ufd.Json.t =
    Ufd.Json.from_string (Yojson.Safe.to_string j)

  let to_safe (j : Ufd.Json.t) : Yojson.Safe.t =
    Yojson.Safe.from_string (Ufd.Json.to_string j)
end

open Wire

module Ufd_bridge = struct
  let db = lazy (Ufd.Journal.default ())
  let synced = ref false

  let schema_of name desc keys =
    let str = `Assoc [ ("type", `String "string") ] in
    `Assoc
      [
        ("name", `String name);
        ("description", `String desc);
        ( "inputSchema",
          `Assoc
            [
              ("type", `String "object");
              ("properties", `Assoc (List.map (fun k -> (k, str)) keys));
              ("required", `List (List.map (fun k -> `String k) keys));
              ("additionalProperties", `Bool false);
            ] );
      ]

  let tool_defs =
    [
      schema_of "check_service_health" "Inspect incident state."
        [ "incident_id" ];
      schema_of "consult_security_reviewer"
        "Delegate a security check to the security_reviewer sub-agent."
        [ "incident_id"; "question" ];
      schema_of "trigger_rollback" "Roll back a service (requires approval)."
        [ "service"; "target_release" ];
    ]

  let wrap enc = function
    | Ok v -> Lwt.return (to_basic (enc v))
    | Error m -> Ufd.Json.fail m

  let synthetic _ctx ~agent ~tools ~input emit =
    let name = Ufd.Json.string agent "name" in
    let tool_names =
      List.map (fun j -> Ufd.Json.string j "name") tools |> String.concat ","
    in
    let tool_results =
      List.filter
        (fun m ->
          Ufd.Json.Util.member "type" m = `String "function_call_output")
        input
    in
    if name = "incident_commander" && tool_results = [] then
      Lwt.return
        (Chat.Ports.Call
           ( "consult_security_reviewer",
             `Assoc
               [
                 ("incident_id", `String "inc-42");
                 ("question", `String "Does rolling back expose auth state?");
               ] ))
    else
      let reply =
        Printf.sprintf "[%s tools=%s steps=%d] Reviewed incident." name
          tool_names (List.length tool_results)
      in
      let* () = emit reply in
      Lwt.return (Chat.Ports.Final reply)

  let model () =
    match Sys.getenv_opt "OPENAI_API_KEY" with
    | Some k when String.trim k <> "" ->
        Providers.Tool_model.responses ~key:(String.trim k)
    | _ -> synthetic

  let rec dispatch ctx name args =
    let s k = Ufd.Json.string args k in
    match name with
    | "check_service_health" ->
        let* r = do_health { incident_id = s "incident_id" } in
        wrap health_out_to_yojson r
    | "trigger_rollback" ->
        let* r =
          do_rollback
            { service = s "service"; target_release = s "target_release" }
        in
        wrap rollback_out_to_yojson r
    | "consult_security_reviewer" ->
        delegate_security ctx (s "incident_id") (s "question")
    | _ -> Ufd.Json.fail "unknown_tool"

  and make_ports () =
    let backend =
      Chat.Ports.{ list = (fun _ -> Lwt.return tool_defs); call = dispatch }
    in
    Chat.Ports.
      {
        db = Lazy.force db;
        backend;
        model = model ();
        auto = [ "check_service_health"; "consult_security_reviewer" ];
        retain = false;
      }

  (* Multi-agent delegation: invoke the narrower security_reviewer agent in-process. *)
  and delegate_security ctx incident_id question =
    let t = make_ports () and key = "sec_" ^ incident_id in
    let prompt = Printf.sprintf "Incident %s: %s" incident_id question in
    let+ res =
      Chat.run t ctx "security_reviewer"
        (`Assoc
           [
             ("idempotency_key", `String key);
             ("thread_id", `String key);
             ("input", `String prompt);
           ])
    in
    `Assoc
      [
        ("reviewer", `String "security_reviewer");
        ("status", Ufd.Json.get res "status");
        ("finding", Ufd.Json.get res "answer");
      ]

  let ports ctx =
    let t = make_ports () in
    if !synced then Lwt.return t
    else
      let* _ = Chat.sync_tools ~tools:tool_defs t ctx in
      synced := true;
      Lwt.return t

  let run f =
    Lwt.catch
      (fun () ->
        Ufd.Otel.trace @@ fun ctx ->
        let* t = ports ctx in
        let+ out = f t ctx in
        Ok (to_safe out))
      (function
        | Ufd.Json.Invalid code -> Lwt.return (Error code)
        | ex -> Lwt.return (Error (Printexc.to_string ex)))
end

let%universal save_skill : json_obj -> (json_obj, string) result Lwt.t =
 fun q -> Ufd_bridge.run (fun t ctx -> Chat.save_skill t ctx None (to_basic q))
[@@description "Register a composable skill pinning exact tool contracts."]
[@@scope "agents:admin"]

let%universal save_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q -> Ufd_bridge.run (fun t ctx -> Chat.save t ctx None (to_basic q))
[@@description "Register an agent composing skills and tools."]
[@@scope "agents:admin"]

let%universal resolve_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q ->
  Ufd_bridge.run (fun t ctx ->
      Chat.resolve_agent t ctx (Ufd.Json.string (to_basic q) "name"))
[@@description "Inspect effective instructions, tools, and drift status."]
[@@scope "agents:admin"]

let%universal stream_agent :
    json_obj -> (json_obj Lwt_stream.t, string) result Lwt.t =
 fun q ->
  Lwt.catch
    (fun () ->
      let b = to_basic q in
      let agent = Ufd.Json.string b "agent" in
      let authorized = Ufd.Json.Util.member "approved" b = `Bool true in
      Ufd.Otel.trace @@ fun ctx ->
      let+ t = Ufd_bridge.ports ctx in
      Ok (Lwt_stream.map to_safe (Chat.stream_ag_ui ~authorized t ctx agent b)))
    (function
      | Ufd.Json.Invalid code -> Lwt.return (Error code)
      | ex -> Lwt.return (Error (Printexc.to_string ex)))
[@@execution Stream]
[@@description
  "Stream an AG-UI incident commander turn with specialist delegation."]
[@@scope "agents:run"]
