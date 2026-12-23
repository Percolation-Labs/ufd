open Ufd_core

type attempt = {
  id : string;
  thread : string;
  fingerprint : string;
  trace_id : string;
  release_id : string;
  user_id : string;
  call : string;
}

val commit : Journal_store.t -> Otel.t -> Json.t list -> unit Lwt.t

val begin_run :
  Journal_store.t ->
  Otel.t ->
  tool:string ->
  retain:bool ->
  attempt ->
  string ->
  bool Lwt.t

val record : Journal_store.t -> Otel.t -> attempt -> Json.t -> Json.t Lwt.t
val msg : attempt -> string -> Json.t -> Json.t

val finish :
  Journal_store.t ->
  Otel.t ->
  attempt ->
  Json.t ->
  string ->
  (string * Json.t) list ->
  Json.t list ->
  Json.t Lwt.t
