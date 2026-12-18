#!/usr/bin/env bash
# gate-review-task.lib.sh — the ONE place that decides what a gate reviewer is shown (ga-gnr3tw).
#
# Sourced by quality-gate-dispatcher.sh (the live gate) and by pre-gate-review.sh (the builder's
# self-review before /gate-done). It exists so the builder can run the reviewer's own lens on its own
# diff without a second copy of the prompt: a copy drifts, and a builder that passes a stale copy learns
# nothing about what the gate will say. Everything the reviewer JUDGES BY lives here:
#   gate_reviewer_lens        the per-index lens text
#   gate_diff_summary         the one-line --stat summary
#   gate_build_diff_payload   the diff text + the header that says how much of it is shown
#   gate_render_review_task   the task prompt itself
# Only the last block of the prompt differs between callers: where the verdict goes (a verdict bead for
# the gate, plain text for the builder). That is the `verdict_mode` argument; the judging text above it is
# shared byte for byte.
#
# Contract: pure functions — stdout, plus the two globals gate_build_diff_payload documents. No bd, no gc,
# no network. Safe under `set -euo pipefail` (every positional read is ${N:-}) and under /bin/bash 3.2.
#
# Two OPTIONAL pieces are appended by the gate only (E5, ga-syxaki): ${GATE_E5_COV_RULES} (a paragraph asking the reviewer to
# list what it examined) and ${GATE_E5_COV_PASS_LINE} (the matching line of the PASS template). Both are read as ${VAR:-} and are
# set ONLY by gate-e5-second-reviewer.lib.sh (gate_e5_task_vars) inside the dispatcher while the E5 flag is on — a builder running
# pre-gate-review.sh never sets them, so the builder text and the flag-off gate text are byte-identical to before.
#
# A THIRD optional piece (ga-xm1jfl): gate_test_wrapper_rules <gc_city> prints the TEST WRAPPER paragraph that sends the reviewer's
# directed test runs through scripts/gate-pytest.sh (MBP when healthy, local otherwise). It prints NOTHING unless gc_city is given
# (the gate, never the builder's text mode), the MBP offload flag is on, the wrapper is executable and .gc/gate-pytest.off is absent —
# so with the switch off the task is byte-identical to before. It only tests files; no bd, no gc, no network.
#
# A FOURTH optional piece (ga-075h15): gate_hq_selftest_rules <gc_city> prints the HQ SELFTESTS paragraph that sends the heavy
# scripts/*.selftest.sh batteries of the HQ tree to the Linux test server through scripts/mbp-run.sh --repo hq. Same contract as the
# TEST WRAPPER: nothing unless gc_city is given (the gate, never the builder text mode), the node flag is on, the script is executable
# and .gc/gate-hq-selftest.off is absent, so with the switch off the task is byte-identical to before. It is appended right after the
# TEST WRAPPER paragraph and, like it, the task-rapida body does not carry it.
#
# ONE optional switch picks the judging text (ga-dzzqvw): ${GATE_REVIEW_PROMPT_MODE:-}. "task-rapida" renders the short body of the fast
# lane for a small task; empty, unset or any other value renders the full body below, byte for byte as before. Only the gate sets it
# (from the task-rapida lane decision); the builder pre-gate run never does. The short body does not carry the TEST WRAPPER paragraph: it
# sends the reviewer to run at most the tests the diff itself adds or changes, so there is no battery to offload.
#
# A FIFTH piece (ga-mw5gdyu.5): the CLOSED root-class vocabulary. gate_root_class_task_block prints the block of the verdict tail that asks for
# one root-class:<class> per blocking issue. It is EMBEDDED here on purpose: what a reviewer is asked must not depend on a sibling file or an
# interpreter at render time (the E5 selftest renders this lib from a copy elsewhere, and a python that fails for a moment would drop the rule from
# the task). The list the gate VALIDATES against lives in gate-root-class.py, and gate-root-class.selftest.sh fails if the two texts differ.
# gate_root_class_apply is the gate's audit of what came back. apply is the one function here that is NOT pure: it rewrites FAIL_REASONS and sets
# GATE_ROOT_CLASS_JSON, and only the dispatcher calls it; it is the only part that needs python.
#
# Editing the prompt text below changes what every reviewer is told, and what the builder rehearses against. Keep the
# prose free of apostrophes: while this text sat inside a command substitution in the dispatcher, one stray apostrophe
# made /bin/bash 3.2 misparse the whole file and the gate spawned no reviewer for ~3h (ga-6aj348). It no longer sits in a
# command substitution, but gate-6aj348-recall-bar.selftest.sh still enforces zero apostrophes here — a cheap invariant
# that keeps this text safe to inline again. Re-run gate-6aj348-recall-bar.selftest.sh and pre-gate-review.selftest.sh.

# gate_reviewer_lens <index> — prints the lens for reviewer <index> (1..3); prints nothing for any other index.
gate_reviewer_lens() {
  local _lens=""
  case "${1:-}" in
    1) _lens="CORRECTNESS: focus on logic errors, edge cases, off-by-one bugs, null/empty handling, error propagation, and incorrect assumptions. Be adversarial. (The ga-p5q3 third-state check now lives in the reviewer prompt template as a MANDATORY dimension for ALL lenses — ga-31ac, mila-wa. Do not duplicate it here: saying it twice dilutes both.)" ;;
    2) _lens="SECURITY & ROBUSTNESS: focus on injection risks, unsafe eval/exec, credentials in code, path traversal, race conditions, resource leaks, and missing input validation." ;;
    3) _lens="DESIGN & MAINTAINABILITY: focus on architectural concerns, code duplication, missing tests, test quality, unclear naming, violation of existing conventions, and tech debt introduced." ;;
  esac
  printf '%s' "$_lens"
}

# gate_diff_summary <git_fn> <base_ref> <head_ref> — the --stat tail the reviewer sees under DIFF SUMMARY.
# <git_fn> is the caller's git runner (`git_rig` in the dispatcher, plain `git` for the builder).
gate_diff_summary() {
  local _git_fn="${1:-}" _base="${2:-}" _head="${3:-}"
  "$_git_fn" diff --stat "$_base...$_head" 2>/dev/null | tail -5 | tr '\n' ' ' | cut -c1-300 || true
}

# gate_build_diff_payload <git_fn> <base_ref> <head_ref> <changed_files> <file_count> <budget> <escape_hatch_cmd>
#   Sets the globals DIFF_FULL and DIFF_HEADER (and DIFF_RAW_TOTAL_LINES) that gate_render_review_task embeds.
#   ga-p4g6: the old `head -2000` truncation sliced through diff hunks mid-file AND the header unconditionally
#   said "FULL DIFF (first 2000 lines)" — "full" and "silently truncated at 45%" rendered as IDENTICAL text,
#   so a reviewer trusting the header had no way to know 9 of 20 changed files (including the one with the
#   real bug) were never shown. Measured: 14% of live branches (3/21 sampled) truncated silently; the worst
#   cases showed reviewers as little as 25-38% of the actual change.
#   Fix: capture the full diff ONCE; if it exceeds the budget, rebuild it by walking <changed_files> in order
#   and including each file's diff WHOLE — stopping before the file that would blow the budget, never inside
#   one. The header then states real numbers and names every omitted file, so "I reviewed the change" and
#   "I reviewed part of the change" can no longer produce the same text.
#   Note: "|| true" suppresses SIGPIPE (exit 141) if a downstream consumer of this output truncates under
#   pipefail — kept from the original for parity.
#   Per-file diffs use the pathspec ":(top,literal)<path>". `git diff --name-only` prints ROOT-relative names, but a plain
#   pathspec is resolved against the runner's cwd, and the gascity rig runs git from `.gascity-gastown-hq/`, a SUBDIRECTORY
#   of the toplevel: there every per-file diff came back EMPTY (measured: 0 lines, versus 104 from the toplevel), so the
#   reviewer read "PARTIAL DIFF — showing N of N files" over a blank body. `:(top)` makes the name mean the same thing from
#   any cwd (the gate's subdirectory and the builder's toplevel then render the same payload) and `literal` keeps a name
#   containing * or [ from being read as a glob. A file whose per-file diff still comes back empty is listed as omitted, never
#   counted as shown: an empty answer is not the same thing as "shown, and there was nothing to see".
#   ga-5w2gpw (E6 item d): "whole" is decided by TWO ceilings, lines AND bytes. The line budget (arg 6, default 6000) and
#   GATE_DIFF_BYTE_BUDGET (env, default 400000, 0 = no byte ceiling). Measured on the E4 dataset (182 partial runs of 2,628):
#   median 2,837 diff lines, p90 6,476, max 13,607: the old 2000 default cut ordinary diffs, and 89% fit in 6000 lines. But the
#   task travels as ONE command-line argument (macOS ARG_MAX is 1,048,576 bytes for args + env) and fills the reviewer context,
#   both BYTES: stored tasks reach 193 KB at 2,003 lines and dense diffs run 450 B/line, so 6000 lines alone could hand one
#   reviewer 900 KB. A diff over either ceiling is coverage=partial; the header names the bytes when they tripped it. A single
#   file over a ceiling is still shown whole (first-file rule below): coverage=partial with nothing omitted, complete but too
#   large to hand over, which the gate treats like any partial. DIFF_RAW_TOTAL_BYTES is the byte length of the whole diff;
#   DIFF_LIMIT_LINES / DIFF_LIMIT_BYTES are the ceilings applied (a garbage value falls back to the default, never to "no ceiling").
#   COVERAGE, for the caller that has to act on it (the header above is prose for the reviewer; these are for code). Three
#   states, because "the reviewer was shown all of it", "shown part of it" and "we cannot tell" must not read the same:
#     DIFF_COVERAGE      full     the whole diff is in the payload (within BOTH ceilings, and it has text)
#                        partial  over a ceiling: DIFF_SHOWN_FILES of the file_count files are in it, DIFF_SHOWN_LINES of the
#                                 DIFF_RAW_TOTAL_LINES lines; DIFF_OMITTED_LIST names the rest (one "  - <file>" per line)
#                        unknown  the whole-diff read came back empty (see KNOWN LIMIT): "shown in full" would be a guess
#     DIFF_SHOWN_FILES / DIFF_SHOWN_LINES / DIFF_OMITTED_LIST as above (0 / 0 / "" for full and unknown).
#   They are reset on entry, so a builder that never ran cannot leave the previous call's answer behind.
#   KNOWN LIMIT (moved verbatim from the dispatcher, not introduced here): the whole-diff call below is `|| true`, so a
#   `git diff` that FAILS reads as an empty diff and renders "FULL DIFF (complete - 0 lines across N file(s), nothing omitted)"
#   over a blank body: a failed read and an empty diff look the same. The promise above holds for a diff that was read, not
#   for one that could not be. A caller that already holds a non-empty file list can tell the two apart from
#   DIFF_RAW_TOTAL_LINES = 0 and should refuse to review: pre-gate-review.sh does (reason diff-text-empty), and so does the
#   gate dispatcher's Step 5c (ga-5w2gpw), which parks anything but coverage=full (bar a diff git itself confirms empty).
gate_build_diff_payload() {
  local _git_fn="${1:-}" _base="${2:-}" _head="${3:-}" _changed_files="${4:-}"
  local _file_count="${5:-0}" _budget="${6:-6000}" _escape_hatch_cmd="${7:-}"
  local _byte_budget="${GATE_DIFF_BYTE_BUDGET:-400000}"
  local DIFF_RAW="" _df="" _FILE_DIFF="" _FILE_DIFF_LINES=0 _FILE_DIFF_BYTES=0
  local _DIFF_SHOWN_LINES=0 _DIFF_SHOWN_BYTES=0 _DIFF_SHOWN_FILES=0 DIFF_OMITTED_FILES=""
  local _over=0 _over_bytes=0 _fits=1 _scope="" _counts_ok=1 _sz_ok=1
  case "$_budget" in ''|*[!0-9]*) _budget=6000 ;; esac
  case "$_byte_budget" in ''|*[!0-9]*) _byte_budget=400000 ;; esac
  DIFF_COVERAGE="unknown"; DIFF_SHOWN_FILES=0; DIFF_SHOWN_LINES=0; DIFF_OMITTED_LIST=""
  DIFF_LIMIT_LINES="$_budget"; DIFF_LIMIT_BYTES="$_byte_budget"

  DIFF_RAW=$("$_git_fn" diff "$_base...$_head" 2>/dev/null || true)
  if [ -z "$DIFF_RAW" ]; then
    DIFF_RAW_TOTAL_LINES=0
    DIFF_RAW_TOTAL_BYTES=0
  else
    DIFF_RAW_TOTAL_LINES=$(printf '%s\n' "$DIFF_RAW" | wc -l | tr -d ' ')
    DIFF_RAW_TOTAL_BYTES=$(printf '%s\n' "$DIFF_RAW" | wc -c | tr -d ' ')
  fi

  # A count that did not come back as a number is NOT "within budget". The old check was `[ lines -le budget ]`, which failed
  # CLOSED: a garbage count made `[` error and the code fell into the partial branch. Flipped to `-gt` the same garbage would
  # read as "not over" and hand a reviewer a payload nobody measured — so the numbers are validated first, and a bad one is
  # over (partial, which the gate parks), never whole.
  _counts_ok=1
  case "$DIFF_RAW_TOTAL_LINES" in ''|*[!0-9]*) _counts_ok=0 ;; esac
  case "$DIFF_RAW_TOTAL_BYTES" in ''|*[!0-9]*) _counts_ok=0 ;; esac
  if [ "$_counts_ok" = "0" ]; then
    _over=1
  else
    if [ "$DIFF_RAW_TOTAL_LINES" -gt "$_budget" ]; then _over=1; fi
    if [ "$_byte_budget" -gt 0 ] && [ "$DIFF_RAW_TOTAL_BYTES" -gt "$_byte_budget" ]; then _over=1; _over_bytes=1; fi
  fi

  if [ "$_over" = "0" ]; then
    DIFF_FULL="$DIFF_RAW"
    DIFF_HEADER="FULL DIFF (complete — $DIFF_RAW_TOTAL_LINES lines across $_file_count file(s), nothing omitted):"
    # An empty read is not "the whole diff was shown" (KNOWN LIMIT above): only a diff that HAS text is full coverage.
    if [ "$DIFF_RAW_TOTAL_LINES" -gt 0 ]; then DIFF_COVERAGE="full"; DIFF_SHOWN_FILES="$_file_count"; DIFF_SHOWN_LINES="$DIFF_RAW_TOTAL_LINES"; fi
  else
    DIFF_FULL=""
    while IFS= read -r _df; do
      [ -z "$_df" ] && continue
      _FILE_DIFF=$("$_git_fn" diff "$_base...$_head" -- ":(top,literal)$_df" 2>/dev/null || true)
      if [ -z "$_FILE_DIFF" ]; then
        DIFF_OMITTED_FILES="${DIFF_OMITTED_FILES}  - ${_df} (its per-file diff came back empty - not shown)
"
        continue
      fi
      _FILE_DIFF_LINES=$(printf '%s\n' "$_FILE_DIFF" | wc -l | tr -d ' ')
      _FILE_DIFF_BYTES=$(printf '%s\n' "$_FILE_DIFF" | wc -c | tr -d ' ')
      # Same rule as an empty per-file diff: a file whose size did not come back as a number cannot be placed, so it is listed
      # as omitted and never counted as shown (and arithmetic on a non-number would abort a `set -u` caller, the dispatcher).
      _sz_ok=1
      case "$_FILE_DIFF_LINES" in ''|*[!0-9]*) _sz_ok=0 ;; esac
      case "$_FILE_DIFF_BYTES" in ''|*[!0-9]*) _sz_ok=0 ;; esac
      if [ "$_sz_ok" = "0" ]; then
        DIFF_OMITTED_FILES="${DIFF_OMITTED_FILES}  - ${_df} (its size could not be measured - not shown)
"
        continue
      fi
      _fits=1
      if [ $((_DIFF_SHOWN_LINES + _FILE_DIFF_LINES)) -gt "$_budget" ]; then _fits=0; fi
      if [ "$_byte_budget" -gt 0 ] && [ $((_DIFF_SHOWN_BYTES + _FILE_DIFF_BYTES)) -gt "$_byte_budget" ]; then _fits=0; fi
      # Always take at least the first file whole (even if it alone exceeds the
      # budget) — one complete file beats zero, and this still never cuts a hunk.
      if [ "$_fits" = "1" ] || [ "$_DIFF_SHOWN_FILES" = "0" ]; then
        DIFF_FULL="${DIFF_FULL}${_FILE_DIFF}
"
        _DIFF_SHOWN_LINES=$((_DIFF_SHOWN_LINES + _FILE_DIFF_LINES))
        _DIFF_SHOWN_BYTES=$((_DIFF_SHOWN_BYTES + _FILE_DIFF_BYTES))
        _DIFF_SHOWN_FILES=$((_DIFF_SHOWN_FILES + 1))
      else
        DIFF_OMITTED_FILES="${DIFF_OMITTED_FILES}  - ${_df}
"
      fi
    done <<< "$_changed_files"

    # The wording of a LINE-driven partial is unchanged; bytes are named only when the byte ceiling is part of the reason.
    _scope="$_DIFF_SHOWN_LINES of $DIFF_RAW_TOTAL_LINES total diff lines"
    if [ "$_over_bytes" = "1" ]; then _scope="$_scope, $_DIFF_SHOWN_BYTES of $DIFF_RAW_TOTAL_BYTES bytes"; fi
    DIFF_HEADER="PARTIAL DIFF — showing $_DIFF_SHOWN_FILES of $_file_count files ($_scope). DO NOT treat the omitted files below as reviewed — you have not seen them:
OMITTED FILES ($((_file_count - _DIFF_SHOWN_FILES))):
${DIFF_OMITTED_FILES}To review the FULL diff yourself: $_escape_hatch_cmd"
    DIFF_COVERAGE="partial"; DIFF_SHOWN_FILES="$_DIFF_SHOWN_FILES"; DIFF_SHOWN_LINES="$_DIFF_SHOWN_LINES"; DIFF_OMITTED_LIST="$DIFF_OMITTED_FILES"
  fi
  return 0
}

# gate_test_wrapper_rules <gc_city> — the TEST WRAPPER paragraph, or nothing (ga-xm1jfl).
# Empty city, BOTH remote-test flags (.gc/mbp-offload.on for the MacBook, .gc/hetzner-node.on for the Linux test server, ga-zri39b) off or absent,
# wrapper missing/not executable, or the .gc/gate-pytest.off switch present all print nothing:
# a flag that cannot be read counts as off, the inert answer, so the reviewer is told exactly what it was told before this existed.
# The paragraph sits at the end of the RUNNING TESTS line of the task body, which is why it starts with a blank line.
gate_test_wrapper_rules() {
  local _city="${1:-}"
  [ -n "$_city" ] || return 0
  [ -f "$_city/.gc/mbp-offload.on" ] || [ -f "$_city/.gc/hetzner-node.on" ] || return 0
  [ -f "$_city/.gc/gate-pytest.off" ] && return 0
  [ -x "$_city/scripts/gate-pytest.sh" ] || return 0
  cat <<WRAP

TEST WRAPPER (use it instead of running python3 -m pytest yourself): run test FILES through
  "$_city/scripts/gate-pytest.sh" --dir <your-worktree> -- tests/test_x.py tests/test_y.py -x -q
It runs them on the Linux test server first when that server is switched on, then on the idle MacBook Pro when that machine is healthy (heavy test files finish many times faster than on this loaded
machine), and on this machine, exactly as before, when neither can. Only a clean pass on the MacBook is taken as it comes: a failure or a
skipped test there is always run again here first (every target file, when it cannot tell which test skipped), and
when the failed tests pass alone here the whole command is run here as well. Either way the result from here is the one that counts.
A clean pass on the MacBook can still be empty: that machine has no shared/data and no .env, so a test that reads data may pass there
without checking anything. When the wrapper prints a note saying so and the code under test reads data, treat that pass as unverified
and run those files here with plain python3 -m pytest. The Linux test server has no shared/data and no .env either, so the same holds for a clean pass there. Pass test files, never a directory. Run it the way you run any long test
(background, poll the log). Your own mutation and reproduction probes go through it too: it sends the worktree as it is at that
moment. Its last line reads gate-pytest: ran=mbp rc=0 secs=11 ...
- copy that line into the Summary of your verdict, so the gate can see where the test time went.
WRAP
}

# gate_hq_selftest_rules <gc_city> — the HQ SELFTESTS paragraph, or nothing (ga-075h15).
# Empty city, the Linux test server flag (.gc/hetzner-node.on) absent, scripts/mbp-run.sh missing or not executable, or the
# .gc/gate-hq-selftest.off switch present all print nothing. The node flag is the only leg that matters here: the hq repo has no MacBook
# leg (mbp-run.sh answers 97 when the node cannot run it), so without the node there is nothing to offload to. The node flag that cannot be
# read counts as off, the inert answer, so the reviewer is told exactly what it was told before this existed. The reverse holds for the
# .gc/gate-hq-selftest.off kill switch: one that cannot be read counts as absent and the paragraph prints. That is harmless on purpose, the
# paragraph only advises and mbp-run.sh itself answers 97 whenever the node cannot run the battery.
# The list of batteries that must stay on this machine lives in scripts/hetzner-mac-only.hq.txt and is read by mbp-run.sh, never copied here.
gate_hq_selftest_rules() {
  local _city="${1:-}"
  [ -n "$_city" ] || return 0
  [ -f "$_city/.gc/hetzner-node.on" ] || return 0
  [ -f "$_city/.gc/gate-hq-selftest.off" ] && return 0
  [ -x "$_city/scripts/mbp-run.sh" ] || return 0
  cat <<HQST

HQ SELFTESTS (heavy factory batteries): when the diff is in the HQ tree (.gascity-gastown-hq) and you run a scripts/*.selftest.sh battery
that takes more than about 60 s on this loaded machine, run it on the Linux test server instead:
  "$_city/scripts/mbp-run.sh" --repo hq --dir <your-worktree>/.gascity-gastown-hq -- scripts/X.selftest.sh
One battery per call, the path relative to that directory and without .. in it. Exit 96 to 99 means the server did not run it (switched off,
unhealthy, no free slot, a battery that must stay on this machine, or the server base is not seeded): that is NOT a failure, run the same
battery here, through the disk guard: "$_city/scripts/heavy-guard.sh" --what X -- bash scripts/X.selftest.sh . The guard refuses with exit 75 (or 76)
when under 6 GB of disk is free, because a heavy step on a full disk took Dolt down on 17/10: then do NOT run the battery here by another route,
say in your review that it could not be run and why. Exit 0 to 95 is the battery own exit code. When it is not 0, run the same battery here before you call it a defect:
the server receives only code, docs and config (never .beads, .gc, Dolt data or backups), so a battery that needs them fails there for a
reason that is not this diff. The wrapper decides which batteries stay on this machine (it answers 97), so do not guess. The round trip adds
about a minute (copy and scan; measured 55 to 78 s at load 70), so a battery under about 60 s runs here. Run it the way you run any long
test (background, poll the log).
HQST
}

# _gate_review_task_body — the judging text. Reads the caller-declared locals of gate_render_review_task
# (dynamic scope), named exactly as the dispatcher always named them so this text is the original heredoc.
_gate_review_task_body() {
  local _GATE_TW="" _GATE_HQ=""
  _GATE_TW=$(gate_test_wrapper_rules "${GC_CITY:-}")
  _GATE_HQ=$(gate_hq_selftest_rules "${GC_CITY:-}")
  cat <<TASK
QUALITY GATE REVIEW — You are reviewer $i of $REQUIRED_REVIEWERS for branch: $BRANCH
Author (EXCLUDED from reviewing): $AUTHOR
Rig: $RIG
Branch SHA: $BRANCH_SHA

YOUR REVIEW LENS: $REVIEWER_LENS

CHANGED FILES:
$CHANGED_FILES

DIFF SUMMARY:
$DIFF_SUMMARY

$DIFF_HEADER
$DIFF_FULL

--- YOUR TASK ---
Review this diff adversarially using ONLY your assigned lens above.
You must NOT know or consider what the other reviewers think (you are independent).
This author ($AUTHOR) cannot be a reviewer of their own work.

REFUTATION PASS — FACT-CHECK, NOT A SEVERITY FILTER:
For EVERY issue you are about to raise, RE-READ the exact changed lines in the
diff and verify the defect is actually there: is it really present in THIS
diff, at the lines you cite, given the surrounding context — or are you
pattern-matching on superficially-similar code, or assuming context you did not
actually verify in the diff? This refutation pass asks only one question —
does the defect exist in the code? — and is never a filter on how severe or
how certain the issue feels.

WHAT BLOCKS (verdict FAIL): a defect you can ground in specific changed
lines that changes BEHAVIOR: incorrect output or state, a failing test (new or
existing, that this diff made fail — one already red on the base for the same test
id is pre-existing and non-blocking), data loss, a crash, a security hole. The third-state family BLOCKS
too, always: a log, status or return value that reports success when the
operation failed; a silent fallback or swallowed error that hides a failure; a
read that could not be made ("unknown") turned into a yes or a no; a test that
passes without exercising the path it claims to test.
EXCEPTION, RARE TODAY (decision of the owner, 2026-12-09): a third-state or
error-handling defect whose trigger cannot happen in normal operation TODAY - it
needs a malformed or drifted answer from an external API, a full disk or an
unwritable file, a hand-edited or non-UTF8 file, two failures at once, or you would
write "does not fire today" - does NOT block. Report it under "Non-blocking
findings" as one line starting with "RARO:" followed by the concrete trigger and the
fix, all on that same line (never the text on the next line). With no such defect, write
no RARO line at all (never "RARO: none"). The gate opens ONE fix bead per run, listing every RARO line. The exception NEVER applies when
the path touches money or billing (charges, paid lookups, balances, spend
decisions), messages sent to clients or leads, personal data of leads or owners, or
secrets and credentials: there such a defect BLOCKS as above. A defect reachable in
normal operation BLOCKS as above, however small.
WHAT DOES NOT BLOCK (report it under "Non-blocking findings", at its real
severity — never drop it): a comment or docstring that misdescribes code which
itself behaves correctly; a log line whose wording is wrong but that does NOT
report success, a count, an empty result or "nothing to do" on a failure; an
edge case the code could not tell apart from the normal case anyway AND whose
outcome is identical for the caller (an error made to look like a normal or
empty result is the third-state family above and BLOCKS); style or naming.
The builder gets these in the
verdict comment and fixes them in the next change on that file; they do not
cost a re-review round (decision of the owner, 2026-10-07: approval must stop
failing on form while behavior is correct).
LOW CONFIDENCE: if you are not sure whether something is really a defect,
RE-READ the surrounding code until you can decide either way — never silence
or drop a finding just because you are unsure.
Every issue that survives the fact-check gets reported at its real severity,
blocking or not — nothing you found gets dropped silently. Your verdict is
FAIL only if at least one blocking issue survives the fact-check; otherwise
it is PASS, with any non-blocking findings still listed below.
WHY THIS MATTERS: this gate fails on ANY single reviewer FAIL, so a
false-positive FAIL is expensive — it forces a full re-dispatch + re-work cycle
on correct code. Be adversarial about whether the CODE actually has the
defect, never about whether a real finding deserves to be reported: verify
each issue is real, then report everything real you find, at its true severity.${GATE_E5_COV_RULES:-}
TIME BUDGET: the verdict budget of this run is ${GATE_REVIEW_BUDGET_MINUTES:-unknown} minutes, counted
from the moment your task was sent to you. Past it the run gets a short grace only while you
are visibly mid-turn, and past that it is thrown away and reviewed again from zero by someone
else — your work is lost. Plan to deliver with margin: when about 8 minutes remain, stop
starting test runs, deliver the verdict you can defend from what you verified, and say in the
Summary which checks you did not get to run (that is honest coverage, not a FAIL).
RUNNING TESTS: this machine is shared with the whole city and the gate queue waits on every
review, so test execution has a ceiling: everything you run in this review, test files and
probes together, adds up to about 3 minutes of execution. Spend it where it can change the
verdict. Run only the test files this diff changed and the tests it adds, one file at a time,
and skip suites for code the diff does not touch. Write a mutation or reproduction probe only
when reading the code leaves a suspected defect undecided: a probe that confirms what you
already read costs minutes and adds no information. The ceiling limits execution, never
scrutiny: read every changed line as closely as before, and a defect you can ground in the
changed lines blocks exactly as it did. When the ceiling is reached with a check still open,
stop and deliver the verdict you can defend, with every check left open named as not run in
the Summary (honest coverage, not a FAIL).
A foreground shell command is capped at 600 s, so do not wrap a test in a timeout you expect
it to hit: a run killed by your own cap while it was passing is a run paid for nothing. Start
anything longer in the background (run_in_background or nohup) and poll it; do not restart a
run your own cap killed, and do not run the whole tests/ directory. A test that is already
red on the reviewed base for the SAME test id is pre-existing: report it as non-blocking; a
failing test blocks only when this diff made it fail.${_GATE_TW}${_GATE_HQ}
TASK
}

# _gate_review_task_body_rapida — the judging text of the task-rapida lane (ga-dzzqvw): a small task with no message sending, money or
# customer data gets ONE short review of the diff, no test battery, a verdict in about 5 minutes. Same header fields and same diff as the
# full body; the long guidance (refutation pass, running tests, E5 coverage rules) is left out on purpose — the E5 slot is never active in
# this lane. What blocks and what does not is the normal gate's, in fewer words; the third-state family still blocks.
_gate_review_task_body_rapida() {
  cat <<TASK
FAST-LANE REVIEW (task-rapida) — You are reviewer $i of $REQUIRED_REVIEWERS for branch: $BRANCH
Author (EXCLUDED from reviewing): $AUTHOR
Rig: $RIG
Branch SHA: $BRANCH_SHA

This is a small task that the gate measured as touching no message sending, no money and no customer data.
It gets ONE short review: the diff below, read adversarially, with your assigned lens.

YOUR REVIEW LENS: $REVIEWER_LENS

CHANGED FILES:
$CHANGED_FILES

DIFF SUMMARY:
$DIFF_SUMMARY

$DIFF_HEADER
$DIFF_FULL

--- YOUR TASK ---
Read the diff above and judge it. DO NOT run test suites, builds or linters: this lane has no test battery.
You may run ONLY the tests that this diff itself adds or changes, and only if they finish in about 3 minutes
in total (usually a few seconds). You may read other files of the repo for context.
The author ($AUTHOR) cannot review their own work, and you must not consider what anyone else thinks.

SCOPE CHECK, FIRST: if the diff touches the sending of messages (whatsapp, campaigns, notifiers, follow-ups),
money (payments, billing, collections, credit) or customer data (leads, contacts, CRM, databases, migrations),
the verdict is FAIL with the single blocking issue "out of the task-rapida scope: <what it touches>", and you
tell the builder to add the label gate:normal-only to the bead and resubmit, so the normal gate reviews it.
Do not review anything else in that case.

WHAT BLOCKS (verdict FAIL): a defect you can ground in specific changed lines that changes BEHAVIOR: incorrect
output or state, a failing test that this diff made fail, data loss, a crash, a security hole. The third-state
family BLOCKS too, always: a log, status or return value that reports success when the operation failed; a
silent fallback or swallowed error that hides a failure; a read that could not be made (unknown) turned into
a yes or a no; a test that passes without exercising the path it claims to test.
EXCEPTION, RARE TODAY (owner, 2026-12-09): a third-state or error-handling defect whose trigger cannot happen in
normal operation today (malformed external API answer, full disk, unwritable or hand-edited file, two failures
at once, "does not fire today") does NOT block: one "Non-blocking findings" line starting "RARO:" with the
trigger and the fix on that same line; with no such defect write no RARO line, never "RARO: none". The gate opens ONE fix bead per run, listing every RARO line. NEVER for money or billing,
messages to clients or leads, personal data of leads or owners, or secrets: there it BLOCKS. Reachable in
normal operation BLOCKS.
WHAT DOES NOT BLOCK (report it under "Non-blocking findings" at its real severity, never drop it): a comment
or docstring that misdescribes code which itself behaves correctly; a log line whose wording is wrong but that
does NOT report success on a failure; style or naming.
Before you raise an issue, re-read the changed lines and confirm the defect is really there. If you are not
sure, re-read until you can decide; never drop a real finding because you are unsure. Your verdict is FAIL
only if at least one blocking issue survives that check; otherwise it is PASS.
TIME BUDGET: aim to deliver the verdict in about 5 minutes. The hard limit of this run is
${GATE_REVIEW_BUDGET_MINUTES:-unknown} minutes counted from the moment your task was sent to you; past it the
run is thrown away and reviewed again from zero. Deliver the verdict you can defend from the diff, and say in the
Summary which checks you did not get to run (that is honest coverage, not a FAIL).
TASK
}

# _gate_review_task_pick_body — which judging text this render uses. The gate sets GATE_REVIEW_PROMPT_MODE=task-rapida for a run the
# task-rapida lane granted (quality-gate-dispatcher.sh) and leaves it empty otherwise; the builder never sets it, so pre-gate-review.sh
# renders the full body as before. Any other value, an unset or an empty one is the FULL body: a switch that cannot be read never
# shortens what a reviewer is told.
_gate_review_task_pick_body() {
  case "${GATE_REVIEW_PROMPT_MODE:-}" in
    task-rapida) _gate_review_task_body_rapida ;;
    *) _gate_review_task_body ;;
  esac
}

# ── ga-mw5gdyu.5: the closed root-class vocabulary — what the reviewer is told, and what the gate does with what it wrote ─────────────────────────
# 244 of 308 refusals in 14 days carried no root-class, so scripts/gate-refusal-meter.py had nothing to hand the auto-improvement cycle. The audit lives in ONE helper
# (gate-root-class.py); GATE_ROOT_CLASS_SCRIPT / GATE_ROOT_CLASS_PY are the test seams. The dispatcher's log and warn write to STDOUT and the task is captured with $( ):
# nothing on the render path may call them.
_GATE_RC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || _GATE_RC_DIR=""

# _gate_rc_helper <args> — runs the helper with the caller's stdin: its own rc and stdout, or 127/2 when there is no python or no helper (a caller that ignores stderr reads both as "cannot").
_gate_rc_helper() {
  "${GATE_ROOT_CLASS_PY:-python3}" "${GATE_ROOT_CLASS_SCRIPT:-$_GATE_RC_DIR/gate-root-class.py}" "$@"
}

# _gate_rc_say <log|warn> <text> — through the dispatcher's own logger when there is one, else stderr (the lib is also sourced by selftests and the builder).
_gate_rc_say() {
  if declare -F "$1" >/dev/null 2>&1; then "$1" "$2"; else printf '%s\n' "$2" >&2; fi
}

# gate_root_class_task_block — the vocabulary block of the verdict tail: always the same text, no process, no file. It must equal `gate-root-class.py task-block` (the selftest compares).
gate_root_class_task_block() {
  cat <<'RCBLOCK'
ROOT CLASS OF EACH BLOCKING ISSUE (required in a FAIL): end every "Blocking issue N:" line with exactly one root-class:<class>, <class> being one of this CLOSED set:
  error-vs-empty - a read that could not be made (failed, unreadable, timed out) is treated as the same result as an empty or a known one: the third state collapsed, a silent fail-open, an error reported as success
  comment-lies - a comment, docstring, log line or doc promises more than the code next to it does
  instance-not-class - the fix covers the instance that was cited and leaves sibling instances of the same defect in the code it touches
  stale-state - state that goes stale, contradicts itself or is never reset: a cache, counter, label, cursor or flag read after its truth changed
  test-misses-bug - a test that passes without exercising the path it claims to test, or that would still pass with the defect in place
  wrong-scope - the change does less or more than the task asked (a missing piece, an unrelated edit) or acts on the wrong target, store or file
  incomplete-error-handling - an error or exception path that is not handled at all: a crash, an unhandled branch, a missing cleanup or rollback
  race-concurrency - an ordering or concurrency defect: a race, a duplicate run, a lock taken twice or not at all, a check-then-act gap
  outra - none of the above fits: write root-class:outra - <one line: why no class fits>, on the same line
A class outside this set is not accepted: the gate records the issue as not classified and counts it. A FAIL whose issues carry no class at all is recorded as "sem classe" and counted too. Choose the class by the kind of defect, not by the file it is in.
RCBLOCK
}

# _gate_rc_unknown <why> — the run is NOT classified (the audit could not run, or what a reviewer wrote was never read): FAIL_REASONS stays untouched and the run's record says nao_sei. Never a state, never null (null = nothing to classify).
_gate_rc_unknown() {
  GATE_ROOT_CLASS_JSON='{"state":"nao_sei"}'
  _gate_rc_say warn "ga-mw5gdyu.5: root-class audit NOT done ($1) — FAIL_REASONS left untouched; the run's record says nao_sei"
}

# gate_root_class_apply — the gate's audit of a reviewer rejection against the closed vocabulary. Reads FAIL_REASONS (the dispatcher's escaped one-string form) and, when it holds a
# judged "Reviewer N FAIL:" entry, rewrites it: a rejected label is renamed root-class-invalida:<name> and a note says the state, so the gate-run comment (what the meter reads) only
# carries accepted classes. Sets GATE_ROOT_CLASS_JSON (the `root_class` of the run's quality-gate.jsonl event; the dispatcher resets it per run) to {state, valid, invalid}, to {state:nao_sei} when the run could not be classified
# (no auditor, or every reviewer entry is the dispatcher's placeholder for a reason it never read), or "null" when there was nothing to classify. Always returns 0.
gate_root_class_apply() {
  local _out _state _rec _new _bad
  GATE_ROOT_CLASS_JSON="null"
  # vazio → the helper answers nao_se_aplica itself; falhou (no python, no helper, rc != 0) → nao_sei, FAIL_REASONS untouched
  if ! _out=$(printf '%s' "${FAIL_REASONS-}" | _gate_rc_helper audit 2>/dev/null); then
    _gate_rc_unknown "the auditor did not answer"; return 0
  fi
  # vazio (no .state) → the nao_sei arm of the case; falhou/ilegível (not JSON, jq missing) → nao_sei at once
  if ! _state=$(printf '%s' "$_out" | jq -r '.state // empty' 2>/dev/null); then _gate_rc_unknown "its answer is not JSON"; return 0; fi
  case "$_state" in
    (nao_se_aplica) return 0 ;;
    (nao_sei) _gate_rc_unknown "a reviewer's reason was not read: its entry is the dispatcher's own placeholder, not what the reviewer wrote"; return 0 ;;
    (classificada|sem_classe|fora_do_vocabulario) ;;
    (*) _gate_rc_unknown "its answer names no state this gate knows: '${_state:-?}'"; return 0 ;;
  esac
  # vazio/ilegível (valid or invalid missing or not an array: jq builds no object) or falhou → no record → nao_sei, never an empty list standing in for the missing one
  if ! _rec=$(printf '%s' "$_out" | jq -c '{state: .state, valid: (.valid | arrays), invalid: (.invalid | arrays)}' 2>/dev/null) || [ -z "$_rec" ]; then
    _gate_rc_unknown "its answer has no usable record"; return 0
  fi
  # vazio (no .text, or an empty one) → nao_sei; falhou → "" through the sentinel: the x printed last keeps a trailing newline alive through $( ) and makes the substitution itself never fail
  _new=$(printf '%s' "$_out" | jq -j '.text | strings' 2>/dev/null; printf x); _new=${_new%x}
  if [ -z "$_new" ]; then _gate_rc_unknown "its answer has no text"; return 0; fi
  FAIL_REASONS="$_new"; GATE_ROOT_CLASS_JSON="$_rec"
  _bad=$(printf '%s' "$_rec" | jq -r '.invalid | join(",")')   # $_rec is jq's own object: .invalid is an array, so this cannot fail
  if [ "$_state" = classificada ] && [ -z "$_bad" ]; then
    _gate_rc_say log "  ga-mw5gdyu.5: reviewer rejection classified: $(printf '%s' "$_rec" | jq -r '.valid | join(",")')"
  else
    _gate_rc_say warn "ga-mw5gdyu.5: reviewer rejection is $_state (counted as not classified when no class was accepted); classes NOT accepted: ${_bad:-none}"
  fi
  return 0
}

# _gate_review_task_verdict_bead — where the gate's reviewer records its verdict: a verdict bead.
_gate_review_task_verdict_bead() {
  local _rcb _nl=$'\n'
  _rcb=$(gate_root_class_task_block)
  cat <<TASK
${_rcb}${_nl}
After completing your review, record your verdict with EXACTLY these bash commands:

bd -C "$GC_CITY" label remove "$VERDICT_BEAD_ID" "verdict:pending"
# If PASS:
bd -C "$GC_CITY" label add "$VERDICT_BEAD_ID" "verdict:PASS"
bd -C "$GC_CITY" comment "$VERDICT_BEAD_ID" "VERDICT: PASS
Summary: <2-3 sentence summary of what you checked and why it passes your lens>
${GATE_E5_COV_PASS_LINE:-}Non-blocking findings: <one per line as severity: description, or none>"
bd -C "$GC_CITY" close "$VERDICT_BEAD_ID"

# If FAIL:
# bd -C "$GC_CITY" label add "$VERDICT_BEAD_ID" "verdict:FAIL"
# bd -C "$GC_CITY" comment "$VERDICT_BEAD_ID" "VERDICT: FAIL
# Blocking issue 1: <description> root-class:<class>
# Blocking issue 2: <description> root-class:<class> (if any)
# Non-blocking findings: <one per line as severity: description, or none>"
# bd -C "$GC_CITY" close "$VERDICT_BEAD_ID"

Run those commands and then exit your session. Do not start other work.
TASK
}

# _gate_review_task_verdict_text — where the builder's pre-gate reviewer records its verdict: its final message.
# There is no verdict bead and no gate here, so the reviewer must NOT run bd or gc.
_gate_review_task_verdict_text() {
  local _rcb _nl=$'\n'
  _rcb=$(gate_root_class_task_block)
  cat <<TASK
${_rcb}${_nl}
After completing your review, deliver your verdict as the FINAL TEXT of your last message.
This is the builder pre-submission run of the gate review: there is no verdict bead and
nothing to record, so do NOT run bd or gc and do not try to write anywhere.
Use EXACTLY this format, starting the verdict at the beginning of a line:

# If PASS:
VERDICT: PASS
Summary: <2-3 sentence summary of what you checked and why it passes your lens>
Non-blocking findings: <one per line as severity: description, or none>

# If FAIL:
VERDICT: FAIL
Blocking issue 1: <description> root-class:<class>
Blocking issue 2: <description> root-class:<class> (if any)
Non-blocking findings: <one per line as severity: description, or none>

Then stop. Do not start other work.
TASK
}

# gate_render_review_task <reviewer_index> <required_reviewers> <branch> <author> <rig> <branch_sha> <lens>
#                         <changed_files> <diff_summary> <diff_header> <diff_full> <gc_city> <verdict_bead_id>
#                         [verdict_mode]
#   verdict_mode  bead (default) — the gate: the tail tells the reviewer to record its verdict on <verdict_bead_id>.
#                 text           — the builder pre-gate: the tail asks for the verdict as final text;
#                                  <gc_city> and <verdict_bead_id> are unused and may be empty.
#   Returns 2 (and prints nothing on stdout) for an unknown mode, or for bead mode with no verdict bead: a
#   task that tells the reviewer to write to bead "" would be read as a working prompt and is the worst answer.
gate_render_review_task() {
  local i="${1:-}" REQUIRED_REVIEWERS="${2:-}" BRANCH="${3:-}" AUTHOR="${4:-}" RIG="${5:-}" BRANCH_SHA="${6:-}"
  local REVIEWER_LENS="${7:-}" CHANGED_FILES="${8:-}" DIFF_SUMMARY="${9:-}" DIFF_HEADER="${10:-}" DIFF_FULL="${11:-}"
  local GC_CITY="${12:-}" VERDICT_BEAD_ID="${13:-}" _mode="${14:-bead}"
  case "$_mode" in
    bead)
      if [ -z "$VERDICT_BEAD_ID" ] || [ -z "$GC_CITY" ]; then
        echo "gate_render_review_task: bead mode needs gc_city and verdict_bead_id" >&2
        return 2
      fi
      _gate_review_task_pick_body
      printf '\n'
      _gate_review_task_verdict_bead
      ;;
    text)
      _gate_review_task_pick_body
      printf '\n'
      _gate_review_task_verdict_text
      ;;
    *)
      echo "gate_render_review_task: unknown verdict_mode: $_mode" >&2
      return 2
      ;;
  esac
}
