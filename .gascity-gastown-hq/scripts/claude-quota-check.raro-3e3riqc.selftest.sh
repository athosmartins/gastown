#!/bin/bash
# Selftest for the RARO finding the gate left on ga-3e3riqc (bead ga-s8aw7lb): claude-quota-check.sh
#
#   R1  scan_window (Signal B, the token window) read the transcripts with `xargs -0 grep -a -h '"usage"' 2>/dev/null`:
#       a transcript that vanishes or becomes unreadable between the `find` that listed it and the `grep` that opens it
#       (deleted, or chmod'ed, inside the 5 h window) made grep exit 2, xargs exit 123, and `2>/dev/null` swallowed
#       both: window_5h.* undercounted that transcript's usage with no WARN, and the number passed for a measurement.
#       Now the failed read is named on stderr, the way exhaust_lines does with its PIPESTATUS check (the sibling read of
#       the exhaustion scan): the window still totals what could be read, window_5h.* stay numbers (the JSON does not
#       change shape), the verdict and the exit code do not change. grep exits 1 for "no match in this batch": that is
#       a normal answer (an empty window), never a failed read.
#
# Written to be portable (bash 3.2 syntax, no GNU-only or BSD-only call): "now" and every timestamp are LITERALS, the
# failures are injected with fakes put first in PATH (find: lists a transcript that is not there; the real binaries do
# the work), so the cases do not depend on the uid or on directory permissions. The one case that uses a real chmod 000
# skips itself when the file is still readable (root).
#
# QUOTA_SUT=<copy of the script> runs the same cases against another version (A/B against HEAD, mutants).
# The last line is `RESULTADO falhas=N de M: <ids of the failed cases>` (repro-lock --expect reads the tail only).

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${QUOTA_SUT:-$HERE/claude-quota-check.sh}"

# hermetic: nothing the caller exported may change what the script reads
unset CLAUDE_QUOTA_TAIL_BYTES CLAUDE_QUOTA_SCAN_ALL CLAUDE_QUOTA_DEEP CLAUDE_QUOTA_SCAN_MINUTES CLAUDE_QUOTA_XARGS_FILES \
      CLAUDE_QUOTA_SKIP_WINDOW CLAUDE_QUOTA_FORCE_WINDOW CLAUDE_QUOTA_WEEKLY_HARD CLAUDE_QUOTA_FRESHNESS_SECS \
      CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS CLAUDE_QUOTA_BURST_MIN_COUNT CLAUDE_QUOTA_BURST_WINDOW_SECS \
      CLAUDE_QUOTA_BUDGET_BILLABLE CLAUDE_PROJECTS_DIR FAKE_FIND_GHOST FAKE_JQ_FAIL

NOW=1781190000                       # 2026-06-11T15:00:00Z, pinned
TS1=2026-06-11T14:59:00.000Z         # NOW-60 s   (inside the 5 h token window)
TS2=2026-06-11T14:58:00.000Z         # NOW-120 s

FIX="$(mktemp -d "${TMPDIR:-/tmp}/quota-raro3.XXXXXX")"
# a chmod 000 file inside $FIX would stop rm from emptying it on some systems: give the mode back first
trap 'chmod -R u+rwx "$FIX" 2>/dev/null; rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); printf '  ✓ %s: %s\n' "$1" "$2"; }
bad() { FAIL=$((FAIL+1)); FAILED="$FAILED $1"; printf '  ✗ %s: %s\n     %s\n' "$1" "$2" "$3"; }

# a usage line: input 10, output 20, cache_creation 5, cache_read 1 (so two of them sum to 20 / 40 / 10 / 2, billable 70)
usage()  { printf '{"type":"assistant","timestamp":"%s","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":1}}}\n' "$1"; }
fresh() { chmod -R u+rwx "$FIX/p" 2>/dev/null; rm -rf "$FIX/p"; mkdir -p "$FIX/p"; }

# FAKE_FIND_GHOST=<path>: the listing made with `-mmin -320` (the token window's; the exhaustion scan lists with another
# number) prints what the real find prints and THEN <path>, a transcript that is not there any more: a file deleted
# between the find and the grep looks exactly like this to the reader. Every other call is the real find.
cat > "$FIX/bin/find" <<EOF
#!/bin/sh
prev=""; ghost=""
for a in "\$@"; do
  if [ "\$prev" = -mmin ] && [ "\$a" = "-320" ] && [ -n "\${FAKE_FIND_GHOST:-}" ]; then ghost=1; fi
  prev="\$a"
done
$(command -v find) "\$@"
rc=\$?
[ -n "\$ghost" ] && printf '%s\n' "\$FAKE_FIND_GHOST"
exit \$rc
EOF
chmod +x "$FIX/bin/find"
# FAKE_JQ_FAIL=1: the call that totals the token window (the only one with an argument named cutoff) fails
cat > "$FIX/bin/jq" <<EOF
#!/bin/sh
if [ -n "\${FAKE_JQ_FAIL:-}" ]; then
  for a in "\$@"; do
    if [ "\$a" = cutoff ]; then echo "fake jq: refused" >&2; exit 1; fi
  done
fi
exec $(command -v jq) "\$@"
EOF
chmod +x "$FIX/bin/jq"

# one run of the script on $FIX/p: scan "<mode words>" [VAR=val ...]  →  OUT (stdout), ERR (stderr), RC
scan() {
  local mode="$1"; shift
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX/p" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ=America/Sao_Paulo "$@" bash "$SUT" $mode 2>"$FIX/err")
  RC=$?
  ERR=$(cat "$FIX/err")
}
seen() {   # what the run printed, on one line: the fields these cases read, or the raw text when it is not JSON
  local s
  s=$(printf '%s' "$OUT" | jq -c '{window: [.window_5h.messages, .window_5h.input_tokens], limited}' 2>/dev/null | head -c 200)
  [ -n "$s" ] || s="out=$(printf '%s' "$OUT" | tr '\n' ' ' | head -c 100)"
  printf '%s' "$s"
}
errs() { printf '%s' "$ERR" | tr '\n' '|' | head -c 240; }
nwarn() { printf '%s\n' "$ERR" | grep -c -F "$1" || true; }   # how many stderr lines carry <text>
# the WARN this fix adds: names the TOKEN WINDOW and a failed READ (not the listing: that one has its own WARN)
READ_WARN='reading some transcripts for the token window failed'

echo "claude-quota-check — RARO of ga-3e3riqc (bash ${BASH_VERSION%%(*}; jq $(jq --version 2>&1 | head -1))"

# ---------------------------------------------------------------------------
# R1: a transcript that cannot be read is not a window that is empty
# ---------------------------------------------------------------------------
echo "R1 — a transcript of the token window cannot be read"

# a transcript that vanished between the find and the grep: the two that are there are still totalled, ONE WARN says the
# read failed, and nothing else changes (rc 0, the numbers are the ones of the two readable lines)
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl"
scan --json PATH="$FIX/bin:$PATH" FAKE_FIND_GHOST="$FIX/p/gone.jsonl"
if [ "$RC" = 0 ] && [ "$(nwarn "$READ_WARN")" = 1 ] && [ "$(printf '%s\n' "$ERR" | grep -c .)" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.limited == false and .window_5h.messages == 2 and .window_5h.input_tokens == 20 and .window_5h.billable_tokens == 70' >/dev/null 2>&1; then
  ok r-vanish "a listed transcript that is gone: the 2 readable usage lines are still totalled (messages 2, input 20, billable 70), exactly one stderr line, the read WARN; verdict and exit code unchanged"
else bad r-vanish "a listed transcript that is gone: the 2 readable usage lines are still totalled (messages 2, input 20, billable 70), exactly one stderr line, the read WARN; verdict and exit code unchanged" \
  "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the only transcript listed is gone: zeros, and the zeros are NOT a measurement: the WARN says so
fresh
scan --json PATH="$FIX/bin:$PATH" FAKE_FIND_GHOST="$FIX/p/gone.jsonl"
if [ "$RC" = 0 ] && [ "$(nwarn "$READ_WARN")" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.limited == false and .window_5h.messages == 0 and .window_5h.billable_tokens == 0' >/dev/null 2>&1; then
  ok r-all-gone "the only listed transcript is gone: window_5h stays numbers (0), and the read WARN says they are not a measurement"
else bad r-all-gone "the only listed transcript is gone: window_5h stays numbers (0), and the read WARN says they are not a measurement" \
  "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the same, with a REAL permission failure (chmod 000: the file is listed and cannot be opened); skipped when the file is
# still readable (root ignores the mode)
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/locked.jsonl"; chmod 000 "$FIX/p/locked.jsonl"
if [ -r "$FIX/p/locked.jsonl" ]; then
  printf '  - r-chmod: skipped (the file is still readable: running as root?)\n'
else
  scan --json
  if [ "$RC" = 0 ] && [ "$(nwarn "$READ_WARN")" = 1 ] \
     && printf '%s' "$OUT" | jq -e '.limited == false and .window_5h.messages == 1 and .window_5h.input_tokens == 10' >/dev/null 2>&1; then
    ok r-chmod "a transcript chmod 000 inside the window: the readable one is still totalled (messages 1, input 10), one read WARN"
  else bad r-chmod "a transcript chmod 000 inside the window: the readable one is still totalled (messages 1, input 10), one read WARN" \
    "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi
fi
chmod 600 "$FIX/p/locked.jsonl" 2>/dev/null

# the read WARN and the "lines could not be read" WARN are two different defects: both are said, each once
fresh; { usage "$TS1"; usage "$TS2"; printf '{"type":"assistant","timestamp":"%s","message":{"model":"m","usage":{"input_tok' "$TS2"; } > "$FIX/p/a.jsonl"
scan --json PATH="$FIX/bin:$PATH" FAKE_FIND_GHOST="$FIX/p/gone.jsonl"
if [ "$RC" = 0 ] && [ "$(nwarn "$READ_WARN")" = 1 ] && [ "$(nwarn '1 line(s)')" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.window_5h.messages == 2' >/dev/null 2>&1; then
  ok r-both "a gone transcript AND a half-written line: the read WARN and the '1 line(s)' WARN, one each; the 2 clean lines are totalled"
else bad r-both "a gone transcript AND a half-written line: the read WARN and the '1 line(s)' WARN, one each; the 2 clean lines are totalled" \
  "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# ---------------------------------------------------------------------------
# controls: what must NOT warn (they pass before the fix and have to pass after it)
# ---------------------------------------------------------------------------
echo "controls"

# every transcript readable: the exact sums, stderr silent
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 2 and .input_tokens == 20 and .billable_tokens == 70)' >/dev/null 2>&1; then
  ok r-ctl-clean "two readable transcripts: messages 2, input 20, billable 70, stderr silent"
else bad r-ctl-clean "two readable transcripts: messages 2, input 20, billable 70, stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# grep exits 1 for "no match" (a transcript with no usage line): that is an empty window, not a failed read. A fix that
# treated "xargs exit != 0" as a failed read would warn here (xargs exits 123 when a grep exits 1)
fresh; printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n' "$TS1" > "$FIX/p/a.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 0 and .billable_tokens == 0)' >/dev/null 2>&1; then
  ok r-ctl-nomatch "transcripts with no usage line at all (grep exits 1): an empty window, zeros, stderr silent (no match is not a failed read)"
else bad r-ctl-nomatch "transcripts with no usage line at all (grep exits 1): an empty window, zeros, stderr silent (no match is not a failed read)" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# a mix: one transcript with usage and one without in the same batch: grep prints the match, exits 0 for the batch; silent
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n' "$TS1" > "$FIX/p/b.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 1 and .input_tokens == 10)' >/dev/null 2>&1; then
  ok r-ctl-mix "one transcript with a usage line and one without: messages 1, input 10, stderr silent"
else bad r-ctl-mix "one transcript with a usage line and one without: messages 1, input 10, stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the hot path never reads the window: --quiet with an unreadable listing says nothing about it
fresh; usage "$TS1" > "$FIX/p/a.jsonl"
scan --quiet PATH="$FIX/bin:$PATH" FAKE_FIND_GHOST="$FIX/p/gone.jsonl"
if [ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(nwarn "$READ_WARN")" = 0 ]; then
  ok r-ctl-quiet "--quiet never scans the token window: exit 0, no stdout, no read WARN"
else bad r-ctl-quiet "--quiet never scans the token window: exit 0, no stdout, no read WARN" "rc=$RC stderr=[$(errs)] out=[$(printf '%s' "$OUT" | head -c 80)]"; fi

# jq fails on the window (it exits at once, without reading): grep/xargs may die of SIGPIPE, and that is the consumer's
# death, not an unreadable transcript. The ONE stderr line stays the jq WARN, never a second, racy, read WARN
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl"
scan --json PATH="$FIX/bin:$PATH" FAKE_JQ_FAIL=1
if [ "$RC" = 0 ] && [ "$(printf '%s\n' "$ERR" | grep -c .)" = 1 ] && [ "$(nwarn 'could not total the token window')" = 1 ] && [ "$(nwarn "$READ_WARN")" = 0 ]; then
  ok r-ctl-jqfail "jq fails on the window: exactly one stderr line (the 'could not total' WARN), no read WARN from a reader that only lost its consumer"
else bad r-ctl-jqfail "jq fails on the window: exactly one stderr line (the 'could not total' WARN), no read WARN from a reader that only lost its consumer" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):$FAILED"
[ "$FAIL" -eq 0 ]
