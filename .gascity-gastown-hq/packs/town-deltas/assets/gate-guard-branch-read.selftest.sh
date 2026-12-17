#!/usr/bin/env bash
# gate-guard-branch-read.selftest.sh (ga-gn8qv3eg, gate round 2 — the reviewer's blocking issue 1)
#
# CLASS (error-vs-empty): the guard's branch lookups. GAP-1 (rig scan and HQ sweep) and GAP-2 ask origin whether a bead's branch exists
# (`git ls-remote origin <pattern>`), fall back to this clone's own remote-tracking ref (`git for-each-ref`), and GAP-2 also reads the
# commit subjects of origin/main (`git log`). Round 1 made those reads survive `set -e` with `|| VAR=""`, which folded "origin could not be
# asked" (ls-remote rc 128, empty output) into "no such branch" (rc 0, empty output). The two answers feed OPPOSITE decisions:
#   GAP-1  no branch + owner gone    → strip story:in-flight and re-queue the bead (gap1_never_branched_action → strip:no-branch)
#   GAP-2  fix not seen on a branch  → re-arm gate:needs-fix + needs-remerge (the Pilot sends a second builder)
# so a read that FAILED has to land on the inert side: skip that bead this sweep, change no label, ask again next sweep. The lint of
# gate-guard-unguarded-reads only proves a line no longer kills the round; THIS file proves what the round decides next.
#
# The call sites are inline code of the guard's top-level flow (GC_CITY is fixed in the file: the guard cannot be run against a fake
# city), so each region is cut out by its SELFTEST-EXTRACT markers and run in its OWN bash process under the guard's own options
# (set -euo pipefail), with `bd` and the label-writing helpers replaced by stubs that record what was written. `git` is a stub that answers
# as the scenario says (sections R, H, G), or the REAL git against throwaway repositories (section X: it proves the premise itself —
# no match is rc 0 + empty output, an unreachable origin is rc 128 + empty output — and that the new form behaves under `set -e`).
# A scenario passes only if the region neither died nor did anything it should not have done.
#
#   gap1-rig-branch      GAP-1, rig scan (Step 0c.1 over the rigs' own DBs)
#   gap1-hq-branch       GAP-1, HQ sweep
#   gap2-branch-verdict  GAP-2, the free:pass-stranded arm: branch search, direct-commit search, verdict, and the arm that acts on it
#   the pure verdict     classify_gap2_bugtask_verdict with the read-failed input
#
# Usage: bash gate-guard-branch-read.selftest.sh      GATE_BR_GUARD=<other copy> bash ...   (A/B against the code before the fix)
#        GATE_BR_BASH=/bin/bash bash ...               (the regions run under that bash: launchd starts the guard with the REAL /bin/bash 3.2, see
#                                                       gate-guard-bash32-syntax-check.selftest.sh, ga-7dx2vw; the default is the `bash` on PATH)
# bash 3.2 safe: no arrays, no mapfile. Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_BR_GUARD:-$SELF_DIR/quality-gate-guard.sh}"
BASH_BIN="${GATE_BR_BASH:-bash}"
[ -f "$GUARD" ] || { echo "FATAL: guard not found at $GUARD"; exit 1; }
command -v git >/dev/null 2>&1 || { echo "FATAL: git not found"; exit 1; }
echo "== gate-guard-branch-read.selftest (ga-gn8qv3eg, branch reads are three-state) =="

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — expected to find [$3]; the last lines were:"; printf '%s\n' "$2" | tail -n 6 | cut -c1-220 | sed 's/^/      | /' ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 — found [$3] (it must not be there):"; printf '%s\n' "$2" | grep -F -- "$3" | head -n 3 | cut -c1-220 | sed 's/^/      | /' ;; *) ok "$1" ;; esac; }
eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — expected [$3], got [$(printf '%s' "$2" | head -c 260 | tr '\n' '|')]"; fi; }

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-br.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT

extract() { sed -n "/# SELFTEST-EXTRACT ${1}: BEGIN/,/# SELFTEST-EXTRACT ${1}: END/p" "$GUARD" | sed '1d;$d'; }
for R in gap1-rig-branch gap1-hq-branch gap2-branch-verdict; do
  extract "$R" > "$T/$R.region"
  # vazio (no markers, or nothing between them) → FATAL: running an empty region would pass every scenario for the wrong reason
  [ -s "$T/$R.region" ] || { echo "FATAL: the SELFTEST-EXTRACT $R region is missing or empty in $GUARD"; exit 1; }
done

# ── the stubs every region runs against ────────────────────────────────────────────────────────────────────────────────────────────────────
# SCN_* come from the scenario. git answers by sub-command; every ls-remote / for-each-ref / log call is appended to $SCN_CALLS (a FILE: the
# lookups run in command substitutions, whose variables do not come back). rc 128 + a fatal: line on stderr is what git really does when
# origin is unreachable. SCN_REALGIT=1 hands every git call to the real git (section X). SCN_LS_ONLY=<pattern>: ls-remote finds something
# only for that one pattern, whatever SCN_LS says for the others (they answer "none").
cat > "$T/stubs.sh" <<'STUBS'
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
err()  { echo "ERR: $*"; }
bd() { echo "bd $*" >> "$SCN_CALLS"; return 0; }
_gap1_ensure_lifecycle_backstop() { echo "BACKSTOP $*" >> "$SCN_CALLS"; return 0; }
gap2_query_active_markers() { echo '[]'; }
gap2_marker_for_bead() { return 0; }
gap2_apply_pass_verdict() { echo "CLOSE $*" >> "$SCN_CALLS"; return 0; }
gap2_arm_needs_remerge() { echo "REARM $*" >> "$SCN_CALLS"; return 0; }
gap2_wait_active_marker() { echo "WAIT $*" >> "$SCN_CALLS"; return 0; }
if [ -z "${SCN_REALGIT:-}" ]; then guard_content_merged() { return "${SCN_CONTENT_RC:-1}"; }; fi
git() {
  local sub="${3:-}" mode
  if [ -n "${SCN_REALGIT:-}" ]; then
    case "$sub" in ls-remote|for-each-ref) echo "git $sub ${*:4}" >> "$SCN_CALLS" ;; esac
    command git "$@"
    return $?
  fi
  case "$sub" in
    ls-remote)
      echo "git ls-remote ${*:4}" >> "$SCN_CALLS"
      mode="${SCN_LS:-none}"
      if [ -n "${SCN_LS_ONLY:-}" ] && [ "${5:-}" != "$SCN_LS_ONLY" ] && [ "$mode" = "found" ]; then mode=none; fi
      case "$mode" in
        found) printf '%s\trefs/heads/fix/ga-x\n' "$SCN_LS_SHA"; return 0 ;;
        none)  return 0 ;;
        down)  echo "fatal: unable to access 'https://example.invalid/repo.git/': Could not resolve host" >&2; return 128 ;;
      esac ;;
    for-each-ref)
      echo "git for-each-ref ${*:4}" >> "$SCN_CALLS"
      case "${SCN_REF:-none}" in
        found) printf '%s\n' "$SCN_REF_SHA"; return 0 ;;
        none)  return 0 ;;
        fail)  echo "fatal: not a git repository" >&2; return 128 ;;
      esac ;;
    fetch)      return "${SCN_FETCH_RC:-0}" ;;
    rev-parse)  printf '%s\n' "${SCN_MAIN_SHA:-}"; return 0 ;;
    merge-base) return "${SCN_ANCESTOR_RC:-1}" ;;
    log)
      case "$*" in
        *--format=%H*)
          echo "git log LIST" >> "$SCN_CALLS"
          case "${SCN_LOGLIST:-none}" in
            some) printf '%s\n' "$SCN_CAND_SHA"; return 0 ;;
            none) return 0 ;;
            fail) echo "fatal: bad object origin/main" >&2; return 128 ;;
          esac ;;
        *--format=%s*)
          echo "git log SUBJECT" >> "$SCN_CALLS"
          case "${SCN_SUBJ:-ok}" in
            ok)   printf '%s\n' "${SCN_SUBJ_TEXT:-chore: nothing to do with it}"; return 0 ;;
            fail) echo "fatal: bad object" >&2; return 128 ;;
          esac ;;
      esac ;;
  esac
  echo "git STUB: unexpected call: $*" >&2
  return 99
}
STUBS

# ── what each region reads from the rest of the guard (set by the code ABOVE the region in the real file) ────────────────────────────────────
# SCN_CITY / SCN_BEAD only matter in section X (real repositories); the stubs ignore the path.
cat > "$T/gap1-rig-branch.vars" <<'VARS'
RIGSCAN_CITY="${SCN_CITY:-/nonexistent/rig}"
RIGSCAN_OI_ID="${SCN_BEAD:-ga-abc123}"
RIGSCAN_OI_SHOW="{\"id\":\"$RIGSCAN_OI_ID\",\"assignee\":\"\"}"
RIGSCAN_OI_ASSIGNEE=""
RIGSCAN_SESSION_JSON=""
VARS
cat > "$T/gap1-hq-branch.vars" <<'VARS'
GC_CITY="${SCN_CITY:-$GC_CITY}"
OI_ID="${SCN_BEAD:-ga-abc123}"
OI_SHOW="{\"id\":\"$OI_ID\",\"assignee\":\"\"}"
OI_ASSIGNEE=""
SESSION_JSON=""
G1_CITY_GIT_READY=1
VARS
cat > "$T/gap2-branch-verdict.vars" <<'VARS'
GC_CITY="${SCN_CITY:-$GC_CITY}"
SC_ID="${SCN_BEAD:-ga-par1}"
SLING_ID="ga-sl1"
SC_SHOW="{\"id\":\"$SC_ID\"}"
GAP2_HAS_UNTRACKED_MARKER=0
GAP2_HAS_ACTIVE_MARKER=0
GAP2_ACTIVE_HIT=""
GAP2_IS_STORY=0
VARS

# build <region> <sentinel line> → $T/<region>.sh : the guard's lib (functions), the stubs, the region's variables, the region inside a one-pass loop
# (the rig and HQ regions `continue` to the next bead; in the guard that is the loop over beads, here it ends the pass)
build() {
  {
    echo 'set -euo pipefail'
    printf 'GATE_GUARD_LIB_ONLY=1 . %q\n' "$GUARD"
    echo 'set -euo pipefail'
    cat "$T/stubs.sh" "$T/$1.vars"
    echo 'for _once in 1; do'
    cat "$T/$1.region"
    echo "$2"
    echo 'done'
    echo 'echo "SCRIPT-END"'
  } > "$T/$1.sh"
}
build gap1-rig-branch      '  echo "FELL-THROUGH tip=${RIGSCAN_BRANCH_SHA:-}"'
build gap1-hq-branch       '  echo "FELL-THROUGH tip=${OI_BRANCH_SHA:-}"'
build gap2-branch-verdict  '  echo "FELL-THROUGH verified=${GAP2_MERGE_VERIFIED:-}"'

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SHA_C="cccccccccccccccccccccccccccccccccccccccc"
SHA_D="dddddddddddddddddddddddddddddddddddddddd"
SHA_E="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
G1_BEAD="ga-abc123"   # the bead id the GAP-1 regions run with (the default of their .vars files); its LAST of 16 patterns is refs/heads/crew/*/<id>-*

# run <region> [VAR=value ...] → OUT (stdout+stderr of the region), RC, CALLS (what the stubs recorded), N_LS (ls-remote calls)
run() {
  local region="$1"; shift
  : > "$T/calls"
  OUT="$(env SCN_CALLS="$T/calls" SCN_MAIN_SHA="$SHA_D" "$@" "$BASH_BIN" "$T/$region.sh" 2>&1)"; RC=$?
  CALLS="$(cat "$T/calls")"
  N_LS="$(printf '%s\n' "$CALLS" | grep -c '^git ls-remote' || true)"
}
# a strip or a re-arm is anything that WRITES to a bead: bd label/comment calls, the lifecycle backstop, the needs-remerge arm, the close
wrote() { printf '%s\n' "$CALLS" | grep -E '^(bd |BACKSTOP|REARM|CLOSE|WAIT)' || true; }

# ── GAP-1, rig scan and HQ sweep: the same scenarios against both copies of the lookup ────────────────────────────────────────────────────
for R in gap1-rig-branch gap1-hq-branch; do
  case "$R" in gap1-rig-branch) P="R" ;; *) P="H" ;; esac
  echo "$P. $R"
  # the rig scan logs the tip it found; the HQ sweep hands it to the merged-check that follows the region
  tipsays() { case "$R" in gap1-rig-branch) echo "has branch tip $1" ;; *) echo "FELL-THROUGH tip=$1" ;; esac; }

  run $R SCN_LS=found SCN_LS_SHA=$SHA_A
  eq  "${P}1 the branch is on origin: the region finishes" "$RC" "0"
  has "${P}1 …and its tip is the one used" "$OUT" "$(tipsays $SHA_A)"
  eq  "${P}1 …nothing is written to any bead" "$(wrote)" ""

  run $R SCN_LS=none SCN_REF=none
  eq  "${P}2 origin answered 'no such branch' (rc 0, empty), no local ref either: the region finishes" "$RC" "0"
  has "${P}2 …and THIS is the never-branched case: the label is stripped (the one answer that is evidence)" "$CALLS" "label remove ga-abc123 story:in-flight"
  has "${P}2 …with the lifecycle backstop" "$CALLS" "BACKSTOP"
  eq  "${P}2 …after asking origin for every one of the 16 patterns" "$N_LS" "16"

  run $R SCN_LS=down SCN_REF=none
  eq  "${P}3 origin UNREACHABLE (rc 128), no local ref: the region finishes (it must not die either)" "$RC" "0"
  eq  "${P}3 …and NOTHING is written to the bead: no strip, no comment, no backstop" "$(wrote)" ""
  has "${P}3 …the skip says why, in the log" "$OUT" "read FAILED"
  eq  "${P}3 …origin is asked ONCE, not 16 times (one failure is the answer)" "$N_LS" "1"
  hasnt "${P}3 …and the bead does not go on as if a tip had been found" "$OUT" "FELL-THROUGH"

  run $R SCN_LS=down SCN_REF=found SCN_REF_SHA=$SHA_B
  eq  "${P}4 origin unreachable but this clone holds the tracking ref: the region finishes" "$RC" "0"
  eq  "${P}4 …the bead is not stripped (a branch was seen)" "$(wrote)" ""
  has "${P}4 …the local tip is the one used" "$OUT" "$(tipsays $SHA_B)"

  run $R SCN_LS=none SCN_REF=fail
  eq  "${P}5 origin says 'none' but this clone cannot be READ (for-each-ref rc 128): the region finishes" "$RC" "0"
  eq  "${P}5 …and nothing is written to the bead" "$(wrote)" ""
  has "${P}5 …the skip says why, in the log" "$OUT" "read FAILED"

  run $R SCN_LS=down SCN_REF=fail
  eq  "${P}6 both reads fail: nothing is written to the bead" "$(wrote)" ""
  has "${P}6 …the skip says why, in the log" "$OUT" "read FAILED"

  run $R SCN_LS=none SCN_REF=found SCN_REF_SHA=$SHA_C
  eq  "${P}7 origin says 'none' but the tracking ref is there (a merged branch deleted on origin): the bead is not stripped" "$(wrote)" ""
  has "${P}7 …the tracking ref's tip is the one used" "$OUT" "$(tipsays $SHA_C)"

  run $R SCN_LS=found SCN_LS_ONLY="refs/heads/crew/*/$G1_BEAD-*" SCN_LS_SHA=$SHA_E SCN_REF=fail
  eq  "${P}8 the tip shows on origin only at the LAST pattern, every local read before it failed: the region finishes" "$RC" "0"
  eq  "${P}8 …a tip that WAS seen beats the reads that failed: the bead is not skipped for them and not stripped" "$(wrote)" ""
  has "${P}8 …and that tip is the one used" "$OUT" "$(tipsays $SHA_E)"
  hasnt "${P}8 …without the failure skip" "$OUT" "read FAILED"
done

# ── GAP-2 ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "G. gap2-branch-verdict"
R=gap2-branch-verdict

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=0
eq  "G1 the parent's branch is on origin and merged: the region finishes" "$RC" "0"
has "G1 …and the parent is closed as delivered" "$CALLS" "CLOSE ga-par1"
hasnt "G1 …not re-armed" "$CALLS" "REARM"

run $R SCN_LS=none SCN_REF=none SCN_LOGLIST=none
eq  "G2 origin answered 'no such branch' and no commit on main names the bead: the region finishes" "$RC" "0"
has "G2 …and THIS is 'not delivered': needs-fix is re-armed (the one answer that is evidence)" "$CALLS" "REARM ga-par1 ga-sl1"
hasnt "G2 …not closed" "$CALLS" "CLOSE"

run $R SCN_LS=down SCN_REF=none SCN_LOGLIST=none
eq  "G3 origin UNREACHABLE (rc 128), nothing else shows the fix: the region finishes" "$RC" "0"
hasnt "G3 …and needs-fix is NOT re-armed (a read failed: 'not seen' is not 'not delivered')" "$CALLS" "REARM"
hasnt "G3 …and the parent is not closed either" "$CALLS" "CLOSE"
eq    "G3 …no write of any kind to the bead" "$(wrote)" ""
has   "G3 …the skip says why, in the log" "$OUT" "read FAILED"
eq    "G3 …origin is asked ONCE for both ids (one failure is the answer)" "$N_LS" "1"

run $R SCN_LS=down SCN_REF=none SCN_LOGLIST=some SCN_CAND_SHA=$SHA_E SCN_SUBJ=ok SCN_SUBJ_TEXT="fix(ga-par1): the fix itself"
eq  "G4 origin unreachable, but main carries a commit whose subject names the bead: the region finishes" "$RC" "0"
has "G4 …positive evidence still wins over a failed read: closed as delivered" "$CALLS" "CLOSE ga-par1"
hasnt "G4 …not re-armed" "$CALLS" "REARM"

run $R SCN_LS=none SCN_REF=none SCN_LOGLIST=some SCN_CAND_SHA=$SHA_E SCN_SUBJ=fail
eq  "G5 a candidate commit's subject cannot be READ (git log rc 128): the region finishes" "$RC" "0"
hasnt "G5 …and needs-fix is NOT re-armed" "$CALLS" "REARM"
has   "G5 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=none SCN_REF=none SCN_LOGLIST=fail
eq  "G6 the list of commits that name the bead cannot be READ (git log rc 128): the region finishes" "$RC" "0"
hasnt "G6 …and needs-fix is NOT re-armed" "$CALLS" "REARM"
has   "G6 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=none SCN_REF=fail SCN_LOGLIST=none
eq  "G7 origin says 'none' but this clone cannot be READ (for-each-ref rc 128): the region finishes" "$RC" "0"
hasnt "G7 …and needs-fix is NOT re-armed" "$CALLS" "REARM"
has   "G7 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=1 SCN_CONTENT_RC=1
eq  "G8 the branch is there and NOT merged: the region finishes" "$RC" "0"
has "G8 …needs-fix is re-armed as before (a read that ANSWERED 'not merged' is evidence)" "$CALLS" "REARM ga-par1 ga-sl1"

run $R SCN_LS=none SCN_REF=none SCN_LOGLIST=none SCN_MAIN_SHA=
eq  "G9 origin/main cannot be resolved at all: the region finishes" "$RC" "0"
hasnt "G9 …and needs-fix is NOT re-armed (the merge cannot be verified, which is not 'not delivered')" "$CALLS" "REARM"
has   "G9 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=found SCN_LS_ONLY="refs/heads/crew/*/ga-sl1-*" SCN_LS_SHA=$SHA_C SCN_REF=fail SCN_ANCESTOR_RC=0 SCN_LOGLIST=none
eq  "G10 the SLING's branch shows on origin at its last pattern, the parent's own lookups failed locally: the region finishes" "$RC" "0"
has "G10 …a merge that WAS verified closes the parent whatever else failed" "$CALLS" "CLOSE ga-par1"
hasnt "G10 …and nothing is re-armed" "$CALLS" "REARM"

# ga-gn8qv3eg, gate round 3: the commit reads of the merge check. merge-base rc 0 = ancestor, 1 = answered "not an ancestor", anything else (128:
# the tip is not in this clone) = a read that FAILED; guard_content_merged answers 0 merged, 1 not merged, 2 could not read.
run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=128 SCN_CONTENT_RC=2
eq  "G11 the tip is not in this clone (merge-base rc 128, the content check cannot read it either): the region finishes" "$RC" "0"
hasnt "G11 …and needs-fix is NOT re-armed (a second builder for a fix that may be on main)" "$CALLS" "REARM"
eq    "G11 …no write of any kind to the bead" "$(wrote)" ""
has   "G11 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=128 SCN_CONTENT_RC=1
eq  "G12 merge-base cannot read the tip (rc 128) and the content check ANSWERS 'not merged': the region finishes" "$RC" "0"
hasnt "G12 …needs-fix is NOT re-armed (one of the two reads failed)" "$CALLS" "REARM"

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=1 SCN_CONTENT_RC=2
eq  "G13 merge-base ANSWERS 'not an ancestor' but the content check cannot read the range (rc 2): the region finishes" "$RC" "0"
hasnt "G13 …needs-fix is NOT re-armed" "$CALLS" "REARM"
has   "G13 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=128 SCN_CONTENT_RC=0
eq  "G14 merge-base cannot read the tip but the content check proves it merged: the region finishes" "$RC" "0"
has "G14 …positive evidence wins over a failed read: closed as delivered" "$CALLS" "CLOSE ga-par1"
hasnt "G14 …not re-armed" "$CALLS" "REARM"

run $R SCN_LS=none SCN_REF=none SCN_LOGLIST=none SCN_FETCH_RC=1
eq  "G15 'git fetch origin main' FAILS (the local origin/main may be stale), nothing shows the fix: the region finishes" "$RC" "0"
hasnt "G15 …and needs-fix is NOT re-armed (a stale main read as truth is not 'not delivered')" "$CALLS" "REARM"
has   "G15 …the skip says why, in the log" "$OUT" "read FAILED"

run $R SCN_LS=found SCN_LS_SHA=$SHA_C SCN_ANCESTOR_RC=0 SCN_FETCH_RC=1
eq  "G16 the fetch fails but the stale origin/main already holds the tip: the region finishes" "$RC" "0"
has "G16 …a verified merge still closes the parent" "$CALLS" "CLOSE ga-par1"

# ── the pure verdict ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "V. classify_gap2_bugtask_verdict <merge_verified> <has_untracked_marker> <has_active_marker> <read_failed>"
verdict() { "$BASH_BIN" -c 'GATE_GUARD_LIB_ONLY=1 . "$1"; shift; classify_gap2_bugtask_verdict "$@"' _ "$GUARD" "$@" 2>&1; }
eq "V1 nothing verified, a read failed: skip, never keep (re-arm)"    "$(verdict 0 0 0 1)" "skip:read-failed"
eq "V2 nothing verified, every read answered: keep (re-arm), as before" "$(verdict 0 0 0 0)" "keep:merge-not-verified"
eq "V3 the legacy 3-argument call: keep, as before"                    "$(verdict 0 0 0)"   "keep:merge-not-verified"
eq "V4 merge verified wins over a failed read"                         "$(verdict 1 0 0 1)" "close:merge-verified"
eq "V5 untracked delivery wins over a failed read"                     "$(verdict 0 1 0 1)" "close:untracked-delivery"
eq "V6 an active marker wins over a failed read (wait, do not skip)"   "$(verdict 0 0 1 1)" "wait:active-marker"

# ── C. guard_content_merged: three answers (0 merged, 1 answered "not merged", 2 could not read) ───────────────────────────────────────
echo "C. guard_content_merged <main_ref> <branch_ref>"
gcm() {   # gcm <stdout of rev-list> <rc of rev-list> → the rc of guard_content_merged
  GCM_OUT="$1" GCM_RC="$2" "$BASH_BIN" -c 'GATE_GUARD_LIB_ONLY=1 . "$1"; git() { printf "%s\n" "$GCM_OUT"; return "$GCM_RC"; }; r=0; guard_content_merged m b || r=$?; echo "$r"' _ "$GUARD" 2>&1 | tail -n 1
}
eq "C1 rev-list counts 0 commits left: merged (rc 0)"                           "$(gcm 0 0)"    "0"
eq "C2 rev-list counts 3 commits left: ANSWERED not merged (rc 1)"              "$(gcm 3 0)"    "1"
eq "C3 rev-list fails (rc 128, a commit this clone does not hold): rc 2, not 'not merged'" "$(gcm '' 128)" "2"
eq "C4 rev-list prints something that is not a number: rc 2"                    "$(gcm garbage 0)" "2"
eq "C5 rev-list prints nothing at rc 0: rc 2 (empty is not '0 left')"           "$(gcm '' 0)"   "2"

# ── X. the same regions against REAL git, real repositories ─────────────────────────────────────────────────────────────────────────────
# What the stubs above ASSUME, measured: origin reachable + no such branch = rc 0, empty; origin unreachable = rc 128, empty. Fixtures:
#   origin.git  bare; main, plus fix/ga-abc123-foo (one commit ahead of main, not merged)
#   work        a clone of it (tracking refs for both)
#   dead        cloned when origin held ONLY main (so it knows origin/main and nothing of the fix branch), then its origin URL pointed nowhere
if [ -n "${GATE_BR_FAST:-}" ]; then
echo "X. real git: skipped (GATE_BR_FAST: this is a mutant's child run, the stub sections above already decide kill or survive)"
else
echo "X. real git (throwaway repositories)"
RG="$T/realgit"; mkdir -p "$RG"
gt() { git -C "$RG/$1" -c user.email=selftest@gascity.invalid -c user.name=selftest "${@:2}"; }
FIXTURE_OK=1
git init -q --bare "$RG/origin.git" >/dev/null 2>&1 || FIXTURE_OK=0
git -C "$RG/origin.git" symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || FIXTURE_OK=0
git clone -q "$RG/origin.git" "$RG/work" >/dev/null 2>&1 || FIXTURE_OK=0
if [ "$FIXTURE_OK" = "1" ]; then
  gt work symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || FIXTURE_OK=0
  echo a > "$RG/work/a"; gt work add a >/dev/null 2>&1; gt work commit -qm base >/dev/null 2>&1 || FIXTURE_OK=0
  gt work push -q origin main >/dev/null 2>&1 || FIXTURE_OK=0
  git clone -q "$RG/origin.git" "$RG/dead" >/dev/null 2>&1 || FIXTURE_OK=0
  git -C "$RG/dead" remote set-url origin "$RG/does-not-exist.git" >/dev/null 2>&1 || FIXTURE_OK=0
  gt work checkout -q -b fix/ga-abc123-foo >/dev/null 2>&1 || FIXTURE_OK=0
  echo b > "$RG/work/b"; gt work add b >/dev/null 2>&1; gt work commit -qm "fix(ga-abc123): the fix" >/dev/null 2>&1 || FIXTURE_OK=0
  gt work push -q origin fix/ga-abc123-foo >/dev/null 2>&1 || FIXTURE_OK=0
  FIX_TIP="$(git -C "$RG/work" rev-parse HEAD 2>/dev/null)"
  [ "$(git -C "$RG/work" ls-remote origin 'refs/heads/fix/ga-abc123-*' 2>/dev/null | cut -f1)" = "$FIX_TIP" ] && [ -n "$FIX_TIP" ] || FIXTURE_OK=0
fi
if [ "$FIXTURE_OK" != "1" ]; then
  bad "X0 the throwaway repositories could not be built (git init/clone/push failed): section X cannot run"
else
  # the premise, measured on this machine's git (a wrong assumption here would make every scenario above meaningless)
  git -C "$RG/work" ls-remote origin 'refs/heads/fix/ga-zzz999-*' >"$T/x.out" 2>/dev/null; X_RC=$?
  if [ "$X_RC" -eq 0 ] && [ ! -s "$T/x.out" ]; then ok "X0 git: origin reachable and no such branch = rc 0 with EMPTY output"; else bad "X0 git: no-match ls-remote gave rc=$X_RC out=[$(cat "$T/x.out")] (expected rc 0, empty)"; fi
  git -C "$RG/dead" ls-remote origin 'refs/heads/fix/ga-abc123-*' >"$T/x.out" 2>/dev/null; X_RC=$?
  if [ "$X_RC" -ne 0 ] && [ ! -s "$T/x.out" ]; then ok "X0 git: origin unreachable = rc $X_RC with EMPTY output (the same output as 'no such branch': only the rc tells them apart)"; else bad "X0 git: unreachable ls-remote gave rc=$X_RC out=[$(cat "$T/x.out")] (expected rc != 0, empty)"; fi

  for R in gap1-rig-branch gap1-hq-branch; do
    case "$R" in gap1-rig-branch) P="XR" ;; *) P="XH" ;; esac
    tipsays() { case "$R" in gap1-rig-branch) echo "has branch tip $1" ;; *) echo "FELL-THROUGH tip=$1" ;; esac; }
    run $R SCN_REALGIT=1 SCN_CITY="$RG/work" SCN_BEAD=ga-abc123
    eq  "${P}1 real git, the branch exists on origin: the region finishes" "$RC" "0"
    has "${P}1 …its real tip is the one used" "$OUT" "$(tipsays "$FIX_TIP")"
    eq  "${P}1 …nothing is written to the bead" "$(wrote)" ""

    run $R SCN_REALGIT=1 SCN_CITY="$RG/work" SCN_BEAD=ga-zzz999
    eq  "${P}2 real git, origin reachable and the bead has no branch: the region finishes" "$RC" "0"
    has "${P}2 …and the never-branched strip happens (rc 0 + empty IS evidence)" "$CALLS" "label remove ga-zzz999 story:in-flight"

    run $R SCN_REALGIT=1 SCN_CITY="$RG/dead" SCN_BEAD=ga-abc123
    eq  "${P}3 real git, origin UNREACHABLE (rc 128) and no local ref: the region finishes" "$RC" "0"
    eq  "${P}3 …and NOTHING is written to the bead" "$(wrote)" ""
    has "${P}3 …the skip says why, in the log" "$OUT" "read FAILED"
    eq  "${P}3 …origin is asked ONCE" "$N_LS" "1"
  done

  run gap2-branch-verdict SCN_REALGIT=1 SCN_CITY="$RG/work" SCN_BEAD=ga-abc123
  eq  "XG1 real git, the parent's branch exists on origin and is NOT merged: the region finishes" "$RC" "0"
  has "XG1 …re-armed (the read answered, and the answer is 'not merged')" "$CALLS" "REARM ga-abc123 ga-sl1"

  run gap2-branch-verdict SCN_REALGIT=1 SCN_CITY="$RG/work" SCN_BEAD=ga-zzz999
  eq  "XG2 real git, origin reachable, no branch and no commit on main names the bead: the region finishes" "$RC" "0"
  has "XG2 …re-armed (every read answered: 'not delivered' is evidence)" "$CALLS" "REARM ga-zzz999 ga-sl1"

  run gap2-branch-verdict SCN_REALGIT=1 SCN_CITY="$RG/dead" SCN_BEAD=ga-abc123
  eq  "XG3 real git, origin UNREACHABLE (rc 128), the clone knows origin/main but not the branch: the region finishes" "$RC" "0"
  hasnt "XG3 …and needs-fix is NOT re-armed" "$CALLS" "REARM"
  has   "XG3 …the skip says why, in the log" "$OUT" "read FAILED"

  # a clone of ONLY main: origin is reachable and names the branch tip (ls-remote), but the tip's objects are not in this clone, which is the
  # ordinary case for a builder branch that is not reachable from main (the only fetch of the arm is 'git fetch origin main')
  git clone -q --no-local --single-branch -b main "$RG/origin.git" "$RG/lacks" >/dev/null 2>&1 || FIXTURE_OK=0
  git -C "$RG/lacks" cat-file -e "$FIX_TIP^{commit}" >/dev/null 2>&1 && FIXTURE_OK=0
  if [ "$FIXTURE_OK" != "1" ]; then
    bad "XG4 the 'clone without the tip' fixture could not be built"
  else
    git -C "$RG/lacks" merge-base --is-ancestor "$FIX_TIP" origin/main >/dev/null 2>&1; XG4_RC=$?
    eq  "XG4 premise, measured: merge-base --is-ancestor on a tip this clone does not hold exits 128, not 1" "$XG4_RC" "128"
    run gap2-branch-verdict SCN_REALGIT=1 SCN_CITY="$RG/lacks" SCN_BEAD=ga-abc123
    eq  "XG4 real git, origin names the branch but the clone lacks its tip: the region finishes" "$RC" "0"
    hasnt "XG4 …and needs-fix is NOT re-armed (the tip could not be read; same origin and origin/main as XG1)" "$CALLS" "REARM"
    eq    "XG4 …no write of any kind to the bead" "$(wrote)" ""
    has   "XG4 …the skip says why, in the log" "$OUT" "read FAILED"
    XG4_R=0; GC_CITY="$RG/lacks" "$BASH_BIN" -c 'GATE_GUARD_LIB_ONLY=1 . "$1"; GC_CITY="$2"; r=0; guard_content_merged origin/main "$3" || r=$?; echo "$r"' _ "$GUARD" "$RG/lacks" "$FIX_TIP" 2>/dev/null | tail -n 1 > "$T/xg4.rc" || XG4_R=1
    eq  "XG4 …guard_content_merged on that unreadable range answers rc 2 (real git)" "$(cat "$T/xg4.rc")" "2"
  fi
fi
fi

# ── M. mutants: every line this fix added to the guard has teeth ───────────────────────────────────────────────────────────────────────────
# A selftest that passes proves nothing until it is shown to FAIL when the line it guards is gone (the repo's own rule: "run it against the code
# before"). Each mutant is the guard with ONE added line broken; the text to break must occur exactly once (else the mutant is not built and
# THAT is the failure: the guard drifted and the mutant would test nothing); the whole selftest, run against the mutant, must exit non-zero.
if [ -z "${GATE_BR_NO_MUTANTS:-}" ]; then
echo "M. mutants of the guard (each must be killed by this selftest)"
mk_mutant() {   # reads MUT_OLD / MUT_NEW; writes the mutant to $1; rc 3 when MUT_OLD does not occur exactly once in the guard
  MUT_SRC="$GUARD" MUT_OUT="$1" python3 -I -c '
import os, sys
src = open(os.environ["MUT_SRC"], encoding="utf-8").read()
old, new = os.environ["MUT_OLD"], os.environ["MUT_NEW"]
n = src.count(old)
if n != 1:
    sys.stderr.write("the text to break occurs %d times in the guard (it must be exactly 1)\n" % n)
    sys.exit(3)
open(os.environ["MUT_OUT"], "w", encoding="utf-8").write(src.replace(old, new))
'
}
kill_mutant() {   # <id> <what it breaks> <old text> <new text>
  local id="$1" what="$2" mrc=0 nfail=0
  MUT_OLD="$3" MUT_NEW="$4" mk_mutant "$T/mutant.sh" 2>"$T/mutant.err" || mrc=$?
  if [ "$mrc" -ne 0 ]; then bad "$id the mutant could not be built ($what): $(head -c 200 "$T/mutant.err")"; return; fi
  # vazio (the child printed nothing) → rc says it; falhou (the child crashed) → rc != 0 counts as killed only if it also printed a FAIL line, below
  GATE_BR_GUARD="$T/mutant.sh" GATE_BR_NO_MUTANTS=1 GATE_BR_FAST=1 "$BASH_BIN" "$0" >"$T/mutant.out" 2>&1; mrc=$?
  nfail="$(grep -c '^  FAIL' "$T/mutant.out" || true)"
  if [ "$mrc" -ne 0 ] && [ "$nfail" -ge 1 ]; then ok "$id killed: $what ($nfail assertion(s) fail)"
  elif [ "$mrc" -ne 0 ]; then bad "$id the child run died without a FAIL line (rc=$mrc): $what — that is a crash, not a kill: $(tail -n 2 "$T/mutant.out" | tr '\n' '|' | cut -c1-200)"
  else bad "$id mutant SURVIVED: $what — nothing in this selftest depends on that line"; fi
}
NL=$'\n'
kill_mutant M1  "GAP-1 rig: an ls-remote failure is no longer recorded"          'RIGSCAN_READ_FAILED=1; RIGSCAN_LS_DOWN=1' 'RIGSCAN_LS_DOWN=1'
kill_mutant M2  "GAP-1 rig: a for-each-ref failure is no longer recorded"        '|| { RIGSCAN_SHA=""; RIGSCAN_READ_FAILED=1; }' '|| { RIGSCAN_SHA=""; }'
kill_mutant M3  "GAP-1 rig: the skip on a failed read is gone"                   'if [ -z "$RIGSCAN_BRANCH_SHA" ] && [ "$RIGSCAN_READ_FAILED" = "1" ]; then' 'if false; then'
kill_mutant M4  "GAP-1 rig: origin is asked again after it failed"               'if [ "$RIGSCAN_LS_DOWN" != "1" ]; then' 'if true; then'
kill_mutant M5  "GAP-1 rig: a failed read now beats a tip that WAS seen"         'if [ -z "$RIGSCAN_BRANCH_SHA" ] && [ "$RIGSCAN_READ_FAILED" = "1" ]; then' 'if [ "$RIGSCAN_READ_FAILED" = "1" ]; then'
kill_mutant M6  "GAP-1 HQ: an ls-remote failure is no longer recorded"           'OI_READ_FAILED=1; OI_LS_DOWN=1' 'OI_LS_DOWN=1'
kill_mutant M7  "GAP-1 HQ: a for-each-ref failure is no longer recorded"         '|| { SHA=""; OI_READ_FAILED=1; }' '|| { SHA=""; }'
kill_mutant M8  "GAP-1 HQ: the skip on a failed read is gone"                    'if [ -z "$OI_BRANCH_SHA" ] && [ "$OI_READ_FAILED" = "1" ]; then' 'if false; then'
kill_mutant M9  "GAP-1 HQ: origin is asked again after it failed"                'if [ "$OI_LS_DOWN" != "1" ]; then' 'if true; then'
kill_mutant M10 "GAP-1 HQ: a failed read now beats a tip that WAS seen"          'if [ -z "$OI_BRANCH_SHA" ] && [ "$OI_READ_FAILED" = "1" ]; then' 'if [ "$OI_READ_FAILED" = "1" ]; then'
kill_mutant M11 "GAP-2: an ls-remote failure is no longer recorded"              'GAP2_READ_FAILED=1; GAP2_LS_DOWN=1' 'GAP2_LS_DOWN=1'
kill_mutant M12 "GAP-2: a for-each-ref failure is no longer recorded"            '|| { GAP2_SHA=""; GAP2_READ_FAILED=1; }' '|| { GAP2_SHA=""; }'
kill_mutant M13 "GAP-2: the commit-list failure is no longer recorded"           '|| { GAP2_CAND_LIST=""; GAP2_READ_FAILED=1; }' '|| { GAP2_CAND_LIST=""; }'
kill_mutant M14 "GAP-2: the commit-subject failure is no longer recorded"        '|| { GAP2_CAND_SUBJ=""; GAP2_READ_FAILED=1; }' '|| { GAP2_CAND_SUBJ=""; }'
kill_mutant M15 "GAP-2: an unresolvable origin/main is no longer a failed read"  "            GAP2_READ_FAILED=1${NL}            warn \"GAP-2: \$SC_ID — origin/main SHA unreachable" "            warn \"GAP-2: \$SC_ID — origin/main SHA unreachable"
kill_mutant M16 "GAP-2: origin is asked again after it failed"                   'if [ "$GAP2_LS_DOWN" != "1" ]; then' 'if true; then'
kill_mutant M17 "GAP-2: the verdict call no longer passes the failed-read flag"  '"$GAP2_HAS_ACTIVE_MARKER" "$GAP2_READ_FAILED")' '"$GAP2_HAS_ACTIVE_MARKER")'
kill_mutant M18 "GAP-2: the skip:read-failed arm is gone (it falls to the re-arm)" 'skip:read-failed)' 'skip:read-failed-gone)'
kill_mutant M19 "verdict: the failed-read answer is gone"                        '{ echo "skip:read-failed"; return; }' '{ :; }'
kill_mutant M20 "verdict: a failed read now beats a verified merge"              '{ echo "close:merge-verified"; return; }' '{ [ "$read_failed" = "1" ] && { echo "skip:read-failed"; return; }; echo "close:merge-verified"; return; }'
kill_mutant M21 "GAP-2: a merge-base rc other than 0/1 is no longer a failed read" '[ "$GAP2_MB_RC" = "1" ] || GAP2_READ_FAILED=1' '[ "$GAP2_MB_RC" = "1" ] || :'
kill_mutant M22 "GAP-2: a content check that could not read the range is no longer a failed read" '[ "$GAP2_CM_RC" = "1" ] || GAP2_READ_FAILED=1' '[ "$GAP2_CM_RC" = "1" ] || :'
kill_mutant M23 "GAP-2: a failed 'git fetch origin main' is no longer recorded" 'fetch origin main --quiet 2>/dev/null || GAP2_READ_FAILED=1' 'fetch origin main --quiet 2>/dev/null || true'
kill_mutant M24 "guard_content_merged: a failed rev-list answers 'not merged' (rc 1) again" '[ "$gcm_rc" = "0" ] || return 2' '[ "$gcm_rc" = "0" ] || return 1'
kill_mutant M25 "guard_content_merged: a count that is not a number answers 'not merged' again" "case \"\$n\" in ''|*[!0-9]*) return 2 ;; esac" ':'
kill_mutant M26 "GAP-2: a merge-base rc 0 no longer verifies the merge" 'if [ "$GAP2_MB_RC" = "0" ]; then' 'if false; then'
fi

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
