open Ufd_core
open Json
module Journal = Journal_store

let doc = from_file "../examples/finance.json"
let tree = Decision.compile doc
let run f = Lwt_main.run (Otel.trace f)

let rejects f =
  match f () with
  | _ -> failwith "expected rejection"
  | exception Invalid _ -> ()

let contains s part =
  let n = String.length part in
  let rec loop i =
    i + n <= String.length s && (String.sub s i n = part || loop (i + 1))
  in
  loop 0

let retention () =
  List.iter
    (fun n ->
      List.iter
        (fun save ->
          let raw, receipt =
            Journal.Retention.receive ~store_large_tool_results:save "c"
              [ "split-"; "marker"; String.make (n - 12) 'x' ]
          in
          let s = Option.get raw in
          assert (String.length s = n && string receipt "digest" = sha s);
          assert (
            get receipt "body" = if save || n <= 65536 then `String s else `Null);
          if n > 65536 && not save then
            assert (not (contains (to_string receipt) "marker")))
        [ true; false ])
    [ 65535; 65536; 65537 ];
  let raw, j =
    Journal.Retention.receive ~store_large_tool_results:true "c"
      [ String.make 1048577 'x' ]
  in
  assert (raw = None && string j "status" = "size_limit")

let decisions () =
  let input = from_string {|{"has_history":true,"evidence":"details"}|} in
  let eval p i = run (fun ctx -> Decision.evaluate ctx p tree i) in
  let guard =
    eval
      (fun _ _ -> failwith "guard failed")
      (`Assoc [ ("has_history", `Bool false) ])
  in
  assert (string guard "outcome" = "human_review");
  let chosen = eval (Finance.fake 0.85) input in
  assert (string chosen "outcome" = "unrecognized");
  assert (string (eval (Finance.fake 0.84) input) "outcome" = "human_review");
  assert (
    string (eval (Decision.replay chosen) input) "outcome" = "unrecognized");
  rejects (fun () ->
      eval (Finance.fake 0.85) (`Assoc [ ("has_history", `Bool true) ]));
  rejects (fun () -> eval (Finance.fake 2.) input);
  let malformed selected ps =
    let judgment =
      `Assoc
        [
          ("selected", `String selected);
          ("probabilities", from_string ps);
          ("evaluator_version", `String "fake");
        ]
    in
    rejects (fun () -> eval (fun _ _ -> Lwt.return judgment) input)
  in
  let valid = {|{"duplicate":0.8,"unrecognized":0.1,"other":0.1}|} in
  malformed "unknown" valid;
  malformed "duplicate" {|{"duplicate":1}|};
  malformed "duplicate" {|{"duplicate":0.8,"unrecognized":0.2,"other":0.2}|};
  let bad =
    `Assoc
      (("root", get (get doc "root") "test")
      :: List.remove_assoc "root" (fields doc))
  in
  rejects (fun () -> Decision.compile bad)

let app provider =
  let t = Finance.create (Journal.memory ()) provider doc in
  Dream.test (Ufd_http.handler ~token:"local" t)

let call ?(token = "local") ?(code = 200) app path payload =
  let method_ = if payload = `Null then `GET else `POST in
  let response =
    app
      (Dream.request ~target:path ~method_
         ~headers:[ ("Authorization", "Bearer " ^ token) ]
         (to_string payload))
  in
  assert (Dream.status_to_int (Dream.status response) = code);
  Lwt_main.run (Dream.body response)

let ag role id =
  `Assoc
    [
      ("threadId", `String "demo");
      ("runId", `String id);
      ( "messages",
        `List
          [
            `Assoc
              [
                ("id", `String "msg");
                ("role", `String role);
                ("content", `String "hello");
              ];
          ] );
    ]

let check_events stream =
  let events =
    String.split_on_char '\n' stream
    |> List.filter_map (fun s ->
        if s = "" then None
        else
          Some
            (string (from_string (String.sub s 6 (String.length s - 6))) "type"))
  in
  assert (
    events
    = [
        "RUN_STARTED";
        "TOOL_CALL_START";
        "TOOL_CALL_ARGS";
        "TOOL_CALL_END";
        "TOOL_CALL_RESULT";
        "STEP_STARTED";
        "STEP_FINISHED";
        "STEP_STARTED";
        "STEP_FINISHED";
        "TEXT_MESSAGE_START";
        "TEXT_MESSAGE_CONTENT";
        "TEXT_MESSAGE_END";
        "RUN_FINISHED";
      ])

let clients () =
  let count = ref 0 in
  let app =
    app (fun ctx q ->
        incr count;
        Finance.fake 0.85 ctx q)
  in
  let post = call app "/ag-ui/finance" in
  let stream = post (ag "user" "r") in
  assert (post (ag "user" "r") = stream && !count = 1);
  assert (not (contains stream "fixture-private"));
  check_events stream;
  ignore (call ~code:400 app "/ag-ui/finance" (ag "tool" "r"));
  ignore (call ~code:409 app "/ag-ui/finance" (ag "user" "other"));
  ignore (call ~token:"wrong" ~code:401 app "/runs/r" `Null);
  let history =
    call app "/threads/demo/messages" `Null |> from_string |> Util.to_list
  in
  assert (List.length history = 4);
  let args =
    `Assoc [ ("has_history", `Bool false); ("evidence", `String "") ]
  in
  let rpc =
    `Assoc
      [
        ("id", `Int 1);
        ("jsonrpc", `String "2.0");
        ("method", `String "tools/call");
        ( "params",
          `Assoc [ ("name", `String "route_review"); ("arguments", args) ] );
      ]
  in
  assert (contains (call app "/mcp" rpc) "human_review");
  assert (
    contains (call app "/decisions/route_review/evaluate" args) "human_review")

let telemetry () =
  let payloads = ref [] in
  let send path payload =
    payloads := (path, payload) :: !payloads;
    Lwt.return_unit
  in
  let db = Journal.memory () in
  let t = Finance.create ~retain:true db (Finance.fake 0.85) doc in
  let result =
    Lwt_main.run
      (Otel.trace ~send (fun ctx ->
           Agent.run t ctx ~id:"id1" ~thread:"thread" ~input:"user-secret"))
  in
  assert (not (contains (to_string result) "fixture-private"));
  let stored =
    run (fun ctx -> Journal.read db ctx "tool_result" "history.id1")
  in
  assert (String.length (string stored "body") = 184320);
  let body = List.assoc "/v1/traces" !payloads in
  let first j k = List.hd (Util.to_list (get j k)) in
  let spans =
    Util.to_list (get (first (first body "resourceSpans") "scopeSpans") "spans")
  in
  let one name = List.find (fun s -> string s "name" = name) spans in
  assert (
    string (one "agent.specialist") "parentSpanId"
    = string (one "agent.run") "spanId");
  assert (
    List.exists
      (fun s ->
        string s "name" = "decision.node"
        && string s "spanId" = string (one "model.classify") "parentSpanId")
      spans);
  assert (List.mem_assoc "/v1/metrics" !payloads);
  List.iter
    (fun (_, p) ->
      List.iter
        (fun s -> assert (not (contains (to_string p) s)))
        [ "user-secret"; "fixture-private" ])
    !payloads

let gated_writer gate =
  let open Lwt.Syntax in
  let writer _ ~history:_ ~input:_ ~finding:_ emit =
    let chunks =
      Lwt_stream.of_list
        [
          "data: {\"type\":\"response.output_text.de";
          "lta\",\"delta\":\"first\"}\r\n\r\n";
          "data: \
           {\"type\":\"response.output_text.delta\",\"delta\":\"second\"}\n\n";
          "data: \
           {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"model\":\"fixture\"}}\n\n";
        ]
    in
    Providers.Openai.consume chunks (fun delta ->
        let* () = emit delta in
        if delta = "first" then gate else Lwt.return_unit)
  in
  writer

let gated_stream () =
  let open Lwt.Syntax in
  let gate, release = Lwt.wait () in
  let writer = gated_writer gate in
  let t = Finance.create ~writer (Journal.memory ()) (Finance.fake 0.85) doc in
  let handler = Dream.test (Ufd_http.handler ~token:"local" t) in
  let response =
    handler
      (Dream.request ~method_:`POST ~target:"/ag-ui/finance"
         ~headers:[ ("Authorization", "Bearer local") ]
         (to_string (ag "user" "r")))
  in
  let stream = Dream.client_stream response in
  let rec read saw_first =
    let* data = Dream.read stream in
    match data with
    | None ->
        assert saw_first;
        Lwt.return_unit
    | Some s when contains s "first" ->
        assert (not (contains s "second"));
        Lwt.wakeup_later release ();
        read true
    | Some s ->
        if contains s "second" then assert saw_first;
        read saw_first
  in
  Lwt_main.run (Lwt_unix.with_timeout 2. (fun () -> read false));
  assert (
    string (run (fun ctx -> Agent.status t ctx "r")) "answer" = "firstsecond")

let truncated () =
  let writer _ ~history:_ ~input:_ ~finding:_ emit =
    Providers.Openai.consume
      (Lwt_stream.of_list
         [
           "data: \
            {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\n";
         ])
      emit
  in
  let t = Finance.create ~writer (Journal.memory ()) (Finance.fake 0.85) doc in
  let result =
    run (fun ctx -> Agent.run t ctx ~id:"r" ~thread:"th" ~input:"test")
  in
  assert (string result "status" = "failed");
  let history = run (fun ctx -> Agent.history t ctx "th") in
  assert (not (contains (to_string history) "partial"))

let () =
  gated_stream ();
  truncated ();
  retention ();
  decisions ();
  clients ();
  telemetry ();
  let failed =
    call (app (fun _ _ -> Lwt.fail Exit)) "/ag-ui/finance" (ag "user" "r")
  in
  assert (contains failed "RUN_ERROR" && not (contains failed "RUN_FINISHED"));
  print_endline "Retention, decisions, replay, HTTP, AG-UI, MCP and OTLP passed"
