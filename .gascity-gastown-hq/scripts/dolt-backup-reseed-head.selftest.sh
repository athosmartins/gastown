#!/bin/bash
# dolt-backup-reseed-head.selftest.sh — ga-ke5w2ie.29: a reseed must publish, in _meta/latest.json, the head of the
# backup it just restored and verified. It published an entry without one.
#
# THE BUG (found by ga-ke5w2ie.22, 2026-12-02): _publish_db_fingerprint (dolt-backup-reseed.sh) replaces the db's entry in
# _meta/latest.json by {issues, backup_size, run_utc}. The nightly (dolt-s3-backup.sh) writes {issues, head, backup_size};
# dolt-restore-lab-mbp.sh, the weekly AS OF restore drill, reads databases.<db>.head and says UNKNOWN when it is not a
# commit hash. A reseed that runs OUTSIDE the nightly (dolt-compact-routine.sh right after it flattened a db,
# dolt-disk-floor-guard.sh at CRITICAL, by hand) therefore blinds the drill for that db until the next 04:00. The nightly's
# old head is no way out either: the drill itself warns that a head can be missing from the live db ("reescrito/flatten?").
# hq is not exposed (its staging is ephemeral and the reseed is a no-op for it), so this uses the WA, the db of ga-ke5w2ie.22.
#
# WHAT THE HEAD MUST BE: the drill counts every table AS OF the head in the LIVE db and demands the same counts in the
# restored S3 copy, so the head has to be a commit that is INSIDE the published backup. The reseed has exactly one place
# that knows that for sure: the restored verification copy (the same repo it already counts issues in). Asking the live
# db instead gives a newer tip than the backup holds (the city never stops writing; a promoted `<db>.new` can be days old).
# The fake dolt below answers the head question differently inside the restored copy (<db>_verify) than anywhere else, so
# a reseed that reads it from the wrong place publishes a hash the test recognises.
#
# This runs the WHOLE script as a subprocess (it ends every path with exit/die) against a throwaway city, with stub
# dolt/gc/aws/df/notify first on PATH; the bucket is a directory, the notifier is a recorder. Nothing real is touched.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/dolt-backup-reseed.sh"
LAB="$HERE/dolt-restore-lab-mbp.sh"
TEST_BASH="${RESEED_HEAD_TEST_BASH:-/bin/bash}"   # the bash the reseed runs under (the mini's is 3.2.57)
DB="whatsapp_automation"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "=== dolt-backup-reseed-head.selftest.sh ==="

# real-shaped Dolt commit hashes: 32 chars of [0-9a-v]
HEAD_OLD="i6l17urfd2rqe0gabia8c43hjooi0do0"     # what the 04:00 nightly published for the db, before the reseed
HEAD_NEW="pm4c9tn0qe5u1a7k3b8rdv2f6hj0s9go"     # the tip of the backup the reseed restores and verifies
HEAD_LIVE="0123456789abcdefghijklmnopqrstuv"    # the live db's tip NOW: a valid hash that is NOT in the backup
HEAD_OTHER="9r8q7p6o5n4m3l2k1j0ihgfedcbat5uv"   # the sibling db's head
for h in "$HEAD_OLD" "$HEAD_NEW" "$HEAD_LIVE" "$HEAD_OTHER"; do
  # an explicit character list, not a range: a-v depends on the locale under bash 3.2
  case "$h" in *[!0123456789abcdefghijklmnopqrstuv]*) shape=wrong ;; *) shape=ok ;; esac
  if [ "$shape" != ok ] || [ "${#h}" -ne 32 ]; then
    bad "fixture: '$h' is not a 32-char [0-9a-v] commit hash — the test would prove nothing"
    echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1
  fi
done

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/reseed-head.XXXXXX")"
trap '[ -n "${HEAD_KEEP:-}" ] || rm -rf "$ROOT"' EXIT   # HEAD_KEEP=1 keeps the throwaway world for debugging

write_stubs() { # <bin dir>
  local b="$1"; mkdir -p "$b"
  # the live server: the issue count (`| N |`); a head question gets a tip the backup does NOT hold
  cat > "$b/gc" <<'STUB'
#!/bin/bash
case "$*" in
  *dolt_branches*) printf '+------+\n| hash |\n+------+\n| %s |\n+------+\n' "$HEAD_LIVE" ;;
  *) echo "| $LIVE_COUNT |" ;;
esac
exit 0
STUB
  # dolt: the offline sync's own calls, the restore, the restored copy's issue count and its tip. Every call is recorded.
  cat > "$b/dolt" <<'STUB'
#!/bin/bash
args="$*"
echo "$PWD :: $args" >> "$DOLT_CALLS"
case "$args" in
  *"SELECT @@port"*) echo 9999 ;;
  *"backup sync-url"*) dest="${args##*file://}"; mkdir -p "$dest"; dd if=/dev/zero of="$dest/new-backup.bin" bs=1M count=5 >/dev/null 2>&1 ;;
  *"backup restore"*) name="${@: -1}"; mkdir -p "./$name"; echo marker > "./$name/marker" ;;
  *"SELECT COUNT(*) FROM issues"*) echo "| $RESTORED_COUNT |" ;;
  *dolt_branches*"'main'"*)
    case "$PWD $args" in
      *"${DB_NAME}_verify"*) printf 'hash\n%s\n' "$HEAD_NEW" ;;   # asked inside the restored backup (cwd or --data-dir): its own tip
      *)                     printf 'hash\n%s\n' "$HEAD_LIVE" ;;  # anywhere else: the live db, which has moved on
    esac ;;
esac
exit 0
STUB
  cat > "$b/df" <<'STUB'
#!/bin/bash
used_kb=$(du -sk "$FAKE_CITY" 2>/dev/null | awk '{print $1}'); [ -n "$used_kb" ] || used_kb=0
free_kb=$(( FAKE_TOTAL_MB * 1024 - used_kb )); [ "$free_kb" -lt 0 ] && free_kb=0
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "fake 1 1 $free_kb 1% /System/Volumes/Data"
STUB
  printf '#!/bin/bash\necho "$*" >> "$NOTIFY_CALLS"\n' > "$b/notify"
  # aws: the bucket is a directory ($FB/<key>); `s3 sync <dir>/ s3://B/<db>/` makes the prefix a copy of <dir>
  cat > "$b/aws" <<'STUB'
#!/bin/bash
[ "${1:-}" = "s3" ] || exit 0
op="${2:-}"; shift 2
case "$op" in
  cp)
    src="$1"; dst="$2"
    case "$src" in
      s3://*) key="${src#s3://*/}"; [ -f "$FB/$key" ] || exit 1; cp "$FB/$key" "$dst" ;;
      *)      key="${dst#s3://*/}"; mkdir -p "$FB/$(dirname "$key")"; cp "$src" "$FB/$key" ;;
    esac ;;
  sync)
    dir="${1%/}"; key="${2#s3://*/}"; key="${key%/}"; rm -rf "$FB/$key"; mkdir -p "$FB/$key"
    for f in "$dir"/*; do [ -f "$f" ] && cp "$f" "$FB/$key/"; done ;;
esac
exit 0
STUB
  chmod +x "$b"/*
}

# build_world <dir> — a throwaway city (live db 5M, old backup 5M, 200M "disk": the normal path, plenty of margin) and a
# bucket that already holds the 04:00 nightly's fingerprint: the db with ITS head, and a sibling db with another
build_world() {
  local E="$1"
  mkdir -p "$E/bin" "$E/home" "$E/tmp" "$E/bucket/_meta" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" \
           "$E/city/.beads/dolt/$DB" "$E/city/.dolt-backup/$DB"
  dd if=/dev/zero of="$E/city/.beads/dolt/$DB/live.bin" bs=1M count=5 >/dev/null 2>&1
  dd if=/dev/zero of="$E/city/.dolt-backup/$DB/old.bin" bs=1M count=5 >/dev/null 2>&1
  printf 'data_dir: "%s"\nlistener:\n  host: 127.0.0.1\n  port: 52756\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  write_stubs "$E/bin"
  printf '{"run_utc": "2026-12-03T04:00:00Z", "databases": {\n  "%s": {"issues": 999, "head": "%s", "backup_size": "999M"},\n  "otherdb": {"issues": 42, "head": "%s", "backup_size": "7M"}\n}}\n' \
    "$DB" "$HEAD_OLD" "$HEAD_OTHER" > "$E/seed-meta.json"
  cp "$E/seed-meta.json" "$E/bucket/_meta/latest.json"
}

# run_reseed <dir> — the real script, under a clean environment; sets RC
run_reseed() {
  local E="$1"
  # OFFLINE_SYNC_TMP_ROOT: the offline sync clones under /tmp unless told otherwise and wants that on the data_dir's volume
  ( cd "$E" && env -i HOME="$E/home" TMPDIR="$E/tmp" OFFLINE_SYNC_TMP_ROOT="$E/tmp" PATH="$E/bin:$PATH" \
      GC_CITY_PATH="$E/city" RESEED_LOG="$E/reseed.log" DOLT_BIN=dolt GC_BIN=gc \
      SERVIDOR_APOSENTADO_FILE="$E/sem-marcador" DOLT_BACKUP_EPHEMERAL_DBS="" DOLT_BACKUP_EPHEMERAL_CONF="$E/sem-efemeros.env" \
      DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$E/bin/notify" \
      FAKE_CITY="$E/city" FAKE_TOTAL_MB=200 FB="$E/bucket" DOLT_CALLS="$E/dolt.calls" NOTIFY_CALLS="$E/notify.calls" \
      LIVE_COUNT=50 RESTORED_COUNT=50 HEAD_NEW="$HEAD_NEW" HEAD_LIVE="$HEAD_LIVE" DB_NAME="$DB" \
      timeout 120 "$TEST_BASH" "$SCRIPT" "$DB" > "$E/out.log" 2>&1 )
  RC=$?
  : >> "$E/dolt.calls"; : >> "$E/notify.calls"
}

# fp_get <latest.json> <db> <key> — one field of a db's entry; "<chave ausente>" when the entry has no such key,
# "<latest.json ilegível>" when the file or the entry cannot be read (never the same answer as a missing key)
fp_get() {
  python3 -I -c 'import json,sys
try:
    e = json.load(open(sys.argv[1]))["databases"][sys.argv[2]]
    print(e[sys.argv[3]] if sys.argv[3] in e else "<chave ausente>")
except Exception:
    print("<latest.json ilegível>")' "$1" "$2" "$3" 2>/dev/null
}

# lab_meta <latest.json> <db> — what the weekly restore drill reads (the lab's OWN helper, loaded in library mode):
# prints "run_utc<TAB>head" and returns 0 when the drill can build its AS OF manifest; returns 1 when it would say UNKNOWN;
# returns 97 when the helper could not be loaded at all (a harness problem, never counted as the bug)
lab_meta() {
  ( LABMBP_LIB=1 LABMBP_CITY="$E/city" LABMBP_STATE="$E/lab-state" . "$LAB" >/dev/null 2>&1 && [ -n "${PYHELP:-}" ] || exit 97
    "$PY" -I -c "$PYHELP" meta "$2" < "$1" 2>/dev/null )
}

E="$ROOT/normal-path"
build_world "$E"
run_reseed "$E"
LATEST="$E/bucket/_meta/latest.json"

# ── the harness works: the reseed ran to its end, swapped the backup and published a refreshed entry for the db ──
if [ "$RC" -eq 0 ] && grep -qF "re-seed de '$DB' concluído com sucesso" "$E/out.log"; then
  ok "the reseed ran to its end for $DB (rc=0, 'concluído com sucesso')"
else
  bad "harness: the reseed did not run to its end (rc=$RC): $(tail -4 "$E/out.log" | tr '\n' '|' | cut -c1-400)"
  echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1
fi
if [ -d "$E/city/.dolt-backup/$DB.old" ] && [ -f "$E/city/.dolt-backup/$DB/new-backup.bin" ]; then
  ok "the normal swap happened (the new backup is in place, the old one is kept as $DB.old)"
else
  bad "harness: no swap happened: $(ls "$E/city/.dolt-backup" 2>/dev/null | tr '\n' ' ')"
fi
SEED_RUN="$(fp_get "$E/seed-meta.json" "$DB" run_utc)"; GOT_RUN="$(fp_get "$LATEST" "$DB" run_utc)"
if [ "$GOT_RUN" != "<chave ausente>" ] && [ "$GOT_RUN" != "<latest.json ilegível>" ] && [ "$GOT_RUN" != "$SEED_RUN" ]; then
  ok "the reseed published a fresh entry for $DB (run_utc $GOT_RUN, not the nightly's)"
else
  bad "harness: $DB's entry in the published latest.json was not refreshed (run_utc '$GOT_RUN'): $(grep -E 'fingerprint|aws' "$E/out.log" | tail -3 | tr '\n' '|' | cut -c1-300)"
fi
if [ "$(fp_get "$LATEST" "$DB" issues)" = "50" ]; then ok "…with the issue count of the restored copy (issues=50)"; else bad "$DB's issues in the published entry is '$(fp_get "$LATEST" "$DB" issues)', not the restored copy's 50"; fi
if [ "$(fp_get "$LATEST" otherdb head)" = "$HEAD_OTHER" ] && [ "$(fp_get "$LATEST" otherdb issues)" = "42" ]; then
  ok "the sibling db's entry passed through untouched (head and issues)"
else
  bad "the sibling db's entry changed: head='$(fp_get "$LATEST" otherdb head)' issues='$(fp_get "$LATEST" otherdb issues)'"
fi

# ── THE BUG: the published entry carries the head of the backup that was restored and verified ──
GOT_HEAD="$(fp_get "$LATEST" "$DB" head)"
if [ "$GOT_HEAD" = "$HEAD_NEW" ]; then
  ok "$DB's published entry carries the head of the restored backup ($HEAD_NEW)"
else
  case "$GOT_HEAD" in
    "$HEAD_OLD")  WHY="it is the nightly's OLD head, which the reseed's backup need not contain" ;;
    "$HEAD_LIVE") WHY="it is the LIVE db's tip, which the published backup does not hold" ;;
    *)            WHY="the reseed published its own entry with no head of the backup it verified" ;;
  esac
  bad "THE BUG: $DB's published head is '$GOT_HEAD', expected the restored backup's tip $HEAD_NEW — $WHY"
fi

# ── and what that costs: the weekly restore drill builds no AS OF manifest from the published entry ──
LAB_ROW="$(lab_meta "$LATEST" "$DB")"; LAB_RC=$?
if [ "$LAB_RC" -eq 97 ]; then
  bad "harness: could not load the lab's own helper from $LAB in library mode"
elif [ "$LAB_RC" -eq 0 ] && [ "${LAB_ROW%"$HEAD_NEW"}" != "$LAB_ROW" ]; then   # the row is "run_utc<TAB>head": it ends with the head
  ok "the weekly restore drill (dolt-restore-lab-mbp.sh) reads the published entry and gets the head $HEAD_NEW"
elif [ "$LAB_RC" -eq 0 ]; then
  bad "the weekly restore drill reads '$LAB_ROW' from the published entry, not the restored backup's head"
else
  bad "THE BUG: the weekly restore drill (dolt-restore-lab-mbp.sh) says UNKNOWN for $DB — the published entry has no usable head"
fi

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
