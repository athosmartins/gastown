#!/usr/bin/env bash
# story-delivery.selftest.sh — prove the ga-266z8 task-reconciler merge-verification
# guard in isolation, with NO live Dolt/gc/launchd and NO network.
#
# Sources story-delivery.sh in lib-only mode for the REAL functions (one source
# of truth, no copy-drift), unit-tests the pure verdict decision across every
# branch, then runs a real-git integration test for the content-check helper
# (commit-subject scan with conventional-commit-scope discrimination). Exit 0
# iff every assertion holds.
#
# Covers the ga-266z8 DoD:
#   1. A non-story bead with gate:passed but NO commit scoped to it in
#      origin/<default_branch> is NOT closed by the sweep (verdict = keep).
#   2. A bead carrying BOTH gate:passed and gate:needs-fix/gate:failed is NOT
#      closed, regardless of merge state (contradiction guard wins).
#   3. A genuinely-merged bead (a real commit scoped to its id exists in the
#      ref's history) still closes normally (no regression).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SELF_DIR/selftest-fail-closed.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-fail-closed.lib.sh" >&2; exit 2; }
SCRIPT="$SELF_DIR/story-delivery.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
rc0() { if "$@" >/dev/null 2>&1; then ok "rc0: $*"; else bad "expected rc0: $*"; fi; }
rc1() { if "$@" >/dev/null 2>&1; then bad "expected non-zero: $*"; else ok "rc!=0: $*"; fi; }

# ── 0. bash -n clean ─────────────────────────────────────────────────────────
echo "── 0. bash -n (syntax) ──"
if bash -n "$SCRIPT" 2>/tmp/story-delivery-selftest-syntax.$$; then
  ok "bash -n $SCRIPT"
else
  bad "bash -n $SCRIPT: $(cat /tmp/story-delivery-selftest-syntax.$$)"
fi
rm -f /tmp/story-delivery-selftest-syntax.$$

# ── Load the REAL functions (lib-only = no live sweep) ──────────────────────
STORY_DELIVERY_LIB_ONLY=1 source "$SCRIPT" \
  || { echo "FATAL: could not source story-delivery.sh in lib-only mode"; exit 1; }
for fn in rig_gitdir git_in token_bounded subject_impl_scopes_bead \
          scan_commit_subject_for_bead task_reconciler_verdict \
          task_reconciler_failed_sha_resolved \
          extract_gate_merge_info derive_rig_from_comments story_merge_verdict \
          gate_delivery_looks_partial task_reconciler_is_partial \
          refino_criteria_status_line task_reconciler_gate_passed_too_fresh \
          age_minutes_of task_gate_passed_age_anchor task_bead_last_event_at task_max_acts_from; do
  type "$fn" >/dev/null 2>&1 || { echo "FATAL: $fn not defined by story-delivery.sh"; exit 1; }
done

# ── 1. task_reconciler_verdict — pure decision, every branch ────────────────
# Args: <is_contradicted> <is_merge_verified>
echo "── 1. task_reconciler_verdict (pure verdict) ──"
eq "DoD#1: unverified, not contradicted → keep (never trust label alone)" \
   "$(task_reconciler_verdict 0 0)" "keep:merge-not-verified"
eq "DoD#2: contradicted, unverified → keep (contradiction guard, never guess)" \
   "$(task_reconciler_verdict 1 0)" "keep:contradicted-by-gate-failed-or-needs-fix"
# ga-tuk26: this assertion used to read "contradicted EVEN IF merge-verified →
# keep (contradiction wins)" — i.e. is_merge_verified was IGNORED once
# contradicted. That input combination was UNREACHABLE from the real call
# site at the time (it hard-coded is_merge_verified=0 whenever contradicted,
# never even running the check — the exact bug ga-tuk26 fixes), so this test
# could assert a verdict the live code could never actually need. Now that
# the caller always verifies, a contradicted bead that IS independently
# proven merged must resolve, not stay stuck forever on a stale label — see
# ga-tuk26 (measured live 6x in one night: wa-6cx36, wa-8ok7u, ga-dnc2m,
# wa-3xd3w, wa-ze2u1, wa-iochp). DoD#2's actual invariant — never trust the
# label pair alone, in EITHER direction — is what the line above (unverified
# → keep, unconditionally) and section 4's real-git e2e case below continue
# to prove; this line specifically now proves the OPPOSITE direction: verified
# → resolves, with a distinct verdict string so the caller knows to also
# clear the stale labels.
eq "ga-tuk26: contradicted BUT independently merge-verified → close (proven stale, not guessed)" \
   "$(task_reconciler_verdict 1 1)" "close:contradicted-but-commit-verified-in-origin-main"
eq "DoD#3: verified, not contradicted → close (no regression on real merges)" \
   "$(task_reconciler_verdict 0 1)" "close:commit-in-origin-main"
eq "verb-only check: unverified is keep"     "$(task_reconciler_verdict 0 0 | cut -d: -f1)" "keep"
eq "verb-only check: contradicted is keep"   "$(task_reconciler_verdict 1 0 | cut -d: -f1)" "keep"
eq "verb-only check: verified is close"      "$(task_reconciler_verdict 0 1 | cut -d: -f1)" "close"

# ── 2. rig_gitdir — container vs self-repo detection ────────────────────────
echo "── 2. rig_gitdir (container vs self-repo) ──"
TMPROOT=$(mktemp -d)
# FAIL CLOSED (ga-f31s7p, lib from ga-avma7j): a run that aborts before its summary must exit
# non-zero. Under /bin/bash 3.2 the bare `trap '...' EXIT` this file used to have turned an
# abort (set -u) into exit 0 with no FAIL line. Proof: selftest-fail-closed-retrofit.selftest.sh.
selftest_cleanup() { rm -rf "$TMPROOT"; }
selftest_fail_closed_arm selftest_cleanup

SELFREPO="$TMPROOT/self-repo"
mkdir -p "$SELFREPO"
PAIR=$(rig_gitdir "$SELFREPO")
eq "self-repo gdir"      "${PAIR%$'\t'*}" "$SELFREPO"
eq "self-repo container" "${PAIR#*$'\t'}" "0"

CONTAINERREPO="$TMPROOT/container-repo"
mkdir -p "$CONTAINERREPO/.repo.git"
PAIR=$(rig_gitdir "$CONTAINERREPO")
eq "container gdir"      "${PAIR%$'\t'*}" "$CONTAINERREPO/.repo.git"
eq "container flag"      "${PAIR#*$'\t'}" "1"

# ── 2b. token_bounded / subject_impl_scopes_bead — hierarchical ids (ga-ewy82a2) ──
# Irmão 2 de ga-61i9j5y. Incidente de origem (merged-bead-janitor, 31/10): wa-qrki7a.3 foi
# auto-fechada 2x com o commit 500fc9f07 da irmã wa-qrki7a.1, porque o id do ÉPICO (wa-qrki7a)
# "casava" o cabeçalho fix(wa-qrki7a.1): — "." contava como fronteira de token. Esta cópia de
# token_bounded (story-delivery.sh) tinha o mesmo buraco: o reconciler de task lia o commit de
# uma descendente como "merge verificado" do ancestral (épico↔filha, filha .1↔neta .1.2).
# Um id filho é "<pai>.<n>"; um "." seguido de alfanumérico CONTINUA o id, só ponto final de
# frase é fronteira. Quais asserções REPROVAM no código antigo (pegam o bug) e quais só
# guardam contra regressão está marcado em cada bloco.
echo "── 2b. token_bounded / subject_impl_scopes_bead (hierarchical ids, ga-ewy82a2) ──"
# PEGA O BUG (reprova no código antigo): id ancestral contra o cabeçalho de uma descendente.
rc1 token_bounded "wa-qrki7a"   "fix(wa-qrki7a.1): gate ga-bph1tej aprova a fatia 1"
rc1 token_bounded "wa-qrki7a"   "fix(wa-qrki7a.3): outra filha"
rc1 token_bounded "wa-qrki7a"   "wa-qrki7a.1.2: neto"
rc1 token_bounded "wa-qrki7a.1" "fix(wa-qrki7a.1.2): neta"
# GUARDA DE REGRESSÃO (já passava antes; não pode quebrar): id mais curto/irmão não casa
# o commit de outro id — .3 vs .1 (irmã) e .1 vs .10 (alfanumérico continua o id).
rc1 token_bounded "wa-qrki7a.3" "fix(wa-qrki7a.1): irmã"
rc1 token_bounded "wa-qrki7a.1" "fix(wa-qrki7a.10): décima filha"
# Aterrissagens genuínas continuam reconhecidas (sem regressão).
rc0 token_bounded "wa-qrki7a.1" "fix(wa-qrki7a.1): gate ga-bph1tej aprova a fatia 1"
rc0 token_bounded "wa-qrki7a"   "fix(wa-qrki7a): o épico em si"
rc0 token_bounded "wa-qrki7a.1" "feat(area/wa-qrki7a.1): caminho com id pontilhado"
rc0 token_bounded "wa-qrki7a.1" "wa-qrki7a.1: lead nu"
# Ponto final de FRASE é fronteira (id no fim da frase), com ou sem texto depois.
rc0 token_bounded "wa-qrki7a"   "closes wa-qrki7a."
rc0 token_bounded "wa-qrki7a"   "closes wa-qrki7a. Next sentence"
rc0 token_bounded "wa-qrki7a.1" "see wa-qrki7a.1, then wa-qrki7a.2"
# Pontos do id são LITERAIS: "ga-abc.1" não casa "ga-abcX1".
rc1 token_bounded "ga-abc.1"    "fix(ga-abcX1): outro id"
# vazio → sem casamento; falhou/ilegível (id que não vira regex sã) → sem casamento.
# O regex antigo com id vazio casava quase qualquer cabeçalho: "fix(): x" fechava bead.
rc1 token_bounded ""            "fix(): x"
rc1 token_bounded ""            "qualquer texto"
# Texto vazio nunca casa um id real.
rc1 token_bounded "wa-qrki7a"   ""
# Id que não é id de bead (metacaractere de regex) nunca vira regex: sem casamento.
rc1 token_bounded 'ga-.*'       "fix(ga-anything): x"
rc1 token_bounded 'ga-a|b'      "fix(b): x"
# O discriminador de escopo herda a leitura inteira do id.
rc1 subject_impl_scopes_bead "fix(wa-qrki7a.1): gate ga-bph1tej" "wa-qrki7a"
rc1 subject_impl_scopes_bead "feat(area/wa-qrki7a.1): x"          "wa-qrki7a"
rc1 subject_impl_scopes_bead "wa-qrki7a.1: x"                     "wa-qrki7a"
rc1 subject_impl_scopes_bead "fix(wa-qrki7a.1): x"                "wa-qrki7a.3"
rc0 subject_impl_scopes_bead "fix(wa-qrki7a.1): x"                "wa-qrki7a.1"
rc0 subject_impl_scopes_bead "feat(area/wa-qrki7a.1): x"          "wa-qrki7a.1"
rc0 subject_impl_scopes_bead "fix bug wa-qrki7a.1: x"             "wa-qrki7a.1"
rc0 subject_impl_scopes_bead "Merge crew/x/wa-qrki7a.1: x"        "wa-qrki7a.1"
rc0 subject_impl_scopes_bead "fix(wa-qrki7a): x"                  "wa-qrki7a"

# ── 3. scan_commit_subject_for_bead — real-git integration (content check) ──
# Build a throwaway git repo with a real merge history so the DoD's "branch is
# an ancestor" and "no commit landed" scenarios are proven against real git,
# not simulated booleans.
echo "── 3. scan_commit_subject_for_bead (real-git content check) ──"
REPO="$TMPROOT/repo.git"
git init -q --bare "$REPO"
WORK="$TMPROOT/work"
git clone -q "$REPO" "$WORK"
git -C "$WORK" config user.email "test@example.com"
git -C "$WORK" config user.name "Test"
git -C "$WORK" checkout -q -b main
echo "seed" > "$WORK/seed.txt"
git -C "$WORK" add seed.txt
git -C "$WORK" commit -q -m "chore: seed repo"

# DoD#3 fixture: a genuinely-merged bead — a commit whose SUBJECT SCOPE is the
# bead id lands on main.
echo "fix1" > "$WORK/fix1.txt"
git -C "$WORK" add fix1.txt
git -C "$WORK" commit -q -m "fix(ga-266z8-merged): implements the fix for ga-266z8-merged"

# DoD#1 fixture (negative control): a commit exists that MENTIONS a different
# bead id only as trailing context, never as the implementing scope — must NOT
# count as merged (this is exactly the wa-iy9s8 false-positive class the
# subject-scope discriminator prevents).
echo "fix2" > "$WORK/fix2.txt"
git -C "$WORK" add fix2.txt
git -C "$WORK" commit -q -m "fix(unrelated): tweak unrelated area (ga-266z8-context-only)"

# ga-ewy82a2 fixtures — the 31/10 wa-qrki7a incident, in real git. Épico wa-qrki7a; só as
# filhas .1 e .10 pousaram na main (a .3 NÃO pousou). Antes do conserto, o id do ÉPICO casava
# o cabeçalho de .1 (o "." era fronteira) e o reconciler daria "merge verificado" ao épico sem
# que nada dele estivesse no ar. A .10 vem DEPOIS da .1 para provar que o laço continua
# depois de rejeitar o commit da .10 ao procurar a .1 (git log vai do mais novo ao mais velho).
echo "c1" > "$WORK/child1.txt"
git -C "$WORK" add child1.txt
git -C "$WORK" commit -q -m "fix(wa-qrki7a.1): gate ga-bph1tej aprova a fatia 1"
echo "c10" > "$WORK/child10.txt"
git -C "$WORK" add child10.txt
git -C "$WORK" commit -q -m "fix(wa-qrki7a.10): décima filha"

git -C "$WORK" push -q origin main

BARE_PAIR=$(rig_gitdir "$REPO")
BARE_GDIR="${BARE_PAIR%$'\t'*}"
BARE_CONTAINER="${BARE_PAIR#*$'\t'}"

rc0 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-merged"
rc1 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-context-only"
rc1 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-never-landed"
rc1 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "no-such-ref" "ga-266z8-merged"

FOUND_SHA=$(scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-merged" 2>/dev/null || true)
if [ -n "$FOUND_SHA" ]; then ok "scan prints a sha for the merged bead ($FOUND_SHA)"; else bad "scan printed no sha for the merged bead"; fi

# ga-ewy82a2: id hierárquico lido inteiro — o ancestral não empresta o merge da descendente.
rc1 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "wa-qrki7a"     # PEGA O BUG: épico, só filhas pousaram
rc1 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "wa-qrki7a.3"   # guarda de regressão: irmã .1 pousou, a .3 não
rc0 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "wa-qrki7a.1"   # guarda de regressão: aterrissagem genuína
rc0 scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "wa-qrki7a.10"
CHILD1_SHA=$(scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "wa-qrki7a.1" 2>/dev/null || true)
CHILD1_SUBJ=$(git -C "$WORK" log -1 --format='%s' "$CHILD1_SHA" 2>/dev/null || true)
case "$CHILD1_SUBJ" in
  "fix(wa-qrki7a.1): "*) ok "scan de wa-qrki7a.1 devolve o commit da .1, não o da .10 ($CHILD1_SHA)" ;;
  *) bad "scan de wa-qrki7a.1 devolveu o commit errado: sha=[$CHILD1_SHA] subject=[$CHILD1_SUBJ]" ;;
esac

# ── 4. End-to-end: verdict wiring matches the real content-check outcome ────
echo "── 4. End-to-end verdict wiring ──"
if scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-merged" >/dev/null 2>&1; then
  MERGED_VERIFIED=1
else
  MERGED_VERIFIED=0
fi
eq "DoD#3 e2e: real merged bead → close verdict" \
   "$(task_reconciler_verdict 0 "$MERGED_VERIFIED")" "close:commit-in-origin-main"

if scan_commit_subject_for_bead "$BARE_GDIR" "$BARE_CONTAINER" "main" "ga-266z8-never-landed" >/dev/null 2>&1; then
  UNMERGED_VERIFIED=1
else
  UNMERGED_VERIFIED=0
fi
eq "DoD#1 e2e: never-landed bead → keep verdict (not closed)" \
   "$(task_reconciler_verdict 0 "$UNMERGED_VERIFIED")" "keep:merge-not-verified"

# A bead that DID land (by content, proven against the REAL git repo built in
# section 3 — not a synthetic boolean) but ALSO carries gate:needs-fix used to
# stay kept forever (DoD#2) regardless of that proof — the exact ga-tuk26 bug:
# a contradicted bead could never earn independent evidence because the real
# call site never even ran scan_commit_subject_for_bead for it. ga-tuk26 fixes
# the call site (always verifies now) and this function (trusts real proof
# over a stale label) together; this e2e case is the sibling of DoD#3's
# real-git close case just above, now proving the contradiction-resolution
# path against real git history instead of a synthetic MERGED_VERIFIED=1.
eq "ga-tuk26 e2e: merged bead (real git) contradicted by gate:needs-fix → close, not stuck forever" \
   "$(task_reconciler_verdict 1 "$MERGED_VERIFIED")" "close:contradicted-but-commit-verified-in-origin-main"

# ── 5. extract_gate_merge_info — gate-comment parsing (ga-mmdm2) ────────────
# gate:passed is a LABEL; the sha it actually merged lives only in the gate
# dispatcher's own comment text ("merged to <rig>/<branch> (sha=<sha>)",
# quality-gate-dispatcher.sh's PASSED comment). This is the STORY-path analog
# of scan_commit_subject_for_bead above — content, not label, decides.
echo "── 5. extract_gate_merge_info (gate-comment parsing) ──"
REAL_COMMENT="Quality gate PASSED. Branch fix/ga-mmdm2-x merged to gascity/main (sha=b97b13384330605cc2dbc81abbd2d518f7e380ae) via autonomous dispatcher (gate_run=ga-wisp-bt5lw8)."
INFO=$(extract_gate_merge_info "$REAL_COMMENT")
eq "real gate comment: rig/branch" "${INFO%%$'\t'*}" "gascity/main"
eq "real gate comment: sha"        "${INFO#*$'\t'}"  "b97b13384330605cc2dbc81abbd2d518f7e380ae"

# Multiple gate cycles (fix-attempt retries) accumulate comments — only the
# MOST RECENT merge is authoritative; must pick the LAST match, not the first.
MULTI_COMMENT="Quality gate PASSED. Branch fix/ga-x-attempt1 merged to gascity/main (sha=1111111111111111111111111111111111111111) via autonomous dispatcher (gate_run=ga-wisp-aaa).
Quality gate PASSED. Branch fix/ga-x-attempt2 merged to gascity/main (sha=2222222222222222222222222222222222222222) via autonomous dispatcher (gate_run=ga-wisp-bbb)."
INFO=$(extract_gate_merge_info "$MULTI_COMMENT")
eq "multiple merge comments: picks the LAST (most recent) sha" "${INFO#*$'\t'}" "2222222222222222222222222222222222222222"

# No merge comment at all (never merged, or gate:passed set some other way) —
# ga-mmdm2 control #2: this is NOT skip-the-check, it is evidence of no merge.
rc1 extract_gate_merge_info "Quality gate PASSED. Branch fix/x could not determine rig automatically."
rc1 extract_gate_merge_info ""

# ── ga-fic5d: A LINHA QUEBRADA — o caso que deixou o bug passar por aqui ──────
# Todos os fixtures acima são de UMA LINHA SÓ, e por isso passavam mesmo com o
# defeito presente. Em produção o comentário do gate é longo, e `bd comments`
# (o canal que story-delivery usava para lê-lo) quebra o texto em ~80 colunas —
# a quebra caía exatamente entre "merged to" e "<rig>/<branch> (sha=…)", então
# o regex NUNCA casava e toda entrega travava com "no gate merge comment found".
#
# Este teste fixa as DUAS metades do contrato:
#   (a) com a quebra, extract_gate_merge_info NÃO deve inventar um resultado —
#       falha honesta é correta, a função só vê o texto que recebe;
#   (b) e é por isso que o CHAMADOR tem de ler por --json (não formatado). O
#       guard de fonte abaixo prova que ele lê.
BROKEN_COMMENT="Quality gate PASSED. Branch crew/oracle/wa-8ok7u merged to
whatsapp_automation/main (sha=fc40e581f79635ad5f0e33c76a51a7438ade7743) via autonomous gate."
rc1 extract_gate_merge_info "$BROKEN_COMMENT"

# A mesma linha ÍNTEGRA (como o --json entrega) tem de casar — senão o conserto
# não serviu de nada.
WHOLE_COMMENT="Quality gate PASSED. Branch crew/oracle/wa-8ok7u merged to whatsapp_automation/main (sha=fc40e581f79635ad5f0e33c76a51a7438ade7743) via autonomous gate."
INFO=$(extract_gate_merge_info "$WHOLE_COMMENT")
eq "linha íntegra (via --json): rig/branch" "${INFO%%$'\t'*}" "whatsapp_automation/main"
eq "linha íntegra (via --json): sha"        "${INFO#*$'\t'}"  "fc40e581f79635ad5f0e33c76a51a7438ade7743"

# DRIFT-GUARD: o chamador precisa continuar lendo por um canal NÃO formatado.
# Se alguém voltar a alimentar extract_gate_merge_info com `bd comments`, o bug
# ressurge inteiro e silenciosamente — nenhum teste de unidade acima o pegaria.
if grep -qE 'STORY_COMMENTS_TEXT=\$\(bd -C "\$STORY_STORE" show .* --json --include-comments' "$SCRIPT" 2>/dev/null; then
  ok "merge-verification lê comentários por --json (não pelo formatado)"
else
  bad "merge-verification NÃO lê por --json — o bug ga-fic5d ressuscitou (bd comments quebra a linha)"
fi

# SEGUNDO sítio, achado varrendo o idioma e não o sintoma: a derivação do RIG
# ("merged to <rig>/main") lia pelo mesmo canal formatado. Com a quebra caindo no
# "merged to", RIG saía vazio e a entrega falhava ANTES da verificação de merge —
# um modo de falha diferente, mesma causa. Guardar os dois separadamente: consertar
# um e deixar o outro foi exatamente como este bug sobreviveu ao primeiro passe.
if grep -qE '_SD_COMMENTS=\$\(bd -C "\$STORY_STORE" show .* --json --include-comments' "$SCRIPT" 2>/dev/null; then
  ok "derivação do RIG lê comentários por --json (não pelo formatado)"
else
  bad "derivação do RIG NÃO lê por --json — segundo sítio do ga-fic5d regrediu"
fi

# E os fallbacks para o canal formatado DEVEM continuar existindo: se o JSON
# render vazio (bd antigo, jq ausente, Dolt fora), o pior caso tem de ser o bug
# conhecido — nunca um resultado vazio silencioso por um caminho novo.
if [ "$(grep -c 'comments "\$STORY_ID" 2>/dev/null || echo ""' "$SCRIPT" 2>/dev/null)" -ge 2 ]; then
  ok "ambos os sítios mantêm fallback explícito para o canal formatado"
else
  bad "fallback para o canal formatado sumiu — falha do JSON viraria vazio silencioso"
fi

# A "merged to X/Y" mention that ISN'T immediately followed by "(sha=...)"
# must not false-positive — e.g. a comment discussing gate-sha-failed (the sha
# that FAILED, not what merged) in prose near an unrelated "merged to" phrase.
rc1 extract_gate_merge_info "The bug ga-sb11i.2 has gate-sha-failed:8b612cf5eb42875c8080b65778d98c6ac64c5180 on a branch that never merged to gascity/main; sha=8b612cf5e is what FAILED, not what merged."

# ── 5b. derive_rig_from_comments — rig-from-remote-name regression (ga-aqqj0) ─
# Step 2 of the STORY delivery loop used to derive RIG from a SECOND, looser,
# independently-drifted regex ("merged to [a-z_]+/main" + `head -1` over ALL
# comment text) instead of delegating to extract_gate_merge_info above. That
# regex had no "(sha=...)" anchor, so it also matched incidental HUMAN PROSE
# that merely quoted a gate comment — and `head -1` (first match anywhere in
# the story's history) let that earlier, incidental match shadow a later,
# real, well-formed dispatcher comment naming the actual rig.
#
# Live shape (ga-dv2gk): a Mayor comment narrating what a DIFFERENT bot
# (merged-bead-janitor) had written quoted 'code merged to origin/main —
# commit-in-origin-main [...]' — "origin" is the git REMOTE name, never a
# rig — and that quote arrived chronologically BEFORE the real gate-
# dispatcher's "merged to gascity/main (sha=...)" comment. Under the old
# regex+head-1, RIG resolved to "origin"; no runbook entry for it will ever
# exist, so delivery HALTED every ~5min sweep forever (18 identical "no
# deploy_cmd for rig 'origin'" comments in 1h, even though the story's real
# fix was already merged to gascity's actual main).
#
# Verified empirically before this fix (not just reasoned about): feeding
# REALISTIC_HISTORY below through the OLD inline logic
# (`grep -oE "merged to [a-z_]+/main" | head -1`, verbatim from the pre-fix
# script) resolves RIG to "origin" — the exact bug. This section pins the
# FIXED behavior so that regression can never silently return.
echo "── 5b. derive_rig_from_comments (rig-from-remote-name regression, ga-aqqj0) ──"

# The false-positive shape alone: prose QUOTING a gate comment, with no
# "(sha=...)" immediately after "origin/main". extract_gate_merge_info's own
# sha anchor already refuses this — derive_rig_from_comments must inherit
# that refusal (it delegates entirely, not a parallel regex).
FALSE_POSITIVE_PROSE='REABERTA — o fechamento foi FALSO. O que aconteceu: as 20:06 o merged-bead-janitor fechou esta bead citando "code merged to origin/main — commit-in-origin-main [a43d1a267]".'
rc1 derive_rig_from_comments "$FALSE_POSITIVE_PROSE"

# The real-world sequence: false-positive-shaped prose FIRST (chronologically
# earlier), a REAL well-formed gate-dispatcher comment SECOND — reproducing
# ga-dv2gk's own comment order. The old head-1 regex picks the FIRST match
# (the quoted "origin", proven above); the fix must pick the rig from the
# LAST (real, authoritative, sha-anchored) match instead.
REALISTIC_HISTORY="$FALSE_POSITIVE_PROSE
Quality gate PASSED. Branch fix/ga-dv2gk-r4-loop merged to gascity/main (sha=69f30ad796c47067d580b525b09d99e96b6e2004) via autonomous dispatcher (gate_run=ga-oghk2)."
eq "ga-dv2gk shape: derives the REAL rig, never the quoted remote name" \
   "$(derive_rig_from_comments "$REALISTIC_HISTORY")" "gascity"

# Sanity: a clean single well-formed comment still resolves correctly (no
# regression on the common, non-adversarial case).
eq "clean gate comment: derives rig" \
   "$(derive_rig_from_comments "$REAL_COMMENT")" "gascity"

# No merge comment at all → rc1, same fail-closed contract as
# extract_gate_merge_info (never guess a rig from nothing).
rc1 derive_rig_from_comments ""
rc1 derive_rig_from_comments "Quality gate PASSED. Branch fix/x could not determine rig automatically."

# DRIFT-GUARDS: guard the CALL SITE too, not just the function — this is the
# exact class of regression this bug fixed (a correct helper existed
# already, extract_gate_merge_info, but Step 2 didn't call it). A future edit
# could silently reintroduce the old, looser parser inline even if this
# function keeps working correctly in isolation.
if grep -qE 'RIG=\$\(derive_rig_from_comments "\$_SD_COMMENTS"\)' "$SCRIPT" 2>/dev/null; then
  ok "Step 2 rig-from-comment fallback calls derive_rig_from_comments (ga-aqqj0)"
else
  bad "Step 2 no longer calls derive_rig_from_comments — the ga-aqqj0 rig-from-remote-name bug may have regressed"
fi
# Strip comment-only lines first — this very section's own explanatory
# comments quote the old pattern verbatim (so a reader can see what changed),
# which would otherwise make this guard permanently fail against itself.
# Only EXECUTABLE code containing the old pattern is a real regression.
if grep -vE '^\s*#' "$SCRIPT" 2>/dev/null | grep -E 'grep -oE "merged to \[a-z_\]\+/main"' >/dev/null; then
  bad "the old ad hoc \"merged to [a-z_]+/main\" (no sha anchor, head -1) regex is back as LIVE CODE in story-delivery.sh — this IS the ga-aqqj0 bug"
else
  ok "the old ad hoc rig-from-comment regex is gone from live code"
fi

# ── 6. story_merge_verdict — real-git ancestor check (ga-mmdm2) ─────────────
echo "── 6. story_merge_verdict (real-git ancestor check) ──"
# Extend the section-3 fixture with a side branch: a real commit that lands in
# the SAME repo but is never merged to main — the exact ga-sb11i.2 shape
# (commit exists, gate said "merged", but main never received it).
git -C "$WORK" checkout -q -b side-branch main
echo "side" > "$WORK/side.txt"
git -C "$WORK" add side.txt
git -C "$WORK" commit -q -m "chore: side commit never merged to main"
SIDE_SHA=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" push -q origin side-branch
git -C "$WORK" checkout -q main

eq "verdict: sha IS ancestor of main → verified" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$FOUND_SHA")" "verified"
rc0 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$FOUND_SHA"

eq "verdict: sha exists but NOT ancestor of main (side-branch only) → not-ancestor" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SIDE_SHA")" "not-ancestor"
rc1 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SIDE_SHA"

eq "verdict: sha never existed → unresolvable (fail-closed, not false-pass)" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef")" "unresolvable"
rc1 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"

eq "verdict: branch_ref does not resolve → unresolvable" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "no-such-ref" "$FOUND_SHA")" "unresolvable"
rc1 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "no-such-ref" "$FOUND_SHA"

# ── 6b. story_merge_verdict — squash/rebase content-fallback (ga-d5rrr) ─────
# A gate that reports "merged (sha=X)" where X was rebased/squashed before
# landing: X itself is never a git ANCESTOR of main (new parent -> new hash)
# even though the exact same diff IS on main under a DIFFERENT sha. Mirrors
# merged-bead-janitor.sh's proven content_in_main fixture (its own §3c, the
# wa-fvxj1 case) applied here to story_merge_verdict instead.
echo "── 6b. story_merge_verdict squash/rebase content-fallback (ga-d5rrr) ──"
git -C "$WORK" checkout -q -b squash-topic main
printf 'squash-feature\n' > "$WORK/squash.txt"
git -C "$WORK" add squash.txt
git -C "$WORK" commit -q -m "work(ga-d5rrr-squash): feature on its own branch"
SQUASH_TOPIC_SHA=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" push -q origin squash-topic
git -C "$WORK" checkout -q main
printf 'squash-feature\n' > "$WORK/squash.txt"
git -C "$WORK" add squash.txt
git -C "$WORK" commit -q -m "feat(re-land): re-committed same diff onto main (squash-merge shape)"
git -C "$WORK" push -q origin main

# Fixture sanity, proven independently of story_merge_verdict: the topic-branch
# sha is genuinely NOT a git ancestor of main — if this ever came back true the
# rest of this block would prove nothing (the "verified" assertion below could
# pass for the OLD ancestry-only reason, not the new content-fallback).
if git -C "$BARE_GDIR" merge-base --is-ancestor "$SQUASH_TOPIC_SHA" main 2>/dev/null; then
  bad "fixture invalid: squash-topic sha unexpectedly IS a git ancestor of main — this test would not exercise the ga-d5rrr gap"
else
  ok "fixture sanity: squash-topic sha is genuinely NOT a git ancestor of main (the exact gap ga-d5rrr targets)"
fi

eq "verdict: sha not an ancestor (squashed/re-landed elsewhere) but content IS in main → verified" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SQUASH_TOPIC_SHA")" "verified"
rc0 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SQUASH_TOPIC_SHA"

# NEGATIVE control: side-branch's sha (§6) carries a genuinely UNIQUE patch
# (side.txt) not present anywhere in main. Re-assert it's STILL "not-ancestor"
# after this fix — the content-fallback must never paper over a real
# not-merged commit, only a same-content-different-sha one.
eq "verdict: genuinely unmerged sha (unique content) still not-ancestor after the content-fallback fix" \
   "$(story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SIDE_SHA")" "not-ancestor"
rc1 story_merge_verdict "$BARE_GDIR" "$BARE_CONTAINER" "main" "$SIDE_SHA"

if grep -q 'rev-list --count --cherry-pick --right-only' "$SCRIPT"; then
  ok "story_merge_verdict falls back to patch-id content check (ga-d5rrr)"
else
  bad "content-fallback (rev-list --cherry-pick --right-only) not found in $SCRIPT — did the ga-d5rrr fix get reverted?"
fi

# ── 7. task_reconciler_failed_sha_resolved — ga-as3p1 (sha-scoped, not bead) ─
# Reuses this section's own fixtures: $FOUND_SHA is on main (the "slice that
# passed and merged" role); $SIDE_SHA is a real commit that exists but was
# never merged to main (the "slice that failed and never merged" role) — the
# exact wa-7l2u3 shape (8b2c5ffe merged / df90c973 rejected, never merged).
echo "── 7. task_reconciler_failed_sha_resolved (ga-as3p1: sha-scoped, not bead-scoped) ──"

eq "no gate-sha-failed label at all → absent (nothing to disprove staleness with)" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate:failed gate:needs-fix lane:small")" \
   "absent"

eq "gate-sha-failed on the MERGED sha (hold-class resolution) → yes" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate:needs-fix gate-sha-failed:${FOUND_SHA}:hold")" \
   "yes"

eq "gate-sha-failed on the NEVER-MERGED sha (wa-7l2u3 shape) → no, keep the labels" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate:failed gate-sha-failed:${SIDE_SHA}:code")" \
   "no"

eq "legacy unclassed gate-sha-failed:<sha> (wa-7l2u3's REAL label, no :class) → no" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate:failed gate-sha-failed:${SIDE_SHA}")" \
   "no"

# THE ga-as3p1 REGRESSION CASE: a multi-slice bead where one stamp resolved
# and another did not must NOT clear — one still-live rejection blocks the
# whole set, exactly the "bead-scoped scan found the OTHER slice" false
# positive this function replaces.
eq "ga-as3p1: mixed stamps (one merged + one never-merged) → no (one live rejection blocks all)" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate:failed gate-sha-failed:${FOUND_SHA}:code gate-sha-failed:${SIDE_SHA}:code")" \
   "no"

eq "gate-sha-failed on a sha that never existed at all → no (fail-closed, not false-yes)" \
   "$(task_reconciler_failed_sha_resolved "$BARE_GDIR" "$BARE_CONTAINER" "main" "gate-sha-failed:deadbeefdeadbeefdeadbeefdeadbeefdeadbeef:code")" \
   "no"

# ── 8. ga-3k70w2: scope-review backstop parity with the primary ────────────
# The backstop's gate_delivery_looks_partial used to be a hand-copied v3
# duplicate of quality-gate-guard.sh's, with a comment falsely claiming it
# was kept in sync "by inspection". It is now the SAME function (sourced,
# not copied) — these assertions would have failed against the pre-fix
# local copy for the reasons noted on each one.
echo "── 8. ga-3k70w2: scope-review backstop parity with the primary ──"

# DEFEITO 2: the pre-fix backstop matched only lowercase 'a.'..'z.' list
# markers ('^[[:space:]]*[a-z]\.[[:space:]]'). A real deliverables list
# enumerated "A." .. "H." (wa-se0zu's actual shape) passed straight through
# undetected. guard.sh's v4 matches [A-Za-z] — sourcing it fixes this for
# free.
UPPER_LIST=$'Entregaveis:\nA. primeiro item da lista\nB. segundo item da lista\nC. terceiro item da lista\nD. quarto item da lista'
if gate_delivery_looks_partial "$UPPER_LIST" "" >/dev/null 2>&1; then
  ok "DEFEITO2: corpo com lista A./B./C./D. (maiuscula) -> detecta partial"
else
  bad "DEFEITO2: corpo com lista maiuscula NAO detectado (regrediu ao regex [a-z]-only do v3)"
fi

# DEFEITO 3: the pre-fix backstop had no branch at all for an empty body —
# it fell through both list checks straight to `return 1`, identical to the
# "evaluated it, found no list" outcome, with no stderr message either way.
# guard.sh's v4 names which one happened (AC3: error and empty must not
# produce the same value) — prove the two cases now print DIFFERENT
# messages, not just that both return 1.
# `|| true`: both calls below are EXPECTED to return 1 (not-partial) — a bare
# VAR=$(...) on a failing command trips this script's inherited `set -e`
# (sourced in from story-delivery.sh/guard.sh, both `set -euo pipefail`) and
# would silently truncate the rest of this suite before the PASS/FAIL summary
# — same idiom as $FOUND_SHA above, and the same class of footgun DEFEITO3
# itself is about (a swallowed distinction nobody notices).
EMPTY_MSG=$(gate_delivery_looks_partial "" "" 2>&1 >/dev/null) || true
case "$EMPTY_MSG" in
  *nao-avaliavel*) ok "DEFEITO3: corpo E titulo vazios -> stderr diz nao-avaliavel (distinto de 'avaliei e limpo')" ;;
  *) bad "DEFEITO3: corpo vazio nao produziu a mensagem nao-avaliavel (got: $EMPTY_MSG)" ;;
esac
CLEAN_MSG=$(gate_delivery_looks_partial "Corrigido o bug relatado. Nenhuma mudanca adicional necessaria." "" 2>&1 >/dev/null) || true
case "$CLEAN_MSG" in
  *nao-avaliavel*) bad "DEFEITO3: corpo preenchido e limpo produziu a MESMA mensagem do corpo vazio (nao-avaliavel) — colapso reintroduzido" ;;
  *nao-detectado*) ok "DEFEITO3: corpo preenchido e limpo -> stderr diz nao-detectado (distinto de 'nao-avaliavel')" ;;
  *) bad "DEFEITO3: corpo limpo nao produziu nao-detectado (got: $CLEAN_MSG)" ;;
esac

# Title-enumeration parity: the pre-fix backstop's call site never passed a
# title at all (gate_delivery_looks_partial "$TASK_TEXT" only, no 2nd arg),
# so a bead whose BODY has no list but whose TITLE enumerates a count (this
# very bead's own title shape: "...diverge da primaria em 4 pontos") was
# invisible to it. Empty body + a counting title must still be caught.
if gate_delivery_looks_partial "" "Backstop diverge da primaria em 4 pontos" >/dev/null 2>&1; then
  ok "titulo com enumeracao (4 pontos) + corpo vazio -> detecta partial (call site now passes title)"
else
  bad "titulo com enumeracao NAO detectado — call site ainda nao passa o titulo"
fi

# DEFEITO 4: task_reconciler_is_partial <already_partial> <scope_covered_all> <text> [title]
# Order is the whole point of this bug — scope_covered:all must win even
# when delivery:partial was already applied by a PRIOR sweep, or the label
# the hold-mail tells a human to add ("add label scope_covered:all and close
# manually") has no effect and the bead is held forever (the real wa-agkop
# case cited in the bug report).
echo "── 8b. task_reconciler_is_partial precedence (DEFEITO 4) ──"
if task_reconciler_is_partial 1 1 "" "" >/dev/null 2>&1; then
  bad "ja-partial + scope_covered:all -> ainda segura (o bug real: scope_covered:all nunca vence)"
else
  ok "ja-partial + scope_covered:all -> libera (scope_covered:all vence, nao fica preso para sempre)"
fi
rc0 task_reconciler_is_partial 1 0 "" ""   # already held, no override -> stays held (dedup preserved)
rc1 task_reconciler_is_partial 0 1 "$UPPER_LIST" ""   # override alone releases even with partial-looking text
rc0 task_reconciler_is_partial 0 0 "$UPPER_LIST" ""   # neither flag: falls through to the real heuristic
rc1 task_reconciler_is_partial 0 0 "Corrigido o bug relatado. Nenhuma mudanca adicional necessaria." ""   # neither flag, clean text: not partial

# ── 9. refino_criteria_status_line (ga-t6wlfb) ──────────────────────────────
# The real bug: Step 8's "Delivery COMPLETE" comment hardcoded "Criteria
# verified: estrela_guia, equilibrios, dashboard" UNCONDITIONALLY, even when
# Step 7 (same delivery run, same bead) had just found fields missing and
# posted an accurate WARNING two seconds earlier. Prove the line now
# discriminates on $MISSING_META instead of always asserting "verified".
echo "── 9. refino_criteria_status_line (ga-t6wlfb) ──"
ALL_PRESENT_LINE=$(refino_criteria_status_line "")
case "$ALL_PRESENT_LINE" in
  "Criteria verified: estrela_guia, equilibrios, dashboard (see bead metadata)")
    ok "all 3 fields present (missing_meta='') -> exact verified line, unchanged from before the fix" ;;
  *) bad "all-present case regressed: got [$ALL_PRESENT_LINE]" ;;
esac

MISSING_LINE=$(refino_criteria_status_line " story.estrela_guia story.dashboard")
case "$MISSING_LINE" in
  *"Criteria verified: estrela_guia, equilibrios, dashboard"*)
    bad "fields KNOWN missing but line still claims 'Criteria verified' (the exact ga-t6wlfb bug)" ;;
  *"INCOMPLETE"*"story.estrela_guia"*"story.dashboard"*)
    ok "fields missing -> INCOMPLETE line naming the missing fields, no false 'verified' claim" ;;
  *) bad "missing case produced neither expected shape: got [$MISSING_LINE]" ;;
esac

# ── 10. task_reconciler_gate_passed_too_fresh (wa-n27z0: gate:passed vs ──────
#         delivery:pending-restart race window) ─────────────────────────────
# The real bug (measured live 2026-09-09 on wa-olqmv, wa-a5c4g, wa-8oe0t,
# wa-0161a, wa-f1anj): quality-gate-dispatcher.sh sets gate:passed EARLY, then
# finishes its daemon-liveness check and (conditionally) adds
# delivery:pending-restart 391-604s (6.5-10min) LATER in the SAME run — well
# past this reconciler's own ~5min sweep interval. The pre-existing
# TASK_PENDING_RESTART veto (ga-wnxeq, still correct and unchanged) only
# fires once that label exists; it cannot help during the gap. These cases
# use wa-olqmv's REAL measured timestamps (gate:passed 2026-09-09T05:06:43Z,
# reconciler scan ~4min later at 05:11:33Z, delivery:pending-restart landing
# ~7min later at 05:13:44Z) to prove THIS EXACT incident is now prevented —
# not just a synthetic boundary case.
echo "── 10. task_reconciler_gate_passed_too_fresh (wa-n27z0 race window) ──"

# Fixed reference instant, derived forward (ISO -> epoch), never guessed
# backward — a wrong hand-computed epoch would silently miscalibrate every
# assertion below in the same direction.
REF_ISO="2026-09-09T05:06:43Z"
REF_EPOCH=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "${REF_ISO%%Z*}" +%s 2>/dev/null || date -u -d "$REF_ISO" +%s)
ROUNDTRIP=$(date -u -r "$REF_EPOCH" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "@$REF_EPOCH" +"%Y-%m-%dT%H:%M:%SZ")
eq "fixture sanity: REF_EPOCH round-trips back to REF_ISO" "$ROUNDTRIP" "$REF_ISO"

# The actual incident: reconciler scans ~290s (4.83min) after gate:passed,
# well before pending-restart lands at ~421s (7.02min) — old code raced and
# closed all 5 beads at exactly this shape. Default threshold is 20min.
rc0 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+290))" 20
ok "wa-n27z0 incident reconstruction: bead scanned 4min after gate:passed (before delivery:pending-restart ever landed) is deferred, not closed"

# Even at the moment delivery:pending-restart actually landed (~7min), a
# 20min-threshold reconciler still correctly waits — proving it does not
# merely get lucky at the specific 4min mark, it holds for the whole window.
rc0 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+421))" 20
ok "still deferred at the 7min mark (when pending-restart actually landed) — margin, not a coincidence"

# Boundary: just under vs. at vs. comfortably over the threshold.
rc0 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+1199))" 20
ok "19min old, 20min threshold -> still too fresh (just under boundary)"
rc1 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+1200))" 20
ok "exactly 20min old, 20min threshold -> old enough to proceed (inclusive boundary)"
rc1 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+1800))" 20
ok "30min old, 20min threshold -> comfortably old enough to proceed"

# At the exact instant gate:passed lands (age=0) -> maximally fresh, always
# deferred regardless of threshold.
rc0 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$REF_EPOCH" 20
ok "age=0 (scanned at the same instant gate:passed landed) -> deferred"

# Empty/unparseable updated_at must fail toward "too fresh" (defer) — never
# guess a bead is old enough to close when the timestamp is unusable. This is
# NOT simply inherited from age_minutes_of: that helper only fails safe (age
# 0) for an EMPTY ts; a non-empty GARBLED ts instead falls through to its own
# epoch-0 (1970) fallback internally, which reads as billions of seconds old
# — the UNSAFE direction. The shape check inside
# task_reconciler_gate_passed_too_fresh exists specifically to intercept that
# case before it ever reaches age_minutes_of.
rc0 task_reconciler_gate_passed_too_fresh "" "$((REF_EPOCH+9999))" 20
ok "empty updated_at -> fails toward deferred (never guesses 'old enough')"
rc0 task_reconciler_gate_passed_too_fresh "not-a-timestamp" "$((REF_EPOCH+9999))" 20
ok "garbled (non-empty) updated_at -> ALSO fails toward deferred, not the age_minutes_of epoch-0 trap"

# The threshold is a real parameter, not a hardcoded 20 baked into the
# function — exercise a different value to prove that.
rc1 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+601))" 10
ok "custom threshold=10min: 10min old -> old enough (parameterized, not hardcoded)"
rc0 task_reconciler_gate_passed_too_fresh "$REF_ISO" "$((REF_EPOCH+599))" 10
ok "custom threshold=10min: 9min old -> still too fresh (parameterized, not hardcoded)"

# ga-fapnl gate-feedback on this bead's own first attempt: age_minutes_of is
# sourced CONDITIONALLY (quality-gate-guard.sh, only "if [ -r ... ]") at this
# file's top-level init — a transiently unreadable/missing sibling leaves the
# symbol undefined, not merely returning a bad value.
#
# MUST reproduce this if-wrapped, exactly like the real call site
# (story-delivery.sh:836 `if task_reconciler_gate_passed_too_fresh ...;
# then`) — bash suspends `set -e` for anything tested by if/while/&&/||,
# recursively into called functions, so a bare top-level call (no if) is a
# DIFFERENT execution context and does not reproduce the bug: it either
# aborts the whole script outright (inherited -e from sourcing this
# set -euo pipefail file) or otherwise misrepresents which branch the real
# call site would take. Each rep runs in its own `bash` subprocess (own
# script file, not inline -c string) so `unset -f`/the fake override can't
# disturb any other test in this file, and the OUTER process's own exit
# code — 0 from the script's own `exit 0` in the if-branch, 1 from the
# else-branch — is what we assert on, never a value echoed from inside.
cat > /tmp/story-delivery-selftest-ifwrap-undef.$$.sh <<REPRO
STORY_DELIVERY_LIB_ONLY=1 source "$SCRIPT" >/dev/null 2>&1
unset -f age_minutes_of
if task_reconciler_gate_passed_too_fresh "$REF_ISO" "\$((REF_EPOCH+9999))" 20; then
  exit 0
else
  exit 1
fi
REPRO
if REF_EPOCH="$REF_EPOCH" bash /tmp/story-delivery-selftest-ifwrap-undef.$$.sh >/dev/null 2>&1; then
  ok "age_minutes_of undefined (guard.sh sibling unreadable), if-wrapped like the real call site -> fails toward deferred, not proceed"
else
  bad "age_minutes_of undefined (guard.sh sibling unreadable), if-wrapped like the real call site -> expected deferred (rc0), proceeded instead"
fi
rm -f /tmp/story-delivery-selftest-ifwrap-undef.$$.sh

# Same third-state family, one level further in: age_minutes_of callable but
# its result isn't usable as a -lt operand (future internal change, or any
# other unexpected output) must ALSO fail toward deferred, not throw an
# "integer expression expected" that (same if-condition set -e exemption)
# would otherwise read as non-zero -> proceed. Same if-wrapped-subprocess
# reasoning as immediately above.
cat > /tmp/story-delivery-selftest-ifwrap-nonnum.$$.sh <<REPRO
STORY_DELIVERY_LIB_ONLY=1 source "$SCRIPT" >/dev/null 2>&1
age_minutes_of() { echo "not-a-number"; }
if task_reconciler_gate_passed_too_fresh "$REF_ISO" "\$((REF_EPOCH+9999))" 20; then
  exit 0
else
  exit 1
fi
REPRO
if REF_EPOCH="$REF_EPOCH" bash /tmp/story-delivery-selftest-ifwrap-nonnum.$$.sh >/dev/null 2>&1; then
  ok "age_minutes_of returns non-numeric, if-wrapped like the real call site -> fails toward deferred, not proceed"
else
  bad "age_minutes_of returns non-numeric, if-wrapped like the real call site -> expected deferred (rc0), proceeded instead"
fi
rm -f /tmp/story-delivery-selftest-ifwrap-nonnum.$$.sh

# ── 11. task_gate_passed_age_anchor (wa-x6ggx: updated_at ignores label-only ─
#          mutations, including gate:passed itself) ──────────────────────────
# bd label add/remove does NOT bump a bead's updated_at (confirmed empirically
# against a live claimed bead, 2026-09-09: added a label, updated_at was
# byte-for-byte unchanged) — and gate:passed is ALWAYS applied via a
# label-only mutation (quality-gate-dispatcher.sh:5193). So updated_at ALONE
# can read as much older than gate:passed's real landing time, defeating
# task_reconciler_gate_passed_too_fresh in the UNSAFE direction (looks old
# enough -> proceeds early, before delivery:pending-restart has had time to
# land). Live repro: wa-1psgk (2026-09-09 14:38:41-47 BRT) — gate:passed
# added, the reconciler closed it 6 SECONDS later. This section proves the
# fix: task_gate_passed_age_anchor picks the more recent of updated_at and
# the events-table's true last-touched time, so the call site
# (story-delivery.sh ~840) feeds task_reconciler_gate_passed_too_fresh a
# trustworthy anchor instead.
echo "── 11. task_gate_passed_age_anchor (wa-x6ggx: updated_at ignores labels) ──"

ANCHOR_OLD_ISO="2026-09-09T05:06:43Z"
ANCHOR_NEW_ISO="2026-09-09T05:30:00Z"

eq "both valid, b more recent -> picks b" \
   "$(task_gate_passed_age_anchor "$ANCHOR_OLD_ISO" "$ANCHOR_NEW_ISO")" "$ANCHOR_NEW_ISO"
eq "both valid, a more recent -> picks a" \
   "$(task_gate_passed_age_anchor "$ANCHOR_NEW_ISO" "$ANCHOR_OLD_ISO")" "$ANCHOR_NEW_ISO"
eq "both valid, equal -> picks that value" \
   "$(task_gate_passed_age_anchor "$ANCHOR_OLD_ISO" "$ANCHOR_OLD_ISO")" "$ANCHOR_OLD_ISO"
eq "only a valid (b empty) -> picks a" \
   "$(task_gate_passed_age_anchor "$ANCHOR_OLD_ISO" "")" "$ANCHOR_OLD_ISO"
eq "only b valid (a empty) -> picks b" \
   "$(task_gate_passed_age_anchor "" "$ANCHOR_NEW_ISO")" "$ANCHOR_NEW_ISO"
eq "both empty -> returns empty (defers to task_reconciler_gate_passed_too_fresh's own shape-check)" \
   "$(task_gate_passed_age_anchor "" "")" ""
eq "a garbled, b empty -> returns garbled a unchanged (same reasoning)" \
   "$(task_gate_passed_age_anchor "not-a-timestamp" "")" "not-a-timestamp"
eq "a garbled, b valid -> picks valid b over garbled a" \
   "$(task_gate_passed_age_anchor "not-a-timestamp" "$ANCHOR_NEW_ISO")" "$ANCHOR_NEW_ISO"

# task_bead_last_event_at's shape-guard (fails closed to "" without ever
# calling out to bd sql — no live DB, no network, matches this file's own
# header promise). A naive `[a-zA-Z]*-*` glob LOOKS like it requires a
# hyphen but does not (`-*` matches zero occurrences too) — this was caught
# and fixed before shipping; pin both directions so it can't regress silently.
eq "task_bead_last_event_at: empty bead id -> empty, no live bd sql attempted" \
   "$(task_bead_last_event_at "/irrelevant" "")" ""
eq "task_bead_last_event_at: bead id with a disallowed char (SQL-relevant quote) -> empty, fails closed" \
   "$(task_bead_last_event_at "/irrelevant" "wa-abc' OR '1'='1")" ""

# The actual wa-1psgk shape, end to end, composing the two REAL (already
# individually proven) functions — no new decision logic to trust beyond
# what sections 10 and 11 above already cover in isolation. updated_at reads
# OLD (a genuine earlier content update), but gate:passed itself (a
# label-only mutation) landed FRESH per the events table 6 seconds before
# the sweep scanned it — wa-1psgk's actual measured gap.
ANCHOR_OLD_EPOCH=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "${ANCHOR_OLD_ISO%%Z*}" +%s 2>/dev/null || date -u -d "$ANCHOR_OLD_ISO" +%s)
ANCHOR_NEW_EPOCH=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "${ANCHOR_NEW_ISO%%Z*}" +%s 2>/dev/null || date -u -d "$ANCHOR_NEW_ISO" +%s)
ANCHOR_NOW=$((ANCHOR_NEW_EPOCH + 6))

rc1 task_reconciler_gate_passed_too_fresh "$ANCHOR_OLD_ISO" "$ANCHOR_NOW" 20
ok "PRE-FIX SHAPE PINNED: updated_at alone (23min+ old, an unrelated earlier content update) says 'old enough' at the exact instant gate:passed actually landed 6s ago — this IS the wa-1psgk bug, reproduced at the updated_at-only layer"

ANCHOR_EFFECTIVE=$(task_gate_passed_age_anchor "$ANCHOR_OLD_ISO" "$ANCHOR_NEW_ISO")
rc0 task_reconciler_gate_passed_too_fresh "$ANCHOR_EFFECTIVE" "$ANCHOR_NOW" 20
ok "FIX PROVEN: feeding the combined anchor (picks the fresh gate:passed-adjacent timestamp) into the SAME unchanged freshness check now correctly defers on the exact wa-1psgk shape"

# ── 12. Step 3.5 RUN_RECONCILE classifier (ga-nh1muq) ────────────────────────
# This logic is pure top-level script (not a function), deep inside the main
# per-story loop — STORY_DELIVERY_LIB_ONLY sourcing above never reaches it
# (by design: lib-only mode exists specifically to avoid running the live
# sweep). Extract just the classifier via the SELFTEST-EXTRACT sentinels
# (same technique scripts/git-lock-hygiene.sh uses for the same reason —
# see that file's T23-T25 for the original precedent) and drive it directly
# against every deploy_cmd shape actually configured in
# delivery-runbooks.toml today, plus the swallowed-form case no current rig
# uses yet but the inner check must still handle correctly.
echo "── 12. Step 3.5 RUN_RECONCILE classifier (deploy_cmd shape -> reconcile?) ──"
# Reuses $TMPROOT (set up in section 2 above, cleaned by its own EXIT trap)
# rather than mktemp -d + a second `trap ... EXIT` — bash EXIT traps don't
# stack, so a second one here would silently replace section 2's and leak
# $TMPROOT for the rest of this file's run.
RECONCILE_EXTRACT_DIR="$TMPROOT/run-reconcile-classify"
mkdir -p "$RECONCILE_EXTRACT_DIR"
sed -n '/# SELFTEST-EXTRACT run-reconcile-classify: BEGIN/,/# SELFTEST-EXTRACT run-reconcile-classify: END/p' "$SCRIPT" \
  | sed '1d;$d' > "$RECONCILE_EXTRACT_DIR/classify.sh"
cat > "$RECONCILE_EXTRACT_DIR/harness.sh" <<'HARNESSEOF'
#!/usr/bin/env bash
set -uo pipefail
DEPLOY_CMD="$1"
. "$2"
printf '%s' "$RUN_RECONCILE"
HARNESSEOF
classify() { bash "$RECONCILE_EXTRACT_DIR/harness.sh" "$1" "$RECONCILE_EXTRACT_DIR/classify.sh"; }

eq "property_scrapers' unchanged fatal pull (no || true) -> reconcile (regression guard, pre-existing behavior)" \
   "$(classify "git -C /Users/athos/.property-scrapers/runtime/main pull --ff-only")" "1"

eq "whatsapp_automation's NEW git-deploy-pull.sh wrapper deploy_cmd -> reconcile (this bead's own fix must stay covered)" \
   "$(classify "/Users/athos/gt/.gascity-gastown-hq/packs/town-deltas/assets/scripts/git-deploy-pull.sh /Users/athos/gt/whatsapp_automation main")" "1"

eq "lexbh's pre-existing fetch+merge deploy_cmd -> reconcile (ga-nh1muq ALSO fixes a latent gap: this rig matched NEITHER pattern before, so it was silently unreconciled)" \
   "$(classify "git -C /Users/athos/.lexbh fetch origin && git -C /Users/athos/.lexbh merge --ff-only origin/main")" "1"

eq "gascity's swallowed pull (|| true) -> NOT fatal, no reconcile (unchanged — this is the class Step 3.5's SCOPE comment exists for)" \
   "$(classify "git -C /Users/athos/gt pull --ff-only origin main 2>/dev/null || true; /Users/athos/gt/.gascity-gastown-hq/scripts/skill-integrity-install.sh")" "0"

eq "hypothetical swallowed fetch+merge (|| true) -> NOT fatal, no reconcile (proves the inner swallowed-check covers the NEW outer pattern too, not just the old pull form)" \
   "$(classify "git -C /some/dir fetch origin && git -C /some/dir merge --ff-only origin/main 2>/dev/null || true")" "0"

eq "empty deploy_cmd (e.g. gastown, marketing) -> no reconcile" \
   "$(classify "")" "0"

# ── 13. task_max_acts_from (ga-itrqx8q: how many beads one Step 1b sweep may act on) ──
# value|printed|quiet-or-warn. The value is read with $(...), so the WARN must stay on stderr: a WARN in the value would
# be the cap. Wrap-around rows: $((10#18446744073709551617)) is 1 and $((10#9223372036854775808)) is negative.
echo "── 13. task_max_acts_from (the per-sweep act cap) ──"
warn() { echo "WARN: $*"; }   # the live script defines warn after the lib-only return
while IFS='|' read -r val want flag; do
  got=$(task_max_acts_from "$val" 2>"$TMPROOT/max-acts.err"); [ -s "$TMPROOT/max-acts.err" ] && got="$got/warn" || got="$got/quiet"
  eq "13 task_max_acts_from '$val'" "$got" "$want/$flag"
done <<'TABLE'
|10|quiet
1|1|quiet
9|9|quiet
10|10|quiet
99|99|quiet
0|10|warn
00|10|warn
007|10|warn
100|10|warn
-1|10|warn
1.5|10|warn
abc|10|warn
 3|10|warn
18446744073709551617|10|warn
9223372036854775808|10|warn
TABLE

echo ""
echo "═══════════════════════════════════════"
echo "PASS=$PASS FAIL=$FAIL"
echo "═══════════════════════════════════════"
selftest_summary_reached   # the lib fails every run that never got here
[ "$FAIL" -eq 0 ]
