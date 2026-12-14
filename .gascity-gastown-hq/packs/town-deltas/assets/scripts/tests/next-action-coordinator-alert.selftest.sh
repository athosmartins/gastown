#!/usr/bin/env bash
# next-action-coordinator-alert.selftest.sh (ga-njj5zk)
#
# Runs the REAL next-action-coordinator-alert.sh (not a reimplementation)
# against two disposable fake "stores" with fixture bd list/show JSON, and
# bd/gc/notify swapped for fakes via the script's own BD_BIN/GC_BIN/
# NOTIFY_BIN env-var seams. Exit 0 iff every assertion holds.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SELF_DIR/../next-action-coordinator-alert.sh"
FAKE_BD="$SELF_DIR/next-action-coordinator-alert.fake-bd"
FAKE_GC="$SELF_DIR/next-action-coordinator-alert.fake-gc"
FAKE_NOTIFY="$SELF_DIR/next-action-coordinator-alert.fake-notify"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STORE1="$WORK/store1"
STORE2="$WORK/store2"
NOTIFY_LOG="$WORK/notify.log"
BD_LOG="$WORK/bd.log"
MAIL_LOG="$WORK/mail.log"
MAIL_BODY_LOG="$WORK/mail-body.log"
: > "$NOTIFY_LOG"; : > "$BD_LOG"; : > "$MAIL_LOG"; : > "$MAIL_BODY_LOG"

echo "── 1. syntax ──"
if bash -n "$SCRIPT"; then ok "next-action-coordinator-alert.sh passes bash -n"; else bad "bash -n FAILED"; exit 1; fi

echo "── setup: two fake stores with fixture bd list/show JSON ──"
mkdir -p "$STORE1" "$STORE2"

# store1 (one combined list, matching the real script's single
# --status open,in_progress call): ga-alertx (next-action:mayor, HAS a
# Pergunta comment), ga-alerty (next-action:deacon, comments exist but NONE
# start with "Pergunta:" -- exercises the fallback string, not the "show
# failed entirely" path), ga-noalrt (next-action:athos — must NOT alert,
# wrong target entirely), ga-otherz (no next-action label at all — must
# NOT alert).
cat > "$STORE1/list-open,in_progress.json" <<'EOF'
[
  {"id": "ga-alertx", "labels": ["ctx:ready", "next-action:mayor"]},
  {"id": "ga-alerty", "labels": ["ctx:ready", "next-action:deacon"]},
  {"id": "ga-noalrt", "labels": ["ctx:ready", "next-action:athos"]},
  {"id": "ga-otherz", "labels": ["area:infra"]}
]
EOF
cat > "$STORE1/show-ga-alertx.json" <<'EOF'
[{"id": "ga-alertx", "comments": [
  {"text": "Progresso: investigando.", "created_at": "2026-08-21T10:00:00Z"},
  {"text": "Pergunta: sigo com o plano A ou paro aqui pro Mayor decidir?", "created_at": "2026-08-21T10:05:00Z"}
]}]
EOF
cat > "$STORE1/show-ga-alerty.json" <<'EOF'
[{"id": "ga-alerty", "comments": [
  {"text": "Progresso: só um comentário de status, nenhuma pergunta aqui.", "created_at": "2026-08-21T11:00:00Z"}
]}]
EOF
# Deliberately NO show-ga-noalrt.json / show-ga-otherz.json: neither bead
# should ever reach latest_pergunta() at all, since both are filtered out
# before that call -- if the script ever called bd show for them, fake-bd's
# missing-fixture path (exit 1) would surface as a harmless empty question,
# masking a real over-broad-matching bug. Section 4 below asserts BD_LOG
# only ever names the 3 real targets, which is what actually catches this.

# store2: ga-alertw (next-action:mayor). Its show-*.json is deliberately
# ABSENT -- exercises "bd show failed entirely" (fake-bd exits 1, not just
# "no Pergunta comment"), proving latest_pergunta's own failure path
# degrades to the same visible fallback string rather than crashing the
# whole sweep under set -e.
cat > "$STORE2/list-open,in_progress.json" <<'EOF'
[
  {"id": "ga-alertw", "labels": ["next-action:mayor"]}
]
EOF

run_guard() {
    env -i \
        PATH="/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin" \
        HOME="$HOME" \
        GC_CITY_PATH="$STORE1" \
        NEXT_ACTION_ALERT_STORES="$STORE1 $STORE2" \
        NEXT_ACTION_ALERT_SEEN_FILE="$WORK/seen.json" \
        NEXT_ACTION_ALERT_TRIAGEM=0 \
        ${TEST_COOLDOWN_S:+NEXT_ACTION_ALERT_COOLDOWN_S="$TEST_COOLDOWN_S"} \
        GC_PACK_STATE_DIR="$WORK/state" \
        BD_BIN="$FAKE_BD" \
        GC_BIN="$FAKE_GC" \
        NOTIFY_BIN="$FAKE_NOTIFY" \
        NOTIFY_LOG="$NOTIFY_LOG" \
        BD_LOG="$BD_LOG" \
        MAIL_LOG="$MAIL_LOG" \
        MAIL_BODY_LOG="$MAIL_BODY_LOG" \
        bash "$SCRIPT"
}

echo "── 2. functional: first run alerts exactly the 3 real next-action:mayor|deacon beads across both stores ──"
run_guard >/dev/null

MAIL_COUNT1=$(wc -l < "$MAIL_LOG" | tr -d ' ')
if [ "$MAIL_COUNT1" = "3" ]; then ok "exactly 3 mail sends (ga-alertx, ga-alerty, ga-alertw)"; else bad "expected 3 mail sends, got $MAIL_COUNT1"; fi

if grep -q "^MAIL mayor|||Decisão pendente: ga-alertx" "$MAIL_LOG"; then ok "ga-alertx alerted to mayor"; else bad "ga-alertx NOT alerted to mayor"; fi
if grep -q "^MAIL deacon|||Decisão pendente: ga-alerty" "$MAIL_LOG"; then ok "ga-alerty alerted to deacon"; else bad "ga-alerty NOT alerted to deacon"; fi
if grep -q "^MAIL mayor|||Decisão pendente: ga-alertw" "$MAIL_LOG"; then ok "ga-alertw (store2) alerted to mayor -- multi-store loop works"; else bad "ga-alertw NOT alerted -- multi-store loop broken"; fi
if grep -q "ga-noalrt" "$MAIL_LOG"; then bad "ga-noalrt (next-action:athos) was alerted -- wrong-target leak"; else ok "ga-noalrt (next-action:athos) correctly never alerted"; fi
if grep -q "ga-otherz" "$MAIL_LOG"; then bad "ga-otherz (no next-action label) was alerted"; else ok "ga-otherz (no next-action label) correctly never alerted"; fi

echo "── 3. functional: mail body carries the real Pergunta text when present, an explicit fallback when absent (never silence) ──"
if grep -q "sigo com o plano A ou paro aqui pro Mayor decidir" "$MAIL_BODY_LOG"; then ok "ga-alertx's mail body contains the actual Pergunta comment"; else bad "ga-alertx's real Pergunta text missing from mail body"; fi
FALLBACK_COUNT=$(grep -c "nenhum comentário 'Pergunta:' encontrado" "$MAIL_BODY_LOG" || true)
if [ "$FALLBACK_COUNT" = "2" ]; then ok "fallback string appears exactly twice (ga-alerty: no Pergunta comment; ga-alertw: bd show fails entirely)"; else bad "expected fallback string exactly twice, got $FALLBACK_COUNT"; fi

echo "── 4. functional: notify fires once per alerted bead, bd comment posted only to the 3 real targets ──"
NOTIFY_COUNT1=$(wc -l < "$NOTIFY_LOG" | tr -d ' ')
if [ "$NOTIFY_COUNT1" = "3" ]; then ok "exactly 3 notify calls"; else bad "expected 3 notify calls, got $NOTIFY_COUNT1"; fi
BD_COUNT1=$(wc -l < "$BD_LOG" | tr -d ' ')
if [ "$BD_COUNT1" = "3" ]; then ok "exactly 3 bd comment calls"; else bad "expected 3 bd comment calls, got $BD_COUNT1"; fi
if grep -q "ga-noalrt\|ga-otherz" "$BD_LOG"; then bad "bd comment posted to a bead that should never have been touched"; else ok "no bd comment posted to ga-noalrt/ga-otherz"; fi

echo "── 5. functional: dedup -- immediate re-run within the cooldown window adds ZERO new mail/notify/bd-comment ──"
run_guard >/dev/null
MAIL_COUNT2=$(wc -l < "$MAIL_LOG" | tr -d ' ')
NOTIFY_COUNT2=$(wc -l < "$NOTIFY_LOG" | tr -d ' ')
BD_COUNT2=$(wc -l < "$BD_LOG" | tr -d ' ')
if [ "$MAIL_COUNT2" = "$MAIL_COUNT1" ]; then ok "second run within cooldown added zero new mail ($MAIL_COUNT2 total)"; else bad "second run re-mailed (got $MAIL_COUNT2, expected $MAIL_COUNT1) -- dedup ledger not honored"; fi
if [ "$NOTIFY_COUNT2" = "$NOTIFY_COUNT1" ]; then ok "second run within cooldown added zero new notifies"; else bad "second run re-notified"; fi
if [ "$BD_COUNT2" = "$BD_COUNT1" ]; then ok "second run within cooldown added zero new bd comments"; else bad "second run added new bd comments -- will spam the bead once per order tick"; fi

mail_count() { wc -l < "$MAIL_LOG" | tr -d ' '; }
age_ledger() { jq 'with_entries(.value = 1)' "$WORK/seen.json" > "$WORK/seen.aged" && mv "$WORK/seen.aged" "$WORK/seen.json"; }

echo "── 6. one alert per bead (ga-ow5rrme): long after the first alert, the default config does NOT alert the bead again ──"
age_ledger
run_guard >/dev/null
MAIL_COUNT3=$(mail_count)
if [ "$MAIL_COUNT3" = "$MAIL_COUNT2" ]; then ok "ledger aged to 1970: still zero new mail (one per bead, not every N hours)"; else bad "re-alerted $((MAIL_COUNT3 - MAIL_COUNT2)) bead(s) long after the first alert -- the 'Decisão pendente' flood is back"; fi
if grep -q "Re-alerta a cada" "$MAIL_BODY_LOG"; then bad "a mail body promises a re-alert the default config never sends"; else ok "no mail body promises a re-alert"; fi

echo "── 7. opt-in: NEXT_ACTION_ALERT_COOLDOWN_S>0 re-alerts what is past the window and the body says the cadence; garbage = quiet ──"
TEST_COOLDOWN_S=3600 run_guard >/dev/null
MAIL_COUNT4=$(mail_count)
if [ "$MAIL_COUNT4" = "$((MAIL_COUNT3 + 3))" ]; then ok "all 3 re-alerted with COOLDOWN=3600 over an aged ledger"; else bad "expected 3 re-alerts with COOLDOWN=3600, got $((MAIL_COUNT4 - MAIL_COUNT3))"; fi
if grep -q "Re-alerta a cada 1h" "$MAIL_BODY_LOG"; then ok "the re-fire mail body states its cadence (1h)"; else bad "the re-fire mail body does not state its cadence"; fi
GARBAGE_ERR=$(TEST_COOLDOWN_S=abc run_guard 2>&1 >/dev/null)
if [ "$(mail_count)" = "$MAIL_COUNT4" ] && [ -z "$GARBAGE_ERR" ]; then ok "a garbage cooldown means quiet: no storm, no stderr noise every tick"; else bad "a garbage cooldown re-alerted or made noise: $GARBAGE_ERR"; fi

echo "── 8. an episode ends when the label goes: the ledger forgets that bead, and a NEW question on it alerts again ──"
cp "$STORE1/list-open,in_progress.json" "$WORK/store1-list.full"
jq '[.[] | select(.id != "ga-alertx")]' "$WORK/store1-list.full" > "$STORE1/list-open,in_progress.json"
BEFORE=$(mail_count)
run_guard >/dev/null
if [ "$(mail_count)" = "$BEFORE" ]; then ok "no mail while ga-alertx has no label"; else bad "mailed with ga-alertx unlabelled"; fi
if jq -e 'keys | map(select(endswith("|ga-alertx|mayor"))) | length == 0' "$WORK/seen.json" >/dev/null; then ok "ledger forgot ga-alertx (label gone)"; else bad "ledger still holds ga-alertx after its label went"; fi
if jq -e 'keys | map(select(endswith("|ga-alerty|deacon") or endswith("|ga-alertw|mayor"))) | length == 2' "$WORK/seen.json" >/dev/null; then ok "ledger kept the beads that still carry the label"; else bad "ledger lost a bead that still has its label"; fi
cp "$WORK/store1-list.full" "$STORE1/list-open,in_progress.json"
run_guard >/dev/null
if [ "$(mail_count)" = "$((BEFORE + 1))" ] && tail -n1 "$MAIL_LOG" | grep -q "ga-alertx"; then ok "label back = new episode: exactly one new alert, for ga-alertx"; else bad "a new question on ga-alertx did not alert exactly once"; fi

echo "── 9. a store that cannot be READ is not an empty store: its ledger stays and nothing storms when it comes back ──"
BEFORE=$(mail_count)
: > "$STORE2/list-fail"
run_guard >/dev/null
if jq -e 'keys | map(select(endswith("|ga-alertw|mayor"))) | length == 1' "$WORK/seen.json" >/dev/null; then ok "unreadable store2: ga-alertw stays in the ledger"; else bad "an unreadable store2 wiped ga-alertw from the ledger (error treated as empty)"; fi
rm -f "$STORE2/list-fail"
cp "$STORE2/list-open,in_progress.json" "$WORK/store2-list.full"
printf 'not json' > "$STORE2/list-open,in_progress.json"   # the list ANSWERS but the label filter cannot read it
run_guard >/dev/null
if jq -e 'keys | map(select(endswith("|ga-alertw|mayor"))) | length == 1' "$WORK/seen.json" >/dev/null; then ok "an answer jq cannot read: ga-alertw stays in the ledger"; else bad "an unparseable list wiped ga-alertw from the ledger"; fi
cp "$WORK/store2-list.full" "$STORE2/list-open,in_progress.json"
run_guard >/dev/null
if [ "$(mail_count)" = "$BEFORE" ]; then ok "store2 readable again: ga-alertw not re-alerted"; else bad "store2 came back and ga-alertw alerted again"; fi

echo "── 10. a list that ANSWERS but has no bead at all ('[]' rc 0, which a Dolt hiccup may give) says nothing about the label: the ledger stays ──"
printf '[]' > "$STORE2/list-open,in_progress.json"
run_guard >/dev/null
if jq -e 'keys | map(select(endswith("|ga-alertw|mayor"))) | length == 1' "$WORK/seen.json" >/dev/null; then ok "an empty list: ga-alertw stays in the ledger"; else bad "an empty list wiped ga-alertw from the ledger (empty read as 'no label anywhere')"; fi
cp "$WORK/store2-list.full" "$STORE2/list-open,in_progress.json"
run_guard >/dev/null
if [ "$(mail_count)" = "$BEFORE" ]; then ok "store2 back with its beads: ga-alertw not re-alerted"; else bad "store2 came back after an empty list and ga-alertw alerted again"; fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
