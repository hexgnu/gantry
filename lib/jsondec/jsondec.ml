(* See jsondec.mli: fail-closed decode kit shared by lib/mcp and
   bin/decide. Present-but-wrong-typed is always an error, never a
   silent None. *)

type decode_error = { error : string; message : string option }

let decode_error ?message error : decode_error = { error; message }

let error_to_json (e : decode_error) : Yojson.Safe.t =
  `Assoc
    (("error", `String e.error)
    ::
    (match e.message with
    | Some m -> [ ("message", `String m) ]
    | None -> []))

let ( >>= ) (r : ('a, decode_error) result)
    (f : 'a -> ('b, decode_error) result) : ('b, decode_error) result =
  match r with Error e -> Error e | Ok x -> f x

let field fields k = List.assoc_opt k fields

let require_string fields k : (string, decode_error) result =
  match field fields k with
  | Some (`String "") ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must not be empty" k))
  | Some (`String s) -> Ok s
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a JSON string" k))
  | None ->
      Error
        (decode_error "missing_field"
           ~message:(Printf.sprintf "%s is required" k))

let optional_string fields k : (string option, decode_error) result =
  match field fields k with
  | None -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a JSON string" k))

let optional_int fields k : (int option, decode_error) result =
  match field fields k with
  | None -> Ok None
  | Some (`Int i) -> Ok (Some i)
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a JSON integer" k))

let require_int fields k : (int, decode_error) result =
  match field fields k with
  | Some (`Int i) -> Ok i
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a JSON integer" k))
  | None ->
      Error
        (decode_error "missing_field"
           ~message:(Printf.sprintf "%s is required" k))

(* Why non-finite floats are rejected, and why an ISO string gets its
   own message, is documented in the .mli; this is the single
   implementation of "timestamps are Unix epoch seconds". *)
let optional_timestamp fields k : (float option, decode_error) result =
  match field fields k with
  | None | Some `Null -> Ok None
  | Some (`Float f) when not (Float.is_finite f) ->
      Error
        (decode_error "invalid_field"
           ~message:(Printf.sprintf "%s must be a finite number" k))
  | Some (`Float f) -> Ok (Some f)
  | Some (`Int i) -> Ok (Some (float_of_int i))
  | Some (`String _) ->
      Error
        (decode_error "invalid_field"
           ~message:
             (Printf.sprintf
                "%s: timestamps are Unix epoch seconds (JSON number); got a \
                 string"
                k))
  | Some _ ->
      Error
        (decode_error "invalid_field"
           ~message:
             (Printf.sprintf
                "%s: timestamps are Unix epoch seconds (JSON number)" k))
