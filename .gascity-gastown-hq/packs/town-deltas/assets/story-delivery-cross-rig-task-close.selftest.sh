#!/usr/bin/env bash
# story-delivery-cross-rig-task-close.selftest.sh — ga-qgpmnvh.
#
# BUG: the Step 1b task reconciler of story-delivery.sh looked for a bead's merge
# commit only in the repo of the STORE that holds the bead. A property_scrapers
# bead whose code was delivered in another rig (ps-edui.1.4 → whatsapp_automation,
# ps-7zq7.2 → lexbh) was never found there, so it stayed gate:passed and open.
#
# This runs the REAL Step 1b block (cut out of the script) against real git repos
# and fake `bd`/`gc` executables on PATH: no live Dolt, gc or launchd.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${STORY_DELIVERY_UNDER_TEST:-$SELF_DIR/story-delivery.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/sd-cross-rig.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
export FIX="$T/fix"
mkdir -p "$T/bin" "$FIX/list" "$FIX/comments" "$FIX/siblings"

sed -n '/^TASK_COUNT=0$/,/^# ── End Step 1b/p' "$SCRIPT" > "$T/step1b.sh"
[ -s "$T/step1b.sh" ] || { echo "FATAL: could not cut Step 1b out of $SCRIPT"; exit 1; }

# ── fake bd / gc ─────────────────────────────────────────────────────────────
cat > "$T/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
store=""
if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
cmd="${1:-}"; shift || true
case "$cmd" in
  list)
    case " $* " in
      *" --label source-bead:"*)
        id=$(printf '%s\n' "$@" | sed -n 's/^source-bead://p')
        [ -e "$FIX/siblings/$id.fail" ] && exit 1
        cat "$FIX/siblings/$id.json" 2>/dev/null || echo '[]' ;;
      *) cat "$FIX/list/$(basename "$store").json" 2>/dev/null || echo '[]' ;;
    esac ;;
  show)
    id="$1"
    [ -e "$FIX/comments/$id.fail" ] && exit 1
    jq -n --arg id "$id" --arg c "$(cat "$FIX/comments/$id.txt" 2>/dev/null)" \
      '[{id: $id, comments: (if $c == "" then [] else [{text: $c}] end)}]' ;;
  comments) id="$1"; [ -e "$FIX/comments/$id.fail" ] && exit 1; cat "$FIX/comments/$id.txt" 2>/dev/null ;;
  close)    printf 'close\t%s\t%s\t%s\n' "$(basename "$store")" "$1" "$3" >> "$FIX/writes.log" ;;
  comment)  printf 'comment\t%s\t%s\n' "$(basename "$store")" "$1" >> "$FIX/writes.log" ;;
  label)    printf 'label\t%s\t%s\n' "$(basename "$store")" "$*" >> "$FIX/writes.log" ;;
  sql)      echo '[]' ;;
  *)        exit 0 ;;
esac
BDEOF
cat > "$T/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
exit 0
GCEOF
chmod +x "$T/bin/bd" "$T/bin/gc"

# ── rigs: ps (holds the beads), wa (another rig where code is delivered) ─────
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
mkrig() {
  g init -q --bare "$T/$1.origin.git" && g clone -q "$T/$1.origin.git" "$T/$1" 2>/dev/null \
    && g -C "$T/$1" checkout -q -B main && g -C "$T/$1" commit -q --allow-empty -m "init" \
    && g -C "$T/$1" push -q origin main
}
commit_main() { g -C "$T/$1" commit -q --allow-empty -m "$2" && g -C "$T/$1" push -q origin main; }
mkrig ps || { echo "FATAL: fixture repo ps"; exit 1; }
mkrig wa || { echo "FATAL: fixture repo wa"; exit 1; }

commit_main wa "feat(ps-x1): delivered in the other rig"
commit_main wa "feat(ps-x4): delivered, sibling marker still open"
commit_main wa "feat(ps-x5): delivered, sibling query fails"
commit_main wa "feat(ps-x6): delivered, comments unreadable"
commit_main wa "feat(ps-x8): delivered, comment names a rig that does not exist"
commit_main wa "fix(wa-other): unrelated (context ps-x9)"
g -C "$T/wa" checkout -q -b side
g -C "$T/wa" commit -q --allow-empty -m "feat(ps-x3): only on a branch, never merged"
g -C "$T/wa" push -q origin side
g -C "$T/wa" checkout -q main
commit_main ps "fix(ps-x7): delivered in the bead's own rig"

merged() { printf 'Quality gate PASSED. Branch b/%s merged to %s/main (sha=%s) via autonomous dispatcher (gate_run=ga-t).' "$1" "$2" "$(g -C "$T/wa" rev-parse HEAD)"; }
for id in ps-x1 ps-x3 ps-x4 ps-x5 ps-x6 ps-x9; do merged "$id" whatsapp_automation > "$FIX/comments/$id.txt"; done
merged ps-x8 no_such_rig > "$FIX/comments/ps-x8.txt"
echo '[{"id":"ga-m","status":"open","labels":["gate-status:queued","branch:b/ps-x4-second"],"description":"rig: lexbh"}]' > "$FIX/siblings/ps-x4.json"
: > "$FIX/siblings/ps-x5.fail"
: > "$FIX/comments/ps-x6.fail"

printf '%s\n' ps-x1 ps-x2 ps-x3 ps-x4 ps-x5 ps-x6 ps-x7 ps-x8 ps-x9 \
  | jq -R '{id: ., title: ("task " + .), labels: ["gate:passed"], status: "open", updated_at: "2026-01-01T00:00:00Z", description: "plain fix"}' \
  | jq -s . > "$FIX/list/ps.json"

# ── one sweep of the real Step 1b block ──────────────────────────────────────
cat > "$T/harness.sh" <<HARNESSEOF
STORY_DELIVERY_LIB_ONLY=1 source "$SCRIPT" || exit 90
GC_CITY="$T/city"; LOG_DIR="$T"; LOG="$T/sweep.log"; DELIVERY_LOG="$T/delivery.jsonl"
log()  { echo "\$*"; }
warn() { echo "WARN: \$*"; }
err()  { echo "ERROR: \$*"; }
ALL_STORES="$T/ps $T/wa"
RIG_LIST_JSON='{"rigs":[{"name":"property_scrapers","path":"$T/ps","default_branch":null},{"name":"whatsapp_automation","path":"$T/wa","default_branch":"main"}]}'
DRY_RUN=0; FORCE_STORY_ID=""; TASK_MAX_ACTS_PER_SWEEP=50
source "$T/step1b.sh"
HARNESSEOF
mkdir -p "$T/city"
PATH="$T/bin:$PATH" bash "$T/harness.sh" > "$T/sweep.out" 2>&1
rc=$?
if [ "$rc" = "0" ]; then ok "sweep ran to the end (rc=0)"; else bad "sweep died rc=$rc"; fi

closed() { grep -q "^close	ps	$1	" "$FIX/writes.log" 2>/dev/null; }
expect_closed() { if closed "$1"; then ok "$1 closed — $2"; else bad "$1 NOT closed — $2"; fi; }
expect_open()   { if closed "$1"; then bad "$1 closed — $2"; else ok "$1 stays open — $2"; fi; }

expect_closed ps-x1 "only commit is on another rig's main, named by the gate's merge comment"
expect_open   ps-x2 "no commit anywhere and no merge comment"
expect_open   ps-x3 "merge comment names the rig but the commit never reached its main"
expect_open   ps-x4 "another gate marker for the bead is still open"
expect_open   ps-x5 "sibling-marker query failed (unknown is not 'none')"
expect_open   ps-x6 "comments unreadable (unknown is not 'delivered')"
expect_closed ps-x7 "commit in the bead's own rig (unchanged path)"
expect_open   ps-x8 "merge comment names a rig that is not in the rig list"
expect_open   ps-x9 "the other rig only mentions the id as context"

SHA1=$(g -C "$T/wa" log --format=%H --grep='feat(ps-x1)' -1)
if grep "^close	ps	ps-x1	" "$FIX/writes.log" 2>/dev/null | grep -q "whatsapp_automation.*$SHA1"; then
  ok "close reason names the delivery rig and the commit sha"
else
  bad "close reason of ps-x1 does not name whatsapp_automation + $SHA1"
fi

echo ""
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then sed 's/^/    | /' "$T/sweep.out"; exit 1; fi
exit 0
