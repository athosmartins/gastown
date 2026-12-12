#!/usr/bin/env bash
# gc-session-ssh.down-probe.mutants.sh — controle negativo de gc-session-ssh.down-probe.selftest.sh (ga-iup6ppx).
#
# Contents
#   O que faz · Como roda
#
# O QUE FAZ  Teste que só passa não prova nada: para cada mutante abaixo copia o provider, aplica UMA quebra por sed (confere que o sed mudou o
#   arquivo — mutante que não aplica não conta), roda a bateria `gc-session-ssh.down-probe.selftest.sh` contra a cópia (GCSSH_UNDER_TEST) e exige
#   que ela REPROVE. Antes de tudo roda a bateria no provider de verdade e exige que passe. Sai 0 só com tudo morto.
# COMO RODA  `heavy-guard.sh --what selftest-down-probe-mutants --max-file-mb 512 -- bash scripts/gc-session-ssh.down-probe.mutants.sh`. Cada rodada da
#   bateria leva ~70 s (o prazo inteiro do ssh mudo é esperado de verdade), então os mutantes rodam em paralelo, no máximo $MUT_JOBS (padrão 4) de cada vez.
#   Mutante sem efeito observável seria "equivalente": o único candidato (down_probe 0 tirado da guarda) é equivalente por construção (min(0, x) = 0 = prazo de sempre) e por isso NÃO está aqui.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
P="$HERE/gc-session-ssh"; ST="${MUT_SELFTEST:-$HERE/gc-session-ssh.down-probe.selftest.sh}"   # MUT_SELFTEST: a bateria a rodar (o teste deste script troca por um falso)
JOBS="${MUT_JOBS:-4}"
T="$(mktemp -d "${TMPDIR:-/tmp}/gcssh-mut.XXXXXX")" || exit 1
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
mkdir -p "$T/res"

echo "controle: a bateria no provider de verdade..."
bash "$ST" > "$T/base.log" 2>&1 || { echo "FAIL: a bateria já reprova no provider de verdade — sem controle negativo possível"; tail -n 15 "$T/base.log"; exit 1; }
echo "ok   a bateria passa no provider de verdade ($(tail -n 1 "$T/base.log"))"   # third-state-waiver: só o texto da linha ok; o veredito (rc da bateria) saiu na linha acima, e um tail que falha só deixa o texto vazio

names=(); seds=()
mut() { names+=("$1"); seds+=("$2"); }   # mut NOME SED-EXPR (o sed roda no provider inteiro; use endereços /^def a/,/^def b/ para restringir a uma função)
mut "prazo curto nunca usado (probe_timeout devolve sempre 0)"        's/return min(cfg.down_probe, cfg.timeout) if 0 <= age < DOWN_RECENT_S else 0/return 0/'
mut "teto de 5 min ignorado (host fora há horas também re-testa curto)" 's/if 0 <= age < DOWN_RECENT_S else 0/if 0 <= age else 0/'
mut "relógio que voltou (idade negativa) vale como fora há pouco"      's/if 0 <= age < DOWN_RECENT_S else 0/if age < DOWN_RECENT_S else 0/'
mut "list-running não usa o prazo curto"                              's/run(cfg, "list-running", "sessions", dry, probe_timeout(cfg, gen))/run(cfg, "list-running", "sessions", dry)/'
mut "get-last-activity não usa o prazo curto"                         's/run(cfg, "get-last-activity", ACT_BODY, dry, probe_timeout(cfg, gen))/run(cfg, "get-last-activity", ACT_BODY, dry)/'
mut "peek volta a ser o run puro (não lê, não grava, não apaga o fato)" 's/print(run_read(cfg, "peek"/print(run(cfg, "peek"/'
mut "process-alive volta a ser o run puro"                            's/print(run_read(cfg, "process-alive"/print(run(cfg, "process-alive"/'
mut "run_read nunca lê o fato (cada peek paga o ssh)"                  '/^def run_read/,/^def host_live/ s/^        down = lr_down_read(cfg, gen)$/        down = None/'
mut "run_read não grava o fato quando o ssh não responde"              '/^def run_read/,/^def host_live/ s/^            lr_down_write(cfg, gen, str(e))$/            pass/'
mut "run_read não apaga o fato quando o host responde"                 '/^def run_read/,/^def host_live/ s/os.unlink(lr_path(cfg, "down.json"))/pass/'
mut "run_read grava fato também com erro do host (Fail), não só Unreachable" '/^def run_read/,/^def host_live/ s/^    except Unreachable as e:/    except Fail as e:/'
mut "down_probe_timeout aceito sem validação"                         's/not 0 <= self.down_probe <= DOWN_PROBE_TIMEOUT_MAX/False/'
mut "down_probe_timeout sem teto"                                     's/not 0 <= self.down_probe <= DOWN_PROBE_TIMEOUT_MAX/not 0 <= self.down_probe/'
mut "down_probe_timeout booleano aceito"                              's/ or isinstance(self.down_probe, bool)//'
mut "prazo curto passa do timeout (sem min)"                          's/return min(cfg.down_probe, cfg.timeout) if/return cfg.down_probe if/'
mut "list_down_cache_s 0 não desliga o prazo curto"                   's/if gen is None or not cfg.down_probe or not cfg.down_ttl:/if gen is None or not cfg.down_probe:/'

run_one() {  # run_one INDEX → $T/res/INDEX = "killed" | "SURVIVED" | "NOT-APPLIED"
  local i="$1" d="$T/m$1"; mkdir -p "$d"
  sed "${seds[$i]}" "$P" > "$d/gc-session-ssh" 2>/dev/null   # sed básico (BRE): os parênteses e o `.` dos padrões acima são literais/curinga simples, nunca grupo
  if cmp -s "$P" "$d/gc-session-ssh"; then echo "NOT-APPLIED" > "$T/res/$i"; return; fi
  chmod +x "$d/gc-session-ssh"
  if GCSSH_UNDER_TEST="$d/gc-session-ssh" bash "$ST" > "$d/log" 2>&1; then echo "SURVIVED" > "$T/res/$i"; else echo "killed" > "$T/res/$i"; fi
}
running=0
for i in "${!names[@]}"; do
  if [ -n "${MUT_FILTER:-}" ] && ! printf '%s' "${names[$i]}" | grep -qiE -- "$MUT_FILTER"; then echo "FILTRADO" > "$T/res/$i"; continue; fi   # MUT_FILTER=regex: roda só os mutantes cujo nome casa (depuração)
  run_one "$i" &
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then
    if wait -n 2>/dev/null; then running=$((running - 1)); else wait; running=0; fi   # bash 3.2 (macOS) não tem `wait -n`: espera o lote inteiro
  fi
done
wait

fails=0; n=0
for i in "${!names[@]}"; do
  r="$(cat "$T/res/$i" 2>/dev/null || echo NO-RESULT)"; n=$((n + 1))   # third-state-waiver: resultado ausente vira NO-RESULT, contado como FALHA (nunca como mutante morto) e sai com rc 1
  [ "$r" = FILTRADO ] && { n=$((n - 1)); continue; }
  if [ "$r" = killed ]; then echo "ok   mutante morto: ${names[$i]}"; else echo "FAIL mutante $r: ${names[$i]}"; fails=$((fails + 1)); fi
done
echo "gc-session-ssh.down-probe.mutants: $((n - fails))/$n mortos"
[ "$n" -gt 0 ] || { echo "FAIL: nenhum mutante rodou (MUT_FILTER=${MUT_FILTER:-} não casa nada?) — 0/0 não é verde"; exit 1; }
[ "$fails" = 0 ]
