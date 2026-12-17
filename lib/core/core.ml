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
  supersedes : string option;
}

type validity = {
  asof : float;
  valid_until : float option;
}

(* The GADT: note there is no constructor here that lets you build a
   [grounded term] directly. The only way to get one is [ground] below. *)
type _ term =
  | Raw : { entity : string; attribute : string; value : string } -> ungrounded term
  | Fact : {
      entity : string;
      attribute : string;
      value : string;
      provenance : provenance;
      validity : validity;
    }
      -> grounded term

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
  else if value = "" then Error (Missing_field "value")
  else Ok (Fact { entity; attribute; value; provenance; validity })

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
      Printf.sprintf "%s.%s = %s (asserted_by=%s, class=%s)" entity attribute value
        provenance.asserted_by
        (match provenance.provenance_class with
        | Measured -> "measured"
        | Attested -> "attested"
        | Derived -> "derived"
        | Llm_extracted -> "llm_extracted")
