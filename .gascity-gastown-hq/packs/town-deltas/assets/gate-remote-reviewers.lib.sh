#!/usr/bin/env bash
# gate-remote-reviewers.lib.sh — qual revisor o gate abre: o do nó Hetzner primeiro, o local só se o nó não puder (ga-2hd02v.1.9)
#
# Contents: O que é · A flag · O nó · O mini 16 · O MBP · O disjuntor do 16 · Os pendentes · A carga do sweep · gate_remote_flag_state · gate_remote_node_state · _gate_remote_pending_count · gate_remote_note_spawn · _gate_remote_admission_state · _gate_remote_presence_state · gate_remote_mini16_note · gate_remote_pick_template
#
# O QUE É. Escolhe, a cada revisor que o quality-gate-dispatcher vai abrir, entre `gate-reviewer` (mini) e `gate-reviewer-remote` (a
# sessão tem `-remote-` no nome; o provider híbrido a manda ao nó). A TAREFA é a mesma: esta lib decide ONDE o Claude roda, nunca O QUE
# revisa. Só ESCOLHE: não abre nada e só pergunta ao nó o `list-running` (e, ao mini 16, o `gate`).
#
# O MINI 16 (ga-o3jae1a): um degrau ANTES do nó, com bandeira própria $GC_CITY/.gc/gate-remote-mini16.on (ausente = nada é perguntado a ele), host `mini16` e
# template gate-reviewer-remote-mini16 (teto 1). É a MESMA pergunta do nó, feita a ele; no lugar do login do Hetzner entra o freio do provider
# (`gc-session-ssh gate mini16`) e só um `ok` que diz ter AVALIADO o freio vale `room`. A cadeia por revisor: 16 → nó Hetzner → mini. Runbook: docs/runbooks/gate-reviewer-remote.md.
# O MBP (ga-2wsr0pn): um degrau ENTRE o 16 e o nó Hetzner, com bandeira própria $GC_CITY/.gc/gate-remote-mbp.on (ausente = nada é perguntado a ele), host `mbp` e template gate-reviewer-remote-mbp (teto 4). É a MESMA pergunta do nó, feita a ele;
# no lugar do login do Hetzner entra a regra de PRESENÇA do provider (`gc-session-ssh gate mbp`: o Athos fora E o MBP saudável, a regra do mbp-run.sh --check) e só um `ok` com `slot_cap` numérico vale `room` (host sem a regra libera com slot_cap nulo).
# O `slot_cap` de RAM vale como o `cap` do host: as sessões vivas do host (todas as funções dele) não passam dele. A cadeia por revisor: 16 → MBP → nó Hetzner → mini. Sem disjuntor próprio (o do 16 conta só o 16). Runbook: docs/runbooks/gate-reviewer-remote.md, «O MBP».
# O DISJUNTOR DO 16 (ga-cglcrnw): a escolha acima só olha VAGA, e um 16 com vaga que nunca entrega veredito era escolhido de novo a cada revisão (medido 06/12: TIMEOUT 24+24, o 2º despacho 2 min depois do 1º).
# O dispatcher conta o desfecho de cada revisor do 16 (`gate_remote_mini16_note`: TIMEOUT, verdict:identity-unlinked, morreu ao subir (failed-create, ga-grgi631) ou entregue); N=2 ruins SEGUIDOS gravam .gc/gate-remote-mini16.cooldown e o 16 fica fora por 2 h
# (a escolha nem pergunta a ele), com o motivo na linha de log. Depois do prazo o 16 é perguntado de novo e UM desfecho ruim o tira outra vez; um bom fecha o disjuntor. Runbook, "Disjuntor".
# Identidade que não se lê (vazia, ou com caractere fora de [A-Za-z0-9_.-]) não vira «não é do 16»: um ruim assim NÃO é contado e o log diz. Os desfechos não envelhecem: um ruim antigo é o 1º dos «2 seguidos» até um revisor do 16 terminar depois dele.
# OS PENDENTES (ga-is8j8xp.2). O `list-running` só mostra o que RODA no host. A sessão que o gate acabou de atribuir e que o controlador ainda não iniciou ('creating' / 'start-pending') não está nele, e o `start` do provider, que também só conta o
# que roda, a recusa na hora quando uma rajada de admissões passou do teto («host mbp está no teto: 2 de 2 sessões»): ela fica 'start-pending' 5-25 min até o lease vencer (dog-3, 14-15/12: 9 das 20 sessões do MBP jogadas fora em 24 h foram por teto;
# as outras foram saúde do MBP e deferred_by_wake_budget, que isto não toca). Por isso `gate_remote_node_state` soma ao `total` e ao `rem` as sessões do TEMPLATE do passo que estão em 'creating' ou 'start-pending' (não fechadas) segundo o cache
# compartilhado de `gc session list` (scripts/gc-session-list-cached.sh em modo watcher, TTL 30: nunca espera o Dolt), menos as que já estão no `list-running` (contam UMA vez); o teto do host, o do template e o slot_cap de RAM valem contra a soma.
# Só lê quando o `list-running` ainda diz «cabe». Lista que não se lê (shim ausente, rc≠0, estouro, não é JSON, {"ok":false}, sem o array `sessions`, saída vazia) é `unknown:`: nunca «room» e nunca «0 pendentes»; lista lida e sem pendentes vale 0.
# GATE_REMOTE_COUNT_PENDING: ausente ou exatamente 1 liga; qualquer outro valor desliga (a lista nem é lida: o comportamento de antes). Limite: só entram as pendentes do template do passo (o gate não conhece as de outros templates do mesmo host).
# A CARGA DO SWEEP (ga-is8j8xp.2). O cache acima tem JANELA CEGA: o pick o aceita com até 300 s de idade e a lista dentro dele pode ser mais velha (um refresh leva 13-79 s), e a rajada que causa o bug são rodadas leves de ~100 s, que cabem nela
# (o ga-byzxcno.1 declara a mesma lacuna como residual para o teto LOCAL, onde uma rodada de excesso se tolera; no teto do host remoto o excesso é o próprio bug). O que ESTE sweep abriu o dispatcher sabe na hora: `gate_remote_note_spawn <template> <json>`,
# chamada nos dois pontos que abrem revisor remoto, exporta GATE_REMOTE_SWEEP_SPAWNS="<epoch>:<template>:<nome> ...", que o `exec bash "$0"` da rodada seguinte herda. Uma entrada conta como pendente do passo quando é do template dele, tem até
# GATE_REMOTE_PENDING_CARRY_SECS (padrão 420) de idade, o nome não está no `list-running` e não consta da lista do cache em estado nenhum (se o cache a conhece, é ele quem diz o que ela é). Entrada malformada ou relógio mudo = `unknown:`, nunca «0 pendentes».
# Limites: a carga vale só dentro do sweep (o que o sweep anterior abriu já tem minutos e o cache costuma cobri-lo, sem garantia); só entra o que o JSON do spawn nomeia; uma sessão que morreu logo depois de aberta e já saiu do cache segue contada até a janela fechar (contar a mais só adia uma admissão).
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
GATE_REMOTE_MBP_TEMPLATE="${GATE_REMOTE_MBP_TEMPLATE:-gate-reviewer-remote-mbp}"
GATE_REMOTE_MBP_HOST="${GATE_REMOTE_MBP_HOST:-mbp}"
# Disjuntor do 16: quantos desfechos ruins SEGUIDOS o abrem e por quantos segundos o 16 fica fora. Só inteiro >= 1; vazio, texto ou 0 (também 00) voltam ao padrão (2 e 2 h). Zero à esquerda vale decimal (08 = 8): o bash leria 08 como octal e abortaria quem chama.
GATE_REMOTE_MINI16_BREAKER_N="${GATE_REMOTE_MINI16_BREAKER_N:-2}"
GATE_REMOTE_MINI16_COOLDOWN_SECS="${GATE_REMOTE_MINI16_COOLDOWN_SECS:-7200}"
# ga-oonv3sa: o disjuntor PRÓPRIO do MBP (o gêmeo do do 16): 3 desfechos ruins seguidos (revisor morto antes de entregar, TIMEOUT, identity-unlinked) tiram o MBP do gate por 2 h
GATE_REMOTE_MBP_BREAKER_N="${GATE_REMOTE_MBP_BREAKER_N:-3}"
GATE_REMOTE_MBP_COOLDOWN_SECS="${GATE_REMOTE_MBP_COOLDOWN_SECS:-7200}"
# Segundos que o `list-running` pode levar. Só inteiro >= 1; vazio, texto ou 0 em qualquer grafia (0, 00, 000) voltam ao padrão (`timeout 0` = sem limite) — `_gate_remote_posint`.
GATE_REMOTE_PROBE_SECS="${GATE_REMOTE_PROBE_SECS:-30}"
# Segundos que o `hetzner-claude.py gate` pode levar (com o cache vencido custa 1 ssh e, de hora em hora, uma chamada de modelo). Mesma regra: inteiro >= 1 (0, 00, 000 não valem), senão o padrão.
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

# _gate_remote_posint <valor> <padrão> — imprime o valor como inteiro DECIMAL >= 1, ou o padrão (ga-xd9k3vs). Uma linha, sempre rc 0.
#   vazio / texto / 0 em QUALQUER grafia (0, 00, 000) → o padrão. O idioma antigo `case "$v" in ''|*[!0-9]*|0)` só pegava o 0 LITERAL: `00` passava e virava `timeout -k 5 00` (= sem limite) ou
#   GC_SESSION_CACHE_MAX_AGE=00 (= o modo watcher do shim desligado). Os zeros à esquerda saem por expansão de texto, sem aritmética: dentro de $(( )) o bash leria 08 como octal e abortaria o chamador.
#   vazio (valor ausente) → o padrão; falhou/ilegível (não é só dígitos) → o padrão também, NUNCA o valor cru nem «sem limite».
_gate_remote_posint() {
  local v="${1:-}" d="${2:-}"
  case "$v" in ''|*[!0-9]*) printf '%s' "$d"; return 0 ;; esac
  v="${v#"${v%%[!0]*}"}"
  case "$v" in '') printf '%s' "$d" ;; *) printf '%s' "$v" ;; esac
  return 0
}

# _gate_remote_template_cap — max_active_sessions do template remoto, ou nada.
#   linha ausente / arquivo ausente / valor que não é inteiro >= 1 → imprime NADA (o chamador trata como `unknown`, nunca inventa teto)
_gate_remote_template_cap() {
  local toml="${GATE_REMOTE_AGENT_TOML:-${GC_CITY:-}/agents/${GATE_REMOTE_TEMPLATE}/agent.toml}" v=""
  [ -r "$toml" ] || return 0
  v="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$toml" 2>/dev/null | head -n 1)" || v=""
  v="$(_gate_remote_posint "$v" "")"
  [ -n "$v" ] || return 0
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
  secs="$(_gate_remote_posint "$secs" 40)"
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

# _gate_remote_carry_entry <entrada> — "<epoch> <template> <nome>" de uma entrada de GATE_REMOTE_SWEEP_SPAWNS, ou NADA quando ela não é «<epoch>:<template>:<nome>»: epoch só de dígitos (até 12) e as duas fichas só [A-Za-z0-9_.-]. É a única
#   definição de «entrada bem formada», de quem lê a carga (malformada = unknown) e de quem a escreve (malformada cai na poda). vazio (nada impresso) = malformada; não há outro jeito de falhar.
_gate_remote_carry_entry() {
  local e="${1:-}" ep="" rest="" et="" en=""
  case "$e" in *:*:*) : ;; *) return 0 ;; esac
  ep="${e%%:*}"; rest="${e#*:}"; et="${rest%%:*}"; en="${rest#*:}"
  case "$ep" in ''|*[!0-9]*) return 0 ;; esac
  [ "${#ep}" -le 12 ] || return 0
  case "$et" in ''|*[!A-Za-z0-9_.-]*) return 0 ;; esac
  case "$en" in ''|*[!A-Za-z0-9_.-]*) return 0 ;; esac
  printf '%s %s %s' "$ep" "$et" "$en"
  return 0
}

# _gate_remote_pending_count <template> <list-running> <timeout-bin> — quantas sessões do TEMPLATE o gate já atribuiu e o host ainda não iniciou, e que o `list-running` não mostra (ga-is8j8xp.2). Uma linha: "<n>" ou "unknown:<porquê>".
#   n = as sessões do template em 'creating' ou 'start-pending' (não fechadas) no cache de `gc session list`, menos as que o `list-running` ($2, um nome por linha) já tem: essas contam lá, UMA vez. Uma pendente SEM nome não se confere
#   com o `list-running` e conta (contar a mais só adia uma admissão). Sessão de outro template, ou em outro estado, não conta.
#   A lista vem do shim em modo WATCHER (GC_SESSION_CACHE_MAX_AGE > 0, TTL 30, como a contagem do teto local do dispatcher): o pick nunca ESPERA uma leitura do Dolt; com o cache mais velho que o TTL o shim no máximo dispara o refresh
#   destacado e único que todos os watchers já compartilham. GATE_SESSION_LIST_SHIM troca o caminho (costura do dispatcher e dos selftests); GATE_SESSION_LIST_TIMEOUT_SECS (padrão 30) e GATE_REMOTE_PENDING_MAX_AGE_SECS (idade máxima
#   do cache, padrão 300, o mesmo padrão da contagem do teto local) só valem inteiros >= 1 (0 em qualquer grafia, 00 e 000 inclusos, volta ao padrão: `_gate_remote_posint`), senão o padrão.
#   Soma a CARGA DO SWEEP (cabeçalho, «A carga do sweep»): as entradas de GATE_REMOTE_SWEEP_SPAWNS do template, com até GATE_REMOTE_PENDING_CARRY_SECS (padrão 420) de idade, que não estão no `list-running` nem na lista do cache.
#   vazio (lista lida, nenhuma pendente do template, sem carga que valha) → 0, e 0 vale; falhou/ilegível (sem caminho do shim, ele ausente ou ilegível, sem timeout/gtimeout, rc ≠ 0, estouro, saída que não é JSON, {"ok":false}, sem o array `sessions`,
#   saída vazia, uma entrada da carga malformada, o relógio mudo) → unknown, NUNCA 0
_gate_remote_pending_count() {
  local tpl="${1:-}" running="${2:-}" tbin="${3:-}" shim="${GATE_SESSION_LIST_SHIM:-}" secs="${GATE_SESSION_LIST_TIMEOUT_SECS:-30}" max="${GATE_REMOTE_PENDING_MAX_AGE_SECS:-300}" raw="" rc=0 n=""
  local cwin="${GATE_REMOTE_PENDING_CARRY_SECS:-420}" carry="" e="" f="" ep="" et="" en="" now="" nl='
'
  secs="$(_gate_remote_posint "$secs" 30)"
  max="$(_gate_remote_posint "$max" 300)"
  cwin="$(_gate_remote_posint "$cwin" 420)"
  if [ -z "$shim" ]; then
    [ -n "${GC_CITY:-}" ] || { printf 'unknown:session list unreadable (no path for the cache shim: GC_CITY is empty)'; return 0; }
    shim="${GC_CITY}/scripts/gc-session-list-cached.sh"
  fi
  [ -r "$shim" ] || { printf 'unknown:session list unreadable (%s is not readable)' "$shim"; return 0; }
  [ -n "$tbin" ] || { printf 'unknown:session list unreadable (no timeout/gtimeout binary to bound it)'; return 0; }
  # vazio (rc 0 e nada impresso) → raw="" e a leitura abaixo a chama de ilegível; falhou (rc ≠ 0: sem cache dentro do prazo, estouro, shim quebrado) → unknown, e o rc diz qual
  raw="$("$tbin" -k 5 "$secs" env GC_CITY="${GC_CITY:-}" GC_SESSION_CACHE_TTL=30 GC_SESSION_CACHE_MAX_AGE="$max" bash "$shim" 2>/dev/null </dev/null)" && rc=0 || rc=$?
  case "$rc" in
    0) : ;;
    124|137) printf 'unknown:session list unreadable (timed out after %ss)' "$secs"; return 0 ;;
    *) printf 'unknown:session list unreadable (the cache shim said rc=%s)' "$rc"; return 0 ;;
  esac
  # A carga do sweep: o que ESTE sweep abriu e o cache pode ainda não mostrar. vazio (sem carga, ou nenhuma entrada deste template ainda dentro da janela) → carry="" e só o cache vale;
  # falhou/ilegível (o relógio não respondeu um número, ou uma entrada não é «<epoch>:<template>:<nome>») → unknown: sem saber se um spawn aconteceu, o pick não escolhe este passo
  if [ -n "${GATE_REMOTE_SWEEP_SPAWNS:-}" ]; then
    now="$(date +%s 2>/dev/null)" || now=""
    case "$now" in ''|*[!0-9]*) printf 'unknown:pending sessions unreadable (the clock did not answer, so the spawns this sweep made cannot be aged)'; return 0 ;; esac
    while IFS= read -r e || [ -n "$e" ]; do
      [ -n "$e" ] || continue
      f="$(_gate_remote_carry_entry "$e")"
      [ -n "$f" ] || { printf 'unknown:pending sessions unreadable (GATE_REMOTE_SWEEP_SPAWNS has a malformed entry)'; return 0; }
      ep="${f%% *}"; f="${f#* }"; et="${f%% *}"; en="${f#* }"
      [ "$et" = "$tpl" ] || continue
      [ $(( now - 10#$ep )) -le "$cwin" ] || continue
      carry="${carry:+$carry$nl}$en"
    done <<EOF
$(printf '%s' "$GATE_REMOTE_SWEEP_SPAWNS" | tr ' ' '\n')
EOF
  fi
  # vazio (lista lida, sem pendente do template e sem carga que valha) → a conta dá 0; falhou/ilegível (jq falhou, a saída não é um objeto com o array `sessions`, ou traz ok:false) → n="" → unknown, nunca 0
  n="$(printf '%s' "$raw" | jq -r --arg t "$tpl" --arg run "$running" --arg carry "$carry" '
      if (type != "object") or ((.sessions | type) != "array") or (.ok == false) then empty
      else
        ($run | split("\n") | map(select(length > 0))) as $r
        | ($carry | split("\n") | map(select(length > 0)) | unique) as $c
        | ([.sessions[] | select(type == "object") | ((.session_name // .name // "") | tostring) | select(length > 0)]) as $listed
        | [.sessions[] | select(type == "object")
            | select((.template == $t) or (.agent_name == $t))
            | select(.closed != true)
            | select(.state == "creating" or .state == "start-pending")
            | ((.session_name // .name // "") | tostring)] as $p
        | ([$p[] | select(. != "") | select(. as $x | ($r | any(. == $x)) | not)] | unique | length) as $named
        | ([$p[] | select(. == "")] | length) as $anon
        | ([$c[] | select(. as $x | (($r | any(. == $x)) or ($listed | any(. == $x))) | not)] | length) as $blind
        | $named + $anon + $blind
      end' 2>/dev/null)" || n=""
  case "$n" in
    ''|*[!0-9]*) printf 'unknown:session list unreadable (the cache shim answered, but not with a session list)' ;;
    *) printf '%s' "$n" ;;
  esac
  return 0
}

# gate_remote_note_spawn <template> <json do `gc session new`> — anota a sessão remota que o dispatcher ACABOU de abrir, para os próximos picks DESTE sweep (ga-is8j8xp.2, «A carga do sweep»). O dispatcher a chama nos dois pontos que abrem
#   revisor remoto, só depois de um spawn de nó que devolveu sessão. Acrescenta "<epoch>:<template>:<nome>" a GATE_REMOTE_SWEEP_SPAWNS e a EXPORTA (o `exec bash "$0"` da rodada seguinte a herda); no mesmo ato poda as entradas vencidas
#   (GATE_REMOTE_PENDING_CARRY_SECS, padrão 420) e as malformadas e guarda as 12 mais novas. Devolve sempre 0 e nunca derruba quem chama (`set -e`): o que não anota, diz (o `warn` do dispatcher, ou o stderr), e o pick segue só com o cache.
#   vazio (o JSON não traz session_name) → nada é anotado e o log diz; falhou/ilegível (jq falhou, o nome ou o template não é uma ficha simples [A-Za-z0-9_.-], o relógio mudo) → idem
gate_remote_note_spawn() {
  local tpl="${1:-}" json="${2:-}" name="" now="" e="" f="" ep="" kept="" cwin="${GATE_REMOTE_PENDING_CARRY_SECS:-420}"
  cwin="$(_gate_remote_posint "$cwin" 420)"
  case "$tpl" in ''|*[!A-Za-z0-9_.-]*) _gate_remote_mini16_say "pending carry: the template name is not a plain token - the new session is NOT noted (only the session-list cache covers it, with its blind window)"; return 0 ;; esac
  name="$(printf '%s' "$json" | jq -r '.session_name // empty | tostring' 2>/dev/null)" || name=""
  case "$name" in
    ''|*[!A-Za-z0-9_.-]*) _gate_remote_mini16_say "pending carry: the $tpl spawn came back with no readable session_name - NOT noted (only the session-list cache covers it, with its blind window)"; return 0 ;;
  esac
  now="$(date +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) _gate_remote_mini16_say "pending carry: the clock did not answer - the $tpl spawn $name is NOT noted (only the session-list cache covers it, with its blind window)"; return 0 ;; esac
  # vazio (sem carga ainda) → nada a podar; falhou/ilegível (entrada malformada) → a entrada cai, fica só o que vale
  while IFS= read -r e || [ -n "$e" ]; do
    [ -n "$e" ] || continue
    f="$(_gate_remote_carry_entry "$e")"
    [ -n "$f" ] || continue
    ep="${f%% *}"
    [ $(( now - 10#$ep )) -le "$cwin" ] || continue
    kept="${kept:+$kept }$e"
  done <<EOF
$(printf '%s' "${GATE_REMOTE_SWEEP_SPAWNS:-}" | tr ' ' '\n')
EOF
  kept="$(printf '%s' "$kept" | tr ' ' '\n' | tail -n 11 | tr '\n' ' ')"; kept="${kept% }"
  GATE_REMOTE_SWEEP_SPAWNS="${kept:+$kept }$now:$tpl:$name"
  export GATE_REMOTE_SWEEP_SPAWNS
  return 0
}

# gate_remote_node_state — uma linha: "room", "full:<porquê>", "unready:<porquê>" ou "unknown:<porquê>".
gate_remote_node_state() {
  local ssh_bin="${GATE_REMOTE_SSH_BIN:-${GC_CITY:-}/scripts/gc-session-ssh}" secs="$GATE_REMOTE_PROBE_SECS"
  local tbin="" facts="" cap="" rig="" rel="" host="" tcap="" raw="" rc=0 line="" total=0 rem=0 cg="" pend=""
  secs="$(_gate_remote_posint "$secs" 30)"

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

  # ga-is8j8xp.2: o `list-running` ainda diz «cabe», mas ele só vê o que RODA: as sessões que o gate já atribuiu e o host ainda não iniciou somam ao total e ao rem (e o slot_cap de RAM, abaixo, recebe a soma). Só aqui se lê a lista:
  # nó já cheio pelo `list-running` não a lê (ela só poderia somar), e a bandeira desligada nem chega a esta função. GATE_REMOTE_COUNT_PENDING: ausente ou exatamente 1 liga; qualquer outro valor pula este bloco.
  # vazio (lista lida, sem pendente do template) → pend=0 e o fluxo segue como antes; falhou/ilegível (a lista não se leu) → unknown, que NÃO é room: o pick não escolhe este passo
  if [ "${GATE_REMOTE_COUNT_PENDING-1}" = "1" ]; then
    pend="$(_gate_remote_pending_count "$GATE_REMOTE_TEMPLATE" "$raw" "$tbin")" || pend=""
    case "$pend" in
      ''|*[!0-9]*)
        case "$pend" in unknown:*) printf '%s' "$pend" ;; *) printf 'unknown:session list unreadable (the pending-session count gave no answer)' ;; esac
        return 0 ;;
    esac
    pend=$((10#$pend))
    if [ "$pend" -gt 0 ]; then
      total=$((total + pend)); rem=$((rem + pend))
      if [ "$total" -ge "$cap" ]; then printf 'full:node has %s of %s sessions (%s of them not started yet)' "$total" "$cap" "$pend"; return 0; fi
      if [ "$rem" -ge "$tcap" ]; then printf 'full:node has %s of %s %s sessions (%s of them not started yet)' "$rem" "$tcap" "$GATE_REMOTE_TEMPLATE" "$pend"; return 0; fi
    fi
  fi

  # ga-o3jae1a: o 16 não tem o login do Hetzner a conferir; a última pergunta dele é o freio do provider
  if [ -n "${GATE_REMOTE_ADMISSION:-}" ]; then _gate_remote_admission_state "$ssh_bin" "$tbin" "$secs" "$host"; return 0; fi
  # ga-2wsr0pn: o MBP não tem o login do Hetzner nem o freio do 16: a última pergunta dele é a regra de presença do provider (e o slot_cap de RAM, contra as sessões vivas do host)
  if [ -n "${GATE_REMOTE_PRESENCE:-}" ]; then _gate_remote_presence_state "$ssh_bin" "$tbin" "$secs" "$host" "$total"; return 0; fi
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

# _gate_remote_presence_state <provider> <timeout> <segundos> <host> <vivas> — a última pergunta do MBP: o `gate <host>` do provider (a regra do Athos: ele fora E o MBP saudável, a mesma do mbp-run.sh --check). Uma linha: "room", "full:<porquê>", "unready:<porquê>" ou "unknown:<porquê>".
#   Só um `ok` POSITIVO vale room: rc 0, JSON DO host perguntado (`host`), com ok true E `slot_cap` número >= 1 que se lê só em dígitos (fração, notação científica e texto viram unknown; o oráculo dos construtores confere o mesmo). Só a regra de presença devolve slot_cap numérico: um host sem ela (ou com o freio do 16) libera com slot_cap nulo, e regra ausente NÃO é presença que passou.
#   O slot_cap (a RAM do MBP) é um teto como o `cap`: com tantas sessões vivas no host quanto ele, está cheio. A recusa (rc 1, ok false) traz o motivo do provider («Athos esta no MBP …»).
#   vazio (nada impresso, rc 0) → unknown; falhou/ilegível (rc fora de 0/1, estouro, JSON que não é, jq ausente, slot_cap que não é inteiro >= 1) → unknown também.
_gate_remote_presence_state() {
  local ssh_bin="$1" tbin="$2" secs="$3" host="$4" live="$5" raw="" rc=0 ok="" why="" slots=""
  command -v jq >/dev/null 2>&1 || { printf 'unknown:no jq to read the MBP gate'; return 0; }
  raw="$(GC_SSH_HOST="$host" "$tbin" -k 5 "$secs" "$ssh_bin" gate "$host" 2>/dev/null)" && rc=0 || rc=$?
  case "$rc" in
    0|1) : ;;
    124|137) printf 'unknown:the MBP gate timed out after %ss' "$secs"; return 0 ;;
    *) printf 'unknown:the MBP gate said rc=%s' "$rc"; return 0 ;;
  esac
  ok="$(printf '%s' "$raw" | jq -r --arg h "$host" 'if ((.ok|type) == "boolean") and (.host == $h) then "\(.ok)/\(if ((.slot_cap|type) == "number") and (.slot_cap >= 1) then .slot_cap else "none" end)" else "unread" end' 2>/dev/null)" || ok="unread"
  why="$(printf '%s' "$raw" | jq -r '(.reason // "no reason given") | tostring' 2>/dev/null | head -n 1 | cut -c1-140)" || why=""
  case "$rc:$ok" in
    0:true/*)
      slots="${ok#true/}"
      case "$slots" in ''|*[!0-9]*) printf 'unknown:the MBP gate said ok with no numeric slot_cap (only the presence rule gives one)'; return 0 ;; esac
      if [ "$live" -ge "$slots" ]; then printf 'full:node has %s sessions and the RAM slot cap is %s' "$live" "$slots"; return 0; fi
      printf 'room' ;;
    1:false/*) printf 'unready:%s' "${why:-the MBP gave no reason}" ;;
    *) printf 'unknown:the MBP gate answer was not understood (rc=%s)' "$rc" ;;
  esac
  return 0
}

# _gate_remote_mbp_state — a MESMA pergunta de gate_remote_node_state, feita ao host e ao template do MBP, com a regra de presença do provider no lugar do login do Hetzner (as atribuições valem só durante a chamada; o freio do 16 fica desligado de propósito)
_gate_remote_mbp_state() {
  GATE_REMOTE_TEMPLATE="$GATE_REMOTE_MBP_TEMPLATE" GATE_REMOTE_AGENT_TOML="" GC_SSH_HOST="$GATE_REMOTE_MBP_HOST" GATE_REMOTE_ADMISSION="" GATE_REMOTE_PRESENCE=1 gate_remote_node_state
}

# _gate_remote_mini16_say <linha> — a linha de log do disjuntor: o `warn` do dispatcher quando existe (é o log do gate), senão o stderr
_gate_remote_mini16_say() {
  if declare -F warn >/dev/null 2>&1; then warn "$*"; else printf '%s\n' "$*" >&2; fi
  return 0
}

# _gate_remote_is_mini16 <nome> — TRÊS respostas: 0 = é identidade ou sessão do 16 (o template, ou template-<sufixo>); 1 = não é (um nome legível que não é do 16); 2 = NÃO SEI (vazio, ou com caractere fora de [A-Za-z0-9_.-]:
#   o nome vem de bead e de comentário, isto é, de fora). O 2 não é um 1: quem chama não pode tratar nome que não se lê como «não é do 16» em silêncio.
_gate_remote_is_mini16() {
  case "${1:-}" in
    ''|*[!A-Za-z0-9_.-]*) return 2 ;;
    "$GATE_REMOTE_MINI16_TEMPLATE"|"$GATE_REMOTE_MINI16_TEMPLATE"-*) return 0 ;;
  esac
  return 1
}

# _gate_remote_mini16_file <cooldown|outcomes> — o arquivo do disjuntor (o override do teste, senão $GC_CITY/.gc/gate-remote-mini16.<tipo>), ou NADA quando não há de onde derivá-lo (GC_CITY vazio)
_gate_remote_mini16_file() {
  local o="" b=""
  case "${1:-}" in
    cooldown) o="${GATE_REMOTE_MINI16_COOLDOWN_FILE:-}"; b="gate-remote-mini16.cooldown" ;;
    *)        o="${GATE_REMOTE_MINI16_OUTCOMES_FILE:-}"; b="gate-remote-mini16.outcomes" ;;
  esac
  if [ -n "$o" ]; then printf '%s' "$o"; elif [ -n "${GC_CITY:-}" ]; then printf '%s/.gc/%s' "$GC_CITY" "$b"; fi
  return 0
}

# _gate_remote_mini16_cooldown — "" (o 16 pode ser perguntado), "cooldown:<min> min left: <motivo>" (fora por mais um tempo) ou "unknown:<porquê>" (há arquivo e não deu para ler o prazo).
#   O arquivo é UMA linha, "<instante-limite em segundos> <motivo>".
#   vazio (sem arquivo, ou prazo já vencido) → "": o 16 volta a ser perguntado e o próximo desfecho dele decide (um ruim o tira na hora, um bom fecha o disjuntor)
#   falhou/ilegível (sem caminho, não é arquivo comum que se lê, linha vazia, 1ª palavra que não é um instante, relógio mudo) → unknown: o 16 FICA FORA e o log diz; sem saber se o prazo vale, o degrau que sempre serviu é o seguro
_gate_remote_mini16_cooldown() {
  local f="" line="" dl="" dn="" now="" why=""
  f="$(_gate_remote_mini16_file cooldown)"
  [ -n "$f" ] || { printf 'unknown:no path for the cooldown file (GC_CITY empty)'; return 0; }
  if [ ! -e "$f" ]; then
    if [ -L "$f" ]; then printf 'unknown:cooldown file is a broken link'; fi
    return 0
  fi
  { [ -f "$f" ] && [ -r "$f" ]; } || { printf 'unknown:cooldown file is not a readable file'; return 0; }
  IFS= read -r line < "$f" || true
  dl="${line%% *}"
  case "$dl" in ''|*[!0-9]*) printf 'unknown:cooldown file has no deadline'; return 0 ;; esac
  [ "${#dl}" -le 12 ] || { printf 'unknown:cooldown deadline is not a plausible time'; return 0; }
  dn=$((10#$dl))   # o instante em decimal (zero à esquerda, num arquivo escrito à mão: dentro de $(( )) o bash leria octal e, com 8 ou 9 no número, abortaria); $dl fica como veio, para tirar o prazo do começo da linha
  now="$(date +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) printf 'unknown:the clock did not answer'; return 0 ;; esac
  [ "$now" -lt "$dn" ] || return 0
  why="$(printf '%s' "${line#"$dl"}" | tr -cd '[:print:]' | cut -c1-160)" || why=""
  printf 'cooldown:%s min left:%s' "$(( (dn - now + 59) / 60 ))" "${why:- no reason recorded}"
  return 0
}

# gate_remote_mini16_note <ok|timeout|unlinked|startfail> <bead-de-veredito> <nome>... — o desfecho de um revisor, para o disjuntor do degrau do 16 (ga-cglcrnw). O dispatcher a chama onde decide cada desfecho: `timeout` no ramo de
#   TIMEOUT da Fase C, `unlinked` no veredito que chegou com identidade que não bate (verdict:identity-unlinked), `startfail` na sessão do 16 que morreu ao SUBIR (gate_remote_mini16_note_start_failure, ga-grgi631) e `ok` no que chegou com o vínculo conferido. Vale só se ALGUM dos nomes é do 16: um nome legível que não é do 16 passa sem rastro.
#   Identidade que NÃO se lê (nenhum nome legível: vazio, ou com caractere fora de [A-Za-z0-9_.-], como no verdict:assignee-degraded) não é «não é do 16»: um `timeout` ou `unlinked` assim NÃO é contado (sob dúvida o 16 não sai do degrau por palpite)
#   e o log diz, para o disjuntor não ficar cego E mudo diante de um 16 que perdeu a identidade; um `ok` assim fica calado (roda a cada varredura de todo veredito, e só deixa de fechar o disjuntor, que o prazo fecha).
#   Grava "<instante> <bead> <desfecho>" em .gc/gate-remote-mini16.outcomes (uma vez por bead: a coleta relê a mesma bead a cada varredura). `ok` fecha o disjuntor (apaga o .cooldown); GATE_REMOTE_MINI16_BREAKER_N
#   desfechos ruins SEGUIDOS (nenhum `ok` no meio) gravam o .cooldown por GATE_REMOTE_MINI16_COOLDOWN_SECS. Os desfechos ficam: vencido o prazo o 16 é perguntado de novo e UM ruim o tira outra vez.
#   Devolve sempre 0. O que não deu para registrar ou aplicar (sem caminho, arquivo ilegível, escrita ou remoção que falhou) sai como aviso e o 16 segue como estava: nenhum cooldown novo, nenhum fechado.
gate_remote_mini16_note() {
  declare -F gate_remote_mbp_note >/dev/null 2>&1 && { gate_remote_mbp_note "$@" || true; }   # ga-oonv3sa: o mesmo ponto de chamada do dispatcher alimenta o disjuntor do MBP (nome que não é do MBP passa sem rastro lá; identidade ilegível não é contada lá e quem avisa é ESTA função, com os mesmos argumentos)
  local what="${1:-}" vb="${2:-}" n="" hit=0 known=0 ir=0 of="" cf="" now="" rc=0 lines="" streak="" lim="$GATE_REMOTE_MINI16_BREAKER_N" secs="$GATE_REMOTE_MINI16_COOLDOWN_SECS"
  case "$what" in ok|timeout|unlinked|startfail) : ;; *) return 0 ;; esac
  case "$vb" in ''|*[!A-Za-z0-9_.-]*) return 0 ;; esac
  [ "$#" -ge 3 ] || return 0
  shift 2
  # a resposta 2 (nome que não se lê) NÃO é a 1 (nome legível que não é do 16): só o 1 inocenta o desfecho
  for n in "$@"; do
    ir=0; _gate_remote_is_mini16 "$n" || ir=$?
    case "$ir" in 0) hit=1 ;; 1) known=1 ;; esac
  done
  if [ "$hit" != 1 ]; then
    # vazio (há um nome legível e nenhum é do 16) → não é do 16, passa sem rastro; falhou/ilegível (nenhum nome legível) → NÃO SEI se era o 16: nada é contado e o log diz (o `ok` fica calado, ver acima)
    if [ "$known" = 0 ] && [ "$what" != ok ]; then _gate_remote_mini16_say "mini16 breaker: $what of $vb - the reviewer identity is unreadable (empty, or characters outside [A-Za-z0-9_.-]), so it cannot be told whether it was the 16 - NOT counted"; fi
    return 0
  fi
  of="$(_gate_remote_mini16_file outcomes)"; cf="$(_gate_remote_mini16_file cooldown)"
  if [ -z "$of" ] || [ -z "$cf" ]; then _gate_remote_mini16_say "mini16 breaker: no path for its state files (GC_CITY empty) - $what of $vb NOT recorded"; return 0; fi
  # vazio/falhou/ilegível (o relógio não respondeu um número) → nada é gravado e o aviso diz: o 16 segue como estava
  now="$(date +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) _gate_remote_mini16_say "mini16 breaker: the clock did not answer - $what of $vb NOT recorded"; return 0 ;; esac
  # vazio (sem arquivo) → nenhum desfecho antes, segue; a bead já está lá → o desfecho dela já contou, nada a fazer; falhou/ilegível (grep rc >= 2) → não dá para deduplicar nem contar: nada é gravado
  if [ -e "$of" ]; then
    grep -q -F -e " $vb " "$of" 2>/dev/null && rc=0 || rc=$?
    case "$rc" in
      0) return 0 ;;
      1) : ;;
      *) _gate_remote_mini16_say "mini16 breaker: $of is unreadable - $what of $vb NOT recorded"; return 0 ;;
    esac
  fi
  { printf '%s %s %s\n' "$now" "$vb" "$what" >> "$of"; } 2>/dev/null || { _gate_remote_mini16_say "mini16 breaker: cannot write $of - $what of $vb NOT recorded"; return 0; }
  # o mais velho sai quando passa de 60 linhas (ficam as 30 últimas); falhou → o arquivo só fica maior, sem perda
  lines="$(wc -l < "$of" 2>/dev/null | tr -d ' ')" || lines=0
  case "$lines" in ''|*[!0-9]*) lines=0 ;; esac
  if [ "$lines" -gt 60 ]; then { tail -n 30 "$of" > "$of.tmp.$$"; } 2>/dev/null && mv -f "$of.tmp.$$" "$of" 2>/dev/null || rm -f "$of.tmp.$$" 2>/dev/null || true; fi
  if [ "$what" = ok ]; then
    # vazio (sem .cooldown) → nada a apagar; falhou (rm) → o aviso diz e o prazo segue valendo até vencer
    if [ -e "$cf" ] || [ -L "$cf" ]; then
      if rm -f "$cf" 2>/dev/null; then _gate_remote_mini16_say "mini16 breaker CLOSED: a 16 reviewer delivered ($vb) - $cf removed"; else _gate_remote_mini16_say "mini16 breaker: a 16 reviewer delivered ($vb) but $cf could not be removed"; fi
    fi
    return 0
  fi
  # vazio (nenhum ruim no fim do arquivo) → 0, nada a fazer; falhou/ilegível (awk não rodou, saída que não é número) → nada decidido e o aviso diz
  streak="$(awk '$3 == "ok" { n = 0; next } $3 == "timeout" || $3 == "unlinked" || $3 == "startfail" { n++ } END { print n + 0 }' "$of" 2>/dev/null)" || streak=""
  case "$streak" in ''|*[!0-9]*) _gate_remote_mini16_say "mini16 breaker: could not count the outcomes in $of - no cooldown decided"; return 0 ;; esac
  # zero à esquerda vale decimal e 0 em qualquer grafia (0, 00) volta ao padrão: dentro de $(( )) o bash leria 08 como octal e abortaria o chamador, e 0600 viraria 384 (o `[ ]` lê decimal, por isso o N não precisa do 10#)
  case "$lim" in ''|*[!0-9]*) lim=2 ;; *) [ "$lim" -ge 1 ] || lim=2 ;; esac
  case "$secs" in ''|*[!0-9]*) secs=7200 ;; *) secs=$((10#$secs)); [ "$secs" -ge 1 ] || secs=7200 ;; esac
  [ "$streak" -ge "$lim" ] || return 0
  { printf '%s %s in a row, last %s on %s at %s\n' "$((now + secs))" "$streak" "$what" "$vb" "$(date -u '+%Y-%m-%dT%H:%MZ')" > "$cf.tmp.$$"; } 2>/dev/null && mv -f "$cf.tmp.$$" "$cf" 2>/dev/null \
    || { rm -f "$cf.tmp.$$" 2>/dev/null || true; _gate_remote_mini16_say "mini16 breaker: $streak bad outcomes in a row but $cf could not be written - the 16 stays in the step"; return 0; }
  _gate_remote_mini16_say "mini16 breaker TRIPPED: $streak bad outcomes in a row (last $what on $vb) - the 16 is out of the reviewer step for ${secs}s (cooldown file $cf)"
  return 0
}

# gate_remote_mini16_note_start_failure <bead-de-veredito> <sessão> <roster-json> — ga-grgi631: o revisor do 16 que MORREU AO SUBIR conta no disjuntor na hora, sem esperar o TIMEOUT.
#   Medido 08/12 (pós-reboot 20:21): toda abertura de gate-reviewer-remote-mini16 acabava em `failed-create`; a sessão seguia no roster e a Fase C a trata como «listada = não confirmada morta»,
#   então só o TIMEOUT (48 min por vez) a classificava e o disjuntor, que só contava TIMEOUT e unlinked, deixava o 16 no degrau: LIVE_REVIEWERS=0 por ~1 h, 7 runs presas em dispatching.
#   A identidade vem do TEMPLATE da linha do roster (ou do agent_name), NUNCA do nome da sessão: o nome do incidente era s-ga-wisp-0jusjb, sem o template dentro, e `_gate_remote_is_mini16` o leria como «não é do 16».
#   Conta só se a linha da sessão existe, é do template do 16 e está em `failed-create`. Linha ausente, outro template, outro estado (active, asleep, start-pending...) → nada, em silêncio (o revisor pode estar vivo).
#   Roster que não se lê (jq falhou, saída que não é número) → NÃO contado e o log diz: não é «a sessão não falhou». Uma vez por bead (a Fase C relê a mesma bead a cada varredura; o `note` deduplica). Devolve sempre 0.
gate_remote_mini16_note_start_failure() {
  local vb="${1:-}" sess="${2:-}" roster="${3:-}" hit=""
  [ "$#" -ge 3 ] || return 0
  case "$sess" in ''|*[!A-Za-z0-9_.-]*) return 0 ;; esac
  # vazio (nenhuma linha do 16 em failed-create para esta sessão) → 0, nada a contar; falhou/ilegível (jq rc != 0, ou saída que não é número) → hit="" e o aviso diz
  hit="$(printf '%s' "$roster" | jq -r --arg a "$sess" --arg t "$GATE_REMOTE_MINI16_TEMPLATE" \
    '[(if type=="array" then . else (.sessions // []) end)[]
      | select((.session_name==$a) or (.name==$a) or (.alias==$a) or (.id==$a) or (.agent_name==$a))
      | select((.template==$t or .agent_name==$t) and .state=="failed-create")] | length' 2>/dev/null)" || hit=""
  case "$hit" in
    ''|*[!0-9]*) _gate_remote_mini16_say "mini16 breaker: the session roster could not be read for $sess ($vb) - a failed start of the 16 reviewer NOT counted"; return 0 ;;
    0) return 0 ;;
  esac
  gate_remote_mini16_note startfail "$vb" "$GATE_REMOTE_MINI16_TEMPLATE" || true
  return 0
}

# ga-oonv3sa: o disjuntor do MBP — o gêmeo do do 16 (acima), com o desfecho a mais que o modo de falha de 08/12 pede: `dead` = o revisor do MBP morreu antes de entregar (a sessão que nasce morta não vira TIMEOUT por 24+ min:
#   com o MBP ligado como revisor e o 16 em cooldown o gate ficou 6 min com 0 revisões). Os corpos do 16 ficam como estão (têm bateria de mutantes própria; só o gancho dele ganha UMA linha, a que repassa ao do MBP); a cópia é de propósito e a unificação é de outra fatia.
# _gate_remote_is_mbp <nome> — as mesmas TRÊS respostas de _gate_remote_is_mini16: 0 = é o template do MBP (ou template-<sufixo>); 1 = nome legível que não é; 2 = NÃO SEI (vazio, ou com caractere fora de [A-Za-z0-9_.-])
_gate_remote_is_mbp() {
  case "${1:-}" in
    ''|*[!A-Za-z0-9_.-]*) return 2 ;;
    "$GATE_REMOTE_MBP_TEMPLATE"|"$GATE_REMOTE_MBP_TEMPLATE"-*) return 0 ;;
  esac
  return 1
}

# _gate_remote_mbp_file <cooldown|outcomes> — o arquivo do disjuntor (o override do teste, senão $GC_CITY/.gc/gate-remote-mbp.<tipo>), ou NADA quando não há de onde derivá-lo (GC_CITY vazio)
_gate_remote_mbp_file() {
  local o="" b=""
  case "${1:-}" in
    cooldown) o="${GATE_REMOTE_MBP_COOLDOWN_FILE:-}"; b="gate-remote-mbp.cooldown" ;;
    *)        o="${GATE_REMOTE_MBP_OUTCOMES_FILE:-}"; b="gate-remote-mbp.outcomes" ;;
  esac
  if [ -n "$o" ]; then printf '%s' "$o"; elif [ -n "${GC_CITY:-}" ]; then printf '%s/.gc/%s' "$GC_CITY" "$b"; fi
  return 0
}

# _gate_remote_mbp_cooldown — "" (o MBP pode ser perguntado), "cooldown:<min> min left: <motivo>" (fora por mais um tempo) ou "unknown:<porquê>" (há arquivo e não deu para ler o prazo). O arquivo é UMA linha, "<instante-limite em segundos> <motivo>".
#   vazio (sem arquivo, ou prazo já vencido) → "": o MBP volta a ser perguntado e o próximo desfecho dele decide
#   falhou/ilegível (sem caminho, não é arquivo comum que se lê, linha vazia, 1ª palavra que não é um instante, relógio mudo) → unknown: o MBP FICA FORA e o log diz; sem saber se o prazo vale, o degrau que sempre serviu é o seguro
_gate_remote_mbp_cooldown() {
  local f="" line="" dl="" dn="" now="" why=""
  f="$(_gate_remote_mbp_file cooldown)"
  [ -n "$f" ] || { printf 'unknown:no path for the cooldown file (GC_CITY empty)'; return 0; }
  if [ ! -e "$f" ]; then
    if [ -L "$f" ]; then printf 'unknown:cooldown file is a broken link'; fi
    return 0
  fi
  { [ -f "$f" ] && [ -r "$f" ]; } || { printf 'unknown:cooldown file is not a readable file'; return 0; }
  IFS= read -r line < "$f" || true
  dl="${line%% *}"
  case "$dl" in ''|*[!0-9]*) printf 'unknown:the MBP cooldown file has no deadline'; return 0 ;; esac
  [ "${#dl}" -le 12 ] || { printf 'unknown:cooldown deadline is not a plausible time'; return 0; }
  dn=$(( 10#$dl ))   # o instante em decimal (zero à esquerda, num arquivo escrito à mão: dentro de $(( )) o bash leria octal e, com 8 ou 9 no número, abortaria)
  now="$(date +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) printf 'unknown:the clock did not answer'; return 0 ;; esac
  [ "$dn" -gt "$now" ] || return 0
  why="$(printf '%s' "${line#"$dl"}" | tr -cd '[:print:]' | cut -c1-160)" || why=""
  printf 'cooldown:%s min left:%s' "$(( (dn - now + 59) / 60 ))" "${why:- no reason recorded}"
  return 0
}

# gate_remote_mbp_note <ok|timeout|unlinked|dead> <bead-de-veredito> <nome>... — o desfecho de um revisor, para o disjuntor do degrau do MBP. O dispatcher a chama onde decide cada desfecho (os três do 16 chegam por gate_remote_mini16_note, que a repassa;
#   `dead` vem direto da Fase C, nos dois pontos em que ela julga um revisor morto sem veredito: o primário confirmado fechado (na hora) e, com o prazo estourado, cada pendente que o classificador acha ausente do roster ou em estado morto, mesmo com um irmão vivo;
#   o nome é o da sessão lido da bead de veredito). Vale só se ALGUM dos nomes é do MBP; nome que NÃO se lê não é contado, e quem DIZ isso é o gancho do 16 (mesmos argumentos; o `ok` fica calado lá) para timeout/unlinked, e DESTA função para `dead`, que não passa por ele.
#   Grava "<instante> <bead> <desfecho>" em .gc/gate-remote-mbp.outcomes (uma vez por bead). `ok` fecha o disjuntor (apaga o .cooldown); GATE_REMOTE_MBP_BREAKER_N desfechos ruins SEGUIDOS gravam o .cooldown por GATE_REMOTE_MBP_COOLDOWN_SECS.
#   Devolve sempre 0. O que não deu para registrar ou aplicar sai como aviso e o MBP segue como estava: nenhum cooldown novo, nenhum fechado.
gate_remote_mbp_note() {
  local what="${1:-}" vb="${2:-}" n="" hit=0 known=0 ir=0 of="" cf="" now="" rc=0 lines="" streak="" lim="$GATE_REMOTE_MBP_BREAKER_N" secs="$GATE_REMOTE_MBP_COOLDOWN_SECS"
  case "$what" in ok|timeout|unlinked|dead) : ;; *) return 0 ;; esac
  case "$vb" in ''|*[!A-Za-z0-9_.-]*) return 0 ;; esac
  [ "$#" -ge 3 ] || return 0
  shift 2
  # só a resposta 0 (nome legível do MBP) conta. Nome legível de outro revisor (1) passa sem rastro; nome que NÃO se lê (2) NÃO é contado e NÃO é «não é do MBP»: o aviso, quando há, é do gancho do 16, que recebe os MESMOS argumentos
  # (timeout/unlinked chegam por ele e o `ok` fica calado lá; calar aqui evita a mesma linha em dobro), e DESTA função só para o `dead`, que vem direto da Fase C e não passa por ele
  for n in "$@"; do
    ir=0; _gate_remote_is_mbp "$n" || ir=$?
    case "$ir" in 0) hit=1 ;; 1) known=1 ;; esac
  done
  if [ "$hit" != 1 ]; then
    # vazio (há um nome legível e nenhum é do MBP) → não é do MBP, passa sem rastro; falhou/ilegível (nenhum nome legível) → NÃO SEI se era o MBP: nada é contado e, no `dead`, o log diz
    if [ "$known" = 0 ] && [ "$what" = dead ]; then _gate_remote_mini16_say "mbp breaker: dead of $vb - the reviewer identity is unreadable (empty, or characters outside [A-Za-z0-9_.-]), so it cannot be told whether it was the MBP - NOT counted"; fi
    return 0
  fi
  of="$(_gate_remote_mbp_file outcomes)"; cf="$(_gate_remote_mbp_file cooldown)"
  if [ -z "$of" ] || [ -z "$cf" ]; then _gate_remote_mini16_say "mbp breaker: no path for its state files (GC_CITY empty) - $what of $vb NOT recorded"; return 0; fi
  # vazio/falhou/ilegível (o relógio não respondeu um número) → nada é gravado e o aviso diz: o MBP segue como estava
  now="$(date +%s 2>/dev/null)" || now=""
  case "$now" in ''|*[!0-9]*) _gate_remote_mini16_say "mbp breaker: the clock did not answer - $what of $vb NOT recorded"; return 0 ;; esac
  # vazio (sem arquivo) → nenhum desfecho antes, segue; a bead já está lá → o desfecho dela já contou, nada a fazer; falhou/ilegível (grep rc >= 2) → não dá para deduplicar nem contar: nada é gravado
  if [ -e "$of" ]; then
    grep -q -F -e " $vb " "$of" 2>/dev/null && rc=0 || rc=$?
    case "$rc" in
      0) return 0 ;;
      1) : ;;
      *) _gate_remote_mini16_say "mbp breaker: $of is unreadable - $what of $vb NOT recorded"; return 0 ;;
    esac
  fi
  { printf '%s %s %s\n' "$now" "$vb" "$what" >> "$of"; } 2>/dev/null || { _gate_remote_mini16_say "mbp breaker: cannot write $of - $what of $vb NOT recorded"; return 0; }
  # o mais velho sai quando passa de 60 linhas (ficam as 30 últimas); falhou → o arquivo só fica maior, sem perda
  lines="$(wc -l < "$of" 2>/dev/null | tr -d ' ')" || lines=0
  case "$lines" in ''|*[!0-9]*) lines=0 ;; esac
  if [ "$lines" -gt 60 ]; then { tail -n 30 "$of" > "$of.tmp.$$"; } 2>/dev/null && mv -f "$of.tmp.$$" "$of" 2>/dev/null || rm -f "$of.tmp.$$" 2>/dev/null || true; fi
  if [ "$what" = ok ]; then
    # vazio (sem .cooldown) → nada a apagar; falhou (rm) → o aviso diz e o prazo segue valendo até vencer
    if [ -e "$cf" ] || [ -L "$cf" ]; then
      if rm -f "$cf" 2>/dev/null; then _gate_remote_mini16_say "mbp breaker CLOSED: an MBP reviewer delivered ($vb) - $cf removed"; else _gate_remote_mini16_say "mbp breaker: an MBP reviewer delivered ($vb) but $cf could not be removed"; fi
    fi
    return 0
  fi
  # vazio (nenhum ruim no fim do arquivo) → 0, nada a fazer; falhou/ilegível (awk não rodou, saída que não é número) → nada decidido e o aviso diz
  streak="$(awk '$3 == "ok" { n = 0; next } $3 == "timeout" || $3 == "unlinked" || $3 == "dead" { n++ } END { print n + 0 }' "$of" 2>/dev/null)" || streak=""
  case "$streak" in ''|*[!0-9]*) _gate_remote_mini16_say "mbp breaker: could not count the outcomes in $of - no cooldown decided"; return 0 ;; esac
  # zero à esquerda vale decimal e 0 em qualquer grafia (0, 00) volta ao padrão: dentro de $(( )) o bash leria 08 como octal e abortaria o chamador (o `[ ]` lê decimal, por isso o N não precisa do 10#)
  case "$lim" in ''|*[!0-9]*) lim=3 ;; *) [ "$lim" -gt 0 ] || lim=3 ;; esac
  case "$secs" in ''|*[!0-9]*) secs=7200 ;; *) secs=$(( 10#$secs )); [ "$secs" -gt 0 ] || secs=7200 ;; esac
  [ "$lim" -le "$streak" ] || return 0
  { printf '%s %s in a row, last %s on %s at %s\n' "$((now + secs))" "$streak" "$what" "$vb" "$(date -u '+%Y-%m-%dT%H:%MZ')" > "$cf.tmp.$$"; } 2>/dev/null && mv -f "$cf.tmp.$$" "$cf" 2>/dev/null \
    || { rm -f "$cf.tmp.$$" 2>/dev/null || true; _gate_remote_mini16_say "mbp breaker: $streak bad outcomes in a row but $cf could not be written - the MBP stays in the step"; return 0; }
  _gate_remote_mini16_say "mbp breaker TRIPPED: $streak bad outcomes in a row (last $what on $vb) - the MBP is out of the reviewer step for ${secs}s (cooldown file $cf)"
  return 0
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
  local m16f="" m16s="" m16why="" m16c=""
  local mbpf="" mbps="" mbpwhy="" mbpc=""
  # vazio (bandeira ausente) → off: ninguém ligou o 16, nada é perguntado a ele; falhou/ilegível → unreadable: o 16 fica fora, o Hetzner segue e o log DIZ que a bandeira não se leu
  m16f="$(gate_remote_flag_state "${GATE_REMOTE_MINI16_FLAG_FILE:-}" gate-remote-mini16.on)" || m16f="unreadable"
  case "$m16f" in
    off) ;;
    on)
      # vazio (sem cooldown, ou prazo vencido) → o 16 é perguntado como antes; cooldown ou falhou/ilegível (unknown) → o 16 fica fora SEM pergunta (nem ssh a uma máquina que falha) e o motivo abre a linha de log
      m16c="$(_gate_remote_mini16_cooldown)" || m16c="unknown:cooldown state call failed"
      if [ -n "$m16c" ]; then
        m16s="$m16c"
      else
        m16s="$(_gate_remote_mini16_state)" || m16s="unknown:mini16 state call failed"
      fi
      case "$m16s" in
        room)
          GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_MINI16_TEMPLATE"; GATE_REMOTE_PICK_KIND="node"
          GATE_REMOTE_PICK_WHY="mini16 has room - remote reviewer first"
          return 0 ;;
        full:*|unready:*|unknown:*|cooldown:*) m16why="mini16 ${m16s%%:*} (${m16s#*:}); " ;;
        *) m16why="mini16 state not understood; " ;;
      esac ;;
    *) m16why="mini16 flag UNREADABLE; " ;;
  esac
  # ga-2wsr0pn: o MBP, depois do 16 e antes do Hetzner, com a bandeira PRÓPRIA; a regra de presença do Athos é do provider (`gate mbp`).
  # vazio (bandeira ausente) → off: nada é perguntado ao MBP; falhou/ilegível → unreadable: o MBP fica fora, o Hetzner segue e o log DIZ que a bandeira não se leu
  mbpf="$(gate_remote_flag_state "${GATE_REMOTE_MBP_FLAG_FILE:-}" gate-remote-mbp.on)" || mbpf="unreadable"
  case "$mbpf" in
    off) ;;
    on)
      # ga-oonv3sa: vazio (sem cooldown, ou prazo vencido) → o MBP é perguntado como antes; cooldown ou falhou/ilegível (unknown) → o MBP fica fora SEM pergunta (nem ssh a um notebook que falha) e o motivo abre a linha de log
      mbpc="$(_gate_remote_mbp_cooldown)" || mbpc="unknown:cooldown state call failed"
      if [ -n "$mbpc" ]; then mbps="$mbpc"; else mbps="$(_gate_remote_mbp_state)" || mbps="unknown:mbp state call failed"; fi
      case "$mbps" in
        room)
          GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_MBP_TEMPLATE"; GATE_REMOTE_PICK_KIND="node"
          GATE_REMOTE_PICK_WHY="${m16why}mbp has room - remote reviewer first"
          return 0 ;;
        full:*|unready:*|unknown:*|cooldown:*) mbpwhy="mbp ${mbps%%:*} (${mbps#*:}); " ;;
        *) mbpwhy="mbp state not understood; " ;;
      esac ;;
    *) mbpwhy="mbp flag UNREADABLE; " ;;
  esac
  # a razão do MBP viaja com a do 16 (a ordem do log é a da cadeia: 16, MBP, Hetzner): o bloco abaixo, o do 16, a põe na frente da linha do degrau que enfim serve o revisor
  m16why="${m16why}${mbpwhy}"
  _gate_remote_pick_node
  # o 16 foi tentado e não serviu: a razão dele vai na frente, e `inert` vira `fallback` (inert é silêncio no log do dispatcher, e aqui houve uma tentativa)
  if [ -n "$m16why" ]; then
    GATE_REMOTE_PICK_WHY="${m16why}${GATE_REMOTE_PICK_WHY}"
    [ "$GATE_REMOTE_PICK_KIND" != "inert" ] || GATE_REMOTE_PICK_KIND="fallback"
  fi
  return 0
}
