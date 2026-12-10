#!/usr/bin/env bash
# story-delivery-pending-restart-reconfirm.test.sh — ga-kqdrpdz, as funções puras.
#
## Contents
#   O que prova · Como monta o mundo
#
# Complementa story-delivery-task-reconciler-pending-restart.test.sh (que roda o bloco real do
# Step 1b) chamando direto task_pending_restart_holds / _daemon_state / _reconfirm /
# task_bead_label_state, para os casos que o bloco não alcança bem:
#   H1  VÁRIAS retenções na mesma bead: todas têm de passar (uma velha segura a bead).
#   H2  NOT_COMPUTED entra no conjunto reconferido (o grafo de chamadas não rodou ≠ "sem efeito").
#   H3  um nome de rig com caracteres de código (iria para um heredoc de python) nunca chega ao
#       get_runbook_field.
#   H4  rótulo com caracteres estranhos → retida.
#   H5  JSON de comentários que não é array / texto sem retenção → "nada achado", nunca "liberado".
#   H6  rig sem runtime_dir utilizável (ou runtime_dir == cidade) → retida.
#   H7  marcadores 'sha=' / 'merged to' só valem na linha da retenção; um KEY=VALUE que só aparece
#       dentro de uma linha de log "[daemon-refresh] ..." não conta como campo.
#   H8  task_bead_label_state: present / absent / unknown (payload de OUTRA bead, vazio, lixo).
#   H9  daemon_state: dois estados contraditórios para o mesmo rótulo → retida.
#   H10 (achado de segurança, ga-kqdrpdz) o comentário só vale pela PRIMEIRA linha exata do despachante:
#       as mesmas palavras citadas no meio de uma nota (ou depois de um prefixo) não fornecem sha/rig/veredito.
#   H11 o sha citado tem de ser um commit DESTA bead no checkout (assunto escopado): um sha antigo de
#       outra bead, ou sem escopo, não serve de régua → retida.
#   H12 task_commit_scoped_to_bead casa o id como token inteiro (ga-x ≠ ga-x.4 ≠ ga-xy).

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"
STORY_DELIVERY_LIB_ONLY=1 source "$DELIVERY" \
  || { echo "FATAL: could not source story-delivery.sh in lib-only mode"; exit 1; }
set +e +o pipefail

export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@local
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@local

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

T="$(mktemp -d)"
RT="$T/runtime"
git init -q -b main "$RT" >/dev/null 2>&1
( cd "$RT" && echo a > f && git add f \
    && GIT_AUTHOR_DATE="1796000000 +0000" GIT_COMMITTER_DATE="1796000000 +0000" git commit -q -m base \
    && echo b >> f && git add f \
    && GIT_AUTHOR_DATE="1796000100 +0000" GIT_COMMITTER_DATE="1796000100 +0000" git commit -q -m "fix(ga-x): merge one" \
    && echo c >> f && git add f \
    && GIT_AUTHOR_DATE="1796001000 +0000" GIT_COMMITTER_DATE="1796001000 +0000" git commit -q -m "fix(ga-x): merge two" ) >/dev/null 2>&1
SHA2="$(git -C "$RT" rev-parse HEAD)"; SHA1="$(git -C "$RT" rev-parse HEAD~1)"
E_AFTER_BOTH=1796002000; E_AFTER_ONE=1796000500   # E_AFTER_ONE: runs merge one, not merge two

hold() {  # hold <sha> <rig> <verdict> <guarded> <own> <confirmed> <notcomputed>
  printf '%s\n' "Quality gate PASSED and branch b merged to $2/main (sha=$1) — but NOT closing (ga-l7n3v): daemon verification $3 — x" \
    "" "Refresh detail:" "[daemon-refresh] a log line mentioning GUARDED_OWN=decoy.daemon and (sha=$(printf '%040d' 0))" \
    "VERDICT=$3" "GUARDED=$4" "GUARDED_OWN=$5" "GUARDED_SYMBOL_CONFIRMED=$6" "GUARDED_SYMBOL_NOT_COMPUTED=$7"
}
comments_json() {  # comments_json <text>... → JSON array, one comment per arg
  local a="[]" t
  for t in "$@"; do a="$(printf '%s' "$a" | jq -c --arg t "$t" '. + [{"author":"gate","created_at":"2026-12-08T10:00:00Z","text":$t}]')"; done
  printf '%s' "$a"
}

# fakes
BD_STORE_OUT=""; BD_SHOW_OUT=""; RUNBOOK_CALLS="$T/runbook.calls"; : > "$RUNBOOK_CALLS"
bd() {
  case "$*" in
    *" comments "*--json*) printf '%s' "$BD_STORE_OUT" ;;
    *" show "*--json*)     printf '%s' "$BD_SHOW_OUT" ;;
  esac
  return 0
}
RUNBOOK_RT="$RT"
get_runbook_field() {
  echo "$1 $2" >> "$RUNBOOK_CALLS"
  case "$2" in
    runtime_dir)         printf '%s\n' "$RUNBOOK_RT" ;;
    extra_runtime_roots) : ;;
  esac
}
GC_CITY="$T/city"
cat > "$T/helper.sh" <<'H'
#!/usr/bin/env bash
printf 'PROBE_LSTART=%s\n' "$PROBE_REPLY"
H
HELPER="$T/helper.sh"
reconfirm() { PROBE_REPLY="$1" task_pending_restart_reconfirm "$T/store" ga-x "$HELPER"; }
export PROBE_REPLY=""

# ── H1: várias retenções → todas têm de passar ─────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(hold "$SHA1" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')" \
                              "$(hold "$SHA2" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in release\|*) ok "H1 two holds, daemon newer than both merges → release" ;; *) nok "H1 both fresh but not released" "$r" ;; esac
r="$(reconfirm "com.t.a=$E_AFTER_ONE")"
case "$r" in hold\|*) ok "H1b two holds, daemon newer than merge one only → hold (the second merge is not in it)" ;; *) nok "H1b a daemon that predates merge two released the bead" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(hold "$SHA1" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')" \
                              "$(hold "$SHA2" whatsapp_automation DEPLOY_FAILED com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H1c one of the two holds is a DEPLOY_FAILED → hold (never auto-released)" ;; *) nok "H1c a DEPLOY_FAILED hold was released" "$r" ;; esac

# ── H2: NOT_COMPUTED entra no conjunto ────────────────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(hold "$SHA2" whatsapp_automation NEEDS_GUARDED_RESTART 'com.t.a com.t.b' com.t.a '' com.t.b)")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH com.t.b=$E_AFTER_ONE")"
case "$r" in hold\|*com.t.b*) ok "H2 a NOT_COMPUTED daemon that is stale holds the bead" ;; *) nok "H2 NOT_COMPUTED daemon ignored" "$r" ;; esac

# ── H3: nome de rig com código não chega ao runbook ───────────────────────────────────────
: > "$RUNBOOK_CALLS"
BD_STORE_OUT="$(comments_json "$(hold "$SHA2" "x';import os;os.system('id');'" NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H3 rig name with code characters → hold" ;; *) nok "H3 hostile rig name was accepted" "$r" ;; esac
[ ! -s "$RUNBOOK_CALLS" ] && ok "H3 get_runbook_field never saw the hostile rig name" || nok "H3 get_runbook_field was called with it" "$(cat "$RUNBOOK_CALLS")"

# ── H4: rótulo estranho ───────────────────────────────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(hold "$SHA2" whatsapp_automation NEEDS_GUARDED_RESTART 'com.t.a;rm' 'com.t.a;rm' '' '')")"
r="$(reconfirm "com.t.a;rm=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H4 daemon label with shell characters → hold" ;; *) nok "H4 odd label accepted" "$r" ;; esac

# ── H5: nada achado nunca vira liberado ───────────────────────────────────────────────────
for payload in '' 'not json' '{"a":1}' '[]' '[{"text":"just a note"}]' 'null'; do
  BD_STORE_OUT="$payload"
  r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
  case "$r" in hold\|*) ok "H5 comments payload '${payload:-<empty>}' → hold" ;; *) nok "H5 payload '${payload:-<empty>}' released the bead" "$r" ;; esac
done

# ── H6: runtime do rig inutilizável ───────────────────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(hold "$SHA2" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
RUNBOOK_RT=""; r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H6 no runtime_dir for the rig → hold" ;; *) nok "H6 empty runtime_dir released" "$r" ;; esac
RUNBOOK_RT="$T/does-not-exist"; r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H6b runtime_dir that is not a directory → hold" ;; *) nok "H6b missing runtime_dir released" "$r" ;; esac
RUNBOOK_RT="$GC_CITY"; mkdir -p "$GC_CITY"; r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H6c runtime_dir == the city root (framework rig) → hold" ;; *) nok "H6c city-root runtime released" "$r" ;; esac
RUNBOOK_RT="$RT"

# ── H7: só colunas 0 contam como campo ─────────────────────────────────────────────────────
holds="$(task_pending_restart_holds "$BD_STORE_OUT")"
n="$(printf '%s\n' "$holds" | jq -r '.kv.GUARDED_OWN' 2>/dev/null)"
[ "$n" = "com.t.a" ] && ok "H7 GUARDED_OWN is the column-0 field, not the decoy inside a [daemon-refresh] log line" || nok "H7 decoy read as the field" "$n"
s="$(printf '%s\n' "$holds" | jq -r '.sha' 2>/dev/null)"
[ "$s" = "$SHA2" ] && ok "H7 the merge sha is the first '(sha=…)' (the hold line), not a later decoy" || nok "H7 wrong sha picked" "$s"

# ── H8: task_bead_label_state ─────────────────────────────────────────────────────────────
BD_SHOW_OUT='[{"id":"ga-x","labels":["gate:passed","delivery:pending-restart"]}]'
[ "$(task_bead_label_state "$T/store" ga-x delivery:pending-restart)" = "present" ] && ok "H8 label there → present" || nok "H8 present not reported"
BD_SHOW_OUT='[{"id":"ga-x","labels":["gate:passed"]}]'
[ "$(task_bead_label_state "$T/store" ga-x delivery:pending-restart)" = "absent" ] && ok "H8 label gone, same bead → absent" || nok "H8 absent not reported"
BD_SHOW_OUT='[{"id":"ga-x"}]'
[ "$(task_bead_label_state "$T/store" ga-x delivery:pending-restart)" = "absent" ] && ok "H8 bead without a labels key → absent (bd omits it when there are none)" || nok "H8 missing labels key not absent"
BD_SHOW_OUT='[{"id":"ga-OTHER","labels":["gate:passed"]}]'
[ "$(task_bead_label_state "$T/store" ga-x delivery:pending-restart)" = "unknown" ] && ok "H8 payload of ANOTHER bead → unknown, never absent" || nok "H8 other bead's payload believed"
for payload in '' 'garbage' '[]' 'null'; do
  BD_SHOW_OUT="$payload"
  [ "$(task_bead_label_state "$T/store" ga-x delivery:pending-restart)" = "unknown" ] && ok "H8 payload '${payload:-<empty>}' → unknown" || nok "H8 payload '${payload:-<empty>}' read as a verdict"
done

# ── H9: estados contraditórios para o mesmo rótulo ────────────────────────────────────────
r="$(task_pending_restart_daemon_state "$RT" "$SHA2" com.t.a "com.t.a=$E_AFTER_BOTH com.t.a=NOTLOADED")"
case "$r" in hold\|*) ok "H9 two different states for one label → hold" ;; *) nok "H9 conflicting states believed" "$r" ;; esac
r="$(task_pending_restart_daemon_state "$RT" "$SHA2" com.t.a "com.t.a=$E_AFTER_BOTH com.t.a=$E_AFTER_BOTH")"
case "$r" in fresh\|*) ok "H9b the same state twice is not a conflict" ;; *) nok "H9b duplicate identical state rejected" "$r" ;; esac
r="$(task_pending_restart_daemon_state "$RT" "$SHA2" com.t.a "com.t.ab=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H9c a label that merely STARTS like another is not matched (com.t.a vs com.t.ab)" ;; *) nok "H9c prefix label matched" "$r" ;; esac


# ── H10: só a primeira linha exata do despachante vale ──────────────────────────────────
good="$(hold "$SHA2" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')"
BD_STORE_OUT="$(comments_json "FYI, copiado do gate: $(printf '%s' "$good" | head -1)"$'\n'"$(printf '%s\n' "$good" | tail -n +2)")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H10 the header quoted after a prefix is not a hold comment → hold" ;; *) nok "H10 prefixed header accepted" "$r" ;; esac
BD_STORE_OUT="$(comments_json "nota qualquer"$'\n'"$good")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H10b the header on a later line is not a hold comment → hold" ;; *) nok "H10b later-line header accepted" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(printf '%s' "$good" | sed 's/daemon verification NEEDS_GUARDED_RESTART/daemon verification needs_guarded_restart/')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H10c a header the dispatcher would never write (verdict case) → hold" ;; *) nok "H10c malformed header accepted" "$r" ;; esac

# ── H11: o sha tem de ser desta bead ────────────────────────────────────────────────────
( cd "$RT" && echo d >> f && git add f \
    && GIT_AUTHOR_DATE="1795000000 +0000" GIT_COMMITTER_DATE="1795000000 +0000" git commit -q -m "fix(ga-OTHER): somebody else's change" ) >/dev/null 2>&1
SHAO="$(git -C "$RT" rev-parse HEAD)"
BD_STORE_OUT="$(comments_json "$(hold "$SHAO" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*not\ a\ commit\ of*) ok "H11 a sha whose commit belongs to another bead → hold" ;; *) nok "H11 foreign sha accepted" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(hold "$(git -C "$RT" rev-parse HEAD~3)" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H11b a sha whose commit subject names no bead (the base commit) → hold" ;; *) nok "H11b unscoped sha accepted" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(hold "$(printf '%040d' 7)" whatsapp_automation NEEDS_GUARDED_RESTART com.t.a com.t.a '' '')")"
r="$(reconfirm "com.t.a=$E_AFTER_BOTH")"
case "$r" in hold\|*) ok "H11c a sha the checkout does not have → hold" ;; *) nok "H11c unknown sha accepted" "$r" ;; esac

# ── H12: o id entra como token inteiro ──────────────────────────────────────────────────
mkcommit() { ( cd "$RT" && echo "$RANDOM" >> f && git add f && git commit -q -m "$1" ) >/dev/null 2>&1; git -C "$RT" rev-parse HEAD; }
c1="$(mkcommit 'fix(ga-x): exact')";            task_commit_scoped_to_bead "$RT" "$c1" ga-x   && ok "H12 'fix(ga-x)' names ga-x" || nok "H12 exact scope not matched"
c2="$(mkcommit 'fix(ga-x.4): a sibling slice')"; task_commit_scoped_to_bead "$RT" "$c2" ga-x   && nok "H12 ga-x.4 matched ga-x" || ok "H12 'ga-x.4' does NOT name ga-x"
                                                 task_commit_scoped_to_bead "$RT" "$c2" ga-x.4 && ok "H12 ...but names ga-x.4" || nok "H12 ga-x.4 not matched"
c3="$(mkcommit 'fix(ga-xy): longer id')";        task_commit_scoped_to_bead "$RT" "$c3" ga-x   && nok "H12 ga-xy matched ga-x" || ok "H12 'ga-xy' does NOT name ga-x"
c4="$(mkcommit 'fix(ga-a,ga-x,ga-b): several')"; task_commit_scoped_to_bead "$RT" "$c4" ga-x   && ok "H12 a comma list names each id" || nok "H12 comma list not matched"
c5="$(mkcommit 'chore: bump ga-x.')";            task_commit_scoped_to_bead "$RT" "$c5" ga-x   && ok "H12 an id ending the sentence matches" || nok "H12 trailing-dot id not matched"
task_commit_scoped_to_bead "$RT" "$c1" 'ga-x;rm' && nok "H12 odd id accepted" || ok "H12 an id with odd characters never matches"
task_commit_scoped_to_bead "$RT" "$(printf '%040d' 9)" ga-x && nok "H12 unknown commit matched" || ok "H12 an unknown commit never matches"

rm -rf "$T"
echo ""
echo "story-delivery-pending-restart-reconfirm.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
