open Ufd_core

val handle : Agent.t -> Otel.t -> Json.t -> Json.t option Lwt.t
(** One authenticated JSON-RPC request. None denotes a notification. *)

val agents : Chat.Ports.t -> Otel.t -> Json.t -> Json.t option Lwt.t
