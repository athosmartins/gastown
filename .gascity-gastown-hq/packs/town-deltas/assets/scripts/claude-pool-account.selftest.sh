#!/usr/bin/env bash
# claude-pool-account.selftest.sh — ga-8hcnvb.1: the pool's Claude account is DATA in a Keychain item, and a single
# daemon decides which account that item holds.
#
# Two halves, one file, because either half alone is worth nothing:
#   A. WRAPPER (claude-lowprio.sh, the last hop before `claude`): a pool session is pointed at the pool item
#      (CLAUDE_SECURESTORAGE_CONFIG_DIR + USER) ONLY when the item exists, and never otherwise — fail-open.
#   B. DAEMON (claude-pool-account.py): failover when the active account is rejected, failback at the stored
#      reset time, the decision published for the WhatsApp services, no token ever in argv / logs.
#
# HERMETIC: a fake `security` (state in a temp dir), a fake `claude`, a fake probe and a fake vault. Nothing here
# touches the real Keychain, the real vault or the network.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER="${CLAUDE_POOL_WRAPPER:-$SELF_DIR/claude-lowprio.sh}"
DAEMON="${CLAUDE_POOL_DAEMON:-$SELF_DIR/claude-pool-account.py}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

[ -f "$WRAPPER" ] || { echo "FATAL: wrapper not found at $WRAPPER"; exit 1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/claude-pool-account-selftest.XXXXXX")"
# No scratch directory is not a scratch directory called "": every fake below is built under $W, and without them `security` on PATH is the
# REAL one (ga-xknkke: a fixture token, sk-ant-oat01-ALLOWED, was found in the real Keychain). Stop before anything runs.
if [ -z "$W" ] || [ ! -d "$W" ] || [ ! -w "$W" ]; then echo "FATAL: no scratch directory (mktemp -d failed under TMPDIR='${TMPDIR:-/tmp}'): nothing was run"; exit 2; fi
cleanup() { chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"; }   # B50 makes a directory read-only: undo it if the run is interrupted there
trap cleanup EXIT

field() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -1; }

# ── hermetic ENVIRONMENT (ga-xknkke) ───────────────────────────────────────────────────────────────
# "Nothing here touches the real X" has to cover what this shell INHERITED, not only what it builds. The in-process snippets below
# (B18, B24, B35, B44 ...) import the daemon in THIS process, and its log() appends to $GC_CITY_PATH/.gc/logs/claude-pool-account.log:
# run from an agent (GC_CITY_PATH = the live city) the selftest wrote `x@t.test rejected ... until 2033`, `far@t`, `junk@t` into the
# PRODUCTION log - where they read as real accounts being exhausted, in the one file read when a pool switch is investigated.
#   CALLER_*  what the run inherited (a stand-in city is planted when it inherited none, so the check at the end always has a log to
#             watch and this file proves the guard in any shell, not only inside an agent).
#   the guard every path the daemon takes from the environment - or falls back to LIVE when it is unset (DEFAULT_STATE,
#             DEFAULT_ACCOUNTS_LIB, ~/.gastown/claude-pool-cred) - points at scratch, once, for the whole file. Unsetting would be worse.
ACCT_LIB="${CLAUDE_POOL_ACCOUNTS_LIB:-/Users/athos/gt/whatsapp_automation/lib/claude_account_pool.py}"   # an input of THIS file (the lib under test), read before the guard overwrites the variable
CALLER_CITY="${GC_CITY_PATH-}"
if [ -z "$CALLER_CITY" ]; then
  CALLER_CITY="$W/caller-city"; mkdir -p "$CALLER_CITY/.gc/logs"; : > "$CALLER_CITY/.gc/logs/claude-pool-account.log"
  export GC_CITY_PATH="$CALLER_CITY"
fi
CALLER_LOG="$CALLER_CITY/.gc/logs/claude-pool-account.log"
caller_log_size() { if [ -f "$CALLER_LOG" ]; then wc -c < "$CALLER_LOG" | tr -d ' '; else echo absent; fi; }
CALLER_LOG_SIZE_BEFORE="$(caller_log_size)"
# The same question for the credentials file the daemon now writes (ga-6gat1o). The real one is where the daemon points when nothing seals it:
# CLAUDE_POOL_CRED_DIR, else GC_POOL_CRED_DIR, else $HOME/.gastown/claude-pool-cred - the daemon's own precedence, read BEFORE the guard below
# repoints all three. Only its METADATA is ever looked at (inode:size:mtime): the secret in it is never opened by this file.
REAL_CRED="${CLAUDE_POOL_CRED_DIR:-${GC_POOL_CRED_DIR:-${HOME-}/.gastown/claude-pool-cred}}/.credentials.json"
cred_sig() { # cred_sig <path>  ->  inode:size:mtime | absent | nao-medido (a file that is there and whose metadata could not be read)
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then echo absent; return; fi
  stat -f '%i:%z:%m' "$1" 2>/dev/null || stat -c '%i:%s:%Y' "$1" 2>/dev/null || echo nao-medido
}
REAL_CRED_SIG_BEFORE="$(cred_sig "$REAL_CRED")"

AMBIENT="$W/ambient"; mkdir -p "$AMBIENT/city/.gc/logs" "$AMBIENT/home/.gastown"
export GC_CITY_PATH="$AMBIENT/city" HOME="$AMBIENT/home" CLAUDE_POOL_STATE="$AMBIENT/state.json" \
       CLAUDE_POOL_CRED_DIR="$AMBIENT/home/.gastown/claude-pool-cred" CLAUDE_POOL_ACCOUNTS_LIB="$AMBIENT/no-accounts-lib.py"
# the rest are switches/overrides a pool session or an operator may have set: not inputs of this file (each test names its own)
unset GC_POOL_CRED_DIR CLAUDE_POOL_NOW CLAUDE_POOL_PROBE_URL GC_POOL_ACCOUNT CLAUDE_SECURESTORAGE_CONFIG_DIR
# ga-8hcnvb.2.1: the Escape reads tmux and ps and has its own kill switch. A caller that has any of these set would point the daemon at its
# real sessions (or switch the feature off under test): each test names what it needs.
unset GC_POOL_UNSTICK CLAUDE_POOL_TMUX CLAUDE_POOL_TMUX_SOCKET CLAUDE_POOL_PS

# ── A. wrapper ─────────────────────────────────────────────────────────────────────────────────────
echo "A. wrapper (claude-lowprio.sh)"
PY3="${CLAUDE_POOL_PY:-/usr/bin/python3}"; [ -x "$PY3" ] || PY3="$(command -v python3)"   # the interpreter launchd runs (3.9), not whichever is first on PATH

BIN="$W/bin"; mkdir -p "$BIN" "$W/city/.gc/logs"
# fake claude: reports the two variables the wrapper may export, plus argv, one fact per line
cat > "$BIN/fake-claude" <<'EOF'
#!/bin/bash
echo "secstore=${CLAUDE_SECURESTORAGE_CONFIG_DIR-<unset>}"
echo "user=${USER-<unset>}"
echo "argc=$#"
i=0; for a in "$@"; do i=$((i+1)); printf 'arg%d=[%s]\n' "$i" "$a"; done
EOF
# fake security: `find-generic-password` succeeds iff $FAKE_KC/<service> exists; records every argv line
cat > "$BIN/security" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_KC/argv.log"
[ "$1" = "find-generic-password" ] || exit 1
svc=""; while [ $# -gt 0 ]; do [ "$1" = "-s" ] && svc="$2"; shift; done
[ -e "$FAKE_KC/items/$svc" ]
EOF
chmod +x "$BIN/fake-claude" "$BIN/security"

POOL_DIR="$W/home/.gastown/claude-pool-cred"
POOL_HASH="$(printf '%s' "$POOL_DIR" | shasum -a 256 | cut -c1-8)"
SVC="Claude Code-credentials-$POOL_HASH"

new_kc() { rm -rf "$W/kc"; mkdir -p "$W/kc/items"; export FAKE_KC="$W/kc"; : > "$W/city/.gc/logs/claude-pool-account.log"; rm -f "$W/city/.gc/no-pool-account" "$W/city/.gc/pool-account-degraded"; }
run_wrapper() { # run_wrapper [env assignments...] -- args...
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift
  env -i HOME="$W/home" PATH="$BIN:/usr/bin:/bin" GC_CITY_PATH="$W/city" GC_LOWPRIO=0 \
      GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude" GC_POOL_CRED_DIR="$POOL_DIR" FAKE_KC="${FAKE_KC:-}" ${envs[@]+"${envs[@]}"} \
      "$WRAPPER" "$@" 2>/dev/null
}

new_kc; touch "$FAKE_KC/items/$SVC"
out="$(run_wrapper USER=athos -- --model haiku)"
[ "$(field secstore "$out")" = "$POOL_DIR" ] && ok "A1 item present -> CLAUDE_SECURESTORAGE_CONFIG_DIR points at the pool dir" \
  || bad "A1 item present -> expected secstore=$POOL_DIR, got '$(field secstore "$out")'"
[ "$(field user "$out")" = "athos" ] && ok "A1b USER is passed through" || bad "A1b USER not exported ('$(field user "$out")')"
[ "$(field argc "$out")" = "2" ] && [ "$(field arg1 "$out")" = "[--model]" ] && ok "A1c argv untouched" || bad "A1c argv changed: $out"

new_kc
out="$(run_wrapper USER=athos -- --model haiku)"
[ "$(field secstore "$out")" = "<unset>" ] && ok "A2 item absent -> variable NOT exported (fail-open to the ambient login)" \
  || bad "A2 item absent but secstore='$(field secstore "$out")'"

new_kc; touch "$FAKE_KC/items/$SVC"
out="$(run_wrapper USER=athos GC_POOL_ACCOUNT=0 -- x)"
[ "$(field secstore "$out")" = "<unset>" ] && ok "A3 GC_POOL_ACCOUNT=0 -> not exported" || bad "A3 kill switch (env) ignored"

new_kc; touch "$FAKE_KC/items/$SVC" "$W/city/.gc/no-pool-account"
out="$(run_wrapper USER=athos -- x)"
[ "$(field secstore "$out")" = "<unset>" ] && ok "A4 .gc/no-pool-account -> not exported" || bad "A4 kill switch (file) ignored"

new_kc; touch "$FAKE_KC/items/$SVC"
out="$(run_wrapper USER=athos CLAUDE_SECURESTORAGE_CONFIG_DIR=/operator/choice -- x)"
[ "$(field secstore "$out")" = "/operator/choice" ] && ok "A5 an operator-set CLAUDE_SECURESTORAGE_CONFIG_DIR is left alone" \
  || bad "A5 operator value overwritten: '$(field secstore "$out")'"

new_kc; touch "$FAKE_KC/items/$SVC"
out="$(run_wrapper -- x)"   # no USER in the environment at all (tmux / launchd can do this)
[ -n "$(field user "$out")" ] && [ "$(field user "$out")" != "<unset>" ] && ok "A6 USER missing from env -> derived, never left empty" \
  || bad "A6 USER still unset: '$(field user "$out")'"

new_kc; touch "$FAKE_KC/items/$SVC"
run_wrapper USER=athos -- x >/dev/null
if [ ! -s "$FAKE_KC/argv.log" ]; then bad "A7 vacuous: the fake security was never called"
elif grep -qE '(^| )-[a-zA-Z]*[wg]( |$)' "$FAKE_KC/argv.log" 2>/dev/null; then bad "A7 wrapper asked security to PRINT the secret (-w/-g): $(cat "$FAKE_KC/argv.log")"
else ok "A7 wrapper only checks existence (never -w/-g)"; fi

# A8 no `security` binary at all. PATH=/usr/bin:/bin is NOT that on macOS (`security` is /usr/bin/security): this test
# used to run the REAL security against the REAL login Keychain and pass on its answer (44, "no such item"), so the
# no-binary path (rc=127) was never reached and no test could see 127 being read as "the item exists" (gate ga-rtavdh).
# So: a PATH directory holding exactly what the wrapper runs here (date, ps, shasum, sleep, id) and no `security`; proof
# that this PATH really cannot resolve `security`; and the SKIP line must say rc=127 - 44, 124 and 36 also launch
# claude without the variable, so the launch alone cannot tell which path ran.
NOSEC="$W/nosec"; mkdir -p "$NOSEC"; nosec_ok=1
for t in date ps shasum sleep id; do
  for d in /bin /usr/bin; do [ -x "$d/$t" ] && { ln -sf "$d/$t" "$NOSEC/$t"; break; }; done
  [ -x "$NOSEC/$t" ] || nosec_ok=0
done
env -i PATH="$NOSEC" /bin/bash -c 'command -v security' >/dev/null 2>&1 && nosec_ok=0
new_kc
out="$(env -i HOME="$W/home" PATH="$NOSEC" USER=athos GC_CITY_PATH="$W/city" GC_LOWPRIO=0 GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude" GC_POOL_CRED_DIR="$POOL_DIR" "$WRAPPER" x 2>/dev/null)"
if [ "$nosec_ok" != "1" ]; then bad "A8 vacuous: could not build a PATH that has the wrapper's tools and no \`security\`"
elif [ "$(field argc "$out")" = "1" ] && [ "$(field secstore "$out")" = "<unset>" ] \
     && grep -q "POOL-ACCT SKIP.*security rc=127;" "$W/city/.gc/logs/claude-pool-account.log"; then
  ok "A8 no \`security\` binary at all -> claude still launches, variable not exported, and the SKIP line says rc=127"
else bad "A8 no security binary: out='$(printf '%s' "$out" | tr '\n' ' ')' log: $(tail -n 1 "$W/city/.gc/logs/claude-pool-account.log")"; fi

new_kc; touch "$FAKE_KC/items/$SVC"
run_wrapper USER=athos -- x >/dev/null
grep -q "POOL-ACCT SET" "$W/city/.gc/logs/claude-pool-account.log" && ok "A9 one POOL-ACCT SET line in claude-pool-account.log" || bad "A9 no POOL-ACCT SET line: $(cat "$W/city/.gc/logs/claude-pool-account.log")"
[ "$(grep -c "POOL-ACCT" "$W/city/.gc/logs/claude-lowprio.log" 2>/dev/null || true)" = "0" ] && ok "A9a the lowprio log keeps its one-line-per-launch contract (no POOL-ACCT lines)" || bad "A9a POOL-ACCT lines leaked into claude-lowprio.log"
grep -q "sk-ant-" "$W/city/.gc/logs/claude-pool-account.log" && bad "A9b log carries a token shape" || ok "A9b log carries no token shape"

# A9c the CONTRACT between the two halves (ga-8hcnvb.2.1): the daemon finds the pool sessions it may press Escape in by the wrapper's SET
# line - pid, agent, item - and a line the wrapper writes but the daemon cannot read is a session that is never unstuck, in silence. So
# the line is produced by the REAL wrapper (a fake claude that says its own pid: the wrapper exec's it, so that pid is the one logged) and
# read by the daemon's own SET_RE / pool_agent / item_service - not by a fixture written to look like it.
cat > "$BIN/fake-claude-pid" <<'EOF'
#!/bin/bash
echo "mypid=$$"
EOF
chmod +x "$BIN/fake-claude-pid"
contract() { # contract <the SET line> <the pid claude says it has>  ->  "<pid matches> <agent> <item matches> <pool role?> match" | "no-match"
  env -i GC_CITY_PATH="$W/city" CLAUDE_POOL_CRED_DIR="$POOL_DIR" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
mt = m.SET_RE.fullmatch(sys.argv[2].strip())
if not mt: print("no-match"); sys.exit(0)
print(int(mt.group(2)) == int(sys.argv[3]), mt.group(3), mt.group(4) == m.item_service(), m.pool_agent(mt.group(3)), "match")' "$DAEMON" "$1" "$2" 2>&1 | tail -n 1
}
if [ -f "$DAEMON" ]; then
  new_kc; touch "$FAKE_KC/items/$SVC"
  out="$(run_wrapper USER=athos GC_AGENT=gastown.dog-9 GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude-pid" -- x)"
  mypid="$(field mypid "$out")"; line="$(grep 'POOL-ACCT SET' "$W/city/.gc/logs/claude-pool-account.log" | tail -n 1)"
  got="$(contract "$line" "$mypid")"
  [ -n "$mypid" ] && [ "$got" = "True gastown.dog-9 True True match" ] \
    && ok "A9c the real wrapper's SET line is read back by the daemon: claude's own pid, GC_AGENT, the pool item - and the agent is a pool role" \
    || bad "A9c pid=$mypid line='$line' daemon read: $got"
  new_kc; touch "$FAKE_KC/items/$SVC"
  out="$(run_wrapper USER=athos GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude-pid" -- x)"
  mypid="$(field mypid "$out")"; line="$(grep 'POOL-ACCT SET' "$W/city/.gc/logs/claude-pool-account.log" | tail -n 1)"
  got="$(contract "$line" "$mypid")"
  [ -n "$mypid" ] && [ "$got" = "True ? True False match" ] \
    && ok "A9d a session with no GC_AGENT logs agent=? - still a line the daemon reads, but no pool role: it is never pressed" \
    || bad "A9d pid=$mypid line='$line' daemon read: $got"
else
  bad "A9c daemon not found at $DAEMON"
fi

new_kc; touch "$FAKE_KC/items/$SVC"
mkdir -p "$W/hang"; cat > "$W/hang/security" <<'EOF'
#!/bin/bash
sleep 30
EOF
chmod +x "$W/hang/security"
t0=$(date +%s)
out="$(env -i HOME="$W/home" PATH="$W/hang:/usr/bin:/bin" USER=athos GC_CITY_PATH="$W/city" GC_LOWPRIO=0 GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude" GC_POOL_CRED_DIR="$POOL_DIR" GC_POOL_SECURITY_TIMEOUT=1 FAKE_KC="$FAKE_KC" "$WRAPPER" x 2>/dev/null)"
t1=$(date +%s)
[ "$(field argc "$out")" = "1" ] && [ "$(field secstore "$out")" = "<unset>" ] && [ $((t1 - t0)) -lt 15 ] \
  && ok "A10 a hanging \`security\` is cut off by the timeout -> claude launches without the variable ($((t1 - t0))s)" \
  || bad "A10 hanging security stalled or broke the launch (${t1}-${t0}): $out"
grep -q "POOL-ACCT SKIP.*rc=124" "$W/city/.gc/logs/claude-pool-account.log" \
  && ok "A10b ...and the SKIP line says WHY: security timed out (rc=124), which is not 'there is no item'" \
  || bad "A10b the SKIP line does not carry the timeout: $(tail -n 2 "$W/city/.gc/logs/claude-pool-account.log")"

# A11 the SKIP line carries the exit status of `security`: 'no item' (44, expected until the daemon seeds it) must not read the same
# as 'could not look' (locked keychain, wedged security, no binary) when someone asks why a pool session is on the ambient login.
for rc in 44 36; do
  new_kc; mkdir -p "$W/rc$rc"; printf '#!/bin/bash\nexit %s\n' "$rc" > "$W/rc$rc/security"; chmod +x "$W/rc$rc/security"
  out="$(env -i HOME="$W/home" PATH="$W/rc$rc:/usr/bin:/bin" USER=athos GC_CITY_PATH="$W/city" GC_LOWPRIO=0 GC_LOWPRIO_CLAUDE_BIN="$BIN/fake-claude" GC_POOL_CRED_DIR="$POOL_DIR" "$WRAPPER" x 2>/dev/null)"
  [ "$(field secstore "$out")" = "<unset>" ] && grep -q "POOL-ACCT SKIP.*rc=$rc" "$W/city/.gc/logs/claude-pool-account.log" \
    && ok "A11 security exits $rc -> not exported, and the SKIP line says rc=$rc" \
    || bad "A11 security exits $rc: secstore='$(field secstore "$out")' log: $(tail -n 1 "$W/city/.gc/logs/claude-pool-account.log")"
done

# A12 ga-8hcnvb.3: the degraded marker (written by claude-pool-guard.py when the per-version self-test of claude fails) means "claude
# no longer reads the pool item": a session pointed at an item claude does not read is 'not logged in', so NO launch is pointed at it
# while the marker is there - an agent started in that state runs on the ambient login - and the item is untouched.
new_kc; touch "$FAKE_KC/items/$SVC" "$W/city/.gc/pool-account-degraded"
out="$(run_wrapper USER=athos -- --model haiku)"
[ "$(field secstore "$out")" = "<unset>" ] && [ "$(field argc "$out")" = "2" ] && [ "$(field arg1 "$out")" = "[--model]" ] \
  && ok "A12 degraded marker + item present -> variable NOT exported, claude still launches with its argv" \
  || bad "A12 degraded marker ignored or launch broken: $(printf '%s' "$out" | tr '\n' ' ')"
grep -q "POOL-ACCT SKIP disabled by .*pool-account-degraded" "$W/city/.gc/logs/claude-pool-account.log" \
  && ok "A12b ...and the SKIP line names the marker (so 'why is this session on the ambient login' has an answer)" \
  || bad "A12b SKIP line does not name the marker: $(tail -n 1 "$W/city/.gc/logs/claude-pool-account.log")"
[ -e "$FAKE_KC/items/$SVC" ] && ok "A12c ...and the wrapper never touches the item (a LIVE session may be following it)" || bad "A12c the item is gone"
rm -f "$W/city/.gc/pool-account-degraded"
out="$(run_wrapper USER=athos -- x)"
[ "$(field secstore "$out")" = "$POOL_DIR" ] && ok "A12d marker removed -> the next launch is pointed at the pool item again (no other state to clear)" \
  || bad "A12d marker removed but secstore='$(field secstore "$out")'"

# ── B. daemon ──────────────────────────────────────────────────────────────────────────────────────
echo
echo "B. daemon (claude-pool-account.py)"

# ACCT_LIB: read above, before the environment guard repoints CLAUDE_POOL_ACCOUNTS_LIB (this file's input AND the daemon's seam)
BB="$W/bbin"; mkdir -p "$BB"

# fake `security`: the subset the daemon uses. `-i` reads commands from stdin (so no secret is ever in argv);
# the item store is $FAKE_KC/items/<service> holding the hex the daemon wrote.
cat > "$BB/security" <<'EOF'
#!/bin/bash
KC="$FAKE_KC"; echo "ARGV: $*" >> "$KC/argv.log"
run_cmd() {
  local sub="$1" svc="" hex="" w=0; shift
  while [ $# -gt 0 ]; do case "$1" in -s) svc="$2"; shift ;; -X) hex="$2"; shift ;; -w) w=1 ;; esac; shift; done
  case "$sub" in
    add-generic-password) [ -e "$KC/refuse-writes" ] && { echo "security: write refused (selftest)" >&2; return 1; }
                          [ -n "$svc" ] && [ -n "$hex" ] || return 1
                          # two ways a write can report success and still not leave the credential that was asked for
                          [ -e "$KC/write-lands-nothing" ] && { echo "DROPPED $svc" >> "$KC/dropped.log"; return 0; }
                          [ -e "$KC/write-lands-other" ] && hex="$(printf '%s' '{"claudeAiOauth":{"accessToken":"selftest-some-other-credential"}}' | xxd -p | tr -d '\n')"
                          printf '%s' "$hex" > "$KC/items/$svc"; echo "WRITE $svc" >> "$KC/writes.log" ;;
    find-generic-password) [ -e "$KC/locked" ] && { echo "security: User interaction is not allowed." >&2; return 36; }
                           [ -e "$KC/items/$svc" ] || { echo "security: The specified item could not be found in the keychain." >&2; return 44; }
                           if [ "$w" = 1 ]; then xxd -r -p "$KC/items/$svc"; echo
                           else # attributes only, as the real one prints them without -w/-g; mdat (UTC, 14 digits) only when the scenario sets one
                             echo 'keychain: "/fake/login.keychain-db"'; echo 'attributes:'; echo '    "acct"<blob>="athos"'
                             [ -s "$KC/mdat" ] && printf '    "mdat"<timedate>=0x%s00  "%sZ\\000"\n' "$(printf '%sZ' "$(cat "$KC/mdat")" | xxd -p | tr -d '\n')" "$(cat "$KC/mdat")"
                           fi ;;
    *) return 1 ;;
  esac
}
if [ "${1:-}" = "-i" ]; then
  while IFS= read -r line; do eval "set -- $line"; run_cmd "$@" || exit $?; done
else run_cmd "$@"; fi
EOF
# fake vault: `secret claude-oauth-token-<email>` -> $VAULT/<email>; absent -> exit 4 "Not found" (as the real one); every call is
# logged to $VAULT/.calls (dotfile: `rm $VAULT/*` leaves it); $VAULT/.broken makes the vault UNREADABLE (exit 1, not 'Not found')
cat > "$BB/secret" <<'EOF'
#!/bin/bash
e="${1#claude-oauth-token-}"
echo "$e" >> "$VAULT/.calls"
if [ -e "$VAULT/.broken" ]; then echo "secret: bw serve unreachable (selftest)" >&2; exit 1; fi
if [ -s "$VAULT/$e" ]; then cat "$VAULT/$e"; exit 0; fi
echo "secret: Not found." >&2; exit 4
EOF
# fake `ps` (the daemon lists young claude processes when it finds a foreign credential): $FAKE_KC/ps.out is the listing, ps-broken fails it
cat > "$BB/ps" <<'EOF'
#!/bin/bash
[ -e "$FAKE_KC/ps-broken" ] && { echo "ps: operation not permitted (selftest)" >&2; exit 1; }
cat "$FAKE_KC/ps.out" 2>/dev/null; exit 0
EOF
chmod +x "$BB/security" "$BB/secret" "$BB/ps"

# ── fake tmux and fake ps for the Escape (ga-8hcnvb.2.1) ─────────────────────────────────────────
# No real process and no real pane exists in this file: a pane is a few lines in $TMUXD, a pid is a number. The daemon reaches both through
# seams (CLAUDE_POOL_TMUX, CLAUDE_POOL_PS), and run_d always sets them: a test run can never press a key in a real session.
#   $TMUXD/panes.txt   what `tmux list-panes -a -F '#{pane_id} #{pane_pid} #{pane_dead}'` prints
#   $TMUXD/screen.<n>  what capture-pane prints for %<n>; NO file = a pane whose screen cannot be read
#   $TMUXD/ps.table    what `ps -axo pid=,ppid=,lstart=` prints
#   $TMUXD/keys.log    every send-keys ("%<n> <keys>"); $TMUXD/calls.log every tmux call ("<socket> <args>"); $TMUXD/ps.calls every ps call
# Knobs (files): down (tmux fails as with no server) | send-fails | ps-broken | esc-ignored (an Escape that does not take: by default it
# leaves the pane on after-esc.txt, the prompt) | screen2.<n> (what the 2nd capture of a run on shows: the pane changed between the scan
# and the key) | pid2.<n> (display-message names another process: the pane is not the one the scan saw).
TMUXD="$W/tmuxd"
{ echo '#!/bin/bash'; echo "D='$TMUXD'"; cat <<'EOF'; } > "$BB/tmux"
sock=""
[ "${1:-}" = "-L" ] && { sock="$2"; shift 2; }
echo "$sock $*" >> "$D/calls.log"
[ -e "$D/down" ] && { echo "no server running on /private/tmp/tmux-501/$sock (selftest)" >&2; exit 1; }
cmd="${1:-}"; shift
tgt=""; rest=()
while [ $# -gt 0 ]; do
  if [ "$1" = "-t" ]; then tgt="${2:-}"; shift 2; continue; fi
  rest+=("$1"); shift
done
n="${tgt#%}"
case "$cmd" in
  list-panes) cat "$D/panes.txt" 2>/dev/null ;;
  capture-pane)
    [ -f "$D/screen.$n" ] || { echo "can't find pane: $tgt" >&2; exit 1; }
    c=$(( $(cat "$D/cap.$n" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$D/cap.$n"
    if [ "$c" -ge 2 ] && [ -f "$D/screen2.$n" ]; then cat "$D/screen2.$n"; else cat "$D/screen.$n"; fi ;;
  display-message)
    if [ -f "$D/pid2.$n" ]; then cat "$D/pid2.$n"; else awk -v id="$tgt" '$1 == id { print $2 }' "$D/panes.txt"; fi ;;
  send-keys)
    [ -e "$D/send-fails" ] && { echo "send-keys failed (selftest)" >&2; exit 1; }
    echo "$tgt ${rest[*]}" >> "$D/keys.log"
    [ -e "$D/esc-ignored" ] || cp "$D/after-esc.txt" "$D/screen.$n" ;;
  *) echo "unexpected tmux command: $cmd" >&2; exit 2 ;;
esac
EOF
{ echo '#!/bin/bash'; echo "D='$TMUXD'"; cat <<'EOF'; } > "$BB/pspool"
echo call >> "$D/ps.calls"
[ -e "$D/ps-broken" ] && { echo "ps: operation not permitted (selftest)" >&2; exit 1; }
cat "$D/ps.table" 2>/dev/null; exit 0
EOF
chmod +x "$BB/tmux" "$BB/pspool"
# A `claude` on the daemon's PATH that only writes down that it was started (ga-8hcnvb.2.2): the switch is a Keychain write, and the account
# that is exhausted is the one `claude` would run on - so a daemon that starts it, for any reason, is a daemon that spends the credit it
# is there to protect (Athos 04/10: no claude / no LLM in the path). B73 runs every kind of switch with it on PATH and wants the log empty.
cat > "$BB/claude" <<'EOF'
#!/bin/bash
[ -n "${FAKE_KC:-}" ] && echo "claude $*" >> "$FAKE_KC/claude.calls"
exit 99
EOF
chmod +x "$BB/claude"
# The screens. SCR_MODAL is claude's limit modal as measured on 2.1.291; the others are what must NOT be pressed.
NL=$'\n'
SCR_MODAL="● Done: the refactor is in.${NL}${NL}  What do you want to do?${NL}  ❯ 1. Stop and wait for limit to reset${NL}    2. Wait here, then continue automatically at Oct 7 at 7pm${NL}    3. Upgrade your plan${NL}${NL}  Enter to confirm · Esc to cancel"
SCR_PROMPT="● Done: the refactor is in.${NL}${NL}────────────────────${NL}❯ ${NL}────────────────────${NL}  ? for shortcuts"
SCR_QUOTED="● The limit screen reads:${NL}    What do you want to do?${NL}    ❯ 1. Stop and wait for limit to reset${NL}    Enter to confirm · Esc to cancel${NL}${NL}────────────────────${NL}❯ ${NL}────────────────────${NL}  ? for shortcuts"
SCR_WORKING="● Reading the file${NL}${NL}✻ Thinking… (esc to interrupt)${NL}────────────────────${NL}❯ ${NL}────────────────────"
SCR_PERMISSION="Do you want to proceed?${NL}❯ 1. Yes${NL}  2. No, and tell Claude what to do differently${NL}${NL}Enter to confirm · Esc to cancel"
SCR_OTHERMODAL="What do you want to do?${NL}❯ 1. Run it${NL}  2. Skip it${NL}${NL}Enter to confirm · Esc to cancel"
# Everything below reaches the Keychain as `security` on PATH="$BB:/usr/bin:/bin" (run_d, the in-process snippets, B49b). If that does not
# resolve to the fake - it was not written, or is not executable - the REAL /usr/bin/security answers, and B49b writes a fixture token into
# the real Keychain (ga-xknkke: 'Claude Code-credentials-0123abcd' holding sk-ant-oat01-ALLOWED). A run that cannot prove it is talking to
# the fake does not go on.
sec_seen="$(env -i PATH="$BB:/usr/bin:/bin" /bin/bash -c 'command -v security' 2>/dev/null)"
if [ "$sec_seen" != "$BB/security" ] || [ ! -x "$BB/security" ]; then
  echo "FATAL: 'security' on the daemon tests' PATH is '${sec_seen:-<none>}', not the fake $BB/security: stopped before anything could reach the real Keychain"; exit 2
fi

# mock Anthropic: behaviour per Bearer token from $W/srv.json = {token: {status, h:{header:value}}}; every request token logged
cat > "$W/mock_api.py" <<'EOF'
import http.server, json, sys
STATE, LOG, PORTF = sys.argv[1:4]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self): self.do_POST()   # a redirect followed by urllib arrives as a GET: log its Bearer too
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("content-length") or 0))
        tok = (self.headers.get("authorization") or "").replace("Bearer ", "")
        beh = json.load(open(STATE)).get(tok) or {"status": 401, "h": {}}
        with open(LOG, "a") as f: f.write(tok + "\n")
        # what the probe ASKED for (ga-6gat1o): model and system prompt, one JSON line per request, beside the token log. A body that is not
        # JSON (or a GET) is recorded as {"unparsed": true} - never as an empty request that would pass for "no model asked for".
        try: b = json.loads(raw.decode("utf-8")); rec = {"model": b.get("model"), "system": b.get("system"), "max_tokens": b.get("max_tokens")}
        except Exception: rec = {"unparsed": True}
        with open(LOG + ".bodies", "a") as f: f.write(json.dumps(rec) + "\n")
        # ga-8hcnvb.2.2: WHAT was asked and WHAT it was answered, one line per request ("<method> <path> <status> <token>"): the daemon may
        # only ever POST the probe, and a probe that was ANSWERED (2xx) is a call that was served - the only kind that costs anything.
        with open(LOG + ".reqs", "a") as f: f.write("%s %s %d %s\n" % (self.command, self.path.split("?")[0], beh["status"], tok))
        self.send_response(beh["status"])
        for k, v in beh.get("h", {}).items(): self.send_header(k, v)
        body = b"{}"; self.send_header("content-type", "application/json"); self.send_header("content-length", str(len(body)))
        self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(PORTF, "w").write(str(srv.server_address[1])); srv.serve_forever()
EOF

# accounts a/b/c (order = a,b,c by weekly renewal; far-future dates so the order never depends on today's date; 204x, not earlier, because the
# daemon also sets them against ITS clock (CLAUDE_POOL_NOW, up to 2033 here): a window that "ended" in 2030-32 would be no reading - ga-kyvxdip)
EMAILS=(a@t.test b@t.test c@t.test)
TOKEN_a="sk-ant-oat01-TESTaaaaaaaaaaaaaaaaaaaaaaaa"; TOKEN_b="sk-ant-oat01-TESTbbbbbbbbbbbbbbbbbbbbbbbb"; TOKEN_c="sk-ant-oat01-TESTcccccccccccccccccccccccc"
tok_of() { case "$1" in a@t.test) echo "$TOKEN_a" ;; b@t.test) echo "$TOKEN_b" ;; c@t.test) echo "$TOKEN_c" ;; esac; }
fp_of() { printf '%s' "$1" | shasum -a 256 | cut -c1-8; }

D="$W/d"; STATE="$D/current.json"; SRV_PID=""
# A reset time is believed only if it is ahead of NOW and at most 31 days away (the daemon's _usable_reset). The scenarios below
# store reset times like 2000000000, so they run on a clock that makes them 11 days ahead - unless a test sets NOW_OVERRIDE itself
# (NOW_OVERRIDE= with an empty value = the real clock).
NOW_BASE=1999000000
HDR_OK='{"anthropic-ratelimit-unified-status":"allowed","anthropic-ratelimit-unified-5h-status":"allowed","anthropic-ratelimit-unified-7d-status":"allowed","anthropic-ratelimit-unified-5h-reset":"1900000000","anthropic-ratelimit-unified-7d-reset":"1900500000"}'
hdr_rejected() { # hdr_rejected <claim five_hour|seven_day> <reset-epoch>
  local w="7d"; [ "$1" = "five_hour" ] && w="5h"
  printf '{"anthropic-ratelimit-unified-status":"rejected","anthropic-ratelimit-unified-%s-status":"rejected","anthropic-ratelimit-unified-%s-reset":"%s","anthropic-ratelimit-unified-representative-claim":"%s","retry-after":"600"}' "$w" "$w" "$2" "$1"
}
set_srv() { set_srv_in "$D/srv.json" "$(tok_of "$1")" "$2" "$3"; }   # set_srv <email> <status> <headers-json>
set_srv_in() { # set_srv_in <state-file> <token> <status> <headers-json>
  "$PY3" - "$1" "$2" "$3" "$4" <<'EOF'
import json, sys
p, tok, status, hdr = sys.argv[1:5]
try: d = json.load(open(p))
except Exception: d = {}
d[tok] = {"status": int(status), "h": json.loads(hdr)}
json.dump(d, open(p, "w"))
EOF
}
# tx_reset: no panes, no processes, nothing sent. The fake tmux's "an Escape takes" default leaves the pane on the prompt.
PANE_N=0
tx_reset() {
  rm -rf "$TMUXD"; mkdir -p "$TMUXD"; : > "$TMUXD/panes.txt"; : > "$TMUXD/ps.table"; : > "$TMUXD/keys.log"; : > "$TMUXD/calls.log"
  printf '%s\n' "$SCR_PROMPT" > "$TMUXD/after-esc.txt"; PANE_N=0
}
new_d() { # fresh daemon world with all three accounts allowed
  [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null
  rm -rf "$D"; mkdir -p "$D/kc/items" "$D/vault" "$D/city/.gc/logs" "$D/home"
  tx_reset
  # $POOL_DIR lives under $W, not $D: the credentials file the daemon keeps there (ga-6gat1o) survives a new_d unless it is cleared here
  # (a directory put in its place by B53 included, and a temp file a failed write may have left)
  rm -rf "$POOL_DIR/.credentials.json" "$POOL_DIR"/.credentials.json.tmp.*
  : > "$D/probes.log"; echo '{}' > "$D/srv.json"
  local i=0 e
  for e in "${EMAILS[@]}"; do printf '%s' "$(tok_of "$e")" > "$D/vault/$e"; set_srv "$e" 200 "$HDR_OK"; done
  # The default usage store: all three accounts 'com saldo' AND with a good reading stamped last_ok_at, as the real collector
  # writes it. `_selftest_fresh` marks it as the store run_d re-stamps (see restamp_store); a store a scenario writes itself has
  # no such key and is never touched.
  "$PY3" - "$D/usage.json" "$NOW_BASE" <<'EOF'
import json, sys
from datetime import datetime, timezone
iso = datetime.fromtimestamp(float(sys.argv[2]) - 1, timezone.utc).isoformat()
accts = [{"email": e, "ok": True, "stale": False, "collected_at": iso, "last_ok_at": iso,
          "weekly_all": {"percent": 10, "resets_at": "204%d-01-01T00:00:00+00:00" % i}, "session": {"percent": 5}}
         for i, e in enumerate(["a@t.test", "b@t.test", "c@t.test"])]
json.dump({"_selftest_fresh": True, "updated_at": iso, "accounts": accts}, open(sys.argv[1], "w"))
EOF
  "$PY3" "$W/mock_api.py" "$D/srv.json" "$D/probes.log" "$D/port" & SRV_PID=$!
  local n=0; while [ ! -s "$D/port" ] && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done
  export FAKE_KC="$D/kc" VAULT="$D/vault"
}
# The scenarios written before the usage store carried reading times all assume a store that never lags the clock. restamp_store
# keeps that true for the DEFAULT store (the one marked `_selftest_fresh`): before every run its readings are stamped one second
# before that run's clock, i.e. 'the collector ran just now'. The scenarios that are about a store that LAGS (B45+) write their
# own store without the mark, and this leaves it alone.
restamp_store() { # restamp_store <clock epoch; empty = the real clock>
  [ -f "$D/usage.json" ] || return 0
  "$PY3" - "$D/usage.json" "${1:-$(date +%s)}" <<'EOF'
import json, sys
from datetime import datetime, timezone
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
if not (isinstance(d, dict) and d.get("_selftest_fresh")): sys.exit(0)
iso = datetime.fromtimestamp(float(sys.argv[2]) - 1, timezone.utc).isoformat()
d["updated_at"] = iso
for a in d.get("accounts", []): a["collected_at"] = a["last_ok_at"] = iso
json.dump(d, open(sys.argv[1], "w"))
EOF
}
run_d() { # run_d [env assignments...] -- <daemon args>   (always a clean environment)
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift
  restamp_store "${NOW_OVERRIDE-$NOW_BASE}"
  rm -f "$TMUXD"/cap.*   # the fake tmux counts captures per run (screen2)
  env -i HOME="$D/home" USER=athos PATH="$BB:/usr/bin:/bin" GC_CITY_PATH="$D/city" FAKE_KC="$D/kc" VAULT="$D/vault" \
      CLAUDE_USAGE_STORE="$D/usage.json" CLAUDE_POOL_STATE="$STATE" CLAUDE_POOL_CRED_DIR="$POOL_DIR" \
      CLAUDE_POOL_ACCOUNTS_LIB="$ACCT_LIB" CLAUDE_POOL_PROBE_URL="http://127.0.0.1:$(cat "$D/port")/v1/messages" \
      CLAUDE_POOL_TMUX="$BB/tmux" CLAUDE_POOL_PS="$BB/pspool" \
      CLAUDE_POOL_NOW="${NOW_OVERRIDE-$NOW_BASE}" ${envs[@]+"${envs[@]}"} "$PY3" "$DAEMON" "$@" >"$D/out.txt" 2>&1
}
jget() { "$PY3" -c 'import json,sys; d=json.load(open(sys.argv[1])); 
for k in sys.argv[2].split("."): d=d.get(k) if isinstance(d,dict) else None
print("" if d is None else d)' "$1" "$2" 2>/dev/null; }
item_token() { # token stored in the pool item (decoded from the hex the daemon wrote)
  [ -e "$D/kc/items/$SVC" ] || { echo "<no-item>"; return; }
  "$PY3" -c 'import json,sys; print(json.loads(bytes.fromhex(open(sys.argv[1]).read()))["claudeAiOauth"]["accessToken"])' "$D/kc/items/$SVC"
}
writes() { [ -f "$D/kc/writes.log" ] && wc -l < "$D/kc/writes.log" | tr -d ' ' || echo 0; }

if [ ! -f "$DAEMON" ]; then
  bad "B0 daemon not found at $DAEMON"
elif [ ! -f "$ACCT_LIB" ]; then
  bad "B0 accounts lib not found at $ACCT_LIB"
else
  new_d
  run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && ok "B1 first run, no item/state -> the pool item is seeded with the first account in the order (a)" \
    || bad "B1 pool item holds '$(item_token | cut -c1-20)...' (rc out: $(head -c 300 "$D/out.txt"))"
  [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B1b the decision is published (current=a@t.test)" || bad "B1b state current='$(jget "$STATE" current)'"
  [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_a")" ] && ok "B1c state carries the 8-hex fingerprint, not the token" || bad "B1c fingerprint '$(jget "$STATE" fingerprint)'"
  blob="$("$PY3" -c 'import json,sys; b=json.loads(bytes.fromhex(open(sys.argv[1]).read()))["claudeAiOauth"]; print(sorted(b.keys()), b["scopes"], b.get("refreshToken","<none>"))' "$D/kc/items/$SVC" 2>/dev/null)"
  [ "$blob" = "['accessToken', 'expiresAt', 'scopes', 'subscriptionType'] ['user:inference'] <none>" ] && ok "B1d item blob is inference-only: no refresh token" || bad "B1d blob shape: $blob"
  leak=""
  for t in "$TOKEN_a" "$TOKEN_b" "$TOKEN_c"; do
    grep -rqF "$t" "$D/kc/argv.log" "$D/city/.gc/logs" "$STATE" "$D/out.txt" 2>/dev/null && leak="$leak $(fp_of "$t")"
  done
  [ -z "$leak" ] && ok "B2 no token in security's argv, the daemon log, the state file or its output" || bad "B2 token leaked (fingerprints:$leak)"
  grep -rq "sk-ant-" "$D/city/.gc/logs" "$STATE" "$D/out.txt" 2>/dev/null && bad "B2b a token-shaped string reached log/state/output" || ok "B2b nothing token-shaped in log/state/output"
fi

  # ---- helpers for the scenarios below
  jex() { "$PY3" -c 'import json,sys; e=json.load(open(sys.argv[1])).get("exhausted",{}).get(sys.argv[2],{}); v=e.get(sys.argv[3]); print("" if v is None else v)' "$STATE" "$1" "$2" 2>/dev/null; }
  probes_of() { grep -cxF "$(tok_of "$1")" "$D/probes.log" 2>/dev/null || true; }
  edit_state() { "$PY3" - "$STATE" "$1" <<'EOF'
import json, sys
p, code = sys.argv[1:3]
st = json.load(open(p)); exec(code); json.dump(st, open(p, "w"))
EOF
  }
  seeded() { new_d; run_d -- run-once; }   # world where a is the seeded account
  LOG="$D/city/.gc/logs/claude-pool-account.log"   # the daemon's log (D never changes: new_d recreates the same path)

  # B1e: seed skips an account that is already rejected
  new_d; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && ok "B1e seed skips a rejected first account (a) and takes b" || bad "B1e seed picked '$(jget "$STATE" current)'"

  # B3 failover when the active account is rejected
  seeded; w0=$(writes); set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_b")" ] \
    && ok "B3 active account rejected -> pool item and decision move to the next account (b)" || bad "B3 current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24)"
  [ "$(jex a@t.test reset_epoch)" = "2000000000.0" ] || [ "$(jex a@t.test reset_epoch)" = "2000000000" ] \
    && ok "B3b the rejection's reset time (7d-reset header) is stored" || bad "B3b exhausted[a].reset_epoch='$(jex a@t.test reset_epoch)'"
  [ "$(jex a@t.test claim)" = "seven_day" ] && ok "B3c the representative claim is stored" || bad "B3c claim='$(jex a@t.test claim)'"
  [ "$(writes)" = "$((w0 + 1))" ] && ok "B3d exactly one item write for the switch" || bad "B3d writes $w0 -> $(writes)"
  leak=""; for t in "$TOKEN_a" "$TOKEN_b" "$TOKEN_c"; do grep -rqF "$t" "$D/kc/argv.log" "$D/city/.gc/logs" "$STATE" "$D/out.txt" 2>/dev/null && leak="$leak $(fp_of "$t")"; done
  [ -z "$leak" ] && ok "B3e no token in argv/log/state/output after a FAILOVER run either" || bad "B3e token leaked on the failover path (fingerprints:$leak)"

  # B4 failover skips a rejected candidate
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; set_srv b@t.test 429 "$(hdr_rejected five_hour 1999500000)"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_c" ] && [ "$(jget "$STATE" current)" = "c@t.test" ] && ok "B4 the next account is probed BEFORE the item moves: rejected b is skipped, c wins" || bad "B4 current='$(jget "$STATE" current)'"
  [ -n "$(jex b@t.test reset_epoch)" ] && ok "B4b the skipped candidate's rejection is recorded too" || bad "B4b b not recorded as exhausted"

  # B5 everything rejected: stay put, do not write
  seeded; w0=$(writes)
  for e in a@t.test b@t.test c@t.test; do set_srv "$e" 429 "$(hdr_rejected seven_day 2000000000)"; done; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] \
    && ok "B5 all accounts rejected -> stays where it is, no item write" || bad "B5 current='$(jget "$STATE" current)' writes $w0 -> $(writes)"

  # B6 'could not tell' changes nothing (error != exhausted)
  seeded; w0=$(writes); set_srv a@t.test 500 '{}'; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && [ -z "$(jex a@t.test reset_epoch)" ] && ok "B6 HTTP 500 on the active probe -> no switch, not marked exhausted" || bad "B6 current='$(jget "$STATE" current)' writes $w0 -> $(writes)"
  seeded; w0=$(writes); kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && [ -z "$(jex a@t.test reset_epoch)" ] && ok "B6b network down -> no switch, not marked exhausted" || bad "B6b current='$(jget "$STATE" current)'"

  # B7 failback at the stored reset time, WITHOUT probing the recovered account
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once      # now on b, a exhausted until 2000000000
  [ "$(jget "$STATE" current)" = "b@t.test" ] && ok "B7a precondition: the failover to b really happened (else B7 would pass vacuously)" || bad "B7a precondition failed: current='$(jget "$STATE" current)'"
  pa0=$(probes_of a@t.test); NOW_OVERRIDE=2000000100 run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B7 stored reset time passed and a outranks b -> back on a" || bad "B7 current='$(jget "$STATE" current)'"
  [ "$(probes_of a@t.test)" = "$pa0" ] && ok "B7b no balance/confirmation probe of the recovered account" || bad "B7b a was probed on the way back ($pa0 -> $(probes_of a@t.test))"
  [ -z "$(jex a@t.test reset_epoch)" ] && ok "B7c the recovered account leaves the exhausted registry" || bad "B7c a still registered as exhausted"
  leak=""; for t in "$TOKEN_a" "$TOKEN_b" "$TOKEN_c"; do grep -rqF "$t" "$D/kc/argv.log" "$D/city/.gc/logs" "$STATE" "$D/out.txt" 2>/dev/null && leak="$leak $(fp_of "$t")"; done
  [ -z "$leak" ] && ok "B7d no token in argv/log/state/output after a FAILBACK run either" || bad "B7d token leaked on the failback path (fingerprints:$leak)"

  # B8 not yet
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once; NOW_OVERRIDE=1999999000 run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && ok "B8 before the stored reset time the pool stays on b" || bad "B8 current='$(jget "$STATE" current)'"

  # B9 it had not really renewed: the 429 refaz o failover (no loop inside one run)
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] || bad "B9 precondition: failover to b did not happen"
  NOW_OVERRIDE=2000000100 run_d -- run-once                                                    # failback to a (no probe)
  [ "$(jget "$STATE" current)" = "a@t.test" ] || bad "B9 precondition: failback to a did not happen"
  set_srv a@t.test 429 "$(hdr_rejected seven_day 2000090000)"; NOW_OVERRIDE=2000000200 run_d -- run-once   # a still rejected
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test reset_epoch)" = "2000090000.0" -o "$(jex a@t.test reset_epoch)" = "2000090000" ] \
    && ok "B9 failed failback -> a's 429 triggers the failover again and the new reset time is stored" || bad "B9 current='$(jget "$STATE" current)' reset='$(jex a@t.test reset_epoch)'"
  NOW_OVERRIDE=2000000300 run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && ok "B9b and it does not bounce back on the next run" || bad "B9b current='$(jget "$STATE" current)'"

  # B9c a rejection whose reset header is already in the past gets a cooldown, never an instant failback
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 1000)"; NOW_OVERRIDE=2000000000 run_d -- run-once
  r="$(jex a@t.test reset_epoch)"; "$PY3" -c 'import sys; sys.exit(0 if float(sys.argv[1]) > 2000000000 else 1)' "${r:-0}" \
    && ok "B9c stale reset header (past) -> cooldown from now, not an instant failback" || bad "B9c reset_epoch=$r"

  # B10 a recovered account that does NOT outrank the active one is not a reason to move
  # (why=rejected: the entry must be one the failback WOULD go to - without it c is kept out by B32c's rule, and the rank rule this
  # test is about is never what decided)
  seeded; w0=$(writes); edit_state 'st["exhausted"]={"c@t.test":{"reset_epoch":2000000000.0,"claim":"seven_day","why":"rejected"}}'; pc0=$(probes_of c@t.test)
  NOW_OVERRIDE=2000000100 run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] && [ -z "$(jex c@t.test reset_epoch)" ] && [ "$(probes_of c@t.test)" = "$pc0" ] \
    && ok "B10 recovered c ranks below the active a -> stay, entry dropped, no probe of c" || bad "B10 current='$(jget "$STATE" current)' c-entry='$(jex c@t.test reset_epoch)'"

  # B11 nothing usable in the vault -> inert
  new_d; rm -f "$D/vault"/*; run_d -- run-once
  [ ! -e "$D/kc/items/$SVC" ] && [ ! -e "$STATE" ] && [ ! -s "$D/probes.log" ] && ok "B11 no key in the vault -> no item, no state, no probe (inert)" || bad "B11 something was created/probed"

  # B12 kill switch
  new_d; touch "$D/city/.gc/no-pool-account"; run_d -- run-once
  [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/probes.log" ] && ok "B12 .gc/no-pool-account -> the run does nothing" || bad "B12 kill switch ignored"
  new_d; run_d GC_POOL_ACCOUNT=0 -- run-once
  [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/probes.log" ] && ok "B12b GC_POOL_ACCOUNT=0 -> the run does nothing" || bad "B12b env kill switch ignored"

  # B12c..g ga-8hcnvb.3: the guard's degraded marker stops the daemon like the operator's kill switch, and says so by name
  HB="$D/city/.gc/claude-pool-account.heartbeat"
  new_d; run_d -- run-once; cp "$STATE" "$D/state.before"; w0="$(writes)"
  touch "$D/city/.gc/pool-account-degraded"; restamp_store "$NOW_BASE"
  run_d CLAUDE_POOL_NOW=$((NOW_BASE + 3600)) -- run-once
  [ "$(writes)" = "$w0" ] && cmp -s "$STATE" "$D/state.before" && ok "B12c degraded marker present -> no item write, decision file untouched" || bad "B12c the daemon acted under the marker (writes $w0 -> $(writes))"
  grep -q "disabled by .*pool-account-degraded" "$D/city/.gc/logs/claude-pool-account.log" && ok "B12d ...and the log names the marker as the reason" || bad "B12d log: $(tail -2 "$D/city/.gc/logs/claude-pool-account.log")"
  new_d; touch "$D/city/.gc/pool-account-degraded"; run_d -- run-once
  [ ! -e "$D/kc/items/$SVC" ] && [ ! -e "$STATE" ] && [ ! -s "$D/probes.log" ] && ok "B12e marker on a world with no item and no decision -> nothing created, nothing probed" || bad "B12e the daemon created or probed something under the marker"
  new_d; run_d -- run-once; [ -s "$HB" ] && "$PY3" -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["epoch"]==float(sys.argv[2]) and d["pid"]>0' "$HB" "$NOW_BASE" 2>/dev/null \
    && ok "B12f a clean run stamps the heartbeat with the run's clock" || bad "B12f heartbeat: $(cat "$HB" 2>/dev/null)"
  # a run that did NOT finish its job must not look alive: lib missing / operator off / marker / a Keychain write that is refused
  hb_none() { [ ! -e "$HB" ] && ! ls "$D/city/.gc"/claude-pool-account.heartbeat.tmp.* >/dev/null 2>&1; }
  new_d; run_d CLAUDE_POOL_ACCOUNTS_LIB="$D/no-such-lib.py" -- run-once;       hb_none && h1=ok || h1=BAD
  new_d; run_d GC_POOL_ACCOUNT=0 -- run-once;                                   hb_none && h2=ok || h2=BAD
  new_d; touch "$D/city/.gc/pool-account-degraded"; run_d -- run-once;          hb_none && h3=ok || h3=BAD
  new_d; touch "$D/kc/refuse-writes"; run_d -- run-once;                        hb_none && h4=ok || h4=BAD
  new_d; touch "$D/kc/write-lands-other"; run_d -- run-once;                    hb_none && h5=ok || h5=BAD
  [ "$h1$h2$h3$h4$h5" = "okokokokok" ] && ok "B12g no heartbeat from a run that did not do its job (lib missing, operator off, marker, Keychain write refused, write that landed another credential)" || bad "B12g heartbeat written anyway: lib=$h1 off=$h2 marker=$h3 refused=$h4 other=$h5"
  grep -q "ERROR" "$D/city/.gc/logs/claude-pool-account.log" && ok "B12h ...the refused-write run says why in its log (the reason a heartbeat is missing is findable)" || bad "B12h no ERROR line in the log of the run that wrote no heartbeat"
  # nothing to decide is not a fault: a run over an EMPTY vault finishes clean, so the guard does not call the daemon dead for it
  new_d; rm -f "$D/vault"/*; run_d -- run-once
  [ -s "$HB" ] && [ ! -e "$D/kc/items/$SVC" ] && ok "B12i empty vault -> nothing created, and the run still stamps the heartbeat (alive, nothing to decide)" || bad "B12i empty vault: heartbeat=$([ -s "$HB" ] && echo yes || echo no) item=$([ -e "$D/kc/items/$SVC" ] && echo yes || echo no)"

  # B13 single instance
  # The holder signals AFTER it owns the lock and keeps it until killed: a fixed sleep(8)+sleep(1) made B13 depend on
  # how fast python starts, and under load (~70) the lock was not held yet, or already gone, when the run began.
  new_d; rm -f "$D/held"; "$PY3" - "$D/city/.gc/claude-pool-account.lock" "$D/held" <<'EOF' &
import fcntl, sys, time
f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(300)
EOF
  HOLD=$!
  for _i in $(seq 1 120); do [ -e "$D/held" ] && break; sleep 0.25; done
  [ -e "$D/held" ] || bad "B13 setup: the lock holder never took the lock"
  run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ ! -s "$D/probes.log" ] && [ ! -e "$D/kc/items/$SVC" ] && grep -q "holds the lock" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B13 a second run while the lock is held exits 0 without probing or writing" || bad "B13 lock not respected (rc=$rc)"
  kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null

  # B14 the item drifted (someone wrote another account) / vanished: the single writer heals it
  seeded; "$PY3" - "$D/kc/items/$SVC" "$TOKEN_b" <<'EOF'
import json, sys
b = {"claudeAiOauth": {"accessToken": sys.argv[2], "expiresAt": 4102444800000, "scopes": ["user:inference"], "subscriptionType": None}}
open(sys.argv[1], "w").write(json.dumps(b).encode().hex())
EOF
  w0=$(writes); run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$((w0 + 1))" ] && ok "B14 item holds another account than the decision -> rewritten to the decision" || bad "B14 item=$(item_token | cut -c1-24) writes $w0 -> $(writes)"
  seeded; rm -f "$D/kc/items/$SVC"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && ok "B14b item deleted -> recreated for the decision" || bad "B14b item=$(item_token | cut -c1-24)"

  # B14c..e (ga-xknkke) a FOREIGN credential in the pool item is rewritten - and the rewrite first says what it looks like, because
  # the item cannot say who wrote it: its SHAPE can (a refresh token and a near expiry are a `claude` login; this daemon writes
  # neither), the item's mtime places the write in time, and the young `claude` processes are the candidates. No secret in any of it.
  claude_login_blob() { "$PY3" - "$D/kc/items/$SVC" "$1" <<'EOF'   # what a `claude` login leaves: refresh token, a near expiry, more scopes
import json, sys
b = {"claudeAiOauth": {"accessToken": sys.argv[2], "refreshToken": "REFRESH-SECRET-VALUE-zzz", "expiresAt": 1999030000000,
                       "scopes": ["user:profile", "user:inference"], "subscriptionType": "max", "organizationUuid": "ORG-SECRET-UUID"}}
open(sys.argv[1], "w").write(json.dumps(b).encode().hex())
EOF
  }
  seeded; claude_login_blob "$TOKEN_b"
  printf '20261005234156' > "$D/kc/mdat"
  printf '%s\n' ' 4242       02:03 ttys007  claude' ' 4243       20:00 ttys008  claude' ' 4244       00:05 ??       node' \
    ' 4245 1-02:03:04 ttys001  claude' ' 4246       00:09 ttys002  /opt/x/claude' > "$D/kc/ps.out"
  w0=$(writes); run_d -- run-once; FL="$D/city/.gc/logs/claude-pool-account.log"; fl="$(grep 'foreign write to the pool item' "$FL" | head -1)"
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$((w0 + 1))" ] && [ -n "$fl" ] \
    && ok "B14c a foreign credential is still rewritten to the decision, with ONE 'foreign write' line before it" || bad "B14c item=$(item_token | cut -c1-24) writes $w0 -> $(writes) line='$fl'"
  case "$fl" in *"(fp=$(fp_of "$TOKEN_b"))"*"refreshToken=yes expiresAt=2033-"*"scopes=['user:inference', 'user:profile']"*"subscriptionType=max"*) \
      ok "B14d the line names the foreign blob's shape (refresh token yes, scopes, expiry, tier) - read BEFORE the rewrite" ;; *) bad "B14d shape: $fl" ;; esac
  case "$fl" in *"item modified 2026-10-05T23:41:56Z"*"pid=4246 age=00:09 tty=ttys002"*"pid=4242 age=02:03 tty=ttys007"*) \
      ok "B14e ...when the item changed, and the young claude processes (youngest first; comm 'claude' by basename)" ;; *) bad "B14e when/who: $fl" ;; esac
  case "$fl" in *4243*|*4244*|*4245*) bad "B14f an old process or a non-claude one was listed: $fl" ;; *) ok "B14f ...and neither an old claude (20 min, 1 day) nor a non-claude process" ;; esac
  if grep -qE 'REFRESH-SECRET-VALUE|ORG-SECRET-UUID' "$FL" || grep -qF "$TOKEN_b" "$FL"; then bad "B14g a secret value reached the log"; else ok "B14g no token, refresh token or other field VALUE in the log (key names only)"; fi
  # the other two states: mtime and process list that cannot be read are said, not guessed; a MISSING item has no foreign writer to describe
  seeded; claude_login_blob "$TOKEN_b"; rm -f "$D/kc/mdat"; : > "$D/kc/ps-broken"; w0=$(writes); run_d -- run-once
  fl="$(grep 'foreign write to the pool item' "$D/city/.gc/logs/claude-pool-account.log" | head -1)"
  case "$fl" in *"item mtime unreadable"*"process list unreadable"*) [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$((w0 + 1))" ] \
      && ok "B14h no mtime / a failed ps -> 'unreadable' for each (not 'none'), and the rewrite still happens" || bad "B14h item=$(item_token | cut -c1-24) writes $w0 -> $(writes)" ;; *) bad "B14h: $fl" ;; esac
  seeded; rm -f "$D/kc/items/$SVC"; run_d -- run-once
  nf="$(grep -c 'foreign write' "$D/city/.gc/logs/claude-pool-account.log")"
  [ "${nf:-x}" = "0" ] && [ "$(item_token)" = "$TOKEN_a" ] && ok "B14i item MISSING -> recreated, no 'foreign write' line (nobody wrote anything)" || bad "B14i foreign lines=$nf item=$(item_token | cut -c1-24)"

  # B14j a field the foreign blob does not have is said to be absent: 'subscriptionType=None' would read like a tier that is called None
  seeded; "$PY3" - "$D/kc/items/$SVC" "$TOKEN_b" <<'EOF'
import json, sys
open(sys.argv[1], "w").write(json.dumps({"claudeAiOauth": {"accessToken": sys.argv[2], "scopes": ["user:inference"]}}).encode().hex())
EOF
  w0=$(writes); run_d -- run-once; fl="$(grep 'foreign write to the pool item' "$D/city/.gc/logs/claude-pool-account.log" | head -1)"
  case "$fl" in *"refreshToken=no expiresAt=unreadable scopes=['user:inference'] subscriptionType=absent"*) [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$((w0 + 1))" ] \
      && ok "B14j a blob without expiry / tier -> 'expiresAt=unreadable', 'subscriptionType=absent' (no None that reads like a value), still rewritten" || bad "B14j item=$(item_token | cut -c1-24) writes $w0 -> $(writes)" ;; *) bad "B14j: $fl" ;; esac

  # B14k ...and a JSON null is a third thing, `null` (this daemon's own blob carries one: it must not read as a tier called None either)
  seeded; "$PY3" - "$D/kc/items/$SVC" "$TOKEN_b" <<'EOF'
import json, sys
open(sys.argv[1], "w").write(json.dumps({"claudeAiOauth": {"accessToken": sys.argv[2], "scopes": ["user:inference"], "subscriptionType": None}}).encode().hex())
EOF
  run_d -- run-once; fl="$(grep 'foreign write to the pool item' "$D/city/.gc/logs/claude-pool-account.log" | head -1)"
  case "$fl" in *"subscriptionType=null"*) ok "B14k subscriptionType: null in the foreign blob -> 'null' (not 'None', not 'absent')" ;; *) bad "B14k: $fl" ;; esac

  # B14l a line that has to be cut is cut VISIBLY: a foreign blob with hundreds of keys would otherwise push the mtime and the process
  # list off the end of the line with nothing to say they were there
  seeded; "$PY3" - "$D/kc/items/$SVC" "$TOKEN_b" <<'EOF'
import json, sys
b = {"claudeAiOauth": {"accessToken": sys.argv[2], "scopes": ["user:inference"]}}
b["claudeAiOauth"].update({"k%03d" % i: 1 for i in range(300)})
open(sys.argv[1], "w").write(json.dumps(b).encode().hex())
EOF
  run_d -- run-once; fl="$(grep 'foreign write to the pool item' "$D/city/.gc/logs/claude-pool-account.log" | head -1)"; body="${fl#*: }"
  case "$fl" in *" ...[truncated]") [ "${#body}" -le 900 ] && ok "B14l a 300-key foreign blob -> the line is cut to <= 900 chars and ends '...[truncated]'" || bad "B14l too long: ${#body}" ;; *) bad "B14l not marked as cut: $(printf '%s' "$fl" | tail -c 80)" ;; esac

  # B15 steady state is quiet: no rewrite, 'since' does not move
  seeded; s0="$(jget "$STATE" since)"; w0=$(writes); run_d -- run-once; run_d -- run-once
  [ "$(writes)" = "$w0" ] && [ "$(jget "$STATE" since)" = "$s0" ] && ok "B15 steady state: no item write, 'since' unchanged" || bad "B15 writes $w0 -> $(writes), since $s0 -> $(jget "$STATE" since)"

  # B16 account order unreadable -> inert (never invents an order)
  seeded; w0=$(writes); echo 'not json' > "$D/usage.json"; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B16 usage store unreadable -> nothing changes" || bad "B16 current='$(jget "$STATE" current)'"

  # B17 a refused key (401) fails over, with a cooldown instead of a reset time
  seeded; set_srv a@t.test 401 '{}'; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ -n "$(jex a@t.test reset_epoch)" ] && ok "B17 revoked key (401) on the active account -> failover with a cooldown" || bad "B17 current='$(jget "$STATE" current)'"

  # B19 a locked keychain is 'could not tell', never 'missing': no rewrite
  seeded; rm -f "$D/kc/items/$SVC"; touch "$D/kc/locked"; w0=$(writes); run_d -- run-once
  [ "$(writes)" = "$w0" ] && grep -q "unreadable" "$D/city/.gc/logs/claude-pool-account.log" && ok "B19 keychain locked (exit 36) -> item NOT rewritten, reported as unreadable" || bad "B19 writes $w0 -> $(writes)"
  rm -f "$D/kc/locked"

  # B20 the read-back after a successful write 'could not tell' (keychain locked) -> the switch still stands
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; touch "$D/kc/locked"; run_d -- run-once; rm -f "$D/kc/locked"
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && grep -q "unverified" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B20 write ok + read-back unreadable -> decision follows the item (b), reported as unverified" || bad "B20 current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24)"

  # B20b/B20c the two read-back guards in switch_to: the write reported success but the item does not hold what was asked
  # for. B20 covers only 'could not read it back'; these are the checks behind "the credential decided on is the one the
  # item holds", and without a test deleting either one left the whole suite green (gate ga-rtavdh, non-blocking).
  # B20b: it lands ANOTHER credential -> the decision must not move to b.
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; touch "$D/kc/write-lands-other"; run_d -- run-once; rm -f "$D/kc/write-lands-other"
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_a")" ] \
    && grep -q "holds another credential" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B20b write ok but the item holds ANOTHER credential -> decision NOT changed (still a), says so" \
    || bad "B20b current='$(jget "$STATE" current)' fp='$(jget "$STATE" fingerprint)': $(grep -E 'ERROR|SWITCH' "$D/city/.gc/logs/claude-pool-account.log" | tail -n 2 | tr '\n' '|')"
  # B20c: it lands NOTHING (first run, so there was no item before) -> the seed must not be recorded.
  new_d; touch "$D/kc/write-lands-nothing"; run_d -- run-once; rm -f "$D/kc/write-lands-nothing"
  [ -z "$(jget "$STATE" current)" ] && [ ! -e "$D/kc/items/$SVC" ] && grep -q "not found afterwards" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B20c write ok but the item is NOT THERE afterwards -> no decision recorded, says so" \
    || bad "B20c current='$(jget "$STATE" current)': $(grep -E 'ERROR|SWITCH|WARN' "$D/city/.gc/logs/claude-pool-account.log" | tail -n 2 | tr '\n' '|')"

  # B21 no usable city path -> no lock can be taken -> the run refuses to act (never runs unlocked). Exit 1, not 0:
  # 'refused because misconfigured' must not look like 'ran and had nothing to do'.
  new_d; run_d GC_CITY_PATH= -- run-once; rc=$?
  [ "$rc" = "1" ] && [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/probes.log" ] && grep -q "lock" "$D/out.txt" \
    && ok "B21 no city path -> inert (no probe, no item), exit 1, says why" || bad "B21 ran without a lock (rc=$rc): $(head -c 200 "$D/out.txt")"
  new_d; rm -rf "$D/city/.gc"; run_d -- run-once; rc=$?
  [ "$rc" = "1" ] && [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/probes.log" ] && ok "B21b city path without a .gc dir -> same refusal" || bad "B21b ran without a lock (rc=$rc)"
  new_d; mkdir -p "$D/city/.gc/claude-pool-account.lock"; run_d -- run-once; rc=$?   # lock path is a directory: open() fails, which is NOT 'someone else holds it'
  [ "$rc" = "1" ] && [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/probes.log" ] && ! grep -q "holds the lock" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B21c a lock file that cannot be opened is an error (exit 1), not contention" || bad "B21c rc=$rc: $(cat "$D/city/.gc/logs/claude-pool-account.log" 2>/dev/null | head -c 200)"

  # B22 a malformed exhausted entry is not 'recovered': no failback on a reset time nobody stored. sanitize_state drops the entry and says "it
  # is probed again before any use"; since ga-1yzovub that is literally what happens - a ranks ahead of b and is no longer registered, so the prefer
  # rule asks it (ONE probe). Here a still answers 429, so the pool stays on b and the answer registers a anew with a reset time the API gave
  # (sane_reset: a number ahead of the clock and at most 31 days away - not the garbage that was stored).
  sane_reset() { # sane_reset <account> <clock>
    local r; r="$(jex "$1" reset_epoch)"; r="${r%%.*}"; case "$r" in ''|*[!0-9]*) return 1 ;; esac
    [ "$r" -gt "${2%%.*}" ] && [ "$r" -le $(( ${2%%.*} + 31 * 86400 )) ]
  }
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once        # on b, a exhausted
  edit_state 'st["exhausted"]["a@t.test"].pop("reset_epoch", None)'; pa0=$(probes_of a@t.test); w0=$(writes); run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(( $(probes_of a@t.test) - pa0 ))" = "1" ] && [ "$(jex a@t.test why)" = "rejected" ] \
    && sane_reset a@t.test "$NOW_BASE" && grep -q "no usable reset_epoch - dropped" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B22 exhausted entry without reset_epoch -> dropped, NOT a failback to a: a is asked once (429), stays on b, registered anew with a believable reset" \
    || bad "B22 current='$(jget "$STATE" current)' writes $w0 -> $(writes) a probed $pa0 -> $(probes_of a@t.test) a-entry='$(jex a@t.test why)' reset='$(jex a@t.test reset_epoch)'"
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  edit_state 'st["exhausted"]["a@t.test"]["reset_epoch"] = "soon"'; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "rejected" ] && sane_reset a@t.test "$NOW_BASE" \
    && ok "B22b a non-numeric reset_epoch is dropped too (handled, not a crash): a is asked and registered anew" \
    || bad "B22b current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)' reset='$(jex a@t.test reset_epoch)'"
  grep -q "unhandled" "$D/city/.gc/logs/claude-pool-account.log" 2>/dev/null && bad "B22b the daemon crashed on it instead of handling it"
  seeded; edit_state 'st["exhausted"]=["a@t.test"]'; w0=$(writes); run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] && ok "B22c an 'exhausted' that is not an object -> dropped, run carries on, no rewrite" || bad "B22c rc=$rc current='$(jget "$STATE" current)'"
  seeded; edit_state 'st["current"]=["a@t.test"]'; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B22d a garbled 'current' is not an account -> chosen again from the order" || bad "B22d rc=$rc current='$(jget "$STATE" current)'"

  # B22e/f 'present but null' (and every other wrong shape) in the registry is NOT 'absent'. Gate 1/3: {"exhausted": null} slipped
  # past the sanitizer (`.get() is None -> return` cannot tell an absent key from a null) and then every consumer crashed on it,
  # so the pool stayed on a REJECTED account, run after run. Each shape runs twice: steady (a answers) and failing over (a rejected).
  state_ok() { "$PY3" -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if isinstance(d.get("exhausted", {}), dict) else 1)' "$STATE" 2>/dev/null; }
  no_crash() { ! grep -q "unhandled" "$D/city/.gc/logs/claude-pool-account.log" 2>/dev/null; }
  for shape in 'None' '[]' '"x"' '5' 'True' '{"a@t.test": None}' '{"a@t.test": []}' '{"a@t.test": {"reset_epoch": None}}' \
               '{"a@t.test": {"reset_epoch": True}}' '{"a@t.test": {"reset_epoch": float("nan")}}' '{"a@t.test": {"reset_epoch": float("inf")}}'; do
    seeded; edit_state "st[\"exhausted\"]=$shape"; w0=$(writes); run_d -- run-once; rc=$?
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] && state_ok && no_crash \
      && ok "B22e exhausted=$shape, a answers -> handled: exit 0, stays on a, registry left well-formed" \
      || bad "B22e exhausted=$shape steady: rc=$rc current='$(jget "$STATE" current)' $(tail -c 200 "$D/city/.gc/logs/claude-pool-account.log")"
    seeded; edit_state "st[\"exhausted\"]=$shape"; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once; rc=$?
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && state_ok && no_crash \
      && ok "B22f exhausted=$shape, a rejected -> still fails over to b" \
      || bad "B22f exhausted=$shape failover: rc=$rc current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) $(tail -c 200 "$D/city/.gc/logs/claude-pool-account.log")"
  done
  seeded; edit_state 'st["current"]=None'; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && no_crash && ok "B22e2 current=null -> not an account, chosen again" || bad "B22e2 rc=$rc current='$(jget "$STATE" current)'"

  # B22g a reset_epoch that is a finite number but not an epoch (0, negative, centuries away) is garbled like any other: dropped.
  # Never read as 'already reset' (0 / -5 would fire an UNPROBED failback) nor as 'exhausted for ever' (1e30).
  # (10**400 is a JSON integer too big for a float: math.isfinite() raises OverflowError on it.)
  # 4000000000 (year 2096) and the clock-of-the-reading-run + 40 days are INSIDE 2001..2100 and pass for epochs: only the bound relative
  # to NOW (a stored reset is believed up to 31 days ahead) drops them. Without it the account is vetoed - unprobed - for decades.
  for junk in 0 -5 1e30 '10**400' 4000000000 '2000000100 + 40*86400'; do
    seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once          # on b, a exhausted
    edit_state "st[\"exhausted\"][\"a@t.test\"][\"reset_epoch\"]=$junk"; pa0=$(probes_of a@t.test); w0=$(writes); NOW_OVERRIDE=2000000100 run_d -- run-once
    [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(( $(probes_of a@t.test) - pa0 ))" = "1" ] && [ "$(jex a@t.test why)" = "rejected" ] \
      && sane_reset a@t.test 2000000100 \
      && ok "B22g reset_epoch=$junk -> dropped: no unprobed failback, no for-ever exclusion (a is asked once, still 429, and registered anew with a reset the clock can believe)" \
      || bad "B22g reset_epoch=$junk: current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)' reset='$(jex a@t.test reset_epoch)' a probed $pa0 -> $(probes_of a@t.test) writes $w0 -> $(writes)"
  done

  # B23 a USER that is not a plain account name never reaches a security command line (exit 1: misconfigured, not 'idle')
  for hostile in 'ath"os' $'athos\nadd-generic-password -a x' 'a b' '-x' 'athos\'; do
    new_d; run_d "USER=$hostile" -- run-once; rc=$?
    [ "$rc" = "1" ] && [ ! -e "$D/kc/items/$SVC" ] && [ ! -s "$D/kc/argv.log" ] && ok "B23 hostile USER $(printf '%q' "$hostile") -> nothing written, security never called, exit 1" || bad "B23 USER=$(printf '%q' "$hostile") rc=$rc argv=$(cat "$D/kc/argv.log" 2>/dev/null | head -c 120)"
  done

  # B27 no USER in the environment (launchd gives none unless the plist sets it): the login name comes from the passwd
  # database. os.getlogin() needs a controlling tty and raises without one — that used to crash the run.
  new_d; run_d USER= -- run-once < /dev/null; rc=$?
  [ "$rc" = "0" ] && [ "$(item_token)" = "$TOKEN_a" ] && ok "B27 USER unset -> pool item seeded (smoke: a tty-less run still gets a login name)" || bad "B27 rc=$rc item=$(item_token | cut -c1-24): $(head -c 200 "$D/out.txt")"
  # B27b the same, DETERMINISTIC: getlogin(3) works or not depending on the session that runs this test, so make it
  # fail the way it does under launchd (OSError) and require the passwd-database answer.
  got="$(env -i USER= GC_CITY_PATH="$D/city" "$PY3" -c '
import importlib.util, os, pwd, sys
def no_tty(): raise OSError(25, "Inappropriate ioctl for device")
os.getlogin = no_tty
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
n = m.login_name()
print("OK" if n and n == pwd.getpwuid(os.getuid()).pw_name and m.valid_user(n) else "BAD:" + repr(n))' "$DAEMON" 2>&1)"
  [ "$got" = "OK" ] && ok "B27b getlogin() raising (no tty, as under launchd) -> login name still comes from the passwd database" || bad "B27b login_name() -> $got"

  # B25 a state file that exists but cannot be READ: acting would overwrite a decision we cannot see -> refuse (exit 1)
  seeded; w0=$(writes); rm -f "$STATE"; mkdir "$STATE"; run_d -- run-once; rc=$?
  [ "$rc" = "1" ] && [ "$(writes)" = "$w0" ] && [ -d "$STATE" ] && ok "B25 unreadable state -> exit 1, no item write, nothing overwritten" || bad "B25 rc=$rc writes $w0 -> $(writes)"
  rmdir "$STATE" 2>/dev/null

  # B26 a state file that is not a JSON object is moved aside (evidence kept), then the daemon starts from empty
  seeded; echo 'not json {' > "$STATE"; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -n "$(ls "$D"/current.json.corrupt.* 2>/dev/null)" ] \
    && ok "B26 corrupt state -> moved to current.json.corrupt.*, decision re-seeded" || bad "B26 rc=$rc current='$(jget "$STATE" current)' aside='$(ls "$D" | tr '\n' ' ')'"

  # B28 a failback whose Keychain write is REFUSED is not a failback that happened: the pool stays on b, a stays in the
  # exhausted registry, and the next run (write allowed again) completes the failback. Dropping a from the registry on a
  # failed write would lose the failback for good - the pool would sit on the later-renewing account until b is rejected.
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once        # now on b, a exhausted until 2000000000
  [ "$(jget "$STATE" current)" = "b@t.test" ] || bad "B28 precondition: failover to b did not happen"
  set_srv a@t.test 200 "$HDR_OK"; touch "$D/kc/refuse-writes"; w0=$(writes)
  NOW_OVERRIDE=2000000100 run_d -- run-once; rc=$?
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(writes)" = "$w0" ] \
    && ok "B28a refused write -> the pool stays on b (decision and item unchanged)" || bad "B28a rc=$rc current='$(jget "$STATE" current)' writes $w0 -> $(writes)"
  [ -n "$(jex a@t.test reset_epoch)" ] && ok "B28b ...and a is still registered as exhausted, so the failback is retried" || bad "B28b a was dropped from the registry although the failback did not happen"
  rm -f "$D/kc/refuse-writes"; NOW_OVERRIDE=2000000200 run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] \
    && ok "B28c next run, write allowed -> the failback to a completes" || bad "B28c current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24)"

  # B29 a state file whose BYTES are not readable as text, or whose JSON nests deeper than the parser can follow, is corrupt like
  # any other garbage: moved aside, decision re-seeded, exit 0. (read_text() raising UnicodeDecodeError, or json.loads raising
  # RecursionError, used to escape every handler: the run crashed, run after run, and the garbage was never moved.)
  seeded; printf '\xff\xfe\x00{"current": "b@t.test"}\x80' > "$STATE"; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -n "$(ls "$D"/current.json.corrupt.* 2>/dev/null)" ] && no_crash \
    && ok "B29 non-UTF-8 state -> moved aside, decision re-seeded, exit 0" || bad "B29 rc=$rc current='$(jget "$STATE" current)' log: $(tail -c 160 "$D/city/.gc/logs/claude-pool-account.log")"
  seeded; "$PY3" -c 'import sys; sys.stdout.write("[" * 300000)' > "$STATE"; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -n "$(ls "$D"/current.json.corrupt.* 2>/dev/null)" ] && no_crash \
    && ok "B29b absurdly nested state -> moved aside, decision re-seeded, exit 0" || bad "B29b rc=$rc current='$(jget "$STATE" current)' log: $(tail -c 160 "$D/city/.gc/logs/claude-pool-account.log")"

  # B30 a CLAUDE_POOL_NOW that is a number but not a time (nan, inf) is not a clock: the real one is used. float('nan') parses, so
  # the old now() handed NaN to every comparison (all False -> 'not reset', 'not expired') and to fromtimestamp() (crash).
  for junk in nan inf -inf NaN 1e999; do
    seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d "CLAUDE_POOL_NOW=$junk" -- run-once; rc=$?
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && no_crash \
      && "$PY3" -c 'import sys,time; sys.exit(0 if abs(float(sys.argv[1]) - time.time()) < 300 else 1)' "$(jex a@t.test seen)" 2>/dev/null \
      && ok "B30 CLAUDE_POOL_NOW=$junk -> ignored (real clock), the run completes and fails over" \
      || bad "B30 CLAUDE_POOL_NOW=$junk rc=$rc current='$(jget "$STATE" current)' seen='$(jex a@t.test seen)'"
  done

  # B31 a reset header that is not a usable epoch (non-finite, absurd, far past/future) must not become the stored reset time.
  # NaN is TRUTHY, 'nan' <= now is False and datetime.fromtimestamp(nan) raises: the old code crashed in the very run that had
  # to fail over, and a huge one is 'exhausted for ever'. The stored time is an epoch in a sane range, else the cooldown.
  # 4000000000 (year 2096) and now+40d are valid epochs INSIDE 2001..2100 and still not believable: a reset header is usable only if
  # now < reset <= now + 31 days. They end where an unusable header always ends: the retry-after the 429 carries (600 s).
  R40=$(( $(date +%s) + 40 * 86400 ))
  for r in nan inf -inf 1e999 9e15 0 -5 9999-12-31T23:59:59Z 0001-01-01T00:00:00Z 4000000000 "$R40"; do
    seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day "$r")"; NOW_OVERRIDE= run_d -- run-once; rc=$?
    stored="$(jex a@t.test reset_epoch)"
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && no_crash \
      && "$PY3" -c 'import math,sys,time; v=float(sys.argv[1]); n=time.time(); sys.exit(0 if math.isfinite(v) and n < v < n + 86400 * 14 else 1)' "$stored" 2>/dev/null \
      && ok "B31 7d-reset='$r' -> failover done, stored reset is a finite near-future epoch (the cooldown)" \
      || bad "B31 7d-reset='$r' rc=$rc current='$(jget "$STATE" current)' stored='$stored' $(tail -c 160 "$D/city/.gc/logs/claude-pool-account.log")"
  done
  # ...and the same through the retry-after fallback path (no *-reset header at all)
  for r in nan inf 1e999 -5; do
    seeded; set_srv a@t.test 429 "{\"anthropic-ratelimit-unified-status\":\"rejected\",\"retry-after\":\"$r\"}"; NOW_OVERRIDE= run_d -- run-once; rc=$?
    stored="$(jex a@t.test reset_epoch)"
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && no_crash \
      && "$PY3" -c 'import math,sys,time; v=float(sys.argv[1]); n=time.time(); sys.exit(0 if math.isfinite(v) and n < v < n + 86400 else 1)' "$stored" 2>/dev/null \
      && ok "B31b retry-after='$r' -> failover done, stored reset is the cooldown" \
      || bad "B31b retry-after='$r' rc=$rc current='$(jget "$STATE" current)' stored='$stored'"
  done

  # B32 an account whose KEY was refused (401/403) is not failed back to on its timer: the failback does not probe, so it would put a
  # key that is STILL refused into the item and break every pool session until the next run - once an hour, for as long as the key
  # stays bad. It is probed again the normal way: by pick_next on a later failover, or - since ga-1yzovub - by the prefer rule on the very
  # run that drops the entry, when the account ranks ahead of the one in use (B32d).
  seeded; set_srv a@t.test 401 '{}'; run_d -- run-once                                   # a's key refused -> on b, a registered 'invalid'
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "invalid" ] || bad "B32 precondition: failover to b / a registered invalid (why='$(jex a@t.test why)')"
  w0=$(writes); pa0=$(probes_of a@t.test); NOW_OVERRIDE=2000000000 run_d -- run-once       # an hour later; a still refused
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(writes)" = "$w0" ] \
    && ok "B32 invalid key past its cooldown -> NO unprobed failback (stays on b, item untouched)" \
    || bad "B32 current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) writes $w0 -> $(writes)"
  # B32d the entry still leaves the registry at its time with a line saying why. Since ga-1yzovub the account is then ASKED once - a ranks ahead of
  # b and is no longer registered - and while its key is still refused the 401 registers it again for another hour (what a failover's candidate gets, B76).
  [ "$(( $(probes_of a@t.test) - pa0 ))" = "1" ] && [ "$(jex a@t.test why)" = "invalid" ] && sane_reset a@t.test 2000000000 \
    && grep -q "exhausted entry for a@t.test dropped: its key was refused" "$LOG" \
    && ok "B32d the refused key's entry leaves the registry at its time WITH a line saying why; a is asked once as a candidate (the failback did not probe it) and, still refused, registered again for an hour" \
    || bad "B32d a-entry='$(jex a@t.test why)' a probed $pa0 -> $(probes_of a@t.test): $(grep -E 'dropped' "$LOG" | tail -n 1)"
  # B32b ...and once its key works again it is used the normal way. B32d's probe registered a until 2000003600 and a failover inside that hour skips
  # it like any candidate refused by a failover, so this one comes after it: b is rejected, a is no longer remembered, answers, and takes the pool.
  set_srv b@t.test 429 "$(hdr_rejected five_hour 2000007200)"; set_srv a@t.test 200 "$HDR_OK"; NOW_OVERRIDE=2000003700 run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B32b ...and once its key works again (and the hour is over) it is used the normal way: probed on the next failover (b rejected -> a)" \
    || bad "B32b current='$(jget "$STATE" current)'"

  # B32c the same for an exhausted entry that does not say WHY it was registered (this daemon always records `why`; a state file edited
  # by hand or written by something else may not, or may say something else). The failback does not probe, so 'unknown why' must not
  # read as 'a rate limit that renews': only an entry that says "rejected" is failed back to. Not acted on, dropped at its time, and said.
  for edit in 'st["exhausted"]["a@t.test"].pop("why", None)' 'st["exhausted"]["a@t.test"]["why"]=None' \
              'st["exhausted"]["a@t.test"]["why"]="limit"' 'st["exhausted"]["a@t.test"]["why"]=["rejected"]'; do
    seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once        # on b, a registered 'rejected'
    [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "rejected" ] || bad "B32c precondition: failover to b / a registered rejected (why='$(jex a@t.test why)')"
    edit_state "$edit"; pa0=$(probes_of a@t.test); w0=$(writes); NOW_OVERRIDE=2000000100 run_d -- run-once; rc=$?   # a's time has passed, a outranks b
    # (a is then asked ONCE, as a candidate the order ranks ahead of b that is no longer registered - ga-1yzovub; it still answers 429, so the pool stays
    # on b and that answer registers it anew with a reset time the clock can believe. What must not happen is a move on the stored entry without a probe.)
    [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(writes)" = "$w0" ] \
      && [ "$(( $(probes_of a@t.test) - pa0 ))" = "1" ] && [ "$(jex a@t.test why)" = "rejected" ] && sane_reset a@t.test 2000000100 \
      && grep -q "exhausted entry for a@t.test does not say why it was registered" "$D/city/.gc/logs/claude-pool-account.log" \
      && ok "B32c entry [$edit] -> NO unprobed failback (stays on b, item untouched), dropped with a WARN; a is asked once (429) and registered anew by that answer" \
      || bad "B32c [$edit]: rc=$rc current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) writes $w0 -> $(writes) a probed $pa0 -> $(probes_of a@t.test) a-entry='$(jex a@t.test why)' reset='$(jex a@t.test reset_epoch)'"
  done

  # B33 what the active account just ANSWERED beats what was stored about it: if it is in the exhausted registry (all accounts had
  # been rejected, the pool stayed put, then it renewed) the entry is cleared now, not left to veto it in a later failover.
  seeded; for e in a b c; do set_srv "$e@t.test" 429 "$(hdr_rejected seven_day 2000000000)"; done; run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -n "$(jex a@t.test reset_epoch)" ] || bad "B33 precondition: all rejected -> stay on a, a registered"
  set_srv a@t.test 200 "$HDR_OK"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -z "$(jex a@t.test reset_epoch)" ] && [ -n "$(jex b@t.test reset_epoch)" ] \
    && ok "B33 the active account answers again -> its stale exhausted entry is cleared (the others are kept)" \
    || bad "B33 current='$(jget "$STATE" current)' a-entry='$(jex a@t.test reset_epoch)' b-entry='$(jex b@t.test reset_epoch)'"

  # ── B36..B43 (gate ga-qmdwdi): the vault is a WITNESS, not the truth; the reset bound; no redirect; lazy vault reads ─────────────
  hide_key() { rm -f "$D/vault/$1"; }
  show_key() { printf '%s' "$(tok_of "$1")" > "$D/vault/$1"; }
  vault_calls() { [ -f "$D/vault/.calls" ] && wc -l < "$D/vault/.calls" | tr -d ' ' || echo 0; }
  nlog() { local c; c="$(grep -c -- "$1" "$D/city/.gc/logs/claude-pool-account.log" 2>/dev/null)"; echo "${c:-0}"; }
  KEYMISS="its key did not come from the vault this run"
  item_set() { "$PY3" - "$D/kc/items/$SVC" "$1" <<'EOF'
import json, sys
b = {"claudeAiOauth": {"accessToken": sys.argv[2], "expiresAt": 4102444800000, "scopes": ["user:inference"], "subscriptionType": None}}
open(sys.argv[1], "w").write(json.dumps(b).encode().hex())
EOF
  }

  # B36 the vault gave no key for the CURRENT account, and for it alone (b and c readable), for ONE run. `token_da_conta` returns
  # None both for 'no key registered' and for 'vault unreadable just now', so that is not 'its key is gone': the item the daemon
  # wrote still holds the decision's credential (fingerprint = the state's), and the daemon keeps the decision and probes THAT.
  # (The old decide() re-seeded on b, and a - never registered as exhausted - was never failed back to.)
  seeded; s0="$(jget "$STATE" since)"; fp0="$(jget "$STATE" fingerprint)"; w0=$(writes); pa0=$(probes_of a@t.test)
  hide_key a@t.test; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(jget "$STATE" since)" = "$s0" ] \
    && [ "$(jget "$STATE" fingerprint)" = "$fp0" ] && [ "$(writes)" = "$w0" ] \
    && ok "B36 only the current account's key missing from the vault for 1 run -> item, decision and 'since' unchanged, no write" \
    || bad "B36 rc=$rc current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) since $s0 -> $(jget "$STATE" since) writes $w0 -> $(writes)"
  [ "$(nlog "$KEYMISS")" = "1" ] && ! grep -qE "choosing again|no usable key any more" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B36b ...with exactly one counted WARN that says only what is known (the key did not come from the vault this run)" \
    || bad "B36b WARN count=$(nlog "$KEYMISS"): $(tail -n 3 "$D/city/.gc/logs/claude-pool-account.log" | cut -c1-200)"
  [ "$(probes_of a@t.test)" = "$((pa0 + 1))" ] && ok "B36c ...and the probe went to the credential the ITEM holds (a), the only copy of the key left" || bad "B36c probes of a: $pa0 -> $(probes_of a@t.test)"
  hide_key a@t.test; run_d -- run-once; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(jget "$STATE" since)" = "$s0" ] && [ "$(nlog "$KEYMISS")" = "3" ] && [ "$(writes)" = "$w0" ] \
    && ok "B36d hidden for 3 runs in a row -> still a, one counted WARN per run (3), nothing written" || bad "B36d current='$(jget "$STATE" current)' warns=$(nlog "$KEYMISS") writes $w0 -> $(writes)"
  show_key a@t.test; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(nlog "$KEYMISS")" = "3" ] && [ -z "$(jex a@t.test why)" ] \
    && ok "B36e key back -> the pool never left a: no further WARN, a not registered as exhausted" || bad "B36e current='$(jget "$STATE" current)' warns=$(nlog "$KEYMISS")"

  # B37 the witness is probed like any active account: rejected / refused -> the normal failover (and a IS registered, which the old
  # re-seed never did); could not tell -> nothing.
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; hide_key a@t.test; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jex a@t.test why)" = "rejected" ] \
    && ok "B37 key hidden + the item's credential REJECTED -> normal failover to b, and a is registered as exhausted" \
    || bad "B37 rc=$rc current='$(jget "$STATE" current)' a-why='$(jex a@t.test why)'"
  seeded; set_srv a@t.test 401 '{}'; hide_key a@t.test; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "invalid" ] \
    && ok "B37b key hidden + the item's credential REFUSED (401) -> failover to b, a registered invalid" || bad "B37b current='$(jget "$STATE" current)' a-why='$(jex a@t.test why)'"
  seeded; w0=$(writes); set_srv a@t.test 500 '{}'; hide_key a@t.test; run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && [ -z "$(jex a@t.test why)" ] \
    && ok "B37c key hidden + the probe could not tell (500) -> nothing changes" || bad "B37c current='$(jget "$STATE" current)' writes $w0 -> $(writes)"

  # B38 ...and when nothing corroborates the decision the pool IS chosen again: item deleted / holding another credential / no
  # fingerprint in the state to compare. (These end in the same place as the old code did; the counted WARN is what tells them
  # apart from it. B38d is the one that is not a re-seed: item unreadable = could not tell = inert.)
  seeded; hide_key a@t.test; rm -f "$D/kc/items/$SVC"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(nlog "$KEYMISS")" = "1" ] && grep -q "nothing corroborates" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B38 key hidden + item DELETED -> chosen again (b), the WARN says nothing corroborates the decision" || bad "B38 current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) warns=$(nlog "$KEYMISS")"
  seeded; hide_key a@t.test; item_set "$TOKEN_c"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(nlog "$KEYMISS")" = "1" ] && grep -q "nothing corroborates" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B38b key hidden + item holds ANOTHER credential (fingerprint differs) -> chosen again (b)" || bad "B38b current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) warns=$(nlog "$KEYMISS")"
  seeded; hide_key a@t.test; edit_state 'st.pop("fingerprint")'; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(nlog "$KEYMISS")" = "1" ] && ok "B38c key hidden + the state has no fingerprint to compare -> chosen again (b)" || bad "B38c current='$(jget "$STATE" current)' warns=$(nlog "$KEYMISS")"
  seeded; w0=$(writes); hide_key a@t.test; touch "$D/kc/locked"; run_d -- run-once; rm -f "$D/kc/locked"
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(nlog "$KEYMISS")" = "1" ] && grep -q "left as it is" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B38d key hidden + the item cannot be read (locked) -> could not tell: decision and item left as they are" || bad "B38d current='$(jget "$STATE" current)' writes $w0 -> $(writes)"

  # B39 the whole vault unreadable (exit 1, not 'Not found') while the item corroborates: the pool keeps working on what it has, and a
  # rejection of the active account is still seen (the old run stopped at 'no account with a usable key', blind to it).
  seeded; w0=$(writes); touch "$D/vault/.broken"; run_d -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] \
    && ok "B39 vault down, a answers -> stays on a, nothing written" || bad "B39 rc=$rc current='$(jget "$STATE" current)' writes $w0 -> $(writes)"
  set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && [ "$(jex a@t.test why)" = "rejected" ] \
    && ok "B39b vault down, a REJECTED -> the rejection is recorded; no candidate has a key, so the item is not touched" || bad "B39b current='$(jget "$STATE" current)' a-why='$(jex a@t.test why)' writes $w0 -> $(writes)"
  rm -f "$D/vault/.broken"

  # B40 the account is missing from the ORDER this run (the usage store lacks its entry) - the same 'lookup found nothing' shape, from
  # another source. It is ranked last, not dropped: it still answers, so the pool stays on it (the old code re-seeded onto b).
  seeded; w0=$(writes)
  "$PY3" - "$D/usage.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1])); d["accounts"] = [a for a in d["accounts"] if a["email"] != "a@t.test"]; json.dump(d, open(sys.argv[1], "w"))
EOF
  run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && grep -q "not in the order of use this run" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B40 current account absent from the order of use -> kept (ranked last), not re-seeded" || bad "B40 current='$(jget "$STATE" current)' writes $w0 -> $(writes)"

  # B41 a key ROTATED in the vault: the item is rewritten to it (heal) and the decision's fingerprint follows - otherwise the next vault
  # miss would find an item that 'does not corroborate' the decision and re-seed.
  TOKEN_a2="sk-ant-oat01-TESTrotatedrotatedrotated00"
  seeded; set_srv_in "$D/srv.json" "$TOKEN_a2" 200 "$HDR_OK"; printf '%s' "$TOKEN_a2" > "$D/vault/a@t.test"; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a2" ] && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_a2")" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] \
    && ok "B41 vault key for the current account rotated -> item rewritten AND the decision's fingerprint follows it" || bad "B41 item=$(item_token | cut -c1-24) fp='$(jget "$STATE" fingerprint)'"
  s0="$(jget "$STATE" since)"; hide_key a@t.test; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a2" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(jget "$STATE" since)" = "$s0" ] \
    && ok "B41b ...so a vault miss right after still finds the item corroborating the decision" || bad "B41b current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24)"

  # B42 the vault is read for the CURRENT account every run and for candidates only when the pool has to move - not for every account.
  seeded; v0=$(vault_calls); run_d -- run-once
  [ "$(( $(vault_calls) - v0 ))" = "1" ] && ok "B42 steady run -> 1 vault read (the current account), not one per account" || bad "B42 vault reads in a steady run: $(( $(vault_calls) - v0 ))"
  new_d; v0=$(vault_calls); run_d -- run-once
  [ "$(( $(vault_calls) - v0 ))" = "1" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B42b seed -> reads only until the first account that answers (1)" || bad "B42b seed vault reads: $(( $(vault_calls) - v0 ))"
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; v0=$(vault_calls); run_d -- run-once
  [ "$(( $(vault_calls) - v0 ))" = "2" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && ok "B42c failover -> the current account + the candidate that answered (2), c never read" || bad "B42c failover vault reads: $(( $(vault_calls) - v0 ))"
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once; set_srv a@t.test 200 "$HDR_OK"; v0=$(vault_calls); NOW_OVERRIDE=2000000100 run_d -- run-once
  [ "$(( $(vault_calls) - v0 ))" = "2" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B42d failback -> the current account + the account failed back to (2), c never read" || bad "B42d failback vault reads: $(( $(vault_calls) - v0 )) current='$(jget "$STATE" current)'"
  # a recovered account whose key does not come back is KEPT (not judged), so a later run with its key still fails back to it
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once; hide_key a@t.test; NOW_OVERRIDE=2000000100 run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ -n "$(jex a@t.test reset_epoch)" ] && grep -q "failback to a@t.test not done: its key did not come from the vault" "$D/city/.gc/logs/claude-pool-account.log" \
    && ok "B42e failback target's key not returned -> no failback, the entry is kept (not judged)" || bad "B42e current='$(jget "$STATE" current)' a-entry='$(jex a@t.test reset_epoch)'"
  show_key a@t.test; set_srv a@t.test 200 "$HDR_OK"; NOW_OVERRIDE=2000000200 run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && ok "B42f ...and the next run, key back, completes the failback" || bad "B42f current='$(jget "$STATE" current)'"

  # B43 the probe does not follow a redirect: urllib re-sends Authorization to wherever a 301/302/303 points (and turns the POST into a
  # GET). A second server stands for 'somewhere else'; its log must stay empty, and a redirect is 'could not tell' - it changes nothing.
  # (307 is a control: urllib refuses to redirect a POST on 307 by itself, so the old code did not leak there either.)
  start_srv2() { # answers 200 to every account; every Bearer it sees is logged to $D/probes2.log
    echo '{}' > "$D/srv2.json"; : > "$D/probes2.log"; rm -f "$D/port2"
    local e n=0; for e in "${EMAILS[@]}"; do set_srv_in "$D/srv2.json" "$(tok_of "$e")" 200 "$HDR_OK"; done
    "$PY3" "$W/mock_api.py" "$D/srv2.json" "$D/probes2.log" "$D/port2" & SRV2_PID=$!
    while [ ! -s "$D/port2" ] && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done
  }
  stop_srv2() { kill "$SRV2_PID" 2>/dev/null; wait "$SRV2_PID" 2>/dev/null; }
  for code in 301 302 303 307; do
    seeded; start_srv2; w0=$(writes)
    set_srv a@t.test "$code" "{\"Location\":\"http://127.0.0.1:$(cat "$D/port2")/v1/messages\"}"; run_d -- run-once; rc=$?
    seen2="$(wc -l < "$D/probes2.log" | tr -d ' ')"; stop_srv2
    [ "$rc" = "0" ] && [ "$seen2" = "0" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(writes)" = "$w0" ] && [ -z "$(jex a@t.test why)" ] \
      && grep -q "redirect http=$code (not followed)" "$D/city/.gc/logs/claude-pool-account.log" \
      && ok "B43 active probe answered with a $code -> not followed (the other server saw no Bearer), 'could not tell', nothing changed" \
      || bad "B43 $code: rc=$rc other-server-saw=$seen2 current='$(jget "$STATE" current)' writes $w0 -> $(writes) a-why='$(jex a@t.test why)'"
  done
  new_d; start_srv2
  set_srv a@t.test 302 "{\"Location\":\"http://127.0.0.1:$(cat "$D/port2")/v1/messages\"}"; run_d -- run-once
  seen2="$(wc -l < "$D/probes2.log" | tr -d ' ')"; stop_srv2
  [ "$seen2" = "0" ] && [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] \
    && ok "B43b seed: a candidate that answers with a redirect is not a candidate -> b, and the other server saw nothing" \
    || bad "B43b other-server-saw=$seen2 current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24)"

  # B44 the reset-time bound, table-driven on classify / register_exhausted / sanitize_state (clock t = 2000000000):
  # usable only if t < reset <= t + 31 days; anything else -> the 429's retry-after, then the 15-minute cooldown.
  got="$("$PY3" - "$DAEMON" <<'EOF' 2>&1
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
t = 2000000000.0; MAX = m.MAX_RETRY_AFTER_S; bad = []
def hdr(reset, ra=None):
    h = {"anthropic-ratelimit-unified-status": "rejected", "anthropic-ratelimit-unified-7d-status": "rejected",
         "anthropic-ratelimit-unified-7d-reset": str(reset), "anthropic-ratelimit-unified-representative-claim": "seven_day"}
    if ra is not None: h["retry-after"] = str(ra)
    return h
cases = [("t+1", t + 1, True), ("t+7d", t + 7 * 86400, True), ("t+MAX (the edge)", t + MAX, True),
         ("t+MAX+1", t + MAX + 1, False), ("t+40d", t + 40 * 86400, False), ("4000000000 (2096)", 4000000000, False),
         ("t (not ahead)", t, False), ("t-1 (behind)", t - 1, False)]
for name, r, want in cases:
    try:
        want_ra = int(r) if want else t + 600                    # retry-after: 600 on the 429
        want_cd = int(r) if want else t + m.DEFAULT_COOLDOWN_S   # no retry-after at all
        got = m.classify(429, hdr(int(r), 600), t).reset_epoch
        if got != want_ra: bad.append(f"classify {name} + retry-after 600 -> {got} (want {want_ra})")
        got = m.classify(429, hdr(int(r)), t).reset_epoch
        if got != want_cd: bad.append(f"classify {name}, no retry-after -> {got} (want {want_cd})")
    except BaseException as e:
        bad.append(f"classify {name} raised {type(e).__name__}")
# the sink: a Probe that carries an out-of-bound time (any caller) is stored as the cooldown
for name, r, want in cases:
    st = {}; m.register_exhausted(st, "x@t.test", m.Probe("rejected", float(r), "seven_day", "http=429"), t)
    got = st["exhausted"]["x@t.test"]["reset_epoch"]; w = float(r) if want else t + m.DEFAULT_COOLDOWN_S
    if got != w: bad.append(f"register_exhausted {name} -> {got} (want {w})")
# sanitize_state: beyond t+MAX dropped; a time already behind t is KEPT (that is an account whose time has come)
st = {"exhausted": {"ok@t": {"reset_epoch": t + MAX}, "far@t": {"reset_epoch": t + MAX + 1}, "y2096@t": {"reset_epoch": 4000000000},
                    "past@t": {"reset_epoch": t - 5000}, "junk@t": {"reset_epoch": 0}}}
m.sanitize_state(st, t)
if sorted(st["exhausted"]) != ["ok@t", "past@t"]: bad.append(f"sanitize_state kept {sorted(st['exhausted'])} (want ['ok@t', 'past@t'])")
print("OK" if not bad else "BAD: " + "; ".join(bad))
EOF
)"
  [ "$got" = "OK" ] && ok "B44 reset bound: usable only if now < reset <= now+31d (edges included), else retry-after, else the cooldown; sink and sanitizer agree" || bad "B44 $got"

  # ── B45..B49 (gate ga-j6393n): the order of use comes from a usage store that LAGS the clock (the collector runs every ~30 min,
  # this daemon every minute). An expired exhausted entry is the ONLY evidence that an account renewed, so it is never consumed on
  # the strength of that order alone: 'a reading from before the reset' is the third state, not 'does not outrank'. ───────────────
  # usage_store <letter>:<session%>:<weekly%>:<reading> ...  - a store the scenario writes itself (no _selftest_fresh: run_d leaves
  # it alone). reading = the epoch at which the numbers were REAL (last_ok_at) | stale@<epoch> (failed collection, old numbers carried
  # forward, flagged) | nostamp (a good reading with no last_ok_at). An account left out of the arguments has NO ROW.
  usage_store() {
    "$PY3" - "$D/usage.json" "$@" <<'EOF'
import json, sys
from datetime import datetime, timezone
iso = lambda e: datetime.fromtimestamp(float(e), timezone.utc).isoformat()
accts = []; newest = 0.0
for spec in sys.argv[2:]:
    who, sess, week, rd = spec.split(":")
    a = {"email": who + "@t.test", "weekly_all": {"percent": float(week), "resets_at": "204%d-01-01T00:00:00+00:00" % (ord(who) - ord("a"))},
         "session": {"percent": float(sess)}}
    if rd.startswith("stale@"):
        a.update(ok=False, stale=True, last_ok_at=iso(rd[6:]), collected_at=iso(float(rd[6:]) + 1800))
    elif rd == "nostamp":
        a.update(ok=True, stale=False)
    else:
        a.update(ok=True, stale=False, last_ok_at=iso(rd), collected_at=iso(rd)); newest = max(newest, float(rd))
    accts.append(a)
json.dump({"updated_at": iso(newest), "accounts": accts}, open(sys.argv[1], "w"))
EOF
  }
  R=2000000000
  # onb: the world the reviewer reproduced - a seeded, then rejected on its 5h window (reset R) -> the pool is on b, a is in the registry.
  onb() { seeded; set_srv a@t.test 429 "$(hdr_rejected five_hour $R)"; NOW_OVERRIDE=$((R - 3600)) run_d -- run-once; }

  # B45 THE REVIEWER'S SCRIPT. The store was collected while a's 5h window was exhausted (a at session 100% -> banded last, order
  # b,c,a), 10 min BEFORE the reset. The window renews, the daemon ticks 60 s after the reset: the store cannot know that, so a's
  # entry - the only evidence a recovered - must survive the tick (and say it is waiting). The collector then runs (a at 0%, order
  # a,b,c) and the next tick fails back. At ad18b45 the entry was dropped in silence at the first tick and the pool never went back.
  onb
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "rejected" ] && ok "B45a precondition: failed over to b, a registered 'rejected' (reset R)" \
    || bad "B45a precondition: current='$(jget "$STATE" current)' a-why='$(jex a@t.test why)'"
  usage_store a:100:10:$((R - 600)) b:5:10:$((R - 600)) c:5:10:$((R - 600))
  set_srv a@t.test 200 "$HDR_OK"; w0=$(writes); pa0=$(probes_of a@t.test); NOW_OVERRIDE=$((R + 60)) run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(probes_of a@t.test)" = "$pa0" ] && [ "$(jex a@t.test why)" = "rejected" ] \
    && ok "B45 reset passed, store collected BEFORE it -> a's entry is KEPT (and a is not probed, the pool does not move)" \
    || bad "B45 current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)' writes $w0 -> $(writes)"
  grep -q "waiting for a usage collection of a@t.test taken after its reset" "$LOG" && ok "B45b ...and the log says what it is waiting for" || bad "B45b no 'waiting' line: $(tail -n 3 "$LOG" | tr '\n' '|')"
  usage_store a:0:10:$((R + 600)) b:5:10:$((R + 600)) c:5:10:$((R + 600))
  NOW_OVERRIDE=$((R + 660)) run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ] && [ -z "$(jex a@t.test why)" ] && grep -q "SWITCH b@t.test -> a@t.test.*failback" "$LOG" \
    && ok "B45c the next collection (a at 0%, after the reset) -> the pool goes back to a" \
    || bad "B45c current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) a-entry='$(jex a@t.test why)'"

  # B45d the CONTROL: the same lag, but the old reading says a is healthy (it was taken before a ran out). Ranking by it would fail back
  # at once - and be right by luck. A reading from before the reset says nothing about after it either way: it waits for a collection.
  onb; usage_store a:5:10:$((R - 600)) b:5:10:$((R - 600)) c:5:10:$((R - 600)); set_srv a@t.test 200 "$HDR_OK"; w0=$(writes); NOW_OVERRIDE=$((R + 60)) run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(jex a@t.test why)" = "rejected" ] \
    && ok "B45d a reading from before the reset that says 'com saldo' is no evidence either: kept, no failback yet" \
    || bad "B45d current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)'"

  # B45e the store collected AFTER the reset, and it ranks a behind the account in use (a still at session 100%): known, so the entry
  # is dropped - and the drop says why (every removal has a line).
  onb; usage_store a:100:10:$((R + 300)) b:5:10:$((R + 300)) c:5:10:$((R + 300)); set_srv a@t.test 200 "$HDR_OK"; w0=$(writes); pa0=$(probes_of a@t.test); NOW_OVERRIDE=$((R + 360)) run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(probes_of a@t.test)" = "$pa0" ] && [ -z "$(jex a@t.test why)" ] \
    && grep -q "exhausted entry for a@t.test dropped: the usage collected .* ranks it behind b@t.test" "$LOG" \
    && ok "B45e fresh store ranks the recovered a behind b -> entry dropped WITH a log line saying why; no move, no probe" \
    || bad "B45e current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)': $(grep -E 'dropped|waiting' "$LOG" | tail -n 2 | tr '\n' '|')"

  # B45f..h what is not a good reading of THAT account taken after its reset is not evidence, whatever the order says:
  #   f: the collection of a failed (stale / ok=false) - the library bands it 'unknown', the numbers are carried over from before
  #   g: the store has no row for a at all
  #   h: a reading stamped far ahead of the clock (not taken yet: not a time we can compare)
  #   i: a good reading with no last_ok_at
  # In every case the entry is KEPT and the log says why; a would otherwise be failed back to by an order that is guessing.
  for row in 'f|a:5:10:stale@'$((R + 300))' b:5:10:'$((R + 300))' c:5:10:'$((R + 300))'|its last collection failed' \
              'g|b:5:10:'$((R + 300))' c:5:10:'$((R + 300))'|has no row for it' \
              'h|a:5:10:'$((R + 3 * 86400))' b:5:10:'$((R + 300))' c:5:10:'$((R + 300))'|ahead of the clock' \
              'i|a:5:10:nostamp b:5:10:'$((R + 300))' c:5:10:'$((R + 300))'|no usable last_ok_at'; do
    id="${row%%|*}"; rest="${row#*|}"; spec="${rest%|*}"; want="${rest##*|}"
    onb; usage_store $spec; set_srv a@t.test 200 "$HDR_OK"; w0=$(writes); NOW_OVERRIDE=$((R + 360)) run_d -- run-once
    [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(jex a@t.test why)" = "rejected" ] && grep -q "waiting for a usage collection of a@t.test.*$want" "$LOG" \
      && ok "B45$id no good post-reset reading of a ($want) -> entry kept, no failback, the log says why" \
      || bad "B45$id current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)': $(grep -E 'waiting|dropped' "$LOG" | tail -n 1)"
  done

  # B46 two recovered accounts outrank the active one (c), and the write for the first is REFUSED. The failback did not happen, so the one
  # that was not even tried (b) must stay in the registry like the one that failed (a): at ad18b45 b was dropped in silence, only a kept.
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day $R)"; NOW_OVERRIDE=$((R - 3600)) run_d -- run-once                         # a -> b
  set_srv b@t.test 429 "$(hdr_rejected seven_day $R)"; NOW_OVERRIDE=$((R - 3500)) run_d -- run-once                                 # b -> c
  [ "$(jget "$STATE" current)" = "c@t.test" ] && [ -n "$(jex a@t.test reset_epoch)" ] && [ -n "$(jex b@t.test reset_epoch)" ] || bad "B46 precondition: on c, a and b registered (current='$(jget "$STATE" current)')"
  set_srv a@t.test 200 "$HDR_OK"; set_srv b@t.test 200 "$HDR_OK"; touch "$D/kc/refuse-writes"; w0=$(writes); NOW_OVERRIDE=$((R + 60)) run_d -- run-once; rm -f "$D/kc/refuse-writes"
  [ "$(jget "$STATE" current)" = "c@t.test" ] && [ "$(writes)" = "$w0" ] && [ "$(jex a@t.test why)" = "rejected" ] && [ "$(jex b@t.test why)" = "rejected" ] \
    && grep -q "failback to a@t.test not done.*the 1 not tried" "$LOG" \
    && ok "B46 write refused for the best recovered account -> BOTH entries stay (the failed one and the one never tried), the log counts the untried" \
    || bad "B46 current='$(jget "$STATE" current)' a='$(jex a@t.test why)' b='$(jex b@t.test why)' writes $w0 -> $(writes): $(grep -E 'failback|dropped' "$LOG" | tail -n 2 | tr '\n' '|')"
  NOW_OVERRIDE=$((R + 120)) run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -z "$(jex a@t.test why)" ] && [ -z "$(jex b@t.test why)" ] \
    && grep -q "exhausted entry for b@t.test dropped: recovered, but ranks behind a@t.test, which took the pool" "$LOG" \
    && ok "B46b writes work again -> back on a; b, ranked behind it, is dropped WITH a line saying why" \
    || bad "B46b current='$(jget "$STATE" current)' a='$(jex a@t.test why)' b='$(jex b@t.test why)': $(grep -E 'failback|dropped' "$LOG" | tail -n 2 | tr '\n' '|')"

  # B47 a recovered account whose key does NOT come from the vault this run is kept, not judged.
  onb; hide_key a@t.test; set_srv a@t.test 200 "$HDR_OK"; NOW_OVERRIDE=$((R + 60)) run_d -- run-once; show_key a@t.test
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(jex a@t.test why)" = "rejected" ] && grep -q "failback to a@t.test not done: its key did not come from the vault this run" "$LOG" \
    && ok "B47 recovered a, no key from the vault this run -> entry kept for the next run (and the log says so)" \
    || bad "B47 current='$(jget "$STATE" current)' a-entry='$(jex a@t.test why)'"
  # B47b ...and it does not stop the failback: with a and b both recovered and ahead of c, a's missing key leaves a in the registry and the
  # next candidate (b) is still gone back to.
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day $R)"; NOW_OVERRIDE=$((R - 3600)) run_d -- run-once                         # a -> b
  set_srv b@t.test 429 "$(hdr_rejected seven_day $R)"; NOW_OVERRIDE=$((R - 3500)) run_d -- run-once                                 # b -> c
  set_srv a@t.test 200 "$HDR_OK"; set_srv b@t.test 200 "$HDR_OK"; hide_key a@t.test; NOW_OVERRIDE=$((R + 60)) run_d -- run-once; show_key a@t.test
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jex a@t.test why)" = "rejected" ] && [ -z "$(jex b@t.test why)" ] \
    && ok "B47b a (no key) is kept and the failback goes on to b" \
    || bad "B47b current='$(jget "$STATE" current)' a='$(jex a@t.test why)' b='$(jex b@t.test why)'"

  # B48 nothing leaves the registry in silence. Each way an entry is removed has its own line:
  #  - the active account answered (B33's case)         - a refused key at its time (B32's case)
  # (the others - ranks behind, took the pool, no why - are asserted in B45e / B46b / B32c.)
  seeded; for e in a b c; do set_srv "$e@t.test" 429 "$(hdr_rejected seven_day $R)"; done; NOW_OVERRIDE=$((R - 3600)) run_d -- run-once
  set_srv a@t.test 200 "$HDR_OK"; NOW_OVERRIDE=$((R - 3500)) run_d -- run-once
  grep -q "exhausted entry for a@t.test dropped: it answered the probe" "$LOG" && ok "B48 the active account answers -> its entry is dropped WITH a line" || bad "B48 no line: $(grep -E 'dropped' "$LOG" | tail -n 2)"

  # B49 THE POOL ITEM ONLY (Athos 05/10: a setup-token in the default item kills Mayor's / the crews' Remote Control).
  #  1. across a whole failover + failback run, every service name security was asked for - read or write - is the pool's hashed one,
  #     and the only item that exists is that one;
  #  2. the writer itself refuses any service name that is not "Claude Code-credentials-<8 hex>", the bare default one included.
  onb; usage_store a:0:10:$((R + 600)) b:5:10:$((R + 600)) c:5:10:$((R + 600)); NOW_OVERRIDE=$((R + 660)) run_d -- run-once
  svcs="$(grep -o 'Claude Code-credentials[^ ]*' "$D/kc/argv.log" | sort -u)"; wr="$(sed 's/^WRITE //' "$D/kc/writes.log" | sort -u)"; has="$(ls "$D/kc/items")"
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$svcs" = "$SVC" ] && [ "$wr" = "$SVC" ] && [ "$has" = "$SVC" ] \
    && ok "B49 a full failover+failback: security was only ever asked for the pool's hashed item, and only that item exists" \
    || bad "B49 current='$(jget "$STATE" current)' asked-for='$svcs' written='$wr' items='$has' (want '$SVC')"
  new_d
  got="$(env -i HOME="$D/home" PATH="$BB:/usr/bin:/bin" FAKE_KC="$D/kc" "$PY3" - "$DAEMON" <<'EOF' 2>&1
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
m.item_service = lambda: "Claude Code-credentials"           # the default item, owned by Mayor and the crews
r1 = m.write_item("athos", "sk-ant-oat01-NEVERWRITTEN")
m.item_service = lambda: "Claude Code-credentials-0123abcz"   # a suffix, but not 8 hex
r2 = m.write_item("athos", "sk-ant-oat01-NEVERWRITTEN")
m.item_service = lambda: "Claude Code-credentials-0123abcd"   # a name in the pool shape: the guard is not a blanket refusal
r3 = m.write_item("athos", "sk-ant-oat01-ALLOWED")
print("RESULT", r1, r2, r3)
EOF
)"
  [ "$(printf '%s' "$got" | tail -n 1)" = "RESULT False False True" ] && [ "$(ls "$D/kc/items")" = "Claude Code-credentials-0123abcd" ] && [ "$(wc -l < "$D/kc/argv.log" | tr -d ' ')" = "1" ] \
    && ok "B49b write_item refuses the default item and any non-8-hex name (security never called for them), and still writes a pool-shaped one" \
    || bad "B49b $(printf '%s' "$got" | tail -n 3 | tr '\n' '|') items='$(ls "$D/kc/items" | tr '\n' '|')' argv-lines=$(wc -l < "$D/kc/argv.log" 2>/dev/null)"

  # B50 the decision cannot be PUBLISHED (full disk, a read-only state dir). decide() has already run, so the pool item may already hold
  # the new account while the file the WhatsApp services read still names the old one. Exit 1 either way, but the log must say WHICH:
  # a bare 'unhandled PermissionError' reads as 'nothing happened' (gate ga-aozw8x). $D holds the state file's directory, and the
  # temp file for the atomic replace is created there, so a read-only $D is exactly 'the state cannot be written'.
  ro_state_run() { # ro_state_run  -> runs the daemon with the state dir read-only; sets rc; prints nothing; skips (rc=skip) if that is not enforceable (root)
    : > "$LOG"; chmod a-w "$D"
    if ( : > "$D/.rotest" ) 2>/dev/null; then rm -f "$D/.rotest"; chmod u+w "$D"; rc=skip; return 0; fi
    run_d -- run-once; rc=$?; chmod u+w "$D"
  }
  seeded; set_srv a@t.test 429 "$(hdr_rejected five_hour 2000000000)"; ro_state_run
  if [ "$rc" = "skip" ]; then echo "  - B50 skipped: cannot make the state dir read-only for this user (root?)"
  else
    [ "$rc" = "1" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jget "$STATE" current)" = "a@t.test" ] \
      && ok "B50 publish fails after the failover: exit 1, the item holds b, the published decision still says a" \
      || bad "B50 rc=$rc item=$(item_token | cut -c1-24) published current='$(jget "$STATE" current)'"
    grep -qF "decision NOT published (PermissionError) but the pool item was switched to b@t.test fp=$(fp_of "$TOKEN_b")" "$LOG" \
      && ok "B50b the log says the pool item WAS switched (to whom, which fingerprint) and that the decision file disagrees" \
      || bad "B50b log: $(tail -n 3 "$LOG" | tr '\n' '|')"
    grep -qF "$TOKEN_b" "$LOG" && bad "B50c a token reached the log" || ok "B50c no token in that log"
    # the other branch: the run only recorded exhausted accounts and moved nothing - the line must not claim a switch
    seeded; set_srv a@t.test 429 "$(hdr_rejected five_hour 2000000000)"; set_srv b@t.test 429 "$(hdr_rejected five_hour 2000000000)"
    set_srv c@t.test 429 "$(hdr_rejected five_hour 2000000000)"; ro_state_run
    [ "$rc" = "1" ] && [ "$(item_token)" = "$TOKEN_a" ] \
      && ok "B50d publish fails on a run that moved nothing: exit 1, the item still holds a" || bad "B50d rc=$rc item=$(item_token | cut -c1-24)"
    grep -qF "decision NOT published (PermissionError); this run did not move the pool item to another account" "$LOG" && ! grep -q "was switched to" "$LOG" \
      && ok "B50e ...and the log does not claim a switch" || bad "B50e log: $(tail -n 3 "$LOG" | tr '\n' '|')"
  fi

  # B34 the wrapper reads GC_POOL_CRED_DIR, the daemon CLAUDE_POOL_CRED_DIR (its test seam): the two must agree on the item, or the
  # daemon feeds an item nobody reads. The daemon honours the wrapper's name too (empty counts as unset).
  new_d; run_d CLAUDE_POOL_CRED_DIR= "GC_POOL_CRED_DIR=$POOL_DIR" -- run-once; rc=$?
  [ "$rc" = "0" ] && [ "$(item_token)" = "$TOKEN_a" ] \
    && ok "B34 only GC_POOL_CRED_DIR set (as the wrapper reads it) -> the daemon writes the same item" || bad "B34 rc=$rc item=$(item_token | cut -c1-24) kc=$(ls "$D/kc/items" | tr '\n' ' ')"

  # B35 the epoch parser itself, table-driven: every shape of 'not an epoch' is None - never a float that is truthy-but-wrong
  # (nan), never an exception, never a number outside 2001..2100.
  got="$("$PY3" - "$DAEMON" <<'EOF' 2>&1
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
bad = []
for v in ["nan", "inf", "-inf", "1e999", "9e15", "0", "-5", "1000", "abc", "", "  ", "9999-12-31T23:59:59Z", "0001-01-01T00:00:00Z", "0001-01-01T00:00:00+14:00", "2000000000000000000"]:
    try: r = m._epoch(v)
    except BaseException as e: bad.append(f"{v!r} raised {type(e).__name__}"); continue
    if r is not None: bad.append(f"{v!r} -> {r!r} (want None)")
for v, want in [("2000000000", 2000000000.0), ("2000000000000", 2000000000.0), ("2033-05-18T03:33:20Z", 2000000000.0)]:
    try: r = m._epoch(v)
    except BaseException as e: bad.append(f"{v!r} raised {type(e).__name__}"); continue
    if r != want: bad.append(f"{v!r} -> {r!r} (want {want})")
print("OK" if not bad else "BAD: " + "; ".join(bad))
EOF
)"
  [ "$got" = "OK" ] && ok "B35 _epoch: junk -> None (no exception, no nan/inf, nothing outside 2001-2100); real epochs/ms/ISO survive" || bad "B35 $got"

  # B24 the log itself withholds a token-shaped message (defence in depth: a future f-string that interpolates a token)
  new_d
  got="$(GC_CITY_PATH="$D/city" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
m.log("INFO", "oops " + sys.argv[2])' "$DAEMON" "$TOKEN_a" 2>&1; cat "$D/city/.gc/logs/claude-pool-account.log" 2>/dev/null)"
  printf '%s' "$got" | grep -qF "$TOKEN_a" && bad "B24 the log wrote a token-shaped message" || { printf '%s' "$got" | grep -q "withheld" && ok "B24 a token-shaped log message is withheld" || bad "B24 nothing logged: $got"; }


  # B18 the probe URL override only ever honours loopback (a token must not be aimable elsewhere by env)
  got="$(CLAUDE_POOL_PROBE_URL="https://evil.example/v1/messages" GC_CITY_PATH="$D/city" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
print(m.probe_url())' "$DAEMON" 2>/dev/null)"
  [ "$got" = "https://api.anthropic.com/v1/messages" ] && ok "B18 a non-loopback CLAUDE_POOL_PROBE_URL is ignored" || bad "B18 probe_url() -> '$got'"

  # ── ga-6gat1o: the pool CREDENTIALS FILE ─────────────────────────────────────────────────────────
  # A pool session whose Keychain is locked cannot read the item the daemon switches; it reads $POOL_DIR/.credentials.json instead. The
  # decision used to reach the item only, so those sessions ran on whatever the file held - in the incident, a stale full login of an
  # account whose weekly limit was spent. B51..B58: the daemon writes and heals that file too, with the item's rigour, and it refuses to
  # write where a wrong file would be somebody's own login. $POOL_DIR is shared by every scenario (it lives under $W): new_d clears the file.
  CF="$POOL_DIR/.credentials.json"
  TOKEN_STALE="sk-ant-oat01-TESTSTALEdddddddddddddddddddd"
  cf_token() { # the accessToken in the pool credentials file: <no-file> | <unreadable> | the token
    [ -e "$CF" ] || { echo "<no-file>"; return; }
    "$PY3" -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["claudeAiOauth"]["accessToken"])
except Exception: print("<unreadable>")' "$CF"
  }
  cf_mode() { stat -f '%Lp' "$CF" 2>/dev/null || stat -c '%a' "$CF" 2>/dev/null || echo "<no-file>"; }
  cf_sig() { stat -f '%i:%m' "$CF" 2>/dev/null || stat -c '%i:%Y' "$CF" 2>/dev/null || echo "<no-file>"; }   # inode:mtime - a rename over the file changes the inode
  cf_tmp_left() { ls -A "$POOL_DIR" 2>/dev/null | grep -c '^\.credentials\.json\.tmp\.' || true; }
  cf_login() { # cf_login <token>: what a `claude` login leaves in the pool dir (refresh token, a near expiry, more scopes) - the stale file of the incident
    mkdir -p "$POOL_DIR"; "$PY3" - "$CF" "$1" <<'EOF'
import json, sys
open(sys.argv[1], "w").write(json.dumps({"claudeAiOauth": {"accessToken": sys.argv[2], "refreshToken": "REFRESH-SECRET-VALUE-zzz", "expiresAt": 1999030000000,
                       "scopes": ["user:profile", "user:inference"], "subscriptionType": "max", "organizationUuid": "ORG-SECRET-UUID"}}))
EOF
  }
  cf_leaks() { # fingerprints of the secrets found where none belongs (argv, log, state, output); the credentials file is the one place a token goes
    local l="" t
    for t in "$TOKEN_a" "$TOKEN_b" "$TOKEN_c" "$TOKEN_STALE" "REFRESH-SECRET-VALUE" "ORG-SECRET-UUID"; do
      grep -rqF "$t" "$D/kc/argv.log" "$D/city/.gc/logs" "$STATE" "$D/out.txt" 2>/dev/null && l="$l $(fp_of "$t")"
    done; echo "$l"
  }

  # B51 the seed writes the file as well as the item: the same credential, inference-only like the item's blob, 0600, the decision's fingerprint
  new_d; run_d -- run-once
  [ "$(item_token)" = "$TOKEN_a" ] && [ "$(cf_token)" = "$TOKEN_a" ] && [ "$(cf_mode)" = "600" ] && [ "$(cf_tmp_left)" = "0" ] && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$(cf_token)")" ] \
    && ok "B51 seed -> the item AND the pool credentials file hold account a (0600, no temp file left, the decision's fingerprint)" \
    || bad "B51 item=$(item_token | cut -c1-24) file=$(cf_token | cut -c1-24) mode=$(cf_mode) tmp-left=$(cf_tmp_left) fp='$(jget "$STATE" fingerprint)'"
  blob="$("$PY3" -c 'import json,sys; b=json.load(open(sys.argv[1]))["claudeAiOauth"]; print(sorted(b.keys()), b["scopes"], b.get("refreshToken","<none>"))' "$CF" 2>/dev/null)"
  [ "$blob" = "['accessToken', 'expiresAt', 'scopes', 'subscriptionType'] ['user:inference'] <none>" ] && ok "B51b the file's blob is inference-only: no refresh token (a session cannot refresh it into another account)" || bad "B51b file blob shape: $blob"
  # B51c a failover moves the file with the item
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(item_token)" = "$TOKEN_b" ] && [ "$(cf_token)" = "$TOKEN_b" ] && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_b")" ] \
    && ok "B51c failover a -> b: the item, the file and the decision all move to b together" \
    || bad "B51c current='$(jget "$STATE" current)' item=$(item_token | cut -c1-24) file=$(cf_token | cut -c1-24)"

  # B52 THE INCIDENT: item and decision agree on a, the file holds a stale full login of another account. The file is rewritten, the line
  # before the rewrite says what the login looked like (shape only), and the item is not touched (it was right).
  seeded; cf_login "$TOKEN_STALE"; TZ=UTC touch -t 202610052341.56 "$CF"; w0=$(writes)
  printf '%s\n' ' 4246       00:09 ttys002  claude' > "$D/kc/ps.out"
  run_d -- run-once; fl="$(grep 'foreign login in the pool credentials file' "$LOG" | head -1)"
  [ "$(cf_token)" = "$TOKEN_a" ] && [ "$(cf_mode)" = "600" ] && [ "$(writes)" = "$w0" ] \
    && ok "B52 a stale login in the pool credentials file -> the file is rewritten to the decision's credential; the item (already right) is not written" \
    || bad "B52 file=$(cf_token | cut -c1-24) mode=$(cf_mode) item writes $w0 -> $(writes)"
  grep -qF "pool credentials file holds fp=$(fp_of "$TOKEN_STALE") but the decision is a@t.test fp=$(fp_of "$TOKEN_a") - rewriting" "$LOG" \
    && ok "B52b a WARN names the fingerprints (file vs decision) - the detector" || bad "B52b no WARN: $(grep -i 'credentials file' "$LOG" | tail -n 3 | tr '\n' '|')"
  case "$fl" in *"(fp=$(fp_of "$TOKEN_STALE"))"*"refreshToken=yes expiresAt=2033-"*"scopes=['user:inference', 'user:profile']"*"subscriptionType=max"*"file modified 2026-10-05T23:41:56Z"*"pid=4246 age=00:09 tty=ttys002"*) \
      ok "B52c ...and one 'foreign login' line first: the login's shape (refresh token yes, scopes, expiry, tier), when the file changed, the young claude processes" ;; *) bad "B52c line: '$fl'" ;; esac
  [ -z "$(cf_leaks)" ] && ok "B52d no token, refresh token or other field VALUE in argv/log/state/output (key names and non-secret scalars only)" || bad "B52d secrets leaked (fingerprints:$(cf_leaks))"
  # a file that already holds the decision's credential is left alone: no write, no WARN (the sweep every run is not a rewrite every run)
  m0="$(cf_sig)"; : > "$LOG"; run_d -- run-once
  [ "$(cf_token)" = "$TOKEN_a" ] && [ "$(cf_sig)" = "$m0" ] && ! grep -qi 'credentials file' "$LOG" \
    && ok "B52e a file that already holds the decision's credential is not rewritten and not mentioned" || bad "B52e file=$(cf_token | cut -c1-24) log: $(grep -i 'credentials file' "$LOG" | tail -n 2 | tr '\n' '|')"

  # B52f the same stale file with the Keychain LOCKED - the incident's real condition: the daemon cannot read the item either, and the file
  # is still put right (the item is "could not tell": not touched; the file is a different place with its own reading)
  seeded; cf_login "$TOKEN_STALE"; touch "$D/kc/locked"; w0=$(writes); run_d -- run-once; rm -f "$D/kc/locked"
  [ "$(cf_token)" = "$TOKEN_a" ] && [ "$(writes)" = "$w0" ] && grep -q "pool item unreadable" "$LOG" \
    && ok "B52f locked Keychain + stale file -> the item is left alone (unreadable), the file is rewritten to the decision" || bad "B52f file=$(cf_token | cut -c1-24) writes $w0 -> $(writes)"

  # B53 a MISSING file and an EMPTY one are both 'nothing there to lose': written
  seeded; rm -f "$CF"; run_d -- run-once
  [ "$(cf_token)" = "$TOKEN_a" ] && [ "$(cf_mode)" = "600" ] && grep -q "pool credentials file missing but the decision is a@t.test" "$LOG" \
    && ok "B53 file missing -> recreated for the decision (WARN says missing)" || bad "B53 file=$(cf_token | cut -c1-24) mode=$(cf_mode)"
  seeded; : > "$CF"; run_d -- run-once
  [ "$(cf_token)" = "$TOKEN_a" ] && ok "B53b file empty (0 bytes) -> rewritten for the decision" || bad "B53b file=$(cf_token | cut -c1-24)"

  # B54 a file that CANNOT BE READ AS A CREDENTIAL is not overwritten: it could be a login this does not understand, and what the pool runs
  # on stays visible - an ERROR in the log, and no clean-run heartbeat (the guard's liveness alert fires on a missing one). Garbage, other
  # JSON shapes, an empty token and a directory in the file's place are all that one state.
  b54=""
  for content in 'not json at all {' '{"foo": 1}' '[]' 'null' '{"claudeAiOauth": {"accessToken": ""}}' '{"claudeAiOauth": []}'; do
    seeded; printf '%s' "$content" > "$CF"; cp "$CF" "$D/cf.before"; rm -f "$HB"; run_d -- run-once
    cmp -s "$CF" "$D/cf.before" && grep -q "ERROR.*pool credentials file cannot be read as a credential" "$LOG" && hb_none || b54="$b54 [$content]"
  done
  [ -z "$b54" ] && ok "B54 unreadable-as-a-credential file (garbage, other shapes, empty token) -> ERROR, file untouched, no clean-run heartbeat" || bad "B54 wrong handling for:$b54"
  seeded; rm -f "$CF" "$HB"; mkdir "$CF"; run_d -- run-once
  [ -d "$CF" ] && grep -q "ERROR.*pool credentials file cannot be read as a credential" "$LOG" && hb_none \
    && ok "B54b a directory where the file belongs (OSError on read) -> ERROR, left alone, no clean-run heartbeat" || bad "B54b dir=$([ -d "$CF" ] && echo yes || echo no) log: $(grep -i 'credentials file' "$LOG" | tail -n 2 | tr '\n' '|')"

  # B55 the file cannot be WRITTEN during a switch (here: a directory sits in its place, so the rename onto it fails - works as root too) ->
  # the switch is refused, the decision stays where it was, ERROR, no temp file left. The item may already hold b (B50's case); the next
  # run's heal and probe settle it.
  seeded; rm -f "$CF" "$HB"; mkdir "$CF"; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(cf_tmp_left)" = "0" ] && grep -q "ERROR.*credentials file not switched to b@t.test - decision NOT changed" "$LOG" && hb_none \
    && ok "B55 the file cannot be written -> the switch to b is refused ('decision NOT changed'), no temp file left, no clean-run heartbeat" \
    || bad "B55 current='$(jget "$STATE" current)' tmp-left=$(cf_tmp_left) log: $(grep -E 'ERROR' "$LOG" | tail -n 3 | tr '\n' '|')"
  rmdir "$CF" 2>/dev/null

  # B56 the writer refuses a pool dir that is somebody's own login: the home directory, ~/.claude, CLAUDE_CONFIG_DIR, a symlink to one of
  # them (the real path is what counts), and a relative path (its meaning depends on where the daemon was started). Nothing is written there.
  b56=""
  for pd in home home/.claude cfg poollink; do
    new_d; mkdir -p "$D/home/.claude" "$D/cfg"; ln -s "$D/home/.claude" "$D/poollink"
    run_d "CLAUDE_POOL_CRED_DIR=$D/$pd" "CLAUDE_CONFIG_DIR=$D/cfg" -- run-once
    [ -z "$(find "$D/home" "$D/cfg" -name '.credentials.json*' 2>/dev/null)" ] && grep -q "ERROR.*refusing to write the credentials file: the pool dir is the home directory or a claude config directory" "$LOG" && hb_none || b56="$b56 $pd"
  done
  [ -z "$b56" ] && ok "B56 pool dir = home / ~/.claude / CLAUDE_CONFIG_DIR / a symlink to one -> refused with an ERROR, nothing written" || bad "B56 not refused (or something written) for:$b56"
  new_d; ( cd "$D/home" && run_d CLAUDE_POOL_CRED_DIR=rel/pooldir -- run-once )
  [ -z "$(find "$D" -name '.credentials.json*' 2>/dev/null)" ] && grep -q "ERROR.*refusing to write the credentials file: the pool dir is not an absolute path" "$LOG" \
    && ok "B56b a relative pool dir -> refused, nothing written under the daemon's cwd" || bad "B56b found: $(find "$D" -name '.credentials.json*' 2>/dev/null | tr '\n' ' ') log: $(grep -i 'refusing' "$LOG" | tail -n 1)"

  # B57 the decision names an account whose key the vault does not give this run, and the item holds the decision's credential: the daemon
  # keeps the decision (current_credential's second witness) and still heals the FILE against that credential
  seeded; hide_key a@t.test; cf_login "$TOKEN_STALE"; run_d -- run-once; show_key a@t.test
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(cf_token)" = "$TOKEN_a" ] && [ -z "$(cf_leaks)" ] \
    && ok "B57 key not from the vault, item corroborates the decision -> the stale file is healed from the item's credential, no secret leaked" \
    || bad "B57 current='$(jget "$STATE" current)' file=$(cf_token | cut -c1-24) leaks:$(cf_leaks)"

  # B58 the PROBE asks the way the pool does (ga-6gat1o): a model the pool runs - a Haiku verdict says nothing about a Sonnet limit - with
  # the Claude Code system prompt; and every request it made says so (none unparsed, none on another model).
  seeded; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; run_d -- run-once
  bodies="$D/probes.log.bodies"
  n="$(wc -l < "$bodies" 2>/dev/null | tr -d ' ')"; models="$("$PY3" -c 'import json,sys; print(" ".join(sorted({"unparsed" if json.loads(l).get("unparsed") else str(json.loads(l).get("model")) for l in open(sys.argv[1])})))' "$bodies" 2>/dev/null)"
  sysok="$("$PY3" -c 'import json,sys
rows = [json.loads(l) for l in open(sys.argv[1])]
print(bool(rows) and all(isinstance(r.get("system"), list) and r["system"] and str(r["system"][0].get("text")).startswith("You are Claude Code") for r in rows))' "$bodies" 2>/dev/null)"
  case "$models" in *haiku*|*unparsed*|"") bad "B58 probe model(s): '$models' (n=$n)" ;; *sonnet*) ok "B58 the probe asks for a Sonnet model, not Haiku ($models; $n requests)" ;; *) bad "B58 probe model(s): '$models'" ;; esac
  [ "$sysok" = "True" ] && ok "B58b every probe carries the Claude Code system prompt" || bad "B58b system prompt: $sysok"
  [ -z "$(cf_leaks)" ] && ok "B58c no secret in argv/log/state/output after a failover run that wrote the file" || bad "B58c leaked (fingerprints:$(cf_leaks))"


  # ══ B60+ (ga-8hcnvb.2.1) the Escape that unsticks a pool session sitting on claude's limit modal after the account was switched ═════════
  # After the daemon rewrites the pool item, claude picks the new credential up within ~30 s - but a session that was already on the limit
  # modal ("What do you want to do? ... Stop and wait for limit to reset") waits for a key and never notices. The daemon sends that one
  # key, Escape, and only to a session it can PROVE is a pool session, on the modal of the credential it replaced, in the cycle of the
  # switch. Every read it makes has three outcomes - yes / no / can't tell - and can't tell presses nothing and forgets nothing. So the
  # scenarios below are mostly the negative cases, each one next to a control pane that DOES get its key (a "no key" that a world with no
  # working Escape would also produce proves nothing): this file fails on a daemon that cannot send the Escape at all.
  #
  # Clock: the switch happens in the run at NOW_BASE ("t0"); `later <s>` is a run s seconds after it. A session that was launched before the
  # switch has a POOL-ACCT SET line (the wrapper's own) 10 s before t0 and a process that started 1 s before that line.
  iso_z()     { env -u TZ "$PY3" -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(sys.argv[1]))))' "$1"; }
  lstart_of() { env -u TZ "$PY3" -c 'import sys,time; print(time.strftime("%a %b %e %H:%M:%S %Y", time.localtime(int(sys.argv[1]))))' "$1"; }
  set_line()  { printf '%s pid=%s agent=%s wrapper POOL-ACCT SET item=%s\n' "$(iso_z "$1")" "$2" "$3" "$SVC" >> "$LOG"; }   # set_line <epoch> <pid> <agent as logged>
  pane_add() { # pane_add <agent as the wrapper logged it> <screen> [launched: s from t0, default -10] [claude's ps start: s from that line, default -1; or 'gone']
    # tmux pane %N whose shell (pid 5000+N) runs the claude (pid 7000+N). PANE_DEAD=1 / PANE_NOTMUX=1 in front: a dead pane / a claude in no pane.
    local agent="$1" screen="$2" off="${3:--10}" psd="${4:--1}"
    PANE_N=$((PANE_N + 1))
    local n=$PANE_N pp=$((5000 + PANE_N)) cp=$((7000 + PANE_N)) at=$((NOW_BASE + ${3:--10}))
    [ -n "${PANE_NOTMUX:-}" ] || echo "%$n $pp ${PANE_DEAD:-0}" >> "$TMUXD/panes.txt"
    printf '%s\n' "$screen" > "$TMUXD/screen.$n"
    set_line "$at" "$cp" "$agent"
    echo "$pp 1 $(lstart_of $((at - 3600)))" >> "$TMUXD/ps.table"
    [ "$psd" = gone ] || echo "$cp $pp $(lstart_of $((at + psd)))" >> "$TMUXD/ps.table"
    PANE_LAST="%$n"
  }
  fail_a() { set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; NOW_OVERRIDE=$NOW_BASE run_d -- run-once; }   # a is rejected: the run at t0 switches the pool to b
  later()  { local s="$1"; shift; NOW_OVERRIDE=$((NOW_BASE + s)) run_d "$@" -- run-once; }          # later <s> [env assignments...]: a run s seconds after t0
  keys_sent()  { [ -s "$TMUXD/keys.log" ] && wc -l < "$TMUXD/keys.log" | tr -d ' ' || echo 0; }
  keys_to()    { grep -c "^$1 Escape\$" "$TMUXD/keys.log" 2>/dev/null || true; }                  # keys_to <%N>
  addressed()  { grep -Ec -- "-t $1( |\$)" "$TMUXD/calls.log" 2>/dev/null || true; }              # addressed <%N>: tmux calls that named this pane
  tmux_calls() { [ -s "$TMUXD/calls.log" ] && wc -l < "$TMUXD/calls.log" | tr -d ' ' || echo 0; }
  ps_calls()   { [ -s "$TMUXD/ps.calls" ] && wc -l < "$TMUXD/ps.calls" | tr -d ' ' || echo 0; }
  pane_entry() { # pane_entry <%N> <first|tries>  ->  what the state remembers about that pane, or <none>
    "$PY3" -c '
import json, sys
try: p = json.load(open(sys.argv[1])).get("panes") or {}
except Exception: p = {}
v = [e.get(sys.argv[3]) for k, e in p.items() if k.split(":")[0] == sys.argv[2]]
print(v[0] if v else "<none>")' "$STATE" "$1" "$2" 2>/dev/null
  }
  foreign_item() { printf '%s' '{"claudeAiOauth":{"accessToken":"selftest-foreign-credential"}}' | xxd -p | tr -d '\n' > "$D/kc/items/$SVC"; }
  on_b() { [ "$(item_token)" = "$TOKEN_b" ] && [ "$(jget "$STATE" current)" = "b@t.test" ]; }   # the switch to b really happened (else a "no key" is vacuous)

  # B60 the positive control: a pool session on the limit modal, the pool switched under it -> ONE Escape, once claude has had time to re-read the item
  seeded
  [ "$(tmux_calls)" = "0" ] && [ "$(ps_calls)" = "0" ] && ok "B60 an ordinary run (the seed) asks neither tmux nor ps anything" || bad "B60 tmux calls=$(tmux_calls) ps calls=$(ps_calls)"
  pane_add gastown.dog-1 "$SCR_MODAL"; P1=$PANE_LAST
  fail_a; w1=$(writes)
  on_b && ok "B60 precondition: a was rejected and the pool item moved to b" || bad "B60 precondition: current='$(jget "$STATE" current)'"
  [ "$(keys_sent)" = "0" ] && grep -q "waiting 45 s" "$LOG" && ok "B60a the run that SWITCHES presses nothing: claude has not re-read the item yet (it waits 45 s, and says so)" \
    || bad "B60a keys=$(keys_sent) log: $(grep -E 'waiting|UNSTICK' "$LOG" | tail -n 2 | tr '\n' '|')"
  later 30
  [ "$(keys_sent)" = "0" ] && ok "B60b ...nor does the run 30 s later" || bad "B60b keys=$(keys_sent)"
  later 60
  [ "$(keys_to "$P1")" = "1" ] && [ "$(keys_sent)" = "1" ] && ok "B60c 60 s after the switch the pool pane on the limit modal gets exactly ONE Escape" \
    || bad "B60c keys to $P1: $(keys_to "$P1"), total $(keys_sent)  log: $(grep -E 'UNSTICK|WARN|ERROR' "$LOG" | tail -n 3 | tr '\n' '|')"
  grep -q "UNSTICK: Escape sent to pane $P1 (gastown.dog-1)" "$LOG" && ok "B60d the Escape is a line in the log: pane, agent, the credential it was about" || bad "B60d no UNSTICK line: $(tail -n 3 "$LOG" | tr '\n' '|')"
  [ "$(writes)" = "$w1" ] && on_b && ok "B60e the Escape rewrote nothing: the item and the decision are the switch's" || bad "B60e item writes $w1 -> $(writes)"
  later 120
  [ "$(keys_sent)" = "1" ] && [ -z "$(jget "$STATE" panes)" ] && ok "B60f the pane is back on its prompt: no second key, and the sighting is forgotten" || bad "B60f keys=$(keys_sent) panes='$(jget "$STATE" panes)'"
  bad_calls="$(awk '{print $2}' "$TMUXD/calls.log" | sort -u | grep -Ev '^(list-panes|capture-pane|display-message|send-keys)$' | tr '\n' ' ')"
  not_esc="$(awk '$2 == "send-keys"' "$TMUXD/calls.log" | grep -vc ' Escape$' || true)"
  [ -z "$bad_calls" ] && [ "$not_esc" = "0" ] && ok "B60g tmux was only ever asked to list, capture, display-message and send-keys - and the only key is Escape" || bad "B60g other tmux calls: '$bad_calls', send-keys that were not Escape: $not_esc"
  [ "$(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ')" = "gascity " ] && ok "B60h every tmux call goes to the city's server (-L gascity)" || bad "B60h sockets: $(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ')"

  # B60j the socket seam on a pane that IS stuck (the switch run's own calls cleared first), and a socket name that is no name falls back to the city's server
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; fail_a; : > "$TMUXD/calls.log"; later 60 CLAUDE_POOL_TMUX_SOCKET=citytest
  [ "$(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ')" = "citytest " ] && [ "$(keys_sent)" = "1" ] && ok "B60j CLAUDE_POOL_TMUX_SOCKET=citytest: every call (the key too) goes to that server" || bad "B60j sockets: $(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ') keys=$(keys_sent)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; fail_a; : > "$TMUXD/calls.log"; later 60 CLAUDE_POOL_TMUX_SOCKET='../x y'
  [ "$(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ')" = "gascity " ] && [ "$(keys_sent)" = "1" ] && ok "B60k a socket name that is not a name ('../x y') is not used: the city's server answers" || bad "B60k sockets: $(awk '{print $1}' "$TMUXD/calls.log" | sort -u | tr '\n' ' ')"

  # B60l the three real shapes of a pool agent name, as `gc session list` prints them and the wrapper logs them (GC_AGENT), and every role of the list
  seeded
  names=(gastown.dog-1 wa-worker-1 wa-worker-adhoc-4f91013dd9 ps-worker-2 refino-gate-reviewer-3 gate-reviewer-1 context-check-reviewer-adhoc-ab12 auto-refiner)
  ids=(); for nm in "${names[@]}"; do pane_add "$nm" "$SCR_MODAL"; ids+=("$PANE_LAST"); done
  fail_a; later 60
  miss=""; for i in "${ids[@]}"; do [ "$(keys_to "$i")" = "1" ] || miss="$miss $i"; done
  [ -z "$miss" ] && [ "$(keys_sent)" = "${#names[@]}" ] && ok "B60l gastown.dog-1 | wa-worker-1 | wa-worker-adhoc-<id> and the ps-worker / reviewer / auto-refiner roles: each pane gets exactly one Escape" \
    || bad "B60l no key for:$miss (total $(keys_sent) of ${#names[@]})"

  # B61 NOT a pool session -> not looked at, not pressed. Mayor and the crews share no word with "crew" (oracle-wa, mila-wa ...), so the list is an
  # ALLOW-list: only a name that IS a pool role (optionally "-<slot or adhoc id>") passes. A session with no name is not told apart from Mayor or a crew.
  seeded
  pane_add gastown.dog-1 "$SCR_MODAL"; CTL=$PANE_LAST
  offs=(gastown.mayor mayor oracle-wa mila-wa thies-wa gastown.witness gastown.deacon control-dispatcher "?" "" gastown.dogs-1 gastown.dogfood wa-worker1 crew-wa-worker-1 "gastown.dog-1;rm" "wa-worker-1/../mayor")
  oids=(); for nm in "${offs[@]}"; do pane_add "$nm" "$SCR_MODAL"; oids+=("$PANE_LAST"); done
  fail_a; later 60
  on_b && [ "$(keys_to "$CTL")" = "1" ] && [ "$(keys_sent)" = "1" ] && ok "B61 Mayor, crews, witnesses, a nameless session ('?' and empty) and look-alikes sit on the modal beside a pool pane: only the pool pane gets its key" \
    || bad "B61 keys=$(keys_sent) to the control: $(keys_to "$CTL")  log: $(grep -E 'UNSTICK' "$LOG" | tail -n 3 | tr '\n' '|')"
  touched=""; for i in "${oids[@]}"; do [ "$(addressed "$i")" = "0" ] || touched="$touched $i"; done
  [ -z "$touched" ] && ok "B61b ...and tmux was never even asked about them (not captured, not addressed)" || bad "B61b tmux was asked about:$touched"
  later 200
  grep -Eq "pane scan: 16 live process\(es\) on the pool item with an agent name that is no pool role" "$LOG" \
    && ok "B61c a live process on the pool item whose name is no pool role is SAID (on a due minute), so a new pool role missing from the list is a visible gap" \
    || bad "B61c no off-list line: $(grep 'pane scan' "$LOG" | tail -n 2 | cut -c1-200 | tr '\n' '|')"

  # B62 can't tell != no. Each world has a pane that was seen on the modal of the replaced credential (first sighting = t0) and has not been pressed
  # yet; a run that cannot LOOK presses nothing and must not forget that sighting - a forgotten sighting that is seen again after the window
  # (t0 + 90 s) is read as the NEW account's own limit, and never pressed. The run that can look again presses, once.
  kept_world() { seeded; pane_add gastown.dog-1 "$SCR_MODAL"; KP=$PANE_LAST; fail_a; }
  blind_ok() { # blind_ok <label> <what could not be done>
    local first; first="$(pane_entry "$KP" first)"
    [ "$(keys_sent)" = "0" ] && [ "${first%.0}" = "$NOW_BASE" ] && ok "$1 $2 -> no key, and the first sighting is kept: can't tell is not 'gone'" || bad "$1 $2: keys=$(keys_sent) first='$first'"
  }
  recovered() { [ "$(keys_to "$KP")" = "1" ] && [ "$(keys_sent)" = "1" ] && ok "$1 ...and the next run that can look presses once (the sighting was kept)" || bad "$1 after recovery keys to $KP: $(keys_to "$KP"), total $(keys_sent)"; }

  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; U1=$PANE_LAST; pane_add wa-worker-1 "$SCR_MODAL"; U2=$PANE_LAST
  fail_a; rm -f "$TMUXD/screen.${U2#%}"; later 20
  f2="$(pane_entry "$U2" first)"
  [ "$(keys_sent)" = "0" ] && [ "${f2%.0}" = "$NOW_BASE" ] && grep -q "could not be read this run" "$LOG" \
    && ok "B62a a pool pane whose screen cannot be read: no key, a line in the log, and its sighting is kept" || bad "B62a keys=$(keys_sent) first='$f2'"
  printf '%s\n' "$SCR_MODAL" > "$TMUXD/screen.${U2#%}"; later 100
  [ "$(keys_to "$U1")" = "1" ] && [ "$(keys_to "$U2")" = "1" ] && ok "B62b ...and once it can be read, both panes get their key (the unreadable one on its kept sighting)" || bad "B62b keys: $U1=$(keys_to "$U1") $U2=$(keys_to "$U2")"

  kept_world; touch "$TMUXD/down"; later 20
  blind_ok B62c "tmux has no server"; grep -q "tmux list-panes failed (exit=1)" "$LOG" && ok "B62c ...and the log says so" || bad "B62c no 'tmux list-panes failed' line: $(grep -E 'WARN|ERROR' "$LOG" | tail -n 2 | cut -c1-160 | tr '\n' '|')"; rm -f "$TMUXD/down"; later 100; recovered B62c
  kept_world; later 20 CLAUDE_POOL_TMUX="$TMUXD/no-such-tmux"
  blind_ok B62d "no tmux binary"; grep -q "tmux could not be run" "$LOG" && ok "B62d ...and the log says so" || bad "B62d no 'tmux could not be run' line"; later 100; recovered B62d
  kept_world; touch "$TMUXD/ps-broken"; later 20
  blind_ok B62e "ps fails"; grep -q "ps unreadable" "$LOG" && ok "B62e ...and the log says so" || bad "B62e no 'ps unreadable' line"; rm -f "$TMUXD/ps-broken"
  later 40 CLAUDE_POOL_PS="$TMUXD/no-such-ps"; blind_ok B62f "no ps binary"; later 100; recovered B62f
  kept_world; mv "$LOG" "$LOG.keep"; mkdir "$LOG"; later 20
  blind_ok B62g "the wrapper's log cannot be read (a directory is in its place; this works as root too)"
  grep -q "wrapper's log could not be read" "$D/out.txt" && ok "B62g ...and the run says so (on stderr: the log itself is the thing that is broken)" || bad "B62g out: $(head -c 300 "$D/out.txt")"
  rmdir "$LOG"; mv "$LOG.keep" "$LOG"; later 100; recovered B62g

  # B62h what is on the screen / what is provable. Beside a control pane on the modal: screens that are not the limit modal (each pane IS read -
  # its tmux calls prove it, so the "no key" is a decision and not a pane that was never reached) and panes whose claude cannot be proven.
  seeded
  pane_add gastown.dog-1 "$SCR_MODAL"; CT=$PANE_LAST
  pane_add wa-worker-1 "$SCR_QUOTED"; L1=$PANE_LAST       # an agent that QUOTES the modal (this very bead does): the prompt box is under the quote
  pane_add wa-worker-2 "$SCR_PROMPT"; L2=$PANE_LAST
  pane_add wa-worker-3 "$SCR_WORKING"; L3=$PANE_LAST
  pane_add ps-worker-1 "$SCR_PERMISSION"; L4=$PANE_LAST    # a permission dialog has the same footer
  pane_add ps-worker-2 "$SCR_OTHERMODAL"; L5=$PANE_LAST    # another dialog that asks the same question
  pane_add auto-refiner-1 ""; L6=$PANE_LAST                # an empty screen
  PANE_DEAD=1 pane_add wa-worker-4 "$SCR_MODAL"; N1=$PANE_LAST            # a dead pane
  pane_add wa-worker-5 "$SCR_MODAL" -10 gone; N2=$PANE_LAST               # the SET line is there, the process is gone
  pane_add wa-worker-6 "$SCR_MODAL" -10 30; N3=$PANE_LAST                 # the pid was recycled: this process started AFTER the line
  pane_add wa-worker-7 "$SCR_MODAL" -10 -400; N4=$PANE_LAST               # ...or long BEFORE it, so it cannot be the wrapper that exec'd into claude then
  PANE_NOTMUX=1 pane_add wa-worker-8 "$SCR_MODAL"; N5=$PANE_LAST          # alive, in no tmux pane
  fail_a; later 60
  on_b && [ "$(keys_to "$CT")" = "1" ] && [ "$(keys_sent)" = "1" ] && ok "B62h next to a pool pane on the modal: quoted modal, prompt, working, permission dialog, another dialog, empty screen, dead pane, process gone/recycled/too old, no pane - one key, to the control" \
    || bad "B62h keys=$(keys_sent), to the control $(keys_to "$CT")  log: $(grep -E 'UNSTICK' "$LOG" | tail -n 3 | tr '\n' '|')"
  unread=""; for i in "$L1" "$L2" "$L3" "$L4" "$L5" "$L6"; do [ "$(addressed "$i")" -ge 1 ] || unread="$unread $i"; done
  never=""; for i in "$N1" "$N2" "$N3" "$N4" "$N5"; do [ "$(addressed "$i")" = "0" ] || never="$never $i"; done
  [ -z "$unread" ] && [ -z "$never" ] && ok "B62i the screens were read (and judged), the unprovable panes were never touched" || bad "B62i not read:$unread  touched though unprovable:$never"

  # B63 no switch in this cycle -> no key (and tmux is not even asked)
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST
  later 700
  [ "$(keys_sent)" = "0" ] && [ "$(tmux_calls)" = "0" ] && [ "$(ps_calls)" = "0" ] && ok "B63a a pool pane on the modal, but the last switch was 700 s ago (cycle = 600 s): no key, and neither tmux nor ps was asked" \
    || bad "B63a keys=$(keys_sent) tmux calls=$(tmux_calls) ps calls=$(ps_calls)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a
  [ "$(pane_entry "$P" first)" != "<none>" ] && later 700 && [ "$(pane_entry "$P" first)" = "<none>" ] && ok "B63b a sighting does not outlive the cycle: after it, nothing is remembered about the pane" || bad "B63b first=$(pane_entry "$P" first)"

  seeded; pane_add gastown.dog-1 "$SCR_PROMPT"; P=$PANE_LAST; pane_add wa-worker-1 "$SCR_MODAL"; Q=$PANE_LAST
  fail_a; printf '%s\n' "$SCR_MODAL" > "$TMUXD/screen.${P#%}"; later 100; later 160
  f="$(pane_entry "$P" first)"
  [ "$(keys_to "$Q")" = "1" ] && [ "$(keys_to "$P")" = "0" ] && [ "${f%.0}" = "$((NOW_BASE + 100))" ] \
    && ok "B63c a modal FIRST seen 100 s after the switch (window 90 s) is the new account's own limit: not pressed (the control, seen at the switch, was)" || bad "B63c keys: control $(keys_to "$Q"), late pane $(keys_to "$P"), its first='$f'"
  grep -q "not about the replaced credential" "$LOG" && ok "B63c2 ...and the log SAYS the late modal was judged not about the replaced credential (a late modal and a blind daemon no longer read the same: silence)" \
    || bad "B63c2 no 'not about the replaced credential' line: $(grep -E 'INFO|WARN' "$LOG" | tail -n 3 | cut -c1-200 | tr '\n' '|')"

  seeded; pane_add wa-worker-1 "$SCR_MODAL"; Q=$PANE_LAST
  fail_a; pane_add gastown.dog-1 "$SCR_MODAL" 20; P=$PANE_LAST     # started 20 s AFTER the rewrite: it never had the replaced credential
  later 60; later 150
  [ "$(keys_to "$Q")" = "1" ] && [ "$(keys_to "$P")" = "0" ] && [ "$(addressed "$P")" -ge 1 ] \
    && ok "B63d a session launched after the rewrite is on the modal of its OWN credential: read, not pressed (the one launched before was)" || bad "B63d keys: control $(keys_to "$Q"), late launch $(keys_to "$P"), addressed $(addressed "$P")"
  grep -q "not about the replaced credential" "$LOG" && ok "B63d2 ...and the log says so for the session launched after the rewrite too" || bad "B63d2 no 'not about the replaced credential' line"

  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; foreign_item; later 700
  on_b; [ "$(item_token)" = "$TOKEN_a" ] && grep -q "rewriting" "$LOG" && [ "$(keys_sent)" = "0" ] && [ "$(tmux_calls)" = "0" ] \
    && ok "B63e a HEAL rewrites the item but is not a switch: with the last switch long ago there is no scan and no key" || bad "B63e item=$(item_token | cut -c1-24) keys=$(keys_sent) tmux calls=$(tmux_calls)"

  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; later 30; foreign_item; later 60
  [ "$(keys_sent)" = "0" ] && grep -q "rewritten 0 s ago" "$LOG" && ok "B63f the item healed THIS run restarts the wait (60 s after the switch, but 0 s after the heal): no key" || bad "B63f keys=$(keys_sent) log: $(grep -E 'waiting|rewriting' "$LOG" | tail -n 2 | tr '\n' '|')"
  later 110
  [ "$(keys_to "$P")" = "1" ] && ok "B63g ...and the next run presses" || bad "B63g keys=$(keys_sent)"

  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST
  junk_bad=""
  for junk in '"soon"' '1999099999' 'True' 'None' '0' '-5' '[1]' 'float("nan")'; do
    edit_state "st['item_at'] = $junk"; later 60
    { [ "$(keys_sent)" = "0" ] && [ "$(tmux_calls)" = "0" ] && [ -z "$(jget "$STATE" item_at)" ]; } || junk_bad="$junk_bad $junk(keys=$(keys_sent),tmux=$(tmux_calls),item_at='$(jget "$STATE" item_at)')"
  done
  edit_state "st.pop('item_at', None)"; later 60
  { [ "$(keys_sent)" = "0" ] && [ "$(tmux_calls)" = "0" ]; } || junk_bad="$junk_bad absent"
  [ -z "$junk_bad" ] && ok "B63h a state whose item_at is junk, in the future or absent (a state from before this existed) has no switch to point to: no scan, no key, and the junk is dropped" || bad "B63h:$junk_bad"
  edit_state "st['item_at'] = $NOW_BASE"; later 60
  [ "$(keys_to "$P")" = "1" ] && ok "B63i ...and with a real item_at the same world presses (so the cases above were not vacuous)" || bad "B63i keys=$(keys_sent)"

  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST
  touch "$D/kc/refuse-writes"; set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; later 3600
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ -n "$(jex a@t.test reset_epoch)" ] && [ "$(keys_sent)" = "0" ] && [ "$(tmux_calls)" = "0" ] \
    && ok "B63j a switch that FAILED (the Keychain refused the write) is not a switch: the pool stays on a, no scan, no key" || bad "B63j current='$(jget "$STATE" current)' keys=$(keys_sent) tmux calls=$(tmux_calls)"

  # B64 stale_modal: is this modal about a credential that was REPLACED? (in-process: the exact edges)
  got="$(env -i GC_CITY_PATH="$D/city" CLAUDE_POOL_TMUX="$BB/tmux" CLAUDE_POOL_PS="$BB/pspool" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
AT = 1999000000
def stale(st, launched, first): return m.stale_modal(st, m.PanePeek("%1", 11, 21, "gastown.dog-1", True, launched), {"first": first, "tries": 0})
cases = [
    ({"item_at": AT}, AT - 10, AT, True, "launched before, seen at the rewrite"),
    ({"item_at": AT}, AT, AT, True, "launched in the very second of the rewrite"),
    ({"item_at": AT}, AT + 1, AT, False, "launched 1 s after the rewrite"),
    ({"item_at": AT}, AT - 10, AT + 90, True, "first seen 90 s after: the edge of the window"),
    ({"item_at": AT}, AT - 10, AT + 91, False, "first seen 91 s after"),
    ({}, AT - 10, AT, False, "no item_at"),
    ({"item_at": None}, AT - 10, AT, False, "item_at None"),
    ({"item_at": "x"}, AT - 10, AT, False, "item_at a string"),
    ({"item_at": True}, AT - 10, AT, False, "item_at a bool"),
    ({"item_at": float("nan")}, AT - 10, AT, False, "item_at NaN"),
    ({"item_at": 0}, AT - 10, AT, False, "item_at 0"),
]
bad = [why for st, l, f, want, why in cases if stale(st, l, f) is not want]
print("OK" if not bad else "BAD: " + "; ".join(bad))' "$DAEMON" 2>&1 | tail -n 3)"
  [ "$got" = "OK" ] && ok "B64 stale_modal: launched <= the rewrite AND first seen <= 90 s after it; no usable item_at = nothing is stale" || bad "B64 $got"

  # B65 modal_stuck: the limit modal must be the LAST thing on the screen, question above option above the footer
  got="$(env -i GC_CITY_PATH="$D/city" CLAUDE_POOL_TMUX="$BB/tmux" CLAUDE_POOL_PS="$BB/pspool" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
M = "What do you want to do?\n❯ 1. Stop and wait for limit to reset\n  2. Wait here, then continue automatically at Oct 7 at 7pm\n  3. Upgrade your plan\n\nEnter to confirm · Esc to cancel"
cases = [
    (M, True, "the modal"),
    ("some transcript\n" * 40 + M, True, "the modal under a long transcript"),
    (M + "\n\n\n", True, "blank lines after it"),
    (M.replace("\n", "   \n") + "   ", True, "trailing spaces"),
    ("", False, "empty screen"),
    ("Enter to confirm · Esc to cancel", False, "the footer alone"),
    ("What do you want to do?\n1. Stop and wait for limit to reset", False, "no footer"),
    (M + "\n❯ \n────────\n  ? for shortcuts", False, "quoted: the prompt box is under it"),
    (M.replace("Enter to confirm · Esc to cancel", "? for shortcuts"), False, "another footer"),
    (M.replace("Esc to cancel", "Esc to go back"), False, "a footer without Esc to cancel"),
    ("Do you want to proceed?\n❯ 1. Yes\n  2. No\n\nEnter to confirm · Esc to cancel", False, "a permission dialog"),
    ("What do you want to do?\n❯ 1. Run it\n  2. Skip it\n\nEnter to confirm · Esc to cancel", False, "another dialog with the same question"),
    ("❯ 1. Stop and wait for limit to reset\nWhat do you want to do?\n  2. Wait here\nEnter to confirm · Esc to cancel", False, "option above the question"),
    ("What do you want to do?\n" + "x\n" * 12 + "❯ 1. Stop and wait for limit to reset\nEnter to confirm · Esc to cancel", False, "question far above the option"),
]
bad = [why for text, want, why in cases if m.modal_stuck(text) is not want]
print("OK" if not bad else "BAD: " + "; ".join(bad))' "$DAEMON" 2>&1 | tail -n 3)"
  [ "$got" = "OK" ] && ok "B65 modal_stuck: only the limit modal as the last thing on screen (a quote of it, a permission dialog, another dialog, a bare footer are not)" || bad "B65 $got"

  # B66 sanitize_state for the bookkeeping this adds: junk is dropped, and junk in `tries` reads as 'already tried' - never as a fresh Escape
  got="$(env -i GC_CITY_PATH="$D/city" CLAUDE_POOL_TMUX="$BB/tmux" CLAUDE_POOL_PS="$BB/pspool" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
T = 1999000100.0
def san(st): m.sanitize_state(st, T); return st
bad = []
def chk(cond, why):
    if not cond: bad.append(why)
chk("panes" not in san({"panes": []}), "panes a list")
chk("panes" not in san({"panes": "x"}), "panes a string")
for label, e in [("a string", "x"), ("first a string", {"first": "x", "tries": 0}), ("first in the future", {"first": T + 99999, "tries": 0}),
                 ("first a bool", {"first": True, "tries": 0}), ("first None", {"first": None, "tries": 0}), ("no first", {"tries": 0})]:
    chk(san({"panes": {"%1:2": e}})["panes"] == {}, "entry dropped: " + label)
for label, tr in [("a string", "0"), ("a bool", True), ("negative", -1), ("a float", 2.0), ("None", None)]:
    chk(san({"panes": {"%1:2": {"first": 1999000000, "tries": tr}}})["panes"]["%1:2"]["tries"] == m.MAX_ESC_TRIES, "tries " + label + " reads as all spent")
e = san({"panes": {"%1:2": {"first": 1999000000}}})["panes"]["%1:2"]
chk(e["tries"] == m.MAX_ESC_TRIES, "tries missing reads as all spent")
for tr in (0, 1, 2):
    chk(san({"panes": {"%1:2": {"first": 1999000000, "tries": tr}}})["panes"]["%1:2"]["tries"] == tr, "tries %d kept" % tr)
for label, v, kept in [("a string", "soon", False), ("in the future", T + 99999, False), ("None", None, False), ("a bool", True, False),
                       ("slightly ahead (clock skew)", T + 10, True), ("a real past time", 1999000000, True)]:
    chk(("item_at" in san({"item_at": v})) is kept, "item_at " + label)
print("OK" if not bad else "BAD: " + "; ".join(bad))' "$DAEMON" 2>&1 | tail -n 3)"
  [ "$got" = "OK" ] && ok "B66 sanitize_state: junk panes/item_at are dropped; junk or missing tries counts as spent (never a fresh Escape)" || bad "B66 $got"

  # B64b the fences stand on their own, not only behind each other: a nameless / non-pool pane that reaches unstick() or scan_panes() anyway is not pressed
  got="$(env -i GC_CITY_PATH="$D/city" CLAUDE_POOL_TMUX="$BB/tmux" CLAUDE_POOL_PS="$BB/pspool" "$PY3" -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
T = 1999000100.0
bad = []
pressed = []
m.send_escape = lambda p: (pressed.append(p.agent), True)[1]
m.read_item_token = lambda user: ("ok", "tok")
m.ITEM_WRITTEN_AT = None
peeks = [m.PanePeek("%%%d" % i, 10 + i, 20 + i, a, True, T - 100) for i, a in enumerate(["?", "gastown.mayor", "oracle-wa", "", "wa-worker-1"], 1)]
m.safe_scan = lambda: m.Scan(True, peeks)
st = {"current": "b@t.test", "fingerprint": m.fingerprint("tok"), "item_at": T - 100}
m.unstick(st, "athos", T)                    # first sighting recorded (waited 100 s, window ok) ...
st["panes"] = {p.key: {"first": T - 100, "tries": 0} for p in peeks}
m.unstick(st, "athos", T)
if pressed != ["wa-worker-1"]: bad.append("unstick pressed %r" % (pressed,))
# scan_panes: launches whose agent is no pool role never get as far as a tmux call
m.pool_launches = lambda off=None: {7001: (T - 10, "?"), 7002: (T - 10, "gastown.mayor"), 7003: (T - 10, "")}
m.process_table = lambda: ({7001: (1, T - 11), 7002: (1, T - 11), 7003: (1, T - 11)}, 0)
def boom(args): raise AssertionError("tmux was asked: %r" % (args,))
m.tmux = boom
try:
    s = m.scan_panes()
    if not (s.ok and s.panes == []): bad.append("scan_panes returned panes for non-pool launches")
except AssertionError as e: bad.append(str(e))
print("OK" if not bad else "BAD: " + "; ".join(bad))' "$DAEMON" 2>&1 | tail -n 3)"
  [ "$got" = "OK" ] && ok "B64b unstick() and scan_panes() each refuse a nameless / non-pool pane by themselves (the control in the same scan is pressed)" || bad "B64b $got"

  # B67 junk in `tries` is never a fresh Escape; a real count is counted
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a
  edit_state 'k = list(st["panes"])[0]; st["panes"][k]["tries"] = "0"'; later 60
  [ "$(keys_sent)" = "0" ] && [ "$(pane_entry "$P" tries)" = "3" ] && ok "B67 tries='0' (a string) in the state reads as 'all tries spent': no key" || bad "B67 keys=$(keys_sent) tries=$(pane_entry "$P" tries)"
  grep -q "with all 3 tries spent" "$LOG" && ok "B67a ...and the log says the pane is still on the modal with all its 3 tries spent (no silent give-up; 'tries', not 'Escapes': junk in the state reads as spent with none sent)" || bad "B67a no 'with all 3 tries spent' line: $(grep -E 'INFO|WARN' "$LOG" | tail -n 3 | cut -c1-200 | tr '\n' '|')"
  edit_state 'k = list(st["panes"])[0]; st["panes"][k]["tries"] = 2'; later 120
  [ "$(keys_to "$P")" = "1" ] && [ "$(pane_entry "$P" tries)" = "3" ] && ok "B67b tries=2 -> one more Escape, and it is counted before it is sent" || bad "B67b keys=$(keys_sent) tries=$(pane_entry "$P" tries)"

  # B68 the kill switches: the daemon still decides and switches, and still looks (the sighting is kept, no try is spent), but presses nothing
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; later 60 GC_POOL_UNSTICK=0
  on_b && [ "$(keys_sent)" = "0" ] && [ "$(pane_entry "$P" tries)" = "0" ] && grep -q "unstick disabled by GC_POOL_UNSTICK=0 - no key sent" "$LOG" \
    && ok "B68 GC_POOL_UNSTICK=0 -> the switch stands, no key, no try spent, and the log says why" || bad "B68 keys=$(keys_sent) tries=$(pane_entry "$P" tries) log: $(grep disabled "$LOG" | tail -n 1)"
  later 120; [ "$(keys_to "$P")" = "1" ] && ok "B68b ...and with the switch off the next run presses (the pane was not forgotten)" || bad "B68b keys=$(keys_sent)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; touch "$D/city/.gc/no-pool-unstick"; later 60
  on_b && [ "$(keys_sent)" = "0" ] && [ "$(pane_entry "$P" tries)" = "0" ] && grep -q "unstick disabled by .*no-pool-unstick - no key sent" "$LOG" \
    && ok "B68c <city>/.gc/no-pool-unstick -> no key, no try spent, and the log names the file" || bad "B68c keys=$(keys_sent) tries=$(pane_entry "$P" tries)"
  rm -f "$D/city/.gc/no-pool-unstick"; later 120; [ "$(keys_to "$P")" = "1" ] && ok "B68d ...and removing the file lets the next run press" || bad "B68d keys=$(keys_sent)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; later 60 GC_POOL_ACCOUNT=0
  [ "$(keys_sent)" = "0" ] && ok "B68e GC_POOL_ACCOUNT=0 (the daemon's own kill switch) -> nothing at all, no key either" || bad "B68e keys=$(keys_sent)"

  # B69 the limits: an Escape that does not take is not repeated for ever, and one run never sends a burst
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; touch "$TMUXD/esc-ignored"; fail_a
  for s in 60 120 180 240 300; do later "$s"; done
  [ "$(keys_to "$P")" = "3" ] && [ "$(pane_entry "$P" tries)" = "3" ] && ok "B69 an Escape that does not take is tried 3 times in all, then left alone" || bad "B69 keys=$(keys_sent) tries=$(pane_entry "$P" tries)"
  seeded; for i in $(seq 1 25); do pane_add wa-worker-$i "$SCR_MODAL" > /dev/null; done
  fail_a; later 60
  [ "$(keys_sent)" = "20" ] && grep -q "20 Escapes sent this run" "$LOG" && ok "B69b 25 panes on the modal: 20 Escapes in one run, and the log says the rest wait" || bad "B69b keys=$(keys_sent)"
  later 120
  [ "$(keys_sent)" = "25" ] && [ -z "$(sort "$TMUXD/keys.log" | uniq -d)" ] && ok "B69c ...the next run presses the other 5, and no pane got two" || bad "B69c keys=$(keys_sent) twice: $(sort "$TMUXD/keys.log" | uniq -d | tr '\n' ' ')"

  # B70 the key is the last thing checked, right before it is sent: the pane may have changed since the scan
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; C0=$PANE_LAST; pane_add wa-worker-1 "$SCR_MODAL"; R=$PANE_LAST; pane_add wa-worker-2 "$SCR_MODAL"; S=$PANE_LAST
  printf '%s\n' "$SCR_PROMPT" > "$TMUXD/screen2.${R#%}"     # the modal is gone by the time the key would be sent
  echo 9999 > "$TMUXD/pid2.${S#%}"                          # ...and another process owns this pane now
  fail_a; later 60
  [ "$(keys_to "$C0")" = "1" ] && [ "$(keys_sent)" = "1" ] && grep -q "no longer shows the limit modal - nothing sent" "$LOG" && grep -q "is not the process it was a moment ago - nothing sent" "$LOG" \
    && ok "B70 a pane whose modal went away, and one that another process took over, between the scan and the key: nothing sent to them" || bad "B70 keys=$(keys_sent) log: $(grep -E 'nothing sent' "$LOG" | tail -n 2 | tr '\n' '|')"
  [ "$(pane_entry "$R" tries)" = "1" ] && ok "B70b ...and the attempt is counted (before it is made)" || bad "B70b tries=$(pane_entry "$R" tries)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; touch "$TMUXD/send-fails"; fail_a; later 60
  [ "$(keys_sent)" = "0" ] && [ "$(pane_entry "$P" tries)" = "1" ] && grep -q "tmux send-keys failed (exit=1)" "$LOG" && ok "B70c send-keys fails -> no key, a WARN, the try is spent" || bad "B70c keys=$(keys_sent) tries=$(pane_entry "$P" tries)"
  rm -f "$TMUXD/send-fails"; later 120
  [ "$(keys_to "$P")" = "1" ] && ok "B70d ...and the next run sends it" || bad "B70d keys=$(keys_sent)"

  # B71 an exception inside the Escape never costs the decision: the item moved, the decision is published, and the run says what happened
  cat > "$W/break_unstick.py" <<'EOF'
import importlib.util, os, sys
sp = importlib.util.spec_from_file_location("d", os.environ["REAL_DAEMON"]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
what = os.environ["BREAK"]
def boom(*a, **k): raise RuntimeError("selftest: " + what)
setattr(m, what, boom)
sys.exit(m.main(["x", "run-once"]))
EOF
  REAL_DAEMON_FILE="$DAEMON"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST
  set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; DAEMON="$W/break_unstick.py"; NOW_OVERRIDE=$NOW_BASE run_d REAL_DAEMON="$REAL_DAEMON_FILE" BREAK=unstick -- run-once; DAEMON="$REAL_DAEMON_FILE"
  on_b && [ "$(jget "$STATE" fingerprint)" = "$(fp_of "$TOKEN_b")" ] && grep -q "unstick failed (RuntimeError)" "$LOG" \
    && ok "B71 unstick() raising in the run that switches: the item is on b, the decision is published (current, fingerprint), and an ERROR says unstick failed" || bad "B71 current='$(jget "$STATE" current)' log: $(tail -n 3 "$LOG" | cut -c1-160 | tr '\n' '|')"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a
  DAEMON="$W/break_unstick.py"; later 60 REAL_DAEMON="$REAL_DAEMON_FILE" BREAK=send_escape; DAEMON="$REAL_DAEMON_FILE"
  on_b && [ "$(keys_sent)" = "0" ] && grep -q "unstick failed (RuntimeError)" "$LOG" && ok "B71b send_escape() raising at the key: no key, the decision stands, the failure is logged" || bad "B71b keys=$(keys_sent) log: $(tail -n 2 "$LOG" | cut -c1-160 | tr '\n' '|')"
  hbe() { "$PY3" -c 'import json,sys; print(json.load(open(sys.argv[1]))["epoch"])' "$D/city/.gc/claude-pool-account.heartbeat" 2>/dev/null || echo "<none>"; }
  [ "$(hbe)" = "$NOW_BASE.0" ] || [ "$(hbe)" = "$NOW_BASE" ] && ok "B71c a run whose unstick failed does NOT stamp the heartbeat (it still holds the clean run before it)" || bad "B71c heartbeat epoch after the failed run: $(hbe), expected $NOW_BASE"
  later 120; [ "$(hbe)" = "$((NOW_BASE + 120)).0" ] || [ "$(hbe)" = "$((NOW_BASE + 120))" ] && ok "B71d ...and the next run that finishes clean stamps it again (so B71c was not a heartbeat that never moves)" || bad "B71d heartbeat epoch after a clean run: $(hbe), expected $((NOW_BASE + 120))"

  # B72 the item must still be the decision's, readable, and the account usable, when the key is sent
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; touch "$D/kc/locked"; later 60
  [ "$(keys_sent)" = "0" ] && grep -q "pool item could not be read - no Escape sent" "$LOG" && ok "B72a a Keychain that cannot be read (locked) -> no key: can't tell what the item holds" || bad "B72a keys=$(keys_sent) log: $(grep -E 'Escape' "$LOG" | tail -n 1)"
  rm -f "$D/kc/locked"; later 120; [ "$(keys_to "$P")" = "1" ] && ok "B72b ...and unlocked, the next run presses" || bad "B72b keys=$(keys_sent)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST; fail_a; foreign_item; touch "$D/kc/refuse-writes"; later 60
  [ "$(keys_sent)" = "0" ] && grep -q "does not hold the credential of the decision - no Escape sent" "$LOG" && ok "B72c the item holds another credential and cannot be put right -> no key" || bad "B72c keys=$(keys_sent) log: $(grep -E 'Escape' "$LOG" | tail -n 1)"
  rm -f "$D/kc/refuse-writes"; later 120
  [ "$(keys_sent)" = "0" ] && ok "B72d ...healed in this run, the item is new again: the wait restarts, still no key" || bad "B72d keys=$(keys_sent)"
  later 180; [ "$(keys_to "$P")" = "1" ] && ok "B72e ...and the run after that presses" || bad "B72e keys=$(keys_sent)"
  seeded; pane_add gastown.dog-1 "$SCR_MODAL"; P=$PANE_LAST
  for e in a@t.test b@t.test c@t.test; do set_srv "$e" 429 "$(hdr_rejected seven_day 2000000000)"; done; later 60
  [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(keys_sent)" = "0" ] && grep -q "a@t.test is registered as exhausted - no Escape into it" "$LOG" \
    && ok "B72f every account rejected (no switch to make, the active one registered exhausted): an Escape would only land on the next 429 -> no key" || bad "B72f keys=$(keys_sent) log: $(grep -E 'exhausted' "$LOG" | tail -n 1 | cut -c1-160)"
  for e in a@t.test b@t.test c@t.test; do set_srv "$e" 200 "$HDR_OK"; done; later 120
  [ "$(keys_to "$P")" = "1" ] && ok "B72g ...and once the account answers again the pane is pressed (non-vacuous)" || bad "B72g keys=$(keys_sent)"

  # ══ B73+ (ga-8hcnvb.2.2) the pool leaves an account at its limit and only there, by a script that starts no claude ═════════════════════
  # Athos 04/10: switch accounts ONLY at 100%, by a SCRIPT, with no claude / LLM in the path. The daemon already does that (failover on a
  # probe the API REJECTS, failback at the stored reset with no probe of the account it returns to); what was missing is a proof that can
  # FAIL. So each property has a scenario, and the scenario is run twice: on the real daemon (it must hold), and on a copy of the daemon
  # with that one property broken on purpose (it must NOT hold - B78). A scenario that passes on the broken copy proves nothing, and one
  # whose broken copy does not even run its world (`world:` in WHY) is reported as vacuous, not as caught.
  # Athos 23/11 (ga-1yzovub) added ONE move the 04/10 rule did not have, and it is the only one besides the failback that leaves an account
  # that answers: to an account the order of use ranks AHEAD of it that is not registered exhausted, has a good usage reading and answers a
  # probe now (B79). "No claude, no usage endpoint, a script only" is unchanged and is still what B74 / B75 prove.
  REAL_D="$DAEMON"; REAL_SUM="$(shasum -a 256 < "$REAL_D" 2>/dev/null | cut -d' ' -f1)"      # B78z compares against this: empty = could not read it = the check fails
  n_reqs()      { [ -s "$D/probes.log.reqs" ] && wc -l < "$D/probes.log.reqs" | tr -d ' ' || echo 0; }
  n_served()     { awk '$3 >= 200 && $3 < 300' "$D/probes.log.reqs" 2>/dev/null | wc -l | tr -d ' '; }      # answered with a 2xx: the calls that cost something
  n_not_probe()  { awk '!($1 == "POST" && $2 == "/v1/messages")' "$D/probes.log.reqs" 2>/dev/null | wc -l | tr -d ' '; }
  claude_calls() { [ -s "$D/kc/claude.calls" ] && wc -l < "$D/kc/claude.calls" | tr -d ' ' || echo 0; }
  hdr_use() { # hdr_use <status of the call> <5h utilization> <7d utilization>: the headers of a call that was SERVED, with the use the API reports
    printf '{"anthropic-ratelimit-unified-status":"%s","anthropic-ratelimit-unified-5h-status":"%s","anthropic-ratelimit-unified-7d-status":"%s","anthropic-ratelimit-unified-5h-utilization":"%s","anthropic-ratelimit-unified-7d-utilization":"%s","anthropic-ratelimit-unified-5h-reset":"1900000000","anthropic-ratelimit-unified-7d-reset":"1900500000","anthropic-ratelimit-unified-representative-claim":"seven_day"}' "$1" "$1" "$1" "$2" "$3"
  }
  store_use() { # store_use <a's weekly %> <a's session %>: the default usage store with a at that use and b, c at 0 (the store is what ORDERS accounts)
    "$PY3" - "$D/usage.json" "$1" "$2" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for a in d["accounts"]:
    on = a["email"] == "a@t.test"
    a["weekly_all"]["percent"] = float(sys.argv[2]) if on else 0
    a["session"]["percent"] = float(sys.argv[3]) if on else 0
json.dump(d, open(sys.argv[1], "w"))
EOF
  }
  world_ok() { [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ]; }   # the seed worked: a copy that cannot even seed has "caught" nothing
  WHY=""
  still_a() { # still_a <label> <item writes before the runs>: adds to WHY whatever moved, was registered, was probed, or was started
    local why=""
    { [ "$(item_token)" = "$TOKEN_a" ] && [ "$(jget "$STATE" current)" = "a@t.test" ]; } || why="$why left a (current='$(jget "$STATE" current)');"
    [ "$(writes)" = "$2" ] || why="$why item written $2 -> $(writes);"
    case "$(jget "$STATE" exhausted)" in ""|"{}") ;; *) why="$why registered an account as exhausted;" ;; esac
    { [ "$(probes_of b@t.test)" = "0" ] && [ "$(probes_of c@t.test)" = "0" ]; } || why="$why probed a candidate (b=$(probes_of b@t.test) c=$(probes_of c@t.test));"
    [ "$(claude_calls)" = "0" ] || why="$why started claude;"
    [ -z "$why" ] || WHY="$WHY [$1:$why]"
  }

  # (c) NO switch before the limit is hit on what the API's HEADERS say. A utilization (95%, 99%, 100% without `rejected`) or a "warning" status never
  # sends the pool away from an account that ANSWERS; what does is the API saying "rejected" (a 429, or a rejected status in the unified headers).
  # Since ga-1yzovub (Athos 23/11) the usage store's RANKING moves the pool too - to an account the order puts AHEAD of the one in use that answers a
  # probe now - but only through the evidence B79 pins (not registered exhausted, a good reading of that account, a probe that answers). So this
  # scenario's worlds are the ones where nothing is ahead of a: the order cannot move the pool, and neither can a header.
  scn_no_early_switch() {
    local spec label st u5 u7 uw us w0
    for spec in "use-50|allowed|0.50|0.50" "warning-95|allowed_warning|0.95|0.60" "warning-99|allowed_warning|0.60|0.99" "use-100-but-not-rejected|allowed|1.0|1.0"; do
      IFS='|' read -r label st u5 u7 <<< "$spec"
      seeded; world_ok || { WHY="world: the seed failed"; return; }
      w0=$(writes); set_srv a@t.test 200 "$(hdr_use "$st" "$u5" "$u7")"
      run_d -- run-once; run_d -- run-once; run_d -- run-once
      still_a "$label" "$w0"
    done
    # The store at 99% still ranks a FIRST (only 100% on a window ranks an account last), so nothing is ahead of a and nothing moves. The three
    # worlds in which the store ranks a LAST while the API answers it are no longer in this list (ga-1yzovub): there an account ranked ahead that
    # answers a probe now takes the pool, and they expect exactly that (scn_prefer_store, B79b).
    for spec in "store-99|99|99"; do
      IFS='|' read -r label uw us <<< "$spec"
      seeded; world_ok || { WHY="world: the seed failed"; return; }
      w0=$(writes); store_use "$uw" "$us"
      run_d -- run-once; run_d -- run-once; run_d -- run-once
      still_a "$label" "$w0"
    done
  }
  WHY=""; scn_no_early_switch
  [ -z "$WHY" ] && ok "B73 no switch before the limit on what the API's HEADERS say: a answers 200 at 50% / warning at 95% and 99% / 100% but not rejected, and the usage store has a at 99% (still ranked first) - 3 runs each: stays on a, no item write, nothing registered, no candidate probed, no claude" \
    || bad "B73 the pool moved (or probed, or started claude) with nothing rejected and nothing ranked ahead of a:$WHY"
  # B73b the control: the same worlds CAN switch - the API rejecting is what does it (else B73 is a world in which nothing ever moves)
  seeded; world_ok && set_srv a@t.test 200 "$(hdr_use allowed_warning 0.99 0.99)" && run_d -- run-once && [ "$(jget "$STATE" current)" = "a@t.test" ] \
    && set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)" && run_d -- run-once && on_b \
    && ok "B73b control: the same world, a warning at 99% changed nothing and the next run - the API REJECTING a - moved the pool to b" || bad "B73b the control world did not switch on a rejection: current='$(jget "$STATE" current)'"

  # (b) the switch path starts no claude. Seed, failover, the Escape for a pane on the limit modal, and failback, all with a `claude` on the
  # daemon's PATH that writes down that it was started.
  scn_no_claude() {
    local P
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    pane_add gastown.dog-1 "$SCR_MODAL" > /dev/null; P=$PANE_LAST
    fail_a; on_b || { WHY="world: the failover did not happen"; return; }
    later 60
    [ "$(keys_to "$P")" = "1" ] || { WHY="world: the Escape was not exercised"; return; }
    later 120
    NOW_OVERRIDE=2000000100 run_d -- run-once
    [ "$(item_token)" = "$TOKEN_a" ] || { WHY="world: the failback did not happen"; return; }
    [ "$(claude_calls)" = "0" ] || WHY="$WHY [claude was started $(claude_calls) time(s): $(head -n 1 "$D/kc/claude.calls")];"
  }
  new_d; env -i PATH="$BB:/usr/bin:/bin" FAKE_KC="$D/kc" claude --version > /dev/null 2>&1
  [ "$(claude_calls)" = "1" ] && ok "B74 control: the \`claude\` on the daemon's PATH writes down that it was started (the instrument sees)" || bad "B74 the claude shim did not record a start: calls=$(claude_calls)"
  WHY=""; scn_no_claude
  [ -z "$WHY" ] && ok "B74b seed, failover, the Escape into a stuck pane and failback: 3 SWITCH lines, one Escape, and claude never started" || bad "B74b$WHY"
  [ "$(grep -c ' SWITCH ' "$LOG")" = "3" ] && ok "B74c ...and the log shows the three switches that B74b ran through (seed, failover, failback), so its silence is not a run that did nothing" || bad "B74c SWITCH lines: $(grep -c ' SWITCH ' "$LOG")"

  # (d) what the switch path asks of the API: only the 1-token probe; a failback asks nothing of the account it returns to
  scn_requests() {
    local r0 s0 pa0
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    r0=$(n_reqs); run_d -- run-once
    [ "$(( $(n_reqs) - r0 ))" = "1" ] || WHY="$WHY [a steady run made $(( $(n_reqs) - r0 )) requests, want 1];"
    set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"
    r0=$(n_reqs); s0=$(n_served); run_d -- run-once
    [ "$(jget "$STATE" current)" = "b@t.test" ] || { WHY="world: the failover did not happen"; return; }
    { [ "$(( $(n_reqs) - r0 ))" = "2" ] && [ "$(( $(n_served) - s0 ))" = "1" ]; } || WHY="$WHY [the failover made $(( $(n_reqs) - r0 )) requests, $(( $(n_served) - s0 )) answered; want 2 and 1 (a refused, b answered)];"
    pa0=$(probes_of a@t.test); r0=$(n_reqs)
    NOW_OVERRIDE=2000000100 run_d -- run-once
    [ "$(jget "$STATE" current)" = "a@t.test" ] || { WHY="world: the failback did not happen"; return; }
    [ "$(probes_of a@t.test)" = "$pa0" ] || WHY="$WHY [the failback probed the account it returns to];"
    [ "$(( $(n_reqs) - r0 ))" = "1" ] || WHY="$WHY [the failback run made $(( $(n_reqs) - r0 )) requests, want 1 (b's own probe)];"
    [ "$(n_not_probe)" = "0" ] || WHY="$WHY [$(n_not_probe) request(s) that are not POST /v1/messages];"
  }
  WHY=""; scn_requests
  [ -z "$WHY" ] && ok "B75 requests: a steady run = 1 probe; a failover = 2 (the rejected a, the answered b); a failback = 1 (the account in use) and NONE to the account it returns to; never anything but POST /v1/messages" || bad "B75$WHY"
  n="$(wc -l < "$D/probes.log.bodies" 2>/dev/null | tr -d ' ')"
  [ "${n:-0}" -gt 0 ] && "$PY3" -c 'import json,sys; sys.exit(0 if all(json.loads(l).get("max_tokens") == 1 for l in open(sys.argv[1])) else 1)' "$D/probes.log.bodies" 2>/dev/null \
    && ok "B75b every one of those $n probes asks for max_tokens=1 (the doc says '1-token', and this is what it rests on)" || bad "B75b a probe did not ask for max_tokens=1 ($n requests)"

  # (a) a refused key on the ACTIVE account is a failover by itself: no limit screen has to show, the probe's own 401/403 is enough. Two panes
  # ride along (one on the modal, one on its prompt) to show what the Escape does after such a failover: the first is pressed, the second never.
  scn_refused() {
    local code r MP PP pk
    for code in 401 403; do
      seeded; world_ok || { WHY="world: the seed failed"; return; }
      pane_add gastown.dog-1 "$SCR_MODAL" > /dev/null; MP=$PANE_LAST      # the control: a pool pane on the limit modal of the credential about to be replaced - it MUST get its key
      pane_add wa-worker-2 "$SCR_PROMPT" > /dev/null; PP=$PANE_LAST       # a pool pane that is on its prompt, not on any limit screen - it must NOT
      set_srv a@t.test "$code" '{}'; run_d -- run-once
      if ! on_b; then WHY="$WHY [$code on the active a: the pool stayed on '$(jget "$STATE" current)'];"; continue; fi
      [ "$(jex a@t.test why)" = "invalid" ] || WHY="$WHY [$code: a is registered as '$(jex a@t.test why)', want invalid];"
      r="$(jex a@t.test reset_epoch)"
      case "$r" in $((NOW_BASE + 3600))|$((NOW_BASE + 3600)).0) ;; *) WHY="$WHY [$code: a's cooldown ends at '$r', want now+3600];" ;; esac
      # The run that switches presses nothing for ANY pane (claude has not re-read the item yet: SETTLE_S), so a key count taken right there is 0
      # for a pane on the modal too and proves nothing. Count 60 s later, when the pane that must be pressed IS pressed.
      later 60
      [ "$(keys_to "$MP")" = "1" ] || { WHY="world: at +60 s the control pane on the limit modal got '$(keys_to "$MP")' key(s), want 1 (the Escape path was not exercised)"; return; }
      pk="$(keys_to "$PP")"
      { [ "${pk:-0}" = "0" ] && [ "$(keys_sent)" = "1" ]; } || WHY="$WHY [$code: a key was sent to a pane that is not on a limit screen (keys to it: ${pk:-0}, in all: $(keys_sent), want 0 and 1)];"
    done
    # a candidate whose key is refused is skipped and remembered as refused
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; set_srv b@t.test 403 '{}'; run_d -- run-once
    { [ "$(item_token)" = "$TOKEN_c" ] && [ "$(jex b@t.test why)" = "invalid" ]; } || WHY="$WHY [candidate b refused (403): item=$(item_token | cut -c1-24) b is registered as '$(jex b@t.test why)', want c and invalid];"
  }
  WHY=""; scn_refused
  [ -z "$WHY" ] && ok "B76 a key refused (401, 403) on the ACTIVE account -> failover on its own, registered 'invalid' with a one-hour cooldown; 60 s later the pool pane on the limit modal gets its one Escape and a pool pane on its prompt gets none; a candidate with a refused key is skipped and remembered" || bad "B76$WHY"

  # (e) can't tell is inert: an answer that is neither "yes it answers" nor "it is rejected / the key is refused" moves nothing and registers nothing
  scn_unknown() {
    local code w0
    for code in 400 404 408 500 502 503 529; do
      seeded; world_ok || { WHY="world: the seed failed"; return; }
      w0=$(writes); set_srv a@t.test "$code" '{}'; run_d -- run-once; run_d -- run-once
      still_a "http-$code" "$w0"
    done
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"; set_srv b@t.test 500 '{}'; run_d -- run-once
    { [ "$(item_token)" = "$TOKEN_c" ] && [ -z "$(jex b@t.test reset_epoch)" ]; } || WHY="$WHY [candidate b answered 500: item=$(item_token | cut -c1-24) b registered until '$(jex b@t.test reset_epoch)'; want c, and b NOT registered];"
  }
  WHY=""; scn_unknown
  [ -z "$WHY" ] && ok "B77 can't tell is inert: HTTP 400 / 404 / 408 / 500 / 502 / 503 / 529 on the active account change nothing and register nothing; a candidate that answers 500 is skipped without being marked exhausted" || bad "B77$WHY"

  # ══ B79 (ga-1yzovub) the pool sits on the account the order of use ranks FIRST among those that can be used ═════════════════════════════
  # Athos 23/11: "todo consumo deve estar concentrado na próxima conta a resetar consumo". The pool sat three days on the 4th of 4 accounts: a
  # failover had put it there, the failback only returns to an account THIS daemon saw rejected, and the first account never was - so an
  # account that merely answers was reason enough to stay for ever. Now, when the order of use ranks another account AHEAD of the active one,
  # the pool moves to it, on pieces of evidence that can each be "could not tell" (and then NOTHING moves and nothing is registered):
  #   0. the ACTIVE account is in the order this run (absent, where it ranks is unknown - not "last": B40, B79g);
  #   1. the candidate is not in the exhausted registry (how an account comes back from a limit is the failback's rule, with its own evidence);
  #   2. its OWN usage reading is good (not stale, not a failed collection): a rank built on a guess is no reason to leave an account that works;
  #   3. its key came back from the vault this run;
  #   4. a probe answers NOW (rejected / refused is registered like a failover candidate; a probe that cannot tell is skipped, not registered).
  # The world of the incident: the pool is on c (a failover that was long forgotten, or a seed that found no key for a and b), a and b were
  # never rejected, the registry is empty - so the failback has nothing to go back to. The failover rule itself is untouched (B75-B77).
  R79=2000000000   # NOT the file's `R`: a pane test (B60+) reassigns R to a pane id such as %88, and $((R - 600)) then aborts the scenario
  registry_empty() { case "$(jget "$STATE" exhausted)" in ""|"{}") return 0 ;; *) return 1 ;; esac; }
  on_c() { [ "$(item_token)" = "$TOKEN_c" ] && [ "$(jget "$STATE" current)" = "c@t.test" ]; }
  n_switches() { local n; n=$(grep -c ' SWITCH ' "$LOG" 2>/dev/null); echo "${n:-0}"; }
  n_notes() { local n; n=$(grep -c 'is not a candidate this run' "$LOG" 2>/dev/null); echo "${n:-0}"; }   # the lines this rule says now and then about a candidate it left out
  prefer_world() { # prefer_world <letters>...: seed the pool while those accounts have NO key in the vault (it lands on the first account that has one), then give the keys back
    local l; new_d; for l in "$@"; do hide_key "$l@t.test"; done; run_d -- run-once; for l in "$@"; do show_key "$l@t.test"; done
  }

  scn_ok() { # scn_ok <id> <text>: a pass only if the scenario found nothing wrong AND ran to its last line (a command that fails inside a function can end it early, and an empty WHY then reads as 'nothing wrong')
    if [ -z "$WHY" ] && [ "${SCN_END:-0}" = 1 ]; then ok "$1 $2"; else bad "$1${WHY:- the scenario stopped before its last line (a command in it failed)}"; fi
  }

  # the pool is on c; a and b rank ahead of it, were never rejected, and answer
  scn_prefer() {
    local r0 w0 s0 pb0
    SCN_END=0
    prefer_world a b
    { on_c && registry_empty; } || { WHY="world: the pool was not seeded on c with nothing registered (current='$(jget "$STATE" current)')"; return; }
    r0=$(n_reqs); w0=$(writes); s0=$(n_switches); pb0=$(probes_of b@t.test)
    run_d -- run-once
    { [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(item_token)" = "$TOKEN_a" ]; } \
      || WHY="$WHY [a ranks first, was never rejected and answers, but the pool stayed on '$(jget "$STATE" current)' (item $(item_token | cut -c1-24))];"
    case "$(jget "$STATE" reason)" in prefer:*) ;; *) WHY="$WHY [the decision's reason is '$(jget "$STATE" reason)', want one that starts with prefer:];" ;; esac
    [ "$(jget "$STATE" previous)" = "c@t.test" ] || WHY="$WHY [previous='$(jget "$STATE" previous)', want c@t.test];"
    { [ "$(( $(n_switches) - s0 ))" = "1" ] && grep -q "SWITCH c@t.test -> a@t.test fp=.*: prefer: " "$LOG"; } \
      || WHY="$WHY [the log does not show exactly one 'SWITCH c@t.test -> a@t.test ... prefer:' line];"
    [ "$(( $(n_reqs) - r0 ))" = "2" ] || WHY="$WHY [the move made $(( $(n_reqs) - r0 )) requests, want 2 (the account in use, and the one it moves to)];"
    [ "$(probes_of b@t.test)" = "$pb0" ] || WHY="$WHY [b was probed: the first account ahead that answers takes the pool, the rest are not asked];"
    [ "$(( $(writes) - w0 ))" = "1" ] || WHY="$WHY [the item was written $(( $(writes) - w0 )) times, want 1];"
    registry_empty || WHY="$WHY [an account was registered exhausted though nothing was rejected: $(jget "$STATE" exhausted)];"
    # and then it stays: a is the first of the order, nothing is ahead of it, so a steady run is ONE request and writes nothing
    r0=$(n_reqs); w0=$(writes); s0=$(n_switches); run_d -- run-once
    { [ "$(jget "$STATE" current)" = "a@t.test" ] && [ "$(( $(n_reqs) - r0 ))" = "1" ] && [ "$(writes)" = "$w0" ] && [ "$(n_switches)" = "$s0" ]; } \
      || WHY="$WHY [the run after the move was not steady: current='$(jget "$STATE" current)', $(( $(n_reqs) - r0 )) requests (want 1), writes $w0 -> $(writes)];"
    [ "$(claude_calls)" = "0" ] || WHY="$WHY [started claude];"
    SCN_END=1
  }
  # the three worlds in which the STORE ranks a last (100% on a window) while the API still answers it: b, ranked ahead and answering, takes the pool
  scn_prefer_store() {
    local spec label uw us r0
    SCN_END=0
    for spec in "store-100-and-the-API-answers|100|100" "store-weekly-100|100|0" "store-session-100|0|100"; do
      IFS='|' read -r label uw us <<< "$spec"
      seeded; world_ok || { WHY="world: the seed failed"; return; }
      r0=$(n_reqs); store_use "$uw" "$us"
      run_d -- run-once
      on_b || WHY="$WHY [$label: the store ranks a last and b answers, but the pool is on '$(jget "$STATE" current)'];"
      [ "$(( $(n_reqs) - r0 ))" = "2" ] || WHY="$WHY [$label: $(( $(n_reqs) - r0 )) requests, want 2 (a, then b)];"
      registry_empty || WHY="$WHY [$label: nothing was rejected but the registry says $(jget "$STATE" exhausted)];"
    done
    SCN_END=1
  }
  # the candidate's OWN probe has the last word
  scn_prefer_probe() {
    local pa0 w0
    SCN_END=0
    # rejected: registered like the candidate of a failover, and the next account ahead still gets its turn
    prefer_world a b; on_c || { WHY="world: the pool was not seeded on c"; return; }
    set_srv a@t.test 429 "$(hdr_rejected seven_day 2000000000)"
    run_d -- run-once
    on_b || WHY="$WHY [a was rejected as a candidate: the pool is on '$(jget "$STATE" current)', want b (a skipped, b ahead of c and answering)];"
    [ "$(jex a@t.test why)" = "rejected" ] || WHY="$WHY [a was rejected as a candidate but is registered as '$(jex a@t.test why)', want rejected];"
    # registered means it is not asked again before its reset, whatever it answers meanwhile
    set_srv a@t.test 200 "$HDR_OK"; pa0=$(probes_of a@t.test); w0=$(writes)
    NOW_OVERRIDE=$((NOW_BASE + 60)) run_d -- run-once
    { [ "$(probes_of a@t.test)" = "$pa0" ] && [ "$(writes)" = "$w0" ] && on_b; } \
      || WHY="$WHY [a is registered rejected until its reset but was probed or moved to again (probes $pa0 -> $(probes_of a@t.test), current='$(jget "$STATE" current)')];"
    # cannot tell (HTTP 500): skipped and NOT registered - the pool stays, and the next run asks again
    prefer_world a; on_b || { WHY="$WHY world: the pool was not seeded on b"; return; }
    set_srv a@t.test 500 '{}'; w0=$(writes)
    run_d -- run-once
    { on_b && [ "$(writes)" = "$w0" ]; } || WHY="$WHY [a answered 500 as a candidate: the pool moved or wrote (current='$(jget "$STATE" current)', writes $w0 -> $(writes))];"
    { [ -z "$(jex a@t.test why)" ] && registry_empty; } || WHY="$WHY [a answered 500 as a candidate and was registered as '$(jex a@t.test why)': cannot-tell is not exhaustion];"
    set_srv a@t.test 200 "$HDR_OK"; run_d -- run-once
    [ "$(jget "$STATE" current)" = "a@t.test" ] || WHY="$WHY [a answers again and nothing was registered, but the pool stayed on '$(jget "$STATE" current)'];"
    SCN_END=1
  }
  # the rank of a candidate is only worth ITS reading: a failed collection makes the order a guess
  scn_prefer_reading() {
    local pa0 pb0 w0 n0
    SCN_END=0
    prefer_world a b; on_c || { WHY="world: the pool was not seeded on c"; return; }
    # c is ranked last by the store (its 5h window at 100%, while the API still answers it); the collections of a AND b both FAILED, so the
    # order a, b, c is a guess for the two that are ahead of c
    usage_store a:5:10:stale@$((R79 - 600)) b:5:10:stale@$((R79 - 600)) c:100:10:$((R79 - 600))
    pa0=$(probes_of a@t.test); pb0=$(probes_of b@t.test); w0=$(writes); n0=$(n_notes)
    NOW_OVERRIDE=$((R79 + 60)) run_d -- run-once                                    # not a minute on which the daemon says what it leaves out
    { on_c && [ "$(writes)" = "$w0" ]; } || WHY="$WHY [a and b rank ahead of c on readings that FAILED, but the pool moved: current='$(jget "$STATE" current)', writes $w0 -> $(writes)];"
    { [ "$(probes_of a@t.test)" = "$pa0" ] && [ "$(probes_of b@t.test)" = "$pb0" ]; } \
      || WHY="$WHY [a candidate with a stale reading was probed (a $pa0 -> $(probes_of a@t.test), b $pb0 -> $(probes_of b@t.test))];"
    [ "$(n_notes)" = "$n0" ] || WHY="$WHY [a candidate left out was logged on a run that is not due (the note is said every 10th minute, not every run)];"
    NOW_OVERRIDE=$((R79 + 400)) run_d -- run-once                                   # a due minute: the silence is not silence
    grep -q "prefer: a@t.test ranks ahead of c@t.test but is not a candidate this run - its last collection failed" "$LOG" \
      || WHY="$WHY [on a due minute the log does not say why a is left out: $(tail -n 2 "$LOG" | cut -c1-160 | tr '\n' '|')];"
    # the control, in the same world: a's collection did NOT fail. The only difference is the reading, and now a takes the pool
    usage_store a:5:10:$((R79 - 600)) b:5:10:stale@$((R79 - 600)) c:100:10:$((R79 - 600))
    NOW_OVERRIDE=$((R79 + 460)) run_d -- run-once
    [ "$(jget "$STATE" current)" = "a@t.test" ] || WHY="$WHY [control: a has a good reading and ranks first, but the pool is on '$(jget "$STATE" current)'];"
    SCN_END=1
  }
  # a key the vault does not give back this run is not a candidate - and is not "no such account": the next run asks again
  scn_prefer_nokey() {
    local pa0 w0 n0
    SCN_END=0
    prefer_world a; on_b || { WHY="world: the pool was not seeded on b"; return; }
    hide_key a@t.test; pa0=$(probes_of a@t.test); w0=$(writes); n0=$(n_notes)
    NOW_OVERRIDE=$((NOW_BASE + 60)) run_d -- run-once                             # not a due minute
    { on_b && [ "$(writes)" = "$w0" ] && [ "$(probes_of a@t.test)" = "$pa0" ]; } \
      || WHY="$WHY [a has no key this run: the pool must stay on b and a must not be probed (current='$(jget "$STATE" current)', a probed $pa0 -> $(probes_of a@t.test))];"
    [ "$(n_notes)" = "$n0" ] || WHY="$WHY [a candidate without a key was logged on a run that is not due];"
    NOW_OVERRIDE=$((NOW_BASE + 200)) run_d -- run-once                            # a due minute
    grep -q "prefer: a@t.test ranks ahead of b@t.test but is not a candidate this run - no key came back from the vault" "$LOG" \
      || WHY="$WHY [on a due minute the log does not say that a has no key: $(tail -n 2 "$LOG" | cut -c1-160 | tr '\n' '|')];"
    show_key a@t.test; NOW_OVERRIDE=$((NOW_BASE + 260)) run_d -- run-once
    [ "$(jget "$STATE" current)" = "a@t.test" ] || WHY="$WHY [the key is back and a ranks first, but the pool is on '$(jget "$STATE" current)'];"
    SCN_END=1
  }
  # an account in the exhausted registry is the FAILBACK's business: not probed, not moved to, however well it answers
  scn_prefer_registry() {
    local pa0 w0
    SCN_END=0
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    fail_a; on_b || { WHY="world: the failover to b did not happen"; return; }
    set_srv a@t.test 200 "$HDR_OK"; pa0=$(probes_of a@t.test); w0=$(writes)
    NOW_OVERRIDE=$((NOW_BASE + 60)) run_d -- run-once                             # a's stored reset is ~11 days away: the entry stands
    { on_b && [ "$(writes)" = "$w0" ] && [ "$(probes_of a@t.test)" = "$pa0" ] && [ "$(jex a@t.test why)" = "rejected" ]; } \
      || WHY="$WHY [a is registered rejected until its reset, answers 200 and ranks first, yet the pool or the registry changed: current='$(jget "$STATE" current)', a probed $pa0 -> $(probes_of a@t.test), a's entry '$(jex a@t.test why)'];"
    SCN_END=1
  }
  # the ACTIVE account is missing from the order (B40): where it ranks is unknown - not "last" - so the pool stays while it answers
  scn_prefer_absent() {
    local w0
    SCN_END=0
    seeded; world_ok || { WHY="world: the seed failed"; return; }
    w0=$(writes)
    "$PY3" - "$D/usage.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1])); d["accounts"] = [a for a in d["accounts"] if a["email"] != "a@t.test"]; json.dump(d, open(sys.argv[1], "w"))
EOF
    run_d -- run-once
    { world_ok && [ "$(writes)" = "$w0" ] && [ "$(probes_of b@t.test)" = "0" ] && [ "$(probes_of c@t.test)" = "0" ]; } \
      || WHY="$WHY [a is missing from the order of use: the pool must stay on it and ask nobody (current='$(jget "$STATE" current)', writes $w0 -> $(writes), b/c probed $(probes_of b@t.test)/$(probes_of c@t.test))];"
    SCN_END=1
  }
  # one move per run: a failback that took the pool IS the run's move, and the account ahead of the one it landed on waits for the next run
  scn_prefer_onemove() {
    local s0 pa0
    SCN_END=0
    new_d; hide_key a@t.test; run_d -- run-once                                    # the seed lands on b (a has no key yet)
    on_b || { WHY="world: the pool was not seeded on b"; return; }
    set_srv b@t.test 429 "$(hdr_rejected seven_day $R79)"; NOW_OVERRIDE=$((R79 - 3600)) run_d -- run-once      # b -> c (a still has no key); b registered until R79
    on_c || { WHY="world: the failover b -> c did not happen (current='$(jget "$STATE" current)')"; return; }
    show_key a@t.test; set_srv b@t.test 200 "$HDR_OK"
    usage_store a:5:10:$((R79 + 30)) b:5:10:$((R79 + 30)) c:5:10:$((R79 + 30))          # collected AFTER b's reset: the order is a, b, c
    s0=$(n_switches); pa0=$(probes_of a@t.test)
    NOW_OVERRIDE=$((R79 + 60)) run_d -- run-once                                    # c answers: b has recovered and ranks ahead of c -> failback; a (ahead of b) must wait
    { [ "$(jget "$STATE" current)" = "b@t.test" ] && [ "$(( $(n_switches) - s0 ))" = "1" ] && [ "$(probes_of a@t.test)" = "$pa0" ]; } \
      || WHY="$WHY [the failback to b took the pool, but the run moved again or asked a: current='$(jget "$STATE" current)', switches +$(( $(n_switches) - s0 )), a probed $pa0 -> $(probes_of a@t.test)];"
    NOW_OVERRIDE=$((R79 + 120)) run_d -- run-once                                   # the next run: b answers, a ranks ahead of it and was never rejected
    [ "$(jget "$STATE" current)" = "a@t.test" ] || WHY="$WHY [the next run did not move on to a: current='$(jget "$STATE" current)'];"
    SCN_END=1
  }

  # B79i/j (ga-kyvxdip) the rank of a candidate is only worth a reading of a weekly window that is still OPEN. 02/12 23:00Z: athosmartins (here a) renewed at that
  # very tick, the store (collected every ~30 min) still held the week before, its end already behind the clock, and the pool moved to it. The LIBRARY reads the real clock
  # (it has no seam), for which the ends below are still to come, so it keeps a first: the order the daemon must not take at its word. b, the active
  # account, is banded 'esgotada' by its row (100% weekly, as B79b) and answers the probe, so a ranks ahead by band whatever date its row carries; c has no row.
  week_end() { # week_end <letter> <epoch | none | junk>: the weekly end the row of that account names (none = no resets_at, junk = a text that is no time)
    "$PY3" - "$D/usage.json" "$1@t.test" "$2" <<'EOF'
import json, sys
from datetime import datetime, timezone
p, who, v = sys.argv[1:4]
d = json.load(open(p))
for a in d["accounts"]:
    if a["email"] == who:
        if v == "none": a["weekly_all"].pop("resets_at", None)
        else: a["weekly_all"]["resets_at"] = "next tuesday" if v == "junk" else datetime.fromtimestamp(float(v), timezone.utc).isoformat()
json.dump(d, open(p, "w"))
EOF
  }
  scn_prefer_ended() {
    local pa0 w0 n0
    SCN_END=0
    prefer_world a; on_b || { WHY="world: the pool was not seeded on b"; return; }
    usage_store a:5:10:$((R79 - 1800)) b:5:100:$((R79 - 600)); week_end a $((R79 - 300))      # a was read 30 min ago; its weekly window ended 5 min ago
    pa0=$(probes_of a@t.test); w0=$(writes); n0=$(n_notes)
    NOW_OVERRIDE=$((R79 + 60)) run_d -- run-once                                    # not a due minute
    { on_b && [ "$(writes)" = "$w0" ] && [ "$(probes_of a@t.test)" = "$pa0" ]; } \
      || WHY="$WHY [a ranks first on the week before (its weekly window ended 5 min ago) but the pool moved or a was asked: current='$(jget "$STATE" current)', a probed $pa0 -> $(probes_of a@t.test), writes $w0 -> $(writes)];"
    [ "$(n_notes)" = "$n0" ] || WHY="$WHY [a candidate left out was logged on a run that is not due];"
    NOW_OVERRIDE=$((R79 + 400)) run_d -- run-once                                   # a due minute: the silence is not silence
    grep -q "prefer: a@t.test ranks ahead of b@t.test but is not a candidate this run - its weekly window ended " "$LOG" \
      || WHY="$WHY [on a due minute the log does not say that a's weekly window ended: $(tail -n 2 "$LOG" | cut -c1-160 | tr '\n' '|')];"
    # the control, in the same world: the collection after the renewal (a's window is open again, 7 days ahead) - now a takes the pool
    usage_store a:5:10:$((R79 + 450)) b:5:100:$((R79 + 450)); week_end a $((R79 + 7 * 86400))
    NOW_OVERRIDE=$((R79 + 460)) run_d -- run-once
    [ "$(jget "$STATE" current)" = "a@t.test" ] || WHY="$WHY [control: a was read after its renewal and ranks first, but the pool is on '$(jget "$STATE" current)'];"
    SCN_END=1
  }
  scn_prefer_week_end() { # the end a's row names, one world per shape; the clock is R79 + 60
    local spec label v want
    SCN_END=0
    for spec in "ended-1s-ago|$((R79 + 59))|stay" "ends-right-now|$((R79 + 60))|stay" "ends-in-1s|$((R79 + 61))|move" "names-none|none|move" "no-time|junk|stay"; do
      IFS='|' read -r label v want <<< "$spec"
      prefer_world a; on_b || { WHY="world: the pool was not seeded on b ($label)"; return; }
      usage_store a:5:10:$((R79 - 600)) b:5:100:$((R79 - 600)); week_end a "$v"
      NOW_OVERRIDE=$((R79 + 60)) run_d -- run-once
      case "$want:$(jget "$STATE" current)" in
        stay:b@t.test|move:a@t.test) ;;
        *) WHY="$WHY [$label: the pool should $want (b stays, a takes it) but it is on '$(jget "$STATE" current)'];" ;;
      esac
      if [ "$label" = no-time ]; then
        NOW_OVERRIDE=$((R79 + 400)) run_d -- run-once                               # a due minute
        grep -q "is not a candidate this run - its weekly reset time 'next tuesday' cannot be read" "$LOG" \
          || WHY="$WHY [no-time: on a due minute the log does not say that a's end cannot be read: $(tail -n 2 "$LOG" | cut -c1-160 | tr '\n' '|')];"
      fi
    done
    SCN_END=1
  }

  WHY=""; scn_prefer; scn_ok B79 "the incident: the pool is on c, a and b rank ahead of it and were never rejected -> it moves to a, the first that answers (reason 'prefer:', 2 requests, b not even asked, nothing registered), then stays: one request a run, no more writes"
  WHY=""; scn_prefer_store; scn_ok B79b "the store ranks a LAST (100% weekly / 5h / both) while the API still answers it -> b, ranked ahead and answering, takes the pool (2 requests, nothing registered)"
  WHY=""; scn_prefer_probe; scn_ok B79c "the candidate's own probe has the last word: rejected -> registered, not asked again before its reset, and the next account ahead gets its turn; HTTP 500 -> skipped, NOT registered, the next run asks again"
  WHY=""; scn_prefer_reading; scn_ok B79d "a candidate whose own reading FAILED is not asked and not moved to (said on a due minute, silent on the others); the same world with a good reading moves"
  WHY=""; scn_prefer_nokey; scn_ok B79e "a candidate whose key does not come from the vault is not asked and not moved to (said on a due minute); once the key is back the pool moves"
  WHY=""; scn_prefer_registry; scn_ok B79f "an account in the exhausted registry is the failback's: not probed and not moved to, however well it answers"
  WHY=""; scn_prefer_absent; scn_ok B79g "the active account missing from the order of use: its rank is unknown, not last - the pool stays and asks nobody"
  WHY=""; scn_prefer_onemove; scn_ok B79h "one move per run: a failback that took the pool is the run's move (a, ahead of it, is not asked); the next run moves on to a"
  WHY=""; scn_prefer_ended; scn_ok B79i "a candidate whose weekly window ENDED since its reading is not asked and not moved to (the store still holds the week before; said on a due minute, silent on the others); the collection after the renewal moves"
  WHY=""; scn_prefer_week_end; scn_ok B79j "the end a row names: over a second ago or right now = left out, a second ahead = candidate, none named = candidate (the account with no window), a text that is no time = left out and said"

  # B78 the same scenarios on a daemon with ONE property broken each: every one must be caught
  mutant() { # mutant <name> <old text> <new text>: a copy of the daemon with exactly one occurrence of <old> replaced (prints its path; nothing if <old> is not there exactly once or the copy does not compile)
    local out="$W/mut/$1/claude-pool-account.py"; mkdir -p "$W/mut/$1"
    "$PY3" - "$REAL_D" "$out" "$2" "$3" <<'EOF' && printf '%s' "$out"
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src).read()
if t.count(old) != 1: sys.exit(1)
t = t.replace(old, new)
compile(t, dst, "exec")
open(dst, "w").write(t)
EOF
  }
  caught() { # caught <id> <what is broken> <scenario> <mutant path> <what WHY must say: caught for the right reason, not just failed somewhere>
    local id="$1" what="$2" fn="$3" m="$4" needle="$5"
    if [ -z "$m" ]; then bad "$id vacuous: could not build a daemon with $what (the line to change is not there exactly once)"; return; fi
    WHY=""; DAEMON="$m"; "$fn"; DAEMON="$REAL_D"
    case "$WHY" in
      "")       bad "$id NOT CAUGHT: with $what the scenario still passes" ;;
      world:*)  bad "$id vacuous: the daemon with $what does not run the scenario's world ($WHY)" ;;
      *"$needle"*) ok "$id caught - a daemon with $what: '$needle'" ;;
      *)        bad "$id the scenario failed on a daemon with $what, but not for that reason (wanted '$needle'): $(printf '%s' "$WHY" | cut -c1-200)" ;;
    esac
  }
  SW='def switch_to(st: dict, user: str, email: str, token: str, reason: str, t: float) -> bool:'
  CL='rejected = status == 429 or overall == "rejected" or any(v == "rejected" for v in windows.values())'
  caught B78a "a warning (allowed_warning) read as a limit"      scn_no_early_switch "$(mutant warn "$CL" "$CL or overall == \"allowed_warning\" or any(v == \"allowed_warning\" for v in windows.values())")" "[warning-95: left a"
  caught B78b "a utilization of 95% read as a limit"              scn_no_early_switch "$(mutant util "$CL" "$CL or any(float(h.get(f\"{pre}{w}-utilization\", \"0\") or 0) >= 0.95 for w in (\"5h\", \"7d\"))")" "[warning-95: left a"
  # B78c used to break "never leave an account that answers because of where the store ranks it" and was caught by B73's three 100%-store
  # worlds. That is now the DESIRED move (ga-1yzovub, B79), so there is no such mutant any more: B78j-B78q are the copies of the daemon that break
  # the move itself (it never runs: the incident's code) and each piece of the evidence it rests on - a probe, the registry, a good reading, the
  # active account's own position, one move per run, a candidate that cannot be told, and the note that is said now and then rather than every run.
  PR='        cand = probe(tok)'
  caught B78j "the prefer move never run (the daemon the bead was about)"   scn_prefer "$(mutant noprefer '            prefer_ahead(st, keys, order, readings, user, cur, t)' '            pass')" "[a ranks first, was never rejected and answers, but the pool stayed on"
  caught B78k "the candidate moved to WITHOUT a probe (anything ahead taken as answering)" scn_prefer_probe "$(mutant noprobe "$PR" '        cand = Probe("allowed", None, "", "mutant: not asked")')" "[a was rejected as a candidate: the pool is on"
  caught B78l "the exhausted registry ignored (a registered account is probed and moved to)" scn_prefer_registry "$(mutant noreg '        if e in ex:' '        if False:')" "[a is registered rejected until its reset"
  caught B78m "the candidate's own reading ignored (a failed collection ranks it)" scn_prefer_reading "$(mutant noread '        if read_at is None:' '        if False:')" "[a and b rank ahead of c on readings that FAILED, but the pool moved"
  caught B78n "the active account missing from the order ranked LAST (so anything is ahead of it)" scn_prefer_absent "$(mutant absent '    pos = order.index(cur) if cur in order else None' '    pos = order.index(cur) if cur in order else len(order)')" "[a is missing from the order of use"
  caught B78o "a second move in the same run, after the failback already moved the pool" scn_prefer_onemove "$(mutant twice '        if st.get("current") == cur:' '        if True:')" "[the failback to b took the pool, but the run moved again"
  caught B78p "a candidate that cannot be told registered as exhausted" scn_prefer_probe "$(mutant unreg '        if cand.verdict in ("rejected", "invalid"):' '        if True:')" "[a answered 500 as a candidate and was registered"
  caught B78q "the note about a candidate left out said on EVERY run" scn_prefer_reading "$(mutant chatty "    if int(now() // 60) % SILENT_DROP_LOG_EVERY_MIN == 0:${NL}        log(\"INFO\", f\"prefer: {e} ranks" "    if True:${NL}        log(\"INFO\", f\"prefer: {e} ranks")" "[a candidate left out was logged on a run that is not due"
  caught B78r "the weekly window end never looked at (a reading of the week before counts as good: the 02/12 23:00Z incident)" scn_prefer_ended "$(mutant noend 'elif end is not None and end <= t:' 'elif False:')" "[a ranks first on the week before"
  caught B78s "a window that ends right NOW still counted as open" scn_prefer_week_end "$(mutant edge 'end is not None and end <= t' 'end is not None and end < t')" "[ends-right-now:"
  caught B78t "an end that is no time taken as 'the reading stands'" scn_prefer_week_end "$(mutant junkok '            if why_end:' '            if False:')" "[no-time:"
  caught B78u "a row that names no end taken as unreadable (the account with no window is never preferred)" scn_prefer_week_end "$(mutant noneread '    if raw is None or raw == "":' '    if False:')" "[names-none:"
  caught B78d "claude started inside switch_to"                   scn_no_claude "$(mutant spawn "$SW" "$SW${NL}    subprocess.run(['claude', '--version'], capture_output=True, timeout=5, check=False)")" "[claude was started"
  caught B78e "a call to a usage / balance endpoint inside switch_to" scn_requests "$(mutant balance "$SW" "$SW${NL}    try:${NL}        urllib.request.urlopen(urllib.request.Request(probe_url().replace('/v1/messages', '/api/oauth/usage'), headers={'authorization': 'Bearer ' + token}), timeout=5).read()${NL}    except Exception:${NL}        pass")" "request(s) that are not POST /v1/messages"
  caught B78f "a confirmation probe of the account a failback returns to" scn_requests "$(mutant fbprobe '        key = keys.token(e)' "        key = keys.token(e)${NL}        probe(key) if key else None")" "the failback probed the account it returns to"
  caught B78g "a refused key (401/403) read as 'cannot tell'"      scn_refused "$(mutant nokey '    if status in (401, 403):' '    if False:')" "[401 on the active a: the pool stayed on 'a@t.test']"
  caught B78h "an unexpected HTTP status read as a limit"          scn_unknown "$(mutant unk '    return Probe("unknown", None, "", f"http={status}")' '    return Probe("rejected", t + DEFAULT_COOLDOWN_S, "", f"http={status}")')" "[http-500: left a"
  MS='def modal_stuck(text: str) -> bool:'     # the real body stays under another name, so the copy still compiles and only the answer changes
  caught B78i "every screen read as the limit modal (a pane on its prompt is pressed)" scn_refused "$(mutant modal "$MS" "def modal_stuck(text: str) -> bool:${NL}    return True${NL}${NL}${NL}def _modal_stuck_unused(text: str) -> bool:")" "a key was sent to a pane that is not on a limit screen"
  # what `caught` left in DAEMON is what the rest of the file runs on: it must be the real daemon, byte for byte (not a path we just set by hand)
  [ "$DAEMON" = "$REAL_D" ] && [ -n "$REAL_SUM" ] && [ "$(shasum -a 256 < "$DAEMON" 2>/dev/null | cut -d' ' -f1)" = "$REAL_SUM" ] \
    && ok "B78z the daemon under test is the real one again after the broken copies (same path, same sha256 as before them: the rest of the file ran on it)" \
    || bad "B78z DAEMON is '$DAEMON' with sha256 '$(shasum -a 256 < "$DAEMON" 2>/dev/null | cut -c1-12)', want '$REAL_D' with '$(printf '%s' "$REAL_SUM" | cut -c1-12)' (or the daemon could not be read)"

[ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null

# ── C. wiring ──────────────────────────────────────────────────────────────────────────────────────
echo
echo "C. launchd wiring"
PLIST="${CLAUDE_POOL_PLIST:-$SELF_DIR/../claude-pool-account.plist}"
if [ ! -f "$PLIST" ]; then bad "C0 plist not found at $PLIST"
else
  plutil -lint "$PLIST" >/dev/null 2>&1 && ok "C1 plist is valid" || bad "C1 plutil -lint failed"
  pl() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }
  [ "$(pl Label)" = "com.gascity.claude-pool-account" ] && ok "C2 label" || bad "C2 label '$(pl Label)'"
  [ "$(pl ProgramArguments:0)" = "/usr/bin/python3" ] && ok "C3 runs on /usr/bin/python3 (the interpreter B was tested on)" || bad "C3 interpreter '$(pl ProgramArguments:0)'"
  [ "$(pl ProgramArguments:2)" = "run-once" ] && ok "C4 argument is run-once" || bad "C4 args '$(pl ProgramArguments:2)'"
  case "$(pl ProgramArguments:1)" in */packs/town-deltas/assets/scripts/claude-pool-account.py) ok "C5 plist points at the daemon's repo path" ;; *) bad "C5 script path '$(pl ProgramArguments:1)'" ;; esac
  iv="$(pl StartInterval)"; [ -n "$iv" ] && [ "$iv" -ge 30 ] && [ "$iv" -le 120 ] && ok "C6 StartInterval=${iv}s: frequent enough for a <2 min absorb, longer than a run" || bad "C6 StartInterval='$iv'"
  [ "$(pl RunAtLoad)" = "false" ] && ok "C7 RunAtLoad=false (loading is the human step; first run <= StartInterval later)" || bad "C7 RunAtLoad '$(pl RunAtLoad)'"
  [ "$(pl EnvironmentVariables:USER)" != "" ] && [ "$(pl EnvironmentVariables:GC_CITY_PATH)" != "" ] && ok "C8 USER and GC_CITY_PATH are set for launchd" || bad "C8 launchd env incomplete"
fi

# C9 the doc names the item and the string it is derived from: the two must agree (it once said sha256("~/...") for a hash that is
# of the absolute path - an operator who deletes or inspects "the item" by recomputing it would have looked for the wrong one).
DOC="${CLAUDE_POOL_DOC:-$SELF_DIR/../../../../docs/claude-pool-account.md}"
if [ ! -f "$DOC" ]; then bad "C9 doc not found at $DOC"
else
  dhash="$(grep -o 'Claude Code-credentials-[0-9a-f]\{8\}' "$DOC" | head -1 | sed 's/.*-//')"
  dpath="$(grep -o 'sha256("[^"]*")' "$DOC" | head -1 | sed 's/^sha256("//; s/")$//')"
  case "$dpath" in /*) ;; *) dpath="" ;; esac
  [ -n "$dhash" ] && [ -n "$dpath" ] && [ "$(printf '%s' "$dpath" | shasum -a 256 | cut -c1-8)" = "$dhash" ] \
    && ok "C9 the doc's item name ($dhash) is the hash of the absolute path it names" \
    || bad "C9 the doc's item name '$dhash' is not sha256 of the path it names ('$dpath')"
fi

# C10-C17 the guard's plist (ga-8hcnvb.3): same rules, its own job
GPLIST="${CLAUDE_POOL_GUARD_PLIST:-$SELF_DIR/../claude-pool-guard.plist}"
if [ ! -f "$GPLIST" ]; then bad "C10 guard plist not found at $GPLIST"
else
  plutil -lint "$GPLIST" >/dev/null 2>&1 && ok "C10 guard plist is valid" || bad "C10 plutil -lint failed on the guard plist"
  gpl() { /usr/libexec/PlistBuddy -c "Print :$1" "$GPLIST" 2>/dev/null; }
  [ "$(gpl Label)" = "com.gascity.claude-pool-guard" ] && [ "$(gpl Label)" != "$(pl Label)" ] && ok "C11 the guard's label is its own (it cannot replace the daemon's job)" || bad "C11 guard label '$(gpl Label)'"
  [ "$(gpl ProgramArguments:0)" = "/usr/bin/python3" ] && [ "$(gpl ProgramArguments:2)" = "run-once" ] && ok "C12 guard runs /usr/bin/python3 ... run-once" || bad "C12 guard args '$(gpl ProgramArguments:0) $(gpl ProgramArguments:2)'"
  gscript="$(gpl ProgramArguments:1)"
  case "$gscript" in */packs/town-deltas/assets/scripts/claude-pool-guard.py) [ -f "$SELF_DIR/claude-pool-guard.py" ] && ok "C13 guard plist points at the guard's repo path (and the script is in this tree)" || bad "C13 the guard script is not next to this selftest" ;; *) bad "C13 guard script path '$gscript'" ;; esac
  giv="$(gpl StartInterval)"; [ -n "$giv" ] && [ "$giv" -ge 30 ] && [ "$giv" -le 120 ] && ok "C14 guard StartInterval=${giv}s (a 2-min debounce + this tick is inside the 5-min alert budget)" || bad "C14 guard StartInterval='$giv'"
  [ "$(gpl RunAtLoad)" = "false" ] && ok "C15 guard RunAtLoad=false (loading it is the human step)" || bad "C15 guard RunAtLoad '$(gpl RunAtLoad)'"
  { [ -n "$(gpl EnvironmentVariables:USER)" ] && [ -n "$(gpl EnvironmentVariables:GC_CITY_PATH)" ]; } && ok "C16 guard has USER and GC_CITY_PATH for launchd" || bad "C16 guard launchd env incomplete"
  case "$(gpl EnvironmentVariables:PATH)" in */.local/bin*) ok "C17 guard PATH reaches ~/.local/bin (secret, notify, claude live there)" ;; *) bad "C17 guard PATH lacks ~/.local/bin: '$(gpl EnvironmentVariables:PATH)'" ;; esac
fi

# ── D. hermetic environment (ga-xknkke) ────────────────────────────────────────────────────────────
# D1 nothing this run did reached the log of the city it was LAUNCHED from. Fixture accounts are `<x>@t` / `<x>@t.test`: no real account
# looks like that, so a line that does is ours - and the live daemon appending its own lines during a long run cannot fail this.
# Three states: a log we could not read is not a pass (it is nao-medido), a log that shrank was rotated (read it whole), an absent
# log has nothing to leak into.
echo
echo "D. hermetic environment"
after="$(caller_log_size)"
if [ "$after" = "absent" ]; then
  [ "$CALLER_LOG_SIZE_BEFORE" = "absent" ] && ok "D1 the launching city has no daemon log: nothing for a fixture line to land in" \
    || bad "D1 nao-medido: the launching city's log was there at the start and is gone now ($CALLER_LOG)"
elif [ ! -r "$CALLER_LOG" ]; then
  bad "D1 nao-medido: the launching city's log exists but cannot be read ($CALLER_LOG)"
else
  start=0   # a log that shrank was rotated: it is all new, read it whole
  [ "$CALLER_LOG_SIZE_BEFORE" != "absent" ] && [ "$after" -ge "$CALLER_LOG_SIZE_BEFORE" ] && start="$CALLER_LOG_SIZE_BEFORE"
  newlog="$(tail -c +"$((start + 1))" "$CALLER_LOG")"; tail_rc=$?
  leaked="$(printf '%s\n' "$newlog" | grep -E '[A-Za-z0-9]@t(\.test)?([^A-Za-z0-9.]|$)')"; grep_rc=$?   # grep: 0 = a line, 1 = none, 2+ = could not scan
  if [ "$tail_rc" -ne 0 ] || [ "$grep_rc" -gt 1 ]; then
    bad "D1 nao-medido: the launching city's log could not be scanned (tail rc=$tail_rc, grep rc=$grep_rc) - $CALLER_LOG"
  elif [ -z "$leaked" ]; then ok "D1 no fixture line reached the log of the city this run was launched from"
  else bad "D1 the selftest wrote into $CALLER_LOG: $(printf '%s' "$leaked" | head -n 2 | cut -c1-120 | tr '\n' '|')"
  fi
fi

# D2 (ga-6gat1o) the live pool credentials file is where a session lands when it cannot read the Keychain item: a fixture token in it
# would put the whole pool on an account that does not exist. Same three states as D1: a signature we could not take is nao-medido, not a
# pass. A change is reported as a change - the live daemon heals that file too, so the message names both suspects instead of blaming the
# selftest alone (a run that is repeated and changes it again is the selftest).
after_sig="$(cred_sig "$REAL_CRED")"
if [ "$REAL_CRED_SIG_BEFORE" = "nao-medido" ] || [ "$after_sig" = "nao-medido" ]; then
  bad "D2 nao-medido: the metadata of the live pool credentials file could not be read ($REAL_CRED)"
elif [ "$REAL_CRED_SIG_BEFORE" = "$after_sig" ]; then
  ok "D2 the live pool credentials file ($([ "$after_sig" = absent ] && echo "absent" || echo "present")) was not touched by this run"
else
  bad "D2 the live pool credentials file changed during the run ($REAL_CRED_SIG_BEFORE -> $after_sig): this selftest wrote it, or the live daemon healed it meanwhile - run again to tell"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
