open Ufd_core

val create : unit -> Json.t -> Json.t Lwt.t
val install : unit -> unit Lwt.t
