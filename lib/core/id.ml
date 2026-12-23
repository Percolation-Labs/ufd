open Json

let validate s =
  require
    (String.length s > 0
    && String.length s <= 128
    && String.for_all
         (function
           | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
           | _ -> false)
         s)

let chat j id =
  let names =
    [ "threadId"; "thread_id"; "chat_id"; "conversation_id"; "session_id" ]
  in
  let supplied =
    List.filter_map
      (fun k ->
        match List.assoc_opt k (fields j) with
        | None | Some `Null | Some (`String "") -> None
        | Some v -> Some (str v))
      names
  in
  match List.sort_uniq String.compare supplied with
  | [] -> "chat_" ^ String.sub (sha ("chat/" ^ id)) 7 32
  | [ thread ] -> thread
  | _ -> fail "conflicting_chat_ids"
