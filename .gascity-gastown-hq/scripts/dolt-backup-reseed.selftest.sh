#!/bin/bash
# dolt-backup-reseed.selftest.sh (ga-i99qsp) — hermetic tests for the
# low-disk fallback added to dolt-backup-reseed.sh: the hq backup staging
# (13-14G) could never shrink because the NORMAL reseed flow needs ~250% of
# the live db size free, and the staging bloat itself was the reason that
# margin never existed (catch-22). See the script's own header for the full
# mechanism this exercises.
#
# Hermetic: `dolt`, `gc` and `aws` are ALL stub scripts on a scratch PATH —
# no real Dolt server, no real AWS call, ever. `cp -c` (APFS clonefile) and
# `stat`/`awk`/`du`/`df` are REAL, but only ever touch throwaway scratch
# directories under this test's own scratch root — never .dolt-backup, never
# .beads/dolt, never any real city path. `df` itself is a stub whose
# "available" figure is derived from `du -sk` over the scratch root, so it
# reflects the scratch dirs' REAL sizes as the script creates/deletes them,
# without needing to fake the whole host's actual free disk.
#
# Part 1 sources the script in LIB mode (DOLT_BACKUP_RESEED_LIB=1) to unit-
# test _s3_current_backup_verified directly. Part 2 runs the LIVE script as
# a real subprocess for the full low-disk flow — required because _run_reseed
# ends every path via exit/die, which would kill a sourcing test harness.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/dolt-backup-reseed.sh"
S3_BACKUP_SCRIPT="$HERE/dolt-s3-backup.sh"

# notify_fail (sourced from dolt-backup-residue-reclaim.sh) runs
# ${DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY:-/Users/athos/.local/bin/notify}. In this
# script only the hq.new promotion calls it (restore fails / fewer rows / mv fails).
# The lib-level scenario P3 overrides $NOTIFY per call, but a real subprocess such as
# scenario 17d resolves it to the REAL notify and would push a "SEM BACKUP LOCAL"
# alarm to the phone on every run -- and so would any scenario added later that
# reaches those paths. /usr/bin/true swallows the args.
export DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY=/usr/bin/true

# ga-gqllbc: hq is an EPHEMERAL-staging db by default, and for such a db the script is a successful
# no-op (see the section at the end). Nearly every scenario below uses "hq" as its subject and means
# to exercise the real reseed, so they all run with the mode OFF (empty list) and no conf file; the
# section at the end passes its own environment explicitly (env -i) to test the mode itself.
export DOLT_BACKUP_EPHEMERAL_DBS=""
export DOLT_BACKUP_EPHEMERAL_CONF="${TMPDIR:-/tmp}/dolt-backup-reseed-selftest-no-such-eph.env"

# ga-ke5w2ie.29: the tip of the RESTORED backup that every fake dolt below answers (a real-shaped Dolt commit hash). The reseed
# reads it after the restore and publishes it in _meta/latest.json; the scenarios that publish assert that it landed there. What
# happens when it cannot be read is in dolt-backup-reseed-head-states.selftest.sh.
export FAKE_RESTORED_HEAD="pm4c9tn0qe5u1a7k3b8rdv2f6hj0s9go"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "=== dolt-backup-reseed.selftest.sh ==="

# ═══════════════════════════════════════════════════════════════════════════
# Shared helpers (ga-gsnee8): a fake `aws` that emulates the BUCKET as a
# directory, and builders for realistic Dolt backup dirs (manifest + tables).
# The previous stub only answered head-object + _meta/latest.json — enough for
# the old "manifest object exists + size ratio" proof, and exactly why that
# proof could not tell a restorable S3 copy from an unrestorable one.
# ═══════════════════════════════════════════════════════════════════════════

# Table ids are 32 chars of Dolt's base32 charset; the manifest is colon-
# separated: <ver>:<storage>:<lock>:<root>:<gcgen>:<table-id>:<chunks>:...
tid() { printf '%032d' "$1"; }
LOCKH="0aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; ROOTH="0bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"; GCG="00000000000000000000000000000000"
mkmanifest() { # <file> <n_tables>
  local f="$1" n="$2" i s="5:__DOLT__:$LOCKH:$ROOTH:$GCG"
  for i in $(seq 1 "$n"); do s="$s:$(tid "$i"):$((i*7))"; done
  printf '%s' "$s" > "$f"
}
mk_backup_tables() { # <dir> <n_tables> — tables 1..n, odd ones raw, even ones .darc (both are normal)
  local d="$1" n="$2" i
  mkdir -p "$d"; mkmanifest "$d/manifest" "$n"
  for i in $(seq 1 "$n"); do
    if [ $((i%2)) -eq 1 ]; then printf 'data%s' "$i" > "$d/$(tid "$i")"; else printf 'darc%s' "$i" > "$d/$(tid "$i").darc"; fi
  done
}
s3_drop_table() { # <bucket-root> <db> <n> — the table object vanishes from the bucket; the manifest still names it
  rm -f "$1/$2/$(tid "$3")" "$1/$2/$(tid "$3").darc"
}

# write_fake_aws <path> — bucket = a directory ($FAKE_BUCKET_DIR, default ./bucket)
# laid out <bucket>/<db>/<object>. Every call is appended to $FAKE_AWS_CALLS
# (default ./aws-calls.log). Knobs: FAKE_S3_LIST_FAIL, FAKE_S3_DRYRUN_FAIL,
# FAKE_S3_UP_FAIL (uploads fail), FAKE_S3_UP_NOOP (uploads "succeed" but never
# land), FAKE_S3_SYNC_FAIL (the post-swap publish sync fails), and the older
# FAKE_AWS_MANIFEST_OK / FAKE_AWS_FINGERPRINT_OK / FAKE_FP_* /
# FAKE_S3_META_SEED_FILE for head-object and _meta/latest.json (still served so
# the incident is replicable against the PREVIOUS proof too: manifest object
# present + fingerprint entry present + size coherent).
write_fake_aws() {
  cat > "$1" <<'AWSEOF'
#!/bin/bash
FB="${FAKE_BUCKET_DIR:-./bucket}"
echo "aws $*" >> "${FAKE_AWS_CALLS:-./aws-calls.log}"
case "$*" in
  *"s3api head-object"*)
    [ "${FAKE_AWS_MANIFEST_OK:-1}" = "1" ] && exit 0 || exit 254
    ;;
  *"s3api list-objects-v2"*)
    [ "${FAKE_S3_LIST_FAIL:-0}" = "1" ] && exit 255
    prefix=""; while [ $# -gt 0 ]; do [ "$1" = "--prefix" ] && prefix="$2"; shift; done
    d="$FB/${prefix%/}"
    if [ ! -d "$d" ] || [ -z "$(ls -A "$d" 2>/dev/null)" ]; then echo "None"; exit 0; fi
    out=""; for f in "$d"/*; do out="${out:+$out	}${prefix}$(basename "$f")"; done
    echo "$out"; exit 0
    ;;
  *"s3 sync"*"--dryrun"*)
    # identity check: $3=<dir>/ $4=s3://B/<db>/ — list what a real sync WOULD upload
    [ "${FAKE_S3_DRYRUN_FAIL:-0}" = "1" ] && exit 2
    dir="${3%/}"; key="${4#s3://*/}"; key="${key%/}"
    for f in "$dir"/*; do
      [ -f "$f" ] || continue; n="$(basename "$f")"; [ "$n" = "LOCK" ] && continue
      if [ ! -f "$FB/$key/$n" ] || [ "$(wc -c < "$f")" != "$(wc -c < "$FB/$key/$n")" ]; then
        echo "(dryrun) upload: $f to $4$n"
      fi
    done
    exit 0
    ;;
  *"s3 sync"*"--exclude manifest"*)
    # the proof's ADDITIVE repair upload (tables first; the manifest goes last, via s3 cp)
    [ "${FAKE_S3_UP_FAIL:-0}" = "1" ] && exit 1
    [ "${FAKE_S3_UP_NOOP:-0}" = "1" ] && exit 0
    dir="${3%/}"; key="${4#s3://*/}"; key="${key%/}"; mkdir -p "$FB/$key"
    for f in "$dir"/*; do
      [ -f "$f" ] || continue; n="$(basename "$f")"
      case "$n" in manifest|LOCK) continue ;; esac
      if [ ! -f "$FB/$key/$n" ] || [ "$(wc -c < "$f")" != "$(wc -c < "$FB/$key/$n")" ]; then cp "$f" "$FB/$key/$n"; fi
    done
    exit 0
    ;;
  *"s3 sync"*)
    # the post-swap PUBLISH sync (ga-6xo4r0): logged where Part 3 expects it
    echo "$*" >> ./s3-sync.log
    printf '%s\n' "${AWS_REQUEST_CHECKSUM_CALCULATION:-<unset>}" >> ./s3-sync-checksum-env.log
    # ga-0m4fqu: FAKE_AWS_SYNC_SLEEP=<s> makes the publish take that long, so a scenario can
    # signal the reseed while it is publishing -- AFTER the swap has already succeeded.
    [ -n "${FAKE_AWS_SYNC_SLEEP:-}" ] && sleep "$FAKE_AWS_SYNC_SLEEP"
    [ "${FAKE_S3_SYNC_FAIL:-0}" = "1" ] && exit 1 || exit 0
    ;;
  *"s3 cp"*"/manifest"*)
    case "$3" in
      s3://*)   # download: aws s3 cp s3://B/<db>/manifest <dest>
        key="${3#s3://*/}"; [ -f "$FB/$key" ] || exit 1; cp "$FB/$key" "$4"; exit 0 ;;
      *)        # upload: aws s3 cp <dir>/manifest s3://B/<db>/manifest
        [ "${FAKE_S3_UP_FAIL:-0}" = "1" ] && exit 1
        [ "${FAKE_S3_UP_NOOP:-0}" = "1" ] && exit 0
        key="${4#s3://*/}"; mkdir -p "$FB/$(dirname "$key")"; cp "$3" "$FB/$key"; exit 0 ;;
    esac
    ;;
  *"s3 cp"*"_meta/latest.json"*)
    case "$3" in
      s3://*)
        # DOWNLOAD: aws s3 cp s3://.../_meta/latest.json <local-dest>
        dest="$4"
        if [ -n "${FAKE_S3_META_SEED_FILE:-}" ] && [ -f "${FAKE_S3_META_SEED_FILE:-}" ]; then
          cp "$FAKE_S3_META_SEED_FILE" "$dest"
          exit 0
        fi
        [ "${FAKE_AWS_FINGERPRINT_OK:-1}" = "1" ] || exit 1
        printf '{"run_utc": "%s", "databases": {"%s": {"backup_size": "%s", "head": "abc123"}}}' \
          "${FAKE_FP_RUN_UTC:-2026-09-17T04:00:00Z}" "${FAKE_FP_DB:-hq}" "${FAKE_FP_SIZE:-20M}" > "$dest"
        exit 0
        ;;
      *)
        # UPLOAD: aws s3 cp <local-src> s3://.../_meta/latest.json [flags]
        cp "$3" ./s3-meta-uploaded.json
        exit 0
        ;;
    esac
    ;;
  *) exit 0 ;;
esac
AWSEOF
  chmod +x "$1"
}

# ═══════════════════════════════════════════════════════════════════════════
# Part 1: _s3_current_backup_verified() — LIB-mode unit tests, fake bucket
# ═══════════════════════════════════════════════════════════════════════════
echo "── _s3_current_backup_verified() (ga-i99qsp / ga-gsnee8) ──"

LIB_SCRATCH="/tmp/reseed-selftest-lib.$$"
mkdir -p "$LIB_SCRATCH/bin"
write_fake_aws "$LIB_SCRATCH/bin/aws"
export FAKE_BUCKET_DIR="$LIB_SCRATCH/bucket" FAKE_AWS_CALLS="$LIB_SCRATCH/aws-calls.log"
# ga-ke5w2ie.4: com o marcador ~/.servidor-aposentado _publish_db_fingerprint recusa publicar no S3. Aqui ele roda de verdade contra um aws de mentira, entao o marcador do HOME
# REAL nao pode decidir o resultado (no mini 16 aposentado este selftest quebraria). Aponta para um caminho que nao existe; aposentar-guards.selftest.sh prova a recusa.
export SERVIDOR_APOSENTADO_FILE="$LIB_SCRATCH/sem-marcador"
FB="$FAKE_BUCKET_DIR"; mkdir -p "$FB"; : > "$FAKE_AWS_CALLS"

# RESEED_LOG points at scratch: log() tees to $LOG, which would otherwise be the
# REAL city reseed log — a hermetic test must not write test lines into it.
RESEED_LOG="$LIB_SCRATCH/reseed.log" PATH="$LIB_SCRATCH/bin:$PATH" DOLT_BACKUP_RESEED_LIB=1 . "$SCRIPT"

if type _s3_current_backup_verified >/dev/null 2>&1; then
  ok "_s3_current_backup_verified defined by lib-mode source"
else
  bad "_s3_current_backup_verified NOT defined — lib mode broken"
  echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
  exit 1
fi

# ga-6xo4r0 / ga-tyaozh: this script now has its OWN S3 upload call sites
# (_publish_db_fingerprint's sync + fingerprint cp), so it must export the
# same AwsChunkedWrapper/UnseekableStreamError workaround dolt-s3-backup.sh
# exports for ITS uploads — independently, since dolt-disk-floor-guard.sh's
# ad hoc CRITICAL trigger (this bead's whole reason for existing) invokes
# this script directly, without going through dolt-s3-backup.sh at all. See
# dolt-s3-backup.selftest.sh's own identical check for the full incident.
if [ "${AWS_REQUEST_CHECKSUM_CALCULATION:-}" = "when_required" ]; then
  ok "AWS_REQUEST_CHECKSUM_CALCULATION=when_required after lib-mode source"
else
  bad "AWS_REQUEST_CHECKSUM_CALCULATION not 'when_required' after lib-mode source (got '${AWS_REQUEST_CHECKSUM_CALCULATION:-<unset>}') — this script's NEW S3 upload call sites are UNPROTECTED against the ga-tyaozh AwsChunkedWrapper defect when invoked ad hoc (i.e. NOT as a dolt-s3-backup.sh child)"
fi

# ga-gsnee8: the proof's repair upload runs inside the callers' ~1800s budget and (in
# Passo 1.5) with NEW_DIR already built — a timeout mid-proof strands .new, which
# Preflight 3 then refuses forever. So the reseed bounds it below the lib defaults
# (2 rounds x 1500s) and routes the upload output into its own log.
if [ "${S3PROOF_REPAIR_ROUNDS:-}" = "1" ] && [ "${S3PROOF_UP_TIMEOUT:-}" = "600" ] && [ "${S3PROOF_TIMEOUT:-}" = "120" ]; then
  ok "reseed bounds the proof (1 repair round, 600s upload, 120s read-only calls) — below the lib defaults, inside the callers' budget"
else
  bad "reseed left the proof's budget at rounds='${S3PROOF_REPAIR_ROUNDS:-}' upload_timeout='${S3PROOF_UP_TIMEOUT:-}' read_timeout='${S3PROOF_TIMEOUT:-}' (want 1 / 600 / 120)"
fi
if [ "${S3PROOF_LOG:-}" = "$LOG" ]; then ok "the proof's upload output goes to the reseed log"; else bad "S3PROOF_LOG='${S3PROOF_LOG:-}' is not the reseed log '$LOG'"; fi

LOCALDIR="$LIB_SCRATCH/local-hq"
reset_lib_case() {   # a closed LOCAL backup + an identical, closed copy already in the fake bucket
  rm -rf "$FB" "$LOCALDIR"; mkdir -p "$FB"; : > "$FAKE_AWS_CALLS"
  mk_backup_tables "$LOCALDIR" 6
  dd if=/dev/zero of="$LOCALDIR/data.bin" bs=1M count=2 >/dev/null 2>&1
  cp -R "$LOCALDIR" "$FB/hq"
  unset FAKE_S3_LIST_FAIL FAKE_S3_DRYRUN_FAIL FAKE_S3_UP_FAIL FAKE_S3_UP_NOOP FAKE_AWS_FINGERPRINT_OK FAKE_FP_DB FAKE_FP_SIZE
}
n_uploads() { grep -c -- '--exclude manifest' "$FAKE_AWS_CALLS"; }

reset_lib_case
_s3_current_backup_verified hq "$LOCALDIR" \
  && ok "closed local + closed identical S3 → verified true" \
  || bad "closed local + closed identical S3 → should have verified true"
[ "$(n_uploads)" -eq 0 ] && ok "…and nothing was uploaded (nothing to repair)" || bad "uploaded although S3 was already proven"

# INCIDENT REPLICA (hq, 2026-09-25): the manifest OBJECT exists in S3, the fingerprint
# has an entry for the db with a coherent size, but a table the manifest names is NOT
# in the bucket — and the upload path is broken (ga-tyaozh), so it cannot be repaired.
# The previous proof (head-object + size ratio) called this good.
reset_lib_case; s3_drop_table "$FB" hq 3
[ -f "$FB/hq/manifest" ] && ok "setup: the manifest OBJECT exists in S3 (all the previous proof checked)" || bad "setup: manifest object missing"
FAKE_S3_UP_FAIL=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=2M \
  _s3_current_backup_verified hq "$LOCALDIR" \
  && bad "INCIDENT: manifest object present + fingerprint entry + size coherent + a named table MISSING from S3 was VERIFIED (the hq 2026-09-25 defect)" \
  || ok "INCIDENT replica: manifest object exists, fingerprint coherent, but a manifest table is missing from S3 and cannot be repaired → REFUSED"

# Same replica, upload works: the proof REPAIRS S3 (tables first, manifest last), then proves.
reset_lib_case; s3_drop_table "$FB" hq 3; rm -f "$FB/hq/data.bin"
_s3_current_backup_verified hq "$LOCALDIR" \
  && ok "same replica, repairable: repaired S3, then proven → verified true" \
  || bad "repairable replica did not converge to a proof"
[ -f "$FB/hq/$(tid 3)" ] && [ -f "$FB/hq/data.bin" ] && ok "…S3 now holds the missing table and the never-uploaded file (it RESTORES)" || bad "S3 still lacks the table/file after the repair"
[ "$(n_uploads)" -eq 1 ] && ok "…with exactly one repair round (the reseed's bounded budget)" || bad "expected 1 repair upload, saw $(n_uploads)"
grep -- '--exclude manifest' "$FAKE_AWS_CALLS" | grep -q -- '--delete' && bad "the repair upload used --delete" || ok "…and the repair is ADDITIVE (never --delete)"

# An upload that "succeeds" but never lands cannot loop or pass.
reset_lib_case; s3_drop_table "$FB" hq 3
FAKE_S3_UP_NOOP=1 _s3_current_backup_verified hq "$LOCALDIR" \
  && bad "an upload that never lands was reported as proven" \
  || ok "upload that never lands → NOT proven (bounded, no false pass)"

reset_lib_case; rm -f "$FB/hq/manifest"
FAKE_S3_UP_FAIL=1 _s3_current_backup_verified hq "$LOCALDIR" \
  && bad "S3 without a manifest, unrepairable, was verified" \
  || ok "no manifest in S3 and the repair cannot upload → REFUSED"

reset_lib_case
FAKE_S3_LIST_FAIL=1 _s3_current_backup_verified hq "$LOCALDIR" \
  && bad "a listing failure was verified" \
  || ok "listing the bucket fails → REFUSED (unknown ≠ fine)"

reset_lib_case
FAKE_S3_DRYRUN_FAIL=1 _s3_current_backup_verified hq "$LOCALDIR" \
  && bad "an identity-check failure was verified" \
  || ok "the identity check itself fails → REFUSED (unknown ≠ identical)"

# A broken LOCAL dir is never mirrored up over S3, and never authorizes a deletion.
reset_lib_case; rm -f "$LOCALDIR/$(tid 5)"; s3_drop_table "$FB" hq 2
_s3_current_backup_verified hq "$LOCALDIR" \
  && bad "a LOCAL dir missing a manifest table was verified" \
  || ok "local backup is not a closed backup → REFUSED"
[ "$(n_uploads)" -eq 0 ] && ok "…and nothing from the broken local dir was uploaded" || bad "the broken local dir was uploaded"

# The fingerprint is no longer the authority: the proof does not need it.
reset_lib_case
FAKE_AWS_FINGERPRINT_OK=0 _s3_current_backup_verified hq "$LOCALDIR" \
  && ok "fingerprint unreadable but S3 closed + identical → verified (identity is proven per file, not by a size ratio)" \
  || bad "an unreadable fingerprint vetoed a proven mirror"

# ═══════════════════════════════════════════════════════════════════════════
# Part 1b (ga-qh8gkw): _should_release_manifestless_primary() — pure function
# ═══════════════════════════════════════════════════════════════════════════
echo ""
echo "── _should_release_manifestless_primary() (ga-qh8gkw) ──"
for fn in _should_release_manifestless_primary _release_manifestless_primary _maybe_promote_new_after_primary_release; do
  type "$fn" >/dev/null 2>&1 && ok "$fn defined by lib-mode source" || { bad "$fn NOT defined — lib mode broken"; echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1; }
done

OLD=1990000; FRESH=2000001; STALE=1980000
_should_release_manifestless_primary 0 1 "$OLD" "$FRESH" 1 \
  && ok "happy path: no local manifest + S3 manifest ok + fresher fingerprint + S3 closure ok → release" \
  || bad "happy path should release"
_should_release_manifestless_primary 1 1 "$OLD" "$FRESH" 1 \
  && bad "has_manifest=1 (a VALID primary) must NEVER release, whatever else is true (ga-qh8gkw rule #2)" \
  || ok "primary HAS a manifest → correctly refused, regardless of S3 state"
_should_release_manifestless_primary 0 0 "$OLD" "$FRESH" 1 \
  && bad "s3_manifest_ok=0 must NOT release" \
  || ok "S3 manifest object missing/unconfirmed → correctly spared"
_should_release_manifestless_primary 0 1 "$OLD" "$STALE" 1 \
  && bad "fingerprint OLDER than the primary's own mtime must NOT release (not yet fresher)" \
  || ok "stale fingerprint (older than primary) → correctly spared (expected, self-healing)"
_should_release_manifestless_primary 0 1 "$OLD" "$OLD" 1 \
  && bad "fingerprint EQUAL to primary mtime must NOT release (needs strictly newer)" \
  || ok "fingerprint equal to primary mtime → correctly spared (boundary)"
_should_release_manifestless_primary 0 1 "$OLD" "$FRESH" 0 \
  && bad "s3_closure_ok=0 must NOT release — S3 does not actually restore" \
  || ok "S3 closure NOT proven (S3 indeterminate or does not restore) → correctly spared"
_should_release_manifestless_primary 0 1 "" "$FRESH" 1 \
  && bad "empty old_mtime should fail closed" \
  || ok "empty old_mtime → fails closed"
_should_release_manifestless_primary 0 1 "$OLD" "" 1 \
  && bad "empty run_epoch should fail closed" \
  || ok "empty run_epoch → fails closed"
_should_release_manifestless_primary 0 1 "$OLD" abc 1 \
  && bad "non-numeric run_epoch should fail closed" \
  || ok "non-numeric run_epoch → fails closed"

# ga-qaa1k7: fp_status="failed" bypasses the freshness comparison (empty
# run_epoch and all) as long as manifest_ok + closure_ok still hold — but
# every OTHER gate (rule #2's has_manifest, s3_manifest_ok, s3_closure_ok)
# still applies exactly as before.
_should_release_manifestless_primary 0 1 "$OLD" "" 1 failed \
  && ok "fp_status=failed + closure ok + no local manifest → release even with NO run_epoch to compare (ga-qaa1k7)" \
  || bad "fp_status=failed should bypass the freshness check and release"
_should_release_manifestless_primary 0 1 "$OLD" "$STALE" 1 failed \
  && ok "fp_status=failed → release even when a (stale/irrelevant) run_epoch happens to be present too" \
  || bad "fp_status=failed should release regardless of a present run_epoch"
_should_release_manifestless_primary 0 1 "$OLD" "" 0 failed \
  && bad "fp_status=failed must NOT bypass s3_closure_ok=0 (closure NOT proven)" \
  || ok "fp_status=failed + S3 closure NOT proven → still correctly spared"
_should_release_manifestless_primary 0 0 "$OLD" "" 1 failed \
  && bad "fp_status=failed must NOT bypass s3_manifest_ok=0 (S3 manifest missing)" \
  || ok "fp_status=failed + S3 manifest object missing → still correctly spared"
_should_release_manifestless_primary 1 1 "$OLD" "" 1 failed \
  && bad "fp_status=failed must NEVER override rule #2 (has_manifest=1 — a VALID primary)" \
  || ok "fp_status=failed + primary HAS a manifest → still correctly refused (rule #2 wins)"
_should_release_manifestless_primary 0 1 "$OLD" "$STALE" 1 ok \
  && bad "fp_status=ok (explicit) must still enforce freshness — a stale run_epoch must not release" \
  || ok "fp_status=ok (explicit) + stale run_epoch → still correctly spared (failed is the ONLY bypass)"
_should_release_manifestless_primary 0 1 "$OLD" "" 1 absent \
  && bad "fp_status=absent (no entry at all) must NOT bypass freshness — falls through and fails closed" \
  || ok "fp_status=absent + no run_epoch → falls through to the freshness check and fails closed"

# ═══════════════════════════════════════════════════════════════════════════
# Part 1c (ga-qh8gkw): _release_manifestless_primary() — stubbed aws, real
# rm -rf against a throwaway fixture (same shape as dolt-backup-residue-
# reclaim.selftest.sh's own _reclaim_one_residue tests).
# ═══════════════════════════════════════════════════════════════════════════
echo ""
echo "── _release_manifestless_primary() — stubbed aws, real fixture (ga-qh8gkw) ──"

PRIMARY_ROOT="$LIB_SCRATCH/primary-root"

# mk_primary_scenario — (re)builds $PRIMARY_ROOT/hq as a manifest-LESS primary
# (some real bytes, no "manifest" file) with a fixed past mtime, and a fresh S3
# bucket ($FB/hq) holding a CLOSED backup (6 tables, all present) — i.e. by
# default the S3-only proof passes. A scenario that wants a broken S3 damages
# $FB/hq AFTER this returns, same convention as reset_lib_case above.
mk_primary_scenario() {
  rm -rf "${PRIMARY_ROOT:?}/hq" "${PRIMARY_ROOT:?}/hq.old" "${PRIMARY_ROOT:?}/hq.new" "$FB"
  mkdir -p "$PRIMARY_ROOT/hq"
  dd if=/dev/zero of="$PRIMARY_ROOT/hq/data.bin" bs=1024 count=900 >/dev/null 2>&1
  touch -t 202601010000 "$PRIMARY_ROOT/hq"   # fixed past mtime — 2026-01-01
  mkdir -p "$FB"; mk_backup_tables "$FB/hq" 6
  : > "$FAKE_AWS_CALLS"
  unset FAKE_S3_LIST_FAIL FAKE_S3_DRYRUN_FAIL FAKE_S3_UP_FAIL FAKE_S3_UP_NOOP \
        FAKE_AWS_FINGERPRINT_OK FAKE_AWS_MANIFEST_OK FAKE_FP_DB FAKE_FP_SIZE FAKE_FP_RUN_UTC
  FAKE_FP_DB=hq
}

_run_release() {
  : > "$LOG"
  BACKUP_ROOT="$PRIMARY_ROOT" \
  RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN="${TEST_DRY_RUN:-0}" \
    _release_manifestless_primary hq
}

# Scenario A: everything checks out (default mk_primary_scenario: S3 closed,
# fingerprint run_utc 2026-09-17 — well after the primary's 2026-01-01 mtime,
# manifest head-object ok by default) → the manifest-less primary is deleted.
mk_primary_scenario
_run_release
[ ! -e "$PRIMARY_ROOT/hq" ] && ok "scenario A (all checks pass): manifest-less primary actually DELETED" || bad "scenario A: primary should have been deleted"
grep -qF "PROVA S3-ONLY OK" "$LOG" && ok "scenario A: logged the S3-only proof" || bad "scenario A: missing the S3-only proof log line"
grep -qF "LIBERADA" "$LOG" && ok "scenario A: logged LIBERADA" || bad "scenario A: missing LIBERADA log line"

# Scenario B (ga-qh8gkw rule #2 — MANDATORY): the primary HAS a valid
# manifest. Must be refused UNCONDITIONALLY, even though S3 would verify fine.
mk_primary_scenario
mk_backup_tables "$PRIMARY_ROOT/hq" 3   # overwrite with a REAL manifest+tables
_run_release
[ -d "$PRIMARY_ROOT/hq" ] && [ -s "$PRIMARY_ROOT/hq/manifest" ] && ok "scenario B (primary HAS a manifest): STILL PRESENT, untouched — this path never touches a valid primary" || bad "scenario B: RULE #2 VIOLATED — a primary with a valid manifest was touched"
grep -qF "TEM manifest válido" "$LOG" && ok "scenario B: logged the exact refusal reason" || bad "scenario B: missing the has-manifest refusal reason"

# Scenario C: S3 closure proof fails (a table the S3 manifest names is
# missing from the bucket) — the bead's literal "S3 indeterminado → não
# libera" acceptance case, closure-proof variant.
mk_primary_scenario
s3_drop_table "$FB" hq 3
_run_release
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario C (S3 closure proof FAILS — a manifest table missing from the bucket): primary STILL PRESENT" || bad "scenario C: FAIL-CLOSED VIOLATED — primary deleted despite an unrestorable S3 copy"
grep -qF "SPARED" "$LOG" && ok "scenario C: logged SPARED" || bad "scenario C: missing SPARED log line"

# Scenario D: the S3 fingerprint fetch itself fails outright (network blip,
# bucket unreachable) — "S3 indeterminado", fingerprint variant.
mk_primary_scenario
: > "$LOG"
FAKE_AWS_FINGERPRINT_OK=0 BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario D (S3 fingerprint fetch fails outright): primary STILL PRESENT" || bad "scenario D: FAIL-CLOSED VIOLATED — primary deleted despite an unfetchable fingerprint"

# Scenario E: the manifest head-object probe fails (S3 says the object is not
# there even though the closure proof's own separate download would succeed).
mk_primary_scenario
: > "$LOG"
FAKE_AWS_MANIFEST_OK=0 BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario E (S3 manifest head-object probe FAILS): primary STILL PRESENT" || bad "scenario E: FAIL-CLOSED VIOLATED — primary deleted despite a failed manifest head-object probe"

# Scenario F: the fingerprint IS readable but is OLDER than the primary's own
# mtime — the S3-published state predates whatever last wrote this primary,
# so it cannot vouch for it yet. Expected/self-healing, not a hard error.
mk_primary_scenario
: > "$LOG"
FAKE_FP_RUN_UTC="2020-01-01T00:00:00Z" BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario F (fingerprint older than the primary): primary STILL PRESENT" || bad "scenario F: primary deleted despite a stale (pre-primary) fingerprint"

# Scenario G: DRY_RUN — every check passes, but nothing is actually deleted.
mk_primary_scenario
TEST_DRY_RUN=1 _run_release
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario G (DRY_RUN=1): primary STILL PRESENT" || bad "scenario G: DRY_RUN=1 should never delete"
grep -qF "DRY-RUN" "$LOG" && ok "scenario G: logged DRY-RUN" || bad "scenario G: missing DRY-RUN log line"

# Scenario H: a $db.old already exists from a prior cycle — refuse outright,
# never race with whatever produced that residue.
mk_primary_scenario
mkdir -p "$PRIMARY_ROOT/hq.old"
_run_release
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario H (hq.old already exists): primary STILL PRESENT — refused before even checking S3" || bad "scenario H: should have refused with hq.old present"
grep -qF "já existe" "$LOG" && ok "scenario H: logged the hq.old-exists refusal" || bad "scenario H: missing the hq.old-exists refusal reason"
rm -rf "$PRIMARY_ROOT/hq.old"

# Scenario I: no primary at all — clean no-op, no crash.
rm -rf "$PRIMARY_ROOT/hq"
: > "$LOG"
BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
grep -qF "nada a liberar" "$LOG" && ok "scenario I (no primary at all): clean no-op logged" || bad "scenario I: expected a 'nada a liberar' no-op log line"

# ── ga-qaa1k7 (continuation of ga-qh8gkw): a fingerprint marked "failed" (the
#    daily writer refused, e.g. disk pressure — hq's own real 28/09 case) must
#    no longer block release when the LIVE S3-only closure proof + manifest
#    head-object still hold on their own — reproduces the bead's literal
#    scenario (SPARED on the pre-fix HEAD, RELEASED after).
FAILED_META="$LIB_SCRATCH/seed-meta-failed.json"
cat > "$FAILED_META" <<'JSON'
{
  "run_utc": "2026-09-20T07:00:00Z",
  "databases": {
    "hq": {"status": "failed", "reason": "disco+s3", "last_ok_run_utc": "2026-09-27T07:40:36Z", "last_ok": null}
  }
}
JSON

# Scenario J: fingerprint "failed" but S3 closure + manifest still prove live
# → RELEASED even with no run_epoch to compare against the primary's mtime.
mk_primary_scenario
: > "$LOG"
FAKE_S3_META_SEED_FILE="$FAILED_META" BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ ! -e "$PRIMARY_ROOT/hq" ] && ok "scenario J (fingerprint 'failed', S3 closure+manifest live-proven): manifest-less primary actually DELETED (ga-qaa1k7)" || bad "scenario J: primary should have been deleted — a merely-failed writer run must not block a live S3-only proof"
grep -qF "fingerprint marcado 'failed'" "$LOG" && ok "scenario J: logged the failed-status bypass reason" || bad "scenario J: missing the failed-status bypass log line"
grep -qF "last_ok=2026-09-27T07:40:36Z" "$LOG" && ok "scenario J: logged the last_ok_run_utc detail carried by the failed fingerprint" || bad "scenario J: missing the last_ok detail in the log"

# Scenario K: fingerprint "failed" AND the S3 closure proof itself fails (a
# manifest table missing from the bucket) — the failed-status bypass must
# NEVER substitute for the closure proof, only for the freshness comparison.
mk_primary_scenario
s3_drop_table "$FB" hq 3
: > "$LOG"
FAKE_S3_META_SEED_FILE="$FAILED_META" BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ -d "$PRIMARY_ROOT/hq" ] && ok "scenario K (fingerprint 'failed' AND S3 closure proof fails): primary STILL PRESENT — the bypass never substitutes for the closure proof" || bad "scenario K: FAIL-CLOSED VIOLATED — primary deleted despite an unrestorable S3 copy"
grep -qF "SPARED" "$LOG" && ok "scenario K: logged SPARED" || bad "scenario K: missing SPARED log line"

# Scenario L (ga-qh8gkw rule #2, reaffirmed): a primary that HAS a valid local
# manifest is refused before the fingerprint is even read — a "failed"
# fingerprint must never change that outcome.
mk_primary_scenario
mk_backup_tables "$PRIMARY_ROOT/hq" 3   # overwrite with a REAL manifest+tables
: > "$LOG"
FAKE_S3_META_SEED_FILE="$FAILED_META" BACKUP_ROOT="$PRIMARY_ROOT" _release_manifestless_primary hq
[ -d "$PRIMARY_ROOT/hq" ] && [ -s "$PRIMARY_ROOT/hq/manifest" ] && ok "scenario L (primary HAS a manifest + fingerprint 'failed'): STILL PRESENT — rule #2 wins regardless of fingerprint status" || bad "scenario L: RULE #2 VIOLATED — a primary with a valid manifest was touched"
grep -qF "TEM manifest válido" "$LOG" && ok "scenario L: logged the exact refusal reason" || bad "scenario L: missing the has-manifest refusal reason"
rm -f "$FAILED_META"

# ═══════════════════════════════════════════════════════════════════════════
# Part 1d (ga-qh8gkw): _maybe_promote_new_after_primary_release() — stubbed
# dolt/gc/df, real restore-dir plumbing against a throwaway fixture.
# ═══════════════════════════════════════════════════════════════════════════
echo ""
echo "── _maybe_promote_new_after_primary_release() (ga-qh8gkw step 3) ──"

PROMOTE_CITY="$LIB_SCRATCH/promote-city"
# FAKE_DOLT_CALLS (ga-9d0o7k): every dolt call is appended here so a scenario can
# assert that a restore was — or, more importantly, was NOT — even attempted.
cat > "$LIB_SCRATCH/bin/dolt" <<'DOLTEOF'
#!/bin/bash
args="$*"
echo "dolt $args" >> "${FAKE_DOLT_CALLS:-/dev/null}"
case "$args" in
  *"backup restore"*)
    [ "${FAKE_RESTORE_FAIL:-0}" = "1" ] && exit 1
    verify_name="${@: -1}"
    mkdir -p "./$verify_name"
    echo marker > "./$verify_name/marker"
    exit 0
    ;;
  *"SELECT COUNT(*) FROM issues"*)
    [ "${FAKE_RESTORED_COUNT_UNREADABLE:-0}" = "1" ] && exit 0
    echo "| ${FAKE_RESTORED_COUNT:-50} |"
    ;;
  *dolt_branches*"'main'"*)
    printf 'hash\n%s\n' "${FAKE_RESTORED_HEAD:-}"
    ;;
  *) exit 0 ;;
esac
DOLTEOF
chmod +x "$LIB_SCRATCH/bin/dolt"
cat > "$LIB_SCRATCH/bin/gc" <<'GCEOF'
#!/bin/bash
echo "| ${FAKE_LIVE_COUNT:-50} |"
exit 0
GCEOF
chmod +x "$LIB_SCRATCH/bin/gc"
cat > "$LIB_SCRATCH/bin/df" <<'DFEOF'
#!/bin/bash
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "fake 1 1 ${FAKE_DF_FREE_KB:-999999} 1% /System/Volumes/Data"
DFEOF
chmod +x "$LIB_SCRATCH/bin/df"
# FAKE_LIVE_KB (ga-9d0o7k): overrides `du -sk` of the LIVE db dir only, so a
# scenario can present the real hq (~9GB) without writing 9GB. Every other du
# call (du -sh of the promoted dir, ...) is the real du.
cat > "$LIB_SCRATCH/bin/du" <<'DUEOF'
#!/bin/bash
if [ -n "${FAKE_LIVE_KB:-}" ] && [ "${1:-}" = "-sk" ] && [[ "${2:-}" == */.beads/dolt/* ]]; then
  printf '%s\t%s\n' "$FAKE_LIVE_KB" "$2"; exit 0
fi
exec /usr/bin/du "$@"
DUEOF
chmod +x "$LIB_SCRATCH/bin/du"

mk_promote_scenario() {   # a released primary (absent), a valid .new, a small live db
  rm -rf "$PRIMARY_ROOT" "$PROMOTE_CITY"
  mkdir -p "$PRIMARY_ROOT" "$PROMOTE_CITY/.beads/dolt/hq"
  dd if=/dev/zero of="$PROMOTE_CITY/.beads/dolt/hq/live.bin" bs=1024 count=1000 >/dev/null 2>&1
  mk_backup_tables "$PRIMARY_ROOT/hq.new" 4
}
# NOTIFY_CALLS_FILE_PROMOTE: this test's own scratch file for the fake notify
# below — never the real $NOTIFY. Without this override, notify_fail's $NOTIFY
# resolves to the REAL /Users/athos/.local/bin/notify (resolved once, at this
# whole file's Part-1 LIB-mode source, from an unset DOLT_BACKUP_RESIDUE_
# RECLAIM_NOTIFY) and scenario P3 below would fire an actual push notification.
NOTIFY_CALLS_FILE_PROMOTE="$LIB_SCRATCH/notify-calls-promote.log"
cat > "$LIB_SCRATCH/bin/notify" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$NOTIFY_CALLS_FILE_PROMOTE"
exit 0
STUB
chmod +x "$LIB_SCRATCH/bin/notify"

_run_promote() {
  (cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" DOLT_BIN=dolt GC_BIN=gc \
    NOTIFY="$LIB_SCRATCH/bin/notify" \
    BACKUP_ROOT="$PRIMARY_ROOT" CITY="$PROMOTE_CITY" LOW_DISK_MARGIN_PCT=120 \
    _maybe_promote_new_after_primary_release hq)
}

# ga-9d0o7k: "ample" now means ample ABOVE the Dolt operating floor + swap reserve
# (8192+4096MB by default = 12288MB) — the 1000KB live fixture leaves ~13.3GB free
# after a ~1MB restore (14000000KB = 13672MB free), comfortably over the reserve.
AMPLE_FREE_KB=14000000
DEFAULT_RESERVE_MB=$(( 8192 + 4096 ))   # RESEED_DOLT_FLOOR_MB + RESEED_SWAP_RESERVE_MB defaults

# Scenario P1: ample margin, restore succeeds with restored>=live → promoted.
mk_promote_scenario
: > "$LOG"
rm -f "$LIB_SCRATCH/s3-meta-uploaded.json"
FAKE_DF_FREE_KB=$AMPLE_FREE_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 _run_promote
[ -d "$PRIMARY_ROOT/hq" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "scenario P1 (ample margin, verified restore): hq.new PROMOTED to hq" || bad "scenario P1: expected hq.new promoted to hq"
grep -qF "PROMOVIDO" "$LOG" && ok "scenario P1: logged PROMOVIDO" || bad "scenario P1: missing PROMOVIDO log line"
# ga-ke5w2ie.29: what the promotion publishes is the head of the hq.new it just restored (that .new can be days old; the live db has moved on)
grep -qF "\"head\": \"$FAKE_RESTORED_HEAD\"" "$LIB_SCRATCH/s3-meta-uploaded.json" 2>/dev/null && ok "scenario P1: the fingerprint published after the promotion carries the restored head" || bad "scenario P1: the fingerprint published after the promotion has no head of the restored hq.new (got: $(tr -d '\n ' < "$LIB_SCRATCH/s3-meta-uploaded.json" 2>/dev/null | cut -c1-160))"

# Scenario P2: margin insufficient — leaves .new in place, logs why, never
# attempts a restore at all (this is the branch that actually fires today,
# per the Mayor's own measured numbers on ga-qh8gkw).
mk_promote_scenario
: > "$LOG"
FAKE_DF_FREE_KB=500 FAKE_LIVE_COUNT=50 _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ok "scenario P2 (margin insufficient): hq.new LEFT IN PLACE, hq not created" || bad "scenario P2: hq.new should have been left untouched"
grep -qF "margem insuficiente" "$LOG" && ok "scenario P2: logged the margin-insufficient reason" || bad "scenario P2: missing the margin-insufficient log line"

# Scenario P3: margin covers it, but the restore FAILS — must NOT promote, and
# must alarm (this is the "SEM BACKUP LOCAL" window the header warns about).
mk_promote_scenario
: > "$LOG"; : > "$NOTIFY_CALLS_FILE_PROMOTE"
FAKE_DF_FREE_KB=$AMPLE_FREE_KB FAKE_LIVE_COUNT=50 FAKE_RESTORE_FAIL=1 _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ok "scenario P3 (restore fails): hq.new LEFT IN PLACE, hq NOT created" || bad "scenario P3: hq.new should have been left untouched after a failed restore"
grep -qF "SEM BACKUP LOCAL" "$LOG" && ok "scenario P3: logged the SEM BACKUP LOCAL alarm" || bad "scenario P3: missing the SEM BACKUP LOCAL log line"
[ -s "$NOTIFY_CALLS_FILE_PROMOTE" ] && ok "scenario P3: notify_fail fired (real gap: primary already freed, new does not restore)" || bad "scenario P3: notify_fail should have fired"

# Scenario P4: no .new at all → clean no-op, no crash.
mk_promote_scenario
rm -rf "$PRIMARY_ROOT/hq.new"
: > "$LOG"
_run_promote
grep -qF "nada para promover" "$LOG" && ok "scenario P4 (no .new present): clean no-op logged" || bad "scenario P4: expected a 'nada para promover' no-op log line"

# ── ga-9d0o7k: the 29/09 05:25 incident. After releasing hq's primary the promote
#    step logged "livre 16758MB cobre a verificação (~10865MB)", restored hq.new
#    (~9GB) into hq_verify and took the disk to 4.4GB (dolt-disk-floor-guard
#    CRITICAL, below the 8GB Dolt operating floor). The old check only compared
#    free >= 120% of live; it reserved neither the Dolt floor nor the swap growth
#    (swap 3.4→5.3GB in one night, 28/09). These are the incident's own numbers.
LIVE_KB_0929=9271800     # ~9054MB live  → 120% = ~10865MB (the log's "~10865MB")
FREE_KB_0929=17160500    # 16758MB free  (the log's "livre 16758MB")
DOLT_CALLS="$LIB_SCRATCH/dolt-calls.log"

# Scenario P5 (the regression): the incident's numbers. The OLD 120% margin passes
# (16758 >= 10865) but a ~9054MB restore would leave ~7704MB free — under the
# 8192MB floor + 4096MB swap reserve. Must defer: hq.new untouched, NO restore.
# (On the pre-fix HEAD this scenario restores and promotes — that is the bug.)
mk_promote_scenario
: > "$LOG"; : > "$DOLT_CALLS"; : > "$NOTIFY_CALLS_FILE_PROMOTE"
FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$FREE_KB_0929 FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
  FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ok "scenario P5 (29/09 05:25 numbers): hq.new LEFT IN PLACE, hq not created" || bad "scenario P5: the restore would leave ~7.7GB free (< 8GB floor + 4GB swap reserve) — hq.new must not be promoted"
grep -qF "backup restore" "$DOLT_CALLS" && bad "scenario P5: a restore was ATTEMPTED — the whole point is that the ~9GB restore never starts" || ok "scenario P5: NO restore attempted (the disk never gets the ~9GB hit)"
grep -qF "adiado por disco" "$LOG" && ok "scenario P5: logged 'adiado por disco'" || bad "scenario P5: missing the 'adiado por disco' log line"
grep -qF "SEM BACKUP LOCAL" "$LOG" && bad "scenario P5: a deferral is not a failed restore — must not claim 'SEM BACKUP LOCAL'" || ok "scenario P5: deferral not dressed up as a restore failure"
[ -s "$NOTIFY_CALLS_FILE_PROMOTE" ] && bad "scenario P5: deferral must not fire notify_fail (same as the old margin-insufficient branch)" || ok "scenario P5: no notify_fail on a plain deferral"

# Scenario P6: the boundary, to the KB. Restoring (RESTORE_COPY_PCT=100 → 9271800KB)
# must leave >= floor+swap = (8192+4096)*1024 = 12582912KB; free = 21854712KB is
# exactly enough (>=), one KB less is not.
BOUND_KB=$(( LIVE_KB_0929 + DEFAULT_RESERVE_MB * 1024 ))
mk_promote_scenario
: > "$LOG"; : > "$DOLT_CALLS"
FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$BOUND_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
  FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
[ -d "$PRIMARY_ROOT/hq" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "scenario P6a (free-after-restore == floor+swap exactly): PROMOTED (boundary is >=)" || bad "scenario P6a: exactly floor+swap left after the restore is enough — should promote"
mk_promote_scenario
: > "$LOG"; : > "$DOLT_CALLS"
FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$(( BOUND_KB - 1 )) FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
  FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && ok "scenario P6b (one KB under floor+swap): deferred, no restore" || bad "scenario P6b: one KB short of floor+swap must defer without restoring"

# Scenario P6c (calibration of the swap-reserve DEFAULT): the one measured incident
# took the disk down ~12250MB (16758MB free -> ~4,4GiB) for a ~9054MB live db, i.e.
# ~3200MB MORE than the restore itself. A disk with free just above live + 8192 +
# 2048 MB passes a 2048MB swap reserve yet, by that same observed consumption, would
# land near 7GB -- under the 8GB floor. The default reserve is 4096MB so this defers;
# the knob still works (RESEED_SWAP_RESERVE_MB=2048 lets the same disk through).
CALIB_KB=$(( LIVE_KB_0929 + (8192 + 2048) * 1024 + 1024 ))
mk_promote_scenario
: > "$LOG"; : > "$DOLT_CALLS"
FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$CALIB_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
  FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && grep -qF "adiado por disco" "$LOG" \
  && ok "scenario P6c (free = live + floor + 2048MB swap, default reserve 4096MB): deferred, no restore" \
  || bad "scenario P6c: a disk that a 2048MB swap reserve would let through, but that the observed 12.2GB consumption would drop under the floor, must defer by default"
mk_promote_scenario
: > "$LOG"
SWAP_RESERVE_MB=2048 FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$CALIB_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 _run_promote
[ -d "$PRIMARY_ROOT/hq" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "scenario P6c: the same disk with RESEED_SWAP_RESERVE_MB=2048 promotes — the default is the only thing that deferred it" || bad "scenario P6c: the swap-reserve knob must still override the default"

# Scenario P7: the reserve is what blocked P5 — same disk, knobs at 0 → promotes.
# Also proves RESEED_DOLT_FLOOR_MB / RESEED_SWAP_RESERVE_MB are the wired knobs.
mk_promote_scenario
: > "$LOG"
DOLT_OP_FLOOR_MB=0 SWAP_RESERVE_MB=0 FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$FREE_KB_0929 \
  FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 _run_promote
[ -d "$PRIMARY_ROOT/hq" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "scenario P7 (floor/swap knobs at 0, P5's disk): PROMOTED — the reserve is what deferred P5" || bad "scenario P7: with floor=0 swap=0 the 29/09 disk should have promoted"

# Scenario P8: a garbage reserve knob must not read as "0 = no reserve" (three
# states: has / hasn't / can't tell — the third one is inert). Ample disk, so
# ONLY the unusable number can be what defers. All three knobs feed the check:
# the floor, the swap reserve and the restore-copy size. "9223372036854775807" is a
# plain digits-only number that is NOT usable: bash 3.2 wraps 64-bit arithmetic, so
# (10#9223372036854775807 + 2048) * 1024 = 2096128KB would read as a ~2GB reserve --
# the same "unusable number == no reserve" collapse, so the digit count is bounded.
for knob in DOLT_OP_FLOOR_MB SWAP_RESERVE_MB RESTORE_COPY_PCT; do
  for garbage in abc "" "-5" "8GB" "9223372036854775807"; do
    mk_promote_scenario
    : > "$LOG"; : > "$DOLT_CALLS"
    ( export "$knob=$garbage"; FAKE_DF_FREE_KB=99999999 FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
        FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote )
    [ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && grep -qF "adiado por disco" "$LOG" \
      && ok "scenario P8 ($knob='$garbage'): unusable number → deferred, no restore" \
      || bad "scenario P8: $knob='$garbage' must defer (inert), not be read as no-reserve"
  done
done

# Scenario P9: a MEASUREMENT that is not a plain number is "can't tell", not "enough".
# `[ abc -lt N ]` is rc 2, which an `if` reads as false, so an unchecked non-numeric
# df/du value falls through to the restore; and du's "abc" evaluates to 0 inside $(( )),
# i.e. a zero-size live db that "needs" nothing. Ample real disk, so ONLY the unreadable
# number can be what defers.
for what in free live; do
  mk_promote_scenario
  : > "$LOG"; : > "$DOLT_CALLS"
  if [ "$what" = free ]; then
    FAKE_DF_FREE_KB=abc FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
  else
    FAKE_LIVE_KB=abc FAKE_DF_FREE_KB=$AMPLE_FREE_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
  fi
  [ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && grep -qF "não consegui medir" "$LOG" \
    && ok "scenario P9 (df/du '$what' value is not a number): deferred, no restore, hq.new intact" \
    || bad "scenario P9: a non-numeric $what measurement must defer, not fall through to the restore"
done

# Scenario P10: RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1 is honored by the
# promotion too (the release honors it; an operator who set it expects nothing to
# change). Ample disk, so the dry-run switch is the only thing that stops the restore.
mk_promote_scenario
: > "$LOG"; : > "$DOLT_CALLS"
RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1 FAKE_DF_FREE_KB=$AMPLE_FREE_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
  FAKE_DOLT_CALLS="$DOLT_CALLS" _run_promote
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && grep -qF "DRY-RUN" "$LOG" && ! grep -qF "PROMOVIDO" "$LOG" \
  && ok "scenario P10 (DRY_RUN=1, ample disk): nothing restored or moved, log says DRY-RUN" \
  || bad "scenario P10: the promotion must honor RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1"

# ── ga-9d0o7k, second half: the promotion no longer rides along with the release.
#    Freeing the primary is cheap and safe; restoring ~9GB to verify hq.new is
#    expensive and risky — two steps, the second only on an explicit ask.
# mk_release_and_new_scenario — a released-able manifest-less primary (S3 proof
# passes, as mk_primary_scenario) PLUS a valid hq.new and a small live db, on a
# disk that is ample by every measure: on the pre-fix HEAD the release promotes
# hq.new by itself in this exact setup.
mk_release_and_new_scenario() {
  mk_primary_scenario
  rm -rf "$PROMOTE_CITY"; mkdir -p "$PROMOTE_CITY/.beads/dolt/hq"
  dd if=/dev/zero of="$PROMOTE_CITY/.beads/dolt/hq/live.bin" bs=1024 count=1000 >/dev/null 2>&1
  mk_backup_tables "$PRIMARY_ROOT/hq.new" 4
  : > "$DOLT_CALLS"
}
_run_release_chain() {   # [extra args for _release_manifestless_primary after the db]
  : > "$LOG"
  (cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" DOLT_BIN=dolt GC_BIN=gc \
    NOTIFY="$LIB_SCRATCH/bin/notify" FAKE_DOLT_CALLS="$DOLT_CALLS" \
    FAKE_DF_FREE_KB=$AMPLE_FREE_KB FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 \
    BACKUP_ROOT="$PRIMARY_ROOT" CITY="$PROMOTE_CITY" LOW_DISK_MARGIN_PCT=120 \
    RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=0 \
    _release_manifestless_primary hq "$@")
  RELEASE_RC=$?
}

# Scenario M1 (the default): release only. The primary is freed; hq.new is
# neither restored nor promoted, and the log says the promotion is a separate step.
mk_release_and_new_scenario
_run_release_chain
[ ! -e "$PRIMARY_ROOT/hq" ] && ok "scenario M1 (release, no flag): manifest-less primary DELETED as before" || bad "scenario M1: the release itself must still work"
[ -d "$PRIMARY_ROOT/hq.new" ] && ok "scenario M1: hq.new LEFT untouched — not promoted by the release" || bad "scenario M1: hq.new was consumed/moved — the release must not promote by default"
grep -qF "backup restore" "$DOLT_CALLS" && bad "scenario M1: a restore ran inside the release — the ~9GB step must not be embedded" || ok "scenario M1: NO restore inside the release"
grep -qF "PROMOVIDO" "$LOG" && bad "scenario M1: log says PROMOVIDO — promotion ran" || ok "scenario M1: no promotion logged"
grep -qF "passo SEPARADO" "$LOG" && grep -qF -- "--promote-new-after-release hq" "$LOG" && ok "scenario M1: log names the separate step and the command to run it" || bad "scenario M1: log must say the promotion is a SEPARATE step and how to run it"

# Scenario M2 (explicit flag): --promote restores the chained behavior on request.
mk_release_and_new_scenario
_run_release_chain --promote
[ -d "$PRIMARY_ROOT/hq" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "scenario M2 (--promote): release THEN promote — hq.new is now the primary" || bad "scenario M2: --promote must chain the promotion"
grep -qF "PROMOVIDO" "$LOG" && ok "scenario M2: logged PROMOVIDO" || bad "scenario M2: missing PROMOVIDO log line"

# Scenario M3 (--promote does not bypass the disk reserve): the incident's disk.
mk_release_and_new_scenario
: > "$LOG"
(cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" DOLT_BIN=dolt GC_BIN=gc NOTIFY="$LIB_SCRATCH/bin/notify" \
  FAKE_DOLT_CALLS="$DOLT_CALLS" FAKE_LIVE_KB=$LIVE_KB_0929 FAKE_DF_FREE_KB=$FREE_KB_0929 \
  BACKUP_ROOT="$PRIMARY_ROOT" CITY="$PROMOTE_CITY" LOW_DISK_MARGIN_PCT=120 \
  _release_manifestless_primary hq --promote)
[ ! -e "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && ! grep -qF "backup restore" "$DOLT_CALLS" && grep -qF "adiado por disco" "$LOG" \
  && ok "scenario M3 (--promote on the 29/09 disk): released, promotion deferred by the reserve, hq.new intact" \
  || bad "scenario M3: --promote must still honor the floor+swap reserve"

# Scenario M4 (fail closed on an unknown flag): nothing is deleted, rc != 0.
mk_release_and_new_scenario
_run_release_chain --promot
[ -d "$PRIMARY_ROOT/hq" ] && [ -d "$PRIMARY_ROOT/hq.new" ] && [ "$RELEASE_RC" -ne 0 ] && ok "scenario M4 (unknown flag '--promot'): nothing deleted, non-zero exit" || bad "scenario M4: an unknown flag must abort BEFORE deleting anything (rc=$RELEASE_RC)"

# ═══════════════════════════════════════════════════════════════════════════
# Part 1e (ga-bo08jp): _should_release_stale_new() + _release_stale_new() —
# frees a "<db>.new" staging that is OLDER than a valid primary and than a fresh,
# proven S3 copy. Stubbed aws / ps / df; the rm -rf is REAL, against a scratch
# fixture. hq.new (8.7 GB, 27/09, restore-verify timed out twice) had no tool
# that could free it: residue-reclaim globs *.old only, and the manifest-less
# path refuses a primary that HAS a manifest.
# ═══════════════════════════════════════════════════════════════════════════
echo ""
echo "── _should_release_stale_new() — pure gate (ga-bo08jp) ──"

if type _should_release_stale_new >/dev/null 2>&1 && type _release_stale_new >/dev/null 2>&1; then
  ok "_should_release_stale_new and _release_stale_new defined by lib-mode source"
else
  bad "_should_release_stale_new / _release_stale_new NOT defined — the mode does not exist yet"
fi

# args: new_mtime primary_mtime run_epoch now fp_max_age primary_ok s3_manifest_ok s3_closure_ok idle
gate() { _should_release_stale_new "$@" 2>/dev/null; }
GN=1000; GP=5000; GR=6000; GNOW=7000; GMAX=129600
gate $GN $GP $GR $GNOW $GMAX 1 1 1 1 && ok "gate: staging older than primary AND fingerprint, fingerprint fresh, all proofs 1, idle → release" || bad "gate: the all-good case must release"
gate $GP $GP $GR $GNOW $GMAX 1 1 1 1 && bad "gate: staging mtime == primary mtime released (must be STRICTLY older)" || ok "gate: staging as new as the primary → keep"
gate 5500 $GP $GR $GNOW $GMAX 1 1 1 1 && bad "gate: staging NEWER than the primary released (it may be the freshest copy / a build in progress)" || ok "gate: staging newer than the primary → keep"
gate $GR $GP $GR $GNOW $GMAX 1 1 1 1 && bad "gate: staging mtime == fingerprint run released (must be STRICTLY older)" || ok "gate: fingerprint not newer than the staging → keep"
gate $GN $GP 900 $GNOW $GMAX 1 1 1 1 && bad "gate: fingerprint OLDER than the staging released" || ok "gate: fingerprint older than the staging → keep"
gate $GN $GP $GR $(( GR + GMAX + 1 )) $GMAX 1 1 1 1 && bad "gate: fingerprint older than the max age released" || ok "gate: fingerprint stale (age > max) → keep"
gate $GN $GP $GR $(( GR + GMAX )) $GMAX 1 1 1 1 && ok "gate: fingerprint exactly at the max age → still fresh" || bad "gate: age == max must still count as fresh"
gate $GN $GP $GR $(( GR - 1 )) $GMAX 1 1 1 1 && bad "gate: fingerprint from the FUTURE released (clock says now < run_epoch)" || ok "gate: fingerprint newer than 'now' → keep (fail closed on a clock that disagrees)"
for pos in 6 7 8 9; do
  for v in 0 "" x 2; do
    args=($GN $GP $GR $GNOW $GMAX 1 1 1 1); args[$((pos-1))]="$v"
    gate "${args[@]}" && bad "gate: arg $pos='$v' released (only a literal 1 is proof)" || ok "gate: arg $pos='$v' → keep"
  done
done
for pos in 1 2 3 4 5; do
  for v in "" abc -5 1.5; do
    args=($GN $GP $GR $GNOW $GMAX 1 1 1 1); args[$((pos-1))]="$v"
    gate "${args[@]}" && bad "gate: numeric arg $pos='$v' released" || ok "gate: numeric arg $pos='$v' → keep (fail closed)"
  done
done
gate && bad "gate: no args released" || ok "gate: no args → keep"

echo ""
echo "── _release_stale_new() — stubbed aws/ps/df, real rm against a scratch fixture (ga-bo08jp) ──"

PRIMARY_ROOT="$LIB_SCRATCH/stale-root"
STALE_LOCKDIR="$LIB_SCRATCH/no-such-backup.lock.d"
ago_iso()   { date -u -v-"$1"S +%Y-%m-%dT%H:%M:%SZ; }        # <secs ago> → ISO UTC
ago_touch() { date -v-"$1"S +%Y%m%d%H%M.%S; }                  # <secs ago> → touch -t
set_tree_mtime() { local t; t="$(ago_touch "$2")"; find "$1" -exec touch -t "$t" {} +; }   # <dir> <secs ago>

cat > "$LIB_SCRATCH/bin/ps-stub" <<'PSEOF'
#!/bin/bash
# `ps -axo pid=,ppid=,command=` stand-in. FAKE_PS_OUT adds lines; FAKE_PS_FAIL=1
# fails; FAKE_PS_EMPTY=1 prints nothing (a real ps always lists at least launchd).
[ "${FAKE_PS_FAIL:-0}" = "1" ] && exit 1
[ "${FAKE_PS_EMPTY:-0}" = "1" ] && exit 0
[ -n "${FAKE_PS_OUT:-}" ] && printf '%s\n' "$FAKE_PS_OUT"
printf '%s\n' "    1     0 /sbin/launchd" "  501     1 /usr/bin/some-harmless-daemon --flag"
exit 0
PSEOF
chmod +x "$LIB_SCRATCH/bin/ps-stub"

# A fingerprint whose hq entry is marked FAILED (the daily writer refused) but whose
# top-level run_utc is fresh — if the code ignored "status" it would pass this.
STALE_FAILED_META="$LIB_SCRATCH/seed-meta-stale-failed.json"
cat > "$STALE_FAILED_META" <<JSON
{"run_utc": "$(ago_iso 3600)", "databases": {"hq": {"status": "failed", "reason": "disco+s3", "last_ok_run_utc": "2026-09-27T07:40:36Z"}}}
JSON

# mk_stalenew_scenario — primary hq (valid closure, written 3h ago); staging hq.new
# (written 2 DAYS ago, 4 tables, some bytes); a sibling other.new that must never
# be touched; S3 holds a closed copy of hq; the fingerprint was published 1h ago.
mk_stalenew_scenario() {
  chmod -R u+w "$PRIMARY_ROOT" 2>/dev/null
  rm -rf "${PRIMARY_ROOT:?}" "$FB" "$STALE_LOCKDIR"
  mkdir -p "$PRIMARY_ROOT" "$FB"
  mk_backup_tables "$PRIMARY_ROOT/hq" 6
  dd if=/dev/zero of="$PRIMARY_ROOT/hq/data.bin" bs=1024 count=900 >/dev/null 2>&1
  mk_backup_tables "$PRIMARY_ROOT/hq.new" 4
  dd if=/dev/zero of="$PRIMARY_ROOT/hq.new/data.bin" bs=1024 count=500 >/dev/null 2>&1
  mk_backup_tables "$PRIMARY_ROOT/other.new" 2
  mk_backup_tables "$FB/hq" 6
  set_tree_mtime "$PRIMARY_ROOT/hq" 10800
  set_tree_mtime "$PRIMARY_ROOT/hq.new" 172800
  set_tree_mtime "$PRIMARY_ROOT/other.new" 172800
  : > "$FAKE_AWS_CALLS"
  unset FAKE_S3_LIST_FAIL FAKE_S3_DRYRUN_FAIL FAKE_S3_UP_FAIL FAKE_S3_UP_NOOP FAKE_AWS_FINGERPRINT_OK \
        FAKE_AWS_MANIFEST_OK FAKE_FP_SIZE FAKE_S3_META_SEED_FILE FAKE_PS_OUT FAKE_PS_FAIL FAKE_PS_EMPTY TEST_DRY_RUN
  export FAKE_FP_DB=hq FAKE_FP_RUN_UTC
  FAKE_FP_RUN_UTC="$(ago_iso 3600)"
}

_run_stale_new() {   # [db] — rc of _release_stale_new; subshell so a bad implementation cannot kill the harness
  (cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" \
    BACKUP_ROOT="$PRIMARY_ROOT" NOTIFY="$LIB_SCRATCH/bin/notify" \
    RESEED_PS_BIN="$LIB_SCRATCH/bin/ps-stub" \
    RESEED_S3_BACKUP_LOCKDIR="$STALE_LOCKDIR" \
    RESEED_RELEASE_STALE_NEW_DRY_RUN="${TEST_DRY_RUN:-0}" \
    _release_stale_new "$@") >/dev/null 2>&1
}
stale_untouched() {   # primary dir (its payload file — S2 removes its manifest ON PURPOSE), sibling and bucket intact
  [ -f "$PRIMARY_ROOT/hq/data.bin" ] \
    && [ -s "$PRIMARY_ROOT/other.new/manifest" ] && [ -s "$FB/hq/manifest" ]
}
kept() {   # <label> <log-substring> — hq.new still fully there, everything else intact, and the log says why
  if [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ -f "$PRIMARY_ROOT/hq.new/data.bin" ] && stale_untouched; then
    ok "$1: hq.new KEPT, primary/sibling/bucket intact"
  else
    bad "$1: FAIL-CLOSED VIOLATED — hq.new was (partly) deleted, or something else was touched"
  fi
  if grep -qF "SPARED" "$LOG" && grep -qF "$2" "$LOG"; then ok "$1: logged SPARED with '$2'"; else bad "$1: log lacks SPARED / '$2' — $(tr '\n' '|' < "$LOG" | cut -c1-260)"; fi
}

# S1: every proof holds → the tool deletes hq.new and nothing else.
mk_stalenew_scenario; : > "$LOG"
_run_stale_new hq; rc=$?
[ "$rc" -eq 0 ] && ok "S1 (all proofs hold): rc 0" || bad "S1: rc=$rc"
[ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "S1: hq.new actually DELETED" || bad "S1: hq.new should have been deleted"
stale_untouched && ok "S1: primary hq, sibling other.new and the S3 bucket untouched" || bad "S1: something besides hq.new was touched"
grep -qF "PROVA OK" "$LOG" && ok "S1: logged the proof (PROVA OK)" || bad "S1: missing PROVA OK line"
grep -qF "LIBERADA" "$LOG" && ok "S1: logged LIBERADA" || bad "S1: missing LIBERADA line"
grep -qF "du antes=" "$LOG" && grep -qF "df livre antes=" "$LOG" && ok "S1: logged du and df before/after (the bead's required evidence)" || bad "S1: log lacks du/df antes/depois"
grep -qE 's3 sync|s3 rm|delete-object|--delete' "$FAKE_AWS_CALLS" && bad "S1: the tool MUTATED S3 (sync/rm/delete)" || ok "S1: the tool made only read calls to S3"

# S2/S3: the primary is not a valid backup → hq.new might be the only copy of anything → keep.
mk_stalenew_scenario; rm -f "$PRIMARY_ROOT/hq/manifest"; : > "$LOG"; _run_stale_new hq
kept "S2 (primary has NO manifest)" "primary_ok=0"
mk_stalenew_scenario; rm -f "$PRIMARY_ROOT/hq/$(tid 2).darc"; : > "$LOG"; _run_stale_new hq
kept "S3 (primary manifest names a table missing locally)" "primary_ok=0"

# S4/S5/S6/S7: S3 not proven → keep.
mk_stalenew_scenario; s3_drop_table "$FB" hq 3; : > "$LOG"; _run_stale_new hq
kept "S4 (S3 manifest names a table missing from the bucket)" "s3_closure_ok=0"
mk_stalenew_scenario; export FAKE_AWS_MANIFEST_OK=0; : > "$LOG"; _run_stale_new hq
kept "S5 (S3 manifest head-object fails)" "s3_manifest_ok=0"
mk_stalenew_scenario; export FAKE_AWS_FINGERPRINT_OK=0; : > "$LOG"; _run_stale_new hq
kept "S6 (fingerprint cannot be fetched — unknown is not fresh)" "SPARED"
mk_stalenew_scenario; export FAKE_S3_META_SEED_FILE="$STALE_FAILED_META"; : > "$LOG"; _run_stale_new hq
kept "S7 (fingerprint marks hq FAILED — here, unlike the manifest-less primary, that is NOT proof)" "fingerprint_state=failed"

# S8/S9/S10/S11: the age relations.
mk_stalenew_scenario; FAKE_FP_RUN_UTC="$(ago_iso 432000)"; : > "$LOG"; _run_stale_new hq
kept "S8 (fingerprint 5 days old, staging 2 days old: S3 proof predates the staging)" "SPARED"
mk_stalenew_scenario; set_tree_mtime "$PRIMARY_ROOT/hq" 3600; set_tree_mtime "$PRIMARY_ROOT/hq.new" 18000; FAKE_FP_RUN_UTC="$(ago_iso 36000)"; : > "$LOG"; _run_stale_new hq
kept "S8b (fingerprint FRESH at 10h but OLDER than the staging's 5h: the S3 proof predates the staging, so it cannot vouch for it)" "SPARED"
mk_stalenew_scenario; set_tree_mtime "$PRIMARY_ROOT/hq.new" 432000; FAKE_FP_RUN_UTC="$(ago_iso 259200)"; : > "$LOG"; _run_stale_new hq
kept "S9 (fingerprint newer than the staging but 3 days old > 36h)" "SPARED"
mk_stalenew_scenario; set_tree_mtime "$PRIMARY_ROOT/hq.new" 3600; FAKE_FP_RUN_UTC="$(ago_iso 1800)"; : > "$LOG"; _run_stale_new hq
kept "S10 (staging written 1h ago, NEWER than the primary's 3h)" "SPARED"
mk_stalenew_scenario; touch "$PRIMARY_ROOT/hq.new/$(tid 1)"; : > "$LOG"; _run_stale_new hq
kept "S11 (dir mtime is old but a file INSIDE hq.new was just written — a build in progress)" "SPARED"

# S12–S17: the backup/restore must not be running (unknown counts as running).
mk_stalenew_scenario; mkdir -p "$STALE_LOCKDIR"; : > "$LOG"; _run_stale_new hq
kept "S12 (nightly dolt-s3-backup single-instance lock present)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4242 1 /bin/bash /x/scripts/dolt-s3-backup.sh"; : > "$LOG"; _run_stale_new hq
kept "S13 (dolt-s3-backup.sh is running)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4243 1 /bin/bash /x/scripts/dolt-backup-reseed.sh hq"; : > "$LOG"; _run_stale_new hq
kept "S14 (another dolt-backup-reseed.sh is running)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4244 1 /bin/bash /x/scripts/dolt-restore-verify.sh"; : > "$LOG"; _run_stale_new hq
kept "S15 (dolt-restore-verify.sh is running)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4245 4244 timeout 1800 dolt backup restore file://$PRIMARY_ROOT/hq.new hq_verify"; : > "$LOG"; _run_stale_new hq
kept "S16 (a process has hq.new open — a restore of it)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_FAIL=1; : > "$LOG"; _run_stale_new hq
kept "S17a (ps fails: whether a backup runs is UNKNOWN)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_EMPTY=1; : > "$LOG"; _run_stale_new hq
kept "S17b (ps lists nothing at all — not a believable idle)" "idle=0"

# S18: this very invocation (and the shell that launched it) mention the reseed script; they are NOT "another run".
mk_stalenew_scenario; : > "$LOG"
export FAKE_PS_OUT="$(printf '%s\n%s' "$$ $PPID /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq" "$PPID 1 /bin/zsh -c bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq")"
_run_stale_new hq
[ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "S18 (only this process and its launching shell mention the script): still RELEASED — self is not 'another run'" || bad "S18: the tool refused because of its own command line"

# S18b: bash forks a subshell for every $(...) and ps lists it with the SAME command
# line as the script — a DESCENDANT of this process, not "another run". Found by the
# first real-environment dry run (busy: <pid> bash dolt-backup-reseed.sh --release-stale-new hq),
# which the stubbed S18 above (self + ancestors only) could not see.
mk_stalenew_scenario; : > "$LOG"
export FAKE_PS_OUT="$(printf '%s\n%s\n%s\n%s' \
  "$$ $PPID /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq" \
  "9101 $$ /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq" \
  "9102 9101 /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq" \
  "9103 9102 timeout 20 aws s3 cp s3://b/hq/manifest /tmp/x")"
_run_stale_new hq
[ ! -e "$PRIMARY_ROOT/hq.new" ] && ok "S18b (this run's own subshells and grandchildren carry the same command line): still RELEASED" || bad "S18b: the tool refused because of its own subshell (a descendant of \$\$) — it can never release for real"
# …but a look-alike that is NOT ours (parent is launchd, not this run) still blocks.
mk_stalenew_scenario; : > "$LOG"
export FAKE_PS_OUT="$(printf '%s\n%s' \
  "$$ $PPID /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq" \
  "9201 1 /bin/bash /x/scripts/dolt-backup-reseed.sh --release-stale-new hq")"
_run_stale_new hq
kept "S18c (an identical-looking command whose parent is NOT this run = a different, concurrent run)" "idle=0"

# S19: dry run proves but deletes nothing.
mk_stalenew_scenario; export TEST_DRY_RUN=1; : > "$LOG"; _run_stale_new hq
if [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && stale_untouched; then ok "S19 (DRY_RUN=1): nothing deleted"; else bad "S19: DRY_RUN=1 deleted something"; fi
grep -qF "PROVA OK" "$LOG" && grep -qF "DRY-RUN" "$LOG" && ok "S19: still logs the proof, then DRY-RUN" || bad "S19: expected PROVA OK + DRY-RUN in the log"
unset TEST_DRY_RUN

# S20: nothing to release is a clean no-op.
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new"; : > "$LOG"; _run_stale_new hq; rc=$?
[ "$rc" -eq 0 ] && grep -qF "nada a liberar" "$LOG" && ok "S20 (no hq.new): rc 0, 'nada a liberar' logged" || bad "S20: expected rc 0 and 'nada a liberar' (rc=$rc)"

# S21: a symlink named hq.new is never followed or removed by this path.
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new"; mkdir -p "$LIB_SCRATCH/elsewhere"; echo keep > "$LIB_SCRATCH/elsewhere/precious"
ln -s "$LIB_SCRATCH/elsewhere" "$PRIMARY_ROOT/hq.new"
touch -h -t "$(ago_touch 172800)" "$PRIMARY_ROOT/hq.new"   # old link mtime: every OTHER gate passes, so only the symlink guard stands in the way
: > "$LOG"; _run_stale_new hq
if [ -L "$PRIMARY_ROOT/hq.new" ] && [ -f "$LIB_SCRATCH/elsewhere/precious" ]; then ok "S21 (hq.new is a symlink): link and target untouched"; else bad "S21: a symlink hq.new was removed/followed"; fi
grep -qF "RECUSANDO" "$LOG" && ok "S21: logged RECUSANDO" || bad "S21: missing RECUSANDO"
rm -rf "$LIB_SCRATCH/elsewhere"

# S22: db names that could steer the rm elsewhere are refused outright.
for badname in "" "../hq" "hq/x" "a b" "hq.old" ".." "hq;x"; do
  mk_stalenew_scenario; : > "$LOG"
  _run_stale_new "$badname"; rc=$?
  if [ "$rc" -ne 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && stale_untouched; then ok "S22: db name '$badname' → rc=$rc, nothing deleted"; else bad "S22: db name '$badname' was not refused cleanly (rc=$rc)"; fi
done

# S23: a failing rm is a FAILURE, never reported as freed.
mk_stalenew_scenario; chmod 555 "$PRIMARY_ROOT"; : > "$LOG"; : > "$NOTIFY_CALLS_FILE_PROMOTE"; _run_stale_new hq; rc=$?
chmod 755 "$PRIMARY_ROOT"
if [ "$(id -u)" = "0" ]; then
  ok "S23 skipped (root ignores directory permissions)"
else
  [ "$rc" -ne 0 ] && ok "S23 (rm fails): rc=$rc, nonzero" || bad "S23: a failed rm returned 0"
  grep -qF "FALHA" "$LOG" && ! grep -qF "LIBERADA" "$LOG" && ok "S23: logged FALHA and did NOT claim LIBERADA" || bad "S23: log claims success or lacks FALHA"
  [ -s "$NOTIFY_CALLS_FILE_PROMOTE" ] && ok "S23: notify_fail fired (a delete that fails is a real anomaly)" || bad "S23: notify_fail should have fired"
fi

# ═══════════════════════════════════════════════════════════════════════════
# Part 1f (ga-m9wpnk): _retire_superseded_new() — a "<db>.new" left beside a VALID
# primary (both have a manifest, no .old) is RENAMED to .old so that
# dolt-backup-residue-reclaim.sh (the one deleter, with S3 proof) frees it. Measured
# 13/10: whatsapp_automation.new (1.5 GB) sat 30h beside a good primary while the disk
# was at Dolt's critical floor — swap-repair acts only when the PRIMARY lacks a manifest,
# residue-reclaim globs *.old only, --release-stale-new has no automatic caller.
# Same fixtures as Part 1e (stubbed ps; the rename is REAL, against a scratch tree).
# Nothing here may ever delete, and nothing here may touch S3.
# ═══════════════════════════════════════════════════════════════════════════
echo ""
echo "── _retire_superseded_new() — pure gate + dry-run vocabulary (ga-m9wpnk) ──"

if type _should_retire_superseded_new >/dev/null 2>&1 && type _retire_superseded_new >/dev/null 2>&1 \
   && type _retire_superseded_new_all >/dev/null 2>&1 && type _retire_dry_run_state >/dev/null 2>&1; then
  ok "_should_retire_superseded_new / _retire_superseded_new / _retire_superseded_new_all / _retire_dry_run_state defined by lib-mode source"
else
  bad "the retire-superseded-new functions are NOT defined — the mode does not exist yet"
fi

# args: primary_ok new_manifest_ok old_absent new_mtime primary_mtime idle
rgate() { _should_retire_superseded_new "$@" 2>/dev/null; }
rgate 1 1 1 1000 5000 1 && ok "retire gate: primary ok, .new has a manifest, no .old, .new older than the primary, idle → retire" || bad "retire gate: the all-good case must retire"
rgate 1 1 1 5000 5000 1 && bad "retire gate: .new mtime == primary mtime retired (must be STRICTLY older)" || ok "retire gate: .new as new as the primary → keep"
rgate 1 1 1 5001 5000 1 && bad "retire gate: .new NEWER than the primary retired (it may be the freshest copy)" || ok "retire gate: .new newer than the primary → keep"
for pos in 1 2 3 6; do
  for v in 0 "" x 2 " 1"; do
    args=(1 1 1 1000 5000 1); args[$((pos-1))]="$v"
    rgate "${args[@]}" && bad "retire gate: flag arg $pos='$v' retired (only a literal 1 is proof)" || ok "retire gate: flag arg $pos='$v' → keep"
  done
done
for pos in 4 5; do
  for v in "" abc -5 1.5; do
    args=(1 1 1 1000 5000 1); args[$((pos-1))]="$v"
    rgate "${args[@]}" && bad "retire gate: numeric arg $pos='$v' retired" || ok "retire gate: numeric arg $pos='$v' → keep (fail closed)"
  done
done
rgate && bad "retire gate: no args retired" || ok "retire gate: no args → keep"

# The dry-run switch: only an explicit opt-out acts. 'true' being DRY is the ga-p3ynfr lesson
# (a boolean-looking value must never fall through to ACT); an unknown word is named, not guessed.
_rd() { local got; got="$(_retire_dry_run_state "$2")"; [ "$got" = "$1" ] && ok "dry-run state '$2' → $got" || bad "dry-run state '$2': expected $1, got $got"; }
_rd ACT 0; _rd ACT no; _rd ACT false; _rd ACT off; _rd ACT FALSE
_rd DRY ""; _rd DRY 1; _rd DRY true; _rd DRY TRUE; _rd DRY yes; _rd DRY on
_rd UNRECOGNIZED sim; _rd UNRECOGNIZED 2; _rd UNRECOGNIZED " 1 "; _rd UNRECOGNIZED "0;x"; _rd UNRECOGNIZED nao
_rd_bad=0
for v in "" 1 true TRUE yes on sim 2 x " 1 " "1;rm" TrUe " 0" "0 " "false "; do
  [ "$(_retire_dry_run_state "$v")" = "ACT" ] && { bad "dry-run: ambiguous value '$v' resolved to ACT"; _rd_bad=1; }
done
[ "$_rd_bad" = "0" ] && ok "dry-run: no ambiguous value resolves to ACT"

echo ""
echo "── _retire_superseded_new() — real rename against a scratch fixture, stubbed ps (ga-m9wpnk) ──"

_run_retire() {   # [db] — rc of _retire_superseded_new; RETIRE_DRY unset → "0" (act), set (even '') is passed through
  (cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" \
    BACKUP_ROOT="${RETIRE_ROOT-$PRIMARY_ROOT}" NOTIFY="$LIB_SCRATCH/bin/notify" \
    RESEED_PS_BIN="$LIB_SCRATCH/bin/ps-stub" \
    RESEED_S3_BACKUP_LOCKDIR="$STALE_LOCKDIR" \
    RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN="${RETIRE_DRY-0}" \
    _retire_superseded_new "$@") >/dev/null 2>&1
}
_run_retire_all() {   # rc of _retire_superseded_new_all
  (cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" \
    BACKUP_ROOT="${RETIRE_ROOT-$PRIMARY_ROOT}" NOTIFY="$LIB_SCRATCH/bin/notify" \
    RESEED_PS_BIN="$LIB_SCRATCH/bin/ps-stub" \
    RESEED_S3_BACKUP_LOCKDIR="$STALE_LOCKDIR" \
    RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN="${RETIRE_DRY-0}" \
    _retire_superseded_new_all "$@") >/dev/null 2>&1
}
r_kept() {   # <label> <log-substring> [old_expected=0] — hq.new still fully there, nothing created/moved, the log says why
  if [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ -f "$PRIMARY_ROOT/hq.new/data.bin" ] \
     && [ -s "$PRIMARY_ROOT/other.new/manifest" ] && [ -s "$FB/hq/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old/hq.new" ]; then
    ok "$1: hq.new KEPT in place, sibling/bucket intact"
  else
    bad "$1: FAIL-CLOSED VIOLATED — hq.new was moved/deleted, or something else was touched"
  fi
  if [ "${3:-0}" = "0" ]; then
    [ ! -e "$PRIMARY_ROOT/hq.old" ] && [ ! -L "$PRIMARY_ROOT/hq.old" ] && ok "$1: no hq.old was created" || bad "$1: an hq.old appeared"
  fi
  if grep -qF "$2" "$LOG"; then ok "$1: logged '$2'"; else bad "$1: log lacks '$2' — $(tr '\n' '|' < "$LOG" | cut -c1-300)"; fi
}

# R1: every proof holds → hq.new is RENAMED to hq.old; nothing is deleted, nothing else is touched.
mk_stalenew_scenario; : > "$LOG"
R1_FILES="$(find "$PRIMARY_ROOT/hq.new" | wc -l | tr -d ' ')"
R1_MTIME="$(stat -f %m "$PRIMARY_ROOT/hq.new")"
_run_retire hq; rc=$?
[ "$rc" -eq 0 ] && ok "R1 (all proofs hold): rc 0" || bad "R1: rc=$rc"
[ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && ok "R1: hq.new is now hq.old (manifest there)" || bad "R1: hq.new was not renamed to hq.old"
[ "$(find "$PRIMARY_ROOT/hq.old" | wc -l | tr -d ' ')" = "$R1_FILES" ] && [ -f "$PRIMARY_ROOT/hq.old/data.bin" ] && [ -f "$PRIMARY_ROOT/hq.old/$(tid 1)" ] \
  && ok "R1: hq.old holds every one of the $R1_FILES entries hq.new had — RENAMED, nothing deleted" || bad "R1: hq.old does not hold what hq.new held"
[ "$(stat -f %m "$PRIMARY_ROOT/hq.old")" = "$R1_MTIME" ] && ok "R1: the directory mtime survived the rename (residue-reclaim's settle window is measured on it)" || bad "R1: the rename changed the directory mtime — the settle window would restart"
[ -f "$PRIMARY_ROOT/hq/data.bin" ] && [ -s "$PRIMARY_ROOT/other.new/manifest" ] && [ -s "$FB/hq/manifest" ] && ok "R1: primary hq, sibling other.new and the S3 bucket untouched" || bad "R1: something besides hq.new was touched"
[ ! -s "$FAKE_AWS_CALLS" ] && ok "R1: ZERO aws calls — the retire path is S3-free (the reclaim that deletes later does its own S3 proof)" || bad "R1: the retire path called aws: $(tr '\n' '|' < "$FAKE_AWS_CALLS" | cut -c1-200)"
grep -qF "PROVA OK" "$LOG" && grep -qF "APOSENTADO" "$LOG" && ok "R1: logged PROVA OK then APOSENTADO" || bad "R1: missing PROVA OK / APOSENTADO"
grep -qF "LIBERADA" "$LOG" && bad "R1: logged LIBERADA — a retire is not a release" || ok "R1: never claims to have freed anything"
# idempotent: a second run has nothing to do and changes nothing.
: > "$LOG"; _run_retire hq; rc=$?
[ "$rc" -eq 0 ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && grep -qF "nada a aposentar" "$LOG" && ok "R1b: second run → rc 0, 'nada a aposentar', hq.old untouched" || bad "R1b: second run misbehaved (rc=$rc)"

# R2: dry by default — anything but an explicit opt-out proves, logs, and renames NOTHING.
for v in "" 1 true TRUE yes on; do
  mk_stalenew_scenario; : > "$LOG"; RETIRE_DRY="$v" _run_retire hq; rc=$?
  r_kept "R2 (RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN='$v' → dry)" "DRY-RUN"
  [ "$rc" -eq 0 ] && grep -qF "PROVA OK" "$LOG" && ok "R2 ('$v'): rc 0 and the proof is still logged" || bad "R2 ('$v'): rc=$rc / no PROVA OK"
done
mk_stalenew_scenario; : > "$LOG"; RETIRE_DRY=sim _run_retire hq
r_kept "R2b (unrecognized value 'sim')" "não é reconhecido"
mk_stalenew_scenario; : > "$LOG"
(cd "$LIB_SCRATCH" && PATH="$LIB_SCRATCH/bin:$PATH" BACKUP_ROOT="$PRIMARY_ROOT" NOTIFY="$LIB_SCRATCH/bin/notify" RESEED_PS_BIN="$LIB_SCRATCH/bin/ps-stub" \
  RESEED_S3_BACKUP_LOCKDIR="$STALE_LOCKDIR"; unset RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN; _retire_superseded_new hq) >/dev/null 2>&1
r_kept "R2c (variable UNSET → dry: a caller that forgets the flag never acts)" "DRY-RUN"
for v in 0 no false off; do
  mk_stalenew_scenario; : > "$LOG"; RETIRE_DRY="$v" _run_retire hq
  [ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && ok "R2d (explicit opt-out '$v'): renamed" || bad "R2d: '$v' did not act"
done
unset RETIRE_DRY

# R3: a <db>.old already there (any kind) → never overwritten, never moved INTO. It belongs to the reclaim.
mk_stalenew_scenario; mkdir -p "$PRIMARY_ROOT/hq.old"; echo mine > "$PRIMARY_ROOT/hq.old/marker"; : > "$LOG"; _run_retire hq
r_kept "R3a (hq.old is a directory)" "old_absent=0" 1
[ "$(cat "$PRIMARY_ROOT/hq.old/marker" 2>/dev/null)" = "mine" ] && [ "$(ls "$PRIMARY_ROOT/hq.old" | wc -l | tr -d ' ')" = "1" ] && ok "R3a: the existing hq.old is byte-for-byte untouched (nothing moved into it)" || bad "R3a: the existing hq.old was modified"
mk_stalenew_scenario; mkdir -p "$LIB_SCRATCH/elsewhere"; echo keep > "$LIB_SCRATCH/elsewhere/precious"; ln -s "$LIB_SCRATCH/elsewhere" "$PRIMARY_ROOT/hq.old"; : > "$LOG"; _run_retire hq
r_kept "R3b (hq.old is a symlink)" "old_absent=0" 1
[ -f "$LIB_SCRATCH/elsewhere/precious" ] && [ ! -e "$LIB_SCRATCH/elsewhere/hq.new" ] && ok "R3b: the link target received nothing" || bad "R3b: something was moved through the symlink"
rm -f "$PRIMARY_ROOT/hq.old"; rm -rf "$LIB_SCRATCH/elsewhere"
mk_stalenew_scenario; ln -s "$LIB_SCRATCH/no-such-target" "$PRIMARY_ROOT/hq.old"; : > "$LOG"; _run_retire hq
r_kept "R3c (hq.old is a BROKEN symlink — [ -e ] alone would call it absent)" "old_absent=0" 1
rm -f "$PRIMARY_ROOT/hq.old"
mk_stalenew_scenario; echo file > "$PRIMARY_ROOT/hq.old"; : > "$LOG"; _run_retire hq
r_kept "R3d (hq.old is a plain file)" "old_absent=0" 1
rm -f "$PRIMARY_ROOT/hq.old"

# R4: the primary is not provably a good backup → hq.new may be the only copy that restores → keep.
mk_stalenew_scenario; rm -f "$PRIMARY_ROOT/hq/manifest"; : > "$LOG"; _run_retire hq
r_kept "R4a (primary has NO manifest)" "primary_ok=0"
mk_stalenew_scenario; rm -f "$PRIMARY_ROOT/hq/$(tid 2).darc"; : > "$LOG"; _run_retire hq
r_kept "R4b (primary manifest names a table that is gone — no local closure)" "primary_ok=0"
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq"; : > "$LOG"; _run_retire hq
r_kept "R4c (no primary at all)" "primary_ok=0"
mk_stalenew_scenario; mv "$PRIMARY_ROOT/hq" "$PRIMARY_ROOT/hq_real"; ln -s "$PRIMARY_ROOT/hq_real" "$PRIMARY_ROOT/hq"; : > "$LOG"; _run_retire hq
r_kept "R4d (primary is a symlink)" "primary_ok=0"
rm -rf "$PRIMARY_ROOT/hq_real"; rm -f "$PRIMARY_ROOT/hq"
mk_stalenew_scenario; : > "$PRIMARY_ROOT/hq/manifest"; : > "$LOG"; _run_retire hq
r_kept "R4e (primary manifest is empty)" "primary_ok=0"

# R5: the .new has no manifest → it is an interrupted build, not a superseded backup: not this path's case.
mk_stalenew_scenario; rm -f "$PRIMARY_ROOT/hq.new/manifest"; : > "$LOG"; _run_retire hq
if [ -f "$PRIMARY_ROOT/hq.new/data.bin" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ]; then ok "R5a (hq.new has no manifest): left where it is"; else bad "R5a: a manifest-less hq.new was moved"; fi
grep -qF "new_manifest_ok=0" "$LOG" && ok "R5a: logged new_manifest_ok=0" || bad "R5a: missing new_manifest_ok=0"
mk_stalenew_scenario; : > "$PRIMARY_ROOT/hq.new/manifest"; : > "$LOG"; _run_retire hq
if [ -f "$PRIMARY_ROOT/hq.new/data.bin" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ]; then ok "R5b (hq.new manifest is empty): left where it is"; else bad "R5b: an empty-manifest hq.new was moved"; fi

# R6: age — a .new that is as new as, or newer than, the primary may be the freshest copy / a build in progress.
mk_stalenew_scenario; set_tree_mtime "$PRIMARY_ROOT/hq.new" 3600; : > "$LOG"; _run_retire hq
r_kept "R6a (hq.new NEWER than the primary)" "new_manifest_ok=1"
mk_stalenew_scenario; set_tree_mtime "$PRIMARY_ROOT/hq" 7200; set_tree_mtime "$PRIMARY_ROOT/hq.new" 7200; : > "$LOG"; _run_retire hq
r_kept "R6b (same mtime as the primary — not STRICTLY older)" "SPARED"
mk_stalenew_scenario; touch "$PRIMARY_ROOT/hq.new/$(tid 1)"; : > "$LOG"; _run_retire hq
r_kept "R6c (the dir mtime is old but a file INSIDE hq.new was just written — a build in progress)" "SPARED"

# R7: the backup/restore must not be running (unknown counts as running).
mk_stalenew_scenario; mkdir -p "$STALE_LOCKDIR"; : > "$LOG"; _run_retire hq
r_kept "R7a (nightly dolt-s3-backup single-instance lock present)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4242 1 /bin/bash /x/scripts/dolt-s3-backup.sh"; : > "$LOG"; _run_retire hq
r_kept "R7b (dolt-s3-backup.sh is running)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4243 1 /bin/bash /x/scripts/dolt-backup-reseed.sh hq"; : > "$LOG"; _run_retire hq
r_kept "R7c (another dolt-backup-reseed.sh is running — it may be about to swap hq.new in)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4244 1 /bin/bash /x/scripts/dolt-restore-verify.sh"; : > "$LOG"; _run_retire hq
r_kept "R7d (dolt-restore-verify.sh is running)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="4245 4244 timeout 1800 dolt backup restore file://$PRIMARY_ROOT/hq.new hq_verify"; : > "$LOG"; _run_retire hq
r_kept "R7e (a process has hq.new open — a verification restore of it)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_FAIL=1; : > "$LOG"; _run_retire hq
r_kept "R7f (ps fails: whether a backup runs is UNKNOWN)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_EMPTY=1; : > "$LOG"; _run_retire hq
r_kept "R7g (ps lists nothing at all — not a believable idle)" "idle=0"
mk_stalenew_scenario; export FAKE_PS_OUT="$(printf '%s\n%s\n%s' \
  "$$ $PPID /bin/bash /x/scripts/dolt-backup-reseed.sh --retire-superseded-new --all" \
  "9101 $$ /bin/bash /x/scripts/dolt-backup-reseed.sh --retire-superseded-new --all" \
  "$PPID 1 /usr/bin/timeout 60 bash /x/scripts/dolt-backup-reseed.sh --retire-superseded-new --all")"; : > "$LOG"; _run_retire hq
[ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && ok "R7h (only this run, its subshell and its launcher mention the script): still RETIRED — self is not 'another run'" || bad "R7h: the retire refused because of its own command line (the guard would never be able to act)"
mk_stalenew_scenario; export FAKE_PS_OUT="$(printf '%s\n%s' \
  "$$ $PPID /bin/bash /x/scripts/dolt-backup-reseed.sh --retire-superseded-new --all" \
  "9201 1 /bin/bash /x/scripts/dolt-backup-reseed.sh hq")"; : > "$LOG"; _run_retire hq
r_kept "R7i (a look-alike whose parent is NOT this run = a concurrent reseed)" "idle=0"
unset FAKE_PS_OUT FAKE_PS_FAIL FAKE_PS_EMPTY

# R8: nothing / symlink / odd shapes.
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new"; : > "$LOG"; _run_retire hq; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && grep -qF "nada a aposentar" "$LOG" && ok "R8a (no hq.new): rc 0, 'nada a aposentar', no hq.old" || bad "R8a: expected a clean no-op (rc=$rc)"
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new"; mkdir -p "$LIB_SCRATCH/elsewhere"; echo keep > "$LIB_SCRATCH/elsewhere/precious"
ln -s "$LIB_SCRATCH/elsewhere" "$PRIMARY_ROOT/hq.new"; touch -h -t "$(ago_touch 172800)" "$PRIMARY_ROOT/hq.new"; : > "$LOG"; _run_retire hq
if [ -L "$PRIMARY_ROOT/hq.new" ] && [ -f "$LIB_SCRATCH/elsewhere/precious" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ]; then ok "R8b (hq.new is a symlink): link and target untouched, no hq.old"; else bad "R8b: a symlink hq.new was followed/moved"; fi
grep -qF "RECUSANDO" "$LOG" && ok "R8b: logged RECUSANDO" || bad "R8b: missing RECUSANDO"
rm -f "$PRIMARY_ROOT/hq.new"; rm -rf "$LIB_SCRATCH/elsewhere"
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new"; echo notadir > "$PRIMARY_ROOT/hq.new"; : > "$LOG"; _run_retire hq
if [ -f "$PRIMARY_ROOT/hq.new" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && grep -qF "RECUSANDO" "$LOG"; then ok "R8c (hq.new is a plain file): refused, untouched"; else bad "R8c: a plain-file hq.new was moved"; fi
for badname in "" "../hq" "hq/x" "a b" "hq.old" ".." "hq;x" "hq.new"; do
  mk_stalenew_scenario; : > "$LOG"
  _run_retire "$badname"; rc=$?
  if [ "$rc" -ne 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && stale_untouched; then ok "R8d: db name '$badname' → rc=$rc, nothing moved"; else bad "R8d: db name '$badname' was not refused cleanly (rc=$rc)"; fi
done
mk_stalenew_scenario; : > "$LOG"; RETIRE_ROOT="" _run_retire hq; rc=$?
[ "$rc" -ne 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && ok "R8e (BACKUP_ROOT empty): rc=$rc, nothing moved" || bad "R8e: an empty BACKUP_ROOT was not refused (rc=$rc)"

# R9: a failing rename is a FAILURE, never reported as retired.
mk_stalenew_scenario; chmod 555 "$PRIMARY_ROOT"; : > "$LOG"; : > "$NOTIFY_CALLS_FILE_PROMOTE"; _run_retire hq; rc=$?
chmod 755 "$PRIMARY_ROOT"
if [ "$(id -u)" = "0" ]; then
  ok "R9 skipped (root ignores directory permissions)"
else
  [ "$rc" -ne 0 ] && ok "R9 (mv fails): rc=$rc, nonzero" || bad "R9: a failed rename returned 0"
  grep -qF "FALHA" "$LOG" && ! grep -qF "APOSENTADO" "$LOG" && ok "R9: logged FALHA and did NOT claim APOSENTADO" || bad "R9: log claims success or lacks FALHA"
  [ -s "$NOTIFY_CALLS_FILE_PROMOTE" ] && ok "R9: notify_fail fired (a rename that fails is a real anomaly)" || bad "R9: notify_fail should have fired"
  [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && ok "R9: hq.new still in place" || bad "R9: hq.new vanished although the rename failed"
fi

echo ""
echo "── _retire_superseded_new_all() — the sweep the disk-floor guard runs (ga-m9wpnk) ──"
mk_sweep_scenario() {   # hq + dc each: valid primary, valid OLDER .new. other.new: no primary. a-b.new: odd name.
  mk_stalenew_scenario
  mk_backup_tables "$PRIMARY_ROOT/dc" 6;     mk_backup_tables "$PRIMARY_ROOT/dc.new" 4
  mk_backup_tables "$PRIMARY_ROOT/a-b" 6;    mk_backup_tables "$PRIMARY_ROOT/a-b.new" 4
  set_tree_mtime "$PRIMARY_ROOT/dc" 10800;   set_tree_mtime "$PRIMARY_ROOT/dc.new" 172800
  set_tree_mtime "$PRIMARY_ROOT/a-b" 10800;  set_tree_mtime "$PRIMARY_ROOT/a-b.new" 172800
}
mk_sweep_scenario; : > "$LOG"; _run_retire_all; rc=$?
[ "$rc" -eq 0 ] && ok "W1 (sweep): rc 0" || bad "W1: rc=$rc"
if [ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && [ ! -e "$PRIMARY_ROOT/dc.new" ] && [ -s "$PRIMARY_ROOT/dc.old/manifest" ]; then ok "W1: hq.new → hq.old AND dc.new → dc.old (every provable .new, not just the first)"; else bad "W1: the sweep did not retire both hq.new and dc.new"; fi
[ -s "$PRIMARY_ROOT/other.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/other.old" ] && ok "W1: other.new (no primary beside it) left alone" || bad "W1: other.new, which has no valid primary, was touched"
[ -s "$PRIMARY_ROOT/a-b.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/a-b.old" ] && grep -qF "ignorando" "$LOG" && ok "W1: 'a-b.new' (name outside [A-Za-z0-9_]) ignored with a log line, not a failure" || bad "W1: the odd-named dir was touched or not reported"
[ -f "$PRIMARY_ROOT/hq/data.bin" ] && [ -s "$PRIMARY_ROOT/dc/manifest" ] && [ -s "$FB/hq/manifest" ] && ok "W1: primaries and bucket untouched" || bad "W1: a primary or the bucket was touched"
: > "$LOG"; _run_retire_all; rc=$?
[ "$rc" -eq 0 ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && [ -s "$PRIMARY_ROOT/dc.old/manifest" ] && ok "W1b: a second sweep is a no-op (rc 0, both .old intact)" || bad "W1b: second sweep misbehaved (rc=$rc)"
mk_sweep_scenario; mkdir -p "$PRIMARY_ROOT/dc.old"; echo mine > "$PRIMARY_ROOT/dc.old/marker"; : > "$LOG"; _run_retire_all; rc=$?
[ -s "$PRIMARY_ROOT/hq.old/manifest" ] && [ -s "$PRIMARY_ROOT/dc.new/manifest" ] && [ "$(cat "$PRIMARY_ROOT/dc.old/marker")" = "mine" ] && ok "W2 (dc already has a .old): hq retired, dc.new kept, dc.old untouched — one db's refusal does not stop the others" || bad "W2: per-db isolation broken"
mk_sweep_scenario; : > "$LOG"; RETIRE_DRY=1 _run_retire_all; rc=$?
[ "$rc" -eq 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ -s "$PRIMARY_ROOT/dc.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && [ ! -e "$PRIMARY_ROOT/dc.old" ] && ok "W3 (sweep, DRY_RUN=1): nothing renamed" || bad "W3: a dry sweep renamed something"
unset RETIRE_DRY
mk_stalenew_scenario; rm -rf "$PRIMARY_ROOT/hq.new" "$PRIMARY_ROOT/other.new"; : > "$LOG"; _run_retire_all; rc=$?
[ "$rc" -eq 0 ] && grep -qF "nada a varrer" "$LOG" && ok "W4 (no *.new at all): rc 0, 'nada a varrer'" || bad "W4: expected a clean no-op (rc=$rc)"
: > "$LOG"; RETIRE_ROOT="$LIB_SCRATCH/no-such-root" _run_retire_all; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$LIB_SCRATCH/no-such-root" ] && grep -qF "não é um diretório legível" "$LOG" && ok "W5 (BACKUP_ROOT missing): rc=$rc — 'could not look' is NOT 'nothing to sweep'" || bad "W5: a missing BACKUP_ROOT was reported as an empty sweep (rc=$rc)"
: > "$LOG"; RETIRE_ROOT="" _run_retire_all; rc=$?
[ "$rc" -ne 0 ] && ok "W6 (BACKUP_ROOT empty): rc=$rc" || bad "W6: an empty BACKUP_ROOT was not refused"
mk_sweep_scenario; chmod 555 "$PRIMARY_ROOT"; : > "$LOG"; _run_retire_all; rc=$?
chmod 755 "$PRIMARY_ROOT"
if [ "$(id -u)" != "0" ]; then
  [ "$rc" -ne 0 ] && ok "W7 (every mv fails): the sweep's rc is nonzero (rc=$rc) — the guard sees the failure" || bad "W7: a sweep whose renames all failed returned 0"
fi

echo ""
echo "── --retire-superseded-new as a real subprocess (the form the disk-floor guard calls) (ga-m9wpnk) ──"
RET_CITY="$LIB_SCRATCH/retire-city"; RET_LOG="$LIB_SCRATCH/retire-cli.log"
mkdir -p "$RET_CITY/.gc/logs"
retire_cli() {   # <env assignments...> -- <args...> — runs the script for real; rc out, output in $LIB_SCRATCH/retire-cli.out
  local envs=() a
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  : > "$RET_LOG"
  env -i HOME="$LIB_SCRATCH" TMPDIR="$LIB_SCRATCH" PATH="$LIB_SCRATCH/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GC_CITY_PATH="$RET_CITY" GC_BACKUP_ARTIFACT_DIR="$PRIMARY_ROOT" RESEED_LOG="$RET_LOG" \
    RESEED_PS_BIN="$LIB_SCRATCH/bin/ps-stub" RESEED_S3_BACKUP_LOCKDIR="$STALE_LOCKDIR" \
    DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY=/usr/bin/true ${envs[@]+"${envs[@]}"} \
    timeout 60 /bin/bash "$SCRIPT" "$@" > "$LIB_SCRATCH/retire-cli.out" 2>&1
}
mk_stalenew_scenario; retire_cli -- --retire-superseded-new hq; rc=$?
if [ "$rc" -eq 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ] && grep -qF "DRY-RUN" "$RET_LOG"; then
  ok "C1 (no flag): the script run with --retire-superseded-new is DRY — proves, logs, renames nothing"
else bad "C1: the CLI mode without the flag acted or failed (rc=$rc): $(tail -3 "$RET_LOG" | tr '\n' '|')"; fi
mk_stalenew_scenario; retire_cli RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN=0 -- --retire-superseded-new hq; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && grep -qF "APOSENTADO" "$RET_LOG"; then
  ok "C2 (flag=0): hq.new → hq.old through the real entry point (and the ephemeral-db check, which sits later, did not swallow 'hq')"
else bad "C2: the CLI mode with the flag did not retire (rc=$rc): $(tail -3 "$RET_LOG" | tr '\n' '|')"; fi
mk_stalenew_scenario; retire_cli RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN=0 -- --retire-superseded-new --all; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$PRIMARY_ROOT/hq.new" ] && [ -s "$PRIMARY_ROOT/hq.old/manifest" ] && [ -s "$PRIMARY_ROOT/other.new/manifest" ]; then
  ok "C3 (--all, flag=0): sweep through the real entry point retires hq.new, leaves other.new"
else bad "C3: --all did not behave (rc=$rc): $(tail -3 "$RET_LOG" | tr '\n' '|')"; fi
mk_stalenew_scenario; retire_cli RESEED_RETIRE_SUPERSEDED_NEW_DRY_RUN=0 -- --retire-superseded-new; rc=$?
if [ "$rc" -ne 0 ] && [ -s "$PRIMARY_ROOT/hq.new/manifest" ] && [ ! -e "$PRIMARY_ROOT/hq.old" ]; then
  ok "C4 (no db and no --all): usage error, rc=$rc, nothing moved"
else bad "C4: a bare --retire-superseded-new did something (rc=$rc)"; fi

echo ""
echo "── drift-guard: the retire path can rename, never delete, and never touches S3 (ga-m9wpnk) ──"
RETIRE_BODY="$(awk '/^_retire_superseded_new\(\)/,/^\}/' "$SCRIPT"; awk '/^_retire_superseded_new_all\(\)/,/^\}/' "$SCRIPT")"
if [ -n "$RETIRE_BODY" ] && ! printf '%s\n' "$RETIRE_BODY" | grep -v '^[[:space:]]*#' | grep -qE '(^|[^[:alnum:]_.$-])(rm|rmdir|unlink|safe-clean)([[:space:]]|$)'; then
  ok "the retire functions contain no rm/rmdir/unlink — the one deleter stays dolt-backup-residue-reclaim.sh"
else
  bad "a delete command appeared in (or the retire functions vanished from) the retire path"
fi
N_RETIRE_MV=$(printf '%s\n' "$RETIRE_BODY" | grep -v '^[[:space:]]*#' | grep -cE '(^|[[:space:]])mv -- ')
if [ "$N_RETIRE_MV" -eq 1 ] && printf '%s\n' "$RETIRE_BODY" | grep -qF 'mv -- "$new_dir" "$old_dir"' && printf '%s\n' "$RETIRE_BODY" | grep -qF '"$BACKUP_ROOT"/*.new)'; then
  ok "the retire path has exactly one mv (new_dir → old_dir), behind a \"\$BACKUP_ROOT\"/*.new case guard"
else
  bad "expected exactly one 'mv -- \"\$new_dir\" \"\$old_dir\"' behind a case guard on \"\$BACKUP_ROOT\"/*.new (found $N_RETIRE_MV mv)"
fi
if ! printf '%s\n' "$RETIRE_BODY" | grep -v '^[[:space:]]*#' | grep -qE '\$AWS|s3api|aws s3|\$BUCKET'; then
  ok "the retire path makes no S3 call (the reclaim that deletes later does its own S3 proof)"
else
  bad "the retire path calls S3 — it should only rename; the S3 proof belongs to the reclaim"
fi
if printf '%s\n' "$RETIRE_BODY" | grep -qF '_s3proof_local_closure_ok "$primary_dir"' && printf '%s\n' "$RETIRE_BODY" | grep -qF '_stale_new_idle_state "$new_dir"'; then
  ok "the retire path takes the primary's local closure proof and the shared idle check (reused, not reimplemented)"
else
  bad "the retire path lost the primary closure proof or the idle check"
fi
N_HEAD_AFTER="$(grep -cF 's3api head-object' "$SCRIPT")"
[ "$N_HEAD_AFTER" -eq 2 ] && ok "head-object count in reseed is unchanged by the retire path (still 2)" || bad "head-object count changed ($N_HEAD_AFTER) — the retire path must not add an S3 probe"

unset FAKE_FP_RUN_UTC FAKE_FP_DB FAKE_PS_OUT FAKE_PS_FAIL FAKE_PS_EMPTY FAKE_AWS_MANIFEST_OK FAKE_AWS_FINGERPRINT_OK FAKE_S3_META_SEED_FILE
rm -f "$STALE_FAILED_META"

rm -rf "$LIB_SCRATCH" 2>/dev/null
unset FAKE_BUCKET_DIR FAKE_AWS_CALLS
# SERVIDOR_APOSENTADO_FILE (set at the top of Part 1) points INSIDE $LIB_SCRATCH, which was just deleted: from here on
# _publish_db_fingerprint finds "the marker's folder does not open" and refuses to publish, so no scenario of Parts 2 and 3 ever published
# (found while testing ga-ke5w2ie.29). A marker path whose folder exists and whose file does not is "no marker".
export SERVIDOR_APOSENTADO_FILE="${TMPDIR:-/tmp}/dolt-backup-reseed-selftest-sem-marcador.$$"

# ═══════════════════════════════════════════════════════════════════════════
# Part 2: full low-disk flow — real subprocess, stubbed dolt/gc/aws/df
# ═══════════════════════════════════════════════════════════════════════════
echo "── low-disk fallback end-to-end (ga-i99qsp) — stubbed dolt/gc/aws/df, real subprocess ──"

# setup_scenario <root> <live_mb> <old_backup_mb> <total_fake_disk_mb> — lays
# down a throwaway CITY under <root>: .beads/dolt/hq (live_mb of dummy data,
# doubling as _offline_backup_sync's clonefile source AND the dolt-config.yaml
# data_dir) and .dolt-backup/hq (old_backup_mb of dummy "bloated" backup).
# Also writes the fake dolt/gc/aws binaries and a fake df whose "available"
# column is (total_fake_disk_mb - real current usage under <root>) in KB —
# so free space naturally tracks whatever the script creates/deletes there.
setup_scenario() {
  local root="$1" live_mb="$2" old_mb="$3" total_mb="$4"
  mkdir -p "$root/city/.beads/dolt/hq" "$root/city/.dolt-backup/hq" "$root/bin" "$root/city/.gc/runtime/packs/dolt"
  dd if=/dev/zero of="$root/city/.beads/dolt/hq/live.bin" bs=1M count="$live_mb" >/dev/null 2>&1
  dd if=/dev/zero of="$root/city/.dolt-backup/hq/old-bloat.bin" bs=1M count="$old_mb" >/dev/null 2>&1

  cat > "$root/city/.gc/runtime/packs/dolt/dolt-config.yaml" <<CFG
data_dir: "$root/city/.beads/dolt"
listener:
  host: 127.0.0.1
  port: 52756
CFG

  local total_kb=$(( total_mb * 1024 ))
  cat > "$root/bin/df" <<DFEOF
#!/bin/bash
used_kb=\$(du -sk "$root/city" 2>/dev/null | awk '{print \$1}')
[ -n "\$used_kb" ] || used_kb=0
free_kb=\$(( $total_kb - used_kb ))
[ "\$free_kb" -lt 0 ] && free_kb=0
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "fake 1 1 \$free_kb 1% /System/Volumes/Data"
DFEOF
  chmod +x "$root/bin/df"

  # fake gc: only ever asked for LIVE_COUNT ("gc dolt sql -q ... issues").
  cat > "$root/bin/gc" <<'GCEOF'
#!/bin/bash
echo "| ${FAKE_LIVE_COUNT:-50} |"
exit 0
GCEOF
  chmod +x "$root/bin/gc"

  # fake dolt: services BOTH reseed.sh's own direct calls (backup restore,
  # sql -q COUNT) AND _offline_backup_sync's embedded-clone calls (--data-dir
  # ... sql -q "SELECT @@port", --data-dir ... backup sync-url).
  cat > "$root/bin/dolt" <<'DOLTEOF'
#!/bin/bash
args="$*"
case "$args" in
  *"SELECT @@port"*)
    echo "9999"
    ;;
  *"backup sync-url"*)
    [ "${FAKE_SYNC_URL_FAIL:-0}" = "1" ] && exit 1
    dest="${args##*file://}"
    mkdir -p "$dest"
    dd if=/dev/zero of="$dest/new-backup.bin" bs=1M count="${FAKE_NEW_BACKUP_MB:-10}" >/dev/null 2>&1
    exit 0
    ;;
  *"backup restore"*)
    [ "${FAKE_RESTORE_FAIL:-0}" = "1" ] && exit 1
    # ga-0m4fqu: FAKE_RESTORE_RC=<n> exits with exactly that status (124 = the `timeout
    # 1800` fired, 137 = OOM-kill); FAKE_RESTORE_SLEEP=<s> makes the restore take that
    # long, so a scenario can signal the reseed while it is verifying.
    [ -n "${FAKE_RESTORE_RC:-}" ] && exit "$FAKE_RESTORE_RC"
    [ -n "${FAKE_RESTORE_SLEEP:-}" ] && sleep "$FAKE_RESTORE_SLEEP"
    # invoked as: dolt backup restore file://<NEW_DIR> <verify_name>, cwd=$VERIFY_DIR
    verify_name="${@: -1}"
    mkdir -p "./$verify_name"
    echo marker > "./$verify_name/marker"
    exit 0
    ;;
  *"SELECT COUNT(*) FROM issues"*)
    if [ "${FAKE_RESTORED_COUNT_UNREADABLE:-0}" = "1" ]; then
      exit 0
    fi
    echo "| ${FAKE_RESTORED_COUNT:-50} |"
    ;;
  *dolt_branches*"'main'"*)
    printf 'hash\n%s\n' "${FAKE_RESTORED_HEAD:-}"
    ;;
  *) exit 0 ;;
esac
DOLTEOF
  chmod +x "$root/bin/dolt"

  # fake aws: the bucket-as-a-directory stub (write_fake_aws, defined above). Run
  # from $root (run_scenario cds there), so its ./bucket, ./aws-calls.log,
  # ./s3-sync.log and ./s3-meta-uploaded.json all land under $root.
  write_fake_aws "$root/bin/aws"

  # ga-gsnee8: the OLD backup dir is a realistic Dolt backup (a manifest naming 6
  # tables, all present) and the fake bucket already holds an identical copy — i.e.
  # by default S3 is HEALTHY (the pre-existing scenarios' "S3 proof passes"). A
  # scenario that wants a broken S3 damages $root/bucket/hq AFTER this returns.
  mk_backup_tables "$root/city/.dolt-backup/hq" 6
  mkdir -p "$root/bucket"
  cp -R "$root/city/.dolt-backup/hq" "$root/bucket/hq"
}

# run_scenario <root> [extra env assignments...] — invokes the real script as
# a subprocess against <root>'s scratch city, with the stub bin dir first on
# PATH. Sets $RC (exit code) and writes stdout+stderr to $root/out.log.
run_scenario() {
  local root="$1"; shift
  ( cd "$root" \
    && env "$@" PATH="$root/bin:$PATH" GC_CITY_PATH="$root/city" \
         RESEED_LOG="$root/city/reseed.log" \
         DOLT_BIN=dolt GC_BIN=gc \
         "$SCRIPT" hq > "$root/out.log" 2>&1 )
  RC=$?
}

city_used_kb() { du -sk "$1/city" 2>/dev/null | awk '{print $1}'; }

# ── Scenario 0: normal margin available → UNCHANGED behavior (regression guard) ──
ROOT0="/tmp/reseed-selftest-s0.$$"
setup_scenario "$ROOT0" 5 5 200   # live=5M old=5M, total=200M → plenty of margin (250%)
run_scenario "$ROOT0"
if [ "$RC" -eq 0 ]; then ok "scenario 0 (ample margin): exits 0"; else bad "scenario 0 (ample margin): expected exit 0, got $RC — $(tail -3 "$ROOT0/out.log")"; fi
if [ -d "$ROOT0/city/.dolt-backup/hq.old" ]; then ok "scenario 0: normal path still produces .old (unchanged behavior)"; else bad "scenario 0: expected .old to exist — normal path regressed"; fi
if grep -q "modo de baixo disco" "$ROOT0/out.log" 2>/dev/null; then bad "scenario 0: low-disk mode should NOT have activated with ample margin"; else ok "scenario 0: low-disk mode correctly not activated"; fi
rm -rf "$ROOT0" 2>/dev/null

# ── Scenario 1 (ACCEPTANCE #1): margin below 250% but S3 verified → staging
#    shrinks AND free space ends up HIGHER than before ──
ROOT1="/tmp/reseed-selftest-s1.$$"
setup_scenario "$ROOT1" 10 20 50   # live=10M old=20M(bloated) total=50M
FREE_BEFORE_KB=$(( 50*1024 - $(city_used_kb "$ROOT1") ))
run_scenario "$ROOT1" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_MANIFEST_OK=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M
if [ "$RC" -eq 0 ]; then ok "scenario 1 (low-disk, S3 verified): exits 0"; else bad "scenario 1: expected exit 0, got $RC — $(tail -5 "$ROOT1/out.log")"; fi
if grep -q "modo de baixo disco" "$ROOT1/out.log" 2>/dev/null; then ok "scenario 1: low-disk mode activated"; else bad "scenario 1: low-disk mode should have activated"; fi
# ga-ke5w2ie.29: the low-disk swap has its own call site of _publish_after_swap; it publishes the restored head too
grep -qF "\"head\": \"$FAKE_RESTORED_HEAD\"" "$ROOT1/s3-meta-uploaded.json" 2>/dev/null && ok "scenario 1: the low-disk swap published the head of the backup it restored" || bad "scenario 1: the fingerprint the low-disk swap published has no head of the restored backup (got: $(tr -d '\n ' < "$ROOT1/s3-meta-uploaded.json" 2>/dev/null | cut -c1-160))"
NEW_KB=$(du -sk "$ROOT1/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
OLD_KB_APPROX=$((20*1024))
if [ -n "$NEW_KB" ] && [ "$NEW_KB" -lt "$OLD_KB_APPROX" ]; then ok "scenario 1: staging shrunk (${NEW_KB}KB < old ${OLD_KB_APPROX}KB)"; else bad "scenario 1: staging should have shrunk, got ${NEW_KB:-?}KB"; fi
if [ -e "$ROOT1/city/.dolt-backup/hq.old" ]; then bad "scenario 1: low-disk path should NOT leave a .old (old was freed with S3 proof, not renamed)"; else ok "scenario 1: no .old residue left (freed proactively, not deferred)"; fi
FREE_AFTER_KB=$(( 50*1024 - $(city_used_kb "$ROOT1") ))
if [ "$FREE_AFTER_KB" -gt "$FREE_BEFORE_KB" ]; then ok "scenario 1: free space increased (before=${FREE_BEFORE_KB}KB after=${FREE_AFTER_KB}KB)"; else bad "scenario 1: free space should have increased (before=${FREE_BEFORE_KB}KB after=${FREE_AFTER_KB}KB)"; fi
if grep -q "prova do S3 OK" "$ROOT1/out.log" 2>/dev/null; then ok "scenario 1: log has the S3-proof line (acceptance criterion 3's 'conferir no log')"; else bad "scenario 1: log missing the S3-proof line"; fi
rm -rf "$ROOT1" 2>/dev/null

# ── Scenario 2 (ACCEPTANCE #2): margin below 250%, S3 proof FAILS → NOTHING
#    deleted, distinctive failure the caller classifies as a real alarm ──
ROOT2="/tmp/reseed-selftest-s2.$$"
setup_scenario "$ROOT2" 10 20 50
OLD_KB_BEFORE=$(du -sk "$ROOT2/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
# ga-gsnee8: the exact hq 2026-09-25 incident, not a missing manifest object: the manifest
# object EXISTS, the fingerprint has an entry for hq with a coherent size (20M vs the 20M old
# backup) — everything the previous proof looked at says "fine" — but a table the manifest
# names is gone from S3, and the upload path is broken so the proof cannot repair it.
s3_drop_table "$ROOT2/bucket" hq 3
run_scenario "$ROOT2" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_S3_UP_FAIL=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M
if [ "$RC" -ne 0 ]; then ok "scenario 2 (low-disk, S3 proof fails): exits non-zero"; else bad "scenario 2: expected non-zero exit, got 0"; fi
OLD_KB_AFTER=$(du -sk "$ROOT2/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
if [ "$OLD_KB_BEFORE" = "$OLD_KB_AFTER" ]; then ok "scenario 2: old backup UNCHANGED (${OLD_KB_AFTER}KB) — nothing deleted"; else bad "scenario 2: old backup should be unchanged, was ${OLD_KB_BEFORE}KB now ${OLD_KB_AFTER}KB"; fi
if [ -e "$ROOT2/city/.dolt-backup/hq.new" ]; then bad "scenario 2: .new leftover should have been cleaned up on proof failure"; else ok "scenario 2: .new correctly cleaned up on proof failure"; fi
if grep -q "prova do S3 FALHOU" "$ROOT2/out.log" 2>/dev/null; then ok "scenario 2: distinctive 'prova do S3 FALHOU' message present"; else bad "scenario 2: missing the distinctive proof-failed message"; fi
if grep -q "are MISSING from the bucket" "$ROOT2/out.log" 2>/dev/null; then ok "scenario 2: the log names WHY — a manifest table is missing from S3 (the copy does not restore)"; else bad "scenario 2: the log does not say the S3 copy is missing a manifest table"; fi
( PATH="$ROOT2/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT"
  if is_low_disk_proof_failed_refusal "$(cat "$ROOT2/out.log")"; then
    echo "  PASS: scenario 2: dolt-s3-backup.sh's is_low_disk_proof_failed_refusal classifies this as a REAL alarm (not the silent margin-refusal case)"
  else
    echo "  FAIL: scenario 2: is_low_disk_proof_failed_refusal did NOT classify this output — would be misrouted as a silent 'expected' skip"
  fi
) > "$ROOT2/classify.log" 2>&1
cat "$ROOT2/classify.log"
grep -q "^  PASS:" "$ROOT2/classify.log" && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
if grep -q "disco insuficiente" "$ROOT2/out.log" 2>/dev/null; then bad "scenario 2: message must NOT also match is_disk_margin_refusal's pattern (would misclassify as silent/expected)"; else ok "scenario 2: message does not collide with the disk-margin-refusal pattern"; fi
rm -rf "$ROOT2" 2>/dev/null

# ── Scenario 3 (invariant c): old ALREADY freed (S3 proof passed), then the
#    rebuild itself fails → db has NO local backup, must alarm LOUDLY and
#    distinctly from scenario 2's "nothing touched yet" case ──
ROOT3="/tmp/reseed-selftest-s3.$$"
setup_scenario "$ROOT3" 10 20 50
run_scenario "$ROOT3" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_MANIFEST_OK=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M FAKE_RESTORE_FAIL=1
if [ "$RC" -ne 0 ]; then ok "scenario 3 (freed-then-rebuild-fails): exits non-zero"; else bad "scenario 3: expected non-zero exit, got 0"; fi
if grep -q "SEM BACKUP LOCAL" "$ROOT3/out.log" 2>/dev/null; then ok "scenario 3: distinctive 'SEM BACKUP LOCAL' message present"; else bad "scenario 3: missing the distinctive no-local-backup message"; fi
if [ -e "$ROOT3/city/.dolt-backup/hq" ]; then bad "scenario 3: old was freed and new was never promoted — .dolt-backup/hq should not exist"; else ok "scenario 3: confirms the invariant-(c) window is real (no local backup dir at all right now)"; fi
( PATH="$ROOT3/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT"
  if is_local_backup_lost_refusal "$(cat "$ROOT3/out.log")"; then
    echo "  PASS: scenario 3: dolt-s3-backup.sh's is_local_backup_lost_refusal classifies this correctly"
  else
    echo "  FAIL: scenario 3: is_local_backup_lost_refusal did NOT classify this output"
  fi
  if is_low_disk_proof_failed_refusal "$(cat "$ROOT3/out.log")"; then
    echo "  FAIL: scenario 3: must NOT also match is_low_disk_proof_failed_refusal — these are different severities with different messages"
  else
    echo "  PASS: scenario 3: correctly does NOT collide with the (milder) proof-failed classifier"
  fi
) > "$ROOT3/classify.log" 2>&1
cat "$ROOT3/classify.log"
while read -r line; do
  case "$line" in "  PASS:"*) PASS=$((PASS+1)) ;; "  FAIL:"*) FAIL=$((FAIL+1)) ;; esac
done < "$ROOT3/classify.log"
rm -rf "$ROOT3" 2>/dev/null

# ── Scenario 4: disk too tight even AFTER freeing the old backup → refuses
#    cleanly, still classified as the (streak-tracked) margin refusal, nothing
#    touched. live=10M → LOW_NEED=12M; old=5M so freeing it only ever projects
#    to free(1M)+old(5M)=6M, still short of the 12M a single fresh copy needs —
#    genuinely no amount of freeing helps here (ga-74tts6: distinct from
#    scenarios 6/7 below, where freeing the — much bigger — old backup DOES
#    clear the bar). ──
ROOT4="/tmp/reseed-selftest-s4.$$"
setup_scenario "$ROOT4" 10 5 16   # total=16M: live=10M+old=5M used, 1M free — even freeing old (5M) only projects to 6M < 12M needed
run_scenario "$ROOT4" FAKE_LIVE_COUNT=50
if [ "$RC" -ne 0 ]; then ok "scenario 4 (too tight even after freeing old): exits non-zero"; else bad "scenario 4: expected non-zero exit, got 0"; fi
if grep -q "insuficiente até liberando o backup antigo" "$ROOT4/out.log" 2>/dev/null; then ok "scenario 4: distinctive 'even freeing the old backup' refusal message present"; else bad "scenario 4: missing the freeing-old-still-insufficient message"; fi
if grep -q "disco insuficiente" "$ROOT4/out.log" 2>/dev/null; then ok "scenario 4: still classifiable by is_disk_margin_refusal (so the streak counter tracks it)"; else bad "scenario 4: should still match 'disco insuficiente' for the streak counter to see it"; fi
if [ -d "$ROOT4/city/.dolt-backup/hq" ] && [ ! -e "$ROOT4/city/.dolt-backup/hq.new" ] && [ ! -e "$ROOT4/city/.dolt-backup/hq.old" ]; then ok "scenario 4: nothing touched (no .new, no .old, original backup dir untouched)"; else bad "scenario 4: expected nothing touched"; fi
rm -rf "$ROOT4" 2>/dev/null

# ── Scenario 6 (ACCEPTANCE #1, ga-74tts6): free space below 100% of live (and
#    below the normal low-disk-mode's own 120% margin) but freeing the old
#    (bloated) backup — S3-verified first — opens enough room → staging is
#    freed BEFORE any new write, and free space ends up higher than before ──
ROOT6="/tmp/reseed-selftest-s6.$$"
setup_scenario "$ROOT6" 10 20 35   # live=10M, old=20M(bloated), free=5M (50% of live — below even the 120% low-disk margin)
FREE_BEFORE_KB=$(( 35*1024 - $(city_used_kb "$ROOT6") ))
run_scenario "$ROOT6" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_MANIFEST_OK=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M
if [ "$RC" -eq 0 ]; then ok "scenario 6 (ultra-low-disk, S3 verified): exits 0"; else bad "scenario 6: expected exit 0, got $RC — $(tail -5 "$ROOT6/out.log")"; fi
if grep -q "modo ULTRA de baixo disco" "$ROOT6/out.log" 2>/dev/null; then ok "scenario 6: ultra-low-disk mode activated"; else bad "scenario 6: ultra-low-disk mode should have activated"; fi
if grep -q "ANTES de construir" "$ROOT6/out.log" 2>/dev/null; then ok "scenario 6: log shows the old backup was freed BEFORE writing anything new (inverted order)"; else bad "scenario 6: missing the freed-before-building log line"; fi
NEW_KB=$(du -sk "$ROOT6/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
OLD_KB_APPROX=$((20*1024))
if [ -n "$NEW_KB" ] && [ "$NEW_KB" -lt "$OLD_KB_APPROX" ]; then ok "scenario 6: staging shrunk (${NEW_KB}KB < old ${OLD_KB_APPROX}KB)"; else bad "scenario 6: staging should have shrunk, got ${NEW_KB:-?}KB"; fi
if [ -e "$ROOT6/city/.dolt-backup/hq.old" ]; then bad "scenario 6: ultra path should NOT leave a .old (old was freed proactively with S3 proof, not renamed)"; else ok "scenario 6: no .old residue left"; fi
FREE_AFTER_KB=$(( 35*1024 - $(city_used_kb "$ROOT6") ))
if [ "$FREE_AFTER_KB" -gt "$FREE_BEFORE_KB" ]; then ok "scenario 6: free space increased (before=${FREE_BEFORE_KB}KB after=${FREE_AFTER_KB}KB)"; else bad "scenario 6: free space should have increased (before=${FREE_BEFORE_KB}KB after=${FREE_AFTER_KB}KB)"; fi
if grep -q "prova do S3 OK" "$ROOT6/out.log" 2>/dev/null; then ok "scenario 6: log has the S3-proof line"; else bad "scenario 6: log missing the S3-proof line"; fi
rm -rf "$ROOT6" 2>/dev/null

# ── Scenario 7 (ACCEPTANCE #2, ga-74tts6): same ultra-low-disk trigger as
#    scenario 6, but the S3 proof FAILS → NOTHING deleted, distinctive alarm,
#    and NEW_DIR is never even created (the proof runs before any write) ──
ROOT7="/tmp/reseed-selftest-s7.$$"
setup_scenario "$ROOT7" 10 20 35
OLD_KB_BEFORE=$(du -sk "$ROOT7/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
# ga-gsnee8: same incident replica as scenario 2 (manifest object + coherent fingerprint
# entry present, a manifest table missing from S3, upload path broken).
s3_drop_table "$ROOT7/bucket" hq 3
run_scenario "$ROOT7" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_S3_UP_FAIL=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M
if [ "$RC" -ne 0 ]; then ok "scenario 7 (ultra-low-disk, S3 proof fails): exits non-zero"; else bad "scenario 7: expected non-zero exit, got 0"; fi
OLD_KB_AFTER=$(du -sk "$ROOT7/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
if [ "$OLD_KB_BEFORE" = "$OLD_KB_AFTER" ]; then ok "scenario 7: old backup UNCHANGED (${OLD_KB_AFTER}KB) — nothing deleted"; else bad "scenario 7: old backup should be unchanged, was ${OLD_KB_BEFORE}KB now ${OLD_KB_AFTER}KB"; fi
if [ -e "$ROOT7/city/.dolt-backup/hq.new" ]; then bad "scenario 7: .new should never have been created — the proof runs before Passo 1"; else ok "scenario 7: .new correctly never created (proof-before-write ordering)"; fi
if grep -q "modo ULTRA de baixo disco: prova do S3 FALHOU" "$ROOT7/out.log" 2>/dev/null; then ok "scenario 7: distinctive ultra-mode 'prova do S3 FALHOU' message present"; else bad "scenario 7: missing the distinctive proof-failed message"; fi
if grep -q "are MISSING from the bucket" "$ROOT7/out.log" 2>/dev/null; then ok "scenario 7: the log names WHY — a manifest table is missing from S3 (the copy does not restore)"; else bad "scenario 7: the log does not say the S3 copy is missing a manifest table"; fi
if grep -q "disco insuficiente" "$ROOT7/out.log" 2>/dev/null; then bad "scenario 7: message must NOT also match is_disk_margin_refusal's pattern (would misclassify as silent/expected)"; else ok "scenario 7: message does not collide with the disk-margin-refusal pattern"; fi
( PATH="$ROOT7/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT"
  if is_low_disk_proof_failed_refusal "$(cat "$ROOT7/out.log")"; then
    echo "  PASS: scenario 7: dolt-s3-backup.sh's is_low_disk_proof_failed_refusal classifies the ultra-mode proof failure the same as the normal low-disk one"
  else
    echo "  FAIL: scenario 7: is_low_disk_proof_failed_refusal did NOT classify this output — would be misrouted"
  fi
) > "$ROOT7/classify.log" 2>&1
cat "$ROOT7/classify.log"
grep -q "^  PASS:" "$ROOT7/classify.log" && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
rm -rf "$ROOT7" 2>/dev/null

# ── Scenario 8 (invariant c via the NEW trigger path): ultra mode frees the
#    old backup (S3 proof passed) and THEN the rebuild itself fails → same
#    "SEM BACKUP LOCAL" alarm as scenario 3's normal-low-disk-mode trigger,
#    proving OLD_FREED_EARLY is honored identically regardless of which step
#    (0.5 or 1.5) set it ──
ROOT8="/tmp/reseed-selftest-s8.$$"
setup_scenario "$ROOT8" 10 20 35
run_scenario "$ROOT8" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_MANIFEST_OK=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M FAKE_RESTORE_FAIL=1
if [ "$RC" -ne 0 ]; then ok "scenario 8 (ultra freed-then-rebuild-fails): exits non-zero"; else bad "scenario 8: expected non-zero exit, got 0"; fi
if grep -q "SEM BACKUP LOCAL" "$ROOT8/out.log" 2>/dev/null; then ok "scenario 8: distinctive 'SEM BACKUP LOCAL' message present"; else bad "scenario 8: missing the distinctive no-local-backup message"; fi
if [ -e "$ROOT8/city/.dolt-backup/hq" ]; then bad "scenario 8: old was freed and new was never promoted — .dolt-backup/hq should not exist"; else ok "scenario 8: confirms the invariant-(c) window is real via the ultra trigger too"; fi
rm -rf "$ROOT8" 2>/dev/null

# ══ ga-0m4fqu: a reseed that is KILLED, or whose verification restore does not FINISH,
# is not a reseed whose backup "does not restore". 15/10 11:15:10: the disk-floor guard ran
# this script under `timeout 240`; in low-disk mode it had already deleted the primary, and
# the kill landed mid-verification. Nothing was logged, and a complete-but-unverified
# whatsapp_automation.new (1.9 GB) was left beside NO primary — then read by everyone as
# "resíduo" to delete. These scenarios pin what must happen instead. ══
mk_notify_capture() { # <root> — a notifier that records its arguments (the default stub swallows them)
  printf '#!/bin/bash\necho "$*" >> "%s/notify.log"\n' "$1" > "$1/notify-capture"; chmod +x "$1/notify-capture"
}
# Like run_scenario, but under GNU timeout — the shape the guard uses, which signals its whole
# process group — and sends <signal> to it once the log shows <marker>.
run_scenario_signalled() { # <root> <signal> <marker> env...
  local root="$1" sig="$2" marker="$3" pid i; shift 3
  ( cd "$root" && exec env "$@" PATH="$root/bin:$PATH" GC_CITY_PATH="$root/city" \
      RESEED_LOG="$root/city/reseed.log" DOLT_BIN=dolt GC_BIN=gc \
      timeout 600 "$SCRIPT" hq > "$root/out.log" 2>&1 ) &
  pid=$!
  for i in $(seq 1 240); do grep -q "$marker" "$root/out.log" 2>/dev/null && break; sleep 0.5; done
  [ -z "${SIGNAL_DELAY:-}" ] || sleep "$SIGNAL_DELAY"   # lets the step AFTER the marker get going
  kill -"$sig" "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null; RC=$?
}
LOWDISK_ENV="FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_MANIFEST_OK=1 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M"

# S9: low-disk mode freed the primary, then TERM lands during the verification restore.
ROOT9="/tmp/reseed-selftest-s9.$$"
setup_scenario "$ROOT9" 10 20 50; mk_notify_capture "$ROOT9"
# shellcheck disable=SC2086
run_scenario_signalled "$ROOT9" TERM "restaurando o backup novo" $LOWDISK_ENV FAKE_RESTORE_SLEEP=120 DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT9/notify-capture"
if [ "$RC" -ne 0 ]; then ok "scenario 9 (TERM mid-verification, primary already freed): exits non-zero"; else bad "scenario 9: expected non-zero exit, got 0"; fi
[ ! -e "$ROOT9/city/.dolt-backup/hq" ] && ok "scenario 9: setup is the 15/10 shape — the primary is gone" || bad "scenario 9: setup did not reach the freed-primary state, so it does not test the incident"
[ -d "$ROOT9/city/.dolt-backup/hq.new" ] && ok "scenario 9: hq.new is PRESERVED (it may be the only local copy)" || bad "scenario 9: hq.new was deleted by a signal — the 15/10 data-loss path"
grep -q "INTERROMPIDO por TERM" "$ROOT9/out.log" && ok "scenario 9: the log says the reseed was interrupted (15/10 logged nothing)" || bad "scenario 9: no INTERROMPIDO line — the kill is silent again"
grep -q "SEM BACKUP LOCAL VÁLIDO" "$ROOT9/out.log" && grep -q "PRESERVADO" "$ROOT9/out.log" && ok "scenario 9: the log names the state: no valid local backup, .new preserved" || bad "scenario 9: the log does not say what state was left"
grep -q "INTERROMPIDO por TERM" "$ROOT9/notify.log" 2>/dev/null && ok "scenario 9: the alarm fired (the guard path was 'unalarmed' before)" || bad "scenario 9: no alarm for a db left without a valid local backup"
( PATH="$ROOT9/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT"
  if is_local_backup_lost_refusal "$(cat "$ROOT9/out.log")"; then echo "  PASS: scenario 9: dolt-s3-backup.sh's 04:00 wrapper classifies this output as the CRITICAL 'SEM BACKUP LOCAL' alarm"
  else echo "  FAIL: scenario 9: the 04:00 wrapper would NOT classify this as a lost local backup"; fi ) > "$ROOT9/classify.log" 2>&1
cat "$ROOT9/classify.log"; grep -q "^  PASS:" "$ROOT9/classify.log" && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
pkill -f "reseed-selftest-s9.$$" 2>/dev/null
rm -rf "$ROOT9" 2>/dev/null

# S10: the same TERM, but the primary was NEVER touched (ample margin) — must say the old one is intact.
ROOT10="/tmp/reseed-selftest-s10.$$"
setup_scenario "$ROOT10" 5 5 200; mk_notify_capture "$ROOT10"
run_scenario_signalled "$ROOT10" TERM "restaurando o backup novo" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=5 FAKE_RESTORE_SLEEP=120 DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT10/notify-capture"
[ -f "$ROOT10/city/.dolt-backup/hq/old-bloat.bin" ] && ok "scenario 10 (TERM, primary never touched): the old backup is intact" || bad "scenario 10: the old backup was damaged"
grep -q "antes de liberar o backup antigo: o antigo segue intacto" "$ROOT10/out.log" && ok "scenario 10: the log says the old backup is intact — true here, and only here" || bad "scenario 10: expected the 'antigo segue intacto' line"
grep -q "SEM BACKUP LOCAL" "$ROOT10/out.log" && bad "scenario 10: claims SEM BACKUP LOCAL although the primary was never touched" || ok "scenario 10: no false SEM BACKUP LOCAL claim"
[ -s "$ROOT10/notify.log" ] && bad "scenario 10: alarmed although nothing was lost" || ok "scenario 10: no alarm when nothing was lost"
pkill -f "reseed-selftest-s10.$$" 2>/dev/null
rm -rf "$ROOT10" 2>/dev/null

# S11/S12: the verification restore does not FINISH (124 = its own timeout fired; 137 = OOM-killed)
# after the primary was freed. Not a verdict on the backup: .new stays, nothing says 'NÃO RESTAURA'.
for RC_CASE in 124 137; do
  ROOT11="/tmp/reseed-selftest-s11-$RC_CASE.$$"
  setup_scenario "$ROOT11" 10 20 50; mk_notify_capture "$ROOT11"
  # shellcheck disable=SC2086
  run_scenario "$ROOT11" $LOWDISK_ENV FAKE_RESTORE_RC=$RC_CASE DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT11/notify-capture"
  [ "$RC" -ne 0 ] && ok "scenario 11 (restore rc=$RC_CASE after the primary was freed): exits non-zero" || bad "scenario 11 (rc=$RC_CASE): expected non-zero exit"
  [ -d "$ROOT11/city/.dolt-backup/hq.new" ] && ok "scenario 11 (rc=$RC_CASE): hq.new is PRESERVED — an unfinished restore is not 'does not restore'" || bad "scenario 11 (rc=$RC_CASE): hq.new was deleted on a restore that merely did not finish"
  grep -q "NÃO TERMINOU (rc=$RC_CASE)" "$ROOT11/out.log" && ok "scenario 11 (rc=$RC_CASE): the log says the restore did not finish, with the rc" || bad "scenario 11 (rc=$RC_CASE): missing the 'NÃO TERMINOU' line"
  grep -q "NÃO RESTAURA" "$ROOT11/out.log" && bad "scenario 11 (rc=$RC_CASE): reports 'NÃO RESTAURA' for a restore that did not finish" || ok "scenario 11 (rc=$RC_CASE): no false 'NÃO RESTAURA' verdict"
  grep -q "SEM BACKUP LOCAL" "$ROOT11/out.log" && ok "scenario 11 (rc=$RC_CASE): still raises the SEM BACKUP LOCAL alarm text" || bad "scenario 11 (rc=$RC_CASE): lost the SEM BACKUP LOCAL alarm"
  [ -s "$ROOT11/notify.log" ] && ok "scenario 11 (rc=$RC_CASE): the alarm fired from the reseed itself" || bad "scenario 11 (rc=$RC_CASE): no alarm fired"
  rm -rf "$ROOT11" 2>/dev/null
done

# S13: a GENUINE restore failure (rc=1) is unchanged — the unverified .new is discarded.
ROOT13="/tmp/reseed-selftest-s13.$$"
setup_scenario "$ROOT13" 10 20 50
# shellcheck disable=SC2086
run_scenario "$ROOT13" $LOWDISK_ENV FAKE_RESTORE_RC=1
[ ! -e "$ROOT13/city/.dolt-backup/hq.new" ] && ok "scenario 13 (genuine restore failure, rc=1): the bad hq.new is still discarded — only 'did not finish' changed" || bad "scenario 13: a genuine restore failure should still discard hq.new"
grep -q "NÃO RESTAURA" "$ROOT13/out.log" && ok "scenario 13: the verdict 'NÃO RESTAURA' is still given for a real failure" || bad "scenario 13: lost the 'NÃO RESTAURA' verdict for a real failure"
rm -rf "$ROOT13" 2>/dev/null

# S14: outside low-disk mode (old backup untouched) a restore that does not finish keeps today's
# behaviour: the unverified .new is dropped and the intact old backup stays.
ROOT14="/tmp/reseed-selftest-s14.$$"
setup_scenario "$ROOT14" 5 5 200
run_scenario "$ROOT14" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=5 FAKE_RESTORE_RC=124
[ "$RC" -ne 0 ] && ok "scenario 14 (restore rc=124, old backup untouched): exits non-zero" || bad "scenario 14: expected non-zero exit"
[ -f "$ROOT14/city/.dolt-backup/hq/old-bloat.bin" ] && ok "scenario 14: the old backup is intact" || bad "scenario 14: the old backup was damaged"
[ ! -e "$ROOT14/city/.dolt-backup/hq.new" ] && ok "scenario 14: the unverified .new is dropped, as before (nothing depends on it)" || bad "scenario 14: expected the .new to be dropped when the old backup is intact"
# gate-fix 1 (medium): the behaviour was pinned, the MESSAGE was not -- it still said "NÃO RESTAURA"
# (a verdict) for a restore that merely did not finish, contradicting the header comment.
grep -q "NÃO TERMINOU (rc=124)" "$ROOT14/out.log" && ok "scenario 14: the log says the restore did not finish, with the rc" || bad "scenario 14: missing the 'NÃO TERMINOU (rc=124)' line"
grep -q "NÃO RESTAURA" "$ROOT14/out.log" && bad "scenario 14: reports 'NÃO RESTAURA' (a verdict) for a restore that did not finish" || ok "scenario 14: no false 'NÃO RESTAURA' verdict"
rm -rf "$ROOT14" 2>/dev/null

# ── gate-fix 1 (ga-0m4fqu): a signal AFTER the swap is not "sem backup local". ──
# The first handler picked its story from PRE-swap indicators (OLD_FREED_EARLY / OLD_RELEASE_STARTED)
# and nothing cleared them once the swap had succeeded. After the swap comes _publish_after_swap
# (aws s3 sync --delete, budget up to 1200s) -- at the very tail of a budget-bound run, exactly
# where a borderline run gets killed. A TERM there made the handler say the backup was lost, and
# page a priority-4 alarm, although the verified backup had been promoted.
# S15: low-disk mode (OLD_FREED_EARLY=1), TERM while the post-swap publish sleeps.
ROOT15="/tmp/reseed-selftest-s15.$$"
setup_scenario "$ROOT15" 10 20 50; mk_notify_capture "$ROOT15"
# shellcheck disable=SC2086
SIGNAL_DELAY=1 run_scenario_signalled "$ROOT15" TERM "trocado (modo de baixo disco" $LOWDISK_ENV FAKE_AWS_SYNC_SLEEP=120 DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT15/notify-capture"
[ "$RC" -ne 0 ] && ok "scenario 15 (low-disk, TERM during the post-swap publish): exits non-zero" || bad "scenario 15: expected non-zero exit, got 0"
[ -f "$ROOT15/city/.dolt-backup/hq/new-backup.bin" ] && [ ! -e "$ROOT15/city/.dolt-backup/hq.new" ] && ok "scenario 15: the verified backup was promoted and stays in place" || bad "scenario 15: setup did not reach the promoted state, so it does not test the post-swap window"
grep -q "INTERROMPIDO por TERM DEPOIS da troca" "$ROOT15/out.log" && ok "scenario 15: the log says the signal came AFTER the swap" || bad "scenario 15: missing the 'DEPOIS da troca' line"
# (the low-disk run also logs "ATENÇÃO: ... fica SEM BACKUP LOCAL até a verificação" BEFORE verifying -- true at
# that moment, so the claim is judged on the line the handler writes about the interruption)
grep "INTERROMPIDO" "$ROOT15/out.log" | grep -q "SEM BACKUP LOCAL" && bad "scenario 15: the handler claims SEM BACKUP LOCAL although the verified backup is in place (the gate's repro)" || ok "scenario 15: the handler makes no false SEM BACKUP LOCAL claim"
grep -qE "durante/depois da liberação|antes de liberar" "$ROOT15/out.log" && bad "scenario 15: reports a pre-swap story after the swap" || ok "scenario 15: no pre-swap story after the swap"
[ -s "$ROOT15/notify.log" ] && bad "scenario 15: paged an alarm although nothing was lost: $(cat "$ROOT15/notify.log")" || ok "scenario 15: no alarm — the local backup is not in doubt"
( PATH="$ROOT15/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT"
  if is_local_backup_lost_refusal "$(cat "$ROOT15/out.log")"; then echo "  FAIL: scenario 15: dolt-s3-backup.sh's 04:00 wrapper would raise the CRITICAL 'a reconstrução FALHOU' alarm for a run whose swap succeeded"
  else echo "  PASS: scenario 15: the 04:00 wrapper does NOT classify this output as a lost local backup"; fi ) > "$ROOT15/classify.log" 2>&1
cat "$ROOT15/classify.log"; grep -q "^  PASS:" "$ROOT15/classify.log" && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
pkill -f "reseed-selftest-s15.$$" 2>/dev/null
rm -rf "$ROOT15" 2>/dev/null

# S16: normal mode (both pre-swap flags 0 -- the handler's old fallthrough said "nada foi trocado").
ROOT16="/tmp/reseed-selftest-s16.$$"
setup_scenario "$ROOT16" 5 5 200; mk_notify_capture "$ROOT16"
SIGNAL_DELAY=1 run_scenario_signalled "$ROOT16" TERM "antigo preservado em" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=5 FAKE_AWS_SYNC_SLEEP=120 DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT16/notify-capture"
[ "$RC" -ne 0 ] && ok "scenario 16 (normal mode, TERM during the post-swap publish): exits non-zero" || bad "scenario 16: expected non-zero exit, got 0"
[ -f "$ROOT16/city/.dolt-backup/hq/new-backup.bin" ] && [ -d "$ROOT16/city/.dolt-backup/hq.old" ] && ok "scenario 16: the new backup is in place and the old one is in hq.old" || bad "scenario 16: setup did not reach the swapped state"
grep -q "INTERROMPIDO por TERM DEPOIS da troca" "$ROOT16/out.log" && grep -q "preservado em $ROOT16/city/.dolt-backup/hq.old" "$ROOT16/out.log" && ok "scenario 16: the log says AFTER the swap and where the old backup is" || bad "scenario 16: missing the 'DEPOIS da troca' line naming hq.old"
grep -qE "nada foi trocado|antes de liberar|SEM BACKUP LOCAL" "$ROOT16/out.log" && bad "scenario 16: reports 'nothing was swapped' / lost backup after the swap" || ok "scenario 16: no false 'nada foi trocado'"
[ -s "$ROOT16/notify.log" ] && bad "scenario 16: paged an alarm although nothing was lost" || ok "scenario 16: no alarm"
pkill -f "reseed-selftest-s16.$$" 2>/dev/null
rm -rf "$ROOT16" 2>/dev/null

# S17: normal mode, the signal lands in the GAP between the two renames (the old backup already moved
# to .old, the new not yet in place). The swap must finish before the signal is acted on: the db is
# never left without its canonical path, and the log never describes a half-swap.
ROOT17="/tmp/reseed-selftest-s17.$$"
setup_scenario "$ROOT17" 5 5 200; mk_notify_capture "$ROOT17"
cat > "$ROOT17/bin/mv" <<'MVEOF'
#!/bin/bash
# Holds RIGHT AFTER the swap's first rename ($1=<db> -> $2=<db>.old), once, so a scenario can signal in the gap.
/bin/mv "$@"; rc=$?
if [ "$rc" -eq 0 ] && [ -n "${FAKE_MV_GAP_SLEEP:-}" ] && [ "${2##*.}" = "old" ] && [ ! -e "${FAKE_MV_GAP_FLAG:-/nonexistent}" ]; then
  : > "$FAKE_MV_GAP_FLAG"; echo "FAKE-MV-GAP: parado entre os dois mv"; sleep "$FAKE_MV_GAP_SLEEP"
fi
exit $rc
MVEOF
chmod +x "$ROOT17/bin/mv"
run_scenario_signalled "$ROOT17" TERM "FAKE-MV-GAP" FAKE_LIVE_COUNT=50 FAKE_NEW_BACKUP_MB=5 FAKE_MV_GAP_SLEEP=4 FAKE_MV_GAP_FLAG="$ROOT17/gap.flag" DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$ROOT17/notify-capture"
[ "$RC" -ne 0 ] && ok "scenario 17 (normal mode, TERM between the two renames): exits non-zero" || bad "scenario 17: expected non-zero exit, got 0"
[ -f "$ROOT17/city/.dolt-backup/hq/new-backup.bin" ] && [ -d "$ROOT17/city/.dolt-backup/hq.old" ] && [ ! -e "$ROOT17/city/.dolt-backup/hq.new" ] && ok "scenario 17: the swap FINISHED despite the signal — hq is the new backup, hq.old the old one, no hq.new" || bad "scenario 17: the swap was left half-done (hq absent or hq.new still there)"
grep -q "INTERROMPIDO por TERM DEPOIS da troca" "$ROOT17/out.log" && ok "scenario 17: the signal is reported only after the swap, as 'DEPOIS da troca'" || bad "scenario 17: missing the 'DEPOIS da troca' line"
grep -qE "nada foi trocado|antes de liberar|SEM BACKUP LOCAL" "$ROOT17/out.log" && bad "scenario 17: describes the half-swap as 'nada foi trocado' / lost backup" || ok "scenario 17: no false state report for the gap"
[ -s "$ROOT17/notify.log" ] && bad "scenario 17: paged an alarm although nothing was lost" || ok "scenario 17: no alarm"
pkill -f "reseed-selftest-s17.$$" 2>/dev/null
rm -rf "$ROOT17" 2>/dev/null

# S18 (gate-fix 1, low): after a cut `rm -rf` of the old backup, "what next" must be read off the DISK.
# --release-manifestless-primary refuses a primary that HAS a manifest, and --promote-new-after-release
# refuses while the primary path exists, so a half-removed primary that kept its manifest has no tool.
HROOT="/tmp/reseed-selftest-s18.$$"
_s18_run() { # <none|manifest|nomanifest> <old_freed_early> <new_verified>
  ( rm -rf "$HROOT"; mkdir -p "$HROOT/hq.new"
    case "$1" in
      manifest)   mkdir -p "$HROOT/hq"; echo m > "$HROOT/hq/manifest" ;;
      nomanifest) mkdir -p "$HROOT/hq"; echo x > "$HROOT/hq/leftover" ;;
    esac
    DB=hq; BACKUP_DIR="$HROOT/hq"; NEW_DIR="$HROOT/hq.new"; OLD_DIR="$HROOT/hq.old"
    OLD_FREED_EARLY="$2"; OLD_RELEASE_STARTED=1; NEW_VERIFIED="$3"; SWAP_DONE=0
    notify_fail() { echo "NOTIFY: $*"; }
    _reseed_interrupted TERM ) 2>&1
}
OUT18="$(_s18_run none 1 0)"
case "$OUT18" in *"--promote-new-after-release hq"*) ok "scenario 18a (primary gone): points at --promote-new-after-release" ;; *) bad "scenario 18a: should point at --promote-new-after-release" ;; esac
case "$OUT18" in *"AINDA EXISTE"*) bad "scenario 18a: claims the primary still exists" ;; *) ok "scenario 18a: does not claim a primary that is not there" ;; esac
case "$OUT18" in *"NOTIFY:"*) ok "scenario 18a: alarms (no valid local backup)" ;; *) bad "scenario 18a: no alarm for a db without a valid local backup" ;; esac
OUT18="$(_s18_run manifest 0 0)"
case "$OUT18" in *"AINDA EXISTE"*"nenhuma ferramenta cobre"*"NÃO apague"*) ok "scenario 18b (half-removed primary that KEPT its manifest): says no tool covers it, manual decision, do not delete .new" ;; *) bad "scenario 18b: should say there is no tool for a half-removed primary with a manifest" ;; esac
case "$OUT18" in *"libere-o com"*) bad "scenario 18b: sends the reader down a tool that refuses this state (a dead end)" ;; *) ok "scenario 18b: does not send the reader down a dead end" ;; esac
OUT18="$(_s18_run nomanifest 0 0)"
case "$OUT18" in *"libere-o com"*"--release-manifestless-primary hq"*"--promote-new-after-release hq"*) ok "scenario 18c (leftovers without a manifest): release-manifestless-primary, then promote" ;; *) bad "scenario 18c: should send the reader through release-manifestless-primary and then promote" ;; esac
OUT18="$(_s18_run none 1 1)"
case "$OUT18" in *"foi verificado por restore, mas não chegou a ser promovido"*) ok "scenario 18d: a .new that HAD passed verification is not described as unverified" ;; *) bad "scenario 18d: should say the .new was verified" ;; esac
OUT18="$(_s18_run none 1 0)"
case "$OUT18" in *"NÃO verificada por restore"*) ok "scenario 18d: a .new that had NOT been verified says so" ;; *) bad "scenario 18d: should say the .new was not verified" ;; esac
rm -rf "$HROOT" 2>/dev/null

# ── Scenario 5: RESEED_ALLOW_LOW_DISK=0 → old refuse-only behavior preserved ──
ROOT5="/tmp/reseed-selftest-s5.$$"
setup_scenario "$ROOT5" 10 20 50
run_scenario "$ROOT5" FAKE_LIVE_COUNT=50 RESEED_ALLOW_LOW_DISK=0
if [ "$RC" -ne 0 ]; then ok "scenario 5 (low-disk disabled via RESEED_ALLOW_LOW_DISK=0): exits non-zero"; else bad "scenario 5: expected non-zero exit, got 0"; fi
if grep -q "modo de baixo disco desabilitado" "$ROOT5/out.log" 2>/dev/null; then ok "scenario 5: escape hatch correctly disables the new path"; else bad "scenario 5: escape hatch message missing"; fi
if [ -e "$ROOT5/city/.dolt-backup/hq.new" ] || [ -e "$ROOT5/city/.dolt-backup/hq.old" ]; then bad "scenario 5: nothing should have been touched with the escape hatch on"; else ok "scenario 5: nothing touched with the escape hatch on"; fi
rm -rf "$ROOT5" 2>/dev/null

# ── Scenario 13 (ga-gsnee8): the SAME incident replica as scenario 7 (ultra mode; a
#    manifest table missing from S3 AND a file never uploaded) but the upload path
#    WORKS → the proof REPAIRS S3 (tables first, manifest last, additive), proves the
#    result, and only THEN frees the old. Freeing is safe at that point: S3 restores. ──
ROOT13="/tmp/reseed-selftest-s13.$$"
setup_scenario "$ROOT13" 10 20 35
s3_drop_table "$ROOT13/bucket" hq 3; rm -f "$ROOT13/bucket/hq/old-bloat.bin"
run_scenario "$ROOT13" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=20M
if [ "$RC" -eq 0 ]; then ok "scenario 13 (ultra, S3 repairable): exits 0"; else bad "scenario 13: expected exit 0, got $RC — $(tail -5 "$ROOT13/out.log")"; fi
if grep -q "repair/prove: round 1" "$ROOT13/out.log" 2>/dev/null; then ok "scenario 13: S3 was REPAIRED before the deletion (the proof did not just trust the manifest object)"; else bad "scenario 13: no repair round in the log — the broken S3 was not repaired"; fi
if [ -f "$ROOT13/bucket/hq/$(tid 3)" ] && [ -f "$ROOT13/bucket/hq/old-bloat.bin" ]; then ok "scenario 13: S3 now holds the missing table and the never-uploaded file (it restores)"; else bad "scenario 13: S3 still lacks the table/file"; fi
if grep -- '--exclude manifest' "$ROOT13/aws-calls.log" 2>/dev/null | grep -q -- '--delete'; then bad "scenario 13: the proof's repair upload used --delete (must be additive)"; else ok "scenario 13: the repair upload is additive (never --delete)"; fi
if grep -q "prova do S3 OK" "$ROOT13/out.log" 2>/dev/null; then ok "scenario 13: log has the S3-proof-OK line"; else bad "scenario 13: missing the S3-proof-OK line"; fi
if [ -e "$ROOT13/city/.dolt-backup/hq.old" ]; then bad "scenario 13: ultra path should not leave a .old"; else ok "scenario 13: old freed after the repaired proof, no .old residue"; fi
rm -rf "$ROOT13" 2>/dev/null

# ── Scenario 14 (ga-gsnee8): the ULTRA arithmetic counts the RESTORE copy. live=10M,
#    old=14M, free≈5M: freeing the old projects to ≈19M — above the ONE-copy bar the
#    mode used to require (1.2 x live = 12M) but below the TWO-copy bar (12M new copy +
#    10M restore copy = 22M). It used to prove S3, DELETE the old, then run the disk out
#    mid-restore (the ga-odtd3f class). Must refuse at Preflight 2: nothing deleted,
#    nothing built, S3 never even contacted. ──
ROOT14="/tmp/reseed-selftest-s14.$$"
setup_scenario "$ROOT14" 10 14 29
OLD_KB_BEFORE=$(du -sk "$ROOT14/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
run_scenario "$ROOT14" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=14M
if [ "$RC" -ne 0 ]; then ok "scenario 14 (ultra, freeing does not cover TWO copies): exits non-zero"; else bad "scenario 14: expected a refusal, got exit 0 — the mode proceeded with room for only one copy"; fi
OLD_KB_AFTER=$(du -sk "$ROOT14/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
if [ "$OLD_KB_BEFORE" = "$OLD_KB_AFTER" ]; then ok "scenario 14: old backup UNCHANGED (${OLD_KB_AFTER}KB) — nothing deleted"; else bad "scenario 14: old backup changed, was ${OLD_KB_BEFORE}KB now ${OLD_KB_AFTER}KB — it was freed for room that could not fit the restore"; fi
if [ -e "$ROOT14/city/.dolt-backup/hq.new" ]; then bad "scenario 14: .new should never have been created"; else ok "scenario 14: .new never created"; fi
if grep -q "insuficiente até liberando o backup antigo" "$ROOT14/out.log" 2>/dev/null && grep -q "cópia da restauração" "$ROOT14/out.log" 2>/dev/null; then ok "scenario 14: refusal explains the two-copy arithmetic (new copy + restore copy)"; else bad "scenario 14: missing the two-copy refusal message"; fi
if [ -s "$ROOT14/aws-calls.log" ]; then bad "scenario 14: S3 was contacted although the arithmetic already refused (proof must come after)"; else ok "scenario 14: S3 never contacted — refusal happens before any proof or write"; fi
if ( PATH="$ROOT14/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT" >/dev/null 2>&1; is_disk_margin_refusal "$(cat "$ROOT14/out.log")" ); then ok "scenario 14: still classified as the (streak-tracked) disk-margin refusal"; else bad "scenario 14: not classified as a disk-margin refusal — the streak counter would not see it"; fi
rm -rf "$ROOT14" 2>/dev/null

# ── Scenario 15 (ga-gsnee8): the SAME class in the NORMAL low-disk mode (Passo 1.5).
#    live=10M, old=5M, free≈13M → low-disk mode (>= 12M, < 25M). After the new copy is
#    built ≈3M is free; the restore needs 12M; freeing the old (5M) only reaches ≈8M.
#    Deleting the old would not make room AND would leave the db with no local backup.
#    It used to prove S3 and delete anyway. Must refuse: old intact, new discarded. ──
ROOT15="/tmp/reseed-selftest-s15.$$"
setup_scenario "$ROOT15" 10 5 28
OLD_KB_BEFORE=$(du -sk "$ROOT15/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
run_scenario "$ROOT15" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_NEW_BACKUP_MB=10 FAKE_AWS_FINGERPRINT_OK=1 FAKE_FP_DB=hq FAKE_FP_SIZE=5M
if [ "$RC" -ne 0 ]; then ok "scenario 15 (low-disk, freeing the old would not make room for the restore): exits non-zero"; else bad "scenario 15: expected a refusal, got exit 0 — the old was freed for room that could not fit the restore"; fi
if grep -q "modo de baixo disco ativado" "$ROOT15/out.log" 2>/dev/null; then ok "scenario 15: entered the NORMAL low-disk mode (not ultra)"; else bad "scenario 15: setup did not enter the normal low-disk mode — the scenario does not test Passo 1.5"; fi
OLD_KB_AFTER=$(du -sk "$ROOT15/city/.dolt-backup/hq" 2>/dev/null | awk '{print $1}')
if [ "$OLD_KB_BEFORE" = "$OLD_KB_AFTER" ]; then ok "scenario 15: old backup UNCHANGED (${OLD_KB_AFTER}KB) — nothing deleted"; else bad "scenario 15: old backup changed, was ${OLD_KB_BEFORE}KB now ${OLD_KB_AFTER}KB"; fi
if [ -e "$ROOT15/city/.dolt-backup/hq.new" ]; then bad "scenario 15: the unverified .new should have been discarded"; else ok "scenario 15: .new (unverified) discarded"; fi
if grep -q "disco insuficiente para a verificação mesmo liberando o backup antigo" "$ROOT15/out.log" 2>/dev/null; then ok "scenario 15: distinctive 'even freeing the old' refusal message present"; else bad "scenario 15: missing the refusal message"; fi
if [ -s "$ROOT15/aws-calls.log" ]; then bad "scenario 15: S3 was contacted — the sufficiency check must come before the proof (no point proving S3 for a deletion that cannot help)"; else ok "scenario 15: S3 never contacted — refused before the proof"; fi
if ( PATH="$ROOT15/bin:$PATH" DOLT_S3_BACKUP_LIB=1 . "$S3_BACKUP_SCRIPT" >/dev/null 2>&1; is_disk_margin_refusal "$(cat "$ROOT15/out.log")" ); then ok "scenario 15: classified as the (streak-tracked) disk-margin refusal"; else bad "scenario 15: not classified as a disk-margin refusal"; fi
rm -rf "$ROOT15" 2>/dev/null

# ── Scenarios 16-18 (ga-9d0o7k): the shipped CLI, real subprocess. The promotion of
#    hq.new is its own explicit command (--promote-new-after-release) and the
#    release takes only --promote; the DEFAULT Dolt-floor + swap reserve applies
#    with no env override (the lib-level scenarios above set knobs by hand).
run_cli() {   # <root> <args...> — like run_scenario, but the caller picks the CLI args
  local root="$1"; shift
  ( cd "$root" \
    && env PATH="$root/bin:$PATH" GC_CITY_PATH="$root/city" \
         RESEED_LOG="$root/city/reseed.log" DOLT_BIN=dolt GC_BIN=gc \
         "$SCRIPT" "$@" > "$root/out.log" 2>&1 )
  RC=$?
}

# Scenario 16: roomy disk (~20GB fake: 5MB restore + 12288MB reserve fits) → the
# standalone promotion verifies hq.new and promotes it to hq.
ROOT16="/tmp/reseed-selftest-s16.$$"
setup_scenario "$ROOT16" 5 5 20000
mv "$ROOT16/city/.dolt-backup/hq" "$ROOT16/city/.dolt-backup/hq.new"   # released primary + a valid hq.new
run_cli "$ROOT16" --promote-new-after-release hq
if [ "$RC" -eq 0 ]; then ok "scenario 16 (--promote-new-after-release, roomy disk): exits 0"; else bad "scenario 16: expected exit 0, got $RC — $(tail -3 "$ROOT16/out.log")"; fi
if [ -d "$ROOT16/city/.dolt-backup/hq" ] && [ ! -e "$ROOT16/city/.dolt-backup/hq.new" ]; then ok "scenario 16: hq.new PROMOTED to hq by the standalone command"; else bad "scenario 16: expected hq.new promoted to hq"; fi
if grep -qF "PROMOVIDO" "$ROOT16/out.log" 2>/dev/null; then ok "scenario 16: logged PROMOVIDO"; else bad "scenario 16: missing PROMOVIDO log line"; fi
# The standalone command runs no release, so its log lines must not claim one.
if grep -qF "promote-new-after-release 'hq'" "$ROOT16/out.log" 2>/dev/null && ! grep -qF "release-manifestless-primary 'hq'" "$ROOT16/out.log" 2>/dev/null; then ok "scenario 16: standalone log lines carry the promote-new-after-release tag, not the release's"; else bad "scenario 16: the standalone promotion logs under 'release-manifestless-primary' — it runs no release"; fi
rm -rf "$ROOT16" 2>/dev/null

# Exit-code contract of --promote-new-after-release (scenarios 16-17e). Whatever wraps
# it must be able to tell the outcomes apart -- in particular "deferred" from "promoted":
#   0 settled (promoted / nothing to promote / dry-run)   3 deferred, may succeed later
#   1 did not promote and waiting will not fix it (or bad usage)

# Scenario 17: the incident's shape at the subprocess level — free ~10190MB is far
# above 120% of the 5MB live db, but a restore would leave < the 12288MB reserve
# (default 8192 floor + 4096 swap). Deferred (rc 3, NOT 0), hq.new intact, no env override.
ROOT17="/tmp/reseed-selftest-s17.$$"
setup_scenario "$ROOT17" 5 5 10200
mv "$ROOT17/city/.dolt-backup/hq" "$ROOT17/city/.dolt-backup/hq.new"
run_cli "$ROOT17" --promote-new-after-release hq
if [ "$RC" -eq 3 ]; then ok "scenario 17 (default reserve, disk under floor+swap after the restore): exits 3 — deferred, distinct from promoted (0) and stuck (1)"; else bad "scenario 17: expected exit 3 (deferred), got $RC — $(tail -3 "$ROOT17/out.log")"; fi
if [ ! -e "$ROOT17/city/.dolt-backup/hq" ] && [ -d "$ROOT17/city/.dolt-backup/hq.new" ]; then ok "scenario 17: hq.new LEFT IN PLACE, hq not created"; else bad "scenario 17: the default floor+swap reserve must defer this promotion"; fi
if grep -qF "adiado por disco" "$ROOT17/out.log" 2>/dev/null; then ok "scenario 17: logged 'adiado por disco'"; else bad "scenario 17: missing the 'adiado por disco' log line"; fi
rm -rf "$ROOT17" 2>/dev/null

# Scenario 17b: a healthy primary already sits where hq.new would go -> refused, rc 1
# (waiting will not fix it), both dirs untouched, and the log does not call it a race.
ROOT17B="/tmp/reseed-selftest-s17b.$$"
setup_scenario "$ROOT17B" 5 5 20000
cp -R "$ROOT17B/city/.dolt-backup/hq" "$ROOT17B/city/.dolt-backup/hq.new"
run_cli "$ROOT17B" --promote-new-after-release hq
if [ "$RC" -eq 1 ] && [ -d "$ROOT17B/city/.dolt-backup/hq" ] && [ -d "$ROOT17B/city/.dolt-backup/hq.new" ]; then ok "scenario 17b (a primary already exists): exits 1, both dirs untouched"; else bad "scenario 17b: expected exit 1 with hq and hq.new untouched, got rc=$RC"; fi
if grep -qF "uma primária válida já ocupa o lugar" "$ROOT17B/out.log" 2>/dev/null && ! grep -qF "concorrência?)" "$ROOT17B/out.log" 2>/dev/null; then ok "scenario 17b: the log names the usual cause (a healthy primary), not just a race"; else bad "scenario 17b: missing/incorrect 'primary already exists' explanation"; fi
rm -rf "$ROOT17B" 2>/dev/null

# Scenario 17c: no hq.new at all -> nothing to promote, settled: rc 0.
ROOT17C="/tmp/reseed-selftest-s17c.$$"
setup_scenario "$ROOT17C" 5 5 20000
rm -rf "$ROOT17C/city/.dolt-backup/hq"
run_cli "$ROOT17C" --promote-new-after-release hq
if [ "$RC" -eq 0 ] && grep -qF "nada para promover" "$ROOT17C/out.log" 2>/dev/null; then ok "scenario 17c (no hq.new): exits 0 — nothing to do is settled"; else bad "scenario 17c: expected exit 0 + 'nada para promover', got rc=$RC"; fi
rm -rf "$ROOT17C" 2>/dev/null

# Scenario 17d: roomy disk but the restore FAILS -> not promoted, rc 1, hq.new intact,
# and the SEM BACKUP LOCAL alarm text (the notifier itself is stubbed at the top).
ROOT17D="/tmp/reseed-selftest-s17d.$$"
setup_scenario "$ROOT17D" 5 5 20000
mv "$ROOT17D/city/.dolt-backup/hq" "$ROOT17D/city/.dolt-backup/hq.new"
FAKE_RESTORE_FAIL=1 run_cli "$ROOT17D" --promote-new-after-release hq
if [ "$RC" -eq 1 ] && [ ! -e "$ROOT17D/city/.dolt-backup/hq" ] && [ -d "$ROOT17D/city/.dolt-backup/hq.new" ]; then ok "scenario 17d (restore fails): exits 1, hq.new intact, hq not created"; else bad "scenario 17d: expected exit 1 with hq.new left in place, got rc=$RC"; fi
if grep -qF "SEM BACKUP LOCAL" "$ROOT17D/out.log" 2>/dev/null; then ok "scenario 17d: logged the SEM BACKUP LOCAL alarm"; else bad "scenario 17d: missing the SEM BACKUP LOCAL alarm line"; fi
rm -rf "$ROOT17D" 2>/dev/null

# Scenario 17e: RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1 -> nothing restored or
# moved, rc 0 (a dry-run is not a failure), hq.new intact.
ROOT17E="/tmp/reseed-selftest-s17e.$$"
setup_scenario "$ROOT17E" 5 5 20000
mv "$ROOT17E/city/.dolt-backup/hq" "$ROOT17E/city/.dolt-backup/hq.new"
RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1 run_cli "$ROOT17E" --promote-new-after-release hq
if [ "$RC" -eq 0 ] && [ ! -e "$ROOT17E/city/.dolt-backup/hq" ] && [ -d "$ROOT17E/city/.dolt-backup/hq.new" ] && grep -qF "DRY-RUN" "$ROOT17E/out.log" 2>/dev/null && ! grep -qF "PROMOVIDO" "$ROOT17E/out.log" 2>/dev/null; then ok "scenario 17e (DRY_RUN=1): exits 0, hq.new untouched, log says DRY-RUN"; else bad "scenario 17e: the standalone promotion must honor RESEED_RELEASE_MANIFESTLESS_PRIMARY_DRY_RUN=1 (rc=$RC)"; fi
rm -rf "$ROOT17E" 2>/dev/null

# Scenario 18: bad CLI usage aborts BEFORE touching anything (S3 never contacted).
ROOT18="/tmp/reseed-selftest-s18.$$"
setup_scenario "$ROOT18" 5 5 20000
run_cli "$ROOT18" --release-manifestless-primary hq --bogus
if [ "$RC" -ne 0 ] && grep -qF "argumento desconhecido" "$ROOT18/out.log" 2>/dev/null && [ ! -s "$ROOT18/aws-calls.log" ]; then ok "scenario 18a (--release-manifestless-primary hq --bogus): refused before any S3 call, non-zero exit"; else bad "scenario 18a: an unknown flag must abort up front (rc=$RC)"; fi
run_cli "$ROOT18" --promote-new-after-release
if [ "$RC" -ne 0 ] && grep -qF "uso:" "$ROOT18/out.log" 2>/dev/null; then ok "scenario 18b (--promote-new-after-release with no db): usage + non-zero exit"; else bad "scenario 18b: a missing db name must print usage and fail (rc=$RC)"; fi
rm -rf "$ROOT18" 2>/dev/null

# ═══════════════════════════════════════════════════════════════════════════
# Part 3 (ga-6xo4r0): post-swap S3 sync + per-db fingerprint publish — the
# fix for "S3 backup fingerprint (once/day) can be outpaced by ad hoc
# disk-pressure reseeds, silently freezing residue-reclaim for healthy dbs".
# ═══════════════════════════════════════════════════════════════════════════
echo "── post-swap fingerprint publish (ga-6xo4r0) — stubbed aws, real subprocess ──"

# ── Scenario 9 (THE regression test for this bead): ad hoc reseed for 'hq'
#    with an EXISTING multi-db _meta/latest.json already on "S3" (seeded via
#    FAKE_S3_META_SEED_FILE) whose hq entry is STALE (yesterday) and whose
#    sibling 'otherdb' entry is untouched. Proves three things: (1) the swap
#    triggers a real S3 sync of the promoted backup, (2) the merge refreshes
#    ONLY hq's own entry, byte-for-byte preserving otherdb's, and (3) feeding
#    what actually got published into residue-reclaim's OWN gate
#    (_should_release_residue) now says RELEASE for hq — not just that the
#    settle window cleared, the actual eligibility clock this bead is about.
ROOT9="/tmp/reseed-selftest-s9.$$"
setup_scenario "$ROOT9" 5 5 200
cat > "$ROOT9/seed-meta.json" <<'JSON'
{
  "run_utc": "2026-09-20T04:00:00Z",
  "databases": {
    "hq": {"issues": 999, "backup_size": "999M", "run_utc": "2026-09-20T04:00:00Z"},
    "otherdb": {"issues": 42, "backup_size": "7M", "run_utc": "2026-09-20T04:00:00Z"}
  }
}
JSON
run_scenario "$ROOT9" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_S3_META_SEED_FILE="$ROOT9/seed-meta.json"
if [ "$RC" -eq 0 ]; then ok "scenario 9 (ad hoc reseed + fingerprint publish): exits 0"; else bad "scenario 9: expected exit 0, got $RC — $(tail -5 "$ROOT9/out.log")"; fi
if [ -d "$ROOT9/city/.dolt-backup/hq.old" ]; then ok "scenario 9: normal swap still produces .old (unchanged)"; else bad "scenario 9: expected .old to exist"; fi
if grep -qF "s3://urblink-dolt-backups/hq/" "$ROOT9/s3-sync.log" 2>/dev/null; then ok "scenario 9: the promoted backup was actually synced to S3 (the off-box mirror this bead's fix adds)"; else bad "scenario 9: missing the expected 'aws s3 sync' call to hq's S3 prefix"; fi
if [ "$(cat "$ROOT9/s3-sync-checksum-env.log" 2>/dev/null)" = "when_required" ]; then ok "scenario 9: the real child 'aws s3 sync' subprocess (this bead's NEW upload call site) inherits AWS_REQUEST_CHECKSUM_CALCULATION=when_required (ga-tyaozh protection)"; else bad "scenario 9: child aws subprocess did not see AWS_REQUEST_CHECKSUM_CALCULATION=when_required (saw '$(cat "$ROOT9/s3-sync-checksum-env.log" 2>/dev/null)') — this NEW upload call site is unprotected against the ga-tyaozh defect"; fi
if grep -q "S3 fingerprint refresh OK" "$ROOT9/out.log" 2>/dev/null; then ok "scenario 9: publish logged as OK"; else bad "scenario 9: missing the fingerprint-refresh-OK log line"; fi
if [ -f "$ROOT9/s3-meta-uploaded.json" ]; then ok "scenario 9: a merged _meta/latest.json was actually uploaded"; else bad "scenario 9: no fingerprint was uploaded at all"; fi

python3 - "$ROOT9/seed-meta.json" "$ROOT9/s3-meta-uploaded.json" "$FAKE_RESTORED_HEAD" > "$ROOT9/merge-check.log" 2>&1 <<'PYCHECK'
import json, sys
seed_path, uploaded_path, head_expect = sys.argv[1], sys.argv[2], sys.argv[3]
with open(seed_path) as f:
    seed = json.load(f)
with open(uploaded_path) as f:
    uploaded = json.load(f)

ok = True
if uploaded.get("databases", {}).get("otherdb") != seed["databases"]["otherdb"]:
    print("FAIL: otherdb entry was NOT preserved byte-for-byte by the merge — got", uploaded.get("databases", {}).get("otherdb"))
    ok = False
else:
    print("PASS: otherdb entry preserved untouched by the merge (never clobbered by an ad hoc reseed of a DIFFERENT db)")

hq = uploaded.get("databases", {}).get("hq")
if not isinstance(hq, dict) or not hq.get("run_utc"):
    print("FAIL: hq entry missing or has no run_utc in the uploaded doc:", hq)
    ok = False
elif hq.get("run_utc") == seed["databases"]["hq"]["run_utc"]:
    print("FAIL: hq's run_utc was not refreshed — still the stale seeded value", hq.get("run_utc"))
    ok = False
else:
    print("PASS: hq's run_utc was refreshed to a fresh value (" + hq.get("run_utc") + "), distinct from the stale seeded one")

# ga-ke5w2ie.29: the entry the reseed replaces carries the head of the backup it restored (the weekly restore drill needs it)
if not isinstance(hq, dict) or hq.get("head") != head_expect:
    print("FAIL: hq's entry has head", repr(hq.get("head") if isinstance(hq, dict) else None), "instead of the restored backup's", head_expect)
    ok = False
else:
    print("PASS: hq's entry carries the head of the restored backup (the weekly restore drill can use it)")

sys.exit(0 if ok else 1)
PYCHECK
cat "$ROOT9/merge-check.log"
while read -r line; do
  case "$line" in "PASS:"*) PASS=$((PASS+1)) ;; "FAIL:"*) FAIL=$((FAIL+1)) ;; esac
done < "$ROOT9/merge-check.log"

# The actual bug this bead is about: feed what got published into
# residue-reclaim's OWN gate and confirm it now says release. Fabricates an
# .old mtime STRICTLY before the published run_epoch and a "now" comfortably
# past the settle window — proving the GATE logic accepts this fix's own
# output deterministically, without depending on real wall-clock timing
# inside a fast hermetic test (where old_mtime and run_epoch could otherwise
# legitimately land in the same wall-clock second).
( DOLT_BACKUP_RESIDUE_RECLAIM_LIB=1 . "$HERE/dolt-backup-residue-reclaim.sh"
  FP_OUT="$(mktemp)"
  _parse_fingerprint_to_file "$ROOT9/s3-meta-uploaded.json" "hq" "$FP_OUT"
  IFS="$(printf '\t')" read -r run_epoch size_bytes head < "$FP_OUT"
  rm -f "$FP_OUT"
  if [ -z "$run_epoch" ]; then
    echo "  FAIL: scenario 9: published fingerprint for hq did not parse (empty run_epoch)"
  else
    fabricated_old_mtime=$(( run_epoch - 1 ))
    fabricated_now=$(( run_epoch + 7200 + 10 ))
    if _should_release_residue "$fabricated_old_mtime" "$fabricated_now" 7200 "$run_epoch" 1 1; then
      echo "  PASS: scenario 9: residue-reclaim's OWN gate (_should_release_residue), fed this fix's published fingerprint, now says RELEASE for hq's .old — the actual bug this bead is about is closed"
    else
      echo "  FAIL: scenario 9: _should_release_residue still says spare even with this fix's own fresh fingerprint — gap not closed"
    fi
  fi
) > "$ROOT9/gate-check.log" 2>&1
cat "$ROOT9/gate-check.log"
grep -q "^  PASS:" "$ROOT9/gate-check.log" && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
rm -rf "$ROOT9" 2>/dev/null

# ── Scenario 9b (ga-gjfe78): the published fingerprint MARKS hq (and a sibling)
#    as FAILED — what dolt-s3-backup.sh writes now instead of dropping the db.
#    An ad hoc reseed that re-proves hq must merge a fresh, proper entry OVER
#    hq's failed mark (_publish_db_fingerprint replaces the whole
#    databases.<db> entry — the failed-mark design depends on that), while the
#    sibling's failed mark and an untouched good entry pass through byte-for-
#    byte: one db recovering never clears, or fakes, another db's status.
ROOT9B="/tmp/reseed-selftest-s9b.$$"
setup_scenario "$ROOT9B" 5 5 200
cat > "$ROOT9B/seed-meta.json" <<'JSON'
{
  "run_utc": "2026-09-25T07:04:02Z",
  "databases": {
    "hq": {"status": "failed", "reason": "sync", "last_ok_run_utc": "2026-09-20T07:00:00Z", "last_ok": {"issues": 7242, "head": "old", "backup_size": "13G"}},
    "otherdb": {"status": "failed", "reason": "s3", "last_ok_run_utc": null, "last_ok": null},
    "gooddb": {"issues": 3, "head": "g", "backup_size": "5M"}
  }
}
JSON
run_scenario "$ROOT9B" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_S3_META_SEED_FILE="$ROOT9B/seed-meta.json"
if [ "$RC" -eq 0 ]; then ok "scenario 9b (ad hoc reseed over a FAILED-marked hq): exits 0"; else bad "scenario 9b: expected exit 0, got $RC — $(tail -5 "$ROOT9B/out.log")"; fi
if [ -f "$ROOT9B/s3-meta-uploaded.json" ]; then ok "scenario 9b: a merged _meta/latest.json was uploaded"; else bad "scenario 9b: no fingerprint was uploaded"; fi
python3 - "$ROOT9B/seed-meta.json" "$ROOT9B/s3-meta-uploaded.json" > "$ROOT9B/merge-check.log" 2>&1 <<'PYCHECK'
import json, sys
seed = json.load(open(sys.argv[1]))
up = json.load(open(sys.argv[2]))
dbs = up.get("databases", {})
hq = dbs.get("hq")
if not isinstance(hq, dict) or hq.get("status", "ok") != "ok" or not hq.get("run_utc") or not hq.get("backup_size"):
    print("FAIL: hq still carries the failed mark (or lost its proof) after a successful re-prove:", hq)
else:
    print("PASS: hq's failed mark was replaced by a fresh proper entry (no failed status, run_utc + backup_size present)")
if dbs.get("otherdb") != seed["databases"]["otherdb"]:
    print("FAIL: the sibling's FAILED mark was not preserved byte-for-byte:", dbs.get("otherdb"))
else:
    print("PASS: the sibling db's FAILED mark passed through untouched (one db recovering never clears another)")
if dbs.get("gooddb") != seed["databases"]["gooddb"]:
    print("FAIL: an untouched good entry changed:", dbs.get("gooddb"))
else:
    print("PASS: an untouched good entry passed through byte-for-byte")
PYCHECK
cat "$ROOT9B/merge-check.log"
while read -r line; do
  case "$line" in "PASS:"*) PASS=$((PASS+1)) ;; "FAIL:"*) FAIL=$((FAIL+1)) ;; esac
done < "$ROOT9B/merge-check.log"
( DOLT_BACKUP_RESIDUE_RECLAIM_LIB=1 . "$HERE/dolt-backup-residue-reclaim.sh"
  P_OUT="$(mktemp)"
  : > "$P_OUT"; _parse_fingerprint_to_file "$ROOT9B/s3-meta-uploaded.json" "hq" "$P_OUT"
  [ -s "$P_OUT" ] && echo "  PASS: scenario 9b: after the merge the real parser reads hq as PROOF (the reseed re-proved it)" || echo "  FAIL: scenario 9b: hq should parse as proof after the reseed re-proved it"
  : > "$P_OUT"; _parse_fingerprint_to_file "$ROOT9B/s3-meta-uploaded.json" "otherdb" "$P_OUT"
  [ -s "$P_OUT" ] && echo "  FAIL: scenario 9b: the sibling's FAILED entry parsed as proof" || echo "  PASS: scenario 9b: the real parser still reads the sibling's FAILED entry as NO proof"
  rm -f "$P_OUT"
) > "$ROOT9B/parse-check.log" 2>&1
cat "$ROOT9B/parse-check.log"
while read -r line; do
  case "$line" in *"PASS:"*) PASS=$((PASS+1)) ;; *"FAIL:"*) FAIL=$((FAIL+1)) ;; esac
done < "$ROOT9B/parse-check.log"
rm -rf "$ROOT9B" 2>/dev/null

# ── Scenario 10 (ga-6xo4r0): the NEW post-swap S3 sync fails — must NEVER
#    unwind or fail the already-verified LOCAL swap (this bead's own
#    framing: "should a post-swap S3 failure unwind an already-verified
#    local promotion? almost certainly not"). Only the OFF-BOX proof is
#    delayed; the local backup itself is never in doubt.
ROOT10="/tmp/reseed-selftest-s10.$$"
setup_scenario "$ROOT10" 5 5 200
run_scenario "$ROOT10" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_S3_SYNC_FAIL=1
if [ "$RC" -eq 0 ]; then ok "scenario 10 (post-swap S3 sync fails): LOCAL swap still exits 0"; else bad "scenario 10: expected exit 0 (local swap succeeded regardless), got $RC — $(tail -5 "$ROOT10/out.log")"; fi
if [ -d "$ROOT10/city/.dolt-backup/hq.old" ]; then ok "scenario 10: .old still produced normally — the swap is unaffected by the S3 failure"; else bad "scenario 10: swap should be unaffected by an S3 sync failure"; fi
if grep -q "aws s3 sync FAILED" "$ROOT10/out.log" 2>/dev/null; then ok "scenario 10: sync failure logged distinctly"; else bad "scenario 10: missing the sync-failed log line"; fi
if grep -q "S3 fingerprint refresh FAILED" "$ROOT10/out.log" 2>/dev/null; then ok "scenario 10: non-fatal outcome logged (self-healing, retried on a future reseed)"; else bad "scenario 10: missing the non-fatal outcome log line"; fi
if [ -e "$ROOT10/s3-meta-uploaded.json" ]; then bad "scenario 10: fingerprint should never have been fetched/uploaded once the sync itself failed"; else ok "scenario 10: correctly never attempted the fingerprint fetch/merge after the sync failed"; fi
rm -rf "$ROOT10" 2>/dev/null

# ── Scenario 11 (ga-6xo4r0): the S3 sync succeeds but FETCHING the current
#    _meta/latest.json (to merge into) fails — must ABORT the publish
#    entirely rather than upload a partial doc that would erase every other
#    db's proof. Local swap still succeeds regardless (same non-fatal
#    contract as scenario 10).
ROOT11="/tmp/reseed-selftest-s11.$$"
setup_scenario "$ROOT11" 5 5 200
run_scenario "$ROOT11" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 FAKE_AWS_FINGERPRINT_OK=0
if [ "$RC" -eq 0 ]; then ok "scenario 11 (fingerprint fetch fails): LOCAL swap still exits 0"; else bad "scenario 11: expected exit 0, got $RC — $(tail -5 "$ROOT11/out.log")"; fi
if grep -q "could not fetch current _meta/latest.json" "$ROOT11/out.log" 2>/dev/null; then ok "scenario 11: fetch failure logged distinctly"; else bad "scenario 11: missing the fetch-failed log line"; fi
if [ -e "$ROOT11/s3-meta-uploaded.json" ]; then bad "scenario 11: NEVER upload a partial doc when the current one couldn't be fetched — this would clobber every other db's proof"; else ok "scenario 11: correctly aborted BEFORE any upload — no sibling db's proof was put at risk"; fi
rm -rf "$ROOT11" 2>/dev/null

# ── Scenario 12 (ga-6xo4r0): RESEED_PUBLISH_FINGERPRINT=0 → the whole new
#    step is skipped, reverting to the pre-fix behavior (swap only) — same
#    escape-hatch shape as RESEED_ALLOW_LOW_DISK.
ROOT12="/tmp/reseed-selftest-s12.$$"
setup_scenario "$ROOT12" 5 5 200
run_scenario "$ROOT12" FAKE_LIVE_COUNT=50 FAKE_RESTORED_COUNT=50 RESEED_PUBLISH_FINGERPRINT=0
if [ "$RC" -eq 0 ]; then ok "scenario 12 (kill switch on): exits 0"; else bad "scenario 12: expected exit 0, got $RC"; fi
if [ -d "$ROOT12/city/.dolt-backup/hq.old" ]; then ok "scenario 12: swap still happens normally"; else bad "scenario 12: swap should be unaffected by the kill switch"; fi
if grep -q "S3 fingerprint refresh SKIPPED" "$ROOT12/out.log" 2>/dev/null; then ok "scenario 12: escape hatch correctly logs SKIPPED"; else bad "scenario 12: missing the SKIPPED log line"; fi
if [ -e "$ROOT12/s3-sync.log" ] || [ -e "$ROOT12/s3-meta-uploaded.json" ]; then bad "scenario 12: kill switch should prevent ANY sync/publish call"; else ok "scenario 12: correctly made zero sync/publish calls with the kill switch on"; fi
rm -rf "$ROOT12" 2>/dev/null

echo ""
echo "── drift-guard: dolt-backup-reseed.sh wires _publish_after_swap into BOTH swap branches (ga-6xo4r0), each handing it the restored head (ga-ke5w2ie.29) ──"
if [ "$(grep -c '_publish_after_swap "\$DB" "\$BACKUP_DIR" "\$RESTORED_COUNT" "\$RESTORED_HEAD"' "$SCRIPT")" = "2" ]; then
  ok "_publish_after_swap is called from exactly the two successful-swap branches (normal + low-disk), each with the restored head — wiring is live, not dead code"
else
  bad "_publish_after_swap with the restored head is not called from exactly the two swap branches — wiring changed or regressed (a call without the head publishes an entry the weekly restore drill reads as UNKNOWN)"
fi
# the promotion of a <db>.new is the third publisher, and no call may publish without a head argument
if [ "$(grep -c '_publish_after_swap "\$db" "\$primary_dir" "\$restored_count" "\$restored_head"' "$SCRIPT")" = "1" ] \
   && [ "$(grep -c '^ *_publish_after_swap "' "$SCRIPT")" = "3" ]; then
  ok "the promotion of a <db>.new publishes through _publish_after_swap with its own restored head, and there are exactly three call sites (ga-ke5w2ie.29)"
else
  bad "_publish_after_swap call sites changed: the promotion's call with its restored head, or a fourth call that may carry no head (ga-ke5w2ie.29)"
fi

echo ""
echo "── drift-guard: AWS_REQUEST_CHECKSUM_CALCULATION export precedes both new upload call sites (ga-6xo4r0 / ga-tyaozh) ──"
EXPORT_LINE=$(grep -nF 'export AWS_REQUEST_CHECKSUM_CALCULATION=when_required' "$SCRIPT" | head -1 | cut -d: -f1)
if [ -z "$EXPORT_LINE" ]; then
  bad "export AWS_REQUEST_CHECKSUM_CALCULATION=when_required line not found in live script at all"
else
  ok "export line present in live script (line $EXPORT_LINE)"
  for marker in \
    '"$AWS" s3 sync "$local_dir/" "s3://$BUCKET/$db/"' \
    '"$AWS" s3 cp "$merged_file" "s3://$BUCKET/_meta/latest.json"' \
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

# ── drift-guard: dolt-s3-backup.sh actually wires the new classifiers/counter ──
echo "── drift-guard: dolt-s3-backup.sh wiring (ga-i99qsp) ──"
if grep -qF 'is_low_disk_proof_failed_refusal "$out"' "$S3_BACKUP_SCRIPT"; then
  ok "_reseed_staging_if_enabled calls is_low_disk_proof_failed_refusal — wiring is live"
else
  bad "_reseed_staging_if_enabled does NOT call is_low_disk_proof_failed_refusal — dead code"
fi
if grep -qF 'is_local_backup_lost_refusal "$out"' "$S3_BACKUP_SCRIPT"; then
  ok "_reseed_staging_if_enabled calls is_local_backup_lost_refusal — wiring is live"
else
  bad "_reseed_staging_if_enabled does NOT call is_local_backup_lost_refusal — dead code"
fi
if grep -qF '_margin_refusal_count_after_increment "$db"' "$S3_BACKUP_SCRIPT"; then
  ok "margin-refusal streak counter is wired into the margin-refusal branch"
else
  bad "margin-refusal streak counter NOT wired — invariant (d) regressed"
fi
if grep -qF '_margin_refusal_reset "$db"' "$S3_BACKUP_SCRIPT"; then
  ok "margin-refusal streak resets on reseed success"
else
  bad "margin-refusal streak never resets on success — would alarm on unrelated future streaks"
fi


# ── drift-guard: every path that DELETES the old local backup goes through the
#    manifest-closure proof (ga-gsnee8) ──
echo "── drift-guard: reseed's early deletion of the old backup is authorized only by the manifest-closure proof (ga-gsnee8) ──"
if grep -qF '_s3proof_repair_then_prove "$local_dir" "$db"' "$SCRIPT"; then
  ok "_s3_current_backup_verified delegates to _s3proof_repair_then_prove (the lib is executed, not reimplemented)"
else
  bad "_s3_current_backup_verified no longer calls _s3proof_repair_then_prove"
fi
if grep -qE '^\. .*dolt-backup-s3-proof\.sh"' "$SCRIPT"; then ok "reseed sources dolt-backup-s3-proof.sh"; else bad "reseed does not source dolt-backup-s3-proof.sh — _s3proof_repair_then_prove would be undefined"; fi
HEAD_OBJECT_HITS="$(grep -cF 's3api head-object' "$SCRIPT")"
# ga-qh8gkw: _release_manifestless_primary legitimately adds ONE head-object
# call — but only ever as one of THREE required checks (manifest presence +
# fingerprint newer-than-mtime + the strong _s3proof_s3_closure_ok restore
# proof), the same shape dolt-backup-residue-reclaim.sh already uses for .old
# residue. What this guard must still catch is head-object EVER standing in
# as the deletion proof BY ITSELF (the pre-ga-gsnee8 defect) — so it asserts
# the exact count AND that the stronger closure proof sits in the same
# function, not merely "zero head-object calls anywhere in the file".
#
# ga-bo08jp: _release_stale_new adds a SECOND one, under the same rule — one of
# several required checks next to _s3proof_s3_closure_ok and the primary's own
# local closure, never the proof by itself.
if [ "$HEAD_OBJECT_HITS" -eq 2 ]; then
  ok "exactly two head-object calls in reseed (ga-qh8gkw's _release_manifestless_primary + ga-bo08jp's _release_stale_new; none in the low-disk _s3_current_backup_verified path)"
else
  bad "expected exactly 2 head-object calls (ga-qh8gkw + ga-bo08jp), found $HEAD_OBJECT_HITS — a head-object proof may have crept back into (or vanished from) the low-disk path"
fi
# `awk … | grep -q` under pipefail is a race: grep -q leaves at its first match, the awk that is still scanning the rest of the file dies of
# SIGPIPE (141) and the pipeline fails although the text is there — the more surely the longer the file is after the function (measured with
# gawk 5.2 on Linux: it fails for the UNMODIFIED script too when run alone, and ga-ke5w2ie.29 lengthening the file flipped it inside this run).
# The bodies are captured once and grepped from a variable.
STALE_BODY="$(awk '/^_release_stale_new\(\)/,/^\}/' "$SCRIPT")"
MANIFESTLESS_BODY="$(awk '/^_release_manifestless_primary\(\)/,/^\}/' "$SCRIPT")"
if printf '%s\n' "$STALE_BODY" | grep -qF 's3api head-object' \
   && printf '%s\n' "$STALE_BODY" | grep -qF '_s3proof_s3_closure_ok "$db"' \
   && printf '%s\n' "$STALE_BODY" | grep -qF '_s3proof_local_closure_ok "$primary_dir"'; then
  ok "_release_stale_new pairs its head-object probe with BOTH closure proofs (S3 alone + the primary's local closure)"
else
  bad "_release_stale_new lacks the head-object + _s3proof_s3_closure_ok + _s3proof_local_closure_ok trio"
fi
N_STALE_RM=$(awk '/^_release_stale_new\(\)/,/^\}/' "$SCRIPT" | grep -c 'rm -rf ')
if [ "$N_STALE_RM" -eq 1 ] && printf '%s\n' "$STALE_BODY" | grep -qF '"$BACKUP_ROOT"/*.new)'; then
  ok "_release_stale_new has exactly one rm -rf, behind a \"\$BACKUP_ROOT\"/*.new case guard"
else
  bad "_release_stale_new: expected exactly one rm -rf behind a case guard on \"\$BACKUP_ROOT\"/*.new (found $N_STALE_RM rm -rf)"
fi
if printf '%s\n' "$MANIFESTLESS_BODY" | grep -qF 's3api head-object' \
   && printf '%s\n' "$MANIFESTLESS_BODY" | grep -qF '_s3proof_s3_closure_ok "$db"'; then
  ok "the one head-object call lives in _release_manifestless_primary ALONGSIDE the strong _s3proof_s3_closure_ok proof — never alone"
else
  bad "head-object is not paired with _s3proof_s3_closure_ok inside _release_manifestless_primary — would be the weak pre-ga-gsnee8 proof again"
fi
N_VERIFY=$(grep -c '_s3_current_backup_verified "\$DB" "\$BACKUP_DIR"' "$SCRIPT")
N_RM=$(grep -c 'rm -rf "\$BACKUP_DIR"' "$SCRIPT")
if [ "$N_VERIFY" = "2" ] && [ "$N_RM" = "$N_VERIFY" ]; then
  ok "exactly $N_RM place(s) delete the old backup and exactly as many proof call sites guard them (Passo 0.5 + Passo 1.5)"
else
  bad "deletion sites ($N_RM) and proof call sites ($N_VERIFY) diverge (want 2 and 2) — a deletion path may have lost its proof"
fi

# ═══ ga-gqllbc: a reseed is a successful NO-OP for an EPHEMERAL-staging db (hq) ═══════════════════
# Real subprocess against a throwaway city; dolt/gc/aws are stubs that LOG and FAIL, so a reseed that
# wrongly proceeded would show up as a recorded call (or an ABORTADO line), never as a real action.
echo "── ephemeral staging: reseed is a no-op (ga-gqllbc) ──"
EPH_T="$(mktemp -d "${TMPDIR:-/tmp}/reseed-eph.XXXXXX")"
mkdir -p "$EPH_T/bin" "$EPH_T/city/.gc/logs" "$EPH_T/city/.dolt-backup/hq"
for b in dolt gc aws; do printf '#!/bin/bash\necho "%s $*" >> "%s/calls.log"\nexit 1\n' "$b" "$EPH_T" > "$EPH_T/bin/$b"; chmod +x "$EPH_T/bin/$b"; done
printf 'sentinel' > "$EPH_T/city/.dolt-backup/hq/sentinel"
eph_run() { # <db> [env assignments...] — runs the script for real, returns its rc, leaves the log in $EPH_T/run.log
  local db="$1"; shift
  : > "$EPH_T/calls.log"; : > "$EPH_T/city/.gc/logs/dolt-backup-reseed.log"
  env -i HOME="$EPH_T" TMPDIR="$EPH_T" PATH="$EPH_T/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GC_CITY_PATH="$EPH_T/city" DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY=/usr/bin/true "$@" \
    timeout 60 /bin/bash "$SCRIPT" "$db" > "$EPH_T/run.log" 2>&1
}
eph_run hq DOLT_BACKUP_EPHEMERAL_DBS=hq; rc=$?
if [ "$rc" -eq 0 ] && grep -qF "staging EFÊMERO" "$EPH_T/run.log" && [ ! -s "$EPH_T/calls.log" ] && [ -f "$EPH_T/city/.dolt-backup/hq/sentinel" ]; then
  ok "hq (ephemeral): exit 0, says why, makes NO dolt/gc/aws call, and touches nothing in .dolt-backup/hq"
else bad "hq (ephemeral) was not a clean no-op (rc=$rc): $(tail -3 "$EPH_T/run.log" | tr '\n' '|') calls=$(tr '\n' '|' < "$EPH_T/calls.log")"; fi
eph_run hq; rc=$?
if [ "$rc" -eq 0 ] && grep -qF "staging EFÊMERO" "$EPH_T/run.log" && [ ! -s "$EPH_T/calls.log" ]; then
  ok "hq is ephemeral BY DEFAULT (no env, no conf) — the compact-routine / disk-floor-guard callers are covered without passing anything"
else bad "default hq is not a no-op (rc=$rc): $(tail -3 "$EPH_T/run.log" | tr '\n' '|')"; fi
eph_run hq DOLT_BACKUP_EPHEMERAL_DBS=hq RESEED_ALLOW_EPHEMERAL=1
if ! grep -qF "staging EFÊMERO" "$EPH_T/run.log"; then ok "RESEED_ALLOW_EPHEMERAL=1 lets a human reseed an ephemeral db (the guard steps aside)"
else bad "RESEED_ALLOW_EPHEMERAL=1 was ignored"; fi
eph_run hq DOLT_BACKUP_EPHEMERAL_DBS=
if ! grep -qF "staging EFÊMERO" "$EPH_T/run.log"; then ok "kill switch (empty list) → hq is reseeded as before"
else bad "kill switch ignored — hq still a no-op with an empty list"; fi
eph_run lexbh DOLT_BACKUP_EPHEMERAL_DBS=hq
if ! grep -qF "staging EFÊMERO" "$EPH_T/run.log"; then ok "a db that is NOT on the list (lexbh) is reseeded as before"
else bad "a non-ephemeral db was turned into a no-op"; fi
printf 'DOLT_BACKUP_EPHEMERAL_DBS=lexbh\n' > "$EPH_T/eph.env"
eph_run lexbh DOLT_BACKUP_EPHEMERAL_CONF="$EPH_T/eph.env"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF "staging EFÊMERO" "$EPH_T/run.log" && [ ! -s "$EPH_T/calls.log" ]; then ok "the conf file's list is honoured (lexbh listed → no-op)"
else bad "conf file not honoured (rc=$rc): $(tail -2 "$EPH_T/run.log" | tr '\n' '|')"; fi
# drift-guard: the check sits after every special mode and right before the normal flow
ln_guard="$(grep -n '_eph_is_ephemeral "\$DB"' "$SCRIPT" | tail -1 | cut -d: -f1)"
ln_run="$(grep -n '^_run_reseed "\$DB"' "$SCRIPT" | tail -1 | cut -d: -f1)"
ln_mode="$(grep -n 'if \[ "\$DB" = "--release-stale-new" \]' "$SCRIPT" | tail -1 | cut -d: -f1)"
if [ -n "$ln_guard" ] && [ -n "$ln_run" ] && [ -n "$ln_mode" ] && [ "$ln_mode" -lt "$ln_guard" ] && [ "$ln_guard" -lt "$ln_run" ]; then
  ok "drift-guard: the ephemeral check comes after the explicit modes (--release-*, --promote-*) and before the normal _run_reseed"
else bad "drift-guard: ephemeral check misplaced (mode@$ln_mode guard@$ln_guard run@$ln_run)"; fi
/bin/rm -rf "$EPH_T" 2>/dev/null

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
