open Ufd_core
open Lwt.Syntax

let http base path payload =
  let base =
    if String.ends_with ~suffix:"/" base then
      String.sub base 0 (String.length base - 1)
    else base
  in
  let body = Cohttp_lwt.Body.of_string (Json.to_string payload) in
  let headers = Cohttp.Header.init_with "content-type" "application/json" in
  let* response, data =
    Cohttp_lwt_unix.Client.post ~headers ~body (Uri.of_string (base ^ path))
  in
  let* () = Cohttp_lwt.Body.drain_body data in
  if Cohttp.Response.status response <> `OK then failwith "export";
  Lwt.return_unit
