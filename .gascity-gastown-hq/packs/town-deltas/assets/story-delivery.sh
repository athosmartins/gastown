#!/usr/bin/env bash
# story-delivery.sh — Autonomous Story Delivery Driver ("D").
#
# Runs after the quality gate merges a story to prod main. Handles the gap
# between "merged" and "done": deploys code, verifies in prod, marks story:done.
#
# Pipeline:
#   1. Find stories with label gate:passed (merged, not yet deployed/verified).
#   2. For each, load its rig's deploy runbook from delivery-runbooks.toml.
#   3. Deploy: run the rig's deploy_cmd (git pull / etc.)
#   4. Restart daemons listed in daemon_restarts (if any).
#   4b. (ga-2kaan2; code: Step 6a, just before the prod test) A merge that touches
#      the voicebot must find the dialer VM
#      PROVEN equal to main (voicebot_vm_sync.py --status): pending/unreadable
#      HOLDS the story (delivery:pending-vm, never closed), failed -> delivery:failed.
#   5. Run the rig's prod_test_script (with STORY_ID set so story-specific
#      tests are included). Exit code decides pass/fail.
#   6. Verify refino criteria from the story bead metadata.
#   7. SUCCESS: add label story:done + comment with evidence.
#   8. FAILURE: HALT-AND-ESCALATE — notify author + Mayor, add label
#      delivery:failed, DO NOT auto-revert (DB migration risk).
#   9. Log to .gc/story-delivery.jsonl.
#
# SAFETY INVARIANTS:
#   - NEVER auto-reverts. On failure: halt + escalate.
#   - DRY_RUN=1 → prints what it WOULD do, no writes.
#   - No edits to city.toml, pack.toml, or crew skill files.
#   - Idempotent: skips stories already labeled story:done.
#
# Usage:
#   bash story-delivery.sh            # normal run
#   DRY_RUN=1 bash story-delivery.sh  # dry-run (proof mode)
#   STORY_ID=ga-b8t bash story-delivery.sh  # force single story
#   DRY_RUN=1 STORY_ID=ga-b8t bash story-delivery.sh  # dry-run single story

set -euo pipefail

GC_CITY="/Users/athos/gt/.gascity-gastown-hq"
LOG_DIR="$GC_CITY/.gc/logs"
LOG="$LOG_DIR/story-delivery.log"
DELIVERY_LOG="$GC_CITY/.gc/story-delivery.jsonl"
RUNBOOK_FILE="$GC_CITY/packs/town-deltas/assets/delivery-runbooks.toml"

DRY_RUN="${DRY_RUN:-0}"
FORCE_STORY_ID="${STORY_ID:-}"  # If set, process only this story

# ═════════════════════════════════════════════════════════════════════════════
# ga-266z8: merge-verification helpers for the Step 1b task/bug reconciler below.
# NEVER trust a gate:passed LABEL alone before closing a bead — see Step 1b for
# the full rationale (confirmed false-closes: ga-opyus, ga-t1ub9). These mirror
# merged-bead-janitor.sh's already-audited git helpers verbatim (one proven
# implementation of "verify by content, not label", not a second one to drift).
# ═════════════════════════════════════════════════════════════════════════════

# rig_gitdir <rig_path> — echoes "<git_dir_path>\t<is_container 0|1>".
# Container rigs keep a bare .repo.git (preferred when present); self-repo rigs
# use their working tree .git.
rig_gitdir() {
  local rig_path="$1"
  if [ -d "$rig_path/.repo.git" ]; then
    printf '%s\t1\n' "$rig_path/.repo.git"
  else
    printf '%s\t0\n' "$rig_path"
  fi
}

# git_in <git_dir> <is_container> <git-args...> — run git against a rig repo.
git_in() {
  local gdir="$1" container="$2"; shift 2
  if [ "$container" = "1" ]; then
    git --git-dir="$gdir" "$@"
  else
    git -C "$gdir" "$@"
  fi
}

# token_bounded <bead_id> <text> — rc0 iff text contains bead_id as a whole
# token (not a substring of a longer id). Guards e.g. wa-1 vs wa-12.
#
# HIERARCHICAL ids (ga-ewy82a2, irmão 2 de ga-61i9j5y — merged-bead-janitor.sh tem a outra
# cópia desta função): uma bead filha é "<pai>.<n>" — wa-qrki7a.3 é a terceira filha do épico
# wa-qrki7a — então um "." seguido de alfanumérico CONTINUA o id, exatamente como outra letra
# continuaria: wa-qrki7a NÃO é um token inteiro dentro de "fix(wa-qrki7a.1)", e wa-qrki7a.1
# não é um dentro de "wa-qrki7a.10" nem de "wa-qrki7a.1.2". Só o "." que fecha uma frase
# ("closes ga-abc." / "ga-abc. Next") ou vem antes de pontuação/fim de texto é fronteira.
# "." já contou como fronteira aqui: o id do épico casava o cabeçalho de cada filha (e o da
# filha .1 casava o de uma neta .1.2), e scan_commit_subject_for_bead (o reconciler de task,
# ~linha 1935) lia o commit de uma descendente como prova de merge do ancestral — dava
# "merge verificado" a uma bead sem que nada dela estivesse no ar. (O incidente que expôs a
# classe foi no janitor: wa-qrki7a.3 fechada 2x em 31/10 com o commit da irmã .1.) Os pontos do
# id são literais no regex (não "qualquer caractere") e o id só pode ter [A-Za-z0-9._-]: um
# id que não é um id de bead não vira regex. Continua `grep … >/dev/null`, nunca `grep -q`
# (ga-5bxuam: sob pipefail a saída antecipada dá SIGPIPE no printf e um casamento lê como
# não-casamento).
# vazio → id vazio nunca casa; falhou/ilegível → id fora de [A-Za-z0-9._-], escape que falhou
# ou voltou vazio, ou grep que errou: sem casamento (rc≠0), porque é o casamento que fecha a
# bead e um regex quebrado não pode inventar um.
token_bounded() {
  local id_re
  [ -n "$1" ] || return 1
  case "$1" in *[!A-Za-z0-9._-]*) return 1 ;; esac
  id_re=$(printf '%s' "$1" | sed 's/\./\\./g') || return 1
  [ -n "$id_re" ] || return 1
  printf '%s' "$2" | grep -E "(^|[^[:alnum:]-])${id_re}(\$|[^[:alnum:].-]|\.(\$|[^[:alnum:]]))" >/dev/null
}

# subject_impl_scopes_bead <subject_line> <bead_id> — rc0 iff <bead_id> is the
# IMPLEMENTING conventional-commit SCOPE of <subject> (fix(<id>):, feat(area/<id>):,
# a bare "<id>:" lead, etc.) rather than a trailing "(context/<id>)" mention.
subject_impl_scopes_bead() {
  local subj="$1" id="$2" header
  case "$subj" in *:*) : ;; *) return 1 ;; esac
  header="${subj%%:*}"
  case "$header" in [Rr]evert*) return 1 ;; esac
  token_bounded "$id" "$header"
}

# scan_commit_subject_for_bead <git_dir> <is_container> <ref> <bead_id>
# rc0 + prints the first matching sha iff an ancestor commit of <ref> references
# the bead id as an implementing conventional-commit scope in its SUBJECT line —
# i.e. this bead's fix genuinely landed in <ref>'s history. Content check, not a
# branch-name guess (the reconciler has no branch name for a task bead to test).
scan_commit_subject_for_bead() {
  local gdir="$1" container="$2" ref="$3" id="$4"
  git_in "$gdir" "$container" rev-parse -q --verify "$ref" >/dev/null 2>&1 || return 1
  local shas sha subj
  shas=$(git_in "$gdir" "$container" log "$ref" -F --grep="$id" --format='%H' 2>/dev/null || true)
  [ -z "$shas" ] && return 1
  while IFS= read -r sha; do
    [ -z "$sha" ] && continue
    subj=$(git_in "$gdir" "$container" log -1 --format='%s' "$sha" 2>/dev/null || true)
    if subject_impl_scopes_bead "$subj" "$id"; then printf '%s' "$sha"; return 0; fi
  done <<EOF
$shas
EOF
  return 1
}

# task_reconciler_verdict <is_contradicted> <is_merge_verified> [is_partial] —
# pure decision: echoes "close:<reason>" iff gate:passed may be trusted,
# "keep:<reason>" otherwise.
#
# ga-tuk26: a contradicting gate:failed/gate:needs-fix label used to ALWAYS
# win outright — before this fix, the caller never even computed
# is_merge_verified when contradicted (see the call site above this
# function), so a contradicted bead could NEVER earn independent proof and
# sat stuck forever, even after whatever wrote the stale label stopped
# recurring (measured live 6x in one night — wa-6cx36, wa-8ok7u, ga-dnc2m,
# wa-3xd3w, wa-ze2u1, wa-iochp — each unstuck by hand). Fixed on BOTH sides:
# the caller now always runs verification, and this function only trusts
# is_contradicted=1 outright when is_merge_verified is NOT "1" — i.e. it
# never guesses: an unverified contradiction still wins unconditionally
# (fail-safe, unchanged). Once independently PROVEN stale (a real commit for
# this bead verified in origin/<default_branch>), the contradiction is
# resolved and the bead falls through to the SAME rules as any other
# verified bead below — including the ga-k2wjn partial-scope check: a
# resolved contradiction is not a scope signal, so a bead whose body looks
# like it enumerates multiple approved deliverables is still kept
# (keep:partial-delivery) rather than closed outright. Absent partial too,
# the verified-merged bead closes — with a distinct verdict string
# (close:contradicted-but-...) so the caller knows to also clear the stale
# labels as part of closing.
# is_partial defaults to "0" so existing 2-arg call sites are unaffected.
# Absent all of the above, the bead must show independent content proof
# before the sweep may close it.
task_reconciler_verdict() {
  local is_contradicted="$1" is_merge_verified="$2" is_partial="${3:-0}"
  if [ "$is_contradicted" = "1" ] && [ "$is_merge_verified" != "1" ]; then
    echo "keep:contradicted-by-gate-failed-or-needs-fix"
    return 0
  fi
  if [ "$is_partial" = "1" ]; then
    echo "keep:partial-delivery"
    return 0
  fi
  if [ "$is_merge_verified" = "1" ]; then
    if [ "$is_contradicted" = "1" ]; then
      echo "close:contradicted-but-commit-verified-in-origin-main"
    else
      echo "close:commit-in-origin-main"
    fi
    return 0
  fi
  echo "keep:merge-not-verified"
}

# task_reconciler_failed_sha_resolved <gdir> <container> <ref> <labels> —
# ga-as3p1. Three-state answer about the SPECIFIC sha(s) the gate rejected
# (gate-sha-failed:<sha>[:<class>], quality-gate-dispatcher.sh's
# gate_sha_fail_label — stamped in the SAME write as gate:failed/
# gate:needs-fix; see quality-gate-dispatcher.sh:4305-4314/4373):
#   "yes"    — at least one gate-sha-failed sha was found, and EVERY one is
#              now an ancestor of <ref> (reuses story_merge_verdict, defined
#              below in the STORY helpers section — one sha+ref ancestry
#              check, not a second copy that could drift).
#   "no"     — at least one gate-sha-failed sha was found, and at least one
#              is NOT an ancestor of <ref> — the rejection is still live.
#   "absent" — no gate-sha-failed stamp on this bead at all. Distinct from
#              "no": there is nothing here to disprove staleness with, so
#              the caller must fall back to its own (bead-scoped) evidence
#              rather than guess in either direction ("could not verify" and
#              "verified negative" must not collapse to the same value).
#
# Why this exists (not scan_commit_subject_for_bead, above): that proves
# "SOME commit for this bead id is in <ref>" — true for ANY slice that ever
# passed, not necessarily the slice that is CURRENTLY failing. Measured live
# (wa-7l2u3): slice 8b2c5ffe passed and merged; slice df90c973 failed the
# gate (ga-7ppa7) and never merged (`git merge-base --is-ancestor df90c973
# origin/main` → no; the bead's real label set carried
# gate-sha-failed:df90c9737596394969e78ee66382759e355a0ca6). The bead-scoped
# scan found 8b2c5ffe, called the coexisting gate:failed stale, and erased a
# live, correct rejection (an off-by-one timezone bug) — the bead was left
# looking approved with the bug still in it. Multiple stamps (e.g. an
# ancient superseded rejection alongside a live one) resolve to "no" as a
# set — one still-unmerged sha is enough to keep the labels: same
# asymmetric-cost reasoning as elsewhere in this file (keeping a stale FAIL
# costs a re-verification; erasing a live one ships a bug marked approved).
task_reconciler_failed_sha_resolved() {
  local gdir="$1" container="$2" ref="$3" labels="$4"
  local sha found=0
  for sha in $(printf '%s\n' "$labels" | tr ' ' '\n' \
      | sed -n 's/^gate-sha-failed:\([0-9a-f]\{4,40\}\)\(:[a-z]*\)\{0,1\}$/\1/p' | sort -u); do
    found=1
    story_merge_verdict "$gdir" "$container" "$ref" "$sha" >/dev/null 2>&1 || { echo "no"; return 0; }
  done
  if [ "$found" = "1" ]; then echo "yes"; else echo "absent"; fi
}

# ═════════════════════════════════════════════════════════════════════════════
# ga-mmdm2: pre-deploy merge-verification helpers for the STORY delivery loop
# below (Step 3.6). gate:passed is a LABEL, not proof the story's commit ever
# reached the rig's remote main — the story path had NO check at all before
# this (unlike the ga-266z8 task-reconciler block above, which already verifies
# by content). Proven broken live on ga-sb11i.2: gate:passed AND
# gate-sha-failed on the SAME sha, the commit existing only on its feature
# branch — deploy would have pulled the rig's main as-is (no fix) and still
# marked the story done, losing 511 reviewed lines of work. These helpers
# apply the same "verify by content, never by label" discipline to that gap.
# ═════════════════════════════════════════════════════════════════════════════

# extract_gate_merge_info <bd_comments_text> — echoes "<rig>/<branch>\t<sha>"
# from the LAST "... merged to <rig>/<branch> (sha=<sha>)" gate-dispatcher
# comment (quality-gate-dispatcher.sh's PASSED comment). A story can accumulate
# several gate:fix-attempt cycles, so only the MOST RECENT merge comment is
# authoritative — never gate-sha-failed:<sha>, which records what FAILED, not
# what merged. rc1 + no output when no such comment exists — the caller must
# treat that as UNVERIFIED, not skip the check (ga-mmdm2 control #2: an absent
# merge comment is itself evidence the merge never happened).
extract_gate_merge_info() {
  local text="$1" line rig_branch sha
  line=$(printf '%s\n' "$text" \
    | grep -oE 'merged to [a-z_]+/[A-Za-z0-9_.-]+ \(sha=[0-9a-f]{7,40}\)' \
    | tail -1)
  [ -n "$line" ] || return 1
  rig_branch=$(printf '%s' "$line" | sed -E 's#^merged to ([a-z_]+/[A-Za-z0-9_.-]+) \(sha=.*#\1#')
  sha=$(printf '%s' "$line" | sed -E 's#.*\(sha=([0-9a-f]{7,40})\).*#\1#')
  [ -n "$rig_branch" ] && [ -n "$sha" ] || return 1
  printf '%s\t%s' "$rig_branch" "$sha"
}

# extract_gate_merge_pre_main <bd_comments_text> — echoes the pre-merge main
# sha from the LAST "... merged to <rig>/<branch> (sha=<sha>)
# (pre_merge_main=<sha>)" gate-dispatcher comment (quality-gate-dispatcher.sh,
# ga-6zkhci fix-attempt-3). A SEPARATE function from extract_gate_merge_info
# above rather than a 3rd return field on it — that function's "<rig>/
# <branch>\t<sha>" contract is depended on verbatim by two callers (this
# file's own Step 3 and derive_rig_from_comments), and re-splitting a 3-tuple
# at the call sites risked corrupting the already-twice-hardened MERGE_SHA
# parse (ga-fic5d, ga-mmdm2) for zero benefit — a new field is safer as a new
# function over the same raw text.
#
# rc1 + no output when the most recent merge comment carries no
# pre_merge_main field at all — an older-format comment (predating this
# fix) or a merge whose own MAIN_HEAD_SHA capture was empty. The caller MUST
# treat that as UNKNOWN, never as "no base needed": Mayor decision (ga-6zkhci,
# 2026-09-15) explicitly rules out guessing a substitute (e.g. MERGE_SHA^,
# fix-attempt-2's bug) when the real pre-merge baseline was never recorded.
#
# The regex requires sha= and pre_merge_main= adjacent on the SAME matched
# line as extract_gate_merge_info's own pattern (not a bare global grep for
# "pre_merge_main=" anywhere in the comment text) — this guarantees whatever
# is returned came from the exact same merge event as the sha
# extract_gate_merge_info returns, never a different, stale comment that
# happens to mention the string.
extract_gate_merge_pre_main() {
  local text="$1" line sha
  line=$(printf '%s\n' "$text" \
    | grep -oE 'merged to [a-z_]+/[A-Za-z0-9_.-]+ \(sha=[0-9a-f]{7,40}\) \(pre_merge_main=[0-9a-f]{7,40}\)' \
    | tail -1)
  [ -n "$line" ] || return 1
  sha=$(printf '%s' "$line" | sed -E 's#.*\(pre_merge_main=([0-9a-f]{7,40})\).*#\1#')
  [ -n "$sha" ] || return 1
  printf '%s' "$sha"
}

# derive_rig_from_comments <bd_comments_text> — echoes just the <rig> segment
# of the MOST RECENT authoritative gate-dispatcher merge comment, by
# delegating entirely to extract_gate_merge_info() above (one source of
# truth for "what does a real gate-merge comment look like", not two). rc1 +
# no output when no such comment exists, exactly mirroring
# extract_gate_merge_info's own contract.
#
# ga-aqqj0: this REPLACES a second, looser, independently-drifted regex that
# used to live inline at this file's Step 2 (rig resolution) —
#   grep -oE "merged to [a-z_]+/main" | head -1
# — matched against ALL of a story's comment text concatenated together, with
# two compounding defects:
#   1. No "(sha=...)" anchor, so it also matched incidental HUMAN PROSE that
#      merely QUOTES a gate comment while narrating something else — e.g. a
#      Mayor comment retelling '...citando "code merged to origin/main —
#      commit-in-origin-main [a43d1a267]"' while explaining what a DIFFERENT
#      bot (merged-bead-janitor) had written. "origin" there is the git
#      REMOTE name (see that janitor's own boilerplate phrasing), never a
#      rig — but the regex cannot tell prose-about-a-comment from the
#      dispatcher's own comment.
#   2. `head -1` (first match across the WHOLE history) instead of `tail -1`
#      (most recent) — so that early, incidental false match could shadow a
#      later, real, well-formed "merged to gascity/main (sha=...)" comment
#      from the actual gate dispatcher.
# Live proof: ga-dv2gk resolved RIG="origin" this way, and no runbook entry
# for "origin" will ever exist — Step 3 (deploy_cmd lookup) HALTED on a
# 5-minute retry loop, 18 identical "no deploy_cmd for rig 'origin'" comments
# in 1 hour, even though the story's real fix was already merged to gascity's
# actual main. See story-delivery.selftest.sh section 5b for the regression
# test against this exact comment shape.
derive_rig_from_comments() {
  local text="$1" info
  info=$(extract_gate_merge_info "$text") || return 1
  printf '%s' "${info%%/*}"
}

# story_merge_verdict <gdir> <container> <branch_ref> <sha> — echoes
# "verified"|"not-ancestor"|"unresolvable"; rc0 iff "verified". Content check:
# does <branch_ref> (e.g. origin/main, already fetched by the caller) CONTAIN
# <sha> (the commit the gate said it merged)? Fails closed to "unresolvable"
# (rc1) if either <sha> or <branch_ref> cannot be resolved in <gdir> at all —
# unresolvable is not proof of absence, but it is also not proof of merge, so
# it must never be treated the same as "verified" (ga-mmdm2:
# "não consegui verificar" and "verifiquei e está ok" must not produce the
# same result).
#
# DISTINCT from this file's existing post-deploy staleness check (~line 860,
# `merge-base --is-ancestor "$STALE_REF" HEAD`) — that asks "is the LOCAL
# runtime tree fresh relative to origin" (ga-rhtu), already assuming origin has
# the fix. This asks the prior question: did the story's own commit reach
# origin's main AT ALL (ga-mmdm2). Both gaps are real and different.
#
# ga-d5rrr: strict ancestry ALONE false-negatives when <sha>'s own commit was
# rebased or squashed before landing — the same content reaches <branch_ref>
# under a DIFFERENT sha (new parent ⇒ new hash even though the diff is
# identical), so <sha> is never an ancestor even though nothing it carries is
# actually missing. Per the ga-d5rrr bug report, the Mayor's manual triage hit
# this exact false reading on 4 beads in one day (2026-09-01:
# wa-uc0uw/wa-96eth/wa-llxua/wa-shfen) — `git merge-base --is-ancestor` said
# "not merged" while `git cherry origin/main origin/<branch>` showed zero
# pending commits (content 100% delivered); this repo's own
# gate-passed-not-mean-merged-never-verifies incident log independently
# confirms the SAME false-negative shape already occurred live against THIS
# function (story_merge_verdict, ga-fgdmol addendum, 2026-08-16 — squash
# merge, sha mismatch, correct fix identified there as "verify by content").
# The check below mirrors the SAME patch-id / content-equivalence technique
# already proven live in merged-bead-janitor.sh's content_in_main()
# (wa-fvxj1: squash, count 0 → correctly treated as merged) — reimplemented
# here rather than shared, since the two scripts don't currently cross-source
# each other's functions. A cherry-pick right-only count of 0 means every
# commit reachable from <sha> but not <branch_ref> has an equivalent-patch
# commit ALREADY on <branch_ref> — i.e. nothing <sha> carries is actually
# missing from it.
story_merge_verdict() {
  local gdir="$1" container="$2" branch_ref="$3" sha="$4"
  git_in "$gdir" "$container" rev-parse -q --verify "${sha}^{commit}" >/dev/null 2>&1 || { echo "unresolvable"; return 1; }
  git_in "$gdir" "$container" rev-parse -q --verify "$branch_ref" >/dev/null 2>&1 || { echo "unresolvable"; return 1; }
  if git_in "$gdir" "$container" merge-base --is-ancestor "$sha" "$branch_ref" 2>/dev/null; then
    echo "verified"
    return 0
  fi
  local cherry_count
  cherry_count=$(git_in "$gdir" "$container" rev-list --count --cherry-pick --right-only "${branch_ref}...${sha}" 2>/dev/null || echo "ERR")
  if [ "$cherry_count" = "0" ]; then
    echo "verified"
    return 0
  fi
  echo "not-ancestor"
  return 1
}

# task_reconciler_delivery_repo <bead_store> <bead_id> <rig_list_json> — ga-qgpmnvh.
# The store that HOLDS a bead is not always the repo its code was delivered to
# (ps-store beads delivered in whatsapp_automation / lexbh). The gate's own PASSED
# comment says where it merged ("merged to <rig>/<branch> (sha=…)"); this reads the
# LAST one and prints "<rig>\t<rig_path>\t<default_branch>" (branch from the rig
# list, not from the comment text). It only says WHERE to look: the caller still has
# to find a commit scoped to the bead on that repo's main.
#   rc 0  another repo to look at
#   rc 1  no other repo: no merge comment, or it names the bead's own store or a rig
#         that is not in the rig list
#   rc 2  cannot tell: the bead or the rig list is unreadable, or the rig's path is gone
task_reconciler_delivery_repo() {
  local store="$1" bead_id="$2" rig_list="$3" json text info rig row path branch
  [ -n "$rig_list" ] || return 2
  # vazio → rc 2 (bd não respondeu a bead); falhou/ilegível → rc 2: a bead fica aberta
  json=$(bd -C "$store" show "$bead_id" --json --include-comments 2>/dev/null) || return 2
  [ -n "$json" ] || return 2
  # vazio → sem comentários, rc 1 abaixo; falhou/ilegível (não é esta bead, JSON quebrado) → rc 2
  text=$(printf '%s' "$json" | jq -r --arg id "$bead_id" '(if type=="array" then .[0] else . end)
    | if .id == $id then ([.comments[]?.text // empty] | join("\n")) else error("not this bead") end' 2>/dev/null) || return 2
  info=$(extract_gate_merge_info "$text") || return 1
  rig="${info%%/*}"
  # vazio → o rig citado não está na lista, rc 1; falhou/ilegível → rc 2
  row=$(printf '%s' "$rig_list" | jq -r --arg n "$rig" 'first(.rigs[] | select(.name==$n)) | [.path, (.default_branch // "main")] | @tsv' 2>/dev/null) || return 2
  [ -n "$row" ] || return 1
  path="${row%%$'\t'*}"
  branch="${row#*$'\t'}"
  [ "$path" != "$store" ] || return 1
  [ -d "$path" ] || return 2
  printf '%s\t%s\t%s' "$rig" "$path" "$branch"
}

# task_reconciler_fetch_once <rig_path> <git_dir> <is_container> <branch> — fetch a rig's
# <branch> at most once per sweep (TASK_FETCHED_STORES). A failed fetch is only warned:
# the caller then verifies against the last-known origin ref.
task_reconciler_fetch_once() {
  case " ${TASK_FETCHED_STORES:-} " in *" $1 "*) return 0 ;; esac
  timeout 30 sh -c '
    if [ "$3" = "1" ]; then git --git-dir="$1" fetch origin "$2" --quiet; else git -C "$1" fetch origin "$2" --quiet; fi
  ' _ "$2" "$4" "$3" 2>/dev/null \
    || warn "Task reconciler: fetch origin/$4 failed/timed out for $1 (non-fatal — verifying against last-known ref)."
  TASK_FETCHED_STORES="${TASK_FETCHED_STORES:-} $1"
}

# gate_delivery_looks_partial() and its helpers (_gate_delivery_header_class,
# _gate_delivery_list_run, plus v4's _gate_delivery_norm/_enumerates/
# _item_is_verification/_run_verdict) used to be copy-pasted here, with a
# comment claiming they mirrored quality-gate-guard.sh's copy "VERBATIM...
# kept in sync by inspection". That claim went stale — guard.sh advanced to
# v4 (ga-cjrxh: catches UPPERCASE lettered lists and title-level enumeration;
# AC3: distinguishes an empty body from an evaluated-and-clean one on stderr)
# while this copy stayed at v3 — and nothing caught the drift, because the
# comment itself told the next reader to stop looking (ga-3k70w2). Source the
# real implementation instead of maintaining a second one to drift, same
# pattern quality-gate-dispatcher.sh already uses for this exact file (see
# its GATE_GUARD_LIB_ONLY source, ga-bnu1). Resolved relative to this
# script's own location (not $GC_CITY) so a caller running from a review
# worktree still pairs with the guard.sh from the SAME checkout.
# ga-q4sadt: `2>/dev/null || true` does NOT guard this. `source` is a POSIX
# special builtin, and this file runs under `set -euo pipefail` (L32) — an
# unreadable target kills the shell IMMEDIATELY, before `|| true` is ever
# evaluated (measured on /bin/bash 3.2.57: `source /missing.sh 2>/dev/null ||
# true; echo REACHED` exits 1, REACHED never prints). A briefly missing or
# desynced quality-gate-guard.sh sibling — the exact partial-deploy failure
# class packs/town-deltas/assets/ has hit before — would silently kill this
# script's entire top-level init, before any log/warn call exists: the
# delivery reconciler goes dark every launchd cycle, and merged beads never
# close, with nothing anywhere explaining why. Same defect ga-vmn7kv already
# fixed in pilot-dispatcher.sh/context-check-dispatcher.sh; this file and
# quality-gate-dispatcher.sh were the two pre-existing instances left out of
# that diff on purpose (scope). Check readability BEFORE sourcing instead:
# `[ -r ]`, not `[ -f ]` — an existing-but-unreadable file still kills a bare
# `source` (measured: exit 1, "Permission denied"). stderr on the source
# itself is intentionally NOT suppressed: a corrupt sibling (syntax error)
# should be loud, not silent — that's a deploy fault, not a legitimate
# absence.
_STORY_DELIVERY_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_STORY_DELIVERY_GUARD_SIB="${_STORY_DELIVERY_SELF_DIR}/quality-gate-guard.sh"
if [ -r "$_STORY_DELIVERY_GUARD_SIB" ]; then
  GATE_GUARD_LIB_ONLY=1 source "$_STORY_DELIVERY_GUARD_SIB"
fi
# ga-rj7b1a: Step 6 runs the rig's prod tests, which can be heavy suites (pytest, the
# pilot selftest). Lower THIS process's priority now (ni 15) so everything it spawns
# inherits it and never competes with Dolt / the supervisor on equal terms. Safe for
# this driver: daemons are restarted through `launchctl kickstart` (launchd-owned, so
# they do not inherit); the driver itself is not latency-critical. Same readability
# rule as the sibling above: a missing helper must not kill the init — the priority is
# a courtesy, so it degrades to "runs at the inherited priority", never to "no delivery".
_STORY_DELIVERY_HSG_SIB="${_STORY_DELIVERY_SELF_DIR}/heavy-selftest-guard.sh"
if [ -r "$_STORY_DELIVERY_HSG_SIB" ]; then
  source "$_STORY_DELIVERY_HSG_SIB"
  heavy_selftest_lowprio
fi
unset _STORY_DELIVERY_SELF_DIR _STORY_DELIVERY_GUARD_SIB _STORY_DELIVERY_HSG_SIB
# guard.sh sets its OWN LOG=$LOG_DIR/quality-gate-guard.log at source time —
# restore ours (GC_CITY/LOG_DIR are already identical in both files, so only
# LOG needs it). Mirrors quality-gate-dispatcher.sh's identical restore right
# after its own guard.sh source (ga-l47b7) — without it this script's own log
# output would silently start flowing into quality-gate-guard.log instead.
LOG="$LOG_DIR/story-delivery.log"

# ── ga-kqdrpdz: re-check a delivery:pending-restart hold ─────────────────────────────────
# quality-gate-dispatcher.sh (ga-l7n3v) holds a merged bug/task bead as delivery:pending-restart
# when a long-lived daemon may still run pre-merge code, and says so in a comment ("... but NOT
# closing (ga-l7n3v): daemon verification <VERDICT> ..." + a "Refresh detail:" block of KEY=VALUE
# lines straight from daemon-refresh.sh). Step 1b used to just log "NOT closing" on every sweep and
# never look again: on 10/12 23 of 24 held WA beads had every daemon already restarted after the
# merge (0 stale), days earlier. These helpers re-read the daemons NAMED in that comment and decide.
# Two verdicts per daemon, fresh or hold; a hold's text says whether it was PROVED stale or could
# not be told at all (unknown) — the two are never merged into "fresh". Only "every daemon of every
# hold comment is fresh" releases; stale and unknown both keep the hold.

# task_pending_restart_holds <comments_json>
#   One JSON object per daemon-hold comment (stdout): {sha, rig, verdict, kv:{KEY:VALUE}}. kv is the
#   column-0 KEY=VALUE lines of the comment (a log line that merely mentions GUARDED=x starts with
#   "[daemon-refresh]" and is not one). No hold comment (or JSON that is not an array of comments)
#   prints nothing; the caller reads that as "cannot tell", never as "nothing held".
task_pending_restart_holds() {
  # A hold comment is only recognised by the dispatcher's EXACT first line (quality-gate-dispatcher.sh,
  # the ga-l7n3v comment): "Quality gate PASSED and branch <b> merged to <rig>/<branch> (sha=<40 hex>)
  # [(pre_merge_main=<40 hex>)] — but NOT closing (ga-l7n3v): daemon verification <VERDICT> ...".
  # Anchored to the start of the comment and to that one line, so the same words quoted further down
  # (or in someone's note) never supply a sha, rig or verdict. The daemon list below still comes from
  # the same comment: this is a guard against a malformed, stale or misattributed comment, not against
  # a hostile bead writer (who could close the bead or drop the label directly anyway).
  printf '%s' "$1" | jq -c '
    (if type == "array" then . else [] end)[]
    | (.text // "") as $t
    | ($t | split("\n")[0]) as $h
    | ((try ($h | capture("^Quality gate PASSED and branch (?<b>\\S+) merged to (?<r>[^/\\s]+)/\\S+ \\(sha=(?<s>[0-9a-f]{40})\\)(?: \\(pre_merge_main=[0-9a-f]{40}\\))? — but NOT closing \\(ga-l7n3v\\): daemon verification (?<v>[A-Z_]+)(?: |$)")) catch null)) as $m
    | select($m != null)
    | {
        sha:     $m.s,
        rig:     $m.r,
        verdict: $m.v,
        kv:      ([ $t | split("\n")[] | select(test("^[A-Z_]+=")) | capture("^(?<k>[A-Z_]+)=(?<v>.*)$") | {(.k): .v} ] | add // {})
      }' 2>/dev/null || true
}

# task_pending_restart_daemon_state <runtime_dir> <merge_sha> <label> <probe_line>
#   <probe_line> = the PROBE_LSTART= payload daemon-refresh.sh printed ("<label>=<state> ...").
#   Prints ONE line: "fresh|<evidence>" or "hold|<why>". Always rc 0.
#   state: <epoch> = start of the live process, pinned to the runtime checkout — fresh only when the
#   checkout's HEAD at that second (reflog, runtime_head_at_epoch; ga-8hfols) already CONTAINS the
#   merge; stale when it does not. NOTLOADED / SCHEDULED = nothing is serving old code: fresh.
#   UNPINNED (a clone outside the checkout: extra_runtime_roots), no state at all, an unreadable
#   state, a start older than the reflog remembers, a merge commit the checkout does not have: hold.
task_pending_restart_daemon_state() {
  local rt="$1" sha="$2" l="$3" probe="$4" tok st="" seen="" unpinned=0 h rc ep_date
  for tok in $probe; do
    case "$tok" in
      "$l"=*)
        case "${tok#*=}" in UNPINNED) unpinned=1 ;; esac
        case " $seen " in *" ${tok#*=} "*) ;; *) seen="$seen ${tok#*=}" ;; esac
        ;;
    esac
  done
  seen="${seen# }"
  if [ "$unpinned" = "1" ]; then echo "hold|$l: its start time is no proof — the code it runs is not positively the runtime checkout (extra_runtime_roots clone, or the plist cannot be read)"; return 0; fi
  if [ -z "$seen" ]; then echo "hold|$l: the probe did not report it (no live pid, start time unreadable, or an answer that never came) — unknown, not fresh"; return 0; fi
  case "$seen" in *" "*) echo "hold|$l: the probe reported conflicting states ($seen)"; return 0 ;; esac
  st="$seen"
  case "$st" in
    NOTLOADED)  echo "fresh|$l: not loaded in launchd — no process serves old code"; return 0 ;;
    SCHEDULED)  echo "fresh|$l: scheduled job with no live process — its next run loads the merged code"; return 0 ;;
  esac
  case "$st" in *[!0-9]*|'') echo "hold|$l: unreadable probe state '$st'"; return 0 ;; esac
  # vazio → o reflog não tem entrada anterior ao início: hold; falhou/ilegível → hold (nunca "fresh")
  h="$(runtime_head_at_epoch "$rt" "$st" 2>/dev/null || true)"
  if [ -z "$h" ]; then echo "hold|$l: started at epoch $st, before anything the runtime checkout's reflog remembers (or the reflog is unreadable) — cannot prove which code it runs"; return 0; fi
  # vazio/falhou → o commit do merge não existe neste checkout: unknown (hold), não "stale provado"
  if ! git -C "$rt" rev-parse --verify -q "${sha}^{commit}" >/dev/null 2>&1; then
    echo "hold|$l: the merge commit ${sha:0:9} is not in the runtime checkout — cannot compare"; return 0
  fi
  rc=0
  git -C "$rt" merge-base --is-ancestor "$sha" "$h" >/dev/null 2>&1 || rc=$?
  ep_date="$(date -r "$st" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "epoch $st")"
  case "$rc" in
    0) echo "fresh|$l: started $ep_date (epoch $st), checkout then at ${h:0:9} ⊇ merge ${sha:0:9}" ;;
    1) echo "hold|$l: process started $ep_date (epoch $st) when the runtime checkout was at ${h:0:9}, which does NOT contain the merge ${sha:0:9} — still running pre-merge code" ;;
    *) echo "hold|$l: git could not compare ${h:0:9} with the merge ${sha:0:9} (rc $rc)" ;;
  esac
  return 0
}

# task_commit_scoped_to_bead <runtime_dir> <sha> <bead_id>
#   rc 0 iff the commit's subject names the bead id as a whole token ("fix(wa-x1): ..." — not the
#   sibling "wa-x1.4", not a longer id). The hold comment's sha is free text; tying it to a commit
#   that is THIS bead's keeps a comment that cites some other (older) commit from setting the bar the
#   daemons are measured against. Unreadable or empty → rc 1 (not scoped = hold).
task_commit_scoped_to_bead() {
  local rt="$1" sha="$2" bid="$3" subj esc
  case "$bid" in ''|*[!A-Za-z0-9.-]*) return 1 ;; esac
  subj="$(git -C "$rt" log -1 --format=%s "$sha" 2>/dev/null)" || return 1
  [ -n "$subj" ] || return 1
  esc="${bid//./\\.}"
  printf '%s\n' "$subj" | grep -Eq "(^|[^A-Za-z0-9._-])${esc}([^A-Za-z0-9_.-]|\\.?$)"
}

# task_pending_restart_read <hold_record_json> <jq filter that yields ONE value>
#   Prints the value as text and returns 0 when the jq ANSWERED (an empty string is a real answer: the field is
#   there and empty). Returns 1 — printing nothing — when it did NOT answer (the process failed to start, died, or
#   printed nothing). The caller must treat rc 1 as "cannot tell" (hold), never as "empty": a read that failed and
#   one that came back empty were the same value before ga-oboc1t5 (`jq ... || true`), so a failed read of
#   FRESH_FAIL looked clean and a failed read of GUARDED looked like "no daemon to prove". The trailing "." the filter
#   appends is how "answered with an empty value" is told from "answered nothing": $(...) strips newlines, not a dot.
task_pending_restart_read() {
  local out
  out="$(printf '%s' "$1" | jq -r "(${2}) | tostring | . + \".\"" 2>/dev/null)" || return 1
  case "$out" in *.) printf '%s' "${out%.}" ;; *) return 1 ;; esac
}

# task_pending_restart_why <answer> <what>
#   Text for the "why" list when a helper's answer was not "release|...": the part after "hold|", or — when there is
#   none (the helper died and answered nothing, answered a bare "hold|", or answered something else) — a sentence
#   that says so. Never empty: the reconfirm used to decide hold by "is the why text non-empty", so a helper that
#   answered NOTHING dropped out of the decision and another hold record's release carried the bead (ga-oboc1t5).
task_pending_restart_why() {
  local ans="$1" what="$2"
  case "$ans" in
    hold\|?*) printf '%s' "${ans#hold|}" ;;
    '')       printf '%s' "$what answered nothing (it died or could not run) — no answer is a hold" ;;
    'hold|')  printf '%s' "$what answered a hold with no reason — treated as a hold" ;;
    *)        printf '%s' "$what answered something that is neither release| nor hold| ('${ans:0:80}') — treated as a hold" ;;
  esac
}

# task_pending_restart_job_state <hold_record_json> <hold_number>
#   ga-4js5ffz: re-checks ONE JOB_NOT_INSTALLED hold (a scheduled-job plist the deploy brought that was not
#   installed/loaded when the gate looked). Before this the hold was never looked at again: on 17/12 three
#   WA beads stood 1-3 days with the plist already installed and loaded (the "no ar ≤2h" metric read 55,6%).
#   Prints ONE line, always rc 0: "release|<evidence>" or "hold|<why>".
#   Release needs ALL of:
#     - the hold is the job gap, optionally with ONE more thing the caller can prove: FRESH_FAIL is present and
#       empty; GUARDED is present and agrees with the verdict the helper demoted to "AND ALSO (<v>)" (empty with
#       OK/SKIPPED; a daemon list with NEEDS_GUARDED_RESTART, whose proof the caller then adds — a loaded job
#       does not fix a daemon still running old code); any other demoted verdict holds. A field that is ABSENT
#       (a comment older than the field) is "cannot tell", not "empty".
#     - the jobs it waits for are read from the REASON line the helper wrote (daemon-refresh.sh Step 1b builds it:
#       "... — missing from <dir>: <labels>" and "... — present but not loaded (launchctl list): <labels>"), only
#       from the part BEFORE "— AND ALSO (", and every label is a plain launchd label (anything else holds).
#     - for each label, the same two facts daemon-refresh.sh checks at Step 1b: <LaunchAgents>/<label>.plist is
#       there AND `launchctl list <label>` answers 0.
#   Three states, never merged: loaded (rc 0) releases; launchd says the service does not exist (rc 113) is
#   "not loaded"; anything else (another rc, a timeout, no launchctl binary) is "could not tell". Both hold.
#   Installed+loaded is all JOB_NOT_INSTALLED ever meant — it is NOT proof a run completed (daemon-refresh.sh header,
#   point 12), and the release comment says so.
task_pending_restart_job_state() {
  local rec="$1" n="$2" has guarded ff reason head also seg rest l labels="" la lc tmo="" rc out evid="" why=""
  # vazio/falhou ao ler os campos → hold (o jq não respondeu); ausente ≠ vazio (comentário de antes dos campos)
  has="$(printf '%s' "$rec" | jq -r '(.kv // {}) | if (has("GUARDED") and has("FRESH_FAIL") and has("REASON")) then "1" else "0" end' 2>/dev/null || true)"
  if [ "$has" != "1" ]; then echo "hold|hold #$n (JOB_NOT_INSTALLED) lacks the GUARDED / FRESH_FAIL / REASON fields (or they could not be read) — cannot tell the job gap was its only problem"; return 0; fi
  # vazio → o campo está lá e vazio (nenhum daemon / nenhuma falha); falhou (o jq não respondeu) → hold: a leitura que
  # falhou nunca vale "vazio" (ga-oboc1t5) — FRESH_FAIL lido como limpo ou GUARDED lido como "nenhum daemon" soltaria a retenção
  guarded="$(task_pending_restart_read "$rec" '.kv.GUARDED // ""')" \
    || { echo "hold|hold #$n (JOB_NOT_INSTALLED): the GUARDED field could not be read (the jq did not answer) — a failed read is not an empty daemon list"; return 0; }
  guarded="${guarded//[[:space:]]/}"
  ff="$(task_pending_restart_read "$rec" '.kv.FRESH_FAIL // ""')" \
    || { echo "hold|hold #$n (JOB_NOT_INSTALLED): the FRESH_FAIL field could not be read (the jq did not answer) — a failed read is not a clean one"; return 0; }
  ff="${ff//[[:space:]]/}"
  if [ -n "$ff" ]; then echo "hold|hold #$n (JOB_NOT_INSTALLED) also lists daemons that restarted without becoming fresh (FRESH_FAIL='${ff}') — a loaded job does not settle them"; return 0; fi
  # vazio → REASON sem texto (cai em "nenhum rótulo legível": hold); falhou → hold já aqui, com o motivo certo
  reason="$(task_pending_restart_read "$rec" '.kv.REASON // ""')" \
    || { echo "hold|hold #$n (JOB_NOT_INSTALLED): the REASON field could not be read (the jq did not answer)"; return 0; }
  head="$reason"; also=""
  case "$reason" in
    *" — AND ALSO ("*)
      head="${reason%% — AND ALSO (*}"
      also="${reason#*" — AND ALSO ("}"; also="${also%%)*}"
      ;;
  esac
  # GUARDED and the demoted verdict have to agree: a daemon list needs AND ALSO (NEEDS_GUARDED_RESTART) (the caller then
  # owes that daemon its own proof), and AND ALSO (NEEDS_GUARDED_RESTART) with an empty list contradicts itself.
  case "$also" in
    ''|OK|SKIPPED)
      if [ -n "$guarded" ]; then echo "hold|hold #$n (JOB_NOT_INSTALLED) lists GUARDED='${guarded}' but its REASON says AND ALSO (${also:-none}) — the record disagrees with itself"; return 0; fi ;;
    NEEDS_GUARDED_RESTART)
      if [ -z "$guarded" ]; then echo "hold|hold #$n (JOB_NOT_INSTALLED) says AND ALSO (NEEDS_GUARDED_RESTART) but GUARDED is empty — the record disagrees with itself"; return 0; fi ;;
    *) echo "hold|hold #$n (JOB_NOT_INSTALLED) carries another verdict ('$also') that this re-check does not settle"; return 0 ;;
  esac
  # vazio → nenhum rótulo legível: hold (não sei quais jobs ela espera)
  while IFS= read -r seg; do
    case "$seg" in
      "missing from "*|"present but not loaded (launchctl list):"*) rest="${seg#*:}" ;;
      *) continue ;;
    esac
    while IFS= read -r l; do
      [ -n "$l" ] || continue
      # rótulo = nome simples de launchd; qualquer outra coisa (caminho, ;, $, espaço colado...) segura e nunca chega ao launchctl
      case "$l" in *[!A-Za-z0-9._-]*|[.-]*) echo "hold|hold #$n (JOB_NOT_INSTALLED) names a job label with unexpected characters ('$l')"; return 0 ;; esac
      case " $labels " in *" $l "*) ;; *) labels="$labels $l" ;; esac
    done <<< "$(printf '%s\n' "$rest" | tr -s ' \t' '\n\n')"
  done <<< "${head// — /$'\n'}"
  labels="${labels# }"
  if [ -z "$labels" ]; then echo "hold|hold #$n (JOB_NOT_INSTALLED) names no readable job label in its REASON — cannot tell which jobs it waits for"; return 0; fi
  # vazio → sem LAUNCH_AGENTS_DIR e sem HOME não sei onde ficam os plists: hold (sob set -u o $HOME sem valor matava o ajudante
  # sem resposta nenhuma — ga-oboc1t5)
  la="${LAUNCH_AGENTS_DIR:-}"
  if [ -z "$la" ]; then
    [ -n "${HOME:-}" ] || { echo "hold|hold #$n (JOB_NOT_INSTALLED): neither LAUNCH_AGENTS_DIR nor HOME is set — cannot tell where the plists live"; return 0; }
    la="$HOME/Library/LaunchAgents"
  fi
  lc="${LAUNCHCTL_BIN:-launchctl}"
  command -v timeout >/dev/null 2>&1 && tmo="timeout 20"
  for l in $labels; do
    if [ ! -f "$la/$l.plist" ]; then why="${why}${why:+; }$l: no $l.plist in $la — not installed"; continue; fi
    rc=0
    # falhou/ilegível (rc ≠ 0,113; timeout; sem binário) → "could not tell": hold, e nunca igual a "not loaded"
    out="$($tmo "$lc" list "$l" 2>&1)" || rc=$?
    case "$rc" in
      0)   evid="${evid}${evid:+; }$l: plist in $la and loaded in launchd (launchctl list rc 0)" ;;
      113) why="${why}${why:+; }$l: not loaded — launchd has no such service (launchctl list rc 113)" ;;
      *)   why="${why}${why:+; }$l: could not tell whether launchd has it loaded (launchctl list rc $rc)" ;;
    esac
  done
  if [ -n "$why" ]; then echo "hold|$why"; return 0; fi
  if [ -z "$evid" ]; then echo "hold|nothing was proven (no job evaluated)"; return 0; fi
  echo "release|$evid"
}

# task_pending_restart_guarded_state <hold_record_json> <hold_number> <bead_id> <refresh_helper>
#   The daemon half of the re-check, one hold record at a time (it used to be inline in the reconfirm loop;
#   ga-4js5ffz moved it out because a JOB_NOT_INSTALLED hold that ALSO lists a GUARDED daemon owes this proof too).
#   Prints ONE line, always rc 0: "release|<evidence>" (every named daemon fresh) or "hold|<why>".
task_pending_restart_guarded_state() {
  local rec="$1" n="$2" bid="$3" helper="$4"
  local sha rig labels fallback rt extra out probe l res evid="" whys=""
  sha="$(printf '%s' "$rec" | jq -r '.sha // ""' 2>/dev/null || true)"
  rig="$(printf '%s' "$rec" | jq -r '.rig // ""' 2>/dev/null || true)"
  if [ ! -r "$helper" ]; then echo "hold|the daemon-refresh helper is not readable ($helper)"; return 0; fi
  case "$sha" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) [ "${#sha}" = "40" ] || sha="" ;; *) sha="" ;; esac
  if [ -z "$sha" ] || [ -z "$rig" ]; then echo "hold|hold #$n names no merge sha / rig"; return 0; fi
  # o nome do rig vai parar no get_runbook_field (um heredoc de python): só caracteres de nome de rig
  case "$rig" in *[!A-Za-z0-9._-]*) echo "hold|hold #$n names a rig with unexpected characters"; return 0 ;; esac
  # vazio → o comentário não tem os campos finos: cai na lista GUARDED inteira; falhou (o jq não respondeu) → hold, e NÃO cai na
  # lista inteira — uma leitura que falhou não é "campo vazio" (ga-oboc1t5)
  labels="$(task_pending_restart_read "$rec" '[(.kv.GUARDED_OWN // ""), (.kv.GUARDED_SYMBOL_CONFIRMED // ""), (.kv.GUARDED_SYMBOL_NOT_COMPUTED // "")] | join(" ")')" \
    || { echo "hold|hold #$n: the daemon list (GUARDED_OWN / GUARDED_SYMBOL_*) could not be read (the jq did not answer)"; return 0; }
  labels="$(printf '%s\n' $labels | awk 'NF && !s[$0]++' | tr '\n' ' ')"
  if [ -z "${labels// /}" ]; then
    fallback="$(task_pending_restart_read "$rec" '.kv.GUARDED // ""')" \
      || { echo "hold|hold #$n: the GUARDED list could not be read (the jq did not answer)"; return 0; }
    labels="$(printf '%s\n' $fallback | awk 'NF && !s[$0]++' | tr '\n' ' ')"
  fi
  labels="${labels% }"
  if [ -z "$labels" ]; then echo "hold|hold #$n lists no daemon (GUARDED empty) — nothing to prove it against"; return 0; fi
  case "$labels" in *[!A-Za-z0-9._\ -]*) echo "hold|hold #$n lists a label with unexpected characters"; return 0 ;; esac
  # vazio/falhou → sem checkout de runtime do rig: hold
  rt="$(get_runbook_field "$rig" "runtime_dir" 2>/dev/null | head -1 || true)"
  if [ -z "$rt" ] || [ ! -d "$rt" ] || [ "$rt" = "${GC_CITY:-}" ]; then echo "hold|rig '$rig' has no usable runtime checkout (runtime_dir='$rt')"; return 0; fi
  # vazio/falhou ao ler o commit → não é da bead: hold (o sha do comentário é texto livre)
  if ! task_commit_scoped_to_bead "$rt" "$sha" "$bid"; then
    echo "hold|hold #$n cites ${sha:0:9}, which is not a commit of $bid in the runtime checkout (its subject does not name the bead, or the commit is unknown there) — the comment's sha is not trusted on its own"; return 0
  fi
  # vazio → o rig não tem raízes extras; falhou (rc ≠ 0) → hold: sem elas o probe rodaria com menos raízes do que o rig declara
  extra="$(get_runbook_field "$rig" "extra_runtime_roots" 2>/dev/null)" \
    || { echo "hold|the rig '$rig' extra_runtime_roots could not be read from the runbook (rc $?)"; return 0; }
  extra="$(printf '%s' "$extra" | tr '\n' ' ')"
  extra="${extra%"${extra##*[![:space:]]}"}"   # rtrim: the probe reads it as a space-separated list
  # vazio → o helper não imprimiu a linha: hold; falhou (rc≠0 / timeout) → hold
  out="$(PROBE_LSTART_LABELS="$labels" RUNTIME_DIR="$rt" EXTRA_RUNTIME_ROOTS="$extra" timeout 90 bash "$helper" 2>/dev/null)" \
    || { echo "hold|the daemon-refresh probe failed or timed out for rig '$rig'"; return 0; }
  case $'\n'"$out" in
    *$'\n'PROBE_LSTART=*) ;;
    *) echo "hold|the daemon-refresh probe printed no PROBE_LSTART line (an older helper, or one that died) — no answer is not 'fresh'"; return 0 ;;
  esac
  probe="$(printf '%s\n' "$out" | sed -n 's/^PROBE_LSTART=//p' | tail -1)"
  for l in $labels; do
    res="$(task_pending_restart_daemon_state "$rt" "$sha" "$l" "$probe")"
    case "$res" in
      fresh\|*) evid="${evid}${evid:+; }${res#fresh|}" ;;
      *)        whys="${whys}${whys:+; }${res#hold|}" ;;
    esac
  done
  if [ -n "$whys" ]; then echo "hold|$whys"; return 0; fi
  if [ -z "$evid" ]; then echo "hold|nothing was proven (no daemon evaluated)"; return 0; fi
  echo "release|$evid"
}

# task_pending_restart_reconfirm <store> <bead_id> <refresh_helper>
#   Re-reads the daemons named by EVERY daemon-hold comment on the bead and asks daemon-refresh.sh
#   (probe mode, PROBE_LSTART_LABELS) how each one runs now. Prints ONE line: "release|<evidence>"
#   (every daemon fresh) or "hold|<why>" (anything else). Always rc 0 — an error is a hold.
#   Which daemons: GUARDED_OWN (OWN-FILE-CHANGED) + GUARDED_SYMBOL_CONFIRMED + GUARDED_SYMBOL_NOT_COMPUTED;
#   when the comment has none of those, the whole GUARDED list. (NOT_COMPUTED is in because "the
#   call-graph check did not run" is not evidence the daemon is unaffected.) A NEEDS_GUARDED_RESTART hold is
#   re-checkable by a process start time; a JOB_NOT_INSTALLED hold by launchd's own state
#   (task_pending_restart_job_state, ga-4js5ffz); DEPLOY_FAILED / ... stay manual.
task_pending_restart_reconfirm() {
  local store="$1" bid="$2" helper="$3"
  local cj holds rec verdict gd res evid="" whys="" n=0 held=0
  # vazio → nenhum comentário de retenção: hold; falhou → hold (o bd não respondeu)
  cj="$(bd -C "$store" comments "$bid" --json 2>/dev/null)" || { echo "hold|the bead's comments could not be read (bd failed)"; return 0; }
  holds="$(task_pending_restart_holds "$cj")"
  if [ -z "$holds" ]; then echo "hold|no readable daemon-hold comment (ga-l7n3v) on the bead — cannot tell which daemons it waits for"; return 0; fi
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    n=$((n + 1))
    verdict="$(printf '%s' "$rec" | jq -r '.verdict // ""' 2>/dev/null || true)"
    # ga-4js5ffz: a scheduled-job hold is proven by launchd's state, not by a process start time — and a job-only
    # hold does not need the daemon-refresh helper, so the helper is looked at only when a daemon is owed.
    if [ "$verdict" = "JOB_NOT_INSTALLED" ]; then
      # vazio/falhou → o ajudante morreu sem responder: é hold (held=1), não "sem motivo" — quem decide o hold é a flag; o texto do
      # motivo só descreve (ga-oboc1t5: uma resposta vazia deixava o motivo vazio e o release de OUTRA retenção soltava a bead)
      res="$(task_pending_restart_job_state "$rec" "$n")"
      case "$res" in
        release\|*) evid="${evid}${evid:+; }${res#release|}" ;;
        *)          held=1; whys="${whys}${whys:+; }$(task_pending_restart_why "$res" "the job re-check of hold #$n")"; continue ;;
      esac
      # the helper puts a daemon the SAME deploy left stale in GUARDED of this very record (job_state accepted it
      # only together with AND ALSO (NEEDS_GUARDED_RESTART)): that daemon owes the usual start-time proof as well.
      # vazio → a retenção não lista daemon; falhou (o jq não respondeu) → hold: pular a prova do daemon soltaria a bead só pela do job
      if ! gd="$(task_pending_restart_read "$rec" '.kv.GUARDED // ""')"; then
        held=1; whys="${whys}${whys:+; }hold #$n (JOB_NOT_INSTALLED): the GUARDED list could not be re-read (the jq did not answer) — a failed read is not an empty daemon list"
        continue
      fi
      gd="${gd//[[:space:]]/}"
      if [ -n "$gd" ]; then
        res="$(task_pending_restart_guarded_state "$rec" "$n" "$bid" "$helper")"
        case "$res" in
          release\|*) evid="${evid}${evid:+; }${res#release|}" ;;
          *)          held=1; whys="${whys}${whys:+; }$(task_pending_restart_why "$res" "the daemon re-check of hold #$n")" ;;
        esac
      fi
      continue
    fi
    if [ "$verdict" != "NEEDS_GUARDED_RESTART" ]; then echo "hold|hold #$n is '${verdict:-?}', not NEEDS_GUARDED_RESTART or JOB_NOT_INSTALLED — only a daemon-restart hold (process start time) or a scheduled-job hold (launchd state) can be re-checked; the rest stays manual"; return 0; fi
    res="$(task_pending_restart_guarded_state "$rec" "$n" "$bid" "$helper")"
    case "$res" in
      release\|*) evid="${evid}${evid:+; }${res#release|}" ;;
      *)          held=1; whys="${whys}${whys:+; }$(task_pending_restart_why "$res" "the daemon re-check of hold #$n")" ;;
    esac
  done <<< "$holds"
  if [ "$held" = 1 ] || [ -n "$whys" ]; then echo "hold|${whys:-a re-check of the hold gave no reason}"; return 0; fi
  if [ -z "$evid" ]; then echo "hold|nothing was proven (no daemon evaluated)"; return 0; fi
  echo "release|$evid"
}

# task_bead_label_state <store> <bead_id> <label>
#   present | absent | unknown. Reads the bead back from its OWN store (the effect, not the exit code
#   of the write): a payload that is not this bead, or no payload, is "unknown" — never "absent".
task_bead_label_state() {
  local store="$1" bid="$2" label="$3" js st
  # vazio/falhou → unknown (jq sem entrada não imprime nada: isso também é "não sei", nunca "absent")
  js="$(bd -C "$store" show "$bid" --json 2>/dev/null)" || { echo unknown; return 0; }
  st="$(printf '%s' "$js" | jq -r --arg id "$bid" --arg l "$label" '
    (if type == "array" then .[0] else . end) as $b
    | if (($b // {}) | .id // "") != $id then "unknown"
      elif (($b.labels // []) | index($l)) != null then "present"
      else "absent" end' 2>/dev/null || true)"
  case "$st" in present|absent) echo "$st" ;; *) echo unknown ;; esac
}

# task_reconciler_is_partial <already_partial 0|1> <scope_covered_all 0|1> <text> [title]
#   Pure decision (ga-3k70w2 DEFEITO 4): scope_covered:all is an explicit
#   author override and must win even over a PRIOR delivery:partial hold —
#   this sweep applies delivery:partial itself when it holds (see call site),
#   so once held, testing already_partial first meant scope_covered:all could
#   never run again on a later sweep: the exact label the hold-mail tells a
#   human to add then had no effect, holding the bead forever (the real
#   wa-agkop case, 2026-08-16). Order here is deliberate and load-bearing —
#   do not swap it back.
#   Prints partial evidence (if any) on stdout; rc0 iff the bead is partial.
task_reconciler_is_partial() {
  local already_partial="$1" scope_covered_all="$2" text="$3" title="${4:-}"
  if [ "$scope_covered_all" = "1" ]; then
    return 1
  elif [ "$already_partial" = "1" ]; then
    return 0
  else
    gate_delivery_looks_partial "$text" "$title"
  fi
}

# task_max_acts_from <value>
#   ga-itrqx8q: how many candidates ONE Step 1b sweep may act on (close, or re-arm). Always
#   prints a number from 1 to 99 — the caller reads it with $(...), so the WARN goes to stderr.
#   '' (unset) → 10, quietly; 1..99 without sign, zero padding or dot → itself; anything else
#   (0 would switch the reconciler off; -1, 1.5, abc, 007, 100, and a digit string long enough
#   to wrap $(( )) around to 1 or to a negative) → 10 and a WARN.
task_max_acts_from() {
  case "$1" in
    '') echo 10 ;;
    [1-9]|[1-9][0-9]) echo "$1" ;;
    *) warn "TASK_MAX_ACTS_PER_SWEEP='$1' is not an integer from 1 to 99 — using the default 10" >&2; echo 10 ;;
  esac
}

# refino_criteria_status_line <missing_meta>
#   Pure decision (ga-t6wlfb): the Step 8 "Delivery COMPLETE" comment must
#   reflect Step 7's OWN finding about refino metadata (story.estrela_guia,
#   story.equilibrios, story.dashboard), never assert "verified" when Step 7
#   already found (and warned about) fields missing on this same bead in this
#   same delivery run. Previously both COMPLETE templates hardcoded the
#   "verified" line unconditionally, contradicting the WARNING comment posted
#   two seconds earlier by Step 7 whenever $missing_meta was non-empty.
#   <missing_meta>: space-prefixed list of missing field names, or "" if none
#   missing (the exact $MISSING_META value Step 7 already computed).
refino_criteria_status_line() {
  local missing_meta="${1:-}"
  if [ -n "$missing_meta" ]; then
    echo "Refino criteria: INCOMPLETE (missing:$missing_meta) — see WARNING above"
  else
    echo "Criteria verified: estrela_guia, equilibrios, dashboard (see bead metadata)"
  fi
}

# task_reconciler_gate_passed_too_fresh <updated_at_iso> <now_epoch> <min_age_minutes>
#   wa-n27z0: pure decision — rc0 (true) iff the bead's last update is younger
#   than min_age_minutes. The task reconciler (Step 1b below) must not act on a
#   gate:passed non-story bead until enough wall-clock time has passed for the
#   SAME (still-running, NOT crashed) quality-gate-dispatcher.sh invocation
#   that set gate:passed to also finish its own daemon-liveness check and land
#   delivery:pending-restart if a hold applies (ga-l7n3v) — the
#   TASK_PENDING_RESTART veto right below this function's call site only helps
#   once that label actually exists.
#
#   Measured live 2026-09-09 on 5 beads in one morning (wa-olqmv, wa-a5c4g,
#   wa-8oe0t, wa-0161a, wa-f1anj — see wa-n27z0): gate:passed and
#   delivery:pending-restart are set by the SAME dispatcher run, but 391-604s
#   (6.5-10min) apart — quality-gate-dispatcher.sh sets gate:passed EARLY
#   (ga-esbg, so the Pilot stops re-dispatching and story-delivery can pick the
#   bead up), then runs its daemon-liveness check afterward, which can take
#   several minutes. That gap is comfortably longer than this reconciler's own
#   ~5min sweep interval (launchd StartInterval=309s), so the very NEXT sweep
#   after gate:passed reliably raced ahead of the verdict and closed all 5
#   beads before the hold label ever appeared — silently erasing the "daemon
#   still stale" signal the hold exists to preserve (sibling bead wa-omfug:
#   the daemons really were stale, unnoticed for hours as a result).
#
#   updated_at is used as the age anchor rather than a dedicated
#   gate:passed-label-add-timestamp lookup: in every observed case the
#   dispatcher's post-merge bookkeeping (label hygiene, comments,
#   scope:advisory, etc.) lands within the same few-second burst as
#   gate:passed itself, so updated_at is an accurate proxy — and erring toward
#   "looks newer than it really is" only makes this MORE conservative (skips
#   longer), never less safe.
#
#   Delegates the actual arithmetic to age_minutes_of (quality-gate-guard.sh,
#   sourced above this point) — but does NOT trust its fallback for an
#   unparseable timestamp uniformly: age_minutes_of only returns age=0 (safe,
#   "very fresh") for an EMPTY ts via its own early-return; a non-empty but
#   GARBLED ts instead falls through to epoch 0 (1970) internally, which this
#   caller's arithmetic would then read as billions of seconds old — i.e. the
#   UNSAFE direction (treated as ancient, allowed to proceed to close). Caught
#   by this function's own selftest (section 10, story-delivery.selftest.sh)
#   before it ever shipped: a bare shape check below on the exact
#   "YYYY-MM-DDTHH:MM:SSZ" form bd always emits for updated_at intercepts any
#   empty/malformed/unrecognized input and returns "too fresh" (defer)
#   directly, so a garbled timestamp can never reach age_minutes_of's unsafe
#   fallback path at all.
#
#   Cost of this check: a bead waits at least min_age_minutes after gate:passed before
#   this reconciler touches it, and that wait is paid for real — it is not only a
#   crash-recovery fallback to the dispatcher's direct-close (ga-esbg): in a sample of 46
#   gate:passed WA beads closed since 05/12 (the 200 `bd list` returns), 26 were closed here. Same asymmetric-cost
#   reasoning ga-266z8 already uses elsewhere in this file: waiting longer costs delay;
#   closing too early destroys a safety signal that is hard to reconstruct after the
#   fact. (Since ga-itrqx8q a sweep may act on several beads, so the floor is not
#   multiplied by one sweep per bead.)
task_reconciler_gate_passed_too_fresh() {
  local updated_at="$1" now_epoch="$2" min_age_minutes="$3"
  case "$updated_at" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) : ;;
    *) return 0 ;;  # empty, malformed, or unrecognized shape -> too fresh (defer)
  esac
  # ga-fapnl (gate-feedback on this bead's own first attempt): age_minutes_of
  # is sourced CONDITIONALLY above ("if [ -r "$_STORY_DELIVERY_GUARD_SIB" ]")
  # — a transiently unreadable/missing guard.sh sibling (the exact
  # partial-deploy class this file's init comment already documents) leaves
  # the symbol undefined. Calling it anyway from inside this function's own
  # if-condition call site does NOT trip `set -e` (bash exempts if/while/&&/||
  # conditions, recursively into the callee) — the resulting error read as
  # "not too fresh" and proceeded, reproducing the exact race this function
  # exists to close, via a different path than the garbled-timestamp case
  # above. Fail closed the same way: can't verify freshness -> defer.
  type age_minutes_of >/dev/null 2>&1 || return 0
  local age_min
  age_min=$(age_minutes_of "$updated_at" "$now_epoch")
  # Same third-state family as the guard above, one level further in: even
  # with age_minutes_of callable, don't trust its output blind before using
  # it as a `-lt` operand — a non-numeric result (future internal change,
  # unexpected input) must also fail toward "too fresh", not throw an
  # "integer expression expected" that (per the same if-condition exemption
  # above) reads as non-zero -> proceed.
  case "$age_min" in
    ''|*[!0-9]*) return 0 ;;  # non-numeric -> can't compare -> too fresh (defer)
  esac
  [ "$age_min" -lt "$min_age_minutes" ]
}

# task_gate_passed_age_anchor <updated_at_iso_or_empty> <last_event_at_iso_or_empty>
#   wa-x6ggx: PURE picker — returns whichever of the two ISO-8601 timestamps is
#   MORE RECENT. Exists because `bd label add`/`bd label remove` NEVER bump a
#   bead's `updated_at` field (confirmed empirically 2026-09-09 against a live
#   claimed bead: added a label, updated_at was byte-for-byte unchanged) — and
#   gate:passed is ALWAYS applied via `bd label add` (quality-gate-
#   dispatcher.sh:5193), a label-only mutation. So updated_at ALONE can read as
#   arbitrarily OLDER than when gate:passed actually landed, whenever no OTHER
#   genuine (non-label) mutation happens to coincide with it — silently
#   defeating task_reconciler_gate_passed_too_fresh in the UNSAFE direction
#   (looks older than it really is -> proceeds to close before delivery:
#   pending-restart has had time to land, reproducing the exact wa-n27z0 race
#   this whole mechanism exists to close, just via a different anchor bug than
#   either guard that function already hardens against). Live repro: wa-1psgk
#   (2026-09-09 14:38:41-47 BRT) — gate:passed added, the reconciler closed it
#   6 SECONDS later; updated_at read the timestamp of an earlier, unrelated
#   content update because the intervening label additions (gate:queued,
#   gate:reviewing, gate:passed) never touched it.
#
#   Comparison is plain string ">" — safe ONLY because both inputs, once
#   shape-validated, are the fixed-width "YYYY-MM-DDTHH:MM:SSZ" form bd always
#   emits, for which lexicographic order equals chronological order (same
#   assumption task_reconciler_gate_passed_too_fresh's own header already
#   relies on for its shape-check). Repeats that function's tiny case-guard
#   inline rather than factor out a shared helper — this file's established
#   idiom for a 3-line check, see that function itself. An invalid/empty
#   candidate is simply never preferred; if BOTH are invalid/empty, returns
#   the first argument (possibly empty/malformed) unchanged and lets
#   task_reconciler_gate_passed_too_fresh's own shape-check — unchanged —
#   fail closed exactly as it already does today. This function only ever
#   improves the INPUT to that check; it adds no second decision point.
task_gate_passed_age_anchor() {
  local a="$1" b="$2"
  local a_ok=0 b_ok=0
  case "$a" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) a_ok=1 ;;
  esac
  case "$b" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) b_ok=1 ;;
  esac
  if [ "$a_ok" = "1" ] && [ "$b_ok" = "1" ]; then
    if [ "$b" \> "$a" ]; then echo "$b"; else echo "$a"; fi
  elif [ "$b_ok" = "1" ]; then
    echo "$b"
  else
    echo "$a"
  fi
}

# task_bead_last_event_at <store> <bead_id>
#   wa-x6ggx: thin LIVE-data fetch, deliberately kept separate from the pure
#   picker above so it can be overridden/faked in the selftest (same
#   dependency-injection pattern this file already uses for age_minutes_of,
#   see selftest section 10) — this selftest suite runs with NO live Dolt/gc/
#   launchd (see this file's own header), so this function is never
#   unit-tested directly, only via override.
#
#   Queries the standard `events` audit table (NOT the opt-in
#   bd_events_journal, which requires explicit enablement per `bd events
#   --help` and is not guaranteed on for every rig) for this bead's most
#   recent mutation of ANY kind — not narrowed to the specific "Added label:
#   gate:passed" comment text, both because that exact text is not a stable
#   contract to match against and because any recent touch (a further label
#   after gate:passed, say) is at least as good a "still potentially
#   mid-flight" signal.
#
#   Bead id is shape-validated before interpolation into the SQL string
#   (defense in depth — ids are always bd-generated, never user input, but
#   this file's own established style never trusts that alone; see e.g. the
#   updated_at shape-checks throughout). The guard REJECTS anything containing
#   a character outside [a-zA-Z0-9_-] (this is a character-class exclusion,
#   not a "must contain a hyphen" positive match — a naive `[a-zA-Z]*-*`
#   glob looks like it requires a hyphen but does NOT: `-*` matches zero
#   occurrences too, so it would silently accept a hyphen-free string;
#   caught in this bead's own selftest before shipping). Also rejects empty.
#   Fails closed: any failure (malformed id, bd sql unavailable/erroring/
#   timing out, empty result, unparseable JSON) returns an EMPTY string,
#   which task_gate_passed_age_anchor above treats as "no better information"
#   and task_reconciler_gate_passed_too_fresh's own shape-check treats as
#   "too fresh, defer" if it ends up the sole anchor — never LESS
#   conservative than today's updated_at-only behavior, only ever more.
task_bead_last_event_at() {
  local store="$1" bead_id="$2"
  case "$bead_id" in
    ""|*[!a-zA-Z0-9_-]*) echo ""; return ;;
  esac
  timeout 10 bd -C "$store" sql --json \
    "SELECT created_at FROM events WHERE issue_id='$bead_id' ORDER BY created_at DESC LIMIT 1" \
    2>/dev/null | jq -r '.[0].created_at // ""' 2>/dev/null || echo ""
}

# ga-rugqks: Step 1's selector (story:approved + gate:passed, minus
# story:done) decides which beads enter the per-story loop, but the loop
# body itself then never re-checks a bead's CURRENT status before mutating
# it — it only ever reads $STORY_LABELS, a snapshot taken once at Step 1.
# A bead can be closed OUT OF BAND (e.g. a human closing it directly after
# independently verifying delivery) at any point between that snapshot and
# this iteration's own mutations, and Step 5b's own daemon-refresh
# subprocess alone is documented elsewhere in this file
# (task_reconciler_gate_passed_too_fresh's header, wa-n27z0) to take up to
# 6.5-10 minutes per cycle — plenty of time for exactly that race. Live
# case: wa-a7tca was closed by the Mayor at 21:23:57 (delivered, verified
# live); the sweep still in flight re-added delivery:failed +
# delivery:deploy-pending and re-nudged its owner at 21:33:55, ~10 minutes
# later, over work that was already done.
#
# Call this immediately before any label/comment/nudge mutation (and before
# re-running deploy/reconcile/merge-verify) so an externally-closed bead is
# never reprocessed. Always re-queries live state via `bd show` (never
# trusts $STORY_LABELS). Fails OPEN (returns 1 / "not closed") on any bd
# error, empty, or unparseable result — a transient bd hiccup must never
# look identical to "already closed" and silently swallow a genuine
# delivery halt/failure that still needs to be reported.
story_bead_closed_now() {
  local store="$1" bead_id="$2"
  local status
  status=$(bd -C "$store" show "$bead_id" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | .status // ""' 2>/dev/null || echo "")
  [ "$status" = "closed" ]
}

# ga-c3oyk6: unix epoch at which <sha> became reachable from <runtime_dir>'s HEAD
# — when the merge's code actually landed in the checkout the daemons run from.
# It is the bead-scoped freshness re-probe's floor (Step 5b) in place of
# DEPLOY_EPOCH, which is "now" for THIS sweep iteration. On a retry (hold ->
# ops restart the daemon -> the next sweep re-checks) every daemon restarted
# between the first deploy and the retry sits BEFORE the retry's DEPLOY_EPOCH,
# so it can only reach already_fresh()'s weaker "correlation" tier
# (PROOF=not_verified) and the story is closed delivery:daemon-unverified
# ("may still be dormant") over daemons that provably started AFTER the code
# arrived. Live: wa-0n0bj 2026-09-20 — merge landed 03:31:46Z, demand-dashboard
# restarted 03:39:47Z, the retry's DEPLOY_EPOCH was 03:44Z.
#
# Read from HEAD's reflog, newest first: the entries whose commit contains <sha>
# form the current "arrival run" and the answer is the OLDEST entry of that run.
# Never guesses: prints NOTHING (the caller keeps its own DEPLOY_EPOCH) when the
# runtime is not a git checkout, <sha> is unknown to it, the newest reflog entry
# does not contain <sha> (the merge is not in the runtime at all), or a
# timestamp does not parse. Reaching the $cap bound, an unreadable entry or the
# end of the reflog prints the oldest run entry seen — LATER than the true
# arrival, i.e. only ever stricter for a freshness floor, never looser.
runtime_arrival_epoch() {  # runtime_arrival_epoch <runtime_dir> <sha> [<cap>]
  local rt="$1" sha="$2" cap="${3:-500}" n=0 arrival="" ent when
  [ -n "$rt" ] && [ -n "$sha" ] || return 0
  git -C "$rt" rev-parse --verify -q "${sha}^{commit}" >/dev/null 2>&1 || return 0
  while IFS=' ' read -r ent when; do
    [ -n "$ent" ] || continue
    n=$((n + 1))
    [ "$n" -le "$cap" ] || break
    git -C "$rt" merge-base --is-ancestor "$sha" "$ent" 2>/dev/null || break
    when="${when//[^0-9]/}"   # HEAD@{1789875106} -> 1789875106 (no braces: bash 3.2)
    [ -n "$when" ] || { arrival=""; break; }
    arrival="$when"
  done < <(git -C "$rt" reflog show --date=unix --format='%H %gd' HEAD 2>/dev/null)
  printf '%s' "$arrival"
}

# ga-8hfols: the converse question — what was the runtime checkout's HEAD WHEN a
# process started? A daemon that started at epoch T while HEAD was H runs code at or
# after H (the tree only moves forward from there; imports happen after the start),
# which is a fact about the PROCESS that no diff-based verdict can give. Read from
# HEAD's reflog, newest first: the first entry stamped STRICTLY before <epoch> is
# the answer. Strictly, because a pull stamped in the very second the process
# started may or may not have landed first — the older entry is the weaker claim,
# never the stronger. Never guesses: prints NOTHING (unknown) when <epoch> is not a
# number, the runtime is not a git checkout, a timestamp does not parse, the reflog
# is not in time order (a clock step), the cap is hit, or the reflog ends without an
# entry old enough (the process predates what the log remembers).
runtime_head_at_epoch() {  # runtime_head_at_epoch <runtime_dir> <epoch> [<cap>]
  local rt="$1" at="$2" cap="${3:-2000}" n=0 prev="" ent when
  [ -n "$rt" ] && [[ "$at" =~ ^[0-9]+$ ]] || return 0
  while IFS=' ' read -r ent when; do
    [ -n "$ent" ] || continue
    n=$((n + 1))
    [ "$n" -le "$cap" ] || return 0
    when="${when//[^0-9]/}"   # HEAD@{1789875106} -> 1789875106 (no braces: bash 3.2)
    [ -n "$when" ] || return 0
    if [ -n "$prev" ] && [ "$when" -gt "$prev" ]; then return 0; fi
    prev="$when"
    if [ "$when" -lt "$at" ]; then printf '%s' "$ent"; return 0; fi
  done < <(git -C "$rt" reflog show --date=unix --format='%H %gd' HEAD 2>/dev/null)
  return 0
}

# ═════════════════════════════════════════════════════════════════════════════
# ga-2kaan2: the dialer VM (jambonz-dialer) runs the voicebot, and Step 4's pull
# never reaches it — scripts/voicebot_vm_sync.py (rig WA, wa-y0su67) is what
# carries the code there and PROVES the md5 on the VM. Without asking it, a merge
# that touches the voicebot reached story:done with the VM on old code (04/10,
# wa-kj0x2h, merge 95931501b: "7 daemons cosméticos e nenhum executor real", and
# the Mayor deployed the VM by hand). Step 6a below asks it; these are its helpers.
#
# The two READING helpers return their answer in globals and ALWAYS rc 0: a command
# substitution would lose the reason, and a non-zero rc would trip `set -e`.
# Every answer has THREE states (yes/no/unknown, ok/pending/failed/unknown) —
# "could not read it" is never allowed to collapse into the harmless one.
# ═════════════════════════════════════════════════════════════════════════════
VM_DELTA_VERDICT=""; VM_DELTA_WHY=""
VM_VERDICT=""; VM_REASON=""; VM_STDOUT=""; VM_STDERR=""

# voicebot_vm_delta_touched <runtime_dir> <base_sha> <merge_sha>
# Does THIS story's own delta (<base>..<merge>: every commit its branch landed)
# touch what the VM runs? Sets VM_DELTA_VERDICT yes|no|unknown + VM_DELTA_WHY.
# The predicate is exactly voicebot_vm_sync.compute_manifest's, no wider: every file
# under the package ships to the VM except *.md and the package-ROOT requirements.txt
# (a nested requirements.txt ships, so it counts).
# Read with --no-renames: git lists only the NEW path of a rename by default, so a
# file moved OUT of the package would show no voicebot path while the VM still
# holds the old copy (same trap /gate-done documents for its own diff). Read with -z
# (+ quotePath=false): without it git prints a path with a non-ASCII byte as a
# C-quoted string, which no pattern below matches (gate fix-attempt 2).
#   yes     a file under lib/predictive_dialer/voicebot/ (except the two above), OR a
#           lib/<m>.py that is in the closure scripts/voicebot_vm_lib_closure.py
#           computes (on RUNTIME_DIR's current tree, which Step 4 has just brought to main).
#   no      the delta was read and nothing in it reaches the VM.
#   unknown the delta cannot be read (base not recorded / not an ancestor, as
#           Step 5b — never a guessed MERGE_SHA^ — or `git diff` failed, or a path
#           arrived C-quoted and cannot be matched), or the closure cannot be
#           computed (the script refuses, is missing, times out, prints nothing, or
#           prints something that is not a list of module names) while a lib/ file
#           changed. In a rig WITHOUT the voicebot package there is nothing to carry,
#           so there an unreadable delta — or a lib/ change with no closure script to
#           ask — is "no", not "unknown". (A delta that touches package files is
#           "yes" in every rig, even when the package is gone afterwards.) A
#           runtime_dir that does not exist is "unknown" in every rig: there is no
#           tree to infer "no package" from.
voicebot_vm_delta_touched() {
  local rt="$1" base="$2" sha="$3" pkg="lib/predictive_dialer/voicebot"
  local base_sha="" f m cand="" closure="" closure_script cl_line cl_bad=""
  local readable=1 saw_end=0 quoted="" unread_why=""
  VM_DELTA_VERDICT="unknown"; VM_DELTA_WHY=""
  if [ -z "$rt" ]; then
    VM_DELTA_VERDICT="unknown"; VM_DELTA_WHY="sem runtime_dir — não dá pra ler o delta do merge"; return 0
  fi
  if [ ! -d "$rt" ]; then
    VM_DELTA_VERDICT="unknown"; VM_DELTA_WHY="runtime_dir '$rt' não existe — não dá pra ler o delta do merge nem saber se o rig tem o pacote"; return 0
  fi
  if [ -z "$base" ] || [ -z "$sha" ] \
     || ! base_sha="$(git -C "$rt" rev-parse --verify -q "${base}^{commit}" 2>/dev/null)" || [ -z "$base_sha" ] \
     || ! git -C "$rt" merge-base --is-ancestor "$base_sha" "$sha" 2>/dev/null; then
    readable=0
    unread_why="não consegui ler o delta do merge (base '${base:-<não registrada>}' ausente ou não é ancestral de '${sha:-<sem sha>}')"
  fi
  if [ "$readable" = "1" ]; then
    # The list is followed by an EMPTY record, printed only if git succeeded: reaching it is
    # how we know the list is complete — a failed `git diff` must not read as an empty delta.
    # (No `$(...)` here: it would drop the NUL separators.)
    while IFS= read -r -d '' f; do
      if [ -z "$f" ]; then saw_end=1; continue; fi
      case "$f" in
        '"'*) quoted="$f" ;;
        "$pkg"/*.md|"$pkg"/requirements.txt) ;;
        "$pkg"/*) VM_DELTA_VERDICT="yes"; VM_DELTA_WHY="arquivo do pacote voicebot: $f"; return 0 ;;
        lib/*.py) m="${f#lib/}"; case "$m" in */*) ;; *) cand="$cand ${m%.py}" ;; esac ;;
      esac
    done < <(git -C "$rt" -c core.quotePath=false diff -z --name-only --no-renames "$base_sha" "$sha" 2>/dev/null && printf '\0')
    if [ "$saw_end" != "1" ]; then
      readable=0
      unread_why="não consegui ler o delta do merge (o git diff entre '$base_sha' e '$sha' falhou)"
    elif [ -n "$quoted" ]; then
      # -z never quotes, so this is belt and braces: a path that still arrived quoted cannot be
      # matched against the package, and "could not match" is not "does not match".
      readable=0
      unread_why="um caminho do delta chegou entre aspas (C-quoted) e não dá pra casar com o pacote voicebot: $quoted"
    fi
  fi
  if [ "$readable" != "1" ]; then
    if [ -d "$rt/$pkg" ]; then
      VM_DELTA_VERDICT="unknown"; VM_DELTA_WHY="$unread_why"
    else
      VM_DELTA_VERDICT="no"; VM_DELTA_WHY="rig sem o pacote $pkg — nada a levar pra VM"
    fi
    return 0
  fi
  if [ -z "${cand// /}" ]; then
    VM_DELTA_VERDICT="no"; VM_DELTA_WHY="o delta do merge não toca o pacote voicebot nem arquivo de lib/"; return 0
  fi
  # A top-level lib/*.py changed. In a rig WITHOUT the voicebot package there is nothing
  # to carry to the VM, and the closure script (only the rig WA has one) can never exist
  # there — asking for it would answer "unknown" about something the code CAN know, and
  # that "unknown" used to surface as a false "contrato ausente" comment on every
  # property_scrapers story touching lib/ (gate fix-attempt 1). The check sits HERE, after
  # the package-file match above, not at the top: a merge that DELETES the whole package
  # leaves a post-pull tree with no directory while the VM still holds the old copy, and
  # its delta already returned "yes" from the package-file arm.
  if [ ! -d "$rt/$pkg" ]; then
    VM_DELTA_VERDICT="no"; VM_DELTA_WHY="rig sem o pacote $pkg — nada a levar pra VM (lib/ mudou: ${cand# })"; return 0
  fi
  closure_script="$rt/scripts/voicebot_vm_lib_closure.py"
  if [ -f "$closure_script" ] \
     && closure="$(timeout "${VOICEBOT_VM_CLOSURE_TIMEOUT_S:-60}" python3 "$closure_script" 2>/dev/null)"; then
    # exit 0 is not proof of an answer. The real closure is never empty (22 modules today; it
    # exits 2 on any problem), so empty output is itself "could not compute" — the rule
    # voicebot_vm_status applies to an exit 0 it cannot corroborate (gate fix-attempt 2).
    if [ -z "${closure//[[:space:]]/}" ]; then
      VM_DELTA_VERDICT="unknown"
      VM_DELTA_WHY="mudou lib/ (${cand# }) e o fechamento do voicebot veio VAZIO (scripts/voicebot_vm_lib_closure.py saiu 0 sem listar módulo nenhum — o fechamento real nunca é vazio)"
      return 0
    fi
    # One bare module name per line. A line with whitespace, a path separator, a dot, a colon or
    # a quote is a message, not a module: reading it as a closure would answer "not in it".
    while IFS= read -r cl_line; do
      case "$cl_line" in
        '') ;;
        *[[:space:]]*|*:*|*/*|*.*|*\"*|*\'*) cl_bad="$cl_line"; break ;;
      esac
    done <<< "$closure"
    if [ -n "$cl_bad" ]; then
      VM_DELTA_VERDICT="unknown"
      VM_DELTA_WHY="mudou lib/ (${cand# }) e a saída do fechamento do voicebot não é uma lista de módulos (primeira linha estranha: '${cl_bad:0:80}')"
      return 0
    fi
    # No pipe into grep -q (SIGPIPE + pipefail would read a match as a miss): a
    # newline-fenced `case` is the exact-line test.
    for m in $cand; do
      case $'\n'"$closure"$'\n' in
        *$'\n'"$m"$'\n'*) VM_DELTA_VERDICT="yes"; VM_DELTA_WHY="lib/$m.py está no fechamento de lib/ do voicebot"; return 0 ;;
      esac
    done
    VM_DELTA_VERDICT="no"; VM_DELTA_WHY="os arquivos de lib/ do delta (${cand# }) não estão no fechamento do voicebot"
    return 0
  fi
  VM_DELTA_VERDICT="unknown"
  VM_DELTA_WHY="mudou lib/ (${cand# }) e não consegui calcular o fechamento do voicebot (scripts/voicebot_vm_lib_closure.py ausente, recusou ou estourou o tempo)"
  return 0
}

# voicebot_vm_status <script> [<timeout_s>]
# Runs `python3 <script> --status` (read-only, no ssh) and sets VM_VERDICT
# ok|pending|failed|unknown, VM_REASON (one line), VM_STDOUT and VM_STDERR (each capped).
#   exit 0  -> ok, but ONLY with a "STATUS: em dia" line on stdout — an exit 0
#              nobody can corroborate is "unknown", never "provado igual ao main"
#   exit 10 -> pending      exit 20 -> failed
#   exit 2  -> unknown ("uso errado": the contract defines it, and its stderr is the
#              only place the cause is written — shown, not dropped)
#   anything else (timeout 124, python crash, unknown exit, 127...) -> unknown
#   script missing -> unknown (nobody to ask is not "em dia")
voicebot_vm_status() {
  local script="$1" to="${2:-30}" out="" err="" rc=0 line="" errf="" hint="" l
  VM_VERDICT="unknown"; VM_REASON=""; VM_STDOUT=""; VM_STDERR=""
  if [ ! -f "$script" ]; then
    VM_REASON="não consegui ler o status da VM (o script do contrato $script não existe neste checkout)"
    return 0
  fi
  # stderr goes to a file (not 2>/dev/null): it carries the cause of an unreadable status.
  # If no temp file can be made the cause is lost, never the verdict.
  errf="$(mktemp 2>/dev/null)" || errf=""
  if [ -n "$errf" ]; then
    out="$(timeout "$to" python3 "$script" --status 2>"$errf")" && rc=0 || rc=$?
    err="$(head -c 1500 "$errf" 2>/dev/null || true)"
    rm -f "$errf" 2>/dev/null || true
  else
    out="$(timeout "$to" python3 "$script" --status 2>/dev/null)" && rc=0 || rc=$?
  fi
  # Bash substring, not `printf | head -c`: on a runaway stdout head exits early,
  # printf takes SIGPIPE, pipefail makes the assignment non-zero and `set -e` aborts
  # the WHOLE sweep (every story), not just this one.
  VM_STDOUT="${out:0:1500}"
  VM_STDERR="${err:0:1500}"
  while IFS= read -r l; do
    if [ -n "$l" ]; then hint="${l:0:300}"; break; fi
  done <<< "$err"
  line="$(printf '%s\n' "$out" | grep -m1 '^STATUS:' || true)"
  case "$rc" in
    0)
      case "$line" in
        "STATUS: em dia"*) VM_VERDICT="ok"; VM_REASON="$line" ;;
        *) VM_VERDICT="unknown"; VM_REASON="não consegui ler o status da VM (exit 0, mas sem a linha 'STATUS: em dia' no stdout${hint:+; stderr: $hint})" ;;
      esac ;;
    10) VM_VERDICT="pending"; VM_REASON="${line:-STATUS: pendente — o --status saiu 10 sem linha STATUS no stdout (sem saída legível)}" ;;
    20) VM_VERDICT="failed";  VM_REASON="${line:-STATUS: falhou — o --status saiu 20 sem linha STATUS no stdout (sem saída legível)}" ;;
    124) VM_VERDICT="unknown"; VM_REASON="não consegui ler o status da VM (o --status estourou ${to}s)" ;;
    2)  VM_VERDICT="unknown"; VM_REASON="não consegui ler o status da VM (o --status saiu com exit 2 = uso errado do script${hint:+: $hint})" ;;
    *)  VM_VERDICT="unknown"; VM_REASON="não consegui ler o status da VM (o --status saiu com exit $rc, que o contrato não define${hint:+: $hint})" ;;
  esac
  return 0
}

# voicebot_vm_state_put <dir> <file> <fp> <since> <mailed> — rc 1 if the hold state could
# not be written. The caller warns: without the state the 24h Mayor-mail ceiling and the
# comment dedup cannot work, and that must not pass in silence.
voicebot_vm_state_put() {
  mkdir -p "$1" 2>/dev/null || return 1
  printf 'fp=%s\nsince=%s\nmailed=%s\n' "$3" "$4" "$5" > "$2" 2>/dev/null || return 1
}

# voicebot_vm_state_get <state_file> <key> — value of key=value, empty if absent.
voicebot_vm_state_get() {
  [ -f "$1" ] || return 0
  sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1 || true
}

# Lib-only mode: `STORY_DELIVERY_LIB_ONLY=1 source story-delivery.sh` defines the
# helpers above without running the live sweep, so the selftest exercises the
# real functions (one source of truth, no copy-drift). Mirrors merged-bead-janitor.sh.
[ "${STORY_DELIVERY_LIB_ONLY:-0}" = "1" ] && return 0 2>/dev/null

mkdir -p "$LOG_DIR"
exec >> "$LOG" 2>&1

log()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [story-delivery] $*"; }
err()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [story-delivery] ERROR: $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [story-delivery] WARN: $*"; }

# ── ga-njpnhv: a terminal write is READ BACK, never assumed ────────────────────
# BEGIN verified-writes (story-delivery-terminal-write-verified.test.sh extracts this
# region by these two markers -- keep them)
#
# THE BUG (13/10 ga-mzw9dt.3; the evening before, ga-dzzqvw): Step 8 wrote `label add
# story:done` and `close` as `bd ... -q 2>/dev/null || true`, then logged "story:done set
# on <id>" unconditionally and the sweep reported PASS. On both beads every write in a
# ~5s window never landed (the `✓ Added label ...` echo a healthy run leaves in the log
# is absent; five minutes later the bead still read story:approved + delivery:running),
# so a human closed one by hand. 2 of 296 deliveries -- both in the last 7h -- and bd's
# stderr, the only evidence of WHY, went to /dev/null: the cause of the write failure is
# still unmeasured. This makes the next one say it, retry it, and refuse to call it done.
#
# "Written" and "bd said nothing" used to be one outcome. A write now ends in one of
# THREE: landed (the bead reads back as asked) / did not land / could not tell.
# Scope: every label/close/comment write of Step 8 (the terminal), where the false
# success was claimed. The ~50 halt-path writes elsewhere in this file still use
# `-q 2>/dev/null || true`; moving them onto these helpers is the same one-line change
# each, not done here (each has its own test stub to adapt).
DELIVERY_WRITE_DEGRADED=0

# _delivery_verify <label-present|label-absent|closed|none> <id> [<label>]
#   0 = the bead reads as asked · 1 = it does not · 2 = the bead could not be read.
# `jq -e` alone exits 1 for false AND null and 5 for an error, so the exit code is mapped
# here: a bead that did not come back must never read as "the label is absent".
_delivery_verify() {
  local mode="$1" sid="$2" label="${3:-}" out prog rc=0
  local pre='(if type=="array" then .[0] else . end) as $b | if (($b|type)!="object") or (($b.id // "")=="") then error("no bead") else ('
  local post=') end'
  case "$mode" in
    none)          return 0 ;;
    label-present) prog='any(($b.labels // [])[]; . == $l)' ;;
    label-absent)  prog='any(($b.labels // [])[]; . == $l) | not' ;;
    closed)        prog='$b.status == "closed"' ;;
    *)             return 2 ;;
  esac
  out=$(bd -C "$STORY_STORE" show "$sid" --json 2>/dev/null) || return 2
  if printf '%s' "$out" | jq -e --arg l "$label" "${pre}${prog}${post}" >/dev/null 2>&1; then
    return 0
  else
    rc=$?
  fi
  [ "$rc" = "1" ] && return 1
  return 2
}

# _delivery_write <what> <id> <mode> <label> -- <bd subcommand args...>
#   Runs `bd -C $STORY_STORE <args>`, then reads the bead back (mode, see above). Only a
#   confirmed read-back is "landed" (return 0). 1 = did not land. 2 = bd exited 0 but the
#   bead could not be read back (written, unconfirmed -- not claimed as done).
#   A read-back that matches wins over bd's exit code: `label remove` of a label that is
#   already gone exits non-zero and is still the state we asked for.
#   Retries (DELIVERY_WRITE_ATTEMPTS, default 3, backoff DELIVERY_WRITE_BACKOFF_S * n) are
#   safe because add/remove/close are idempotent. After one write exhausts its retries the
#   rest of THIS story's terminal makes a single attempt each (DELIVERY_WRITE_DEGRADED), so
#   a real outage costs one backoff, not one per write. bd's stdout is left alone (it is the
#   "✓ Added label" echo the log relies on); its stderr is kept and printed on failure.
#   `none` (comments) has no read-back: bd's exit status is all there is, and says so.
_delivery_write() {
  local what="$1" sid="$2" mode="$3" label="$4" word=landed
  shift 5
  local max="${DELIVERY_WRITE_ATTEMPTS:-3}" gap="${DELIVERY_WRITE_BACKOFF_S:-2}"
  local attempt=1 rc=0 state=1 errf said="" nosay="<nothing on stderr>"
  case "$max" in ''|*[!0-9]*|0) max=3 ;; esac
  case "$gap" in ''|*[!0-9]*) gap=2 ;; esac
  [ "${DELIVERY_WRITE_DEGRADED:-0}" = "1" ] && max=1
  errf=$(mktemp "${TMPDIR:-/tmp}/delivery-write.XXXXXX" 2>/dev/null) || errf=/dev/null
  # no capture file is a THIRD answer, not "bd said nothing": never print the second for the third
  [ "$errf" = "/dev/null" ] && nosay="<stderr not captured: mktemp failed>"
  while :; do
    if bd -C "$STORY_STORE" "$@" 2>"$errf"; then rc=0; else rc=$?; fi
    if [ "$mode" = "none" ]; then
      if [ "$rc" = "0" ]; then state=0; else state=1; fi
    elif _delivery_verify "$mode" "$sid" "$label"; then
      state=0
    else
      state=$?
    fi
    if [ "$state" = "0" ]; then
      [ "$errf" = "/dev/null" ] || rm -f "$errf"
      return 0
    fi
    [ "$attempt" -ge "$max" ] && break
    [ "$errf" = "/dev/null" ] || said=$(head -c 200 "$errf" | tr '\n' ' ')
    warn "bd $what: attempt $attempt/$max did not land (bd rc=$rc, read-back=$([ "$state" = "2" ] && echo unreadable || echo not-as-asked)); retrying in $((gap * attempt))s. bd said: ${said:-$nosay}"
    sleep "$((gap * attempt))"
    attempt=$((attempt + 1))
  done
  DELIVERY_WRITE_DEGRADED=1
  [ "$state" = "2" ] && word=unreadable || word=not-as-asked
  [ "$errf" = "/dev/null" ] || said=$(head -c 300 "$errf" | tr '\n' ' ')
  err "FAIL: bd $what did NOT land after $attempt attempt(s) -- bd rc=$rc, read-back=$word. bd said: ${said:-$nosay}"
  [ "$errf" = "/dev/null" ] || rm -f "$errf"
  if [ "$rc" = "0" ] && [ "$state" = "2" ]; then return 2; fi
  return 1
}

delivery_label_add()    { _delivery_write "label add $2 on $1"    "$1" label-present "$2" -- label add    "$1" "$2" -q; }
delivery_label_remove() { _delivery_write "label remove $2 on $1" "$1" label-absent  "$2" -- label remove "$1" "$2" -q; }
delivery_close()        { _delivery_write "close $1"              "$1" closed        ""   -- close "$1" -r "$2"; }
delivery_comment()      { _delivery_write "comment on $1"         "$1" none          ""   -- comment "$1" "$2"; }
# END verified-writes

echo ""
log "=== Delivery sweep start (DRY_RUN=${DRY_RUN}) ==="

# get_runbook_field — defined here, ahead of Step 0-pre and Step 0a, because Step
# 0-pre needs a rig's runtime_dir before the runbook file is checked in Step 0.
# It only reads $RUNBOOK_FILE when called, so a missing file fails the lookup
# (callers treat that as "unknown") and Step 0 still reports it as before.
get_runbook_field() {
  local rig_name="$1"
  local field="$2"
  python3 - <<PYEOF
import re, sys

rig_name = '$rig_name'
field = '$field'

with open('$RUNBOOK_FILE') as f:
    content = f.read()

# Find the [[rig]] block for our rig
# Simple parser: split on [[rig]] boundaries, find the one with name = "rig_name"
blocks = re.split(r'\[\[rig\]\]', content)
for block in blocks:
    m = re.search(r'name\s*=\s*"([^"]+)"', block)
    if m and m.group(1) == rig_name:
        # Find the field value
        fm = re.search(rf'{re.escape(field)}\s*=\s*"([^"]*)"', block)
        if fm:
            print(fm.group(1))
        else:
            # Check for array (daemon_restarts = [])
            am = re.search(rf'{re.escape(field)}\s*=\s*\[([^\]]*)\]', block)
            if am:
                items = [x.strip().strip('"') for x in am.group(1).split(',') if x.strip().strip('"')]
                print('\n'.join(items))
        sys.exit(0)
# Not found
sys.exit(1)
PYEOF
}

# ── Step 0-pre: daemon-refresh baseline — advance over a delta no daemon can load (ga-thoo16) ──
# The baseline marker ($RIG.sha) and the per-daemon pins ($RIG.perdaemon) only
# moved from inside Step 5b, and Step 5b runs for a STORY awaiting delivery.
# A delta that arrives any other way never reached it: a task/bug closed by the
# Step 1b reconciler, or the rig's own deploy.sh resetting the checkout before a
# scheduled run (property_scrapers: the checkout moves at 00:01/12:01 with no
# story involved). Nothing then said "that delta touched no daemon", the marker
# stayed put, the Step 0a alarm below fired, and every later helper run got a
# window that only widened. Runs once per sweep, before the alarm, so a delta
# that is inert never alarms; like the alarm it is not gated on story traffic.
#
# What it does, per rig that already has a marker:
#   marker == HEAD of the rig's runtime checkout → nothing is left to examine;
#       refresh the file's mtime so Step 0a does not call a fully-current marker
#       "frozen". Content unchanged.
#   marker is an ancestor of HEAD and marker..HEAD changes ONLY tests/**, docs/**
#       or *.md → move the marker to HEAD, and move every per-daemon pin that is
#       unflagged, a real ancestor of HEAD, and whose OWN pin..HEAD is inert too.
#       Logs "advanced: delta sem daemon afetado". The patterns are the helper's
#       DEFAULT_NO_RESTART_PATTERNS ("no daemon on any rig imports a test or doc
#       file", ga-dk7fw); a test fails if the two lists drift apart.
#   marker is an ancestor of HEAD and marker..HEAD holds CODE → the rig-wide
#       scheduled-job proof below (dri_sched_proof, ga-xx7qt7a): the marker moves to
#       HEAD only when nothing launched from the runtime can be running code older
#       than HEAD. The pins are left as they were on that path. Logs "advanced:
#       nenhum job do runtime pode estar rodando código anterior ao HEAD".
#   anything else → nothing moves, and the reason is logged once per
#       (marker, HEAD[, reason class]) — the 2 days of silence were the problem.
# It only ever moves a marker forward over files the helper itself would call
# structurally inert, or over code that dri_sched_proof proves nothing can be
# running. It never judges which daemon a code file reaches: a scheduled-job file
# (a *.plist in the delta — what JOB_NOT_INSTALLED is about), a git failure, a marker
# that is not a commit or not an ancestor, an unknown rig, or DRY_RUN=1 all leave every
# file as it was. A rename out of code counts as code (--no-renames lists the old path,
# and the old path is what is judged), so it is held unless dri_sched_proof clears it.
# A stuck-flagged pin is never touched (ga-n2jnsa re-examines it each cycle).
# Attribution of a code file to a daemon (which label does runner.py reach) is NOT
# attempted here: that still needs the helper's verdict from Step 5b. The proof
# below does not need it, because it asks the stronger question about the whole rig.
DRI_NO_DAEMON_PATTERNS="tests/** docs/** *.md"
# dri_delta_inert <runtime_dir> <from> <to> — 0 every changed file is covered,
# 1 some file is not, 2 git could not list them. Sets DRI_N (files changed),
# DRI_N_OTHER (not covered), DRI_FIRST_OTHER and DRI_LIST (the file list it read,
# so a caller that needs the same list does not run the same diff twice).
dri_delta_inert() {
  DRI_N=0; DRI_N_OTHER=0; DRI_FIRST_OTHER=""; DRI_LIST=""
  local list f pat cov
  if ! list="$(git -c core.quotepath=off -C "$1" diff --name-only --no-renames "$2" "$3" 2>/dev/null)"; then
    return 2
  fi
  DRI_LIST="$list"
  set -f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    DRI_N=$((DRI_N + 1))
    cov=0
    for pat in $DRI_NO_DAEMON_PATTERNS; do
      # shellcheck disable=SC2254  # deliberate glob match, not literal
      case "$f" in $pat) cov=1; break ;; esac
    done
    if [ "$cov" -eq 0 ]; then
      DRI_N_OTHER=$((DRI_N_OTHER + 1))
      [ -n "$DRI_FIRST_OTHER" ] || DRI_FIRST_OTHER="$f"
    fi
  done <<< "$list"
  set +f
  [ "$DRI_N_OTHER" -eq 0 ]
}
# dri_sched_proof <rig> <runtime_dir> <from> <to> <delta files> — ga-xx7qt7a. The second chance for a
# delta dri_delta_inert refused because it holds code. Asks one rig-wide question that
# needs no attribution of files to daemons: can anything launched from this runtime be
# running code older than <to>? Measured 27/10 on property_scrapers: the helper cannot be
# asked instead — a DRY_RUN=1 probe of that delta hit `timeout 180` at load 70 before it
# finished discovering, and it registers every com.scrapers.* "with no known entrypoint",
# so its AFFECTED=<empty> would have meant "could not attribute", not "checked clean".
# Returns 0 only when every item below is a positive "yes"; 1 for "no" AND for "could not
# tell" alike (the caller never moves on either, and the log says which it was):
#   1. the delta (the list dri_delta_inert just read, passed in so the diff is not run
#      twice) holds no *.plist — a plist in it is a scheduled job that may not be
#      installed, and JOB_NOT_INSTALLED is Step 5b's call;
#   2. the rig has no extra_runtime_roots (a second clone is synced by someone else);
#   3. at least one LaunchAgents plist names the checkout (an empty roster proves nothing
#      — it also cannot be told apart from a roster that was not read); no plist that names
#      it is unreadable or without a Label; none has KeepAlive (true, or a dict);
#   4. the checkout has no tracked local modification (the files on disk ARE <to>);
#   5. every such job with a live process started after <to> arrived in the checkout:
#      runtime_head_at_epoch of its start time is <to>, or a commit whose distance to <to>
#      changes no code (dri_delta_inert) — the primitive Step 5b uses for process proof.
# The cheap, decisive checks come first on purpose: this runs every sweep for a rig whose
# marker is held, and a rig like whatsapp_automation (extra_runtime_roots, KeepAlive daemons)
# must stop at the runbook read or the plist scan, not after a git status of a large checkout.
# Not modelled (the same documented class as daemon-refresh.sh header point 24): a job
# that reaches the checkout only through a wrapper script outside it (its plist never
# names the checkout), a process not owned by a LaunchAgents plist, and a job in
# /Library/Launch*. Sets DRI_SCHED_CLASS (a stable token: it is part of the
# once-per-reason log key), DRI_SCHED_WHY and, on 0, DRI_SCHED_SUMMARY.
dri_sched_proof() {
  DRI_SCHED_CLASS=""; DRI_SCHED_WHY=""; DRI_SCHED_SUMMARY=""
  local rig="$1" rt="$2" from="$3" to="$4" list="${5:-}" rc=0 f dirty xr agents scan last tbl hdr
  local jobs="" n_jobs=0 n_run=0 kind a b ka_label="" label pid ls ep h
  # vazio → class git: a delta that was refused for holding code has at least one file, so an
  # empty list is a caller bug, never "nothing to check"; falhou/ilegível → the caller got rc 2
  # from the diff and never calls this
  if [ -z "${list//[[:space:]]/}" ]; then
    DRI_SCHED_CLASS="git"; DRI_SCHED_WHY="no file list for ${from:0:9}..${to:0:9} was passed in (unknown is not inert)"
    return 1
  fi
  while IFS= read -r f; do
    case "$f" in
      *.plist)
        DRI_SCHED_CLASS="plist-in-delta"
        DRI_SCHED_WHY="the delta carries a scheduled-job plist ($f) that may not be installed — only the helper's JOB_NOT_INSTALLED check from Step 5b can clear that"
        return 1 ;;
    esac
  done <<< "$list"
  # vazio → no extra roots, go on; falhou/ilegível → class roots, nothing moves
  rc=0; xr="$(get_runbook_field "$rig" "extra_runtime_roots" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    DRI_SCHED_CLASS="roots"; DRI_SCHED_WHY="could not read extra_runtime_roots for rig $rig from the runbook"
    return 1
  fi
  if [ -n "${xr//[[:space:]]/}" ]; then
    DRI_SCHED_CLASS="roots"; DRI_SCHED_WHY="rig $rig has extra_runtime_roots (a second clone synced by someone else), whose jobs this proof does not cover"
    return 1
  fi
  agents="${LAUNCH_AGENTS_DIR:-}"
  if [ -z "$agents" ] && [ -n "${HOME:-}" ]; then agents="$HOME/Library/LaunchAgents"; fi
  if [ -z "$agents" ] || [ ! -d "$agents" ]; then
    DRI_SCHED_CLASS="scan"; DRI_SCHED_WHY="the LaunchAgents directory (${agents:-unset}) cannot be read, so which jobs launch from the runtime is unknown"
    return 1
  fi
  # vazio → an empty roster still prints its END line and is judged below (class nojob);
  # no END line at all → class scan; falhou/ilegível → class scan, nothing moves
  rc=0
  scan="$(python3 -I - "$rt" "$agents" <<'PY' 2>/dev/null
import os, sys, plistlib
rt = sys.argv[1].rstrip("/")
agents = sys.argv[2]
names = {rt}
try:
    names.add(os.path.realpath(rt).rstrip("/"))
except OSError:
    pass
names.discard("")
if not names:
    sys.exit(2)
raw_names = [n.encode() for n in names]

def strings(o):
    if isinstance(o, str):
        yield o
    elif isinstance(o, dict):
        for v in o.values():
            for s in strings(v):
                yield s
    elif isinstance(o, (list, tuple)):
        for v in o:
            for s in strings(v):
                yield s

def safe(s):
    return "".join(" " if c in "\t\r\n" else c for c in s)

try:
    files = sorted(x for x in os.listdir(agents) if x.endswith(".plist"))
except OSError:
    sys.exit(3)
for f in files:
    try:
        with open(os.path.join(agents, f), "rb") as fh:
            raw = fh.read()
    except OSError:
        print("UNKNOWN\t" + safe(f))
        continue
    try:
        d = plistlib.loads(raw)
        if not isinstance(d, dict):
            raise ValueError("not a dict")
    except Exception:
        if any(n in raw for n in raw_names):
            print("UNREADABLE\t" + safe(f))
        continue
    if not any(n in s for s in strings(d) for n in names):
        continue
    label = d.get("Label")
    # a label outside [A-Za-z0-9._@+:-] cannot be told apart from a glob or a field
    # separator by the shell that reads this output: held as unknown, never guessed at
    if not isinstance(label, str) or not label or not all(c.isalnum() and c.isascii() or c in "._@+:-" for c in label):
        print("NOLABEL\t" + safe(f))
        continue
    ka = d.get("KeepAlive")
    print("JOB\t%s\t%s" % (label, "none" if ka is None or ka is False else "keepalive"))
print("END\t%d" % len(files))
PY
)" || rc=$?
  last="${scan##*$'\n'}"
  case "$last" in
    END$'\t'*) ;;
    *) DRI_SCHED_CLASS="scan"; DRI_SCHED_WHY="reading the plists in $agents failed (rc=$rc), so which jobs launch from the runtime is unknown"
       return 1 ;;
  esac
  while IFS=$'\t' read -r kind a b; do
    case "$kind" in
      JOB)
        jobs="$jobs $a"; n_jobs=$((n_jobs + 1))
        if [ "$b" != "none" ] && [ -z "$ka_label" ]; then ka_label="$a"; fi ;;
      UNREADABLE|UNKNOWN|NOLABEL)
        DRI_SCHED_CLASS="plist"
        DRI_SCHED_WHY="$a in $agents ($kind) cannot be read as a job and may launch from the runtime — an unreadable plist that names the checkout is not an absent one"
        return 1 ;;
    esac
  done <<< "$scan"
  if [ -n "$ka_label" ]; then
    DRI_SCHED_CLASS="keepalive"
    DRI_SCHED_WHY="$ka_label is launched from the runtime with KeepAlive, so it can be running code from before ${to:0:9}"
    return 1
  fi
  if [ "$n_jobs" -eq 0 ]; then
    DRI_SCHED_CLASS="nojob"
    DRI_SCHED_WHY="no launchd job in $agents names the runtime checkout, and an empty roster is not proof that nothing runs from it"
    return 1
  fi
  # vazio → the checkout is clean, go on; falhou/ilegível → class git, nothing moves
  rc=0; dirty="$(git --no-optional-locks -C "$rt" status --porcelain --untracked-files=no 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    DRI_SCHED_CLASS="git"; DRI_SCHED_WHY="git could not tell whether the runtime checkout is clean"
    return 1
  fi
  if [ -n "$dirty" ]; then
    DRI_SCHED_CLASS="dirty"; DRI_SCHED_WHY="the runtime checkout has local modifications to tracked files (first: ${dirty%%$'\n'*}), so the files on disk are not ${to:0:9}"
    return 1
  fi
  # vazio → class launchctl (not even the header came back); falhou/ilegível → class launchctl
  rc=0; tbl="$("${LAUNCHCTL_BIN:-launchctl}" list 2>/dev/null)" || rc=$?
  hdr="${tbl%%$'\n'*}"
  case "$hdr" in
    PID*Label) ;;
    *) DRI_SCHED_CLASS="launchctl"; DRI_SCHED_WHY="launchctl list gave no readable table (rc=$rc), so which jobs have a live process is unknown"
       return 1 ;;
  esac
  for label in $jobs; do
    # vazio → "ABSENT" (the label is not loaded: no process); falhou/ilegível → empty pid, class launchctl
    pid="$(awk -v l="$label" '$3 == l && !f { print $1; f = 1 } END { if (!f) print "ABSENT" }' <<< "$tbl")" || pid=""
    case "$pid" in
      ABSENT|-) continue ;;
      ""|*[!0-9]*)
        DRI_SCHED_CLASS="launchctl"; DRI_SCHED_WHY="launchctl list shows '$pid' in the pid column of $label, which is neither a pid nor '-'"
        return 1 ;;
    esac
    # vazio → class live-unknown (the process is gone or ps cannot see it: no start time);
    # falhou/ilegível → class live-unknown
    ls="$("${PS_BIN:-ps}" -o lstart= -p "$pid" 2>/dev/null)" || ls=""
    ls="${ls%"${ls##*[![:space:]]}"}"
    ep=""
    if [ -n "$ls" ]; then ep="$(date -j -f "%a %b %e %T %Y" "$ls" +%s 2>/dev/null)" || ep=""; fi
    if ! [[ "$ep" =~ ^[0-9]+$ ]]; then
      DRI_SCHED_CLASS="live-unknown"; DRI_SCHED_WHY="$label (pid $pid) is running but its start time could not be read ('${ls:-nothing}')"
      return 1
    fi
    # vazio → class live-unknown (the start predates the reflog, or the log is out of order);
    # falhou/ilegível → class live-unknown
    h="$(runtime_head_at_epoch "$rt" "$ep")"
    if [ -z "$h" ]; then
      DRI_SCHED_CLASS="live-unknown"; DRI_SCHED_WHY="$label (pid $pid) started at epoch $ep, which the checkout's reflog cannot place (before it began, or out of order)"
      return 1
    fi
    rc=0; git -C "$rt" merge-base --is-ancestor "$h" "$to" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
      DRI_SCHED_CLASS="live-unknown"; DRI_SCHED_WHY="$label (pid $pid) started while the checkout was on ${h:0:9}, which is not a proven ancestor of ${to:0:9} (rc=$rc)"
      return 1
    fi
    rc=0; dri_delta_inert "$rt" "$h" "$to" || rc=$?
    if [ "$rc" -eq 1 ]; then
      DRI_SCHED_CLASS="live-old"
      DRI_SCHED_WHY="$label (pid $pid) started while the checkout was on ${h:0:9}; ${h:0:9}..${to:0:9} changes code ($DRI_FIRST_OTHER) the process may not have loaded"
      return 1
    elif [ "$rc" -ne 0 ]; then
      DRI_SCHED_CLASS="live-unknown"; DRI_SCHED_WHY="git could not list the files changed in ${h:0:9}..${to:0:9} for $label (pid $pid)"
      return 1
    fi
    n_run=$((n_run + 1))
  done
  DRI_SCHED_CLASS="ok"
  DRI_SCHED_SUMMARY="$n_jobs job(s) launched from the runtime, none with KeepAlive, $n_run with a live process (each started after ${to:0:9} arrived, or at a distance from it that changes no code)"
  return 0
}
DRI_DIR="$GC_CITY/.gc/runtime/daemon-refresh-baseline"
if [ -d "$DRI_DIR" ]; then
  for _dri_sha_file in "$DRI_DIR"/*.sha; do
    [ -f "$_dri_sha_file" ] || continue
    _dri_rig="$(basename "$_dri_sha_file" .sha)"
    _dri_rt="$(get_runbook_field "$_dri_rig" "runtime_dir" 2>/dev/null || echo "")"
    [ -n "$_dri_rt" ] || continue
    git -C "$_dri_rt" rev-parse --is-inside-work-tree >/dev/null 2>&1 || continue
    _dri_head="$(git -C "$_dri_rt" rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null || echo "")"
    [ -n "$_dri_head" ] || continue
    _dri_old_raw="$(tr -d '[:space:]' < "$_dri_sha_file" 2>/dev/null || echo "")"
    case "$_dri_old_raw" in ''|*[!0-9a-fA-F]*) continue ;; esac
    _dri_old="$(git -C "$_dri_rt" rev-parse --verify -q "${_dri_old_raw}^{commit}" 2>/dev/null || echo "")"
    [ -n "$_dri_old" ] || continue
    if [ "$_dri_old" = "$_dri_head" ]; then
      [ "$DRY_RUN" = "1" ] || touch "$_dri_sha_file" 2>/dev/null || true
      continue
    fi
    _dri_why=""
    _dri_nfiles=0
    _dri_via_sched=0; _dri_cls=""; _dri_nother=0; _dri_sched_sum=""
    if ! git -C "$_dri_rt" merge-base --is-ancestor "$_dri_old" "$_dri_head" >/dev/null 2>&1; then
      _dri_why="the marker ${_dri_old:0:9} is not an ancestor of the checkout's HEAD ${_dri_head:0:9} (reset/rebase) — only a Step 5b verdict can re-anchor it"
    else
      _dri_rc=0; dri_delta_inert "$_dri_rt" "$_dri_old" "$_dri_head" || _dri_rc=$?
      _dri_nfiles="$DRI_N"; _dri_nother="$DRI_N_OTHER"; _dri_list="$DRI_LIST"
      if [ "$_dri_rc" -eq 2 ]; then
        _dri_why="git could not list the files changed in ${_dri_old:0:9}..${_dri_head:0:9} (unknown is not inert)"
      elif [ "$_dri_rc" -ne 0 ]; then
        _dri_why="$DRI_N_OTHER of $DRI_N file(s) changed in ${_dri_old:0:9}..${_dri_head:0:9} are outside tests/**, docs/**, *.md (first: $DRI_FIRST_OTHER) — only the helper's verdict from Step 5b can move it"
        # ga-xx7qt7a: code in the window is not yet a reason to hold — ask the rig-wide
        # question (can anything launched from this runtime be running older code?).
        # Only a positive "yes" clears _dri_why; "no" and "could not tell" keep it and
        # add why, and the reason class joins the once-per-reason log key.
        if dri_sched_proof "$_dri_rig" "$_dri_rt" "$_dri_old" "$_dri_head" "$_dri_list"; then
          _dri_via_sched=1; _dri_why=""; _dri_sched_sum="$DRI_SCHED_SUMMARY"
        else
          _dri_cls="$DRI_SCHED_CLASS"
          _dri_why="$_dri_why; the scheduled-job check (ga-xx7qt7a) did not clear it either: $DRI_SCHED_WHY"
        fi
      fi
    fi
    _dri_why_file="$DRI_DIR/$_dri_rig.idle-advance-why"
    if [ -n "$_dri_why" ]; then
      if [ "$DRY_RUN" != "1" ] && [ "$(cat "$_dri_why_file" 2>/dev/null || echo "")" != "$_dri_old $_dri_head${_dri_cls:+ $_dri_cls}" ]; then
        log "Daemon refresh: baseline for rig $_dri_rig NOT advanced by the idle check (ga-thoo16): $_dri_why."
        printf '%s' "$_dri_old $_dri_head${_dri_cls:+ $_dri_cls}" > "$_dri_why_file" 2>/dev/null || true
      fi
      continue
    fi
    if [ "$DRY_RUN" = "1" ]; then
      if [ "$_dri_via_sched" -eq 1 ]; then
        log "Daemon refresh: DRY_RUN — WOULD advance baseline for rig $_dri_rig ${_dri_old:0:9} -> ${_dri_head:0:9}: nenhum job do runtime pode estar rodando código anterior ao HEAD ($_dri_nother of $_dri_nfiles file(s) in the delta are code; $_dri_sched_sum; per-daemon pins untouched) (ga-xx7qt7a)."
      else
        log "Daemon refresh: DRY_RUN — WOULD advance baseline for rig $_dri_rig ${_dri_old:0:9} -> ${_dri_head:0:9}: delta sem daemon afetado ($_dri_nfiles file(s), all tests/**, docs/** or *.md)."
      fi
      continue
    fi
    # per-daemon pins first (same order as Step 5b: the rig-wide marker is only
    # written once the pins it implies are on disk). Not on the scheduled-job path
    # (ga-xx7qt7a): that proof is rig-wide and says nothing about a pin's own window.
    _dri_pd_file="$DRI_DIR/$_dri_rig.perdaemon"
    _dri_pd_moved=0; _dri_pd_kept=0; _dri_pd_out=""; _dri_cache=" "
    if [ "$_dri_via_sched" -eq 0 ] && [ -s "$_dri_pd_file" ]; then
      while IFS= read -r _dri_line || [ -n "$_dri_line" ]; do
        _dri_l1=""; _dri_l2=""; _dri_l3=""
        read -r _dri_l1 _dri_l2 _dri_l3 <<< "$_dri_line" || true
        _dri_new_line="$_dri_line"
        # only "<label> <hex sha>" with no flag and nothing after it is a pin we
        # may move; "<label> <sha> stuck", "<label>" alone and anything odd are
        # copied through byte for byte.
        if [ -n "$_dri_l1" ] && [ -n "$_dri_l2" ] && [ -z "$_dri_l3" ]; then
          case "$_dri_l2" in
            *[!0-9a-fA-F]*) ;;
            *)
              _dri_pin="$(git -C "$_dri_rt" rev-parse --verify -q "${_dri_l2}^{commit}" 2>/dev/null || echo "")"
              if [ -n "$_dri_pin" ] && [ "$_dri_pin" != "$_dri_head" ] \
                 && git -C "$_dri_rt" merge-base --is-ancestor "$_dri_pin" "$_dri_head" >/dev/null 2>&1; then
                case "$_dri_cache" in
                  *" $_dri_pin=ok "*) _dri_prc=0 ;;
                  *" $_dri_pin=no "*) _dri_prc=1 ;;
                  *)
                    _dri_prc=0; dri_delta_inert "$_dri_rt" "$_dri_pin" "$_dri_head" || _dri_prc=$?
                    if [ "$_dri_prc" -eq 0 ]; then _dri_cache="${_dri_cache}${_dri_pin}=ok "; else _dri_cache="${_dri_cache}${_dri_pin}=no "; fi
                    ;;
                esac
                if [ "$_dri_prc" -eq 0 ]; then
                  _dri_new_line="$_dri_l1 $_dri_head"
                  _dri_pd_moved=$((_dri_pd_moved + 1))
                fi
              fi
              ;;
          esac
        fi
        [ "$_dri_new_line" != "$_dri_line" ] || _dri_pd_kept=$((_dri_pd_kept + 1))
        _dri_pd_out="${_dri_pd_out}${_dri_new_line}"$'\n'
      done < "$_dri_pd_file"
      if [ "$_dri_pd_moved" -gt 0 ]; then
        if printf '%s' "$_dri_pd_out" > "$_dri_pd_file.tmp.$$" 2>/dev/null && mv -f "$_dri_pd_file.tmp.$$" "$_dri_pd_file" 2>/dev/null; then
          :
        else
          rm -f "$_dri_pd_file.tmp.$$" 2>/dev/null || true
          warn "could not persist the per-daemon baseline for rig $_dri_rig at $_dri_pd_file (idle advance skipped this sweep; ga-thoo16)"
          continue
        fi
      fi
    fi
    if printf '%s\n' "$_dri_head" > "$_dri_sha_file.tmp.$$" 2>/dev/null && mv -f "$_dri_sha_file.tmp.$$" "$_dri_sha_file" 2>/dev/null; then
      rm -f "$_dri_why_file" 2>/dev/null || true
      if [ "$_dri_via_sched" -eq 1 ]; then
        log "Daemon refresh: baseline for rig $_dri_rig advanced: nenhum job do runtime pode estar rodando código anterior ao HEAD (${_dri_old:0:9} -> ${_dri_head:0:9}; $_dri_nother of $_dri_nfiles file(s) in the delta are code; $_dri_sched_sum; per-daemon pins untouched) (ga-xx7qt7a)."
      else
        log "Daemon refresh: baseline for rig $_dri_rig advanced: delta sem daemon afetado (${_dri_old:0:9} -> ${_dri_head:0:9}; $_dri_nfiles file(s), all under tests/**, docs/** or *.md — no daemon or scheduled job can load them; per-daemon pins moved: $_dri_pd_moved, left as they were: $_dri_pd_kept) (ga-thoo16)."
      fi
    else
      rm -f "$_dri_sha_file.tmp.$$" 2>/dev/null || true
      warn "could not persist daemon-refresh baseline for rig $_dri_rig at $_dri_sha_file (idle advance skipped this sweep; ga-thoo16)"
    fi
  done
fi

# ── Step 0a: daemon-refresh baseline staleness alarm (ga-gjum0y) ──────────────
# Runs once per sweep, unconditionally — deliberately NOT inside Step 5b below,
# which only executes for a rig that HAS a story awaiting delivery right now.
# The whole incident this closes is a baseline stuck for 5 days while zero
# stories reached OK|SKIPPED for that rig — gating the alarm on the same
# story traffic that stopped flowing would reproduce the exact silence being
# fixed. Self-contained: scans whatever *.sha files this mechanism has itself
# already written under daemon-refresh-baseline/ (one per rig that has ever
# gone through Step 5b at least once) — no separate rig-enumeration needed.
# Dedup is by the SHA VALUE the marker is stuck at, not by wall-clock time:
# a baseline stuck on the same sha for 40 sweeps alarms once, but a baseline
# that recovers and later gets stuck on a DIFFERENT sha is a new episode and
# alarms again (invariant c: "um por sequência", never permanent silence).
DAEMON_REFRESH_BASELINE_DIR_TOP="$GC_CITY/.gc/runtime/daemon-refresh-baseline"
DAEMON_REFRESH_STALE_DAYS="${DAEMON_REFRESH_STALE_DAYS:-2}"
if [ -d "$DAEMON_REFRESH_BASELINE_DIR_TOP" ]; then
  for _drb_sha_file in "$DAEMON_REFRESH_BASELINE_DIR_TOP"/*.sha; do
    [ -f "$_drb_sha_file" ] || continue
    _drb_rig="$(basename "$_drb_sha_file" .sha)"
    # macOS (BSD stat) and Linux (GNU stat) spell "mtime as epoch seconds"
    # differently — try both, same fallback idiom used elsewhere in this repo.
    _drb_mtime="$(stat -f %m "$_drb_sha_file" 2>/dev/null || stat -c %Y "$_drb_sha_file" 2>/dev/null || echo "")"
    if [ -z "$_drb_mtime" ]; then
      warn "daemon-refresh baseline staleness check: could not stat $_drb_sha_file (unknown mtime) — skipping this rig this sweep, not silently treating as fresh."
      continue
    fi
    _drb_age_days=$(( ( $(date +%s) - _drb_mtime ) / 86400 ))
    if [ "$_drb_age_days" -ge "$DAEMON_REFRESH_STALE_DAYS" ]; then
      _drb_sha_value="$(cat "$_drb_sha_file" 2>/dev/null || echo "")"
      _drb_alarm_marker="$DAEMON_REFRESH_BASELINE_DIR_TOP/$_drb_rig.staleness-alarmed"
      _drb_already_alarmed="$(cat "$_drb_alarm_marker" 2>/dev/null || echo "")"
      if [ -n "$_drb_sha_value" ] && [ "$_drb_already_alarmed" = "$_drb_sha_value" ]; then
        : # already alarmed for this exact stuck sha — do not repeat every sweep
      else
        warn "daemon-refresh baseline for rig $_drb_rig has not advanced in ${_drb_age_days}d (stuck at ${_drb_sha_value:-<empty>}) — alarming (ga-gjum0y; this used to be silent)."
        if [ "$DRY_RUN" != "1" ]; then
          gc --city "$GC_CITY" session nudge mayor \
            "daemon-refresh baseline for rig $_drb_rig frozen ${_drb_age_days}d at ${_drb_sha_value:-<empty>} — every deploy's diff window keeps widening (ga-gjum0y). Likely cause: some daemon/scheduled-job on this rig can never reach OK|SKIPPED (e.g. a real NEEDS_GUARDED_RESTART nobody restarted, or a scheduled-job installation gap with no opt-out recorded in restart_policy.yaml)." \
            2>/dev/null || true
          # Record the marker even if the nudge above failed (gc unreachable,
          # etc.) — a lost notification should not ALSO turn into permanent
          # spam every 5 minutes; the next distinct stuck sha still alarms.
          printf '%s' "$_drb_sha_value" > "$_drb_alarm_marker" 2>/dev/null || true
        fi
      fi
    fi
  done
fi

# ── Step 0: Read runbook file ─────────────────────────────────────────────────
# Parse TOML runbook via Python (available everywhere this runs).
if [ ! -f "$RUNBOOK_FILE" ]; then
  err "Runbook file not found: $RUNBOOK_FILE"
  exit 1
fi

# get_runbook_field is defined above, before Step 0-pre (ga-thoo16).

# ── FIX 1 (ga-857v): safe untracked-vs-tracked reconciliation before ff-pull ──
# Problem: deploy_cmd typically runs `git -C <runtime> pull --ff-only`. If the
# runtime working tree holds an UNTRACKED copy of a file that the incoming merge
# adds as TRACKED (e.g. a live-served daemon that ran as an untracked file
# before its tracked version merged to main), git aborts the ff-pull:
#   "The following untracked working tree files would be overwritten by merge:
#    <file> — Please move or remove them before you merge. Aborting"
# Delivery then sets delivery:failed and the story never reaches story:done,
# even though the merge to main is durable and the content is byte-identical.
#
# This reconciler removes ONLY verified-identical duplicates. For each untracked
# file the incoming upstream adds as tracked, it compares the working-tree bytes
# against the upstream version:
#   IDENTICAL  → back up to /tmp then remove, so the ff-pull lands the tracked
#                copy (the NEVER-auto-revert invariant holds: we only delete a
#                proven-identical duplicate, never real content).
#   DIFFERENT  → do NOT touch it; collect into RECONCILE_DIFF_LIST and return 2
#                so the caller halts + escalates (uncommitted prod work is never
#                destroyed).
# Sets globals RECONCILE_DIFF_LIST (space-separated paths that differ) and
# RECONCILE_COUNT (number auto-reconciled). Honours DRY_RUN.
RECONCILE_DIFF_LIST=""
RECONCILE_COUNT=0
reconcile_untracked_for_ffpull() {
  local dir="$1"
  RECONCILE_DIFF_LIST=""
  RECONCILE_COUNT=0

  # Only meaningful for a real git working tree.
  [ -n "$dir" ] || { log "reconcile: no runtime_dir — skip"; return 0; }
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    log "reconcile: $dir is not a git work tree — skip"; return 0; }

  # Determine the incoming upstream ref (e.g. origin/main).
  local upstream remote branch
  upstream=$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || echo "")
  if [ -z "$upstream" ]; then
    branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || echo "")
    [ -n "$branch" ] && upstream="origin/$branch"
  fi
  [ -n "$upstream" ] || { log "reconcile: no upstream for $dir — skip"; return 0; }
  remote="${upstream%%/*}"

  # Refresh remote refs so the comparison reflects what the pull will merge.
  git -C "$dir" fetch --quiet "$remote" 2>/dev/null \
    || git -C "$dir" fetch --quiet 2>/dev/null || true

  local conflicts=0 u base ts backup
  # ga-j9y2mt6: the loop used to start ONE `git cat-file -e` per untracked file. The
  # whatsapp_automation runtime has ~36.9k untracked files and the mini runs at load
  # 60-160, so this step alone took ~10 min per delivered story (569/596/643 s between
  # "Runbook loaded" and "Pre-deploy merge verification OK" on 17/12). Now: ONE listing
  # of the upstream tree (trees included, like `cat-file -e` said yes for a tree too) and
  # ONE intersection; only the paths that exist upstream reach the loop below, which still
  # does its own `cat-file -e` + byte compare per candidate (so the filter only needs to
  # be a superset). Three states, never collapsed:
  #   no path in common → the loop reads an empty list and runs zero times (nothing collides);
  #   the tree listing / python3 / the temp dir failed, or the list file cannot be opened → that
  #   is NOT "nothing in common": the loop walks the WHOLE untracked list and checks one by one,
  #   exactly as before, AND a `warn` says which stage failed (ga-ejj8cpt: the slow path used to
  #   come back with no log line, so the P0 latency would have returned invisible);
  #   the untracked listing itself failed → the per-file walk re-reads it once; if that read fails
  #   too the list is empty and nothing is reconciled (the ff-pull is fatal and stops on a real
  #   collision, it does not clobber) — the warn names this as well, it is not a quiet "nothing".
  local rc_tmp="" rc_src="" rc_why="" rc_nofd=0
  rc_tmp=$(mktemp -d "${TMPDIR:-/tmp}/reconcile.XXXXXX" 2>/dev/null) || rc_tmp=""
  if [ -z "$rc_tmp" ]; then
    rc_why="mktemp -d failed under '${TMPDIR:-/tmp}' (no temp dir)"
  elif ! git -C "$dir" ls-files --others --exclude-standard -z > "$rc_tmp/untracked" 2>/dev/null; then
    rc_why="git ls-files --others failed (the per-file walk re-reads the list once; if that fails too nothing is reconciled and the ff-pull is the guard)"
  else
    rc_src="$rc_tmp/untracked"
    if ! git -C "$dir" ls-tree -r -t -z --name-only "$upstream" > "$rc_tmp/tree" 2>/dev/null; then
      rc_why="git ls-tree $upstream failed (ref gone or repo unreadable)"
    elif ! python3 -I -c '
import sys
untracked = open(sys.argv[1], "rb").read().split(b"\0")
upstream = set(open(sys.argv[2], "rb").read().split(b"\0"))
sys.stdout.buffer.write(b"".join(p + b"\0" for p in untracked if p and p in upstream))
' "$rc_tmp/untracked" "$rc_tmp/tree" > "$rc_tmp/candidates" 2>/dev/null; then
      rc_why="python3 intersection failed (python3 missing or broken)"
    else
      rc_src="$rc_tmp/candidates"
    fi
  fi
  # Opening the list is a read that can fail too (EMFILE, temp dir removed after the file was
  # written): a failed open is NOT an empty list. vazio → the file opens and holds no paths, the
  # loop runs zero times; falhou → fall back to the per-file walk and say so (warn below).
  if [ -n "$rc_src" ]; then
    if ! { exec 3< "$rc_src"; } 2>/dev/null; then
      rc_why="${rc_why:+$rc_why; }could not open the list file '$rc_src' (fd limit or temp dir gone)"
      rc_src=""
    fi
  fi
  if [ -z "$rc_src" ]; then
    if ! { exec 3< <(git -C "$dir" ls-files --others --exclude-standard -z 2>/dev/null); } 2>/dev/null; then
      rc_nofd=1
    fi
  fi
  if [ "$rc_nofd" = 1 ]; then
    warn "reconcile: NO untracked list could be opened ($rc_why) — nothing was reconciled this run; the ff-pull that follows stops on a real collision (it does not clobber)"
  elif [ -n "$rc_why" ]; then
    warn "reconcile: fast path off — $rc_why; running in per-file mode: one 'git cat-file' per untracked file (slow: ~10 min per story at ~36.9k files)"
  fi
  # Enumerate untracked (non-ignored) files; -z keeps paths with spaces safe.
  while [ "$rc_nofd" != 1 ] && IFS= read -r -d '' u <&3; do
    [ -n "$u" ] || continue
    # Does the incoming upstream add this path as tracked? If not, ignore it
    # (genuine local-only file — leave it completely alone).
    git -C "$dir" cat-file -e "$upstream:$u" 2>/dev/null || continue
    # Collision candidate. Compare working-tree bytes against incoming version.
    if git -C "$dir" show "$upstream:$u" 2>/dev/null | cmp -s - "$dir/$u"; then
      # IDENTICAL → safe to remove so the ff-pull can land the tracked copy.
      base=$(basename "$u")
      ts=$(date +%Y%m%d-%H%M%S)
      backup="/tmp/${base}.backup.${ts}.$$"
      if [ "$DRY_RUN" = "1" ]; then
        log "reconcile: DRY_RUN — WOULD backup+remove identical untracked '$u' (backup $backup)"
      else
        cp -p "$dir/$u" "$backup" 2>/dev/null || cp "$dir/$u" "$backup" 2>/dev/null || true
        rm -f "$dir/$u"
        log "reconcile: auto-reconciled identical untracked '$u' (backup: $backup)"
      fi
      RECONCILE_COUNT=$((RECONCILE_COUNT + 1))
    else
      # GENUINELY DIFFERENT → never clobber. Record for halt + escalation.
      warn "reconcile: CONFLICT — untracked '$u' DIFFERS from incoming $upstream:$u (NOT removed)"
      RECONCILE_DIFF_LIST="$RECONCILE_DIFF_LIST $u"
      conflicts=$((conflicts + 1))
    fi
  done
  exec 3<&-
  if [ -n "$rc_tmp" ]; then rm -f "$rc_tmp/untracked" "$rc_tmp/tree" "$rc_tmp/candidates"; rmdir "$rc_tmp" 2>/dev/null || true; fi

  [ "$conflicts" -gt 0 ] && return 2
  return 0
}

# ── Cross-store enumeration (ga-mt03s) ────────────────────────────────────────
# Enumerate ALL rig stores dynamically so gate:passed beads in ps-/wa-/lx-/ma-/
# dc-/gastown rigs are found by the delivery scan — not just HQ (gascity store).
# Fail-open: if gc rig list fails, fall back to HQ only so HQ stories are never
# blocked by a failing rig-list call.
# ga-266z8: cache the full rig-list JSON (not just paths) — the task reconciler
# below needs each rig's default_branch to verify merges by content, and a
# second live `gc rig list` call per candidate would be wasteful and hit Dolt
# again for no reason.
RIG_LIST_JSON=$(gc --city "$GC_CITY" rig list --json 2>/dev/null || echo "")
ALL_STORES=$(echo "$RIG_LIST_JSON" | jq -r '.rigs[].path' 2>/dev/null || echo "")
[ -z "$ALL_STORES" ] && ALL_STORES="$GC_CITY"
log "Stores to scan: $(echo "$ALL_STORES" | tr '\n' ' ')"

# ── Step 1: Find stories with gate:passed but NOT story:done ──────────────────
# Stories are identified by label story:approved (type field is null in bd).
# gate:passed is set by the quality-gate-dispatcher after merge.
# story:done is set by this script after successful delivery.
if [ -n "$FORCE_STORY_ID" ]; then
  log "Forced single-story mode: $FORCE_STORY_ID"
  STORIES_JSON="[]"
  for _store_path in $ALL_STORES; do
    [ -d "$_store_path" ] || continue
    _chunk=$(bd -C "$_store_path" list --json \
      -l "story:approved" \
      -l "gate:passed" \
      2>/dev/null \
      | jq --arg id "$FORCE_STORY_ID" --arg sp "$_store_path" \
          '[.[] | select(.id == $id) | . + {_store: $sp}]' \
      || echo "[]")
    STORIES_JSON=$(printf '%s\n%s' "$STORIES_JSON" "$_chunk" | jq -s 'add // []' || echo "$STORIES_JSON")
  done
else
  STORIES_JSON="[]"
  for _store_path in $ALL_STORES; do
    [ -d "$_store_path" ] || continue
    _chunk=$(bd -C "$_store_path" list --json \
      -l "story:approved" \
      -l "gate:passed" \
      2>/dev/null \
      | jq --arg sp "$_store_path" \
          '[.[] | select(.labels | map(select(. == "story:done")) | length == 0) | . + {_store: $sp}]' \
      || echo "[]")
    STORIES_JSON=$(printf '%s\n%s' "$STORIES_JSON" "$_chunk" | jq -s 'add // []' || echo "$STORIES_JSON")
  done
fi

COUNT=$(echo "$STORIES_JSON" | jq 'length' 2>/dev/null || echo "0")
log "Found $COUNT story/stories awaiting delivery"

# ── Step 1b: Task/bug reconciler — close gate:passed non-story beads (ga-tjqe) ─
# The gate dispatcher (ga-esbg) closes task/bug source beads directly after a
# verified merge+push. But if the dispatcher crashes BETWEEN setting gate:passed
# and calling bd close, the bead strands open/in_progress with gate:passed
# indefinitely — story-delivery only sweeps story:approved beads (Step 1 above),
# so task beads are invisible to the normal delivery path.
#
# This reconciler acts on up to TASK_MAX_ACTS_PER_SWEEP (default 10, ga-itrqx8q; it
# was ONE per sweep) gate:passed non-story beads per sweep. No deploy/prod-test —
# the gate already verified the merge. Terminal for artifact tasks.
#
# Skipped in forced single-story mode (FORCE_STORY_ID set).
#
# Dialer VM (ga-2kaan2, decided in ga-1jv274): this step does NOT ask the VM whether a merged
# voicebot change is live (Step 6a does that for stories) and does not set or release
# delivery:pending-vm — it only refuses to close a bead that already carries it (veto below).
# Why not the full gate here: of the 21 non-story beads that touched the voicebot in 120 days,
# 12 were closed by quality-gate-dispatcher.sh (ga-esbg), 0 by this step, 5 by hand, 4 are not
# closed — so the gate belongs in the dispatcher (ga-wye9vt), and a gate here would have
# protected none of them. This step also has no recorded BASE sha for
# voicebot_vm_delta_touched (it only learns "a commit for this bead id is in origin", and the
# helper rules out a guessed MERGE_SHA^), so it could only answer "unknown" and would hold
# every non-story bead in the WA rig.
#
# IMPORTANT: uses --status open,in_progress because stranded task beads are
# typically in_progress (builder claimed them), not open. bd list default shows
# only open; without --status open,in_progress they are invisible.
TASK_COUNT=0
# ga-s1qb2: cap on consecutive bd-close failures for the SAME task bead before
# the reconciler stops auto-retrying and escalates to a human instead — see
# the close:* verdict branch below. Each failed attempt used to still post a
# "Closed by delivery sweep" comment (never true) and retry forever, one Dolt
# commit per sweep (~5min cadence; wa-l30yr: 8+ in under 3 hours).
TASK_CLOSE_MAX_RETRIES=3
# wa-n27z0: minimum age (by updated_at) a gate:passed non-story bead must have
# before the task reconciler will act on it at all — see
# task_reconciler_gate_passed_too_fresh's header for the full race-condition
# rationale and the measured 391-604s (6.5-10min) gap this guards against.
# Overridable via env for tests/tuning, same idiom as the two constants above.
TASK_GATE_PASSED_MIN_AGE_MINUTES="${TASK_GATE_PASSED_MIN_AGE_MINUTES:-20}"
# ga-itrqx8q: how many candidates ONE sweep may act on (close, or re-arm story:approved). It was one ("one per
# run"), so merged beads closed at ~1 per sweep, and a sweep is >= 6 min (launchd StartInterval=309s) and ~1 h
# while stories are delivered: 104 min median from the gate PASS to the close over 21 closes in WA (05-07/12),
# 126 min for the P0 wa-plbaqm, which blocks wa-5nl4cb. A candidate that is only skipped or held (veto label,
# too fresh, no merge proof, partial) does not use it up; a close that FAILS does, so a broken bd is tried at most
# this often per sweep. TASK_MAX_ACTS_PER_SWEEP=1 is the old behaviour.
# vazio → 10 (o padrão); inválido/ilegível → 10 e um WARN (task_max_acts_from): nunca 0 (desliga o reconciliador) nem sem limite
TASK_MAX_ACTS=$(task_max_acts_from "${TASK_MAX_ACTS_PER_SWEEP:-}")
# ga-aqqj0: same cap idiom as TASK_CLOSE_MAX_RETRIES above, applied to a
# DIFFERENT loop/step — Step 3 of the STORY delivery loop below (rig runbook
# lookup), not the task reconciler. A rig value that can never have a runbook
# entry (e.g. 'origin', a git remote name wrongly resolved as a rig by Step 2
# — see derive_rig_from_comments) used to HALT every ~5min sweep forever: 18
# identical "no deploy_cmd for rig 'origin'" comments in 1h on ga-dv2gk,
# before this was noticed. See the delivery:no-deploy-cmd-retry:N /
# delivery:no-deploy-cmd-exhausted labels at Step 3.
DELIVERY_NO_DEPLOY_CMD_MAX_RETRIES=3
if [ -z "$FORCE_STORY_ID" ]; then
  # Fan-out over ALL stores (ga-mt03s): task beads in ps-/wa-/etc. rigs live in
  # their own stores, not HQ. Inject _store so mutations target the right store.
  TASK_BEADS_JSON="[]"
  for _store_path in $ALL_STORES; do
    [ -d "$_store_path" ] || continue
    _chunk=$(bd -C "$_store_path" list --json \
      --status open,in_progress \
      -l "gate:passed" \
      2>/dev/null \
      | jq --arg sp "$_store_path" '[.[] |
          select((.labels // []) | contains(["story:approved"]) | not) |
          select((.labels // []) | contains(["story:done"]) | not) |
          . + {_store: $sp}
        ]' || echo "[]")
    TASK_BEADS_JSON=$(printf '%s\n%s' "$TASK_BEADS_JSON" "$_chunk" | jq -s 'add // []' || echo "$TASK_BEADS_JSON")
  done
  TASK_COUNT=$(echo "$TASK_BEADS_JSON" | jq 'length' 2>/dev/null || echo "0")

  if [ "$TASK_COUNT" -gt 0 ]; then
    # ga-266z8: iterate candidates (not just .[0]) so a bead that fails the new
    # verification guards below doesn't head-of-line-block every other
    # candidate forever. ga-itrqx8q: act (close, or re-arm) on up to $TASK_MAX_ACTS
    # per sweep (it was one); each candidate still passes every guard below on its own.
    TASK_ACTS=0
    # ga-kqdrpdz: cost bound for the delivery:pending-restart re-check below. Each re-check is a
    # bd read + a launchctl/ps/plist probe (seconds, and ~13 s with the box at load 110), and
    # ~24 beads can be held at once. A held bead is looked at most every TASK_PR_RECHECK_SECS
    # (stamp file per bead), and at most TASK_PR_MAX_RECHECKS beads per sweep — the stamp is what
    # rotates the turn, so a bead that stays held never starves the ones behind it.
    TASK_PR_RECHECK_SECS="${TASK_PR_RECHECK_SECS:-1800}"; case "$TASK_PR_RECHECK_SECS" in ''|*[!0-9]*) TASK_PR_RECHECK_SECS=1800 ;; esac
    TASK_PR_MAX_RECHECKS="${TASK_PR_MAX_RECHECKS:-6}";   case "$TASK_PR_MAX_RECHECKS" in ''|*[!0-9]*) TASK_PR_MAX_RECHECKS=6 ;; esac
    TASK_PR_RECHECKS=0
    TASK_FETCHED_STORES=""
    _task_idx=0
    while [ "$TASK_ACTS" -lt "$TASK_MAX_ACTS" ] && [ "$_task_idx" -lt "$TASK_COUNT" ]; do
      TASK_BEAD=$(echo "$TASK_BEADS_JSON" | jq ".[$_task_idx]")
      _task_idx=$((_task_idx + 1))
      TASK_BEAD_ID=$(echo "$TASK_BEAD" | jq -r '.id')
      TASK_BEAD_TITLE=$(echo "$TASK_BEAD" | jq -r '.title // "untitled"' | head -c 80)
      TASK_STORE=$(echo "$TASK_BEAD" | jq -r '._store // ""')
      [ -z "$TASK_STORE" ] && TASK_STORE="$GC_CITY"
      # ga-s1qb2: already escalated after TASK_CLOSE_MAX_RETRIES failed close
      # attempts (see the close:* verdict branch below) — a human has been
      # notified; do not keep re-attempting (that IS the infinite-loop bug
      # this fixes). Skip without acting so the sweep tries the next
      # candidate, same "iterate past unsuitable candidates" discipline
      # ga-266z8 already established for this loop.
      TASK_CLOSE_EXHAUSTED=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["delivery:close-retry-exhausted"])) then "1" else "0" end' 2>/dev/null || echo "0")
      if [ "$TASK_CLOSE_EXHAUSTED" = "1" ]; then
        log "Task reconciler: $TASK_BEAD_ID already escalated (delivery:close-retry-exhausted, ga-s1qb2) — close kept failing after $TASK_CLOSE_MAX_RETRIES attempts and a human was notified. Skipping; checking next candidate this sweep."
        continue
      fi
      # ga-iwv0 (done==deployed, not merged): a gate:passed bead that ALSO carries
      # delivery:deploy-pending went THROUGH delivery and the DEPLOY did not complete (a hot-path
      # daemon needs a guarded restart / did not come up fresh → merged code is NOT live). It is a
      # deploy-PENDING story, NOT a no-deploy artifact task — closing it here would mark "done"
      # while the code is dormant in prod (the exact gap that closed wa-t4olb before its daemon was
      # restarted). Do NOT close: re-arm story:approved so Step 1 re-picks it and runs delivery to
      # REAL completion (story:done only after daemon-refresh verifies live). NOTE: we key on the
      # specific delivery:deploy-pending label, NOT generic delivery:failed — a prod-test
      # delivery:failed must NOT auto-retry here (a flaky test would loop forever); that path stays
      # author-driven.
      TASK_DEPLOY_PENDING=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["delivery:deploy-pending"])) then "1" else "0" end' 2>/dev/null || echo "0")
      if [ "$TASK_DEPLOY_PENDING" = "1" ]; then
        log "Task reconciler: $TASK_BEAD_ID has delivery:deploy-pending (deploy NOT live) — NOT closing; re-arming story:approved for delivery retry (ga-iwv0: done must mean deployed, not merged)."
        if [ "$DRY_RUN" = "1" ]; then
          log "DRY_RUN=1 — WOULD: bd -C $TASK_STORE label add $TASK_BEAD_ID story:approved (re-arm delivery retry; do NOT close)"
        else
          bd -C "$TASK_STORE" label add "$TASK_BEAD_ID" "story:approved" -q 2>/dev/null || true
          bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-iwv0): NOT closed — this bead carries delivery:deploy-pending, i.e. delivery ran and the deploy did NOT go live (a hot-path daemon needs a guarded restart). Closing here would mark done while the merged code is dormant in prod. Re-armed story:approved so the delivery sweep retries to completion; story:done is set only after the deploy (daemon-refresh) verifies the daemon is live on the new code." 2>/dev/null || true
        fi
        TASK_ACTS=$((TASK_ACTS + 1))
        continue
      fi

      # ga-wnxeq: a gate:passed bead that ALSO carries delivery:pending-restart
      # went through quality-gate-dispatcher.sh's own daemon-verification hold
      # (ga-l7n3v) — that hold EXPLICITLY withholds closure ("Closure is
      # WITHHELD until this is resolved ... close this bead manually once
      # confirmed live", quality-gate-dispatcher.sh ~line 5289) because a
      # long-lived daemon may still be serving code older than this merge.
      # This reconciler is a SEPARATE, independent close path (it exists to
      # catch beads the primary dispatcher crashed before closing) and had NO
      # knowledge of delivery:pending-restart at all — so it ran its OWN merge
      # check below, found the content genuinely in origin/$TASK_DEFAULT_BRANCH
      # (true — the gate DID merge it), and closed anyway, directly overriding
      # the hold. Reproduced live on wa-q3x98 (DEPLOY_FAILED — the rig's
      # runtime checkout never even pulled the merge, closed regardless) and
      # wa-5wlrd (NEEDS_GUARDED_RESTART on a sensitive daemon with no drain
      # path, "NOT auto-bounced", closed regardless) — both had a genuinely
      # merged commit, which is exactly what let this reconciler's content
      # check wave them through.
      #
      # NOT the same fix as delivery:deploy-pending (ga-iwv0) above: that
      # label's only consumer re-arms story:approved to route the bead through
      # the full STORY delivery pipeline for a daemon-refresh retry loop.
      # quality-gate-dispatcher.sh deliberately chose delivery:pending-restart
      # as a DIFFERENT, un-consumed label specifically so it would NEVER
      # trigger that story-only mechanism on a bug/task bead (see that
      # script's own comment beside its label-add call) — reusing the
      # deploy-pending branch here would revive exactly what that comment
      # says to avoid. So this is veto-only: do not close, do not relabel, do
      # not comment (the hold was already announced in full — with Mayor mail
      # and author notification — by the dispatcher at the moment it set the
      # label; commenting again on every ~5min sweep this bead is re-picked
      # would reproduce the identical Dolt-commit-spam anti-pattern ga-s1qb2
      # already fixed once for this same file). Move on to the next
      # candidate this sweep, same as the already-escalated skip above —
      # resolution is manual (human closes once confirmed live) or via
      # whatever future automation clears the label.
      #
      # ga-kqdrpdz — "veto-only" above left the hold with NO way out: nothing ever looked
      # again, so a bead whose daemons restarted days ago stayed gate:passed + open forever
      # (10/12: 23 of 24 WA beads; the Athos goal "≥95% of merged work live in ≤2h" read
      # falsely red). The hold is now RE-CHECKED each sweep against the daemons its own
      # comment names (task_pending_restart_reconfirm): released only when every one is
      # PROVEN to run code at or after the merge (process start vs the runtime checkout's
      # reflog, ga-8hfols) or to have no process at all (scheduled job / not loaded).
      # ga-4js5ffz: a JOB_NOT_INSTALLED hold is re-checked the same way, by launchd's own state
      # (plist in LaunchAgents + `launchctl list <label>` rc 0) — task_pending_restart_job_state.
      # Stale, unreadable or unpinned (extra_runtime_roots clone) all keep the hold —
      # same silence per sweep as before (a log line, no comment: the ga-s1qb2 rule).
      TASK_PENDING_RESTART=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["delivery:pending-restart"])) then "1" else "0" end' 2>/dev/null || echo "0")
      if [ "$TASK_PENDING_RESTART" = "1" ]; then
        TASK_PR_STAMP="${TASK_PR_STATE_DIR:-$GC_CITY/.gc/pending-restart-recheck}/$(basename "$TASK_STORE")__$TASK_BEAD_ID"
        # vazio/falhou ao ler o carimbo → 0 = "nunca reconferida": reconfere agora (reconferir é inerte)
        TASK_PR_LAST=$(cat "$TASK_PR_STAMP" 2>/dev/null || echo 0)
        case "$TASK_PR_LAST" in ''|*[!0-9]*) TASK_PR_LAST=0 ;; esac
        TASK_PR_NOW=$(date +%s)
        if [ $((TASK_PR_NOW - TASK_PR_LAST)) -lt "$TASK_PR_RECHECK_SECS" ]; then
          log "Task reconciler: $TASK_BEAD_ID has delivery:pending-restart — re-checked $((TASK_PR_NOW - TASK_PR_LAST))s ago and held (next re-check after ${TASK_PR_RECHECK_SECS}s, ga-kqdrpdz); NOT closing; checking next candidate this sweep."
          continue
        fi
        if [ "$TASK_PR_RECHECKS" -ge "$TASK_PR_MAX_RECHECKS" ]; then
          log "Task reconciler: $TASK_BEAD_ID has delivery:pending-restart — this sweep already re-checked $TASK_PR_RECHECKS held bead(s) (cap $TASK_PR_MAX_RECHECKS, ga-kqdrpdz); it waits for the next sweep; NOT closing."
          continue
        fi
        TASK_PR_RECHECKS=$((TASK_PR_RECHECKS + 1))
        TASK_PR_VERDICT=$(task_pending_restart_reconfirm "$TASK_STORE" "$TASK_BEAD_ID" "${REFRESH_HELPER:-$GC_CITY/packs/town-deltas/assets/daemon-refresh.sh}" || echo "hold|the re-check itself failed")
        case "$TASK_PR_VERDICT" in
          release\|*)
            TASK_PR_EVIDENCE="${TASK_PR_VERDICT#release|}"
            if [ "$DRY_RUN" = "1" ]; then
              log "DRY_RUN=1 — WOULD: bd -C $TASK_STORE label remove $TASK_BEAD_ID delivery:pending-restart + comment the proof, then continue to the normal merge-verified close (ga-kqdrpdz): $TASK_PR_EVIDENCE"
            else
              bd -C "$TASK_STORE" label remove "$TASK_BEAD_ID" "delivery:pending-restart" -q 2>/dev/null || true
              # the effect, not the exit code: a remove that did not stick must NOT go on to close
              if [ "$(task_bead_label_state "$TASK_STORE" "$TASK_BEAD_ID" "delivery:pending-restart")" != "absent" ]; then
                warn "Task reconciler: $TASK_BEAD_ID — released delivery:pending-restart but the label is still there (or the bead could not be re-read) — NOT closing; the next sweep retries (ga-kqdrpdz)."
                continue
              fi
              bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-kqdrpdz): delivery:pending-restart released. The quality gate held this bead because a daemon might still run pre-merge code (ga-l7n3v); every daemon and scheduled job its hold comment names was re-read just now and none still blocks: $TASK_PR_EVIDENCE. Evidence per daemon is the process start time against the runtime checkout's reflog (a daemon that started while the checkout already contained the merge runs that code), or no process at all (scheduled job / label not loaded). Evidence per scheduled job (a JOB_NOT_INSTALLED hold, ga-4js5ffz) is its plist in LaunchAgents plus launchctl list answering 0 — installed and loaded, which is all that verdict ever meant; it is NOT proof that a run has completed. The normal merge verification and close follow." 2>/dev/null || true
              log "Task reconciler: $TASK_BEAD_ID — delivery:pending-restart released with proof (ga-kqdrpdz): $TASK_PR_EVIDENCE"
            fi
            ;;
          *)
            log "Task reconciler: $TASK_BEAD_ID has delivery:pending-restart (daemon verification withheld closure, ga-l7n3v) and the daemons are not proven restarted after the merge (ga-kqdrpdz): ${TASK_PR_VERDICT#hold|} — NOT closing; checking next candidate this sweep."
            # the stamp is only a rate limit: failing to write it means the next sweep looks again (never a skipped check)
            if [ "$DRY_RUN" != "1" ]; then
              { mkdir -p "$(dirname "$TASK_PR_STAMP")" && printf '%s\n' "$TASK_PR_NOW" > "$TASK_PR_STAMP"; } 2>/dev/null || true
            fi
            continue
            ;;
        esac
      fi

      # ga-1jv274 (follow-up of ga-2kaan2): delivery:pending-vm is the dialer-VM
      # hold (Step 6a) — the merge is in main but the VM does not run that
      # voicebot code yet. This reconciler closes on merge proof alone, so a
      # hold it does not know about is a hold it overrides, same as
      # delivery:pending-restart above. Veto-only, for the same reasons: do not
      # close, do not relabel (only a VM proven em dia releases it, and that
      # check is not made here — see this step's header), do not comment (the
      # hold was announced when it was set; a comment per ~5min sweep is the
      # ga-s1qb2 anti-pattern). Unlike the pending-restart read above, a jq
      # failure here reads as HELD ("1"), not "no hold": labels that could not
      # be read are not evidence the hold is absent (error != empty).
      TASK_PENDING_VM=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["delivery:pending-vm"])) then "1" else "0" end' 2>/dev/null || echo "1")
      if [ "$TASK_PENDING_VM" = "1" ]; then
        log "Task reconciler: $TASK_BEAD_ID has delivery:pending-vm (dialer VM does not run the merged voicebot code yet, ga-2kaan2) — NOT closing; checking next candidate this sweep."
        continue
      fi

      # wa-n27z0: the TASK_PENDING_RESTART veto just above only helps once
      # delivery:pending-restart actually exists on the bead — but that label
      # is set by a LATER step of the SAME (still-running, not crashed)
      # quality-gate-dispatcher.sh invocation that set gate:passed, and the two
      # writes are 391-604s (6.5-10min) apart in every incident measured live
      # (wa-n27z0). A bead scanned before the hold verdict lands looks
      # identical to one the dispatcher already cleared — this reconciler
      # cannot tell "hold is coming" from "no hold needed" without waiting.
      # See task_reconciler_gate_passed_too_fresh's header for the full
      # incident and the asymmetric-cost reasoning for erring toward "wait".
      TASK_UPDATED_AT=$(echo "$TASK_BEAD" | jq -r '.updated_at // ""' 2>/dev/null || echo "")
      if task_reconciler_gate_passed_too_fresh "$TASK_UPDATED_AT" "$(date +%s)" "$TASK_GATE_PASSED_MIN_AGE_MINUTES"; then
        log "Task reconciler: $TASK_BEAD_ID gate:passed still fresh (updated_at=$TASK_UPDATED_AT, <${TASK_GATE_PASSED_MIN_AGE_MINUTES}min old) — the dispatcher invocation that merged this may still be mid-flight on its own daemon-liveness check and has not had time to land delivery:pending-restart if a hold applies (wa-n27z0). NOT closing yet; checking next candidate this sweep."
        continue
      fi
      # wa-x6ggx: updated_at ALONE just said "old enough" — but bd label
      # add/remove never bumps updated_at (confirmed empirically), and
      # gate:passed is ALWAYS applied via a label-only mutation, so updated_at
      # can be stale by exactly the amount that matters here. Double-check
      # against the bead's true last-touched time (events table, includes
      # label mutations) before trusting the "proceed" verdict — live repro
      # wa-1psgk (2026-09-09): updated_at reflected an unrelated earlier
      # update at the instant gate:passed landed 6sec before the sweep closed
      # it. Only paid on THIS path (updated_at already said "proceed") — the
      # common case where updated_at alone already says "too fresh" above is
      # unaffected and unslowed by the extra query.
      TASK_LAST_EVENT_AT=$(task_bead_last_event_at "$TASK_STORE" "$TASK_BEAD_ID")
      TASK_EFFECTIVE_UPDATED_AT=$(task_gate_passed_age_anchor "$TASK_UPDATED_AT" "$TASK_LAST_EVENT_AT")
      if task_reconciler_gate_passed_too_fresh "$TASK_EFFECTIVE_UPDATED_AT" "$(date +%s)" "$TASK_GATE_PASSED_MIN_AGE_MINUTES"; then
        log "Task reconciler: $TASK_BEAD_ID gate:passed still fresh once label-only mutations are accounted for (effective anchor=$TASK_EFFECTIVE_UPDATED_AT, updated_at alone read $TASK_UPDATED_AT, <${TASK_GATE_PASSED_MIN_AGE_MINUTES}min old, wa-x6ggx) — NOT closing yet; checking next candidate this sweep."
        continue
      fi

      # ga-266z8: NEVER trust the gate:passed label alone before closing — it can
      # be PROPAGATED from a sling/earlier run while the parent's own latest gate
      # run FAILED (confirmed false-closes: ga-opyus, ga-t1ub9, both manually
      # re-opened). Two guards, mirroring the already-fixed sibling ga-v8ui5
      # (verify by content, never by label alone):
      #   (1) a contradicting gate:failed/gate:needs-fix label means gate:passed
      #       is stale/propagated, not evidence — the gate has not resolved.
      #   (2) absent that, require independent proof the fix landed in
      #       origin/<default_branch>: scan for a commit whose conventional-commit
      #       SCOPE is this bead id (same discriminator merged-bead-janitor.sh
      #       uses) — a content check, since the reconciler has no branch name
      #       for a task bead to run merge-base --is-ancestor against.
      TASK_CONTRADICTED=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | any(. == "gate:failed" or . == "gate:needs-fix")) then "1" else "0" end' 2>/dev/null || echo "0")

      # ga-tuk26: run content-verification UNCONDITIONALLY, even when
      # TASK_CONTRADICTED=1. This used to be gated on `!= "1"`, which meant a
      # contradicted bead's TASK_MERGE_VERIFIED stayed hard-coded 0 forever —
      # task_reconciler_verdict()'s contradiction check then short-circuited
      # before that value was ever meaningful, so the bead could NEVER earn
      # the independent proof that would let it resolve (it just sat stuck,
      # even after whatever wrote the stale gate:failed/gate:needs-fix
      # stopped recurring). This never trusts the label pair alone in the
      # OTHER direction either: task_reconciler_verdict still keeps an
      # unverified contradicted bead stuck, unconditionally — see that
      # function for the fail-safe half of this fix.
      TASK_MERGE_VERIFIED=0
      TASK_DEFAULT_BRANCH=$(echo "$RIG_LIST_JSON" | jq -r --arg p "$TASK_STORE" '(.rigs[] | select(.path==$p) | .default_branch) // "main"' 2>/dev/null || echo "main")
      [ -z "$TASK_DEFAULT_BRANCH" ] && TASK_DEFAULT_BRANCH="main"
      TASK_GITDIR_PAIR=$(rig_gitdir "$TASK_STORE")
      TASK_GDIR="${TASK_GITDIR_PAIR%$'\t'*}"
      TASK_CONTAINER="${TASK_GITDIR_PAIR#*$'\t'}"
      task_reconciler_fetch_once "$TASK_STORE" "$TASK_GDIR" "$TASK_CONTAINER" "$TASK_DEFAULT_BRANCH"
      TASK_DELIVERY_NOTE=""   # filled only when the proof comes from a rig other than the bead's store
      TASK_XR_LOOKED=""       # what the other-repo look found, for the "not found" log line
      if scan_commit_subject_for_bead "$TASK_GDIR" "$TASK_CONTAINER" "origin/$TASK_DEFAULT_BRANCH" "$TASK_BEAD_ID" >/dev/null 2>&1; then
        TASK_MERGE_VERIFIED=1
      else
        # ga-qgpmnvh: the code may live in another rig's repo — look where the gate says it merged.
        TASK_XR_RC=0
        TASK_XR=$(task_reconciler_delivery_repo "$TASK_STORE" "$TASK_BEAD_ID" "$RIG_LIST_JSON") || TASK_XR_RC=$?
        case "$TASK_XR_RC" in
          0)
            IFS=$'\t' read -r TASK_XR_RIG TASK_XR_PATH TASK_XR_BRANCH <<<"$TASK_XR"
            TASK_XR_PAIR=$(rig_gitdir "$TASK_XR_PATH")
            TASK_XR_GDIR="${TASK_XR_PAIR%$'\t'*}"
            TASK_XR_CONTAINER="${TASK_XR_PAIR#*$'\t'}"
            task_reconciler_fetch_once "$TASK_XR_PATH" "$TASK_XR_GDIR" "$TASK_XR_CONTAINER" "$TASK_XR_BRANCH"
            if TASK_XR_SHA=$(scan_commit_subject_for_bead "$TASK_XR_GDIR" "$TASK_XR_CONTAINER" "origin/$TASK_XR_BRANCH" "$TASK_BEAD_ID"); then
              # A bead delivered outside its store may have a branch per repo: one merged
              # is not all merged. Open marker, or a check that did not run, holds it.
              # vazio → nenhum marker aberto, segue; consulta bd que falha (ou helper ausente) → segura (não fecha)
              TASK_XR_SIB_RC=0
              TASK_XR_SIBLINGS=$(gate_bead_sibling_status_lines "$GC_CITY" "$TASK_BEAD_ID") || TASK_XR_SIB_RC=$?
              if [ "$TASK_XR_SIB_RC" != "0" ] || [ -n "$TASK_XR_SIBLINGS" ]; then
                log "Task reconciler: $TASK_BEAD_ID has commit $TASK_XR_SHA in rig $TASK_XR_RIG but another gate marker for it is still open, or that could not be checked (rc=$TASK_XR_SIB_RC: ${TASK_XR_SIBLINGS:-no output}) (ga-qgpmnvh) — NOT closing; checking next candidate this sweep."
                continue
              fi
              TASK_MERGE_VERIFIED=1
              TASK_GDIR="$TASK_XR_GDIR"; TASK_CONTAINER="$TASK_XR_CONTAINER"; TASK_DEFAULT_BRANCH="$TASK_XR_BRANCH"
              TASK_DELIVERY_NOTE=" Delivered in rig $TASK_XR_RIG (named by the gate's merge comment, not the bead's store): commit $TASK_XR_SHA on origin/$TASK_XR_BRANCH (ga-qgpmnvh)."
            else
              TASK_XR_LOOKED="; nor found in origin/$TASK_XR_BRANCH of rig $TASK_XR_RIG, named by the gate's merge comment (an unreadable repo or ref reads the same)"
            fi
            ;;
          1) : ;;
          *) TASK_XR_LOOKED="; whether another rig's repo has it could NOT be checked (bead comments or rig list unreadable)" ;;
        esac
      fi

      # ga-as3p1: the bead-scoped scan above proves "some commit for this
      # bead id landed" — true for ANY slice that ever passed, not
      # necessarily the slice that is CURRENTLY failing (multi-slice
      # false-positive, measured live on wa-7l2u3 — see
      # task_reconciler_failed_sha_resolved's header for the full incident).
      # When a gate-sha-failed stamp names the SPECIFIC rejected sha, that is
      # strictly better evidence and must override the bead-scoped guess in
      # BOTH directions (a still-unmerged failed sha must NOT be waved
      # through just because a sibling slice merged; an ancestor failed sha
      # DOES resolve, even absent a bead-scoped hit — the hold-class case).
      # No stamp recorded at all ("absent") leaves TASK_MERGE_VERIFIED at the
      # bead-scoped value above — there is nothing sha-specific to disprove
      # staleness with, so this falls back to the pre-ga-as3p1 behavior
      # rather than guessing in either direction.
      if [ "$TASK_CONTRADICTED" = "1" ]; then
        TASK_LABELS_SPACE=$(echo "$TASK_BEAD" | jq -r '(.labels // []) | join(" ")' 2>/dev/null || echo "")
        case "$(task_reconciler_failed_sha_resolved "$TASK_GDIR" "$TASK_CONTAINER" "origin/$TASK_DEFAULT_BRANCH" "$TASK_LABELS_SPACE")" in
          yes) TASK_MERGE_VERIFIED=1 ;;
          no)  TASK_MERGE_VERIFIED=0 ;;
          *)   : ;;  # absent — keep the bead-scoped TASK_MERGE_VERIFIED as-is
        esac
      fi

      # ga-tuk26: if the contradiction is now independently PROVEN stale
      # (contradicted AND the commit really did land), clear the residual
      # gate:failed/gate:needs-fix labels regardless of the eventual verdict
      # below (close, or kept for an unrelated reason like partial-scope) —
      # a bead should never sit there LOOKING contradicted once we have
      # positive proof it is not. Never runs in the unverified case (stays
      # maximally conservative — see task_reconciler_verdict). ga-as3p1:
      # TASK_MERGE_VERIFIED is now sha-scoped whenever a gate-sha-failed
      # stamp exists (see above); this block is otherwise unchanged.
      TASK_CONTRADICTION_RESOLVED=0
      if [ "$TASK_CONTRADICTED" = "1" ] && [ "$TASK_MERGE_VERIFIED" = "1" ]; then
        TASK_CONTRADICTION_RESOLVED=1
        log "Task reconciler: $TASK_BEAD_ID contradiction (gate:failed/gate:needs-fix) proven STALE — the rejected sha (or, absent a gate-sha-failed stamp, a commit for this bead) is verified in origin/$TASK_DEFAULT_BRANCH (ga-as3p1/ga-tuk26). Clearing residual labels."
        if [ "$DRY_RUN" = "1" ]; then
          log "DRY_RUN=1 — WOULD: bd -C $TASK_STORE label remove $TASK_BEAD_ID gate:failed / gate:needs-fix (ga-tuk26 stale-contradiction clear)"
        else
          bd -C "$TASK_STORE" label remove "$TASK_BEAD_ID" "gate:failed" -q 2>/dev/null || true
          bd -C "$TASK_STORE" label remove "$TASK_BEAD_ID" "gate:needs-fix" -q 2>/dev/null || true
          bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-as3p1/ga-tuk26): gate:failed/gate:needs-fix cleared — independently verified (sha-scoped where a gate-sha-failed stamp exists, ga-as3p1; bead-scoped content check otherwise, ga-266z8) that origin/$TASK_DEFAULT_BRANCH now contains the resolving commit, proving the coexisting gate:passed reflects the latest cycle and the earlier FAIL-cycle residue was stale.$TASK_DELIVERY_NOTE" 2>/dev/null || true
        fi
      fi

      # ga-k2wjn: does the task bead ALREADY carry delivery:partial (primary
      # dispatcher already held+escalated it — nothing new to do here beyond
      # not closing) or scope_covered:all (explicit author override — trust
      # it, and let it override a prior hold too, ga-3k70w2), or — the
      # crash-window case, primary dispatcher never reached this decision —
      # does its OWN body look like it enumerates multiple approved
      # deliverables? Precedence lives in task_reconciler_is_partial above.
      TASK_ALREADY_PARTIAL=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["delivery:partial"])) then "1" else "0" end' 2>/dev/null || echo "0")
      TASK_SCOPE_COVERED_ALL=$(echo "$TASK_BEAD" | jq -r 'if ((.labels // []) | contains(["scope_covered:all"])) then "1" else "0" end' 2>/dev/null || echo "0")
      TASK_TEXT=$(echo "$TASK_BEAD" | jq -r '((.description // "") + "\n" + (.notes // ""))' 2>/dev/null || echo "")
      TASK_IS_PARTIAL=0
      # ga-zhfk8: capture the detected list lines (stdout on a hit) so the
      # hold message below can cite them instead of asserting without
      # showing. ga-3k70w2: pass the title too (guard.sh's v4 signature) —
      # the backstop used to call this text-only, which is one more way it
      # was weaker than the primary (title-level enumeration went undetected).
      TASK_PARTIAL_REASON_FILE=$(mktemp 2>/dev/null || echo "/tmp/tgdlp-$$.err")
      if TASK_PARTIAL_EVIDENCE=$(task_reconciler_is_partial "$TASK_ALREADY_PARTIAL" "$TASK_SCOPE_COVERED_ALL" "$TASK_TEXT" "$TASK_BEAD_TITLE" 2>"$TASK_PARTIAL_REASON_FILE"); then
        TASK_IS_PARTIAL=1
      fi
      TASK_PARTIAL_REASON_RAW=$(cat "$TASK_PARTIAL_REASON_FILE" 2>/dev/null || echo "")
      rm -f "$TASK_PARTIAL_REASON_FILE"
      # ga-a7bt6u: the advisory sub-case (rc=1, an unclassifiable-header run
      # cleared the >=3-item bar under gate_delivery_looks_partial) used to
      # just fall into this script's own log (exec redirects the whole
      # script's stderr to $LOG at top, see above) — captured, but nowhere a
      # human reviewing THIS bead would look. Mirrors
      # quality-gate-dispatcher.sh's advisory consumption; this backstop
      # needs its own capture since it only runs the crash-window case (the
      # primary dispatcher never reached this bead). scope:advisory is
      # additive/non-blocking — never delivery:partial or scope:needs-review,
      # which hold the bead; that would reopen exactly the deadlock
      # ga-cjrxh's release-over-hold bias exists to prevent.
      if [ "$TASK_IS_PARTIAL" != "1" ] && printf '%s' "$TASK_PARTIAL_REASON_RAW" | grep '^escopo-multiplo:possivel' >/dev/null; then
        if [ "$DRY_RUN" = "1" ]; then
          log "DRY_RUN=1 — WOULD: bd -C $TASK_STORE comment $TASK_BEAD_ID (scope advisory, ga-a7bt6u) + label scope:advisory"
        else
          # ga-slef4d6: ONCE per (bead, finding). This block runs on every sweep for a bead that stays open
          # (merge not proven yet, sibling marker open, ...), and it used to post unconditionally: 498 identical
          # comments on ps-7zq7. The helper reads the bead's comments first (found -> skip, unreadable -> post
          # nothing) and stamps each post with a fingerprint; it logs its own WARN when it COULD NOT post (an advisory already there is skipped quietly).
          # No branch tip is known here, so the key is (bead, finding): a changed finding is a new comment.
          gate_scope_advisory_post "$TASK_STORE" "$TASK_BEAD_ID" "" "$TASK_PARTIAL_REASON_RAW" \
            "Gate scope advisory (ga-a7bt6u, task reconciler backstop)" || true
        fi
      fi

      TASK_VERDICT=$(task_reconciler_verdict "$TASK_CONTRADICTED" "$TASK_MERGE_VERIFIED" "$TASK_IS_PARTIAL")
      case "$TASK_VERDICT" in
        close:*)
          log "Task reconciler: gate:passed non-story bead $TASK_BEAD_ID ($TASK_BEAD_TITLE) in store $TASK_STORE — verified merged ($TASK_VERDICT) — closing (no deploy/prod-test)."
          if [ "$DRY_RUN" = "1" ]; then
            log "DRY_RUN=1 — WOULD: bd -C $TASK_STORE close $TASK_BEAD_ID (gate:passed task reconciler, ga-tjqe; ancestry-verified ga-266z8)"
          else
            # ga-s1qb2: verify the close's OWN exit code before claiming
            # success below — this used to be `... || warn "..."` (a
            # non-fatal log line), after which the comment+log+delivery-log
            # calls ran UNCONDITIONALLY, so a FAILED close (e.g. bd's own
            # ownership guard refusing because assignee/actor are the same
            # agent under two identity forms) still got a bead comment
            # claiming "Closed by delivery sweep" and a delivery-log entry
            # claiming result:"task_closed" — neither true. Since nothing
            # about the bead's own state changed, the next sweep re-selected
            # it and repeated the exact same false claim: wa-l30yr collected
            # 8+ identical comments (one Dolt commit each) in under 3 hours
            # before a human noticed and force-closed it by hand.
            # `if ! VAR=$(cmd); then` (not a bare `VAR=$(cmd) || ...`) is
            # this file's own established idiom for capturing a failing
            # command's output without tripping `set -euo pipefail` — see
            # the story_merge_verdict call above for the same pattern with
            # its own explanatory comment.
            TASK_CLOSE_STDERR=""
            if ! TASK_CLOSE_STDERR=$(bd -C "$TASK_STORE" close "$TASK_BEAD_ID" \
                  -r "Delivery task reconciler (ga-tjqe): gate:passed non-story bead closed — merge verified by content-in-origin-$TASK_DEFAULT_BRANCH check (ga-266z8), not the label alone. Gate dispatcher's direct-close (ga-esbg) was the primary path; this sweep catches beads the dispatcher did not close (e.g., crash between gate:passed + bd close).$TASK_DELIVERY_NOTE" \
                  2>&1 >/dev/null); then
              # Third state (ga-s1qb2): "refused by bd's own ownership guard
              # because assignee/actor are the same agent under two identity
              # forms" is a KNOWN, expected, non-error condition — distinct
              # from an unrecognized/generic failure. Neither is silently
              # discarded (the old `2>/dev/null` did exactly that); both are
              # recorded, and the reason is quoted verbatim to whoever
              # eventually has to act on it.
              case "$TASK_CLOSE_STDERR" in
                *"reclaim or use --force to override"*) TASK_CLOSE_REASON="ownership-refused" ;;
                *) TASK_CLOSE_REASON="error" ;;
              esac
              TASK_CLOSE_RETRY=$(echo "$TASK_BEAD" | jq -r '
                (.labels // []) | map(select(startswith("delivery:close-retry:"))) | .[0] // ""
                | if . == "" then "0" else ltrimstr("delivery:close-retry:") end
              ' 2>/dev/null || echo "0")
              TASK_CLOSE_RETRY_NEXT=$((TASK_CLOSE_RETRY + 1))
              warn "Task reconciler: could not close $TASK_BEAD_ID ($TASK_CLOSE_REASON, attempt $TASK_CLOSE_RETRY_NEXT/$TASK_CLOSE_MAX_RETRIES): $TASK_CLOSE_STDERR"
              if [ "$TASK_CLOSE_RETRY_NEXT" -ge "$TASK_CLOSE_MAX_RETRIES" ]; then
                # Cap reached (ga-s1qb2 item c): stop retrying — the early
                # delivery:close-retry-exhausted skip-check above prevents
                # this bead from ever reaching this branch again. Escalate to
                # Mayor exactly like the keep:partial-delivery verdict below
                # already does for its own "reconciler stuck, needs a human"
                # case — same shape, same file, same mail convention.
                [ "$TASK_CLOSE_RETRY" -gt 0 ] && bd -C "$TASK_STORE" label remove "$TASK_BEAD_ID" "delivery:close-retry:$TASK_CLOSE_RETRY" -q 2>/dev/null || true
                bd -C "$TASK_STORE" label add "$TASK_BEAD_ID" "delivery:close-retry-exhausted" -q 2>/dev/null || true
                bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-s1qb2): gate:passed and independently merge-verified, but bd close has now failed $TASK_CLOSE_RETRY_NEXT/$TASK_CLOSE_MAX_RETRIES times ($TASK_CLOSE_REASON) — NOT retrying further to avoid an unbounded loop of identical comments (this replaced a prior version of this sweep that retried forever). Last error: $TASK_CLOSE_STDERR. A human needs to close this bead manually (or resolve the ownership conflict) once ready; remove the delivery:close-retry-exhausted label to let the reconciler try again automatically." 2>/dev/null || true
                gc --city "$GC_CITY" mail send mayor \
                  -s "Delivery reconciler: close retries exhausted for $TASK_BEAD_ID" \
                  -m "$(printf 'Task bead %s (%s) is gate:passed and independently merge-verified, but the delivery task reconciler could not close it after %s attempts (%s). Last error: %s\n\nStore: %s\n\nThis bead will no longer be auto-retried (ga-s1qb2 retry cap) — close it manually once the underlying issue (likely an ownership/actor identity mismatch — see bd close --help) is resolved, or remove label delivery:close-retry-exhausted to let the reconciler try again.' \
                    "$TASK_BEAD_ID" "$TASK_BEAD_TITLE" "$TASK_CLOSE_MAX_RETRIES" "$TASK_CLOSE_REASON" "$TASK_CLOSE_STDERR" "$TASK_STORE")" \
                  2>/dev/null || warn "Task reconciler: could not mail Mayor close-retry-exhausted escalation for $TASK_BEAD_ID (ga-s1qb2)"
              else
                [ "$TASK_CLOSE_RETRY" -gt 0 ] && bd -C "$TASK_STORE" label remove "$TASK_BEAD_ID" "delivery:close-retry:$TASK_CLOSE_RETRY" -q 2>/dev/null || true
                bd -C "$TASK_STORE" label add "$TASK_BEAD_ID" "delivery:close-retry:$TASK_CLOSE_RETRY_NEXT" -q 2>/dev/null || true
              fi
              mkdir -p "$(dirname "$DELIVERY_LOG")"
              jq -c -n \
                --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                --arg task_id "$TASK_BEAD_ID" \
                --arg task_title "$TASK_BEAD_TITLE" \
                --arg result "task_close_failed" \
                --arg reason "$TASK_CLOSE_REASON" \
                --arg attempt "$TASK_CLOSE_RETRY_NEXT" \
                --arg dry_run "$DRY_RUN" \
                '{ts: $ts, event: "task_reconcile", task_id: $task_id, task_title: $task_title, result: $result, reason: $reason, attempt: ($attempt | tonumber), dry_run: $dry_run}' \
                >> "$DELIVERY_LOG" 2>/dev/null || true
            else
              bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-tjqe): gate:passed is set and this bead is not a story (no story:approved). Verified merged by scanning origin/$TASK_DEFAULT_BRANCH for a commit scoped to this bead id (ga-266z8 — the label alone is never trusted). Closed by delivery sweep — terminal for artifact tasks.$TASK_DELIVERY_NOTE" 2>/dev/null || true
              log "Task reconciler: closed $TASK_BEAD_ID"
              mkdir -p "$(dirname "$DELIVERY_LOG")"
              jq -c -n \
                --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                --arg task_id "$TASK_BEAD_ID" \
                --arg task_title "$TASK_BEAD_TITLE" \
                --arg result "task_closed" \
                --arg dry_run "$DRY_RUN" \
                '{ts: $ts, event: "task_reconcile", task_id: $task_id, task_title: $task_title, result: $result, dry_run: $dry_run}' \
                >> "$DELIVERY_LOG" 2>/dev/null || true
            fi
          fi
          TASK_ACTS=$((TASK_ACTS + 1))
          ;;
        keep:partial-delivery)
          if [ "$TASK_ALREADY_PARTIAL" = "1" ]; then
            log "Task reconciler: $TASK_BEAD_ID already held as delivery:partial (ga-k2wjn) — NOT closing; checking next candidate this sweep."
          else
            log "Task reconciler: $TASK_BEAD_ID gate:passed but body looks PARTIAL (ga-k2wjn heuristic, crash-window catch — primary dispatcher never labeled it) — holding, NOT closing; escalating to Mayor."
            if [ "$DRY_RUN" = "1" ]; then
              log "DRY_RUN=1 — WOULD: label $TASK_BEAD_ID delivery:partial + scope:needs-review, comment, mail mayor (ga-k2wjn task-reconciler backstop)"
            else
              # ga-6dpoa: scope:needs-review, NOT gate:needs-human(:partial-delivery) — the
              # latter collides with lifecycle-coherence-janitor's R7 rule (treats any
              # gate:needs-human* label as non-implementable and strips gc.routed_to).
              # gate:passed (already set) is what actually keeps Pilot from re-dispatching;
              # this label is purely the human-visible "why". See quality-gate-dispatcher.sh's
              # primary-path sibling of this block for the full rationale.
              bd -C "$TASK_STORE" label add "$TASK_BEAD_ID" "delivery:partial" -q 2>/dev/null || true
              bd -C "$TASK_STORE" label add "$TASK_BEAD_ID" "scope:needs-review" -q 2>/dev/null || true
              # ga-pm93k: mirrors quality-gate-dispatcher.sh's primary-path
              # sibling of this block verbatim (existing convention) — the
              # message stops asserting the list-structure signal as a
              # verified deliverable count (an "OU"/"ou alternativamente"/
              # "OR"-led item is an alternative to the item before it, not
              # an extra deliverable) and always requests the git-log check
              # that actually discriminates "gate passed" from "is ready",
              # independent of whether the primary dispatcher or this
              # crash-window backstop produced the hold. See that sibling
              # block for the full rationale.
              TASK_SCOPE_HOLD_WEAK_SIGNAL_NOTE="this bead body CONTAINS a numbered/lettered list structure (>=3 consecutive items — see detected lines below) that MAY enumerate multiple approved deliverables. This is a structural signal, not a verified count: an item starting with an alternative conjunction (OU, ou alternativamente, OR) is an ALTERNATIVE to the item before it, not an extra deliverable, so the real scope can be smaller than the item count suggests — read the detected lines before assuming N separate deliverables."
              TASK_SCOPE_HOLD_ALWAYS_CHECK="Before deciding, ALWAYS also run: git log --oneline --all --grep=$TASK_BEAD_ID — and compare the result against origin/$TASK_DEFAULT_BRANCH. A bead commit that exists but never reached that branch is what actually discriminates gate passed from ready, independent of this list signal."
              bd -C "$TASK_STORE" comment "$TASK_BEAD_ID" "Delivery task reconciler (ga-k2wjn/ga-zhfk8 backstop): gate:passed is set and this bead is not a story, but $TASK_SCOPE_HOLD_WEAK_SIGNAL_NOTE The primary gate dispatcher never labeled this (crash-window — ga-esbg did not complete on it), so this sweep is doing so now instead of closing. $TASK_SCOPE_HOLD_ALWAYS_CHECK If this diff genuinely covers every enumerated item, add label scope_covered:all and close manually; otherwise the remaining items are still live on this bead.

$TASK_PARTIAL_EVIDENCE" 2>/dev/null || true
              gc --city "$GC_CITY" mail send mayor \
                -s "Gate held for scope review: $TASK_BEAD_ID (ga-k2wjn backstop)" \
                -m "$(printf 'Task bead %s carries gate:passed and looks merged, but %s The primary gate dispatcher never labeled it delivery:partial (crash-window), so the story-delivery task reconciler is holding it now instead of closing.\n\n%s\n\n%s\n\nReview the diff against the full enumerated scope: if complete, add label scope_covered:all and close manually; if partial, the remaining items are still live on this bead.\n\nBead: %s   Store: %s' \
                  "$TASK_BEAD_ID" "$TASK_SCOPE_HOLD_WEAK_SIGNAL_NOTE" "$TASK_PARTIAL_EVIDENCE" "$TASK_SCOPE_HOLD_ALWAYS_CHECK" "$TASK_BEAD_ID" "$TASK_STORE")" \
                2>/dev/null || warn "Task reconciler: could not mail Mayor scope-hold escalation for $TASK_BEAD_ID (ga-k2wjn)"
            fi
          fi
          ;;
        keep:contradicted-by-gate-failed-or-needs-fix)
          log "Task reconciler: $TASK_BEAD_ID carries gate:passed but ALSO gate:failed/gate:needs-fix (ga-266z8 contradiction guard) — NOT closing; checking next candidate this sweep."
          ;;
        *)
          log "Task reconciler: $TASK_BEAD_ID has gate:passed but no commit scoped to it was found in origin/$TASK_DEFAULT_BRANCH$TASK_XR_LOOKED (ga-266z8 — never trust the label alone) — NOT closing this sweep; checking next candidate."
          ;;
      esac
    done
    log "Task reconciler: acted on $TASK_ACTS of $TASK_COUNT candidate(s) this sweep (cap $TASK_MAX_ACTS, examined $_task_idx; the rest waits for the next sweep)."
  fi
fi
# ── End Step 1b ──────────────────────────────────────────────────────────────

if [ "$COUNT" = "0" ] && [ "$TASK_COUNT" = "0" ]; then
  log "No stories or tasks pending delivery. Exiting."
  exit 0
fi

if [ "$COUNT" = "0" ]; then
  log "No stories pending delivery (task reconciler sweep done). Exiting."
  exit 0
fi

# Iterate all eligible stories — avoids head-of-line blocking when .[0] halts.
while IFS= read -r STORY; do
  # Reset per-iteration state so a prior story's halt never bleeds into the next.
  NO_HARNESS=0
  STORY_TEST_MISSING=0
  RUN_RECONCILE=0
  RECONCILE_COUNT=0
  RECONCILE_DIFF_LIST=""
  PRE_DEPLOY_SHA=""
  POST_DEPLOY_SHA=""
  STALENESS_GATE=0
  MERGE_VERDICT=""
  MERGE_SHA=""
  MERGE_REF=""

  STORY_ID=$(echo "$STORY" | jq -r '.id')
  # Cross-store (ga-mt03s): each bead carries a _store field set during fan-out.
  # All bd mutations for this story target STORY_STORE, not hardwired GC_CITY.
  STORY_STORE=$(echo "$STORY" | jq -r '._store // ""')
  [ -z "$STORY_STORE" ] && STORY_STORE="$GC_CITY"
  STORY_TITLE=$(echo "$STORY" | jq -r '.description // .title // "untitled"' | head -c 80)
  STORY_LABELS=$(echo "$STORY" | jq -r '(.labels // []) | join(",")')

  log "Processing story $STORY_ID: $STORY_TITLE"
  log "Labels: $STORY_LABELS"

# ga-rugqks: $STORY_LABELS above is a Step-1-time snapshot — re-verify the
# bead's CURRENT status fresh before doing anything else this iteration.
# Any bead reaching this loop already carries gate:passed (Step 1's own
# selector requires it), so skipping an already-closed one here can never
# be used to dodge delivery verification for a bead that still needs it —
# it only stops reprocessing a bead someone already closed with proof.
if story_bead_closed_now "$STORY_STORE" "$STORY_ID"; then
  log "Story $STORY_ID is already closed (verified live, not from the Step-1 label snapshot) — skipping, no mutation."
  continue
fi

# Skip if already marked story:done (idempotency guard)
if echo "$STORY_LABELS" | grep "story:done" >/dev/null; then
  log "Story $STORY_ID already labeled story:done — skipping."
  continue
fi

# Skip if already in delivery (prevents parallel runs) -- UNLESS the lock is
# STALE (ga-015qqe): wa-r4ehy.2 sat wedged ~3.5h because this check was
# unconditional -- every OTHER lock in this file is staleness-aware (search
# "staleness" above: the post-deploy town-root gate ga-rhtu, the daemon-
# refresh baseline alarm ga-gjum0y, the gate:failed/gate:needs-fix
# contradiction check ga-tuk26/ga-as3p1) but this one just checked "does the
# label exist" -- if the run that set it crashed/was killed (e.g. resource
# pressure) before reaching any of its 6 cleanup call sites, nothing ever
# re-evaluates whether it's actually still alive, and the story is wedged
# permanently.
#
# Fail-closed direction: only treat as stale (and renew) when the recorded
# timestamp is PRESENT and UNAMBIGUOUSLY past the ceiling. A missing/
# unparseable timestamp (e.g. a delivery:running set before this fix shipped,
# with no metadata) is never treated as stale -- that could clobber a
# genuinely slow-but-live delivery just because we can't prove it isn't
# done. $STORY is the same Step-1
# snapshot STORY_LABELS itself came from, so reading its embedded metadata
# here is internally consistent with the label check right above it.
if echo "$STORY_LABELS" | grep "delivery:running" >/dev/null; then
  _DELIVERY_RUNNING_SINCE=$(echo "$STORY" | jq -r '.metadata["delivery.running_since"] // empty' 2>/dev/null || echo "")
  _DELIVERY_RUNNING_STALE=0
  if [ -n "$_DELIVERY_RUNNING_SINCE" ]; then
    _DRS_EPOCH=$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$_DELIVERY_RUNNING_SINCE" +%s 2>/dev/null \
      || date -u -d "$_DELIVERY_RUNNING_SINCE" +%s 2>/dev/null || echo "")
    if [ -n "$_DRS_EPOCH" ]; then
      _DRS_AGE=$(( $(date -u +%s) - _DRS_EPOCH ))
      [ "$_DRS_AGE" -ge "${DELIVERY_RUNNING_STALE_CEILING_S:-1800}" ] && _DELIVERY_RUNNING_STALE=1
    fi
  fi
  if [ "$_DELIVERY_RUNNING_STALE" = "1" ]; then
    warn "Story $STORY_ID has delivery:running since $_DELIVERY_RUNNING_SINCE (>= ${DELIVERY_RUNNING_STALE_CEILING_S:-1800}s ago) -- treating as abandoned (ga-015qqe), renewing the lock and re-processing this sweep instead of skipping."
    if [ "$DRY_RUN" != "1" ]; then
      bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery reconciler (ga-015qqe): delivery:running was set at $_DELIVERY_RUNNING_SINCE and never cleared -- the run that set it most likely crashed or was killed before finishing (no staleness check existed before this fix; wa-r4ehy.2 hit exactly this for ~3.5h). Renewing the lock with a fresh timestamp so this sweep retries cleanly." 2>/dev/null || true
      # ga-015qqe gate-fix (attempt 2): renew delivery.running_since IN PLACE
      # instead of removing the label here and relying on the CLAIM block
      # below to re-set it later. Between here and CLAIM (lines ~1549+) sit
      # two more checks that can `continue` this same iteration --
      # delivery:no-deploy-cmd-exhausted right below, and the OPEN_SIBLINGS
      # hold further down, which this file's own comments confirm is a real,
      # anticipated case for a cross-rig/resubmitted story (i.e. it CAN be
      # true for a story whose delivery is genuinely still mid-flight, not
      # actually abandoned -- the staleness heuristic above is a guess, not
      # proof of death). A bare `label remove` here, followed by either of
      # those `continue`s, left the story with NO lock at all until some
      # later, unrelated sweep happened to re-claim it -- opening a window
      # for a second, genuinely concurrent delivery run against a first one
      # that was merely slow. The label is already present (this whole branch
      # only runs when the CHECK above matched it) -- only the timestamp
      # needs to move, so the lock is never actually absent, whatever this
      # iteration does next. Gate-caught (gate_run=ga-epuc97): reviewer 1
      # traced the exact fall-through-into-OPEN_SIBLINGS window this closes.
      bd -C "$STORY_STORE" update "$STORY_ID" --set-metadata "delivery.running_since=$(date -u +%Y-%m-%dT%H:%M:%SZ)" -q 2>/dev/null || true
    fi
    # Deliberately NOT `continue` -- fall through so THIS iteration re-processes
    # the story fresh instead of waiting a full extra sweep interval. The lock
    # itself was just renewed above (not removed), so any later `continue`
    # this same iteration takes (no-deploy-cmd-exhausted, OPEN_SIBLINGS)
    # leaves a freshly-timestamped lock behind -- identical in shape to what
    # the CLAIM block itself persists -- instead of no lock at all.
  else
    log "Story $STORY_ID already has delivery:running — skipping (already in flight)."
    continue
  fi
fi

# ga-aqqj0: skip if the no-deploy-cmd retry cap already escalated this story
# (Step 3 below). A human has been notified via bead comment + Mayor mail;
# do not keep re-halting/re-commenting every ~5min sweep while waiting for
# that human to fix the rig value or the runbook (that unbounded-comment loop
# — 18 identical halts in 1h on ga-dv2gk — is exactly what the retry cap
# exists to stop). Removing the label lets the sweep retry automatically.
if echo "$STORY_LABELS" | grep "delivery:no-deploy-cmd-exhausted" >/dev/null; then
  log "Story $STORY_ID already escalated (delivery:no-deploy-cmd-exhausted, ga-aqqj0) — no deploy_cmd halt already reported to a human. Skipping."
  continue
fi

# ga-0m6tgc: cross-rig/multi-marker awareness. quality-gate-dispatcher.sh
# adds gate:passed to the shared source bead unconditionally, per-marker,
# with no check for a SIBLING marker still pending on the SAME story. A
# cross-rig or resubmitted story can carry more than one gate marker citing
# it (source-bead:$STORY_ID); the FIRST to reach PASS+merge makes this bead
# selectable by Step 1 above even while a second marker, submitted
# separately, is still open/under review elsewhere. Deploying and marking
# story:done on that first marker alone would silently ship only part of
# the story's acceptance criteria while the rest sits unmerged, with
# nothing left watching the still-open marker once this bead reaches
# story:done (it stops matching Step 1's own selector).
#
# gate_bead_sibling_status_lines (quality-gate-guard.sh, sourced above —
# ga-0m6tgc moved it there from quality-gate-dispatcher.sh specifically so
# this file could reach it) returns one "<branch><TAB><status><TAB><rig>"
# line per NON-CLOSED marker/gate-run citing source-bead:$STORY_ID, always
# queried against GC_CITY (source-bead: labels are always written to the HQ
# city regardless of which store the story bead itself lives in — see that
# function's own header). This branch's OWN marker is already closed by the
# time gate:passed lands on the bead (the PASS path in quality-gate-
# dispatcher.sh closes the marker before setting the label, same
# invocation), so in the ordinary single-marker story — the overwhelming
# majority — this is always empty and nothing here changes behavior. A
# non-empty result means a genuinely different, still-open submission
# exists for this same story.
#
# ga-0m6tgc gate-fix (attempt 2): deliberately NOT `2>/dev/null` here. The
# function's own header documents writing its ALERT lines straight to
# stderr specifically so they survive being captured by `$(...)` and reach
# whatever this caller's stderr is directed to — which for this script is
# LOG (the `exec >> "$LOG" 2>&1` above), the same convention every OTHER
# caller of this function/its siblings already relies on (quality-gate-
# dispatcher.sh's gate_bead_active_sibling_branch/gate_bead_terminal_failed_
# sibling_branch call sites carry no local stderr redirect either). A local
# `2>/dev/null` here silently discarded the bd-query-failure ALERT this same
# fix adds — the one call site in the codebase that would have hidden it.
OPEN_SIBLINGS=$(gate_bead_sibling_status_lines "$GC_CITY" "$STORY_ID" || echo "")
if [ -n "$OPEN_SIBLINGS" ]; then
  log "Story $STORY_ID has an OPEN sibling gate marker — holding (ga-0m6tgc), not deploying:"
  printf '%s\n' "$OPEN_SIBLINGS" | while IFS="$(printf '\t')" read -r _sib_branch _sib_status _sib_rig; do
    [ -n "$_sib_branch" ] && log "  sibling: branch=$_sib_branch status=$_sib_status rig=${_sib_rig:-?}"
  done
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:blocked-sibling" -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "$(printf 'Delivery HELD (ga-0m6tgc): gate:passed is set, but at least one OTHER gate marker/run citing this story via source-bead: is still open (not yet terminal):\n\n%s\n\nA cross-rig or resubmitted story can have more than one marker; deploying/marking story:done on the first one to pass would silently ship only part of the scope while the rest is still in review. Re-checked every delivery sweep — this proceeds automatically once every marker reaches a terminal state.' "$OPEN_SIBLINGS")" 2>/dev/null || true
  fi
  # Non-terminal, retried every sweep — same posture as the wa-uthi holds
  # elsewhere in this file (no push, no story:done, just wait and re-check).
  continue
fi
# No open siblings (the common single-marker case, or every marker for this
# story has now reached a terminal state) — clear a stale hold label from a
# prior sweep, if any, before proceeding.
if [ "$DRY_RUN" != "1" ]; then
  bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:blocked-sibling" -q 2>/dev/null || true
fi

# Mark as running (claim)
if [ "$DRY_RUN" != "1" ]; then
  bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:running" -q 2>/dev/null || {
    warn "Could not add delivery:running to $STORY_ID (race condition?). Skipping."
    continue
  }
  # ga-015qqe: persist WHEN this claim was made so a later sweep (possibly a
  # different process, if this one dies) can tell a fresh claim apart from an
  # abandoned one -- see the staleness check above this loop's top. Best-effort
  # (|| true): if this write fails, the check above simply never finds a
  # timestamp for this story and fails closed (never treats it as stale),
  # same as any other missing-metadata case.
  bd -C "$STORY_STORE" update "$STORY_ID" --set-metadata "delivery.running_since=$(date -u +%Y-%m-%dT%H:%M:%SZ)" -q 2>/dev/null || true
fi

DELIVERY_START=$(date +%s)

# ── Step 2: Determine rig from story metadata / labels ───────────────────────
# Priority order:
#   1. label  rig:<name>  on the bead
#   2. metadata field  story.rig
#   3. Parse the gate comment ("merged to <rig>/main") — set by dispatcher
RIG=""
if echo "$STORY_LABELS" | grep -oE "rig:[a-z_]+" | head -1 | grep "rig:" >/dev/null; then
  RIG=$(echo "$STORY_LABELS" | grep -oE "rig:[a-z_]+" | head -1 | sed 's/rig://')
fi

if [ -z "$RIG" ]; then
  RIG=$(echo "$STORY" | jq -r '.metadata // {} | .["story.rig"] // ""' 2>/dev/null || echo "")
fi

if [ -z "$RIG" ]; then
  # Parse the gate dispatcher comment: "merged to property_scrapers/main (sha=...)"
  #
  # ga-fic5d (Mayor, 2026-08-07): SEGUNDO sítio com o mesmo defeito do bloco de
  # merge-verification (~linha 929) — achado varrendo o IDIOMA, não pelo sintoma.
  # `bd comments` quebra o texto em ~80 colunas, a quebra cai entre "merged to" e
  # "<rig>/main", o grep não acha, RIG fica vazio e a entrega falha ANTES de
  # chegar à verificação de merge. Ler por --json, que não formata.
  #
  # Fallback pro formatado se o JSON render vazio: o pior caso volta a ser o bug
  # conhecido, nunca um RIG silenciosamente vazio por um caminho novo.
  _SD_COMMENTS=$(bd -C "$STORY_STORE" show "$STORY_ID" --json --include-comments 2>/dev/null \
    | jq -r '(if type=="array" then .[0] else . end).comments[]?.text // empty' 2>/dev/null || echo "")
  [ -z "$_SD_COMMENTS" ] && _SD_COMMENTS=$(bd -C "$STORY_STORE" comments "$STORY_ID" 2>/dev/null || echo "")
  # ga-aqqj0: delegate to derive_rig_from_comments (which delegates to
  # extract_gate_merge_info, defined above) instead of a second, looser,
  # ad hoc regex. That old regex — "merged to [a-z_]+/main" with `head -1`
  # over ALL comment text, no "(sha=...)" anchor — matched incidental HUMAN
  # PROSE quoting a gate comment (e.g. "...citando 'code merged to
  # origin/main...'") and let that earlier, incidental match shadow a later,
  # real, well-formed dispatcher comment. "origin" (a git REMOTE name, never
  # a rig) then sailed through as RIG and no runbook entry for it will ever
  # exist — see ga-dv2gk: 18 identical "no deploy_cmd for rig 'origin'" halts
  # in 1h on a story whose real fix was already merged to gascity's main.
  if RIG=$(derive_rig_from_comments "$_SD_COMMENTS"); then
    log "Rig derived from gate comment: $RIG"
  else
    RIG=""
  fi
fi

if [ -z "$RIG" ]; then
  err "Cannot determine rig for story $STORY_ID. Add label rig:<name> or metadata story.rig to the bead."
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed" -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery FAILED: cannot determine rig. Add label rig:<name> or metadata field story.rig to this bead." 2>/dev/null || true
  fi
  # wa-uthi: non-terminal (delivery:failed is re-picked every cycle until fixed —
  # retries indefinitely, not a definitive rejection) — no push. Logged + bead comment only.
  warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID rig unknown — add rig:<name> label."
  continue
fi

log "Rig: $RIG"

# ── Step 3: Load runbook for this rig ─────────────────────────────────────────
DEPLOY_CMD=$(get_runbook_field "$RIG" "deploy_cmd" 2>/dev/null || echo "")
RUNTIME_DIR=$(get_runbook_field "$RIG" "runtime_dir" 2>/dev/null || echo "")
PROD_TEST_SCRIPT=$(get_runbook_field "$RIG" "prod_test_script" 2>/dev/null || echo "")

if [ -z "$DEPLOY_CMD" ]; then
  err "No deploy_cmd for rig '$RIG' in runbook. Story delivery blocked."
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed" -q 2>/dev/null || true
    # ga-aqqj0: cap consecutive halts for this story instead of commenting
    # forever — same shape, same file, same mail convention as the
    # ga-s1qb2 delivery:close-retry(-exhausted) circuit breaker the task
    # reconciler already uses above for its own "reconciler stuck, needs a
    # human" case. Before this, a rig value that can never have a runbook
    # entry (e.g. 'origin', a git remote name wrongly resolved as a rig)
    # HALTED every sweep forever: 18 identical comments in 1h on ga-dv2gk.
    RIG_HALT_RETRY=$(echo "$STORY" | jq -r '
      (.labels // []) | map(select(startswith("delivery:no-deploy-cmd-retry:"))) | .[0] // ""
      | if . == "" then "0" else ltrimstr("delivery:no-deploy-cmd-retry:") end
    ' 2>/dev/null || echo "0")
    case "$RIG_HALT_RETRY" in ''|*[!0-9]*) RIG_HALT_RETRY=0 ;; esac
    RIG_HALT_RETRY_NEXT=$((RIG_HALT_RETRY + 1))
    [ "$RIG_HALT_RETRY" -gt 0 ] && bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:no-deploy-cmd-retry:$RIG_HALT_RETRY" -q 2>/dev/null || true
    if [ "$RIG_HALT_RETRY_NEXT" -ge "$DELIVERY_NO_DEPLOY_CMD_MAX_RETRIES" ]; then
      bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:no-deploy-cmd-exhausted" -q 2>/dev/null || true
      bd -C "$STORY_STORE" label add "$STORY_ID" "gate:needs-human" -q 2>/dev/null || true
      bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED $RIG_HALT_RETRY_NEXT/$DELIVERY_NO_DEPLOY_CMD_MAX_RETRIES times: no deploy_cmd for rig '$RIG' in runbook (ga-aqqj0 retry cap) — NOT retrying further to avoid an unbounded loop of identical comments. Either '$RIG' is not a real rig (check Step 2's rig resolution: label rig:<name>, metadata story.rig, or the gate's own merge comment) or delivery-runbooks.toml genuinely needs a deploy_cmd entry for it. A human must fix the rig value or the runbook, then remove label delivery:no-deploy-cmd-exhausted to let this retry automatically." 2>/dev/null || true
      gc --city "$GC_CITY" mail send mayor \
        -s "Delivery: no deploy_cmd for rig '$RIG' exhausted retries ($STORY_ID)" \
        -m "$(printf 'Story %s halted %s times with "no deploy_cmd for rig %s" (ga-aqqj0 retry cap) — this cannot converge on its own.\n\nStore: %s\n\nCheck whether %s is a real rig with a runbook entry in delivery-runbooks.toml, or a rig-resolution bug (Step 2 of story-delivery.sh, derive_rig_from_comments). This story will no longer be auto-retried — fix the rig value or the runbook, then remove label delivery:no-deploy-cmd-exhausted to let delivery try again automatically.' \
          "$STORY_ID" "$RIG_HALT_RETRY_NEXT" "$RIG" "$STORY_STORE" "$RIG")" \
        2>/dev/null || warn "Could not mail Mayor no-deploy-cmd-exhausted escalation for $STORY_ID (ga-aqqj0)"
    else
      bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:no-deploy-cmd-retry:$RIG_HALT_RETRY_NEXT" -q 2>/dev/null || true
      bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED: no deploy_cmd for rig '$RIG'. Codify the deploy runbook before retrying. (attempt $RIG_HALT_RETRY_NEXT/$DELIVERY_NO_DEPLOY_CMD_MAX_RETRIES before this escalates and stops auto-retrying — ga-aqqj0)" 2>/dev/null || true
    fi
  fi
  # wa-uthi: non-terminal (config gap, retries every cycle once codified) — no push. Logged + bead comment only.
  warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID — no deploy_cmd for rig $RIG."
  continue
fi

# Bug 2 fix (ga-dqp): warn-only when the rig has NO prod-test harness at all.
# RATIONALE: some rigs (e.g. whatsapp_automation) have no prod_test_script yet.
# Halting delivery for every WA story blocks the pipeline indefinitely.
# INTERIM POLICY: if prod_test_script is empty/missing → deliver + warn (story:done
# with delivery:untested label). If the rig HAS a harness but the file is absent
# or the story-specific test is missing, HALT as before (author must fix).
# DESTINY: add a real prod-test harness per rig (tracked as follow-up).
NO_HARNESS=0
if [ -z "$PROD_TEST_SCRIPT" ]; then
  warn "No prod_test_script configured for rig '$RIG' — rig has no test harness. Proceeding with delivery:untested (interim policy)."
  NO_HARNESS=1
fi

# wa-l5z9 + ga-857v FIX 2: a MISSING story-specific prod test is NON-BLOCKING.
# RATIONALE (flow-never-stops): the pipeline must never stall just because nobody
# wrote a story-specific test. wa-l5z9 first removed the HALT/per-cycle NTFY for
# this case by SKIPPING the prod test → delivery:untested.
# ga-857v FIX 2 finishes the job wa-l5z9's comments deferred to it ("coverage
# tracked by ga-857v"): instead of skipping, if the rig HAS a harness we now RUN
# the rig's BASELINE harness (run.sh invoked WITHOUT STORY_ID, so no rig's run.sh
# can hard-fail on the absent story test) → a passing baseline yields
# delivery:tested. The flow still never HALTs on a *missing* test; it only fails
# if the baseline detects genuinely broken prod (which SHOULD halt). The sole
# remaining delivery:untested case is NO_HARNESS=1 (rig has no harness at all).
STORY_TEST_MISSING=0

if [ "$NO_HARNESS" = "0" ] && [ ! -f "$PROD_TEST_SCRIPT" ]; then
  err "prod_test_script '$PROD_TEST_SCRIPT' not found on disk."
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed" -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED: prod_test_script '$PROD_TEST_SCRIPT' not found. File must exist." 2>/dev/null || true
  fi
  # wa-uthi: non-terminal (runbook misconfig — points to a non-existent harness
  # file; retries every cycle until fixed) — no push. Logged + bead comment only.
  warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID — prod_test_script '$PROD_TEST_SCRIPT' not found on disk."
  continue
fi

# Check for story-specific test existence (only if the rig HAS a harness).
# wa-l5z9: an ABSENT story-specific test is NON-BLOCKING (warn-only) — set
# STORY_TEST_MISSING=1 and continue. Delivery proceeds and ends at story:done
# with delivery:untested (same warn-only path as the no-harness case). No HALT,
# no per-cycle NTFY.
SCRIPT_DIR=""
STORY_TEST_FILE=""
if [ "$NO_HARNESS" = "0" ]; then
  SCRIPT_DIR="$(cd "$(dirname "$PROD_TEST_SCRIPT")" && pwd)"
  STORY_TEST_FILE="$SCRIPT_DIR/story-${STORY_ID}.sh"
  if [ ! -f "$STORY_TEST_FILE" ]; then
    warn "No story-specific prod test: $STORY_TEST_FILE — proceeding with delivery:untested (wa-l5z9 warn-only policy). Flow never stops; coverage tracked by ga-857v/ga-iwv0."
    STORY_TEST_MISSING=1
  fi
fi

log "Runbook loaded: deploy_cmd='$DEPLOY_CMD' runtime='$RUNTIME_DIR' test='$PROD_TEST_SCRIPT'"

# ── Step 3.5: Reconcile untracked-vs-tracked before deploy (ga-857v FIX 1) ────
# Prevents the ff-pull abort when the runtime holds an untracked copy of a file
# the incoming merge adds as tracked. Identical duplicates are backed up +
# removed; a genuine divergence halts + escalates (never clobbered).
#
# SCOPE: only run when the deploy will execute a FATAL fast-forward-only
# merge (the bug's domain — property_scrapers, whatsapp_automation). Rigs
# whose deploy swallows pull failures (e.g. gascity: "... 2>/dev/null ||
# true") or that don't pull at all are NOT subject to the untracked-overwrite
# abort, so the reconcile must NOT run for them — otherwise a pre-existing,
# harmless untracked file in that runtime (e.g. the town root's .gitignore)
# would wrongly halt delivery.
#
# ga-nh1muq: matches `pull --ff-only` (property_scrapers), the explicit
# `merge --ff-only` a deploy_cmd takes after switching off the racy
# FETCH_HEAD-reading `pull` form (lexbh's pre-existing "fetch && merge
# --ff-only" entry — that rig was silently missing this same reconcile
# before this fix, since its deploy_cmd never matched the old pull-only
# pattern either), AND a deploy_cmd that calls out to
# scripts/git-deploy-pull.sh (whatsapp_automation, after this same bead's
# fix). That last one is NOT textually a "pull"/"merge" invocation at all —
# it's an opaque call to a wrapper script that performs the fatal ff-merge
# INTERNALLY, invisible to a string match on $DEPLOY_CMD — so it needs its
# own explicit alternative rather than being caught by the other two
# patterns (caught by story-delivery.selftest.sh section 12, which failed
# on exactly this gap during development). All three shapes abort
# identically on an untracked-file collision — same git merge/checkout
# machinery underneath — so all three need the same protection.
# SELFTEST-EXTRACT run-reconcile-classify: BEGIN
# (kept extractable+runnable standalone by story-delivery.selftest.sh's
# "run-reconcile-classify" section — mirrors the technique
# scripts/git-lock-hygiene.sh uses for the same reason: this classifies pure
# string shape with no I/O, so a snippet harness can drive it directly
# against every known deploy_cmd shape without sourcing/running the whole
# 2900+ line script.)
RUN_RECONCILE=0
case "$DEPLOY_CMD" in
  *"pull --ff-only"*|*"merge --ff-only"*|*"git-deploy-pull.sh"*)
    case "$DEPLOY_CMD" in
      *"|| true"*) RUN_RECONCILE=0 ;;  # failure swallowed → not fatal
      *)           RUN_RECONCILE=1 ;;
    esac
    ;;
esac
# SELFTEST-EXTRACT run-reconcile-classify: END

if [ "$RUN_RECONCILE" != "1" ]; then
  log "Pre-deploy reconcile skipped — deploy_cmd for rig '$RIG' does not run a fatal ff-pull."
elif reconcile_untracked_for_ffpull "$RUNTIME_DIR"; then
  if [ "$RECONCILE_COUNT" -gt 0 ]; then
    log "Pre-deploy reconcile: backed up + removed $RECONCILE_COUNT identical untracked duplicate(s) so the ff-pull can land the tracked version(s)."
  fi
else
  # Return 2 → genuine divergence between an untracked prod file and the merge.
  err "Pre-deploy reconcile ABORT: untracked working-tree file(s) DIFFER from the incoming tracked version:$RECONCILE_DIFF_LIST"
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed"  -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED (ga-857v FIX 1): the production working tree at $RUNTIME_DIR holds untracked file(s) that the incoming merge adds as tracked, and they GENUINELY DIFFER from the merged version:$RECONCILE_DIFF_LIST
These were NOT removed — uncommitted prod work is never destroyed. Resolve manually: diff each untracked file against origin's version, preserve any real local changes, then re-run delivery." 2>/dev/null || true
    # Escalate to author + Mayor via nudge (durable record is the bead comment + label).
    AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
    if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
      gc --city "$GC_CITY" session nudge "$AUTHOR" \
        "DELIVERY HALTED for story $STORY_ID: untracked prod file(s) differ from the incoming merge:$RECONCILE_DIFF_LIST. NOT clobbered — resolve manually, then re-run delivery." \
        --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
    fi
    gc --city "$GC_CITY" session nudge mayor \
      "DELIVERY HALTED ($STORY_ID, rig $RIG): untracked working-tree file(s) at $RUNTIME_DIR differ from the incoming merged version:$RECONCILE_DIFF_LIST. Not removed (no data loss). Manual resolution needed before re-running delivery." \
      2>/dev/null || true
  fi
  # wa-uthi: non-terminal (delivery:failed is re-picked every cycle until the
  # divergence is resolved — retries, not a definitive rejection) — SUPPRESS the
  # Athos push. Author + Mayor are nudged above; the bead comment is the record.
  warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID reconcile conflict — untracked prod file differs from merge:$RECONCILE_DIFF_LIST."
  continue
fi

# ── Step 3.6: Pre-deploy merge verification (ga-mmdm2) ────────────────────────
# THE BUG: gate:passed is a label, not proof the story's commit reached the
# rig's remote main. Deploy (Step 4 below) used to trust the label alone and
# pull whatever origin/main currently is — proven broken live on ga-sb11i.2:
# gate:passed AND gate-sha-failed on the SAME sha, the commit existing only on
# its feature branch. Deploying would have pulled main AS-IS (no fix), the
# baseline prod test would still pass (main is healthy, just missing the
# feature), and the story would be marked done while the work sat only on its
# source branch — 511 reviewed lines silently lost.
#
# Verify by content before deploying:
#   1. Extract the sha the gate itself reported merging, from the gate's OWN
#      comment ("merged to <rig>/<branch> (sha=<sha>)") — never from
#      gate-sha-failed, which records what FAILED, not what merged.
#   2. Confirm that sha is an ancestor of the rig's own origin/<branch>
#      (fetched fresh, bounded, from RUNTIME_DIR — the same tree Step 4 is
#      about to deploy). No merge comment, or an unresolvable sha/ref, is
#      UNVERIFIED — blocked the SAME as a confirmed non-ancestor. Delivery is
#      never defaulted to "proceed" just because verification was impossible.
#
# MERGE_VERDICT starts (and stays, on any early branch) at "unresolvable" —
# only the explicit success path below sets it to "verified". Fail-closed by
# construction, not by remembering to add a check on every exit.
MERGE_VERDICT="unresolvable"
MERGE_SHA=""
MERGE_PRE_MAIN=""
MERGE_REF=""
MERGE_FAIL_MSG=""
if [ -z "$RUNTIME_DIR" ] || ! git -C "$RUNTIME_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  MERGE_FAIL_MSG="RUNTIME_DIR ('$RUNTIME_DIR') for rig $RIG is unset or not a git work tree — cannot verify the story's commit reached $RIG's main."
else
  # ga-fic5d (Mayor, 2026-08-07): LER POR --json, NUNCA por `bd comments`.
  #
  # `bd comments` formata para leitura humana e QUEBRA a linha em ~80 colunas. O
  # comentário de merge do gate é longo, e a quebra caía no ponto fatal:
  #     "Quality gate PASSED. Branch crew/oracle/wa-8ok7u merged to"
  #     "whatsapp_automation/main (sha=fc40e581...)"
  # O regex de extract_gate_merge_info exige "merged to <rig>/<branch> (sha=…)"
  # TUDO NA MESMA LINHA — com a quebra ali, nunca casa. O guard então concluía
  # "nenhum comentário de merge existe" e travava a entrega de stories cujo merge
  # estava feito e verificável.
  #
  # Medido no mesmo bead, no mesmo instante:
  #     bd comments <id>  -> 43871 bytes, exit 0, ZERO linhas casam
  #     bd show --json    -> as MESMAS duas linhas casam
  # E story_merge_verdict, com o sha extraído do JSON, devolve 'verified'. Todo o
  # resto do guard já estava correto; só a leitura era cega.
  #
  # ⚠️ "não existe comentário de merge" e "existe, mas li por um canal que o
  # mutila" produziam a MESMA mensagem. E o custo era permanente: delivery:failed
  # não auto-retenta, então cada story afetado travava até intervenção manual.
  #
  # NÃO troque por `tr -d '\n'` sobre a saída formatada: isso junta comentários
  # DIFERENTES e pode fabricar um "merged to" que ninguém escreveu — pior que o
  # bug original. O canal tem que ser o que não formata.
  STORY_COMMENTS_TEXT=$(bd -C "$STORY_STORE" show "$STORY_ID" --json --include-comments 2>/dev/null \
    | jq -r '(if type=="array" then .[0] else . end).comments[]?.text // empty' 2>/dev/null || echo "")
  # Fail-open explícito: se o caminho JSON não render nada (bd sem
  # --include-comments, jq ausente, Dolt fora), cai no formatado. O pior caso
  # volta a ser o bug conhecido — nunca uma regressão silenciosa para vazio.
  if [ -z "$STORY_COMMENTS_TEXT" ]; then
    STORY_COMMENTS_TEXT=$(bd -C "$STORY_STORE" comments "$STORY_ID" 2>/dev/null || echo "")
  fi
  if MERGE_INFO=$(extract_gate_merge_info "$STORY_COMMENTS_TEXT"); then
    MERGE_RIG_BRANCH="${MERGE_INFO%%$'\t'*}"
    MERGE_SHA="${MERGE_INFO#*$'\t'}"
    MERGE_BRANCH="${MERGE_RIG_BRANCH#*/}"
    MERGE_REF="origin/$MERGE_BRANCH"
    # ga-6zkhci fix-attempt-3: independent extraction over the same raw text
    # (see extract_gate_merge_pre_main's own header for why this is a
    # separate function rather than a 3rd field here). rc1/empty (older-
    # format comment, or the dispatcher's own MAIN_HEAD_SHA capture was
    # empty) leaves MERGE_PRE_MAIN at its "" default from above — Step 5b
    # below treats that as UNKNOWN, never as license to guess a substitute.
    MERGE_PRE_MAIN="$(extract_gate_merge_pre_main "$STORY_COMMENTS_TEXT" || true)"
    timeout 30 git -C "$RUNTIME_DIR" fetch origin "$MERGE_BRANCH" --quiet 2>/dev/null \
      || warn "Merge-verify: 'git fetch origin $MERGE_BRANCH' failed/timed out for $RIG — verifying against last-known $MERGE_REF."
    MERGE_GITDIR_PAIR=$(rig_gitdir "$RUNTIME_DIR")
    MERGE_GDIR="${MERGE_GITDIR_PAIR%$'\t'*}"
    MERGE_CONTAINER="${MERGE_GITDIR_PAIR#*$'\t'}"
    # ga-mmdm2 gate-fix-attempt-2: story_merge_verdict returns rc1 on both
    # "not-ancestor" and "unresolvable" (only "verified" is rc0) — a bare
    # assignment here triggers this file's own `set -euo pipefail` (errexit)
    # and aborts the WHOLE script before the halt-and-escalate block below
    # ever runs, since this loop is fed via process substitution (not a
    # subshell) and errexit isn't scoped to one iteration. Guard it, matching
    # the extract_gate_merge_info call two lines above.
    if ! MERGE_VERDICT=$(story_merge_verdict "$MERGE_GDIR" "$MERGE_CONTAINER" "$MERGE_REF" "$MERGE_SHA"); then
      : # non-"verified" outcome — $MERGE_VERDICT is still captured; handled below
    fi
    if [ "$MERGE_VERDICT" != "verified" ]; then
      MERGE_FAIL_MSG="sha $MERGE_SHA (from the gate's merge comment) is NOT an ancestor of $MERGE_REF in $RUNTIME_DIR (verdict=$MERGE_VERDICT) — the story's commit has not reached $RIG's main. gate:passed does not imply merged (ga-mmdm2)."
    fi
  else
    MERGE_FAIL_MSG="no gate merge comment with a sha was found on $STORY_ID — cannot verify the story's commit ever reached $RIG's main."
  fi
fi

if [ "$MERGE_VERDICT" != "verified" ]; then
  err "Pre-deploy merge verification HALT (ga-mmdm2): $MERGE_FAIL_MSG"
  if [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed"  -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED (ga-mmdm2 pre-deploy merge verification): $MERGE_FAIL_MSG story:done WITHHELD — deploying now would pull $RIG's main AS-IS (without this story's fix) and could still pass a baseline prod test, marking the story done while the work sits only on its source branch. NON-TERMINAL: re-picked next cycle once the branch is actually merged to $RIG's main via the gate (re-submit through gate re-anchor, not a manual merge)." 2>/dev/null || true
    AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
    if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
      gc --city "$GC_CITY" session nudge "$AUTHOR" \
        "DELIVERY HALTED for story $STORY_ID (ga-mmdm2): $MERGE_FAIL_MSG" \
        --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
    fi
    gc --city "$GC_CITY" session nudge mayor \
      "DELIVERY HALTED ($STORY_ID, rig $RIG, ga-mmdm2 merge verification): $MERGE_FAIL_MSG" \
      2>/dev/null || true
  fi
  # wa-uthi: non-terminal (delivery:failed re-picked every cycle once the story
  # is actually merged) — no push. Author + Mayor nudged above.
  warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID pre-deploy merge verification $MERGE_VERDICT."
  continue
fi
log "Pre-deploy merge verification OK: sha $MERGE_SHA is an ancestor of $MERGE_REF."

# ── Step 4: Deploy ─────────────────────────────────────────────────────────────
# Capture the deploy timestamp + pre-deploy HEAD so Step 5b (ga-iwv0) can tell
# which source files this deploy changed and prove the affected daemons restart
# AFTER the deploy. Both are best-effort: only meaningful when runtime_dir is a
# git work tree (the rigs whose deploy is a git-pull).
DEPLOY_EPOCH=$(date +%s)
PRE_DEPLOY_SHA=""
if [ -n "$RUNTIME_DIR" ] && git -C "$RUNTIME_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  PRE_DEPLOY_SHA=$(git -C "$RUNTIME_DIR" rev-parse HEAD 2>/dev/null || echo "")
fi

if [ "$DRY_RUN" = "1" ]; then
  log "DRY_RUN=1 — WOULD RUN: $DEPLOY_CMD"
else
  log "Deploying rig $RIG ..."
  DEPLOY_OUTPUT=$(eval "$DEPLOY_CMD" 2>&1) && DEPLOY_RC=$? || DEPLOY_RC=$?
  log "Deploy output: $DEPLOY_OUTPUT"
  # ga-tzqm79m: git-deploy-pull.sh exits 75 (EX_TEMPFAIL) when another deploy
  # holds the per-repo mutex (or a transient git lock outlasted its retry
  # budget) — a routine contention, not a failed deploy. Treating it like any
  # other nonzero rc parked the story as delivery:failed + "HALT" until a human
  # cleared the label by hand (2x on 19/12: ps-q66h.4.2, wa-4suozwb.2). Defer
  # instead: release delivery:running and let the next sweep try again, counting
  # consecutive deferrals in delivery:deploy-busy-retry:N so a lock that is
  # really stuck still ends in the loud failure below (cap, default 6 sweeps).
  # Only for deploy_cmds that call git-deploy-pull.sh: 75 means nothing for an
  # arbitrary command. vazio (sem label de contagem) → 0 deferrals so far;
  # label ilegível (valor não numérico) → conta como TETO atingido (cai no
  # caminho de falha ruidosa, nunca no mesmo estado de "vazio" — senão um label
  # corrompido adiaria para sempre); mais de um label → vale o maior; falha ao
  # gravar o contador → NÃO adia (cai no caminho de falha, o estado ruidoso).
  _DEPLOY_BUSY_N=0; _DEPLOY_BUSY_BAD=0
  _DEPLOY_BUSY_MAX="${DELIVERY_DEPLOY_BUSY_MAX_RETRIES:-6}"
  case "$_DEPLOY_BUSY_MAX" in ''|*[!0-9]*|0) _DEPLOY_BUSY_MAX=6 ;; esac
  for _dbl in $(printf '%s' "${STORY_LABELS:-}" | tr ',' ' '); do
    case "$_dbl" in
      delivery:deploy-busy-retry:*)
        _dbv="${_dbl#delivery:deploy-busy-retry:}"
        case "$_dbv" in
          ''|*[!0-9]*) _DEPLOY_BUSY_BAD=1 ;;
          *) [ "$_dbv" -gt "$_DEPLOY_BUSY_N" ] && _DEPLOY_BUSY_N="$_dbv" ;;
        esac
        ;;
    esac
  done
  [ "$_DEPLOY_BUSY_BAD" -eq 1 ] && [ "$_DEPLOY_BUSY_N" -lt "$_DEPLOY_BUSY_MAX" ] && _DEPLOY_BUSY_N="$_DEPLOY_BUSY_MAX"
  _DEPLOY_BUSY_NOTE=""
  if [ "$DEPLOY_RC" -eq 75 ]; then
    case "$DEPLOY_CMD" in
      *git-deploy-pull.sh*)
        if [ "$_DEPLOY_BUSY_N" -lt "$_DEPLOY_BUSY_MAX" ]; then
          _DEPLOY_BUSY_NEXT=$((_DEPLOY_BUSY_N + 1))
          # Record the new counter BEFORE releasing delivery:running: if the add
          # fails we do not defer at all (an unrecorded deferral could loop forever).
          if bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:deploy-busy-retry:$_DEPLOY_BUSY_NEXT" -q 2>/dev/null; then
            [ "$_DEPLOY_BUSY_N" -gt 0 ] && { bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:deploy-busy-retry:$_DEPLOY_BUSY_N" -q 2>/dev/null || true; }
            bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
            warn "Deploy deferred (rc=75, deploy lock busy) for story $STORY_ID — attempt $_DEPLOY_BUSY_NEXT/$_DEPLOY_BUSY_MAX, retrying next sweep (ga-tzqm79m): $DEPLOY_OUTPUT"
            # One comment on the first deferral only: later ones would repeat it every sweep.
            [ "$_DEPLOY_BUSY_NEXT" -eq 1 ] && bd -C "$STORY_STORE" comment "$STORY_ID" "Deploy deferred (ga-tzqm79m): the deploy lock for rig $RIG is held by another deploy in flight (git-deploy-pull.sh rc=75). Not a failure — delivery retries on the next sweep, up to $_DEPLOY_BUSY_MAX times in a row before it is reported as failed." 2>/dev/null || true
            continue
          fi
          warn "Could not record delivery:deploy-busy-retry:$_DEPLOY_BUSY_NEXT on $STORY_ID — not deferring; reporting the deploy as failed instead (ga-tzqm79m)."
        else
          _DEPLOY_BUSY_NOTE=" The deploy lock stayed busy for $_DEPLOY_BUSY_N consecutive sweeps (cap $_DEPLOY_BUSY_MAX, ga-tzqm79m) — it looks stuck, not just contended: check the per-repo mutex holder (scripts/git-lock-hygiene.sh) before retrying."
        fi
        ;;
    esac
  fi
  if [ "$DEPLOY_RC" -ne 0 ]; then
    err "Deploy failed (rc=$DEPLOY_RC): $DEPLOY_OUTPUT"
    # A real failure ends the busy streak: clear the counter so a human retry starts at 0.
    [ "$_DEPLOY_BUSY_N" -gt 0 ] && { bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:deploy-busy-retry:$_DEPLOY_BUSY_N" -q 2>/dev/null || true; }
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
    bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed" -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery FAILED at deploy step. Command: $DEPLOY_CMD. Output: $DEPLOY_OUTPUT. HALT — investigate before retrying.$_DEPLOY_BUSY_NOTE" 2>/dev/null || true
    # wa-uthi: non-terminal (delivery:failed is re-picked next cycle — retries, no
    # retry-exhaustion counter) — no push. Logged + bead comment only.
    warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID deploy failed (rc=$DEPLOY_RC)."
    continue
  fi
  log "Deploy OK"
  # ga-tzqm79m: the deploy went through — drop the busy-lock streak counter, if any.
  if [ "$_DEPLOY_BUSY_N" -gt 0 ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:deploy-busy-retry:$_DEPLOY_BUSY_N" -q 2>/dev/null || true
  fi
fi

# Post-deploy HEAD (the SHA the runtime is now serving). With PRE_DEPLOY_SHA this
# brackets exactly what the deploy changed.
POST_DEPLOY_SHA=""
if [ -n "$RUNTIME_DIR" ] && git -C "$RUNTIME_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  POST_DEPLOY_SHA=$(git -C "$RUNTIME_DIR" rev-parse HEAD 2>/dev/null || echo "")
fi

# ── Step 4.5: Post-deploy town-root staleness gate (ga-rhtu) ──────────────────
# THE BUG: rigs whose deploy_cmd runs a BEST-EFFORT, swallowed ff-pull
# (`git -C <dir> pull --ff-only ... 2>/dev/null || true; <install>` — the
# gascity / in-place HQ-framework runtime) can silently keep running STALE code.
# If that runtime's branch carries LOCAL-AHEAD or DIVERGED commits, or its `main`
# tracks a stale upstream (a fork remote), the ff-pull CANNOT fast-forward to
# origin/main, the `|| true` eats the failure, and Step 4 logs "Deploy OK" on a
# tree that never received the just-merged fix. Delivery would then mark
# story:done while the live engines run outdated code (proven on ga-jb4l).
# FATAL-pull rigs are NOT affected — a failed `pull --ff-only` already halts
# Step 4 above — so this gate runs ONLY for the swallowed-pull class.
#
# Fail-closed verification: after deploy, the runtime HEAD must CONTAIN
# origin/<branch> (the canonical merge target the gate pushes to). If
# origin/<branch> is an ANCESTOR of HEAD (HEAD is current, or merely local-ahead
# — a documented, legitimate state for the in-place town root) delivery
# proceeds. If HEAD is BEHIND or DIVERGED (origin/<branch> is NOT an ancestor —
# the merged fix is missing), or freshness cannot be verified at all, delivery
# HALTS LOUDLY (delivery:failed, escalate author + Mayor, story:done WITHHELD)
# and is re-picked next cycle once the town-root reconciler brings the tree
# current. It does NOT reconcile the tree itself: THIS script runs in-place from
# that tree, so a self-mutating ff mid-run risks corrupting the running engine —
# advancing the tree is the reconciler's job, not delivery's.
STALENESS_GATE=0
case "$DEPLOY_CMD" in
  *"pull --ff-only"*)
    case "$DEPLOY_CMD" in
      *"|| true"*) STALENESS_GATE=1 ;;   # swallowed ff-pull → the vulnerable class
    esac
    ;;
esac
if [ "$DRY_RUN" = "1" ]; then
  log "DRY_RUN=1 — skipping post-deploy staleness gate."
  STALENESS_GATE=0
fi
if [ "$STALENESS_GATE" = "1" ] && [ -n "$RUNTIME_DIR" ] \
   && git -C "$RUNTIME_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  STALE_BRANCH=$(git -C "$RUNTIME_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
  case "$STALE_BRANCH" in ""|HEAD) STALE_BRANCH="main" ;; esac
  STALE_REF="origin/$STALE_BRANCH"
  # Best-effort, bounded refresh of the canonical ref. Never fatal on its own —
  # the deploy's own pull already fetched; this only guards a stale local ref.
  timeout 30 git -C "$RUNTIME_DIR" fetch origin "$STALE_BRANCH" --quiet 2>/dev/null \
    || warn "Staleness gate: 'git fetch origin $STALE_BRANCH' failed/timed out — comparing against last-known $STALE_REF."
  STALE_REMOTE_SHA=$(git -C "$RUNTIME_DIR" rev-parse "$STALE_REF" 2>/dev/null || echo "")
  STALE_HEAD_SHA=$(git -C "$RUNTIME_DIR" rev-parse HEAD 2>/dev/null || echo "")
  if [ -z "$STALE_REMOTE_SHA" ]; then
    STALE_VERDICT="UNVERIFIABLE"
  elif git -C "$RUNTIME_DIR" merge-base --is-ancestor "$STALE_REF" HEAD 2>/dev/null; then
    STALE_VERDICT="CURRENT"     # HEAD contains origin/<branch> (current or local-ahead) → fresh
  else
    STALE_VERDICT="STALE"       # behind or diverged → the merged fix is NOT live
  fi

  if [ "$STALE_VERDICT" = "CURRENT" ]; then
    log "Staleness gate OK: $RUNTIME_DIR HEAD ($STALE_HEAD_SHA) contains $STALE_REF ($STALE_REMOTE_SHA)."
  else
    STALE_COUNTS=$(git -C "$RUNTIME_DIR" rev-list --left-right --count "$STALE_REF...HEAD" 2>/dev/null || printf '?\t?')
    STALE_BEHIND=$(printf '%s' "$STALE_COUNTS" | awk '{print $1}')
    STALE_AHEAD=$(printf '%s' "$STALE_COUNTS" | awk '{print $2}')
    if [ "$STALE_VERDICT" = "UNVERIFIABLE" ]; then
      STALE_MSG="could not resolve $STALE_REF in $RUNTIME_DIR — freshness UNVERIFIABLE (failing closed to avoid a false story:done)"
    else
      STALE_MSG="live runtime $RUNTIME_DIR is STALE — HEAD ($STALE_HEAD_SHA) is behind=$STALE_BEHIND / ahead=$STALE_AHEAD vs $STALE_REF ($STALE_REMOTE_SHA); the merged fix did NOT reach the in-place engines"
    fi
    err "Staleness gate HALT (ga-rhtu): $STALE_MSG"
    if [ "$DRY_RUN" != "1" ]; then
      bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
      bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed"  -q 2>/dev/null || true
      bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED (ga-rhtu post-deploy staleness gate): $STALE_MSG. story:done WITHHELD — the live framework engines would otherwise be marked done while running outdated code. NON-TERMINAL: the town-root reconciler brings $RUNTIME_DIR current with $STALE_REF, after which delivery is re-picked automatically. If HEAD carries local-ahead commits on the in-place town root, move them to an isolated worktree (ref: 'Shipping framework stories via gate') so the tree stays fast-forwardable." 2>/dev/null || true
      AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
      if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
        gc --city "$GC_CITY" session nudge "$AUTHOR" \
          "DELIVERY HALTED for story $STORY_ID: $STALE_MSG. story:done withheld; re-picked once the town root is reconciled to $STALE_REF." \
          --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
      fi
      gc --city "$GC_CITY" session nudge mayor \
        "DELIVERY HALTED ($STORY_ID, rig $RIG): $STALE_MSG. story:done withheld (ga-rhtu staleness gate). Reconcile $RUNTIME_DIR to $STALE_REF; delivery retries next cycle." \
        2>/dev/null || true
    fi
    # Non-terminal (re-picked every cycle until the tree is reconciled — retries,
    # not a definitive rejection) → SUPPRESS the Athos push (wa-uthi convention).
    warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID — $STALE_MSG."
    continue
  fi
fi

# ── Step 5: Daemon restarts ────────────────────────────────────────────────────
DAEMON_LIST=$(get_runbook_field "$RIG" "daemon_restarts" 2>/dev/null || echo "")
if [ -n "$DAEMON_LIST" ]; then
  while IFS= read -r daemon; do
    [ -z "$daemon" ] && continue
    if [ "$DRY_RUN" = "1" ]; then
      log "DRY_RUN=1 — WOULD kickstart launchd: $daemon"
    else
      log "Kickstarting daemon: $daemon"
      launchctl kickstart -k "gui/$(id -u)/$daemon" 2>/dev/null \
        || launchctl kickstart "$daemon" 2>/dev/null \
        || warn "launchctl kickstart failed for $daemon (may already be running or label wrong)"
    fi
  done <<< "$DAEMON_LIST"
fi

# ── Step 5b: Daemon freshness refresh + verification (ga-iwv0) ────────────────
# THE BUG: the deploy above is a git-pull — it updates files on disk but does
# NOT restart long-lived launchd daemons. A daemon-side feature merged into an
# already-running process stays DORMANT until that process restarts for some
# other reason, while the story is marked story:done (ga-d81: ban-risk-dashboard
# served 5-day-old code; every new endpoint 404'd). This step closes the gap:
# it detects which RUNNING daemons the merged files affect, restarts the SAFE
# (read-only dashboard) ones, and VERIFIES each came up AFTER this deploy.
# SENSITIVE hot-path daemons (central_sender, webhook_receiver, slot_scheduler,
# conversation_monitor — from the rig's sensitive_daemons runbook field) are
# NEVER auto-bounced (in-flight messages/webhooks must drain first); they are
# flagged for a guarded restart. A dormant or unverifiable daemon HALTS delivery
# here, BEFORE story:done — making a dormant deploy impossible to mark done.
#
# Skipped for the framework/town-root rig: its own engine daemons (this very
# script, the gate dispatcher, the reconcilers) must not be self-restarted
# mid-run; they are handled by config-drift-watcher + the static daemon_restarts
# above. Also skipped when runtime_dir is unset.
REFRESH_HELPER="$GC_CITY/packs/town-deltas/assets/daemon-refresh.sh"
# ga-vmq1i: fresh on every story in the sweep loop (fail closed) — never let a
# PRIOR story's REFRESH_PROOF leak into one that takes a skip branch below.
REFRESH_PROOF="not_verified"
if [ -z "$RUNTIME_DIR" ] || [ "$RUNTIME_DIR" = "$GC_CITY" ]; then
  log "Daemon refresh skipped — framework/town-root or no runtime_dir (RUNTIME_DIR='$RUNTIME_DIR')."
elif [ ! -f "$REFRESH_HELPER" ]; then
  warn "daemon-refresh helper missing at $REFRESH_HELPER — skipping freshness verification (degraded; cannot prove daemons are live)."
else
  SENSITIVE_DAEMONS=$(get_runbook_field "$RIG" "sensitive_daemons" 2>/dev/null | tr '\n' ' ' || echo "")
  EXTRA_RUNTIME_ROOTS=$(get_runbook_field "$RIG" "extra_runtime_roots" 2>/dev/null | tr '\n' ' ' || echo "")
  # ga-gokm6: for a self-repo rig (runtime_dir == git_repo, e.g.
  # whatsapp_automation), something OTHER than this loop iteration — a crew
  # session's own post-merge fast-forward, or a sibling story's delivery
  # earlier in the same sweep — can advance RUNTIME_DIR's HEAD past this
  # story's merge commit before PRE_DEPLOY_SHA was captured above, so the
  # pull just ran is a true no-op ("Already up to date") and
  # PRE_DEPLOY_SHA==POST_DEPLOY_SHA. That is a real fact about THIS pull, but
  # it is NOT the same claim as "every live daemon has been checked against
  # everything that landed" — daemon-refresh.sh's Step 1 cannot tell the two
  # apart and short-circuits to VERDICT=SKIPPED/PROOF=not_applicable without
  # ever running discovery, silently skipping the exact protection this step
  # exists to provide. Confirmed live in story-delivery.log: wa-gqdtk
  # (2026-09-11T18:05:55Z) and wa-fuveb (2026-09-11T15:47:35Z) both logged
  # "no SHA delta (X .. X) — deploy changed nothing — skip" while
  # com.whatsapp.pipedrive-sync (not in this rig's sensitive_daemons list,
  # but caught by restart_policy.yaml's own "unlisted = manual" default, per
  # policy_says_sensitive() in daemon-refresh.sh) ran ~2h of pre-merge code
  # unflagged, requiring a manual restart. Feed the helper the delta since
  # the last sha it actually got a chance to examine (see
  # daemon_refresh_baseline_file() above and the marker write below) instead
  # of since this iteration's own possibly-already-caught-up pre-pull HEAD.
  # A missing/unreadable marker, or one that is not an ancestor of
  # POST_DEPLOY_SHA (first run for this rig, or a rebase/reset), falls back
  # to today's PRE_DEPLOY_SHA unchanged — pure no-op in both cases.
  # (Inlined rather than a helper function: this whole Step 5b block is
  # extracted verbatim and eval'd standalone by
  # tests/story-delivery-step5b.test.sh — a function defined elsewhere in
  # this file would not exist in that context.)
  DAEMON_REFRESH_PRE_SHA="$PRE_DEPLOY_SHA"
  DAEMON_REFRESH_BASELINE_DIR="$GC_CITY/.gc/runtime/daemon-refresh-baseline"
  mkdir -p "$DAEMON_REFRESH_BASELINE_DIR" 2>/dev/null || true
  DAEMON_REFRESH_BASELINE_FILE="$DAEMON_REFRESH_BASELINE_DIR/$RIG.sha"
  DAEMON_REFRESH_BASELINE_SHA="$(cat "$DAEMON_REFRESH_BASELINE_FILE" 2>/dev/null || echo "")"
  if [ -n "$DAEMON_REFRESH_BASELINE_SHA" ] \
     && git -C "$RUNTIME_DIR" cat-file -e "${DAEMON_REFRESH_BASELINE_SHA}^{commit}" 2>/dev/null \
     && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$DAEMON_REFRESH_BASELINE_SHA" "$POST_DEPLOY_SHA" 2>/dev/null; then
    DAEMON_REFRESH_PRE_SHA="$DAEMON_REFRESH_BASELINE_SHA"
  fi
  # ga-0fawwr: per-daemon baseline overrides — see daemon-refresh.sh's own
  # comment at its point of use (end of its Step 3) for the full rationale.
  # Read as free-form text and handed to the helper verbatim; the helper
  # alone validates each "<label> <sha>" line's ancestry before trusting it,
  # so a stale/foreign/corrupt line here can only ever be ignored there,
  # never misused — this read needs no validation of its own.
  DAEMON_REFRESH_PERDAEMON_FILE="$DAEMON_REFRESH_BASELINE_DIR/$RIG.perdaemon"
  DAEMON_BASELINE_OVERRIDES="$(cat "$DAEMON_REFRESH_PERDAEMON_FILE" 2>/dev/null || echo "")"
  # ga-3bdttu: DAEMON_REFRESH_PRE_SHA above can be far older than this story's
  # own pull — frozen at whatever it was when an earlier, still-unresolved
  # sensitive-daemon restart last blocked the marker from advancing (the
  # write-back below only fires on OK/SKIPPED). daemon-refresh.sh's CHANGED
  # set is computed over that WIDE range, which is correct for "is any daemon
  # stale", but a non-OK verdict from it does NOT mean THIS story's own merge
  # is the cause — a sweep delivers many stories, and the whole verdict used
  # to get pinned on whichever one happened to close the window (confirmed
  # live, story-delivery.log 2026-09-12: wa-u09s4 11:04 and wa-m6v3d 11:17,
  # each a single tests/*.py-only merge, both held with delivery:failed for a
  # demand-dashboard staleness neither introduced). Compute THIS story's own
  # contribution separately — its real PRE_DEPLOY_SHA..POST_DEPLOY_SHA, never
  # the widened DAEMON_REFRESH_PRE_SHA — and, only when that delta is itself
  # tests/**+docs/**+*.md-only, exempt the BLAME/HOLD decision below (never
  # the underlying restart requirement, which stays real and unresolved for
  # whichever earlier commit actually caused it — see the case statement).
  # Left unset (not "0") when PRE_DEPLOY_SHA==POST_DEPLOY_SHA: that is a true
  # this-iteration no-op (ga-gokm6's own scenario — a sibling story's
  # delivery already advanced HEAD past this story's own commit before
  # PRE_DEPLOY_SHA was captured), so this range cannot show this story's own
  # files at all and guessing here would be worse than the existing fallback.
  THIS_PULL_STRUCTURALLY_INERT=""
  # ga-9lug2k: reset alongside THIS_PULL_STRUCTURALLY_INERT, for the identical
  # leakage reason — MERGE_OWN_AFFECTED is only ever (re-)populated below, and
  # only on the Path-B (true no-op) branch. Without this reset, a story that
  # takes Path A (PRE!=POST) right after a sibling story that took Path B in
  # the SAME sweep would inherit the sibling's stale attribution: Path A sets
  # its own THIS_PULL_STRUCTURALLY_INERT (0 or 1) same as always, and the halt
  # builder below keys on THIS_PULL_STRUCTURALLY_INERT="0" plus a non-empty
  # MERGE_OWN_AFFECTED to decide whether to lead with it — a stale non-empty
  # value here would satisfy that check with the WRONG story's daemon list.
  MERGE_OWN_AFFECTED=""
  MERGE_OWN_VERDICT_LINE=""
  # ga-8i2nds: the raw per-story probe output is now read by the bead-scoped
  # halt detail further down, so it needs the same per-story reset as the two
  # variables above — otherwise a story that never runs the probe (unresolvable
  # MERGE_PRE_MAIN) would render the PREVIOUS story's probe output as its own.
  MERGE_OWN_OUT=""
  # ga-nuou9v: same leakage reason as MERGE_OWN_AFFECTED above — only set
  # when THIS_PULL_STRUCTURALLY_INERT is (re-)set to "1" below, on whichever
  # of Path A/Path B actually ran this iteration. Read (below) only where
  # THIS_PULL_STRUCTURALLY_INERT="1" is already known true, so a stale value
  # here could otherwise mislabel a DIFFERENT story's inert reason as this
  # one's.
  THIS_PULL_INERT_PREDICATE=""
  # ga-hm8i53s: what the per-story probe below actually did, reset per story for
  # the same leakage reason as the variables above. "not-run" = no probe this
  # story: MERGE_SHA or MERGE_PRE_MAIN did not resolve to a real ancestor pair
  # (the probe runs on Path A and Path B alike since ga-ndu4ic, so a story that
  # reaches the probe's `if` always gets one); otherwise ok | timeout | failed
  # | silent (refresh_probe_classify).
  # Only the three non-ok states mean "the probe did not answer" — the hold
  # text further down keys on them, so a stale value here would word a
  # different story's hold as an unavailable-attribution one.
  MERGE_OWN_PROBE_STATE="not-run"
  MERGE_OWN_PROBE_WHY=""
  MERGE_OWN_PROBE_RC=""
  MERGE_OWN_PROBE_SECS=""
  # ga-hm8i53s: budget for the two DRY_RUN=1 helper probes below (per-story
  # attribution and the bead-scoped freshness re-probe). It was a hard-coded
  # `timeout 180`. Measured over the whole story-delivery.log (29/10): all 35
  # unreadable per-story probes and all 6 unreadable re-probes took 180-187s —
  # the cap expiring, never a faster failure — while readable probes ran a
  # median of 131s (p90 163s, 24% of them above 150s). The wide call to the same
  # helper (heavier: real run, widest window, NO timeout, so its numbers are
  # uncensored) ran a median of 224s, p90 411s, p95 487s. 300s clears the
  # readable tail with room; two probes at 300s plus that p95 wide call is
  # ~1090s, inside the 1800s delivery:running ceiling (ga-015qqe) — but the
  # tail beyond 180s of the probe itself is unmeasured (every sample was cut at
  # the cap), which is why the log line now carries elapsed=: the next
  # measurement is uncensored and this default can be set from data, not from
  # this paragraph. A value that is not a positive integer falls back to
  # 300: `timeout 0` means NO limit and a non-number makes `timeout` itself fail
  # (rc 125, the probe never runs) — both worse than the default.
  # Unset or empty = not configured → 300, quietly. Set to anything else that is
  # not a positive integer → 300 AND a WARN naming the rejected value, so a typo
  # in the launchd plist does not quietly leave the operator believing a
  # different budget is in force.
  PROBE_TIMEOUT_S=300
  PROBE_BUDGET_REJECTED=0
  case "${DELIVERY_PROBE_TIMEOUT_S:-}" in
    '') ;;
    *[!0-9]*) PROBE_BUDGET_REJECTED=1 ;;
    *) _probe_budget=$((10#$DELIVERY_PROBE_TIMEOUT_S))
       if [ "$_probe_budget" -gt 0 ]; then PROBE_TIMEOUT_S="$_probe_budget"; else PROBE_BUDGET_REJECTED=1; fi ;;
  esac
  [ "$PROBE_BUDGET_REJECTED" = "0" ] \
    || warn "DELIVERY_PROBE_TIMEOUT_S='$DELIVERY_PROBE_TIMEOUT_S' is not a positive integer — using the default 300s per probe (0 would reach timeout(1) as 'no limit', a non-number as a usage error)"
  # refresh_probe_classify <verdict-line> <rc> <secs> — sets PROBE_STATE and
  # PROBE_WHY for one DRY_RUN=1 helper call. Four states, never two:
  #   timeout — rc 124. Decided FIRST, before looking at the output: a helper
  #             killed mid-print can leave VERDICT= without the AFFECTED= that
  #             follows it (emit() prints them eight lines apart), and a cut-off
  #             list must never read as "reaches nothing". The helper has no
  #             literal `exit 124` (grep), so 124 here is `timeout` firing.
  #   failed  — rc >= 128: the helper (or timeout itself) died to a signal that
  #             was NOT the budget — SIGKILL 137 (OOM, an operator), SIGTERM 143
  #             (launchd stopping the job). Decided BEFORE the output for the same
  #             reason as 124: a VERDICT= that got out before the kill is a
  #             partial answer, and the AFFECTED= behind it never arrived.
  #   ok      — a VERDICT= line. The exit code is NOT health: the real run exits
  #             1 on every non-OK verdict, the DRY_RUN=1 probes used here exit 0
  #             (daemon-refresh.sh `if [ "$DRY_RUN" = "1" ]; then exit 0`), so
  #             neither says anything about whether the answer is complete. Not
  #             covered: the helper dying by itself, with a small rc, between
  #             VERDICT= and the lines this file reads. No such path is known:
  #             emit() has no errexit and prints VERDICT=, AFFECTED=,
  #             AFFECTED_NOT_RUNNING= and GUARDED= with ${VAR:-} defaults, so only
  #             a signal (>= 128, above) can cut it there.
  #   failed  — also when there is no VERDICT= and rc != 0 (crash, missing
  #             helper).
  #   silent  — no VERDICT=, rc 0 (the helper finished and said nothing).
  refresh_probe_classify() {
    local _v="$1" _rc="$2" _secs="$3"
    if [ "$_rc" = "124" ]; then
      PROBE_STATE="timeout"; PROBE_WHY="timed out after ${_secs}s (budget ${PROBE_TIMEOUT_S}s, rc=124)"
    elif [ "${_rc:-0}" -ge 128 ] 2>/dev/null; then
      PROBE_STATE="failed"; PROBE_WHY="was killed by signal $(( _rc - 128 )) (rc=$_rc) after ${_secs}s, so anything it printed first is a partial answer"
    elif [ -n "$_v" ]; then
      PROBE_STATE="ok"; PROBE_WHY=""
    elif [ "$_rc" != "0" ]; then
      PROBE_STATE="failed"; PROBE_WHY="exited rc=$_rc after ${_secs}s without a VERDICT= line"
    else
      PROBE_STATE="silent"; PROBE_WHY="finished (rc=0) after ${_secs}s without printing a VERDICT= line"
    fi
  }
  if [ -n "$PRE_DEPLOY_SHA" ] && [ "$PRE_DEPLOY_SHA" != "$POST_DEPLOY_SHA" ]; then
    THIS_PULL_CHANGED="$(git -C "$RUNTIME_DIR" diff --name-only "$PRE_DEPLOY_SHA" "$POST_DEPLOY_SHA" 2>/dev/null || true)"
    if [ -n "${THIS_PULL_CHANGED// /}" ]; then
      # Same universal claim as daemon-refresh.sh's own DEFAULT_NO_RESTART_PATTERNS
      # (ga-dk7fw): tests/**, docs/**, *.md are never part of any daemon's
      # import graph on any rig. Deliberately duplicated as a literal here
      # (not sourced from daemon-refresh.sh) — this whole Step 5b block is
      # extracted verbatim by tests/story-delivery-step5b.test.sh, so a cross-
      # file reference would not resolve in that context. Keep the pattern
      # list in sync if daemon-refresh.sh's ever changes.
      this_pull_no_restart_patterns="tests/** docs/** *.md"
      this_pull_uncovered=""
      set -f
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        covered=0
        for pat in $this_pull_no_restart_patterns; do
          # shellcheck disable=SC2254  # deliberate glob match, not literal
          case "$f" in $pat) covered=1; break ;; esac
        done
        [ "$covered" -eq 1 ] || this_pull_uncovered="$this_pull_uncovered $f"
      done <<< "$THIS_PULL_CHANGED"
      set +f
      if [ -z "${this_pull_uncovered// /}" ]; then
        THIS_PULL_STRUCTURALLY_INERT=1
        THIS_PULL_INERT_PREDICATE="tests/docs/md-only"
      else
        THIS_PULL_STRUCTURALLY_INERT=0
      fi
    fi
  fi
  # ga-ndu4ic: the block above (Path A: THIS iteration's own pull moved HEAD,
  # PRE_DEPLOY_SHA != POST_DEPLOY_SHA) only proves whether ITS OWN pull's
  # PRE..POST window is tests/docs/md-only — and that window is NOT scoped to
  # this story alone whenever more than one merge lands in the same pull
  # cycle (routine in this city, ~90 commits/day). The block below used to
  # run ONLY as an `elif` — i.e. ONLY on Path B (PRE_DEPLOY_SHA==
  # POST_DEPLOY_SHA, a true no-op pull) — so the one genuinely story-scoped
  # probe (MERGE_PRE_MAIN..MERGE_SHA: exactly this story's own commits,
  # however many, regardless of what else got pulled alongside them) NEVER
  # ran on Path A, the more common case. Every per-bead OWN-attribution and
  # baseline-advance-on-exoneration mechanism below (ga-49fwiw/ga-g63ejg/
  # ga-87solq) silently never engaged for it as a result — confirmed live:
  # wa-vbsm5.1 (2026-09-18 22:0x, ga-ndu4ic) took Path B by coincidence and
  # WAS correctly narrowed to demand-dashboard alone, but the identical shape
  # on Path A (the common case) falls straight to the wide-list-only,
  # unattributed halt below, blaming the reporting story for every daemon
  # ANY delivery left stuck since the baseline last advanced. Run this probe
  # whenever MERGE_SHA/MERGE_PRE_MAIN resolve validly, UNCONDITIONALLY (an
  # `if`, not an `elif` off the block above) — its result, when parseable, is
  # always at least as accurate as the pattern check above (scoped to exactly
  # this story's own commits; the pattern check's PRE..POST window is not),
  # so it OVERRIDES THIS_PULL_STRUCTURALLY_INERT/MERGE_OWN_AFFECTED whenever
  # it successfully runs — on EITHER path.
  if [ -n "$MERGE_SHA" ] \
     && [ -n "$MERGE_PRE_MAIN" ] \
     && MERGE_OWN_BASE_SHA="$(git -C "$RUNTIME_DIR" rev-parse --verify -q "$MERGE_PRE_MAIN" 2>/dev/null)" \
     && [ -n "$MERGE_OWN_BASE_SHA" ] \
     && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$MERGE_OWN_BASE_SHA" "$MERGE_SHA" 2>/dev/null; then
    # ga-6zkhci: on Path B (PRE_DEPLOY_SHA==POST_DEPLOY_SHA, a true no-op
    # pull — ga-gokm6's scenario: something else, a sibling story's delivery
    # earlier in the same sweep or a crew's own post-merge fast-forward,
    # already advanced RUNTIME_DIR's HEAD past this story's merge before
    # PRE_DEPLOY_SHA was captured above), the pattern check above never even
    # runs (its own PRE==POST window is empty) — this story's own delta still
    # has a real, known diff regardless of what the pull did, IF we know the
    # right base to diff from. Confirmed live (story-delivery.log
    # 2026-09-14): wa-ibaqq (docs/mockups/*.html only) and wa-mjpjs
    # (scripts/lib files no daemon imports) were both held on exactly this
    # gap — THIS_PULL_STRUCTURALLY_INERT stayed unset, so the case statement
    # below fell to blame/hold for staleness neither one caused. (ga-ndu4ic:
    # this probe now ALSO runs on Path A, for the identical reason — see the
    # comment above this block.)
    #
    # fix-attempt-2 (gate_run ga-u0gc14) used MERGE_SHA^ (the parent commit)
    # as that base and got it wrong: quality-gate-dispatcher.sh's direct_ff
    # merge always fast-forward-pushes the WHOLE branch, never squashes, so
    # MERGE_SHA^ is only the true pre-story baseline on a single-commit
    # branch — and every gate fix-attempt adds a commit, making multi-commit
    # branches the common case, not the exception. On this very branch,
    # MERGE_SHA^ resolved to fix-attempt-2's OWN commit, completely missing
    # fix-attempt-1's 323-line diff — the actual bulk of this feature.
    #
    # Mayor decision (ga-6zkhci, 2026-09-15): the correct base is
    # MERGE_PRE_MAIN — main's real tip immediately before the push that
    # landed this merge, persisted by quality-gate-dispatcher.sh into its own
    # PASSED comment (MAIN_HEAD_SHA at push time) and parsed above by
    # extract_gate_merge_pre_main. Never trust it blindly: verify it both
    # resolves to a real object in RUNTIME_DIR AND is an actual ancestor of
    # MERGE_SHA before using it as a diff base (an unresolvable or
    # non-ancestor value — corrupted comment, force-pushed history, a merge
    # from before this field existed — is the THIRD STATE: this whole if's
    # condition then evaluates false, THIS_PULL_STRUCTURALLY_INERT is left
    # exactly as the Path-A pattern check above set it (or stays unset, on
    # Path B with nothing to fall back on), and the existing blame/hold
    # behavior below applies exactly as it did before this fix. Never fall
    # back to guessing MERGE_SHA^ or any other substitute — an unrecorded
    # base means UNKNOWN, not "assume single commit".
    #
    # Ask daemon-refresh.sh itself — DRY_RUN=1 hardcoded (never the outer
    # $DRY_RUN): this is a pure classification probe on a delta that has
    # nothing to do with what the caller's own deploy is doing, so it must
    # never kickstart or drain anything for real — whether THIS story's own
    # delta alone (MERGE_PRE_MAIN..MERGE_SHA, i.e. every commit this story's
    # branch actually added, however many there are) reaches any live daemon.
    # This reuses the exact same import/template-closure discovery Step 3
    # (below) already trusts for the wide window, instead of re-deriving a
    # second, weaker heuristic here: the tests/docs/md pattern above is
    # deliberately NOT extended to cover cases like wa-mjpjs's scripts/*.py —
    # daemon-refresh.sh's own header point 9 explains why a static pattern
    # can't safely cover arbitrary .py files, since whether one is reachable
    # from any daemon depends on the rig's actual import graph, not its path.
    #
    # Bounded with `timeout "$PROBE_TIMEOUT_S"` (default 300s; it was a fixed
    # 180 until ga-hm8i53s — see the budget paragraph above the case): measured
    # live against this rig's real daemon roster (ga-6zkhci), a call that can't
    # short-circuit on a tests/docs/md-only delta (i.e. one that reaches Step
    # 2/3's live launchctl/ps discovery across every declared daemon) took ~98s
    # wall-clock then, a median of 131s by 29/10. A single slow-or-hung probe
    # here must not stall every OTHER story queued behind this one in the same
    # sweep; a timeout is treated the same as any other unparseable result
    # below — fails closed to the existing blame behavior, never guesses an
    # exemption.
    #
    # Read AFFECTED, never VERDICT, to decide inert-ness. Under DRY_RUN=1,
    # daemon-refresh.sh reports VERDICT=OK for a daemon it WOULD have
    # restarted (WOULD_RESTART branch) exactly as readily as for one that
    # reaches nothing at all — it never actually kickstarts or verify_fresh()s
    # under dry-run, so "OK" here cannot distinguish "this story's files touch
    # no live daemon" from "this story's files touch a live daemon that a REAL
    # run might fail to bring back fresh". AFFECTED is populated by Step 3's
    # import/template-closure discovery alone, before any restart is
    # attempted — empty means no live daemon is reachable from this story's
    # own delta at all (the only claim this probe needs to make); non-empty
    # means it is, regardless of how a real restart of it would have gone.
    #
    # wa-xokje: AFFECTED alone conflates two very different cases — reaching
    # a LIVE daemon (may genuinely need a human's guarded restart) vs
    # reaching ONLY a scheduled/one-shot job with no live PID right now
    # (daemon-refresh.sh's own Step 4 already never kickstarts these — see
    # its "not currently running" branch — because doing so would wrongly
    # TRIGGER a one-shot job, and because such a job needs no restart at all:
    # it will pick up the new code on its own, automatically, whenever
    # launchd next fires it). Before this fix, a story whose own delta only
    # touched a scheduled job's entrypoint (e.g.
    # scripts/detect_unloaded_committed_daemons.py, consumed solely by the
    # daily com.whatsapp.unloaded-daemons-full-daily job) was wrongly treated
    # as "not inert" and held/retried every sweep forever — no amount of
    # retrying could ever change that outcome (confirmed live: wa-bpbgp,
    # numerically identical HALT output across 2h+ of 5-minute retries).
    # AFFECTED_NOT_RUNNING (daemon-refresh.sh, same probe call) names the
    # subset of AFFECTED with no live PID; subtract it here so inertness is
    # decided on AFFECTED_LIVE — reachability into a live daemon only. A
    # story that ALSO reaches a real live daemon (the common, mixed case)
    # still correctly stays "not inert" below: subtracting a self-healing
    # scheduled job never empties a set that also contains a live daemon.
    # ga-hm8i53s: the exit code and the elapsed time are KEPT (they used to be
    # thrown away by `|| true`), because they are the only thing that tells a
    # probe that ran out of budget from one that crashed or one that answered
    # with nothing — three different failures that all left the output empty and
    # were all logged as "<unparseable output> affected=[]". Same inert default
    # as before: no answer is never "reaches nothing".
    MERGE_OWN_PROBE_RC=0
    MERGE_OWN_PROBE_T0=$(date +%s)
    MERGE_OWN_OUT=$(RUNTIME_DIR="$RUNTIME_DIR" \
      PRE_DEPLOY_SHA="$MERGE_OWN_BASE_SHA" POST_DEPLOY_SHA="$MERGE_SHA" \
      DEPLOY_EPOCH="$DEPLOY_EPOCH" SENSITIVE_DAEMONS="$SENSITIVE_DAEMONS" \
      EXTRA_RUNTIME_ROOTS="$EXTRA_RUNTIME_ROOTS" \
      DRY_RUN=1 \
      timeout "$PROBE_TIMEOUT_S" bash "$REFRESH_HELPER" 2>/dev/null) || MERGE_OWN_PROBE_RC=$?
    MERGE_OWN_PROBE_SECS=$(( $(date +%s) - MERGE_OWN_PROBE_T0 ))
    MERGE_OWN_VERDICT_LINE=$(echo "$MERGE_OWN_OUT" | grep '^VERDICT=' | head -1 || true)
    MERGE_OWN_AFFECTED=$(echo "$MERGE_OWN_OUT" | grep '^AFFECTED=' | head -1 | sed 's/^AFFECTED=//' || true)
    MERGE_OWN_AFFECTED_NOT_RUNNING=$(echo "$MERGE_OWN_OUT" | grep '^AFFECTED_NOT_RUNNING=' | head -1 | sed 's/^AFFECTED_NOT_RUNNING=//' || true)
    refresh_probe_classify "$MERGE_OWN_VERDICT_LINE" "$MERGE_OWN_PROBE_RC" "$MERGE_OWN_PROBE_SECS"
    MERGE_OWN_PROBE_STATE="$PROBE_STATE"; MERGE_OWN_PROBE_WHY="$PROBE_WHY"
    if [ "$MERGE_OWN_PROBE_STATE" != "ok" ]; then
      # Whatever a probe that did not finish managed to print is not an answer:
      # drop it so the branches below see exactly "no answer", and a list cut
      # off mid-print can never become an empty (= inert) reach. "Did not
      # finish" = rc 124 (budget) or rc >= 128 (killed), both decided in
      # refresh_probe_classify before the output is looked at.
      MERGE_OWN_VERDICT_LINE=""; MERGE_OWN_AFFECTED=""; MERGE_OWN_AFFECTED_NOT_RUNNING=""
    fi
    MERGE_OWN_AFFECTED_LIVE=""
    for _moa in $MERGE_OWN_AFFECTED; do
      case " $MERGE_OWN_AFFECTED_NOT_RUNNING " in
        *" $_moa "*) ;;  # no live PID (scheduled/one-shot) — self-heals, never held for this
        *) MERGE_OWN_AFFECTED_LIVE="$MERGE_OWN_AFFECTED_LIVE $_moa" ;;
      esac
    done
    # ga-hm8i53s: three states in the log, not two. "affected=[]" means the probe
    # ANSWERED and this merge reaches nothing; a probe that did not answer prints
    # "?" there, so a reader (or a grep) can never take "could not tell" for it.
    _mo_show_aff="$MERGE_OWN_AFFECTED"; _mo_show_nr="$MERGE_OWN_AFFECTED_NOT_RUNNING"; _mo_show_live="$MERGE_OWN_AFFECTED_LIVE"
    if [ "$MERGE_OWN_PROBE_STATE" != "ok" ]; then _mo_show_aff="?"; _mo_show_nr="?"; _mo_show_live="?"; fi
    log "Per-story attribution probe (this-iteration-pull pre=$PRE_DEPLOY_SHA post=$POST_DEPLOY_SHA) — asked daemon-refresh.sh (DRY_RUN=1, no real kickstart/drain) whether $STORY_ID's own merge $MERGE_SHA alone (vs pre-merge-main base $MERGE_OWN_BASE_SHA) reaches any live daemon: ${MERGE_OWN_VERDICT_LINE:-<no answer: ${MERGE_OWN_PROBE_WHY:-probe state $MERGE_OWN_PROBE_STATE}>} affected=[$_mo_show_aff] affected_not_running=[$_mo_show_nr] affected_live=[$_mo_show_live] probe=$MERGE_OWN_PROBE_STATE rc=$MERGE_OWN_PROBE_RC elapsed=${MERGE_OWN_PROBE_SECS}s budget=${PROBE_TIMEOUT_S}s."
    if [ -z "$MERGE_OWN_VERDICT_LINE" ]; then
      : # the probe did not answer (timeout/crash/silent — see MERGE_OWN_PROBE_STATE) — leave THIS_PULL_STRUCTURALLY_INERT/MERGE_OWN_AFFECTED exactly as the Path-A pattern check (if it ran) already set them; existing blame fallback applies either way (fail closed: no answer is never "reaches nothing")
    elif [ "$MERGE_OWN_VERDICT_LINE" = "VERDICT=JOB_NOT_INSTALLED" ]; then
      # ga-nuou9v (wa-s5fux): a job this bead's own merge added/touched that
      # is missing from launchd or present-but-not-loaded can NEVER self-heal
      # via "next scheduled run" — daemon-refresh.sh never runs a job launchd
      # doesn't know about. AFFECTED_NOT_RUNNING's "no live PID" test cannot
      # tell that apart from a legitimately-installed scheduled job with no
      # live PID right now (both have no PID, for opposite reasons), so never
      # let the AFFECTED_LIVE subtraction below decide inert-ness once
      # daemon-refresh.sh has already told us, by name, which case this is.
      THIS_PULL_STRUCTURALLY_INERT=0
    elif [ -z "${MERGE_OWN_AFFECTED_LIVE// /}" ]; then
      THIS_PULL_STRUCTURALLY_INERT=1
      THIS_PULL_INERT_PREDICATE="confirmed to reach no live daemon"
    else
      THIS_PULL_STRUCTURALLY_INERT=0
    fi
  fi
  log "Daemon refresh: pre=$DAEMON_REFRESH_PRE_SHA post=$POST_DEPLOY_SHA (this-pull-pre=$PRE_DEPLOY_SHA) this-pull-structurally-inert=${THIS_PULL_STRUCTURALLY_INERT:-unknown} sensitive='$SENSITIVE_DAEMONS' extra_roots='$EXTRA_RUNTIME_ROOTS' ..."
  # ga-xz3ypu: pass this bead's own merge range through so daemon-refresh.sh's
  # Step 1b (ga-agracx) can tell "this bead's own plist" apart from "some
  # other bead's plist" — same BEAD_MERGE_PRE_SHA/BEAD_MERGE_SHA convention
  # quality-gate-dispatcher.sh's own call site already uses (its
  # MERGE_PRE_MAIN_SHA/MERGE_SHA are this file's MERGE_PRE_MAIN/MERGE_SHA).
  # Neither call site here ever set these before, so Step 1b's attribution
  # guard always took its "unknown" branch — which defaults to attributable —
  # for every story-delivery.sh-driven deploy (wa-a7tca/wa-8urdy, 2026-09-17).
  # Deliberately NOT MERGE_OWN_BASE_SHA (assigned in the `if` above): that var
  # is only assigned when this story's MERGE_PRE_MAIN resolves and is an
  # ancestor of MERGE_SHA (ga-ndu4ic made that `if` run on Path A too, so it is
  # no longer Path-B-only). When it does NOT, the var is either never assigned
  # (an unbound-variable abort under this file's `set -euo pipefail`) or still
  # holds a PREVIOUS story's value from the same sweep. Every later use of it —
  # the freshness re-probe and the bead-scoped halt (ga-8i2nds) — is therefore
  # gated on MERGE_OWN_AFFECTED being non-empty: reset per story above, and
  # only ever populated inside that same `if`.
  # MERGE_SHA/MERGE_PRE_MAIN are always defined (defaulted "" earlier in the
  # sweep loop), and by this point MERGE_VERDICT=="verified" is guaranteed
  # (the pre-deploy merge-verification HALT above already `continue`d
  # otherwise). daemon-refresh.sh's own guard independently re-verifies
  # non-empty/distinct/ancestor before trusting either value, so an empty or
  # stale MERGE_PRE_MAIN here can only ever fall back to today's existing
  # (safe) attribute-by-default behavior — never misattribute.
  REFRESH_OUT=$(RUNTIME_DIR="$RUNTIME_DIR" \
    PRE_DEPLOY_SHA="$DAEMON_REFRESH_PRE_SHA" POST_DEPLOY_SHA="$POST_DEPLOY_SHA" \
    DEPLOY_EPOCH="$DEPLOY_EPOCH" SENSITIVE_DAEMONS="$SENSITIVE_DAEMONS" \
    EXTRA_RUNTIME_ROOTS="$EXTRA_RUNTIME_ROOTS" \
    DAEMON_BASELINE_OVERRIDES="$DAEMON_BASELINE_OVERRIDES" \
    BEAD_MERGE_PRE_SHA="${MERGE_PRE_MAIN:-}" BEAD_MERGE_SHA="${MERGE_SHA:-}" \
    DRY_RUN="$DRY_RUN" \
    bash "$REFRESH_HELPER" || true)
  # ga-rugqks: the daemon-refresh subprocess just above is the one step in
  # this loop documented to take up to 6.5-10 minutes per cycle (see
  # task_reconciler_gate_passed_too_fresh's header, wa-n27z0) — long enough
  # for someone to close this exact bead (independently verified delivered)
  # while this call was in flight. Re-check fresh, right where the real
  # incident's own timestamps land, before acting on a verdict that no
  # longer matters to anyone.
  if story_bead_closed_now "$STORY_STORE" "$STORY_ID"; then
    log "Story $STORY_ID was closed while daemon-refresh was in flight — skipping verdict handling, no mutation."
    continue
  fi
  REFRESH_VERDICT=$(echo "$REFRESH_OUT" | grep '^VERDICT=' | head -1 | sed 's/^VERDICT=//')
  REFRESH_REASON=$(echo  "$REFRESH_OUT" | grep '^REASON='  | head -1 | sed 's/^REASON=//')
  REFRESH_RESTARTED=$(echo "$REFRESH_OUT" | grep '^RESTARTED=' | head -1 | sed 's/^RESTARTED=//')
  REFRESH_GUARDED=$(echo "$REFRESH_OUT" | grep '^GUARDED=' | head -1 | sed 's/^GUARDED=//')
  # ga-87solq: GUARDED_OWN (wa-flysp, header point 16) is the subset of
  # REFRESH_GUARDED whose OWN entrypoint/template changed — CLOSURE_ONLY
  # members are "known noise" per this file's own REFRESH_ACTION text below,
  # yet the NEEDS_GUARDED_RESTART_UNATTRIBUTED check further down used to
  # intersect against the full combined REFRESH_GUARDED, so a story whose
  # own delta only ever closure-reaches a stuck daemon could never be
  # exonerated. Measured live: every story since the baseline froze at
  # 8cb99239 (9h+/51 commits, 8 manual unblocks) reached a wide, closure-
  # contaminated guarded set via a shared file (e.g. daemons/deploy_deps.json
  # regeneration touching dozens of daemons' recorded closures) — the
  # intersection was never empty, so the rig-wide marker never advanced.
  # Absent line (older daemon-refresh.sh predating this field) falls back to
  # the full combined list — never assume "nothing own-file stuck" when the
  # split simply is not available; a present-but-empty line means the split
  # ran and genuinely found no own-file-changed member, which IS trustworthy.
  REFRESH_GUARDED_OWN_LINE=$(echo "$REFRESH_OUT" | grep '^GUARDED_OWN=' | head -1 || true)
  if [ -n "$REFRESH_GUARDED_OWN_LINE" ]; then
    REFRESH_GUARDED_OWN=$(echo "$REFRESH_GUARDED_OWN_LINE" | sed 's/^GUARDED_OWN=//')
  else
    REFRESH_GUARDED_OWN="$REFRESH_GUARDED"
  fi
  REFRESH_FRESHFAIL=$(echo "$REFRESH_OUT" | grep '^FRESH_FAIL=' | head -1 | sed 's/^FRESH_FAIL=//')
  # ga-0fawwr: every label this cycle's discovery examined — may be genuinely
  # absent (an older daemon-refresh.sh predating this field, same hazard the
  # PROOF field below already guards against), so `|| true` here for the same
  # reason: under this script's `set -euo pipefail`, an unmatched grep piped
  # into head/sed still propagates a non-zero pipeline status and would kill
  # the whole sweep otherwise. Empty is the safe fallback either way — the
  # write-back block further below simply does nothing without it.
  REFRESH_ALL_LABELS=$(echo "$REFRESH_OUT" | grep '^ALL_LABELS=' | head -1 | sed 's/^ALL_LABELS=//' || true)
  # ga-8hfols: the process facts the baseline write-back below turns into proof
  # (daemon-refresh.sh header point 24). Both may be genuinely absent (an older
  # helper), hence `|| true` for the pipefail reason spelled out above; an absent
  # line is "no proof" / "no cosmetic evidence" — never an empty-but-confirmed one,
  # which is why the cosmetic line's PRESENCE is recorded separately from its value.
  REFRESH_LSTART=$(echo "$REFRESH_OUT" | grep '^LSTART_EPOCHS=' | head -1 | sed 's/^LSTART_EPOCHS=//' || true)
  # LSTART_UNPINNED: the questioned labels whose start time is NO proof, because the
  # helper cannot show they run the checkout whose reflog is read here (another clone
  # in extra_runtime_roots, or a launch whose clone cannot be told). Its PRESENCE is
  # recorded separately from its value, exactly like the cosmetic line: a start epoch
  # without this line is a helper that never asked "which clone?", and that is "não
  # sei", not "the runtime checkout".
  REFRESH_LSTART_UNPINNED_LINE=$(echo "$REFRESH_OUT" | grep '^LSTART_UNPINNED=' | head -1 || true)
  REFRESH_LSTART_UNPINNED=$(echo "$REFRESH_LSTART_UNPINNED_LINE" | sed 's/^LSTART_UNPINNED=//')
  REFRESH_LOCKED_COSMETIC_LINE=$(echo "$REFRESH_OUT" | grep '^GUARDED_LOCKED_COSMETIC=' | head -1 || true)
  REFRESH_LOCKED_COSMETIC=$(echo "$REFRESH_LOCKED_COSMETIC_LINE" | sed 's/^GUARDED_LOCKED_COSMETIC=//')
  # ga-vmq1i: PROOF disambiguates a positive restart+fresh confirmation from a
  # VERDICT=OK/SKIPPED that never actually confirmed anything live — fail
  # closed to not_verified if the helper's output predates this field or is
  # otherwise unparseable. Unlike VERDICT/REASON/etc. above (always emitted,
  # so their grep always matches), PROOF may be genuinely absent (an older
  # daemon-refresh.sh, or a mid-window deploy of one without the other) — under
  # this script's `set -euo pipefail`, an unmatched grep piped into head/sed
  # still propagates a non-zero pipeline status and kills the whole sweep, so
  # the fallback below needs `|| true` here to ever be reached.
  REFRESH_PROOF=$(echo "$REFRESH_OUT" | grep '^PROOF=' | head -1 | sed 's/^PROOF=//' || true)
  [ -n "$REFRESH_PROOF" ] || REFRESH_PROOF="not_verified"
  log "Daemon refresh verdict=$REFRESH_VERDICT restarted=[$REFRESH_RESTARTED] guarded=[$REFRESH_GUARDED] freshfail=[$REFRESH_FRESHFAIL] proof=$REFRESH_PROOF reason=$REFRESH_REASON"
  # ga-0fawwr: per-daemon baseline bookkeeping — independent of the rig-wide
  # OK|SKIPPED gate below, which starves for days whenever even ONE daemon
  # stays guarded (see daemon-refresh.sh's own comment on
  # DAEMON_BASELINE_OVERRIDES, at its point of use, for the full incident).
  # REFRESH_ALL_LABELS is every daemon this cycle's discovery actually
  # examined (empty on every early short-circuit — nothing ran, nothing to
  # record). Each label ends in exactly one of three states, and only the
  # first may move its baseline forward:
  #   clean   — examined and not left in GUARDED or FRESH_FAIL: resolved as of
  #             POST_DEPLOY_SHA (never affected at all, or affected-and-
  #             restarted-and-verified), so its OWN baseline is advanced
  #             regardless of what any OTHER daemon on the same rig is still
  #             stuck on. One extra condition applies ONLY to a label whose
  #             recorded entry is flagged stuck: it is clean only if this
  #             cycle's wide window starts at or before that entry (else it is
  #             "unknown", below). An older UNFLAGGED entry advances
  #             unconditionally — the pre-ga-7polxu behaviour; nothing here
  #             checks that the window covers it.
  #   stuck   — left in GUARDED or FRESH_FAIL: FROZEN, never advanced and never
  #             dropped (ga-7polxu). It keeps its existing entry when that is
  #             a real commit reachable from POST_DEPLOY_SHA (its last
  #             known-clean point), otherwise it gets the effective PRE this
  #             cycle's helper run was measured against. Written as
  #             "<label> <sha> stuck". Until ga-7polxu this branch wrote
  #             nothing AND the carry-forward below skipped every examined
  #             label, so a stuck label's previous entry was thrown away and a
  #             first-time one never got one — while this comment said the
  #             label was "simply left untouched".
  #   unknown — flagged stuck earlier, not flagged now, but this cycle's wide
  #             window starts AFTER its entry (the rig-wide marker moved past
  #             it — e.g. the unattributed release below): nothing looked at
  #             that stretch, so "not flagged" means "not looked at", never
  #             "clean". The entry is kept as it was.
  # What these entries are FOR is easy to over-read: they keep each label's own
  # last-known-clean point, and daemon-refresh.sh only ever NARROWS the wide
  # window with them (an entry strictly between the rig-wide PRE and POST can
  # drop a label out of AFFECTED; it never adds one and ignores an entry older
  # than PRE). A frozen entry therefore does NOT keep its label in the wide
  # list once the rig-wide marker has moved past it — see the note at the
  # unattributed release below. It is a record of what was LAST SEEN
  # unresolved, and since when, instead of an erasure — not a live status: once
  # the marker is past an entry nothing re-examines that label, so a daemon
  # restarted afterwards is not cleared from it (ga-n2jnsa).
  # PD_RECORDED / PD_WROTE: what this cycle REALLY wrote, for the release log
  # below — initialised here, ahead of every branch that can skip the write
  # (DRY_RUN, an untouched file), because that log reads them under set -u.
  PD_RECORDED=" "
  PD_WROTE=0
  PD_STUCK=" "
  # ga-8hfols: PD_PROVEN = " <label>:<sha> ..." — the daemons whose live process is
  # PROVEN, by its start time against the checkout's reflog, to run code at or after
  # <sha>. PERDAEMON_NEW is read again below by the rig-wide advance, on paths where
  # the block that builds it was skipped, so both start defined (set -u).
  PD_PROVEN=" "
  PD_PROOF_WHY=""
  PERDAEMON_NEW=""
  for pd_label in $REFRESH_GUARDED $REFRESH_FRESHFAIL; do
    case "$PD_STUCK" in *" $pd_label "*) ;; *) PD_STUCK="${PD_STUCK}${pd_label} " ;; esac
  done
  # Two "the input never said" states that must NOT read as "nothing is stuck" or
  # "nothing is recorded" — either would let a stuck label advance as clean, or a
  # flagged record be rewritten from an empty read. In both the file is left
  # exactly as it was (the inert answer) and this cycle warns just below:
  #  - no GUARDED= LINE in the helper's output (crash, kill mid-print): a missing
  #    line is not an empty one. Tested on the text, not by piping into grep -q:
  #    under pipefail the writer takes SIGPIPE when grep -q exits early.
  #    (Under this script's own set -e the REFRESH_GUARDED= parse further up has
  #    no `|| true` — deliberately: a missing line must not become an EMPTY
  #    guarded list, which the release below would read as "nothing guarded". So
  #    a missing line normally aborts the sweep before it reaches here: loud, and
  #    nothing is written. This test keeps the file inert on any path where that
  #    parse survives.)
  #  - the per-daemon file exists but cannot be read.
  PD_SKIP_WHY=""
  case $'\n'"$REFRESH_OUT" in *$'\n'GUARDED=*) ;; *) PD_SKIP_WHY="the helper printed no GUARDED= line" ;; esac
  PERDAEMON_OLD=""
  if [ -e "$DAEMON_REFRESH_PERDAEMON_FILE" ]; then
    PERDAEMON_OLD="$(cat "$DAEMON_REFRESH_PERDAEMON_FILE" 2>/dev/null)" || PD_SKIP_WHY="the per-daemon file exists but could not be read"
  fi
  # pd_commit_state <sha>: "ok" = a real commit reachable from POST_DEPLOY_SHA;
  # "bad" = positively not one (not a full 40-hex id, no such commit, not an
  # ancestor); "unknown" = git could not say (a broken checkout, a signal — any
  # exit but a plain yes/no). Only "bad" may replace a recorded baseline.
  # rev-parse --verify -q exits 1 for an absent commit and 128 for a broken
  # repository; cat-file -e exits 128 for both, so it cannot tell them apart.
  pd_commit_state() {
    local pd_rc=0
    [[ "$1" =~ ^[0-9a-f]{40}$ ]] || { echo bad; return 0; }
    git -C "$RUNTIME_DIR" rev-parse --verify -q "${1}^{commit}" >/dev/null 2>&1 || pd_rc=$?
    case "$pd_rc" in 0) ;; 1) echo bad; return 0 ;; *) echo unknown; return 0 ;; esac
    pd_rc=0
    git -C "$RUNTIME_DIR" merge-base --is-ancestor "$1" "$POST_DEPLOY_SHA" >/dev/null 2>&1 || pd_rc=$?
    case "$pd_rc" in 0) echo ok ;; 1) echo bad ;; *) echo unknown ;; esac
  }
  if [ "$DRY_RUN" != "1" ] && [ -n "$POST_DEPLOY_SHA" ] && [ -n "${REFRESH_ALL_LABELS// /}" ] && [ -n "$PD_SKIP_WHY" ]; then
    warn "per-daemon baseline for rig $RIG left untouched this cycle: $PD_SKIP_WHY (unknown is not clean; ga-7polxu)"
  fi
  if [ "$DRY_RUN" != "1" ] && [ -n "$POST_DEPLOY_SHA" ] && [ -n "${REFRESH_ALL_LABELS// /}" ] && [ -z "$PD_SKIP_WHY" ]; then
    PERDAEMON_NEW=""
    # labels whose recorded entry already carries the stuck flag — the file is
    # ~200 lines and almost no label is ever flagged, so a per-label lookup
    # happens only for a label that can be in this set or in PD_STUCK.
    PD_FLAGGED=" $(printf '%s\n' "$PERDAEMON_OLD" | awk '$3=="stuck"{printf "%s ", $1}')"
    # carry forward every existing entry NOT examined this cycle untouched
    # (flag included) — a rig can have daemons this run's discovery didn't see
    # (e.g. a plist parse error) whose own last-known baseline must not be
    # silently dropped. A stuck label is written by the loop below whether or
    # not discovery listed it, so it is skipped here to stay one line per label.
    if [ -n "$PERDAEMON_OLD" ]; then
      while IFS=' ' read -r pd_label pd_rest; do
        [ -n "$pd_label" ] || continue
        case " $REFRESH_ALL_LABELS " in *" $pd_label "*) continue ;; esac
        case "$PD_STUCK" in *" $pd_label "*) continue ;; esac
        PERDAEMON_NEW="${PERDAEMON_NEW}${pd_label} ${pd_rest}"$'\n'
      done <<< "$PERDAEMON_OLD"
    fi
    PD_SEEN=" "
    for pd_label in $REFRESH_ALL_LABELS $PD_STUCK; do
      case "$PD_SEEN" in *" $pd_label "*) continue ;; esac
      PD_SEEN="${PD_SEEN}${pd_label} "
      pd_old_sha=""
      # The lookup reads the WHOLE file — no awk `exit`. This is an assignment
      # under set -e + pipefail: an early-exit reader closes the pipe while printf
      # is still writing the ~15 KB variable, the writer takes SIGPIPE (rc 141),
      # the pipeline reports 141 and errexit kills the whole sweep — once per stuck
      # label, so 41 stuck daemons make it likely (ga-7polxu gate review: 11 of 12
      # sweeps at incident scale aborted, 0 of 12 on base). The value captured is
      # right either way; it is the STATUS that kills. Duplicate labels: the first
      # line wins, as before.
      case "$PD_STUCK$PD_FLAGGED" in
        *" $pd_label "*) pd_old_sha="$(printf '%s\n' "$PERDAEMON_OLD" | awk -v l="$pd_label" '$1==l && !d{print $2; d=1}')" ;;
      esac
      case "$PD_STUCK" in
        *" $pd_label "*)
          # stuck: frozen — the existing entry if it is a real commit reachable
          # from POST_DEPLOY_SHA, or if git cannot say (an entry older than PRE
          # is kept too: it is the truthful "unresolved since", and the
          # consumer ignores it), else the effective PRE. Nothing usable at all
          # (PRE unknown): write no entry rather than invent one — the label
          # then has none, as before.
          pd_frozen="$DAEMON_REFRESH_PRE_SHA"
          if [ -n "$pd_old_sha" ]; then
            # "unknown" keeps the recorded entry too: git failing to answer is
            # not evidence the entry is wrong, and replacing it would move a
            # recorded baseline on a guess.
            case "$(pd_commit_state "$pd_old_sha")" in ok|unknown) pd_frozen="$pd_old_sha" ;; esac
          fi
          if [ -n "$pd_frozen" ]; then
            PERDAEMON_NEW="${PERDAEMON_NEW}${pd_label} ${pd_frozen} stuck"$'\n'
            PD_RECORDED="${PD_RECORDED}${pd_label} "
          fi
          continue
          ;;
      esac
      case "$PD_FLAGGED" in
        *" $pd_label "*)
          # flagged earlier, not flagged now: clean only when this cycle's wide
          # window starts at or before the entry (PRE is an ancestor-or-equal
          # of it). Not covered, or git unable to say (PRE unknown, any exit but
          # a plain yes/no), means the window did not look at that stretch: the
          # entry stays exactly as it was. Only an entry that is POSITIVELY not
          # a commit reachable from POST_DEPLOY_SHA carries no information and
          # is replaced like any other — "git could not say" must not be read as
          # "invalid", or a transient failure would turn a stuck record into a
          # clean one.
          if [ -n "$pd_old_sha" ]; then
            pd_keep=0
            case "$(pd_commit_state "$pd_old_sha")" in
              unknown) pd_keep=1 ;;
              ok)
                pd_rc=2
                if [ -n "$DAEMON_REFRESH_PRE_SHA" ]; then
                  pd_rc=0
                  git -C "$RUNTIME_DIR" merge-base --is-ancestor "$DAEMON_REFRESH_PRE_SHA" "$pd_old_sha" >/dev/null 2>&1 || pd_rc=$?
                fi
                [ "$pd_rc" = "0" ] || pd_keep=1
                ;;
            esac
            if [ "$pd_keep" = "1" ]; then
              PERDAEMON_NEW="${PERDAEMON_NEW}${pd_label} ${pd_old_sha} stuck"$'\n'
              continue
            fi
          fi
          ;;
      esac
      PERDAEMON_NEW="${PERDAEMON_NEW}${pd_label} ${POST_DEPLOY_SHA}"$'\n'
    done
    # ga-8hfols — the PROCESS proof path. Everything above decides from the DIFF
    # (which commits touch a daemon's closure, did the verdict come back OK); none
    # of it can see that a daemon was restarted. After the 10/10 reboot every WA
    # daemon had lstart 23:41:51, yet 53 labels stayed 'stuck' for days and the rig
    # marker stayed on e078b5686 (09/10): the reboot proved nothing to a baseline that
    # only moves on verdicts. The helper reports each questioned daemon's start epoch
    # (LSTART_EPOCHS); the checkout's reflog says what HEAD was at that second; a
    # process that started while HEAD was H runs code at or after H. That is
    # independent of the verdict, and it applies to a reboot, a Mayor kickstart and a
    # crew restart alike — all that matters is when the process began.
    #
    # Three states, and only the first moves anything: PROVEN (a start epoch, a
    # reflog entry strictly before it, and that commit a real ancestor of
    # POST_DEPLOY_SHA); NOT PROVEN (the daemon started before what the reflog
    # remembers, or is simply older than the entry); UNKNOWN (no start epoch — no
    # live pid, ps/date unreadable, an older helper — no reflog, git failing, a
    # clock step in the log). The last two leave the entry exactly as it was: "could
    # not read it" is never "fresh". The helper omits a daemon it could not read, so
    # an absent label here IS the unknown state.
    #
    # A fourth question comes BEFORE any of those, and it is which checkout the daemon
    # runs: the reflog read here is $RUNTIME_DIR's, so a start time proves something
    # only for a daemon whose code is that checkout. A daemon in another clone
    # (extra_runtime_roots — painel-prod is hand-synced minutes behind) can start
    # inside the window where HEAD already moved while its clone has not, and would be
    # "proven" fresher than the code it imports. The helper says which labels it cannot
    # pin (LSTART_UNPINNED); those are never proven, whatever epoch sits next to them,
    # and a helper that never printed that line never answered the question — for
    # EVERY label, with or without epochs beside it (an older helper, or one cut short
    # between GUARDED_LOCKED_COSMETIC and the LSTART lines). The rig-wide block below
    # tests the same missing line itself and withdraws the locked-cosmetic excuse too.
    if [ -z "$REFRESH_LSTART_UNPINNED_LINE" ]; then
      PD_PROOF_WHY="the helper printed no LSTART_UNPINNED line (an older helper, or one cut short before it), so it cannot be told which checkout each daemon runs"
      [ -z "${REFRESH_LSTART// /}" ] || log "Daemon refresh: no process proof taken for $RIG (ga-8hfols): $PD_PROOF_WHY."
    elif [ -n "${REFRESH_LSTART// /}" ] && type runtime_head_at_epoch >/dev/null 2>&1; then
      PD_HEAD_MEMO=" "
      for pd_pair in $REFRESH_LSTART; do
        pd_label="${pd_pair%%=*}"; pd_ep="${pd_pair#*=}"
        [ -n "$pd_label" ] && [[ "$pd_ep" =~ ^[0-9]+$ ]] || continue
        case " $REFRESH_LSTART_UNPINNED " in *" $pd_label "*) continue ;; esac
        case "$PD_HEAD_MEMO" in
          *" $pd_ep:"*) pd_h="${PD_HEAD_MEMO##* $pd_ep:}"; pd_h="${pd_h%% *}" ;;
          *)
            pd_h="$(runtime_head_at_epoch "$RUNTIME_DIR" "$pd_ep" || true)"
            # a reflog entry that is not a commit reachable from POST_DEPLOY_SHA
            # (a reset, another branch, a pruned object) proves nothing about this window
            if [ -z "$pd_h" ] || [ "$(pd_commit_state "$pd_h")" != "ok" ]; then pd_h="-"; fi
            PD_HEAD_MEMO="${PD_HEAD_MEMO}${pd_ep}:${pd_h} "
            ;;
        esac
        [ "$pd_h" = "-" ] || PD_PROVEN="${PD_PROVEN}${pd_label}:${pd_h} "
      done
    fi
    if [ "$PD_PROVEN" != " " ]; then
      PD_NEW_PROVED=""
      PD_ADVANCED=""
      while IFS=' ' read -r pd_label pd_sha pd_flag; do
        [ -n "$pd_label" ] || continue
        pd_h=""
        case "$PD_PROVEN" in *" $pd_label:"*) pd_h="${PD_PROVEN##* $pd_label:}"; pd_h="${pd_h%% *}" ;; esac
        # only a recorded 'stuck' entry the proof is NEWER than moves: an unflagged
        # entry is already resolved as of POST_DEPLOY_SHA, and a proof that is not
        # strictly after the entry (equal, older, git unable to say) adds nothing —
        # monotone, so a proof can never pull a baseline back.
        if [ "$pd_flag" = "stuck" ] && [ -n "$pd_h" ] && [ "$pd_h" != "$pd_sha" ] \
           && [ "$(pd_commit_state "$pd_sha")" = "ok" ] \
           && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$pd_sha" "$pd_h" >/dev/null 2>&1; then
          # The flag survives in three cases, because it is what keeps a label visible
          # (ga-n2jnsa re-examines every 'stuck' entry) once the rig marker moves past
          # the entry: (1) the label is GUARDED/FRESH_FAIL this very cycle — it is
          # still stale for something after H, and an unflagged entry would let a
          # later marker advance (the unattributed release) drop it unseen; (2) H
          # starts BEFORE this cycle's wide window, so the stretch H..PRE was looked
          # at by nobody and "not flagged" would mean "not looked at"; (3) the helper did
          # not examine the label this cycle at all (absent from ALL_LABELS — a plist
          # that stopped resolving while the process kept running): "not guarded" is
          # then silence, not a clean bill, and the proof alone only covers up to H.
          # Otherwise the process proof plus this cycle's examination cover everything:
          # flag off.
          pd_flag_out="stuck"
          case "$PD_STUCK" in
            *" $pd_label "*) ;;
            *)
              if [ -n "$DAEMON_REFRESH_PRE_SHA" ] \
                 && case " $REFRESH_ALL_LABELS " in *" $pd_label "*) true ;; *) false ;; esac \
                 && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$DAEMON_REFRESH_PRE_SHA" "$pd_h" >/dev/null 2>&1; then
                pd_flag_out=""
              fi
              ;;
          esac
          PD_NEW_PROVED="${PD_NEW_PROVED}${pd_label} ${pd_h}${pd_flag_out:+ $pd_flag_out}"$'\n'
          PD_ADVANCED="${PD_ADVANCED}${pd_label}(${pd_sha:0:9}->${pd_h:0:9}${pd_flag_out:+,stuck}) "
        else
          PD_NEW_PROVED="${PD_NEW_PROVED}${pd_label}${pd_sha:+ $pd_sha}${pd_flag:+ $pd_flag}"$'\n'
        fi
      done <<< "$PERDAEMON_NEW"
      PERDAEMON_NEW="$PD_NEW_PROVED"
      [ -z "$PD_ADVANCED" ] || log "Daemon refresh: per-daemon baseline advanced by process proof (start time vs. checkout reflog, ga-8hfols): ${PD_ADVANCED% }"
    fi
    if printf '%s' "$PERDAEMON_NEW" > "$DAEMON_REFRESH_PERDAEMON_FILE" 2>/dev/null; then
      PD_WROTE=1
    else
      warn "could not persist per-daemon baseline for rig $RIG at $DAEMON_REFRESH_PERDAEMON_FILE (non-fatal; next sweep falls back to the rig-wide marker for every label)"
    fi
  fi
  # ga-8hfols — the rig-wide marker, advanced by PROCESS proof. The OK|SKIPPED arm
  # below is the only writer that needs no unattributed release, and it never fires
  # while even one daemon stays guarded: the marker sat on e078b5686 (09/10) through
  # a reboot that restarted every KeepAlive daemon, because two notify_only_locked
  # dashboards no automation may ever restart read "older than the merge" by TIME
  # on every cycle (this is the 7th bead of that class; the six before it all fixed
  # diff/verdict paths). A non-OK cycle may still move the marker when EVERY label
  # that is not clean is accounted for by one of two facts:
  #   proven   — its live process started after HEAD was at some commit H (the
  #              per-daemon proof above). The marker may then go as far as H and
  #              no further: past H its closure is still unexamined for that label.
  #   locked-cosmetic — the helper (this very cycle, positive membership in
  #              GUARDED_LOCKED_COSMETIC) found it notify_only_locked AND with no
  #              call-graph path to any symbol this window changed (ga-j3lh6p).
  #              Evidence, not proof — the same caveat the per-story release carries
  #              — but it is what stops a daemon nobody may restart from holding the
  #              rig for ever. It does not constrain how far the marker goes.
  # The marker goes to the OLDEST proof (or to POST_DEPLOY_SHA when nothing needed a
  # proof), and only when that is a strict descendant of the marker it replaces —
  # never sideways, never back. Everything else leaves it alone, and says why:
  #   unknown — a stuck label with no readable start time, no reflog entry old
  #             enough, a git failure, or proofs that are not on one line of history.
  #             "Could not read it" blocks; it never counts as fresh.
  #   a FRESH_FAIL label (restarted-but-unstable, import smoke failed, never fresh)
  #   is a failure to investigate, not a staleness to excuse — it blocks too, and so
  #   does any verdict other than NEEDS_GUARDED_RESTART (VERIFY_FAILED, JOB_NOT_INSTALLED).
  # A stuck label that is only excused (locked-cosmetic) keeps its frozen 'stuck'
  # entry, so ga-n2jnsa still re-examines it every cycle — the marker moving does
  # not make it disappear.
  RIG_PROOF_WHY=""
  if [ "$REFRESH_VERDICT" = "NEEDS_GUARDED_RESTART" ] && [ "$DRY_RUN" != "1" ] && [ -n "$POST_DEPLOY_SHA" ]; then
    if [ -z "${PD_STUCK// /}" ]; then RIG_PROOF_WHY="the helper listed nothing guarded to account for"
    elif [ -n "${REFRESH_FRESHFAIL// /}" ]; then RIG_PROOF_WHY="FRESH_FAIL [$REFRESH_FRESHFAIL] is a failure to investigate, not a staleness to excuse"
    elif [ "$PD_WROTE" != "1" ]; then RIG_PROOF_WHY="the per-daemon baseline was not persisted this cycle (${PD_SKIP_WHY:-nothing was written})"
    elif [ -z "$DAEMON_REFRESH_PRE_SHA" ]; then RIG_PROOF_WHY="the marker being replaced is unknown"
    else
      rp_blockers=""; rp_unpinned=""; rp_proven=""; rp_excused=""; rp_oldest=""; rp_oldest_by=""; rp_bad_order=0
      rp_flagged="$(printf '%s\n' "$PERDAEMON_NEW" | awk '$3=="stuck"{printf "%s ", $1}')"
      rp_seen=" "
      for rp_label in $PD_STUCK $rp_flagged; do
        case "$rp_seen" in *" $rp_label "*) continue ;; esac
        rp_seen="${rp_seen}${rp_label} "
        rp_h=""
        case "$PD_PROVEN" in *" $rp_label:"*) rp_h="${PD_PROVEN##* $rp_label:}"; rp_h="${rp_h%% *}" ;; esac
        if [ -n "$rp_h" ]; then
          rp_proven="${rp_proven}${rp_label} "
          if [ -z "$rp_oldest" ]; then rp_oldest="$rp_h"; rp_oldest_by="$rp_label "
          elif [ "$rp_h" = "$rp_oldest" ]; then rp_oldest_by="${rp_oldest_by}${rp_label} "
          elif git -C "$RUNTIME_DIR" merge-base --is-ancestor "$rp_h" "$rp_oldest" >/dev/null 2>&1; then rp_oldest="$rp_h"; rp_oldest_by="$rp_label "
          elif git -C "$RUNTIME_DIR" merge-base --is-ancestor "$rp_oldest" "$rp_h" >/dev/null 2>&1; then :
          else rp_bad_order=1
          fi
        elif [ -z "$REFRESH_LSTART_UNPINNED_LINE" ] \
             || case " $REFRESH_LSTART_UNPINNED " in *" $rp_label "*) true ;; *) false ;; esac; then
          # asked BEFORE the cosmetic excuse: that verdict is a call-graph read against this
          # checkout's window, and for a label whose clone is not known to BE this checkout it
          # says nothing about the code the daemon imports. Unknown which clone: not excused.
          # A helper that printed NO LSTART_UNPINNED line never said which clone any label
          # runs — absent is "unknown for all", never the same as the empty line that says
          # "every label is pinned" (the empty list is what makes the cosmetic excuse safe).
          rp_unpinned="${rp_unpinned}${rp_label} "
        elif [ -n "$REFRESH_LOCKED_COSMETIC_LINE" ] && case " $REFRESH_LOCKED_COSMETIC " in *" $rp_label "*) true ;; *) false ;; esac; then
          rp_excused="${rp_excused}${rp_label} "
        else
          rp_blockers="${rp_blockers}${rp_label} "
        fi
      done
      if [ -n "$rp_unpinned" ] || [ -n "$rp_blockers" ]; then
        RIG_PROOF_WHY=""
        if [ -z "$rp_unpinned" ]; then :
        elif [ -z "$REFRESH_LSTART_UNPINNED_LINE" ]; then
          RIG_PROOF_WHY="the helper printed no LSTART_UNPINNED line (an older helper, or one cut short before it), so nothing says which checkout [${rp_unpinned% }] run — neither a start time read against the $RIG reflog ($RUNTIME_DIR) nor the locked-cosmetic call-graph verdict can be applied to them (they stay blockers)"
        else
          RIG_PROOF_WHY="[${rp_unpinned% }] run code outside the $RIG runtime checkout ($RUNTIME_DIR) or the helper could not tell which clone they run, so a start time read against that checkout's reflog proves nothing about them (they stay blockers; not locked-cosmetic either)"
        fi
        [ -z "$rp_blockers" ] || RIG_PROOF_WHY="${RIG_PROOF_WHY:+$RIG_PROOF_WHY; }[${rp_blockers% }] neither proven by process start time nor locked-cosmetic this cycle (unknown counts as not fresh)"
      elif [ "$rp_bad_order" = "1" ]; then
        RIG_PROOF_WHY="the proofs do not lie on one line of history"
      else
        rp_target="${rp_oldest:-$POST_DEPLOY_SHA}"
        if [ "$(pd_commit_state "$rp_target")" != "ok" ]; then
          RIG_PROOF_WHY="$rp_target is not a commit reachable from $POST_DEPLOY_SHA"
        elif [ "$rp_target" = "$DAEMON_REFRESH_PRE_SHA" ] \
             || ! git -C "$RUNTIME_DIR" merge-base --is-ancestor "$DAEMON_REFRESH_PRE_SHA" "$rp_target" >/dev/null 2>&1; then
          RIG_PROOF_WHY="the oldest proof (${rp_target:0:9}, held by [${rp_oldest_by% }]) is not past the current marker (${DAEMON_REFRESH_PRE_SHA:0:9})"
        elif printf '%s\n' "$rp_target" > "$DAEMON_REFRESH_BASELINE_FILE" 2>/dev/null; then
          # say what actually moved it: "process proof" only when some daemon WAS proven by
          # start time — a marker that moved on the locked-cosmetic excuse alone is evidence
          # (a call-graph read), not proof, and the line must not claim more than that.
          if [ -n "${rp_proven// /}" ]; then
            log "Daemon refresh: rig-wide baseline marker for $RIG advanced ${DAEMON_REFRESH_PRE_SHA:0:9} -> ${rp_target:0:9} by process proof (ga-8hfols). Proven by start time against the checkout reflog: [${rp_proven% }]; locked-cosmetic, not blocking: [${rp_excused% }]. Every other daemon was clean this cycle."
          else
            log "Daemon refresh: rig-wide baseline marker for $RIG advanced ${DAEMON_REFRESH_PRE_SHA:0:9} -> ${rp_target:0:9} by locked-cosmetic evidence alone (ga-8hfols) — no daemon was proven by start time. Locked and with no call-graph path to a symbol this window changed (evidence, not proof): [${rp_excused% }]. Every other daemon was clean this cycle."
          fi
        else
          warn "could not persist daemon-refresh baseline for rig $RIG at $DAEMON_REFRESH_BASELINE_FILE (non-fatal; next sweep falls back to its own pre-pull HEAD)"
        fi
      fi
    fi
    [ -z "$RIG_PROOF_WHY" ] || log "Daemon refresh: rig-wide baseline marker for $RIG NOT advanced by process proof (ga-8hfols): $RIG_PROOF_WHY."
  fi
  case "$REFRESH_VERDICT" in
    OK|SKIPPED)
      if [ -n "${REFRESH_RESTARTED// /}" ]; then
        log "Refreshed + verified live: $REFRESH_RESTARTED"
      fi
      # ga-gokm6: this deploy's code is now confirmed examined (checked-and-
      # clean, or genuinely nothing changed since the LAST marker — never
      # "this iteration's own pull happened to be a no-op"). Advance the
      # per-rig marker so the NEXT sweep's baseline starts here, not at
      # whatever this iteration's own pre-pull HEAD was. Skip on DRY_RUN
      # (no side effects) and when POST_DEPLOY_SHA is unknown (non-git
      # runtime — nothing to persist).
      if [ "$DRY_RUN" != "1" ] && [ -n "$POST_DEPLOY_SHA" ]; then
        printf '%s\n' "$POST_DEPLOY_SHA" > "$DAEMON_REFRESH_BASELINE_FILE" 2>/dev/null \
          || warn "could not persist daemon-refresh baseline for rig $RIG at $DAEMON_REFRESH_BASELINE_FILE (non-fatal; next sweep falls back to its own pre-pull HEAD)"
      fi
      # ga-e883p2c: the helper says OK (probe clean) or SKIPPED (not applicable —
      # no verdict about staleness either way) — in both cases there is no open
      # guarded restart to remind about, so forget the last "persists" nudge: the
      # same actionable set recurring later is announced, not matched against a
      # stale record. No record → rm -f is a no-op (nothing to forget); the removal
      # failing → warn, and the record stays, so that set can stay suppressed until
      # the reminder interval (visible, never silent).
      if [ "$DRY_RUN" != "1" ]; then
        rm -f "$GC_CITY/.gc/runtime/daemon-refresh-baseline/nudge-fingerprint/$RIG.txt" 2>/dev/null \
          || warn "could not clear nudge-fingerprint for rig $RIG (non-fatal; an identical actionable set may stay suppressed until the reminder interval)"
      fi
      ;;
    *)
      # ga-49fwiw: for NEEDS_GUARDED_RESTART specifically, THIS_PULL_STRUCTURALLY_
      # INERT alone is too coarse a filter — it only answers "does this bead's own
      # merge reach ANY live daemon", not "is any daemon it reaches among the ones
      # CURRENTLY still stuck in the wide-window GUARDED list". wa-a7tca's own
      # merge reached exactly one live daemon (com.whatsapp.demand-dashboard,
      # already restarted+verified 9min post-merge), so THIS_PULL_STRUCTURALLY_
      # INERT="0" (it IS reachable) — yet the whole delivery was held for ~6h on
      # account of 52 OTHER sensitive daemons stuck in the wide window for
      # unrelated reasons (no drain path, nobody restarts them every deploy).
      # Same fix shape as ga-xz3ypu (JOB_NOT_INSTALLED): attribute by
      # intersecting the CURRENT guarded set with what this bead's own merge
      # actually reaches ($MERGE_OWN_AFFECTED, already computed above) — no
      # new infrastructure, matches invariant (a).
      #
      # ga-87solq: intersect against REFRESH_GUARDED_OWN, not the full
      # REFRESH_GUARDED. A daemon this bead's delta only reaches via
      # transitively-changed imports (closure-only) is exactly the "known
      # noise" class REFRESH_ACTION's own CLOSURE-ONLY text already
      # disclaims below — it was never safe to treat as proof this bead
      # caused it, so it should never have been able to block exoneration
      # either. MERGE_OWN_AFFECTED itself is deliberately left as the raw,
      # unnarrowed reach (not similarly split into own/closure-only) —
      # conservative on purpose: this bead's own contribution being "closure-
      # only" toward a genuinely-own-file-stuck daemon does not prove this
      # bead is blameless for it, only the reverse (an own-file-stuck daemon
      # this bead cannot even closure-reach) does.
      NEEDS_GUARDED_RESTART_UNATTRIBUTED=0
      # ga-8i2nds: what the bead-scoped freshness re-probe concluded, so the
      # release branch and the halt builder below can each say which evidence
      # they rest on ("none" = it never ran for this story). Reset per story
      # for the usual sweep-loop leakage reason.
      BEAD_REPROBE_STATE="none"
      # ga-c3oyk6: the re-probe's own proof tier when (and only when) it came
      # back "clean" — what lets a release override the WIDE window's
      # PROOF=not_verified for THIS story (see the release branch below).
      BEAD_REPROBE_PROOF=""
      UNATTRIBUTED_ADVANCES_MARKER=0
      MERGE_OWN_WIDE_OVERLAP=""
      MERGE_OWN_FRESH_OUT=""
      MERGE_OWN_FRESH_VERDICT_LINE=""
      MERGE_OWN_FRESH_GUARDED_LINE=""
      MERGE_OWN_FRESH_PROOF=""
      MERGE_OWN_ARRIVAL_EPOCH=""
      MERGE_OWN_REPROBE_EPOCH=""
      MERGE_OWN_LIVE_STALE=""
      # ga-j3lh6p: what the helper proved about the still-stale set, reset per
      # story for the same sweep-loop leakage reason as the vars above. All empty
      # = "no split was made", which is exactly what an older helper gets.
      MERGE_OWN_FRESH_COSMETIC_LINE=""
      MERGE_OWN_FRESH_COSMETIC=""
      MERGE_OWN_ACTIONABLE_STALE=""
      MERGE_OWN_LOCKED_COSMETIC_STALE=""
      # ga-xrn8ni: a human-attested twin of MERGE_OWN_LOCKED_COSMETIC_STALE
      # above, reset per story for the same sweep-loop leakage reason.
      MERGE_OWN_HUMAN_CONFIRMED_STALE=""
      # ga-65o94h: the still-stale labels the helper classified CLOSURE-ONLY and
      # SYMBOL-NO-EVIDENCE (and neither own-file-changed nor symbol-confirmed).
      # The *_LINE vars keep the line itself, so "the helper printed nothing"
      # stays distinguishable from "the helper printed an empty list". All reset
      # per story for the same sweep-loop leakage reason as the vars above.
      MERGE_OWN_CLOSURE_COSMETIC_STALE=""
      MERGE_OWN_FRESH_OWN_LINE=""
      MERGE_OWN_FRESH_OWN=""
      MERGE_OWN_FRESH_CLOSURE_LINE=""
      MERGE_OWN_FRESH_CLOSURE=""
      MERGE_OWN_FRESH_CONFIRMED_LINE=""
      MERGE_OWN_FRESH_CONFIRMED=""
      MERGE_OWN_FRESH_NOEVID_LINE=""
      MERGE_OWN_FRESH_NOEVID=""
      MERGE_OWN_FRESH_NOTCOMP_LINE=""
      MERGE_OWN_FRESH_NOTCOMP=""
      if [ "$REFRESH_VERDICT" = "NEEDS_GUARDED_RESTART" ] \
         && [ "$THIS_PULL_STRUCTURALLY_INERT" = "0" ] \
         && [ -n "${MERGE_OWN_AFFECTED// /}" ]; then
        # ga-8i2nds: this branch used to run ONLY when the wide guarded set did
        # NOT overlap this bead's own reach — an overlap was taken as proof the
        # bead's daemon is stale and went straight to the hold. The wide sweep
        # does not measure that: daemon-refresh.sh's already_fresh() compares a
        # daemon's process start against the commit time of the wide window's
        # TIP (POST_DEPLOY_SHA), so a daemon restarted AFTER this bead's merge
        # but BEFORE some later, unrelated commit is reported stale for a
        # change it already runs. Measured live 2026-09-19 (rig baseline ~7h
        # behind): com.whatsapp.ficha360, restarted 08:25:07, was flagged for
        # wa-catpm — merge committed 08:08:44, in the runtime checkout from
        # 08:22:59, and its own diff really did touch ficha360 — so wa-catpm
        # was held; a read-only re-probe of that merge against the live
        # processes came back VERDICT=OK, all 5 reached daemons already fresh.
        # (wa-ben95, held for the same ficha360 flag, is a REAL hold: the same
        # re-probe finds com.whatsapp.clientes-dashboard older than its merge —
        # which is exactly why the re-probe decides, not the wide flag.)
        # The question a hold has to answer is "does a daemon THIS merge
        # reaches still run code older than THIS merge", and this re-probe
        # answers exactly that, overlap or not — so it decides in both cases,
        # and ITS stale list (never the wide list) is what a hold reports.
        # The overlap only changes what a release does with the rig-wide
        # marker (see the release branch below).
        #
        # Known tolerance (inherited from ga-g63ejg, not introduced here):
        # "fresh" is pid-start > the merge COMMIT's time, a LOWER bound on when
        # the code reached the runtime checkout (wa-catpm: 14min later). A
        # daemon restarted inside that gap would read fresh while still running
        # pre-merge code. Closing it means flooring the reference at the
        # checkout-arrival time inside daemon-refresh.sh — a separate change.
        MERGE_OWN_WIDE_OVERLAP="$(comm -12 \
              <(echo "$REFRESH_GUARDED_OWN" | tr ' ' '\n' | grep -v '^$' | sort -u) \
              <(echo "$MERGE_OWN_AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u) \
              | tr '\n' ' ' | sed 's/ $//')"
        # ga-g63ejg: an empty intersection with REFRESH_GUARDED_OWN only proves
        # this bead's own affected daemon(s) are off the WIDE sweep's radar —
        # never that they are actually fresh. The wide sweep's own [PRE,POST]
        # window can advance past this bead's merge without the daemon it
        # touches ever being independently re-examined or restarted (e.g. an
        # EARLIER bead's own unattributed branch, right below, moves the
        # rig-wide marker straight to ITS OWN POST_DEPLOY_SHA regardless of
        # what other files landed in the same range) — so a daemon whose only
        # changed file was THIS bead's own merge can permanently drop off
        # REFRESH_GUARDED_OWN without ever being confirmed fresh. Live: wa-
        # xn0w0 was closed story:done while com.whatsapp.map-viewer was still
        # confirmed serving the pre-merge JS bundle 7min after this exact
        # branch logged "not holding this delivery for it" and exonerated.
        #
        # Re-probe this bead's own AFFECTED set directly: force every label in
        # it through daemon-refresh.sh's SENSITIVE already_fresh() check
        # (pid-start-epoch vs. this bead's own commit, $MERGE_SHA) regardless
        # of the rig's real sensitive/safe classification. A SAFE daemon's
        # normal DRY_RUN=1 path never runs this check (it always reports
        # WOULD_RESTART — real-restart semantics don't need to know whether a
        # restart is actually needed, since kickstarting a SAFE daemon for
        # real is harmless either way), which is exactly why the ORIGINAL
        # MERGE_OWN_OUT probe above cannot answer "is it stale RIGHT NOW" for
        # one. Same DRY_RUN=1 contract as MERGE_OWN_OUT — never kickstarts or
        # drains anything for real, a pure live-process snapshot check.
        # ga-c3oyk6: the re-probe's "verified" bar is pid-start > DEPLOY_EPOCH —
        # this iteration's start. On a RETRY that bar is later than the moment
        # the merge really reached the runtime, so a daemon the operator
        # restarted in between (the normal hold -> restart -> retry flow) could
        # only ever score the weaker commit-time correlation tier, and the
        # release below then inherited the WIDE window's PROOF=not_verified
        # (Step 8: delivery:daemon-unverified, "may still be dormant") with the
        # bead-scoped probe having just answered VERDICT=OK still-stale=[]
        # (wa-0n0bj, 2026-09-20). Floor the probe at the merge's arrival in the
        # runtime checkout instead. That does make "verified" reachable for a
        # daemon started between the arrival and DEPLOY_EPOCH — the intent: it
        # started after the code was in the checkout, and DEPLOY_EPOCH was only
        # ever a conservative upper bound on that moment. It never goes below
        # the arrival, and only ever LOWERS the floor: a later or unprovable
        # arrival keeps DEPLOY_EPOCH, and a respawn between the merge's commit
        # time and its arrival (old code still checked out) stays not_verified.
        MERGE_OWN_ARRIVAL_EPOCH="$(runtime_arrival_epoch "$RUNTIME_DIR" "$MERGE_SHA" || true)"
        MERGE_OWN_REPROBE_EPOCH="$DEPLOY_EPOCH"
        case "$MERGE_OWN_ARRIVAL_EPOCH" in
          ''|*[!0-9]*) MERGE_OWN_ARRIVAL_EPOCH="" ;;
          *)
            if [ "$MERGE_OWN_ARRIVAL_EPOCH" -lt "$DEPLOY_EPOCH" ]; then
              MERGE_OWN_REPROBE_EPOCH="$MERGE_OWN_ARRIVAL_EPOCH"
            fi
            ;;
        esac
        # ga-hm8i53s: same budget and same kept exit code as the per-story probe
        # above — 6 of the 41 unreadable probes measured on 29/10 were THIS call
        # expiring at 180s, and `|| true` made them look like a garbled answer.
        MERGE_OWN_FRESH_RC=0
        MERGE_OWN_FRESH_T0=$(date +%s)
        MERGE_OWN_FRESH_OUT=$(RUNTIME_DIR="$RUNTIME_DIR" \
          PRE_DEPLOY_SHA="$MERGE_OWN_BASE_SHA" POST_DEPLOY_SHA="$MERGE_SHA" \
          DEPLOY_EPOCH="$MERGE_OWN_REPROBE_EPOCH" \
          SENSITIVE_DAEMONS="$SENSITIVE_DAEMONS $MERGE_OWN_AFFECTED" \
          EXTRA_RUNTIME_ROOTS="$EXTRA_RUNTIME_ROOTS" \
          DRY_RUN=1 \
          timeout "$PROBE_TIMEOUT_S" bash "$REFRESH_HELPER" 2>/dev/null) || MERGE_OWN_FRESH_RC=$?
        MERGE_OWN_FRESH_SECS=$(( $(date +%s) - MERGE_OWN_FRESH_T0 ))
        MERGE_OWN_FRESH_VERDICT_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^VERDICT=' | head -1 || true)
        refresh_probe_classify "$MERGE_OWN_FRESH_VERDICT_LINE" "$MERGE_OWN_FRESH_RC" "$MERGE_OWN_FRESH_SECS"
        MERGE_OWN_FRESH_STATE="$PROBE_STATE"; MERGE_OWN_FRESH_WHY="$PROBE_WHY"
        if [ "$MERGE_OWN_FRESH_STATE" != "ok" ]; then
          # A re-probe that did not answer (timeout rc 124, killed rc >= 128,
          # crashed, silent) has said nothing we trust — same rule as the
          # per-story probe above. The "clean" test below already needs a
          # GUARDED= line next to VERDICT=OK, which covers a kill between the
          # two; it does NOT cover a kill AFTER both (the two lines are all it
          # reads), where a cut-off "VERDICT=OK + empty GUARDED=" would release
          # the delivery with the rest of the answer (PROOF=, the GUARDED_*
          # splits) never delivered. Dropping the output makes the rule the
          # same for every field instead of relying on which line the kill
          # happened to land before.
          MERGE_OWN_FRESH_OUT=""; MERGE_OWN_FRESH_VERDICT_LINE=""
        fi
        # ga-8i2nds (third-state audit): keep the GUARDED= LINE itself, not only
        # its value. A verdict with NO GUARDED= line at all is "the re-probe did
        # not say", and must not read as "GUARDED is empty, nothing is stale".
        # daemon-refresh.sh's emit() prints VERDICT= first and GUARDED= some
        # fifteen lines later, so a truncated/partial output is exactly this
        # shape — and an overlap used to force a hold before this read decided
        # anything, so the release it can now cause has to rest on positive
        # evidence.
        MERGE_OWN_FRESH_GUARDED_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED=' | head -1 || true)
        MERGE_OWN_LIVE_STALE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED=' | head -1 | sed 's/^GUARDED=//' || true)
        # ga-c3oyk6: the probe's OWN proof tier ("verified" only when every reached
        # daemon's pid-start cleared the floor above). Absent line = "did not say".
        MERGE_OWN_FRESH_PROOF=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^PROOF=' | head -1 | sed 's/^PROOF=//' || true)
        # ga-j3lh6p: the still-stale labels daemon-refresh.sh proved BOTH locked
        # against automation (restart_policy.yaml notify_only_locked) AND cleanly
        # without a call-graph path to any symbol this merge's own delta changed
        # (its header point 19). Keep the LINE, not only its value: a helper that
        # predates the field prints none, and "did not say" must never be read as
        # an answer in either direction — here it simply means no split is made.
        MERGE_OWN_FRESH_COSMETIC_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_LOCKED_COSMETIC=' | head -1 || true)
        MERGE_OWN_FRESH_COSMETIC=$(echo "$MERGE_OWN_FRESH_COSMETIC_LINE" | sed 's/^GUARDED_LOCKED_COSMETIC=//')
        # ga-65o94h: the helper's own per-daemon classification of the still-stale
        # set (daemon-refresh.sh header points 16 and 17). Until now this script
        # only PRINTED these fields in the halt body and never decided on them,
        # so a daemon that merely had a changed file in its import closure held
        # story:done exactly like one whose entrypoint changed (04/10: wa-l3ff6z,
        # wa-hb6h5b, wa-i0e7rd, ~10-20 min of Mayor each). As with the field
        # above, keep the LINE as well as its value: a line the helper did not
        # print is "did not say", and the split below needs ALL of them printed
        # before it will excuse anything.
        MERGE_OWN_FRESH_OWN_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_OWN=' | head -1 || true)
        MERGE_OWN_FRESH_OWN=$(echo "$MERGE_OWN_FRESH_OWN_LINE" | sed 's/^GUARDED_OWN=//')
        MERGE_OWN_FRESH_CLOSURE_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_CLOSURE_ONLY=' | head -1 || true)
        MERGE_OWN_FRESH_CLOSURE=$(echo "$MERGE_OWN_FRESH_CLOSURE_LINE" | sed 's/^GUARDED_CLOSURE_ONLY=//')
        MERGE_OWN_FRESH_CONFIRMED_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_SYMBOL_CONFIRMED=' | head -1 || true)
        MERGE_OWN_FRESH_CONFIRMED=$(echo "$MERGE_OWN_FRESH_CONFIRMED_LINE" | sed 's/^GUARDED_SYMBOL_CONFIRMED=//')
        MERGE_OWN_FRESH_NOEVID_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_SYMBOL_NO_EVIDENCE=' | head -1 || true)
        MERGE_OWN_FRESH_NOEVID=$(echo "$MERGE_OWN_FRESH_NOEVID_LINE" | sed 's/^GUARDED_SYMBOL_NO_EVIDENCE=//')
        MERGE_OWN_FRESH_NOTCOMP_LINE=$(echo "$MERGE_OWN_FRESH_OUT" | grep '^GUARDED_SYMBOL_NOT_COMPUTED=' | head -1 || true)
        MERGE_OWN_FRESH_NOTCOMP=$(echo "$MERGE_OWN_FRESH_NOTCOMP_LINE" | sed 's/^GUARDED_SYMBOL_NOT_COMPUTED=//')
        # ga-hm8i53s: "still-stale=[]" means the re-probe ANSWERED and nothing is
        # stale; a re-probe that did not answer prints "?" (same rule as the
        # per-story probe line).
        _mo_show_stale="$MERGE_OWN_LIVE_STALE"
        [ "$MERGE_OWN_FRESH_STATE" = "ok" ] || _mo_show_stale="?"
        log "Freshness re-probe for $STORY_ID's own affected daemon(s) [$MERGE_OWN_AFFECTED] (forced through the SENSITIVE already_fresh() check): ${MERGE_OWN_FRESH_VERDICT_LINE:-<no answer: ${MERGE_OWN_FRESH_WHY:-probe state $MERGE_OWN_FRESH_STATE}>} still-stale=[$_mo_show_stale] proof=${MERGE_OWN_FRESH_PROOF:-none} probe=$MERGE_OWN_FRESH_STATE rc=$MERGE_OWN_FRESH_RC elapsed=${MERGE_OWN_FRESH_SECS}s budget=${PROBE_TIMEOUT_S}s (freshness floor $MERGE_OWN_REPROBE_EPOCH: merge arrived in the runtime at ${MERGE_OWN_ARRIVAL_EPOCH:-unknown}, this deploy started $DEPLOY_EPOCH)."
        # Three states, and only the first one releases:
        #   clean       — the re-probe printed BOTH a VERDICT= and a GUARDED= line,
        #                 the verdict is exactly VERDICT=OK, and GUARDED is empty:
        #                 positive evidence nothing this merge reaches is stale.
        #                 In this mode (DRY_RUN=1, every reached label forced
        #                 through the SENSITIVE already_fresh() check) the helper
        #                 has exactly two healthy outputs: VERDICT=OK over an empty
        #                 GUARDED (all fresh) and VERDICT=NEEDS_GUARDED_RESTART
        #                 over a named list (some stale). Every OTHER verdict —
        #                 JOB_NOT_INSTALLED (a scheduled job this delivery ships
        #                 never ran: the wa-s5fux incident, held by every other
        #                 read of this verdict in this file), VERIFY_FAILED,
        #                 SKIPPED — leaves GUARDED empty too, and that emptiness
        #                 is NOT evidence of freshness.
        #   stale       — it NAMED the still-stale daemons (GUARDED non-empty).
        #   unparseable — anything else: no VERDICT, no GUARDED= line, a verdict
        #                 other than OK over an empty list, or a
        #                 NEEDS_GUARDED_RESTART that contradicts its own empty
        #                 list. "The re-probe did not say" — held, never read as
        #                 fresh.
        if [ "$MERGE_OWN_FRESH_VERDICT_LINE" = "VERDICT=OK" ] \
           && [ -n "$MERGE_OWN_FRESH_GUARDED_LINE" ] \
           && [ -z "${MERGE_OWN_LIVE_STALE// /}" ]; then
          NEEDS_GUARDED_RESTART_UNATTRIBUTED=1
          BEAD_REPROBE_STATE="clean"
          BEAD_REPROBE_PROOF="$MERGE_OWN_FRESH_PROOF"
          # Only the pre-existing exoneration (no overlap with the wide guarded
          # set, ga-49fwiw invariant c) advances the rig-wide marker. An
          # overlap-exoneration (ga-8i2nds) must NOT: the marker is the PRE of
          # every later wide window, so moving it to POST_DEPLOY_SHA drops any
          # still-pending sibling's merge out of its own next window — that
          # sibling's wide verdict then reads SKIPPED/OK on an empty range and
          # its own stale daemons are never looked at again. This branch's
          # evidence is about THIS merge only, so it releases THIS story only.
          if [ -z "$MERGE_OWN_WIDE_OVERLAP" ]; then
            UNATTRIBUTED_ADVANCES_MARKER=1
          fi
        elif [ -n "$MERGE_OWN_FRESH_VERDICT_LINE" ] && [ -n "${MERGE_OWN_LIVE_STALE// /}" ]; then
          BEAD_REPROBE_STATE="stale"
          # ga-j3lh6p: split the still-stale set into what a human / guarded
          # restart can act on and what daemon-refresh.sh proved LOCKED against
          # every automation AND without a call-graph path to any symbol this
          # merge changed — staleness that is cosmetic and can never self-heal
          # (wa-z66jb, wa-ho1ol 20/09: held forever, closed by hand each time).
          # Eligibility is deliberately narrow, and every "no" defaults to the
          # hold this file has always made:
          #   - only a re-probe verdict of EXACTLY NEEDS_GUARDED_RESTART: a
          #     JOB_NOT_INSTALLED that also lists a guarded label is a job that
          #     never ran, and no symbol split can excuse that;
          #   - only when the helper printed the GUARDED_LOCKED_COSMETIC line at
          #     all (an older helper gets no split — absent != empty);
          #   - positive membership per label: a stale label the helper did not
          #     NAME stays actionable. An empty line names nothing, so nothing is
          #     excused; a name that is not stale excuses nothing.
          # A locked daemon whose symbol IS reached (SYMBOL-CONFIRMED), was never
          # computed, or was flagged by a partial analysis is never named by the
          # helper, so it can never reach this split: this is NOT "ignore
          # notify_only_locked".
          MERGE_OWN_ACTIONABLE_STALE="$MERGE_OWN_LIVE_STALE"
          if [ "$MERGE_OWN_FRESH_VERDICT_LINE" = "VERDICT=NEEDS_GUARDED_RESTART" ] \
             && [ -n "$MERGE_OWN_FRESH_COSMETIC_LINE" ]; then
            MERGE_OWN_ACTIONABLE_STALE=""
            for _sl in $MERGE_OWN_LIVE_STALE; do
              case " $MERGE_OWN_FRESH_COSMETIC " in
                *" $_sl "*) MERGE_OWN_LOCKED_COSMETIC_STALE="$MERGE_OWN_LOCKED_COSMETIC_STALE $_sl" ;;
                *)          MERGE_OWN_ACTIONABLE_STALE="$MERGE_OWN_ACTIONABLE_STALE $_sl" ;;
              esac
            done
            MERGE_OWN_ACTIONABLE_STALE="$(echo "$MERGE_OWN_ACTIONABLE_STALE" | tr -s ' ' | sed 's/^ //; s/ $//')"
            MERGE_OWN_LOCKED_COSMETIC_STALE="$(echo "$MERGE_OWN_LOCKED_COSMETIC_STALE" | tr -s ' ' | sed 's/^ //; s/ $//')"
            if [ -z "${MERGE_OWN_ACTIONABLE_STALE// /}" ]; then
              BEAD_REPROBE_STATE="locked-cosmetic"
            fi
          fi
          # ga-65o94h: a daemon that is merely CLOSURE-ONLY (a changed file sits in
          # its import closure; its own entrypoint/template did not change) and
          # that the call-graph analysis cleanly found NO path from to any symbol
          # this merge changed is not "dormant merged code" — holding story:done
          # for it cost ~10-20 min of Mayor each time (04/10: wa-l3ff6z, wa-hb6h5b,
          # wa-i0e7rd), and nobody needed to restart it. Excused here, recorded on
          # the bead, with its own proof tier (the daemon is NOT notify_only_locked,
          # so symbol_unreachable_locked would claim something never checked).
          # Eligibility is as narrow as the locked-cosmetic one, and every "no"
          # defaults to the hold this file has always made:
          #   - only a re-probe verdict of EXACTLY NEEDS_GUARDED_RESTART;
          #   - only when the helper printed ALL FIVE classification lines
          #     (OWN, CLOSURE_ONLY, SYMBOL_CONFIRMED, SYMBOL_NO_EVIDENCE,
          #     SYMBOL_NOT_COMPUTED) AND the GUARDED_LOCKED_COSMETIC line it prints
          #     right after them. An older helper, or a truncated output, gets no
          #     split: absent != empty, and a missing OWN line cannot rule out
          #     OWN-FILE-CHANGED. The trailing line is there because the last
          #     classification line (NOT_COMPUTED) is the one a helper killed
          #     mid-print could leave cut short, and a label missing from a cut-off
          #     list would read as "computed"; seeing the line that FOLLOWS it
          #     proves the earlier ones were printed whole;
          #   - positive membership per label, in BOTH CLOSURE_ONLY and
          #     SYMBOL_NO_EVIDENCE. A stale label the helper did not NAME stays
          #     actionable;
          #   - and in NONE of OWN (its own entrypoint/template changed: symbol
          #     analysis never excuses that), SYMBOL_CONFIRMED (the call graph
          #     reaches a changed symbol) or SYMBOL_NOT_COMPUTED (the calculator
          #     timed out, crashed, or had no entrypoint: an unanswered question is
          #     never a negative answer).
          # What this does NOT do: it does not look inside SYMBOL_CONFIRMED. The
          # calculator confirms a daemon that merely instantiates a class which
          # gained an additive method (wa-hb6h5b's classification_database.py);
          # that is a false positive in the rig's own compute_symbol_reachability.py
          # and must be fixed there. Until it is, a human can still excuse such a
          # daemon with the delivery:symbol-confirmed-unreachable label below.
          # This deliberately supersedes the restraint ga-xrn8ni's T4 used to assert
          # (an unlocked SENSITIVE daemon with NO_EVIDENCE and no human label stayed
          # held): ga-65o94h asks for exactly that release.
          if [ "$MERGE_OWN_FRESH_VERDICT_LINE" = "VERDICT=NEEDS_GUARDED_RESTART" ] \
             && [ -n "${MERGE_OWN_ACTIONABLE_STALE// /}" ] \
             && [ -n "$MERGE_OWN_FRESH_OWN_LINE" ] \
             && [ -n "$MERGE_OWN_FRESH_CLOSURE_LINE" ] \
             && [ -n "$MERGE_OWN_FRESH_CONFIRMED_LINE" ] \
             && [ -n "$MERGE_OWN_FRESH_NOEVID_LINE" ] \
             && [ -n "$MERGE_OWN_FRESH_NOTCOMP_LINE" ] \
             && [ -n "$MERGE_OWN_FRESH_COSMETIC_LINE" ]; then
            _65o94h_remaining=""
            for _sl in $MERGE_OWN_ACTIONABLE_STALE; do
              _65o94h_closure=0; _65o94h_noevid=0; _65o94h_blocked=0
              case " $MERGE_OWN_FRESH_CLOSURE " in *" $_sl "*) _65o94h_closure=1 ;; esac
              case " $MERGE_OWN_FRESH_NOEVID " in *" $_sl "*) _65o94h_noevid=1 ;; esac
              case " $MERGE_OWN_FRESH_OWN $MERGE_OWN_FRESH_CONFIRMED $MERGE_OWN_FRESH_NOTCOMP " in *" $_sl "*) _65o94h_blocked=1 ;; esac
              if [ "$_65o94h_closure" = "1" ] && [ "$_65o94h_noevid" = "1" ] && [ "$_65o94h_blocked" = "0" ]; then
                MERGE_OWN_CLOSURE_COSMETIC_STALE="$MERGE_OWN_CLOSURE_COSMETIC_STALE $_sl"
              else
                _65o94h_remaining="$_65o94h_remaining $_sl"
              fi
            done
            MERGE_OWN_ACTIONABLE_STALE="$(echo "$_65o94h_remaining" | tr -s ' ' | sed 's/^ //; s/ $//')"
            MERGE_OWN_CLOSURE_COSMETIC_STALE="$(echo "$MERGE_OWN_CLOSURE_COSMETIC_STALE" | tr -s ' ' | sed 's/^ //; s/ $//')"
            if [ -z "${MERGE_OWN_ACTIONABLE_STALE// /}" ] && [ -n "${MERGE_OWN_CLOSURE_COSMETIC_STALE// /}" ]; then
              BEAD_REPROBE_STATE="closure-cosmetic"
            fi
          fi
          # ga-xrn8ni: a SENSITIVE daemon that is NOT notify_only_locked in
          # restart_policy.yaml never reaches the split above (it stays in
          # MERGE_OWN_ACTIONABLE_STALE no matter what its symbol evidence
          # says), so a confirmed-zero-caller daemon on that path held
          # forever with no escape (wa-8yfoi: 3 independent ~90-minute
          # re-flags of a hand-cleared delivery:failed, because
          # delivery:deploy-pending re-arms story:approved and the next
          # sweep re-derives the identical verdict from scratch — closing
          # the bead manually does not stick either). Mirror the
          # locked-cosmetic eligibility discipline on a DIFFERENT evidence
          # source: a label a human wrote on THIS bead, naming BOTH this
          # exact merge commit and the specific still-stale daemon.
          # Positive membership only, same fail-closed default as
          # everywhere else in this file: a label for a different sha (a
          # confirmation the merge has since invalidated) or a different
          # daemon excuses nothing, and a daemon with no label at all stays
          # actionable. $STORY_LABELS is the Step-1 snapshot (ga-rugqks) —
          # same staleness tolerance already accepted for story:done et al
          # at that same snapshot a few hundred lines up: a label added
          # mid-sweep is picked up next cycle, never a correctness issue,
          # only ever fail-closed. ${STORY_LABELS:-} (not a bare read): this
          # is the first read of the var inside the Step 5b block, and every
          # existing Step 5b unit test extracts that block standalone under
          # this file's own `set -euo pipefail` without ever declaring it —
          # unset must default to "no labels", exactly like empty, not abort.
          if [ -n "${MERGE_OWN_ACTIONABLE_STALE// /}" ]; then
            _xrn8ni_remaining=""
            for _sl in $MERGE_OWN_ACTIONABLE_STALE; do
              case ",${STORY_LABELS:-}," in
                *",delivery:symbol-confirmed-unreachable:${MERGE_SHA}:${_sl},"*)
                  MERGE_OWN_HUMAN_CONFIRMED_STALE="$MERGE_OWN_HUMAN_CONFIRMED_STALE $_sl" ;;
                *) _xrn8ni_remaining="$_xrn8ni_remaining $_sl" ;;
              esac
            done
            MERGE_OWN_ACTIONABLE_STALE="$(echo "$_xrn8ni_remaining" | tr -s ' ' | sed 's/^ //; s/ $//')"
            MERGE_OWN_HUMAN_CONFIRMED_STALE="$(echo "$MERGE_OWN_HUMAN_CONFIRMED_STALE" | tr -s ' ' | sed 's/^ //; s/ $//')"
            if [ -z "${MERGE_OWN_ACTIONABLE_STALE// /}" ] && [ "$BEAD_REPROBE_STATE" != "locked-cosmetic" ]; then
              BEAD_REPROBE_STATE="human-confirmed"
            fi
          fi
          if [ "$BEAD_REPROBE_STATE" = "locked-cosmetic" ]; then
            log "Daemon refresh verdict=$REFRESH_VERDICT — $STORY_ID's own merge reaches [$MERGE_OWN_AFFECTED]; the freshness re-probe confirms [$MERGE_OWN_LIVE_STALE] still run code older than the merge commit ($MERGE_SHA), but EVERY one of them is notify_only_locked (no automation may restart it) AND has no call-graph path to any symbol this merge changed ($MERGE_OWN_BASE_SHA..$MERGE_SHA) — cosmetic staleness that can never self-heal; NOT holding this delivery for it (ga-j3lh6p; wide-window overlap: [${MERGE_OWN_WIDE_OVERLAP:-none}])."
          elif [ "$BEAD_REPROBE_STATE" = "closure-cosmetic" ]; then
            log "Daemon refresh verdict=$REFRESH_VERDICT — $STORY_ID's own merge reaches [$MERGE_OWN_AFFECTED]; the freshness re-probe confirms [$MERGE_OWN_LIVE_STALE] still run code older than the merge commit ($MERGE_SHA), but EVERY one of them is closure-only (a changed file sits in its import closure; its own entrypoint/template did not change) AND has no call-graph path to any symbol this merge changed ($MERGE_OWN_BASE_SHA..$MERGE_SHA) — closure-only [${MERGE_OWN_CLOSURE_COSMETIC_STALE:-none}], locked-cosmetic [${MERGE_OWN_LOCKED_COSMETIC_STALE:-none}]; NOT holding this delivery for it (ga-65o94h; wide-window overlap: [${MERGE_OWN_WIDE_OVERLAP:-none}])."
          elif [ "$BEAD_REPROBE_STATE" = "human-confirmed" ]; then
            log "Daemon refresh verdict=$REFRESH_VERDICT — $STORY_ID's own merge reaches [$MERGE_OWN_AFFECTED]; the freshness re-probe confirms [$MERGE_OWN_LIVE_STALE] still run code older than the merge commit ($MERGE_SHA), but every one of them is excused either as notify_only_locked+no-evidence (locked-cosmetic: [${MERGE_OWN_LOCKED_COSMETIC_STALE:-none}]), as closure-only+no-evidence (closure-only: [${MERGE_OWN_CLOSURE_COSMETIC_STALE:-none}]) or via a human-attested delivery:symbol-confirmed-unreachable:$MERGE_SHA:<daemon> label naming this exact merge commit (human-confirmed: [$MERGE_OWN_HUMAN_CONFIRMED_STALE]) — NOT holding this delivery for it (ga-xrn8ni; wide-window overlap: [${MERGE_OWN_WIDE_OVERLAP:-none}])."
          else
            log "Daemon refresh verdict=$REFRESH_VERDICT — $STORY_ID's own merge reaches [$MERGE_OWN_AFFECTED]; the freshness re-probe confirms [$MERGE_OWN_LIVE_STALE] still run code older than the merge commit ($MERGE_SHA) — holding this delivery for exactly those (wide-window overlap: [${MERGE_OWN_WIDE_OVERLAP:-none}])."
          fi
        else
          BEAD_REPROBE_STATE="unparseable"
          # Third state (unparseable re-probe: no VERDICT= line at all,
          # crash/timeout, no GUARDED= line, a verdict other than OK over an
          # empty list, or a NEEDS_GUARDED_RESTART that contradicts its own
          # empty list) is deliberately NOT treated as fresh — same
          # fail-closed default this file uses everywhere else for "can't
          # tell" (verify-before-completion's own rule: if we can't tell,
          # don't release). NEEDS_GUARDED_RESTART_UNATTRIBUTED stays 0, so
          # control falls through to the hold branch below. The log names
          # what the re-probe actually returned, so an operator reading a
          # hold can tell "it crashed" from "it said JOB_NOT_INSTALLED".
          log "Daemon refresh verdict=$REFRESH_VERDICT — $STORY_ID's own merge reaches [$MERGE_OWN_AFFECTED], but the freshness re-probe did not confirm it fresh (no consistent VERDICT/GUARDED pair in its output — got [${MERGE_OWN_FRESH_VERDICT_LINE:-no VERDICT line}] / [${MERGE_OWN_FRESH_GUARDED_LINE:-no GUARDED= line}]; only VERDICT=OK over an empty GUARDED= counts as fresh) — holding this delivery for it (ga-g63ejg: absence from the wide sweep's list does not prove fresh; wide-window overlap: [${MERGE_OWN_WIDE_OVERLAP:-none}])."
        fi
      fi
      # ga-e883p2c: the three "persists for rig" Mayor nudges below fire once per
      # RELEASED STORY while a rig-wide NEEDS_GUARDED_RESTART stays open, each
      # carrying the same list (19/12 00:30-09:30: 9 alerts, ~30 CLOSURE-ONLY /
      # SEM EVIDÊNCIA daemons + 2 TRAVA HUMANA SEM EVIDÊNCIA, no new OWN-FILE-
      # CHANGED in between, a manual read by the Mayor each time). The verdict is
      # a property of the RIG, not of whichever story closed the window, so the
      # dedup key is per rig. persist_nudge_gate answers "does the Mayor have
      # anything NEW to act on?": 0 = send the nudge, 1 = suppress it.
      #   - actionable set = the wide GUARDED labels minus the cosmetic ones.
      #     Cosmetic = CLOSURE-ONLY or locked-cosmetic AND SEM EVIDÊNCIA DE SÍMBOLO
      #     AND in none of OWN-FILE-CHANGED / SYMBOL-CONFIRMED / NÃO CALCULADO —
      #     the same rule ga-65o94h applies per bead, which deploy doctrine
      #     already classes as cosmetic. Positive membership only: a label no
      #     list NAMES stays actionable.
      #   - an actionable set that is empty → no nudge, and the record is dropped
      #     so the same set coming back later is announced again.
      #   - otherwise nudge when the set changed since the last announcement, or
      #     as a spaced reminder (NUDGE_FP_REMINDER_INTERVAL_S, default 2h) —
      #     never a permanent mute. NOT the same shape as the HALT fingerprint
      #     (wa-xokje): that one announces with a durable bead comment; this one
      #     uses `gc session nudge`, whose exit 0 only means "Queued". Measured on
      #     783 closed gc:nudge beads (docs/pending-engine-window/ga-5aovajz.1-
      #     nudge-fence-readdress.README.md): 17.4% failed (session fence
      #     mismatch) and 113 more expired, the sender getting exit 0 each time.
      #     So (1) the record is written by persist_nudge_send ONLY after the
      #     nudge command returned 0 — a non-zero return drops it, so the next
      #     release announces again — and (2) the unchanged-set window is short
      #     (2h), because a record can still describe a nudge that was queued but
      #     never delivered: the reminder is also the retry for that case.
      #   - anything it cannot judge sends the nudge, as before this gate existed:
      #     a verdict other than NEEDS_GUARDED_RESTART, an empty GUARDED, or a
      #     classification line missing from the helper's output (absent !=
      #     empty: an older or truncated helper) → all guarded labels count as
      #     actionable; a state file that cannot be created/written → announce.
      # The gate only DECIDES and never writes the record. It sets
      # PERSIST_NUDGE_SUFFIX (appended to the nudge text: what is actionable) and
      # PERSIST_NUDGE_KEY/PERSIST_NUDGE_FILE (what persist_nudge_send records once
      # the nudge was accepted; empty key = nothing to record).
      persist_nudge_gate() {
        local _pn_l _pn_own_l _pn_clos_l _pn_conf_l _pn_noev_l _pn_notc_l _pn_lock_l
        local _pn_own _pn_clos _pn_conf _pn_noev _pn_notc _pn_lock
        local _pn_act="" _pn_complete=1 _pn_dir _pn_file _pn_key _pn_old _pn_old_ts _pn_now _pn_interval
        PERSIST_NUDGE_SUFFIX=""; PERSIST_NUDGE_KEY=""; PERSIST_NUDGE_FILE=""
        _pn_dir="$GC_CITY/.gc/runtime/daemon-refresh-baseline/nudge-fingerprint"
        _pn_file="$_pn_dir/$RIG.txt"
        # Only a still-open guarded restart is deduped; any other verdict, or a
        # verdict with no list to compare, keeps announcing exactly as before.
        if [ "$REFRESH_VERDICT" != "NEEDS_GUARDED_RESTART" ] || [ -z "${REFRESH_GUARDED// /}" ]; then
          return 0
        fi
        # vazio → a linha existe e está vazia: o helper não pôs nenhum rótulo nessa classe (nada é excusado por ela); falhou/ilegível → linha ausente (helper antigo ou saída cortada): fica vazio aqui e _pn_complete=0 abaixo, e o conjunto vira "todo rótulo guardado é acionável" — nunca "nada acionável".
        _pn_own_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_OWN=' | head -1 || true)
        _pn_clos_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_CLOSURE_ONLY=' | head -1 || true)
        _pn_conf_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_SYMBOL_CONFIRMED=' | head -1 || true)
        _pn_noev_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_SYMBOL_NO_EVIDENCE=' | head -1 || true)
        _pn_notc_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_SYMBOL_NOT_COMPUTED=' | head -1 || true)
        # The last line the helper prints after the five above: seeing it proves
        # the earlier ones were printed whole (same reasoning as ga-65o94h).
        _pn_lock_l=$(echo "$REFRESH_OUT" | grep '^GUARDED_LOCKED_COSMETIC=' | head -1 || true)
        if [ -z "$_pn_own_l" ] || [ -z "$_pn_clos_l" ] || [ -z "$_pn_conf_l" ] \
           || [ -z "$_pn_noev_l" ] || [ -z "$_pn_notc_l" ] || [ -z "$_pn_lock_l" ]; then
          _pn_complete=0
        fi
        _pn_own="${_pn_own_l#GUARDED_OWN=}";                 _pn_clos="${_pn_clos_l#GUARDED_CLOSURE_ONLY=}"
        _pn_conf="${_pn_conf_l#GUARDED_SYMBOL_CONFIRMED=}";  _pn_noev="${_pn_noev_l#GUARDED_SYMBOL_NO_EVIDENCE=}"
        _pn_notc="${_pn_notc_l#GUARDED_SYMBOL_NOT_COMPUTED=}"; _pn_lock="${_pn_lock_l#GUARDED_LOCKED_COSMETIC=}"
        for _pn_l in $REFRESH_GUARDED; do
          if [ "$_pn_complete" = "0" ]; then
            _pn_act="$_pn_act $_pn_l"; continue
          fi
          case " $_pn_own "  in *" $_pn_l "*) _pn_act="$_pn_act $_pn_l"; continue ;; esac
          case " $_pn_conf " in *" $_pn_l "*) _pn_act="$_pn_act $_pn_l"; continue ;; esac
          case " $_pn_notc " in *" $_pn_l "*) _pn_act="$_pn_act $_pn_l"; continue ;; esac
          case " $_pn_noev " in *" $_pn_l "*) ;; *) _pn_act="$_pn_act $_pn_l"; continue ;; esac
          case " $_pn_clos $_pn_lock " in *" $_pn_l "*) ;; *) _pn_act="$_pn_act $_pn_l" ;; esac
        done
        # vazio → nenhum rótulo acionável (tudo cosmético): sem aviso; falhou/ilegível → se o pipeline de ordenação falhar e devolver vazio com rótulos acionáveis na mão, usa a lista bruta (vazio SILENCIA, então "falhou" nunca pode virar vazio).
        _pn_key="$(echo "$_pn_act" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"
        if [ -z "$_pn_key" ] && [ -n "${_pn_act// /}" ]; then
          _pn_key="$(echo "$_pn_act" | sed 's/^ *//; s/ *$//')"
        fi
        if [ -z "$_pn_key" ]; then
          rm -f "$_pn_file" 2>/dev/null \
            || warn "could not clear nudge-fingerprint for rig $RIG at $_pn_file (non-fatal; the previous actionable set may stay suppressed until the reminder interval)"
          log "Daemon refresh $REFRESH_VERDICT persists for rig $RIG — every guarded daemon is cosmetic (CLOSURE-ONLY/locked, SEM EVIDÊNCIA DE SÍMBOLO, none OWN-FILE-CHANGED/SYMBOL-CONFIRMED/NÃO CALCULADO): Mayor NOT nudged for $STORY_ID (ga-e883p2c)."
          return 1
        fi
        if [ "$_pn_complete" = "1" ]; then
          PERSIST_NUDGE_SUFFIX=" Actionable now (OWN-FILE-CHANGED / SYMBOL-CONFIRMED / NÃO CALCULADO / unclassified): [$_pn_key] — the rest of the guarded list is cosmetic and is not re-announced."
        fi
        _pn_key="$REFRESH_VERDICT|$_pn_key"
        mkdir -p "$_pn_dir" 2>/dev/null \
          || { warn "could not create nudge-fingerprint dir $_pn_dir for $STORY_ID (non-fatal; dedup fails open — will announce this cycle)"; return 0; }
        # vazio → arquivo ausente ou sem linha 1: nunca anunciado, anuncia; falhou/ilegível → idem (o `|| echo ""` entrega vazio): anuncia, nunca silencia.
        _pn_old="$(sed -n '1p' "$_pn_file" 2>/dev/null || echo "")"
        _pn_old_ts="$(sed -n '2p' "$_pn_file" 2>/dev/null || echo "")"
        case "$_pn_old_ts" in ''|*[!0-9]*) _pn_old_ts=0 ;; esac
        _pn_interval="${NUDGE_FP_REMINDER_INTERVAL_S:-7200}"
        case "$_pn_interval" in ''|*[!0-9]*) _pn_interval=7200 ;; esac
        _pn_now="$(date +%s)"
        if [ -n "$_pn_old" ] && [ "$_pn_key" = "$_pn_old" ] \
           && [ "$_pn_old_ts" -gt 0 ] && [ $(( _pn_now - _pn_old_ts )) -lt "$_pn_interval" ]; then
          log "Daemon refresh $REFRESH_VERDICT persists for rig $RIG — actionable set unchanged since the last Mayor nudge: Mayor NOT nudged for $STORY_ID (ga-e883p2c; spaced reminder every ${_pn_interval}s)."
          return 1
        fi
        # Not written here: "decided to send" is not "the Mayor was told". The
        # record goes down in persist_nudge_send, after the nudge was accepted.
        PERSIST_NUDGE_KEY="$_pn_key"; PERSIST_NUDGE_FILE="$_pn_file"
        return 0
      }
      # persist_nudge_send <text>: send the Mayor nudge, then record it. Three
      # outcomes of `gc session nudge`, none collapsed into another:
      #   exit 0     → accepted: write the record (key, epoch) — delivery is still
      #                unconfirmed, which the 2h window above covers;
      #   non-zero   → NOT told: drop the record so the next release announces
      #                again (also the old record: a failed announcement of a NEW
      #                set must not leave the previous set looking announced);
      #   no key     → the gate could not judge or could not keep state: nothing
      #                to record or drop, the nudge goes out as before.
      # Always returns 0: a nudge problem must never fail the release.
      persist_nudge_send() {
        if gc --city "$GC_CITY" session nudge mayor "$1" 2>/dev/null; then
          [ -n "${PERSIST_NUDGE_KEY:-}" ] || return 0
          printf '%s\n%s\n' "$PERSIST_NUDGE_KEY" "$(date +%s)" > "$PERSIST_NUDGE_FILE" 2>/dev/null \
            || warn "could not persist nudge-fingerprint for rig $RIG at $PERSIST_NUDGE_FILE (non-fatal; may re-announce next cycle)"
        else
          warn "gc session nudge mayor failed for $STORY_ID (rig $RIG) — the Mayor was NOT told; dropping the nudge-fingerprint so the next release announces again (ga-e883p2c)"
          [ -n "${PERSIST_NUDGE_KEY:-}" ] || return 0
          rm -f "$PERSIST_NUDGE_FILE" 2>/dev/null \
            || warn "could not drop nudge-fingerprint for rig $RIG at $PERSIST_NUDGE_FILE after a failed nudge (non-fatal; an identical set may stay suppressed until the reminder interval)"
        fi
        return 0
      }
      if [ "$THIS_PULL_STRUCTURALLY_INERT" = "1" ]; then
        # ga-3bdttu: verdict is real (some daemon IS stale) but this story's
        # own merge did not cause it (its own delta is tests/docs/md-only) —
        # do not blame/hold/withhold story:done for it. Fall through to Step 6
        # as if this step passed. Deliberately do NOT advance the baseline
        # marker above (that only happens in the OK|SKIPPED case): the
        # underlying staleness is real and still unresolved for whichever
        # earlier commit actually caused it, and advancing the marker here
        # would hide it from every future sweep too, not just this story.
        log "Daemon refresh verdict=$REFRESH_VERDICT ($REFRESH_REASON) predates $STORY_ID's own merge (its own delta is ${THIS_PULL_INERT_PREDICATE:-tests/docs/md-only}) — not holding this delivery for it."
        if [ "$DRY_RUN" != "1" ] && persist_nudge_gate; then
          persist_nudge_send \
            "Daemon refresh $REFRESH_VERDICT persists for rig $RIG ($REFRESH_REASON) — NOT caused by $STORY_ID, whose own merge is ${THIS_PULL_INERT_PREDICATE:-tests/docs/md-only}; an earlier commit still needs a guarded restart.$PERSIST_NUDGE_SUFFIX"
        fi
      elif [ "$NEEDS_GUARDED_RESTART_UNATTRIBUTED" = "1" ]; then
        # ga-49fwiw: this bead's own merge DOES reach a live daemon (not
        # structurally inert), but NONE of the daemon(s) currently stuck in
        # NEEDS_GUARDED_RESTART belong to this bead — invariant (b): the wide
        # window stays visible and charged (nudge below), but does not retain
        # whoever didn't cause it.
        #
        # ga-c3oyk6: this story is released on the bead-scoped re-probe's OWN
        # evidence, so its daemon-liveness PROOF has to come from that probe,
        # not from the WIDE window it was just exonerated from. REFRESH_PROOF is
        # still the window's here (always not_verified under NEEDS_GUARDED_
        # RESTART) and Step 8 keys delivery:daemon-unverified + "may still be
        # dormant" off it — contradicting the probe that just found every daemon
        # this merge reaches running code newer than the merge (wa-0n0bj,
        # 2026-09-20: labelled 11s after "VERDICT=OK still-stale=[]"). Only the
        # strongest answer counts: proof=verified over VERDICT=OK and an empty
        # GUARDED (BEAD_REPROBE_STATE=clean), i.e. every running daemon reached
        # started after the merge landed. Anything weaker — the not_verified
        # correlation tier, not_applicable, a missing PROOF line — leaves the
        # window's fail-closed value in place. Per story: REFRESH_PROOF is reset
        # for each one (above), and from here on only Step 8 reads it.
        if [ "$BEAD_REPROBE_STATE" = "clean" ] && [ "$BEAD_REPROBE_PROOF" = "verified" ]; then
          log "Daemon refresh: $STORY_ID's daemon-liveness proof is bead-scoped — the freshness re-probe says proof=verified (every running daemon its merge reaches [$MERGE_OWN_AFFECTED] started after the merge landed in the runtime; floor $MERGE_OWN_REPROBE_EPOCH), overriding the wide window's proof=$REFRESH_PROOF for this story only."
          REFRESH_PROOF="verified"
        fi
        if [ -n "$MERGE_OWN_WIDE_OVERLAP" ]; then
          # ga-8i2nds: released on the bead-scoped re-probe even though the wide
          # window names daemon(s) this merge reaches — see the comment at the
          # re-probe above for why that wide flag is not evidence about THIS
          # merge. The wide names that overlap are kept in the log/nudge (they
          # are the reason a reader would otherwise suspect this release).
          log "Daemon refresh verdict=$REFRESH_VERDICT — the wide window flags [$MERGE_OWN_WIDE_OVERLAP], which $STORY_ID's own merge reaches, but the freshness re-probe finds none of the daemons it reaches [$MERGE_OWN_AFFECTED] still running code older than its merge commit ($MERGE_SHA); the wide flag is measured against the window tip ($POST_DEPLOY_SHA), not this merge — not holding this delivery for it. Rig-wide baseline marker left where it is (ga-8i2nds: a pending sibling's window must not be skipped)."
        else
          log "Daemon refresh verdict=$REFRESH_VERDICT — none of the currently-guarded daemon(s) ($REFRESH_GUARDED) are attributed to $STORY_ID's own merge (which reaches: $MERGE_OWN_AFFECTED) — not holding this delivery for it."
        fi
        if [ "$DRY_RUN" != "1" ]; then
          # ga-e883p2c: only the nudge is gated — the marker advance and the
          # per-daemon record further down run whether or not the Mayor is told.
          if ! persist_nudge_gate; then
            :
          elif [ -n "$MERGE_OWN_WIDE_OVERLAP" ]; then
            persist_nudge_send \
              "Daemon refresh $REFRESH_VERDICT persists for rig $RIG — $STORY_ID released on its own evidence: the wide window flags [$MERGE_OWN_WIDE_OVERLAP] (which its merge reaches), but none of the daemons its merge reaches [$MERGE_OWN_AFFECTED] still runs code older than the merge commit ($MERGE_SHA). The wide flag is judged against the window tip, not this merge; another commit may still need a guarded restart.$PERSIST_NUDGE_SUFFIX"
          else
            persist_nudge_send \
              "Daemon refresh $REFRESH_VERDICT persists for rig $RIG — NOT attributed to $STORY_ID (its own merge reaches [$MERGE_OWN_AFFECTED], none currently in the guarded list [$REFRESH_GUARDED]); an earlier commit still needs a guarded restart.$PERSIST_NUDGE_SUFFIX"
          fi
          # ga-49fwiw invariant (c): unlike the pre-existing inert branch above
          # (deliberately left un-advanced — see its own comment), THIS branch
          # DOES advance the rig-wide marker: this bead's own portion of the
          # wide window is fully examined (MERGE_OWN_AFFECTED is non-empty and
          # every daemon it reaches is confirmed NOT in the current guarded
          # set). Only the self-feeding wide-window growth this bug's own
          # root-cause section describes (verdict never OK -> marker never
          # advances -> window widens -> more daemons match -> verdict never
          # OK) stops.
          #
          # ga-7polxu — what this advance does NOT protect, said plainly
          # because this comment used to claim the opposite ("any daemon still
          # genuinely stuck keeps its OWN per-daemon override baseline frozen
          # regardless ... so nothing is hidden from a future sweep"). It did
          # not: the per-daemon block above discarded a stuck label's entry
          # (measured 2026-09-20 on whatsapp_automation: 41 guarded, 0 of them
          # recorded, marker advanced, wide list 41 -> 5, nobody restarted
          # anything). It now RECORDS each one ("<label> <sha> stuck") — but the
          # only reader of that file, daemon-refresh.sh, merely narrows a
          # label's window between the rig-wide PRE and POST: it never adds a
          # label and ignores an entry older than PRE. So a still-stuck daemon
          # DOES drop out of the next wide window when the line below moves the
          # marker past it; what survives is the frozen entry, the record of
          # what was last seen unresolved and since when (it is not cleared by a
          # later restart either — nothing re-examines the label). Making the wide list itself
          # stick to those labels needs a per-daemon freshness reference first:
          # already_fresh() measures a daemon's start against the window TIP,
          # so one restarted by hand reads stale as soon as any later commit
          # lands, and a held window could stay lit indefinitely — that is
          # ga-n2jnsa, deliberately not done here.
          #
          # ga-8i2nds: only when the exoneration was the no-overlap kind. A
          # release that rests on the bead-scoped re-probe DESPITE a wide
          # overlap (UNATTRIBUTED_ADVANCES_MARKER=0) proves nothing about the
          # rest of the window, so it leaves the marker alone.
          if [ "$UNATTRIBUTED_ADVANCES_MARKER" = "1" ] && [ -n "$POST_DEPLOY_SHA" ]; then
            if [ -n "${PD_STUCK// /}" ]; then
              pd_dropped="${PD_STUCK# }"; pd_dropped="${pd_dropped% }"
              # Claim a record only for the labels this cycle REALLY wrote one for.
              # The file may have been left untouched (PD_SKIP_WHY), the write may
              # have failed (PD_WROTE), or a label may have had nothing to freeze
              # (effective PRE unknown, no earlier entry): "each keeps ..." in any
              # of those cases is the promise-without-delivery this bead removes.
              pd_unrecorded=""
              for pd_ul in $PD_STUCK; do
                case " $PD_RECORDED " in
                  *" $pd_ul "*) [ "$PD_WROTE" = "1" ] || pd_unrecorded="${pd_unrecorded} ${pd_ul}" ;;
                  *) pd_unrecorded="${pd_unrecorded} ${pd_ul}" ;;
                esac
              done
              if [ -z "$pd_unrecorded" ]; then
                log "Daemon refresh: advancing the rig-wide baseline marker to $POST_DEPLOY_SHA drops the still-stuck daemon(s) [$pd_dropped] out of the next wide window. Each keeps a frozen 'stuck' baseline in $DAEMON_REFRESH_PERDAEMON_FILE — a record of what is unresolved and since when, not a re-flag: daemon-refresh.sh only narrows per-daemon baselines (ga-7polxu; making the list itself stick is ga-n2jnsa)."
              else
                log "Daemon refresh: advancing the rig-wide baseline marker to $POST_DEPLOY_SHA drops the still-stuck daemon(s) [$pd_dropped] out of the next wide window. NO frozen 'stuck' baseline was recorded for [${pd_unrecorded# }] this cycle (${PD_SKIP_WHY:-the per-daemon file was not rewritten, or the label had no baseline to freeze}): they leave no per-daemon record (ga-7polxu; making the list itself stick is ga-n2jnsa)."
              fi
            fi
            printf '%s\n' "$POST_DEPLOY_SHA" > "$DAEMON_REFRESH_BASELINE_FILE" 2>/dev/null \
              || warn "could not persist daemon-refresh baseline for rig $RIG at $DAEMON_REFRESH_BASELINE_FILE (non-fatal; next sweep falls back to its own pre-pull HEAD)"
          fi
        fi
      elif [ "$BEAD_REPROBE_STATE" = "locked-cosmetic" ]; then
        # ga-j3lh6p: this merge DOES reach daemon(s) still running pre-merge code,
        # and every one of them is locked against all automation AND has no
        # call-graph path to a symbol this merge changed. Holding would hold
        # FOREVER — nothing can ever restart them (wa-z66jb, wa-ho1ol 20/09:
        # delivery:deploy-pending permanent, closed by hand after ~20min of
        # investigation each) — so the delivery proceeds to Step 6, with the
        # reason RECORDED on the bead, where it can be audited and disproved.
        # The proof tier says what was actually established: not "verified"
        # (nothing was restarted; the daemon really is still stale) and not the
        # generic "not_verified" either (we DID check, and the analysis says the
        # merged code is not dormant there). One value for both would put "could
        # not check" and "checked, judged not needed" in the same label — Step 8
        # gives this tier its own label and its own wording, the way
        # asset_served_per_request does for a policy-proven safe change.
        # Deliberately does NOT advance the rig-wide baseline marker (ga-8i2nds:
        # this evidence is about THIS merge only, so it releases THIS story only;
        # moving the marker would drop a still-pending sibling's merge out of its
        # own next window).
        REFRESH_PROOF="symbol_unreachable_locked"
        if [ "$DRY_RUN" != "1" ]; then
          bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery NOT held for a locked daemon (ga-j3lh6p) — released on positive evidence, recorded here so it can be audited and disproved.
Daemon(s) still running pre-merge code: $MERGE_OWN_LOCKED_COSMETIC_STALE
Why that is not a dormant deploy:
  1. notify_only_locked in restart_policy.yaml — no automation may restart it (a restart halts what it hosts, e.g. the outreach worker), so a hold on it could never clear by itself.
  2. daemon-refresh.sh's symbol reachability, on this merge's own delta $MERGE_OWN_BASE_SHA..$MERGE_SHA, found NO call-graph path from its entrypoint to any symbol this merge changed. The analysis was cleanly evaluated — an unparseable entrypoint or a partial analysis would have been NOT COMPUTED and held.
LIMIT: 'no call-graph path' is evidence, not proof — a changed module-level constant read by an unchanged function, or a call chain the AST walk does not follow, is invisible to it. To check by hand: run compute_symbol_reachability.py --before $MERGE_OWN_BASE_SHA --after $MERGE_SHA for that daemon, or compare \`ps -o lstart= -p <pid>\` with the merge commit date. If the daemon DOES need the new code, restart it in a window where halting what it hosts is acceptable.
This delivery is recorded as proof=symbol_unreachable_locked (label delivery:daemon-stale-locked) — not as verified." 2>/dev/null || true
        fi
      elif [ "$BEAD_REPROBE_STATE" = "closure-cosmetic" ]; then
        # ga-65o94h: this merge DOES reach daemon(s) still running pre-merge
        # code, and every one of them is closure-only (a changed file sits in its
        # import closure; its own entrypoint/template did not change) AND the
        # call-graph analysis cleanly found no path from it to any symbol this
        # merge changed. Holding would cost a manual trace for code that is not
        # dormant (04/10: three false holds in ~3h, ~10-20 min of Mayor each) —
        # so the delivery proceeds to Step 6, with the reason RECORDED on the
        # bead, where it can be audited and disproved. Own proof tier, not
        # folded into symbol_unreachable_locked: that tier means notify_only_
        # locked AND no call-graph path, and these daemons are not locked — they
        # CAN be restarted, we judged it unnecessary. Deliberately does NOT
        # advance the rig-wide baseline marker, same reasoning as locked-
        # cosmetic: this evidence is about THIS merge only.
        REFRESH_PROOF="symbol_unreachable_closure_only"
        if [ "$DRY_RUN" != "1" ]; then
          bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery NOT held for closure-only daemon(s) (ga-65o94h) — closure-only, não reiniciado: ${MERGE_OWN_CLOSURE_COSMETIC_STALE:-none}
Released on positive evidence, recorded here so it can be audited and disproved.
Why that is not a dormant deploy:
  1. closure-only: a file this merge changed sits in each daemon's import closure, but its OWN entrypoint/template did not change in this merge's delta.
  2. daemon-refresh.sh's symbol reachability, on this merge's own delta $MERGE_OWN_BASE_SHA..$MERGE_SHA, found NO call-graph path from its entrypoint to any symbol this merge changed. The analysis was cleanly evaluated — a daemon it could not evaluate (timeout, crash, no resolvable entrypoint) is NOT COMPUTED and would have held.
Daemon(s) also excused as automation-attested locked-cosmetic (ga-j3lh6p), same release: ${MERGE_OWN_LOCKED_COSMETIC_STALE:-none}
LIMIT: 'no call-graph path' is evidence, not proof — a changed module-level constant read by an unchanged function, or a call chain the AST walk does not follow, is invisible to it. To check by hand: run compute_symbol_reachability.py --before $MERGE_OWN_BASE_SHA --after $MERGE_SHA for that daemon, or compare \`ps -o lstart= -p <pid>\` with the merge commit date. If the daemon DOES need the new code, restart it in a window where halting what it hosts is acceptable.
This delivery is recorded as proof=symbol_unreachable_closure_only (label delivery:daemon-stale-closure-only) — not as verified." 2>/dev/null || true
        fi
      elif [ "$BEAD_REPROBE_STATE" = "human-confirmed" ]; then
        # ga-xrn8ni: this merge DOES reach daemon(s) still running pre-merge
        # code, and every one of them is excused either by the automated
        # locked-cosmetic evidence above or by a human-attested
        # delivery:symbol-confirmed-unreachable:<sha>:<daemon> label naming
        # THIS exact merge commit. Unlike locked-cosmetic, this evidence was
        # NOT computed by daemon-refresh.sh — a human did the same repo-wide
        # reachability check the hold demands and recorded the verdict on
        # the bead where it can be audited and disproved. Own proof tier,
        # not folded into symbol_unreachable_locked: that tier specifically
        # means notify_only_locked (no automation may ever restart it) AND
        # no call-graph path — a daemon here may not be locked at all, just
        # SENSITIVE with no drain path configured (daemon-refresh.sh), so
        # claiming "locked" would assert something never checked. Same
        # reason Step 8 gives this its own label rather than reusing
        # delivery:daemon-unverified (wa-8yfoi: held forever, hand-cleared
        # delivery:failed never stuck because delivery:deploy-pending kept
        # re-arming story:approved every sweep). Deliberately does NOT
        # advance the rig-wide baseline marker, same reasoning as
        # locked-cosmetic: this evidence is about THIS merge only.
        REFRESH_PROOF="symbol_unreachable_human_confirmed"
        if [ "$DRY_RUN" != "1" ]; then
          bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery NOT held for a confirmed-unreachable daemon (ga-xrn8ni) — released on human-attested evidence, recorded here so it can be audited and disproved.
Daemon(s) still running pre-merge code, excused by a human-attested label naming this exact merge commit ($MERGE_SHA): ${MERGE_OWN_HUMAN_CONFIRMED_STALE:-none}
Daemon(s) also excused as automation-attested locked-cosmetic (ga-j3lh6p), same release: ${MERGE_OWN_LOCKED_COSMETIC_STALE:-none}
Daemon(s) also excused as closure-only with no call-graph path to a changed symbol (ga-65o94h), same release — closure-only, não reiniciado: ${MERGE_OWN_CLOSURE_COSMETIC_STALE:-none}
Why that is not a dormant deploy: a human ran this merge's own reachability check on its own delta $MERGE_OWN_BASE_SHA..$MERGE_SHA (repo-wide grep, or compute_symbol_reachability.py --before $MERGE_OWN_BASE_SHA --after $MERGE_SHA) against the daemon(s) above, found no real caller for the symbol(s) this merge changed, and recorded that verdict as a delivery:symbol-confirmed-unreachable:$MERGE_SHA:<daemon> label on this bead.
LIMIT: this is a human attestation, not an automated proof — it is only as good as the verification that produced it, and it is scoped to THIS merge commit only: a later merge touching the same daemon gets no benefit from an old label (the sha must match exactly), and a daemon lacking the label stays fully actionable and held. If the daemon DOES need the new code, restart it in a window where halting what it hosts is acceptable.
This delivery is recorded as proof=symbol_unreachable_human_confirmed (label delivery:daemon-stale-human-confirmed) — not as verified." 2>/dev/null || true
        fi
      else
        err "Daemon refresh did NOT pass (verdict=$REFRESH_VERDICT): $REFRESH_REASON"
        # ga-8i2nds: what the halt posts as its headline, its raw detail block
        # and its dedup key. Default = the wide sweep's own text, unchanged —
        # the right (and only honest) thing to show when this story has no
        # bead-scoped attribution. The bead-scoped branch below overrides all
        # three, because the wide REASON is a property of the WIDE WINDOW
        # (baseline..tip), identical for every story delivered while that
        # baseline stays put, and its wording ("its own entrypoint/template is
        # in THIS diff ... restart THESE first") reads as a claim about this
        # story's diff. Measured live 2026-09-19: wa-r4ehy.3's posted halt (diff:
        # slot_scheduler.py + queue_database.py) headlined a 36-daemon list and
        # told it com.whatsapp.ficha360 was OWN-FILE-CHANGED; the Mayor reported
        # the same list on wa-r4ehy.2, wa-catpm and wa-ben95 (ga-8i2nds).
        HALT_REASON="$REFRESH_REASON"
        HALT_DETAIL="$REFRESH_OUT"
        HALT_FP_LIST="$REFRESH_GUARDED"
        # ga-hm8i53s: the two sentences of the announce that ASSERT a measured
        # fact about this story's daemon — "is running code OLDER", "is dormant/
        # unverified". True when the bead-scoped re-probe or the wide list says
        # so; not true when the per-story probe never answered (overridden in the
        # NEEDS_GUARDED_RESTART branch below, only for that case). Defaults are
        # the exact text this announce always carried.
        HALT_CLAIM="A long-lived daemon serving rig '$RIG' is running code OLDER than this deploy and could not be safely refreshed/verified, so the merged feature would be DORMANT in production. story:done is WITHHELD (a dormant deploy must never be marked done)."
        HALT_AUTHOR_NUDGE="a daemon serving the merge is dormant/unverified. See bead; do NOT mark done."
        # ga-hm8i53s: the dedup key (HALT_FP_NEW, below) must carry every input
        # that flips what the author is TOLD. The attribution state is one: it
        # decides "restart THESE" vs "none needed, do NOT restart". Empty = the
        # key stays byte-identical to the one fingerprints on disk already hold
        # (an answered probe, every other verdict) — no re-announce on deploy.
        HALT_FP_ATTR=""
        if [ "$REFRESH_VERDICT" = "NEEDS_GUARDED_RESTART" ]; then
          # ga-puq8z ACEITE 2: this verdict is single-hop import/template-closure
          # detection (daemon-refresh.sh Step 3), not proof the daemon's live
          # code path reaches the changed symbols — say so explicitly rather
          # than asserting staleness outright. daemon-refresh.sh's own
          # already-fresh check (COMMIT_EPOCH-based, ga-puq8z) already ran and
          # did NOT clear this daemon, but a human deciding whether to bounce a
          # hot-path daemon on this alone should know the detection basis.
          #
          # ga-9lug2k: lead with the per-bead attribution this block ALREADY
          # computed above (Path B / MERGE_OWN_*), reusing it instead of
          # making every reader re-derive it by hand. THIS_PULL_STRUCTURALLY_
          # INERT="0" is the only state that guarantees MERGE_OWN_AFFECTED is
          # both freshly set THIS iteration (reset above, ga-9lug2k) AND
          # non-empty (see the if/elif above: "1" means empty-and-inert,
          # unset/unknown means Path A ran instead, or the probe was
          # unparseable — neither carries a trustworthy attribution here).
          # Measured cost this fixes (wa-b26ju, wa-gyqzr, 2026-09-16): without
          # it, the ~50-daemon wide list was the ONLY thing a halt ever
          # showed, so every reader re-derived by hand what this script had
          # already computed a few lines above — ~30-60min each, twice in a
          # row, and in wa-gyqzr's case the wide list didn't even CONTAIN the
          # one daemon that actually needed restarting.
          if [ "$THIS_PULL_STRUCTURALLY_INERT" = "0" ] && [ -n "${MERGE_OWN_AFFECTED// /}" ]; then
            # gate_run=ga-c6ke4i (Reviewer-1 FAIL): the demoted line below used
            # to interpolate the raw $REFRESH_GUARDED wide list. Whenever a
            # narrow-attributed daemon was ALSO present in the wide sweep (the
            # common case — MERGE_PRE_MAIN..MERGE_SHA is normally a sub-range
            # of the wide baseline..POST window), that same daemon appeared
            # both in the lead "restart THESE for this merge" line and, two
            # lines later, in a line calling it "NOT attributed to this merge"
            # / "from EARLIER merges" — a self-contradiction. Subtract the
            # already-attributed set first, same set-difference shape as
            # SJ_FINE's fix for the identical contradiction class in
            # daemon-refresh.sh (gate_run=ga-3khhu).
            REFRESH_GUARDED_CONTEXT_ONLY="$(comm -23 \
              <(echo "$REFRESH_GUARDED" | tr ' ' '\n' | grep -v '^$' | sort -u) \
              <(echo "$MERGE_OWN_AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u) \
              | tr '\n' ' ' | sed 's/ $//')"
            # ga-8i2nds: the halt lists ONLY this merge's own daemons. Which
            # ones depends on what the bead-scoped freshness re-probe (run
            # above, whether or not the wide list overlapped) concluded:
            #   stale       -> the daemons it confirmed still run pre-merge code
            #                  (started before this merge's commit) — the
            #                  precise "restart THESE" list, not the full reach
            #                  (a reached daemon restarted after the merge is
            #                  fresh and needs nothing);
            #   unparseable -> it could not say, so fall back to this merge's
            #                  full LIVE reach, worded as "not confirmed stale"
            #                  (fail closed: still held, never called fresh).
            # A hold never reaches this point in the "clean" state (released
            # above), so BEAD_REPROBE_STATE is "stale" or "unparseable" here —
            # or "none" if the re-probe somehow did not run, which is worded
            # exactly like unparseable rather than guessed at.
            # ga-j3lh6p: a still-stale daemon the helper proved locked against all
            # automation AND without a call-graph path to any symbol this merge
            # changed (MERGE_OWN_LOCKED_COSMETIC_STALE — set above only for a
            # NEEDS_GUARDED_RESTART re-probe that printed the field) stays out of
            # the "restart THESE" list: restarting it halts what it hosts (the
            # outreach worker) and buys nothing here, so telling a human to do it
            # is actively harmful advice. It is still NAMED, with the reason, on
            # its own line, so it cannot silently vanish from a hold — and once
            # the daemons that ARE actionable are handled, the next sweep's
            # re-probe re-checks everything that is left on the same evidence and
            # releases the story only if all of it still holds (a locked daemon
            # whose analysis came back NOT COMPUTED under load would hold again).
            HALT_LOCKED_NOTE=""; HALT_LOCKED_CLAUSE=""; HALT_HUMAN_NOTE=""; HALT_HUMAN_CLAUSE=""; HALT_CLOSURE_NOTE=""; HALT_CLOSURE_CLAUSE=""
            if [ "$BEAD_REPROBE_STATE" = "stale" ]; then
              HALT_OWN_LIST="$(echo "$MERGE_OWN_ACTIONABLE_STALE" | tr -s ' ' | sed 's/^ //; s/ $//')"
              if [ -n "${MERGE_OWN_LOCKED_COSMETIC_STALE// /}" ]; then
                HALT_LOCKED_NOTE=$'\n'"Not listed above: $MERGE_OWN_LOCKED_COSMETIC_STALE — notify_only_locked (no automation may restart it) and no call-graph path to any symbol this merge changed: cosmetic staleness. Do NOT restart it on this story's account — a restart halts what it hosts and buys nothing here. Once the daemon(s) above are handled, the next sweep re-checks this one on the same evidence and, only if it still holds, releases the story (ga-j3lh6p)."
                HALT_LOCKED_CLAUSE=" (plus $(echo "$MERGE_OWN_LOCKED_COSMETIC_STALE" | wc -w | tr -d ' ') more still on old code but locked with no call-graph path to a changed symbol — cosmetic, not listed: ga-j3lh6p)"
              fi
              # ga-xrn8ni: same partial-excusal shape as the locked-cosmetic
              # note above, on human-attested evidence — some but not all of
              # this merge's still-stale daemons carry a
              # delivery:symbol-confirmed-unreachable:<sha>:<daemon> label.
              if [ -n "${MERGE_OWN_HUMAN_CONFIRMED_STALE// /}" ]; then
                HALT_HUMAN_NOTE=$'\n'"Not listed above: $MERGE_OWN_HUMAN_CONFIRMED_STALE — carries a human-attested delivery:symbol-confirmed-unreachable:$MERGE_SHA:<daemon> label for this exact merge commit (ga-xrn8ni). Do NOT restart it on this story's account on the strength of that label alone; once the daemon(s) above are handled, the next sweep re-checks this one on the same evidence and, only if every remaining daemon is now excused, releases the story."
                HALT_HUMAN_CLAUSE=" (plus $(echo "$MERGE_OWN_HUMAN_CONFIRMED_STALE" | wc -w | tr -d ' ') more still on old code but human-confirmed unreachable for this merge — not listed: ga-xrn8ni)"
              fi
              # ga-65o94h: same partial-excusal shape, on the helper's own
              # closure-only + no-call-graph-path classification — some but not
              # all of this merge's still-stale daemons are merely CLOSURE-ONLY.
              if [ -n "${MERGE_OWN_CLOSURE_COSMETIC_STALE// /}" ]; then
                HALT_CLOSURE_NOTE=$'\n'"Not listed above: $MERGE_OWN_CLOSURE_COSMETIC_STALE — closure-only (a changed file sits in its import closure; its own entrypoint/template did not change) and no call-graph path to any symbol this merge changed: cosmetic staleness. Do NOT restart it on this story's account. Once the daemon(s) above are handled, the next sweep re-checks this one on the same evidence and, only if every remaining daemon is then excused, releases the story (ga-65o94h)."
                HALT_CLOSURE_CLAUSE=" (plus $(echo "$MERGE_OWN_CLOSURE_COSMETIC_STALE" | wc -w | tr -d ' ') more still on old code but closure-only with no call-graph path to a changed symbol — cosmetic, not listed: ga-65o94h)"
              fi
              HALT_OWN_BASIS="the freshness re-probe found each of these started BEFORE this merge's commit $MERGE_SHA, i.e. still running pre-merge code"
            else
              HALT_OWN_LIST="$(echo "$MERGE_OWN_AFFECTED_LIVE" | tr -s ' ' | sed 's/^ //; s/ $//')"
              [ -n "$HALT_OWN_LIST" ] || HALT_OWN_LIST="$(echo "$MERGE_OWN_AFFECTED" | tr -s ' ' | sed 's/^ //; s/ $//')"
              HALT_OWN_BASIS="the freshness re-probe was unavailable, so this is the merge's full live reach — NOT confirmed stale"
            fi
            HALT_OWN_COUNT="$(echo "$HALT_OWN_LIST" | wc -w | tr -d ' ')"
            HALT_REACH_COUNT="$(echo "$MERGE_OWN_AFFECTED_LIVE" | wc -w | tr -d ' ')"
            HALT_CONTEXT_COUNT="$(echo "$REFRESH_GUARDED_CONTEXT_ONLY" | wc -w | tr -d ' ')"
            if [ "$BEAD_REPROBE_STATE" = "stale" ]; then
              HALT_REASON="this merge's own delta ($MERGE_OWN_BASE_SHA..$MERGE_SHA) reaches $HALT_REACH_COUNT live daemon(s); $HALT_OWN_COUNT of them still run code older than the merge: $HALT_OWN_LIST$HALT_LOCKED_CLAUSE$HALT_HUMAN_CLAUSE$HALT_CLOSURE_CLAUSE"
            else
              HALT_REASON="this merge's own delta ($MERGE_OWN_BASE_SHA..$MERGE_SHA) reaches $HALT_REACH_COUNT live daemon(s), could not confirm which are stale (freshness re-probe unavailable): $HALT_OWN_LIST"
            fi
            # The raw block: this merge's own probe output, KEY=value lines
            # only (the wide run's stdout carries its whole discovery log —
            # hundreds of lines per comment, re-posted on every announce).
            # Prefer the re-probe (says which reached daemons are stale AND
            # which are already fresh), fall back to the plain probe.
            HALT_DETAIL_BODY="$(echo "${MERGE_OWN_FRESH_OUT:-$MERGE_OWN_OUT}" | grep -E '^(VERDICT|REASON|AFFECTED|AFFECTED_NOT_RUNNING|RESTARTED|FRESH_FAIL|GUARDED|GUARDED_OWN|GUARDED_CLOSURE_ONLY|GUARDED_SYMBOL_CONFIRMED|GUARDED_SYMBOL_NO_EVIDENCE|GUARDED_SYMBOL_NOT_COMPUTED|GUARDED_LOCKED_COSMETIC|ALREADY_FRESH|PROOF)=' || true)"
            # An empty body must not read as "the probe found nothing": say
            # that it produced nothing parseable (the third state).
            [ -n "$HALT_DETAIL_BODY" ] || HALT_DETAIL_BODY="(the bead-scoped probe produced no parseable KEY=value output — see story-delivery.log)"
            HALT_DETAIL="Bead-scoped detail — this merge's own delta $MERGE_OWN_BASE_SHA..$MERGE_SHA, NOT the rig-wide window:
$HALT_DETAIL_BODY"
            HALT_FP_LIST="$HALT_OWN_LIST"
            REFRESH_ACTION="ACTION: restart THESE for this merge — per-bead attribution ($STORY_ID's own delta $MERGE_OWN_BASE_SHA..$MERGE_SHA reaches them; $HALT_OWN_BASIS):$HALT_OWN_LIST
Drain in-flight messages/webhooks first, then re-run delivery. (Configure a DRAIN_CMD_<label> for daemon-refresh.sh to automate this.)${HALT_LOCKED_NOTE}${HALT_HUMAN_NOTE}${HALT_CLOSURE_NOTE}
Context only — NOT attributed to this merge: $HALT_CONTEXT_COUNT other sensitive daemon(s) flagged by the rig-wide window ($DAEMON_REFRESH_PRE_SHA..$POST_DEPLOY_SHA), which is judged against that window's tip commit, not this merge (cosmetic unless one of them actually uses a changed symbol; do not restart these on THIS story's account). Names deliberately omitted so this halt lists only this merge's own daemons (ga-8i2nds) — the full list is in story-delivery.log, the 'Daemon refresh verdict=' lines of this sweep.
CAVEAT (ga-puq8z): the list above is an import/template-closure match against this merge's own delta, not proof of reachability to the changed symbols — if in doubt, compare \`ps -o lstart= -p <pid>\` against this merge's commit $MERGE_SHA before restarting."
          else
            REFRESH_ACTION="ACTION: perform a guarded/graceful restart of the flagged hot-path daemon(s) ($REFRESH_GUARDED) — drain in-flight messages/webhooks first — then re-run delivery. (Configure a DRAIN_CMD_<label> for daemon-refresh.sh to automate this.) No per-bead attribution available this run (this story's own pull was not a true no-op, or the attribution probe above did not return a parseable result) — this is the wide sweep's list only. CAVEAT (ga-puq8z): flagged by import/template-closure matching, not proven reachable to the changed symbols — if in doubt, compare \`ps -o lstart= -p <pid>\` against commit $POST_DEPLOY_SHA before restarting."
            # ga-hm8i53s: when the per-story probe RAN and did not answer, the
            # text above is wrong in three ways — it orders a restart of the
            # whole rig-wide list as if that were this story's job, it asserts
            # the story's daemon is OLDER/dormant (nobody measured that: the
            # question the probe exists to answer is unanswered), and its
            # "did not return a parseable result" hides WHY. wa-1d97lb.17
            # (29/10): the probe timed out, its own daemon (terreno-publico)
            # was already fresh, and the author was told to restart the
            # 16-daemon rig-wide list (two of them the cosmetic dashboards the
            # Mayor measured as not its). The hold itself stays —
            # an unreadable attribution is never "reaches nothing" — and so does
            # every retry mechanic; only the words change, to the three-state
            # truth: it is NOT known whether any of the rig-wide list is this
            # story's job.
            case "$MERGE_OWN_PROBE_STATE" in
              timeout|failed|silent)
                HALT_REASON="this story's own merge could not be attributed — the per-story probe of $MERGE_OWN_BASE_SHA..$MERGE_SHA $MERGE_OWN_PROBE_WHY, so it is unknown which daemons this merge reaches; the rig-wide staleness listed below is not attributed to it"
                HALT_CLAIM="NOT a finding that this merge left a daemon dormant: the probe that decides which daemons this merge reaches did not answer, so there is nothing measured against this story. story:done is WITHHELD fail-closed (an unreadable attribution is never read as 'reaches nothing'), and the delivery is retried automatically every sweep."
                HALT_AUTHOR_NUDGE="attribution unavailable (the per-story daemon probe $MERGE_OWN_PROBE_STATE) — not a finding against your change; retried automatically every sweep. See bead; do NOT mark done."
                # Key on the state NAME (timeout|failed|silent): the nudge and the
                # action embed it. Never on WHY — it carries rc and elapsed seconds,
                # which differ on every sweep and would re-announce each one.
                HALT_FP_ATTR="|attr=$MERGE_OWN_PROBE_STATE"
                REFRESH_ACTION="ACTION: none needed from the author yet. The per-story probe (state=$MERGE_OWN_PROBE_STATE: $MERGE_OWN_PROBE_WHY) is what says which daemons THIS merge reaches; until one answers it is unknown whether any of the rig-wide list is this story's job, so do NOT restart that list on this story's account. The delivery stays held and is re-probed every sweep; it releases on its own once a probe answers and shows this merge reaches no stale daemon. If it keeps failing, the helper is starving for CPU — check the load average — or compare \`ps -o lstart= -p <pid>\` of the daemon that serves this diff's files against commit $MERGE_SHA by hand. Rig-wide context only (judged against the window tip $POST_DEPLOY_SHA, not this merge): $REFRESH_GUARDED"
                ;;
            esac
          fi
        elif [ "$REFRESH_VERDICT" = "JOB_NOT_INSTALLED" ]; then
          # ga-nuou9v: same fix shape as quality-gate-dispatcher.sh's
          # DAEMON_HOLD_ACTION (ga-l7n3v) for the bug/task-merge flow — the
          # generic crash-oriented default below ("did not come up fresh")
          # does not fit this case at all: nothing ever ran, so say so and
          # name the actual remedy (install the job), not a restart.
          REFRESH_ACTION="ACTION: install the missing scheduled job(s) named in the reason above: copy the plist(s) into ~/Library/LaunchAgents and \`launchctl load\` (or \`launchctl bootstrap\`) them, then confirm \`launchctl list <label>\` succeeds. This verdict only proves the job is installed+loaded — NOT that a run has actually completed successfully (a job installed today may not reach its next scheduled window for hours) — so also wait for, or manually trigger via \`launchctl kickstart -k\`, one run and confirm a readable result lands in its log before re-running delivery."
        else
          REFRESH_ACTION="ACTION: investigate why the restarted daemon(s) ($REFRESH_FRESHFAIL) did not come up fresh (crash on boot? wrong launchd label? port in use?), fix forward, then re-run delivery."
        fi
        if [ "$DRY_RUN" != "1" ]; then
          bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
          bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed"  -q 2>/dev/null || true
          # ga-iwv0: mark the DEPLOY-PENDING cause distinctly (code merged but NOT live — a
          # daemon needs a guarded restart / did not come up fresh). The task reconciler keys on
          # THIS label to re-arm story:approved (retry to real deploy), vs. a prod-test
          # delivery:failed which must NOT auto-retry (e.g. a flaky test → infinite loop).
          bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:deploy-pending" -q 2>/dev/null || true
          # wa-xokje: a HALT this cycle can be numerically IDENTICAL to the
          # last one — confirmed live (wa-bpbgp: same verdict + same GUARDED
          # set across 2h07 of 5-minute retries, "numeros IDENTICOS"). Nothing
          # about re-announcing an unchanged, already-reported condition every
          # single cycle helps anyone — it is exactly the "chronic condition
          # delivered as repeated acute alert" class this city already has a
          # name for (wa-bpbgp's own fix; the 'erro-vs-vazio' family
          # generally). Announce on first occurrence and on any real
          # transition (verdict, guarded set, or freshfail set changes);
          # stay quiet in between — except for a spaced reminder (ga-vv5ngy):
          # confirmed live that wa-xokje's dedup ALSO stayed silent past its
          # own fingerprint match on a bead that was never actually resolving
          # (wa-bpbgp again, ~1h after wa-xokje shipped), which is just as
          # unhelpful as spamming — "quiet" and "abandoned" must not look the
          # same to whoever is watching the bead. The retry/label mechanics
          # above are UNCHANGED: still retried every 5-minute sweep, still
          # story:approved, still recovers the instant the verdict changes.
          # Fails OPEN (always announce) if the fingerprint file can't be
          # read/written — never silently drops a genuinely NEW failure.
          HALT_FP_DIR="$GC_CITY/.gc/runtime/daemon-refresh-baseline/halt-fingerprint"
          mkdir -p "$HALT_FP_DIR" 2>/dev/null \
            || warn "could not create halt-fingerprint dir $HALT_FP_DIR for $STORY_ID (non-fatal; dedup fails open — will announce this cycle)"
          HALT_FP_FILE="$HALT_FP_DIR/$STORY_ID.txt"
          # ga-vv5ngy: line 1 is the dedup key (unchanged from wa-xokje:
          # verdict|guarded|freshfail); line 2 is the epoch this fingerprint
          # was last ANNOUNCED (not merely seen). Read the two lines
          # separately so a pre-ga-vv5ngy, wa-xokje-era file (fingerprint
          # only, no line 2) degrades to "timestamp unknown" rather than a
          # parse error — `sed -n Np` on a missing line prints nothing, it
          # does not fail.
          # ga-8i2nds: the list in the key is whatever the halt itself reports —
          # this merge's own stale daemons when it has bead-scoped attribution,
          # the wide guarded list otherwise (HALT_FP_LIST, set above). Keying on
          # the WIDE list while the comment shows the bead-scoped one would
          # re-announce on every unrelated change to the wide window and stay
          # silent when the bead's own list actually changed.
          # ga-hm8i53s: ...and the attribution state when the text depends on it
          # (HALT_FP_ATTR, set where the text is overridden). Without it a sweep
          # whose per-story probe timed out ("none needed, do NOT restart") and
          # the next sweep whose probe answered with the very same list ("restart
          # THESE") share one key: the real instruction is never posted and the
          # author keeps the wrong one until the 24h reminder. The re-probe's
          # state is deliberately NOT keyed: it changes how sure the text is
          # (confirmed stale vs not confirmed), not what the author is told to do.
          HALT_FP_NEW="$REFRESH_VERDICT|$HALT_FP_LIST|$REFRESH_FRESHFAIL$HALT_FP_ATTR"
          HALT_FP_NOW="$(date +%s)"
          HALT_FP_OLD="$(sed -n '1p' "$HALT_FP_FILE" 2>/dev/null || echo "")"
          HALT_FP_OLD_TS="$(sed -n '2p' "$HALT_FP_FILE" 2>/dev/null || echo "")"
          case "$HALT_FP_OLD_TS" in ''|*[!0-9]*) HALT_FP_OLD_TS=0 ;; esac
          # Spaced reminder (ga-vv5ngy invariant b): an unresolved HALT that
          # never changes must not stay silent FOREVER just because it
          # matches the dedup key — that reads as "nothing is happening" to
          # whoever is watching the bead. Default once per day; overridable
          # (the halt-fingerprint-dedup hermetic tests set this low so the
          # reminder path is exercised without a real 24h wait).
          HALT_FP_REMINDER_INTERVAL_S="${HALT_FP_REMINDER_INTERVAL_S:-86400}"
          if [ -n "$HALT_FP_OLD" ] && [ "$HALT_FP_NEW" = "$HALT_FP_OLD" ]; then
            if [ "$HALT_FP_OLD_TS" -gt 0 ] && [ $(( HALT_FP_NOW - HALT_FP_OLD_TS )) -lt "$HALT_FP_REMINDER_INTERVAL_S" ]; then
              HALT_FP_MODE="silent"
            else
              HALT_FP_MODE="reminder"
            fi
          else
            HALT_FP_MODE="announce"
          fi
          if [ "$HALT_FP_MODE" = "silent" ]; then
            log "Daemon refresh HALT unchanged since last report for $STORY_ID (verdict=$REFRESH_VERDICT) — suppressing duplicate comment/nudge (still retrying every sweep)."
          else
            printf '%s\n%s\n' "$HALT_FP_NEW" "$HALT_FP_NOW" > "$HALT_FP_FILE" 2>/dev/null \
              || warn "could not persist halt-fingerprint for $STORY_ID at $HALT_FP_FILE (non-fatal; may re-announce next cycle)"
            if [ "$HALT_FP_MODE" = "reminder" ]; then
              # Invariant (c): never repeat the full daemon list past the
              # first announcement for this fingerprint — point back at it.
              bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED (ga-iwv0 daemon refresh) — STILL unresolved, unchanged since the last report: $REFRESH_VERDICT — $HALT_REASON
Not repeating the full daemon list here — see the earlier 'Delivery HALTED' comment on this bead for it (ga-vv5ngy spaced reminder: fires every ${HALT_FP_REMINDER_INTERVAL_S}s while the condition stays unchanged). story:done remains WITHHELD.
$REFRESH_ACTION" 2>/dev/null || true
              AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
              if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
                gc --city "$GC_CITY" session nudge "$AUTHOR" \
                  "DELIVERY still HALTED for $STORY_ID (ga-iwv0): $REFRESH_VERDICT — unchanged since last report. See bead; do NOT mark done." \
                  --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
              fi
              gc --city "$GC_CITY" session nudge mayor \
                "DELIVERY still HALTED ($STORY_ID, rig $RIG): daemon refresh $REFRESH_VERDICT unchanged since last report — $HALT_REASON. story:done withheld." \
                2>/dev/null || true
            else
              bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HALTED (ga-iwv0 daemon refresh): $REFRESH_VERDICT — $HALT_REASON
$HALT_CLAIM
$REFRESH_ACTION
Refresh detail:
$HALT_DETAIL" 2>/dev/null || true
              AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
              if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
                gc --city "$GC_CITY" session nudge "$AUTHOR" \
                  "DELIVERY HALTED for $STORY_ID (ga-iwv0): $REFRESH_VERDICT — $HALT_AUTHOR_NUDGE" \
                  --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
              fi
              gc --city "$GC_CITY" session nudge mayor \
                "DELIVERY HALTED ($STORY_ID, rig $RIG): daemon refresh $REFRESH_VERDICT — $HALT_REASON. story:done withheld." \
                2>/dev/null || true
            fi
          fi
        fi
        # wa-uthi: non-terminal (delivery:failed re-picked every cycle once the
        # daemon is refreshed) — no Athos push. Author + Mayor nudged above.
        warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID daemon refresh $REFRESH_VERDICT."
        continue
      fi
      ;;
  esac
fi

# ── Step 6: Run prod test ──────────────────────────────────────────────────────
# delivery:untested is now reserved for the SINGLE case NO_HARNESS=1 — the rig
# has no prod-test harness at all (ga-dqp interim). That case skips + warns
# (story:done with delivery:untested), never HALTs.
#
# ga-857v FIX 2: when the rig HAS a harness we ALWAYS run it (→ delivery:tested
# on pass). If the story-specific test is missing (STORY_TEST_MISSING=1) we run
# the rig BASELINE only, by invoking run.sh WITHOUT STORY_ID — every rig's run.sh
# runs its story-specific block solely when STORY_ID is set, so baseline mode can
# never hard-fail on an absent story test. Flow still never HALTs on a *missing*
# test; it only fails if the baseline finds genuinely broken prod (correct).
#
# ── Step 6a: the dialer VM must run the merged voicebot code (ga-2kaan2) ──────
# Sits BEFORE the prod test on purpose: a story held here would otherwise re-run
# the prod test (and re-post its NO_HARNESS warning) every cycle for nothing, and
# stays ahead of Step 7 so the refino-metadata warning is not re-posted either.
#
# Only a merge whose own delta touches the voicebot (or a lib/ file in its
# closure) asks; every other merge never calls the script nor touches the VM.
# The contract is read-only (no ssh): exit 0 em dia (md5 read ON the VM) /
# 10 pendente / 20 falhou — see voicebot_vm_status for how "não sei" is treated.
#   ok        -> proceed; a delivery:pending-vm left by an earlier cycle is removed
#   pending   -> HOLD: delivery:pending-vm + comment. NEVER closed: "done" with the
#   unknown      VM on old code is exactly what this step exists to stop. Re-asked
#                every cycle; the story proceeds on its own once the VM is em dia.
#                Pending > 24h -> ONE mail to the Mayor (the sync itself only
#                alarms from 4h on, via its digest; this ceiling catches a sync
#                that stopped alarming).
#   failed    -> delivery:failed (stdout + the state file's `detail` in the comment)
#   no script -> the contract is not in this checkout yet (wa-y0su67 not in main):
#                behave as before, with a comment — no dependency on merge order.
#                EXCEPT for a story that already carries a VM hold (delivery:pending-vm,
#                or a failed hold this gate recorded): there "could not ask" holds as
#                unknown, it never releases — a vanished script is not "em dia".
# Before any mutation the bead is re-read (story_bead_closed_now, ga-rugqks): the delta
# and closure (<=60s) and --status (<=30s) run after Step 5b's last check, and the likeliest
# way a hold ENDS — the Mayor deploys the VM by hand and closes the story — lands there.
# One comment/nudge per CHANGE of state, not per cycle: the fingerprint
# (verdict|reason) lives in $GC_CITY/.gc/runtime/voicebot-vm-hold/<story>.state.
# Selectors that must keep seeing a held story: Step 1 (story:approved +
# gate:passed stay), merged-bead-janitor's delivery-active guard and
# approved-state-reconciler's delivery-retry rule both know delivery:pending-vm.
# Consumers in the WA repo (outside this tree) that do not mention delivery:pending-vm at
# all: painel_visibilidade.py and autoheal_escalation_watch.py. Checked (ga-1jv274): a held
# story keeps only story:approved + gate:passed + delivery:pending-vm (the hold drops
# delivery:running), so autoheal still sees it live through GATE_LIVE (gate:passed), but the
# painel's rota-vazia allowlist (_ROTA_VAZIA_DELIVERY_ACTIVE_LABELS) does not — past its 15min
# grace the story reads as unrouted. Fix lives in the WA repo, tracked in wa-oel78x (it has to
# land with or before wa-y0su67, or the first held story trips the painel).
# Non-story beads: Step 1b vetoes a close while delivery:pending-vm is on the bead, but it never
# SETS or RELEASES the hold and never asks the VM (see its header). quality-gate-dispatcher.sh,
# which closes most non-story beads, does not ask either: ga-wye9vt.
VM_HOLD_DIR="$GC_CITY/.gc/runtime/voicebot-vm-hold"
VM_HOLD_FILE="$VM_HOLD_DIR/$STORY_ID.state"
VM_SCRIPT="${VOICEBOT_VM_SYNC_SCRIPT:-$RUNTIME_DIR/scripts/voicebot_vm_sync.py}"
VM_ON_BEAD=0;     case ",$STORY_LABELS," in *",delivery:pending-vm,"*) VM_ON_BEAD=1 ;; esac
VM_FAILED_ON_BEAD=0; case ",$STORY_LABELS," in *",delivery:failed,"*) VM_FAILED_ON_BEAD=1 ;; esac
VM_PREV_FP="$(voicebot_vm_state_get "$VM_HOLD_FILE" fp)"
# Is a VM hold ALREADY on this story? The pending label says so; a failed hold only shows in the
# state this gate wrote (delivery:failed alone proves nothing — prod-test and deploy failures
# carry it too, and those stories must not be held on the VM gate).
VM_HOLDING=0
[ "$VM_ON_BEAD" = "1" ] && VM_HOLDING=1
case "$VM_PREV_FP" in failed\|*) VM_HOLDING=1 ;; esac
voicebot_vm_delta_touched "$RUNTIME_DIR" "$MERGE_PRE_MAIN" "$MERGE_SHA"
# What the comments/mail say the merge does to the VM follows the verdict: "mexe" only when
# the delta was PROVEN to reach it. "unknown" (delta unreadable, closure not computable) is
# "pode mexer" — a hedge, never the flat claim (root-class:error-vs-empty, gate fix-attempt 1).
VM_TOUCH="pode mexer"
if [ "$VM_DELTA_VERDICT" = "yes" ]; then VM_TOUCH="mexe"; fi
if [ "$VM_DELTA_VERDICT" = "no" ] || { [ ! -f "$VM_SCRIPT" ] && [ "$VM_HOLDING" != "1" ]; }; then
  # Nothing to ask (the delta was READ and is clean) or nobody to ask and nothing held (contract
  # absent, never held). A delta proven clean makes an old delivery:pending-vm describe nothing
  # true: drop it. (A held story whose script vanished does NOT come here — see the else branch.)
  if story_bead_closed_now "$STORY_STORE" "$STORY_ID"; then
    log "Story $STORY_ID was closed while the VM check was being prepared — skipping, no mutation (ga-rugqks)."
    continue
  fi
  if [ "$VM_ON_BEAD" = "1" ] && [ "$DRY_RUN" != "1" ]; then
    bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:pending-vm" -q 2>/dev/null \
      || warn "Could not remove delivery:pending-vm from $STORY_ID — the label is stale; Step 8 tries again when the story closes (ga-2kaan2)."
  fi
  if [ "$VM_DELTA_VERDICT" = "no" ]; then
    log "VM do voicebot: nada a verificar para $STORY_ID — $VM_DELTA_WHY."
  else
    VM_FP="absent|$VM_SCRIPT"
    warn "VM do voicebot não verificada para $STORY_ID: contrato ausente ($VM_SCRIPT não existe; $VM_DELTA_WHY). Entrega segue como antes (ga-2kaan2)."
    if [ "$DRY_RUN" = "1" ]; then
      log "DRY_RUN=1 — WOULD: comment $STORY_ID 'VM do voicebot não verificada: contrato ausente'"
    elif [ "$(voicebot_vm_state_get "$VM_HOLD_FILE" fp)" != "$VM_FP" ]; then
      if bd -C "$STORY_STORE" comment "$STORY_ID" "VM do voicebot não verificada: contrato ausente (ga-2kaan2). Este merge $VM_TOUCH no que roda na VM do discador ($VM_DELTA_WHY), mas $VM_SCRIPT não existe neste checkout — possivelmente a wa-y0su67 ainda não entrou no main (ou este checkout está atrás dele, ou VOICEBOT_VM_SYNC_SCRIPT aponta pro lugar errado). A entrega segue como antes e NÃO prova que a VM roda o código novo; se a VM precisar do deploy, ele é manual até o contrato existir." 2>/dev/null; then
        voicebot_vm_state_put "$VM_HOLD_DIR" "$VM_HOLD_FILE" "$VM_FP" "$(date +%s)" 0 \
          || warn "não consegui gravar o estado do hold da VM ($VM_HOLD_FILE) — o comentário 'contrato ausente' será repostado a cada ciclo (ga-2kaan2)."
      fi
    fi
  fi
else
  voicebot_vm_status "$VM_SCRIPT" "${VOICEBOT_VM_STATUS_TIMEOUT_S:-30}"
  if story_bead_closed_now "$STORY_STORE" "$STORY_ID"; then
    log "Story $STORY_ID was closed while the VM status was being read — skipping, no mutation (ga-rugqks)."
    continue
  fi
  VM_NOW="$(date +%s)"
  VM_SINCE="$(voicebot_vm_state_get "$VM_HOLD_FILE" since)"
  VM_MAILED="$(voicebot_vm_state_get "$VM_HOLD_FILE" mailed)"
  # The 24h clock runs from the first cycle the VM was NOT proven; a contrato-ausente
  # entry is not that, so it never seeds the clock.
  case "$VM_PREV_FP" in absent\|*) VM_SINCE=""; VM_MAILED="" ;; esac
  case "$VM_SINCE" in
    ''|*[!0-9]*)
      # A recorded hold whose `since` cannot be read restarts the 24h clock; say so.
      case "$VM_PREV_FP" in
        ''|absent\|*) ;;
        *) warn "estado do hold da VM de $STORY_ID com since ilegível ('${VM_SINCE:-vazio}') — o relógio de 24h do mail ao Mayor recomeça agora (ga-2kaan2)." ;;
      esac
      VM_SINCE="$VM_NOW" ;;
  esac
  [ "$VM_MAILED" = "1" ] || VM_MAILED=0
  # Digits are dropped from the fingerprint: a status such as "ligação em curso há
  # 3 min" changes every cycle and would otherwise re-comment (and, for failed,
  # re-nudge) on every sweep. A different WORDING is still a new state.
  VM_FP="$VM_VERDICT|${VM_REASON//[0-9]/}"
  VM_AUTHOR="$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")"
  case "$VM_VERDICT" in
    ok)
      log "VM do voicebot em dia para $STORY_ID ($VM_DELTA_WHY): $VM_REASON"
      case "$VM_PREV_FP" in failed\|*)
        [ "$DRY_RUN" = "1" ] || bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:failed" -q 2>/dev/null \
          || warn "Could not remove delivery:failed from $STORY_ID — the label is stale; Step 8 tries again when the story closes (ga-2kaan2)." ;;
      esac
      if [ "$VM_ON_BEAD" = "1" ]; then
        if [ "$DRY_RUN" = "1" ]; then
          log "DRY_RUN=1 — WOULD: bd label remove $STORY_ID delivery:pending-vm + comment (VM em dia)"
        else
          # The comment says what the removal DID: a failed one is a WARN and a comment that does
          # not claim the label is gone (gate fix-attempt 3, ga-onxu8f — same class as the hold-add).
          VM_RM_NOTE="delivery:pending-vm removido"
          bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:pending-vm" -q 2>/dev/null || {
            warn "Could not remove delivery:pending-vm from $STORY_ID — the label is stale; Step 8 tries again when the story closes (ga-2kaan2)."
            VM_RM_NOTE="NÃO consegui remover delivery:pending-vm (o Step 8 tenta de novo ao fechar a story)"
          }
          bd -C "$STORY_STORE" comment "$STORY_ID" "VM do voicebot agora em dia (ga-2kaan2): $VM_REASON. $VM_RM_NOTE; a entrega segue para o teste de prod." 2>/dev/null || true
        fi
      fi
      [ "$DRY_RUN" = "1" ] || rm -f "$VM_HOLD_FILE" 2>/dev/null \
        || warn "Could not clear the VM hold state $VM_HOLD_FILE for $STORY_ID — a later, unrelated hold on this story would inherit its 24h clock and mailed flag; Step 8 removes it again when the story closes (ga-2kaan2)."
      ;;
    failed)
      VM_DETAIL=""
      VM_STATE_JSON="${VOICEBOT_VM_SYNC_STATE:-$RUNTIME_DIR/shared/data/voicebot_vm_sync_state.json}"
      if [ -f "$VM_STATE_JSON" ]; then
        VM_DETAIL="$(jq -r '(.detail // empty) | tostring | .[0:1500]' "$VM_STATE_JSON" 2>/dev/null || true)"
      fi
      err "VM do voicebot FALHOU para $STORY_ID ($VM_DELTA_WHY): $VM_REASON ${VM_DETAIL:+— detail: $VM_DETAIL}"
      if [ "$DRY_RUN" = "1" ]; then
        log "DRY_RUN=1 — WOULD: delivery:failed + comment (stdout + state detail) + nudge author/Mayor; story:done WITHHELD"
      else
        # Add the hold label BEFORE releasing delivery:running: remove-then-add leaves an
        # instant in which a janitor sweep sees neither (nothing says a delivery owns the story).
        # And only a CONFIRMED hold label (the add's rc 0, or already on the bead per the Step-1
        # snapshot) lets go of anything: a story left story:approved + gate:passed with no
        # delivery:* label is exactly what merged-bead-janitor force-closes with story:done while
        # the VM runs old code (gate fix-attempt 3, ga-onxu8f). Unconfirmed -> keep
        # delivery:running (Step 1 skips a locked story until the stale ceiling, ga-015qqe, renews
        # it), keep the opposite hold, and announce / record nothing: no comment, no nudge, no
        # fingerprint for a hold the bead does not carry.
        VM_HOLD_PLACED=0
        if [ "$VM_FAILED_ON_BEAD" = "1" ] || bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:failed" -q 2>/dev/null; then
          VM_HOLD_PLACED=1
          bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
          [ "$VM_ON_BEAD" = "1" ] && bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:pending-vm" -q 2>/dev/null || true
        fi
        VM_STORE_FP="$VM_PREV_FP"
        if [ "$VM_HOLD_PLACED" != "1" ]; then
          warn "Could not write delivery:failed on $STORY_ID — keeping delivery:running as the lock (the stale ceiling, ga-015qqe, renews it); story:done stays withheld, and no comment, nudge or hold state claims a hold the bead does not carry (ga-2kaan2)."
        elif [ "$VM_PREV_FP" != "$VM_FP" ]; then
          if bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery FAILED (ga-2kaan2, VM do voicebot): este merge $VM_TOUCH no que roda na VM do discador ($VM_DELTA_WHY) e o sync da VM FALHOU.
Status: $VM_REASON
Saída do voicebot_vm_sync.py --status:
${VM_STDOUT:-<vazia>}
${VM_STDERR:+stderr do voicebot_vm_sync.py --status:
$VM_STDERR
}detail (voicebot_vm_sync_state.json): ${VM_DETAIL:-<sem detail no state>}

story:done SEGURADO — a VM não roda o código novo. NÃO-TERMINAL: a entrega reconsulta a cada ciclo e segue sozinha quando o --status der exit 0. Conserte o deploy da VM (voicebot_vm_sync.py), não reverta o merge." 2>/dev/null; then
            VM_STORE_FP="$VM_FP"
            if [ -n "$VM_AUTHOR" ] && [ "$VM_AUTHOR" != "null" ]; then
              gc --city "$GC_CITY" session nudge "$VM_AUTHOR" \
                "DELIVERY HELD for story $STORY_ID: o sync da VM do voicebot FALHOU ($VM_REASON). story:done segurado. Veja os comentários do bead." \
                --delivery wait-idle 2>/dev/null || warn "Could not nudge author $VM_AUTHOR"
            fi
            gc --city "$GC_CITY" session nudge mayor \
              "DELIVERY HELD ($STORY_ID, rig $RIG): o sync da VM do voicebot FALHOU — $VM_REASON ${VM_DETAIL:+(detail: $VM_DETAIL)}. story:done segurado (ga-2kaan2)." \
              2>/dev/null || true
          else
            warn "Could not comment VM sync failure on $STORY_ID — fingerprint not stored, the next cycle retries the comment + nudge."
          fi
        fi
        voicebot_vm_state_put "$VM_HOLD_DIR" "$VM_HOLD_FILE" "$VM_STORE_FP" "$VM_SINCE" "$VM_MAILED" \
          || warn "não consegui gravar o estado do hold da VM ($VM_HOLD_FILE) — sem ele o teto de 24h do mail ao Mayor e a deduplicação de comentário não funcionam neste ciclo (ga-2kaan2)."
      fi
      # wa-uthi: non-terminal (delivery:failed is re-picked every cycle) — no push.
      warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID held on a FAILED VM sync."
      continue
      ;;
    *)
      # pending | unknown — "não sei" is held exactly like pending (never em dia).
      warn "VM do voicebot NÃO provada para $STORY_ID ($VM_VERDICT; $VM_DELTA_WHY): $VM_REASON — story:done SEGURADO (ga-2kaan2)."
      VM_MAIL_DUE=0
      [ $((VM_NOW - VM_SINCE)) -ge "${VOICEBOT_VM_PENDING_MAIL_AFTER_S:-86400}" ] && VM_MAIL_DUE=1
      if [ "$DRY_RUN" = "1" ]; then
        log "DRY_RUN=1 — WOULD: bd label add $STORY_ID delivery:pending-vm + comment ($VM_REASON); story:done WITHHELD, re-asked next cycle (Mayor mail due: $VM_MAIL_DUE)"
      else
        # Hold label first, then release delivery:running — and only when the hold label is
        # CONFIRMED (see the failed branch above: unconfirmed keeps the lock, keeps the opposite
        # hold, announces and records nothing).
        # VM_ON_BEAD is the Step-1 label SNAPSHOT: if the label was removed since, this add is
        # skipped and the next cycle (fresh snapshot) puts it back — a one-cycle gap, accepted on
        # purpose: re-adding every cycle would cost a bd write per held story per sweep. A label
        # the snapshot says is there counts as confirmed; one this branch tries to write counts
        # only if the write returned 0.
        VM_HOLD_PLACED=0
        if [ "$VM_ON_BEAD" = "1" ] || bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:pending-vm" -q 2>/dev/null; then
          VM_HOLD_PLACED=1
          bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
          case "$VM_PREV_FP" in failed\|*)
            bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:failed" -q 2>/dev/null || true ;;
          esac
        fi
        VM_STORE_FP="$VM_PREV_FP"
        if [ "$VM_HOLD_PLACED" != "1" ]; then
          warn "Could not write delivery:pending-vm on $STORY_ID — keeping delivery:running as the lock (the stale ceiling, ga-015qqe, renews it); story:done stays withheld, and no comment or hold state claims a hold the bead does not carry (ga-2kaan2)."
        elif [ "$VM_PREV_FP" != "$VM_FP" ]; then
          if bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery HELD (ga-2kaan2, VM do voicebot): este merge $VM_TOUCH no que roda na VM do discador ($VM_DELTA_WHY) e a VM NÃO está provada igual ao main.
Status: $VM_REASON
${VM_STDOUT:+Saída do voicebot_vm_sync.py --status:
$VM_STDOUT
}${VM_STDERR:+stderr do voicebot_vm_sync.py --status:
$VM_STDERR
}
story:done SEGURADO — fechar agora seria declarar 'done' com a VM rodando código velho. NÃO-TERMINAL: o label delivery:pending-vm fica no bead e a entrega reconsulta o --status a cada ciclo; quando der exit 0 o label sai e a entrega segue sozinha. Pendente por mais de 24h, o Mayor recebe um mail." 2>/dev/null; then
            VM_STORE_FP="$VM_FP"
          else
            warn "Could not comment the VM hold on $STORY_ID — fingerprint not stored, the next cycle retries the comment."
          fi
        fi
        if [ "$VM_MAIL_DUE" = "1" ] && [ "$VM_MAILED" != "1" ]; then
          # The reader is the Mayor deciding what to do: a date, not a bare epoch.
          # `date -r` is the BSD/macOS spelling, `-d @` the GNU one; if neither
          # parses, fall back to the epoch rather than let a cosmetic step abort.
          VM_SINCE_HUMAN="$(date -u -r "$VM_SINCE" '+%Y-%m-%d %H:%MZ' 2>/dev/null || date -u -d "@$VM_SINCE" '+%Y-%m-%d %H:%MZ' 2>/dev/null || echo "epoch $VM_SINCE")"
          if gc --city "$GC_CITY" mail send mayor \
               -s "VM do voicebot pendente há mais de 24h: $STORY_ID" \
               -m "$(printf 'A story %s (rig %s) está com story:done SEGURADO desde %s: o merge %s no voicebot e a VM do discador não está provada igual ao main.\n\nÚltimo status: %s\n\nA entrega reconsulta voicebot_vm_sync.py --status a cada ciclo e segue sozinha quando virar exit 0. Se o sync parou de avisar, é isto que o teto de 24h pega.\n\nBead: %s   Store: %s' "$STORY_ID" "$RIG" "$VM_SINCE_HUMAN" "$VM_TOUCH" "$VM_REASON" "$STORY_ID" "$STORY_STORE")" \
               2>/dev/null; then
            VM_MAILED=1
          else
            warn "Could not mail Mayor the >24h VM-pending escalation for $STORY_ID — the next cycle retries."
          fi
        fi
        voicebot_vm_state_put "$VM_HOLD_DIR" "$VM_HOLD_FILE" "$VM_STORE_FP" "$VM_SINCE" "$VM_MAILED" \
          || warn "não consegui gravar o estado do hold da VM ($VM_HOLD_FILE) — sem ele o teto de 24h do mail ao Mayor e a deduplicação de comentário não funcionam neste ciclo (ga-2kaan2)."
      fi
      # wa-uthi: non-terminal (re-asked every cycle) — no push; the Mayor mail above is the >24h ceiling.
      warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID held on the VM do voicebot ($VM_VERDICT)."
      continue
      ;;
  esac
fi

if [ "$NO_HARNESS" = "1" ]; then
  UNTESTED_REASON="rig '$RIG' has no prod-test harness"
  UNTESTED_FOLLOWUP="a real prod-test harness for rig '$RIG' is needed (ga-dqp DESTINY item)"
  warn "Skipping prod test — $UNTESTED_REASON (delivery:untested, ga-dqp interim). Flow never stops."
  if [ "$DRY_RUN" = "1" ]; then
    log "DRY_RUN=1 — WOULD SKIP PROD TEST ($UNTESTED_REASON); WOULD SET delivery:untested (no NTFY — terminal-only push policy wa-uthi)"
  else
    bd -C "$STORY_STORE" label add "$STORY_ID" "delivery:untested" -q 2>/dev/null || true
    bd -C "$STORY_STORE" comment "$STORY_ID" "WARNING: prod test skipped — $UNTESTED_REASON.
Story is being marked story:done with delivery:untested label.
FOLLOW-UP: $UNTESTED_FOLLOWUP." 2>/dev/null || true
    # wa-uthi: NO push here. "delivery:untested" is a non-terminal warning; the
    # single terminal push fires at story:done (Step 8). Mid-flow warnings are
    # suppressed so Athos only gets pushed on terminal outcomes.
  fi
else
  # Rig HAS a harness → run it. Baseline-only (no STORY_ID) when the
  # story-specific test is absent; full (with STORY_ID) when it exists.
  if [ "$STORY_TEST_MISSING" = "1" ]; then
    TEST_STORY_ID=""
    TEST_MODE_DESC="rig baseline harness only — no story-specific test (ga-857v FIX 2)"
  else
    TEST_STORY_ID="$STORY_ID"
    TEST_MODE_DESC="rig harness + story-specific test (story-${STORY_ID}.sh)"
  fi
  if [ "$DRY_RUN" = "1" ]; then
    log "DRY_RUN=1 — WOULD RUN PROD TEST: STORY_ID='$TEST_STORY_ID' bash $PROD_TEST_SCRIPT ($TEST_MODE_DESC)"
  else
    log "Running prod test: $PROD_TEST_SCRIPT (STORY_ID='$TEST_STORY_ID'; $TEST_MODE_DESC) ..."
    TEST_OUTPUT=$(STORY_ID="$TEST_STORY_ID" bash "$PROD_TEST_SCRIPT" 2>&1) && TEST_RC=$? || TEST_RC=$?
    log "Test output: $TEST_OUTPUT"

    if [ "$TEST_RC" -ne 0 ]; then
      err "Prod test FAILED (rc=$TEST_RC)"
      bd -C "$STORY_STORE" label remove "$STORY_ID" "delivery:running" -q 2>/dev/null || true
      bd -C "$STORY_STORE" label add    "$STORY_ID" "delivery:failed" -q 2>/dev/null || true
      bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery FAILED: prod test did not pass.
Script: $PROD_TEST_SCRIPT ($TEST_MODE_DESC)
Exit code: $TEST_RC
Output:
$TEST_OUTPUT

HALT — do NOT auto-revert (DB migration risk). Investigate the failure, fix forward, and re-run delivery." 2>/dev/null || true

      # Escalate: notify author (from bead)
      AUTHOR=$(echo "$STORY" | jq -r '.assignee // .created_by // ""' 2>/dev/null || echo "")
      if [ -n "$AUTHOR" ] && [ "$AUTHOR" != "null" ]; then
        gc --city "$GC_CITY" session nudge "$AUTHOR" \
          "DELIVERY FAILED for story $STORY_ID ($STORY_TITLE). Prod test failed (exit $TEST_RC). See bead comments. DO NOT auto-revert — investigate and fix forward." \
          --delivery wait-idle 2>/dev/null || warn "Could not nudge author $AUTHOR"
      fi

      # wa-uthi: non-terminal (delivery:failed re-picked every cycle — retries, no
      # exhaustion counter) — no push to Athos. The author is nudged above; Athos
      # only hears terminal outcomes (story:done or definitive rejection).
      warn "SUPPRESSED PUSH (wa-uthi non-terminal/retries): story $STORY_ID prod test FAILED (rc=$TEST_RC) — author nudged."
      continue
    fi

    log "Prod test PASS ($TEST_MODE_DESC)"
  fi
fi

# ── Step 7: Verify refino criteria from story metadata ────────────────────────
# The story bead has metadata fields set by /refino:
#   story.estrela_guia, story.equilibrios, story.dashboard
# These are already codified in the story bead — we verify they are present
# and non-empty (the actual criteria were verified by the prod test above).
if [ "$DRY_RUN" = "1" ]; then
  log "DRY_RUN=1 — WOULD VERIFY refino criteria (story.estrela_guia, story.equilibrios, story.dashboard)"
else
  log "Verifying refino criteria metadata ..."
  STORY_META=$(bd -C "$STORY_STORE" show "$STORY_ID" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | .metadata // {}' 2>/dev/null || echo "{}")

  ESTRELA=$(echo "$STORY_META" | jq -r '.["story.estrela_guia"] // ""')
  EQUILIBRIOS=$(echo "$STORY_META" | jq -r '.["story.equilibrios"] // ""')
  DASHBOARD=$(echo "$STORY_META" | jq -r '.["story.dashboard"] // ""')

  MISSING_META=""
  [ -z "$ESTRELA" ] && MISSING_META="$MISSING_META story.estrela_guia"
  [ -z "$EQUILIBRIOS" ] && MISSING_META="$MISSING_META story.equilibrios"
  [ -z "$DASHBOARD" ] && MISSING_META="$MISSING_META story.dashboard"

  if [ -n "$MISSING_META" ]; then
    warn "Missing refino criteria fields:$MISSING_META — story lacks /refino metadata"
    bd -C "$STORY_STORE" comment "$STORY_ID" "Delivery WARNING: missing refino metadata fields:$MISSING_META. /refino may not have been run. Story marked done but refino incomplete." 2>/dev/null || true
  else
    log "Refino criteria present: estrela_guia, equilibrios, dashboard"
  fi
fi

# ── Step 8: Mark story:done ────────────────────────────────────────────────────
DELIVERY_END=$(date +%s)
ELAPSED=$((DELIVERY_END - DELIVERY_START))

# ga-njpnhv: which terminal writes did NOT land (read back), space-separated; empty = all did.
# Reset per story, and so is the degraded latch: one story's outage must not make the next
# story's writes single-attempt.
TERMINAL_WRITE_FAIL=""
STORY_DONE_LANDED=0
DELIVERY_WRITE_DEGRADED=0

if [ "$DRY_RUN" = "1" ]; then
  log "DRY_RUN=1 — WOULD: bd label add $STORY_ID story:done, then (read back) label remove $STORY_ID delivery:running"
  log "DRY_RUN=1 — WOULD: bd comment $STORY_ID 'Delivery COMPLETE...'"
  log "DRY_RUN=1 — notify 'Story $STORY_ID done'"
  # ga-i53ua: durable terminal — the data-level close that takes the executed
  # story OUT of Aprovadas and INTO Done (label-only story:done never sufficed).
  log "DRY_RUN=1 — WOULD: bd label remove $STORY_ID story:approved (leave Aprovadas)"
  log "DRY_RUN=1 — WOULD: bd label remove $STORY_ID story:in-flight"
  log "DRY_RUN=1 — WOULD: bd close $STORY_ID -r 'Story DELIVERED … (ga-i53ua durable terminal; delivery close_reason → painel Done)'"
else
  # ga-njpnhv: story:done FIRST, and only a story:done that reads back releases the lock.
  # Before: the lock was released, then the label added with `|| true` -- a lost add left
  # the story with NEITHER (the next sweep re-delivered it from scratch) while the log said
  # "set". delivery:running stays when story:done did not land: it is the lock every sweep
  # already respects (a stale one is renewed and re-processed, ga-015qqe).
  if delivery_label_add "$STORY_ID" "story:done"; then
    STORY_DONE_LANDED=1
    delivery_label_remove "$STORY_ID" "delivery:running" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:delivery:running"
  else
    TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:story:done"
  fi
  # What the comment and the push below may claim follows what actually landed.
  if [ "$STORY_DONE_LANDED" = "1" ]; then
    DONE_HEAD="Delivery COMPLETE. story:done"
    DONE_TITLE="Story DONE"; DONE_PRIO=2
  else
    DONE_HEAD="Delivery DEPLOYED, but the story:done label did NOT land (ga-njpnhv) — this bead is NOT marked done"
    DONE_TITLE="Story deployed, NOT marked done"; DONE_PRIO=4
  fi

  # wa-wzvg: detect Pilot origin (durable "pilot:dispatched" label set by the
  # Pilot when it autonomously pulled the story). Used to differentiate the
  # terminal DONE push so Athos can tell autonomous Pilot deliveries apart.
  PILOT_ORIGIN=0
  if echo "$STORY_LABELS" | grep "pilot:dispatched" >/dev/null; then
    PILOT_ORIGIN=1
  else
    BEAD_LABELS_NOW=$(bd -C "$STORY_STORE" show "$STORY_ID" --json 2>/dev/null \
      | jq -r 'if type=="array" then .[0] else . end | (.labels // []) | join(",")' 2>/dev/null || echo "")
    echo "$BEAD_LABELS_NOW" | grep "pilot:dispatched" >/dev/null && PILOT_ORIGIN=1 || true
  fi
  PILOT_PREFIX=""
  [ "$PILOT_ORIGIN" = "1" ] && PILOT_PREFIX="🤖 [Pilot] "

  # ga-vmq1i: was the daemon actually serving this deploy ever confirmed live?
  # Orthogonal to which prod-test path ran below — apply to both branches.
  # Only "verified" (positive restart+fresh), "not_applicable" (structurally
  # nothing live to check), and (ga-y108i) "asset_served_per_request" (a
  # rig-declared no_restart_paths glob structurally proved the change safe —
  # see daemon-refresh.sh header point 8) may stay silent; everything else
  # gets an explicit, queryable label so "delivery:tested" alone can never be
  # read as "daemon confirmed live" the way the bug's own incident (wa-3dfnw)
  # was misread.
  case "$REFRESH_PROOF" in
    verified|not_applicable|asset_served_per_request) : ;;
    # ga-j3lh6p: Step 5b released this story because every still-stale daemon is
    # notify_only_locked AND has no call-graph path to a symbol the merge
    # changed. That is a THIRD answer — not "verified" (nothing was restarted;
    # the daemon really is still stale) and not "unverified" (we DID check and
    # judged it not needed). delivery:daemon-unverified means "could not check";
    # putting this case under it would make two different facts one label, and
    # tell Athos "may still be dormant" about something the system judged safe.
    symbol_unreachable_locked) delivery_label_add "$STORY_ID" "delivery:daemon-stale-locked" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:delivery:daemon-stale-locked" ;;
    # ga-xrn8ni: same third answer, on human- rather than automation-attested
    # evidence — a human, not daemon-refresh.sh, confirmed the still-stale
    # daemon(s) unreachable for this exact merge. Own label, own tier: folding
    # it into symbol_unreachable_locked would claim notify_only_locked status
    # this daemon may not have (it may just be SENSITIVE with no drain path).
    symbol_unreachable_human_confirmed) delivery_label_add "$STORY_ID" "delivery:daemon-stale-human-confirmed" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:delivery:daemon-stale-human-confirmed" ;;
    # ga-65o94h: same third answer, on the helper's closure-only evidence — the
    # still-stale daemon(s) are not locked (they CAN be restarted) but only
    # share an import closure with the merge and have no call-graph path to a
    # changed symbol. Own label, own tier: folding it into symbol_unreachable_
    # locked would claim notify_only_locked status they do not have, and folding
    # it into delivery:daemon-unverified would say "may still be dormant" about
    # something the system checked and judged not needed.
    symbol_unreachable_closure_only) delivery_label_add "$STORY_ID" "delivery:daemon-stale-closure-only" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:delivery:daemon-stale-closure-only" ;;
    *) delivery_label_add "$STORY_ID" "delivery:daemon-unverified" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:delivery:daemon-unverified" ;;
  esac

  # UNTESTED terminal success is now NO_HARNESS=1 ONLY (ga-857v FIX 2: a missing
  # story-specific test runs the rig baseline → delivery:tested, handled below).
  if [ "$NO_HARNESS" = "1" ]; then
    DONE_TEST_LINE="SKIPPED — rig '$RIG' has no prod-test harness (interim policy per ga-dqp)."
    DONE_NOTE="a real prod-test harness for this rig is a DESTINY follow-up item."
    DONE_PUSH_TAIL="prod test SKIPPED (no harness for $RIG)"
    delivery_comment "$STORY_ID" "$DONE_HEAD (delivery:untested).
Rig: $RIG
Deploy: $DEPLOY_CMD
Prod test: $DONE_TEST_LINE
Elapsed: ${ELAPSED}s
$(refino_criteria_status_line "${MISSING_META:-}")
NOTE: $DONE_NOTE" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL comment:delivery-complete"
    # wa-uthi: TERMINAL SUCCESS (story:done) — push KEPT. wa-wzvg: Pilot-differentiated.
    notify -t "${PILOT_PREFIX}${DONE_TITLE} (untested)" -p "$DONE_PRIO" "${PILOT_PREFIX}Story $STORY_ID ($STORY_TITLE) — deployed, $DONE_PUSH_TAIL" 2>/dev/null || true
  else
    # delivery:tested — rig harness passed (full when a story-specific test exists,
    # baseline-only when it does not — ga-857v FIX 2). Add an explicit
    # delivery:tested label so the tested state is queryable (acceptance wording).
    delivery_label_add "$STORY_ID" "delivery:tested" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL add:delivery:tested"
    if [ "$STORY_TEST_MISSING" = "1" ]; then
      DONE_TEST_LINE="$PROD_TEST_SCRIPT — rig BASELINE harness only, no story-specific test (ga-857v FIX 2)"
      DONE_PUSH_TAIL="deployed + baseline-tested in prod"
    else
      DONE_TEST_LINE="$PROD_TEST_SCRIPT (STORY_ID=$STORY_ID)"
      DONE_PUSH_TAIL="deployed + tested in prod"
    fi
    # ga-vmq1i (THE FIX): the prod-test harness passing proves the CODE TREE is
    # consistent — it says nothing about whether a live daemon is running it.
    # "deployed + tested in prod" wrongly implied both. Only override wording
    # when daemon liveness was NOT positively confirmed and there genuinely was
    # something live to check (not_applicable — e.g. no daemon serves this
    # change at all — keeps the wording above, since nothing false is claimed;
    # ga-y108i's asset_served_per_request is the same shape — a stronger,
    # policy-proven not_applicable, see daemon-refresh.sh header point 8).
    case "$REFRESH_PROOF" in
      verified|not_applicable|asset_served_per_request) : ;;
      # ga-j3lh6p: says exactly what is known and no more — a locked daemon IS
      # still on the old code; the analysis found no call-graph path from it to
      # anything this merge changed. Evidence, not proof.
      symbol_unreachable_locked) DONE_PUSH_TAIL="deployed + tested in prod; a notify_only_locked daemon still runs the old code — no call-graph path from it to a symbol this merge changed (evidence, not proof; see delivery:daemon-stale-locked)" ;;
      # ga-xrn8ni: same "evidence, not proof" honesty, for a human attestation
      # instead of the automated locked-cosmetic check.
      symbol_unreachable_human_confirmed) DONE_PUSH_TAIL="deployed + tested in prod; a daemon still runs the old code — a human confirmed no caller reaches a symbol this merge changed, recorded on this bead for this exact merge commit (evidence, not proof; see delivery:daemon-stale-human-confirmed)" ;;
      # ga-65o94h: same "evidence, not proof" honesty, for daemons that only
      # share an import closure with the merge (not locked, restartable).
      symbol_unreachable_closure_only) DONE_PUSH_TAIL="deployed + tested in prod; a daemon still runs the old code but only shares an import closure with this merge — no call-graph path from it to a symbol this merge changed (evidence, not proof; see delivery:daemon-stale-closure-only)" ;;
      *) DONE_PUSH_TAIL="deployed (rig harness passed); DAEMON LIVENESS NOT VERIFIED — merged code may still be dormant, see delivery:daemon-unverified" ;;
    esac
    delivery_comment "$STORY_ID" "$DONE_HEAD (delivery:tested).
Rig: $RIG
Deploy: $DEPLOY_CMD
Prod test: $DONE_TEST_LINE
Elapsed: ${ELAPSED}s
$(refino_criteria_status_line "${MISSING_META:-}")" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL comment:delivery-complete"
    # wa-uthi: TERMINAL SUCCESS (story:done) — push KEPT. wa-wzvg: Pilot-differentiated.
    notify -t "${PILOT_PREFIX}${DONE_TITLE}" -p "$DONE_PRIO" "${PILOT_PREFIX}Story $STORY_ID ($STORY_TITLE) — $DONE_PUSH_TAIL" 2>/dev/null || true
  fi
  # ga-njpnhv: the claim follows the read-back, never the attempt.
  if [ "$STORY_DONE_LANDED" = "1" ]; then
    log "story:done set on $STORY_ID"
  else
    err "story:done was NOT set on $STORY_ID — the write did not land (FAIL line above). Deployed and prod-tested, but NOT marked done: delivery:running is kept as the lock, and once it is stale (ga-015qqe) a later sweep re-processes this story."
  fi

  # ── ga-i53ua: DRIVE THE STORY TO ITS DURABLE TERMINAL STATE ─────────────────
  # THE BUG: the steps above add the story:done LABEL but never (a) remove the
  # highest cycle label story:approved, nor (b) CLOSE the bead. A delivered story
  # therefore stays OPEN at story:approved+story:done forever (proven on ga-w7wvm,
  # ga-v3z4z, ga-sefot — all PASS in story-delivery.jsonl yet still OPEN+approved).
  # The painel renders open story:approved beads in "Aprovadas" (cycle-column
  # query is open-only) and only routes CLOSED+delivery-reason beads to "Done"
  # (_closed_bead_belongs_in_done → _is_delivery_close). So an executed story is
  # never DATA-done; it just accretes a story:done label while sitting in Aprovadas.
  #
  # FORWARD FIX (this is what makes the executed story reach Done by DATA):
  #   (a) remove story:approved  → it is no longer in the Aprovadas open-query
  #   (b) remove story:in-flight → defensive (merge usually stripped it already)
  #   (c) bd close with a close_reason that the painel's _is_delivery_close
  #       recognizes as a DELIVERY (contains "Delivered"/"delivered"/"merged"/
  #       "done" — see painel_visibilidade.py _DELIVERY_CLOSE) and contains NO
  #       non-delivery word (stale/superseded/cancel/…), so the closed bead lands
  #       in Done. story:done LABEL is RETAINED — the Done column query uses --all,
  #       so the closed bead still appears there. This reproduces the known-good
  #       manual end-state (ref ga-mtlm6: story:approved removed + "merged" close).
  # Fully guarded: every step `|| true`. If close fails (e.g. cross-store no-op),
  # the merged-bead-janitor remains a backstop, but the story:approved REMOVAL
  # above still pulls the bead out of Aprovadas even if it stays open.
  delivery_label_remove "$STORY_ID" "story:approved" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:story:approved"
  delivery_label_remove "$STORY_ID" "story:in-flight" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:story:in-flight"
  # ga-iwv0: this terminal is reached only after the daemon-refresh verified the deploy is LIVE,
  # so clear any deploy-pending/failed markers left by an earlier halted attempt — the bead is
  # now genuinely deployed; stale markers must not linger on a delivered story.
  delivery_label_remove "$STORY_ID" "delivery:deploy-pending" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:delivery:deploy-pending"
  delivery_label_remove "$STORY_ID" "delivery:failed" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:delivery:failed"
  # ga-2kaan2: Step 6a already dropped a stale delivery:pending-vm, but with `|| true`; a failed
  # removal there must not leave a hold label on a story that is now delivered.
  delivery_label_remove "$STORY_ID" "delivery:pending-vm" || TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL remove:delivery:pending-vm"
  # wa-xokje: this story is genuinely delivered now — drop its halt-dedup
  # fingerprint (see Step 5b) so a FUTURE, unrelated halt on this same
  # STORY_ID (should one ever recur) is never silently matched against a
  # stale fingerprint from a completely different incident.
  rm -f "$GC_CITY/.gc/runtime/daemon-refresh-baseline/halt-fingerprint/$STORY_ID.txt" 2>/dev/null || true
  # ga-2kaan2: same for the VM-hold state (Step 6a) — a delivered story keeps no
  # fingerprint and no 24h clock behind it. Best-effort by construction: this is the
  # terminal step, so a cleanup must never be able to stop it (under `set -u` an
  # unset VM_HOLD_FILE would abort the close that follows).
  [ -z "${VM_HOLD_FILE:-}" ] || rm -f "$VM_HOLD_FILE" 2>/dev/null || true
  # ga-vmq1i: do not hardcode "verified in prod" here — DONE_PUSH_TAIL above is
  # already the single, accurate source of truth for what was actually
  # confirmed (including the NOT-verified case); repeating a blanket "verified"
  # claim in the same sentence would just contradict it.
  if [ "$STORY_DONE_LANDED" = "1" ]; then
    DELIVERY_CLOSE_REASON="Story DELIVERED — story:done (rig $RIG, ${DONE_PUSH_TAIL:-delivered}). Closed by story-delivery (ga-i53ua durable terminal)."
  else
    DELIVERY_CLOSE_REASON="Story DELIVERED — deployed (rig $RIG, ${DONE_PUSH_TAIL:-delivered}), but the story:done label did NOT land (ga-njpnhv). Closed by story-delivery (ga-i53ua durable terminal)."
  fi
  CLOSE_STATUS_NOW=$(bd -C "$STORY_STORE" show "$STORY_ID" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | .status // "open"' 2>/dev/null || echo "open")
  if [ "$CLOSE_STATUS_NOW" != "closed" ]; then
    if delivery_close "$STORY_ID" "$DELIVERY_CLOSE_REASON"; then
      log "Story $STORY_ID CLOSED (delivery terminal: story:approved removed; delivery close_reason → painel Done)."
    else
      TERMINAL_WRITE_FAIL="$TERMINAL_WRITE_FAIL close"
      warn "Could not close story $STORY_ID at delivery terminal (non-fatal; story:approved already removed so it leaves Aprovadas; merged-bead-janitor backstops the close)."
    fi
  else
    log "Story $STORY_ID already closed — story:approved removed; delivery terminal idempotent."
  fi
  [ -z "$TERMINAL_WRITE_FAIL" ] || err "FAIL: terminal writes for $STORY_ID that did NOT land:$TERMINAL_WRITE_FAIL (each has its own FAIL line above with bd's stderr)"
fi

# ── Step 9: Log to story-delivery.jsonl ───────────────────────────────────────
# Determine result classification. ga-857v FIX 2: untested is NO_HARNESS only;
# a missing story-specific test now runs the rig baseline → PASS (tested).
if [ "$DRY_RUN" = "1" ]; then
  DELIVERY_RESULT="dry_run"
elif [ "$STORY_DONE_LANDED" != "1" ]; then
  # ga-njpnhv: deployed, but story:done never read back. "PASS" here was the false claim;
  # the name carries FAIL so gate-health-monitor's [DELIVERY-FAIL] alarm picks it up as is.
  DELIVERY_RESULT="PASS_TERMINAL_WRITE_FAIL"
elif [ "$NO_HARNESS" = "1" ]; then
  DELIVERY_RESULT="PASS_UNTESTED"
else
  DELIVERY_RESULT="PASS"
fi
mkdir -p "$(dirname "$DELIVERY_LOG")"
jq -c -n \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg story_id "$STORY_ID" \
  --arg story_title "$STORY_TITLE" \
  --arg rig "$RIG" \
  --arg result "$DELIVERY_RESULT" \
  --arg deploy_cmd "$DEPLOY_CMD" \
  --arg prod_test "$PROD_TEST_SCRIPT" \
  --argjson elapsed_s "$ELAPSED" \
  --arg dry_run "$DRY_RUN" \
  --arg terminal_failed "${TERMINAL_WRITE_FAIL# }" \
  '{ts: $ts, event: "delivery_complete", story_id: $story_id, story: $story_id, story_title: $story_title,
    rig: $rig, result: $result, deploy_cmd: $deploy_cmd, prod_test: $prod_test,
    elapsed_s: $elapsed_s, dry_run: $dry_run, terminal_failed: $terminal_failed}' \
  >> "$DELIVERY_LOG" 2>/dev/null || true

log "=== Delivery sweep complete: story=$STORY_ID rig=$RIG result=$([ "$DRY_RUN" = "1" ] && echo dry_run || { [ "$DELIVERY_RESULT" = "PASS_TERMINAL_WRITE_FAIL" ] && echo PASS_TERMINAL_WRITE_FAIL || echo PASS; }) elapsed=${ELAPSED}s ==="

done < <(echo "$STORIES_JSON" | jq -c '.[]')
log "=== Delivery sweep finished ==="
