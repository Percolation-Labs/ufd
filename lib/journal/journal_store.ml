open Ufd_core
open Lwt.Syntax

type t = Json.t -> Json.t Lwt.t

let row ?(rev = 1) ?(refs = []) ?valid_from_ms ?valid_to_ms kind id thread value
    =
  let opt_i64 name = function
    | None -> []
    | Some n -> [ (name, `Int (Int64.to_int n)) ]
  in
  let ref_field = if refs = [] then [] else [ ("refs", `List refs) ] in
  `Assoc
    ([
       ("kind", `String kind);
       ("id", `String id);
       ("thread", `String thread);
       ("revision", `Int rev);
       ("value", value);
     ]
    @ ref_field
    @ opt_i64 "valid_from_ms" valid_from_ms
    @ opt_i64 "valid_to_ms" valid_to_ms)

let request db ctx op args =
  Otel.span ctx Database (fun _ -> db (`Assoc (("op", `String op) :: args)))

let append db ctx rows =
  let* result = request db ctx "append" [ ("rows", `List rows) ] in
  Lwt.return (result = `Bool true)

let read db ctx kind id =
  request db ctx "get" [ ("kind", `String kind); ("id", `String id) ]

let history db ctx thread =
  request db ctx "history" [ ("thread", `String thread) ]

module Retention = Retention

let memory = Memory.create
let postgres = Postgres.create
let recollect = Recollect.create

let default () =
  if Recollect.configured () then Recollect.create ()
  else if Sys.getenv_opt "DATABASE_URL" <> None then Postgres.create ()
  else Memory.create ()

let install = Postgres.install

let page db ctx kind thread after limit =
  request db ctx "page"
    [
      ("kind", `String kind);
      ("thread", `String thread);
      ("after", `Int after);
      ("limit", `Int limit);
    ]

let graph db ctx ?(direction = "out") ?valid_at ~entity_type ~key () =
  let vt =
    match valid_at with
    | None -> []
    | Some n -> [ ("valid_at", `Int (Int64.to_int n)) ]
  in
  request db ctx "graph"
    ([
       ("entity_type", `String entity_type);
       ("key", `String key);
       ("direction", `String direction);
     ]
    @ vt)
