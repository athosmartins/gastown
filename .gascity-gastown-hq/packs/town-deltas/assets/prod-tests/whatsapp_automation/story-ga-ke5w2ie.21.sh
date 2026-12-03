#!/usr/bin/env bash
# prod-tests/whatsapp_automation/story-ga-ke5w2ie.21.sh
#
# Story-specific prod test for ga-ke5w2ie.21 — canário pbh_protocolos_feed no mini 16
# (o 64 manda known+código por ssh, o 16 roda o browser, o 64 valida e ingere).
# Invoked by run.sh when STORY_ID=ga-ke5w2ie.21.
#
# WHAT THIS PROVES, against the code DEPLOYED in the WA runtime:
#   1. a runner choice nobody knows runs NOTHING (no ssh, no local node);
#   2. with ssh16 and the 16 unreachable, no NDJSON is produced and node never
#      runs on the 64 (no silent local fallback);
#   3. only a whole, finished NDJSON is accepted;
#   4. the scheduled wrapper takes the choice from the file outside the repo.
#
# DOES NOT PROVE that a round works on the real 16 (done by hand before merge,
# see the bead) nor the 3-day verdict (ga-ke5w2ie.28).
#
# No network, no real notify, no production write: fake ssh/node on PATH,
# NOTIFY_DISABLE=1, every file in a scratch directory.

set -uo pipefail

WA_ROOT="${WA_ROOT:-/Users/athos/gt/whatsapp_automation}"
CHOICE_FILE="${PBH_PROTOCOLOS_RUNNER_FILE:-$HOME/shared/config/pbh_protocolos.runner}"

log()  { echo "[prod-test:ga-ke5w2ie.21] $*"; }
fail() { echo "[prod-test:ga-ke5w2ie.21] FAIL: $*" >&2; exit 1; }

for f in scripts/pbh_protocolos_ssh16.py scripts/pbh_protocolos_coleta.py launchd/pbh-protocolos-feed-wrapper.sh; do
  [ -f "$WA_ROOT/$f" ] || fail "$f not found under $WA_ROOT — deploy incomplete?"
done

# empty → impossible (mktemp prints a path or fails); failed → stop here: nothing runs, nothing is removed
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/ga-ke5w2ie21.XXXXXX") || fail "mktemp failed — no scratch directory"
case "$SCRATCH" in
  */ga-ke5w2ie21.*) ;;
  *) fail "unusable scratch directory: '$SCRATCH'" ;;
esac
cleanup() { find "$SCRATCH" -mindepth 1 -delete 2>/dev/null; rmdir "$SCRATCH" 2>/dev/null; }
trap cleanup EXIT

mkdir -p "$SCRATCH/bin" "$SCRATCH/base/scripts" || fail "could not prepare the scratch directory"
printf '#!/bin/sh\necho "ssh $*" >> "%s/calls"\nexit 255\n' "$SCRATCH" > "$SCRATCH/bin/ssh"
printf '#!/bin/sh\necho "node $*" >> "%s/calls"\nexit 0\n' "$SCRATCH" > "$SCRATCH/bin/node"
chmod +x "$SCRATCH/bin/ssh" "$SCRATCH/bin/node" || fail "could not make the fakes executable"

log "asserting runner selection and NDJSON validation in $WA_ROOT ..."
env -u PBH_PROTOCOLOS_SSH_HOSTS PATH="$SCRATCH/bin:$PATH" NOTIFY_DISABLE=1 PYTHONDONTWRITEBYTECODE=1 \
  PBH_PROTOCOLOS_SSH16_LOG="$SCRATCH/ssh16.jsonl" python3 - "$WA_ROOT" "$SCRATCH" <<'PY' || fail "deployed runner does not behave as the story requires"
import os, sys
from pathlib import Path
root, tmp = Path(sys.argv[1]), Path(sys.argv[2])
sys.path.insert(0, str(root / "scripts"))
import pbh_protocolos_coleta as C
import pbh_protocolos_ssh16 as S

known, out, calls = tmp / "known.json", tmp / "run.ndjson", tmp / "calls"
known.write_text('{"ids": []}')

def check(cond, what):
    if not cond:
        raise SystemExit(f"assertion failed: {what}")

os.environ["PBH_PROTOCOLOS_RUNNER"] = "valor-que-ninguem-conhece"
why = C.default_runner(known, out, 1)
check(why and "desconhecido" in why, f"unknown choice must be refused, got {why!r}")
check(not calls.exists() and not out.exists(), "unknown choice must run nothing")

os.environ["PBH_PROTOCOLOS_RUNNER"] = "ssh16"
why = C.default_runner(known, out, 1)
check(why and why.startswith("ssh16: ") and "inalcan" in why.replace("ç", "c"), f"unreachable 16 must be reported, got {why!r}")
ran = calls.read_text().splitlines()
check(ran and all(l.startswith("ssh ") for l in ran), f"only ssh may run, got {ran!r}")
check(not out.exists(), "an unreachable 16 must leave no NDJSON")

run = b'{"kind":"run","outcome":"ok"}\n'
check(S.validar(run) is None, "a whole finished NDJSON must pass")
for bad in (b"", run[:-5], b'{"kind":"feed"}\n', b"{x\n" + run):
    check(S.validar(bad), f"must be refused: {bad!r}")
PY

log "asserting the deployed wrapper reads the choice file ..."
printf 'import os\nprint(os.environ.get("PBH_PROTOCOLOS_RUNNER") or "<nenhum>")\n' > "$SCRATCH/base/scripts/pbh_protocolos_coleta.py"
printf 'ssh16\n' > "$SCRATCH/choice"
env -u PBH_PROTOCOLOS_RUNNER PBH_PROTOCOLOS_BASEDIR="$SCRATCH/base" PBH_PROTOCOLOS_RUNNER_FILE="$SCRATCH/choice" \
  PYTHONDONTWRITEBYTECODE=1 bash "$WA_ROOT/launchd/pbh-protocolos-feed-wrapper.sh" || fail "deployed wrapper exited non-zero"
# empty or unreadable log → no match below → fail
grep -q 'rc=0 ssh16$' "$SCRATCH/base/logs/pbh_protocolos_feed.log" || fail "deployed wrapper did not export the choice read from the file"

# Production state, reported and only failed on a value that would stop the hourly collection.
# a broken symlink is not "no file": the wrapper reads it as unreadable, so it goes to the read below and fails
if [ ! -e "$CHOICE_FILE" ] && [ ! -L "$CHOICE_FILE" ]; then
  log "canary OFF: no choice file at $CHOICE_FILE (collection runs on the 64)"
else
  # empty → runs on the 64; unreadable → the collection would not run anywhere: fail
  choice=$(tr -d '[:space:]' < "$CHOICE_FILE") || fail "choice file unreadable: $CHOICE_FILE"
  case "$choice" in
    ssh16) log "canary ON: $CHOICE_FILE = ssh16" ;;
    ""|local) log "canary OFF: $CHOICE_FILE = '${choice}'" ;;
    *) fail "unknown runner in $CHOICE_FILE: '$choice' — the hourly collection is not running anywhere" ;;
  esac
fi

log "PASS"
