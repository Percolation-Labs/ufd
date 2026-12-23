open Ufd_core

val tools :
  (string -> (string * string) list -> Json.t) ->
  Chat.Ports.t ->
  Otel.t ->
  Json.t list Lwt.t

val call : Chat.Ports.t -> Otel.t -> Json.t -> Json.t Lwt.t
