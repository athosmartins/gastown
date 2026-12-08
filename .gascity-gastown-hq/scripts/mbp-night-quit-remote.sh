# mbp-night-quit-remote.sh — o corpo do mbp-night-quit.sh que roda NO MBP (ga-niwhqu6). Não é executável sozinho: o mini o manda por
# `ssh bash -s` depois de um cabeçalho de parâmetros (NQ_*, PRESENCE_*) e da biblioteca mbp-presence.sh (presence_eval). bash 3.2 e
# ferramentas da Apple (ps, plutil, osascript); sem GNU, sem arrays, sem ${x,,}.
#
# Contents
#   Saída · Classificação · Fechar
#
# SAÍDA: linhas `nq:<tipo>|campos`, as únicas que o mini lê (stdout; o caminho normal não escreve no stderr):
#   nq:start|presence=..|why=..|dry=..                 nq:app|<closed|refused|kept|would_close>|<id>|<nome>|<MB>|<código: texto>
#   nq:stop|<presence_uso|pausado|tempo>|<porquê>      nq:fail|<motivo> (nada foi tocado)        nq:end|ok (a linha final: sem ela a saída é incompleta)
# CLASSIFICAÇÃO (um app = um .app sob as raízes NQ_ROOTS COM O EXECUTÁVEL PRINCIPAL em execução, `<app>/Contents/MacOS/...`; a soma do RSS de todos os
#   processos dele, ajudantes inclusos, decide a ordem: o mais pesado primeiro. Bundle que só tem processo de extensão/serviço (.appex de widget, .xpc) NÃO é
#   app em execução: o Weather, o Home e o Stocks aparecem no ps só por causa do widget, e tratá-los como app era a «recusa fantasma» do gate ga-niwhqu6)
#   kept automacao      algum processo do app tem `chrome-cdp`, `--remote-debugging-port` ou `--remote-debugging-pipe` na linha de comando. O AppleScript endereça o APP, não a
#                       instância, e o Chrome de automação é o MESMO Google Chrome.app do pessoal: o app INTEIRO fica
#   kept ilegivel       Info.plist sem CFBundleIdentifier legível (não sei o que é: não toco)        kept id_invalido  id fora de [A-Za-z0-9._-]
#   kept lista          nome ou id na lista embutida (Tailscale, terminais) ou em NQ_KEEP, sem caixa
#   kept nao_rodando    o executável principal estava no ps, mas o macOS diz que o app NÃO está em execução quando o AppleScript pergunta (`is running`):
#                       nada foi enviado, nada é esperado, nada conta como fechado nem como recusado (o app que saiu entre o ps e o quit cai aqui)
#   kept recusou_esta_noite   o id está em NQ_SKIP (recusou antes esta noite)
#   kept agente         LSUIElement/LSBackgroundOnly verdadeiro (barra de menu: a regra 3 do Athos protege «agentes do setup»). Chave AUSENTE depois de um
#                       CFBundleIdentifier lido = app comum (o arquivo abriu, a chave não existe); arquivo que não abre já parou em `ilegivel`
# FECHAR: `tell application id <id> to quit` (o id vai por argv, nunca no texto do AppleScript), com prazo NQ_APP_TIMEOUT_S. O AppleScript responde
#   QUAL dos três estados aconteceu: nq_ran (o app estava em execução e o evento foi entregue) · nq_idle (não estava: nada foi enviado) · outra coisa com
#   rc 0 (não sei o que houve: recusa «resposta_inesperada», nunca «fechou»). rc 0 com nq_ran ainda não é «fechou»: espera até NQ_WAIT_S o executável
#   principal sumir do ps (app que pediu para salvar FICA = recusou). Nunca kill no app: os únicos kills são os do vigia do
#   prazo (no osascript e no próprio vigia). Antes de CADA app: prazo total NQ_TOTAL_S, pausa e presença (lib); o Athos voltou = para antes do PRÓXIMO app
#   (o que está em curso termina em até NQ_APP_TIMEOUT_S + NQ_WAIT_S). NQ_DRY=1 troca o `quit` por `get name` (inofensivo).

NQ_DRY=${NQ_DRY:-0}; NQ_KEEP=${NQ_KEEP:-}; NQ_SKIP=${NQ_SKIP:-}
NQ_ROOTS=${NQ_ROOTS:-/Applications:/System/Applications:/System/Volumes/Preboot/Cryptexes/App/System/Applications:$HOME/Applications}
nq_num() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }
NQ_APP_TIMEOUT_S=$(nq_num "${NQ_APP_TIMEOUT_S:-}" 15); NQ_WAIT_S=$(nq_num "${NQ_WAIT_S:-}" 30); NQ_TOTAL_S=$(nq_num "${NQ_TOTAL_S:-}" 200)
NQ_BUILTIN_KEEP='tailscale|io.tailscale.ipn.macos|io.tailscale.ipn.macsys|finder|terminal|com.apple.terminal|iterm|iterm2|com.googlecode.iterm2|ghostty|com.mitchellh.ghostty|warp|dev.warp.warp-stable|kitty|net.kovidgoyal.kitty|alacritty|org.alacritty|wezterm|com.github.wez.wezterm|hyper|co.zeit.hyper'
TAB=$(printf '\t')

nq_emit() { printf 'nq:%s\n' "$*"; }
nq_clean() { tr -d '|\r\n\t' | cut -c1-140; }
nq_app() { nq_emit "app|$1|$2|$3|$4|$(printf '%s' "$5" | nq_clean)"; }   # resultado id nome MB detalhe

# apps em execução sob as raízes: rss_kb<TAB>bundle<TAB>automação(0|1), o mais pesado primeiro. O app é o PRIMEIRO `.app/` da linha de comando e a linha tem
# de COMEÇAR numa raiz: argumento que cita um app não é o app. O bundle só vale se ALGUM processo seu é o executável principal (`<bundle>/Contents/MacOS/`):
# processo de .appex/.xpc/ajudante soma RSS ao app, mas sozinho não é app em execução.
# vazio (ps sem NENHUMA linha: o mundo real sempre tem processo) → rc 1; falhou/ilegível (ps ou awk) → rc 1; ps com linhas mas nenhum app nas raízes
# (ou só processos de extensão) → rc 0 e nada impresso
nq_apps() {
  local out res
  out=$(ps -axwwo pid=,rss=,command= 2>/dev/null) && [ -n "$out" ] || return 1
  res=$(printf '%s\n' "$out" | awk -v roots="$NQ_ROOTS" '
    BEGIN { n = split(roots, R, ":") }
    { cmd = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", cmd); rss = $2
      i = index(cmd, ".app/"); if (i == 0) next
      b = substr(cmd, 1, i + 3); ok = 0
      for (k = 1; k <= n; k++) if (R[k] != "" && index(b, R[k] "/") == 1) ok = 1
      if (!ok) next
      sum[b] += rss
      if (index(cmd, b "/Contents/MacOS/") == 1) exe[b] = 1
      if (cmd ~ /chrome-cdp|remote-debugging-port|remote-debugging-pipe/) auto[b] = 1 }
    END { for (b in sum) if (exe[b]) printf "%d\t%s\t%d\n", sum[b], b, auto[b] + 0 }') || return 1
  [ -z "$res" ] || printf '%s\n' "$res" | sort -t "$TAB" -k1,1nr
}
nq_plist() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null </dev/null; }   # bundle chave
nq_truthy() { case "$1" in true|TRUE|True|1|YES|yes|Yes) return 0 ;; esac; return 1; }
# 0 = agente (barra de menu) · 1 = app comum · 2 = não sei. Chave ausente é app comum SÓ se o Info.plist ainda abre (releio o id depois de cada falha):
# plutil que falha por outro motivo não pode virar «app comum» (e portanto «pode fechar»)
nq_agent() {
  local k v
  for k in LSUIElement LSBackgroundOnly; do
    if v=$(nq_plist "$1" "$k"); then if nq_truthy "$v"; then return 0; fi
    else nq_plist "$1" CFBundleIdentifier >/dev/null || return 2; fi
  done
  return 1
}
# lista(|) chave-minúscula → 0 está, ou a chave é vazia (não sei quem é: o app FICA) · 1 não está. Só bash: nada que possa falhar em silêncio e virar «não está»
nq_in_list() { [ -n "$2" ] || return 0; case "|$1|" in *"|$2|"*) return 0 ;; esac; return 1; }
# 0 = ainda em execução · 1 = saiu · 2 = não consegui ver
nq_alive() { local l; l=$(nq_apps) || return 2; printf '%s\n' "$l" | awk -F'\t' -v b="$1" '$2 == b { f = 1 } END { exit f ? 0 : 1 }'; }
nq_wait_gone() { # bundle -> 0 saiu · 1 ficou · 2 não sei
  local i=0 r
  while :; do
    nq_alive "$1"; r=$?
    [ "$r" -ne 1 ] || return 0
    [ "$r" -ne 2 ] || return 2
    [ "$i" -lt "$NQ_WAIT_S" ] || return 1
    sleep 1; i=$((i + 1))
  done
}
# roda um comando com prazo; rc 124 = prazo. O vigia larga stdout/stderr (um filho dele segurando o canal do ssh o prenderia até o fim do prazo).
# «O prazo estourou» é decidido pelo MARCADOR que o vigia grava ANTES do kill, nunca por o vigia estar vivo: depois do kill ele ainda vive um instante,
# e olhar o estado de um processo que está saindo dava rc143 no log em vez de timeout (gate ga-niwhqu6: 11 de 40 em bash 5.3, 3 de 40 em 3.2).
# O marcador só reescreve o rc quando o comando morreu de TERM (143): comando que terminou sozinho um instante antes do kill mantém o rc dele. Se o
# marcador não puder ser gravado, o kill sai igual e o log diz osascript_rc143: o app fica aberto de qualquer jeito (só o rótulo perde precisão).
nq_run() { # segundos comando... ; a 1ª linha da saída fica em NQ_OUT
  local s=$1 pid wd rc; shift
  rm -f "$NQ_TMP.deadline"
  "$@" >"$NQ_TMP" 2>&1 </dev/null & pid=$!
  ( sleep "$s"; : > "$NQ_TMP.deadline"; kill "$pid" ) >/dev/null 2>&1 & wd=$!
  wait "$pid" 2>/dev/null; rc=$?
  if [ -e "$NQ_TMP.deadline" ]; then [ "$rc" -ne 143 ] || rc=124; fi
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  NQ_OUT=$(head -n 1 "$NQ_TMP" | nq_clean)
  return "$rc"
}
# O AppleScript RESPONDE qual estado aconteceu: nq_ran (estava em execução e o evento foi entregue) ou nq_idle (não estava: nada foi enviado). Sem o marcador,
# «não estava em execução» e «o evento foi aceito» saíam os dois como rc 0 e vazio, e o primeiro virava «recusou» ou «fechou» por engano (gate ga-niwhqu6).
nq_osa() { # id quit|probe
  local v="quit"; [ "$2" != probe ] || v="get name"
  nq_run "$NQ_APP_TIMEOUT_S" osascript -e 'on run argv' -e 'set bid to item 1 of argv' -e 'if application id bid is running then' -e "tell application id bid to $v" -e 'return "nq_ran"' -e 'end if' -e 'return "nq_idle"' -e 'end run' "$1"
}
# vazio (rc 0 sem saída) → 3, não sei o que houve: NÃO é «entregue»; falhou/ilegível (rc ≠ 0, ou a 1ª linha não é um dos dois marcadores) → 2 ou 3, recusa e o app FICA.
# 0 = evento entregue (o app estava em execução) · 1 = o macOS diz que NÃO estava em execução (nada enviado) · 2 = falhou (rc em NQ_RC) · 3 = rc 0 com uma
# resposta que não conheço. Só 0 segue para a espera; nada além de 0 conta como fechado.
nq_send() { # id quit|probe
  nq_osa "$1" "$2"; NQ_RC=$?
  [ "$NQ_RC" -eq 0 ] || return 2
  case "$NQ_OUT" in nq_ran) return 0 ;; nq_idle) return 1 ;; esac
  return 3
}
nq_why() { # rc do osascript -> «código: texto»
  case "$1" in
    124) echo "timeout: osascript não respondeu em ${NQ_APP_TIMEOUT_S}s" ;;
    *) case "$NQ_OUT" in *1743*) echo "negado: $NQ_OUT" ;; *) echo "osascript_rc$1: $NQ_OUT" ;; esac ;;
  esac
}
# decide se para ANTES do próximo app. Roda no shell que age, nunca em $(...): o presence_eval grava PR_MODE/PR_WHY, e num subshell o porquê que a
# linha `stop` imprimia era o do começo da rodada, não o que causou a parada. Grava NQ_HALT (o código; vazio = segue) e NQ_HALT_WHY (o porquê do MESMO instante).
nq_halt() {
  NQ_HALT=""; NQ_HALT_WHY=""
  if [ $((SECONDS - NQ_T0)) -ge "$NQ_TOTAL_S" ]; then NQ_HALT=tempo; NQ_HALT_WHY="prazo total de ${NQ_TOTAL_S}s"; return 0; fi
  [ "$NQ_DRY" != 1 ] || return 0   # ensaio: não olha presença
  presence_eval   # a lib: leitura ilegível já é «uso»; função ausente deixa PR_MODE vazio, que também não é «livre»
  if [ "${PR_PAUSED:-0}" = 1 ]; then NQ_HALT=pausado; NQ_HALT_WHY="pausa gravada no MBP"
  elif [ "${PR_MODE:-}" != livre ]; then NQ_HALT=presence_uso; NQ_HALT_WHY="${PR_WHY:-sem_porque}"; fi
}

nq_main() {
  local list rss b auto name bid mb lname lbid r v w keepall skipall
  NQ_T0=$SECONDS; NQ_TMP=$(mktemp "${TMPDIR:-/tmp}/nq.XXXXXX") || { nq_emit "fail|mktemp"; return 3; }
  trap 'rm -f "$NQ_TMP" "$NQ_TMP.deadline"' EXIT
  # falhou (tr) → nada é tocado; vazio → só vale a lista embutida
  keepall=$(printf '%s|%s' "$NQ_BUILTIN_KEEP" "$NQ_KEEP" | tr 'A-Z' 'a-z') && skipall=$(printf '%s' "$NQ_SKIP" | tr 'A-Z' 'a-z') || { nq_emit "fail|normalizar as listas (tr)"; return 3; }
  presence_eval; nq_emit "start|presence=${PR_MODE:-}|why=${PR_WHY:-}|dry=$NQ_DRY"
  list=$(nq_apps) || { nq_emit "fail|listagem_falhou (ps)"; return 3; }
  while IFS="$TAB" read -r rss b auto <&3; do
    [ -n "$b" ] || continue
    name=$(printf '%s' "${b##*/}" | sed 's/\.app$//' | nq_clean); mb=$((rss / 1024))
    if [ "$auto" = 1 ]; then nq_app kept - "$name" "$mb" "automacao: o app tem uma instância com chrome-cdp/remote-debugging-port/pipe"; continue; fi
    # vazio/falhou/ilegível → bid vazio → «ilegivel» e o app FICA (nunca vira «pode fechar»); id fora do alfabeto → «id_invalido» e fica
    bid=$(nq_plist "$b" CFBundleIdentifier) || bid=""
    case "$bid" in
      '') nq_app kept - "$name" "$mb" "ilegivel: Info.plist sem CFBundleIdentifier legível"; continue ;;
      *[!A-Za-z0-9._-]*) nq_app kept - "$name" "$mb" "id_invalido: fora de [A-Za-z0-9._-]"; continue ;;
    esac
    lname=$(printf '%s' "$name" | tr 'A-Z' 'a-z'); lbid=$(printf '%s' "$bid" | tr 'A-Z' 'a-z')
    if nq_in_list "$keepall" "$lname" || nq_in_list "$keepall" "$lbid"; then nq_app kept "$bid" "$name" "$mb" "lista: nunca fecha"; continue; fi
    if nq_in_list "$skipall" "$lbid"; then nq_app kept "$bid" "$name" "$mb" "recusou_esta_noite: não pergunto de novo"; continue; fi
    # agente? chave ausente → app comum (desde que o Info.plist ainda abra); falhou/ilegível → «ilegivel» e o app FICA
    nq_agent "$b"; r=$?
    if [ "$r" -eq 0 ]; then nq_app kept "$bid" "$name" "$mb" "agente: barra de menu"; continue; fi
    if [ "$r" -ne 1 ]; then nq_app kept "$bid" "$name" "$mb" "ilegivel: não consegui ler se é agente (o Info.plist parou de abrir)"; continue; fi
    nq_halt
    if [ -n "$NQ_HALT" ]; then nq_emit "stop|$NQ_HALT|$(printf '%s' "$NQ_HALT_WHY" | nq_clean)"; break; fi
    # ensaio: `get name` no lugar de `quit` (inofensivo). Só «entregue» segue; «não está em execução» é mantido sem espera; falha e resposta desconhecida são recusa
    v=quit; [ "$NQ_DRY" != 1 ] || v=probe
    nq_send "$bid" "$v"; r=$?
    case "$r" in
      0) ;;
      1) nq_app kept "$bid" "$name" "$mb" "nao_rodando: o macOS diz que o app não está em execução (nada enviado)"; continue ;;
      2) nq_app refused "$bid" "$name" "$mb" "$(nq_why "$NQ_RC")"; continue ;;
      *) nq_app refused "$bid" "$name" "$mb" "resposta_inesperada: ${NQ_OUT:-vazia}"; continue ;;
    esac
    if [ "$NQ_DRY" = 1 ]; then nq_app would_close "$bid" "$name" "$mb" "ensaio: evento inofensivo aceito"; continue; fi
    nq_wait_gone "$b"; w=$?
    case "$w" in
      0) nq_app closed "$bid" "$name" "$mb" "saiu" ;;
      1) nq_app refused "$bid" "$name" "$mb" "ficou_aberto: não saiu em ${NQ_WAIT_S}s (provavelmente pediu para salvar)" ;;
      *) nq_app refused "$bid" "$name" "$mb" "nao_sei: não consegui conferir se saiu (ps falhou)" ;;
    esac
  done 3<<NQEOF
$list
NQEOF
  nq_emit "end|ok"
}
nq_main
