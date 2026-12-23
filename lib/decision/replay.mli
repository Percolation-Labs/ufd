open Ufd_core

val check : Otel.t -> Ast.t -> Json.t -> Json.t Lwt.t
val simulate : Otel.t -> Ast.t -> Json.t -> Json.t -> Json.t Lwt.t
