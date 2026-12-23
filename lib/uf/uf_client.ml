open Ufd_core.Json
open Lwt.Syntax

let bounded data =
  let b = Buffer.create 1024 in
  let* () =
    Lwt_stream.iter
      (fun s ->
        if Buffer.length b + String.length s > 3145728 then
          fail "uf_response_limit";
        Buffer.add_string b s)
      (Cohttp_lwt.Body.to_stream data)
  in
  Lwt.return (Buffer.contents b)

let initialize =
  [
    ("protocolVersion", `String "2025-03-26");
    ("capabilities", `Assoc []);
    ("clientInfo", `Assoc [ ("name", `String "ufd"); ("version", `String "1") ]);
  ]

let post uri headers meth params =
  let body =
    Cohttp_lwt.Body.of_string
      (to_string
         (`Assoc
            [
              ("jsonrpc", `String "2.0");
              ("id", `Int 1);
              ("method", `String meth);
              ("params", `Assoc params);
            ]))
  in
  let headers =
    Cohttp.Header.of_list
      ([
         ("content-type", "application/json");
         ("accept", "application/json, text/event-stream");
       ]
      @ headers)
  in
  let* response, data = Cohttp_lwt_unix.Client.post ~headers ~body uri in
  let* raw = bounded data in
  Lwt.return (response, from_string raw)

(* Check how UF challenges unauthenticated MCP requests before attempting
   local credentials. This is discovery on a trusted machine, not identity proof. *)
let challenge uri =
  let* response, j = post uri [] "initialize" initialize in
  require
    (Cohttp.Response.status response = `Unauthorized
    && Util.member "error" j = `String "Unauthorized");
  Lwt.return_unit

let endpoint_file_url () =
  if not (Sys.file_exists ".uf/endpoint.json") then None
  else
    let j = from_file ".uf/endpoint.json" in
    match Util.member "url" j with
    | `String s when String.trim s <> "" ->
        let base = String.trim s in
        Some
          (if String.ends_with ~suffix:"/mcp" base then base else base ^ "/mcp")
    | _ -> None

let local_url () =
  let url =
    Option.value (endpoint_file_url ()) ~default:"http://127.0.0.1:8787/mcp"
  in
  let* () = challenge (Uri.of_string url) in
  Lwt.return url

let request uri credential ctx meth params =
  Lwt_unix.with_timeout 30. @@ fun () ->
  let* token = credential () in
  let headers =
    [
      ("authorization", "Bearer " ^ token); ("traceparent", Otel.traceparent ctx);
    ]
  in
  let* response, j = post uri headers meth params in
  if
    Cohttp.Response.status response <> `OK
    || get j "id" <> `Int 1
    || string j "jsonrpc" <> "2.0"
  then fail "uf_protocol";
  let result = get j "result" in
  if Util.member "isError" result = `Bool true then fail "uf_tool_failed";
  Lwt.return result

let endpoint url =
  let base = Uri.of_string url in
  require
    (Uri.host base <> None
    && Uri.userinfo base = None
    && Uri.query base = []
    && Uri.fragment base = None);
  require
    (Uri.scheme base = Some "https"
    || Uri.scheme base = Some "http"
       && List.mem (Uri.host base)
            [ Some "localhost"; Some "127.0.0.1"; Some "::1" ]);
  let path = Uri.path base in
  let path =
    if String.ends_with ~suffix:"/" path then
      String.sub path 0 (String.length path - 1)
    else path
  in
  Uri.with_path base
    (if String.ends_with ~suffix:"/mcp" path then path else path ^ "/mcp")

let backend uri token =
  let list ctx =
    Otel.span ctx Uf_list @@ fun span ->
    let* j = request uri token span "tools/list" [] in
    require (Util.member "nextCursor" j = `Null);
    let tools = Util.to_list (get j "tools") in
    unique (List.map (fun t -> string t "name") tools);
    Lwt.return tools
  in
  let call ctx name args =
    Otel.span ctx Uf_call @@ fun span ->
    let* j =
      request uri token span "tools/call"
        [ ("name", `String name); ("arguments", args) ]
    in
    Lwt.return (get j "structuredContent")
  in
  Chat.Ports.{ list; call }

let fixed token =
  require
    (String.trim token <> ""
    && not (String.exists (function '\r' | '\n' -> true | _ -> false) token));
  fun () -> Lwt.return token

let create ~url ~token = backend (endpoint url) (fixed token)

let issue () =
  let bin = Option.value (Sys.getenv_opt "UF_BIN") ~default:"uf" in
  let env =
    List.filter_map
      (fun k -> Option.map (fun v -> k ^ "=" ^ v) (Sys.getenv_opt k))
      [ "PATH"; "HOME"; "OPAMROOT"; "OPAMSWITCH"; "TMPDIR" ]
    |> Array.of_list
  in
  Lwt_process.with_process_in ~timeout:5. ~env ~stderr:`Dev_null
    (bin, [| bin; "token" |])
  @@ fun process ->
  let* output = Lwt_io.read ~count:16385 process#stdout in
  require (String.length output <= 16384);
  let* status = process#status in
  require (status = Unix.WEXITED 0);
  let token = String.trim output in
  require (List.length (String.split_on_char '.' token) = 3);
  fixed token ()

let project_token uri =
  require
    (List.mem (Uri.host uri) [ Some "127.0.0.1"; Some "::1"; Some "localhost" ]);
  require
    (Sys.file_exists ".uf/functions.json"
    && Sys.file_exists ".env"
    && Sys.file_exists ".uf/auth.json"
    && from_file ".uf/auth.json" = `Null);
  let cached = ref None and lock = Lwt_mutex.create () in
  fun () ->
    Lwt_mutex.with_lock lock @@ fun () ->
    match !cached with
    | Some (token, until) when Otel.now () < until -> Lwt.return token
    | _ ->
        let* token = issue () in
        cached := Some (token, Otel.now () +. 3300.);
        Lwt.return token

let connect ctx ~url ~token =
  let uri = endpoint url in
  let* credential =
    match token with
    | Some value -> Lwt.return (fixed value)
    | None ->
        let credential = project_token uri in
        let* () = challenge uri in
        Lwt.return credential
  in
  let* info = request uri credential ctx "initialize" initialize in
  require (string (get info "serverInfo") "name" = "uf");
  Lwt.return (backend uri credential)
