#!/usr/bin/env bash
# The gate's `bd create` must carry its own --id: without it bd counts the whole issues table and the create dies at the 30 s server limit (16/12/2026).
set -u
DIR=$(cd "$(dirname "$0")" && pwd); D="${DISPATCHER_UNDER_TEST:-$DIR/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/gate-create-id.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
awk '/SELFTEST-EXTRACT gate-bd-create: BEGIN/{p=1} p; /SELFTEST-EXTRACT gate-bd-create: END/{p=0}' "$D" > "$T/block.sh"
grep -q '^gate_bd_create_id()' "$T/block.sh" || { echo "BAD could not cut gate-bd-create out of $D"; exit 1; }
export CALLS="$T/calls" MODE=ok; : > "$CALLS"
cat > "$T/run.sh" <<R
set -euo pipefail
GC_CITY=/nonexistent GATE_BD_CREATE_RETRY_SLEEP=0
log(){ :; }; warn(){ :; }
bd(){ case " \$* " in
  *" create "*) printf '%s\n' "\$*" | tr '\n' ' ' >> "\$CALLS"; echo >> "\$CALLS"
     if [ "\$MODE" = failfirst ] && [ "\$(grep -c . "\$CALLS")" -lt 2 ]; then return 1; fi
     local prev="" x; for x in "\$@"; do [ "\$prev" != --id ] || { echo "{\"id\":\"\$x\"}"; return 0; }; prev="\$x"; done; echo '{"id":"ga-auto"}' ;;
  *" list "*) echo '[]' ;; esac; }
. "$T/block.sh"
gate_bd_create_id "what" "a title" "a desc" -t chore -l lab:x
echo "ID=\$GATE_BD_CREATED_ID"
R
ok=0; bad=0; t(){ if eval "$2"; then ok=$((ok+1)); echo "ok  $1"; else bad=$((bad+1)); echo "BAD $1"; fi; }
o=$(/bin/bash "$T/run.sh" 2>&1)
t "create carries an explicit 8-character id and returns it" 'printf "%s" "$o" | grep -qE "^ID=ga-[0-9a-z]{8}$" && grep -qE -- "--id ga-[0-9a-z]{8} " "$CALLS"'
: > "$CALLS"; o=$(MODE=failfirst /bin/bash "$T/run.sh" 2>&1)
t "a second attempt draws a different id" '[ "$(grep -oE -- "--id ga-[0-9a-z]{8}" "$CALLS" | sort -u | wc -l)" -eq 2 ]'
: > "$CALLS"; o=$(GATE_BD_CREATE_ID_PREFIX=off /bin/bash "$T/run.sh" 2>&1)
t "off: bd picks the id, as before" 'printf "%s" "$o" | grep -q "^ID=ga-auto$" && ! grep -q -- "--id" "$CALLS"'
echo "$ok ok, $bad BAD"; [ "$bad" -eq 0 ]
