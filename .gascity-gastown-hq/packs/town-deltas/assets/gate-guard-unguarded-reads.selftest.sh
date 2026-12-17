#!/usr/bin/env bash
# gate-guard-unguarded-reads.selftest.sh (ga-gn8qv3eg, item 4)
#
# CLASS: in the guard's top-level region (everything between `exec >> "$LOG"` and `gate_process_one_marker() {`) the script runs under
# `set -euo pipefail`, so an assignment `VAR=$(bd ... | jq ...)` whose command FAILS ends the whole round right there. 15/12-16/12: `bd show unknown`
# exits 1 and the guard died at step 0b.1 in every round for 24 h (fixed for that line in aeee3c80f). A failing read is data ("not there",
# "Dolt is down"), not a reason to stop the sweep: every such assignment must carry its own `|| <inert value>` (on the closing line, either inside
# the substitution or right after it), so a failed read lands in the same "unreadable → skip" branch the next lines already have.
#
# This is a STATIC check (the guard cannot be run against a fake city: GC_CITY is fixed in the file). It reads the file the way the shell does for
# these statements: an assignment starts on a line `NAME=$(` or `NAME="$(` and goes on while the line ends in `\` or `|`; it is an EXTERNAL read
# when the command substitution starts with bd / gc / git, calls bd-list-cached.sh, or has a grep stage anywhere in its pipeline (grep exits 1 on
# "no match", which under pipefail is the same death: gate round 1 of ga-gn8qv3eg found DV_GR_ID=$(... | grep -oE 'gate-run:...' | head -1 | sed ...)
# in the very loop of the incident, and the first version of this scan was blind to it because it only looked at bd/gc/git). It must contain `||`
# on its last line. A jq over JSON already in hand stays out of scope.
#
# WHAT U1 DOES NOT PROVE (gate round 2 of this bead): that a failed read no longer ENDS the round — not what the fallback value then DOES. For the git reads
# of branch/merge evidence (ls-remote, for-each-ref, log) the fallback "" WAS the bug: an unreachable origin (rc 128, empty output) read as "no such branch"
# (rc 0, empty output) and the round went on to strip story:in-flight / re-arm gate:needs-fix. U4 bans that fold in the source; gate-guard-branch-read.selftest.sh
# runs the real call sites and proves what they decide. Also out of U1's reach (measured 17/12, about a hundred statements): `VAR=$(printf ... | jq ...)`,
# `VAR=$(echo ...)` and `VAR=$(helper_function ...)` with no `||`; a malformed non-JSON answer there still ends the round, and the round-health alarm
# (gate-guard-round-health.selftest.sh) makes that visible after 3 rounds.
#
# Usage: bash gate-guard-unguarded-reads.selftest.sh        GATE_UR_GUARD=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_UR_GUARD:-$SELF_DIR/quality-gate-guard.sh}"
[ -f "$GUARD" ] || { echo "FATAL: guard not found at $GUARD"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 not found"; exit 1; }
echo "== gate-guard-unguarded-reads.selftest (ga-gn8qv3eg item 4) =="

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }

# scan <file> → prints one "line: first line of the statement" per unguarded external read, then "REGION a-b N" (N statements checked)
scan() {
  python3 -I - "$1" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().split("\n")
start = end = None
for i, l in enumerate(lines, 1):
    if start is None and l.startswith('exec >> "$LOG"'):
        start = i
    if start is not None and l.startswith("gate_process_one_marker() {"):
        end = i
        break
if start is None or end is None:
    print("REGION-NOT-FOUND"); sys.exit(0)
assign = re.compile(r'^\s*(?:export\s+|local\s+|readonly\s+)?[A-Za-z_][A-Za-z0-9_]*="?\$\(')
ext = re.compile(r'(?:\$\(|\|)\s*(bd|gc|git|grep|egrep|fgrep)\b|bd-list-cached\.sh')
i, n = start, 0
while i < end:
    l = lines[i - 1]
    if assign.match(l) and not l.lstrip().startswith("#"):
        j = i
        while j < end and (lines[j - 1].rstrip().endswith("\\") or lines[j - 1].rstrip().endswith("|")):
            j += 1
        stmt = "\n".join(lines[i - 1:j])
        if ext.search(stmt):
            n += 1
            if "||" not in lines[j - 1]:
                print("%d: %s" % (i, l.strip()[:140]))
        i = j + 1
    else:
        i += 1
print("REGION %d-%d %d" % (start, end, n))
PY
}

# fold <file> → prints one "line: first line of the statement" per BRANCH/COMMIT read (git ls-remote | for-each-ref | log) whose failure is folded into the
# empty value — `... || VAR=""`, `... || true` or `... || :` on the closing line (all three leave VAR empty and the exit code 0), or `... || echo "")` /
# `... || true)` inside the substitution — then "FOLD-REGION a-b N" (N such reads checked).
# The statement may start with `if ` (`if VAR=$(git ...); then`): that form hands the exit code to the caller and is never a fold. `|| { VAR=""; FLAG=1; }`
# is not a fold either: the failure is recorded before the value is emptied. Other git reads (rev-parse origin/main, merge-base) are out of scope here.
fold() {
  python3 -I - "$1" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().split("\n")
start = end = None
for i, l in enumerate(lines, 1):
    if start is None and l.startswith('exec >> "$LOG"'):
        start = i
    if start is not None and l.startswith("gate_process_one_marker() {"):
        end = i
        break
if start is None or end is None:
    print("REGION-NOT-FOUND"); sys.exit(0)
assign = re.compile(r'^\s*(?:if\s+)?(?:export\s+|local\s+|readonly\s+)?[A-Za-z_][A-Za-z0-9_]*="?\$\(')
reads = re.compile(r'\bgit\b[^\n]*?(?:\bls-remote\b|\bfor-each-ref\b|\blog\b)')
fold_tail = re.compile(r'\|\|\s*(?:true|:|[A-Za-z_][A-Za-z0-9_]*=(?:""|\'\')|echo\s+(?:""|\'\'))\s*$')
fold_inner = re.compile(r'\|\|\s*(?:true|:|echo\s+(?:""|\'\'))\s*\)')
i, n = start, 0
while i < end:
    l = lines[i - 1]
    if assign.match(l) and not l.lstrip().startswith("#"):
        j = i
        while j < end and (lines[j - 1].rstrip().endswith("\\") or lines[j - 1].rstrip().endswith("|")):
            j += 1
        stmt = "\n".join(lines[i - 1:j])
        if reads.search(stmt):
            n += 1
            if fold_tail.search(lines[j - 1]) or fold_inner.search(stmt):
                print("%d: %s" % (i, l.strip()[:140]))
        i = j + 1
    else:
        i += 1
print("FOLD-REGION %d-%d %d" % (start, end, n))
PY
}

OUT="$(scan "$GUARD")"
case "$OUT" in *REGION-NOT-FOUND*) echo "FATAL: the guard's top-level region was not found"; exit 1 ;; esac
HITS="$(printf '%s\n' "$OUT" | grep -v '^REGION ' || true)"
SUMMARY="$(printf '%s\n' "$OUT" | grep '^REGION ' || true)"
N="${SUMMARY##* }"

echo "U1. the guard's top-level external reads are all guarded"
if [ -z "$HITS" ]; then ok "U1 no unguarded VAR=\$(bd|gc|git|grep ...) in the top-level region ($SUMMARY)"; else bad "U1 unguarded external read(s) — a failed read would end the round:
$HITS"; fi
case "$N" in ''|*[!0-9]*) bad "U1 could not count the statements checked" ;; *) [ "$N" -ge 10 ] && ok "U1 the scan really looked at $N statements (not an empty pass)" || bad "U1 the scan saw only $N external reads: the pattern stopped matching the file" ;; esac

echo "U2. the scanner itself catches the bug (a mutant of the live line)"
M="$(mktemp -d "${TMPDIR:-/tmp}/gate-ur.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$M"' EXIT
cat > "$M/guard.sh" <<'EOF'
exec >> "$LOG" 2>&1
A=$(bd -C "$GC_CITY" show "$X" --json 2>/dev/null)
B=$(bd -C "$GC_CITY" show "$Y" --json 2>/dev/null) || B=""
C=$(bd -C "$GC_CITY" list --json \
  -l a:b 2>/dev/null || echo "[]")
D=$(bd -C "$GC_CITY" show "$Z" --json 2>/dev/null \
  | jq -c '.' 2>/dev/null)
E=$(printf '%s' "$A" | jq -r '.id')
F=$(printf '%s\n' "$L" | grep -oE 'gate-run:[a-z]+' | head -1 | sed 's/^gate-run://')
G=$(printf '%s\n' "$L" | grep -oE 'gate-run:[a-z]+' | head -1) || true
H="$(bd -C "$GC_CITY" show "$Q" --json 2>/dev/null)"
I="$(bd -C "$GC_CITY" show "$Q" --json 2>/dev/null)" || I=""
J=$(printf '%s\n' "$L" | grep -c . || true)
gate_process_one_marker() {
EOF
MO="$(scan "$M/guard.sh" | grep -v '^REGION ' || true)"
case "$MO" in *"2: A=\$(bd"*) ok "U2 the bare bd show is reported" ;; *) bad "U2 the bare 'A=\$(bd show ...)' was not reported: [$MO]" ;; esac
case "$MO" in *"3: B="*|*"4: C="*) bad "U2 a guarded read was reported: [$MO]" ;; *) ok "U2 the guarded reads (|| after, || inside) are not reported" ;; esac
case "$MO" in *"6: D=\$(bd"*) ok "U2 a multi-line pipeline with no || is reported (line 6)" ;; *) bad "U2 the multi-line unguarded read was not reported: [$MO]" ;; esac
case "$MO" in *"8: E="*) bad "U2 a jq over held JSON was reported (out of scope): [$MO]" ;; *) ok "U2 a jq over JSON already in hand is out of scope" ;; esac
case "$MO" in *"9: F=\$(printf"*) ok "U2 an unguarded grep pipeline (no match = exit 1) is reported (line 9)" ;; *) bad "U2 the unguarded grep pipeline was not reported: [$MO]" ;; esac
case "$MO" in *"10: G="*|*"13: J="*) bad "U2 a guarded grep pipeline was reported: [$MO]" ;; *) ok "U2 grep pipelines with || after are not reported" ;; esac
case "$MO" in *'11: H="$(bd'*) ok "U2 the quoted form H=\"\$(bd ...)\" with no || is reported (line 11)" ;; *) bad "U2 the unguarded quoted form was not reported: [$MO]" ;; esac
case "$MO" in *"12: I="*) bad "U2 a guarded quoted read was reported: [$MO]" ;; *) ok "U2 the guarded quoted read is not reported" ;; esac

echo "U3. the real step-0b.1 line, run under the guard's own shell options, survives a verdict with no gate-run:<id> label"
# vazio (no DV_GR_ID line found in the guard) → FAIL: the extract would run nothing and pass for the wrong reason; falhou → bad
DV_LINE="$(grep -E '^[[:space:]]*DV_GR_ID=\$\(' "$GUARD" | head -1 || true)"
if [ -z "$DV_LINE" ]; then
  bad "U3 the DV_GR_ID assignment was not found in the guard (extract is empty, nothing to run)"
else
  U3_OUT="$(bash -c 'set -euo pipefail; DV_LABELS="verdict:PENDING lane:small"; '"$DV_LINE"'; echo "reached DV_GR_ID=[$DV_GR_ID]"' 2>&1)"; U3_RC=$?
  case "$U3_OUT" in *"reached DV_GR_ID=[]"*) [ "$U3_RC" -eq 0 ] && ok "U3 no label → the round goes on with an empty id (rc 0), so the 'carries no gate-run label' branch is reachable" || bad "U3 reached the end but rc=$U3_RC" ;; *) bad "U3 the line killed the round under set -euo pipefail (rc=$U3_RC): [$U3_OUT]" ;; esac
  U3_OUT="$(bash -c 'set -euo pipefail; DV_LABELS="verdict:PENDING gate-run:ga-abc12 lane:small"; '"$DV_LINE"'; echo "reached DV_GR_ID=[$DV_GR_ID]"' 2>&1)"
  case "$U3_OUT" in *"reached DV_GR_ID=[ga-abc12]"*) ok "U3 with a label the id is still read" ;; *) bad "U3 the id was not read from a labelled verdict: [$U3_OUT]" ;; esac
fi

echo "U4. no branch/commit read folds its failure into the empty value (gate round 2: ls-remote rc 128 read as 'no such branch')"
# vazio (the region or the reads were not found) → bad: an empty scan would pass for the wrong reason; falhou (python3 fails) → the output has no FOLD-REGION line → bad
FOUT="$(fold "$GUARD")"
case "$FOUT" in *REGION-NOT-FOUND*) bad "U4 the guard's top-level region was not found" ;; esac
FHITS="$(printf '%s\n' "$FOUT" | grep -v '^FOLD-REGION ' || true)"
FSUM="$(printf '%s\n' "$FOUT" | grep '^FOLD-REGION ' || true)"
FN="${FSUM##* }"
if [ -z "$FHITS" ] && [ -n "$FSUM" ]; then ok "U4 no ls-remote / for-each-ref / log read folds its failure into an empty value ('|| VAR=\"\"', '|| echo \"\"', '|| true', '|| :') ($FSUM)"; else bad "U4 a branch/commit read folds its failure into the empty value — 'origin unreachable' would read as 'no such branch':
$FHITS"; fi
case "$FN" in ''|*[!0-9]*) bad "U4 could not count the reads checked" ;; *) [ "$FN" -ge 7 ] && ok "U4 the scan really looked at $FN branch/commit reads (not an empty pass)" || bad "U4 the scan saw only $FN branch/commit reads: the pattern stopped matching the file" ;; esac

echo "U5. the U4 scanner itself catches the bug (the old lines, and every shape of the fold)"
cat > "$M/fold.sh" <<'EOF'
exec >> "$LOG" 2>&1
A=$(git -C "$C" ls-remote origin "$P" 2>/dev/null | head -1 | awk '{print $1}') || A=""
B=$(git -C "$C" for-each-ref --format='%(objectname)' "$R" 2>/dev/null | head -1) || B=""
D=$(git -C "$C" log --format=%s -n 1 "$S" 2>/dev/null) || D=''
E=$(git -C "$C" ls-remote origin "$P" 2>/dev/null || echo "")
if F=$(git -C "$C" ls-remote origin "$P" 2>/dev/null); then :; else FAILED=1; fi
G=$(git -C "$C" for-each-ref --count=1 --format='%(objectname)' "$R" 2>/dev/null) || { G=""; FAILED=1; }
H=$(git -C "$C" log origin/main -E \
    --grep="x" \
    --format=%H 2>/dev/null) || { H=""; FAILED=1; }
I=$(git -C "$C" rev-parse origin/main 2>/dev/null || echo "")
J=$(git -C "$C" ls-remote origin "$P" 2>/dev/null) || true
K=$(git -C "$C" for-each-ref --format='%(objectname)' "$R" 2>/dev/null) || :
L=$(git -C "$C" log --format=%s -n 1 "$S" 2>/dev/null || true)
gate_process_one_marker() {
EOF
FM="$(fold "$M/fold.sh" | grep -v '^FOLD-REGION ' || true)"
case "$FM" in *"2: A=\$(git"*) ok "U5 the ls-remote piped through head|awk and folded with '|| A=\"\"' is reported" ;; *) bad "U5 the folded ls-remote was not reported: [$FM]" ;; esac
case "$FM" in *"3: B=\$(git"*) ok "U5 the for-each-ref folded with '|| B=\"\"' is reported" ;; *) bad "U5 the folded for-each-ref was not reported: [$FM]" ;; esac
case "$FM" in *"4: D=\$(git"*) ok "U5 the commit-subject read folded to a SINGLE-quoted empty value is reported" ;; *) bad "U5 the folded git log was not reported: [$FM]" ;; esac
case "$FM" in *"5: E=\$(git"*) ok "U5 the fold INSIDE the substitution ('|| echo \"\")') is reported" ;; *) bad "U5 the inner fold was not reported: [$FM]" ;; esac
case "$FM" in *"6: if F="*|*"7: G="*|*"8: H="*) bad "U5 a three-state read was reported as a fold: [$FM]" ;; *) ok "U5 'if VAR=\$(git ...)', '|| { VAR=\"\"; FLAG=1; }' (one line and multi-line) are not folds" ;; esac
case "$FM" in *"11: I="*) bad "U5 rev-parse origin/main is out of scope and was reported: [$FM]" ;; *) ok "U5 other git reads (rev-parse origin/main) are out of scope" ;; esac
case "$FM" in *"12: J=\$(git"*) ok "U5 the ls-remote folded with '|| true' (VAR empty, exit code 0: the same fold) is reported" ;; *) bad "U5 the '|| true' fold was not reported: [$FM]" ;; esac
case "$FM" in *"13: K=\$(git"*) ok "U5 the for-each-ref folded with '|| :' is reported" ;; *) bad "U5 the '|| :' fold was not reported: [$FM]" ;; esac
case "$FM" in *"14: L=\$(git"*) ok "U5 the fold INSIDE the substitution with '|| true)' is reported" ;; *) bad "U5 the inner '|| true' fold was not reported: [$FM]" ;; esac
FMN="$(fold "$M/fold.sh" | grep '^FOLD-REGION ' | sed 's/.* //')"
eq_ok() { [ "$2" = "$3" ] && ok "$1 (=$2)" || bad "$1: expected [$3], got [$2]"; }
eq_ok "U5 the scanner counted the 10 branch/commit reads of the mutant (A B D E F G H J K L)" "$FMN" "10"

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
