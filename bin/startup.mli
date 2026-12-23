val handler :
  send:Otel.send ->
  port:int ->
  finance_only:bool ->
  db:Journal_store.t ->
  setup:(Otel.t -> Agent.t Lwt.t) ->
  Dream.handler
(** Require UF for normal startup; finance_only explicitly selects the demo.
    Discovery lists tools without invoking them and fails closed on errors. Only
    the local in-memory fixture allows unauthenticated access. *)
