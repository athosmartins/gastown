#!/usr/bin/env bash
# story-delivery-task-reconciler-pending-restart-ratelimit.test.sh — ga-kqdrpdz, o limite de custo.
#
## Contents
#   O que prova · Como monta o mundo
#
# Cada reconferência de uma bead delivery:pending-restart custa um `bd comments` + uma sonda
# launchctl/ps/plist (segundos; ~13 s com a máquina a load 110) e ~24 beads podem estar retidas ao
# mesmo tempo. O bloco do Step 1b limita isso:
#   L1  bead retida reconferida há menos de TASK_PR_RECHECK_SECS → NÃO é sondada de novo.
#   L2  com TASK_PR_RECHECK_SECS=0 (ou carimbo velho) → é sondada de novo.
#   L3  no máximo TASK_PR_MAX_RECHECKS beads por sweep; as outras esperam o sweep seguinte, e o
#       carimbo faz o rodízio (quem já foi olhada sai da frente) — nenhuma passa fome.
#   L4  um carimbo ilegível (lixo) vale "nunca reconferida": reconfere (reconferir é inerte).
#   L5  um resultado "liberar" NÃO grava carimbo; DRY_RUN não grava carimbo nenhum.
#
# O mundo: o mesmo do teste story-delivery-task-reconciler-pending-restart.test.sh (bloco REAL do
# Step 1b, bd/gc/log stubados, checkout de runtime git com reflog de datas fixas, helper de sonda
# falso), só que com N beads e um diretório de carimbos (TASK_PR_STATE_DIR) que sobrevive entre
# sweeps do mesmo caso.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"
STORY_DELIVERY_LIB_ONLY=1 source "$DELIVERY" \
  || { echo "FATAL: could not source story-delivery.sh in lib-only mode"; exit 1; }
set +e +o pipefail

export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@local
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@local

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

BLOCK="$(sed -n '/# ── Step 1b: Task\/bug reconciler/,/# ── End Step 1b/p' "$DELIVERY")"
[ -n "$BLOCK" ] || { echo "FAIL: could not extract Step 1b block"; exit 1; }

W="$(mktemp -d)"            # sobrevive entre sweeps
RT="$W/runtime"
git init -q -b main "$RT" >/dev/null 2>&1
( cd "$RT" && echo a > f && git add f \
    && GIT_AUTHOR_DATE="1796000000 +0000" GIT_COMMITTER_DATE="1796000000 +0000" git commit -q -m base \
    && echo b >> f && git add f \
    && GIT_AUTHOR_DATE="1796000100 +0000" GIT_COMMITTER_DATE="1796000100 +0000" git commit -q -m "fix(ga-p1,ga-p2,ga-p3,ga-p4,ga-p5): merge" ) >/dev/null 2>&1
MERGE_SHA="$(git -C "$RT" rev-parse HEAD)"
git init -q -b main "$W/store" >/dev/null 2>&1
( cd "$W/store" && echo x > f && git add f && git commit -q -m "fix(ga-r1): synthetic" ) >/dev/null 2>&1
git -C "$W/store" update-ref refs/remotes/origin/main refs/heads/main >/dev/null 2>&1

HOLD_TEXT="$(printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$MERGE_SHA) — but NOT closing (ga-l7n3v): daemon verification NEEDS_GUARDED_RESTART — x" "" "Refresh detail:" "VERDICT=NEEDS_GUARDED_RESTART" "GUARDED=com.t.a" "GUARDED_OWN=com.t.a" "GUARDED_SYMBOL_CONFIRMED=" "GUARDED_SYMBOL_NOT_COMPUTED=")"
COMMENTS_JSON="$(jq -cn --arg t "$HOLD_TEXT" '[{"author":"gate","created_at":"2026-12-08T10:00:00Z","text":$t}]')"

cat > "$W/helper.sh" <<'H'
#!/usr/bin/env bash
echo "probe" >> "$PROBE_CALLS_FILE"
echo "PROBE_LSTART=com.t.a=$PROBE_EPOCH"
H
export PROBE_CALLS_FILE="$W/probe.calls"
E_STALE=1796000050   # started between BASE and the merge → still pre-merge code → hold
E_FRESH=1796000500

bead_list() {  # bead_list <n> → JSON array of n held beads ga-p1..ga-pn
  local i out="[" sep=""
  for i in $(seq 1 "$1"); do
    out="$out$sep"'{"id":"ga-p'"$i"'","title":"held","status":"open","issue_type":"bug","updated_at":"2020-01-01T00:00:00Z","labels":["gate:passed","delivery:pending-restart"]}'
    sep=","
  done
  printf '%s]' "$out"
}

# sweep <n_beads> — roda o bloco UMA vez contra o estado em $W (carimbos incluídos).
# Variáveis de entrada: SW_EPOCH, SW_DRY, e as TASK_PR_* do ambiente.
sweep() {
  local n="$1" BD_LOG="$W/bd.log"; : > "$BD_LOG"
  local LIST; LIST="$(bead_list "$n")"
  bd() {
    echo "bd $*" >> "$BD_LOG"
    case "$*" in
      *" list "*--json*)     printf '%s' "$LIST" ;;
      *" comments "*--json*) printf '%s' "$COMMENTS_JSON" ;;
      *" show "*--json*)     printf '[{"id":"%s","labels":["gate:passed"]}]' "$(printf '%s' "$*" | sed -n 's/.* show \([^ ]*\) --json.*/\1/p')" ;;
    esac
    return 0
  }
  gc() { :; }
  log() { echo "LOG $*" >> "$W/run.log"; }
  warn() { echo "WARN $*" >> "$W/run.log"; }
  err() { :; }
  get_runbook_field() { case "$2" in runtime_dir) printf '%s\n' "$RT" ;; *) : ;; esac; }
  local GC_CITY="$W/city" DELIVERY_LOG="$W/d.jsonl" FORCE_STORY_ID="" DRY_RUN="${SW_DRY:-0}" ALL_STORES="$W/store"
  local RIG_LIST_JSON="{\"rigs\":[{\"name\":\"whatsapp_automation\",\"path\":\"$W/store\",\"default_branch\":\"main\"}]}"
  local REFRESH_HELPER="$W/helper.sh"
  export PROBE_EPOCH="${SW_EPOCH:-$E_STALE}"
  : > "$PROBE_CALLS_FILE"; : > "$W/run.log"
  local TASK_COUNT=0
  ( set -o pipefail; eval "$BLOCK" ) > "$W/out.txt" 2>&1
  PROBES="$(grep -c '^probe' "$PROBE_CALLS_FILE" 2>/dev/null || true)"; PROBES="${PROBES:-0}"
  LAST_BD="$(cat "$BD_LOG")"
  unset -f bd gc log warn err get_runbook_field
}

export TASK_PR_STATE_DIR="$W/stamps"
unset TASK_PR_RECHECK_SECS TASK_PR_MAX_RECHECKS

# L1/L2: a bead held and re-checked is not probed again inside the window
rm -rf "$TASK_PR_STATE_DIR"
sweep 1
[ "$PROBES" = "1" ] && ok "L1 first sweep probes the held bead once" || nok "L1 first sweep probes=$PROBES" "$(cat "$W/run.log")"
ls "$TASK_PR_STATE_DIR"/*__ga-p1 >/dev/null 2>&1 && ok "L1 a stamp was written for the held bead" || nok "L1 no stamp written" "$(ls -la "$TASK_PR_STATE_DIR" 2>&1)"
sweep 1
[ "$PROBES" = "0" ] && ok "L1 second sweep inside the window does NOT probe again" || nok "L1 second sweep probed again (probes=$PROBES)"
grep -q "re-checked .*s ago and held" "$W/run.log" && ok "L1 the skip says why" || nok "L1 skip is silent" "$(cat "$W/run.log")"
TASK_PR_RECHECK_SECS=0 sweep 1
[ "$PROBES" = "1" ] && ok "L2 with a zero window the bead is probed again" || nok "L2 zero window still skipped (probes=$PROBES)"

# L3: cap per sweep + round-robin through the stamps
rm -rf "$TASK_PR_STATE_DIR"
TASK_PR_MAX_RECHECKS=2 sweep 5
[ "$PROBES" = "2" ] && ok "L3 sweep 1 of 5 held beads with cap 2 → exactly 2 probes" || nok "L3 sweep 1 probes=$PROBES" "$(cat "$W/run.log")"
TASK_PR_MAX_RECHECKS=2 sweep 5
[ "$PROBES" = "2" ] && ok "L3 sweep 2 probes the NEXT two (the first two are inside the window)" || nok "L3 sweep 2 probes=$PROBES"
TASK_PR_MAX_RECHECKS=2 sweep 5
[ "$PROBES" = "1" ] && ok "L3 sweep 3 reaches the fifth bead — nobody starves" || nok "L3 sweep 3 probes=$PROBES"
[ "$(ls "$TASK_PR_STATE_DIR" | wc -l | tr -d ' ')" = "5" ] && ok "L3 all five beads now have a stamp" || nok "L3 stamps: $(ls "$TASK_PR_STATE_DIR")"

# L4: a garbage stamp means 'never re-checked'
rm -rf "$TASK_PR_STATE_DIR"; mkdir -p "$TASK_PR_STATE_DIR"
echo "not-a-number" > "$TASK_PR_STATE_DIR/$(basename "$W/store")__ga-p1"
sweep 1
[ "$PROBES" = "1" ] && ok "L4 garbage stamp → probed (a stamp is a rate limit, never a reason to skip a check)" || nok "L4 garbage stamp skipped the probe (probes=$PROBES)"

# L5: a release writes no stamp; DRY_RUN writes none at all
rm -rf "$TASK_PR_STATE_DIR"
SW_EPOCH=$E_FRESH sweep 1
[ ! -e "$TASK_PR_STATE_DIR/$(basename "$W/store")__ga-p1" ] && ok "L5 a released bead leaves no stamp" || nok "L5 stamp written for a released bead"
rm -rf "$TASK_PR_STATE_DIR"
SW_DRY=1 sweep 1
[ ! -d "$TASK_PR_STATE_DIR" ] || [ -z "$(ls "$TASK_PR_STATE_DIR" 2>/dev/null)" ] && ok "L5 DRY_RUN writes no stamp" || nok "L5 DRY_RUN wrote a stamp" "$(ls "$TASK_PR_STATE_DIR")"

rm -rf "$W"
echo ""
echo "story-delivery-task-reconciler-pending-restart-ratelimit.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
