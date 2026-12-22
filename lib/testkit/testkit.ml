let check name cond =
  if not cond then failwith (Printf.sprintf "FAILED: %s" name)

let decimal s =
  match Core.decimal_of_string s with
  | Some d -> d
  | None -> failwith (Printf.sprintf "FAILED: %S did not parse" s)
