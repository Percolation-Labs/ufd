open Ufd_core

val discover : Ports.t -> Otel.t -> Json.t -> Json.t list Lwt.t
val visible : Json.t -> Json.t
val propose : Json.t list -> string -> Json.t -> int -> Json.t

val dispatch :
  Ports.t -> Otel.t -> Json.t -> Json.t -> (string option * Json.t) Lwt.t
