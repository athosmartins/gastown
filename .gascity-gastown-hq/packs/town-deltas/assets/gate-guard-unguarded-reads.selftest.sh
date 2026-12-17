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
# these statements: an assignment starts on a line `NAME=$(` and goes on while the line ends in `\` or `|`; it is an EXTERNAL read when the command
# substitution starts with bd / gc / git or calls bd-list-cached.sh. It must contain `||` on its last line.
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
assign = re.compile(r'^\s*[A-Za-z_][A-Za-z0-9_]*=\$\(')
ext = re.compile(r'\$\(\s*(bd|gc|git)\b|bd-list-cached\.sh')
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

OUT="$(scan "$GUARD")"
case "$OUT" in *REGION-NOT-FOUND*) echo "FATAL: the guard's top-level region was not found"; exit 1 ;; esac
HITS="$(printf '%s\n' "$OUT" | grep -v '^REGION ' || true)"
SUMMARY="$(printf '%s\n' "$OUT" | grep '^REGION ' || true)"
N="${SUMMARY##* }"

echo "U1. the guard's top-level external reads are all guarded"
if [ -z "$HITS" ]; then ok "U1 no unguarded VAR=\$(bd|gc|git ...) in the top-level region ($SUMMARY)"; else bad "U1 unguarded external read(s) — a failed read would end the round:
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
gate_process_one_marker() {
EOF
MO="$(scan "$M/guard.sh" | grep -v '^REGION ' || true)"
case "$MO" in *"2: A=\$(bd"*) ok "U2 the bare bd show is reported" ;; *) bad "U2 the bare 'A=\$(bd show ...)' was not reported: [$MO]" ;; esac
case "$MO" in *"3: B="*|*"4: C="*) bad "U2 a guarded read was reported: [$MO]" ;; *) ok "U2 the guarded reads (|| after, || inside) are not reported" ;; esac
case "$MO" in *"6: D=\$(bd"*) ok "U2 a multi-line pipeline with no || is reported (line 6)" ;; *) bad "U2 the multi-line unguarded read was not reported: [$MO]" ;; esac
case "$MO" in *"E="*) bad "U2 a jq over held JSON was reported (out of scope): [$MO]" ;; *) ok "U2 a jq over JSON already in hand is out of scope" ;; esac

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
