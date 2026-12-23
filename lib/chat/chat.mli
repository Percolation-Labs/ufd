open Ufd_core
module Ports = Ports

val save : Ports.t -> Otel.t -> string option -> Json.t -> Json.t Lwt.t
val save_skill : Ports.t -> Otel.t -> string option -> Json.t -> Json.t Lwt.t

val save_decision_model :
  Ports.t -> Otel.t -> string option -> Json.t -> Json.t Lwt.t

val evaluate_decision_model :
  ?evaluator:Decision.provider ->
  Ports.t ->
  Otel.t ->
  string ->
  Json.t ->
  Json.t Lwt.t

val sync_tools : ?tools:Json.t list -> Ports.t -> Otel.t -> Json.t list Lwt.t

val resolve_agent :
  ?valid_at:int64 -> Ports.t -> Otel.t -> string -> Json.t Lwt.t

val dependents :
  ?valid_at:int64 -> Ports.t -> Otel.t -> string -> string -> Json.t Lwt.t

val patch : Ports.t -> Otel.t -> string -> Json.t -> Json.t Lwt.t
val page : Ports.t -> Otel.t -> string -> string -> int -> int -> Json.t Lwt.t
val fetch : Ports.t -> Otel.t -> string -> string -> Json.t Lwt.t

val run :
  ?emit:Ports.emit ->
  ?authorized:bool ->
  ?evaluator:Decision.provider ->
  Ports.t ->
  Otel.t ->
  string ->
  Json.t ->
  Json.t Lwt.t

val replay : Ports.t -> Otel.t -> emit:Ports.emit -> Json.t -> Json.t Lwt.t
val snapshot : Ports.t -> Otel.t -> Json.t -> Json.t Lwt.t

val stream_ag_ui :
  ?authorized:bool ->
  ?evaluator:Decision.provider ->
  Ports.t ->
  Otel.t ->
  string ->
  Json.t ->
  Json.t Lwt_stream.t
(** Stream an AG-UI conversation turn (or replay) as ordered JSON events. *)
