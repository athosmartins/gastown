#!/usr/bin/env bash
# story-delivery-pending-restart-read-failure.test.sh — ga-oboc1t5 (achado RARO do gate em ga-4js5ffz).
#
## Contents
#   O bug · Como a falha é injetada · O que cada bloco prova
#
# O bug (a família "erro vira vazio"): a re-conferência de uma retenção delivery:pending-restart
# (task_pending_restart_reconfirm e os dois ajudantes que ela chama) lê campos do comentário de retenção
# com `jq ... || true`. Quando o jq NÃO RESPONDE (o processo não sobe), o valor vira VAZIO — e vazio, ali,
# quer dizer "limpo": FRESH_FAIL vazio = nenhum daemon falhou, GUARDED vazio = nenhum daemon a provar. Uma
# retenção que devia continuar presa é solta só pela prova do job. Segunda face: o reconfirm decide "hold"
# pelo TEXTO do motivo (`whys` não vazio); um ajudante que não respondeu nada (morreu no meio) deixa o
# motivo vazio, e com outra retenção da mesma bead liberando, o conjunto solta.
#
# Como a falha é injetada: um `jq` falso no PATH delega ao jq real, exceto a chamada de número N, que sai
# rc 1 sem nenhuma saída (o que o shell vê quando o processo não sobe). A varredura roda o reconfirm uma
# vez contando as chamadas de jq e depois uma vez por chamada, com ELA falhando. Não nomeia nenhum campo
# nem o texto de nenhum filtro: vale para qualquer forma que o conserto dê às leituras, e pega também as
# leituras irmãs.
#
#   S1..S6  mundo que dá HOLD sem falha: nenhuma falha de UMA chamada de jq pode virar release.
#   C1..C2  controles: sem falha, o job carregado (e o job + daemon fresco) continuam liberando.
#   E1      ajudante do job morre (HOME e LAUNCH_AGENTS_DIR sem valor sob set -u) + outra retenção libera → hold.
#   E2      ajudante do job responde VAZIO numa retenção e libera na outra → hold (o caso do achado).
#   E3      ajudante do daemon responde VAZIO numa retenção e libera na outra → hold.
#   E4      prova do daemon de uma retenção de job responde VAZIO, a outra retenção libera → hold.
#   E5      resposta que não é "hold|" nem "release|" continua sendo hold (regressão).
#   E0      controle: os mesmos ajudantes liberando em todas as retenções → release.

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

REAL_JQ="$(command -v jq)" || { echo "FATAL: no jq on PATH"; exit 1; }
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
RT="$T/runtime"
git init -q -b main "$RT" >/dev/null 2>&1
( cd "$RT" && echo a > f && git add f \
    && GIT_AUTHOR_DATE="1796000000 +0000" GIT_COMMITTER_DATE="1796000000 +0000" git commit -q -m base \
    && echo b >> f && git add f \
    && GIT_AUTHOR_DATE="1796000100 +0000" GIT_COMMITTER_DATE="1796000100 +0000" git commit -q -m "fix(ga-x): merge one" ) >/dev/null 2>&1
SHA1="$(git -C "$RT" rev-parse HEAD)"
E_AFTER=1796002000   # processo iniciado depois do merge → fresco
E_STALE=1796000050   # processo iniciado antes do merge → velho

# launchd falso: rc 0 se $LC/loaded/<rótulo> existe, senão rc 113
LC="$T/lc"; mkdir -p "$LC/loaded" "$T/LaunchAgents" "$T/bin"
cat > "$T/launchctl" <<'L'
#!/usr/bin/env bash
[ "$1" = "list" ] && [ -e "$LC_DIR/loaded/$2" ] && { echo '{ "Label" = "'"$2"'"; };'; exit 0; }
echo "Could not find service \"$2\" in domain for port" >&2; exit 113
L
chmod +x "$T/launchctl"
export LC_DIR="$LC" LAUNCH_AGENTS_DIR="$T/LaunchAgents" LAUNCHCTL_BIN="$T/launchctl"
install_job() { : > "$T/LaunchAgents/$1.plist"; }
load_job()    { : > "$LC/loaded/$1"; }
reset_world() { rm -f "$T/LaunchAgents"/* "$LC/loaded"/*; export PROBE_REPLY=""; }

# jq falso (ver o cabeçalho): a chamada de número $JQ_FAIL_AT sai rc 1 sem saída; JQ_FAIL_AT=0 só conta.
cat > "$T/bin/jq" <<'J'
#!/usr/bin/env bash
n=$(( $(cat "$JQ_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$JQ_COUNT"
[ "$n" = "${JQ_FAIL_AT:-0}" ] && exit 1
exec "$REAL_JQ" "$@"
J
chmod +x "$T/bin/jq"

# retenção JOB_NOT_INSTALLED no formato do quality-gate-dispatcher (ga-l7n3v)
#   job_hold <rótulos> [<guarded> [<fresh_fail> [<also>]]]
job_hold() {
  local labels="$1" guarded="${2:-}" ff="${3:-}" also="${4:-OK}" reason
  reason="scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — missing from $T/LaunchAgents: $labels — AND ALSO ($also): x"
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$SHA1) — but NOT closing (ga-l7n3v): daemon verification JOB_NOT_INSTALLED — x" \
    "" "VERDICT=JOB_NOT_INSTALLED" "AFFECTED=" "RESTARTED=" "FRESH_FAIL=$ff" "GUARDED=$guarded" "GUARDED_OWN=$guarded" \
    "REASON=$reason"
}
guarded_hold() {  # NEEDS_GUARDED_RESTART do daemon com.t.d
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$SHA1) — but NOT closing (ga-l7n3v): daemon verification NEEDS_GUARDED_RESTART — x" \
    "" "VERDICT=NEEDS_GUARDED_RESTART" "GUARDED=com.t.d" "GUARDED_OWN=com.t.d" "GUARDED_SYMBOL_CONFIRMED=" "GUARDED_SYMBOL_NOT_COMPUTED="
}
comments_json() {  # um comentário por argumento
  local a="[]" t
  for t in "$@"; do a="$(printf '%s' "$a" | "$REAL_JQ" -c --arg t "$t" '. + [{"author":"gate","created_at":"2026-12-17T10:00:00Z","text":$t}]')"; done
  printf '%s' "$a"
}

# fakes do ambiente
BD_STORE_OUT=""
bd() { case "$*" in *" comments "*--json*) printf '%s' "$BD_STORE_OUT" ;; esac; return 0; }
get_runbook_field() { case "$2" in runtime_dir) printf '%s\n' "$RT" ;; extra_runtime_roots) : ;; esac; }
GC_CITY="$T/city"; mkdir -p "$GC_CITY"
cat > "$T/helper.sh" <<'H'
#!/usr/bin/env bash
printf 'PROBE_LSTART=%s\n' "$PROBE_REPLY"
H
HELPER="$T/helper.sh"
reconfirm() { task_pending_restart_reconfirm "$T/store" ga-x "$HELPER"; }

# fakes dos ajudantes: sem resposta / lixo na retenção 1, release nas demais. Ficam em funções de topo e são só
# CHAMADAS dentro de $(...): o parser do bash 3.2 (/bin/bash do macOS) recusa `case ... esac` dentro de $(...).
fake_answer_empty_first()   { if [ "$2" = 1 ]; then return 0; fi; echo "release|com.t.d: fresh"; }
fake_answer_garbage_first() { if [ "$2" = 1 ]; then echo "lixo sem prefixo"; else echo "release|com.t.d: fresh"; fi; }
fake_answer_release()       { echo "release|com.t.job: ok"; }

# reconfirm com a K-ésima chamada de jq falhando (K=0: só conta; o total fica em $T/jq.count)
run_faulted() {
  rm -f "$T/jq.count"
  ( export PATH="$T/bin:$PATH" JQ_COUNT="$T/jq.count" JQ_FAIL_AT="$1" REAL_JQ; hash -r; reconfirm )
}
# sweep <nome>: o mundo montado dá HOLD sem falha; nenhuma falha de UMA chamada de jq pode virar release
sweep() {
  local name="$1" r n k rel="" last=""
  r="$(run_faulted 0)"; n="$(cat "$T/jq.count" 2>/dev/null || echo 0)"
  case "$r" in hold\|*) ;; *) nok "$name: o mundo sem falha não deu hold (premissa do teste)" "$r"; return ;; esac
  if [ "$n" -lt 3 ]; then nok "$name: só $n chamadas de jq contadas (a varredura não está cobrindo o reconfirm)"; return; fi
  for k in $(seq 1 "$n"); do
    r="$(run_faulted "$k")"
    case "$r" in release\|*) rel="$rel #$k"; last="$r" ;; esac
  done
  if [ -z "$rel" ]; then ok "$name: nenhuma das $n chamadas de jq, falhando sozinha, soltou a retenção"
  else nok "$name: a falha da(s) chamada(s) de jq$rel de $n virou release (erro lido como vazio/limpo)" "$last"; fi
}

# ── S1: FRESH_FAIL não vazio — a leitura dele falha ─────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job '' com.t.d)")"
sweep "S1 job carregado, mas a retenção lista FRESH_FAIL=com.t.d"

# ── S2: GUARDED não vazio contradizendo 'AND ALSO (OK)' — a leitura dele falha ──────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job com.t.d '' OK)")"
sweep "S2 job carregado, mas a retenção lista GUARDED=com.t.d e diz AND ALSO (OK)"

# ── S3: job carregado + daemon velho na MESMA retenção — a releitura do GUARDED falha ───
reset_world; install_job com.t.job; load_job com.t.job; export PROBE_REPLY="com.t.d=$E_STALE"
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job com.t.d '' NEEDS_GUARDED_RESTART)")"
sweep "S3 job carregado + daemon com.t.d velho na mesma retenção"

# ── S4: retenção só de daemon, daemon velho ─────────────────────────────────────────────
reset_world; export PROBE_REPLY="com.t.d=$E_STALE"
BD_STORE_OUT="$(comments_json "$(guarded_hold)")"
sweep "S4 retenção de daemon, com.t.d velho"

# ── S5: job não carregado (launchd rc 113) ──────────────────────────────────────────────
reset_world; install_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)")"
sweep "S5 plist instalado mas launchd não conhece o job"

# ── S6: duas retenções (job carregado + daemon velho) ───────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job; export PROBE_REPLY="com.t.d=$E_STALE"
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(guarded_hold)")"
sweep "S6 job carregado + retenção de daemon com daemon velho"

# ── C1/C2: controles (sem falha, o que deve liberar libera) ─────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)")"
r="$(reconfirm)"
case "$r" in release\|*com.t.job*) ok "C1 job instalado e carregado → release" ;; *) nok "C1 o controle do job não liberou" "$r" ;; esac
export PROBE_REPLY="com.t.d=$E_AFTER"
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(guarded_hold)")"
r="$(reconfirm)"
case "$r" in release\|*com.t.job*com.t.d*|release\|*com.t.d*com.t.job*) ok "C2 job carregado + daemon fresco → release com as duas provas" ;; *) nok "C2 o controle job+daemon não liberou" "$r" ;; esac

# ── E1: o ajudante do job MORRE (set -u + HOME/LAUNCH_AGENTS_DIR sem valor) ─────────────
reset_world; install_job com.t.job; load_job com.t.job; export PROBE_REPLY="com.t.d=$E_AFTER"
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(guarded_hold)")"
r="$( unset HOME LAUNCH_AGENTS_DIR; reconfirm )"
case "$r" in hold\|*) ok "E1 ajudante do job morreu numa retenção, a outra liberava → hold" ;; *) nok "E1 retenção cujo ajudante morreu foi descartada e a outra soltou a bead" "$r" ;; esac

# ── E2/E3/E4/E5/E0: ajudantes trocados por fakes que respondem vazio / lixo / release ───
reset_world
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(job_hold com.t.job2)")"
r="$( task_pending_restart_job_state() { fake_answer_empty_first "$@"; }; reconfirm )"
case "$r" in hold\|*) ok "E2 job_state sem resposta na retenção 1, release na 2 → hold" ;; *) nok "E2 resposta VAZIA do job_state foi descartada e a retenção 2 soltou a bead" "$r" ;; esac

BD_STORE_OUT="$(comments_json "$(guarded_hold)" "$(guarded_hold)")"
r="$( task_pending_restart_guarded_state() { fake_answer_empty_first "$@"; }; reconfirm )"
case "$r" in hold\|*) ok "E3 guarded_state sem resposta na retenção 1, release na 2 → hold" ;; *) nok "E3 resposta VAZIA do guarded_state foi descartada e a retenção 2 soltou a bead" "$r" ;; esac

reset_world; install_job com.t.job; install_job com.t.job2; load_job com.t.job; load_job com.t.job2
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job com.t.d '' NEEDS_GUARDED_RESTART)" "$(job_hold com.t.job2)")"
r="$( task_pending_restart_guarded_state() { fake_answer_empty_first "$@"; }; reconfirm )"
case "$r" in hold\|*) ok "E4 prova do daemon (retenção de job+daemon) sem resposta, a outra retenção libera → hold" ;; *) nok "E4 resposta VAZIA da prova do daemon foi descartada e a outra retenção soltou a bead" "$r" ;; esac

BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(job_hold com.t.job2)")"
r="$( task_pending_restart_job_state() { fake_answer_garbage_first "$@"; }; reconfirm )"
case "$r" in hold\|*) ok "E5 resposta que não é hold|/release| → hold" ;; *) nok "E5 resposta sem prefixo liberou a bead" "$r" ;; esac

r="$( task_pending_restart_job_state() { fake_answer_release "$@"; }; reconfirm )"
case "$r" in release\|*) ok "E0 os mesmos fakes liberando em todas as retenções → release (a correção não segura tudo)" ;; *) nok "E0 controle: tudo liberou mas o resultado não foi release" "$r" ;; esac

echo ""
echo "story-delivery-pending-restart-read-failure.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
