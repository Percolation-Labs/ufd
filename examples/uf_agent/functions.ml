open Lwt.Syntax

(* Domain data persisted via UF's Recollect.Log (embedded .ufs/ or remote UFS). *)
type msg_body = { body : string } [@@deriving yojson]
type note_body = { content : string } [@@deriving yojson]

let msg_log =
  Recollect.Log.define ~name:"room_messages" ~version:1
    ~encode:msg_body_to_yojson ~decode:msg_body_of_yojson ()

let note_log =
  Recollect.Log.define ~name:"room_notes" ~version:1 ~encode:note_body_to_yojson
    ~decode:note_body_of_yojson ()

type post_input = { room : string; body : string }
type post_out = { room : string; rev : int; author : string; body : string }

let do_post (q : post_input) =
  let+ res = Recollect.Log.append msg_log ~key:q.room { body = q.body } in
  match res with
  | Ok r ->
      let author = Option.value (Auth.subject ()) ~default:"local" in
      Ok { room = q.room; rev = Int64.to_int r.rev; author; body = q.body }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal post_message : post_input -> (post_out, string) result Lwt.t =
 fun q -> do_post q
[@@description "Post a message to a room."] [@@scope "rooms:write"]

type note_input = { room : string; content : string }
type note_out = { room : string; rev : int; content : string }

let do_save_note (q : note_input) =
  let+ res =
    Recollect.Log.append note_log ~key:q.room { content = q.content }
  in
  match res with
  | Ok r -> Ok { room = q.room; rev = Int64.to_int r.rev; content = q.content }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal save_note : note_input -> (note_out, string) result Lwt.t =
 fun q -> do_save_note q
[@@description "Save a status note for a room."] [@@scope "rooms:write"]

type room_query = { room : string }
type room_note = { room : string; rev : int option; content : string option }

let do_get_note (q : room_query) =
  let+ res = Recollect.Log.latest note_log ~key:q.room in
  Result.map
    (function
      | None -> { room = q.room; rev = None; content = None }
      | Some (e : note_body Recollect.Log.entry) ->
          {
            room = q.room;
            rev = Some (Int64.to_int e.rev);
            content = Some e.value.content;
          })
    res

let%universal get_note : room_query -> (room_note, string) result Lwt.t =
 fun q -> do_get_note q
[@@description "Get the latest note for a room."] [@@scope "rooms:read"]

(* Open-object JSON wire type for UFD ontology records and AG-UI events. *)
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

(* Thin in-process bridge from UFD Chat.Ports to this UF process's tools & UFS. *)
module Ufd_bridge = struct
  let db = lazy (Ufd.Journal.default ())
  let synced = ref false
  let str_prop = `Assoc [ ("type", `String "string") ]

  let schema_of name desc props req =
    `Assoc
      [
        ("name", `String name);
        ("description", `String desc);
        ( "inputSchema",
          `Assoc
            [
              ("type", `String "object");
              ("properties", `Assoc props);
              ("required", `List (List.map (fun s -> `String s) req));
              ("additionalProperties", `Bool false);
            ] );
      ]

  let tool_defs =
    [
      schema_of "post_message" "Post a message to a room."
        [ ("room", str_prop); ("body", str_prop) ]
        [ "room"; "body" ];
      schema_of "save_note" "Save a status note for a room."
        [ ("room", str_prop); ("content", str_prop) ]
        [ "room"; "content" ];
      schema_of "get_note" "Get the latest note for a room."
        [ ("room", str_prop) ]
        [ "room" ];
    ]

  let wrap enc = function
    | Ok v -> Lwt.return (to_basic (enc v))
    | Error m -> Ufd.Json.fail m

  let dispatch _ctx name args =
    let s k = Ufd.Json.string args k in
    match name with
    | "post_message" ->
        let* r = do_post { room = s "room"; body = s "body" } in
        wrap post_out_to_yojson r
    | "save_note" ->
        let* r = do_save_note { room = s "room"; content = s "content" } in
        wrap note_out_to_yojson r
    | "get_note" ->
        let* r = do_get_note { room = s "room" } in
        wrap room_note_to_yojson r
    | _ -> Ufd.Json.fail "unknown_tool"

  let synthetic _ctx ~agent ~tools ~input emit =
    let name = Ufd.Json.string agent "name" in
    let last =
      List.rev input
      |> List.find_map (fun m ->
          if Ufd.Json.Util.member "role" m = `String "user" then
            match Ufd.Json.Util.member "content" m with
            | `String s -> Some s
            | _ -> None
          else None)
      |> Option.value ~default:""
    in
    let names =
      List.map (fun j -> Ufd.Json.string j "name") tools |> String.concat ","
    in
    let reply = Printf.sprintf "[%s tools=%s] %s" name names last in
    let* () = emit reply in
    Lwt.return (Chat.Ports.Final reply)

  let model () =
    match Sys.getenv_opt "OPENAI_API_KEY" with
    | Some k when String.trim k <> "" ->
        Providers.Tool_model.responses ~key:(String.trim k)
    | _ -> synthetic

  let ports ctx =
    let backend =
      Chat.Ports.{ list = (fun _ -> Lwt.return tool_defs); call = dispatch }
    in
    let auto = [ "post_message"; "get_note" ] in
    let t =
      Chat.Ports.
        { db = Lazy.force db; backend; model = model (); auto; retain = false }
    in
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
[@@description "Register a skill with pinned tool refs in Recollect."]
[@@scope "agents:admin"]

let%universal save_decision_model : json_obj -> (json_obj, string) result Lwt.t
    =
 fun q ->
  Ufd_bridge.run (fun t ctx -> Chat.save_decision_model t ctx None (to_basic q))
[@@description "Compile and store a decision_model AST in Recollect."]
[@@scope "agents:admin"]

let%universal save_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q -> Ufd_bridge.run (fun t ctx -> Chat.save t ctx None (to_basic q))
[@@description
  "Register an agent referencing skills, tools, and decision_models."]
[@@scope "agents:admin"]

let%universal evaluate_decision : json_obj -> (json_obj, string) result Lwt.t =
 fun q ->
  Ufd_bridge.run (fun t ctx ->
      let b = to_basic q in
      Chat.evaluate_decision_model t ctx (Ufd.Json.string b "name")
        (Ufd.Json.get b "input"))
[@@description "Evaluate a stored decision_model from Recollect."]
[@@scope "agents:run"]

let%universal run_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q ->
  Ufd_bridge.run (fun t ctx ->
      let b = to_basic q in
      let agent = Ufd.Json.string b "agent" in
      let authorized = Ufd.Json.Util.member "approved" b = `Bool true in
      Chat.run ~authorized t ctx agent b)
[@@description "Run or resume an agent turn backed by UFS ontology."]
[@@scope "agents:run"]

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
  "Stream an AG-UI agent turn (Accept: text/event-stream for SSE or default \
   NDJSON)."]
[@@scope "agents:run"]
