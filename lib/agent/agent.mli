open Ufd_core

type reply = { text : string; model : string }

type writer =
  Otel.t ->
  history:(string * string) list ->
  input:string ->
  finding:string ->
  (string -> unit Lwt.t) ->
  reply Lwt.t

type assignment = { task : string; execute : unit -> Json.t Lwt.t }
type plan = { answer : string; delegate : assignment option }

type workflow = {
  name : string;
  version : string;
  tool : string;
  lookup : input:string -> string list Lwt.t;
  evidence : string -> Json.t;
  route : string -> plan;
}

type t

val streaming : t -> bool
val name : t -> string
val tool : t -> string
val decision_name : t -> string
val inputs : t -> (string * string) list

val create :
  ?writer:writer ->
  ?retain:bool ->
  Journal_store.t ->
  Decision.provider ->
  workflow ->
  Json.t ->
  t
(** The workflow version identifies its behavior and contributes to the release
    digest. Lookup is read-only and returns ordered UTF-8 chunks. Callback
    failures produce terminal failed records. Cancellation propagates. Use a
    separate store per workflow. The writer sees completed turns and the policy
    answer only. *)

val run :
  ?message_id:string ->
  ?on_text:(Json.t -> string -> unit Lwt.t) ->
  t ->
  Otel.t ->
  thread:string ->
  id:string ->
  input:string ->
  Json.t Lwt.t
(** Commit pending state before lookup. A repeated ID reuses the saved result or
    raises Json.Invalid on conflict. *)

val evaluate : t -> Otel.t -> Json.t -> Json.t Lwt.t
(** Journal_store a standalone evaluation without persisting the supplied input.
*)

val status : t -> Otel.t -> string -> Json.t Lwt.t
val history : t -> Otel.t -> string -> Json.t Lwt.t

val replay_evaluation : t -> Otel.t -> string -> Json.t Lwt.t
(** Replay a stored evaluation against the same release without appending. *)

val simulate : t -> Otel.t -> string -> Json.t -> Json.t Lwt.t
(** Compare a threshold change with a stored evaluation of this release.
    Read-only. Never invokes a live evaluator. *)
