open Ufd_core

val configured : unit -> bool

val create :
  ?url:string ->
  ?token:string ->
  ?namespace:string ->
  unit ->
  Json.t ->
  Json.t Lwt.t
