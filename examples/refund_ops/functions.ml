open Lwt.Syntax

(* Domain state persisted via UF's embedded Recollect (.ufs/). *)
type order_spec = {
  order_id : string;
  amount_cents : int;
  account_age_days : int;
  trust_score : int;
  has_receipt : bool;
  is_vip : bool;
}

type refund_record = {
  order_id : string;
  amount_cents : int;
  approved_by : string;
}
[@@deriving yojson]

let order_log =
  Recollect.Log.define ~name:"orders" ~version:1 ~encode:order_spec_to_yojson
    ~decode:order_spec_of_yojson ()

let refund_log =
  Recollect.Log.define ~name:"refunds" ~version:1
    ~encode:refund_record_to_yojson ~decode:refund_record_of_yojson ()

type order_out = { order_id : string; rev : int; amount_cents : int }

let do_create_order (q : order_spec) =
  let+ res = Recollect.Log.append order_log ~key:q.order_id q in
  match res with
  | Ok r ->
      Ok
        {
          order_id = q.order_id;
          rev = Int64.to_int r.rev;
          amount_cents = q.amount_cents;
        }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal create_order : order_spec -> (order_out, string) result Lwt.t =
 fun q -> do_create_order q
[@@description "Create or update an order record in Recollect."]
[@@scope "orders:write"]

type order_query = { order_id : string }
type order_view = { found : bool; order : order_spec option }

let do_lookup_order (q : order_query) =
  let+ res = Recollect.Log.latest order_log ~key:q.order_id in
  Result.map
    (function
      | None -> { found = false; order = None }
      | Some (e : order_spec Recollect.Log.entry) ->
          { found = true; order = Some e.value })
    res

let%universal lookup_order : order_query -> (order_view, string) result Lwt.t =
 fun q -> do_lookup_order q
[@@description "Fetch an order's amount and trust metadata from Recollect."]
[@@scope "orders:read"]

type refund_out = {
  order_id : string;
  rev : int;
  amount_cents : int;
  status : string;
}

let do_issue_refund (q : order_spec) =
  let approved_by = Option.value (Auth.subject ()) ~default:"local" in
  let body =
    { order_id = q.order_id; amount_cents = q.amount_cents; approved_by }
  in
  let+ res = Recollect.Log.append refund_log ~key:q.order_id body in
  match res with
  | Ok r ->
      Ok
        {
          order_id = q.order_id;
          rev = Int64.to_int r.rev;
          amount_cents = q.amount_cents;
          status = "refunded";
        }
  | Error (Recollect.Log.Conflict m | Recollect.Log.Failed m) -> Error m

let%universal issue_refund : order_spec -> (refund_out, string) result Lwt.t =
 fun q -> do_issue_refund q
[@@description "Issue a customer refund; gated by the refund_gate policy."]
[@@scope "refunds:write"]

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

  let refund_fields =
    [
      ("order_id", "string");
      ("amount_cents", "integer");
      ("account_age_days", "integer");
      ("trust_score", "integer");
      ("has_receipt", "boolean");
      ("is_vip", "boolean");
    ]

  let tool_defs =
    let props =
      List.map (fun (k, t) -> (k, `Assoc [ ("type", `String t) ])) refund_fields
    in
    let req = List.map (fun (k, _) -> `String k) refund_fields in
    [
      `Assoc
        [
          ("name", `String "issue_refund");
          ("description", `String "Issue a refund for an order.");
          ( "inputSchema",
            `Assoc
              [
                ("type", `String "object");
                ("properties", `Assoc props);
                ("required", `List req);
                ("additionalProperties", `Bool false);
              ] );
        ];
    ]

  let dispatch _ctx name args =
    match name with
    | "issue_refund" -> (
        match order_spec_of_yojson (to_safe args) with
        | Error m -> Ufd.Json.fail m
        | Ok q -> (
            let* r = do_issue_refund q in
            match r with
            | Ok v -> Lwt.return (to_basic (refund_out_to_yojson v))
            | Error m -> Ufd.Json.fail m))
    | _ -> Ufd.Json.fail "unknown_tool"

  let extract_order_id input =
    let last_user =
      List.rev input
      |> List.find_map (fun m ->
          if Ufd.Json.Util.member "role" m = `String "user" then
            match Ufd.Json.Util.member "content" m with
            | `String s -> Some s
            | _ -> None
          else None)
      |> Option.value ~default:"ord-allow"
    in
    String.split_on_char ' ' last_user
    |> List.find_opt (String.starts_with ~prefix:"ord-")
    |> Option.value ~default:"ord-allow"

  let synthetic _ctx ~agent:_ ~tools:_ ~input emit =
    let done_tool =
      List.exists
        (fun m ->
          Ufd.Json.Util.member "type" m = `String "function_call_output")
        input
    in
    if done_tool then
      let reply = "Refund completed and recorded in Recollect." in
      let* () = emit reply in
      Lwt.return (Chat.Ports.Final reply)
    else
      let order_id = extract_order_id input in
      let* view = do_lookup_order { order_id } in
      match view with
      | Ok { order = Some o; _ } ->
          Lwt.return
            (Chat.Ports.Call ("issue_refund", to_basic (order_spec_to_yojson o)))
      | _ ->
          let msg = Printf.sprintf "Order %s was not found." order_id in
          let* () = emit msg in
          Lwt.return (Chat.Ports.Final msg)

  let model () =
    match Sys.getenv_opt "OPENAI_API_KEY" with
    | Some k when String.trim k <> "" ->
        Providers.Tool_model.responses ~key:(String.trim k)
    | _ -> synthetic

  let ports ctx =
    let backend =
      Chat.Ports.{ list = (fun _ -> Lwt.return tool_defs); call = dispatch }
    in
    let t =
      Chat.Ports.
        {
          db = Lazy.force db;
          backend;
          model = model ();
          auto = [ "issue_refund" ];
          retain = false;
        }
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
[@@description "Register a skill pinning exact tool contracts in Recollect."]
[@@scope "agents:admin"]

let%universal save_decision_model : json_obj -> (json_obj, string) result Lwt.t
    =
 fun q ->
  Ufd_bridge.run (fun t ctx -> Chat.save_decision_model t ctx None (to_basic q))
[@@description "Compile and store a format-2 decision_model in Recollect."]
[@@scope "agents:admin"]

let%universal save_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q -> Ufd_bridge.run (fun t ctx -> Chat.save t ctx None (to_basic q))
[@@description "Register an agent pinning skills, tools, and decision_models."]
[@@scope "agents:admin"]

let%universal resolve_agent : json_obj -> (json_obj, string) result Lwt.t =
 fun q ->
  Ufd_bridge.run (fun t ctx ->
      Chat.resolve_agent t ctx (Ufd.Json.string (to_basic q) "name"))
[@@description "Inspect an agent's resolved pins and ontology drift status."]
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
[@@description "Stream an AG-UI agent turn with decision-gated tool approvals."]
[@@scope "agents:run"]
