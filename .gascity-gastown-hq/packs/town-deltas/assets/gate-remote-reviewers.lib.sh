#!/usr/bin/env bash
# gate-remote-reviewers.lib.sh — qual revisor o gate abre: o do nó Hetzner primeiro, o local só se o nó não puder (ga-2hd02v.1.9)
#
# Contents: O que é · A flag · O nó · O mini 16 · gate_remote_flag_state · gate_remote_node_state · _gate_remote_admission_state · gate_remote_pick_template
#
# O QUE É. Escolhe, a cada revisor que o quality-gate-dispatcher vai abrir, entre `gate-reviewer` (mini) e `gate-reviewer-remote` (a
# sessão tem `-remote-` no nome; o provider híbrido a manda ao nó). A TAREFA é a mesma: esta lib decide ONDE o Claude roda, nunca O QUE
# revisa. Só ESCOLHE: não abre nada e só pergunta ao nó o `list-running` (e, ao mini 16, o `gate`).
#
# O MINI 16 (ga-o3jae1a): um degrau ANTES do nó, com bandeira própria $GC_CITY/.gc/gate-remote-mini16.on (ausente = nada é perguntado a ele), host `mini16` e
# template gate-reviewer-remote-mini16 (teto 1). É a MESMA pergunta do nó, feita a ele; no lugar do login do Hetzner entra o freio do provider
# (`gc-session-ssh gate mini16`) e só um `ok` que diz ter AVALIADO o freio vale `room`. A cadeia por revisor: 16 → nó Hetzner → mini. Runbook: docs/runbooks/gate-reviewer-remote.md.
# O dispatcher a carrega à prova de falha (lib ausente ou quebrada = tudo local) e chama `gate_remote_pick_template` SEM `$(...)` (o
# log escreve em stdout e seria engolido), lendo GATE_REMOTE_PICK_TEMPLATE, GATE_REMOTE_PICK_KIND (inert = flag desligada | node |
# fallback = flag ligada e o nó não serve) e GATE_REMOTE_PICK_WHY (uma linha de log).
#
# A FLAG $GC_CITY/.gc/gate-remote-reviewers.on (precedente: gate-e5-second-reviewer.on); criá-la é o passo de ligar, decisão do Mayor
# depois do flip da 1.6. Três estados: ligada / desligada / ilegível. O NÓ: `room`, `full`, `unready` (o start seria recusado) ou
# `unknown` (não deu para ver), e `unknown` NÃO é `room`. Cabe = (vivas no nó < `cap` do host em .gc/session-ssh.json) E (remotos vivos
# < max_active_sessions do template) E o login do Claude do nó vale (`hetzner-claude.py gate` diz `ok`; login medido ruim = `unready`, gate que não soube dizer = `unknown`: ga-2hd02v.7);
# os dois tetos são LIDOS. Saída não entendida (rc≠0, estouro, linha estranha, jq/`timeout`
# ausente, teto ilegível) vira o template local: o pior erro é um revisor rodar onde sempre rodou, nunca um gate sem revisor. Cada
# leitura diz o que faz quando vem VAZIA e quando FALHA (regra E12). Bash 3.2: só funções e atribuições no topo (o dispatcher roda sob
# `set -euo pipefail`); toda função devolve 0 e comunica por stdout/globais.

GATE_REMOTE_TEMPLATE="${GATE_REMOTE_TEMPLATE:-gate-reviewer-remote}"
GATE_REMOTE_LOCAL_TEMPLATE="${GATE_REMOTE_LOCAL_TEMPLATE:-gate-reviewer}"
GATE_REMOTE_MINI16_TEMPLATE="${GATE_REMOTE_MINI16_TEMPLATE:-gate-reviewer-remote-mini16}"
GATE_REMOTE_MINI16_HOST="${GATE_REMOTE_MINI16_HOST:-mini16}"
# Segundos que o `list-running` pode levar. Só inteiro >= 1; vazio, texto ou 0 voltam ao padrão (`timeout 0` = sem limite).
GATE_REMOTE_PROBE_SECS="${GATE_REMOTE_PROBE_SECS:-30}"
# Segundos que o `hetzner-claude.py gate` pode levar (com o cache vencido custa 1 ssh e, de hora em hora, uma chamada de modelo). Mesma regra: inteiro >= 1, senão o padrão.
GATE_REMOTE_CLAUDE_SECS="${GATE_REMOTE_CLAUDE_SECS:-40}"

GATE_REMOTE_PICK_TEMPLATE=""
GATE_REMOTE_PICK_KIND=""
GATE_REMOTE_PICK_WHY=""

# gate_remote_flag_state [arquivo [nome-padrão]] — "on", "off" ou "unreadable". Sem argumentos é a bandeira do nó Hetzner; o degrau do 16 passa a dele (arquivo vazio = o padrão da cidade, NUNCA o do Hetzner).
#   arquivo existe e se lê       → on
#   arquivo não existe           → off  (vazio É a resposta: ninguém ligou)
#   a pasta não se enxerga, o caminho não se monta (GC_CITY vazio), o arquivo existe e não se lê, ou é link quebrado
#                                → unreadable (não deu para ver; o chamador trata como desligada e DIZ isso no log)
gate_remote_flag_state() {
  local f="${1-${GATE_REMOTE_FLAG_FILE:-}}" b="${2:-gate-remote-reviewers.on}" d=""
  if [ -z "$f" ]; then
    [ -n "${GC_CITY:-}" ] || { printf 'unreadable'; return 0; }
    f="${GC_CITY}/.gc/$b"
  fi
  d="$(dirname "$f" 2>/dev/null)" || d=""
  if [ -z "$d" ] || [ ! -d "$d" ] || [ ! -x "$d" ]; then printf 'unreadable'; return 0; fi
  if [ -L "$f" ] && [ ! -e "$f" ]; then printf 'unreadable'; return 0; fi
  if [ -e "$f" ]; then
    if [ -r "$f" ]; then printf 'on'; else printf 'unreadable'; fi
    return 0
  fi
  printf 'off'
  return 0
}

# _gate_remote_template_cap — max_active_sessions do template remoto, ou nada.
#   linha ausente / arquivo ausente / valor que não é inteiro >= 1 → imprime NADA (o chamador trata como `unknown`, nunca inventa teto)
_gate_remote_template_cap() {
  local toml="${GATE_REMOTE_AGENT_TOML:-${GC_CITY:-}/agents/${GATE_REMOTE_TEMPLATE}/agent.toml}" v=""
  [ -r "$toml" ] || return 0
  v="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$toml" 2>/dev/null | head -n 1)" || v=""
  case "$v" in ''|*[!0-9]*|0) return 0 ;; esac
  printf '%s' "$v"
  return 0
}

# _gate_remote_host_facts — "cap=<n> rig=<0|1> rel=<0|1> host=<nome>" do host que serve o revisor remoto, ou nada.
#   O host é o que o PROVIDER escolhe para o nome `gate-reviewer-remote-adhoc-<10>` (que não pede host): $GC_SSH_HOST, senão o default_host; só com UM host
#   na config e sem default_host, esse host. Com 2+ hosts (o `mbp` entrou na config viva em 8/11 22:53 BRT, ga-w7qwl1.2) o `list-running` sem host junta todos
#   e o `cap` de um só não vale para a soma: por isso quem pergunta ao nó leva `GC_SSH_HOST=<host>` (gate_remote_node_state). Sem $GC_SSH_HOST nem default_host
#   que diga qual deles serve o revisor, ninguém disse: imprime NADA (= unknown), nunca o palpite "o primeiro". Até ga-v8p1tx.1.4 esta função lia "2+ hosts"
#   como ambíguo MESMO com default_host; de 9/11 02:05Z a 14/11 nenhum revisor abriu no nó (medido) e a causa mais provável é essa leitura (INFERIDO: o log do
#   dispatcher não se lê do nó; runbook, "Vários hosts"). O nome sai conferido ([A-Za-z0-9_.-], com \A e \z: o `$` casaria antes de um \n FINAL): vira GC_SSH_HOST na sonda e a linha é separada por espaço.
#   arquivo ausente/ilegível, jq ausente ou falhou, `hosts` ausente ou que não é objeto, host fora da config, nome que não é um token simples, default_host que
#   não é texto, cap que não é inteiro >= 0 → imprime NADA (= unknown)
_gate_remote_host_facts() {
  local cfg="${GATE_REMOTE_SSH_CONFIG:-${GC_SSH_CONFIG:-${GC_CITY:-}/.gc/session-ssh.json}}" out=""
  [ -r "$cfg" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  out="$(jq -r '
      (env.GC_SSH_HOST // "") as $e
      | (.hosts // null) as $hs
      | (.default_host // null) as $dh
      | (if ($hs|type) != "object" then ""
         elif $e != "" then $e
         elif $dh == null then (if ($hs|length) == 1 then ($hs|keys[0]) else "" end)
         elif ($dh|type) == "string" then $dh
         else "" end) as $hn
      | if ($hn|test("\\A[A-Za-z0-9_.-]+\\z")|not) then empty
        else ($hs[$hn] // null) as $h
          | if ($h|type) != "object" then empty
            elif (($h.cap|type) != "number") or ($h.cap < 0) or (($h.cap|floor) != $h.cap) then empty
            else "cap=\($h.cap) rig=\(if (($h.worktree_rigs|type) == "object") and (($h.worktree_rigs["gate-reviewer"]|type) == "string") and (($h.worktree_rigs["gate-reviewer"]|length) > 0) then 1 else 0 end) rel=\(if (($h.real_sessions_released_by|type) == "string") and (($h.real_sessions_released_by|length) > 0) then 1 else 0 end) host=\($hn)"
            end
        end' "$cfg" 2>/dev/null)" || out=""
  printf '%s' "$out"
  return 0
}

# _gate_remote_claude_state — "ok", "blocked:<porquê>" ou "unknown:<porquê>": o login do Claude NO NÓ, perguntado ao `hetzner-claude.py gate` (ga-2hd02v.7). 20/10: a conta do nó bateu o
#   limite semanal e todo revisor mandado para lá ficou 18 min no modal do limite, sem veredito; a lib só olhava vaga. Só `ok` (saída 0 e a linha exata) libera; `blocked: logged-out|expired|quota: …`
#   (saída 1) é o veredito MEDIDO do login. O resto é unknown, que NÃO é ok: script ausente, sem python3 ou timeout, prazo, saída que não é 0 nem 1, linha estranha, `blocked: unreachable|unknown` (o gate não
#   soube) e saída vazia. vazio → unknown (um gate que não disse nada não disse "ok"); falhou/ilegível → unknown também.
_gate_remote_claude_state() {
  local bin="${GATE_REMOTE_CLAUDE_BIN:-${GC_CITY:-}/scripts/hetzner-claude.py}" secs="$GATE_REMOTE_CLAUDE_SECS" py="" tbin="" raw="" rc=0 first=""
  case "$secs" in ''|*[!0-9]*|0) secs=40 ;; esac
  [ -r "$bin" ] || { printf 'unknown:%s not readable' "$bin"; return 0; }
  py="$(command -v python3 2>/dev/null || true)"
  [ -n "$py" ] || { printf 'unknown:no python3 to run the Claude gate'; return 0; }
  tbin="$(command -v timeout 2>/dev/null || command -v gtimeout 2>/dev/null || true)"
  [ -n "$tbin" ] || { printf 'unknown:no timeout/gtimeout binary to bound the Claude gate'; return 0; }
  raw="$("$tbin" -k 5 "$secs" "$py" -I "$bin" gate 2>/dev/null </dev/null)" && rc=0 || rc=$?
  first="$(printf '%s\n' "$raw" | head -n 1)" || first=""
  case "$rc:$first" in
    0:ok) printf 'ok' ;;
    1:"blocked: logged-out: "*|1:"blocked: expired: "*|1:"blocked: quota: "*) printf 'blocked:%s' "${first#blocked: }" ;;
    124:*|137:*) printf 'unknown:Claude gate timed out after %ss' "$secs" ;;
    *) printf 'unknown:Claude gate said rc=%s [%s]' "$rc" "$(printf '%s' "$first" | cut -c1-80)" ;;
  esac
  return 0
}

# gate_remote_node_state — uma linha: "room", "full:<porquê>", "unready:<porquê>" ou "unknown:<porquê>".
gate_remote_node_state() {
  local ssh_bin="${GATE_REMOTE_SSH_BIN:-${GC_CITY:-}/scripts/gc-session-ssh}" secs="$GATE_REMOTE_PROBE_SECS"
  local tbin="" facts="" cap="" rig="" rel="" host="" tcap="" raw="" rc=0 line="" total=0 rem=0 cg=""
  case "$secs" in ''|*[!0-9]*|0) secs=30 ;; esac

  # Config do host. VAZIO ou ilegível = não sabemos os tetos nem qual host serve o revisor = unknown (nunca "cabe"). A linha só vale inteira (cap, rig, rel E host):
  # sem o `host=` não há como perguntar só por ele à sonda, e o cap de um host contra a contagem de todos não quer dizer nada.
  facts="$(_gate_remote_host_facts)" || facts=""
  case "$facts" in
    "cap="*" rig="*" rel="*" host="*) : ;;
    *) printf 'unknown:host config unreadable or ambiguous (cap not read)'; return 0 ;;
  esac
  cap="${facts#cap=}"; cap="${cap%% *}"
  rig="${facts#* rig=}"; rig="${rig%% *}"
  rel="${facts#* rel=}"; rel="${rel%% *}"
  host="${facts#* host=}"; host="${host%% *}"
  if [ "$rel" != "1" ]; then printf 'unready:host has no real_sessions_released_by (the start would be refused)'; return 0; fi
  if [ "$rig" != "1" ]; then printf 'unready:host worktree_rigs has no "gate-reviewer" (the start would be refused, exit 13)'; return 0; fi

  # Teto do template. Ausente/ilegível = unknown.
  tcap="$(_gate_remote_template_cap)" || tcap=""
  [ -n "$tcap" ] || { printf 'unknown:template max_active_sessions unreadable'; return 0; }

  # Quem está vivo no nó. `list-running` imprime um nome por linha; rc≠0 é host fora do ar/lista parcial = unknown.
  # Saída VAZIA com rc 0 é a resposta "nenhuma sessão" (cabe), e só vale com rc 0. A pergunta é só por $host (o host de que se leu o cap): sem GC_SSH_HOST o
  # provider responde pela SOMA de todos os hosts da config, e com o `mbp` lá a conta do nó passaria a incluir as sessões do MBP.
  [ -x "$ssh_bin" ] || { printf 'unknown:%s not executable' "$ssh_bin"; return 0; }
  tbin="$(command -v timeout 2>/dev/null || command -v gtimeout 2>/dev/null || true)"
  [ -n "$tbin" ] || { printf 'unknown:no timeout/gtimeout binary to bound the node probe'; return 0; }
  raw="$(GC_SSH_HOST="$host" "$tbin" -k 5 "$secs" "$ssh_bin" list-running 2>/dev/null)" && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then printf 'unknown:node probe timed out after %ss' "$secs"; else printf 'unknown:node probe failed (rc=%s)' "$rc"; fi
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    case "$line" in
      *[!A-Za-z0-9_.-]*) printf 'unknown:node probe returned a line that is not a session name'; return 0 ;;
    esac
    total=$((total + 1))
    case "$line" in "${GATE_REMOTE_TEMPLATE}"-*) rem=$((rem + 1)) ;; esac
  done <<EOF
$raw
EOF
  if [ "$total" -ge "$cap" ]; then printf 'full:node has %s of %s sessions' "$total" "$cap"; return 0; fi
  if [ "$rem" -ge "$tcap" ]; then printf 'full:node has %s of %s %s sessions' "$rem" "$tcap" "$GATE_REMOTE_TEMPLATE"; return 0; fi

  # ga-o3jae1a: o 16 não tem o login do Hetzner a conferir; a última pergunta dele é o freio do provider
  if [ -n "${GATE_REMOTE_ADMISSION:-}" ]; then _gate_remote_admission_state "$ssh_bin" "$tbin" "$secs" "$host"; return 0; fi
  # Vaga não basta: o Claude do nó tem que estar logado e com cota. Por último, para só pagar o ssh quando a resposta pode mudar a escolha.
  cg="$(_gate_remote_claude_state)" || cg="unknown:Claude gate call failed"
  case "$cg" in
    ok) printf 'room' ;;
    blocked:*) printf 'unready:node Claude login not usable (%s)' "${cg#blocked:}" ;;
    *) printf 'unknown:node Claude login unreadable (%s)' "${cg#unknown:}" ;;
  esac
  return 0
}

# _gate_remote_admission_state <provider> <timeout> <segundos> <host> — a última pergunta do 16: o `gate <host>` do provider (o freio: job de navegador com pouca memória, disco baixo). Uma linha: "room", "unready:<porquê>" ou "unknown:<porquê>".
#   Só um `ok` POSITIVO vale room (rc 0, JSON com ok true E admission true): um host sem o bloco `admission` libera sem a chave, e freio ausente NÃO é freio que passou. A recusa do freio (rc 1, ok false) traz o motivo do provider.
#   vazio (nada impresso, rc 0) → unknown; falhou/ilegível (rc fora de 0/1, estouro, JSON que não é, jq ausente) → unknown também.
_gate_remote_admission_state() {
  local ssh_bin="$1" tbin="$2" secs="$3" host="$4" raw="" rc=0 ok="" why=""
  command -v jq >/dev/null 2>&1 || { printf 'unknown:no jq to read the 16 gate'; return 0; }
  raw="$(GC_SSH_HOST="$host" "$tbin" -k 5 "$secs" "$ssh_bin" gate "$host" 2>/dev/null)" && rc=0 || rc=$?
  case "$rc" in
    0|1) : ;;
    124|137) printf 'unknown:the 16 gate timed out after %ss' "$secs"; return 0 ;;
    *) printf 'unknown:the 16 gate said rc=%s' "$rc"; return 0 ;;
  esac
  ok="$(printf '%s' "$raw" | jq -r 'if (.ok|type) == "boolean" then "\(.ok)/\(.admission == true)" else "unread" end' 2>/dev/null)" || ok="unread"
  why="$(printf '%s' "$raw" | jq -r '(.reason // "no reason given") | tostring' 2>/dev/null | head -n 1 | cut -c1-140)" || why=""
  case "$rc:$ok" in
    0:true/true) printf 'room' ;;
    1:false/*) printf 'unready:%s' "${why:-no reason given}" ;;
    *) printf 'unknown:the 16 gate answer was not understood (rc=%s)' "$rc" ;;
  esac
  return 0
}

# _gate_remote_mini16_state — a MESMA pergunta de gate_remote_node_state, feita ao host e ao template do 16, com o freio do provider no lugar do login do Hetzner (as atribuições valem só durante a chamada)
_gate_remote_mini16_state() {
  GATE_REMOTE_TEMPLATE="$GATE_REMOTE_MINI16_TEMPLATE" GATE_REMOTE_AGENT_TOML="" GC_SSH_HOST="$GATE_REMOTE_MINI16_HOST" GATE_REMOTE_ADMISSION=1 gate_remote_node_state
}

# _gate_remote_pick_node — a escolha de antes do 16: o nó Hetzner primeiro, o mini se o nó não puder. Seta as três globais; devolve sempre 0.
_gate_remote_pick_node() {
  local fs="" ns=""
  GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_LOCAL_TEMPLATE"
  GATE_REMOTE_PICK_KIND="inert"
  GATE_REMOTE_PICK_WHY="gate-remote-reviewers.on absent"
  fs="$(gate_remote_flag_state)" || fs="unreadable"
  case "$fs" in
    off) return 0 ;;
    on) : ;;
    *) GATE_REMOTE_PICK_KIND="fallback"; GATE_REMOTE_PICK_WHY="remote-reviewer flag UNREADABLE - local reviewer"; return 0 ;;
  esac
  ns="$(gate_remote_node_state)" || ns="unknown:node state call failed"
  case "$ns" in
    room)
      GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_TEMPLATE"; GATE_REMOTE_PICK_KIND="node"
      GATE_REMOTE_PICK_WHY="node has room - remote reviewer first" ;;
    full:*|unready:*|unknown:*)
      GATE_REMOTE_PICK_KIND="fallback"; GATE_REMOTE_PICK_WHY="${ns%%:*} (${ns#*:}) - local reviewer" ;;
    *)
      GATE_REMOTE_PICK_KIND="fallback"; GATE_REMOTE_PICK_WHY="unexpected node state - local reviewer" ;;
  esac
  return 0
}

# gate_remote_pick_template — decide o template do PRÓXIMO revisor: o mini 16 primeiro (só com a bandeira própria), depois o nó Hetzner, depois o mini. Seta as três globais; devolve sempre 0.
gate_remote_pick_template() {
  local m16f="" m16s="" m16why=""
  # vazio (bandeira ausente) → off: ninguém ligou o 16, nada é perguntado a ele; falhou/ilegível → unreadable: o 16 fica fora, o Hetzner segue e o log DIZ que a bandeira não se leu
  m16f="$(gate_remote_flag_state "${GATE_REMOTE_MINI16_FLAG_FILE:-}" gate-remote-mini16.on)" || m16f="unreadable"
  case "$m16f" in
    off) ;;
    on)
      m16s="$(_gate_remote_mini16_state)" || m16s="unknown:mini16 state call failed"
      case "$m16s" in
        room)
          GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_MINI16_TEMPLATE"; GATE_REMOTE_PICK_KIND="node"
          GATE_REMOTE_PICK_WHY="mini16 has room - remote reviewer first"
          return 0 ;;
        full:*|unready:*|unknown:*) m16why="mini16 ${m16s%%:*} (${m16s#*:}); " ;;
        *) m16why="mini16 state not understood; " ;;
      esac ;;
    *) m16why="mini16 flag UNREADABLE; " ;;
  esac
  _gate_remote_pick_node
  # o 16 foi tentado e não serviu: a razão dele vai na frente, e `inert` vira `fallback` (inert é silêncio no log do dispatcher, e aqui houve uma tentativa)
  if [ -n "$m16why" ]; then
    GATE_REMOTE_PICK_WHY="${m16why}${GATE_REMOTE_PICK_WHY}"
    [ "$GATE_REMOTE_PICK_KIND" != "inert" ] || GATE_REMOTE_PICK_KIND="fallback"
  fi
  return 0
}
