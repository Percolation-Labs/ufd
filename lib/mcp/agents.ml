open Ufd_core.Json
open Lwt.Syntax

let tools schema t ctx =
  let rec loop after acc =
    let* page = Chat.page t ctx "agent" "" after 100 in
    let project a =
      if get a "enabled" = `Bool true then
        Some
          (schema (string a "name")
             [
               ("input", "string");
               ("idempotency_key", "string");
               ("conversation_id", "string");
             ])
      else None
    in
    let next = List.filter_map project (Util.to_list (get page "items")) in
    match get page "next_after" with
    | `Int n -> loop n (acc @ next)
    | _ -> Lwt.return (acc @ next)
  in
  loop 0 []

let call t ctx p = Chat.run t ctx (string p "name") (get p "arguments")
