val responses :
  instructions:string -> key:string -> model:string -> Agent.writer

val consume : string Lwt_stream.t -> (string -> unit Lwt.t) -> Agent.reply Lwt.t
(** Consume Responses SSE chunks. A truncated or failed stream never returns a
    reply. *)

val events :
  string Lwt_stream.t -> (Ufd_core.Json.t -> unit Lwt.t) -> unit Lwt.t
