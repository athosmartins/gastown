#!/usr/bin/env bash
# gate-done-bead-resolution.selftest.sh (ga-dx5, ga-zzdph; ported by ga-h92i9z3.2)
#
# Proves the bead_id resolution in scripts/gate-done.sh (Step 2). The root bug (ga-dx5):
# a session-based lookup returns the FIRST in_progress bead (often a sling/task bead from
# the gate-dispatcher), NOT the owning story bead. The dispatcher then strips story:in-flight
# from the wrong bead and the lane slot never frees. ga-zzdph added the crew/<name>/<bead>
# convention and the resolve-gate (a bead-SHAPED token counts only if it is a real bead).
#
# PORT NOTE (ga-h92i9z3.2). The bash of /gate-done moved from commands/gate-done.md to
# scripts/gate-done.sh. The previous copy of this test lived in the root-level packs/ tree
# (orphan, ga-47sl: the pre-push hook refuses edits there), read the command text, and would
# have gone red (1 -> 6 asserts) once the text stopped carrying code. This file is the live
# replacement, in the city's own packs/ tree. Two changes beyond the retarget:
#   * sections (i)-(iv) no longer run a hand-copied replica of the extraction. They cut the
#     REAL Step 2 block out of the script and run it with a stub `bd`/`gc`, so a change to the
#     script moves these results (the replica had already drifted: it knew nothing of the
#     dotted sub-bead ids or the full-token check, and would have kept passing).
#   * the drift guards of (v) read the script with comment lines removed, so a phrase that only
#     occurs in a comment or a table cannot satisfy them, and an "X is gone" assert first proves
#     the file is the code (otherwise it could not fail).
#
# Covers:
#   (i)    Branch-name extraction is PRIMARY: <prefix>/<ID>-* -> ID (not the sling bead)
#   (i-crew)/(bug1)/(bug2) crew/<name>/<bead> routing, dashed agent names, bead-shaped slugs
#   (ii)   Bare branch (no embedded bead-id) -> empty (falls through to story:in-flight lookup)
#   (iii)  FAIL CLOSED: the real fail-closed block aborts with exit 1 on an empty BEAD_ID
#   (iv)   The real case from ga-dx5: sling + story bead, branch fix/ga-dx5-* -> the story bead
#   (v)    Source drift-guards on the script's code
#
# GATE_DONE_SCRIPT=<path> points the test at another copy of the script (used to prove the
# test fails when the code is broken). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE_DONE="${GATE_DONE_SCRIPT:-$SELF_DIR/../../../scripts/gate-done.sh}"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

if [ ! -f "$GATE_DONE" ]; then
  bad "gate-done.sh not found at $GATE_DONE"
  echo "  PASS=$PASS  FAIL=$FAIL"; echo "  RESULT: FAIL"; exit 1
fi

# ── Cut the real blocks out of the script ───────────────────────────────────────
# Step 2 branch->bead block: from its first statement up to (not including) the SECONDARY
# lookup comment. An absent anchor yields an EMPTY block, which is a hard failure below,
# never "resolved to empty".
RESOLVE_BLOCK=$(awk '
  !on && /^_BRANCH_SEG=""$/ { on=1 }
  on && /^# SECONDARY:/ { exit }
  on { print }
' "$GATE_DONE")
# FAIL CLOSED block: from its comment to the first column-0 `fi`.
FAILCLOSED_BLOCK=$(awk '
  !on && /^# FAIL CLOSED:/ { on=1 }
  on { print }
  on && /^fi$/ { exit }
' "$GATE_DONE")

# ── Stub city DB ───────────────────────────────────────────────────────────────
# Only these ids are "real" beads. `bd -C <path> show <id> [--json]` succeeds only for them;
# `gc rig list` reports no extra rigs, so the city store is the only place to look.
CITY_DB_BEADS=" ga-dx5 ga-abc wa-x1y2 ga-0c42e wa-rlzo gt-nqqa3 dc-0jex ga-nkkku ga-story1 "

# resolve <branch> — run the REAL Step 2 block under the stubs, print BEAD_ID.
resolve() {
  local branch="$1"
  (
    BRANCH="$branch"; BEAD_ID=""; GC_CITY_PATH=/nonexistent-city; CITY_DB="$CITY_DB_BEADS"
    bd() {
      local id
      [ "${1:-}" = "-C" ] && shift 2
      [ "${1:-}" = "show" ] || return 1
      id="${2:-}"
      case "$CITY_DB" in
        *" $id "*) [ "${3:-}" = "--json" ] && printf '[{"id":"%s"}]\n' "$id"; return 0 ;;
      esac
      return 1
    }
    gc() { printf '{"rigs":[]}\n'; }
    eval "$RESOLVE_BLOCK" >/dev/null 2>&1
    printf '%s' "${BEAD_ID:-}"
  )
}

# expect <branch> <expected> <label> — expected "" means "resolves to nothing (fallback runs)"
expect() {
  local branch="$1" want="$2" label="$3" got
  got=$(resolve "$branch")
  if [ "$got" = "$want" ]; then ok "$label"
  else bad "$label — expected '${want:-<empty>}', got '${got:-<empty>}'"; fi
}

echo "── (0) the real Step 2 / fail-closed blocks were found in $GATE_DONE ──"
if [ -n "$RESOLVE_BLOCK" ] && printf '%s' "$RESOLVE_BLOCK" | grep -q 'crew/\*/\*)'; then
  ok "Step 2 branch->bead block cut out ($(printf '%s\n' "$RESOLVE_BLOCK" | wc -l | tr -d ' ') lines)"
else
  bad "could not cut the Step 2 branch->bead block out of the script (anchor changed?) — nothing below is meaningful"
fi
if [ -n "$FAILCLOSED_BLOCK" ] && printf '%s' "$FAILCLOSED_BLOCK" | grep -q 'exit 1'; then
  ok "FAIL CLOSED block cut out"
else
  bad "could not cut the FAIL CLOSED block out of the script (anchor changed?) — section (iii) is meaningless"
fi

echo "── (i) Branch-name extraction: PRIMARY path ──"
expect "fix/ga-dx5-gate-done-bead-id-resolution" "ga-dx5" "fix/<ID>-desc -> ga-dx5"
expect "feat/ga-abc-new-feature"                 "ga-abc" "feat/<ID>-desc -> ga-abc"
expect "chore/wa-x1y2-cleanup"                   "wa-x1y2" "chore/<ID>-desc -> wa-x1y2"

echo "── (i-crew) ga-zzdph: crew/<name>/<bead-id> convention (bead in 3rd segment) ──"
expect "crew/mila/ga-0c42e"            "ga-0c42e" "crew/<name>/<ID> -> ga-0c42e (the incident branch)"
expect "crew/mila/ga-0c42e-painel-ui"  "ga-0c42e" "crew/<name>/<ID>-desc -> ga-0c42e"
expect "crew/batista/wa-rlzo"          "wa-rlzo"  "crew/<name>/<ID> -> wa-rlzo (same-DB case still works)"

echo "── (i-crew-bug2) ga-zzdph round-1 issue 2: dashed agent name is NOT the bead ──"
expect "crew/gastown-dog-3/gt-nqqa3"   "gt-nqqa3" "crew/gastown-dog-3/gt-nqqa3 -> gt-nqqa3 (dashed name isolated)"
expect "crew/foo-bar/ga-0c42e"         "ga-0c42e" "crew/foo-bar/ga-0c42e -> ga-0c42e (name never considered)"

echo "── (i-crew-bug1) ga-zzdph round-1 issue 1: bead-SHAPED slug must NOT strand work ──"
# The 3rd segment is a descriptive slug whose leading token is bead-SHAPED but is NOT a real
# bead. Returned non-empty it would SKIP the story:in-flight fallback and strand the
# submission; the resolve-gate must turn it into empty so the fallback runs.
for B in "crew/thies/fix-skip-unchanged-on-error" "crew/thies/pbh-timeout-fix" "crew/build/gate-delivery-ntfy-fixes"; do
  expect "$B" "" "$B -> empty (bead-shaped slug doesn't resolve -> fallback preserved)"
done
expect "crew/qa/dc-0jex"  "dc-0jex" "crew/qa/dc-0jex -> dc-0jex (resolves -> authoritative)"
expect "crew/qa/dc-fake9" ""        "crew/qa/dc-fake9 -> empty (bead-shaped but unresolved -> fallback)"
expect "crew/mila/nobeadhere" ""    "crew/<name>/<no-dash-slug> -> empty (name not mistaken for bead)"

echo "── (ii) Bare branch: no embedded bead-id -> empty (story:in-flight lookup takes over) ──"
expect "fix/just-a-description-no-id" "" "bare-desc branch -> empty"
expect "main"                         "" "main branch -> empty"

echo "── (iii) FAIL CLOSED: the real block aborts when BEAD_ID is empty ──"
_run_failclosed() {
  # $1 = BEAD_ID. Prints the block's output, exits with the block's own status.
  ( BEAD_ID="$1"; BRANCH="fix/just-a-desc"; eval "$FAILCLOSED_BLOCK"; echo "FELL-THROUGH" )
}
OUT=$(_run_failclosed ""); RC=$?
if [ "$RC" -eq 1 ] && ! printf '%s' "$OUT" | grep -q FELL-THROUGH && printf '%s' "$OUT" | grep -q 'Marker NOT created'; then
  ok "empty bead_id -> exit 1 with 'Marker NOT created' (no marker written)"
else
  bad "empty bead_id should abort with exit 1 and say 'Marker NOT created' (rc=$RC, out: $(printf '%s' "$OUT" | head -2 | tr '\n' ' '))"
fi
OUT=$(_run_failclosed "ga-dx5"); RC=$?
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q FELL-THROUGH; then
  ok "resolved bead_id -> passes the fail-closed guard"
else
  bad "resolved bead_id should pass the fail-closed guard (rc=$RC)"
fi

echo "── (iv) THE REAL ga-dx5 CASE: session has sling + story bead; branch wins ──"
# The builder holds ga-0uyo (sling, task, no story:in-flight) AND ga-dx5 (the story). A naive
# session lookup returns the sling bead first; the branch is the PRIMARY source and names
# the story. The sling id is not a bead of the stub city, so it can only come from a lookup.
SLING_BEAD="ga-0uyo"; STORY_BEAD="ga-dx5"
GOT=$(resolve "fix/ga-dx5-some-description")
[ "$GOT" = "$STORY_BEAD" ] && ok "branch fix/ga-dx5-* -> STORY bead $STORY_BEAD" \
  || bad "expected $STORY_BEAD from the branch, got '${GOT:-<empty>}'"
[ "$GOT" != "$SLING_BEAD" ] && ok "branch extraction never returns the sling bead $SLING_BEAD" \
  || bad "branch extraction must not return the sling bead"

echo "── (v) Source drift-guards (comments stripped: only CODE can satisfy them) ──"
CODE=$(grep -vE '^[[:space:]]*#' "$GATE_DONE")
has()  { printf '%s\n' "$CODE" | grep -qF -- "$1"; }
hasre(){ printf '%s\n' "$CODE" | grep -qE -- "$1"; }

# Precondition for every "X is gone" assert below: the file is the code, not a stub.
if [ "$(printf '%s\n' "$CODE" | grep -c 'BEAD_ID')" -ge 10 ] && has 'bd -C "$GC_CITY_PATH" list' && has 'type:quality-gate-marker'; then
  ok "the file carries the gate-done code (BEAD_ID logic, bd list, marker labels)"
  IS_CODE=1
else
  bad "the file does not look like the gate-done code — the absence asserts below would pass vacuously"
  IS_CODE=0
fi

has "grep -oE '^[^/]+/[a-z]{2,8}-[a-z0-9]" \
  && ok "gate-done uses branch-name PRIMARY extraction (grep -oE on <prefix>/<bead>)" \
  || bad "gate-done missing branch-name primary extraction"

hasre '^[[:space:]]*crew/\*/\*\)[[:space:]]*$' \
  && ok "gate-done routes crew/*/* to a dedicated case clause (ga-zzdph issue 2)" \
  || bad "gate-done missing crew/*/* case clause (ga-zzdph regression)"

has '_CREW_SEG=${BRANCH#crew/*/}' \
  && ok "gate-done isolates the crew 3rd segment before extraction (ga-zzdph issue 2)" \
  || bad "gate-done missing crew 3rd-segment isolation (ga-zzdph regression)"

# ga-zzdph issue 1: the token is authoritative ONLY if it resolves in a bead store.
has 'bd -C "$GC_CITY_PATH" show "$BEAD_ID"' && has 'does not resolve to a real bead' \
  && ok "gate-done resolve-gates the parsed token before trusting it (ga-zzdph issue 1)" \
  || bad "gate-done missing the resolve-gate on the parsed bead token (ga-zzdph regression: slug strands work)"

hasre '(^|[[:space:]])--label story:in-flight([[:space:]]|$)' \
  && ok "gate-done filters the secondary lookup by the story:in-flight label" \
  || bad "gate-done missing the story:in-flight label filter in the fallback lookup"

has 'Cannot resolve owning story bead' && hasre '^[[:space:]]*exit 1$' \
  && ok "gate-done has the fail-closed abort (message + exit 1)" \
  || bad "gate-done missing the fail-closed abort"

has 'Marker NOT created' \
  && ok "gate-done reports 'Marker NOT created' on fail-closed" \
  || bad "gate-done missing 'Marker NOT created' message"

# The :-unknown fallback is the fail-OPEN sentinel — it must be GONE (vacuous without IS_CODE).
if printf '%s\n' "$CODE" | grep -qF 'BEAD_ID:-unknown'; then
  bad "gate-done STILL contains \${BEAD_ID:-unknown} fail-open fallback — the bug is not fixed"
elif [ "$IS_CODE" = 1 ]; then
  ok "gate-done no longer contains \${BEAD_ID:-unknown} fail-open fallback"
else
  bad "cannot judge the \${BEAD_ID:-unknown} absence: the file is not the code"
fi

has 'bead_id: $BEAD_ID' \
  && ok "gate-done marker body uses \$BEAD_ID (not a fallback)" \
  || bad "gate-done marker body should use \$BEAD_ID directly"

echo "──────────────────────────────────────────"
echo "  PASS=$PASS  FAIL=$FAIL"
if [ "$FAIL" = 0 ]; then echo "  RESULT: PASS"; exit 0; else echo "  RESULT: FAIL"; exit 1; fi
