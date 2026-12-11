#!/usr/bin/env bash
# daemon-refresh-probe-lstart.test.sh — ga-kqdrpdz, daemon-refresh.sh header point 28.
#
## Contents
#   O que prova · Como monta o mundo
#
# PROBE MODE: `PROBE_LSTART_LABELS="<label> ..." bash daemon-refresh.sh` imprime UMA linha
# `PROBE_LSTART=<label>=<estado> ...` e sai 0, sem rodar nenhum outro passo. É a pergunta que o
# Task reconciler do story-delivery.sh faz para reconferir uma bead retida como
# delivery:pending-restart. Cinco estados, nunca colapsados — e "não sei" NUNCA vira "fresh":
#   P1  processo vivo preso ao checkout          → <label>=<época de início>
#   P2  processo vivo num clone fora do checkout → <label>=UNPINNED (sem época)
#   P3  launchd responde e não tem o rótulo      → <label>=NOTLOADED
#   P3b launchd NÃO responde                     → rótulo ausente (não dá pra afirmar "não carregado")
#   P4  carregado, sem pid, plist agendado       → <label>=SCHEDULED
#   P5  carregado, sem pid, KeepAlive            → ausente (daemon caído ≠ job agendado)
#   P6  carregado, sem pid, plist ilegível       → ausente
#   P7  pid vivo mas o ps não lê o início        → ausente
#   P8  o modo sonda não roda o fluxo normal (nenhum VERDICT=, exit 0) e SEM a variável o
#       helper segue como antes (pré-condição → SKIPPED).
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
mkdir -p "$RT/daemons" "$EXTRA/daemons" "$AGENTS" "$BIN" "$WORLD/loaded" "$WORLD/ps"
git init -q -b main "$RT" >/dev/null 2>&1
: > "$RT/daemons/x.py"; : > "$EXTRA/daemons/x.py"

cat > "$BIN/launchctl" <<'EOF'
#!/usr/bin/env bash
# launchctl list            → rc 0 unless $WORLD/launchd_down exists
# launchctl list <label>    → rc 0 + a dict when $WORLD/loaded/<label> exists (its content is the pid, maybe empty)
[ -e "$WORLD/launchd_down" ] && exit 1
[ "$1" = "list" ] || exit 1
[ -n "${2:-}" ] || exit 0
f="$WORLD/loaded/$2"
[ -e "$f" ] || { echo "Could not find service \"$2\" in domain for port" >&2; exit 113; }
pid="$(cat "$f")"
echo "{"
[ -n "$pid" ] && echo "	\"PID\" = $pid;"
echo "	\"Label\" = \"$2\";"
echo "};"
EOF
cat > "$BIN/ps" <<'EOF'
#!/usr/bin/env bash
# ps -o lstart= -p <pid> → the content of $WORLD/ps/<pid> (absent = unreadable)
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
    d.update(ast.literal_eval(extra))   # the fixture passes a plain dict literal
with open(path, "wb") as f:
    plistlib.dump(d, f)
PY
}

probe() {  # probe "<labels>" → stdout of the helper (probe mode)
  PROBE_LSTART_LABELS="$1" RUNTIME_DIR="$RT" EXTRA_RUNTIME_ROOTS="$EXTRA" \
    LAUNCH_AGENTS_DIR="$AGENTS" LAUNCHCTL_BIN="$BIN/launchctl" PS_BIN="$BIN/ps" \
    bash "$HELPER" 2>/dev/null
}
state_of() {  # state_of <label> <probe_output> → the state token, or empty when absent
  printf '%s\n' "$2" | sed -n 's/^PROBE_LSTART=//p' | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1
}

EP=1796000500

# P1 pinned live process
mkplist com.t.pinned "$RT/daemons/x.py"
echo 4001 > "$WORLD/loaded/com.t.pinned"; lstart_of "$EP" > "$WORLD/ps/4001"
# P2 live process whose code lives in the extra root
mkplist com.t.extra "$EXTRA/daemons/x.py"
echo 4002 > "$WORLD/loaded/com.t.extra"; lstart_of "$EP" > "$WORLD/ps/4002"
# P4 scheduled job, loaded, no pid
mkplist com.t.sched "$RT/daemons/x.py" "{'StartInterval': 300}"
: > "$WORLD/loaded/com.t.sched"
# P5 KeepAlive daemon that is down (loaded, no pid)
mkplist com.t.down "$RT/daemons/x.py" "{'KeepAlive': True, 'StartInterval': 300}"
: > "$WORLD/loaded/com.t.down"
# P6 loaded, no pid, no plist on disk
: > "$WORLD/loaded/com.t.noplist"
# P7 pid alive but ps cannot read its start
mkplist com.t.psfail "$RT/daemons/x.py"
echo 4007 > "$WORLD/loaded/com.t.psfail"   # no $WORLD/ps/4007

OUT="$(probe "com.t.pinned com.t.extra com.t.gone com.t.sched com.t.down com.t.noplist com.t.psfail")"
RC=$?

[ "$(state_of com.t.pinned "$OUT")" = "$EP" ] && ok "P1 pinned live process → its start epoch ($EP)" || nok "P1 wrong state for the pinned process" "$OUT"
[ "$(state_of com.t.extra "$OUT")" = "UNPINNED" ] && ok "P2 process in an extra_runtime_roots clone → UNPINNED" || nok "P2 extra-root daemon not UNPINNED" "$OUT"
case "$OUT" in *"com.t.extra=$EP"*) nok "P2 an epoch was printed for the unpinned label" "$OUT" ;; *) ok "P2 no epoch printed for the unpinned label" ;; esac
[ "$(state_of com.t.gone "$OUT")" = "NOTLOADED" ] && ok "P3 label launchd does not have → NOTLOADED" || nok "P3 not-loaded label not reported" "$OUT"
[ "$(state_of com.t.sched "$OUT")" = "SCHEDULED" ] && ok "P4 loaded, no pid, StartInterval, no KeepAlive → SCHEDULED" || nok "P4 scheduled job not reported" "$OUT"
[ -z "$(state_of com.t.down "$OUT")" ] && ok "P5 KeepAlive daemon without a pid → absent (down is not scheduled)" || nok "P5 a down KeepAlive daemon was classified" "$OUT"
[ -z "$(state_of com.t.noplist "$OUT")" ] && ok "P6 loaded, no pid, no readable plist → absent" || nok "P6 label with no plist was classified" "$OUT"
[ -z "$(state_of com.t.psfail "$OUT")" ] && ok "P7 live pid but ps cannot read the start → absent" || nok "P7 unreadable start was classified" "$OUT"
[ "$RC" = "0" ] && ok "P8 probe mode exits 0" || nok "P8 probe mode exit code $RC" "$OUT"
case "$OUT" in *VERDICT=*) nok "P8 probe mode ran the normal flow (VERDICT= printed)" "$OUT" ;; *) ok "P8 probe mode prints no VERDICT (the normal flow never ran)" ;; esac

# P3b launchd not answering: "not loaded" cannot be asserted
touch "$WORLD/launchd_down"
OUT2="$(probe "com.t.gone com.t.pinned")"
[ -z "$(state_of com.t.gone "$OUT2")" ] && ok "P3b launchd not answering → the label is NOT reported as NOTLOADED" || nok "P3b NOTLOADED asserted while launchd was down" "$OUT2"
rm -f "$WORLD/launchd_down"

# P8b without the variable the helper is what it always was (here: no SHA delta → SKIPPED)
OUT3="$(RUNTIME_DIR="$RT" LAUNCH_AGENTS_DIR="$AGENTS" LAUNCHCTL_BIN="$BIN/launchctl" PS_BIN="$BIN/ps" bash "$HELPER" 2>/dev/null)"
case "$OUT3" in *VERDICT=SKIPPED*) ok "P8b without PROBE_LSTART_LABELS the helper runs its normal flow" ;; *) nok "P8b normal flow changed" "$OUT3" ;; esac
case "$OUT3" in *PROBE_LSTART=*) nok "P8b a probe line leaked into the normal output" "$OUT3" ;; *) ok "P8b no probe line in the normal output" ;; esac

rm -rf "$T"
echo ""
echo "daemon-refresh-probe-lstart.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
