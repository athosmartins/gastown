#!/usr/bin/env bash
# story-delivery-task-reconciler-batch.test.sh — ga-itrqx8q. Step 1b (the gate:passed task/bug reconciler) acted on ONE
# bead per sweep, and a sweep is >= 6 min (launchd StartInterval=309s) and ~1 h while stories are being delivered, so
# merged beads closed at ~1 per 6 min: wa-plbaqm (P0, blocks wa-5nl4cb) waited 126 min from the gate PASS to its close
# (median 104 min over 21 closes in WA, 07/12). It now acts on up to TASK_MAX_ACTS_PER_SWEEP (default 10) per sweep.
# Drives the REAL Step 1b block (like story-delivery-task-reconciler.test.sh): bd/gc stubbed, a real git repo as merge proof.
#   B1 3 closable beads, default cap -> all closed in ONE sweep    B2 cap=2 -> exactly 2; cap=1 -> exactly 1 (old behaviour)
#   B3 a vetoed candidate does not use up the cap                  B4 a close that FAILS uses it up (a broken bd is bounded)
#   B5 a re-arm (delivery:deploy-pending) is an act                B6 a cap that is no positive integer -> default 10
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="${STORY_DELIVERY_SH:-$SCRIPT_DIR/../story-delivery.sh}"
STORY_DELIVERY_LIB_ONLY=1 source "$DELIVERY" || { echo "FATAL: could not source $DELIVERY in lib-only mode"; exit 1; }
export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@local GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@local
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }
BLOCK="$(sed -n '/# ── Step 1b: Task\/bug reconciler/,/# ── End Step 1b/p' "$DELIVERY")"
[ -n "$BLOCK" ] || { echo "FAIL: could not extract Step 1b block"; exit 1; }

# beads <id[:label]>... -> JSON array of gate:passed task beads, old enough to clear the freshness guard (ga-7x7g2)
beads() {
  local s
  for s in "$@"; do
    jq -n --arg id "${s%%:*}" --arg l "${s#*:}" '{id:$id, title:"t", status:"in_progress", issue_type:"task", updated_at:"2020-01-01T00:00:00Z", labels:(["gate:passed"] + (if $l == $id then [] else [$l] end))}'
  done | jq -s .
}

# run_batch <json> <cap> [close_fail_stderr] -> CLOSED = the ids `bd close` was called on, in order; LAST_BD = every bd/gc call
run_batch() {
  local json="$1" TASK_MAX_ACTS_PER_SWEEP="$2" fail="${3:-}" T id; T="$(mktemp -d)"
  bd() { echo "bd $*" >> "$T/bd.log"; case "${3:-}" in list) printf '%s' "$json" ;; close) [ -z "$fail" ] || { echo "$fail" >&2; return 1; } ;; esac; }
  gc() { echo "gc $*" >> "$T/bd.log"; }
  log() { :; }; warn() { :; }; err() { :; }
  local GC_CITY="$T/city" DELIVERY_LOG="$T/delivery.jsonl" FORCE_STORY_ID="" DRY_RUN=0 ALL_STORES="$T" RIG_LIST_JSON='{"rigs":[]}' TASK_COUNT=0
  git init -q -b main "$T" >/dev/null 2>&1
  for id in $(printf '%s' "$json" | jq -r '.[].id'); do
    ( cd "$T" && echo "$id" > "f-$id" && git add "f-$id" && git commit -q -m "fix($id): synthetic commit for the batch test" ) >/dev/null 2>&1
  done
  git -C "$T" update-ref refs/remotes/origin/main refs/heads/main >/dev/null 2>&1
  ( set -o pipefail; eval "$BLOCK" ) > "$T/out.txt" 2>&1
  LAST_BD="$(cat "$T/bd.log" 2>/dev/null)"
  CLOSED="$(printf '%s\n' "$LAST_BD" | sed -n 's/^bd -C [^ ]* close \([^ ]*\) .*/\1/p' | tr '\n' ' ' | sed 's/ $//')"
  unset -f bd gc log warn err; rm -rf "$T"
}
closed_is() { [ "$CLOSED" = "$2" ] && ok "$1" || nok "$1" "closed=[$CLOSED] expected=[$2]"; }

run_batch "$(beads ga-batch-a ga-batch-b ga-batch-c)" ""
closed_is "B1 3 closable beads, default cap -> all closed in ONE sweep" "ga-batch-a ga-batch-b ga-batch-c"

run_batch "$(beads ga-batch-a ga-batch-b ga-batch-c)" 2
closed_is "B2 cap=2 -> exactly the first two" "ga-batch-a ga-batch-b"
run_batch "$(beads ga-batch-a ga-batch-b ga-batch-c)" 1
closed_is "B2 cap=1 -> exactly one (the old one-per-sweep behaviour stays reachable)" "ga-batch-a"

run_batch "$(beads ga-batch-v:delivery:pending-restart ga-batch-a ga-batch-b)" 2
closed_is "B3 a vetoed candidate (pending-restart) does not use up the cap" "ga-batch-a ga-batch-b"

run_batch "$(beads ga-batch-a ga-batch-b ga-batch-c)" 2 'cannot close: reclaim or use --force to override'
closed_is "B4 a close that FAILS uses up the cap (attempts stay bounded)" "ga-batch-a ga-batch-b"

run_batch "$(beads ga-batch-a ga-batch-d:delivery:deploy-pending ga-batch-b)" 2
closed_is "B5 a re-arm is an act: [close, re-arm, close] with cap=2 stops before the 2nd close" "ga-batch-a"
echo "$LAST_BD" | grep 'label add ga-batch-d story:approved' >/dev/null \
  && ok "B5 the re-arm itself still happens" || nok "B5 the re-arm never happened" "closed=[$CLOSED]"

TEN="$(seq -f 'ga-batch-%02g' 1 10 | tr '\n' ' ' | sed 's/ $//')"
for v in abc 0; do
  run_batch "$(beads $(seq -f 'ga-batch-%02g' 1 12))" "$v"
  closed_is "B6 cap '$v' is no positive integer -> default 10 (not 0, not unbounded)" "$TEN"
done

echo ""
echo "story-delivery task-reconciler batch tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
