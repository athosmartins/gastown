#!/usr/bin/env bash
# crew-rc-name-unique.selftest.sh — ga-ph3yfui: no two agents may launch with the same Remote Control name.
#
# Why: batista-ma (added 2026-11-12, ff8b8a480) copied batista-wa's `provider = "claude-rc-batista"`, so both
# launch `claude --remote-control Batista`. On 2026-12-17 the Mayor measured new batista-ma sessions ending
# "dead-runtime" in under a minute while batista-wa (same name) was alive, and a pane respawned by hand with
# `--remote-control "Batista MA"` stayed up (ga-ph3yfui). ga-ift2yeq had already given every other crew its own
# provider "so two sessions never share one" (city.toml), but only as a comment and as hand-kept crew lists
# (peter-rc-provider.selftest.sh, crew-model-effort.selftest.sh) that do not list batista-ma and never compare names
# across agents.
#
# This selftest lists no crews. It derives, from the committed text, the Remote Control name every agent launches
# with and fails when two agents resolve to the same one:
#   agent -> provider : `provider` in agents/*/agent.toml; a [[patches.agent]] in city.toml with the same name wins
#                       over that file; a [[rigs.patches]] counts as its own agent, <rig>/<agent>;
#   provider -> name  : the string after "--remote-control" in the provider's args_append. A provider that passes
#                       the flag with no name gets a generated one per launch, so it cannot collide;
#   names are compared case-insensitively with blanks squeezed ("Batista" and "batista " look the same in the app);
#   suspended agents count: `gc agent resume` can bring one up at any time.
# Whatever an agent's name depends on and the reader cannot read (an args_append whose flag is the last thing on its
# line, `--remote-control=NAME`, a provider that is not a quoted string) is a FAILURE, never "no collision".
# Static, like peter-rc-provider.selftest.sh: `gc config show` needs untracked local state a clean checkout lacks.
# bash 3.2 and POSIX awk only (the mini's /bin/bash is 3.2, and hq-selftests runs every *.selftest.sh).
# Paths: RC_NAME_CITY_TOML / RC_NAME_AGENTS_DIR override the committed city.toml and agents/.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_TOML="${RC_NAME_CITY_TOML:-$SELF_DIR/../../../city.toml}"
AGENTS_DIR="${RC_NAME_AGENTS_DIR:-$SELF_DIR/../../../agents}"

PASS=0
FAIL=0
FAILED=""
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); FAILED="$FAILED  ✗ $*"$'\n'; }

[ -f "$CITY_TOML" ] || { echo "FATAL: city.toml not found at $CITY_TOML"; exit 1; }
[ -d "$AGENTS_DIR" ] || { echo "FATAL: agents dir not found at $AGENTS_DIR"; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-name-unique.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# rc_providers CITY_TOML -> "<provider><TAB><name>" for every [providers.*] block that passes --remote-control.
# <name> is empty when the flag has no name, and "?" when the line cannot be taken apart. A line is read on its own,
# so an args_append spread over several lines works as long as the name sits on the same line as the flag.
rc_providers() {
  # vazio → no provider passes --remote-control: prints nothing (the floor check in section 1 then fails the run); falhou/ilegível → awk errors out and the caller fails, a line it cannot take apart prints "<provider><TAB>?" and the join reports it UNREADABLE when an agent runs on that provider
  awk '
    /^\[providers\.[^]]+\][ \t]*$/ { key=$0; sub(/^\[providers\./,"",key); sub(/\][ \t]*$/,"",key); next }
    /^\[/ { key=""; next }
    key == "" || /^[ \t]*#/ || !/remote-control/ { next }
    {
      line=$0; n=0
      while (match(line, /"[^"]*"/)) { n++; tok[n]=substr(line, RSTART+1, RLENGTH-2); line=substr(line, RSTART+RLENGTH) }
      closed = ($0 ~ /\]/)
      for (i=1; i<=n; i++) {
        if (tok[i] == "--remote-control") {
          if (i < n) print key "\t" ((tok[i+1] ~ /^-/) ? "" : tok[i+1])
          else if (closed) print key "\t"
          else print key "\t?"
        } else if (tok[i] ~ /remote-control/) print key "\t?"
      }
    }
  ' "$1"
}

# agent_providers CITY_TOML AGENTS_DIR -> "<agent><TAB><provider>" for every agent with an explicit provider: the
# agents/*/agent.toml files first, then city.toml's patches in file order. The caller keeps the LAST line per agent,
# which is how a [[patches.agent]] wins over the agent.toml of the same name.
# <provider> (or <agent>, for a patch) is "?" when the value is not a quoted string.
agent_providers() {
  local f
  for f in "$2"/*/agent.toml; do
    [ -f "$f" ] || continue
    # vazio → no top-level provider line: the agent runs on the workspace default and prints nothing; falhou/ilegível → awk errors out and the caller fails, a provider that is not a quoted string prints "<agent><TAB>?"
    awk -v agent="$(basename "$(dirname "$f")")" '
      /^\[/ { exit }
      /^provider[ \t]*=/ { v=$0; sub(/^provider[ \t]*=[ \t]*/,"",v); if (match(v,/^"[^"]*"/)) print agent "\t" substr(v,2,RLENGTH-2); else print agent "\t?" }
    ' "$f" || return 1
  done
  # vazio → no patch names a provider: prints nothing; falhou/ilegível → awk errors out and the caller fails, a value that is not a quoted string prints "?" in its place
  awk '
    function val(s,   v) { v=s; sub(/^[a-z_]+[ \t]*=[ \t]*/,"",v); if (match(v,/^"[^"]*"/)) return substr(v,2,RLENGTH-2); return "?" }
    function flush() { if (id != "" && prov != "") print id "\t" prov; id=""; prov="" }
    /^\[\[rigs\]\][ \t]*$/          { flush(); kind="g"; rig=""; next }
    /^\[\[patches\.agent\]\][ \t]*$/ { flush(); kind="p"; next }
    /^\[\[rigs\.patches\]\][ \t]*$/  { flush(); kind="r"; next }
    /^\[/                            { flush(); kind=""; next }
    kind == "g" && /^name[ \t]*=/    { rig=val($0); next }
    kind == "p" && /^name[ \t]*=/    { id=val($0); next }
    kind == "r" && /^agent[ \t]*=/   { a=val($0); id=(a == "?" || rig == "") ? a : rig "/" a; next }
    (kind == "p" || kind == "r") && /^provider[ \t]*=/ { prov=val($0); next }
    END { flush() }
  ' "$1"
}

# collisions CITY_TOML AGENTS_DIR -> sorted findings, one per line:
#   COLLISION<TAB><name as first spelt><TAB><agent [provider], ...>   two or more agents resolve to this name
#   UNREADABLE<TAB><what could not be read>
#   NAMED<TAB><n>                                                    how many agents resolved to a named Remote Control
collisions() {
  rc_providers "$1" > "$WORK/prov.tsv" || return 1
  agent_providers "$1" "$2" > "$WORK/agents.raw" || return 1
  # vazio → agents.raw empty means no agent names a provider: agents.tsv stays empty and NAMED is 0 (the floor check fails the real run); falhou/ilegível → awk or sort fails and collisions returns 1
  awk -F'\t' '{ p[$1]=$2 } END { for (k in p) print k "\t" p[k] }' "$WORK/agents.raw" | LC_ALL=C sort > "$WORK/agents.tsv" || return 1
  # vazio → prov.tsv empty means no provider names a Remote Control: every agent is skipped and NAMED is 0 (the floor check fails the real run); falhou/ilegível → awk errors out and the caller fails, a "?" in either file prints UNREADABLE
  awk -F'\t' '
    FILENAME == ARGV[1] { if (!($1 in pname)) pname[$1] = $2; next }
    {
      a = $1; p = $2
      if (a == "?") { print "UNREADABLE\ta [[patches.agent]] or [[rigs.patches]] block whose name is not a quoted string"; next }
      if (p == "?") { print "UNREADABLE\t" a ": its provider is not a quoted string"; next }
      if (!(p in pname)) next
      nm = pname[p]
      if (nm == "?") { print "UNREADABLE\t" a " runs on " p ", whose --remote-control cannot be read"; next }
      if (nm == "") next
      k = tolower(nm); gsub(/[ \t]+/, " ", k); sub(/^ /, "", k); sub(/ $/, "", k)
      if (!(k in cnt)) { shown[k] = nm; who[k] = "" }
      cnt[k]++; named++
      who[k] = who[k] (who[k] == "" ? "" : ", ") a " [" p "]"
    }
    END {
      for (k in cnt) if (cnt[k] > 1) print "COLLISION\t" shown[k] "\t" who[k]
      print "NAMED\t" (named + 0)
    }
  ' "$WORK/prov.tsv" "$WORK/agents.tsv" | LC_ALL=C sort
}

# report_city CITY_TOML AGENTS_DIR: the checks of section 1 as ✓/✗ lines. Section 2 also runs it on planted cities.
report_city() {
  local out named=0 found=0 kind c1 c2
  # vazio → NAMED is always printed, so an empty answer is a reader that died and is reported; falhou/ilegível → the reader itself failed: that is a FAILURE, never "no collision"
  if out="$(collisions "$1" "$2")" && [ -n "$out" ]; then
    while IFS=$'\t' read -r kind c1 c2; do
      case "$kind" in
        COLLISION)  found=1; bad "two agents launch with the same --remote-control name \"$c1\": $c2" ;;
        UNREADABLE) found=1; bad "cannot tell: $c1 (a reading that fails is not 'no collision')" ;;
        NAMED)      named="$c1" ;;
      esac
    done <<EOF
$out
EOF
    [ "$found" -eq 0 ] && ok "no two agents share a Remote Control name"
    # a collision needs two agents: fewer than two on a named Remote Control means the reader found (almost) nothing
    if [ "$named" -ge 2 ]; then
      ok "the reader resolved $named agents to a named Remote Control"
    else
      bad "only $named agent(s) resolved to a named Remote Control: the reader found (almost) nothing, so a clean result above proves nothing"
    fi
  else
    bad "the reader failed on $1 + $2 (no answer): that is not 'no collision'"
  fi
  return 0
}

echo "── 1. the committed city: no two agents launch with the same Remote Control name ──"
report_city "$CITY_TOML" "$AGENTS_DIR"

echo "── 2. the detector itself: planted cases it must flag, and clean ones it must leave alone ──"
# mk <fixture> <agent>=<provider>... : agents/<agent>/agent.toml carrying that provider line (plus a suspended flag when the provider is written <p>+suspended)
mk() {
  local fx="$WORK/$1" a name prov
  shift
  mkdir -p "$fx/agents"
  for a in "$@"; do
    name="${a%%=*}"; prov="${a#*=}"
    mkdir -p "$fx/agents/$name"
    case "$prov" in
      *+suspended) printf 'max_active_sessions = 1\nprovider = "%s"\nsuspended = true\n' "${prov%+suspended}" > "$fx/agents/$name/agent.toml" ;;
      *)           printf 'max_active_sessions = 1\nprovider = "%s"\n' "$prov" > "$fx/agents/$name/agent.toml" ;;
    esac
  done
}
# expect <label> <fixture> <expected output, lines joined by '|'>
expect() {
  local got
  # vazio → an empty answer is compared like any other and fails the case (every run prints NAMED); falhou/ilegível → the reader failed: the case is reported as failed with that reason
  if got="$(collisions "$WORK/$2/city.toml" "$WORK/$2/agents" | tr '\n' '|')"; then
    if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 — got '$got', wanted '$3'"; fi
  else
    bad "$1 — the reader failed"
  fi
}

mk f1 x=claude-rc-a y=claude-rc-a z=claude-rc-b
cat > "$WORK/f1/city.toml" <<'EOF'
[providers.claude-rc-a]
args_append = ["--remote-control", "Batista", "--model", "opus"]
[providers.claude-rc-b]
args_append = ["--remote-control", "Digo", "--model", "opus"]
EOF
expect "two agents on one provider with a named Remote Control collide (the ga-ph3yfui shape)" f1 'COLLISION	Batista	x [claude-rc-a], y [claude-rc-a]|NAMED	3|'

mk f2 x=claude-rc-a y=claude-rc-b
cat > "$WORK/f2/city.toml" <<'EOF'
[providers.claude-rc-a]
args_append = ["--remote-control", "Batista", "--model", "opus"]
[providers.claude-rc-b]
args_append = ["--remote-control", "  batista ", "--model", "opus"]
EOF
expect "two providers with the same name (case and blanks aside) collide" f2 'COLLISION	Batista	x [claude-rc-a], y [claude-rc-b]|NAMED	2|'

mk f3 x=claude-rc-u y=claude-rc-u
cat > "$WORK/f3/city.toml" <<'EOF'
[providers.claude-rc-u]
args_append = ["--remote-control", "--model", "opus"]
EOF
expect "a Remote Control with no name (generated per launch) does not collide" f3 'NAMED	0|'

mk f4 x=plain y=plain
cat > "$WORK/f4/city.toml" <<'EOF'
[providers.plain]
args_append = ["--model", "sonnet"]
EOF
expect "providers without Remote Control never collide" f4 'NAMED	0|'

mk f5 x=m
cat > "$WORK/f5/city.toml" <<'EOF'
[providers.m]
args_append = [
  "--model", "opus", "--remote-control",
  "Batista",
]
EOF
expect "a flag that is the last thing on its line is unreadable, not 'no Remote Control'" f5 'NAMED	0|UNREADABLE	x runs on m, whose --remote-control cannot be read|'

mk f6 y=claude-rc-a
mkdir -p "$WORK/f6/agents/x"
printf 'provider = claude-rc-a\n' > "$WORK/f6/agents/x/agent.toml"
cat > "$WORK/f6/city.toml" <<'EOF'
[providers.claude-rc-a]
args_append = ["--remote-control", "Batista", "--model", "opus"]
EOF
expect "a provider that is not a quoted string is unreadable, not 'no provider'" f6 'NAMED	1|UNREADABLE	x: its provider is not a quoted string|'

mk f13 x=claude-rc-e
cat > "$WORK/f13/city.toml" <<'EOF'
[providers.claude-rc-e]
args_append = ["--remote-control=Batista", "--model", "opus"]
EOF
expect "the --remote-control=NAME form is unreadable, not 'no Remote Control'" f13 'NAMED	0|UNREADABLE	x runs on claude-rc-e, whose --remote-control cannot be read|'

mk f7 x=claude-rc-a y=claude-rc-a+suspended
cat > "$WORK/f7/city.toml" <<'EOF'
[providers.claude-rc-a]
args_append = ["--remote-control", "Batista", "--model", "opus"]
EOF
expect "a suspended agent still counts (it can be resumed at any time)" f7 'COLLISION	Batista	x [claude-rc-a], y [claude-rc-a]|NAMED	2|'

mk f8 crew=claude-rc
cat > "$WORK/f8/city.toml" <<'EOF'
[providers.claude-rc]
args_append = ["--remote-control", "Mayor", "--model", "opus"]
[[patches.agent]]
dir = ""
name = "gastown.mayor"
provider = "claude-rc"
EOF
expect "a [[patches.agent]] counts as an agent (the Mayor vs a crew on its provider)" f8 'COLLISION	Mayor	crew [claude-rc], gastown.mayor [claude-rc]|NAMED	2|'

mk f9 x=claude-rc-a y=claude-rc-a
cat > "$WORK/f9/city.toml" <<'EOF'
[providers.claude-rc-a]
args_append = ["--remote-control", "Alpha", "--model", "opus"]
[providers.claude-rc-b]
args_append = ["--remote-control", "Beta", "--model", "opus"]
[[patches.agent]]
name = "y"
provider = "claude-rc-b"
EOF
expect "a [[patches.agent]] wins over the agent.toml it patches" f9 'NAMED	2|'

mk f10 x=claude-rc-a
cat > "$WORK/f10/city.toml" <<'EOF'
[[rigs]]
name = "marketing"
prefix = "ma"
[rigs.imports]
[[rigs.patches]]
agent = "witness"
provider = "claude-rc-a"
[providers.claude-rc-a]
args_append = ["--remote-control", "Alpha", "--model", "opus"]
EOF
expect "a [[rigs.patches]] counts as <rig>/<agent>" f10 'COLLISION	Alpha	marketing/witness [claude-rc-a], x [claude-rc-a]|NAMED	2|'

# Section 1's own guards, run on planted cities: a clean-looking reading of NOTHING must fail, and so must a reader
# that cannot open city.toml. The captures run in $(...), so the PASS/FAIL they bump are not counted twice.
mk f11
printf '[providers.plain]\nargs_append = ["--model", "sonnet"]\n' > "$WORK/f11/city.toml"
floor_out="$(report_city "$WORK/f11/city.toml" "$WORK/f11/agents" 2>/dev/null)"
case "$floor_out" in
  *"✗ only 0 agent(s) resolved"*) ok "a city where the reader finds no named Remote Control fails instead of passing empty" ;;
  *) bad "an empty reading got past section 1's floor: '$(printf '%s' "$floor_out" | tr '\n' '|')'" ;;
esac
dead_out="$(report_city "$WORK/does-not-exist.toml" "$WORK/f11/agents" 2>/dev/null)"
case "$dead_out" in
  *"✗ the reader failed"*) ok "a reader that cannot open city.toml is reported as a failure, not as 'no collision'" ;;
  *) bad "an unreadable city.toml was not reported as a failure: '$(printf '%s' "$dead_out" | tr '\n' '|')'" ;;
esac
# Each reader's failure must reach the caller on its own: the two awk programs read the same file but can fail apart.
if ( rc_providers() { return 7; }; collisions "$WORK/f1/city.toml" "$WORK/f1/agents" >/dev/null 2>&1 ); then
  bad "collisions went on after the provider reader failed"
else
  ok "a provider reader that fails fails the whole reading"
fi
if ( agent_providers() { return 7; }; collisions "$WORK/f1/city.toml" "$WORK/f1/agents" >/dev/null 2>&1 ); then
  bad "collisions went on after the agent reader failed"
else
  ok "an agent reader that fails fails the whole reading"
fi
# An agent.toml that exists but cannot be opened fails the reading; it is not skipped as "no provider". Needs a file
# this user really cannot read, so it is not planted (and not counted) when the user can read a mode-000 file (root).
mk f12 x=claude-rc-a y=claude-rc-a
cp "$WORK/f1/city.toml" "$WORK/f12/city.toml"
chmod 000 "$WORK/f12/agents/y/agent.toml"
if [ -r "$WORK/f12/agents/y/agent.toml" ]; then
  echo "  - skipped: this user can read a mode-000 file (root?), so an unreadable agent.toml cannot be planted"
elif collisions "$WORK/f12/city.toml" "$WORK/f12/agents" >/dev/null 2>&1; then
  bad "an unreadable agent.toml was skipped as if the agent had no provider"
else
  ok "an agent.toml that cannot be opened fails the whole reading"
fi
chmod 600 "$WORK/f12/agents/y/agent.toml"

echo
if [ "$FAIL" -ne 0 ]; then
  # the tail of the log is what a reader (and repro-lock --expect, which sees the last 12 lines) looks at first:
  # say what failed again, right above the totals. Failures counted inside $(...) captures are not in this list.
  echo "FAILED:"
  printf '%s' "$FAILED"
fi
echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
