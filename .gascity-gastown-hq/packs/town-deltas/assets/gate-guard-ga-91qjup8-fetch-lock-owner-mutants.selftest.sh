#!/usr/bin/env bash
# gate-guard-ga-91qjup8-fetch-lock-owner-mutants.selftest.sh — ga-91qjup8: prova que o teste do trinco do fetch
# (gate-guard-ga-91qjup8-fetch-lock-owner.selftest.sh) PODE falhar. Cada mutante reverte UMA regra do conserto numa cópia do guard e o
# teste, rodado contra a cópia (GATE_GUARD_SUT) e só no grupo da regra (GATE_LOCKOWNER_ONLY), tem de falhar nas afirmações dessa regra;
# o controle é a cópia SEM mutação, que tem de passar inteira. O teste mora num arquivo à parte, travado pelo repro-lock: os textos do
# guard que os mutantes miram ficam aqui, para a trava não depender deles.
# Cada linha da tabela: nome@@grupo@@ids que têm de falhar (separados por vírgula)@@trecho do guard (1 ocorrência exata)@@substituição.
# Exit 0 iff o controle passa e todo mutante é pego. Roda no bash 3.2 do mini e no 5.x do nó (precisa de python3).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
TEST="$SELF_DIR/gate-guard-ga-91qjup8-fetch-lock-owner.selftest.sh"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

echo "== gate-guard-ga-91qjup8-fetch-lock-owner-mutants.selftest (ga-91qjup8) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
[ -f "$TEST" ] || { echo "FATAL: missing $TEST"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-91qjup8-mut.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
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
none@@all@@@@@@
owner-is-driver@@owner@@owner-pid,owner-takeover,owner-no-wait@@sh -c 'echo $PPID' > "$_lock/pid" 2>/dev/null || true@@echo "$$" > "$_lock/pid" 2>/dev/null || true
# ga-17pqrgg: o dono confirma o pid gravado contra o seu ($$ ou o PPID de um sh novo), então um pid que não é o dele (aqui o do sh já morto) nunca segura a trava: ela é solta e o fetch segue sem ela. Sem trava no ar não há trava viva para o irmão retomar: só owner-pid acusa o mutante (o owner-live-respected, que media esse dano, não tem mais como falhar)
owner-is-the-dead-sh@@owner@@owner-pid@@sh -c 'echo $PPID' > "$_lock/pid"@@sh -c 'echo $$' > "$_lock/pid"
no-pid-fallback@@shfail@@owner-sh-fails@@case "$(cat "$_lock/pid" 2>/dev/null)" in (''|*[!0-9]*) echo "$$" > "$_lock/pid" 2>/dev/null || true ;; esac@@true
octal-wait@@zero@@zero-08,zero-09@@_max=$((10#$_max * 5))@@_max=$((_max * 5))
pidless-forever@@pidless@@pidless-old,pidless-empty-file,pidless-old-garbage,pidless-old-bsd-stat@@[ "$_age" -ge 5 ]@@false
reclaim-fresh@@pidless@@pidless-fresh,pidless-fresh-garbage@@[ "$_age" -ge 5 ]@@[ "$_age" -ge 0 ]
unknown-age-is-old@@pidless@@pidless-age-unreadable@@case "$_mt" in (''|*[!0-9]*) return 1 ;; esac@@case "$_mt" in (''|*[!0-9]*) echo 999999; return 0 ;; esac
age-beats-pid@@pidless@@pidless-live-pid-old-dir@@if [ -z "$_pid" ] && _age=$(gate_fetch_lock_age "$_lock")@@if _age=$(gate_fetch_lock_age "$_lock")
garbage-is-dead@@pidless@@pidless-fresh-garbage@@case "$_pid" in (''|*[!0-9]*) _pid="" ;; esac@@true
reclaim-keeps-pid-file@@pidless@@pidless-empty-file,pidless-old-garbage@@&& [ "$_age" -ge 5 ]; then rm -f "$_lock/pid" 2>/dev/null; rmdir@@&& [ "$_age" -ge 5 ]; then rmdir
no-bsd-stat@@pidless@@pidless-old-bsd-stat@@case "$_mt" in (''|*[!0-9]*) _mt=$(stat -f %m "$1" 2>/dev/null) || _mt="" ;; esac@@true
TABLE_EOF

# mut.py <guard> <table> <outdir>: one mutated copy per table line (an empty trecho = an unchanged copy); prints "name TAB group TAB ids";
# exit 3 when a trecho is not in the guard exactly once (the mutation would not apply, or would apply twice)
cat > "$WORK/mut.py" <<'PY_EOF'
import sys
guard, table, outdir = sys.argv[1:4]
text = open(guard, encoding="utf-8").read()
bad = 0
for raw in open(table, encoding="utf-8").read().splitlines():
    if not raw.strip() or raw.startswith("#"):
        continue
    name, group, ids, anchor, repl = raw.split("@@")
    if anchor and text.count(anchor) != 1:
        sys.stderr.write("mutant %s: the trecho is in the guard %d times, not once: %s\n" % (name, text.count(anchor), anchor))
        bad += 1
        continue
    mutated = text.replace(anchor, repl) if anchor else text
    if anchor and mutated == text:
        sys.stderr.write("mutant %s: identical to the guard (the mutation did not change anything)\n" % name)
        bad += 1
        continue
    open("%s/%s.sh" % (outdir, name), "w", encoding="utf-8").write(mutated)
    print("%s\t%s\t%s" % (name, group, ids))
sys.exit(3 if bad else 0)
PY_EOF

mkdir -p "$WORK/out"
python3 -I "$WORK/mut.py" "$GUARD" "$WORK/mutants.txt" "$WORK/out" > "$WORK/manifest.txt" 2> "$WORK/mut.err"
if [ "$?" -ne 0 ]; then bad "the mutants could not be built: $(tr '\n' '|' < "$WORK/mut.err" | cut -c1-300)"; echo "RESULTADO falhas=$FAIL"; exit 1; fi

# one mutant: run the test on the copy, only in the group of the rule; the RESULTADO line says which assertions failed
run_one() { # run_one <name> <group> <ids that must fail>
  local name="$1" group="$2" want="$3" out res failed id missing=""
  if [ "$group" = "all" ]; then out=$(GATE_GUARD_SUT="$WORK/out/$name.sh" bash "$TEST" 2>&1); else out=$(GATE_GUARD_SUT="$WORK/out/$name.sh" GATE_LOCKOWNER_ONLY="$group" bash "$TEST" 2>&1); fi
  rc=$?
  res=$(printf '%s\n' "$out" | grep '^RESULTADO ' | tail -1)
  failed=${res#*: }
  if [ -z "$want" ]; then
    if [ "$rc" -eq 0 ] && [ "${res#RESULTADO falhas=0 }" != "$res" ]; then ok "control '$name': the unmutated copy passes the whole test ($res)"
    else bad "control '$name': the unmutated copy must pass, got rc=$rc [$res] $(printf '%s\n' "$out" | grep '  FAIL ' | head -3 | cut -c1-160 | tr '\n' '|')"; fi
    return
  fi
  if [ "$rc" -eq 0 ] || [ -z "$res" ]; then bad "mutant '$name' SURVIVED group $group (rc=$rc): [$res]"; return; fi
  for id in $(printf '%s' "$want" | tr ',' ' '); do
    case " $failed " in (*" $id "*) ;; (*) missing="$missing $id" ;; esac
  done
  if [ -z "$missing" ]; then ok "mutant '$name' is caught: failed $failed"
  else bad "mutant '$name' was not caught by${missing} (what failed: $failed)"; fi
}
while IFS="$(printf '\t')" read -r name group want; do
  run_one "$name" "$group" "$want"
done < "$WORK/manifest.txt"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
