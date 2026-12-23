type config = {
  tls : bool;
  host : string;
  port : int;
  base_path : string;
  token : string option;
  namespace : string;
}

val configured : unit -> bool

val resolve :
  ?url:string -> ?token:string -> ?namespace:string -> unit -> config

val request :
  config -> string -> string -> string option -> (int * string) Lwt.t
