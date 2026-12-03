#!/usr/bin/env bash
# crew-stop-gate-activate.sh (ga-gjako09) -- idempotently registers crew-stop-gate.py as a Claude Code Stop hook in the
# per-rig crew / witness / refinery settings.json files and in the city-root override (the Mayor's), composing with whatever
# hooks are already there, and seeds the rollout list. Same shape and reasons as home-scan-guard-activate.sh (read its header for the
# long version): per-rig .claude/ dirs are gitignored, so a live settings.json can never itself be a commit; this git-tracked,
# re-runnable script is the substitute. MERGED != LIVE: `--check` proves the hook is in the settings each crew reads, and a session
# only picks up a changed hook set when it (re)starts. Agents never edit ~/.claude/settings.json; this script is the sanctioned way.
#
# WHAT IT WRITES: ONE dedicated entry under hooks.Stop (a Stop entry has no matcher, so it is keyed by "no matcher" in the engine
# merge, internal/overlay/merge.go hookEntryKey):
#     {"hooks":[{"type":"command","command":<see HOOK_CMD>,"timeout":45}]}
#   The hook is registered for EVERY crew, but acts only on the aliases listed in the SESSIONS file (.gc/crew-stop-gate.sessions,
#   seeded here with `oracle-wa` -- the 24 h pilot). Widening the rollout is an edit of that file, not a new activation; the off-switch
#   is the file .gc/crew-stop-gate.off. Pool workers and gate reviewers are never blocked, listed or not (the hook skips them).
#   The command is fail-open three times over: it exits 0 when the hook script is gone or the SESSIONS file is absent/empty (a
#   checkout that moved must not turn every Stop of every crew into a hook error); it exits 0 for ephemeral (pool) sessions before
#   starting python; and it lets through ONLY python's own stdout when python exited 0 -- a crash (non-zero rc, python missing, a
#   half-written file) exits 0 too, leaving a `nao-sei:wrapper` line in the gate log, so it is fail-open but counted.
#   The script path is the MAIN checkout, never a worktree (a hook that points into a worktree dies when it is cleaned up).
#
# MERGE SEMANTICS: any hook whose command contains the marker "crew-stop-gate" is OURS. The FIRST Stop entry without a matcher is the
# dedicated one and is converged IN PLACE: ours there is replaced by the current command where it sat (appended when there was none),
# extra copies of ours are dropped, and every hook that is NOT ours stays where it was. Every other entry loses only its hooks of ours
# (dropped only if that left it empty). Nothing that is not ours is ever modified, replaced or reordered.
#
# THREE STATES, not two: "registered" is not "effective". INERT = registered but the hook script does not exist yet (running this
# before the branch merged is harmless; --check exits 1 on INERT so the gap is never reported as GUARDED).
#
# USAGE: crew-stop-gate-activate.sh [--check] [path-to-settings.json ...]
#   no paths : every crew / witness / refinery settings.json under ${CREW_STOP_GATE_RIGS_ROOT:-/Users/athos/gt}, PLUS the city-root
#              ${CREW_STOP_GATE_CITY_SETTINGS:-<rigs root>/.gascity-gastown-hq/.claude/settings.json} -- the override input the engine merges
#              into every derived .gc/settings.json on each reconcile tick (the Mayor and every session outside the four globs read it).
#              NOT the derived .gc/settings.json (that is OUTPUT; edits there are discarded on the next tick -- see home-scan-guard-activate.sh).
#   --check  : write nothing (the SESSIONS file is not seeded either); print GUARDED / INERT / NOT-GUARDED per target; exit 1 if any
#              is not GUARDED
#   Idempotent. A target that cannot be processed (missing, unparseable) never stops the others; exit 1 if any failed.
#   An ABSENT city-root file is not skipped quietly: it is said on stderr (the Mayor would be left without the hook) and the exit is 1.
set -uo pipefail

RIGS_ROOT="${CREW_STOP_GATE_RIGS_ROOT:-/Users/athos/gt}"
CITY_ROOT="$RIGS_ROOT/.gascity-gastown-hq"
CITY_SETTINGS="${CREW_STOP_GATE_CITY_SETTINGS:-$CITY_ROOT/.claude/settings.json}"
HOOK_PATH="${CREW_STOP_GATE_SCRIPT:-$CITY_ROOT/scripts/crew-stop-gate.py}"
SESSIONS_FILE="${CREW_STOP_GATE_SESSIONS:-$CITY_ROOT/.gc/crew-stop-gate.sessions}"
LOG_FILE="${CREW_STOP_GATE_LOG:-$CITY_ROOT/.gc/logs/crew-stop-gate.log}"
MARKER="crew-stop-gate"
TIMEOUT_S=45   # the hook reads tmux (10 s cap) then the bd stores in parallel (20 s cap): ~30 s worst case, under the 45
for v in HOOK_PATH SESSIONS_FILE LOG_FILE; do
  case "${!v}" in
    /*) ;;
    *) echo "FATAL: $v must be absolute, got '${!v}'" >&2; exit 1 ;;
  esac
  case "${!v}" in
    *"'"*) echo "FATAL: $v may not contain a single quote (it is embedded in single quotes): ${!v}" >&2; exit 1 ;;
  esac
done

# POSIX only (Claude Code may run it under sh, bash or zsh); the selftest runs the generated command under all three.
# `: crew-stop-gate;` is a no-op that carries the MARKER inside the command itself.
HOOK_TAIL='[ -f "$P" ] && [ -s "$F" ] || exit 0; [ "${GC_SESSION_ORIGIN:-}" = ephemeral ] && exit 0; o=$(python3 "$P" 2>/dev/null); r=$?; if [ "$r" -eq 0 ]; then [ -n "$o" ] && printf "%s" "$o"; exit 0; fi; mkdir -p "${L%/*}" 2>/dev/null; printf "[%s] [crew-stop-gate] alias=%s decisao=liberou motivo=nao-sei:wrapper rc=%s\n" "$(date -u +%Y-%m-%d\ %H:%M:%S)Z" "${GC_ALIAS:-?}" "$r" >> "$L" 2>/dev/null; exit 0'
HOOK_CMD=": ${MARKER}; P='${HOOK_PATH}'; F='${SESSIONS_FILE}'; L='${LOG_FILE}'; ${HOOK_TAIL}"

CHECK=0
CITY_ABSENT=0
TARGETS=()
for a in "$@"; do
  case "$a" in
    --check) CHECK=1 ;;
    -h|--help) sed -n '2,/^set -uo pipefail$/{/^set -uo pipefail$/!p;}' "$0"; exit 0 ;;
    *) TARGETS+=("$a") ;;
  esac
done

if [ "${#TARGETS[@]}" -eq 0 ]; then
  shopt -s nullglob
  for f in "$RIGS_ROOT"/*/crew/.claude/settings.json \
           "$RIGS_ROOT"/*/crew/*/.claude/settings.json \
           "$RIGS_ROOT"/*/witness/.claude/settings.json \
           "$RIGS_ROOT"/*/refinery/.claude/settings.json; do
    TARGETS+=("$f")
  done
  shopt -u nullglob
  # vazio → the city-root file is absent: the Mayor (and every session outside the four globs) is NOT covered, so that is said out loud
  # and exits 1 (it never reads as GUARDED, and never as "nothing to do"); lido → it is one more target, processed like the others.
  if [ -f "$CITY_SETTINGS" ]; then
    TARGETS+=("$CITY_SETTINGS")
  else
    echo "NOT-GUARDED: $CITY_SETTINGS (file absent -- the Mayor and the sessions outside the crew/witness/refinery globs are not covered)" >&2
    CITY_ABSENT=1
  fi
fi
if [ "${#TARGETS[@]}" -eq 0 ]; then
  echo "FATAL: no settings.json targets found under $RIGS_ROOT" >&2
  exit 1
fi

command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 1; }

# The desired state, as ONE jq definition shared by activation and --check so they cannot drift.
JQ_APPLY='
  def ours: ((.command // "") | contains($marker));
  def nomatcher: ((.matcher // "") == "");
  (.hooks //= {}) | (.hooks.Stop //= []) |
  ({type: "command", command: $cmd, timeout: $timeout}) as $hook |
  ([.hooks.Stop | to_entries[] | select(.value | nomatcher) | .key][0]) as $first |
  .hooks.Stop |= [to_entries[]
      | .key as $i | .value as $e
      | if $i == $first then
          ((($e.hooks // []) | map(ours)) | index(true)) as $pos
          | (if $pos == null then (($e.hooks // []) + [$hook])
             else ($e.hooks | to_entries
                   | map(select((.value | ours | not) or (.key == $pos)))
                   | map(if (.value | ours) then $hook else .value end))
             end) as $hs
          | ($e | .hooks = $hs)
        else
          ((($e.hooks // []) | map(select(ours))) | length) as $n
          | if $n == 0 then $e
            else (($e.hooks | map(select(ours | not))) as $keep
                  | if ($keep | length) == 0 then empty else ($e | .hooks = $keep) end)
            end
        end] |
  (if $first == null then (.hooks.Stop += [{hooks: [$hook]}]) else . end)'

hook_present() { [ -f "$HOOK_PATH" ]; }
INERT_NOTE="hook registered, but $HOOK_PATH does not exist -- the hook is a no-op until it does"

# Seed the rollout list (the pilot): only when absent, never overwrite what the Mayor edited, never under --check.
if [ "$CHECK" -eq 0 ] && [ ! -e "$SESSIONS_FILE" ]; then
  if mkdir -p "${SESSIONS_FILE%/*}" 2>/dev/null && printf '%s\n' \
      '# crew-stop-gate rollout list (ga-gjako09): one alias per line, # comments. Absent or empty = the hook does nothing.' \
      '# Pilot: oracle-wa for 24 h; then the other crews and the Mayor (alias "mayor" covers gastown__mayor / gastown.mayor).' \
      '# Off-switch: touch .gc/crew-stop-gate.off' \
      'oracle-wa' > "$SESSIONS_FILE" 2>/dev/null; then
    echo "Seeded rollout list $SESSIONS_FILE (oracle-wa)"
  else
    echo "WARN: could not seed $SESSIONS_FILE -- the hook stays inert until it exists" >&2
  fi
fi

STATUS=0
[ "$CITY_ABSENT" -eq 1 ] && STATUS=1   # the absent city-root file (said above) is a target that is not guarded
for SETTINGS in "${TARGETS[@]}"; do
  if [ ! -f "$SETTINGS" ]; then
    echo "FATAL: settings.json not found at $SETTINGS" >&2
    STATUS=1
    continue
  fi
  TMP="$(mktemp "${TMPDIR:-/tmp}/csg-activate.XXXXXX")" || { STATUS=1; continue; }

  if ! jq --arg cmd "$HOOK_CMD" --arg marker "$MARKER" --argjson timeout "$TIMEOUT_S" "$JQ_APPLY" "$SETTINGS" > "$TMP" 2>/dev/null; then
    echo "FATAL: jq failed processing $SETTINGS (invalid/unparseable JSON, or not an object) -- skipped, other targets unaffected" >&2
    rm -f "$TMP"
    STATUS=1
    continue
  fi
  if ! jq -e 'type == "object"' "$TMP" >/dev/null 2>&1; then
    echo "FATAL: jq produced invalid JSON for $SETTINGS -- skipped, not overwriting" >&2
    rm -f "$TMP"
    STATUS=1
    continue
  fi

  # "already registered" is decided on the SEMANTIC state (jq -S), not on bytes
  if [ "$(jq -S . "$SETTINGS" 2>/dev/null)" = "$(jq -S . "$TMP")" ]; then
    if hook_present; then
      echo "GUARDED: $SETTINGS"
    else
      echo "INERT: $SETTINGS ($INERT_NOTE)"
      [ "$CHECK" -eq 1 ] && STATUS=1
    fi
    rm -f "$TMP"
    continue
  fi

  if [ "$CHECK" -eq 1 ]; then
    echo "NOT-GUARDED: $SETTINGS"
    rm -f "$TMP"
    STATUS=1
    continue
  fi

  # Backup FIRST; a failed backup means "cannot proceed" (a destructive write on "don't know" is never ok).
  BAK="${SETTINGS}.bak.$(date +%s)"
  if ! cp -p "$SETTINGS" "$BAK" 2>/dev/null; then
    echo "FATAL: could not back up $SETTINGS -- NOT modified" >&2
    rm -f "$TMP"
    STATUS=1
    continue
  fi
  NEW="${SETTINGS}.new.$$"
  if cp -p "$SETTINGS" "$NEW" 2>/dev/null && cat "$TMP" > "$NEW" 2>/dev/null && mv "$NEW" "$SETTINGS"; then
    if hook_present; then echo "Registered crew-stop-gate Stop hook in $SETTINGS"
    else echo "Registered crew-stop-gate Stop hook in $SETTINGS -- INERT: $HOOK_PATH does not exist yet, the hook is a no-op until it does"; fi
  else
    echo "FATAL: could not write $SETTINGS (original left as it was; backup at $BAK)" >&2
    rm -f "$NEW"
    STATUS=1
  fi
  rm -f "$TMP"
done

exit "$STATUS"
