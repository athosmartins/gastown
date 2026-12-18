#!/usr/bin/env bash
# testes-noturnos.selftest.sh — testes-noturnos-run.py, testes-noturnos-confirma.py e testes-noturnos.sh contra o pytest + xdist DE VERDADE, com sandbox-exec, memory_pressure e sysctl de mentira (ga-ke5w2ie.23).
#
# ## Contents
#   Casos · Requisito · Variáveis
#
# CASOS: (R) o lote: roda sob o perfil do gate com a prova GTN-ISO/GTN-CAP/GTN-PEAK, env limpo, árvore copiada (o teste escreve no scratch, nunca na árvore), `-n auto` vira o nº de workers, scratch apagado; NÃO roda (rc 97, pytest nem
#   começa) com memória ilegível/insuficiente, constante ruim, sandbox ausente/quebrado/que deixa escrever fora/que deixa um elo em loop no caminho da sonda (o stat não responde: «não sei» não é «não vazou»), sonda que vazou ou não provou, perfil sem o deny de rede ou com 2 permissões de escrita, guard ausente, ps cego,
#   python sem pytest, uso errado; teto de RSS mata (137) e o pytest morre, prazo (124), SIGTERM (143) sem deixar pytest órfão nem scratch · (P) a sonda de rede classifica EPERM/conectou/recusou/sem rota · (S) o stat de três estados do runner (há algo / ENOENT / não consegui ver: ENOTDIR, ELOOP) e o aviso do wipe · (C) as regressões confirmadas:
#   3 noites, flake descartado, mesma noite não anda, lista ou arquivo ilegível (inclusive um elo para ele mesmo: ELOOP) = rc 3 sem gravar · (D) o driver com o hetzner-nightly-tests.sh REAL, 3 noites: linha de base própria (a do nó nunca é lida), mac-only fora, arquivo
#   que o nó reteria (3 CPFs, montado aqui para este arquivo não ser retido pelo espelho) RODA, confirmadas gravadas, chave de desligar (arquivo ou elo solto) · (D2) o que NÃO é «ok» não confirma: comparação indisponível (linha de base ilegível), linha do jsonl
#   anterior à rodada ou ilegível, T0 vazio (o date do driver falhou), linha de base que não avançou, last-complete.meta ausente ou sem sha → rc 3, WARN com o motivo e as confirmadas (nem o dia) não andam; a noite seguinte, já com a comparação ok, volta a confirmar.
# REQUISITO: um python com pytest, pytest-xdist e pytest-timeout (GTN_PYTHON; padrão o venv do WA). Sem ele sai 3 ("NÃO RODOU"), nunca 0. T64_UNDER_RUN/CNF/DRV apontam para a cópia a testar (bateria de mutantes).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${T64_UNDER_RUN:-$HERE/testes-noturnos-run.py}"; CNF="${T64_UNDER_CNF:-$HERE/testes-noturnos-confirma.py}"; DRV="${T64_UNDER_DRV:-$HERE/testes-noturnos.sh}"
for f in "$RUN" "$CNF" "$DRV"; do [ -f "$f" ] || { echo "FATAL: falta $f"; exit 1; }; done
PY=${GTN_PYTHON:-}; P3=$(command -v python3)
[ -n "$PY" ] || for c in /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python"; do [ -x "$c" ] && { PY=$c; break; }; done   # o venv do WA no mini, ou o do nó
"$PY" -c 'import pytest, xdist, pytest_timeout' 2>/dev/null || { echo "SELFTEST NÃO RODOU: $PY não tem pytest + xdist + pytest-timeout (defina GTN_PYTHON)"; exit 3; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/t64-selftest.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
n=0; fails=0
ck() { local l=$1; shift; n=$((n+1)); if "$@"; then echo "ok   $l"; else echo "FAIL $l"; fails=$((fails+1)); [ -z "${T64_FAILFAST:-}" ] || exit 1; fi; }   # T64_FAILFAST=1: a bateria de mutantes só quer saber se reprova
has() { grep -q -E -- "$2" "$1"; }
B="$T/bin"; mkdir -p "$B" "$T/run" "$T/home" "$T/blind"
cat > "$B/sandbox-exec" <<'EOF'
#!/bin/sh
# `sandbox-exec -p PERFIL cmd...`: só emula a regra de escrita do perfil para o touch da sonda; o resto executa direto. T64T_SBX=leaky deixa escrever fora, =broken barra tudo,
# =loop deixa no caminho de FORA um elo para ele mesmo (o stat dá ELOOP: «não sei se escreveu») e =loopin o mesmo no de DENTRO
prof=$2; shift 2
if [ "$1" = /usr/bin/touch ]; then
  sub=$(printf '%s\n' "$prof" | sed -n 's/^(allow file-write\* (subpath "\([^"]*\)").*/\1/p')
  case "${T64T_SBX:-ok}" in leaky) exec "$@" ;; broken) exit 1 ;; esac
  case "$2" in "$sub"/*) [ "${T64T_SBX:-ok}" = loopin ] && exec ln -s "$2" "$2"; exec "$@" ;; *) [ "${T64T_SBX:-ok}" = loop ] && ln -s "$2" "$2"; exit 1 ;; esac
fi
exec "$@"
EOF
cat > "$B/memory_pressure" <<'EOF'
#!/bin/sh
case "${T64T_MP:-ok}" in fail) exit 1 ;; garbage) echo "memory_pressure: coisa estranha" ;; *) echo "System-wide memory free percentage: ${T64T_FREE_PCT:-62}% " ;; esac
EOF
cat > "$B/sysctl" <<'EOF'
#!/bin/sh
[ "${T64T_SYSCTL:-ok}" = fail ] && exit 1
case "$2" in hw.memsize) echo 68719476736 ;; hw.ncpu) echo 16 ;; *) exit 1 ;; esac
EOF
{ cat <<'EOF'
#!/bin/sh
# python de mentira: a sonda de rede devolve o veredito do arquivo $T/knob.probe (se existir) SEM abrir socket (o nó tem internet de verdade); o resto vai para o python do venv.
# O runner entrega ao pytest e à sonda um ambiente LIMPO: nada vem por variável, o caminho do arquivo e do python vão gravados aqui.
EOF
  printf 'if [ "$1" = -I ] && [ "$2" = -c ]; then case "$3" in *GTN-PROBE*) echo "GTN-PROBE: $(cat "%s" 2>/dev/null || echo "isolated 4")"; exit 0 ;; esac; fi\nexec "%s" "$@"\n' "$T/knob.probe" "$PY"; } > "$B/fakepy"
probe() { printf '%s\n' "$1" > "$T/knob.probe"; }   # o veredito que a sonda de mentira devolve; probe_off volta ao padrão (isolated 4)
probe_off() { rm -f "$T/knob.probe"; }
printf '#!/bin/sh\nexit 1\n' > "$B/nopy"; printf '#!/bin/sh\nexit 1\n' > "$T/blind/ps"
printf '#!/bin/sh\nprintf "MAIL %%s\\n" "$*" >> "$T64T_MAILLOG"\neval "${T64T_MAILHOOK:-:}"   # o e-mail sai DEPOIS de o nightly gravar a linha de base e ANTES do jsonl: o ponto onde um teste estraga o estado da noite\n' > "$B/mail-stub"
printf 'gate_base_test_sandbox_profile() { printf "(version 1)\\n(allow default)\\n(allow file-write* (subpath \\"%%s\\"))\\n" "$1"; }\n' > "$T/guard-nodeny.sh"
printf 'gate_base_test_sandbox_profile() { printf "(version 1)\\n(allow default)\\n(deny network*)\\n(allow file-write* (subpath \\"%%s\\"))\\n(allow file-write* (subpath \\"/tmp\\"))\\n" "$1"; }\n' > "$T/guard-two.sh"
printf 'gate_base_test_sandbox_profile() { printf "(version 1)\\n(allow default)\\n(deny network*)\\n(allow file-write* (subpath \\"/tmp\\"))\\n"; }\n' > "$T/guard-other.sh"
chmod +x "$B"/* "$T/blind/ps"
export T64_SANDBOX_EXEC="$B/sandbox-exec" T64_MEMORY_PRESSURE="$B/memory_pressure" T64_SYSCTL="$B/sysctl" T64_PYTHON="$B/fakepy" T64_RUN_ROOT="$T/run" T64_MAX_WORKERS=2 \
  HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120 HOME="$T/home" SECRET_FAKE=1 T64T_MAILLOG="$T/mail.log"
FLAG="$T/ran.flag"; TREE="$T/tree"; mkdir -p "$TREE/tests"
printf 'def test_ok():\n    open("%s", "w").write("x")\n\n\ndef test_falha():\n    assert 1 == 2\n' "$FLAG" > "$TREE/tests/test_a.py"
cat > "$TREE/tests/test_env.py" <<'EOF'
import os


def test_env():
    e = os.environ
    scratch = os.path.dirname(os.getcwd())   # o cwd é <scratch>/tree
    assert e["HOME"] == scratch + "/home" and e["TMPDIR"] == scratch + "/tmp"
    assert "SECRET_FAKE" not in e and "T64T_MAILLOG" not in e
    assert e["WA_PYTEST_MAX_WORKERS"] == "2" and e["PYTHONHASHSEED"] == "0" and e["PYTHONDONTWRITEBYTECODE"] == "1"
    assert e["PYTEST_XDIST_WORKER_COUNT"] == "2"   # `-n auto` foi reescrito para o nº de workers
    open("side.txt", "w").write("x")
EOF
MEMF=tests/test_mem_$$.py; SLPF=tests/test_sleep_$$.py   # nomes com o pid deste selftest: o pgrep abaixo nunca confunde com outra sessão
printf 'import time\n\n\ndef test_mem():\n    b = b"x" * (900 << 20)\n    time.sleep(60)\n' > "$TREE/$MEMF"
STARTED="$T/started.flag"
printf 'import time\n\n\ndef test_sleep():\n    open("%s", "w").write("x")\n    time.sleep(60)\n' "$STARTED" > "$TREE/$SLPF"
run() { env "$@" "$P3" -I "$RUN" --host linux --repo wa --dir "$TREE" -- ${FILES:-tests/test_a.py} -n auto -p gtn_stable_ids --timeout=300 -q -rfE --tb=line > "$T/out" 2>&1; RC=$?; }
clean() { [ -z "$(ls -A "$T/run")" ]; }
nrok() { [ "$RC" = 97 ] && [ ! -e "$FLAG" ] && clean && has "$T/out" "$1"; }
nr() { local d=$1 re=$2; shift 2; rm -f "$FLAG"; run "$@"; ck "NÃO roda: $d (rc 97, pytest nem começa, scratch apagado)" nrok "$re"; }

# ---- (R) o lote
rm -f "$FLAG"; run T64T_X=1
ck "lote: roda (rc 1 = o teste que falha), ISO e CAP nas 2 primeiras linhas, GTN-FAIL do plugin, pico, scratch apagado, pytest rodou" \
  eval '[ "$RC" = 1 ] && head -n 1 "$T/out" | grep -q "^GTN-ISO: isolado" && sed -n 2p "$T/out" | grep -q -E "^GTN-CAP: MemoryMax=[0-9]+M MemorySwapMax=0 workers=2 .*swap do sistema NAO limitado" && has "$T/out" "^GTN-FAIL: \"tests/test_a.py::test_falha\"" && has "$T/out" "^GTN-PEAK: rss_max=[0-9]+M teto=[0-9]+M rc=1$" && clean && [ -e "$FLAG" ]'
FILES=tests/test_env.py run T64T_X=1
ck "lote: env limpo (sem SECRET_FAKE, HOME e TMPDIR no scratch), \`-n auto\` virou 2 workers, e o teste que escreve escreve na CÓPIA da árvore (rc 0)" eval '[ "$RC" = 0 ] && [ ! -e "$TREE/side.txt" ] && clean'
nr "memory_pressure responde lixo" 'GTN-CAP: inerte memoria-ilegivel' T64T_MP=garbage
nr "memory_pressure falha" 'GTN-CAP: inerte memoria-ilegivel' T64T_MP=fail
nr "sysctl falha" 'GTN-CAP: inerte memoria-ilegivel' T64T_SYSCTL=fail
nr "memória livre não cabe um worker (25% de 64G, reserva 16G)" 'GTN-CAP: inerte memoria-insuficiente' T64T_FREE_PCT=25
nr "constante ilegível (T64_BASE_MB=abc)" 'GTN-CAP: inerte constante-invalida \(T64_BASE_MB' T64_BASE_MB=abc
nr "sandbox-exec ausente" 'GTN-ISO: inerte sandbox-exec-ausente' T64_SANDBOX_EXEC=/nao/existe
nr "sandbox que nem deixa escrever dentro" 'GTN-ISO: inerte escrita no scratch barrada' T64T_SBX=broken
nr "sandbox que DEIXA escrever fora do scratch = vazamento" 'GTN-ISO: nao-isolado escrita fora do scratch passou' T64T_SBX=leaky
nr "sandbox que deixa um elo para ele mesmo no caminho de FORA (o stat dá ELOOP: não sei se vazou, e não é «não vazou»)" 'GTN-ISO: inerte nao consegui ver o resultado do touch da sonda \(o stat de .*/\.t64-probe-out\.[0-9]+ falhou' T64T_SBX=loop
nr "o mesmo no caminho de DENTRO (a escrita que devia passar não pôde ser vista)" 'GTN-ISO: inerte nao consegui ver o resultado do touch da sonda \(o stat de .*/\.probe-in falhou' T64T_SBX=loopin
rm -f "$T"/run/.t64-probe-out.*   # o elo que um runner com defeito deixaria não derruba (por «scratch sujo») os casos seguintes
probe "leak tcp:1.1.1.1:53"; nr "sonda: conectou para fora" 'GTN-ISO: nao-isolado tcp:1.1.1.1:53' T64T_X=1
probe "unproven tcp:1.1.1.1=ENETUNREACH"; nr "sonda: falhou por outro errno (sem rota), não provou nada" 'GTN-ISO: inerte sonda sem veredito' T64T_X=1
probe "lixo"; nr "sonda: veredito que não conheço" 'GTN-ISO: inerte sonda sem veredito' T64T_X=1
probe "isolated 0"; nr "sonda: «isolado» mas com 0 tentativas barradas não prova nada" 'GTN-ISO: inerte sonda sem veredito' T64T_X=1
probe_off
nr "guard do gate ausente" 'GTN-ISO: inerte perfil-do-gate' T64_GUARD=/nao/existe
nr "perfil sem o deny de rede" 'GTN-ISO: inerte perfil-do-gate' T64_GUARD="$T/guard-nodeny.sh"
nr "perfil com 2 permissões de escrita (sandbox alargado)" 'GTN-ISO: inerte perfil-do-gate' T64_GUARD="$T/guard-two.sh"
nr "perfil cuja única permissão de escrita NÃO é o scratch" 'GTN-ISO: inerte perfil-do-gate' T64_GUARD="$T/guard-other.sh"
nr "python do venv sem pytest" 'GTN-RUN: sem python do venv' T64_PYTHON="$B/nopy"
nr "ps cego: o vigia não consegue provar o teto" 'GTN-CAP: inerte vigia-sem-prova' PATH="$T/blind:$PATH"
nr "uso errado (sem HETZNER_ISOLATE=1)" 'GTN-RUN: uso invalido' HETZNER_ISOLATE=0
nr "uso errado (prazo do lote não numérico)" 'GTN-RUN: uso invalido' MBP_RUN_TIMEOUT_S=abc
"$P3" -I "$RUN" --host linux --repo wa --dir "$T/nao-existe" -- x > "$T/out" 2>&1; RC=$?
ck "uso errado: --dir que não é pasta → rc 97" eval '[ "$RC" = 97 ] && has "$T/out" "^GTN-RUN: --dir "'
FILES=$MEMF run T64_CEIL_MAX_MB=400 T64_BASE_MB=1 T64_PERWORKER_MB=1 MBP_RUN_TIMEOUT_S=60
ck "teto de RSS: 900M sob teto de 400M → o vigia mata o grupo (rc 137, pico acima do teto), nada sobra vivo e o scratch some" \
  eval '[ "$RC" = 137 ] && has "$T/out" "^GTN-PEAK: rss_max=[0-9]{3,}M teto=400M rc=137$" && ! pgrep -f "$MEMF" >/dev/null && clean'
FILES=$SLPF run MBP_RUN_TIMEOUT_S=12
ck "prazo do lote: teste parado → rc 124 e nada sobra vivo" eval '[ "$RC" = 124 ] && has "$T/out" "rc=124$" && ! pgrep -f "$SLPF" >/dev/null && clean'
rm -f "$STARTED"; env T64T_X=1 "$P3" -I "$RUN" --host linux --repo wa --dir "$TREE" -- "$SLPF" -n auto -p gtn_stable_ids -q > "$T/out" 2>&1 & RP=$!
i=0; while [ "$i" -lt 120 ] && [ ! -e "$STARTED" ]; do sleep 0.5; i=$((i+1)); done   # espera o PYTEST de verdade começar (o teste cria o sinal); o pgrep casaria com a linha de comando do próprio runner
kill -TERM "$RP"; wait "$RP"; RC=$?; sleep 1
ck "SIGTERM no runner (a order morta), com o pytest rodando: sai 143, o pytest NÃO fica órfão e o scratch some" eval '[ -e "$STARTED" ] && [ "$RC" = 143 ] && ! pgrep -f "$SLPF" >/dev/null && clean'

# ---- (P) a sonda de rede, com o módulo socket trocado (nenhum pacote sai)
cat > "$T/probe.py" <<'EOF'
import contextlib, errno, importlib.util, io, sys, types
m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("runner", sys.argv[1]))
m.__spec__.loader.exec_module(m)
mode = sys.argv[2]
sock = types.ModuleType("socket"); sock.AF_INET = sock.SOCK_STREAM = sock.SOCK_DGRAM = 0
class S:
    def __init__(self, *a):
        if mode == "create-eperm":
            raise OSError(errno.EPERM, "x")
    def settimeout(self, t): pass
    def go(self, *a):
        if mode != "open":
            raise OSError({"refused": errno.ECONNREFUSED, "unreach": errno.ENETUNREACH}.get(mode, errno.EPERM), "x")
    connect = sendto = go
sock.socket = S
sys.modules["socket"] = sock
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    exec(m.PROBE, {})
print(buf.getvalue().strip())
EOF
probe_is() { local out; out=$("$P3" -I -B "$T/probe.py" "$RUN" "$1");   # -B: importar o runner não grava __pycache__ dentro do repo
 case "$out" in "GTN-PROBE: $2"*) return 0 ;; esac; return 1; }
for c in "eperm:isolated 4" "create-eperm:isolated 4" "open:leak tcp:1.1.1.1:53 tcp:8.8.8.8:443 tcp:9.9.9.9:443 udp:1.1.1.1:53" "refused:leak tcp:1.1.1.1:53=refused" "unreach:unproven tcp:1.1.1.1=ENETUNREACH"; do
  ck "sonda de rede (${c%%:*}) → GTN-PROBE: ${c#*:}" probe_is "${c%%:*}" "${c#*:}"
done

# ---- (S) o stat de três estados do runner: há algo · ENOENT (vazio) · «não consegui ver» (ENOTDIR, ELOOP; vale até como root); e o wipe avisa quando não consegue ver se apagou
cat > "$T/seen.py" <<'EOF'
import contextlib, importlib.util, io, os, sys
m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("runner", sys.argv[1]))
m.__spec__.loader.exec_module(m)
d = sys.argv[2]
open(d + "/arq", "w").close(); os.symlink(d + "/elo", d + "/elo")
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    m.wipe(d + "/arq/x")
print([m.seen(d + p) for p in ("/arq", "/nada", "/arq/x", "/elo", "/elo/x")], "AVISO" in buf.getvalue())
EOF
mkdir "$T/s"
ck "runner: seen() separa «há algo», ENOENT e «não consegui ver» (ENOTDIR, ELOOP), e o wipe avisa quando não vê se apagou" test "$("$P3" -I -B "$T/seen.py" "$RUN" "$T/s" 2>&1)" = "[True, False, None, None, None] True"

# ---- (C) as regressões confirmadas, noite a noite (a lista de um id em JSON por linha, como as do nightly)
CF="$T/cf/wa-suite.confirmed"; mkdir -p "$T/cf"
night() { printf '%s' "$3" | tr ' ' '\n' | sed '/^$/d; s/.*/"&"/' > "$T/cf/cur"; printf '%s' "$4" | tr ' ' '\n' | sed '/^$/d; s/.*/"&"/' > "$T/cf/new"; "$P3" -I "$CNF" "$CF" --day "$1" --sha "$2" --cur "$T/cf/cur" --new "$T/cf/new" > "$T/out" 2>&1; RC=$?; }
q() { jq -c "$1" "$CF"; }
night 2026-12-03 aaa111111 "a b" ""
ck "confirma: 1ª noite grava o arquivo (main, day, itens e pendentes vazios) mesmo com falhas de base" test "$(q '[.main,.day,.items,.pending]')" = '["aaa111111","2026-12-03",{},{}]'
night 2026-12-04 bbb222222 "a b c d" "c d"
ck "confirma: 2ª noite com c e d NOVAS → só pendentes (de aaa para bbb), nada confirmado ainda" test "$(q '[.items,.pending]')" = '[{},{"c":{"from":"aaa111111","to":"bbb222222"},"d":{"from":"aaa111111","to":"bbb222222"}}]'
night 2026-12-05 ccc333333 "a b c e" "e"
ck "confirma: 3ª noite: c continua → confirmada (from aaa, to bbb, seen ccc); d sumiu (flake) nunca é avisada; e vira pendente" test "$(q '[.items,.pending]')" = '[{"c":{"from":"aaa111111","seen":"ccc333333","to":"bbb222222"}},{"e":{"from":"bbb222222","to":"ccc333333"}}]'
cp "$CF" "$T/cf/antes"; night 2026-12-05 zzz999999 "" ""
ck "confirma: a MESMA noite de novo não anda (nem com outra lista): arquivo igual, rc 0" eval '[ "$RC" = 0 ] && cmp -s "$CF" "$T/cf/antes"'
night 2026-12-06 ddd444444 "a b e" "e"
ck "confirma: c passou → sai da lista; e (pendente) continua → confirmada" test "$(q '[(.items|keys),.pending]')" = '[["e"],{}]'
bad_list() { printf '"a"\n' > "$T/cf/cur"; printf '"a"\n' > "$T/cf/new"; printf 'garbage nao-json\n' > "$T/cf/$1"   # cur = as falhas de hoje, new = as novas: uma delas ilegível, a outra válida
  "$P3" -I "$CNF" "$CF" --day 2026-12-07 --sha eee --cur "$T/cf/cur" --new "$T/cf/new" > "$T/out" 2>&1; RC=$?; }
cp "$CF" "$T/cf/antes"
for w in cur new; do bad_list $w
  ck "confirma: lista ilegível ($w) → rc 3 e o arquivo NÃO muda (lista que não li não é lista vazia: não apaga as confirmadas)" eval '[ "$RC" = 3 ] && cmp -s "$CF" "$T/cf/antes"'
done
for bad in 'garbage: isto nao e json' '{"v":2}' '{"v":1,"main":"x","day":"d","items":{"i":5},"pending":{}}'; do
  printf '%s\n' "$bad" > "$CF"; cp "$CF" "$T/cf/antes"; night 2026-12-08 fff "a" ""
  ck "confirma: arquivo anterior ilegível ($bad) → rc 3 e nunca é sobrescrito" eval '[ "$RC" = 3 ] && cmp -s "$CF" "$T/cf/antes"'
done
"$P3" -I "$CNF" "$CF" --day 2026-12-07 --sha eee --cur /nao/existe --new "$T/cf/new" > "$T/out" 2>&1; RC=$?
ck "confirma: lista de hoje que nem existe (/nao/existe) → rc 3 e o arquivo NÃO muda" eval '[ "$RC" = 3 ] && cmp -s "$CF" "$T/cf/antes"'
rm -f "$CF"; ln -s wa-suite.confirmed "$CF"; night 2026-12-09 ggg "a" ""
ck "confirma: o arquivo é um elo para ele mesmo (ELOOP: não sei se há um) → rc 3, a mensagem diz ilegível e o elo continua lá (não é «1ª noite»)" eval '[ "$RC" = 3 ] && has "$T/out" "ilegível" && [ -L "$CF" ]'
rm -f "$CF"; mkdir -p "$CF"; night 2026-12-09 ggg "a" ""
ck "confirma: pasta no lugar do arquivo → rc 3" test "$RC" = 3
rmdir "$CF"

# ---- (D) o driver com o hetzner-nightly-tests.sh REAL: 3 noites, o projeto de teste é um repo git cujo origin/main avança
PJ="$T/proj"; mkdir -p "$PJ/tests"; CITY="$T/city"; mkdir -p "$CITY/.gc/logs/hetzner-nightly"
: > "$CITY/.gc/testes-noturnos-local.on"   # ga-c5qhbcz: o padrão do driver agora é o mini 16; esta bateria prova o runner LOCAL do 64, então liga a chave de voltar ao 64 (o caminho do 16 é do testes-noturnos-run-m16.selftest.sh)
set_fail() { printf 'import pytest\nFAIL = {%s}\n\n\n@pytest.mark.parametrize("v", ["a", "b", "c", "d", "e"])\ndef test_x(v):\n    assert v not in FAIL\n' "$1" > "$PJ/tests/test_set.py"; }
printf 'def test_held():\n    assert False\n' > "$PJ/tests/test_held_pii.py"
"$P3" -I -c 'print("\n".join("X%d = \"%03d.%03d.%03d-%02d\"" % (i, i*111, i*112, i*113, i*11) for i in range(1, 4)))' >> "$PJ/tests/test_held_pii.py"   # 3 CPFs só em tempo de execução
printf 'def test_mac():\n    assert False\n' > "$PJ/tests/test_assertiva_keepalive.py"   # nome da lista mac-only do nightly
git -C "$PJ" init -q 2>/dev/null
dnight() { # ids-que-falham [VAR=valor ...] — uma noite pelo driver (as VAR=valor vão para o ambiente dele e do nightly)
  local f=$1; shift; set_fail "$f"; git -C "$PJ" add -A && git -C "$PJ" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "noite $f" && git -C "$PJ" update-ref refs/remotes/origin/main HEAD
  SHA9=$(git -C "$PJ" rev-parse HEAD | cut -c1-9)
  env GC_CITY_PATH="$CITY" HZN_WA_REPO="$PJ" HZN_NO_FETCH=1 HZN_MIN_TOTAL=1 HZN_STOP_UTC= HZN_MAIL_CMD="$B/mail-stub" "$@" bash "$DRV" > "$T/dout" 2>&1; DRC=$?; }
age() { jq -c '.day = "2026-11-01"' "$ST/wa-suite.confirmed" > "$ST/x.tmp" && mv "$ST/x.tmp" "$ST/wa-suite.confirmed"; }   # a noite anterior passa a ser de outro dia
ST="$CITY/.gc/mini64-noturnos/.gc"; NODEBASE="$CITY/.gc/logs/hetzner-nightly"
printf '"tests/velho.py::t%s"\n' 1 2 3 > "$NODEBASE/last-complete.failed"; echo "2026-10-01 @nodenode1" > "$NODEBASE/last-complete.meta"; cp "$NODEBASE/last-complete.failed" "$T/nodebase.ref"
dnight '"a", "b"'; S1=$SHA9
J="$ST/logs/hetzner-nightly.jsonl"
ck "driver, noite 1: COMPLETO, isolamento provado, 1 pista, mac-only fora (1), o arquivo que o nó reteria RODA (0 retidos), e o e-mail saiu" \
  eval '[ "$DRC" = 0 ] && [ "$(jq -r "[.verdict, (.isolation|startswith(\"isolado\")), .lanes, .mac_only_excluded, .node_held_excluded, .compare]|@csv" "$J" | tail -n 1)" = "\"COMPLETO\",true,1,1,0,\"ok\"" ] && has "$T/mail.log" "COMPLETO"'
ck "driver: a linha de base é a PRÓPRIA (1ª rodada; a do nó, intocada, nunca foi lida) e o arquivo retido pelo nó rodou (falha de propósito, está na lista) e o mac-only não" \
  eval 'has "$ST/logs/hetzner-nightly/'"$(date +%Y-%m-%d)"'.md" "primeira rodada completa" && cmp -s "$NODEBASE/last-complete.failed" "$T/nodebase.ref" && jq -r . "$ST/logs/hetzner-nightly/last-complete.failed" | grep -q "test_held_pii.py::test_held" && ! jq -r . "$ST/logs/hetzner-nightly/last-complete.failed" | grep -q "test_mac"'
age; dnight '"a", "b", "c", "d"'; S2=$SHA9
X="tests/test_set.py::test_x"
ck "driver, noite 2: c e d NOVAS viram pendentes (de $S1 para $S2), nada confirmado" test "$(jq -c '[.items,(.pending|map_values([.from,.to]))]' "$ST/wa-suite.confirmed")" = "[{},{\"$X[c]\":[\"$S1\",\"$S2\"],\"$X[d]\":[\"$S1\",\"$S2\"]}]"
age; dnight '"a", "b", "c", "e"'; S3=$SHA9
ck "driver, noite 3: c continua → CONFIRMADA ($S1..$S2, vista em $S3), d (flake) fora, e pendente; o arquivo é o que a order wa-suite-newfail --local lê" \
  test "$(jq -c '[(.items|map_values([.from,.to,.seen])),(.pending|keys),.main]' "$ST/wa-suite.confirmed")" = "[{\"$X[c]\":[\"$S1\",\"$S2\",\"$S3\"]},[\"$X[e]\"],\"$S3\"]"
cp "$ST/wa-suite.confirmed" "$T/antes3"; dnight '"a", "b", "e", "d"'
ck "driver: a MESMA noite de novo, sem o arquivo envelhecido (uma 2ª rodada manual no mesmo dia), não confirma nada: arquivo igual, e o dia gravado é o da noite" eval 'cmp -s "$ST/wa-suite.confirmed" "$T/antes3" && [ "$(jq -r .day "$ST/wa-suite.confirmed")" = "$(date +%Y-%m-%d)" ]'
mv "$ST/wa-suite.confirmed" "$ST/guardado"; mkdir "$ST/wa-suite.confirmed"; dnight '"a", "b"'
ck "driver: noite COMPLETA mas as confirmadas NÃO gravadas (arquivo ilegível) → rc 3 e o WARN, nunca em silêncio" eval '[ "$DRC" = 3 ] && has "$T/dout" "WARN: as regressões confirmadas NÃO foram atualizadas"'
rmdir "$ST/wa-suite.confirmed"; mv "$ST/guardado" "$ST/wa-suite.confirmed"
# (D2) a comparação da noite que NÃO é «ok»: .new vazio quer dizer «não sei», nunca «nenhuma falha nova» (gate r1)
BL="$ST/logs/hetzner-nightly/last-complete"; mkdir "$T/dateshim"
printf '#!/bin/sh\n[ "$*" = "-u +%%Y-%%m-%%dT%%H:%%M:%%SZ" ] && { [ "${T64T_DATE:-}" = vazio ] && exit 1; echo 2999-01-01T00:00:00Z; exit 0; }   # o T0 do driver: anda à frente, ou (T64T_DATE=vazio) o date falha; o nightly antepõe /usr/bin ao PATH e usa o date de verdade\nexec "%s" "$@"\n' "$(command -v date)" > "$T/dateshim/date"; chmod +x "$T/dateshim/date"
cmpst() { tail -n 1 "$J" | jq -r '[.verdict, .compare] | join(" ")'; }   # veredito e comparação que o nightly gravou na última linha do jsonl
refused() { [ "$DRC" = 3 ] && has "$T/dout" "WARN: as regressões confirmadas NÃO foram atualizadas: $1" && cmp -s "$ST/wa-suite.confirmed" "$T/antes"; }   # rc 3, o motivo dito, e as confirmadas (nem o dia) não andaram
age; cp "$ST/wa-suite.confirmed" "$T/antes"; printf 'garbage: isto nao e json\n' > "$BL.failed"; dnight '"a", "b", "e", "d"'
ck "driver: linha de base ILEGÍVEL → o nightly fecha COMPLETO com comparação indisponivel (.new VAZIO, linha de base avançada): rc 3 e o WARN com o estado, as confirmadas não andam (d, falha nova, não vira «nenhuma nova»)" \
  eval '[ "$(cmpst)" = "COMPLETO indisponivel" ] && refused "comparação desta noite = .indisponivel."'
dnight '"a", "b", "e", "d"'
ck "driver: na noite seguinte (linha de base refeita) a comparação volta a ser ok e as confirmadas andam: e (pendente) é confirmada, c sai" \
  eval '[ "$(cmpst)" = "COMPLETO ok" ] && [ "$DRC" = 0 ] && [ "$(jq -c ".items|keys" "$ST/wa-suite.confirmed")" = "[\"$X[e]\"]" ]'
age; cp "$ST/wa-suite.confirmed" "$T/antes"; dnight '"a", "b", "e", "d"' PATH="$T/dateshim:$PATH"
ck "driver: a última linha do jsonl é de ANTES desta rodada (ts < T0; aqui o relógio do driver anda à frente do nightly), comparação ok: o estado desta noite é «não sei» → rc 3 e o WARN" \
  eval '[ "$(cmpst)" = "COMPLETO ok" ] && refused "comparação desta noite = .não li."'
age; cp "$ST/wa-suite.confirmed" "$T/antes"; dnight '"a", "b", "e", "d"' PATH="$T/dateshim:$PATH" T64T_DATE=vazio
ck "driver: o date do driver falha (T0 vazio: sem relógio a guarda de ts ficaria aberta e qualquer linha passaria) → «não sei»: rc 3 e o WARN" eval '[ "$(cmpst)" = "COMPLETO ok" ] && refused "comparação desta noite = .não li."'
mv "$J" "$J.keep"; mkdir "$J"; age; cp "$ST/wa-suite.confirmed" "$T/antes"; dnight '"a", "b", "e", "d"'; rmdir "$J"; mv "$J.keep" "$J"
ck "driver: o jsonl não dá para ler (pasta no lugar: o nightly também não grava a linha) → «não sei»: rc 3 e o WARN" refused "comparação desta noite = .não li."
for e in failed new; do cp "$ST/logs/hetzner-nightly/$(date +%Y-%m-%d).$e" "$ST/logs/hetzner-nightly/2026-11-01.$e"; done   # os arquivos da «noite anterior» que a meta velha cita
printf '2026-11-01 @old000000\n' > "$BL.meta"; age; cp "$ST/wa-suite.confirmed" "$T/antes"; mkdir "$BL.failed.new"; dnight '"a", "b", "e"'   # pasta no lugar do .new: o mv da linha de base falha e a meta fica velha
ck "driver: o nightly NÃO avançou a linha de base (comparação ok, mas last-complete.meta é de outra noite): rc 3 e o WARN em vez de agir sobre a noite velha" \
  eval '[ "$(cmpst)" = "COMPLETO ok" ] && refused "last-complete.meta não é desta noite"'
find "$BL.failed.new" -delete
for h in "ausente:rm -f $BL.meta" "só com o dia:date +%Y-%m-%d > $BL.meta"; do age; cp "$ST/wa-suite.confirmed" "$T/antes"; dnight '"a", "b", "e"' T64T_MAILHOOK="${h#*:}"
  ck "driver: last-complete.meta ${h%%:*} (o e-mail do nightly a estraga depois de ele a gravar) → rc 3 e o WARN, nunca confirma com dia ou sha inventado" refused "last-complete.meta não é desta noite"
done
: > "$CITY/.gc/mini64-testes-noturnos.off"; N0=$(wc -l < "$J" | tr -d ' '); env GC_CITY_PATH="$CITY" bash "$DRV" > "$T/dout" 2>&1; DRC=$?
ck "driver: com a chave .off a noite sai PULADO (rc 0) sem rodar nada (o jsonl não ganha linha)" eval '[ "$DRC" = 0 ] && has "$T/dout" "PULADO" && [ "$(wc -l < "$J" | tr -d " ")" = "$N0" ]'
rm -f "$CITY/.gc/mini64-testes-noturnos.off"; ln -s /nao/existe "$CITY/.gc/mini64-testes-noturnos.off"; env GC_CITY_PATH="$CITY" HZN_WA_REPO="$T/nao-existe" HZN_NO_FETCH=1 bash "$DRV" > "$T/dout" 2>&1; DRC=$?
ck "driver: a chave .off que é um elo solto (o -e diz «não existe», mas o elo ESTÁ lá) também desliga: PULADO, rc 0, o jsonl não ganha linha" eval '[ "$DRC" = 0 ] && has "$T/dout" "PULADO" && [ "$(wc -l < "$J" | tr -d " ")" = "$N0" ]'

# ---- estática: a sintaxe que o mini roda (bash 3.2 do macOS, python 3.9 do Command Line Tools)
ck "python: os 3 .py parseiam com a gramática 3.9" "$P3" -I -c 'import ast, sys
for f in sys.argv[1:]:
    ast.parse(open(f, encoding="utf-8").read(), feature_version=(3, 9))' "$RUN" "$CNF" "$HERE/gtn_fastcollect.py"
if [ -n "${T64_B32:-}" ]; then for f in "$DRV" "$0"; do ck "bash 3.2.57 -n: $(basename "$f")" test -z "$("$T64_B32" -n "$f" 2>&1)"; done; fi
echo "── $((n - fails))/$n ok"; [ "$fails" = 0 ]
