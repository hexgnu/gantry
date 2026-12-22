(* Example-based regressions for Core's decimal code: the rescale
   overflow that declared 4.000000000000000001 >= 14.5, the
   int_of_string literal grammar ("0xFF" was a legal measurement), the
   unbounded-scale stack overflow, and string_of_decimal's min_int sign
   bug ("--..."), which mattered because the factlog durably serializes
   Num values through it. *)

let check name cond = if not cond then failwith (Printf.sprintf "FAILED: %s" name)

let decimal s =
  match Core.decimal_of_string s with
  | Some d -> d
  | None -> failwith (Printf.sprintf "FAILED: %S did not parse" s)

let rejected s = Core.decimal_of_string s = None

let () =
  (* REGRESSION (overflow exploit): the recorded exploit value has an
     18-digit fractional part. The parse cap kills it outright, so the
     cross-scale multiply that wrapped mod 2^63 can never be reached
     from the wire. *)
  check "exploit value 4.000000000000000001 is rejected at parse"
    (rejected "4.000000000000000001");

  (* REGRESSION (overflow at legal scales): compare must be exact even
     where the old mantissa * pow10 rescale wrapped. max_int at scale 0
     vs scale 9 forced a *10^9 rescale under the old code. *)
  check "max_int > 0.000000001 (old rescale wrapped here)"
    (Core.decimal_compare (decimal "4611686018427387903") (decimal "0.000000001") > 0);
  check "min_int < -0.000000001 (negative mirror)"
    (Core.decimal_compare (decimal "-4611686018427387904") (decimal "-0.000000001") < 0);
  check "4.000000001 < 14.5 (in-cap fractional compare)"
    (Core.decimal_compare (decimal "4.000000001") (decimal "14.5") < 0);

  (* REGRESSION (literal grammar): int_of_string's extras are gone. *)
  check "0x1A rejected" (rejected "0x1A");
  check "0o17 rejected" (rejected "0o17");
  check "0b101 rejected" (rejected "0b101");
  check "1_0.5 rejected" (rejected "1_0.5");
  check "0xFF rejected (recorded exploit)" (rejected "0xFF");
  check "0x10 rejected (recorded exploit)" (rejected "0x10");
  check "empty string rejected" (rejected "");
  check "lone dot rejected" (rejected ".");
  check "lone minus rejected" (rejected "-");
  (* DECISION: digits are required on BOTH sides of the dot. "1." and
     ".5" are rejected -- a compliance gate should demand the canonical
     spelling, not guess at shorthand. (".5" and "-.5" parsed before.) *)
  check "trailing dot \"1.\" rejected" (rejected "1.");
  check "leading dot \".5\" rejected" (rejected ".5");
  check "\"-.5\" rejected" (rejected "-.5");
  check "double dot rejected" (rejected "1.2.3");
  check "explicit plus rejected" (rejected "+5");
  check "internal minus rejected" (rejected "1-2");
  check "whitespace rejected" (rejected " 1");

  (* Values that must keep parsing. *)
  check "plain integer parses" (Core.decimal_compare (decimal "14") (decimal "14.0") = 0);
  check "negative fraction parses" (Core.decimal_compare (decimal "-0.5") (decimal "-0.50") = 0);
  check "zero across scales" (Core.decimal_compare (decimal "0") (decimal "0.00") = 0);
  check "negative zero equals zero" (Core.decimal_compare (decimal "-0.0") (decimal "0") = 0);
  check "leading zeros parse" (Core.decimal_compare (decimal "007.50") (decimal "7.5") = 0);

  (* REGRESSION (min_int sign bug): the old serializer went through
     [abs], which is a no-op-with-wrong-sign at min_int and printed
     "--...". These exact strings are what the factlog writes to disk,
     so they must round-trip. *)
  check "min_int at scale 0 round-trips"
    (Core.string_of_decimal (decimal "-4611686018427387904") = "-4611686018427387904");
  check "min_int mantissa at scale 3 serializes with one sign"
    (Core.string_of_decimal (decimal "-4611686018427387.904") = "-4611686018427387.904");
  check "min_int mantissa at scale 3 round-trips"
    (Core.decimal_of_string (Core.string_of_decimal (decimal "-4611686018427387.904"))
    = Some (decimal "-4611686018427387.904"));
  check "sub-1 fraction round-trips" (Core.string_of_decimal (decimal "0.05") = "0.05");
  check "trailing zeros survive the round trip" (Core.string_of_decimal (decimal "1.50") = "1.50");

  (* REGRESSION (unbounded recursion / DoS): a wire-sized fractional
     part must be a cheap rejection, not a stack overflow. *)
  check "10k-digit fraction is rejected"
    (rejected ("1." ^ String.make 10_000 '9'));
  check "10k-digit integer part is rejected (int_of_string range)"
    (rejected (String.make 10_000 '9'));

  print_endline "OK: all core decimal regression assertions passed"
