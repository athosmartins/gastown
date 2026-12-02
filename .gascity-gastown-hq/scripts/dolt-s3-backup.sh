#!/bin/bash
# dolt-s3-backup.sh — OFF-BOX (S3) backup of the city's Dolt bead stores.
#
# WHY: the single Dolt server (port from gc dolt status) holds every rig's beads —
# issues, mail, work history, and sensitive debt/CPF work. `gc doctor` flagged that
# NO off-box backup existed: a disk/host loss would lose it all. This closes that gap.
#
# MECHANISM (empirically chosen for Dolt 2.1.8 — see the header of the commit / report):
#   Dolt 2.1.8 does NOT accept a plain s3:// backup URL ("unknown url scheme: 's3'"),
#   and its aws:// scheme REQUIRES a DynamoDB manifest table (extra infra + couples
#   restore to DynamoDB). So we use the canonical Gas Town two-stage pattern, off-boxed
#   to S3 instead of iCloud:
#     1. native, transactionally-consistent  CALL DOLT_BACKUP('sync', <db>-backup)
#        -> a LOCAL file:// staging store at .dolt-backup/<db> (also what gc doctor
#        checks for; kept because it makes both stages INCREMENTAL and enables an
#        instant local restore).
#        ⚠️ CORRECTED DOCTRINE (ga-8f1uh0, 2026-09-16): the line that used to be here
#        ("Dolt GCs on backup, so staging << live noms") is FALSE — dolt-backup-reseed.sh
#        (ga-ydrg9) already found and documented this: DOLT_BACKUP sync is APPEND-ONLY
#        and never shrinks when the live source is compacted/squashed, so staging only
#        ever grows. Measured 2026-09-16: hq alone was 13G local vs 6.9G live (~2x),
#        gastown ~3x, whatsapp_automation ~2.6x — and it crashed Dolt twice that day on
#        "no space left on device". See _reseed_staging_if_enabled below for the fix.
#        ⚠️ EPHEMERAL STAGING (ga-gqllbc, 2026-10-01): for the dbs listed by
#        dolt-backup-ephemeral-lib.sh (default: hq) stage 1 is NOT permanent. hq's 9.5GB staging
#        was the difference between the gate's pre-review running or starving for disk, and the
#        nightly's own 150% disk gate refused for the space that staging itself held. For such a
#        db this script (a) skips the server-mediated sync and builds the staging with the
#        server-free offline sync, (b) uploads it as in stage 2, (c) PROVES S3 holds an identical,
#        restorable copy (dolt-backup-s3-proof.sh), and only then (d) deletes the staging
#        (_eph_release_after_success) — also after a night refused for disk, when the existing
#        staging is mirrored to S3 first. mol-dog-backup skips such a db; reseed is a no-op for it.
#        Kill switch: an empty DOLT_BACKUP_EPHEMERAL_DBS (see the lib's header).
#     2. aws s3 sync .dolt-backup/<db>/ -> s3://<bucket>/<db>/  (incremental; --delete
#        prunes orphans; bucket VERSIONING retains history so a stable prefix gives
#        point-in-time recovery without a full copy per day).
#
# SAFETY: READ + export only. Never stops/restarts Dolt, never touches a live .dolt or
# noms/LOCK. If the server is unreachable at the preflight check it retries a few times
# with spaced waits (ga-abrbt: a transient blip used to cost the whole day), then SKIPS
# if still unreachable (never restarts, at any point). Silent on success (Athos
# preference); notifies via `notify` only on failure. Bounded by per-db timeouts
# and a single-instance lock. Restore procedure: see RESTORE section at the bottom.
set -uo pipefail

# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dolt-offline-backup-sync.sh"
# ga-btnq6h: manifest-closure proof + additive mirror, shared with dolt-gc-maintenance.sh.
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dolt-backup-s3-proof.sh"
# ga-gqllbc: which dbs (hq) keep NO permanent local staging, and the guarded release of it.
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dolt-backup-ephemeral-lib.sh"

# ga-ua269q: DOLT_S3_BACKUP_CITY / DOLT_S3_BACKUP_NOTIFY exist so the selftest can run this
# whole script as a subprocess against a throwaway city with stub binaries (the nightly's
# real failure sequence cannot be reproduced any other way). launchd never sets them.
CITY="${DOLT_S3_BACKUP_CITY:-/Users/athos/gt/.gascity-gastown-hq}"
# ga-gqllbc: the ephemeral-staging conf lives in THIS city (a selftest's throwaway city has its own).
export DOLT_BACKUP_EPHEMERAL_CONF="${DOLT_BACKUP_EPHEMERAL_CONF:-$CITY/.gc/config/dolt-backup-ephemeral.env}"
DOLT_CFG="$CITY/.gc/runtime/packs/dolt/dolt-config.yaml"
BACKUP_ROOT="$CITY/.dolt-backup"          # local staging (incremental; gc-doctor expects it)
# ga-7gfd34: mol-dog-jsonl's archive — a LOCAL-only git repo (no push remote
# configured; see the bead's prior-art) holding the only fresh copy of every
# store's bead history as JSONL. Mirrored to S3 below, independent of the
# per-db DOLT_BACKUP loop.
JSONL_ARCHIVE_DIR="$CITY/.gc/runtime/packs/maintenance/jsonl-archive"
JSONL_ARCHIVE_VERIFY_FILE="hq/config.jsonl"   # post-sync verify target: a small single table that exists in both layouts (ga-e4cbc5s: the flat hq.jsonl is gone with the day pieces)
BUCKET="urblink-dolt-backups"
S3="s3://$BUCKET"
LOG="$CITY/.gc/logs/dolt-s3-backup.log"
NOTIFY="${DOLT_S3_BACKUP_NOTIFY:-/Users/athos/.local/bin/notify}"
AWS="$(command -v aws || echo /opt/homebrew/bin/aws)"
# ga-tyaozh: aws-cli/botocore (>= ~2.33; confirmed empirically here on 2.34.48)
# defaults request_checksum_calculation to "when_supported", which wraps every
# S3 PutObject/UploadPart body in botocore.httpchecksum.AwsChunkedWrapper (a
# chunked-transfer trailing-checksum encoding). On a dropped connection,
# botocore's retry path tries to rewind that wrapper; when the rewind raises
# for any reason, botocore converts it into UnseekableStreamError ("Need to
# rewind the stream <AwsChunkedWrapper ...>, but stream is not seekable"),
# aborting the whole upload instead of completing the retry — this is exactly
# what hit hq's backup at 2026-09-21 04:06 and, by starving hq's local staging
# reseed, cascaded into the day's disk-pressure outage. PutObject/UploadPart
# both have requestChecksumRequired=false (verified against this install's
# own botocore S3 service model), so "when_required" skips the wrapper
# entirely for every plain upload this script does — verified empirically via
# `aws --debug s3 cp` against the real bucket: with this var set, the request
# body is a plain (genuinely seekable) s3transfer.utils.ReadFileChunk, with no
# AwsChunkedWrapper and no Content-Encoding/Transfer-Encoding/X-Amz-Trailer
# headers at all. Exported once here so it covers every "$AWS" s3 upload below
# (JSONL mirror, per-db sync, fingerprint publish) without touching each call
# site individually.
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required
DOLT="$(command -v dolt || echo /opt/homebrew/bin/dolt)"
HOST="127.0.0.1"
LOCKDIR="$CITY/.gc/logs/.dolt-s3-backup.lock.d"
LOCK_STALE_MIN=180                        # reclaim a lock older than this (crash recovery)
SYNC_TIMEOUT=600                          # per-db native DOLT_BACKUP sync
S3_TIMEOUT=1200                           # per-db aws s3 sync
PREFLIGHT_TIMEOUT=30                       # server reachability probe
HEAD_READ_TIMEOUT="${HEAD_READ_TIMEOUT:-60}"  # ga-ke5w2ie.22: the one-row dolt_branches read of a db's head (_db_head_of)
RETRY_WAITS_SEC="20 60 120"               # ga-gdsq5: escalating pauses, one connection-timeout retry per wait
S3PROOF_LOG="$LOG"                        # ga-btnq6h: where the proof lib's upload output goes
S3PROOF_UP_TIMEOUT="$S3_TIMEOUT"          # ga-btnq6h: same per-db upload budget as step 2 below
# ga-8f1uh0: reuse the already-verified reseed mechanism (fresh backup -> restore
# -> row-count verify -> swap) to keep per-db local staging from growing without
# bound. Same timeout budget dolt-compact-routine.sh's own reseed call already
# uses. Opt-out escape hatch (RESEED_AFTER_UPLOAD=0) in case it ever needs to be
# disabled without a code change; on by default because the growth it prevents
# already crashed Dolt twice in one day.
RESEED_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dolt-backup-reseed.sh"
RESEED_TIMEOUT_SECS="${RESEED_TIMEOUT_SECS:-1800}"
# ga-9626dq: hq alone measured NOT finishing inside the uniform budget above
# (sync+release+restore of ~8.55GB/15836 issues; the 04:06 run on 2026-09-27
# was still mid-restore when the wrapper's 1800s killed it via SIGTERM with
# no trap — no error log, no cleanup, just a silent jump to the next db).
# Every OTHER db already finishes fine inside RESEED_TIMEOUT_SECS, so this
# override is scoped to hq only (see _reseed_budget_secs_for below) — a
# blanket increase would just let a genuinely stuck db run longer before
# anything catches it. hq's bigger budget is capped so it still finishes
# before RESEED_HQ_DEADLINE_HHMM, when dolt-compact-routine's own launchd
# job starts (colliding with it is worse than skipping a night's reseed).
RESEED_TIMEOUT_SECS_HQ="${RESEED_TIMEOUT_SECS_HQ:-3600}"
RESEED_HQ_DEADLINE_HHMM="${RESEED_HQ_DEADLINE_HHMM:-04:30}"
RESEED_HQ_MIN_BUDGET_SECS="${RESEED_HQ_MIN_BUDGET_SECS:-300}"
# ga-9626dq: a deadline-skip that recurs every night (e.g. the sync+upload
# stages ahead of it structurally eat too much of the window) must not stay
# silent forever — same "ga-3euoj shape" ga-i99qsp already hardened the
# disk-margin-refusal path against. Separate state dir/threshold from
# MARGIN_REFUSAL_STATE_DIR below: mixing the two reasons in one counter
# would blur which condition is actually recurring.
RESEED_HQ_DEADLINE_SKIP_STATE_DIR="${RESEED_HQ_DEADLINE_SKIP_STATE_DIR:-$CITY/.gc/logs/.dolt-reseed-hq-deadline-skips}"
RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD="${RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD:-3}"
RESEED_AFTER_UPLOAD="${RESEED_AFTER_UPLOAD:-1}"
# ga-sh8t23.5: the nightly reseed only runs once the staging has BLOATED — at least this % of the live store's
# size on disk (150 = 1.5x). It used to run every night, and every night it costs ~2x the live size in disk for a
# few minutes (a fresh backup plus the verification restore, both on the data volume) and leaves a ~1x `.old`
# behind. Measured 17/10 on whatsapp_automation (live 2.0GB, job-ram-probe-20261017.jsonl): the free space of the
# volume went ~5550MB -> 1499MB (min at 04:08:07, under 3GB for 230s) — the "Dolt disk-floor CRITICAL" of every
# 04:00 — to turn a 2.0G staging into a 1.9G one. In the 10 nights since 03/10 that finished (dolt-backup-reseed.log)
# it never reclaimed more than ~15%, and on 17/10 every db's staging sat at 7-98% of its live store; the growth the
# reseed exists for (09-16: 190% to 300%, Dolt crashed twice on "no space left on device") is far above 150.
# 0 turns the gate off: reseed every night, as before.
RESEED_MIN_BLOAT_PCT="${RESEED_MIN_BLOAT_PCT:-150}"
# ga-gqllbc: an EPHEMERAL db (dolt-backup-ephemeral-lib.sh; default hq) never keeps its local staging.
# It is built from scratch by the server-free offline sync each night, uploaded, S3 is PROVEN
# identical + restorable, and only then is the staging deleted (_eph_release_after_success). Its
# sync gets its own budget: a first full backup of hq (9+ GB) is not the ~20s incremental append
# SYNC_TIMEOUT (600s) was sized for. The reseed step does not apply to such a db (nothing is kept
# to reseed). Streak state mirrors MARGIN_REFUSAL_*: one alarm per N nights the staging stayed.
EPH_SYNC_TIMEOUT="${DOLT_S3_BACKUP_EPH_SYNC_TIMEOUT:-1800}"
EPH_UNRELEASED_STATE_DIR="${EPH_UNRELEASED_STATE_DIR:-$CITY/.gc/logs/.dolt-eph-unreleased}"
EPH_UNRELEASED_ALARM_THRESHOLD="${EPH_UNRELEASED_ALARM_THRESHOLD:-3}"
# ga-i99qsp: dolt-backup-reseed.sh's own disk-margin refusal used to be purely
# "expected; retried next run" forever — for a db whose disk is CONSISTENTLY
# too tight (even for reseed's own low-disk fallback), that meant permanent
# silence, exactly the "silêncio repetido" shape ga-3euoj already named as a
# bug elsewhere in this city. Tracks consecutive margin-refusals PER DB in a
# tiny state dir; one notify_fail per streak once it reaches the threshold,
# then resets so the NEXT alarm only fires after another full streak (not
# every single cycle while the condition persists). Reset to 0 on any reseed
# success. Fail-soft: a bookkeeping problem here (can't write the state file)
# must never block or alter the backup flow itself — it only downgrades this
# one escalation to "never alarms," which is a regression, not a new outage.
MARGIN_REFUSAL_STATE_DIR="${RESEED_MARGIN_REFUSAL_STATE_DIR:-$CITY/.gc/logs/.dolt-reseed-margin-refusals}"
MARGIN_REFUSAL_ALARM_THRESHOLD="${RESEED_MARGIN_REFUSAL_ALARM_THRESHOLD:-3}"
# ga-o3nqy2: wiring for the shared server-free fallback (dolt-offline-backup-sync.sh).
# Read only by that sourced file's functions, not visibly within this one —
# the static analyzer can't see across the dynamic source path below.
# shellcheck disable=SC2034
OFFLINE_SYNC_DOLT_CFG="$DOLT_CFG"
# shellcheck disable=SC2034
OFFLINE_SYNC_DOLT_BIN="$DOLT"
# shellcheck disable=SC2034
OFFLINE_SYNC_LOG="$LOG"
# shellcheck disable=SC2034
OFFLINE_SYNC_TIMEOUT="$SYNC_TIMEOUT"      # same per-db budget as the server-mediated sync it falls back from

ts()  { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*" >> "$LOG" 2>/dev/null || true; }
notify_fail() { "$NOTIFY" -t "Dolt S3 backup" -p 4 "🚨 $*" 2>/dev/null || true; }

# ── PURE detection logic — unit-tested by dolt-s3-backup.selftest.sh ────────────
# ga-b5h83: Dolt's background archive/GC can conjoin a raw table file into a .darc
# archive on disk WITHOUT updating a stale LOCAL file:// backup manifest that still
# references the pre-archive raw filename. DOLT_BACKUP('sync', ...) reads that
# destination manifest for incremental diffing and chokes on the missing raw file.
# This is STRUCTURAL, not transient — retrying the identical sync always fails the
# same way; only a fresh full sync from a clean staging dir recovers.
is_stale_manifest_error() {
  case "$1" in
    *"table file not found"*) return 0 ;;
    *) return 1 ;;
  esac
}

# ga-gdsq5: the managed server's listener.read_timeout_millis (30s, deliberately
# short — reaps abandoned per-call connections; see dolt-config.yaml's own
# comment) can also cut a legitimate CALL DOLT_BACKUP('sync', ...) that runs
# long under load against a large store (hq, 5.7GB+). This is TRANSIENT and
# load-dependent — the same backup succeeded the day before at the same db
# size — unlike is_stale_manifest_error above, no staging corruption is
# involved, so a bare retry (no reinit) can genuinely land in a different load
# window. Root cause (server-side read_timeout_millis) tracked separately in
# ga-gdsq5 — raising it requires a shared Dolt server restart, out of scope
# for this client-side mitigation.
is_connection_timeout_error() {
  case "$1" in
    *"connection was closed"*) return 0 ;;
    *) return 1 ;;
  esac
}

# ga-8f1uh0: dolt-backup-reseed.sh refuses (exit 1, nothing touched) when it
# doesn't have its required 250%-of-live-size disk margin free — an EXPECTED,
# self-healing condition (retried every run; resolves once space recovers),
# not a data-integrity concern. Any OTHER reseed failure (new backup doesn't
# restore, restored count can't be read, restored count < live) is a real
# signal and must still notify_fail. Distinguishing the two by string-match on
# reseed's own die() message, same pattern as the two detectors above.
is_disk_margin_refusal() {
  case "$1" in
    *"disco insuficiente"*) return 0 ;;
    *) return 1 ;;
  esac
}

# ga-8f1uh0: dolt-backup-reseed.sh also refuses (exit 1, nothing touched) when
# a PRIOR run's .old/.new residue is still on disk (its own Preflight 3) — it
# will not overwrite what might be an investigation in progress. Unlike a
# disk-margin refusal this is NOT self-healing: it will keep refusing on
# every future run until a human clears the residue once. Detected separately
# so its notify_fail message can say exactly what to do instead of a generic
# "ver $LOG" pointer.
is_stale_residue_refusal() {
  case "$1" in
    *"resíduo de uma execução anterior"*) return 0 ;;
    *) return 1 ;;
  esac
}

# _stale_residue_alarm_text <db> — ga-0m4fqu. The words of the "reseed blocked by
# residue" alarm. The old text told the reader to "remove it by hand" and named
# "${db}.old" even when the residue was ".new". That is wrong whenever the residue is
# the only complete local copy: a guard-triggered reseed killed after it had freed the
# primary (15/10 11:15) left a complete <db>.new beside NO primary.
# A primary manifest that is present is a GATE, not a proof: a cut `rm -rf` can leave
# the manifest and lose tables, so even then the text does not say "delete" -- it names
# the tools that remove residue only with an S3 proof. Absent, empty or unreadable
# manifest gets the cautious text, because deleting is the irreversible side.
_stale_residue_alarm_text() {
  local db="$1" found="" p
  for p in "$BACKUP_ROOT/$db.new" "$BACKUP_ROOT/$db.old"; do
    [ -e "$p" ] && found="${found:+$found e }$p"
  done
  [ -n "$found" ] || found="${BACKUP_ROOT}/${db}.new ou ${BACKUP_ROOT}/${db}.old"
  # vazio/ausente/ilegivel -> sem manifest provado -> texto cauteloso (nao apagar)
  if [ -s "$BACKUP_ROOT/$db/manifest" ]; then
    echo "backup off-box: reseed de $db bloqueado por resíduo de execução anterior em $found — a primária $BACKUP_ROOT/$db tem manifest, mas isso NÃO prova que ela restaura (um rm -rf cortado pode deixar o manifest e perder tabelas). Não apague à mão: para um .new use dolt-backup-reseed.sh --release-stale-new $db; para um .old, dolt-backup-residue-reclaim.sh — os dois só removem com prova do S3. Ver $LOG."
  else
    echo "backup off-box: reseed de $db bloqueado por resíduo em $found — e a primária $BACKUP_ROOT/$db NÃO tem manifest legível (ausente, vazia ou ilegível): o resíduo pode ser a ÚNICA cópia local. NÃO apague à mão. Se a primária estiver ausente, o caminho é dolt-backup-reseed.sh --promote-new-after-release $db (restaura e confere antes de promover); o S3 é o fallback. Ver $LOG."
  fi
}

# ga-i99qsp: dolt-backup-reseed.sh's low-disk fallback refuses (exit 1,
# NOTHING touched — no rename, no delete) when the S3 proof it needs before
# freeing the old copy early doesn't hold (ga-gsnee8: the S3 copy does not
# restore — a table its manifest names is missing from the bucket — or S3 lacks
# a file the local copy has, and the proof's own repair upload could not fix
# that). Unlike is_disk_margin_refusal this is NOT the expected/self-healing
# case — the db stays bloated until whatever broke the S3 copy is fixed (a
# failed or timed-out upload), so it must notify_fail with its own specific
# message rather than the generic one.
is_low_disk_proof_failed_refusal() {
  case "$1" in
    *"prova do S3 FALHOU"*) return 0 ;;
    *) return 1 ;;
  esac
}

# ga-i99qsp: the low-disk fallback's worst case — it already freed the old
# local copy (S3 proof passed) and something AFTER that failed (rebuild
# didn't restore, restored count unreadable/short, or the final promote mv
# itself failed). <db> now has NO local backup at all; the S3 copy from
# before the deletion is the only fallback until this is fixed by hand. This
# must never be silently absorbed into a generic "failed, see log" line —
# it changes what dolt-restore-verify.sh's local-restore checks can rely on.
is_local_backup_lost_refusal() {
  case "$1" in
    # ga-0m4fqu: a reseed killed AFTER its swap succeeded (dolt-backup-reseed.sh's handler
    # says "DEPOIS da troca") has the verified backup in place. The captured output of a
    # low-disk run still carries the status line written before the verification --
    # "ATENÇÃO: ... fica SEM BACKUP LOCAL até a verificação ... terminar" -- and that
    # stale line alone would read as a loss and page the CRITICAL alarm.
    *"DEPOIS da troca"*) return 1 ;;
    *"SEM BACKUP LOCAL"*) return 0 ;;
    *) return 1 ;;
  esac
}

# _margin_refusal_count_after_increment <db> — increments (creating if
# absent) the per-db consecutive-margin-refusal counter and echoes the NEW
# count. Fail-soft: if the state dir can't be created/written, echoes the
# threshold itself so a persistent bookkeeping failure surfaces as an alarm
# rather than silently disabling the escalation this function exists for.
_margin_refusal_count_after_increment() {
  local db="$1" f n
  if ! mkdir -p "$MARGIN_REFUSAL_STATE_DIR" 2>/dev/null; then
    echo "$MARGIN_REFUSAL_ALARM_THRESHOLD"
    return
  fi
  f="$MARGIN_REFUSAL_STATE_DIR/$db"
  n="$(cat "$f" 2>/dev/null)"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n+1))
  echo "$n" > "$f" 2>/dev/null
  echo "$n"
}

# _margin_refusal_reset <db> — clears the streak counter: called on any
# reseed success (the condition resolved) and right after an alarm fires (so
# the NEXT alarm needs another full streak, not one refusal more).
_margin_refusal_reset() {
  rm -f "$MARGIN_REFUSAL_STATE_DIR/$1" 2>/dev/null || true
}

# _hq_deadline_skip_count_after_increment / _hq_deadline_skip_reset
# (ga-9626dq) — same shape as _margin_refusal_count_after_increment /
# _margin_refusal_reset above, kept as separate functions/state (rather than
# parameterizing the existing pair) so this streak's reason can never blur
# with the disk-margin one in the same counter file.
_hq_deadline_skip_count_after_increment() {
  local db="$1" f n
  if ! mkdir -p "$RESEED_HQ_DEADLINE_SKIP_STATE_DIR" 2>/dev/null; then
    echo "$RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD"
    return
  fi
  f="$RESEED_HQ_DEADLINE_SKIP_STATE_DIR/$db"
  n="$(cat "$f" 2>/dev/null)"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n+1))
  echo "$n" > "$f" 2>/dev/null
  echo "$n"
}

_hq_deadline_skip_reset() {
  rm -f "$RESEED_HQ_DEADLINE_SKIP_STATE_DIR/$1" 2>/dev/null || true
}

# ga-rt7ljo: consecutive-failure-NIGHT escalation — distinct from the reseed
# margin-refusal streak above (that one tracks the best-effort LOCAL staging
# shrink that only runs AFTER a backup already succeeded; this one tracks
# whether the off-box S3 backup ITSELF succeeded on a given run). Measured
# 2026-09-25 (Mayor): hq and whatsapp_automation both failed their off-box
# backup for 3 consecutive nights and nobody knew — every notify_fail call
# for "Dolt S3 backup" routes to the DIGEST by default (its title isn't on
# the push allowlist; see notify's own classify_route_detail), so neither
# the Mayor nor Athos saw it until someone read the log by hand. A single
# bad night is expected/self-healing (server blip, transient load under a
# hot store) and should stay quiet on the digest; the SAME store failing
# across >= 2 consecutive RUNS is the signal that something needs a human,
# and escalates to a channel that can't be missed: gc mail send mayor
# (durable, actionable — he can free disk / trigger a reseed) AND a forced
# ntfy push (NOTIFY_FORCE_PUSH=1 — the routing allowlist wouldn't otherwise
# match this title). Per-db. A bookkeeping failure here must never block the
# backup flow itself — and must never silently DISABLE this escalation either:
# the streak counter lives on the very disk whose exhaustion is the leading
# cause of these failures (2026-09-25 incident), so "could not record the
# streak" is a real, likely state, not an edge case. When the counter can't be
# persisted/read back, the streak is reported as UNKNOWN and escalated as
# such (see _backup_fail_streak_note_failure) — which can fire the alarm
# EARLIER than a confirmed streak would, never later, and never disguised as
# a confirmed 2+ nights.
BACKUP_FAIL_STREAK_DIR="${BACKUP_FAIL_STREAK_DIR:-$CITY/.gc/logs/.dolt-s3-backup-fail-streak}"
BACKUP_FAIL_ALARM_THRESHOLD="${BACKUP_FAIL_ALARM_THRESHOLD:-2}"

# _backup_fail_streak_note_failure <db> — increments (creating if absent) the
# per-db consecutive-run-failure counter. THREE outcomes, never collapsed:
#   rc=0 + the NEW count on stdout — incremented AND read back from disk, so
#     the value the caller escalates on is the value the next run will see;
#   rc=1, nothing on stdout — the streak is UNKNOWN: state dir not creatable,
#     an existing counter exists but is unreadable or holds unparseable
#     content, the write failed, or the read-back doesn't match. Callers must
#     NOT treat this as "1" (that would reset the streak forever under
#     sustained disk pressure) nor as a confirmed threshold hit (that would
#     claim a streak nobody counted). An unparseable counter is the one
#     unknown that self-heals: it is rewritten to 1 (this run's failure) before
#     rc=1 is returned, so the NEXT night counts 2 and confirms normally rather
#     than alarming as "unknown" forever.
# The write goes to a temp file + rename so a failed write (ENOSPC truncates
# a plain `> file` BEFORE writing) can't destroy the previous night's count.
_backup_fail_streak_note_failure() {
  local db="$1" f tmp n back corrupt=0
  mkdir -p "$BACKUP_FAIL_STREAK_DIR" 2>/dev/null || return 1
  f="$BACKUP_FAIL_STREAK_DIR/$db"
  n=""
  if [ -e "$f" ]; then
    n="$(cat "$f" 2>/dev/null)" || return 1
    # exists but is not a number (empty/garbage): the previous streak is not
    # knowable — do not silently read it as "no history".
    case "$n" in ''|*[!0-9]*) corrupt=1; n=0 ;; esac
  fi
  n=$((n+1))
  tmp="$f.tmp.$$"
  # brace group: a failed `> "$tmp"` open reports BEFORE a trailing 2>/dev/null
  # on the command itself would take effect, so the suppression must wrap it.
  if ! { printf '%s\n' "$n" > "$tmp"; } 2>/dev/null || ! mv -f "$tmp" "$f" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  back="$(cat "$f" 2>/dev/null)" || return 1
  [ "$back" = "$n" ] || return 1
  [ "$corrupt" -eq 0 ] || return 1
  echo "$n"
}

# _backup_fail_streak_note_success <db> — resets the streak: called whenever
# this db's off-box backup completes OK this run, so a LATER failure starts
# counting from a fresh night, not an old one. Verifies the counter is really
# gone: if the reset didn't take (read-only/full state dir), a stale streak
# would survive a SUCCESSFUL backup and the next failure would claim
# consecutive nights that a success in between broke — so that is logged, not
# swallowed. (Never aborts the backup; the log line is the trail.)
_backup_fail_streak_note_success() {
  rm -f "$BACKUP_FAIL_STREAK_DIR/$1" 2>/dev/null || true
  if [ -e "$BACKUP_FAIL_STREAK_DIR/$1" ]; then
    log "$1: backup OK but its failure-streak counter could NOT be reset in $BACKUP_FAIL_STREAK_DIR — the next failure may over-count consecutive nights"
  fi
}

# _backup_fail_note <db> — call exactly once per db that failed its off-box
# backup this run (any reason — disco/sync/s3), from whichever of the loop's
# several failure exits hit. Records "<db>(<n>n)" into FAILED_DBS_STREAK —
# the "quantos dias sem backup OK" the final summary line names per store —
# and, once the streak reaches BACKUP_FAIL_ALARM_THRESHOLD, appends db to
# ESCALATE_DBS so _backup_escalate_if_needed (below) fires afterward. If the
# streak could NOT be persisted (_backup_fail_streak_note_failure rc=1), the
# db is recorded as "<db>(?n)" and appended to UNKNOWN_STREAK_DBS instead —
# escalated separately, worded as "sequência desconhecida", never as a
# confirmed streak.
# Requires FAILED_DBS_STREAK/ESCALATE_DBS already initialized by the caller
# (set -u is active; the live flow inits them alongside FAILED_DBS below).
# UNKNOWN_STREAK_DBS is read with a :- default so a caller that predates it
# can't abort under set -u.
_backup_fail_note() {
  local db="$1" n
  if n="$(_backup_fail_streak_note_failure "$db")"; then
    FAILED_DBS_STREAK="$FAILED_DBS_STREAK ${db}(${n}n)"
    if [ "$n" -ge "$BACKUP_FAIL_ALARM_THRESHOLD" ]; then
      ESCALATE_DBS="$ESCALATE_DBS ${db}(${n}n)"
    fi
  else
    FAILED_DBS_STREAK="$FAILED_DBS_STREAK ${db}(?n)"
    UNKNOWN_STREAK_DBS="${UNKNOWN_STREAK_DBS:-} ${db}"
    log "$db: contador de noites seguidas ilegível/ingravável em $BACKUP_FAIL_STREAK_DIR — sequência DESCONHECIDA, escalando assim mesmo"
  fi
}

# do_mail_mayor <subject> <body> — stubbable in selftest via
# BACKUP_FAIL_FAKE_MAIL (same idiom as funnel-flow-healer.sh's own
# do_mail_mayor). Returns the REAL send status (0 = sent, non-zero = not) so
# the caller never claims a mail that didn't go out; callers must not let a
# non-zero abort the backup (this script runs without set -e, and every call
# site tests the status explicitly).
do_mail_mayor() {
  local subj="$1" body="$2"
  if [ -n "${BACKUP_FAIL_FAKE_MAIL:-}" ]; then
    "$BACKUP_FAIL_FAKE_MAIL" "$subj" "$body"; return $?
  fi
  ( cd "$CITY" && GC_CITY="$CITY" gc mail send mayor -s "$subj" -m "$body" >/dev/null 2>&1 )
}

# notify_escalate <message> — like notify_fail, but forces a PUSH
# (NOTIFY_FORCE_PUSH=1) instead of letting the title fall through to the
# default digest route — for the 2+-consecutive-night escalation only, never
# for an isolated failure (see memory notify-default-digest-new-alert-silent).
# Returns the real status (never aborts the backup — no set -e here); a failed
# push is logged, since this is an alarm of last resort and a silent failure
# is exactly the incident it exists to prevent.
notify_escalate() {
  if NOTIFY_FORCE_PUSH=1 "$NOTIFY" -t "Dolt S3 backup" -p 5 "🚨 $*" 2>/dev/null; then
    return 0
  fi
  log "escalation: forced push via $NOTIFY FAILED"
  return 1
}

# _backup_escalate_if_needed — called once after the per-db loop. No-op
# unless at least one db either crossed BACKUP_FAIL_ALARM_THRESHOLD this run
# (ESCALATE_DBS) or failed with an UNKNOWN streak (UNKNOWN_STREAK_DBS — the
# counter itself couldn't be persisted, see _backup_fail_note). An isolated
# single-night failure with a healthy counter must never reach this. The push
# text says "mail enviado" only when do_mail_mayor actually reported success —
# a failed send is stated as such, not papered over.
_backup_escalate_if_needed() {
  local unknown="${UNKNOWN_STREAK_DBS:-}" subj="" body="" push="" mailnote mail_ok=0
  [ -n "$ESCALATE_DBS" ] || [ -n "$unknown" ] || return 0
  if [ -n "$ESCALATE_DBS" ]; then
    subj="Dolt S3 backup: sem backup off-box há ${BACKUP_FAIL_ALARM_THRESHOLD}+ noites seguidas"
    body="backup off-box FALHOU por ${BACKUP_FAIL_ALARM_THRESHOLD}+ noites seguidas em:${ESCALATE_DBS}."
    push="${BACKUP_FAIL_ALARM_THRESHOLD}+ noites seguidas sem backup OK em:${ESCALATE_DBS}"
  fi
  if [ -n "$unknown" ]; then
    subj="${subj:-Dolt S3 backup: falhou e o contador de noites não pôde ser gravado}"
    body="${body:+$body }backup off-box FALHOU em:${unknown} e o contador de noites seguidas NÃO pôde ser gravado/lido em ${BACKUP_FAIL_STREAK_DIR} — sequência DESCONHECIDA (pode ser a 1ª noite ou a 5ª); disco cheio / sem permissão é o suspeito nº 1."
    push="${push:+$push; }falha off-box em:${unknown} com contador ilegível (sequência desconhecida)"
  fi
  if do_mail_mayor "$subj" "$body Ação: libere disco / rode o reseed manual (dolt-backup-reseed.sh) / veja $LOG."; then
    mail_ok=1
    mailnote="mail enviado ao Mayor"
  else
    mailnote="⚠️ mail ao Mayor FALHOU — aja por aqui"
    log "escalation: do_mail_mayor FAILED — the push notification is the only channel that carried this alarm"
  fi
  if ! notify_escalate "backup off-box: ${push} — ${mailnote}. Ver $LOG."; then
    if [ "$mail_ok" -eq 1 ]; then
      log "escalation: push FAILED but the mail to the Mayor was sent — one channel delivered"
    else
      log "escalation: NOT DELIVERED on ANY channel (mail AND forced push both failed) — backup off-box alarm for:${ESCALATE_DBS}${unknown} exists only in this log"
    fi
  fi
}

# ga-odtd3f: neither the initial CALL DOLT_BACKUP('sync', ...) attempt below
# nor its retry/fallback paths (_sync_with_connection_timeout_retry,
# _sync_with_stale_manifest_recovery, the offline-sync fallback) had ANY
# disk-space check of their own — unlike dolt-backup-reseed.sh's Preflight 2,
# which only guards the LATER shrink step this script triggers via
# _reseed_staging_if_enabled below. Measured 2026-09-21: with
# .dolt-backup/hq already bloated (append-only, never shrinks itself — see
# the file header), this let the sync write into .dolt-backup/hq/ until the
# LIVE Dolt server's own noms journal (same physical disk) hit "no space
# left on device" and crashed — three times in one morning (~04:20, ~09:07,
# ~09:33), ~5h20 outage. Each crash freed nothing, and nothing stopped the
# next attempt (server auto-restart, or the next retry wait) from writing
# into the same still-full disk again.
#
# Same disk-query convention as dolt-backup-reseed.sh (/System/Volumes/Data,
# NOT `df /` — "df / MENTE no macOS", already burned this city once) but a
# separate, independently-tunable margin/env-var namespace: this codebase's
# established rule is that one script's safety margin must never silently
# change another's (dolt-restore-verify.sh's own header states the same
# rule for its margin).
SYNC_DISK_MARGIN_PCT="${SYNC_DISK_MARGIN_PCT:-150}"  # % of live db size required free
SYNC_DISK_FLOOR_GB="${SYNC_DISK_FLOOR_GB:-3}"         # absolute backstop for small dbs
# ga-a0woau: kill switch for the oldgen-seeded staging of an EPHEMERAL db (dolt-offline-backup-sync.sh,
# SEEDED MODE). 1 = on: the staging starts as clonefile copies of the live store's oldgen, so building it
# writes only what oldgen does not hold (hq: ~0.2GB instead of ~11GB) and the disk gate below counts that.
# 0 = the legacy full build and the full 150%-of-live requirement, exactly as before this bead.
SYNC_SEED_OLDGEN="${SYNC_SEED_OLDGEN:-1}"
# Set by every _sync_disk_preflight_credit call: 1 only when that call PASSED counting on the seed. The sync
# that follows the gate reads it (_offline_seed_env_set) and then REFUSES instead of falling back to the full
# build if the seed turns out not to be available — a gate that reserved ~3GB must never be followed by a
# write of 11GB (ga-odtd3f). Reset to 0 at the start of every gate call, so a stale 1 never outlives its gate.
_SYNC_SEED_CREDITED=0

# _sync_seed_saving_kb <db> — KB of local disk the oldgen seed saves tonight's staging of <db>, or 0.
# Only an ephemeral db with the seed switched on, whose staging (BACKUP_ROOT/<db>) is absent or empty and
# whose live store has a readable oldgen on the same volume, saves anything (_offline_sync_seed_state says
# "ok <kb>"). vazio (no oldgen: the store was never GC'd) → 0, nothing to credit. falhou/ilegível (the lib
# is missing, any "no:*" word — dest has content, volume or oldgen unreadable, data_dir unknown — or a
# non-number) → also 0: a saving that cannot be established is never counted, so the gate falls back to the
# full legacy requirement (the stricter side).
_sync_seed_saving_kb() {
  local db="$1" st
  [ "$SYNC_SEED_OLDGEN" = "1" ] || { echo 0; return 0; }
  _eph_is_ephemeral "$db" || { echo 0; return 0; }
  type _offline_sync_seed_state >/dev/null 2>&1 || { echo 0; return 0; }
  st="$(OFFLINE_SYNC_SEED_OLDGEN=1 _offline_sync_seed_state "$db" "$BACKUP_ROOT/$db" 2>/dev/null)"
  case "$st" in
    "ok "[0-9]*) echo "${st#ok }" ;;
    *) echo 0 ;;
  esac
}

# _offline_seed_env_set <db> / _offline_seed_env_clear — arm the offline sync lib's seeded mode around ONE
# _offline_backup_sync call for an ephemeral db, then disarm it so no other db's sync (a non-ephemeral
# db's connection-timeout fallback, the reseed child) ever sees it. The caller's gate decided what is
# required: REQUIRE_SEED is _SYNC_SEED_CREDITED, i.e. 1 exactly when the gate that just passed counted on
# the seed. The watchdog floor is the gate's own floor (SYNC_DISK_FLOOR_GB): the sync is stopped, and the
# night recorded FAILED with the reason, if the free space ever drops below the space the gate promised to
# leave. Not ephemeral, or the switch off → nothing is armed and the sync is the legacy one.
_offline_seed_env_set() {
  local db="$1"
  [ "$SYNC_SEED_OLDGEN" = "1" ] && _eph_is_ephemeral "$db" || return 0
  # shellcheck disable=SC2034  # read by dolt-offline-backup-sync.sh, sourced into this shell
  OFFLINE_SYNC_SEED_OLDGEN=1
  # shellcheck disable=SC2034
  OFFLINE_SYNC_REQUIRE_SEED="$_SYNC_SEED_CREDITED"
  # shellcheck disable=SC2034
  OFFLINE_SYNC_MIN_FREE_KB=$(( SYNC_DISK_FLOOR_GB * 1024 * 1024 ))
}
_offline_seed_env_clear() {
  unset OFFLINE_SYNC_SEED_OLDGEN OFFLINE_SYNC_REQUIRE_SEED OFFLINE_SYNC_MIN_FREE_KB
}

# _sync_disk_preflight <db> — 0 (proceed) if free space on
# /System/Volumes/Data covers SYNC_DISK_MARGIN_PCT% of <db>'s current live
# on-disk size (floored at SYNC_DISK_FLOOR_GB), 1 (refuse) otherwise. Logs
# its own reason either way. Fail-closed: an unreadable live size or
# free-space number refuses rather than proceeding on a guess — same
# posture as every other preflight in this city's Dolt backup scripts.
_sync_disk_preflight() {
  _sync_disk_preflight_credit "$1" 0
}

# _sync_disk_preflight_credit <db> <credit_kb> — the disk gate above, with <credit_kb> KB
# counted as free on top of what df reports. ONLY for the ga-qcrpxj question "would the free
# space cover the sync if a manifest-less staging residue were deleted first?" — the answer
# to a hypothetical, never the gate in front of a write (that stays _sync_disk_preflight, run
# for real after the delete). <credit_kb> that is empty or not a number credits NOTHING: an
# amount that cannot be read must never make a refusal easier to pass. With credit 0 this is
# byte-for-byte the old gate, log lines included (the e2e cases count them); with a credit
# its lines say so, and never contain "sync preflight REFUSED"/"sync preflight OK".
#
# ga-a0woau — the seed. For an ephemeral db whose staging will be SEEDED from the live oldgen
# (_sync_seed_saving_kb > 0; only with credit 0, i.e. the real gate in front of a write) the staging does
# not need the full store: the oldgen part is clonefile copies of the live files, ~0 real disk. The
# requirement is then SYNC_DISK_FLOOR_GB (what must stay free once the sync is done — the same number the
# sync's watchdog enforces) plus margin% of what the sync really writes, the live store minus the oldgen
# (hq, measured 2026-10-08: the 04:03 night asked precisa=16843MB for vivo=11229MB; with ~11049MB of the store in
# the oldgen the same gate asks ~3.3GB — it refused 8 nights of 9, 30/09..08/10, on a disk with 6-14GB free).
# A pass that counted on the seed sets _SYNC_SEED_CREDITED=1, so the sync REQUIRES the seed (it refuses, never
# falls back to the full build); its log lines still read "sync preflight OK/REFUSED" and add
# ", semeado do oldgen: NMB". Without a seed this is the old gate.
_sync_disk_preflight_credit() {
  local db="$1" credit_kb="${2:-0}"
  local live_kb free_kb need_kb floor_kb tag="" seed_kb=0 seed_note=""
  _SYNC_SEED_CREDITED=0
  case "$credit_kb" in ''|*[!0-9]*) credit_kb=0 ;; esac
  [ "$credit_kb" -gt 0 ] && tag=" com crédito de $((credit_kb/1024))MB do resíduo sem manifesto"
  live_kb="$(du -sk "$CITY/.beads/dolt/$db" 2>/dev/null | awk '{print $1}')"
  case "${live_kb:-}" in
    ''|*[!0-9]*)
      log "$db: sync preflight: could not measure live db size at $CITY/.beads/dolt/$db — refusing (fail-closed)"
      return 1
      ;;
  esac
  free_kb="$(df -k /System/Volumes/Data 2>/dev/null | awk 'NR==2{print $4}')"
  case "${free_kb:-}" in
    ''|*[!0-9]*)
      log "$db: sync preflight: could not measure free disk space — refusing (fail-closed)"
      return 1
      ;;
  esac
  free_kb=$(( free_kb + credit_kb ))
  if [ "$credit_kb" -eq 0 ]; then
    seed_kb="$(_sync_seed_saving_kb "$db")"
    case "${seed_kb:-}" in ''|*[!0-9]*) seed_kb=0 ;; esac
  fi
  if [ "$seed_kb" -gt 0 ]; then
    # the saving is part of the live size; a bigger number is a measurement race, not a negative need
    [ "$seed_kb" -gt "$live_kb" ] && seed_kb="$live_kb"
    need_kb=$(( (live_kb - seed_kb) * SYNC_DISK_MARGIN_PCT / 100 + SYNC_DISK_FLOOR_GB * 1024 * 1024 ))
    seed_note=", semeado do oldgen: $((seed_kb/1024))MB já em disco (clonefile)"
  else
    need_kb=$(( live_kb * SYNC_DISK_MARGIN_PCT / 100 ))
  fi
  floor_kb=$(( SYNC_DISK_FLOOR_GB * 1024 * 1024 ))
  [ "$need_kb" -lt "$floor_kb" ] && need_kb="$floor_kb"
  if [ "$free_kb" -lt "$need_kb" ]; then
    if [ "$credit_kb" -gt 0 ]; then
      log "$db: sync preflight${tag} ainda RECUSARIA — livre=$((free_kb/1024))MB precisa=$((need_kb/1024))MB, vivo=$((live_kb/1024))MB, margem=${SYNC_DISK_MARGIN_PCT}%, piso=${SYNC_DISK_FLOOR_GB}GB"
    else
      log "$db: sync preflight REFUSED — disco insuficiente (livre=$((free_kb/1024))MB precisa=$((need_kb/1024))MB, vivo=$((live_kb/1024))MB${seed_note}, margem=${SYNC_DISK_MARGIN_PCT}%, piso=${SYNC_DISK_FLOOR_GB}GB) — não vou escrever até o Dolt morrer (precedente: ga-odtd3f, 2026-09-21, outage de ~5h20)"
    fi
    return 1
  fi
  if [ "$credit_kb" -gt 0 ]; then
    log "$db: sync preflight${tag} passaria (livre=$((free_kb/1024))MB >= precisa=$((need_kb/1024))MB, vivo=$((live_kb/1024))MB)"
  else
    log "$db: sync preflight OK (livre=$((free_kb/1024))MB >= precisa=$((need_kb/1024))MB, vivo=$((live_kb/1024))MB${seed_note})"
    [ "$seed_kb" -gt 0 ] && _SYNC_SEED_CREDITED=1
  fi
  return 0
}

# _mirror_staging_after_disk_refusal <db> <dest> — ga-btnq6h. The disk preflight above
# guards the WRITE to local staging (step 1). Step 2 — mirroring the staging that
# ALREADY EXISTS to S3 — writes nothing locally, yet `continue` after a refusal used to
# skip it too. MEASURED 2026-09-25: hq's `aws s3 sync` failed halfway on 09-21 (ga-tyaozh),
# then the nightly refused hq on 09-22, 23, 24 and 25 (free 3–10 GB < 150% of a 7.6 GB
# store) and never repaired S3, so its copy stayed UNRESTORABLE for four days: the S3
# manifest named a table the bucket did not have, and 31 files never uploaded. (A
# separate 6-hourly job, mol-dog-backup, keeps that same staging incrementally fresh
# without any disk gate — so the staging was complete the whole time; only S3 lagged.)
#
# Reuses the shared proof lib: ADDITIVE upload (never --delete — nothing in S3 is pruned
# on a night we could not sync), tables first and the manifest last (S3 never names a
# table it lacks), and only from a staging dir whose own manifest closes (never mirror a
# broken copy over S3). It ends by re-proving the S3 copy is restorable and matches the
# staging, so the caller learns the true S3 state rather than assuming it.
#
# This unguarded form is only for a refusal BEFORE any sync was attempted (nothing ran that
# could have touched the staging). A refusal AFTER an attempted sync goes through
# _mirror_staging_after_aborted_sync below, which adds the manifest-fingerprint gate
# (ga-ua269q). The retry/fallback sites used to be excluded outright, on the theory that a
# half-written staging must never be mirrored — but the sequence that actually happens to
# hq (preflight passes by a thin margin, the sync is cut, the retry's preflight now refuses)
# is exactly that one, and it left S3 unrepaired for 5 nights.
#
# Returns 0 iff S3 is PROVEN restorable (and, when a staging exists, identical to it);
# 1 otherwise — including when it could not be found out. "No staging to mirror" does NOT
# mean "S3 is fine": with no staging (e.g. dolt-gc-maintenance released it for the GC
# window, ga-btnq6h) the only honest report is S3's own closure, read without writing
# anything. Never changes the ok/failed counters — the db's backup for today still
# failed; this only reports what state S3 is left in.
#
# ga-94vxdw: for an EPHEMERAL db the missing staging is the design, not a finding — the line says
# so when the directory is positively known to be absent (parent searchable, nothing at <dest>; if
# that cannot be established it says only "no local staging"), and it carries S3's last good backup
# from its own fingerprint (the proof that is still valid once the local manifest is gone). Whether S3
# itself restores is still read live, and "NOT proven" stays reserved for S3 failing that read; an
# unreadable fingerprint says "could not be read", nothing more.
_mirror_staging_after_disk_refusal() {
  local db="$1" dest="$2" by_design="" last=""
  if [ ! -d "$dest" ]; then
    if _eph_is_ephemeral "$db"; then
      last="; $(_eph_s3_last_backup_text "$db")"
      # "by design" says the directory is ABSENT, which is only known when its parent can be searched and
      # nothing — not even a dangling symlink — sits at <dest>. `! -d` alone is also true when the directory
      # cannot be examined at all; then the line stays the plain "no local staging" (don't know ≠ by design).
      if [ -d "${dest%/*}" ] && [ -x "${dest%/*}" ] && [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
        by_design=" — by design (ephemeral staging: built, proven in S3, then released)"
      fi
    fi
    if _s3proof_s3_closure_ok "$db"; then
      log "$db: disk refusal — no local staging at $dest to mirror${by_design}; the S3 copy of $db is proven restorable (manifest closure)${last}"
      return 0
    fi
    log "$db: disk refusal — no local staging at $dest to mirror${by_design} AND the S3 copy of $db is NOT proven restorable (see line above)${last}"
    return 1
  fi
  if _s3proof_repair_then_prove "$dest" "$db"; then
    log "$db: disk refusal — existing staging mirrored to S3 anyway (zero local disk); S3 copy is proven restorable and matches the staging"
    return 0
  fi
  log "$db: disk refusal — S3 copy of $db is NOT proven restorable/identical to the staging after the mirror attempt (see lines above)"
  return 1
}

# _staging_manifest_fp <dest> — ga-ua269q's baseline: what the staging's `manifest` is right
# now, as ONE word, in three states that must never collapse into each other:
#   <crc>-<size>  the manifest exists and was read (cksum of its bytes);
#   absent        there is no manifest file (never synced, or wiped);
#   unreadable    it exists but could not be read.
# Only two identical <crc>-<size> values mean "unchanged" — absent==absent or an unreadable
# side proves nothing, so callers treat everything but a real, equal fingerprint as doubt.
_staging_manifest_fp() {
  local f="$1/manifest" out
  [ -e "$f" ] || { echo absent; return 0; }
  # brace group: a failed `< "$f"` open reports BEFORE a trailing 2>/dev/null would take effect
  out="$({ cksum < "$f"; } 2>/dev/null | tr ' ' '-')"
  case "$out" in
    [0-9]*-[0-9]*) echo "$out" ;;
    *) echo unreadable ;;
  esac
}

# ga-qcrpxj — a manifest-less staging can be the very thing that refuses the disk gate.
# MEASURED 2026-09-29 04:00:52, hq: the gate refused (livre=9600MB precisa=13572MB, vivo=9048MB)
# with 6,384,952 KB of PARTIAL sync residue in .dolt-backup/hq and NO manifest — what the server
# retry of 2026-09-28 18:0x had written before failing 'table file not found'. That residue does
# not restore (a backup dir without a manifest is worth nothing), and the reinit in
# _sync_with_stale_manifest_recovery is exactly what deletes it — but the gate runs BEFORE the
# reinit, so the sync that would have deleted the residue was refused for the space the residue
# itself held (~16GB free without it >= 13.6GB). Three nights in a row (ga-cnrr3a's fix never got
# to run). The residue is not "free space" until it is actually gone, so the answer is not to
# pretend it is: when the gate refuses, ask the hypothetical (_sync_disk_preflight_credit) and,
# only if the answer is yes, DELETE first — the real gate then measures the real disk, and its
# refusal still stops everything. The old refusal path (mirror-or-report) stays for every case
# below that is not a plain, quiet, readable, manifest-less residue.
RESIDUE_QUIET_MIN="${RESIDUE_QUIET_MIN:-30}"   # a residue written to within this many minutes may still have a writer

# _staging_residue_kb <dest> — prints the size in KB of a staging dir that is SAFE to reinit
# because it is a manifest-less residue, rc 0; anything else prints nothing and returns 1, and
# every "cannot tell" is an "else" (inert — nothing gets deleted on a guess):
#   - <dest> is not a real directory strictly under $BACKUP_ROOT (also refuses a symlink, a
#     path with '..', and an unset BACKUP_ROOT — whose glob would otherwise match every path);
#   - a manifest exists (a healthy or damaged backup is never treated as residue) or the
#     manifest state could not be read (_staging_manifest_fp says 'unreadable');
#   - the dir is empty (nothing to free — and no residue to blame the refusal on);
#   - something in it was written within RESIDUE_QUIET_MIN minutes, or that could not be
#     checked (a live writer's first sync into a fresh dir has no manifest until it ends);
#   - its size could not be read as a positive number.
_staging_residue_kb() {
  local dest="$1" kb recent
  [ -n "${BACKUP_ROOT:-}" ] || return 1
  case "$RESIDUE_QUIET_MIN" in ''|*[!0-9]*) return 1 ;; esac
  case "$dest" in *..*) return 1 ;; esac
  case "$dest" in "$BACKUP_ROOT"/?*) ;; *) return 1 ;; esac
  [ -d "$dest" ] && [ ! -L "$dest" ] || return 1
  [ "$(_staging_manifest_fp "$dest")" = absent ] || return 1
  [ -n "$(ls -A "$dest" 2>/dev/null)" ] || return 1
  recent="$(find "$dest" -mmin "-$RESIDUE_QUIET_MIN" -print -quit 2>/dev/null)" || return 1
  [ -z "$recent" ] || return 1
  kb="$(du -sk "$dest" 2>/dev/null | awk '{print $1}')"
  case "${kb:-}" in ''|*[!0-9]*|0) return 1 ;; esac
  echo "$kb"
}

# _residue_reinit_would_unblock <db> <dest> — rc 0 iff <dest> is a manifest-less residue
# (_staging_residue_kb) AND the disk gate would pass with that residue's size counted as free.
# Only a question: it deletes nothing. The caller deletes (via the stale-manifest recovery, whose
# own gate runs after the delete) and only on rc 0; rc 1 leaves the old refusal path untouched.
_residue_reinit_would_unblock() {
  local db="$1" dest="$2" residue_kb
  residue_kb="$(_staging_residue_kb "$dest")" || return 1
  log "$db: $dest has NO manifest (does not restore) and holds $((residue_kb/1024))MB of residue; checking whether deleting it would let the sync fit (ga-qcrpxj)"
  _sync_disk_preflight_credit "$db" "$residue_kb"
}

# _report_s3_state_only <db> — read-only: is S3's OWN copy of <db> restorable (manifest
# closure)? Same honesty as the no-staging branch above: says nothing about whether S3 is
# up to date, only whether it restores. 0 iff proven.
_report_s3_state_only() {
  local db="$1"
  if _s3proof_s3_closure_ok "$db"; then
    log "$db: the S3 copy of $db is proven restorable (manifest closure), but it was NOT refreshed tonight"
    return 0
  fi
  log "$db: the S3 copy of $db is NOT proven restorable (see line above), and it was NOT refreshed tonight"
  return 1
}

# _mirror_staging_after_aborted_sync <db> <dest> <pre_fp> — ga-ua269q. The disk refusal that
# comes AFTER a sync attempt already ran (the connection-timeout chain: attempt cut → retry's
# preflight refuses → the offline fallback's preflight refuses). MEASURED 2026-09-26 04:01:13
# → 04:02:05, hq: preflight OK by 515MB, `DOLT_BACKUP sync` cut after ~32s having already
# written ~2.1GB into the staging, then the retry refused for disk. The mirror in
# _mirror_staging_after_disk_refusal never ran on this path, so S3 stayed stale 5 nights.
#
# Why mirroring here is safe — and MEASURED, not assumed (dolt 2.3.1, a real `dolt backup
# sync-url file://…` SIGKILLed mid-write, ga-ua269q): an aborted sync leaves NEW table files
# in the staging but the `manifest` byte-identical (consistent with Dolt writing tables first
# and swapping the manifest at the end — the outcome was observed, the mechanism was not read
# from Dolt's source), so the staging is still the pre-sync copy and still closed; the next
# sync completed cleanly.
# The gate below does not trust that in general — it checks it, every night:
#   1. <pre_fp> (from _staging_manifest_fp, taken BEFORE the first sync attempt) must be a
#      real fingerprint, and the manifest NOW must have the same one. Changed, absent or
#      unreadable → the attempt half-applied something, or another writer (mol-dog-backup
#      syncs this same staging) got in: INERT, and the log line says which.
#   2. Unchanged → _mirror_staging_after_disk_refusal, whose repair-then-prove lib refuses
#      unless the staging's OWN manifest closes (every named table present), uploads
#      additively (never --delete, tables first, manifest last) and re-proves S3 after.
# The extra table files the cut sync left ride along to S3: harmless (nothing names them,
# and the next completed sync makes them part of the manifest or leaves them as orphans).
#
# Deliberately NOT used after _sync_with_stale_manifest_recovery's refusals: that path wipes
# the staging (rm -rf) before the offline sync, so there is no valid staging left to mirror.
#
# Same return contract as _mirror_staging_after_disk_refusal: 0 iff S3 is proven restorable
# (and, when the staging was mirrored, identical to it). Never touches the ok/failed counters.
_mirror_staging_after_aborted_sync() {
  local db="$1" dest="$2" pre_fp="${3:-}" post_fp
  case "$pre_fp" in
    ''|absent|unreadable)
      log "$db: disk refusal after an aborted sync — no usable fingerprint of the staging manifest from BEFORE the attempt (${pre_fp:-none}), cannot tell whether the attempt changed it — NOT mirroring"
      _report_s3_state_only "$db"; return $? ;;
  esac
  post_fp="$(_staging_manifest_fp "$dest")"
  if [ "$post_fp" != "$pre_fp" ]; then
    log "$db: disk refusal after an aborted sync — staging manifest CHANGED during the attempt (before=$pre_fp after=$post_fp): a half-applied sync or another writer — NOT mirroring"
    _report_s3_state_only "$db"; return $?
  fi
  log "$db: disk refusal after an aborted sync — staging manifest unchanged by the attempt ($pre_fp); handing it to the closure proof + additive mirror"
  _mirror_staging_after_disk_refusal "$db" "$dest"
}

# _sync_once <db> — one CALL DOLT_BACKUP('sync', ...) attempt for <db>; raw
# dolt output goes wherever the caller redirects, dolt's own exit code is
# returned. Factored out so the retry loop below and the selftest's
# simulated-failure stub share the exact same call shape.
_sync_once() {
  local db="$1"
  DOLT_CLI_PASSWORD='' timeout "$SYNC_TIMEOUT" "$DOLT" --host "$HOST" --port "$PORT" \
    --user root --no-tls sql -q "USE \`$db\`; CALL DOLT_BACKUP('sync', '${db}-backup');"
}

# _sync_with_connection_timeout_retry <db> — called after an initial sync
# attempt already failed with is_connection_timeout_error. Retries
# _sync_once with escalating waits (RETRY_WAITS_SEC: 20s, 60s, 120s),
# logging every attempt for frequency tracking. Returns 0 on the first
# success; returns 1, having logged the "DOLT_BACKUP sync FAILED" line
# dolt-compact-routine.sh's backup precondition greps for, once every wait
# has been used. ga-gdsq5: the original single 20s retry sometimes wasn't
# enough against hq under load (measured 2026-09-11 04:01: sync failed
# again after that one retry) — this is the escalation that replaces it.
_sync_with_connection_timeout_retry() {
  local db="$1" wait_sec
  for wait_sec in $RETRY_WAITS_SEC; do
    log "$db: connection-timeout on sync — retrying after ${wait_sec}s"
    sleep "$wait_sec"
    if ! _sync_disk_preflight "$db"; then
      log "$db: DOLT_BACKUP sync FAILED (disk preflight refused before connection-timeout retry)"
      return 1
    fi
    if _sync_once "$db" >> "$LOG" 2>&1; then
      log "$db: sync OK after connection-timeout retry"
      return 0
    fi
  done
  log "$db: DOLT_BACKUP sync FAILED (after connection-timeout retries)"
  return 1
}

# _sync_with_stale_manifest_recovery <db> <dest> — called after an initial
# sync attempt already failed with is_stale_manifest_error. Wipes the local
# staging dir (structural corruption per is_stale_manifest_error's own header
# — safely regenerable, never touches live .beads/dolt or S3) and goes
# STRAIGHT to the server-free _offline_backup_sync.
#
# ga-cnrr3a: this used to retry ONCE via the server first (ga-yct7r1 then added
# the offline fallback behind that retry). The retry is PREDICTABLE to fail for
# the same structural reason the offline path exists for — a live server holds a
# cached view of the staging dir that was just wiped out from under it — and it
# is not free: MEASURED 2026-09-28 18:01-18:02, hq: the retry failed with 'table
# file not found' (a different hash than the first attempt) after writing ~6.2GB
# into the fresh staging, which took the free space from ~16GB to ~10GB, and the
# offline fallback's own preflight (needs 13.5GB) then refused. The result: hq had
# no off-site backup from 2026-09-27 07:40Z on, and the nightly would have
# repeated the same sequence. The retry has also never once been the path that
# recovered: dolt-s3-backup.log holds 3 stale-manifest reinits (2026-09-17, 09-18,
# 09-28) and 0 'auto-recover OK after staging reinit' lines. The only one that got
# to a working offline sync (09-18, after the retry failed) recovered THERE; the
# other two failed (09-17 predates the offline fallback; 09-28 is the incident
# above). So dropping the retry costs no recovery that was actually happening.
# Without it the space after the reinit is what the offline preflight below is
# checked against.
#
# Only this branch changes — the connection-timeout branch keeps its retries and
# its own offline fallback (its staging is healthy; the retries can succeed).
#
# The disk preflight below is the only gate and it fails closed: a refusal, or a
# live size / free-space number that cannot be measured, returns 1 with the
# tripwire logged and runs NOTHING — neither the sync nor the offline copy is
# started on a guess. Returns 0 on the offline sync succeeding; returns 1 (having
# logged the FAILED tripwire dolt-compact-routine.sh's precondition greps for)
# otherwise.
_sync_with_stale_manifest_recovery() {
  local db="$1" dest="$2" why="${3:-stale-manifest staging detected}"
  log "$db: ${why} — auto-reinit ${dest} and go straight to offline sync (no server retry — ga-cnrr3a)"
  case "$dest" in
    "$BACKUP_ROOT"/*) rm -rf "${dest:?}" ;;
    *) log "$db: REFUSING auto-reinit — dest '$dest' outside BACKUP_ROOT (safety guard)" ;;
  esac
  if ! _sync_disk_preflight "$db"; then
    log "$db: DOLT_BACKUP sync FAILED (disk preflight refused after stale-manifest reinit)"
    return 1
  fi
  # ga-a0woau: for an ephemeral db the gate above just ran on the freshly emptied dest, so it may have
  # counted on the oldgen seed; the sync then requires exactly what the gate counted on (see
  # _offline_seed_env_set). Any other db: nothing armed, the legacy sync.
  local sync_rc
  _offline_seed_env_set "$db"
  _offline_backup_sync "$db" "$dest"; sync_rc=$?
  _offline_seed_env_clear
  if [ "$sync_rc" -eq 0 ]; then
    log "$db: offline-sync fallback OK"
    return 0
  fi
  log "$db: DOLT_BACKUP sync FAILED (after stale-manifest recovery)"
  return 1
}

# ── ga-gqllbc: ephemeral staging (dolt-backup-ephemeral-lib.sh) ────────────────────────────────
# _sync_ephemeral <db> <dest> — the local-staging step for an ephemeral db. Straight to the
# server-free offline sync, NEVER the server-mediated CALL DOLT_BACKUP: with the staging emptied
# the server keeps a cached view of the old directory, writes several GB, dies on "table file not
# found" and leaves a manifest-less residue (ga-yct7r1/ga-ypxbxm — 6.4GB of it on 2026-09-29), and
# on hq the 30s read timeout would cut it anyway (ga-o3nqy2). A staging that still holds a valid
# manifest (the first night after this change, or a night whose release was held back) is synced
# INCREMENTALLY, as always. A manifest-less residue is reinitialised through the existing
# stale-manifest recovery (same guards, same disk gate). Returns 0 iff a verified sync landed.
_sync_ephemeral() {
  local db="$1" dest="$2"
  if [ -d "$dest" ] && [ "$(_staging_manifest_fp "$dest")" = absent ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
    _sync_with_stale_manifest_recovery "$db" "$dest" "ephemeral staging holds a manifest-less residue"
    return $?
  fi
  local off new_out sync_rc
  off="$(wc -c < "$LOG" 2>/dev/null | tr -d ' ')"
  case "$off" in ''|*[!0-9]*) off=0 ;; esac
  # ga-a0woau: the disk gate that let this night through (main loop, right before this call) may have
  # counted on the oldgen seed — _SYNC_SEED_CREDITED says so — and then the sync must either use the seed
  # or refuse, never build the full copy the gate did not reserve. A refusal lands in the FAILED branch
  # below with its reason in the log; it is never a stale-manifest signature, so it does not reinitialise.
  _offline_seed_env_set "$db"
  OFFLINE_SYNC_TIMEOUT="$EPH_SYNC_TIMEOUT" _offline_backup_sync "$db" "$dest"; sync_rc=$?
  _offline_seed_env_clear
  if [ "$sync_rc" -eq 0 ]; then
    log "$db: ephemeral staging: offline sync OK (server-free, budget ${EPH_SYNC_TIMEOUT}s)"
    return 0
  fi
  # A retained staging whose manifest names a table the files no longer match (ga-b5h83: Dolt's own GC
  # conjoined a raw table into a .darc under a stale local manifest) fails the same way every night; the
  # legacy flow wipes and rebuilds it (is_stale_manifest_error → _sync_with_stale_manifest_recovery), and
  # an ephemeral db must not lose that self-healing. What the offline sync just wrote to the log is the
  # evidence; nothing else (not "the sync failed", not "a manifest exists") is taken as one.
  new_out="$(tail -c +"$((off + 1))" "$LOG" 2>/dev/null)"
  if [ -d "$dest" ] && is_stale_manifest_error "$new_out"; then
    _sync_with_stale_manifest_recovery "$db" "$dest" "ephemeral staging: the offline sync hit a stale manifest"
    return $?
  fi
  log "$db: ephemeral staging: offline sync FAILED — see the offline-sync lines above"
  return 1
}

# _eph_unreleased_count_after_increment / _eph_unreleased_reset — consecutive nights an ephemeral
# db's staging was NOT released, same fail-soft shape as _margin_refusal_count_after_increment
# (a state dir that cannot be written echoes the threshold, so bookkeeping trouble alarms
# instead of silently disabling the escalation).
_eph_unreleased_count_after_increment() {
  local db="$1" f n
  if ! mkdir -p "$EPH_UNRELEASED_STATE_DIR" 2>/dev/null; then echo "$EPH_UNRELEASED_ALARM_THRESHOLD"; return; fi
  f="$EPH_UNRELEASED_STATE_DIR/$db"
  n="$(cat "$f" 2>/dev/null)"
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n+1))
  echo "$n" > "$f" 2>/dev/null
  echo "$n"
}
_eph_unreleased_reset() { rm -f "$EPH_UNRELEASED_STATE_DIR/$1" 2>/dev/null || true; }

# _eph_release_after_success <db> <dest> — the ephemeral db's counterpart of
# _reseed_staging_if_enabled: called AFTER the db's backup landed (counters already final), it
# proves S3 and frees the staging. Its own outcome never changes $ok/$failed. Not releasing is
# not a backup failure — the staging is merely still there — but it must not stay silent forever:
#   s3-not-proven  → the S3 copy we JUST uploaded does not prove out: notify now (a real signal);
#   dryrun         → the operator asked for it: nothing;
#   anything else  → counted per night; one alarm per EPH_UNRELEASED_ALARM_THRESHOLD nights.
# Released / nothing-to-release resets the streak.
_eph_release_after_success() {
  local db="$1" dest="$2" rc n
  _eph_release_staging "$db" "$dest"; rc=$?
  case "$rc" in
    0|2) _eph_unreleased_reset "$db"; return 0 ;;
  esac
  case "$_EPH_RELEASE_WHY" in
    s3-not-proven)
      log "$db: ephemeral staging NOT released — S3 is not proven identical + restorable right after the upload — ALARME"
      notify_fail "backup off-box: $db — o S3 NÃO provou cópia idêntica e restaurável logo após o upload; o staging local ($dest) foi MANTIDO (nada apagado). Ver $LOG."
      return 1 ;;
    dryrun) return 0 ;;
  esac
  n="$(_eph_unreleased_count_after_increment "$db")"
  if [ "$n" -ge "$EPH_UNRELEASED_ALARM_THRESHOLD" ]; then
    log "$db: ephemeral staging NOT released for ${n} noites seguidas (motivo: ${_EPH_RELEASE_WHY:-?}) — ALARME"
    notify_fail "backup off-box: o staging local de $db (efêmero) não foi liberado por ${n} noites seguidas (motivo: ${_EPH_RELEASE_WHY:-?}) — o disco segue segurando a cópia que deveria ser transitória. Ver $LOG."
    _eph_unreleased_reset "$db"
  else
    log "$db: ephemeral staging not released tonight (motivo: ${_EPH_RELEASE_WHY:-?}; ${n}/${EPH_UNRELEASED_ALARM_THRESHOLD} noites seguidas)"
  fi
  return 1
}

# _reseed_staging_if_enabled <db> — ga-8f1uh0: called AFTER this db's S3 sync
# above already succeeded. .dolt-backup/<db> is APPEND-ONLY (see the corrected
# header doctrine at the top of this file) so it only ever grows, independent
# of whether the live source shrinks — hq alone reached 13G local vs 6.9G live
# and crashed Dolt twice in one day on "no space left on device" (measured
# 2026-09-16). Athos authorized reducing the local copy (AskUserQuestion,
# Mayor session, 2026-09-16) with S3 already confirmed intact.
#
# ga-sh8t23.5: it does not run EVERY night any more. It runs when the staging measures at least
# RESEED_MIN_BLOAT_PCT% of the live store (_reseed_staging_is_lean decides, and logs which way); a lean staging
# has nothing to give back, and the run's ~2x-live disk peak was the 04:00 "disk critical".
#
# Deliberately reuses dolt-backup-reseed.sh instead of a new delete-after-
# verify path: it is the already-hardened, adversarially-reviewed mechanism
# for exactly this problem (fresh backup in a new dir -> RESTORE it -> compare
# row counts against the LIVE source -> only then swap; old copy kept as
# .old for a human to clear). That is a stronger guarantee than diffing
# against S3 would be, and — critically — it never leaves .dolt-backup/<db>
# empty, so dolt-restore-verify.sh's own scheduled restores always still have
# a local copy to restore from between runs.
#
# Fail-closed by construction: reseed's own preflight refuses (no swap, no
# deletion, exit 1) without 250% of the live db size free AND a fresh backup
# that demonstrably restores with row count >= live. ga-i99qsp: reseed now
# ALSO has a low-disk fallback for exactly the case that used to make this an
# unconditional dead end for a chronically-tight db (hq: staging bloat itself
# ate the margin the fix needed) — see dolt-backup-reseed.sh's own header. A
# refusal for lack of disk margin is still logged, not alarmed, on the FIRST
# few occurrences (see is_disk_margin_refusal) because a transient tight day
# is expected and self-healing — but it now escalates to one notify_fail per
# consecutive streak (MARGIN_REFUSAL_ALARM_THRESHOLD) instead of staying
# silent forever, because "even the low-disk margin never fits" is no longer
# assumed to always self-heal. Any OTHER failure reason (including the two
# new low-disk-specific ones below) is a real signal and is notify_fail'd
# immediately, same channel as every other failure mode in this script.

# _seconds_until_hhmm <HH:MM> [now_epoch] — pure: seconds from now_epoch
# (defaults to the real clock) until the next local occurrence of HH:MM —
# today if that time is still ahead, tomorrow's occurrence otherwise. Never
# returns <= 0: "already past today's HH:MM" and "still ahead" must not
# collapse to the same value, or a caller can't tell "no time left" apart
# from "a full day is still ahead". now_epoch is test-only; production
# always omits it and uses `date +%s`.
_seconds_until_hhmm() {
  local hhmm="$1" now_epoch="${2:-$(date +%s)}"
  local today target_epoch
  today="$(date -r "$now_epoch" '+%Y-%m-%d' 2>/dev/null || date -d "@$now_epoch" '+%Y-%m-%d')"
  # BSD `date -j -f` fills any field missing from the FORMAT string (here:
  # seconds) from the CURRENT wall-clock time rather than defaulting it to
  # 0 — an undocumented-in-practice quirk that made this non-deterministic
  # (drifted by however many seconds had elapsed in the current minute at
  # call time). Spelling seconds explicitly in both the format and the
  # value pins it to :00, matching the HH:MM the caller actually asked for.
  target_epoch="$(date -j -f '%Y-%m-%d %H:%M:%S' "$today $hhmm:00" '+%s' 2>/dev/null \
    || date -d "$today $hhmm:00" '+%s')"
  if [ "$target_epoch" -le "$now_epoch" ]; then
    target_epoch=$((target_epoch + 86400))
  fi
  echo $((target_epoch - now_epoch))
}

# _reseed_budget_secs_for <db> [now_epoch] — ga-9626dq: the per-db timeout(1)
# budget for the reseed call below. Every db except hq keeps the uniform
# RESEED_TIMEOUT_SECS unchanged. hq gets RESEED_TIMEOUT_SECS_HQ instead, but
# capped to whatever is actually left before RESEED_HQ_DEADLINE_HHMM (so it
# can never run into dolt-compact-routine's own launchd start) — and if
# what's left is under RESEED_HQ_MIN_BUDGET_SECS, returns 0 so the caller
# skips the attempt entirely instead of starting a reseed that timeout(1)
# will just kill anyway (wasted disk churn for zero benefit). now_epoch is
# test-only; production always omits it, which falls back to
# RESEED_BUDGET_NOW_EPOCH (unset in production; here only so the wiring
# test below can pin "now" without threading an extra argument through
# _reseed_staging_if_enabled's own call site) and then the real clock.
_reseed_budget_secs_for() {
  local db="$1" now_epoch="${2:-${RESEED_BUDGET_NOW_EPOCH:-$(date +%s)}}"
  if [ "$db" != "hq" ]; then
    echo "$RESEED_TIMEOUT_SECS"
    return 0
  fi
  local remaining budget
  remaining="$(_seconds_until_hhmm "$RESEED_HQ_DEADLINE_HHMM" "$now_epoch")"
  budget="$RESEED_TIMEOUT_SECS_HQ"
  [ "$remaining" -lt "$budget" ] && budget="$remaining"
  if [ "$budget" -lt "$RESEED_HQ_MIN_BUDGET_SECS" ]; then
    echo 0
    return 0
  fi
  echo "$budget"
}

# _staging_bloat_pct <db> — ga-sh8t23.5: how big <db>'s local staging is next to its live store, as an integer
# percent (staging_kb * 100 / live_kb, both `du -sk` — the same measure dolt-backup-reseed.sh sizes its own
# preflight with), on stdout, rc 0. rc 1 and NOTHING on stdout when either side cannot be established: no staging
# dir, a du that fails or only partly succeeds (a total that omits an unreadable subtree is a guess), a live store
# that measures 0 or is not a number. "Could not measure" is a third answer, not "small": the caller has no number,
# so it has nothing to compare and must not use this to skip anything.
_staging_bloat_pct() {
  local db="$1" live_kb stage_kb
  # vazio/falhou → rc 1 sem saída (nunca um número inventado); o chamador trata como "não sei", não como "enxuto"
  live_kb="$(du -sk "$CITY/.beads/dolt/$db" 2>/dev/null)" || return 1
  stage_kb="$(du -sk "$BACKUP_ROOT/$db" 2>/dev/null)" || return 1
  live_kb="${live_kb%%[[:space:]]*}"; stage_kb="${stage_kb%%[[:space:]]*}"
  case "$live_kb" in ''|*[!0-9]*) return 1 ;; esac
  case "$stage_kb" in ''|*[!0-9]*) return 1 ;; esac
  [ "$live_kb" -gt 0 ] || return 1
  echo $(( stage_kb * 100 / live_kb ))
}

# _reseed_staging_is_lean <db> — ga-sh8t23.5: rc 0 = tonight's reseed of <db> is NOT needed, because the staging was
# measured and is under RESEED_MIN_BLOAT_PCT% of the live store (nothing to reclaim; see the knob's comment for why
# the peak is not worth paying for that). rc 1 = run the reseed, for any other reason:
#   bloated      → measured at or over the threshold: the case the reseed exists for, unchanged (logged);
#   unmeasurable → no number to compare (logged): the reseed runs as it always did (its own preflight keeps it fail-closed
#                  against disk and data). Skipping on a guess would let the append-only staging grow unwatched,
#                  which is what crashed Dolt on 09-16;
#   gate off     → RESEED_MIN_BLOAT_PCT=0 (nothing is measured, nothing is logged).
# An unusable knob (not a number) is read as the default 150, with a log line — it does not switch the gate off.
_reseed_staging_is_lean() {
  local db="$1" pct min="$RESEED_MIN_BLOAT_PCT"
  case "$min" in
    ''|*[!0-9]*) log "$db: RESEED_MIN_BLOAT_PCT='$min' is not a number — using 150"; min=150 ;;
  esac
  [ "$min" -gt 0 ] || return 1
  # vazio/falhou → sem número: segue o reseed de sempre (rc 1), dito no log; só um número medido dispensa
  if ! pct="$(_staging_bloat_pct "$db")"; then
    log "$db: staging reseed: could not measure the staging against the live store — reseed runs as before"
    return 1
  fi
  if [ "$pct" -lt "$min" ]; then
    log "$db: staging reseed not needed — staging at ${pct}% of the live store (< ${min}%): nothing to reclaim, so no ~2x-live disk peak tonight (ga-sh8t23.5)"
    return 0
  fi
  log "$db: staging at ${pct}% of the live store (>= ${min}%) — reseed needed"
  return 1
}

_reseed_staging_if_enabled() {
  local db="$1"
  [ "$RESEED_AFTER_UPLOAD" = "1" ] || return 0
  if _reseed_staging_is_lean "$db"; then
    # A night that needed no reseed is not a night one was refused: it breaks the margin-refusal streak, so an alarm
    # never claims "N consecutive refusals" across a stretch in which the staging was fine.
    _margin_refusal_reset "$db"
    return 0
  fi
  local timeout_secs
  timeout_secs="$(_reseed_budget_secs_for "$db")"
  if [ "$timeout_secs" -le 0 ]; then
    # ga-9626dq: track the streak; escalate once per streak instead of
    # staying silent forever if this recurs every night (ga-3euoj shape) —
    # same pattern as the disk-margin streak just below.
    local dn; dn="$(_hq_deadline_skip_count_after_increment "$db")"
    if [ "$dn" -ge "$RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD" ]; then
      log "$db: staging reseed skipped — not enough time before $RESEED_HQ_DEADLINE_HHMM for ${dn} rodadas seguidas — ALARME"
      notify_fail "backup off-box: reseed de $db sem tempo suficiente antes de $RESEED_HQ_DEADLINE_HHMM por ${dn} rodadas seguidas (colidiria com dolt-compact-routine) — ver $LOG."
      _hq_deadline_skip_reset "$db"
    else
      log "$db: staging reseed skipped — not enough time before $RESEED_HQ_DEADLINE_HHMM today (expected; retried next run; ${dn}/${RESEED_HQ_DEADLINE_SKIP_ALARM_THRESHOLD} rodadas seguidas)"
    fi
    return 0
  fi
  local out rc
  out="$(timeout "$timeout_secs" "$RESEED_SCRIPT" "$db" 2>&1)"
  rc=$?
  echo "$out" >> "$LOG"
  if [ "$rc" -eq 0 ]; then
    log "$db: staging reseed OK (freed accumulated backup bloat)"
    _margin_refusal_reset "$db"
    _hq_deadline_skip_reset "$db"
    return 0
  fi
  if is_disk_margin_refusal "$out"; then
    # ga-i99qsp: reseed itself now has a low-disk fallback (see its own
    # header) — this branch only still fires when even THAT minimal margin
    # isn't free, a genuinely more severe condition than the old "always
    # retried, always silent" framing assumed. Track the streak; escalate
    # once per streak instead of staying silent forever (ga-3euoj shape).
    local n; n="$(_margin_refusal_count_after_increment "$db")"
    if [ "$n" -ge "$MARGIN_REFUSAL_ALARM_THRESHOLD" ]; then
      log "$db: staging reseed skipped — insufficient disk margin for ${n} rodadas seguidas (mesmo o modo de baixo disco não coube) — ALARME"
      notify_fail "backup off-box: reseed de $db sem margem de disco por ${n} rodadas seguidas — mesmo o modo de baixo disco (dolt-backup-reseed.sh) não coube nesse tempo. Ver $LOG."
      _margin_refusal_reset "$db"
    else
      log "$db: staging reseed skipped — insufficient disk margin today (expected; retried next run; ${n}/${MARGIN_REFUSAL_ALARM_THRESHOLD} rodadas seguidas)"
    fi
    return 0
  fi
  if is_stale_residue_refusal "$out"; then
    log "$db: staging reseed BLOCKED — stale .old/.new residue from a prior run — ver $LOG"
    notify_fail "$(_stale_residue_alarm_text "$db")"
    return 1
  fi
  if is_low_disk_proof_failed_refusal "$out"; then
    log "$db: staging reseed (modo de baixo disco) recusado — prova do S3 falhou, NADA apagado — ver $LOG"
    notify_fail "backup off-box: reseed de $db em modo de baixo disco não conseguiu confirmar o S3 (manifest ausente ou tamanho incoerente) — NADA foi apagado, mas $db segue com o staging bloated até isso ser corrigido. Ver $LOG."
    return 1
  fi
  if is_local_backup_lost_refusal "$out"; then
    log "$db: staging reseed CRÍTICO — modo de baixo disco liberou o backup antigo e a reconstrução FALHOU depois — $db pode estar SEM BACKUP LOCAL — ver $LOG"
    notify_fail "backup off-box: reseed de $db em modo de baixo disco liberou o backup antigo (com prova do S3) e a reconstrução FALHOU — $db pode estar SEM BACKUP LOCAL agora. O S3 verificado antes da liberação é o único fallback. Ver $LOG imediatamente."
    return 1
  fi
  log "$db: staging reseed FAILED (rc=$rc, non-disk reason) — ver $LOG"
  notify_fail "backup off-box: reseed do staging de $db falhou por motivo != espaço — ver $LOG"
  return 1
}

# jsonl_sizes_match <local_size> <s3_size> — pure comparison shared by the live
# verify step and the selftest. Empty/non-numeric on EITHER side must NEVER
# compare equal: an unreadable remote size is the "don't know" case, which
# has to fail closed (verify FAILED), not silently pass as "no news is good
# news" (ga-7gfd34).
jsonl_sizes_match() {
  local local_size="$1" s3_size="$2"
  case "$local_size" in ''|*[!0-9]*) return 1 ;; esac
  case "$s3_size" in ''|*[!0-9]*) return 1 ;; esac
  [ "$local_size" -eq "$s3_size" ]
}

# jsonl_offsite_sync — ga-7gfd34: mirror JSONL_ARCHIVE_DIR (mol-dog-jsonl's
# LOCAL-only git archive; no push remote configured) to S3, excluding .git
# (~1.1GB of history no restore needs), then verify what actually landed by
# comparing the size of JSONL_ARCHIVE_VERIFY_FILE locally against the object
# S3 now reports. Called unconditionally after the per-db loop below,
# independent of that loop's own ok/failed outcome — a stuck hq DOLT_BACKUP
# must never skip this.
#
# Returns: 0 ok (synced + verified) | 1 failed (sync or verify) | 2 skipped
# (refused — see the pre-sync guard below).
#
# SAFETY: the sync uses --delete to prune S3 objects removed locally, exactly
# like the per-db syncs above. That makes an unexpectedly-empty/not-yet-
# populated source directory dangerous — it would read as "everything was
# removed" and WIPE the offsite copy instead of updating it. Refuse to sync
# at all unless JSONL_ARCHIVE_VERIFY_FILE is present first, checked BEFORE
# the destructive call, not after.
jsonl_offsite_sync() {
  if [ ! -f "$JSONL_ARCHIVE_DIR/$JSONL_ARCHIVE_VERIFY_FILE" ]; then
    log "jsonl-offsite: SKIP — $JSONL_ARCHIVE_VERIFY_FILE not present locally (archive looks empty/not yet populated); refusing a --delete sync against it"
    return 2
  fi
  if ! timeout "$S3_TIMEOUT" "$AWS" s3 sync "$JSONL_ARCHIVE_DIR/" "$S3/jsonl-archive/" \
        --exclude ".git/*" --delete --only-show-errors >> "$LOG" 2>&1; then
    log "jsonl-offsite: aws s3 sync FAILED"
    return 1
  fi
  local local_size s3_size
  local_size="$(wc -c < "$JSONL_ARCHIVE_DIR/$JSONL_ARCHIVE_VERIFY_FILE" 2>/dev/null | tr -d ' ')"
  s3_size="$("$AWS" s3api head-object --bucket "$BUCKET" \
        --key "jsonl-archive/$JSONL_ARCHIVE_VERIFY_FILE" \
        --query ContentLength --output text 2>>"$LOG")"
  if ! jsonl_sizes_match "$local_size" "$s3_size"; then
    log "jsonl-offsite: verify FAILED — local size=${local_size:-?} s3 size=${s3_size:-?} for $JSONL_ARCHIVE_VERIFY_FILE"
    return 1
  fi
  log "jsonl-offsite: verify OK — $JSONL_ARCHIVE_VERIFY_FILE size=$local_size matches S3"
  return 0
}

# _build_run_fingerprint <raw_file> <run_utc> <port> <ok> <failed> <total>
#   <discovered_dbs> <failed_dbs_text> <prev_fingerprint_file>
# Prints the run fingerprint (the body of _meta/latest.json) on stdout.
#
# ga-gjfe78: this used to rebuild the file from scratch out of the dbs that
# SUCCEEDED, so a db that failed (hq, every night since 2026-09-21) simply
# vanished from it — no entry, no failed mark, no last good date — which is
# indistinguishable from a db that never existed. Every consumer reads "no
# entry" as "not proven", so nothing unsafe happened, but only by accident, and
# the one place that says whether S3 is fresh never said that hq was failing.
#
# Now EVERY discovered db has an entry. A db with a row in <raw_file> succeeded
# and its entry is exactly the shape it always had (no new key — byte-identical
# on a good night, so existing readers see nothing). A db without one is
# published as
#   {"status":"failed","reason":<disco|disco+s3|sync|s3|unknown>,
#    "last_ok_run_utc":<ts|null>,"last_ok":{issues,head,backup_size}|null}
# and deliberately carries NO run_utc/issues/head/backup_size at its own top
# level: those are the keys a reader that predates this change takes as proof,
# so their absence keeps such a reader inert by construction. The last good
# values live only under "last_ok", which nothing reads as proof.
#
# WHO failed is the complement (discovered minus succeeded), not a parse of the
# failure text — text only supplies the reason, and an unparseable token costs
# "unknown", never a missing db (ga-p5q3). last_ok comes from <prev_fingerprint_
# file> (the previous night's file, fetched by the caller). null means NOT KNOWN
# and never "there was none": a db that is absent from the previous file could
# have never existed OR have been dropped from it by the very bug this fixes
# (the writer before ga-gjfe78 omitted failed dbs — hq's real last-ok is older
# than the file that stopped listing it), and an unreadable/malformed previous
# file, or an entry that cannot be trusted, is likewise "could not find out".
# A db that fails twice in a row carries its ORIGINAL last-ok forward; it is
# never reset to the previous failed night.
#
# An entry with no "status" is a legacy ok entry. The only reader that DECIDES
# from this file is _parse_fingerprint_to_file in dolt-backup-residue-reclaim.sh,
# and it treats any status other than "ok" as NOT proven. dolt-backup-reseed.sh
# no longer reads the fingerprint to decide anything (ga-gsnee8: its low-disk
# proof is the manifest closure of S3); it only downloads the file to merge its
# own db's entry back in. That per-db merge replaces the whole entry, so an ad
# hoc reseed that re-proves a failed db overwrites the failed mark.
_build_run_fingerprint() {
  python3 - "$@" <<'PY'
import json, re, sys

args = sys.argv[1:10]
args += [""] * (9 - len(args))
raw, run_utc, port, ok, failed, total, discovered, failed_text, prev_path = args

dbs = {}
try:
    with open(raw) as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) >= 4:
                dbs[p[0]] = {"issues": int(p[1]), "head": p[2], "backup_size": p[3]}
except FileNotFoundError:
    pass

reasons = {}
for tok in failed_text.split():
    m = re.match(r"^(.+)\(([A-Za-z0-9_+-]+)\)$", tok)
    if m:
        reasons[m.group(1)] = m.group(2)

order = [d for d in discovered.split() if d]
seen = set(order)
for d in list(dbs) + list(reasons):
    if d not in seen:
        order.append(d)
        seen.add(d)

prev_dbs = None
prev_run = None
try:
    with open(prev_path) as f:
        prev = json.load(f)
    if isinstance(prev, dict) and isinstance(prev.get("databases"), dict):
        prev_dbs = prev["databases"]
        if isinstance(prev.get("run_utc"), str):
            prev_run = prev["run_utc"]
except Exception:
    pass


def last_ok_of(db):
    """(last_ok_run_utc, last_ok) for a db that failed this run; None = not known."""
    if prev_dbs is None or db not in prev_dbs:
        return (None, None)
    e = prev_dbs[db]
    if not isinstance(e, dict):
        return (None, None)
    if "status" not in e or e["status"] == "ok":
        ts = e["run_utc"] if isinstance(e.get("run_utc"), str) else prev_run
        return (ts, {"issues": e.get("issues"), "head": e.get("head"),
                     "backup_size": e.get("backup_size")})
    if e["status"] == "failed":
        ts = e.get("last_ok_run_utc")
        last_ok = e.get("last_ok")
        if (ts is None or isinstance(ts, str)) and (last_ok is None or isinstance(last_ok, dict)):
            return (ts, last_ok)
    return (None, None)


databases = {}
for db in order:
    if db in dbs:
        databases[db] = dbs[db]
        continue
    try:
        ts, last_ok = last_ok_of(db)
    except Exception:
        ts, last_ok = (None, None)
    databases[db] = {"status": "failed", "reason": reasons.get(db, "unknown"),
                     "last_ok_run_utc": ts, "last_ok": last_ok}

json.dump({"run_utc": run_utc, "port": int(port), "bucket": "urblink-dolt-backups",
           "ok": int(ok), "failed": int(failed), "total": int(total),
           "databases": databases}, sys.stdout, indent=2)
PY
}

# _publish_run_fingerprint — uploads $META as _meta/latest.json and as a dated
# _meta/<ts>.json copy. Returns 0 iff latest.json was uploaded.
#
# ga-dgnpyj: both uploads used to end in `|| true`, so a failed latest.json
# upload logged nothing and alarmed nobody. latest.json is the ONLY "S3 is fresh"
# proof the consumers have (dolt-backup-residue-reclaim.sh, dolt-backup-reseed.sh):
# when it stays at the previous night's file its older run_utc keeps them inert
# (safe), but residue-reclaim files that under "SPARED ... expected, self-healing",
# which never notifies — so a PERMANENT upload failure looked like a healthy
# quiet night. A failed write and "nothing to do" were the same value.
#
# Now: a failed latest.json upload is logged and notify_fail'd, and the
# "published" line is logged ONLY when it really was — so the run never reports
# a fingerprint it did not publish. The dated copy is audit-only (nothing reads it
# as proof), so its failure is logged but does not alarm and does not change the
# result. Both uploads are always attempted (independent), and one call = at most
# ONE notification, so one nightly run = one alarm.
#
# The upload lines below keep their literal shape: the selftest's drift-guard
# greps them to prove they come after `export AWS_REQUEST_CHECKSUM_CALCULATION`.
_publish_run_fingerprint() {
  local rc=0
  if "$AWS" s3 cp "$META" "$S3/_meta/latest.json" --only-show-errors >> "$LOG" 2>&1; then
    log "fingerprint: published _meta/latest.json (the S3 freshness proof is current)"
  else
    rc=1
    log "fingerprint: upload of _meta/latest.json FAILED — S3 keeps the previous run's fingerprint (older run_utc), so its freshness consumers stay inert with no signal of their own"
    notify_fail "backup off-box: upload do _meta/latest.json FALHOU — a prova de S3 fresco fica com a data da rodada anterior e os consumidores (residue-reclaim/reseed) seguem inertes sem alarme próprio; ver $LOG"
  fi
  if ! "$AWS" s3 cp "$META" "$S3/_meta/$(date -u +%Y%m%d-%H%M%S).json" --only-show-errors >> "$LOG" 2>&1; then
    log "fingerprint: upload of the dated _meta/<ts>.json copy failed (audit-only copy; latest.json result unaffected)"
  fi
  return "$rc"
}

# _is_dolt_commit_hash <text> — 0 iff <text> is shaped like a Dolt commit hash: exactly 32 chars of the
# base32 alphabet Dolt uses, [0-9a-v]. The same test dolt-restore-lab-mbp.sh applies (ishead) before it puts the
# head into an `AS OF '<head>'` query, so a head this script records is one the lab can use.
_is_dolt_commit_hash() {
  case "${1:-}" in ''|*[!0123456789abcdefghijklmnopqrstuv]*) return 1 ;; esac
  [ "${#1}" -eq 32 ]
}

# _db_head_of <db> — the commit the nightly is about to back up: the tip of the db's `main` branch.
#
# ga-ke5w2ie.22: this used to be `SELECT commit_hash FROM <db>.dolt_log ORDER BY date DESC LIMIT 1`, with the
# error sent to /dev/null and the answer taken through `| tail -1`. That query makes Dolt read and sort the db's
# WHOLE commit history (mol-dog-doctor.sh measured the same on hq in ga-29lbag: 31s under load, then the server
# aborts with "row read wait bigger than connection timeout"). On whatsapp_automation the server aborted it every
# night; the pipe hid dolt's exit status, and an EMPTY head was published (latest.json "head": "", log `head=?`,
# 30/11 to 02/12), so the weekly AS OF restore proof (dolt-restore-lab-mbp.sh) had no commit to count against and
# said UNKNOWN for the WA. dolt_branches has one row per branch, so it answers at once whatever the history size
# (measured on Dolt 2.3.1: the main tip equals dolt_log's newest commit).
#
# Three answers, never collapsed into one. return 0: HEAD_VAL is the 32-char hash. return 1: HEAD_VAL is empty and
# HEAD_WHY starts with the state it was in:
#   "falhou: ..."    dolt exited non-zero (server down, db missing, query aborted, no answer in HEAD_READ_TIMEOUT s);
#                    what it printed on stdout is NOT trusted, even if it looks like a hash
#   "vazio: ..."     dolt exited 0 but gave no row (only the header, or nothing at all): no `main` branch to read
#   "ilegivel: ..."  dolt answered with a row that is not a commit hash, or with more than one row
# The caller keeps the backup going (the backup does not depend on the head) and raises the alert itself.
_db_head_of() {
  local db="$1" errf out="" rc=0 err="" nlines=0 val="" snip=""
  HEAD_VAL=""; HEAD_WHY=""
  errf="$(mktemp 2>/dev/null)" || { HEAD_WHY="falhou: não criei o arquivo temporário do erro do dolt — a leitura nem começou"; return 1; }
  # vazio → rc 0 sem linhas ou só o cabeçalho vira "vazio:" (HEAD_VAL fica vazio); falhou/ilegível → rc ≠ 0 vira "falhou:" com o stderr do dolt e o stdout nem é lido, uma linha que não é hash vira "ilegivel:" — nunca "vazio", nunca um head inventado
  out="$(DOLT_CLI_PASSWORD='' timeout "$HEAD_READ_TIMEOUT" "$DOLT" --host "$HOST" --port "$PORT" --user root --no-tls \
          sql -q "SELECT hash FROM \`$db\`.dolt_branches WHERE name = 'main'" --result-format csv 2>"$errf")"
  rc=$?
  # vazio → a mensagem sai "sem mensagem"; falhou/ilegível → idem (só o texto do motivo muda, quem decidiu foi o rc acima)
  err="$(head -c 300 "$errf" 2>/dev/null | tr '\n\r' '  ')"
  rm -f "$errf"
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then
      HEAD_WHY="falhou: o dolt não respondeu em ${HEAD_READ_TIMEOUT}s (timeout)"
    else
      HEAD_WHY="falhou: o dolt saiu com rc=$rc: ${err:-sem mensagem}"
    fi
    return 1
  fi
  if [ -z "$out" ]; then nlines=0; else nlines="$(printf '%s\n' "$out" | grep -c '')"; fi
  if [ "$nlines" -eq 0 ]; then
    HEAD_WHY="vazio: o dolt respondeu rc=0 sem nenhuma linha (nem o cabeçalho)"; return 1
  fi
  if [ "$nlines" -eq 1 ]; then
    snip="$(printf '%s' "$out" | head -c 40)"
    HEAD_WHY="vazio: o banco não tem a branch main (o dolt devolveu só o cabeçalho '$snip')"; return 1
  fi
  val="$(printf '%s\n' "$out" | tail -n 1)"
  if [ "$nlines" -ne 2 ] || ! _is_dolt_commit_hash "$val"; then
    snip="$(printf '%s' "$val" | head -c 60)"
    HEAD_WHY="ilegivel: esperava 1 hash de 32 caracteres [0-9a-v] e vieram $nlines linhas; a última: '$snip'"; return 1
  fi
  HEAD_VAL="$val"
  return 0
}

# Library mode: `DOLT_S3_BACKUP_LIB=1 source dolt-s3-backup.sh` defines the pure
# functions above without running the live backup flow (lock/PORT/DOLT_BACKUP/S3).
if [ "${DOLT_S3_BACKUP_LIB:-0}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi

# servidor-aposentado (ga-ke5w2ie.4): com o marcador este servidor NAO sobe nada ao S3 (o de producao e outro; scripts/mini64/aposentar-servidor.sh o grava e o remove).
# vazio (sem marcador, pasta legivel) → segue; falhou/ilegivel (sem HOME, pasta sem acesso, link quebrado) → recusa. Antes do mkdir e do lock: nada e criado.
_apos_f="${SERVIDOR_APOSENTADO_FILE:-${HOME:-/sem-home}/.servidor-aposentado}"
if [ -e "$_apos_f" ] || [ -L "$_apos_f" ] || [ ! -x "$(dirname "$_apos_f")" ]; then
  echo "servidor-aposentado: este servidor esta APOSENTADO (marcador $_apos_f, ou a pasta dele nao abre): NAO sobe backup para o S3, o de producao e outro servidor. Nao apague o marcador: fale com o Mayor (rc 69)" >&2
  exit 69
fi

mkdir -p "$CITY/.gc/logs" "$BACKUP_ROOT" 2>/dev/null || true

# --- single-instance lock (portable; no flock dependency) with staleness reclaim ---
if ! mkdir "$LOCKDIR" 2>/dev/null; then
  if [ -n "$(find "$LOCKDIR" -maxdepth 0 -mmin +"$LOCK_STALE_MIN" 2>/dev/null)" ]; then
    log "reclaiming stale lock (> ${LOCK_STALE_MIN}m): $LOCKDIR"
    rmdir "$LOCKDIR" 2>/dev/null && mkdir "$LOCKDIR" 2>/dev/null || { log "lock race — exiting"; exit 0; }
  else
    log "another run holds the lock — exiting"
    exit 0
  fi
fi
META="$(mktemp)"; RAW="$(mktemp)"; SYNC_OUT="$(mktemp)"
cleanup() { rmdir "$LOCKDIR" 2>/dev/null || true; rm -f "$META" "$RAW" "$SYNC_OUT" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

# --- read the Dolt port from the authoritative config each run (NEVER hardcode) ---
# Shared with dolt-offline-backup-sync.sh's own port check (ga-o3nqy2) so
# there is exactly one place that knows how to find the live port.
PORT="$(_offline_sync_live_port)"
if [ -z "$PORT" ]; then log "FATAL: could not determine Dolt port"; notify_fail "backup off-box abortado: porta do Dolt desconhecida"; exit 0; fi

dsql() { DOLT_CLI_PASSWORD='' "$DOLT" --host "$HOST" --port "$PORT" --user root --no-tls sql "$@"; }

log "=== run start (port=$PORT bucket=$BUCKET) ==="

# --- pre-flight: server must be reachable; NEVER touch a hung server ---
# ga-abrbt: a transient blip in reachability at exactly 04:00 (verified live
# 2026-09-05 and 2026-09-07: "FATAL: Dolt server unreachable" with no other
# symptom) used to cost the WHOLE day — no off-box backup at all, which in
# turn kills dolt-compact-routine.sh's 04:30 "backup fresh today"
# precondition for every hour after. Give a handful of short, spaced retries
# before giving up: this NEVER restarts Dolt (unchanged safety property —
# only re-probes the same read-only reachability check), and the worst-case
# total wait (10+20+40=70min) stays well inside this script's own 180min
# stale-lock window and the plist's 24h schedule gap, so a retrying run can
# never collide with tomorrow's scheduled fire.
PREFLIGHT_RETRY_WAITS_MIN="10 20 40"

_dolt_reachable() {
  DOLT_CLI_PASSWORD='' timeout "$PREFLIGHT_TIMEOUT" "$DOLT" --host "$HOST" --port "$PORT" \
    --user root --no-tls sql -q "SELECT 1" --result-format csv >/dev/null 2>&1
}

if ! _dolt_reachable; then
  log "WARN: Dolt server unreachable on $HOST:$PORT at first probe — retrying (waits: ${PREFLIGHT_RETRY_WAITS_MIN} min) before giving up for today (NOT restarting)"
  reachable=0
  for wait_min in $PREFLIGHT_RETRY_WAITS_MIN; do
    sleep "$(( wait_min * 60 ))"
    if _dolt_reachable; then
      log "Dolt server reachable again after a ${wait_min}min wait — resuming backup run"
      reachable=1
      break
    fi
    log "WARN: Dolt still unreachable after a ${wait_min}min wait"
  done
  if [ "$reachable" -ne 1 ]; then
    log "FATAL: Dolt server unreachable on $HOST:$PORT after retries (${PREFLIGHT_RETRY_WAITS_MIN} min) — skipping (NOT restarting)"
    notify_fail "backup off-box: Dolt inacessível em $HOST:$PORT mesmo após retries — pulado (sem restart)"
    exit 0
  fi
fi

# --- discover all real databases (exclude system schemas) ---
DBS="$(dsql -q "SHOW DATABASES" --result-format csv 2>/dev/null | tail -n +2 \
        | grep -vxE 'information_schema|mysql|dolt')"
if [ -z "$DBS" ]; then log "FATAL: no databases discovered"; notify_fail "backup off-box: nenhum banco descoberto"; exit 0; fi

total=0; ok=0; failed=0; FAILED_DBS=""; FAILED_DBS_STREAK=""; ESCALATE_DBS=""; UNKNOWN_STREAK_DBS=""
HEAD_UNREAD_DBS=""   # ga-ke5w2ie.22: dbs backed up OK but whose head could not be read (alerted once, after the loop)
# ga-gqllbc: say which dbs run in ephemeral-staging mode tonight — "off(conf-unreadable ...)" must be
# visible, because an unreadable conf silently reverts hq to the permanent 9.5GB staging.
log "ephemeral staging mode: $(_eph_mode_summary)"
for db in $DBS; do
  total=$((total+1))
  dest="$BACKUP_ROOT/$db"
  # ga-gqllbc: an ephemeral db builds its staging from scratch, proves S3, then releases it.
  eph=0; _eph_is_ephemeral "$db" && eph=1
  # ga-94vxdw: `DOLT_BACKUP('add', …, 'file://<dest>')` CREATES <dest> when it is absent — and again for a
  # name that is already registered ("already exists"; measured on Dolt 2.3.1). For an ephemeral db whose
  # staging was released on purpose that re-made an EMPTY .dolt-backup/<db> every night, before the disk
  # gate had even run: the refusal then proved a directory that was never a backup ("local closure: no
  # manifest … NOT proven", 2026-10-02 04:01) and the log said S3 was unproven when it was not. So an
  # ephemeral db's staging is never created here: an empty leftover from the old behaviour is removed
  # (rmdir — only ever an EMPTY dir), and the remote is not registered for a staging that is not there.
  # Nothing needs the registration: the ephemeral flow never syncs through the server (_sync_ephemeral →
  # the offline sync-url, which creates the dir itself when a night really builds one). A staging that
  # IS there — and every non-ephemeral db, and any doubt about the conf — keeps the idempotent add as before.
  [ "$eph" -eq 1 ] && { _eph_drop_empty_staging "$db" "$dest" || true; }
  if [ "$eph" -eq 1 ] && [ ! -e "$dest" ]; then
    :
  else
    # ensure the backup remote is registered (idempotent — tolerate "already exists")
    dsql -q "USE \`$db\`; CALL DOLT_BACKUP('add', '${db}-backup', 'file://${dest}');" >/dev/null 2>&1 || true
  fi
  # capture the commit we are about to back up BEFORE syncing. On an append-only beads
  # store this pre-sync HEAD is always an ancestor of (or equal to) what the sync
  # captures, so it is GUARANTEED present in the backup — which makes the recorded
  # fingerprint verifiable in a restore ("... issues AS OF '<head>'"). Reading it AFTER
  # the sync instead would race a hot store (e.g. hq) and record a commit newer than
  # the backup actually contains.
  # ga-ke5w2ie.22: an unreadable head must never come out of this step looking like an empty one, nor like the
  # previous db's: head is reset here, set only by a valid read, and the reason is logged (see _db_head_of).
  # The backup itself does not depend on the head, so it goes on; the fingerprint just carries none for this db,
  # and without one dolt-restore-lab-mbp.sh cannot build its AS OF manifest (UNKNOWN). The alert is raised once,
  # after the loop, for the dbs backed up WITHOUT a head — a db that fails outright is already in the FAILED alert.
  head=""
  if _db_head_of "$db"; then
    head="$HEAD_VAL"
  else
    log "$db: WARN head NÃO gravado — $HEAD_WHY"
  fi
  # ga-ua269q: what the staging's manifest is BEFORE any sync attempt touches it — the
  # baseline _mirror_staging_after_aborted_sync compares against if a later disk refusal
  # follows an attempt that was cut. Taken per db, right before the first attempt.
  pre_fp="$(_staging_manifest_fp "$dest")"
  # 1) native consistent backup -> local staging (incremental)
  offline_done=0
  if ! _sync_disk_preflight "$db"; then
    # ga-qcrpxj: the refusal may be for space that only a manifest-less staging residue holds
    # (hq, 2026-09-29: 6.4GB of it, refused three nights running). If deleting exactly that would
    # let the sync fit, do the reinit-and-offline-sync now — its own gate runs AFTER the delete,
    # so the disk is measured, not assumed — instead of refusing for the residue's own sake.
    # Anything that is not a plain, quiet, readable, manifest-less residue (a staging WITH a
    # manifest, an unreadable one, a live writer, an unreadable size, a residue that would not
    # free enough) takes the refusal path below exactly as before.
    if _residue_reinit_would_unblock "$db" "$dest"; then
      if ! _sync_with_stale_manifest_recovery "$db" "$dest" "manifest-less staging residue refused the disk gate"; then
        failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(sync)"
        _backup_fail_note "$db"; continue
      fi
      offline_done=1
    else
      failed=$((failed+1))
      # ga-rt7ljo: the streak note is a cheap bookkeeping write — take it BEFORE the (slow, network)
      # mirror below, so a mirror that stalls or is killed can never lose tonight's failure count.
      _backup_fail_note "$db"
      # ga-btnq6h: today's local sync is refused, but mirroring the staging that already
      # exists needs no local disk — do it, and say in the alert whether S3 is sound.
      if _mirror_staging_after_disk_refusal "$db" "$dest"; then
        FAILED_DBS="$FAILED_DBS ${db}(disco)"
        # ga-gqllbc: S3 is now PROVEN restorable (and identical to the staging when one exists).
        # Tonight's backup still failed — but an ephemeral db's staging has no reason to stay,
        # and it is the very 9.5GB whose absence would let tomorrow's gate pass. The release
        # re-proves S3 itself; it never trusts the proof above.
        [ "$eph" -eq 1 ] && _eph_release_after_success "$db" "$dest"
      else
        FAILED_DBS="$FAILED_DBS ${db}(disco+s3)"
      fi
      continue
    fi
  fi
  # ga-gqllbc: an ephemeral db skips the server-mediated sync entirely (see _sync_ephemeral).
  if [ "$eph" -eq 1 ] && [ "$offline_done" -eq 0 ]; then
    if ! _sync_ephemeral "$db" "$dest"; then
      failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(sync)"
      _backup_fail_note "$db"; continue
    fi
    offline_done=1
  fi
  if [ "$offline_done" -eq 0 ] && ! DOLT_CLI_PASSWORD='' timeout "$SYNC_TIMEOUT" "$DOLT" --host "$HOST" --port "$PORT" \
        --user root --no-tls sql -q "USE \`$db\`; CALL DOLT_BACKUP('sync', '${db}-backup');" > "$SYNC_OUT" 2>&1; then
    cat "$SYNC_OUT" >> "$LOG"
    if is_stale_manifest_error "$(cat "$SYNC_OUT")"; then
      # Structural staging corruption (see is_stale_manifest_error above).
      # ga-yct7r1: reinit-retry alone used to give up here with no fallback —
      # _sync_with_stale_manifest_recovery now falls back to the same
      # server-free _offline_backup_sync the connection-timeout branch below
      # already uses, before counting this db as failed.
      if ! _sync_with_stale_manifest_recovery "$db" "$dest"; then
        failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(sync)"
        _backup_fail_note "$db"; continue
      fi
    elif is_connection_timeout_error "$(cat "$SYNC_OUT")"; then
      # Transient/load-dependent (ga-gdsq5) — staging itself is fine, only the
      # connection was cut mid-sync, so retry the same sync with no reinit,
      # via escalating waits (RETRY_WAITS_SEC) to give a possibly-different
      # load window a few chances instead of just one.
      if ! _sync_with_connection_timeout_retry "$db"; then
        # ga-o3nqy2: retries exhausted — the bottleneck is the SERVER
        # CONNECTION (30s listener.read_timeout_millis), not the data, so no
        # amount of retrying the same server-mediated call would help (this
        # is why hq has failed every night since 2026-09-11). Fall back to
        # the server-free path before giving up on this db.
        log "$db: connection-timeout retries exhausted — falling back to offline sync (no server involved)"
        if ! _sync_disk_preflight "$db"; then
          failed=$((failed+1))
          # ga-rt7ljo: streak note first — cheap bookkeeping, taken before the slow mirror.
          _backup_fail_note "$db"
          # ga-ua269q: this is where the measured hq chain lands (2026-09-26 04:01:13 → 04:02:05:
          # sync cut, retry's preflight refused, this one refused too). The retry loop's own
          # refusal falls through to here, so this one site covers both. The staging is mirrored
          # to S3 only if the aborted attempt left its manifest untouched — see the helper.
          if _mirror_staging_after_aborted_sync "$db" "$dest" "$pre_fp"; then
            FAILED_DBS="$FAILED_DBS ${db}(disco)"
          else
            FAILED_DBS="$FAILED_DBS ${db}(disco+s3)"
          fi
          continue
        fi
        if ! _offline_backup_sync "$db" "$dest"; then
          failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(sync)"
          _backup_fail_note "$db"; continue
        fi
        log "$db: offline-sync fallback OK"
      fi
    else
      log "$db: DOLT_BACKUP sync FAILED"; failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(sync)"
      _backup_fail_note "$db"; continue
    fi
  fi
  # 2) off-box mirror -> S3 (incremental; prune orphans; versioning retains history)
  if ! timeout "$S3_TIMEOUT" "$AWS" s3 sync "$dest/" "$S3/$db/" --delete --only-show-errors >> "$LOG" 2>&1; then
    log "$db: aws s3 sync FAILED"; failed=$((failed+1)); FAILED_DBS="$FAILED_DBS ${db}(s3)"
    _backup_fail_note "$db"; continue
  fi
  # fingerprint: issue count AS OF the exact captured commit (self-consistent + present
  # in the backup), so a restorer can verify: restore, then COUNT(*) issues AS OF <head>.
  if [ -n "$head" ]; then
    cnt="$(dsql -q "USE \`$db\`; SELECT COUNT(*) FROM issues AS OF '$head'" --result-format csv 2>/dev/null | tail -1)"
  else
    cnt="$(dsql -q "SELECT COUNT(*) FROM \`$db\`.issues" --result-format csv 2>/dev/null | tail -1)"
  fi
  sz="$(du -sh "$dest" 2>/dev/null | awk '{print $1}')"
  case "${cnt:-}" in ''|*[!0-9]*) cnt="-1" ;; esac
  printf '%s\t%s\t%s\t%s\n' "$db" "$cnt" "${head:-}" "${sz:-}" >> "$RAW"
  log "$db: OK (issues=$cnt head=${head:-?} size=${sz:-?})"
  [ -n "$head" ] || HEAD_UNREAD_DBS="$HEAD_UNREAD_DBS $db"
  ok=$((ok+1))
  _backup_fail_streak_note_success "$db"
  # ga-8f1uh0: best-effort space reclaim, AFTER the counters above already
  # reflect this run's real backup outcome — its own success/failure is
  # logged and (when non-disk) notified inside the helper, but never changes
  # $ok/$failed/$FAILED_DBS for the core backup that already succeeded.
  if [ "$eph" -eq 1 ]; then
    # ga-gqllbc: nothing to reseed — the staging is transient. Prove S3, then free it.
    _eph_release_after_success "$db" "$dest"
  else
    _reseed_staging_if_enabled "$db"
  fi
done

# --- JSONL archive offsite mirror (ga-7gfd34) --------------------------------
# Independent of the per-db loop above — runs unconditionally regardless of
# $failed, so a stuck/failing db backup (e.g. hq) never skips this.
JSONL_OFFSITE_STATUS="skipped"
if [ -d "$JSONL_ARCHIVE_DIR" ]; then
  jsonl_offsite_sync
  case "$?" in
    0) JSONL_OFFSITE_STATUS="ok" ;;
    2) JSONL_OFFSITE_STATUS="skipped" ;;
    *) JSONL_OFFSITE_STATUS="failed" ;;
  esac
else
  log "jsonl-offsite: SKIP — archive dir not found at $JSONL_ARCHIVE_DIR"
fi

# --- publish a run fingerprint to S3 (small; latest + dated) ---
RUN_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if "$AWS" --version >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  # ga-gjfe78: a db that failed tonight must stay in the file, marked failed and
  # with the date of its last good backup — see _build_run_fingerprint. The last
  # good values come from the PREVIOUS night's file, so fetch it, but only when
  # something failed: a clean night never reads it, and its output is
  # byte-identical to what it always was. A fetch that fails leaves an empty
  # file, which the builder reads as "could not find out" (last_ok stays null),
  # never as "there was none".
  PREV_META=""
  if [ "$failed" -gt 0 ]; then
    PREV_META="$(mktemp)"
    if ! timeout "${META_FETCH_TIMEOUT:-60}" "$AWS" s3 cp "$S3/_meta/latest.json" "$PREV_META" --only-show-errors >> "$LOG" 2>&1; then
      log "fingerprint: could not fetch the previous _meta/latest.json — failed dbs are published with last_ok=null (not known)"
      : > "$PREV_META"
    fi
  fi
  # Never publish a fingerprint that did not build: an empty/invalid file here
  # would REPLACE the last good one (a missing entry is safe for consumers, a
  # corrupt file is not). Left alone, the old file keeps its older run_utc, which
  # keeps every consumer's freshness check inert.
  if _build_run_fingerprint "$RAW" "$RUN_UTC" "$PORT" "$ok" "$failed" "$total" "$DBS" "$FAILED_DBS" "$PREV_META" > "$META" 2>> "$LOG" \
     && python3 -c 'import json,sys; sys.exit(0 if isinstance(json.load(open(sys.argv[1])), dict) else 1)' "$META" 2>> "$LOG"; then
    # ga-dgnpyj: a failed upload is logged + notify_fail'd inside; this script has
    # no `set -e`, and a failed upload must not abort the rest of the run.
    _publish_run_fingerprint
  else
    log "fingerprint: could not build a valid run fingerprint — NOT publishing (the last good _meta/latest.json stays)"
    notify_fail "backup off-box: fingerprint _meta/latest.json não foi gerado — NÃO publicado (fica o último bom); ver $LOG"
  fi
  [ -z "$PREV_META" ] || rm -f "$PREV_META"
fi

log "=== run complete: ok=$ok failed=$failed total=$total jsonl_offsite=$JSONL_OFFSITE_STATUS ==="
if [ "$failed" -gt 0 ]; then
  notify_fail "backup off-box: $failed/$total store(s) FALHARAM:${FAILED_DBS} — noites seguidas sem backup OK:${FAILED_DBS_STREAK}"
  _backup_escalate_if_needed
fi
# ga-ke5w2ie.22: the backup of these dbs is fine, but their entry in _meta/latest.json went out WITHOUT a head
# (the reason is in the log, one WARN line per db), so the AS OF restore proof cannot run on them.
if [ -n "$HEAD_UNREAD_DBS" ]; then
  notify_fail "backup off-box: o backup de${HEAD_UNREAD_DBS} subiu, mas o head não foi lido — o _meta/latest.json sai sem head nesse(s) banco(s) e o ensaio de restore AS OF fica UNKNOWN neles; motivo no log ($LOG)"
fi
if [ "$JSONL_OFFSITE_STATUS" = "failed" ]; then
  notify_fail "backup off-box: cópia offsite do JSONL não subiu (ver $LOG)"
fi
exit 0

# ============================================================================
# RESTORE PROCEDURE (verified working — never touches the live store)
# ----------------------------------------------------------------------------
#   BUCKET=urblink-dolt-backups ; DB=property_scrapers ; SCRATCH=/tmp/dolt-restore
#   rm -rf "$SCRATCH"; mkdir -p "$SCRATCH/pull/$DB"
#   aws s3 sync "s3://$BUCKET/$DB/" "$SCRATCH/pull/$DB/"          # pull backup from S3
#   cd "$SCRATCH"
#   dolt backup restore "file://$SCRATCH/pull/$DB" "restored_$DB" # NO DOLT_CLI_PASSWORD (local CLI)
#   cd "restored_$DB"
#   dolt sql -q "SELECT COUNT(*) FROM issues"                     # verify vs _meta/latest.json
#   dolt sql -q "SELECT hash FROM dolt_branches WHERE name = 'main'"   # the head latest.json records (not dolt_log: it reads the whole history, ga-ke5w2ie.22)
# To adopt into the live server you would `dolt sql-server`-import the restored dir on a
# SCRATCH data-dir first and reconcile — NEVER overwrite the running .beads/dolt/<db>.
# ============================================================================
