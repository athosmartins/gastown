#!/usr/bin/env bash
# next-action-coordinator-alert.sh (ga-njj5zk)
#
# Proactive safety net for ga-1ygf6o's next-action:<coordinator> convention:
# a crew that pauses waiting on a Mayor/deacon decision is supposed to write
# next-action:mayor (or next-action:deacon) + a "Pergunta:" comment onto the
# bead BEFORE going quiet. bead_state.py already classifies that bead as
# parked (not executing) and painel_visibilidade.py already renders it — but
# nothing PUSHES the coordinator a notification if they never go looking.
# Root incident: wa-u6ak0 sat 76min this way, found only by an unrelated
# alarm passing nearby (ga-1ygf6o).
#
# Scope deliberately narrow: only the two COORDINATOR_MARKERS targets
# (bead_state.py:329 — "mayor", "deacon"), never next-action:athos (already
# covered by the WA painel's own Sua-vez routing) and never
# next-action:<crew>-constroi (a different concept — build routing, already
# covered by approved-state-reconciler.py).
#
# Detection+alert only: mirrors stale-persistent-daemon-guard.sh's shape
# (file-based JSON seen-ledger keyed by store|bead|target, notify for
# immediate paging + gc mail send for durability across a coordinator's own
# session restart — same reasoning agent-stuck-escalation.sh already uses mail
# for real escalations). ONE alert per bead per episode (ga-ow5rrme): the
# ledger forgets a bead when its label goes, and re-fires only if
# NEXT_ACTION_ALERT_COOLDOWN_S>0. Never labels, never reassigns, never closes
# anything. One exception (ga-eoic236): a TECHNICAL next-action:mayor opens ONE triage
# bead for a dog (escalacao-tecnica.sh) instead of the mail; only the MAIL marks the
# episode as alerted (the "<key>" entry), the triage writes a separate "<key>#triagem"
# stamp and is re-checked every NEXT_ACTION_ALERT_TRIAGEM_RECHECK_S
# (docs/runbooks/escalacao-tecnica.md).
#
# Dedup is FILE-based (SEEN_FILE), not in-process memory — learned from
# wa-khond: an in-memory-only ledger dies on every daemon/order-runner
# restart and produces a re-alert storm on the next tick. Runs as a gc
# order (cooldown trigger, fresh exec each tick), same reasoning as
# stale-persistent-daemon-guard.sh for why this is an order and not a raw
# KeepAlive plist.
set -euo pipefail

CITY_DEFAULT="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
# Same store list as agent-stuck-escalation.sh's ESCALATION_STORES (kept as
# an independent env var so tuning one guard's scan scope never silently
# retunes the other's).
_NEXT_ACTION_ALERT_STORES_CALLER_SET=0
[ -n "${NEXT_ACTION_ALERT_STORES:-}" ] && _NEXT_ACTION_ALERT_STORES_CALLER_SET=1
STORES="${NEXT_ACTION_ALERT_STORES:-/Users/athos/gt/.gascity-gastown-hq /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers}"
BD_BIN="${BD_BIN:-bd}"
GC_BIN="${GC_BIN:-gc}"
NOTIFY_BIN="${NOTIFY_BIN:-notify}"

# ga-wz03iq: derive STORES from the live rig list instead of the static 3
# above — same bug class as ga-3xfndz: a rig added to `gc rig list` since
# this default was written (lexbh, marketing, gastown, deacon) was never
# scanned for an unaddressed next-action:<coordinator>. The sibling
# tests/next-action-coordinator-alert.selftest.sh sets GC_BIN to its own
# fake-gc shim before invoking this script, so this call is hermetic there.
if [ "$_NEXT_ACTION_ALERT_STORES_CALLER_SET" != "1" ]; then
  _naa_rig_stores_lib="${CITY_DEFAULT}/scripts/lib/rig-stores.sh"
  if [ -r "$_naa_rig_stores_lib" ]; then
    . "$_naa_rig_stores_lib"
    if _naa_dyn=$(rig_stores_paths "$GC_BIN"); then
      STORES="$_naa_dyn"
    else
      echo "next-action-coordinator-alert: DEGRADED — gc rig list failed/timed out/returned nothing parseable, using static fallback ($STORES)"
      "$NOTIFY_BIN" -t "Next-action coordinator alert" -p 4 "🚨 gc rig list falhou/vazio — usando lista estatica de fallback, cobertura pode estar incompleta" 2>/dev/null || true
    fi
  fi
fi
STATE_DIR="${GC_PACK_STATE_DIR:-${GC_CITY_RUNTIME_DIR:-$CITY_DEFAULT/.gc/runtime}/packs/maintenance}"
SEEN_FILE="${NEXT_ACTION_ALERT_SEEN_FILE:-$STATE_DIR/next-action-coordinator-alert-seen.json}"
# ga-ow5rrme: ONE alert per bead per episode (the label staying on); 0 = never re-fire (the old 4h re-fire mailed the
# Mayor "Decisão pendente" again and again for beads he already knew about; the bead counts ~400 mails/day to him in all).
# N>0 brings the re-fire back, every N seconds, as an opt-in.
COOLDOWN_SEC="${NEXT_ACTION_ALERT_COOLDOWN_S:-0}"
# ga-eoic236: next-action:mayor TÉCNICO (sem pergunta de produto, sem dano ao vivo, sem janela de motor) vira bead de TRIAGEM para um
# dog (escalacao-tecnica.sh) em vez de mail ao Mayor, que recebia ~400 «Decisão pendente»/dia sem leitor. 0 desliga: volta ao mail de sempre.
TRIAGEM_ON="${NEXT_ACTION_ALERT_TRIAGEM:-1}"
# «Um dog tem a bead» NÃO é «o Mayor foi avisado»: só o MAIL marca o episódio como alertado (a chave que due_for_alert lê). A triagem grava um carimbo à parte («<chave>#triagem»)
# e o alerta fica quieto por TRIAGEM_RECHECK_S (6 h, o ritmo do cooldown do R5); passada a janela o helper é perguntado de novo e decide:
# «aberta» renova o carimbo; velha (> 24 h), teto, esgotada e «não sei» devolvem a bead ao mail do Mayor.
TRIAGEM_RECHECK_S="${NEXT_ACTION_ALERT_TRIAGEM_RECHECK_S:-21600}"
case "$TRIAGEM_RECHECK_S" in ''|*[!0-9]*) TRIAGEM_RECHECK_S=21600 ;; esac   # vazio/torto → 6 h: nunca «não reconsulta mais»
ET_BIN="${NEXT_ACTION_ALERT_ET:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)/escalacao-tecnica.sh}"
MAYOR_ADDR="${MAYOR_ADDR:-mayor}"
DEACON_ADDR="${DEACON_ADDR:-deacon}"
NOW=$(date +%s)

DISABLE_FILE="$STATE_DIR/next-action-coordinator-alert.disabled"
if [ -f "$DISABLE_FILE" ]; then
    echo "next-action-coordinator-alert: disabled via $DISABLE_FILE — skipping"
    exit 0
fi

mkdir -p "$STATE_DIR" 2>/dev/null || true
[ -f "$SEEN_FILE" ] || echo '{}' > "$SEEN_FILE" 2>/dev/null || true
SEEN_JSON=$(cat "$SEEN_FILE" 2>/dev/null || echo '{}')
[ -n "$SEEN_JSON" ] || SEEN_JSON='{}'

# due_for_alert: gate keyed by "<store>|<bead_id>|<target>". True (fire) iff
# never alerted; with the opt-in re-fire (COOLDOWN_SEC>0) also once COOLDOWN_SEC
# has passed since the last one. A bead alerted once stays quiet while its label
# stays; forget_gone ends the episode when the label goes (ga-ow5rrme).
due_for_alert() {
    local key="$1" last
    # vazio (chave ausente) → 0 = nunca alertada, alerta; falhou/ilegível (jq falhou, valor torto) → 0 também: um ledger ilegível recomeça do zero, no máximo 1 alerta a mais, nunca silêncio
    last=$(printf '%s' "$SEEN_JSON" | jq -r --arg k "$key" '.[$k] // 0' 2>/dev/null || echo 0)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    [ "$last" = "0" ] && return 0
    # COOLDOWN 0 (padrão) ou torto (não numérico) → quieto: o estado inerte, nunca uma tempestade
    case "$COOLDOWN_SEC" in ''|*[!0-9]*|0) return 1 ;; esac
    [ $(( NOW - last )) -ge "$COOLDOWN_SEC" ]
}

# forget_gone STORE PRESENT: the episode of a bead ends when its label goes (or the bead leaves the open/in_progress list
# this script reads), so a NEW question on the same bead alerts again. Drops this store's ledger keys that are not in
# PRESENT (newline-separated keys seen WITH the label in this read).
# Only called for a store whose list and label filter were both read fine: vazio (a lista TEM beads e nenhuma leva o rótulo) → apaga as
# chaves da loja; falhou/ilegível (o bd ou o jq falhou, ou a lista inteira veio [] ou não é lista: o '[]' rc 0 pode ser o «unexpected empty results» do Dolt e não diz nada do rótulo) →
# nunca é chamada e o ledger fica como está (erro e lista vazia não são «sem rótulo»), e se o jq do próprio corte falha o ledger segue intacto
forget_gone() {
    local store="$1" present="$2" kept
    kept=$(printf '%s' "$SEEN_JSON" | jq --arg s "$store|" --arg p "$present" \
        '($p | split("\n")) as $keep | with_entries(select((.key | startswith($s) | not) or (.key as $k | $keep | index($k) != null)))' 2>/dev/null) || return 0
    [ -z "$kept" ] || SEEN_JSON="$kept"
}

mark_alerted() {
    local key="$1"
    SEEN_JSON=$(printf '%s' "$SEEN_JSON" | jq --arg k "$key" --argjson n "$NOW" '.[$k] = $n' 2>/dev/null) || true
    [ -n "$SEEN_JSON" ] || SEEN_JSON='{}'
}

# latest_pergunta: the most recent comment whose text starts with
# "Pergunta:" (the convention documented in town-deltas.template.md), or
# empty if the bead has none / is unreadable. Never fabricates content —
# an absent or unreadable comment must surface as an explicit fallback
# string at the call site, never as silence indistinguishable from "read
# fine, no question written" (error and empty must not produce the same
# value).
latest_pergunta() {
    local store="$1" id="$2" json
    json=$("$BD_BIN" -C "$store" show "$id" --json --include-comments 2>/dev/null) || return 1
    [ -n "$json" ] || return 1
    printf '%s' "$json" | jq -r '
        (if type=="array" then .[0] else . end) as $b
        | [$b.comments[]? | select(.text // "" | startswith("Pergunta:"))]
        | last // empty
        | .text // empty' 2>/dev/null
}

# triagem_em_dia KEY — rc0 = a triagem de um dog segura esta bead e a janela de reconsulta não passou: o alerta fica quieto; rc1 = pergunte ao helper.
# vazio (sem carimbo, ou triagem desligada) → rc1; falhou/ilegível (ledger ilegível, valor torto, carimbo no futuro) → rc1 também: no máximo uma consulta a mais, nunca silêncio
triagem_em_dia() {
    local last
    [ "$TRIAGEM_ON" = "1" ] || return 1
    last=$(printf '%s' "$SEEN_JSON" | jq -r --arg k "$1#triagem" '.[$k] // 0' 2>/dev/null || echo 0)
    case "$last" in ''|*[!0-9]*|0) return 1 ;; esac
    [ "$NOW" -ge "$last" ] && [ $(( NOW - last )) -lt "$TRIAGEM_RECHECK_S" ]
}

# triagem_tecnica STORE ID BEADS_JSON — rc0 = o Mayor NÃO precisa do mail: há triagem de dog aberta para a bead (nova ou já existente);
# rc1 = segue o caminho antigo (mail ao Mayor).
# vazio (nenhuma label/metadado que prenda a bead ao Mayor) → técnica, abre a triagem; falhou/ilegível (jq não leu as labels, helper
# ausente) → rc1 sem log, o mail de sempre; o helper dizer teto/velha/esgotada/«não sei», ou o comentário na bead falhar → rc1 COM uma linha de log
# do motivo: o mail de sempre, nunca silêncio.
# ET_PER_ALVO_MAX=1: UMA triagem por episódio. Fechada com o rótulo ainda lá, ela não resolveu e o helper devolve «esgotada» (mail);
# com o padrão 3, até três dogs leriam a mesma pergunta em ~18 h.
triagem_tecnica() {
    local store="$1" id="$2" json="$3" why out rc tid
    [ "$TRIAGEM_ON" = "1" ] && [ -x "$ET_BIN" ] || return 1
    printf '%s' "$json" | jq -e --arg id "$id" '
        [.[] | select(.id == $id)] | first
        | (.status == "open")
          and (((.metadata // {})["athos.acao"]) == null)
          and (((.labels // []) | map(select(. == "aguarda:athos" or . == "impacto:dano-ao-vivo" or . == "needs:engine-window"
                or . == "needs-human" or startswith("next-action:athos") or startswith("pilot:park-reason:")
                or startswith("gate:needs-human:product") or startswith("gate:needs-human:refused") or startswith("gate:needs-human:on-device"))) | length) == 0)' \
        >/dev/null 2>&1 || return 1
    why="$(latest_pergunta "$store" "$id" 2>/dev/null)" || why=""
    out="$(BD="$BD_BIN" ET_CITY="${ET_CITY:-$CITY_DEFAULT}" ET_PER_ALVO_MAX=1 "$ET_BIN" ensure "$store" "$id" next-action "${why:0:600}" 2>/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "next-action-coordinator-alert: triagem de $id não segura a bead (${out:-sem resposta do helper, rc $rc}) — mail ao Mayor"
        return 1
    fi
    tid="${out#* }"
    case "$out" in
        "novo "*)
            "$BD_BIN" -C "$store" comment "$id" "next-action-coordinator-alert (ga-eoic236): next-action:mayor técnico sem dono — abri a triagem $tid para um dog (fecha, redespacha com UM comentário ou fatia). Se ela passar de 24 h aberta, fechar com este rótulo ainda aqui ou não puder ser conferida, o Mayor recebe o mail." \
                >/dev/null 2>&1 || { echo "next-action-coordinator-alert: triagem $tid aberta para $id, mas o comentário na bead falhou — mail ao Mayor"; return 1; } ;;
        "aberta "*) : ;;
        *) echo "next-action-coordinator-alert: triagem de $id não segura a bead (saída inesperada do helper: $out) — mail ao Mayor"; return 1 ;;
    esac
    echo "next-action-coordinator-alert: triagem $tid para $id (next-action:mayor técnico) — sem mail ao Mayor"
    return 0
}

total_found=0
total_alerted=0

for store in $STORES; do
    [ -d "$store" ] || continue
    # ga-njj5zk gate-fix: ONE call per store for both statuses via the
    # comma-separated form, not two separate --status invocations — bd
    # list's own --help warns that repeating -s/--status silently
    # overwrites the previous value, so two calls also halves Dolt round-
    # trips per store per tick (this order runs every 15m across 3 stores).
    beads_json=$("$BD_BIN" -C "$store" list --status open,in_progress --json --limit 0 2>/dev/null) || continue
    [ -n "$beads_json" ] || continue

    present=""; store_ok=1   # keys seen WITH the label in this read; store_ok=0 = the list came back empty/unusable or a label filter could not be read (nothing is forgotten)
    # vazio (a lista da loja tem beads) → store_ok segue 1; falhou/ilegível (a lista inteira é [] ou não é lista: um '[]' rc 0 pode ser o «unexpected empty results» do Dolt, e não diz nada do rótulo) → store_ok=0: o ledger desta loja não é tocado
    printf '%s' "$beads_json" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1 || store_ok=0
    for target in mayor deacon; do
        label="next-action:$target"
        # vazio (nenhuma bead com o rótulo) → segue, e a loja pode esquecer as chaves dela; falhou/ilegível (o jq não leu a lista) → store_ok=0: o ledger desta loja não é tocado
        ids=$(printf '%s' "$beads_json" | jq -r --arg l "$label" \
            '.[] | select((.labels // []) | index($l)) | .id' 2>/dev/null) || { store_ok=0; continue; }
        [ -n "$ids" ] || continue

        while IFS= read -r id; do
            [ -n "$id" ] || continue
            total_found=$((total_found + 1))
            key="$store|$id|$target"
            present="$present$key"$'\n'"$key#triagem"$'\n'   # o carimbo da triagem acompanha o episódio: sai junto com o rótulo
            due_for_alert "$key" || continue

            if [ "$target" = "mayor" ]; then
                triagem_em_dia "$key" && continue
                if triagem_tecnica "$store" "$id" "$beads_json"; then
                    mark_alerted "$key#triagem"; total_alerted=$((total_alerted + 1)); continue   # o carimbo da triagem, NÃO a chave do mail
                fi
            fi

            addr="$MAYOR_ADDR"
            [ "$target" = "deacon" ] && addr="$DEACON_ADDR"

            question=$(latest_pergunta "$store" "$id") || question=""
            if [ -z "$question" ]; then
                question="(nenhum comentário 'Pergunta:' encontrado — abra a bead pra ver o contexto)"
            fi

            subject="Decisão pendente: $id (next-action:$target)"
            # o corpo diz o que o código faz: com o re-disparo desligado (padrão) o alerta é único; ligado, a cadência real
            if [ "$COOLDOWN_SEC" -gt 0 ] 2>/dev/null; then
                cadence="Re-alerta a cada $((COOLDOWN_SEC / 3600))h enquanto o label continuar presente."
            else
                cadence="Alerta único por bead (ga-ow5rrme): só volta a avisar se o label sair e entrar de novo."
            fi
            body="Bead $id está parada esperando sua decisão (next-action:$target).

$question

Store: $store
(next-action-coordinator-alert, ga-njj5zk — rede de segurança; a convenção
pede que quem pausou já tenha gravado a pergunta na bead. $cadence)"

            if command -v "$NOTIFY_BIN" >/dev/null 2>&1; then
                "$NOTIFY_BIN" -t "Decisão pendente" -p 3 \
                    "$id aguarda decisão de $target (próx: $target) — ver mail" \
                    >/dev/null 2>&1 || true
            fi

            # Ledger is marked regardless of mail outcome — notify already
            # fired as the primary immediate channel; mail is best-effort
            # durability on top (same reasoning as agent-stuck-
            # escalation.sh's send_escalation, which does not retry a
            # failed mail send every tick either).
            if timeout 45 "$GC_BIN" mail send "$addr" -s "$subject" -m "$body" >/dev/null 2>&1; then
                echo "next-action-coordinator-alert: alertado $addr para $id ($target)"
                "$BD_BIN" -C "$store" comment "$id" \
                    "next-action-coordinator-alert (ga-njj5zk): alerta proativo enviado a $addr — ver mail." \
                    >/dev/null 2>&1 || true
            else
                echo "next-action-coordinator-alert: WARN — mail send falhou para $id ($target), notify já disparado"
            fi
            mark_alerted "$key"
            total_alerted=$((total_alerted + 1))
        done <<EOF_IDS
$ids
EOF_IDS
    done
    if [ "$store_ok" = 1 ]; then forget_gone "$store" "$present"; fi
done

echo "$SEEN_JSON" > "$SEEN_FILE" 2>/dev/null || true

if [ "$total_found" -gt 0 ]; then
    echo "next-action-coordinator-alert: $total_alerted/$total_found next-action:mayor|deacon bead(s) alerted this pass"
fi
