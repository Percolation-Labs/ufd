let inline_bytes = 65536

let receive ~store_large_tool_results call_id chunks =
  let module D = Digestif.SHA256 in
  let rec read n digest = function
    | [] -> Some (n, D.(to_hex (get digest)))
    | s :: rest ->
        if String.length s > 1048576 - n then None
        else read (n + String.length s) (D.feed_string digest s) rest
  in
  let result status retention bytes digest body =
    `Assoc
      [
        ("call_id", `String call_id);
        ("status", `String status);
        ("media_type", `String "text/plain");
        ("bytes", bytes);
        ("digest", digest);
        ("retention", `String retention);
        ("body", body);
      ]
  in
  match read 0 D.empty chunks with
  | None -> (None, result "size_limit" "rejected" `Null `Null `Null)
  | Some (n, d) ->
      let raw = String.concat "" chunks in
      let save = n <= inline_bytes || store_large_tool_results in
      ( Some raw,
        result "succeeded"
          (if save then "stored" else "omitted_size")
          (`Int n)
          (`String ("sha256:" ^ d))
          (if save then `String raw else `Null) )
