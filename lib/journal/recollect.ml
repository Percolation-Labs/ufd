open Ufd_core
open Json
open Lwt.Syntax

let configured = Recollect_http.configured

let canonical_type = function
  | "chat" -> "conversation"
  | "chat_run" -> "run"
  | "decision" -> "decision_model"
  | other -> other

let ufs_key kind thread id =
  if
    kind = "message" && thread <> ""
    && not (String.starts_with ~prefix:(thread ^ "/") id)
  then thread ^ "/" ^ id
  else id

let int_field j k =
  match Util.member k j with `Int n -> n | _ -> fail "recollect_protocol"

let normalize_value kind rev value =
  match value with
  | `Assoc fs ->
      let has k = List.mem_assoc k fs in
      let fs = if has "version" then fs else ("version", `Int rev) :: fs in
      let fs =
        if kind = "chat" && (not (has "active")) && has "active_run_id" then
          ("active", List.assoc "active_run_id" fs) :: fs
        else fs
      in
      let fs =
        if kind = "agent" && not (has "approval_tools") then
          ("approval_tools", `List []) :: fs
        else fs
      in
      `Assoc fs
  | other -> other

let fetch_entity cfg kind id =
  let et = canonical_type kind in
  let uri =
    Uri.add_query_params'
      (Uri.of_string "/v1/entity")
      [ ("type", et); ("key", id) ]
  in
  let* code, body = Recollect_http.request cfg "GET" (Uri.to_string uri) None in
  if code = 404 then Lwt.return `Null
  else if code = 200 then
    let node = from_string body in
    let rev = int_field node "rev" in
    let payload = from_string (string node "payload") in
    Lwt.return (normalize_value kind rev payload)
  else fail "recollect_error"

let opt_field row name =
  match Util.member name row with `Null -> [] | v -> [ (name, v) ]

let enrich_payload kind thread value =
  match (kind, value) with
  | "message", `Assoc fs when not (List.mem_assoc "thread_id" fs) ->
      `Assoc (("thread_id", `String thread) :: fs)
  | _ -> value

let event_of_row namespace row =
  let kind = string row "kind"
  and raw_id = string row "id"
  and thread = string row "thread"
  and rev = int_field row "revision" in
  let et = canonical_type kind and key = ufs_key kind thread raw_id in
  let payload = enrich_payload kind thread (get row "value") in
  let req_id = Printf.sprintf "ufd:%s:%s:%s:%d" namespace et key rev in
  `Assoc
    ([
       ("request_id", `String req_id);
       ("schema", `String ("uf.ontology:" ^ et ^ "@1"));
       ("author", `String namespace);
       ("entity_type", `String et);
       ("key", `String key);
       ("expected_rev", `Int (rev - 1));
       ("payload", `String (to_string payload));
     ]
    @ opt_field row "valid_from_ms"
    @ opt_field row "valid_to_ms"
    @ opt_field row "refs")

let append cfg rows =
  let events = List.map (event_of_row cfg.Recollect_http.namespace) rows in
  let body =
    to_string (`Assoc [ ("atomic", `Bool true); ("events", `List events) ])
  in
  let* code, resp =
    Recollect_http.request cfg "POST" "/v1/append-batch" (Some body)
  in
  if code = 409 then Lwt.return (`Bool false)
  else if code = 200 then
    let j = from_string resp in
    let rejected = match Util.member "rejected" j with `Int n -> n | _ -> 0 in
    let unresolved =
      match Util.member "unresolved" j with `Int n -> n | _ -> 0
    in
    if rejected > 0 then Lwt.return (`Bool false)
    else if unresolved > 0 then fail "recollect_error"
    else Lwt.return (`Bool true)
  else fail "recollect_error"

let list_keys cfg ~entity_type ?prefix () =
  let q =
    [ ("type", entity_type); ("limit", "10000") ]
    @ match prefix with Some p -> [ ("prefix", p) ] | None -> []
  in
  let uri = Uri.add_query_params' (Uri.of_string "/v1/keys") q in
  let* code, body = Recollect_http.request cfg "GET" (Uri.to_string uri) None in
  if code <> 200 then fail "recollect_error";
  let items = Util.to_list (get (from_string body) "keys") in
  items
  |> List.map (fun k -> (string k "key", int_field k "latest_lsn"))
  |> List.sort (fun (_, a) (_, b) -> Int.compare a b)
  |> Lwt.return

let fetch_rows cfg kind entries =
  Lwt_list.filter_map_s
    (fun (key, lsn) ->
      let* doc = fetch_entity cfg kind key in
      match doc with
      | `Null -> Lwt.return_none
      | v -> Lwt.return_some (`Assoc (("seq", `Int lsn) :: fields v)))
    entries

let history cfg thread =
  let* keys = list_keys cfg ~entity_type:"message" ~prefix:(thread ^ "/") () in
  let* items = fetch_rows cfg "message" keys in
  Lwt.return (`List items)

let page cfg kind thread after limit =
  let prefix = if kind = "message" then Some (thread ^ "/") else None in
  let* keys = list_keys cfg ~entity_type:(canonical_type kind) ?prefix () in
  let chosen =
    keys
    |> List.filter (fun (_, lsn) -> lsn > after)
    |> List.filteri (fun i _ -> i < limit)
  in
  let* items = fetch_rows cfg kind chosen in
  Lwt.return (`List items)

let graph cfg req =
  let et = canonical_type (string req "entity_type")
  and key = string req "key"
  and dir =
    match Util.member "direction" req with `String d -> d | _ -> "out"
  in
  let now_ms = int_of_float (Unix.gettimeofday () *. 1000.) in
  let vt =
    match Util.member "valid_at" req with
    | `Int n -> [ ("valid_at", string_of_int n) ]
    | _ -> [ ("valid_at", string_of_int now_ms) ]
  in
  let q =
    [
      ("type", et);
      ("key", key);
      ("direction", dir);
      ("depth", "3");
      ("include_payload", "true");
    ]
    @ vt
  in
  let uri = Uri.add_query_params' (Uri.of_string "/v1/graph") q in
  let* code, body = Recollect_http.request cfg "GET" (Uri.to_string uri) None in
  if code = 200 then Lwt.return (from_string body)
  else if code = 404 then Lwt.return `Null
  else fail "recollect_error"

let create ?url ?token ?namespace () =
  let cfg = Recollect_http.resolve ?url ?token ?namespace () in
  fun req ->
    match string req "op" with
    | "get" -> fetch_entity cfg (string req "kind") (string req "id")
    | "history" -> history cfg (string req "thread")
    | "page" ->
        page cfg (string req "kind") (string req "thread")
          (int_field req "after") (int_field req "limit")
    | "graph" -> graph cfg req
    | _ -> append cfg (Util.to_list (get req "rows"))
