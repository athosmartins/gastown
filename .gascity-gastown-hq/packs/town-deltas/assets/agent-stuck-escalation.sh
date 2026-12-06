#!/usr/bin/env bash
# agent-stuck-escalation.sh — Camada 2 da hierarquia de escalação autônoma (ga-qw3p.2).
#
# CONTEXTO (épico ga-qw3p):
#   Camada 1 (ga-qw3p.1): roteamento por tópico → crew certo
#   Camada 2 (ESTA):       sem progresso em 30min → Mayor
#   Camada 3 (ga-qw3p.3): Mayor travado → quórum 2-de-3
#   Camada 4 (ga-qw3p.4): quórum falhou → notify 🚨 humano
#
# SINAL DE "TRAVADO" (Athos aprovou o gate original via ga-qw3p.2; ga-hehi
# corrigiu o item 2 — sessão viva nunca provou progresso, ver abaixo):
#   1. updated_at do bead in_progress > STUCK_AGENT_SEC (padrão 1800s/30min)
#   2. E transcript da sessão do assignee CONGELADO (sem escrita há
#      TRANSCRIPT_FRESH_SEC, padrão = STUCK_AGENT_SEC) OU sessão ausente/morta.
#      Transcript AVANÇANDO (escrita recente) SUPRIME a escalação — trabalho
#      longo legítimo (tool calls, streaming) não gera falso-positivo.
#      Ver transcript_is_advancing() abaixo.
#   3. EXCETO se a bead está EM GATE (ga-n937, follow-up do ga-hehi): uma
#      bead em gate:queued/reviewing/passed/merging (ou com um type:quality-
#      gate-marker ABERTO referenciando-a via source-bead:<id>) não tem
#      sessão de builder por design — o builder já terminou e saiu, então o
#      sinal 2 acima cai sempre no ramo "sessão ausente" e escalaria toda
#      vez que a fila do gate passar de STUCK_AGENT_SEC (rotineiro — o
#      próprio gate só considera stall a partir de ~165min). Suprime SEMPRE,
#      exceto gate:needs-fix (ali um fixer DEVE estar trabalhando; travado é
#      stall de verdade). Ver gate_label_present()/bead_has_open_gate_marker().
#   4. EXCETO se o transcript CONGELADO é porque o último turno do assignee
#      é uma AskUserQuestion PENDENTE (wa-y0620, NARROWED por ga-dyf4fb):
#      esse é o único caso que o transcript prova estruturalmente como
#      "aguardando humano" — o mesmo sinal que inflight-reclaim-guard.py's
#      session_awaiting_human_input() (ga-nlaa) já usa. Ação destrutiva
#      (kill/shutdown-dance) nesse caso é dano puro numa sessão sã. Ver
#      session_awaiting_human_input() abaixo.
#
#      Até ga-dyf4fb, end_turn-com-texto-puro (sem tool_use nenhum) TAMBÉM
#      caía neste item — "Sigo parado aguardando o mockup." (oracle-wa,
#      2026-07-20), texto puro sem tool call, era tratado como o MESMO
#      sinal saudável de "perguntou e cedeu o turno". ga-dyf4fb (guia
#      oficial Opus 5.5, redesenho pedido pelo Mayor) achou que essa MESMA
#      forma — end_turn + texto, nada mais — é estruturalmente IDÊNTICA ao
#      que o guia chama de parada indevida (resumo que anuncia o próximo
#      passo sem executar; "sigo com X a não ser que prefira outra coisa";
#      lista de decisões que não bloqueiam nada; parar porque o turno
#      ficou longo ou um marco fechou) — não dá pra distinguir uma da
#      outra só pelo transcript. Esse ramo foi REMOVIDO daqui; ver item 4b
#      abaixo pro que substitui.
#   4b. (ga-dyf4fb) end_turn-com-texto-puro agora passa por
#      classify_frozen_turn() (abaixo) em vez de ser lido como
#      "aguardando humano" por si só:
#        - stop_reason=="refusal" → alerta PRÓPRIO (não é ociosidade nem
#          espera legítima — é problema de PROMPT; nunca manda "continue"
#          por cima). Ver classify_frozen_turn()/o bloco REFUSAL no loop.
#        - texto puro + session_weakly_active_elsewhere() confirma a
#          sessão tocada recentemente NOUTRO front (mesmo transcript, janela
#          mais larga que TRANSCRIPT_FRESH_SEC) → sinal FRACO, log-only,
#          sem resume-nudge nem mail (crew persistente ativo noutra frente,
#          achado original deste bead).
#        - texto puro sem nenhum sinal corroborante → cai na MESMA ladder
#          de retomada que qualquer outro travamento (abaixo, item 8) —
#          nunca mais suprime silenciosamente por conta própria.
#   5. EXCETO se o assignee é uma identidade HUMANA, não um agente (ga-tiwmm):
#      "sessão ausente" é o estado PERMANENTE e ESPERADO pra um humano
#      trabalhando manualmente (e.g. athosmartins@gmail.com) — não é sinal de
#      agente travado. Sem essa exceção, o assignee humano nunca seta
#      live_session_name, então os itens 2-4 acima (todos guardados em `-n
#      "$live_session_name"`) nunca rodam e a execução cai direto na
#      escalação. Concreto: 2026-07-25, três beads de anúncios (wa-6dd0l,
#      wa-utjmz, wa-yevxq) escalaram ao Mayor no limiar de 30min enquanto
#      Athos codava manualmente o dashboard. Ver is_human_assignee() abaixo.
#   6. QUANDO NENHUM dos itens 1-5 suprimiu (a escalação vai disparar do
#      mesmo jeito) MAS o pane confirma um diálogo de permissão aberto
#      (ga-iog1v, AC1+AC2 de ga-q640n): NÃO é uma condição de supressão nova
#      — é a MESMA escalação, só que a mensagem muda de "sem progresso"
#      genérico para BLOQUEADO-EM-PROMPT + comando exato + pane. Motivo:
#      "sem progresso" e "esperando 1 tecla de humano" têm remédios opostos
#      (kill/reclaim vs. responder o prompt), e um pool worker rodou 7h
#      travado num `rm -rf` porque uma regra "ask" sobrepôs o bypass de
#      permissões e as 3 escalações que dispararam nesse intervalo diziam
#      só "sem progresso" — ninguém soube que bastava 1 tecla. Ver
#      pane_shows_permission_prompt() abaixo.
#   7. EXCETO se o transcript CONGELADO é porque o TURNO em si é longo, não
#      porque o agente morreu (ga-0xmxt): max-effort thinking / um subagente
#      ativo podem rodar 30min+ como uma unidade só antes do CLI sequer
#      flush-ar uma escrita no transcript — medido ao vivo: uma sessão real
#      mostrou "Wandering… (33m 18s · ↓ 138.6k tokens)" ainda em andamento,
#      já passando o limiar antigo de 1800s. "Pensando há 30min" e "morto há
#      30min" viravam o MESMO sinal, e a própria escalação recomendava
#      kill/shutdown-dance — descartando o raciocínio e o contexto já
#      carregados de um agente vivo. Dois sinais observáveis de FORA, sem
#      depender de escrita no transcript: (a) o pane mostra uma tool call em
#      execução ("Running N shell command(s)…", presente + reticências —
#      distinto de "Ran N shell commands", o resumo passado que todo turno
#      JÁ CONCLUÍDO também deixa no scrollback); (b) o contador de tokens do
#      próprio CLI ("↓ NNk tokens") MUDOU desde a última amostra — subiu OU
#      desceu (gate fix-attempt-2: um reset de contexto ou uma troca pra um
#      contador de SUBAGENTE — ex. "Explore … ↓140.3k tokens" — pode
#      legitimamente BAIXAR o valor lido; queda também é vida, só a IGUALDADE
#      exata prova pane congelado) — ou é a primeira vez que este bead é
#      visto travado (amostra "não-provada" nunca vira veredito de morto,
#      mesma lógica tri-state de transcript_is_advancing() acima). Comparar
#      VALORES em vez de casar texto é o que torna (b) auto-corretivo contra
#      um pane congelado num crash: o número fica EXATAMENTE igual entre
#      amostras, então para de suprimir depois de UMA passada de graça e
#      volta a escalar normalmente — nunca um blind spot permanente. Limiar
#      padrão também subiu de 1800s pra 3600s (mesma medição) como defesa em
#      profundidade, não como o fix em si. Ver
#      pane_shows_active_child_process()/tokens_rising_or_first_sample()
#      abaixo.
#
#   8. RETOMADA AUTOMÁTICA ANTES DE ESCALAR (ga-nrkh92, Athos aprovou
#      2026-08-15: "a cidade deve ACORDAR SOZINHA e avisar depois"): quando
#      TODAS as camadas 1-7 acima confirmam travamento genérico real (não
#      BLOQUEADO-EM-PROMPT — esse caso continua só mail, ver item 6) E há
#      uma sessão viva pra acordar, o daemon NÃO manda mail direto mais —
#      primeiro tenta retomar pelo canal interativo (gc session nudge + tmux
#      send-keys direto no pane, texto e Enter em chamadas separadas — ver
#      send_idle_resume()), registra o estado em RESUMEDIR, e só escala
#      (mail+notify, via o MESMO send_escalation() de sempre) se
#      RESUME_GRACE_SEC se passar SEM o transcript voltar a avançar. Uma
#      sessão genuinamente ausente (sem pane pra acordar) continua indo
#      direto pra escalação, sem essa etapa — comportamento inalterado.
#      Dois cuidados adicionais, medidos ao vivo pelo Mayor no incidente que
#      originou este bead (3 crews nomeadas paradas 7-13h numa noite):
#        (b) NÃO usa %cpu do `ps` pra decidir se está realmente ocioso — é
#            média da vida do processo, não discrimina. Usa TIME acumulado,
#            amostrado 2x com IDLE_CPU_SAMPLE_SEC de intervalo (delta==0 =
#            ocioso confirmado). Ver pane_truly_idle()/pane_cpu_time_secs().
#        (f) Um bead pode declarar metadata "gc.active_window"="HH:MM-HH:MM"
#            (tolera virada de meia-noite) — fora dessa janela, ociosidade é
#            ESPERADA e correta; o daemon não retoma nem escala. Sem essa
#            metadata (o default hoje), a janela nunca se aplica. Ver
#            now_outside_active_window().
#      Ao escalar por falta de resposta, a mensagem prova "trabalho único
#      em risco" via `git cherry origin/main HEAD` (patch-id), NUNCA via
#      ref-não-mergeada — uma branch pode parecer não-mergeada e ainda assim
#      ter todo o conteúdo em main por outro commit/fatia (medido ao vivo no
#      próprio dia deste bead, wa-x92yd). Ver has_unique_work() (critério e).
#
#      (ga-dyf4fb, redesign ponto 2 — "TETO de 2-3 retomadas por episódio;
#      estourou => escala pro Mayor com o último texto do agente"): antes
#      deste bead a ladder acima era SEMPRE uma única tentativa (grace
#      esgotado sem resposta → escala direto). Agora manda até
#      RESUME_MAX_ATTEMPTS (padrão 3) retomadas — cada uma com sua própria
#      janela RESUME_GRACE_SEC — antes de escalar; a escalação final cita
#      quantas tentativas e o último texto do agente (quando disponível).
#      Contagem gravada na 3ª linha de RESUMEDIR/<bead-id> (um arquivo de
#      2 linhas pré-existente — legado ou reatribuição — é tratado como já
#      no teto, preservando o comportamento de retomada única de quem já
#      tinha esse estado).
#
# ANTI-SPAM: uma escalação por bead por janela COOLDOWN_SEC (padrão 3h).
#   Per-bead state: .gc/state/agent-stuck-escalation/<bead-id>
#   Per-bead resume state (ga-nrkh92): .gc/state/agent-idle-resume/<bead-id>
#     (linha 1 = epoch do último nudge de retomada enviado)
#   Quando bead sai do in_progress (fecha ou avança) → GC limpa o estado dele.
#
# Launchd: com.gascity.agent-stuck-escalation (StartInterval 300)
# Log: .gc/logs/agent-stuck-escalation.log
# Kill-switch: .gc/state/agent-stuck-escalation.disabled
# DRY_RUN=1: log/notify apenas, sem mail ao Mayor nem retomada real via tmux
#   (selftest/supervised — send_idle_resume() ainda loga a tentativa)

set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
GC="${GC:-gc}"
BD="${BD:-bd}"
NOTIFY="${NOTIFY_BIN:-notify}"
TMUX="${TMUX_BIN:-tmux}"     # ga-nrkh92: retomada interativa (send_idle_resume)
GIT="${GIT_BIN:-git}"        # ga-nrkh92: prova de trabalho único (has_unique_work)
LOG_DIR="$CITY/.gc/logs"
LOG="$LOG_DIR/agent-stuck-escalation.log"
STATE_DIR="$CITY/.gc/state"
ESCDIR="$STATE_DIR/agent-stuck-escalation"
TOKDIR="$STATE_DIR/agent-stuck-escalation-tokens"  # ga-0xmxt: per-bead last-seen token count
RESUMEDIR="$STATE_DIR/agent-idle-resume"  # ga-nrkh92: per-bead last-resume-nudge timestamp

STUCK_AGENT_SEC="${STUCK_AGENT_SEC:-3600}"   # 60min sem update → travado (ga-0xmxt: subiu de 1800s — medido ao vivo um turno de max-effort em 33m18s e ainda rodando, 1800s dava zero margem)
COOLDOWN_SEC="${COOLDOWN_SEC:-10800}"        # 3h antes de re-escalar o mesmo bead
TRANSCRIPT_FRESH_SEC="${TRANSCRIPT_FRESH_SEC:-$STUCK_AGENT_SEC}"  # ga-hehi: transcript escrito há menos disso = avançando
RESUME_GRACE_SEC="${RESUME_GRACE_SEC:-900}"  # ga-nrkh92: prazo após o nudge de retomada, antes de escalar por falta de resposta (~3 ciclos de StartInterval)
RESUME_MAX_ATTEMPTS="${RESUME_MAX_ATTEMPTS:-3}"  # ga-dyf4fb: teto de retomadas por episódio antes de escalar (redesenho Opus 5.5, ponto 2) — um registro de retomada LEGADO/externo (sem contagem, 2 linhas) é tratado como já-no-teto, preservando o comportamento de retomada única pré-existente para quem já tinha um estado gravado
IDLE_CPU_SAMPLE_SEC="${IDLE_CPU_SAMPLE_SEC:-5}"  # ga-nrkh92: intervalo entre as 2 amostras de TIME acumulado do pane (pane_truly_idle)
CREW_ELSEWHERE_ACTIVE_SEC="${CREW_ELSEWHERE_ACTIVE_SEC:-$(( ${TRANSCRIPT_FRESH_SEC:-3600} * 2 ))}"  # ga-dyf4fb: janela (deliberadamente MAIOR que TRANSCRIPT_FRESH_SEC) pra detectar "crew tocou a sessão recentemente, só não neste bead" — ver session_weakly_active_elsewhere()
# ga-dyf4fb (Mayor, 25/09): crews com sessão AGENDADA — nascem uma sessão nova por touchpoint e não
# há sessão viva entre um e outro, então "bead in_progress sem escrita, sem sessão" é o estado
# NORMAL da noite toda, não travamento. Lista DECLARADA de "assignee=rótulo-do-horário" separados
# por espaço (rótulo sem espaços; só o nome antes do "=" é comparado, o resto vai literal pro log).
# `-` e não `:-` de propósito: SCHEDULED_CREWS="" explícito DESLIGA a isenção em vez de cair
# silenciosamente no padrão. Fonte de verdade do horário = os plists com.whatsapp.peter-morning/
# peter-evening (07:00/19:00, Weekday 1-5) + wa-14p4c; esta cópia só alimenta o texto do log — se
# divergir, o erro é cosmético (a supressão é limitada por SCHEDULED_CREW_MAX_GAP_SEC abaixo).
SCHEDULED_CREWS="${SCHEDULED_CREWS-peter-wa=07:00/19:00(seg-sex)}"
# Teto da isenção: um bead de crew agendada mais velho que isto sobreviveu a um ciclo INTEIRO de
# touchpoints (o maior vão é sex 19:00 → seg 07:00 = 60h), então é órfão de verdade e volta a
# escalar. 72h = o vão do fim de semana + folga.
SCHEDULED_CREW_MAX_GAP_SEC="${SCHEDULED_CREW_MAX_GAP_SEC:-259200}"
MAYOR_ADDR="${MAYOR_ADDR:-mayor}"
DRY_RUN="${DRY_RUN:-0}"
# Bead stores to scan (space-separated paths; HQ must be .gascity-gastown-hq, NOT the gt root)
_ESCALATION_STORES_CALLER_SET=0
[ -n "${ESCALATION_STORES:-}" ] && _ESCALATION_STORES_CALLER_SET=1
ESCALATION_STORES="${ESCALATION_STORES:-/Users/athos/gt/.gascity-gastown-hq /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers}"

# ── Escalation router (Layer 1, ga-qw3p.1) ───────────────────────────────────
# Source in library mode to get classify/route functions. Fail-open: if the
# router is absent, all escalations fall back to Mayor (zero regression).
_ROUTER="${CITY}/packs/town-deltas/assets/escalation-router.sh"
_ROUTER_AVAILABLE=0
if [ -f "$_ROUTER" ] && [ -r "$_ROUTER" ]; then
    # shellcheck source=/dev/null
    ESCALATION_CITY="$CITY" . "$_ROUTER" --lib 2>/dev/null && _ROUTER_AVAILABLE=1
fi

# Types to skip — utility/infrastructure beads, not work items
SKIP_TYPES="warrant sling wisp"

mkdir -p "$LOG_DIR" "$STATE_DIR" "$ESCDIR" "$TOKDIR" "$RESUMEDIR"

if [ "$DRY_RUN" != "1" ]; then
    exec >> "$LOG" 2>&1
fi

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [agent-stuck] $*"; }

# ga-wz03iq: derive ESCALATION_STORES from the live rig list instead of the
# static 3 above — same bug class as ga-3xfndz: a rig added to `gc rig list`
# since this default was written (lexbh, marketing, gastown, deacon) was never
# scanned for stuck agents. This file has no inline --selftest CLI flag — its
# sibling agent-stuck-escalation.selftest.sh instead runs the real script as a
# subprocess with GC="$SHIM/gc" already set in the environment, so this call
# is hermetic by construction there (routes through the shim, not production).
if [ "$_ESCALATION_STORES_CALLER_SET" != "1" ]; then
  _esc_rig_stores_lib="${CITY}/scripts/lib/rig-stores.sh"
  if [ -r "$_esc_rig_stores_lib" ]; then
    . "$_esc_rig_stores_lib"
    if _esc_dyn=$(rig_stores_paths "$GC"); then
      ESCALATION_STORES="$_esc_dyn"
    else
      log "DEGRADED escalation-stores: gc rig list failed/timed out/returned nothing parseable — using static fallback ($ESCALATION_STORES)."
      "$NOTIFY" -t "Agent Stuck Escalation" -p 4 "🚨 gc rig list falhou/vazio — usando lista estatica de fallback, cobertura pode estar incompleta" 2>/dev/null || true
    fi
  fi
fi

# transcript_is_advancing (ga-hehi; tri-state hardened by ga-4tmc): a live
# session is NOT proof of progress — `gc session list` shows "active"
# whether the agent is busy or genuinely wedged (same finding that shaped
# crew-hang-detector.sh). The real progress signal is the session's
# transcript .jsonl file: it grows on every tool call / message boundary
# while real work happens, and stays byte-still when the agent is truly hung.
#
# TRI-STATE return — not a style choice, a fix. `gc session logs <sess>
# --tail 1 --json` FAILS for crew/dog sessions ("no session file found")
# while still printing a well-formed JSON error envelope ({"ok":false,...}).
# The original boolean version of this function read
# `d.get("transcript_path") or ""` the same way for THAT envelope as for a
# genuine "no transcript" answer — collapsing "the query failed" and "the
# query succeeded with an empty result" into one value (ga-p5q3 root class).
# That turned a command FAILURE into a CONFIRMED-FROZEN verdict and
# escalated kill recommendations against agents nobody actually checked
# (ga-4tmc: thies-wa-gam257 + 3 dog beads, all alive and working).
#
#   0 = ADVANCING — envelope ok:true, transcript_path resolved, file fresh
#   1 = FROZEN    — envelope ok:true, but no path / missing file / stale
#                    mtime: the query SUCCEEDED and found no live progress
#   2 = UNKNOWN   — envelope ok:false, unparseable, or no response at all:
#                    the query itself failed, so nothing was proven either
#                    way. Callers MUST treat this the same as ADVANCING for
#                    escalation purposes (never escalate on an unproven
#                    state) while logging it as distinct from a confirmed
#                    freeze — UNKNOWN must skip, never silently act as if it
#                    were empty.
transcript_is_advancing() {
    local sess="$1" logs_json ok tpath mtime age
    logs_json="$(timeout 15 "$GC" session logs "$sess" --tail 1 --json 2>/dev/null || true)"
    [ -z "$logs_json" ] && return 2
    ok="$(printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print("true" if d.get("ok") else "false")
except Exception:
    print("false")
' 2>/dev/null)"
    [ "$ok" = "true" ] || return 2
    tpath="$(printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get("transcript_path") or "")
except Exception:
    print("")
' 2>/dev/null)"
    [ -z "$tpath" ] && return 1
    [ -f "$tpath" ] || return 1
    mtime="$(stat -f %m "$tpath" 2>/dev/null || stat -c %Y "$tpath" 2>/dev/null || echo "")"
    [ -z "$mtime" ] && return 1
    age=$(( now - mtime ))
    [ "$age" -lt "$TRANSCRIPT_FRESH_SEC" ] && return 0
    return 1
}

# session_exists_via_peek (ga-5o2mj6): a THIRD, structurally-independent
# read, used only as a tie-breaker when BOTH the batch `gc session list`
# scan and the direct `gc session logs` probe (transcript_is_advancing)
# already came back empty-handed for the same assignee. `gc session peek`
# resolves against the live pane/process directly rather than whatever
# enumeration/transcript-path resolution the other two draw on — it is
# literally the same check this script's own escalation mail already tells
# a human to run BY HAND as step 1 before trusting an "ausente" verdict
# (see the mail body below: "gc session peek ... — confirme se realmente
# travado"). Returns 0 only on an affirmative ok:true (peek resolved
# SOMETHING for this name); 1 on any failure/timeout/unparseable response —
# fails toward "still can't tell", never toward "confirmed alive" on a
# parse error.
session_exists_via_peek() {
    local sess="$1" out ok
    out="$(timeout 15 "$GC" session peek "$sess" --lines 1 --json 2>/dev/null || true)"
    [ -z "$out" ] && return 1
    ok="$(printf '%s' "$out" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print("true" if d.get("ok") else "false")
except Exception:
    print("false")
' 2>/dev/null)"
    [ "$ok" = "true" ]
}

# session_awaiting_human_input (wa-y0620; NARROWED by ga-dyf4fb): distinguishes
# case (a) WEDGED real (transcript frozen, agent mid-tool-call or genuinely
# dead) from case (b) AGUARDANDO-HUMANO (transcript frozen because the agent
# correctly ceded its turn and is waiting for the next human/orchestrator
# message). Both produce an IDENTICAL frozen-transcript signal.
#
# ga-dyf4fb narrowed this function's "yes" verdict to ONLY the
# unambiguous-by-construction shape: the trailing block IS the
# AskUserQuestion tool_use (same ga-nlaa signal inflight-reclaim-guard.py
# detects via pane-text match, read here structurally instead — can't
# false-match on the string "AskUserQuestion" in unrelated prose, can't
# false-miss on terminal rendering).
#
# Before ga-dyf4fb, plain end_turn-with-text (no tool_use at all — Mayor's
# own example: oracle-wa's last line was literally "Sigo parado aguardando
# o mockup.", a declarative sentence, no tool call) ALSO returned "yes"
# here. That branch is gone: it is the SAME transcript shape the Opus 5.5
# guide names as improper early-stopping (a summary that announces the
# next step without executing it; "I'll proceed with X unless you'd rather
# something else"; a list of decisions that don't actually block anything;
# stopping because the turn got long or a milestone closed) — collapsing
# both into one "awaiting human" verdict silently suppressed exactly the
# cases this bead exists to catch. The transcript alone cannot tell a
# legitimate cede-the-turn apart from an improper early stop — both are
# `end_turn` + trailing text, full stop — so this function no longer
# guesses at that distinction. See classify_frozen_turn() below for how
# the main loop now resolves plain end_turn-with-text instead: via honest
# OUTSIDE signals (a bead label declaring next-action:*, already checked
# earlier in the loop; session_weakly_active_elsewhere()), never via
# keyword/question-mark matching on the text itself.
#
# FAIL-OPEN toward escalating (return 1/not-awaiting), unchanged: this
# check only carves out a suppression exception, so any read/parse failure
# must fall through to the existing frozen-transcript escalation rather
# than silently grow into a new blanket suppression whenever `gc session
# logs` flakes.
#
#   0 = AWAITING-HUMAN — trailing block is the AskUserQuestion tool_use.
#   1 = NOT CONFIRMED  — anything else: mid-tool-call (other tool), plain
#       end_turn text (now handled by classify_frozen_turn(), not here),
#       last entry is a user/tool_result, unparseable, or the query failed.
session_awaiting_human_input() {
    local sess="$1" logs_json verdict
    logs_json="$(timeout 15 "$GC" session logs "$sess" --tail 5 --json 2>/dev/null || true)"
    [ -z "$logs_json" ] && return 1
    verdict="$(printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    if not d.get("ok"):
        print("no"); sys.exit(0)
    entries = [e for e in (d.get("entries") or []) if e.get("type") in ("assistant", "user")]
    if not entries:
        print("no"); sys.exit(0)
    last = entries[-1]
    if last.get("type") != "assistant":
        print("no"); sys.exit(0)
    stop_reason = (last.get("message") or {}).get("stop_reason")
    blocks = last.get("blocks") or []
    lb = blocks[-1] if blocks else {}
    lb_type = lb.get("type")
    if stop_reason == "tool_use" and lb_type == "tool_use" and lb.get("name") == "AskUserQuestion":
        print("yes")
    else:
        print("no")
except Exception:
    print("no")
' 2>/dev/null)"
    [ "$verdict" = "yes" ] && return 0
    return 1
}

# classify_frozen_turn (ga-dyf4fb): fills the gap session_awaiting_human_input()
# left when its end_turn-with-text branch was removed above. Prints one line
# "KIND|CATEGORY|TEXT" (pipe-delimited; CATEGORY/TEXT are sanitized so they
# can't contain a stray "|" or newline and break the split):
#
#   KIND=REFUSAL — stop_reason=="refusal": the model's own classifier
#     declined to continue (see town-deltas.template.md's Opus 5.5 guidance:
#     "trate stop_reason == 'refusal'"). This is a PROMPT problem, not an
#     idle agent — the main loop below gives it its own alert, never a
#     resume-nudge (retrying the exact same request just repeats the
#     refusal) and never a generic "ocioso" escalation.
#   KIND=TEXT    — end_turn, trailing block is plain text (or no blocks):
#     the ambiguous shape this bead is about. Structurally IDENTICAL
#     whether the agent legitimately ceded the turn (wa-y0620's own
#     example) or stopped early without real cause (the 4 patterns from
#     the guide) — nothing in stop_reason/blocks distinguishes them. The
#     main loop resolves the ambiguity via signals OUTSIDE the transcript
#     text (a bead's next-action:* label, already checked earlier in the
#     loop via human_turn_label_present(); session_weakly_active_elsewhere()
#     below), never by matching words in TEXT.
#   KIND=OTHER   — anything else (mid a non-Ask tool_use, last entry is a
#     tool_result, unparseable, or the query failed outright): the
#     pre-existing "not awaiting human" shape, unchanged — falls straight
#     into the existing resume-then-escalate ladder exactly as before this
#     bead.
#
# CATEGORY (REFUSAL only, best-effort): this repo has no confirmed live
# sample of a refusal transcript's exact JSON shape at the time of writing
# — checks a couple of plausible field names (stop_reason_detail.category,
# refusal_category) and prints "desconhecida" if neither matches, rather
# than guessing wrong or crashing. A missing/wrong category never blocks
# the alert itself (see the main loop) — only the label inside it.
#
# TEXT (TEXT/REFUSAL only): the last assistant text block(s), concatenated,
# truncated to 400 chars.
#
# Fails toward KIND=OTHER on any parse/query failure — same fail-open
# direction as session_awaiting_human_input(): never invent a suppression
# or a refusal alert out of an unproven state.
classify_frozen_turn() {
    local sess="$1" logs_json
    logs_json="$(timeout 15 "$GC" session logs "$sess" --tail 5 --json 2>/dev/null || true)"
    [ -z "$logs_json" ] && { printf 'OTHER||'; return 0; }
    printf '%s' "$logs_json" | python3 -c '
import json, sys

def clean(s, limit=400):
    s = (s or "").replace("|", "_").replace("\n", " ").strip()
    if len(s) > limit:
        s = s[:limit] + "…"
    return s

try:
    d = json.load(sys.stdin)
    if not d.get("ok"):
        print("OTHER||"); sys.exit(0)
    entries = [e for e in (d.get("entries") or []) if e.get("type") in ("assistant", "user")]
    if not entries:
        print("OTHER||"); sys.exit(0)
    last = entries[-1]
    if last.get("type") != "assistant":
        print("OTHER||"); sys.exit(0)
    msg = last.get("message") or {}
    stop_reason = msg.get("stop_reason")
    blocks = last.get("blocks") or []
    lb = blocks[-1] if blocks else {}
    lb_type = lb.get("type")
    text = " ".join(b.get("text", "") for b in blocks if b.get("type") == "text")

    if stop_reason == "refusal":
        detail = msg.get("stop_reason_detail") or {}
        category = detail.get("category") or msg.get("refusal_category") or "desconhecida"
        print("REFUSAL|%s|%s" % (clean(category, 80), clean(text)))
    elif stop_reason == "end_turn" and lb_type != "tool_use":
        print("TEXT||%s" % clean(text))
    else:
        print("OTHER||")
except Exception:
    print("OTHER||")
' 2>/dev/null || printf 'OTHER||'
}

# session_weakly_active_elsewhere (ga-dyf4fb, redesign point 5 — "crews
# persistentes: rebaixar 'agente ocioso' pra 'bead sem progresso, assignee
# ativo noutra frente' quando a sessão tem atividade recente"): a crew
# session is ONE continuous transcript across every bead it touches, so a
# write about a DIFFERENT bead still bumps the SAME file's mtime
# transcript_is_advancing() already resolved. This deliberately re-checks
# that same mtime against a WIDER, separately-configurable window
# (CREW_ELSEWHERE_ACTIVE_SEC, default 2x TRANSCRIPT_FRESH_SEC) — a caller
# only reaches this once transcript_is_advancing() already returned frozen
# against the NARROWER TRANSCRIPT_FRESH_SEC window, so
# CREW_ELSEWHERE_ACTIVE_SEC must be strictly larger for this to ever fire;
# it cannot ever contradict transcript_is_advancing(), only add a weaker,
# longer-range reading on top of an already-frozen verdict.
#
# A positive here DOWNGRADES the response to a log-only weak signal in the
# main loop — no resume nudge (would interrupt whatever the crew is
# actually doing on the other front), no mail (per the redesign: "sinal
# bem mais fraco, talvez nem precise de ação do Mayor").
#
#   0 = weakly active elsewhere (mtime age within CREW_ELSEWHERE_ACTIVE_SEC)
#   1 = not confirmed (no session, query failed, or genuinely stale too)
session_weakly_active_elsewhere() {
    local sess="$1" logs_json ok tpath mtime age
    logs_json="$(timeout 15 "$GC" session logs "$sess" --tail 1 --json 2>/dev/null || true)"
    [ -z "$logs_json" ] && return 1
    ok="$(printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print("true" if d.get("ok") else "false")
except Exception:
    print("false")
' 2>/dev/null)"
    [ "$ok" = "true" ] || return 1
    tpath="$(printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get("transcript_path") or "")
except Exception:
    print("")
' 2>/dev/null)"
    [ -z "$tpath" ] && return 1
    [ -f "$tpath" ] || return 1
    mtime="$(stat -f %m "$tpath" 2>/dev/null || stat -c %Y "$tpath" 2>/dev/null || echo "")"
    [ -z "$mtime" ] && return 1
    age=$(( now - mtime ))
    [ "$age" -lt "$CREW_ELSEWHERE_ACTIVE_SEC" ] && return 0
    return 1
}

# resolve_live_session_name (ga-mq7hd): a SEGUNDA tentativa, independente, de
# achar o nome de sessão gawisp-qualificado de $1, usada só quando o scan em
# lote (`gc session list` no topo do script, $ACTIVE_SESSIONS) já não achou
# nem match exato nem prefix-match gawisp pra este assignee. Esse snapshot é
# capturado UMA VEZ, no início da passada, e pode ficar atrás da realidade
# logo após um respawn/reboot — a sessão qualificada (ex.
# "mila-wa-gawispc0m7p7") registra momentos depois do scan em lote já ter
# rodado, então o MESMO prefix-match que a pegaria (linha ~1483) não acha
# nada. Sem isto, todo fallback mais profundo (transcript_is_advancing,
# session_exists_via_peek) reconsulta com o alias CRU e falha pelo MESMO
# motivo — nome não bate, não é sessão morta — então "não-encontrada" fica
# de pé só com informação velha (ga-mq7hd: 2 falsos AUSENTE ao vivo no mesmo
# lote, distintos do que ga-v6ols já cobre).
#
# É deliberadamente MAIS RESOLUÇÃO, não mais SUPRESSÃO: repete a mesma
# lógica de `gc session list` + prefix-match usada no topo do script, mas
# fresca, no momento em que ESTE bead específico está sendo avaliado — sem
# depender do que o scan em lote inicial perdeu. Uma reconsulta vazia ou que
# falhe aqui NÃO é evidência de ausência; só significa que esta segunda
# tentativa foi inconclusiva, então quem chama deve tratar "não achou" desta
# função exatamente como o caminho pré-existente "não-encontrada" (cai pros
# fallbacks de alias cru já existentes, inalterados — AC1/AC4 de ga-v6ols),
# nunca como confirmação mais forte de morte.
#
# Ecoa o nome qualificado resolvido no stdout e retorna 0 se um match exato
# OU prefix fresco for achado; retorna 1 (sem stdout) se não achar OU se a
# consulta/parse falhar — as duas coisas são deliberadamente não distinguidas
# aqui, porque o comportamento correto de quem chama é idêntico nos dois
# casos (seguir pros fallbacks de alias cru, inalterados).
resolve_live_session_name() {
    local assignee="$1" raw tmp fresh_sessions base_tmpl match
    raw="$(timeout 20 "$GC" session list --json 2>/dev/null)"
    [ -z "$raw" ] && return 1
    tmp="$(mktemp)"
    printf '%s' "$raw" > "$tmp"
    fresh_sessions="$(python3 - "$tmp" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1]) as fh:
        raw = fh.read()
    data = json.loads(raw)
    for s in (data.get("sessions") or []):
        if s.get("state") == "active":
            for field in ("session_name", "name", "alias", "id"):
                v = s.get(field) or ""
                if v:
                    print(v)
except Exception:
    sys.exit(1)
PY
)"
    rm -f "$tmp"
    [ -z "$fresh_sessions" ] && return 1
    if printf '%s\n' "$fresh_sessions" | grep -x "$assignee" >/dev/null; then
        printf '%s' "$assignee"
        return 0
    fi
    base_tmpl="${assignee%%-gawisp*}"
    match="$(printf '%s\n' "$fresh_sessions" | grep "^${base_tmpl}" | head -1)"
    if [ -n "$match" ]; then
        printf '%s' "$match"
        return 0
    fi
    return 1
}

# pane_shows_permission_prompt (ga-iog1v / AC1 de ga-q640n): a MESMA situação
# de transcript CONGELADO cobre dois casos que session_awaiting_human_input()
# acima não distingue: (a) turno terminou LIMPO (end_turn sem tool pendente,
# ou AskUserQuestion) — já suprimido acima — versus (b) turno terminou num
# tool_use PENDENTE (Bash, Write, etc.) que nunca recebeu tool_result porque
# a CLI está bloqueada num diálogo de confirmação de permissão. (b) hoje cai
# em "NOT CONFIRMED" em session_awaiting_human_input() e escala pelo caminho
# genérico abaixo — o que já FUNCIONA (ga-q640n escalou 3x) mas com uma
# mensagem que não diz a causa, então ninguém agiu por 7 horas.
#
# Lê o PANE RENDERIZADO (não o transcript JSONL — o prompt é chrome de UI da
# CLI, nunca escrito na conversa) via `gc session peek`, procurando a
# assinatura textual estável do diálogo real: "Do you want to proceed?" /
# "requires confirmation". Restringe o grep às ÚLTIMAS linhas do peek (não
# o bloco todo) porque um diálogo REALMENTE aberto e bloqueando é sempre a
# última coisa renderizada (é onde o cursor espera) — texto antigo no
# scrollback que por acaso cite essas frases (ex.: um agente discutindo
# este próprio bug) não fica preso perto do fim quando o transcript está
# congelado há >=TRANSCRIPT_FRESH_SEC.
#
# FAIL-CLOSED de propósito (direção oposta aos outros checks deste arquivo):
# peek ausente/ilegível NUNCA vira "prompt confirmado" — na pior hipótese só
# perde a mensagem diferenciada e cai no caminho genérico que já escalava
# antes desta mudança (nunca suprime, nunca inventa uma escalação nova).
#
#   0 = CONFIRMADO — diálogo de permissão aberto (match estável no final do pane)
#   1 = não confirmado (peek falhou, vazio, ou sem match)
pane_shows_permission_prompt() {
    local sess="$1" peek_out tail_out
    peek_out="$(timeout 15 "$GC" session peek "$sess" --lines 40 2>/dev/null || true)"
    [ -z "$peek_out" ] && return 1
    tail_out="$(printf '%s\n' "$peek_out" | tail -12)"
    printf '%s' "$tail_out" | grep -E 'Do you want to proceed\?|requires confirmation' >/dev/null
}

# permission_prompt_blocked_command (ga-iog1v / AC2 de ga-q640n): quando
# pane_shows_permission_prompt() confirma o diálogo, busca no MESMO envelope
# que transcript_is_advancing() já consulta (`gc session logs --tail 1
# --json`) o nome da tool + comando do tool_use pendente, pra a mensagem de
# escalação citar o comando EXATO em vez de só dizer "travado". Saída vazia
# em qualquer falha de parse — fail-open pra uma mensagem menos informativa,
# nunca pra um comando fabricado.
permission_prompt_blocked_command() {
    local sess="$1" logs_json
    logs_json="$(timeout 15 "$GC" session logs "$sess" --tail 1 --json 2>/dev/null || true)"
    [ -z "$logs_json" ] && return 1
    printf '%s' "$logs_json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    if not d.get("ok"):
        sys.exit(1)
    entries = [e for e in (d.get("entries") or []) if e.get("type") == "assistant"]
    if not entries:
        sys.exit(1)
    blocks = entries[-1].get("blocks") or []
    lb = blocks[-1] if blocks else {}
    if lb.get("type") != "tool_use":
        sys.exit(1)
    name = lb.get("name") or "?"
    inp = lb.get("input") or {}
    cmd = inp.get("command") or inp.get("cmd") or json.dumps(inp)[:200]
    print("%s: %s" % (name, cmd))
except Exception:
    sys.exit(1)
' 2>/dev/null
}

# pane_shows_active_child_process (ga-0xmxt): the transcript-frozen signal
# above conflates "no tool boundary has closed in TRANSCRIPT_FRESH_SEC" with
# "dead" — but a single tool call (a shell command, a subagent) can run well
# past that window as ONE unit, with nothing to flush until it returns. The
# CLI renders its OWN present-tense, in-flight indicator for this
# ("Running 2 shell commands…", captured live from a real gate-reviewer
# session) — distinct from "Ran N shell commands", the PAST-TENSE summary
# every already-completed turn leaves in scrollback (also observed live,
# same session, describing a call that had already finished). Matching only
# the present-tense + ellipsis form is what keeps this from tripping on the
# ubiquitous historical "Ran N shell commands" lines. Restricted to the tail
# of the pane (not the whole 40-line capture) for the same reason
# pane_shows_permission_prompt() is: old scrollback that happens to mention
# "Running" (e.g. an agent's own prose *about* this bug) shouldn't count —
# only what's actually being rendered right now should. Wider tail window
# than pane_shows_permission_prompt() (20 vs 12): a permission dialog is
# always the literal last thing rendered (the CLI is fully blocked on it),
# but a live "Running…" indicator can have a multi-line command preview
# AND a subsequent spinner line after it before the footer chrome.
#
#   0 = CONFIRMED  — pane's tail shows a live "Running…" tool indicator
#   1 = not confirmed (peek failed/empty, or no match)
pane_shows_active_child_process() {
    local sess="$1" peek_out tail_out
    peek_out="$(timeout 15 "$GC" session peek "$sess" --lines 40 2>/dev/null || true)"
    [ -z "$peek_out" ] && return 1
    tail_out="$(printf '%s\n' "$peek_out" | tail -20)"
    printf '%s' "$tail_out" | grep -E 'Running [0-9]+ shell (command|commands)|Running…|Running\.\.\.' >/dev/null
}

# pane_extract_token_count (ga-0xmxt): reads the CLI's own streaming token
# counter off its live spinner / active-subagent status line — e.g.
# "✽ Wandering… (33m 18s · ↓ 138.6k tokens)" or "◯ Explore  <desc>  3m 49s ·
# ↓ 140.3k tokens" (both captured live from real sessions actively working).
# Prints the bare numeric value (in k) on stdout; the caller decides what to
# do with it — this function only extracts, never judges "active" by
# itself, because a single sample can't distinguish "captured mid-turn" from
# "pane frozen at the last frame before a crash". See
# tokens_rising_or_first_sample() for the stateful comparison that makes
# that distinction. Same tail-20 rationale as pane_shows_active_child_process
# above (avoid matching a stale mention in old scrollback — this exact
# string was, in fact, quoted verbatim in an agent's own prose while
# discussing this bug, confirmed live, so the risk is not hypothetical).
#
#   stdout = numeric token count (k), return 0  — a live counter was found
#   (nothing printed), return 1                 — no counter in the pane's tail
pane_extract_token_count() {
    local sess="$1" peek_out val
    peek_out="$(timeout 15 "$GC" session peek "$sess" --lines 40 2>/dev/null || true)"
    [ -z "$peek_out" ] && return 1
    val="$(printf '%s\n' "$peek_out" | tail -20 | grep -oE '↓[[:space:]]*[0-9]+(\.[0-9]+)?k tokens' | tail -1 | grep -oE '[0-9]+(\.[0-9]+)?')"
    [ -z "$val" ] && return 1
    printf '%s' "$val"
}

# tokens_rising_or_first_sample (ga-0xmxt): persists the last-seen token
# count per bead (mirrors the per-bead escalation-cooldown state file
# pattern already used for $sf, but in its own directory so its lifecycle
# isn't tied to escalation/cooldown bookkeeping) and compares across
# CONSECUTIVE DAEMON PASSES (StartInterval 300s) rather than matching text —
# this is what makes it "separar pensando de morto SEM heurística de tempo"
# (the bug's own framing): a genuinely dead session's last-rendered token
# count never changes between samples, so this signal naturally stops
# suppressing after one grace pass and falls through to the normal
# escalation path — never a permanent blind spot, unlike a pure text match
# on a pane that could stay frozen forever.
#
# DESPITE THE NAME (kept as-is for git-blame continuity across the gate's
# fix-attempt-2 — a rename would touch every call site and comment below for
# no behavior change): this suppresses on ANY observed change, not only a
# rise. Gate fix-attempt-1 compared `current > prev` and treated a DECREASE
# as "not suppress-worthy" — but pane_extract_token_count() reads whichever
# status line is LAST in the pane's tail, and that can legitimately switch
# from the main turn's own counter to an active SUBAGENT's counter (e.g.
# "Explore … ↓140.3k tokens") mid-turn — exactly the scenario this whole fix
# targets. That switch can just as easily read LOWER as higher. A decrease
# still proves the pane re-rendered since the last sample, i.e. the session
# is alive — so it must suppress exactly like a rise does. The ONLY value
# that proves a frozen pane is EQUALITY (current == prev): the renderer
# produced the identical frame twice in a row. Do NOT "fix" the decrease
# case with `>=` instead of `!=` — `>=` would additionally suppress on
# equality, which is the one case that must be allowed to escalate; that
# swaps a false-positive (rare, self-correcting after one grace pass) for a
# false-negative (a truly-stuck session never gets reported again).
#
# "No baseline yet" (first time this bead is seen stuck) suppresses too —
# ONE grace pass, same fail-safe posture as every other tri-state check in
# this file (UNKNOWN transcript, failed session-list query, empty assignee
# all suppress on ambiguity rather than treat "unproven" as "confirmed
# dead"). A truly-dead session with a stale counter visible gets exactly one
# 5-minute grace period, then the flat comparison on the next pass falls
# through to escalate normally — bounded, not indefinite.
#
#   0 = suppress-worthy (first sample, or current != previous — changed in
#       EITHER direction, which is proof of life)
#   1 = not suppress-worthy (current == previous — the one value that proves
#       a flat/frozen pane — or no count given)
tokens_rising_or_first_sample() {
    # Two separate `local` statements, not one (shellcheck SC2318): `tf`'s
    # RHS references `$bead_id`, and a same-statement `local a=X b=$a` does
    # NOT see `a`'s new value while evaluating `b` — it resolves through
    # whatever `$bead_id` already meant in the CALLER's scope. Confirmed
    # live: with a pre-existing caller-scope `bead_id` (exactly this
    # function's own real call site, nested in the per-bead `while read -r
    # bead_id ...` loop) `tf` silently built from the OUTER bead_id instead
    # of this function's `$1` — invisible today only because the caller's
    # `bead_id` always equals `$1` at this exact call site (same loop
    # iteration, no recursion), not because the line was actually correct.
    local bead_id="$1" current="${2:-}"
    local tf="$TOKDIR/$bead_id" prev
    [ -z "$current" ] && return 1
    prev=""
    [ -f "$tf" ] && prev="$(head -1 "$tf" 2>/dev/null || echo "")"
    printf '%s\n' "$current" > "$tf"
    [ -z "$prev" ] && return 0
    # != , not > and NOT >=: any observed change (rise OR fall) is proof of
    # life; only exact equality proves the pane rendered the identical frame
    # twice, i.e. frozen. See the function docstring above (gate
    # fix-attempt-2) for why >= is the wrong fix — it would additionally
    # suppress on equality, the one case that must escalate.
    python3 -c "
import sys
try:
    sys.exit(0 if float('$current') != float('$prev') else 1)
except Exception:
    sys.exit(1)
"
}
# gate_reviewer_permission_prompt_session (ga-lxk26): a bead EM GATE has NO
# builder session by design (ga-n937 below) — bead.assignee is typically
# empty, so every assignee-keyed check in this file (session health,
# transcript tri-state, pane_shows_permission_prompt) never runs for it. But
# the gate itself has a LIVE reviewer session, and THAT session can be the
# one blocked on a permission dialog — this is the actual ga-lxk26 incident
# (Athos, live: "tem uma bead sendo revisada no gate ha mais de 20 minutos...
# eu nem sabia que isso estava pendente em mim" — a gate-reviewer stuck on an
# `rm -rf` confirmation while the ga-n937 suppression below ran every 5min
# and never looked past "EM GATE").
#
# Resolves bead_id -> its OPEN, actively-running gate-run (type:quality-
# gate-run, gate-status:running, source-bead:<id> — the SAME query
# bead_has_open_gate_marker() below already issues, just widened to also
# recognize this other bead type in the same result set) -> that run's
# still-open (non-closed) type:quality-gate-verdict beads -> each verdict's
# .assignee, which IS the reviewer's live session name (set by
# quality-gate-dispatcher.sh's assign_verdict_bead_verified(), read-back
# verified there). Checks pane_shows_permission_prompt() against each
# candidate session in turn; echoes the FIRST confirmed-blocked session name
# and returns 0.
#
# FAIL-CLOSED throughout, same direction as pane_shows_permission_prompt()
# itself: a missing/unreadable run, verdict, assignee, or any query failure
# returns 1 with nothing echoed. This function only ever LIFTS ga-n937's
# suppression on a positive, confirmed signal — never on the absence of one
# — so a caller that gets nothing back here must fall through to the
# existing (safe, already-shipped) in-gate suppression unchanged.
gate_reviewer_permission_prompt_session() {
    local bid="${1:-}" arts run_id verdicts candidates cand
    [ -n "$bid" ] || return 1
    command -v "$BD" >/dev/null 2>&1 || return 1

    # --include-infra (ga-vm20x, Mayor 07/08): the type:quality-gate-run
    # marker this looks for below is born --ephemeral (INFRA), hidden from
    # `bd list` by default under bd 1.1.0. Without this flag a genuinely
    # running gate review reads as "no run found", so this suppression
    # never fires and a permission-prompt session under active gate review
    # gets falsely escalated as stuck.
    arts="$(timeout 15 "$BD" -C "$CITY" list --include-infra -l "source-bead:$bid" --json 2>/dev/null || true)"
    [ -z "$arts" ] && return 1
    run_id="$(printf '%s' "$arts" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if isinstance(d, dict):
    d = [d]
if not isinstance(d, list):
    sys.exit(0)
for b in d:
    if not isinstance(b, dict):
        continue
    if b.get("status") != "open":
        continue
    labels = b.get("labels") or []
    if "type:quality-gate-run" in labels and "gate-status:running" in labels:
        print(b.get("id") or "")
        break
' 2>/dev/null || true)"
    [ -z "$run_id" ] && return 1

    verdicts="$(timeout 15 "$BD" -C "$CITY" list -l "gate-run:$run_id" --json 2>/dev/null || true)"
    [ -z "$verdicts" ] && return 1
    candidates="$(printf '%s' "$verdicts" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if isinstance(d, dict):
    d = [d]
if not isinstance(d, list):
    sys.exit(0)
for b in d:
    if not isinstance(b, dict):
        continue
    if b.get("status") == "closed":
        continue
    labels = b.get("labels") or []
    if "type:quality-gate-verdict" not in labels:
        continue
    a = b.get("assignee") or ""
    if a:
        print(a)
' 2>/dev/null || true)"
    [ -z "$candidates" ] && return 1

    while IFS= read -r cand; do
        [ -z "$cand" ] && continue
        if pane_shows_permission_prompt "$cand"; then
            printf '%s' "$cand"
            return 0
        fi
    done <<< "$candidates"
    return 1
}

# build_permission_prompt_body / send_escalation (ga-lxk26 factor-out): the
# body template and routing/DRY_RUN/notify/mail/cooldown-write tail for a
# CONFIRMED permission-dialog escalation, used verbatim by both the original
# per-assignee frozen-session path (further below, in the main loop) and the
# new in-gate reviewer-session path above. Factored out so the two call
# sites cannot drift into two different-looking messages for the same "1
# tecla resolve" situation. Neither function changes behavior for the
# existing call site — they're the exact same statements, just callable from
# two places now.
build_permission_prompt_body() {
    local bead_id="$1" title="$2" assignee_display="$3" live_session_name="$4" \
          blocked_cmd="$5" age_min="$6" failure_markers="$7" observed_at="$8"
    cat <<BODY
CAMADA 2 — ESCALAÇÃO AUTOMÁTICA: possível agente BLOQUEADO EM PROMPT DE PERMISSÃO
(evidência coletada às ${observed_at} — NESSE INSTANTE o pane mostrava um
diálogo interativo aberto. Isto é um retrato, não o estado agora: pode já
ter mudado no tempo até você ler este e-mail. RECONFIRME no passo 1 antes
de agir — não assuma que o diálogo ainda está lá).

Bead:      $bead_id — $title
Assignee:  ${assignee_display:-'(não atribuído)'}
Sessão:    $live_session_name
Comando bloqueado (na leitura de ${observed_at}): $blocked_cmd
Sem update há: ${age_min} minutos (limiar: $(( STUCK_AGENT_SEC / 60 )) min)
Marcadores de falha: $failure_markers

O QUE PODE TER ACONTECIDO: mesmo com bypass de permissões ativo, uma regra
"ask" explícita pode ter exigido confirmação, parando a sessão num diálogo
como:
  "Do you want to proceed?  1. Yes  2. Yes, and don't ask again  3. No"

AÇÃO SUGERIDA (o passo 1 decide o resto — não pule pro passo 2 sem reler o pane):
1. gc session peek $live_session_name --lines 40 — releia o pane AGORA, não
   confie só no snapshot acima.
2. SE o diálogo AINDA estiver lá: responda a tecla certa DIRETAMENTE no
   pane (exceção documentada da doutrina de pool — \`gc session nudge\`
   fica em fila atrás do diálogo e só é processado DEPOIS dele, verificado:
   105s+ sem efeito): tmux send-keys -t <pane> '<tecla>' Enter (leia a
   opção CORRETA no prompt relido no passo 1 — não assuma sempre '1').
   SE o diálogo JÁ NÃO estiver lá (a sessão pode ter avançado sozinha, ou
   já foi destravada por outra via): NÃO envie tecla às cegas — sem diálogo
   pendente, nudge é a ferramenta certa e não-destrutiva; use gc session
   nudge normalmente.
3. Depois de destravar via tecla (ramo 2 acima): se esta regra de permissão
   alcança sessões de pool não-supervisionadas, considere virar
   "deny"/"allow" — nunca "ask" (ga-q640n/AC3).

Limiar configurável via STUCK_AGENT_SEC (atual: ${STUCK_AGENT_SEC}s).
(Daemon: agent-stuck-escalation · ga-qw3p.2 · permission-prompt: ga-iog1v/ga-q640n · reconfirmação: ga-swmbf)
BODY
}

send_escalation() {
    local bead_id="$1" title="$2" labels="$3" age_min="$4" assignee_for_notify="$5" \
          permission_prompt_detected="$6" mail_subject_prefix="$7" body="$8" sf="$9"

    local _esc_target="$MAYOR_ADDR" _esc_topic=""
    if [ "$_ROUTER_AVAILABLE" = "1" ] && command -v escalation_classify_topic >/dev/null 2>&1; then
        _esc_topic=$(escalation_classify_topic "$title $labels" 2>/dev/null || echo "")
        if [ -n "$_esc_topic" ]; then
            _esc_target=$(escalation_topic_to_crew "$_esc_topic" 2>/dev/null || echo "$MAYOR_ADDR")
        fi
    fi
    log "$bead_id: escalation target=$_esc_target (topic=${_esc_topic:-none})"

    if [ "$DRY_RUN" = "1" ]; then
        log "  [DRY_RUN] would send mail to $_esc_target for $bead_id"
        log "  [DRY_RUN] subject: ${mail_subject_prefix}: $bead_id (${age_min}min sem progresso)"
        printf '%s' "$now" > "$sf"
        return 0
    fi

    if command -v "$NOTIFY" >/dev/null 2>&1; then
        if [ "$permission_prompt_detected" = "1" ]; then
            "$NOTIFY" -t "Agente bloqueado em prompt" -p 5 \
                "$bead_id (${assignee_for_notify:-?}) BLOQUEADO em prompt de permissão — 1 tecla resolve → ${_esc_target}" \
                >/dev/null 2>&1 || true
        elif [ "$permission_prompt_detected" = "2" ]; then
            # ga-dyf4fb: recusa do modelo (stop_reason=refusal) — remédio é
            # revisar o prompt, não destravar/retomar, então merece seu
            # próprio texto de notify em vez do genérico "Agente travado".
            "$NOTIFY" -t "Agente recusou" -p 4 \
                "$bead_id (${assignee_for_notify:-?}) RECUSOU o turno (stop_reason=refusal) — revise o prompt → ${_esc_target}" \
                >/dev/null 2>&1 || true
        else
            "$NOTIFY" -t "Agente travado" -p 4 \
                "$bead_id (${assignee_for_notify:-?}) sem progresso há ${age_min}min — escalando → ${_esc_target}" \
                >/dev/null 2>&1 || true
        fi
    fi

    if timeout 45 "$GC" mail send "$_esc_target" \
            -s "${mail_subject_prefix}: $bead_id — ${age_min}min sem progresso (assignee=${assignee_for_notify:-?})" \
            -m "$body" \
            >/dev/null 2>&1; then
        log "  mail enviado a $_esc_target (topic=${_esc_topic:-none}) para $bead_id"
        printf '%s\n' "$now" > "$sf"
    else
        log "  WARN: gc mail send falhou para $bead_id — notify já disparado"
        printf '%s\n' "$now" > "$sf"
    fi
}

# gate_label_present (ga-n937): true iff the comma-joined label list $1
# carries a gate:* lifecycle label (queued/reviewing/passed/merging/…)
# OTHER than gate:needs-fix or gate:needs-human — mirrors pilot-
# dispatcher.sh's _filter_built "gate:* lifecycle label" predicate exactly,
# including both exemptions: gate:needs-fix means a fixer SHOULD be
# actively working there (a frozen fixer is a real stall — must still
# escalate); gate:needs-human means the gate's own quorum already bounced
# to a human (leave today's failure_markers escalation behavior alone —
# don't newly suppress it). ga-paum19s adds a third exemption, gate:priority
# (exact name; the Pilot's _filter_built carves it out the same way): an operator
# flag the Mayor sets by hand, no state of the gate, so a frozen builder on a bead
# that carries only it is a real stall and must still escalate.
gate_label_present() {
    local labels_csv="${1:-}" lbl
    local -a lbls=()
    IFS=',' read -ra lbls <<< "$labels_csv"
    # "${lbls[@]:-}" (not "${lbls[@]}"): under `set -u`, expanding a
    # zero-element array with the bare @ form is an unbound-variable error in
    # this bash — the :- fallback keeps an empty/no-label bead from aborting
    # the whole pass (discovered live: it silently killed T2/T9/T14/T15 etc.,
    # every bead with no labels, until this guard was added).
    for lbl in "${lbls[@]:-}"; do
        [ -z "$lbl" ] && continue
        case "$lbl" in
            gate:needs-fix|gate:needs-fix:*|gate:needs-human|gate:needs-human:*|gate:priority)
                ;;
            gate|gate:*)
                return 0
                ;;
        esac
    done
    return 1
}

# bead_has_open_gate_marker (ga-n937): mirrors pilot-dispatcher.sh's
# _beadid_has_open_gate_marker — the canonical "already-built / in-gate"
# primitive (wa-8y45 leak), not reinvented here. True iff an OPEN
# type:quality-gate-marker in the HQ store (CITY) names <bead_id> via
# source-bead:<id>, at ANY gate-status — covers the case where the crew
# branch was already pruned (needs-rebase/error) but the marker still owns
# the bead. Gate artifacts always live in the HQ store regardless of which
# rig the bead belongs to. FAIL-OPEN: no bd, any bd/python error, or an
# empty read → return 1 (no marker) — an unreadable gate query must never
# suppress a real stall.
bead_has_open_gate_marker() {
    local bid="${1:-}" arts hit
    [ -n "$bid" ] || return 1
    command -v "$BD" >/dev/null 2>&1 || return 1
    # --include-infra (ga-vm20x, Mayor 07/08): same gap as
    # gate_reviewer_permission_prompt_session above — gate markers are born
    # --ephemeral (INFRA) and hidden from `bd list` by default. Without this
    # flag a bead with a genuinely open gate marker reads as having none, so
    # this helper's whole purpose — suppressing a stall escalation for a
    # bead that's actually fine, just sitting in the gate — never fires,
    # and the caller escalates a false-positive "stuck" report instead.
    arts="$(timeout 15 "$BD" -C "$CITY" list --include-infra -l "source-bead:$bid" --json 2>/dev/null || true)"
    [ -z "$arts" ] && return 1
    hit="$(printf '%s' "$arts" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print(0); sys.exit(0)
if isinstance(d, dict):
    d = [d]
if not isinstance(d, list):
    print(0); sys.exit(0)
n = 0
for b in d:
    if not isinstance(b, dict):
        continue
    if b.get("status") != "open":
        continue
    if "type:quality-gate-marker" in (b.get("labels") or []):
        n += 1
print(n)
' 2>/dev/null || echo 0)"
    case "$hit" in ''|0) return 1 ;; *) return 0 ;; esac
}

# pool_refused_label_present (ga-5o2mj6): true iff the comma-joined label
# list $1 carries a pool:refused:* label. A dog/worker that refuses a bead
# (pool:refused:<reason>, e.g. pool:refused:engine-rebuild-required) EXITS
# by design without reassigning it (see this pack's own CLAUDE.md refuse
# protocol) — the bead is left in_progress+assigned to a now-gone session
# ON PURPOSE, pending a human/Mayor-scheduled follow-up (e.g. an engine
# window). "No progress" is the PERMANENT, correct state for it, not a
# stall — the same shape ga-n937 already suppresses for the gate queue
# below. Concrete victim: wa-msxg5 (pool:refused:engine-rebuild-required +
# needs:engine-window) re-escalating "sem progresso" every pass forever,
# since that label combination never resolves on its own.
pool_refused_label_present() {
    local labels_csv="${1:-}" lbl
    local -a lbls=()
    IFS=',' read -ra lbls <<< "$labels_csv"
    for lbl in "${lbls[@]:-}"; do
        [ -z "$lbl" ] && continue
        case "$lbl" in
            pool:refused|pool:refused:*)
                return 0
                ;;
        esac
    done
    return 1
}

# human_turn_label_present (ga-fkc1vx): true iff the comma-joined label
# list $1 carries a label that puts the BEAD ITSELF in the human's queue
# by design — next-action:athos, story:needs-approval, story:refino-
# escalado, or gate:needs-human:product. This is a property of the bead,
# independent of whether the assignee's session is alive or frozen: the
# agent correctly stopped touching this specific bead (usually to work
# something else) and "no progress in Nmin" is the expected, correct
# state, not a stall. Measured 20/08: wa-1v7kn escalated as "1112min sem
# progresso, assignee=peter-wa" while peter-wa was demonstrably alive
# (peek showed it answering something else 1m34s earlier) — the AGENT
# wasn't stuck, the BEAD was parked by design (next-action:athos +
# exec:manual since 18/08). The escalation's own suggested remedy
# (shutdown-dance/kill+re-despache) would kill a healthy session over
# work that isn't its turn.
#
# EXACT match only — no gate:needs-human:* prefix/glob. Bare
# gate:needs-human (no :product suffix) means something ELSE here (the
# gate's own quorum already bounced to a human, possibly needing just one
# keypress — see gate_reviewer_permission_prompt_session/ga-lxk26 below)
# and must keep escalating; only the :product sub-reason (a genuine
# product decision blocking the bead) parks it.
human_turn_label_present() {
    local labels_csv="${1:-}" lbl
    local -a lbls=()
    IFS=',' read -ra lbls <<< "$labels_csv"
    for lbl in "${lbls[@]:-}"; do
        [ -z "$lbl" ] && continue
        case "$lbl" in
            next-action:athos|story:needs-approval|story:refino-escalado|gate:needs-human:product)
                return 0
                ;;
        esac
    done
    return 1
}

# canonical_park_vocab_json / canonical_park_label_present (ga-9ozbby):
# scripts/bead_state.py's PARK_PREFIXES/PARK_EXACT is the city's single
# canonical park vocabulary (ga-7qsxr) — the SAME disease human_turn_label_
# present() above only partially cured. That function recognizes just the 4
# labels that route the BEAD to the human/Athos queue specifically
# (next-action:athos/story:needs-approval/story:refino-escalado/gate:needs-
# human:product); every OTHER canonical park reason — waiting-on:*,
# next-action:mayor, blocked*, pilot:held (bare), depends-on:*, needs:engine-
# window, story:blocked, framework:engine, pool:refused/pilot:refused, etc.
# — fell through to the SAME "sem progresso" escalation as a genuinely stuck
# agent, because this daemon (like pilot-dispatcher.sh/lifecycle-coherence-
# janitor.sh before their own ga-7qsxr/ga-8lrud fixes) kept its own private,
# incomplete interpreter of the label instead of consulting the canonical
# source.
#
# Concrete (Mayor, 28/09): wa-030oj carried waiting-on:canario-oracle-faixa-
# aguardando + delivery:partial + pilot:no-auto-dispatch — a fix merged
# behind a flag, flipping it is oracle-wa's OWN decision. Escalated TWICE in
# one day as "Agente travado: wa-030oj — 234min sem progresso" (mail
# ga-wisp-mxngs4). Nothing about that bead was ever going to move on its
# own — the correct signal is "parked by design", not "stuck agent".
#
# bead_state.py is resolved relative to THIS script's own location, not a
# static $GC_CITY_PATH default — same trap pilot-dispatcher.sh's
# _filter_exec_manual bridge documents (ga-8mzgn): a static default resolves
# to whichever tree happens to live at that path (wrong worktree), and the
# selftest's fake city fixture doesn't have a real scripts/ dir at all.
# Fetched ONCE per process since this script evaluates many beads per run
# and the vocabulary never changes mid-pass — mirrors lifecycle-coherence-
# janitor.sh's _park_vocab_json (ga-8lrud), same fetch-once-per-sweep
# reasoning. NOTE (gate fix, ga-9ozbby): the _CANONICAL_PARK_VOCAB_JSON
# global below is NOT what makes this fetch-once — it's mutated inside
# canonical_park_vocab_json(), and every call site that captures this
# function's stdout via `$(...)` forks a subshell to do so; a mutation to a
# global made inside that subshell is discarded the instant the subshell
# exits, so the mutation never reaches the parent process's copy of the
# variable. Calling `$(canonical_park_vocab_json)` from N different call
# sites (or N times in a loop) re-fetches N times no matter what this
# function does internally — confirmed empirically (5 calls in a mock
# per-bead loop → 5 fetches, not 1). What actually makes this fetch-once is
# structural: the ONE `$(canonical_park_vocab_json)` call below runs at the
# top level (not inside the per-bead loop), and its result is threaded into
# canonical_park_label_present() as an explicit argument — exactly
# lifecycle-coherence-janitor.sh's own pattern (`local _park_vocab;
# _park_vocab=$(_park_vocab_json)` once per sweep, then `--argjson pv
# "$_park_vocab"` in every per-bead jq call, never re-invoking
# _park_vocab_json). canonical_park_vocab_json() keeps its own internal
# caching only because it's harmless and cheap for any OTHER single-shot
# caller — it is not what provides the fetch-once guarantee here.
AGENT_STUCK_BEAD_STATE_PY_OVERRIDE="${AGENT_STUCK_BEAD_STATE_PY_OVERRIDE:-}"
_CANONICAL_PARK_VOCAB_JSON=""
canonical_park_vocab_json() {
    [ -n "$_CANONICAL_PARK_VOCAB_JSON" ] && { printf '%s' "$_CANONICAL_PARK_VOCAB_JSON"; return 0; }
    local _cpv_bsp="$AGENT_STUCK_BEAD_STATE_PY_OVERRIDE" _cpv_sd
    if [ -z "$_cpv_bsp" ]; then
        _cpv_sd="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
        _cpv_bsp="${_cpv_sd:+$_cpv_sd/../../../scripts}/bead_state.py"
    fi
    if ! command -v python3 >/dev/null 2>&1 || [ ! -f "$_cpv_bsp" ]; then
        _CANONICAL_PARK_VOCAB_JSON="{}"
        printf '%s' "$_CANONICAL_PARK_VOCAB_JSON"
        return 0
    fi
    _CANONICAL_PARK_VOCAB_JSON=$(python3 -c '
import sys, json
sys.path.insert(0, "'"$(dirname "$_cpv_bsp")"'")
try:
    from bead_state import PARK_PREFIXES, PARK_EXACT
    print(json.dumps({"prefixes": list(PARK_PREFIXES), "exact": list(PARK_EXACT)}))
except Exception:
    print("{}")
' 2>/dev/null)
    case "$_CANONICAL_PARK_VOCAB_JSON" in
        '{'*'}') : ;;  # looks like a JSON object, keep it
        *) _CANONICAL_PARK_VOCAB_JSON="{}" ;;  # empty/crash/anything unexpected → fail open
    esac
    printf '%s' "$_CANONICAL_PARK_VOCAB_JSON"
}

# canonical_park_label_present: true iff the comma-joined label list $1
# carries a label matching bead_state.py's canonical PARK vocabulary — a
# STRICT SUPERSET of human_turn_label_present() above (see rationale there).
#
# ONE deliberate exclusion: the "gate:needs-human" PREFIX (bare, or any
# suffix other than :product — :product is already caught by human_turn_
# label_present above) is dropped from the fetched vocabulary before
# matching. This daemon has its OWN, separately tested reason to keep
# escalating that specific family (ga-fkc1vx/ga-lxk26, selftest T79): a gate
# reviewer whose session is blocked on a permission-confirmation dialog
# NEEDS this escalation to fire so the differentiated BLOQUEADO-EM-PROMPT/
# 1-keypress remedy triggers (gate_reviewer_permission_prompt_session below)
# — suppressing it here would silence that path, the opposite of a
# stuck-agent daemon's job. bead_state.py's own PARK_PREFIXES entry for
# "gate:needs-human" exists for a DIFFERENT consumer population (the
# painel/Pilot/lifecycle-coherence-janitor world, where nobody is ever
# mid-review waiting on a keypress) — every OTHER canonical park label has
# no such exception in THIS file.
#
# Fail-open (Fazer item 3, ga-9ozbby): canonical_park_vocab_json() degrading
# to "{}" (python3/bead_state.py unavailable, or ANY crash/unexpected
# output) makes this function ALWAYS return 1 (no match) — an error in
# consulting the canonical source is NEVER silently treated as "parked"; the
# bead falls through unchanged to every check that existed before this fix.
#
# $2 (vocab) is the caller's PRE-FETCHED canonical_park_vocab_json() output
# — this is what makes the fetch-once-per-process guarantee documented above
# actually hold (gate fix, ga-9ozbby): the one production call site below
# fetches once, before the per-bead loop, and threads the string in here on
# every iteration. Falls back to fetching directly only when no $2 is given
# (defensive default for any future/test caller invoking this function in
# isolation) — that path is NOT fetch-once and re-fetches every call.
canonical_park_label_present() {
    local labels_csv="${1:-}" vocab="${2:-}"
    [ -z "$labels_csv" ] && return 1
    [ -z "$vocab" ] && vocab="$(canonical_park_vocab_json)"
    [ "$vocab" = "{}" ] && return 1
    printf '%s' "$labels_csv" | tr ',' '\n' | jq -Rs --argjson pv "$vocab" '
        (split("\n") | map(select(length > 0))) as $labels
        | (($pv.prefixes // []) | map(select(. != "gate:needs-human"))) as $prefixes
        | ($pv.exact // []) as $exact
        | ($labels | any(
            . as $lbl
            | ($exact | index($lbl)) != null
              or ($prefixes | any(. as $p | $lbl | startswith($p)))
          ))
    ' 2>/dev/null | grep -qx true
}

# is_human_assignee (ga-tiwmm): an in_progress bead assigned to a HUMAN
# identity (e.g. "athosmartins@gmail.com") has no Gas Town agent
# session-template by construction — "sessão ausente" is not a stall signal
# for a human, it's the PERMANENT expected state while they hand-code a task.
# Before this fix, a human assignee fell straight through every tri-state
# transcript guard below (all gated on `-n "$live_session_name"`, which a
# human assignee never sets — there's no session to find) into escalation,
# paging the Mayor at the STUCK_AGENT_SEC threshold. Concrete: 2026-07-25,
# three anuncios beads (wa-6dd0l, wa-utjmz, wa-yevxq) each escalated at
# 30min while Athos manually built the anuncios dashboard.
#
# Heuristic: Gas Town session names/aliases (dog-ga4zc3, thies-wa-gam257,
# gastown.mayor, batista-ps-xxxxx, ...) are alphanumeric+hyphen+dot and never
# contain "@" (confirmed against the full `gc agent list` template roster);
# a human identity used as a bd assignee is an email address. This only
# suppresses on a CONFIRMED human marker — an assignee without "@" still
# falls through to the existing agent-liveness checks unchanged (T27: a
# genuinely dead non-email assignee still escalates, no regression).
is_human_assignee() {
    case "$1" in
        *@*) return 0 ;;
        *) return 1 ;;
    esac
}

# scheduled_crew_label (ga-dyf4fb, Mayor 25/09): is $1 a crew DECLARED (in
# $SCHEDULED_CREWS) to get a fresh session per scheduled touchpoint, with no
# session at all in between? If so, prints its schedule label and returns 0.
# Concrete case: 'Agente travado: wa-23c5n — 38min sem progresso
# (assignee=peter-wa)' — peter-wa is born fresh at 07:00/19:00 (wa-14p4c), so
# the idle-resume nudge has nobody to receive it and the alert is noise.
#
# EXACT name match only (no prefix/glob): "peter-wa-x9" is not "peter-wa".
# A declared list can't be "unreadable" the way a live query can, so this is
# two-state (0 = declared, 1 = not) — anything not proven declared returns 1
# and keeps escalating exactly as before. Callers must ALSO bound the
# exemption by bead age (SCHEDULED_CREW_MAX_GAP_SEC), so a bead that outlived
# a whole touchpoint cycle still surfaces.
#
# bash 3.2 (/bin/bash on this machine) under `set -u` aborts on expanding an
# EMPTY array, and SCHEDULED_CREWS="" (the kill-switch) yields exactly that —
# hence the ${arr[@]+"${arr[@]}"} guard below.
scheduled_crew_label() {
    local who="$1" entry name label
    local -a entries
    [ -n "$who" ] || return 1
    IFS=' ' read -r -a entries <<< "$SCHEDULED_CREWS"
    for entry in ${entries[@]+"${entries[@]}"}; do
        case "$entry" in
            *=*) name="${entry%%=*}"; label="${entry#*=}" ;;
            *)   name="$entry"; label="" ;;
        esac
        if [ -n "$name" ] && [ "$name" = "$who" ]; then
            printf '%s' "${label:-horário não declarado}"
            return 0
        fi
    done
    return 1
}

# now_outside_active_window (ga-nrkh92, critério f): um bead pode declarar,
# via metadata "gc.active_window" = "HH:MM-HH:MM" (hora local da máquina,
# tolera virada de meia-noite), a janela em que sua ociosidade é ESPERADA e
# correta — fora dela, ociosidade NÃO é sinal de travamento e este daemon
# não deve nem tentar retomar nem escalar. Sem essa metadata (o caso default
# hoje — nenhum bead na cidade declara isso ainda), a checagem sempre
# retorna "dentro da janela" (nunca suprime). Concreto: wa-x92yd só pode
# medir aparelho 20:00-07:00; o Mayor mediu, no próprio dia deste bead, que
# acordar um agente assim fora da janela é PIOR que não fazer nada (empurra
# o agente a mexer em aparelho durante campanha real de envio).
#
# Formato inválido (digitado errado) FAIL-OPEN pra "dentro da janela" —
# nunca suprime por um erro de digitação silencioso.
#
#   0 = FORA da janela declarada (ociosidade esperada — não agir)
#   1 = dentro da janela (ou sem janela declarada, ou formato inválido)
now_outside_active_window() {
    local window="$1" start_hm end_hm cur_hm start_min end_min cur_min
    [ -z "$window" ] && return 1
    case "$window" in
        [0-2][0-9]:[0-5][0-9]-[0-2][0-9]:[0-5][0-9]) ;;
        *) return 1 ;;
    esac
    start_hm="${window%-*}"; end_hm="${window#*-}"
    # ga-nrkh92 gate-fix (blocking issue 2): the case pattern above bounds
    # each hour DIGIT independently ([0-2][0-9] accepts 20-29, not just
    # 00-23). A window entirely past 23:59 (e.g. "24:30-25:00") passes that
    # check but cur_min (from the real clock, always 0-1439) can never
    # satisfy the in-window test below — this function would then ALWAYS
    # return "outside", permanently suppressing both resume and escalation
    # for that bead, the opposite of the fail-OPEN contract documented
    # above. Bound the parsed hour values explicitly; fail-open (return 1)
    # on violation, same as any other malformed window.
    if [ "$((10#${start_hm%%:*}))" -gt 23 ] || [ "$((10#${end_hm%%:*}))" -gt 23 ]; then
        return 1
    fi
    start_min=$(( 10#${start_hm%%:*} * 60 + 10#${start_hm##*:} ))
    end_min=$(( 10#${end_hm%%:*} * 60 + 10#${end_hm##*:} ))
    # ga-nrkh92 gate-fix attempt 3: start_min == end_min (e.g. "10:00-10:00",
    # "00:00-00:00") is a degenerate-but-validly-formatted zero-width window —
    # same failure mode as the out-of-range-hour case above, different
    # trigger. The <= branch below requires cur_min >= start_min AND
    # cur_min < end_min, which is unsatisfiable for any cur_min when the two
    # are equal, so the function would silently and permanently return
    # "outside" for every call — the opposite of the fail-OPEN contract
    # documented above. Resolve it the same way as the hour-bound case: fail
    # open.
    if [ "$start_min" -eq "$end_min" ]; then
        return 1
    fi
    cur_hm="$(date +%H:%M)"
    cur_min=$(( 10#${cur_hm%%:*} * 60 + 10#${cur_hm##*:} ))
    if [ "$start_min" -le "$end_min" ]; then
        [ "$cur_min" -ge "$start_min" ] && [ "$cur_min" -lt "$end_min" ] && return 1
        return 0
    else
        # janela cruza meia-noite (ex.: 20:00-07:00)
        { [ "$cur_min" -ge "$start_min" ] || [ "$cur_min" -lt "$end_min" ]; } && return 1
        return 0
    fi
}

# pane_pid_for_session / pane_cpu_time_secs / pane_truly_idle (ga-nrkh92,
# critério b): nenhum comando `gc` expõe o PID do pane de uma sessão
# (levantado — gc session list/peek não trazem PID); resolve via tmux
# diretamente. Usado SÓ pra corroborar ociosidade real antes de mandar uma
# retomada: %cpu do `ps` é MÉDIA da vida do processo — num processo de
# horas, atividade recente desaparece na média (medido ao vivo pelo Mayor:
# os 3 painéis marcavam 0.0% mesmo DEPOIS de retomarem). TIME acumulado,
# amostrado 2x com IDLE_CPU_SAMPLE_SEC de intervalo, é o discriminador que
# funcionou (confirmado: 1-2s de CPU em 25s quando os painéis retomaram).
pane_pid_for_session() {
    local sess="$1" pid
    pid="$(timeout 10 "$TMUX" list-panes -t "$sess" -F '#{pane_pid}' 2>/dev/null | head -1)"
    [ -z "$pid" ] && return 1
    printf '%s' "$pid"
}

# pane_cpu_time_secs (ga-nrkh92 gate-fix, blocking issue 1): returns
# CENTISECONDS (not whole seconds). `ps -o time=` reports M:SS.ss precision
# (confirmed live on this machine — e.g. "0:00.00", "30:13.66") — the
# original version parsed that correctly but then did print(int(secs)),
# throwing the fraction away before the value ever left the function.
# pane_truly_idle()'s own justification cites a real measurement of ~4-8%
# duty cycle for a genuinely-busy pane (1-2s of CPU across a 25s sample);
# at the shipped IDLE_CPU_SAMPLE_SEC default of 5s that predicts only
# ~0.2-0.4s of real accumulated CPU per sample — which the old
# whole-second truncation had a measured 60-80% chance of losing entirely
# (both samples truncating to the same integer second), reading a
# genuinely-working pane as "idle" and firing send_idle_resume()'s tmux
# send-keys into a live session on a false premise. Comparing centiseconds
# instead of truncated seconds needs the real delta to be below 0.01s
# (i.e. no meaningful work happened) before two samples can read equal.
pane_cpu_time_secs() {
    local pid="$1" raw
    raw="$(ps -o time= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    [ -z "$raw" ] && return 1
    python3 -c "
parts = '$raw'.split(':')
try:
    parts = [float(p) for p in parts]
except Exception:
    raise SystemExit(1)
secs = 0.0
for p in parts:
    secs = secs * 60 + p
print(int(round(secs * 100)))
" 2>/dev/null
}

#   0 = ocioso CONFIRMADO (TIME idêntico nas 2 amostras)
#   1 = NÃO ocioso CONFIRMADO (TIME mudou entre as 2 amostras)
#   2 = DESCONHECIDO (PID não resolvido via tmux, ou `ps` falhou) — NUNCA
#       deve travar a retomada. Mesma direção tri-state que
#       transcript_is_advancing()/tokens_rising_or_first_sample() já usam
#       neste arquivo (pergunta que falha nunca vira veredito confirmado),
#       mas aplicada ao INVERSO aqui de propósito: quem chama esta função
#       já chegou até este ponto porque 7 camadas anteriores CONFIRMARAM
#       travamento real — este check é só uma corroboração ADICIONAL pro
#       caso de computação silenciosa (critério b do bead), e sua própria
#       falha não pode desfazer um veredito que já estava estabelecido. Se
#       "desconhecido" suprimisse aqui, qualquer falha de resolução de PID
#       (tmux ausente, nome de sessão não-tmux, etc.) desligaria retomada E
#       escalação silenciosamente pra sempre nesse bead — pior que o
#       comportamento de antes desta mudança, que sempre acabava escalando.
pane_truly_idle() {
    local sess="$1" pid t1 t2
    pid="$(pane_pid_for_session "$sess")" || return 2
    t1="$(pane_cpu_time_secs "$pid")" || return 2
    sleep "$IDLE_CPU_SAMPLE_SEC"
    t2="$(pane_cpu_time_secs "$pid")" || return 2
    [ "$t2" -eq "$t1" ] && return 0
    return 1
}

# session_work_dir (ga-nrkh92): resolve session_name -> work_dir a partir do
# MESMO `gc session list --json` já buscado nesta passada (TMP_SESS) — sem
# spawnar `gc` de novo. Usado só por has_unique_work() abaixo.
session_work_dir() {
    local sess="$1"
    [ -n "${TMP_SESS:-}" ] && [ -f "$TMP_SESS" ] || return 1
    python3 - "$TMP_SESS" "$sess" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1]) as fh:
        data = json.load(fh)
    target = sys.argv[2]
    for s in (data.get("sessions") or []):
        for field in ("session_name", "name", "alias", "id"):
            if (s.get(field) or "") == target:
                print(s.get("work_dir") or "")
                raise SystemExit(0)
except Exception:
    pass
PY
}

# has_unique_work (ga-nrkh92, critério e — ver memória
# branch-not-merged-is-not-proof-of-pending-work-use-git-cherry): antes de
# alegar "trabalho em risco" numa escalação, prova via patch-id (git
# cherry), NUNCA via ref-não-mergeada — uma branch pode aparecer
# não-mergeada e mesmo assim ter TODO o conteúdo em main via outro
# commit/fatia (medido ao vivo no próprio dia deste bead, wa-x92yd: o
# Mayor citou "branch não mergeada" como prova de risco quando `git cherry`
# devolvia só "-", ou seja, casca vazia). Conta linhas "+" (commit cujo
# patch-id está AUSENTE de origin/main = único); "-" já está em main por
# outro caminho, não conta.
#
# Falha (não é repo git, sem origin/main, timeout, ...) → nada impresso,
# rc=1 — quem chama trata como "não determinado", nunca como "sem risco"
# nem "com risco": omite a alegação, não afirma nenhum dos dois lados.
has_unique_work() {
    local work_dir="$1" out
    [ -n "$work_dir" ] && [ -d "$work_dir" ] || return 1
    out="$(timeout 20 "$GIT" -C "$work_dir" cherry origin/main HEAD 2>/dev/null)" || return 1
    printf '%s\n' "$out" | grep -c '^+' || true
}

# send_idle_resume (ga-nrkh92): tenta acordar uma sessão ociosa pelo canal
# interativo. `gc session nudge` primeiro (canal padrão da cidade — é o que
# o próprio mol-shutdown-dance usa pros seus health-checks) E, também
# (não como fallback condicional: a ÚNICA evidência empírica que este bead
# traz — medida pelo Mayor no mesmo dia, contra os 3 casos reais do
# incidente — é que `tmux send-keys` acordou 3/3; `gc session nudge` nunca
# foi validado para ESTE caso específico de prompt-vazio-limpo, só se sabe
# que ele FALHA quando há um diálogo de permissão bloqueando, caso
# diferente já tratado por pane_shows_permission_prompt acima), injeta
# também via tmux diretamente — texto e Enter em DUAS chamadas SEPARADAS
# (send-keys sem Enter só digita, não envia — ver build_permission_prompt_body
# acima, mesma doutrina). Belt-and-suspenders barato: nudge não tem efeito
# colateral negativo se redundante, e dá rastreamento via
# last_nudge_delivered_at no `gc session list`.
send_idle_resume() {
    local sess="$1" msg="$2"
    timeout 15 "$GC" session nudge "$sess" "$msg" >/dev/null 2>&1 || true
    if timeout 10 "$TMUX" has-session -t "$sess" 2>/dev/null; then
        timeout 10 "$TMUX" send-keys -t "$sess" -- "$msg" 2>/dev/null || true
        timeout 10 "$TMUX" send-keys -t "$sess" Enter 2>/dev/null || true
    fi
}

printf '%s %s\n' "$$" "$(date +%s)" > "$STATE_DIR/agent-stuck-escalation.startup"

log "=== pass start (PID $$, STUCK=${STUCK_AGENT_SEC}s, COOLDOWN=${COOLDOWN_SEC}s, DRY_RUN=$DRY_RUN) ==="

if [ -f "$STATE_DIR/agent-stuck-escalation.disabled" ]; then
    log "kill-switch active — no-op"
    exit 0
fi

now="$(date +%s)"

# ── Fetch in_progress beads (multi-store: HQ + WA + PS) ──────────────────────
# Collect each store's results into a temp file (separator-delimited) then merge
# in Python. Per-store failures are non-fatal (skipped). Dedup by bead id.
_TMP_PARTS="$(mktemp)"
for _store in $ESCALATION_STORES; do
    [ -d "$_store" ] || continue
    _part="$(timeout 30 "$BD" -C "$_store" list --status in_progress --json 2>/dev/null || true)"
    [ -z "$_part" ] || [ "$_part" = "[]" ] && continue
    printf '%s\n###STORESEP###\n' "$_part" >> "$_TMP_PARTS"
done
BEADS_RAW="$(python3 - "$_TMP_PARTS" <<'PY' || true
import json, sys
seen = {}
parts = open(sys.argv[1]).read().split('###STORESEP###')
for p in parts:
    p = p.strip()
    if not p:
        continue
    try:
        for b in json.loads(p) or []:
            bid = b.get('id', '')
            if bid and bid not in seen:
                seen[bid] = b
    except Exception:
        pass
print(json.dumps(list(seen.values())))
PY
)"
rm -f "$_TMP_PARTS"
if [ -z "$BEADS_RAW" ] || [ "$BEADS_RAW" = "[]" ]; then
    log "no in_progress beads or bd unavailable — healthy, nothing to check"
    # GC state for any leftover state files (all beads closed)
    for sf in "$ESCDIR"/*; do [ -f "$sf" ] && rm -f "$sf"; done
    exit 0
fi

# ── Fetch active session names (for assignee health check) ────────────────────
# ga-2tpd fix (part 1): bead.assignee carries a session's `session_name`
# (e.g. "dog-ga4zc3", "thies-wa-gam257"), NOT its `name`/alias (e.g.
# "gastown.dog-2", "thies-wa") — those differ for every CREW/DOG session.
# Adhoc sessions happen to have name==session_name, which is why matching on
# `name` alone (the old code) passed every selftest fixture while silently
# never matching a real crew/dog assignee — it made the tri-state transcript
# check below (ga-hehi/ga-4tmc) unreachable for exactly the long-running
# agents it exists to protect (confirmed live: this session's own
# name='gastown.dog-2' vs session_name='dog-ga4zc3', the latter being what
# bead assignees actually carry). Index every identifying field per active
# session so the match below succeeds no matter which one the assignee is.
SESS_RAW="$(timeout 20 "$GC" session list --json 2>/dev/null)"
SESS_RC=$?
TMP_SESS="$(mktemp)"
trap 'rm -f "$TMP_SESS"' EXIT
printf '%s' "$SESS_RAW" > "$TMP_SESS"
ACTIVE_SESSIONS="$(python3 - "$TMP_SESS" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as fh:
        raw = fh.read()
    data = json.loads(raw)
    for s in (data.get("sessions") or []):
        if s.get("state") == "active":
            for field in ("session_name", "name", "alias", "id"):
                v = s.get(field) or ""
                if v:
                    print(v)
except Exception:
    sys.exit(1)
PY
)"
PY_RC=$?
# ga-nrkh92: NÃO apaga $TMP_SESS aqui (mudança do comportamento original) —
# session_work_dir() precisa reconsultar o mesmo JSON mais adiante, na
# escalação por falta de resposta à retomada, pra resolver work_dir sem
# spawnar `gc session list` de novo.
#
# ga-nrkh92 gate-fix (blocking issue, attempt 4): a versão original deste
# comentário dizia "removido no fim do script" — falso pros passes comuns.
# O `rm -f "$TMP_SESS"` que existia so' rodava DEPOIS do loop por bead
# (apos "done <<< $STUCK_ITEMS"), mas o bloco pre-existente e inalterado
# `if [ -z "$STUCK_ITEMS" ]; then ...; exit 0; fi` fica ENTRE a criacao de
# $TMP_SESS e essa limpeza — e sai primeiro. Todo pass sem bead travado (o
# estado saudavel comum, que este daemon de StartInterval=300s bate
# rotineiramente) vazava o arquivo do mktemp, indefinidamente. O
# `trap ... EXIT` logo acima cobre esse caminho e qualquer outro exit
# futuro apos este ponto — sem precisar enumerar cada um a mao.

# ga-2tpd fix (part 2): a FAILED `session list` query (nonzero exit, empty
# stdout, or unparseable JSON) must never collapse to the same value as a
# query that SUCCEEDED with zero active sessions (ga-p5q3 root class again).
# The old `${SESS_RAW:-{}}` default made a failed call look byte-identical
# to `{"sessions":[]}`, so ACTIVE_SESSIONS went empty either way and every
# assignee read AUSENTE — escalating stuck beads whose session state was
# never actually confirmed. SESSIONS_QUERY_FAILED lets the per-bead loop
# below suppress instead, the same fail-safe shape as transcript_state
# UNKNOWN.
SESSIONS_QUERY_FAILED=0
if [ "$SESS_RC" -ne 0 ] || [ -z "$SESS_RAW" ] || [ "$PY_RC" -ne 0 ]; then
    SESSIONS_QUERY_FAILED=1
fi

# ── Parse stuck beads ─────────────────────────────────────────────────────────
# Output per line: id|assignee|title|age_secs|updated_at|labels
TMP_BEADS="$(mktemp)"
printf '%s' "$BEADS_RAW" > "$TMP_BEADS"
STUCK_LIST="$(python3 - "$TMP_BEADS" "$now" "$STUCK_AGENT_SEC" "$SKIP_TYPES" <<'PY' || true
import json, sys, time, datetime

with open(sys.argv[1]) as fh:
    raw = fh.read().strip()
now = float(sys.argv[2])
threshold = float(sys.argv[3])
skip = set(sys.argv[4].split())

try:
    beads = json.loads(raw)
except json.JSONDecodeError as e:
    try:
        beads = json.loads(raw[:e.pos])
    except Exception:
        sys.exit(0)
except Exception:
    sys.exit(0)

if not isinstance(beads, list):
    sys.exit(0)

def parse_epoch(s):
    if not s:
        return None
    s = s.strip()
    try:
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            return time.mktime(dt.timetuple())
        return dt.timestamp()
    except Exception:
        return None

CURRENT_IDS = set()
for b in beads:
    if not isinstance(b, dict):
        continue
    bead_id = b.get("id") or ""
    if not bead_id:
        continue
    itype = (b.get("issue_type") or b.get("type") or "").lower()
    if itype in skip:
        continue
    updated = (b.get("updated_at") or b.get("updated") or b.get("updatedAt") or "")
    epoch = parse_epoch(updated)
    if epoch is None:
        continue
    age = now - epoch
    if age < threshold:
        print("ok|%s" % bead_id)  # not stuck, but emit ID for GC step
        continue
    assignee = (b.get("assignee") or b.get("owner") or "")
    title = (b.get("title") or b.get("summary") or "?")[:80].replace("|", "_")
    labels = b.get("labels") or []
    labels_str = ",".join(labels) if isinstance(labels, list) else str(labels)
    # ga-nrkh92 (critério f): metadata declarada de janela de operação —
    # sanitizada como title (sem "|"/newline), vazio se ausente/não-string.
    meta = b.get("metadata") or {}
    aw = meta.get("gc.active_window") if isinstance(meta, dict) else None
    active_window = str(aw or "").replace("|", "_").replace("\n", " ")
    print("stuck|%s|%s|%d|%s|%s|%s" % (bead_id, assignee, int(age), title, labels_str, active_window))
PY
)"
rm -f "$TMP_BEADS"

# Build set of all current in_progress bead IDs (for GC of state files)
ALL_INPROGRESS_IDS=""
STUCK_ITEMS=""
while IFS= read -r line; do
    [ -z "$line" ] && continue
    kind="${line%%|*}"
    rest="${line#*|}"
    bead_id="${rest%%|*}"
    [ -z "$bead_id" ] && continue
    ALL_INPROGRESS_IDS="$ALL_INPROGRESS_IDS $bead_id"
    if [ "$kind" = "stuck" ]; then
        STUCK_ITEMS="$STUCK_ITEMS
$rest"
    fi
done <<< "$STUCK_LIST"

# GC: remove state files for beads no longer in in_progress
for sf in "$ESCDIR"/*; do
    [ -f "$sf" ] || continue
    bn="$(basename "$sf")"
    if ! printf '%s' " $ALL_INPROGRESS_IDS " | grep -F " $bn " >/dev/null; then
        log "$bn: no longer in_progress (closed/advanced) — clearing escalation state"
        rm -f "$sf"
    fi
done

# GC (ga-0xmxt): same cleanup for the per-bead token-sample state — a bead
# that closes or advances shouldn't leave its last-seen-token-count file
# behind forever.
for tf in "$TOKDIR"/*; do
    [ -f "$tf" ] || continue
    bn="$(basename "$tf")"
    if ! printf '%s' " $ALL_INPROGRESS_IDS " | grep -F " $bn " >/dev/null; then
        rm -f "$tf"
    fi
done

# GC (ga-nrkh92): same cleanup for the per-bead idle-resume state — a bead
# that closes or advances shouldn't leave a stale "nudged at T" marker
# behind for a future, unrelated stuck episode to misread as already-nudged.
for rf in "$RESUMEDIR"/*; do
    [ -f "$rf" ] || continue
    bn="$(basename "$rf")"
    if ! printf '%s' " $ALL_INPROGRESS_IDS " | grep -F " $bn " >/dev/null; then
        rm -f "$rf"
    fi
done

if [ -z "$STUCK_ITEMS" ]; then
    log "no stuck beads (all in_progress beads updated within ${STUCK_AGENT_SEC}s)"
    exit 0
fi

# human_turn_count (ga-fkc1vx): beads suppressed by human_turn_label_present
# below, reported in a separate RESUMO line after the loop — never silently
# dropped from the report (precedent: gate-orphaned-label-watchdog.sh's
# park_count, ga-cjk1j). This is a top-level (non-function) script, and the
# loop below runs via `<<<` (a here-string), NOT a piped `| while` — so it
# does NOT spawn a subshell, and increments inside the loop are visible here.
human_turn_count=0
# scheduled_crew_count (ga-dyf4fb): same contract as human_turn_count above —
# beads exempted because their assignee is a scheduled-session crew with no
# live session between touchpoints, reported in RESUMO, never silently dropped.
scheduled_crew_count=0
# canonical_park_count (ga-9ozbby): same contract as human_turn_count above —
# beads suppressed by canonical_park_label_present() below (parked per
# scripts/bead_state.py's canonical vocabulary, outside the narrow human-turn
# subset), reported in RESUMO, never silently dropped.
canonical_park_count=0
# _AGENT_STUCK_PARK_VOCAB (gate fix, ga-9ozbby): fetched ONCE here, at the top
# level, before the per-bead loop starts — then threaded into every
# canonical_park_label_present() call below as an explicit argument. This is
# the actual fetch-once mechanism (see canonical_park_vocab_json()'s own
# comment above for why calling it via `$(...)` from inside the loop would
# NOT cache across iterations).
_AGENT_STUCK_PARK_VOCAB="$(canonical_park_vocab_json)"

# ── Process each stuck bead ───────────────────────────────────────────────────
while IFS='|' read -r bead_id assignee age_secs title labels active_window; do
    [ -z "$bead_id" ] && continue

    age_min=$(( age_secs / 60 ))
    sf="$ESCDIR/$bead_id"

    # Cooldown: skip if already escalated within COOLDOWN_SEC
    if [ -f "$sf" ]; then
        last_esc="$(head -1 "$sf" 2>/dev/null || echo 0)"
        since_esc=$(( now - last_esc ))
        if [ "$since_esc" -lt "$COOLDOWN_SEC" ]; then
            remaining=$(( (COOLDOWN_SEC - since_esc) / 60 ))
            log "$bead_id: stuck ${age_min}min — already escalated ${since_esc}s ago (cooldown ${remaining}min remaining)"
            continue
        fi
    fi

    # In-gate skip (ga-n937 — follow-up to ga-hehi): a bead sitting in the
    # quality gate has NO builder session by design (the builder already
    # finished and exited), so signal 2 above never proves anything for it —
    # it always falls into the "absent session" branch and would escalate
    # every time the gate queue (routinely 29-38min; the gate's own stall
    # threshold is ~165min) exceeds STUCK_AGENT_SEC. Suppress (log-only, no
    # state file — a real stall on a later pass still escalates, undelayed)
    # when: (a) the bead carries a gate:* label (queued/reviewing/passed/
    # merging/…), OR (b) an OPEN type:quality-gate-marker in the HQ store
    # names it via source-bead:<id> (covers the case where the crew branch
    # was already pruned but the marker still owns the bead). EXCEPT
    # gate:needs-fix — there a fixer SHOULD be working; frozen is a real
    # stall and must still escalate.
    if gate_label_present "$labels" || bead_has_open_gate_marker "$bead_id"; then
        # ga-lxk26: BEFORE suppressing, check whether the bead's ACTIVE
        # gate-run has a reviewer session confirmed BLOCKED on a
        # permission-confirmation dialog. The ga-n937 suppression above is
        # correct for "gate queue has no builder" — the defect was
        # suppressing before ever asking whether a human is silently
        # blocking the gate. Escalates with the SAME differentiated
        # BLOQUEADO-EM-PROMPT message the assignee-path below already sends
        # (build_permission_prompt_body/send_escalation), and respects the
        # same COOLDOWN via $sf. Any unconfirmed/unresolvable case (no
        # running gate-run, reviewer working normally, queue simply parked)
        # falls through to the unchanged ga-n937 suppression right below —
        # this check only ever LIFTS suppression on a positive, confirmed
        # signal, never reintroducing the noise ga-n937 killed.
        gate_reviewer_sess="$(gate_reviewer_permission_prompt_session "$bead_id" 2>/dev/null || true)"
        if [ -n "$gate_reviewer_sess" ]; then
            gate_observed_at="$(date '+%Y-%m-%d %H:%M:%S')"
            gate_blocked_cmd="$(permission_prompt_blocked_command "$gate_reviewer_sess" 2>/dev/null || true)"
            [ -z "$gate_blocked_cmd" ] && gate_blocked_cmd="(comando não determinado — veja gc session peek $gate_reviewer_sess --lines 40)"
            log "$bead_id: EM GATE mas reviewer $gate_reviewer_sess BLOQUEADO-EM-PROMPT ${age_min}min — NÃO suprimindo (ga-lxk26): comando=[$gate_blocked_cmd]"
            gate_failure_markers=""
            if printf '%s' "$labels" | grep "gate:needs-human" >/dev/null; then
                gate_failure_markers="${gate_failure_markers}gate:needs-human "
            fi
            if printf '%s' "$labels" | grep "story:blocked" >/dev/null; then
                gate_failure_markers="${gate_failure_markers}story:blocked "
            fi
            [ -z "$gate_failure_markers" ] && gate_failure_markers="nenhum"
            gate_body="$(build_permission_prompt_body "$bead_id" "$title" "(bead sem assignee — EM GATE; reviewer=$gate_reviewer_sess)" "$gate_reviewer_sess" "$gate_blocked_cmd" "$age_min" "$gate_failure_markers" "$gate_observed_at")"
            send_escalation "$bead_id" "$title" "$labels" "$age_min" "$gate_reviewer_sess" "1" "Agente BLOQUEADO EM PROMPT (1 tecla resolve)" "$gate_body" "$sf"
            continue
        fi
        log "$bead_id: bead.updated_at parado ${age_min}min mas EM GATE (labels=$labels) — SUPRIMINDO escalação (sem builder por design, ga-n937)"
        continue
    fi

    # pool:refused:* (ga-5o2mj6): a worker that refused this bead already
    # exited by design (see pool_refused_label_present above) — the
    # assignee session is gone on purpose and "no progress" never resolves
    # on its own. Runs before the assignee-empty/session-health checks below
    # since a refused bead keeps its original assignee (the now-exited
    # worker) and would otherwise fall straight into the absent-session
    # escalation path, repaging forever for a state nothing but a human/
    # engine-window follow-up can change.
    if pool_refused_label_present "$labels"; then
        log "$bead_id: bead.updated_at parado ${age_min}min — label pool:refused:* presente (labels=$labels) — SUPRIMINDO escalação (recusado por design, aguardando follow-up, ga-5o2mj6)"
        continue
    fi

    # Human-turn label present (ga-fkc1vx): the bead itself declares it's
    # parked awaiting a HUMAN decision (next-action:athos/story:needs-
    # approval/story:refino-escalado/gate:needs-human:product) — a
    # property of the BEAD, independent of whether the assignee's session
    # is alive. Runs before the assignee-empty/session-health checks below
    # for the same reason as pool_refused_label_present just above: it
    # must win before the "session absent" branch ever gets a chance to
    # escalate. Counted separately (human_turn_count) and reported in the
    # run summary instead of silently vanishing from the report —
    # precedent: gate-orphaned-label-watchdog.sh's park_count (ga-cjk1j).
    if human_turn_label_present "$labels"; then
        human_turn_count=$((human_turn_count + 1))
        log "$bead_id: bead.updated_at parado ${age_min}min — label de turno-do-humano presente (labels=$labels) — SUPRIMINDO escalação (bead parado por design aguardando decisão do Athos, ga-fkc1vx)"
        continue
    fi

    # Canonical PARK label present (ga-9ozbby): the bead carries a label
    # from scripts/bead_state.py's canonical PARK vocabulary (waiting-on:*,
    # next-action:mayor, blocked*, pilot:held, depends-on:*, needs:engine-
    # window, story:blocked, ...) — broader than human_turn_label_present
    # just above, which only recognizes the subset that routes to the
    # human/Athos queue specifically. Runs right after it, for the same
    # reason: must win before the assignee-empty/session-health escalation
    # branches below ever get a chance to fire. Counted separately
    # (canonical_park_count) and reported in the run summary — never
    # silently dropped, same precedent as human_turn_count above.
    if canonical_park_label_present "$labels" "$_AGENT_STUCK_PARK_VOCAB"; then
        canonical_park_count=$((canonical_park_count + 1))
        log "$bead_id: bead.updated_at parado ${age_min}min — label de PARK canônico presente (labels=$labels) — SUPRIMINDO escalação (bead parado por design aguardando decisão externa, ga-9ozbby)"
        continue
    fi

    # Empty/absent assignee on an in_progress bead (ga-79vq): there's no name
    # to check — not a confirmed-dead session, just an INDETERMINATE owner.
    # Before this fix, the session-health block below (gated on `-n
    # "$assignee"`) never ran, so live_session_name and transcript_state both
    # stayed "" — matching neither "advancing" nor "unknown" further down,
    # falling through both guards straight into escalation. Same error-vs-
    # empty conflation this script has fixed before (ga-2tpd, ga-4tmc;
    # ga-p5q3 root class): "don't know who owns this" and "owner confirmed
    # dead" produced the same outcome. Concretely: a bead's assignee can be
    # cleared mid-flight (inflight-reclaim-guard, a raw `bd update`, ...)
    # while the real owner — findable only via crew:<name>/gc.routed_to,
    # which this probe doesn't resolve — keeps working (wa-ka2lm escalated 3x
    # against a live thies-wa-gam257). Suppress on unknown, like the other
    # tri-state fail-safes below.
    if [ -z "$assignee" ]; then
        log "$bead_id: bead.updated_at parado ${age_min}min — assignee vazio/ausente — dono indeterminável (não confirmado morto) — SUPRIMINDO escalação (fail-safe ga-79vq)"
        continue
    fi

    # Human-assigned bead (ga-tiwmm): "sessão ausente" é o estado normal e
    # permanente pra um assignee que nunca ia ter sessão de agente. Precisa
    # rodar ANTES dos guards de SESSIONS_QUERY_FAILED/session-health/
    # transcript abaixo — todos só disparam quando live_session_name está
    # setado, o que um assignee humano nunca faz, então sem este guard a
    # execução cai direto na escalação (era exatamente o bug).
    if is_human_assignee "$assignee"; then
        log "$bead_id: bead.updated_at parado ${age_min}min — assignee=$assignee é identidade humana (sem agent session-template) — SUPRIMINDO escalação (fail-safe ga-tiwmm: trabalho manual humano, não agente travado)"
        continue
    fi

    # ga-2tpd fix (part 2): the session-list query failed this whole pass —
    # this assignee's session state was never actually checked. Suppress
    # rather than fall through to "AUSENTE" (see SESSIONS_QUERY_FAILED note
    # above). Unassigned beads have no session to fail to check, so they
    # are unaffected and keep escalating on updated_at alone.
    if [ "$SESSIONS_QUERY_FAILED" = "1" ] && [ -n "$assignee" ]; then
        log "$bead_id: bead.updated_at parado ${age_min}min — 'gc session list' falhou/vazio nesta passada — estado de sessão de $assignee DESCONHECIDO (não confirmado ausente) — SUPRIMINDO escalação (fail-safe ga-2tpd)"
        continue
    fi

    # Session health check for assignee
    sess_status="ausente/desconhecida"
    live_session_name=""
    if [ -n "$assignee" ]; then
        if printf '%s\n' "$ACTIVE_SESSIONS" | grep -x "$assignee" >/dev/null; then
            sess_status="ativa (responde ao session list)"
            live_session_name="$assignee"
        else
            # Also try prefix match (gawisp-form)
            base_tmpl="${assignee%%-gawisp*}"
            gawisp_match="$(printf '%s\n' "$ACTIVE_SESSIONS" | grep "^${base_tmpl}" | head -1)"
            if [ -n "$gawisp_match" ]; then
                sess_status="ativa (gawisp-form: $gawisp_match)"
                live_session_name="$gawisp_match"
            else
                sess_status="AUSENTE (nenhuma sessão ativa com nome '$assignee')"
            fi
        fi
    fi

    # Transcript-progress gate (ga-hehi; tri-state hardened by ga-4tmc): a
    # live session alone never proved progress, and a FAILED progress query
    # must never be read as a CONFIRMED freeze (ga-p5q3 root class — error
    # and empty must not collapse to the same value). Only a transcript
    # CONFIRMED frozen (rc=1: query succeeded, no live progress found) falls
    # through to escalate below; both CONFIRMED advancing (rc=0) and UNKNOWN
    # (rc=2: the query itself failed — e.g. crew/dog sessions where `gc
    # session logs` returns an {"ok":false,...} envelope) suppress — log-only,
    # no state file write, so a real freeze on a later pass still escalates
    # normally, undelayed by this suppression.
    transcript_state=""
    if [ -n "$live_session_name" ]; then
        transcript_is_advancing "$live_session_name"
        case "$?" in
            0) transcript_state="advancing" ;;
            1) transcript_state="frozen" ;;
            *) transcript_state="unknown" ;;
        esac
    else
        # ga-v6ols: the batch `gc session list` scan above and this
        # per-session `gc session logs` probe are two INDEPENDENT queries —
        # live evidence showed a session confirmed active by hand (`gc
        # session list`) and a transcript written 6s earlier, yet THIS
        # script's own batch scan the SAME pass logged "sess=AUSENTE" for
        # it. ga-2tpd's SESSIONS_QUERY_FAILED (above) only catches the
        # batch call FAILING outright (nonzero exit/empty/unparseable) —
        # it does not catch the batch call SUCCEEDING with a stale or
        # incomplete list, which is what the evidence points at. Before
        # this fix, "not found in the batch scan" skipped this probe
        # entirely (transcript_state stayed "" here and fell straight
        # through to escalation below).
        #
        # AC1 of ga-v6ols keeps "não-encontrada" (batch-confirmed-absent) a
        # valid, non-suppressing state on its own — only
        # "não-consegui-consultar" (SESSIONS_QUERY_FAILED, above) suppresses
        # by itself; a genuinely-dead assignee with an unreadable transcript
        # must still escalate (AC4 — T15/T27 below lock this in). So this
        # probe only ACTS when it affirmatively CONTRADICTS the batch
        # "not found" verdict: proof of a live/advancing transcript (or,
        # weaker, a resolvable-but-stale one) is new information the batch
        # scan alone didn't have. An inconclusive probe (ok:false — the
        # same "no session file found" shape ga-4tmc found for otherwise-
        # live crew/dog sessions) adds nothing, so it does not override an
        # already-correct default — per AC2 the two signals are still
        # consulted independently either way, this just doesn't let an
        # unproven result overturn a state that was already settled.
        #
        # ga-5o2mj6: tried collapsing this inconclusive case straight to
        # "unknown" first — measured empirically, that's WAY too strong: it
        # silently disables escalation for the daemon's single most common
        # and foundational case (a genuinely dead assignee with literally no
        # session anywhere — T2/T6/T15/T19/T20/T27/T47/... broke, 18 tests,
        # not just the 3 this bug is actually about). AC1/AC4 of ga-v6ols
        # stand for that case: "não-encontrada" alone still escalates below,
        # unchanged. What's added here is narrower — see
        # session_exists_via_peek() above: when the direct probe is ALSO
        # inconclusive, try ONE more, structurally-independent read before
        # accepting "não-encontrada". `gc session peek` doesn't share
        # whatever enumeration/transcript-path machinery the other two draw
        # on — live evidence showed exactly this combination (batch miss +
        # inconclusive logs probe) on wa-worker-adhoc-d3e966bf09, a session
        # `gc session list`/`peek` by hand confirmed active 46min in. An
        # affirmative peek here means we now have positive evidence the
        # assignee EXISTS (just not whether its transcript is fresh) — mark
        # UNKNOWN (suppress, fail-safe) instead of escalating against
        # evidence we now hold. Peek ALSO failing changes nothing: falls
        # through to the unchanged AC1/AC4 escalation, exactly as before
        # this fix.
        #
        # ga-mq7hd: before probing with the bare alias, try ONE fresh,
        # independent re-resolution of the gawisp-qualified name — see
        # resolve_live_session_name() above. If it resolves, the deeper
        # probes below use the RESOLVED name instead of the bare alias
        # (probe_name), giving them a real chance to match a session that
        # the initial batch snapshot missed because it registered mid-pass.
        # If it doesn't resolve (query failed, or genuinely no match),
        # probe_name stays the bare alias — byte-identical to the
        # pre-ga-mq7hd behavior below.
        probe_name="$assignee"
        resolved_name="$(resolve_live_session_name "$assignee")"
        if [ -n "$resolved_name" ]; then
            probe_name="$resolved_name"
            sess_status="$sess_status — reconsulta independente resolveu nome qualificado: $resolved_name (ga-mq7hd)"
        fi
        transcript_is_advancing "$probe_name"
        case "$?" in
            0)
                transcript_state="advancing"
                live_session_name="$probe_name"
                sess_status="$sess_status — checagem direta (gc session logs $probe_name) contradiz: transcript ADVANCING (ga-v6ols)"
                ;;
            1)
                transcript_state="frozen"
                live_session_name="$probe_name"
                sess_status="$sess_status — checagem direta (gc session logs $probe_name): transcript CONGELADO (ga-v6ols)"
                ;;
            *)
                if session_exists_via_peek "$probe_name"; then
                    transcript_state="unknown"
                    sess_status="$sess_status — checagem direta (gc session peek $probe_name) contradiz: sessão EXISTE (ga-5o2mj6)"
                fi
                # else: inconclusive on all three reads — no new evidence;
                # "não-encontrada" stands, escalation path below unchanged
                # (AC1/AC4)
                ;;
        esac
    fi

    if [ "$transcript_state" = "advancing" ]; then
        # ga-nrkh92: se havia um nudge de retomada pendente pra este bead, o
        # transcript voltando a avançar É a prova de que funcionou — limpa o
        # estado pra um episódio de ociosidade FUTURO começar do zero (não
        # pular direto pra "grace esgotado" com um nudged_at velho).
        if [ -f "$RESUMEDIR/$bead_id" ]; then
            log "$bead_id: transcript voltou a avançar após retomada — RESOLVIDO (ga-nrkh92), limpando estado de retomada"
            rm -f "$RESUMEDIR/$bead_id"
        fi
        log "$bead_id: bead.updated_at parado ${age_min}min mas transcript de $live_session_name avançando (escrita <${TRANSCRIPT_FRESH_SEC}s) — sess=$sess_status — SUPRIMINDO escalação (trabalho longo legítimo)"
        continue
    fi
    if [ "$transcript_state" = "unknown" ]; then
        # ga-5o2mj6: ${live_session_name:-$assignee} (not the bare
        # variable) — in the fallback/direct-probe branch above,
        # live_session_name is still "" when this fires (only the 0/1 cases
        # set it), so the bare variable printed an empty session name here.
        # Also now logs sess=$sess_status (previously omitted here, unlike
        # the "advancing" suppression log line below) — needed so the
        # session_exists_via_peek() contradiction note actually surfaces
        # instead of being silently swallowed by an otherwise-generic
        # DESCONHECIDO line.
        log "$bead_id: bead.updated_at parado ${age_min}min — 'gc session logs ${live_session_name:-$assignee}' falhou (ok:false/sem resposta) — transcript DESCONHECIDO (não confirmado congelado) — sess=$sess_status — SUPRIMINDO escalação (fail-safe ga-4tmc: pergunta que falha nunca vira veredito de vazio)"
        continue
    fi

    # wa-y0620 (narrowed by ga-dyf4fb): only a PENDING AskUserQuestion is a
    # structurally-provable "awaiting human" shape now — see
    # session_awaiting_human_input() above for what changed and why.
    if [ "$transcript_state" = "frozen" ] && session_awaiting_human_input "$live_session_name"; then
        log "$bead_id: bead.updated_at parado ${age_min}min — transcript de $live_session_name CONGELADO mas último turno terminou AGUARDANDO HUMANO (AskUserQuestion pendente) — SUPRIMINDO escalação (fail-safe wa-y0620: aguardando-humano ≠ travado)"
        continue
    fi

    # ga-dyf4fb (redesign pelo guia Opus 5.5): classifica a FORMA do turno
    # congelado uma vez — recusa e end_turn-com-texto-puro agora têm
    # tratamento próprio em vez de caírem no ramo genérico removido acima.
    # Só avaliado com transcript já confirmado congelado (mesmo portão do
    # check logo acima). Ver classify_frozen_turn() no topo do arquivo.
    frozen_turn_kind="" frozen_turn_category="" frozen_turn_text=""
    if [ "$transcript_state" = "frozen" ] && [ -n "$live_session_name" ]; then
        IFS='|' read -r frozen_turn_kind frozen_turn_category frozen_turn_text <<< "$(classify_frozen_turn "$live_session_name")"
    fi

    if [ "$frozen_turn_kind" = "REFUSAL" ]; then
        # ga-dyf4fb ponto 4: recusa é problema de PROMPT, não ociosidade —
        # nunca "continue" por cima dela (pede pro modelo repetir
        # exatamente o que ele já recusou), e nunca vira escalação genérica
        # de ocioso (o conserto fica no prompt/formula, não no agente).
        # Alerta próprio, mesmo cooldown por bead ($sf) que as demais.
        refusal_body="$(cat <<BODY
CAMADA 2 — AGENTE RECUSOU (não é ociosidade): o último turno de
$live_session_name terminou em stop_reason=refusal, categoria:
${frozen_turn_category:-desconhecida}.

Bead:      $bead_id — $title
Assignee:  $assignee
Sessão:    $live_session_name
Categoria: ${frozen_turn_category:-desconhecida}
Último texto do agente: ${frozen_turn_text:-(vazio)}

Isto NÃO é um agente travado — é o classificador do modelo recusando
continuar. Retomar ("continue") sobre uma recusa só repete a mesma recusa.
O conserto fica no PROMPT/formula deste agente, não no agente em si (ex.:
categoria reasoning_extraction = o prompt pediu o raciocínio interno —
use display summarized e leia os blocos de thinking, não peça o texto
bruto do raciocínio).

AÇÃO SUGERIDA:
1. gc session peek $live_session_name --lines 40 — confirme a recusa
2. Releia o prompt/formula que gerou este turno e ajuste o pedido
3. Reatribua ou reinicie o bead SOMENTE depois de corrigir o prompt

(Daemon: agent-stuck-escalation · ga-qw3p.2 · categoria de recusa: ga-dyf4fb)
BODY
)"
        log "$bead_id: RECUSA (stop_reason=refusal, categoria=${frozen_turn_category:-desconhecida}) de $live_session_name — escalando (revisão de prompt, não retomada) (ga-dyf4fb)"
        send_escalation "$bead_id" "$title" "$labels" "$age_min" "$assignee" "2" "Agente RECUSOU (revise o prompt)" "$refusal_body" "$sf"
        continue
    fi

    if [ "$frozen_turn_kind" = "TEXT" ] && session_weakly_active_elsewhere "$live_session_name"; then
        # ga-dyf4fb ponto 5: crew persistente ativo NOUTRA frente (sessão
        # tocada recentemente, só não neste bead) — sinal FRACO, log-only.
        # NÃO manda resume-nudge (interromperia trabalho real noutro
        # assunto) nem mail (Mayor provavelmente nem precisa agir).
        log "$bead_id: bead.updated_at parado ${age_min}min — transcript de $live_session_name CONGELADO neste bead mas sessão ATIVA NOUTRA FRENTE (escrita < ${CREW_ELSEWHERE_ACTIVE_SEC}s) — sinal FRACO, sem resume/escalação (ga-dyf4fb)"
        continue
    fi

    # ga-0xmxt: transcript CONFIRMED frozen + session alive is STILL not
    # proof of a hang when the turn itself is simply LONG — see the header
    # doc (item 7) and the two helper functions above for the full
    # rationale. Two independent, externally-observable signals, checked in
    # order: (a) a tool call is actively in flight; (b) the CLI's streaming
    # token counter is present and CHANGED since the last sample — rose OR
    # fell, since a fall can legitimately happen when the pane's last line
    # switches from the main turn's counter to an active subagent's own
    # counter (gate fix-attempt-2) — or this is the first sample ever taken
    # for this bead — one grace pass.
    if [ "$transcript_state" = "frozen" ] && [ -n "$live_session_name" ]; then
        if pane_shows_active_child_process "$live_session_name"; then
            log "$bead_id: bead.updated_at parado ${age_min}min — transcript de $live_session_name CONGELADO mas pane confirma processo filho ativo (shell/tool em execução) — SUPRIMINDO escalação (fail-safe ga-0xmxt: meio de turno)"
            continue
        fi
        _tok="$(pane_extract_token_count "$live_session_name" 2>/dev/null || true)"
        if [ -n "$_tok" ] && tokens_rising_or_first_sample "$bead_id" "$_tok"; then
            log "$bead_id: bead.updated_at parado ${age_min}min — transcript de $live_session_name CONGELADO mas contador de tokens do pane em ${_tok}k (mudou desde a última amostra — subiu ou desceu —, ou primeira amostra) — SUPRIMINDO escalação (fail-safe ga-0xmxt: meio de turno)"
            continue
        fi
    fi

    # pane_shows_permission_prompt (ga-iog1v / AC1+AC2 de ga-q640n): diferente
    # do check acima (que SUPRIME quando o turno terminou limpo), aqui o
    # turno ainda tem um tool_use PENDENTE — a escalação abaixo vai disparar
    # de qualquer forma (nenhum "continue" aqui). O que muda é SÓ a
    # mensagem: se o pane confirma um diálogo de permissão aberto, a
    # mensagem genérica "sem progresso" vira BLOQUEADO-EM-PROMPT + comando
    # exato + pane — porque aqui basta 1 tecla, não um kill/reclaim.
    permission_prompt_detected=0
    blocked_cmd=""
    observed_at=""
    if [ "$transcript_state" = "frozen" ] && [ -n "$live_session_name" ] && pane_shows_permission_prompt "$live_session_name"; then
        permission_prompt_detected=1
        observed_at="$(date '+%Y-%m-%d %H:%M:%S')"
        blocked_cmd="$(permission_prompt_blocked_command "$live_session_name" 2>/dev/null || true)"
        [ -z "$blocked_cmd" ] && blocked_cmd="(comando não determinado — veja gc session peek $live_session_name --lines 40)"
    fi

    transcript_note="n/d (sem sessão viva)"
    [ "$transcript_state" = "frozen" ] && transcript_note="CONGELADO (sem escrita há >=${TRANSCRIPT_FRESH_SEC}s)"

    # Failure markers present?
    failure_markers=""
    if printf '%s' "$labels" | grep "gate:needs-human" >/dev/null; then
        failure_markers="${failure_markers}gate:needs-human "
    fi
    if printf '%s' "$labels" | grep "story:blocked" >/dev/null; then
        failure_markers="${failure_markers}story:blocked "
    fi
    [ -z "$failure_markers" ] && failure_markers="nenhum"

    if [ "$permission_prompt_detected" = "1" ]; then
        # Inalterado (ga-iog1v/ga-q640n): diálogo de permissão tem remédio
        # próprio (1 tecla), já documentado na própria mensagem — não é o
        # caso "ocioso, precisa de retomada" que ga-nrkh92 endereça abaixo.
        log "$bead_id: BLOQUEADO-EM-PROMPT ${age_min}min — assignee=$assignee sess=$sess_status comando=[$blocked_cmd] labels=$labels"
        body="$(build_permission_prompt_body "$bead_id" "$title" "$assignee" "$live_session_name" "$blocked_cmd" "$age_min" "$failure_markers" "$observed_at")"
        send_escalation "$bead_id" "$title" "$labels" "$age_min" "$assignee" "1" "Agente BLOQUEADO EM PROMPT (1 tecla resolve)" "$body" "$sf"
        continue
    fi

    # ga-dyf4fb (Mayor 25/09): crew com sessão AGENDADA e NENHUMA sessão viva
    # agora — entre touchpoints não existe sessão pra retomar nem pra estar
    # "travada", então isto não é travamento. Só chega aqui com sessão
    # confirmadamente ausente (todos os probes acima já falharam em achá-la),
    # então uma sessão viva-e-congelada de peter-wa durante o touchpoint segue
    # pelos ramos normais abaixo. Limitado por idade: um bead mais velho que
    # SCHEDULED_CREW_MAX_GAP_SEC sobreviveu a um ciclo inteiro de touchpoints e
    # volta a escalar. FAIL-OPEN: se $age_secs/o teto não forem numéricos o
    # `[ -lt ]` falha (rc=2) e cai na escalação normal — nunca suprime por
    # dado ilegível. Log-only + contador no RESUMO, sem mail/notify/estado.
    if [ -z "$live_session_name" ] \
        && sched_label="$(scheduled_crew_label "$assignee")" \
        && [ "$age_secs" -lt "$SCHEDULED_CREW_MAX_GAP_SEC" ] 2>/dev/null; then
        scheduled_crew_count=$((scheduled_crew_count + 1))
        log "$bead_id: bead.updated_at parado ${age_min}min — assignee=$assignee é crew com sessão AGENDADA (touchpoint agendado: $sched_label) e não há sessão viva agora — SUPRIMINDO escalação (esperado entre touchpoints; teto ${SCHEDULED_CREW_MAX_GAP_SEC}s, ga-dyf4fb)"
        continue
    fi

    log "$bead_id: STUCK ${age_min}min — assignee=$assignee sess=$sess_status transcript=$transcript_note labels=$labels"

    # ga-nrkh92: sem sessão viva pra retomar (assignee confirmado
    # ausente/morto, não apenas ocioso) — não há pane pra acordar. Escala
    # direto, comportamento IDÊNTICO ao de antes desta mudança.
    if [ -z "$live_session_name" ]; then
        body="$(cat <<BODY
CAMADA 2 — ESCALAÇÃO AUTOMÁTICA: bead in_progress sem ESCRITA detectada há
${age_min}min. Isto NÃO é confirmação de travamento — pode ser falso
positivo (raciocínio longo, subagente ativo) que os sinais automáticos
disponíveis nesta passada não conseguiram provar nem descartar. CONFIRME
antes de agir.

Bead:      $bead_id — $title
Assignee:  ${assignee:-'(não atribuído)'}
Sem update há: ${age_min} minutos (limiar: $(( STUCK_AGENT_SEC / 60 )) min)
Sessão:    $sess_status
Transcript: $transcript_note
Marcadores de falha: $failure_markers

Nenhuma sessão viva encontrada — não há pane pra tentar retomada automática
(ga-nrkh92); o assignee está ausente/morto, não apenas ocioso.

AÇÃO SUGERIDA (nesta ordem — passo 1 é obrigatório antes de qualquer ação destrutiva):
1. gc session peek ${assignee:-<assignee>} — confirme se realmente travado ou só lento/em turno longo
2. gc bd show $bead_id — veja estado atual do bead
3. SÓ DEPOIS de confirmar no passo 1 que não há atividade real: shutdown-dance (3 nudges via dog pool) ou kill+re-despache. Matar uma sessão ativa descarta o raciocínio e o contexto já carregados.
4. Se misroute: circuit-break (gate:needs-human) e reassinalação ao dono correto
5. Se bead avançou mas updated_at não se moveu: update manual para parar alertas

Limiar configurável via STUCK_AGENT_SEC (atual: ${STUCK_AGENT_SEC}s).
(Daemon: agent-stuck-escalation · ga-qw3p.2 · falso-positivo de turno longo: ga-0xmxt)
BODY
)"
        send_escalation "$bead_id" "$title" "$labels" "$age_min" "$assignee" "0" "Agente travado" "$body" "$sf"
        continue
    fi

    # ga-nrkh92, critério f: janela de operação declarada — fora dela,
    # ociosidade é esperada e correta. Checado só aqui (ponto em que uma
    # AÇÃO seria tomada), não repetido a cada ciclo de espera. Limitação
    # conhecida e aceita: se a janela FECHAR entre o nudge e o fim do
    # prazo, a re-abertura pode ler um nudged_at velho como "sem resposta"
    # — sem custo real hoje porque nenhum bead na cidade usa esta metadata
    # ainda (levantamento em ga-nrkh92).
    if now_outside_active_window "$active_window"; then
        log "$bead_id: fora da janela de operação declarada ($active_window) — ociosidade esperada, NÃO retomando nem escalando (ga-nrkh92 critério f)"
        continue
    fi

    # ga-nrkh92, critério b: corrobora ociosidade REAL via TIME acumulado do
    # pane antes de mandar qualquer retomada — %cpu não discrimina (é média
    # da vida do processo); TIME sim. As camadas 1-7 acima já cobrem os
    # sinais VISÍVEIS (indicador "Running…", contador de tokens); esta
    # camada cobre o computation silencioso que não deixa nenhum dos dois.
    pane_truly_idle "$live_session_name"
    _pti_rc=$?
    if [ "$_pti_rc" = "1" ]; then
        log "$bead_id: transcript CONGELADO mas TIME acumulado do pane mudou durante amostragem (${IDLE_CPU_SAMPLE_SEC}s) — SUPRIMINDO retomada/escalação (fail-safe ga-nrkh92: %cpu não discrimina, TIME sim)"
        continue
    fi
    # _pti_rc==0 (ocioso confirmado) OU ==2 (PID não resolvido/desconhecido)
    # seguem ambos em frente — ver docstring de pane_truly_idle() acima
    # pro porquê de "desconhecido" NÃO suprimir aqui.

    rf="$RESUMEDIR/$bead_id"
    nudged_at=""
    nudged_session=""
    nudge_count=0   # ga-dyf4fb: default for a FRESH episode (no $rf yet at all) — first nudge below is correctly attempt 1, not "already at cap"
    if [ -f "$rf" ]; then
        nudged_at="$(sed -n '1p' "$rf" 2>/dev/null || echo "")"
        nudged_session="$(sed -n '2p' "$rf" 2>/dev/null || echo "")"
        nudge_count="$(sed -n '3p' "$rf" 2>/dev/null || echo "")"
        # ga-dyf4fb (redesign ponto 2 — teto de retomadas por episódio): um
        # $rf EXISTENTE de só 2 linhas (gravado antes desta mudança, ou por
        # seed_resume_state em teste) não tem como saber quantas tentativas
        # já ocorreram — trata como JÁ NO TETO em vez de assumir zero,
        # preservando o comportamento pré-teto (uma retomada, depois
        # escala) pra qualquer estado legado/externo, em vez de
        # silenciosamente estender a espera de quem já esperava por uma
        # única tentativa. Só se aplica quando o ARQUIVO existe — a
        # ausência total de arquivo (acima) é um episódio novo, não legado.
        case "$nudge_count" in
            ''|*[!0-9]*) nudge_count="$RESUME_MAX_ATTEMPTS" ;;
        esac
    fi

    # ga-nrkh92 gate-fix (blocking issue 1): $rf is keyed only by bead_id —
    # if this bead was reassigned to a DIFFERENT live session while it
    # stayed in_progress (kill+re-despache, or a pool-slot respawn under a
    # reused name — dog-pool-slot-inherits-prior-incarnation-work), a nudge
    # recorded for the OLD session is not evidence the NEW session was ever
    # nudged. Reading it as such would let the grace clock start before the
    # new session's very first idle observation, escalating immediately
    # without this daemon ever attempting to wake it — silently defeating
    # ga-nrkh92's whole purpose for exactly the beads that already needed
    # one manual intervention. A missing/blank nudged_session (an
    # old-format single-line $rf, e.g. written before this fix) is NOT
    # treated as a mismatch — there is no evidence of reassignment either
    # way, so it falls through to the pre-existing elapsed-time check
    # unchanged.
    if [ -n "$nudged_at" ] && [ -n "$nudged_session" ] && [ "$nudged_session" != "$live_session_name" ]; then
        log "$bead_id: retomada anterior registrada p/ sessao '$nudged_session', atual e '$live_session_name' — bead foi reatribuido; tratando como primeira retomada pra esta sessao (ga-nrkh92 gate-fix, issue 1)"
        nudged_at=""
        nudge_count=0   # ga-dyf4fb: nova sessão, novo episódio de retomadas — zera o teto também
    fi

    if [ -z "$nudged_at" ]; then
        # Primeira vez vendo este bead ocioso nesta janela (ou reatribuído
        # p/ nova sessão, acima) — tenta acordar pelo canal interativo,
        # ainda NÃO escala.
        resume_attempt=$(( nudge_count + 1 ))
        resume_msg="[AUTO-RESUME ${resume_attempt}/${RESUME_MAX_ATTEMPTS}] Ocioso ha ${age_min}min com bead ${bead_id} in_progress. ANTES de agir: rode 'bd show ${bead_id}', releia seus ultimos comentarios e o git log/estado da branch, e reporte em 1-2 linhas onde parou e o que falta — nao refaca se ja estiver completo (aguardando gate/merge conta como completo)."
        # ga-nrkh92: cada ramo loga só o que REALMENTE aconteceu nele — um
        # log incondicional de "RETOMADA enviada" depois do if/else afirmaria
        # envio real mesmo em DRY_RUN, onde send_idle_resume nunca roda
        # (mesma classe de defeito que o self-audit deste gate existe pra
        # pegar: comentário/log prometendo mais do que o código ao lado faz).
        #
        # ga-nrkh92 gate-fix (attempt 5): a mesma disciplina vale pro
        # ARQUIVO de estado, não só pro log — e aqui o preço de errar é
        # maior. Até esta correção, o printf abaixo ficava FORA do
        # if/else, gravando $rf mesmo em DRY_RUN. Um preview (DRY_RUN=1,
        # "sem retomada real via tmux" por doutrina) deixava rastro
        # persistente de um nudge que nunca saiu; um pass REAL seguinte
        # pra esse mesmo bead+sessão lia esse nudged_at como genuíno (o
        # guard de reatribuição não pega isso — mesma sessão, sem
        # mismatch), e ao esgotar RESUME_GRACE_SEC escalava pro Mayor
        # afirmando "o daemon já tentou acordar esta sessão" — falso,
        # nenhuma retomada real foi enviada. Grava $rf só no ramo que
        # realmente tentou (else), como o log já fazia.
        if [ "$DRY_RUN" = "1" ]; then
            log "$bead_id: [DRY_RUN] retomada ${resume_attempt}/${RESUME_MAX_ATTEMPTS} NÃO enviada de verdade — teria chamado gc session nudge + tmux send-keys pra $live_session_name (ga-nrkh92)"
        else
            send_idle_resume "$live_session_name" "$resume_msg"
            log "$bead_id: RETOMADA ${resume_attempt}/${RESUME_MAX_ATTEMPTS} enviada a $live_session_name (nudge + tmux send-keys) — aguardando resposta até ${RESUME_GRACE_SEC}s (ga-nrkh92; teto ga-dyf4fb)"
            printf '%s\n%s\n%s\n' "$now" "$live_session_name" "$resume_attempt" > "$rf"
        fi
        continue
    fi

    elapsed_since_nudge=$(( now - nudged_at ))
    if [ "$elapsed_since_nudge" -lt "$RESUME_GRACE_SEC" ]; then
        log "$bead_id: retomada ${nudge_count}/${RESUME_MAX_ATTEMPTS} enviada há ${elapsed_since_nudge}s — aguardando resposta (prazo ${RESUME_GRACE_SEC}s, ga-nrkh92)"
        continue
    fi

    # ga-dyf4fb (redesign ponto 2 — teto de retomadas por episódio): prazo
    # esgotado e AINDA sob o teto — manda MAIS uma retomada em vez de
    # escalar direto. Só quando o teto (RESUME_MAX_ATTEMPTS) é atingido é
    # que cai pro bloco de escalação abaixo, inalterado.
    if [ "$nudge_count" -lt "$RESUME_MAX_ATTEMPTS" ]; then
        resume_attempt=$(( nudge_count + 1 ))
        resume_msg="[AUTO-RESUME ${resume_attempt}/${RESUME_MAX_ATTEMPTS}] Ocioso ha ${age_min}min com bead ${bead_id} in_progress, sem resposta a retomada(s) anterior(es). ANTES de agir: rode 'bd show ${bead_id}', releia seus ultimos comentarios e o git log/estado da branch, e reporte em 1-2 linhas onde parou e o que falta — nao refaca se ja estiver completo (aguardando gate/merge conta como completo)."
        if [ "$DRY_RUN" = "1" ]; then
            log "$bead_id: [DRY_RUN] retomada ${resume_attempt}/${RESUME_MAX_ATTEMPTS} NÃO enviada de verdade (ga-dyf4fb)"
        else
            send_idle_resume "$live_session_name" "$resume_msg"
            log "$bead_id: RETOMADA ${resume_attempt}/${RESUME_MAX_ATTEMPTS} enviada a $live_session_name (nudge + tmux send-keys) — aguardando resposta até ${RESUME_GRACE_SEC}s (ga-dyf4fb: teto ainda não atingido)"
            printf '%s\n%s\n%s\n' "$now" "$live_session_name" "$resume_attempt" > "$rf"
        fi
        continue
    fi

    # Teto de retomadas atingido (${RESUME_MAX_ATTEMPTS}) e o transcript
    # CONTINUA congelado (senão o bloco transcript_state=="advancing" acima
    # já teria suprimido antes de chegar aqui, e limpo este mesmo $rf) — a
    # retomada não funcionou. Escala UMA vez: send_escalation grava $sf, e
    # o cooldown no TOPO do loop (linhas ~979-988) impede reescalar nos
    # próximos ciclos até COOLDOWN_SEC — não precisa de um segundo flag
    # "escalated" aqui.
    unique_note="não determinado (sem acesso ao worktree da sessão)"
    _wd="$(session_work_dir "$live_session_name" 2>/dev/null || true)"
    if [ -n "$_wd" ]; then
        _n="$(has_unique_work "$_wd" 2>/dev/null || true)"
        case "$_n" in
            ''|*[!0-9]*) : ;;  # não determinado — não afirma nenhum dos dois lados (critério e)
            0) unique_note="nenhum — HEAD já está inteiramente em origin/main (git cherry por patch-id, não por ref não-mergeada)" ;;
            *) unique_note="${_n} commit(s) só nesta sessão (git cherry origin/main HEAD) — NÃO estão em origin/main ainda" ;;
        esac
    fi
    body="$(cat <<BODY
CAMADA 2 — ESCALAÇÃO AUTOMÁTICA: agente ocioso não respondeu à retomada
automática após ${RESUME_MAX_ATTEMPTS} tentativa(s) (ga-nrkh92; teto ga-dyf4fb).

Bead:      $bead_id — $title
Assignee:  $assignee
Sessão:    $live_session_name
Ocioso há: ${age_min} minutos
Retomadas enviadas: ${nudge_count}/${RESUME_MAX_ATTEMPTS} (última há $(( elapsed_since_nudge / 60 )) minutos, gc session nudge + tmux send-keys, sem resposta)
Último texto do agente: ${frozen_turn_text:-(nenhum — turno não terminou em texto puro; ver estado mid-tool-call abaixo)}
Trabalho não mergeado: $unique_note
Marcadores de falha: $failure_markers

O daemon já tentou acordar esta sessão sozinho (canal interativo — nudge +
tecla direta no pane), ${RESUME_MAX_ATTEMPTS} vez(es), e ela não reagiu no
prazo em nenhuma delas. Isto é DIFERENTE de um alerta genérico: já foi dada
a chance de responder antes de qualquer sugestão destrutiva.

AÇÃO SUGERIDA:
1. gc session peek $live_session_name --lines 60 — confira o estado atual do pane
2. Se ainda ocioso: shutdown-dance (3 nudges via dog pool) ou kill+re-despache
3. Se working mas devagar (turno realmente longo que escapou das camadas de supressão): bd comment $bead_id pra reduzir ruído futuro

Limiar configurável via STUCK_AGENT_SEC (atual: ${STUCK_AGENT_SEC}s) · retomada: RESUME_GRACE_SEC (atual: ${RESUME_GRACE_SEC}s) · teto: RESUME_MAX_ATTEMPTS (atual: ${RESUME_MAX_ATTEMPTS}).
(Daemon: agent-stuck-escalation · ga-qw3p.2 · retomada automática: ga-nrkh92 · teto de retomadas: ga-dyf4fb)
BODY
)"
    send_escalation "$bead_id" "$title" "$labels" "$age_min" "$assignee" "0" "Agente ocioso nao respondeu a retomada" "$body" "$sf"
    # ga-nrkh92 gate-fix (blocking issue 2): $rf ficava intocado apos esta
    # escalacao. Os dois unicos outros pontos que o limpam (GC no topo do
    # pass, e o ramo "transcript voltou a avancar") nunca rodam aqui — se o
    # transcript tivesse voltado a avancar, o bloco correspondente acima ja
    # teria dado `continue` bem antes deste ponto. Sem isso, um bead preso
    # por MAIS de um COOLDOWN_SEC (3h — o proprio cenario que originou este
    # bead: "3 crews travadas 7-13h", 2-4 janelas de cooldown) tinha cada
    # escalacao APOS a primeira pulando send_idle_resume: o cooldown suprime
    # reavaliacao por 3h; quando o bead reaparece, elapsed_since_nudge ja
    # esta horas alem de RESUME_GRACE_SEC, e escala de novo sem NUNCA tentar
    # retomar de novo — revertendo pro comportamento pre-ga-nrkh92 ("so
    # mail") em toda escalacao apos a primeira, o oposto do proposito do
    # bead. Limpar aqui faz a proxima reavaliacao (apos o cooldown) cair de
    # volta no ramo de primeira retomada — cada ciclo de escalacao ganha sua
    # propria tentativa de retomada fresca.
    rm -f "$rf"

done <<< "$STUCK_ITEMS"

# RESUMO (ga-fkc1vx AC2): report beads parked awaiting a human decision as a
# separate count instead of letting them vanish silently from the log —
# same shape as gate-orphaned-label-watchdog.sh's "PARK:" line (ga-cjk1j).
if [ "$human_turn_count" -gt 0 ]; then
    log "RESUMO: ${human_turn_count} bead(s) na fila do humano (next-action:athos/story:needs-approval/story:refino-escalado/gate:needs-human:product) — nao contam para escalacao (ga-fkc1vx)."
fi
if [ "$scheduled_crew_count" -gt 0 ]; then
    log "RESUMO: ${scheduled_crew_count} bead(s) de crew com sessao agendada sem sessao viva agora (SCHEDULED_CREWS=${SCHEDULED_CREWS}) — nao contam para escalacao enquanto < ${SCHEDULED_CREW_MAX_GAP_SEC}s (ga-dyf4fb)."
fi
if [ "$canonical_park_count" -gt 0 ]; then
    log "RESUMO: ${canonical_park_count} bead(s) parada(s) de proposito por label PARK canonico (waiting-on:/blocked*/next-action:mayor/pilot:held/etc, scripts/bead_state.py) — nao contam para escalacao (ga-9ozbby)."
fi

log "=== pass complete ==="
exit 0
