open Ufd_core
open Ports

val put : Json.t -> (string * Json.t) list -> Json.t
val int : Json.t -> string -> int
val version : Json.t -> int
val names : Json.t -> string -> string list
val commit : t -> Otel.t -> Json.t list -> unit Lwt.t
val read : t -> Otel.t -> string -> string -> Json.t Lwt.t
val fetch : t -> Otel.t -> string -> string -> Json.t Lwt.t
val save : t -> Otel.t -> string option -> Json.t -> Json.t Lwt.t
val patch : t -> Otel.t -> string -> Json.t -> Json.t Lwt.t
val page : t -> Otel.t -> string -> string -> int -> int -> Json.t Lwt.t
val hydrate : Ports.t -> Otel.t -> Json.t -> Json.t Lwt.t
