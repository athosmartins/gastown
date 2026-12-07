#!/usr/bin/env bash
# gate-reviewer-orphan-clear-open-work.selftest.sh — unit test of orphan_clear_open_work() in
# scripts/gate-reviewer-orphan-clear.sh (ga-vm1phas), with NO live bd/gc/Dolt.
#
# The sweep-level scenarios (G-L: an idle-killed reviewer that still has its verdict bead assigned is NOT closed)
# live in gate-reviewer-orphan-clear.selftest.sh, which is locked as the bug's repro. This file drives the helper
# itself through every answer bd can give, with a bd that FAILS for real (exit 1, unreadable output, a non-list
# answer), and asserts the three-state contract: only a readable empty list is "no"; a failed or unreadable read
# is "unknown" — never "no" (unknown must not be allowed to close a live session).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../../../scripts/gate-reviewer-orphan-clear.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  ✗ $1"; }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 — expected '$3', got '$2'"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

# bd stubs: one per answer. Each is a real executable that fails (or answers) the way bd would.
mkstub() { # <name> — body on stdin
  cat > "$T/bin/bd.$1"; chmod +x "$T/bin/bd.$1"
}
mkstub down <<'STUB'
#!/usr/bin/env bash
echo "bd: cannot reach the dolt server" >&2
exit 1
STUB
mkstub garbage <<'STUB'
#!/usr/bin/env bash
echo "this is not json {{{"
exit 0
STUB
mkstub object <<'STUB'
#!/usr/bin/env bash
echo '{"error":"no such assignee"}'
exit 0
STUB
mkstub silent <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
mkstub empty <<'STUB'
#!/usr/bin/env bash
echo '[]'
exit 0
STUB
mkstub has <<'STUB'
#!/usr/bin/env bash
echo '[{"id":"ga-5bv6dfd","status":"in_progress"}]'
exit 0
STUB

# shellcheck disable=SC1090
GATE_REVIEWER_ORPHAN_CLEAR_SOURCE_ONLY=1 source "$SCRIPT"

ask() { # <stub> <name> → the helper's answer, with `bd` resolving to that stub
  ln -sf "$T/bin/bd.$1" "$T/bin/bd"
  PATH="$T/bin:$PATH" orphan_clear_open_work "$2"
}

echo "== orphan_clear_open_work: the three states =="
eq "open bead assigned → yes"                       "$(ask has   gate-reviewer-remote-mini16-gawispao9te6)" "yes"
eq "readable empty list → no"                       "$(ask empty gate-reviewer-remote-mini16-gawispao9te6)" "no"
echo "== bd cannot answer → unknown (never 'no') =="
eq "bd down (exit 1) → unknown"                     "$(ask down    gate-reviewer-remote-mini16-gawispao9te6)" "unknown"
eq "bd exit 0 with unreadable output → unknown"     "$(ask garbage gate-reviewer-remote-mini16-gawispao9te6)" "unknown"
eq "bd answers a non-list object → unknown"         "$(ask object  gate-reviewer-remote-mini16-gawispao9te6)" "unknown"
eq "bd exit 0 with no output at all → unknown"      "$(ask silent  gate-reviewer-remote-mini16-gawispao9te6)" "unknown"
echo "== no session name to ask about → unknown =="
eq "empty session name → unknown (bd not even asked)" "$(ask has '')" "unknown"

echo
echo "gate-reviewer-orphan-clear-open-work: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FAILED"; exit 1; }
