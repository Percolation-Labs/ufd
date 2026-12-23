open Ufd_core

type t
type query = { question : string; labels : string list; evidence : string }
type provider = Otel.t -> query -> Json.t Lwt.t

val compile : Json.t -> t
(** Validate fields, node IDs, branch types and the enum before evaluation. *)

val name : t -> string
val outputs : t -> string list

val evaluate : Otel.t -> provider -> t -> Json.t -> Json.t Lwt.t
(** Raises Json.Invalid for invalid input, unavailable evidence or invalid
    judgment. *)

val inputs : t -> (string * string) list

val replay : Json.t -> provider
(** Single-use provider consuming recorded judgments in evaluation order. *)

val replay_trace : Otel.t -> t -> Json.t -> Json.t Lwt.t
(** Interpret recorded fields and choices by node ID. No provider or raw
    evidence is needed. Reject changed paths and outcomes. *)

val simulate : Otel.t -> t -> Json.t -> Json.t -> Json.t Lwt.t
(** Check a saved evaluation, then change probability thresholds by node ID. No
    new provider calls. An unobserved field or choice fails closed. *)
