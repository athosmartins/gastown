#!/usr/bin/env bash
# daemon-refresh-probe-pinverdict.test.sh — ga-qmplpyp (achados RARO do gate em ga-kqdrpdz.1).
#
## Contents
#   O que prova · Como monta o mundo
#
# Três buracos do modo sonda (PROBE_LSTART_LABELS, daemon-refresh.sh ponto 28) em que um estado
# que o helper NÃO sabe afirmar sai como estado afirmativo — e o consumidor (story-delivery.sh,
# task_pending_restart_daemon_state) lê SCHEDULED e NOTLOADED como "fresh", libera a bead:
#   R1  job agendado, carregado, sem pid, cujo código mora num clone de EXTRA_RUNTIME_ROOTS
#       (hoje: SCHEDULED; o próximo disparo carrega o que está no clone, que NÃO é o checkout
#       do runtime) → UNPINNED, a mesma palavra que um processo vivo do clone já recebe.
#   R2  `launchctl list <rótulo>` falha por OUTRO motivo que "não existe" enquanto o
#       `launchctl list` solto responde (erro transitório, rótulo em outro domínio)
#       (hoje: NOTLOADED) → ausente. NOTLOADED só com rc 113 ("Could not find service").
#   R3  o `launchctl list <rótulo>` de um job rodando traz a chave PID num formato que o
#       daemon_pid não lê (hoje: cai no ramo "sem pid" e, plist agendado, vira SCHEDULED)
#       → ausente. "Tem pid que não consegui ler" não é "não tem pid".
#   Controles (já passam hoje, têm de continuar passando): job agendado preso ao checkout →
#   SCHEDULED; rótulo que o launchd não tem (rc 113) → NOTLOADED; processo vivo preso → época.
#
# O mundo: launchctl e ps falsos (LAUNCHCTL_BIN / PS_BIN), LAUNCH_AGENTS_DIR com plists de
# verdade (plistlib), RUNTIME_DIR e uma raiz extra em diretórios temporários.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/../daemon-refresh.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

T="$(mktemp -d)"
RT="$T/runtime"; EXTRA="$T/extra"; AGENTS="$T/agents"; BIN="$T/bin"; WORLD="$T/world"
mkdir -p "$RT/daemons" "$EXTRA/daemons" "$AGENTS" "$BIN" "$WORLD/loaded" "$WORLD/flaky" "$WORLD/ps"
git init -q -b main "$RT" >/dev/null 2>&1
: > "$RT/daemons/x.py"; : > "$EXTRA/daemons/x.py"

cat > "$BIN/launchctl" <<'EOF'
#!/usr/bin/env bash
# launchctl list            → rc 0
# launchctl list <label>    → $WORLD/flaky/<label> existe: rc 1 + erro que NÃO é "não existe"
#                             $WORLD/loaded/<label> ausente: rc 113 + "Could not find service"
#                             senão rc 0 + um dict; o conteúdo do arquivo diz o formato do PID:
#                               vazio          → sem chave PID (carregado, não está rodando)
#                               <dígitos>      → "PID" = <n>;            (o formato real do launchctl)
#                               drift-unquoted → PID = 4001;             (chave sem aspas)
#                               drift-null     → "PID" = (null);         (valor que não é número)
[ "$1" = "list" ] || exit 1
[ -n "${2:-}" ] || exit 0
[ -e "$WORLD/flaky/$2" ] && { echo "launchctl: Operation not permitted while talking to launchd" >&2; exit 1; }
f="$WORLD/loaded/$2"
[ -e "$f" ] || { echo "Could not find service \"$2\" in domain for port" >&2; exit 113; }
mode="$(cat "$f")"
echo "{"
case "$mode" in
  '')             ;;
  drift-unquoted) echo "	PID = 4001;" ;;
  drift-null)     echo "	\"PID\" = (null);" ;;
  *)              echo "	\"PID\" = $mode;" ;;
esac
echo "	\"Label\" = \"$2\";"
echo "};"
EOF
cat > "$BIN/ps" <<'EOF'
#!/usr/bin/env bash
pid=""; while [ $# -gt 0 ]; do [ "$1" = "-p" ] && pid="$2"; shift; done
[ -e "$WORLD/ps/$pid" ] && cat "$WORLD/ps/$pid" || exit 1
EOF
chmod +x "$BIN/launchctl" "$BIN/ps"
export WORLD

lstart_of() { date -r "$1" "+%a %b %e %T %Y"; }

# mkplist <label> <entrypoint> [extra python dict items]
mkplist() {
  python3 - "$AGENTS/$1.plist" "$2" "${3:-}" "$RT" <<'PY'
import sys, plistlib, ast
path, entry, extra, rt = sys.argv[1:5]
d = {"Label": path.rsplit("/", 1)[1][:-6], "ProgramArguments": ["/usr/bin/python3", entry], "WorkingDirectory": rt}
if extra:
    d.update(ast.literal_eval(extra))
with open(path, "wb") as f:
    plistlib.dump(d, f)
PY
}

probe() {  # probe "<labels>" → stdout do helper (modo sonda)
  PROBE_LSTART_LABELS="$1" RUNTIME_DIR="$RT" EXTRA_RUNTIME_ROOTS="$EXTRA" \
    LAUNCH_AGENTS_DIR="$AGENTS" LAUNCHCTL_BIN="$BIN/launchctl" PS_BIN="$BIN/ps" \
    bash "$HELPER" 2>/dev/null
}
state_of() {  # state_of <label> <saída> → o estado, ou vazio quando o rótulo está ausente
  printf '%s\n' "$2" | sed -n 's/^PROBE_LSTART=//p' | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1
}

EP=1796000500

# controles
mkplist com.t.sched.pinned "$RT/daemons/x.py" "{'StartInterval': 300}"
: > "$WORLD/loaded/com.t.sched.pinned"
mkplist com.t.live.pinned "$RT/daemons/x.py"
echo 4001 > "$WORLD/loaded/com.t.live.pinned"; lstart_of "$EP" > "$WORLD/ps/4001"
# R1 agendado, sem pid, código no clone fora do checkout
mkplist com.t.sched.extra "$EXTRA/daemons/x.py" "{'StartCalendarInterval': {'Hour': 3}}"
: > "$WORLD/loaded/com.t.sched.extra"
# R2 o launchctl falha neste rótulo (e só nele)
mkplist com.t.flaky "$RT/daemons/x.py" "{'StartInterval': 300}"
: > "$WORLD/loaded/com.t.flaky"; : > "$WORLD/flaky/com.t.flaky"
# R3 rodando, mas a chave PID vem num formato que o daemon_pid não lê (plist agendado, preso ao checkout)
mkplist com.t.drift.unquoted "$RT/daemons/x.py" "{'StartInterval': 300}"
echo drift-unquoted > "$WORLD/loaded/com.t.drift.unquoted"
mkplist com.t.drift.null "$RT/daemons/x.py" "{'StartInterval': 300}"
echo drift-null > "$WORLD/loaded/com.t.drift.null"

OUT="$(probe "com.t.sched.pinned com.t.live.pinned com.t.gone com.t.sched.extra com.t.flaky com.t.drift.unquoted com.t.drift.null")"

# controles
[ "$(state_of com.t.sched.pinned "$OUT")" = "SCHEDULED" ] && ok "C1 agendado, sem pid, preso ao checkout → SCHEDULED" || nok "C1 agendado preso mudou" "$OUT"
[ "$(state_of com.t.live.pinned "$OUT")" = "$EP" ] && ok "C2 processo vivo preso → sua época ($EP)" || nok "C2 processo vivo preso mudou" "$OUT"
[ "$(state_of com.t.gone "$OUT")" = "NOTLOADED" ] && ok "C3 rc 113 'Could not find service' → NOTLOADED" || nok "C3 rótulo que o launchd não tem deixou de ser NOTLOADED" "$OUT"

# R1
[ "$(state_of com.t.sched.extra "$OUT")" = "UNPINNED" ] && ok "R1 agendado, sem pid, código num clone fora do checkout → UNPINNED" || nok "R1 agendado fora do checkout não saiu UNPINNED" "got '$(state_of com.t.sched.extra "$OUT")' — $OUT"
# R2
[ -z "$(state_of com.t.flaky "$OUT")" ] && ok "R2 launchctl falhou por outro motivo que 'não existe' → rótulo ausente (não NOTLOADED)" || nok "R2 falha do launchctl virou estado afirmativo" "got '$(state_of com.t.flaky "$OUT")' — $OUT"
# R3
[ -z "$(state_of com.t.drift.unquoted "$OUT")" ] && ok "R3a chave PID sem aspas que o daemon_pid não lê → ausente (não SCHEDULED)" || nok "R3a PID ilegível virou 'sem pid'" "got '$(state_of com.t.drift.unquoted "$OUT")' — $OUT"
[ -z "$(state_of com.t.drift.null "$OUT")" ] && ok "R3b \"PID\" = (null) → ausente (não SCHEDULED)" || nok "R3b PID não numérico virou 'sem pid'" "got '$(state_of com.t.drift.null "$OUT")' — $OUT"

rm -rf "$T"
echo ""
echo "daemon-refresh-probe-pinverdict.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
