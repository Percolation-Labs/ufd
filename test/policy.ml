open Ufd_core
open Json

let doc = from_file "../examples/policy.json"
let tree = Decision.compile doc
let run f = Lwt_main.run (Otel.trace f)

let reject code f =
  match f () with
  | exception Invalid s when s = code -> ()
  | exception Invalid s -> failwith ("expected " ^ code ^ ", got " ^ s)
  | _ -> failwith ("accepted " ^ code)

let change obj key value =
  `Assoc ((key, value) :: List.remove_assoc key (fields obj))

let rec rewrite id key value = function
  | `Assoc xs as obj when List.assoc_opt "id" xs = Some (`String id) ->
      change obj key value
  | `Assoc xs ->
      `Assoc (List.map (fun (k, v) -> (k, rewrite id key value v)) xs)
  | `List xs -> `List (List.map (rewrite id key value) xs)
  | x -> x

let compilation () =
  let bad id key value code =
    reject code (fun () -> Decision.compile (rewrite id key value doc))
  in
  bad "automatic" "name" (`String "missing") "unknown_reference";
  bad "eligible" "name" (`String "issue") "reference_type";
  bad "uncertain" "name" (`String "route") "decision_cycle";
  bad "uncertain" "id" (`String "manual") "duplicate_node";
  bad "other_mass" "label" (`String "human_review") "invalid_label";
  bad "admit" "min_probability" (`Float 1.1) "invalid_probability";
  bad "complete" "unit" (`String "dollars") "scale_mismatch";
  bad "complete" "minimum" (`Int 101) "scale_mismatch";
  bad "recent" "op" (`String "literal") "expected_predicate";
  bad "quality_score" "field" (`String "evidence") "field_type";
  bad "gate" "terms" (`List []) "empty_terms"

let input =
  from_string
    {|{"has_history":true,"age_days":30,"quality":70,"evidence":"private test evidence"}|}

let calls = ref 0

let provide _ (q : Decision.query) =
  incr calls;
  assert (
    q.labels = [ "duplicate"; "unrecognized"; "other" ]
    && q.evidence = "private test evidence");
  Lwt.return
    (from_string
       {|{"selected":"duplicate","evaluator_version":"fixture","probabilities":{"duplicate":0.87,"unrecognized":0.06,"other":0.07}}|})

let eval j = run (fun ctx -> Decision.evaluate ctx provide tree j)

let node r id =
  List.find (fun j -> string j "id" = id) (Util.to_list (get r "nodes"))

let outcome r = string r "outcome"
let skipped r id = Util.member "skipped" (node r id) = `Bool true
let simulate r j = run (fun ctx -> Decision.simulate ctx tree r (from_string j))

let guards () =
  calls := 0;
  let check j id =
    let r = eval (from_string j) in
    assert (outcome r = "human_review" && skipped r id && skipped r "classify")
  in
  check {|{"has_history":false}|} "age";
  check {|{"has_history":true,"age_days":31}|} "quality_score";
  check {|{"has_history":true,"age_days":30,"quality":69}|} "other_mass";
  reject "score_out_of_range" (fun () ->
      eval (change input "quality" (`Int 101)));
  reject "invalid_input" (fun () -> eval (change input "quality" (`Float 0.7)));
  assert (!calls = 0)

let replay () =
  calls := 0;
  let r = eval input in
  assert (outcome r = "duplicate" && !calls = 1);
  assert (
    get (node r "distribution") "outcome" = get (node r "selected") "outcome");
  assert (skipped r "manual");
  assert (
    get (node r "admit") "observed" = `Float 0.87
    && get (node r "admit") "passed" = `Bool true);
  assert (get (node r "complete") "observed" = `Int 70);
  reject "trace_mismatch" (fun () ->
      run (fun ctx ->
          Decision.replay_trace ctx tree
            (rewrite "admit" "min_probability" (`Float 0.1) r)));
  let again = run (fun ctx -> Decision.replay_trace ctx tree r) in
  assert (outcome again = "duplicate");
  let higher = simulate r {|{"admit":0.88}|} in
  assert (
    outcome (get higher "simulation") = "human_review"
    && get higher "changes" <> `List []);
  let risk = simulate r {|{"other_risk":0.07}|} in
  assert (skipped (get risk "simulation") "admit");
  reject "unknown_threshold" (fun () -> simulate r {|{"quality_score":0.3}|});
  reject "trace_mismatch" (fun () ->
      simulate (rewrite "gate" "outcome" (`Bool false) r) {|{"admit":0.8}|});
  let different =
    Decision.compile (rewrite "admit" "min_probability" (`Float 0.5) doc)
  in
  reject "definition_mismatch" (fun () ->
      run (fun ctx -> Decision.replay_trace ctx different r));
  assert (!calls = 1);
  ignore (eval input);
  assert (!calls = 2)

let unseen () =
  let new_choice =
    change
      (get (get (get doc "definitions") "issue") "root")
      "id" (`String "new_choice")
  in
  let changed =
    rewrite "admit" "fallback"
      (`Assoc
         [
           ("id", `String "retry");
           ("op", `String "accept");
           ("min_probability", `Float 0.9);
           ("judgment", new_choice);
           ( "fallback",
             get (get (get (get doc "definitions") "route") "root") "fallback"
           );
         ])
      doc
  in
  let graph = Decision.compile changed in
  calls := 0;
  let r = run (fun ctx -> Decision.evaluate ctx provide graph input) in
  assert (skipped r "new_choice");
  reject "unobserved_leaf" (fun () ->
      run (fun ctx ->
          Decision.simulate ctx graph r (from_string {|{"admit":0.9}|})));
  assert (!calls = 1)

let http () =
  let workflow : Agent.workflow =
    {
      name = "review";
      version = "v2";
      tool = "lookup";
      lookup = (fun ~input:_ -> assert false);
      evidence = (fun _ -> assert false);
      route = (fun _ -> assert false);
    }
  in
  let t = Agent.create (Journal_store.memory ()) provide workflow doc in
  let handle = Dream.test (Ufd_http.handler ~token:"local" t) in
  let post path body =
    let r =
      handle
        (Dream.request
           ~target:("/decisions/payment_review/" ^ path)
           ~method_:`POST
           ~headers:[ ("Authorization", "Bearer local") ]
           (to_string body))
    in
    assert (Dream.status r = `OK);
    from_string (Lwt_main.run (Dream.body r))
  in
  calls := 0;
  let saved = post "evaluate" input in
  let base = "evaluations/" ^ string saved "evaluation_id" ^ "/" in
  let changed = post (base ^ "simulate") (from_string {|{"admit":0.95}|}) in
  assert (outcome (get changed "simulation") = "human_review");
  assert (outcome (post (base ^ "replay") `Null) = "duplicate" && !calls = 1)

let () =
  compilation ();
  guards ();
  replay ();
  unseen ();
  http ();
  print_endline
    "Typed graph, scale bounds, shared choice, lazy guards and offline \
     simulation passed"
