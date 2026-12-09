#!/usr/bin/env bash
# gate-guard-ga-78zeb8u-multi-marker.selftest.sh — locks the fix of ga-78zeb8u: one guard sweep works through SEVERAL
# gate-status:ready markers (oldest first, one claim per marker, a count and a time budget), instead of one.
#
# The locked repro (gate-guard-ga-78zeb8u-multi-marker-repro.selftest.sh) proves the headline (>= 3 of 10 in a sweep,
# oldest first). This one locks the rest of the contract, and proves the test can fail:
#   1 pure helpers: gate_cfg_int, gate_pick_oldest_markers (FIFO, exclusion, cap, unreadable list != empty list)
#   2 whole guard, defaults: every marker taken exactly once, oldest first, a wave of >1 starts side by side
#   3 GATE_GUARD_MAX_MARKERS_PER_SWEEP=1 is the old behaviour (exactly one, the oldest)
#   4 the time budget stops a sweep early, and says so
#   5 a ready-marker list that cannot be read mid-sweep stops the sweep and is NOT reported as "queue empty"
#   6 a marker another guard claimed first (list is stale) is skipped, never closed, and never attempted twice
#   7 TERM during a sweep ends it, children stopped, no scratch left
#   8 MUTANTS — each reverts one rule in a copy of the guard; the matching scenario must then FAIL:
#        1-per-sweep (the original bug) / no attempted-set (the same marker handed out twice)
# Whole-guard scenarios run the REAL guard (a copy whose GC_CITY points at a scratch city) against a stateful fake `bd`;
# the ready markers are branch=main ones, which the guard's own gate-main-close path (Step 4) closes with exit 0.
#
# Runs under /bin/bash 3.2 (the interpreter launchd uses). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

echo "== gate-guard-ga-78zeb8u-multi-marker.selftest (ga-78zeb8u) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-78zeb8u-multi.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$T" in /?*) ;; *) echo "FATAL: unusable scratch path '$T'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$T" >/dev/null 2>&1; then safe-clean "$T" >/dev/null 2>&1
  else
    find "${T:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${T:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $T)"
  fi
}
trap finish EXIT

# ── 1. pure helpers ───────────────────────────────────────────────────────────
echo "1. pure helpers"
# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set +e
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got '$2', want '$3'"; fi; }

eq "cfg_int: unset -> default"        "$(gate_cfg_int "" 9 1)"    "9"
eq "cfg_int: typo -> default"         "$(gate_cfg_int "3x" 9 1)"  "9"
eq "cfg_int: negative -> default"     "$(gate_cfg_int "-2" 9 1)"  "9"
eq "cfg_int: below min -> default"    "$(gate_cfg_int "0" 9 1)"   "9"
eq "cfg_int: a valid value is kept"   "$(gate_cfg_int "4" 9 1)"   "4"
eq "cfg_int: leading zeros are decimal (08)" "$(gate_cfg_int "08" 9 1)" "8"

LIST='[{"id":"c","created_at":"2026-01-03"},{"id":"a","created_at":"2026-01-01"},{"id":"b","created_at":"2026-01-02"},{"id":"d","created_at":"2026-01-04"}]'
eq "pick_k: oldest 2, oldest first"   "$(gate_pick_oldest_markers "$LIST" 2 "" | jq -r 'map(.id)|join(",")')" "a,b"
eq "pick_k: excluded ids are skipped" "$(gate_pick_oldest_markers "$LIST" 2 "a c" | jq -r 'map(.id)|join(",")')" "b,d"
eq "pick_k: fewer left than k"        "$(gate_pick_oldest_markers "$LIST" 9 "a b c" | jq -r 'map(.id)|join(",")')" "d"
eq "pick_k: everything excluded -> []" "$(gate_pick_oldest_markers "$LIST" 3 "a b c d")" "[]"
eq "pick_k: empty list -> []"         "$(gate_pick_oldest_markers '[]' 3 "")" "[]"
eq "pick_k: an id-less entry is never picked" "$(gate_pick_oldest_markers '[{"created_at":"2026-01-01"},{"id":"z","created_at":"2026-01-02"}]' 2 "" | jq -r 'map(.id)|join(",")')" "z"
gate_pick_oldest_markers 'not json' 3 "" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "pick_k: unreadable input is a FAILURE (rc=$rc), not an empty list"; else bad "pick_k: unreadable input answered rc=0"; fi
gate_pick_oldest_markers '{"id":"a"}' 3 "" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "pick_k: a non-array answer is a FAILURE (rc=$rc)"; else bad "pick_k: a non-array answer was accepted"; fi
gate_pick_oldest_markers '' 3 "" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "pick_k: an empty answer is a FAILURE (rc=$rc)"; else bad "pick_k: an empty answer was accepted"; fi
set -uo pipefail

# ── whole-guard scenarios ─────────────────────────────────────────────────────
mkdir -p "$T/bin"
# fake bd. State per scenario lives under $FAKE_DIR/m (one labels/desc/created file per marker).
#   FAKE_STALE=<id>          show answers that marker as already claimed by someone else (the list still says ready)
#   FAKE_LIST_FAIL_AFTER=<n> the ready-marker query answers rc=1 from its n+1-th call on
#   FAKE_LIST_FAIL_ON="1 3"  the ready-marker query answers rc=1 on exactly those call numbers (1 = the start-of-sweep read,
#                            then Step 1's read, each retried once; the driver's re-read after a wave comes after)
#   FAKE_SHOW_SLEEP=<s>      every show sleeps s seconds (makes time pass for the budget scenario)
cat > "$T/bin/bd" <<'BD'
#!/usr/bin/env bash
M="$FAKE_DIR/m"; CALLS="$FAKE_DIR/calls.txt"
args=("$@")
if [ "${args[0]:-}" = "-C" ]; then args=("${args[@]:2}"); fi
cmd="${args[0]:-}"; sub="${args[1]:-}"
echo "bd ${args[*]}" | cut -c1-200 >> "$CALLS"
marker_json() { # $1 id, $2 = "as-stale" to show it claimed by another guard
  local id="$1" labels
  if [ "${2:-}" = "as-stale" ]; then labels=$(printf 'type:quality-gate-marker\ngate-status:claimed\n' | jq -R . | jq -s .)
  else labels=$(sed '/^__/d' "$M/$id.labels" | jq -R . | jq -s .); fi
  jq -c --arg id "$id" --argjson labels "$labels" --arg desc "$(cat "$M/$id.desc")" --arg ts "$(cat "$M/$id.created")" \
    -n '{id:$id,labels:$labels,description:$desc,created_at:$ts,status:"open",priority:2,issue_type:"task"}'
}
case "$cmd" in
  list)
    all="${args[*]}"
    case "$all" in
      *type:quality-gate-marker*gate-status:ready*)
        n=$(cat "$FAKE_DIR/listcalls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_DIR/listcalls"
        if [ -n "${FAKE_LIST_FAIL_AFTER:-}" ] && [ "$n" -gt "$FAKE_LIST_FAIL_AFTER" ]; then exit 1; fi
        case " ${FAKE_LIST_FAIL_ON:-} " in *" $n "*) exit 1 ;; esac
        for f in $(ls -r "$M"/*.labels 2>/dev/null); do
          id=$(basename "$f" .labels)
          grep -qx 'gate-status:ready' "$f" && ! grep -qx '__closed' "$f" && marker_json "$id"
        done | jq -s . ;;
      *) echo '[]' ;;
    esac ;;
  show)
    id="${args[1]}"; [ -f "$M/$id.labels" ] || { echo '[]'; exit 1; }
    [ -n "${FAKE_SHOW_SLEEP:-}" ] && sleep "$FAKE_SHOW_SLEEP"
    if [ "$id" = "${FAKE_STALE:-}" ]; then marker_json "$id" as-stale | jq -s .; else marker_json "$id" | jq -s .; fi ;;
  label)
    id="${args[2]}"; l="${args[3]}"
    case "$sub" in
      add)    grep -qx "$l" "$M/$id.labels" 2>/dev/null || echo "$l" >> "$M/$id.labels" ;;
      remove) grep -vx "$l" "$M/$id.labels" > "$M/$id.labels.n"; mv "$M/$id.labels.n" "$M/$id.labels" ;;
    esac ;;
  close) echo "__closed" >> "$M/${args[1]}.labels"; echo "CLOSED ${args[1]}" >> "$CALLS" ;;
  *) echo '[]' ;;
esac
exit 0
BD
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gc"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/git"
chmod +x "$T/bin/bd" "$T/bin/gc" "$T/bin/git"

# run_scenario <name> <guard file> <n markers> [ENV=VAL ...] — fresh scratch city + n ready markers (m01 oldest), runs
# one sweep, leaves $T/<name>/calls.txt and $T/<name>/out.txt. Sets SC_RC.
run_scenario() {
  local name="$1" guard="$2" n="$3"; shift 3
  local d="$T/$name" i id
  mkdir -p "$d/m" "$d/city/.gc/logs"
  : > "$d/calls.txt"
  i=1
  while [ "$i" -le "$n" ]; do
    id=$(printf 'ga-m%02d' "$i")
    printf 'type:quality-gate-marker\ngate-status:ready\n' > "$d/m/$id.labels"
    printf 'branch: main\nbead_id: ga-b%02d\nrig: gascity\nauthor: someone\n' "$i" > "$d/m/$id.desc"
    printf '2026-12-09T0%d:%02d:00Z' "$((i / 10))" "$((i % 60))" > "$d/m/$id.created"
    i=$((i+1))
  done
  sed "s|^GC_CITY=.*|GC_CITY=\"$d/city\"|" "$guard" > "$d/guard.sh"
  grep -q "^GC_CITY=\"$d/city\"" "$d/guard.sh" || { echo "FATAL: could not repoint GC_CITY"; exit 1; }
  env GATE_GUARD_READ_RETRY_WAIT_SECONDS=1 "$@" FAKE_DIR="$d" PATH="$T/bin:$PATH" /bin/bash "$d/guard.sh" > "$d/out.txt" 2>&1
  SC_RC=$?
  # the guard sends its stdout/stderr to its own log file (exec >> $LOG); out.txt = that log + whatever escaped it
  cat "$d/city/.gc/logs/quality-gate-guard.log" >> "$d/out.txt" 2>/dev/null || true
}
closed_ids()   { grep '^CLOSED ' "$T/$1/calls.txt" | awk '{print $2}' | tr '\n' ' '; }
closed_count() { grep -c '^CLOSED ' "$T/$1/calls.txt" || true; }
attempts_of()  { grep -c "Attempting to claim marker $2 " "$T/$1/out.txt" || true; }

echo "2. defaults: 10 ready, one sweep"
run_scenario defaults "$GUARD" 10 GATE_GUARD_SWEEP_BUDGET_SECONDS=600
CL=$(closed_ids defaults); N=$(closed_count defaults)
eq "taken in one sweep (default cap 9)" "$N" "9"
eq "each exactly once, oldest first" "$CL" "ga-m01 ga-m02 ga-m03 ga-m04 ga-m05 ga-m06 ga-m07 ga-m08 ga-m09 "
OUT=$(cat "$T/defaults/out.txt")
if has "$OUT" "wave of 3"; then ok "a wave of 3 markers starts side by side"; else bad "no 'wave of 3' in the log"; fi
if has "$OUT" "9 marker(s) taken"; then ok "the sweep reports how many it took"; else bad "no sweep summary line"; fi
eq "the 10th marker (past the cap) is left for the next sweep" "$(grep -cx 'gate-status:ready' "$T/defaults/m/ga-m10.labels")" "1"

echo "3. GATE_GUARD_MAX_MARKERS_PER_SWEEP=1 is the old behaviour"
run_scenario legacy "$GUARD" 5 GATE_GUARD_MAX_MARKERS_PER_SWEEP=1
eq "exactly one taken" "$(closed_count legacy)" "1"
eq "and it is the oldest" "$(closed_ids legacy)" "ga-m01 "

echo "4. time budget"
run_scenario budget "$GUARD" 8 GATE_GUARD_PARALLEL=1 GATE_GUARD_SWEEP_BUDGET_SECONDS=1 FAKE_SHOW_SLEEP=1
BN=$(closed_count budget)
if [ "$BN" -ge 1 ] && [ "$BN" -lt 8 ]; then ok "stopped early: $BN of 8 taken"; else bad "budget did not stop the sweep: $BN of 8 taken"; fi
if has "$(cat "$T/budget/out.txt")" "budget of 1s reached"; then ok "the budget stop is logged"; else bad "no 'budget ... reached' line"; fi

echo "5. unreadable ready-marker list mid-sweep"
run_scenario unreadable "$GUARD" 6 GATE_GUARD_PARALLEL=1 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_AFTER=2
eq "only what was in hand is taken (1)" "$(closed_count unreadable)" "1"
UOUT=$(cat "$T/unreadable/out.txt")
if has "$UOUT" "NOT 'queue empty'"; then ok "the failed read is said out loud, not reported as an empty queue"; else bad "no 'NOT queue empty' warning"; fi
if has "$UOUT" "no ready marker left"; then bad "a failed read was reported as 'no ready marker left'"; else ok "never reported as 'no ready marker left'"; fi

# ── the read itself (Mayor 09/12): only open markers, retried, read before the janitors, with a fallback ──
ready_queries()     { grep 'list ' "$T/$1/calls.txt" | grep 'gate-status:ready' || true; }
ready_query_ok()    { # 0 iff every ready-marker query of scenario $1 reads open+in_progress and none uses --all
  local q; q=$(ready_queries "$1"); [ -n "$q" ] || return 1
  case "$q" in *--all*) return 1 ;; esac
  [ "$(printf '%s\n' "$q" | grep -c -- '--status open,in_progress --limit 0 --include-infra')" = "$(printf '%s\n' "$q" | wc -l | tr -d ' ')" ]
}

echo "5a. the ready queue is read BEFORE the janitors, open markers only (no --all)"
if ready_query_ok defaults; then ok "every ready-marker query is --status open,in_progress --limit 0 --include-infra, never --all"; else bad "the ready-marker query changed shape: [$(ready_queries defaults | head -2 | tr '\n' '|')]"; fi
FIRST_LIST=$(grep -n 'list ' "$T/defaults/calls.txt" | head -1 | cut -d: -f1); FIRST_ZEL=$(grep -n 'list ' "$T/defaults/calls.txt" | grep -v 'gate-status:ready' | head -1 | cut -d: -f1)
if [ -n "$FIRST_LIST" ] && { [ -z "$FIRST_ZEL" ] || [ "$FIRST_LIST" -lt "$FIRST_ZEL" ]; } && has "$(sed -n "${FIRST_LIST}p" "$T/defaults/calls.txt")" "gate-status:ready"; then
  ok "the very first bd list of the sweep is the ready queue (before the janitors' reads)"
else bad "the ready queue is not the first read of the sweep: first list = line $FIRST_LIST: [$(sed -n "${FIRST_LIST}p" "$T/defaults/calls.txt")]"; fi

echo "5b. one failed read is absorbed by the retry"
run_scenario retry "$GUARD" 6 GATE_GUARD_PARALLEL=3 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2"
ROUT=$(cat "$T/retry/out.txt")
if has "$ROUT" "could not be read"; then bad "a single failed read (retried OK) still raised a warning"; else ok "the first try at Step 1 fails, the retry reads it: no warning, no fallback"; fi
eq "all 6 taken" "$(closed_count retry)" "6"

echo "5c. Step 1 unreadable after the janitors, the start-of-sweep read had markers: the sweep still works"
run_scenario fallback "$GUARD" 6 GATE_GUARD_PARALLEL=3 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2 3"
FOUT=$(cat "$T/fallback/out.txt")
eq "the 6 markers of the start-of-sweep read are taken" "$(closed_count fallback)" "6"
if has "$FOUT" "working from the 6 marker(s) read at the start of this sweep"; then ok "the fallback is said out loud"; else bad "no fallback warning in the log"; fi

echo "5d. both reads fail: nothing claimed, said so, never 'No work'"
run_scenario blind "$GUARD" 6 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="1 2 3 4"
BOUT=$(cat "$T/blind/out.txt")
eq "nothing taken" "$(closed_count blind)" "0"
if has "$BOUT" "NOT 'no work'" && ! has "$BOUT" "No work. Exiting."; then ok "the blind sweep says it could not read, not 'No work'"; else bad "blind sweep misreported: [$(printf '%s' "$BOUT" | tr '\n' '|' | cut -c1-300)]"; fi

echo "5e. an EMPTY start-of-sweep list is no fallback (it says nothing about ~5 min later)"
run_scenario emptyfirst "$GUARD" 0 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2 3"
EOUT=$(cat "$T/emptyfirst/out.txt")
if has "$EOUT" "NOT 'no work'" && ! has "$EOUT" "No work. Exiting."; then ok "empty at the start + unreadable at Step 1 -> 'could not be read', not 'No work'"; else bad "empty-then-unreadable was reported as empty: [$(printf '%s' "$EOUT" | tr '\n' '|' | cut -c1-300)]"; fi

echo "6. a marker another guard claimed first"
run_scenario stale "$GUARD" 4 GATE_GUARD_PARALLEL=1 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_STALE=ga-m01
SCL=$(closed_ids stale)
if has " $SCL" " ga-m01 "; then bad "marker ga-m01 (claimed by someone else) was closed by this guard"; else ok "the already-claimed marker is not touched"; fi
eq "the rest are taken, oldest first" "$SCL" "ga-m02 ga-m03 ga-m04 "
eq "the stale marker is attempted exactly once (the list keeps showing it)" "$(attempts_of stale ga-m01)" "1"

echo "7. TERM during a sweep ends it (does not go on to the next wave)"
d="$T/sig"; mkdir -p "$d/m" "$d/city/.gc/logs" "$d/tmp"; : > "$d/calls.txt"
i=1
while [ "$i" -le 8 ]; do
  id=$(printf 'ga-m%02d' "$i")
  printf 'type:quality-gate-marker\ngate-status:ready\n' > "$d/m/$id.labels"
  printf 'branch: main\nbead_id: ga-b%02d\nrig: gascity\nauthor: someone\n' "$i" > "$d/m/$id.desc"
  printf '2026-12-09T0%d:%02d:00Z' "$((i / 10))" "$((i % 60))" > "$d/m/$id.created"
  i=$((i+1))
done
sed "s|^GC_CITY=.*|GC_CITY=\"$d/city\"|" "$GUARD" > "$d/guard.sh"
FAKE_DIR="$d" TMPDIR="$d/tmp" PATH="$T/bin:$PATH" FAKE_SHOW_SLEEP=2 GATE_GUARD_PARALLEL=1 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 /bin/bash "$d/guard.sh" > "$d/out.txt" 2>&1 &
GP=$!
w=0; while [ "$(grep -c '^CLOSED ' "$d/calls.txt")" -lt 1 ] && [ "$w" -lt 60 ]; do sleep 1; w=$((w+1)); done
kill -TERM "$GP" 2>/dev/null
wait "$GP" 2>/dev/null; SRC=$?
SN=$(grep -c '^CLOSED ' "$d/calls.txt" || true)
eq "the sweep ended with 143 after TERM" "$SRC" "143"
if [ "$SN" -lt 8 ]; then ok "it did not carry on to the rest of the queue ($SN of 8 taken)"; else bad "TERM did not stop the sweep: $SN of 8 taken"; fi
if has "$(cat "$d/city/.gc/logs/quality-gate-guard.log" 2>/dev/null)" "interrupted by a signal"; then ok "the interruption is logged"; else bad "no 'interrupted by a signal' line"; fi
LEFT=$(ls -A "$d/tmp" 2>/dev/null | wc -l | tr -d ' ')
eq "no hand-off scratch dir is left behind" "$LEFT" "0"

echo "8. mutants: the same scenarios must FAIL when a rule is reverted"
# 7a: the original bug — one marker per sweep (the cap pinned to 1).
grep -q '^  _max=\$(gate_cfg_int "\${GATE_GUARD_MAX_MARKERS_PER_SWEEP:-}" 9 1)$' "$GUARD" \
  || { bad "mutant 7a: the cap line was not found in the guard — the mutation would not apply"; }
sed 's|^  _max=\$(gate_cfg_int "\${GATE_GUARD_MAX_MARKERS_PER_SWEEP:-}" 9 1)$|  _max=1|' "$GUARD" > "$T/mutant-1-per-sweep.sh"
if cmp -s "$GUARD" "$T/mutant-1-per-sweep.sh"; then bad "mutant 7a is identical to the guard (mutation did not apply)"; else
  run_scenario mut1 "$T/mutant-1-per-sweep.sh" 10 GATE_GUARD_SWEEP_BUDGET_SECONDS=600
  M1=$(closed_count mut1)
  if [ "$M1" -lt 3 ]; then ok "mutant 'one marker per sweep' is caught: only $M1 taken (< 3)"; else bad "mutant 'one marker per sweep' survived: $M1 taken"; fi
fi
# 7b: forget which markers this sweep already handed out.
grep -q '^    _attempted="\$_attempted\$_ids"$' "$GUARD" || bad "mutant 7b: the attempted-set line was not found in the guard"
sed 's|^    _attempted="\$_attempted\$_ids"$|    _attempted=""|' "$GUARD" > "$T/mutant-no-attempted.sh"
if cmp -s "$GUARD" "$T/mutant-no-attempted.sh"; then bad "mutant 7b is identical to the guard (mutation did not apply)"; else
  run_scenario mut2 "$T/mutant-no-attempted.sh" 4 GATE_GUARD_PARALLEL=1 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_STALE=ga-m01
  M2=$(attempts_of mut2 ga-m01)
  if [ "$M2" -gt 1 ]; then ok "mutant 'no attempted-set' is caught: the stale marker was attempted $M2 times"; else bad "mutant 'no attempted-set' survived ($M2 attempt)"; fi
fi

# 7c: back to --all.
sed 's|--status open,in_progress --limit 0 --include-infra|--all --limit 0 --include-infra|' "$GUARD" > "$T/mutant-all.sh"
if cmp -s "$GUARD" "$T/mutant-all.sh"; then bad "mutant 7c is identical to the guard (mutation did not apply)"; else
  run_scenario mut3 "$T/mutant-all.sh" 3 GATE_GUARD_SWEEP_BUDGET_SECONDS=600
  if ready_query_ok mut3; then bad "mutant '--all' survived: the query shape check passed"; else ok "mutant '--all' is caught by the query shape check"; fi
fi
# 7d: no retry (one try).
sed 's|GATE_GUARD_READ_TRIES:-2|GATE_GUARD_READ_TRIES:-1|' "$GUARD" > "$T/mutant-noretry.sh"
if cmp -s "$GUARD" "$T/mutant-noretry.sh"; then bad "mutant 7d is identical to the guard (mutation did not apply)"; else
  run_scenario mut4 "$T/mutant-noretry.sh" 6 GATE_GUARD_PARALLEL=3 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2"
  if has "$(cat "$T/mut4/out.txt")" "could not be read"; then ok "mutant 'no retry' is caught: the single failed read raised the warning"; else bad "mutant 'no retry' survived"; fi
fi
# 7e: no fallback to the start-of-sweep read.
sed 's|elif \[ "${GATE_PREFETCH_COUNT:-0}" -gt 0 \]; then|elif false; then|' "$GUARD" > "$T/mutant-nofallback.sh"
if cmp -s "$GUARD" "$T/mutant-nofallback.sh"; then bad "mutant 7e is identical to the guard (mutation did not apply)"; else
  run_scenario mut5 "$T/mutant-nofallback.sh" 6 GATE_GUARD_PARALLEL=3 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2 3"
  M5=$(closed_count mut5)
  if [ "$M5" -eq 0 ]; then ok "mutant 'no fallback' is caught: the sweep that paid for the janitors took nothing"; else bad "mutant 'no fallback' survived ($M5 taken)"; fi
fi
# 7f: fall back even on an EMPTY start-of-sweep list (empty-vs-unreadable collapse).
sed 's|elif \[ "${GATE_PREFETCH_COUNT:-0}" -gt 0 \]; then|elif [ "${GATE_PREFETCH_COUNT:-0}" -ge 0 ]; then|' "$GUARD" > "$T/mutant-emptyfallback.sh"
if cmp -s "$GUARD" "$T/mutant-emptyfallback.sh"; then bad "mutant 7f is identical to the guard (mutation did not apply)"; else
  run_scenario mut6 "$T/mutant-emptyfallback.sh" 0 GATE_GUARD_SWEEP_BUDGET_SECONDS=600 FAKE_LIST_FAIL_ON="2 3"
  if has "$(cat "$T/mut6/out.txt")" "No work. Exiting."; then ok "mutant 'fallback on empty' is caught: an unreadable queue was reported as 'No work'"; else bad "mutant 'fallback on empty' survived"; fi
fi

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
