open Ufd_core
open Json
open Lwt.Syntax
open Chat.Ports

let config =
  from_string
    {|{"name":"helper","instructions":"split","model":"fixture","tools":["split"],"max_steps":2,"custom_event":"allocation"}|}

let descriptor =
  from_string
    {|{"name":"split","inputSchema":{"properties":{"total":{"type":"integer"},"idempotency_key":{"type":"string"}}}}|}

let args = `Assoc [ ("total", `Int 5) ]

let question key =
  `Assoc [ ("idempotency_key", `String key); ("input", `String "split") ]

let resume run id approved =
  let pending = get run "pending" in
  let reply =
    `Assoc
      [
        ("interruptId", get pending "id");
        ("status", `String "resolved");
        ("payload", `Assoc [ ("approved", `Bool approved) ]);
      ]
  in
  `Assoc
    [
      ("idempotency_key", `String id);
      ("chat_id", get run "chat_id");
      ("resume", `List [ reply ]);
    ]

let expect code f =
  Lwt.catch
    (fun () ->
      let* _ = f () in
      failwith ("expected " ^ code))
    (function
      | Invalid s when s = code -> Lwt.return_unit | exn -> Lwt.fail exn)

let setup ctx ?(auto = []) ?(value = `Int 42) model =
  let available = ref [ descriptor ] and calls = ref [] in
  let list _ = Lwt.return !available in
  let call _ name j =
    assert (name = "split" && get j "total" = `Int 5);
    let key = string j "idempotency_key" in
    assert (not (List.mem key !calls));
    calls := key :: !calls;
    Lwt.return value
  in
  let t =
    {
      db = Journal_store.memory ();
      backend = { list; call };
      model;
      auto;
      retain = false;
    }
  in
  let* agent = Chat.save t ctx None config in
  Lwt.return (t, agent, calls, available)

let choose _ ~agent:_ ~tools ~input _ =
  match Util.member "type" (List.hd (List.rev input)) with
  | `String "function_call_output" -> Lwt.return (Final "done")
  | _ ->
      assert (List.length tools = 1);
      Lwt.return (Call ("split", args))

let approval ctx =
  let* t, _, calls, available = setup ctx choose in
  let run j = Chat.run t ctx "helper" j in
  let* first = run (question "one") in
  assert (!calls = [] && string first "status" = "interrupted");
  let yes = resume first "two" true in
  let* () = expect "forbidden" (fun () -> run yes) in
  let* ok = Chat.run ~authorized:true t ctx "helper" yes in
  assert (string ok "answer" = "done");
  let* replay = run yes in
  assert (ok = replay && List.length !calls = 1);
  let* () = expect "conflict" (fun () -> run (resume first "again" false)) in
  let* () = expect "conflict" (fun () -> run (question "two")) in
  let* second = run (question "deny") in
  let* denied = run (resume second "no" false) in
  assert (string denied "status" = "denied");
  let* third = run (question "change") in
  available := [];
  let* changed =
    Chat.run ~authorized:true t ctx "helper" (resume third "revoked" true)
  in
  assert (string changed "status" = "failed" && List.length !calls = 1);
  Lwt.return_unit

let stale ctx =
  let* t, agent, calls, _ = setup ctx choose in
  let* paused = Chat.run t ctx "helper" (question "first") in
  let* _ = Chat.save t ctx (Some "helper") agent in
  let* () =
    expect "conflict" (fun () -> Chat.save t ctx (Some "helper") agent)
  in
  let* () =
    expect "stale_approval" (fun () ->
        Chat.run ~authorized:true t ctx "helper" (resume paused "old" true))
  in
  assert (!calls = []);
  Lwt.return_unit

let bounded ctx =
  let model _ ~agent:_ ~tools ~input:_ _ =
    if tools = [] then Lwt.return (Final "done")
    else Lwt.return (Call ("split", args))
  in
  let* t, _, calls, _ = setup ctx ~auto:[ "split" ] model in
  let* answer = Chat.run t ctx "helper" (question "loop") in
  assert (string answer "answer" = "done" && List.length !calls = 2);
  let* history = Chat.snapshot t ctx answer in
  let rows = Util.to_list history in
  assert (List.length rows = 6 && string (List.nth rows 2) "content" = "42");
  let* page = Chat.page t ctx "message" (string answer "thread_id") 0 2 in
  assert (get page "next_after" <> `Null);
  let bad _ ~agent:_ ~tools:_ ~input:_ _ =
    Lwt.return (Call ("unlisted", args))
  in
  let* failed = Chat.run { t with model = bad } ctx "helper" (question "bad") in
  assert (string failed "status" = "failed" && List.length !calls = 2);
  Lwt.return_unit

let omitted ctx =
  let raw = String.make 70000 'x' in
  let model ctx ~agent ~tools ~input emit =
    if List.length input > 1 then
      assert (String.length (string (List.hd (List.rev input)) "output") > 70000);
    choose ctx ~agent ~tools ~input emit
  in
  let* t, _, calls, _ =
    setup ctx ~auto:[ "split" ] ~value:(`String raw) model
  in
  let* run = Chat.run t ctx "helper" (question "large") in
  let* result = Chat.fetch t ctx "tool_result" (List.hd !calls) in
  assert (
    get result "body" = `Null && string result "retention" = "omitted_size");
  let* history = Chat.snapshot t ctx run in
  assert (
    string run "status" = "completed"
    && String.length (to_string history) < 2048);
  Lwt.return_unit

let concurrent ctx =
  let* t, _, calls, _ = setup ctx choose in
  let* first = Chat.run t ctx "helper" (question "race") in
  let ready, start = Lwt.wait () in
  let call ctx name args =
    let* () = ready in
    t.backend.call ctx name args
  in
  let delayed = { t with backend = { t.backend with call } } in
  let approve key =
    Chat.run ~authorized:true delayed ctx "helper" (resume first key true)
  in
  let running = approve "left" in
  let* () = expect "conflict" (fun () -> approve "right") in
  Lwt.wakeup start ();
  let* result = running in
  assert (string result "status" = "completed" && List.length !calls = 1);
  let* () = expect "conflict" (fun () -> approve "right") in
  Lwt.return_unit

let routes ctx =
  let* t, _, _, _ = setup ctx choose in
  let handle = Ufd_http.management ~token:"a" ~approval:"b" ~admin:"c" t in
  let check target headers status =
    let* r = handle (Dream.request ~target ~headers "") in
    assert (Dream.status r = status);
    Lwt.return_unit
  in
  let bearer = [ ("authorization", "Bearer a") ] in
  let* () = check "/threads" [] `Unauthorized in
  let* () = check "/tools" bearer `Forbidden in
  let* () = check "/agents" (("x-agent-admin", "c") :: bearer) `OK in
  let* response =
    Mcp.agents t ctx
      (from_string {|{"jsonrpc":"2.0","id":1,"method":"tools/list"}|})
  in
  let items = Util.to_list (get (get (Option.get response) "result") "tools") in
  assert (List.map (fun j -> string j "name") items = [ "helper" ]);
  Lwt.return_unit

let () =
  Lwt_main.run
    (Otel.trace (fun ctx ->
         Lwt_list.iter_s
           (fun check -> check ctx)
           [ approval; stale; bounded; omitted; concurrent; routes ]));
  print_endline
    "UF approvals, bounded calls, replay, retention, auth and MCP passed"
