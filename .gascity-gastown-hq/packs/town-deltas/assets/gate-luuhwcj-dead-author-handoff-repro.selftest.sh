#!/usr/bin/env bash
# gate-luuhwcj-dead-author-handoff-repro.selftest.sh (ga-luuhwcj, 08/12/2026) — the test that REPRODUCES the bug. repro-lock'd: it takes no more cases.
#
# THE BUG: a genuine merge conflict whose author is dead ends the sweep with the marker PARKED at gate-status:needs-rebase and gate:needs-rebase
# on the SOURCE bead. The Pilot drops a bead wearing a gate:* lifecycle label as "already built" (only gate:needs-fix re-dispatches), the repair
# bead (ga-buqnjc) is capped and slow, so nobody rebases it; the Mayor converted five of them by hand on 08/12. The gate must do that conversion
# itself: close the marker, give the source bead gate:needs-fix + a GATE-FEEDBACK comment (never a gate:fix-attempt), and let the Pilot re-dispatch.
#
# This runs the LIVE dead-conflict block of the dispatcher (sentinel ga-8dehbc-park-dead-conflict) against a stateful bd stub whose session list
# has nobody alive, then asserts what the Pilot and the Mayor's inbox see. The other cases of the class (live author, unreadable author, caps,
# kill switch) are in gate-luuhwcj-dead-author-handoff.selftest.sh. Runs under /bin/bash 3.2.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
PASS=0; FAIL=0
t() { if [ "$2" = ok ]; then PASS=$((PASS+1)); echo "ok - $1"; else FAIL=$((FAIL+1)); echo "FAIL - $1 :: $3" | cut -c1-190; fi; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" || { echo "FATAL: could not source the dispatcher in lib-only mode" >&2; exit 2; }
set +e
SRC="$(sed -n '/# SELFTEST-EXTRACT ga-8dehbc-park-dead-conflict: BEGIN/,/# SELFTEST-EXTRACT ga-8dehbc-park-dead-conflict: END/p' "$DISPATCHER" | sed '1d;$d')"
[ -n "$SRC" ] || { echo "FATAL: sentinel block ga-8dehbc-park-dead-conflict not found (moved/renamed?)" >&2; exit 2; }
eval "run_dead_conflict() {
$SRC
}"

W="$(mktemp -d "${TMPDIR:-/tmp}/luuhwcj-repro.XXXXXX")"; trap 'rm -rf "$W"' EXIT
GC_CITY="hq-city"; BEAD_CITY="wa-city"; MARKER_ID="m-luuhwcj"; BEAD_ID="wa-xsn6js"; BRANCH="crew/gastown.dog-1/wa-xsn6js"
# state lives in files: the dispatcher calls bd inside $(...) subshells, so a variable would be lost
bd() { # bd -C <city> <sub> <id> ...
  local sub="${3:-}" id="${4:-}" a prev=""
  case "$sub" in
    show)
      if [ "$id" = "$MARKER_ID" ]; then
        jq -cn --arg id "$id" --arg s "$(cat "$W/m.status")" --rawfile l "$W/m.labels" '[{id:$id,status:$s,labels:($l|split("\n")|map(select(length>0)))}]'
      else
        jq -cn --arg id "$id" --arg s "$(cat "$W/s.status")" --arg a "$(cat "$W/s.assignee")" --arg r "$(cat "$W/s.route")" --rawfile l "$W/s.labels" --rawfile c "$W/s.comments" \
          '[{id:$id,status:$s,assignee:$a,metadata:{"gc.routed_to":$r},labels:($l|split("\n")|map(select(length>0))),comments:($c|split("\n")|map(select(length>0))|map({text:.}))}]'
      fi ;;
    label)
      if [ "${5:-}" = "$BEAD_ID" ]; then
        if [ "$id" = add ]; then grep -qxF "${6:-}" "$W/s.labels" || echo "${6:-}" >> "$W/s.labels"; else grep -vxF "${6:-}" "$W/s.labels" > "$W/s.l2"; mv "$W/s.l2" "$W/s.labels"; fi
      fi ;;
    update)
      shift 4
      for a in "$@"; do
        case "$prev" in
          --set-metadata) case "$a" in gc.routed_to=*) printf '%s' "${a#gc.routed_to=}" > "$W/s.route" ;; esac ;;
          -a|--assignee) printf '%s' "$a" > "$W/s.assignee" ;;
          --status) printf '%s' "$a" > "$W/s.status" ;;
        esac
        prev="$a"
      done ;;
    assign) printf '' > "$W/s.assignee" ;;
    comment)
      printf '%s\t%s\n' "$id" "$(printf '%s' "${5:-}" | tr '\n' ' ')" >> "$W/comments.all"
      [ "$id" = "$BEAD_ID" ] && printf '%s\n' "$(printf '%s' "${5:-}" | tr '\n' ' ')" >> "$W/s.comments" ;;
    close) printf '%s\t%s\n' "$id" "${6:-}" >> "$W/closes"; [ "$id" = "$MARKER_ID" ] && printf 'closed' > "$W/m.status" ;;
    list) echo '[]' ;;
    create) echo x >> "$W/creates"; echo "ga-rep1" ;;
  esac
  return 0
}
gc() { printf '%s\n' "$*" >> "$W/gc.log"; case "$*" in *"session list"*) cat "$W/sessions.json" ;; esac; return 0; }
set_gate_status() { printf 'gate-status:%s\n' "$2" > "$W/m.labels.new"; printf 'type:quality-gate-marker\n' > "$W/m.labels"; cat "$W/m.labels.new" >> "$W/m.labels"; return 0; }
warn() { return 0; }
log() { return 0; }
err() { return 0; }

printf 'open' > "$W/m.status"; printf 'type:quality-gate-marker\ngate-status:dispatching\n' > "$W/m.labels"
printf 'in_progress' > "$W/s.status"; printf '' > "$W/s.assignee"; printf '' > "$W/s.route"; printf '' > "$W/s.comments"
printf 'gate:queued\ngate:reviewing\nstory:in-flight\nctx:ready\nstory:approved\n' > "$W/s.labels"
: > "$W/comments.all"; : > "$W/closes"; : > "$W/creates"; : > "$W/gc.log"
printf '{"sessions":[{"session_name":"oracle-wa-gawispi9dp0g","state":"active"}]}' > "$W/sessions.json"   # somebody is alive, but nobody who wrote this branch

# the variables the dispatcher holds at this point of the sweep (measured on the 08/12 markers: athosmartins:dead, wa-worker-wa:dead)
DEFAULT_BRANCH="main"; MAIN_HEAD_SHA="4d45362f9"; CONFLICT_FILES="daemons/campaign_dashboard.py"; BRANCH_HAS_MERGE_IN_RANGE=0
REBASE_AUTHOR="athosmartins"; AUTHOR_AGENT=""; _REBASE_CREW_CANDIDATE="wa-worker-wa"; REBASE_LIVENESS_TRACE="athosmartins:dead, wa-worker-wa:dead"
RIG="whatsapp_automation"; RIG_PATH="/repo/fixture"; RIG_LIST_JSON='{"rigs":[{"name":"whatsapp_automation","path":"wa-city"}]}'
REBASE_EVENT=""; REBASE_VERDICT=""; _REQUEUE_RESPECTED=""

OUT="$( set -e; run_dead_conflict; echo "RC=$?"; echo "EVENT=${REBASE_EVENT:-}" ) 2>&1"
SL="$(tr '\n' ' ' < "$W/s.labels")"; SC="$(cat "$W/s.comments")"; MCL="$(grep -c . "$W/closes")"

case "$OUT" in *RC=0*EVENT=?*) t "C0 the live dead-conflict block ran to the end under set -e" ok ;; *) t "C0 the live dead-conflict block ran to the end under set -e" bad "$OUT" ;; esac
case " $SL " in
  *" gate:needs-fix "*) case " $SL " in *" gate:needs-rebase "*|*" gate:queued "*|*" gate:reviewing "*) t "B1 source bead leaves the gate as gate:needs-fix only" bad "labels: $SL" ;; *) t "B1 source bead leaves the gate as gate:needs-fix only" ok ;; esac ;;
  *) t "B1 source bead leaves the gate as gate:needs-fix only" bad "labels: $SL" ;;
esac
case "$SC" in *"GATE-FEEDBACK (rebase-handoff"*"campaign_dashboard.py"*) t "B2 GATE-FEEDBACK comment names the conflicting file" ok ;; *) t "B2 GATE-FEEDBACK comment names the conflicting file" bad "source comments: ${SC:-none}" ;; esac
if [ "$(cat "$W/s.route")" = "wa-worker" ] && [ -z "$(cat "$W/s.assignee")" ]; then t "B3 source bead is back in its rig's pool (routed wa-worker, unassigned)" ok; else t "B3 source bead is back in its rig's pool (routed wa-worker, unassigned)" bad "route=[$(cat "$W/s.route")] assignee=[$(cat "$W/s.assignee")]"; fi
if [ "$MCL" = 1 ] && grep -q "^$MARKER_ID	.\{12,\}" "$W/closes"; then t "B4 the marker is closed with a reason, not left open at needs-rebase" ok; else t "B4 the marker is closed with a reason, not left open at needs-rebase" bad "closes=[$(cat "$W/closes")]"; fi
if [ ! -s "$W/creates" ] && ! grep -q 'mail send mayor' "$W/gc.log"; then t "B5 no repair bead opened and no mail to the Mayor" ok; else t "B5 no repair bead opened and no mail to the Mayor" bad "creates=$(grep -c . "$W/creates") mail=$(grep -c 'mail send mayor' "$W/gc.log")"; fi
case "$SL" in *gate:fix-attempt*) t "B6 no gate:fix-attempt consumed" bad "labels: $SL" ;; *) t "B6 no gate:fix-attempt consumed" ok ;; esac
echo "gate-luuhwcj-repro: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
