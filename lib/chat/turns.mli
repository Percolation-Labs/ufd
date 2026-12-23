open Ufd_core

type turn = {
  t : Ports.t;
  ctx : Otel.t;
  agent : Json.t;
  thread : string;
  id : string;
  chat : Json.t;
  run : Json.t;
  emit : Ports.emit;
  history : Json.t list;
}

val message : turn -> Json.t -> Json.t

val start :
  Ports.t ->
  Otel.t ->
  emit:Ports.emit ->
  authorized:bool ->
  string ->
  string ->
  string ->
  string ->
  Json.t list ->
  Json.t ->
  (turn * (Json.t * bool) option) Lwt.t

val finish : turn -> string -> Json.t -> Json.t -> Json.t list -> Json.t Lwt.t
