#!/bin/bash
# dolt-backup-reseed-head-states.selftest.sh — ga-ke5w2ie.29, the cases around the repro in dolt-backup-reseed-head.selftest.sh
# (that file is locked by repro-lock: it proves the head gets published; this one proves what happens when it cannot be).
#
# The reseed reads the head of the backup it just restored (_reseed_head_of_restored) in three states that must never be
# folded into one: "falhou" (dolt failed or did not answer in time), "vazio" (no row: no `main`) and "ilegivel" (a row that
# is not a commit hash, or several). None of them may hold the swap back — the backup does not depend on the head — and none
# may be published as a head: the entry goes out with head "" (what the nightly publishes for "tried, could not read"), the
# log says why, and ONE alarm tells a human that the weekly restore drill reads that entry as UNKNOWN until the nightly writes its own.
#
# Like its sibling it runs the real script as a subprocess against a throwaway city with stub dolt/gc/aws/df/notify first on
# PATH; the bucket is a directory and the notifier a recorder, so nothing real is touched.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/dolt-backup-reseed.sh"
LAB="$HERE/dolt-restore-lab-mbp.sh"
NIGHTLY="$HERE/dolt-s3-backup.sh"
TEST_BASH="${RESEED_HEAD_TEST_BASH:-/bin/bash}"   # the bash the reseed runs under (the mini's is 3.2.57)
DB="whatsapp_automation"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "=== dolt-backup-reseed-head-states.selftest.sh ==="

HEAD_OLD="i6l17urfd2rqe0gabia8c43hjooi0do0"     # what the 04:00 nightly published for the db, before the reseed
HEAD_NEW="pm4c9tn0qe5u1a7k3b8rdv2f6hj0s9go"     # the tip of the backup the reseed restores and verifies
HEAD_LIVE="0123456789abcdefghijklmnopqrstuv"    # the live db's tip NOW: a valid hash that is NOT in the backup

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/reseed-head-states.XXXXXX")"
trap '[ -n "${HEAD_KEEP:-}" ] || rm -rf "$ROOT"' EXIT   # HEAD_KEEP=1 keeps the throwaway worlds for debugging

write_stubs() { # <bin dir>
  local b="$1"; mkdir -p "$b"
  printf '#!/bin/bash\necho "| $LIVE_COUNT |"\n' > "$b/gc"
  # dolt: the offline sync's calls, the restore, the restored copy's issue count, and its tip in the shape HEAD_MODE says
  cat > "$b/dolt" <<'STUB'
#!/bin/bash
args="$*"
case "$args" in
  *"SELECT @@port"*) echo 9999 ;;
  *"backup sync-url"*) dest="${args##*file://}"; mkdir -p "$dest"; dd if=/dev/zero of="$dest/new-backup.bin" bs=1M count=5 >/dev/null 2>&1 ;;
  *"backup restore"*) name="${@: -1}"; mkdir -p "./$name"; echo marker > "./$name/marker" ;;
  *"SELECT COUNT(*) FROM issues"*) echo "| $RESTORED_COUNT |" ;;
  *dolt_branches*"'main'"*)
    case "$PWD $args" in
      *"${DB_NAME}_verify"*)
        case "${HEAD_MODE:-ok}" in
          ok)             case "$args" in   # the CLI prints an ASCII table unless it is asked for csv
                            *"--result-format csv"*) printf 'hash\n%s\n' "$HEAD_NEW" ;;
                            *) printf '+------+\n| hash |\n+------+\n| %s |\n+------+\n' "$HEAD_NEW" ;;
                          esac ;;
          fail)           echo "Error 1105 (HY000): row read wait bigger than connection timeout" >&2; exit 3 ;;
          fail-with-hash) printf 'hash\n%s\n' "$HEAD_NEW"; echo "Error 1105 (HY000): aborted after the answer" >&2; exit 3 ;;
          hang)           exec sleep 30 ;;
          header-only)    printf 'hash\n' ;;
          nothing)        : ;;
          garbage)        printf 'hash\n%s\n' "not-a-commit-hash" ;;
          two-rows)       printf 'hash\n%s\n%s\n' "$HEAD_NEW" "$HEAD_LIVE" ;;
        esac ;;
      *) printf 'hash\n%s\n' "$HEAD_LIVE" ;;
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

# world <dir> <reseed|promote> — a throwaway city and a bucket holding the 04:00 nightly's fingerprint (the db WITH its head).
# reseed: live db 5M + old backup 5M, plenty of disk. promote: the primary was released and a "<db>.new" waits (manifest + 5M);
# the fake disk is big enough for the promotion's own reserve (Dolt floor + swap, 12288MB).
world() {
  local W="$1" kind="$2"
  mkdir -p "$W/bin" "$W/home" "$W/tmp" "$W/bucket/_meta" "$W/city/.gc/logs" "$W/city/.gc/runtime/packs/dolt" "$W/city/.beads/dolt/$DB" "$W/city/.dolt-backup"
  dd if=/dev/zero of="$W/city/.beads/dolt/$DB/live.bin" bs=1M count=5 >/dev/null 2>&1
  if [ "$kind" = promote ]; then
    mkdir -p "$W/city/.dolt-backup/$DB.new"; echo manifest > "$W/city/.dolt-backup/$DB.new/manifest"
    dd if=/dev/zero of="$W/city/.dolt-backup/$DB.new/new-backup.bin" bs=1M count=5 >/dev/null 2>&1
  else
    mkdir -p "$W/city/.dolt-backup/$DB"; dd if=/dev/zero of="$W/city/.dolt-backup/$DB/old.bin" bs=1M count=5 >/dev/null 2>&1
  fi
  printf 'data_dir: "%s"\nlistener:\n  host: 127.0.0.1\n  port: 52756\n' "$W/city/.beads/dolt" > "$W/city/.gc/runtime/packs/dolt/dolt-config.yaml"
  write_stubs "$W/bin"
  printf '{"run_utc": "2026-12-03T04:00:00Z", "databases": {\n  "%s": {"issues": 999, "head": "%s", "backup_size": "999M"}\n}}\n' "$DB" "$HEAD_OLD" > "$W/bucket/_meta/latest.json"
}

# run_script <dir> <total fake disk MB> <HEAD_MODE> <script args...> [VAR=val ...] — the real script under a clean environment; sets RC
run_script() {
  local W="$1" total="$2" mode="$3"; shift 3
  ( cd "$W" && env -i HOME="$W/home" TMPDIR="$W/tmp" OFFLINE_SYNC_TMP_ROOT="$W/tmp" PATH="$W/bin:$PATH" \
      GC_CITY_PATH="$W/city" RESEED_LOG="$W/reseed.log" DOLT_BIN=dolt GC_BIN=gc \
      SERVIDOR_APOSENTADO_FILE="$W/sem-marcador" DOLT_BACKUP_EPHEMERAL_DBS="" DOLT_BACKUP_EPHEMERAL_CONF="$W/sem-efemeros.env" \
      DOLT_BACKUP_RESIDUE_RECLAIM_NOTIFY="$W/bin/notify" \
      FAKE_CITY="$W/city" FAKE_TOTAL_MB="$total" FB="$W/bucket" NOTIFY_CALLS="$W/notify.calls" \
      LIVE_COUNT=50 RESTORED_COUNT=50 HEAD_NEW="$HEAD_NEW" HEAD_LIVE="$HEAD_LIVE" DB_NAME="$DB" HEAD_MODE="$mode" \
      ${RUN_ENV:-} timeout 120 "$TEST_BASH" "$SCRIPT" "$@" > "$W/out.log" 2>&1 )
  RC=$?
  : >> "$W/notify.calls"
}

# fp_get <latest.json> <db> <key> — one field of a db's entry; "<chave ausente>" when the entry has no such key,
# "<latest.json ilegível>" when the file or the entry cannot be read (never the same answer as a missing key or an empty value)
fp_get() {
  python3 -I -c 'import json,sys
try:
    e = json.load(open(sys.argv[1]))["databases"][sys.argv[2]]
    print(e[sys.argv[3]] if sys.argv[3] in e else "<chave ausente>")
except Exception:
    print("<latest.json ilegível>")' "$1" "$2" "$3" 2>/dev/null
}

# lab_meta <dir> <latest.json> <db> — the weekly restore drill's own reader (library mode): 0 = it can build its manifest,
# 1 = UNKNOWN, 97 = the helper could not be loaded (a harness problem)
lab_meta() {
  ( LABMBP_LIB=1 LABMBP_CITY="$1/city" LABMBP_STATE="$1/lab-state" . "$LAB" >/dev/null 2>&1 && [ -n "${PYHELP:-}" ] || exit 97
    "$PY" -I -c "$PYHELP" meta "$3" < "$2" 2>/dev/null )
}

# check_unread <label> <HEAD_MODE> <state word> [extra text the log must carry] — a reseed whose restored copy answers the head
# question in a way that is not a head: the swap and the publication go on, the entry carries head "" and ONE alarm goes out
check_unread() {
  local label="$1" mode="$2" state="$3" extra="${4:-}" W="$ROOT/unread-$2" latest n warn
  world "$W" reseed; run_script "$W" 200 "$mode" "$DB"; latest="$W/bucket/_meta/latest.json"
  if [ "$RC" -eq 0 ] && [ -d "$W/city/.dolt-backup/$DB.old" ] && [ -f "$W/city/.dolt-backup/$DB/new-backup.bin" ]; then
    ok "$label: the swap is not held back (rc=0, new backup in place)"
  else
    bad "$label: the unreadable head held the reseed back (rc=$RC): $(tail -3 "$W/out.log" | tr '\n' '|' | cut -c1-300)"; return
  fi
  if [ "$(fp_get "$latest" "$DB" head)" = "" ] && [ "$(fp_get "$latest" "$DB" issues)" = "50" ]; then
    ok "$label: the entry is published with head \"\" (never a made-up head) and its refreshed issues=50"
  else
    bad "$label: the published entry has head '$(fp_get "$latest" "$DB" head)' issues '$(fp_get "$latest" "$DB" issues)' (expected head \"\", issues 50)"
  fi
  # the extra text is looked for in the WARN line only: the reseed logs other lines of its own ("sem timeout de conexão", ...) that would match a loose word
  warn="$(grep -F "WARN head NÃO lido do backup restaurado de '$DB' — $state:" "$W/out.log")"
  if [ -n "$warn" ] && { [ -z "$extra" ] || printf '%s\n' "$warn" | grep -qF "$extra"; }; then
    ok "$label: the log names the state '$state'${extra:+ and carries '$extra'}"
  else
    bad "$label: no 'WARN head NÃO lido … — $state:'${extra:+ with '$extra'} in the log: $(grep -F 'head' "$W/out.log" | tr '\n' '|' | cut -c1-300)"
  fi
  n="$(grep -c . "$W/notify.calls")"
  if [ "$n" = "1" ] && grep -qF "head" "$W/notify.calls" && grep -qF "$DB" "$W/notify.calls"; then
    ok "$label: exactly ONE alarm, and it names the db and the head"
  else
    bad "$label: expected ONE alarm about the head, got $n: $(tr '\n' '|' < "$W/notify.calls" | cut -c1-300)"
  fi
  lab_meta "$W" "$latest" "$DB" >/dev/null; n=$?
  if [ "$n" -eq 1 ]; then ok "$label: the weekly drill reads that entry as UNKNOWN (as the alarm says)"; else bad "$label: the drill's reader answered rc=$n for the entry without a head (expected 1 = UNKNOWN)"; fi
}

echo "── the head of the restored backup is read, and published ──"
W="$ROOT/healthy"; world "$W" reseed; run_script "$W" 200 ok "$DB"
if [ "$RC" -eq 0 ] && [ "$(fp_get "$W/bucket/_meta/latest.json" "$DB" head)" = "$HEAD_NEW" ] && grep -qF "head do backup restaurado: $HEAD_NEW" "$W/out.log"; then
  ok "healthy reseed: head $HEAD_NEW published and logged"
else
  bad "healthy reseed: rc=$RC head='$(fp_get "$W/bucket/_meta/latest.json" "$DB" head)': $(tail -3 "$W/out.log" | tr '\n' '|' | cut -c1-300)"
fi
if [ ! -s "$W/notify.calls" ] && ! grep -qF "WARN head" "$W/out.log"; then ok "healthy reseed: no alarm and no WARN (a readable head is not news)"; else bad "healthy reseed raised an alarm or a WARN: $(tr '\n' '|' < "$W/notify.calls" | cut -c1-200)"; fi

echo "── the head cannot be read: three states, never folded into one ──"
check_unread "dolt fails (rc 3, error on stderr)" fail falhou "Error 1105"
check_unread "dolt fails AFTER printing a valid-looking hash (its stdout is not trusted)" fail-with-hash falhou "rc=3"
RUN_ENV="RESEED_HEAD_READ_TIMEOUT_SECS=1" check_unread "dolt does not answer in time" hang falhou "não respondeu em 1s (timeout)"
check_unread "only the header comes back (no main branch)" header-only vazio "só o cabeçalho"
check_unread "nothing at all comes back" nothing vazio "sem nenhuma linha"
check_unread "a row that is not a commit hash" garbage ilegivel "not-a-commit-hash"
check_unread "two rows come back" two-rows ilegivel "vieram 3 linhas"

echo "── the same, for a promoted <db>.new (--promote-new-after-release) ──"
for mode in ok fail; do
  W="$ROOT/promote-$mode"; world "$W" promote; run_script "$W" 30000 "$mode" --promote-new-after-release "$DB"; latest="$W/bucket/_meta/latest.json"
  if [ "$RC" -eq 0 ] && [ -d "$W/city/.dolt-backup/$DB" ] && [ ! -e "$W/city/.dolt-backup/$DB.new" ]; then
    ok "promotion (head $mode): $DB.new promoted to the primary (rc=0)"
  else
    bad "promotion (head $mode): not promoted (rc=$RC): $(tail -3 "$W/out.log" | tr '\n' '|' | cut -c1-300)"; continue
  fi
  if [ "$mode" = ok ]; then
    if [ "$(fp_get "$latest" "$DB" head)" = "$HEAD_NEW" ] && [ ! -s "$W/notify.calls" ]; then ok "promotion: the restored head $HEAD_NEW is published, no alarm"; else bad "promotion: head '$(fp_get "$latest" "$DB" head)', alarms: $(tr '\n' '|' < "$W/notify.calls" | cut -c1-200)"; fi
  else
    if [ "$(fp_get "$latest" "$DB" head)" = "" ] && [ "$(grep -c . "$W/notify.calls")" = "1" ] && grep -qF "WARN head NÃO lido do backup restaurado — falhou:" "$W/out.log"; then
      ok "promotion with an unreadable head: promoted anyway, head \"\", WARN in the log, ONE alarm"
    else
      bad "promotion with an unreadable head: head '$(fp_get "$latest" "$DB" head)', alarms $(grep -c . "$W/notify.calls"), log: $(grep -F 'head' "$W/out.log" | tr '\n' '|' | cut -c1-200)"
    fi
  fi
done

echo "── _reseed_head_of_restored: the branches that never reach dolt ──"
unit_head() { # <dir> <TMPDIR> → "rc|value|why"   (plain assignments: a prefix assignment on `.` would not outlive the source)
  ( TMPDIR="$2"; export TMPDIR; GC_CITY_PATH="$ROOT/city-unit"; RESEED_LOG="$ROOT/unit.log"; DOLT_BACKUP_EPHEMERAL_DBS=""; DOLT_BACKUP_RESEED_LIB=1
    . "$SCRIPT" >/dev/null 2>&1
    _reseed_head_of_restored "$1"; rc=$?; printf '%s|%s|%s' "$rc" "$RESEED_HEAD_VAL" "$RESEED_HEAD_WHY" )
}
mkdir -p "$ROOT/some-repo" "$ROOT/city-unit"
case "$(unit_head "$ROOT/does-not-exist" "$ROOT")" in "1||falhou: a cópia restaurada ("*") não existe"*) ok "a restored copy that does not exist is 'falhou', not 'vazio'" ;; *) bad "missing restored copy: '$(unit_head "$ROOT/does-not-exist" "$ROOT")'" ;; esac
case "$(unit_head "" "$ROOT")" in "1||falhou: a cópia restaurada (sem caminho)"*) ok "no path at all is 'falhou' too" ;; *) bad "empty path: '$(unit_head "" "$ROOT")'" ;; esac
case "$(unit_head "$ROOT/some-repo" "$ROOT/no-such-tmpdir")" in "1||falhou: não criei o arquivo temporário"*) ok "no room for the error file is 'falhou' (the read never started), never a head" ;; *) bad "unusable TMPDIR: '$(unit_head "$ROOT/some-repo" "$ROOT/no-such-tmpdir")'" ;; esac

# a good read and then a failed one in the SAME process: the failure must not leave the first read's head (or its reason) behind
unit_twice() {   # (the paths are built before the source: the script sets DB="${1:-}" at its top level and would clear ours)
  local W="$ROOT/unit-twice" good bad_dir; world "$W" reseed; good="$W/${DB}_verify"; bad_dir="$W/does-not-exist"; mkdir -p "$good"
  ( PATH="$W/bin:$PATH"; HEAD_NEW="$HEAD_NEW"; HEAD_LIVE="$HEAD_LIVE"; DB_NAME="$DB"; HEAD_MODE=ok; export PATH HEAD_NEW HEAD_LIVE DB_NAME HEAD_MODE
    TMPDIR="$W/tmp"; export TMPDIR; GC_CITY_PATH="$W/city"; RESEED_LOG="$W/unit.log"; DOLT_BACKUP_EPHEMERAL_DBS=""; DOLT_BACKUP_RESEED_LIB=1
    . "$SCRIPT" >/dev/null 2>&1
    _reseed_head_of_restored "$good"; first="$RESEED_HEAD_VAL"
    _reseed_head_of_restored "$bad_dir"; rc=$?
    printf '%s|%s|%s' "$first" "$rc" "$RESEED_HEAD_VAL" )
}
case "$(unit_twice)" in "$HEAD_NEW|1|") ok "a failed read after a good one leaves no head behind (the first read's value is reset)" ;; *) bad "good read then failed read in one process: '$(unit_twice)' (expected '$HEAD_NEW|1|')" ;; esac

echo "── the three copies of 'is this a commit hash?' agree: the reseed's, the nightly's and the lab's ──"
PROBES=("$HEAD_NEW" "$HEAD_OLD" "00000000000000000000000000000000" "vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv" \
        "${HEAD_NEW%?}" "${HEAD_NEW}0" "wm4c9tn0qe5u1a7k3b8rdv2f6hj0s9go" "PM4C9TN0QE5U1A7K3B8RDV2F6HJ0S9GO" \
        "pm4c9tn0qe5u1a7k3b8rdv2f6hj0s9g-" " m4c9tn0qe5u1a7k3b8rdv2f6hj0s9go" "" "abc*")
WANT="111100000000"   # four real-shaped hashes, then: 31 chars, 33 chars, a 'w', upper case, a '-', a space, empty, a glob
verdicts() { # <lib command> <predicate>
  ( eval "$1" >/dev/null 2>&1; for p in "${PROBES[@]}"; do if "$2" "$p"; then printf 1; else printf 0; fi; done )
}
V_RESEED="$(verdicts 'GC_CITY_PATH="$ROOT/city-unit" RESEED_LOG="$ROOT/unit.log" DOLT_BACKUP_RESEED_LIB=1 . "$SCRIPT"' _reseed_is_commit_hash)"
V_NIGHTLY="$(verdicts 'DOLT_S3_BACKUP_CITY="$ROOT/city-unit" DOLT_S3_BACKUP_LIB=1 . "$NIGHTLY"' _is_dolt_commit_hash)"
V_LAB="$(verdicts 'LABMBP_LIB=1 LABMBP_CITY="$ROOT/city-unit" LABMBP_STATE="$ROOT/lab-state" . "$LAB"' ishead)"
for pair in "reseed:$V_RESEED" "nightly:$V_NIGHTLY" "lab:$V_LAB"; do
  if [ "${pair#*:}" = "$WANT" ]; then ok "the ${pair%%:*}'s commit-hash rule gives $WANT on the probes"; else bad "the ${pair%%:*}'s commit-hash rule gives '${pair#*:}' on the probes, expected $WANT"; fi
done

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
