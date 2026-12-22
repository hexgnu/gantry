(* Grounding gate per ADR-0011/0018/0019. Phantom-typed phases: a term can
   only become [grounded] by passing through [ground], and [ground] can
   fail -- never a silent coercion. This is the spike: does this actually
   compile and behave the way the ADRs claim, in real OCaml. *)

type ungrounded
type grounded

type provenance_class =
  | Measured
  | Attested
  | Derived
  | Llm_extracted

type provenance = {
  asserted_by : string;
  asserted_at : float;
  provenance_class : provenance_class;
}

type validity = {
  asof : float;
  valid_until : float option;
}

(* Exact decimal: value = mantissa * 10^(-scale). ADR-0022 requires
   replay-sensitive arithmetic to use exact sorts (Int/Decimal), never
   float -- this is that sort, built on plain ints so comparison never
   touches floating point. *)
type decimal = { mantissa : int; scale : int }

let rec pow10 (n : int) : int = if n <= 0 then 1 else 10 * pow10 (n - 1)

let decimal_of_string (s : string) : decimal option =
  match String.index_opt s '.' with
  | None -> Option.map (fun mantissa -> { mantissa; scale = 0 }) (int_of_string_opt s)
  | Some i ->
      let int_part = String.sub s 0 i in
      let frac_part = String.sub s (i + 1) (String.length s - i - 1) in
      if frac_part = "" then None
      else
        Option.map
          (fun mantissa -> { mantissa; scale = String.length frac_part })
          (int_of_string_opt (int_part ^ frac_part))

let decimal_compare (a : decimal) (b : decimal) : int =
  let scale = max a.scale b.scale in
  let scaled (d : decimal) = d.mantissa * pow10 (scale - d.scale) in
  compare (scaled a) (scaled b)

let string_of_decimal (d : decimal) : string =
  if d.scale = 0 then string_of_int d.mantissa
  else
    let s = string_of_int (abs d.mantissa) in
    let s = if String.length s <= d.scale then String.make (d.scale - String.length s + 1) '0' ^ s else s in
    let cut = String.length s - d.scale in
    Printf.sprintf "%s%s.%s" (if d.mantissa < 0 then "-" else "") (String.sub s 0 cut)
      (String.sub s cut d.scale)

(* A fact's value, structured per data-model.md -- never a bare string
   a caller or a downstream match has to re-parse to find out what kind
   of thing it actually is. *)
type value =
  | Str of string
  | Num of decimal
  | Bool of bool

let string_of_value = function
  | Str s -> s
  | Num d -> string_of_decimal d
  | Bool b -> string_of_bool b

let provenance_class_to_string = function
  | Measured -> "measured"
  | Attested -> "attested"
  | Derived -> "derived"
  | Llm_extracted -> "llm_extracted"

let provenance_class_of_string = function
  | "measured" -> Some Measured
  | "attested" -> Some Attested
  | "derived" -> Some Derived
  | "llm_extracted" -> Some Llm_extracted
  | _ -> None

(* The GADT: note there is no constructor here that lets you build a
   [grounded term] directly. The only way to get one is [ground] below.
   [Raw.value] is [value option], not [value] -- a decoder that couldn't
   parse/wasn't given a value has no honest [value] to supply, and
   [None] lets [ground] reject that uniformly for every kind (Str/Num/
   Bool) instead of only catching it for [Str ""] as a prior revision
   did, leaving Num/Bool with no "absent" representation at all. *)
type _ term =
  | Raw : { entity : string; attribute : string; value : value option } -> ungrounded term
  | Fact : {
      entity : string;
      attribute : string;
      value : value;
      provenance : provenance;
      validity : validity;
    }
      -> grounded term

let raw ~(entity : string) ~(attribute : string) ~(value : value option) : ungrounded term =
  Raw { entity; attribute; value }

type grounding_failure =
  | Missing_field of string

type stale = Stale_since of float

type proof_of_currency = { checked_at : float }

(* ground : Term[Ungrounded] -> Provenance -> Validity ->
            Result<Term[Grounded], GroundingFailure>   (ADR-0019) *)
let ground (Raw { entity; attribute; value } : ungrounded term) (provenance : provenance)
    (validity : validity) : (grounded term, grounding_failure) result =
  if entity = "" then Error (Missing_field "entity")
  else if attribute = "" then Error (Missing_field "attribute")
  else
    match value with
    | None | Some (Str "") -> Error (Missing_field "value")
    | Some ((Str _ | Num _ | Bool _) as value) ->
        Ok (Fact { entity; attribute; value; provenance; validity })

(* is_current : Term[Grounded] -> Timestamp -> Result<ProofOfCurrency, Stale>
   (ADR-0018, corrected to match ADR-0019's signature tonight) *)
let is_current (term : grounded term) (now : float) : (proof_of_currency, stale) result =
  match term with
  | Fact { validity; _ } -> (
      match validity.valid_until with
      | Some vu when now > vu -> Error (Stale_since vu)
      | _ -> Ok { checked_at = now })

let describe_grounded (term : grounded term) : string =
  match term with
  | Fact { entity; attribute; value; provenance; _ } ->
      Printf.sprintf "%s.%s = %s (asserted_by=%s, class=%s)" entity attribute
        (string_of_value value) provenance.asserted_by
        (provenance_class_to_string provenance.provenance_class)

(* Accessors, not the [Fact] constructor itself, are what core.mli exposes
   to callers outside this module -- [Fact] and [proof_of_currency]'s
   field are hidden there, so [ground]/[is_current] become the ONLY way
   to produce a value of either type, not just the documented way. *)
let fact_entity (Fact { entity; _ } : grounded term) = entity
let fact_attribute (Fact { attribute; _ } : grounded term) = attribute
let fact_value (Fact { value; _ } : grounded term) = value
