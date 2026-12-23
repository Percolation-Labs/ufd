open Ufd_core

val decision_name : string
val instructions : string
val question : string
val definition : unit -> Json.t

val create :
  ?writer:Agent.writer ->
  ?retain:bool ->
  Journal_store.t ->
  Decision.provider ->
  Json.t ->
  Agent.t

val fake : float -> Decision.provider
