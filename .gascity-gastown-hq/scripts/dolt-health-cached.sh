#!/bin/bash
# dolt-health-cached.sh — ga-2pqvaep: UM `gc dolt health --json` por minuto para a cidade inteira, lido por todos.
#
# Contents
#   Por quê · Contrato · A idade da leitura · A trava · Estados
#
# POR QUÊ (medido 09/12 22:4x): ~20 `gc dolt health` por minuto (gate a cada rodada de admissão, Pilot e refino a cada varredura,
#   vigias). Cada um testa os 8 bancos com uma GRAVAÇÃO (REPLACE INTO <db>.__gc_read_only_probe) e leva ~25 s no mini 64; quem
#   chama corta em 12-15 s (`timeout`), e o Dolt fica executando a gravação abandonada ("client connection went away": 377-652/h).
#   O próprio teste de saúde era uma das cargas que ele mede.
# CONTRATO: imprime o JSON do último `gc dolt health --json` mais o campo `cache_age_s` e sai 0, ou não imprime nada e sai 1 ("não sei"). NUNCA espera o teste:
#   resultado com menos de DOLT_HEALTH_CACHE_FRESH_S (60) → devolve; mais velho → dispara UMA atualização em segundo plano (trava por
#   mkdir; prazo DOLT_HEALTH_CACHE_PROBE_S, 90, folgado para não abandonar) e devolve o antigo se tiver menos de
#   DOLT_HEALTH_CACHE_MAX_S (600). Mais velho que isso, ausente ou ilegível → sai 1 sem imprimir: quem chama já trata falha como "não sei".
# A IDADE DA LEITURA (ga-6dh445f, achado RARO do gate em ga-2pqvaep): antes a leitura saía sem marca, e quem lia a tratava como medição de agora («lat=42ms, dolt-calm») com até 10 min
#   de idade (a atualização em segundo plano falha, ou ninguém lê por minutos). `cache_age_s` = segundos desde que o teste TERMINOU; a medição em si é mais velha em até a duração
#   do teste (PROBE). Cada chamador aplica a tolerância do seu ritmo: o gate (lê a cada 60 s, só com fila) trata leitura acima de GATE_DOLT_HEALTH_MAX_AGE_S (180) como sem sinal; o Pilot
#   (uma leitura por varredura: StartInterval de 120 s mais uma varredura de minutos) só a registra no log, e o refino (a cada 300 s, fail-open) não muda. O teto MAX_S NÃO baixou de
#   propósito: com ~210 s (2×FRESH+PROBE) um leitor mais lento que isso (o Pilot e o refino) acharia o cache vencido sempre que ninguém mais tivesse lido nos últimos 3,5 min, e no Pilot
#   «ilegível» vira «cede a vez» (ga-seethsh), com o Dolt saudável. Arquivo DATADO DO FUTURO (relógio recuado, cópia restaurada) valeria «fresco» até o relógio alcançá-lo: acima de
#   SKEW (5 s) é «ilegível» (sai 1 e atualiza); dentro da folga (corrida com o mv de outro leitor) a idade sai 0.
# A TRAVA (ga-c2ht4v5, dois achados RARO do gate em ga-arcw20o): refresh.lock.d guarda em «pid» o pid de quem faz a atualização (o worker; na reserva, o subshell). Um worker que MORRE sem soltar a trava (o filho do python morto por
#   sinal entre o fork e o exec — o pipe fecha sem byte e o pai lê «o exec deu certo» —, ou o worker morto no meio do teste) deixava a trava presa até PROBE+30 s, sem worker e sem log, e nesse tempo nenhuma atualização acontecia (o
#   resultado envelhecia até o teto). Agora o leitor seguinte lê o pid e, se esse processo não existe mais (ou é zumbi), recolhe a trava na hora. Pid que não dá para ler (trava sem o arquivo, lixo) ou que ainda existe (inclusive um pid
#   reaproveitado por outro processo) é «não sei»: vale só a regra da idade, como antes. Trava de worker vivo não é recolhida por este caminho (a única exceção é a corrida da reserva descrita em refresh()).
# ESTADOS: fresco = devolve · velho-utilizável = devolve + atualiza · velho-demais/ausente/ilegível/datado-do-futuro = 1 + atualiza · atualização
#   que falha = o arquivo NÃO é trocado (o JSON antigo segue valendo até MAX_S, e `cache_age_s` diz quão velho; nunca vira "saudável" por falta de leitura).
set -u
CITY="${GC_CITY:-${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}}"
DIR="${DOLT_HEALTH_CACHE_DIR:-$CITY/.gc/runtime/dolt-health-cache}"
FRESH="${DOLT_HEALTH_CACHE_FRESH_S:-60}"; MAX="${DOLT_HEALTH_CACHE_MAX_S:-600}"; PROBE="${DOLT_HEALTH_CACHE_PROBE_S:-90}"
SKEW=5
GC_BIN="${DOLT_HEALTH_CACHE_GC:-gc}"
F="$DIR/health.json"; LOCK="$DIR/refresh.lock.d"
mkdir -p "$DIR" 2>/dev/null || exit 1
now=$(date +%s)
age=""
if [ -s "$F" ]; then
  # vazio/ilegível (stat sem número) → age="" (sem idade = sem leitura: refresca e sai 1); nunca vira "fresca" por falta de dado
  mt=$(stat -f %m "$F" 2>/dev/null || stat -c %Y "$F" 2>/dev/null)
  case "$mt" in ''|*[!0-9]*) age="" ;; *) age=$((now - mt)) ;; esac
fi
# ga-6dh445f: idade negativa = arquivo datado do futuro; dentro da folga é corrida de relógio (idade 0), além dela é «ilegível» (age="")
if [ -n "$age" ] && [ "$age" -lt 0 ]; then
  if [ "$age" -ge $((0 - SKEW)) ]; then age=0; else age=""; fi
fi

probe_once() {  # a atualização de fato: grava em temporário e só troca o resultado com JSON de objeto; sempre solta a trava
  tmp="$DIR/health.json.tmp.$$"
  if (cd "$CITY" && GC_CITY="$CITY" timeout "$PROBE" "$GC_BIN" dolt health --json) > "$tmp" 2>/dev/null \
     && jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
    mv -f "$tmp" "$F"
  else
    rm -f "$tmp"
  fi
  rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null   # o pid gravado sai junto com a trava: o rmdir só solta diretório vazio
}

dono_morto() {  # ga-c2ht4v5: $1 = pid gravado na trava. Sai 0 SÓ quando o processo não existe mais ou é zumbi (morreu e ninguém o colheu); vivo ou «não sei» sai 1
  local st
  # vazio (o ps não lista esse pid) → o kill -0 desempata: se o processo responde, está vivo (um ps que não leu não mata a trava de um worker vivo), se também falha, não existe → morto;
  # falhou/ilegível (ps ausente ou sem permissão, que também sai vazio) → o mesmo caminho, e só o par «ps vazio + kill -0 falha» vale como morto; «Z» = zumbi (o ps o lista): morto
  st=$(LC_ALL=C ps -o stat= -p "$1" 2>/dev/null)
  st=${st//[[:space:]]/}
  case "$st" in
    Z*) return 0 ;;
    '') kill -0 "$1" 2>/dev/null && return 1; return 0 ;;
  esac
  return 1
}

refresh() {  # uma atualização por vez; trava de worker morto (o pid gravado nela não existe mais) ou velha (> PROBE+30 s) é recolhida
  if ! mkdir "$LOCK" 2>/dev/null; then
    lm=$(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK" 2>/dev/null)
    case "$lm" in ''|*[!0-9]*) return ;; esac
    # ga-c2ht4v5: vazio (sem o arquivo pid: trava de antes deste conserto, ou o dono ainda não o gravou) → sem dono conhecido, vale só a regra da idade; falhou/ilegível (o cat falha, ou o arquivo tem lixo) → o mesmo
    op=$(cat "$LOCK/pid" 2>/dev/null)
    case "$op" in ''|*[!0-9]*) op="" ;; esac
    dono=desconhecido
    if [ -n "$op" ] && dono_morto "$op"; then dono=morto; fi
    [ "$dono" = morto ] || [ $((now - lm)) -gt $((PROBE + 30)) ] || return
    rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || return
  fi
  # ga-2pqvaep (10/12): a atualização roda num GRUPO DE PROCESSOS PRÓPRIO (setsid). No mesmo grupo de quem leu, o launchd matava o
  # grupo inteiro quando o job chamador (rodada do gate) terminava: a atualização morria no meio, sobrava health.json.tmp.<pid> e
  # o resultado envelhecia (medido: 340 s de idade, 8 temporários órfãos com JSON completo).
  self="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")"
  # ga-arcw20o: vazio → n/a ($self nunca vem vazio: leva «/» e o nome do script); falhou/ilegível ($self não é um arquivo legível: o cd do dirname falhou e $self virou «/nome», ou o script sumiu) → não há script
  # para o worker abrir e vai direto para a atualização de baixo; antes o exec dava certo, o bash do worker não abria o script e saía, e a trava ficava presa até PROBE+30 s, sem worker e sem log
  if [ -f "$self" ] && [ -r "$self" ] && command -v python3 >/dev/null 2>&1; then
    # o filho faz setsid ANTES de o pai voltar (o pai espera o fim do pipe, que só fecha no exec: o w não é herdável): quem leu só sai
    # quando a atualização já está fora do seu grupo — sem a espera, um chamador que mata o grupo logo ao sair ainda a pegava
    # ga-0vlzmsn: vazio → n/a (o exit é 0 ou não); falhou/ilegível (exit ≠ 0: python3 que existe mas não roda — o shim do /usr/bin sem as ferramentas de desenvolvedor, um interpretador removido) →
    # vale como «o worker não nasceu» e o fluxo cai na atualização de baixo; antes o exit era ignorado: a trava ficava presa até PROBE+30 s, sem worker e sem log (o stderr do python vai para /dev/null)
    # ga-arcw20o: o w fica aberto até o exec (o python o cria não herdável: fecha sozinho quando o exec dá certo) e o filho que levanta antes do exec escreve UM byte nele (um exec que dá certo não volta: o finally só roda
    # se ele levantou, e a exceção segue matando o filho). vazio (o pipe fechou sem byte) → vale como «o exec deu certo»: o worker nasceu, sai 0 (um filho morto por sinal antes do exec também cai aqui, e a trava fica com o pid dele: o
    # leitor seguinte vê que morreu e a recolhe, ga-c2ht4v5); byte lido (/bin/bash sumido ou sem permissão, setsid recusado) → sai 1 e o fluxo cai na atualização de baixo; falhou/ilegível (o os.read levanta) → o python sai 1, o
    # mesmo. Antes o filho fechava o w ANTES do exec: a morte dele no exec também fechava o pipe, o pai lia o fim e saía 0, o `&& return` pulava a reserva e a trava ficava presa até PROBE+30 s, sem worker e sem log
    # ga-c2ht4v5: o pai grava o pid do filho em $LOCK/pid ANTES de o filho dar o exec (o filho espera no pipe r2/w2 até o pai fechar o w2; se o pai morrer antes, o fim do pipe também o solta): o pid fica na trava mesmo que o
    # filho morra a qualquer instante depois do fork, e o worker só dá o exec depois de o pai ter tentado gravá-lo (sem essa espera um worker rápido soltaria a trava e o pid atrasado cairia numa trava nova). A gravação que
    # falha (OSError: a trava sumiu, disco cheio) → o worker nasce igual e a trava fica sem dono conhecido: vale só a regra da idade, como antes. O pid é o do worker: o exec mantém o pid do filho
    python3 -I -c 'import os,sys
r,w=os.pipe(); r2,w2=os.pipe(); pid=os.fork()
if pid==0:
    try: os.close(r); os.close(w2); os.setsid(); os.read(r2,1); os.execvp(sys.argv[2], sys.argv[2:])
    finally: os.write(w,b"x")
os.close(w); os.close(r2)
try: open(sys.argv[1],"w").write(str(pid))
except OSError: pass
os.close(w2); sys.exit(1 if os.read(r,1) else 0)' "$LOCK/pid" /bin/bash "$self" --refresh-worker </dev/null >/dev/null 2>&1 && return
  fi
  # sem python3, ou com um que não rodou, ou com um worker que não nasceu (acima): a atualização no grupo de quem leu, como antes do setsid de ga-2pqvaep — sem ele o launchd pode matá-la quando o job chamador termina,
  # e a trava que ficar presa é recolhida pelo próximo leitor (o pid do subshell gravado abaixo morreu: ga-c2ht4v5; sem o pid, depois de PROBE+30 s). Se o python morrer DEPOIS do fork, saem duas atualizações em paralelo: sem dano ao arquivo (o mv -f é atômico)
  ( probe_once ) </dev/null >/dev/null 2>&1 &
  # ga-c2ht4v5: o pid do subshell da atualização, como o python grava o do worker. Gravação que falha (a atualização já terminou e soltou a trava, ou disco cheio) → sem pid: vale só a regra da idade; o erro do redirecionamento vai para /dev/null.
  # Aqui, ao contrário do python, a gravação vem DEPOIS de a atualização começar: se ela terminar e outro leitor criar uma trava nova antes desta linha, o pid morto cai nessa trava e o leitor seguinte a recolhe com a atualização ainda
  # rodando (duas em paralelo, sem dano ao arquivo: o mv -f é atômico) — janela de microssegundos, só na reserva
  { echo "$!" > "$LOCK/pid"; } 2>/dev/null
}

serve() {  # ga-6dh445f: a leitura sai COM a idade; sem conseguir carimbar não há leitura ("não sei"), nunca uma sem idade
  local out
  # vazio (arquivo que não é objeto JSON) → return 1 sem imprimir; falhou/ilegível (jq ausente, arquivo trocado por lixo) → return 1 também
  out=$(jq -c --argjson a "$age" 'if type == "object" then . + {cache_age_s: $a} else empty end' "$F" 2>/dev/null) || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

if [ "${1:-}" = --refresh-worker ]; then probe_once; exit 0; fi

if [ -n "$age" ] && [ "$age" -lt "$FRESH" ] && serve; then
  exit 0
fi
refresh
if [ -n "$age" ] && [ "$age" -lt "$MAX" ] && serve; then
  exit 0
fi
exit 1
