#!/usr/bin/env bash
# pilot-dispatcher.crew-release-unstarted.selftest.sh — ga-5apvwd3: when the sweep ends with a free worker slot and nothing left to dispatch, the Pilot
# hands back to the pool the beads a CREW holds that are approved, open and NOT STARTED (no branch, no commit that names the bead, no worktree — in the
# rigs and in traco-bim). Athos, 06/12: «se tem espaço para mais worker e a gente já terminou tudo que é P1 e P0, tem que automaticamente fazer as
# prioridades mais baixas». The Mayor did this by hand (05/12: 10 beads; 06/12: 18).
#
# Two parts, both hermetic (no live bd/gc/Dolt, safe on a live host):
#   A. the "did it start?" index against REAL git repos built in a temp dir: branch / traco-bim branch / registered worktree / unregistered worktree dir /
#      commit message → started; nothing → not started; a git that fails, a repo git cannot open (rc 128 like a plain dir), zero repos read, the city-root
#      repo missing from the read set, or a spent time budget → "could not tell" (never "not started"); plus the definition order in the real dispatcher.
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
need _pilot_crew_release_mode _pilot_crew_release_free_slots _pilot_crew_release_verdict _pilot_crew_release_index_drop _pilot_crew_release_tmo _pilot_crew_release_index_build \
     _pilot_crew_release_started _pilot_crew_release_one _pilot_crew_release_pass _pilot_owner_state _pilot_release_owner

INDEX_FNS="$(extract _pilot_crew_release_index_drop; extract _pilot_crew_release_tmo; extract _pilot_crew_release_index_build; extract _pilot_crew_release_started)"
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
BROKEN="$WORK/broken-repo"; mkrepo "$BROKEN"; GITQ -C "$BROKEN" branch "fix/wa-broke222-x"; echo garbage > "$BROKEN/.git/HEAD"   # a repo git cannot open: rev-parse exits 128, like a plain dir

# run_index <git-fail: 0|1> <repos> <required repo> <seconds-preset|-> <deadline|0> <bead-id>...  → prints "<build rc> <id>:<rc>..."
# (seconds-preset: SECONDS is set to it before the build, "-" = left alone; deadline is in $SECONDS terms, 0 = no deadline)
run_index() {
  local _gf="$1" _repos="$2" _req="$3" _sec="$4" _dl="$5"; shift 5
  cat > "$WORK/idx.sh" <<EOF
set -uo pipefail
warn() { echo "[WARN] \$*" >&2; }
timeout() { shift; "\$@"; }
git() { if [ "$_gf" = 1 ] && [ "\${1:-}" = -C ] && [ "\${3:-}" = for-each-ref ]; then return 128; fi; command git "\$@"; }
$INDEX_FNS
[ "$_sec" = "-" ] || SECONDS=$_sec
brc=0; _pilot_crew_release_index_build '$_repos' '$TRACO_WT' '$_req' '$_dl' || brc=\$?
out="\$brc"
for id in $*; do rc=0; _pilot_crew_release_started "\$id" >/dev/null || rc=\$?; out="\$out \$id:\$rc"; done
echo "\$out"
EOF
  bash "$WORK/idx.sh" 2>"$WORK/idx.stderr"
}

echo "Part A — evidence index (real git, temp repos)"
OUT_A="$(run_index 0 "$REPOS" "$RIG" - 0 wa-aaa111 wa-bbb222 wa-ccc333 wa-ddd444 wa-eee555 wa-fff666 wa-ggg777 wa-hhh888 wa-old999)"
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

OUT_A="$(run_index 1 "$REPOS" "$RIG" - 0 wa-fff666 wa-aaa111)"
echo "    $OUT_A"
case "$OUT_A" in "2 wa-fff666:2 wa-aaa111:2") ok "A10: git that fails reading refs → index rc 2 and EVERY bead reads 'could not tell' (rc 2), never 'not started'" ;; *) bad "A10: got '$OUT_A'" ;; esac


# A11: the gate's finding (ga-5apvwd3 round 1) — rev-parse exits 128 for a repo git cannot OPEN too, so a repo WITH a .git entry that git does not open is
# "could not tell", never "nothing there". The broken repo holds a branch for wa-broke222; the old code skipped it and read that bead as NOT started.
OUT_A="$(run_index 0 "$RIG
$BROKEN" "$RIG" - 0 wa-broke222 wa-fff666 wa-aaa111)"
echo "    $OUT_A"
case "$OUT_A" in "2 wa-broke222:2 wa-fff666:2 wa-aaa111:2") ok "A11: a repo with a .git entry that git cannot open (garbage .git/HEAD) → index rc 2 and EVERY bead 'could not tell', even those the good repos could answer" ;; *) bad "A11: got '$OUT_A' ($(cat "$WORK/idx.stderr"))" ;; esac
grep -q 'could not open' "$WORK/idx.stderr" && ok "A11b: and the warn names the repo git could not open" || bad "A11b: stderr: $(cat "$WORK/idx.stderr")"

# A12: an index built from zero readable repos is not an empty index, it is no index
OUT_A="$(run_index 0 "$BROKEN" "$RIG" - 0 wa-fff666 wa-broke222)"
case "$OUT_A" in "2 wa-fff666:2 wa-broke222:2") ok "A12: only a broken repo → rc 2, every bead 'could not tell'" ;; *) bad "A12: got '$OUT_A'" ;; esac
OUT_A="$(run_index 0 "$NOTREPO
$WORK/does-not-exist" "$RIG" - 0 wa-fff666 wa-aaa111)"
case "$OUT_A" in "2 wa-fff666:2 wa-aaa111:2") ok "A13: only plain / missing paths (zero repos read) → rc 2, every bead 'could not tell' (not 'not started')" ;; *) bad "A13: got '$OUT_A'" ;; esac

# A14: the city-root repo is where the HQ beads' branches live — a good index that never read it says nothing about them
OUT_A="$(run_index 0 "$TRACO" "$RIG" - 0 wa-fff666 wa-bbb222)"
case "$OUT_A" in "2 wa-fff666:2 wa-bbb222:2") ok "A14: the city-root repo was not among the repos read → rc 2 even though traco-bim read fine" ;; *) bad "A14: got '$OUT_A'" ;; esac
OUT_A="$(run_index 0 "$RIG
$TRACO" "" - 0 wa-fff666)"
case "$OUT_A" in "2 wa-fff666:2") ok "A14b: no city-root repo given by the caller → rc 2 (inert), never an index nobody checked" ;; *) bad "A14b: got '$OUT_A'" ;; esac
OUT_A="$(run_index 0 "$RIG/
$TRACO" "$RIG" - 0 wa-fff666 wa-aaa111)"
case "$OUT_A" in "0 wa-fff666:1 wa-aaa111:0") ok "A14c: a trailing slash on the repo path does not hide the city-root repo" ;; *) bad "A14c: got '$OUT_A'" ;; esac

# A15: a plain dir that is NOT a repo stays skippable when the repos that matter were read (A0 again, with the broken one absent)
OUT_A="$(run_index 0 "$RIG
$NOTREPO
$TRACO" "$RIG" - 0 wa-fff666 wa-aaa111 wa-bbb222)"
case "$OUT_A" in "0 wa-fff666:1 wa-aaa111:0 wa-bbb222:0") ok "A15: a plain dir among good repos is skipped, the rest answer normally" ;; *) bad "A15: got '$OUT_A'" ;; esac

# A16: PILOT_CREW_RELEASE_COMMIT_DAYS=0 would empty the commit window (every commit-only trace ignored) → treated as the default 60
OUT_A="$(PILOT_CREW_RELEASE_COMMIT_DAYS=0 run_index 0 "$REPOS" "$RIG" - 0 wa-eee555 wa-old999)"
case "$OUT_A" in "0 wa-eee555:0 wa-old999:1") ok "A16: COMMIT_DAYS=0 → the default window: a recent commit still counts, an old one still does not" ;; *) bad "A16: got '$OUT_A'" ;; esac
OUT_A="$(PILOT_CREW_RELEASE_COMMIT_DAYS=abc run_index 0 "$REPOS" "$RIG" - 0 wa-eee555)"
case "$OUT_A" in "0 wa-eee555:0") ok "A16b: COMMIT_DAYS=abc → the default window" ;; *) bad "A16b: got '$OUT_A'" ;; esac

# A17: the pass's time budget also bounds reading the index — a deadline already passed → rc 2 (not a partial index), and a far one changes nothing
OUT_A="$(run_index 0 "$REPOS" "$RIG" 50 10 wa-fff666 wa-aaa111)"
case "$OUT_A" in "2 wa-fff666:2 wa-aaa111:2") ok "A17: the deadline passed before the first git call → index rc 2, every bead 'could not tell'" ;; *) bad "A17: got '$OUT_A'" ;; esac
grep -q 'time budget' "$WORK/idx.stderr" && ok "A17b: and the warn says it was the time budget" || bad "A17b: stderr: $(cat "$WORK/idx.stderr")"
OUT_A="$(run_index 0 "$REPOS" "$RIG" 0 600 wa-fff666 wa-aaa111)"
case "$OUT_A" in "0 wa-fff666:1 wa-aaa111:0") ok "A17c: a deadline 600 s away → read as usual" ;; *) bad "A17c: got '$OUT_A'" ;; esac

# A18: _pilot_crew_release_tmo — the default, capped by what is left of the deadline; a spent or garbage deadline = no timeout to give (rc 1)
TMO_FN="$(extract _pilot_crew_release_tmo)"
tmo() { bash -c "$TMO_FN"$'\n'"SECONDS=\$1; shift; _pilot_crew_release_tmo \"\$@\"; echo \" rc=\$?\"" _ "$@"; }
[ "$(tmo 0 0 20)" = "20 rc=0" ]   && ok "A18a: no deadline (0) → the default timeout"                          || bad "A18a: '$(tmo 0 0 20)'"
[ "$(tmo 0 100 20)" = "20 rc=0" ] && ok "A18b: deadline far away → the default timeout"                        || bad "A18b: '$(tmo 0 100 20)'"
R18="$(tmo 995 1000 20)"   # ~5 s left of the deadline (a loaded host may tick the clock once or twice before the call): capped to what is left, never above it
case "$R18" in [1-5]" rc=0") ok "A18c: deadline closer than the default → what is left of it ($R18)" ;; *) bad "A18c: '$R18'" ;; esac
[ "$(tmo 9 5 20)" = " rc=1" ]     && ok "A18d: deadline already passed → rc 1, no timeout printed"             || bad "A18d: '$(tmo 9 5 20)'"
[ "$(tmo 0 abc 20)" = " rc=1" ]   && ok "A18e: a deadline that is not a number → rc 1 (not 'no limit')"        || bad "A18e: '$(tmo 0 abc 20)'"
[ "$(tmo 0 5 '')" = " rc=1" ]     && ok "A18f: an empty default → rc 1"                                         || bad "A18f: '$(tmo 0 5 '')'"

# A19: definition order in the REAL dispatcher (part B stubs most of it): everything the pass calls is defined above both of its call sites
FIRST_CALL="$(grep -n '^ *_pilot_crew_release_pass "' "$DISPATCHER" | head -1 | cut -d: -f1)"
LAST_CALL="$(grep -n '^ *_pilot_crew_release_pass "' "$DISPATCHER" | tail -1 | cut -d: -f1)"
N_CALLS="$(grep -c '^ *_pilot_crew_release_pass "' "$DISPATCHER")"
ORDER_BAD=""
for _f in _pilot_crew_release_pass _pilot_crew_release_mode _pilot_crew_release_free_slots _pilot_crew_release_verdict _pilot_crew_release_index_drop _pilot_crew_release_tmo \
          _pilot_crew_release_index_build _pilot_crew_release_started _pilot_crew_release_one _pilot_dispatch_should_stop _ns_extra_repos gc_json_or_unknown _pilot_order_pool \
          _pilot_release_owner _pilot_owner_state; do
  _ln="$(grep -n "^$_f() {" "$DISPATCHER" | head -1 | cut -d: -f1)"
  { [ -n "$_ln" ] && [ -n "$FIRST_CALL" ] && [ "$_ln" -lt "$FIRST_CALL" ]; } || ORDER_BAD="$ORDER_BAD $_f(def=${_ln:-none},first-call=${FIRST_CALL:-none})"
done
if [ "$N_CALLS" -eq 2 ] && [ -z "$ORDER_BAD" ]; then ok "A19: the pass is called at 2 sites (lines $FIRST_CALL, $LAST_CALL) and every function it uses is defined above the first"; else bad "A19: calls=$N_CALLS late/missing:$ORDER_BAD"; fi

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
_pilot_crew_release_index_build() {
  { printf 'REPOS<<%s>>\n' "\$1"; printf 'WT<<%s>>\n' "\$2"; printf 'REQ=%s\n' "\$3"; printf 'DL=%s\n' "\$4"; } > "$WORK/idx.args"
  [ -z "\${PCR_BURN:-}" ] || SECONDS=\$((SECONDS + 500)); return \${PCR_IDX_RC:-0}
}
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
for L in blocked blocked-on:wa-x waiting-on:henrique exec:manual on-device next-action:athos gate:reviewing delivery:pending pilot:refused-reason:traco-bim-out-of-scope story:in-flight story:epic-split pilot:dispatched \
         depends-on:wa-other next-action:mayor next-action:oracle needs-human story:needs-human story:needs-approval story:needs-device needs:engine-window ctx:thin no-auto-dispatch pilot:held pilot:held-until:9999999999; do
  add_bead "wa-x-${L//[:]/_}" 1 batista-wa "story:approved,$L"
done
add_bead wa-epic1 1 batista-wa "story:approved" wa feature epic
add_bead wa-inprog 1 batista-wa "story:approved" wa in_progress
add_bead wa-p4 4 batista-wa "story:approved"
add_bead wa-epict 1 batista-wa "story:approved"
jq '[.[] | if .id == "wa-epict" then .title = "EPIC: tudo" else . end]' "$WORK/state.json" > "$WORK/state.tmp" && mv "$WORK/state.tmp" "$WORK/state.json"
add_bead wa-clean 2 batista-wa "story:approved"
add_bead wa-ctl-fix 2 batista-wa "story:approved,next-action:corrige-gate"
add_bead wa-ctl-build 2 batista-wa "story:approved,next-action:batista-constroi"
add_bead wa-ctl-hc 2 batista-wa "story:approved,pilot:held-count:oracle:2"
run_pass 40
EXCL_BAD=""
for id in $(jq -r '.[]|select(.id|test("^wa-x-|^wa-epic1|^wa-epict|^wa-inprog|^wa-p4"))|.id' "$WORK/state.json"); do
  [ "$(asg "$id")" = batista-wa ] && ! wrote_to "$id" || EXCL_BAD="$EXCL_BAD $id"
done
if survived && [ -z "$EXCL_BAD" ] && [ -z "$(asg wa-clean)" ]; then ok "B4: blocked/blocked-on/waiting-on/exec:manual/on-device/next-action:athos/gate:*/delivery:*/pilot:refused-reason/in-flight/dispatched/epic/in_progress/P4 → untouched; the clean control is released"; else bad "B4: touched:$EXCL_BAD clean='$(asg wa-clean)'"; fi
# B4b: "released" has to mean "the Pilot will dispatch it" (gate round 1, non-blocking finding): the Pilot's own vetoes keep a bead with its crew too, and the
# Pilot's pass-through suffixes (next-action:*-constroi / corrige-gate / corrige) and the pilot:held-count counter do not
if survived && [ -z "$(asg wa-ctl-fix)" ] && [ -z "$(asg wa-ctl-build)" ] && [ -z "$(asg wa-ctl-hc)" ]; then ok "B4b: next-action:corrige-gate / next-action:<x>-constroi / pilot:held-count:* do NOT veto (the Pilot dispatches them), the other next-action:*, depends-on:, needs-human*, story:needs-*, needs:engine-window, ctx:thin, no-auto-dispatch, pilot:held[-until:], an EPIC title all do"; else bad "B4b: fix='$(asg wa-ctl-fix)' build='$(asg wa-ctl-build)' hc='$(asg wa-ctl-hc)'"; fi

# ── B4c (ga-1u1h3rz): a veto a PERSON put on a bead is not the stale "crew is sitting on it" veto this pass exists to lift. 19/12 05:31Z the pass took the owner
# (peter-wa) AND pilot:no-auto-dispatch off wa-y1t4ia.6.18 — live phone calls through the bridge, only peter-wa may place them — and a wa-worker got it (it refused,
# without calling anyone). The bead carried pilot:park-reason:hardware + pool:refused:<why> + priority:pinned + pilot:reclaim-count:escalated-at-3; the verdict
# looked at none of them (its "no-auto-dispatch" entry never matched the real label, which is "pilot:no-auto-dispatch"). A park reason and a pool refusal are
# both "someone decided this does not go to the pool": the bead stays with its crew, owner and veto both, nothing written.
reset_state
add_bead wa-inc1 1 peter-wa "story:approved,pilot:no-auto-dispatch,pilot:park-reason:hardware,pool:refused:hardware-live-calls-owner-peter-wa,priority:pinned,pilot:reclaim-count:escalated-at-3"
for R in decisao-produto janela-motor hardware externo outro-valor; do
  add_bead "wa-park-$R" 1 batista-wa "story:approved,pilot:no-auto-dispatch,pilot:park-reason:$R"
done
add_bead wa-pref1 1 batista-wa "story:approved,pilot:no-auto-dispatch,pool:refused:engine-rebuild-required"
add_bead wa-pref2 1 batista-wa "story:approved,pool:refused:hardware-live-calls-owner-peter-wa"
add_bead wa-pkonly 1 batista-wa "story:approved,pilot:park-reason:externo"
# controls: the labels that are NOT a decision (pinned priority, spent reclaim counter) do not hold a plain vetoed bead back — the pass still works
add_bead wa-ctl-pin 2 batista-wa "story:approved,pilot:no-auto-dispatch,priority:pinned,pilot:reclaim-count:escalated-at-3"
run_pass 40
HOLD_BAD=""
for id in wa-inc1 wa-park-decisao-produto wa-park-janela-motor wa-park-hardware wa-park-externo wa-park-outro-valor wa-pref1 wa-pref2 wa-pkonly; do
  [ -n "$(asg "$id")" ] && ! wrote_to "$id" || HOLD_BAD="$HOLD_BAD $id"
done
if survived && [ -z "$HOLD_BAD" ]; then ok "B4c: pilot:park-reason:<any> and pool:refused:<any> keep the bead with its crew — owner kept, pilot:no-auto-dispatch kept, no label, no comment, no nudge (the wa-y1t4ia.6.18 shape included)"; else bad "B4c: released or touched:$HOLD_BAD (inc1 owner='$(asg wa-inc1)' labels=$(lbls wa-inc1))"; fi
if survived && [ -z "$(asg wa-ctl-pin)" ]; then ok "B4d: priority:pinned + a spent reclaim counter alone are NOT a hold — the control is still released"; else bad "B4d: ctl-pin owner='$(asg wa-ctl-pin)'"; fi
if survived && [ "$(lbls wa-inc1)" = "pilot:no-auto-dispatch,pilot:park-reason:hardware,pilot:reclaim-count:escalated-at-3,pool:refused:hardware-live-calls-owner-peter-wa,priority:pinned,story:approved" ]; then ok "B4e: the incident bead's labels are byte-for-byte what they were (veto intact)"; else bad "B4e: labels=$(lbls wa-inc1)"; fi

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

# ── B15: what the pass hands the index build (part A tests the build; this tests the CALL): the city-root repo is required and listed first, and the pass's
# time budget becomes the build's deadline (an absolute $SECONDS value; 0 when the budget is off)
reset_state
add_bead wa-arg1 1 batista-wa "story:approved"
run_pass 3 PILOT_CREW_RELEASE_MAX_SECS=60
DL="$(sed -n 's/^DL=//p' "$WORK/idx.args")"
if survived && [ "$(sed -n 's/^REQ=//p' "$WORK/idx.args")" = "$WORK" ] && [ "$(sed -n '1,2p' "$WORK/idx.args" | sed -n 's/^REPOS<<//p')" = "$WORK" ]; then ok "B15a: the city-root repo (dirname GC_CITY) is passed as the required repo and is the first one listed"; else bad "B15a: $(cat "$WORK/idx.args")"; fi
case "$DL" in ''|*[!0-9]*) bad "B15b: deadline '$DL' is not a number" ;; *) if [ "$DL" -ge 60 ] && [ "$DL" -le 300 ]; then ok "B15b: budget 60 s → the build gets an absolute deadline (t0+60 = $DL)"; else bad "B15b: deadline $DL"; fi ;; esac
reset_state; add_bead wa-arg2 1 batista-wa "story:approved"; rm -f "$WORK/idx.args"   # the first run released wa-arg1: a pass with nothing crew-held never builds the index
run_pass 3 PILOT_CREW_RELEASE_MAX_SECS=0
[ "$(sed -n 's/^DL=//p' "$WORK/idx.args")" = "0" ] && ok "B15c: budget 0 (off) → deadline 0 (none)" || bad "B15c: $(cat "$WORK/idx.args")"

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
