open Ufd_core

type t
(** Only static operation names and numeric measurements enter OTLP. *)

type operation =
  | Request
  | Run
  | History
  | Evaluation
  | Node
  | Provider
  | Answer
  | Specialist
  | Database
  | Uf_list
  | Uf_call

type send = string -> Json.t -> unit Lwt.t

val now : unit -> float
val trace : ?send:send -> ?parent:string -> (t -> 'a Lwt.t) -> 'a Lwt.t
val span : t -> operation -> (t -> 'a Lwt.t) -> 'a Lwt.t
val trace_id : t -> string
val traceparent : t -> string
val omitted : t -> int -> unit
