#!/bin/sh
# lint-slop: greps the tracked tree for LLM-writing residue the style rules
# (CLAUDE.md) ban: em dashes, ' -- ' dash substitutes, reviewer/task refs in
# code, session-relative prose, provenance adjectives, changelog markers.
#
# Warning policy note: OCaml builds use -warn-error +8+26+27+32..39+60 (unused
# warnings widened to errors repo-wide; the widening had zero fallout).
#
# Zero deps beyond git + grep. Exit nonzero on any hit; each hit prints
# file:line:content.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 1

fail=0
report() { # $1 = check name, $2 = hit lines (may be empty)
  if [ -n "$2" ]; then
    printf '%s\n' "$2" | sed "s/^/[$1] /"
    fail=1
  fi
}

# Scope: tracked files, minus agent config, minus this script (it quotes the
# banned phrases), minus specs/005-bench-of-benchmarks (owner's uncommitted
# work-in-progress; it graduates into lint scope when committed).
files() {
  git ls-files | grep -v \
    -e '^\.claude/' -e '^\.specify/' \
    -e '^specs/005-bench-of-benchmarks/' \
    -e '^tools/lint-slop\.sh$'
}
code_files() { files | grep -E '\.(ml|mli|py|ts|t)$'; }

# (a) literal em dash anywhere (pattern built via printf so this file stays clean)
EMDASH=$(printf '\342\200\224')
report emdash "$(files | xargs -r grep -n "$EMDASH" --)"

# (b) ' -- ' as a dash substitute in code; section-divider lines ('(* ---',
# '// ---', cram's leading '--- ') use three-plus dashes and are excluded.
report dashsub "$(code_files | xargs -r grep -n ' -- ' -- \
  | grep -v -e '(\* ---' -e '// ---' -e '^[^:]*:[0-9]*:--- ')"

# (c) reviewer refs in code
report reviewref "$(code_files | xargs -r grep -n \
  -e '(finding #' -e '(task #' -e '(CRIT #' -e '(HIGH #' -e '(MED #' -e '(LOW #' --)"

# (d) session-relative prose outside .md (docs/specs prose may legitimately
# narrate a session). Allowlisted: the shim's MCP-session domain phrases,
# where "session" names the MCP connection, not the writing session.
report session "$(files | grep -v '\.md$' | xargs -r grep -ni 'this session' -- \
  | grep -v \
    -e "this session's registered caller-channel" \
    -e "this session's own" \
    -e 'caps this session at')"

# (e) provenance adjectives
report provenance "$(files | xargs -r grep -ni -e 'human-authored' -e 'hand-authored' --)"

# (f) changelog markers in code comments
report changelog "$(code_files | xargs -r grep -ni \
  -e 'used to be' -e 'the previous version' -e 'was previously' --)"

# (g) spec/task IDs in code. Allowlisted: index.ts's FR-013/FR-008 constraint
# comments (kept deliberately in the provenance scrub: they name the wire
# contract's requirement, not a work item).
report taskid "$(code_files | xargs -r grep -n -e 'FR-' -e 'T0[0-9][0-9]' -- \
  | grep -v -e '^shim/gantry-mcp/src/index\.ts:[0-9]*:.*FR-013' \
            -e '^shim/gantry-mcp/src/index\.ts:[0-9]*:.*FR-008')"

[ "$fail" -eq 0 ] && echo 'lint-slop: ok'
exit "$fail"
