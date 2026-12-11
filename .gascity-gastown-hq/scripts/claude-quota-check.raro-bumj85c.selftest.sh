#!/bin/bash
# Selftest for the 2 RARO findings the gate left on ga-bumj85c (bead ga-3e3riqc): claude-quota-check.sh
#
#   F1  scan.files / scan.cut_files and the human "Exhaustion scan:" line said 0 when the LISTING of the transcripts
#       failed (find rc != 0: the projects dir missing or unreadable, a subdirectory it could not enter): the same
#       values as a horizon that really is empty, next to a WARN on stderr and nothing in the report. Failed is not 0:
#       both counts are null (and the human line says it could not count) whenever the listing failed, even when part
#       of it came back; a listing that works and finds nothing stays 0. The verdict and the exit code do not change.
#   F2  Signal B (the token window, window_5h.*) was all-or-nothing and silent: ONE line that mentions "usage" and that
#       `jq -s` cannot take made the whole slurp fail, `2>/dev/null` swallowed it and the window fell back to zeros
#       (measured here with jq 1.7: 2 clean usage lines + 1 bad one = window_5h.messages 0, stderr empty, rc 0). Bad
#       means a half-written last line, a raw NUL byte, and also valid JSON of the wrong shape (a string, an array, a
#       message that is text, a usage that is text, tokens that are text). Now a line costs only itself, the lines
#       that could not be read are counted and named on stderr, and a window that cannot be totalled at all (jq fails)
#       or whose listing failed (find fails) says so on stderr instead of passing for a measurement.
#
# Written to be portable (bash 3.2 syntax, no GNU-only or BSD-only call; measured on Linux with bash 5.2 and 3.2.57,
# NOT on macOS): "now" and every timestamp are LITERALS, the failures are injected with fakes put first in PATH (find,
# jq and date; the real binary does the work), so the cases do not depend on the uid, on directory permissions or on
# the BSD/GNU flavour of date. jq 1.7 rejects a line with a raw NUL byte (it is dropped and counted); other jq versions
# were not measured, so the NUL case only asks that the two clean lines are counted.
# The verdict itself (exit 2) needs BSD date and stays in claude-quota-check.selftest.sh, which only runs on the mini.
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
      CLAUDE_QUOTA_BUDGET_BILLABLE CLAUDE_PROJECTS_DIR FAKE_FIND_FAIL_MMIN FAKE_JQ_FAIL FAKE_CUTOFF

NOW=1781190000                       # 2026-06-11T15:00:00Z, pinned
TS1=2026-06-11T14:59:00.000Z         # NOW-60 s   (inside the 5 h token window)
TS2=2026-06-11T14:58:00.000Z         # NOW-120 s

FIX="$(mktemp -d "${TMPDIR:-/tmp}/quota-raro2.XXXXXX")"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); printf '  ✓ %s: %s\n' "$1" "$2"; }
bad() { FAIL=$((FAIL+1)); FAILED="$FAILED $1"; printf '  ✗ %s: %s\n     %s\n' "$1" "$2" "$3"; }

event()  { printf '{"type":"assistant","isApiErrorMessage":true,"timestamp":"%s","message":{"role":"assistant","content":[{"type":"text","text":"You'"'"'ve hit your session limit · resets 1:00pm (America/Sao_Paulo)"}]}}\n' "$1"; }
# a usage line: input 10, output 20, cache_creation 5, cache_read 1 (so two of them sum to 20 / 40 / 10 / 2, billable 70)
usage()  { printf '{"type":"assistant","timestamp":"%s","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":1}}}\n' "$1"; }
# one line that mentions "usage" and is not a clean usage record, by shape
badline() {
  case "$1" in
    half)        printf '{"type":"assistant","timestamp":"%s","message":{"model":"m","usage":{"input_tok' "$TS2" ;;   # no newline: a write the reader caught half way
    nul)         printf '{"type":"assistant","timestamp":"%s","pad":"a\0b","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":20}}}\n' "$TS2" ;;
    str)         printf '"usage"\n' ;;
    arr)         printf '["usage"]\n' ;;
    msg-str)     printf '{"type":"x","timestamp":"%s","message":"the word \\"usage\\" is text here","k":"usage"}\n' "$TS2" ;;
    msg-arr)     printf '{"type":"x","timestamp":"%s","message":["usage"]}\n' "$TS2" ;;
    usage-str)   printf '{"timestamp":"%s","message":{"usage":"x"}}\n' "$TS2" ;;
    tok-str)     printf '{"timestamp":"%s","message":{"usage":{"input_tokens":"5","output_tokens":1}}}\n' "$TS2" ;;
    key-usage)   printf '{"timestamp":"%s","usage":"x","message":{"role":"user","content":"hi"}}\n' "$TS2" ;;
    null-field)  printf '{"timestamp":"%s","message":{"usage":{"input_tokens":null}}}\n' "$TS2" ;;
    empty-usage) printf '{"timestamp":"%s","message":{"usage":{}}}\n' "$TS2" ;;
  esac
}
fresh() { rm -rf "$FIX/p"; mkdir -p "$FIX/p"; }
# the token window fixture: two clean usage lines and the bad line of <shape>. "none" is the two clean lines in two files
# (a, b), the other shapes add the bad line in a third file z. "half" is ONE file (a): the half-written line has no \n,
# so no other file may follow it in the grep stream (whether BSD grep ends it with a \n was not measured)
win_dir() {
  fresh
  case "$1" in
    half) { usage "$TS1"; usage "$TS2"; badline half; } > "$FIX/p/a.jsonl" ;;
    none) usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl" ;;
    *)    usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl"; badline "$1" > "$FIX/p/z.jsonl" ;;
  esac
}

# the fakes: the real binary does the work, the fake only injects the failure it is asked for
mkfake() {   # mkfake <name> <real path>: the quoted heredoc on stdin becomes $FIX/bin/<name>, @REAL@ = the real binary
  sed "s|@REAL@|$2|g" > "$FIX/bin/$1"
  chmod +x "$FIX/bin/$1"
}
# FAKE_FIND_FAIL_MMIN=N: the listing made with `-mmin -N` prints what the real find prints and THEN exits 1 (a listing
# that came back partial); every other call is the real find. The exhaustion scan lists with -mmin -$CLAUDE_QUOTA_SCAN_MINUTES
# (the cases set 77, so the fake can tell it from the token window, which lists with -mmin -320: a literal of the script).
mkfake find "$(command -v find)" <<'EOF'
#!/bin/sh
prev=""; fail=""
for a in "$@"; do
  if [ "$prev" = -mmin ] && [ "$a" = "-${FAKE_FIND_FAIL_MMIN:-x}" ]; then fail=1; fi
  prev="$a"
done
if [ -n "$fail" ]; then
  @REAL@ "$@"
  echo "fake find: the listing failed after printing" >&2
  exit 1
fi
exec @REAL@ "$@"
EOF
# FAKE_JQ_FAIL=1: the call that totals the token window (the only one with an argument named cutoff) fails
mkfake jq "$(command -v jq)" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_JQ_FAIL:-}" ]; then
  for a in "$@"; do
    if [ "$a" = cutoff ]; then echo "fake jq: refused" >&2; exit 1; fi
  done
fi
exec @REAL@ "$@"
EOF
# FAKE_CUTOFF=<iso>: the `date -u -r <epoch> <format>` call that bounds the token window prints that instant
mkfake date "$(command -v date)" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_CUTOFF:-}" ] && [ "${1:-}" = -u ] && [ "${2:-}" = -r ]; then
  printf '%s\n' "$FAKE_CUTOFF"
  exit 0
fi
exec @REAL@ "$@"
EOF

# one run of the script on $FIX/p: scan "<mode words>" [VAR=val ...]  →  OUT (stdout), ERR (stderr), RC
scan() {
  local mode="$1"; shift
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX/p" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ=America/Sao_Paulo "$@" bash "$SUT" $mode 2>"$FIX/err")
  RC=$?
  ERR=$(cat "$FIX/err")
}
seen() {   # what the run printed, on one line: the fields these cases read, or the raw text when it is not JSON
  local s
  s=$(printf '%s' "$OUT" | jq -c '{scan, burst: .session_burst.count, window: [.window_5h.messages, .window_5h.input_tokens], limited}' 2>/dev/null | head -c 260)
  [ -n "$s" ] || s="out=$(printf '%s' "$OUT" | tr '\n' ' ' | head -c 100)"
  printf '%s' "$s"
}
errs() { printf '%s' "$ERR" | tr '\n' '|' | head -c 200; }
nwarn() { printf '%s\n' "$ERR" | grep -c -F "$1" || true; }   # how many stderr lines carry <text>
# check <id> <description> <jq filter>: rc 0 and the filter true on the --json document in $OUT
check() {
  if [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e "$3" >/dev/null 2>&1; then ok "$1" "$2"
  else bad "$1" "$2" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi
}
# a case made of several runs: multi_begin, then multi_json / multi_text / multi_no_text / multi_cond after each scan, then multi_end
multi_begin()   { MULTI_BAD=""; }
multi_json()    { printf '%s' "$OUT" | jq -e "$2" >/dev/null 2>&1 || MULTI_BAD="$MULTI_BAD [$1: $(seen)]"; }
multi_text()    { printf '%s' "$OUT" | grep -q -F "$2" || MULTI_BAD="$MULTI_BAD [$1: no '$2' in $(printf '%s' "$OUT" | grep -i 'scan' | head -c 120)]"; }
multi_no_text() { if printf '%s' "$OUT" | grep -q -F "$2"; then MULTI_BAD="$MULTI_BAD [$1: found '$2']"; fi; }
multi_cond()    { MULTI_BAD="$MULTI_BAD [$1: rc=$RC stderr=[$(errs)] seen: $(seen)]"; }
multi_end()     { if [ -z "$MULTI_BAD" ]; then ok "$1" "$2"; else bad "$1" "$2" "failed runs:$MULTI_BAD"; fi; }

echo "claude-quota-check — RARO of ga-bumj85c (bash ${BASH_VERSION%%(*}; jq $(jq --version 2>&1 | head -1))"

# ---------------------------------------------------------------------------
# F1: a listing that failed is not a horizon that is empty
# ---------------------------------------------------------------------------
echo "F1 — the listing of the transcripts fails"
# the projects dir does not exist: find exits 1 and prints nothing
scan --json CLAUDE_PROJECTS_DIR="$FIX/none"
if [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '.scan == {files: null, tail_bytes: 131072, cut_files: null} and .limited == false' >/dev/null 2>&1 \
   && [ "$(nwarn 'WARN: listing transcripts under')" = 1 ]; then
  ok l-miss "projects dir missing: scan is {files null, tail_bytes 131072, cut_files null} (not 0), one WARN, verdict and exit code unchanged"
else bad l-miss "projects dir missing: scan is {files null, tail_bytes 131072, cut_files null} (not 0), one WARN, verdict and exit code unchanged" \
  "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# find lists one transcript and THEN exits 1 (what a subdirectory it could not enter looks like; the fake find does it
# without depending on the uid): the count is still unknown, and the event of the transcript that was listed is still
# read (fail-open: the verdict covers what could be listed)
fresh; event "$TS1" > "$FIX/p/a.jsonl"
scan --json CLAUDE_QUOTA_SCAN_MINUTES=77 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL_MMIN=77
if [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '.scan == {files: null, tail_bytes: 131072, cut_files: null} and .session_burst.count == 1 and .limited == false' >/dev/null 2>&1 \
   && [ "$(nwarn 'WARN: listing transcripts under')" = 1 ]; then
  ok l-part "a listing that came back partial: scan counts null (not 1 / 0), the listed transcript is still read (burst.count 1), one WARN"
else bad l-part "a listing that came back partial: scan counts null (not 1 / 0), the listed transcript is still read (burst.count 1), one WARN" \
  "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the human report says it could not count, in the three shapes (missing dir, partial listing, whole-file mode)
multi_begin
scan --human CLAUDE_PROJECTS_DIR="$FIX/none"
multi_text missing 'Exhaustion scan: the transcripts could not be counted'; multi_no_text missing '0 transcript(s)'
scan --human CLAUDE_QUOTA_SCAN_MINUTES=77 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL_MMIN=77
multi_text partial 'Exhaustion scan: the transcripts could not be counted'; multi_no_text partial '1 transcript(s)'
scan --human CLAUDE_PROJECTS_DIR="$FIX/none" CLAUDE_QUOTA_SCAN_ALL=1
multi_text whole 'Exhaustion scan: the transcripts could not be counted'; multi_no_text whole 'whole files read'
multi_end l-human "the human report: 'the transcripts could not be counted' for a missing dir, a partial listing and whole-file mode (never '0 transcript(s)')"

# control: a listing that WORKS and finds nothing is still 0 (null is for failure only), and says nothing on stderr
fresh
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.scan == {files: 0, tail_bytes: 131072, cut_files: 0}' >/dev/null 2>&1; then
  ok l-ctl-empty "an empty projects dir: scan stays {files 0, tail_bytes 131072, cut_files 0}, stderr silent"
else bad l-ctl-empty "an empty projects dir: scan stays {files 0, tail_bytes 131072, cut_files 0}, stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# control: the hot path (--quiet, --line) is the same as before: exit 0, the same stdout, the one WARN of the listing
multi_begin
scan --quiet CLAUDE_PROJECTS_DIR="$FIX/none"
if [ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(nwarn 'WARN: listing transcripts under')" = 1 ] && [ "$(nwarn 'token window')" = 0 ]; then :; else multi_cond quiet; fi
scan --line CLAUDE_PROJECTS_DIR="$FIX/none"
case "$OUT" in "QUOTA: not limited"*) : ;; *) multi_cond line ;; esac
if [ "$RC" = 0 ] && [ "$(nwarn 'WARN: listing transcripts under')" = 1 ] && [ "$(nwarn 'token window')" = 0 ]; then :; else multi_cond line-err; fi
multi_end l-ctl-quiet "--quiet / --line with the projects dir missing: exit 0, the same stdout as before, the one listing WARN and nothing about the token window"

# ---------------------------------------------------------------------------
# F2: the token window (Signal B) survives a bad line and says when it could not read one
# ---------------------------------------------------------------------------
echo "F2 — the token window"
# control: clean lines, the exact sums (hand-derived: 2 x (10, 20, 5, 1); billable = input + output + cache_creation)
win_dir none
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 2 and .input_tokens == 20 and .output_tokens == 40 and .cache_creation_tokens == 10 and .cache_read_tokens == 2 and .billable_tokens == 70)' >/dev/null 2>&1; then
  ok w-ctl "two clean usage lines: messages 2, input 20, output 40, cache_creation 10, cache_read 2, billable 70, stderr silent"
else bad w-ctl "two clean usage lines: messages 2, input 20, output 40, cache_creation 10, cache_read 2, billable 70, stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# control: a usage record with null or missing token fields is a message of zero tokens, not a bad line
win_dir none; { badline null-field; badline empty-usage; } > "$FIX/p/z.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 4 and .input_tokens == 20 and .output_tokens == 40)' >/dev/null 2>&1; then
  ok w-zero "usage records with a null / missing token field count as messages of 0 tokens (messages 4, sums unchanged), stderr silent"
else bad w-zero "usage records with a null / missing token field count as messages of 0 tokens (messages 4, sums unchanged), stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# control: transcripts in the window and not one usage line is a window that is really empty (zeros, silent), not a jq failure
fresh; printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n' "$TS1" > "$FIX/p/a.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ] \
   && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 0 and .input_tokens == 0 and .output_tokens == 0 and .cache_creation_tokens == 0 and .cache_read_tokens == 0 and .billable_tokens == 0)' >/dev/null 2>&1; then
  ok w-empty "transcripts but no usage line at all: messages and all four token sums are 0 (not null), stderr silent (an empty window is not a jq failure)"
else bad w-empty "transcripts but no usage line at all: messages and all four token sums are 0 (not null), stderr silent (an empty window is not a jq failure)" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the half-written last line of a live transcript: the writer was caught in the middle of a line
win_dir half
scan --json
check w-half "a half-written last line: the 2 clean usage lines are still totalled (messages 2, input 20, output 40, cache_creation 10, cache_read 2)" \
  '.window_5h | (.messages == 2 and .input_tokens == 20 and .output_tokens == 40 and .cache_creation_tokens == 10 and .cache_read_tokens == 2)'

# a raw NUL byte inside a line: jq 1.7 drops the line; the case does not depend on that, it asks that the 2 clean ones count
win_dir nul
scan --json
check w-nul "a line with a raw NUL byte: the 2 clean usage lines are still counted (messages >= 2, input >= 20)" '.window_5h | (.messages >= 2 and .input_tokens >= 20)'

# valid JSON of the wrong shape used to take the whole window down too (jq -s: "Cannot index string with string")
multi_begin
for shape in str arr msg-str msg-arr usage-str tok-str; do
  win_dir "$shape"
  scan --json
  if [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '.window_5h | (.messages == 2 and .input_tokens == 20 and .output_tokens == 40)' >/dev/null 2>&1; then :; else multi_cond "$shape"; fi
done
multi_end w-weird "valid JSON of the wrong shape (a string, an array, a message that is text or an array, a usage that is text, a token that is text): the 2 clean lines are still totalled"

# the lines that could not be read are counted and named on stderr, in ONE WARN: 1 line (half-written), then 2 lines (that one and a usage that is text)
multi_begin
win_dir half
scan --json
if [ "$RC" = 0 ] && [ "$(nwarn 'WARN:')" = 1 ] && [ "$(nwarn '1 line(s)')" = 1 ] && [ "$(nwarn 'token window')" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.window_5h.messages == 2 and .limited == false' >/dev/null 2>&1; then :; else multi_cond one-line; fi
win_dir none; { badline usage-str; badline half; } > "$FIX/p/z.jsonl"
scan --json
if [ "$RC" = 0 ] && [ "$(nwarn 'WARN:')" = 1 ] && [ "$(nwarn '2 line(s)')" = 1 ] && [ "$(nwarn 'token window')" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.window_5h.messages == 2 and .limited == false' >/dev/null 2>&1; then :; else multi_cond two-lines; fi
multi_end w-warn "lines that could not be read: one WARN on stderr that says how many (1 line(s), 2 line(s)) and names the token window; verdict, exit code and the 2 clean messages unchanged"

# control: lines that mention "usage" and are NOT usage records, and transcripts with no usage line at all, are no defect: no WARN
win_dir none
{ badline key-usage; badline str; badline arr; badline msg-str; badline msg-arr; } > "$FIX/p/z.jsonl"
printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"hi"}}\n' "$TS1" > "$FIX/p/nousage.jsonl"
scan --json
if [ "$RC" = 0 ] && [ -z "$ERR" ]; then ok w-quiet "lines that are not usage records (usage as a top-level key, a string, an array, a message that is text or an array) and a transcript with no usage line: stderr silent"
else bad w-quiet "lines that are not usage records (usage as a top-level key, a string, an array, a message that is text or an array) and a transcript with no usage line: stderr silent" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# jq itself fails on the window: zeros are all that is left and they must not pass for a measurement
win_dir none
scan --json PATH="$FIX/bin:$PATH" FAKE_JQ_FAIL=1
if [ "$RC" = 0 ] && [ "$(nwarn 'could not total the token window')" = 1 ] && [ "$(printf '%s\n' "$ERR" | grep -c .)" = 1 ] \
   && printf '%s' "$OUT" | jq -e '.limited == false and .window_5h.messages == 0 and .window_5h.billable_tokens == 0' >/dev/null 2>&1; then
  ok w-fallback "jq fails on the token window: exactly one stderr line, the WARN 'could not total the token window'; zeros kept, verdict and exit code unchanged"
else bad w-fallback "jq fails on the token window: exactly one stderr line, the WARN 'could not total the token window'; zeros kept, verdict and exit code unchanged" "rc=$RC stderr=[$(errs)] seen: $(seen)"; fi

# the listing of the token window fails (its own find: -mmin -320, the exhaustion scan's is -mmin -77 here): its own WARN, apart from the exhaustion scan's
multi_begin
win_dir none
scan --json CLAUDE_QUOTA_SCAN_MINUTES=77 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL_MMIN=320
if [ "$RC" = 0 ] && [ "$(nwarn 'listing transcripts for the token window')" = 1 ] && [ "$(nwarn 'listing transcripts under')" = 0 ] \
   && printf '%s' "$OUT" | jq -e '.window_5h.messages == 2 and .scan == {files: 2, tail_bytes: 131072, cut_files: 0}' >/dev/null 2>&1; then :; else multi_cond window-only; fi
scan --json CLAUDE_PROJECTS_DIR="$FIX/none"
if [ "$RC" = 0 ] && [ "$(nwarn 'listing transcripts for the token window')" = 1 ] && [ "$(nwarn 'listing transcripts under')" = 1 ]; then :; else multi_cond both; fi
scan --quiet CLAUDE_QUOTA_SCAN_MINUTES=77 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL_MMIN=320
if [ "$RC" = 0 ] && [ -z "$ERR" ]; then :; else multi_cond quiet; fi
multi_end w-list "the window's own listing fails: its WARN names the token window, the exhaustion scan's counts stay known; a missing dir warns twice; --quiet never lists the window"

# control: the 5 h cut-off is kept (the date call that bounds the window is faked to a literal instant; a line AT the cut-off counts)
win_dir none
scan --json PATH="$FIX/bin:$PATH" FAKE_CUTOFF="$TS1"
check w-cut "a cut-off at 14:59:00: only the line at/after it is counted (messages 1, input 10)" '.window_5h | (.messages == 1 and .input_tokens == 10)'

echo
echo "RESULT: $PASS passed, $FAIL failed"
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):$FAILED"
[ "$FAIL" -eq 0 ]
