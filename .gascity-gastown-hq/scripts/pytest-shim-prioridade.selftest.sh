#!/usr/bin/env bash
# pytest-shim-prioridade.selftest.sh — wa-nqckvvp.1 (Athos 17/12, opção B): o pytest do WORKER cede prioridade só no mini 64; o do REVISOR do gate não.
#
# Contents
#   O que prova · Grupo H (hermético) · Grupo R (pri de verdade) · Controles negativos · Como ler a saída
#
# O QUE PROVA: o atalho de pytest dos workers (scripts/pytest-shim/pytest-shim.sh) liga GATE_PYTEST_TASKPOLICY=on ao chamar o gate-pytest.sh quando `sysctl -n hw.memsize` diz >= 48 GiB (o 64);
#   o revisor chama o gate-pytest.sh direto, sem o atalho, e fica no padrão `off`; o 16 (17179869184) e toda leitura que não se sabe ler (falha, vazia, não numérica, longa demais) ficam sem prefixo.
# GRUPO H: o hermético. O taskpolicy é um stub que registra a chamada e faz exec, o sysctl é um stub: o caso diz se o prefixo foi PEDIDO ao python do worker (TP_CALL) e o log do gate diz "tp".
#   Roda em qualquer sistema. Casos: H1 worker no 64 · H2 revisor · H3 worker no 16 · H4 leitura do sysctl que não vale (7 formas; cada uma deixa "tp_why":"mem-desconhecida" no log, o 16 e o 64 não) e o limite
#   de 48 GiB (um byte a menos / exato) · H5 chave pytest-shim-prioridade.off · H6 valor já posto no ambiente vale (off no 64; on no 16) · H7 o que o atalho deixa passar (GC_PYTEST_SHIM=off, offload
#   desligado) roda o python de verdade, com rc 0, sem prefixo E sem o GATE_PYTEST_TASKPOLICY/TP_WHY no ambiente dele (um export posto antes do passe direto vazaria).
# GRUPO R: o pri de verdade (`ps -o pri=` do processo que roda o python do worker, com o taskpolicy REAL). Só no macOS com `taskpolicy -c utility` funcionando; sem isso, OU numa sessão já rebaixada
#   (o processo SEM taskpolicy já mede <= 26: o 20 do clamp e o ~31 do comum não se distinguem), sai «R PULADO», o resumo diz «AMBIENTE» e o rc é 97 (não é verde; mesmo molde do heavy-guard.selftest.sh,
#   que o lastro do Hetzner lê como «ambiente», não como vermelho). Compara FAIXAS, não igualdade: o pri decai sob carga (o 31 do processo comum vira 28 e o 20 do utility vira 18, medido em mini com
#   load > 100), então worker = 10..24 e revisor/16 = 27..45, faixas que nunca se tocam. Cada caso mede até 3 vezes (uma leitura atípica não reprova; um defeito reprova nas 3).
#   R0 o controle enxerga uma sessão rebaixada (este mesmo script rodado sob `taskpolicy -c utility` em modo SELFTEST_SO_CONTROLE diz baixo=1) · R1 worker no 64 (~20) · R2 revisor (~31) · R3 worker no 16 (~31) ·
#   R1 < R2 na MESMA sessão (o clamp tem de baixar o pri em relação ao processo comum de agora).
# CONTROLES NEGATIVOS (M1-M9): o atalho (ou o gate) alterado tem de reprovar o caso certo: sem o export · limite sempre verdadeiro · sem a guarda de tamanho · sem a chave · valor já posto ignorado ·
#   padrão do gate virado para `on` (o revisor perderia prioridade) · «não sei» tratado como 64 · export do prefixo posto ANTES do passe direto · sem a marca mem-desconhecida; M1r repete o M1 no pri de verdade.
# COMO LER A SAÍDA: «ok» / «FAIL» por caso e o resumo «N/M ok»; a última linha é SELFTEST OK (rc 0), SELFTEST FALHOU (rc 1) ou SELFTEST INCOMPLETO (rc 97, o grupo R não rodou). Sem modo verboso: a saída já é curta.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SHIMDIR="$HERE/pytest-shim"; GATE_REAL="$HERE/gate-pytest.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/pytest-shim-prioridade.XXXXXX")
trap 'find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
WA="$T/whatsapp_automation"; CITY="$T/city"; KEY="$CITY/.gc/mbp-offload.on"; OFFKEY="$CITY/.gc/pytest-shim-prioridade.off"
mkdir -p "$T/real" "$T/stubs" "$CITY/.gc/logs" "$WA/tests" "$T/mut"
( cd "$WA" && git init -q . ) 2>/dev/null; : > "$WA/tests/test_a.py"; : > "$T/force-local.txt"
# nada do ambiente de quem roda (um worker com o atalho ativo) entra no teste
unset GATE_PYTEST_TASKPOLICY GATE_PYTEST_TP_WHY GATE_PYTEST_PY GATE_PYTEST_LOG GATE_PYTEST_OFF_FILE GATE_PYTEST_TAG GATE_PYTEST_LOCAL_HINT GC_PYTEST_SHIM GC_PYTEST_SHIM_ACTIVE PYTEST_SHIM_GATE PYTEST_SHIM_PY PYTEST_SHIM_SYSCTL

# o python3 "de verdade" do worker: anota o pri do PRÓPRIO processo (o taskpolicy faz exec, então é o pid dele) e que foi chamado
cat > "$T/real/python3" <<'EOF'
#!/bin/sh
echo "PY_CALL" >> "$STUB_LOG"
echo "PY_TP=${GATE_PYTEST_TASKPOLICY:-}" >> "$STUB_LOG"; echo "PY_WHY=${GATE_PYTEST_TP_WHY:-}" >> "$STUB_LOG"
ps -o pri= -p $$ 2>/dev/null | tr -d ' ' > "$PRI_OUT"
exit 0
EOF
# taskpolicy de mentira (grupo H): registra a chamada e faz exec do resto, como o de verdade
cat > "$T/stubs/taskpolicy" <<'EOF'
#!/bin/sh
{ printf 'TP_CALL'; for a in "$@"; do printf ' [%s]' "$a"; done; echo; } >> "$TP_LOG"
[ "${1:-}" = "-c" ] || exit 64
shift 2
exec "$@"
EOF
printf '#!/bin/sh\necho MBP_CALL >> "$STUB_LOG"\nexit 0\n' > "$T/stubs/mbp-run"
chmod +x "$T/real/python3" "$T/stubs/taskpolicy" "$T/stubs/mbp-run"
sysctl_stub() { # <nome> <o que imprime> <rc>   → o sysctl de mentira; imprime com printf '%s' (sem escapar nada)
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\nexit %s\n' "$2" "$3" > "$T/stubs/$1"; chmod +x "$T/stubs/$1"; }
BIG=68719476736; SMALL=17179869184; LIMIT=51539607552
sysctl_stub s64 "$BIG" 0; sysctl_stub s16 "$SMALL" 0; sysctl_stub sfalha "" 1; sysctl_stub svazio "" 0; sysctl_stub stexto "abc" 0
sysctl_stub sespaco "68719476736 extra" 0; sysctl_stub sneg "-5" 0; sysctl_stub slimite "$LIMIT" 0; sysctl_stub sabaixo "$((LIMIT - 1))" 0
sysctl_stub slongo "$(printf '9%.0s' $(seq 1 400))" 0

export STUB_LOG="$T/stub.log" TP_LOG="$T/tp.log" PRI_OUT="$T/pri.out" GC_SESSION_NAME=selftest
SLOG="$CITY/.gc/logs/pytest-shim.jsonl"; GLOG="$CITY/.gc/logs/gate-pytest.jsonl"
fails=0; n=0
reset() { rm -f "$STUB_LOG" "$TP_LOG" "$PRI_OUT" "$SLOG" "$GLOG" "$OFFKEY"; : > "$STUB_LOG"; touch "$KEY"; }
check() { n=$((n+1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: esperado '$2', veio '$3'"; fails=$((fails+1)); fi; }
# o mutante TEM de errar: o valor bom não pode aparecer
caught() { n=$((n+1)); if [ "$2" != "$3" ]; then echo "ok   $1"; else echo "FAIL $1: o mutante NÃO foi pego (veio o valor bom '$3')"; fails=$((fails+1)); fi; }
tpn() { local c; c=$(grep -c 'TP_CALL.*real/python3' "$TP_LOG" 2>/dev/null); echo "${c:-0}"; }   # vezes que o taskpolicy envolveu o python do worker (a sonda do gate `true` não conta)
tpf() { tail -n 1 "$1" 2>/dev/null | sed -n 's/.*"tp":"\([a-z]*\)".*/\1/p'; }                       # o campo "tp" da última linha do log; ausente = vazio
# worker <shimdir> <gate> <sysctl> <caminho-extra> [VAR=valor ...]: `python3 -m pytest --lf tests/test_a.py` pelo atalho DE VERDADE (--lf: o gate roda AQUI, o MBP nem é chamado)
worker() { local sd=$1 gate=$2 sc=$3 pe=$4; shift 4
  ( cd "$WA" && env PATH="$sd/bin:$T/real:$pe/usr/bin:/bin" PYTEST_SHIM_CITY="$CITY" PYTEST_SHIM_GATE="$gate" PYTEST_SHIM_SYSCTL="$T/stubs/$sc" GATE_PYTEST_CITY="$CITY" \
      GATE_PYTEST_MBP_RUN="$T/stubs/mbp-run" GATE_PYTEST_FORCE_LOCAL_LIST="$T/force-local.txt" X=1 "$@" python3 -m pytest --lf tests/test_a.py >"$T/out" 2>"$T/err"; echo $? ); }
# reviewer <gate> <caminho-extra>: o revisor chama o gate-pytest.sh DIRETO, sem o atalho
reviewer() { local gate=$1 pe=$2
  ( cd "$WA" && env PATH="$T/real:$pe/usr/bin:/bin" GATE_PYTEST_PY="$T/real/python3" GATE_PYTEST_CITY="$CITY" GATE_PYTEST_MBP_RUN="$T/stubs/mbp-run" \
      GATE_PYTEST_FORCE_LOCAL_LIST="$T/force-local.txt" bash "$gate" -- --lf tests/test_a.py >"$T/out" 2>"$T/err"; echo $? ); }
ST="$T/stubs:"   # PATH com o taskpolicy de mentira na frente (`on` o acha pelo PATH)
tpw() { tail -n 1 "$1" 2>/dev/null | sed -n 's/.*"tp_why":"\([a-z-]*\)".*/\1/p'; }                  # o campo "tp_why" da última linha do log; ausente = vazio

# O CONTROLE do grupo R (gate-fix 1 da wa-nqckvvp.1): o pri de um processo SEM taskpolicy NESTA sessão. R1 só prova o clamp se ficar abaixo dele; numa sessão já rebaixada (pri 20 em tudo, como a do
# revisor que reprovou isto) o 20 do clamp é igual ao 20 do comum e o grupo não prova nada, nem reprova: pula, dizendo o porquê.
# Leitura do pri: vazio/ilegível (ps falhou) → não conta como leitura (hi segue 0 → NÃO é «sessão rebaixada»; o R2 reprova com as leituras à mostra, nunca pula calado);
# só leitura numérica < 27 em TODAS as tentativas diz «rebaixada». Para na 1ª leitura >= 27 (o caso normal custa 1 rodada).
TPREAL=/usr/sbin/taskpolicy; TP_REAL_OK=0
[ "$(uname)" = Darwin ] && [ -x "$TPREAL" ] && "$TPREAL" -c utility /usr/bin/true >/dev/null 2>&1 && TP_REAL_OK=1
AMB_HI=0; AMB_GOT=""
amb_pri() { local i p; AMB_HI=0; AMB_GOT=""
  for i in 1 2 3; do reset; reviewer "$GATE_REAL" "" >/dev/null; p=$(tr -d ' \n' < "$PRI_OUT" 2>/dev/null); AMB_GOT="$AMB_GOT ${p:-?}"
    case $p in ''|*[!0-9]*) continue ;; esac
    [ "$p" -gt "$AMB_HI" ] && AMB_HI=$p; [ "$AMB_HI" -ge 27 ] && break
  done; }
amb_baixo() { [ "$AMB_HI" -gt 0 ] && [ "$AMB_HI" -lt 27 ]; }   # a sessão já está rebaixada (nenhuma leitura chegou a 27)
# modo interno do R0: só mede o controle e diz o veredito (o R0 roda este mesmo script sob `taskpolicy -c utility`)
if [ -n "${SELFTEST_SO_CONTROLE:-}" ]; then amb_pri; if amb_baixo; then b=1; else b=0; fi; echo "CONTROLE hi=$AMB_HI baixo=$b"; exit 0; fi

# =============================== H. hermético: o prefixo foi pedido, ou não ===============================
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" s64 "$ST"); check "H1 worker no 64: rc do pytest" 0 "$rc"
check "H1 o python do worker rodou sob taskpolicy -c utility" 1 "$(tpn)"; grep -q 'TP_CALL \[-c\] \[utility\] \[.*real/python3\]' "$TP_LOG" 2>/dev/null; check "H1 com -c utility" 0 $?
check "H1 log do atalho: tp=on" on "$(tpf "$SLOG")"; check "H1 log do gate não foi tocado" "" "$(tpf "$GLOG")"; check "H1 64 que leu a memória: SEM tp_why" "" "$(tpw "$SLOG")"
reset; rc=$(reviewer "$GATE_REAL" "$ST"); check "H2 revisor: rc" 0 "$rc"; check "H2 revisor SEM taskpolicy" 0 "$(tpn)"; check "H2 revisor: tp=off" off "$(tpf "$GLOG")"
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" s16 "$ST"); check "H3 worker no 16: rc" 0 "$rc"; check "H3 worker no 16 SEM taskpolicy" 0 "$(tpn)"; check "H3 tp=off" off "$(tpf "$SLOG")"; check "H3 o 16 é deliberado: SEM tp_why (não se confunde com «não sei»)" "" "$(tpw "$SLOG")"
for s in sfalha svazio stexto sespaco sneg slongo; do
  reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" $s "$ST"); check "H4 sysctl '$s': o pytest roda (rc)" 0 "$rc"; check "H4 sysctl '$s' (não sei): SEM taskpolicy" 0 "$(tpn)"
  check "H4 sysctl '$s': tp=off" off "$(tpf "$SLOG")"; check "H4 sysctl '$s': tp_why=mem-desconhecida" mem-desconhecida "$(tpw "$SLOG")"; n=$((n+1)); if grep -qi -E 'expression|out of range|syntax error' "$T/err"; then echo "FAIL H4 sysctl '$s': ruído do shell no stderr: $(head -n 1 "$T/err")"; fails=$((fails+1)); else echo "ok   H4 sysctl '$s': stderr limpo"; fi
done
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" slimite "$ST"); check "H4 exatamente 48 GiB liga" 1 "$(tpn)"; check "H4 48 GiB exato: SEM tp_why" "" "$(tpw "$SLOG")"
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" sabaixo "$ST"); check "H4 um byte abaixo de 48 GiB não liga" 0 "$(tpn)"; check "H4 um byte abaixo: SEM tp_why (leu bem, é menor)" "" "$(tpw "$SLOG")"
reset; touch "$OFFKEY"; rc=$(worker "$SHIMDIR" "$GATE_REAL" s64 "$ST"); check "H5 chave pytest-shim-prioridade.off no 64: rc" 0 "$rc"; check "H5 SEM taskpolicy" 0 "$(tpn)"; check "H5 tp=off" off "$(tpf "$SLOG")"
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" s64 "$ST" GATE_PYTEST_TASKPOLICY=off); check "H6 off já posto vale no 64" 0 "$(tpn)"
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" s16 "$ST" GATE_PYTEST_TASKPOLICY=on); check "H6 on já posto vale (até no 16: quem pede explicitamente)" 1 "$(tpn)"
# passe direto (o atalho entrega o python de verdade ANTES de decidir prioridade): rc do python, o python rodou, SEM taskpolicy e SEM as variáveis do prefixo no ambiente dele (um export posto antes vazaria)
h7() { # <rótulo> <rc> : confere um passe direto já executado
  check "H7 $1: o python roda (rc)" 0 "$2"; check "H7 $1: SEM taskpolicy" 0 "$(tpn)"; grep -q PY_CALL "$STUB_LOG"; check "H7 $1: o python de verdade rodou" 0 $?
  grep -q '^PY_TP=.' "$STUB_LOG"; check "H7 $1: GATE_PYTEST_TASKPOLICY não vazou para o python" 1 $?; grep -q '^PY_WHY=.' "$STUB_LOG"; check "H7 $1: GATE_PYTEST_TP_WHY não vazou" 1 $?; }
reset; rc=$(worker "$SHIMDIR" "$GATE_REAL" s64 "$ST" GC_PYTEST_SHIM=off); h7 "GC_PYTEST_SHIM=off no 64" "$rc"
reset; rm -f "$KEY"; rc=$(worker "$SHIMDIR" "$GATE_REAL" s64 "$ST"); h7 "offload desligado no 64" "$rc"

# =============================== R. o pri de verdade, com o taskpolicy real ===============================
RANGE_OK=0; R_SKIP_WHY=""
if [ "$TP_REAL_OK" -ne 1 ]; then
  R_SKIP_WHY="sem macOS com 'taskpolicy -c utility' funcionando"
  echo "R PULADO: $R_SKIP_WHY — o pri 20 x 31 NÃO foi provado aqui (o grupo H provou só o pedido do prefixo)"
else
  amb_pri   # o controle desta sessão (vazio/ilegível → hi=0 → segue e o R2 reprova com as leituras; só leitura numérica < 27 em todas as tentativas pula)
  if amb_baixo; then
    R_SKIP_WHY="ambiente já rebaixado: o processo SEM taskpolicy mede pri $AMB_HI (leituras:$AMB_GOT), então o 20 do clamp e o ~31 do comum não se distinguem; rode fora de uma sessão com prioridade baixa"
    echo "R PULADO (ambiente ja rebaixado: pri $AMB_HI, leituras:$AMB_GOT): $R_SKIP_WHY"
  else
    RANGE_OK=1; PRI_GOOD=""
    pri_in() { # <rótulo> <lo> <hi> <cmd...>: roda o caso até 3x; passa na 1ª leitura dentro da faixa (e a deixa em PRI_GOOD); senão mostra as leituras
      local lab=$1 lo=$2 hi=$3 got="" p i; shift 3; PRI_GOOD=""
      for i in 1 2 3; do
        reset; "$@" >/dev/null; p=$(tr -d ' \n' < "$PRI_OUT" 2>/dev/null); got="$got ${p:-?}"
        case $p in ''|*[!0-9]*) continue ;; esac
        [ "$p" -ge "$lo" ] && [ "$p" -le "$hi" ] && { n=$((n+1)); PRI_GOOD=$p; echo "ok   $lab: pri $p na faixa $lo..$hi"; return 0; }
      done
      n=$((n+1)); echo "FAIL $lab: pri fora da faixa $lo..$hi (leituras:$got)"; fails=$((fails+1)); return 1; }
    # R0: o controle enxerga uma sessão rebaixada. O MESMO script, sob o taskpolicy de verdade, em modo SELFTEST_SO_CONTROLE (só mede e diz o veredito). Vazio/falha → leitura "?" → reprova (nunca passa calado).
    inner=$(SELFTEST_SO_CONTROLE=1 "$TPREAL" -c utility bash "$HERE/$(basename "$0")" 2>&1 | sed -n 's/^CONTROLE //p' | tail -n 1)
    case $inner in *baixo=1) v0=baixo=1 ;; *baixo=0) v0=baixo=0 ;; *) v0="?" ;; esac
    check "R0 sob taskpolicy o controle diz 'sessão rebaixada' (baixo=1; saída: '${inner:-vazia}')" "baixo=1" "$v0"
    pri_in "R1 worker no 64" 10 24 worker "$SHIMDIR" "$GATE_REAL" s64 "";  r1=$PRI_GOOD
    pri_in "R2 revisor" 27 45 reviewer "$GATE_REAL" "";                    r2=$PRI_GOOD
    pri_in "R3 worker no 16" 27 45 worker "$SHIMDIR" "$GATE_REAL" s16 ""
    # o clamp tem de BAIXAR o pri em relação ao processo comum desta mesma sessão (só conta se as duas leituras existem: o FAIL delas já foi dito acima)
    if [ -n "$r1" ] && [ -n "$r2" ]; then n=$((n+1)); if [ "$r1" -lt "$r2" ]; then echo "ok   R1 < R2 na mesma sessão (worker $r1 < revisor $r2)"; else echo "FAIL R1 < R2: worker $r1 não ficou abaixo do revisor $r2"; fails=$((fails+1)); fi; fi
    reset; worker "$SHIMDIR" "$GATE_REAL" s64 "" >/dev/null; check "R1 log do atalho: tp=on (taskpolicy real)" on "$(tpf "$SLOG")"
  fi
fi

# =============================== M. controles negativos ===============================
mutant_shim() { # <nome> <sed-expr>  → $T/mut/<nome>/ com o atalho alterado
  mkdir -p "$T/mut/$1"; cp -R "$SHIMDIR/bin" "$T/mut/$1/bin"; sed -e "$2" "$SHIMDIR/pytest-shim.sh" > "$T/mut/$1/pytest-shim.sh"; chmod +x "$T/mut/$1/pytest-shim.sh"
  cmp -s "$SHIMDIR/pytest-shim.sh" "$T/mut/$1/pytest-shim.sh" && { n=$((n+1)); fails=$((fails+1)); echo "FAIL mutante $1: o sed não mudou nada (o controle não controla)"; return 1; }; return 0; }
mutant_shim m1 's/export GATE_PYTEST_TASKPOLICY=on/:/' && { reset; worker "$T/mut/m1" "$GATE_REAL" s64 "$ST" >/dev/null; caught "M1 sem o export o worker no 64 fica sem prefixo (H1 reprova)" 1 "$(tpn)"; }
# M1r: o mesmo mutante no pri de VERDADE (só onde o grupo R rodou): sem o export o worker no 64 sai da faixa do clamp, então o R1 reprovaria de fato. Leitura vazia/ilegível reprova (não vira «pego»).
if [ "$RANGE_OK" -eq 1 ]; then reset; worker "$T/mut/m1" "$GATE_REAL" s64 "" >/dev/null; pm=$(tr -d ' \n' < "$PRI_OUT" 2>/dev/null)
  case $pm in ''|*[!0-9]*) n=$((n+1)); fails=$((fails+1)); echo "FAIL M1r: leitura do pri do mutante ilegível ('$pm')" ;;
    *) inb=0; [ "$pm" -ge 10 ] && [ "$pm" -le 24 ] && inb=1; caught "M1r sem o export o worker no 64 mede pri $pm, fora da faixa 10..24 do clamp (R1 reprova de verdade)" 1 "$inb" ;; esac
fi
mutant_shim m2 's/-ge "\$M64_MIN_MEM"/-ge 0/' && { reset; worker "$T/mut/m2" "$GATE_REAL" s16 "$ST" >/dev/null; caught "M2 limite sempre verdadeiro: o 16 ganha prefixo (H3 reprova)" 0 "$(tpn)"; }
mutant_shim m3 's/\[ \${#_mem} -le 15 \] && //' && { reset; worker "$T/mut/m3" "$GATE_REAL" slongo "$ST" >/dev/null; c=$(tpn); e=$(grep -c -i -E 'expression|out of range' "$T/err" 2>/dev/null)
  caught "M3 sem a guarda de tamanho a leitura de 400 dígitos liga o prefixo ou suja o stderr (H4 slongo reprova)" "0/0" "$c/${e:-0}"; }
mutant_shim m4 's/ \&\& \[ ! -f "\$CITY\/.gc\/pytest-shim-prioridade.off" \]//' && { reset; touch "$OFFKEY"; worker "$T/mut/m4" "$GATE_REAL" s64 "$ST" >/dev/null; caught "M4 sem a chave o prefixo não desliga (H5 reprova)" 0 "$(tpn)"; }
mutant_shim m5 's/\[ -z "\${GATE_PYTEST_TASKPOLICY:-}" \] \&\& //' && { reset; worker "$T/mut/m5" "$GATE_REAL" s64 "$ST" GATE_PYTEST_TASKPOLICY=off >/dev/null; caught "M5 valor já posto ignorado: o off explícito perde (H6 reprova)" 0 "$(tpn)"; }
mutant_shim m7 's/|| _mem=""/|| _mem=99999999999999/' && { reset; worker "$T/mut/m7" "$GATE_REAL" sfalha "$ST" >/dev/null; caught "M7 «não sei» tratado como 64: sysctl que falha liga o prefixo (H4 sfalha reprova)" 0 "$(tpn)"; }
# M8: o export posto ANTES do passe direto (logo depois do LOG=): o python entregue por GC_PYTEST_SHIM=off recebe o prefixo no ambiente (H7 reprova; o taskpolicy em si não é chamado, então só o ambiente denuncia)
mutant_shim m8 '/^LOG=/a\
export GATE_PYTEST_TASKPOLICY=on' && { reset; worker "$T/mut/m8" "$GATE_REAL" s64 "$ST" GC_PYTEST_SHIM=off >/dev/null; caught "M8 export antes do passe direto: o python direto herda o prefixo (H7 reprova)" 0 "$(grep -c '^PY_TP=on' "$STUB_LOG")"; }
# M9: sem a marca de «não sei»: um 64 que não lê a memória volta a parecer o 16 deliberado no log (H4 reprova)
mutant_shim m9 's/export GATE_PYTEST_TP_WHY=mem-desconhecida/:/g' && { reset; worker "$T/mut/m9" "$GATE_REAL" sfalha "$ST" >/dev/null; caught "M9 sem a marca mem-desconhecida (H4 sfalha reprova)" mem-desconhecida "$(tpw "$SLOG")"; }
mkdir -p "$T/mut/m6"; sed -e 's/GATE_PYTEST_TASKPOLICY:-off/GATE_PYTEST_TASKPOLICY:-on/' "$GATE_REAL" > "$T/mut/m6/gate-pytest.sh"
if cmp -s "$GATE_REAL" "$T/mut/m6/gate-pytest.sh"; then n=$((n+1)); fails=$((fails+1)); echo "FAIL mutante m6: o sed não mudou nada (o controle não controla)"
else reset; reviewer "$T/mut/m6/gate-pytest.sh" "$ST" >/dev/null; caught "M6 padrão do gate virado para on: o revisor perde prioridade (H2 reprova)" 0 "$(tpn)"; fi

echo "---"; echo "$((n-fails))/$n ok"
# pulado NÃO é verde (mesmo molde do heavy-guard.selftest.sh): o grupo R sem rodar diz AMBIENTE e sai 97; reprovação (rc 1) vale mais que o pulo
[ "$RANGE_OK" -eq 1 ] || echo "AMBIENTE: o grupo R (pri medido de verdade) NÃO rodou aqui — $R_SKIP_WHY"
if [ $fails -ne 0 ]; then echo "SELFTEST FALHOU ($fails)"; exit 1; fi
[ "$RANGE_OK" -eq 1 ] && { echo "SELFTEST OK"; exit 0; }
echo "SELFTEST INCOMPLETO (grupo R pulado: o pri 20 x 31 NÃO foi provado aqui; rc 97 = ambiente, não verde)"; exit 97
