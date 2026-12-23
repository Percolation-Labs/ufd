open Ufd_core

val stage :
  Otel.t ->
  parent:string ->
  release:string ->
  task:string ->
  (unit -> Json.t Lwt.t) ->
  ((string * Json.t) list * Json.t list) Lwt.t
(** The caller commits the staged child transcript with the parent result. *)
