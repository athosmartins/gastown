#!/usr/bin/env bash
# prod-tests/gascity/story-ga-nx5cqvk.3.sh — prod test da ga-nx5cqvk.3 (Tokens P0.3): crew parada >4 h sem conversa humana compacta ao acordar; crew em conversa fica intocada.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS): (1) crew-wake-compact.py e o nightly-session-compact.py que ele reusa compilam; (2) o crew-idle-wake.py implantado chama o ciclo ANTES da ordem de retomada;
#   (3) o selftest do módulo (leitor de presença, incluindo a fala digitada com a crew ocupada; ciclo de /compact; integração) passa; (4) o leitor de presença roda no transcript REAL mais recente de uma crew nomeada e devolve um dos três
#   estados (conversa / ociosa / não sei) sem levantar; (5) a decisão `--dry-run` numa sessão que não existe devolve «não sei» (exit 3) e NÃO digita.
# O QUE NÃO VERIFICA — e não diz que verifica: que uma compactação real aconteça numa crew viva (depende de uma crew parada >4 h com contexto >= 250k: o primeiro caso real fica no .gc/logs/crew-wake-compact.jsonl),
#   nem a medição de tokens por bead (story .1).
# POR QUE É SEGURO RODAR: só lê; o selftest usa pasta temporária e gc/ps falsos; o único `gc`/tmux real é o peek de leitura que o --dry-run só faz depois de provar presença ociosa, e o dry-run nunca envia /compact.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-nx5cqvk.3). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
S="$CITY/packs/town-deltas/assets/scripts"
log()  { echo "[prod-test:gascity ga-nx5cqvk.3] $*"; }
fail() { echo "[prod-test:gascity ga-nx5cqvk.3] FAIL: $*" >&2; exit 1; }

# ── (1) os dois módulos compilam ─────────────────────────────────────────────────────────────────────────────
# vazio (arquivo ausente) → FAIL; falhou (py_compile com erro) → FAIL
for f in crew-wake-compact.py nightly-session-compact.py crew-idle-wake.py; do
  [[ -s "$S/$f" ]] || fail "$S/$f ausente ou vazio"
  python3 -I -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$S/$f" || fail "$f não compila"
done
log "crew-wake-compact.py, nightly-session-compact.py e crew-idle-wake.py compilam ✓"

# ── (2) o vigia implantado chama o ciclo antes da ordem de retomada ──────────────────────────────────────────
python3 -I - "$S/crew-idle-wake.py" <<'PY' || fail "crew-idle-wake.py implantado não chama wc.ciclo() antes da ordem de retomada"
import sys
s = open(sys.argv[1], encoding="utf-8").read()
a, b = s.find("wc.ciclo("), s.find("msg = mensagem(trabalho")
assert a != -1 and b != -1 and a < b, (a, b)
assert 'st.get("tentativas", 0) == 0' in s[a - 400:a], "a chamada não está restrita à 1ª ordem do episódio"
PY
log "o vigia consulta o ciclo antes da 1ª ordem do episódio ✓"

# ── (3) o selftest do módulo ─────────────────────────────────────────────────────────────────────────────────
SELF_OUT="$(timeout 240 python3 -I "$S/crew-wake-compact.selftest.py" 2>&1)" || fail "crew-wake-compact.selftest.py falhou:
$(printf '%s\n' "$SELF_OUT" | tail -25)"
printf '%s\n' "$SELF_OUT" | grep -q ' 0 FAIL' || fail "o selftest não terminou com «0 FAIL»"
log "selftest: $(printf '%s\n' "$SELF_OUT" | tail -1) ✓"

# ── (4) o leitor de presença no transcript real de uma crew nomeada ───────────────────────────────────────────
# vazio (nenhuma crew com transcript) → pula COM aviso (não é falha do código); falhou (levantou, estado fora dos três) → FAIL
python3 -I - "$S/crew-wake-compact.py" <<'PY' || fail "o leitor de presença falhou no transcript real"
import glob, importlib.util, os, sys, time
spec = importlib.util.spec_from_file_location("wc", sys.argv[1]); wc = importlib.util.module_from_spec(spec); spec.loader.exec_module(wc)
nsc = wc.carregar_nsc()
assert nsc is not None, "nightly-session-compact.py não carregou"
arqs = [f for d in glob.glob(os.path.expanduser("~/.claude/projects/*-crew-*")) for f in glob.glob(d + "/*.jsonl")]
if not arqs:
    print("[prod-test:gascity ga-nx5cqvk.3] AVISO: nenhum transcript de crew nomeada nesta máquina — leitor não exercitado no real")
    sys.exit(0)
alvo = max(arqs, key=os.path.getmtime)
lido = nsc.read_tail(alvo, wc.TAIL_BYTES)
assert lido is not None, f"transcript ilegível: {alvo}"
estado, dado = wc.presenca(lido[0], lido[1], time.time())
assert estado in ("conversa", "ociosa", "nao-sei"), estado
print(f"[prod-test:gascity ga-nx5cqvk.3] presença no transcript real mais recente: {estado} ✓")
PY

# ── (5) decisão dry-run numa sessão inexistente: não sei, e nada digitado ────────────────────────────────────
OUT="$(WAKECMP_DRY_RUN=1 timeout 120 python3 -I "$S/crew-wake-compact.py" "prod-test-sessao-inexistente-$$" --dry-run --json 2>&1)"; RC=$?
[[ $RC -eq 3 ]] || fail "dry-run numa sessão inexistente devia sair 3 (não sei), saiu $RC: $OUT"
printf '%s\n' "$OUT" | grep -q '"veredito": "nao-sei"' || fail "o veredito devia ser nao-sei: $OUT"
log "dry-run numa sessão inexistente: não sei (exit 3), nada digitado ✓"

log "PASS"
exit 0
