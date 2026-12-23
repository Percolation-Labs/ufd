open Ufd_core
open Json
open Ports
open Catalog
open Lwt.Syntax

let find tools name =
  match List.find_opt (fun j -> string j "name" = name) tools with
  | Some j -> j
  | None -> fail "tool_unavailable"

let discover t ctx agent =
  let names = names agent "tools" in
  if names = [] then Lwt.return []
  else
    let* tools = t.backend.list ctx in
    Lwt.return (List.map (find tools) names)

let schema tool = get tool "inputSchema"
let properties tool = fields (get (schema tool) "properties")

let visible tool =
  let props = List.remove_assoc "idempotency_key" (properties tool) in
  let keys = List.map (fun (k, _) -> `String k) props in
  put tool
    [
      ( "inputSchema",
        put (schema tool)
          [ ("properties", `Assoc props); ("required", `List keys) ] );
    ]

let rec canonical = function
  | `Assoc pairs ->
      `Assoc
        (List.sort compare (List.map (fun (k, v) -> (k, canonical v)) pairs))
  | `List l -> `List (List.map canonical l)
  | x -> x

let digest tool = sha (to_string (canonical tool))

let propose tools name args step =
  let tool = find tools name in
  let keys j = List.sort compare (List.map fst j) in
  require
    (keys (fields args) = keys (properties (visible tool))
    && String.length (to_string args) <= 16384);
  let id = "call_" ^ random 16 in
  let args =
    if List.mem_assoc "idempotency_key" (properties tool) then
      put args [ ("idempotency_key", `String id) ]
    else args
  in
  `Assoc
    [
      ("id", `String id);
      ("name", `String name);
      ("arguments", `String (to_string args));
      ("step", `Int step);
      ("contract", `String (digest tool));
    ]

let dispatch t ctx agent call =
  let name = string call "name" in
  let* resolved = Ontology.resolve t ctx (string agent "name") in
  let current =
    put resolved.agent
      [
        ("instructions", `String resolved.effective_instructions);
        ("tools", `List (List.map (fun s -> `String s) resolved.effective_tools));
      ]
  in
  if version current <> version agent then fail "agent_changed";
  let* tools = discover t ctx current in
  if digest (find tools name) <> string call "contract" then
    fail "contract_changed";
  let* result =
    t.backend.call ctx name (from_string (string call "arguments"))
  in
  let raw, receipt =
    Journal_store.Retention.receive ~store_large_tool_results:t.retain
      (string call "id")
      [ to_string result ]
  in
  let receipt = put receipt [ ("media_type", `String "application/json") ] in
  (match (get receipt "body", get receipt "bytes") with
  | `Null, `Int n -> Otel.omitted ctx n
  | _ -> ());
  Lwt.return (raw, receipt)
