open Ufd_core
open Json
open Ports
open Lwt.Syntax

let put j pairs =
  `Assoc
    (pairs @ List.filter (fun (k, _) -> not (List.mem_assoc k pairs)) (fields j))

let int j k = match get j k with `Int n -> n | _ -> fail "expected_integer"
let version j = if j = `Null then 0 else int j "version"
let names j key = match get j key with `List [] -> [] | v -> strings v

let commit t ctx rows =
  let* ok = Journal_store.append t.db ctx rows in
  if ok then Lwt.return_unit else fail "conflict"

let read t ctx kind id =
  Id.validate id;
  Journal_store.read t.db ctx kind id

let fetch t ctx kind id =
  let* j = read t ctx kind id in
  if j = `Null then fail "not_found" else Lwt.return j

let allowed j ks = List.iter (fun (k, _) -> require (List.mem k ks)) (fields j)

let validate j =
  allowed j
    [
      "name";
      "model";
      "instructions";
      "tools";
      "skills";
      "decision_models";
      "tool_pins";
      "skill_pins";
      "approval_tools";
      "enabled";
      "max_steps";
      "version";
      "custom_event";
      "valid_from_ms";
      "valid_to_ms";
    ];
  Id.validate (string j "name");
  let check k n =
    let s = string j k in
    require (String.trim s <> "" && String.length s <= n)
  in
  check "model" 128;
  check "instructions" 16384;
  require (List.mem (get j "enabled") [ `Bool true; `Bool false ]);
  require (int j "max_steps" >= 1 && int j "max_steps" <= 8);
  let tools = names j "tools" in
  require (List.length tools <= 64);
  List.iter Id.validate tools;
  let skills =
    match Util.member "skills" j with `List _ -> names j "skills" | _ -> []
  in
  List.iter Id.validate skills;
  List.iter
    (fun s -> require (List.mem s tools || skills <> []))
    (names j "approval_tools");
  if get j "custom_event" <> `Null then check "custom_event" 128

let pin_opt t ctx edge_kind kind items =
  let one k =
    let* doc = Journal_store.read t.db ctx kind k in
    if doc = `Null then Lwt.return_none
    else
      let r = match Util.member "version" doc with `Int v -> v | _ -> 1 in
      let edge =
        `Assoc
          [
            ("edge_kind", `String edge_kind);
            ("target_type", `String kind);
            ("target_key", `String k);
            ("target_rev", `Int r);
          ]
      in
      Lwt.return_some ((k, r), edge)
  in
  let* res = Lwt_list.map_s one items in
  Lwt.return (List.filter_map Fun.id res)

let opt_names j k = match Util.member k j with `List _ -> names j k | _ -> []

let pin_agent t ctx agent =
  let* t_pins = pin_opt t ctx "uses_tool" "tool" (names agent "tools") in
  let* s_pins = pin_opt t ctx "uses_skill" "skill" (opt_names agent "skills") in
  let* d_pins =
    pin_opt t ctx "uses_decision_model" "decision_model"
      (opt_names agent "decision_models")
  in
  let to_pin ((k, v), _) =
    `Assoc [ ("name", `String k); ("version", `Int v) ]
  in
  let extra =
    (if t_pins <> [] then [ ("tool_pins", `List (List.map to_pin t_pins)) ]
     else [])
    @
    if s_pins <> [] then [ ("skill_pins", `List (List.map to_pin s_pins)) ]
    else []
  in
  let agent = if extra = [] then agent else put agent extra in
  Lwt.return (agent, List.map snd (s_pins @ t_pins @ d_pins))

let save t ctx existing j =
  let defaults =
    `Assoc
      [
        ("enabled", `Bool true);
        ("approval_tools", `List []);
        ("tools", `List []);
        ("max_steps", `Int 4);
        ("custom_event", `Null);
      ]
  in
  let base =
    match existing with
    | None -> defaults
    | Some name ->
        require (string j "name" = name);
        j
  in
  let rev =
    match existing with
    | None -> 1
    | Some _ ->
        require (version j > 0);
        version j + 1
  in
  let agent = put (put base (fields j)) [ ("version", `Int rev) ] in
  validate agent;
  let* agent, refs = pin_agent t ctx agent in
  let* () =
    commit t ctx
      [ Journal_store.row ~rev ~refs "agent" (string agent "name") "" agent ]
  in
  Lwt.return agent

let patch t ctx id j =
  allowed j [ "title"; "archived"; "version" ];
  let* old = fetch t ctx "chat" id in
  if get old "active" <> `Null || version old <> version j then fail "conflict";
  let rev = version old + 1 in
  let next = put (put old (fields j)) [ ("version", `Int rev) ] in
  let title = string next "title" in
  require
    (String.trim title <> ""
    && String.length title <= 256
    && List.mem (get next "archived") [ `Bool true; `Bool false ]);
  let* () = commit t ctx [ Journal_store.row ~rev "chat" id id next ] in
  Lwt.return next

let hydrate t ctx j =
  if Util.member "role" j <> `String "tool" || get j "content" <> `Null then
    Lwt.return j
  else
    let* receipt = fetch t ctx "tool_result" (string j "toolCallId") in
    Lwt.return (put j [ ("content", get receipt "body") ])

let page t ctx kind thread after limit =
  require (after >= 0 && limit >= 1 && limit <= 100);
  let* rows = Journal_store.page t.db ctx kind thread after (limit + 1) in
  let all = Util.to_list rows in
  let items = List.filteri (fun i _ -> i < limit) all in
  let* items =
    if kind = "message" then Lwt_list.map_s (hydrate t ctx) items
    else Lwt.return items
  in
  let next =
    if List.length all > limit then get (List.nth items (limit - 1)) "seq"
    else `Null
  in
  Lwt.return (`Assoc [ ("items", `List items); ("next_after", next) ])
