#!/usr/bin/env bash
# crew-rc-name-unique-raro.selftest.sh — ga-84hqsxn: the two RARO findings the gate left on crew-rc-name-unique.selftest.sh
# when it approved ga-ph3yfui (gate run ga-248ovhu4).
#
# WHY a separate file. The detector lives inside crew-rc-name-unique.selftest.sh itself, so a test written there would be
# edited together with the fix and the repro-lock could not hold it. This file drives that script from outside, only through
# its documented contract (env RC_UNIQUE_CITY_TOML / RC_UNIQUE_AGENTS_DIR, exit 0 clean / 1 a check failed), on fixture trees.
#
#   R1  agents/*/agent.toml identities are the bare dir name while [[patches.agent]] identities are 'dir/name'. A rig-scoped
#       agent (scope = "rig" in its agent.toml) runs as 'rig/name' in each rig, so a patch that moves 'r1/x' to another
#       provider must replace the agent.toml entry of r1/x -- today the stale bare 'x' entry stays counted and collides with
#       another agent on the old provider (a FALSE collision). R1b is the guard on the other side: the instance in a rig the
#       patch does NOT touch is still on the old provider and must still be reported (a fix that silenced it would be worse).
#   R2  an agent on a provider that city.toml does not define and that is not a builtin provider (a typo such as
#       'claude_rc-x') fell through as "a builtin" and was never checked. R2b: a real builtin name stays quiet.
#
# Exit: 0 all as expected, 1 a case failed, 2 an input is missing, 97 python3 without tomllib (environment, not a verdict). bash 3.2 safe.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DETECTOR="$SELF_DIR/crew-rc-name-unique.selftest.sh"

# vazio → n/a (a path is always set); falhou/ilegível → FATAL exit 2: a missing detector is never read as "all cases pass"
[ -f "$DETECTOR" ] || { echo "FATAL: detector not found at $DETECTOR" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "ENV: python3 missing, so no verdict" >&2; exit 97; }
python3 -I -c 'import tomllib' >/dev/null 2>&1 || { echo "ENV: this python3 has no tomllib (3.11+), so no verdict" >&2; exit 97; }

# vazio/falhou → exit 2 here, BEFORE the trap exists: a cleanup with an empty T must never run
T=$(mktemp -d "${TMPDIR:-/tmp}/rc-raro.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
cleanup() { case "${T:-}" in ''|/) return 0 ;; esac; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null; }
trap cleanup EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }

# provider block: pblock <name> <remote-control name>
pblock() { printf '\n[providers.%s]\nbase = "builtin:claude"\nargs_append = ["--remote-control", "%s", "--model", "opus"]\n' "$1" "$2"; }

# run_case <id> <city.toml text> <agent name>=<agent.toml text> ... -> sets RC and OUT from the detector on that tree
run_case() {
  local id="$1" city="$2" kv name
  shift 2
  local dir="$T/$id"
  mkdir -p "$dir/agents" || { echo "FATAL: cannot create $dir" >&2; exit 2; }
  printf '%s' "$city" > "$dir/city.toml" || { echo "FATAL: cannot write $dir/city.toml" >&2; exit 2; }
  for kv in "$@"; do
    name="${kv%%=*}"
    mkdir -p "$dir/agents/$name" || { echo "FATAL: cannot create agent dir $name" >&2; exit 2; }
    printf '%s\n' "${kv#*=}" > "$dir/agents/$name/agent.toml" || { echo "FATAL: cannot write agent $name" >&2; exit 2; }
  done
  OUT=$(RC_UNIQUE_CITY_TOML="$dir/city.toml" RC_UNIQUE_AGENTS_DIR="$dir/agents" bash "$DETECTOR" 2>&1)
  RC=$?
}

# expect_clean <label>: the detector must exit 0 (RC/OUT from run_case); 97 is the environment, not a verdict
expect_clean() {
  if [ "$RC" -eq 97 ]; then echo "ENV: the detector reported no verdict (97)" >&2; exit 97; fi
  if [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1 -- exit $RC; FAIL lines: $(printf '%s\n' "$OUT" | grep '^  FAIL' | tr '\n' '|')"; fi
}

# expect_problem <label> <text that must appear on a FAIL line>: exit 1 and that text in the report
expect_problem() {
  if [ "$RC" -eq 97 ]; then echo "ENV: the detector reported no verdict (97)" >&2; exit 97; fi
  if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep '^  FAIL' | grep -F -- "$2" >/dev/null; then ok "$1"
  else bad "$1 -- exit $RC; wanted a FAIL line with: $2; FAIL lines: $(printf '%s\n' "$OUT" | grep '^  FAIL' | tr '\n' '|')"; fi
}

PLAIN='[workspace]
provider = "plain"
[providers]
[providers.plain]
base = "builtin:claude"
'

echo "R1. a patch on 'rig/name' replaces the rig-scoped agent.toml entry instead of leaving a stale bare one"
CITY="$PLAIN$(pblock pa Alpha)$(pblock pb Beta)$(pblock pc Gamma)"'
[[rigs]]
name = "r1"
[[patches.agent]]
dir = "r1"
name = "x"
provider = "pc"
'
run_case r1 "$CITY" 'x=scope = "rig"
provider = "pa"' 'y=provider = "pa"' 'z=provider = "pb"'
expect_clean "x (scope rig, moved to Gamma in r1 by a patch) no longer collides with y on Alpha"

echo "R1b. the rig the patch does not touch keeps the old provider and is still reported"
CITY="$PLAIN$(pblock pa Alpha)$(pblock pb Beta)$(pblock pc Gamma)"'
[[rigs]]
name = "r1"
[[rigs]]
name = "r2"
[[patches.agent]]
dir = "r1"
name = "x"
provider = "pc"
'
run_case r1b "$CITY" 'x=scope = "rig"
provider = "pa"' 'y=provider = "pa"' 'z=provider = "pb"'
expect_problem "the rig the patch does not touch is still reported next to y" "and y share the Remote Control name 'Alpha'"

echo "R2. a provider that is neither defined in city.toml nor a builtin is reported"
CITY="$PLAIN$(pblock pa Alpha)$(pblock pb Beta)"
run_case r2 "$CITY" 'x=provider = "pa"' 'y=provider = "pb"' 'z=provider = "claude_rc-typo"'
expect_problem "agent z on claude_rc-typo is reported" "claude_rc-typo"

echo "R2b. a builtin provider name stays quiet"
run_case r2b "$CITY" 'x=provider = "pa"' 'y=provider = "pb"' 'z=provider = "codex"'
expect_clean "agent z on the builtin codex is not a problem"

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
