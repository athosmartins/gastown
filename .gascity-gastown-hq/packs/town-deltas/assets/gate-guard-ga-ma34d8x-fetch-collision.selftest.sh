#!/usr/bin/env bash
# gate-guard-ga-ma34d8x-fetch-collision.selftest.sh — ga-ma34d8x (E1 of the ga-xegimg2 audit): the guard's hard checks
# read origin/main and origin/<branch> after a `git fetch origin main <branch>` in the rig clone. A multi-marker sweep
# (ga-78zeb8u) runs up to 3 markers at once in that SAME clone, so two fetches can collide on the ref lock ("cannot lock
# ref 'refs/remotes/origin/main'", rc=1 — reproduced 12 of 18 times). Today the first failed fetch turns the check into
# 'nao-consegui-medir / fetch-falhou' and the measurement is lost, though the very next fetch would have worked.
#
# What this locks (the fix: a per-rig fetch lock plus ONE retry before 'could not measure'):
#   1 a fetch that collides ONCE does not cost the measurement: the block still measures (VERDICT from the checker)
#   2 a fetch that fails for real (origin gone: every try fails) is still 'nao-consegui-medir' + reason fetch-falhou,
#     recorded and fail-open — the retry must not hide a genuine failure
# The block between the `SELFTEST-EXTRACT skillmention-check` sentinels of quality-gate-guard.sh is EXTRACTED and
# EXECUTED here (only log/err/set_gate_status/bd are stubbed). The collision is simulated by a `git` shim on PATH that
# answers the first N fetches with git's own ref-lock error and hands everything else to the real git, so the case is
# deterministic (a real race is not).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }          # has <file> <fixed string>

echo "== gate-guard-ga-ma34d8x-fetch-collision.selftest (ga-ma34d8x) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-ma34d8x-collision.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$WORK" in /?*) ;; *) echo "FATAL: unusable scratch path '$WORK'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$WORK" >/dev/null 2>&1; then safe-clean "$WORK" >/dev/null 2>&1
  else
    find "${WORK:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${WORK:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $WORK)"
  fi
}
trap finish EXIT

BLOCK="$WORK/block.sh"
sed -n '/^# SELFTEST-EXTRACT skillmention-check: BEGIN$/,/^# SELFTEST-EXTRACT skillmention-check: END$/p' "$GUARD" | sed '1d;$d' > "$BLOCK"
if [ -s "$BLOCK" ] && bash -n "$BLOCK" 2>/dev/null; then ok "block extracted ($(wc -l < "$BLOCK" | tr -d ' ') lines) and parses"
else echo "FATAL: block empty or does not parse"; exit 1; fi

# the fetch the block runs uses the rig's own origin: a real bare origin, a real clone, a real branch
ORIGIN="$WORK/origin.git"; BUILD="$WORK/build"; RIG="$WORK/rigclone"
git init -q --bare "$ORIGIN" && git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
mkdir -p "$BUILD" && git -C "$BUILD" init -q && git -C "$BUILD" symbolic-ref HEAD refs/heads/main
git -C "$BUILD" config user.email t@example.invalid; git -C "$BUILD" config user.name t; git -C "$BUILD" config commit.gpgsign false
echo base > "$BUILD/a.txt"; git -C "$BUILD" add -A && git -C "$BUILD" commit -q -m base
git -C "$BUILD" remote add origin "$ORIGIN" && git -C "$BUILD" push -q origin main
git -C "$BUILD" checkout -q -b feat && echo more >> "$BUILD/a.txt" && git -C "$BUILD" commit -q -am feat && git -C "$BUILD" push -q origin feat
git clone -q "$ORIGIN" "$RIG" 2>/dev/null

# the checker: answers a measured verdict, so "measured" and "could not measure" can be told apart
STUB="$WORK/stub-checker.sh"
printf '#!/usr/bin/env bash\necho "VERDICT=ok reason=clean"\n' > "$STUB"; chmod +x "$STUB"

# the git shim: the first $SHIM_FAIL_FIRST fetches fail the way git fails on a ref-lock collision, the rest are real
SHIM="$WORK/shim"; mkdir -p "$SHIM"
cat > "$SHIM/git" <<'SH'
#!/bin/bash
is_fetch=0
for a in "$@"; do [ "$a" = "fetch" ] && is_fetch=1; done
if [ "$is_fetch" = "1" ]; then
  n=$(cat "$SHIM_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$SHIM_COUNT"
  if [ "$n" -le "${SHIM_FAIL_FIRST:-0}" ]; then
    echo "error: cannot lock ref 'refs/remotes/origin/main': is at aaaa but expected bbbb" >&2
    exit 1
  fi
fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$SHIM/git"

DRIVER="$WORK/driver.sh"
cat > "$DRIVER" <<'DRV'
set -euo pipefail
log() { printf 'LOG %s\n' "$*" >> "$CALLS"; }
err() { printf 'ERR %s\n' "$*" >> "$CALLS"; }
set_gate_status() { printf 'STATUS %s %s\n' "$1" "$2" >> "$CALLS"; }
bd() { printf 'BD %s\n' "$*" >> "$CALLS"; }
. "$BLOCK"
echo "BLOCK-FELL-THROUGH" >> "$CALLS"
DRV

GCCITY="$WORK/city"; mkdir -p "$GCCITY/.gc"
# drive <calls-file> <shim fails first N fetches>: runs the block; RC = the driver's exit status; SHIM_COUNT = fetches seen
drive() {
  local calls="$1" nfail="$2"
  : > "$calls"; echo 0 > "$calls.fetches"
  env CALLS="$calls" BLOCK="$BLOCK" GC_CITY="$GCCITY" MARKER_ID="ga-marker-1" BEAD_ID="ga-bead-1" \
      RIG_PATH="$RIG" BRANCH="feat" GATE_PSC_SCRIPT="$STUB" \
      REAL_GIT="$REAL_GIT" SHIM_COUNT="$calls.fetches" SHIM_FAIL_FIRST="$nfail" PATH="$SHIM:$PATH" \
      bash "$DRIVER" > "$calls.stdout" 2>&1
  RC=$?
}

echo "1. a fetch that collides ONCE does not cost the measurement"
C1="$WORK/c1"; drive "$C1" 1
if has "$C1" "label add ga-marker-1 gate-skillmention:ok"; then ok "the check measured: label gate-skillmention:ok (the retry's fetch worked)"
else bad "the one collision cost the measurement: $(grep -E 'label add|SKILLMENTION-CHECK' "$C1" | cut -c1-160 | tr '\n' '|')"; fi
if has "$C1" "reason=fetch-falhou"; then bad "a transient ref-lock collision was recorded as reason=fetch-falhou"; else ok "no reason=fetch-falhou for a collision that the next fetch would have survived"; fi

echo "2. a fetch that really fails (every try) is still 'could not measure' — recorded, fail-open"
C2="$WORK/c2"; drive "$C2" 999
if has "$C2" "label add ga-marker-1 gate-skillmention:nao-consegui-medir"; then ok "label gate-skillmention:nao-consegui-medir"; else bad "persistent failure not recorded as nao-consegui-medir: $(grep -E 'label add' "$C2" | tr '\n' '|')"; fi
if has "$C2" "reason=fetch-falhou"; then ok "the reason is named: fetch-falhou"; else bad "reason fetch-falhou missing from the log line"; fi
if has "$C2" "BLOCK-FELL-THROUGH" && [ "$RC" = "0" ]; then ok "fail-open: the block falls through, nothing refused"; else bad "persistent fetch failure refused or crashed the block (rc=$RC)"; fi

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
