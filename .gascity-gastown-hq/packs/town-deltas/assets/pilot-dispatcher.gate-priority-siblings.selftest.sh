#!/usr/bin/env bash
# pilot-dispatcher.gate-priority-siblings.selftest.sh — ga-paum19s: the mistake that pilot-dispatcher.gate-priority-label.selftest.sh pins
# in _filter_built (the operator label gate:priority read as a gate STATE) was written down in more places than the reported one. Every
# copy of the "any gate:* label means built / in the gate" test goes wrong for a bead that carries only gate:priority:
#   - the Pilot's lane accounting (IN_FLIGHT_GATE_RESIDENT_JSON): a bead still being BUILT counts as gate-resident and stops counting
#     against the lane cap, so the lane is overbooked;
#   - the Pilot's never-started recovery (_ns_label_blocks_release): the release of a bead whose builder never started is refused as
#     "it reached the gate";
#   - scripts/imparavel-check.py (_label_is_gate_inflight, which says it mirrors _filter_built): a buildable bead nobody serves, or a
#     builder frozen on one, reads "parked, in the gate" and the detector stays silent;
#   - agent-stuck-escalation.sh (gate_label_present, same claim): a frozen builder on such a bead is suppressed as "sitting in the gate".
#
# Proved here, for each copy: (a) a bead whose only gate label is gate:priority is NOT read as built; (b) a real gate state next to it
# still is (the carve-out never masks one); (c) the carve-out is by EXACT name — gate:priority:p0 and gate:prioritized, whatever they
# would mean, still count as gate labels (a label nobody classified keeps the inert default). For _filter_built itself only (c) is
# here: its (a) and (b) are the sibling file's. Then (d), only when (a)-(c) all held and GPS_SKIP_MUTATION is not 1: a battery of
# mutants — carve-out deleted, widened to a prefix, or masking a real state — each of which must be killed by a verdict (rc 1), not by a crash (rc 2):
# THIS file kills all of them except the _filter_built one that masks a real state (S1-mask), which only the sibling file can see
# because this file never mixes the flag with a state there. Each target first runs UNMUTATED through the same override path (a
# control: a mutant killed by a broken copy proves nothing).
# Env: GPS_DISPATCHER_UNDER_TEST / GPS_IMPARAVEL_UNDER_TEST / GPS_AGENTSTUCK_UNDER_TEST point at a mutant of each target.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$HERE/$(basename "${BASH_SOURCE[0]}")"
SIBLING="$HERE/pilot-dispatcher.gate-priority-label.selftest.sh"
DISPATCHER="${GPS_DISPATCHER_UNDER_TEST:-$HERE/pilot-dispatcher.sh}"
IMPARAVEL="${GPS_IMPARAVEL_UNDER_TEST:-$HERE/../../../scripts/imparavel-check.py}"
AGENTSTUCK="${GPS_AGENTSTUCK_UNDER_TEST:-$HERE/agent-stuck-escalation.sh}"
for f in "$DISPATCHER" "$IMPARAVEL" "$AGENTSTUCK"; do [ -f "$f" ] || { echo "FATAL: $f not found" >&2; exit 2; }; done
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq is required" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 is required" >&2; exit 2; }
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $HERE/selftest-sandbox-path.lib.sh" >&2; exit 2; }

P=0; F=0; FAILS=""
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); FAILS="${FAILS}  BAD: $*"$'\n'; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ga-paum19s-gps.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" || { echo "FATAL: cannot create $WORK/bin" >&2; exit 2; }
# bd and gc stay absent from the children's PATH: a call that slips past a test seam dies "command not found" instead of reaching the town
sandbox_path_init "$WORK" jq python3 || exit 2

# vazio (the function / statement is not in the file) → FATAL exit 2 below, never a verdict; falhou (sed cannot read the file) → same FATAL
fn() { sed -n "/^$2() {/,/^}\$/p" "$1"; }
FB="$(fn "$DISPATCHER" _filter_built)"; HOM="$(fn "$DISPATCHER" _beadid_has_open_gate_marker)"; HAA="$(fn "$DISPATCHER" _beadid_has_active_gate_artifact)"
NS="$(fn "$DISPATCHER" _ns_label_blocks_release)"; GLP="$(fn "$AGENTSTUCK" gate_label_present)"
GR_STMT="$(sed -n '/^IN_FLIGHT_GATE_RESIDENT_JSON=/,/2>\/dev\/null || echo "\[\]")/p' "$DISPATCHER")"
for pair in "FB:_filter_built" "HOM:_beadid_has_open_gate_marker" "HAA:_beadid_has_active_gate_artifact" "NS:_ns_label_blocks_release" \
            "GLP:gate_label_present" "GR_STMT:IN_FLIGHT_GATE_RESIDENT_JSON="; do
  v="${pair%%:*}"; [ -n "${!v}" ] || { echo "FATAL: ${pair#*:} not found in the file under test" >&2; exit 2; }
done

# ── drivers: each runs the REAL text cut out of the file under test, in a child /bin/bash on the sandbox PATH ──
cat > "$WORK/fb-run.sh" <<EOF
set -euo pipefail
export PATH='$SANDBOX_PATH'
log()  { echo "[pilot-dispatcher] \$*"; }
warn() { echo "[pilot-dispatcher] WARN: \$*"; }
GC_CITY='$WORK/city'
$HOM
$HAA
$FB
PILOT_TEST_BRANCH_BEADS=""
PILOT_TEST_GATE_OPEN_BEADS=""
PILOT_TEST_GATE_ACTIVE_BEADS=""
_filter_built < "\$1"
EOF
printf '%s\n' "export PATH='$SANDBOX_PATH'" "$NS" '_ns_label_blocks_release "$1"; echo $?' > "$WORK/ns-run.sh"
printf '%s\n' "export PATH='$SANDBOX_PATH'" "$GLP" 'gate_label_present "$1"; echo $?' > "$WORK/glp-run.sh"
cat > "$WORK/imp-driver.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("imp", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.argv = ["imp"]                      # __name__ != "__main__": main() never runs
spec.loader.exec_module(m)
C, G = m.classify_bead, m._label_is_gate_inflight
BUILDABLE = ["ctx:ready", "exec:auto", "story:approved"]
cases = [
    ("gate:priority is no gate state", G("gate:priority"), False),
    ("gate:reviewing still is one", G("gate:reviewing"), True),
    ("gate:priority:p0 is not carved out (exact name)", G("gate:priority:p0"), True),
    ("gate:prioritized is not carved out (exact name)", G("gate:prioritized"), True),
    ("buildable bead + gate:priority is judged stuck, not parked", C("b", BUILDABLE + ["gate:priority"], set())[0], "stuck"),
    ("in-flight bead + gate:priority is judged flowing, not parked", C("b", ["story:in-flight", "gate:priority"], set())[0], "flowing"),
    ("gate:priority next to gate:reviewing stays parked", C("b", BUILDABLE + ["gate:priority", "gate:reviewing"], set())[0], "parked"),
    ("gate:priority next to an open marker stays parked", C("b", BUILDABLE + ["gate:priority"], {"b"})[0], "parked"),
]
for name, got, want in cases:
    print("  ok: %s" % name if got == want else "  BAD: %s — expected %r, got %r" % (name, want, got))
PY

# a table of "<labels csv>|<expected rc>|<what>" run through a driver (the rc is the function's own: 0 = yes)
table_rc() { # <driver script>, the table on stdin
  local drv="$1" csv exp what got
  while IFS='|' read -r csv exp what; do
    [ -n "$what" ] || continue
    # vazio (the driver printed nothing) → got blank and the check fails by name; falhou (the driver died) → blank too, never a pass
    got="$(/bin/bash "$drv" "$csv" 2>/dev/null </dev/null)"
    if [ "$got" = "$exp" ]; then ok "$what (rc $exp)"; else bad "$what — expected rc $exp, got '$got'"; fi
  done
}

echo "(a-c) _filter_built: the exact-name contract"
printf '%s' '[{"id":"fp-prio","labels":["gate:priority"]},{"id":"fp-sfx","labels":["gate:priority:p0"]},{"id":"fp-near","labels":["gate:prioritized"]}]' > "$WORK/fb-in.json"
/bin/bash "$WORK/fb-run.sh" "$WORK/fb-in.json" > "$WORK/fb-out" 2> "$WORK/fb-err"
RC=$?
[ "$RC" -eq 0 ] || { echo "FATAL: the _filter_built harness died (rc $RC):" >&2; tail -5 "$WORK/fb-err" >&2; exit 2; }
# vazio ([] — every bead dropped) → KEPT blank and the first check fails by name; falhou/ilegível (not a JSON array) → FATAL harness, never a verdict
jq -e 'type == "array"' "$WORK/fb-out" >/dev/null 2>&1 || { echo "FATAL: the filter's output is not a JSON array" >&2; exit 2; }
KEPT=" $(jq -r '.[].id' "$WORK/fb-out" | tr '\n' ' ')"
[ "$KEPT" = " fp-prio " ] && ok "only the exact gate:priority survives the veto" || bad "gate:priority must be the ONLY one kept (exact name), got kept:$KEPT"

echo "(a-c) lane accounting (IN_FLIGHT_GATE_RESIDENT_JSON, the shipped statement cut out verbatim)"
GR_JSON='[{"id":"gr-prio","labels":["lane:small","gate:priority"]},{"id":"gr-prio-reviewing","labels":["gate:priority","gate:reviewing"]},{"id":"gr-reviewing","labels":["gate:reviewing"]},{"id":"gr-sfx","labels":["gate:priority:p0"]},{"id":"gr-plain","labels":["lane:small"]}]'
printf '%s\n' "IN_FLIGHT_JSON='$GR_JSON'" "$GR_STMT" 'printf "%s" "$IN_FLIGHT_GATE_RESIDENT_JSON"' > "$WORK/gr-run.sh"
# vazio (no id: the statement fell back to []) → compared to the literal list below and fails by name; falhou/ilegível (the child died, bad JSON) → blank → the same failure, never a pass
GR_IDS="$(PATH="$SANDBOX_PATH" /bin/bash "$WORK/gr-run.sh" 2>/dev/null </dev/null | jq -c '[.[].id] | sort' 2>/dev/null)"
[ "$GR_IDS" = '["gr-prio-reviewing","gr-reviewing","gr-sfx"]' ] \
  && ok "gate-resident = the real gate states only (flag alone is still building; flag + state and the suffixed look-alike are resident)" \
  || bad "gate-resident ids wrong: got '$GR_IDS', want [\"gr-prio-reviewing\",\"gr-reviewing\",\"gr-sfx\"]"

echo "(a-c) _ns_label_blocks_release (never-started recovery)"
table_rc "$WORK/ns-run.sh" <<'EOF'
gate:priority|1|the flag alone does not block the release
story:in-flight,gate:priority|1|the flag among builder labels does not block it
gate:priority,gate:queued|0|a real state AFTER the flag still blocks
gate:queued,gate:priority|0|a real state BEFORE the flag still blocks
gate:queued|0|gate:queued blocks
gate:needs-fix|1|the existing needs-fix carve-out is unchanged
gate:needs-fix,gate:priority|1|needs-fix next to the flag does not block
gate:priority:p0|0|the suffixed look-alike still blocks (exact name)
gate:prioritized|0|the near-miss still blocks (exact name)
|1|no labels at all does not block
EOF

echo "(a-c) agent-stuck-escalation.sh gate_label_present"
table_rc "$WORK/glp-run.sh" <<'EOF'
story:approved,gate:priority|1|the flag alone is no gate label
gate:priority,gate:queued|0|a real state AFTER the flag still counts
gate:queued,gate:priority|0|a real state BEFORE the flag still counts
gate:queued|0|gate:queued counts
gate:needs-human:product|1|the existing needs-human exemption is unchanged
gate:priority:p0|0|the suffixed look-alike still counts (exact name)
gate:prioritized|0|the near-miss still counts (exact name)
|1|no labels at all
EOF

echo "(a-c) imparavel-check.py (classify_bead and _label_is_gate_inflight)"
# vazio (the driver printed no verdict line) → counted below as a failure; falhou (it died, e.g. an import error) → the same failure, never a pass
IMP_OUT="$(PATH="$SANDBOX_PATH" python3 -I "$WORK/imp-driver.py" "$IMPARAVEL" 2>&1 </dev/null)"
printf '%s\n' "$IMP_OUT"
IMP_OK="$(printf '%s\n' "$IMP_OUT" | grep -c '^  ok: ')"; IMP_BAD="$(printf '%s\n' "$IMP_OUT" | grep -c '^  BAD: ')"
P=$((P + IMP_OK)); F=$((F + IMP_BAD))
if [ "$IMP_BAD" -gt 0 ]; then FAILS="${FAILS}$(printf '%s\n' "$IMP_OUT" | grep '^  BAD: ')"$'\n'; fi
if [ "$IMP_OK" -ne 8 ] && [ "$IMP_BAD" -eq 0 ]; then bad "the imparavel driver gave $IMP_OK verdicts out of 8 (it died?)"; fi

# ── (d) the mutant battery ────────────────────────────────────────────────────────────
if [ "$F" -eq 0 ] && [ "${GPS_SKIP_MUTATION:-}" != "1" ]; then
  echo "(d) mutants"
  cat > "$WORK/mut.py" <<'PY'
import sys
name, src, dst = sys.argv[1:4]
D = {  # name: (old, new); every anchor must occur exactly once in the target
 "S1-del": ('                and (. != "gate:priority")\n              )) | length) > 0)', '              )) | length) > 0)'),
 "S1-prefix": ('                and (. != "gate:priority")\n              )) | length) > 0)', '                and (startswith("gate:priority") | not)\n              )) | length) > 0)'),
 "S1-mask": ('          (if (($L | map(select(\n', '          (if (($L | index("gate:priority")) != null) then "0" elif (($L | map(select(\n'),
 "S2-del": ('      and (. != "gate:priority")\n    )) ]\'', '    )) ]\''),
 "S2-prefix": ('      and (. != "gate:priority")\n    )) ]\'', '      and (startswith("gate:priority") | not)\n    )) ]\''),
 "S3-del": ('""|gate:needs-fix|gate:priority) continue ;;', '""|gate:needs-fix) continue ;;'),
 "S3-prefix": ('""|gate:needs-fix|gate:priority) continue ;;', '""|gate:needs-fix|gate:priority|gate:priority:*) continue ;;'),
 "S3-mask": ('      ""|gate:needs-fix|gate:priority) continue ;;', '      ""|gate:needs-fix) continue ;;\n      gate:priority) return 1 ;;'),
 "I-del": ('    if label == "gate:priority":\n        return False\n', ''),
 "I-prefix": ('    if label == "gate:priority":\n', '    if label.startswith("gate:priority"):\n'),
 "A-del": ('gate:needs-human:*|gate:priority)', 'gate:needs-human:*)'),
 "A-prefix": ('gate:needs-human:*|gate:priority)', 'gate:needs-human:*|gate:priority|gate:priority:*)'),
 "A-mask": ('gate:needs-human:*|gate:priority)\n                ;;\n', 'gate:needs-human:*)\n                ;;\n            gate:priority)\n                return 1\n                ;;\n'),
}
old, new = D[name]
t = open(src, encoding="utf-8").read()
assert t.count(old) == 1, "%s: anchor occurs %d times" % (name, t.count(old))
open(dst, "w", encoding="utf-8").write(t.replace(old, new, 1))
PY
  run_self() { # <ENV=value>... → the rc of this file (battery off) run against the override
    env GPS_SKIP_MUTATION=1 "$@" /bin/bash "$SELF" >/dev/null 2>&1 </dev/null
    echo $?
  }
  syntax_ok() { # <kind> <file>: a mutant that does not even parse is a broken copy, not a kill
    case "$1" in
      (imparavel) python3 -I -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$2" >/dev/null 2>&1 ;;
      (*) bash -n "$2" >/dev/null 2>&1 ;;
    esac
  }
  target_of() { case "$1" in (S*) echo dispatcher ;; (I*) echo imparavel ;; (*) echo agentstuck ;; esac; }
  envvar_of() { case "$1" in (dispatcher) echo GPS_DISPATCHER_UNDER_TEST ;; (imparavel) echo GPS_IMPARAVEL_UNDER_TEST ;; (*) echo GPS_AGENTSTUCK_UNDER_TEST ;; esac; }
  src_of()    { case "$1" in (dispatcher) echo "$DISPATCHER" ;; (imparavel) echo "$IMPARAVEL" ;; (*) echo "$AGENTSTUCK" ;; esac; }
  cp "$(dirname "$IMPARAVEL")/park_labels.py" "$WORK/" 2>/dev/null || { echo "FATAL: park_labels.py not found next to imparavel-check.py" >&2; exit 2; }

  for t in dispatcher imparavel agentstuck; do   # the control: an UNMUTATED copy through the same override path must pass
    mkdir -p "$WORK/ctl-$t" && cp "$(src_of "$t")" "$WORK/ctl-$t/" && cp "$WORK/park_labels.py" "$WORK/ctl-$t/" || { echo "FATAL: cannot stage the $t control" >&2; exit 2; }
    rc="$(run_self "$(envvar_of "$t")=$WORK/ctl-$t/$(basename "$(src_of "$t")")")"
    [ "$rc" = "0" ] && ok "control: an unmutated $t copy passes through the override" || bad "control: an unmutated $t copy gave rc $rc — every $t kill below would be vacuous"
  done
  for m in S1-del S1-prefix S1-mask S2-del S2-prefix S3-del S3-prefix S3-mask I-del I-prefix A-del A-prefix A-mask; do
    t="$(target_of "$m")"; mkdir -p "$WORK/m-$m" && cp "$WORK/park_labels.py" "$WORK/m-$m/"
    mf="$WORK/m-$m/$(basename "$(src_of "$t")")"
    python3 -I "$WORK/mut.py" "$m" "$(src_of "$t")" "$mf" || { bad "mutant $m: the anchor is gone from the file under test (the battery needs updating)"; continue; }
    syntax_ok "$t" "$mf" || { bad "mutant $m does not parse: a kill by it would be vacuous"; continue; }
    rc="$(run_self "$(envvar_of "$t")=$mf")"
    if [ "$rc" = "1" ]; then ok "mutant $m killed by this file"
    elif [ "$rc" = "0" ] && case "$m" in (S1-del|S1-mask) true ;; (*) false ;; esac; then
      rc1="$(env GPL_DISPATCHER_UNDER_TEST="$mf" /bin/bash "$SIBLING" >/dev/null 2>&1 </dev/null; echo $?)"
      [ "$rc1" = "1" ] && ok "mutant $m killed by the sibling file" || bad "mutant $m SURVIVED (this file rc $rc, sibling rc $rc1)"
    else bad "mutant $m SURVIVED or died (this file rc $rc; only rc 1 is a verdict)"; fi
  done
fi

echo
if [ "$F" -gt 0 ]; then
  printf '%s' "$FAILS"
  echo "SELFTEST FAIL: $P ok, $F bad"
  exit 1
fi
echo "SELFTEST PASS: $P ok"
exit 0
