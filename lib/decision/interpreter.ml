open Ufd_core
open Json
open Lwt.Syntax
open Ast

type query = { question : string; labels : string list; evidence : string }
type provider = Otel.t -> query -> Json.t Lwt.t
type source = Live of provider * Json.t | Recorded of (string * Json.t) list

let saved rows id =
  match List.assoc_opt id rows with
  | None -> fail "missing_node"
  | Some n -> (
      match List.assoc_opt "outcome" (fields n) with
      | None -> fail "unobserved_leaf"
      | Some x -> x)

let validate options j =
  let labels = List.map fst options in
  let selected = string j "selected"
  and version = string j "evaluator_version" in
  let ps =
    List.map (fun (k, v) -> (k, prob v)) (fields (get j "probabilities"))
  in
  require
    (version <> ""
    && String.length version <= 100
    && List.mem selected labels
    && List.sort compare (List.map fst ps) = List.sort compare labels
    && abs_float (List.fold_left (fun a (_, p) -> a +. p) 0. ps -. 1.) < 1e-8);
  {
    selected = List.assoc selected options;
    probabilities = List.map (fun (k, p) -> (List.assoc k options, p)) ps;
    evaluator_version = version;
  }

let record { selected = Destination selected; probabilities; evaluator_version }
    =
  `Assoc
    [
      ("selected", `String selected);
      ( "probabilities",
        `Assoc
          (List.map
             (fun (Destination label, p) -> (label, `Float p))
             probabilities) );
      ("evaluator_version", `String evaluator_version);
    ]

let choose ctx source id (c : choice) =
  match source with
  | Recorded rows -> Lwt.return (validate c.options (saved rows id))
  | Live (provider, input) ->
      let evidence =
        match List.assoc_opt c.field.key (fields input) with
        | Some v when String.trim (c.field.decode v) <> "" -> c.field.decode v
        | _ -> fail "missing_evidence"
      in
      Otel.span ctx Provider (fun p ->
          let* v =
            provider p
              {
                question = c.question;
                labels = List.map fst c.options;
                evidence;
              }
          in
          Lwt.return (validate c.options v))

type value = Value : 'a kind * 'a -> value

type state = {
  source : source;
  cache : (string, value) Hashtbl.t;
  mutable trace : Json.t list;
  overrides : (string * float) list;
  detailed : bool;
}

let encode : type a. a kind -> a -> Json.t =
 fun k x ->
  match k with
  | Truth -> `Bool x
  | Integer -> `Int x
  | Route ->
      let (Destination s) = x in
      `String s
  | Judgment -> record x
  | Chance ->
      let (Probability p) = x in
      `Float p
  | Rating ->
      let (Points n) = x in
      `Int n

let threshold st id p = Option.value (List.assoc_opt id st.overrides) ~default:p

let cached : type a. state -> a node -> a =
 fun st node ->
  match Hashtbl.find st.cache node.id with
  | Value (kind, x) -> (
      match Ast.equal node.kind kind with
      | Some Same -> x
      | None -> fail "cache_type")

let comparison value minimum =
  [
    ("observed", `Float value);
    ("min_probability", `Float minimum);
    ("passed", `Bool (value >= minimum));
  ]

let detail : type a. state -> a node -> (string * Json.t) list =
 fun st node ->
  if not st.detailed then []
  else
    match node.expr with
    | Ref (name, target) ->
        [ ("reference", `String name); ("target", `String target.id) ]
    | Score (s, _) ->
        [
          ( "scale",
            `Assoc
              [
                ("min", `Int s.low);
                ("max", `Int s.high);
                ("unit", `String s.unit_name);
              ] );
        ]
    | Accept (n, p, _) ->
        let judgment = cached st n in
        comparison
          (List.assoc judgment.selected judgment.probabilities)
          (threshold st node.id p)
    | At_least (n, p) ->
        let (Probability value) = cached st n in
        comparison value (threshold st node.id p)
    | Score_at_least (n, m) ->
        let (Points value) = cached st n in
        [
          ("unit", `String (scale n).unit_name);
          ("minimum", `Int m);
          ("observed", `Int value);
          ("passed", `Bool (value >= m));
        ]
    | Probability_of (_, Destination label) -> [ ("label", `String label) ]
    | _ -> []

let field st id f =
  let v =
    match st.source with
    | Live (_, input) -> get input f.key
    | Recorded rows -> saved rows id
  in
  f.decode v

let rec eval : type a. state -> Otel.t -> a node -> a Lwt.t =
 fun st parent n ->
  if Hashtbl.mem st.cache n.id then Lwt.return (cached st n)
  else
    Otel.span parent Node @@ fun ctx ->
    let start = Otel.now () in
    let* x = compute st ctx n in
    let elapsed = int_of_float ((Otel.now () -. start) *. 1e6) in
    Hashtbl.add st.cache n.id (Value (n.kind, x));
    st.trace <-
      `Assoc
        ([
           ("id", `String n.id);
           ("outcome", encode n.kind x);
           ("elapsed_us", `Int elapsed);
         ]
        @ detail st n)
      :: st.trace;
    Lwt.return x

and compute : type a. state -> Otel.t -> a node -> a Lwt.t =
 fun st ctx n ->
  let visit node = eval st ctx node in
  match n.expr with
  | Field f -> Lwt.return (field st n.id f)
  | Constant x -> Lwt.return x
  | Ref (_, node) -> visit node
  | If (test, a, b) ->
      let* yes = visit test in
      visit (if yes then a else b)
  | Choose c -> choose ctx st.source n.id c
  | Accept (j, p, f) ->
      let* v = visit j in
      if List.assoc v.selected v.probabilities >= threshold st n.id p then
        Lwt.return v.selected
      else visit f
  | And terms -> Lwt_list.for_all_s visit terms
  | Or terms -> Lwt_list.exists_s visit terms
  | Not term ->
      let* b = visit term in
      Lwt.return (not b)
  | Greater (a, b) ->
      let* l = visit a in
      let* r = visit b in
      Lwt.return (l > r)
  | Score (s, f) ->
      let x = field st n.id f in
      if x < s.low || x > s.high then fail "score_out_of_range";
      Lwt.return (Points x)
  | Score_at_least (node, m) ->
      let* (Points x) = visit node in
      Lwt.return (x >= m)
  | Probability_of (j, label) ->
      let* v = visit j in
      Lwt.return (Probability (List.assoc label v.probabilities))
  | At_least (node, p) ->
      let* (Probability x) = visit node in
      Lwt.return (x >= threshold st n.id p)

let interpret ctx source overrides (t : Ast.t) =
  Otel.span ctx Evaluation @@ fun ctx ->
  let st =
    {
      source;
      overrides;
      cache = Hashtbl.create 32;
      trace = [];
      detailed = t.format = 2 || overrides <> [];
    }
  in
  let* (Destination value) = eval st ctx t.root in
  let skipped =
    List.filter_map
      (fun id ->
        if Hashtbl.mem st.cache id then None
        else Some (`Assoc [ ("id", `String id); ("skipped", `Bool true) ]))
      t.ids
  in
  let extra =
    if t.format = 2 then [ ("definition", `String t.digest) ] else []
  in
  Lwt.return
    (`Assoc
       ([
          ("outcome", `String value);
          ("nodes", `List (List.rev_append st.trace skipped));
        ]
       @ extra))

let evaluate ctx provider t input =
  List.iter
    (fun (k, v) ->
      match (List.assoc_opt k t.inputs, v) with
      | Some "bool", `Bool _ | Some "text", `String _ | Some "int", `Int _ -> ()
      | _ -> fail "invalid_input")
    (fields input);
  interpret ctx (Live (provider, input)) [] t

let recorded ctx t rows overrides = interpret ctx (Recorded rows) overrides t
