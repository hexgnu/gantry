(* ADR-0023's request/response envelope over pluggable reasoning
   backends (ADR-0013). Clingo is the working v1 backend; Z3 is
   enum-reserved and returns [Backend_error] until a real adapter
   exists.

   RE-ENTRY RULE (load-bearing): everything a backend returns is
   UNGROUNDED BY CONSTRUCTION. [Ok_result]'s atoms are plain strings --
   candidate facts, not [Core.grounded term]s and never
   [Core.current_fact]s. A caller that wants to trust solver output must
   lower it to [Core.raw] and pass it back through [Core.ground] /
   [Core.is_current] like any other untrusted input. This module never
   mints grounded values from solver output, and [Core]'s abstract types
   make sure nobody else can either.

   TRUST ASSUMPTION (documented per ADR-0023): the solver binary is
   resolved from [GANTRY_CLINGO_PATH] (if set and non-empty) or by PATH
   lookup for "clingo". Gantry does not verify the binary's identity;
   whoever controls that env var or PATH controls the solver. Acceptable
   for the local/CLI-first deployment (same stance as ADR-0020's MCP
   stdio surface); a hosted deployment must pin the path. A missing or
   unspawnable binary is a [Backend_error] naming the attempted path,
   never an escaped exception.

   SINGLE-PROCESS SOLVER ASSUMPTION: on timeout/cap the SIGKILL goes to
   the spawned process only, not its process group -- a solver that
   forks would leak grandchildren. True of clingo; revisit (setpgid +
   negative-pid kill) before pointing this at a forking backend. *)

type backend = Clingo | Z3
type query_kind = Satisfiability | Optimization | Assignment

(* One fact in the request envelope, carrying its provenance/validity
   annotations (ADR-0018 classes, asof/valid_until) so future adapters
   with annotation-aware semantics (e.g. PyReason, see ADR-0023 "Future
   backends") are pure adapters -- no envelope change needed. The clingo
   lowering emits entity/attribute/value/provenance_class only;
   asof/valid_until ride the envelope but are not lowered to ASP in v1
   (floats have no faithful ASP term). *)
type request_fact = {
  entity : string;
  attribute : string;
  value : Core.value;
  provenance_class : Core.provenance_class;
  asof : float;
  valid_until : float option;
}

(* The only intended way to build a [request_fact]: from evidence that
   already passed [Core.ground] + [Core.is_current]. *)
val fact_of_current : Core.current_fact -> request_fact

type request = {
  backend : backend;
  query_kind : query_kind;  (* informational for clingo v1: clingo infers
                               optimization from #minimize in [program] *)
  facts : request_fact list;
  program : string;  (* backend-native source: ASP for clingo *)
  timeout_ms : int;  (* mandatory per ADR-0023 -- no wait-indefinitely *)
}

(* ADR-0023's response envelope, payload riding the status: status=ok
   carries result (atoms/cost), backend_error/malformed_response carry
   the diagnostic. unsat_core is reserved: clingo --outf=2 emits no core
   for plain programs, so [Unsat] carries none in v1. Oversized solver
   output (> [output_cap_bytes]) maps to [Malformed_response] with a
   message naming the cap. *)
type status =
  | Ok_result of { atoms : string list; cost : int option }
  | Unsat
  | Timeout
  | Backend_error of string
  | Malformed_response of string

(* Hard cap on bytes read from the solver before it is killed --
   protects the caller from a runaway/hostile binary filling memory. *)
val output_cap_bytes : int

val solve : request -> status

(* Direct path over an already-written program file, retained for
   lib/decide/solve.ml (soundness + evidence-plan checks own their temp
   files and fact lowering). Same invocation/cap/timeout code as
   [solve]. *)
val run_clingo : program_file:string -> timeout_s:int -> status

val describe : status -> string

(* ADR-0023 wire forms, exact field names. [request_to_json]:
   backend/query_kind/facts/program/timeout_ms, fact objects as
   entity/attribute/value/provenance_class/asof/valid_until.
   [response_to_json]: status/result/unsat_core/diagnostic. *)
val request_to_json : request -> Yojson.Safe.t
val response_to_json : status -> Yojson.Safe.t

(* clingo --outf=2 stdout -> response. Exposed so tests can run it
   against canned fixtures without a live solver. Fail-closed: a missing
   or mistyped "Result" field is [Malformed_response], never a guess. *)
val response_of_clingo_json : string -> status

(* One fact lowered to the clingo fact syntax:
   gantry_fact("entity","attribute","value",provenance_class). Values
   lower uniformly through [Core.string_of_value] as quoted ASP strings
   (decimals stay exact strings, never floats -- ADR-0022). *)
val lower_fact : request_fact -> string
