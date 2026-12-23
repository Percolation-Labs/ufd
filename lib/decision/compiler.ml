open Ufd_core
open Json
open Ast

type packed = Node : 'a node -> packed

type state = {
  inputs : (string * string) list;
  destinations : (string * destination) list;
  defs : (string * Json.t) list;
  mutable path : string list;
  mutable built : (string * packed) list;
  mutable ids : string list;
  mutable thresholds : string list;
  format : int;
}

let int = function `Int i -> i | _ -> fail "expected_integer"
let bool = function `Bool b -> b | _ -> fail "expected_bool"

let field st j k typ decode =
  let key = string j k in
  if not (List.mem (key, typ) st.inputs) then fail "field_type";
  { key; decode }

let destination options label =
  match List.assoc_opt label options with
  | Some d -> d
  | None -> fail "invalid_label"

let choice st j =
  require (string j "evaluator" = "jev");
  let labels = strings (get j "labels") in
  let question = string j "question" in
  require (List.length labels <= 255 && String.trim question <> "");
  let options =
    List.map (fun label -> (label, destination st.destinations label)) labels
  in
  Choose { options; question; field = field st j "context_field" "text" str }

let rating st j =
  let v = get j "scale" in
  let unit_name = string v "unit"
  and low = int (get v "min")
  and high = int (get v "max") in
  if String.trim unit_name = "" || low >= high then fail "invalid_scale";
  Score ({ unit_name; low; high }, field st j "field" "int" int)

let type_name : type a. a kind -> string = function
  | Truth -> "bool"
  | Integer -> "int"
  | Route -> "decision"
  | Judgment -> "judgment"
  | Rating -> "score"
  | Chance -> "probability"

let threshold st id j k =
  let p = prob (get j k) in
  st.thresholds <- id :: st.thresholds;
  p

let rec compile_node : type a. state -> a kind -> Json.t -> a node =
 fun st kind j ->
  let id = string j "id" and op = string j "op" in
  if id = "" || List.mem id st.ids then fail "duplicate_node";
  if List.length st.ids >= 1024 then fail "graph_limit";
  st.ids <- id :: st.ids;
  if
    st.format = 1
    && not (List.mem op [ "field"; "literal"; "if"; "accept"; "choose" ])
  then fail "unsupported_operation";
  let expr : a expr =
    match (op, kind) with
    | "ref", _ ->
        let name = string j "name" in
        Ref (name, resolve st kind name)
    | _, Truth -> predicate st id op j
    | "field", Integer -> Field (field st j "name" "int" int)
    | "int", Integer -> Constant (int (get j "value"))
    | "literal", Route ->
        Constant (destination st.destinations (string j "value"))
    | "if", Route ->
        If
          ( compile_node st Truth (get j "test"),
            compile_node st Route (get j "then"),
            compile_node st Route (get j "else") )
    | "accept", Route ->
        Accept
          ( compile_node st Judgment (get j "judgment"),
            threshold st id j "min_probability",
            compile_node st Route (get j "fallback") )
    | "choose", Judgment -> choice st j
    | "score", Rating -> rating st j
    | "probability", Chance ->
        let node = compile_node st Judgment (get j "judgment") in
        Probability_of (node, destination (options node) (string j "label"))
    | _ -> fail "expression_type"
  in
  { kind; id; expr }

and predicate st id op j : bool expr =
  let sub kind key = compile_node st kind (get j key) in
  let terms () =
    match get j "terms" with
    | `List (_ :: _ as xs) -> List.map (compile_node st Truth) xs
    | _ -> fail "empty_terms"
  in
  match op with
  | "field" -> Field (field st j "name" "bool" bool)
  | "bool" -> Constant (bool (get j "value"))
  | "and" -> And (terms ())
  | "or" -> Or (terms ())
  | "not" -> Not (sub Truth "term")
  | "greater" -> Greater (sub Integer "left", sub Integer "right")
  | "at_least" ->
      At_least (sub Chance "probability", threshold st id j "min_probability")
  | "score_at_least" ->
      let node = sub Rating "score" in
      let s = scale node and minimum = int (get j "minimum") in
      if string j "unit" <> s.unit_name || minimum < s.low || minimum > s.high
      then fail "scale_mismatch";
      Score_at_least (node, minimum)
  | _ -> fail "expected_predicate"

and resolve : type a. state -> a kind -> string -> a node =
 fun st kind name ->
  if List.mem name st.path then fail "decision_cycle";
  match List.assoc_opt name st.built with
  | Some (Node n) -> (
      match equal kind n.kind with
      | Some Same -> n
      | None -> fail "reference_type")
  | None ->
      let def =
        match List.assoc_opt name st.defs with
        | Some d -> d
        | None -> fail "unknown_reference"
      in
      if string def "type" <> type_name kind then fail "reference_type";
      st.path <- name :: st.path;
      let n = compile_node st kind (get def "root") in
      st.path <- List.tl st.path;
      st.built <- (name, Node n) :: st.built;
      n

let context inputs destinations defs format =
  {
    inputs;
    destinations;
    defs;
    format;
    path = [];
    built = [];
    ids = [];
    thresholds = [];
  }

let compile doc =
  let format = int (get doc "format") in
  require (format = 1 || format = 2);
  let name = string doc "name" and outputs = strings (get doc "output") in
  let inputs =
    List.map
      (fun (k, v) ->
        let ty = str v in
        require (ty = "bool" || ty = "text" || (format = 2 && ty = "int"));
        (k, ty))
      (fields (get doc "input"))
  in
  let defs =
    match List.assoc_opt "definitions" (fields doc) with
    | None -> []
    | Some j when format = 2 -> fields j
    | _ -> fail "unsupported_definitions"
  in
  List.iter
    (fun (k, _) ->
      Id.validate k;
      require (k <> name))
    defs;
  let destinations = List.map (fun k -> (k, Destination k)) outputs in
  let st = context inputs destinations defs format in
  let root = compile_node st Route (get doc "root") in
  if List.length st.built <> List.length defs then fail "unused_definition";
  let digest = sha (to_string (sort doc)) in
  {
    root;
    inputs;
    name;
    outputs;
    format;
    digest;
    ids = List.rev st.ids;
    thresholds = st.thresholds;
  }
