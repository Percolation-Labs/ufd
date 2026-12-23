val validate : string -> unit
(** Validate externally supplied IDs before deriving storage keys. *)

val chat : Json.t -> string -> string
(** Resolve the chat aliases or derive a stable ID from a run key. *)
