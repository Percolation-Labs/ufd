val handle :
  ?send:Otel.send ->
  ?parent:string ->
  authorized:bool ->
  Chat.Ports.t ->
  string ->
  Ufd_core.Json.t ->
  Dream.response Lwt.t
