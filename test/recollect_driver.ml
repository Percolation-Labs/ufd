open Ufd_core
open Json
open Lwt.Syntax

type frame = { lsn : int; rev : int; payload : string }

let store_key et k = et ^ "\000" ^ k
let respond_json ?(status = `OK) j = Dream.json ~status (to_string j)

let handle_append_batch tbl lsn_ref body =
  let j = from_string body in
  let events = Util.to_list (get j "events") in
  let ok =
    List.for_all
      (fun ev ->
        let et = string ev "entity_type" and k = string ev "key" in
        let exp = Util.to_int (get ev "expected_rev") in
        let cur =
          match Hashtbl.find_opt tbl (store_key et k) with
          | None -> 0
          | Some f -> f.rev
        in
        cur = exp)
      events
  in
  if not ok then
    respond_json ~status:`Conflict
      (`Assoc [ ("outcome", `String "rejected"); ("error", `String "cas") ])
  else (
    List.iter
      (fun ev ->
        incr lsn_ref;
        let et = string ev "entity_type" and k = string ev "key" in
        let cur =
          match Hashtbl.find_opt tbl (store_key et k) with
          | None -> 0
          | Some f -> f.rev
        in
        Hashtbl.replace tbl (store_key et k)
          { lsn = !lsn_ref; rev = cur + 1; payload = string ev "payload" })
      events;
    respond_json (`Assoc [ ("committed", `Int (List.length events)) ]))

let handle_keys tbl req =
  let et = Option.value (Dream.query req "type") ~default:"" in
  let prefix = Option.value (Dream.query req "prefix") ~default:"" in
  let keys =
    Hashtbl.fold
      (fun sk f acc ->
        match String.split_on_char '\000' sk with
        | [ t; k ] when t = et && String.starts_with ~prefix k ->
            `Assoc [ ("key", `String k); ("latest_lsn", `Int f.lsn) ] :: acc
        | _ -> acc)
      tbl []
  in
  respond_json (`Assoc [ ("keys", `List keys) ])

let handle_entity tbl req =
  let et = Option.value (Dream.query req "type") ~default:"" in
  let k = Option.value (Dream.query req "key") ~default:"" in
  match Hashtbl.find_opt tbl (store_key et k) with
  | None -> respond_json ~status:`Not_Found (`Assoc [ ("found", `Bool false) ])
  | Some f ->
      respond_json
        (`Assoc
           [
             ("found", `Bool true);
             ("rev", `Int f.rev);
             ("lsn", `Int f.lsn);
             ("payload", `String f.payload);
           ])

let with_stub f =
  let tbl = Hashtbl.create 32 and lsn = ref 0 and replay_hits = ref 0 in
  let sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.bind sock (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname sock with Unix.ADDR_INET (_, p) -> p | _ -> 0
  in
  Unix.close sock;
  let stop, wake = Lwt.wait () in
  let server =
    Dream.serve ~stop ~interface:"127.0.0.1" ~port
    @@ Dream.router
         [
           Dream.post "/v1/append-batch" (fun req ->
               let* b = Dream.body req in
               handle_append_batch tbl lsn b);
           Dream.get "/v1/keys" (handle_keys tbl);
           Dream.get "/v1/entity" (handle_entity tbl);
           Dream.get "/v1/replay" (fun _ ->
               incr replay_hits;
               respond_json (`Assoc [ ("frames", `List []) ]));
         ]
  in
  let* () = Lwt_unix.sleep 0.05 in
  Lwt.finalize
    (fun () -> f (Printf.sprintf "http://127.0.0.1:%d" port) replay_hits)
    (fun () ->
      Lwt.wakeup_later wake ();
      server)

let test_indexed_recollect () =
  with_stub @@ fun url replay_hits ->
  let db = Journal_store.recollect ~url ~namespace:"test" () in
  let _ = Journal_store.recollect ~url:"https://ufs.example.com" () in
  Otel.trace @@ fun ctx ->
  let r1 =
    Journal_store.row "message" "m1" "t1" (`Assoc [ ("text", `String "hi") ])
  in
  let r2 =
    Journal_store.row "message" "m2" "t2" (`Assoc [ ("text", `String "other") ])
  in
  let r3 =
    Journal_store.row "message" "m3" "t1" (`Assoc [ ("text", `String "yo") ])
  in
  let* ok1 = Journal_store.append db ctx [ r1; r2; r3 ] in
  assert ok1;
  let* conflict = Journal_store.append db ctx [ r1 ] in
  assert (not conflict);
  let* hist = Journal_store.history db ctx "t1" in
  assert (List.length (Util.to_list hist) = 2);
  let* pg = Journal_store.page db ctx "message" "t1" 0 1 in
  assert (List.length (Util.to_list pg) = 1);
  assert (!replay_hits = 0);
  Lwt.return_unit

let gt_node id cutoff =
  `Assoc
    [
      ("id", `String id);
      ("op", `String "greater");
      ( "left",
        `Assoc
          [
            ("id", `String (id ^ "_f"));
            ("op", `String "field");
            ("name", `String "amount");
          ] );
      ( "right",
        `Assoc
          [
            ("id", `String (id ^ "_c"));
            ("op", `String "int");
            ("value", `Int cutoff);
          ] );
    ]

let lit_node id v =
  `Assoc [ ("id", `String id); ("op", `String "literal"); ("value", `String v) ]

let policy_model () =
  `Assoc
    [
      ("format", `Int 2);
      ("name", `String "tool_gate");
      ("input", `Assoc [ ("amount", `String "int") ]);
      ( "output",
        `List [ `String "allow"; `String "require_approval"; `String "deny" ] );
      ("definitions", `Assoc []);
      ( "root",
        `Assoc
          [
            ("id", `String "r1");
            ("op", `String "if");
            ("test", gt_node "g_high" 1000);
            ("then", lit_node "d_deny" "deny");
            ( "else",
              `Assoc
                [
                  ("id", `String "r2");
                  ("op", `String "if");
                  ("test", gt_node "g_mid" 100);
                  ("then", lit_node "d_rev" "require_approval");
                  ("else", lit_node "d_ok" "allow");
                ] );
          ] );
    ]

let tool_def =
  `Assoc
    [
      ("name", `String "pay");
      ("description", `String "Pay");
      ( "inputSchema",
        `Assoc
          [
            ("type", `String "object");
            ( "properties",
              `Assoc [ ("amount", `Assoc [ ("type", `String "number") ]) ] );
          ] );
    ]

let make_pay_ports db calls amount =
  let backend =
    Chat.Ports.
      {
        list = (fun _ -> Lwt.return [ tool_def ]);
        call =
          (fun _ _ _ ->
            incr calls;
            Lwt.return (`Assoc [ ("paid", `Bool true) ]));
      }
  in
  let model _ctx ~agent:_ ~tools:_ ~input:_ _emit =
    if !calls > 0 then Lwt.return (Chat.Ports.Final "done")
    else
      Lwt.return (Chat.Ports.Call ("pay", `Assoc [ ("amount", `Int amount) ]))
  in
  Chat.Ports.{ db; backend; model; auto = [ "pay" ]; retain = false }

let run_gated_turn amount =
  let db = Journal_store.memory () and calls = ref 0 in
  let t = make_pay_ports db calls amount in
  let evaluator _ _ = Lwt.return (`Assoc []) in
  Otel.trace @@ fun ctx ->
  let* ok =
    Journal_store.append db ctx
      [ Journal_store.row "decision_model" "tool_gate" "" (policy_model ()) ]
  in
  assert ok;
  let* _ =
    Chat.save t ctx None
      (`Assoc
         [
           ("name", `String "payer");
           ("model", `String "test");
           ("instructions", `String "Pay safely.");
           ("tools", `List [ `String "pay" ]);
           ("decision_models", `List [ `String "tool_gate" ]);
         ])
  in
  let* res =
    Chat.run ~evaluator t ctx "payer"
      (`Assoc
         [
           ("idempotency_key", `String ("run_" ^ string_of_int amount));
           ("input", `String "pay now");
         ])
  in
  Lwt.return (string res "status", !calls)

let test_live_decision_models () =
  let* s1, c1 = run_gated_turn 50 in
  if s1 <> "completed" || c1 <> 1 then
    failwith (Printf.sprintf "expected completed/1 got %s/%d" s1 c1);
  let* s2, c2 = run_gated_turn 250 in
  if s2 <> "interrupted" || c2 <> 0 then
    failwith (Printf.sprintf "expected interrupted/0 got %s/%d" s2 c2);
  let* s3, c3 = run_gated_turn 5000 in
  if s3 <> "denied" || c3 <> 0 then
    failwith (Printf.sprintf "expected denied/0 got %s/%d" s3 c3);
  Lwt.return_unit

let () =
  Lwt_main.run
    (let* () = test_indexed_recollect () in
     test_live_decision_models ());
  print_endline
    "Indexed Recollect adapter (zero replay scans, CAS, HTTPS config) and live \
     decision_model chat gating passed"
