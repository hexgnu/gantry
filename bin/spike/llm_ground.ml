(* The corpus callosum, live: right-brain (local LLM) output must pass
   through the left-brain gate (Core.ground + a known-attribute check)
   before it's trusted. Reads the LLM's raw response from stdin,
   including its formatting mistakes, and does NOT silently clean it
   up. A markdown-wrapped or unrecognized-attribute response is a
   decoding failure, routed to review per ADR-0014, not patched. *)

let known_attributes = [ "equipment_type"; "status"; "amount" ]

let () =
  let raw = In_channel.input_all stdin in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error msg ->
      Printf.printf "DECODE FAILURE: not strict JSON (%s)\n" msg;
      Printf.printf
        "-> routed to human review per ADR-0014, not silently parsed around\n";
      Printf.printf "raw output was:\n%s\n" raw
  | `Assoc fields -> (
      let get k =
        match List.assoc_opt k fields with Some (`String s) -> s | _ -> ""
      in
      let entity = get "entity"
      and attribute = get "attribute"
      and value = get "value" in
      Printf.printf "LLM extracted: entity=%S attribute=%S value=%S\n" entity
        attribute value;
      if not (List.mem attribute known_attributes) then (
        Printf.printf
          "GROUNDING FAILURE: attribute %S is not in the known schema (%s)\n"
          attribute
          (String.concat ", " known_attributes);
        Printf.printf
          "-> routed to human review per ADR-0014: a plausible-sounding \
           attribute name is still rejected if it's not one the schema \
           actually declares\n")
      else
        let raw_term =
          Core.raw ~entity ~attribute ~value:(Some (Core.Str value))
        in
        let provenance =
          Core.
            {
              asserted_by = "llm_decoder:deepseek-r1:7b";
              asserted_at = Unix.gettimeofday ();
              provenance_class = Llm_extracted;
            }
        in
        let validity =
          Core.{ asof = Unix.gettimeofday (); valid_until = None }
        in
        match Core.ground raw_term provenance validity with
        | Ok fact ->
            Printf.printf "GROUNDED: %s\n" (Core.describe_grounded fact)
        | Error (Core.Missing_field f) ->
            Printf.printf "GROUNDING FAILURE: missing %s\n" f)
  | _ -> Printf.printf "DECODE FAILURE: valid JSON but not an object\n"
