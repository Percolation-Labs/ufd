open Ufd_core
open Json
open Lwt.Syntax

let psql args sql =
  let uri = Uri.of_string (Sys.getenv "DATABASE_URL") in
  require
    (List.mem (Uri.scheme uri) [ Some "postgres"; Some "postgresql" ]
    && List.for_all
         (fun (k, _) -> List.mem k [ "sslmode"; "connect_timeout" ])
         (Uri.query uri));
  let url = Uri.to_string (Uri.with_password uri None) in
  let password = Uri.password uri in
  let env =
    Array.append
      (Array.of_list
         ("PGCLIENTENCODING=UTF8"
         :: (match password with Some p -> [ "PGPASSWORD=" ^ p ] | None -> [])))
      (Unix.environment () |> Array.to_list
      |> List.filter (fun s ->
          not
            (List.exists
               (fun p -> String.starts_with ~prefix:p s)
               (if password <> None then [ "PGPASSWORD="; "DATABASE_URL=" ]
                else [ "PGDATABASE="; "PGCLIENTENCODING="; "DATABASE_URL=" ])))
      |> Array.of_list)
  in
  let cmd =
    ( "psql",
      Array.of_list
        ([ "psql"; "-XqAt"; "-w"; "-d"; url; "-v"; "ON_ERROR_STOP=1" ] @ args)
    )
  in
  Lwt_process.with_process_full ~env ~timeout:15. cmd (fun p ->
      let errors = Lwt_io.read p#stderr in
      let* () = Lwt_io.write p#stdin sql in
      let* () = Lwt_io.close p#stdin in
      let* out = Lwt_io.read p#stdout in
      let* _ = errors in
      let* status = p#status in
      if status <> Unix.WEXITED 0 then failwith "postgres operation failed";
      Lwt.return out)

let install_file path =
  let sql = In_channel.with_open_bin path In_channel.input_all in
  let* _ = psql [ "-v"; "digest=" ^ sha sql ] sql in
  Lwt.return_unit

let install () = Lwt_list.iter_s install_file [ "db/001.sql"; "db/002.sql" ]

let create () req =
  if string req "op" = "graph" then Lwt.return `Null
  else
    let fn = if string req "op" = "page" then "page" else "apply" in
    (* Hex keeps the single psql argument free of quoting and meta-commands. *)
    let arg = Hex.show (Hex.of_string (to_string req)) in
    let* out =
      psql []
        ("SELECT oagent." ^ fn
       ^ "(convert_from(decode($1,'hex'),'UTF8')::jsonb)\n\\bind " ^ arg
       ^ "\n\\g\n")
    in
    Lwt.return (from_string out)
