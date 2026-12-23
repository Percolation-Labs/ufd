include Yojson.Basic

exception Invalid of string

let fail code = raise (Invalid code)
let require b = if not b then fail "invalid_input"

let unique xs =
  require (List.length xs = List.length (List.sort_uniq compare xs))

let fields = function
  | `Assoc xs ->
      unique (List.map fst xs);
      xs
  | _ -> fail "expected_object"

let get j k =
  match List.assoc_opt k (fields j) with
  | Some x -> x
  | None -> fail "missing_field"

let str = function `String s -> s | _ -> fail "expected_string"
let string j k = str (get j k)

let strings = function
  | `List xs ->
      let l = List.map str xs in
      unique l;
      require (l <> [] && not (List.mem "" l));
      l
  | _ -> fail "invalid_labels"

let prob = function
  | `Int ((0 | 1) as i) -> float i
  | `Float p when p >= 0. && p <= 1. -> p
  | _ -> fail "invalid_probability"

let sha s = "sha256:" ^ Digestif.SHA256.(to_hex (digest_string s))

let random n =
  In_channel.with_open_bin "/dev/urandom" (fun c ->
      Hex.show (Hex.of_string (really_input_string c n)))
