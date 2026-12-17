#!/usr/bin/env bash
# gate-l23lwma-bd-create-retry-mutants.selftest.sh (ga-l23lwma) — the bench behind gate-l23lwma-bd-create-retry.selftest.sh
#
# Each row of the table breaks ONE thing in a COPY of the dispatcher (the text between the @@ must occur exactly once; <NL> is a newline) and the
# test, pointed at that copy (GATE_L23_DISPATCHER), must go red on every scenario id the row lists. A row that stays green, or does not name its
# ids in the test's `RESULTADO` line, is a hole in the test. The mutants live in this file (not in the locked test) because their anchors exist
# only in the fixed dispatcher. Runs the mutants 6 at a time. Exit 0 iff the unmutated copy is green and every mutant is killed.
#
# Not a row, on purpose: `_GATE_BD_LANDED_ID=""` at the top of _gate_bd_create_landed (the caller never reads it when the read failed); the -e of
# `jq -er` (a non-list answer is an `error(...)` for jq either way); and the `|| ef=""` after each mktemp: the helper is only ever called inside
# `|| true` / `|| rb=$?`, where errexit is off, and a failed mktemp leaves `ef` empty anyway. The guards stay for a caller that is not in such a list.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_L23_MUT_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
TEST="$SELF_DIR/gate-l23lwma-bd-create-retry.selftest.sh"
[ -f "$DISPATCHER" ] && [ -f "$TEST" ] || { echo "FATAL: dispatcher or test not found"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 not found"; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/l23mut.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$W"' EXIT
echo "== gate-l23lwma-bd-create-retry-mutants.selftest (ga-l23lwma) =="

# name@@scenario ids that must go red@@text that occurs once@@what it becomes
cat > "$W/table.txt" <<'TABLE'
tries-default-1@@R1 V1@@tries="${GATE_BD_CREATE_TRIES:-2}"@@tries="${GATE_BD_CREATE_TRIES:-1}"
stderr-dropped@@R1 R3 V2@@--json 2>"${ef:-/dev/null}") || rc=$?@@--json 2>/dev/null) || rc=$?
stderr-not-read@@R1 R3 V2@@    err=""<NL>    if [ -n "$ef" ]; then err=$(head -c 2000 "$ef" 2>/dev/null) || true; rm -f "$ef"; fi@@    err=""<NL>    if [ -n "$ef" ]; then rm -f "$ef"; fi
stdout-not-logged@@R18@@stdout=[$(_gate_bd_oneline "$out")]"@@stdout=[]"
id-parse-takes-null@@R18@@jq -r '.id // empty' 2>/dev/null) || id=""@@jq -r '.id' 2>/dev/null) || id=""
read-back-dropped@@R2 V3 R12 R17 H3@@rbt=1; rb=0; _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?@@rbt=1; rb=0; _GATE_BD_LANDED_ID=""
last-attempt-not-read-back@@R12 R17 R3 V2@@    rbt=1; rb=0; _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?@@    rbt=1; rb=0; if [ "$try" -lt "$tries" ]; then _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?; fi
unknown-read-as-not-there@@R4 R10 R11 V4@@if [ "$rb" -ne 0 ]; then@@if false; then
unknown-then-retries-anyway@@R4 V4@@      break<NL>    fi<NL>    if [ -n "$_GATE_BD_LANDED_ID" ]; then@@      :<NL>    fi<NL>    if [ -n "$_GATE_BD_LANDED_ID" ]; then
token-not-matched@@R6 V6@@map(. == $t) | any@@map(true) | any
token-not-sent@@R2 V3 H3@@-d "$desc"$'\n'"create_token: $tok" --json@@-d "$desc" --json
list-truncated-at-50@@R7 R1@@list --json --all --include-infra --limit 0 "${la[@]}"@@list --json --all --include-infra "${la[@]}"
labels-not-collected@@R1 R2 V1 V3@@    [ "$prev" != "-l" ] || want+=("$a")@@    :
success-keeps-looping@@R5 H1 V5@@      log "bd-create ok: $what id=$id secs=$secs attempt=$try/$tries"<NL>      return 0@@      log "bd-create ok: $what id=$id secs=$secs attempt=$try/$tries"<NL>      continue
nonzero-rc-with-id-rejected@@R9@@    if [ -n "$id" ]; then<NL>      GATE_BD_CREATED_ID="$id"@@    if [ -n "$id" ] && [ "$rc" -eq 0 ]; then<NL>      GATE_BD_CREATED_ID="$id"
json-flag-dropped@@R5 R1 V5@@ --json 2>"${ef:-/dev/null}") || rc=$?@@ 2>"${ef:-/dev/null}") || rc=$?
title-dropped@@R5 V5@@create "$title" ${idf[@]+"${idf[@]}"} ${flags[@]+"${flags[@]}"}@@create ${idf[@]+"${idf[@]}"} ${flags[@]+"${flags[@]}"}
seconds-constant@@R8@@    secs=$((SECONDS - t0))@@    secs=0
nap-removed@@R1 V1 R15@@if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then sleep "$nap" || true; fi@@if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then :; fi
nap-hardcoded@@R15@@if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then sleep "$nap" || true@@if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then sleep 5 || true
read-back-not-repeated@@R4 R10 R11 V4@@while [ "$rb" -ne 0 ] && [ "$rbt" -lt "$rbtries" ]; do@@while false; do
read-back-asked-one-too-many@@R4 R10 R11 V4@@[ "$rbt" -lt "$rbtries" ]; do@@[ "$rbt" -le "$rbtries" ]; do
read-back-repeated-after-it-answered@@R1@@while [ "$rb" -ne 0 ] && [ "$rbt" -lt "$rbtries" ]; do@@while [ "$rbt" -lt "$rbtries" ]; do
retried-read-back-without-a-nap@@R4 R10 R11 V4@@      if [ "$nap" -gt 0 ]; then sleep "$nap" || true; fi<NL>      rbt=$((rbt + 1))@@      :<NL>      rbt=$((rbt + 1))
retry-read-back-dropped@@R4 R10 R11 V4@@      rbt=$((rbt + 1)); rb=0; _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?@@      rbt=$((rbt + 1)); rb=0
nap-after-the-last-attempt@@R3 V2@@if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then sleep@@if [ "$nap" -gt 0 ]; then sleep
nap-also-after-the-read-back@@R1@@    rbt=1; rb=0; _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?@@    rbt=1; rb=0; _gate_bd_create_landed "$tok" ${want[@]+"${want[@]}"} || rb=$?; if [ "$try" -lt "$tries" ] && [ "$nap" -gt 0 ]; then sleep "$nap" || true; fi
one-attempt-too-many@@R3 V2@@  while [ "$try" -lt "$tries" ]; do@@  while [ "$try" -le "$tries" ]; do
tries-not-validated@@R14@@  case "$tries" in [1-5]) ;; *) tries=2 ;; esac@@  :
tries-range-widened@@R14@@case "$tries" in [1-5]) ;;@@case "$tries" in [1-9]) ;;
tries-range-narrowed@@R14@@case "$tries" in [1-5]) ;;@@case "$tries" in [1-4]) ;;
zero-tries-allowed@@R14@@case "$tries" in [1-5]) ;;@@case "$tries" in [0-5]) ;;
nap-not-validated@@R15@@  case "$nap" in [0-9]|[0-9][0-9]) ;; *) nap=5 ;; esac@@  :
nap-range-widened@@R15@@case "$nap" in [0-9]|[0-9][0-9]) ;;@@case "$nap" in [0-9]|[0-9][0-9]|[0-9][0-9][0-9]) ;;
nap-range-narrowed@@R15@@case "$nap" in [0-9]|[0-9][0-9]) ;;@@case "$nap" in [0-9]) ;;
created-id-not-reset@@H2@@  GATE_BD_CREATED_ID=""<NL>  # attempts: 1-5@@  :<NL>  # attempts: 1-5
give-up-says-success@@H2@@  warn "bd-create GAVE UP: $what after $try attempt(s)"<NL>  return 1@@  warn "bd-create GAVE UP: $what after $try attempt(s)"<NL>  return 0
adoption-says-failure@@H3@@adopted, no second create"<NL>      return 0@@adopted, no second create"<NL>      return 1
no-stderr-file-fallback-in-create@@H4@@ --json 2>"${ef:-/dev/null}") || rc=$?@@ --json 2>"$ef") || rc=$?
no-stderr-file-fallback-in-read-back@@H4@@"${la[@]}" 2>"${ef:-/dev/null}") || rc=$?@@"${la[@]}" 2>"$ef") || rc=$?
temp-file-leaked-by-create@@R3 V2@@err=$(head -c 2000 "$ef" 2>/dev/null) || true; rm -f "$ef"; fi@@err=$(head -c 2000 "$ef" 2>/dev/null) || true; fi
temp-file-leaked-by-read-back@@R2 R4@@_GATE_BD_READ_ERR=$(head -c 2000 "$ef" 2>/dev/null) || true; rm -f "$ef"; fi@@_GATE_BD_READ_ERR=$(head -c 2000 "$ef" 2>/dev/null) || true; fi
log-keeps-newlines@@R19@@| tr '\r\n\t' '   ' | tr -d@@| tr -d
log-keeps-control-chars@@R19@@tr -d '\000-\010\013\014\016-\037' | cut@@cat | cut
log-not-cut@@R20@@ | cut -c1-300; }@@; }
read-back-answer-not-logged@@R10 R11@@_GATE_BD_READ_ERR="the answer is not a JSON list of beads: $(_gate_bd_oneline "$out")"; return 1; }@@_GATE_BD_READ_ERR="the answer is not a JSON list of beads"; return 1; }
failed-line-gone@@R1 R3@@    warn "bd-create FAILED: @@    : "bd-create FAILED:
ok-line-gone@@R5@@      log "bd-create ok: @@      : "bd-create ok:
landed-line-gone@@R2@@      warn "bd-create LANDED: @@      : "bd-create LANDED:
unknown-line-gone@@R4@@      warn "bd-create UNKNOWN: @@      : "bd-create UNKNOWN:
give-up-line-gone@@R3@@  warn "bd-create GAVE UP: @@  : "bd-create GAVE UP:
odd-rc-line-gone@@R9@@ || warn "bd-create: $what — bd exited rc=@@ || : "bd-create: $what — bd exited rc=
step6-id-not-taken@@R5 R1@@GATE_RUN_ID="${GATE_BD_CREATED_ID:-}"@@GATE_RUN_ID=""
step6-failure-kills-the-run@@R3@@  -l "source-bead:$BEAD_ID" || true<NL>GATE_RUN_ID=@@  -l "source-bead:$BEAD_ID"<NL>GATE_RUN_ID=
step6-label-dropped@@R5 R1@@  -l gate-status:running \<NL>  -l "source-bead:$BEAD_ID" || true@@  -l "source-bead:$BEAD_ID" || true
step6-desc-line-dropped@@R5@@marker_id: $MARKER_ID<NL>started_at: $NOW<NL>@@started_at: $NOW<NL>
step7-id-not-taken@@V5 V1@@  VERDICT_BEAD_ID="${GATE_BD_CREATED_ID:-}"@@  VERDICT_BEAD_ID=""
step7-failure-kills-the-gate@@V2 V4@@    -l verdict:pending || true@@    -l verdict:pending
step7-label-dropped@@V5@@    -l "reviewer-index:$i" \<NL>    -l verdict:pending || true@@    -l verdict:pending || true
TABLE

cat > "$W/mutate.py" <<'PY'
import os, sys
src, table, outdir = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src, encoding="utf-8").read()
os.makedirs(outdir, exist_ok=True)
bad = 0
for ln in open(table, encoding="utf-8"):
    ln = ln.rstrip("\n")
    if not ln or ln.startswith("#"):
        continue
    parts = ln.split("@@")
    if len(parts) != 4:
        print("TABLE\t%s\t%d parts" % (ln[:40], len(parts)), file=sys.stderr); bad = 1; continue
    name, ids, find, repl = parts
    find = find.replace("<NL>", "\n"); repl = repl.replace("<NL>", "\n")
    n = text.count(find)
    if n != 1:
        print("ANCHOR\t%s\toccurs %d times (must be 1)" % (name, n), file=sys.stderr); bad = 1; continue
    path = os.path.join(outdir, name + ".sh")
    open(path, "w", encoding="utf-8").write(text.replace(find, repl))
    print("%s\t%s\t%s" % (name, ids, path))
sys.exit(bad)
PY

cat > "$W/one.sh" <<'EOS'
#!/usr/bin/env bash
GATE_L23_DISPATCHER="$2" ${GATE_L23_BASH:-bash} "$TEST" > "$W/out.$1" 2>&1; echo $? > "$W/rc.$1"
EOS

python3 -I "$W/mutate.py" "$DISPATCHER" "$W/table.txt" "$W/m" > "$W/index.txt" || { echo "FATAL: the table does not fit the dispatcher (anchors above)"; exit 1; }
N=$(wc -l < "$W/index.txt" | tr -d ' ')

# baseline: the dispatcher as it is
GATE_L23_DISPATCHER="$DISPATCHER" ${GATE_L23_BASH:-bash} "$TEST" > "$W/out.base" 2>&1; BRC=$?
[ "$BRC" -eq 0 ] && echo "  ✓ unmutated dispatcher: the test is green" || { echo "  ✗ unmutated dispatcher: the test is RED (rc=$BRC) — a bench on a red test proves nothing"; tail -5 "$W/out.base"; echo "RESULTADO mutantes=$N mortos=0 vivos=base-vermelha"; exit 1; }

export W TEST GATE_L23_BASH
cut -f1,3 "$W/index.txt" | xargs -P 6 -n 2 bash "$W/one.sh"

KILLED=0; ALIVE=""
while IFS="$(printf '\t')" read -r name ids path; do
  rc=$(cat "$W/rc.$name" 2>/dev/null || echo missing)
  red=$(sed -n 's/^RESULTADO falhas=[0-9]* de [0-9]*://p' "$W/out.$name" | tail -1)
  miss=""
  for id in $ids; do case " $red " in *" $id "*) ;; *) miss="$miss $id" ;; esac; done
  if [ "$rc" != 0 ] && [ "$rc" != missing ] && [ -z "$miss" ]; then KILLED=$((KILLED+1)); echo "  ✓ killed: $name (red:$red)"
  else ALIVE="$ALIVE $name"; echo "  ✗ NOT KILLED: $name — rc=$rc, red:[$red], expected red but was not:[$miss]"; fi
done < "$W/index.txt"

echo
echo "gate-l23lwma-bd-create-retry-mutants.selftest: $KILLED of $N mutants killed"
echo "RESULTADO mutantes=$N mortos=$KILLED vivos:${ALIVE:- nenhum}"
[ "$KILLED" -eq "$N" ]
