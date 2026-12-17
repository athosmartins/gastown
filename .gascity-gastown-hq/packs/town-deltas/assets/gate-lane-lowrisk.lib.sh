#!/usr/bin/env bash
# gate-lane-lowrisk.lib.sh (ga-8i21njd) — the quality gate's "low-risk" lane: a SMALL change to a test, a document or an internal panel goes to
# the merge with NO LLM reviewer, and one in five of them is reviewed anyway so the share of defects that would have escaped can be measured.
#
# Athos, 2026-12-15 (grill in the Mayor's chat, answer "Libera com amostra"): the AI review is the bottleneck (4-8 reviews an hour on 15/12) and the
# dispatch of new work is held back by the focus mode while the gate has a queue. A small change that cannot reach money, a customer, a lead or a
# secret does not need it.
#
# THE LANE IS ONLY EVER GRANTED, on positive evidence, ALL of it at once:
#   * size      the diff changes at most 50 lines in all (added + deleted, tests and docs included; GATE_LOWRISK_MAX_LINES, 1..500);
#   * files     every file is PANEL, DOC or TEST, and at least one is PANEL. PANEL is an explicit list, per rig (gate_lowrisk_path_class); DOC and TEST are the
#               DOC/TEST fast lane's own classes (gate-fastlane.lib.sh). A diff of DOC and TEST only is that lane's territory: if it declined it
#               (its switch is off, its scan found something, a test failed) this lane must not grant what it refused, so it answers no-panel-file;
#   * never     no file, in the diff or in any commit the push publishes, names money (payment, Pix, credits, top-up, billing), a message to a customer
#               (WhatsApp, e-mail, SMS, templates, campaigns), a lead (funnel, classification, Pipedrive, owners, CPF/CNPJ) or a secret (credentials,
#               tokens, passwords, .env, keys) — gate_lowrisk_never_class, a list of words tested one by one in the selftest;
#   * content   the added lines carry no run of 8+ digits and no credential shape (the fast lane's scanner, three passes: the net diff, every commit
#               and its message, every merge commit's message), and the added lines of a PANEL file make no call that acts on the outside, writes to a
#               disk or a database, spawns a process, reaches code by name or reads a secret (_gate_lr_content_families, a denylist), and import only
#               modules of a short list that cannot act on the outside (_gate_lr_bad_import, the other direction): "internal panel with no external action".
#               A net, not a proof — the panel is executable code and a determined author can write around a denylist; the sample and the switch are
#               what catch what it lets through (see WHAT IT IS NOT);
#   * tests     every changed test that has a runner runs and exits 0 (the fast lane's runner, scrubbed environment); a test with no runner is no grant;
#   * the draw  the bead is not in the sample: cksum(bead id) mod 5 != 0. Decided LAST, so only a change that was ELIGIBLE can be sampled and the
#               sample is a fair picture of what the lane lets through (GATE_LOWRISK_SAMPLE_EVERY, 1..10, default 5; 1 would sample everything).
#   * the switch the Mayor has not created <city>/.gc/gate-lowrisk.off (and GATE_LOWRISK_ENABLED is 1). Asked at the decision AND again at the push.
# Everything else — a "no" AND a "could not tell" — leaves the run on the normal gate, exactly as it was: three states, and the last two are one. A
# refusal writes NO lane variable (GATE_LANE, GATE_LANE_REASON, _REASON_CODE, _FILES, _COUNTS, _DIGEST stay as the caller had them; what it writes is
# GATE_LR_* and the fast lane's own scratch GATE_FL_*), so a lib that errors half way cannot leave a lane behind.
#
# WHAT IT IS NOT. It is not a proof that the change is right. The six hard checks of the guard (gate-hard-checks.sh, Step 5b-pre5) ran on every
# submission before the dispatcher saw it, and the merge side is the normal gate's (content coherence, the rig's full suite where it can block — for
# whatsapp_automation the dispatcher documents it as unable to (wa-t6eoz: 45-60 min against a 600 s budget) —, merge-time rebase, push-time confirmation). What this lane adds is the net above;
# what catches what the net lets through is the sample (gate-lane-lowrisk-report.py counts it) and the Mayor's switch.
#
# Interface (bash 3.2: no arrays, no ${v,,}; every decision $(...) is guarded; safe under `set -euo pipefail`; source-only: this file defines
# functions and runs NOTHING at source time):
#   gate_lowrisk_decide <git_fn> <base_ref> <head_ref> <bead_id> <rig> <policy_files>
#       <git_fn>        a command run as `$git_fn <git args>` against the rig's repo (the dispatcher's git_rig)
#       <bead_id>       the SOURCE bead (the draw is on it)
#       <policy_files>  the dispatcher's POLICY_FILES (the diff touches the gate's own policy files if non-empty)
#     returns 0 and sets the lane only on a clean grant; returns 1 on everything else and leaves GATE_LANE (and every other GATE_LANE_*) as it was.
#     Sets always:   GATE_LR_CODE (gate_lowrisk_codes), GATE_LR_WHY (never a matched value), GATE_LR_LINES (changed lines, or ""), GATE_LR_DRAW, GATE_LR_EVERY
#     Sets on grant: GATE_LANE=lowrisk, GATE_LANE_REASON, GATE_LANE_REASON_CODE=lowrisk, GATE_LANE_FILES, GATE_LANE_COUNTS, GATE_LANE_DIGEST
#   gate_lowrisk_confirm <git_fn> <base_sha> <head_sha>   asked IMMEDIATELY before the push, about the commit being pushed: 0 only for the same diff
#   gate_lowrisk_record <city> <marker> <bead> <branch> <rig> <would_have_reviewers> <qg_log>   the marker metadata and the jsonl event
# Needs gate-fastlane.lib.sh sourced first (its scanner, test runner, classes and fingerprint); without it every call answers fastlane-lib-missing.

# gate_lowrisk_codes — "code<TAB>label" per line: every GATE_LR_CODE the lane can leave, in one place. gate-lane-lowrisk.selftest.sh fails when
# this list and its cases drift. The last three are set by the dispatcher's own block, not by gate_lowrisk_decide.
gate_lowrisk_codes() {
  printf '%s\t%s\n' \
    granted              "concedida: mudanca pequena em teste, doc ou painel interno, fora da lista de risco" \
    sampled              "elegivel, mas sorteada para a amostra (1 em 5): vai ao revisor como hoje" \
    disabled             "via desligada por GATE_LOWRISK_ENABLED" \
    switch-off           "interruptor .gc/gate-lowrisk.off presente (via desligada)" \
    switch-unreadable    "interruptor sem local conhecido (GC_CITY e GATE_LOWRISK_OFF_FILE vazios)" \
    lane-decided         "a fast-lane (doc/teste) ja decidiu esta rodada" \
    bad-inputs           "entrada da decisao vazia (git, base, head ou id da bead)" \
    fastlane-lib-missing "lib da fast-lane (scan, testes, classes) nao carregada" \
    e5-active            "rodada com revisor extra do E5" \
    policy-files         "diff mexe em arquivo de politica do gate" \
    cap-invalid          "teto de linhas ou taxa da amostra ilegivel (variavel de ambiente)" \
    diff-failed          "git nao devolveu o diff" \
    count-failed         "contagem de linhas ilegivel" \
    empty-diff           "diff vazio" \
    binary-file          "arquivo binario no diff" \
    over-limit           "mais de 50 linhas alteradas" \
    unclassifiable       "diff inclassificavel (symlink, modo estranho, caminho com aspas)" \
    never-file           "arquivo de dinheiro, mensagem a cliente, lead ou segredo" \
    not-allowed-file     "arquivo fora da lista positiva (codigo de producao, prompt, config...)" \
    no-panel-file        "so doc/teste: territorio da fast-lane, nenhum arquivo de painel" \
    history-blocked      "um commit do historico mexe em arquivo nao elegivel" \
    history-unverified   "historico de commits nao verificavel (commits demais, merge com conteudo, git falhou)" \
    scan-findings        "scan achou dado pessoal ou credencial nas linhas adicionadas" \
    scan-failed          "scan nao rodou (nao verificado nao e limpo)" \
    panel-external-call  "linha adicionada no painel age para fora, escreve em disco ou banco, abre processo ou le segredo" \
    test-unrunnable      "teste alterado sem runner (js/ts/go...)" \
    test-failed          "teste alterado nao passou ou nao rodou" \
    decision-errored     "decisao da via deu erro ou resposta incoerente (dispatcher)" \
    lib-not-loaded       "lib da via nao carregada no dispatcher (dispatcher)" \
    no-changed-files     "lista de arquivos do dispatcher vazia: erro de git (dispatcher)"
  return 0
}

# _gate_lr_refuse <code> <why> — the outcome of every "no" and every "could not tell". Always returns 0 (the caller returns 1: a function that
# returned 1 here would end a `set -e` caller before it could say why).
_gate_lr_refuse() {
  GATE_LR_CODE="$1"; GATE_LR_WHY="$2"
  return 0
}

# _gate_lr_cap <value> <default> <min> <max> — prints the knob: <default> for an EMPTY value (the documented default is a decision, not a failure),
# the value if it is a plain integer in [min, max], and NOTHING for anything else (rc 0 either way; the caller tests for empty output). "0200", "1,200",
# "20 0", "-5" and "99999" are not caps: an override nobody could read must not widen the lane (a typo for 50 that became 99999 would grant everything).
_gate_lr_cap() {
  local v="$1" def="$2" min="$3" max="$4"
  if [ -z "$v" ]; then printf '%s' "$def"; return 0; fi
  case "$v" in *[!0-9]*|0*|?????????*) return 0 ;; esac
  if [ "$v" -ge "$min" ] 2>/dev/null && [ "$v" -le "$max" ] 2>/dev/null; then printf '%s' "$v"; fi
  return 0
}

# _gate_lr_off — 0 (with GATE_LR_OFF_CODE / GATE_LR_OFF_WHY set) when the lane is OFF or its switch cannot be found; 1 when it is ON. The Mayor stops
# the lane instantly with `touch <city>/.gc/gate-lowrisk.off` (and re-enables it by removing the file): the dispatcher is a fresh process every sweep, so a
# flag file needs no reload. Three states: ON, OFF, or its location UNKNOWN — and the unknown location answers "off" (a switch nobody can find is not
# one that is on). GATE_LOWRISK_ENABLED set to anything but 1 — an empty value included — is off for the same reason. What it does NOT cover: `[ -e ]`
# is false both for "absent" and for "cannot stat" (a permission error on the city's own .gc/), so an unreadable directory still reads as "not thrown".
_gate_lr_off() {
  local flag
  GATE_LR_OFF_CODE=""; GATE_LR_OFF_WHY=""
  if [ "${GATE_LOWRISK_ENABLED-1}" != "1" ]; then
    GATE_LR_OFF_CODE="disabled"; GATE_LR_OFF_WHY="low-risk lane disabled (GATE_LOWRISK_ENABLED is not 1)"; return 0
  fi
  flag="${GATE_LOWRISK_OFF_FILE:-}"
  if [ -z "$flag" ] && [ -n "${GC_CITY:-}" ]; then flag="$GC_CITY/.gc/gate-lowrisk.off"; fi
  if [ -z "$flag" ]; then
    GATE_LR_OFF_CODE="switch-unreadable"; GATE_LR_OFF_WHY="low-risk lane cannot find its switch (GC_CITY and GATE_LOWRISK_OFF_FILE are both unset) — a switch nobody can find is not one that is on, normal gate"; return 0
  fi
  if [ -e "$flag" ]; then
    GATE_LR_OFF_CODE="switch-off"; GATE_LR_OFF_WHY="low-risk lane switched off by the flag file (.gc/gate-lowrisk.off) — normal gate"; return 0
  fi
  return 1
}

# ── the never-list and the file classes ────────────────────────────────────────────────────────────────────────

# gate_lowrisk_never_class <path> — pure. Prints money | message | lead | secret when the PATH names one of them, nothing when it names none, and
# "unreadable" when the path could not even be lower-cased (a path we cannot read is not one we can clear). Case-insensitive, on bytes: an accented and
# an unaccented spelling are separate words on purpose (cobranca / cobrança). A word of three letters that is also the start of other words (pix, sms) is read
# as a WHOLE word of the path (lib/pixel_grid.py is no money file); a longer word is a piece of the path (cobranca matches src/Cobranca_x.py). The lists
# err toward refusing: a false hit costs one ordinary review, a miss lets a change that touches money or a customer skip it. They hold at least every
# money / message / customer-data word of the task-rapida lane's risk list (the selftest compares the two).
gate_lowrisk_never_class() {
  local p="${1-}" lc tok w
  if [ -z "$p" ]; then return 0; fi
  # vazio → "unreadable" (a non-empty path lowercases to something); falhou/ilegível → "unreadable": never "no category"
  lc=$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]') || lc=""
  # vazio → "unreadable"; falhou/ilegível → "unreadable"
  tok=$(printf '%s' "$lc" | tr -c 'a-z0-9' ' ') || tok=""
  if [ -z "$lc" ] || [ -z "$tok" ]; then printf 'unreadable'; return 0; fi
  for w in pagamento payment billing cobranca cobrança credito crédito credit recarga invoice fatura boleto; do
    case "$lc" in *"$w"*) printf 'money'; return 0 ;; esac
  done
  case " $tok " in *" pix "*) printf 'money'; return 0 ;; esac
  for w in whapi whatsapp envio enviar send mail smtp campaign campanha outreach autoreply notifier followup follow_up voicebot template mensagem message broadcast disparo; do
    case "$lc" in *"$w"*) printf 'message'; return 0 ;; esac
  done
  case " $tok " in *" sms "*) printf 'message'; return 0 ;; esac
  for w in lead pipedrive funil funnel classif crm contato contact prospect deal proprietario proprietário dono cls_ cpf cnpj fila_espera telefone phone assertiva procob localize agenda ponte_ processos; do
    case "$lc" in *"$w"*) printf 'lead'; return 0 ;; esac
  done
  for w in secret segredo credential credencial token password passwd senha apikey api_key api-key private_key bitwarden id_rsa keychain oauth; do
    case "$lc" in *"$w"*) printf 'secret'; return 0 ;; esac
  done
  case "/$lc" in */.env|*/.env.*) printf 'secret'; return 0 ;; esac
  case "$lc" in *.pem|*.key|*.p12|*.pfx|*.keystore) printf 'secret'; return 0 ;; esac
  return 0
}

# gate_lowrisk_path_class <path> <rig> — pure. Prints PANEL | DOC | TEST | POLICY | NEVER:<category> | OTHER. The order is the point: the never-list answers
# FIRST (a panel-looking path with a money word is a money file), then the gate's own policy files, then PANEL, then the fast lane's DOC and TEST; anything
# no list names is OTHER — "nobody listed it" never reads as "known harmless". A path with a `..` component, an absolute path or a backslash is not one this
# lane can vouch for (OTHER).
# PANEL is a POSITIVE, EXACT, per-rig list: the internal panels whose code only READS and RENDERS (the panel decides a card's column from the bead's labels and
# metadata and shows it; "o painel lê esse metadata e renderiza"). One entry today, whatsapp_automation's daemons/painel_visibilidade.py: another rig, an
# unknown rig and a copy under another directory are OTHER. Adding a panel is a change to this list, and so a change the normal gate reviews.
gate_lowrisk_path_class() {
  local p="${1-}" rig="${2-}" lc n cls
  p="${p#./}"
  if [ -z "$p" ]; then echo OTHER; return 0; fi
  case "/$p/" in */../*) echo OTHER; return 0 ;; esac
  case "$p" in /*|*\\*) echo OTHER; return 0 ;; esac
  # vazio → "" (no never-word: go on); falhou/ilegível → "unreadable": the path is a never-file we could not read
  n=$(gate_lowrisk_never_class "$p") || n="unreadable"
  if [ -n "$n" ]; then echo "NEVER:$n"; return 0; fi
  # vazio → OTHER (nothing to match a policy name against); falhou/ilegível → OTHER (the inert class)
  lc=$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]') || lc=""
  if [ -z "$lc" ]; then echo OTHER; return 0; fi
  case "$lc" in *review-merge-policy*|*quality-gate*|*gate-fastlane*|*gate-lane*|*gate-lowrisk*) echo POLICY; return 0 ;; esac
  case "$rig" in
    whatsapp_automation) case "$p" in daemons/painel_visibilidade.py) echo PANEL; return 0 ;; esac ;;
  esac
  # vazio → OTHER; falhou/ilegível (the fast lane's lib is not loaded) → OTHER: neither is a DOC or a TEST
  cls=$(gate_fastlane_path_class "$p") || cls=""
  case "$cls" in DOC|TEST) echo "$cls" ;; *) echo OTHER ;; esac
  return 0
}

# gate_lowrisk_draw <bead_id> <every> — pure. Prints the bead's draw, cksum(id) mod <every> (a CRC of the id, so the same bead draws the same number on
# every sweep and a re-queued marker is never re-rolled), and returns 0; returns 1 with NO output for an empty id, an <every> that is not a plain integer
# of at most three digits or is 0, or a cksum that did not answer: "no draw" is never a 0, because 0 is the draw that goes to the reviewer.
gate_lowrisk_draw() {
  local id="${1-}" every="${2-}" crc
  if [ -z "$id" ]; then return 1; fi
  case "$every" in ''|*[!0-9]*|0*|????*) return 1 ;; esac
  # vazio → return 1 (no draw); falhou/ilegível → return 1 (no draw, never a 0)
  crc=$(printf '%s' "$id" | cksum 2>/dev/null | awk '{print $1}') || return 1
  case "$crc" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' $((10#$crc % 10#$every))
  return 0
}

# ── reading the diff ────────────────────────────────────────────────────────────────────────────────────────────

# _gate_lr_classify_raw <raw> <rig> — `git diff --raw --no-renames` / `git log --raw` text (lines `:oldmode newmode oldsha newsha STATUS<TAB>path`). Sets:
#   GATE_LR_STATE      ok | unclassifiable        GATE_LR_CWHY   the reason when unclassifiable
#   GATE_LR_N_PANEL / _DOC / _TEST                GATE_LR_ALLFILES   "CLASS<TAB>path" per file
#   GATE_LR_NEVER_HIT  "category<TAB>path" of the first never-file     GATE_LR_POLICY_HIT / GATE_LR_OTHER_HIT   the first policy file / first file on no list
#   GATE_LR_PANELFILES paths of PANEL files that were added or modified (their added lines are read)
#   GATE_LR_RUN        paths of added/modified test ENTRY files to run     GATE_LR_UNRUNNABLE   executable tests with no runner
# --no-renames on purpose: a rename shows as D+A, so a file renamed to look like a doc still counts as the file it deleted.
_gate_lr_classify_raw() {
  local raw="$1" rig="$2" line meta path cls status oldmode newmode eff runner
  GATE_LR_STATE="ok"; GATE_LR_CWHY=""
  GATE_LR_N_PANEL=0; GATE_LR_N_DOC=0; GATE_LR_N_TEST=0
  GATE_LR_NEVER_HIT=""; GATE_LR_POLICY_HIT=""; GATE_LR_OTHER_HIT=""
  GATE_LR_ALLFILES=""; GATE_LR_PANELFILES=""; GATE_LR_RUN=""; GATE_LR_UNRUNNABLE=""
  if [ -z "$raw" ]; then
    GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="the diff lists no files — nothing to classify"; return 0
  fi
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    case "$line" in
      :*) ;;
      *) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="unparseable diff line (not a --raw record)"; return 0 ;;
    esac
    meta="${line%%$'\t'*}"
    path="${line#*$'\t'}"
    if [ "$path" = "$line" ] || [ -z "$path" ]; then
      GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="diff record without a path"; return 0
    fi
    # git C-quotes a path with a tab / newline / quote / backslash; a path that cannot be read back reliably is not one this lane can vouch for
    case "$path" in
      \"*) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="a path needs quoting (control character, quote or backslash)"; return 0 ;;
    esac
    # shellcheck disable=SC2086
    set -- $meta
    oldmode="${1#:}"; newmode="${2:-}"; status="${5:-}"
    case "$status" in
      A|M|D) ;;
      *) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="change type '$status' on $path (type change / unmerged / unknown)"; return 0 ;;
    esac
    eff="$newmode"; [ "$status" = "D" ] && eff="$oldmode"
    # only a REGULAR file is classified: the case names the two good modes, and an empty or unknown mode field is not "a regular file"
    case "$eff" in
      100644|100755) ;;
      120000|160000) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="$path is a symlink or submodule — what it points at is not in this diff"; return 0 ;;
      *) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="$path has a file mode this lane does not know ('${eff:0:12}') — only regular files are classified"; return 0 ;;
    esac
    # vazio → unclassifiable (an answer that is none of the known classes); falhou/ilegível → the same
    cls=$(gate_lowrisk_path_class "$path" "$rig") || cls=""
    case "$cls" in
      PANEL)
        GATE_LR_N_PANEL=$((GATE_LR_N_PANEL + 1))
        if [ "$status" != "D" ]; then GATE_LR_PANELFILES="${GATE_LR_PANELFILES}${path}"$'\n'; fi ;;
      DOC) GATE_LR_N_DOC=$((GATE_LR_N_DOC + 1)) ;;
      TEST)
        GATE_LR_N_TEST=$((GATE_LR_N_TEST + 1))
        if [ "$status" != "D" ]; then
          # vazio → unclassifiable (the lookup answered nothing); falhou/ilegível → unclassifiable. `none` (an inert data fixture under tests/) is the ONLY
          # answer that lets a changed test pass without running, and it is an arm of its own
          runner=$(gate_fastlane_test_runner "$path") || runner=""
          case "$runner" in
            bash|pytest) GATE_LR_RUN="${GATE_LR_RUN}${path}"$'\n' ;;
            unknown)     GATE_LR_UNRUNNABLE="${GATE_LR_UNRUNNABLE}${path}"$'\n' ;;
            none)        ;;
            *) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="could not tell how to run the changed test $path (the runner lookup answered '${runner:0:40}')"; return 0 ;;
          esac
        fi ;;
      POLICY) [ -n "$GATE_LR_POLICY_HIT" ] || GATE_LR_POLICY_HIT="$path" ;;
      NEVER:*) [ -n "$GATE_LR_NEVER_HIT" ] || GATE_LR_NEVER_HIT="${cls#NEVER:}"$'\t'"$path" ;;
      OTHER) [ -n "$GATE_LR_OTHER_HIT" ] || GATE_LR_OTHER_HIT="$path" ;;
      *) GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="could not classify $path (the classifier answered '${cls:0:40}')"; return 0 ;;
    esac
    GATE_LR_ALLFILES="${GATE_LR_ALLFILES}${cls%%:*}"$'\t'"${path}"$'\n'
  done <<EOF
$raw
EOF
  # "every file is eligible" is vacuously true of ZERO files: a non-empty list whose records were all skipped read nothing
  if [ "$GATE_LR_STATE" = "ok" ] && [ -z "$GATE_LR_ALLFILES" ]; then
    GATE_LR_STATE="unclassifiable"; GATE_LR_CWHY="the diff list was not empty but no record in it was classified — nothing was read"
  fi
  return 0
}

# _gate_lr_measure <git_fn> <base_sha> <head_sha> — the size of the diff. Sets GATE_LR_M_CODE (ok | diff-failed | empty-diff | count-failed | binary-file),
# GATE_LR_M_WHY, and on ok GATE_LR_M_TOTAL (added + deleted lines of every file) and GATE_LR_M_FILES. A row that cannot be read poisons the whole count: a
# partial sum is not a measurement.
_gate_lr_measure() {
  local git_fn="$1" base="$2" head="$3" numstat rc=0 add del path total=0 nfiles=0 seen=0 bad=0 binary=0
  GATE_LR_M_CODE="ok"; GATE_LR_M_WHY=""; GATE_LR_M_TOTAL=""; GATE_LR_M_FILES=0
  # vazio → empty-diff (a diff with no file is nothing a lane can grant); falhou/ilegível → diff-failed
  numstat=$("$git_fn" -c core.quotepath=off diff --numstat --no-renames "$base...$head" 2>/dev/null) || rc=$?
  if [ "$rc" != "0" ]; then
    GATE_LR_M_CODE="diff-failed"; GATE_LR_M_WHY="git diff --numstat of the branch failed (rc=$rc) — cannot measure, normal gate"; return 0
  fi
  if [ -z "$numstat" ]; then
    GATE_LR_M_CODE="empty-diff"; GATE_LR_M_WHY="the diff is empty — nothing here is evidence of a small change, normal gate"; return 0
  fi
  while IFS=$'\t' read -r add del path; do
    [ -n "$add$del$path" ] || continue
    if [ -z "$path" ]; then bad=1; break; fi
    seen=$((seen + 1))
    if [ "$add" = "-" ] && [ "$del" = "-" ]; then binary=1; continue; fi
    case "$add" in ''|*[!0-9]*|??????????*) bad=1; break ;; esac
    case "$del" in ''|*[!0-9]*|??????????*) bad=1; break ;; esac
    total=$((total + 10#$add + 10#$del)); nfiles=$((nfiles + 1))
  done <<EOF
$numstat
EOF
  # no row read at all (a numstat of blank lines) is not "rows read, none large": nothing was measured
  if [ "$bad" = "1" ] || [ "$seen" -eq 0 ]; then
    GATE_LR_M_CODE="count-failed"; GATE_LR_M_WHY="a row of the diff could not be read as a line count, or no row could be read at all — normal gate"; return 0
  fi
  if [ "$binary" = "1" ]; then
    GATE_LR_M_CODE="binary-file"; GATE_LR_M_WHY="the diff carries a binary file — it has no lines to count and nothing a mechanical check can read, normal gate"; return 0
  fi
  GATE_LR_M_TOTAL="$total"; GATE_LR_M_FILES="$nfiles"
  return 0
}

# _gate_lr_history <git_fn> <base_sha> <head_sha> <rig> — the merge is a FAST-FORWARD: it publishes EVERY commit of base..head, not the net diff the
# classification reads. A production file added in one commit and deleted in the next leaves no trace in the net diff and stays in main's history for good
# (the fast lane's gate round ga-aa8n6z). So every commit is asked the same question as the tip. Sets GATE_LR_H_STATE (ok | blocked | unreadable),
# GATE_LR_H_WHY (never a matched value) and GATE_LR_H_N. Three states, the last one inert: no commit listed, a git error, more commits than
# GATE_LOWRISK_COMMIT_MAX (30; garbage is the default, never "no limit"), a merge commit that carries changes of its own (a conflict resolution nobody
# scanned), a record this lane cannot classify — all `unreadable`. A merge commit with nothing of its own adds no FILE content (its MESSAGE is read by the
# scan's merges pass). It clobbers _gate_lr_classify_raw's globals: callers classify their own list AFTER it.
_gate_lr_history() {
  local git_fn="$1" base="$2" head="$3" rig="$4" max ids id n=0 merges m cc raw raw_rc=0
  GATE_LR_H_STATE="unreadable"; GATE_LR_H_WHY="not evaluated"; GATE_LR_H_N=0
  max="${GATE_LOWRISK_COMMIT_MAX:-30}"
  case "$max" in ''|*[!0-9]*|0*) max=30 ;; esac
  # vazio → unreadable (no commit lies between base and head although the diff lists files); falhou/ilegível → unreadable
  ids=$("$git_fn" rev-list "$base..$head" 2>/dev/null) || { GATE_LR_H_WHY="git could not list the commits the push would publish"; return 0; }
  while IFS= read -r id; do
    if [ -n "$id" ]; then n=$((n + 1)); fi
  done <<EOF
$ids
EOF
  GATE_LR_H_N="$n"
  if [ "$n" -eq 0 ]; then
    GATE_LR_H_WHY="no commit lies between the base and the head although the diff lists files — cannot establish what would be published"; return 0
  fi
  if [ "$n" -gt "$max" ]; then
    GATE_LR_H_WHY="$n commits would be published, over the lane's cap of $max — a branch that long is read by a reviewer"; return 0
  fi
  # vazio → no merge commit (nothing to look at); falhou/ilegível → unreadable
  merges=$("$git_fn" rev-list --merges "$base..$head" 2>/dev/null) || { GATE_LR_H_WHY="git could not list the merge commits among the ones the push would publish"; return 0; }
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    # vazio → a merge with nothing of its own (fine); falhou/ilegível → unreadable
    cc=$("$git_fn" show --cc --format= --no-color --no-ext-diff --no-textconv "$m" 2>/dev/null) || { GATE_LR_H_WHY="git could not show a merge commit among the ones the push would publish"; return 0; }
    if [ -n "$cc" ]; then
      GATE_LR_H_WHY="a merge commit among the ones the push would publish carries changes of its own (a conflict resolution nobody scanned)"; return 0
    fi
  done <<EOF
$merges
EOF
  # vazio → unreadable (the classifier refuses an empty list); falhou/ilegível → unreadable
  raw=$("$git_fn" -c core.quotepath=off log --no-merges --raw --no-renames --format= "$base..$head" 2>/dev/null) || raw_rc=$?
  if [ "$raw_rc" != "0" ]; then
    GATE_LR_H_WHY="git log --raw of the commits the push would publish failed (rc=$raw_rc)"; return 0
  fi
  _gate_lr_classify_raw "$raw" "$rig"
  if [ "$GATE_LR_STATE" != "ok" ]; then
    GATE_LR_H_WHY="the files the commits touch cannot be classified: ${GATE_LR_CWHY}"; return 0
  fi
  if [ -n "$GATE_LR_NEVER_HIT" ] || [ -n "$GATE_LR_POLICY_HIT" ] || [ -n "$GATE_LR_OTHER_HIT" ]; then
    GATE_LR_H_STATE="blocked"
    GATE_LR_H_WHY="a file in the $n commit(s) the push would publish is a never-list file, a gate policy file or on no list of the lane — even if a later commit undoes it, it stays in main's history"
    return 0
  fi
  GATE_LR_H_STATE="ok"; GATE_LR_H_WHY="$n commit(s), every file change in them PANEL, DOC or TEST"
  return 0
}

# _gate_lr_content_families — "label<TAB>regex" per line (ERE, case-insensitive): what an ADDED line of a PANEL file must not do. The panel lane is for code
# that reads and renders; a call that acts on the outside, writes to a disk or a database, starts a process, evaluates a string or reads a secret is not
# that, and goes to a reviewer. A net, not a proof: a rule here can be walked around by a determined author, and that author is not the threat the gate models
# (a worker's mistake is). A word in a COMMENT counts too: the line is not parsed, and a false hit costs one ordinary review. `encoding` is a source-encoding
# cookie (PEP 263, "# coding: x" in a file's first two lines): it changes how the WHOLE file is decoded, which a reader of the added lines as written cannot see.
_gate_lr_content_families() {
  printf '%s\t%s\n' \
    requests    '(^|[^[:alnum:]_])requests\.' \
    http-client 'urlopen|urllib\.request|urllib3|http\.client|httpx|aiohttp' \
    socket      'socket\.' \
    mail        'smtplib|sendmail|smtp' \
    process     'subprocess|os\.system|os\.popen|popen\(' \
    eval        '(^|[^[:alnum:]_])(eval|exec)\(|__import__' \
    services    'whapi|pipedrive|twilio|sendgrid|boto3' \
    sql-write   'insert[[:space:]]+into|delete[[:space:]]+from|drop[[:space:]]+table|alter[[:space:]]+table|truncate[[:space:]]+table|update[[:space:]]+[^[:space:]]+[[:space:]]+set' \
    file-write  'open\([^)]*,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?["'"'"'][rbt]*[wax+][rbt+]*["'"'"']|os\.(remove|unlink|rename|replace|makedirs|mkdir|rmdir|chmod)|shutil\.|\.write_text\(|\.write_bytes\(|\.unlink\(' \
    environ     'os\.environ|getenv' \
    encoding    'coding[[:space:]]*[:=]' \
    dynamic    'importlib|getattr\(|setattr\(|delattr\(|attrgetter|methodcaller|(^|[^[:alnum:]_.])compile\(|globals\(|locals\(|__builtins__|__subclasses__|__class__|__bases__|__base__|__mro__|__globals__|__code__|__closure__|pickle|marshal|ctypes' \
    secret      'password|passwd|secret|api_?key|credential|bearer|authorization|private_key|token'
  return 0
}

# _gate_lr_bad_import <added_text> — a NEW import is a new capability, so what the panel's diff may import is a small LIST of modules that cannot act on the outside
# (the denylist above cannot name every way out; this is the other direction, and the one that does not need to). Prints the first module an added `import` /
# `from ... import` line names that is not on the list ("." for a relative import: it reaches other code of the repo), and nothing when every import is on it or
# there is none. rc 1 (nothing printed) when the text could not be read: the caller reads that as "could not tell", never as clean. `import a, b` is read per
# module (a clean first name hides nothing); only the top-level name counts (os.path is os).
# A line is read by its SHAPE, not parsed, so the shape is strict: a line that has the WORD `import` and is not exactly a plain `import a, b [as c]` or
# `from x import a, b | * | (` is a line this reader cannot read as an import, and it prints "?" — what it cannot read it does not clear (`x = 1; import os`, an
# `if x: import os`, a trailing comment that says import), and neither does a line that ends in a `\` continuation (the next line is half of this one) nor a line
# that starts with `from` and is not the whole of a plain from-import. A line that is only a comment is skipped: it runs nothing. An `import` inside a string is
# read too, and a false hit costs one ordinary review. (A carriage return, which Python reads as a line break, is refused before this runs: _gate_lr_content_check.)
# What this is not: a Python parser. Each round of review has found one more way a line-by-line reader and the interpreter can disagree, and each was closed with a
# test; the closing argument is an `ast` walk over the whole file at base and at head (the imports the diff ADDS, as Python sees them), which needs the file at two
# commits and a helper script. It is the next hardening, not this one: the gate models a worker's mistake, not a hostile worker, and what catches what slips past
# is the sample and the switch.
_gate_lr_bad_import() {
  local text="$1" mods m allow=" json re datetime time html collections itertools functools typing math textwrap string enum dataclasses __future__ calendar "
  # vazio → no import line (nothing printed: clean); falhou/ilegível → rc 1, which the caller reads as "could not tell"
  mods=$(awk '
    /^[[:space:]]*#/ { next }
    /\\[[:space:]]*$/ { print "?"; next }
    /^[[:space:]]*import[[:space:]]+[A-Za-z0-9_.,[:space:]]+(#.*)?$/ { s=$0; sub(/^[[:space:]]*import[[:space:]]+/,"",s); sub(/#.*/,"",s); n=split(s, parts, ","); for (i=1; i<=n; i++) { m=parts[i]; gsub(/^[[:space:]]+/,"",m); sub(/[[:space:]].*/,"",m); sub(/\..*/,"",m); print (m=="" ? "." : m) } next }
    /^[[:space:]]*from[[:space:]]+[A-Za-z0-9_.]+[[:space:]]+import[[:space:]]+[A-Za-z0-9_*,()[:space:]]+(#.*)?$/ { s=$0; sub(/^[[:space:]]*from[[:space:]]+/,"",s); sub(/[[:space:]].*/,"",s); sub(/\..*/,"",s); print (s=="" ? "." : s); next }
    /^[[:space:]]*from[[:space:]]/ { print "?"; next }
    !/(^|[^A-Za-z0-9_])import([^A-Za-z0-9_]|$)/ { next }
    { print "?" }
  ' <<< "$text") || return 1
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    case "$allow" in *" $m "*) ;; *) printf '%s' "$m" | cut -c1-40; return 0 ;; esac
  done <<EOF
$mods
EOF
  return 0
}

# _gate_lr_content_check <git_fn> <base_sha> <head_sha> <panel_files_nl> — reads the ADDED lines of each PANEL file and tests them against
# _gate_lr_content_families. Sets GATE_LR_CONTENT_RC (0 clean | 1 a family matched | 2 could not read) and GATE_LR_CONTENT_WHY (the file and the family or the
# module name — an identifier of at most 40 characters — NEVER the line). Only added lines are read: removing a call is not adding one. A grep that errors is
# rc 2, never "no match".
_gate_lr_content_check() {
  local git_fn="$1" base="$2" head="$3" files="$4" f out rc added families label re g bad_mod
  GATE_LR_CONTENT_RC=0; GATE_LR_CONTENT_WHY=""
  if [ -z "$files" ]; then return 0; fi
  # vazio → no family (nothing to test against: rc 2, never "clean"); falhou/ilegível → rc 2
  families=$(_gate_lr_content_families) || families=""
  if [ -z "$families" ]; then GATE_LR_CONTENT_RC=2; GATE_LR_CONTENT_WHY="the list of content families could not be built"; return 0; fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    rc=0
    # vazio → no added line in that file (a pure deletion): clean for that file; falhou/ilegível → rc 2, nothing was read
    out=$("$git_fn" -c core.quotepath=off diff -U0 --no-color --no-ext-diff --no-textconv --no-renames "$base...$head" -- "$f" 2>/dev/null) || rc=$?
    if [ "$rc" != "0" ]; then
      GATE_LR_CONTENT_RC=2; GATE_LR_CONTENT_WHY="git could not show the added lines of $f (rc=$rc)"; return 0
    fi
    # vazio → no added line; falhou/ilegível → rc 2. A file HEADER (--- / +++) exists only before the first hunk: after the first `@@` EVERY line that starts with "+" is
    # content, even one that reads "+++ ..." (an added line whose own text starts with "++ " — python reads `++ f(x)` as a unary plus on the call, which RUNS it)
    added=$(printf '%s\n' "$out" | awk '/^diff --git/{h=0; next} /^@@/{h=1; next} h && /^\+/{print substr($0,2)}') || { GATE_LR_CONTENT_RC=2; GATE_LR_CONTENT_WHY="the added lines of $f could not be extracted"; return 0; }
    [ -n "$added" ] || continue
    # Python ends a line at a carriage return, and git and this reader do not: "# note<CR>import os" is a comment to the reader and a comment plus an import to
    # Python. A CR anywhere in the added text is a line break the lane does not see, so nothing after it can be cleared (a file with CRLF endings goes to a reviewer)
    case "$added" in
      *$'\r'*) GATE_LR_CONTENT_RC=1; GATE_LR_CONTENT_WHY="an added line of $f carries a carriage return — Python reads it as a line break the lane's line-by-line reader does not see — the panel lane is for code it can read as written"; return 0 ;;
    esac
    while IFS=$'\t' read -r label re; do
      [ -n "$label" ] || continue
      g=0
      grep -i -E -q -- "$re" <<< "$added" 2>/dev/null || g=$?
      case "$g" in
        0) GATE_LR_CONTENT_RC=1; GATE_LR_CONTENT_WHY="an added line of $f matches the '$label' family (a call that acts on the outside, writes, starts a process or reads a secret) — the panel lane is for code that only reads and renders"; return 0 ;;
        1) ;;
        *) GATE_LR_CONTENT_RC=2; GATE_LR_CONTENT_WHY="the '$label' check of $f could not run (grep rc=$g)"; return 0 ;;
      esac
    done <<EOF
$families
EOF
    # vazio → no import outside the list (clean for this file); falhou/ilegível → rc 2: the imports of $f could not be read
    bad_mod=$(_gate_lr_bad_import "$added") || { GATE_LR_CONTENT_RC=2; GATE_LR_CONTENT_WHY="the imports added to $f could not be read"; return 0; }
    if [ "$bad_mod" = "?" ]; then
      GATE_LR_CONTENT_RC=1; GATE_LR_CONTENT_WHY="an added line of $f has the word import in a shape the lane cannot read as a plain import (a ';', a statement before it, a continuation, a trailing comment) — what it cannot read it does not clear"; return 0
    elif [ -n "$bad_mod" ]; then
      GATE_LR_CONTENT_RC=1; GATE_LR_CONTENT_WHY="an added line of $f imports '$bad_mod', which is not on the lane's short list of modules that cannot act on the outside (a new import is a new capability) — the panel lane is for code that only reads and renders"; return 0
    fi
  done <<EOF
$files
EOF
  return 0
}

# ── the decision ────────────────────────────────────────────────────────────────────────────────────────────────

gate_lowrisk_decide() {
  local git_fn="${1:-}" base="${2:-}" head="${3:-}" bead="${4:-}" rig="${5:-}" policy="${6:-}"
  local cap every base_sha head_sha raw raw_rc=0 draw total nfiles cat hit_path files_out kinds
  GATE_LR_CODE=""; GATE_LR_WHY=""; GATE_LR_LINES=""; GATE_LR_DRAW=""; GATE_LR_EVERY=""
  # PANEL is per rig and gate_lowrisk_confirm is not handed one: the rig of THIS decision rides in a global, like the diff fingerprint it confirms
  GATE_LR_RIG="$rig"

  if [ -z "$git_fn" ] || [ -z "$base" ] || [ -z "$head" ] || [ -z "$bead" ]; then
    _gate_lr_refuse "bad-inputs" "missing git runner / base / head / bead id for the low-risk decision"; return 1
  fi
  if [ "${GATE_LANE:-normal}" != "normal" ]; then
    _gate_lr_refuse "lane-decided" "the lane is already ${GATE_LANE} — the low-risk lane only ever decides for a run no other lane took"; return 1
  fi
  if _gate_lr_off; then
    _gate_lr_refuse "$GATE_LR_OFF_CODE" "$GATE_LR_OFF_WHY"; return 1
  fi
  if ! declare -F gate_fastlane_scan >/dev/null 2>&1 || ! declare -F gate_fastlane_run_tests >/dev/null 2>&1 \
     || ! declare -F gate_fastlane_path_class >/dev/null 2>&1 || ! declare -F gate_fastlane_test_runner >/dev/null 2>&1 \
     || ! declare -F _gate_fastlane_cap_lines >/dev/null 2>&1; then
    _gate_lr_refuse "fastlane-lib-missing" "the fast lane's lib (scanner, test runner, file classes) is not loaded — nothing to verify the diff with, normal gate"; return 1
  fi
  if [ "${GATE_E5_ACTIVE:-0}" = "1" ]; then
    _gate_lr_refuse "e5-active" "this run carries the E5 extra-reviewer slot — the reviewer count is the experiment's, normal gate"; return 1
  fi
  if [ -n "$policy" ]; then
    _gate_lr_refuse "policy-files" "the diff touches the gate's own policy files — normal gate"; return 1
  fi

  # vazio → the documented default; falhou/ilegível (not a plain integer in range) → empty answer, refused as cap-invalid
  cap=$(_gate_lr_cap "${GATE_LOWRISK_MAX_LINES:-}" 50 1 500) || cap=""
  every=$(_gate_lr_cap "${GATE_LOWRISK_SAMPLE_EVERY:-}" 5 1 10) || every=""
  if [ -z "$cap" ] || [ -z "$every" ]; then
    _gate_lr_refuse "cap-invalid" "GATE_LOWRISK_MAX_LINES / GATE_LOWRISK_SAMPLE_EVERY is set to something that is not a usable value — normal gate"; return 1
  fi
  GATE_LR_EVERY="$every"

  # both refs are resolved to a commit ONCE, here: every later git call uses these shas (a symbolic origin/main could move between two of them)
  # vazio → diff-failed (the ref does not resolve); falhou/ilegível → diff-failed
  base_sha=$("$git_fn" rev-parse --verify --quiet "${base}^{commit}" 2>/dev/null) || base_sha=""
  head_sha=$("$git_fn" rev-parse --verify --quiet "${head}^{commit}" 2>/dev/null) || head_sha=""
  if [ -z "$base_sha" ] || [ -z "$head_sha" ]; then
    _gate_lr_refuse "diff-failed" "git rev-parse failed to resolve the base or the head to a commit — cannot read the diff, normal gate"; return 1
  fi

  _gate_lr_measure "$git_fn" "$base_sha" "$head_sha"
  if [ "$GATE_LR_M_CODE" != "ok" ]; then
    _gate_lr_refuse "$GATE_LR_M_CODE" "$GATE_LR_M_WHY"; return 1
  fi
  total="$GATE_LR_M_TOTAL"; nfiles="$GATE_LR_M_FILES"
  GATE_LR_LINES="$total"
  if [ "$total" -gt "$cap" ]; then
    _gate_lr_refuse "over-limit" "$total changed lines, over the low-risk limit of $cap — normal gate"; return 1
  fi

  # vazio → unclassifiable (the classifier refuses an empty list); falhou/ilegível → diff-failed
  raw=$("$git_fn" -c core.quotepath=off diff --raw --no-renames "$base_sha...$head_sha" 2>/dev/null) || raw_rc=$?
  if [ "$raw_rc" != "0" ]; then
    _gate_lr_refuse "diff-failed" "git diff --raw failed (rc=$raw_rc) — cannot classify, normal gate"; return 1
  fi
  # the history first: it reuses the classifier, which the tip's own classification below must be the LAST to write
  _gate_lr_history "$git_fn" "$base_sha" "$head_sha" "$rig"
  _gate_lr_classify_raw "$raw" "$rig"
  if [ "$GATE_LR_STATE" != "ok" ]; then
    _gate_lr_refuse "unclassifiable" "unclassifiable diff: ${GATE_LR_CWHY}"; return 1
  fi
  if [ -n "$GATE_LR_NEVER_HIT" ]; then
    cat="${GATE_LR_NEVER_HIT%%$'\t'*}"; hit_path="${GATE_LR_NEVER_HIT#*$'\t'}"
    _gate_lr_refuse "never-file" "$hit_path names ${cat} (money, messages to customers, leads and secrets never skip a review) — normal gate"; return 1
  fi
  if [ -n "$GATE_LR_POLICY_HIT" ]; then
    _gate_lr_refuse "policy-files" "$GATE_LR_POLICY_HIT is part of the gate's own policy — self-protection keeps it in the normal gate"; return 1
  fi
  if [ -n "$GATE_LR_OTHER_HIT" ]; then
    _gate_lr_refuse "not-allowed-file" "$GATE_LR_OTHER_HIT is on no list of the low-risk lane (only an internal panel, a test or a document) — normal gate"; return 1
  fi
  if [ "$GATE_LR_N_PANEL" -lt 1 ]; then
    _gate_lr_refuse "no-panel-file" "no file of the diff is an internal panel — a diff of documents and tests only is the DOC/TEST fast lane's, and what that lane declined this one must not grant, normal gate"; return 1
  fi
  if [ -n "$GATE_LR_UNRUNNABLE" ]; then
    _gate_lr_refuse "test-unrunnable" "changed test(s) the lane cannot run (a language with no runner, a helper script, a file type not on its data list) — normal gate"; return 1
  fi

  # what the push publishes is every commit on the way to the tip (see _gate_lr_history): a never-file added in one commit and undone by a later one is gone
  # from the tip and still in main's history
  case "$GATE_LR_H_STATE" in
    ok) ;;
    blocked) _gate_lr_refuse "history-blocked" "the tip is eligible, but ${GATE_LR_H_WHY} — normal gate"; return 1 ;;
    *) _gate_lr_refuse "history-unverified" "the commits the push would publish could not be verified: ${GATE_LR_H_WHY:-no detail} — unverified is not clean, normal gate"; return 1 ;;
  esac

  gate_fastlane_scan "$git_fn" "$base_sha" "$head_sha"
  case "${GATE_FL_SCAN_RC:-2}" in
    0) # clean — but a lane that cannot LATER prove the diff is unchanged (gate_lowrisk_confirm) must not be granted
       if [ -z "${GATE_FL_DIFF_DIGEST:-}" ]; then
         _gate_lr_refuse "scan-failed" "content scan ran but the diff it read could not be fingerprinted — unverified is not clean, normal gate"; return 1
       fi ;;
    1) # labels only, NEVER the matched text: this reason goes to bead comments
       kinds=$(printf '%s' "${GATE_FL_SCAN_OUT:-}" | cut -f1 | sort | uniq -c | awk '{printf "%s%s×%s", (NR>1?", ":""), $2, $1}') || kinds=""
       _gate_lr_refuse "scan-findings" "content scan found personal data / a credential on added lines (${kinds:-unlisted}) — normal gate"; return 1 ;;
    *) _gate_lr_refuse "scan-failed" "content scan could not run (rc=${GATE_FL_SCAN_RC:-?}: $(printf '%s' "${GATE_FL_SCAN_OUT:-}" | head -1 | cut -c1-160)) — unverified is not clean, normal gate"; return 1 ;;
  esac

  _gate_lr_content_check "$git_fn" "$base_sha" "$head_sha" "$GATE_LR_PANELFILES"
  case "$GATE_LR_CONTENT_RC" in
    0) ;;
    1) _gate_lr_refuse "panel-external-call" "${GATE_LR_CONTENT_WHY} — normal gate"; return 1 ;;
    *) _gate_lr_refuse "diff-failed" "the added lines of the panel could not be read: ${GATE_LR_CONTENT_WHY:-no detail} — unverified is not clean, normal gate"; return 1 ;;
  esac

  gate_fastlane_run_tests "$git_fn" "$head_sha" "$GATE_LR_RUN"
  if [ "${GATE_FL_TEST_RC:-2}" != "0" ]; then
    _gate_lr_refuse "test-failed" "low-risk test check did not pass: ${GATE_FL_TEST_OUT:-no detail} — normal gate decides"; return 1
  fi

  # the draw comes LAST: only a change that was ELIGIBLE is ever sampled, so the sample is a fair picture of what the lane lets through, and a change
  # that was refused for another reason is not counted as "sampled" (which would inflate the sample and the failure rate the report shows)
  # vazio → bad-inputs (no draw: an eligible change that cannot be drawn is not granted); falhou/ilegível → bad-inputs
  draw=$(gate_lowrisk_draw "$bead" "$every") || draw=""
  case "$draw" in
    ''|*[!0-9]*) _gate_lr_refuse "bad-inputs" "the bead id gives no draw — an eligible change that cannot be drawn is not granted, normal gate"; return 1 ;;
  esac
  GATE_LR_DRAW="$draw"
  if [ "$draw" = "0" ]; then
    _gate_lr_refuse "sampled" "eligible ($total changed lines, ${GATE_LR_N_PANEL} panel / ${GATE_LR_N_DOC} doc / ${GATE_LR_N_TEST} test file(s)), but this bead's draw is 0 of ${every}: it is in the sample and goes to the reviewer as today"; return 1
  fi

  # The only success path. Everything above returned. THIS list is part of the grant: it is the record of the files that decided it. A list that cannot
  # be produced — or is empty although files were classified — is a lane that could not account for itself, and stays normal.
  # vazio → unclassifiable (a grant that cannot name its files is not a grant); falhou/ilegível → the same
  files_out=$(printf '%s' "$GATE_LR_ALLFILES" | _gate_fastlane_cap_lines 30) || files_out=""
  if [ -z "$files_out" ]; then
    _gate_lr_refuse "unclassifiable" "could not render the list of files that decided the lane — a grant that cannot name its files is not a grant, normal gate"; return 1
  fi
  GATE_LANE_FILES="$files_out"
  GATE_LANE_COUNTS="panel=${GATE_LR_N_PANEL} doc=${GATE_LR_N_DOC} test=${GATE_LR_N_TEST} lines=${total}"
  GATE_LANE_REASON="low-risk lane: ${total} changed line(s) (limit ${cap}) in ${nfiles} file(s) — ${GATE_LR_N_PANEL} internal panel, ${GATE_LR_N_DOC} doc, ${GATE_LR_N_TEST} test; none names money, a message to a customer, a lead or a secret; content scan of the tip, of each commit and of every commit message clean; the panel's added lines make no outside call; ${GATE_FL_TEST_OUT:-no test output}; this bead's draw is ${draw} of ${every}, so it is not in the sample — merged without an LLM reviewer"
  GATE_LANE_REASON_CODE="lowrisk"
  GATE_LANE_DIGEST="$GATE_FL_DIFF_DIGEST"
  GATE_LR_CODE="granted"; GATE_LR_WHY="$GATE_LANE_REASON"
  GATE_LANE="lowrisk"
  return 0
}

# ── the push-time confirmation ──────────────────────────────────────────────────────────────────────────────────

# _gate_lr_revoke <code> <why> — the inert outcome of a failed confirmation: the lane is "normal" afterwards and no fingerprint is left behind for a later call
# to trust. What described the GRANT is cleared with it (the reason, the files, the counts); the failure is in GATE_LANE_CONFIRM_CODE / _WHY, the names the
# dispatcher's revocation handler already reads. GATE_LANE_REASON_CODE is left to the caller (the dispatcher books the revocation). Always returns 0.
_gate_lr_revoke() {
  GATE_LANE="normal"; GATE_LANE_DIGEST=""
  GATE_LANE_REASON=""; GATE_LANE_FILES=""; GATE_LANE_COUNTS=""
  GATE_LANE_CONFIRM_CODE="$1"
  GATE_LANE_CONFIRM_WHY="$2"
  return 0
}

# gate_lowrisk_confirm <git_fn> <base_sha> <head_sha> — asked IMMEDIATELY before the push, with the very commit that is about to be pushed and the main it
# fast-forwards from. The lane was decided minutes ago on the commit the run claimed; the push sends whatever the branch is NOW. Returns 0 only for a clean yes:
# the lane is still on, and the diff that would land is, byte for byte (the fast lane's fingerprint), the diff the decision scanned and ran the tests on — or the
# same change rebased onto a newer main. Everything else returns 1 with GATE_LANE=normal: the tip moved, the content changed, the Mayor threw the switch, a commit
# of the history is no longer eligible, or it could not be read. The caller does NOT turn a no into a FAIL — it re-queues the marker so the normal gate decides.
# Not repeated here: the tests (they ran on the decided diff, and the same bytes are the same tests).
gate_lowrisk_confirm() {
  local git_fn="${1:-}" base="${2:-}" head="${3:-}" decided raw raw_rc=0 cap rig="${GATE_LR_RIG:-}"
  GATE_LANE_CONFIRM_CODE=""; GATE_LANE_CONFIRM_WHY=""
  decided="${GATE_LANE_DIGEST:-}"
  if [ "${GATE_LANE:-normal}" != "lowrisk" ] || [ -z "$decided" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: no low-risk decision with a diff fingerprint is on record in this run"; return 1
  fi
  if [ -z "$git_fn" ] || [ -z "$base" ] || [ -z "$head" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: missing git runner / base / head for the push-time confirmation"; return 1
  fi
  if ! declare -F gate_fastlane_scan >/dev/null 2>&1 || ! declare -F gate_fastlane_path_class >/dev/null 2>&1; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: the fast lane's lib is not loaded, so the diff cannot be re-read"; return 1
  fi
  if _gate_lr_off; then
    _gate_lr_revoke "switched-off" "the low-risk lane was switched off after it was granted: ${GATE_LR_OFF_WHY}"; return 1
  fi

  gate_fastlane_scan "$git_fn" "$base" "$head"
  if [ "${GATE_FL_SCAN_RC:-2}" = "1" ]; then
    # a finding is an answer, not a failure to read: what would land is not what was checked (the decision was a CLEAN scan). Labels only, never the text.
    _gate_lr_revoke "diff-changed" "the low-risk lane was revoked: the diff that would land is not the diff the lane checked (the branch tip moved, or its content changed, after the decision) — and the content scan now rejects it ($(printf '%s' "${GATE_FL_SCAN_OUT:-}" | cut -f1 | sort | uniq -c | awk '{printf "%s%s×%s", (NR>1?", ":""), $2, $1}'))"; return 1
  fi
  if [ -z "${GATE_FL_DIFF_DIGEST:-}" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: the diff that would land could not be read (${GATE_FL_SCAN_OUT:-no detail})"; return 1
  fi
  if [ "$GATE_FL_DIFF_DIGEST" != "$decided" ]; then
    _gate_lr_revoke "diff-changed" "the low-risk lane was revoked: the diff that would land is not the diff the lane checked (the branch tip moved, or its content changed, after the decision) — no scan or test ever ran on it"; return 1
  fi

  # The same bytes mean the same files, added lines and tests. These checks do not lean on that inference: they ask the commit that lands, again, directly —
  # its size, the files of every commit the push would publish, the files of the tip, the panel's added lines. The rig is the decision's own (GATE_LR_RIG);
  # an empty rig classifies nothing as PANEL and so revokes, which is the inert answer.
  # vazio → the documented default; falhou/ilegível → cannot-confirm
  cap=$(_gate_lr_cap "${GATE_LOWRISK_MAX_LINES:-}" 50 1 500) || cap=""
  if [ -z "$cap" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: the line cap (GATE_LOWRISK_MAX_LINES) is not a usable value"; return 1
  fi
  _gate_lr_measure "$git_fn" "$base" "$head"
  if [ "$GATE_LR_M_CODE" != "ok" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: the size of the commit that would land could not be read (${GATE_LR_M_CODE})"; return 1
  fi
  if [ "$GATE_LR_M_TOTAL" -gt "$cap" ]; then
    _gate_lr_revoke "no-longer-eligible" "the low-risk lane was revoked: the commit that would land changes $GATE_LR_M_TOTAL lines, over the limit of $cap"; return 1
  fi
  # vazio → cannot-confirm (the classifier refuses an empty list); falhou/ilegível → cannot-confirm
  raw=$("$git_fn" -c core.quotepath=off diff --raw --no-renames "$base...$head" 2>/dev/null) || raw_rc=$?
  if [ "$raw_rc" != "0" ]; then
    _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: git diff --raw of the commit that would land failed (rc=$raw_rc)"; return 1
  fi
  # the history first: it reuses the classifier, which the tip's own classification below must be the LAST to write
  _gate_lr_history "$git_fn" "$base" "$head" "$rig"
  case "$GATE_LR_H_STATE" in
    ok) ;;
    blocked) _gate_lr_revoke "no-longer-eligible" "the low-risk lane was revoked: the commits that would land are not eligible any more: ${GATE_LR_H_WHY}"; return 1 ;;
    *) _gate_lr_revoke "cannot-confirm" "the low-risk lane was revoked: the commits that would land could not be verified: ${GATE_LR_H_WHY:-no detail}"; return 1 ;;
  esac
  _gate_lr_classify_raw "$raw" "$rig"
  if [ "$GATE_LR_STATE" != "ok" ] || [ -n "$GATE_LR_NEVER_HIT" ] || [ -n "$GATE_LR_POLICY_HIT" ] || [ -n "$GATE_LR_OTHER_HIT" ] || [ -n "$GATE_LR_UNRUNNABLE" ] || [ "$GATE_LR_N_PANEL" -lt 1 ]; then
    _gate_lr_revoke "no-longer-eligible" "the low-risk lane was revoked: the commit that would land is not classifiable as eligible any more"; return 1
  fi
  _gate_lr_content_check "$git_fn" "$base" "$head" "$GATE_LR_PANELFILES"
  if [ "$GATE_LR_CONTENT_RC" != "0" ]; then
    _gate_lr_revoke "no-longer-eligible" "the low-risk lane was revoked: the panel's added lines in the commit that would land are not clean (${GATE_LR_CONTENT_WHY})"; return 1
  fi
  return 0
}

# ── recording ───────────────────────────────────────────────────────────────────────────────────────────────────

# gate_lowrisk_record <city> <marker_id> <bead> <branch> <rig> <would_have_reviewers> <qg_log>
# Writes the lane's own answer on the MARKER (metadata gate.lr_code) and appends ONE `gate_lowrisk` event to the jsonl the report reads: decision (granted |
# sampled | refused), code, reason, bead, rig, marker, branch, changed lines, the draw and the rate, the reviewers a normal run would have used, dry_run (so a
# DRY_RUN=1 sweep stays out of the counts). Observability only: a failed write is logged and never changes the lane. The marker write is READ BACK, because
# "the command ran" is not "the field is there". A count that is not a number is written as null (UNKNOWN), never as a measured 0.
gate_lowrisk_record() {
  local city="$1" marker="$2" bead="$3" branch="$4" rig="$5" would="$6" qg_log="$7" decision back="" lines draw every
  case "$would" in ''|*[!0-9]*) would=null ;; esac
  lines="${GATE_LR_LINES:-}"; case "$lines" in ''|*[!0-9]*) lines=null ;; esac
  draw="${GATE_LR_DRAW:-}"; case "$draw" in ''|*[!0-9]*) draw=null ;; esac
  every="${GATE_LR_EVERY:-}"; case "$every" in ''|*[!0-9]*) every=null ;; esac
  case "${GATE_LR_CODE:-}" in granted) decision=granted ;; sampled) decision=sampled ;; *) decision=refused ;; esac
  if [ -n "$marker" ] && [ -n "${GATE_LR_CODE:-}" ]; then
    bd -C "$city" update "$marker" --set-metadata "gate.lr_code=${GATE_LR_CODE}" -q >/dev/null 2>&1 || true
    # vazio → "" and the warning below; falhou/ilegível → "" and the warning below
    back=$(bd -C "$city" show "$marker" --json 2>/dev/null | jq -r 'if type=="array" then .[0] else . end | .metadata["gate.lr_code"] // ""' 2>/dev/null) || back=""
    if [ "$back" != "${GATE_LR_CODE}" ]; then
      echo "[gate-lowrisk] WARN: code '${GATE_LR_CODE}' NOT confirmed on marker $marker after write (read back: '${back:-unreadable}') — the jsonl event below is still written" >&2
    fi
  fi
  if [ -n "$qg_log" ]; then
    mkdir -p "$(dirname "$qg_log")" 2>/dev/null || true
    jq -c -n \
      --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg decision "$decision" --arg code "${GATE_LR_CODE:-}" --arg why "$(printf '%s' "${GATE_LR_WHY:-}" | tr '\n' ' ' | cut -c1-300)" \
      --arg bead "$bead" --arg rig "${rig:-unknown}" --arg marker "$marker" --arg branch "$branch" \
      --argjson lines "$lines" --argjson draw "$draw" --argjson every "$every" --argjson would "$would" --arg dry_run "${DRY_RUN:-0}" \
      '{ts: $ts, event: "gate_lowrisk", decision: $decision, code: $code, reason: $why, bead: $bead, rig: $rig, marker: $marker, branch: $branch,
        lines: $lines, draw: $draw, every: $every, would_have_reviewers: $would, dry_run: $dry_run}' \
      >> "$qg_log" 2>/dev/null \
      || echo "[gate-lowrisk] WARN: could not append the gate_lowrisk event to $qg_log — the report will under-count this decision" >&2
  fi
  return 0
}
