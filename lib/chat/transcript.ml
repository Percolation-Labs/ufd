open Ufd_core
open Json
open Turns

let event typ pairs = `Assoc (("type", `String typ) :: pairs)

let msg role id pairs =
  `Assoc (("role", `String role) :: ("id", `String id) :: pairs)

let text role id s = msg role id [ ("content", `String s) ]

let request call =
  let fn =
    `Assoc [ ("name", get call "name"); ("arguments", get call "arguments") ]
  in
  let tool =
    `Assoc
      [ ("id", get call "id"); ("type", `String "function"); ("function", fn) ]
  in
  msg "assistant" ("ask_" ^ string call "id") [ ("toolCalls", `List [ tool ]) ]

let result call content =
  msg "tool"
    ("out_" ^ string call "id")
    [ ("toolCallId", get call "id"); ("content", `String content) ]

let public j =
  `Assoc (List.filter (fun (k, _) -> k <> "seq" && k <> "run_id") (fields j))

let events custom j =
  let id = get j "id" in
  match (string j "role", Util.member "toolCalls" j) with
  | "assistant", `List [ tool ] ->
      let fn = get tool "function" and key = ("toolCallId", get tool "id") in
      [
        event "TOOL_CALL_START"
          [ key; ("toolCallName", get fn "name"); ("parentMessageId", id) ];
        event "TOOL_CALL_ARGS" [ key; ("delta", get fn "arguments") ];
        event "TOOL_CALL_END" [ key ];
      ]
  | "tool", _ ->
      let data =
        [
          ("messageId", id);
          ("toolCallId", get j "toolCallId");
          ("content", get j "content");
          ("role", `String "tool");
        ]
      in
      event "TOOL_CALL_RESULT" data
      ::
      (if custom = `Null then []
       else [ event "CUSTOM" [ ("name", custom); ("value", `Assoc data) ] ])
  | "assistant", _ ->
      [
        event "TEXT_MESSAGE_START"
          [ ("messageId", id); ("role", `String "assistant") ];
        event "TEXT_MESSAGE_CONTENT"
          [ ("messageId", id); ("delta", get j "content") ];
        event "TEXT_MESSAGE_END" [ ("messageId", id) ];
      ]
  | _ -> []

let publish turn j =
  Lwt_list.iter_s turn.emit (events (get turn.run "custom_event") j)

let model_item m =
  let role = string m "role" in
  let content = Util.member "content" m in
  match (role, Util.member "toolCalls" m) with
  | "assistant", `List [ tool ] ->
      Catalog.put (get tool "function")
        [ ("type", `String "function_call"); ("call_id", get tool "id") ]
  | "tool", _ ->
      `Assoc
        [
          ("type", `String "function_call_output");
          ("call_id", get m "toolCallId");
          ("output", content);
        ]
  | _ -> `Assoc [ ("role", `String role); ("content", content) ]

(* The open turn needs tool pairs. Earlier turns contribute only a user
   message and the final committed answer. Never replay denied requests. *)
let input turn =
  let rec prior acc count = function
    | [] -> acc
    | _ when count = 8 -> acc
    | last :: rest ->
        let rec find_user = function
          | [] -> acc
          | m :: tail when string m "role" = "user" ->
              if
                string last "role" = "assistant"
                && Util.member "content" last <> `Null
              then
                prior (model_item m :: model_item last :: acc) (count + 1) tail
              else prior acc count tail
          | _ :: tail -> find_user tail
        in
        if string last "role" = "user" then prior acc count rest
        else find_user rest
  in
  let rec current acc = function
    | [] -> acc
    | m :: rest ->
        let acc = model_item m :: acc in
        if string m "role" = "user" then prior acc 0 rest else current acc rest
  in
  current [] (List.rev turn.history)
