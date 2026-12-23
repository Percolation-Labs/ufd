open Ufd_core.Json
open Chat.Ports
open Lwt.Syntax

let definition j =
  `Assoc
    [
      ("type", `String "function");
      ("name", get j "name");
      ("description", Util.member "description" j);
      ("parameters", get j "inputSchema");
      ("strict", `Bool true);
    ]

let completed response text =
  require (string response "status" = "completed");
  let calls =
    Util.to_list (get response "output")
    |> List.filter (fun item -> string item "type" = "function_call")
  in
  match calls with
  | [] when Buffer.length text > 0 -> Final (Buffer.contents text)
  | [ j ] -> Call (string j "name", from_string (string j "arguments"))
  | _ -> fail "invalid_model_turn"

let consume chunks emit =
  let text = Buffer.create 512 and result = ref None in
  let event j =
    require (!result = None);
    match string j "type" with
    | "response.output_text.delta" ->
        let s = string j "delta" in
        require (Buffer.length text + String.length s <= 16384);
        Buffer.add_string text s;
        emit s
    | "response.completed" ->
        result := Some (completed (get j "response") text);
        Lwt.return_unit
    | "response.failed" | "response.incomplete" | "error" -> fail "model_failed"
    | _ -> Lwt.return_unit
  in
  let* () = Openai.events chunks event in
  match !result with Some r -> Lwt.return r | None -> fail "truncated_stream"

let responses ~key ctx ~agent ~tools ~input emit =
  Otel.span ctx Answer @@ fun span ->
  Lwt_unix.with_timeout 60. @@ fun () ->
  let headers =
    Cohttp.Header.of_list
      [
        ("authorization", "Bearer " ^ key);
        ("traceparent", Otel.traceparent span);
        ("content-type", "application/json");
        ("accept", "text/event-stream");
      ]
  in
  let body =
    Cohttp_lwt.Body.of_string
      (to_string
         (`Assoc
            [
              ("model", get agent "model");
              ("instructions", get agent "instructions");
              ("input", `List input);
              ("tools", `List (List.map definition tools));
              ("store", `Bool false);
              ("stream", `Bool true);
              ("parallel_tool_calls", `Bool false);
              ("max_output_tokens", `Int 1024);
            ]))
  in
  let* r, data =
    Cohttp_lwt_unix.Client.post ~headers ~body
      (Uri.of_string "https://api.openai.com/v1/responses")
  in
  if Cohttp.Response.status r <> `OK then
    let* () = Cohttp_lwt.Body.drain_body data in
    fail "model_failed"
  else consume (Cohttp_lwt.Body.to_stream data) emit
