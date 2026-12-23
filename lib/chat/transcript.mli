open Ufd_core

val text : string -> string -> string -> Json.t
val request : Json.t -> Json.t
val result : Json.t -> string -> Json.t
val public : Json.t -> Json.t
val events : Json.t -> Json.t -> Json.t list
val publish : Turns.turn -> Json.t -> unit Lwt.t
val input : Turns.turn -> Json.t list
val event : string -> (string * Json.t) list -> Json.t
