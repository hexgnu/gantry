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

(* Fractional parts longer than this are rejected by [decimal_of_string].
   The mantissa is already bounded by native-int parsing (at most 19
   significant digits, |mantissa| < 2^62), so the cap is not what makes
   comparison safe -- [decimal_compare] below is digit-exact and never
   rescales arithmetically. The cap exists to bound wire input: without
   it a 10k-digit fractional part is an accepted scale, and every
   consumer of the decimal (serialization, padding, the old pow10
   rescale) pays for it. 9 digits is sub-nanofoot precision for the
   measurements this gate exists to judge. *)
let max_scale = 9

let is_digits (s : string) : bool =
  s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

(* Strict grammar: -?[0-9]+(.[0-9]+)? -- digits are required on BOTH
   sides of the dot, so "1.", ".5", "-.5" are rejected along with the
   int_of_string extras ("0x1A", "1_0", leading '+', spaces). The old
   parser took anything [int_of_string_opt] took, so "0xFF" was a legal
   measurement. The sign stays attached through [int_of_string_opt] so
   "-9223372036854775808" (min_int) still parses, and native-int
   parsing is what rejects mantissa overflow. *)
let decimal_of_string (s : string) : decimal option =
  let int_part, frac_part =
    match String.index_opt s '.' with
    | None -> (s, "")
    | Some i -> (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1))
  in
  let sign, int_digits =
    if String.length int_part > 0 && int_part.[0] = '-' then
      ("-", String.sub int_part 1 (String.length int_part - 1))
    else ("", int_part)
  in
  if not (is_digits int_digits) then None
  else if String.contains s '.' && not (is_digits frac_part) then None
  else if String.length frac_part > max_scale then None
  else
    Option.map
      (fun mantissa -> { mantissa; scale = String.length frac_part })
      (int_of_string_opt (sign ^ int_digits ^ frac_part))

(* The magnitude of [d] as digit strings split at the decimal point:
   (integer digits, fraction digits). Never negates the mantissa --
   only strips the '-' from its decimal rendering -- so it is exact
   for min_int, where [abs] silently returns a negative number. *)
let split_magnitude (d : decimal) : string * string =
  let s = string_of_int d.mantissa in
  let digits = if d.mantissa < 0 then String.sub s 1 (String.length s - 1) else s in
  let digits =
    if String.length digits <= d.scale then String.make (d.scale - String.length digits + 1) '0' ^ digits
    else digits
  in
  let cut = String.length digits - d.scale in
  (String.sub digits 0 cut, String.sub digits cut d.scale)

(* Digit-exact comparison: sign first, then integer digits (by length,
   then lexicographically -- valid because [split_magnitude]'s integer
   part never has a leading zero unless it is exactly "0"), then
   fraction digits right-padded to a common width. No multiplication,
   so no rescale overflow: the old [mantissa * pow10 (dscale)] wrapped
   mod 2^63 and declared 4.000000000000000001 >= 14.5. This must stay
   overflow-safe on its own, not via the parse cap, because it is the
   trust boundary for any decimal however it was built. *)
let decimal_compare (a : decimal) (b : decimal) : int =
  let sa = compare a.mantissa 0 and sb = compare b.mantissa 0 in
  if sa <> sb then compare sa sb
  else if sa = 0 then 0
  else
    let ai, af = split_magnitude a and bi, bf = split_magnitude b in
    let magnitude =
      let c = compare (String.length ai) (String.length bi) in
      let c = if c <> 0 then c else String.compare ai bi in
      if c <> 0 then c
      else
        let width = max (String.length af) (String.length bf) in
        let pad f = f ^ String.make (width - String.length f) '0' in
        String.compare (pad af) (pad bf)
    in
    sa * magnitude

let string_of_decimal (d : decimal) : string =
  let sign = if d.mantissa < 0 then "-" else "" in
  let int_digits, frac_digits = split_magnitude d in
  if d.scale = 0 then sign ^ int_digits else Printf.sprintf "%s%s.%s" sign int_digits frac_digits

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

(* Why a fact is not current at a given time. The two failures are
   distinct because their repairs differ: a stale fact needs a fresh
   measurement; a not-yet-effective one (forward-dated asof) needs
   waiting, or a corrected asof. *)
type not_current =
  | Stale_since of float
  | Not_yet_effective_until of float

(* Binds the verified fact to its check-time. The representation is
   hidden in core.mli, so [is_current] below is the only constructor:
   there is no way to hold a [current_fact] whose [term] was not
   validity-checked at exactly [checked_at]. *)
type current_fact = { term : grounded term; checked_at : float }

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

(* is_current : Term[Grounded] -> Timestamp -> Result<CurrentFact, NotCurrent>
   (ADR-0018). [at] is whatever time the caller is evaluating against --
   for a replayed payload that is the recorded evaluated_at, not
   wall-clock now. The window is inclusive on both ends: asof = at is
   effective, consistent with valid_until = at being current (#64a: a
   forward-dated fact used to serve as current evidence because only
   valid_until was gated). *)
let is_current (term : grounded term) (at : float) : (current_fact, not_current) result =
  match term with
  | Fact { validity; _ } ->
      if validity.asof > at then Error (Not_yet_effective_until validity.asof)
      else (
        match validity.valid_until with
        | Some vu when at > vu -> Error (Stale_since vu)
        | _ -> Ok { term; checked_at = at })

let current_fact_term (cf : current_fact) : grounded term = cf.term
let current_fact_checked_at (cf : current_fact) : float = cf.checked_at

let describe_grounded (term : grounded term) : string =
  match term with
  | Fact { entity; attribute; value; provenance; _ } ->
      Printf.sprintf "%s.%s = %s (asserted_by=%s, class=%s)" entity attribute
        (string_of_value value) provenance.asserted_by
        (provenance_class_to_string provenance.provenance_class)

(* Accessors, not the [Fact] constructor itself, are what core.mli exposes
   to callers outside this module -- [Fact] and [current_fact]'s fields
   are hidden there, so [ground]/[is_current] become the ONLY way to
   produce a value of either type, not just the documented way. *)
let fact_entity (Fact { entity; _ } : grounded term) = entity
let fact_attribute (Fact { attribute; _ } : grounded term) = attribute
let fact_value (Fact { value; _ } : grounded term) = value
let fact_provenance (Fact { provenance; _ } : grounded term) = provenance
let fact_validity (Fact { validity; _ } : grounded term) = validity
