open Ufd_core.Json
open Catalog
open Lwt.Syntax

type gate = Allow | Approve | Deny

let required (t : Ports.t) agent call =
  let name = string call "name" in
  (not (List.mem name t.auto)) || List.mem name (names agent "approval_tools")

let call_context agent call =
  let args =
    match from_string (string call "arguments") with
    | `Assoc fs -> fs
    | _ -> []
    | exception _ -> []
  in
  [
    ("agent", `String (string agent "name"));
    ("tool", `String (string call "name"));
    ("arguments", `String (string call "arguments"));
    ("step", get call "step");
  ]
  @ args

let input_for_tree tree ctx_fields =
  let pick (name, _) =
    match List.assoc_opt name ctx_fields with
    | Some v -> (name, v)
    | None -> (name, `Null)
  in
  `Assoc (List.map pick (Decision.inputs tree))

let verdict_of outcome =
  match String.lowercase_ascii outcome with
  | "deny" | "denied" | "reject" | "block" -> Deny
  | "approve" | "require_approval" | "escalate" | "review" -> Approve
  | _ -> Allow

let merge a b =
  match (a, b) with
  | Deny, _ | _, Deny -> Deny
  | Approve, _ | _, Approve -> Approve
  | Allow, Allow -> Allow

let eval_one t ctx provider ctx_fields name =
  let* doc = Journal_store.read t.Ports.db ctx "decision_model" name in
  if doc = `Null then fail "missing_decision_model";
  let def =
    match Util.member "definition" doc with `Assoc _ as d -> d | _ -> doc
  in
  let tree = Decision.compile def in
  let* res =
    Decision.evaluate ctx provider tree (input_for_tree tree ctx_fields)
  in
  Lwt.return (verdict_of (string res "outcome"))

let local_only _ _ = fail "evaluator_required"

let gate ?evaluator (t : Ports.t) ctx agent call =
  let base = if required t agent call then Approve else Allow in
  let models =
    match Util.member "decision_models" agent with
    | `List [] | `Null -> []
    | v -> strings v
  in
  match models with
  | [] -> Lwt.return base
  | _ ->
      let provider = Option.value evaluator ~default:local_only in
      let ctx_fields = call_context agent call in
      let* verdicts =
        Lwt_list.map_s (eval_one t ctx provider ctx_fields) models
      in
      Lwt.return (List.fold_left merge base verdicts)

let interrupt agent call =
  let schema =
    `Assoc
      [
        ("type", `String "object");
        ( "properties",
          `Assoc [ ("approved", `Assoc [ ("type", `String "boolean") ]) ] );
        ("required", `List [ `String "approved" ]);
      ]
  in
  `Assoc
    [
      ("id", `String (random 16));
      ("reason", `String "tool_call");
      ("toolCallId", get call "id");
      ("message", `String ("Allow " ^ string call "name" ^ "?"));
      ("responseSchema", schema);
      ( "metadata",
        `Assoc
          [
            ("ag-ui:tool-execution", `String "server");
            ("call", call);
            ("version", get agent "version");
            ("expires", `Float (Otel.now () +. 900.));
          ] );
    ]

let decision ~authorized agent pending resume =
  match (pending, resume) with
  | `Null, `Null -> None
  | `Null, _ | _, `Null -> fail "conflict"
  | _, `List [ r ] when get r "interruptId" = get pending "id" ->
      let meta = get pending "metadata" in
      let approve =
        match string r "status" with
        | "cancelled" -> false
        | "resolved" -> (
            match get (get r "payload") "approved" with
            | `Bool v -> v
            | _ -> fail "invalid_decision")
        | _ -> fail "invalid_decision"
      in
      if approve && not authorized then fail "forbidden";
      if
        approve
        && (get agent "version" <> get meta "version"
           || Otel.now () > Util.to_number (get meta "expires"))
      then fail "stale_approval";
      Some (get meta "call", approve)
  | _ -> fail "conflict"
