open Ufd_core
open Ports

type resolved = {
  agent : Json.t;
  effective_instructions : string;
  effective_tools : string list;
  skill_refs : (string * int) list;
  tool_refs : (string * int) list;
  decision_model_refs : (string * int) list;
  drifted : bool;
  observations : Json.t list;
}

val ref_edge :
  ?rev:int ->
  edge_kind:string ->
  target_type:string ->
  target_key:string ->
  unit ->
  Json.t

val sync_tools : ?tools:Json.t list -> t -> Otel.t -> Json.t list Lwt.t
(** Sync UF MCP tools into versioned ontology [tool] entities, writing a new
    revision only when the tool is new or its contract digest changed. *)

val save_skill : t -> Otel.t -> string option -> Json.t -> Json.t Lwt.t
(** Save a versioned [skill] ontology entity pinning referenced [tool]
    revisions. *)

val resolve :
  ?valid_at:int64 -> ?enforce:bool -> t -> Otel.t -> string -> resolved Lwt.t
(** Resolve an [agent] and its pinned [skill]/[tool]/[decision_model] refs from
    the ontology (using native UFS [/v1/graph] when backed by Recollect, or
    journal reads otherwise). When [enforce] is true (default), fails closed
    with ["ontology_drift"] if any pinned ref has drifted. *)

val resolve_json : ?valid_at:int64 -> t -> Otel.t -> string -> Json.t Lwt.t

val dependents :
  ?valid_at:int64 -> t -> Otel.t -> string -> string -> Json.t Lwt.t
(** Reverse dependency graph lookup via UFS [/v1/graph?direction=in]. *)
