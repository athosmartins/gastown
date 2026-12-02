#!/bin/bash
# dolt-s3-backup-head.selftest.sh — ga-ke5w2ie.22: the nightly must record a db's head in
# _meta/latest.json even when `dolt_log` cannot answer.
#
# THE INCIDENT (found by ga-ke5w2ie.11, 2026-12-02): whatsapp_automation's entry in _meta/latest.json said
# "head": "" and the log said `head=?` on 30/11, 01/12 and 02/12. The nightly read the head with
# `SELECT commit_hash FROM <db>.dolt_log ORDER BY date DESC LIMIT 1`, which makes Dolt read and sort the db's
# WHOLE commit history; on the WA the server aborts it ("Error 1105 (HY000): row read wait bigger than
# connection timeout"), the error went to /dev/null, and the empty head was published as if nothing had
# happened. dolt-restore-lab-mbp.sh then had no commit to count AS OF and said UNKNOWN (rc 2) for the WA.
#
# This runs the WHOLE script (/bin/bash, like launchd) as a subprocess against a throwaway city, with stub
# dolt/aws/df/notify/gc/sleep first on PATH: a dolt that behaves like the WA's server — `dolt_log` aborts,
# `dolt_branches` answers at once, in the shape measured on a real Dolt 2.3.1 sql-server (header `hash`, then
# the 32-char commit hash). The city, the bucket, the notifier and the mailer are all fakes: nothing real is touched.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/dolt-s3-backup.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

echo "=== dolt-s3-backup-head.selftest.sh ==="

# a real Dolt commit hash: 32 chars of [0-9a-v] (taken from `dolt_branches` on a real 2.3.1 sql-server)
WA_HEAD="i6l17urfd2rqe0gabia8c43hjooi0do0"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/s3backup-head.XXXXXX")"
trap '[ -n "${HEAD_KEEP:-}" ] || rm -rf "$ROOT"' EXIT   # HEAD_KEEP=1 keeps the throwaway city for debugging

write_stubs() { # <bin dir>
  local b="$1"; mkdir -p "$b"
  cat > "$b/dolt" <<'STUB'
#!/bin/bash
# fake dolt shaped like the WA's server: dolt_log aborts (a long history), dolt_branches answers at once.
# Every query it is asked is recorded; one it does not model goes to $HEAD_UNMODELLED (and is asserted empty).
q=""; while [ $# -gt 0 ]; do [ "$1" = "-q" ] && q="$2"; shift; done
echo "$q" >> "$HEAD_CALLS"
case "$q" in
  "SHOW DATABASES") printf 'Database\ninformation_schema\nwhatsapp_automation\n' ;;
  "SELECT 1") echo 1 ;;
  *"CALL DOLT_BACKUP('add'"*) d="$(printf '%s' "$q" | sed -n "s#.*'file://\([^']*\)'.*#\1#p")"; [ -n "$d" ] && mkdir -p "$d" ;;
  *"dolt_log"*)
    echo "error on line 1 for query $q: Error 1105 (HY000): row read wait bigger than connection timeout" >&2; exit 1 ;;
  *"dolt_branches"*"'main'"*) printf 'hash\n%s\n' "$HEAD_HASH" ;;
  *"SELECT COUNT(*)"*) printf 'COUNT(*)\n5\n' ;;
  *"CALL DOLT_BACKUP('sync'"*) ;;
  *) echo "$q" >> "$HEAD_UNMODELLED" ;;
esac
exit 0
STUB
  cat > "$b/df" <<'STUB'
#!/bin/bash
printf 'Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted\n/dev/fake 9999999 1 5000000 1%% 1 1 1%% /System/Volumes/Data\n'
STUB
  printf '#!/bin/bash\nexit 0\n' > "$b/sleep"
  printf '#!/bin/bash\necho "$*" >> "$HEAD_NOTIFY"\n' > "$b/notify"
  printf '#!/bin/bash\nexit 0\n' > "$b/gc"
  printf '#!/bin/bash\nexit 0\n' > "$b/fake_mail"
  # fake aws: the bucket is a directory ($FB/<key>)
  cat > "$b/aws" <<'STUB'
#!/bin/bash
[ "$1" = "--version" ] && { echo "aws-cli/fake"; exit 0; }
sub="$1"; shift
case "$sub" in
  s3)
    op="$1"; shift
    case "$op" in
      cp)
        src="$1"; dst="$2"
        case "$src" in
          s3://*) key="${src#s3://*/}"; [ -f "$FB/$key" ] || exit 1; cp "$FB/$key" "$dst"; exit 0 ;;
          *)      key="${dst#s3://*/}"; mkdir -p "$FB/$(dirname "$key")"; cp "$src" "$FB/$key"; exit 0 ;;
        esac ;;
      sync)
        dir="${1%/}"; dst="$2"; key="${dst#s3://*/}"; key="${key%/}"; mkdir -p "$FB/$key"
        for f in "$dir"/*; do [ -f "$f" ] && cp "$f" "$FB/$key/$(basename "$f")"; done
        exit 0 ;;
    esac ;;
esac
exit 99
STUB
  chmod +x "$b"/*
}

E="$ROOT/wa-long-history"
mkdir -p "$E/tmp" "$E/home" "$E/bucket" "$E/city/.gc/logs" "$E/city/.gc/runtime/packs/dolt" "$E/city/.beads/dolt/whatsapp_automation"
write_stubs "$E/bin"
printf 'listener:\n  port: 43210\ndata_dir: "%s"\n' "$E/city/.beads/dolt" > "$E/city/.gc/runtime/packs/dolt/dolt-config.yaml"
echo live > "$E/city/.beads/dolt/whatsapp_automation/blob"
LOG="$E/city/.gc/logs/dolt-s3-backup.log"
LATEST="$E/bucket/_meta/latest.json"

if ! grep -qF 'CITY="${DOLT_S3_BACKUP_CITY:-' "$SCRIPT" || ! grep -qF 'NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-' "$SCRIPT"; then
  # fail-safe: a script without the seams would run against the REAL city (log, streak counter, push)
  bad "the script under test has no DOLT_S3_BACKUP_CITY/NOTIFY override — running it would touch the REAL city; NOT run"
  echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="; exit 1
fi

env -i HOME="$E/home" TMPDIR="$E/tmp" PATH="$E/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  DOLT_S3_BACKUP_CITY="$E/city" DOLT_S3_BACKUP_NOTIFY="$E/bin/notify" BACKUP_FAIL_FAKE_MAIL="$E/bin/fake_mail" \
  RESEED_AFTER_UPLOAD=0 DOLT_BACKUP_EPHEMERAL_DBS="" FB="$E/bucket" CALLS="$E/aws.calls" \
  HEAD_CALLS="$E/dolt.calls" HEAD_UNMODELLED="$E/unmodelled.calls" HEAD_NOTIFY="$E/notify.calls" HEAD_HASH="$WA_HEAD" \
  timeout 120 /bin/bash "$SCRIPT" > "$E/run.out" 2>&1
RC=$?
: >> "$E/unmodelled.calls"; : >> "$E/notify.calls"; : >> "$E/dolt.calls"

# ── the harness itself works: the backup of the WA ran to its end (so a missing head below is about the head) ──
if [ "$RC" -eq 0 ] && grep -qF 'whatsapp_automation: OK (issues=5' "$LOG"; then
  ok "the nightly ran to its end for whatsapp_automation (rc=0, 'whatsapp_automation: OK')"
else
  bad "the harness did not run the backup of whatsapp_automation (rc=$RC): $(tail -5 "$LOG" 2>/dev/null | tr '\n' '|') $(tail -3 "$E/run.out" | tr '\n' '|')"
fi
if [ ! -s "$E/unmodelled.calls" ]; then
  ok "every query the nightly sent is one the stub models (the fake answers what the code really asks)"
else
  bad "the nightly sent queries the stub does not model: $(tr '\n' '|' < "$E/unmodelled.calls")"
fi

# ── THE BUG: the published fingerprint carries the WA's head ──
# vazio (arquivo sem a chave) → "<chave ausente>"; falhou/ilegível (arquivo ausente ou JSON inválido) → "<latest.json ilegível>"
GOT="$(python3 -I -c 'import json,sys
try:
    d = json.load(open(sys.argv[1]))
    print(d["databases"][sys.argv[2]].get("head", "<chave ausente>"))
except Exception:
    print("<latest.json ilegível>")' "$LATEST" whatsapp_automation 2>/dev/null)"
if [ "$GOT" = "$WA_HEAD" ]; then
  ok "_meta/latest.json carries the WA's head ($WA_HEAD) although dolt_log aborts on its history"
else
  bad "WA head in latest.json is '$GOT' (expected $WA_HEAD): dolt_log aborts on a long history and the nightly published an empty head"
fi
if grep -qF "whatsapp_automation: OK (issues=5 head=$WA_HEAD " "$LOG"; then
  ok "the log line records the head ($WA_HEAD), not 'head=?'"
else
  bad "the OK line of the log does not carry the head: $(grep 'whatsapp_automation: OK' "$LOG" | tr '\n' '|')"
fi

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
