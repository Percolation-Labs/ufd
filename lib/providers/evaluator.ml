open Ufd_core
open Json
open Lwt.Syntax

let live url ctx (q : Decision.query) =
  let headers =
    Cohttp.Header.of_list
      [
        ("content-type", "application/json");
        ("traceparent", Otel.traceparent ctx);
      ]
  in
  let body =
    Cohttp_lwt.Body.of_string
      (to_string
         (`Assoc
            [
              ("question", `String q.question);
              ("labels", `List (List.map (fun l -> `String l) q.labels));
              ("evidence", `String q.evidence);
            ]))
  in
  Lwt_unix.with_timeout 15. @@ fun () ->
  let* response, data =
    Cohttp_lwt_unix.Client.post ~headers ~body (Uri.of_string url)
  in
  let* raw = Cohttp_lwt.Body.to_string data in
  if Cohttp.Response.status response <> `OK then failwith "provider_failed";
  let j = from_string raw in
  (* Only operator-controlled version tags may enter a durable record. *)
  Lwt.return
    (`Assoc
       [
         ("evaluator_version", `String "http-v1");
         ("selected", get j "selected");
         ("probabilities", get j "probabilities");
       ])

let choice_body model (q : Decision.query) =
  let criteria = List.map (fun label -> (label, `String label)) q.labels in
  let choice =
    `Assoc
      [
        ("type", `String "choice");
        ("criteria", `Assoc criteria);
        ("instructions", `String q.question);
      ]
  in
  `Assoc
    [
      ("model", `String model);
      ("state", `Assoc [ ("evidence", `String q.evidence) ]);
      ("questions", `Assoc [ ("decision", choice) ]);
    ]

let jev ~key ~model =
  require
    (key <> ""
    && String.starts_with ~prefix:"jev-" model
    && String.length model <= 100);
  fun ctx q ->
    Lwt_unix.with_timeout 30. @@ fun () ->
    let headers =
      Cohttp.Header.of_list
        [
          ("authorization", "Bearer " ^ key);
          ("content-type", "application/json");
          ("traceparent", Otel.traceparent ctx);
        ]
    in
    let body = Cohttp_lwt.Body.of_string (to_string (choice_body model q)) in
    let* response, data =
      Cohttp_lwt_unix.Client.post ~headers ~body
        (Uri.of_string "https://api.typesafe.ai/v1/systemone")
    in
    let* raw = Cohttp_lwt.Body.to_string data in
    if Cohttp.Response.status response <> `OK then (
      prerr_endline
        ("Jev HTTP "
        ^ string_of_int
            (Cohttp.Code.code_of_status (Cohttp.Response.status response)));
      failwith "decision_provider_failed");
    let result = from_string raw in
    let answer = get (get result "answers") "decision" in
    Lwt.return
      (`Assoc
         [
           ("selected", get answer "choice");
           ("probabilities", get answer "probabilities");
           ("evaluator_version", `String model);
         ])
