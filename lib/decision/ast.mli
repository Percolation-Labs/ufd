open Ufd_core

type destination = Destination of string
type 'a field = { key : string; decode : Json.t -> 'a }

type choice = {
  question : string;
  options : (string * destination) list;
  field : string field;
}

type 'a judgment = {
  selected : 'a;
  probabilities : ('a * float) list;
  evaluator_version : string;
}

type scale = { unit_name : string; low : int; high : int }
type score = Points of int
type probability = Probability of float

type _ kind =
  | Truth : bool kind
  | Integer : int kind
  | Route : destination kind
  | Judgment : destination judgment kind
  | Chance : probability kind
  | Rating : score kind

type _ expr =
  | Field : 'a field -> 'a expr
  | Constant : 'a -> 'a expr
  | If : bool node * destination node * destination node -> destination expr
  | Choose : choice -> destination judgment expr
  | Accept :
      destination judgment node * float * destination node
      -> destination expr
  | Ref : string * 'a node -> 'a expr
  | And : bool node list -> bool expr
  | Or : bool node list -> bool expr
  | Not : bool node -> bool expr
  | Greater : int node * int node -> bool expr
  | Score : scale * int field -> score expr
  | Score_at_least : score node * int -> bool expr
  | Probability_of : destination judgment node * destination -> probability expr
  | At_least : probability node * float -> bool expr

and 'a node = { id : string; kind : 'a kind; expr : 'a expr }

type t = {
  name : string;
  outputs : string list;
  root : destination node;
  ids : string list;
  inputs : (string * string) list;
  thresholds : string list;
  digest : string;
  format : int;
}

type (_, _) equal = Same : ('a, 'a) equal

val equal : 'a kind -> 'b kind -> ('a, 'b) equal option
val options : destination judgment node -> (string * destination) list
val scale : score node -> scale
