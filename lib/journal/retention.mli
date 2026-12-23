open Ufd_core

val inline_bytes : int

val receive :
  store_large_tool_results:bool ->
  string ->
  string list ->
  string option * Json.t
(** UTF-8 text chunks in delivery order. Hard limit of 1 MiB. *)
