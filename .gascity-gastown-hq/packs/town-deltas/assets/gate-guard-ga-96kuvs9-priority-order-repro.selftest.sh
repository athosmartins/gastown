#!/usr/bin/env bash
# gate-guard-ga-96kuvs9-priority-order-repro.selftest.sh — reproduces ga-96kuvs9: the gate guard takes the ready markers
# OLDEST FIRST (FIFO) and ignores the priority of the bead each one was submitted for, so a P0 waits behind older P2s
# (measured 09/12: 20 ready, ga-csppynh and ga-mvarrlj, both P0, behind P2s). The dispatcher already orders by the rule
# Athos decided on 06/10 — priority of the source bead > feature > age, plus the 6 h wait ceiling — and the guard, the
# stage in front of it, has to take markers in that same order.
#
# Runs the REAL guard end to end: a copy whose hard-coded GC_CITY points at a scratch city, a stateful fake `bd` that
# also answers `show` for the SOURCE beads (priority, type), no-op `gc` and `git`, and the guard's sibling library
# scripts/work-order.sh next to the copy, the way it sits in production. The ready markers are branch=main ones: Step 4
# (gate-main-close) closes each with exit 0 — cheap and deterministic, and each one still goes through the real Step 2
# claim, so the ORDER they are closed in is the order the guard took them.
#
#   marker   source bead   priority   waited in the gate
#   ga-mk1   ga-src1       P2         2 h
#   ga-mk2   ga-src2       P2         7 h   (more than 6 h: it goes after every P0 and before every P1-P4 that has not waited that long)
#   ga-mk3   ga-src3       P1         1 h
#   ga-mk4   ga-src4       P0         10 min (the newest)
#   ga-mk5   ga-src5       P3         3 h
# The markers carry NO priority of their own that matters (every marker is P2, as /gate-done creates them), so only a
# guard that reads the source bead can tell them apart.
# Today (FIFO):  ga-mk2 ga-mk5 ga-mk1 ga-mk3 ga-mk4.   Wanted:  ga-mk4 ga-mk2 ga-mk3 ga-mk1 ga-mk5.
#
# Runs under /bin/bash 3.2 (the interpreter launchd uses). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"
WORK_ORDER_LIB="${GATE_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
[ -f "$WORK_ORDER_LIB" ] || { echo "FATAL: missing $WORK_ORDER_LIB"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-96kuvs9-repro.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$T" in /?*) ;; *) echo "FATAL: unusable scratch path '$T'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$T" >/dev/null 2>&1; then safe-clean "$T" >/dev/null 2>&1
  else
    find "${T:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${T:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $T)"
  fi
}
trap finish EXIT

mkdir -p "$T/m" "$T/src" "$T/bin" "$T/scripts" "$T/city/.gc/logs" "$T/city/scripts"
CALLS="$T/calls.txt"; : > "$CALLS"

# ── fake bd: one file per marker (labels, description, created) and one JSON per source bead ──
cat > "$T/bin/bd" <<'BD'
#!/usr/bin/env bash
M="$FAKE_DIR/m"; S="$FAKE_DIR/src"; CALLS="$FAKE_DIR/calls.txt"
args=("$@")
if [ "${args[0]:-}" = "-C" ]; then args=("${args[@]:2}"); fi
cmd="${args[0]:-}"; sub="${args[1]:-}"
echo "bd ${args[*]}" | cut -c1-200 >> "$CALLS"
marker_json() { # $1 id — every marker is P2 / task, like the ones /gate-done creates
  local id="$1" labels
  labels=$(sed '/^__/d' "$M/$id.labels" | jq -R . | jq -s .)
  jq -c --arg id "$id" --argjson labels "$labels" --arg desc "$(cat "$M/$id.desc")" --arg ts "$(cat "$M/$id.created")" \
    -n '{id:$id,labels:$labels,description:$desc,created_at:$ts,status:"open",priority:2,issue_type:"task"}'
}
case "$cmd" in
  list)
    all="${args[*]}"
    case "$all" in
      *type:quality-gate-marker*gate-status:ready*)
        # newest first on purpose: the guard has to order, not trust the order it is handed
        for f in $(ls -r "$M"/*.labels 2>/dev/null); do
          id=$(basename "$f" .labels)
          grep -qx 'gate-status:ready' "$f" && ! grep -qx '__closed' "$f" && marker_json "$id"
        done | jq -s . ;;
      *) echo '[]' ;;
    esac ;;
  show)
    # one id or many (the guard may batch the source beads of the whole queue): like the real bd, some found -> rc 0 and
    # an array of just those; none found -> rc 1 and an error object
    out=""; n=0
    for a in "${args[@]:1}"; do
      case "$a" in --*) continue ;; esac
      if [ -f "$M/$a.labels" ]; then j=$(marker_json "$a")
      elif [ -f "$S/$a.json" ]; then j=$(cat "$S/$a.json")
      else continue; fi
      out="$out${out:+,}$j"; n=$((n + 1))
    done
    if [ "$n" -eq 0 ]; then echo '{"error":"no issues found matching the provided IDs"}'; exit 1; fi
    echo "[$out]" ;;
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
# the city's read cache shim is a drop-in prefix for `bd <args>`: here it just runs the fake
printf '#!/bin/sh\nexec bd "$@"\n' > "$T/city/scripts/bd-list-cached.sh"
chmod +x "$T/bin/bd" "$T/bin/gc" "$T/bin/git" "$T/city/scripts/bd-list-cached.sh"

NOW=$(date -u +%s)
iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
# mk <n> <source priority> <seconds the marker has waited>
mk() {
  local id="ga-mk$1" src="ga-src$1"
  printf 'type:quality-gate-marker\ngate-status:ready\n' > "$T/m/$id.labels"
  printf 'branch: main\nbead_id: %s\nrig: gascity\nauthor: someone\n' "$src" > "$T/m/$id.desc"
  printf '%s' "$(iso $((NOW - $3)))" > "$T/m/$id.created"
  jq -cn --arg id "$src" --argjson p "$2" '{id:$id,title:"source bead",status:"open",priority:$p,issue_type:"task"}' > "$T/src/$src.json"
}
mk 1 2 7200
mk 2 2 25200
mk 3 1 3600
mk 4 0 600
mk 5 3 10800

# the guard hard-codes GC_CITY: run a copy that points at the scratch city, with its sibling library beside it
sed "s|^GC_CITY=.*|GC_CITY=\"$T/city\"|" "$GUARD" > "$T/guard-under-test.sh"
grep -q "^GC_CITY=\"$T/city\"" "$T/guard-under-test.sh" || { echo "FATAL: could not repoint GC_CITY in the guard copy"; exit 1; }
cp "$WORK_ORDER_LIB" "$T/scripts/work-order.sh"

echo "one guard sweep over 5 ready markers (P2 2h, P2 7h, P1 1h, P0 10min, P3 3h)"
FAKE_DIR="$T" GATE_WORK_ORDER_LIB="$T/scripts/work-order.sh" PATH="$T/bin:$PATH" /bin/bash "$T/guard-under-test.sh" >/dev/null 2>&1
rc=$?
TAKEN=$(grep -c '^CLOSED ' "$CALLS" || true)
ORDER=$(grep '^CLOSED ' "$CALLS" | awk '{print $2}' | tr '\n' ' ')
echo "  (guard rc=$rc, markers taken in this sweep: $TAKEN)"

[ "$TAKEN" -eq 5 ] \
  && ok "all 5 ready markers were taken" \
  || bad "only $TAKEN of the 5 ready markers were taken — the sweep itself did not run as expected"

WANT="ga-mk4 ga-mk2 ga-mk3 ga-mk1 ga-mk5 "
[ "$ORDER" = "$WANT" ] \
  && ok "taken in the gate's order: P0, then the P2 that waited > 6 h, then P1, P2, P3" \
  || bad "closing order is '$ORDER' — want '$WANT' (P0 first, then the P2 that waited > 6 h, then P1, P2, P3)"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
