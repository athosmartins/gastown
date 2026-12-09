#!/usr/bin/env bash
# gate-epog6xe-phase-c-ready-first.selftest.sh (ga-epog6xe)
#
# Phase C walks the in-flight runs in the order bd lists them (oldest first), one finalize at a time (2.5-4 min each, a pre-admission
# budget cuts the round: ga-yjrg7n6). A run whose reviewers have ALREADY delivered (every verdict bead closed) waited behind runs that
# were only "still in flight" — measured on ga-ulch8ei, whose PASS sat for a whole round while older runs without a verdict were
# checked first — and a P0 that is hurting a customer waited behind a P3. Phase C now checks, in this order:
#   1. the runs whose verdict beads are ALL closed (at least one, and as many as the run requires) — the verdict is delivered
#   2. inside each group: the source bead that is a P0 bug with impacto:dano-ao-vivo first (the marker queue's own exception,
#      ga-emgkvn), then the runs the last round did not reach (ga-yjrg7n6 rotation), then by source-bead priority P0..P4, a source
#      bead that could not be read last — and ties keep the order they came in.
# Inert states (three-state reads: has / has-not / cannot-know): a verdict list that cannot be read → the order Phase C always had,
# never an invented one; a source bead that cannot be read → no priority, after every run whose priority is known, never P0.
#
# What this proves (no live Dolt / gc / launchd; the real functions of the real dispatcher, and the real script as a real process in a
# scratch city):
#   1. gate_phase_c_order_ready_first (pure): closed-verdict run ahead of an open-verdict one; a run with NO verdict bead, with fewer
#      closed than required_reviewers, or with one bead still open is not ready; dano > deferred > priority; unreadable priority last;
#      ties keep their order; nothing lost or doubled; unreadable inputs come back untouched and the reason goes to stderr.
#   2. gate_phase_c_order_ready_first_run (the reads): one run needs no read; the closed-verdict read is bounded by the oldest run's
#      created_at; a read that fails or is not a list → natural order and a warning, the priority is not applied either.
#   3. the REAL dispatcher as a real process: four in-flight runs, an open-verdict run ahead of a closed-verdict run in bd's own
#      listing → the closed one is checked first; the verdict read failing → bd's order; GATE_PHASE_C_READY_FIRST=0 → bd's order;
#      a Phase-C-only child is handed its runs and does not reorder.
#   4. the checks have teeth: removing the ready key, counting a run with no verdict bead as ready, or reordering on an unreadable
#      read turns a check red.
#
# Exit 0 iff every assertion holds.
# Test seam: QG_EPOG6XE_DISPATCHER points the checks at another dispatcher file. Run on the previous HEAD's dispatcher this FAILS
# (the function does not exist there, and section 3 sees the runs checked in bd's order).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_EPOG6XE_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$SELF_DIR/../../.." && pwd)"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-epog6xe.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
# The dispatcher puts its lock dir under $TMPDIR at source time: keep it in the scratch dir, never the real one.
export TMPDIR="$ROOT/tmp"
mkdir -p "$TMPDIR"

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" >/dev/null 2>&1 \
  || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }
set +e   # the dispatcher turns errexit on; the harness counts failures instead

# On a dispatcher without the change the pure sections are skipped (and counted red) — section 3 still runs, so the missing behaviour
# shows up as the wrong ORDER of a real sweep and not only as a missing name.
HAVE_FN=1
for _fn in gate_phase_c_order_ready_first gate_phase_c_order_ready_first_run; do
  type "$_fn" >/dev/null 2>&1 || { bad "$_fn is not defined by the dispatcher (ga-epog6xe missing?)"; HAVE_FN=0; }
done

LOGF="$ROOT/log.txt"; : > "$LOGF"
log()  { printf '%s\n' "$*" >> "$LOGF"; }
warn() { printf 'WARN %s\n' "$*"; }
err()  { printf 'ERR %s\n' "$*" >> "$LOGF"; }
ids()  { jq -r '[.[].id] | join(" ")'; }

# ── fixtures ───────────────────────────────────────────────────────────────────
mk_run() {   # mk_run <id> [required_reviewers] [created_at] → a run bead
  printf '{"id":"%s","created_at":"%s","description":"source_bead: b-%s\\nrequired_reviewers: %s\\nbranch: br-%s"}' "$1" "${3:-2026-10-29T00:00:00Z}" "$1" "${2:-1}" "$1"
}
mk_v() {     # mk_v <id> <status> <run> [verdict-label] → a verdict bead
  printf '{"id":"%s","status":"%s","labels":["gate-run:%s","reviewer-index:1","type:quality-gate-verdict"%s]}' "$1" "$2" "$3" "${4:+,\"$4\"}"
}
arr() { local IFS=,; printf '[%s]' "$*"; }
with_src() {   # with_src <runs-json> <id> <priority> <type> <dano yes|no|unreadable> → the run gets the annotation Step 0b-1 writes
  printf '%s' "$1" | jq -c --arg id "$2" --argjson p "$3" --arg t "$4" --arg d "$5" 'map(if .id == $id then . + {src_class:{state:"ok",bead:("b-"+.id),priority:$p,type:$t,dano:$d}} else . end)'
}
no_src() {     # no_src <runs-json> <id> → the run was annotated "unreadable"
  printf '%s' "$1" | jq -c --arg id "$2" 'map(if .id == $id then . + {src_class:{state:"unreadable",why:"not-read"}} else . end)'
}

if [ "$HAVE_FN" = "1" ]; then
# ── 1. the pure ordering ───────────────────────────────────────────────────────
echo "── 1. gate_phase_c_order_ready_first (pure) ──"
RUNS="$(arr "$(mk_run r1)" "$(mk_run r2)" "$(mk_run r3)" "$(mk_run r4)")"
OPEN="$(arr "$(mk_v v1 in_progress r1 verdict:pending)" "$(mk_v v2 open r2 verdict:pending)")"
CLOSED="$(arr "$(mk_v v3 closed r3 verdict:PASS)" "$(mk_v v4 closed r4 verdict:FAIL)")"
ord() { gate_phase_c_order_ready_first "$1" "$2" "$3" "${4:-}" 2>/dev/null | ids; }

eq "THE BASE CASE — open-verdict runs r1 r2 ahead of closed-verdict runs r3 r4 → the closed ones come first, each group in its own order" "$(ord "$RUNS" "$OPEN" "$CLOSED")" "r3 r4 r1 r2"
eq "a closed verdict with no verdict:PASS|FAIL label (the label race, ga-86l90a8; the reviewer died) is still a DELIVERED close: Phase C finalizes it now" \
   "$(ord "$RUNS" "$OPEN" "$(arr "$(mk_v v3 closed r3 verdict:pending)")")" "r3 r1 r2 r4"
eq "no verdict bead at all for r4 → r4 is NOT ready (nothing was delivered: a run with no verdict beads must never look finished)" \
   "$(ord "$RUNS" "$OPEN" "$(arr "$(mk_v v3 closed r3 verdict:PASS)")")" "r3 r1 r2 r4"
eq "one verdict bead closed, a second of the SAME run still open → not ready" \
   "$(ord "$RUNS" "$(arr "$(mk_v v1 in_progress r1)" "$(mk_v v2 open r2)" "$(mk_v v9 open r3)")" "$CLOSED")" "r4 r1 r2 r3"
eq "a run that requires 2 reviewers with 1 closed verdict bead (the second not created/closed yet) → not ready; with 2 closed → ready" \
   "$(ord "$(arr "$(mk_run r1)" "$(mk_run r2 2)" "$(mk_run r3 2)")" "[]" "$(arr "$(mk_v a closed r2)" "$(mk_v b closed r3)" "$(mk_v c closed r3)")")" "r3 r1 r2"
eq "required_reviewers missing from the description → 1 is enough (never a run held back for a field that is not there)" \
   "$(ord '[{"id":"r1"},{"id":"r2"}]' "[]" "$(arr "$(mk_v a closed r2)")")" "r2 r1"
eq "everything ready → bd's order kept (ties keep their order)" "$(ord "$RUNS" "[]" "$(arr "$(mk_v a closed r1)" "$(mk_v b closed r2)" "$(mk_v c closed r3)" "$(mk_v d closed r4)")")" "r1 r2 r3 r4"
eq "nothing ready → bd's order kept" "$(ord "$RUNS" "$OPEN" "[]")" "r1 r2 r3 r4"
eq "empty open and empty closed lists are READABLE answers (\"no verdict yet\"): the order is kept, no warning" \
   "$(gate_phase_c_order_ready_first "$RUNS" "[]" "[]" "" 2>&1 >/dev/null | wc -l | tr -d ' ')" "0"
eq "the count is kept and no run is doubled" "$(gate_phase_c_order_ready_first "$RUNS" "$OPEN" "$CLOSED" "r2" 2>/dev/null | jq 'length')" "4"
eq "an empty array stays an empty array" "$(gate_phase_c_order_ready_first "[]" "$OPEN" "$CLOSED" "" 2>/dev/null)" "[]"

# priority inside the ready group (all four ready)
ALLCL="$(arr "$(mk_v a closed r1)" "$(mk_v b closed r2)" "$(mk_v c closed r3)" "$(mk_v d closed r4)")"
P="$RUNS"; P="$(with_src "$P" r1 3 task no)"; P="$(with_src "$P" r2 1 task no)"; P="$(with_src "$P" r3 2 feature no)"; P="$(with_src "$P" r4 0 bug no)"
eq "ready runs go by source-bead priority P0 → P3" "$(ord "$P" "[]" "$ALLCL")" "r4 r2 r3 r1"
P2="$(with_src "$RUNS" r1 1 task no)"; P2="$(with_src "$P2" r2 0 bug yes)"; P2="$(with_src "$P2" r3 0 bug no)"; P2="$(with_src "$P2" r4 2 task no)"
eq "a P0 bug with impacto:dano-ao-vivo is first, ahead of a plain P0 (ga-emgkvn)" "$(ord "$P2" "[]" "$ALLCL")" "r2 r3 r1 r4"
P3="$(with_src "$RUNS" r1 1 bug yes)"; P3="$(with_src "$P3" r2 2 task no)"; P3="$(with_src "$P3" r3 0 task yes)"; P3="$(with_src "$P3" r4 3 task no)"
eq "the label counts only on a P0 BUG: on a P1 bug and on a P0 task it does nothing (r3 P0 task, r1 P1 bug, r2 P2, r4 P3)" "$(ord "$P3" "[]" "$ALLCL")" "r3 r1 r2 r4"
P4="$(with_src "$RUNS" r1 1 task no)"; P4="$(no_src "$P4" r2)"; P4="$(with_src "$P4" r3 4 task no)"
eq "a source bead that could not be read (r2, r4 have none/unreadable) sorts after every known priority, even P4, and never as P0; ties keep order" "$(ord "$P4" "[]" "$ALLCL")" "r1 r3 r2 r4"
P5="$(with_src "$RUNS" r1 3 task no)"; P5="$(with_src "$P5" r2 1 task no)"; P5="$(with_src "$P5" r3 0 bug yes)"; P5="$(with_src "$P5" r4 2 task no)"
eq "ready beats priority: a P0/dano run with an OPEN verdict (r3) goes after the ready P3 (r1) and P1 (r2), but ahead of the other open one (r4, P2)" \
   "$(ord "$P5" "$(arr "$(mk_v v3 open r3)" "$(mk_v v4 open r4)")" "$(arr "$(mk_v a closed r1)" "$(mk_v b closed r2)")")" "r2 r1 r3 r4"
eq "rotation (ga-yjrg7n6): among runs of the same dano class the ones the last round did not reach (r1 r3) go before the others, whatever their priority" \
   "$(ord "$P" "[]" "$ALLCL" "r1 r3")" "r3 r1 r4 r2"
eq "…but a P0/dano run still goes before a deferred plain run (a customer is being hurt now)" \
   "$(ord "$P2" "[]" "$ALLCL" "r1 r4")" "r2 r1 r4 r3"
eq "a deferred id that is not running any more is ignored" "$(ord "$RUNS" "$OPEN" "$CLOSED" "r9")" "r3 r4 r1 r2"
eq "the annotation of the rank is on every run (the sweep log reads it)" "$(gate_phase_c_order_ready_first "$RUNS" "$OPEN" "$CLOSED" "" 2>/dev/null | jq -c '[.[].gate_pc_rank.ready]')" "[true,true,false,false]"

# unreadable inputs → bd's order, byte for byte, and said on STDERR (stdout is the array the caller captures)
for _case in 'open|not json at all' 'open|{"error":"x"}' 'open|' 'open|null' 'closed|not json at all' 'closed|{"error":"x"}' 'closed|' 'closed|"[]"'; do
  _w="${_case%%|*}"; _v="${_case#*|}"
  if [ "$_w" = "open" ]; then _o="$_v"; _c="$CLOSED"; else _o="$OPEN"; _c="$_v"; fi
  eq "the $_w verdict list is [$_v] → the runs come back untouched" "$(gate_phase_c_order_ready_first "$RUNS" "$_o" "$_c" "" 2>/dev/null)" "$RUNS"
  eq "…and it is said on stderr, not stdout" "$(gate_phase_c_order_ready_first "$RUNS" "$_o" "$_c" "" 2>&1 >/dev/null | grep -c 'natural order')" "1"
  eq "…and stdout carries nothing but the array" "$(gate_phase_c_order_ready_first "$RUNS" "$_o" "$_c" "" 2>/dev/null | jq -c 'type')" '"array"'
done
eq "the priority is not applied either when the verdict read is unreadable (natural order, not a half-invented one)" "$(gate_phase_c_order_ready_first "$P" "not json" "$ALLCL" "" 2>/dev/null)" "$P"
for _bad in '' 'not json' '{"a":1}' 'null'; do
  eq "the runs list is [$_bad] → returned unchanged" "$(gate_phase_c_order_ready_first "$_bad" "$OPEN" "$CLOSED" "" 2>/dev/null)" "$_bad"
done

# ── 2. the reads (stubs: no bd call may reach a real city) ─────────────────────
echo "── 2. gate_phase_c_order_ready_first_run (the reads) ──"
CALLS="$ROOT/calls.txt"; : > "$CALLS"
STUB_OPEN="$OPEN"; STUB_CLOSED="$CLOSED"; STUB_ENRICH_FAIL=0
_gate_midsweep_read() {   # the real one returns rc 1 and nothing for anything that is not a JSON array
  printf 'read %s\n' "$*" >> "$CALLS"
  case "$*" in
    *"--status closed"*) [ "$STUB_CLOSED" = "FAIL" ] && return 1; printf '%s\n' "$STUB_CLOSED" ;;
    *) [ "$STUB_OPEN" = "FAIL" ] && return 1; printf '%s\n' "$STUB_OPEN" ;;
  esac
}
gate_src_class_enrich() { printf 'enrich\n' >> "$CALLS"; if [ "$STUB_ENRICH_FAIL" = "1" ]; then printf '%s' "$1"; else printf '%s' "$ENRICHED"; fi; }
ENRICHED="$RUNS"
RUNS_DATES="$(arr "$(mk_run r1 1 2026-10-29T03:00:00Z)" "$(mk_run r2 1 2026-10-29T01:00:00Z)" "$(mk_run r3 1 2026-10-29T02:00:00Z)" "$(mk_run r4 1 2026-10-29T04:00:00Z)")"
ENRICHED="$RUNS_DATES"
RES="$(gate_phase_c_order_ready_first_run "$RUNS_DATES" "" 2>/dev/null | ids)"
eq "the reads and the order: closed-verdict runs first (r3 r4), then r1 r2" "$RES" "r3 r4 r1 r2"
eq "the closed-verdict read is bounded by the OLDEST run's created_at (a verdict is closed after its run was created)" "$(grep -c -e '--closed-after 2026-10-29T01:00:00Z' "$CALLS")" "1"
eq "…and asks for closed verdict beads only, all of them (--limit comes from the reader)" "$(grep -c -e 'read --status closed.*-l type:quality-gate-verdict' "$CALLS")" "1"
eq "…and one read for the verdict beads that are not closed" "$(grep -c -e '^read -l type:quality-gate-verdict$' "$CALLS")" "1"
eq "…and the source-bead classes are asked for the same runs" "$(grep -c '^enrich$' "$CALLS")" "1"
: > "$CALLS"
RES="$(gate_phase_c_order_ready_first_run "$(arr "$(mk_run r1)")" "" 2>/dev/null | ids)"
eq "a single run: nothing to order, nothing read" "$RES|$(wc -l < "$CALLS" | tr -d ' ')" "r1|0"
: > "$CALLS"
eq "no run: an empty array, nothing read" "$(gate_phase_c_order_ready_first_run "[]" "" 2>/dev/null)|$(wc -l < "$CALLS" | tr -d ' ')" "[]|0"
STUB_CLOSED="FAIL"; ENRICHED="$P"
eq "the closed-verdict read fails → natural order (and NOT the priority order of the annotated list)" "$(gate_phase_c_order_ready_first_run "$RUNS" "" 2>/dev/null)" "$RUNS"
eq "…and it is said on stderr" "$(gate_phase_c_order_ready_first_run "$RUNS" "" 2>&1 >/dev/null | grep -c 'natural order')" "1"
STUB_CLOSED="$CLOSED"; STUB_OPEN="FAIL"
eq "the open-verdict read fails → natural order" "$(gate_phase_c_order_ready_first_run "$RUNS" "" 2>/dev/null)" "$RUNS"
STUB_OPEN="$OPEN"; STUB_CLOSED="not a list"
eq "a read that answers something that is not a list → natural order" "$(gate_phase_c_order_ready_first_run "$RUNS" "" 2>/dev/null)" "$RUNS"
STUB_CLOSED="$CLOSED"
NOCREATED='[{"id":"r1","description":"required_reviewers: 1"},{"id":"r2","description":"required_reviewers: 1"}]'
eq "no created_at on any run: the read cannot be bounded → natural order, said" "$(gate_phase_c_order_ready_first_run "$NOCREATED" "" 2>&1 | grep -c 'natural order')" "1"
STUB_ENRICH_FAIL=1; ENRICHED="$P"
eq "the source-bead classes could not be read (enrich hands the runs back unannotated) → ready-first alone applies" "$(gate_phase_c_order_ready_first_run "$RUNS_DATES" "" 2>/dev/null | ids)" "r3 r4 r1 r2"
STUB_ENRICH_FAIL=0; ENRICHED="$(with_src "$RUNS_DATES" r2 0 bug yes)"
eq "the annotated classes are used: r2 is a P0/dano run with an open verdict → after the delivered ones, ahead of r1" "$(gate_phase_c_order_ready_first_run "$RUNS_DATES" "" 2>/dev/null | ids)" "r3 r4 r2 r1"
ENRICHED="$(printf '%s' "$RUNS_DATES" | jq -c '.[0:2]')"
eq "an enrich that comes back with another list (a run lost) → its list is NOT used (no run is ever lost); ready-first applies to the runs as read" "$(gate_phase_c_order_ready_first_run "$RUNS_DATES" "" 2>/dev/null | ids)" "r3 r4 r1 r2"
ENRICHED="not json"
eq "an enrich that comes back with junk → ready-first on the runs as read" "$(gate_phase_c_order_ready_first_run "$RUNS_DATES" "" 2>/dev/null | ids)" "r3 r4 r1 r2"
unset -f _gate_midsweep_read gate_src_class_enrich
fi

# ── 3. the real dispatcher, as a real process ──────────────────────────────────
echo "── 3. Phase C as a real process: four in-flight runs, the open-verdict ones listed first ──"
CITY2="$ROOT/city2"; A2="$CITY2/packs/town-deltas/assets"
mkdir -p "$A2" "$CITY2/.gc/logs" "$ROOT/fakebin" "$ROOT/tmp3"
ln -s "$REPO_ROOT/scripts" "$CITY2/scripts"
ln -s "$REPO_ROOT/agents" "$CITY2/agents"
for _f in "$SELF_DIR"/*; do
  _b="$(basename "$_f")"
  case "$_b" in quality-gate-dispatcher.sh) continue ;; esac
  if [ -f "$_f" ] && grep -q '^GC_CITY="/Users/athos/gt/.gascity-gastown-hq"' "$_f" 2>/dev/null; then
    sed "s|^GC_CITY=\"/Users/athos/gt/.gascity-gastown-hq\"|GC_CITY=\"$CITY2\"|" "$_f" > "$A2/$_b"
  else
    ln -s "$_f" "$A2/$_b"
  fi
done
stage_dispatcher() {   # stage_dispatcher <file> <name> → path of that file aimed at the scratch city (the real city is never run)
  sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$1" > "$A2/$2"
  echo "$A2/$2"
}
STAGED="$(stage_dispatcher "$DISPATCHER" quality-gate-dispatcher.sh)"
BDLOG="$ROOT/bd-calls.txt"
# fakes: no bd/gc call may reach the real city. bd lists four runs in THIS order: r1 r2 (reviewers still working: open verdict beads),
# r3 r4 (verdicts delivered: closed verdict beads). Source beads: b1 P1 task, b2 P0 bug + dano-ao-vivo, b3 P2 task, b4 P0 bug + dano.
# The rig the runs name does not exist, so each run ends in "could not resolve rig context" — one line per run, in the order checked.
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
printf '%s\n' "$*" >> "${FAKE_BD_LOG:-/dev/null}"
case "$*" in
  # ga-nvd46nx.1: the two verdict reads are `bd sql` (label index) now, not `bd list`; rows are one per (bead, label): issue_id, label, status
  *" sql "*"label = 'type:quality-gate-verdict'"*"i.status = 'closed'"*)
    [ -n "${FAKE_CLOSED_FAILS:-}" ] && { echo "boom" >&2; exit 1; }
    echo '[{"issue_id":"v3","label":"gate-run:r3","status":"closed"},{"issue_id":"v3","label":"type:quality-gate-verdict","status":"closed"},{"issue_id":"v3","label":"verdict:PASS","status":"closed"},{"issue_id":"v4","label":"gate-run:r4","status":"closed"},{"issue_id":"v4","label":"type:quality-gate-verdict","status":"closed"},{"issue_id":"v4","label":"verdict:PASS","status":"closed"}]' ;;
  *" sql "*"label = 'type:quality-gate-verdict'"*"i.status <> 'closed'"*)
    echo '[{"issue_id":"v1","label":"gate-run:r1","status":"in_progress"},{"issue_id":"v1","label":"type:quality-gate-verdict","status":"in_progress"},{"issue_id":"v1","label":"verdict:pending","status":"in_progress"},{"issue_id":"v2","label":"gate-run:r2","status":"open"},{"issue_id":"v2","label":"type:quality-gate-verdict","status":"open"},{"issue_id":"v2","label":"verdict:pending","status":"open"}]' ;;
  *gate-status:running*)
    for i in 1 2 3 4; do
      d="source_bead: b$i\nauthor: x\nrig: norig\nbranch: br$i\ntier: code\nrequired_reviewers: 1\nbranch_sha: abc\nmarker_id: m$i\nstarted_at: 2026-10-29T00:00:00Z\nverdict_timeout_minutes: 22"
      s="${s:+$s,}{\"id\":\"r$i\",\"title\":\"gate-run: br$i (b$i)\",\"created_at\":\"2026-10-29T0$i:00:00Z\",\"labels\":[\"type:quality-gate-run\",\"gate-status:running\",\"source-bead:b$i\"],\"description\":\"$d\"}"
    done
    echo "[$s]" ;;
  *"--status closed"*type:quality-gate-verdict*)
    [ -n "${FAKE_CLOSED_FAILS:-}" ] && { echo "boom" >&2; exit 1; }
    echo '[{"id":"v3","status":"closed","labels":["gate-run:r3","type:quality-gate-verdict","verdict:PASS"]},{"id":"v4","status":"closed","labels":["gate-run:r4","type:quality-gate-verdict","verdict:PASS"]}]' ;;
  *-l\ type:quality-gate-verdict*)
    echo '[{"id":"v1","status":"in_progress","labels":["gate-run:r1","type:quality-gate-verdict","verdict:pending"]},{"id":"v2","status":"open","labels":["gate-run:r2","type:quality-gate-verdict","verdict:pending"]}]' ;;
  *" show "*)
    echo '[{"id":"b1","priority":1,"issue_type":"task"},{"id":"b2","priority":0,"issue_type":"bug","labels":["impacto:dano-ao-vivo"]},{"id":"b3","priority":2,"issue_type":"task"},{"id":"b4","priority":0,"issue_type":"bug","labels":["impacto:dano-ao-vivo"]}]' ;;
  *gate-status:queued*) echo '[]' ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
cat > "$ROOT/fakebin/gc" <<'FAKEGC'
#!/bin/bash
case "$*" in *"rig list"*) echo '{"rigs":[]}' ;; esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG3="$CITY2/.gc/logs/quality-gate-dispatcher.log"
LOCK3="$ROOT/tmp3/quality-gate-dispatcher$(printf '%s' "$CITY2" | tr '/ ' '__').lock.d"
sweep() {   # sweep <script> [child-runs] → one sweep (or a Phase-C-only child of THIS shell); the log stays in $LOG3. Env passes through.
  : > "$LOG3"; : > "$BDLOG"
  local _script="$1" _child="${2:-}" p n=0
  if [ -n "$_child" ]; then
    mkdir -p "$LOCK3"; printf '%s\n' "$$:tok" > "$LOCK3/heartbeat"
    PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp3" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache3" DRAIN_WINDOW_OVERRIDE="OPEN" FAKE_BD_LOG="$BDLOG" \
      GATE_PREADMIT_BUDGET_SECS=0 GATE_PHASE_C_ONLY=1 GATE_PHASE_C_ONLY_RUNS="$_child" GATE_LOCK_BORROW_TOKEN="$$:tok" \
      bash "$_script" >/dev/null 2>&1 &
  else
    PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp3" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache3" DRAIN_WINDOW_OVERRIDE="OPEN" FAKE_BD_LOG="$BDLOG" \
      GATE_PREADMIT_BUDGET_SECS="${GATE_PREADMIT_BUDGET_SECS:-0}" bash "$_script" >/dev/null 2>&1 &
  fi
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done   # 2 min watchdog
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
  local _rc=$?; rm -rf "$LOCK3"; return $_rc
}
reached() {   # the runs the last sweep started, in order: "r4 r3 r2 r1"
  grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG3" | sed 's/gate-run \(r[0-9]\) .*/\1/' | tr '\n' ' ' | sed 's/ $//'
}

sweep "$STAGED"; _rc=$?
eq "the sweep ends normally" "$_rc" "0"
eq "THE FIX — bd lists r1 r2 (open verdicts) before r3 r4 (delivered): the delivered ones are checked first, the P0/dano r4 before r3, then r2 (P0/dano) before r1" "$(reached)" "r4 r3 r2 r1"
case "$(cat "$LOG3")" in *"Phase C"*"ga-epog6xe"*) ok "…and the log says the order was changed, with the ticket" ;; *) bad "no Phase C line naming ga-epog6xe: $(grep 'Phase C' "$LOG3" | cut -c1-200 | tr '\n' '|')" ;; esac

FAKE_CLOSED_FAILS=1 sweep "$STAGED"; _rc=$?
eq "the closed-verdict read fails: the sweep still ends normally" "$_rc" "0"
eq "…and Phase C checks the runs in bd's own order (inert, nothing invented)" "$(reached)" "r1 r2 r3 r4"
eq "…and says so in the real log" "$(grep -c 'natural order' "$LOG3")" "1"

GATE_PHASE_C_READY_FIRST=0 sweep "$STAGED"; _rc=$?
eq "GATE_PHASE_C_READY_FIRST=0 (the off switch): bd's own order" "$(reached)" "r1 r2 r3 r4"
eq "…and no verdict read is made for the ordering" "$(grep -c 'type:quality-gate-verdict' "$BDLOG")" "0"

GATE_PREADMIT_BUDGET_SECS=150 sweep "$STAGED"; _rc=$?
eq "with the pre-admission budget on (150 s, the default), the order is the same" "$(reached)" "r4 r3 r2 r1"

# THE CHILD: handed exactly the runs to collect, it neither reads nor reorders
sweep "$STAGED" "r3 r1"; _rc=$?
eq "a Phase-C-only child handed 'r3 r1' checks them in bd's order (it neither reorders nor reads the verdicts)" "$(reached)" "r1 r3"
eq "…and makes no verdict read of its own" "$(grep -c 'type:quality-gate-verdict' "$BDLOG")" "0"

# ── 4. the checks have teeth ───────────────────────────────────────────────────
echo "── 4. mutants ──"
mutant_sub() {   # mutant_sub <name> <from> <to> → path of the dispatcher with exactly one occurrence of <from> replaced by <to> ("" if not exactly one)
  local out="$ROOT/mutant-$1.sh"
  MS_FROM="$2" MS_TO="$3" awk '{ i = index($0, ENVIRON["MS_FROM"]); if (i > 0) { $0 = substr($0, 1, i - 1) ENVIRON["MS_TO"] substr($0, i + length(ENVIRON["MS_FROM"])); n++ } print } END { exit (n == 1 ? 0 : 3) }' "$DISPATCHER" > "$out" \
    && echo "$out" || echo ""
}
probe_pure() {   # probe_pure <dispatcher> <open> <closed> → the order the (possibly mutated) pure function gives for the base case
  (
    export TMPDIR="$ROOT/tmp-probe"; mkdir -p "$TMPDIR"
    GATE_DISPATCHER_LIB_ONLY=1 source "$1" >/dev/null 2>&1 || { echo "SOURCE_FAIL"; exit 0; }
    set +e
    warn() { :; }; log() { :; }
    gate_phase_c_order_ready_first "$RUNS" "$2" "$3" "" 2>/dev/null | jq -r '[.[].id] | join(" ")'
  )
}
if [ "$HAVE_FN" = "1" ]; then
  M="$(mutant_sub noready 'if (.r.gate_pc_rank.ready) then 0 else 1 end' 'if (.r.gate_pc_rank.ready) then 0 else 0 end')"
  if [ -n "$M" ]; then eq "mutant: the ready key does nothing → bd's order comes back (the base-case check goes red)" "$(probe_pure "$M" "$OPEN" "$CLOSED")" "r1 r2 r3 r4"
  else bad "mutant noready: the anchor line is not there exactly once"; fi
  M="$(mutant_sub zeroready '(($c[$id] // 0) >= ($r | need))' '(($c[$id] // 0) >= 0)')"
  if [ -n "$M" ]; then eq "mutant: a run with no verdict bead counts as ready → r4 jumps ahead of r1 r2 (the check goes red)" "$(probe_pure "$M" "$OPEN" "$(arr "$(mk_v v3 closed r3 verdict:PASS)")")" "r3 r4 r1 r2"
  else bad "mutant zeroready: the anchor line is not there exactly once"; fi
  M="$(mutant_sub openignored 'and (($o[$id] // 0) == 0)' 'and true')"
  if [ -n "$M" ]; then eq "mutant: a run with a verdict bead still open is ready too → r1 goes ahead of r3 (the check goes red)" "$(probe_pure "$M" "$(arr "$(mk_v v1 in_progress r1)")" "$(arr "$(mk_v a closed r1)" "$(mk_v c closed r3)")")" "r1 r3 r2 r4"
  else bad "mutant openignored: the anchor line is not there exactly once"; fi
  M="$(mutant_sub loudfail 'natural order this round (ga-epog6xe)." >&2' 'natural order this round (ga-epog6xe)."')"
  if [ -n "$M" ]; then
    eq "mutant: the warning on stdout → the array the caller captures is no longer an array (the check goes red)" "$( (export TMPDIR="$ROOT/tmp-probe"; GATE_DISPATCHER_LIB_ONLY=1 source "$M" >/dev/null 2>&1; set +e; warn() { printf 'WARN %s\n' "$*"; }; gate_phase_c_order_ready_first "$RUNS" "not json" "$CLOSED" "" 2>/dev/null | jq -c 'type' 2>/dev/null || echo "not-json") )" "not-json"
  else bad "mutant loudfail: the anchor line is not there exactly once"; fi
fi
M="$(mutant_sub noreorder '"${GATE_PHASE_C_READY_FIRST:-1}" != "0" ]; then' '"${GATE_PHASE_C_READY_FIRST:-1}" != "0" ] && false; then')"
if [ -n "$M" ]; then
  MS="$(stage_dispatcher "$M" mutant-noreorder.sh)"
  sweep "$MS"
  eq "mutant: the call is not made → a real sweep checks bd's order again (the section 3 check goes red)" "$(reached)" "r1 r2 r3 r4"
else bad "mutant noreorder: the anchor line is not there exactly once"; fi

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
