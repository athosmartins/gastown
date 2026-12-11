#!/bin/bash
# Selftest for the 2 RARO findings the gate left on ga-u8mwppv (bead ga-bumj85c): claude-quota-check.sh
#
#   R1  one grep stage serves ALL the files of the tail stream. A raw NUL byte in any transcript made grep treat the
#       stream as binary and drop the event lines of the OTHER files: no WARN, exit code 0, verdict "not limited"
#       (measured with GNU grep 3.11 in both file orders; the gate reviewer saw BSD grep print "Binary file (standard
#       input) matches"). The class is every grep that reads transcript bytes: the three of exhaust_lines (a NUL line
#       that gets past the first one flips the second) and the one of scan_window.
#   R2  an event followed by more than CLAUDE_QUOTA_TAIL_BYTES in the same file is not read, and the files the cap
#       cut were counted nowhere. --json now carries scan.{files,tail_bytes,cut_files} (cut_files is null when the
#       count could not be made: failed is not 0) and the human report says it; a clean scan stays silent on stderr.
#
# Written to be portable (bash 3.2 syntax, no GNU-only or BSD-only call; measured on Linux with bash 5.2 and 3.2.57,
# NOT on macOS): "now" and every event timestamp are LITERALS, so no date call of this file depends on the BSD/GNU
# flavour, and the observables are the ones that move on both: session_burst.count (how many session-limit events the
# scan READ), window_5h.messages and scan.* of --json. The verdict itself (exit 2) needs BSD date and stays in
# claude-quota-check.selftest.sh, which only runs on the mini (hetzner-mac-only.hq.txt).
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
      CLAUDE_QUOTA_BUDGET_BILLABLE CLAUDE_PROJECTS_DIR FAKE_FIND_LOG FAKE_FIND_FAIL

NOW=1781190000                       # 2026-06-11T15:00:00Z, pinned
TS1=2026-06-11T14:59:00.000Z         # NOW-60 s   (inside the 300 s burst window and the 5 h token window)
TS2=2026-06-11T14:58:00.000Z         # NOW-120 s

FIX="$(mktemp -d "${TMPDIR:-/tmp}/quota-raro.XXXXXX")"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); printf '  ✓ %s: %s\n' "$1" "$2"; }
bad() { FAIL=$((FAIL+1)); FAILED="$FAILED $1"; printf '  ✗ %s: %s\n     %s\n' "$1" "$2" "$3"; }

event()  { printf '{"type":"assistant","isApiErrorMessage":true,"timestamp":"%s","message":{"role":"assistant","content":[{"type":"text","text":"You'"'"'ve hit your session limit · resets 1:00pm (America/Sao_Paulo)"}]}}\n' "$1"; }
# the same event with a raw NUL inside the line: corrupt JSON, but it still mentions "hit your" and isApiErrorMessage
event_nul() { printf '{"type":"assistant","isApiErrorMessage":true,"timestamp":"%s","pad":"a\0b","message":{"role":"assistant","content":[{"type":"text","text":"You'"'"'ve hit your session limit · resets 1:00pm (America/Sao_Paulo)"}]}}\n' "$1"; }
usage()  { printf '{"type":"assistant","timestamp":"%s","message":{"model":"m","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":1}}}\n' "$1"; }
junk_nul() { printf 'junk\0junk\n'; }
fill()   { head -c "$1" /dev/zero | tr '\0' x; }   # N bytes of x, no newline
fresh()  { rm -rf "$FIX/p"; mkdir -p "$FIX/p"; }
# the cut fixture: with a cap of 4096, the 10000- and 4097-byte files are cut; the 4096- and 100-byte ones are read whole
mkcut()  { fresh; fill 10000 > "$FIX/p/big.jsonl"; fill 4097 > "$FIX/p/over.jsonl"; fill 4096 > "$FIX/p/exact.jsonl"; fill 100 > "$FIX/p/small.jsonl"; }

# one run of the script on $FIX/p: scan "<mode words>" [VAR=val ...]  →  OUT (stdout), ERR (stderr), RC
scan() {
  local mode="$1"; shift
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX/p" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ=America/Sao_Paulo "$@" bash "$SUT" $mode 2>"$FIX/err")
  RC=$?
  ERR=$(cat "$FIX/err")
}
seen() { printf '%s' "$OUT" | jq -c '{burst: .session_burst.count, window_messages: .window_5h.messages, limited, scan}' 2>/dev/null | head -c 240; }
# check <id> <description> <jq filter>: the filter must be true on the --json document in $OUT
check() {
  if printf '%s' "$OUT" | jq -e "$3" >/dev/null 2>&1; then ok "$1" "$2"
  else bad "$1" "$2" "rc=$RC stderr=[$(printf '%s' "$ERR" | head -c 120)] seen: $(seen)"; fi
}
# a case made of several runs: multi_begin, then multi_json / multi_text after each scan, then multi_end <id> <description>
multi_begin() { MULTI_BAD=""; }
multi_json()  { printf '%s' "$OUT" | jq -e "$2" >/dev/null 2>&1 || MULTI_BAD="$MULTI_BAD [$1: $(printf '%s' "$OUT" | jq -c .scan 2>/dev/null | head -c 90)]"; }
multi_text()  { printf '%s' "$OUT" | grep -q -F "$2" || MULTI_BAD="$MULTI_BAD [$1: no '$2' in $(printf '%s' "$OUT" | grep -i 'scan' | head -c 120)]"; }
multi_end()   { if [ -z "$MULTI_BAD" ]; then ok "$1" "$2"; else bad "$1" "$2" "failed runs:$MULTI_BAD"; fi; }

echo "claude-quota-check — RARO of ga-u8mwppv (bash ${BASH_VERSION%%(*}; $(grep --version 2>&1 | head -1 | cut -c1-60))"

# ---------------------------------------------------------------------------
# R1: a NUL byte in a transcript must not hide the events of the others.
#     Default scan = tail | grep | grep | jq over ONE stream; SCAN_ALL=1 = a grep per batch of files.
# ---------------------------------------------------------------------------
echo "R1 — NUL bytes in transcripts"
fresh; event "$TS1" > "$FIX/p/a.jsonl"; event "$TS2" > "$FIX/p/b.jsonl"
scan --json
check n-ctl "no NUL: both events are read (burst.count 2)" '.session_burst.count == 2'

# the finding itself: a transcript with only a corrupt line, next to two clean ones with an event each
fresh; event "$TS1" > "$FIX/p/a.jsonl"; event "$TS2" > "$FIX/p/b.jsonl"; junk_nul > "$FIX/p/z-nul.jsonl"
scan --json
check n-junk "a NUL-only transcript does not hide the events of the clean ones (burst.count 2)" '.session_burst.count == 2'

# the NUL file holds an event of its own, on a clean line
fresh; event "$TS1" > "$FIX/p/a.jsonl"; { junk_nul; event "$TS2"; } > "$FIX/p/z-nul.jsonl"
scan --json
check n-own "a transcript with a NUL AND a clean event line: both events are read (burst.count 2)" '.session_burst.count == 2'

# the NUL sits inside an event line: it gets past the first grep (mentions "hit your") and must not flip the second
fresh; event "$TS1" > "$FIX/p/a.jsonl"; event "$TS2" > "$FIX/p/b.jsonl"; event_nul "$TS2" > "$FIX/p/z-nul.jsonl"
scan --json
check n-evt "a corrupt event line with a NUL inside does not hide the clean events (burst.count 2)" '.session_burst.count == 2'

# whole-file branch (a grep per batch): the NUL file loses only itself... unless its clean event line is read as text
fresh; event "$TS1" > "$FIX/p/a.jsonl"; { junk_nul; event "$TS2"; } > "$FIX/p/z-nul.jsonl"
scan --json CLAUDE_QUOTA_SCAN_ALL=1
check a-own "SCAN_ALL=1: the clean event line of a transcript that also has a NUL is read (burst.count 2)" '.session_burst.count == 2'

fresh; event "$TS1" > "$FIX/p/a.jsonl"; event_nul "$TS2" > "$FIX/p/z-nul.jsonl"
scan --json CLAUDE_QUOTA_SCAN_ALL=1
check a-evt "SCAN_ALL=1: the corrupt event line does not hide the clean event (burst.count 1, only the clean one parses)" '.session_burst.count == 1'

# the token window (Signal B) has its own grep over the same bytes
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; usage "$TS2" > "$FIX/p/b.jsonl"
scan --json
check w-ctl "no NUL: both usage lines are summed (window_5h.messages 2)" '.window_5h.messages == 2'
fresh; usage "$TS1" > "$FIX/p/a.jsonl"; { junk_nul; usage "$TS2"; } > "$FIX/p/z-nul.jsonl"
scan --json
check w-nul "a transcript with a NUL still counts its clean usage line (window_5h.messages 2)" '.window_5h.messages == 2'

# ---------------------------------------------------------------------------
# R2: the files the tail cap cuts are counted and reported
# ---------------------------------------------------------------------------
echo "R2 — files cut by the tail cap"
mkcut
scan --json CLAUDE_QUOTA_TAIL_BYTES=4096
check c-scan "cap 4096: scan is exactly {files 4, tail_bytes 4096, cut_files 2} (10000 and 4097 bytes cut; 4096 and 100 read whole)" \
  '.scan == {files: 4, tail_bytes: 4096, cut_files: 2}'
scan --json CLAUDE_QUOTA_TAIL_BYTES=4096 CLAUDE_QUOTA_XARGS_FILES=1
check c-batch "one file per tail call (XARGS_FILES=1): the count still covers every batch" '.scan == {files: 4, tail_bytes: 4096, cut_files: 2}'

# stderr stays silent for a routine cut, in --json and --quiet (the clean-scan contract of case 10j of the sibling selftest)
scan --json CLAUDE_QUOTA_TAIL_BYTES=4096; E1="$ERR"
scan --quiet CLAUDE_QUOTA_TAIL_BYTES=4096; E2="$ERR"; RC2=$RC
if [ -z "$E1" ] && [ -z "$E2" ] && [ "$RC2" = 0 ]; then ok c-silent "cut files do not warn on stderr (--json and --quiet silent, exit 0)"
else bad c-silent "cut files do not warn on stderr" "json stderr=[$(printf '%s' "$E1" | head -c 100)] quiet rc=$RC2 stderr=[$(printf '%s' "$E2" | head -c 100)]"; fi

# the default cap is 128 KB (131072 bytes: a file of exactly that size is read whole)
fresh; fill 200000 > "$FIX/p/big.jsonl"; fill 131072 > "$FIX/p/exact.jsonl"; fill 100 > "$FIX/p/small.jsonl"
scan --json
check c-dflt "default cap 131072: only the 200000-byte file is cut" '.scan == {files: 3, tail_bytes: 131072, cut_files: 1}'

# modes that read whole files: nothing is cut, and the cap in the report is 0
multi_begin
scan --json CLAUDE_QUOTA_SCAN_ALL=1;     multi_json SCAN_ALL '.scan == {files: 3, tail_bytes: 0, cut_files: 0}'
scan "--json --deep";                    multi_json deep     '.scan == {files: 3, tail_bytes: 0, cut_files: 0}'
scan --json CLAUDE_QUOTA_TAIL_BYTES=0;   multi_json cap-0    '.scan == {files: 3, tail_bytes: 0, cut_files: 0}'
multi_end c-whole "whole-file modes (SCAN_ALL=1, --deep, an explicit cap of 0): tail_bytes 0, cut_files 0"

# the cap as the caller writes it: leading zeros are still the number (the JSON stays valid), a typo falls back to the
# default (never to a smaller cap), and an explicit cap beats --deep
mkcut
multi_begin
scan --json CLAUDE_QUOTA_TAIL_BYTES=004096;       multi_json leading-zeros '.scan == {files: 4, tail_bytes: 4096, cut_files: 2}'
scan --json CLAUDE_QUOTA_TAIL_BYTES=abc;          multi_json not-a-number  '.scan == {files: 4, tail_bytes: 131072, cut_files: 0}'
scan "--json --deep" CLAUDE_QUOTA_TAIL_BYTES=4096; multi_json deep-and-cap '.scan == {files: 4, tail_bytes: 4096, cut_files: 2}'
multi_end c-env "the cap env: 004096 reads as 4096, abc falls back to 131072, an explicit 4096 beats --deep"

# nothing cut is 0, not 1 (an empty list of cut files is still one empty line), and no file at all still reports the cap
multi_begin
fresh; scan --json;                                                      multi_json no-files '.scan == {files: 0, tail_bytes: 131072, cut_files: 0}'
fresh; fill 100 > "$FIX/p/a.jsonl"; fill 4096 > "$FIX/p/b.jsonl"; scan --json CLAUDE_QUOTA_TAIL_BYTES=4096
multi_json none-cut '.scan == {files: 2, tail_bytes: 4096, cut_files: 0}'
multi_end c-zerocut "no file in the horizon, or no file above the cap: cut_files 0"

# a failed count is NOT zero: cut_files null, a WARN, and nothing else changes (verdict, exit code, files, cap).
# The fake find refuses only the `-size` call the count makes and logs every such call (FAKE_FIND_LOG).
{
  printf '#!/bin/sh\n'
  printf 'for a in "$@"; do\n'
  printf '  if [ "$a" = -size ]; then\n'
  printf '    [ -z "${FAKE_FIND_LOG:-}" ] || echo size >> "$FAKE_FIND_LOG"\n'
  printf '    [ -z "${FAKE_FIND_FAIL:-}" ] || { echo "fake find: -size refused" >&2; exit 1; }\n'
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %s "$@"\n' "$(command -v find)"
} > "$FIX/bin/find"
chmod +x "$FIX/bin/find"
mkcut
scan --json CLAUDE_QUOTA_TAIL_BYTES=4096 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL=1
if printf '%s' "$OUT" | jq -e '.scan == {files: 4, tail_bytes: 4096, cut_files: null} and .limited == false' >/dev/null 2>&1 \
   && printf '%s' "$ERR" | grep -q 'WARN: could not count' && ! printf '%s' "$ERR" | grep -q 'fake find' && [ "$RC" = 0 ]; then
  ok c-null "the count fails: cut_files is null (not 0), files and cap still reported, one WARN on stderr, verdict and exit code unchanged"
else bad c-null "the count fails: cut_files is null (not 0), a WARN, nothing else changes" "rc=$RC stderr=[$(printf '%s' "$ERR" | head -c 200)] seen: $(seen)"; fi

# the hot path (--quiet, the dispatchers' 15 s probe, and --line) never pays for a number nobody prints
: > "$FIX/find.log"
scan --json CLAUDE_QUOTA_TAIL_BYTES=4096 PATH="$FIX/bin:$PATH" FAKE_FIND_LOG="$FIX/find.log"; J=$(grep -c size "$FIX/find.log" || true)
: > "$FIX/find.log"
scan --quiet CLAUDE_QUOTA_TAIL_BYTES=4096 PATH="$FIX/bin:$PATH" FAKE_FIND_LOG="$FIX/find.log"; Q=$(grep -c size "$FIX/find.log" || true)
scan --line CLAUDE_QUOTA_TAIL_BYTES=4096 PATH="$FIX/bin:$PATH" FAKE_FIND_LOG="$FIX/find.log"; L=$(grep -c size "$FIX/find.log" || true)
if [ "$J" -ge 1 ] && [ "$Q" = 0 ] && [ "$L" = 0 ]; then ok c-quiet "the count runs for --json ($J call) and not for --quiet / --line"
else bad c-quiet "the count runs for --json and not for --quiet / --line" "json size-calls=$J quiet=$Q line=$L (want >=1, 0, 0)"; fi

# the human report says it too, in each of its three forms
multi_begin
scan --human CLAUDE_QUOTA_TAIL_BYTES=4096;                                   multi_text cut '4 transcript(s); tail cap 4096 bytes; 2 larger than the cap'
scan --human CLAUDE_QUOTA_SCAN_ALL=1;                                        multi_text whole 'whole files read (no tail cap)'
scan --human CLAUDE_QUOTA_TAIL_BYTES=4096 PATH="$FIX/bin:$PATH" FAKE_FIND_FAIL=1; multi_text unknown 'could not be counted'
multi_end c-human "the human report names the scan: the count, whole files, or that the count could not be made"

echo
echo "RESULT: $PASS passed, $FAIL failed"
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):$FAILED"
[ "$FAIL" -eq 0 ]
