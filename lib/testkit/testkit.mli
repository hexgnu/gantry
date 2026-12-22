(* Shared helpers for the workspace's test executables and throwaway
   spikes. No library code may depend on it. *)

(* [check name cond] fails the test run with "FAILED: <name>" when
   [cond] is false. The one assertion-message format every test uses. *)
val check : string -> bool -> unit

(* Parse a decimal literal that the test itself guarantees is valid;
   a parse failure is a broken test, reported as "FAILED: <s> did not
   parse". *)
val decimal : string -> Core.decimal
