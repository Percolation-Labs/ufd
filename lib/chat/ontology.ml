open Ufd_core
open Json
open Ports
open Lwt.Syntax

type resolved = {
  agent : Json.t;
  effective_instructions : string;
  effective_tools : string list;
  skill_refs : (string * int) list;
  tool_refs : (string * int) list;
  decision_model_refs : (string * int) list;
  drifted : bool;
  observations : Json.t list;
}

let ref_edge ?rev ~edge_kind ~target_type ~target_key () =
  `Assoc
    [
      ("edge_kind", `String edge_kind);
      ("target_type", `String target_type);
      ("target_key", `String target_key);
      ("target_rev", match rev with None -> `Null | Some n -> `Int n);
    ]

let opt_list j k =
  match Util.member k j with
  | `List [] -> []
  | `List xs -> strings (`List xs)
  | _ -> []

let parse_payload node =
  match Util.member "payload" node with
  | `String s -> ( try from_string s with _ -> `Null)
  | v -> v

let rec canonical = function
  | `Assoc fs ->
      `Assoc (List.sort compare (List.map (fun (k, v) -> (k, canonical v)) fs))
  | `List xs -> `List (List.map canonical xs)
  | x -> x

let contract_of tool = sha (to_string (canonical tool))

let sync_one t ctx tool =
  let name = string tool "name" and contract = contract_of tool in
  let* existing = Journal_store.read t.db ctx "tool" name in
  let unchanged =
    existing <> `Null && Util.member "contract" existing = `String contract
  in
  if unchanged then Lwt.return existing
  else
    let rev = if existing = `Null then 1 else Catalog.version existing + 1 in
    let desc =
      match Util.member "description" tool with `String s -> s | _ -> ""
    in
    let record =
      `Assoc
        [
          ("name", `String name);
          ("description", `String desc);
          ("input_schema", get tool "inputSchema");
          ("contract", `String contract);
          ("scope", `String "");
          ("source", `String "uf:mcp");
          ("version", `Int rev);
        ]
    in
    let* () =
      Catalog.commit t ctx [ Journal_store.row ~rev "tool" name "" record ]
    in
    Lwt.return record

let sync_tools ?tools t ctx =
  let* list =
    match tools with Some xs -> Lwt.return xs | None -> t.backend.list ctx
  in
  Lwt_list.map_s (sync_one t ctx) list

let pin_entity t ctx ~edge_kind ~kind name =
  let* doc = Journal_store.read t.db ctx kind name in
  if doc = `Null then fail ("missing_" ^ kind)
  else
    let rev = Catalog.version doc in
    Lwt.return
      ( (name, rev),
        ref_edge ~rev ~edge_kind ~target_type:kind ~target_key:name () )

let save_skill t ctx existing j =
  let name = string j "name" in
  Id.validate name;
  Option.iter (fun n -> require (n = name)) existing;
  let tools = opt_list j "tools" in
  List.iter Id.validate tools;
  let* pinned =
    Lwt_list.map_s (pin_entity t ctx ~edge_kind:"uses_tool" ~kind:"tool") tools
  in
  let rev =
    match existing with
    | None -> 1
    | Some _ ->
        require (Catalog.version j > 0);
        Catalog.version j + 1
  in
  let pins =
    `List
      (List.map
         (fun ((k, v), _) ->
           `Assoc [ ("name", `String k); ("version", `Int v) ])
         pinned)
  in
  let skill = Catalog.put j [ ("version", `Int rev); ("tool_pins", pins) ] in
  let refs = List.map snd pinned in
  let* () =
    Catalog.commit t ctx [ Journal_store.row ~rev ~refs "skill" name "" skill ]
  in
  Lwt.return skill

let is_drift o =
  match Util.member "status" o with
  | `String ("changed" | "retracted" | "unavailable") -> true
  | _ -> false

let node_rev n = match Util.member "rev" n with `Int v -> v | _ -> 1

let skill_inst n =
  match Util.member "instructions" (parse_payload n) with
  | `String s when String.trim s <> "" -> Some s
  | _ -> None

let node_key n =
  match Util.member "key" n with `String k -> Some k | _ -> None

let fill_agent_defaults rev p =
  let ensure k v fs = if List.mem_assoc k fs then fs else (k, v) :: fs in
  match p with
  | `Assoc fs ->
      `Assoc
        (fs
        |> ensure "version" (`Int rev)
        |> ensure "tools" (`List [])
        |> ensure "approval_tools" (`List [])
        |> ensure "enabled" (`Bool true)
        |> ensure "max_steps" (`Int 4)
        |> ensure "custom_event" `Null)
  | other -> other

let resolve_from_graph doc =
  if Util.member "found" doc <> `Bool true then fail "not_found";
  let seed = get doc "seed" and nodes = Util.to_list (get doc "nodes") in
  let observations = Util.to_list (get doc "ref_observations") in
  let agent = fill_agent_defaults (node_rev seed) (parse_payload seed) in
  let by ty =
    List.filter (fun n -> Util.member "entity_type" n = `String ty) nodes
  in
  let skills = by "skill" and tools = by "tool" and dms = by "decision_model" in
  let base =
    match Util.member "instructions" agent with `String s -> s | _ -> ""
  in
  let eff_tools =
    opt_list agent "tools" @ List.filter_map node_key tools
    |> List.sort_uniq String.compare
  in
  let to_ref n = (string n "key", node_rev n) in
  {
    agent;
    effective_instructions =
      String.concat "\n\n" (base :: List.filter_map skill_inst skills);
    effective_tools = eff_tools;
    skill_refs = List.map to_ref skills;
    tool_refs = List.map to_ref tools;
    decision_model_refs = List.map to_ref dms;
    drifted = List.exists is_drift observations;
    observations;
  }

let check_pins t ctx kind pins =
  let check_one pin =
    let name = string pin "name" and cited = Catalog.int pin "version" in
    let* cur = Journal_store.read t.db ctx kind name in
    if cur = `Null then
      Lwt.return_some
        (`Assoc
           [
             ("status", `String "unavailable");
             ("target_type", `String kind);
             ("target_key", `String name);
             ("cited_rev", `Int cited);
           ])
    else
      let rev = Catalog.version cur in
      if rev <> cited then
        Lwt.return_some
          (`Assoc
             [
               ("status", `String "changed");
               ("target_type", `String kind);
               ("target_key", `String name);
               ("cited_rev", `Int cited);
               ("current_rev", `Int rev);
             ])
      else Lwt.return_none
  in
  let* res = Lwt_list.map_s check_one pins in
  Lwt.return (List.filter_map Fun.id res)

let load_skills t ctx names =
  Lwt_list.map_s
    (fun name ->
      let* sk = Catalog.fetch t ctx "skill" name in
      let pins =
        match Util.member "tool_pins" sk with `List xs -> xs | _ -> []
      in
      let* obs = check_pins t ctx "tool" pins in
      Lwt.return (name, sk, obs))
    names

let pins_of j k = match Util.member k j with `List xs -> xs | _ -> []
let text_of j k = match Util.member k j with `String s -> s | _ -> ""

let resolve_fallback t ctx name =
  let* agent = Catalog.fetch t ctx "agent" name in
  let* skills = load_skills t ctx (opt_list agent "skills") in
  let* obs_t = check_pins t ctx "tool" (pins_of agent "tool_pins") in
  let* obs_s = check_pins t ctx "skill" (pins_of agent "skill_pins") in
  let observations =
    obs_t @ obs_s @ List.concat_map (fun (_, _, o) -> o) skills
  in
  let skill_insts =
    List.filter_map
      (fun (_, sk, _) ->
        let s = text_of sk "instructions" in
        if String.trim s = "" then None else Some s)
      skills
  in
  let eff_tools =
    opt_list agent "tools"
    @ List.concat_map (fun (_, sk, _) -> opt_list sk "tools") skills
    |> List.sort_uniq String.compare
  in
  Lwt.return
    {
      agent;
      effective_instructions =
        String.concat "\n\n" (text_of agent "instructions" :: skill_insts);
      effective_tools = eff_tools;
      skill_refs = List.map (fun (n, sk, _) -> (n, Catalog.version sk)) skills;
      tool_refs = [];
      decision_model_refs = [];
      drifted = observations <> [];
      observations;
    }

let resolve ?valid_at ?(enforce = true) t ctx name =
  let* g =
    Journal_store.graph t.db ctx ~direction:"out" ?valid_at ~entity_type:"agent"
      ~key:name ()
  in
  let* res =
    if g <> `Null then Lwt.return (resolve_from_graph g)
    else resolve_fallback t ctx name
  in
  if enforce && res.drifted then fail "ontology_drift";
  Lwt.return res

let resolve_json ?valid_at t ctx name =
  let* r = resolve ?valid_at ~enforce:false t ctx name in
  let pair_json (k, v) = `Assoc [ ("name", `String k); ("rev", `Int v) ] in
  Lwt.return
    (`Assoc
       [
         ("agent", r.agent);
         ("effective_instructions", `String r.effective_instructions);
         ( "effective_tools",
           `List (List.map (fun s -> `String s) r.effective_tools) );
         ("skills", `List (List.map pair_json r.skill_refs));
         ("tools", `List (List.map pair_json r.tool_refs));
         ("decision_models", `List (List.map pair_json r.decision_model_refs));
         ("drifted", `Bool r.drifted);
         ("ref_observations", `List r.observations);
       ])

let dependents ?valid_at t ctx entity_type key =
  let* g =
    Journal_store.graph t.db ctx ~direction:"in" ?valid_at ~entity_type ~key ()
  in
  if g <> `Null then Lwt.return g
  else
    Lwt.return
      (`Assoc
         [
           ("entity_type", `String entity_type);
           ("key", `String key);
           ("nodes", `List []);
           ("edges", `List []);
         ])
