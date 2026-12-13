#!/usr/bin/env bash
# mbp-node-capacity.hostlist.selftest.sh — o teste que REPRODUZ o ga-kx08xop: o oráculo do MBP não pode depender da lista global do engine (`gc session list --json`, lida no Dolt, 47 s com o mini sobrecarregado) para contar as sessões do MBP.
#
# Contents
#   O bug · O que o teste prova · Como rodar
#
# O BUG  Com o Athos fora, o MBP ocioso (carga 2-7) e o mini a 86-142 de carga, o oráculo devolvia `unknown` / `sessoes_prazo` («não respondeu em 35s») e o MBP recusava bead: a contagem de sessões vinha de `gc session list --json`,
#   que levou 46,7 s (58 sessões, Dolt lento), e o prazo do oráculo é no máximo 40 s (o despachante dá 45). O MBP ficou parado enquanto a fila do mini crescia.
# O QUE O TESTE PROVA  Hermético (gate e leituras são stubs; o oráculo é o REAL). A lista GLOBAL do engine PENDURA (stub que dorme) e a leitura no próprio host (`gc-session-ssh list-running`, que não passa pelo Dolt) responde na hora:
#   (1) host sem sessão → `node` com 4 vagas (teto 4: cap 4, slot_cap 8, 52% de memória livre), e SEM esperar a lista pendurada;
#   (2) host com 4 sessões (3 do worker + 1 revisor de gate: outro papel, mesmo MBP) → `local` / `sem_vaga`, free 0: o MBP chega a 4 com o mini cheio e o 5º não abre;
#   (3) host com 3 sessões → `node`, free 1.
# COMO RODAR: bash scripts/mbp-node-capacity.hostlist.selftest.sh   (macOS /bin/bash 3.2 e Linux; precisa de jq e python3)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$HERE/mbp-node-capacity.py"
T=$(mktemp -d "${TMPDIR:-/tmp}/mbp-node-hostlist.XXXXXX")
trap 'pkill -f "sleep 37.77" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
fails=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); }
command -v jq >/dev/null 2>&1 || { echo "jq ausente"; exit 2; }

cat > "$T/gate.sh" <<'SHEOF'
#!/bin/sh
printf '%s' '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudável","slot_cap":8,"mem_free_pct":52}'
SHEOF
cat > "$T/host.sh" <<'SHEOF'
#!/bin/sh
# o `gc-session-ssh list-running ""` do host: um nome de sessão por linha, nada impresso = host sem sessão nossa
[ -z "$STUB_HOSTNAMES" ] || printf '%s\n' $STUB_HOSTNAMES
SHEOF
cat > "$T/hang.sh" <<'SHEOF'
#!/bin/sh
sleep 37.77 &
wait
SHEOF
chmod +x "$T/gate.sh" "$T/host.sh" "$T/hang.sh"

OUT=""; RC=0; DT=0
# a lista GLOBAL do engine pendura (prazo de 2 s só para o teste não esperar 35 s no código de ANTES do conserto); a leitura no host é a que responde
verd() { # verd <nomes de sessão no host, separados por espaço>
  local t0=$SECONDS
  OUT=$(STUB_HOSTNAMES="$1" MBP_NODE_GATE_CMD="[\"$T/gate.sh\"]" MBP_NODE_HOST_SESSIONS_CMD="[\"$T/host.sh\"]" \
        MBP_NODE_SESSIONS_CMD="[\"$T/hang.sh\"]" MBP_NODE_SESSIONS_TIMEOUT_S=2 python3 -I "$REAL" --json verdict 2>/dev/null); RC=$?
  DT=$((SECONDS-t0))
}
jget() { printf '%s' "$OUT" | jq -r ".$1 // \"\"" 2>/dev/null; }
expect() { # expect <rótulo> <rc> <verdict> <reason> <free>
  local why=""
  [ "$RC" = "$2" ] || why="rc=$RC (esperado $2)"
  [ "$(jget verdict)" = "$3" ] || why="$why verdict=$(jget verdict) (esperado $3)"
  [ "$(jget reason)" = "$4" ] || why="$why reason=$(jget reason) (esperado $4)"
  [ "$(jget free)" = "$5" ] || why="$why free=$(jget free) (esperado $5)"
  if [ -n "$why" ]; then bad "$1 ::$why :: $(printf '%s' "$OUT" | cut -c1-240)"; else ok "$1"; fi
}

verd ""
expect "lista global PENDURADA, host sem sessão: node, free 4 (MBP ocioso com o mini sobrecarregado)" 0 node ok 4
[ "$DT" -lt 2 ] && ok "  e não esperou a lista global pendurada (${DT}s)" || bad "  esperou a lista global (${DT}s)"
verd "wa-worker-remote-mbp-1 wa-worker-remote-mbp-2 wa-worker-remote-mbp-3 gate-reviewer-remote-mbp-adhoc-abc123"
expect "lista global PENDURADA, host com 4 sessões (3 workers + 1 revisor de gate): local sem_vaga, free 0" 1 local sem_vaga 0
[ "$(jget live)" = 4 ] && ok "  o JSON conta 4 vivas (as do host, de qualquer papel)" || bad "  live=$(jget live) (esperado 4)"
verd "wa-worker-remote-mbp-1 wa-worker-remote-mbp-2 wa-worker-remote-mbp-3"
expect "lista global PENDURADA, host com 3 sessões: node, free 1 (a 4ª cabe)" 0 node ok 1

echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($fails)"; exit 1; }
