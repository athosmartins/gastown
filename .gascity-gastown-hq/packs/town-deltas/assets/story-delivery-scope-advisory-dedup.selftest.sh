#!/usr/bin/env bash
# story-delivery-scope-advisory-dedup.selftest.sh — ga-slef4d6.
#
# BUG: the "Gate scope advisory" backstop of the Step 1b task reconciler in
# story-delivery.sh posted its bead comment on EVERY sweep for as long as the
# bead stayed open: 498 identical comments (~650 KB) piled up on ps-7zq7. The
# advisory is informational, so "once per (bead, finding)" is the whole contract.
#
# This runs the REAL Step 1b block (cut out of the script) three sweeps in a row
# over the SAME state, against real git repos and a STATEFUL fake `bd` (comments,
# labels and metadata persist between sweeps, like the real store): no live Dolt,
# gc or launchd. It must FAIL on the code before the fix (3 comments, expected 1).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${STORY_DELIVERY_UNDER_TEST:-$SELF_DIR/story-delivery.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
FAILED=""
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); FAILED="${FAILED}  ✗ $*"$'\n'; }

T=$(mktemp -d "${TMPDIR:-/tmp}/sd-adv-dedup.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
export FIX="$T/fix"
mkdir -p "$T/bin" "$FIX/list" "$FIX/comments"

sed -n '/^TASK_COUNT=0$/,/^# ── End Step 1b/p' "$SCRIPT" > "$T/step1b.sh"
[ -s "$T/step1b.sh" ] || { echo "FATAL: could not cut Step 1b out of $SCRIPT"; exit 1; }

# ── stateful fake bd / gc ────────────────────────────────────────────────────
cat > "$T/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
store=""
if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
sname=$(basename "$store")
cmd="${1:-}"; shift || true
LIST="$FIX/list/$sname.json"
cfile() { echo "$FIX/comments/$1.json"; }
# rewrite the bead list in place with a jq filter on one bead id
mutate() { local id="$1" f="$2"; shift 2; local tmp="$LIST.tmp"
  jq --arg id "$id" "$@" "map(if .id == \$id then ($f) else . end)" "$LIST" > "$tmp" && mv "$tmp" "$LIST"; }
case "$cmd" in
  list)
    case " $* " in
      *" --label source-bead:"*) echo '[]' ;;
      *) cat "$LIST" 2>/dev/null || echo '[]' ;;
    esac ;;
  show)
    id="$1"
    [ -e "$FIX/comments/$id.fail" ] && exit 1
    c=$(cat "$(cfile "$id")" 2>/dev/null || echo '[]')
    jq --arg id "$id" --argjson c "$c" '[ .[] | select(.id == $id) | . + {comments: $c} ]' "$LIST" ;;
  comments)
    id="$1"; shift
    [ -e "$FIX/comments/$id.fail" ] && exit 1
    c=$(cat "$(cfile "$id")" 2>/dev/null || echo '[]')
    case " $* " in
      *" --json "*) printf '%s\n' "$c" ;;
      *) printf '%s' "$c" | jq -r '.[].text' ;;
    esac ;;
  comment)
    id="$1"; txt="$2"
    c=$(cat "$(cfile "$id")" 2>/dev/null || echo '[]')
    printf '%s' "$c" | jq --arg t "$txt" '. + [{text: $t}]' > "$(cfile "$id").tmp" && mv "$(cfile "$id").tmp" "$(cfile "$id")"
    printf 'comment\t%s\t%s\n' "$sname" "$id" >> "$FIX/writes.log" ;;
  label)
    sub="$1"; id="$2"; l="$3"
    case "$sub" in
      add)    mutate "$id" '.labels = ((.labels // []) + [$l] | unique)' --arg l "$l" ;;
      remove) mutate "$id" '.labels = ((.labels // []) - [$l])' --arg l "$l" ;;
    esac
    printf 'label\t%s\t%s\t%s\n' "$sname" "$id" "$sub $l" >> "$FIX/writes.log" ;;
  update)
    id="$1"; shift
    while [ $# -gt 0 ]; do
      case "$1" in
        --set-metadata) k="${2%%=*}"; v="${2#*=}"; mutate "$id" '.metadata = ((.metadata // {}) + {($k): $v})' --arg k "$k" --arg v "$v"; shift 2 ;;
        *) shift ;;
      esac
    done ;;
  close)    printf 'close\t%s\t%s\n' "$sname" "$1" >> "$FIX/writes.log" ;;
  sql)      echo '[]' ;;
  *)        exit 0 ;;
esac
BDEOF
cat > "$T/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
exit 0
GCEOF
chmod +x "$T/bin/bd" "$T/bin/gc"

# ── one rig; no commit mentions any bead, so none of them can be closed ──────
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
g init -q --bare "$T/ps.origin.git" && g clone -q "$T/ps.origin.git" "$T/ps" 2>/dev/null \
  && g -C "$T/ps" checkout -q -B main && g -C "$T/ps" commit -q --allow-empty -m "init" \
  && g -C "$T/ps" push -q origin main || { echo "FATAL: fixture repo ps"; exit 1; }

# A numbered list under a header the guard cannot classify: >=3 items, so the
# guard RELEASES the bead with an `escopo-multiplo:possivel` advisory (rc=1).
body_a() { printf 'ALGUMA SECAO SEM NOME RECONHECIVEL:\n1. item um\n2. item dois\n3. item tres\n'; }
body_b() { printf 'OUTRA SECAO SEM NOME RECONHECIVEL:\n1. outro um\n2. outro dois\n3. outro tres\n4. outro quatro\n'; }

mkbead() {  # <id> <description>
  jq -n --arg id "$1" --arg d "$2" '{id: $id, title: ("task " + $id), labels: ["gate:passed"], status: "open",
    updated_at: "2026-01-01T00:00:00Z", description: $d, metadata: {}}'
}
{ mkbead ps-adv1 "$(body_a)"; mkbead ps-adv2 "$(body_a)"; mkbead ps-adv3 "$(body_a)"; mkbead ps-plain "plain fix"; } | jq -s . > "$FIX/list/ps.json"
: > "$FIX/comments/ps-adv3.fail"   # its comments cannot be read at all

# ── one sweep of the real Step 1b block ──────────────────────────────────────
cat > "$T/harness.sh" <<HARNESSEOF
STORY_DELIVERY_LIB_ONLY=1 source "$SCRIPT" || exit 90
GC_CITY="$T/city"; LOG_DIR="$T"; LOG="$T/sweep.log"; DELIVERY_LOG="$T/delivery.jsonl"
log()  { echo "\$*"; }
warn() { echo "WARN: \$*"; }
err()  { echo "ERROR: \$*"; }
ALL_STORES="$T/ps"
RIG_LIST_JSON='{"rigs":[{"name":"property_scrapers","path":"$T/ps","default_branch":null}]}'
DRY_RUN=0; FORCE_STORY_ID=""; TASK_MAX_ACTS_PER_SWEEP=50
source "$T/step1b.sh"
HARNESSEOF
mkdir -p "$T/city"
sweep() { PATH="$T/bin:$PATH" bash "$T/harness.sh" >> "$T/sweep.out" 2>&1; }

adv_count() { # <bead> — how many "Gate scope advisory" comments the bead carries
  jq '[.[] | select(.text | test("Gate scope advisory"))] | length' "$FIX/comments/$1.json" 2>/dev/null || echo 0
}
is_open() { ! grep -q "^close	ps	$1\$" "$FIX/writes.log" 2>/dev/null; }

echo "── 1. same state, three sweeps ──"
for _ in 1 2 3; do sweep; rc=$?; [ "$rc" = "0" ] || bad "sweep died rc=$rc"; done
n=$(adv_count ps-adv1)
if [ "$n" = "1" ]; then ok "ps-adv1: 1 advisory comment after 3 sweeps"; else bad "ps-adv1: $n advisory comments after 3 sweeps (expected 1)"; fi
if is_open ps-adv1; then ok "ps-adv1 stayed open (the scenario is the stuck-open one)"; else bad "ps-adv1 got closed — the fixture no longer reproduces the stuck-open case"; fi
if jq -e 'any(.[]; .id == "ps-adv1" and (.labels | index("scope:advisory")))' "$FIX/list/ps.json" >/dev/null; then
  ok "ps-adv1 carries scope:advisory"; else bad "ps-adv1 lost scope:advisory"; fi
n=$(adv_count ps-adv2)
if [ "$n" = "1" ]; then ok "ps-adv2 (same finding text, other bead): its own single comment"; else bad "ps-adv2: $n advisory comments (expected 1)"; fi
n=$(adv_count ps-plain)
if [ "$n" = "0" ]; then ok "ps-plain (no finding): no advisory comment"; else bad "ps-plain: $n advisory comments (expected 0)"; fi

echo "── 2. comments unreadable: unknown is not 'not posted yet' ──"
n=$(adv_count ps-adv3)
if [ "$n" = "0" ]; then ok "ps-adv3: nothing posted while its comments cannot be read"; else bad "ps-adv3: $n advisory comments posted blind (expected 0)"; fi

echo "── 3. a NEW finding on the same bead is posted once ──"
jq --arg d "$(body_b)" 'map(if .id == "ps-adv1" then .description = $d else . end)' "$FIX/list/ps.json" > "$FIX/list/ps.tmp" && mv "$FIX/list/ps.tmp" "$FIX/list/ps.json"
for _ in 1 2 3; do sweep; done
n=$(adv_count ps-adv1)
if [ "$n" = "2" ]; then ok "ps-adv1: the changed finding got exactly one more comment (total 2)"; else bad "ps-adv1: $n advisory comments after the finding changed (expected 2)"; fi

echo ""
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then
  sed 's/^/    | /' "$T/sweep.out" | tail -20
  # last, so a caller that keeps only the tail of the output still sees WHICH assertions failed
  printf 'FAILED ASSERTIONS:\n%s' "$FAILED"
  exit 1
fi
exit 0
