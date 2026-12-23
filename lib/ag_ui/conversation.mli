val handle :
  ?send:Otel.send ->
  ?parent:string ->
  ?evaluator:Decision.provider ->
  authorized:bool ->
  Chat.Ports.t ->
  string ->
  Ufd_core.Json.t ->
  Dream.response Lwt.t
