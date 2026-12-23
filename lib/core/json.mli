include module type of Yojson.Basic

exception Invalid of string

val fail : string -> 'a
val require : bool -> unit
val unique : 'a list -> unit
val fields : t -> (string * t) list
val get : t -> string -> t
val str : t -> string
val string : t -> string -> string
val strings : t -> string list
val prob : t -> float
val sha : string -> string
val random : int -> string
