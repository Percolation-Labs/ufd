open Ufd_core
(** Transactional ontology and turn journal. Uses Recollect (UFS) by default
    when [UF_RECOLLECT_URL] or [.ufs/endpoint.json] is present, keeping
    PostgreSQL optional via [DATABASE_URL] and in-memory for tests. *)

module Retention = Retention

type t

val memory : unit -> t
val postgres : unit -> t
val recollect : ?url:string -> ?token:string -> ?namespace:string -> unit -> t

val default : unit -> t
(** Auto-select UFS Recollect if configured, else PostgreSQL if [DATABASE_URL]
    is set, else in-memory. *)

val install : unit -> unit Lwt.t

val row :
  ?rev:int ->
  ?refs:Json.t list ->
  ?valid_from_ms:int64 ->
  ?valid_to_ms:int64 ->
  string ->
  string ->
  string ->
  Json.t ->
  Json.t

val append : t -> Otel.t -> Json.t list -> bool Lwt.t
(** Compare all expected revisions and append atomically. False means a
    conflict. *)

val read : t -> Otel.t -> string -> string -> Json.t Lwt.t

val history : t -> Otel.t -> string -> Json.t Lwt.t
(** Ordered committed messages with global sequence numbers. *)

val page : t -> Otel.t -> string -> string -> int -> int -> Json.t Lwt.t

val graph :
  t ->
  Otel.t ->
  ?direction:string ->
  ?valid_at:int64 ->
  entity_type:string ->
  key:string ->
  unit ->
  Json.t Lwt.t
(** Query native UFS [/v1/graph] when backed by Recollect, or [`Null] on
    memory/PostgreSQL adapters. *)
