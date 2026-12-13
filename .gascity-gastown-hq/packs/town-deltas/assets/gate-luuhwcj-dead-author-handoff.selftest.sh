#!/usr/bin/env bash
# gate-luuhwcj-dead-author-handoff.selftest.sh (ga-luuhwcj, 08/12/2026) — the matrix around gate_dead_author_conflict_handoff.
# The core repro (dead author + genuine conflict -> source bead handed to the Pilot, marker closed) is locked in gate-luuhwcj-dead-author-handoff-repro.
# selftest.sh; this file holds the rest of the class: live author x dead author x author read failed (inert = today's path, counted in the log),
# every other state the helper cannot confirm, the bound on hand-offs, the write order, and one mutant per guard (each kill has a liveness control).
# Runs under /bin/bash 3.2 (launchd's bash).
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
echo "== gate-luuhwcj-dead-author-handoff.selftest =="
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
/bin/bash -n "$DISPATCHER" 2>/dev/null && ok "dispatcher parses under /bin/bash (3.2 on the mini)" || bad "dispatcher does NOT parse under /bin/bash"
GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" || { echo "FATAL: could not source the dispatcher in lib-only mode" >&2; exit 2; }
set +e
declare -F gate_dead_author_conflict_handoff >/dev/null 2>&1 || { echo "FATAL: gate_dead_author_conflict_handoff is not defined" >&2; exit 2; }
unset -f gate_rebase_nudge   # the live-author block then takes its raw `gc session nudge` arm

W="$(mktemp -d "${TMPDIR:-/tmp}/luuhwcj.XXXXXX")"; trap 'rm -rf "$W"' EXIT
GC_CITY="hq-city"; BEAD_CITY="wa-city"; MARKER_ID="m-1"; BEAD_ID="wa-xsn6js"; BRANCH="crew/gastown.dog-1/wa-xsn6js"
FB="GATE-FEEDBACK (rebase-handoff, ga-iqd7k1; branch=$BRANCH): earlier hand-off"
# state lives in files (the dispatcher calls bd inside $(...)); the modes below break one read or write at a time
bd() { # bd -C <city> <sub> <id> ...
  local sub="${3:-}" id="${4:-}" a prev="" n
  printf '%s %s\n' "$sub" "$*" | tr '\n' ' ' >> "$W/bd.log"; echo >> "$W/bd.log"
  case "$sub" in
    show)
      n=$(( $(cat "$W/show.n") + 1 )); echo "$n" > "$W/show.n"
      [ "$SHOW_FAIL_FROM" != 0 ] && [ "$n" -ge "$SHOW_FAIL_FROM" ] && return 1
      case "$SHOW_MODE" in fail) return 1 ;; garbage) echo "bd: boom"; return 0 ;; envelope) echo '{"error":"no issues found matching the provided IDs"}'; return 0 ;; esac
      if [ "$id" = "$MARKER_ID" ]; then jq -cn --arg id "$id" --rawfile l "$W/m.labels" '[{id:$id,status:"open",labels:($l|split("\n")|map(select(length>0)))}]'
      elif [ "$SHOW_OMIT" = 1 ]; then jq -cn --arg id "$id" '[{id:$id,status:"in_progress",assignee:"",labels:["gate:needs-rebase"],comments_omitted:true}]'
      else
        jq -cn --arg id "$id" --arg s "$(cat "$W/s.status")" --arg a "$(cat "$W/s.assignee")" --arg r "$(cat "$W/s.route")" --rawfile l "$W/s.labels" --rawfile c "$W/s.comments" \
          '[{id:$id,status:$s,assignee:$a,metadata:{"gc.routed_to":$r},labels:($l|split("\n")|map(select(length>0))),comments:($c|split("\n")|map(select(length>0))|map({text:.}))}]'
      fi ;;
    label)
      [ "${5:-}" = "$BEAD_ID" ] || return 0
      if [ "$id" = add ]; then [ "$ADD_FAIL" = "${6:-}" ] && return 1; grep -qxF "${6:-}" "$W/s.labels" || echo "${6:-}" >> "$W/s.labels"
      else [ "$RM_FAIL" = "${6:-}" ] && return 1; grep -vxF "${6:-}" "$W/s.labels" > "$W/s.l2"; mv "$W/s.l2" "$W/s.labels"
        [ "$DROP_FIX_ON_RM" = "${6:-}" ] && { grep -vxF "gate:needs-fix" "$W/s.labels" > "$W/s.l2"; mv "$W/s.l2" "$W/s.labels"; }; fi ;;
    update)
      shift 4
      case " $* " in *" --if-assignee "*) [ "$CAS_RC" != 0 ] && return "$CAS_RC" ;; esac
      for a in "$@"; do
        case "$prev" in
          --set-metadata) case "$a" in gc.routed_to=*) [ "$ROUTE_FAIL" = 1 ] || printf '%s' "${a#gc.routed_to=}" > "$W/s.route" ;; esac ;;
          -a|--assignee) printf '%s' "$a" > "$W/s.assignee" ;;
          --status) [ "$STATUS_FAIL" = 1 ] || printf '%s' "$a" > "$W/s.status" ;;
        esac
        prev="$a"
      done ;;
    comment)
      [ "$COMMENT_FAIL" = 1 ] && return 1
      printf '%s\t%s\n' "$id" "$(printf '%s' "${5:-}" | tr '\n' ' ')" >> "$W/comments.all"
      [ "$id" = "$BEAD_ID" ] && printf '%s\n' "$(printf '%s' "${5:-}" | tr '\n' ' ')" >> "$W/s.comments" ;;
    close) printf '%s\t%s\n' "$id" "${6:-}" >> "$W/closes"; return "$CLOSE_RC" ;;
    list) echo '[]' ;;
    create) echo x >> "$W/creates"; echo "ga-rep1" ;;
  esac
  return 0
}
gc() { printf '%s\n' "$*" >> "$W/gc.log"; case "$*" in *"session list"*) case "$SESS_MODE" in fail) return 1 ;; garbage) echo "boom" ;; empty) ;; notok) echo '{"ok":false,"error":"x"}' ;; *) cat "$W/sessions.json" ;; esac ;; esac; return 0; }
# ga-7vhjr3m: the dead-author read goes through the cache shim (a separate bash process, out of reach of the gc() function above): a stub that
# keeps the shim's contract (JSON on stdout / rc≠0 and nothing on stdout for "unknown") and logs the read as "session list" like the function did.
export SESS_MODE W
GATE_SESSION_LIST_SHIM="$W/shim-stub.sh"
cat > "$GATE_SESSION_LIST_SHIM" <<'STUB'
#!/bin/bash
printf 'session list (shim %s)\n' "$*" >> "$W/gc.log"
case "$SESS_MODE" in fail) exit 1 ;; garbage) echo "boom" ;; empty) ;; notok) echo '{"ok":false,"error":"x"}' ;; *) cat "$W/sessions.json" ;; esac
exit 0
STUB
set_gate_status() { printf 'type:quality-gate-marker\ngate-status:%s\n' "$2" > "$W/m.labels"; return 0; }
warn() { echo "$*" >> "$W/warns"; return 0; }
log() { return 0; }
err() { return 0; }
sess() { printf '{"sessions":[{"session_name":"%s","state":"active"}]}' "$1" > "$W/sessions.json"; }
reset() { # reset [source labels, one per line]
  : > "$W/bd.log"; : > "$W/gc.log"; : > "$W/warns"; : > "$W/creates"; : > "$W/closes"; : > "$W/comments.all"; echo 0 > "$W/show.n"
  printf 'in_progress' > "$W/s.status"; printf '' > "$W/s.assignee"; printf '' > "$W/s.route"; printf '' > "$W/s.comments"
  printf '%s\n' "${1:-gate:queued
gate:reviewing
story:in-flight
gate:needs-rebase
gate:fix-attempt:1
ctx:ready}" > "$W/s.labels"
  printf 'type:quality-gate-marker\ngate-status:dispatching\n' > "$W/m.labels"; sess "oracle-wa-gawispi9dp0g"
  SHOW_MODE=ok; SHOW_FAIL_FROM=0; SHOW_OMIT=0; SESS_MODE=ok; ADD_FAIL=""; RM_FAIL=""; DROP_FIX_ON_RM=""; ROUTE_FAIL=0; STATUS_FAIL=0; CAS_RC=0; COMMENT_FAIL=0; CLOSE_RC=0
  GATE_DEAD_HANDOFF_ENABLED=1; GATE_DEAD_HANDOFF_MAX=3; RIG_LIST_JSON='{"rigs":[{"name":"whatsapp_automation","path":"wa-city"}]}'
}
call() { gate_dead_author_conflict_handoff "$BEAD_CITY" "${1-$BEAD_ID}" "$BRANCH" main abc1234 "daemons/x.py" "${2:-0}" "${3-athosmartins}" "${4-}" "${5-wa-worker-wa}"; }
writes() { grep -cE '^(update|label|comment|assign|close|create) ' "$W/bd.log"; }
labels() { tr '\n' ' ' < "$W/s.labels"; }
lno() { grep -nF -- "$1" "$W/bd.log" | head -1 | cut -d: -f1; }
R() { printf '%s' "$GATE_DEAD_HANDOFF_RESULT"; }
inert() { # inert <why-prefix> <label> : the helper returned inert:<why> and NOTHING was written to bd
  if has "$(R)" "inert:$1" && [ "$(writes)" = 0 ]; then ok "$2 → inert:$1, no bd write"; else bad "$2: result=[$(R)] writes=$(writes) log=[$(grep -E '^(update|label|comment) ' "$W/bd.log" | head -3 | tr '\n' ';')]"; fi
}

echo "── 1. dead author: the hand-off ──"
reset; call; L="$(labels)"
if [ "$(R)" = handed-off ] && has " $L " " gate:needs-fix " && ! has " $L " " gate:needs-rebase " && ! has " $L " " gate:queued " && ! has " $L " " gate:reviewing " && ! has " $L " " story:in-flight "; then
  ok "all candidates dead → handed-off: gate:needs-fix on, needs-rebase/queued/reviewing/in-flight off"
else bad "dead author: result=[$(R)] labels=[$L]"; fi
eq "the route is the rig pool of the BEAD's store (wa-worker for whatsapp_automation)" "$(cat "$W/s.route")" "wa-worker"
eq "the bead is back to status open" "$(cat "$W/s.status")" "open"
has "$L" "gate:fix-attempt:1" && [ "$(grep -cE '^label .*fix-attempt' "$W/bd.log")" = 0 ] && ok "gate:fix-attempt:1 untouched: not a fix attempt, not counted against the E11 cap" || bad "fix-attempt label touched: [$L]"
eq "ONE GATE-FEEDBACK (rebase-handoff) comment, naming the files" "$(grep -c 'GATE-FEEDBACK (rebase-handoff.*daemons/x.py' "$W/s.comments")" "1"
if has "$GATE_DEAD_HANDOFF_OBS" "gate:needs-fix=present" && has "$GATE_DEAD_HANDOFF_OBS" "gate:needs-rebase=absent" && has "$GATE_DEAD_HANDOFF_OBS" "gc.routed_to=wa-worker"; then ok "the OBS is the bead read back, not intent: [$GATE_DEAD_HANDOFF_OBS]"; else bad "OBS: [$GATE_DEAD_HANDOFF_OBS]"; fi
N_FIX=$(lno "label add $BEAD_ID gate:needs-fix"); N_RT=$(lno "gc.routed_to="); N_Q=$(lno "label remove $BEAD_ID gate:queued"); N_RV=$(lno "label remove $BEAD_ID gate:reviewing")
if [ -n "$N_FIX" ] && [ -n "$N_RT" ] && [ -n "$N_Q" ] && [ -n "$N_RV" ] && [ "$N_FIX" -lt "$N_RT" ] && [ "$N_RT" -lt "$N_Q" ] && [ "$N_RT" -lt "$N_RV" ]; then ok "ORDER: hand-off first, then the route, and the queued/reviewing vetoes are lifted LAST (the bead turns visible with the final write)"; else bad "write order: fix@$N_FIX route@$N_RT queued@$N_Q reviewing@$N_RV"; fi
for rj in "" "not json" '{"rigs":[{"name":"other","path":"/elsewhere"}]}' '{"rigs":[]}'; do
  reset; RIG_LIST_JSON="$rj"; call; inert route-unresolved "rig list [${rj:-empty}]: no pool to return the bead to is never a guessed pool (ga-u679x2)"
  [ -z "$(cat "$W/s.route")" ] && [ -z "$(cat "$W/s.comments")" ] && ok "  … and no route, no GATE-FEEDBACK and no label was written (the bead is untouched)" || bad "route-unresolved wrote: route=[$(cat "$W/s.route")]"
done
reset; RIG_LIST_JSON='{"rigs":[{"name":"whatsapp_automation","path":"wa-city"}]}'; printf 'wa-worker-old' > "$W/s.assignee"; RIG_LIST_JSON=""; call
[ "$(R)" = inert:route-unresolved ] && [ "$(cat "$W/s.assignee")" = wa-worker-old ] && ok "an unresolved route is judged BEFORE the dead assignee is cleared: the assignee is still there" || bad "assignee cleared before the route check: result=[$(R)] assignee=[$(cat "$W/s.assignee")]"
reset; printf 'wa-worker-old' > "$W/s.assignee"; call
if [ "$(R)" = handed-off ] && [ -z "$(cat "$W/s.assignee")" ]; then ok "a DEAD assignee is cleared (compare-and-swap) and the hand-off goes on"; else bad "dead assignee: result=[$(R)] assignee=[$(cat "$W/s.assignee")]"; fi
reset; SHOW_FAIL_FROM=3; call
if [ "$(R)" = inert:readback-unreadable ] && has "$GATE_DEAD_HANDOFF_OBS" "could not be read back"; then ok "the final read-back unreadable → inert, never 'handed off' on the strength of writes alone; the OBS says the hand-off itself landed"; else bad "unreadable read-back: result=[$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi

echo "── 2. alive, or not confirmed dead: inert, nothing written ──"
for who in "athosmartins:author" "agent-x:agent" "wa-worker-wa:crew candidate"; do
  reset; sess "${who%%:*}"; call "$BEAD_ID" 0 athosmartins agent-x wa-worker-wa; inert author-alive "a live ${who#*:} ('${who%%:*}')"
done
reset; printf '%s' '[{"name":"athosmartins","state":"drained"},{"name":"wa-worker-wa","closed":true}]' > "$W/sessions.json"; call
[ "$(R)" = handed-off ] && ok "sessions that are drained/closed are not alive (the same 5-field match as author_is_alive)" || bad "drained/closed read as alive: [$(R)]"
for m in fail garbage empty notok; do reset; SESS_MODE=$m; call; inert author-read-failed "session list $m (a failed read is never 'dead', ga-07509)"; done
reset; call "$BEAD_ID" 0 ""; inert author-unresolved "no author resolved"
reset; printf 'oracle-wa-gawispi9dp0g' > "$W/s.assignee"; call; inert assignee-alive "the bead's assignee is a live session"
reset; call ""; inert no-source-bead "no source bead id"
reset; call "$BEAD_ID" 1; inert merge-commit-in-range "a branch with a merge commit in range (ga-kyxih: the fix is 'git merge')"
reset; GATE_DEAD_HANDOFF_ENABLED=0; call; inert disabled "kill switch GATE_DEAD_HANDOFF_ENABLED=0"
for v in x "" -1 2.5; do reset; GATE_DEAD_HANDOFF_MAX="$v"; call; inert bad-cap-setting "GATE_DEAD_HANDOFF_MAX=[$v]"; done
for m in fail garbage envelope; do reset; SHOW_MODE=$m; call; inert bead-unreadable "bd show $m (an error envelope is not this bead)"; done
for s in closed deferred blocked; do reset; printf '%s' "$s" > "$W/s.status"; call; inert "source-status-$s" "source bead $s"; done
reset; printf '%s\n' "$FB" "$FB" "$FB" > "$W/s.comments"; call; inert handoff-cap "3 hand-offs already spent on the bead (MAX=3)"
reset; printf '%s\n' "$FB" "$FB" "an ordinary comment" "Gate FAILED: GATE-FEEDBACK (rebase-handoff mentioned mid-line)" > "$W/s.comments"; call
[ "$(R)" = handed-off ] && ok "2 spent of 3 → one more; only comments that START with the marker count" || bad "2 spent: [$(R)]"
reset; GATE_DEAD_HANDOFF_MAX=0; call; inert handoff-cap "MAX=0 turns the hand-off off"
reset; SHOW_OMIT=1; call; inert handoff-count-unreadable "comments_omitted:true (the comments were not read, so the bound cannot be counted)"
reset; CAS_RC=13; printf 'wa-worker-old' > "$W/s.assignee"; call
if has "$(R)" "inert:assignee-not-cleared(rc=13)" && [ "$(grep -cE '^(label|comment) ' "$W/bd.log")" = 0 ]; then ok "the assignee would not clear (lost the compare-and-swap) → inert, no label or comment written"; else bad "CAS lost: result=[$(R)]"; fi

echo "── 3. a hand-off write that fails ──"
reset; INIT_LABELS="$(labels)"; COMMENT_FAIL=1; call
if [ "$(R)" = "inert:handoff-not-applied" ] && [ "$(labels)" = "$INIT_LABELS" ] && [ -z "$(cat "$W/s.route")" ] && [ "$(cat "$W/s.status")" = in_progress ]; then ok "the GATE-FEEDBACK comment fails → inert, and the bead is EXACTLY as it was (needs-rebase, queued/reviewing vetoes, un-routed): no gate:needs-fix without feedback"; else bad "comment fail: [$(R)] [$(labels)] route=[$(cat "$W/s.route")]"; fi
reset; ADD_FAIL="gate:needs-fix"; call
if [ "$(R)" = "inert:handoff-not-applied" ] && has "$GATE_DEAD_HANDOFF_OBS" "PARTIAL" && [ "$(labels)" = "$INIT_LABELS" ] && [ -z "$(cat "$W/s.route")" ]; then ok "gate:needs-fix fails to add → inert, the bead as it was, and the OBS carries the helper's PARTIAL text"; else bad "needs-fix fail: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS] labels=[$(labels)]"; fi
reset; RM_FAIL="gate:queued"; call
if [ "$(R)" = "inert:not-dispatchable(queued)" ] && has "$GATE_DEAD_HANDOFF_OBS" "gate:queued=present" && has "$GATE_DEAD_HANDOFF_OBS" "NOT dispatchable: queued"; then ok "lifting gate:queued did not land → inert:not-dispatchable(queued), named in the OBS: the Pilot cannot see this bead, so the marker is not closed on its account"; else bad "veto not lifted: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi
reset; ROUTE_FAIL=1; call
if [ "$(R)" = "inert:not-dispatchable(route)" ] && has "$GATE_DEAD_HANDOFF_OBS" "gc.routed_to=none"; then ok "the route did not land → inert:not-dispatchable(route) (a bead with no route is invisible to the Pilot)"; else bad "route not set: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi
# gate-fix 1 (the reviewer's P1-P5): the read-back is the pool probe's own predicate, so a fact the writes did not deliver, or a veto the bead already wore, is NOT "handed off"
reset; STATUS_FAIL=1; call
if [ "$(R)" = "inert:not-dispatchable(status)" ] && has "$GATE_DEAD_HANDOFF_OBS" "status=in_progress"; then ok "P1 the --status open write did not land (it is '|| true') → inert:not-dispatchable(status): a bead that is still in_progress is not in 'bd ready'"; else bad "P1 status not reopened: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi
for veto in pilot:no-auto-dispatch gate:needs-human next-action:mayor pool:refused:x; do
  reset; printf '%s\n' gate:queued gate:reviewing story:in-flight gate:needs-rebase "$veto" > "$W/s.labels"; call
  if [ "$(R)" = "inert:not-dispatchable(vetoed)" ] && has "$GATE_DEAD_HANDOFF_OBS" "vetoed by"; then ok "P2-4 a source bead wearing $veto → inert:not-dispatchable(vetoed), the veto named in the OBS: the pool probe refuses it, so no marker close and no silence"; else bad "veto $veto: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi
done
reset; DROP_FIX_ON_RM=gate:reviewing; call
if [ "$(R)" = "inert:not-dispatchable(needs-fix)" ]; then ok "gate:needs-fix gone by the read-back (another actor took it off) → inert:not-dispatchable(needs-fix): without it the Pilot reads the bead as already built"; else bad "needs-fix dropped: [$(R)] obs=[$GATE_DEAD_HANDOFF_OBS]"; fi
reset; STATUS_FAIL=1; ROUTE_FAIL=1; call
[ "$(R)" = "inert:not-dispatchable(route,status)" ] && ok "two facts that do not hold are both named, in the probe's order" || bad "two facts: [$(R)]"
eval "_pvc_orig() $(declare -f pool_veto_cfg | sed '1d')"
pool_veto_cfg() { return 1; }
reset; call
[ "$(R)" = "inert:readback-unreadable" ] && ok "the pool-veto lists did not load (facts 'unread') → inert:readback-unreadable, never 'handed off' on a list nobody read" || bad "veto lists unreadable: [$(R)]"
pool_veto_cfg() { _pvc_orig "$@"; }
eval "_gprf_orig() $(declare -f gate_fail_pool_read_facts | sed '1d')"
gate_fail_pool_read_facts() { :; }
reset; call
[ "$(R)" = "inert:readback-unreadable" ] && ok "a pool predicate that printed NOTHING is unread, not ok → inert:readback-unreadable" || bad "empty predicate answer: [$(R)]"
gate_fail_pool_read_facts() { _gprf_orig "$@"; }
reset; call; [ "$(R)" = handed-off ] && ok "(control) with the veto lists back the same bead is handed off" || bad "control after the veto-list probe: [$(R)]"
seteu() {
  set -eu; local s
  for s in ok sessfail nobead noargs; do
    reset
    case "$s" in
      ok) call ;;
      sessfail) SESS_MODE=fail; call ;;
      nobead) call "" ;;
      noargs) gate_dead_author_conflict_handoff ;;
    esac
    echo "$s:$(R)"
  done
  echo DONE
}
( seteu ) > "$W/seteu.out" 2>&1
has "$(cat "$W/seteu.out")" "DONE" && ! has "$(cat "$W/seteu.out")" "unbound variable" && ok "returns 0 under set -eu in every path, with no arguments too" || bad "set -eu: [$(cat "$W/seteu.out")]"

echo "── 4. the blocks of the LIVE dispatcher ──"
blk() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$DISPATCHER" | sed '1d;$d'; }
eval "run_dead() {
$(blk ga-8dehbc-park-dead-conflict)
}"
eval "run_live() {
$(blk ga-8dehbc-park-live-conflict)
}"
DEFAULT_BRANCH="main"; MAIN_HEAD_SHA="4d45362f9"; CONFLICT_FILES="daemons/x.py"; BRANCH_HAS_MERGE_IN_RANGE=0; RIG_PATH="/repo/fixture"; RIG="whatsapp_automation"
REBASE_AUTHOR="athosmartins"; AUTHOR_AGENT=""; _REBASE_CREW_CANDIDATE="wa-worker-wa"; REBASE_LIVENESS_TRACE="athosmartins:dead"; _REQUEUE_RESPECTED=""; REBASE_EVENT=""; REBASE_VERDICT=""
reset; sess "athosmartins"; ( set -e; run_live ) > /dev/null 2>&1; L="$(labels)"
if has "$L" "gate:needs-rebase" && ! has "$L" "gate:needs-fix" && [ ! -s "$W/closes" ] && grep -q 'session nudge athosmartins' "$W/gc.log" && ! grep -q 'session list' "$W/gc.log"; then
  ok "LIVE author: the live block is as it was — needs-rebase kept, author nudged, marker NOT closed, no hand-off attempted"
else bad "live block changed: labels=[$L] closes=[$(cat "$W/closes")] gc=[$(tr '\n' ';' < "$W/gc.log")]"; fi
reset; SESS_MODE=fail; ( set -e; run_dead ) > /dev/null 2>&1; L="$(labels)"
if [ "$(grep -c . "$W/creates")" = 1 ] && has "$L" "gate:needs-rebase" && ! has "$L" "gate:needs-fix" && [ ! -s "$W/closes" ] && grep -q "ga-luuhwcj: dead-author conflict hand-off NOT applied on $BRANCH (inert:author-read-failed)" "$W/warns"; then
  ok "author read FAILED: today's path intact (repair bead opened, needs-rebase on the source, marker open) and the reason is in the log, countable"
else bad "read-failed block: creates=$(grep -c . "$W/creates") labels=[$L] closes=[$(cat "$W/closes")] warns=[$(cat "$W/warns")]"; fi
reset; ( set -e; gate_requeue_respecting_external() { return "$GATE_REQUEUE_RESPECTED_RC"; }; run_dead ) > /dev/null 2>&1
if ! grep -q 'session list' "$W/gc.log" && [ "$(writes)" = 0 ]; then ok "the park skipped (an external transition respected) → the helper is not even called: no session read, no write"; else bad "park skipped must be inert: gc=[$(cat "$W/gc.log")] writes=$(writes)"; fi
reset; CLOSE_RC=1; ( set -e; run_dead ) > /dev/null 2>&1
if has "$(labels)" "gate:needs-fix" && grep -q "could not be closed after the hand-off" "$W/warns"; then ok "the marker close fails → the hand-off stands (the Pilot has the bead) and the failed close is warned, not hidden"; else bad "close failure: labels=[$(labels)] warns=[$(cat "$W/warns")]"; fi
BLK="$(blk ga-8dehbc-park-dead-conflict)"
eq "the dead-conflict block calls the helper exactly once" "$(printf '%s\n' "$BLK" | grep -c '^ *gate_dead_author_conflict_handoff ')" "1"
eq "the live-conflict block never calls it (a live author keeps the nudge)" "$(blk ga-8dehbc-park-live-conflict | grep -c 'gate_dead_author_conflict_handoff')" "0"
eq "the helper never mentions gate:fix-attempt (a hand-off is not a fix attempt)" "$(sed -n '/^gate_dead_author_conflict_handoff() {/,/^}/p' "$DISPATCHER" | grep -c 'fix-attempt')" "0"
grep -q 'GATE_DEAD_HANDOFF_ENABLED:-1' "$DISPATCHER" && ok "the hand-off is ON by default" || bad "GATE_DEAD_HANDOFF_ENABLED must default to 1"

echo "── 5. one mutant per guard (each kill needs the happy path to still work) ──"
HSRC="$(sed -n '/^gate_dead_author_conflict_handoff() {/,/^}/p' "$DISPATCHER")"
probe_read()   { reset; SESS_MODE=fail; call; [ "$(R)" = "inert:author-read-failed" ] && [ "$(writes)" = 0 ]; }
probe_alive()  { reset; sess athosmartins; call; has "$(R)" "inert:author-alive" && [ "$(writes)" = 0 ]; }
probe_unres()  { reset; call "$BEAD_ID" 0 ""; has "$(R)" "inert:author-unresolved" && [ "$(writes)" = 0 ]; }
probe_cap()    { reset; printf '%s\n' "$FB" "$FB" "$FB" > "$W/s.comments"; call; has "$(R)" "inert:handoff-cap" && [ "$(writes)" = 0 ]; }
probe_status() { reset; printf 'closed' > "$W/s.status"; call; has "$(R)" "inert:source-status-closed" && [ "$(writes)" = 0 ]; }
probe_asg()    { reset; printf 'oracle-wa-gawispi9dp0g' > "$W/s.assignee"; call; has "$(R)" "inert:assignee-alive" && [ "$(writes)" = 0 ]; }
probe_cas()    { reset; CAS_RC=13; printf 'wa-worker-old' > "$W/s.assignee"; call; has "$(R)" "inert:assignee-not-cleared" && [ "$(grep -cE '^(label|comment) ' "$W/bd.log")" = 0 ]; }
probe_applied(){ reset; COMMENT_FAIL=1; call; [ "$(R)" = "inert:handoff-not-applied" ]; }
probe_labels() { reset; call; L="$(labels)"; ! has " $L " " gate:queued " && ! has " $L " " gate:reviewing " && ! has " $L " " story:in-flight "; }
probe_route()  { reset; call; [ "$(cat "$W/s.route")" = "wa-worker" ]; }
probe_open()   { reset; call; [ "$(cat "$W/s.status")" = open ]; }
probe_visible(){ reset; RM_FAIL=gate:queued; call; [ "$(R)" = "inert:not-dispatchable(queued)" ]; }
probe_pfacts() { reset; STATUS_FAIL=1; call; [ "$(R)" = "inert:not-dispatchable(status)" ]; }
probe_vetoed() { reset; printf '%s\n' gate:queued gate:reviewing gate:needs-rebase pilot:no-auto-dispatch > "$W/s.labels"; call; [ "$(R)" = "inert:not-dispatchable(vetoed)" ]; }
probe_nofix()  { reset; DROP_FIX_ON_RM=gate:reviewing; call; [ "$(R)" = "inert:not-dispatchable(needs-fix)" ]; }
probe_runres() { reset; RIG_LIST_JSON=""; call; [ "$(R)" = inert:route-unresolved ] && [ "$(writes)" = 0 ]; }
probe_emptyp() { reset; gate_fail_pool_read_facts() { :; }; call; local r="$(R)"; gate_fail_pool_read_facts() { _gprf_orig "$@"; }; [ "$r" = inert:readback-unreadable ]; }
probe_unread() { reset; pool_veto_cfg() { return 1; }; call; local r="$(R)"; pool_veto_cfg() { _pvc_orig "$@"; }; [ "$r" = inert:readback-unreadable ]; }
mutant() { # mutant <name> <probe> <sed expression over the helper source>; killed = the probe fails while the helper still ends in a defined result
  local name="$1" probe="$2" expr="$3" mut ctl
  mut="$(printf '%s\n' "$HSRC" | sed "$expr")"
  if [ "$mut" = "$HSRC" ]; then bad "mutant [$name] changed nothing — the anchor drifted"; return; fi
  eval "$mut"; reset; call; ctl="$(R)"
  if $probe; then bad "mutant [$name] SURVIVED: $probe still holds"
  else case "$ctl" in handed-off|inert:*) ok "mutant [$name] killed by $probe" ;; *) bad "mutant [$name]: killed only because the helper broke (control result=[$ctl])" ;; esac; fi
  eval "$HSRC"
}
mutant "failed session read counts as dead"   probe_read    's/inert:author-read-failed"; return 0;/inert:x"; _sj="{}";/'
mutant "no live-candidate check"              probe_alive   's/inert:author-alive"; return 0;/inert:x";/'
mutant "unresolved author accepted"           probe_unres   's/if \[ -z "\${1:-}" ]; then/if false; then/'
mutant "hand-off cap off"                     probe_cap     's/"\$_prior" -ge "\$GATE_DEAD_HANDOFF_MAX"/"$_prior" -ge 99999/'
mutant "any source status accepted"           probe_status  's/case "\$_st" in open|in_progress) ;;/case "$_st" in *) ;;/'
mutant "live assignee not checked"            probe_asg     's/inert:assignee-alive"; return 0;/inert:x";/'
mutant "lost CAS ignored"                     probe_cas     's/if \[ "\$_rc" != "0" ]; then GATE_DEAD_HANDOFF_RESULT="inert:assignee-not-cleared(rc=\$_rc)"; return 0; fi/:/'
mutant "write failure still called handed-off" probe_applied 's/"\${GATE_HANDOFF_APPLIED:-0}" != "1"/"${GATE_HANDOFF_APPLIED:-0}" = "7"/'
mutant "pool-visibility labels left on"       probe_labels  's/for _c in story:in-flight pilot:dispatched pilot:dispatching gate:queued gate:reviewing; do/for _c in; do/'
mutant "route not restored"                   probe_route   's/gc.routed_to=\$_route/gc.routedx=$_route/'
mutant "bead not reopened"                    probe_open    's/--status open/--status xopen/'
mutant "pool facts not enforced"              probe_visible 's/if \[ "\$_facts" != "ok" ]; then _bad="\$_facts"; fi/:/'
mutant "pool facts not enforced (status)"     probe_pfacts  's/if \[ "\$_facts" != "ok" ]; then _bad="\$_facts"; fi/:/'
mutant "other pool vetoes not enforced"       probe_vetoed  's/if \[ "\$_facts" != "ok" ]; then _bad="\$_facts"; fi/:/'
mutant "gate:needs-fix not required"          probe_nofix   's/"\${_row%%|\*}" != "yes"/"${_row%%|*}" = "zzz"/'
mutant "guessed route accepted"               probe_runres  's/case "\$_route" in ""|UNKNOWN) GATE_DEAD_HANDOFF_RESULT="inert:route-unresolved"; return 0 ;; esac/if [ "$_route" = "UNKNOWN" ]; then _route="gastown.dog"; fi/'
mutant "empty predicate answer treated as ok"  probe_emptyp  's/ || \[ -z "\$_facts" \] || \[ "\$_facts" = "unread" \]; then/ || [ "$_facts" = "unread" ]; then/'
mutant "unread facts treated as ok"           probe_unread  's/ || \[ "\$_facts" = "unread" ]; then GATE_DEAD_HANDOFF_RESULT="inert:readback-unreadable"/; then GATE_DEAD_HANDOFF_RESULT="inert:readback-unreadable"/'
reset; call; [ "$(R)" = handed-off ] && ok "the real helper is restored after the mutants" || bad "helper not restored: [$(R)]"

echo
echo "gate-luuhwcj-dead-author-handoff.selftest: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
