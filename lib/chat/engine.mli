open Ufd_core

val run :
  ?evaluator:Decision.provider ->
  Turns.turn ->
  (Json.t * bool) option ->
  Json.t Lwt.t
