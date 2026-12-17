#!/usr/bin/env bash
# gate-lane-lowrisk.selftest.sh (ga-8i21njd)
#
# Proves the gate's "low-risk" lane (Athos, 2026-12-15, "Libera com amostra"): a SMALL change (<= 50 changed lines) whose files are all test,
# documentation or an internal panel, and none of them touches money, a message to a customer, a lead or a secret, goes to the merge
# with NO LLM reviewer — only the automatic checks (the guard's six hard checks, which every submission already passed, plus this lane's
# own: file classes, never-list, size, content scan, changed tests; and the merge side's content coherence and rig suite). One in five
# eligible changes (a deterministic draw on the bead id) is reviewed as today, so the share of defects that would have escaped can be measured.
# The Mayor can switch the lane off with .gc/gate-lowrisk.off.
#
# The lane is only ever GRANTED, on positive evidence, all at once. A "no" and a "could not tell" are the same outcome — the normal gate —
# and a refusal never writes a lane variable. Executed, not described:
#   1. the pure functions (never-list, file classes, the draw, the code list)
#   2. gate_lowrisk_decide against REAL git history in a temp repo, under the daemon's shell (macOS bash 3.2)
#   3. gate_lowrisk_confirm — the last look before the push
#   4. gate_lowrisk_record — the marker metadata and the jsonl event the report reads
#   5. the dispatcher's own blocks (lib load, decision, record, push confirmation, bypass, final event) and where they sit
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SELF_DIR/gate-lane-lowrisk.lib.sh"
FLLIB="$SELF_DIR/gate-fastlane.lib.sh"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
TRRISK="$SELF_DIR/gate-task-rapida-risco.default.txt"
B32=/bin/bash   # the daemon's shell (macOS bash 3.2) — never the first `bash` on PATH

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

echo "== gate-lane-lowrisk.selftest =="
for f in "$LIB" "$FLLIB" "$DISPATCHER" "$TRRISK"; do
  if [ -r "$f" ]; then ok "present: $(basename "$f")"; else bad "missing: $f"; fi
done
[ -x "$B32" ] || { echo "FATAL: $B32 not found"; exit 2; }

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-lowrisk.XXXXXX")" || { echo "mktemp failed"; exit 2; }
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/city/.gc" "$T/bin" "$T/tmp" "$T/moves" "$T/nohooks"
OFF_FILE="$T/city/.gc/gate-lowrisk.off"      # absent = the lane is ON (born ON: the Mayor throws the switch to stop it)

extract_block() {
  sed -n "/# SELFTEST-EXTRACT ${2}: BEGIN/,/# SELFTEST-EXTRACT ${2}: END/p" "$1" | sed '1d;$d'
}

# lr_env <ENV=VAL ...> <cmd ...> — `env` for EVERY child that runs the lib. The lane's knobs are unset first (by NAME PATTERN, so a knob
# added later is covered too), so a case never depends on the caller's environment; a case that WANTS a knob passes it as ENV=VAL.
lr_env() {
  local a=() v
  for v in $(compgen -e | grep -E '^GATE_(LOWRISK|FASTLANE)_' || true); do a[${#a[@]}]="-u"; a[${#a[@]}]="$v"; done
  env ${a[@]+"${a[@]}"} -u GC_CITY -u GATE_E5_ACTIVE -u DRY_RUN \
    GATE_LOWRISK_OFF_FILE="$OFF_FILE" GATE_FS_TMPDIR="$T/tmp" "$@"
}

# pure <fn> <args...> — one of the lib's pure functions, under the daemon's shell and its options
pure() { "$B32" -c 'set -euo pipefail; source "$1"; source "$2"; shift 2; "$@"' pure "$FLLIB" "$LIB" "$@" 2>/dev/null; }
# rc 96 = a lib is missing, rc 97 = the function is not defined: neither can read as "the function returned 1". The readability test comes BEFORE
# `source` on purpose: under `set -e`, bash 3.2 exits 1 on a failed `source` even behind `|| exit 96` (measured), so the guard cannot sit after it.
chk() { # <label> <want> <fn> <args...>
  local label="$1" want="$2" got; shift 2
  got=$(lr_env "$B32" -c 'set -euo pipefail; { [ -r "$1" ] && [ -r "$2" ]; } || exit 96; source "$1"; source "$2"; shift 2; declare -F "$1" >/dev/null || exit 97; "$@"' pure "$FLLIB" "$LIB" "$@" 2>/dev/null) || got="(rc=$?)${got:-}"
  if [ "$got" = "$want" ]; then ok "$label"; else bad "$label: want '$want', got '$got'"; fi
}

# ── 0. source-only: the lib defines functions and runs NOTHING ───────────────────────────────────────────────
echo "── 0. the lib is source-only ──"
SRC_OUT=$("$B32" -c 'set -euo pipefail; source "$1"; source "$2"; echo SOURCED' x "$FLLIB" "$LIB" 2>&1) || SRC_OUT="(rc=$?) $SRC_OUT"
[ "$SRC_OUT" = "SOURCED" ] && ok "sourcing the lib under set -euo pipefail prints nothing and does not exit" || bad "sourcing the lib: '$SRC_OUT'"
for fn in gate_lowrisk_codes gate_lowrisk_never_class gate_lowrisk_path_class gate_lowrisk_draw gate_lowrisk_decide gate_lowrisk_confirm gate_lowrisk_record; do
  if "$B32" -c 'source "$1"; source "$2"; declare -F "$3" >/dev/null' x "$FLLIB" "$LIB" "$fn" 2>/dev/null; then ok "defines $fn"; else bad "does not define $fn"; fi
done

# ── 1. the pure functions ─────────────────────────────────────────────────────────────────────────────────────
echo "── 1a. the never-list: money, messages to a customer, leads, secrets (by PATH) ──"
for p in fin/pagamento.py src/billing/x.py app/pix/qr.py lib/cobranca.py lib/cobrança.py lib/credito.py lib/crédito.py jobs/recarga_por_numero.py \
         fin/invoice.py fin/boleto.py Fin/Pagamento/X.py lib/payment_gateway.py; do
  chk "money: $p" money gate_lowrisk_never_class "$p"
done
for p in app/whapi/client.py src/envio_x.py lib/send_mail.py bot/autoreply.py jobs/outreach.py svc/notifier.py jobs/followup.py voice/voicebot/agent.py \
         src/campaign_runner.py lib/sms/sender.py lib/email_templates.py lib/smtp_client.py jobs/disparo.py lib/mensagem_cliente.py App/Whapi/Client.py; do
  chk "message: $p" message gate_lowrisk_never_class "$p"
done
for p in crm/lead_score.py crm/pipedrive_sync.py crm/contato.py funil/x.py daemons/routes/cls_property.py lib/classificacao.py lib/classification_db.py \
         crm/deal.py lib/proprietario.py lib/proprietário.py lib/ficha_donos.py services/cpf_status_monitor.py lib/validar_cnpj.py crm/fila_espera.py crm/contact.py; do
  chk "lead: $p" lead gate_lowrisk_never_class "$p"
done
for p in config/secrets.yaml lib/credentials.py .env app/.env.local auth/token_store.py lib/password_reset.py keys/server.pem lib/api_key.py lib/apikey.py \
         lib/senha.py lib/segredo.py lib/credencial.py lib/bitwarden.py ssh/id_rsa; do
  chk "secret: $p" secret gate_lowrisk_never_class "$p"
done
# what the list must NOT catch: it is no broader than its evidence (a word of 3 letters is read as a whole word)
for p in daemons/painel_visibilidade.py tests/test_painel_visibilidade.py src/report/format.py lib/text_processor.py src/report/ponteiro.py lib/pixel_grid.py \
         static/legend.js docs/guide.md docs/runbooks/gate-lowrisk.md lib/spend_report.py lib/append_rows.py; do
  chk "no never-word in: $p" "" gate_lowrisk_never_class "$p"
done
chk "an empty path is no evidence either way" "" gate_lowrisk_never_class ""

# the lane's list covers at least the words of the task-rapida lane's own risk list for money / messages / customer data (that list is
# the city's reference for "what must not skip a review"; a word it holds and this lane forgot would be a hole). The glob lines of that
# list (*.db, *schema*.sql, migrations/) are paths of DATA, which no file class of this lane accepts anyway: they are not words.
if [ -r "$TRRISK" ]; then
  MISSING=""
  while IFS= read -r w; do
    case "$w" in ''|'#'*|'['*|*[\*\?/]*) continue ;; esac
    r=$(lr_env "$B32" -c 'set -euo pipefail; source "$1"; source "$2"; gate_lowrisk_never_class "src/$3/x.py"' x "$FLLIB" "$LIB" "$w" 2>/dev/null) || r=""
    [ -n "$r" ] || MISSING="$MISSING $w"
  done < <(sed -n '/^# --- sending messages/,/^# --- files that decide how the city runs/p' "$TRRISK" | grep -v '^# ---')
  [ -z "$MISSING" ] && ok "every money / message / customer-data word of the task-rapida risk list is on the never-list" || bad "words of the task-rapida risk list the never-list lacks:$MISSING"
else
  bad "task-rapida risk list unreadable: cannot compare the never-lists"
fi

echo "── 1b. file classes (PANEL is rig-scoped and EXACT; DOC and TEST are the fast lane's own classes) ──"
PANEL=daemons/painel_visibilidade.py
chk "the panel file, rig whatsapp_automation"                 PANEL            gate_lowrisk_path_class "$PANEL" whatsapp_automation
chk "…with a leading ./"                                      PANEL            gate_lowrisk_path_class "./$PANEL" whatsapp_automation
chk "…another rig has no such panel"                          OTHER            gate_lowrisk_path_class "$PANEL" property_scrapers
chk "…an unknown rig has none either (inert)"                 OTHER            gate_lowrisk_path_class "$PANEL" ""
chk "…a path that only looks like it (..)"                    OTHER            gate_lowrisk_path_class "daemons/../daemons/painel_visibilidade.py" whatsapp_automation
chk "…a sibling file is not the panel"                        OTHER            gate_lowrisk_path_class "daemons/painel_visibilidade2.py" whatsapp_automation
chk "…a copy under another directory is not the panel"        OTHER            gate_lowrisk_path_class "old/daemons/painel_visibilidade.py" whatsapp_automation
chk "a test of the panel"                                     TEST             gate_lowrisk_path_class tests/test_painel_visibilidade.py whatsapp_automation
chk "a selftest"                                              TEST             gate_lowrisk_path_class tests/painel.selftest.sh whatsapp_automation
chk "a runbook"                                               DOC              gate_lowrisk_path_class docs/runbooks/painel.md whatsapp_automation
chk "the top-level README"                                    DOC              gate_lowrisk_path_class README.md gascity
chk "production code"                                         OTHER            gate_lowrisk_path_class src/app.py whatsapp_automation
chk "a prompt (text that changes what an agent does)"         OTHER            gate_lowrisk_path_class agents/x/prompt.md gascity
chk "a message template is on the never-list (message)"       NEVER:message    gate_lowrisk_path_class templates/welcome.html whatsapp_automation
chk "CLAUDE.md"                                               OTHER            gate_lowrisk_path_class CLAUDE.md gascity
chk "a JSON config"                                           OTHER            gate_lowrisk_path_class config/app.json whatsapp_automation
chk "a nested README (a README can sit beside code that loads it)" OTHER       gate_lowrisk_path_class src/x/README.md whatsapp_automation
chk "a test whose name is a never-word"                       NEVER:message    gate_lowrisk_path_class tests/test_envio.py whatsapp_automation
chk "a panel-looking path with a never-word beats the panel"  NEVER:money      gate_lowrisk_path_class daemons/painel_pix.py whatsapp_automation
chk "a never-word on production code names the category"      NEVER:lead       gate_lowrisk_path_class src/lead_x.py whatsapp_automation
chk "the gate's dispatcher is policy"                         POLICY           gate_lowrisk_path_class .gascity-gastown-hq/packs/town-deltas/assets/quality-gate-dispatcher.sh gascity
chk "the lane's own lib is policy"                            POLICY           gate_lowrisk_path_class .gascity-gastown-hq/packs/town-deltas/assets/gate-lane-lowrisk.lib.sh gascity
chk "the fast lane's lib is policy"                           POLICY           gate_lowrisk_path_class .gascity-gastown-hq/packs/town-deltas/assets/gate-fastlane.lib.sh gascity
chk "the lane tally is policy"                                POLICY           gate_lowrisk_path_class .gascity-gastown-hq/packs/town-deltas/assets/gate-lane-tally.py gascity
chk "a doc about the gate's policy is still policy by name"   POLICY           gate_lowrisk_path_class docs/runbooks/review-merge-policy.md gascity
chk "an empty path is not classifiable (inert: OTHER)"        OTHER            gate_lowrisk_path_class "" whatsapp_automation
# the invariant under every grant: the panel's own path carries no never-word (else the list could never be reached)
chk "the panel path carries no never-word"                    ""               gate_lowrisk_never_class "$PANEL"

echo "── 1c. the draw: deterministic on the bead id, one in five ──"
chk "ga-8i21njd, every 5th: cksum 495926743 mod 5"            3                gate_lowrisk_draw ga-8i21njd 5
chk "ga-8i21njd, every 7th: cksum 495926743 mod 7"            4                gate_lowrisk_draw ga-8i21njd 7
chk "every 1st: every bead draws 0 (the lane would be sampled out of use)" 0   gate_lowrisk_draw ga-8i21njd 1
chk "the same id twice gives the same draw (a re-queued marker keeps its draw)" "$(printf 'ga-8i21njd' | cksum | awk '{print $1 % 5}')" gate_lowrisk_draw ga-8i21njd 5
chk "an empty bead id has no draw"                            "(rc=1)"         gate_lowrisk_draw "" 5
chk "a zero divisor is no draw"                               "(rc=1)"         gate_lowrisk_draw ga-x 0
chk "a divisor that is not a number is no draw"               "(rc=1)"         gate_lowrisk_draw ga-x five
chk "an empty divisor is no draw"                             "(rc=1)"         gate_lowrisk_draw ga-x ""
# is it really one in five? 500 ids, none of them chosen: the share drawn 0 must sit near 20%, and every residue must occur
ZERO=0; N=0; SEEN_RES=""
i=1
while [ "$i" -le 500 ]; do
  d=$(printf 'ga-t%s' "$i" | cksum | awk '{print $1 % 5}')
  N=$((N+1)); [ "$d" = "0" ] && ZERO=$((ZERO+1))
  case " $SEEN_RES " in *" $d "*) ;; *) SEEN_RES="$SEEN_RES $d" ;; esac
  i=$((i+1))
done
{ [ "$ZERO" -ge 80 ] && [ "$ZERO" -le 120 ]; } && ok "the oracle: $ZERO of $N ids draw 0 (one in five, ±4 points)" || bad "the oracle's share drawn 0 is $ZERO of $N — not one in five"
# the lib's draw agrees with the oracle on every one of them
DIFFS=0; i=1
while [ "$i" -le 60 ]; do
  want=$(printf 'ga-t%s' "$i" | cksum | awk '{print $1 % 5}')
  got=$(pure gate_lowrisk_draw "ga-t$i" 5) || got="?"
  [ "$want" = "$got" ] || DIFFS=$((DIFFS+1))
  i=$((i+1))
done
[ "$DIFFS" = "0" ] && ok "the lib's draw equals the independent cksum oracle on 60 ids" || bad "the lib's draw differs from the oracle on $DIFFS of 60 ids"

echo "── 1d. the list of codes ──"
EXPECT_CODES="granted sampled disabled switch-off switch-unreadable lane-decided bad-inputs fastlane-lib-missing e5-active policy-files cap-invalid diff-failed count-failed empty-diff binary-file over-limit unclassifiable never-file not-allowed-file no-panel-file history-blocked history-unverified scan-findings scan-failed panel-external-call panel-near-write panel-syntax test-unrunnable test-failed decision-errored lib-not-loaded no-changed-files"
CODES_OUT=$(pure gate_lowrisk_codes) || CODES_OUT=""
GOT_CODES=$(printf '%s\n' "$CODES_OUT" | awk -F'\t' 'NF==2 && $1 != "" && $2 != "" {print $1}' | tr '\n' ' ' | sed 's/ $//')
WANT_SORTED=$(printf '%s\n' $EXPECT_CODES | sort | tr '\n' ' ' | sed 's/ $//')
GOT_SORTED=$(printf '%s\n' $GOT_CODES | sort | tr '\n' ' ' | sed 's/ $//')
[ -n "$GOT_CODES" ] && [ "$WANT_SORTED" = "$GOT_SORTED" ] && ok "gate_lowrisk_codes lists exactly the ${#EXPECT_CODES} characters of codes the lane can leave (code<TAB>label, no empty label)" || bad "code list differs: want [$WANT_SORTED] got [$GOT_SORTED]"
DUPS=$(printf '%s\n' $GOT_CODES | sort | uniq -d | tr '\n' ' ')
{ [ -n "$GOT_CODES" ] && [ -z "$DUPS" ]; } && ok "no code is listed twice" || bad "duplicate (or no) codes: '$DUPS'"

# ── 2. the decision, against a REAL git repo ─────────────────────────────────────────────────────────────────
cat > "$T/driver.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
FLLIB="$1"; LIB="$2"
# the dispatcher always has GC_CITY; a case decides whether this child has one, so what the caller had is put back
_had="${GC_CITY+set}"; _old="${GC_CITY-}"
if [ "${DRV_NO_FL:-0}" != "1" ]; then source "${DRV_FLLIB:-$FLLIB}"; fi
if [ -n "$_had" ]; then GC_CITY="$_old"; else unset GC_CITY; fi
source "$LIB"
# the lane makes many git calls; a fake that answers all of them alike would fail at the first. These lie about ONE read each.
gfn()              { git -C "$DRV_REPO" "$@"; }
failing_git()      { return 1; }
numstat_git()      { case " $* " in *" --numstat "*) printf '%b' "$DRV_NUMSTAT" ;; *) gfn "$@" ;; esac; }
numstat_fail_git() { case " $* " in *" --numstat "*) return 1 ;; *) gfn "$@" ;; esac; }
raw_fail_git()     { case " $* " in *" --raw "*) return 1 ;; *) gfn "$@" ;; esac; }
show_fail_git()    { case " $* " in *" show "*) return 1 ;; *) gfn "$@" ;; esac; }
GATE_LANE="${DRV_LANE_IN:-normal}"; GATE_LANE_REASON="keep-reason"; GATE_LANE_REASON_CODE="keep-code"; GATE_LANE_FILES="keep-files"; GATE_LANE_COUNTS="keep-counts"; GATE_LANE_DIGEST=""
rc=0
# no colon on base/bead/rig: a case that passes an EMPTY value means it (the lib must see the empty string, not a default)
gate_lowrisk_decide "${DRV_GITFN:-gfn}" "${DRV_BASE-main}" "${DRV_HEAD-}" "${DRV_BEAD-ga-8i21njd}" "${DRV_RIG-whatsapp_automation}" "${DRV_POLICY:-}" || rc=$?
dg=no; [ -n "${GATE_LANE_DIGEST:-}" ] && dg=yes
printf 'RC=%s\nLANE=%s\nCODE=%s\nLINES=%s\nDRAW=%s\nLCODE=%s\nREASON=%s\nWHY=%s\nCOUNTS=%s\nFILES=%s\nDIGEST=%s\n' \
  "$rc" "$GATE_LANE" "${GATE_LR_CODE:-}" "${GATE_LR_LINES:-}" "${GATE_LR_DRAW:-}" "${GATE_LANE_REASON_CODE:-}" \
  "$(printf '%s' "${GATE_LANE_REASON:-}" | tr '\n' '|')" "$(printf '%s' "${GATE_LR_WHY:-}" | tr '\n' '|')" \
  "${GATE_LANE_COUNTS:-}" "$(printf '%s' "${GATE_LANE_FILES:-}" | tr '\n' '|')" "$dg"
EOF

REPO="$T/repo"
git init -q -b main "$REPO" 2>/dev/null || { git init -q "$REPO"; git -C "$REPO" checkout -q -b main; }
git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t; git -C "$REPO" config commit.gpgsign false
git -C "$REPO" config core.hooksPath "$T/nohooks"
mkdir -p "$REPO/daemons" "$REPO/docs/runbooks" "$REPO/src" "$REPO/tests"
printf 'base\n' > "$REPO/README.txt"
i=1; : > "$REPO/$PANEL"; while [ "$i" -le 100 ]; do printf 'def row_%s(): return %s\n' "$i" "$i" >> "$REPO/$PANEL"; i=$((i+1)); done
printf '# runbook\n' > "$REPO/docs/runbooks/painel.md"
printf 'x = 1\n' > "$REPO/src/app.py"
git -C "$REPO" add -A; git -C "$REPO" commit -q -m base

BR_N=0; BR=""
newb()   { BR_N=$((BR_N+1)); BR="case-$BR_N"; git -C "$REPO" checkout -q -b "$BR" main; }
fin()    { git -C "$REPO" add -A; git -C "$REPO" commit -q -m "${1:-$BR}"; }
doneb()  { git -C "$REPO" checkout -q main; }
gen()    { local n="$1" tag="$2" i=1; while [ "$i" -le "$n" ]; do printf '%s_%s = %s\n' "$tag" "$i" "$i"; i=$((i+1)); done; }   # N distinct python-ish lines
app()    { mkdir -p "$REPO/$(dirname "$1")"; gen "$2" "${3:-add}" >> "$REPO/$1"; }                                            # append N lines
put()    { mkdir -p "$REPO/$(dirname "$1")"; printf '%s' "$2" > "$REPO/$1"; }                                               # exact content
newf()   { mkdir -p "$REPO/$(dirname "$1")"; gen "$2" "${3:-new}" > "$REPO/$1"; }                                           # a new file of N lines
rephead() { local f="$REPO/$1" n="$2"; { gen "$n" "${3:-rep}"; tail -n +$((n+1)) "$f"; } > "$f.tmp"; mv "$f.tmp" "$f"; }       # rewrite the first N lines (N added + N deleted)
TOK_OK=$'#!/bin/bash\nexit 0\n'; TOK_BAD=$'#!/bin/bash\nexit 1\n'
# a bead id per draw value, found with the independent oracle: SAMP (draws 0, goes to the reviewer) and one id for each of the other four
SAMP=""; ID1=""; ID2=""; ID3=""; ID4=""; i=1
while [ "$i" -le 400 ]; do
  id="ga-w$i"; d=$(printf '%s' "$id" | cksum | awk '{print $1 % 5}')
  case "$d" in 0) [ -n "$SAMP" ] || SAMP="$id" ;; 1) [ -n "$ID1" ] || ID1="$id" ;; 2) [ -n "$ID2" ] || ID2="$id" ;; 3) [ -n "$ID3" ] || ID3="$id" ;; 4) [ -n "$ID4" ] || ID4="$id" ;; esac
  i=$((i+1))
done
{ [ -n "$SAMP" ] && [ -n "$ID1" ] && [ -n "$ID2" ] && [ -n "$ID3" ] && [ -n "$ID4" ]; } && ok "found a bead id for every draw value (sampled: $SAMP)" || bad "no bead id found for some draw: $SAMP/$ID1/$ID2/$ID3/$ID4"
GOOD=ga-8i21njd   # draws 3: not sampled

OUT=""; SEEN_CODES=""
field() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -1; }
# decide <branch> [ENV=VAL ...] — runs the driver under the daemon's shell, leaves its output in $OUT
decide() {
  local b="$1"; shift
  OUT=$(lr_env DRV_REPO="$REPO" DRV_HEAD="$b" "$@" "$B32" "$T/driver.sh" "$FLLIB" "$LIB" 2>&1) || true
}
# expect <label> <lane> <code> — assert the last decision. A grant is rc 0 and lane=lowrisk; every refusal is rc 1, the lane left exactly as the
# caller had it, and NO lane variable written (the third state is the inert one: a refusal never looks like a decision)
expect() {
  local label="$1" wl="$2" wc="$3" gl gc rc lc
  gl=$(field LANE); gc=$(field CODE); rc=$(field RC); lc=$(field LCODE)
  SEEN_CODES="$SEEN_CODES $gc"
  if [ "$gl" = "$wl" ] && [ "$gc" = "$wc" ]; then
    if [ "$wl" = "lowrisk" ]; then
      [ "$rc" = "0" ] && ok "$label → lane=lowrisk code=$wc" || bad "$label: a grant must be rc 0, got rc=$rc"
    else
      if [ "$rc" != "1" ]; then bad "$label: a refusal must be rc 1, got rc=$rc"
      elif [ "$lc" != "keep-code" ] || [ "$(field REASON)" != "keep-reason" ] || [ "$(field COUNTS)" != "keep-counts" ] || [ "$(field FILES)" != "keep-files" ] || [ "$(field DIGEST)" != "no" ]; then
        bad "$label: a refusal changed a lane variable (code='$lc' reason='$(field REASON)' counts='$(field COUNTS)' files='$(field FILES)' digest='$(field DIGEST)')"
      else ok "$label → lane=$wl code=$wc (nothing written)"; fi
    fi
    return 0
  fi
  bad "$label: want lane=$wl code=$wc, got lane='$gl' code='$gc' rc='$rc' why='$(field WHY)' $(printf '%s' "$OUT" | grep -v -E '^(RC|LANE|CODE|LINES|DRAW|LCODE|REASON|WHY|COUNTS|FILES|DIGEST)=' | head -3 | tr '\n' ' ')"
  return 1
}

echo "── 2a. the grant, and what it reports ──"
newb; app "$PANEL" 10; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "10 lines on the panel" lowrisk granted
[ "$(field LINES)" = "10" ] && ok "  …the measured changed lines are reported (10)" || bad "  …LINES want 10, got '$(field LINES)'"
[ "$(field LCODE)" = "lowrisk" ] && ok "  …GATE_LANE_REASON_CODE is lowrisk" || bad "  …LCODE want lowrisk, got '$(field LCODE)'"
case "$(field REASON)" in *low-risk*) ok "  …the reason says low-risk (the log line reads it)" ;; *) bad "  …REASON should say low-risk, got '$(field REASON)'" ;; esac
# the reason is what the Mayor reads on the marker: it says what the lane CHECKED in the panel, no more (it used to say the panel's added lines "make no outside call" — true of one denylist, not of the file)
case "$(field REASON)" in *"within 40 lines"*compile*|*compile*"within 40 lines"*) ok "  …and says what was checked in the panel: no writer added, none within 40 lines of the change, the file compiles" ;; *) bad "  …the reason should say what was checked in the panel (no writer added or within 40 lines, compiles): '$(field REASON)'" ;; esac
case "$(field COUNTS)" in *panel=1*) ok "  …the counts carry panel=1" ;; *) bad "  …COUNTS want panel=1, got '$(field COUNTS)'" ;; esac
case "$(field FILES)" in *"$PANEL"*) ok "  …the file that decided is listed" ;; *) bad "  …FILES want $PANEL, got '$(field FILES)'" ;; esac
[ "$(field DIGEST)" = "yes" ] && ok "  …the diff fingerprint is set (the push-time confirmation needs it)" || bad "  …no fingerprint on a grant"
[ "$(field DRAW)" = "3" ] && ok "  …the draw is reported (3)" || bad "  …DRAW want 3, got '$(field DRAW)'"
for id in "$ID1" "$ID2" "$ID3" "$ID4"; do decide "$B" DRV_BEAD="$id"; expect "an eligible change, bead $id (draw $(printf '%s' "$id" | cksum | awk '{print $1 % 5}'))" lowrisk granted; done
newb; app "$PANEL" 5; put docs/runbooks/painel.md $'# runbook\nmore text\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a runbook" lowrisk granted
newb; app "$PANEL" 5; put tests/ok.selftest.sh "$TOK_OK"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a selftest that exits 0 (the lane runs it)" lowrisk granted
newb; rephead "$PANEL" 25 swap; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "25 lines rewritten on the panel = 25 added + 25 deleted = 50 changed" lowrisk granted
[ "$(field LINES)" = "50" ] && ok "  …added and deleted lines both count (50)" || bad "  …LINES want 50, got '$(field LINES)'"

echo "── 2b. the sample: one in five eligible changes goes to the reviewer ──"
newb; app "$PANEL" 10; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$SAMP"; expect "an eligible change whose bead draws 0" normal sampled
[ "$(field DRAW)" = "0" ] && ok "  …the draw is reported (0)" || bad "  …DRAW want 0, got '$(field DRAW)'"
case "$(field WHY)" in *eligible*|*elegiv*) ok "  …the reason says it WAS eligible (so the report counts it as such)" ;; *) bad "  …WHY should say the change was eligible, got '$(field WHY)'" ;; esac
R1=$(decide "$B" DRV_BEAD="$SAMP"; field CODE); R2=$(decide "$B" DRV_BEAD="$SAMP"; field CODE); R3=$(decide "$B" DRV_BEAD="$SAMP"; field CODE)
[ "$R1|$R2|$R3" = "sampled|sampled|sampled" ] && ok "  …the same bead is sampled on every sweep (deterministic: a re-queue does not re-roll)" || bad "  …sampling is not stable: $R1|$R2|$R3"
decide "$B" DRV_BEAD="$SAMP" GATE_LOWRISK_SAMPLE_EVERY=1;  expect "every=1: all beads are sampled" normal sampled
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_SAMPLE_EVERY=1;  expect "every=1 on the bead that draws 3: still sampled (draw mod 1 is 0)" normal sampled
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_SAMPLE_EVERY=10; expect "every=10: a bead that draws 3 of 10 is not sampled" lowrisk granted
for bad_every in 0 11 abc -5 "1,5" "5 0" 99999; do decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_SAMPLE_EVERY="$bad_every"; expect "sample rate unreadable ('$bad_every')" normal cap-invalid; done
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_SAMPLE_EVERY=;   expect "sample rate set but empty (= the documented default)" lowrisk granted
# the draw comes LAST: a change that is not eligible is never "sampled" (it would inflate the sample and its failure rate)
newb; app "$PANEL" 10; app src/app.py 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$SAMP"; expect "a bead that draws 0 but whose change is not eligible: refused for the file, not 'sampled'" normal not-allowed-file

echo "── 2c. the size: 50 changed lines, inclusive, tests and docs counted ──"
newb; app "$PANEL" 50; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "exactly 50 changed lines" lowrisk granted
newb; app "$PANEL" 51; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "51 changed lines" normal over-limit
newb; app "$PANEL" 30; newf docs/runbooks/painel2.md 20; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "30 panel + 20 doc lines = 50" lowrisk granted
newb; app "$PANEL" 30; newf docs/runbooks/painel2.md 21; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "30 panel + 21 doc lines = 51 (docs count)" normal over-limit
newb; app "$PANEL" 20; newf tests/data/rows.txt 30; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "20 panel + 30 test-fixture lines = 50" lowrisk granted
newb; app "$PANEL" 20; newf tests/data/rows.txt 31; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "20 panel + 31 test-fixture lines = 51 (tests count too)" normal over-limit
newb; app "$PANEL" 21; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_MAX_LINES=20;  expect "cap lowered to 20 by env, 21 lines" normal over-limit
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_MAX_LINES=21;  expect "cap 21 by env, 21 lines" lowrisk granted
for badcap in abc 0 -5 "1,200" 99999 "20 0" 501 0050; do decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_MAX_LINES="$badcap"; expect "cap unreadable ('$badcap')" normal cap-invalid; done
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_MAX_LINES=500; expect "cap 500 (the ceiling) is a cap" lowrisk granted
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_MAX_LINES=;    expect "cap set but empty (= the documented default of 50)" lowrisk granted

echo "── 2d. which files: positive evidence only ──"
newb; newf docs/runbooks/a.md 5; fin; doneb; B=$BR;                    decide "$B" DRV_BEAD="$GOOD"; expect "docs only: the DOC/TEST fast lane's territory" normal no-panel-file
newb; put tests/ok.selftest.sh "$TOK_OK"; fin; doneb; B=$BR;           decide "$B" DRV_BEAD="$GOOD"; expect "tests only" normal no-panel-file
newb; newf docs/runbooks/a.md 5; put tests/ok.selftest.sh "$TOK_OK"; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD"; expect "docs and tests only" normal no-panel-file
newb; app "$PANEL" 5; app src/app.py 3; fin; doneb; B=$BR;             decide "$B" DRV_BEAD="$GOOD"; expect "the panel and production code" normal not-allowed-file
case "$(field WHY)" in *src/app.py*) ok "  …the refusal names the file that is not on the list" ;; *) bad "  …WHY should name src/app.py, got '$(field WHY)'" ;; esac
newb; app "$PANEL" 5; put agents/x/prompt.md $'# prompt\n'; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a prompt" normal not-allowed-file
newb; app "$PANEL" 5; put CLAUDE.md $'# rules\n'; fin; doneb; B=$BR;   decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a CLAUDE.md" normal not-allowed-file
newb; app "$PANEL" 5; put config/app.json $'{}\n'; fin; doneb; B=$BR;  decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a JSON config" normal not-allowed-file
newb; app "$PANEL" 5; put src/x/README.md $'# nested\n'; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a nested README" normal not-allowed-file
newb; app "$PANEL" 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD" DRV_RIG=property_scrapers; expect "the same panel path in another rig" normal not-allowed-file
decide "$B" DRV_BEAD="$GOOD" DRV_RIG=;                  expect "the same panel path with no rig (unknown = inert)" normal not-allowed-file
for pair in "money:tests/test_pix_x.selftest.sh" "message:tests/test_envio_x.selftest.sh" "lead:tests/test_lead_x.selftest.sh" "secret:tests/test_token_x.selftest.sh"; do
  cat="${pair%%:*}"; p="${pair#*:}"
  newb; app "$PANEL" 5; put "$p" "$TOK_OK"; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "the panel and a test file named for $cat" normal never-file
  case "$(field WHY)" in *"$cat"*"$p"*|*"$p"*"$cat"*) ok "  …the refusal names the category ($cat) and the file" ;; *) bad "  …WHY should name $cat and $p, got '$(field WHY)'" ;; esac
done
newb; app "$PANEL" 5; put src/pix_pay.py $'x = 1\n'; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD"; expect "production code with a money word: the never-list answers before the 'not on the list' one" normal never-file
newb; app "$PANEL" 5; put .env $'A=1\n'; fin; doneb; B=$BR;             decide "$B" DRV_BEAD="$GOOD"; expect "a .env file" normal never-file
newb; put daemons/painel_pix.py $'x = 1\n'; fin; doneb; B=$BR;          decide "$B" DRV_BEAD="$GOOD"; expect "a never-word beats a panel-looking path, with nothing else in the diff" normal never-file
newb; app "$PANEL" 5; put .gascity-gastown-hq/packs/town-deltas/assets/gate-lane-lowrisk.lib.sh $'# x\n'; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD"; expect "the panel and the lane's own lib (the gate's policy never runs on itself)" normal policy-files
newb; app "$PANEL" 5; put .gascity-gastown-hq/packs/town-deltas/assets/quality-gate-dispatcher.sh $'# x\n'; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD"; expect "the panel and the dispatcher" normal policy-files
newb; app "$PANEL" 5; fin; doneb; B=$BR; decide "$B" DRV_BEAD="$GOOD" DRV_POLICY=quality-gate-x.sh; expect "the dispatcher says the diff touches the gate's policy files" normal policy-files

echo "── 2e. the diff has to be readable ──"
git -C "$REPO" branch same-as-main main
decide same-as-main DRV_BEAD="$GOOD";                                  expect "a branch with no change" normal empty-diff
newb; app "$PANEL" 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=failing_git;                    expect "git fails on everything (cannot even resolve base/head)" normal diff-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_fail_git;               expect "git fails on --numstat only" normal diff-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=raw_fail_git;                   expect "git fails on --raw only" normal diff-failed
decide "$B" DRV_BEAD="$GOOD" DRV_BASE=does-not-exist;                  expect "the base does not resolve" normal diff-failed
decide does-not-exist DRV_BEAD="$GOOD";                                expect "the head does not resolve" normal diff-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_git DRV_NUMSTAT='not-a-number\tx\tdaemons/painel_visibilidade.py\n'; expect "a numstat row that is not numbers" normal count-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_git DRV_NUMSTAT='\t\t\n';                                              expect "a numstat of blank rows (nothing read)" normal count-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_git DRV_NUMSTAT='5\t0\t\n';                                            expect "a numstat row with no path" normal count-failed
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_git DRV_NUMSTAT='-\t-\tassets/logo.bin\n5\t0\tdaemons/painel_visibilidade.py\n'; expect "a binary file in the diff" normal binary-file
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=numstat_git DRV_NUMSTAT='';                                                    expect "an empty numstat for a diff that has files" normal empty-diff
newb; app "$PANEL" 5; ln -s "$PANEL" "$REPO/docs/runbooks/link.md"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a symlink in the diff (what it points at is not in the diff)" normal unclassifiable
newb; app "$PANEL" 5; put $'docs/runbooks/a"quote.md' $'x\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a path that git has to quote" normal unclassifiable
newb; app "$PANEL" 5; put docs/runbooks/exec.md $'x\n'; chmod 755 "$REPO/docs/runbooks/exec.md"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an executable file with an eligible name is a regular file (100755)" lowrisk granted
newb; app "$PANEL" 5; git -C "$REPO" rm -q docs/runbooks/painel.md; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a deleted runbook is a change like another" lowrisk granted

echo "── 2f. the commits the push publishes, not only the tip ──"
newb; put src/tmp_one.py $'x = 1\n'; fin c1; git -C "$REPO" rm -q src/tmp_one.py; app "$PANEL" 5; fin c2; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a production file added in one commit and deleted in the next: the tip is clean, the history is not" normal history-blocked
newb; app "$PANEL" 1 a; fin c1; app "$PANEL" 1 b; fin c2; app "$PANEL" 1 c; fin c3; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD";                              expect "three small commits" lowrisk granted
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_COMMIT_MAX=2;    expect "more commits than the cap (2)" normal history-unverified
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_COMMIT_MAX=abc;  expect "a garbage commit cap is the default (30), never no limit" lowrisk granted
newb; app "$PANEL" 5; fin c1; git -C "$REPO" checkout -q -b side main; put docs/runbooks/side.md $'s\n'; fin s1; git -C "$REPO" checkout -q "$BR"
git -C "$REPO" merge -q --no-ff -m "Merge side" side 2>/dev/null; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a clean merge commit with nothing of its own" lowrisk granted

echo "── 2g. the content scan (the fast lane's own: long numbers, credentials) ──"
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\ncpf = 12345678901\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an 11-digit number on an added line" normal scan-findings
if [ "$(field CODE)" != "scan-findings" ] || [ -z "$(field WHY)" ]; then bad "  …no refusal to read (code='$(field CODE)')"
else case "$(field WHY)" in *12345678901*) bad "  …the refusal must NEVER carry the matched value: '$(field WHY)'" ;; *) ok "  …and the refusal does not carry the matched value" ;; esac; fi
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nkey = "AKIAIOSFODNN7EXAMPLE"\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an AWS-key shape on an added line" normal scan-findings
newb; app "$PANEL" 2; fin c1; put docs/runbooks/n.md $'phone 31 99999 8888\n'; fin c2; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a phone number in a runbook added by the second commit" normal scan-findings
newb; app "$PANEL" 5; fin; doneb; B=$BR
NOSCAN="$T/noscan"; mkdir -p "$NOSCAN"; cp "$FLLIB" "$NOSCAN/gate-fastlane.lib.sh"
decide "$B" DRV_BEAD="$GOOD" DRV_FLLIB="$NOSCAN/gate-fastlane.lib.sh"; expect "the scanner is missing beside the fast lane's lib: unverified is not clean" normal scan-failed
decide "$B" DRV_BEAD="$GOOD" DRV_NO_FL=1;                              expect "the fast lane's lib is not loaded (no scanner, no test runner)" normal fastlane-lib-missing

echo "── 2h. the panel's own code: no call that acts on the outside ──"
for pair in 'requests.post("http://x", json=d)|requests' 'import subprocess|subprocess' 'subprocess.run(["ls"])|subprocess' 'os.system("x")|os.system' 'import smtplib|smtplib' \
            'urlopen(u)|urlopen' 'whapi.send(x)|whapi' 'pipedrive.update(d)|pipedrive' 'INSERT INTO t VALUES (a)|insert into' 'delete from t|delete from' \
            'open(p, "w")|open-write' 'os.remove(p)|os.remove' 'shutil.rmtree(p)|rmtree' 'pw = os.environ["PW"]|environ' 'x = os.getenv("A")|getenv' \
            'password = "abc"|password' 'eval(s)|eval' 'exec(s)|exec' 'sock = socket.socket()|socket'; do
  line="${pair%|*}"; what="${pair##*|}"
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an added panel line with $what" normal panel-external-call
done
# a line ADDED with a content that starts with "++ " is "+++ ..." in the diff, the same three characters as a file header: python reads "++ f(x)" as a unary plus on the
# call, which RUNS it. The reader must tell a header (before the first hunk) from a line of content (after it), never skip a line by how it looks
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n++ requests.post(x)\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an added line that looks like a diff header (++ + a call)" normal panel-external-call
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n++ subprocess.run(x)\n-- y\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "…and another one, next to a line that starts like a removal header" normal panel-external-call
# names that reach the same things without saying them
for pair in 'importlib.import_module("x")|importlib' 'getattr(a, "b")()|getattr' 'setattr(a, "b", c)|setattr' 'compile(src, "f", "exec")|compile' 'g = globals()|globals' 'import pickle|pickle' 'import ctypes|ctypes'; do
  line="${pair%|*}"; what="${pair##*|}"
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an added panel line that reaches code by name: $what" normal panel-external-call
done
# a NEW import is a new capability: only a small list of modules that cannot act on the outside may be imported by the panel's diff
for line in 'import json' 'import re' 'from datetime import datetime' 'import json, re' 'from collections import defaultdict' 'import html as h'; do
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "a new import of a module that cannot act outside: '$line'" lowrisk granted
done
for line in 'import os' 'import json, os' 'from os import path' 'import requests' 'from . import helper' 'from .x import y' 'import sqlite3' 'import shutil as s' 'from urllib import request' 'import operator'; do
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "a new import outside the list: '$line'" normal panel-external-call
done
# a line is read by its SHAPE, so the shape has to be strict: the word `import` in anything but a plain `import a, b` / `from x import ...` is a line the lane cannot
# read, and what it cannot read it does not grant (a ';', a statement before it, a continuation, a one-line `if`)
for line in 'x = 1; import os' 'import json; import os' 'if x: import os' 'import json, \' 'from json import x; import os' 'x = 1  # import os later' 'exec("import os")'; do
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an import the lane cannot read as a plain one: '$line'" normal panel-external-call
done
# Python ends a line at a carriage return too, and git and this reader do not: "# note<CR>import os" is a comment to the reader and a comment plus an import to Python.
# A CR anywhere in what the panel's diff adds is a line break the lane does not see, so it is not cleared (and a file with CRLF endings goes to a reviewer, which is the
# conservative side). A continuation (a line that ends with a backslash) joins the next line to this one, so a reader that takes lines one by one reads half of it.
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n# note\rimport os\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a carriage return hides an import behind a comment" normal panel-external-call
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nx = 1\r\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "any carriage return in the added text (here a CRLF ending)" normal panel-external-call
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nfrom os \\\nimport json\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a from-line continued onto the next one (from os \\ + import json)" normal panel-external-call
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nx = 1 + \\\n    2\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "any added line that ends in a continuation is a line this reader reads by halves" normal panel-external-call
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nfrom os\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a line that starts with from and is not the whole of a plain from-import" normal panel-external-call
# a source-encoding cookie (PEP 263) changes how the WHOLE file is decoded, which a reader that takes the added lines as they are does not see
for line in '# -*- coding: utf-7 -*-' '# vim: set fileencoding=utf-16 :' '# coding=unicode_escape'; do
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an encoding cookie in the panel's added lines: '$line'" normal panel-external-call
done
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n# a comment about coding style, with no cookie\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the word coding in a comment is not a cookie" lowrisk granted
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n# a comment may end with a backslash \\\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a comment ending in a backslash continues nothing (python ends a comment at the line end)" lowrisk granted
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n# import os is not needed here\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a line that is only a comment can say the word (it runs nothing)" lowrisk granted
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nfrom collections import (\n    defaultdict,\n    OrderedDict,\n)\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a parenthesised multi-line import of a module on the list" lowrisk granted
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nfrom os import (\n    path,\n)\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "…and the same shape for a module that is not on it" normal panel-external-call
for pair in 'k = operator.attrgetter("run")|attrgetter' 'k = operator.methodcaller("run")|methodcaller' 'c = a.__class__|__class__' 'g = f.__globals__|__globals__' 'm = C.__mro__|__mro__' 'b = C.__bases__|__bases__'; do
  line="${pair%|*}"; what="${pair##*|}"
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "a panel line that calls or walks to code by attribute name: $what" normal panel-external-call
done
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nhtml = "<b>Sem tarefas</b>"\nrows.sort(key=lambda r: r.prio)\ncolor = "#336699"\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "presentation-only lines (a label, a sort, a colour)" lowrisk granted
newb; app "$PANEL" 3; put docs/runbooks/api.md $'call requests.post(url) from the panel\nuse subprocess.run\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the same words in a RUNBOOK are prose, not code" lowrisk granted
newb; git -C "$REPO" show main:"$PANEL" | sed 's/^def row_1(): return 1$/requests.post(x)/' > "$REPO/$PANEL.new"; mv "$REPO/$PANEL.new" "$REPO/$PANEL"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an ADDED call replacing an ordinary line" normal panel-external-call
git -C "$REPO" checkout -q main
printf 'requests.post(old)\n' >> "$REPO/$PANEL"; git -C "$REPO" add -A; git -C "$REPO" commit -q -m "main already has a call"
newb; { grep -v '^requests.post(old)$' "$REPO/$PANEL"; printf 'new_1 = 1\n'; } > "$REPO/$PANEL.new"; mv "$REPO/$PANEL.new" "$REPO/$PANEL"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "REMOVING a line that has a call is not adding one (only added lines are read)" lowrisk granted
# main is clean again: the cases below append to the END of the panel, and a call left there by the case above would be "next to" every one of them (section 2l)
git -C "$REPO" checkout -q main; git -C "$REPO" reset -q --hard HEAD~1

# ── gate attempt 1, blocking 2 (root-class:comment-lies): the panel is NOT a file that only reads and renders. daemons/painel_visibilidade.py holds the panel's OWN write routes
# (/api/bead/*/approve|block|kill|..., POST /api/marker/<id>/rank) that write beads through its own helpers (_bd_write, _run_bd): docs/superpowers/specs/2026-07-04-gate-priority-design.md §6.
# A denylist of outside-world names does not see a line that calls the file's own mutator, so the lane has to name them.
echo "── 2k. the panel's OWN writers: a line that ADDS one is not a change that only reads and renders ──"
for pair in '_bd_write(store, ["update", bead_id, "--add-label", "story:approved"])|_bd_write (the line the reviewer verified)' \
            'r = _run_bd(["show", bead_id])|_run_bd (even a read: a new reach into the bead store)' 'out = run_bd(["list"])|run_bd' \
            '@app.route("/api/x", methods=["POST"])|route with methods POST' '@app.post("/api/x")|@app.post' '@bp.route("/x")|@bp.route' '@app.get("/x")|@app.get (a new endpoint)' \
            'app.add_url_rule("/x", view_func=f)|add_url_rule' 'bp = Blueprint("x", __name__)|Blueprint' 'app.register_blueprint(bp)|register_blueprint' \
            'body = request.get_json()|request.get_json' 'name = request.form["name"]|request.form' 'data = request.json|request.json' 'raw = request.data|request.data' \
            'args = ["close", bead_id]|bd verb close' 'args = ["update", bead_id]|bd verb update' "args = ['create', title]|bd verb create (single quotes)" 'args = ["label", "add", bead_id, "x"]|bd label add' \
            'flag = "--add-label"|--add-label' 'flag = "--set-metadata"|--set-metadata' 'flag = "--remove-label"|--remove-label' \
            '_run_gc(["session", "nudge", s])|_run_gc' 'args = ["nudge", s]|gc verb nudge' \
            'fetch("/api/x", {method: "POST"})|js fetch POST' "xhr.open('POST', u)|xhr.open POST" '<form method="post" action="/x">|html form post' \
            'c = app.test_client()|test_client' 'client.post("/x")|.post(' 'cache.delete(k)|.delete(' ; do
  line="${pair%|*}"; what="${pair##*|}"
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an added panel line with the panel's own writer: $what" normal panel-external-call
done
# the obvious holes of the OUTSIDE-world lists (an automated security review of the push, 17/12): the os-level ways to start or kill a process, to write, link or truncate a file, to change the
# environment, and a file opened in ANY mode. A denylist stays a net — the root fix is an ast allowlist, named in the runbook as the next hardening — but a gap this easy to name is closed.
# (Every line below is TEXT written into a fixture panel file and read by regexes: nothing here is executed.)
for pair in 'os.execv(p, a)|os.exec' 'os.spawnl(0, p, p)|os.spawn' 'os.posix_spawn(p, a, e)|os.posix_spawn' 'pid = os.fork()|os.fork' 'os.kill(pid, 9)|os.kill' 'os.killpg(g, 9)|os.killpg' \
            'os.truncate(p, 0)|os.truncate' 'os.symlink(a, b)|os.symlink' 'os.link(a, b)|os.link' 'os.chown(p, 0, 0)|os.chown' 'os.write(fd, data)|os.write' 'fd = os.open(p, flags)|os.open' \
            'os.putenv(k, v)|os.putenv' 'os.utime(p, None)|os.utime' 'os.removedirs(p)|os.removedirs' 'p.mkdir()|Path.mkdir' 'p.touch()|Path.touch' 'p.chmod(0o600)|Path.chmod' 'p.symlink_to(t)|Path.symlink_to' \
            'f = open(p)|open(p), a new file access in any mode' 'f = open(p, mode)|open with a mode that is not a literal' 'raw = open(p, "rb").read()|open for reading' 'text = open(p, encoding="utf-8").read()|open with a keyword only' \
            'f = p.open("w")|Path.open in a write mode' "f = p.open('a')|Path.open in append mode" 'f = p.open(mode="r")|Path.open with a mode keyword' 'f = Path(name).open()|Path(...).open, a new file access' 'p.rename(q)|Path.rename' 'os.ftruncate(fd, 0)|os.ftruncate' \
            'f = Path(name).resolve().open()|Path(...) with a call before .open' 'f = Path(a).joinpath(b).open("w")|Path(...).joinpath(...).open' 'f = os.fdopen(n, mode)|os.fdopen with a mode that is a variable'; do
  line="${pair%|*}"; what="${pair##*|}"
  newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n'"$line"$'\n'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an added panel line the first lists missed: $what" normal panel-external-call
done
# …and the words next to them that are NOT a file or a process: a method of a UI object, a reopen, a string method, an HTML attribute
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\ndrawer.open(card_id)\nwindow.open(url)\nwindow.open("about:blank")\nreopen_hint = "reabrir"\nlabel = name.replace("a", "b")\ndetails = "<details open>"\nlink_text = "link"\nwritten = "write"\nsep = os.linesep\nforked = "fork"\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a method named open on an object, a replace, os.linesep, words like link, write or fork: not a file and not a process" lowrisk granted
# a call that spans lines: the line that NAMES the writer is the one refused (the arguments below it need not say anything)
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\n_bd_write(\n    store,\n    argv,\n)\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a writer called over several lines" normal panel-external-call
# the nets are no broader than their evidence: ordinary words of a UI that merely CONTAIN a verb are not a write
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\ncols = [{"id": "sua_vez", "label": "Sua vez", "color": "#336699"}]\nbtn = "<button class=btn-close>Fechar</button>"\ntxt = "Atualizar a lista"\nwhen = row.get("updated_at") or row.get("closed_at")\ntitle = "Criar tarefa"\nel.classList.add("open")\nstate = "closed"\nshown = [r for r in rows if r.prio]\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "ordinary UI words that contain a verb (label, close, updated_at, Atualizar, Criar) are not a write" lowrisk granted

# ── an edit NEXT TO a writer. The lane reads the ADDED lines only, so a worker's mistake inside an existing write route (a condition, an argument, a guard) adds no recognisable
# token. The lines the diff did NOT touch, within 40 lines either side of a change, are read against the write families too: a change that sits next to a writer is reviewed.
echo "── 2l. an edit NEXT TO one of the panel's writers is reviewed (40 lines either side) ──"
MAIN_CLEAN=$(git -C "$REPO" rev-parse main)
mainset() { # <line-no> <text> — main's panel gets <text> in place of that line: a writer the base ALREADY has (it is untouched by the case)
  git -C "$REPO" checkout -q main
  awk -v n="$1" -v t="$2" 'NR==n{print t; next} {print}' "$REPO/$PANEL" > "$REPO/$PANEL.new" && mv "$REPO/$PANEL.new" "$REPO/$PANEL"
  git -C "$REPO" add -A; git -C "$REPO" commit -q -m "main has a writer at line $1"
}
insafter() { # <line-no> <text> — on the case branch: <text> as a NEW line right after line <line-no> of the panel
  awk -v n="$1" -v t="$2" '{print} NR==n{print t}' "$REPO/$PANEL" > "$REPO/$PANEL.new" && mv "$REPO/$PANEL.new" "$REPO/$PANEL"
}
delline() { # <line-no> — on the case branch: line <line-no> of the panel is deleted (a change with NO added line)
  awk -v n="$1" 'NR!=n{print}' "$REPO/$PANEL" > "$REPO/$PANEL.new" && mv "$REPO/$PANEL.new" "$REPO/$PANEL"
}
mainset 50 '_bd_write(store, labels)'
newb; insafter 89 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a harmless line added 40 lines after a writer (the writer is the first line of its context)" normal panel-near-write
newb; insafter 90 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "…added 41 lines after it: out of the window" lowrisk granted
newb; insafter 10 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a harmless line added 40 lines BEFORE a writer (the writer is the last line of its context)" normal panel-near-write
newb; insafter 9 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "…added 41 lines before it: out of the window" lowrisk granted
newb; insafter 51 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a harmless line added right next to a writer" normal panel-near-write
case "$(field WHY)" in *"$PANEL"*"40 lines"*) ok "  …the reason names the file and the window, not the line" ;; *) bad "  …the reason should name the file and the 40 lines: '$(field WHY)'" ;; esac
case "$(field WHY)" in *"_bd_write"*) bad "  …the reason must never carry the matched text: '$(field WHY)'" ;; *) ok "  …and carries no matched text" ;; esac
newb; delline 51; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a PURE DELETION next to a writer (a removed guard has no added line to read)" normal panel-near-write
newb; delline 50; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "deleting the writer itself, with none other near: removing a call is not adding one" lowrisk granted
newb; delline 95; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a pure deletion far from every writer" lowrisk granted
# one case per write family as the writer the edit sits beside (the families an ADDED line meets and the ones the context meets are the same list)
for pair in '@app.route("/api/bead/<id>/approve", methods=["POST"])|route' 'payload = request.get_json()|request body' 'subprocess.run(cmd)|process' 'requests.post(u)|requests' \
            'args = ["update", b, "--add-label", "x"]|bd verb and flag' 'r = _run_bd(["show", b])|_run_bd' 'INSERT INTO t VALUES (1)|sql write' 'whapi.send(x)|a service' 'open(p, "w")|file write' \
            'token = secret_value|a secret' 'fetch(u, {method: "DELETE"})|js DELETE' 'os.kill(pid, 9)|os.kill' 'os.truncate(p, 0)|os.truncate'; do
  line="${pair%|*}"; what="${pair##*|}"
  mainset 50 "$line"
  newb; insafter 51 'shown = 1'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an edit beside an existing $what" normal panel-near-write
done
# what the context is NOT read for: capability words (a name that reaches code, a source cookie, the environment) matter in what an edit ADDS, not in what stands beside it.
# (Every line in the list below is TEXT written into a fixture panel file and read by the lane's regexes: nothing in this test evaluates, executes or imports any of it.)
for line in 'v = os.environ.get("X")' 'f = getattr(a, "b")' 'v = eval(s)' '# -*- coding: utf-8 -*-' 'import importlib' 'cfg = open(path).read()'; do
  mainset 50 "$line"
  newb; insafter 51 'shown = 1'; fin; doneb; B=$BR
  decide "$B" DRV_BEAD="$GOOD"; expect "an edit beside '$line' (no writer: only what an edit ADDS is read for this)" lowrisk granted
done
# a harmless edit beside a line of untouched UI text is, of course, still a grant
git -C "$REPO" checkout -q main; git -C "$REPO" reset -q --hard "$MAIN_CLEAN"
newb; insafter 51 'shown = 1'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the same edit on a main with no writer near it" lowrisk granted

# ── the medium finding: the lane ran no syntax check, so a SyntaxError in the panel merged unreviewed 4 of 5 times. The changed panel files are compiled at the head (compile only: nothing runs)
echo "── 2m. the changed panel file must COMPILE at the head ──"
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\ndef broken(:\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an added line that is not Python" normal panel-syntax
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nif shown:\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a block with no body" normal panel-syntax
newb; put "$PANEL" "$(cat "$REPO/$PANEL")"$'\nx = (1,\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "an unclosed parenthesis" normal panel-syntax
case "$(field WHY)" in *"$PANEL"*) ok "  …the reason names the file" ;; *) bad "  …the reason should name the file: '$(field WHY)'" ;; esac
case "$(field WHY)" in *"def broken"*|*"(1,"*) bad "  …the reason carries the offending text: '$(field WHY)'" ;; *) ok "  …and never the text of the line" ;; esac
newb; app "$PANEL" 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD";                                       expect "a panel that compiles" lowrisk granted
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_PYTHON=/no/such/python3;  expect "the interpreter cannot be run: unverified is not clean" normal panel-syntax
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_PYTHON=/usr/bin/false;    expect "the interpreter answers with something that is neither ok nor a syntax error" normal panel-syntax
decide "$B" DRV_BEAD="$GOOD" DRV_GITFN=show_fail_git;               expect "git cannot show the file at the head: an EMPTY file would compile, so a failed read must not read as one" normal panel-syntax
# the scratch file python reads the panel from: with nowhere to put it the file cannot be compiled, and a file that was not compiled is not a clean one. Through decide this branch is unreachable
# (the fast lane's scan uses the same scratch directory and fails first), so the function is asked directly
syn() { lr_env DRV_REPO="$REPO" "$@" "$B32" -c 'set -euo pipefail; source "$1"; source "$2"; gfn() { git -C "$DRV_REPO" "$@"; }; _gate_lr_syntax_check gfn main "$3"; echo "RC=$GATE_LR_SYNTAX_RC"' x "$FLLIB" "$LIB" "$PANEL" 2>&1 | tail -1; }
[ "$(syn)" = "RC=0" ] && ok "the syntax check on a panel that compiles, with a scratch directory: 0" || bad "the syntax check control case: '$(syn)'"
[ "$(syn GATE_FS_TMPDIR=/no/such/dir)" = "RC=2" ] && ok "no scratch directory to compile from: could not tell (2), never a pass" || bad "a missing scratch directory read as '$(syn GATE_FS_TMPDIR=/no/such/dir)'"
# a panel that already does not compile at the base, with a harmless change far away: the head does not compile either
git -C "$REPO" checkout -q main
awk 'NR==1{print "def broken(:"; next} {print}' "$REPO/$PANEL" > "$REPO/$PANEL.new" && mv "$REPO/$PANEL.new" "$REPO/$PANEL"; git -C "$REPO" add -A; git -C "$REPO" commit -q -m "main's panel does not compile"
newb; app "$PANEL" 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "the head of the change does not compile (the base was already broken)" normal panel-syntax
git -C "$REPO" checkout -q main; git -C "$REPO" reset -q --hard "$MAIN_CLEAN"
# the syntax check is the lane's own and runs only when a PANEL file is in the diff: a doc or a test of Python is not compiled here (a test that does not compile fails its own run)
newb; app "$PANEL" 5; put docs/runbooks/painel.md $'def not python (:\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a document that is not Python is not compiled" lowrisk granted

echo "── 2i. the changed tests run (the fast lane's runner) ──"
newb; app "$PANEL" 5; put tests/bad.selftest.sh "$TOK_BAD"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a selftest that exits 1" normal test-failed
newb; app "$PANEL" 5; put tests/test_x.js $'it("x", () => {})\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a test in a language the lane has no runner for" normal test-unrunnable
newb; app "$PANEL" 5; put tests/fixtures/rows.json $'{"a": 1}\n'; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD"; expect "a data fixture under tests/ is inert: nothing to run" lowrisk granted
newb; app "$PANEL" 5; put tests/ok.selftest.sh "$TOK_OK"; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD" GATE_FASTLANE_RUN_TESTS=0; expect "tests disabled by the fast lane's knob while a test changed: not run = not a pass" normal test-failed

echo "── 2j. the switch (.gc/gate-lowrisk.off, born ON) and the inputs ──"
newb; app "$PANEL" 5; fin; doneb; B=$BR
decide "$B" DRV_BEAD="$GOOD";                                          expect "no switch file: the lane is ON" lowrisk granted
: > "$OFF_FILE"
decide "$B" DRV_BEAD="$GOOD";                                          expect "the Mayor created .gc/gate-lowrisk.off" normal switch-off
rm -f "$OFF_FILE"
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_ENABLED=0;                   expect "killed by env (GATE_LOWRISK_ENABLED=0)" normal disabled
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_ENABLED=1;                   expect "GATE_LOWRISK_ENABLED=1 is the default" lowrisk granted
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_ENABLED=;                    expect "GATE_LOWRISK_ENABLED set but empty is NOT 1: off" normal disabled
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_OFF_FILE=;                   expect "no switch location at all (override empty, GC_CITY unset): a switch nobody can find is not one that is on" normal switch-unreadable
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_OFF_FILE= GC_CITY="$T/city"; expect "switch located through GC_CITY/.gc (absent file: on)" lowrisk granted
: > "$T/city/.gc/gate-lowrisk.off"
decide "$B" DRV_BEAD="$GOOD" GATE_LOWRISK_OFF_FILE= GC_CITY="$T/city"; expect "switch located through GC_CITY/.gc (present file: off)" normal switch-off
rm -f "$T/city/.gc/gate-lowrisk.off"
mkdir -p "$OFF_FILE"
decide "$B" DRV_BEAD="$GOOD";                                          expect "the switch path exists as a directory: it exists, so off" normal switch-off
rmdir "$OFF_FILE"
decide "$B" DRV_BEAD="$GOOD" DRV_LANE_IN=fast;                         expect "the DOC/TEST lane already decided (lane stays fast)" fast lane-decided
decide "$B" DRV_BEAD="$GOOD" DRV_LANE_IN=weird;                        expect "a lane that is neither normal nor fast is not this lane's to take" weird lane-decided
decide "$B" DRV_BEAD="";                                               expect "no bead id: no draw is possible" normal bad-inputs
decide "$B" DRV_BEAD="$GOOD" DRV_HEAD=;                                expect "no head" normal bad-inputs
decide "$B" DRV_BEAD="$GOOD" DRV_BASE=;                                expect "no base" normal bad-inputs
decide "$B" DRV_BEAD="$GOOD" GATE_E5_ACTIVE=1;                         expect "the run carries the E5 experiment's reviewer slot" normal e5-active

# the list of codes against the cases: every code the decision can leave was seen leaving it (the last three are the dispatcher's own, section 5)
MISSING_CASES=""
for c in $EXPECT_CODES; do
  case "$c" in decision-errored|lib-not-loaded|no-changed-files) continue ;; esac
  case " $SEEN_CODES " in *" $c "*) ;; *) MISSING_CASES="$MISSING_CASES $c" ;; esac
done
[ -z "$MISSING_CASES" ] && ok "every code of gate_lowrisk_codes has a case that leaves it" || bad "codes with no case:$MISSING_CASES"

# ── 3. the confirmation, the last look before the push ───────────────────────────────────────────────────────
echo "── 3. gate_lowrisk_confirm: the same diff, or nothing is pushed ──"
cat > "$T/confirm.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
FLLIB="$1"; LIB="$2"
_had="${GC_CITY+set}"; _old="${GC_CITY-}"
source "$FLLIB"
if [ -n "$_had" ]; then GC_CITY="$_old"; else unset GC_CITY; fi
source "$LIB"
gfn() { git -C "$DRV_REPO" "$@"; }
GATE_LANE=normal; GATE_LANE_REASON=""; GATE_LANE_REASON_CODE=""; GATE_LANE_FILES=""; GATE_LANE_COUNTS=""; GATE_LANE_DIGEST=""
dec=0; gate_lowrisk_decide gfn main "$DRV_HEAD" "${DRV_BEAD-ga-8i21njd}" whatsapp_automation "" || dec=$?
dlane="$GATE_LANE"
if [ "${DRV_FORCE_LANE:-}" != "" ]; then GATE_LANE="$DRV_FORCE_LANE"; fi
if [ -n "${DRV_MOVE:-}" ]; then "$DRV_MOVE" >/dev/null 2>&1; fi          # the world moves between the decision and the push
BASE_SHA=$(gfn rev-parse "${DRV_CBASE:-main}"); HEAD_SHA=$(gfn rev-parse "${DRV_CHEAD:-$DRV_HEAD}")
if [ "${DRV_EMPTY_HEAD:-0}" = "1" ]; then HEAD_SHA=""; fi
crc=0; gate_lowrisk_confirm gfn "$BASE_SHA" "$HEAD_SHA" || crc=$?
dg=no; [ -n "${GATE_LANE_DIGEST:-}" ] && dg=yes
printf 'DECRC=%s\nDLANE=%s\nCRC=%s\nLANE=%s\nCCODE=%s\nCWHY=%s\nDIGEST=%s\nREASON=%s\n' "$dec" "$dlane" "$crc" "$GATE_LANE" "${GATE_LANE_CONFIRM_CODE:-}" "$(printf '%s' "${GATE_LANE_CONFIRM_WHY:-}" | tr '\n' '|')" "$dg" "$(printf '%s' "${GATE_LANE_REASON:-}" | tr '\n' '|')"
EOF
mvs() { local f="$T/moves/$1.sh"; shift; { echo '#!/bin/bash'; echo 'set -e'; printf '%s\n' "$@"; } > "$f"; chmod +x "$f"; printf '%s' "$f"; }
cdec() { local b="$1"; shift; OUT=$(lr_env DRV_REPO="$REPO" DRV_HEAD="$b" "$@" "$B32" "$T/confirm.sh" "$FLLIB" "$LIB" 2>&1) || true; }
cexpect() { # <label> <want-rc> <want-lane> <want-code>
  local label="$1" wr="$2" wl="$3" wc="$4"
  if [ "$(field DLANE)" != "lowrisk" ]; then bad "$label: the decision before it was not a grant (lane='$(field DLANE)' out: $(printf '%s' "$OUT" | head -3 | tr '\n' ' '))"; return 1; fi
  if [ "$(field CRC)" = "$wr" ] && [ "$(field LANE)" = "$wl" ] && [ "$(field CCODE)" = "$wc" ]; then
    if [ "$wr" = "1" ] && { [ "$(field DIGEST)" != "no" ] || [ -n "$(field REASON)" ]; }; then bad "$label: a revocation must clear the fingerprint and the grant's reason"; return 1; fi
    ok "$label → rc=$wr lane=$wl ${wc:+code=$wc}"; return 0
  fi
  bad "$label: want rc=$wr lane=$wl code='$wc', got rc='$(field CRC)' lane='$(field LANE)' code='$(field CCODE)' why='$(field CWHY)'"
}
newb; app "$PANEL" 8; fin; doneb; B=$BR; MAIN0=$(git -C "$REPO" rev-parse main)
cdec "$B" DRV_BEAD="$GOOD"; cexpect "the same commit, the same main" 0 lowrisk ""
M=$(mvs addfile "git -C '$REPO' checkout -q '$B'" "mkdir -p '$REPO/src'" "printf 'y = 2\n' > '$REPO/src/new.py'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m more" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "the branch moved: a production file landed after the decision" 1 normal diff-changed
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs tweak "git -C '$REPO' checkout -q '$B'" "printf 'one_more = 1\n' >> '$REPO/$PANEL'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m tweak" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "the branch moved: one more harmless line (the bytes are not the bytes the lane checked)" 1 normal diff-changed
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs scanbad "git -C '$REPO' checkout -q '$B'" "printf 'cpf = 12345678901\n' >> '$REPO/$PANEL'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m cpf" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "the branch moved: a number the scan now rejects" 1 normal diff-changed
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs rebase "git -C '$REPO' checkout -q main" "printf 'unrelated\n' > '$REPO/unrelated.txt'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m main-moves" "git -C '$REPO' checkout -q '$B'" "git -C '$REPO' rebase -q main" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "main moved and the branch was rebased: the same change on a newer main" 0 lowrisk ""
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs switch "touch '$OFF_FILE'")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "the Mayor threw the switch after the grant" 1 normal switched-off
rm -f "$OFF_FILE"
newb; app "$PANEL" 8; fin; doneb; B=$BR
cdec "$B" DRV_BEAD="$GOOD" DRV_FORCE_LANE=normal;   cexpect "the lane is not lowrisk any more in this run" 1 normal cannot-confirm
cdec "$B" DRV_BEAD="$GOOD" DRV_EMPTY_HEAD=1;        cexpect "no commit to confirm" 1 normal cannot-confirm
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs histbad "git -C '$REPO' checkout -q '$B'" "printf 'z = 1\n' > '$REPO/src/z.py'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m addz" "git -C '$REPO' rm -q src/z.py" "git -C '$REPO' commit -q -m rmz" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "two commits landed that add and remove production code: the net diff is the same, the history is not" 1 normal diff-changed
# the SAME change on a newer main whose panel no longer compiles: the diff (so its fingerprint) is the same, the file that would land is not
MAIN_CLEAN3=$(git -C "$REPO" rev-parse main)
newb; app "$PANEL" 8; fin; doneb; B=$BR
M=$(mvs mainbreak "git -C '$REPO' checkout -q main" "awk 'NR==1{print \"def broken(:\"; next} {print}' '$REPO/$PANEL' > '$REPO/$PANEL.new'" "mv '$REPO/$PANEL.new' '$REPO/$PANEL'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m main-breaks-the-panel" "git -C '$REPO' checkout -q '$B'" "git -C '$REPO' rebase -q main" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "main moved and its panel does not compile any more: the same change would land in a file that does not compile" 1 normal no-longer-eligible
case "$(field CWHY)" in *"$PANEL"*compile*) ok "  …the revocation names the file and says it does not compile" ;; *) bad "  …the revocation should say the panel does not compile: '$(field CWHY)'" ;; esac
git -C "$REPO" checkout -q main; git -C "$REPO" reset -q --hard "$MAIN_CLEAN3"
# …and an edit that would now sit next to a writer main has just gained: asked again at the push, with the files as they are NOW
newb; insafter 80 'shown = 1'; fin; doneb; B=$BR
M=$(mvs mainwriter "git -C '$REPO' checkout -q main" "awk 'NR==60{print \"_bd_write(store, labels)\"; next} {print}' '$REPO/$PANEL' > '$REPO/$PANEL.new'" "mv '$REPO/$PANEL.new' '$REPO/$PANEL'" "git -C '$REPO' add -A" "git -C '$REPO' commit -q -m main-gains-a-writer" "git -C '$REPO' checkout -q '$B'" "git -C '$REPO' rebase -q main" "git -C '$REPO' checkout -q main")
cdec "$B" DRV_BEAD="$GOOD" DRV_MOVE="$M"; cexpect "main moved and gained a writer 20 lines from the edit: the change that would land is next to a writer" 1 normal no-longer-eligible
git -C "$REPO" checkout -q main; git -C "$REPO" reset -q --hard "$MAIN_CLEAN3"

# ── 4. the record: marker metadata and the jsonl event the report reads ──────────────────────────────────────
echo "── 4. gate_lowrisk_record ──"
cat > "$T/bin/bd" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${FAKE_BD_LOG:-/dev/null}"
[ "${FAKE_BD_FAIL:-0}" = "1" ] && exit 1
case "$*" in *" show "*) printf '[{"id":"m","metadata":{"gate.lr_code":"%s"}}]\n' "${FAKE_BD_CODE:-}" ;; esac
exit 0
EOF
chmod +x "$T/bin/bd"
# (the `eval` below runs ONLY the fixed GATE_LR_*=value literals written in this file, never an outside value: a test harness, not a data path)
rec() { # <qg_log> <setup-lines> <would> [ENV=VAL...] — the REAL gate_lowrisk_record, a stub bd first on PATH
  local qg="$1" setup="$2" would="$3"; shift 3
  : > "$T/rec-bd.log"
  env PATH="$T/bin:$PATH" FAKE_BD_LOG="$T/rec-bd.log" "$@" "$B32" -c 'set -euo pipefail; source "$1"; source "$2"; eval "$3"; gate_lowrisk_record /city mk-1 ga-x feat/x whatsapp_automation "$4" "$5"' x "$FLLIB" "$LIB" "$setup" "$would" "$qg" >/dev/null 2>&1 || true
}
Q1="$T/rec1.jsonl"; : > "$Q1"; rec "$Q1" 'GATE_LR_CODE=granted; GATE_LR_WHY="eligible"; GATE_LR_LINES=12; GATE_LR_DRAW=3' 2 FAKE_BD_CODE=granted
[ "$(wc -l < "$Q1" | tr -d ' ')" = "1" ] && ok "granted: exactly ONE event for one decision (the report counts events)" || bad "granted: want one jsonl line, got: $(cat "$Q1")"
[ "$(tail -1 "$Q1" | jq -r '[.event,.decision,.code,.bead,.rig,.marker,.branch,.lines,.draw,.would_have_reviewers]|map(tostring)|join("|")' 2>/dev/null)" = "gate_lowrisk|granted|granted|ga-x|whatsapp_automation|mk-1|feat/x|12|3|2" ] \
  && ok "  …event, decision, code, bead, rig, marker, branch, lines, draw and the reviewers a normal run would have spent" || bad "  …event fields: $(cat "$Q1")"
case "$(cat "$T/rec-bd.log")" in *"--set-metadata gate.lr_code=granted"*) ok "  …the marker carries gate.lr_code=granted" ;; *) bad "  …marker lacks gate.lr_code: $(cat "$T/rec-bd.log")" ;; esac
Q2="$T/rec2.jsonl"; : > "$Q2"; rec "$Q2" 'GATE_LR_CODE=sampled; GATE_LR_WHY="eligible, drawn"; GATE_LR_LINES=12; GATE_LR_DRAW=0' 2 FAKE_BD_CODE=sampled
[ "$(tail -1 "$Q2" | jq -r '[.decision,.code,.draw]|map(tostring)|join("|")' 2>/dev/null)" = "sampled|sampled|0" ] && ok "sampled: decision=sampled, draw 0 (the sample the report judges)" || bad "sampled event: $(cat "$Q2")"
Q3="$T/rec3.jsonl"; : > "$Q3"; rec "$Q3" 'GATE_LR_CODE=over-limit; GATE_LR_WHY="60 lines"; GATE_LR_LINES=60; GATE_LR_DRAW=' 2 FAKE_BD_CODE=over-limit
[ "$(tail -1 "$Q3" | jq -r '[.decision,.code,(.draw|tostring)]|join("|")' 2>/dev/null)" = "refused|over-limit|null" ] && ok "refused: decision=refused, code kept, an absent draw is null (not 0)" || bad "refused event: $(cat "$Q3")"
Q4="$T/rec4.jsonl"; : > "$Q4"; rec "$Q4" 'GATE_LR_CODE=granted; GATE_LR_LINES=5; GATE_LR_DRAW=1' "" FAKE_BD_CODE=granted
[ "$(tail -1 "$Q4" | jq -r '(.would_have_reviewers|tostring)' 2>/dev/null)" = "null" ] && ok "an unknown reviewer count is null (unknown), never a measured 0" || bad "would_have_reviewers should be null: $(cat "$Q4")"
Q5="$T/rec5.jsonl"; : > "$Q5"; rec "$Q5" 'GATE_LR_CODE=granted; GATE_LR_LINES=5; GATE_LR_DRAW=1' 2 FAKE_BD_FAIL=1
[ "$(wc -l < "$Q5" | tr -d ' ')" = "1" ] && ok "bd failing: the jsonl event is still written (observability only: a failed write never changes the lane)" || bad "bd failing lost the event: $(cat "$Q5")"
Q6="$T/rec6.jsonl"; : > "$Q6"; rec "$Q6" 'GATE_LR_CODE=granted; GATE_LR_LINES=5; GATE_LR_DRAW=1' 2 DRY_RUN=1
[ "$(tail -1 "$Q6" | jq -r '.dry_run' 2>/dev/null)" = "1" ] && ok "a DRY_RUN=1 sweep says so on the event (the report leaves it out)" || bad "dry_run not carried: $(cat "$Q6")"
rec "" 'GATE_LR_CODE=granted; GATE_LR_LINES=5; GATE_LR_DRAW=1' 2 FAKE_BD_CODE=granted
case "$(cat "$T/rec-bd.log")" in *"--set-metadata gate.lr_code=granted"*) ok "no log path: the recorder does not die, and the marker is still written" ;; *) bad "no log path killed the recorder before the marker write: $(cat "$T/rec-bd.log")" ;; esac

# ── 5. the dispatcher's own blocks ───────────────────────────────────────────────────────────────────────────
echo "── 5a. lib load: never fatal (the lane only ever GRANTS) ──"
LRL=$(extract_block "$DISPATCHER" lowrisk-lib-load)
if [ -z "$LRL" ]; then bad "the dispatcher has no 'lowrisk-lib-load' block"; else
  ok "the dispatcher has a lowrisk-lib-load block"
  mkdir -p "$T/lrl-ok" "$T/lrl-none" "$T/lrl-syntax"
  cp "$LIB" "$T/lrl-ok/gate-lane-lowrisk.lib.sh"
  printf 'gate_lowrisk_decide() { if then\n' > "$T/lrl-syntax/gate-lane-lowrisk.lib.sh"
  for d in ok none syntax; do
    { printf 'set -euo pipefail\n'; printf '%s\n' "$LRL"; printf 'if declare -F gate_lowrisk_decide >/dev/null 2>&1; then echo LOADED; else echo NOT-LOADED; fi\necho ALIVE\n'; } > "$T/lrl-$d/dispatcher-like.sh"
    R=$("$B32" "$T/lrl-$d/dispatcher-like.sh" 2>&1 | tr '\n' ' ') || R="DIED"
    case "$d" in
      ok)     [ "$R" = "LOADED ALIVE " ] && ok "lib present: loaded, the sweep goes on" || bad "lib present: '$R'" ;;
      none)   [ "$R" = "NOT-LOADED ALIVE " ] && ok "lib missing: not loaded, the sweep goes on (normal gate)" || bad "lib missing: '$R'" ;;
      syntax) [ "$R" = "NOT-LOADED ALIVE " ] && ok "lib with a syntax error: not loaded, the sweep goes on (bash -n first)" || bad "lib with a syntax error: '$R'" ;;
    esac
  done
fi

echo "── 5b. the decision block ──"
LRD=$(extract_block "$DISPATCHER" lowrisk-decide)
lr_dec() { # <name> <stub-setup> <want> [ENV=VAL ...]
  local name="$1" stub="$2" want="$3" out; shift 3
  { cat <<'HDR'
set -euo pipefail
git_rig() { :; }
log() { :; }
warn() { :; }
DEFAULT_BRANCH=main; BRANCH_SHA=abc123; POLICY_FILES=""; TIER="CODE"; REQUIRED_REVIEWERS=2; RIG=whatsapp_automation
GC_CITY=/city; BEAD_ID=ga-x
CHANGED_FILES="daemons/painel_visibilidade.py"
GATE_LANE="normal"; GATE_LANE_REASON="fast-reason"; GATE_LANE_REASON_CODE="not-fast"; GATE_LANE_FILES="f"; GATE_LANE_COUNTS="c"; GATE_LANE_DIGEST=""
GATE_LR_CODE="stale"; GATE_LR_WHY="stale"; GATE_LR_LINES="999"; GATE_LR_DRAW="9"
HDR
    printf '%s\n' "$stub"
    printf '%s\n' "$LRD"
    printf 'echo "RESULT lane=$GATE_LANE tier=$TIER rev=$REQUIRED_REVIEWERS lrcode=${GATE_LR_CODE:-} reason=$GATE_LANE_REASON rcode=$GATE_LANE_REASON_CODE"\n'
  } > "$T/lrdec.sh"
  : > "$T/lrdec.log"
  out=$(env LR_LOG="$T/lrdec.log" "$@" "$B32" "$T/lrdec.sh" 2>&1 | tail -1) || out="DIED"
  if [ "$out" = "RESULT $want" ]; then ok "decide block: $name"; else bad "decide block: $name → '$out', want 'RESULT $want'"; fi
}
if [ -z "$LRD" ]; then bad "the dispatcher has no 'lowrisk-decide' block"; else
  ok "the dispatcher has a lowrisk-decide block"
  GRANT='gate_lowrisk_decide() { GATE_LANE=lowrisk; GATE_LANE_REASON=granted-stub; GATE_LANE_REASON_CODE=lowrisk; GATE_LR_CODE=granted; GATE_LR_LINES=5; return 0; }'
  KEEP="lane=normal tier=CODE rev=2"
  lr_dec "the lib grants → lane lowrisk, tier LOW-RISK, ZERO reviewers" "$GRANT" "lane=lowrisk tier=LOW-RISK rev=0 lrcode=granted reason=granted-stub rcode=lowrisk"
  lr_dec "the lib refuses (rc=1, over-limit) → the normal gate untouched: tier, reviewers, the fast lane's reason" \
    'gate_lowrisk_decide() { GATE_LR_CODE=over-limit; GATE_LR_WHY=w; GATE_LR_LINES=60; return 1; }' "$KEEP lrcode=over-limit reason=fast-reason rcode=not-fast"
  lr_dec "the lib samples the change (rc=1, sampled) → the normal gate, reviewers kept" \
    'gate_lowrisk_decide() { GATE_LR_CODE=sampled; GATE_LR_WHY=w; GATE_LR_DRAW=0; return 1; }' "$KEEP lrcode=sampled reason=fast-reason rcode=not-fast"
  lr_dec "the lib returns a lane that is not lowrisk → normal, decision-errored" \
    'gate_lowrisk_decide() { GATE_LANE=banana; GATE_LANE_REASON=junk; GATE_LR_CODE=granted; return 0; }' "$KEEP lrcode=decision-errored reason=fast-reason rcode=not-fast"
  lr_dec "the lib ERRORS after setting the grant (rc=7) → normal, nothing it wrote survives" \
    'gate_lowrisk_decide() { GATE_LANE=lowrisk; GATE_LANE_REASON=junk; GATE_LANE_REASON_CODE=lowrisk; GATE_LR_CODE=granted; return 7; }' "$KEEP lrcode=decision-errored reason=fast-reason rcode=not-fast"
  lr_dec "rc=0 but the lib says it refused (lane lowrisk with code over-limit) → contradictory: normal, decision-errored" \
    'gate_lowrisk_decide() { GATE_LANE=lowrisk; GATE_LANE_REASON=junk; GATE_LR_CODE=over-limit; return 0; }' "$KEEP lrcode=decision-errored reason=fast-reason rcode=not-fast"
  lr_dec "rc=1 with no code at all → decision-errored (a refusal nobody can name is not recorded as one)" \
    'gate_lowrisk_decide() { GATE_LR_CODE=""; return 1; }' "$KEEP lrcode=decision-errored reason=fast-reason rcode=not-fast"
  lr_dec "rc=1 with the code granted → decision-errored" \
    'gate_lowrisk_decide() { GATE_LR_CODE=granted; return 1; }' "$KEEP lrcode=decision-errored reason=fast-reason rcode=not-fast"
  lr_dec "the lib is not loaded → normal, lib-not-loaded" ':' "$KEEP lrcode=lib-not-loaded reason=fast-reason rcode=not-fast"
  lr_dec "the dispatcher's own file list is EMPTY (git error) though the lib would grant → normal, no-changed-files" \
    "CHANGED_FILES=\"\"; $GRANT" "$KEEP lrcode=no-changed-files reason=fast-reason rcode=not-fast"
  lr_dec "the fast lane already took the run → left exactly as it was, the lib is never asked, no refusal recorded" \
    "GATE_LANE=fast; TIER=FAST-LANE; REQUIRED_REVIEWERS=0; gate_lowrisk_decide() { echo LIB-WAS-CALLED >> \"\$LR_LOG\"; GATE_LANE=lowrisk; GATE_LR_CODE=granted; return 0; }" \
    "lane=fast tier=FAST-LANE rev=0 lrcode= reason=fast-reason rcode=not-fast"
  case "$(cat "$T/lrdec.log" 2>/dev/null)" in *LIB-WAS-CALLED*) bad "a run the fast lane took must not call the lane's lib" ;; *) ok "  …and the lib was not called" ;; esac
  ARGS='gate_lowrisk_decide() { printf "ARGS %s|%s|%s|%s|%s|%s\n" "$1" "$2" "$3" "$4" "$5" "$6" >> "$LR_LOG"; GATE_LR_CODE=over-limit; return 1; }'
  lr_dec "args case" "POLICY_FILES=quality-gate-x.sh; $ARGS" "$KEEP lrcode=over-limit reason=fast-reason rcode=not-fast"
  case "$(cat "$T/lrdec.log" 2>/dev/null)" in *'ARGS git_rig|origin/main|abc123|ga-x|whatsapp_automation|quality-gate-x.sh'*) ok "  …the lib gets (git_rig, origin/<default>, the claimed SHA, the bead id, the rig, the policy files)" ;; *) bad "  …the lib was handed something else: $(cat "$T/lrdec.log")" ;; esac
fi

echo "── 5c. the record block ──"
LRR=$(extract_block "$DISPATCHER" lowrisk-record)
if [ -z "$LRR" ]; then bad "the dispatcher has no 'lowrisk-record' block"; else
  ok "the dispatcher has a lowrisk-record block"
  lr_rec() { # <stub> <code> <qg_log>
    { cat <<'HDR'
set -euo pipefail
log() { echo "LOG: $*"; }
GC_CITY=/city; MARKER_ID=mk-9; BEAD_ID=ga-x; BRANCH=feat/x; RIG=whatsapp_automation; DRY_RUN=0; GATE_LANE_WOULD_REVIEWERS=2
HDR
      printf 'QG_LOG=%q; GATE_LR_CODE=%q; GATE_LR_WHY=why; GATE_LR_LINES=7; GATE_LR_DRAW=2\n' "$3" "$2"
      printf '%s\n' "$1"
      printf '%s\n' "$LRR"
    } > "$T/lrrec.sh"
    "$B32" "$T/lrrec.sh" 2>&1 || true
  }
  O=$(lr_rec 'gate_lowrisk_record() { echo "RECORD-CALLED $*"; }' granted /q.jsonl)
  case "$O" in *"RECORD-CALLED /city mk-9 ga-x feat/x whatsapp_automation 2 /q.jsonl"*) ok "a decision: the lib's recorder gets (city, marker, bead, branch, rig, would-have reviewers, log)" ;; *) bad "recorder args: $O" ;; esac
  case "$O" in *"LOG: Low-risk lane"*granted*) ok "  …and the sweep log says Low-risk lane + the code" ;; *) bad "  …the log line is missing: $O" ;; esac
  O=$(lr_rec 'gate_lowrisk_record() { echo "RECORD-CALLED"; }' "" /q.jsonl)
  case "$O" in *RECORD-CALLED*) bad "no lane decision (code empty) must not record: $O" ;; *) ok "no decision at all (the fast lane took the run): nothing recorded" ;; esac
  FB="$T/fallback.jsonl"; : > "$FB"
  lr_rec ':' lib-not-loaded "$FB" >/dev/null
  [ "$(tail -1 "$FB" | jq -r '[.event,.decision,.code,.bead,.rig,.marker,.branch]|join("|")' 2>/dev/null)" = "gate_lowrisk|refused|lib-not-loaded|ga-x|whatsapp_automation|mk-9|feat/x" ] \
    && ok "the lib is not loaded: the dispatcher still writes the event (a period with a broken lib must be visible in the report)" || bad "fallback event: $(cat "$FB")"
fi

echo "── 5d. the push-time confirmation block ──"
LRC=$(extract_block "$DISPATCHER" lowrisk-push-confirm)
lr_cf() { # <lane> <stub> → "RESULT ..." line
  { cat <<'HDR'
set -euo pipefail
err() { echo "ERR: $*"; }
git_rig() { :; }
CUR_MAIN=mainsha; CUR_BRANCH=branchsha; MERGE_ATTEMPT=0; MERGE_RESULT=""
GATE_LANE_CONFIRM_CODE=""; GATE_LANE_CONFIRM_WHY=""
f() {
HDR
    printf 'GATE_LANE=%s\n' "$1"
    printf '%s\n' "$2"
    printf '%s\n' "$LRC"
    printf 'echo "REACHED-PUSH"\n}\nr=0; f || r=$?\necho "RESULT rc=$r lane=$GATE_LANE merge=$MERGE_RESULT"\n'
  } > "$T/lrcf.sh"
  "$B32" "$T/lrcf.sh" 2>&1 | tr '\n' ' ' || true
}
if [ -z "$LRC" ]; then bad "the dispatcher has no 'lowrisk-push-confirm' block"; else
  ok "the dispatcher has a lowrisk-push-confirm block"
  O=$(lr_cf lowrisk 'gate_lowrisk_confirm() { return 0; }')
  case "$O" in *"REACHED-PUSH"*"RESULT rc=0 lane=lowrisk merge= "*) ok "confirmed: the push is reached, the lane stays lowrisk" ;; *) bad "confirmed: $O" ;; esac
  O=$(lr_cf lowrisk 'gate_lowrisk_confirm() { GATE_LANE=normal; GATE_LANE_CONFIRM_CODE=diff-changed; GATE_LANE_CONFIRM_WHY="the diff moved"; return 1; }')
  case "$O" in *REACHED-PUSH*) bad "revoked but the push was reached: $O" ;; *"RESULT rc=1 lane=normal merge=failed_lane_revoked "*) ok "revoked: NOT pushed, lane normal, MERGE_RESULT=failed_lane_revoked (the fast lane's own re-queue path: never a FAIL)" ;; *) bad "revoked: $O" ;; esac
  case "$O" in *"the diff moved [diff-changed]"*) ok "  …the log line carries the reason and the code, as the fast lane's does" ;; *) bad "  …the revocation log lacks reason/code: $O" ;; esac
  O=$(lr_cf lowrisk ':')
  case "$O" in *REACHED-PUSH*) bad "confirm function missing but the push was reached: $O" ;; *"RESULT rc=1 lane=normal merge=failed_lane_revoked "*) ok "the confirm function is missing: that is a revocation, not a yes" ;; *) bad "missing confirm: $O" ;; esac
  O=$(lr_cf lowrisk 'gate_lowrisk_confirm() { return 3; }')
  case "$O" in *REACHED-PUSH*) bad "confirm errored (rc 3) but the push was reached: $O" ;; *"merge=failed_lane_revoked "*) ok "the confirm function errors (rc=3): revoked" ;; *) bad "errored confirm: $O" ;; esac
  O=$(lr_cf lowrisk 'GATE_LANE_CONFIRM_CODE=stale; GATE_LANE_CONFIRM_WHY=stale; gate_lowrisk_confirm() { echo "SEEN code=[$GATE_LANE_CONFIRM_CODE] why=[$GATE_LANE_CONFIRM_WHY]"; return 0; }')
  case "$O" in *"SEEN code=[] why=[]"*"REACHED-PUSH"*) ok "a previous round's cause is cleared BEFORE the question is asked (a missing or erroring confirm must not be explained by it)" ;; *) bad "stale cause not cleared: $O" ;; esac
  for other in normal fast; do
    O=$(lr_cf "$other" 'gate_lowrisk_confirm() { echo CONFIRM-WAS-CALLED; return 1; }')
    case "$O" in *CONFIRM-WAS-CALLED*) bad "lane=$other must not be asked the low-risk question: $O" ;; *"REACHED-PUSH"*"lane=$other merge= "*) ok "lane=$other: this block does nothing (the push is reached, nothing asked)" ;; *) bad "lane=$other: $O" ;; esac
  done
fi

echo "── 5e. bypass, final event, placement ──"
BYP=$(extract_block "$DISPATCHER" fastlane-bypass)
if [ -z "$BYP" ]; then bad "the fastlane-bypass block is gone"; else
  { cat <<'HDR'
set -euo pipefail
log() { echo "LOG: $*"; }
bd() { :; }
gate_finalize_run() { echo FINALIZE-CALLED; }
cleanup_reviewer_sessions() { :; }
GATE_LOCK_ENABLED=0; GATE_RUN_ID=unknown; MARKER_ID=m; BRANCH=feat/x; GATE_LANE_REASON="the reason"; GATE_REMERGE=0; GC_CITY=/city
HDR
    printf 'GATE_LANE=%s\n' "\${LANE:-normal}"
    printf '%s\n' "$BYP"
    printf 'echo "NOT-BYPASSED"\n'
  } > "$T/byp.sh"
  O=$(env LANE=lowrisk "$B32" "$T/byp.sh" 2>&1 | tr '\n' ' ') || true
  case "$O" in *"FINALIZE-CALLED"*) ok "lane=lowrisk takes the bypass: no reviewer is spawned, gate_finalize_run runs" ;; *) bad "lane=lowrisk did not bypass: $O" ;; esac
  case "$O" in *"LOG: Low-risk lane"*) ok "  …and the log says Low-risk lane (not 'Fast lane')" ;; *) bad "  …the bypass log should say Low-risk lane: $O" ;; esac
  case "$O" in *NOT-BYPASSED*) bad "  …the run went on to the reviewer steps: $O" ;; *) ok "  …and it never reaches the reviewer steps" ;; esac
  O=$(env LANE=fast "$B32" "$T/byp.sh" 2>&1 | tr '\n' ' ') || true
  case "$O" in *"LOG: Fast lane"*"FINALIZE-CALLED"*) ok "lane=fast still says Fast lane" ;; *) bad "lane=fast changed: $O" ;; esac
  O=$(env LANE=normal "$B32" "$T/byp.sh" 2>&1 | tr '\n' ' ') || true
  case "$O" in *"NOT-BYPASSED"*) ok "lane=normal is not bypassed" ;; *) bad "lane=normal bypassed: $O" ;; esac
fi
FEV=$(extract_block "$DISPATCHER" dispatcher-complete-event)
if [ -z "$FEV" ]; then bad "the dispatcher-complete-event block is gone"; else
  for lane in lowrisk fast normal; do
    { cat <<'HDR'
set -euo pipefail
gate_render_reasons() { :; }
BRANCH=feat/x; BEAD_ID=ga-x; RIG=whatsapp_automation; TIER=T; GATE_RUN_ID=r1; MARKER_ID=m1; ELAPSED_S=3; REQUIRED_REVIEWERS=0; DRY_RUN=0; GATE_REMERGE=0; GATE_ROOT_CLASS_JSON=null
OVERALL_VERDICT=PASS
HDR
      printf 'QG_LOG=%q; GATE_LANE=%s\n' "$T/final-$lane.jsonl" "$lane"
      printf '%s\n' "$FEV"
    } > "$T/fev.sh"
    : > "$T/final-$lane.jsonl"; "$B32" "$T/fev.sh" >/dev/null 2>&1 || true
    R=$(tail -1 "$T/final-$lane.jsonl" | jq -r '[.lane,.result,.reason]|join("|")' 2>/dev/null)
    case "$lane" in
      lowrisk) [ "$R" = "lowrisk|PASS|lowrisk_mechanical_checks_no_llm_review" ] && ok "final event, lane=lowrisk: says what happened (no reviewer), not a quorum of nobody" || bad "final event lowrisk: '$R'" ;;
      fast)    [ "$R" = "fast|PASS|fast_lane_mechanical_checks_no_llm_review" ] && ok "final event, lane=fast: unchanged" || bad "final event fast: '$R'" ;;
      normal)  [ "$R" = "normal|PASS|quorum_0_of_0_independent_sessions" ] && ok "final event, lane=normal: unchanged" || bad "final event normal: '$R'" ;;
    esac
  done
fi
# the revocation handler is the fast lane's, and the low-risk lane's revocation arrives at it with the same result code: EVERYTHING it writes on the bead has to say WHICH lane was
# granted and then revoked (the Mayor reads the marker's comment, the gate-run's comment and its close reason; gate attempt 1 found three of the four still saying "Fast lane ... ga-atsahv"
# for a low-risk revocation), and a fast-lane revocation has to read exactly as before, word for word
REV=$(extract_block "$DISPATCHER" fastlane-lane-revoked)
rev_run() { # <name-or-empty> [skipped 0|1] → what the handler recorded and wrote, in order, with every bd / status / warn call echoed
  { cat <<'HDR'
set -uo pipefail
warn() { echo "WARN: $*"; }
bd() { echo "BD: $*"; }
set_gate_status() { echo "STATUS: $*"; }
gate_fastlane_record() { echo "RECORDED lane=$GATE_LANE code=$GATE_LANE_REASON_CODE reason=$GATE_LANE_REASON"; }
gate_requeue_respecting_external() { return 0; }
GC_CITY=/city; MARKER_ID=mk-1; BEAD_ID=ga-x; BRANCH=feat/x; RIG=whatsapp_automation; QG_LOG=/dev/null; BEAD_CITY=/city; GATE_RUN_ID=run-1
MERGE_RESULT=failed_lane_revoked; GATE_LANE=lowrisk; GATE_LANE_CONFIRM_CODE=diff-changed; GATE_LANE_CONFIRM_WHY="the diff moved"
HDR
    printf 'gate_requeue_narrate() { _RQ_SKIPPED=%s; _RQ_WHY="the cap"; }\n' "${2:-0}"
    printf 'f() {\n'
    if [ -n "$1" ]; then printf 'GATE_LANE_REVOKED_NAME=%s\n' "$1"; fi
    printf '%s\n' "$REV"
    printf '  echo "FELL-THROUGH"\n}\nf\n'
  } > "$T/rev.sh"
  "$B32" "$T/rev.sh" 2>&1 | tr '\n' ' '
}
if [ -z "$REV" ]; then bad "the fastlane-lane-revoked block is gone"; else
  O=$(rev_run low-risk)
  case "$O" in *"RECORDED lane=normal code=revoked-at-push reason=low-risk lane granted, then revoked at the push (diff-changed): the diff moved"*) ok "a low-risk revocation is recorded as one: lane normal, code revoked-at-push, reason names the low-risk lane" ;; *) bad "low-risk revocation record: $O" ;; esac
  case "$O" in *FELL-THROUGH*) bad "the handler fell through instead of returning" ;; *) ok "  …and the handler returns (a re-queue, never a FAIL)" ;; esac
  case "$O" in *"BD: -C /city comment mk-1 Low-risk lane revoked at the push (ga-8i21njd): the diff moved — NOT a code FAIL, and nothing was pushed. Marker re-queued for the normal gate"*) ok "  …the MARKER's comment names the low-risk lane and its bead" ;; *) bad "  …marker comment: $O" ;; esac
  case "$O" in *"BD: -C /city comment run-1 Gate run ended without a verdict (low-risk lane revoked at the push, ga-8i21njd): marker mk-1 re-queued for the normal gate. NOT a FAIL."*) ok "  …the GATE-RUN's comment names it" ;; *) bad "  …gate-run comment: $O" ;; esac
  case "$O" in *"BD: -C /city close run-1 -r gate-run superseded (terminal) — low-risk lane revoked at the push (ga-8i21njd), marker mk-1 re-queued for the normal gate. Closed by dispatcher."*) ok "  …the gate-run's CLOSE REASON names it" ;; *) bad "  …close reason: $O" ;; esac
  case "$O" in *"WARN: ga-8i21njd: low-risk lane granted, then revoked at the push"*) ok "  …and so does the dispatcher's own warning" ;; *) bad "  …warning: $O" ;; esac
  case "$O" in *"Fast lane"*|*"fast lane"*|*ga-atsahv*) bad "  …something the handler wrote for a LOW-RISK revocation still says fast lane / ga-atsahv: $O" ;; *) ok "  …and nothing it wrote says fast lane or ga-atsahv" ;; esac
  O=$(rev_run low-risk 1)
  case "$O" in *"BD: -C /city comment mk-1 Low-risk lane revoked at the push (ga-8i21njd): the diff moved — NOT a code FAIL, and nothing was pushed. The marker was NOT re-queued: the cap."*) ok "  …and the variant for a marker that could NOT be re-queued says it too" ;; *) bad "  …not-re-queued comment: $O" ;; esac
  O=$(rev_run "")
  case "$O" in *"RECORDED lane=normal code=revoked-at-push reason=fast lane granted, then revoked at the push (diff-changed): the diff moved"*) ok "a fast-lane revocation reads exactly as before (the name is unset)" ;; *) bad "fast revocation record changed: $O" ;; esac
  case "$O" in *"BD: -C /city comment mk-1 Fast lane revoked at the push (ga-atsahv): the diff moved — NOT a code FAIL, and nothing was pushed. Marker re-queued for the normal gate (the lane is decided afresh on the branch as it is now)."*) ok "  …its marker comment is word for word what it was" ;; *) bad "  …fast marker comment changed: $O" ;; esac
  case "$O" in *"BD: -C /city comment run-1 Gate run ended without a verdict (fast lane revoked at the push, ga-atsahv): marker mk-1 re-queued for the normal gate. NOT a FAIL."*) ok "  …its gate-run comment too" ;; *) bad "  …fast gate-run comment changed: $O" ;; esac
  case "$O" in *"BD: -C /city close run-1 -r gate-run superseded (terminal) — fast lane revoked at the push (ga-atsahv), marker mk-1 re-queued for the normal gate. Closed by dispatcher."*) ok "  …its close reason too" ;; *) bad "  …fast close reason changed: $O" ;; esac
  case "$O" in *"WARN: ga-atsahv: fast lane granted, then revoked at the push"*) ok "  …and its warning" ;; *) bad "  …fast warning changed: $O" ;; esac
  O=$(rev_run "" 1)
  case "$O" in *"BD: -C /city comment mk-1 Fast lane revoked at the push (ga-atsahv): the diff moved — NOT a code FAIL, and nothing was pushed. The marker was NOT re-queued: the cap."*) ok "  …and the variant for a marker that could not be re-queued" ;; *) bad "  …fast not-re-queued comment changed: $O" ;; esac
fi
lnum() { grep -n "$1" "$DISPATCHER" | head -1 | cut -d: -f1; }   # the line number of the first match, or nothing
L_FLLOAD=$(lnum 'SELFTEST-EXTRACT fastlane-lib-load: END'); L_LRLOAD=$(lnum 'SELFTEST-EXTRACT lowrisk-lib-load: BEGIN')
L_FLD_E=$(lnum 'SELFTEST-EXTRACT fastlane-decide: END'); L_LRD_B=$(lnum 'SELFTEST-EXTRACT lowrisk-decide: BEGIN'); L_LRD_E=$(lnum 'SELFTEST-EXTRACT lowrisk-decide: END')
L_TRD_B=$(lnum 'SELFTEST-EXTRACT taskrapida-decide: BEGIN')
L_FLR_E=$(lnum 'SELFTEST-EXTRACT fastlane-record: END'); L_LRR_B=$(lnum 'SELFTEST-EXTRACT lowrisk-record: BEGIN'); L_S6=$(lnum '^# ── Step 6: Create gate-run tracking bead')
L_RMC_E=$(lnum 'SELFTEST-EXTRACT remerge-push-confirm: END'); L_LRC_B=$(lnum 'SELFTEST-EXTRACT lowrisk-push-confirm: BEGIN'); L_LRC_E=$(lnum 'SELFTEST-EXTRACT lowrisk-push-confirm: END'); L_FLC_B=$(lnum 'SELFTEST-EXTRACT fastlane-push-confirm: BEGIN')
{ [ -n "$L_FLLOAD" ] && [ -n "$L_LRLOAD" ] && [ "$L_FLLOAD" -lt "$L_LRLOAD" ]; } && ok "the lane's lib loads after the fast lane's (it needs its scanner, runner and digest)" || bad "lib load order: fast=$L_FLLOAD lowrisk=$L_LRLOAD"
{ [ -n "$L_FLD_E" ] && [ -n "$L_LRD_B" ] && [ -n "$L_LRD_E" ] && [ -n "$L_TRD_B" ] && [ "$L_FLD_E" -lt "$L_LRD_B" ] && [ "$L_LRD_E" -lt "$L_TRD_B" ]; } \
  && ok "the decision (lines $L_LRD_B-$L_LRD_E) comes after the fast lane's and BEFORE the task-rapida one (a grant leaves that lane nothing to decide; a refusal leaves it as today)" || bad "decision placement: fast-end=$L_FLD_E lowrisk=$L_LRD_B-$L_LRD_E task-rapida=$L_TRD_B"
{ [ -n "$L_FLR_E" ] && [ -n "$L_LRR_B" ] && [ -n "$L_S6" ] && [ "$L_FLR_E" -lt "$L_LRR_B" ] && [ "$L_LRR_B" -lt "$L_S6" ]; } && ok "the record (line $L_LRR_B) is after the lane record and before Step 6" || bad "record placement: lane-record-end=$L_FLR_E lowrisk=$L_LRR_B step6=$L_S6"
{ [ -n "$L_RMC_E" ] && [ -n "$L_LRC_B" ] && [ -n "$L_LRC_E" ] && [ -n "$L_FLC_B" ] && [ "$L_RMC_E" -lt "$L_LRC_B" ] && [ "$L_LRC_E" -lt "$L_FLC_B" ]; } \
  && ok "the push confirmation (lines $L_LRC_B-$L_LRC_E) sits AHEAD of the fast lane's, which stays the last thing before the push" || bad "push-confirm placement: remerge-end=$L_RMC_E lowrisk=$L_LRC_B-$L_LRC_E fast=$L_FLC_B"
# the fast lane's confirmation must still be followed by nothing executable until the push (gate-fastlane.selftest.sh pins it too)
L_FLC_E=$(lnum 'SELFTEST-EXTRACT fastlane-push-confirm: END'); L_PUSH=$(lnum '^      # FF push$')
if [ -n "$L_FLC_E" ] && [ -n "$L_PUSH" ] && [ "$L_FLC_E" -lt "$L_PUSH" ]; then
  EXEC_BETWEEN=$(sed -n "$((L_FLC_E+1)),$((L_PUSH-1))p" "$DISPATCHER" | grep -v -E '^[[:space:]]*(#|$)' || true)
  [ -z "$EXEC_BETWEEN" ] && ok "nothing executable between the fast lane's confirmation and the push" || bad "something executable crept in before the push: $EXEC_BETWEEN"
else bad "could not find the push marker: fast-confirm-end=$L_FLC_E push=$L_PUSH"; fi

# ── 6. what the lane SAYS about the panel (gate attempt 1, root-class:comment-lies) ─────────────────────────────────────────────────────────────────────
# The panel file is not a file that only reads and renders: it has its own write routes. The lib's header, the path-class comment and the runbook all said it was; the claim made the next reader
# stop looking for the hole. These pin the correction, not the prose: the false claim is gone, and the text names what the file DOES have (its own writers) and what the lane does about them.
echo "── 6. the lane does not call the panel read-only ──"
RUNBOOK="$SELF_DIR/../../../docs/runbooks/gate-lane-lowrisk.md"
for f in "$LIB" "$RUNBOOK"; do
  if [ ! -r "$f" ]; then bad "cannot read $(basename "$f") to check what it claims"; continue; fi
  if grep -n -i -E 'only reads and renders|only READS and RENDERS|reads and renders|lê e desenha|só leem|só lê' "$f" >/dev/null 2>&1; then
    bad "$(basename "$f") still claims the panel only reads and renders: $(grep -n -i -E 'only reads and renders|only READS and RENDERS|reads and renders|lê e desenha|só leem|só lê' "$f" | head -2 | cut -c1-140 | tr '\n' ' ')"
  else ok "$(basename "$f") makes no claim that the panel only reads and renders"; fi
  if grep -q '_bd_write' "$f"; then ok "$(basename "$f") names the panel's own writers (_bd_write)"; else bad "$(basename "$f") does not name the panel's own writers"; fi
done
grep -q 'compile' "$RUNBOOK" 2>/dev/null && grep -q '40 linhas' "$RUNBOOK" 2>/dev/null && ok "the runbook says the panel file is compiled and that an edit within 40 lines of a writer is reviewed" || bad "the runbook does not describe the syntax check and the 40-line window"

echo
echo "gate-lane-lowrisk.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
