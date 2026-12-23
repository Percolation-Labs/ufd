open Ufd_core

type query = { question : string; labels : string list; evidence : string }
type provider = Otel.t -> query -> Json.t Lwt.t

val evaluate : Otel.t -> provider -> Ast.t -> Json.t -> Json.t Lwt.t

val recorded :
  Otel.t ->
  Ast.t ->
  (string * Json.t) list ->
  (string * float) list ->
  Json.t Lwt.t
