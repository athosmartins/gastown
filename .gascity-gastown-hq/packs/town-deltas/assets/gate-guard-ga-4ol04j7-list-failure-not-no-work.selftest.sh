#!/usr/bin/env bash
# gate-guard-ga-4ol04j7-list-failure-not-no-work.selftest.sh (ga-4ol04j7, 07/12)
#
# THE BUG (measured 06/12 20:14-20:27, wa-2i0q4b.1): with Dolt under load ~114 the guard's Step 1 `bd list` failed
# (rc=1 after 34 s, i/o timeout), `2>/dev/null || echo "[]"` turned the failure into an empty list, and the guard logged
# "Found 0 unclaimed marker(s)" / "No work. Exiting." three sweeps in a row while four markers sat gate-status:ready: a P0
# waited 35+ minutes and nothing said the gate was blind. root-class:error-vs-empty — read it and none are ready / read it
# and some are / could not read it. The dispatcher's twin (marker fetch, ga-g8dmmyf) already tells the third from the first.
#
# What it pins — the LIVE Step 1 (the text between the guard's "Step 1" and "Step 2" section headers), run under the guard's
# `set -euo pipefail` against a fake bd:
#   1. healthy: ready markers -> "Found N unclaimed marker(s)" and the sweep goes on to Step 2; a READABLE empty list ([])
#      still ends with "Found 0 / No work. Exiting." and exit 0 (the truthful empty).
#   2. unreadable: bd rc != 0 (nothing printed, a valid empty list, or valid markers: the rc wins), rc 0 with nothing printed,
#      rc 0 with text that is not JSON, an error envelope (JSON but not a list) and `null` -> a WARN, NO "Found", NO "No work",
#      exit 0, and nothing past Step 1 (nothing claimed): the next sweep reads again.
#   3. the query keeps its flags (--limit 0 --include-infra and the two labels: ga-21kmp, the ephemeral-marker fix); since
#      ga-78zeb8u it reads --status open,in_progress, not --all (the closed markers made it 4x slower and it timed out).
#   4. control: the LEGACY Step 1 (verbatim copy of the pre-fix text) reproduces the bug under the same matrix, so a green
#      run says something. (No `git show HEAD` self-certification: at any committed state HEAD is the fix.)
#
# Runs under PATH bash AND /bin/bash 3.2 (the interpreter launchd uses) — keep it 3.2-clean. Exit 0 iff every assertion holds.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; FAILED="${FAILED}  ✗ $1"$'\n'; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
flat() { printf '%s' "$1" | tr '\n' '|' | cut -c1-300; }

echo "== gate-guard-ga-4ol04j7-list-failure-not-no-work.selftest (ga-4ol04j7) =="

[ -f "$GUARD" ] || { echo "FATAL: not found: $GUARD" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq required" >&2; exit 2; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/gate-4ol04j7-selftest.XXXXXX")" || { echo "FATAL: no scratch dir" >&2; exit 2; }
case "$TMP" in /?*) ;; *) echo "FATAL: unusable scratch path '$TMP'" >&2; exit 2 ;; esac
finish() { rm -f "${TMP:?}"/* >/dev/null 2>&1; rmdir "${TMP:?}" >/dev/null 2>&1 || true; }   # flat dir: only files this run wrote
trap finish EXIT

# The live Step 1: the lines BETWEEN the two section headers (both dropped).
sed -n '/Step 1: Find unclaimed ready-for-gate markers/,/Step 2: Claim the first marker/p' "$GUARD" | sed '1d;$d' > "$TMP/step1.sh"
[ -s "$TMP/step1.sh" ] || { echo "FATAL: the guard's Step 1 section was not found" >&2; exit 2; }
# ga-78zeb8u: Step 1 reads through gate_fetch_ready_markers — the guard's REAL function, extracted by name.
sed -n '/^gate_fetch_ready_markers() {/,/^}/p' "$GUARD" > "$TMP/fetch.sh"
[ -s "$TMP/fetch.sh" ] || { echo "FATAL: gate_fetch_ready_markers was not found in the guard" >&2; exit 2; }

# The LEGACY Step 1, verbatim from before the fix (control).
cat > "$TMP/legacy.sh" <<'LEGACY'
MARKERS_JSON=$(bd -C "$GC_CITY" list --json --all --limit 0 --include-infra \
  -l type:quality-gate-marker \
  -l gate-status:ready \
  2>/dev/null || echo "[]")

COUNT=$(printf '%s\n' "$MARKERS_JSON" | jq 'length' 2>/dev/null || echo "0")
log "Found $COUNT unclaimed marker(s)"

if [ "$COUNT" = "0" ]; then
  log "No work. Exiting."
  exit 0
fi
LEGACY

# The fake bd (an executable on PATH, as the guard calls it). FAKE_MODE picks the answer; every call logs its argv.
cat > "$TMP/bd" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$BD_LOG"
case "${FAKE_MODE:?}" in
  ok2)          echo '[{"id":"m-1","labels":["gate-status:ready"]},{"id":"m-2","labels":["gate-status:ready"]}]' ;;
  ok0)          echo '[]' ;;
  fail)         exit 1 ;;                                                    # Dolt i/o timeout: rc 1, nothing printed
  fail-valid)   echo '[]'; exit 1 ;;                                         # a valid EMPTY list and rc 1: the rc is what says "failed"
  fail-markers) echo '[{"id":"m-1","labels":["gate-status:ready"]}]'; exit 1 ;;   # valid markers and rc 1: the rc wins, nothing is claimed from a failed read
  empty)        exit 0 ;;                                                    # rc 0, nothing printed
  junk)         echo 'Error: database is locked'; exit 0 ;;                  # rc 0, not JSON
  envelope)     echo '{"error":"dolt unavailable"}'; exit 0 ;;               # rc 0, JSON, not a list
  null)         echo 'null'; exit 0 ;;
esac
FAKE
chmod +x "$TMP/bd"

# run_step1 <block-file> <mode> -> OUT (log + warn lines, then AFTER-STEP1 only if the block fell through), RC
run_step1() {
  : > "$TMP/bd.log"
  OUT=$(FAKE_MODE="$2" BD_LOG="$TMP/bd.log" PATH="$TMP:$PATH" bash -c '
    set -euo pipefail
    GC_CITY=/fake/city
    log()  { echo "LOG: $*"; }
    warn() { echo "WARN: $*"; }
    GATE_GUARD_READ_RETRY_WAIT_SECONDS=1
    . "$2"
    . "$1"
    echo "AFTER-STEP1 count=$COUNT"
  ' _ "$1" "$TMP/fetch.sh" 2>&1); RC=$?
}

# ══ 1. healthy reads still behave ════════════════════════════════════════════════════════════════════
echo "── 1. a readable queue: markers go on, a truly empty list still says so ──"
run_step1 "$TMP/step1.sh" ok2
if has "$OUT" "Found 2 unclaimed marker(s)" && has "$OUT" "AFTER-STEP1 count=2" && ! has "$OUT" "WARN" && ! has "$OUT" "No work" && [ "$RC" = 0 ]; then
  ok "two ready markers -> 'Found 2', the sweep goes on to Step 2, no warning"
else bad "healthy read broke: rc=$RC out=[$(flat "$OUT")]"; fi
run_step1 "$TMP/step1.sh" ok0
if has "$OUT" "Found 0 unclaimed marker(s)" && has "$OUT" "No work. Exiting." && ! has "$OUT" "WARN" && ! has "$OUT" "AFTER-STEP1" && [ "$RC" = 0 ]; then
  ok "a READABLE empty list -> 'Found 0 / No work. Exiting.' (the truthful empty), exit 0, no warning"
else bad "a readable empty list is no longer reported as empty: rc=$RC out=[$(flat "$OUT")]"; fi

# ══ 2. unreadable reads end inert, with their own sentence ═══════════════════════════════════════════
echo "── 2. a read that FAILED is not 'No work' ──"
for m in fail fail-valid fail-markers empty junk envelope null; do
  run_step1 "$TMP/step1.sh" "$m"
  if has "$OUT" "WARN" && ! has "$OUT" "Found" && ! has "$OUT" "No work" && ! has "$OUT" "AFTER-STEP1" && [ "$RC" = 0 ]; then
    ok "mode '$m' -> a warning, no 'Found N', no 'No work', nothing past Step 1, exit 0 (the next sweep reads again)"
  else bad "mode '$m': BLIND SWEEP — an unreadable queue was reported as the queue: rc=$RC out=[$(flat "$OUT")]"; fi
done

# ══ 3. the query shape ═══════════════════════════════════════════════════════════════════════════════
echo "── 3. the marker query keeps its flags ──"
run_step1 "$TMP/step1.sh" ok2
ARGV="$(cat "$TMP/bd.log")"
if has "$ARGV" "-C /fake/city list --json --status open,in_progress --limit 0 --include-infra" && has "$ARGV" "-l type:quality-gate-marker" && has "$ARGV" "-l gate-status:ready" && ! has "$ARGV" "--all"; then
  ok "bd -C <city> list --json --status open,in_progress --limit 0 --include-infra -l type:quality-gate-marker -l gate-status:ready (no --all)"
else bad "the Step 1 query changed shape: [$(flat "$ARGV")]"; fi

# ══ 4. control: the legacy text collapses the failure under the same matrix ══════════════════════════
echo "── 4. control: the LEGACY Step 1 hands a failure to the sweep as 'No work' ──"
run_step1 "$TMP/legacy.sh" fail
if has "$OUT" "Found 0 unclaimed marker(s)" && has "$OUT" "No work. Exiting." && ! has "$OUT" "WARN"; then
  ok "control: legacy + a failed bd list -> 'Found 0 / No work. Exiting.', silently (the case discriminates)"
else bad "control: the legacy text did not collapse the failure: rc=$RC out=[$(flat "$OUT")]"; fi
run_step1 "$TMP/legacy.sh" junk
if has "$OUT" "No work. Exiting." && ! has "$OUT" "WARN"; then
  ok "control: legacy + junk on rc 0 -> 'No work. Exiting.', silently"
else bad "control: legacy + junk did not collapse: rc=$RC out=[$(flat "$OUT")]"; fi

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ] || { echo "FAILED:"; printf '%s' "$FAILED" | cut -c1-260 | head -8; exit 1; }
exit 0
