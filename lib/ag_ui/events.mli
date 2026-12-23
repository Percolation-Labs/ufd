open Ufd_core

val event : string -> (string * Json.t) list -> string
val ids : string -> string -> (string * Json.t) list
val prelude : Agent.t -> string -> Json.t -> string
val content : string -> Json.t -> string
val terminal : Agent.t -> string -> string -> bool -> Json.t -> string
