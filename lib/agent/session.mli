val context :
  Journal_store.t ->
  Otel.t ->
  thread:string ->
  before:string ->
  (string * string) list Lwt.t
(** Up to eight completed pairs in order, strictly before the current run. *)
