val live : string -> Decision.provider

val jev : key:string -> model:string -> Decision.provider
(** Request a native System One choice over the declared labels. The interpreter
    validates the distribution and owns the threshold and fallback. *)
