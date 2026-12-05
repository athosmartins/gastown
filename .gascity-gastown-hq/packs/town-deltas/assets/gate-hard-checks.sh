#!/usr/bin/env bash
# gate-hard-checks.sh — ga-vywjzsp: the measurement behind quality-gate-guard.sh Step 5b-pre5 (the gate's hard checks).
#
#   gate-hard-checks.sh <step> <rig-path> <base-sha> <tip-sha> <bead-id>      <step> = 2b | 2c | 2d | 2e | 2f | 2g
#
# WHY. formulas/mol-quality-gate-runner.toml (run-tests) holds four deterministic hard checks: 2b template parse,
# 2c doc-rules lint, 2d E12 coverage, 2e third-state reads. Nothing pours that formula: the live gate is guard ->
# dispatcher -> gate-reviewer sessions, and before this change none of the six live gate files had named a step (633
# versions read, 1 June to 27 Oct). A reviewer was seen running 2c by hand (gate-run ga-1htlfu) because it found the
# formula. This runs each check for every submission, from the guard (the one deterministic path every builder
# passes), one step per call.
# 2f (ga-89ix4m4) is not in that formula: the test lock of a BUG bead (repro-lock.py lock makes the reproducing test the branch's first commit, with Repro-Lock trailers;
# no later commit may touch it). It reads only the git history of base..tip through the merged scripts/repro-lock.py (no branch file is opened or run), so, unlike 2c/2e, a diff
# that edits the tool is STILL judged; what the BUILDER controls (a merge, a long history, a message text) is judged too, never "unmeasured". No lock declared = nao-se-aplica.
# 2g (ga-iw73t88, auto-melhoria .2, class test-misses-bug) is a check IN TRIAL (registry row em-teste): test-misses-bug-check.py refuses a new python test that cannot fail on a defect (no assertion, a constant or swallowed assert, a test pytest never runs, one that only greps the
# text of code). It checks nothing (nao-ligado) until the ratchet writes .gc/test-misses-bug.conf; the arm (enforce|holdout) and every run are recorded through gate_check_trial.py. Like 2c/2e, a diff that edits the tool (or the trial lib) is not judged by it.
#
# TRUST. The guard runs this with its own privileges and the branch may come from a sandboxed node, so nothing the
# branch supplies is EXECUTED: each tool is the copy already merged beside this script (HQ_DIR), run over the branch's
# files as DATA. A diff that edits the tool itself is not judged (ferramenta-alterada-no-diff): its own copy cannot
# vouch for it. Tree paths are data too: an entry with a "." / ".." / ".git" component, a symlink or a gitlink where
# a wanted file should be is refused before anything is written. 2c also keeps this host's disk from showing through: a path
# the branch WRITES in a doc (a CLAUDE.md that imports /some/file, ~/x or ../../x) is never looked up on it, so the output
# reads the same whether the guard's host has that file or not. The submitter reads the verdict label and the refusal lines
# back and can be a session that cannot read this disk (the Hetzner dog); an output that changed with the file would tell it
# whether the file exists, how long it is and what it imports (ga-ymc1052). That is done in gate-hard-checks-imports.py and
# gate-hard-checks-lint.py; 2d and 2e were read for it and open no path the branch names, 2b (gc lint) was not audited.
#
# OUTPUT. One line first, then (fail / debito-previo) the tool's red lines, capped at 40:
#   VERDICT=<token> step=<s> reason=<slug> rc=<n|-> tip=<green|red|unlinted|unknown|-> base=<..|-> arm=<enforce|holdout|->
#   ok                  the tool ran and found nothing (2b: the parse guard printed an OK line for a pack under the tree; an
#                       exit 0 that only SKIPPED the lint, with a WARNING line, is unlinted -> nao-consegui-medir; 2c: the
#                       lint's summary line says it checked at least one file; 2e: reason sem-leituras-vistas when the tool
#                       saw no new read at all, ok-leituras-dispensadas when every read it saw is only waived (no test behind
#                       any), leituras-com-teste when every read it saw has a test or a waiver and at least one has the test;
#                       each reason ends -e-<N>-nao-analisados when the tool declares N changed files it did not analyse)
#   fail                the tool printed a finding AND exited 1. 2b/2d also compare with the base: a base that is green refuses;
#                       a base that is red too still refuses when the tip has a finding line the base's run lacks (2b: a
#                       "FAIL -- <pack>" line, so another pack, or a "NEW (not on the known list)" line, so another error in a
#                       pack that was already red; 2d: a red line), and the detail lists just those new lines; for 2b with a base
#                       that only warned (unlinted), each pack the tip broke must have linted green there. The only verdict the guard refuses on
#   aviso               2e/2g found something (2e: reads with no failure test; 2g: a test that cannot fail) but its mode (warn, or the holdout arm) does not refuse
#   debito-previo       2b/2d: red on the tip and on the base, and every finding line of the tip is on the base's run too: the
#                       same break on both sides, main already carried it (the detail is then the tip's own output)
#   nao-se-aplica       the diff touches nothing this step reads (a MEASURED zero: the diff itself was read; "reads" for 2c is
#                       the lint's own set: added/copied/modified/renamed .md, any case of the suffix, so a type change such as
#                       symlink -> regular doc is outside it, here and in the lint), or (2c) the lint ran and checked no file
#                       (every .md in the diff was excluded or skipped by the lint)
#   desligado           a kill switch is on (the tool's own, or E12_COVERAGE_GATE=off / .gc/e12-coverage-gate.off for 2d)
#   nao-ligado          2e/2g: .gc/third-state-reads.conf (2g: .gc/test-misses-bug.conf) is absent or mode=off, so the tool checked nothing
#   (2f)                fail = a locked test changed after the lock commit, or the lock is not the branch's first commit / not a clean test-only commit / a merge in a branch that declares a lock; aviso = released with a reason,
#                       or only a lock of ANOTHER bead id; nao-se-aplica = no lock declared; desligado = REPRO_LOCK_CHECK=off or .gc/repro-lock-check.off; nao-consegui-medir = only what the builder does not control (git failing, an object missing)
#   nao-consegui-medir  anything that stopped a measurement (see the reason); the guard fails OPEN on it, loudly
# rc is the tool's exit code (124 = timeout, 126/127 = could not exec), so a host problem reads in the log at a glance.
# Always exits 0 after printing; a crash prints no VERDICT= line, which the guard reads as unmeasured.
#
# THIRD STATES. "Could not run" is never green and never red. A finding needs POSITIVE evidence in the tool's output
# (a crash also exits 1); everything else is unmeasured. An exit 0 is not proof either: 2b's parse guard exits 0 when it
# skips (no pack.toml above the template, gc absent, nothing matched), so green needs its OK line too; 2c's lint also exits 0
# when switched off (a DISABLED line, no summary), so green needs its summary line with at least one file checked. 2c's lint
# counts a named doc's @imports by following each to a regular file of ANY suffix, so a changed CLAUDE.md / CLAUDE.local.md /
# AGENTS.md makes gate-hard-checks-imports.py (beside this script) list what its imports reach, and the tree handed to the lint holds
# those files and the changed .md files, nothing else: the lint opens no other file, so an unchanged link that no import reaches
# (the tracked .claude/commands/gate-done.md) neither goes in the tree nor makes a clean verdict unmeasured.
# A reach that tree cannot show as data (a link or submodule on the way or at the end, a `..` after a descent, a path above
# the tree, ANY absolute or ~ import: it counts found or not, the disk is not asked) makes a clean verdict unmeasured, and a walk that did not
# finish is imports-nao-medidos, never an empty closure. The lint itself runs through gate-hard-checks-lint.py, which answers "no such file"
# to every import that points outside the extracted tree before any stat: such a line counts as plain text, and a finding in the doc's own
# lines stays a finding.
# 2b and 2d compare the tip's finding lines with the base's when both are red; if that comparison could not run (no comm, no finding line
# to read in a run called red) it is unmeasured (parse-linhas-ilegiveis / e12-linhas-ilegiveis), never "no new break".
# A python without tomllib (< 3.11) cannot run 2d and would make the base tree red as well, so it is said
# (python-sem-tomllib), never read as debito-previo for good.
#
# ENV. GATE_HC_HQ = the directory holding the tools (default: three levels above this script); GATE_HC_TIMEOUT seconds
# per tool run (default 90; garbage is the default, never "no limit"); GATE_HC_PYTHONS = the pythons to try for tomllib.
# bash 3.2 (the macOS /bin/bash the guard runs under): no associative arrays, no mapfile; case patterns are
# parenthesised so they are safe inside $( ) too. No `set -e`: every step that can fail is handled where it happens.
set -u

HQ=".gascity-gastown-hq"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HQ_DIR="${GATE_HC_HQ:-$(cd "$HERE/../../.." 2>/dev/null && pwd)}"
ASSETS_REL="$HQ/packs/town-deltas/assets"
TMO="${GATE_HC_TIMEOUT:-90}"
case "$TMO" in (''|*[!0-9]*) TMO=90 ;; esac
[ "$TMO" -ge 1 ] 2>/dev/null || TMO=90

STEP="${1-}"; SCRATCH=""; TOP=""; WANT=""; LIVE_MD=""; IMPORTS=""; CHANGED_ALL=""; SPECIAL=0; RC="-"; TIPC="-"; BASEC="-"; ARM="-"; DETAIL=""
PY=""; PY_TOML=0; TBIN=""
cleanup() { if [ -n "$SCRATCH" ]; then rm -rf "$SCRATCH" 2>/dev/null; fi; return 0; }
trap cleanup EXIT

emit() { # emit <verdict> <reason>: the one verdict line, then the detail; ends the run.
  printf 'VERDICT=%s step=%s reason=%s rc=%s tip=%s base=%s arm=%s\n' "$1" "$STEP" "$2" "$RC" "$TIPC" "$BASEC" "$ARM"
  if [ -n "$DETAIL" ]; then printf '%s\n' "$DETAIL"; fi
  exit 0
}
cap() { printf '%s\n' "$1" | awk 'NR <= 40 { print substr($0, 1, 200) }'; }
# ok_or_special <reason> [verdict]: the clean verdict (default ok) of a step that extracted a tree. A link the extract had to
# leave out makes it unmeasured instead (an @import or a template may reach the tree through it); a finding is never touched by this.
ok_or_special() {
  if [ "$SPECIAL" -gt 0 ]; then emit nao-consegui-medir "entrada-especial-fora-do-diff-$SPECIAL"; fi
  emit "${2:-ok}" "$1"
}

# want <path>: rc 0 when this step needs that tree entry (WANT picks the step's set). The doc-rules lint takes ".md" in any
# case (path.lower().endswith), so the .md pattern here does too: a narrower set would hand the lint a tree without the file.
# md is what the lint reads and nothing more: the changed .md files (LIVE_MD) and the files a changed named doc's @imports reach
# (IMPORTS, from imports_closure, any suffix: the lint follows an @import to any regular file). An UNCHANGED .md that no import
# reaches (a tracked link such as .claude/commands/gate-done.md) is in neither set: the lint never opens it, so it is not extracted
# and not counted in SPECIAL; one an import DOES reach is reported by the helper itself, which is how a clean verdict still goes
# unmeasured when it matters.
want() {
  case "$WANT" in
    (md) case "$1" in (*.[mM][dD]) case "$LIVE_MD" in (*$'\n'"$1"$'\n'*) return 0 ;; esac ;; esac
         case "$IMPORTS" in (*$'\n'"$1"$'\n'*) return 0 ;; esac ;;
    (e12) case "$1" in
            ($HQ/agents/*/prompt.template.md|$HQ/city.toml|$HQ/packs/town-deltas/template-fragments/town-deltas.template.md) return 0 ;;
          esac ;;
    (tmpl) case "$1" in
             (template-fragments/*|*/template-fragments/*|prompts/shared/*|*/prompts/shared/*|*.template.md|*.md.tmpl|pack.toml|*/pack.toml|$HQ/city.toml|$HQ/agents/*/agent.toml) return 0 ;;
           esac ;;
  esac
  return 1
}

# extract <sha> <dest>: writes every wanted entry of <sha> under <dest>, same relative layout. rc 0 = all written (an
# empty set is legitimate); rc 1 = could not (listing failed, or any wanted entry is unsafe or unreadable): a partial
# tree is not a tree. Blobs are read by object id, so no path is ever resolved against the repository.
extract() {
  local sha="$1" dest="$2" rec="" meta="" path="" mode="" obj="" listf="$SCRATCH/ls.$RANDOM$RANDOM"
  # vazio → nenhuma entrada querida nessa árvore (o chamador roda a ferramenta sobre o que há); falhou/ilegível → return 1 = nao-consegui-medir
  git -C "$TOP" ls-tree -r -z "$sha" > "$listf" 2>/dev/null || return 1
  mkdir -p "$dest" 2>/dev/null || return 1
  while IFS= read -r -d '' rec; do
    meta=${rec%%$'\t'*}; path=${rec#*$'\t'}
    want "$path" || continue
    # A path is data from the branch (git mktree builds "." / ".." / ".git" entries): refuse, never skip and go on.
    case "/$path/" in (*/./*|*/../*|*/.git/*|*//*) return 1 ;; esac
    mode=${meta%% *}; obj=${meta##* }
    # A link or a gitlink cannot be read as data. One the diff touches in ANY way (a type change counts) is refused: the step
    # would judge what it never saw. An untouched one is left out and counted, and a CLEAN verdict then becomes unmeasured
    # (ok_or_special): a finding stays a finding, but a pass needs a whole tree (an @import may point through that link).
    case "$mode" in (100644|100755) ;; (*) case "$CHANGED_ALL" in (*$'\n'"$path"$'\n'*) return 1 ;; esac; SPECIAL=$((SPECIAL + 1)); continue ;; esac
    mkdir -p "$dest/$(dirname "$path")" 2>/dev/null || return 1
    git -C "$TOP" cat-file blob "$obj" > "$dest/$path" 2>/dev/null || return 1
  done < "$listf"
  return 0
}

# tool_altered <repo-relative path>...: rc 0 when the diff edits any of them (then that step is not judged).
tool_altered() { local p=""; for p in "$@"; do if grep -F -x -q -- "$p" "$SCRATCH/all.nl" 2>/dev/null; then return 0; fi; done; return 1; }

pick_tools() { # PY = first python3 with tomllib (PY_TOML=1), else the PATH one; TBIN = GNU timeout
  local c=""
  for c in ${GATE_HC_PYTHONS:-python3 /opt/homebrew/bin/python3 /usr/local/bin/python3}; do
    command -v "$c" >/dev/null 2>&1 || continue
    if "$c" -I -c 'import tomllib' >/dev/null 2>&1; then PY="$(command -v "$c")"; PY_TOML=1; break; fi
  done
  if [ -z "$PY" ]; then PY="$(command -v python3 2>/dev/null)" || PY=""; fi
  TBIN="$(command -v timeout 2>/dev/null)" || TBIN="$(command -v gtimeout 2>/dev/null)" || TBIN=""
  return 0
}

# imports_closure: sets IMPORTS (newline-delimited tip paths) and adds to SPECIAL, from the helper that walks the @imports of the changed
# named docs. The lint follows an @import to a regular file of ANY suffix, so a tree of .md files alone shows it a short count; the
# helper uses the lint's own tokenizer over the tip's git objects (gate_run ga-h3scrqt). Reaches it cannot show as data (a link, a path
# above the tree, a `..` after a descent, an absolute or ~ import whether or not the host has the file) come back as `special`, which turns a
# clean verdict into unmeasured (ok_or_special).
imports_closure() {
  local helper="$HERE/gate-hard-checks-imports.py" out="" first="" n=""
  # vazio → no root although the caller just matched a named doc in this same file: a contradiction, so unmeasured; falhou/ilegível → the
  # same, never an empty closure
  grep -E '(^|/)(CLAUDE|CLAUDE\.local|AGENTS)\.md$' "$SCRATCH/live.nl" > "$SCRATCH/roots.nl" || emit nao-consegui-medir imports-nao-medidos
  [ -r "$helper" ] || emit nao-consegui-medir imports-nao-medidos
  # vazio → "IMPORTS-OK special=0 files=0" is the legitimate empty closure; falhou/ilegível → rc != 0, no first line, or a first line off the
  # protocol is a walk that did not finish: unmeasured, never an empty closure
  out="$("$TBIN" "$TMO" "$PY" -I "$helper" "$HQ_DIR/scripts/doc-rules-lint.py" "$TOP" "$tip" "$SCRATCH/roots.nl" 2> "$SCRATCH/imports.err")" \
    || { DETAIL="$(cap "$(cat "$SCRATCH/imports.err" 2>/dev/null)")"; emit nao-consegui-medir imports-nao-medidos; }
  first="$(printf '%s\n' "$out" | sed -n '1p')"
  printf '%s\n' "$first" | grep -E -q '^IMPORTS-OK special=[0-9]+ files=[0-9]+$' || { DETAIL=""; emit nao-consegui-medir imports-nao-medidos; }
  n="${first#IMPORTS-OK special=}"; n="${n%% *}"
  SPECIAL=$((SPECIAL + n))
  IMPORTS=$'\n'"$(printf '%s\n' "$out" | sed '1d')"$'\n'
}

step_2c() {
  local tool="$HQ_DIR/scripts/doc-rules-lint.py" runner="$HERE/gate-hard-checks-lint.py" out="" gd="" n=""
  [ -r "$tool" ] || emit nao-consegui-medir ferramenta-ilegivel
  # vazio/falhou → the wrapper is gone or unreadable: unmeasured. The lint is never run bare instead, because bare it reads this host's disk
  # for an @import and what it prints would tell the submitter what is on it (ga-ymc1052).
  [ -r "$runner" ] || emit nao-consegui-medir ferramenta-ilegivel
  tool_altered "$HQ/scripts/doc-rules-lint.py" && emit nao-consegui-medir ferramenta-alterada-no-diff
  # The lint reads the changed .md files and nothing else, except that a named doc (CLAUDE.md, CLAUDE.local.md, AGENTS.md) counts its
  # @imports, and follows each one to a regular file of any suffix: only then does the tree need more than the changed .md files,
  # namely the files those imports reach (imports_closure). Its basename is matched in EXACT case, like the lint's NAMED_FILES; only
  # the ".md" suffix is case-blind. vazio → no named doc in the diff: IMPORTS stays empty, a measured zero (nothing is imported);
  # falhou/ilegível → imports_closure ends the run itself (imports-nao-medidos), it never leaves IMPORTS empty by failing.
  WANT=md; LIVE_MD=$'\n'"$(grep -i '\.md$' "$SCRATCH/live.nl")"$'\n'
  if grep -E -q '(^|/)(CLAUDE|CLAUDE\.local|AGENTS)\.md$' "$SCRATCH/live.nl"; then imports_closure; fi
  extract "$tip" "$SCRATCH/tip" || emit nao-consegui-medir extracao-tip
  # vazio/falhou → sem git-dir não há diff nem ref do upstream: nao-consegui-medir, nunca "sem violação"
  gd="$(git -C "$TOP" rev-parse --absolute-git-dir 2>/dev/null)" || gd=""
  [ -n "$gd" ] || emit nao-consegui-medir sem-git-dir
  # GIT_DIR gives the lint the real objects (the diff) and refs (upstream/main); the CONTENT it reads is the extracted tip.
  # GIT_WORK_TREE makes `rev-parse --show-toplevel` answer the tip root from any subdirectory (else a file under docs/ looks
  # like it lives at the root of its folder and the upstream skip silently never matches).
  # The lint runs through gate-hard-checks-lint.py: the same lint, the same lines and exit codes, but an @import that points outside the
  # extracted tree (absolute, ~, a climb out of it) is answered "no such file" before any stat. Bare, the lint reads this host's file and
  # prints its length, the names it imports and the stat error, which the submitter reads back from the marker (ga-ymc1052).
  out="$(cd "$SCRATCH/tip" && env "GIT_DIR=$gd" "GIT_WORK_TREE=$SCRATCH/tip" "GC_CITY_PATH=$HQ_DIR" "$TBIN" "$TMO" "$PY" -I "$runner" "$tool" "$SCRATCH/tip" --check --root "$SCRATCH/tip" --diff "${base}...${tip}" 2>&1)"; RC=$?
  # vazio → saída sem linha de resumo = a ferramenta não terminou de reportar: nao-consegui-medir; falhou (rc 2/124/127) → idem
  # The tool echoes branch text (a heading, a file name) in its violation lines, so its kill-switch line is believed only on a
  # CLEAN exit, whole line at the start: a branch that writes "DISABLED via" in a title must not turn a refusal into desligado.
  case "$RC" in
    (0) if printf '%s\n' "$out" | grep -E -q '^doc-rules-lint: DISABLED via '; then emit desligado interruptor; fi
        # vazio → exit 0 sem linha de resumo (ou um resumo que se contradiz): nao-consegui-medir; 0 arquivos conferidos → nao-se-aplica;
        # falhou/ilegível → o sed não acha a linha, o mesmo que vazio
        n="$(printf '%s\n' "$out" | sed -n 's/^doc-rules-lint: \([0-9][0-9]*\) file(s) checked, 0 violation(s).*/\1/p' | tail -n 1)"
        [ -n "$n" ] || emit nao-consegui-medir saida-sem-resumo
        if [ "$n" -eq 0 ]; then ok_or_special nenhum-arquivo-conferido nao-se-aplica; fi
        ok_or_special lint-limpo ;;
    (1) if printf '%s\n' "$out" | grep -E -q '^doc-rules-lint: [0-9]+ file\(s\) checked, [1-9][0-9]* violation\(s\)'; then DETAIL="$(cap "$out")"; emit fail violacoes-doc-rules; fi
        emit nao-consegui-medir saida-sem-resumo ;;
    (*) emit nao-consegui-medir "lint-rc$RC" ;;
  esac
}

step_2e() {
  local tool="$HQ_DIR/packs/town-deltas/assets/third-state-reads-check.py" out="" line="" v="" nreads="" nskip="" nwaived="" note=""
  [ -r "$tool" ] || emit nao-consegui-medir ferramenta-ilegivel
  tool_altered "$ASSETS_REL/third-state-reads-check.py" && emit nao-consegui-medir ferramenta-alterada-no-diff
  case "$bead" in (''|*[!A-Za-z0-9._-]*) emit nao-consegui-medir bead-invalido ;; esac
  # The tool draws the bead's arm and records it in <city>/.gc/third-state-reads-arms.jsonl (first draw wins), only when
  # .gc/third-state-reads.conf is on: that row is the proof this step ran on a real submission.
  out="$(env "GC_CITY_PATH=$HQ_DIR" "$TBIN" "$TMO" "$PY" -I "$tool" --repo "$TOP" --base "$base" --head "$tip" --city "$HQ_DIR" "--bead=$bead" 2>&1)"; RC=$?
  line="$(printf '%s\n' "$out" | grep -E '^third-state-reads-check: verdict=' | tail -n 1)"
  # vazio → sem linha de veredito: ligado-mas-mudo é nao-consegui-medir, nunca ok; "nothing checked" é a ferramenta dizendo que está desligada
  if [ -n "$line" ]; then
    v="${line#*verdict=}"; v="${v%% *}"
    # vazio → campo ausente na linha: arm fica "-" e nreads fica vazio (nunca o resto da linha tomado por valor); falhou/ilegível → idem
    case "$line" in (*' arm='*) ARM="${line#* arm=}"; ARM="${ARM%% *}" ;; esac
    case "$line" in (*' reads='*) nreads="${line#* reads=}"; nreads="${nreads%% *}" ;; esac
    case "$line" in (*' skipped='*) nskip="${line#* skipped=}"; nskip="${nskip%% *}" ;; esac
    case "$line" in (*' waived='*) nwaived="${line#* waived=}"; nwaived="${nwaived%% *}" ;; esac
  elif [ "$RC" -eq 0 ]; then
    # Whole lines at the start only (the finding lines echo branch text, indented): see step_2c.
    if printf '%s\n' "$out" | grep -E -q '^NOTE: third-state-reads-check: not switched on \('; then emit nao-ligado conf-ausente; fi
    if printf '%s\n' "$out" | grep -E -q '^NOTE: third-state-reads-check: mode=off in '; then emit nao-ligado mode-off; fi
    if printf '%s\n' "$out" | grep -E -q '^NOTE: third-state-reads-check: is switched OFF \('; then emit desligado interruptor; fi
  fi
  case "$RC:$v" in
    # reads=0 → a ferramenta não viu leitura nova alguma: ok sem-leituras-vistas ("ok" aí não promete testes, só que nada faltava);
    # vazio/falhou/ilegível → reads= ausente ou não numérico: nao-consegui-medir, nunca "toda leitura tem teste"
    # skipped= is the files the tool declares it did NOT analyse: a pass that drops that count reads like "every file was looked at", so the
    # reason keeps it; vazio/falhou/ilegível → skipped= absent or not a number is as unreadable as reads= (nao-consegui-medir), never 0
    # waived= is the reads the author excused with a third-state-waiver comment: no test stands behind them. When every read seen is only
    # waived, "leituras-com-teste" would say a test exists where none does, so that pass has its own reason (ok-leituras-dispensadas);
    # vazio/falhou/ilegível → waived= absent or not a number, or more waived than reads (a line that contradicts itself): nao-consegui-medir
    (0:ok) case "$nskip" in (''|*[!0-9]*) emit nao-consegui-medir saida-ilegivel ;; esac
           case "$nwaived" in (''|*[!0-9]*) emit nao-consegui-medir saida-ilegivel ;; esac
           case "$nreads" in (''|*[!0-9]*) emit nao-consegui-medir saida-ilegivel ;; esac
           if [ "$nwaived" -gt "$nreads" ]; then emit nao-consegui-medir saida-ilegivel; fi
           if [ "$nskip" -gt 0 ]; then note="-e-$nskip-nao-analisados"; fi
           if [ "$nreads" -eq 0 ]; then emit ok "sem-leituras-vistas$note"; fi
           if [ "$nwaived" -eq "$nreads" ]; then emit ok "ok-leituras-dispensadas$note"; fi
           emit ok "leituras-com-teste$note" ;;
    (0:reads-without-test) DETAIL="$(cap "$out")"; emit aviso leitura-sem-teste-sem-recusa ;;
    (1:reads-without-test) DETAIL="$(cap "$out")"; emit fail leitura-sem-teste ;;
    (0:nao-sei|1:nao-sei) DETAIL="$(cap "$out")"; emit nao-consegui-medir ferramenta-nao-sei ;;
    (0:*|1:*) emit nao-consegui-medir saida-ilegivel ;;
    (*) emit nao-consegui-medir "ferramenta-rc$RC" ;;
  esac
}

step_2g() {
  local tool="$HQ_DIR/packs/town-deltas/assets/test-misses-bug-check.py" out="" line="" v="" nt="" nf="" nw="" ns="" note="" n=""
  [ -r "$tool" ] || emit nao-consegui-medir ferramenta-ilegivel
  tool_altered "$ASSETS_REL/test-misses-bug-check.py" "$ASSETS_REL/gate_check_trial.py" && emit nao-consegui-medir ferramenta-alterada-no-diff
  case "$bead" in (''|*[!A-Za-z0-9._-]*) emit nao-consegui-medir bead-invalido ;; esac
  # The tool draws the bead's arm and records the run in <city>/.gc/test-misses-bug-runs.jsonl, only when .gc/test-misses-bug.conf (the ratchet writes it) is on.
  out="$(env "GC_CITY_PATH=$HQ_DIR" "$TBIN" "$TMO" "$PY" -I "$tool" --repo "$TOP" --base "$base" --head "$tip" --city "$HQ_DIR" "--bead=$bead" 2>&1)"; RC=$?
  line="$(printf '%s\n' "$out" | grep -E '^test-misses-bug-check: verdict=' | tail -n 1)"
  # vazio → sem linha de veredito: só as notas «não ligada» do próprio tool valem, e ligado-mas-mudo é nao-consegui-medir, nunca ok; campo ausente → arm fica "-" e a contagem fica vazia (nunca o resto da linha tomado por valor)
  if [ -n "$line" ]; then
    v="${line#*verdict=}"; v="${v%% *}"
    case "$line" in (*' arm='*) ARM="${line#* arm=}"; ARM="${ARM%% *}" ;; esac
    case "$line" in (*' tests='*) nt="${line#* tests=}"; nt="${nt%% *}" ;; esac
    case "$line" in (*' findings='*) nf="${line#* findings=}"; nf="${nf%% *}" ;; esac
    case "$line" in (*' waived='*) nw="${line#* waived=}"; nw="${nw%% *}" ;; esac
    case "$line" in (*' skipped='*) ns="${line#* skipped=}"; ns="${ns%% *}" ;; esac
  elif [ "$RC" -eq 0 ]; then
    if printf '%s\n' "$out" | grep -E -q '^NOTE: test-misses-bug-check: not switched on \('; then emit nao-ligado conf-ausente; fi
    if printf '%s\n' "$out" | grep -E -q '^NOTE: test-misses-bug-check: mode=off in '; then emit nao-ligado mode-off; fi
    if printf '%s\n' "$out" | grep -E -q '^NOTE: test-misses-bug-check: is switched OFF \('; then emit desligado interruptor; fi
  fi
  case "$RC:$v" in
    # ok → the four counts are numbers and a clean pass counts no finding (a line that contradicts itself is nao-consegui-medir); the reason keeps how many tests were waived and how many test files were not read
    (0:ok) for n in "$nt" "$nf" "$nw" "$ns"; do case "$n" in (''|*[!0-9]*) emit nao-consegui-medir saida-ilegivel ;; esac; done
           if [ "$nf" -gt 0 ]; then emit nao-consegui-medir saida-ilegivel; fi
           if [ "$nw" -gt 0 ]; then note="-e-$nw-dispensados"; fi
           if [ "$ns" -gt 0 ]; then note="$note-e-$ns-nao-lidos"; fi
           if [ "$nt" -eq 0 ]; then emit ok "sem-testes-vistos$note"; fi
           emit ok "testes-sem-achado$note" ;;
    (0:test-misses-bug) DETAIL="$(cap "$out")"; emit aviso teste-sem-defesa-sem-recusa ;;
    (1:test-misses-bug) DETAIL="$(cap "$out")"; emit fail teste-sem-defesa ;;
    (0:nao-sei|1:nao-sei|2:nao-sei) DETAIL="$(cap "$out")"; emit nao-consegui-medir ferramenta-nao-sei ;;
    (0:*|1:*) emit nao-consegui-medir saida-ilegivel ;;
    (*) emit nao-consegui-medir "ferramenta-rc$RC" ;;
  esac
}

step_2f() {
  local tool="$HQ_DIR/scripts/repro-lock.py" out="" line="" v="" r="" nlocks="" nrel=""
  [ -r "$tool" ] || emit nao-consegui-medir ferramenta-ilegivel
  case "$bead" in (''|*[!A-Za-z0-9._-]*) emit nao-consegui-medir bead-invalido ;; esac
  out="$(env "GC_CITY_PATH=$HQ_DIR" "$TBIN" "$TMO" "$PY" -I "$tool" check --repo "$TOP" --base "$base" --head "$tip" "--bead=$bead" 2>&1)"; RC=$?
  # vazio → sem linha de veredito: o interruptor (NOTE ... OFF) é a única saída 0 sem ela, qualquer outra é nao-consegui-medir; falhou/ilegível → o grep não acha a linha, o mesmo que vazio
  line="$(printf '%s\n' "$out" | grep -E '^repro-lock-check: verdict=' | tail -n 1)"
  if [ -n "$line" ]; then
    v="${line#*verdict=}"; v="${v%% *}"
    # vazio → campo ausente: fica vazio e o caso abaixo recusa a leitura (nunca o resto da linha tomado por valor); falhou/ilegível → idem
    case "$line" in (*' reason='*) r="${line#* reason=}"; r="${r%% *}" ;; esac
    case "$line" in (*' locks='*) nlocks="${line#* locks=}"; nlocks="${nlocks%% *}" ;; esac
    case "$line" in (*' releases='*) nrel="${line#* releases=}"; nrel="${nrel%% *}" ;; esac
    case "$r" in (''|*[!a-z0-9-]*) r="" ;; esac
  elif [ "$RC" -eq 0 ]; then
    if printf '%s\n' "$out" | grep -E -q '^NOTE: repro-lock-check: is switched OFF \('; then emit desligado interruptor; fi
  fi
  # locks= / releases= must be numbers above 0 where the verdict needs them: a line that contradicts itself is unmeasured, never "intact" (aviso: a release, or a lock of ANOTHER bead id)
  case "$RC:$v" in
    (0:ok) [ "${nlocks:-0}" -gt 0 ] 2>/dev/null || emit nao-consegui-medir saida-ilegivel
           emit ok trava-integra ;;
    (0:nao-se-aplica) emit nao-se-aplica "${r:-sem-trava-declarada}" ;;
    (0:aviso) if [ "$r" = trava-so-de-outra-bead ]; then DETAIL="$(cap "$out")"; emit aviso trava-so-de-outra-bead; fi
              [ "${nrel:-0}" -gt 0 ] 2>/dev/null || emit nao-consegui-medir saida-ilegivel
              DETAIL="$(cap "$out")"; emit aviso trava-liberada-com-motivo ;;
    (1:fail) [ -n "$r" ] || r=teste-travado-violado
             DETAIL="$(cap "$out")"; emit fail "$r" ;;
    (0:nao-sei|2:nao-sei) DETAIL="$(cap "$out")"; emit nao-consegui-medir ferramenta-nao-sei ;;
    (0:*|1:*|2:*) emit nao-consegui-medir saida-ilegivel ;;
    (*) emit nao-consegui-medir "ferramenta-rc$RC" ;;
  esac
}

# run_e12 <tree> <outfile>: check + coverage of the E12 generator (the city's copy) over <tree>'s prompts, fragment and
# city.toml; prints "<class> <rc>" (green | red | unknown). Red needs a STALE / BROKEN MARKERS / GAP line AND rc 1.
run_e12() {
  local t="$1" out="$2" c="" r=0 worst=0 hq="$1/$HQ"
  : > "$out"
  for c in check coverage; do
    r=0
    env "PATH=$(dirname "$PY"):$PATH" "E12_ARMS=$HQ_DIR/packs/town-deltas/assets/e12-arms.sh" "E12_CREW_AGENTS_DIR=$hq/agents" \
      "E12_FRAGMENT=$hq/packs/town-deltas/template-fragments/town-deltas.template.md" "E12_CITY_TOML=$hq/city.toml" \
      "$TBIN" "$TMO" bash "$HQ_DIR/packs/town-deltas/assets/e12-crew-doctrine.sh" "$c" >> "$out" 2>&1 || r=$?
    [ "$r" -gt "$worst" ] && worst=$r
  done
  if [ "$worst" -eq 0 ]; then printf 'green %s' "$worst"
  elif [ "$worst" -eq 1 ] && grep -E -q '^e12-crew-doctrine: (STALE|BROKEN MARKERS|GAP) — ' "$out"; then printf 'red %s' "$worst"
  else printf 'unknown %s' "$worst"; fi
}

# e12_red_lines <out> <tree>: the red lines of one E12 run with the tree's own prefix cut off (the tip and the base sit in different
# scratch dirs, and the lines carry the path), sorted, into <out>.norm. rc != 0 = they could not be read.
e12_red_lines() {
  # vazio → rc 1: run_e12 calls a tree red only when it printed such a line, so none here is a contradiction, not "no gap"; falhou/ilegível → rc != 0 as well
  grep -E '^e12-crew-doctrine: (STALE|BROKEN MARKERS|GAP) — ' "$1" > "$1.red" || return 1
  awk -v t="$2/" '{ while ((i = index($0, t)) > 0) $0 = substr($0, 1, i - 1) substr($0, i + length(t)); print }' "$1.red" > "$1.cut" || return 1
  LC_ALL=C sort -u "$1.cut" > "$1.norm"
}

step_2d() {
  local cr="" cls="" bcr=""
  if [ "${E12_COVERAGE_GATE:-}" = "off" ] || [ -f "$HQ_DIR/.gc/e12-coverage-gate.off" ]; then emit desligado interruptor; fi
  [ -r "$HQ_DIR/packs/town-deltas/assets/e12-crew-doctrine.sh" ] && [ -r "$HQ_DIR/packs/town-deltas/assets/e12-arms.sh" ] || emit nao-consegui-medir ferramenta-ilegivel
  # The generator SOURCES e12-arms.sh: the branch's copy would be branch code, so an edit to either file is not judged.
  tool_altered "$ASSETS_REL/e12-crew-doctrine.sh" "$ASSETS_REL/e12-arms.sh" && emit nao-consegui-medir ferramenta-alterada-no-diff
  [ "$PY_TOML" -eq 1 ] || emit nao-consegui-medir python-sem-tomllib
  WANT=e12
  extract "$tip" "$SCRATCH/tip" || emit nao-consegui-medir extracao-tip
  cr="$(run_e12 "$SCRATCH/tip" "$SCRATCH/tip.out")"; cls="${cr%% *}"; TIPC="$cls"; RC="${cr##* }"
  case "$cls" in (green) ok_or_special e12-verde-no-tip ;; (red) ;; (*) emit nao-consegui-medir e12-inconclusivo-tip ;; esac
  # vazio/falhou → só falta a saída da ferramenta no comentário da recusa; o veredito já saiu do exit code e da linha ancorada
  DETAIL="$(cap "$(cat "$SCRATCH/tip.out")")"
  # Red on the tip: was it this diff? The base answers (a repair or a debt main already carried shows up here).
  extract "$base" "$SCRATCH/base" || { DETAIL=""; emit nao-consegui-medir extracao-base; }
  bcr="$(run_e12 "$SCRATCH/base" "$SCRATCH/base.out")"; BASEC="${bcr%% *}"
  case "$BASEC" in
    (green) emit fail e12-vermelho-no-tip-e-verde-na-base ;;
    # Red on the base too is not yet "main's debt": only a tip red line the base's run lacks is this diff's, so main's one gap cannot
    # carry a second. A comparison that did not run is unmeasured, never "no new red line".
    (red) e12_red_lines "$SCRATCH/tip.out" "$SCRATCH/tip" && e12_red_lines "$SCRATCH/base.out" "$SCRATCH/base" \
            && LC_ALL=C comm -23 "$SCRATCH/tip.out.norm" "$SCRATCH/base.out.norm" > "$SCRATCH/e12.new" || { DETAIL=""; emit nao-consegui-medir e12-linhas-ilegiveis; }
          if [ -s "$SCRATCH/e12.new" ]; then DETAIL="$(cap "$(cat "$SCRATCH/e12.new")")"; emit fail e12-vermelho-novo-no-tip; fi
          emit debito-previo e12-vermelho-na-base-tambem ;;
    (*) DETAIL=""; emit nao-consegui-medir e12-inconclusivo-base ;;
  esac
}

# run_tmpl <tree> <outfile> <list>: the template-fragment parse guard (the city's copy) over <tree> for the template
# files named in <list>; prints "<class> <rc>". Red needs the guard's own "FAIL --" line AND rc 1. Green needs rc 0 AND proof
# that a lint ran: the guard also exits 0 when it SKIPS (a template with no pack.toml above it, no gc, nothing matched), saying so
# only in a WARNING line, so rc 0 with no "OK -- <tree>" line, or with any WARNING line, is "unlinted" (never green, never red).
run_tmpl() {
  local t="$1" out="$2" list="$3" r=0 f=""
  set --
  while IFS= read -r f; do set -- "$@" "$f"; done < "$list"
  env "PATH=$(dirname "$PY"):$PATH" "$TBIN" "$TMO" bash "$HQ_DIR/packs/town-deltas/assets/template-fragment-lint-guard.sh" "$t" "$@" > "$out" 2>&1 || r=$?
  if [ "$r" -eq 0 ]; then
    # vazio → saída sem linha OK desta árvore (the guard matched nothing): unlinted; falhou/ilegível → grep não lê $out, não acha
    # linha OK: unlinted. Any WARNING line (a skipped file) is unlinted too. Green is an OK line ending in " -- <tree>[/…]": the
    # guard echoes branch-controlled file names, and a line naming the scratch path (unknown to the branch author) cannot be forged.
    if grep -q '^template-fragment-lint-guard: WARNING:' "$out"; then printf 'unlinted %s' "$r"
    elif grep '^template-fragment-lint-guard: OK' "$out" | grep -F -q -- " -- $t"; then printf 'green %s' "$r"
    else printf 'unlinted %s' "$r"; fi
  elif [ "$r" -eq 1 ] && grep -q '^template-fragment-lint-guard: FAIL' "$out"; then printf 'red %s' "$r"
  else printf 'unknown %s' "$r"; fi
}

# tmpl_red_lines <out> <tree>: the findings of one parse-guard run: its "FAIL -- <pack>" line (one per pack it called red) and its
# "NEW (not on the known list)" lines (one per error), with the tree's own prefix cut off, sorted and each line once (comm compares
# sets, so order and repeats do not make a finding new), into <out>.norm. The tip and the
# base sit in different scratch dirs and the pack line carries the path: a pack under the tree loses "<tree>/", and the tree itself
# (the guard climbs to it when the nearest pack.toml is there) becomes ".". rc != 0 = none found or unreadable.
tmpl_red_lines() {
  # vazio → rc 1: run_tmpl calls a tree red only when the guard printed a FAIL line, so none here is a contradiction, not "no break";
  # falhou/ilegível → rc != 0 as well (the caller reads both as nao-consegui-medir)
  grep -E '^(template-fragment-lint-guard: FAIL -- |  NEW \(not on the known list\): )' "$1" > "$1.red" || return 1
  awk -v t="$2" '{ s = t "/"; while ((i = index($0, s)) > 0) $0 = substr($0, 1, i - 1) substr($0, i + length(s))
                   n = length(t); if (length($0) >= n && substr($0, length($0) - n + 1) == t) $0 = substr($0, 1, length($0) - n) "."
                   print }' "$1.red" > "$1.cut" || return 1
  LC_ALL=C sort -u "$1.cut" > "$1.norm"
}

# base_lints_tip_reds <tip.out> <tip tree> <base.out> <base tree>: rc 0 when EVERY pack the tip's guard run called FAIL has its own
# "OK -- <same pack>" line in the base's run. The base run is "unlinted" as a whole when it also warned about a file it could not lint
# (a loose template); that must not hide that the pack the tip broke was linted green there, and a green pack elsewhere must not
# vouch for a pack the base never had. vazio → nenhuma linha FAIL no tip: rc 1 (nada a cobrir, nao-consegui-medir); falhou/ilegível →
# grep não lê o arquivo, não acha a linha OK: rc 1. The lines are matched whole and carry the scratch path, which the branch cannot know.
base_lints_tip_reds() {
  local p="" rel="" n=0 g="template-fragment-lint-guard:"
  while IFS= read -r p; do
    rel="${p#"$2"}"; n=$((n + 1))
    grep -F -x -q -e "$g OK -- $4$rel" "$3" 2>/dev/null || grep -F -x -q -e "$g OK (only known lint-context artifacts) -- $4$rel" "$3" 2>/dev/null || return 1
  done < <(sed -n "s/^$g FAIL -- //p" "$1" 2>/dev/null)
  [ "$n" -gt 0 ]
}

step_2b() {
  local cr="" cls="" bcr="" ccls=""
  [ -r "$HQ_DIR/packs/town-deltas/assets/template-fragment-lint-guard.sh" ] || emit nao-consegui-medir ferramenta-ilegivel
  tool_altered "$ASSETS_REL/template-fragment-lint-guard.sh" && emit nao-consegui-medir ferramenta-alterada-no-diff
  # The guard exits 0 with only a WARNING when gc is absent, and fails on every report when jq is: neither may read as a verdict.
  command -v gc >/dev/null 2>&1 || emit nao-consegui-medir sem-gc
  command -v jq >/dev/null 2>&1 || emit nao-consegui-medir sem-jq
  WANT=tmpl
  extract "$tip" "$SCRATCH/tip" || emit nao-consegui-medir extracao-tip
  cr="$(run_tmpl "$SCRATCH/tip" "$SCRATCH/tip.out" "$SCRATCH/hits.nl")"; cls="${cr%% *}"; TIPC="$cls"; RC="${cr##* }"
  # vazio → detalhe vazio; falhou/ilegível → detalhe vazio (the verdict line alone still says what was measured)
  DETAIL="$(cap "$(cat "$SCRATCH/tip.out")")"
  case "$cls" in
    (green) DETAIL=""; ok_or_special parse-verde-no-tip ;;
    (red) ;;
    (unlinted) emit nao-consegui-medir lint-nao-rodou-no-tip ;;
    (*) DETAIL=""; emit nao-consegui-medir parse-inconclusivo-tip ;;
  esac
  # Positive control: a plain pack must lint green here. If it does not (gc cannot lint at all, jq breaks the report) every
  # tree reads red, and "red on the base too" would be debito-previo for good: said out loud instead.
  mkdir -p "$SCRATCH/ctl/agents/ctl" || { DETAIL=""; emit nao-consegui-medir sem-controle; }
  printf '[pack]\nname = "ctl"\nschema = 2\n' > "$SCRATCH/ctl/pack.toml"
  printf 'plain text.\n' > "$SCRATCH/ctl/agents/ctl/prompt.template.md"
  printf 'agents/ctl/prompt.template.md\n' > "$SCRATCH/ctl.nl"
  cr="$(run_tmpl "$SCRATCH/ctl" "$SCRATCH/ctl.out" "$SCRATCH/ctl.nl")"; ccls="${cr%% *}"
  # vazio → detalhe vazio, e a classe do controle já não era green; falhou/ilegível → detalhe vazio, o mesmo nao-consegui-medir
  case "$ccls" in
    (green) ;;
    (unlinted) DETAIL="$(cap "$(cat "$SCRATCH/ctl.out")")"; emit nao-consegui-medir gc-lint-controle-nao-rodou ;;
    (*) DETAIL="$(cap "$(cat "$SCRATCH/ctl.out")")"; emit nao-consegui-medir gc-lint-controle-vermelho ;;
  esac
  extract "$base" "$SCRATCH/base" || { DETAIL=""; emit nao-consegui-medir extracao-base; }
  bcr="$(run_tmpl "$SCRATCH/base" "$SCRATCH/base.out" "$SCRATCH/hits.nl")"; BASEC="${bcr%% *}"
  case "$BASEC" in
    (green) emit fail parse-vermelho-no-tip-e-verde-na-base ;;
    # Red on the base too is not yet "main's debt": only a finding line of the tip that the base's run lacks is this diff's (a pack the
    # base linted green, or one more error in a pack that was already red), so main's one break cannot carry a second. A comparison
    # that did not run is unmeasured, never "no new break".
    (red) tmpl_red_lines "$SCRATCH/tip.out" "$SCRATCH/tip" && tmpl_red_lines "$SCRATCH/base.out" "$SCRATCH/base" \
            && LC_ALL=C comm -23 "$SCRATCH/tip.out.norm" "$SCRATCH/base.out.norm" > "$SCRATCH/tmpl.new" || { DETAIL=""; emit nao-consegui-medir parse-linhas-ilegiveis; }
          if [ -s "$SCRATCH/tmpl.new" ]; then DETAIL="$(cap "$(cat "$SCRATCH/tmpl.new")")"; emit fail parse-vermelho-novo-no-tip; fi
          emit debito-previo parse-vermelho-na-base-tambem ;;
    (unlinted) if base_lints_tip_reds "$SCRATCH/tip.out" "$SCRATCH/tip" "$SCRATCH/base.out" "$SCRATCH/base"; then BASEC=green; emit fail parse-vermelho-no-tip-e-verde-na-base; fi
               DETAIL="$(cap "$(cat "$SCRATCH/base.out")")"; emit nao-consegui-medir lint-nao-rodou-na-base ;;
    (*) DETAIL=""; emit nao-consegui-medir parse-inconclusivo-base ;;
  esac
}

main() {
  rig="${2-}"; base="${3-}"; tip="${4-}"; bead="${5-}"
  case "$STEP" in (2b|2c|2d|2e|2f|2g) ;; (*) emit nao-consegui-medir passo-invalido ;; esac
  if [ -z "$rig" ] || [ -z "$base" ] || [ -z "$tip" ]; then emit nao-consegui-medir entrada-vazia; fi
  # The shas go into `git diff <base>..<tip>`: anything that is not hex (--output=FILE would be read as an option) is refused.
  case "$base$tip" in (*[!0-9a-fA-F]*) emit nao-consegui-medir entrada-invalida ;; esac
  # vazio/falhou → rig que não é repositório git (ou git ausente): nao-consegui-medir, nunca "nada a medir"
  TOP="$(git -C "$rig" rev-parse --show-toplevel 2>/dev/null)" || TOP=""
  if [ -z "$TOP" ] || [ ! -d "$TOP" ]; then emit nao-consegui-medir sem-toplevel; fi
  SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/ghc.XXXXXX" 2>/dev/null)" || SCRATCH=""
  if [ -z "$SCRATCH" ]; then emit nao-consegui-medir sem-scratch; fi
  # The tools print the tree's path back (2d's red lines), and macOS names a TMPDIR with a trailing slash under /var, a link to
  # /private/var: the physical path is the one form they cannot rewrite. vazio/falhou → cd or pwd failed: unmeasured, and the EXIT
  # trap still removes the dir, because SCRATCH still holds the name mktemp gave
  REAL="$(cd "$SCRATCH" 2>/dev/null && pwd -P)" || REAL=""
  if [ -z "$REAL" ]; then emit nao-consegui-medir sem-scratch; fi
  SCRATCH="$REAL"
  # vazio → o diff foi lido e está vazio = zero MEDIDO (nao-se-aplica); falhou (sha desconhecido, objeto ausente) → diff-falhou, nunca zero
  git -C "$TOP" diff -z --name-only --no-renames "${base}..${tip}" > "$SCRATCH/all" 2>/dev/null || emit nao-consegui-medir diff-falhou
  git -C "$TOP" diff -z --name-only --no-renames --diff-filter=ACMR "${base}..${tip}" > "$SCRATCH/live" 2>/dev/null || emit nao-consegui-medir diff-falhou
  tr '\0' '\n' < "$SCRATCH/all" > "$SCRATCH/all.nl"; tr '\0' '\n' < "$SCRATCH/live" > "$SCRATCH/live.nl"
  # vazio/falhou → lista vazia: nenhum link conta como "alterado", o extract os pula e conta, e um veredito limpo vira nao-consegui-medir
  CHANGED_ALL=$'\n'"$(<"$SCRATCH/all.nl")"$'\n'
  case "$STEP" in
    (2b) grep -E '(^|/)template-fragments/|(^|/)prompts/shared/|\.template\.md$|\.md\.tmpl$|(^|/)pack\.toml$' "$SCRATCH/all.nl" > "$SCRATCH/hits.nl" ;;
    (2c) grep -i '\.md$' "$SCRATCH/live.nl" > "$SCRATCH/hits.nl" ;;
    (2d) grep -E "^[.]gascity-gastown-hq/(agents/[^/]+/prompt[.]template[.]md|city[.]toml|packs/town-deltas/(template-fragments/town-deltas[.]template[.]md|assets/(e12-arms[.]sh|e12-crew-doctrine[.]sh|claude-overlays/pool-roles[.]json)))\$" "$SCRATCH/all.nl" > "$SCRATCH/hits.nl" ;;
    (2e|2f) cp "$SCRATCH/all.nl" "$SCRATCH/hits.nl" ;;
    (2g) grep -E '(^|/)(test_[^/]*|[^/]*_test)[.]py$' "$SCRATCH/all.nl" > "$SCRATCH/hits.nl" ;;
  esac
  if [ ! -s "$SCRATCH/hits.nl" ]; then emit nao-se-aplica diff-sem-entradas-do-passo; fi
  pick_tools
  if [ -z "$PY" ]; then emit nao-consegui-medir sem-python; fi
  if [ -z "$TBIN" ]; then emit nao-consegui-medir sem-timeout; fi
  "step_$STEP"
}

main "$@"
