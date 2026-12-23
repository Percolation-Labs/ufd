open Ufd_core

val handle :
  ?send:Otel.send -> ?parent:string -> Agent.t -> Json.t -> Dream.response Lwt.t
(** The caller authenticates the request. Accept one user turn or replay a
    committed run. *)

val conversation :
  ?send:Otel.send ->
  ?parent:string ->
  ?evaluator:Decision.provider ->
  authorized:bool ->
  Chat.Ports.t ->
  string ->
  Ufd_core.Json.t ->
  Dream.response Lwt.t
