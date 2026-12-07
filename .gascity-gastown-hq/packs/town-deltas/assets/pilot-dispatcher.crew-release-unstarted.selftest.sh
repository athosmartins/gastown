#!/usr/bin/env bash
# pilot-dispatcher.crew-release-unstarted.selftest.sh — ga-5apvwd3: when the sweep ends with a free worker slot and nothing left to dispatch, the Pilot
# hands back to the pool the beads a CREW holds that are approved, open and NOT STARTED (no branch, no commit that names the bead, no worktree — in the
# rigs and in traco-bim). Athos, 06/12: «se tem espaço para mais worker e a gente já terminou tudo que é P1 e P0, tem que automaticamente fazer as
# prioridades mais baixas». The Mayor did this by hand (05/12: 10 beads; 06/12: 18).
#
# Two parts, both hermetic (no live bd/gc/Dolt, safe on a live host):
#   A. the "did it start?" index against REAL git repos built in a temp dir: branch / traco-bim branch / registered worktree / unregistered worktree dir /
#      commit message → started; nothing → not started; a git that fails → "could not tell" (never "not started").
#   B. the pass itself, with the evidence index stubbed and bd/gc faked over a JSON state file: only the unstarted bead of a crew is released; eligibility
#      labels; P0→P3 order and the per-sweep cap; the kill switch and the SKIP-ALL gates; every unreadable read lands in the inert state.
#
# Exit 0 iff every assertion holds.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/pilot-dispatcher.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

if [ ! -f "$DISPATCHER" ]; then
  echo "FATAL: dispatcher not found at $DISPATCHER" >&2
  exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-crew-release-selftest.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

extract() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
need() {
  local _f
  for _f in "$@"; do
    if [ -z "$(extract "$_f")" ]; then echo "FATAL: $_f() not found in $DISPATCHER" >&2; exit 2; fi
  done
}
need _pilot_crew_release_mode _pilot_crew_release_free_slots _pilot_crew_release_verdict _pilot_crew_release_index_drop _pilot_crew_release_index_build \
     _pilot_crew_release_started _pilot_crew_release_one _pilot_crew_release_pass _pilot_owner_state _pilot_release_owner

INDEX_FNS="$(extract _pilot_crew_release_index_drop; extract _pilot_crew_release_index_build; extract _pilot_crew_release_started)"
PASS_FNS="$(extract _pilot_crew_release_mode; extract _pilot_crew_release_verdict; extract _pilot_crew_release_index_drop; extract _pilot_crew_release_one; extract _pilot_crew_release_pass
            extract _pilot_owner_state; extract _pilot_release_owner)"

# ════════════════════════════════════════════════════════════════════════════
# PART A — the evidence index over real git repos
# ════════════════════════════════════════════════════════════════════════════
GITQ() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
mkrepo() { mkdir -p "$1" && git -C "$1" init -q -b master && GITQ -C "$1" commit -q --allow-empty -m "init"; }

RIG="$WORK/rig";  mkrepo "$RIG"
TRACO="$WORK/traco-bim"; mkrepo "$TRACO"
TRACO_WT="$WORK/traco-bim-wt"; mkdir -p "$TRACO_WT"
NOTREPO="$WORK/plain-dir"; mkdir -p "$NOTREPO"

GITQ -C "$RIG" branch "fix/wa-aaa111-slug"
GITQ -C "$TRACO" branch "batista/wa-bbb222"
GITQ -C "$TRACO" worktree add -q -b "wa-ccc333-frente" "$TRACO_WT/wa-ccc333-frente"
mkdir -p "$TRACO_WT/wa-ddd444"                       # a worktree dir git does not know (never registered / already pruned)
GITQ -C "$RIG" commit -q --allow-empty -m "feat(wa-eee555): add the thing"
GITQ -C "$RIG" branch "fix/wa-ggg7770-other"         # a DIFFERENT bead whose id merely starts with wa-ggg777
GITQ -C "$RIG" branch "fix/wa-hhh888.2-child"        # a CHILD of wa-hhh888
GIT_AUTHOR_DATE="2020-01-01T00:00:00Z" GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" GITQ -C "$RIG" commit -q --allow-empty -m "feat(wa-old999): ancient"

REPOS="$RIG
$TRACO
$NOTREPO
$WORK/does-not-exist"

run_index() {   # run_index <git-fail: 0|1> <bead-id>...  → prints "<build rc> <id>:<rc>..."
  local _gf="$1"; shift
  cat > "$WORK/idx.sh" <<EOF
set -uo pipefail
warn() { echo "[WARN] \$*" >&2; }
timeout() { shift; "\$@"; }
git() { if [ "$_gf" = 1 ] && [ "\${1:-}" = -C ] && [ "\${3:-}" = for-each-ref ]; then return 128; fi; command git "\$@"; }
$INDEX_FNS
brc=0; _pilot_crew_release_index_build '$REPOS' '$TRACO_WT' || brc=\$?
out="\$brc"
for id in $*; do rc=0; _pilot_crew_release_started "\$id" >/dev/null || rc=\$?; out="\$out \$id:\$rc"; done
echo "\$out"
EOF
  bash "$WORK/idx.sh" 2>"$WORK/idx.stderr"
}

echo "Part A — evidence index (real git, temp repos)"
OUT_A="$(run_index 0 wa-aaa111 wa-bbb222 wa-ccc333 wa-ddd444 wa-eee555 wa-fff666 wa-ggg777 wa-hhh888 wa-old999)"
echo "    $OUT_A"
chk() {   # chk <label> <id> <want-rc>
  case " $OUT_A " in *" $2:$3 "*) ok "$1" ;; *) bad "$1 (want $2:$3, got: $OUT_A)" ;; esac
}
case "$OUT_A" in "0 "*) ok "A0: index built (rc 0) over rig + traco-bim, a plain dir and a missing dir are skipped, not errors" ;; *) bad "A0: index build rc != 0: $OUT_A ($(cat "$WORK/idx.stderr"))" ;; esac
chk "A1: branch fix/<id>-slug in a rig → started"                    wa-aaa111 0
chk "A2: branch <crew>/<id> in traco-bim → started"                  wa-bbb222 0
chk "A3: registered worktree in traco-bim-wt → started"              wa-ccc333 0
chk "A4: unregistered dir named after the bead in traco-bim-wt → started" wa-ddd444 0
chk "A5: a commit whose message names the bead → started"            wa-eee555 0
chk "A6: nothing anywhere → NOT started (rc 1)"                      wa-fff666 1
chk "A7: a branch of wa-ggg7770 does not make wa-ggg777 started (id boundary)" wa-ggg777 1
chk "A8: a branch of a CHILD (wa-hhh888.2) counts as started for the parent (when in doubt, keep)" wa-hhh888 0
chk "A9: a commit older than the window is not read (PILOT_CREW_RELEASE_COMMIT_DAYS)" wa-old999 1

OUT_A="$(run_index 1 wa-fff666 wa-aaa111)"
echo "    $OUT_A"
case "$OUT_A" in "2 wa-fff666:2 wa-aaa111:2") ok "A10: git that fails reading refs → index rc 2 and EVERY bead reads 'could not tell' (rc 2), never 'not started'" ;; *) bad "A10: got '$OUT_A'" ;; esac

# ════════════════════════════════════════════════════════════════════════════
# PART B — the pass (evidence stubbed, bd/gc faked over a JSON state file)
# ════════════════════════════════════════════════════════════════════════════
mkdir -p "$WORK/hq" "$WORK/wa"
RIGJSON="{\"rigs\":[{\"name\":\"gascity\",\"hq\":true,\"path\":\"$WORK/hq\"},{\"name\":\"wa\",\"hq\":false,\"path\":\"$WORK/wa\"}]}"

reset_state() { echo '[]' > "$WORK/state.json"; : > "$WORK/started.list"; : > "$WORK/unknown.list"; rm -f "$WORK"/*.fail "$WORK"/*.listfail "$WORK/refuse" "$WORK/showasg"; echo "$RIGJSON" > "$WORK/riglist.json"; }
# add_bead <id> <priority> <assignee> <labels,comma> [db=wa] [status=open] [issue_type=feature]
add_bead() {
  local _db="$WORK/${5:-wa}"
  jq --arg id "$1" --argjson p "$2" --arg a "$3" --arg l "$4" --arg db "$_db" --arg st "${6:-open}" --arg ty "${7:-feature}" \
     '. + [{id:$id, priority:$p, assignee:$a, labels:($l|split(",")|map(select(.!=""))), _db:$db, status:$st, issue_type:$ty, created_at:"2026-11-01T00:00:00Z", title:("t " + $id)}]' \
     "$WORK/state.json" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.json"
}
asg()  { jq -r --arg id "$1" '.[]|select(.id==$id)|.assignee // ""' "$WORK/state.json"; }
lbls() { jq -r --arg id "$1" '.[]|select(.id==$id)|(.labels|sort|join(","))' "$WORK/state.json"; }

# run_pass <free-slots> [VAR=value ...]  → $RC_EXIT; logs in $WORK/{bd.log,gc.log,comments.log,run.stdout,run.stderr}
run_pass() {
  local _free="$1"; shift
  local _exports="" _kv
  for _kv in "$@"; do _exports="$_exports export $_kv;"; done
  : > "$WORK/bd.log"; : > "$WORK/gc.log"; : > "$WORK/comments.log"
  cat > "$WORK/run.sh" <<EOF
set -euo pipefail
export GC_CITY="$WORK/hq"
$_exports
warn() { echo "[WARN] \$*"; }
log()  { echo "[LOG] \$*"; }
timeout() { shift; "\$@"; }
_pilot_dispatch_should_stop() { return 1; }
_ns_extra_repos() { return 0; }
gc_json_or_unknown() { [ -e "$WORK/riglist.fail" ] && return 1; cat "$WORK/riglist.json"; }
gc() { echo "gc \$*" >> "$WORK/gc.log"; [ -e "$WORK/nudge.fail" ] && return 1; return 0; }
# the work order's contract only: priority first, then age, then id
_pilot_order_pool() { printf '%s' "\$1" | jq -c 'sort_by(.priority, .created_at, .id)'; }
_pilot_crew_release_index_build() { [ -z "\${PCR_BURN:-}" ] || SECONDS=\$((SECONDS + 500)); return \${PCR_IDX_RC:-0}; }
_pilot_crew_release_started() {
  if grep -qxF "\$1" "$WORK/unknown.list"; then return 2; fi
  if grep -qxF "\$1" "$WORK/started.list"; then printf 'branch fix/%s-x' "\$1"; return 0; fi
  return 1
}
bd() {
  echo "bd \$*" >> "$WORK/bd.log"
  local _db=""; if [ "\${1:-}" = -C ]; then _db="\$2"; shift 2; fi
  case "\$1" in
    list)
      [ -e "$WORK/\$(basename "\$_db").listfail" ] && return 1
      jq -c --arg db "\$_db" '[.[] | select(._db == \$db and .status == "open" and ((.labels // []) | index("story:approved")))]' "$WORK/state.json" ;;
    show)
      if [ -e "$WORK/showasg" ]; then jq -c --arg id "\$2" --arg a "\$(cat "$WORK/showasg")" '[.[] | select(.id == \$id) | .assignee = \$a]' "$WORK/state.json"
      else jq -c --arg id "\$2" '[.[] | select(.id == \$id)]' "$WORK/state.json"; fi ;;
    label)
      [ -e "$WORK/label.fail" ] && return 1
      case "\$2" in
        add)    jq --arg id "\$3" --arg l "\$4" '[.[] | if .id == \$id then .labels = ((.labels + (\$l|split(","))) | unique) else . end]' "$WORK/state.json" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.json" ;;
        remove) jq --arg id "\$3" --arg l "\$4" '[.[] | if .id == \$id then .labels = (.labels - [\$l]) else . end]' "$WORK/state.json" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.json" ;;
      esac ;;
    update)
      case " \$* " in *" --assignee "*)
        [ -e "$WORK/refuse" ] && return 0
        jq --arg id "\$2" '[.[] | if .id == \$id then .assignee = "" else . end]' "$WORK/state.json" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.json" ;;
      esac ;;
    comment) echo "\$2 :: \$3" >> "$WORK/comments.log" ;;
  esac
  return 0
}
$PASS_FNS
_pilot_crew_release_pass $_free
echo "PASS-RETURNED"
EOF
  bash "$WORK/run.sh" >"$WORK/run.stdout" 2>"$WORK/run.stderr"
  RC_EXIT=$?
}
wrote_to() { grep -qE "^bd -C [^ ]+ (update|label (add|remove)|comment) $1 " "$WORK/bd.log"; }   # any mutation on this bead
nudged()   { grep -q "session nudge $1 .*$2" "$WORK/gc.log"; }
survived() { [ "$RC_EXIT" -eq 0 ] && grep -q '^PASS-RETURNED' "$WORK/run.stdout"; }

echo ""
echo "Part B — the pass"

# ── B1: THE required case — a crew with 1 started bead and 1 not started → only the unstarted one is released
reset_state
add_bead wa-start1 1 batista-wa "story:approved,pilot:no-auto-dispatch"
add_bead wa-new1   2 batista-wa "story:approved,pilot:no-auto-dispatch,lane:small"
echo wa-start1 > "$WORK/started.list"
run_pass 3
if survived && [ -z "$(asg wa-new1)" ] && [ "$(asg wa-start1)" = batista-wa ]; then ok "B1a: the unstarted bead lost its owner; the started one (has a branch) stays with the crew"; else bad "B1a: rc=$RC_EXIT new1='$(asg wa-new1)' start1='$(asg wa-start1)' ($(cat "$WORK/run.stdout"))"; fi
if ! wrote_to wa-start1; then ok "B1b: nothing was written to the started bead (no label, no owner, no comment)"; else bad "B1b: wrote to wa-start1: $(grep wa-start1 "$WORK/bd.log")"; fi
[ "$(lbls wa-new1)" = "ctx:ready,exec:auto,lane:small,story:approved" ] \
  && ok "B1c: released bead: +exec:auto +ctx:ready, -pilot:no-auto-dispatch, the rest kept" || bad "B1c: labels = $(lbls wa-new1)"
grep -q 'wa-new1' "$WORK/comments.log" && ok "B1d: the reason was commented on the bead" || bad "B1d: no comment on wa-new1"
nudged batista-wa wa-new1 && ok "B1e: the crew was nudged about it" || bad "B1e: gc.log: $(cat "$WORK/gc.log")"

# ── B1f: a second sweep does not touch it again (it has no owner now, so it is not crew-held)
run_pass 3
if survived && ! wrote_to wa-new1 && ! wrote_to wa-start1; then ok "B1f: second sweep is a no-op (idempotent)"; else bad "B1f: $(cat "$WORK/bd.log")"; fi

# ── B2: a branch read that cannot tell → that bead is NOT released; the others still are
reset_state
add_bead wa-unk1 1 batista-wa "story:approved"
add_bead wa-new2 2 batista-wa "story:approved"
echo wa-unk1 > "$WORK/unknown.list"
run_pass 3
if survived && [ "$(asg wa-unk1)" = batista-wa ] && ! wrote_to wa-unk1 && [ -z "$(asg wa-new2)" ]; then ok "B2: 'could not tell' is inert for that bead (not released, nothing written); a bead that was read still is released"; else bad "B2: unk1='$(asg wa-unk1)' new2='$(asg wa-new2)'"; fi

# ── B3: the whole evidence index unreadable → the pass writes NOTHING
reset_state
add_bead wa-new3 1 batista-wa "story:approved"
run_pass 3 PCR_IDX_RC=2
if survived && [ "$(asg wa-new3)" = batista-wa ] && ! grep -qE '^bd -C [^ ]+ (update|label|comment) ' "$WORK/bd.log" && grep -q 'WARN' "$WORK/run.stdout"; then ok "B3: index build failed → no write at all, loud warn, sweep survives"; else bad "B3: $(cat "$WORK/bd.log") / $(cat "$WORK/run.stdout")"; fi

# ── B4: labels that keep a bead out
reset_state
for L in blocked blocked-on:wa-x waiting-on:henrique exec:manual on-device next-action:athos gate:reviewing delivery:pending pilot:refused-reason:traco-bim-out-of-scope story:in-flight story:epic-split pilot:dispatched; do
  add_bead "wa-x-${L//[:]/_}" 1 batista-wa "story:approved,$L"
done
add_bead wa-epic1 1 batista-wa "story:approved" wa feature epic
add_bead wa-inprog 1 batista-wa "story:approved" wa in_progress
add_bead wa-p4 4 batista-wa "story:approved"
add_bead wa-clean 2 batista-wa "story:approved"
run_pass 40
EXCL_BAD=""
for id in $(jq -r '.[]|select(.id|test("^wa-x-|^wa-epic1|^wa-inprog|^wa-p4"))|.id' "$WORK/state.json"); do
  [ "$(asg "$id")" = batista-wa ] && ! wrote_to "$id" || EXCL_BAD="$EXCL_BAD $id"
done
if survived && [ -z "$EXCL_BAD" ] && [ -z "$(asg wa-clean)" ]; then ok "B4: blocked/blocked-on/waiting-on/exec:manual/on-device/next-action:athos/gate:*/delivery:*/pilot:refused-reason/in-flight/dispatched/epic/in_progress/P4 → untouched; the clean control is released"; else bad "B4: touched:$EXCL_BAD clean='$(asg wa-clean)'"; fi

# ── B5: order P0→P3 and the cap = free slots
reset_state
add_bead wa-p3 3 batista-wa "story:approved"
add_bead wa-p0 0 oracle-wa  "story:approved"
add_bead wa-p2 2 peter-wa   "story:approved"
add_bead wa-p1 1 digo-wa    "story:approved"
run_pass 2
GOT="$(grep -oE '^bd -C [^ ]+ update wa-p[0-3] ' "$WORK/bd.log" | awk '{print $5}' | tr '\n' ' ')"
if survived && [ "$GOT" = "wa-p0 wa-p1 " ] && [ "$(asg wa-p2)" = peter-wa ] && [ "$(asg wa-p3)" = batista-wa ]; then ok "B5: free=2, four candidates → P0 then P1 released, in that order; P2/P3 wait for the next sweep"; else bad "B5: owner writes='$GOT' p2='$(asg wa-p2)' p3='$(asg wa-p3)'"; fi
nudged oracle-wa wa-p0 && nudged digo-wa wa-p1 && ok "B5b: each crew is nudged about ITS bead" || bad "B5b: $(cat "$WORK/gc.log")"

# ── B6: switches and gates — each one leaves everything exactly as it was
gate_case() {   # gate_case <label> <free> [env...]
  local _l="$1" _f="$2"; shift 2
  reset_state; add_bead wa-g1 1 batista-wa "story:approved"
  run_pass "$_f" "$@"
  if survived && [ "$(asg wa-g1)" = batista-wa ] && ! grep -qE '^bd -C [^ ]+ (update|label|comment) ' "$WORK/bd.log"; then ok "B6: $_l → nothing written"; else bad "B6: $_l → asg='$(asg wa-g1)' bd.log=$(cat "$WORK/bd.log")"; fi
}
gate_case "no free slot (0)"                 0
gate_case "PILOT_CREW_RELEASE=off"           3 PILOT_CREW_RELEASE=off
gate_case "PILOT_CREW_RELEASE=0"             3 PILOT_CREW_RELEASE=0
gate_case "PILOT_CREW_RELEASE=bogus (an unrecognized word means off)" 3 PILOT_CREW_RELEASE=bogus
grep -q 'WARN.*PILOT_CREW_RELEASE' "$WORK/run.stdout" && ok "B6b: the unrecognized word is named in a warn" || bad "B6b: no warn naming PILOT_CREW_RELEASE: $(cat "$WORK/run.stdout")"
gate_case "gate focus mode"                  3 PILOT_GATE_FOCUS=1
gate_case "node-only sweep"                  3 _PILOT_NODE_ONLY=1
gate_case "Dolt saturated at start"          3 PILOT_DOLT_SATURATED_AT_START=1
gate_case "DRY_RUN=1"                        3 DRY_RUN=1
grep -q 'WOULD' "$WORK/run.stdout" && ok "B6c: DRY_RUN says what it WOULD release" || bad "B6c: $(cat "$WORK/run.stdout")"
gate_case "shadow mode"                      3 PILOT_CREW_RELEASE=shadow
grep -q 'SHADOW' "$WORK/run.stdout" && ok "B6d: shadow mode logs the would-be release" || bad "B6d: $(cat "$WORK/run.stdout")"

# ── B7: pool workers and the Mayor are never "a crew holding a bead"
reset_state
for A in wa-worker-2 gastown.dog-1 ps-worker-3 mayor gastown.mayor kimi-worker-wa-remote; do add_bead "wa-own-${A//[.]/_}" 1 "$A" "story:approved"; done
run_pass 40
POOL_BAD=""
for id in $(jq -r '.[].id' "$WORK/state.json"); do wrote_to "$id" && POOL_BAD="$POOL_BAD $id"; done
survived && [ -z "$POOL_BAD" ] && ok "B7: pool workers, dogs and the Mayor are left alone" || bad "B7: touched:$POOL_BAD"

# ── B8: the owner write is refused → no comment and no nudge (the bead is still the crew's)
reset_state
add_bead wa-ref1 1 batista-wa "story:approved,pilot:no-auto-dispatch"
: > "$WORK/refuse"
run_pass 3
if survived && [ "$(asg wa-ref1)" = batista-wa ] && [ ! -s "$WORK/comments.log" ] && ! grep -q 'session nudge' "$WORK/gc.log" && grep -q 'FAILED' "$WORK/run.stdout"; then ok "B8: refused owner write → still the crew's, no comment, no nudge, logged FAILED"; else bad "B8: asg='$(asg wa-ref1)' comments=$(cat "$WORK/comments.log") gc=$(cat "$WORK/gc.log")"; fi
rm -f "$WORK/refuse"; run_pass 3
[ -z "$(asg wa-ref1)" ] && ok "B8b: the next sweep converges (labels were idempotent, the owner write goes through)" || bad "B8b: asg='$(asg wa-ref1)'"

# ── B8c: a label write that fails → the owner is NOT taken off
reset_state
add_bead wa-lab1 1 batista-wa "story:approved,pilot:no-auto-dispatch"
: > "$WORK/label.fail"
run_pass 3
if survived && [ "$(asg wa-lab1)" = batista-wa ] && ! grep -qE ' update wa-lab1 .*--assignee' "$WORK/bd.log"; then ok "B8c: a failed label write stops the release before the owner is touched"; else bad "B8c: asg='$(asg wa-lab1)' $(cat "$WORK/bd.log")"; fi

# ── B9: gc rig list fails → inert for every store
reset_state
add_bead wa-rl1 1 batista-wa "story:approved"
: > "$WORK/riglist.fail"
run_pass 3
if survived && [ "$(asg wa-rl1)" = batista-wa ] && ! grep -qE '^bd ' "$WORK/bd.log" && grep -q 'WARN' "$WORK/run.stdout"; then ok "B9: gc rig list failed → no store read, no write, warn"; else bad "B9: $(cat "$WORK/bd.log") / $(cat "$WORK/run.stdout")"; fi

# ── B10: one store's bd list fails → the other store is still served
reset_state
add_bead wa-rig1 1 batista-wa "story:approved" wa
add_bead ga-hq1  1 gastown.mayor "story:approved" hq
add_bead ga-hq2  2 henrique-traco "story:approved" hq
: > "$WORK/wa.listfail"
run_pass 3
if survived && [ "$(asg wa-rig1)" = batista-wa ] && [ -z "$(asg ga-hq2)" ] && [ "$(asg ga-hq1)" = gastown.mayor ]; then ok "B10: the rig store could not be listed → its beads untouched, the HQ crew bead still released, the Mayor's left alone"; else bad "B10: rig1='$(asg wa-rig1)' hq2='$(asg ga-hq2)' hq1='$(asg ga-hq1)'"; fi

# ── B11: the bead changed hands between the list and the write → not released
reset_state
add_bead wa-mv1 1 batista-wa "story:approved"
echo "oracle-wa" > "$WORK/showasg"
run_pass 3
if survived && ! grep -qE ' update wa-mv1 .*--assignee' "$WORK/bd.log"; then ok "B11: the fresh read says another owner now → left alone"; else bad "B11: $(cat "$WORK/bd.log")"; fi

# ── B12: no free-slot argument at all / garbage → no-op, rc 0
reset_state
add_bead wa-na1 1 batista-wa "story:approved"
run_pass ""
survived && [ "$(asg wa-na1)" = batista-wa ] && ok "B12: empty free-slot argument → no-op" || bad "B12"
run_pass "abc"
survived && [ "$(asg wa-na1)" = batista-wa ] && ok "B12b: non-numeric free-slot argument → no-op" || bad "B12b"

# ── B14: time budget — a pass that already ran past PILOT_CREW_RELEASE_MAX_SECS stops judging (the bead stays with the crew); 0 turns the budget off
reset_state
add_bead wa-slow 1 batista-wa "story:approved"
run_pass 3 PCR_BURN=1 PILOT_CREW_RELEASE_MAX_SECS=60
if survived && [ "$(asg wa-slow)" = batista-wa ] && ! wrote_to wa-slow && grep -q 'PILOT_CREW_RELEASE_MAX_SECS=60s' "$WORK/run.stdout"; then ok "B14a: over the time budget → nothing released, warned, the bead stays with its crew"; else bad "B14a: rc=$RC_EXIT asg='$(asg wa-slow)' out=$(cat "$WORK/run.stdout")"; fi
run_pass 3 PCR_BURN=1 PILOT_CREW_RELEASE_MAX_SECS=0
if survived && [ -z "$(asg wa-slow)" ]; then ok "B14b: budget 0 = no budget → released"; else bad "B14b: asg='$(asg wa-slow)'"; fi
reset_state
add_bead wa-fast 1 batista-wa "story:approved"
run_pass 3 PILOT_CREW_RELEASE_MAX_SECS=60
if survived && [ -z "$(asg wa-fast)" ]; then ok "B14c: inside the budget → released as usual"; else bad "B14c: asg='$(asg wa-fast)'"; fi

# ── B13: the free-slot arithmetic (sweep-end call site): slots − dispatched, and 0 whenever demand is waiting or a number is not a number
FREE_FN="$(extract _pilot_crew_release_free_slots)"
free() { bash -c "$FREE_FN"$'\n'"_pilot_crew_release_free_slots \"\$@\"" _ "$@"; }
[ "$(free 5 2 3 0)" = 4 ]  && ok "B13a: 5+2 slots − 3 dispatched = 4 free"                        || bad "B13a: $(free 5 2 3 0)"
[ "$(free 5 2 7 0)" = 0 ]  && ok "B13b: everything dispatched → 0 free"                             || bad "B13b: $(free 5 2 7 0)"
[ "$(free 5 2 9 0)" = 0 ]  && ok "B13c: over-dispatched never goes negative"                        || bad "B13c: $(free 5 2 9 0)"
[ "$(free 5 2 0 1)" = 0 ]  && ok "B13d: a candidate waiting (pool queue / ceded / failure / kimi) → 0 free: the demand is stuck, the worker is not idle" || bad "B13d: $(free 5 2 0 1)"
[ "$(free 5 x 0 0)" = 0 ]  && ok "B13e: a slot count that is not a number → 0 (not known = not free)" || bad "B13e: $(free 5 x 0 0)"
[ "$(free '' 2 0 0)" = 0 ] && ok "B13f: an empty slot count → 0"                                     || bad "B13f: $(free '' 2 0 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
if [ "$FAIL" -eq 0 ]; then
  echo "SELFTEST PASS"
  exit 0
else
  echo "SELFTEST FAIL"
  exit 1
fi
