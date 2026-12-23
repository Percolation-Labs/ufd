val create : url:string -> token:string -> Chat.Ports.backend
(** A fixed UF base URL and a scoped service credential. *)

val local_url : unit -> string Lwt.t
(** Check the unauthenticated MCP challenge on the default loopback port before
    discovery. Raises on mismatch. The caller bounds startup time. *)

val connect :
  Otel.t -> url:string -> token:string option -> Chat.Ports.backend Lwt.t
(** Verify UF via MCP. An explicit bearer always wins. Without one, only a built
    local UF project and loopback endpoint may use the UF CLI. *)
