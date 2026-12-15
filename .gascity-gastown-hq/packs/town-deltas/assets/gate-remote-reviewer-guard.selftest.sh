#!/usr/bin/env bash
# gate-remote-reviewer-guard.selftest.sh — ga-38g8fsw: os blocos de bash que os prompts do revisor remoto (mini 16 e MBP) mandam o modelo rodar PASSAM
# pelo remote-clone-guard.py na camada da SESSÃO do notebook (STRICT), instalado como na sessão do MBP.
#
# O BUG (14/12, ga-38g8fsw): a passada do prompt (bloco entre <!-- passada:begin --> e <!-- passada:end -->) foi barrada no MBP com «comando que não sei qual é (nome
# por variável, glob, $( ) ou alias)»; o revisor improvisou, não rodou as passadas, achou o drain vazio, terminou o turno e a tarefa só chegou no lembrete da Fase C,
# ~15 min depois do start. O gatilho medido NÃO é o $( ) (B=$(…) e D=$(…) passam sozinhos): é o padrão do `case` com ESPAÇO entre aspas, *"QUALITY GATE REVIEW"*): o guarda
# lê a palavra com espaço como «comando inteiro numa palavra só» (o ramo do env -S) e a relê como comando cujo nome é um glob. gate-remote-reviewer-poll.selftest.sh roda
# a passada com bd/gc falsos e nunca a passou pelo guarda; este roda o bloco REAL pelo guarda REAL. STRICT = o mesmo arquivo rodando de <raiz>/guard/ (layer_root() do guarda).
# Vale para TODO bloco ```bash dos dois prompts, não só a passada: um bloco novo que o guarda barra reprova aqui, antes de chegar ao MBP.
# O que NÃO prova: o guarda INSTALADO no MBP ser desta versão (o bundle o copia do repo) nem o modelo seguir o prompt. Exit 0 sse tudo passar.
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="${GATE_GUARD_SELFTEST_CITY_SRC:-$(cd "$SELF_DIR/../../.." && pwd)}"
GUARD_SRC="${GATE_GUARD_SELFTEST_GUARD:-$CITY_SRC/scripts/remote-clone-guard.py}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; echo "  FAIL $*" >> "$T/fails"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; }
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/gate-remote-reviewer-guard.XXXXXX")" && pwd -P)"; trap 'rm -rf "$T" 2>/dev/null || true' EXIT
[ -r "$GUARD_SRC" ] || { echo "FATAL: guarda não encontrado em $GUARD_SRC"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: sem python3"; exit 2; }

# o território do guarda é ~/gt-remote/git: um HOME de teste com um clone próprio (um arquivo .git basta) e a cópia do guarda onde o STRICT liga
HOME_T="$T/home"; OWN="$HOME_T/gt-remote/git/r/wt/own"
mkdir -p "$OWN" "$T/bundle/guard" "$T/hooks"; : > "$OWN/.git"
cp "$GUARD_SRC" "$T/bundle/guard/remote-clone-guard.py"; cp "$GUARD_SRC" "$T/hooks/remote-clone-guard.py"
STRICT_G="$T/bundle/guard/remote-clone-guard.py"

# guard_rc <arquivo com o texto do comando> <guarda.py> → RC (0 passa, 2 barra) e $T/err (a recusa); falhou/ilegível → RC 99, nunca «passa»
guard_rc() {
  RC=99
  python3 -I -c 'import json,sys; sys.stdout.write(json.dumps({"tool_name":"Bash","cwd":sys.argv[2],"tool_input":{"command":open(sys.argv[1]).read()}}))' "$1" "$OWN" > "$T/in.json" 2> "$T/err" || return 0
  ( cd "$OWN" && env -u RCG_ROOT HOME="$HOME_T" CLAUDE_PROJECT_DIR="$OWN" python3 -I "$2" < "$T/in.json" > "$T/out" 2> "$T/err" ); RC=$?
}
why() { grep -m1 'BLOQUEADO' "$T/err" | cut -c1-160; }
cmd_rc() { printf '%s\n' "$1" > "$T/cmd.sh"; guard_rc "$T/cmd.sh" "$2"; }

echo "== gate-remote-reviewer-guard.selftest (ga-38g8fsw) =="
echo "-- 1. os blocos bash dos prompts do 16 e do MBP passam pelo guarda STRICT"
for pair in "mini16:$CITY_SRC/agents/gate-reviewer-remote-mini16/prompt.template.md" "mbp:$CITY_SRC/agents/gate-reviewer-remote-mbp/prompt.template.md"; do
  n="${pair%%:*}"; f="${pair#*:}"
  [ -r "$f" ] || { bad "$n: prompt ilegível ($f)"; continue; }
  rm -f "$T/blk."*
  awk -v pre="$T/blk.$n." '/^```bash$/{k++; g=1; next} /^```$/{g=0} g{print > (pre k)}' "$f"
  nb=0
  for b in "$T/blk.$n."*; do
    [ -f "$b" ] || continue
    nb=$((nb+1)); sed 's/<[^>]*>/X/g' "$b" > "$T/blk.cur"   # <id-da-bead>, <arquivo>: marcador de lugar, não redirecionamento
    guard_rc "$T/blk.cur" "$STRICT_G"
    if [ "$RC" = "0" ]; then ok "$n: bloco bash #$nb passa pelo guarda STRICT"
    else bad "$n: bloco bash #$nb: guard STRICT recusou (rc $RC): $(why)"; fi
  done
  [ "$nb" -ge 1 ] && ok "$n: achei $nb bloco(s) bash para conferir" || bad "$n: nenhum bloco bash no prompt (a passada sumiu?)"
done

echo "-- 2. o guarda sob teste é mesmo o STRICT (um teste que passa com o guarda frouxo não prova nada)"
cmd_rc 'x=git; $x push origin HEAD:refs/heads/main' "$STRICT_G"
[ "$RC" = "2" ] && ok "STRICT barra comando com nome por variável (rc 2)" || bad "STRICT não barrou o nome por variável (rc $RC): o STRICT não está ligado e o passo 1 não prova nada"
cmd_rc 'x=git; $x push origin HEAD:refs/heads/main' "$T/hooks/remote-clone-guard.py"
[ "$RC" = "0" ] && ok "o MESMO arquivo fora de guard/ (modo servidor) deixa passar: o STRICT é o que a camada da sessão liga" || bad "modo servidor barrou o nome por variável (rc $RC): a diferença STRICT × servidor mudou"

echo "-- 3. os comandos de rotina do revisor também passam (controle: o STRICT não barra o trabalho normal)"
for c in 'bd list --assignee gate-reviewer-remote-mbp-adhoc-x --label type:quality-gate-verdict --json --limit 5' \
         'gc nudge drain --inject' \
         'git status --porcelain=v1 -z' \
         'cd "$(git rev-parse --show-toplevel)"' \
         'bd -C "/cidade" comment ga-vb1 "VERDICT: PASS
Summary: conferi o diff
Non-blocking findings: none"'; do
  cmd_rc "$c" "$STRICT_G"
  [ "$RC" = "0" ] && ok "passa no STRICT: $(printf '%s' "$c" | head -n1 | cut -c1-70)" || bad "STRICT recusou um comando de rotina (rc $RC): $(printf '%s' "$c" | head -n1 | cut -c1-70) — $(why)"
done

# o que reprovou, de novo, no fim: a saída longa deixa as linhas FAIL do passo 1 longe da cauda, e é a cauda que o repro-lock (--expect) e o gate leem
[ ! -s "$T/fails" ] || { echo "-- o que reprovou:"; cat "$T/fails"; }
trap - EXIT; rm -rf "$T" 2>/dev/null || true
echo "RESULT: PASS=$PASS FAIL=$FAIL${FAILED:+ ($FAILED )}"
[ "$FAIL" = "0" ] || exit 1
