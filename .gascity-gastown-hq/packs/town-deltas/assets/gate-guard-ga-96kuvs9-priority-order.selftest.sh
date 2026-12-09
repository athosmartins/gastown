#!/usr/bin/env bash
# gate-guard-ga-96kuvs9-priority-order.selftest.sh — locks the fix of ga-96kuvs9: the guard takes the ready markers in the GATE'S order
# (priority of the SOURCE bead > feature > age; a P0 bug with impacto:dano-ao-vivo first; a P1-P4 marker that waited more than 6 h right
# after P0), not oldest first. The locked repro (gate-guard-ga-96kuvs9-priority-order-repro.selftest.sh) proves the headline; this one
# locks the rest of the contract and proves the test can fail:
#   1 the wait-ceiling knob            2 gate_order_markers (pure): classes, the 6 h boundary, the three states of a source bead, invalid
#   priority = P2, markers come back unchanged, "cannot tell" = rc 2 and nothing on stdout   3 gate_ord_read_sources: one batched read per
#   store, cross-store, three states, falsy-zero priority, ids validated   4 PARITY: the dispatcher's own marker-queue code (cut out by its
#   sentinels) and the guard order the same queue the same way   5 whole guard: mixed queue, one-marker sweep, ceiling off / typo, library
#   missing and failing reads fall back to oldest first (and say so), never to "no work"   6 MUTANTS: each reverts one rule in a copy of the
#   guard and its scenario must then FAIL   7 the registry no longer lists the guard as a stage that orders by itself.
# Always runs a COPY of the guard whose GC_CITY points at a scratch city: nothing here touches a real city.
# Runs under /bin/bash 3.2 (the interpreter launchd uses). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"
DISPATCHER="${GATE_DISPATCHER_UNDER_TEST:-$SELF_DIR/quality-gate-dispatcher.sh}"
WO_LIB="${GATE_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got '$2', want '$3'"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

echo "== gate-guard-ga-96kuvs9-priority-order.selftest (ga-96kuvs9) =="
for f in "$GUARD" "$DISPATCHER" "$WO_LIB"; do [ -f "$f" ] || { echo "FATAL: missing $f"; exit 1; }; done
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-96kuvs9.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$T" in /?*) ;; *) echo "FATAL: unusable scratch path '$T'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$T" >/dev/null 2>&1; then safe-clean "$T" >/dev/null 2>&1
  else
    find "${T:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${T:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $T)"
  fi
}
trap finish EXIT

mkdir -p "$T/bin" "$T/scripts" "$T/stub" "$T/city/.gc/logs" "$T/city/scripts" "$T/wa"
cp "$WO_LIB" "$T/scripts/work-order.sh"
export GATE_WORK_ORDER_LIB="$T/scripts/work-order.sh"
# the guard hard-codes GC_CITY: every run below is a copy pointed at the scratch city, with its sibling library beside it
repoint() { sed "s|^GC_CITY=.*|GC_CITY=\"$2\"|" "$1" > "$3" && grep -q "^GC_CITY=\"$2\"" "$3"; }
repoint "$GUARD" "$T/city" "$T/guard.sh" || { echo "FATAL: could not repoint GC_CITY in the guard copy"; exit 1; }

NOW=1782863814
iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
RIGS=$(jq -cn --arg c "$T/city" --arg w "$T/wa" '{rigs:[{name:"gascity",prefix:"ga",path:$c},{name:"whatsapp_automation",prefix:"wa",path:$w}]}')
printf '%s' "$RIGS" > "$T/rigs.json"
# fake gc: `rig list` answers the rigs (or fails when FAKE_GC=down); everything else fails, as in the guard's other selftests
cat > "$T/bin/gc" <<'GC'
#!/bin/sh
case "$*" in *"rig list"*) [ "${FAKE_GC:-}" = down ] && exit 1; cat "$FAKE_GC_RIGS"; exit 0 ;; esac
exit 1
GC
printf '#!/bin/sh\nexit 1\n' > "$T/bin/git"
# stub for the city's read cache: `<shim> -C <store> show <id>... --json` as the live bd answers it (some found -> rc 0 and just those; none -> rc 1 and an error object)
cat > "$T/show-stub.sh" <<'STUB'
#!/usr/bin/env bash
store=""; ids=()
while [ $# -gt 0 ]; do case "$1" in -C) store="$2"; shift 2 ;; show|--json) shift ;; *) ids+=("$1"); shift ;; esac; done
echo "$(basename "$store") ${ids[*]}" >> "$STUB_LOG"
[ -f "$STUB_DIR/$(basename "$store").fail" ] && exit 1
f="$STUB_DIR/$(basename "$store").json"
[ -f "$f" ] || { echo '{"error":"no issues found matching the provided IDs"}'; exit 1; }
out=$(jq -c --argjson want "$(printf '%s\n' "${ids[@]}" | jq -R . | jq -sc .)" '[.[] | select(.id as $i | $want | index($i) != null)]' "$f")
[ "$out" = "[]" ] && { echo '{"error":"no issues found matching the provided IDs"}'; exit 1; }
echo "$out"
STUB
chmod +x "$T/bin/gc" "$T/bin/git" "$T/show-stub.sh"
export FAKE_GC_RIGS="$T/rigs.json" STUB_DIR="$T/stub" STUB_LOG="$T/stub.log"

# ── 1/2/3: the functions, from a lib-only source of the copy ──────────────────────────────────────────────────────────────
# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$T/guard.sh"
set +e
PATH="$T/bin:$PATH"
ids() { jq -r 'map(.id) | join(",")' 2>/dev/null; }
# ord <markers> <sources> [VAR=VAL ...] -> the ids in the gate's order, comma-joined, or CANT(rc); the clock is fixed
ord() {
  local m="$1" s="$2" out rc; shift 2
  out=$( ( export GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW; for kv in "$@"; do export "$kv"; done; gate_order_markers "$m" "$s" ) 2>/dev/null ); rc=$?
  if [ "$rc" -ne 0 ]; then echo "CANT($rc)${out:+ stdout=$out}"; else printf '%s' "$out" | ids; fi
}
# mm <marker id> <source bead> <seconds waited>  — a marker as `bd list` returns it
mm() { jq -cn --arg id "$1" --arg b "$2" --arg ts "$(iso $((NOW - $3)))" '{id:$id, created_at:$ts, description:("branch: x\nbead_id: " + $b), labels:["gate-status:ready"]}'; }
arr() { local o="[" f=1 x; for x in "$@"; do if [ $f = 1 ]; then f=0; else o="$o,"; fi; o="$o$x"; done; printf '%s]' "$o"; }

echo "1. the wait-ceiling knob (the dispatcher's own: 0 = off on purpose, a typo keeps 6 h)"
eq "unset -> 21600" "$(unset GATE_OVERDUE_AFTER_SECONDS; gate_overdue_after_seconds)" "21600"
for v in "" abc 6h -1 1.5 " 21600" 0x10 99999999999 0000000000; do eq "typo '$v' -> 21600 (never off)" "$(GATE_OVERDUE_AFTER_SECONDS=$v gate_overdue_after_seconds)" "21600"; done
eq "0 -> 0 (off)" "$(GATE_OVERDUE_AFTER_SECONDS=0 gate_overdue_after_seconds)" "0"
eq "00000000 -> 0 (not octal)" "$(GATE_OVERDUE_AFTER_SECONDS=00000000 gate_overdue_after_seconds)" "0"
eq "021600 -> 21600 (not octal)" "$(GATE_OVERDUE_AFTER_SECONDS=021600 gate_overdue_after_seconds)" "21600"
eq "300 -> 300" "$(GATE_OVERDUE_AFTER_SECONDS=300 gate_overdue_after_seconds)" "300"

echo "2. gate_order_markers: the rule"
S='{"p0":{"priority":0,"type":"task"},"p2":{"priority":2,"type":"task"},"p1f":{"priority":1,"type":"feature"},"p1t":{"priority":1,"type":"task"},"p3":{"priority":3,"type":"task"},
    "d":{"priority":0,"type":"bug","labels":["impacto:dano-ao-vivo"]},"p0f":{"priority":0,"type":"feature"},"p0b":{"priority":0,"type":"bug","labels":["x"]},
    "p1bd":{"priority":1,"type":"bug","labels":["impacto:dano-ao-vivo"]},"p0td":{"priority":0,"type":"task","labels":["impacto:dano-ao-vivo"]}}'
eq "AC: a P0 submitted 10 s ago beats a P2 that waited 9000 s" "$(ord "$(arr "$(mm old p2 9000)" "$(mm new p0 10)")" "$S")" "new,old"
eq "priority > age: P1 beats P2 beats P3 whatever they waited" "$(ord "$(arr "$(mm c p3 9000)" "$(mm b p2 5000)" "$(mm a p1t 10)")" "$S")" "a,b,c"
eq "inside a priority a feature goes first, then age" "$(ord "$(arr "$(mm t p1t 9000)" "$(mm f p1f 10)")" "$S")" "f,t"
eq "P0: dano bug, then feature, then the rest (a bug without the label is just 'the rest')" "$(ord "$(arr "$(mm b p0b 9500)" "$(mm t p0 50)" "$(mm f p0f 9000)" "$(mm dd d 10)")" "$S")" "dd,f,b,t"
eq "the dano label counts on a P0 BUG only: a P1 bug and a P0 task with it get nothing" "$(ord "$(arr "$(mm x p1bd 9000)" "$(mm y p1f 10)" "$(mm w p0td 8000)" "$(mm z p0 9000)")" "$S")" "z,w,y,x"
eq "same age: the id decides, whatever the input order" "$(ord "$(arr "$(mm bb p1t 500)" "$(mm aa p1t 500)")" "$S")" "aa,bb"
echo "   the 6 h wait ceiling"
eq "waited 21601 s: passes a fresh P1" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm od p2 21601)")" "$S")" "od,fresh"
eq "exactly 21600 s: does not" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm edge p2 21600)")" "$S")" "fresh,edge"
eq "21599 s: does not" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm edge p2 21599)")" "$S")" "fresh,edge"
eq "a P0 never waits behind an overdue one, however old the overdue is" "$(ord "$(arr "$(mm od p3 99999)" "$(mm new p0 10)")" "$S")" "new,od"
eq "overdue markers: the age alone decides (a P3 that waited longer goes before an overdue P1)" "$(ord "$(arr "$(mm a p1f 30000)" "$(mm b p3 40000)" "$(mm c p1f 60)")" "$S")" "b,a,c"
eq "ceiling 0 = off: the plain rule" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm od p2 99999)")" "$S" GATE_OVERDUE_AFTER_SECONDS=0)" "fresh,od"
eq "ceiling 100 s: moves the line (the knob is real)" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm od p2 200)")" "$S" GATE_OVERDUE_AFTER_SECONDS=100)" "od,fresh"
for v in "" abc 6h -1; do eq "ceiling typo '$v' keeps 6 h" "$(ord "$(arr "$(mm fresh p1f 60)" "$(mm od p2 21601)")" "$S" "GATE_OVERDUE_AFTER_SECONDS=$v")" "od,fresh"; done
echo "   three states of the source bead"
eq "not read (absent from the records): after every readable class, oldest first, never P0, never overdue however old" "$(ord "$(arr "$(mm u1 nope 99000)" "$(mm u2 nope2 90000)" "$(mm r p3 10)")" "$S")" "r,u1,u2"
eq "a marker that names no source bead reads as not read" "$(ord "$(arr "$(jq -cn --arg ts "$(iso $((NOW - 500)))" '{id:"ns",created_at:$ts,description:"branch: x",labels:[]}')" "$(mm r p3 10)")" "$S")" "r,ns"
eq "the source bead named by the LABEL when the description has no bead_id" "$(ord "$(arr "$(mm a p3 9000)" "$(jq -cn --arg ts "$(iso $((NOW - 10)))" '{id:"lb",created_at:$ts,description:"branch: x",labels:["source-bead:p0"]}')")" "$S")" "lb,a"
SI='{"nul":{"priority":null,"type":"task"},"str":{"priority":"high","type":"task"},"big":{"priority":7,"type":"bug","labels":["impacto:dano-ao-vivo"]},"neg":{"priority":-1,"type":"task"},"fra":{"priority":2.5,"type":"task"},"p1":{"priority":1,"type":"task"},"p3":{"priority":3,"type":"task"}}'
eq "read with no valid priority = P2 (bd's default): after P1, before P3, and the label cannot make a P0 of it" "$(ord "$(arr "$(mm p3 p3 500)" "$(mm big big 500)" "$(mm fra fra 500)" "$(mm p1 p1 500)" "$(mm nul nul 500)" "$(mm neg neg 500)" "$(mm str str 500)")" "$SI")" "p1,big,fra,neg,nul,str,p3"
SL='{"lnull":{"priority":0,"type":"bug","labels":null},"lstr":{"priority":0,"type":"bug","labels":"impacto:dano-ao-vivo"},"lnone":{"priority":0,"type":"bug"},"lempty":{"priority":0,"type":"bug","labels":[]},"f":{"priority":0,"type":"feature"}}'
eq "labels unreadable (null, a string) or absent or empty: never promoted, so the P0 feature stays first" "$(ord "$(arr "$(mm a lnull 9000)" "$(mm b lstr 9000)" "$(mm c lnone 9000)" "$(mm d lempty 9000)" "$(mm f f 10)")" "$SL")" "f,a,b,c,d"
echo "   the markers come back as they came"
MK=$(arr "$(mm m1 p3 900)" "$(mm m2 d 20)" "$(mm m3 p1f 5)")
OUT=$( ( export GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW; gate_order_markers "$MK" "$S" ) 2>/dev/null )
eq "same objects, no field added or dropped" "$(printf '%s' "$OUT" | jq -S -c 'sort_by(.id)')" "$(printf '%s' "$MK" | jq -S -c 'sort_by(.id)')"
eq "an empty list is an empty list" "$(ord '[]' "$S")" ""
echo "   cannot tell = rc 2 and NOTHING on stdout (never an empty queue)"
eq "markers not a list"                 "$(ord '{"id":"a"}' "$S")" "CANT(2)"
eq "markers not JSON"                   "$(ord 'junk' "$S")" "CANT(2)"
eq "an element that is not an object"   "$(ord '[1,2]' "$S")" "CANT(2)"
eq "sources not an object"              "$(ord "$MK" '[]')" "CANT(2)"
eq "sources empty"                      "$(ord "$MK" '')" "CANT(2)"
cant_with_lib() { bash -c 'export GATE_WORK_ORDER_LIB="$3"; GATE_GUARD_LIB_ONLY=1 . "$4"; set +e; gate_order_markers "$1" "$2" 2>/dev/null; echo "rc=$?"' _ "$MK" "$S" "$1" "$T/guard.sh"; }
eq "library missing"  "$(cant_with_lib "$T/none/work-order.sh")" "rc=2"
printf 'work_order_sort() { return 0; }\n)(' > "$T/broken-lib.sh"
eq "library with a syntax error (not sourced)" "$(cant_with_lib "$T/broken-lib.sh")" "rc=2"
printf 'work_order_sort() { cat > /dev/null; echo "[]"; }\n' > "$T/lossy-lib.sh"
eq "an order that LOSES markers is not used (an answer of another length): rc 2, nothing on stdout" "$(cant_with_lib "$T/lossy-lib.sh")" "rc=2"

echo "3. gate_ord_read_sources"
export GATE_SRC_SHOW_SCRIPT="$T/show-stub.sh"
jq -cn '[{id:"ga-a",priority:0,issue_type:"bug",labels:["impacto:dano-ao-vivo"]},{id:"ga-b",priority:3,issue_type:"task"},{id:"ga-x",priority:1,issue_type:"task"}]' > "$T/stub/city.json"
jq -cn '[{id:"wa-c",priority:1,issue_type:"feature",labels:[]}]' > "$T/stub/wa.json"
mw() { jq -cn --arg id "$1" --arg d "$2" '{id:$id, created_at:"2026-06-30T00:00:00Z", description:$d, labels:[]}'; }
RM=$(arr "$(mw m1 'bead_id: ga-a')" "$(mw m2 'bead_id: ga-b')" "$(mw m3 'bead_id: wa-c
bead_rig: whatsapp_automation')" "$(mw m4 'bead_id: ga-gone')" "$(mw m5 'bead_id: --all')" "$(mw m6 'branch: x')" "$(mw m7 'bead_id: ga-a')")
: > "$T/stub.log"
R=$(gate_ord_read_sources "$RM" 2>"$T/err.txt"); rc=$?
eq "rc 0" "$rc" "0"
eq "read: ga-a, ga-b, wa-c — not ga-gone, not '--all', not the marker with no source" "$(printf '%s' "$R" | jq -c 'keys')" '["ga-a","ga-b","wa-c"]'
eq "priority 0 stays 0 (the falsy-zero trap)" "$(printf '%s' "$R" | jq -c '."ga-a".priority')" "0"
eq "labels travel as read; a record without the key has none; an empty list stays an empty list" "$(printf '%s' "$R" | jq -c '[."ga-a".labels, (."ga-b" | has("labels")), ."wa-c".labels]')" '[["impacto:dano-ao-vivo"],false,[]]'
eq "ONE batched read per store (HQ for ga-*, the wa store for wa-c) — not one per marker" "$(sort "$T/stub.log" | tr '\n' '|')" "city ga-a ga-b ga-gone|wa wa-c|"
eq "an invalid id never reaches a command line" "$(grep -c -- '--all' "$T/stub.log")" "0"
has "$(cat "$T/err.txt")" "UNREADABLE for: ga-gone" && ok "the unreadable bead is said, by id" || bad "no UNREADABLE line for ga-gone: $(cat "$T/err.txt")"
: > "$T/stub.log"; : > "$T/stub/wa.fail"
R=$(gate_ord_read_sources "$RM" 2>"$T/err.txt")
eq "a store that is down costs only ITS beads (wa-c unreadable, the others still read)" "$(printf '%s' "$R" | jq -c 'keys')" '["ga-a","ga-b"]'
has "$(cat "$T/err.txt")" "UNREADABLE for: ga-gone,wa-c" && ok "...and says which beads it could not read" || bad "unreadable beads not named: $(cat "$T/err.txt")"
rm -f "$T/stub/wa.fail"
R=$(FAKE_GC=down gate_ord_read_sources "$RM" 2>/dev/null)
eq "rig list unavailable: HQ only (a wa-* bead reads as unreadable), nothing crashes" "$(printf '%s' "$R" | jq -c 'keys')" '["ga-a","ga-b"]'
R=$(GATE_SRC_SHOW_SCRIPT="$T/none.sh" gate_ord_read_sources "$RM" 2>/dev/null); rc=$?
eq "read cache missing: {} and rc 0 (every marker unreadable -> oldest first)" "$rc/$R" "0/{}"
eq "no markers: {}" "$(gate_ord_read_sources '[]' 2>/dev/null)" "{}"
eq "markers that are not JSON: {} and said" "$(gate_ord_read_sources 'junk' 2>"$T/err.txt")/$(grep -c 'could not work out' "$T/err.txt")" "{}/1"

echo "4. PARITY with the dispatcher's own marker-queue code (cut out by its sentinels, never a copy)"
extract_block() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1"; }
SRC_BLOCK="$(extract_block "$DISPATCHER" gate-src-class)"; SELECT_BLOCK="$(extract_block "$DISPATCHER" marker-select)"
if [ -z "$SRC_BLOCK" ] || [ -z "$SELECT_BLOCK" ]; then bad "could not cut the dispatcher's gate-src-class / marker-select block (sentinels moved?)"; else
  W="$T/parity"; mkdir -p "$W"
  # source beads: every priority x type, the dano label in its states, priorities that are not 0-4, a bead of the wa store, one that is nowhere
  jq -cn '[ {id:"ga-a",priority:0,issue_type:"bug",labels:["impacto:dano-ao-vivo"]}, {id:"ga-b",priority:0,issue_type:"bug",labels:["x"]},
            {id:"ga-c",priority:0,issue_type:"feature"}, {id:"ga-d",priority:0,issue_type:"task"}, {id:"ga-e",priority:0,issue_type:"bug",labels:null},
            {id:"ga-f",priority:1,issue_type:"feature"}, {id:"ga-g",priority:1,issue_type:"task"}, {id:"ga-h",priority:1,issue_type:"bug",labels:["impacto:dano-ao-vivo"]},
            {id:"ga-i",priority:2,issue_type:"feature"}, {id:"ga-j",priority:2,issue_type:"task"}, {id:"ga-k",priority:3,issue_type:"task"},
            {id:"ga-l",priority:4,issue_type:"chore"}, {id:"ga-m",priority:null,issue_type:"task"}, {id:"ga-n",priority:"high",issue_type:"task"},
            {id:"ga-o",priority:7,issue_type:"bug",labels:["impacto:dano-ao-vivo"]}, {id:"ga-q",priority:1,issue_type:"epic"} ]' > "$W/city.json"
  jq -cn '[ {id:"wa-p",priority:0,issue_type:"task"}, {id:"wa-r",priority:2,issue_type:"feature"}, {id:"wa-s",priority:2,issue_type:"bug",labels:["impacto:dano-ao-vivo"]} ]' > "$W/wa.json"
  # one marker per line: id, description (bead, and its rig when it is the wa store's), seconds waited. Ties, the 6 h line (21599 / 21600 / 21601), an
  # overdue marker of every priority, a bead nobody has (ga-zz: unreadable, 90000 s old) and two markers for one bead
  mq() { jq -cn --arg id "$1" --arg d "$2" --arg ts "$(iso $((NOW - $3)))" '{id:$id, created_at:$ts, description:$d, labels:["gate-status:queued"]}'; }
  WAR='
bead_rig: whatsapp_automation'
  PM=$(arr "$(mq q-a 'bead_id: ga-a' 120)" "$(mq q-b 'bead_id: ga-b' 900)" "$(mq q-c 'bead_id: ga-c' 20000)" "$(mq q-d 'bead_id: ga-d' 20000)" \
    "$(mq q-e 'bead_id: ga-e' 77000)" "$(mq q-f 'bead_id: ga-f' 21599)" "$(mq q-g 'bead_id: ga-g' 25000)" "$(mq q-h 'bead_id: ga-h' 21601)" \
    "$(mq q-i 'bead_id: ga-i' 21601)" "$(mq q-j 'bead_id: ga-j' 21600)" "$(mq q-k 'bead_id: ga-k' 40000)" "$(mq q-l 'bead_id: ga-l' 100)" \
    "$(mq q-m 'bead_id: ga-m' 30000)" "$(mq q-n 'bead_id: ga-n' 500)" "$(mq q-o 'bead_id: ga-o' 60000)" "$(mq q-p "bead_id: wa-p$WAR" 10)" \
    "$(mq q-r "bead_id: wa-r$WAR" 30000)" "$(mq q-s 'bead_id: wa-s' 700)" "$(mq q-q 'bead_id: ga-q' 20000)" "$(mq q-z 'bead_id: ga-zz' 90000)" "$(mq q-y 'bead_id: ga-zz' 20000)")
  # the dispatcher: its own reader, then its own selection program, on the same stub, the same rigs, the same clock
  ANN=$(env GC_CITY="$T/city" GATE_SRC_SHOW_SCRIPT="$T/show-stub.sh" STUB_DIR="$W" STUB_LOG="$W/d.log" MARKERS="$PM" RIGS_JSON="$RIGS" \
    bash -c 'log(){ :; }; warn(){ :; }; gc_json_or_unknown(){ printf "%s" "$RIGS_JSON"; }'$'\n'"$SRC_BLOCK"$'\ngate_src_class_enrich "$MARKERS"' 2>/dev/null)
  D_ORDER=$(env MARKERS_JSON="$ANN" GATE_MARKER_NOW_OVERRIDE_EPOCH="$NOW" bash -c "$SELECT_BLOCK"$'\nprintf "%s" "${MARKER_ORDER_JSON:-[]}"' 2>/dev/null | jq -r 'map(.id) | join(",")' 2>/dev/null)
  # the guard
  G_ORDER=$( ( export STUB_DIR="$W" STUB_LOG="$W/g.log" GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW; gate_pick_next_markers "$PM" 100 "" ) 2>/dev/null | ids)
  case "$D_ORDER" in ?*) ok "the dispatcher's code ran over the queue (${D_ORDER%%,*} first)" ;; *) bad "the dispatcher's selection program produced nothing — the extraction harness is broken" ;; esac
  eq "the guard orders the 21 ready markers exactly as the dispatcher orders them" "$G_ORDER" "$D_ORDER"
  PM2=$(printf '%s' "$PM" | jq -c 'reverse')
  eq "...whatever order bd lists them in" "$( ( export STUB_DIR="$W" STUB_LOG="$W/g.log" GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW; gate_pick_next_markers "$PM2" 100 "" ) 2>/dev/null | ids)" "$D_ORDER"
  eq "...with the wait ceiling off too" "$( ( export STUB_DIR="$W" STUB_LOG="$W/g.log" GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW GATE_OVERDUE_AFTER_SECONDS=0; gate_pick_next_markers "$PM" 100 "" ) 2>/dev/null | ids)" \
    "$(env MARKERS_JSON="$ANN" GATE_MARKER_NOW_OVERRIDE_EPOCH="$NOW" GATE_OVERDUE_AFTER_SECONDS=0 bash -c "$SELECT_BLOCK"$'\nprintf "%s" "${MARKER_ORDER_JSON:-[]}"' 2>/dev/null | jq -r 'map(.id) | join(",")' 2>/dev/null)"
  eq "k and the excluded ids: the next 3 not yet attempted, in that order" "$( ( export STUB_DIR="$W" STUB_LOG="$W/g.log" GATE_MARKER_NOW_OVERRIDE_EPOCH=$NOW; gate_pick_next_markers "$PM" 3 "q-a q-b" ) 2>/dev/null | ids)" "$(printf '%s' "$D_ORDER" | tr ',' '\n' | grep -v -x -e 'q-a' -e 'q-b' | head -3 | tr '\n' ',' | sed 's/,$//')"
fi
eq "an unreadable list is rc != 0, never an empty wave" "$(gate_pick_next_markers 'junk' 3 "" >/dev/null 2>&1; echo $?)" "1"
eq "the one-marker list (the multi-marker child's) is that marker, nothing read" "$( : > "$T/stub.log"; gate_pick_next_marker "$(arr "$(mm only p3 10)")" 2>/dev/null | jq -r .id)/$(wc -l < "$T/stub.log" | tr -d ' ')" "only/0"
unset GATE_SRC_SHOW_SCRIPT
set -uo pipefail

# ── 5/6: whole guard ──────────────────────────────────────────────────────────────────────────────────────────────────────
echo "5. whole guard (a copy pointed at a scratch city; fake bd, gc, git; branch=main markers, which Step 4 closes: the closing order is the taking order)"
cat > "$T/bin/bd" <<'BD'
#!/usr/bin/env bash
M="$FAKE_DIR/m"; S="$FAKE_DIR/src"; CALLS="$FAKE_DIR/calls.txt"
args=("$@"); if [ "${args[0]:-}" = "-C" ]; then args=("${args[@]:2}"); fi
cmd="${args[0]:-}"; sub="${args[1]:-}"
echo "bd ${args[*]}" | cut -c1-200 >> "$CALLS"
marker_json() { local id="$1" labels; labels=$(sed '/^__/d' "$M/$id.labels" | jq -R . | jq -s .)
  jq -c --arg id "$id" --argjson labels "$labels" --arg desc "$(cat "$M/$id.desc")" --arg ts "$(cat "$M/$id.created")" -n '{id:$id,labels:$labels,description:$desc,created_at:$ts,status:"open",priority:2,issue_type:"task"}'; }
case "$cmd" in
  list) case "${args[*]}" in *type:quality-gate-marker*gate-status:ready*)
          for f in $(ls -r "$M"/*.labels 2>/dev/null); do id=$(basename "$f" .labels); grep -qx 'gate-status:ready' "$f" && ! grep -qx '__closed' "$f" && marker_json "$id"; done | jq -s . ;;
        *) echo '[]' ;; esac ;;
  show) out=""; n=0
        for a in "${args[@]:1}"; do case "$a" in --*) continue ;; esac
          if [ -f "$M/$a.labels" ]; then j=$(marker_json "$a"); elif [ -f "$S/$a.json" ]; then j=$(cat "$S/$a.json"); else continue; fi
          out="$out${out:+,}$j"; n=$((n + 1)); done
        if [ "$n" -eq 0 ]; then echo '{"error":"no issues found matching the provided IDs"}'; exit 1; fi; echo "[$out]" ;;
  label) id="${args[2]}"; l="${args[3]}"
         case "$sub" in add) grep -qx "$l" "$M/$id.labels" 2>/dev/null || echo "$l" >> "$M/$id.labels" ;; remove) grep -vx "$l" "$M/$id.labels" > "$M/$id.labels.n"; mv "$M/$id.labels.n" "$M/$id.labels" ;; esac ;;
  close) echo "__closed" >> "$M/${args[1]}.labels"; echo "CLOSED ${args[1]}" >> "$CALLS" ;;
  *) echo '[]' ;;
esac
exit 0
BD
chmod +x "$T/bin/bd"
printf '#!/bin/sh\nexec bd "$@"\n' > "$T/passthrough.sh"
# mkq <n> <source priority | none> <type> <labels json | null> <seconds waited> — marker n (and its source bead unless none) under $D
mkq() {
  local id="ga-mk$1" src="ga-src$1"
  printf 'type:quality-gate-marker\ngate-status:ready\n' > "$D/m/$id.labels"
  printf 'branch: main\nbead_id: %s\nrig: gascity\nauthor: someone\n' "$src" > "$D/m/$id.desc"
  printf '%s' "$(iso $(( $(date -u +%s) - $5 )))" > "$D/m/$id.created"
  [ "$2" = none ] || jq -cn --arg id "$src" --argjson p "$2" --arg t "$3" --argjson l "$4" '{id:$id,title:"source",status:"open",priority:$p,issue_type:$t} + (if $l == null then {} else {labels:$l} end)' > "$D/src/$src.json"
}
# the queue: mk8's source bead does not exist (unreadable); mk2 waited 7 h; mk6 is a P0 bug with the dano label
build_queue() { mkq 1 2 task null 7200; mkq 2 2 task null 25200; mkq 3 1 task null 3600; mkq 4 0 task null 600; mkq 5 3 task null 10800
                mkq 6 0 bug '["impacto:dano-ao-vivo"]' 300; mkq 7 1 feature null 1800; mkq 8 none x null 32400; }
# run_sweep <name> <guard file> [VAR=VAL ...] -> SC_ORDER (closing order), SC_LOG, SC_CALLS
run_sweep() {
  local name="$1" guard="$2" d; shift 2; d="$T/$name"
  mkdir -p "$d/m" "$d/src" "$d/city/.gc/logs" "$d/city/scripts"; : > "$d/calls.txt"
  D="$d"; build_queue
  cp "$T/passthrough.sh" "$d/city/scripts/bd-list-cached.sh"; chmod +x "$d/city/scripts/bd-list-cached.sh"
  repoint "$guard" "$d/city" "$d/guard.sh" || { echo "FATAL: repoint"; exit 1; }
  # gc fails here (no rig list: the HQ store is the only candidate), as in the guard's other whole-guard selftests
  ( export FAKE_DIR="$d" FAKE_GC=down PATH="$T/bin:$PATH"; for kv in "$@"; do export "$kv"; done; /bin/bash "$d/guard.sh" >/dev/null 2>&1 )
  SC_ORDER=$(grep '^CLOSED ' "$d/calls.txt" | awk '{print $2}' | tr '\n' ',' | sed 's/,$//'); SC_LOG="$d/city/.gc/logs/quality-gate-guard.log"; SC_CALLS="$d/calls.txt"
}
M="ga-mk"
WANT_ORDER="${M}6,${M}4,${M}2,${M}7,${M}3,${M}1,${M}5,${M}8"
WANT_OFF="${M}6,${M}4,${M}7,${M}3,${M}2,${M}1,${M}5,${M}8"
WANT_FIFO="${M}8,${M}2,${M}5,${M}1,${M}3,${M}7,${M}4,${M}6"
run_sweep s-default "$GUARD"
eq "default sweep: dano bug, P0, the 7 h P2 (> 6 h), P1 feature, P1, P2, P3, then the marker whose source could not be read" "$SC_ORDER" "$WANT_ORDER"
has "$(cat "$SC_LOG")" "ordered by priority > feature > age" && ok "the log says the queue was ordered, with each marker's priority" || bad "no 'ordered by priority' line in the guard log"
eq "source beads read in batches (<= one read per wave of 3, never one per marker)" "$([ "$(grep -c '^bd show ga-src' "$SC_CALLS")" -le 3 ] && echo yes || echo no)" "yes"
run_sweep s-one "$GUARD" GATE_GUARD_MAX_MARKERS_PER_SWEEP=1
eq "the one-marker sweep takes the HEAD of the order (the P0 dano bug), not the oldest" "$SC_ORDER" "${M}6"
run_sweep s-off "$GUARD" GATE_OVERDUE_AFTER_SECONDS=0
eq "ceiling off: the 7 h P2 no longer passes the P1s" "$SC_ORDER" "$WANT_OFF"
has "$(cat "$SC_LOG")" "wait-ceiling tier OFF" && ok "...and the log says the tier is off" || bad "log does not say the ceiling is off"
run_sweep s-typo "$GUARD" GATE_OVERDUE_AFTER_SECONDS=6h
eq "ceiling typo: still 6 h" "$SC_ORDER" "$WANT_ORDER"
run_sweep s-nolib "$GUARD" "GATE_WORK_ORDER_LIB=$T/none/work-order.sh"
eq "library missing: every marker is still taken, oldest first" "$SC_ORDER" "$WANT_FIFO"
has "$(cat "$SC_LOG")" "work-order.sh is missing" && has "$(cat "$SC_LOG")" "oldest first this round" && ok "...and the log says why" || bad "no log line about the missing library"
printf '#!/bin/sh\nexit 1\n' > "$T/failing-shim.sh"; chmod +x "$T/failing-shim.sh"
run_sweep s-noread "$GUARD" "GATE_SRC_SHOW_SCRIPT=$T/failing-shim.sh"
eq "source reads failing: every marker is still taken, oldest first (all unreadable) — not 'no work'" "$SC_ORDER" "$WANT_FIFO"
has "$(cat "$SC_LOG")" "UNREADABLE for:" && ok "...and the log names the unreadable beads" || bad "no UNREADABLE line"

echo "6. mutants: each reverts one rule in a copy of the guard; the scenario that guards the rule must FAIL"
mutate() { # <name> <sed expr> — $T/mut-<name>.sh must differ from the guard in exactly the intended place
  sed "$2" "$GUARD" > "$T/mut-$1.sh"
  if cmp -s "$GUARD" "$T/mut-$1.sh"; then bad "mutant $1 did not apply (the guard text changed?)"; return 1; fi
  return 0
}
mutate fifo 's|gate_pick_next_markers "\$MARKERS_JSON" "\$_k" "\$_attempted"|gate_pick_oldest_markers "$MARKERS_JSON" "$_k" "$_attempted"|' \
  && { run_sweep m-fifo "$T/mut-fifo.sh"; [ "$SC_ORDER" != "$WANT_ORDER" ] && ok "mutant 'oldest first again' is caught: $SC_ORDER" || bad "mutant 'oldest first again' survived"; }
mutate noceiling 's|--overdue-after "\$_od"|--overdue-after 0|' \
  && { run_sweep m-noceil "$T/mut-noceiling.sh"; [ "$SC_ORDER" != "$WANT_ORDER" ] && ok "mutant 'no 6 h ceiling' is caught: $SC_ORDER" || bad "mutant 'no 6 h ceiling' survived"; }
mutate unreadable0 's|(if \$r == null then {}|(if $r == null then {priority: 0}|' \
  && { run_sweep m-unread0 "$T/mut-unreadable0.sh"; [ "$SC_ORDER" != "$WANT_ORDER" ] && ok "mutant 'an unreadable source is P0' is caught: $SC_ORDER" || bad "mutant 'an unreadable source is P0' survived"; }
mutate nofallback 's|^\( *\)_gate_ord_say warn "ready-queue order: could not order the .*|\1return 1|' \
  && { run_sweep m-nofb "$T/mut-nofallback.sh" "GATE_WORK_ORDER_LIB=$T/none/work-order.sh"; [ "$SC_ORDER" != "$WANT_FIFO" ] && ok "mutant 'no oldest-first fallback' is caught: took '${SC_ORDER:-nothing}'" || bad "mutant 'no oldest-first fallback' survived"; }
mutate prio2 's|if prio_ok then \. else 2 end|if prio_ok then . else 0 end|' \
  && { GOT=$(bash -c 'export GATE_WORK_ORDER_LIB='"$T"'/scripts/work-order.sh GATE_MARKER_NOW_OVERRIDE_EPOCH='"$NOW"'; GATE_GUARD_LIB_ONLY=1 . '"$T"'/mut-prio2.sh; set +e; gate_order_markers "$1" "$2" 2>/dev/null | jq -r "map(.id)|join(\",\")"' _ \
       "$(arr "$(mm p3 p3 500)" "$(mm nul nul 500)" "$(mm p1 p1 500)")" "$SI"); [ "$GOT" != "p1,nul,p3" ] && ok "mutant 'invalid priority is P0' is caught: $GOT" || bad "mutant 'invalid priority is P0' survived"; }

echo "7. the registry: the guard is no longer a stage that orders by itself"
REG="$SELF_DIR/scripts/work-order.registry.tsv"
eq "no consumer row left for quality-gate-guard.sh" "$(awk -F'\t' '$1 == "consumer" && $2 ~ /quality-gate-guard\.sh/' "$REG" | wc -l | tr -d ' ')" "0"
eq "its two oldest-first helpers are listed as the degraded-mode fallback" "$(awk -F'\t' '$1 == "reviewed" && $2 ~ /quality-gate-guard\.sh/ && $3 ~ /created_at/ && $5 ~ /fallback/' "$REG" | wc -l | tr -d ' ')" "2"
LINT=$(cd "$SELF_DIR/../../.." && python3 -I -B scripts/work_order.py lint 2>&1)
eq "the registry lint has nothing to say about the guard (UNREGISTERED or STALE)" "$(printf '%s\n' "$LINT" | grep -c 'quality-gate-guard\.sh')" "0"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
