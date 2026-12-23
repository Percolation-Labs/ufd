open Ufd_core

type gate = Allow | Approve | Deny

val local_only : Decision.provider
val required : Ports.t -> Json.t -> Json.t -> bool

val gate :
  ?evaluator:Decision.provider ->
  Ports.t ->
  Otel.t ->
  Json.t ->
  Json.t ->
  gate Lwt.t
(** Combine static approval policy with any ontology [decision_models] attached
    to the agent when [evaluator] is supplied. *)

val interrupt : Json.t -> Json.t -> Json.t

val decision :
  authorized:bool -> Json.t -> Json.t -> Json.t -> (Json.t * bool) option
