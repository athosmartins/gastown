#!/usr/bin/env bash
# claude-cache-ttl-ab.selftest.sh — ga-evyp9le.4: the prompt-cache TTL A/B arm (1 h x 5 min) inside assets/scripts/claude-lowprio.sh.
#
# That wrapper is the `command` of EVERY local pool session (dog, wa-worker, ps-worker, reviewers, refiners): a bug here stops
# the whole factory from launching, so the arm logic is held to three promises and each case below exists for one of them:
#   1. INERT BY DEFAULT — no .gc/cache-ttl-ab.conf (or either kill switch) => the claude process gets the argv AND the environment
#      it would have had, and nothing is logged. Shipping the code changes nothing until someone writes the conf.
#   2. ONE VARIABLE MOVES, NOTHING ELSE. An enrolled session on the treated arm gets FORCE_PROMPT_CACHING_5M=1 (the variable the
#      Claude Code docs say beats every other TTL variable and setting) and its argv arrives byte-for-byte; the control arm is
#      the environment as it was. A session whose launch environment ALREADY decides the TTL is never touched (logged SKIP):
#      overwriting a decision someone took on purpose would make both arms "5 min" or hide the control.
#   3. FAIL-OPEN — a bad conf, a missing shasum, no session uuid: claude STILL starts, argv and environment as received, and the
#      log says why. (The exec is the last line; nothing above it may exit.)
# Plus the properties the experiment stands on: the unit of randomization is the claude SESSION (its own uuid — NOT the session
# name, which can repeat), the split is deterministic per uuid (a --resume keeps its arm), roughly uniform, honours treat_pct 0 /
# 100 exactly, and is INDEPENDENT of the effort A/B's draw (the two form a 2x2: same salt, same uuid, different hash input).
#
# Hermetic: scrubbed env (env -i), a fake claude that prints its argv and every exported *CACHE*/*CACHING* variable, a private
# city dir. Run under /bin/bash 3.2 (what the wrapper runs under on this host) AND the default bash.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER="${CLAUDE_LOWPRIO_WRAPPER:-$SELF_DIR/scripts/claude-lowprio.sh}"
READER="${CACHE_TTL_AB_READER:-$SELF_DIR/../../../scripts/cache-ttl-ab-report.py}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
[ -f "$WRAPPER" ] || { echo "FATAL: wrapper not found at $WRAPPER"; exit 1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/claude-cache-ttl-ab-selftest.XXXXXX")"
trap 'rm -rf "$W"' EXIT
CITY="$W/city"; mkdir -p "$CITY/.gc/logs"
LOG="$CITY/.gc/logs/claude-lowprio.log"
FAKE="$W/fake-claude.sh"
# Builtins only: under SHIM_PATH (the no-shasum case) a fake that needs sort/grep/env would print nothing and a missing treatment
# would read as "control" — a false pass. compgen -e lists what the process was actually EXPORTED. GC_* are the city's own knobs
# (GC_CACHE_TTL_AB is one of them and would match *CACHE*): not claude's TTL variables, so they are not reported.
cat > "$FAKE" <<'EOF'
#!/bin/bash
i=0; for a in "$@"; do i=$((i+1)); printf 'arg%d=[%s]\n' "$i" "$a"; done; echo "argc=$#"
for v in $(compgen -e); do case "$v" in GC_*) ;; *CACHE*|*CACHING*) printf 'ttlenv:%s=[%s]\n' "$v" "${!v}" ;; esac; done
EOF
chmod +x "$FAKE"
PROMPT=$'prompt with spaces, "quotes" and a\nnewline'
# a claude session uuid (8-4-4-4-12 hex); uuid_n N is a distinct, valid one per N
uuid_n() { printf '%08x-0000-4000-8000-%012x' "$1" "$1"; }
U0="$(uuid_n 0)"

# run_with <wrapper> <env assignments...> -- <claude args...>: scrubbed env, GC_LOWPRIO=0 (no renice noise), GC_POOL_ACCOUNT=0 (no Keychain call)
run_with() {
  local wrapper="$1"; shift; local envs=() a
  while [ "$#" -gt 0 ]; do a="$1"; shift; [ "$a" = "--" ] && break; envs+=("$a"); done
  env -i PATH="${SHIM_PATH:-$PATH}" HOME="$W" GC_CITY_PATH="$CITY" GC_LOWPRIO=0 GC_POOL_ACCOUNT=0 GC_LOWPRIO_CLAUDE_BIN="$FAKE" ${envs[@]+"${envs[@]}"} /bin/bash "$wrapper" "$@"
}
run() { run_with "$WRAPPER" "$@"; }
std_args=(--model sonnet --effort xhigh --session-id "$U0" "$PROMPT")
argv_of() { run "$@" -- "${std_args[@]}"; }
# argv_u <uuid> <env...>: the standard launch, with THIS claude session uuid
argv_u() { local u="$1"; shift; run "$@" -- --model sonnet --effort xhigh --session-id "$u" "$PROMPT"; }
# plain_u <uuid> [env...]: the SAME launch with no city at all (the stanza cannot run) — what claude would have received untouched
plain_u() { local u="$1"; shift; env -i PATH="$PATH" HOME="$W" GC_LOWPRIO=0 GC_POOL_ACCOUNT=0 GC_LOWPRIO_CLAUDE_BIN="$FAKE" ${@+"$@"} /bin/bash "$WRAPPER" --model sonnet --effort xhigh --session-id "$u" "$PROMPT"; }
force5m_line='ttlenv:FORCE_PROMPT_CACHING_5M=[1]'
has5m() { printf '%s\n' "$1" | grep -qxF -e "$force5m_line"; }
arm_of() { has5m "$1" && echo treat || echo control; }
conf() { printf '%s\n' "$@" > "$CITY/.gc/cache-ttl-ab.conf"; }
noconf() { rm -f "$CITY/.gc/cache-ttl-ab.conf" "$CITY/.gc/no-cache-ttl-ab" "$CITY/.gc/effort-ab.conf"; }
reset_log() { : > "$LOG"; }
good_conf() { conf "salt=t1" "enroll=wa-worker gastown.dog" "treat_pct=${1:-50}"; }
effort_conf() { printf '%s\n' "salt=t1" "enroll=wa-worker gastown.dog" "control_effort=xhigh" "treat_effort=high" "treat_pct=${1:-50}" > "$CITY/.gc/effort-ab.conf"; }
ttl_lines() { grep -c 'CACHE-TTL-AB' "$LOG"; }
EXPECT_PLAIN="$(plain_u "$U0")"

# a session uuid known (computed once, with the REAL wrapper) to land in each arm for salt=t1, pct=50
find_uuids() {
  [ -n "${TREAT_U:-}" ] && [ -n "${CTRL_U:-}" ] && return 0
  TREAT_U=""; CTRL_U=""; local i out
  good_conf 50
  for i in $(seq 1 40); do
    reset_log; out="$(argv_u "$(uuid_n "$i")" GC_TEMPLATE=wa-worker GC_SESSION_NAME="probe$i")"
    if has5m "$out"; then [ -n "$TREAT_U" ] || TREAT_U="$(uuid_n "$i")"; else [ -n "$CTRL_U" ] || CTRL_U="$(uuid_n "$i")"; fi
    [ -n "$TREAT_U" ] && [ -n "$CTRL_U" ] && break
  done
}

t_inert_without_conf() {
  noconf; reset_log
  local out; out="$(argv_of GC_TEMPLATE=wa-worker GC_SESSION_NAME=s1)"
  [ "$out" = "$EXPECT_PLAIN" ] && ok "no conf: argv and environment byte-for-byte, prompt with spaces/quotes/newline intact" || bad "no conf changed the launch: $out"
  [ "$(ttl_lines)" -eq 0 ] && ok "no conf: nothing logged (inert means silent)" || bad "no conf logged a CACHE-TTL-AB line"
  good_conf 100; touch "$CITY/.gc/no-cache-ttl-ab"
  out="$(argv_of GC_TEMPLATE=wa-worker GC_SESSION_NAME=s1)"
  [ "$out" = "$EXPECT_PLAIN" ] && ok "kill switch file (.gc/no-cache-ttl-ab) beats a 100% conf" || bad "kill-switch file ignored: $out"
  rm -f "$CITY/.gc/no-cache-ttl-ab"
  out="$(argv_of GC_TEMPLATE=wa-worker GC_SESSION_NAME=s1 GC_CACHE_TTL_AB=0)"
  [ "$out" = "$EXPECT_PLAIN" ] && ok "GC_CACHE_TTL_AB=0 beats a 100% conf" || bad "GC_CACHE_TTL_AB=0 ignored: $out"
  # the effort A/B's own conf must not switch this experiment on
  noconf; effort_conf 100; reset_log
  out="$(argv_of GC_TEMPLATE=wa-worker GC_SESSION_NAME=s1)"
  has5m "$out" && bad "the effort conf alone armed the TTL A/B" || ok "an effort-ab.conf alone leaves the cache TTL alone"
  noconf
}

t_arms_and_one_variable() {
  find_uuids
  [ -n "$TREAT_U" ] && [ -n "$CTRL_U" ] || { bad "could not find a treat and a control session uuid in 40 tries"; return; }
  good_conf 50; reset_log
  local out; out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker GC_SESSION_NAME=dog-gtreat1)"
  [ "$out" = "$(plain_u "$TREAT_U")"$'\n'"$force5m_line" ] && ok "treated session: argv byte-for-byte AND exactly one variable added (FORCE_PROMPT_CACHING_5M=1) — no other TTL variable" || bad "treated launch is not plain+FORCE: $out"
  grep -q "CACHE-TTL-AB arm=treat template=wa-worker session=dog-gtreat1 uuid=$TREAT_U ttl=5m n=[0-9]* pct=50 salt=t1" "$LOG" && ok "treated launch logged with the claude --session-id (join key for the transcript and the ledger)" || bad "no/incorrect treat log: $(cat "$LOG")"
  [ "$(ttl_lines)" -eq 1 ] && ok "one CACHE-TTL-AB line per enrolled launch" || bad "expected 1 line, got $(ttl_lines)"
  reset_log; out="$(argv_u "$CTRL_U" GC_TEMPLATE=wa-worker GC_SESSION_NAME=dog-gctrl1)"
  [ "$out" = "$(plain_u "$CTRL_U")" ] && ok "control session: argv and environment byte-for-byte (no variable at all)" || bad "control session changed: $out"
  grep -q "CACHE-TTL-AB arm=control template=wa-worker session=dog-gctrl1 uuid=$CTRL_U ttl=default n=[0-9]* pct=50 salt=t1" "$LOG" && ok "control launch logged too (compliance needs both arms)" || bad "no control log: $(cat "$LOG")"
  local a1 a2; a1="$(arm_of "$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)")"; a2="$(arm_of "$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)")"
  [ "$a1" = "$a2" ] && [ "$a1" = treat ] && ok "deterministic per session uuid" || bad "same uuid, different arm ($a1 / $a2)"
}

# The arm is drawn per claude SESSION, never per session NAME (a pool slot name repeats across launches).
t_unit_sampling() {   # launches that ALL carry the same slot name: both arms must occur, ~50/50
  good_conf 50; local i n=0 treat_seen="" ctrl_seen="" out
  for i in $(seq 1 24); do
    out="$(argv_u "$(uuid_n $((100 + i)))" GC_TEMPLATE=gastown.dog GC_AGENT=gastown.dog-1 GC_SESSION_NAME=gastown.dog-1)"
    if has5m "$out"; then n=$((n+1)); treat_seen=1; else ctrl_seen=1; fi
  done
  [ -n "$treat_seen" ] && [ -n "$ctrl_seen" ] && ok "24 launches under ONE repeating name (gastown.dog-1): both arms occur ($n treated)" || bad "one repeating name pins every launch to one arm ($n/24 treated) — the slot, not the session, is the unit"
  [ "$n" -ge 6 ] && [ "$n" -le 18 ] && ok "...and the split under that single name is ~50/50 ($n/24 treated)" || bad "split under a repeating name is not ~50/50: $n/24"
}

t_unit_name_independent() {   # the name is logged, never hashed: same uuid, any name (or none), same arm
  find_uuids; good_conf 50
  local u nm same=1 a_first a_other
  for u in "$TREAT_U" "$CTRL_U"; do
    a_first="$(arm_of "$(argv_u "$u" GC_TEMPLATE=wa-worker GC_SESSION_NAME=name-one)")"
    for nm in gastown.dog-9 ""; do
      a_other="$(arm_of "$(argv_u "$u" GC_TEMPLATE=wa-worker GC_SESSION_NAME="$nm")")"
      [ "$a_other" = "$a_first" ] || same=0
    done
  done
  [ "$same" = 1 ] && ok "the same session uuid keeps its arm under any (or no) GC_SESSION_NAME — the name is logged, never hashed" || bad "the arm changed with the session name"
}

t_unit_resume() {   # a resumed session is the SAME session: it keeps the arm its launch had
  find_uuids; good_conf 50
  local u want got
  for u in "$TREAT_U" "$CTRL_U"; do
    want="$(arm_of "$(argv_u "$u" GC_TEMPLATE=wa-worker)")"
    got="$(arm_of "$(run GC_TEMPLATE=wa-worker -- --model sonnet --effort xhigh --resume "$u" "$PROMPT")")"
    [ "$got" = "$want" ] || { bad "--resume $u changed the arm ($want -> $got)"; return; }
  done
  want="$(arm_of "$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)")"
  got="$(arm_of "$(run GC_TEMPLATE=wa-worker -- --model sonnet --effort xhigh --session-id="$TREAT_U" "$PROMPT")")"
  [ "$got" = "$want" ] || { bad "--session-id=<uuid> changed the arm ($want -> $got)"; return; }
  got="$(arm_of "$(run GC_TEMPLATE=wa-worker -- --model sonnet --effort xhigh --resume="$TREAT_U" "$PROMPT")")"
  [ "$got" = "$want" ] || { bad "--resume=<uuid> changed the arm ($want -> $got)"; return; }
  ok "--resume <uuid>, --resume=<uuid> and --session-id=<uuid> land in the arm the original launch had"
}

t_unit_no_identity() {   # no usable session identity -> no draw. A name cannot stand in for it (that IS the confound); the value is never echoed
  good_conf 100; local bogus out
  for bogus in "U-1" "" "ZZZZZZZZ-0000-4000-8000-000000000000" "$(printf -- '-%.0s' $(seq 1 36))" "$PROMPT"; do
    reset_log
    out="$(run GC_TEMPLATE=wa-worker GC_SESSION_NAME=slot-1 -- --model sonnet --effort xhigh --session-id "$bogus" "$PROMPT")"
    ! has5m "$out" && grep -q 'CACHE-TTL-AB WARN .*no usable --session-id/--resume uuid' "$LOG" && [ "$(ttl_lines)" -eq 1 ] && { [ -z "$bogus" ] || ! grep -q -F -e "$bogus" "$LOG"; } \
      && ok "session id [${bogus:0:16}] is not a uuid: left alone at 100%, ONE WARN line, the value is not echoed" || bad "bogus session id [${bogus:0:16}] was drawn on, not reported, or echoed: $out | $(cat "$LOG")"
  done
  reset_log; out="$(run GC_TEMPLATE=wa-worker GC_SESSION_NAME=slot-1 -- --model sonnet --effort xhigh "$PROMPT")"
  ! has5m "$out" && grep -q 'CACHE-TTL-AB WARN .*no usable --session-id/--resume uuid' "$LOG" && ok "no --session-id at all: left alone + WARN (a name is never a stand-in)" || bad "launch without a session id: $out | $(cat "$LOG")"
  reset_log; out="$(run GC_TEMPLATE=wa-worker GC_SESSION_NAME=slot-1 -- --model sonnet --effort xhigh --resume)"
  ! has5m "$out" && grep -q 'CACHE-TTL-AB WARN .*no usable' "$LOG" && ok "a trailing --resume with no value: left alone + WARN (no unbound-variable abort)" || bad "dangling --resume: $out | $(cat "$LOG")"
  reset_log; out="$(argv_u "$(uuid_n 3735928559 | tr a-f A-F)" GC_TEMPLATE=wa-worker)"
  grep -q 'CACHE-TTL-AB arm=' "$LOG" && ok "an uppercase hex uuid is still a uuid" || bad "uppercase uuid rejected: $(cat "$LOG")"
}

t_enrollment_scope() {
  find_uuids; good_conf 100; reset_log
  local out
  out="$(argv_u "$TREAT_U" GC_TEMPLATE=gate-reviewer)"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && [ "$(ttl_lines)" -eq 0 ] && ok "template not enrolled (gate-reviewer): untouched and unlogged even at 100%" || bad "non-enrolled template touched: $out"
  out="$(argv_u "$TREAT_U" GC_AGENT=wa-worker-adhoc-29fdff1496)"
  has5m "$out" && ok "enrolment also matches the GC_AGENT prefix (wa-worker-adhoc-*)" || bad "GC_AGENT prefix not matched: $out"
  out="$(argv_u "$TREAT_U" GC_AGENT=wa-workers-x)"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && ok "prefix match is on a name boundary (wa-workers-x is NOT wa-worker)" || bad "over-matching prefix: $out"
  out="$(run -- --model sonnet --effort xhigh --session-id "$TREAT_U" "$PROMPT")"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && ok "no template and no agent: not enrolled, untouched" || bad "unnamed launch touched: $out"
}

# A launch whose environment already carries a TTL decision is somebody's deliberate choice: overwriting it would make every
# session "5 min" (the control disappears) or silently undo an operator's override. Left alone, SKIP in the log, NAME only (never the value).
t_ambient_decides() {
  find_uuids; good_conf 100; local pair v out
  for pair in FORCE_PROMPT_CACHING_5M=1 CLAUDE_CODE_PROMPT_CACHE_TTL=1h CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL=5m ENABLE_PROMPT_CACHING_1H=1 ENABLE_PROMPT_CACHING_1H_BEDROCK=1 DISABLE_PROMPT_CACHING=1; do
    v="${pair%%=*}"; reset_log
    out="$(argv_u "$CTRL_U" GC_TEMPLATE=wa-worker GC_SESSION_NAME=amb1 "$pair")"
    [ "$out" = "$(plain_u "$CTRL_U" "$pair")" ] && grep -q "CACHE-TTL-AB SKIP template=wa-worker session=amb1 uuid=$CTRL_U .*decided by $v" "$LOG" && ! grep -q -F -e "$pair" "$LOG" && ! grep -q 'arm=' "$LOG" \
      && ok "ambient $v: left exactly as it came, SKIP logged with the NAME only, no arm drawn" || bad "ambient $v not respected: $out | $(cat "$LOG")"
  done
  reset_log; out="$(argv_u "$CTRL_U" GC_TEMPLATE=wa-worker FORCE_PROMPT_CACHING_5M=)"
  has5m "$out" && ok "a TTL variable set but EMPTY decides nothing: the session is enrolled and drawn" || bad "empty ambient variable blocked the draw: $out | $(cat "$LOG")"
}

t_split_extremes() {
  good_conf 0; local i n=0
  for i in 1 2 3 4 5 6; do has5m "$(argv_u "$(uuid_n $((200 + i)))" GC_TEMPLATE=wa-worker)" && n=$((n+1)); done
  [ "$n" -eq 0 ] && ok "treat_pct=0: no session treated (6/6 control)" || bad "treat_pct=0 treated $n"
  good_conf 100; n=0
  for i in 1 2 3 4 5 6; do has5m "$(argv_u "$(uuid_n $((200 + i)))" GC_TEMPLATE=wa-worker)" && n=$((n+1)); done
  [ "$n" -eq 6 ] && ok "treat_pct=100: every enrolled session treated (6/6)" || bad "treat_pct=100 treated only $n/6"
}

t_split_salt() {
  local i diff=0 a b
  for i in $(seq 1 12); do
    good_conf 50; a="$(arm_of "$(argv_u "$(uuid_n $((300 + i)))" GC_TEMPLATE=wa-worker)")"
    conf "salt=other-salt" "enroll=wa-worker" "treat_pct=50"; b="$(arm_of "$(argv_u "$(uuid_n $((300 + i)))" GC_TEMPLATE=wa-worker)")"
    [ "$a" != "$b" ] && diff=$((diff+1))
  done
  [ "$diff" -ge 2 ] && ok "a new salt reshuffles the split ($diff/12 sessions changed arm) — a new experiment is not the old one" || bad "salt does not reshuffle ($diff/12 changed)"
}

t_fail_open() {
  find_uuids; local out c
  conf "salt=t1" "enroll=wa-worker" "treat_pct=50; touch $W/pwned"; reset_log
  out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && ok "conf value with shell metacharacters: ignored, launch untouched" || bad "hostile conf value changed the launch: $out"
  [ ! -e "$W/pwned" ] && ok "conf values are never executed" || bad "conf value was EXECUTED"
  grep -q 'CACHE-TTL-AB WARN conf .* ignored' "$LOG" && ok "bad conf is a visible WARN, not silence" || bad "no WARN for bad conf"
  for c in "salt=t1|enroll=wa-worker|treat_pct=150" "salt=t1|enroll=wa-worker|treat_pct=abc" "salt=t1|enroll=wa-worker|treat_pct=" "salt=t1|enroll=wa-worker|treat_effort=high|treat_pct=50" \
           "salt=t1|enroll=wa-worker|nonsense=1|treat_pct=50" "enroll=wa-worker|treat_pct=50" "salt=t1|treat_pct=50" "garbage without equals"; do
    reset_log
    printf '%s\n' "$c" | tr '|' '\n' > "$CITY/.gc/cache-ttl-ab.conf"
    out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
    [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN' "$LOG" && ! grep -q 'arm=' "$LOG" && ok "invalid conf [$c]: launch untouched + WARN, no draw" || bad "invalid conf [$c] not fail-open: $out | $(cat "$LOG")"
  done
  # the conf EXISTS but cannot be read (claude-lowprio.sh reads it with `done < "$tt_conf"`): the inert state, never a default draw. Root
  # reads a chmod 000 file, so there the case cannot be injected: say so and count nothing.
  good_conf 100; chmod 000 "$CITY/.gc/cache-ttl-ab.conf"; reset_log
  if [ -r "$CITY/.gc/cache-ttl-ab.conf" ]; then echo "  - unreadable conf: NOT CHECKED (this user can read a chmod 000 file)"
  else
    out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker 2>"$W/unreadable.err")"
    [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN conf .* ignored' "$LOG" && ! grep -q 'arm=' "$LOG" \
      && ok "conf unreadable (chmod 000, 100% inside): claude STILL launches, untouched, WARN, no arm drawn" || bad "unreadable conf not fail-open: $out | $(cat "$LOG")"
  fi
  chmod 644 "$CITY/.gc/cache-ttl-ab.conf"
  good_conf 100; reset_log
  # no --effort in argv: the effort A/B's early-outs must not stop THIS experiment (they are independent stanzas)
  out="$(run GC_TEMPLATE=wa-worker -- --model sonnet --session-id "$TREAT_U" "$PROMPT")"
  has5m "$out" && ok "no --effort in argv: the cache TTL arm is still drawn and applied" || bad "no --effort case: $out | $(cat "$LOG")"
  reset_log; out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
  has5m "$out" && grep -q "CACHE-TTL-AB arm=treat template=wa-worker session=? uuid=$TREAT_U" "$LOG" && ok "no GC_SESSION_NAME: the draw does not need it (logged session=?)" || bad "no session name case: $out | $(cat "$LOG")"
  mkdir -p "$W/nobin"; ln -sf "$(command -v date)" "$W/nobin/date"; reset_log
  out="$(SHIM_PATH="$W/nobin" argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN .*shasum failed' "$LOG" && ok "shasum missing: claude STILL launches, launch untouched, WARN" || bad "missing shasum not fail-open: $out | $(cat "$LOG")"
  # a shasum that exits 0 and prints nothing, and one that prints a non-hex "digest": the second would make the arithmetic error out and, under `set -u`,
  # ABORT the launch (bash 3.2 and 5) — claude would never start. Both are a WARN and an untouched launch.
  mkdir -p "$W/emptysha" "$W/badsha"; ln -sf "$(command -v date)" "$W/emptysha/date"; ln -sf "$(command -v date)" "$W/badsha/date"
  printf '#!/bin/bash\nexit 0\n' > "$W/emptysha/shasum"; printf '#!/bin/bash\necho "zzzzzzzz  -"\n' > "$W/badsha/shasum"; chmod +x "$W/emptysha/shasum" "$W/badsha/shasum"
  reset_log; out="$(SHIM_PATH="$W/emptysha" argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN .*shasum failed' "$LOG" && ok "shasum that prints nothing (rc 0): launch untouched, WARN — empty is not an arm" || bad "empty shasum output: $out | $(cat "$LOG")"
  reset_log; out="$(SHIM_PATH="$W/badsha" argv_u "$TREAT_U" GC_TEMPLATE=wa-worker 2>"$W/bad.err")"
  [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN .*no hex digest' "$LOG" && ! grep -q 'arm=' "$LOG" && ok "shasum prints a non-hex digest: claude STILL launches, untouched, WARN, no arm drawn" || bad "non-hex digest aborted or was drawn on: [$out] | $(cat "$LOG") | $(cat "$W/bad.err")"
}

# treat_pct with >= 19 digits is a number bash's `[ -gt ]` cannot compare (rc 2 + "integer expression expected" on the agent's stderr):
# the check that sets the bad-conf flag must run on the LENGTH first, so a bad conf is the visible WARN, never a clean `arm=control`.
t_pct_digits() {
  find_uuids; local out p
  for p in 99999999999999999999 0000000000000000001 1000; do
    conf "salt=t1" "enroll=wa-worker" "treat_pct=$p"; reset_log
    out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker 2>"$W/pct.err")"
    if [ "$out" = "$(plain_u "$TREAT_U")" ] && grep -q 'CACHE-TTL-AB WARN conf .* ignored' "$LOG" && ! grep -q 'arm=' "$LOG" && ! grep -q 'integer expression' "$W/pct.err"; then
      ok "treat_pct=$p (${#p} digits): ignored with the WARN, no draw logged, stderr clean"
    else bad "treat_pct=$p (${#p} digits) not rejected cleanly: [$(printf '%s' "$out" | tr '\n' ' ')] log=[$(cat "$LOG")] stderr=[$(cat "$W/pct.err")]"; fi
  done
  for p in 050 100; do
    conf "salt=t1" "enroll=wa-worker" "treat_pct=$p"; reset_log
    out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker 2>"$W/pct.err")"
    has5m "$out" && grep -q "CACHE-TTL-AB arm=treat" "$LOG" && ! grep -q 'CACHE-TTL-AB WARN' "$LOG" && [ ! -s "$W/pct.err" ] \
      && ok "treat_pct=$p is still accepted and decided" || bad "treat_pct=$p wrongly rejected: $out | $(cat "$LOG") | $(cat "$W/pct.err")"
  done
}

# The two A/Bs are crossed (2x2): the hash INPUTS differ ("effort-ab:" / "cache-ttl-ab:"), so even with the same salt, pct and uuid the draws are
# independent. If they were not, "treated on both" and "treated on neither" would be the only cells and every effect would be confounded.
t_independent_cells() {
  good_conf 50; effort_conf 50
  local i out tt ef n_tt_ef=0 n_tt_c=0 n_c_ef=0 n_c_c=0
  for i in $(seq 1 40); do
    out="$(argv_u "$(uuid_n $((400 + i)))" GC_TEMPLATE=wa-worker)"
    has5m "$out" && tt=1 || tt=0
    [ "$(printf '%s\n' "$out" | sed -n 's/^arg4=\[\(.*\)\]$/\1/p')" = "high" ] && ef=1 || ef=0
    case "$tt$ef" in 11) n_tt_ef=$((n_tt_ef+1)) ;; 10) n_tt_c=$((n_tt_c+1)) ;; 01) n_c_ef=$((n_c_ef+1)) ;; 00) n_c_c=$((n_c_c+1)) ;; esac
  done
  [ "$n_tt_ef" -gt 0 ] && [ "$n_tt_c" -gt 0 ] && [ "$n_c_ef" -gt 0 ] && [ "$n_c_c" -gt 0 ] \
    && ok "same salt, same pct, same uuids: all four (TTL x effort) cells occur ($n_tt_ef/$n_tt_c/$n_c_ef/$n_c_c) — the draws are independent" \
    || bad "the TTL draw is correlated with the effort draw: cells both-treated=$n_tt_ef ttl-only=$n_tt_c effort-only=$n_c_ef neither=$n_c_c"
  noconf
}

# both stanzas act on the SAME launch: a session treated on both has --effort rewritten AND the variable exported, nothing else moved
t_both_stanzas_act() {
  find_uuids; good_conf 100; effort_conf 100
  local out; out="$(argv_u "$TREAT_U" GC_TEMPLATE=wa-worker)"
  [ "$out" = "$(plain_u "$TREAT_U" | sed 's/^arg4=\[xhigh\]/arg4=[high]/')"$'\n'"$force5m_line" ] && ok "treated on both A/Bs: --effort high AND FORCE_PROMPT_CACHING_5M=1, the rest of argv untouched" || bad "combined treatment wrong: $out"
  noconf
}

# The launcher writes the log the reader parses: a format change on either side must break HERE, not silently in a report.
t_log_parses_in_reader() {
  if [ ! -f "$READER" ]; then bad "reader not found at $READER"; return; fi
  find_uuids; good_conf 50; reset_log
  argv_u "$TREAT_U" GC_TEMPLATE=wa-worker GC_SESSION_NAME=r1 >/dev/null; argv_u "$CTRL_U" GC_TEMPLATE=gastown.dog GC_AGENT=gastown.dog-3 GC_SESSION_NAME=r2 >/dev/null
  argv_u "$CTRL_U" GC_TEMPLATE=wa-worker FORCE_PROMPT_CACHING_5M=1 >/dev/null     # a SKIP line
  local got; got="$(python3 -I - "$READER" "$LOG" "$TREAT_U" "$CTRL_U" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ttl_report", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
arms, conflicts, seen, malformed, skipped = m.read_arms(open(sys.argv[2]).read().splitlines())
print(arms.get(sys.argv[3]), arms.get(sys.argv[4]), conflicts, seen, malformed, skipped)
PY
)"
  [ "$got" = "('treat', 'wa-worker') ('control', 'gastown.dog') 0 2 0 1" ] && ok "the lines the launcher really wrote parse in the reader: 2 arms (right uuid, right arm, right template), the SKIP counted apart, 0 malformed" || bad "reader cannot read the launcher's log: [$got]"
}

echo "== inert by default"; t_inert_without_conf
echo "== arms: exactly one variable moves"; t_arms_and_one_variable
echo "== the unit of randomization is the session (uuid), not the (repeating) session name"; t_unit_sampling; t_unit_name_independent; t_unit_resume; t_unit_no_identity
echo "== enrolment scope"; t_enrollment_scope
echo "== a TTL decision already in the environment is respected"; t_ambient_decides
echo "== split properties"; t_split_extremes; t_split_salt
echo "== fail-open"; t_fail_open
echo "== treat_pct: the digit cap (bash cannot compare a 19+ digit number)"; t_pct_digits
echo "== crossed with the effort A/B"; t_independent_cells; t_both_stanzas_act
echo "== launcher log <-> reader contract"; t_log_parses_in_reader

# ---- mutation controls: each mutant of the wrapper must be rejected by at least one check ----------------
mutant() { # name, sed-script, case-function. A subshell inherits the functions/vars; only WRAPPER is swapped.
  local name="$1" script="$2" fn="$3" m="$W/mutant-$RANDOM.sh" nfail
  sed "$script" "$WRAPPER" > "$m"
  if cmp -s "$m" "$WRAPPER"; then bad "mutant '$name': the sed did not change the wrapper — the control is blind"; return; fi
  nfail="$( WRAPPER="$m"; PASS=0; FAIL=0; "$fn" >/dev/null 2>&1; echo "$FAIL" )"
  if [ "$nfail" != "0" ]; then ok "mutant '$name' rejected ($nfail check(s) failed against it)"; else bad "mutant '$name' SURVIVED (every check passed against the broken wrapper)"; fi
}
echo "== mutation controls"
mutant "treat decision inverted"                      's/\[ "\$tt_n" -lt "\$tt_pct" \]/[ "$tt_n" -ge "$tt_pct" ]/'                 t_split_extremes
mutant "treated arm exports nothing"                  's/export FORCE_PROMPT_CACHING_5M=1/true/'                                    t_arms_and_one_variable
mutant "treated arm exports a second TTL variable"    's/export FORCE_PROMPT_CACHING_5M=1/export FORCE_PROMPT_CACHING_5M=1 CLAUDE_CODE_PROMPT_CACHE_TTL=5m/' t_arms_and_one_variable
mutant "control arm exported too"                     's/^\( *\)note "CACHE-TTL-AB arm=control/\1export FORCE_PROMPT_CACHING_5M=1; note "CACHE-TTL-AB arm=control/' t_arms_and_one_variable
mutant "ambient TTL decision ignored"                 's/elif \[ -n "\$tt_amb" \]; then/elif false; then/'                          t_ambient_decides
mutant "ambient but EMPTY variable counts as set"     's/\${!tt_name:-}/${!tt_name+x}/'                                              t_ambient_decides
mutant "one ambient variable dropped from the list"   's/ CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL / /'                                  t_ambient_decides
mutant "SKIP line echoes the variable's value"        's/decided by \$tt_amb in/decided by $tt_amb=${!tt_amb} in/'                  t_ambient_decides
mutant "kill switch file ignored"                     's/ \&\& \[ ! -e "\$city\/.gc\/no-cache-ttl-ab" \]//'                          t_inert_without_conf
mutant "GC_CACHE_TTL_AB=0 ignored"                    's/ \&\& \[ "\${GC_CACHE_TTL_AB:-}" != "0" \]//'                               t_inert_without_conf
mutant "bad conf no longer fail-open"                 's/if \[ -n "\$tt_bad" \]; then/if false; then/'                              t_fail_open
mutant "enrolment ignored (everyone is drawn)"        's/if \[ -n "\$tt_in" \]; then/if true; then/'                                 t_enrollment_scope
mutant "enrolment prefix over-matches"                's/"\$tt_t"|"\$tt_t"-\*)/"$tt_t"|"$tt_t"*)/'                                   t_enrollment_scope
# the draw must be per SESSION (uuid), independent of the effort A/B, and keyed by the salt
mutant "arm hashes the session NAME (slot = unit): sampling"  's/cache-ttl-ab:\$tt_salt:\$tt_uuid/cache-ttl-ab:$tt_salt:$tt_sn/'      t_unit_sampling
mutant "arm hashes the session NAME (slot = unit): identity"  's/cache-ttl-ab:\$tt_salt:\$tt_uuid/cache-ttl-ab:$tt_salt:$tt_sn/'      t_unit_name_independent
mutant "arm hashes name AND uuid (a rename moves it)"         's/cache-ttl-ab:\$tt_salt:\$tt_uuid/cache-ttl-ab:$tt_salt:$tt_sn:$tt_uuid/' t_unit_name_independent
mutant "hash input shared with the effort A/B (not crossed)"  's/cache-ttl-ab:\$tt_salt:/effort-ab:$tt_salt:/'                        t_independent_cells
mutant "salt left out of the hash"                            's/cache-ttl-ab:\$tt_salt:\$tt_uuid/cache-ttl-ab::$tt_uuid/'          t_split_salt
mutant "uuid shape not validated"                             's/if ! is_uuid "\$tt_uuid"; then/if false; then/'                    t_unit_no_identity
mutant "--resume ignored"                                     's/--session-id|--resume) tt_uuid=/--session-id) tt_uuid=/'           t_unit_resume
mutant "--session-id= form ignored"                           's/--session-id=\*) tt_uuid=.*;;/--session-id=*) ;;/'                 t_unit_resume
mutant "bogus session id echoed to the log"                   's/(value of \${#tt_uuid} chars)/(value [$tt_uuid])/'                 t_unit_no_identity
mutant "treat_pct digit cap removed (19+ digits accepted)"    's/\[ "\${#tt_pct}" -gt 3 \] || //'                                   t_pct_digits
mutant "shasum digest not validated as hex"                   's/if \[ "\${#tt_h8}" -ne 8 \] || \[ -n "\${tt_h8\/\/\[0-9a-fA-F\]\/}" \]; then/if false; then/' t_fail_open
echo; echo "$PASS ok, $FAIL failed"
[ "$FAIL" -eq 0 ]
