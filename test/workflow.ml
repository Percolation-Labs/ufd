(* Exercise only the public runtime, without a model, example or HTTP library. *)
open Ufd
open Lwt.Syntax

let definition =
  Json.from_string
    {|{
 "format":1,"name":"availability","input":{"stocked":"bool"},"output":["ship","wait"],
 "root":{"id":"a","op":"if","test":{"id":"b","op":"field","name":"stocked"},
 "then":{"id":"c","op":"literal","value":"ship"},
 "else":{"id":"d","op":"literal","value":"wait"}}}|}

let inventory calls : Agent.workflow =
  let lookup ~input =
    incr calls;
    Lwt.return [ (if input = "book" then "yes" else "no") ]
  in
  let evidence text = `Assoc [ ("stocked", `Bool (text = "yes")) ] in
  let route answer : Agent.plan = { answer; delegate = None } in
  {
    name = "inventory";
    version = "inventory-v1";
    tool = "stock";
    lookup;
    evidence;
    route;
  }

let exercise ctx =
  let calls = ref 0 and turns = ref [] in
  let writer _ ~history ~input:_ ~finding _ =
    turns := history :: !turns;
    Lwt.return Agent.{ text = finding; model = "local" }
  in
  let no_model _ _ = failwith "unexpected classification" in
  let agent =
    Agent.create ~writer (Journal.memory ()) no_model (inventory calls)
      definition
  in
  let run thread id input = Agent.run agent ctx ~thread ~id ~input in
  let* first = run "a" "one" "book" in
  let* retry = run "a" "one" "book" in
  assert (first = retry && !calls = 1);
  assert (Json.string first "answer" = "ship");
  let* second = run "a" "two" "pen" in
  assert (Json.string second "answer" = "wait");
  let* _ = run "b" "three" "book" in
  assert (!turns = [ []; [ ("book", "ship") ]; [] ]);
  Lwt.return_unit

let failures ctx =
  let check workflow expected =
    let db = Journal.memory () in
    let agent =
      Agent.create db
        (fun _ _ -> failwith "unexpected classification")
        workflow definition
    in
    let run () = Agent.run agent ctx ~thread:"a" ~id:"fail" ~input:"book" in
    let* result = run () in
    let* retry = run () in
    assert (retry = result && Json.string result "error" = expected);
    let* messages = Agent.history agent ctx "a" in
    assert (List.length (Json.Util.to_list messages) = 3);
    Lwt.return_unit
  in
  let base = inventory (ref 0) in
  let* () =
    check { base with lookup = (fun ~input:_ -> Lwt.fail Exit) } "lookup_failed"
  in
  let* () =
    check
      {
        base with
        lookup = (fun ~input:_ -> Lwt.return [ String.make 1048577 'x' ]);
      }
      "size_limit"
  in
  let route answer : Agent.plan =
    {
      answer;
      delegate = Some { task = "verify"; execute = (fun () -> Lwt.fail Exit) };
    }
  in
  check { base with route } "delegation_failed"

let () =
  Lwt_main.run (Otel.trace failures);
  Lwt_main.run (Otel.trace exercise);
  print_endline "Standalone inventory workflow and session isolation passed"
