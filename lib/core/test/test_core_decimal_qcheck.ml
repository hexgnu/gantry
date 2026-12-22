(* Property tests for Core's decimal code against a test-only exact
   reference. [Core.decimal] is abstract, so each case starts from a
   generated (mantissa, scale) pair, is rendered to a string by the
   test's own formatter, and goes through [Core.decimal_of_string],
   the only constructor callers have. *)

(* 10^0 .. 10^9: scale is capped at 9 by Core.decimal_of_string, so a
   fractional remainder is < 10^9 and every product below stays exact. *)
let pow10 =
  [|
    1;
    10;
    100;
    1_000;
    10_000;
    100_000;
    1_000_000;
    10_000_000;
    100_000_000;
    1_000_000_000;
  |]

(* value = m * 10^(-s), floor-divided into (whole, frac) with
   0 <= frac < 10^s. Computed from truncating div/mod and adjusted,
   never as whole * 10^s, which would overflow near min_int. *)
let whole_and_frac (m : int) (s : int) : int * int =
  let p = pow10.(s) in
  let q = m / p and r = m mod p in
  if r < 0 then (q - 1, r + p) else (q, r)

(* Exact rational comparison of m_a*10^-s_a vs m_b*10^-s_b: compare
   floors, then the fractional remainders brought to a common scale.
   Remainders are < 10^9, the rescale factor is <= 10^9, so the
   products fit easily in a 63-bit int. *)
let reference_compare (ma, sa) (mb, sb) : int =
  let qa, ra = whole_and_frac ma sa and qb, rb = whole_and_frac mb sb in
  if qa <> qb then compare qa qb
  else
    let w = max sa sb in
    compare (ra * pow10.(w - sa)) (rb * pow10.(w - sb))

(* Test-side rendering of (m, s), deliberately not Core's serializer,
   so the round-trip property doesn't test string_of_decimal against
   itself. Strips the '-' from string_of_int's output instead of
   negating, so m = min_int is exact. *)
let decimal_string (m : int) (s : int) : string =
  let str = string_of_int m in
  let sign = if m < 0 then "-" else "" in
  let digits =
    if m < 0 then String.sub str 1 (String.length str - 1) else str
  in
  let digits =
    if String.length digits <= s then
      String.make (s - String.length digits + 1) '0' ^ digits
    else digits
  in
  if s = 0 then sign ^ digits
  else
    let cut = String.length digits - s in
    sign ^ String.sub digits 0 cut ^ "." ^ String.sub digits cut s

let mantissa_gen =
  QCheck.Gen.(
    oneof_weighted
      [
        (3, int_range (-1000) 1000);
        (3, int);
        (2, map (fun d -> max_int - d) (int_range 0 1000));
        (2, map (fun d -> min_int + d) (int_range 0 1000));
      ])

(* Scale 0..9, the whole range Core.decimal_of_string accepts. *)
let repr_gen = QCheck.Gen.(pair mantissa_gen (int_range 0 9))

let repr : (int * int) QCheck.arbitrary =
  QCheck.make
    ~print:(fun (m, s) ->
      Printf.sprintf "%s (m=%d s=%d)" (decimal_string m s) m s)
    repr_gen

let parse_repr (m, s) =
  match Core.decimal_of_string (decimal_string m s) with
  | Some d -> d
  | None ->
      failwith
        (Printf.sprintf "generated decimal %S did not parse"
           (decimal_string m s))

let sign (n : int) : int = compare n 0

let prop_compare_matches_rational_reference =
  QCheck.Test.make
    ~name:"decimal_compare agrees with the exact rational reference" ~count:3000
    (QCheck.pair repr repr) (fun (a, b) ->
      sign (Core.decimal_compare (parse_repr a) (parse_repr b))
      = sign (reference_compare a b))

let prop_compare_antisymmetric =
  QCheck.Test.make ~name:"decimal_compare is antisymmetric" ~count:1000
    (QCheck.pair repr repr) (fun (a, b) ->
      sign (Core.decimal_compare (parse_repr a) (parse_repr b))
      = -sign (Core.decimal_compare (parse_repr b) (parse_repr a)))

let prop_round_trip =
  QCheck.Test.make ~name:"decimal_of_string (string_of_decimal d) = Some d"
    ~count:2000 repr (fun r ->
      let d = parse_repr r in
      Core.decimal_of_string (Core.string_of_decimal d) = Some d)

let () =
  let suite =
    [
      prop_compare_matches_rational_reference;
      prop_compare_antisymmetric;
      prop_round_trip;
    ]
  in
  let errors = QCheck_runner.run_tests ~verbose:true suite in
  if errors > 0 then exit 1
