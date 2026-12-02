#!/bin/bash
# dolt-s3-backup.selftest.sh — unit tests for is_stale_manifest_error(), the pure
# detection logic behind the ga-b5h83 staging-auto-reinit hardening.
#
# Hermetic: sources dolt-s3-backup.sh as a LIBRARY (DOLT_S3_BACKUP_LIB=1) so the
# live backup flow (lock, PORT probe, DOLT_BACKUP, aws s3 sync) never runs. Real
# Dolt/AWS are NEVER called; nothing is deleted.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/dolt-s3-backup.sh"

export DOLT_S3_BACKUP_LIB=1
# shellcheck disable=SC1090
. "$SCRIPT"
# ga-a0woau: the oldgen-seeded staging is on by default, and its gate (_sync_seed_saving_kb) reads the
# machine's real Dolt config and live store. Every test written before it is a statement about the LEGACY
# gate, so none of them may depend on what this host's hq looks like: pin the switch off for the whole
# file, and let the ga-a0woau blocks below turn it on explicitly, against fixtures.
SYNC_SEED_OLDGEN=0
# ga-sh8t23.5: the reseed's bloat gate (RESEED_MIN_BLOAT_PCT) reads the machine's real live store and staging by db
# name. Every reseed test written before it is a statement about the nightly-reseed path, so none of them may depend
# on how big this host's staging is tonight: pin the gate off for the whole file, and let the ga-sh8t23.5 block
# turn it on explicitly, against fixtures.
RESEED_MIN_BLOAT_PCT=0

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "=== dolt-s3-backup.selftest.sh ==="

type is_stale_manifest_error >/dev/null 2>&1 \
  && ok "is_stale_manifest_error defined by lib-mode source" \
  || { bad "is_stale_manifest_error NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

# ── real captured failure (ga-b5h83, 2026-07-28 04:00 hq run) → MUST match ───────
REAL_ERR="error on line 1 for query CALL DOLT_BACKUP('sync', 'hq-backup'): Error 1105 (HY000): error opening table file: table file not found: /Users/athos/gt/.gascity-gastown-hq/.dolt-backup/hq/vljre1ianoi9rv9j7429njjiosmr1ior"
is_stale_manifest_error "$REAL_ERR" && ok "real captured error → detected" || bad "real captured error NOT detected"

# ── unrelated failures → must NOT match (never mask a different root cause) ──────
is_stale_manifest_error "connection refused" && bad "unrelated 'connection refused' should NOT match" || ok "unrelated 'connection refused' → not detected"
is_stale_manifest_error "context deadline exceeded" && bad "unrelated timeout should NOT match" || ok "unrelated timeout → not detected"
is_stale_manifest_error "" && bad "empty string should NOT match" || ok "empty string → not detected"
is_stale_manifest_error "no such file or directory" && bad "unrelated 'no such file' should NOT match" || ok "unrelated 'no such file or directory' → not detected"

# ── substring anywhere in a multi-line blob still matches (log captures full output) ─
MULTI="line one
line two: error opening table file: table file not found: /some/path
line three"
is_stale_manifest_error "$MULTI" && ok "substring mid-multiline blob → detected" || bad "multiline blob NOT detected"

# ── drift-guard: live script must actually wire the retry into the sync step ─────
echo "── drift-guard: wiring present in live script ──"
if grep -qF 'is_stale_manifest_error "$(cat "$SYNC_OUT")"' "$SCRIPT"; then
  ok "sync step calls is_stale_manifest_error on the captured sync output"
else
  bad "sync step does NOT call is_stale_manifest_error — detection is dead code"
fi
if grep -qF 'rm -rf "${dest:?}"' "$SCRIPT"; then
  ok "auto-reinit clears the per-db staging dir on detection"
else
  bad "auto-reinit rm -rf wiring missing — staging never gets reinitialized"
fi
if grep -qF '"$BACKUP_ROOT"/*)' "$SCRIPT"; then
  ok "auto-reinit path-safety guard present (dest must be under BACKUP_ROOT)"
else
  bad "auto-reinit path-safety guard missing"
fi
if grep -qF '_sync_with_stale_manifest_recovery "$db" "$dest"' "$SCRIPT"; then
  ok "sync step calls _sync_with_stale_manifest_recovery on stale-manifest detection"
else
  bad "sync step does NOT call _sync_with_stale_manifest_recovery — detection is dead code"
fi

# ── _sync_disk_preflight() (ga-odtd3f) — the disk-space gate itself ─────────
# Hermetic: shadows `du` and `df` as plain shell functions. Unlike
# dolt-backup-reseed.sh's _run_reseed (which needs a PATH-based fake `df`
# because it runs as a real subprocess), _sync_disk_preflight is called
# in-process here like every other function in this file, so shadowing
# works directly — no subprocess, no PATH tricks, real disk never touched
# or queried.
echo "── _sync_disk_preflight() (ga-odtd3f) ──"

type _sync_disk_preflight >/dev/null 2>&1 \
  && ok "_sync_disk_preflight defined by lib-mode source" \
  || { bad "_sync_disk_preflight NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

SDP_CITY="$(mktemp -d)"
SDP_LOG="$(mktemp)"
mkdir -p "$SDP_CITY/.beads/dolt/testdb"

# Fake du: only answers for the exact live-db path this function queries
# (keeps the fake honest about what it's asked — real du's output shape is
# "<kb><TAB><path>", matched by the live code's `awk '{print $1}'`).
du() {
  if [ "$2" = "$SDP_CITY/.beads/dolt/testdb" ]; then
    printf '%s\t%s\n' "${SDP_LIVE_KB-0}" "$2"
  else
    command du "$@"
  fi
}
# Fake df: only answers for /System/Volumes/Data (live code calls
# `df -k /System/Volumes/Data`, so $2 is the path), real df's output shape
# (header line + one data line, $4 = available KB — matched by the live
# code's `awk 'NR==2{print $4}'`).
df() {
  if [ "$2" = "/System/Volumes/Data" ]; then
    printf 'Filesystem 512-blocks Used Available Capacity iused ifree %%iused Mounted\n'
    printf '/dev/x 1 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' "${SDP_FREE_KB-0}"
  else
    command df "$@"
  fi
}

_run_sdp() {
  # <live_kb|""> <free_kb|""> <margin_pct> <floor_gb>
  : > "$SDP_LOG"
  SDP_LIVE_KB="$1" SDP_FREE_KB="$2" \
    CITY="$SDP_CITY" LOG="$SDP_LOG" \
    SYNC_DISK_MARGIN_PCT="$3" SYNC_DISK_FLOOR_GB="$4" \
    _sync_disk_preflight "testdb"
}

# Comfortably sufficient: 1GB live, 150% margin needs 1.5GB, 10GB free.
if _run_sdp 1048576 10485760 150 3; then
  ok "sufficient disk (10GB free, needs ~1.5GB): proceeds"
else
  bad "sufficient disk (10GB free, needs ~1.5GB): should have proceeded"
fi
grep -qF "sync preflight OK" "$SDP_LOG" && ok "sufficient disk: logged OK" || bad "sufficient disk: missing OK log line"

# Insufficient: 1GB live, 150% margin needs 1.5GB, only 1GB free.
if _run_sdp 1048576 1048576 150 3; then
  bad "insufficient disk (1GB free, needs ~1.5GB): should have refused"
else
  ok "insufficient disk (1GB free, needs ~1.5GB): refuses"
fi
grep -qF "sync preflight REFUSED" "$SDP_LOG" && grep -qF "disco insuficiente" "$SDP_LOG" \
  && ok "insufficient disk: logged REFUSED with the expected reason text" \
  || bad "insufficient disk: missing REFUSED/disco insuficiente log line"

# Floor protects a tiny db: live=10MB (150% => need ~15MB, would pass on
# percentage alone) but free is only 1GB, well under the 3GB floor — must
# still refuse. Proves the floor is a REAL backstop, not dead code.
if _run_sdp 10240 1048576 150 3; then
  bad "tiny db under the 3GB floor (1GB free): should have refused via the floor"
else
  ok "tiny db under the 3GB floor (1GB free): refuses via the floor"
fi
grep -qF "piso=3GB" "$SDP_LOG" && ok "tiny-db case: log line cites the floor" || bad "tiny-db case: log line does not cite the floor"

# Boundary: free exactly equals need → must proceed (>=, not strict >).
# live=4GB, margin=100% => need=4GB exactly (kept above the 3GB floor on
# purpose, so the floor can never be the thing deciding this case); free=4GB
# exactly.
if _run_sdp 4194304 4194304 100 3; then
  ok "boundary (free == need exactly): proceeds"
else
  bad "boundary (free == need exactly): should have proceeded (>= is inclusive)"
fi

# Fail-closed: du can't read the live db size (simulated as an empty
# answer, e.g. path doesn't exist) → refuse, never guess.
if _run_sdp "" 10485760 150 3; then
  bad "unreadable live size: should refuse (fail-closed), not proceed on a guess"
else
  ok "unreadable live size: refuses (fail-closed)"
fi
grep -qF "could not measure live db size" "$SDP_LOG" \
  && ok "unreadable live size: logged the fail-closed reason" || bad "unreadable live size: missing fail-closed log line"

# Fail-closed: df can't read free space → refuse, never guess.
if _run_sdp 1048576 "" 150 3; then
  bad "unreadable free space: should refuse (fail-closed), not proceed on a guess"
else
  ok "unreadable free space: refuses (fail-closed)"
fi
grep -qF "could not measure free disk space" "$SDP_LOG" \
  && ok "unreadable free space: logged the fail-closed reason" || bad "unreadable free space: missing fail-closed log line"

# Env overrides actually take effect: a case that passes at 150% margin
# must refuse once SYNC_DISK_MARGIN_PCT is cranked way up — same numbers,
# only the env var changes. live=4GB kept above the 3GB floor on purpose
# (see the boundary case above) so this is genuinely testing the margin
# knob, not accidentally testing the floor again.
if _run_sdp 4194304 8388608 150 3; then
  ok "margin override sanity: 8GB free / 4GB live passes at 150% (need 6GB)"
else
  bad "margin override sanity: 8GB free / 4GB live should pass at 150% (need 6GB)"
fi
if _run_sdp 4194304 8388608 1000 3; then
  bad "margin override: same numbers must refuse once margin is 1000% (need 40GB)"
else
  ok "margin override: same numbers correctly refuse once margin is 1000% (need 40GB)"
fi

# Real incident anchor (ga-odtd3f, 2026-09-21 09:xx): hq live ~7.3G,
# free at the worst measured point ~596Mi. At this file's own default
# margin (150%), the preflight MUST have refused — this is the exact
# scenario the fix exists to catch, encoded as a regression anchor the
# same way REAL_ERR/REAL_TIMEOUT_ERR anchor the two detectors above.
HQ_LIVE_KB=$((7654400))   # ~7.3G
HQ_FREE_KB_AT_CRASH=$((596*1024))  # 596Mi
if _run_sdp "$HQ_LIVE_KB" "$HQ_FREE_KB_AT_CRASH" 150 3; then
  bad "ga-odtd3f incident numbers (hq ~7.3G live, 596Mi free): should have refused"
else
  ok "ga-odtd3f incident numbers (hq ~7.3G live, 596Mi free): refuses at default margin — this is the fix"
fi

unset -f du df
rm -rf "$SDP_CITY" 2>/dev/null || true
rm -f "$SDP_LOG" 2>/dev/null || true

# ── drift-guard: disk preflight actually wired into every write attempt ─────
echo "── drift-guard: disk preflight wiring present in live script (ga-odtd3f) ──"
if grep -qF 'if ! _sync_disk_preflight "$db"; then' "$SCRIPT"; then
  ok "at least one guarded call site uses the exact expected shape"
else
  bad "no call site matches the expected '_sync_disk_preflight' guard shape"
fi
callsites="$(grep -cF '_sync_disk_preflight "$db"' "$SCRIPT")"
[ "$callsites" -eq 4 ] \
  && ok "exactly 4 occurrences of _sync_disk_preflight \"\$db\" (1 in the main loop's initial attempt, 1 in the main loop's offline-fallback-after-timeout branch, 1 in the connection-timeout retry loop, 1 in stale-manifest recovery — the gate before its direct offline sync, ga-cnrr3a)" \
  || bad "expected exactly 4 occurrences of _sync_disk_preflight \"\$db\" (def excluded — this counts call sites only), got $callsites — a guard was added, removed, or a call site's db var name drifted"
if grep -qF 'FAILED_DBS="$FAILED_DBS ${db}(disco)"' "$SCRIPT"; then
  ok "main-loop disk refusals are counted with a distinct (disco) marker, same pattern as (sync)/(s3)"
else
  bad "main-loop disk refusals are not counted with the expected (disco) marker — 'CONTADA' (Mayor's ga-odtd3f requirement) would silently regress"
fi

# ── _sync_with_stale_manifest_recovery() (ga-yct7r1, reshaped by ga-cnrr3a) — exercised
# live with a simulated-failure stub (not just a drift-guard grep). ga-cnrr3a: after the
# reinit the function goes STRAIGHT to the offline sync and must never call the server
# (_sync_once) again. MEASURED 2026-09-28 18:01-18:02, hq: that server retry failed with
# 'table file not found' after writing ~6.2GB into the fresh staging, which is what made
# the offline fallback's own disk preflight refuse (free 10175MB < needs 13467MB) — and
# left hq with no off-site backup. Real dolt/network are NEVER called: $DOLT is pointed at
# a fake stub that only records it was invoked (and would fail with the stale-manifest
# signature), and _offline_backup_sync is shadowed by a controllable stub (its own
# behavior is covered by dolt-offline-backup-sync.selftest.sh — here we only need to prove
# this function calls it correctly and reacts to its result).
echo "── _sync_with_stale_manifest_recovery() (ga-yct7r1 / ga-cnrr3a) — simulated-failure test ──"

type _sync_with_stale_manifest_recovery >/dev/null 2>&1 \
  && ok "_sync_with_stale_manifest_recovery defined by lib-mode source" \
  || { bad "_sync_with_stale_manifest_recovery NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

SMR_STUB_DIR="$(mktemp -d)"
# Exported: the fake dolt below runs as a child process and writes its call counter here.
# Unexported, it saw an empty path, never wrote the counter, and every "the server was
# never called" assertion in this block passed vacuously — including at the pre-ga-cnrr3a HEAD.
export SMR_DOLT_COUNT_FILE="$(mktemp)"
SMR_LOG="$(mktemp)"
SMR_DEST_PARENT="$(mktemp -d)"
SMR_DEST="$SMR_DEST_PARENT/testdb"
SMR_CITY="$(mktemp -d)"

cat > "$SMR_STUB_DIR/dolt" <<'STUB'
#!/bin/bash
# Fake `dolt`: any call means the server-mediated retry ran. It fails with the
# stale-manifest signature, exactly like the hq incident.
n=$(( $(cat "$SMR_DOLT_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$SMR_DOLT_COUNT_FILE"
echo "error opening table file: table file not found: /fake/path"
exit 1
STUB
chmod +x "$SMR_STUB_DIR/dolt"

SMR_OFFLINE_CALLS="$(mktemp)"
# Shadow the real _offline_backup_sync (sourced from dolt-offline-backup-sync.sh
# at the top of dolt-s3-backup.sh) for the duration of this scenario block only.
_offline_backup_sync() {
  printf '%s %s\n' "$1" "$2" >> "$SMR_OFFLINE_CALLS"
  [ "${SMR_STUB_OFFLINE_OK:-0}" = "1" ]
}
# Keep the REAL disk gate reachable under another name (scenario F runs it against
# unmeasurable disk numbers), then shadow _sync_disk_preflight. The shadow models the
# incident: while the server has not been touched the disk is as SMR_STUB_DISK_OK says;
# once the fake dolt has run (the ~6GB the server retry wrote on hq), the gate refuses —
# so a function that still retries via the server first cannot reach the offline sync.
eval "_smr_real_sync_disk_preflight() $(declare -f _sync_disk_preflight | sed '1d')"
_sync_disk_preflight() {
  if [ "${SMR_REAL_PREFLIGHT:-0}" = "1" ]; then _smr_real_sync_disk_preflight "$@"; return $?; fi
  [ "$(cat "$SMR_DOLT_COUNT_FILE" 2>/dev/null || echo 0)" != "0" ] && return 1
  [ "${SMR_STUB_DISK_OK:-1}" = "1" ]
}

_run_smr_scenario() {
  # <offline_ok> <label> [<disk_ok>] [<real_preflight>]
  local offline_ok="$1" label="$2" disk_ok="${3:-1}" real_pf="${4:-0}"
  echo "  -- scenario: $label --"
  rm -rf "$SMR_DEST"; mkdir -p "$SMR_DEST"; touch "$SMR_DEST/marker"
  echo 0 > "$SMR_DOLT_COUNT_FILE"
  : > "$SMR_LOG"; : > "$SMR_OFFLINE_CALLS"
  DOLT="$SMR_STUB_DIR/dolt" HOST=127.0.0.1 PORT=0 LOG="$SMR_LOG" BACKUP_ROOT="$SMR_DEST_PARENT" CITY="$SMR_CITY" \
    SMR_STUB_OFFLINE_OK="$offline_ok" SMR_STUB_DISK_OK="$disk_ok" SMR_REAL_PREFLIGHT="$real_pf" \
    _sync_with_stale_manifest_recovery "testdb" "$SMR_DEST"
}

# Scenario A (the hq incident, ga-cnrr3a): the offline sync is reached only if the server
# is NOT written to first. Any server call flips the disk gate to "refuse" (see the shadow
# above), so at the old HEAD — which retried via the server before the offline sync — this
# returned failure with the dolt stub invoked once; now it succeeds with zero server calls.
if _run_smr_scenario 1 "reinit, then straight to the offline sync (server retry would eat the disk)"; then
  ok "scenario A (direct offline): returns success"
else
  bad "scenario A (direct offline): should have returned success — the server retry before the offline sync is the ga-cnrr3a bug"
fi
[ "$(cat "$SMR_DOLT_COUNT_FILE")" = "0" ] \
  && ok "scenario A: the server (_sync_once) was NEVER called after the reinit" \
  || bad "scenario A: the server retry ran ($(cat "$SMR_DOLT_COUNT_FILE") call(s)) — it writes ~6GB and fails 'table file not found' (ga-cnrr3a)"
[ "$(cat "$SMR_OFFLINE_CALLS")" = "testdb $SMR_DEST" ] \
  && ok "scenario A: offline sync invoked exactly once with the correct db + dest" \
  || bad "scenario A: offline sync invoked with unexpected args/count: $(cat "$SMR_OFFLINE_CALLS")"
grep -qF "go straight to offline sync" "$SMR_LOG" \
  && ok "scenario A: logged that it went straight to the offline sync" || bad "scenario A: missing the straight-to-offline log line"
grep -qF "offline-sync fallback OK" "$SMR_LOG" \
  && ok "scenario A: logged offline-sync fallback OK" || bad "scenario A: missing the offline-sync fallback OK log line"
grep -qF "auto-recover OK after staging reinit" "$SMR_LOG" \
  && bad "scenario A: the server-retry success line must be gone" || ok "scenario A: no server-retry success line"
grep -qF "DOLT_BACKUP sync FAILED" "$SMR_LOG" \
  && bad "scenario A: must NOT log a FAILED tripwire — it succeeded via the offline sync" \
  || ok "scenario A: no FAILED tripwire logged on success"
[ ! -e "$SMR_DEST/marker" ] \
  && ok "scenario A: staging dir was wiped before the offline sync (auto-reinit ran)" \
  || bad "scenario A: staging dir marker survived — auto-reinit did not run"

# Scenario C: the offline sync fails → counts as failed, fail-closed with the FAILED
# tripwire logged (invariant c: never a silent OK) — and still no server call.
if _run_smr_scenario 0 "offline sync fails"; then
  bad "scenario C (offline fails): should have returned failure"
else
  ok "scenario C (offline fails): returns failure"
fi
grep -qF "DOLT_BACKUP sync FAILED (after stale-manifest recovery)" "$SMR_LOG" \
  && ok "scenario C: logged the FAILED tripwire" || bad "scenario C: missing the FAILED tripwire line"
grep -qF "offline-sync fallback OK" "$SMR_LOG" \
  && bad "scenario C: must NOT log a false offline-sync fallback OK line" \
  || ok "scenario C: no false success line when the offline sync failed"
[ "$(cat "$SMR_DOLT_COUNT_FILE")" = "0" ] \
  && ok "scenario C: the server was not called as a second chance either" \
  || bad "scenario C: the server was called after the offline sync failed"

# Scenario D (ga-odtd3f): the disk gate refuses right after the reinit — must fail
# immediately and run NEITHER the server NOR the offline sync (either would write into a
# disk already proven insufficient). offline_ok=1 (would succeed if attempted) so a pass
# here can only mean the gate stopped things BEFORE the offline sync ran.
if _run_smr_scenario 1 "disk preflight refuses after reinit" 0; then
  bad "scenario D (disk refuses): should have returned failure"
else
  ok "scenario D (disk refuses): returns failure"
fi
grep -qF "DOLT_BACKUP sync FAILED (disk preflight refused after stale-manifest reinit)" "$SMR_LOG" \
  && ok "scenario D: logged the disk-preflight-refused tripwire" || bad "scenario D: missing the disk-preflight-refused tripwire line"
[ "$(cat "$SMR_DOLT_COUNT_FILE")" = "0" ] \
  && ok "scenario D: the server (_sync_once) was never attempted" \
  || bad "scenario D: _sync_once was called despite the disk preflight refusing first"
[ -s "$SMR_OFFLINE_CALLS" ] \
  && bad "scenario D: offline sync should NOT be invoked when the disk preflight already refused" \
  || ok "scenario D: offline sync correctly not invoked"

# Scenario F (ga-cnrr3a, "indeterminate → does not run"): the REAL gate, fed a number it
# cannot measure, refuses (fail-closed) — and the recovery must then run nothing, exactly
# like a plain refusal. offline_ok=1 again, so only the gate can be why it did not run.
# Shadows du/df as plain functions like the _sync_disk_preflight tests above.
du() { return 0; }                       # no output → the live db size is unreadable
if _run_smr_scenario 1 "real gate, live db size unreadable" 1 1; then
  bad "scenario F1 (size unreadable): should have returned failure — an unmeasurable disk must not run the offline sync"
else
  ok "scenario F1 (size unreadable): returns failure"
fi
grep -qF "could not measure live db size" "$SMR_LOG" \
  && ok "scenario F1: the real gate logged the fail-closed reason" || bad "scenario F1: missing the fail-closed reason from the real gate"
[ -s "$SMR_OFFLINE_CALLS" ] \
  && bad "scenario F1: offline sync ran although the disk could not be measured" \
  || ok "scenario F1: offline sync did not run"
[ "$(cat "$SMR_DOLT_COUNT_FILE")" = "0" ] \
  && ok "scenario F1: the server was not called either" || bad "scenario F1: the server was called although the disk could not be measured"
unset -f du
du() {
  if [ "$2" = "$SMR_CITY/.beads/dolt/testdb" ]; then printf '%s\t%s\n' 1048576 "$2"; else command du "$@"; fi
}
df() {
  if [ "$2" = "/System/Volumes/Data" ]; then
    printf 'Filesystem 512-blocks Used Available Capacity iused ifree %%iused Mounted\n'
    printf '/dev/x 1 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' ""
  else
    command df "$@"
  fi
}
if _run_smr_scenario 1 "real gate, free space unreadable" 1 1; then
  bad "scenario F2 (free space unreadable): should have returned failure"
else
  ok "scenario F2 (free space unreadable): returns failure"
fi
grep -qF "could not measure free disk space" "$SMR_LOG" \
  && ok "scenario F2: the real gate logged the fail-closed reason" || bad "scenario F2: missing the fail-closed reason from the real gate"
[ -s "$SMR_OFFLINE_CALLS" ] \
  && bad "scenario F2: offline sync ran although the free space could not be measured" \
  || ok "scenario F2: offline sync did not run"
unset -f du df

# Drift guard: the recovery function must not reference the server call at all any more —
# that is the class of the bug (a write-heavy retry between the reinit and the offline
# sync), not just the one call the incident happened to hit.
SM_FN_BODY="$(awk '/^_sync_with_stale_manifest_recovery\(\)/{f=1} f{print} f&&/^}/{exit}' "$SCRIPT")"
printf '%s\n' "$SM_FN_BODY" | grep -qE '_sync_once|CALL DOLT_BACKUP|"\$DOLT"' \
  && bad "_sync_with_stale_manifest_recovery references a server-mediated sync again — ga-cnrr3a's direct-to-offline contract regressed" \
  || ok "_sync_with_stale_manifest_recovery has no server-mediated sync call (direct-to-offline, ga-cnrr3a)"
printf '%s\n' "$SM_FN_BODY" | grep -qF '_offline_backup_sync "$db" "$dest"' \
  && ok "_sync_with_stale_manifest_recovery still calls _offline_backup_sync" \
  || bad "_sync_with_stale_manifest_recovery no longer calls _offline_backup_sync — it would have no recovery at all"

unset -f _offline_backup_sync _sync_disk_preflight _smr_real_sync_disk_preflight
rm -rf "$SMR_STUB_DIR" "$SMR_DEST_PARENT" "$SMR_CITY" 2>/dev/null || true
rm -f "$SMR_DOLT_COUNT_FILE" "$SMR_LOG" "$SMR_OFFLINE_CALLS" 2>/dev/null || true

# ── is_connection_timeout_error() — ga-gdsq5 transient-timeout retry mitigation ──
echo "── is_connection_timeout_error() (ga-gdsq5) ──"

type is_connection_timeout_error >/dev/null 2>&1 \
  && ok "is_connection_timeout_error defined by lib-mode source" \
  || { bad "is_connection_timeout_error NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

# ── real captured failure (ga-gdsq5, 2026-09-02 04:00:45 hq run) → MUST match ────
REAL_TIMEOUT_ERR="error on line 1 for query CALL DOLT_BACKUP('sync', 'hq-backup'): Error 1105 (HY000): connection was closed"
is_connection_timeout_error "$REAL_TIMEOUT_ERR" && ok "real captured error → detected" || bad "real captured error NOT detected"

# ── unrelated failures, INCLUDING the sibling detector's own case → must NOT match ─
is_connection_timeout_error "connection refused" && bad "unrelated 'connection refused' should NOT match" || ok "unrelated 'connection refused' → not detected"
is_connection_timeout_error "context deadline exceeded" && bad "unrelated timeout should NOT match" || ok "unrelated timeout → not detected"
is_connection_timeout_error "" && bad "empty string should NOT match" || ok "empty string → not detected"
is_connection_timeout_error "$REAL_ERR" && bad "stale-manifest error should NOT match connection-timeout detector" || ok "stale-manifest error → not detected by connection-timeout detector"
is_stale_manifest_error "$REAL_TIMEOUT_ERR" && bad "connection-timeout error should NOT match stale-manifest detector" || ok "connection-timeout error → not detected by stale-manifest detector"

# ── substring anywhere in a multi-line blob still matches (log captures full output) ─
MULTI_TIMEOUT="line one
line two: Error 1105 (HY000): connection was closed
line three"
is_connection_timeout_error "$MULTI_TIMEOUT" && ok "substring mid-multiline blob → detected" || bad "multiline blob NOT detected"

# ── drift-guard: live script must actually wire the retry into the sync step ─────
echo "── drift-guard: connection-timeout retry wiring present in live script ──"
if grep -qF 'is_connection_timeout_error "$(cat "$SYNC_OUT")"' "$SCRIPT"; then
  ok "sync step calls is_connection_timeout_error on the captured sync output"
else
  bad "sync step does NOT call is_connection_timeout_error — detection is dead code"
fi
if grep -qF '_sync_with_connection_timeout_retry "$db"' "$SCRIPT"; then
  ok "sync step calls _sync_with_connection_timeout_retry on connection-timeout"
else
  bad "sync step does NOT call _sync_with_connection_timeout_retry — retry escalation is dead code"
fi
if grep -qF 'RETRY_WAITS_SEC="20 60 120"' "$SCRIPT"; then
  ok "escalating retry waits configured as 20s/60s/120s (Mayor decision, ga-gdsq5, 2026-09-11)"
else
  bad "RETRY_WAITS_SEC no longer set to the decided 20/60/120 escalation"
fi

# ── _sync_with_connection_timeout_retry() — ga-gdsq5 escalating retry, exercised
# live with a simulated-failure stub (not just a drift-guard grep): the OLD
# single-retry code physically could not pass the "succeeds on 2nd retry"
# case below (it only ever tried once) — this proves the escalation is real,
# not just declared. Real dolt/network are NEVER called: $DOLT is pointed at
# a fake stub binary, and `sleep` is shadowed to record its argument instead
# of actually waiting (200s of real sleep across 3 waits would make this
# selftest suite unusably slow).
echo "── _sync_with_connection_timeout_retry() (ga-gdsq5) — simulated-failure test ──"

type _sync_with_connection_timeout_retry >/dev/null 2>&1 \
  && ok "_sync_with_connection_timeout_retry defined by lib-mode source" \
  || { bad "_sync_with_connection_timeout_retry NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

DOLT_STUB_DIR="$(mktemp -d)"
DOLT_STUB_COUNT_FILE="$(mktemp)"
TEST_LOG="$(mktemp)"
SLEEP_CALLS="$(mktemp)"
cat > "$DOLT_STUB_DIR/dolt" <<'STUB'
#!/bin/bash
# Fake `dolt`: fails with the ga-gdsq5 connection-timeout signature for the
# first DOLT_STUB_FAIL_UNTIL_CALL invocations, then succeeds.
n=$(( $(cat "$DOLT_STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$DOLT_STUB_COUNT_FILE"
if [ "$n" -le "${DOLT_STUB_FAIL_UNTIL_CALL:-0}" ]; then
  echo "error on line 1 for query CALL DOLT_BACKUP('sync', 'testdb-backup'): Error 1105 (HY000): connection was closed"
  exit 1
fi
echo "ok"
STUB
chmod +x "$DOLT_STUB_DIR/dolt"
sleep() { printf '%s\n' "$1" >> "$SLEEP_CALLS"; }
export DOLT_STUB_COUNT_FILE
# Shadow the new disk preflight (ga-odtd3f) — these scenarios exercise the
# escalating-retry CONTROL FLOW, not disk math (dedicated hermetic tests
# below). Defaults to "disk OK" so scenarios A-C keep testing exactly what
# they tested before this gate existed; scenario D below flips it to prove
# the gate stops the retry loop cold instead of sleeping into a full disk.
_sync_disk_preflight() { [ "${RETRY_STUB_DISK_OK:-1}" = "1" ]; }

_run_retry_scenario() {
  # <fail_until_call> <label> [<disk_ok>]
  local fail_until="$1" label="$2" disk_ok="${3:-1}"
  echo "  -- scenario: $label --"
  echo 0 > "$DOLT_STUB_COUNT_FILE"
  : > "$SLEEP_CALLS"
  : > "$TEST_LOG"
  DOLT="$DOLT_STUB_DIR/dolt" HOST=127.0.0.1 PORT=0 LOG="$TEST_LOG" \
    DOLT_STUB_FAIL_UNTIL_CALL="$fail_until" RETRY_STUB_DISK_OK="$disk_ok" \
    _sync_with_connection_timeout_retry "testdb"
}

# Scenario A: succeeds on the FIRST retry (0 prior failures within this call).
if _run_retry_scenario 0 "first retry succeeds"; then
  ok "scenario A (succeeds on 1st retry): returns success"
else
  bad "scenario A (succeeds on 1st retry): should have returned success"
fi
[ "$(cat "$SLEEP_CALLS")" = "20" ] \
  && ok "scenario A: slept exactly once, 20s, before the single needed attempt" \
  || bad "scenario A: expected one sleep call of 20 — got: $(cat "$SLEEP_CALLS" | tr '\n' ',')"

# Scenario B: fails once, succeeds on the SECOND retry. The old single-retry
# code could never reach this — it had no second attempt to succeed on.
if _run_retry_scenario 1 "second retry succeeds"; then
  ok "scenario B (succeeds on 2nd retry): returns success — proves escalation beyond a single retry"
else
  bad "scenario B (succeeds on 2nd retry): should have returned success"
fi
[ "$(cat "$SLEEP_CALLS" | tr '\n' ',')" = "20,60," ] \
  && ok "scenario B: slept 20s then 60s (one failed attempt, one successful attempt)" \
  || bad "scenario B: expected sleeps 20,60 — got: $(cat "$SLEEP_CALLS" | tr '\n' ',')"
grep -qF "sync OK after connection-timeout retry" "$TEST_LOG" \
  && ok "scenario B: logged the success line" \
  || bad "scenario B: missing the success log line"
grep -qF "DOLT_BACKUP sync FAILED" "$TEST_LOG" \
  && bad "scenario B: must NOT log a FAILED line — it eventually succeeded" \
  || ok "scenario B: no FAILED tripwire logged on eventual success"

# Scenario C: every attempt fails — all 3 waits exhausted, then gives up.
if _run_retry_scenario 999 "all retries exhausted"; then
  bad "scenario C (all retries exhausted): should have returned failure"
else
  ok "scenario C (all retries exhausted): returns failure after exhausting retries"
fi
[ "$(cat "$SLEEP_CALLS" | tr '\n' ',')" = "20,60,120," ] \
  && ok "scenario C: slept 20s, 60s, then 120s — all three configured waits used, none skipped" \
  || bad "scenario C: expected sleeps 20,60,120 — got: $(cat "$SLEEP_CALLS" | tr '\n' ',')"
grep -qF "DOLT_BACKUP sync FAILED (after connection-timeout retries)" "$TEST_LOG" \
  && ok "scenario C: logged the FAILED tripwire dolt-compact-routine.sh's precondition greps for" \
  || bad "scenario C: missing the FAILED tripwire line — compact's backup precondition would misread this as a pass"
[ "$(grep -cF 'sync OK' "$TEST_LOG")" -eq 0 ] \
  && ok "scenario C: no false 'sync OK' line when every attempt failed" \
  || bad "scenario C: logged a success line despite every attempt failing"

# Scenario D (ga-odtd3f): disk preflight refuses before the FIRST retry
# attempt (fail_until=0 means the fake dolt would SUCCEED immediately if
# ever called) — must fail right after the first sleep, never call dolt,
# never sleep again for wait #2/#3. A pass here can only mean the disk gate
# stopped the loop, since the stub would otherwise succeed trivially.
if _run_retry_scenario 0 "disk preflight refuses before first retry" 0; then
  bad "scenario D (disk refuses): should have returned failure"
else
  ok "scenario D (disk refuses): returns failure"
fi
[ "$(cat "$SLEEP_CALLS" | tr '\n' ',')" = "20," ] \
  && ok "scenario D: slept once (20s) then stopped — did not proceed to wait #2/#3" \
  || bad "scenario D: expected exactly one sleep (20) — got: $(cat "$SLEEP_CALLS" | tr '\n' ',')"
[ "$(cat "$DOLT_STUB_COUNT_FILE")" = "0" ] \
  && ok "scenario D: the retry's dolt call was never attempted — disk preflight blocked it" \
  || bad "scenario D: dolt was invoked despite the disk preflight refusing first"
grep -qF "DOLT_BACKUP sync FAILED (disk preflight refused before connection-timeout retry)" "$TEST_LOG" \
  && ok "scenario D: logged the disk-preflight-refused tripwire" \
  || bad "scenario D: missing the disk-preflight-refused tripwire line"

unset -f sleep _sync_disk_preflight
rm -rf "$DOLT_STUB_DIR" 2>/dev/null || true
rm -f "$DOLT_STUB_COUNT_FILE" "$TEST_LOG" "$SLEEP_CALLS" 2>/dev/null || true

# ── preflight-unreachable retry (ga-abrbt) — a transient blip in reachability
# at 04:00 used to cost the whole day (no retry at all: FATAL + exit 0 on the
# very first probe). Not independently unit-testable without a real Dolt
# connection (unlike the two pure detectors above), so — same convention as
# the drift-guards below — assert the live script actually wires the retry
# in, rather than skip coverage entirely.
echo "── drift-guard: preflight-unreachable retry wiring present in live script (ga-abrbt) ──"
if grep -qF '_dolt_reachable' "$SCRIPT"; then
  ok "reachability probe factored into a named function (reused by first check + each retry, not copy-pasted)"
else
  bad "_dolt_reachable helper missing — reachability check should be a single reused function"
fi
if grep -qF 'PREFLIGHT_RETRY_WAITS_MIN' "$SCRIPT" && grep -qE 'sleep "\$\(\( *wait_min \* 60 *\)\)"' "$SCRIPT"; then
  ok "retry loop actually sleeps using the configured wait-minutes list"
else
  bad "preflight retry does not wire PREFLIGHT_RETRY_WAITS_MIN into a real sleep"
fi
if grep -qF 'for wait_min in $PREFLIGHT_RETRY_WAITS_MIN' "$SCRIPT"; then
  ok "retry iterates the configured waits (not a single hardcoded attempt)"
else
  bad "retry loop over PREFLIGHT_RETRY_WAITS_MIN missing"
fi
# The ONLY two `_dolt_reachable` call sites must remain: the first probe and
# the retry-loop re-probe. A 3rd call site would mean the check drifted back
# into an inline duplicate somewhere (exactly the copy-paste this refactor
# exists to prevent).
callsites="$(grep -cF '_dolt_reachable' "$SCRIPT")"
[ "$callsites" -eq 3 ] \
  && ok "exactly 3 occurrences of _dolt_reachable (1 definition + 2 call sites: first probe, retry re-probe)" \
  || bad "expected exactly 3 occurrences of _dolt_reachable (def + 2 calls), got $callsites — check for a reintroduced duplicate inline probe"
# Safety invariant, unchanged by this fix: still NEVER attempts to start/
# restart Dolt anywhere in this script, retry included. Strip comments first
# (sed 's/#.*$//') — the script legitimately MENTIONS "dolt sql-server" twice
# in prose (a fallback-port comment, and the RESTORE section's own
# description), neither of which is an invocation; a plain grep over the
# whole file would false-positive on those two pre-existing comments.
if sed -E 's/#.*$//' "$SCRIPT" | grep -iE '\bdolt (start|restart)\b|\bsql-server\b' >/dev/null; then
  bad "found a Dolt start/restart/sql-server invocation (outside comments) — this script must remain READ + export only, retry must never escalate to a restart"
else
  ok "no Dolt start/restart/sql-server invocation anywhere in the script (mentions in comments don't count) — retry only re-probes, never restarts"
fi
# The exhausted-retries message must still read as FATAL+unreachable so
# dolt-compact-routine.sh's _backup_today_ok() (ga-abrbt fix) can surface it
# verbatim as the reason a run never reached "run complete".
if grep -qE 'FATAL: Dolt server unreachable on \$HOST:\$PORT after retries' "$SCRIPT"; then
  ok "final give-up message still says FATAL + unreachable (so the compact routine's precondition message can quote it)"
else
  bad "final give-up message no longer identifiable as FATAL+unreachable — downstream _backup_today_ok parsing would degrade"
fi
if grep -qF 'notify_fail "backup off-box: Dolt inacessível' "$SCRIPT" && grep -cF 'exit 0' "$SCRIPT" | grep -E '^[1-9][0-9]*$' >/dev/null; then
  ok "give-up path still notifies and exits 0 (never restarts, never a nonzero exit that could trip an external supervisor into restarting Dolt)"
else
  bad "give-up path's notify/exit-0 wiring looks different than expected"
fi

# ── is_disk_margin_refusal() (ga-8f1uh0) ──────────────────────────────────────
echo ""
echo "── is_disk_margin_refusal() (ga-8f1uh0) ──"

type is_disk_margin_refusal >/dev/null 2>&1 \
  && ok "is_disk_margin_refusal defined by lib-mode source" \
  || { bad "is_disk_margin_refusal NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

# ── real captured refusal text (dolt-backup-reseed.sh's own die() message) → MUST match ──
REAL_DISK_ERR="ABORTADO: disco insuficiente. NÃO iniciando: um sync que enche o disco no meio é exatamente como se corrompe o Dolt (precedente: ga-vs55, 14/07)."
is_disk_margin_refusal "$REAL_DISK_ERR" && ok "real captured disk-margin refusal → detected" || bad "real captured disk-margin refusal NOT detected"

# ── other reseed failure reasons → must NOT match (these are real data-integrity
# signals and must still reach notify_fail, never get swallowed as "benign") ──
is_disk_margin_refusal "o backup novo NÃO RESTAURA. Nada foi trocado; o antigo segue intacto." \
  && bad "restore-failure message should NOT match disk-margin detector" \
  || ok "restore-failure message → not detected (stays a real notify_fail)"
is_disk_margin_refusal "o backup novo tem MENOS dado que a origem (100 < 200). Nada foi trocado." \
  && bad "count-mismatch message should NOT match disk-margin detector" \
  || ok "count-mismatch message → not detected (stays a real notify_fail)"
is_disk_margin_refusal "" && bad "empty string should NOT match" || ok "empty string → not detected"

# ── substring anywhere in a multi-line blob still matches (captured output is multi-line) ──
MULTI_DISK="line one
espaço: preciso ~11701MB, livre 5455MB
ABORTADO: disco insuficiente. NÃO iniciando: ...
line three"
is_disk_margin_refusal "$MULTI_DISK" && ok "substring mid-multiline blob → detected" || bad "multiline blob NOT detected"

# ── is_stale_residue_refusal() (ga-8f1uh0) ────────────────────────────────────
echo ""
echo "── is_stale_residue_refusal() (ga-8f1uh0) ──"

type is_stale_residue_refusal >/dev/null 2>&1 \
  && ok "is_stale_residue_refusal defined by lib-mode source" \
  || { bad "is_stale_residue_refusal NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

REAL_RESIDUE_ERR="ABORTADO: /Users/athos/gt/.gascity-gastown-hq/.dolt-backup/gastown.old já existe — resíduo de uma execução anterior. Investigue antes."
is_stale_residue_refusal "$REAL_RESIDUE_ERR" && ok "real captured residue refusal → detected" || bad "real captured residue refusal NOT detected"
is_stale_residue_refusal "$REAL_DISK_ERR" && bad "disk-margin message should NOT match residue detector" || ok "disk-margin message → not detected by residue detector"
is_disk_margin_refusal "$REAL_RESIDUE_ERR" && bad "residue message should NOT match disk-margin detector" || ok "residue message → not detected by disk-margin detector"
is_stale_residue_refusal "" && bad "empty string should NOT match" || ok "empty string → not detected"

# ── drift-guard: live script must actually define the constant + wire the helper ──
echo "── drift-guard: reseed-after-upload wiring present in live script (ga-8f1uh0) ──"
if grep -qF 'RESEED_AFTER_UPLOAD="${RESEED_AFTER_UPLOAD:-1}"' "$SCRIPT"; then
  ok "RESEED_AFTER_UPLOAD defaults to enabled (1) — the P1 fix is on by default, not just available"
else
  bad "RESEED_AFTER_UPLOAD default changed or missing — was the P1 fix silently disabled?"
fi
if grep -qF '_reseed_staging_if_enabled "$db"' "$SCRIPT"; then
  ok "per-db loop calls _reseed_staging_if_enabled — wiring is live, not dead code"
else
  bad "_reseed_staging_if_enabled is defined but never called in the per-db loop"
fi
RESEED_CALL_LINE=$(grep -nF '_reseed_staging_if_enabled "$db"' "$SCRIPT" | head -1 | cut -d: -f1)
OK_INCR_LINE=$(grep -nF 'ok=$((ok+1))' "$SCRIPT" | head -1 | cut -d: -f1)
if [ -n "$RESEED_CALL_LINE" ] && [ -n "$OK_INCR_LINE" ] && [ "$RESEED_CALL_LINE" -gt "$OK_INCR_LINE" ]; then
  ok "reseed call happens AFTER ok=\$((ok+1)) — its own outcome never corrupts the core backup's ok/failed counters"
else
  bad "reseed call is not positioned after the ok counter increment"
fi
if grep -qF 'RESEED_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dolt-backup-reseed.sh"' "$SCRIPT"; then
  ok "RESEED_SCRIPT resolves relative to this script's own directory (not a hardcoded absolute path)"
else
  bad "RESEED_SCRIPT wiring missing or changed shape"
fi

# ── _reseed_staging_if_enabled() (ga-8f1uh0) — exercised live with a stub reseed
# script and a stub notify binary (not just a drift-guard grep): proves the
# disk-margin/other-failure split actually gates notify_fail, and that the
# opt-out flag works. Real dolt-backup-reseed.sh and real notify are NEVER called.
echo "── _reseed_staging_if_enabled() (ga-8f1uh0) — simulated stub test ──"

type _reseed_staging_if_enabled >/dev/null 2>&1 \
  && ok "_reseed_staging_if_enabled defined by lib-mode source" \
  || { bad "_reseed_staging_if_enabled NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

RESEED_STUB_DIR="$(mktemp -d)"
NOTIFY_STUB_CALLS="$(mktemp)"
RESEED_TEST_LOG="$(mktemp)"
cat > "$RESEED_STUB_DIR/reseed.sh" <<'STUB'
#!/bin/bash
case "${RESEED_STUB_MODE:-ok}" in
  ok) echo "=== re-seed de '$1' concluído com sucesso ==="; exit 0 ;;
  disk) echo "ABORTADO: disco insuficiente. NÃO iniciando: ..."; exit 1 ;;
  residue) echo "ABORTADO: .dolt-backup/$1.old já existe — resíduo de uma execução anterior. Investigue antes."; exit 1 ;;
  other) echo "ABORTADO: o backup novo NÃO RESTAURA. Nada foi trocado."; exit 1 ;;
  # ga-0m4fqu: low-disk run, killed by the guard's timeout AFTER the swap, during the S3 publish.
  postswap) echo "modo de baixo disco: antigo liberado (~2.0G). ATENÇÃO: '$1' fica SEM BACKUP LOCAL até a verificação abaixo terminar -- o S3 é o único fallback nesta janela."
            echo "trocado (modo de baixo disco — sem período de .old)."
            echo "INTERROMPIDO por TERM DEPOIS da troca: a troca terminou e o backup novo foi verificado por restore."; exit 143 ;;
esac
STUB
chmod +x "$RESEED_STUB_DIR/reseed.sh"
cat > "$RESEED_STUB_DIR/notify" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$NOTIFY_STUB_CALLS"
exit 0
STUB
chmod +x "$RESEED_STUB_DIR/notify"
export NOTIFY_STUB_CALLS

# Scenario A: reseed succeeds → logged OK, notify NOT called.
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=ok LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 0 ] && ok "scenario A (reseed OK): returns success" || bad "scenario A (reseed OK): expected success, got rc=$RC"
grep -qF "staging reseed OK" "$RESEED_TEST_LOG" && ok "scenario A: logged the OK line" || bad "scenario A: missing OK log line"
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario A: notify should NOT fire on success" || ok "scenario A: notify correctly not called"

# Scenario B: reseed refuses for disk margin → logged skip, notify NOT called
# (expected/benign — would be daily noise until space recovers on its own).
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 0 ] && ok "scenario B (disk-margin refusal): returns success (soft-skip, not a failure)" || bad "scenario B (disk-margin refusal): expected soft-skip rc=0, got rc=$RC"
grep -qF "skipped — insufficient disk margin" "$RESEED_TEST_LOG" && ok "scenario B: logged the skip line" || bad "scenario B: missing skip log line"
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario B: notify should NOT fire on an expected disk-margin refusal" || ok "scenario B: notify correctly not called"

# Scenario B2 (ga-i99qsp, invariant d): a margin refusal that REPEATS must
# escalate to one notify_fail per streak (MARGIN_REFUSAL_ALARM_THRESHOLD),
# not stay silent forever — the old scenario B above only proves the FIRST
# occurrence stays quiet; this proves the streak actually gets tracked, one
# db's streak doesn't bleed into another's, and success resets it.
echo "── margin-refusal streak counter (ga-i99qsp, invariant d) ──"
MARGIN_STATE_DIR="$(mktemp -d)"
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
for i in 1 2; do
  RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
    RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
    MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
    _reseed_staging_if_enabled "streakdb"
done
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario B2: notify should NOT have fired yet after only 2 of 3 consecutive refusals" || ok "scenario B2: notify correctly silent through refusals 1-2 of 3"
grep -qF "1/3 rodadas" "$RESEED_TEST_LOG" && ok "scenario B2: log shows the streak count (1/3) on the first refusal" || bad "scenario B2: missing the streak-count log line"

RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
  _reseed_staging_if_enabled "streakdb"
[ -s "$NOTIFY_STUB_CALLS" ] && ok "scenario B2: notify FIRES on the 3rd consecutive refusal (streak reached threshold)" || bad "scenario B2: notify should have fired on the 3rd consecutive refusal"
grep -qF "3 rodadas seguidas" "$NOTIFY_STUB_CALLS" && ok "scenario B2: notify message names the streak length" || bad "scenario B2: notify message should name the streak length"

: > "$NOTIFY_STUB_CALLS"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
  _reseed_staging_if_enabled "streakdb"
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario B2: notify should NOT fire again immediately after alarming — the streak must reset" || ok "scenario B2: streak resets after alarming (4th refusal alone doesn't re-fire)"

: > "$NOTIFY_STUB_CALLS"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
  _reseed_staging_if_enabled "otherdb"
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario B2: a DIFFERENT db's first refusal must not inherit streakdb's count" || ok "scenario B2: per-db streaks are independent (otherdb's 1st refusal doesn't alarm)"

RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=ok LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
  _reseed_staging_if_enabled "otherdb"
: > "$NOTIFY_STUB_CALLS"
for i in 1 2; do
  RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
    RESEED_STUB_MODE=disk LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
    MARGIN_REFUSAL_STATE_DIR="$MARGIN_STATE_DIR" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
    _reseed_staging_if_enabled "otherdb"
done
[ -s "$NOTIFY_STUB_CALLS" ] && bad "scenario B2: a success in between must reset the streak (2 refusals after an OK should not alarm at threshold 3)" || ok "scenario B2: a reseed success resets the streak — a later run of failures needs the full streak again"
rm -rf "$MARGIN_STATE_DIR" 2>/dev/null || true

# Scenario C: reseed fails for a NON-disk reason → logged FAILED, notify_fail DOES fire.
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=other LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 1 ] && ok "scenario C (non-disk failure): returns failure" || bad "scenario C (non-disk failure): expected rc=1, got rc=$RC"
grep -qF "staging reseed FAILED" "$RESEED_TEST_LOG" && ok "scenario C: logged the FAILED line" || bad "scenario C: missing FAILED log line"
[ -s "$NOTIFY_STUB_CALLS" ] && ok "scenario C: notify_fail correctly fired for a real (non-disk) failure" || bad "scenario C: notify_fail should have fired — a data-integrity signal must never go silent"

# Scenario C2: reseed refuses for stale .old/.new residue → logged BLOCKED,
# notify_fail DOES fire (not self-healing — needs a human to clear it once)
# with a message naming the specific path to remove.
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=residue LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  BACKUP_ROOT="/fake/.dolt-backup" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 1 ] && ok "scenario C2 (residue refusal): returns failure" || bad "scenario C2 (residue refusal): expected rc=1, got rc=$RC"
grep -qF "staging reseed BLOCKED" "$RESEED_TEST_LOG" && ok "scenario C2: logged the BLOCKED line" || bad "scenario C2: missing BLOCKED log line"
grep -qF "resíduo" "$NOTIFY_STUB_CALLS" && grep -qF "/fake/.dolt-backup/testdb.new" "$NOTIFY_STUB_CALLS" && ok "scenario C2: notify message names the residue cause AND the actual path(s) (actionable, not generic)" || bad "scenario C2: notify message should name the residue cause and the path"

# Scenarios C3/C4 (ga-0m4fqu): "remove it by hand" is advice only while the PRIMARY
# is good. Measured 15/10: a guard-triggered reseed killed after it freed the
# primary left a complete <db>.new beside NO primary; the old alarm said "remova à
# mão" and named "<db>.old" — a path that did not exist — about the only local copy.
# C3: primary HAS a manifest, residue is a .new → removal advice, naming the .new.
C3_ROOT="$(mktemp -d /tmp/s3backup-selftest-c3.XXXXXX)"
mkdir -p "$C3_ROOT/testdb" "$C3_ROOT/testdb.new"; echo m > "$C3_ROOT/testdb/manifest"; echo m > "$C3_ROOT/testdb.new/manifest"
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=residue LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  BACKUP_ROOT="$C3_ROOT" \
  _reseed_staging_if_enabled "testdb"
grep -qF "$C3_ROOT/testdb.new" "$NOTIFY_STUB_CALLS" && ok "scenario C3: names the residue that actually exists ($C3_ROOT/testdb.new)" || bad "scenario C3: should name the .new that exists"
grep -qF "testdb.old" "$NOTIFY_STUB_CALLS" && bad "scenario C3: names a testdb.old that does not exist (the old text's flaw)" || ok "scenario C3: does not name a residue path that is not there"
grep -qF -e "--release-stale-new testdb" "$NOTIFY_STUB_CALLS" && ok "scenario C3: primary has a manifest → points at the tool that removes a .new WITH an S3 proof" || bad "scenario C3: should point at --release-stale-new"
# gate-fix 1 (low): a manifest that is present does not prove the primary restores (a cut rm -rf can
# leave the manifest and lose tables), so even here the alarm must not say "delete by hand".
grep -qF "remova" "$NOTIFY_STUB_CALLS" && bad "scenario C3: still tells the reader to remove the residue by hand on the strength of a manifest" || ok "scenario C3: no 'remova à mão' — a present manifest is a gate, not a proof"
grep -qF "NÃO prova que ela restaura" "$NOTIFY_STUB_CALLS" && ok "scenario C3: says the manifest does not prove the primary restores" || bad "scenario C3: should say a manifest is not proof"
rm -rf "$C3_ROOT"
# C4: primary ABSENT, .new has a manifest → it may be the only local copy: never "remova".
C4_ROOT="$(mktemp -d /tmp/s3backup-selftest-c4.XXXXXX)"
mkdir -p "$C4_ROOT/testdb.new"; echo m > "$C4_ROOT/testdb.new/manifest"
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=residue LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  BACKUP_ROOT="$C4_ROOT" \
  _reseed_staging_if_enabled "testdb"
grep -qF "ÚNICA cópia local" "$NOTIFY_STUB_CALLS" && grep -qF "NÃO apague" "$NOTIFY_STUB_CALLS" && ok "scenario C4: primary absent → alarm says the residue may be the ONLY local copy and not to delete it" || bad "scenario C4: with no primary the alarm must warn against deleting"
grep -qF "remova" "$NOTIFY_STUB_CALLS" && bad "scenario C4: tells the reader to remove the only local copy" || ok "scenario C4: no removal advice when the primary is not proven"
grep -qF -e "--promote-new-after-release testdb" "$NOTIFY_STUB_CALLS" && ok "scenario C4: points at the promote path that verifies by restore" || bad "scenario C4: should point at --promote-new-after-release"
# C5: primary dir exists but its manifest is EMPTY → same as absent (empty is not "proven good").
C5_ROOT="$(mktemp -d /tmp/s3backup-selftest-c5.XXXXXX)"
mkdir -p "$C5_ROOT/testdb" "$C5_ROOT/testdb.new"; : > "$C5_ROOT/testdb/manifest"; echo m > "$C5_ROOT/testdb.new/manifest"
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=residue LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  BACKUP_ROOT="$C5_ROOT" \
  _reseed_staging_if_enabled "testdb"
grep -qF "NÃO apague" "$NOTIFY_STUB_CALLS" && ok "scenario C5: empty primary manifest is not 'proven good' → cautious text" || bad "scenario C5: an empty manifest must not unlock the removal advice"
rm -rf "$C4_ROOT" "$C5_ROOT"

# C6 (gate-fix 1): the reseed was killed AFTER its swap succeeded. Its captured output still holds the
# low-disk status line "fica SEM BACKUP LOCAL até a verificação ... terminar", written BEFORE the
# verification -- that stale line must not raise the CRITICAL "a reconstrução FALHOU" alarm.
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
  RESEED_STUB_MODE=postswap LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 1 ] && ok "scenario C6 (killed after the swap): returns failure (the run did not finish)" || bad "scenario C6: expected rc=1, got rc=$RC"
grep -qF "SEM BACKUP LOCAL" "$NOTIFY_STUB_CALLS" && bad "scenario C6: paged the lost-local-backup alarm for a run whose swap SUCCEEDED" || ok "scenario C6: no false 'SEM BACKUP LOCAL' page — the swap had succeeded"
grep -qF "CRÍTICO" "$RESEED_TEST_LOG" && bad "scenario C6: logged the CRÍTICO line" || ok "scenario C6: no CRÍTICO line in the log"

# Scenario D: RESEED_AFTER_UPLOAD=0 → reseed script never even invoked.
: > "$NOTIFY_STUB_CALLS"; : > "$RESEED_TEST_LOG"
RESEED_MARKER_FILE="$(mktemp -u)"   # deliberately not created — its existence after the call is the tell
export RESEED_MARKER_FILE
cat > "$RESEED_STUB_DIR/reseed_marker.sh" <<'STUB'
#!/bin/bash
touch "$RESEED_MARKER_FILE"
exit 0
STUB
chmod +x "$RESEED_STUB_DIR/reseed_marker.sh"
RESEED_SCRIPT="$RESEED_STUB_DIR/reseed_marker.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=0 \
  LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
  _reseed_staging_if_enabled "testdb"
RC=$?
[ "$RC" -eq 0 ] && ok "scenario D (opt-out): returns success (no-op)" || bad "scenario D (opt-out): expected rc=0, got rc=$RC"
[ -e "$RESEED_MARKER_FILE" ] && bad "scenario D: RESEED_AFTER_UPLOAD=0 must skip invoking the reseed script entirely" || ok "scenario D: reseed script correctly never invoked when disabled"
rm -f "$RESEED_MARKER_FILE" 2>/dev/null || true
unset RESEED_MARKER_FILE

# ── the reseed's bloat gate (ga-sh8t23.5) ────────────────────────────────────────────────────────────────────
# Measured 17/10, whatsapp_automation (live 2.0GB, staging 1.96GB = 98%): the nightly reseed took the volume's free
# space from ~5.5GB to 1.5GB for ~4 minutes — the 04:00 "disk critical" — to shrink the staging by 100MB. The gate:
# reseed only when the staging is at least RESEED_MIN_BLOAT_PCT% of the live store; a staging that cannot be
# measured is a third answer and keeps the nightly reseed. The reseed script itself is a stub that leaves a
# marker, so "was it invoked" is asked of the filesystem, not of the log.
echo "── _reseed_staging_if_enabled() bloat gate (ga-sh8t23.5) ──"

cat > "$RESEED_STUB_DIR/reseed_gate.sh" <<'STUB'
#!/bin/bash
touch "$RESEED_MARKER_FILE"
case "${RESEED_STUB_MODE:-ok}" in
  disk) echo "ABORTADO: disco insuficiente. NÃO iniciando: ..."; exit 1 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$RESEED_STUB_DIR/reseed_gate.sh"

G_CITY="$(mktemp -d /tmp/s3backup-selftest-gate.XXXXXX)"
G_ROOT="$G_CITY/.dolt-backup"
G_STATE="$(mktemp -d /tmp/s3backup-selftest-gate-state.XXXXXX)"
# gate_mkdb <db> <live_kb> <staging_kb> — real files of real size, so `du -sk` reads real blocks.
gate_mkdb() {
  local d="$1" live="$2" stage="$3"
  rm -rf "$G_CITY/.beads/dolt/$d" "$G_ROOT/$d"
  mkdir -p "$G_CITY/.beads/dolt/$d" "$G_ROOT/$d"
  if [ "$live" -gt 0 ]; then dd if=/dev/zero of="$G_CITY/.beads/dolt/$d/data" bs=1024 count="$live" 2>/dev/null; fi
  if [ "$stage" -gt 0 ]; then dd if=/dev/zero of="$G_ROOT/$d/data" bs=1024 count="$stage" 2>/dev/null; fi
}
# gate_call <db> <min_pct> [stub-mode] — runs the wrapper against the fixture city; sets GATE_RC and GATE_RAN
# (1 only if the reseed script was actually invoked) and leaves its log in $RESEED_TEST_LOG, notify calls in
# $NOTIFY_STUB_CALLS.
gate_call() {
  local d="$1" min="$2" mode="${3:-ok}"
  RESEED_MARKER_FILE="$(mktemp -u)"; export RESEED_MARKER_FILE
  : > "$RESEED_TEST_LOG"; : > "$NOTIFY_STUB_CALLS"
  CITY="$G_CITY" BACKUP_ROOT="$G_ROOT" RESEED_MIN_BLOAT_PCT="$min" RESEED_STUB_MODE="$mode" \
    RESEED_SCRIPT="$RESEED_STUB_DIR/reseed_gate.sh" RESEED_TIMEOUT_SECS=5 RESEED_AFTER_UPLOAD=1 \
    LOG="$RESEED_TEST_LOG" NOTIFY="$RESEED_STUB_DIR/notify" \
    MARGIN_REFUSAL_STATE_DIR="$G_STATE" MARGIN_REFUSAL_ALARM_THRESHOLD=3 \
    _reseed_staging_if_enabled "$d"
  GATE_RC=$?
  if [ -e "$RESEED_MARKER_FILE" ]; then GATE_RAN=1; else GATE_RAN=0; fi
  rm -f "$RESEED_MARKER_FILE"; unset RESEED_MARKER_FILE
}
gate_pct() { CITY="$G_CITY" BACKUP_ROOT="$G_ROOT" _staging_bloat_pct "$1"; }

# G0 — wiring: the shipped default is 150, and the gate sits BEFORE the reseed script is run.
if ( unset RESEED_MIN_BLOAT_PCT; DOLT_S3_BACKUP_LIB=1; . "$SCRIPT"; [ "$RESEED_MIN_BLOAT_PCT" = "150" ] ) >/dev/null 2>&1; then
  ok "G0: RESEED_MIN_BLOAT_PCT defaults to 150 when nothing sets it (the gate is on by default, not just available)"
else bad "G0: RESEED_MIN_BLOAT_PCT does not default to 150 — the gate would ship off or at another threshold"; fi
G_FN="$(declare -f _reseed_staging_if_enabled)"
G_LEAN_POS="$(printf '%s\n' "$G_FN" | grep -n '_reseed_staging_is_lean "\$db"' | head -1 | cut -d: -f1)"
G_RUN_POS="$(printf '%s\n' "$G_FN" | grep -n '"\$RESEED_SCRIPT" "\$db"' | head -1 | cut -d: -f1)"
if [ -n "$G_LEAN_POS" ] && [ -n "$G_RUN_POS" ] && [ "$G_LEAN_POS" -lt "$G_RUN_POS" ]; then
  ok "G0: _reseed_staging_if_enabled asks the gate before it runs the reseed script (lines $G_LEAN_POS < $G_RUN_POS)"
else bad "G0: the gate is not wired ahead of the reseed script (gate line='${G_LEAN_POS:-none}', run line='${G_RUN_POS:-none}')"; fi

# G1 — THE MEASURED CASE: staging at ~98% of live, threshold 150 → the reseed is NOT invoked, nothing is paged,
# the log says why. Before the gate the same call ran the reseed script.
gate_mkdb wadb 2000 1960
G_PCT="$(gate_pct wadb)"
gate_call wadb 150
if [ "$GATE_RC" -eq 0 ] && [ "$GATE_RAN" -eq 0 ] && grep -qF "staging reseed not needed" "$RESEED_TEST_LOG" \
   && grep -qF "staging at ${G_PCT}%" "$RESEED_TEST_LOG" && [ ! -s "$NOTIFY_STUB_CALLS" ] && [ "${G_PCT:-0}" -ge 90 ] && [ "${G_PCT:-999}" -le 100 ]; then
  ok "G1: staging at ${G_PCT}% of live (threshold 150) → reseed NOT invoked, rc 0, logged with the measured %, no page"
else bad "G1: rc=$GATE_RC ran=$GATE_RAN pct='${G_PCT:-?}' log=$(tr '\n' '|' < "$RESEED_TEST_LOG") notify=$(tr '\n' '|' < "$NOTIFY_STUB_CALLS")"; fi

# G2 — a really bloated staging (the 09-16 shape, 300%) → the reseed runs exactly as before.
gate_mkdb wadb 2000 6000
gate_call wadb 150
if [ "$GATE_RC" -eq 0 ] && [ "$GATE_RAN" -eq 1 ] && grep -qF "(>= 150%) — reseed needed" "$RESEED_TEST_LOG" && grep -qF "staging reseed OK" "$RESEED_TEST_LOG"; then
  ok "G2: staging at 300% of live → the reseed script IS invoked and its success is logged as before"
else bad "G2: rc=$GATE_RC ran=$GATE_RAN log=$(tr '\n' '|' < "$RESEED_TEST_LOG")"; fi

# G3 — the boundary is "at least": threshold == measured % runs the reseed, threshold == measured % + 1 skips it.
gate_mkdb wadb 2000 3000
G_PCT="$(gate_pct wadb)"
gate_call wadb "$G_PCT"
G3A_RAN="$GATE_RAN"
gate_call wadb $(( G_PCT + 1 ))
G3B_RAN="$GATE_RAN"
if [ -n "$G_PCT" ] && [ "$G3A_RAN" -eq 1 ] && [ "$G3B_RAN" -eq 0 ]; then
  ok "G3: threshold == measured ${G_PCT}% → reseed runs; threshold ${G_PCT}+1 → skipped (the threshold is a minimum, inclusive)"
else bad "G3: pct='${G_PCT:-?}' at-threshold ran=$G3A_RAN above-threshold ran=$G3B_RAN"; fi

# G4 — a staging that cannot be MEASURED is neither "small" nor "bloated": the nightly reseed runs as it always did,
# and the log says the number was missing. Three ways to be unmeasurable: no staging dir, no live dir, a live store
# that measures 0.
gate_mkdb wadb 2000 1960; rm -rf "$G_ROOT/wadb"
gate_call wadb 150
G4A_RAN="$GATE_RAN"; G4A_LOG="$(cat "$RESEED_TEST_LOG")"
gate_mkdb wadb 2000 1960; rm -rf "$G_CITY/.beads/dolt/wadb"
gate_call wadb 150
G4B_RAN="$GATE_RAN"; G4B_LOG="$(cat "$RESEED_TEST_LOG")"
gate_mkdb wadb 0 1960
gate_call wadb 150
G4C_RAN="$GATE_RAN"; G4C_LOG="$(cat "$RESEED_TEST_LOG")"
if [ "$G4A_RAN" -eq 1 ] && [ "$G4B_RAN" -eq 1 ] && [ "$G4C_RAN" -eq 1 ] \
   && printf '%s' "$G4A_LOG" | grep -qF "could not measure" && printf '%s' "$G4B_LOG" | grep -qF "could not measure" && printf '%s' "$G4C_LOG" | grep -qF "could not measure"; then
  ok "G4: no staging dir / no live dir / live measures 0 → each is 'could not measure': the reseed still runs, and the log says so"
else bad "G4: ran a/b/c=$G4A_RAN/$G4B_RAN/$G4C_RAN logs=[$G4A_LOG] [$G4B_LOG] [$G4C_LOG]"; fi

# G4d — a partly unreadable staging: `du` exits 1 with a total that OMITS the unreadable subtree (measured: 100 for a
# 200KB tree). That total is a guess, so it is "could not measure", never a low percentage that skips the reseed.
gate_mkdb wadb 2000 1960
mkdir -p "$G_ROOT/wadb/sub"; dd if=/dev/zero of="$G_ROOT/wadb/sub/x" bs=1024 count=1500 2>/dev/null; chmod 000 "$G_ROOT/wadb/sub"
gate_call wadb 150
chmod 755 "$G_ROOT/wadb/sub" 2>/dev/null || true
if [ "$GATE_RAN" -eq 1 ] && grep -qF "could not measure" "$RESEED_TEST_LOG" && ! grep -qF "staging reseed not needed" "$RESEED_TEST_LOG"; then
  ok "G4d: a staging du only half-read (exit 1, partial total) → 'could not measure', reseed runs; never read as a small %"
else bad "G4d: ran=$GATE_RAN log=$(tr '\n' '|' < "$RESEED_TEST_LOG")"; fi

# G5 — RESEED_MIN_BLOAT_PCT=0 is the old behaviour: lean staging, reseed runs, nothing measured or logged.
gate_mkdb wadb 2000 1960
gate_call wadb 0
if [ "$GATE_RAN" -eq 1 ] && ! grep -qF "staging reseed not needed" "$RESEED_TEST_LOG" && ! grep -qF "could not measure" "$RESEED_TEST_LOG"; then
  ok "G5: RESEED_MIN_BLOAT_PCT=0 → the nightly reseed runs even on a lean staging (the old behaviour is one knob away)"
else bad "G5: ran=$GATE_RAN log=$(tr '\n' '|' < "$RESEED_TEST_LOG")"; fi

# G6 — an unusable knob does not switch the gate off: it is read as 150, loudly.
gate_mkdb wadb 2000 1960
gate_call wadb "abc"
G6A_RAN="$GATE_RAN"; G6A_LOG="$(cat "$RESEED_TEST_LOG")"
gate_mkdb wadb 2000 6000
gate_call wadb "abc"
if [ "$G6A_RAN" -eq 0 ] && printf '%s' "$G6A_LOG" | grep -qF "is not a number — using 150" && [ "$GATE_RAN" -eq 1 ]; then
  ok "G6: RESEED_MIN_BLOAT_PCT='abc' → treated as 150 (lean staging skipped with a log line, bloated one still reseeded)"
else bad "G6: lean ran=$G6A_RAN bloated ran=$GATE_RAN log=[$G6A_LOG]"; fi

# G7 — a night that needed no reseed breaks the margin-refusal streak. Refusal, refusal, a lean night, refusal:
# the last one is the FIRST of a new streak ("1/3"), not the third of an old one — no page.
rm -rf "$G_STATE"; G_STATE="$(mktemp -d /tmp/s3backup-selftest-gate-state.XXXXXX)"
gate_mkdb wadb 2000 6000
gate_call wadb 150 disk; gate_call wadb 150 disk
gate_mkdb wadb 2000 1960
gate_call wadb 150 disk
G7_LEAN_RAN="$GATE_RAN"
gate_mkdb wadb 2000 6000
gate_call wadb 150 disk
if [ "$G7_LEAN_RAN" -eq 0 ] && grep -qF "1/3 rodadas" "$RESEED_TEST_LOG" && [ ! -s "$NOTIFY_STUB_CALLS" ]; then
  ok "G7: a lean night between two refusals resets the streak (the next refusal logs 1/3 and nothing is paged)"
else bad "G7: lean ran=$G7_LEAN_RAN log=$(tr '\n' '|' < "$RESEED_TEST_LOG") notify=$(tr '\n' '|' < "$NOTIFY_STUB_CALLS")"; fi
# ...and the control: three refusals with a BLOATED staging in a row still page (the gate hides no real alarm).
rm -rf "$G_STATE"; G_STATE="$(mktemp -d /tmp/s3backup-selftest-gate-state.XXXXXX)"
gate_mkdb wadb 2000 6000
gate_call wadb 150 disk; gate_call wadb 150 disk; gate_call wadb 150 disk
if [ -s "$NOTIFY_STUB_CALLS" ] && grep -qF "3 rodadas seguidas" "$NOTIFY_STUB_CALLS"; then
  ok "G7: three consecutive refusals on a bloated staging still page (the gate does not hide a real alarm)"
else bad "G7 control: notify=$(tr '\n' '|' < "$NOTIFY_STUB_CALLS")"; fi

chmod -R u+rwx "$G_CITY" 2>/dev/null || true
rm -rf "$G_CITY" "$G_STATE" 2>/dev/null || true
unset -f gate_mkdb gate_call gate_pct

rm -rf "$RESEED_STUB_DIR" 2>/dev/null || true
rm -f "$NOTIFY_STUB_CALLS" "$RESEED_TEST_LOG" 2>/dev/null || true
unset NOTIFY_STUB_CALLS

# ── _seconds_until_hhmm() (ga-9626dq) — pure wall-clock helper ──────────────
# Every other db keeps the uniform RESEED_TIMEOUT_SECS unchanged; only hq gets
# a bigger budget, capped so it still finishes before dolt-compact-routine's
# own 04:30 launchd start. now_epoch is injectable so this never touches the
# real clock.
echo ""
echo "── _seconds_until_hhmm() (ga-9626dq) ──"

type _seconds_until_hhmm >/dev/null 2>&1 \
  && ok "_seconds_until_hhmm defined by lib-mode source" \
  || { bad "_seconds_until_hhmm NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

# 2026-09-28 00:00:00 local -> epoch, using the same BSD/GNU fallback the
# production code uses, so the test's "now" is computed the identical way.
EPOCH_0000="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 00:00:00' '+%s' 2>/dev/null \
  || date -d '2026-09-28 00:00:00' '+%s')"
EPOCH_0406="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 04:06:00' '+%s' 2>/dev/null \
  || date -d '2026-09-28 04:06:00' '+%s')"
EPOCH_0429="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 04:29:00' '+%s' 2>/dev/null \
  || date -d '2026-09-28 04:29:00' '+%s')"

[ "$(_seconds_until_hhmm "04:30" "$EPOCH_0000")" = "16200" ] \
  && ok "00:00 -> 04:30 deadline: 16200s remaining" \
  || bad "00:00 -> 04:30 deadline: expected 16200, got $(_seconds_until_hhmm "04:30" "$EPOCH_0000")"

[ "$(_seconds_until_hhmm "04:30" "$EPOCH_0406")" = "1440" ] \
  && ok "04:06 -> 04:30 deadline: 1440s remaining (the real ga-9626dq timeline)" \
  || bad "04:06 -> 04:30 deadline: expected 1440, got $(_seconds_until_hhmm "04:30" "$EPOCH_0406")"

[ "$(_seconds_until_hhmm "04:30" "$EPOCH_0429")" = "60" ] \
  && ok "04:29 -> 04:30 deadline: 60s remaining" \
  || bad "04:29 -> 04:30 deadline: expected 60, got $(_seconds_until_hhmm "04:30" "$EPOCH_0429")"

# past the deadline already -> wraps to TOMORROW's occurrence, never negative
# or zero (a negative/zero "remaining" would look identical to "no time
# left today", but it actually means "the whole day is still ahead").
EPOCH_0500="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 05:00:00' '+%s' 2>/dev/null \
  || date -d '2026-09-28 05:00:00' '+%s')"
[ "$(_seconds_until_hhmm "04:30" "$EPOCH_0500")" = "84600" ] \
  && ok "05:00 (past deadline) -> wraps to tomorrow's 04:30 (84600s)" \
  || bad "05:00 past-deadline wrap: expected 84600, got $(_seconds_until_hhmm "04:30" "$EPOCH_0500")"

# exactly AT the deadline -> also wraps (>=0 must never mean "already expired")
EPOCH_0430="$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 04:30:00' '+%s' 2>/dev/null \
  || date -d '2026-09-28 04:30:00' '+%s')"
[ "$(_seconds_until_hhmm "04:30" "$EPOCH_0430")" = "86400" ] \
  && ok "exactly at 04:30 -> wraps to tomorrow (86400s), not 0" \
  || bad "exactly-at-deadline wrap: expected 86400, got $(_seconds_until_hhmm "04:30" "$EPOCH_0430")"

# ── _reseed_budget_secs_for() (ga-9626dq) — per-db timeout, hq-only override ─
echo ""
echo "── _reseed_budget_secs_for() (ga-9626dq) ──"

type _reseed_budget_secs_for >/dev/null 2>&1 \
  && ok "_reseed_budget_secs_for defined by lib-mode source" \
  || { bad "_reseed_budget_secs_for NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

# Every OTHER db must keep the uniform default unchanged, regardless of clock
# — this fix is scoped to hq alone; every other db already finishes inside
# the uniform budget, so widening it for them would only delay catching a
# genuinely stuck reseed.
RC_OTHER="$(RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 _reseed_budget_secs_for "gastown" "$EPOCH_0429")"
[ "$RC_OTHER" = "1800" ] \
  && ok "non-hq db keeps the uniform RESEED_TIMEOUT_SECS even 1 minute from the hq deadline" \
  || bad "non-hq db budget: expected 1800 (unchanged), got $RC_OTHER"

# hq far from the deadline: capped at RESEED_TIMEOUT_SECS_HQ, not the full
# time remaining (a bigger cap belongs in config, not silently unbounded).
RC_HQ_FAR="$(RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 _reseed_budget_secs_for "hq" "$EPOCH_0000")"
[ "$RC_HQ_FAR" = "3600" ] \
  && ok "hq far from deadline (16200s left): capped at RESEED_TIMEOUT_SECS_HQ=3600" \
  || bad "hq far-from-deadline budget: expected 3600 (capped), got $RC_HQ_FAR"

# hq close to the deadline: budget shrinks to whatever is actually left,
# never exceeding it even though the cap alone would allow more.
RC_HQ_CLOSE="$(RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 _reseed_budget_secs_for "hq" "$EPOCH_0406")"
[ "$RC_HQ_CLOSE" = "1440" ] \
  && ok "hq close to deadline (1440s left, the real 04:06 timeline): budget shrinks to 1440, not the 3600 cap" \
  || bad "hq close-to-deadline budget: expected 1440, got $RC_HQ_CLOSE"

# hq too close to the deadline to plausibly finish: returns 0 (caller must
# skip the attempt rather than start something timeout(1) will just kill).
RC_HQ_TOOCLOSE="$(RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 _reseed_budget_secs_for "hq" "$EPOCH_0429")"
[ "$RC_HQ_TOOCLOSE" = "0" ] \
  && ok "hq 60s from deadline (below the 300s floor): returns 0 — signals skip, not a tiny doomed attempt" \
  || bad "hq too-close-to-deadline budget: expected 0, got $RC_HQ_TOOCLOSE"

# ── wiring: _reseed_staging_if_enabled() actually uses the per-db budget,
# and skips (without invoking the reseed script at all) when it is 0 ──────
echo ""
echo "── _reseed_staging_if_enabled() honors the hq deadline (ga-9626dq) ──"

RESEED_STUB_DIR2="$(mktemp -d)"
RESEED_TEST_LOG2="$(mktemp)"
RESEED_MARKER_FILE2="$(mktemp -u)"
export RESEED_MARKER_FILE2
cat > "$RESEED_STUB_DIR2/reseed_marker.sh" <<'STUB'
#!/bin/bash
touch "$RESEED_MARKER_FILE2"
echo "=== re-seed de '$1' concluído com sucesso ==="
exit 0
STUB
chmod +x "$RESEED_STUB_DIR2/reseed_marker.sh"

# ga-9626dq gate-fix 1: without these two overrides, both calls below fall
# through to the REAL production defaults baked into the sourced script
# (RESEED_HQ_DEADLINE_SKIP_STATE_DIR=$CITY/.gc/logs/.dolt-reseed-hq-deadline-
# skips, NOTIFY=/Users/athos/.local/bin/notify) — a hermetic selftest must
# never touch either. Own stub, separate from the streak-counter block's
# below: that one asserts on notify content, this one only needs it inert.
cat > "$RESEED_STUB_DIR2/notify_quiet" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$RESEED_STUB_DIR2/notify_quiet"
HQ_DEADLINE_TEST_STATE_DIR2="$(mktemp -d)"

: > "$RESEED_TEST_LOG2"
RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
  RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
  RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$HQ_DEADLINE_TEST_STATE_DIR2" NOTIFY="$RESEED_STUB_DIR2/notify_quiet" \
  LOG="$RESEED_TEST_LOG2" \
  _reseed_staging_if_enabled "hq"
RC=$?
[ "$RC" -eq 0 ] && ok "hq skip-near-deadline: returns success (soft-skip, not a failure)" \
  || bad "hq skip-near-deadline: expected rc=0, got rc=$RC"
[ -e "$RESEED_MARKER_FILE2" ] \
  && bad "hq skip-near-deadline: reseed script must NOT be invoked when budget is 0" \
  || ok "hq skip-near-deadline: reseed script correctly never invoked"
grep -qF "not enough time before 04:30" "$RESEED_TEST_LOG2" \
  && ok "hq skip-near-deadline: log line explains why (deadline, not disk/other)" \
  || bad "hq skip-near-deadline: missing/wrong log line: $(cat "$RESEED_TEST_LOG2")"
rm -f "$RESEED_MARKER_FILE2" 2>/dev/null || true

# Same near-deadline instant, but a NON-hq db: must NOT skip — the deadline
# is scoped to hq only.
RESEED_MARKER_FILE2="$(mktemp -u)"
: > "$RESEED_TEST_LOG2"
RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
  RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
  RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$HQ_DEADLINE_TEST_STATE_DIR2" NOTIFY="$RESEED_STUB_DIR2/notify_quiet" \
  LOG="$RESEED_TEST_LOG2" \
  _reseed_staging_if_enabled "gastown"
RC=$?
[ "$RC" -eq 0 ] && ok "non-hq db near the same instant: returns success" \
  || bad "non-hq db near the same instant: expected rc=0, got rc=$RC"
[ -e "$RESEED_MARKER_FILE2" ] \
  && ok "non-hq db near the hq deadline: reseed script IS invoked (deadline doesn't apply to it)" \
  || bad "non-hq db near the hq deadline: reseed script should have been invoked"
rm -f "$RESEED_MARKER_FILE2" 2>/dev/null || true
unset RESEED_MARKER_FILE2

# ── deadline-skip streak counter (ga-9626dq, mirrors ga-i99qsp's margin
# streak) — a skip near the hq deadline that recurs every night must not
# stay silent forever (the exact "ga-3euoj shape" ga-i99qsp already hardened
# the disk-margin-refusal path against); it must escalate once per streak. ──
echo ""
echo "── hq deadline-skip streak counter (ga-9626dq) ──"
DEADLINE_NOTIFY_CALLS="$(mktemp)"
cat > "$RESEED_STUB_DIR2/notify" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$DEADLINE_NOTIFY_CALLS"
exit 0
STUB
chmod +x "$RESEED_STUB_DIR2/notify"
export DEADLINE_NOTIFY_CALLS
DEADLINE_SKIP_STATE_DIR="$(mktemp -d)"

: > "$DEADLINE_NOTIFY_CALLS"; : > "$RESEED_TEST_LOG2"
for i in 1 2; do
  RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
    RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
    RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
    RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
    LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
    _reseed_staging_if_enabled "hq"
done
[ -s "$DEADLINE_NOTIFY_CALLS" ] \
  && bad "deadline-skip streak: notify should NOT have fired yet after only 2 of 3 consecutive skips" \
  || ok "deadline-skip streak: correctly silent through skips 1-2 of 3"
grep -qF "1/3 rodadas" "$RESEED_TEST_LOG2" \
  && ok "deadline-skip streak: log shows the streak count (1/3) on the first skip" \
  || bad "deadline-skip streak: missing the streak-count log line: $(cat "$RESEED_TEST_LOG2")"

RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
  RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
  RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
  LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
  _reseed_staging_if_enabled "hq"
[ -s "$DEADLINE_NOTIFY_CALLS" ] \
  && ok "deadline-skip streak: notify FIRES on the 3rd consecutive skip (streak reached threshold)" \
  || bad "deadline-skip streak: notify should have fired on the 3rd consecutive skip"
grep -qF "3 rodadas seguidas" "$DEADLINE_NOTIFY_CALLS" \
  && ok "deadline-skip streak: notify message names the streak length" \
  || bad "deadline-skip streak: notify message should name the streak length"

: > "$DEADLINE_NOTIFY_CALLS"
RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
  RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
  RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
  LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
  _reseed_staging_if_enabled "hq"
[ -s "$DEADLINE_NOTIFY_CALLS" ] \
  && bad "deadline-skip streak: notify should NOT fire again immediately after alarming — the streak must reset" \
  || ok "deadline-skip streak: resets after alarming (4th skip alone doesn't re-fire)"

# A success (ample time before the deadline) resets the streak.
: > "$DEADLINE_NOTIFY_CALLS"
for i in 1 2; do
  RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
    RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
    RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
    RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
    LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
    _reseed_staging_if_enabled "hq"
done
RESEED_MARKER_FILE2="$(mktemp -u)"
export RESEED_MARKER_FILE2
RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
  RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
  RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0000" \
  RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
  LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
  _reseed_staging_if_enabled "hq"
[ -e "$RESEED_MARKER_FILE2" ] \
  && ok "deadline-skip streak: a success (ample time, EPOCH_0000) actually ran the reseed" \
  || bad "deadline-skip streak: success case should have invoked the reseed script"
rm -f "$RESEED_MARKER_FILE2" 2>/dev/null || true
unset RESEED_MARKER_FILE2
: > "$DEADLINE_NOTIFY_CALLS"
for i in 1 2; do
  RESEED_SCRIPT="$RESEED_STUB_DIR2/reseed_marker.sh" RESEED_AFTER_UPLOAD=1 \
    RESEED_TIMEOUT_SECS=1800 RESEED_TIMEOUT_SECS_HQ=3600 RESEED_HQ_DEADLINE_HHMM="04:30" \
    RESEED_HQ_MIN_BUDGET_SECS=300 RESEED_BUDGET_NOW_EPOCH="$EPOCH_0429" \
    RESEED_HQ_DEADLINE_SKIP_STATE_DIR="$DEADLINE_SKIP_STATE_DIR" RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD=3 \
    LOG="$RESEED_TEST_LOG2" NOTIFY="$RESEED_STUB_DIR2/notify" \
    _reseed_staging_if_enabled "hq"
done
[ -s "$DEADLINE_NOTIFY_CALLS" ] \
  && bad "deadline-skip streak: a success in between must reset the streak (2 skips after an OK should not alarm at threshold 3)" \
  || ok "deadline-skip streak: a reseed success resets the streak — a later run of skips needs the full streak again"

rm -rf "$DEADLINE_SKIP_STATE_DIR" 2>/dev/null || true
rm -f "$DEADLINE_NOTIFY_CALLS" 2>/dev/null || true
unset DEADLINE_NOTIFY_CALLS

rm -rf "$RESEED_STUB_DIR2" 2>/dev/null || true
rm -f "$RESEED_TEST_LOG2" 2>/dev/null || true

# ── drift-guard: live script must actually wire the per-db budget into the
# timeout call, not just define it as dead code ────────────────────────────
if grep -qF 'timeout_secs="$(_reseed_budget_secs_for "$db"' "$SCRIPT"; then
  ok "_reseed_staging_if_enabled computes its timeout via _reseed_budget_secs_for"
else
  bad "_reseed_staging_if_enabled does NOT call _reseed_budget_secs_for — hq override is dead code"
fi
if grep -qF 'timeout "$timeout_secs" "$RESEED_SCRIPT" "$db"' "$SCRIPT"; then
  ok "the timeout(1) call uses the computed per-db budget, not the raw RESEED_TIMEOUT_SECS"
else
  bad "the timeout(1) call still hardcodes RESEED_TIMEOUT_SECS — per-db override never reaches the actual command"
fi

echo ""
echo "── jsonl_sizes_match() (ga-7gfd34) ──"

type jsonl_sizes_match >/dev/null 2>&1 \
  && ok "jsonl_sizes_match defined by lib-mode source" \
  || { bad "jsonl_sizes_match NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

jsonl_sizes_match "100" "100" && ok "equal sizes → match" || bad "equal sizes should match"
jsonl_sizes_match "100" "99" && bad "different sizes should NOT match" || ok "different sizes → no match"
jsonl_sizes_match "" "100" && bad "empty local size should NOT match" || ok "empty local size → no match"
jsonl_sizes_match "100" "" && bad "empty s3 size should NOT match" || ok "empty s3 size → no match"
jsonl_sizes_match "" "" && bad "two empty sizes should NOT match" || ok "two empty sizes → no match"
jsonl_sizes_match "abc" "100" && bad "non-numeric local size should NOT match" || ok "non-numeric local size → no match"
jsonl_sizes_match "100" "None" && bad "non-numeric s3 size (e.g. aws CLI 'None') should NOT match" || ok "non-numeric s3 size → no match"
jsonl_sizes_match "0" "0" && ok "zero equals zero → match" || bad "zero should equal zero"

echo ""
echo "── jsonl_offsite_sync() (ga-7gfd34) — simulated aws stub, real bucket NEVER touched ──"

type jsonl_offsite_sync >/dev/null 2>&1 \
  && ok "jsonl_offsite_sync defined by lib-mode source" \
  || { bad "jsonl_offsite_sync NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }

AWS_STUB_DIR="$(mktemp -d)"
AWS_STUB_CALLS="$(mktemp)"
export AWS_STUB_CALLS
cat > "$AWS_STUB_DIR/aws" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$AWS_STUB_CALLS"
case "$1 $2" in
  "s3 sync")
    exit "${AWS_STUB_SYNC_EXIT:-0}"
    ;;
  "s3api head-object")
    if [ "${AWS_STUB_HEAD_EXIT:-0}" != "0" ]; then
      exit "$AWS_STUB_HEAD_EXIT"
    fi
    printf '%s\n' "${AWS_STUB_S3_SIZE:-0}"
    exit 0
    ;;
  *)
    echo "unhandled aws stub invocation: $*" >&2
    exit 1
    ;;
esac
STUB
chmod +x "$AWS_STUB_DIR/aws"

# ga-e4cbc5s: the verify target must exist in BOTH archive layouts; the flat hq.jsonl is gone with the day pieces, hq/config.jsonl (a small single table) is there in either
[ "$(sed -n 's/^JSONL_ARCHIVE_VERIFY_FILE="\([^"]*\)".*/\1/p' "$SCRIPT")" = "hq/config.jsonl" ] \
  && ok "jsonl mirror: the verify target is hq/config.jsonl (exists with the single documents and with the day pieces)" \
  || bad "jsonl mirror: JSONL_ARCHIVE_VERIFY_FILE is '$(sed -n 's/^JSONL_ARCHIVE_VERIFY_FILE="\([^"]*\)".*/\1/p' "$SCRIPT")', want hq/config.jsonl"
JSONL_TEST_DIR="$(mktemp -d)"
printf 'x%.0s' $(seq 1 100) > "$JSONL_TEST_DIR/hq.jsonl"   # exactly 100 bytes
JSONL_TEST_LOG="$(mktemp)"

# Scenario A: sync succeeds, sizes match → overall success.
: > "$AWS_STUB_CALLS"; : > "$JSONL_TEST_LOG"
if AWS="$AWS_STUB_DIR/aws" JSONL_ARCHIVE_DIR="$JSONL_TEST_DIR" JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" \
    BUCKET=testbucket S3=s3://testbucket LOG="$JSONL_TEST_LOG" S3_TIMEOUT=5 \
    AWS_STUB_SYNC_EXIT=0 AWS_STUB_S3_SIZE=100 \
    jsonl_offsite_sync; then
  ok "scenario A (sync ok, sizes match): returns success"
else
  bad "scenario A (sync ok, sizes match): should have returned success"
fi
grep -qF "verify OK" "$JSONL_TEST_LOG" && ok "scenario A: logged verify OK" || bad "scenario A: missing verify OK log line"
grep -qF -- '--exclude .git/*' "$AWS_STUB_CALLS" && ok "scenario A: sync call excluded .git" || bad "scenario A: sync call did NOT pass --exclude .git/*"
grep -qF -- '--delete' "$AWS_STUB_CALLS" && ok "scenario A: sync call prunes orphans (--delete), matching the per-db pattern" || bad "scenario A: sync call missing --delete"

# Scenario B: sync succeeds, sizes MISMATCH → failure, third-state-safe (never a silent pass).
: > "$AWS_STUB_CALLS"; : > "$JSONL_TEST_LOG"
if AWS="$AWS_STUB_DIR/aws" JSONL_ARCHIVE_DIR="$JSONL_TEST_DIR" JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" \
    BUCKET=testbucket S3=s3://testbucket LOG="$JSONL_TEST_LOG" S3_TIMEOUT=5 \
    AWS_STUB_SYNC_EXIT=0 AWS_STUB_S3_SIZE=999 \
    jsonl_offsite_sync; then
  bad "scenario B (sizes mismatch): should have returned failure"
else
  ok "scenario B (sizes mismatch): returns failure"
fi
grep -qF "verify FAILED" "$JSONL_TEST_LOG" && ok "scenario B: logged verify FAILED" || bad "scenario B: missing verify FAILED log line"

# Scenario C: aws s3 sync itself fails → failure, verify (head-object) never attempted.
: > "$AWS_STUB_CALLS"; : > "$JSONL_TEST_LOG"
if AWS="$AWS_STUB_DIR/aws" JSONL_ARCHIVE_DIR="$JSONL_TEST_DIR" JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" \
    BUCKET=testbucket S3=s3://testbucket LOG="$JSONL_TEST_LOG" S3_TIMEOUT=5 \
    AWS_STUB_SYNC_EXIT=1 \
    jsonl_offsite_sync; then
  bad "scenario C (sync fails): should have returned failure"
else
  ok "scenario C (sync fails): returns failure"
fi
grep -qF "aws s3 sync FAILED" "$JSONL_TEST_LOG" && ok "scenario C: logged aws s3 sync FAILED" || bad "scenario C: missing sync-failed log line"
grep -qF "head-object" "$AWS_STUB_CALLS" && bad "scenario C: verify (head-object) should NOT run when sync itself failed" || ok "scenario C: verify correctly skipped after sync failure"

# Scenario D: verify file absent locally (source looks empty/unpopulated) →
# the destructive --delete sync must be REFUSED entirely (return 2/skip), not
# attempted — an empty source with --delete would wipe the offsite copy.
: > "$AWS_STUB_CALLS"; : > "$JSONL_TEST_LOG"
EMPTY_JSONL_DIR="$(mktemp -d)"
AWS="$AWS_STUB_DIR/aws" JSONL_ARCHIVE_DIR="$EMPTY_JSONL_DIR" JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" \
    BUCKET=testbucket S3=s3://testbucket LOG="$JSONL_TEST_LOG" S3_TIMEOUT=5 \
    AWS_STUB_SYNC_EXIT=0 \
    jsonl_offsite_sync
JSONL_SCENARIO_D_RC=$?
[ "$JSONL_SCENARIO_D_RC" -eq 2 ] \
  && ok "scenario D (verify file absent): returns skip(2) — refuses a --delete sync against an unpopulated source" \
  || bad "scenario D (verify file absent): expected return code 2 (skip), got $JSONL_SCENARIO_D_RC"
grep -qF "SKIP" "$JSONL_TEST_LOG" && ok "scenario D: logged a SKIP line" || bad "scenario D: missing SKIP log line"
grep -qF "sync" "$AWS_STUB_CALLS" \
  && bad "scenario D: aws s3 sync should NEVER be invoked against an unpopulated source (--delete would wipe the offsite copy)" \
  || ok "scenario D: aws was never invoked — destructive sync correctly refused before running"
rm -rf "$EMPTY_JSONL_DIR" 2>/dev/null || true

# Scenario E: head-object itself errors (permissions/network) → treated as a
# verify FAILURE, never a silent pass — the "can't tell" case must fail closed.
: > "$AWS_STUB_CALLS"; : > "$JSONL_TEST_LOG"
if AWS="$AWS_STUB_DIR/aws" JSONL_ARCHIVE_DIR="$JSONL_TEST_DIR" JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" \
    BUCKET=testbucket S3=s3://testbucket LOG="$JSONL_TEST_LOG" S3_TIMEOUT=5 \
    AWS_STUB_SYNC_EXIT=0 AWS_STUB_HEAD_EXIT=1 \
    jsonl_offsite_sync; then
  bad "scenario E (head-object errors): should have returned failure, not a silent pass"
else
  ok "scenario E (head-object errors): returns failure — 'can't verify' fails closed"
fi
grep -qF "verify FAILED" "$JSONL_TEST_LOG" && ok "scenario E: logged verify FAILED" || bad "scenario E: missing verify FAILED log line"

rm -rf "$AWS_STUB_DIR" "$JSONL_TEST_DIR" 2>/dev/null || true
rm -f "$AWS_STUB_CALLS" "$JSONL_TEST_LOG" 2>/dev/null || true
unset AWS_STUB_CALLS

echo ""
echo "── drift-guard: jsonl offsite step wiring present in live script (ga-7gfd34) ──"
LOOP_DONE_LINE=$(grep -nF 'ok=$((ok+1))' "$SCRIPT" | head -1 | cut -d: -f1)
JSONL_CALL_LINE=$(grep -nF 'JSONL archive offsite mirror (ga-7gfd34)' "$SCRIPT" | head -1 | cut -d: -f1)
if [ -n "$LOOP_DONE_LINE" ] && [ -n "$JSONL_CALL_LINE" ] && [ "$JSONL_CALL_LINE" -gt "$LOOP_DONE_LINE" ]; then
  ok "jsonl offsite step is wired in AFTER the per-db loop ends (never inside it)"
else
  bad "jsonl offsite step position relative to the per-db loop looks wrong (or missing)"
fi
JSONL_WIRING_REGION="$(sed -n '/JSONL archive offsite mirror (ga-7gfd34)/,/publish a run fingerprint/p' "$SCRIPT")"
if printf '%s' "$JSONL_WIRING_REGION" | grep -F 'jsonl_offsite_sync' >/dev/null; then
  ok "jsonl_offsite_sync is actually called in the live flow, not just defined"
else
  bad "jsonl_offsite_sync is defined but never called — dead code"
fi
if printf '%s' "$JSONL_WIRING_REGION" | grep -F 'if [ "$failed" -eq 0 ]' >/dev/null; then
  bad "jsonl offsite step is gated on the per-db loop's success — must run even when a db backup FAILED"
else
  ok "jsonl offsite step is unconditional — runs even when a db backup above FAILED"
fi
if grep -qF 'jsonl_offsite=$JSONL_OFFSITE_STATUS' "$SCRIPT"; then
  ok "final run-complete summary counts jsonl offsite status separately from ok/failed/total"
else
  bad "final summary line does not report jsonl offsite status separately"
fi
if grep -qF 'notify_fail "backup off-box: cópia offsite do JSONL não subiu' "$SCRIPT"; then
  ok "jsonl offsite failure alerts via the SAME notify_fail channel, with the required message"
else
  bad "jsonl offsite failure does not notify with the expected message"
fi
if grep -qF 'if [ "$JSONL_OFFSITE_STATUS" = "failed" ]; then' "$SCRIPT"; then
  ok "jsonl offsite notify fires only on failed status (never on ok/skipped)"
else
  bad "jsonl offsite notify gating missing or changed shape"
fi
if grep -qF -- '--exclude ".git/*"' "$SCRIPT"; then
  ok "live script's jsonl sync excludes .git (~1.1GB of history no restore needs)"
else
  bad "live script's jsonl sync does not exclude .git"
fi

echo ""
echo "── AWS_REQUEST_CHECKSUM_CALCULATION=when_required (ga-tyaozh) ──"
# Root cause: aws-cli/botocore defaults to wrapping every S3 upload body in
# botocore.httpchecksum.AwsChunkedWrapper (checksum trailer). On a dropped
# connection, botocore's retry tries to rewind that wrapper; when the rewind
# raises, botocore reports UnseekableStreamError ("stream is not seekable")
# and aborts instead of completing the retry — this hit hq's backup for real
# on 2026-09-21 and cascaded into a city-wide disk-pressure outage. Setting
# this var to "when_required" skips the wrapper entirely for PutObject/
# UploadPart (requestChecksumRequired=false for both), verified empirically
# against the real bucket via `aws --debug s3 cp` (body becomes a plain,
# genuinely seekable s3transfer.utils.ReadFileChunk; zero AwsChunkedWrapper,
# zero Content-Encoding/Transfer-Encoding/X-Amz-Trailer headers).

if [ "${AWS_REQUEST_CHECKSUM_CALCULATION:-}" = "when_required" ]; then
  ok "AWS_REQUEST_CHECKSUM_CALCULATION=when_required after lib-mode source"
else
  bad "AWS_REQUEST_CHECKSUM_CALCULATION not 'when_required' after lib-mode source (got '${AWS_REQUEST_CHECKSUM_CALCULATION:-<unset>}') — the AwsChunkedWrapper 'stream is not seekable' upload defect (ga-tyaozh) is UNPROTECTED"
fi

# Real subprocess proof: a stubbed aws binary records what IT sees in ITS OWN
# environment when invoked by the actual (unmodified) jsonl_offsite_sync's
# real "$AWS" s3 sync call — proves the var is genuinely exported/inherited
# by a child process, not just set in this shell, without reimplementing the
# call site.
CHECKSUM_STUB_DIR="$(mktemp -d)"
CHECKSUM_STUB_ENV="$(mktemp)"
cat > "$CHECKSUM_STUB_DIR/aws" <<'STUB'
#!/bin/bash
case "$1 $2" in
  "s3 sync")
    printf '%s\n' "${AWS_REQUEST_CHECKSUM_CALCULATION:-<unset>}" >> "$CHECKSUM_STUB_ENV"
    exit 0
    ;;
  "s3api head-object")
    printf '100\n'
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
STUB
chmod +x "$CHECKSUM_STUB_DIR/aws"

CHECKSUM_TEST_DIR="$(mktemp -d)"
printf 'x%.0s' $(seq 1 100) > "$CHECKSUM_TEST_DIR/hq.jsonl"
CHECKSUM_TEST_LOG="$(mktemp)"
: > "$CHECKSUM_STUB_ENV"
AWS="$CHECKSUM_STUB_DIR/aws" CHECKSUM_STUB_ENV="$CHECKSUM_STUB_ENV" JSONL_ARCHIVE_DIR="$CHECKSUM_TEST_DIR" \
  JSONL_ARCHIVE_VERIFY_FILE="hq.jsonl" BUCKET=testbucket S3=s3://testbucket \
  LOG="$CHECKSUM_TEST_LOG" S3_TIMEOUT=5 jsonl_offsite_sync >/dev/null 2>&1

SEEN="$(cat "$CHECKSUM_STUB_ENV" 2>/dev/null)"
if [ "$SEEN" = "when_required" ]; then
  ok "a real child 'aws s3 sync' subprocess (via the live jsonl_offsite_sync call site) actually inherits AWS_REQUEST_CHECKSUM_CALCULATION=when_required"
else
  bad "child aws subprocess did not see AWS_REQUEST_CHECKSUM_CALCULATION=when_required (saw '${SEEN:-<nothing captured>}') — the export is not reaching the upload call"
fi

rm -rf "$CHECKSUM_STUB_DIR" "$CHECKSUM_TEST_DIR" 2>/dev/null || true
rm -f "$CHECKSUM_STUB_ENV" "$CHECKSUM_TEST_LOG" 2>/dev/null || true

echo "── drift-guard: export precedes every upload call site in the live script ──"
EXPORT_LINE=$(grep -nF 'export AWS_REQUEST_CHECKSUM_CALCULATION=when_required' "$SCRIPT" | head -1 | cut -d: -f1)
if [ -z "$EXPORT_LINE" ]; then
  bad "export AWS_REQUEST_CHECKSUM_CALCULATION=when_required line not found in live script at all"
else
  ok "export line present in live script (line $EXPORT_LINE)"
  for marker in \
    '"$AWS" s3 sync "$JSONL_ARCHIVE_DIR/"' \
    '"$AWS" s3 sync "$dest/" "$S3/$db/"' \
    '"$AWS" s3 cp "$META" "$S3/_meta/latest.json"' \
    '"$AWS" s3 cp "$META" "$S3/_meta/$(date' \
  ; do
    CALL_LINE=$(grep -nF "$marker" "$SCRIPT" | head -1 | cut -d: -f1)
    if [ -z "$CALL_LINE" ]; then
      bad "drift-guard: upload call site not found (script changed shape?): $marker"
    elif [ "$CALL_LINE" -gt "$EXPORT_LINE" ]; then
      ok "drift-guard: upload call at line $CALL_LINE comes after the export (line $EXPORT_LINE): $marker"
    else
      bad "drift-guard: upload call at line $CALL_LINE comes BEFORE the export (line $EXPORT_LINE) — unprotected: $marker"
    fi
  done
fi

echo ""
echo "── consecutive-failure-night escalation (ga-rt7ljo) ──"

for fn in _backup_fail_streak_note_failure _backup_fail_streak_note_success \
          _backup_fail_note do_mail_mayor notify_escalate _backup_escalate_if_needed; do
  type "$fn" >/dev/null 2>&1 \
    && ok "$fn defined by lib-mode source" \
    || bad "$fn NOT defined — lib mode broken"
done

# ── _backup_fail_streak_note_failure / _success — per-db independent streak,
# separate state/counter from the reseed margin-refusal streak above (this
# one tracks whether the off-box backup ITSELF succeeded on a given run).
echo "── _backup_fail_streak_note_failure / _success (per-db streak) ──"
BFS_STATE_DIR="$(mktemp -d)"

n1="$(BACKUP_FAIL_STREAK_DIR="$BFS_STATE_DIR" _backup_fail_streak_note_failure "hq")"
[ "$n1" = "1" ] && ok "1st failure for hq: streak=1" || bad "1st failure for hq: expected streak=1, got '$n1'"
n2="$(BACKUP_FAIL_STREAK_DIR="$BFS_STATE_DIR" _backup_fail_streak_note_failure "hq")"
[ "$n2" = "2" ] && ok "2nd consecutive failure for hq: streak=2" || bad "2nd consecutive failure for hq: expected streak=2, got '$n2'"

n_other="$(BACKUP_FAIL_STREAK_DIR="$BFS_STATE_DIR" _backup_fail_streak_note_failure "whatsapp_automation")"
[ "$n_other" = "1" ] && ok "a DIFFERENT db's first failure does not inherit hq's streak" || bad "cross-db streak leak: expected 1, got '$n_other'"

BACKUP_FAIL_STREAK_DIR="$BFS_STATE_DIR" _backup_fail_streak_note_success "hq"
n3="$(BACKUP_FAIL_STREAK_DIR="$BFS_STATE_DIR" _backup_fail_streak_note_failure "hq")"
[ "$n3" = "1" ] && ok "success resets hq's streak — next failure starts at 1 again" || bad "success did not reset streak: expected 1, got '$n3'"

rm -rf "$BFS_STATE_DIR" 2>/dev/null || true

# ── persistence failure is its OWN state, never "1" and never a fabricated
# threshold hit (gate feedback ga-c3sqn1): the counter lives on the disk whose
# exhaustion causes these failures, so "couldn't record it" is a likely state.
# Before this fix `echo "$n" > "$f"` was unchecked — a failed write returned
# the freshly-computed $n as if durable, the next night re-read nothing and
# counted 1 again, and the 2+-nights escalation could never fire.
echo "── _backup_fail_streak_note_failure: persistence failure ≠ success (gate ga-c3sqn1) ──"
BFP_ROOT="$(mktemp -d)"
_BFP_SAVE_LOG="$LOG"; LOG="$BFP_ROOT/log"   # never write test lines to the live backup log
_bfp_run() {  # <dir> <db> → BFP_OUT (stdout), BFP_RC (status)
  BFP_OUT="$(BACKUP_FAIL_STREAK_DIR="$1" _backup_fail_streak_note_failure "$2")"; BFP_RC=$?
}
_bfp_count() {  # <dir> [name-glob] → number of entries (dotfiles included) in <dir> whose name matches
  local c=0 e pat="${2:-*}"
  for e in "$1"/* "$1"/.[!.]*; do
    [ -e "$e" ] || continue
    # shellcheck disable=SC2254  # $pat is deliberately an unquoted glob pattern
    case "${e##*/}" in $pat) c=$((c+1)) ;; esac
  done
  echo "$c"
}

# (a) state dir cannot be created (parent component is a regular file).
: > "$BFP_ROOT/afile"
_bfp_run "$BFP_ROOT/afile/sub" hq
{ [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
  && ok "mkdir failure → rc=1 and NO count on stdout (not a fabricated threshold hit)" \
  || bad "mkdir failure: expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"

# (b) THE reviewer's scenario: dir exists (mkdir -p trivially succeeds) but the
# write/rename fails. `mv` is shadowed by a function so this is deterministic
# even as root; the previous night's count must survive the failed attempt.
BFP_B="$BFP_ROOT/b"; mkdir -p "$BFP_B"
_bfp_run "$BFP_B" hq
{ [ "$BFP_RC" -eq 0 ] && [ "$BFP_OUT" = "1" ]; } && ok "baseline: 1st failure persisted (rc=0, count 1)" || bad "baseline failed: rc=$BFP_RC out='$BFP_OUT'"
mv() { return 1; }
_bfp_run "$BFP_B" hq
unset -f mv
{ [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
  && ok "write/rename failure on an EXISTING dir → rc=1, no count (was: returned the unpersisted \$n as if durable)" \
  || bad "write failure on existing dir: expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"
[ "$(cat "$BFP_B/hq" 2>/dev/null)" = "1" ] \
  && ok "failed write did not destroy the previous night's count (still 1) — temp-file+rename, not truncate-in-place" \
  || bad "previous count damaged by a failed write: '$(cat "$BFP_B/hq" 2>/dev/null)'"
[ "$(_bfp_count "$BFP_B" '*.tmp.*')" = "0" ] && ok "failed write left no temp file behind" || bad "temp file leaked after failed write ($(_bfp_count "$BFP_B" '*.tmp.*') matching entries in $BFP_B)"

# (c) write "succeeds" but the value on disk is not what we computed.
BFP_C="$BFP_ROOT/c"; mkdir -p "$BFP_C"
mv() { printf '99\n' > "$3"; }
_bfp_run "$BFP_C" hq
unset -f mv
{ [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
  && ok "read-back mismatch → rc=1 (the effect is verified, not the exit code)" \
  || bad "read-back mismatch: expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"

# (d) an existing counter that cannot be READ is "unknown", not "no history".
BFP_D="$BFP_ROOT/d"; mkdir -p "$BFP_D/hq"      # a directory sits where the counter file should be
_bfp_run "$BFP_D" hq
{ [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
  && ok "existing-but-unreadable counter → rc=1 (was: silently read as 0 and reset to 1)" \
  || bad "unreadable existing counter: expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"

# (e) a REAL filesystem refusal (read-only dir), when not root (root bypasses modes).
if [ "$(id -u)" != "0" ]; then
  BFP_E="$BFP_ROOT/e"; mkdir -p "$BFP_E"; chmod 555 "$BFP_E"
  _bfp_run "$BFP_E" hq
  chmod 755 "$BFP_E"
  { [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
    && ok "real read-only state dir (chmod 555) → rc=1, no count" \
    || bad "read-only state dir: expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"
else
  echo "  SKIP: real read-only dir case (running as root — modes are bypassed; (b) covers the same path)"
fi

# (f) the healthy path leaves exactly one file per db and no temp litter.
BFP_F="$BFP_ROOT/f"; mkdir -p "$BFP_F"
_bfp_run "$BFP_F" hq; _bfp_run "$BFP_F" hq
{ [ "$BFP_OUT" = "2" ] && [ "$(_bfp_count "$BFP_F")" = "1" ]; } \
  && ok "healthy path: count 2 after 2 failures, exactly one file, no temp litter" \
  || bad "healthy path: out='$BFP_OUT' entries=$(_bfp_count "$BFP_F")"

# (g) an existing counter holding garbage/empty content: the previous streak
# is NOT knowable, so this night is UNKNOWN (rc=1) — not silently "no history"
# (=1). It self-heals: the counter is rewritten to 1, so the next night counts
# 2 and confirms normally instead of alarming as "unknown" forever.
for _bfp_junk in "abc" ""; do
  BFP_G="$BFP_ROOT/g"; mkdir -p "$BFP_G"; printf '%s' "$_bfp_junk" > "$BFP_G/hq"
  _bfp_run "$BFP_G" hq
  { [ "$BFP_RC" -eq 1 ] && [ -z "$BFP_OUT" ]; } \
    && ok "counter holding '${_bfp_junk:-<empty>}' → this night UNKNOWN (rc=1), not silently read as 'no history'" \
    || bad "counter holding '${_bfp_junk:-<empty>}': expected rc=1 + empty stdout, got rc=$BFP_RC out='$BFP_OUT'"
  [ "$(cat "$BFP_G/hq" 2>/dev/null)" = "1" ] && ok "  …and was repaired to 1 (this run's failure)" || bad "  …not repaired: '$(cat "$BFP_G/hq" 2>/dev/null)'"
  _bfp_run "$BFP_G" hq
  { [ "$BFP_RC" -eq 0 ] && [ "$BFP_OUT" = "2" ]; } && ok "  …next night counts 2 and confirms normally (self-healed)" || bad "  …next night: expected rc=0 out=2, got rc=$BFP_RC out='$BFP_OUT'"
done
unset _bfp_junk

# (h) a streak reset that did not take must be VISIBLE (a stale streak would
# survive a successful backup and the next failure would over-claim
# consecutive nights). `rm` is shadowed as a no-op so the file stays.
BFP_H="$BFP_ROOT/h"; mkdir -p "$BFP_H"; printf '1\n' > "$BFP_H/hq"
: > "$LOG"
BACKUP_FAIL_STREAK_DIR="$BFP_H" _backup_fail_streak_note_success hq
[ ! -s "$LOG" ] && [ ! -e "$BFP_H/hq" ] && ok "reset that works: counter gone, nothing logged" || bad "healthy reset: file present or log noisy — log: $(cat "$LOG")"
printf '1\n' > "$BFP_H/hq"; : > "$LOG"
rm() { return 0; }
BACKUP_FAIL_STREAK_DIR="$BFP_H" _backup_fail_streak_note_success hq
unset -f rm
grep -qF "could NOT be reset" "$LOG" && ok "reset that did NOT take is logged (was: swallowed by || true)" || bad "failed reset not logged — log: $(cat "$LOG")"

# _backup_fail_note routes an UNKNOWN streak to its own list — never into
# ESCALATE_DBS (that would claim a confirmed streak nobody counted).
BACKUP_FAIL_STREAK_DIR="$BFP_ROOT/afile/sub"; BACKUP_FAIL_ALARM_THRESHOLD=2
FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
_backup_fail_note "hq"
[ "$FAILED_DBS_STREAK" = " hq(?n)" ] && ok "unknown streak shown as hq(?n) in the summary, not a number" || bad "unexpected FAILED_DBS_STREAK for unknown streak: '$FAILED_DBS_STREAK'"
[ -z "$ESCALATE_DBS" ] && ok "unknown streak is NOT recorded as a confirmed threshold hit (ESCALATE_DBS empty)" || bad "unknown streak leaked into ESCALATE_DBS='$ESCALATE_DBS'"
[ "$UNKNOWN_STREAK_DBS" = " hq" ] && ok "unknown streak recorded in UNKNOWN_STREAK_DBS" || bad "UNKNOWN_STREAK_DBS='$UNKNOWN_STREAK_DBS'"
grep -qF "hq: contador de noites seguidas ilegível" "$LOG" && ok "unknown streak is logged" || bad "unknown streak not logged in $LOG"
unset BACKUP_FAIL_STREAK_DIR BACKUP_FAIL_ALARM_THRESHOLD FAILED_DBS_STREAK ESCALATE_DBS UNKNOWN_STREAK_DBS
LOG="$_BFP_SAVE_LOG"; unset _BFP_SAVE_LOG BFP_OUT BFP_RC
rm -rf "$BFP_ROOT" 2>/dev/null || true

# ── _backup_fail_note() — pure accumulation into FAILED_DBS_STREAK (the
# per-store "quantos dias sem backup OK" the final summary line names) and
# ESCALATE_DBS (only once a streak crosses BACKUP_FAIL_ALARM_THRESHOLD).
echo "── _backup_fail_note() accumulation ──"
BFN_STATE_DIR="$(mktemp -d)"
BACKUP_FAIL_STREAK_DIR="$BFN_STATE_DIR"
BACKUP_FAIL_ALARM_THRESHOLD=2
FAILED_DBS_STREAK=""
ESCALATE_DBS=""
_backup_fail_note "hq"
[ "$FAILED_DBS_STREAK" = " hq(1n)" ] && ok "1st failure recorded as hq(1n) in FAILED_DBS_STREAK" || bad "unexpected FAILED_DBS_STREAK after 1st failure: '$FAILED_DBS_STREAK'"
[ -z "$ESCALATE_DBS" ] && ok "1st failure (streak=1 < threshold=2): ESCALATE_DBS stays empty" || bad "1st failure should NOT escalate — ESCALATE_DBS='$ESCALATE_DBS'"

_backup_fail_note "hq"
[ "$FAILED_DBS_STREAK" = " hq(1n) hq(2n)" ] && ok "2nd consecutive failure appended as hq(2n)" || bad "unexpected FAILED_DBS_STREAK after 2nd failure: '$FAILED_DBS_STREAK'"
[ "$ESCALATE_DBS" = " hq(2n)" ] && ok "2nd consecutive failure (streak=2 >= threshold=2): ESCALATE_DBS names hq" || bad "2nd consecutive failure should escalate — ESCALATE_DBS='$ESCALATE_DBS'"

unset BACKUP_FAIL_STREAK_DIR BACKUP_FAIL_ALARM_THRESHOLD FAILED_DBS_STREAK ESCALATE_DBS
rm -rf "$BFN_STATE_DIR" 2>/dev/null || true

# ── end-to-end routing proof (the bead's own acceptance criterion): 1
# isolated failure must NOT escalate (stays on notify_fail's default digest
# route, untouched by this fix); the SAME store failing 2 CONSECUTIVE runs
# MUST mail the Mayor and force a real push. Real subprocess stubs for both
# `notify` and the mail sender — the notify stub records what IT sees in ITS
# OWN environment (same technique as the AWS_REQUEST_CHECKSUM_CALCULATION
# proof above), proving NOTIFY_FORCE_PUSH is genuinely exported to the
# child, not just asserted in-process.
echo "── end-to-end: 1 falha isolada → sem escalação; 2 seguidas → mail+push forçado (ga-rt7ljo) ──"
ESC_STUB_DIR="$(mktemp -d)"
ESC_NOTIFY_CALLS="$(mktemp)"
ESC_MAIL_CALLS="$(mktemp)"
ESC_STATE_DIR="$(mktemp -d)"
ESC_LOG="$(mktemp)"

cat > "$ESC_STUB_DIR/notify" <<'STUB'
#!/bin/bash
printf 'FORCE=%s ARGS=%s\n' "${NOTIFY_FORCE_PUSH:-<unset>}" "$*" >> "$ESC_NOTIFY_CALLS"
exit 0
STUB
chmod +x "$ESC_STUB_DIR/notify"
cat > "$ESC_STUB_DIR/fake_mail" <<'STUB'
#!/bin/bash
printf 'SUBJECT=%s BODY=%s\n' "$1" "$2" >> "$ESC_MAIL_CALLS"
exit 0
STUB
chmod +x "$ESC_STUB_DIR/fake_mail"
export ESC_NOTIFY_CALLS ESC_MAIL_CALLS

# Plain (non-prefixed) assignments: _backup_fail_note and
# _backup_escalate_if_needed must share FAILED_DBS_STREAK/ESCALATE_DBS
# across the two calls within the same simulated "run" — a `VAR=val cmd`
# prefix does NOT persist a function's mutation past that one command
# (verified: prefixed vars revert once the command returns), so this needs
# real (if temporary, scoped to this block) global assignment, restored
# below.
_ESC_SAVE_NOTIFY="$NOTIFY"; _ESC_SAVE_LOG="$LOG"
NOTIFY="$ESC_STUB_DIR/notify"
BACKUP_FAIL_FAKE_MAIL="$ESC_STUB_DIR/fake_mail"
BACKUP_FAIL_STREAK_DIR="$ESC_STATE_DIR"
BACKUP_FAIL_ALARM_THRESHOLD=2
LOG="$ESC_LOG"

# Night 1: hq fails ONCE (streak becomes 1, below threshold=2).
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""
_backup_fail_note "hq"
_backup_escalate_if_needed
[ ! -s "$ESC_MAIL_CALLS" ] && ok "night 1 (isolated failure): do_mail_mayor NOT called" || bad "night 1: mail should NOT have fired on an isolated failure — got: $(cat "$ESC_MAIL_CALLS")"
[ ! -s "$ESC_NOTIFY_CALLS" ] && ok "night 1 (isolated failure): notify_escalate (forced push) NOT called" || bad "night 1: forced push should NOT have fired on an isolated failure — got: $(cat "$ESC_NOTIFY_CALLS")"

# Night 2: hq fails AGAIN — SAME BACKUP_FAIL_STREAK_DIR, i.e. the same
# on-disk state a second real nightly run would see. Streak reaches 2 →
# MUST escalate: mail naming hq's streak, and notify with a genuinely
# forced push.
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""
_backup_fail_note "hq"
_backup_escalate_if_needed
[ -s "$ESC_MAIL_CALLS" ] && ok "night 2 (2nd consecutive failure): do_mail_mayor WAS called" || bad "night 2: mail should have fired on the 2nd consecutive failure"
grep -qF "hq(2n)" "$ESC_MAIL_CALLS" && ok "night 2: mail content names hq with its streak length (2n)" || bad "night 2: mail content should name hq(2n) — got: $(cat "$ESC_MAIL_CALLS")"
[ -s "$ESC_NOTIFY_CALLS" ] && ok "night 2 (2nd consecutive failure): notify was invoked" || bad "night 2: notify should have fired"
grep -qF "FORCE=1" "$ESC_NOTIFY_CALLS" && ok "night 2: the notify SUBPROCESS actually saw NOTIFY_FORCE_PUSH=1 in its own environment — a genuine forced push, not just an in-process assertion" || bad "night 2: notify subprocess did not see NOTIFY_FORCE_PUSH=1 — got: $(cat "$ESC_NOTIFY_CALLS")"

# Night 3: a SUCCESS resets the streak — a later isolated failure must NOT
# re-escalate immediately (proves the reset actually wires into the
# end-to-end path, not just the unit-level streak counter tested above).
_backup_fail_streak_note_success "hq"
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""
_backup_fail_note "hq"
_backup_escalate_if_needed
[ ! -s "$ESC_MAIL_CALLS" ] && ok "night 3 (after a success reset the streak): a lone new failure does NOT re-escalate" || bad "night 3: streak reset did not take effect — mail fired again on a single post-reset failure"

# ── gate feedback ga-c3sqn1: the counter can't be written. THE reviewer's
# scenario — the state dir EXISTS (so `mkdir -p` trivially succeeds) but the
# write fails, on two nights running. Before the fix each night returned a
# fresh "1", the streak never reached the threshold and the escalation was
# silently defeated exactly when disk pressure was the cause. `mv` is shadowed
# (function) so the failure is deterministic even as root.
echo "── e2e: contador NÃO grava (dir existe, escrita falha) → escala como sequência DESCONHECIDA (gate ga-c3sqn1) ──"
ESC_STATE_DIR_U="$(mktemp -d)"
BACKUP_FAIL_STREAK_DIR="$ESC_STATE_DIR_U"
mv() { return 1; }
for night in 1 2; do
  : > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
  FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
  _backup_fail_note "hq"
  _backup_escalate_if_needed
  [ -s "$ESC_MAIL_CALLS" ] && ok "unwritable counter, night $night: escalation FIRES (was: silently never)" || bad "unwritable counter, night $night: no mail — the escalation is silently defeated"
  grep -qF "DESCONHECIDA" "$ESC_MAIL_CALLS" && ok "unwritable counter, night $night: mail says the streak is DESCONHECIDA" || bad "unwritable counter, night $night: mail does not admit the streak is unknown — got: $(cat "$ESC_MAIL_CALLS")"
  grep -qF "por ${BACKUP_FAIL_ALARM_THRESHOLD}+ noites seguidas" "$ESC_MAIL_CALLS" && bad "unwritable counter, night $night: mail CLAIMS a confirmed ${BACKUP_FAIL_ALARM_THRESHOLD}+ night streak nobody counted" || ok "unwritable counter, night $night: mail does not claim a confirmed streak"
  grep -qF "FORCE=1" "$ESC_NOTIFY_CALLS" && ok "unwritable counter, night $night: forced push fired" || bad "unwritable counter, night $night: no forced push — got: $(cat "$ESC_NOTIFY_CALLS")"
done
unset -f mv

# Mixed run: hq has a CONFIRMED 2-night streak; whatsapp_automation's counter
# can't be written (mv shadow fails only for that db). One mail, both stated,
# the subject leads with the confirmed streak.
echo "── e2e: hq confirmado (2n) + whatsapp_automation desconhecido → 1 mail nomeando os dois ──"
# shellcheck disable=SC2034  # read by the sourced lib's _backup_fail_streak_note_* functions
BACKUP_FAIL_STREAK_DIR="$ESC_STATE_DIR"
_backup_fail_streak_note_success "hq"; _backup_fail_streak_note_success "whatsapp_automation"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
_backup_fail_note "hq"; _backup_fail_note "whatsapp_automation"     # night A: both 1, nothing escalates
_backup_escalate_if_needed
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
mv() { case "$3" in */whatsapp_automation) return 1 ;; esac; command mv "$@"; }
_backup_fail_note "hq"; _backup_fail_note "whatsapp_automation"     # night B: hq→2n, wa→unknown
unset -f mv
_backup_escalate_if_needed
[ "$ESCALATE_DBS" = " hq(2n)" ] && ok "mixed: only hq is a confirmed streak (ESCALATE_DBS=' hq(2n)')" || bad "mixed: ESCALATE_DBS='$ESCALATE_DBS'"
[ "$UNKNOWN_STREAK_DBS" = " whatsapp_automation" ] && ok "mixed: whatsapp_automation is the unknown one" || bad "mixed: UNKNOWN_STREAK_DBS='$UNKNOWN_STREAK_DBS'"
case "$FAILED_DBS_STREAK" in *"hq(2n)"*"whatsapp_automation(?n)"*) ok "mixed: summary names hq(2n) and whatsapp_automation(?n)" ;; *) bad "mixed: FAILED_DBS_STREAK='$FAILED_DBS_STREAK'" ;; esac
[ "$(wc -l < "$ESC_MAIL_CALLS" | tr -d ' ')" = "1" ] && ok "mixed: exactly ONE mail for the run (not one per db)" || bad "mixed: expected 1 mail, got: $(cat "$ESC_MAIL_CALLS")"
{ grep -qF "SUBJECT=Dolt S3 backup: sem backup off-box há ${BACKUP_FAIL_ALARM_THRESHOLD}+ noites seguidas" "$ESC_MAIL_CALLS" \
  && grep -qF "hq(2n)" "$ESC_MAIL_CALLS" && grep -qF "whatsapp_automation" "$ESC_MAIL_CALLS" && grep -qF "DESCONHECIDA" "$ESC_MAIL_CALLS"; } \
  && ok "mixed: subject leads with the confirmed streak; body names hq(2n) AND the unknown whatsapp_automation" \
  || bad "mixed: mail content wrong — got: $(cat "$ESC_MAIL_CALLS")"

# The push must not claim a mail that did not go out (do_mail_mayor used to
# end in `|| true`, so "mail enviado ao Mayor" was printed unconditionally).
echo "── e2e: mail ao Mayor FALHA → o push não afirma que o mail foi enviado ──"
cat > "$ESC_STUB_DIR/fake_mail_fail" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$ESC_STUB_DIR/fake_mail_fail"
_backup_fail_streak_note_success "hq"
BACKUP_FAIL_FAKE_MAIL="$ESC_STUB_DIR/fake_mail_fail"
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
_backup_fail_note "hq"; FAILED_DBS_STREAK=""; ESCALATE_DBS=""
_backup_fail_note "hq"            # 2nd consecutive → confirmed escalation, but the mail send FAILS
_backup_escalate_if_needed
grep -qF "FORCE=1" "$ESC_NOTIFY_CALLS" && ok "mail failed: the forced push still fired (it is the only channel left)" || bad "mail failed: no push — got: $(cat "$ESC_NOTIFY_CALLS")"
grep -qF "mail enviado ao Mayor" "$ESC_NOTIFY_CALLS" && bad "mail failed: push STILL claims 'mail enviado ao Mayor' — a false report" || ok "mail failed: push does not claim the mail was sent"
grep -qF "FALHOU" "$ESC_NOTIFY_CALLS" && ok "mail failed: push states the mail send FAILED" || bad "mail failed: push does not surface the failed mail — got: $(cat "$ESC_NOTIFY_CALLS")"
grep -qF "do_mail_mayor FAILED" "$ESC_LOG" && ok "mail failed: logged" || bad "mail failed: not logged in $ESC_LOG"
# shellcheck disable=SC2034  # read by the sourced lib's do_mail_mayor
BACKUP_FAIL_FAKE_MAIL="$ESC_STUB_DIR/fake_mail"
: > "$ESC_NOTIFY_CALLS"; : > "$ESC_MAIL_CALLS"
FAILED_DBS_STREAK=""; ESCALATE_DBS=" hq(2n)"; UNKNOWN_STREAK_DBS=""
_backup_escalate_if_needed
grep -qF "mail enviado ao Mayor" "$ESC_NOTIFY_CALLS" && ok "mail OK: push says 'mail enviado ao Mayor' (claim matches reality)" || bad "mail OK: push lacks the sent-confirmation — got: $(cat "$ESC_NOTIFY_CALLS")"

# A failed forced push must leave a trail, and "mail AND push both failed" must
# be stated as such in the log — the alarm of last resort can't vanish silently.
echo "── e2e: push FALHA → registrado; mail+push falham → 'NOT DELIVERED on ANY channel' ──"
cat > "$ESC_STUB_DIR/notify_fail" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$ESC_STUB_DIR/notify_fail"
NOTIFY="$ESC_STUB_DIR/notify_fail"
: > "$ESC_LOG"; FAILED_DBS_STREAK=""; ESCALATE_DBS=" hq(2n)"; UNKNOWN_STREAK_DBS=""
_backup_escalate_if_needed          # mail stub (fake_mail) succeeds, push fails
grep -qF "push FAILED but the mail to the Mayor was sent" "$ESC_LOG" && ok "push failed, mail sent: logged as one-channel-delivered" || bad "push-failed/mail-sent not logged — log: $(cat "$ESC_LOG")"
grep -qF "NOT DELIVERED" "$ESC_LOG" && bad "push failed but mail sent: must NOT claim 'NOT DELIVERED' — log: $(cat "$ESC_LOG")" || ok "push failed, mail sent: does not claim total failure"
: > "$ESC_LOG"
BACKUP_FAIL_FAKE_MAIL="$ESC_STUB_DIR/fake_mail_fail"
_backup_escalate_if_needed          # mail fails AND push fails
grep -qF "NOT DELIVERED on ANY channel" "$ESC_LOG" && ok "mail AND push failed: logged as NOT DELIVERED on ANY channel" || bad "double failure not logged — log: $(cat "$ESC_LOG")"
NOTIFY="$ESC_STUB_DIR/notify"
# shellcheck disable=SC2034  # read by the sourced lib's do_mail_mayor
BACKUP_FAIL_FAKE_MAIL="$ESC_STUB_DIR/fake_mail"
unset UNKNOWN_STREAK_DBS

NOTIFY="$_ESC_SAVE_NOTIFY"; LOG="$_ESC_SAVE_LOG"
rm -rf "$ESC_STUB_DIR" "$ESC_STATE_DIR" "$ESC_STATE_DIR_U" 2>/dev/null || true
rm -f "$ESC_NOTIFY_CALLS" "$ESC_MAIL_CALLS" "$ESC_LOG" 2>/dev/null || true
unset BACKUP_FAIL_STREAK_DIR BACKUP_FAIL_ALARM_THRESHOLD BACKUP_FAIL_FAKE_MAIL FAILED_DBS_STREAK ESCALATE_DBS ESC_NOTIFY_CALLS ESC_MAIL_CALLS

# ── drift-guard: live script actually wires the escalation into every
# failure exit + the success path + the final summary, not just declares it ──
echo "── drift-guard: escalation wiring present in live script (ga-rt7ljo) ──"
callsites="$(grep -cF '_backup_fail_note "$db"' "$SCRIPT")"
[ "$callsites" -eq 8 ] \
  && ok "exactly 8 occurrences of _backup_fail_note \"\$db\" (1 per failure exit: disco x2, sync x5 — incl. the ga-qcrpxj residue recovery failing and the ga-gqllbc ephemeral offline sync failing —, s3 x1; every FAILED_DBS append site has a matching streak-note call)" \
  || bad "expected exactly 8 occurrences of _backup_fail_note \"\$db\", got $callsites — a failure exit was added/removed without updating the streak wiring"
if grep -qF '_backup_fail_streak_note_success "$db"' "$SCRIPT"; then
  ok "success path resets the per-db streak (_backup_fail_streak_note_success called)"
else
  bad "success path does not call _backup_fail_streak_note_success — a resolved db would keep an old streak forever"
fi
SUCCESS_RESET_LINE=$(grep -nF '_backup_fail_streak_note_success "$db"' "$SCRIPT" | head -1 | cut -d: -f1)
OK_INCR_LINE2=$(grep -nF 'ok=$((ok+1))' "$SCRIPT" | head -1 | cut -d: -f1)
if [ -n "$SUCCESS_RESET_LINE" ] && [ -n "$OK_INCR_LINE2" ] && [ "$SUCCESS_RESET_LINE" -gt "$OK_INCR_LINE2" ]; then
  ok "streak reset happens AFTER ok=\$((ok+1)) — matches the established convention of counting the core outcome before any side-effect helper runs"
else
  bad "streak reset is not positioned after the ok counter increment"
fi
if grep -qF 'notify_fail "backup off-box: $failed/$total store(s) FALHARAM:${FAILED_DBS} — noites seguidas sem backup OK:${FAILED_DBS_STREAK}"' "$SCRIPT"; then
  ok "final summary line names FAILED_DBS_STREAK (the bead's own requirement: which store, how many nights)"
else
  bad "final summary line does not include the per-store nights-without-OK-backup detail"
fi
if grep -qF '_backup_escalate_if_needed' "$SCRIPT"; then
  ESCALATE_CALL_LINE=$(grep -nF '_backup_escalate_if_needed' "$SCRIPT" | tail -1 | cut -d: -f1)
  FAILED_GT0_LINE=$(grep -nF 'if [ "$failed" -gt 0 ]; then' "$SCRIPT" | head -1 | cut -d: -f1)
  if [ -n "$ESCALATE_CALL_LINE" ] && [ -n "$FAILED_GT0_LINE" ] && [ "$ESCALATE_CALL_LINE" -gt "$FAILED_GT0_LINE" ]; then
    ok "_backup_escalate_if_needed is called inside the failed>0 summary block — wiring is live, not dead code"
  else
    bad "_backup_escalate_if_needed call is not positioned inside the failed>0 block as expected"
  fi
else
  bad "_backup_escalate_if_needed is defined but never called in the live flow"
fi
if grep -qF 'total=0; ok=0; failed=0; FAILED_DBS=""; FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""' "$SCRIPT"; then
  ok "FAILED_DBS_STREAK/ESCALATE_DBS/UNKNOWN_STREAK_DBS are initialized once per run, alongside FAILED_DBS (set -u safe)"
else
  bad "FAILED_DBS_STREAK/ESCALATE_DBS/UNKNOWN_STREAK_DBS initialization missing or changed shape — set -u would abort the run on first reference"
fi
if grep -qF 'gc mail send mayor' "$SCRIPT"; then
  ok "do_mail_mayor's real (non-stubbed) path actually calls gc mail send mayor"
else
  bad "do_mail_mayor does not wire to gc mail send mayor — escalation would never reach a real Mayor mailbox"
fi
# ── ga-btnq6h: a disk refusal must still mirror the EXISTING staging to S3 ────────
# Measured 2026-09-25: hq's S3 copy was unrestorable for four days because the nightly
# refused hq for disk (22-25/09) and `continue` also skipped the zero-disk mirror step.
echo "── _mirror_staging_after_disk_refusal (ga-btnq6h) ──"
type _mirror_staging_after_disk_refusal >/dev/null 2>&1 \
  && ok "_mirror_staging_after_disk_refusal defined by lib-mode source" \
  || bad "_mirror_staging_after_disk_refusal NOT defined"

MR_DIR="$(mktemp -d)"; MR_LOG="$(mktemp)"; MR_CALLS="$(mktemp)"
_s3proof_repair_then_prove() { echo "prove $1 $2" >> "$MR_CALLS"; return "${MR_STUB_RC:-0}"; }

# No staging to mirror is NOT "S3 is fine": with the staging gone (released for the dolt_gc
# window) the alert must still report S3's real state, so S3's own closure is read (read-only).
MR_CLOSURE="$(mktemp)"
_s3proof_s3_closure_ok() { echo "closure $1" >> "$MR_CLOSURE"; return "${MR_S3_RC:-0}"; }
# ga-94vxdw: for an ephemeral db the absent-dir branch also reads S3's run fingerprint
# (_eph_s3_fingerprint_state → `aws s3 cp s3://$BUCKET/_meta/latest.json`). In lib mode $AWS and $BUCKET are the
# PRODUCTION values, so without this stub the cases below would read the real bucket (measured: 2 calls with a
# logging aws shim in PATH). Restored right after the by-design cases.
_MR_REAL_FPS="$(declare -f _eph_s3_fingerprint_state)"
_eph_s3_fingerprint_state() { echo "${MR_FP:-unknown}"; }

: > "$MR_CALLS"; : > "$MR_CLOSURE"; : > "$MR_LOG"
MR_S3_RC=0 LOG="$MR_LOG" _mirror_staging_after_disk_refusal hq "$MR_DIR/does-not-exist"; rc=$?
[ "$rc" -eq 0 ] && ok "no staging + S3 closure proven → returns 0 (S3 restorable)" || bad "no staging + closure OK returned $rc"
[ "$(cat "$MR_CLOSURE")" = "closure hq" ] && ok "…by reading S3's closure for exactly this db (not assuming)" || bad "closure not checked for the missing-staging case: '$(cat "$MR_CLOSURE")'"
[ ! -s "$MR_CALLS" ] && ok "…and the upload/repair proof is NOT attempted for a missing dir (nothing to mirror)" || bad "repair attempted for a missing dir"

: > "$MR_CALLS"; : > "$MR_CLOSURE"; : > "$MR_LOG"
MR_S3_RC=1 LOG="$MR_LOG" _mirror_staging_after_disk_refusal hq "$MR_DIR/does-not-exist"; rc=$?
[ "$rc" -eq 1 ] && ok "no staging + S3 closure NOT proven → returns 1 (alert says disco+s3, never a blind 'disco')" || bad "no staging + closure failing returned $rc (unverified S3 reported as fine)"
grep -q 'NOT proven restorable' "$MR_LOG" && ok "…and the log says S3 is NOT proven restorable" || bad "missing-staging failure not logged: $(cat "$MR_LOG")"
[ ! -s "$MR_CALLS" ] && ok "…without attempting an upload from a dir that does not exist" || bad "repair attempted for a missing dir"

# ga-94vxdw: "by design" is a claim that the directory is ABSENT. It is made only when that is positively known
# (parent searchable, nothing at <dest> — not even a dangling symlink); where the directory cannot be examined the
# line stays the plain "no local staging" (don't know ≠ by design). The ephemeral list is pinned per call: in lib
# mode _eph_is_ephemeral would otherwise read the host's real dolt-backup-ephemeral.env.
MR_NOCONF="$MR_DIR/no-such.env"
: > "$MR_CLOSURE"; : > "$MR_LOG"
DOLT_BACKUP_EPHEMERAL_CONF="$MR_NOCONF" DOLT_BACKUP_EPHEMERAL_DBS=hq MR_FP="ok $(date +%s)" MR_S3_RC=0 LOG="$MR_LOG" \
  _mirror_staging_after_disk_refusal hq "$MR_DIR/does-not-exist"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF 'by design' "$MR_LOG" && grep -qF 'last good backup of hq at' "$MR_LOG"; then
  ok "ephemeral db, dir positively absent (parent searchable) → 'by design' + S3's last good backup (rc 0)"
else bad "positively absent dir did not read 'by design' (rc=$rc): $(cat "$MR_LOG")"; fi

mkdir "$MR_DIR/locked"; chmod 000 "$MR_DIR/locked"
if [ "$(id -u)" != "0" ]; then
  : > "$MR_LOG"
  DOLT_BACKUP_EPHEMERAL_CONF="$MR_NOCONF" DOLT_BACKUP_EPHEMERAL_DBS=hq MR_FP=unknown MR_S3_RC=0 LOG="$MR_LOG" \
    _mirror_staging_after_disk_refusal hq "$MR_DIR/locked/hq"; rc=$?
  chmod 755 "$MR_DIR/locked"
  if [ "$rc" -eq 0 ] && grep -qF 'no local staging' "$MR_LOG" && ! grep -qF 'by design' "$MR_LOG"; then
    ok "an UNSEARCHABLE parent → the line says only 'no local staging', never 'by design' (could not tell ≠ absent by design)"
  else bad "unsearchable parent read as by-design (rc=$rc): $(cat "$MR_LOG")"; fi
else chmod 755 "$MR_DIR/locked"; ok "(running as root — unsearchable-parent case skipped)"; fi
rmdir "$MR_DIR/locked"

ln -s "$MR_DIR/nowhere" "$MR_DIR/dangling"; : > "$MR_LOG"
DOLT_BACKUP_EPHEMERAL_CONF="$MR_NOCONF" DOLT_BACKUP_EPHEMERAL_DBS=hq MR_FP=unknown MR_S3_RC=0 LOG="$MR_LOG" \
  _mirror_staging_after_disk_refusal hq "$MR_DIR/dangling"; rc=$?
rm -f "$MR_DIR/dangling"
if [ "$rc" -eq 0 ] && grep -qF 'no local staging' "$MR_LOG" && ! grep -qF 'by design' "$MR_LOG"; then
  ok "a dangling symlink at <dest> → not 'absent by design' (something IS there)"
else bad "dangling symlink read as by-design (rc=$rc): $(cat "$MR_LOG")"; fi

: > "$MR_LOG"
DOLT_BACKUP_EPHEMERAL_CONF="$MR_NOCONF" DOLT_BACKUP_EPHEMERAL_DBS=hq MR_FP="ok $(date +%s)" MR_S3_RC=0 LOG="$MR_LOG" \
  _mirror_staging_after_disk_refusal lexbh "$MR_DIR/does-not-exist"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF 'no local staging' "$MR_LOG" && ! grep -qF 'by design' "$MR_LOG" && ! grep -qF 'last good backup' "$MR_LOG"; then
  ok "a db that is NOT ephemeral → the old line, no 'by design', no S3 fingerprint text"
else bad "non-ephemeral db got the by-design wording (rc=$rc): $(cat "$MR_LOG")"; fi
eval "$_MR_REAL_FPS"

# the closure probe must NOT be consulted when a staging exists — the strong proof covers it
mkdir -p "$MR_DIR/hq"; : > "$MR_CLOSURE"; : > "$MR_CALLS"
MR_S3_RC=1 MR_STUB_RC=0 LOG="$MR_LOG" _mirror_staging_after_disk_refusal hq "$MR_DIR/hq" >/dev/null; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$MR_CLOSURE" ] && ok "with a staging present the decision comes from the repair-then-prove lib alone" || bad "staging present: rc=$rc closure_calls='$(cat "$MR_CLOSURE")'"
rmdir "$MR_DIR/hq"
unset -f _s3proof_s3_closure_ok; rm -f "$MR_CLOSURE"

mkdir -p "$MR_DIR/hq"; : > "$MR_CALLS"
MR_STUB_RC=0 LOG="$MR_LOG" _mirror_staging_after_disk_refusal hq "$MR_DIR/hq"; rc=$?
[ "$rc" -eq 0 ] && ok "proof passes → returns 0" || bad "proof passing returned $rc"
[ "$(cat "$MR_CALLS")" = "prove $MR_DIR/hq hq" ] && ok "…by asking the shared lib to repair-then-prove exactly this staging dir and db" || bad "unexpected lib call: '$(cat "$MR_CALLS")'"

: > "$MR_LOG"
MR_STUB_RC=1 LOG="$MR_LOG" _mirror_staging_after_disk_refusal hq "$MR_DIR/hq"; rc=$?
[ "$rc" -eq 1 ] && ok "proof fails → returns 1 (the alert can say S3 is NOT sound)" || bad "proof failing returned $rc"
grep -q 'NOT proven' "$MR_LOG" && ok "…and the log says S3 is NOT proven" || bad "failure not logged: $(cat "$MR_LOG")"
unset -f _s3proof_repair_then_prove
rm -rf "$MR_DIR" "$MR_LOG" "$MR_CALLS"

echo "── drift-guard: the refusal branch is wired to the mirror (ga-btnq6h) ──"
# the FIRST (pre-write) preflight in the per-db loop — the block between the step-1 marker
# and the native sync call.
BLOCK="$(awk '/# 1\) native consistent backup/{f=1} f{print} /SYNC_OUT" 2>&1; then/{if(f) exit}' "$SCRIPT")"
grep -qF '_mirror_staging_after_disk_refusal "$db" "$dest"' <<<"$BLOCK" \
  && ok "step-1 refusal branch calls _mirror_staging_after_disk_refusal \"\$db\" \"\$dest\"" \
  || bad "step-1 refusal branch does NOT call the mirror — S3 repair is skipped on a disk refusal again"
grep -qF 'failed=$((failed+1))' <<<"$BLOCK" \
  && ok "…and still counts the db as failed (its own backup did not run today)" \
  || bad "refusal branch no longer counts the db as failed"
grep -qF '(disco+s3)' <<<"$BLOCK" && grep -qF '(disco)' <<<"$BLOCK" \
  && ok "…and the alert distinguishes disco (S3 sound) from disco+s3 (S3 NOT proven)" \
  || bad "alert text no longer distinguishes S3 state"
M_LN="$(printf '%s\n' "$BLOCK" | grep -nF '_mirror_staging_after_disk_refusal "$db" "$dest"' | head -1 | cut -d: -f1)"
C_LN="$(printf '%s\n' "$BLOCK" | grep -nE '^ +continue$' | head -1 | cut -d: -f1)"
[ -n "$M_LN" ] && [ -n "$C_LN" ] && [ "$M_LN" -lt "$C_LN" ] \
  && ok "…and the mirror runs BEFORE the branch's continue" || bad "mirror not before continue (mirror@${M_LN:-?} continue@${C_LN:-?})"
# ga-rt7ljo x ga-btnq6h: the refusal branch must ALSO record tonight's failure streak, and BEFORE the
# slow network mirror — so a mirror that stalls or is killed can never lose the night's failure count.
N_LN="$(printf '%s\n' "$BLOCK" | grep -nF '_backup_fail_note "$db"' | head -1 | cut -d: -f1)"
[ -n "$N_LN" ] && [ -n "$M_LN" ] && [ "$N_LN" -lt "$M_LN" ] \
  && ok "…and the failure streak is noted (ga-rt7ljo) BEFORE the mirror runs" \
  || bad "refusal branch: streak note missing or after the mirror (note@${N_LN:-?} mirror@${M_LN:-?})"
# The UNGUARDED mirror is only safe where no sync attempt ran before the refusal. Since ga-ua269q
# it has exactly TWO callers: the step-1 refusal above, and _mirror_staging_after_aborted_sync
# (which gates it on the manifest fingerprint). Any third caller — e.g. pasted into a post-attempt
# preflight — would mirror a possibly half-applied staging with no gate at all.
N_CALLS="$(grep -cF '_mirror_staging_after_disk_refusal "$db" "$dest"' "$SCRIPT")"
[ "$N_CALLS" -eq 2 ] \
  && ok "the unguarded mirror has exactly TWO call sites (step-1 refusal + the fingerprint-gated helper) — none in a post-attempt preflight" \
  || bad "expected exactly 2 call sites of the unguarded mirror (step-1 refusal + _mirror_staging_after_aborted_sync), found $N_CALLS"
H_CALL="$(awk '/^_mirror_staging_after_aborted_sync\(\)/{f=1} f{print} f&&/^}/{exit}' "$SCRIPT" | grep -cF '_mirror_staging_after_disk_refusal "$db" "$dest"')"
[ "$H_CALL" -eq 1 ] && ok "…and one of the two is inside _mirror_staging_after_aborted_sync, after its fingerprint checks" || bad "the gated helper does not call the mirror exactly once (found $H_CALL)"
FBODY="$(awk '/^_mirror_staging_after_disk_refusal\(\)/{f=1} f{print} f&&/^}/{exit}' "$SCRIPT")"
grep -qF -- '--delete' <<<"$FBODY" \
  && bad "the refusal mirror uses --delete (must be additive on a night with no fresh sync)" \
  || ok "the refusal mirror body never uses --delete"
grep -qF '_s3proof_repair_then_prove' <<<"$FBODY" \
  && ok "the refusal mirror goes through the shared proof lib (closure-guarded, manifest-last)" \
  || bad "the refusal mirror bypasses the shared proof lib"
grep -qF 'dolt-backup-s3-proof.sh' "$SCRIPT" && ok "the proof lib is sourced by the script" || bad "proof lib not sourced"

# ── ga-ua269q: _staging_manifest_fp + _mirror_staging_after_aborted_sync (unit level) ──────
# The end-to-end block at the bottom proves the whole chain; these pin each decision of the
# gate on its own, including the doubtful inputs (no baseline, unreadable, staging vanished).
echo "── _staging_manifest_fp + _mirror_staging_after_aborted_sync (ga-ua269q) ──"
type _staging_manifest_fp >/dev/null 2>&1 && type _mirror_staging_after_aborted_sync >/dev/null 2>&1 \
  && ok "both helpers defined by lib-mode source" \
  || bad "ga-ua269q helpers NOT defined"

FP_DIR="$(mktemp -d)"
mkdir -p "$FP_DIR/a"; printf 'manifest-v1' > "$FP_DIR/a/manifest"
fp1="$(_staging_manifest_fp "$FP_DIR/a")"
case "$fp1" in [0-9]*-[0-9]*) ok "a readable manifest fingerprints as <crc>-<size> ($fp1)" ;; *) bad "unexpected fingerprint '$fp1'" ;; esac
[ "$(_staging_manifest_fp "$FP_DIR/a")" = "$fp1" ] && ok "…the same bytes give the same fingerprint" || bad "fingerprint is not stable"
printf 'manifest-v2' > "$FP_DIR/a/manifest"          # same length, different bytes
[ "$(_staging_manifest_fp "$FP_DIR/a")" != "$fp1" ] && ok "…different bytes (even at the same size) give a different one" || bad "a changed manifest kept its fingerprint"
[ "$(_staging_manifest_fp "$FP_DIR/none")" = absent ] && ok "no manifest / no dir → 'absent' (never a fingerprint)" || bad "a missing manifest was not reported absent"
mkdir -p "$FP_DIR/d/manifest"                        # exists but cannot be read as a file
[ "$(_staging_manifest_fp "$FP_DIR/d" 2>/dev/null)" = unreadable ] \
  && ok "a manifest that cannot be read → 'unreadable' (a third state: not absent, not a fingerprint)" \
  || bad "unreadable manifest mis-reported: '$(_staging_manifest_fp "$FP_DIR/d" 2>/dev/null)'"

GA_CALLS="$(mktemp)"; GA_LOG="$(mktemp)"
_GA_REAL_MIRROR="$(declare -f _mirror_staging_after_disk_refusal)"
_mirror_staging_after_disk_refusal() { echo "mirror $1 $2" >> "$GA_CALLS"; return "${GA_MIRROR_RC:-0}"; }
_s3proof_s3_closure_ok() { echo "closure $1" >> "$GA_CALLS"; return "${GA_S3_RC:-0}"; }
printf 'manifest-v1' > "$FP_DIR/a/manifest"; PRE="$(_staging_manifest_fp "$FP_DIR/a")"

# unchanged manifest → the mirror decides, and only the mirror (S3 is not read separately)
for mrc in 0 1; do
  : > "$GA_CALLS"; : > "$GA_LOG"
  GA_MIRROR_RC=$mrc LOG="$GA_LOG" _mirror_staging_after_aborted_sync hq "$FP_DIR/a" "$PRE"; rc=$?
  [ "$rc" -eq "$mrc" ] && [ "$(cat "$GA_CALLS")" = "mirror hq $FP_DIR/a" ] \
    && ok "manifest unchanged → hands the staging to the mirror and returns ITS verdict ($mrc), nothing else consulted" \
    || bad "unchanged manifest, mirror rc=$mrc: got rc=$rc calls='$(cat "$GA_CALLS")'"
done
grep -q "manifest unchanged by the attempt ($PRE)" "$GA_LOG" && ok "…and the log says why it went ahead" || bad "no reason logged for going ahead: $(cat "$GA_LOG")"

# changed manifest → INERT: no mirror, S3's own state is read instead and reported honestly
printf 'manifest-v2' > "$FP_DIR/a/manifest"
for src in 0 1; do
  : > "$GA_CALLS"; : > "$GA_LOG"
  GA_S3_RC=$src LOG="$GA_LOG" _mirror_staging_after_aborted_sync hq "$FP_DIR/a" "$PRE"; rc=$?
  [ "$rc" -eq "$src" ] && [ "$(cat "$GA_CALLS")" = "closure hq" ] \
    && ok "manifest CHANGED → not mirrored; S3's own closure is read and returned ($src)" \
    || bad "changed manifest, S3 rc=$src: got rc=$rc calls='$(cat "$GA_CALLS")'"
done
grep -q "staging manifest CHANGED during the attempt (before=$PRE after=" "$GA_LOG" && grep -q 'NOT mirroring' "$GA_LOG" \
  && ok "…and the log names the before/after fingerprints and says it did NOT mirror" \
  || bad "changed-manifest reason missing from the log: $(cat "$GA_LOG")"

# no usable baseline → INERT, whatever the staging looks like now ('absent' twice must NOT read as 'unchanged')
rm -f "$FP_DIR/a/manifest"
for nofp in "" absent unreadable; do
  : > "$GA_CALLS"; : > "$GA_LOG"
  GA_S3_RC=1 LOG="$GA_LOG" _mirror_staging_after_aborted_sync hq "$FP_DIR/a" "$nofp"; rc=$?
  [ "$rc" -eq 1 ] && [ "$(cat "$GA_CALLS")" = "closure hq" ] && grep -q 'no usable fingerprint' "$GA_LOG" \
    && ok "baseline '${nofp:-<empty>}' → not mirrored, says so, S3's own state is what gets reported" \
    || bad "baseline '${nofp:-<empty>}': rc=$rc calls='$(cat "$GA_CALLS")' log='$(cat "$GA_LOG")'"
done
# a real baseline but the manifest is GONE now (wiped / released by another job) → changed, inert
: > "$GA_CALLS"; : > "$GA_LOG"
GA_S3_RC=0 LOG="$GA_LOG" _mirror_staging_after_aborted_sync hq "$FP_DIR/a" "$PRE"; rc=$?
[ "$rc" -eq 0 ] && [ "$(cat "$GA_CALLS")" = "closure hq" ] && grep -q 'after=absent' "$GA_LOG" \
  && ok "a real baseline but the manifest is gone now → treated as CHANGED (after=absent), inert" \
  || bad "vanished manifest was not treated as a change: rc=$rc calls='$(cat "$GA_CALLS")'"

unset -f _mirror_staging_after_disk_refusal _s3proof_s3_closure_ok
eval "$_GA_REAL_MIRROR"
rm -rf "$FP_DIR" "$GA_CALLS" "$GA_LOG"

# drift-guards: the wiring in the main loop (lib mode never runs it)
echo "── drift-guard: the aborted-sync mirror is wired where the measured chain lands (ga-ua269q) ──"
LOOP_LN="$(grep -n '^for db in \$DBS; do' "$SCRIPT" | head -1 | cut -d: -f1)"
FIRST_PF_LN="$(awk -v s="$LOOP_LN" 'NR>s && /if ! _sync_disk_preflight "\$db"; then/{print NR; exit}' "$SCRIPT")"
PREFP_LN="$(grep -nF 'pre_fp="$(_staging_manifest_fp "$dest")"' "$SCRIPT" | head -1 | cut -d: -f1)"
[ -n "$LOOP_LN" ] && [ -n "$PREFP_LN" ] && [ -n "$FIRST_PF_LN" ] && [ "$PREFP_LN" -gt "$LOOP_LN" ] && [ "$PREFP_LN" -lt "$FIRST_PF_LN" ] \
  && ok "the baseline fingerprint is taken inside the per-db loop, BEFORE the first preflight/sync attempt" \
  || bad "baseline fingerprint not taken before the first attempt (loop@${LOOP_LN:-?} pre_fp@${PREFP_LN:-?} first-preflight@${FIRST_PF_LN:-?})"
FB_BLOCK="$(awk '/connection-timeout retries exhausted — falling back/{f=1} f{print} /_offline_backup_sync "\$db" "\$dest"; then/{if(f) exit}' "$SCRIPT")"
grep -qF '_mirror_staging_after_aborted_sync "$db" "$dest" "$pre_fp"' <<<"$FB_BLOCK" \
  && ok "the offline-fallback refusal (where the hq chain ends) calls the fingerprint-gated mirror with the baseline" \
  || bad "the offline-fallback refusal does not call _mirror_staging_after_aborted_sync with \$pre_fp — S3 stays unrepaired on this path"
grep -qF '_mirror_staging_after_disk_refusal' <<<"$FB_BLOCK" \
  && bad "the post-attempt refusal calls the UNGUARDED mirror directly — the fingerprint gate is bypassed" \
  || ok "…and it never calls the unguarded mirror directly"
FA_LN="$(printf '%s\n' "$FB_BLOCK" | grep -nF 'failed=$((failed+1))' | head -1 | cut -d: -f1)"
FN_LN="$(printf '%s\n' "$FB_BLOCK" | grep -nF '_backup_fail_note "$db"' | head -1 | cut -d: -f1)"
FM_LN="$(printf '%s\n' "$FB_BLOCK" | grep -nF '_mirror_staging_after_aborted_sync' | head -1 | cut -d: -f1)"
[ -n "$FA_LN" ] && [ -n "$FN_LN" ] && [ -n "$FM_LN" ] && [ "$FA_LN" -lt "$FN_LN" ] && [ "$FN_LN" -lt "$FM_LN" ] \
  && ok "…it still counts the db failed and notes the streak (ga-rt7ljo) BEFORE the slow mirror" \
  || bad "fallback refusal order wrong (failed@${FA_LN:-?} streak-note@${FN_LN:-?} mirror@${FM_LN:-?})"
grep -qF '(disco+s3)' <<<"$FB_BLOCK" && grep -qF '(disco)' <<<"$FB_BLOCK" \
  && ok "…and its alert distinguishes disco (S3 sound) from disco+s3 (S3 NOT proven)" \
  || bad "fallback refusal no longer distinguishes S3 state in the alert"
SM_BODY="$(awk '/^_sync_with_stale_manifest_recovery\(\)/{f=1} f{print} f&&/^}/{exit}' "$SCRIPT")"
grep -qF '_mirror_staging_after' <<<"$SM_BODY" \
  && bad "_sync_with_stale_manifest_recovery mirrors — but it wipes the staging first, so there is nothing valid to mirror" \
  || ok "the stale-manifest recovery (which wipes the staging) stays out of the mirror, by design"
GA_BODY="$(awk '/^_mirror_staging_after_aborted_sync\(\)/{f=1} f{print} f&&/^}/{exit}' "$SCRIPT")"
grep -qF -- '--delete' <<<"$GA_BODY" && bad "the gated mirror mentions --delete (must stay additive)" || ok "the gated mirror never uses --delete"
grep -qF '_staging_manifest_fp "$dest"' <<<"$GA_BODY" && ok "…and it re-reads the manifest fingerprint itself (does not trust the caller's word)" || bad "the gated mirror does not re-read the staging manifest"

echo "── _build_run_fingerprint() — a db that FAILED stays in _meta/latest.json (ga-gjfe78) ──"
# The nightly fingerprint used to be rebuilt from scratch from the dbs that
# SUCCEEDED, so a failing db (hq, every night since 2026-09-21) simply vanished:
# no entry, no failed mark, no last good date — indistinguishable from a db that
# never existed. Rules under test: every discovered db keeps an entry; a failed
# one is marked failed and keeps the date/values of its last good backup when
# they can be found; and a failed entry carries NO key an old reader would take
# as proof. last_ok null means NOT KNOWN — never "there was none": a db absent
# from the previous file may simply have been dropped by the old writer.
type _build_run_fingerprint >/dev/null 2>&1 \
  && ok "_build_run_fingerprint defined by lib-mode source" \
  || bad "_build_run_fingerprint NOT defined — the fingerprint is still built inline and drops failed dbs"

FPD="$(mktemp -d)"
TAB="$(printf '\t')"
_raw() { : > "$FPD/raw"; for row in "$@"; do printf '%s\n' "$row" | tr '|' "$TAB" >> "$FPD/raw"; done; }
# _build <discovered> <failed_text> <prev_file> [ok failed total]
_build() {
  _build_run_fingerprint "$FPD/raw" "2026-09-25T07:04:02Z" 52756 "${4:-1}" "${5:-0}" "${6:-1}" "$1" "$2" "$3" > "$FPD/out.json" 2> "$FPD/err"
}
# _jt <python expr over d = the built document> — exit 0 iff truthy.
# eval() is deliberate and safe here: every expression passed in is a string
# literal written in THIS test file, and the only data it ever sees is the JSON
# this test just produced in its own mktemp dir. No external or untrusted input
# reaches it, and it is never used outside this hermetic selftest.
_jt() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$FPD/out.json" "$1" 2>/dev/null; }

# the writer exactly as it was before ga-gjfe78, kept here as the compatibility oracle
cat > "$FPD/legacy.py" <<'PY'
import json, sys
raw, run_utc, port, ok, failed, total = sys.argv[1:7]
dbs = {}
try:
    with open(raw) as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) >= 4:
                dbs[p[0]] = {"issues": int(p[1]), "head": p[2], "backup_size": p[3]}
except FileNotFoundError:
    pass
json.dump({"run_utc": run_utc, "port": int(port), "bucket": "urblink-dolt-backups",
           "ok": int(ok), "failed": int(failed), "total": int(total),
           "databases": dbs}, sys.stdout, indent=2)
PY

# 1) nothing failed → byte-identical to what the old writer produced
_raw "beads|10|bh1|1M" "gastown|20|gh1|2M"
_build "beads gastown" "" "" 2 0 2
python3 "$FPD/legacy.py" "$FPD/raw" "2026-09-25T07:04:02Z" 52756 2 0 2 > "$FPD/legacy.json"
cmp -s "$FPD/out.json" "$FPD/legacy.json" \
  && ok "no failures → output is BYTE-IDENTICAL to the pre-ga-gjfe78 writer (existing readers see nothing new on a good night)" \
  || bad "no failures → output differs from the old writer: $(diff "$FPD/legacy.json" "$FPD/out.json" | head -5 | tr '\n' ' ')"

# 2) hq failed; previous fingerprint is a legacy one (no per-db run_utc) where hq was ok
cat > "$FPD/prev-legacy.json" <<'JSON'
{"run_utc": "2026-09-20T07:00:00Z", "port": 52756, "bucket": "urblink-dolt-backups", "ok": 2, "failed": 0, "total": 2,
 "databases": {"beads": {"issues": 1, "head": "old-b", "backup_size": "1M"}, "hq": {"issues": 7242, "head": "hq-old", "backup_size": "13G"}}}
JSON
_raw "beads|10|bh1|1M"
_build "beads hq" " hq(sync)" "$FPD/prev-legacy.json" 1 1 2
_jt 'sorted(d["databases"]) == ["beads", "hq"]' && ok "failed db stays LISTED in databases (the bug: it vanished)" || bad "failed db is not listed in databases"
_jt 'd["databases"]["hq"]["status"] == "failed"' && ok "failed db is marked status=failed" || bad "failed db not marked failed"
_jt 'd["databases"]["hq"]["reason"] == "sync"' && ok "reason taken from the run's own failure token (sync)" || bad "reason not carried"
_jt 'd["databases"]["hq"]["last_ok_run_utc"] == "2026-09-20T07:00:00Z"' && ok "last_ok_run_utc = the shared run time of the previous fingerprint where hq was last ok" || bad "last_ok_run_utc wrong"
_jt 'd["databases"]["hq"]["last_ok"] == {"issues": 7242, "head": "hq-old", "backup_size": "13G"}' && ok "last good issues/head/backup_size preserved under last_ok" || bad "last_ok values not preserved"
_jt 'not ({"run_utc", "issues", "head", "backup_size"} & set(d["databases"]["hq"]))' && ok "failed entry carries NO run_utc/issues/head/backup_size at its top level (nothing an old reader takes as proof)" || bad "failed entry still carries a proof-looking key"
_jt 'set(d["databases"]["hq"]) == {"status", "reason", "last_ok_run_utc", "last_ok"}' && ok "failed entry has exactly status/reason/last_ok_run_utc/last_ok (no extra claim such as a known/none flag)" || bad "failed entry key set drifted: $(python3 -c 'import json,sys; print(sorted(json.load(open(sys.argv[1]))["databases"]["hq"]))' "$FPD/out.json" 2>&1)"
_jt 'd["databases"]["beads"] == {"issues": 10, "head": "bh1", "backup_size": "1M"}' && ok "the ok sibling is untouched (no status key, same shape as before)" || bad "ok sibling changed shape"
_jt 'd["ok"] == 1 and d["failed"] == 1 and d["total"] == 2 and d["run_utc"] == "2026-09-25T07:04:02Z" and d["port"] == 52756' && ok "top-level run_utc/port/ok/failed/total pass through unchanged" || bad "top-level fields changed"

# 3) previous entry had its OWN run_utc (an ad hoc reseed refreshed it) → that wins over the shared one
cat > "$FPD/prev-perdb.json" <<'JSON'
{"run_utc": "2026-09-20T07:00:00Z", "databases": {"hq": {"issues": 5, "backup_size": "9G", "run_utc": "2026-09-22T15:30:00Z"}}}
JSON
_raw "beads|10|bh1|1M"
_build "beads hq" " hq(s3)" "$FPD/prev-perdb.json"
_jt 'd["databases"]["hq"]["last_ok_run_utc"] == "2026-09-22T15:30:00Z"' && ok "previous per-db run_utc (ad hoc reseed) wins over the shared top-level time" || bad "per-db run_utc precedence lost"
_jt 'd["databases"]["hq"]["last_ok"]["backup_size"] == "9G" and d["databases"]["hq"]["reason"] == "s3"' && ok "last_ok backup_size + reason=s3 carried" || bad "last_ok/reason wrong for the per-db case"

# 4) SECOND consecutive failed night — the last-ok date must be carried forward, not reset to last night
python3 - "$FPD" <<'PY'
import json, sys
d = json.load(open(sys.argv[1] + "/out.json"))
json.dump(d, open(sys.argv[1] + "/prev-failed.json", "w"))
PY
_raw "beads|11|bh2|1M"
_build "beads hq" " hq(sync)" "$FPD/prev-failed.json"
_jt 'd["databases"]["hq"]["last_ok_run_utc"] == "2026-09-22T15:30:00Z" and d["databases"]["hq"]["last_ok"]["backup_size"] == "9G"' && ok "night 2 of failing: the ORIGINAL last-ok date/values are carried forward (not reset to the previous failed night)" || bad "second failed night lost the real last-ok date"

# 5) previous fingerprint UNREADABLE → last ok is NOT KNOWN (null), never a made-up value
_raw "beads|10|bh1|1M"
: > "$FPD/prev-empty.json"
echo '{ not json' > "$FPD/prev-garbage.json"
echo '["a list"]' > "$FPD/prev-list.json"
echo '{"run_utc": "2026-09-20T07:00:00Z", "databases": "x"}' > "$FPD/prev-baddbs.json"
for variant in "" "$FPD/does-not-exist.json" "$FPD/prev-empty.json" "$FPD/prev-garbage.json" "$FPD/prev-list.json" "$FPD/prev-baddbs.json"; do
  _build "beads hq" " hq(sync)" "$variant"
  _jt 'd["databases"]["hq"]["last_ok_run_utc"] is None and d["databases"]["hq"]["last_ok"] is None' \
    && ok "previous fingerprint unusable (${variant:+${variant##*/}}${variant:-<no file given>}) → last_ok null (not known), never a fabricated value" \
    || bad "unusable previous fingerprint (${variant:-<none>}) must give last_ok null"
done

# 6) previous fingerprint readable but has no entry for this db. This is EXACTLY
#    what the old writer left behind for hq, so absence proves nothing about
#    whether hq ever had a good backup — the honest answer is null (not known).
#    A "none"/"never" claim here would be false on the first night after deploy.
cat > "$FPD/prev-nohq.json" <<'JSON'
{"run_utc": "2026-09-20T07:00:00Z", "databases": {"beads": {"issues": 1, "head": "x", "backup_size": "1M"}}}
JSON
_build "beads hq" " hq(sync)" "$FPD/prev-nohq.json"
_jt 'd["databases"]["hq"]["last_ok_run_utc"] is None and d["databases"]["hq"]["last_ok"] is None and d["databases"]["hq"]["status"] == "failed"' \
  && ok "previous readable but WITHOUT the db (what the old writer left for hq) → failed entry with last_ok null = not known, no claim that none ever existed" \
  || bad "db absent from a readable previous file must give last_ok null"

# 7) previous entry present but malformed / unrecognized status → cannot know
cat > "$FPD/prev-odd.json" <<'JSON'
{"run_utc": "2026-09-20T07:00:00Z", "databases": {"hq": "oops", "dc": {"status": "partial", "backup_size": "1M"}}}
JSON
_build "beads hq dc" " hq(sync) dc(sync)" "$FPD/prev-odd.json"
_jt 'd["databases"]["hq"]["last_ok"] is None and d["databases"]["dc"]["last_ok"] is None and d["databases"]["dc"]["last_ok_run_utc"] is None' \
  && ok "previous entry not an object / unrecognized status → last_ok null (does not guess)" \
  || bad "odd previous entries must give last_ok null"

# 8) the discovered list is the source of truth for WHO failed; the text only supplies the reason
_raw "beads|10|bh1|1M"
_build "beads hq" "" "$FPD/prev-legacy.json"
_jt 'd["databases"]["hq"]["status"] == "failed" and d["databases"]["hq"]["reason"] == "unknown"' \
  && ok "db discovered but neither succeeded nor named in the failure text → still listed as failed, reason=unknown" \
  || bad "a db missing from both the success rows and the failure text must not vanish"
_build "beads hq" " hq(sync" "$FPD/prev-legacy.json"
_jt 'd["databases"]["hq"]["status"] == "failed" and d["databases"]["hq"]["reason"] == "unknown"' \
  && ok "malformed failure token → reason=unknown, no crash" || bad "malformed failure token broke the writer"
_build "beads" " hq(disco)" "$FPD/prev-legacy.json"
_jt 'd["databases"]["hq"]["status"] == "failed" and d["databases"]["hq"]["reason"] == "disco"' \
  && ok "db named only in the failure text (discovered list empty of it) → still listed, reason=disco" \
  || bad "a db named in the failure text must be listed even if the discovered list lacks it"
# disco+s3 is the token the main loop writes when the disk refused today's sync AND
# the S3 mirror is not proven — the one failure where S3 itself is in doubt. The
# alert distinguishes it from a plain disco; the published reason must too, not
# collapse it to "unknown" because of the '+'.
_build "beads hq" " hq(disco+s3)" "$FPD/prev-legacy.json"
_jt 'd["databases"]["hq"]["status"] == "failed" and d["databases"]["hq"]["reason"] == "disco+s3"' \
  && ok "hq(disco+s3) → reason=disco+s3 (S3 NOT proven stays distinguishable from plain disco)" \
  || bad "the disco+s3 failure token was degraded (expected reason=disco+s3; the '+' must be accepted in a reason token)"

# 9) writer → consumer contract, through the REAL parser (subshell: both scripts define AWS/LOG/…)
RECLAIM_LIB="$HERE/dolt-backup-residue-reclaim.sh"
_consumer_sees() {
  ( export DOLT_BACKUP_RESIDUE_RECLAIM_LIB=1; . "$RECLAIM_LIB"; : > "$FPD/parsed"
    _parse_fingerprint_to_file "$FPD/out.json" "$1" "$FPD/parsed"; cat "$FPD/parsed" )
}
_raw "beads|10|bh1|1M"
_build "beads hq" " hq(sync)" "$FPD/prev-legacy.json" 1 1 2
[ -n "$(_consumer_sees beads)" ] && ok "contract: the real residue-reclaim parser still reads the ok entry as proof" || bad "contract: ok entry no longer parses"
[ -z "$(_consumer_sees hq)" ] && ok "contract: the real residue-reclaim parser reads the failed entry as NO proof" || bad "contract: failed entry parsed as proof: '$(_consumer_sees hq)'"
rm -rf "${FPD:?}" 2>/dev/null || true

echo ""
echo "── drift-guard: the live flow builds the fingerprint through the tested function (ga-gjfe78) ──"
if grep -qF '_build_run_fingerprint "$RAW" "$RUN_UTC" "$PORT" "$ok" "$failed" "$total" "$DBS" "$FAILED_DBS"' "$SCRIPT"; then
  ok "live flow calls _build_run_fingerprint with the discovered list and the failure text"
else
  bad "live flow does not pass \$DBS and \$FAILED_DBS to _build_run_fingerprint — failed dbs would vanish again"
fi
if grep -B1 -F 'PREV_META="$(mktemp)"' "$SCRIPT" | grep -qF 'if [ "$failed" -gt 0 ]; then'; then
  ok "previous fingerprint is fetched ONLY when something failed (a clean night never reads it) so last_ok can be preserved"
else
  bad "previous-fingerprint fetch is missing or no longer gated on failed>0"
fi
if grep -qF 'NOT publishing' "$SCRIPT"; then
  ok "a fingerprint that could not be built/validated is NOT published over the last good one"
else
  bad "no guard against publishing an empty/invalid fingerprint over the last good one"
fi

# ── _publish_run_fingerprint() (ga-dgnpyj) ─────────────────────────────────────
# The two uploads at the end of the run used to end in `|| true`. _meta/latest.json
# is the ONLY "S3 is fresh" proof its consumers have (dolt-backup-residue-reclaim.sh,
# dolt-backup-reseed.sh); when its upload failed, the previous night's file stayed,
# its older run_utc kept those consumers inert, and residue-reclaim files that under
# "SPARED ... expected, self-healing" — which never notifies. A permanent upload
# failure therefore alarmed nobody. Same family as ga-gjfe78: a failed write and
# "nothing to do" read as the same value.
echo ""
echo "── _publish_run_fingerprint() — a failed latest.json upload is never swallowed (ga-dgnpyj) ──"

type _publish_run_fingerprint >/dev/null 2>&1 \
  && ok "_publish_run_fingerprint defined by lib-mode source" \
  || bad "_publish_run_fingerprint NOT defined — the uploads are still inline with '|| true'"

PUB_DIR="$(mktemp -d)"
PUB_CALLS="$PUB_DIR/aws-calls"; PUB_NOTIFY="$PUB_DIR/notify-calls"; PUB_LOG="$PUB_DIR/log"
printf '{"run_utc":"2026-09-25T07:00:00Z"}\n' > "$PUB_DIR/meta.json"
cat > "$PUB_DIR/aws" <<'STUB'
#!/bin/bash
# fake aws: records every call; FAKE_UP_FAIL_LATEST / FAKE_UP_FAIL_DATED make the
# matching s3 cp destination fail (rc 1) — latest.json vs the dated <ts>.json copy.
printf '%s\n' "$*" >> "$PUB_CALLS"
if [ "$1 $2" = "s3 cp" ]; then
  case "$4" in
    */_meta/latest.json) exit "${FAKE_UP_FAIL_LATEST:-0}" ;;
    */_meta/2*.json)     exit "${FAKE_UP_FAIL_DATED:-0}" ;;
  esac
fi
echo "unhandled aws stub invocation: $*" >&2; exit 1
STUB
chmod +x "$PUB_DIR/aws"
cat > "$PUB_DIR/notify" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$PUB_NOTIFY"
STUB
chmod +x "$PUB_DIR/notify"
export PUB_CALLS PUB_NOTIFY

# _run_publish <latest-fail 0|1> <dated-fail 0|1> [aws-binary] → rc of the function
_run_publish() {
  : > "$PUB_CALLS"; : > "$PUB_NOTIFY"; : > "$PUB_LOG"
  AWS="${3:-$PUB_DIR/aws}" META="$PUB_DIR/meta.json" S3="s3://testbucket" LOG="$PUB_LOG" \
    NOTIFY="$PUB_DIR/notify" FAKE_UP_FAIL_LATEST="$1" FAKE_UP_FAIL_DATED="$2" \
    _publish_run_fingerprint
}
_upload_count() { grep -c '^s3 cp ' "$PUB_CALLS"; }
_notify_count() { grep -c . "$PUB_NOTIFY"; }

# Scenario A: both uploads work → success, silent, and the log SAYS it published.
_run_publish 0 0 && ok "scenario A (both uploads ok): returns success" || bad "scenario A: should return success"
[ "$(_upload_count)" = "2" ] && ok "scenario A: both latest.json and the dated copy were uploaded" || bad "scenario A: expected 2 uploads, got $(_upload_count)"
[ "$(_notify_count)" = "0" ] && ok "scenario A: no notification on success" || bad "scenario A: notified on success: $(cat "$PUB_NOTIFY")"
grep -qF "published _meta/latest.json" "$PUB_LOG" && ok "scenario A: log positively records the publish" || bad "scenario A: no positive 'published' line in the log"

# Scenario B: latest.json upload FAILS (dated ok) → must fail, notify once, log FAILED,
# and must NOT log the success line (the run does not report the fingerprint as published).
_run_publish 1 0 && bad "scenario B (latest.json upload fails): returned success — the failure was swallowed" || ok "scenario B (latest.json upload fails): returns failure"
[ "$(_notify_count)" = "1" ] && ok "scenario B: notify_fail fired exactly once" || bad "scenario B: expected 1 notification, got $(_notify_count)"
grep -qF "latest.json" "$PUB_NOTIFY" && ok "scenario B: the notification names _meta/latest.json (actionable)" || bad "scenario B: notification does not name latest.json: $(cat "$PUB_NOTIFY")"
grep -qF "FAILED" "$PUB_LOG" && ok "scenario B: log records the failed upload" || bad "scenario B: nothing logged about the failed upload"
grep -qF "published _meta/latest.json" "$PUB_LOG" && bad "scenario B: log claims the fingerprint was published although its upload failed" || ok "scenario B: no 'published' line when latest.json did not upload"
[ "$(_upload_count)" = "2" ] && ok "scenario B: the dated copy is still attempted (independent of latest.json)" || bad "scenario B: expected the dated upload to still be attempted (2 uploads), got $(_upload_count)"

# Scenario C: only the dated (audit-only) copy fails → the freshness proof IS current,
# so success and NO alarm — but the failure is still logged, not silently dropped.
_run_publish 0 1 && ok "scenario C (only the dated copy fails): returns success — the proof is current" || bad "scenario C: latest.json uploaded, should be success"
[ "$(_notify_count)" = "0" ] && ok "scenario C: no notification for an audit-only copy" || bad "scenario C: notified for the dated copy: $(cat "$PUB_NOTIFY")"
grep -qF "dated" "$PUB_LOG" && ok "scenario C: the dated-copy failure is logged" || bad "scenario C: dated-copy failure vanished from the log"

# Scenario D: BOTH fail → still exactly ONE notification per run (not one per upload).
_run_publish 1 1 && bad "scenario D (both fail): returned success" || ok "scenario D (both fail): returns failure"
[ "$(_notify_count)" = "1" ] && ok "scenario D: one notification per run, not one per failed upload" || bad "scenario D: expected 1 notification, got $(_notify_count)"

# Scenario E: the aws binary itself is missing (rc 127) — "could not run" is a failure
# too, not a silent pass.
_run_publish 0 0 "$PUB_DIR/no-such-aws" 2>/dev/null && bad "scenario E (aws missing): returned success" || ok "scenario E (aws missing): returns failure"
[ "$(_notify_count)" = "1" ] && ok "scenario E: a missing aws binary still notifies" || bad "scenario E: expected 1 notification, got $(_notify_count)"

# drift-guard: the live flow calls it exactly once (one alarm per night) and no
# latest.json upload line is left swallowed by '|| true'.
CALLS=$(grep -c '^ *_publish_run_fingerprint *\(#.*\)\?$' "$SCRIPT")
[ "$CALLS" = "1" ] && ok "drift-guard: the live flow calls _publish_run_fingerprint exactly once" || bad "drift-guard: expected exactly 1 call site of _publish_run_fingerprint, got $CALLS"
if grep -F '_meta/latest.json' "$SCRIPT" | grep -F 's3 cp' | grep -qF '|| true'; then
  bad "drift-guard: an 's3 cp ... _meta/latest.json' line still ends in '|| true' — the upload result is swallowed again"
else
  ok "drift-guard: no s3 cp of _meta/latest.json ends in '|| true'"
fi
rm -f "$PUB_DIR"/aws "$PUB_DIR"/notify "$PUB_DIR"/meta.json "$PUB_CALLS" "$PUB_NOTIFY" "$PUB_LOG" 2>/dev/null || true

# ── ga-ua269q: the nightly's REAL failure sequence, end to end ──────────────────────────
# Measured 2026-09-26 04:01:13 → 04:02:05 (hq): the disk preflight passes by a thin margin,
# the server-mediated sync starts, the connection is cut ("connection was closed") after the
# aborted sync already wrote ~2.1GB into the staging, and then BOTH the retry's preflight and
# the offline fallback's preflight refuse. The mirror added for the FIRST refusal site
# (ga-btnq6h) never ran on that path, so S3 stayed at an old manifest — 5 nights in a row.
# The unit tests above stub the helpers; the wiring that was missing lives in the main loop,
# which lib mode never runs. So this runs the WHOLE script (/bin/bash, like launchd) as a
# subprocess against a throwaway city, with stub dolt/df/aws/notify/gc/sleep first on PATH.
# Nothing real is touched: the city, the bucket, the notifier and the mailer are all fakes.
echo "── end-to-end: disk refusal AFTER an aborted sync (ga-ua269q) — real subprocess, stubbed dolt/df/aws ──"
E2E_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/s3backup-e2e.XXXXXX")"
trap '[ -n "${E2E_KEEP:-}" ] || rm -rf "$E2E_ROOT"' EXIT   # E2E_KEEP=1 keeps the throwaway cities for debugging

e2e_tid() { printf '%032d' "$1"; }                       # 32 chars of [0-9] = a valid table id
_E_LOCKH="0aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; _E_ROOTH="0bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"; _E_GCG="00000000000000000000000000000000"
e2e_mkmanifest() { # <file> <n_tables> — names tables 1..n; no trailing newline, like Dolt's
  local f="$1" n="$2" i s="5:__DOLT__:$_E_LOCKH:$_E_ROOTH:$_E_GCG"
  for i in $(seq 1 "$n"); do s="$s:$(e2e_tid "$i"):$((i*7))"; done
  printf '%s' "$s" > "$f"
}
e2e_mkbackup() { # <dir> <n_tables> — a CLOSED backup dir (every named table present)
  local d="$1" n="$2" i; mkdir -p "$d"; e2e_mkmanifest "$d/manifest" "$n"
  for i in $(seq 1 "$n"); do printf 'table%s' "$i" > "$d/$(e2e_tid "$i").darc"; done
}

e2e_write_stubs() { # <bin dir>
  local b="$1"; mkdir -p "$b"
  cat > "$b/dolt" <<'STUB'
#!/bin/bash
# fake dolt: answers only the queries dolt-s3-backup.sh makes. E2E_SYNC_MODE:
#   ok                      — sync succeeds, touches nothing
#   abort                   — writes an EXTRA table into the staging, leaves the manifest
#                             alone, eats the disk headroom, then the connection is cut
#   abort_changes_manifest  — same, but the manifest is also replaced (a half-applied sync)
q=""; while [ $# -gt 0 ]; do [ "$1" = "-q" ] && q="$2"; shift; done
echo "dolt: $q" >> "$E2E_CALLS"
case "$q" in
  "SHOW DATABASES") { echo Database; for d in ${E2E_DBS:-hq}; do echo "$d"; done; echo information_schema; } ;;
  "SELECT 1") echo 1 ;;
  # Real Dolt (2.3.1, measured for ga-94vxdw): `backup add <name> file://<dir>` CREATES <dir> when it is
  # absent, and a repeat add of a registered name ("already exists") creates it again. A stub that did
  # nothing here is what hid the empty .dolt-backup/hq the nightly re-made every night.
  *"CALL DOLT_BACKUP('add'"*) d="$(printf '%s' "$q" | sed -n "s#.*'file://\([^']*\)'.*#\1#p")"; [ -n "$d" ] && mkdir -p "$d" ;;
  # ga-ke5w2ie.22: the nightly reads a db's head from dolt_branches. Shape MEASURED on a real Dolt 2.3.1 sql-server: header
  # `hash`, then the 32-char commit hash; a failing query is rc 1 with the error on stderr and NOTHING on stdout (the other
  # answers — the header alone, a row that is no hash — are the stub of the _db_head_of unit tests). E2E_HEAD_MODE (ok|abort)
  # applies to E2E_HEAD_BAD_DB, or to every db when that is unset.
  *"dolt_branches"*)
    hmode=ok
    if [ -z "${E2E_HEAD_BAD_DB:-}" ] || [[ "$q" == *"\`${E2E_HEAD_BAD_DB}\`"* ]]; then hmode="${E2E_HEAD_MODE:-ok}"; fi
    case "$hmode" in
      abort) echo "error on line 1 for query $q: Error 1105 (HY000): row read wait bigger than connection timeout" >&2; exit 1 ;;
      *)     printf 'hash\n%s\n' 'i6l17urfd2rqe0gabia8c43hjooi0do0' ;;
    esac ;;
  *"SELECT COUNT(*)"*) printf 'COUNT(*)\n5\n' ;;
  *"CALL DOLT_BACKUP('sync'"*)
    case "${E2E_SYNC_MODE:-ok}" in
      abort|abort_changes_manifest)
        printf 'partial-table-bytes' > "$E2E_STAGING/$(printf '%032d' 99).darc"
        [ "$E2E_SYNC_MODE" = abort_changes_manifest ] && cp "$E2E_STATE/new_manifest" "$E2E_STAGING/manifest"
        : > "$E2E_STATE/disk_full"
        echo "error on line 1 for query CALL DOLT_BACKUP('sync', 'hq-backup'): Error 1105 (HY000): connection was closed"
        exit 1 ;;
      boom)   # an outright failure that is neither a stale manifest nor a cut connection: no retry, the db just FAILS
        echo "error on line 1 for query $q: Error 1105 (HY000): boom (stub)"; exit 1 ;;
    esac ;;
esac
exit 0
STUB
  cat > "$b/df" <<'STUB'
#!/bin/bash
# fake df: plenty of room until the aborted sync flips $E2E_STATE/disk_full
if [ -e "$E2E_STATE/disk_full" ]; then avail=1000000; else avail=5000000; fi
printf 'Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/fake 9999999 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' "$avail"
STUB
  printf '#!/bin/bash\nexit 0\n' > "$b/sleep"
  printf '#!/bin/bash\necho "$*" >> "$E2E_NOTIFY_CALLS"\n' > "$b/notify"
  printf '#!/bin/bash\necho "gc $*" >> "$E2E_CALLS"\nexit 0\n' > "$b/gc"
  printf '#!/bin/bash\necho "mail $*" >> "$E2E_CALLS"\n' > "$b/fake_mail"
  # fake aws: the bucket is a directory ($FB/<db>/<object>) — same shape as the proof lib's own selftest
  cat > "$b/aws" <<'STUB'
#!/bin/bash
echo "aws $*" >> "$CALLS"
[ "$1" = "--version" ] && { echo "aws-cli/fake"; exit 0; }
sub="$1"; shift
case "$sub" in
  s3api)
    prefix=""; while [ $# -gt 0 ]; do [ "$1" = "--prefix" ] && prefix="$2"; shift; done
    d="$FB/${prefix%/}"
    if [ ! -d "$d" ] || [ -z "$(ls -A "$d" 2>/dev/null)" ]; then echo "None"; exit 0; fi
    out=""; for f in "$d"/*; do out="${out:+$out	}${prefix}$(basename "$f")"; done
    echo "$out"; exit 0 ;;
  s3)
    op="$1"; shift
    case "$op" in
      cp)
        src="$1"; dst="$2"
        case "$src" in
          s3://*) key="${src#s3://*/}"; [ -f "$FB/$key" ] || exit 1; cp "$FB/$key" "$dst"; exit 0 ;;
          *)      [ "${E2E_AWS_NOOP:-0}" = 1 ] && case "$dst" in */manifest) exit 0 ;; esac
                  key="${dst#s3://*/}"; mkdir -p "$FB/$(dirname "$key")"; cp "$src" "$FB/$key"; exit 0 ;;
        esac ;;
      sync)
        dir="${1%/}"; dst="$2"; shift 2
        dry=0; excl=""
        while [ $# -gt 0 ]; do
          case "$1" in --dryrun) dry=1 ;; --exclude) excl="$excl $2"; shift ;; esac; shift
        done
        key="${dst#s3://*/}"; key="${key%/}"; mkdir -p "$FB/$key"
        for f in "$dir"/*; do
          [ -f "$f" ] || continue; n="$(basename "$f")"
          skip=0; for e in $excl; do [ "$e" = "$n" ] && skip=1; done; [ $skip = 1 ] && continue
          if [ ! -f "$FB/$key/$n" ] || [ "$(wc -c < "$f")" != "$(wc -c < "$FB/$key/$n")" ]; then
            if [ "$dry" = 1 ]; then echo "(dryrun) upload: $f to $dst$n"; elif [ "${E2E_AWS_NOOP:-0}" != 1 ]; then cp "$f" "$FB/$key/$n"; fi
          fi
        done
        exit 0 ;;
    esac ;;
esac
exit 99
STUB
  chmod +x "$b"/*
}

# e2e_case <name> <staging: closed|broken> <sync mode> <disk at start: ok|full>
# Leaves the run's paths in E2E_DIR / E2E_LOG and the script's exit code in E2E_RC.
e2e_case() {
  local name="$1" staging="$2" mode="$3" disk0="$4" E
  E="$E2E_ROOT/$name"; E2E_DIR="$E"
  # Fail-safe: this runs the script for real. A script WITHOUT the CITY/NOTIFY overrides (e.g. the
  # gate's base-commit check re-running this selftest against code from before the seam existed)
  # would use its hardcoded real city — the real log, the real failure-streak counter, a real push.
  # Refuse to run it at all; the assertions below then fail cleanly against a run that never happened.
  if ! grep -qF 'CITY="${DOLT_S3_BACKUP_CITY:-' "$SCRIPT" || ! grep -qF 'NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-' "$SCRIPT"; then
    mkdir -p "$E"; E2E_LOG="$E/never-ran.log"; E2E_RC=99
    bad "e2e $name: the script under test has no DOLT_S3_BACKUP_CITY/NOTIFY override — running it would touch the REAL city (log, streak counter, push); NOT run"
    return 0
  fi
  mkdir -p "$E/state" "$E/tmp" "$E/home" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" "$E/city/.beads/dolt/hq" "$E/bucket"
  e2e_write_stubs "$E/bin"
  printf 'listener:\n  port: 43210\ndata_dir: "%s"\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  echo live > "$E/city/.beads/dolt/hq/blob"
  e2e_mkbackup "$E/city/.dolt-backup/hq" 4                 # local staging: 4 tables, closed
  [ "$staging" = broken ] && rm -f "$E/city/.dolt-backup/hq/$(e2e_tid 3).darc"
  e2e_mkbackup "$E/bucket/hq" 2                            # S3: the older copy from the last repair (closed)
  e2e_mkmanifest "$E/state/new_manifest" 3                 # what a half-applied sync leaves (tables 1-3, all present)
  [ "$disk0" = full ] && : > "$E/state/disk_full"
  E2E_LOG="$E/city/.gc/logs/dolt-s3-backup.log"
  env -i HOME="$E/home" TMPDIR="$E/tmp" PATH="$E/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOLT_S3_BACKUP_CITY="$E/city" DOLT_S3_BACKUP_NOTIFY="$E/bin/notify" BACKUP_FAIL_FAKE_MAIL="$E/bin/fake_mail" \
    RESEED_AFTER_UPLOAD=0 FB="$E/bucket" CALLS="$E/aws.calls" \
    DOLT_BACKUP_EPHEMERAL_DBS="${E2E_EPH_DBS-}" \
    E2E_STAGING="$E/city/.dolt-backup/hq" E2E_STATE="$E/state" E2E_CALLS="$E/dolt.calls" \
    E2E_NOTIFY_CALLS="$E/notify.calls" E2E_SYNC_MODE="$mode" \
    timeout 120 /bin/bash "$SCRIPT" > "$E/run.out" 2>&1
  E2E_RC=$?
  : >> "$E/notify.calls"; : >> "$E/aws.calls"; : >> "$E/dolt.calls"
}
e2e_same() { cmp -s "$1" "$2"; }                            # byte-identical files

# ── A: the measured sequence — preflight OK, sync cut, retry refused, fallback refused ──
e2e_case case-a closed abort ok
if [ "$E2E_RC" -eq 0 ] && [ "$(grep -c 'hq: sync preflight OK' "$E2E_LOG")" = 1 ] \
   && [ "$(grep -c 'hq: sync preflight REFUSED' "$E2E_LOG")" = 2 ] \
   && grep -q 'connection-timeout on sync — retrying' "$E2E_LOG" \
   && [ "$(grep -c "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" = 1 ]; then
  ok "e2e A: the harness reproduces the measured chain (preflight OK → sync cut → retry refused → fallback refused)"
else
  bad "e2e A: harness did not reproduce the 04:01:13→04:02:05 chain (rc=$E2E_RC) — $(tail -5 "$E2E_LOG" | tr '\n' '|')"
fi
grep -q 'existing staging mirrored to S3 anyway' "$E2E_LOG" \
  && ok "e2e A: the log says the existing staging was mirrored to S3 anyway (the bead's acceptance line)" \
  || bad "e2e A: no 'existing staging mirrored to S3 anyway' line — S3 was left at the old copy (the ga-ua269q bug)"
e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_DIR/city/.dolt-backup/hq/manifest" \
  && ok "e2e A: the S3 manifest advanced to the staging's manifest" \
  || bad "e2e A: the S3 manifest did NOT advance — still the old 2-table copy"
missing=""; for i in 1 2 3 4 99; do [ -f "$E2E_DIR/bucket/hq/$(e2e_tid "$i").darc" ] || missing="$missing $i"; done
[ -z "$missing" ] && ok "e2e A: every table the new manifest names is in the bucket" || bad "e2e A: tables missing from the bucket:$missing"
grep -q 'hq(disco)' "$E2E_DIR/notify.calls" && ! grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls" \
  && ok "e2e A: the alert says (disco) — the disk refusal, with S3 proven sound (not disco+s3)" \
  || bad "e2e A: alert tag wrong: $(cat "$E2E_DIR/notify.calls")"
grep -q -- '--delete' "$E2E_DIR/aws.calls" \
  && bad "e2e A: an aws call used --delete — the mirror on a failed night must be additive" \
  || ok "e2e A: no aws call used --delete (additive mirror only)"

# ── B: a half-applied sync CHANGED the manifest — the fingerprint gate must keep it inert ──
# Its new manifest is CLOSED (tables 1-3 exist), so the closure proof alone would let it
# through: only the before/after fingerprint stops it.
e2e_case case-b closed abort_changes_manifest ok
e2e_mkmanifest "$E2E_ROOT/old-s3-manifest" 2                # what S3 held BEFORE the run, rebuilt independently
if ! grep -q 'mirrored to S3 anyway' "$E2E_LOG" && e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_ROOT/old-s3-manifest" \
   && ! e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_DIR/city/.dolt-backup/hq/manifest" \
   && [ ! -f "$E2E_DIR/bucket/hq/$(e2e_tid 99).darc" ]; then
  ok "e2e B: manifest changed by the aborted sync → NOTHING mirrored (S3 untouched, extra table not uploaded)"
else
  bad "e2e B: a staging whose manifest the aborted sync changed was mirrored to S3 anyway"
fi
grep -q '\] hq: disk refusal after an aborted sync — staging manifest CHANGED' "$E2E_LOG" \
  && ok "e2e B: the log says WHY it is inert (manifest changed during the attempt)" \
  || bad "e2e B: inert but silent — the log gives no reason: $(grep -i 'hq:' "$E2E_LOG" | tail -3 | tr '\n' '|')"
grep -q 'hq(disco' "$E2E_DIR/notify.calls" \
  && ok "e2e B: the failure is still reported (hq(disco…) in the alert)" \
  || bad "e2e B: alert lost the hq failure: $(cat "$E2E_DIR/notify.calls")"

# ── C: manifest untouched but the staging is NOT closed — the closure proof must refuse ──
e2e_case case-c broken abort ok
if ! grep -q 'mirrored to S3 anyway' "$E2E_LOG" && [ "$(ls "$E2E_DIR/bucket/hq" | wc -l | tr -d ' ')" = 3 ] \
   && e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_ROOT/old-s3-manifest"; then
  ok "e2e C: staging whose manifest names a missing table → nothing uploaded (S3 keeps its 2 tables + old manifest)"
else
  bad "e2e C: a non-closed staging was mirrored: $(ls "$E2E_DIR/bucket/hq" | tr '\n' ' ')"
fi
grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls" \
  && ok "e2e C: the alert says (disco+s3) — S3 was not brought up to date and that is not hidden" \
  || bad "e2e C: alert tag wrong: $(cat "$E2E_DIR/notify.calls")"

# ── F: the FIRST refusal site (ga-btnq6h) is unchanged: refused before any sync is attempted ──
e2e_case case-f closed ok full
if grep -q 'existing staging mirrored to S3 anyway' "$E2E_LOG" \
   && e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_DIR/city/.dolt-backup/hq/manifest" \
   && [ "$(grep -c "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" = 0 ]; then
  ok "e2e F: first-site refusal (no sync attempted) still mirrors the staging — ga-btnq6h behaviour intact"
else
  bad "e2e F: first-site refusal regressed: $(grep 'hq:' "$E2E_LOG" | tail -3 | tr '\n' '|')"
fi

# ── H: a healthy night — the harness itself is sound, and no mirror-after-refusal noise ──
e2e_case case-h closed ok ok
if [ "$E2E_RC" -eq 0 ] && grep -q 'hq: OK (issues=5' "$E2E_LOG" && [ ! -s "$E2E_DIR/notify.calls" ] \
   && ! grep -q 'disk refusal' "$E2E_LOG" && e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_DIR/city/.dolt-backup/hq/manifest"; then
  ok "e2e H: a healthy night is untouched (hq OK, no alert, no refusal lines, S3 in step with staging)"
else
  bad "e2e H: healthy night misbehaved (rc=$E2E_RC): $(tail -6 "$E2E_LOG" | tr '\n' '|')"
fi

# ── ga-ke5w2ie.22: a db's head is read from dolt_branches, and an unreadable head is never taken for an empty one ──
# The nightly used to read it with `dolt_log ORDER BY date DESC LIMIT 1 2>/dev/null | tail -1`: on the WA's long history the
# server aborted that (Error 1105), the pipe hid dolt's exit status, and "head": "" went into _meta/latest.json for three
# nights. MEASURED 2026-12-02 on a real Dolt 2.3.1 sql-server, called the way dsql() calls it: `SELECT hash FROM \`db\`.dolt_branches
# WHERE name = 'main'` → rc 0, stdout "hash\n<32 chars>\n"; for a branch that does not exist → rc 0, stdout "hash\n" (the
# header alone: `| tail -1` returned "hash"); a missing database, a syntax error or a server that is down → rc 1, stdout EMPTY,
# the error on stderr. The stubs here are built from exactly those shapes (the locked repro is dolt-s3-backup-head.selftest.sh).
echo "── _is_dolt_commit_hash() / _db_head_of() (ga-ke5w2ie.22) ──"
HD_REAL="i6l17urfd2rqe0gabia8c43hjooi0do0"
hd_hash_ok()  { _is_dolt_commit_hash "$1" && ok "commit-hash shape accepted: $2" || bad "commit-hash shape REJECTED: $2 ('$1')"; }
hd_hash_bad() { _is_dolt_commit_hash "$1" && bad "commit-hash shape ACCEPTED: $2 ('$1')" || ok "commit-hash shape rejected: $2"; }
hd_hash_ok  "$HD_REAL" "a real Dolt hash"
hd_hash_ok  "00000000000000000000000000000000" "32 zeros (the alphabet's first char)"
hd_hash_ok  "vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv" "32 v (the alphabet's last char)"
hd_hash_bad "" "empty"
hd_hash_bad "hash" "the csv header"
hd_hash_bad "${HD_REAL%?}" "31 chars"
hd_hash_bad "${HD_REAL}0" "33 chars"
hd_hash_bad "wwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww" "32 w (one past the alphabet)"
hd_hash_bad "I6L17URFD2RQE0GABIA8C43HJOOI0DO0" "uppercase"
hd_hash_bad "i6l17urfd2rqe0gabia8c43hjooi0do-" "a dash"
hd_hash_bad "i6l17urfd2rqe0gabia8c43hjooi0d o" "a space inside"

HDS="$E2E_ROOT/head-read"; mkdir -p "$HDS"
cat > "$HDS/dolt" <<'STUB'
#!/bin/bash
# fake dolt for the head read, HDS_MODE picks what the server does
echo "$*" >> "$HDS_CALLS"
case "${HDS_MODE:-ok}" in
  ok)        printf 'hash\n%s\n' "$HDS_HASH" ;;
  header)    printf 'hash\n' ;;
  silent)    : ;;
  down)      echo "failed to initialize commit identity session variables from environment: dial tcp 127.0.0.1:1: connect: connection refused" >&2; exit 1 ;;
  abort)     echo "error on line 1 for query x: Error 1105 (HY000): row read wait bigger than connection timeout" >&2; exit 1 ;;
  fail-hash) printf 'hash\n%s\n' "$HDS_HASH"; echo "died after answering" >&2; exit 1 ;;
  hang)      exec /bin/sleep 20 ;;
  two)       printf 'hash\n%s\n%s\n' "$HDS_HASH" "$HDS_HASH" ;;
  row)       printf 'hash\n%s\n' "$HDS_ROW" ;;
esac
exit 0
STUB
chmod +x "$HDS/dolt"
HD_SAVE_DOLT="$DOLT"; HD_SAVE_HOST="$HOST"; HD_SAVE_PORT="${PORT-__unset__}"; HD_SAVE_TMO="$HEAD_READ_TIMEOUT"
hd_run() { # <mode> [row] — _db_head_of against the stub; leaves HD_RC, HEAD_VAL, HEAD_WHY
  export HDS_MODE="$1" HDS_ROW="${2-}" HDS_HASH="$HD_REAL" HDS_CALLS="$HDS/calls"
  : > "$HDS_CALLS"
  DOLT="$HDS/dolt"; HOST=127.0.0.1; PORT=43210; HEAD_READ_TIMEOUT=2
  _db_head_of "wadb"; HD_RC=$?
}
hd_expect() { # <label> <rc> <HEAD_VAL> <HEAD_WHY glob; empty = no reason at all>
  local why_ok=0
  case "$HEAD_WHY" in $4) why_ok=1 ;; esac
  if [ "$HD_RC" = "$2" ] && [ "$HEAD_VAL" = "$3" ] && [ "$why_ok" = 1 ]; then ok "$1"
  else bad "$1 — got rc=$HD_RC val='$HEAD_VAL' why='$HEAD_WHY'"; fi
}
HEAD_VAL=""; HEAD_WHY=""   # lib mode: both unset until the first call, and this file runs under set -u
hd_run ok;        hd_expect "_db_head_of: a real answer → the hash and no reason" 0 "$HD_REAL" ""
if grep -qF "dolt_branches" "$HDS/calls" && grep -qF "name = 'main'" "$HDS/calls" && grep -qF '`wadb`.dolt_branches' "$HDS/calls" \
   && grep -qF -- '--host 127.0.0.1 --port 43210 --user root --no-tls' "$HDS/calls" && grep -qF -- '--result-format csv' "$HDS/calls" \
   && ! grep -qF 'dolt_log' "$HDS/calls"; then
  ok "_db_head_of asks dolt_branches for main of THAT db — never dolt_log, which reads the whole history"
else bad "_db_head_of sent the wrong query: $(cat "$HDS/calls")"; fi
case "$HD_SAVE_TMO" in
  ''|*[!0-9]*|0) bad "HEAD_READ_TIMEOUT defaults to '$HD_SAVE_TMO' — not a positive number of seconds, so the head read would be unbounded" ;;
  *) [ "$HD_SAVE_TMO" -le 600 ] && ok "HEAD_READ_TIMEOUT defaults to ${HD_SAVE_TMO}s: the read is bounded (it is one row — a minute is generous)" \
       || bad "HEAD_READ_TIMEOUT defaults to ${HD_SAVE_TMO}s — longer than a whole sync's own budget" ;;
esac
hd_run header;    hd_expect "_db_head_of: the csv header alone (no main branch) → 'vazio', no head ('hash' is not one)" 1 "" "vazio:*"
hd_run silent;    hd_expect "_db_head_of: rc 0 and nothing at all → 'vazio'" 1 "" "vazio:*"
hd_run down;      hd_expect "_db_head_of: server down (rc 1, stdout empty) → 'falhou' with dolt's own words, NOT 'vazio'" 1 "" "falhou:*connection refused*"
hd_run abort;     hd_expect "_db_head_of: the WA's Error 1105 → 'falhou' naming it" 1 "" "falhou:*Error 1105*"
hd_run fail-hash; hd_expect "_db_head_of: a hash on stdout but rc 1 → 'falhou', the hash is NOT trusted" 1 "" "falhou:*died after answering*"
HD_T0="$(date +%s)"; hd_run hang; HD_T1="$(date +%s)"
hd_expect "_db_head_of: no answer within HEAD_READ_TIMEOUT → 'falhou' saying timeout" 1 "" "falhou:*timeout*"
[ $((HD_T1 - HD_T0)) -lt 10 ] && ok "_db_head_of: a hung dolt is cut at HEAD_READ_TIMEOUT (took $((HD_T1 - HD_T0))s of a 20s hang), not waited for" \
  || bad "_db_head_of: a hung dolt held the read for $((HD_T1 - HD_T0))s"
hd_run two;       hd_expect "_db_head_of: two rows → 'ilegivel'" 1 "" "ilegivel:*"
hd_run row "not-a-commit-hash"; hd_expect "_db_head_of: a row that is not a hash → 'ilegivel'" 1 "" "ilegivel:*"
hd_run row "${HD_REAL%?}";      hd_expect "_db_head_of: a 31-char row → 'ilegivel'" 1 "" "ilegivel:*"
hd_run abort;     hd_run ok; hd_expect "_db_head_of: after a failed read, the next ok read carries no stale reason" 0 "$HD_REAL" ""
hd_run ok;        hd_run abort; hd_expect "_db_head_of: after an ok read, a failed one carries no stale head (the previous db's head must never leak)" 1 "" "falhou:*"
mktemp() { return 1; }
hd_run ok;        hd_expect "_db_head_of: mktemp fails → 'falhou', the read does not even start" 1 "" "falhou:*temporário*"
[ ! -s "$HDS/calls" ] && ok "_db_head_of: ...and dolt was not called at all" || bad "_db_head_of called dolt although it had no file for the error: $(cat "$HDS/calls")"
unset -f mktemp
DOLT="$HD_SAVE_DOLT"; HOST="$HD_SAVE_HOST"; HEAD_READ_TIMEOUT="$HD_SAVE_TMO"; HEAD_VAL=""; HEAD_WHY=""
if [ "$HD_SAVE_PORT" = "__unset__" ]; then unset PORT; else PORT="$HD_SAVE_PORT"; fi

# the same, end to end: the whole script against a throwaway city (like the cases above), two dbs, a head per db
echo "── e2e: the head in the published fingerprint, the WARN line and the alert (ga-ke5w2ie.22) ──"
e2eh_field() { # <latest.json> <db> <key> → that key of the db's entry; "<ausente>" = no such key; "<ilegivel>" = no file / not json
  python3 -I -c 'import json,sys
try:
    print(json.load(open(sys.argv[1]))["databases"][sys.argv[2]].get(sys.argv[3], "<ausente>"))
except Exception:
    print("<ilegivel>")' "$1" "$2" "$3" 2>/dev/null
}
e2eh_case() { # <name> <head mode: ok|abort> <dbs> <sync mode: ok|boom> [<the one db whose head read goes wrong>]
  local name="$1" hmode="$2" dbs="$3" smode="$4" bad_db="${5-}" E d
  E="$E2E_ROOT/$name"; E2E_DIR="$E"; E2E_LOG="$E/city/.gc/logs/dolt-s3-backup.log"
  if ! grep -qF 'CITY="${DOLT_S3_BACKUP_CITY:-' "$SCRIPT" || ! grep -qF 'NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-' "$SCRIPT"; then
    mkdir -p "$E"; E2E_LOG="$E/never-ran.log"; E2E_RC=99
    bad "e2eh $name: the script under test has no DOLT_S3_BACKUP_CITY/NOTIFY override — running it would touch the REAL city; NOT run"
    return 0
  fi
  mkdir -p "$E/state" "$E/tmp" "$E/home" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" "$E/bucket"
  for d in $dbs; do mkdir -p "$E/city/.beads/dolt/$d"; echo live > "$E/city/.beads/dolt/$d/blob"; done
  e2e_write_stubs "$E/bin"
  printf 'listener:\n  port: 43210\ndata_dir: "%s"\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  env -i HOME="$E/home" TMPDIR="$E/tmp" PATH="$E/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOLT_S3_BACKUP_CITY="$E/city" DOLT_S3_BACKUP_NOTIFY="$E/bin/notify" BACKUP_FAIL_FAKE_MAIL="$E/bin/fake_mail" \
    RESEED_AFTER_UPLOAD=0 FB="$E/bucket" CALLS="$E/aws.calls" DOLT_BACKUP_EPHEMERAL_DBS="" \
    E2E_STAGING="$E/city/.dolt-backup/${dbs%% *}" E2E_STATE="$E/state" E2E_CALLS="$E/dolt.calls" \
    E2E_NOTIFY_CALLS="$E/notify.calls" E2E_SYNC_MODE="$smode" E2E_DBS="$dbs" E2E_HEAD_MODE="$hmode" E2E_HEAD_BAD_DB="$bad_db" \
    timeout 120 /bin/bash "$SCRIPT" > "$E/run.out" 2>&1
  E2E_RC=$?
  : >> "$E/notify.calls"; : >> "$E/aws.calls"; : >> "$E/dolt.calls"
}

# H1: both heads read fine → both recorded in the fingerprint and in the log, nothing to warn about
e2eh_case head-ok ok "hq other" ok
EH_LATEST="$E2E_DIR/bucket/_meta/latest.json"
if [ "$E2E_RC" -eq 0 ] && [ "$(e2eh_field "$EH_LATEST" hq head)" = "$HD_REAL" ] && [ "$(e2eh_field "$EH_LATEST" other head)" = "$HD_REAL" ] \
   && grep -qF "hq: OK (issues=5 head=$HD_REAL " "$E2E_LOG" && grep -qF "other: OK (issues=5 head=$HD_REAL " "$E2E_LOG" \
   && ! grep -qF 'WARN head' "$E2E_LOG" && [ ! -s "$E2E_DIR/notify.calls" ]; then
  ok "e2e H1: both heads read → each db's own head is in _meta/latest.json and in the log, no WARN, no alert"
else bad "e2e H1: (rc=$E2E_RC) hq=$(e2eh_field "$EH_LATEST" hq head) other=$(e2eh_field "$EH_LATEST" other head): $(tail -4 "$E2E_LOG" | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# H2: the SECOND db's head read is aborted by the server (the WA's Error 1105) → its backup still goes through, its entry
# goes out with NO head (not the first db's), the reason is in the log, and ONE alert names exactly that db
e2eh_case head-abort abort "hq other" ok other
EH_LATEST="$E2E_DIR/bucket/_meta/latest.json"
if [ "$E2E_RC" -eq 0 ] && grep -qF 'other: WARN head NÃO gravado — falhou: ' "$E2E_LOG" && grep -qF 'Error 1105' "$E2E_LOG" \
   && grep -qF 'other: OK (issues=5 head=? ' "$E2E_LOG" && grep -qF "hq: OK (issues=5 head=$HD_REAL " "$E2E_LOG"; then
  ok "e2e H2: the aborted head read is logged with its reason, and the backup of that db still goes through"
else bad "e2e H2: (rc=$E2E_RC): $(grep -E 'hq|other' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi
if [ "$(e2eh_field "$EH_LATEST" hq head)" = "$HD_REAL" ] && [ "$(e2eh_field "$EH_LATEST" other head)" = "" ] \
   && [ "$(e2eh_field "$EH_LATEST" other status)" = "<ausente>" ]; then
  ok "e2e H2: the fingerprint keeps hq's head, gives 'other' an EMPTY head (not hq's) and does not mark it failed — its backup is fine"
else bad "e2e H2: hq head='$(e2eh_field "$EH_LATEST" hq head)' other head='$(e2eh_field "$EH_LATEST" other head)' other status='$(e2eh_field "$EH_LATEST" other status)'"; fi
if [ "$(grep -c '' "$E2E_DIR/notify.calls")" = 1 ] && [ "$(grep -c 'o head não foi lido' "$E2E_DIR/notify.calls")" = 1 ] \
   && grep -qF 'backup de other subiu' "$E2E_DIR/notify.calls" && ! grep 'o head não foi lido' "$E2E_DIR/notify.calls" | grep -qF 'hq'; then
  ok "e2e H2: ONE alert in the whole night — the head's, naming 'other' and not hq, saying the backup went up but the head was not read"
else bad "e2e H2: wrong alerts: $(cat "$E2E_DIR/notify.calls")"; fi

# H3: a db whose head cannot be read AND whose sync fails outright is already in the FAILED alert — no second alert about its head
e2eh_case head-abort-sync-boom abort hq boom
if grep -qF 'hq: DOLT_BACKUP sync FAILED' "$E2E_LOG" && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" \
   && ! grep -qF 'o head não foi lido' "$E2E_DIR/notify.calls" && grep -qF 'hq: WARN head NÃO gravado — falhou: ' "$E2E_LOG"; then
  ok "e2e H3: a db that FAILED outright is alerted once, as failed; its unreadable head stays in the log and gets no alert of its own"
else bad "e2e H3: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -5 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── ga-qcrpxj: a manifest-less residue must not refuse, by its own weight, the sync that deletes it ──
# MEASURED 2026-09-29 04:00:52 (hq): "sync preflight REFUSED — livre=9600MB precisa=13572MB
# (vivo=9048MB, margem=150%)" with 6,384,952 KB of manifest-less residue in .dolt-backup/hq. The
# reinit that deletes that residue runs AFTER the gate, so the residue refused the sync meant to
# get rid of it — three nights running. Without it ~16GB would have been free (>= 13.6GB).
echo "── _staging_residue_kb() / _sync_disk_preflight_credit() / _residue_reinit_would_unblock() (ga-qcrpxj) ──"
unset -f du df 2>/dev/null
for _rq_f in _staging_residue_kb _sync_disk_preflight_credit _residue_reinit_would_unblock; do
  type "$_rq_f" >/dev/null 2>&1 && ok "$_rq_f defined by lib-mode source" \
    || bad "$_rq_f NOT defined — the residue-aware disk preflight is missing"
done

RQ_ROOT="$(mktemp -d)"; RQ_OUTSIDE="$(mktemp -d)"; RQ_LOG="$(mktemp)"; RQ_CITY="$(mktemp -d)"
mkdir -p "$RQ_CITY/.beads/dolt/hq"
rq_mk() { # <dir> — two table files and NO manifest, mtimes pinned far outside the quiet window
  mkdir -p "$1"; head -c 4096 /dev/zero > "$1/aaa.darc"; head -c 8192 /dev/zero > "$1/bbb.darc"
  touch -t 202601010000 "$1/aaa.darc" "$1/bbb.darc"; touch -t 202601010000 "$1"
}
rq_kb() { # <dest> [<backup_root>] — sets RQ_KB (what it printed) and RQ_RC
  RQ_KB="$(BACKUP_ROOT="${2-$RQ_ROOT}" LOG="$RQ_LOG" _staging_residue_kb "$1" 2>/dev/null)"; RQ_RC=$?
}
rq_none() { # <label> — the last rq_kb must have said "no": rc EXACTLY 1 (not 127: a missing function is not a 'no') and nothing printed
  if [ "$RQ_RC" -eq 1 ] && [ -z "$RQ_KB" ]; then ok "$1"; else bad "$1 (rc=$RQ_RC printed='$RQ_KB')"; fi
}

rq_mk "$RQ_ROOT/res"; rq_kb "$RQ_ROOT/res"
case "$RQ_KB" in ''|*[!0-9]*|0) bad "a quiet manifest-less residue: expected a positive KB, rc=$RQ_RC printed='$RQ_KB'" ;;
  *) [ "$RQ_RC" -eq 0 ] && ok "a quiet, readable, manifest-less residue → its size in KB ($RQ_KB), rc 0" || bad "residue sized ($RQ_KB) but rc=$RQ_RC" ;;
esac

rq_mk "$RQ_ROOT/withman"; printf 'm' > "$RQ_ROOT/withman/manifest"; touch -t 202601010000 "$RQ_ROOT/withman/manifest" "$RQ_ROOT/withman"
rq_kb "$RQ_ROOT/withman"; rq_none "a staging WITH a manifest is never residue — nothing to count, nothing to delete"

if [ "$(id -u)" != 0 ]; then
  rq_mk "$RQ_ROOT/unread"; printf 'm' > "$RQ_ROOT/unread/manifest"; chmod 000 "$RQ_ROOT/unread/manifest"
  rq_kb "$RQ_ROOT/unread"; rq_none "a manifest that exists but cannot be read is not 'absent' — inert (third state)"
  chmod 600 "$RQ_ROOT/unread/manifest"
else
  ok "(skipped: unreadable-manifest case needs a non-root user)"
fi

rq_mk "$RQ_ROOT/recent"; printf 'x' > "$RQ_ROOT/recent/ccc.darc"
rq_kb "$RQ_ROOT/recent"; rq_none "something written within the quiet window (a live writer's first sync has no manifest yet) → inert"

mkdir -p "$RQ_ROOT/empty"; rq_kb "$RQ_ROOT/empty"; rq_none "an empty staging dir has nothing to free → inert"
rq_kb "$RQ_ROOT/never-created"; rq_none "no staging dir at all → inert"
ln -s "$RQ_ROOT/res" "$RQ_ROOT/link"; rq_kb "$RQ_ROOT/link"; rq_none "a symlink is not a residue dir (its target may live anywhere) → inert"
rq_mk "$RQ_OUTSIDE/res"; rq_kb "$RQ_OUTSIDE/res"; rq_none "a residue-shaped dir OUTSIDE \$BACKUP_ROOT is never touched"
rq_kb "$RQ_OUTSIDE/res" ""; rq_none "an EMPTY \$BACKUP_ROOT must not turn the prefix glob into 'every path' → inert"
rq_kb "$RQ_ROOT/res/../res"; rq_none "a path with '..' is refused even though it resolves under \$BACKUP_ROOT"
du() { return 1; }
rq_kb "$RQ_ROOT/res"; rq_none "a size that cannot be read → inert (no credit, so no delete on a guess)"
du() { printf '0\t%s\n' "$2"; }
rq_kb "$RQ_ROOT/res"; rq_none "a size of 0 → inert (nothing to gain by deleting it)"
unset -f du

# the credit math, with the 2026-09-29 numbers: live 9048MB, free 9600MB, residue 6,384,952 KB
du() { case "$2" in
  "$RQ_CITY/.beads/dolt/hq") printf '9265152\t%s\n' "$2" ;;
  "$RQ_ROOT/res")            printf '6384952\t%s\n' "$2" ;;
  *) command du "$@" ;; esac; }
df() { if [ "$2" = "/System/Volumes/Data" ]; then
  printf 'Filesystem 512-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/x 1 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' "${RQ_FREE_KB-0}"
  else command df "$@"; fi; }
rq_credit() { # <free_kb> <credit> — RQ_RC + a fresh RQ_LOG
  : > "$RQ_LOG"
  RQ_FREE_KB="$1" CITY="$RQ_CITY" LOG="$RQ_LOG" SYNC_DISK_MARGIN_PCT=150 SYNC_DISK_FLOOR_GB=3 \
    _sync_disk_preflight_credit hq "$2"; RQ_RC=$?
}
rq_credit 9830400 0
if [ "$RQ_RC" -eq 1 ] && grep -qF 'hq: sync preflight REFUSED — disco insuficiente (livre=9600MB precisa=13572MB, vivo=9048MB, margem=150%' "$RQ_LOG"; then
  ok "credit 0 on the 09-29 numbers: refuses with the incident's exact line (livre=9600MB precisa=13572MB) — the gate itself is unchanged"
else bad "credit 0 (09-29 numbers) did not reproduce the incident refusal: rc=$RQ_RC log='$(cat "$RQ_LOG")'"; fi
rq_credit 9830400 6384952
if [ "$RQ_RC" -eq 0 ] && grep -qF 'livre=15835MB >= precisa=13572MB' "$RQ_LOG" && grep -qF 'passaria' "$RQ_LOG" \
   && ! grep -qF 'sync preflight OK' "$RQ_LOG" && ! grep -qF 'sync preflight REFUSED' "$RQ_LOG"; then
  ok "credit 6,384,952 KB (the residue) → passes (15835MB >= 13572MB), and says 'passaria' — never the gate's own OK/REFUSED wording"
else bad "the residue credit did not turn the 09-29 refusal into a pass: rc=$RQ_RC log='$(cat "$RQ_LOG")'"; fi
rq_credit 9830400 1048576
if [ "$RQ_RC" -eq 1 ] && grep -qF 'ainda RECUSARIA' "$RQ_LOG" && ! grep -qF 'sync preflight REFUSED' "$RQ_LOG"; then
  ok "a credit that is not enough (1GB) → still refuses, worded as a hypothetical ('ainda RECUSARIA')"
else bad "an insufficient credit did not refuse: rc=$RQ_RC log='$(cat "$RQ_LOG")'"; fi
for _rq_bad in abc "" -5 1e9 "9 9"; do
  rq_credit 9830400 "$_rq_bad"
  if [ "$RQ_RC" -eq 1 ] && grep -qF 'sync preflight REFUSED' "$RQ_LOG"; then
    ok "a credit that is not a plain number ('$_rq_bad') credits NOTHING — same refusal as no credit"
  else bad "credit '$_rq_bad' was not treated as 0: rc=$RQ_RC log='$(cat "$RQ_LOG")'"; fi
done
du() { case "$2" in "$RQ_CITY/.beads/dolt/hq") return 1 ;; *) command du "$@" ;; esac; }
rq_credit 9830400 6384952
[ "$RQ_RC" -eq 1 ] && grep -qF 'could not measure live db size' "$RQ_LOG" \
  && ok "an unreadable LIVE size still refuses even with a credit (fail-closed is not bought back)" \
  || bad "unreadable live size + credit did not refuse: rc=$RQ_RC log='$(cat "$RQ_LOG")'"
du() { case "$2" in
  "$RQ_CITY/.beads/dolt/hq") printf '9265152\t%s\n' "$2" ;;
  "$RQ_ROOT/res")            printf '6384952\t%s\n' "$2" ;;
  *) command du "$@" ;; esac; }

# _residue_reinit_would_unblock: yes only for a residue whose deletion makes the gate pass; a question, never a delete
rq_would() { # <dest> <free_kb>
  : > "$RQ_LOG"
  RQ_FREE_KB="$2" CITY="$RQ_CITY" BACKUP_ROOT="$RQ_ROOT" LOG="$RQ_LOG" SYNC_DISK_MARGIN_PCT=150 SYNC_DISK_FLOOR_GB=3 \
    _residue_reinit_would_unblock hq "$1"; RQ_RC=$?
}
rq_would "$RQ_ROOT/res" 9830400
[ "$RQ_RC" -eq 0 ] && grep -qF 'has NO manifest' "$RQ_LOG" && [ -d "$RQ_ROOT/res" ] && [ -f "$RQ_ROOT/res/aaa.darc" ] \
  && ok "would-unblock: residue + the 09-29 free space → yes, logs why, and deletes NOTHING itself" \
  || bad "would-unblock (yes case) wrong: rc=$RQ_RC log='$(cat "$RQ_LOG")'"
rq_would "$RQ_ROOT/res" 5120000
[ "$RQ_RC" -eq 1 ] && [ -f "$RQ_ROOT/res/aaa.darc" ] \
  && ok "would-unblock: residue too small to make the gate pass (5000MB free) → no" \
  || bad "would-unblock said yes for a residue that would not free enough: rc=$RQ_RC"
rq_would "$RQ_ROOT/withman" 9830400
[ "$RQ_RC" -eq 1 ] && ! grep -qF 'has NO manifest' "$RQ_LOG" \
  && ok "would-unblock: a staging with a manifest → no, and it does not even claim to look at a residue" \
  || bad "would-unblock touched a staging with a manifest: rc=$RQ_RC log='$(cat "$RQ_LOG")'"
unset -f du df

# the real gate must be unchanged when called the old way: re-source in a subshell (earlier blocks unset the real one)
RQ_WRAP_LOG="$(mktemp)"
RQ_WRAP_RC="$( ( export DOLT_S3_BACKUP_LIB=1; . "$SCRIPT" >/dev/null 2>&1
  du() { case "$2" in "$RQ_CITY/.beads/dolt/hq") printf '9265152\t%s\n' "$2" ;; *) command du "$@" ;; esac; }
  df() { if [ "$2" = "/System/Volumes/Data" ]; then
    printf 'Filesystem 512-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/x 1 1 9830400 1%% 1 1 1%% /System/Volumes/Data\n'
    else command df "$@"; fi; }
  CITY="$RQ_CITY" LOG="$RQ_WRAP_LOG" SYNC_DISK_MARGIN_PCT=150 SYNC_DISK_FLOOR_GB=3 _sync_disk_preflight hq; echo $? ) 2>/dev/null | tail -1)"
[ "$RQ_WRAP_RC" = 1 ] && grep -qF 'hq: sync preflight REFUSED — disco insuficiente (livre=9600MB precisa=13572MB, vivo=9048MB, margem=150%, piso=3GB) — não vou escrever até o Dolt morrer' "$RQ_WRAP_LOG" \
  && ok "_sync_disk_preflight (the 1-argument gate every other call site uses) is byte-for-byte what it was: same verdict, same log line" \
  || bad "_sync_disk_preflight changed behaviour: rc=$RQ_WRAP_RC log='$(cat "$RQ_WRAP_LOG")'"
rm -rf "$RQ_ROOT" "$RQ_OUTSIDE" "$RQ_LOG" "$RQ_CITY" "$RQ_WRAP_LOG"

echo "── drift-guard: the first refusal site asks the residue question BEFORE it refuses (ga-qcrpxj) ──"
RQ_FIRST_BLOCK="$(awk '/^for db in \$DBS; do/{l=1} l&&/if ! _sync_disk_preflight "\$db"; then/{f=1} f{print} f&&/if \[ "\$offline_done" -eq 0 \] && ! DOLT_CLI_PASSWORD/{exit}' "$SCRIPT")"
grep -qF '_residue_reinit_would_unblock "$db" "$dest"' <<<"$RQ_FIRST_BLOCK" \
  && grep -qF '_sync_with_stale_manifest_recovery "$db" "$dest"' <<<"$RQ_FIRST_BLOCK" \
  && grep -qF '_mirror_staging_after_disk_refusal "$db" "$dest"' <<<"$RQ_FIRST_BLOCK" \
  && ok "the first site: residue question → reinit+offline recovery; otherwise the ga-btnq6h mirror-and-report refusal, unchanged" \
  || bad "the first refusal site lost the residue branch, the recovery call, or the original mirror-and-report refusal"
RQ_ORD_Q="$(printf '%s\n' "$RQ_FIRST_BLOCK" | grep -nF '_residue_reinit_would_unblock' | head -1 | cut -d: -f1)"
RQ_ORD_M="$(printf '%s\n' "$RQ_FIRST_BLOCK" | grep -nF '_mirror_staging_after_disk_refusal' | head -1 | cut -d: -f1)"
[ -n "$RQ_ORD_Q" ] && [ -n "$RQ_ORD_M" ] && [ "$RQ_ORD_Q" -lt "$RQ_ORD_M" ] \
  && ok "…and the question comes first, so the mirror never runs on a residue the reinit is about to delete" \
  || bad "residue question is not ahead of the mirror (question@${RQ_ORD_Q:-?} mirror@${RQ_ORD_M:-?})"

# ── end-to-end, with the 2026-09-29 numbers: the WHOLE script as a subprocess ───────────────────
# Stubs: dolt (no server sync is ever allowed to succeed; the offline path — `--data-dir <clone>
# backup sync-url` — writes a closed backup), du (hq live = 9048MB, the residue = 6,384,952 KB),
# df (9600MB free while the residue exists; its blocks come back only once it is really gone).
echo "── end-to-end: a manifest-less residue refuses the gate (ga-qcrpxj) — real subprocess, 09-29 numbers ──"
e2e29_write_stubs() { # <bin dir>
  local b="$1"; e2e_write_stubs "$b"
  cat > "$b/du" <<'STUB'
#!/bin/bash
if [ "$1" = "-sk" ]; then
  case "$2" in
    */.beads/dolt/hq) printf '%s\t%s\n' "$E29_LIVE_KB" "$2"; exit 0 ;;
    */.beads/dolt/hq/.dolt/noms/oldgen) [ -n "${E29_OLDGEN_KB:-}" ] && { printf '%s\t%s\n' "$E29_OLDGEN_KB" "$2"; exit 0; } ;;
    */.dolt-backup/hq) if [ -e "$2/residue.bin" ]; then printf '%s\t%s\n' "$E29_RESIDUE_KB" "$2"; exit 0; fi ;;
  esac
fi
exec /usr/bin/du "$@"
STUB
  cat > "$b/df" <<'STUB'
#!/bin/bash
avail="$E29_FREE_KB"
if [ ! -e "$E29_STAGING/residue.bin" ] && [ "${E29_RECLAIM:-yes}" = yes ]; then avail=$((avail + E29_RESIDUE_KB)); fi
[ -e "$E29_STATE/disk_full" ] && avail=1000000     # ga-a0woau: a sync-url that is eating the disk (E29_SYNC_URL_HOG)
printf 'Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/fake 99999999 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' "$avail"
STUB
  cat > "$b/dolt" <<'STUB'
#!/bin/bash
args="$*"; q=""; prev=""
for a in "$@"; do [ "$prev" = "-q" ] && q="$a"; prev="$a"; done
echo "dolt: $args" >> "$E29_CALLS"
case "$args" in
  *"backup sync-url"*)
    [ "${E29_SYNC_URL_FAIL:-0}" = 1 ] && { echo "sync-url exploded (stub)"; exit 1; }
    dest=""; for a in "$@"; do case "$a" in file://*) dest="${a#file://}" ;; esac; done
    # E29_SYNC_URL_STALE=1: a staging that already holds a manifest is the ga-b5h83 stale-manifest case
    [ "${E29_SYNC_URL_STALE:-0}" = 1 ] && [ -e "$dest/manifest" ] && { echo "error: table file not found: $dest/$(printf '%032d' 7)"; exit 1; }
    # ga-a0woau: a sync-url into the SEEDED dest (its manifest names the placeholder root) behaves like the
    # real one measured on Dolt 2.3.1: it keeps every seeded table untouched, adds ONE new table and commits
    # the real root. E29_SYNC_URL_HOG=1 is the failure the watchdog exists for: it starts eating the disk
    # (df drops below the floor) and would keep going. The seed state it saw is logged for the assertions.
    if [ -f "$dest/manifest" ] && [ "$(awk -F: '{print $4}' "$dest/manifest")" = seedseedseedseedseedseedseedseed ]; then
      echo "sync-url-seeded dest=$dest root=seedseedseedseedseedseedseedseed tables=$(awk -F: '{print (NF-5)/2}' "$dest/manifest")" >> "$E29_CALLS"
      if [ "${E29_SYNC_URL_HOG:-0}" = 1 ]; then : > "$E29_STATE/disk_full"; exec /bin/sleep 37; fi
      newtid="$(printf '%032d' 50)"
      printf '%s' "$(awk -F: -v OFS=: -v r=0bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb -v t="$newtid" '{ $4 = r; print $0 OFS t OFS 3 }' "$dest/manifest")" > "$dest/manifest.tmp" \
        && mv "$dest/manifest.tmp" "$dest/manifest" && printf 'newtable' > "$dest/$newtid.darc"
      exit 0
    fi
    mkdir -p "$dest" && cp -R "$E29_STATE/fresh_backup/." "$dest/"; exit 0 ;;
  *"SELECT @@port"*)
    # ga-a0woau: E29_BREAK_CLONE=1 — the snapshot the lib just cloned loses an oldgen table the manifest names,
    # i.e. the seed that the disk gate counted on cannot be built any more by the time the sync needs it.
    if [ "${E29_BREAK_CLONE:-0}" = 1 ]; then
      dd=""; prev=""; for a in "$@"; do [ "$prev" = "--data-dir" ] && dd="$a"; prev="$a"; done
      rm -f "$dd/.dolt/noms/oldgen/$(printf '%032d' 2).darc"
    fi
    printf '@@port\n43999\n'; exit 0 ;;
esac
case "$q" in
  "SHOW DATABASES") printf 'Database\nhq\ninformation_schema\n' ;;
  "SELECT 1") echo 1 ;;
  # same as e2e_write_stubs' stub: real `backup add file://<dir>` creates <dir> (ga-94vxdw)
  *"CALL DOLT_BACKUP('add'"*) d="$(printf '%s' "$q" | sed -n "s#.*'file://\([^']*\)'.*#\1#p")"; [ -n "$d" ] && mkdir -p "$d" ;;
  # ga-ke5w2ie.22: the nightly reads a db's head from dolt_branches. Shape MEASURED on a real Dolt 2.3.1 sql-server: header
  # `hash`, then the 32-char commit hash; a failing query is rc 1 with the error on stderr and NOTHING on stdout (the other
  # answers — the header alone, a row that is no hash — are the stub of the _db_head_of unit tests). E2E_HEAD_MODE (ok|abort)
  # applies to E2E_HEAD_BAD_DB, or to every db when that is unset.
  *"dolt_branches"*)
    hmode=ok
    if [ -z "${E2E_HEAD_BAD_DB:-}" ] || [[ "$q" == *"\`${E2E_HEAD_BAD_DB}\`"* ]]; then hmode="${E2E_HEAD_MODE:-ok}"; fi
    case "$hmode" in
      abort) echo "error on line 1 for query $q: Error 1105 (HY000): row read wait bigger than connection timeout" >&2; exit 1 ;;
      *)     printf 'hash\n%s\n' 'i6l17urfd2rqe0gabia8c43hjooi0do0' ;;
    esac ;;
  *"SELECT COUNT(*)"*) printf 'COUNT(*)\n5\n' ;;
  *"CALL DOLT_BACKUP('sync'"*) echo "error opening table file: table file not found: /fake"; exit 1 ;;
esac
exit 0
STUB
  chmod +x "$b"/*
}

# e2e29_case <name> <staging: residue|residue-recent|with-manifest> <free_kb> <reclaim: yes|no>
e2e29_case() {
  local name="$1" kind="$2" free_kb="$3" reclaim="$4" E i st
  E="$E2E_ROOT/$name"; E2E_DIR="$E"
  if ! grep -qF 'CITY="${DOLT_S3_BACKUP_CITY:-' "$SCRIPT" || ! grep -qF 'NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-' "$SCRIPT"; then
    mkdir -p "$E"; E2E_LOG="$E/never-ran.log"; E2E_RC=99
    bad "e2e29 $name: the script under test has no DOLT_S3_BACKUP_CITY/NOTIFY override — running it would touch the REAL city; NOT run"
    return 0
  fi
  mkdir -p "$E/state" "$E/tmp" "$E/home" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" "$E/city/.beads/dolt/hq" "$E/bucket"
  e2e29_write_stubs "$E/bin"
  printf 'listener:\n  port: 43210\ndata_dir: "%s"\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  echo live > "$E/city/.beads/dolt/hq/blob"
  st="$E/city/.dolt-backup/hq"; mkdir -p "$st"
  for i in 1 2 3; do printf 'partial%s' "$i" > "$st/$(e2e_tid "$i").darc"; done
  printf 'x' > "$st/residue.bin"
  [ "$kind" = with-manifest ] && e2e_mkmanifest "$st/manifest" 3
  touch -t 202609281800 "$st"/* "$st"                                  # 28/09 18:00 — the failed server retry, ~10h old
  [ "$kind" = residue-recent ] && printf 'still-writing' > "$st/$(e2e_tid 3).darc"
  e2e_mkbackup "$E/bucket/hq" 2                                        # S3: the older closed copy
  e2e_mkbackup "$E/state/fresh_backup" 4                               # what the offline sync-url writes
  E2E_LOG="$E/city/.gc/logs/dolt-s3-backup.log"
  env -i HOME="$E/home" TMPDIR="$E/tmp" PATH="$E/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOLT_S3_BACKUP_CITY="$E/city" DOLT_S3_BACKUP_NOTIFY="$E/bin/notify" BACKUP_FAIL_FAKE_MAIL="$E/bin/fake_mail" \
    RESEED_AFTER_UPLOAD=0 FB="$E/bucket" CALLS="$E/aws.calls" OFFLINE_SYNC_TMP_ROOT="$E/tmp" \
    DOLT_BACKUP_EPHEMERAL_DBS="" \
    E2E_NOTIFY_CALLS="$E/notify.calls" E2E_CALLS="$E/gc.calls" \
    E29_LIVE_KB=9265152 E29_RESIDUE_KB=6384952 E29_FREE_KB="$free_kb" E29_RECLAIM="$reclaim" \
    E29_STAGING="$st" E29_STATE="$E/state" E29_CALLS="$E/dolt.calls" \
    timeout 120 /bin/bash "$SCRIPT" > "$E/run.out" 2>&1
  E2E_RC=$?
  : >> "$E/notify.calls"; : >> "$E/aws.calls"; : >> "$E/dolt.calls"
}
e29_count() { grep -c -- "$1" "$2" 2>/dev/null || true; }             # 0 on no match (grep -c exits 1 there)

# ── R1: THE night — 9600MB free, 6.4GB of residue, no manifest. The old script refused it and stopped. ──
e2e29_case r1-residue-refused residue 9830400 yes
R1L="$E2E_LOG"; R1D="$E2E_DIR"
if [ "$(e29_count 'hq: sync preflight REFUSED — disco insuficiente (livre=9600MB precisa=13572MB, vivo=9048MB' "$R1L")" = 1 ]; then
  ok "e2e R1: the harness reproduces the 04:00:52 refusal (livre=9600MB precisa=13572MB, vivo=9048MB)"
else bad "e2e R1: harness did not reproduce the incident refusal: $(grep 'hq:' "$R1L" | head -3 | tr '\n' '|')"; fi
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: OK (issues=5' "$R1L" && grep -qF 'offline-sync fallback OK' "$R1L"; then
  ok "e2e R1: the night now SUCCEEDS — residue deleted, offline sync done, hq: OK (the bug: refused for the residue's own weight)"
else bad "e2e R1: hq was not backed up (rc=$E2E_RC): $(grep 'hq' "$R1L" | tail -6 | tr '\n' '|')"; fi
grep -qF 'sync preflight com crédito de 6235MB do resíduo sem manifesto passaria (livre=15835MB' "$R1L" \
  && ok "e2e R1: the log shows the question and its numbers (credit 6235MB → 15835MB >= 13572MB) before anything was deleted" \
  || bad "e2e R1: no 'passaria' line with the credit numbers: $(grep 'hq:' "$R1L" | head -4 | tr '\n' '|')"
grep -qF 'manifest-less staging residue refused the disk gate — auto-reinit' "$R1L" \
  && ok "e2e R1: the reinit says WHY (not the 'stale-manifest detected' line — no such error happened)" \
  || bad "e2e R1: the reinit line does not give the real reason"
[ "$(e29_count 'hq: sync preflight OK (livre=15835MB' "$R1L")" = 1 ] \
  && ok "e2e R1: the REAL gate ran after the delete and measured the real disk (livre=15835MB), not the hypothesis" \
  || bad "e2e R1: no real post-delete gate line (livre=15835MB): $(grep 'preflight' "$R1L" | tr '\n' '|')"
[ ! -e "$R1D/city/.dolt-backup/hq/residue.bin" ] && e2e_same "$R1D/state/fresh_backup/manifest" "$R1D/city/.dolt-backup/hq/manifest" \
  && ok "e2e R1: the residue is gone and the staging is now the fresh, closed backup (manifest present)" \
  || bad "e2e R1: staging still holds the residue or has no fresh manifest"
e2e_same "$R1D/bucket/hq/manifest" "$R1D/city/.dolt-backup/hq/manifest" \
  && ok "e2e R1: S3 advanced to the fresh manifest (the 3-night-old off-site gap is closed)" \
  || bad "e2e R1: S3 manifest did not advance"
[ "$(e29_count "DOLT_BACKUP('sync'" "$R1D/dolt.calls")" = 0 ] && [ "$(e29_count 'backup sync-url' "$R1D/dolt.calls")" = 1 ] \
  && ok "e2e R1: the server was never asked to sync (ga-cnrr3a's ~6GB write is not repeated) — one offline sync-url" \
  || bad "e2e R1: wrong dolt calls: $(grep -E "sync" "$R1D/dolt.calls" | tr '\n' '|')"
[ ! -s "$R1D/notify.calls" ] && ok "e2e R1: no alert — the night is healthy" || bad "e2e R1: an alert fired: $(cat "$R1D/notify.calls")"

# ── R2: same numbers, but the staging HAS a manifest — never treated as residue, refused as before ──
e2e29_case r2-with-manifest with-manifest 9830400 yes
if [ "$E2E_RC" -eq 0 ] && [ -e "$E2E_DIR/city/.dolt-backup/hq/residue.bin" ] && ! grep -qF 'auto-reinit' "$E2E_LOG" \
   && [ "$(e29_count 'hq: sync preflight REFUSED' "$E2E_LOG")" = 1 ] && grep -q 'hq(disco' "$E2E_DIR/notify.calls" \
   && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ]; then
  ok "e2e R2: a staging WITH a manifest is left alone — refused and reported exactly as before (ga-btnq6h), nothing deleted"
else bad "e2e R2: a staging with a manifest was touched or not reported (rc=$E2E_RC): $(grep 'hq:' "$E2E_LOG" | tail -4 | tr '\n' '|')"; fi

# ── R3: a residue written to a minute ago may have a live writer — inert ──
e2e29_case r3-recent-writes residue-recent 9830400 yes
if [ "$E2E_RC" -eq 0 ] && [ -e "$E2E_DIR/city/.dolt-backup/hq/residue.bin" ] && ! grep -qF 'auto-reinit' "$E2E_LOG" \
   && ! grep -qF 'has NO manifest' "$E2E_LOG" && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] \
   && grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls"; then
  ok "e2e R3: a residue with a recent write is NOT deleted (a live writer may own it); the night stays refused and the alert says disco+s3"
else bad "e2e R3: a recently written residue was deleted or the refusal went unreported (rc=$E2E_RC): $(grep 'hq:' "$E2E_LOG" | tail -4 | tr '\n' '|')"; fi

# ── R4: a residue that would NOT free enough (5000MB free + 6235MB < 13572MB) — no delete for nothing ──
e2e29_case r4-too-small residue 5120000 yes
if [ "$E2E_RC" -eq 0 ] && [ -e "$E2E_DIR/city/.dolt-backup/hq/residue.bin" ] && ! grep -qF 'auto-reinit' "$E2E_LOG" \
   && grep -qF 'ainda RECUSARIA' "$E2E_LOG" && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] \
   && grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls"; then
  ok "e2e R4: deleting the residue would not make the sync fit → it is KEPT ('ainda RECUSARIA' logged), refusal and alert as before"
else bad "e2e R4: expected residue KEPT + no reinit + 'ainda RECUSARIA' logged + alert disco+s3 (rc=$E2E_RC, residue kept=$([ -e "$E2E_DIR/city/.dolt-backup/hq/residue.bin" ] && echo yes || echo NO)): $(grep 'hq:' "$E2E_LOG" | tail -4 | tr '\n' '|')"; fi

# ── R5: the hypothesis says yes, but the OS does not give the space back (a snapshot pins it). The real gate must refuse. ──
e2e29_case r5-no-reclaim residue 9830400 no
if [ "$E2E_RC" -eq 0 ] && [ "$(e29_count 'hq: sync preflight REFUSED' "$E2E_LOG")" = 2 ] \
   && grep -qF 'disk preflight refused after stale-manifest reinit' "$E2E_LOG" \
   && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] && [ "$(e29_count "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" = 0 ] \
   && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" && ! grep -qF 'hq: OK' "$E2E_LOG"; then
  ok "e2e R5: the credit is a hypothesis, not trusted — the post-delete gate re-measured (still 9600MB), REFUSED, and NOTHING was written; alert hq(sync)"
else bad "e2e R5: the sync ran (or was hidden) although the disk never freed (rc=$E2E_RC): $(grep 'hq:' "$E2E_LOG" | tail -5 | tr '\n' '|')"; fi

# ═══ ga-gqllbc: EPHEMERAL STAGING (hq) — the staging is built, proven in S3, then released ═══════
# MEASURED 2026-10-01: .dolt-backup/hq = 9.5GB, free 7.4GB, the nightly's gate wanted 14.4GB and
# refused on 09-22..25 and 09-28..10-01 — for the space the staging itself held. Real subprocess,
# stubbed dolt/df/aws/ps, the real city and the real process list NEVER touched.
echo "── end-to-end: ephemeral staging (ga-gqllbc) — real subprocess, stubbed dolt/df/aws/ps ──"
# e2eE_case <name> <staging: none|closed|residue|empty|recent> <free_kb>
#   (knobs: E2EE_PS_OUT, E2EE_SYNC_FAIL, E2EE_AWS_NOOP, E2EE_EPH_DBS,
#    E2EE_FP — the JSON body of S3's _meta/latest.json before the night (ga-94vxdw), E2EE_S3_BROKEN=1 — S3's hq manifest is gone)
#   empty  = an EMPTY dir, the leftover the old nightly's `backup add` made every night (ga-94vxdw)
#   recent = a manifest-less staging written to just now (a writer may still be there: never treated as residue)
e2eE_case() {
  local name="$1" kind="$2" free_kb="$3" E i st
  E="$E2E_ROOT/$name"; E2E_DIR="$E"
  if ! grep -qF 'CITY="${DOLT_S3_BACKUP_CITY:-' "$SCRIPT" || ! grep -qF 'NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-' "$SCRIPT"; then
    mkdir -p "$E"; E2E_LOG="$E/never-ran.log"; E2E_RC=99
    bad "e2eE $name: the script under test has no DOLT_S3_BACKUP_CITY/NOTIFY override — running it would touch the REAL city; NOT run"
    return 0
  fi
  mkdir -p "$E/state" "$E/tmp" "$E/home" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" "$E/city/.beads/dolt/hq" "$E/bucket"
  e2e29_write_stubs "$E/bin"
  printf '#!/bin/bash\nprintf "%%s\\n" "${E2EE_PS_OUT-bash /x/scripts/dolt-s3-backup.sh}"\n' > "$E/bin/ps"; chmod +x "$E/bin/ps"
  printf 'listener:\n  port: 43210\ndata_dir: "%s"\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  echo live > "$E/city/.beads/dolt/hq/blob"
  # ga-a0woau: E2EE_OLDGEN=<n> gives the live hq an oldgen of n tables whose manifest has a ZERO root, like
  # the real one (the placeholder root exists because of exactly that); the stub du reports E2EE_OLDGEN_KB for it.
  if [ "${E2EE_OLDGEN:-0}" -gt 0 ]; then
    local og="$E/city/.beads/dolt/hq/.dolt/noms/oldgen" gi
    mkdir -p "$og"; for gi in $(seq 1 "$E2EE_OLDGEN"); do printf 'oldgen-table%s' "$gi" > "$og/$(e2e_tid "$gi").darc"; done
    e2e_mkmanifest "$og/manifest" "$E2EE_OLDGEN"
    printf '%s' "$(awk -F: -v OFS=: -v r=00000000000000000000000000000000 '{ $4 = r; print }' "$og/manifest")" > "$og/manifest.tmp" && mv "$og/manifest.tmp" "$og/manifest"
    [ "${E2EE_OLDGEN_BREAK:-0}" = 1 ] && rm -f "$og/$(e2e_tid 2).darc"     # the manifest names a table the oldgen no longer has
  fi
  st="$E/city/.dolt-backup/hq"; mkdir -p "$E/city/.dolt-backup"
  case "$kind" in
    closed)  e2e_mkbackup "$st" 3 ;;                                    # a valid staging from an earlier night
    residue) mkdir -p "$st"; for i in 1 2; do printf 'partial%s' "$i" > "$st/$(e2e_tid "$i").darc"; done
             touch -t 202609281800 "$st"/* "$st" ;;                     # manifest-less, quiet for 30+ min
    empty)   mkdir -p "$st" ;;
    recent)  mkdir -p "$st"; printf 'partial1' > "$st/$(e2e_tid 1).darc" ;;
  esac
  e2e_mkbackup "$E/bucket/hq" 2                                          # S3: the older closed copy
  [ "${E2EE_S3_BROKEN:-0}" = 1 ] && rm -f "$E/bucket/hq/manifest"
  if [ -n "${E2EE_FP:-}" ]; then mkdir -p "$E/bucket/_meta"; printf '%s' "$E2EE_FP" > "$E/bucket/_meta/latest.json"; fi
  e2e_mkbackup "$E/state/fresh_backup" 4                                 # what the offline sync-url writes
  E2E_LOG="$E/city/.gc/logs/dolt-s3-backup.log"
  env -i HOME="$E/home" TMPDIR="$E/tmp" PATH="$E/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOLT_S3_BACKUP_CITY="$E/city" DOLT_S3_BACKUP_NOTIFY="$E/bin/notify" BACKUP_FAIL_FAKE_MAIL="$E/bin/fake_mail" \
    RESEED_AFTER_UPLOAD=0 FB="$E/bucket" CALLS="$E/aws.calls" OFFLINE_SYNC_TMP_ROOT="$E/tmp" \
    DOLT_BACKUP_EPHEMERAL_DBS="${E2EE_EPH_DBS-hq}" E2EE_PS_OUT="${E2EE_PS_OUT-bash /x/scripts/dolt-s3-backup.sh}" \
    E2E_AWS_NOOP="${E2EE_AWS_NOOP:-0}" E29_SYNC_URL_FAIL="${E2EE_SYNC_FAIL:-0}" E29_SYNC_URL_STALE="${E2EE_SYNC_STALE:-0}" \
    SYNC_SEED_OLDGEN="${E2EE_SEED_SWITCH:-1}" E29_BREAK_CLONE="${E2EE_BREAK_CLONE:-0}" \
    E2E_NOTIFY_CALLS="$E/notify.calls" E2E_CALLS="$E/gc.calls" \
    E29_LIVE_KB="${E2EE_LIVE_KB:-9265152}" E29_OLDGEN_KB="${E2EE_OLDGEN_KB:-}" E29_SYNC_URL_HOG="${E2EE_SYNC_HOG:-0}" \
    E29_RESIDUE_KB=6384952 E29_FREE_KB="$free_kb" E29_RECLAIM=no \
    E29_STAGING="$st" E29_STATE="$E/state" E29_CALLS="$E/dolt.calls" \
    timeout 120 /bin/bash "$SCRIPT" > "$E/run.out" 2>&1
  E2E_RC=$?
  : >> "$E/notify.calls"; : >> "$E/aws.calls"; : >> "$E/dolt.calls"
}
e2eE_s3_closed_fresh() { # S3 holds the fresh 4-table backup, manifest included
  local i; e2e_same "$E2E_DIR/bucket/hq/manifest" "$E2E_DIR/state/fresh_backup/manifest" || return 1
  for i in 1 2 3 4; do [ -f "$E2E_DIR/bucket/hq/$(e2e_tid "$i").darc" ] || return 1; done
}

# ── EA: the steady state — NO staging, enough room → built offline, uploaded, proven, RELEASED ──
e2eE_case ea-steady none 20971520
if [ "$E2E_RC" -eq 0 ] && grep -qF 'ephemeral staging mode: on(hq)' "$E2E_LOG" && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && e2eE_s3_closed_fresh; then
  ok "e2e EA: no staging + room → the night SUCCEEDS from scratch and S3 holds the fresh closed backup"
else bad "e2e EA: steady-state night failed (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi
[ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && grep -qF 'ephemeral staging: released' "$E2E_LOG" \
  && ok "e2e EA: …and the local staging is GONE afterwards (that is the whole point: +9.5GB for the rest of the day)" \
  || bad "e2e EA: the staging is still there: $(ls "$E2E_DIR/city/.dolt-backup" 2>&1 | tr '\n' ' ')"
[ "$(e29_count "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" = 0 ] && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 1 ] \
  && ok "e2e EA: the SERVER was never asked to sync (an emptied staging + the server's cached view is the ga-yct7r1 failure) — one offline sync-url" \
  || bad "e2e EA: wrong dolt calls: $(grep -E 'sync' "$E2E_DIR/dolt.calls" | tr '\n' '|')"
[ ! -s "$E2E_DIR/notify.calls" ] && ok "e2e EA: silent on success (no alert)" || bad "e2e EA: an alert fired: $(cat "$E2E_DIR/notify.calls")"
[ ! -e "$E2E_DIR/city/.gc/logs/.dolt-eph-unreleased/hq" ] && ok "e2e EA: the not-released streak is clear" || bad "e2e EA: a streak file exists after a release"
grep -q -- '--delete' "$E2E_DIR/aws.calls" && grep -c -- '--delete' "$E2E_DIR/aws.calls" | grep -qx 1 \
  && ok "e2e EA: exactly one aws call used --delete — the nightly's own sync; the release proof added none" \
  || bad "e2e EA: --delete count is not 1: $(grep -c -- '--delete' "$E2E_DIR/aws.calls")"

# ── EB: first night after the change — a VALID staging exists and room is enough → incremental, then released ──
e2eE_case eb-first-night closed 20971520
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && e2eE_s3_closed_fresh && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ]; then
  ok "e2e EB: an existing valid staging is synced into, uploaded, proven and released"
else bad "e2e EB: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi

# ── EC: the measured refusal (7.4GB free < 14.4GB) with the staging present → S3 proven → staging RELEASED anyway ──
e2eE_case ec-refused-releases closed 7577600
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: sync preflight REFUSED' "$E2E_LOG" && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] \
   && grep -qF 'ephemeral staging: released' "$E2E_LOG" && grep -q 'hq(disco)' "$E2E_DIR/notify.calls"; then
  ok "e2e EC: refused for disk, S3 proven restorable → the staging is released ANYWAY (tonight's backup still failed and says so: hq(disco))"
else bad "e2e EC: (rc=$E2E_RC, staging kept=$([ -e "$E2E_DIR/city/.dolt-backup/hq" ] && echo yes || echo no)): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi
[ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] && [ "$(e29_count "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" = 0 ] \
  && ok "e2e EC: nothing was synced while the disk gate refused" || bad "e2e EC: a sync ran under a refusing gate"

# ── ED: refused, and there is NO staging (second night at low disk) → nothing to release, S3's own state reported ──
e2eE_case ed-refused-nothing-to-release none 7577600
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: sync preflight REFUSED' "$E2E_LOG" && grep -q 'hq(disco)' "$E2E_DIR/notify.calls" \
   && grep -qF 'no local staging' "$E2E_LOG" && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ]; then
  ok "e2e ED: refused with no staging → S3's own closure is read and the alert stays hq(disco); nothing to delete, nothing created"
else bad "e2e ED: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -5 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ═══ ga-94vxdw: a night refused for disk, with the ephemeral staging ABSENT BY DESIGN ═══════════════
# MEASURED 2026-10-02 04:01 (dolt-s3-backup.log): the staging of hq had been released on purpose at 23:38 (S3 proven,
# 252/252 tables). The nightly refused hq for disk and then logged "local closure: no manifest in .dolt-backup/hq —
# NOT proven" and "S3 copy of hq is NOT proven restorable/identical" — about a directory that did not exist when the
# night began: the loop's `DOLT_BACKUP('add', …, 'file://<dest>')` had just created it, EMPTY (real Dolt creates the dir
# on `backup add`, even for an already-registered name — the stub above now does the same). "No staging, by design"
# was read as "S3 not proven": the three states (staging there / staging absent by design / could not tell) collapsed.
# The stub used to do nothing on `add`, which is why ED above passed while production did the opposite.
H_FP_OK='{"run_utc":"2026-10-01T23:50:00Z","databases":{"hq":{"status":"ok","run_utc":"2026-10-01T23:38:00Z"}}}'

# ── EL1: the incident — refused, NO staging, S3 healthy. Nothing may be created, and the log says what is true ──
E2EE_FP="$H_FP_OK" e2eE_case el1-by-design none 7577600
[ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] \
  && ok "e2e EL1: refused with the staging absent by design → NO .dolt-backup/hq is left behind (the old nightly's 'backup add' re-made it empty every night)" \
  || bad "e2e EL1: .dolt-backup/hq exists after the run: $(ls -A "$E2E_DIR/city/.dolt-backup/hq" 2>&1 | head -3 | tr '\n' ' ')"
[ "$(e29_count "DOLT_BACKUP('add'" "$E2E_DIR/dolt.calls")" = 0 ] \
  && ok "e2e EL1: …because the backup remote is not (re-)registered for a staging that does not exist (the ephemeral flow never syncs through the server)" \
  || bad "e2e EL1: DOLT_BACKUP('add') ran for an ephemeral db with no staging"
if grep -qF 'no local staging' "$E2E_LOG" && grep -qF 'by design' "$E2E_LOG" && grep -qF '2026-10-01T23:38:00Z' "$E2E_LOG" \
   && grep -qF 'proven restorable' "$E2E_LOG"; then
  ok "e2e EL1: the log says 'no staging, by design', that S3 is proven restorable now, and when S3's last good backup was (2026-10-01T23:38:00Z, from the fingerprint)"
else bad "e2e EL1: the refusal line does not carry design + S3 state + last-backup time: $(grep 'hq' "$E2E_LOG" | head -4 | tr '\n' '|')"; fi
! grep -qF 'NOT proven' "$E2E_LOG" && ! grep -qF 'local closure' "$E2E_LOG" \
  && ok "e2e EL1: …and NOTHING says 'NOT proven' / 'local closure' — S3 is fine, and an absent staging is not a broken one" \
  || bad "e2e EL1: a 'NOT proven' line is back: $(grep -F -e 'NOT proven' -e 'local closure' "$E2E_LOG" | head -3 | tr '\n' '|')"
grep -q 'hq(disco)' "$E2E_DIR/notify.calls" && ! grep -q 'disco+s3' "$E2E_DIR/notify.calls" \
  && ok "e2e EL1: tonight still FAILED for disk, and the alert says (disco) — not (disco+s3): the S3 copy is sound" \
  || bad "e2e EL1: wrong alert: $(cat "$E2E_DIR/notify.calls")"

# ── EL2: the leftover — an EMPTY .dolt-backup/hq from the old behaviour is not a staging; it is cleared, then same as EL1 ──
E2EE_FP="$H_FP_OK" e2eE_case el2-leftover-empty empty 7577600
[ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && grep -qF 'EMPTY' "$E2E_LOG" \
  && ok "e2e EL2: an empty leftover dir is removed (rmdir — it can only ever remove an EMPTY directory) and the log says so" \
  || bad "e2e EL2: the empty leftover is still there / not announced: $(grep 'hq' "$E2E_LOG" | head -3 | tr '\n' '|')"
grep -qF 'by design' "$E2E_LOG" && ! grep -qF 'NOT proven' "$E2E_LOG" && grep -q 'hq(disco)' "$E2E_DIR/notify.calls" && ! grep -q 'disco+s3' "$E2E_DIR/notify.calls" \
  && ok "e2e EL2: after the clean-up the night reads exactly like EL1 — by design, S3 sound, (disco)" \
  || bad "e2e EL2: $(grep 'hq' "$E2E_LOG" | head -5 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"

# ── EL3: the fingerprint cannot be read → 'could not find out', never 'not proven' (S3's own closure is still proven live) ──
e2eE_case el3-fp-unreadable none 7577600
if [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && grep -qF 'by design' "$E2E_LOG" && grep -qF 'could not be read' "$E2E_LOG" \
   && ! grep -qF 'NOT proven' "$E2E_LOG" && grep -q 'hq(disco)' "$E2E_DIR/notify.calls"; then
  ok "e2e EL3: no readable fingerprint → the line says so ('could not be read' — unknown) and does NOT turn it into 'NOT proven'"
else bad "e2e EL3: $(grep 'hq' "$E2E_LOG" | head -4 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── EL4: S3 itself is NOT sound and there is no staging → that IS a real alarm, and it still says NOT proven ──
E2EE_FP="$H_FP_OK" E2EE_S3_BROKEN=1 e2eE_case el4-s3-broken none 7577600
if [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && grep -qF 'NOT proven' "$E2E_LOG" && grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls"; then
  ok "e2e EL4: no staging AND S3's manifest unreadable → 'NOT proven' + (disco+s3): the honest alarm survives the fix"
else bad "e2e EL4: $(grep 'hq' "$E2E_LOG" | head -4 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── EL5: a staging that IS there but has no manifest (and may have a writer) keeps today's verdict: NOT proven, nothing deleted ──
E2EE_FP="$H_FP_OK" e2eE_case el5-present-no-manifest recent 7577600
if [ -f "$E2E_DIR/city/.dolt-backup/hq/$(e2e_tid 1).darc" ] && grep -qF 'local closure: no manifest' "$E2E_LOG" \
   && grep -qF 'NOT proven' "$E2E_LOG" && grep -q 'hq(disco+s3)' "$E2E_DIR/notify.calls" && ! grep -qF 'by design' "$E2E_LOG"; then
  ok "e2e EL5: a present, manifest-less, recently-written staging → still 'NOT proven' (disco+s3), not called 'by design', and not touched"
else bad "e2e EL5: $(grep 'hq' "$E2E_LOG" | head -5 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── EE: S3 does NOT prove out right after the upload (the upload silently did nothing) → staging KEPT + alarm ──
E2EE_AWS_NOOP=1 e2eE_case ee-s3-not-proven none 20971520
if [ -d "$E2E_DIR/city/.dolt-backup/hq" ] && e2e_same "$E2E_DIR/city/.dolt-backup/hq/manifest" "$E2E_DIR/state/fresh_backup/manifest" \
   && grep -qF 'ephemeral staging NOT released — S3 is not proven' "$E2E_LOG" && grep -q 'NÃO provou cópia idêntica' "$E2E_DIR/notify.calls"; then
  ok "e2e EE: S3 not proven after the upload → the staging is KEPT (the only complete local copy) and the alarm says so — nothing deleted on a guess"
else bad "e2e EE: (rc=$E2E_RC, staging=$([ -d "$E2E_DIR/city/.dolt-backup/hq" ] && echo kept || echo GONE)): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── EF: a backup writer is running (mol-dog-backup, old code) → not released, quiet, counted; ALARM on the 3rd night ──
E2EE_PS_OUT='bash /x/packs/town-deltas/assets/scripts/mol-dog-backup.sh' e2eE_case ef-writer-active none 20971520
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && [ -d "$E2E_DIR/city/.dolt-backup/hq" ] \
   && grep -qF 'not releasing — a backup writer is running' "$E2E_LOG" && grep -qF '1/3 noites seguidas' "$E2E_LOG" \
   && [ ! -s "$E2E_DIR/notify.calls" ] && [ "$(cat "$E2E_DIR/city/.gc/logs/.dolt-eph-unreleased/hq" 2>/dev/null)" = 1 ]; then
  ok "e2e EF: a running writer → backup still OK, staging kept, streak 1/3, NO alert (benign and retried)"
else bad "e2e EF: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi
EF_DIR="$E2E_DIR"
# two more nights with the same condition: the streak lives in the city's state dir — rerun in the SAME city
for _n in 2 3; do
  env -i HOME="$EF_DIR/home" TMPDIR="$EF_DIR/tmp" PATH="$EF_DIR/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOLT_S3_BACKUP_CITY="$EF_DIR/city" DOLT_S3_BACKUP_NOTIFY="$EF_DIR/bin/notify" BACKUP_FAIL_FAKE_MAIL="$EF_DIR/bin/fake_mail" \
    RESEED_AFTER_UPLOAD=0 FB="$EF_DIR/bucket" CALLS="$EF_DIR/aws.calls" OFFLINE_SYNC_TMP_ROOT="$EF_DIR/tmp" \
    DOLT_BACKUP_EPHEMERAL_DBS=hq E2EE_PS_OUT='bash /x/packs/town-deltas/assets/scripts/mol-dog-backup.sh' \
    E2E_NOTIFY_CALLS="$EF_DIR/notify.calls" E2E_CALLS="$EF_DIR/gc.calls" \
    E29_LIVE_KB=9265152 E29_RESIDUE_KB=6384952 E29_FREE_KB=20971520 E29_RECLAIM=no \
    E29_STAGING="$EF_DIR/city/.dolt-backup/hq" E29_STATE="$EF_DIR/state" E29_CALLS="$EF_DIR/dolt.calls" \
    timeout 120 /bin/bash "$SCRIPT" > "$EF_DIR/run$_n.out" 2>&1
done
if grep -qF 'não foi liberado por 3 noites seguidas' "$EF_DIR/notify.calls" && [ ! -e "$EF_DIR/city/.gc/logs/.dolt-eph-unreleased/hq" ]; then
  ok "e2e EF: the 3rd night in a row without a release ALARMS (one alert per streak) and the counter resets"
else bad "e2e EF: no streak alarm after 3 nights: $(cat "$EF_DIR/notify.calls") | $(cat "$EF_DIR/city/.gc/logs/.dolt-eph-unreleased/hq" 2>&1)"; fi

# ── EG: a manifest-less residue (an aborted earlier attempt) + room → reinitialised, rebuilt, uploaded, released ──
e2eE_case eg-residue residue 20971520
if [ "$E2E_RC" -eq 0 ] && grep -qF 'ephemeral staging holds a manifest-less residue — auto-reinit' "$E2E_LOG" \
   && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && e2eE_s3_closed_fresh && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ]; then
  ok "e2e EG: a manifest-less residue goes through the existing stale-manifest recovery, then the normal ephemeral path (rebuilt, uploaded, released)"
else bad "e2e EG: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi

# ── EH: the offline sync itself fails → a FAILED night (hq(sync)), no release attempted, nothing uploaded over S3 ──
E2EE_SYNC_FAIL=1 e2eE_case eh-sync-fails none 20971520
if [ "$E2E_RC" -eq 0 ] && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" && ! grep -qF 'hq: OK' "$E2E_LOG" \
   && ! grep -qF 'ephemeral staging: released' "$E2E_LOG" && [ "$(ls "$E2E_DIR/bucket/hq" | wc -l | tr -d ' ')" = 3 ]; then
  ok "e2e EH: offline sync failed → hq(sync) alert, no 'OK', nothing released, S3 keeps its older copy untouched"
else bad "e2e EH: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ── EI: kill switch — an EMPTY list restores the old flow byte-for-byte in behaviour (server sync, reseed path, nothing released) ──
E2EE_EPH_DBS="" e2eE_case ei-off closed 20971520
if grep -qF 'ephemeral staging mode: off' "$E2E_LOG" && [ -d "$E2E_DIR/city/.dolt-backup/hq" ] \
   && [ "$(e29_count "DOLT_BACKUP('sync'" "$E2E_DIR/dolt.calls")" -ge 1 ] && ! grep -qF 'ephemeral staging: ' "$E2E_LOG"; then
  ok "e2e EI: mode off → the staging is kept and the server-mediated sync is the path (the legacy flow, untouched)"
else bad "e2e EI: kill switch did not restore the legacy flow (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi

# ── EJ: a RETAINED staging hits the stale-manifest failure (ga-b5h83) → wiped, rebuilt, uploaded, released (self-healing kept) ──
E2EE_SYNC_STALE=1 e2eE_case ej-stale-manifest closed 20971520
if [ "$E2E_RC" -eq 0 ] && grep -qF 'ephemeral staging: the offline sync hit a stale manifest — auto-reinit' "$E2E_LOG" \
   && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && e2eE_s3_closed_fresh && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] \
   && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 2 ]; then
  ok "e2e EJ: a retained staging whose offline sync fails with 'table file not found' is wiped and rebuilt (2 sync-url calls), uploaded and released — the legacy self-healing survives"
else bad "e2e EJ: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -8 | tr '\n' '|')"; fi

# ── EK: the offline sync fails for a reason that is NOT a stale manifest → no wipe of a retained staging ──
E2EE_SYNC_FAIL=1 e2eE_case ek-sync-fails-keeps closed 20971520
if [ "$E2E_RC" -eq 0 ] && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" && [ -f "$E2E_DIR/city/.dolt-backup/hq/manifest" ] \
   && ! grep -qF 'auto-reinit' "$E2E_LOG" && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 1 ]; then
  ok "e2e EK: a plain sync failure is a FAILED night (hq(sync)) and the retained staging is NOT wiped (only a stale manifest justifies that)"
else bad "e2e EK: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi


# ═══ ga-a0woau: the SEED-AWARE disk gate and its wiring ═══════════════════════════════════════════════
# MEASURED 2026-10-08: hq live 11229MB (04:03 night; the probe later saw 11752MB, ~11049MB of it oldgen), free 6-14GB.
# The gate wanted 150% of live (16843MB at 04:03) to build a local staging that is a full copy of the store, and refused 8 nights of 9 (30/09..08/10).
# With the staging seeded from the oldgen (clonefile copies, ~0 real disk) the sync writes only the ~0.7GB
# the oldgen does not hold: the gate must count that, and ONLY that, and only when the seed will really be used.
echo "── seed-aware disk gate (ga-a0woau) — hq numbers of 2026-10-08, unit level ──"
SG_CITY="$(mktemp -d)"; SG_LOG="$(mktemp)"; SG_CALLS="$(mktemp)"
mkdir -p "$SG_CITY/.beads/dolt/hq" "$SG_CITY/.beads/dolt/testdb"
du() { case "$2" in "$SG_CITY/.beads/dolt/hq"|"$SG_CITY/.beads/dolt/testdb") printf '%s\t%s\n' "${SG_LIVE_KB-0}" "$2" ;; *) command du "$@" ;; esac; }
df() { if [ "$2" = "/System/Volumes/Data" ]; then
  printf 'Filesystem 512-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/x 1 1 %s 1%% 1 1 1%% /System/Volumes/Data\n' "${SG_FREE_KB-0}"
  else command df "$@"; fi; }
# The lib's seed state is stubbed here: this block is about the gate's arithmetic and wiring. The state function
# itself (dest content, volume, oldgen readable...) is tested against a real store in dolt-offline-backup-sync.selftest.sh.
SG_ORIG_SEED_STATE="$(declare -f _offline_sync_seed_state)"
_offline_sync_seed_state() { printf '%s %s\n' "$1" "$2" >> "$SG_CALLS"; printf '%s\n' "${SG_SEED_STATE-ok 11314756}"; }
SG_HQ_LIVE_KB=12035000; SG_HQ_OLDGEN_KB=11314756; SG_HQ_FREE_KB=6230068
_run_sg() { # <db> <live_kb> <free_kb> [switch 1|0] — the REAL gate; sets SG_RC
  : > "$SG_LOG"; : > "$SG_CALLS"
  SG_LIVE_KB="$2" SG_FREE_KB="$3" CITY="$SG_CITY" LOG="$SG_LOG" BACKUP_ROOT="$SG_CITY/.dolt-backup" \
    SYNC_DISK_MARGIN_PCT=150 SYNC_DISK_FLOOR_GB=3 SYNC_SEED_OLDGEN="${4:-1}" \
    DOLT_BACKUP_EPHEMERAL_CONF="$SG_CITY/none.env" DOLT_BACKUP_EPHEMERAL_DBS="${SG_EPH-hq}" \
    _sync_disk_preflight_credit "$1" "${SG_CREDIT-0}"; SG_RC=$?
}

# G1 — THE night: 6084MB free, hq 11752MB live with 11049MB of oldgen. Needs floor 3GB + 150% of the 703MB that is
# not oldgen = 4127MB (not 17629MB): passes, says why in the same "sync preflight OK" line, and flags the seed as counted on.
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
if [ "$SG_RC" -eq 0 ] && grep -qF 'hq: sync preflight OK (livre=6084MB >= precisa=4127MB, vivo=11752MB, semeado do oldgen: 11049MB' "$SG_LOG" \
   && [ "${_SYNC_SEED_CREDITED-unset}" = 1 ]; then
  ok "G1: hq at 6.2GB free passes on the seed (precisa=4127MB, not 17629MB) and the pass is flagged _SYNC_SEED_CREDITED=1"
else bad "G1: rc=$SG_RC credited=${_SYNC_SEED_CREDITED-unset} log='$(cat "$SG_LOG")'"; fi
grep -qF "hq $SG_CITY/.dolt-backup/hq" "$SG_CALLS" \
  && ok "G1: the seed state was asked about the REAL staging path (\$BACKUP_ROOT/hq)" || bad "G1: wrong seed-state arguments: $(cat "$SG_CALLS")"

# G2 — the kill switch: the same numbers refuse exactly as before this bead, and the seed state is never even asked.
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB 0
if [ "$SG_RC" -eq 1 ] && grep -qF 'hq: sync preflight REFUSED — disco insuficiente (livre=6084MB precisa=17629MB, vivo=11752MB, margem=150%' "$SG_LOG" \
   && ! grep -qF semeado "$SG_LOG" && [ ! -s "$SG_CALLS" ] && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then
  ok "G2: SYNC_SEED_OLDGEN=0 → the legacy gate, byte for byte (REFUSED, precisa=17629MB), the seed state not consulted, flag 0"
else bad "G2: rc=$SG_RC calls='$(cat "$SG_CALLS")' credited=${_SYNC_SEED_CREDITED-unset} log='$(cat "$SG_LOG")'"; fi

# G3 — every way the seed can be "not there" (or unreadable, or garbage) is the legacy requirement: failed ≠ empty ≠ ok.
for SG_W in "no:dest-has-content" "no:no-oldgen" "no:volume" "no:unreadable" "no:no-data-dir" "no:disabled" "" "garbage" "ok" "ok abc" "ok -5" "ok 0"; do
  SG_SEED_STATE="$SG_W" _run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
  if [ "$SG_RC" -eq 1 ] && grep -qF 'precisa=17629MB' "$SG_LOG" && ! grep -qF semeado "$SG_LOG" && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then
    ok "G3: seed state '${SG_W:-<empty>}' → no credit: the gate still wants 17629MB and refuses"
  else bad "G3: seed state '${SG_W:-<empty>}' was credited or mis-read: rc=$SG_RC credited=${_SYNC_SEED_CREDITED-unset} log='$(cat "$SG_LOG")'"; fi
done
# the lib function that is missing altogether (version skew) is also "no seed"
unset -f _offline_sync_seed_state
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
if [ "$SG_RC" -eq 1 ] && grep -qF 'precisa=17629MB' "$SG_LOG" && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then ok "G3: no _offline_sync_seed_state at all → legacy requirement, refuses"
else bad "G3: a missing seed-state function was credited: rc=$SG_RC log='$(cat "$SG_LOG")'"; fi
_offline_sync_seed_state() { printf '%s %s\n' "$1" "$2" >> "$SG_CALLS"; printf '%s\n' "${SG_SEED_STATE-ok 11314756}"; }

# G4 — the seed is a credit, not a free pass: below floor + 150% of the non-oldgen part it still refuses, and says what it counted.
_run_sg hq $SG_HQ_LIVE_KB 3670016
if [ "$SG_RC" -eq 1 ] && grep -qF 'hq: sync preflight REFUSED — disco insuficiente (livre=3584MB precisa=4127MB, vivo=11752MB, semeado do oldgen: 11049MB' "$SG_LOG" \
   && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then ok "G4: 3.5GB free with a seed still refuses (precisa=4127MB), the line shows the counted seed, flag 0"
else bad "G4: rc=$SG_RC credited=${_SYNC_SEED_CREDITED-unset} log='$(cat "$SG_LOG")'"; fi

# G5 — boundary: need is 4226094 KB (3145728 + 720244*150/100). Exactly that passes (>=), one KB less refuses.
_run_sg hq $SG_HQ_LIVE_KB 4226094; [ "$SG_RC" -eq 0 ] && ok "G5: free == need exactly → proceeds" || bad "G5: free == need must proceed (rc=$SG_RC)"
_run_sg hq $SG_HQ_LIVE_KB 4226093; [ "$SG_RC" -eq 1 ] && ok "G5: one KB under → refuses" || bad "G5: one KB under must refuse (rc=$SG_RC)"

# G6/G7 — only an EPHEMERAL db is ever credited (its staging is released after the night; a kept one is not); a db that
# is not on the list, or an empty list, is the legacy gate and never asks the seed state.
_run_sg testdb $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
if [ "$SG_RC" -eq 1 ] && grep -qF 'precisa=17629MB' "$SG_LOG" && [ ! -s "$SG_CALLS" ] && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then ok "G6: a non-ephemeral db gets the legacy gate and no seed lookup"
else bad "G6: rc=$SG_RC calls='$(cat "$SG_CALLS")' log='$(cat "$SG_LOG")'"; fi
SG_EPH="" _run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
if [ "$SG_RC" -eq 1 ] && [ ! -s "$SG_CALLS" ] && ! grep -qF semeado "$SG_LOG"; then ok "G7: ephemeral mode off (empty list) → hq gets the legacy gate and no seed lookup"
else bad "G7: rc=$SG_RC calls='$(cat "$SG_CALLS")' log='$(cat "$SG_LOG")'"; fi

# G8 — the hypothetical "if the residue were deleted" question (credit > 0) never takes the seed credit: a staging
# that holds a residue is not an empty dest, and the answer to a hypothetical must not set the real gate's flag.
SG_CREDIT=500000 _run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
if [ "$SG_RC" -eq 1 ] && ! grep -qF semeado "$SG_LOG" && grep -qF 'ainda RECUSARIA' "$SG_LOG" && [ ! -s "$SG_CALLS" ] && [ "${_SYNC_SEED_CREDITED-unset}" = 0 ]; then
  ok "G8: a residue credit > 0 keeps the legacy requirement, never consults the seed, flag 0"
else bad "G8: rc=$SG_RC calls='$(cat "$SG_CALLS")' credited=${_SYNC_SEED_CREDITED-unset} log='$(cat "$SG_LOG")'"; fi

# G9 — the flag never outlives its gate: a credited pass followed by ANY other gate call (refusal, residue question,
# switch off) leaves it at 0.
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB; [ "${_SYNC_SEED_CREDITED-unset}" = 1 ] || bad "G9: setup — the credited pass did not set the flag"
_run_sg hq $SG_HQ_LIVE_KB 100000;          [ "${_SYNC_SEED_CREDITED-unset}" = 0 ] && ok "G9: a refusal after a credited pass resets the flag" || bad "G9: stale flag after a refusal"
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB;  SG_CREDIT=1 _run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB
[ "${_SYNC_SEED_CREDITED-unset}" = 0 ] && ok "G9: a residue question after a credited pass resets the flag" || bad "G9: stale flag after the residue question"
_run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB;  _run_sg hq $SG_HQ_LIVE_KB $SG_HQ_FREE_KB 0
[ "${_SYNC_SEED_CREDITED-unset}" = 0 ] && ok "G9: the switch off after a credited pass resets the flag" || bad "G9: stale flag after the switch went off"

# G10 — a saving bigger than the live size (the two were measured a moment apart) is clamped: need is the floor, never negative.
SG_SEED_STATE="ok 2097152" _run_sg hq 1048576 4194304
if [ "$SG_RC" -eq 0 ] && grep -qF 'precisa=3072MB' "$SG_LOG" && grep -qF 'semeado do oldgen: 1024MB' "$SG_LOG"; then ok "G10: oldgen bigger than the live size → clamped to it, need = the floor (3072MB)"
else bad "G10: rc=$SG_RC log='$(cat "$SG_LOG")'"; fi

# G11 — unreadable live size / free space stay fail-closed with the seed on (the seed is never a reason to guess).
_run_sg hq "" $SG_HQ_FREE_KB
[ "$SG_RC" -eq 1 ] && grep -qF 'could not measure live db size' "$SG_LOG" && ok "G11: unreadable live size → refuses, seed or not" || bad "G11: rc=$SG_RC log='$(cat "$SG_LOG")'"
_run_sg hq $SG_HQ_LIVE_KB ""
[ "$SG_RC" -eq 1 ] && grep -qF 'could not measure free disk space' "$SG_LOG" && ok "G11: unreadable free space → refuses, seed or not" || bad "G11: rc=$SG_RC log='$(cat "$SG_LOG")'"

eval "$SG_ORIG_SEED_STATE"
unset -f du df
rm -rf "$SG_CITY" 2>/dev/null || true; rm -f "$SG_LOG" "$SG_CALLS" 2>/dev/null || true

echo "── the sync is armed from the gate's verdict (ga-a0woau) — _offline_seed_env_set / _clear ──"
_run_arm() { # <db> <credited 0|1> <switch 0|1> — what _offline_seed_env_set arms for the sync that follows the gate
  unset OFFLINE_SYNC_SEED_OLDGEN OFFLINE_SYNC_REQUIRE_SEED OFFLINE_SYNC_MIN_FREE_KB
  _SYNC_SEED_CREDITED="$2"
  SYNC_SEED_OLDGEN="$3" SYNC_DISK_FLOOR_GB=3 DOLT_BACKUP_EPHEMERAL_CONF=/nonexistent/none.env DOLT_BACKUP_EPHEMERAL_DBS=hq _offline_seed_env_set "$1"
}
_run_arm hq 1 1
if [ "${OFFLINE_SYNC_SEED_OLDGEN-}" = 1 ] && [ "${OFFLINE_SYNC_REQUIRE_SEED-}" = 1 ] && [ "${OFFLINE_SYNC_MIN_FREE_KB-}" = 3145728 ]; then
  ok "A1: ephemeral hq, gate credited the seed → seeded mode + REQUIRE_SEED=1 + the watchdog floor = the gate's floor (3145728 KB)"
else bad "A1: seed=${OFFLINE_SYNC_SEED_OLDGEN-<unset>} require=${OFFLINE_SYNC_REQUIRE_SEED-<unset>} floor=${OFFLINE_SYNC_MIN_FREE_KB-<unset>}"; fi
_run_arm hq 0 1
if [ "${OFFLINE_SYNC_SEED_OLDGEN-}" = 1 ] && [ "${OFFLINE_SYNC_REQUIRE_SEED-}" = 0 ] && [ "${OFFLINE_SYNC_MIN_FREE_KB-}" = 3145728 ]; then
  ok "A2: ephemeral hq, gate did NOT count on the seed → opportunistic seed (REQUIRE_SEED=0), the floor watchdog still armed"
else bad "A2: seed=${OFFLINE_SYNC_SEED_OLDGEN-<unset>} require=${OFFLINE_SYNC_REQUIRE_SEED-<unset>} floor=${OFFLINE_SYNC_MIN_FREE_KB-<unset>}"; fi
_run_arm testdb 1 1
[ -z "${OFFLINE_SYNC_SEED_OLDGEN+x}${OFFLINE_SYNC_REQUIRE_SEED+x}${OFFLINE_SYNC_MIN_FREE_KB+x}" ] \
  && ok "A3: a non-ephemeral db arms NOTHING (its sync is the legacy one) even with a stale flag of 1" || bad "A3: a non-ephemeral db was armed"
_run_arm hq 1 0
[ -z "${OFFLINE_SYNC_SEED_OLDGEN+x}${OFFLINE_SYNC_REQUIRE_SEED+x}${OFFLINE_SYNC_MIN_FREE_KB+x}" ] \
  && ok "A4: the kill switch off arms nothing" || bad "A4: armed with the switch off"
_run_arm hq 1 1; _offline_seed_env_clear
[ -z "${OFFLINE_SYNC_SEED_OLDGEN+x}${OFFLINE_SYNC_REQUIRE_SEED+x}${OFFLINE_SYNC_MIN_FREE_KB+x}" ] \
  && ok "A5: _offline_seed_env_clear disarms all three (no other db's sync sees them)" || bad "A5: still armed after clear"
_SYNC_SEED_CREDITED=0

echo "── drift-guard: both ephemeral sync sites arm the seed around the sync and disarm it after (ga-a0woau) ──"
for SG_FN in _sync_ephemeral _sync_with_stale_manifest_recovery; do
  SG_BODY="$(awk -v f="^${SG_FN}\\\\(\\\\)" '$0 ~ f {p=1} p {print} p && /^}/ {exit}' "$SCRIPT")"
  SG_SET="$(printf '%s\n' "$SG_BODY" | grep -n '_offline_seed_env_set "\$db"' | head -1 | cut -d: -f1)"
  SG_SYNC="$(printf '%s\n' "$SG_BODY" | grep -n '_offline_backup_sync "\$db" "\$dest"' | head -1 | cut -d: -f1)"
  SG_CLR="$(printf '%s\n' "$SG_BODY" | grep -n '_offline_seed_env_clear' | head -1 | cut -d: -f1)"
  if [ -n "$SG_SET" ] && [ -n "$SG_SYNC" ] && [ -n "$SG_CLR" ] && [ "$SG_SET" -lt "$SG_SYNC" ] && [ "$SG_SYNC" -lt "$SG_CLR" ]; then
    ok "$SG_FN: _offline_seed_env_set → _offline_backup_sync → _offline_seed_env_clear, in that order"
  else bad "$SG_FN: the seed arming is not wired around the sync (set@${SG_SET:-none} sync@${SG_SYNC:-none} clear@${SG_CLR:-none})"; fi
done

# ═══ ga-a0woau: the whole nightly, a real subprocess, a seeded hq ═════════════════════════════════════
# Real dolt-s3-backup.sh and the real offline-sync lib (real cp -c clone, real seed build, real watchdog); only
# dolt/aws/df/du/ps are stubs, and the stub sync-url behaves like the real one measured on 2.3.1 (keeps the seeded
# tables, adds ONE table, commits a real root). The city is a throwaway; S3 is a directory.
echo "── end-to-end: a seeded hq night (ga-a0woau) — real subprocess, 08/10 probe numbers (11752MB live, 11049MB oldgen, 6084MB free) ──"
SE_LIVE=12035000; SE_OG=11314756; SE_FREE=6230068

# ES1 — THE fix: at 6.2GB free the night that was refused 8 of 9 times now builds the staging from the oldgen,
# uploads, proves S3 and releases the staging.
E2EE_OLDGEN=3 E2EE_OLDGEN_KB=$SE_OG E2EE_LIVE_KB=$SE_LIVE e2eE_case es1-seeded none $SE_FREE
ES_MAN="$E2E_DIR/bucket/hq/manifest"
ES_ROOT="$(head -n 1 "$ES_MAN" 2>/dev/null | awk -F: '{print $4}')"
ES_NT="$(head -n 1 "$ES_MAN" 2>/dev/null | awk -F: '{print (NF-5)/2}')"
if [ "$E2E_RC" -eq 0 ] && grep -qF 'hq: sync preflight OK (livre=6084MB >= precisa=4127MB' "$E2E_LOG" && grep -qF 'semeado do oldgen' "$E2E_LOG" \
   && grep -qF "dest seeded from the snapshot's oldgen" "$E2E_LOG" && grep -qF 'seeded files left untouched by sync-url: 3/3' "$E2E_LOG" \
   && grep -qF 'hq: OK (issues=5' "$E2E_LOG" && [ ! -s "$E2E_DIR/notify.calls" ]; then
  ok "ES1: hq at 6.2GB free → gate passes on the seed, staging seeded, sync-url keeps 3/3 seeded tables, night OK, no alert"
else bad "ES1: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -8 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi
if [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 1 ] && grep -qE 'sync-url-seeded dest=.*/seeded root=seedseedseedseedseedseedseedseed tables=3' "$E2E_DIR/dolt.calls"; then
  ok "ES1: exactly one sync-url, into the SEEDED dest (3 oldgen tables, placeholder root) — never the full build"
else bad "ES1: wrong sync-url calls: $(grep -E 'sync-url' "$E2E_DIR/dolt.calls" | tr '\n' '|')"; fi
if [ "$ES_ROOT" = 0bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ] && [ "$ES_NT" = 4 ] \
   && [ ! "$(head -n 1 "$ES_MAN" | awk -F: '{print $4}')" = seedseedseedseedseedseedseedseed ] \
   && cmp -s "$E2E_DIR/bucket/hq/$(e2e_tid 1).darc" "$E2E_DIR/city/.beads/dolt/hq/.dolt/noms/oldgen/$(e2e_tid 1).darc" \
   && cmp -s "$E2E_DIR/bucket/hq/$(e2e_tid 3).darc" "$E2E_DIR/city/.beads/dolt/hq/.dolt/noms/oldgen/$(e2e_tid 3).darc" \
   && [ -f "$E2E_DIR/bucket/hq/$(e2e_tid 50).darc" ]; then
  ok "ES1: S3 holds the REAL root (not the placeholder), 3 oldgen tables byte-identical to the live ones + the 1 new table"
else bad "ES1: S3 content wrong: root=$ES_ROOT tables=$ES_NT files=$(ls "$E2E_DIR/bucket/hq" | tr '\n' ' ')"; fi
[ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && grep -qF 'ephemeral staging: released' "$E2E_LOG" \
  && ok "ES1: S3 proven, then the staging (the clonefile copies that pin the oldgen blocks) is released" || bad "ES1: the staging is still there or was not released: $(ls "$E2E_DIR/city/.dolt-backup" 2>&1 | tr '\n' ' ')"
[ "$(cat "$E2E_DIR/city/.beads/dolt/hq/.dolt/noms/oldgen/$(e2e_tid 2).darc")" = "oldgen-table2" ] \
  && ok "ES1: the LIVE oldgen is untouched (read-only against the live store)" || bad "ES1: the live oldgen changed"

# ES2 — the seed cannot be established at the gate (the oldgen manifest names a table that is not there): the gate is
# the LEGACY one, so at 6.2GB it refuses — nothing is written, the night says hq(disco). A seed that cannot be shown
# never lowers the bar.
E2EE_OLDGEN=3 E2EE_OLDGEN_BREAK=1 E2EE_OLDGEN_KB=$SE_OG E2EE_LIVE_KB=$SE_LIVE e2eE_case es2-seed-broken none $SE_FREE
if grep -qF 'hq: sync preflight REFUSED — disco insuficiente (livre=6084MB precisa=17629MB' "$E2E_LOG" && ! grep -qF semeado "$E2E_LOG" \
   && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] && grep -q 'hq(disco' "$E2E_DIR/notify.calls" && ! grep -qF 'hq: OK' "$E2E_LOG"; then
  ok "ES2: an unreadable oldgen is not credited → legacy gate REFUSES at 6.2GB, no sync-url ran, the alert says hq(disco)"
else bad "ES2: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ES3 — the kill switch in the nightly's own environment: SYNC_SEED_OLDGEN=0 is the pre-ga-a0woau gate.
E2EE_SEED_SWITCH=0 E2EE_OLDGEN=3 E2EE_OLDGEN_KB=$SE_OG E2EE_LIVE_KB=$SE_LIVE e2eE_case es3-switch-off none $SE_FREE
if grep -qF 'precisa=17629MB' "$E2E_LOG" && ! grep -qF semeado "$E2E_LOG" && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] && grep -q 'hq(disco' "$E2E_DIR/notify.calls"; then
  ok "ES3: SYNC_SEED_OLDGEN=0 → the legacy 150% gate (17629MB) refuses; nothing seeded, nothing synced"
else bad "ES3: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -6 | tr '\n' '|')"; fi

# ES4 — the gate counted on the seed, and by the time the sync needs it the seed cannot be built (the snapshot lost a
# table): the sync REFUSES instead of falling back to the full 11GB build the gate never reserved (ga-odtd3f). The night
# is FAILED with the reason, S3 keeps its older copy, no staging is left.
E2EE_BREAK_CLONE=1 E2EE_OLDGEN=3 E2EE_OLDGEN_KB=$SE_OG E2EE_LIVE_KB=$SE_LIVE e2eE_case es4-seed-lost-after-gate none $SE_FREE
if grep -qF 'sync preflight OK' "$E2E_LOG" && grep -qF "REFUSING — the caller's disk gate counted on the oldgen seed" "$E2E_LOG" \
   && [ "$(e29_count 'backup sync-url' "$E2E_DIR/dolt.calls")" = 0 ] && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" \
   && ! grep -qF 'hq: OK' "$E2E_LOG" && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && [ "$(ls "$E2E_DIR/bucket/hq" | wc -l | tr -d ' ')" = 3 ]; then
  ok "ES4: seed lost between the gate and the sync → REFUSED (no full build), the night FAILED hq(sync) with the reason, S3 and disk untouched"
else bad "ES4: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -8 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

# ES5 — a sync-url that starts eating the disk (a future Dolt that rewrites the seeded tables): the watchdog armed from
# SYNC_DISK_FLOOR_GB stops it, the night FAILS with the reason, S3 is untouched, no staging, no stray process.
E2EE_SYNC_HOG=1 E2EE_OLDGEN=3 E2EE_OLDGEN_KB=$SE_OG E2EE_LIVE_KB=$SE_LIVE e2eE_case es5-sync-eats-disk none $SE_FREE
if grep -qF 'STOPPING' "$E2E_LOG" && grep -qF 'STOPPED by the free-space floor' "$E2E_LOG" && grep -q 'hq(sync)' "$E2E_DIR/notify.calls" \
   && ! grep -qF 'hq: OK' "$E2E_LOG" && [ ! -e "$E2E_DIR/city/.dolt-backup/hq" ] && [ "$(ls "$E2E_DIR/bucket/hq" | wc -l | tr -d ' ')" = 3 ] \
   && ! pgrep -f 'sleep 37' >/dev/null 2>&1; then
  ok "ES5: sync-url eating the disk is STOPPED at the floor, the night FAILED hq(sync) with the reason, nothing uploaded, nothing left running"
else bad "ES5: (rc=$E2E_RC): $(grep 'hq' "$E2E_LOG" | tail -8 | tr '\n' '|') | $(cat "$E2E_DIR/notify.calls")"; fi

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
