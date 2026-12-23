open Ufd_core
open Json
open Lwt.Syntax

let context db ctx ~thread ~before =
  let* messages = Journal_store.history db ctx thread in
  let questions = Hashtbl.create 8 in
  let rec collect pairs = function
    | [] -> List.rev pairs
    | m :: rest -> (
        let id = string m "run_id" in
        if id = before then List.rev pairs
        else
          match string m "role" with
          | "user" ->
              Hashtbl.replace questions id (string m "content");
              collect pairs rest
          | "assistant" ->
              let pair = (Hashtbl.find questions id, string m "content") in
              collect (pair :: List.take 7 pairs) rest
          | _ -> collect pairs rest)
  in
  Lwt.return (collect [] (Util.to_list messages))
