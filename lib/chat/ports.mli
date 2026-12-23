open Ufd_core

type backend = {
  list : Otel.t -> Json.t list Lwt.t;
  call : Otel.t -> string -> Json.t -> Json.t Lwt.t;
}

type step = Final of string | Call of string * Json.t

type model =
  Otel.t ->
  agent:Json.t ->
  tools:Json.t list ->
  input:Json.t list ->
  (string -> unit Lwt.t) ->
  step Lwt.t

type t = {
  db : Journal_store.t;
  backend : backend;
  model : model;
  auto : string list;
  retain : bool;
}

type emit = Json.t -> unit Lwt.t
