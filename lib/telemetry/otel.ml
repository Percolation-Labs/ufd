open Ufd_core

type operation =
  | Request
  | Run
  | History
  | Evaluation
  | Node
  | Provider
  | Answer
  | Specialist
  | Database
  | Uf_list
  | Uf_call

let name = function
  | Request -> "http.request"
  | Run -> "agent.run"
  | History -> "tool.history"
  | Evaluation -> "decision.evaluate"
  | Node -> "decision.node"
  | Answer -> "model.answer"
  | Provider -> "model.classify"
  | Specialist -> "agent.specialist"
  | Uf_list -> "uf.tools.list"
  | Uf_call -> "uf.tools.call"
  | Database -> "db.query"

type send = string -> Json.t -> unit Lwt.t

type batch = {
  mutable spans : Json.t list;
  mutable failures : int;
  mutable omitted : int;
  mutable calls : int;
}

type t = { trace : string; id : string; batch : batch }

let omitted t n = t.batch.omitted <- t.batch.omitted + n
let trace_id t = t.trace
let traceparent t = "00-" ^ t.trace ^ "-" ^ t.id ^ "-01"

let valid n s =
  String.length s = n
  && s <> String.make n '0'
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) s

let context parent =
  let trace, id =
    match String.split_on_char '-' (Option.value ~default:"" parent) with
    | [ "00"; tr; id; ("01" | "00") ] when valid 32 tr && valid 16 id -> (tr, id)
    | _ -> (Json.random 16, "")
  in
  { trace; id; batch = { spans = []; failures = 0; omitted = 0; calls = 0 } }

let now () = Unix.gettimeofday ()
let nano x = `String (Printf.sprintf "%.0f" (x *. 1e9))

let span parent op f =
  let t = { parent with id = Json.random 8 } and start = now () in
  if op = Provider || op = Answer then t.batch.calls <- t.batch.calls + 1;
  let finish error =
    if error then t.batch.failures <- t.batch.failures + 1;
    let fields =
      [
        ("traceId", `String t.trace);
        ("spanId", `String t.id);
        ("name", `String (name op));
        ( "kind",
          `Int
            (match op with
            | Request -> 2
            | Provider | Answer | Uf_list | Uf_call | Database -> 3
            | _ -> 1) );
        ("startTimeUnixNano", nano start);
        ("endTimeUnixNano", nano (now ()));
        ("status", `Assoc [ ("code", `Int (if error then 2 else 1)) ]);
      ]
    in
    t.batch.spans <-
      `Assoc
        (if parent.id = "" then fields
         else ("parentSpanId", `String parent.id) :: fields)
      :: t.batch.spans
  in
  Lwt.try_bind
    (fun () -> f t)
    (fun v ->
      finish false;
      Lwt.return v)
    (fun e ->
      finish true;
      Lwt.fail e)

let envelope kind items =
  let resource =
    `Assoc
      [
        ( "attributes",
          `List
            [
              `Assoc
                [
                  ("key", `String "service.name");
                  ("value", `Assoc [ ("stringValue", `String "ufd") ]);
                ];
            ] );
      ]
  in
  let scope =
    `Assoc
      [
        ("scope", `Assoc [ ("name", `String "ufd") ]);
        ((if kind = "Spans" then "spans" else "metrics"), `List items);
      ]
  in
  `Assoc
    [
      ( "resource" ^ kind,
        `List
          [
            `Assoc [ ("resource", resource); ("scope" ^ kind, `List [ scope ]) ];
          ] );
    ]

let metrics b start =
  let stop = now () in
  let gauge key unit_ value =
    `Assoc
      [
        ("name", `String key);
        ("unit", `String unit_);
        ( "gauge",
          `Assoc
            [
              ( "dataPoints",
                `List
                  [
                    `Assoc
                      [
                        ("timeUnixNano", nano stop); ("asDouble", `Float value);
                      ];
                  ] );
            ] );
      ]
  in
  [
    gauge "ufd.request.model_calls" "1" (float b.calls);
    gauge "ufd.request.duration" "s" (stop -. start);
    gauge "ufd.request.omitted" "By" (float b.omitted);
    gauge "ufd.request.failed_spans" "1" (float b.failures);
  ]

let trace ?send ?parent f =
  let t = context parent and start = now () in
  Lwt.finalize
    (fun () -> span t Request f)
    (fun () ->
      match send with
      | None -> Lwt.return_unit
      | Some send ->
          let export path json =
            Lwt.catch
              (fun () -> Lwt_unix.with_timeout 2. (fun () -> send path json))
              (fun _ ->
                prerr_endline "OTLP export failed";
                Lwt.return_unit)
          in
          Lwt.join
            [
              export "/v1/traces" (envelope "Spans" t.batch.spans);
              export "/v1/metrics" (envelope "Metrics" (metrics t.batch start));
            ])
