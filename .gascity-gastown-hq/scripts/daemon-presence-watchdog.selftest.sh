#!/usr/bin/env bash
# daemon-presence-watchdog.selftest.sh — ga-p7hymz.1: the watchdog's DEFAULT config must watch com.gascity.child-priority-janitor,
# and what it watches must be what launchd actually writes.
#
# `daemon-presence-watchdog.sh --selftest` (scenario 22c) checks the string half from its own env. This file checks the half that
# needs the plist: the heartbeat threshold must be > 2x the plist's StartInterval (a missed cycle must not kickstart a healthy job)
# and the heartbeat file must be the plist's StandardOutPath (any other name is "file absent" forever, which the watchdog reads as
# "no verdict" — silence, never an alarm).
#
# THREE STATES, on every input of `wiring`: script/plist unreadable (missing, chmod 000) → BAD "unreadable or missing"; read ok but
# the entry/key is not there (no heartbeat line, empty plist) → BAD "not found"; read ok and present → compared. The first two never
# become OK: an unreadable input reproves, it does not pass blank. The cases at the bottom INJECT each failure and require rc != 0.
#
# ga-2hd02v.1.17: the same proof for com.gascity.hetzner-occupancy-watch (last section). That job was installed on the mini with no DPW
# entry (PRESENCE-DRIFT on every cycle) and this file, which only knew the janitor, could not tell: `wiring` now takes the label as its 3rd
# argument, and reads StandardOutPath whether the <string> sits on the key's line (the watch's plist) or on the next one (the janitor's).
#
# ga-ki02nmt: the same proof for com.gascity.jsonl-export (StartInterval 900) and com.gascity.jsonl-hourly-offsite (1800), the two backup jobs that left
# the order dispatcher for launchd. `wiring` takes the upper limit of the threshold as a 4th argument (default 3000 s, unchanged for the three jobs above):
# the offsite's own rule "> 2x StartInterval" already means > 3600 s, so a 3000 s cap could never pass it; its cap is 6000 s (3 cycles = 5400 s).
# The exporter is the exception to "the heartbeat is the plist's StandardOutPath": a clean run with no change prints nothing to stdout, so its heartbeat is
# the script's own log (jsonl-export.log: `start pid=` on a run that exports, `skipped-low-disk` on a tick skipped for the disk) and `wiring` proves THAT instead
# (5th/6th arguments): a static grep for the file name and for both writers. That they are REACHED (one start + one end rc=0 per clean run, the skip line) is jsonl-export.selftest.sh.
#
# ga-77f9q9h: the same proof for com.gascity.ask-athos-relay (StartInterval 180, limit 540 s, heartbeat = the plist's .out), plus a static proof on ask-athos-relay.py that `start` is logged BEFORE the kill-switch
# and the flock (so the .out advances on every tick, off-switch and slow round included). The sweep that turns a stale .out into WEDGE + kickstart is scenario 22f of daemon-presence-watchdog.sh --selftest.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DPW="${DPW_PATH:-$HERE/daemon-presence-watchdog.sh}"
PLIST="${JANITOR_PLIST_PATH:-$HERE/com.gascity.child-priority-janitor.plist}"
LBL="com.gascity.child-priority-janitor"

W="$(mktemp -d "${TMPDIR:-/tmp}/dpw-janitor-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$W" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }

# wiring <watchdog-script> <plist> [<label> [<cap-seconds> [<own-log-basename> <writer-script>]]]: prints "OK ..."/"BAD ..." per proof; rc 1 if any BAD. <label> is the
# janitor's unless given; <cap-seconds> is the highest threshold that still "catches a hang" (3000 unless given). With <own-log-basename> the heartbeat is NOT the plist's
# StandardOutPath but the log the job's own script writes (ga-ki02nmt, the exporter: a clean run with no change prints nothing to stdout, so a .out heartbeat goes stale on a
# healthy job): the watchdog entry must name that file, and <writer-script> must default its log to it and carry both writers a heartbeat needs (`start pid=` and `skipped-low-disk`).
wiring() {
  local s="$1" p="$2" lbl="${3-$LBL}" cap="${4-3000}" ownlog="${5-}" writer="${6-}" rc=0 line file max int out lre
  if [ ! -r "$s" ]; then echo "BAD watchdog script unreadable or missing ($s)"; return 1; fi
  if [ ! -r "$p" ]; then echo "BAD plist unreadable or missing ($p)"; return 1; fi
  # a label handed over EMPTY is not the janitor's: it reproves (the ${3-} default only covers an argument that was never given)
  if [ -z "$lbl" ]; then echo "BAD no label to prove (empty argument)"; return 1; fi
  # a cap that is not a whole number is a bad call, not "no cap": it reproves (vazio → BAD; falhou/ilegível → BAD, nunca um teto que deixa tudo passar)
  case "$cap" in ''|*[!0-9]*) echo "BAD cap is not a whole number ([$cap])"; return 1 ;; esac
  # vazio (sem a linha) → line vazia → BAD "no heartbeat entry"; falhou (grep rc != 0) → mesma saída vazia → BAD, nunca OK
  line="$(grep -E "^$lbl[|][^|]+[|][0-9]+" "$s" 2>/dev/null | head -1)"
  file="$(printf '%s' "$line" | awk -F'|' '{print $2}')"
  max="$(printf '%s' "$line" | awk -F'|' '{print $3}' | tr -cd '0-9')"
  if [ -n "$line" ]; then echo "OK heartbeat entry present ($line)"; else echo "BAD no heartbeat entry for $lbl in $s"; rc=1; fi
  # vazio → impossível (o label vazio reprovou acima); falhou (sed rc != 0) → lre vazio → o BAD abaixo (sem o -n o regex perderia o label e provaria outra coisa)
  lre="$(printf '%s' "$lbl" | sed 's/\./\\./g')"
  if [ -n "$lre" ] && grep -Eq "^DPW_CRITICAL=\"\\\$\{DPW_CRITICAL:-([^}]* )?${lre}[ }]" "$s" 2>/dev/null; then
    echo "OK $lbl is in the DPW_CRITICAL default (the heartbeat entry is reachable)"
  else
    echo "BAD $lbl is NOT in the DPW_CRITICAL default (a heartbeat entry for it would be dead config)"; rc=1
  fi
  # vazio → int/out vazios → BAD "not found" abaixo; falhou (sed/awk rc != 0) → mesma saída vazia → BAD, nunca OK
  # StandardOutPath: o <string> vem na linha da chave (plist do vigia de ocupação) ou na seguinte (plist do janitor); só lê a seguinte se a da chave não o tem
  int="$(sed -n 's|.*<key>StartInterval</key><integer>\([0-9][0-9]*\)</integer>.*|\1|p' "$p" 2>/dev/null | head -1)"
  out="$(awk '/<key>StandardOutPath<\/key>/{ if ($0 !~ /<string>/) getline; gsub(/.*<string>|<\/string>.*/,""); print; exit }' "$p" 2>/dev/null)"
  case "$int" in
    ''|*[!0-9]*) echo "BAD StartInterval not found in $p ([$int]) — cannot prove the threshold"; rc=1 ;;
    *)
      case "$max" in
        ''|*[!0-9]*) echo "BAD heartbeat threshold is not a number ([$max])"; rc=1 ;;
        *)
          if [ "$max" -gt $(( int * 2 )) ] && [ "$max" -le "$cap" ]; then
            echo "OK threshold ${max}s is > 2x StartInterval (${int}s) and <= ${cap} s"
          else
            echo "BAD threshold ${max}s is not in (2x StartInterval ${int}s, ${cap} s]"; rc=1
          fi ;;
      esac ;;
  esac
  if [ -n "$ownlog" ]; then
    # vazio (arquivo do heartbeat ausente) → BAD; falhou/ilegível (writer ausente, grep rc != 0) → BAD "unreadable"/"does not default", nunca OK
    if [ -z "$file" ] || [ "$(basename "$file")" != "$ownlog" ]; then
      echo "BAD heartbeat file ([$file]) is not the job's own log ([$ownlog]) — a run with no change writes nothing to the plist's .out, which would read as WEDGED"; rc=1
    elif [ -z "$writer" ] || [ ! -r "$writer" ]; then
      echo "BAD writer script unreadable or missing ([$writer]) — cannot prove it writes $ownlog"; rc=1
    elif grep -Fq "/.gc/logs/$ownlog}" "$writer" 2>/dev/null && grep -Fq 'jex_log "start pid=' "$writer" 2>/dev/null && grep -Fq 'jex_log "skipped-low-disk' "$writer" 2>/dev/null; then
      echo "OK heartbeat file $ownlog is the job's own log: the script defaults its log there and has both writers (start pid= on a run that exports, skipped-low-disk on a tick skipped for the disk)"
    else
      echo "BAD writer script does not default its log to .gc/logs/$ownlog or lacks the start pid= / skipped-low-disk writer — the heartbeat would stop advancing (WEDGE + kickstart -k on a healthy job)"; rc=1
    fi
  elif [ -n "$out" ] && [ "$(basename "$out")" = "$(basename "$file")" ]; then
    echo "OK plist StandardOutPath ($(basename "$out")) is the file the watchdog reads"
  else
    echo "BAD plist StandardOutPath ([$out]) != heartbeat file ([$file]) — the watchdog would read a file launchd never writes"; rc=1
  fi
  return $rc
}

# expect_reprova <name> <script> <plist> [<needle> [<label> [<cap-seconds>]]]: wiring must return != 0, and (when given) say <needle>.
# <cap-seconds> is only ever given together with <label> (it is the 6th argument, wiring's 4th); <own-log-basename> and <writer-script> (7th, 8th) only with both.
expect_reprova() {
  local name="$1" s="$2" p="$3" needle="${4:-}" o
  o="$(wiring "$s" "$p" ${5+"$5"} ${6+"$6"} ${7+"$7"} ${8+"$8"} 2>&1)"
  if [ $? -eq 0 ]; then nope "$name — passed (rc 0); a broken wiring must reprove"; return; fi
  if [ -n "$needle" ] && ! printf '%s\n' "$o" | grep -q "$needle"; then
    nope "$name — reproved, but not for the expected reason ($needle): $(printf '%s' "$o" | grep '^BAD' | head -2 | tr '\n' ' ')"; return
  fi
  ok "$name → rc != 0${needle:+ ($needle)}"
}

echo "== the real default + the real plist =="
if o="$(wiring "$DPW" "$PLIST" 2>&1)"; then ok "real default wiring proven"; else nope "real default wiring NOT proven"; fi
printf '%s\n' "$o" | sed 's/^/        | /'

echo "== injected failures: each must reprove =="
expect_reprova "plist missing" "$DPW" "$W/nonexistent-janitor.plist" "plist unreadable or missing"
expect_reprova "watchdog script missing" "$W/nonexistent-dpw.sh" "$PLIST" "watchdog script unreadable or missing"
cp "$PLIST" "$W/noperm.plist" && chmod 000 "$W/noperm.plist"
if [ -r "$W/noperm.plist" ]; then
  printf 'skip - plist still readable after chmod 000 (running as root?): permission case not exercised\n'
else
  expect_reprova "plist chmod 000" "$DPW" "$W/noperm.plist" "plist unreadable or missing"
fi
: > "$W/empty.plist"
expect_reprova "plist empty (read ok, key absent — another state)" "$DPW" "$W/empty.plist" "StartInterval not found"

grep -v "^$LBL|" "$DPW" > "$W/dpw-no-entry.sh"
expect_reprova "heartbeat entry removed" "$W/dpw-no-entry.sh" "$PLIST" "no heartbeat entry"
sed "/^$LBL|/s|child-priority-janitor\.out|some-other-file.out|" "$DPW" > "$W/dpw-wrong-file.sh"
expect_reprova "heartbeat file != plist StandardOutPath" "$W/dpw-wrong-file.sh" "$PLIST" "StandardOutPath"
sed "/^$LBL|/s/|900/|500/" "$DPW" > "$W/dpw-low.sh"
expect_reprova "threshold 500 s (< 2x StartInterval)" "$W/dpw-low.sh" "$PLIST" "threshold"
sed "/^$LBL|/s/|900/|3600/" "$DPW" > "$W/dpw-high.sh"
expect_reprova "threshold 3600 s (> 3000 s)" "$W/dpw-high.sh" "$PLIST" "threshold"
# Take the label out wherever it sits on the DPW_CRITICAL line (ga-2hd02v.1.17 appended another label after it: a mutation anchored
# on the end of the line matched nothing, the file stayed intact and the case failed as "passed (rc 0)").
sed '/^DPW_CRITICAL=/s/ com\.gascity\.child-priority-janitor\([ }]\)/\1/' "$DPW" > "$W/dpw-no-critical.sh"
expect_reprova "label removed from DPW_CRITICAL" "$W/dpw-no-critical.sh" "$PLIST" "NOT in the DPW_CRITICAL"

# ga-2hd02v.1.17: the occupancy watch. On the commit before the registration the DPW has neither its heartbeat entry nor its DPW_CRITICAL
# name, so the first case below is the one that reproves there; the rest prove, on the registered DPW, that each broken wiring reproves for
# its own reason (the needle of each case).
echo "== the occupancy watch: in the DPW default, its heartbeat is the file its plist writes =="
OCC_LBL="com.gascity.hetzner-occupancy-watch"
OCC_PLIST="${OCCUPANCY_PLIST_PATH:-$HERE/$OCC_LBL.plist}"
if o="$(wiring "$DPW" "$OCC_PLIST" "$OCC_LBL" 2>&1)"; then ok "occupancy watch: real default wiring proven"; else nope "occupancy watch: real default wiring NOT proven"; fi
printf '%s\n' "$o" | sed 's/^/        | /'
grep -v "^$OCC_LBL|" "$DPW" > "$W/occ-no-entry.sh"
expect_reprova "occupancy watch: heartbeat entry removed" "$W/occ-no-entry.sh" "$OCC_PLIST" "no heartbeat entry" "$OCC_LBL"
sed "/^$OCC_LBL|/s|hetzner-occupancy-watch\.out|hetzner-occupancy-watch.err|" "$DPW" > "$W/occ-err-file.sh"
expect_reprova "occupancy watch: heartbeat on the plist's .err, not its .out" "$W/occ-err-file.sh" "$OCC_PLIST" "StandardOutPath" "$OCC_LBL"
sed "/^$OCC_LBL|/s/|2700/|1000/" "$DPW" > "$W/occ-low.sh"
expect_reprova "occupancy watch: threshold 1000 s (< 2x StartInterval)" "$W/occ-low.sh" "$OCC_PLIST" "threshold" "$OCC_LBL"
sed "/^$OCC_LBL|/s/|2700/|3600/" "$DPW" > "$W/occ-high.sh"
expect_reprova "occupancy watch: threshold 3600 s (> 3000 s)" "$W/occ-high.sh" "$OCC_PLIST" "threshold" "$OCC_LBL"
sed '/^DPW_CRITICAL=/s/ com\.gascity\.hetzner-occupancy-watch\([ }]\)/\1/' "$DPW" > "$W/occ-no-critical.sh"
expect_reprova "occupancy watch: label removed from DPW_CRITICAL" "$W/occ-no-critical.sh" "$OCC_PLIST" "NOT in the DPW_CRITICAL" "$OCC_LBL"
expect_reprova "occupancy watch: label handed over empty" "$DPW" "$OCC_PLIST" "no label to prove" ""

# ga-ki02nmt: the two JSONL backup jobs that run from launchd instead of the order dispatcher. One function, run once per job:
#   jsonl_job_cases <label> <plist> <heartbeat-limit> <cap> <out-basename> <err-basename> [<own-log-basename> <writer-script> [<low-limit>]]
# <low-limit> (9th, default 1000) is the "threshold too low" mutation: it must sit BELOW 2x the plist's StartInterval or the mutation would still pass (ga-yaoer2f: node-ghost-release, interval 311, 2x = 622, so 1000 proves nothing; it uses 500).
# With the last two, the heartbeat is the job's OWN log (the exporter), not the plist's .out: the cases that lean on StandardOutPath are replaced by the ones that prove
# the watchdog names that log and the script really writes it.
# Each mutation below edits a COPY of the watchdog script (or of the plist) and the case must reprove FOR ITS OWN REASON (the needle). A sed that matches
# nothing leaves the copy intact, the wiring passes, and the case fails as "passed (rc 0)": a mutation that misses cannot pass silently.
jsonl_job_cases() {
  local lbl="$1" plist="$2" lim="$3" cap="$4" outb="$5" errb="$6" ownlog="${7-}" writer="${8-}" low="${9-1000}" tag="${1#com.gascity.}" lre o
  # a low-limit that is not a whole number is a bad call: the sed below would write garbage into the copy and every case would reprove for the wrong reason
  case "$low" in ''|*[!0-9]*) nope "$tag: low-limit is not a whole number ([$low])"; return ;; esac
  lre="$(printf '%s' "$lbl" | sed 's/\./\\./g')"
  if [ -n "$ownlog" ]; then echo "== $tag: in the DPW default, its heartbeat is the log its own script writes =="; else echo "== $tag: in the DPW default, its heartbeat is the file its plist writes =="; fi
  if o="$(wiring "$DPW" "$plist" "$lbl" "$cap" "$ownlog" "$writer" 2>&1)"; then ok "$tag: real default wiring proven"; else nope "$tag: real default wiring NOT proven"; fi
  printf '%s\n' "$o" | sed 's/^/        | /'
  grep -v "^$lbl|" "$DPW" > "$W/$tag-no-entry.sh"
  expect_reprova "$tag: heartbeat entry removed" "$W/$tag-no-entry.sh" "$plist" "no heartbeat entry" "$lbl" "$cap" "$ownlog" "$writer"
  sed "/^$lre|/s/|$lim\$/|$low/;/^$lre|/s/|$lim}\"\$/|$low}\"/" "$DPW" > "$W/$tag-low.sh"
  expect_reprova "$tag: threshold $low s (< 2x StartInterval)" "$W/$tag-low.sh" "$plist" "threshold" "$lbl" "$cap" "$ownlog" "$writer"
  sed "/^$lre|/s/|$lim\$/|$((cap + 600))/;/^$lre|/s/|$lim}\"\$/|$((cap + 600))}\"/" "$DPW" > "$W/$tag-high.sh"
  expect_reprova "$tag: threshold $((cap + 600)) s (> ${cap} s)" "$W/$tag-high.sh" "$plist" "threshold" "$lbl" "$cap" "$ownlog" "$writer"
  sed "/^DPW_CRITICAL=/s/ $lre\([ }]\)/\1/" "$DPW" > "$W/$tag-no-critical.sh"
  expect_reprova "$tag: label removed from DPW_CRITICAL" "$W/$tag-no-critical.sh" "$plist" "NOT in the DPW_CRITICAL" "$lbl" "$cap" "$ownlog" "$writer"
  expect_reprova "$tag: cap that is not a number" "$DPW" "$plist" "cap is not a whole number" "$lbl" "abc" "$ownlog" "$writer"
  expect_reprova "$tag: cap handed over empty" "$DPW" "$plist" "cap is not a whole number" "$lbl" "" "$ownlog" "$writer"
  expect_reprova "$tag: label handed over empty" "$DPW" "$plist" "no label to prove" "" "$cap" "$ownlog" "$writer"
  if [ -n "$ownlog" ]; then
    # the old, WRONG choice: the heartbeat on the plist's .out. A clean run with no change prints nothing there, so it would go stale on a healthy job and the watchdog
    # would kickstart -k it (killing an export in flight) on every sweep.
    sed "/^$lre|/s|$ownlog|$outb|" "$DPW" > "$W/$tag-out-file.sh"
    expect_reprova "$tag: heartbeat on the plist's $outb (silent on a no-change run), not the job's own $ownlog" "$W/$tag-out-file.sh" "$plist" "not the job's own log" "$lbl" "$cap" "$ownlog" "$writer"
    # the script stops writing that log (renamed default, or no start line on a run): the watchdog would read a file nobody advances
    sed "s|/.gc/logs/$ownlog}|/.gc/logs/some-other.log}|" "$writer" > "$W/$tag-writer-renamed.sh"
    expect_reprova "$tag: the script defaults its log to another file" "$DPW" "$plist" "does not default" "$lbl" "$cap" "$ownlog" "$W/$tag-writer-renamed.sh"
    sed 's|jex_log "start pid=|true "start pid=|' "$writer" > "$W/$tag-writer-nostart.sh"
    expect_reprova "$tag: the script stops logging a start line" "$DPW" "$plist" "does not default" "$lbl" "$cap" "$ownlog" "$W/$tag-writer-nostart.sh"
    sed 's|jex_log "skipped-low-disk|true "skipped-low-disk|' "$writer" > "$W/$tag-writer-noskip.sh"
    expect_reprova "$tag: the script stops logging the skipped-low-disk line (a tick skipped for the disk would leave the heartbeat still)" "$DPW" "$plist" "does not default" "$lbl" "$cap" "$ownlog" "$W/$tag-writer-noskip.sh"
    expect_reprova "$tag: writer script missing" "$DPW" "$plist" "writer script unreadable" "$lbl" "$cap" "$ownlog" "$W/nonexistent-writer.sh"
    expect_reprova "$tag: writer script handed over empty" "$DPW" "$plist" "writer script unreadable" "$lbl" "$cap" "$ownlog" ""
  else
    sed "/^$lre|/s|$outb|$errb|" "$DPW" > "$W/$tag-err-file.sh"
    expect_reprova "$tag: heartbeat on the plist's $errb, not its $outb" "$W/$tag-err-file.sh" "$plist" "StandardOutPath" "$lbl" "$cap"
    # the plist's StandardOutPath points somewhere else: the heartbeat file is then one launchd never writes (the watchdog reads "file absent" = no verdict, forever)
    # the <string> sits on the line after the key (janitor, offsite) OR on the key's own line (node-ghost-release, occupancy watch): rewrite both, or a mutation that misses leaves the plist intact and the case fails as "passed (rc 0)"
    sed "/<key>StandardOutPath<\\/key>/{s|$outb|some-other-file.out|;n;s|$outb|some-other-file.out|;}" "$plist" > "$W/$tag-other-out.plist"
    expect_reprova "$tag: plist StandardOutPath is another file" "$DPW" "$W/$tag-other-out.plist" "StandardOutPath" "$lbl" "$cap"
  fi
}
JX_LBL="com.gascity.jsonl-export"
JO_LBL="com.gascity.jsonl-hourly-offsite"
JX_PLIST="${JSONL_EXPORT_PLIST_PATH:-$HERE/$JX_LBL.plist}"
JO_PLIST="${JSONL_OFFSITE_PLIST_PATH:-$HERE/$JO_LBL.plist}"
JX_SCRIPT="${JSONL_EXPORT_SCRIPT_PATH:-$HERE/../packs/town-deltas/assets/scripts/jsonl-export.sh}"
# the exporter: 900 s cycle -> limit 2700 s (3 cycles, under the default 3000 s cap); its heartbeat is its OWN log (jsonl-export.log), written by jsonl-export.sh on a run that exports and on a tick skipped for the disk.
# the offsite: 1800 s cycle -> limit 5400 s, cap 6000 s; its heartbeat is the plist's .out (the script logs to stderr, merged into it).
jsonl_job_cases "$JX_LBL" "$JX_PLIST" 2700 3000 "jsonl-export-launchd.out" "jsonl-export-launchd.err" "jsonl-export.log" "$JX_SCRIPT"
jsonl_job_cases "$JO_LBL" "$JO_PLIST" 5400 6000 "jsonl-hourly-offsite-launchd.out" "jsonl-hourly-offsite-launchd.err"
# the offsite's .out is ALSO its StandardErrorPath (the script logs to stderr; a stdout-only file would never advance): a plist that sends stderr elsewhere
# keeps wiring() green (it reads StandardOutPath only), so this one is its own check, on the plist.
# vazio (chave ausente) → err vazio → reprova; falhou/ilegível (awk rc != 0) → mesma saída vazia → reprova, nunca passa em branco
jo_out="$(awk '/<key>StandardOutPath<\/key>/{ if ($0 !~ /<string>/) getline; gsub(/.*<string>|<\/string>.*/,""); print; exit }' "$JO_PLIST" 2>/dev/null)"
jo_err="$(awk '/<key>StandardErrorPath<\/key>/{ if ($0 !~ /<string>/) getline; gsub(/.*<string>|<\/string>.*/,""); print; exit }' "$JO_PLIST" 2>/dev/null)"
if [ -n "$jo_out" ] && [ "$jo_out" = "$jo_err" ]; then
  ok "jsonl-hourly-offsite: StandardErrorPath == StandardOutPath ($jo_out): the script's stderr log lines advance the heartbeat"
else
  nope "jsonl-hourly-offsite: StandardErrorPath [$jo_err] != StandardOutPath [$jo_out]: the heartbeat would never advance (the script logs to stderr)"
fi

# ga-yaoer2f: node-ghost-release. The job runs on launchd with no entry here. Loaded, so PRESENCE-DRIFT stays quiet (it fires only for a plist that is NOT loaded: it did, 19:38-20:17Z, before the
# install); but with no entry nothing reloads the job if it goes absent and nothing kickstarts it if it wedges. 311 s cycle (off the 300 s step) -> limit 900 s (> 2x 311 = 622,
# under the 3000 s cap); its heartbeat is the plist's .out. The "threshold too low" mutation uses 500: 1000 would still pass above 2x 311 and prove nothing.
NG_LBL="com.gascity.node-ghost-release"
NG_PLIST="${NODE_GHOST_PLIST_PATH:-$HERE/$NG_LBL.plist}"
NG_SCRIPT="${NODE_GHOST_SCRIPT_PATH:-$HERE/node-ghost-release.py}"
jsonl_job_cases "$NG_LBL" "$NG_PLIST" 900 3000 "node-ghost-release.out" "node-ghost-release.err" "" "" 500

# The heartbeat is the .out, so the script must log a line on EVERY run, kill-switch included: `_log("start ...` has to come BEFORE the kill-switch test in main(), or a deliberately
# disabled job would stop advancing its .out and the watchdog would read it as WEDGED (kickstart -k + alert on a job somebody switched off on purpose).
# prints "OK ..."/"BAD ..."; rc 1 on BAD. unreadable → BAD; read ok but a marker absent → BAD "not found" (another state); both present → compared. Never OK on a blank.
ng_start_first() {
  local s="$1" a b
  if [ ! -r "$s" ]; then echo "BAD node-ghost-release.py unreadable or missing ($s)"; return 1; fi
  # vazio (sem a linha) → a/b vazios → BAD "not found"; falhou (grep rc != 0) → mesma saída vazia → BAD, nunca OK
  a="$(grep -n '_log("start enabled=' "$s" 2>/dev/null | head -1 | cut -d: -f1)"
  b="$(grep -n 'if not ENABLED or os.path.exists(OFF_PATH)' "$s" 2>/dev/null | head -1 | cut -d: -f1)"
  if [ -z "$a" ] || [ -z "$b" ]; then echo "BAD start-log line or kill-switch test not found (start=[$a] kill=[$b])"; return 1; fi
  if [ "$a" -lt "$b" ]; then echo "OK the script logs start (line $a) before the kill-switch test (line $b): the .out advances on every run"; return 0; fi
  echo "BAD the start log (line $a) comes AFTER the kill-switch test (line $b): a switched-off job would stop its heartbeat"; return 1
}
if o="$(ng_start_first "$NG_SCRIPT" 2>&1)"; then ok "node-ghost-release: the script logs start before the kill-switch"; else nope "node-ghost-release: start-before-kill-switch NOT proven"; fi
printf '%s\n' "$o" | sed 's/^/        | /'
ng_expect_reprova() {  # <name> <script> <needle>
  local o2; o2="$(ng_start_first "$2" 2>&1)"
  if [ $? -eq 0 ]; then nope "$1 — passed (rc 0); a broken script must reprove"; return; fi
  if ! printf '%s\n' "$o2" | grep -q "$3"; then nope "$1 — reproved, but not for the expected reason ($3): $o2"; return; fi
  ok "$1 → rc != 0 ($3)"
}
ng_expect_reprova "node-ghost-release: script missing" "$W/nonexistent-ng.py" "unreadable or missing"
sed '/_log("start enabled=/d' "$NG_SCRIPT" > "$W/ng-no-start.py"
ng_expect_reprova "node-ghost-release: start log removed" "$W/ng-no-start.py" "not found"
# awk, not `sed i\`: the one-line form is GNU-only and BSD sed (the mini) wants a newline after the backslash
awk '/_log\("start enabled=/{print "    if not ENABLED or os.path.exists(OFF_PATH): return 0"} {print}' "$NG_SCRIPT" > "$W/ng-kill-first.py"
ng_expect_reprova "node-ghost-release: kill-switch test moved above the start log" "$W/ng-kill-first.py" "AFTER the kill-switch"

# ga-77f9q9h: ask-athos-relay (ga-ij162cl). The job runs on launchd with no entry here: loaded, so PRESENCE-DRIFT stays quiet, but with no entry nothing reloads it if it goes absent and nothing
# kickstarts it if launchd stops spawning it, and the relay going silent is exactly the failure it exists to prevent (a worker's question to the Athos that nobody forwards). 180 s cycle -> limit 540 s
# (3 cycles; > 2x 180 = 360, under the 3000 s cap); its heartbeat is the plist's .out. The "threshold too low" mutation uses 300: it must sit BELOW 2x StartInterval (360), and the default 1000 is above it,
# so it would still be accepted and prove nothing.
AR_LBL="com.gascity.ask-athos-relay"
AR_PLIST="${ASK_ATHOS_RELAY_PLIST_PATH:-$HERE/$AR_LBL.plist}"
AR_SCRIPT="${ASK_ATHOS_RELAY_SCRIPT_PATH:-$HERE/ask-athos-relay.py}"
jsonl_job_cases "$AR_LBL" "$AR_PLIST" 540 3000 "ask-athos-relay.out" "ask-athos-relay.err" "" "" 300

# The heartbeat is the .out, so main() must print a line on EVERY tick before anything can return: `log("start ...` BEFORE the kill-switch test (a deliberately switched-off relay would otherwise stop
# advancing its .out and read as WEDGED: kickstart -k + alert on a job somebody turned off on purpose) AND before the flock (a tick that finds the lock held, i.e. a slow round in flight, would
# otherwise be silent and a legitimately slow round, up to ~15 min of peeks, would age the .out past 540 s and be killed by the watchdog).
# prints "OK ..."/"BAD ..."; rc 1 on BAD. unreadable → BAD; read ok but a marker absent → BAD "not found" (another state); all present → compared. Never OK on a blank.
ar_start_first() {
  local s="$1" a b c
  if [ ! -r "$s" ]; then echo "BAD ask-athos-relay.py unreadable or missing ($s)"; return 1; fi
  # vazio (sem a linha) → a/b/c vazios → BAD "not found"; falhou (grep rc != 0) → mesma saída vazia → BAD, nunca OK
  a="$(grep -n 'log("start dry_run=' "$s" 2>/dev/null | head -1 | cut -d: -f1)"
  b="$(grep -n 'os\.path\.exists(cfg\.off_path)' "$s" 2>/dev/null | head -1 | cut -d: -f1)"
  c="$(grep -n 'fcntl\.flock(' "$s" 2>/dev/null | head -1 | cut -d: -f1)"
  if [ -z "$a" ] || [ -z "$b" ] || [ -z "$c" ]; then echo "BAD start-log line, kill-switch test or flock not found (start=[$a] kill=[$b] flock=[$c])"; return 1; fi
  if [ "$a" -ge "$b" ]; then echo "BAD the start log (line $a) comes AFTER the kill-switch test (line $b): a switched-off relay would stop its heartbeat"; return 1; fi
  if [ "$a" -ge "$c" ]; then echo "BAD the start log (line $a) comes AFTER the lock (line $c): a tick that finds the lock held would be silent and a slow round would age the .out"; return 1; fi
  echo "OK the script logs start (line $a) before the kill-switch test (line $b) and the lock (line $c): the .out advances on every tick"
}
if o="$(ar_start_first "$AR_SCRIPT" 2>&1)"; then ok "ask-athos-relay: the script logs start before the kill-switch and the lock"; else nope "ask-athos-relay: start-before-kill-switch-and-lock NOT proven"; fi
printf '%s\n' "$o" | sed 's/^/        | /'
ar_expect_reprova() {  # <name> <script> <needle>
  local o2; o2="$(ar_start_first "$2" 2>&1)"
  if [ $? -eq 0 ]; then nope "$1 — passed (rc 0); a broken script must reprove"; return; fi
  if ! printf '%s\n' "$o2" | grep -q "$3"; then nope "$1 — reproved, but not for the expected reason ($3): $o2"; return; fi
  ok "$1 → rc != 0 ($3)"
}
ar_expect_reprova "ask-athos-relay: script missing" "$W/nonexistent-ar.py" "unreadable or missing"
sed '/log("start dry_run=/d' "$AR_SCRIPT" > "$W/ar-no-start.py"
ar_expect_reprova "ask-athos-relay: start log removed" "$W/ar-no-start.py" "not found"
awk '/log\("start dry_run=/{print "    if os.path.exists(cfg.off_path): return 0"} {print}' "$AR_SCRIPT" > "$W/ar-kill-first.py"
ar_expect_reprova "ask-athos-relay: kill-switch test moved above the start log" "$W/ar-kill-first.py" "AFTER the kill-switch"
# a flock above the start log, the kill-switch test left below it: only the lock ordering is wrong, so only that needle may fire
awk '/log\("start dry_run=/{print "    fcntl.flock(None, 0)"} {print}' "$AR_SCRIPT" > "$W/ar-lock-first.py"
ar_expect_reprova "ask-athos-relay: flock moved above the start log" "$W/ar-lock-first.py" "AFTER the lock"

# ga-xows6b7: display-watch (ga-8esv8zx.1), the monitor-drop watch of the mini 64. It was merged on 02/12 and only loaded in launchd around 04/12, with no DPW entry: nothing said it was dormant, and if it
# dies nothing says that either. Its heartbeat is NOT the plist's .out (empty: only .err is set) and NOT its event log (.gc/logs/display-watch.log grows only when a monitor is lost/returns or a freeze report shows
# up, so an old log is the NORMAL state of a healthy job). It is the STATE file .gc/display-watch/displays, which display-watch.sh rewrites (tmp + mv, new mtime) on EVERY run that read ioreg, changed or not.
# `wiring` models the .out and the exporter's log, not this, hence a dedicated function. Besides the string half (entry, DPW_CRITICAL, limit > 2x StartInterval) it RUNS the real script against a fake ioreg
# and requires (a) the state file the watchdog reads to be written, (b) its mtime to advance on an UNCHANGED reading, (c) NOT to advance when ioreg fails (a watch that cannot see must read stale, not alive).
# prints "OK ..."/"BAD ..."; rc 1 on BAD. unreadable → BAD; read ok but absent → BAD "not found"; present → compared. Never OK on a blank.
dw_wiring() {
  local s="$1" p="$2" dws="$3" lbl="com.gascity.display-watch" rc=0 line="" file="" max="" int="" lre="" hb="" sdtail="" pname="" t="" sd="" ref="" adv=0
  if [ ! -r "$s" ]; then echo "BAD watchdog script unreadable or missing ($s)"; return 1; fi
  if [ ! -r "$p" ]; then echo "BAD plist unreadable or missing ($p)"; return 1; fi
  if [ ! -r "$dws" ]; then echo "BAD display-watch.sh unreadable or missing ($dws)"; return 1; fi
  # vazio (sem a linha) → line vazia → BAD "no heartbeat entry"; falhou (grep rc != 0) → mesma saída vazia → BAD, nunca OK
  line="$(grep -E "^$lbl[|][^|]+[|][0-9]+" "$s" 2>/dev/null | head -1)"
  file="$(printf '%s' "$line" | awk -F'|' '{print $2}')"
  max="$(printf '%s' "$line" | awk -F'|' '{print $3}' | tr -cd '0-9')"
  hb="${file##*/}"
  if [ -n "$line" ]; then echo "OK heartbeat entry present ($line)"; else echo "BAD no heartbeat entry for $lbl in $s"; rc=1; fi
  lre="$(printf '%s' "$lbl" | sed 's/\./\\./g')"
  if grep -Eq "^DPW_CRITICAL=\"\\\$\{DPW_CRITICAL:-([^}]* )?${lre}[ }]" "$s" 2>/dev/null; then
    echo "OK $lbl is in the DPW_CRITICAL default (the heartbeat entry is reachable)"
  else
    echo "BAD $lbl is NOT in the DPW_CRITICAL default (a heartbeat entry for it would be dead config)"; rc=1
  fi
  # vazio → int vazio → BAD "not found"; falhou (awk rc != 0) → mesma saída vazia → BAD, nunca OK
  # StartInterval: o <integer> vem na linha da chave ou na seguinte (o plist do display-watch é indentado com tabs: chave e valor em linhas separadas)
  int="$(awk '/<key>StartInterval<\/key>/{ if ($0 !~ /<integer>/) getline; gsub(/.*<integer>|<\/integer>.*/,""); print; exit }' "$p" 2>/dev/null)"
  case "$int" in
    ''|*[!0-9]*) echo "BAD StartInterval not found in $p ([$int]) — cannot prove the threshold"; rc=1 ;;
    *)
      case "$max" in
        ''|*[!0-9]*) echo "BAD heartbeat threshold is not a number ([$max])"; rc=1 ;;
        *)
          if [ "$max" -gt $(( int * 2 )) ] && [ "$max" -le 3000 ]; then
            echo "OK threshold ${max}s is > 2x StartInterval (${int}s) and <= 3000 s"
          else
            echo "BAD threshold ${max}s is not in (2x StartInterval ${int}s, 3000 s]"; rc=1
          fi ;;
      esac ;;
  esac
  # static: the state dir and file name display-watch.sh DEFAULTS to must be where the heartbeat entry points. vazio (linha não achada) → BAD; falhou (sed rc != 0) → vazio → BAD, nunca OK
  sdtail="$(sed -n 's|^STATE_DIR="${DISPLAY_WATCH_STATE_DIR:-$CITY\(/[^}]*\)}"$|\1|p' "$dws" 2>/dev/null | head -1)"
  pname="$(sed -n 's|^[[:space:]]*PREV_F="$STATE_DIR/\([^"]*\)"$|\1|p' "$dws" 2>/dev/null | head -1)"
  if [ -z "$sdtail" ] || [ -z "$pname" ]; then
    echo "BAD display-watch.sh state dir / state file default not found (dir=[$sdtail] file=[$pname]) — cannot prove which file it rewrites"; rc=1
  elif [ -n "$file" ] && [ "$file" != "${file%"$sdtail/$pname"}" ]; then
    echo "OK heartbeat file ($sdtail/$pname) is the state file display-watch.sh defaults to and rewrites each run (not the event log)"
  else
    echo "BAD heartbeat file ([$file]) is not the state file display-watch.sh rewrites ($sdtail/$pname) — the event log .gc/logs/display-watch.log only grows on an event, so a healthy job would read as WEDGED"; rc=1
  fi
  # behavioural: RUN the script against a fake ioreg. Needs the heartbeat name (the entry may be gone: BAD already said so).
  if [ -z "$hb" ]; then echo "BAD no heartbeat file name to look for after a run"; return 1; fi
  t="$(mktemp -d "$W/dw-run.XXXXXX")" || { echo "BAD no scratch dir for the run"; return 1; }
  sd="$t/state"; mkdir -p "$t/diag/Retired" "$sd"
  ref="$t/ref"; touch -t 202601020000 "$ref"
  printf '%s' '"ProductName"="DELL U3818DW"' > "$t/ioreg.out"
  _dwrun() { DISPLAY_WATCH_STATE_DIR="$sd" DISPLAY_WATCH_LOG="$t/w.log" DIAG_DIR="$t/diag" IOREG_CMD="$1" DISPLAY_WATCH_NOW=t bash "$dws" >/dev/null 2>&1; }
  _dwrun "cat '$t/ioreg.out'"
  if [ ! -f "$sd/$hb" ]; then
    echo "BAD a run of display-watch.sh did not write $hb in its state dir — the watchdog would read a file the script never touches"; rc=1
  else
    # vazio (find sem saída) → "não avançou"; falhou (find rc != 0) → também vazio: por isso o teste do "avançou" vem primeiro e só ele libera o do "não avançou" (find que não funciona não prova nada)
    touch -t 202601010000 "$sd/$hb"; _dwrun "cat '$t/ioreg.out'"
    if [ -n "$(find "$sd/$hb" -newer "$ref" 2>/dev/null)" ]; then
      adv=1; echo "OK $hb mtime advances on a run whose reading did NOT change (the heartbeat moves every good run, not only on an event)"
    else
      echo "BAD $hb mtime did not advance on an UNCHANGED reading — a healthy watch would read as WEDGED (kickstart -k every sweep)"; rc=1
    fi
    if [ "$adv" = "1" ]; then
      touch -t 202601010000 "$sd/$hb"; _dwrun "false"
      if [ -z "$(find "$sd/$hb" -newer "$ref" 2>/dev/null)" ]; then
        echo "OK $hb mtime does NOT advance when ioreg fails (a watch that cannot see reads stale: the alarm is wanted)"
      else
        echo "BAD $hb mtime advanced on a FAILED ioreg read — a watch that cannot see would still look alive"; rc=1
      fi
    fi
  fi
  return $rc
}
echo "== display-watch: in the DPW default, its heartbeat is the state file the script rewrites every run =="
DW_LBL="com.gascity.display-watch"
DW_PLIST="${DISPLAY_WATCH_PLIST_PATH:-$HERE/$DW_LBL.plist}"
DW_SCRIPT="${DISPLAY_WATCH_SCRIPT_PATH:-$HERE/display-watch.sh}"
if o="$(dw_wiring "$DPW" "$DW_PLIST" "$DW_SCRIPT" 2>&1)"; then ok "display-watch: real default wiring proven"; else nope "display-watch: real default wiring NOT proven"; fi
printf '%s\n' "$o" | sed 's/^/        | /'
dw_expect_reprova() {  # <name> <watchdog-script> <plist> <display-watch.sh> <needle>
  local o2
  o2="$(dw_wiring "$2" "$3" "$4" 2>&1)"
  if [ $? -eq 0 ]; then nope "$1 — passed (rc 0); a broken wiring must reprove"; return; fi
  if ! printf '%s\n' "$o2" | grep -q "$5"; then nope "$1 — reproved, but not for the expected reason ($5): $(printf '%s' "$o2" | grep '^BAD' | head -2 | tr '\n' ' ')"; return; fi
  ok "$1 → rc != 0 ($5)"
}
# Each mutation edits a COPY and must reprove FOR ITS OWN REASON (the needle). A sed/awk that matches nothing leaves the copy intact, the wiring passes, and the case fails as "passed (rc 0)".
dw_expect_reprova "display-watch: plist missing" "$DPW" "$W/nonexistent-dw.plist" "$DW_SCRIPT" "plist unreadable or missing"
dw_expect_reprova "display-watch: watchdog script missing" "$W/nonexistent-dw-dpw.sh" "$DW_PLIST" "$DW_SCRIPT" "watchdog script unreadable or missing"
dw_expect_reprova "display-watch: display-watch.sh missing" "$DPW" "$DW_PLIST" "$W/nonexistent-dw.sh" "display-watch.sh unreadable or missing"
: > "$W/dw-empty.plist"
dw_expect_reprova "display-watch: plist empty (read ok, key absent)" "$DPW" "$W/dw-empty.plist" "$DW_SCRIPT" "StartInterval not found"
grep -v "^$DW_LBL|" "$DPW" > "$W/dw-no-entry.sh"
dw_expect_reprova "display-watch: heartbeat entry removed" "$W/dw-no-entry.sh" "$DW_PLIST" "$DW_SCRIPT" "no heartbeat entry"
sed "/^$DW_LBL|/s#/\.gc/display-watch/displays#/.gc/logs/display-watch.log#" "$DPW" > "$W/dw-log-file.sh"
dw_expect_reprova "display-watch: heartbeat on the event log (.log), not the state file" "$W/dw-log-file.sh" "$DW_PLIST" "$DW_SCRIPT" "not the state file"
sed "/^$DW_LBL|/s/|360/|200/" "$DPW" > "$W/dw-low.sh"
dw_expect_reprova "display-watch: threshold 200 s (< 2x StartInterval 120)" "$W/dw-low.sh" "$DW_PLIST" "$DW_SCRIPT" "threshold"
sed "/^$DW_LBL|/s/|360/|3600/" "$DPW" > "$W/dw-high.sh"
dw_expect_reprova "display-watch: threshold 3600 s (> 3000 s)" "$W/dw-high.sh" "$DW_PLIST" "$DW_SCRIPT" "threshold"
sed '/^DPW_CRITICAL=/s/ com\.gascity\.display-watch\([ }]\)/\1/' "$DPW" > "$W/dw-no-critical.sh"
dw_expect_reprova "display-watch: label removed from DPW_CRITICAL" "$W/dw-no-critical.sh" "$DW_PLIST" "$DW_SCRIPT" "NOT in the DPW_CRITICAL"
# mutations of display-watch.sh itself: the heartbeat has to be what the script really does
sed 's|^\([[:space:]]*PREV_F="$STATE_DIR/displays\)"$|\1.cur"|' "$DW_SCRIPT" > "$W/dw-other-name.sh"
dw_expect_reprova "display-watch: script writes its state to another file name" "$DPW" "$DW_PLIST" "$W/dw-other-name.sh" "did not write"
# only the SECOND put (the one that runs when the stored state was readable and non-empty) is turned into "write on change only": an unchanged monitor would no longer touch the file
awk '/put "\$PREV_F" "\$CUR"/ {n++; if (n==2) sub(/put /, "[ \"$PREV\" != \"$CUR\" ] \\&\\& put ")} {print}' "$DW_SCRIPT" > "$W/dw-write-on-change.sh"
dw_expect_reprova "display-watch: script writes the state only on a change" "$DPW" "$DW_PLIST" "$W/dw-write-on-change.sh" "UNCHANGED reading"
sed 's|log "monitores: nao-sei (ioreg saiu $RC)"|& ; touch "$STATE_DIR/displays"|' "$DW_SCRIPT" > "$W/dw-touch-on-fail.sh"
dw_expect_reprova "display-watch: a failed ioreg read still touches the state" "$DPW" "$DW_PLIST" "$W/dw-touch-on-fail.sh" "FAILED ioreg read"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
