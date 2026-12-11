#!/usr/bin/env bash
# gate-guard-ga-17pqrgg-fetch-lock-pid-mutants.selftest.sh — ga-17pqrgg: prova que os testes da confirmação do pid do dono do trinco do
# gate_fetch_origin PODEM falhar. Cada mutante desfaz UMA decisão do conserto numa cópia do guard e os testes dos alvos, rodados contra a
# cópia (GATE_GUARD_SUT) e só no grupo indicado, têm de falhar nas afirmações que a tabela nomeia; o controle é a cópia SEM mutação, que
# tem de passar os três testes inteiros. Três suítes: cut (o teste travado, gate-guard-ga-17pqrgg-fetch-lock-pid-cut), verify (as decisões,
# gate-guard-ga-17pqrgg-fetch-lock-pid-verify) e owner (o do ga-91qjup8, que também vê o conserto). Os textos do guard que os mutantes miram
# ficam AQUI, não nos testes, para a trava do teste não depender deles.
# Cada linha da tabela: nome@@alvos (suite:grupo separados por +)@@ids que têm de falhar (separados por vírgula)@@trecho do guard (1
# ocorrência exata)@@substituição. Uma linha com trecho vazio é o controle (cópia sem mudança) e roda a suíte inteira. Vários trechos numa
# linha: separados por %% (trechos e substituições na mesma ordem, cada trecho 1 ocorrência).
# A leitura estrita (read: sem fim de linha = não gravado) e a confirmação do 2º sh pegam a gravação cortada CADA UMA sozinha: são duas camadas,
# e por isso nenhum mutante tira só uma delas dos ids de corte (o digits-only tira as duas; unconfirmed e mismatch são só da confirmação).
# Mutante «b32-…»: só o bash 3.2 o distingue do código certo (o vazamento do buffer de um echo cortado é DELE: ver o cabeçalho do verify).
# Onde o bash do dono (/bin/bash, ou GATE_PIDVERIFY_OWNER_BASH) não é 3.x ele NÃO é medido: sai dito como AMBIENTE e o exit é 97
# («não verifiquei tudo», não verde; o mbp-run.sh lê 96..99 como «rode local», no mini).
# Exit 0 iff os controles passam e todo mutante é pego. Roda no bash 3.2 do mini e no 5.x do nó (precisa de python3).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0; SKIP=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
# vazio/falhou → o bash do dono não responde a --version: não vale como 3.x (os «b32-» não são medidos, e o exit diz 97)
OWNER_SH="${GATE_PIDVERIFY_OWNER_BASH:-/bin/bash}"
if "$OWNER_SH" --version 2>/dev/null | head -1 | grep -q 'version 3\.'; then HAVE_B32=1; else HAVE_B32=0; fi

echo "== gate-guard-ga-17pqrgg-fetch-lock-pid-mutants.selftest (ga-17pqrgg) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 1; }
CUT_T="$SELF_DIR/gate-guard-ga-17pqrgg-fetch-lock-pid-cut.selftest.sh"
VERIFY_T="$SELF_DIR/gate-guard-ga-17pqrgg-fetch-lock-pid-verify.selftest.sh"
OWNER_T="$SELF_DIR/gate-guard-ga-91qjup8-fetch-lock-owner.selftest.sh"
for f in "$CUT_T" "$VERIFY_T" "$OWNER_T"; do [ -f "$f" ] || { echo "FATAL: missing $f"; exit 1; }; done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-17pqrgg-mut.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$WORK" in /?*) ;; *) echo "FATAL: unusable scratch path '$WORK'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$WORK" >/dev/null 2>&1; then safe-clean "$WORK" >/dev/null 2>&1
  else
    find "${WORK:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${WORK:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $WORK)"
  fi
}
trap finish EXIT

cat > "$WORK/mutants.txt" <<'TABLE_EOF'
none@@@@@@@@
digits-only@@cut:cut+verify:unconfirmed+verify:mismatch+verify:fallback-cut@@cut-no-wrong-pid-lock,cut-logged,cut-sibling-survives,unconfirmed-no-lock,mismatch-no-lock,fallback-cut-no-lock@@if [ "$_pid" != "$$" ]; then sh -c 'echo $PPID' 2>/dev/null | { read -r _p; [ "$_p" = "$_pid" ]; } || _pid=""; fi%%_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || _pid=""@@true%%_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || true
no-dollar-dollar@@verify:fallback+owner:shfail@@fallback-held-with-dollar-dollar,owner-sh-fails@@if [ "$_pid" != "$$" ]; then sh -c@@if true; then sh -c
trust-unconfirmed@@verify:unconfirmed+verify:mismatch@@unconfirmed-no-lock,mismatch-no-lock@@} || _pid=""; fi@@} || true; fi
compare-nonempty@@verify:mismatch@@mismatch-no-lock@@[ "$_p" = "$_pid" ]@@[ -n "$_p" ]
confirm-in-comsub@@cut:ctl+owner:owner@@ctl-own-pid-held,owner-pid@@sh -c 'echo $PPID' 2>/dev/null | { read -r _p; [ "$_p" = "$_pid" ]; } || _pid=""@@{ _p=$(sh -c 'echo $PPID' 2>/dev/null); [ "$_p" = "$_pid" ]; } || _pid=""
unreadable-is-mine@@verify:unreadable@@unreadable-no-lock,unreadable-logged@@_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || _pid=""@@_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || _pid="$$"
unreadable-aborts@@verify:unreadable@@unreadable-no-lock,unreadable-logged@@_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || _pid=""@@_pid=""; read -r _pid 2>/dev/null < "$_lock/pid"
b32-readback-comsub@@verify:fallback-cut@@fallback-cut-no-lock,fallback-cut-logged@@_pid=""; read -r _pid 2>/dev/null < "$_lock/pid" || _pid=""@@_pid=$(cat "$_lock/pid" 2>/dev/null || echo "")
release-removed@@cut:cut+verify:unconfirmed@@cut-no-wrong-pid-lock,unconfirmed-no-lock@@rm -f "$_lock/pid" 2>/dev/null || true; rmdir "$_lock" 2>/dev/null || true@@true
nopid-holds@@cut:cut@@cut-sibling-survives@@break ;;                                  # _held stays 0: the end of this fetch releases nothing@@_held=1; break ;;
nopid-silent@@cut:cut+verify:unconfirmed+verify:mismatch+verify:fallback-cut+verify:unreadable@@cut-logged,unconfirmed-logged,mismatch-logged,fallback-cut-logged,unreadable-logged@@if declare -F log >/dev/null 2>&1; then log "FETCH-LOCK-NOPID rig=$_rig branch=$_br lock=$_lock: the owner pid did not land whole (empty, cut or not this process'); fetching without the lock"; fi@@true
TABLE_EOF

# mut.py <guard> <table> <outdir>: one mutated copy per table line (an empty trecho = an unchanged copy); prints "name TAB targets TAB ids";
# exit 3 when a trecho is not in the guard exactly once (the mutation would not apply, or would apply twice) or a copy does not parse
cat > "$WORK/mut.py" <<'PY_EOF'
import subprocess, sys
guard, table, outdir = sys.argv[1:4]
text = open(guard, encoding="utf-8").read()
bad = 0
for raw in open(table, encoding="utf-8").read().splitlines():
    if not raw.strip() or raw.startswith("#"):
        continue
    name, targets, ids, anchor, repl = raw.split("@@")
    anchors = anchor.split("%%") if anchor else []
    repls = repl.split("%%") if anchor else []
    if len(anchors) != len(repls):
        sys.stderr.write("mutant %s: %d trechos but %d substituições\n" % (name, len(anchors), len(repls)))
        bad += 1
        continue
    wrong = [a for a in anchors if text.count(a) != 1]
    if wrong:
        sys.stderr.write("mutant %s: the trecho is in the guard %d times, not once: %s\n" % (name, text.count(wrong[0]), wrong[0]))
        bad += 1
        continue
    mutated = text
    for a, r in zip(anchors, repls):
        mutated = mutated.replace(a, r)
    if anchor and mutated == text:
        sys.stderr.write("mutant %s: identical to the guard (the mutation did not change anything)\n" % name)
        bad += 1
        continue
    path = "%s/%s.sh" % (outdir, name)
    open(path, "w", encoding="utf-8").write(mutated)
    parse = subprocess.run(["bash", "-n", path], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if parse.returncode != 0 or parse.stdout:
        sys.stderr.write("mutant %s: the copy does not parse (bash -n): %s\n" % (name, parse.stdout.decode()[:200]))
        bad += 1
        continue
    print("%s\t%s\t%s" % (name, targets, ids))
sys.exit(3 if bad else 0)
PY_EOF

mkdir -p "$WORK/out"
python3 -I "$WORK/mut.py" "$GUARD" "$WORK/mutants.txt" "$WORK/out" > "$WORK/manifest.txt" 2> "$WORK/mut.err"
if [ "$?" -ne 0 ]; then bad "the mutants could not be built: $(tr '\n' '|' < "$WORK/mut.err" | cut -c1-300)"; echo "pass=$PASS fail=$FAIL"; exit 1; fi

# one test of one suite, on one copy of the guard, only in one group (all = the whole test); leaves its RESULTADO line in T_RES, the rc in T_RC
# and the ids that failed in T_FAILED
run_target() { # run_target <copy> <suite> <group>
  local sut="$1" suite="$2" group="$3" file="" envname="" out=""
  case "$suite" in
    (cut) file="$CUT_T"; envname=GATE_PIDCUT_ONLY ;;
    (verify) file="$VERIFY_T"; envname=GATE_PIDVERIFY_ONLY ;;
    (owner) file="$OWNER_T"; envname=GATE_LOCKOWNER_ONLY ;;
    (*) T_RC=99; T_RES=""; T_FAILED=""; return ;;
  esac
  if [ "$group" = all ]; then out=$(env GATE_GUARD_SUT="$sut" bash "$file" 2>&1); else out=$(env GATE_GUARD_SUT="$sut" "$envname=$group" bash "$file" 2>&1); fi
  T_RC=$?
  T_RES=$(printf '%s\n' "$out" | grep '^RESULTADO ' | tail -1)
  T_FAILED=${T_RES#*: }
}

# the control: the unmutated copy passes the three tests whole
for suite in cut verify owner; do
  run_target "$WORK/out/none.sh" "$suite" all
  if [ "$T_RC" -eq 0 ] && [ "${T_RES#RESULTADO falhas=0 }" != "$T_RES" ]; then ok "control '$suite': the unmutated copy passes the whole test ($T_RES)"
  else bad "control '$suite': the unmutated copy must pass, got rc=$T_RC [$T_RES]"; fi
done

# a mutant: the tests of its targets, on its copy; every id the table names has to be among the ones that failed
while IFS="$(printf '\t')" read -r name targets want; do
  [ "$name" != none ] || continue
  failed=""; unseen=""; missing=""
  case "$name" in (b32-*) if [ "$HAVE_B32" -ne 1 ]; then echo "  AMBIENTE mutant '$name' NOT measured: the owner shell ($OWNER_SH) is not a bash 3.x, and the leak it catches exists only there"; SKIP=$((SKIP+1)); continue; fi ;; esac
  for pair in $(printf '%s' "$targets" | tr '+' ' '); do
    run_target "$WORK/out/$name.sh" "${pair%%:*}" "${pair#*:}"
    if [ -z "$T_RES" ]; then unseen="$unseen $pair"; fi
    failed="$failed $T_FAILED"
  done
  if [ -n "$unseen" ]; then bad "mutant '$name': no RESULTADO line from${unseen} (the test did not run to the end)"; continue; fi
  for id in $(printf '%s' "$want" | tr ',' ' '); do
    case " $failed " in (*" $id "*) ;; (*) missing="$missing $id" ;; esac
  done
  if [ -z "$missing" ]; then ok "mutant '$name' is caught: failed$(printf '%s' "$failed" | tr -s ' ' | cut -c1-200)"
  else bad "mutant '$name' SURVIVED in${missing} (what failed: $(printf '%s' "$failed" | tr -s ' ' | cut -c1-200))"; fi
done < "$WORK/manifest.txt"

echo "pass=$PASS fail=$FAIL skipped=$SKIP"
[ "$FAIL" -eq 0 ] || exit 1
[ "$SKIP" -eq 0 ] || { echo "AMBIENTE: $SKIP mutant(s) not measured (no bash 3.x as the owner shell here): exit 97 = not verified, not green; run it where /bin/bash is 3.2 (the mini)"; exit 97; }
