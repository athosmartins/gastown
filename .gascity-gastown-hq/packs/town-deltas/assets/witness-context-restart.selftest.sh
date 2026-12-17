#!/usr/bin/env bash
# witness-context-restart.selftest.sh — ga-evyp9le.1: the witness asks witness-context-check.py, once per cycle and AFTER the burn, whether to restart.
#
# ## Contents
#   - What it guards (checks A-F, mutants M1-M4)
#
# ## What it guards
# The old restart rule ("RSS > 1500 MB or context feels heavy": `ps -o rss= -p $$` is the Bash tool's own shell) never fired. Now `next-iteration` sub-step 5 runs
# packs/town-deltas/assets/scripts/witness-context-check.py and `gc runtime request-restart` is reached ONLY on its exit 10. The formula has no exec script: an agent
# types the shell it finds in the step text, so the unit under test is the text it is DELIVERED (the TOML parsed by tomllib), as in witness-next-iteration-idempotent.selftest.sh.
#   A. the step-5 block exists exactly once and names the checker      B. DRIFT: the path it runs is a real file of this checkout (a drifted path = a restart that never happens)
#   C. ORDER: the pour, the wait and the burn come BEFORE the restart (the fresh session must find its next wisp assigned, this wisp already burned)
#   D. the two old triggers are gone, and `request-restart` is written exactly once in the whole formula
#   E. BEHAVIOUR under a stub gc and a stub checker: restart for exit 10 and ONLY for it (0, 3, 2, 1, 137, a missing checker and an empty GC_CITY_PATH all mean no restart)
#   F. the block runs the REAL checker end to end (empty claude home: exit 3 / unknown / no restart): the command line in the formula actually executes
# Mutants: a formula text with one defect each; every one must turn a check red. WITNESS_FORMULA_UNDER_TEST runs the checks against another file.
# Exit 0 iff every check holds; 2 when the harness cannot run. bash 3.2 safe: no arrays, no mapfile, no associative arrays.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWN_DELTAS_ROOT="$(cd "$SELF_DIR/.." && pwd)"
HQ="$(cd "$SELF_DIR/../../.." && pwd)"
FORMULA_REAL="$TOWN_DELTAS_ROOT/formulas/mol-witness-patrol.toml"
FORMULA="${WITNESS_FORMULA_UNDER_TEST:-$FORMULA_REAL}"
CHECKER_REL="packs/town-deltas/assets/scripts/witness-context-check.py"

[ -f "$FORMULA" ] || { echo "FATAL: formula not found at $FORMULA" >&2; exit 2; }
# vazio → no candidate has tomllib: FATAL exit 2; falhou → a candidate that is missing or cannot import tomllib is skipped, never used
PY=""
for c in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import tomllib' 2>/dev/null; then PY="$c"; break; fi
done
[ -n "$PY" ] || { echo "FATAL: no python3 with tomllib (>= 3.11) found" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/witness-context-restart.XXXXXX")" || { echo "FATAL: mktemp -d failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
QUIET=0
ok()  { PASS=$((PASS+1)); [ "$QUIET" = 1 ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); [ "$QUIET" = 1 ] || echo "  ✗ $*"; }

# extract FORMULA MODE: step5 = the first ```bash fence after the line that starts with "**5." in next-iteration (exactly one such line); desc / inbox = a step's whole text;
# all = every step's text joined (for the formula-wide counts).
# vazio → prints nothing and the caller refuses to go on; falhou/ilegível → python exits non-zero (a parse error is a traceback, a missing or duplicated anchor is exit 3/4/5)
extract() {
  "$PY" -I - "$1" "$2" <<'PY'
import sys, tomllib
path, mode = sys.argv[1], sys.argv[2]
d = tomllib.load(open(path, "rb"))
by = {s["id"]: s for s in d["steps"]}
if mode == "all":
    sys.stdout.write("\n".join(s["description"] for s in d["steps"]) + "\n" + d.get("description", ""))
elif mode in ("desc", "inbox"):
    st = by.get("next-iteration" if mode == "desc" else "check-inbox")
    if st is None:
        sys.exit(3)
    sys.stdout.write(st["description"])
elif mode == "step5":
    st = by.get("next-iteration")
    if st is None:
        sys.exit(3)
    lines = st["description"].split("\n")
    at = [i for i, l in enumerate(lines) if l.startswith("**5.")]
    if len(at) != 1:
        sys.exit(4)
    out, inb = [], False
    for l in lines[at[0] + 1:]:
        if not inb and l == "```bash":
            inb = True
            continue
        if inb and l == "```":
            break
        if inb:
            out.append(l)
    else:
        sys.exit(5)
    print("\n".join(out))
else:
    sys.exit(6)
PY
}

# line_of DESC-FILE PREFIX: the line number of the one line that starts with PREFIX (empty when none or several)
line_of() { awk -v p="$2" 'index($0, p) == 1 { n++; at = NR } END { if (n == 1) print at }' "$1"; }

# a stub gc that only records what it was asked, and a stub checker whose exit code the scenario picks
make_world() {  # make_world DIR RC  — DIR/city has the stub checker at the real relative path; DIR/bin has the stub gc
  local dir="$1" rc="$2"
  mkdir -p "$dir/bin" "$dir/city/$(dirname "$CHECKER_REL")"
  cat > "$dir/bin/gc" <<'STUB'
#!/bin/sh
printf 'GC %s\n' "$*" >> "$WORLD_SPY"
exit 0
STUB
  chmod +x "$dir/bin/gc"
  if [ -n "$rc" ]; then
    printf 'import sys\nprint("witness-context: verdict=stub")\nsys.exit(%s)\n' "$rc" > "$dir/city/$CHECKER_REL"
  fi
}

# run_block BLOCK-FILE DIR [GC_CITY_PATH] -> prints the restart count seen by the spy
run_block() {
  local blockf="$1" dir="$2" city="${3-$2/city}"
  : > "$dir/spy"
  ( cd "$dir" && PATH="$dir/bin:$PATH" WORLD_SPY="$dir/spy" GC_CITY_PATH="$city" bash "$blockf" >"$dir/out" 2>"$dir/err" )
  grep -c '^GC runtime request-restart$' "$dir/spy" || true
}

run_checks() {  # run_checks FORMULA-FILE
  local f="$1" blk desc inbox allt n rc w rel l2 l3 l4 l5
  # vazio → the step-5 anchor/fence is missing (python exit 4/5) and nothing below can be judged: A goes red and the rest is skipped; falhou/ilegível → the same
  blk="$(extract "$f" step5)"
  if [ $? -ne 0 ] || [ -z "$blk" ]; then
    bad "A. the step-5 block is not found exactly once after a line starting with '**5.' in next-iteration"
    return
  fi
  ok "A. the step-5 block is found exactly once"
  printf '%s\n' "$blk" > "$WORK/block.sh"
  case "$blk" in *witness-context-check.py*) ok "A. the block runs witness-context-check.py" ;; *) bad "A. the block does not name witness-context-check.py" ;; esac

  # B. drift: take the path out of the block, anchor it at a fake city root, and ask whether it is a file of THIS checkout
  rel="$(printf '%s\n' "$blk" | sed -n 's|.*\$GC_CITY_PATH/\([^" ]*witness-context-check\.py\).*|\1|p' | head -1)"
  if [ -n "$rel" ] && [ -f "$HQ/$rel" ]; then ok "B. the path the block runs ($rel) is a real file of this checkout"; else bad "B. the path the block runs is not a file of this checkout (read: '${rel:-<none>}')"; fi

  desc="$(extract "$f" desc)" || { bad "C. cannot read the next-iteration text"; return; }
  printf '%s\n' "$desc" > "$WORK/desc.txt"
  l2="$(line_of "$WORK/desc.txt" '**2. Pour next iteration BEFORE burning')"
  l3="$(line_of "$WORK/desc.txt" '**3. Wait before next cycle')"
  l4="$(line_of "$WORK/desc.txt" '**4. Burn this wisp')"
  l5="$(line_of "$WORK/desc.txt" '**5.')"
  if [ -n "$l2" ] && [ -n "$l3" ] && [ -n "$l4" ] && [ -n "$l5" ] && [ "$l2" -lt "$l3" ] && [ "$l3" -lt "$l4" ] && [ "$l4" -lt "$l5" ]; then
    ok "C. order: pour ($l2) < wait ($l3) < burn ($l4) < restart check ($l5)"
  else
    bad "C. order: pour='$l2' wait='$l3' burn='$l4' restart='$l5' — the restart check must come after the pour, the wait and the burn"
  fi

  inbox="$(extract "$f" inbox)" || inbox=""
  allt="$(extract "$f" all)" || allt=""
  if [ -z "$inbox" ] || [ -z "$allt" ]; then bad "D. cannot read check-inbox / the formula text"; else
    case "$allt" in *'ps -o rss= -p $$'*) bad "D. the old RSS-of-\$\$ check is still in the formula (it measures the tool's shell, not claude)" ;; *) ok "D. no ps -o rss= -p \$\$ left" ;; esac
    case "$allt" in *'feels heavy'*|*'RSS is high'*) bad "D. a model-judged 'feels heavy' trigger is still in the formula" ;; *) ok "D. no judgment-based restart trigger left" ;; esac
    n="$(printf '%s\n' "$allt" | grep -c 'gc runtime request-restart')"
    if [ "$n" = 1 ] && printf '%s\n' "$blk" | grep -q 'gc runtime request-restart'; then ok "D. gc runtime request-restart is written exactly once, inside the step-5 block"; else bad "D. gc runtime request-restart is written $n time(s) in the formula (want exactly 1, inside the step-5 block)"; fi
  fi

  # E. behaviour: only exit 10 restarts
  for rc in 10 0 3 2 1 137; do
    w="$WORK/w$rc"; make_world "$w" "$rc"
    n="$(run_block "$WORK/block.sh" "$w")"
    if [ "$rc" = 10 ]; then
      [ "$n" = 1 ] && ok "E. checker exit 10 -> gc runtime request-restart called once" || bad "E. checker exit 10 -> request-restart called $n time(s) (want 1)"
    else
      [ "$n" = 0 ] && ok "E. checker exit $rc -> no restart" || bad "E. checker exit $rc -> request-restart called $n time(s) (want 0)"
    fi
  done
  w="$WORK/wmissing"; make_world "$w" ""
  n="$(run_block "$WORK/block.sh" "$w")"
  [ "$n" = 0 ] && ok "E. checker file missing -> no restart" || bad "E. checker file missing -> request-restart called $n time(s)"
  w="$WORK/wempty"; make_world "$w" 10
  n="$(run_block "$WORK/block.sh" "$w" "")"
  [ "$n" = 0 ] && ok "E. empty GC_CITY_PATH -> no restart (the path does not resolve)" || bad "E. empty GC_CITY_PATH -> request-restart called $n time(s)"

  # F. the REAL checker, through the block, with a claude home that has nothing in it: unknown (exit 3), never a restart. The city is a fake one holding a link to
  # the real checker, so a run on the live city never appends to the real .gc/logs/witness-context.log
  w="$WORK/wreal"; make_world "$w" ""
  ln -sf "$HQ/$CHECKER_REL" "$w/city/$CHECKER_REL"
  mkdir -p "$w/claude-home/sessions"
  : > "$w/spy"
  ( cd "$w" && PATH="$w/bin:$PATH" WORLD_SPY="$w/spy" GC_CITY_PATH="$w/city" CLAUDE_CONFIG_DIR="$w/claude-home" WITNESS_CTX_MIN_AGE=0 bash "$WORK/block.sh" >"$w/out" 2>"$w/err" )
  if grep -q 'witness-context: verdict=unknown reason=no-claude-in-ancestry' "$w/out" && ! grep -q '^GC runtime request-restart$' "$w/spy"; then
    ok "F. the real checker runs through the block: unknown / no-claude-in-ancestry, no restart"
  else
    bad "F. the real checker did not answer through the block (stdout: $(head -c 200 "$w/out") stderr: $(head -c 200 "$w/err"))"
  fi
}

echo "witness-context-restart.selftest — ga-evyp9le.1: the witness restarts only on the checker's exit 10, after the burn"
run_checks "$FORMULA"

# ── mutants: one defect each, every one must turn at least one check red ─────────────────────────────────────────────────────────────────────────
if [ -z "${WITNESS_FORMULA_UNDER_TEST:-}" ]; then
  echo "mutants — every one must turn a check red"
  # mutate NAME OLD NEW  -> writes $WORK/mut-NAME.toml, exit 7 when OLD is not in the formula (the mutant list went stale)
  mutate() {
    "$PY" -I - "$FORMULA_REAL" "$WORK/mut-$1.toml" "$2" "$3" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src, encoding="utf-8").read()
if old not in t:
    sys.exit(7)
open(dst, "w", encoding="utf-8").write(t.replace(old, new, 1))
PY
  }
  # move_step5 -> writes $WORK/mut-M4.toml with the whole sub-step 5 moved BEFORE sub-step 2 (the restart check ahead of the pour, the wait and the burn)
  move_step5() {
    "$PY" -I - "$FORMULA_REAL" "$WORK/mut-M4.toml" <<'PY'
import sys
src, dst = sys.argv[1:3]
t = open(src, encoding="utf-8").read()
a = t.index("**5. Fresh conversation")
b = t.index("The new wisp is ready.", a)
seg, t = t[a:b], t[:a] + t[b:]
c = t.index("**2. Pour next iteration BEFORE burning")
open(dst, "w", encoding="utf-8").write(t[:c] + seg + t[c:])
PY
  }
  judge() {  # judge NAME DESCRIPTION  — run every check against $WORK/mut-NAME.toml; the mutant must make at least one go red
    local before=$FAIL bpass=$PASS
    QUIET=1
    run_checks "$WORK/mut-$1.toml" >/dev/null
    QUIET=0
    if [ "$FAIL" -gt "$before" ]; then PASS=$bpass; FAIL=$before; ok "$1 ($2): a check goes red"; else PASS=$bpass; bad "$1 ($2): every check stayed green"; fi
  }
  mutant() {  # mutant NAME OLD NEW DESCRIPTION
    if ! mutate "$1" "$2" "$3"; then bad "$1: the text to mutate is not in the formula (the mutant list went stale)"; return; fi
    judge "$1" "$4"
  }
  mutant M1 'if [ "$CTX_RC" -eq 10 ]; then' 'if true; then' "restart unconditionally"
  mutant M2 'if [ "$CTX_RC" -eq 10 ]; then' 'if [ "$CTX_RC" -ne 0 ]; then' "restart on anything but 0, so on unknown (3) too"
  mutant M3 'witness-context-check.py"; CTX_RC=$?' 'witness-context-chekc.py"; CTX_RC=$?' "a typo in the path"
  if move_step5; then judge M4 "the restart check moved ahead of the pour, the wait and the burn"; else bad "M4: sub-step 5 or sub-step 2 not found (the mutant list went stale)"; fi
fi

echo
if [ "$FAIL" -eq 0 ]; then echo "SELFTEST PASS ($PASS ok)"; exit 0; fi
echo "SELFTEST FAIL ($FAIL failed, $PASS ok)"; exit 1
