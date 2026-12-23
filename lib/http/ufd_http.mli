val handler : ?send:Otel.send -> token:string -> Agent.t -> Dream.handler
(** Single bearer principal. Live answers stream before commit. Replays use the
    durable projection. *)

val management :
  ?send:Otel.send ->
  ?evaluator:Decision.provider ->
  token:string ->
  admin:string ->
  approval:string ->
  Chat.Ports.t ->
  Dream.handler
