val handler :
  ?send:Otel.send ->
  ?evaluator:Decision.provider ->
  token:string ->
  admin:string ->
  approval:string ->
  Chat.Ports.t ->
  Dream.handler
