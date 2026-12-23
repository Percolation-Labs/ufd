open Ufd_core
open Json
open Lwt.Syntax

let () =
  Ssl_threads.init ();
  Ssl.init ()

type config = {
  tls : bool;
  host : string;
  port : int;
  base_path : string;
  token : string option;
  namespace : string;
}

let env name =
  match Sys.getenv_opt name with
  | Some v when String.trim v <> "" -> Some (String.trim v)
  | _ -> None

let endpoint_file () =
  if not (Sys.file_exists ".ufs/endpoint.json") then (None, None)
  else
    let j = from_file ".ufs/endpoint.json" in
    let pick k =
      match Util.member k j with
      | `String s when String.trim s <> "" -> Some (String.trim s)
      | _ -> None
    in
    (pick "url", pick "token")

let configured () =
  env "UF_RECOLLECT_URL" <> None || fst (endpoint_file ()) <> None

let trim_slash s =
  let rec loop n =
    if n > 0 && s.[n - 1] = '/' then loop (n - 1) else String.sub s 0 n
  in
  loop (String.length s)

let pick_opt opt env_name fallback =
  match opt with
  | Some v -> Some v
  | None -> ( match env env_name with Some v -> Some v | None -> fallback)

let resolve ?url ?token ?namespace () =
  let f_url, f_token = endpoint_file () in
  let raw_url =
    match pick_opt url "UF_RECOLLECT_URL" f_url with
    | Some u -> u
    | None -> fail "recollect_url"
  in
  let uri = Uri.of_string raw_url in
  let scheme = Uri.scheme uri in
  require
    ((scheme = Some "http" || scheme = Some "https") && Uri.host uri <> None);
  let tls = scheme = Some "https" in
  let ns =
    Option.value
      (pick_opt namespace "UF_RECOLLECT_NAMESPACE" None)
      ~default:"ufd"
  in
  {
    tls;
    host = Option.get (Uri.host uri);
    port = Option.value (Uri.port uri) ~default:(if tls then 443 else 80);
    base_path = trim_slash (Uri.path uri);
    token = pick_opt token "UF_RECOLLECT_TOKEN" f_token;
    namespace = ns;
  }

let write_all write_fn s =
  let len = String.length s in
  let rec loop off =
    if off >= len then Lwt.return_unit
    else
      let* n = write_fn s off (len - off) in
      if n = 0 then fail "recollect_eof" else loop (off + n)
  in
  loop 0

let read_all read_fn =
  let buf = Buffer.create 4096 and tmp = Bytes.create 8192 in
  let rec loop () =
    let* n = read_fn tmp 0 (Bytes.length tmp) in
    if n = 0 then Lwt.return (Buffer.contents buf)
    else (
      Buffer.add_subbytes buf tmp 0 n;
      loop ())
  in
  loop ()

let find_sub s pat start =
  let slen = String.length s and plen = String.length pat in
  let rec loop i =
    if i + plen > slen then None
    else if String.sub s i plen = pat then Some i
    else loop (i + 1)
  in
  loop start

let decode_chunked body =
  let buf = Buffer.create (String.length body) in
  let rec loop pos =
    match find_sub body "\r\n" pos with
    | None -> Buffer.contents buf
    | Some cr ->
        let raw = String.trim (String.sub body pos (cr - pos)) in
        let hex =
          match String.index_opt raw ';' with
          | Some i -> String.sub raw 0 i
          | None -> raw
        in
        let n = int_of_string ("0x" ^ hex) in
        if n = 0 then Buffer.contents buf
        else (
          Buffer.add_substring buf body (cr + 2) n;
          loop (cr + 2 + n + 2))
  in
  loop 0

let parse_response raw =
  match find_sub raw "\r\n\r\n" 0 with
  | None -> fail "recollect_protocol"
  | Some sep ->
      let head = String.sub raw 0 sep in
      let body = String.sub raw (sep + 4) (String.length raw - sep - 4) in
      let lines = String.split_on_char '\n' head in
      let code =
        match String.split_on_char ' ' (String.trim (List.hd lines)) with
        | _ :: c :: _ -> int_of_string c
        | _ -> fail "recollect_protocol"
      in
      let is_chunked l =
        let low = String.lowercase_ascii (String.trim l) in
        String.starts_with ~prefix:"transfer-encoding:" low
        && find_sub low "chunked" 0 <> None
      in
      let body =
        if List.exists is_chunked (List.tl lines) then decode_chunked body
        else body
      in
      (code, body)

let format_request cfg meth path_query body_opt =
  let auth =
    match cfg.token with
    | Some t -> "Authorization: Bearer " ^ t ^ "\r\n"
    | None -> ""
  in
  let hdr, body =
    match body_opt with
    | None -> ("", "")
    | Some b ->
        ( Printf.sprintf
            "Content-Type: application/json\r\nContent-Length: %d\r\n"
            (String.length b),
          b )
  in
  Printf.sprintf
    "%s %s%s HTTP/1.1\r\nHost: %s:%d\r\nConnection: close\r\n%s%s\r\n%s" meth
    cfg.base_path path_query cfg.host cfg.port auth hdr body

let send_plain fd req =
  let* () = write_all (Lwt_unix.write_string fd) req in
  read_all (Lwt_unix.read fd)

let send_tls fd host req =
  let ctx = Ssl.create_context Ssl.TLSv1_2 Ssl.Client_context in
  require (Ssl.set_default_verify_paths ctx);
  Ssl.set_verify ctx [ Ssl.Verify_peer ] None;
  let sock = Lwt_ssl.embed_uninitialized_socket fd ctx in
  Ssl.set_client_SNI_hostname
    (Lwt_ssl.ssl_socket_of_uninitialized_socket sock)
    host;
  let* ssl = Lwt_ssl.ssl_perform_handshake sock in
  Lwt.finalize
    (fun () ->
      let* () =
        write_all
          (fun s off len ->
            Lwt_ssl.write ssl (Bytes.unsafe_of_string s) off len)
          req
      in
      read_all (Lwt_ssl.read ssl))
    (fun () ->
      Lwt.catch (fun () -> Lwt_ssl.ssl_shutdown ssl) (fun _ -> Lwt.return_unit))

let request cfg meth path_query body_opt =
  Lwt_unix.with_timeout 15. @@ fun () ->
  let* addrs =
    Lwt_unix.getaddrinfo cfg.host (string_of_int cfg.port)
      [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ]
  in
  let ai =
    match addrs with a :: _ -> a | [] -> fail "recollect_unreachable"
  in
  let fd = Lwt_unix.socket ai.ai_family ai.ai_socktype ai.ai_protocol in
  Lwt.finalize
    (fun () ->
      let* () = Lwt_unix.connect fd ai.ai_addr in
      let req = format_request cfg meth path_query body_opt in
      let* raw =
        if cfg.tls then send_tls fd cfg.host req else send_plain fd req
      in
      Lwt.return (parse_response raw))
    (fun () -> Lwt_unix.close fd)
