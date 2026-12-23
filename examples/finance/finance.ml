open Ufd_core
open Json

let instructions =
  "You are a finance support agent in a simulation. Answer in 2-3 short \
   sentences using the conversation and this verified finding. Do not invent \
   transaction details or ask for secrets."

let name = "finance"
let decision_name = "route_review"
let question = "Why was my transfer held?"
let definition () = from_string Finance_seed.json

let lookup ~input:_ =
  let prefix = "fixture-private-history: recipient unknown\n" in
  Lwt.return [ prefix; String.make (184320 - String.length prefix) 'x' ]

let evidence text =
  `Assoc [ ("has_history", `Bool true); ("evidence", `String text) ]

let specialist : Agent.assignment =
  {
    task =
      "Check the recipient verification requirement for an unrecognized \
       transfer.";
    execute =
      (fun () ->
        Lwt.return
          (`Assoc
             [
               ("category", `String "unrecognized");
               ("action", `String "verify_recipient");
             ]));
  }

let route label : Agent.plan =
  let answer =
    match label with
    | "unrecognized" ->
        "The transfer was held because the recipient was unrecognized. Verify \
         the recipient before proceeding."
    | "duplicate" -> "The transfer was held as a possible duplicate."
    | _ -> "A human reviewer needs to check why the transfer was held."
  in
  {
    answer;
    delegate = (if label = "unrecognized" then Some specialist else None);
  }

let workflow : Agent.workflow =
  { name; version = "finance-v1"; tool = "history"; lookup; evidence; route }

let create ?writer ?retain db provider doc =
  let decision = Decision.compile doc in
  require (Decision.name decision = decision_name);
  require
    (List.for_all
       (fun l ->
         List.mem l [ "duplicate"; "unrecognized"; "other"; "human_review" ])
       (Decision.outputs decision));
  Agent.create ?writer ?retain db provider workflow doc

let fake confidence _ (q : Decision.query) =
  let selected =
    if List.mem "unrecognized" q.labels then "unrecognized"
    else List.hd q.labels
  in
  let n = List.length q.labels in
  let p k =
    if n = 1 then 1.
    else if k = selected then confidence
    else (1. -. confidence) /. float (n - 1)
  in
  Lwt.return
    (`Assoc
       [
         ("selected", `String selected);
         ("evaluator_version", `String "fake-1");
         ( "probabilities",
           `Assoc (List.map (fun k -> (k, `Float (p k))) q.labels) );
       ])
