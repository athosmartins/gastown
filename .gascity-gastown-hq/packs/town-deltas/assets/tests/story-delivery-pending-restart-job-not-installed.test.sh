#!/usr/bin/env bash
# story-delivery-pending-restart-job-not-installed.test.sh — ga-4js5ffz.
#
## Contents
#   O que prova · Como monta o mundo
#
# O bug: a retenção delivery:pending-restart com veredito JOB_NOT_INSTALLED (um plist agendado que o
# deploy trouxe e que não estava instalado/carregado) NUNCA era re-conferida. task_pending_restart_
# reconfirm só aceitava NEEDS_GUARDED_RESTART e devolvia "hold ... the rest stays manual" para o
# resto — então uma bead cujo plist já estava instalado e carregado há dias ficava presa para sempre
# (medido 17/12: wa-bnd9zl, wa-eyyotz.1, wa-56rcxy; "no ar ≤2h" em 55,6% contra a meta de 95%).
#
# O conserto re-confere o JOB: libera só quando CADA rótulo de job que a retenção nomeia tem o plist
# em LaunchAgents E `launchctl list <rótulo>` responde 0. Os três estados são mantidos separados:
# "provado carregado" libera; "provado não carregado" (rc 113) e "não consegui saber" (outro rc,
# timeout, launchctl ausente) seguram, com motivos diferentes.
#
#   J1  plist presente + carregado → release (a prova nomeia o rótulo).
#   J2  plist presente, launchd diz que NÃO existe (rc 113) → hold "not loaded".
#   J3  launchd diz carregado mas o plist não está em LaunchAgents → hold (o daemon-refresh chama isso de missing).
#   J4  dois rótulos, um só carregado → hold nomeando o que falta.
#   J5  launchctl quebrado (rc≠0,≠113) / ausente → hold "could not tell" — nunca "carregado", nunca "não carregado".
#   J6  retenção que TAMBÉM tem GUARDED (daemon sensível velho) → hold: o job carregado não resolve o daemon.
#   J7  FRESH_FAIL não vazio → hold.
#   J8  campos GUARDED/FRESH_FAIL ausentes (formato velho) → hold: ausente ≠ vazio.
#   J9  REASON sem rótulo legível → hold: não sei quais jobs ela espera.
#   J10 rótulo com caracteres de shell/caminho → hold, e o launchctl nunca é chamado com ele.
#   J11 duas retenções (job + NEEDS_GUARDED_RESTART): as duas têm de passar.
#   J12 segmento "present but not loaded (launchctl list)" também é lido.
#   J13 DEPLOY_FAILED continua manual (regressão).
#   J14 a prova do job não depende do helper do daemon-refresh; a do daemon continua dependendo.
#   J15 "AND ALSO (<outro veredito>)" na REASON que não seja OK/SKIPPED → hold.
#   J16 o texto depois de "AND ALSO" não fornece rótulo de job.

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
SHA1="$(git -C "$RT" rev-parse HEAD)"
E_AFTER=1796002000

# launchd falso: LC_MODE=ok → rc 0 se $LC/loaded/<rótulo> existe, senão rc 113 ("Could not find service");
# LC_MODE=broken → rc 2 para tudo (launchd que não respondeu).
LC="$T/lc"; mkdir -p "$LC/loaded" "$T/LaunchAgents"
cat > "$T/launchctl" <<'L'
#!/usr/bin/env bash
echo "$*" >> "$LC_DIR/calls"
[ "${LC_MODE:-ok}" = "broken" ] && { echo "launchctl: internal error" >&2; exit 2; }
[ "$1" = "list" ] && [ -e "$LC_DIR/loaded/$2" ] && { echo '{ "Label" = "'"$2"'"; };'; exit 0; }
echo "Could not find service \"$2\" in domain for port" >&2; exit 113
L
chmod +x "$T/launchctl"
export LC_DIR="$LC" LC_MODE=ok
export LAUNCH_AGENTS_DIR="$T/LaunchAgents" LAUNCHCTL_BIN="$T/launchctl"
install_job()  { : > "$T/LaunchAgents/$1.plist"; }      # plist em LaunchAgents
load_job()     { : > "$LC/loaded/$1"; }                  # launchd conhece o rótulo
reset_world()  { rm -f "$T/LaunchAgents"/* "$LC/loaded"/* "$LC/calls"; LC_MODE=ok; LAUNCHCTL_BIN="$T/launchctl"; }

# retenção JOB_NOT_INSTALLED, no formato que o quality-gate-dispatcher escreve (ga-l7n3v):
#   job_hold <rótulos> [<guarded> [<fresh_fail> [<also>]]]   <also> = veredito que ficou como "AND ALSO"
job_hold() {
  local labels="$1" guarded="${2:-}" ff="${3:-}" also="${4:-OK}" reason
  reason="scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — missing from $T/LaunchAgents: $labels — AND ALSO ($also): no affected daemon currently running — nothing live to refresh"
  job_hold_reason "$reason" "$guarded" "$ff"
}
job_hold_reason() {  # job_hold_reason <REASON> [<guarded> [<fresh_fail>]]
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$SHA1) — but NOT closing (ga-l7n3v): daemon verification JOB_NOT_INSTALLED — x" \
    "" "Refresh detail:" "[daemon-refresh] Step 1b: JOB_NOT_INSTALLED — a log line (recorded; Step 2 still runs)" \
    "VERDICT=JOB_NOT_INSTALLED" "AFFECTED=" "RESTARTED=" "FRESH_FAIL=${3:-}" "GUARDED=${2:-}" "GUARDED_OWN=${2:-}" \
    "REASON=$1"
}
job_hold_old_format() {  # sem GUARDED/FRESH_FAIL: um comentário de antes desses campos existirem
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$SHA1) — but NOT closing (ga-l7n3v): daemon verification JOB_NOT_INSTALLED — x" \
    "" "VERDICT=JOB_NOT_INSTALLED" "AFFECTED=$1" "REASON=scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — missing from $T/LaunchAgents: $1"
}
guarded_hold() {  # NEEDS_GUARDED_RESTART do daemon com.t.d, pelo mesmo contrato do teste irmão
  printf '%s\n' "Quality gate PASSED and branch b merged to whatsapp_automation/main (sha=$SHA1) — but NOT closing (ga-l7n3v): daemon verification NEEDS_GUARDED_RESTART — x" \
    "" "VERDICT=NEEDS_GUARDED_RESTART" "GUARDED=com.t.d" "GUARDED_OWN=com.t.d" "GUARDED_SYMBOL_CONFIRMED=" "GUARDED_SYMBOL_NOT_COMPUTED="
}
comments_json() {  # comments_json <text>... → JSON array, um comentário por argumento
  local a="[]" t
  for t in "$@"; do a="$(printf '%s' "$a" | jq -c --arg t "$t" '. + [{"author":"gate","created_at":"2026-12-17T10:00:00Z","text":$t}]')"; done
  printf '%s' "$a"
}

# fakes
BD_STORE_OUT=""
bd() { case "$*" in *" comments "*--json*) printf '%s' "$BD_STORE_OUT" ;; esac; return 0; }
get_runbook_field() { case "$2" in runtime_dir) printf '%s\n' "$RT" ;; extra_runtime_roots) : ;; esac; }
GC_CITY="$T/city"; mkdir -p "$GC_CITY"
cat > "$T/helper.sh" <<'H'
#!/usr/bin/env bash
printf 'PROBE_LSTART=%s\n' "$PROBE_REPLY"
H
HELPER="$T/helper.sh"
export PROBE_REPLY=""
reconfirm() { task_pending_restart_reconfirm "$T/store" ga-x "${1:-$HELPER}"; }

# ── J1: instalado + carregado → release ──────────────────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)")"
r="$(reconfirm)"
case "$r" in release\|*com.t.job*) ok "J1 plist in LaunchAgents + launchctl list rc 0 → release, evidence names the job" ;; *) nok "J1 an installed+loaded job did not release the hold" "$r" ;; esac

# ── J2: o launchd diz que o rótulo não existe → hold (provado não carregado) ─────────────
reset_world; install_job com.t.job
r="$(reconfirm)"
case "$r" in hold\|*com.t.job*not\ loaded*) ok "J2 plist there but launchd has no such service (rc 113) → hold, says 'not loaded'" ;; *) nok "J2 a not-loaded job released or got the wrong reason" "$r" ;; esac

# ── J3: carregado mas sem plist em LaunchAgents → hold ───────────────────────────────────
reset_world; load_job com.t.job
r="$(reconfirm)"
case "$r" in hold\|*com.t.job*) ok "J3 loaded in launchd but no plist in LaunchAgents → hold" ;; *) nok "J3 a job with no plist file released" "$r" ;; esac

# ── J4: dois rótulos, um carregado ───────────────────────────────────────────────────────
reset_world; install_job com.t.a; load_job com.t.a; install_job com.t.b
BD_STORE_OUT="$(comments_json "$(job_hold 'com.t.a com.t.b')")"
r="$(reconfirm)"
case "$r" in hold\|*com.t.b*) ok "J4 one of two jobs not loaded → hold naming com.t.b" ;; *) nok "J4 half-loaded set released" "$r" ;; esac
case "$r" in *com.t.a*) nok "J4 the hold also blamed the job that IS loaded" "$r" ;; *) ok "J4 ...and did not blame the loaded one" ;; esac
load_job com.t.b
r="$(reconfirm)"
case "$r" in release\|*com.t.a*com.t.b*|release\|*com.t.b*com.t.a*) ok "J4b both loaded → release, evidence names both" ;; *) nok "J4b both loaded but not released with both named" "$r" ;; esac

# ── J5: launchctl que não responde → "não consegui saber" ───────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job; LC_MODE=broken
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)")"
r="$(reconfirm)"
case "$r" in hold\|*could\ not\ tell*) ok "J5 launchctl rc 2 → hold, says 'could not tell' (not 'not loaded')" ;; *) nok "J5 broken launchctl released or mislabelled" "$r" ;; esac
case "$r" in *not\ loaded*) nok "J5 an unreadable answer was reported as 'not loaded'" "$r" ;; *) ok "J5 ...and never as 'not loaded'" ;; esac
reset_world; install_job com.t.job; LAUNCHCTL_BIN="$T/no-such-launchctl"
r="$(reconfirm)"
case "$r" in hold\|*could\ not\ tell*) ok "J5b launchctl binary missing → hold, 'could not tell'" ;; *) nok "J5b missing launchctl released or mislabelled" "$r" ;; esac

# ── J6/J7/J8: o job carregado não resolve outro problema da mesma retenção ───────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job com.t.d)")"
r="$(reconfirm)"
case "$r" in hold\|*) ok "J6 hold that ALSO lists a GUARDED daemon → hold" ;; *) nok "J6 job proof released a bead whose daemon is still guarded" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job '' com.t.d)")"
r="$(reconfirm)"
case "$r" in hold\|*) ok "J7 hold with FRESH_FAIL → hold" ;; *) nok "J7 FRESH_FAIL ignored" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(job_hold_old_format com.t.job)")"
r="$(reconfirm)"
case "$r" in hold\|*) ok "J8 comment without GUARDED/FRESH_FAIL fields → hold (absent is not empty)" ;; *) nok "J8 a comment missing the guard fields released" "$r" ;; esac

# ── J9: REASON sem rótulo legível ───────────────────────────────────────────────────────
for reason in '' 'scheduled-job plist(s) changed by this deploy are not actually installed' "missing from $T/LaunchAgents:" "missing from $T/LaunchAgents:  — AND ALSO (OK): x"; do
  BD_STORE_OUT="$(comments_json "$(job_hold_reason "$reason")")"
  r="$(reconfirm)"
  case "$r" in hold\|*) ok "J9 REASON '${reason:0:48}…' names no job → hold" ;; *) nok "J9 REASON without a readable job released the bead" "$r" ;; esac
done

# ── J10: rótulos com caracteres de shell / caminho ──────────────────────────────────────
for bad in 'com.t.a;rm' '../escape' 'com.t.a/../../x' '-flag' '.hidden' 'a$(id)'; do
  reset_world; : > "$LC/calls"
  BD_STORE_OUT="$(comments_json "$(job_hold "$bad")")"
  r="$(reconfirm)"
  case "$r" in hold\|*) ok "J10 label '$bad' → hold" ;; *) nok "J10 label '$bad' released" "$r" ;; esac
  if grep -qF -- "$bad" "$LC/calls" 2>/dev/null; then nok "J10 launchctl was called with the odd label '$bad'" "$(cat "$LC/calls")"; else ok "J10 ...and launchctl never saw '$bad'"; fi
done

# ── J11: duas retenções na mesma bead ───────────────────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
export PROBE_REPLY="com.t.d=$E_AFTER"
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)" "$(guarded_hold)")"
r="$(reconfirm)"
case "$r" in release\|*com.t.job*com.t.d*|release\|*com.t.d*com.t.job*) ok "J11 job loaded AND daemon fresh → release with both proofs" ;; *) nok "J11 both proofs good but no release with both" "$r" ;; esac
rm -f "$LC/loaded/com.t.job"
r="$(reconfirm)"
case "$r" in hold\|*com.t.job*) ok "J11b daemon fresh but job not loaded → hold" ;; *) nok "J11b the fresh daemon released a bead with an unloaded job" "$r" ;; esac
load_job com.t.job; export PROBE_REPLY="com.t.d=1796000050"
r="$(reconfirm)"
case "$r" in hold\|*com.t.d*) ok "J11c job loaded but daemon started before the merge → hold" ;; *) nok "J11c the loaded job released a bead whose daemon is stale" "$r" ;; esac

# ── J12: segmento 'present but not loaded' ──────────────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold_reason "scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — present but not loaded (launchctl list): com.t.job — AND ALSO (OK): x")")"
r="$(reconfirm)"
case "$r" in release\|*com.t.job*) ok "J12 'present but not loaded' segment → label read, now loaded → release" ;; *) nok "J12 unloaded-segment label not read" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(job_hold_reason "scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — missing from $T/LaunchAgents: com.t.a — present but not loaded (launchctl list): com.t.b — AND ALSO (OK): x")")"
install_job com.t.a; load_job com.t.a; install_job com.t.b
r="$(reconfirm)"
case "$r" in hold\|*com.t.b*) ok "J12b both segments are read (missing + unloaded): com.t.b not loaded → hold" ;; *) nok "J12b a label in the second segment was skipped" "$r" ;; esac

# ── J13: DEPLOY_FAILED continua manual ──────────────────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job | sed 's/daemon verification JOB_NOT_INSTALLED/daemon verification DEPLOY_FAILED/')")"
r="$(reconfirm)"
case "$r" in hold\|*DEPLOY_FAILED*) ok "J13 DEPLOY_FAILED hold stays manual" ;; *) nok "J13 DEPLOY_FAILED was released" "$r" ;; esac

# ── J14: o helper do daemon-refresh ─────────────────────────────────────────────────────
BD_STORE_OUT="$(comments_json "$(job_hold com.t.job)")"
r="$(reconfirm "$T/no-such-helper.sh")"
case "$r" in release\|*) ok "J14 a job-only hold does not need the daemon-refresh helper → release" ;; *) nok "J14 the job proof was blocked by an unrelated helper" "$r" ;; esac
BD_STORE_OUT="$(comments_json "$(guarded_hold)")"
r="$(reconfirm "$T/no-such-helper.sh")"
case "$r" in hold\|*helper*) ok "J14b a daemon hold still needs the helper → hold" ;; *) nok "J14b daemon hold released without the helper" "$r" ;; esac

# ── J15: o outro veredito que ficou como 'AND ALSO' ─────────────────────────────────────
for also in NEEDS_GUARDED_RESTART VERIFY_FAILED DEPLOY_FAILED X; do
  BD_STORE_OUT="$(comments_json "$(job_hold com.t.job '' '' "$also")")"
  r="$(reconfirm)"
  case "$r" in hold\|*) ok "J15 AND ALSO ($also) → hold" ;; *) nok "J15 AND ALSO ($also) released" "$r" ;; esac
done
for also in OK SKIPPED; do
  BD_STORE_OUT="$(comments_json "$(job_hold com.t.job '' '' "$also")")"
  r="$(reconfirm)"
  case "$r" in release\|*) ok "J15b AND ALSO ($also) is harmless → release" ;; *) nok "J15b AND ALSO ($also) held a loaded job" "$r" ;; esac
done

# ── J16: o texto depois de 'AND ALSO' não dá rótulo ─────────────────────────────────────
reset_world; install_job com.t.job; load_job com.t.job
BD_STORE_OUT="$(comments_json "$(job_hold_reason "scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them — AND ALSO (OK): missing from $T/LaunchAgents: com.t.job")")"
r="$(reconfirm)"
case "$r" in hold\|*) ok "J16 a job label that only appears after 'AND ALSO' is not read as the hold's job" ;; *) nok "J16 label taken from the AND ALSO tail" "$r" ;; esac

echo ""
echo "story-delivery-pending-restart-job-not-installed.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
