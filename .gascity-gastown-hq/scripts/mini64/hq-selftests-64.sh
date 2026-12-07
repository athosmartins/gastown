#!/bin/bash
# hq-selftests-64.sh — o que o plist com.gascity.hq-selftests-mini64 chama (ga-ke5w2ie.24, F2 do 09-hetzner.md): uma rodada dos *.selftest.sh do hq no mini 64.
#
# Contents
#   Subcomandos · O que o `run` faz · Códigos de saída · Variáveis · Mail ao Mayor
#
# SUBCOMANDOS: run [--sha SHA] [--forcar] [--jobs N] [--budget-s S] [--per-test-s S] (a rodada; é o que o launchd chama) · referencia (traz do nó a referência da última rodada
#   completa) · compara [--rodada ID] [--ref DIR] [--divergencias TSV] (a rodada contra a referência do nó) · perfil SCRATCH [HOME] (imprime o perfil do Seatbelt). Os três últimos vão direto
#   para o motor (hq-selftests-64.py, ao lado deste arquivo); quem manda é o motor, aqui só fica o que é do launchd.
# O QUE O `run` FAZ: (1) heavy-guard.sh --check (o piso de disco da cidade: abaixo dele a rodada nem começa, e isso NÃO é falha de teste; guarda ausente ou que não consegue ler = recusa,
#   nunca uma rodada sem guarda) (2) o motor sob `taskpolicy -b` (baixa prioridade: o motor e tudo o que ele solta herdam a política) (3) repassa TERM e INT ao motor, que mata os
#   grupos dos selftests, apaga o scratch e solta a trava (o plist dá 60 s de ExitTimeOut) (4) conforme o desfecho, avisa o Mayor.
# ONDE RODA (ga-8om9rue): com a bandeira <cidade>/.gc/hq-selftests-mini16.on a rodada vai ao mini 16 pelo orquestrador (hq-selftests-16.py): o 64 só dispara. Os passos (1) e (2) NÃO rodam aqui (o piso de disco e a
#   taskpolicy são do 64, que não faz o trabalho; o motor confere o disco do 16 e usa nice lá); o (3) e o (4) valem igual (o orquestrador pede o TERM ao motor do 16, e o resumo diz no campo `parar` se chegou). Sem a bandeira, tudo como sempre. Desligar: apagar a bandeira.
# CÓDIGOS DE SAÍDA (os do motor, e os do próprio wrapper): 0 rodada completa (selftest vermelho é dado, não falha) · 2 uso ou configuração torta · 3 não rodou ou não completou (o resumo diz
#   por quê) · 4 outra rodada segura a trava · 130/143 parado por sinal.
# MAIL AO MAYOR: `gc mail send mayor/` quando o rc NÃO é 0, 4, 130 nem 143 (a rodada não completou: o 2 e o 3, e qualquer outro, como o 1, 127 ou 137 de um motor que nem imprimiu o resumo);
#   NÃO com rc 0 (completou, mesmo com vermelho), 4 (trava ocupada: outra rodada está viva) nem 130/143 (o launchd parando o job de propósito). Silêncio não é sucesso: o mail é o alarme da noite que não rodou, e a linha BALLAST-SUMMARY no .out do plist é o batimento das que rodaram. O mail que
#   falha só diz no stderr: o rc continua sendo o da rodada.
# VARIÁVEIS: só o selftest troca estas (o plist não as define): HQ64_PYTHON (python3), HQ64_HEAVY_GUARD ($GC_CITY_PATH/scripts/heavy-guard.sh), HQ64_GC (gc), HQ64_TASKPOLICY (/usr/sbin/taskpolicy).
set -u
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ENGINE="$SELF/hq-selftests-64.py"
CITY="${GC_CITY_PATH:-$(cd "$SELF/../.." && pwd -P)}"
PYTHON="${HQ64_PYTHON:-python3}"
TASKPOLICY="${HQ64_TASKPOLICY:-/usr/sbin/taskpolicy}"
HEAVY="${HQ64_HEAVY_GUARD:-$CITY/scripts/heavy-guard.sh}"
GC="${HQ64_GC:-gc}"
ORQ="${HQ64_ORQ:-$SELF/hq-selftests-16.py}"
BANDEIRA16="$CITY/.gc/hq-selftests-mini16.on"
USO="uso: hq-selftests-64.sh run [--sha SHA] [--forcar] [--jobs N] [--budget-s S] [--per-test-s S] | referencia | compara [--rodada ID] [--ref DIR] [--divergencias TSV] | perfil SCRATCH [HOME]"
say() { echo "hq-selftests-64: $*" >&2; }
# resumo <resultado> [, "campo": valor ...]: a linha BALLAST-SUMMARY do próprio wrapper, para os desfechos em que o motor nem rodou (o .out do plist é o batimento)
resumo() { printf 'BALLAST-SUMMARY: {"result": "%s", "host": "mini64", "sandbox": "seatbelt", "wrapper": true%s}\n' "$1" "${2:-}"; }
# avisar <resultado> <detalhe>: o mail ao Mayor. Falhou → só o stderr diz; o rc da rodada não muda.
avisar() { "$GC" mail send mayor/ -s "hq-selftests 64: $1" -m "$2" > /dev/null 2>&1 || say "o mail ao Mayor FALHOU ($1): avise-o você, por gc session nudge mayor/"; }

cmd_run() {
  local ge grc out child rc res remoto=0   # OUT_TMP (o arquivo que guarda a saída do motor) NÃO é local: o trap EXIT roda no `exit` do topo, depois que cmd_run devolveu, onde um local já não existe (com set -u: «unbound variable», e o arquivo ficava no TMPDIR)
  # vazio → n/a (o guarda responde com um rc); falhou/ilegível (rc ≠ 0: disco no piso, não consegui ler, uso errado, e também 126/127 de um guarda ausente ou que não executa) → recusa: o motor
  # NÃO roda e o Mayor é avisado. Nunca uma rodada sem o guarda.
  # onde a rodada roda: vazio (sem a bandeira) → aqui, como sempre; falhou/ilegível (o teste do caminho não responde) → aqui também: é a rodada que já existia, e a bandeira só a desvia para o 16
  [ -e "$BANDEIRA16" ] && remoto=1
  if [ "$remoto" = 1 ]; then ge=""; grc=0; else ge="$("$HEAVY" --check --what hq-selftests-mini64 2>&1)"; grc=$?; fi
  if [ "$grc" -ne 0 ]; then
    say "heavy-guard recusou (rc $grc): $ge"
    resumo heavy-guard-recusou ", \"guard_rc\": $grc"; avisar heavy-guard-recusou "O heavy-guard recusou a rodada dos selftests do hq (rc $grc; 75 = disco abaixo do piso, 76 = não consegui ler): $ge"; return 3
  fi
  if [ "$remoto" = 0 ] && [ ! -x "$TASKPOLICY" ]; then
    say "sem taskpolicy executável ($TASKPOLICY): a baixa prioridade é requisito, o motor não roda sem ela"
    resumo sem-taskpolicy; avisar sem-taskpolicy "taskpolicy ($TASKPOLICY) não existe ou não executa: a rodada NÃO rodou."; return 3
  fi
  # vazio → n/a; falhou (mktemp que não cria) → sai 3 com o desfecho dito: sem onde guardar o resumo do motor não há como decidir o mail
  OUT_TMP="$(mktemp "${TMPDIR:-/tmp}/hq64-out.XXXXXX")" || { say "mktemp falhou: não sei o desfecho da rodada, então não a rodo"; resumo sem-tmp; return 3; }
  trap 'rm -f "$OUT_TMP"' EXIT
  if [ "$remoto" = 1 ]; then "$PYTHON" "$ORQ" run "$@" > "$OUT_TMP" & else "$TASKPOLICY" -b "$PYTHON" "$ENGINE" run "$@" > "$OUT_TMP" & fi
  child=$!
  trap 'kill -TERM "$child" 2> /dev/null' TERM INT
  wait "$child"; rc=$?
  while kill -0 "$child" 2> /dev/null; do wait "$child"; rc=$?; done   # o trap interrompe o `wait`: espera de novo, até o fim de verdade
  trap - TERM INT
  out="$(cat "$OUT_TMP" 2> /dev/null)"; printf '%s\n' "$out"
  # vazio → o motor morreu sem imprimir o resumo (res = sem-resumo); falhou/ilegível → idem: o mail diz que não houve resumo, nunca inventa um resultado
  res="$(printf '%s\n' "$out" | sed -n 's/^BALLAST-SUMMARY: .*"result": "\([^"]*\)".*/\1/p' | tail -n 1)"
  [ -n "$res" ] || res=sem-resumo
  case "$rc" in
    0 | 4 | 130 | 143) ;;
    *) avisar "$res" "A rodada dos selftests do hq NÃO completou (rc $rc, desfecho $res). Resumo: $(printf '%s\n' "$out" | tail -n 1) Logs: $CITY/.gc/logs/hq-selftests-mini64.out e .err; o histórico está em $CITY/.gc/hq-selftests-mini64/results.jsonl." ;;
  esac
  return "$rc"
}

case "${1:-}" in
  run) shift; cmd_run "$@"; exit $? ;;
  referencia | compara | perfil) exec "$PYTHON" "$ENGINE" "$@" ;;
  *) say "$USO"; exit 2 ;;
esac
