#!/usr/bin/env bash
# gate-guard-ga-78zeb8u-multi-marker-repro.selftest.sh — reproduces ga-78zeb8u: the gate guard claims only ONE
# gate-status:ready marker per sweep, however deep the queue is.
#
# Runs the REAL guard (a copy whose hard-coded GC_CITY points at a scratch dir) end to end, with a stateful fake
# `bd` and no-op `gc`/`git`. The ready markers are branch=main ones: the guard's own gate-main-close path (Step 4)
# closes them cleanly with exit 0 — cheap and deterministic, but each one still goes through the real Step 2
# claim, so the number closed in ONE sweep is the number the guard accepted in that sweep.
# Today: 1 of 10 per sweep (Step 2 picks gate_pick_oldest_marker once, then the per-marker path ends in `exit`).
# Wanted (AC 1 of the bead): >= 3 of 10, oldest first.
#
# Runs under /bin/bash 3.2 (the interpreter launchd uses). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-78zeb8u-repro.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$T" in /?*) ;; *) echo "FATAL: unusable scratch path '$T'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$T" >/dev/null 2>&1; then safe-clean "$T" >/dev/null 2>&1
  else
    rm -f "${T:?}"/m/* "${T:?}"/bin/* "${T:?}"/city/.gc/logs/* "${T:?}"/* >/dev/null 2>&1
    rmdir "${T:?}"/m "${T:?}"/bin "${T:?}"/city/.gc/logs "${T:?}"/city/.gc "${T:?}"/city "${T:?}" >/dev/null 2>&1 \
      || echo "(scratch dir left behind: $T)"
  fi
}
trap finish EXIT

mkdir -p "$T/m" "$T/bin" "$T/city/.gc/logs"
CALLS="$T/calls.txt"; : > "$CALLS"

# ── fake bd: one file per marker (labels, closed flag); list answers only the guard's ready-marker query ──
cat > "$T/bin/bd" <<'BD'
#!/usr/bin/env bash
M="$FAKE_DIR/m"; CALLS="$FAKE_DIR/calls.txt"
args=("$@")
# drop a leading -C <dir>
if [ "${args[0]:-}" = "-C" ]; then args=("${args[@]:2}"); fi
cmd="${args[0]:-}"; sub="${args[1]:-}"
echo "bd ${args[*]}" | cut -c1-200 >> "$CALLS"
marker_json() { # $1 id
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
        # newest first on purpose: the guard has to sort, not trust the order it is handed
        for f in $(ls -r "$M"/*.labels 2>/dev/null); do
          id=$(basename "$f" .labels)
          grep -qx 'gate-status:ready' "$f" && ! grep -qx '__closed' "$f" && marker_json "$id"
        done | jq -s . ;;
      *) echo '[]' ;;
    esac ;;
  show)
    id="${args[1]}"; [ -f "$M/$id.labels" ] || { echo '[]'; exit 1; }
    marker_json "$id" | jq -s . ;;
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

# 10 ready markers, ids m01 (oldest) .. m10 (newest)
i=1
while [ "$i" -le 10 ]; do
  id=$(printf 'ga-m%02d' "$i")
  printf 'type:quality-gate-marker\ngate-status:ready\n' > "$T/m/$id.labels"
  printf 'branch: main\nbead_id: ga-b%02d\nrig: gascity\nauthor: someone\n' "$i" > "$T/m/$id.desc"
  printf '2026-12-09T0%d:%02d:00Z' "$((i / 10))" "$((i % 60))" > "$T/m/$id.created"
  i=$((i+1))
done

# the guard hard-codes GC_CITY: run a copy that points at the scratch city
sed "s|^GC_CITY=.*|GC_CITY=\"$T/city\"|" "$GUARD" > "$T/guard-under-test.sh"
grep -q "^GC_CITY=\"$T/city\"" "$T/guard-under-test.sh" || { echo "FATAL: could not repoint GC_CITY in the guard copy"; exit 1; }

echo "one guard sweep over 10 ready markers"
FAKE_DIR="$T" PATH="$T/bin:$PATH" /bin/bash "$T/guard-under-test.sh" >/dev/null 2>&1
rc=$?
CLOSED=$(grep -c '^CLOSED ' "$CALLS" || true)
echo "  (guard rc=$rc, markers taken through the claim in this sweep: $CLOSED)"

[ "$CLOSED" -ge 3 ] \
  && ok "one sweep took $CLOSED of 10 ready markers (AC1: >= 3)" \
  || bad "one sweep took only $CLOSED of 10 ready markers — want >= 3 (ga-78zeb8u: the guard stops after the first one)"

FIRST3=$(grep '^CLOSED ' "$CALLS" | head -3 | awk '{print $2}' | tr '\n' ' ')
[ "$FIRST3" = "ga-m01 ga-m02 ga-m03 " ] \
  && ok "oldest first: $FIRST3" \
  || bad "order is not oldest-first: got '$FIRST3', want 'ga-m01 ga-m02 ga-m03 '"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
