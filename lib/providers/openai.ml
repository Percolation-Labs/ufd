open Ufd_core
open Json
open Lwt.Syntax

let chunk pending line s =
  let rec loop i =
    match String.index_from_opt s i '\n' with
    | None ->
        Buffer.add_substring pending s i (String.length s - i);
        require (Buffer.length pending <= 1048576);
        Lwt.return_unit
    | Some j ->
        Buffer.add_substring pending s i (j - i);
        let data = Buffer.contents pending in
        Buffer.clear pending;
        let* () = line data in
        loop (j + 1)
  in
  loop 0

let events chunks consume =
  let pending = Buffer.create 256 in
  let line s =
    if String.starts_with ~prefix:"data:" s then
      consume (from_string (String.trim (String.sub s 5 (String.length s - 5))))
    else Lwt.return_unit
  in
  Lwt_stream.iter_s (chunk pending line) chunks

let consume chunks emit =
  let text = Buffer.create 512 and model = ref None in
  let event j =
    require (!model = None);
    match string j "type" with
    | "response.output_text.delta" ->
        let delta = string j "delta" in
        require (Buffer.length text + String.length delta <= 16384);
        Buffer.add_string text delta;
        if delta = "" then Lwt.return_unit else emit delta
    | "response.completed" ->
        let response = get j "response" in
        require (string response "status" = "completed");
        model := Some (string response "model");
        Lwt.return_unit
    | "response.failed" | "response.incomplete" | "error" ->
        fail "stream_failed"
    | _ -> Lwt.return_unit
  in
  let* () = events chunks event in
  match !model with
  | Some model when Buffer.length text > 0 ->
      Lwt.return Agent.{ text = Buffer.contents text; model }
  | _ -> fail "truncated_stream"

let messages history input =
  let message role text =
    `Assoc [ ("role", `String role); ("content", `String text) ]
  in
  `List
    (List.concat_map
       (fun (q, a) -> [ message "user" q; message "assistant" a ])
       history
    @ [ message "user" input ])

let payload instructions model history input finding =
  Cohttp_lwt.Body.of_string
    (to_string
       (`Assoc
          [
            ("model", `String model);
            ("stream", `Bool true);
            ("store", `Bool false);
            ("max_output_tokens", `Int 256);
            ("instructions", `String (instructions ^ " " ^ finding));
            ("input", messages history input);
          ]))

let responses ~instructions ~key ~model ctx ~history ~input ~finding emit =
  Otel.span ctx Answer @@ fun span ->
  Lwt_unix.with_timeout 45. @@ fun () ->
  let headers =
    Cohttp.Header.of_list
      [
        ("Authorization", "Bearer " ^ key);
        ("Content-Type", "application/json");
        ("Accept", "text/event-stream");
        ("traceparent", Otel.traceparent span);
      ]
  in
  let body = payload instructions model history input finding in
  let* response, data =
    Cohttp_lwt_unix.Client.post ~headers ~body
      (Uri.of_string "https://api.openai.com/v1/responses")
  in
  let code = Cohttp.Response.status response in
  if code <> `OK then (
    let* () = Cohttp_lwt.Body.drain_body data in
    prerr_endline
      ("OpenAI HTTP " ^ string_of_int (Cohttp.Code.code_of_status code));
    fail "upstream_error")
  else consume (Cohttp_lwt.Body.to_stream data) emit
