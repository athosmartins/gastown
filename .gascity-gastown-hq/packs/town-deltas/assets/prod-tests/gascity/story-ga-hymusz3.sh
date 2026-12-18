#!/usr/bin/env bash
# prod-tests/gascity/story-ga-hymusz3.sh — prod test da ga-hymusz3 (fatia 1): o teste do Kimi pode rodar no mini 16, sem o Hetzner.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS, não numa cópia): (1) os dois templates novos (kimi-worker-remote-mini16 e kimi-worker-wa-remote-mini16) existem, com teto 1 e prompt; (2) o instalador do 16 (`plan`, que
#   NÃO conecta a ninguém) traz o perfil model_profiles.kimi-worker (cofre `kimi-code-plan`, prefixo sk-kimi-, só nomes — nunca a chave) e os rigs kimi-worker→gascity / kimi-worker-wa→whatsapp_automation, e o dry-run do
#   provider para `kimi-worker-remote-mini16-1` cai no host mini16, no worktree do rig certo, com o perfil Kimi e a chave «não lida no dry-run»; (3) o Pilot escolhe os templates -mini16 e a bandeira do nó do 16 SÓ com
#   .gc/kimi-host-mini16.on, e sem ela segue no Hetzner de sempre; (4) o gate-done-remote.py trata os dois aliases como Kimi do nó privado (rota kimi-lane, refs do nó, rig certo); (5) a doutrina E12 cobre os dois prompts.
# O QUE NÃO VERIFICA — e não diz que verifica: que a chave do cofre existe e vale (o dry-run não a lê de propósito), que o 16 abre a sessão Kimi, nem a medição da fatia 2 (10 beads lane:kimi, 3 números,
#   relatório ao Athos até 30/12). A virada viva (instalar o bloco no 16, ligar .gc/kimi-host-mini16.on e .gc/kimi-lane.on) é decisão do Mayor, fora desta entrega: este teste NÃO a liga nem exige que esteja ligada.
# POR QUE É SEGURO RODAR: não conecta a ssh, não lê o cofre, não abre sessão e não grava na cidade viva: o `plan` roda com GC_CITY_PATH numa pasta temporária (a única escrita) e o resto só lê.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-hymusz3). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
ASSETS="$CITY/packs/town-deltas/assets"
TMPS=()
cleanup() { local d; for d in "${TMPS[@]+"${TMPS[@]}"}"; do [[ -n "$d" && -d "$d" ]] && { find "$d" -mindepth 1 -delete 2>/dev/null; rmdir "$d" 2>/dev/null; }; done; }
trap cleanup EXIT
log()  { echo "[prod-test:gascity ga-hymusz3] $*"; }
fail() { echo "[prod-test:gascity ga-hymusz3] FAIL: $*" >&2; exit 1; }

# ── (1) os dois templates: agent.toml com teto 1 e o prompt ───────────────────────────────────────────────────
# vazio (arquivo ausente) → FAIL; falhou/ilegível (grep sem casar) → FAIL
for t in kimi-worker-remote-mini16 kimi-worker-wa-remote-mini16; do
  for f in agent.toml prompt.template.md; do
    [[ -s "$CITY/agents/$t/$f" ]] || fail "agents/$t/$f ausente ou vazio — o Pilot não abre o template"
  done
  grep -q '^max_active_sessions *= *1$' "$CITY/agents/$t/agent.toml" || fail "agents/$t/agent.toml sem max_active_sessions = 1 (a vaga Kimi é UMA)"
  grep -q '^min_active_sessions *= *0$' "$CITY/agents/$t/agent.toml" || fail "agents/$t/agent.toml sem min_active_sessions = 0 (o template não pode nascer ligado)"
  grep -q 'gate-done' "$CITY/agents/$t/prompt.template.md" || fail "o prompt de $t não fala do gate-done"
done
log "os templates kimi-worker-remote-mini16 e kimi-worker-wa-remote-mini16 existem (teto 1, min 0, prompt) ✓"

# ── (2) o instalador (plan) e o dry-run do provider ──────────────────────────────────────────────────────────────
INST="$CITY/scripts/mini16-install.py"
[[ -f "$INST" ]] || fail "$INST ausente"
T="$(mktemp -d "${TMPDIR:-/tmp}/ga-hymusz3-prod.XXXXXX")" || fail "sem pasta temporária"
TMPS+=("$T")
PLAN_OUT="$(GC_CITY_PATH="$T" timeout 180 python3 -I "$INST" plan 2>&1)" || fail "mini16-install.py plan falhou:
$PLAN_OUT"
printf '%s\n' "$PLAN_OUT" | grep -q 'PROBLEMA' && fail "o plan acusou PROBLEMA:
$PLAN_OUT"
for n in kimi-worker-remote-mini16-1 kimi-worker-wa-remote-mini16-1; do
  printf '%s\n' "$PLAN_OUT" | grep -q "^dry-run $n: tipo real · would_refuse None" || fail "o plan não validou o dry-run de $n:
$PLAN_OUT"
done
printf '%s\n' "$PLAN_OUT" | grep -q 'gascity/wt/kimi-worker-remote-mini16-1' || fail "o worktree do Kimi GA não caiu no rig gascity"
printf '%s\n' "$PLAN_OUT" | grep -q 'whatsapp_automation/wt/kimi-worker-wa-remote-mini16-1' || fail "o worktree do Kimi WA não caiu no rig whatsapp_automation"
# o bloco que o install gravaria: perfil só com nomes, e nada que pareça chave
PLAN_CFG="$T/.gc/runtime/mini16-install/session-ssh-plan.json"
[[ -s "$PLAN_CFG" ]] || fail "o plan não gravou $PLAN_CFG"
python3 -I - "$PLAN_CFG" <<'PY' || fail "o bloco do 16 não traz o perfil Kimi esperado"
import json, re, sys
raw = open(sys.argv[1], encoding="utf-8").read()
blk = json.loads(raw)["hosts"]["mini16"]
p = blk["model_profiles"]["kimi-worker"]
assert p["secret"] == "kimi-code-plan" and p["key_prefix"] == "sk-kimi-", p
assert p["base_url"].startswith("https://") and p["model"] and p["small_model"], p
assert blk["worktree_rigs"]["kimi-worker"] == "gascity" and blk["worktree_rigs"]["kimi-worker-wa"] == "whatsapp_automation", blk["worktree_rigs"]
assert not re.search(r"sk-[A-Za-z0-9]{8,}", raw), "o bloco carrega algo com cara de chave"
PY
# o dry-run do provider, direto: host mini16, perfil Kimi, chave NÃO lida
DRY="$(printf '%s' '{"command":"claude --model sonnet --settings /Users/athos/gt-remote/bundle/city/settings.json","work_dir":"/x","env":{"GC_ALIAS":"kimi-worker-remote-mini16-1","GC_AGENT":"kimi-worker-remote-mini16-1","GC_SESSION_NAME":"kimi-worker-remote-mini16-1","GC_TEMPLATE":"kimi-worker-remote-mini16"}}' \
  | GC_SSH_CONFIG="$PLAN_CFG" GC_EXEC_STATE_DIR="$T/state" GC_SSH_HOST=mini16 timeout 60 python3 -I "$CITY/scripts/gc-session-ssh" --dry-run start kimi-worker-remote-mini16-1 2>&1)" || fail "dry-run do provider falhou: $DRY"
python3 -I - "$DRY" <<'PY' || fail "o dry-run do provider não deu host mini16 + perfil Kimi"
import json, sys
r = json.loads(sys.argv[1])
assert r["host"] == "mini16", r["host"]
assert r["model_profile"]["key"] == "não lida no dry-run", r["model_profile"]
assert r["model_profile"]["model"], r["model_profile"]
assert r["work_dir"].endswith("/gascity/wt/kimi-worker-remote-mini16-1"), r["work_dir"]
PY
log "plan + dry-run: o host é o mini16, o worktree é do rig certo, o perfil Kimi vem do bloco e a chave não é lida ✓"

# ── (3) o Pilot: a bandeira kimi-host-mini16.on escolhe o host ─────────────────────────────────────────────────────
PIL="$ASSETS/pilot-dispatcher.sh"
BLK="$(awk '/^PILOT_KIMI_HOST_FLAG=/{f=1} f{print} f&&/^PILOT_KIMI_ROUTE=/{exit}' "$PIL")"
[[ -n "$BLK" ]] || fail "o bloco PILOT_KIMI_HOST_FLAG não está no Pilot implantado"
mkdir -p "$T/city/.gc" || fail "sem pasta temporária da cidade"
sel() { ( set -euo pipefail; GC_CITY="$T/city"; unset PILOT_KIMI_NODE_FLAG PILOT_KIMI_HOST_FLAG; eval "$BLK"; printf '%s|%s|%s' "$PILOT_KIMI_TEMPLATE" "$PILOT_KIMI_WA_TEMPLATE" "$PILOT_KIMI_NODE_FLAG" ) 2>&1 | tail -1; }
r="$(sel)"
[[ "$r" == "kimi-worker-remote|kimi-worker-wa-remote|$T/city/.gc/hetzner-node.on" ]] || fail "sem a bandeira do host o Pilot não ficou no Hetzner de sempre: '$r'"
: > "$T/city/.gc/kimi-host-mini16.on"
r="$(sel)"
[[ "$r" == "kimi-worker-remote-mini16|kimi-worker-wa-remote-mini16|$T/city/.gc/pilot-remote-mini16.on" ]] || fail "com a bandeira do host o Pilot não escolheu o mini 16: '$r'"
log "Pilot: sem .gc/kimi-host-mini16.on = Hetzner de sempre; com ela = templates -mini16 e a bandeira do nó do 16 ✓"

# ── (4) o gate-done-remote.py: os dois aliases são Kimi do nó privado ─────────────────────────────────────────────
GDR="$CITY/scripts/gate-done-remote.py"
python3 -I - "$GDR" <<'PY' || fail "o gate-done-remote.py não trata os aliases Kimi do 16 como esperado"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("gdr", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
for sess, rig in (("kimi-worker-remote-mini16-1", "ga"), ("kimi-worker-wa-remote-mini16-1", "wa")):
    assert m.role_of(sess) is not None, sess
    assert m.rig_of_session(sess) == rig, (sess, m.rig_of_session(sess))
    assert m.NODE_RE.search(sess), sess
PY
log "gate-done-remote.py: kimi-worker-remote-mini16-1 → ga, kimi-worker-wa-remote-mini16-1 → wa, ambos no nó privado ✓"

# ── (5) a doutrina E12 cobre os dois prompts ─────────────────────────────────────────────────────────────────────
E12="$ASSETS/e12-crew-doctrine.sh"
E12_OUT="$(bash "$E12" check 2>&1)" || fail "e12-crew-doctrine.sh check: $E12_OUT"
printf '%s\n' "$E12_OUT" | grep -q 'current' || fail "e12-crew-doctrine.sh check não disse 'current': $E12_OUT"
for t in kimi-worker-remote-mini16 kimi-worker-wa-remote-mini16; do
  grep -q "e12-doctrine:begin" "$CITY/agents/$t/prompt.template.md" || fail "o prompt de $t não traz o bloco E12"
done
log "E12: o bloco está nos dois prompts e o check diz current ✓"

log "PASS"
exit 0
