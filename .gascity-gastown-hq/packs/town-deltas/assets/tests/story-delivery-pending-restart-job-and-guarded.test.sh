#!/usr/bin/env bash
# story-delivery-pending-restart-job-and-guarded.test.sh — ga-4js5ffz, a retenção que traz as DUAS coisas.
#
## Contents
#   O que prova · Como monta o mundo
#
# O quality-gate-dispatcher grava UM comentário de retenção por merge. Quando o mesmo deploy traz um plist
# agendado que não está instalado E um daemon sensível que ficou velho, o daemon-refresh devolve
# VERDICT=JOB_NOT_INSTALLED com GUARDED=<daemon> e "— AND ALSO (NEEDS_GUARDED_RESTART)" na REASON
# (caso real de 17/12: wa-56rcxy, app-construtoras-api + demand-dashboard). Soltar essa retenção exige as
# duas provas: o job instalado+carregado no launchd E o daemon com início posterior ao merge.
# (O caso só-job está em story-delivery-pending-restart-job-not-installed.test.sh.)
#
#   C1  job carregado + daemon fresco → release, com as duas evidências.
#   C2  job carregado + daemon que começou ANTES do merge → hold, nomeia o daemon.
#   C3  job NÃO carregado + daemon fresco → hold, nomeia o job.
#   C4  job carregado + daemon fresco, mas o helper do daemon-refresh ilegível → hold.
#   C5  GUARDED preenchido mas a REASON diz "AND ALSO (OK)" → o registro se contradiz → hold.
#   C6  "AND ALSO (NEEDS_GUARDED_RESTART)" com GUARDED vazio → hold.
#   C7  o sha do comentário não é commit desta bead → a metade do daemon segura.
#   C8  o daemon só em GUARDED_SYMBOL_NOT_COMPUTED e velho → hold (o grafo de chamadas não rodar ≠ sem efeito).
#   C9  o daemon fresco por NOTLOADED/SCHEDULED também solta (mesma regra da retenção só-daemon).
#   C10 job carregado, daemon sem resposta da sonda → hold (sem resposta não é fresco).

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
trap 'rm -rf "$T"' EXIT
RT="$T/runtime"
git init -q -b main "$RT" >/dev/null 2>&1
( cd "$RT" && echo a > f && git add f \
    && GIT_AUTHOR_DATE="1796000000 +0000" GIT_COMMITTER_DATE="1796000000 +0000" git commit -q -m base \
    && echo b >> f && git add f \
    && GIT_AUTHOR_DATE="1796000100 +0000" GIT_COMMITTER_DATE="1796000100 +0000" git commit -q -m "fix(ga-x): merge one" ) >/dev/null 2>&1
SHA1="$(git -C "$RT" rev-parse HEAD)"; SHA0="$(git -C "$RT" rev-parse HEAD~1)"
E_AFTER=1796002000; E_BEFORE=1796000050

LC="$T/lc"; mkdir -p "$LC/loaded" "$T/LaunchAgents"
cat > "$T/launchctl" <<'L'
#!/usr/bin/env bash
[ "$1" = "list" ] && [ -e "$LC_DIR/loaded/$2" ] && { echo '{ "Label" = "'"$2"'"; };'; exit 0; }
echo "Could not find service \"$2\" in domain for port" >&2; exit 113
L
chmod +x "$T/launchctl"
export LC_DIR="$LC" LAUNCH_AGENTS_DIR="$T/LaunchAgents" LAUNCHCTL_BIN="$T/launchctl"
set_job() { : > "$T/LaunchAgents/$1.plist"; [ "${2:-loaded}" = "loaded" ] && : > "$LC/loaded/$1"; }
reset_job() { rm -f "$T/LaunchAgents"/* "$LC/loaded"/*; }

# registro no formato real do wa-56rcxy: JOB_NOT_INSTALLED + GUARDED, e a REASON demotando NEEDS_GUARDED_RESTART
combo_hold() {  # combo_hold <sha> <job> <guarded> <own> <notcomputed> [<also>]
  local also="${6:-NEEDS_GUARDED_RESTART}"
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$1) — but NOT closing (ga-l7n3v): daemon verification JOB_NOT_INSTALLED — x" \
    "" "Refresh detail:" "[daemon-refresh] a log line mentioning GUARDED_OWN=decoy.daemon" \
    "VERDICT=JOB_NOT_INSTALLED" "AFFECTED=$2 $3" "RESTARTED=" "FRESH_FAIL=" "GUARDED=$3" "GUARDED_OWN=$4" \
    "GUARDED_SYMBOL_CONFIRMED=" "GUARDED_SYMBOL_NOT_COMPUTED=$5" \
    "REASON=scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — missing from $T/LaunchAgents: $2 — AND ALSO ($also): sensitive hot-path daemon(s) need a guarded restart"
}
comments_json() {
  local a="[]" t
  for t in "$@"; do a="$(printf '%s' "$a" | jq -c --arg t "$t" '. + [{"author":"gate","created_at":"2026-12-17T10:00:00Z","text":$t}]')"; done
  printf '%s' "$a"
}

BD_STORE_OUT=""
bd() { case "$*" in *" comments "*--json*) printf '%s' "$BD_STORE_OUT" ;; esac; return 0; }
get_runbook_field() { case "$2" in runtime_dir) printf '%s\n' "$RT" ;; extra_runtime_roots) : ;; esac; }
GC_CITY="$T/city"; mkdir -p "$GC_CITY"
cat > "$T/helper.sh" <<'H'
#!/usr/bin/env bash
printf 'PROBE_LSTART=%s\n' "$PROBE_REPLY"
H
HELPER="$T/helper.sh"
reconfirm() { PROBE_REPLY="$1" task_pending_restart_reconfirm "$T/store" ga-x "${2:-$HELPER}"; }

# ── C1 ───────────────────────────────────────────────────────────────────────────────────
reset_job; set_job com.t.job loaded
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA1" com.t.job com.t.d com.t.d com.t.d)")"
r="$(reconfirm "com.t.d=$E_AFTER")"
case "$r" in release\|*com.t.job*com.t.d*) ok "C1 job loaded + daemon started after the merge → release with both proofs" ;; *) nok "C1 both proofs good but not released with both" "$r" ;; esac

# ── C2 ───────────────────────────────────────────────────────────────────────────────────
r="$(reconfirm "com.t.d=$E_BEFORE")"
case "$r" in hold\|*com.t.d*) ok "C2 job loaded but the daemon predates the merge → hold naming the daemon" ;; *) nok "C2 a stale daemon was released because the job is loaded" "$r" ;; esac

# ── C3 ───────────────────────────────────────────────────────────────────────────────────
reset_job; set_job com.t.job notloaded
r="$(reconfirm "com.t.d=$E_AFTER")"
case "$r" in hold\|*com.t.job*not\ loaded*) ok "C3 daemon fresh but the job is not loaded → hold naming the job" ;; *) nok "C3 a fresh daemon released a bead whose job is not loaded" "$r" ;; esac

# ── C4 ───────────────────────────────────────────────────────────────────────────────────
reset_job; set_job com.t.job loaded
r="$(reconfirm "com.t.d=$E_AFTER" "$T/no-such-helper.sh")"
case "$r" in hold\|*helper*) ok "C4 the daemon half needs the helper: unreadable → hold" ;; *) nok "C4 combined hold released without the helper" "$r" ;; esac

# ── C5/C6: o registro tem de concordar consigo mesmo ──────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA1" com.t.job com.t.d com.t.d com.t.d OK)")"
r="$(reconfirm "com.t.d=$E_AFTER")"
case "$r" in hold\|*disagrees*) ok "C5 GUARDED filled but REASON says AND ALSO (OK) → hold (self-contradicting)" ;; *) nok "C5 contradicting record released" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA1" com.t.job '' '' '')")"
r="$(reconfirm "com.t.d=$E_AFTER")"
case "$r" in hold\|*disagrees*) ok "C6 AND ALSO (NEEDS_GUARDED_RESTART) with GUARDED empty → hold (self-contradicting)" ;; *) nok "C6 contradicting record released" "$r" ;; esac

# ── C7: o sha tem de ser desta bead (metade do daemon) ───────────────────────────────────
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA0" com.t.job com.t.d com.t.d com.t.d)")"
r="$(reconfirm "com.t.d=$E_AFTER")"
case "$r" in hold\|*not\ a\ commit\ of*) ok "C7 sha whose subject names no bead → the daemon half holds" ;; *) nok "C7 unscoped sha accepted on a combined hold" "$r" ;; esac

# ── C8: NOT_COMPUTED velho ───────────────────────────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA1" com.t.job 'com.t.d com.t.e' com.t.d com.t.e)")"
r="$(reconfirm "com.t.d=$E_AFTER com.t.e=$E_BEFORE")"
case "$r" in hold\|*com.t.e*) ok "C8 a NOT_COMPUTED daemon that is stale holds the combined bead" ;; *) nok "C8 NOT_COMPUTED daemon ignored" "$r" ;; esac

# ── C9: NOTLOADED / SCHEDULED valem como fresco ──────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(combo_hold "$SHA1" com.t.job com.t.d com.t.d com.t.d)")"
r="$(reconfirm "com.t.d=SCHEDULED")"
case "$r" in release\|*) ok "C9 daemon that is a scheduled job with no live process → release" ;; *) nok "C9 SCHEDULED daemon held a loaded-job bead" "$r" ;; esac

# ── C10: a sonda não respondeu ───────────────────────────────────────────────────────────
r="$(reconfirm "")"
case "$r" in hold\|*) ok "C10 the probe says nothing about the daemon → hold (no answer is not fresh)" ;; *) nok "C10 silent probe released" "$r" ;; esac

echo ""
echo "story-delivery-pending-restart-job-and-guarded.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
