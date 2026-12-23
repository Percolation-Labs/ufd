open Ufd_core.Json

let page log req =
  let seen = Hashtbl.create 32 in
  let kind = string req "kind" in
  let pick (seq, row) =
    let id = string row "id" in
    if
      string row "kind" <> kind
      || seq <= Util.to_int (get req "after")
      || (kind = "message" && string row "thread" <> string req "thread")
      || Hashtbl.mem seen id
    then None
    else (
      Hashtbl.add seen id ();
      Some (`Assoc (("seq", `Int seq) :: fields (get row "value"))))
  in
  let count = List.length log in
  `List
    (List.mapi (fun i row -> (count - i, row)) log
    |> List.filter_map pick |> List.rev
    |> List.filteri (fun i _ -> i < Util.to_int (get req "limit")))

let create () =
  let log = ref [] in
  let matches r s =
    string r "kind" = string s "kind" && string r "id" = string s "id"
  in
  fun req ->
    Lwt.return
      (match string req "op" with
      | "get" -> (
          match List.find_opt (matches req) !log with
          | None -> `Null
          | Some r -> get r "value")
      | "page" -> page !log req
      | "graph" -> `Null
      | "history" ->
          `List
            (List.rev !log
            |> List.mapi (fun i r -> (i + 1, r))
            |> List.filter_map (fun (i, r) ->
                if
                  string r "kind" = "message"
                  && string r "thread" = string req "thread"
                then Some (`Assoc (("seq", `Int i) :: fields (get r "value")))
                else None))
      | _ ->
          let rows = Util.to_list (get req "rows") in
          let valid r =
            get r "revision"
            = `Int (1 + List.length (List.filter (matches r) !log))
          in
          let ok = List.for_all valid rows in
          if ok then log := List.rev_append rows !log;
          `Bool ok)
