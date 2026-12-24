open Ufd_core
open Lwt.Syntax

let load path = Decision.compile (Json.from_file path)
let no_model _ _ = failwith "deterministic policy must not invoke model"

let eval_check ctx tree input expected =
  let* trace = Decision.evaluate ctx no_model tree input in
  assert (Json.string trace "outcome" = expected);
  let+ replayed = Decision.replay_trace ctx tree trace in
  assert (Json.string replayed "outcome" = expected)

let test_refund_gate ctx =
  let tree = load "../examples/decisions/refund_gate.json" in
  let mk amt age trust receipt vip =
    `Assoc
      [
        ("amount_cents", `Int amt);
        ("account_age_days", `Int age);
        ("trust_score", `Int trust);
        ("has_receipt", `Bool receipt);
        ("is_vip", `Bool vip);
      ]
  in
  Lwt_list.iter_s
    (fun (i, exp) -> eval_check ctx tree i exp)
    [
      (mk 4500 120 88 true false, "allow");
      (mk 10000 5 70 true true, "allow");
      (mk 45000 120 88 true true, "require_approval");
      (mk 4500 10 88 true false, "require_approval");
      (mk 4500 120 50 true false, "require_approval");
      (mk 4500 120 88 false false, "deny");
      (mk 600000 120 99 true true, "deny");
      (mk 4500 120 15 true false, "deny");
    ]

let test_deploy_release ctx =
  let deploy = load "../examples/decisions/deploy_release.json" in
  let mk ci rb fr bps cov =
    `Assoc
      [
        ("tests_passed", `Bool ci);
        ("rollback_ready", `Bool rb);
        ("is_freeze_window", `Bool fr);
        ("canary_error_bps", `Int bps);
        ("coverage_pct", `Int cov);
      ]
  in
  Lwt_list.iter_s
    (fun (i, exp) -> eval_check ctx deploy i exp)
    [
      (mk true true false 10 88, "allow");
      (mk true true true 10 88, "require_approval");
      (mk true true false 40 88, "require_approval");
      (mk true true false 10 75, "require_approval");
      (mk false true false 0 95, "deny");
      (mk true false false 0 95, "deny");
      (mk true true false 250 95, "deny");
    ]

let test_data_export ctx =
  let exp_tree = load "../examples/decisions/data_export_gate.json" in
  let mk pii dpa rows sens =
    `Assoc
      [
        ("contains_pii", `Bool pii);
        ("has_signed_dpa", `Bool dpa);
        ("row_count", `Int rows);
        ("sensitivity_score", `Int sens);
      ]
  in
  Lwt_list.iter_s
    (fun (i, exp) -> eval_check ctx exp_tree i exp)
    [
      (mk false false 500 20, "allow");
      (mk true true 500 20, "allow");
      (mk true true 25000 45, "require_approval");
      (mk false false 500 85, "require_approval");
      (mk true false 10 10, "deny");
    ]

let stub_classifier calls probs _ _ =
  incr calls;
  let selected, _ =
    List.fold_left
      (fun (bk, bv) (k, v) -> if v > bv then (k, v) else (bk, bv))
      ("", -1.) probs
  in
  Lwt.return
    (`Assoc
       [
         ("selected", `String selected);
         ("evaluator_version", `String "stub-1");
         ("probabilities", `Assoc (List.map (fun (k, v) -> (k, `Float v)) probs));
       ])

let test_support_triage ctx =
  let tree = load "../examples/decisions/support_triage.json" in
  let mk ent repro sev =
    `Assoc
      [
        ("is_enterprise", `Bool ent);
        ("has_repro", `Bool repro);
        ("severity_score", `Int sev);
        ("ticket_body", `String "503 errors on webhook endpoint");
      ]
  in
  (* Critical severity with repro short-circuits with 0 model calls. *)
  let* () = eval_check ctx tree (mk true true 95) "outage" in
  (* Shared judgment is evaluated at most once across 3 ref sites. *)
  let calls = ref 0 in
  let probs =
    [
      ("billing", 0.05); ("security", 0.12); ("outage", 0.22); ("general", 0.61);
    ]
  in
  let* trace =
    Decision.evaluate ctx (stub_classifier calls probs) tree (mk true false 60)
  in
  assert (!calls = 1);
  assert (Json.string trace "outcome" = "human_review");
  let* replayed = Decision.replay_trace ctx tree trace in
  assert (Json.string replayed "outcome" = "human_review");
  (* Lowering security_floor to 0.10 flips outcome to security at zero model cost. *)
  let* sim_sec =
    Decision.simulate ctx tree trace
      (`Assoc [ ("security_floor", `Float 0.10) ])
  in
  assert (Json.string (Json.get sim_sec "simulation") "outcome" = "security");
  (* Lowering outage_floor to 0.20 flips enterprise ticket to outage. *)
  let+ sim_out =
    Decision.simulate ctx tree trace (`Assoc [ ("outage_floor", `Float 0.20) ])
  in
  assert (Json.string (Json.get sim_out "simulation") "outcome" = "outage")

let () =
  Lwt_main.run
    (Otel.trace (fun ctx ->
         let* () = test_refund_gate ctx in
         let* () = test_deploy_release ctx in
         let* () = test_data_export ctx in
         test_support_triage ctx));
  print_endline
    "All decision cookbook policies, replays, and simulations passed"
