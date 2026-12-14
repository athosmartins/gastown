#!/usr/bin/env bash
# mbp-run.sh — roda testes dirigidos (pytest) ou um comando pesado (rea/jadx/...) no nó Linux de testes (Hetzner) ou no MacBook Pro.
#
# Contents
#   Por quê · Uso · Códigos de saída · O nó Linux (ga-zri39b) · Presença do Athos · Toggle · Como funciona · Segurança
#
# POR QUÊ (Athos 11/10): o mini vive com load 40-60 e swap alto; os MESMOS 231 testes de lot_groups levam
#   161 s no mini e 5,3 s no MBP. O MBP (16 GB, 12 CPUs) vira nó de capacidade, com chave de ligar/desligar.
#   (Athos 13/10) 100% dos testes vão a um servidor externo: o nó Linux é o destino PADRÃO, o MBP vira reserva e o mini o último recurso.
#
# USO
#   mbp-run.sh [--repo wa|ps] [--dir <worktree>] -- <args do pytest>        # ex.: -- tests/test_x.py -q
#        (ps = checkout de código do property_scrapers em ~/.property-scrapers/runtime/main, não o rig-contêiner)
#   mbp-run.sh --exec [--push P]... [--pull REL:LOCAL]... [--env K=V]... [--keep] -- <comando> [args]
#        (REA/APK; o comando roda em ~/gt-remote/exec/<slot>; --push copia P para ./in/; --pull traz REL de volta;
#         o scratch é APAGADO ao fim (capturas de REA nunca ficam) salvo --keep. Para redirecionar saída use
#         `-- sh -c 'rea ... > out.json'`.)
#   mbp-run.sh --exec --node-first [...] -- <comando>    # (ga-kfxzpt; é o que o rea-run.sh passa) tenta o nó Linux ANTES do MBP; as condições estão em "O NÓ LINUX", item --EXEC
#   mbp-run.sh --exec --go [--push P]... [--env K=V]... -- <comando>      # go build/test/vet no MBP (ga-edkfip)
#        (--go põe no comando as 3 variáveis de CGO que o build do engine (cmd/gc) exige no MBP: CGO_CPPFLAGS=-I…/icu4c/include,
#         CGO_LDFLAGS=-L…/icu4c/lib e CGO_CXXFLAGS=-isystem …/MacOSX.sdk/usr/include/c++/v1 (o c++ das Command Line Tools do MBP não acha
#         <cstddef> sozinho). Um --env do chamador com o mesmo nome VENCE. --go implica --exec. O --push P cai em ./in/<P> e o comando roda
#         um nível acima: `-- sh -c 'cd in && go test ./internal/mail/...'`. Receita inteira: docs/runbooks/mbp-offload.md, "Go no MBP".)
#   mbp-run.sh --seed wa|ps          # (re)semeia a árvore-base e o site-packages do MBP (com checagem de hash)
#   mbp-run.sh --check               # imprime a saúde do MBP (preflight, com a presença do Athos e as tarefas em curso) e sai
#   mbp-run.sh --remote-pause on|off # grava/remove ~/gt-remote/PAUSE no MBP (a chave "pausar até eu liberar"; quem chama é o mbp-offload.sh)
#   mbp-run.sh --install-tools       # copia mbp-presence.sh e mbp-controle.sh (como `gascity-mbp`) para ~/gt-remote/bin/ no MBP
#   mbp-run.sh --host linux|mbp ...  # fixa UM host (sem a cadeia): vale para --check e --seed, e é como o shadow roda o lado do MBP
#        --host linux --check          saúde do nó Linux (preflight + bandeira + janela da sombra)
#        --host linux --seed wa        (re)semeia a base do nó pelo filtro de segurança + node_guard (conteúdo), audita o destino (nome, conteúdo, JWT) e reinstala as dependências se o freeze mudou
#        --host linux --seed ps        só o venv do PS no nó (gt-remote/venv-ps, do freeze do venv local do PS, sem pacote do macOS): não leva árvore nenhuma, o código do PS chega pelo espelho git
#
# CÓDIGOS DE SAÍDA — qualquer 96..99 significa "rode local": quem chama NUNCA trata isso como falha de teste.
#   0..95  código do pytest/comando remoto (propagado)
#   99  offload desligado (falta $CITY/.gc/mbp-offload.on) OU pausado pelo Athos (arquivo $CITY/.gc/mbp-offload.pause no mini,
#       ou ~/gt-remote/PAUSE no MBP): ambos são "o dono mandou não usar", e quem chama roda local do mesmo jeito
#   98  MBP indisponível/sem saúde (ssh > 5 s, RAM disponível < 3 GB, pressão de memória acima de "normal", swap
#       CRESCENDO > 128 MB entre duas leituras com 2 s de intervalo (~3 s de relógio), swap usado >= 8 GB, algum desses sinais ilegível, bateria <= 40% sem
#       tomada, ou ssh caiu no meio da execução). Swap usado ALTO mas parado NÃO recusa (ga-9e2rjh): o macOS não
#       devolve swap depois de uma pressão. Cada recusa vai para o log com o motivo (campo "reason").
#   97  configuração (uso errado, árvore-base ausente no MBP -> rode --seed)
#   96  slots ocupados (o teto depende da presença do Athos: veja abaixo)
#
# O NÓ LINUX (ga-zri39b; servidor alugado por hora, teste de 1 semana aprovado pelo Athos em 13/10, ssh alias `hetzner-teste`)
#   LIGA/DESLIGA  arquivo $CITY/.gc/hetzner-node.on (apagar = desligar; o nó em si é do Mayor). Independe do mbp-offload.on e da pausa do Athos:
#                 a pausa existe porque o MBP é o notebook dele, o nó é máquina dedicada (presença sempre LIVRE).
#   CADEIA        nó Linux -> MBP -> mini, com os mesmos códigos 96..99: qualquer motivo para o nó não rodar (bandeira, inalcançável, sem saúde,
#                 slots cheios, base ausente, ssh que caiu no meio, filtro ilegível, repo que não é wa, teste mac-only) cai no MBP, e daí no
#                 que já existia. Servidor fora do ar NUNCA trava o gate. O pytest vai ao nó sempre; o --exec só com --node-first (item seguinte).
#   --EXEC        (ga-kfxzpt) sem --node-first o --exec é só do MBP, como sempre: o build de Go (--go), o laboratório do Dolt e a conferência do jsonl levam variáveis, binários e dados que NÃO podem ir ao servidor alugado.
#                 Com --node-first a cadeia é a mesma (nó -> MBP; 96..99 quando nenhum rodou) e o nó só entra se: (1) o preflight dele diz `rea_tools=<lista>` (hetzner-rea-tools.sh install; `none` = nunca instalado,
#                 vazio = marcador ilegível ou meio instalado: o nó NÃO é usado) e o comando não cita uma ferramenta conhecida (rea, ghidra, adb...) que a lista não tem; o `rea` só vai se for `rea <subcomando> ...` com o
#                 subcomando em scripts/rea-node-allowlist.txt (lista de PERMITIDOS, com o porquê de cada um; ga-03w2fck): subcomando fora da lista, forma que não se lê (`sh -c`, `env`, opção antes do subcomando) ou lista ilegível = MBP, motivos
#                 `rea-fora-da-lista:<sub>` · `rea-forma-desconhecida` · `rea-lista-ilegivel` (o rc 1 de um subcomando que o nó não atende é veredito, não 126/127: por isso a decisão é antes); (2) cada --push é UM arquivo comum de pacote de app
#                 (apk, aab, jar, asar, so, exe...) de até HETZNER_EXEC_PUSH_MAX_MB (1024); diretório, link e qualquer outra extensão ficam no MBP. O --exec não passa pelo filtro nem pelo node_guard do pytest, então o CONTEÚDO é conferido por
#                 scripts/hetzner-push-scan.py (ga-jq08gyi): os magic bytes do tipo que o nome diz e a lista de telefones/CPFs (os limiares do hetzner-pii-scan.py) no arquivo e em CADA membro de zip, recursivo; retido ou "não deu para ler" = MBP;
#                 (3) só vão ao nó os --env da ALLOWLIST (JADX_HEAP_MB, APKTOOL_HEAP_MB e REA_*; o veto por nome de segredo — TOKEN, SECRET, KEY, PASS, AUTH, COOKIE, CRED, SESSION — vale por cima) e nenhum valor de --env nem palavra do comando
#                 tem cara de credencial (JWT, sk-, Bearer, chave privada, token de provedor, URL com usuário:senha@). O que não passa roda no MBP, não é erro. rc 126/127 do nó (o shell não achou ou não executou o comando) não é veredito: o comando roda no MBP.
#                 O scratch do nó nasce VAZIO a cada execução e é apagado ao fim; o ssh que cai no meio não deixa apagar, e as capturas ficam lá até o próximo uso do mesmo slot. Só comando de leitura/recon: a queda no meio refaz tudo no host seguinte.
#   SEGURANÇA     o rsync para o nó usa SÓ scripts/hetzner-rsync-filter.wa.txt, com --delete-excluded. O filtro olha NOME e pasta, nunca o conteúdo: nome de segredo
#                 ou de dado conhecido não sai, e fora de tests/ só sai código e os arquivos de dado/config listados POR CAMINHO (nome desconhecido fica inerte).
#                 Filtro fora da forma que o filter_sane confere = o nó NÃO é usado. O CONTEÚDO é conferido por node_guard (scripts/hetzner-pii-scan.py): arquivo
#                 com lista de telefones/CPFs fica no mini, e se a varredura não termina o nó NÃO é usado.
#   MAC-ONLY     scripts/hetzner-mac-only.txt (um glob por linha) + $CITY/.gc/hetzner-mac-only.learned (aprendido pela sombra): bateria com algum
#                 alvo da lista pula o nó (launchd/plist, osascript, /Users, ADB). Lista ilegível = o nó NÃO é usado (inerte).
#   SOMBRA        nas primeiras 24 h da bandeira (HETZNER_SHADOW_WINDOW_S) ~10% das baterias (HETZNER_SHADOW_PCT) rodam TAMBÉM no MBP, em paralelo;
#                 rc diferente (ou arquivos reprovados diferentes) vai para $CITY/.gc/logs/hetzner-shadow.jsonl e os arquivos divergentes entram na
#                 lista aprendida. Quem chamou recebe sempre o resultado do nó; a sombra só mede. rc de AMBIENTE (96..99, 124, 126/127, >=128) de um
#                 dos lados não é veredito de teste: vira `skipped` e NADA é aprendido (a lista aprendida não expira). O mesmo vale para saída de um
#                 dos lados que não abre: "não consegui ler" não é "nenhum arquivo reprovou".
#   PARALELISMO   pytest-xdist (-n) em baterias grandes (>= HETZNER_XDIST_MIN_TESTS testes, 40), com núcleos / baterias em curso; nunca por cima de
#                 -n, -p no:xdist, --pdb, --co, --lf... do chamador. O ganho do nó é o paralelismo: um teste só empata com o mini.
#   LOG           toda linha de $CITY/.gc/logs/mbp-run.jsonl traz "host":"hetzner"|"mbp" (e "shadow":1 no lado de sombra do MBP).
#   REPO hq       (ga-kz76o7) os selftests bash da fábrica: `mbp-run.sh --repo hq --dir <hq> -- scripts/x.selftest.sh [args]` roda `bash` no nó (sem venv), com
#                 filtro próprio (hetzner-rsync-filter.hq.txt: só código/doc das pastas do hq; .beads .gc .dolt-backup backup nunca saem), lista mac-only própria
#                 (hetzner-mac-only.hq.txt + $CITY/.gc/hetzner-mac-only.hq.learned) e a mesma sombra. Alvo que não é *.selftest.sh relativo ao worktree = 97, nada
#                 roda. Base do nó: `--host linux --seed hq`. O hq NÃO vai ao MBP (97 = quem chamou roda local). ps no nó: ainda não (cai no MBP).
#                 AMBIENTE (ga-q9vyyn): selftest que reprova com "No such file or directory" num caminho DENTRO do espelho que EXISTE no worktree (o filtro não o levou: executável sem
#                 extensão, por ex.) devolve 97 + "AMBIENTE: …", não o rc da bateria; o log leva rc 97 e a recusa `ambiente-espelho`, e a sombra não aprende nada. Executável sem extensão
#                 entra no filtro do hq por caminho exato (Seção 4 de hetzner-rsync-filter.hq.txt; o filter_sane recusa `+` de nome-curinga sem ponto). Só vale para o hq (selftest).
#
# PRESENÇA DO ATHOS (ga-77c1qg; decisão dele em 12/10: o MBP é o notebook de trabalho dele, o mini é o servidor)
#   O preflight lê, NO MBP e na mesma chamada ssh, se o Athos está lá (scripts/mbp-presence.sh: tela bloqueada, ou sem teclado/mouse
#   há >= 10 min e nenhum app segurando a tela acesa). Só evidência positiva de "fora" libera carga alta; leitura que falha = em uso.
#   LIVRE  teto de slots = o MENOR entre os núcleos do MBP (MBP_MAX_SLOTS troca esse número; núcleos ilegíveis = 3) e o que a RAM de
#          agora sustenta (1 + (RAM disponível - 3 GB) / MBP_SLOT_MEM_MB, 768 MB); `nice -n 10`. O preflight aceita o MBP livre com RAM a partir de
#          MBP_MIN_AVAIL_MB_LIVRE (2048 MB; nunca acima de MBP_MIN_AVAIL_MB): admite 1 execução, não multiplica (a conta de slots segue pelos 3 GB).
#   EM USO só roda se o MBP estiver saudável pelos critérios abaixo, com 1 slot NO TOTAL (MBP_USE_SLOTS; um slot livre não basta se
#          outros números estão ocupados por uma rodada de quando ele estava fora), e tudo nosso em prioridade de fundo
#          (`taskpolicy -b` + `nice -n 19`: no Apple Silicon isso empurra o processo para os núcleos de eficiência).
#   Durante a execução um vigia no MBP reavalia a presença a cada MBP_WATCH_S (5 s): se o Athos voltou (ou pausou), a árvore de
#   processos da execução cai para prioridade de fundo na hora; nada novo começa. Nunca volta a subir (rebaixar é o lado seguro).
#   MBP_FORCE_PRESENCE=uso trata o MBP como "em uso" (só piora; não existe forçar "livre"). Cada linha do log traz `presence` e `demoted`.
#
# TOGGLE: scripts/mbp-offload.sh on|off|pause|resume|status (arquivo-bandeira; o botão do painel é a bead de painel).
# COMO FUNCIONA: preflight (1 ssh) -> slot (mkdir atômico em ~/gt-remote/slots/N, dono=host:pid:epoch, reaping de
#   dono morto/idade) -> espelho por slot (~/gt-remote/mirror/<repo>-N, clone APFS da base na 1ª vez) -> rsync do
#   worktree do chamador -> pytest no venv do MBP com nice -> stream -> libera o slot -> log jsonl.
# SEGURANÇA: só testes dirigidos (nunca a suíte inteira). Não envia .git, venv, shared/data, *.db. Nenhum segredo
#   viaja no comando; o MBP usa o mesmo `secret`/Bitwarden do mini quando a tarefa precisar (decisão do Athos).
set -o pipefail

CITY=${MBP_CITY:-${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}}
HERE="$(cd "$(dirname "$0")" && pwd)"
# Host do MBP (ga-bmmxka): MBP_HOST definido pelo chamador vale como está (nunca sondado). Ausente → vazio aqui; ensure_mac_host resolve
# na PRIMEIRA vez que um caminho vai mesmo falar com o MBP (use_host mbp): a sonda custa até ~2 s com o MBP fora, e --host linux, o
# offload desligado (rc 99) e os modos só-nó não pagam isso.
# shellcheck source=mbp-host.sh
. "$HERE/mbp-host.sh"
MAC_HOST=${MBP_HOST:-}
MBP_HOST=$MAC_HOST     # MBP_HOST é o host-ALVO da vez (use_host troca entre o MBP e o nó Linux); o MBP é o padrão de todos os modos que não são pytest
FLAG="$CITY/.gc/mbp-offload.on"
PAUSEFILE="$CITY/.gc/mbp-offload.pause"
LOG="$CITY/.gc/logs/mbp-run.jsonl"
PRESENCE_LIB="$HERE/mbp-presence.sh"
CONTROLE="$HERE/mbp-controle.sh"
KEEPAWAKE_SH="$HERE/mbp-keepawake.sh"           # a trava de sono do MBP entre sessões (ga-z7wcapj): roda NO MBP, num LaunchAgent
MIN_AVAIL_MB=${MBP_MIN_AVAIL_MB:-3072}
MAX_SWAP_MB=${MBP_MAX_SWAP_MB:-8192}               # TETO absoluto do swap usado; sozinho não decide mais (era 5120, ga-9e2rjh)
MAX_SWAP_MB_LIVRE=${MBP_MAX_SWAP_MB_LIVRE:-16384}  # teto com o MBP LIVRE (bloqueado/ocioso): swap parado de dias antes recusava o dia todo (31/10: 8.784 MB, pressão normal, 51% livre)
MAX_SWAP_GROWTH_MB=${MBP_MAX_SWAP_GROWTH_MB:-128}  # swap que CRESCE mais que isto na janela abaixo = o MBP está trocando memória agora
SWAP_SAMPLE_S=${MBP_SWAP_SAMPLE_S:-2}
[ "$SWAP_SAMPLE_S" -ge 1 ] 2>/dev/null || SWAP_SAMPLE_S=2   # janela em segundos: precisa ser inteiro >= 1; outra coisa volta ao padrão
MAX_PRESSURE=${MBP_MAX_PRESSURE_LEVEL:-1}          # nível do kernel: 1 normal, 2 aviso, 4 crítico; acima disto recusa
MIN_BATT=${MBP_MIN_BATT:-40}
num_or() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }   # inteiro sem sinal, ou o padrão
# Piso de RAM com o MBP LIVRE (ga-o01cub8; 07/12: tela bloqueada e 2921 MB disponíveis num MBP de 16 GB com os apps do Athos abertos recusavam com 3072, e o Pilot não levava nem 1 bead). O preflight só o usa no MBP em modo livre (o nó Linux não) e se for MENOR que o MIN_AVAIL_MB.
# vazio → 2048 (o padrão); ilegível (não é inteiro sem sinal) → o MIN_AVAIL_MB: sem piso menor, a recusa mais estrita, nunca um piso inventado
MIN_AVAIL_MB_LIVRE=$(num_or "${MBP_MIN_AVAIL_MB_LIVRE:-2048}" "$MIN_AVAIL_MB")
MAX_SLOTS=$(num_or "${MBP_MAX_SLOTS:-}" "")        # teto em modo LIVRE; vazio = núcleos do MBP (3 se não der para ler)
[ -z "$MAX_SLOTS" ] || [ "$MAX_SLOTS" -ge 1 ] || MAX_SLOTS=""
FALLBACK_SLOTS=3
SLOT_MEM_MB=$(num_or "${MBP_SLOT_MEM_MB:-768}" 768)   # RAM que se reserva por execução ao calcular o teto do modo LIVRE
[ "$SLOT_MEM_MB" -ge 1 ] || SLOT_MEM_MB=768
USE_SLOTS=$(num_or "${MBP_USE_SLOTS:-1}" 1)        # teto TOTAL em modo EM USO
[ "$USE_SLOTS" -ge 1 ] || USE_SLOTS=1
AWAY_S=$(num_or "${MBP_AWAY_IDLE_S:-600}" 600)     # sem teclado/mouse por tanto tempo = "fora" (se a tela não estiver bloqueada)
[ "$AWAY_S" -ge 1 ] || AWAY_S=600
WATCH_S=$(num_or "${MBP_WATCH_S:-5}" 5)            # intervalo do vigia que rebaixa a prioridade quando o Athos volta
[ "$WATCH_S" -ge 1 ] || WATCH_S=5
SLOT_MAX_AGE=${MBP_SLOT_MAX_AGE_S:-14400}
RUN_TIMEOUT=${MBP_RUN_TIMEOUT_S:-3600}
# Teto de tempo DO LADO REMOTO (ga-vg16lk). O `timeout` do run_remote só mata o ssh LOCAL; o `bash -s` do outro lado não tem tty (não recebe SIGHUP) e seguia sozinho: um selftest ficou 15 h no nó, 1 núcleo e 10 GB de /tmp.
# O script remoto agora leva o próprio prazo: RUN_TIMEOUT + folga (o `timeout` local dispara primeiro e dá o rc 124 de sempre; o remoto é a rede de segurança) e, depois do TERM, o KILL após MBP_KILL_S.
# RUN_TIMEOUT que não é número >= 1 (vazio, texto, sufixo como 30m, 0 = "sem teto" do `timeout`) conta como 3600: o teto remoto nunca desliga. Folga: inteiro >= 0 (padrão 60); KILL: inteiro >= 1 (padrão 10).
REMOTE_GRACE_S=$(num_or "${MBP_REMOTE_GRACE_S:-}" 60)
REMOTE_KILL_S=$(num_or "${MBP_REMOTE_KILL_S:-}" 10); REMOTE_KILL_S=$(( 10#$REMOTE_KILL_S )); [ "$REMOTE_KILL_S" -ge 1 ] || REMOTE_KILL_S=10
DEADLINE_BASE=$(num_or "$RUN_TIMEOUT" 3600); [ "$DEADLINE_BASE" -ge 1 ] || DEADLINE_BASE=3600
REMOTE_DEADLINE_S=$(( 10#$DEADLINE_BASE + 10#$REMOTE_GRACE_S ))
SSH_BIN=${MBP_SSH:-ssh}
umask 077
mkdir -p "$HOME/.ssh/cm" 2>/dev/null && chmod 700 "$HOME/.ssh/cm" 2>/dev/null   # sockets do ssh ficam num dir privado, nunca em /tmp (mbp-sec 11/10)
RSYNC_BIN=${MBP_RSYNC:-rsync}
SSH_OPTS_MAC="-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o ControlMaster=auto -o ControlPath=$HOME/.ssh/cm/%C -o ControlPersist=60"
SSH_OPTS=$SSH_OPTS_MAC
ME="$(hostname -s 2>/dev/null || echo mini)"
OWNER="$ME:$$:$(date +%s)"

# ---- o nó Linux (ga-zri39b) ---------------------------------------------------------------------------------------------------
NODE_HOST=${HETZNER_NODE_HOST:-hetzner-teste}
NODE_FLAG="$CITY/.gc/hetzner-node.on"
NODE_FILTER=${HETZNER_RSYNC_FILTER:-$HERE/hetzner-rsync-filter.wa.txt}
NODE_MAC_ONLY=${HETZNER_MAC_ONLY_LIST:-$HERE/hetzner-mac-only.txt}
NODE_LEARNED="$CITY/.gc/hetzner-mac-only.learned"
NODE_SHADOW_LOG="$CITY/.gc/logs/hetzner-shadow.jsonl"
# filtro, lista mac-only e lista aprendida são POR REPO (wa = os nomes acima; a variável de ambiente, quando dada, vale para qualquer repo: é o que o selftest usa)
NODE_WINDOW_ANCHOR="$NODE_FLAG"; SHADOW_BHOST=mbp   # a janela da sombra conta da hora deste arquivo; o outro lado da sombra (mbp, ou mini para o hq)
node_files_for() { case "$1" in hq) NODE_FILTER=${HETZNER_RSYNC_FILTER:-$HERE/hetzner-rsync-filter.hq.txt}; NODE_MAC_ONLY=${HETZNER_MAC_ONLY_LIST:-$HERE/hetzner-mac-only.hq.txt}; NODE_LEARNED="$CITY/.gc/hetzner-mac-only.hq.learned"
  NODE_HQ_SEEDED="$CITY/.gc/hetzner-node.hq.seeded"; [ -e "$NODE_HQ_SEEDED" ] && NODE_WINDOW_ANCHOR="$NODE_HQ_SEEDED"; SHADOW_BHOST=mini ;; esac; }   # hq: a sombra roda no MINI (o hq não tem MBP) e a janela conta da semeadura
# valor fora de 0..100 (ou não numérico) volta ao padrão 10, e NÃO satura em 100: um erro de digitação (1000) não pode dobrar a carga do MBP — o lado seguro de um valor inválido é o padrão
NODE_SHADOW_PCT=$(num_or "${HETZNER_SHADOW_PCT:-10}" 10); [ "$NODE_SHADOW_PCT" -le 100 ] || NODE_SHADOW_PCT=10
NODE_SHADOW_WINDOW_S=$(num_or "${HETZNER_SHADOW_WINDOW_S:-86400}" 86400)   # a janela conta da hora da bandeira (touch na bandeira reabre a sombra)
NODE_SHADOW_WAIT_S=$(num_or "${HETZNER_SHADOW_WAIT_S:-120}" 120)           # quanto esperar o lado do MBP depois que o nó terminou
NODE_MAX_SLOTS=$(num_or "${HETZNER_MAX_SLOTS:-6}" 6); [ "$NODE_MAX_SLOTS" -ge 1 ] || NODE_MAX_SLOTS=6
NODE_MIN_DISK_MB=$(num_or "${HETZNER_MIN_DISK_MB:-2048}" 2048)
NODE_XDIST_MIN=$(num_or "${HETZNER_XDIST_MIN_TESTS:-40}" 40)
NODE_XDIST_OFF=${HETZNER_XDIST_OFF:-0}                                     # 1 = nunca injeta -n
NODE_PERSIST_S=$(num_or "${HETZNER_SSH_PERSIST_S:-600}" 600)               # ssh mini->nó custa ~3 s por conexão (RTT 200 ms): a conexão é reaproveitada entre baterias
SSH_OPTS_NODE="-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o ControlMaster=auto -o ControlPath=$HOME/.ssh/cm/%C -o ControlPersist=$NODE_PERSIST_S"
HOSTKIND=mac; HOSTLOG=mbp; HNAME=MBP
SHADOW_RUN=${MBP_RUN_SHADOW:-0}                                            # 1 = este processo é o lado de MBP de uma sombra (o log o marca)
ensure_mac_host() { # vazio → MAC_HOST já definido (do chamador ou de uma resolução anterior): fica; falhou/ilegível → helper ausente ou saída vazia: o Tailscale
  [ -n "$MAC_HOST" ] || MAC_HOST=$(mbp_default_host 2>/dev/null)
  [ -n "$MAC_HOST" ] || MAC_HOST=${MBP_TS_HOST:-athos@athoss-macbook-pro}
}
use_host() { # linux | mbp
  case "$1" in
    linux) HOSTKIND=linux; HOSTLOG=hetzner; HNAME="nó Linux"; MBP_HOST=$NODE_HOST; SSH_OPTS=$SSH_OPTS_NODE ;;
    *)     ensure_mac_host
           HOSTKIND=mac;   HOSTLOG=mbp;     HNAME=MBP;        MBP_HOST=$MAC_HOST;  SSH_OPTS=$SSH_OPTS_MAC ;;
  esac
}

EXCLUDES=(--exclude .git --exclude venv --exclude .venv --exclude crew --exclude refinery --exclude .worktrees
  --exclude shared/data --exclude __pycache__ --exclude node_modules --exclude '*.db' --exclude '*.db-wal'
  --exclude '*.db-shm' --exclude .pytest_cache
  --exclude /.beads --exclude /.repo.git --exclude /.viewer-deploy-clone --exclude /.playwright-mcp --exclude /.gc
  --exclude /.claude --exclude /scratchpad --exclude /logs --exclude '/shared/logs*' --exclude '/shared/*backup*'
  --exclude '.env' --exclude '.env.*' --exclude '*.pem' --exclude '*.key' --exclude '*.p12' --exclude '*.pfx' --exclude '*.crt'
  --exclude 'id_rsa*' --exclude 'id_ed25519*' --exclude '*.kdbx' --exclude 'credentials*.json' --exclude 'client_secret*.json'
  --exclude 'cookies*.json' --exclude 'cookies*.txt' --exclude '*.session' --exclude 'auth/' --exclude 'auth-*/' --exclude 'auth_*/'
  --exclude 'auth.bak*/' --exclude '*.sqlite' --exclude '*.sqlite3')   # nomes de módulo (auth_gate.py, pdpj_token.py) continuam indo: só dir/arquivo de credencial fica

say() { printf 'mbp-run: %s\n' "$*" >&2; }
usage() { sed -n '2,/^[^#]/{/^#/p;}' "$0" | sed 's/^# \{0,1\}//' >&2; }   # só o bloco de comentário do topo (o limite fixo 2,36 vazava código quando o cabeçalho mudava)

repo=""; dir="$PWD"; mode=pytest; seed_repo=""
pause_arg=""; ka_arg=""; host_sel=auto
pushes=(); pulls=(); envs=(); keep=0; audit_dirs=(); golang=0; nodefirst=0
while [ $# -gt 0 ]; do
  case "$1" in
    --host) host_sel="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --repo) repo="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --dir) dir="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --exec) mode=exec; shift ;;
    --seed) mode=seed; seed_repo="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --check) mode=check; shift ;;
    --remote-pause) mode=remote_pause; pause_arg="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --install-tools) mode=install_tools; shift ;;
    --keepawake) mode=keepawake; ka_arg="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --audit-node) mode=audit_node; audit_dirs+=("${2:-}"); shift $(( $# > 1 ? 2 : 1 )) ;;
    --push) pushes+=("${2:-}"); shift $(( $# > 1 ? 2 : 1 )) ;;
    --pull) pulls+=("${2:-}"); shift $(( $# > 1 ? 2 : 1 )) ;;
    --env) envs+=("${2:-}"); shift $(( $# > 1 ? 2 : 1 )) ;;
    --go) golang=1; shift ;;
    --node-first) nodefirst=1; shift ;;
    --keep) keep=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    *) break ;;
  esac
done

case "$host_sel" in auto|linux|mbp) ;; *) say "uso: --host linux|mbp"; exit 97 ;; esac
# --go (ga-edkfip): as 3 variáveis de CGO do build de Go no MBP (receita medida pelo dog-6 na ga-yi067e: sem as três o build do engine
# cai em "icu headers" e depois em "<cstddef> not found"). Vão NA FRENTE de qualquer --env do chamador: no `env K=V K=V` o último vence,
# então um --env CGO_LDFLAGS=… do chamador troca o valor daqui. --go sozinho (modo ainda pytest) vira --exec; com --seed/--check/… é uso errado.
if [ "$golang" = 1 ]; then
  [ "$mode" != pytest ] || mode=exec
  [ "$mode" = exec ] || { say "--go só vale com --exec (é para um go build/test no MBP)"; exit 97; }
  envs=("CGO_CPPFLAGS=-I/opt/homebrew/opt/icu4c/include" "CGO_LDFLAGS=-L/opt/homebrew/opt/icu4c/lib"
        "CGO_CXXFLAGS=-isystem /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include/c++/v1" "${envs[@]+"${envs[@]}"}")
fi
# --node-first (ga-kfxzpt): só no --exec, sem --host (a cadeia é a escolha) e sem --go (as variáveis de CGO acima são caminhos do macOS). Qualquer outra combinação é uso errado e nada roda.
if [ "$nodefirst" = 1 ]; then
  [ "$mode" = exec ] && [ "$host_sel" = auto ] && [ "$golang" = 0 ] || { say "--node-first só vale com --exec, sem --host e sem --go (o build de Go é do MBP)"; exit 97; }
fi
# nomes na máquina remota: no MBP a base é gt-remote/whatsapp_automation e o venv gt-remote/venv; no nó Linux (montado pelo Mayor) são wa-base e venv-wa.
# O nó tem wa e hq (hq-base, sem venv: "none" = não conferir); ps no nó Linux não existe (vazio → o chamador cai no MBP). O hq não existe no MBP (vazio → 97, roda local).
base_of() { if [ "$HOSTKIND" = linux ]; then case "$1" in wa) echo wa-base ;; hq) echo hq-base ;; esac; else case "$1" in wa) echo whatsapp_automation ;; ps) echo property_scrapers ;; esac; fi; }
venv_of() { if [ "$HOSTKIND" = linux ]; then case "$1" in wa) echo venv-wa ;; hq) echo none ;; esac; else case "$1" in wa) echo venv ;; ps) echo venv-ps ;; esac; fi; }
local_root_of() { case "$1" in wa) echo /Users/athos/gt/whatsapp_automation ;; ps) echo /Users/athos/.property-scrapers/runtime/main ;; hq) echo "$CITY" ;; esac; }
kind_of() { case "$1" in hq) echo selftest ;; *) echo pytest ;; esac; }   # pytest: <venv>/bin/python -m pytest · selftest: bash <x>.selftest.sh (o hq não tem pytest)
KIND=pytest
local_venv_of() { case "$1" in wa) echo /Users/athos/gt/whatsapp_automation/venv ;; ps) echo /Users/athos/.property-scrapers/runtime/main/venv ;; esac; }

rssh() { "$SSH_BIN" $SSH_OPTS "$MBP_HOST" bash -s; }
rssh_s() { "$SSH_BIN" $SSH_OPTS "$MBP_HOST" bash -s -- "$@"; }   # idem, com argumentos posicionais para o script

log_run() { # repo mode slot rc secs   (+ globais PRES e DEMOTED: o estado em que a execução largou e se foi rebaixada no meio)
  mkdir -p "$(dirname "$LOG")" 2>/dev/null
  # host: onde a execução rodou (hetzner|mbp); shadow=1 só no lado de MBP de uma sombra (esse rc não é o que o chamador recebeu)
  printf '{"ts":"%s","repo":"%s","mode":"%s","slot":"%s","rc":%s,"secs":%s,"nargs":%s,"presence":"%s","demoted":%s,"host":"%s"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" "$4" "$5" "$(( $# - 5 ))" "${PRES:--}" "${DEMOTED:-0}" "$HOSTLOG" "$([ "$SHADOW_RUN" = 1 ] && printf ',"shadow":1')" >> "$LOG" 2>/dev/null || true
}

# ---- leitura do preflight ---------------------------------------------------------------------------------------
PF=""; REFUSAL=""; REFUSAL_RC=98; PRES=""; PRES_WHY=""; NCPU=""; DEMOTED=0
isnum() { [ "$1" -ge 0 ] 2>/dev/null; }                 # inteiro sem sinal; vazio e texto NÃO são número
isint() { [ "$1" -eq "$1" ] 2>/dev/null; }              # inteiro com sinal (o delta do swap pode ser negativo)
pf_get() { printf '%s\n' "$PF" | sed -n "s/^$1=//p" | head -1; }
refuse() { REFUSAL="$1"; say "$2 — rode local"; }       # $1 = motivo para o log, $2 = mensagem; quem chama faz `return 98` (ou 99 se pausado)

# Uma recusa do preflight vira UMA linha no log, com o motivo e os números que a causaram: sem isso "recusa indevida" não se
# mede (antes só execuções que rodaram eram logadas). Só o caminho normal chama isto; --check e --seed não contam como recusa.
log_refusal() { # usa REFUSAL e PF
  local a s d p
  # campo vazio/ilegível → grava null (não 0): "não consegui ler" nunca se confunde com "li zero" no log
  a=$(pf_get avail_mb); s=$(pf_get swap_mb); d=$(pf_get swap_delta_mb); p=$(pf_get pressure)
  isnum "$a" || a=null; isnum "$s" || s=null; isint "$d" || d=null; isnum "$p" || p=null
  mkdir -p "$(dirname "$LOG")" 2>/dev/null
  printf '{"ts":"%s","repo":"-","mode":"preflight","slot":"-","rc":%s,"secs":0,"nargs":0,"reason":"%s","avail_mb":%s,"swap_mb":%s,"swap_delta_mb":%s,"pressure":%s,"presence":"%s","host":"%s"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${REFUSAL_RC:-98}" "${REFUSAL:-desconhecido}" "$a" "$s" "$d" "$p" "${PRES:--}" "$HOSTLOG" "$([ "$SHADOW_RUN" = 1 ] && printf ',"shadow":1')" >> "$LOG" 2>/dev/null \
    || say "AVISO: recusa '${REFUSAL:-desconhecido}' NÃO gravada em $LOG — a contagem de 72 h (mbp-offload.sh counts) não vai incluí-la"
}

# ---- script remoto: cabeçalho comum (marcador + parâmetros + biblioteca de presença) -------------------------------------
# $1 = nome do marcador (primeira linha: é por ele que o stub do selftest reconhece o script). A biblioteca mbp-presence.sh roda NO
# MBP; se não der para lê-la aqui, o MBP é tratado como "em uso" (presence= vazio) — nunca como livre — e o aviso sai no stderr.
remote_header() {
  local lib
  printf '# MBP:%s\n' "$1"
  printf 'PRESENCE_AWAY_S=%s\nPRESENCE_WATCH_S=%s\nPRESENCE_LIB_ONLY=1\n' "$AWAY_S" "$WATCH_S"
  if [ "$HOSTKIND" = linux ]; then
    # máquina dedicada: não há Athos para proteger. Presença é SEMPRE livre e nunca há pausa remota; a biblioteca do macOS (ioreg/pmset) nem é enviada.
    printf '%s\n' 'presence_eval() { PR_MODE=livre; PR_WHY=dedicada; PR_LOCKED=; PR_IDLE=; PR_HOLD=; PR_PAUSED=0; }' \
      'presence_probe() { presence_eval; echo "presence=livre"; echo "presence_why=dedicada"; echo "paused=0"; }'
    return 0
  fi
  [ "${MBP_FORCE_PRESENCE:-}" = uso ] && printf 'PRESENCE_FORCE_USO=1\n'
  lib=$(cat "$PRESENCE_LIB" 2>/dev/null)
  if [ -n "$lib" ]; then printf '%s\n' "$lib"
  else
    say "AVISO: biblioteca de presença $PRESENCE_LIB ilegível — o MBP conta como EM USO"
    printf '%s\n' 'presence_eval() { PR_MODE=uso; PR_WHY=ilegivel:biblioteca; PR_LOCKED=; PR_IDLE=; PR_HOLD=; if [ -e "$HOME/gt-remote/PAUSE" ]; then PR_PAUSED=1; else PR_PAUSED=0; fi; }' \
      'presence_probe() { presence_eval; echo "presence="; echo "presence_why=$PR_WHY"; echo "paused=$PR_PAUSED"; }'
  fi
}

# ---- preflight: UMA chamada ssh; imprime pares k=v -------------------------------------------------------------
#
# CRITÉRIO (ga-9e2rjh): RAM disponível (free+inactive+speculative) + pressão de memória do kernel + CRESCIMENTO do swap numa
# janela curta; o swap usado virou só um TETO absoluto. O macOS não devolve o swap depois de uma pressão: o MBP ocioso fica em
# ~5 GB "usados" (medido 11/10: 4,9-5,2 GB parado) e o limiar antigo de 5 GB recusou uma execução com 3,8 GB de RAM sobrando.
# Medido ocioso em 11/10: pressão nível 1, memory_pressure 54% livre, swap parado em 5105 MB. O compressor (5,3 GB, 32% da RAM
# mesmo ocioso) só é REPORTADO: com esse ruído de base ele não serve de porta.
#
# PRESENÇA (ga-77c1qg): a mesma chamada traz presence=livre|uso (+ presence_why), paused, ncpu e as tarefas em curso (task=...). A
# presença NÃO recusa por si: ela decide o TETO de slots e a prioridade (ver o cabeçalho). Só a pausa recusa (rc 99).
# Preflight do nó Linux: os MESMOS pares k=v do macOS, lidos de /proc (o 2º argumento posicional é a raiz do /proc, só o selftest muda).
#   RAM = MemAvailable · swap = SwapTotal - SwapFree (e o crescimento entre duas leituras) · pressão = PSI de memória, mapeada para os níveis do
#   macOS (1 normal, 2 aviso, 4 crítico) para o lado local julgar igual · bateria não existe (power=ac) · presença = sempre livre (máquina dedicada).
#   Mesma regra de sempre: leitura que vazia, falha ou vem em formato inesperado deixa o campo VAZIO, nunca 0 e nunca "normal" — o lado local
#   lê campo vazio como "não consegui saber" e recusa. Sem swap nenhum (SwapTotal 0) é uma leitura VÁLIDA de 0.
preflight_script_linux() {
  remote_header PREFLIGHT
  printf 'PSI_S2=%s\nPSI_F2=%s\nPSI_S4=%s\nPSI_F4=%s\nWAVENV=%s\n' "$(num_or "${HETZNER_PSI_SOME_WARN:-10}" 10)" "$(num_or "${HETZNER_PSI_FULL_WARN:-1}" 1)" \
    "$(num_or "${HETZNER_PSI_SOME_CRIT:-40}" 40)" "$(num_or "${HETZNER_PSI_FULL_CRIT:-10}" 10)" "$(HOSTKIND=linux venv_of wa)"
  cat <<'EOF'
SAMPLE_S=${1:-2}; PROC=${2:-/proc}
[ "$SAMPLE_S" -ge 1 ] 2>/dev/null || SAMPLE_S=2
isnum() { [ "$1" -ge 0 ] 2>/dev/null; }
mi() { awk -v k="$1:" '$1 == k && $2 ~ /^[0-9]+$/ && $3 == "kB" { print $2; exit }' "$PROC/meminfo" 2>/dev/null; }
swap_used() { local st sf; st=$(mi SwapTotal); sf=$(mi SwapFree); if isnum "$st" && isnum "$sf" && [ "$sf" -le "$st" ]; then echo $(( (st - sf) / 1024 )); fi; }
s1=$(swap_used)
ma=$(mi MemAvailable)
if isnum "$ma"; then echo "avail_mb=$(( ma / 1024 ))"; else echo "avail_mb="; fi
echo "compressed_mb="
# PSI: `some` e `full` avg10 = % do tempo, nos últimos 10 s, com tarefas paradas esperando memória. Faltou uma das duas linhas, ou o formato mudou → NADA
psi_level() { awk -v s2="$PSI_S2" -v f2="$PSI_F2" -v s4="$PSI_S4" -v f4="$PSI_F4" '
  ($1 == "some" || $1 == "full") { for (i = 2; i <= NF; i++) if ($i ~ /^avg10=[0-9]+(\.[0-9]+)?$/) { sub(/^avg10=/, "", $i); v[$1] = $i + 0; got[$1] = 1 } }
  END { if (!(got["some"] && got["full"])) exit 1
        if (v["some"] >= s4 || v["full"] >= f4) print 4; else if (v["some"] >= s2 || v["full"] >= f2) print 2; else print 1 }'; }
lvl=$(psi_level 2>/dev/null < "$PROC/pressure/memory")
if isnum "$lvl"; then echo "pressure=$lvl"; else echo "pressure="; fi
echo "mem_free_pct="
echo "power=ac"
echo "batt="
echo "load=$(awk '{print $1}' "$PROC/loadavg" 2>/dev/null)"
nc=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null)
if isnum "$nc" && [ "$nc" -ge 1 ]; then echo "ncpu=$nc"; else echo "ncpu="; fi
# disco livre do home, em MB (rsync de worktree + espelhos por slot). ilegível → vazio
echo "disk_mb=$(df -Pk "$HOME" 2>/dev/null | awk 'NR == 2 && $4 ~ /^[0-9]+$/ { print int($4 / 1024) }')"
# pytest-xdist no venv do nó: 1 tem · 0 não tem · vazio = não consegui olhar (o lado local trata vazio como 0: não injeta -n)
sp=$(ls -d "$HOME/gt-remote/$WAVENV"/lib/python3*/site-packages 2>/dev/null | head -1)
if [ -n "$sp" ] && ls "$sp" >/dev/null 2>&1; then if ls "$sp" | grep -q '^pytest_xdist-'; then echo "xdist=1"; else echo "xdist=0"; fi; else echo "xdist="; fi
# ferramentas de REA do nó (hetzner-rea-tools.sh install grava o marcador `ready` por último): none = nunca instalado · lista (java,jadx,apktool,rea...) = marcador com TOOLS= e os três executáveis no lugar (mais o bin/rea, se a lista diz rea) ·
# vazio = não consegui saber (marcador que existe e não abre, sem TOOLS=, ou instalação incompleta); o lado local trata vazio como "não usa o nó", nunca como none nem como lista
rt=$HOME/.local/share/rea-tools
if [ ! -e "$rt/ready" ]; then echo "rea_tools=none"
else t=$(sed -n 's/^TOOLS=//p' "$rt/ready" 2>/dev/null | head -n 1 | tr ' ' ','); if [ -n "$t" ] && [ -x "$rt/bin/java" ] && [ -x "$rt/bin/jadx" ] && [ -x "$rt/bin/apktool" ] && { case ",$t," in *,rea,*) [ -x "$rt/bin/rea" ] ;; esac; }; then echo "rea_tools=$t"; else echo "rea_tools="; fi; fi
presence_probe
for d in "$HOME"/gt-remote/slots/*/; do
  [ -d "$d" ] || continue
  tn=${d%/}; tn=${tn##*/}
  echo "task=$tn|$(cat "$d/owner" 2>/dev/null | tr -d ' |\n')|$(cat "$d/info" 2>/dev/null | tr '\n|' '  ' | cut -c1-160)|$(stat -c %Y "$d" 2>/dev/null)"
done
sleep "$SAMPLE_S"
s2=$(swap_used)
echo "swap_mb=$s2"
if isnum "$s1" && isnum "$s2"; then echo "swap_delta_mb=$(( s2 - s1 ))"; else echo "swap_delta_mb="; fi
EOF
}

preflight_script() {
  if [ "$HOSTKIND" = linux ]; then preflight_script_linux; return; fi
  remote_header PREFLIGHT
  cat <<'EOF'
SAMPLE_S=${1:-2}
[ "$SAMPLE_S" -ge 1 ] 2>/dev/null || SAMPLE_S=2
isnum() { [ "$1" -ge 0 ] 2>/dev/null; }
# swap usado em MB inteiros. vazio/formato inesperado ("used = <n>M|G" ausente) → imprime NADA; falhou → imprime NADA
swap_used() { sysctl -n vm.swapusage 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "used" && $(i+1) == "=") { v = $(i+2); u = substr(v, length(v)); sub(/[MG]$/, "", v); if ((u == "M" || u == "G") && v ~ /^[0-9]+(\.[0-9]+)?$/) { print int(u == "G" ? v * 1024 : v); exit } } }'; }
s1=$(swap_used)
# vm_stat vazio/falhou → page size e contadores vazios → avail_mb e compressed_mb saem vazios
vm=$(vm_stat 2>/dev/null)
ps=$(printf '%s\n' "$vm" | sed -n 's/.*page size of \([0-9][0-9]*\) bytes.*/\1/p' | head -1)
g() { printf '%s\n' "$vm" | awk -v k="$1" 'index($0, k) == 1 { gsub(/[^0-9]/, "", $NF); print $NF; exit }'; }
free=$(g "Pages free"); inact=$(g "Pages inactive"); spec=$(g "Pages speculative"); comp=$(g "Pages occupied by compressor")
if isnum "$ps" && isnum "$free" && isnum "$inact" && isnum "$spec"; then echo "avail_mb=$(( (free + inact + spec) * ps / 1048576 ))"; else echo "avail_mb="; fi
if isnum "$ps" && isnum "$comp"; then echo "compressed_mb=$(( comp * ps / 1048576 ))"; else echo "compressed_mb="; fi
# nível de pressão do kernel (1 normal, 2 aviso, 4 crítico). vazio/falhou/ilegível → pressure= vazio, NUNCA "1"
lvl=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null)
if isnum "$lvl"; then echo "pressure=$lvl"; else echo "pressure="; fi
# memory_pressure: só informativo (não decide). vazio/falhou/ilegível → campo vazio
mp=$(memory_pressure 2>/dev/null | sed -n 's/^System-wide memory free percentage: \([0-9][0-9]*\)%.*/\1/p' | head -1)
echo "mem_free_pct=$mp"
# fonte de energia: "AC Power" → ac, "Battery Power" → battery; pmset vazio/falhou/formato inesperado → power= VAZIO (nunca "battery")
b=$(pmset -g batt 2>/dev/null)
if printf '%s\n' "$b" | grep -q 'AC Power'; then echo "power=ac"; elif printf '%s\n' "$b" | grep -q 'Battery Power'; then echo "power=battery"; else echo "power="; fi
echo "batt=$(echo "$b" | grep -o '[0-9]*%' | head -1 | tr -d '%')"
echo "load=$(sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}')"
# núcleos: vazio/ilegível/zero → ncpu= vazio (o lado local cai no teto de reserva, nunca num teto inventado)
nc=$(sysctl -n hw.ncpu 2>/dev/null)
if isnum "$nc" && [ "$nc" -ge 1 ]; then echo "ncpu=$nc"; else echo "ncpu="; fi
# presença do Athos + pausa (biblioteca mbp-presence.sh, colada acima)
presence_probe
# tarefas do Gas City em curso (uma linha por slot): task=<n>|<dono host:pid:epoch>|<info>|<mtime>. Só informativo.
for d in "$HOME"/gt-remote/slots/*/; do
  [ -d "$d" ] || continue
  tn=${d%/}; tn=${tn##*/}
  echo "task=$tn|$(cat "$d/owner" 2>/dev/null | tr -d ' |\n')|$(cat "$d/info" 2>/dev/null | tr '\n|' '  ' | cut -c1-160)|$(stat -f %m "$d" 2>/dev/null)"
done
# segunda leitura do swap, SAMPLE_S segundos depois da primeira. qualquer das duas ilegível → delta vazio (não 0)
sleep "$SAMPLE_S"
s2=$(swap_used)
echo "swap_mb=$s2"
if isnum "$s1" && isnum "$s2"; then echo "swap_delta_mb=$(( s2 - s1 ))"; else echo "swap_delta_mb="; fi
EOF
}

preflight() {
  local out rc avail swap delta pressure power batt disk tswap tmin
  REFUSAL=""; REFUSAL_RC=98
  # Script remoto: toda leitura que vazia, falha ou vem em formato inesperado deixa o campo VAZIO (nunca 0, nunca "normal");
  # o lado local lê campo vazio como "não consegui saber" e recusa (estado inerte). $1 = janela da amostra de swap, em segundos.
  out=$(preflight_script | rssh_s "$SWAP_SAMPLE_S" 2>/dev/null); rc=$?
  [ $rc -eq 0 ] && [ -n "$out" ] || { REFUSAL=inalcancavel; say "$HNAME inalcançável (ssh rc=$rc) — rode local"; return 98; }
  PF="$out"
  # Presença: valor ausente ou fora de {livre,uso} é "uso" (nunca "livre"); MBP_FORCE_PRESENCE=uso só piora.
  PRES=$(pf_get presence); PRES_WHY=$(pf_get presence_why); NCPU=$(pf_get ncpu)
  case "$PRES" in livre|uso) ;; *) PRES=uso; PRES_WHY=${PRES_WHY:-ilegivel:presenca} ;; esac
  [ "${MBP_FORCE_PRESENCE:-}" = uso ] && { PRES=uso; PRES_WHY=forcado; }
  # Pausa do Athos (arquivo no MBP): vem antes da saúde — é uma ordem dele, não uma medida. Só o literal 1 pausa (o teste do arquivo
  # é um [ -e ], que não tem terceiro estado).
  if [ "$(pf_get paused)" = 1 ]; then
    REFUSAL_RC=99; refuse pausado_mbp "$HNAME pausado pelo Athos ($(pf_get pause_info))"; return 99
  fi
  # Lado local: campo AUSENTE ou ilegível ≠ valor baixo. Os três estados (tem / não tem / não consegui saber) NUNCA caem no
  # mesmo resultado: ilegível recusa com motivo "ilegivel:<campo>" (distinto de ram/pressao/swap) para o log não mentir.
  avail=$(pf_get avail_mb); swap=$(pf_get swap_mb); delta=$(pf_get swap_delta_mb); pressure=$(pf_get pressure)
  power=$(pf_get power); batt=$(pf_get batt)
  isnum "$avail" || { refuse ilegivel:avail "RAM disponível do $HNAME ilegível"; return 98; }    # gate:ilegivel-avail
  # Piso da RAM: no MBP LIVRE (o Athos não está usando; pressão normal e swap parado são conferidos nas linhas seguintes) vale o MIN_AVAIL_MB_LIVRE, se for MENOR que o de sempre; em uso, presença ilegível (PRES=uso) ou no nó Linux, vale o MIN_AVAIL_MB.
  # O piso menor só ADMITE o MBP: o slot_cap segue pelo MIN_AVAIL_MB (não multiplica execuções sobre uma RAM que já estava abaixo do piso antigo).
  # MIN_AVAIL_MB ilegível: o -lt falha, vale ele mesmo, e o -ge abaixo falha também e recusa (como já era)
  tmin=$MIN_AVAIL_MB; if [ "$HOSTKIND" = mac ] && [ "$PRES" = livre ] && [ "$MIN_AVAIL_MB_LIVRE" -lt "$MIN_AVAIL_MB" ]; then tmin=$MIN_AVAIL_MB_LIVRE; fi
  [ "$avail" -ge "$tmin" ] || { refuse ram "$HNAME sem RAM livre ($avail MB < $tmin)"; return 98; }    # gate:ram
  case "$pressure" in 1|2|4) ;; *) refuse ilegivel:pressure "pressão de memória do $HNAME ilegível (nível '${pressure:-}')"; return 98 ;; esac    # gate:ilegivel-pressao
  [ "$pressure" -le "$MAX_PRESSURE" ] || { refuse pressao "$HNAME sob pressão de memória (nível $pressure > $MAX_PRESSURE; 1=normal 2=aviso 4=crítico)"; return 98; }    # gate:pressao
  isint "$delta" || { refuse ilegivel:swap_delta "crescimento do swap do $HNAME ilegível"; return 98; }    # gate:ilegivel-delta
  [ "$delta" -le "$MAX_SWAP_GROWTH_MB" ] || { refuse swap_cresce "$HNAME trocando memória agora (swap cresceu $delta MB em ${SWAP_SAMPLE_S}s > $MAX_SWAP_GROWTH_MB)"; return 98; }    # gate:cresce
  isnum "$swap" || { refuse ilegivel:swap "swap usado do $HNAME ilegível"; return 98; }    # gate:ilegivel-swap
  # Teto do swap: no MBP LIVRE (o Athos não está usando) vale o teto maior — pressão normal e swap parado já foram conferidos acima,
  # e o macOS não devolve swap antigo. Em uso, presença ilegível (PRES=uso) ou no nó Linux, vale o teto de sempre.
  tswap=$MAX_SWAP_MB; if [ "$HOSTKIND" = mac ] && [ "${PRES:-uso}" = livre ]; then tswap=$MAX_SWAP_MB_LIVRE; fi
  [ "$swap" -lt "$tswap" ] || { refuse swap_teto "$HNAME com swap acima do teto ($swap MB >= $tswap; presença ${PRES:-?})"; return 98; }    # gate:teto
  # fonte de energia ilegível recusa com motivo próprio (antes caía em "battery" e virava recusa por bateria baixa no log)
  case "$power" in ac|battery) ;; *) refuse ilegivel:power "fonte de energia do $HNAME ilegível ('${power:-}')"; return 98 ;; esac    # gate:ilegivel-power
  if [ "$power" = battery ]; then
    isnum "$batt" || { refuse ilegivel:batt "carga da bateria do $HNAME ilegível"; return 98; }    # gate:ilegivel-batt
    [ "$batt" -gt "$MIN_BATT" ] || { refuse bateria "$HNAME na bateria ($batt% <= $MIN_BATT%)"; return 98; }
  fi
  # só o nó Linux: disco cheio faz o rsync do worktree falhar no meio. ilegível ≠ pouco: recusa com motivo próprio
  if [ "$HOSTKIND" = linux ]; then
    disk=$(pf_get disk_mb)
    isnum "$disk" || { refuse ilegivel:disk "disco livre do $HNAME ilegível"; return 98; }    # gate:ilegivel-disco
    [ "$disk" -ge "$NODE_MIN_DISK_MB" ] || { refuse disco "$HNAME sem disco livre ($disk MB < $NODE_MIN_DISK_MB)"; return 98; }    # gate:disco
  fi
  return 0
}

# Teto de slots para o modo de agora.
#   LIVRE   = o MENOR entre (núcleos do MBP, ou MBP_MAX_SLOTS; 3 se os núcleos não foram legíveis) e o que a RAM de AGORA sustenta:
#             1 + (RAM disponível - mínimo) / SLOT_MEM_MB. Medido ocioso em 12/10: ~4,3 GB disponíveis num MBP de 16 GB, então "um slot
#             por núcleo" sozinho deixaria 12 execuções passarem juntas pela checagem de RAM (cada uma lê o mesmo número antes de
#             alguma ocupar memória) e levaria o notebook ao swap justo quando o Athos voltasse. A RAM disponível já desconta as
#             execuções em curso, então o teto encolhe sozinho conforme a carga cresce. O "mínimo" aqui é o MIN_AVAIL_MB de sempre, não o
#             MIN_AVAIL_MB_LIVRE do preflight (ga-o01cub8): com RAM entre os dois pisos o preflight admite o MBP e o teto é 1.
#   EM USO  = USE_SLOTS (1).
slot_cap() {
  local cpu mem avail
  if [ "$HOSTKIND" = linux ]; then
    # máquina dedicada: o teto é HETZNER_MAX_SLOTS (6), ainda limitado pela RAM de agora, como no modo LIVRE do MBP. Cada bateria grande usa vários núcleos
    # (xdist divide os núcleos pelas baterias em curso), então "um slot por núcleo" colocaria 16 pytest -n 2 disputando o mesmo disco.
    cpu=$NODE_MAX_SLOTS; avail=$(pf_get avail_mb)
    if isnum "$avail"; then
      mem=$(( 1 + (avail - MIN_AVAIL_MB) / SLOT_MEM_MB )); [ "$mem" -ge 1 ] || mem=1
      [ "$mem" -ge "$cpu" ] || cpu=$mem
    fi
    echo "$cpu"; return
  fi
  if [ "$PRES" = livre ]; then
    if [ -n "$MAX_SLOTS" ]; then cpu=$MAX_SLOTS
    elif isnum "$NCPU" && [ "$NCPU" -ge 1 ]; then cpu=$NCPU
    else cpu=$FALLBACK_SLOTS; fi
    avail=$(pf_get avail_mb)
    if isnum "$avail"; then
      mem=$(( 1 + (avail - MIN_AVAIL_MB) / SLOT_MEM_MB )); [ "$mem" -ge 1 ] || mem=1
      [ "$mem" -ge "$cpu" ] || cpu=$mem
    fi
    echo "$cpu"
  else echo "$USE_SLOTS"; fi
}

# ---- execução supervisionada no MBP -----------------------------------------------------------------------------------
# O trabalho roda em segundo plano dentro de uma função `job`; ao lado roda um vigia que reavalia a presença a cada WATCH_S. Se o
# Athos voltou (ou pausou), a ÁRVORE de processos do trabalho cai para prioridade de fundo (renice 19 + taskpolicy -b) — e nunca
# volta a subir. O aviso vai por arquivo (o vigia roda sem stdout): um filho do vigia segurando o canal do ssh atrasaria o fim da
# execução. stdin do trabalho e do vigia é /dev/null: o script chega pelo stdin do `bash -s`, e um filho que o lesse comeria linhas dele.
remote_supervisor() {
  cat <<'EOF'
MBP_BG=""; MBP_NICE=10
mbp_tree() { ps -A -o pid=,ppid= 2>/dev/null | awk -v r="$1" '{ pp[$1] = $2 } END { out[r] = 1; ch = 1; while (ch) { ch = 0; for (p in pp) if (!(p in out) && (pp[p] in out)) { out[p] = 1; ch = 1 } } for (p in out) print p }'; }
mbp_kill_tree() { local t; t=$(mbp_tree "$1"); [ -z "$t" ] || kill $t 2>/dev/null; return 0; }
# O relógio do teto (ga-vg16lk): dorme até MBP_DEADLINE_S e, se o trabalho ainda vive, deixa o aviso em arquivo (como o vigia, roda sem stdout), manda TERM à árvore e, passados MBP_KILL_S,
# KILL aos que ignoraram o TERM. A lista é tirada ANTES do TERM: quem perde o pai quando ele morre vai para o pid 1 e sumiria de uma segunda caminhada. Os padrões abaixo impedem `sleep ""`,
# que falha na hora e derrubaria o trabalho no primeiro segundo.
mbp_deadline() {
  local job=$1 t
  sleep "${MBP_DEADLINE_S:-3660}"
  kill -0 "$job" 2>/dev/null || return 0
  echo "${MBP_DEADLINE_S:-3660}" > "$MBP_TIMEDOUT" 2>/dev/null
  t=$(mbp_tree "$job"); kill $t 2>/dev/null
  sleep "${MBP_KILL_S:-10}"
  kill -KILL $t $(mbp_tree "$job") 2>/dev/null   # teto:kill
  return 0
}
mbp_demote() {
  local p
  for p in $(mbp_tree "$1"); do
    renice -n 19 -p "$p" >/dev/null 2>&1
    command -v taskpolicy >/dev/null 2>&1 && taskpolicy -b -p "$p" >/dev/null 2>&1
  done
  return 0
}
mbp_calm() { [ "$PR_MODE" = livre ] && [ "$PR_PAUSED" = 0 ]; }
mbp_watch() {
  local job=$1 why
  while kill -0 "$job" 2>/dev/null; do
    sleep "${PRESENCE_WATCH_S:-5}"
    kill -0 "$job" 2>/dev/null || break
    presence_eval
    if ! mbp_calm; then
      # só é "rebaixada no meio" a execução que LARGOU calma; quem largou em uso já nasceu em fundo (o rebaixamento só garante os filhos novos).
      # O aviso é gravado ANTES de rebaixar: se o trabalho terminar logo depois de rebaixado, o aviso já existe quando o pai o procura.
      if [ "$MBP_STARTED_CALM" = 1 ]; then
        why="o Athos voltou ao MBP ($PR_WHY)"; [ "$PR_PAUSED" = 1 ] && why="o Athos pausou o Gas City"
        echo "$why" > "$MBP_DEMOTED" 2>/dev/null
      fi
      mbp_demote "$job"
    fi
  done
}
mbp_supervise() {
  MBP_DEMOTED="${TMPDIR:-/tmp}/gascity-demoted.$$"; rm -f "$MBP_DEMOTED"
  MBP_TIMEDOUT="${TMPDIR:-/tmp}/gascity-timeout.$$"; rm -f "$MBP_TIMEDOUT"
  presence_eval
  MBP_STARTED_CALM=1
  if ! mbp_calm; then MBP_STARTED_CALM=0; MBP_NICE=19; command -v taskpolicy >/dev/null 2>&1 && MBP_BG="taskpolicy -b"; fi
  "$@" </dev/null &
  MBP_JOB=$!
  mbp_watch "$MBP_JOB" >/dev/null 2>&1 </dev/null &
  MBP_WATCHER=$!
  mbp_deadline "$MBP_JOB" >/dev/null 2>&1 </dev/null & MBP_DEADLINE_W=$!   # teto:relogio
  trap 'mbp_kill_tree "$MBP_JOB"; mbp_kill_tree "$MBP_WATCHER"; mbp_kill_tree "$MBP_DEADLINE_W"; rm -f "$MBP_DEMOTED" "$MBP_TIMEDOUT"; exit 143' HUP TERM INT
  wait "$MBP_JOB"; MBP_RC=$?
  mbp_kill_tree "$MBP_WATCHER"
  if [ -e "$MBP_TIMEDOUT" ]; then
    # o relógio disparou: ele ainda pode estar na espera do KILL (um descendente que ignorou o TERM sobrevive à morte do trabalho); deixa-o terminar, não o recolhe
    wait "$MBP_DEADLINE_W" 2>/dev/null
    echo "[mbp-run:timeout] o trabalho passou do teto de ${MBP_DEADLINE_S:-3660}s no lado remoto (RUN_TIMEOUT + folga) — a árvore dele foi encerrada (TERM; KILL após ${MBP_KILL_S:-10}s para quem ignorou)"
    MBP_RC=124
  else
    mbp_kill_tree "$MBP_DEADLINE_W"   # teto:limpa
  fi
  if [ -s "$MBP_DEMOTED" ]; then echo "[mbp-run:demoted] $(cat "$MBP_DEMOTED"): os processos desta execução foram para prioridade de fundo"; fi
  rm -f "$MBP_DEMOTED" "$MBP_TIMEDOUT"
  exit "$MBP_RC"
}
EOF
}

# $1 = marcador (RUN|EXEC), $2 = texto que define `job` e chama `mbp_supervise job`. Deixa o rc do ssh em RC e a saída em $TMPOUT.
run_remote() {
  local script
  script=$(remote_header "$1"; printf 'MBP_DEADLINE_S=%s\nMBP_KILL_S=%s\n' "$REMOTE_DEADLINE_S" "$REMOTE_KILL_S"; remote_supervisor; printf '%s\n' "$2")
  timeout "$RUN_TIMEOUT" "$SSH_BIN" $SSH_OPTS "$MBP_HOST" bash -s 2>&1 <<<"$script" | tee "$TMPOUT"
  RC=${PIPESTATUS[0]}
  DEMOTED=0; grep -q '^\[mbp-run:demoted\]' "$TMPOUT" 2>/dev/null && DEMOTED=1
  return 0
}

# ---- slots ------------------------------------------------------------------------------------------------------
# Teto por modo (slot_cap). O teto vale para o TOTAL de slots ocupados, não só para os números 1..teto: depois de uma rodada de quando
# o Athos estava fora (slots 1..9 ocupados), a chegada de uma execução com ele de volta (teto 1) não pode pegar um número baixo livre
# e somar-se a elas. Por isso, depois do mkdir (atômico) conta-se o total; se passou do teto, devolve-se o slot e responde-se FULL.
SLOT=""
SLOT_INFO=""
# o que aparece no status ("repo mode what presence"): só nomes de arquivo de teste / o nome do comando, saneado e curto; nunca
# argumentos de --exec nem variáveis de ambiente (--env), que podem carregar valor sensível
slot_info_for() { # repo mode args...
  local r="$1" m="$2" a w=""; shift 2
  if [ "$m" = pytest ]; then
    for a in "$@"; do case "$a" in -*) ;; *) w="$w,${a##*/}" ;; esac; done; w=${w#,}
  else w=${1##*/}; fi
  w=$(printf '%s' "$w" | tr -c 'A-Za-z0-9_.,:+=-' '_' | cut -c1-80)
  printf 'repo=%s mode=%s what=%s presence=%s' "$r" "$m" "${w:--}" "${PRES:--}"
}
acquire_once() {
  local cap; cap=$(slot_cap)
  rssh <<EOF 2>/dev/null
# MBP:SLOT_ACQUIRE
S="\$HOME/gt-remote/slots"; mkdir -p "\$S"
n=1
while [ \$n -le $cap ]; do
  if mkdir "\$S/\$n" 2>/dev/null; then
    printf '%s\n' '$OWNER' > "\$S/\$n/owner"; printf '%s\n' '$SLOT_INFO' > "\$S/\$n/info"
    occ=\$(ls -1 "\$S" | grep -c '^[0-9][0-9]*\$')
    if [ "\$occ" -le $cap ]; then echo "SLOT=\$n"; echo "OCC=\$occ"; exit 0; fi
    rm -f "\$S/\$n/owner" "\$S/\$n/info"; rmdir "\$S/\$n" 2>/dev/null
    break
  fi
  n=\$((n+1))
done
for d in "\$S"/*/; do
  [ -d "\$d" ] || continue
  m=\${d%/}; m=\${m##*/}
  echo "BUSY \$m \$(cat "\$d/owner" 2>/dev/null | tr -d ' ') \$(stat -c %Y "\$d" 2>/dev/null || stat -f %m "\$d" 2>/dev/null)"
done
echo FULL; exit 3
EOF
}
force_release() { # n
  rssh <<EOF >/dev/null 2>&1
# MBP:SLOT_REAP
S="\$HOME/gt-remote/slots/$1"
rm -f "\$S/owner" "\$S/info"; rmdir "\$S" 2>/dev/null; true
EOF
}
acquire() {
  local out rc now line n owner mt h p e
  for attempt in 1 2; do
    out=$(acquire_once); rc=$?
    SLOT=$(echo "$out" | sed -n 's/^SLOT=//p' | head -1)
    OCC=$(echo "$out" | sed -n 's/^OCC=//p' | head -1)   # quantos slots ocupados com o meu (divide os núcleos do nó entre as baterias); ausente = 1
    [ -n "$SLOT" ] && return 0
    [ $rc -eq 255 ] && { say "ssh caiu ao pegar slot"; return 98; }
    [ $attempt -eq 2 ] && break
    now=$(date +%s); reaped=0
    while IFS= read -r line; do
      case "$line" in BUSY*) ;; *) continue ;; esac
      set -- $line; n=$2; owner=${3:-}; mt=${4:-0}
      h=${owner%%:*}; p=${owner#*:}; p=${p%%:*}; e=${owner##*:}
      stale=0
      if [ -z "$owner" ]; then [ $((now - ${mt:-0})) -gt 60 ] && stale=1
      else
        [ "$h" = "$ME" ] && [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null && stale=1
        case "$e" in ''|*[!0-9]*) ;; *) [ $((now - e)) -gt "$SLOT_MAX_AGE" ] && stale=1 ;; esac
      fi
      if [ $stale -eq 1 ]; then say "slot $n morto (dono=$owner) — liberando"; force_release "$n"; reaped=1; fi
    done <<<"$out"
    [ $reaped -eq 1 ] || break
  done
  say "slots do $HNAME ocupados (teto $(slot_cap), modo ${PRES:-?}) — rode local"; return 96
}
release() {
  [ -n "$SLOT" ] || return 0
  rssh <<EOF >/dev/null 2>&1
# MBP:SLOT_RELEASE
S="\$HOME/gt-remote/slots/$SLOT"
if grep -q '$OWNER' "\$S/owner" 2>/dev/null; then rm -f "\$S/owner" "\$S/info"; rmdir "\$S" 2>/dev/null; fi
true
EOF
  SLOT=""
}
cleanup() { type shadow_abort >/dev/null 2>&1 && shadow_abort; release; [ -n "${TMPOUT:-}" ] && rm -f "$TMPOUT"; [ -n "${SENT:-}" ] && { rm -f "$SENT" "$SENT.held" "$SENT.out" "$SENT.hp" "$SENT.v"; rmdir "$SENT.dst" 2>/dev/null; }; return 0; }
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# ---- nó Linux: guardas de segurança, lista mac-only, sombra, xdist ----------------------------------------------------------
# filter_sane: o filtro do rsync é a fronteira de dados do servidor alugado, então ele é CONFERIDO, não só lido. Confere a FORMA, não a suficiência (essa é o teste com rsync
# de verdade, no selftest e no prod test): (1) abre e não é vazio, (2) `+ /tests/***` existe, (3) as 12 regras-âncora de cada classe (.env, .netrc, client_secret, dotfile de
# token, token/secret com extensão de dado, .pickle, *.duckdb/.db/.csv/.parquet/.gz) vêm ANTES dela — o rsync usa a primeira regra que casa, e quem inclui tests/ primeiro deixa passar
# um *.duckdb plantado lá dentro —, (4) nenhum `+` antes dela e nenhum `+` que inclua tudo (`+ *`, `+ **`, `+ /*`, `+ /**`, `+ **/**`...) em lugar nenhum, só regras `- x`/`+ x` (um `!`, que
# zera a lista, ou um `.`/`:`, que traz outro arquivo, não passam), (5) a ÚLTIMA regra é `- *` (sem ela, nome desconhecido sai), (6) nenhum `+` cujo NOME (o último pedaço do caminho)
# seja curinga e não tenha ponto (`+ /scripts/*`, `+ /scripts/**`, `+ /scripts/rec*`): isso abre a pasta para todo nome sem extensão (ga-q9vyyn). Extensão (`+ *.py`, `+ /lib/**.json`), pasta (`+ */`) e
# caminho exato (`+ /scripts/recall`) passam. rc 0 = vale · 1 = não.
filter_sane() {
  [ -f "$NODE_FILTER" ] && [ -r "$NODE_FILTER" ] && [ -s "$NODE_FILTER" ] || return 1
  awk '
    BEGIN { split(".env|.netrc|client_secret*.json|.*[Tt][Oo][Kk][Ee][Nn]*|*[Tt][Oo][Kk][Ee][Nn]*.[jyti]*|*[Ss][Ee][Cc][Rr][Ee][Tt]*.[jyti]*|*.pickle|*.duckdb*|*.db|*.csv|*.parquet|*.gz", c, "|")
            for (i in c) { want["- " c[i]] = 1; nwant++ } }
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    { line = $0; sub(/[[:space:]]+$/, "", line); last = line }
    line !~ /^[-+] / { bad = 1 }
    line ~ /^\+ [*\/]+$/ && line != "+ */" { bad = 1 }
    line == "+ /tests/***" { if (!tests) tests = NR; next }
    line ~ /^\+ / { nm = line; sub(/^\+ /, "", nm); sub(/.*\//, "", nm); if ((index(nm, "*") || index(nm, "?") || index(nm, "[")) && !index(nm, ".")) bad = 1 }
    !tests && line ~ /^\+/ { bad = 1 }
    !tests && (line in want) { seen[line] = 1 }
    END { n = 0; for (k in seen) n++; exit !(tests && !bad && n == nwant && last == "- *") }' "$NODE_FILTER"
}
# mac_only_match <args do pytest>: imprime o 1º alvo da lista mac-only. rc 0 = há alvo mac-only · 1 = nenhum · 2 = a lista não deu para ler (o chamador NÃO usa o nó: sem a
# lista não se sabe o que tem de ficar no Mac). A lista estática precisa existir; a aprendida pela sombra pode ainda não existir, mas se existe tem de abrir.
mac_only_match() {
  local lf a f g
  [ -f "$NODE_MAC_ONLY" ] && [ -r "$NODE_MAC_ONLY" ] || return 2
  if [ -e "$NODE_LEARNED" ]; then [ -f "$NODE_LEARNED" ] && [ -r "$NODE_LEARNED" ] || return 2; fi
  for a in "$@"; do
    case "$a" in -*) continue ;; esac
    f="${a%%::*}"; f="${f#"$dir"/}"
    for lf in "$NODE_MAC_ONLY" "$NODE_LEARNED"; do
      [ -f "$lf" ] || continue
      while IFS= read -r g || [ -n "$g" ]; do
        g=${g#"${g%%[![:space:]]*}"}; g=${g%"${g##*[![:space:]]}"}
        case "$g" in ''|'#'*) continue ;; esac
        # shellcheck disable=SC2254
        case "$f" in $g) printf '%s\n' "$f"; return 0 ;; esac
      done < "$lf"
    done
  done
  return 1
}
# mirror_gap <saída do nó> <espelho relativo ao home do nó, ex. gt-remote/mirror/hq-1> <worktree>: o selftest pediu ao espelho um arquivo que o espelho não tem. Procura "No such file or directory" com caminho
# DENTRO do espelho e imprime, um por linha, os que EXISTEM no worktree: o worktree tem e o espelho não, então o filtro (ou o node_guard) não o levou — AMBIENTE, e o rc da bateria não diz nada do código
# (gc-session-ssh: 143 de 182 casos com rc 127 no nó, verde no mini; ga-q9vyyn). Caminho que também falta no worktree é o teste exercitando o erro, ou um defeito de verdade: fica como veredito.
# rc 0 = há arquivo faltando (impresso) · 1 = nenhum · 2 = a saída não abriu, ou a extração dos caminhos falhou (não dá para saber: quem chama NÃO reclassifica o rc, só avisa).
mirror_gap() {
  local out="$1" mir="$2" wt="$3" lines grc rels rel miss=""
  [ -f "$out" ] && [ -r "$out" ] || return 2
  lines=$(grep -F 'No such file or directory' "$out" 2>/dev/null); grc=$?
  case $grc in 0) ;; 1) return 1 ;; *) return 2 ;; esac   # 1 = a saída abriu e não tem a frase (vazio); outro = o grep não leu (ilegível)
  # vazio → nenhum caminho do espelho na saída (rels vazio, rc 1 abaixo); falhou → sed/sort deram erro (pipefail): "não sei" (rc 2), nunca o mesmo "nenhum" em silêncio
  rels=$(printf '%s\n' "$lines" | sed -n "s#.*$mir/\([^[:space:]'\":,()]*\).*#\1#p" | sort -u) || return 2
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "$rel" in *..*) continue ;; esac   # nunca segue ".." para fora do worktree
    if [ -e "$wt/$rel" ]; then miss="$miss$rel"$'\n'; fi   # -e segue symlink: symlink cujo alvo existe no worktree conta; symlink pendente (alvo ausente também aqui) não conta
  done <<<"$rels"
  [ -n "$miss" ] || return 1
  printf '%s' "$miss"
}
fmtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null; }   # mtime em segundos; ilegível → vazio
# janela da sombra: HETZNER_SHADOW_WINDOW_S depois da hora da bandeira. Hora ilegível = janela ABERTA (o lado que protege o veredito; custa só carga a mais)
shadow_window_open() {
  local t now; t=$(fmtime "$NODE_WINDOW_ANCHOR"); now=$(date +%s)
  isnum "$t" || return 0
  [ $(( now - t )) -lt "$NODE_SHADOW_WINDOW_S" ]
}
# node_wanted <args>: o nó entra na cadeia? Devolve 1 quando não e deixa o motivo em NODE_WHY (vira uma linha do log). A bandeira desligada NÃO é recusa: é o interruptor.
NODE_WHY=""
node_wanted() {
  NODE_WHY=""
  [ "$host_sel" != mbp ] || return 1
  [ -f "$NODE_FLAG" ] || return 1
  case "$repo" in wa|hq) ;; *) [ "$host_sel" = linux ] && say "o nó Linux só roda os repos wa e hq (este é '$repo') — rode local"; return 1 ;; esac
  filter_sane || { NODE_WHY="filtro-invalido"; say "o filtro do rsync do nó ($NODE_FILTER) não abre ou não está na forma conferida pelo filter_sane (regras de segredo/dado ANTES de + /tests/***, nada que inclua tudo, \`- *\` no fim) — o nó NÃO é usado"; return 1; }
  local mo mrc
  mo=$(mac_only_match "$@"); mrc=$?
  case $mrc in
    0) NODE_WHY="mac-only"; say "$mo está na lista mac-only — esta bateria não vai ao nó Linux"; return 1 ;;
    1) ;;
    *) NODE_WHY="mac-only-ilegivel"; say "a lista mac-only ($NODE_MAC_ONLY / $NODE_LEARNED) não abre — sem ela não se sabe o que tem de ficar no Mac; o nó NÃO é usado"; return 1 ;;
  esac
  return 0
}
# node_guard: o filtro olha NOME e pasta; isto olha o CONTEÚDO do que ele deixaria sair (hetzner-pii-scan.py, o mesmo que o prod test roda no servidor). Arquivo com LISTA de telefones/CPFs (>=20 / >=3)
# fica no mini: vira regra `- /caminho` em $HELD, que o rsync lê ANTES do filtro. FALHA FECHADA (rc 1 = o nó NÃO é usado; erro e "nada retido" não são a mesma coisa): a lista do rsync que não sai, a varredura que
# não termina, arquivo listado que a varredura não conseguiu LER (rc 3 do scanner: nome com quebra de linha, que a lista parte em dois, ou arquivo que sumiu/ficou ilegível entre a lista e a varredura; sem permissão desde o início já derruba a própria lista, rc 23), e regra que NÃO segura o arquivo — um caminho com barra invertida
# vira `- /a\\b` e o rsync não o casa —, o que é conferido de verdade: um 2º rsync -n com $HELD não pode listar nenhum caminho retido. LIMITE: a lista e a varredura são um retrato de poucos segundos antes
# da cópia (o rsync da cópia anda a árvore de novo); arquivo editado nessa janela não é revarrido. A fronteira que vale no instante da cópia é o filtro (nome/pasta); isto é a segunda camada.
SENT=""; HELD=""
node_guard() {
  local nheld
  mkdir -p "$CITY/.gc/run" 2>/dev/null; SENT=$(mktemp "$CITY/.gc/run/mbp-sent.XXXXXX") || return 1; HELD="$SENT.held"
  mkdir "$SENT.dst" || return 1
  "$RSYNC_BIN" -a -n --out-format='%n' --filter=". $NODE_FILTER" "$dir"/ "$SENT.dst"/ 2>/dev/null | grep -v '/$' > "$SENT"
  [ "${PIPESTATUS[0]}" -eq 0 ] && [ -s "$SENT" ] || return 1
  python3 -I "$HERE/hetzner-pii-scan.py" "$dir" --rules "$HELD" < "$SENT" > "$SENT.out" 2>/dev/null && [ -f "$HELD" ] || return 1
  nheld=$(wc -l < "$SENT.out" | tr -d ' ')
  if [ "$nheld" -gt 0 ]; then
    # vazio (nenhum caminho retido) → nada a conferir, pula; falhou (rsync -n sem resposta, lista ilegível) ou algum caminho retido AINDA listado → rc 1, o nó NÃO é usado (grep: 1 = nenhum casou = ok; 0 = vazou; 2 = erro)
    cut -f3- "$SENT.out" > "$SENT.hp" || return 1
    "$RSYNC_BIN" -a -n --out-format='%n' --filter=". $HELD" --filter=". $NODE_FILTER" "$dir"/ "$SENT.dst"/ 2>/dev/null | grep -v '/$' > "$SENT.v"
    [ "${PIPESTATUS[0]}" -eq 0 ] || return 1
    grep -qxF -f "$SENT.hp" "$SENT.v"; [ $? -eq 1 ] || return 1
  fi
  [ "$nheld" -eq 0 ] || say "NOTE: $nheld arquivo(s) com lista de telefones/CPFs ficam no mini e NÃO vão ao $HNAME ($(cut -f3 "$SENT.out" | head -n 4 | tr '\n' ' ')…): teste que os lê ou importa falha aqui — rode esse teste local."
  return 0
}
# node_xdist_n <args>: quantos workers do pytest-xdist usar (imprime N) ou nada. O ganho do nó é o paralelismo (um teste só empata com o mini). Só em bateria grande
# (contagem de `def test_` nos alvos; ilegível = 0 = não injeta), com xdist instalado no nó, e nunca por cima de uma escolha do chamador.
node_xdist_n() {
  [ "$KIND" = pytest ] || return 0   # selftest bash: não há o que paralelizar com xdist
  [ "$HOSTKIND" = linux ] && [ "$NODE_XDIST_OFF" != 1 ] && [ "$(pf_get xdist)" = 1 ] || return 0
  local a f c n=0 nc occ w
  for a in "$@"; do
    case "$a" in
      -n|-n?*|--numprocesses|--numprocesses=*|--dist|--dist=*|-d|--pdb|--trace|--co|--collect-only|--setup-show|--sw|--stepwise|--lf|--last-failed|--ff|--nf|--looponfail|--forked|-pno:xdist|no:xdist) return 0 ;;
    esac
  done
  for a in "$@"; do
    case "$a" in -*) continue ;; *::*) n=$((n + 1)); continue ;; esac
    f="${a#"$dir"/}"
    if [ -f "$dir/$f" ]; then c=$(grep -c -E '^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test_' "$dir/$f" 2>/dev/null); isnum "$c" && n=$((n + c))
    elif [ -d "$dir/$f" ]; then c=$(grep -r -c -E --include='test_*.py' '^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test_' "$dir/$f" 2>/dev/null | awk -F: '{ s += $NF } END { print s + 0 }'); isnum "$c" && n=$((n + c)); fi
  done
  [ "$n" -ge "$NODE_XDIST_MIN" ] || return 0
  nc=$(pf_get ncpu); isnum "$nc" && [ "$nc" -ge 2 ] || return 0
  occ=$(num_or "${OCC:-1}" 1); [ "$occ" -ge 1 ] || occ=1
  w=$(( nc / occ )); [ "$w" -ge 2 ] || w=2; [ "$w" -le "$nc" ] || w=$nc
  echo "$w"
}
# arquivos reprovados (FAILED/ERROR do resumo -rfEs) de uma saída de pytest, ordenados, sem repetição
failed_files() { sed -n -E 's/^(FAILED|ERROR) ([^: ]+).*/\2/p' "$1" 2>/dev/null | sort -u; }

SHADOW_PID=""; SHADOW_OUT=""
shadow_start() { # "$@" = args ORIGINAIS do pytest. Decide e dispara o lado de MBP em paralelo; SHADOW_PID fica vazio quando não há sombra.
  SHADOW_PID=""; SHADOW_OUT=""
  [ "$HOSTKIND" = linux ] && [ "$host_sel" = auto ] && [ "$SHADOW_RUN" != 1 ] || return 0
  [ "$NODE_SHADOW_PCT" -gt 0 ] || return 0
  shadow_window_open || return 0
  [ $(( RANDOM % 100 )) -lt "$NODE_SHADOW_PCT" ] || return 0
  mkdir -p "$CITY/.gc/run" 2>/dev/null
  SHADOW_OUT=$(mktemp "$CITY/.gc/run/mbp-shadow.XXXXXX" 2>/dev/null) || { SHADOW_OUT=""; say "AVISO: sombra não iniciada (sem arquivo temporário)"; return 0; }
  if [ "$KIND" = selftest ]; then ( cd "$dir" && exec nice -n 10 bash "$@" >"$SHADOW_OUT" 2>&1 </dev/null ) &   # hq: o outro lado é o próprio mini (o hq não tem MBP)
  else ( exec env MBP_RUN_SHADOW=1 "$HERE/$(basename "$0")" --host mbp --repo "$repo" --dir "$dir" -- "$@" >"$SHADOW_OUT" 2>&1 </dev/null ) & fi
  SHADOW_PID=$!
}
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }
# Derruba a sombra DE VERDADE. O trap `exit 130` dela só roda quando o comando em primeiro plano (o ssh ao MBP) termina: um `kill` só no PID deixa o `wait` segurando quem chamou até o MBP acabar,
# e o teto de espera (e o aborto com o nó caído) não limitariam nada. Ordem: TERM no processo da sombra (o trap fica pendente), depois nos filhos (o comando em primeiro plano acaba, o trap roda e
# ela libera o slot do MBP), espera limitada, e KILL se ainda estiver viva (sem pgrep a lista de filhos vem vazia: o KILL ainda solta quem chamou em até 10 s).
shadow_kill() { # PID
  local pid="$1" kids k w=0
  kids=$(descendants "$pid")
  kill "$pid" 2>/dev/null
  for k in $kids; do kill "$k" 2>/dev/null; done
  while kill -0 "$pid" 2>/dev/null && [ "$w" -lt 10 ]; do sleep 1; w=$((w + 1)); done
  kill -KILL "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 0
}
shadow_abort() { # o nó caiu no meio: o lado de MBP da sombra não tem mais com quem comparar
  if [ -n "$SHADOW_PID" ]; then shadow_kill "$SHADOW_PID"; SHADOW_PID=""; fi
  [ -z "$SHADOW_OUT" ] || rm -f "$SHADOW_OUT"; SHADOW_OUT=""
  return 0
}
shadow_log() { # veredito rc_nó rc_mbp arquivos aprendidos
  mkdir -p "$(dirname "$NODE_SHADOW_LOG")" 2>/dev/null
  printf '{"ts":"%s","repo":"%s","verdict":"%s","a_host":"hetzner","a_rc":%s,"b_host":"%s","b_rc":%s,"files":"%s","learned":%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$repo" "$1" "$2" "$SHADOW_BHOST" "${3:-null}" "$(printf '%s' "$4" | tr -d '"\\' | tr '\n' ',' | cut -c1-300)" "${5:-0}" >> "$NODE_SHADOW_LOG" 2>/dev/null \
    || say "AVISO: veredito da sombra NÃO gravado em $NODE_SHADOW_LOG"
}
# shadow_no_verdict <rc>: 0 quando o rc NÃO é veredito de teste e sim do ambiente: 96..99 (o wrapper não rodou), 124 (estourou o tempo), 126/127 (o shell não executou/achou o comando) e >=128 (morto por sinal).
# Comparar um desses com o rc do outro lado ensinaria "mac-only" a partir de problema de infraestrutura, e a lista aprendida NUNCA expira: um timeout passageiro prenderia a bateria inteira no Mac.
# vazio/ilegível (não numérico) → também "sem veredito"; o estado inerte é não aprender nada
shadow_no_verdict() {
  case "$1" in ''|*[!0-9]*|96|97|98|99|124|126|127) return 0 ;; esac
  [ "$1" -ge 128 ]
}
shadow_finish() { # rc_do_nó arquivo_da_saída_do_nó "$@" (args originais). Espera o MBP (até NODE_SHADOW_WAIT_S), compara e aprende.
  [ -n "$SHADOW_PID" ] || return 0
  local arc="$1" aout="$2" brc waited=0 bf af diffs="" t f learned=0 msg; shift 2
  # o nó acabou por ambiente (tempo, sinal, wrapper): não há veredito de teste para comparar. Derruba a sombra sem esperar o MBP e não aprende nada.
  if shadow_no_verdict "$arc"; then
    shadow_kill "$SHADOW_PID"
    shadow_log skipped "${arc:-null}" null "" 0; say "sombra: o nó terminou com rc=${arc:-vazio} (tempo, sinal ou wrapper; não é veredito de teste) — sem veredito, nada aprendido"
    rm -f "$SHADOW_OUT"; SHADOW_OUT=""; SHADOW_PID=""; return 0
  fi
  while kill -0 "$SHADOW_PID" 2>/dev/null && [ "$waited" -lt "$NODE_SHADOW_WAIT_S" ]; do sleep 1; waited=$((waited + 1)); done
  if kill -0 "$SHADOW_PID" 2>/dev/null; then
    shadow_kill "$SHADOW_PID"
    shadow_log timeout "$arc" null "" 0; say "sombra: o MBP não terminou em ${NODE_SHADOW_WAIT_S}s depois do nó — sem veredito"
  else
    wait "$SHADOW_PID" 2>/dev/null; brc=$?
    if shadow_no_verdict "$brc"; then
      shadow_log skipped "$arc" "$brc" "" 0; say "sombra: o MBP não deu veredito de teste (rc=$brc: não rodou, tempo ou sinal) — sem veredito, nada aprendido"
    elif [ ! -r "$aout" ] || [ ! -r "$SHADOW_OUT" ]; then
      # failed_files devolve VAZIO tanto para "nenhum arquivo reprovou" quanto para "não consegui ler a saída" (arquivo apagado, disco que falhou): comparar um vazio desses com a lista do outro lado
      # ensinaria mac-only (para sempre) a partir de um problema local. Saída que não abre = sem veredito, nada aprendido.
      shadow_log skipped "$arc" "$brc" "" 0; say "sombra: a saída de um dos lados não pôde ser lida — sem veredito, nada aprendido"
    else
      af=$(failed_files "$aout"); bf=$(failed_files "$SHADOW_OUT")
      if [ "$arc" = "$brc" ] && [ "$af" = "$bf" ]; then shadow_log same "$arc" "$brc" "" 0
      else
        # arquivos que reprovam só de um lado; rc diferente sem nenhum arquivo legível → TODOS os alvos (mais arquivos no Mac, nunca menos)
        diffs=$(printf '%s\n%s\n' "$af" "$bf" | grep -v '^$' | sort | uniq -u)
        if [ -z "$diffs" ]; then
          for t in "$@"; do
            case "$t" in -*) continue ;; esac
            f="${t%%::*}"; f="${f#"$dir"/}"
            case "$f" in *.py|*.selftest.sh) diffs="$diffs${diffs:+,}$f" ;; esac
          done
          diffs=$(printf '%s' "$diffs" | tr ',' '\n')
        fi
        if [ -n "$diffs" ]; then
          if { printf '# %s sombra: rc nó=%s mbp=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$arc" "$brc"; printf '%s\n' "$diffs"; } >> "$NODE_LEARNED" 2>/dev/null; then
            learned=$(printf '%s\n' "$diffs" | grep -c .)
          else say "AVISO: não consegui gravar $NODE_LEARNED — o arquivo divergente NÃO foi marcado como mac-only"; fi
        fi
        shadow_log diverge "$arc" "$brc" "$diffs" "$learned"
        # a mensagem diz "marcado" SÓ do que foi gravado ($learned vem da gravação, não de $diffs): alvo que não é .py (um diretório) ou gravação que falhou não pode sair como "marcado"
        if [ "$learned" -gt 0 ]; then msg="marcado como mac-only: $(printf '%s' "$diffs" | tr '\n' ' ')"
        elif [ -n "$diffs" ]; then msg="NADA foi marcado como mac-only (a lista aprendida não aceitou a gravação)"
        else msg="nada marcado como mac-only (nenhum alvo .py para aprender)"; fi
        say "sombra: DIVERGÊNCIA (nó rc=$arc, MBP rc=$brc) — $msg"
      fi
    fi
  fi
  rm -f "$SHADOW_OUT"; SHADOW_OUT=""; SHADOW_PID=""
}

# ---- sementes do nó Linux: base filtrada + dependências (freeze do venv do mini, sem os pacotes do macOS) ----------------------------
# node_audit: depois de semear, procura NO DESTINO (independentemente do filtro) o que não podia ter chegado: NOME de segredo/dado (a mesma lista do prod test da fatia 1, com token), arquivo > 4 MB (o scanner
# não o lê), JWT em .json/.txt fora de tests/ (um só já é segredo) e CONTEÚDO (hetzner-pii-scan.py, o mesmo do node_guard, rodando no servidor: lista de telefones/CPFs). Achou = alarme (rc 98) e a semeadura não vale.
# Cada leitura tem TRÊS estados e só "li tudo e não achou" é limpo: o scanner que não abre aqui, o python que falta no nó, o find que reclama, o ssh que cai = "não consegui auditar" (rc 98), nunca "nada achado".
# Se a auditoria caiu DEPOIS de já ter achado algo, vale o que achou: é ALARME (com o aviso de que não terminou), não "não consegui auditar". Vale para os quatro achados: NOME/GRANDE/JWT saem na hora; o CONTEUDO (o scanner só devolve ao fim)
# é impresso pelo script remoto ANTES dos AUDIT_ERR, só com contagem >= 0 (linha -1/-1 = arquivo não lido = "não sei", nunca achado).
# Medido em 16/10 na árvore real do WA (o que o filtro mandaria): zero arquivo > 4 MB, zero JWT; a regra "qualquer telefone num .json" (a conferência manual do Mayor) acharia 2 arquivos rastreados com 1 número cada
# (um changelog e um template), então o critério de conteúdo é o do scanner (lista), não "qualquer número".
# hash_valid: o shasum que falhou deixa o hash VAZIO, e um .freeze-hash/.sp-hash que o ssh não leu também vem vazio — "" = "" não pode virar "já batem". Só sha1 hex de 40 caracteres é hash;
# qualquer outra coisa é "não consegui calcular" (quem chama devolve 97), nunca "bate" e nunca algo para gravar no remoto.
hash_valid() { case "$1" in ""|*[!0-9a-f]*) return 1 ;; esac; [ "${#1}" -eq 40 ]; }
node_audit() { # $1 = dir remoto relativo ao home · $2 (opcional) = UMA palavra sem espaço que o script remoto vira prefixo do find: maxdepth=N | prune=a:b/c (relativos a $1); vazio = a semeadura, sem mudança
  local out b64 partial
  AUDIT_STATE=NAO-CONSEGUI   # o que o --audit-node lê: só ACHADO e LIMPO são afirmados abaixo; tudo o mais fica "não consegui"
  b64=$(base64 < "$HERE/hetzner-pii-scan.py" 2>/dev/null | tr -d '\n')
  [ -n "$b64" ] || { say "não consegui ler hetzner-pii-scan.py para auditar o CONTEÚDO no $HNAME — a semeadura não vale"; return 98; }
  out=$(rssh_s "$1" "$b64" ${2:+"$2"} 2>/dev/null <<'EOF'
# MBP:AUDIT
set -f
cd "$HOME/$1" 2>/dev/null || { echo AUDIT_ERR; exit 3; }
# SEM `case` aqui: este corpo está dentro de $( <<'EOF' ), e o `)` de um padrão de case sem par quebra o parser do bash 3.2 do macOS (o /bin/bash) — o arquivo INTEIRO deixa de carregar
P=(); w=${3:-}
if [ -n "$w" ]; then
  if [ "${w%%=*}" = maxdepth ] && [ "${#w}" -eq 10 ] && [ "${w#maxdepth=}" -ge 0 ] 2>/dev/null; then P=(-maxdepth "${w#maxdepth=}")
  elif [ "${w%%=*}" = prune ] && [ "${#w}" -gt 6 ]; then IFS=: read -r -a PD <<< "${w#prune=}"; for d in "${PD[@]}"; do P+=(-path "./$d" -prune -o); done
  else echo AUDIT_ERR; exit 3   # palavra que não conheço: não audita "parcialmente"
  fi
fi
E=$(mktemp) || { echo AUDIT_ERR; exit 3; }
trap 'rm -f "$E" "$E.p"' EXIT
find . "${P[@]}" \( -name '.env' -o -name '.env.*' -o -name '*.pem' -o -name '*.key' -o -name '*.p12' -o -name '*.pfx' -o -name 'id_rsa*' -o -name 'id_ed25519*' -o -name '*.kdbx' \
  -o -name 'credentials*.json' -o -name 'client_secret*.json' -o -name 'cookies*.json' -o -name '*.session' -o -name '*.duckdb*' -o -name '*.db' -o -name '*.db-*' \
  -o -name '*.sqlite*' -o -name '*.parquet' -o -name '*.wal' -o -name '*.gz' -o -name '*.pkl' -o -name '*.xlsx' -o -name '*.csv' -o -path './shared' -o -path './shared/*' \
  -o -path './data/*' -o -path './logs/*' \
  -o -iname '.*token*' -o -iname '*token' -o -iname '*token*.json' -o -iname '*token*.txt' -o -iname '*token*.yaml' -o -iname '*token*.yml' -o -iname '*token*.ini' \
  -o -name '.netrc' -o -name '.npmrc' -o -name '.pgpass' -o -iname 'secrets*.json' -o -iname 'secret*.y*ml' -o -iname 'service_account*.json' -o -name '*.keystore' -o -name '*.pickle' \) \
  -print 2>"$E" | sed 's#^\./##' | grep -v -E '^\.env\.example$' | head -20 | sed 's/^/AUDIT_BAD NOME /'
find . "${P[@]}" -type f -size +4096k -print 2>>"$E" | sed 's#^\./##' | head -20 | sed 's/^/AUDIT_BAD GRANDE /'
find . "${P[@]}" -type f \( -name '*.json' -o -name '*.txt' \) ! -path './tests/*' ! -name '*.example.json' -size -4097k \
  -exec grep -lE 'eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}' {} + 2>>"$E" | sed 's#^\./##' | head -20 | sed 's/^/AUDIT_BAD JWT /'
find . "${P[@]}" -type f -size -4097k -print 2>>"$E" | sed 's#^\./##' \
  | python3 -I -c 'import base64,sys; c=base64.b64decode(sys.argv[1]).decode(); sys.argv=["x"]+sys.argv[2:]; exec(c)' "$2" . > "$E.p" 2>>"$E"
rc=$?
# o que o scanner JÁ achou sai ANTES de qualquer AUDIT_ERR: um arquivo ilegível (o scanner devolve rc 3) ou qualquer stderr do find/grep não pode jogar fora a lista de telefones que ele achou (achado + "não terminei" é ALARME, não "não consegui auditar").
# Só linha com contagem >= 0 é achado; "-1<TAB>-1<TAB>caminho" é arquivo NÃO lido = não sei, e virar AUDIT_BAD seria o colapso oposto (o rc 3 abaixo já o trata como "não terminei").
# vazio → "$E.p" sem linha de contagem = nada achado ainda (o AUDIT_DONE abaixo só sai se tudo foi lido); falhou/ilegível → grep sem saída aqui, e o AUDIT_ERR logo abaixo diz que não terminou
grep -E '^[0-9]+[[:space:]]' "$E.p" 2>/dev/null | head -20 | sed 's/^/AUDIT_BAD CONTEUDO /'
[ "$rc" -eq 0 ] || { echo AUDIT_ERR; exit 3; }
[ -s "$E" ] && { echo AUDIT_ERR; exit 3; }
echo AUDIT_DONE
EOF
  ) || true
  # achar vale mais que não terminar: AUDIT_BAD já impresso é vazamento ACHADO mesmo que a auditoria tenha caído depois (AUDIT_ERR, ssh) — "achei E não consegui terminar" é ALARME (prio 5), não "não consegui auditar" (prio 4).
  # Só SEM AUDIT_BAD é que AUDIT_DONE decide: presente = li tudo e não achei (limpo), ausente = não consegui olhar (98).
  if printf '%s\n' "$out" | grep -q '^AUDIT_BAD '; then
    partial=""; case "$out" in *AUDIT_DONE*) ;; *) partial=" A auditoria também NÃO terminou: pode haver mais do que o abaixo." ;; esac
    # o ALARME não desliga o nó sozinho: a bandeira segue ligada e as baterias seguem clonando (cp -a) os espelhos desta base — por isso a mensagem manda desligar
    say "ALARME: dado ou segredo no destino ($HNAME:$1) — o filtro e o node_guard deixaram passar (NOME · GRANDE · JWT · CONTEUDO = telefones<TAB>CPFs<TAB>caminho, só contagens).$partial Desligue o nó AGORA: mbp-offload.sh node off (senão as baterias continuam clonando espelhos desta base):"
    printf '%s\n' "$out" | grep '^AUDIT_BAD ' | sed 's/^AUDIT_BAD /  /' >&2
    AUDIT_STATE=ACHADO
    return 98
  fi
  case "$out" in *AUDIT_DONE*) ;; *) say "não consegui auditar $1 no $HNAME — a semeadura não vale"; return 98 ;; esac
  AUDIT_STATE=LIMPO
  return 0
}
# seed_node: wa = base filtrada + venv; ps = SÓ o venv (ga-2hd02v.4.8). O ps-worker-remote trabalha num worktree do ESPELHO git do rig (hetzner-mirror.sh, varredura de conteúdo limpa), então o nó não precisa
# da árvore de runtime do PS: ela tem data/, logs/, shared/ e planilha de log, e nunca vai por rsync. O que falta ao worker é o python com pytest e as dependências do PS (o python3 do sistema do nó não tem pytest).
# O freeze só segue se TODA linha for pin simples nome==versão (o código confere; URL com credencial = 97). Por isso o ps não usa HETZNER_SEED_ROOT, filter_sane, node_guard nem auditoria de base: não há base. base_of/venv_of do nó seguem sem o ps de propósito
# (o caminho de execução do mbp-run usa os dois para decidir se o repo roda no nó, e o ps ainda não roda por ele: cai no MBP).
seed_node() {
  local root base rv lv fz pyver uvbin freeze total plain hash rhash dry="${HETZNER_SEED_DRYRUN:-0}"
  case "$seed_repo" in wa|ps) ;; *) say "o nó Linux só tem o wa e o ps (--seed wa|ps)"; return 97 ;; esac
  if [ "$seed_repo" = wa ]; then
    filter_sane || { say "o filtro do rsync do nó ($NODE_FILTER) não abre ou não tem a ordem de segurança — não semeio"; return 97; }
    preflight || return $?
    root=${HETZNER_SEED_ROOT:-$(local_root_of wa)}; base=$(base_of wa); rv=$(venv_of wa); lv=${HETZNER_SEED_VENV:-$(local_venv_of wa)}   # HETZNER_SEED_*: só o selftest troca
    [ -d "$root" ] || { say "árvore local $root ausente"; return 97; }
    # a semeadura leva à base o MESMO que o pytest leva ao espelho: o filtro olha NOME e pasta, o node_guard olha o CONTEÚDO (lista de telefones/CPFs fica no mini). Sem ele a base ganharia o que o
    # espelho nunca recebe, e `cp -a` a clonaria para cada espelho. Falha fechada: não varreu = não semeia (rc 98), nunca "nada retido".
    dir="$root"
    node_guard || { say "não consegui varrer o conteúdo do que iria ao $HNAME (lista do rsync ou hetzner-pii-scan.py falhou) — não semeio"; return 98; }
    say "semeando $HNAME:~/gt-remote/$base a partir de $root (filtro $NODE_FILTER, --delete-excluded)"
    "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote/$base gt-remote/mirror gt-remote/slots" || return 98
    "$RSYNC_BIN" -a --delete --delete-excluded --filter=". $HELD" --filter=". $NODE_FILTER" -e "$SSH_BIN $SSH_OPTS" "$root"/ "$MBP_HOST:gt-remote/$base/" || return 98
    node_audit "gt-remote/$base" || return 98
  else
    # ps: só o venv. preflight = o nó está de pé e com folga; sem ele não se escreve nada lá. gt-remote/ existe no nó desde a semeadura do wa, mas o mkdir -p garante a pasta que o freeze e o venv usam.
    preflight || return $?
    rv=venv-ps; lv=${HETZNER_SEED_VENV:-$(local_venv_of ps)}   # HETZNER_SEED_VENV: só o selftest troca
    "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote" || return 98
  fi
  fz="freeze-$seed_repo.txt"   # um arquivo por repo: o freeze do ps nunca sobrescreve o do wa (nem o venv-ps vira o venv-wa)
  # dependências: o freeze do venv do mini, sem o que só existe no macOS (pyobjc, py2app, appnope...) e sem instalação local (-e / @ file:). Linux aarch64 não tem essas rodas.
  # Cada leitura tem três estados: ferramenta ausente / freeze vazio → "não consegui ler" (rc 97, nunca "sem dependências").
  uvbin=$(command -v uv 2>/dev/null || { [ -x "$HOME/.local/bin/uv" ] && echo "$HOME/.local/bin/uv"; })
  [ -x "$lv/bin/python" ] || { say "python local do venv ausente: $lv/bin/python"; return 97; }
  pyver=$("$lv/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)
  if [ -n "$uvbin" ]; then freeze=$("$uvbin" pip freeze --python "$lv/bin/python" 2>/dev/null); else freeze=$("$lv/bin/python" -m pip freeze 2>/dev/null); fi
  freeze=$(printf '%s\n' "$freeze" | grep -v -E -i "${HETZNER_FREEZE_SKIP:-^(pyobjc|py2app|appnope|rumps|macholib|altgraph|modulegraph|-e |#)|@ file:|^[[:space:]]*$}" | LC_ALL=C sort)
  [ -n "$freeze" ] && [ -n "$pyver" ] || { say "não consegui ler as dependências do venv local ($lv)"; return 97; }
  # só pin simples (nome==versão) segue: linha com URL (pkg @ git+https://token@host/..., @ https://...) pode levar credencial ao freeze-<repo>.txt do nó e ao uv, e qualquer forma que eu não reconheço é "não sei o que é".
  # vazio → o freeze vazio já saiu em 97 acima; falhou/ilegível → grep que não conta deixa $plain vazio ou menor que $total e cai em 97, nunca em "tudo pin simples"
  total=$(printf '%s\n' "$freeze" | wc -l | tr -d ' '); plain=$(printf '%s\n' "$freeze" | grep -c -E '^[A-Za-z0-9_.-]+==[A-Za-z0-9_.+!-]+$')
  [ -n "$plain" ] && [ "$plain" = "$total" ] || { say "o freeze do venv local ($lv) tem linha que não é pin simples (nome==versão), talvez URL com credencial — não envio nada ao $HNAME"; return 97; }
  # vazio → o freeze já foi checado acima (vazio = 97); falhou/ilegível (shasum) → hash vazio = 97, nunca igual a um .freeze-hash que faltou
  hash=$(printf '%s\n' "$freeze" | shasum | awk '{print $1}')
  hash_valid "$hash" || { say "não consegui calcular o hash do freeze (shasum falhou) — não sei se as dependências do $HNAME batem"; return 97; }
  # vazio → o nó não tem .freeze-hash (1ª semeadura): não bate, instala; falhou/ilegível → o ssh caiu: também vem vazio, não bate, e o próximo ssh falha em 98. $hash é hex não vazio, então vazio nunca "bate"
  rhash=$("$SSH_BIN" $SSH_OPTS "$MBP_HOST" "cat gt-remote/$rv/.freeze-hash 2>/dev/null")
  if [ "$hash" = "$rhash" ]; then say "dependências do $HNAME já batem (hash ${hash:0:12})"; return 0; fi
  printf '%s\n' "$freeze" | "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "cat > gt-remote/$fz" || return 98
  if [ "$dry" = 1 ]; then
    # wa: a base JÁ foi semeada (rsync + auditoria); ps: não há base. Nos dois o freeze JÁ foi enviado e o venv é criado vazio se faltava (o uv não resolve sem interpretador, e o ps começa sem venv-ps);
    # o dry-run só pula a instalação dos pacotes e a gravação do hash
    if [ "$seed_repo" = wa ]; then say "DRY-RUN: a base foi semeada e o freeze enviado ao $HNAME; abaixo o que o uv instalaria (nada é instalado e o hash não é gravado)"
    else say "DRY-RUN: o freeze foi enviado ao $HNAME (e o venv criado vazio se faltava); abaixo o que o uv instalaria (nenhum pacote é instalado e o hash não é gravado)"; fi
    # o `| tail -40` devolvia o status do tail: um uv que falhou (erro de resolução é para isso que o dry-run serve) saía 0. O status do uv é guardado antes e vira o do comando remoto (sem pipefail: o shell remoto pode ser sh)
    "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "export PATH=\$HOME/.local/bin:\$PATH; test -x gt-remote/$rv/bin/python || uv venv --python $pyver gt-remote/$rv >/dev/null 2>&1; o=\$(uv pip install --dry-run --python gt-remote/$rv/bin/python -r gt-remote/$fz 2>&1); r=\$?; printf '%s\n' \"\$o\" | tail -40; exit \$r" \
      || { say "uv pip install --dry-run falhou no $HNAME (erro do uv, por exemplo o resolvedor não fechar com este freeze, ou o ssh caiu; veja a saída acima) — a próxima semeadura de verdade pode falhar igual"; return 98; }
    return 0
  fi
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "export PATH=\$HOME/.local/bin:\$PATH; set -e; test -x gt-remote/$rv/bin/python || uv venv --python $pyver gt-remote/$rv; uv pip install --python gt-remote/$rv/bin/python -r gt-remote/$fz; echo $hash > gt-remote/$rv/.freeze-hash" \
    || { say "uv pip install falhou no $HNAME — o hash NÃO foi gravado (a próxima semeadura tenta de novo)"; return 98; }
  say "dependências do $HNAME atualizadas (hash $hash)"
  return 0
}

# ---- seed / check -----------------------------------------------------------------------------------------------
# --host linux fixa o nó nos modos que olham UM host (--check, --seed); sem --host, esses modos continuam sendo do MBP como sempre foram.
case "$host_sel:$mode" in linux:remote_pause|linux:install_tools|linux:keepawake) say "--host linux não vale para --$(echo "$mode" | tr _ -): a pausa, as ferramentas e a trava de sono são do MBP"; exit 97 ;; esac
# Os modos que falam com o MBP sem passar por mac_gates/attempt_pytest resolvem o host aqui (os outros chamam use_host mbp no seu ponto).
if [ "$host_sel" = linux ]; then use_host linux; else case "$mode" in check|seed|remote_pause|install_tools|keepawake) use_host mbp ;; esac; fi
if [ "$mode" = check ]; then
  preflight; rc=$?
  printf '%s\n' "${PF:-}"; echo "offload_flag=$([ -f "$FLAG" ] && echo on || echo off)"
  echo "paused_local=$([ -e "$PAUSEFILE" ] && echo 1 || echo 0)"
  echo "pause_local_info=$(head -n 1 "$PAUSEFILE" 2>/dev/null | tr -d '|\r' | cut -c1-100)"
  [ -n "$PRES" ] && echo "slot_cap=$(slot_cap)"
  if [ "$HOSTKIND" = linux ]; then
    echo "node_flag=$([ -f "$NODE_FLAG" ] && echo on || echo off)"
    echo "node_filter_ok=$(filter_sane && echo 1 || echo 0)"
    mac_only_match >/dev/null; echo "node_mac_only_rc=$?"
    echo "node_shadow_window_open=$([ -f "$NODE_FLAG" ] && { shadow_window_open && echo 1 || echo 0; } || echo -)"   # sem bandeira não há janela
  fi
  exit $rc
fi

# ---- auditoria do nó (ga-2hd02v.1.5.2): o node_audit da semeadura, pasta a pasta, com o veredito de cada uma em stdout: AUDIT-NODE <LIMPO|ACHADO|NAO-CONSEGUI> <pasta>.
# Quem chama (hetzner-audit.sh) lê essas linhas; "98" sozinho não diz se achou ou se não conseguiu olhar, e os dois não podem virar o mesmo valor.
#   --audit-node DIR[::maxdepth=N | ::prune=a:b/c]  DIR relativo ao home do nó · o que vem depois de :: só escolhe ONDE o find olha (gramática fechada; o argumento nunca vira comando). Sai 0 só se TODAS limpas.
if [ "$mode" = audit_node ]; then
  [ "$HOSTKIND" = linux ] || { say "--audit-node é do nó Linux: use --host linux"; exit 97; }
  arc=0; AUDIT_FA_RE='^(maxdepth=[0-9]|prune=[A-Za-z0-9_./-]+(:[A-Za-z0-9_./-]+)*)$'
  for spec in "${audit_dirs[@]}"; do
    d="${spec%%::*}"; fa=""; [ "$spec" = "$d" ] || fa="${spec#*::}"
    case "$d" in ""|/*|*..*|*[!A-Za-z0-9_./-]*) say "--audit-node '$spec': a pasta é relativa ao home, sem .. e só [A-Za-z0-9_./-]"; exit 97 ;; esac
    [[ -z "$fa" || ( "$fa" =~ $AUDIT_FA_RE && "$fa" != *..* ) ]] || { say "--audit-node '$spec': depois de :: só maxdepth=N ou prune=a:b/c (relativos à pasta, sem ..)"; exit 97; }
    node_audit "$d" "$fa" || arc=98
    printf 'AUDIT-NODE %s %s\n' "${AUDIT_STATE:-NAO-CONSEGUI}" "$d"
  done
  exit $arc
fi

# ---- a chave "pausar até eu liberar" do lado do MBP (~/gt-remote/PAUSE); quem chama é o mbp-offload.sh ----------------
if [ "$mode" = remote_pause ]; then
  case "$pause_arg" in
    on)  line="origem=${MBP_PAUSE_ORIGIN:-painel} desde=$(date +%Y-%m-%dT%H:%M:%S%z)"
         "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote && printf '%s\n' '$line' > gt-remote/PAUSE" || { say "não consegui gravar a pausa no MBP"; exit 98; }
         say "pausa gravada no MBP ($line)"; exit 0 ;;
    off) out=$("$SSH_BIN" $SSH_OPTS "$MBP_HOST" 'if [ -e gt-remote/PAUSE ]; then rm -f gt-remote/PAUSE; if [ -e gt-remote/PAUSE ]; then echo STILL; else echo REMOVED; fi; else echo ABSENT; fi' 2>/dev/null) || { say "MBP inalcançável: não sei se a pausa de lá foi removida"; exit 98; }
         case "$out" in
           REMOVED) say "pausa removida do MBP"; exit 0 ;;
           ABSENT) say "o MBP não tinha pausa"; exit 0 ;;
           *) say "a pausa do MBP NÃO saiu (${out:-sem resposta})"; exit 98 ;;
         esac ;;
    *) say "uso: --remote-pause on|off"; exit 97 ;;
  esac
fi

# ---- instala no MBP o que o Athos usa de lá: o comando `gascity-mbp` (pausar/liberar/status/barra de menu) e a biblioteca de presença
# Também roda ao fim de cada --seed (o reseed noturno): "mergeado ≠ vivo" — a cópia que mora no MBP acompanha o repositório em até um dia.
install_tools() {
  [ -r "$PRESENCE_LIB" ] && [ -r "$CONTROLE" ] && [ -r "$KEEPAWAKE_SH" ] || { say "faltam $PRESENCE_LIB, $CONTROLE ou $KEEPAWAKE_SH"; return 97; }
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote/bin" || { say "MBP inalcançável"; return 98; }
  "$RSYNC_BIN" -a -e "$SSH_BIN $SSH_OPTS" "$PRESENCE_LIB" "$MBP_HOST:gt-remote/bin/mbp-presence.sh" || { say "rsync de mbp-presence.sh falhou"; return 98; }
  "$RSYNC_BIN" -a -e "$SSH_BIN $SSH_OPTS" "$CONTROLE" "$MBP_HOST:gt-remote/bin/gascity-mbp" || { say "rsync de gascity-mbp falhou"; return 98; }
  "$RSYNC_BIN" -a -e "$SSH_BIN $SSH_OPTS" "$KEEPAWAKE_SH" "$MBP_HOST:gt-remote/bin/mbp-keepawake.sh" || { say "rsync de mbp-keepawake.sh falhou"; return 98; }
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "chmod 755 gt-remote/bin/mbp-presence.sh gt-remote/bin/gascity-mbp gt-remote/bin/mbp-keepawake.sh" || { say "chmod falhou"; return 98; }
}
if [ "$mode" = install_tools ]; then
  install_tools || exit $?
  say "instalado: ~/gt-remote/bin/gascity-mbp (pausar | liberar | status | menubar), mbp-presence.sh e mbp-keepawake.sh (este só roda se o LaunchAgent estiver carregado: mbp-offload.sh keepawake install)"; exit 0
fi

# ---- a trava de sono do MBP ENTRE sessões (ga-z7wcapj). O que segura o sono roda NO MBP (scripts/mbp-keepawake.sh, num LaunchAgent: ver o cabeçalho dele). Daqui só se concede e revoga a
# autorização, se instala e se olha. Quem chama no dia a dia é `mbp-offload.sh keepawake` (o `lease`, a cada 4 min, pelo launchd do mini).
#   --keepawake grant      renova ~/gt-remote/OFFLOAD_LEASE no MBP: a bandeira de offload daqui, replicada COM PRAZO (o mtime é a hora da renovação; o MBP a lê pelo relógio dele).
#                          Recusa (99) sem a bandeira ou com a pausa daqui: ninguém concede o sono do notebook dele à mão enquanto o offload está desligado ou pausado.
#   --keepawake revoke     apaga a autorização (o MBP solta o sono em até um batimento do laço, 30 s); MBP inalcançável = 98 e a autorização vence sozinha pelo prazo
#   --keepawake install    copia o script e a biblioteca (como --install-tools), escreve o LaunchAgent no MBP e o carrega; idempotente. É o único passo que toca fora de ~/gt-remote
#                          (~/Library/LaunchAgents/com.gascity.mbp-keepawake.plist): por isso é um comando explícito, nunca feito por --install-tools nem pelo reseed
#   --keepawake uninstall  descarrega e apaga o LaunchAgent e revoga a autorização (o script fica em ~/gt-remote/bin)
#   --keepawake status     o que o MBP diz: hold e por quê, autorização, laço, LaunchAgent
# Códigos: 0 ok · 97 uso errado ou arquivo faltando aqui · 98 MBP inalcançável ou o passo falhou lá (a mensagem diz qual) · 99 só no grant: offload desligado ou pausado
ka_install_remote() { # roda NO MBP (o rótulo do LaunchAgent, com.gascity.mbp-keepawake, mora nos três scripts remotos abaixo: heredoc literal, sem variável do mini); a última linha da saída é o veredito (CARREGADO pid=N | SEM-SCRIPT | SEM-PASTA | PLIST-INVALIDO | SEM-GRAVAR | BOOTSTRAP-FALHOU | CARREGADO-SEM-LACO)
  rssh <<'REMOTE'
set -u
LABEL=com.gascity.mbp-keepawake
DIR="$HOME/Library/LaunchAgents"; PLIST="$DIR/$LABEL.plist"; BIN="$HOME/gt-remote/bin/mbp-keepawake.sh"
[ -r "$BIN" ] && [ -r "$HOME/gt-remote/bin/mbp-presence.sh" ] || { echo "SEM-SCRIPT"; exit 10; }
mkdir -p "$DIR" "$HOME/gt-remote/logs" "$HOME/gt-remote/run" || { echo "SEM-PASTA"; exit 10; }
# KeepAlive só no exit ≠ 0: o 75 do script (cópia nova no disco) e uma queda relançam; o TERM do bootout e o exit 0 não. (Um 2º laço com o 1º vivo NÃO sai: fica de reserva e assume, ver o script.)
cat > "$PLIST.new" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$BIN</string>
    <string>run</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key><false/>
  </dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$HOME/gt-remote/logs/keepawake.out</string>
  <key>StandardErrorPath</key><string>$HOME/gt-remote/logs/keepawake.err</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Tailscale.app/Contents/MacOS</string>
    <key>HOME</key><string>$HOME</string>
  </dict>
</dict>
</plist>
PL
plutil -lint "$PLIST.new" >/dev/null 2>&1 || { rm -f "$PLIST.new"; echo "PLIST-INVALIDO"; exit 11; }
mv -f "$PLIST.new" "$PLIST" || { echo "SEM-GRAVAR"; exit 11; }
GUI="gui/$(id -u)"
LOCKPID="$HOME/gt-remote/run/keepawake.lock/pid"
# vazio → não havia laço antes (instalação nova): qualquer pid novo vale como «largou»; falhou/ilegível → também vazio, o mesmo (o pior caso é aceitar um pid que já era o do laço novo)
OLD=$(cat "$LOCKPID" 2>/dev/null)   # o laço de antes (reinstalação): o novo só vale como «largou» quando o lock mudar de dono
launchctl bootout "$GUI/$LABEL" >/dev/null 2>&1
n=0; ok=0
while [ "$n" -lt 5 ]; do   # o bootout termina de forma assíncrona: o bootstrap logo depois pode voltar «Input/output error»
  if launchctl bootstrap "$GUI" "$PLIST" >/dev/null 2>&1; then ok=1; break; fi
  n=$((n + 1)); sleep 1
done
[ "$ok" = 1 ] || { echo "BOOTSTRAP-FALHOU"; exit 12; }
n=0
while [ "$n" -lt 20 ]; do   # o laço largou? (o lock dele é a prova; o job carregado sem o laço não segura nada; o laço velho ainda dono do lock não conta)
  # vazio → o laço ainda não largou: segue esperando e, esgotados os 20 s, diz CARREGADO-SEM-LACO (nunca «carregado»); falhou/ilegível → também vazio, o mesmo
  NEW=$(cat "$LOCKPID" 2>/dev/null)
  if [ -n "$NEW" ] && [ "$NEW" != "$OLD" ]; then echo "CARREGADO pid=$NEW"; exit 0; fi
  n=$((n + 1)); sleep 1
done
echo "CARREGADO-SEM-LACO"; exit 13
REMOTE
}
ka_uninstall_remote() { # roda NO MBP; última linha: REMOVIDO | LACO-AINDA-VIVO | PLIST-FICOU
  rssh <<'REMOTE'
set -u
LABEL=com.gascity.mbp-keepawake; PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"; GUI="gui/$(id -u)"
launchctl bootout "$GUI/$LABEL" >/dev/null 2>&1
rm -f "$PLIST" "$HOME/gt-remote/OFFLOAD_LEASE"
n=0
while [ "$n" -lt 10 ]; do [ -d "$HOME/gt-remote/run/keepawake.lock" ] || break; n=$((n + 1)); sleep 1; done
[ ! -d "$HOME/gt-remote/run/keepawake.lock" ] || { echo "LACO-AINDA-VIVO"; exit 14; }
[ ! -e "$PLIST" ] || { echo "PLIST-FICOU"; exit 14; }
echo "REMOVIDO"
REMOTE
}
ka_status_remote() {
  rssh <<'REMOTE'
set -u
LABEL=com.gascity.mbp-keepawake; GUI="gui/$(id -u)"; BIN="$HOME/gt-remote/bin/mbp-keepawake.sh"
if [ -r "$BIN" ]; then /bin/bash "$BIN" status; else echo "mbp-keepawake.sh NÃO está instalado em $BIN: rode mbp-offload.sh keepawake install"; fi
echo "LaunchAgent $LABEL:"
if [ -e "$HOME/Library/LaunchAgents/$LABEL.plist" ]; then echo "  plist: presente"; else echo "  plist: AUSENTE"; fi
# vazio → job não carregado: não imprime nada (a linha «plist:» acima já diz se o arquivo existe); falhou/ilegível (launchctl recusa, formato novo) → também nada. Só informativo: nunca vira «tudo bem»
launchctl print "$GUI/$LABEL" 2>&1 | grep -E 'state =|pid =|last exit code' | sed 's/^[[:space:]]*/  /'
exit 0
REMOTE
}
if [ "$mode" = keepawake ]; then
  case "$ka_arg" in
    grant)
      [ -f "$FLAG" ] || { say "offload desligado (falta $FLAG): não concedo a autorização de sono ao MBP"; exit 99; }
      [ ! -e "$PAUSEFILE" ] || { say "pausado pelo Athos ($PAUSEFILE): não concedo a autorização de sono ao MBP"; exit 99; }
      line="origem=mini desde=$(date +%Y-%m-%dT%H:%M:%S%z)"
      "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote && printf '%s\n' '$line' > gt-remote/OFFLOAD_LEASE" || { say "MBP inalcançável: a autorização de sono NÃO foi concedida"; exit 98; }
      say "autorização de sono concedida ao MBP ($line)"; exit 0 ;;
    revoke)
      # vazio → sem resposta do MBP: cai no «*)» e diz 98 (não sei se saiu); falhou (ssh ≠ 0) → 98 e a autorização vence sozinha pelo prazo; só REMOVED e ABSENT valem 0, STILL é 98
      out=$("$SSH_BIN" $SSH_OPTS "$MBP_HOST" 'if [ -e gt-remote/OFFLOAD_LEASE ]; then rm -f gt-remote/OFFLOAD_LEASE; if [ -e gt-remote/OFFLOAD_LEASE ]; then echo STILL; else echo REMOVED; fi; else echo ABSENT; fi' 2>/dev/null) || { say "MBP inalcançável: não sei se a autorização de sono foi revogada (ela vence sozinha pelo prazo)"; exit 98; }
      case "$out" in
        REMOVED) say "autorização de sono revogada no MBP"; exit 0 ;;
        ABSENT) say "o MBP não tinha autorização de sono"; exit 0 ;;
        *) say "a autorização de sono do MBP NÃO saiu (${out:-sem resposta})"; exit 98 ;;
      esac ;;
    install)
      install_tools || exit $?
      # vazio → o ssh não respondeu: a última linha vazia cai no «*)» (não sei se instalou); falhou → idem; só «CARREGADO pid=N» vale instalado, e nunca por exit 0 do ssh sozinho
      out=$(ka_install_remote 2>/dev/null) || true
      case "$(printf '%s\n' "$out" | tail -n 1)" in
        CARREGADO\ pid=*) say "trava de sono instalada e rodando no MBP ($(printf '%s\n' "$out" | tail -n 1)); a autorização vem do \`mbp-offload.sh keepawake lease\`"; exit 0 ;;
        SEM-SCRIPT|SEM-PASTA) say "não consegui preparar ~/gt-remote no MBP (${out:-sem resposta})"; exit 98 ;;
        PLIST-INVALIDO|SEM-GRAVAR) say "o LaunchAgent não foi gravado no MBP ($(printf '%s\n' "$out" | tail -n 1))"; exit 98 ;;
        BOOTSTRAP-FALHOU) say "o launchd do MBP não carregou o LaunchAgent (sem sessão gráfica do Athos?): o plist ficou em ~/Library/LaunchAgents e carrega no próximo login dele; NADA está segurando o sono agora"; exit 98 ;;
        CARREGADO-SEM-LACO) say "o LaunchAgent carregou mas o laço não largou em 20 s: veja ~/gt-remote/logs/keepawake.err no MBP; NADA está segurando o sono agora"; exit 98 ;;
        *) say "MBP inalcançável ou resposta que não entendo (${out:-sem resposta}): não sei se a trava de sono foi instalada"; exit 98 ;;
      esac ;;
    uninstall)
      # vazio → o ssh não respondeu: cai no «*)» e diz 98 (não sei se saiu); falhou → idem; só a última linha «REMOVIDO» vale removido
      out=$(ka_uninstall_remote 2>/dev/null) || true
      case "$(printf '%s\n' "$out" | tail -n 1)" in
        REMOVIDO) say "trava de sono removida do MBP (LaunchAgent descarregado e apagado, autorização revogada)"; exit 0 ;;
        LACO-AINDA-VIVO|PLIST-FICOU) say "a remoção NÃO terminou no MBP ($(printf '%s\n' "$out" | tail -n 1))"; exit 98 ;;
        *) say "MBP inalcançável ou resposta que não entendo (${out:-sem resposta}): não sei se a trava de sono saiu"; exit 98 ;;
      esac ;;
    status)
      ka_status_remote || { say "MBP inalcançável"; exit 98; }
      exit 0 ;;
    *) say "uso: --keepawake grant|revoke|install|uninstall|status"; exit 97 ;;
  esac
fi
# fim de cada seed: atualiza as ferramentas do MBP sem nunca falhar a semeadura por causa delas (a base é o que importa à noite)
refresh_tools() { install_tools >/dev/null 2>&1 || say "AVISO: não atualizei ~/gt-remote/bin no MBP (gascity-mbp); rode: mbp-offload.sh install-mbp"; }
if [ "$mode" = seed ]; then
  case "$seed_repo" in wa|ps|hq) ;; *) say "uso: --seed wa|ps|hq"; exit 97 ;; esac
  if [ "$HOSTKIND" = linux ] && [ "$seed_repo" != hq ]; then seed_node; exit $?; fi   # wa e ps no nó: seed_node (ga-zri39b.4; o ps é só o venv, ga-2hd02v.4.8)
  if [ "$HOSTKIND" = linux ]; then
    # nó Linux, hq: código sem venv — o MESMO filtro e a MESMA varredura de conteúdo da execução
    repo=hq; dir=$(local_root_of hq); node_files_for hq; base=$(base_of hq)
    [ -d "$dir/packs" ] && [ -d "$dir/scripts" ] || { say "$dir não é o hq (sem packs/ e scripts/)"; exit 97; }
    filter_sane || { say "o filtro do rsync do hq ($NODE_FILTER) não passa no filter_sane — não semeio"; exit 97; }
    node_guard || { say "não consegui varrer o conteúdo do hq (hetzner-pii-scan.py) — não semeio"; exit 98; }
    "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote/$base gt-remote/mirror gt-remote/slots" || exit 98
    "$RSYNC_BIN" -a --delete --delete-excluded --filter=". $HELD" --filter=". $NODE_FILTER" -e "$SSH_BIN $SSH_OPTS" "$dir"/ "$MBP_HOST:gt-remote/$base/" || exit 98
    date > "$NODE_HQ_SEEDED" 2>/dev/null || say "AVISO: não gravei $NODE_HQ_SEEDED (a janela da sombra do hq segue contando da bandeira)"   # (re)abre a janela da sombra
    say "seed hq ok (~/gt-remote/$base pelo filtro $NODE_FILTER)"; exit 0
  fi
  [ "$seed_repo" != hq ] || { say "--seed hq é do nó Linux: use --host linux --seed hq"; exit 97; }
  [ -e "$PAUSEFILE" ] && { say "pausado pelo Athos ($PAUSEFILE) — não semeio"; exit 99; }
  preflight || exit $?
  # com o Athos no MBP (ou sem saber), o receptor do rsync roda em prioridade de fundo: a semeadura é I/O no notebook dele
  RSYNC_PATH_OPT=(); [ "$PRES" = livre ] || RSYNC_PATH_OPT=(--rsync-path="taskpolicy -b rsync")
  root=$(local_root_of "$seed_repo"); base=$(base_of "$seed_repo"); lv=$(local_venv_of "$seed_repo"); rv=$(venv_of "$seed_repo")
  say "semeando ~/gt-remote/$base a partir de $root"
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "mkdir -p gt-remote/$base gt-remote/mirror gt-remote/slots" || exit 98
  "$RSYNC_BIN" -a --delete "${RSYNC_PATH_OPT[@]+"${RSYNC_PATH_OPT[@]}"}" -e "$SSH_BIN $SSH_OPTS" "${EXCLUDES[@]}" "$root"/ "$MBP_HOST:gt-remote/$base/" || exit 98
  sp=$(ls -d "$lv"/lib/python3.*/site-packages 2>/dev/null | head -1)
  [ -n "$sp" ] || { say "site-packages local não achado em $lv"; exit 97; }
  pyver=$(echo "$sp" | sed -n 's#.*/lib/\(python3\.[0-9]*\)/site-packages#\1#p')
  # vazio → lista sem .dist-info dá o sha1 da lista vazia (um hash válido, que só bate com outra lista vazia); falhou/ilegível (shasum) → hash vazio = 97, nunca igual a um .sp-hash que faltou
  hash=$(ls "$sp" | grep -E '\.dist-info$' | LC_ALL=C sort | shasum | awk '{print $1}')
  hash_valid "$hash" || { say "não consegui calcular o hash dos pacotes locais (shasum falhou) — não sei se o site-packages do MBP bate"; exit 97; }
  # vazio → o MBP não tem .sp-hash (1ª semeadura): não bate; falhou/ilegível → ssh caiu, vem vazio, não bate, e o ssh seguinte (o do venv) falha em 98
  rhash=$("$SSH_BIN" $SSH_OPTS "$MBP_HOST" "cat gt-remote/$rv/.sp-hash 2>/dev/null")
  if [ "$hash" = "$rhash" ]; then say "site-packages do MBP já bate (hash ${hash:0:12})"
    refresh_tools
    exit 0
  fi
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "zsh -lc 'test -d gt-remote/$rv || $pyver -m venv gt-remote/$rv'" || { say "venv no MBP falhou ($pyver)"; exit 98; }
  "$RSYNC_BIN" -a --delete --exclude __pycache__ "${RSYNC_PATH_OPT[@]+"${RSYNC_PATH_OPT[@]}"}" -e "$SSH_BIN $SSH_OPTS" "$sp"/ "$MBP_HOST:gt-remote/$rv/lib/$pyver/site-packages/" || exit 98
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "echo $hash > gt-remote/$rv/.sp-hash"
  say "seed $seed_repo ok (hash $hash)"
  refresh_tools
  exit 0
fi

# ---- caminho normal (pytest | exec) ----------------------------------------------------------------------------
# pytest: CADEIA nó Linux -> MBP (-> o chamador roda no mini quando sobra 96..99). Cada host é uma TENTATIVA (attempt_pytest) que devolve o rc do pytest, ou 96..99 = "este host
# não rodou, tente o próximo". exec (REA/APK): só no MBP, a não ser com --node-first (seção --exec, mais abaixo).
mac_gates() { # as chaves do MBP: bandeira e pausa do Athos
  [ -f "$FLAG" ] || { say "offload desligado (falta $FLAG) — rode local"; return 99; }
  [ -e "$PAUSEFILE" ] && { say "pausado pelo Athos ($(head -n 1 "$PAUSEFILE" 2>/dev/null | cut -c1-100)) — rode local"; return 99; }
  return 0
}
fall() { # motivo rc: o host não rodou. Só o nó grava a linha (o log do MBP segue como era); é por ela que "recusas/fallbacks" se medem.
  REFUSAL="$1"; REFUSAL_RC="$2"
  [ "$HOSTKIND" = linux ] && log_refusal
  return 0
}

# Uma tentativa de pytest no host da vez (use_host). Libera o slot e apaga a saída temporária antes de devolver, para a próxima tentativa partir do zero.
attempt_pytest() {
  local rc
  _attempt_pytest "$@"; rc=$?
  release
  [ -z "${TMPOUT:-}" ] || rm -f "$TMPOUT"; TMPOUT=""
  return $rc
}
_attempt_pytest() {
  local base rv M m mrc rrc xn cpcmd pathline JOBDEF rc SECS gap grc
  local orig=("$@")
  preflight || { rc=$?; log_refusal; return $rc; }
  if [ "$HOSTKIND" = linux ]; then node_guard || { say "não consegui varrer o conteúdo do que iria ao $HNAME (lista do rsync ou hetzner-pii-scan.py falhou) — o nó NÃO é usado, rode local"; fall varredura-falhou 98; return 98; }; fi
  SLOT_INFO=$(slot_info_for "$repo" "$KIND" "$@")
  OCC=1
  acquire || { rc=$?; if [ $rc -eq 96 ]; then fall slots "$rc"; else fall ssh-caiu "$rc"; fi; return $rc; }
  T0=$(date +%s)
  mkdir -p "$CITY/.gc/run" 2>/dev/null; TMPOUT=$(mktemp "$CITY/.gc/run/mbp-run.XXXXXX")
  RC=0
  base=$(base_of "$repo"); rv=$(venv_of "$repo"); M="gt-remote/mirror/$repo-$SLOT"
  [ -n "$base" ] && [ -n "$rv" ] || { say "o $HNAME não tem o repo '$repo'"; fall repo-sem-no 97; return 97; }
  # HETZNER_ISOLATE=1 (ga-9p6pte, a bateria noturna): o pytest só roda dentro de ~/gt-remote/bin/gt-iso-run (canário de rede + helper de root). vazio/0/qualquer valor que não seja o literal 1 → roda como sempre;
  # 1 fora do nó (o MBP não tem o helper) → 97 sem rodar nada; wrapper ausente no nó → 97 pelo guard do JOBDEF. Isolamento não confirmado nunca vira "rodou sem isolar".
  ISO=""
  if [ "${HETZNER_ISOLATE:-0}" = 1 ]; then
    [ "$HOSTKIND" = linux ] || { say "HETZNER_ISOLATE=1 só vale no nó Linux — nada rodou"; fall isolamento-so-no-no 97; return 97; }
    ISO='"$HOME/gt-remote/bin/gt-iso-run" -- '   # texto literal: o $HOME é expandido no nó
    # HETZNER_ISO_LANES=N (ga-282sl1d, a noturna em pistas): repassa `--lanes N` ao gt-iso-run, que registra a pista, soma a memória das outras e pode sair com 95 (sem espaço para uma pista EXTRA agora; o comando NÃO rodou).
    # vazio ou 1 → como sempre (nenhum --lanes). 2..8 → vale. Qualquer outra coisa (0, 9, abc, 2.5) → 97 sem rodar nada: quem pediu pistas e não as teve nunca vira "uma pista" calado.
    case "${HETZNER_ISO_LANES:-}" in
      ''|1) ;;
      [2-8]) ISO='"$HOME/gt-remote/bin/gt-iso-run" --lanes '"$HETZNER_ISO_LANES"' -- ' ;;
      *) say "HETZNER_ISO_LANES='${HETZNER_ISO_LANES}' inválido (precisa ser vazio ou um inteiro de 1 a 8) — nada rodou"; fall iso-lanes-invalido 97; return 97 ;;
    esac
  fi
  cpcmd="cp -cR"; [ "$HOSTKIND" = linux ] && cpcmd="cp -a --reflink=auto"   # APFS clone no macOS; no Linux, cópia (reflink quando o disco deixa)
  venvchk='[ -x "$HOME/gt-remote/'"$rv"'/bin/python" ] || { echo NOVENV; exit 97; }'; [ "$rv" != none ] || venvchk=':'   # hq: selftest bash, sem venv a conferir
  m=$(rssh <<EOF 2>/dev/null
# MBP:MIRROR
B="\$HOME/gt-remote/$base"; M="\$HOME/$M"
$venvchk
[ -d "\$M" ] && { echo MIRROR_OK; exit 0; }
[ -d "\$B" ] || { echo NOBASE; exit 97; }
mkdir -p "\$HOME/gt-remote/mirror" && $cpcmd "\$B" "\$M" && echo MIRROR_SEEDED
EOF
  ); mrc=$?
  case "$m" in
    *NOBASE*) say "base ~/gt-remote/$base ausente no $HNAME — $([ "$HOSTKIND" = linux ] && echo 'rode: mbp-run.sh --host linux --seed wa (ou espere o order hetzner-node-reseed, 05:55)' || echo "rode: mbp-run.sh --seed $repo")"; fall sem-base 97; return 97 ;;
    *NOVENV*) say "venv ~/gt-remote/$rv ausente no $HNAME — $([ "$HOSTKIND" = linux ] && echo 'rode: mbp-run.sh --host linux --seed wa (ou espere o order hetzner-node-reseed, 05:55)' || echo "rode: mbp-run.sh --seed $repo")"; fall sem-venv 97; return 97 ;;
    *MIRROR_*) ;;
    *) [ $mrc -eq 255 ] && { say "ssh caiu ao preparar o espelho"; fall ssh-caiu 98; return 98; }; say "espelho falhou: $m"; fall espelho-falhou 98; return 98 ;;
  esac
  if [ "$HOSTKIND" = linux ]; then
    # SEGURANÇA: só o filtro decide o que sai do mini. --delete-excluded tira do espelho o que o filtro exclui (inclusive o que uma semeadura antiga tenha levado).
    "$RSYNC_BIN" -a --delete --delete-excluded --filter=". $HELD" --filter=". $NODE_FILTER" -e "$SSH_BIN $SSH_OPTS" "$dir"/ "$MBP_HOST:$M/" >/dev/null 2>&1
  else
    "$RSYNC_BIN" -a --delete -e "$SSH_BIN $SSH_OPTS" "${EXCLUDES[@]}" "$dir"/ "$MBP_HOST:$M/" >/dev/null 2>&1
  fi
  rrc=$?; [ $rrc -eq 0 ] || { say "rsync do worktree falhou (rc=$rrc) — rode local"; fall rsync-falhou 98; return 98; }
  # paralelismo do nó (o ganho dele): só aqui, depois que o slot disse quantas baterias há em curso
  xn=$(node_xdist_n "$@")
  if [ -n "$xn" ]; then set -- -n "$xn" "$@"; say "xdist: $xn workers (núcleos do nó / baterias em curso)"; fi
  qargs=$(printf '%q ' "$@")
  # NODE_PATH só no nó (ga-yoyyj1): teste do WA que faz require('jsdom') num node sem NODE_PATH acha o módulo no node_modules do repositório do mini; no nó ele mora em ~/.local/share/cdp-drive (hetzner-nodejs.sh install jsdom). Pasta ausente é inofensiva: o node ignora a entrada.
  # node@22 na frente: o `node` padrão do Homebrew do mini (25.x) não abre (falta libsimdjson.33.dylib) e o shutil.which("node") dos testes o achava primeiro — vermelho falso do ps (ga-00unl0); sem o node@22 instalado o diretório só não existe no PATH
  if [ "$HOSTKIND" = linux ]; then pathline='export PATH="$HOME/.local/bin:$PATH" PYTHONDONTWRITEBYTECODE=1 NODE_PATH="$HOME/.local/share/cdp-drive/node_modules"'
  else pathline='export PATH=/opt/homebrew/opt/node@22/bin:/opt/homebrew/bin:$PATH PYTHONDONTWRITEBYTECODE=1'; fi
  [ -z "$ISO" ] || pathline="$pathline"$'\n''[ -x "$HOME/gt-remote/bin/gt-iso-run" ] || { echo "GTN-ISO: inerte wrapper-ausente (~/gt-remote/bin/gt-iso-run)"; exit 97; }'
  # ga-aptlug: o Chromium do Playwright do nó (hetzner-chromium.sh install), só no pytest do nó (nem o selftest do hq nem o MBP). As DUAS variáveis saem juntas ou nenhuma: navegador sem biblioteca dá VERMELHO (o erro não casa o skip dos testes), navegador ausente dá PULO.
  # vazio → sem o marcador `ready` (o install o grava por último), sem browsers/ ou libpath.txt vazio: nada é exportado e os e2e pulam como antes; falhou/ilegível (o cat não lê o libpath.txt) → idem. Com HETZNER_ISOLATE=1 o gt-iso-run roda o comando com ambiente limpo (é o que o cabeçalho dele diz; não medido aqui): as duas variáveis somem juntas, nunca uma só.
  pwline=
  if [ "$HOSTKIND" = linux ] && [ "$KIND" != selftest ]; then
    pwline=$'\n''_pwc=$HOME/gt-remote/pw-chromium/env'$'\n''if [ -s "$_pwc/ready" ] && [ -d "$_pwc/browsers" ] && _pwl=$(cat "$_pwc/libpath.txt" 2>/dev/null) && [ -n "$_pwl" ]; then export PLAYWRIGHT_BROWSERS_PATH="$_pwc/browsers" LD_LIBRARY_PATH="$_pwl${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"; fi'
  fi
  if [ "$KIND" = selftest ]; then
  # hq: `bash <x>.selftest.sh` no espelho do slot; identidade git fixa porque muito selftest cria repositório temporário e o nó não tem ~/.gitconfig
  IFS= read -r -d '' JOBDEF <<EOF || true
$pathline
export GIT_AUTHOR_NAME=gt GIT_AUTHOR_EMAIL=gt@no GIT_COMMITTER_NAME=gt GIT_COMMITTER_EMAIL=gt@no
job() { cd "\$HOME/$M" || return 97; \$MBP_BG nice -n "\$MBP_NICE" ${ISO}bash $qargs; }
mbp_supervise job
EOF
  else
  # mkdir -p logs: o rsync não leva /logs (nem o filtro do nó) e o import de daemons/admin_dashboard.py abre logs/admin_dashboard.log — sem a pasta o ARQUIVO de teste nem coleta (vermelho falso, ga-00unl0)
  IFS= read -r -d '' JOBDEF <<EOF || true
$pathline$pwline
job() { cd "\$HOME/$M" || return 97; mkdir -p logs; \$MBP_BG nice -n "\$MBP_NICE" ${ISO}"\$HOME/gt-remote/$rv/bin/python" -m pytest -p no:cacheprovider $qargs; }
mbp_supervise job
EOF
  fi
  shadow_start "${orig[@]}"
  run_remote RUN "$JOBDEF"
  if [ $RC -ne 0 ] && grep -q -E 'shared/data|\.db\b|unable to open database' "$TMPOUT"; then
    say "NOTE: shared/data/ e *.db NÃO são enviados ao $HNAME; teste que lê esses arquivos falha aqui — rode esse teste local."
  fi
  SECS=$(( $(date +%s) - T0 ))
  if [ $RC -eq 255 ]; then
    say "ssh caiu durante a execução — rode local"; log_run "$repo" "$KIND" "$SLOT" 255 "$SECS" "${orig[@]}"; shadow_abort; return 98
  fi
  if [ $RC -eq 124 ]; then say "timeout de ${RUN_TIMEOUT}s"; fi
  # AMBIENTE, não veredito (ga-q9vyyn): selftest do hq que reprova porque o espelho do nó não tem um arquivo que o worktree tem. O hq não existe no MBP, então a saída é 97 ("rode local", dos códigos 96..99),
  # nunca o rc da bateria; o log leva o 97 e o motivo `ambiente-espelho`. Só reclassifica rc de teste (1..123, 125..127): 0 passou, 124 é tempo e >=128 é sinal, que já não são veredito. Saída que não abre, ou cuja extração falha, NÃO reclassifica (avisa e deixa o rc).
  if [ "$KIND" = selftest ] && [ $RC -ne 0 ] && [ $RC -ne 124 ] && [ $RC -lt 128 ]; then
    gap=$(mirror_gap "$TMPOUT" "$M" "$dir"); grc=$?
    case $grc in
      0) say "AMBIENTE: o espelho do $HNAME não tem $(printf '%s' "$gap" | grep -c .) arquivo(s) que existem no worktree ($(printf '%s' "$gap" | head -3 | tr '\n' ' ')) — o filtro ($NODE_FILTER) não os levou; o rc=$RC desta bateria NÃO é veredito do código — rode local"
         log_run "$repo" "$KIND" "$SLOT" 97 "$SECS" "${orig[@]}"; fall ambiente-espelho 97
         shadow_finish 97 "$TMPOUT" "${orig[@]}"; return 97 ;;
      1) ;;
      *) say "AVISO: não consegui conferir a saída do nó (não abriu, ou a extração dos caminhos falhou) para ver se faltou arquivo no espelho — o rc=$RC fica como veredito" ;;
    esac
  fi
  log_run "$repo" "$KIND" "$SLOT" "$RC" "$SECS" "${orig[@]}"
  say "rodou em $HOSTLOG ($HNAME) slot=$SLOT secs=$SECS rc=$RC"
  shadow_finish "$RC" "$TMPOUT" "${orig[@]}"
  return $RC
}

# ---- --exec (REA/APK) -------------------------------------------------------------------------------------------------------------
# Sem --node-first, só o MBP (cabeçalho, item --EXEC). Com ele, a cadeia nó -> MBP do pytest: cada host é uma TENTATIVA (attempt_exec) que devolve o rc do comando, ou 96..99 = "este host não rodou, tente o próximo".
NODE_EXEC_EXT=" apk apks xapk apkm aab dex jar aar so dylib asar exe dll ipa "   # pacote de app, que é para o que o --exec existe; json, zip, txt, db... não são e ficam no MBP
NODE_EXEC_MAX_MB=$(num_or "${HETZNER_EXEC_PUSH_MAX_MB:-1024}" 1024); [ "$NODE_EXEC_MAX_MB" -ge 1 ] || NODE_EXEC_MAX_MB=1024
# ferramentas que o REA costuma chamar: comando que cita uma que o nó não lista vai direto ao MBP, sem empurrar o arquivo em vão. É economia, não segurança: o que ela não pega, o rc 126/127 do nó pega
NODE_EXEC_KNOWN=" rea ghidra ghidraRun analyzeHeadless jadx apktool java adb hopper ida idat "
# ga-jq08gyi: ALLOWLIST de NOMES de --env que vão ao nó (o que não está nela deixa o --exec no MBP, que é o notebook do Athos; o nó é um servidor alugado): os heaps dos wrappers do hetzner-rea-tools.sh e, no
# node_exec_gate, o prefixo REA_ (o que o REA lê). O veto por nome de segredo (TOKEN, SECRET, KEY...) continua valendo POR CIMA, para o prefixo (REA_API_TOKEN).
NODE_EXEC_ENV_OK=" JADX_HEAP_MB APKTOOL_HEAP_MB "
# cred_refuse <motivo> <mensagem> <texto...>: valor de --env ou palavra do comando com CARA de credencial (JWT, sk-..., Bearer, chave privada, token de provedor, URL com usuário:senha@). Quem olha é
# hetzner-push-scan.py --creds: o MESMO Python aqui e no selftest (a regex NÃO é de grep, cujo dialeto muda entre o macOS, que roda isto, e o Linux, onde se testa). Heurística de FORMA: erra para o lado do MBP, que custa só o nó
# parado. No --env, o segredo sem forma conhecida quem barra é a allowlist de nomes acima; no argv do comando esta é a ÚNICA barreira (credencial sem forma conhecida passa). 0 = RECUSA: achou (rc 1), ou NÃO consegui olhar (rc 3,
# python3 ou o script ausentes, sinal) e então o motivo é credencial-ilegivel, nunca "achei"; 1 = limpo, e SÓ o rc 0 do varredor vale como limpo. O texto nunca é impresso.
cred_refuse() {
  local reason=$1 msg=$2 out rc; shift 2
  # vazio → o varredor não imprimiu nada: vale o rc dele, e só o 0 é "limpo"; falhou/ilegível → rc ≠ 0 e ≠ 1 (erro, python3 ou o script ausentes, sinal): RECUSA com credencial-ilegivel, nunca "limpo"
  out=$(python3 -I "$HERE/hetzner-push-scan.py" --creds -- "$@" 2>&1); rc=$?
  case $rc in
    0) return 1 ;;
    1) say "$msg" ;;
    *) say "não consegui conferir se há credencial no que iria ao $HNAME (rc=$rc${out:+: $out}) — vai ao MBP"; reason=credencial-ilegivel ;;
  esac
  fall "$reason" 97; return 0
}

# push_ext <caminho>: a extensão em minúsculas (vazio = nome sem ponto). Uma conta só, para a FORMA (node_push_ok) e o CONTEÚDO (node_push_scan) lerem o mesmo tipo.
push_ext() { local b=${1##*/}; case "$b" in *.*) printf '%s' "${b##*.}" | tr 'A-Z' 'a-z' ;; esac; }
# node_push_ok <caminho>: 0 = pode ir ao nó, pela FORMA: UM arquivo comum (nem diretório nem link) de pacote de app, até NODE_EXEC_MAX_MB. O CONTEÚDO é do node_push_scan, logo abaixo (o --exec não passa pelo node_guard do pytest).
node_push_ok() {
  local p="$1" ext sz
  case "$p" in -*) say "push '$p': caminho que começa com '-' seria lido como opção pelo rsync — fica no MBP"; return 1 ;; esac
  [ -f "$p" ] && [ ! -L "$p" ] || { say "push '$p': só arquivo comum vai ao $HNAME (diretório, link e caminho ausente ficam no MBP)"; return 1; }
  # vazio → nome sem ponto: a extensão fica vazia, não casa a lista e o push é recusado (nunca "sem extensão = vale")
  ext=$(push_ext "$p")
  case "$NODE_EXEC_EXT" in *" $ext "*) ;; *) say "push '$p': a extensão '${ext:-nenhuma}' não é de pacote de app — fica no MBP"; return 1 ;; esac
  # vazio/falhou → wc sem número: "não consegui medir" recusa, nunca "cabe"
  sz=$(wc -c < "$p" 2>/dev/null | tr -d ' ')
  isnum "$sz" || { say "push '$p': não consegui medir o tamanho — fica no MBP"; return 1; }
  [ "$sz" -le $(( NODE_EXEC_MAX_MB * 1048576 )) ] || { say "push '$p': $(( sz / 1048576 )) MB passa do teto de ${NODE_EXEC_MAX_MB} MB — fica no MBP"; return 1; }
  return 0
}
# node_push_scan <caminho>: o CONTEÚDO do pacote (ga-jq08gyi). A extensão é só o NOME: um .jar/.apks/.asar pode carregar uma lista de leads. hetzner-push-scan.py confere os magic bytes do tipo que o nome diz e varre o arquivo e cada
# membro de zip (recursivo) com o critério do hetzner-pii-scan.py. Só o rc 0 dele deixa passar: 1 = retido (conteúdo ou tipo), 3 = não deu para ler, e QUALQUER outro (2 uso, 126/127 sem python3 ou sem o script, sinal) é "não sei" =
# o nó NÃO é usado. Erro e "nada retido" não são a mesma coisa. PUSH_WHY leva o motivo para o log. LIMITE: é um retrato de segundos antes da cópia; arquivo editado nessa janela não é revarrido (como o node_guard).
PUSH_WHY=""
node_push_scan() {
  local p="$1" out rc
  # vazio → sem saída: vale o rc; falhou/ilegível → rc ≠ 0 e ≠ 1 (python3 ou o script ausentes, erro, sinal): push-ilegivel e o nó NÃO é usado, nunca "nada retido"
  out=$(python3 -I "$HERE/hetzner-push-scan.py" "$(push_ext "$p")" "$p" 2>&1); rc=$?
  case $rc in
    0) return 0 ;;
    1) say "push '$p': $out — fica no MBP"; PUSH_WHY=push-conteudo ;;
    *) say "push '$p': não consegui conferir o conteúdo (rc=$rc${out:+: $out}) — fica no MBP"; PUSH_WHY=push-ilegivel ;;
  esac
  return 1
}
# node_exec_gate <comando...>: o --exec pode ir ao nó? Usa o PF do preflight deste host (já lido), pushes e envs. 0 = vai · 98/97 = não vai: o motivo fica no log (fall) e quem chama tenta o MBP.
node_exec_gate() {
  local rt w p kv k n ok lst
  # vazio → rea_tools ausente do preflight ou ilegível no nó = "não sei" = o nó NÃO é usado (nunca "nenhuma ferramenta" nem "todas"); none = o nó nunca recebeu as ferramentas
  rt=$(pf_get rea_tools)
  case "$rt" in
    none) say "o $HNAME ainda não tem as ferramentas de REA (hetzner-rea-tools.sh install) — não é usado"; fall sem-ferramentas 98; return 98 ;;
    "") say "não consegui ler as ferramentas de REA do $HNAME (marcador ilegível ou instalação incompleta) — não é usado"; fall ilegivel:rea_tools 98; return 98 ;;
  esac
  for w in $(printf '%s\n' "$*" | tr -c 'A-Za-z0-9_' ' '); do
    case "$NODE_EXEC_KNOWN" in *" $w "*) case ",$rt," in *",$w,"*) ;; *) say "o comando cita '$w' e o $HNAME só tem: ${rt//,/ } — vai ao MBP"; fall "sem-ferramenta:$w" 98; return 98 ;; esac ;; esac
  done
  # rea (ga-03w2fck): o nó TEM o rea (passou acima), mas só roda os subcomandos da lista de permitidos. Citar a palavra `rea` em QUALQUER posição aciona a conferência, e só a forma `rea <subcomando> ...` passa por ela.
  case " $(printf '%s\n' "$*" | tr -c 'A-Za-z0-9_' ' ') " in *" rea "*) rea_node_ok "$@" || return $? ;; esac
  for p in "${pushes[@]+"${pushes[@]}"}"; do [ -n "$p" ] || continue; node_push_ok "$p" || { fall push-recusado 97; return 97; }; done
  for kv in "${envs[@]+"${envs[@]}"}"; do
    [ -n "$kv" ] || continue   # vazio → o --env sem valor: o job também o ignora (_attempt_exec); nada a conferir
    n=${kv%%=*}; k=$(printf '%s' "$n" | tr 'a-z' 'A-Z')
    case "$k" in *TOKEN*|*SECRET*|*KEY*|*PASS*|*AUTH*|*COOKIE*|*CRED*|*SESSION*) say "--env $k parece segredo: não vai ao $HNAME"; fall env-recusado 97; return 97 ;; esac
    # allowlist (ga-jq08gyi): nome inválido (vazio, com espaço, começando por dígito) nunca está nela, e nome da lista só vale com a MESMA caixa; fora dela = o MBP, com o nome (nunca o valor) na mensagem
    ok=0; case "$n" in ''|[0-9]*|*[!A-Za-z0-9_]*) ;; REA_*) ok=1 ;; *) case "$NODE_EXEC_ENV_OK" in *" $n "*) ok=1 ;; esac ;; esac
    if [ $ok -ne 1 ]; then lst=${NODE_EXEC_ENV_OK# }; say "--env $(printf '%q' "$n") não está na lista de nomes que vão ao $HNAME (${lst% }, REA_*) — vai ao MBP"; fall env-fora-da-lista 97; return 97; fi
    cred_refuse env-valor-credencial "--env $n tem valor com cara de credencial (JWT, sk-, Bearer, chave, URL com senha...): não vai ao $HNAME" "${kv#*=}" && return 97
  done
  cred_refuse argv-credencial "um argumento do comando tem cara de credencial (JWT, sk-, Bearer, chave, URL com senha...): não vai ao $HNAME" "$@" && return 97
  # o CONTEÚDO por último: é a checagem cara (lê o pacote inteiro) e as baratas acima já podem ter deixado o comando no MBP
  for p in "${pushes[@]+"${pushes[@]}"}"; do [ -n "$p" ] || continue; node_push_scan "$p" || { fall "$PUSH_WHY" 97; return 97; }; done
  return 0
}
# ---- rea: a LISTA DE PERMITIDOS (ga-03w2fck) ---------------------------------------------------------------------------------------
# O marcador de ferramentas diz que o nó TEM o rea; QUAIS subcomandos podem ir é esta lista (scripts/rea-node-allowlist.txt, com o porquê de cada um). O motivo de existir: no nó, um subcomando que o nó não atende (Hopper, JEB,
# adb, Chrome...) sai com rc 1 = VEREDITO, e o 126/127 que manda o comando ao MBP não vale para ele. Então a decisão é ANTES: fora da lista, forma que não dá para ler, ou lista ilegível = MBP, nunca o nó por chute.
REA_ALLOW=${HETZNER_REA_ALLOWLIST:-$HERE/rea-node-allowlist.txt}
# rea_allow_has <subcomando>: 0 = está na lista · 1 = li a lista inteira e o subcomando NÃO está · 2 = não consegui ler a lista (arquivo ausente/ilegível, linha sem porquê, nome fora do formato, nome repetido, ou nenhuma entrada).
# Uma linha ruim derruba a lista INTEIRA: arquivo meio escrito não vale pela metade. Quem chama manda 1 e 2 ao MBP, e só o motivo no log os distingue.
rea_allow_has() {
  local content line sub why seen=" " n=0 hit=1
  # vazio → arquivo sem nenhuma entrada = 2 (ilegível), nunca "lista vazia, nada vai ao nó" com cara de decisão; falhou/ilegível → o cat falha e é 2 (a leitura inteira vem antes de qualquer veredito, então um erro no meio não vira lista curta)
  [ -f "$REA_ALLOW" ] || return 2
  content=$(cat "$REA_ALLOW" 2>/dev/null) || return 2
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *[![:space:]]*) ;; *) continue ;; esac   # só espaço em branco
    sub=${line%%[[:space:]]*}; why=${line#"$sub"}; why=${why#"${why%%[![:space:]]*}"}
    [[ "$sub" =~ ^[a-z][a-z0-9-]*$ ]] || return 2
    [ -n "$why" ] || return 2   # o porquê é obrigatório
    case "$seen" in *" $sub "*) return 2 ;; esac
    seen="$seen$sub "; n=$((n + 1))
    [ "$sub" = "${1:-}" ] && hit=0
  done <<< "$content"
  [ "$n" -ge 1 ] || return 2
  return $hit
}
# rea_node_ok <argv do comando...>: 0 = pode ir ao nó · 98 = vai ao MBP (o motivo fica no log). Só vale a forma `rea <subcomando> ...`, com o subcomando logo depois do `rea`: `sh -c '...rea...'`, `env`, `timeout`, caminho
# do rea, opção global antes do subcomando e qualquer outra coisa não se classificam sem interpretar shell, então vão ao MBP. O subcomando só entra no log depois de passar pelo formato [a-z][a-z0-9-]*.
rea_node_ok() {
  local sub rc
  # vazio → comando sem 2º argumento ("rea" sozinho): forma desconhecida = MBP; falhou/ilegível → idem (nunca "sem subcomando = vale")
  [ "${1:-}" = rea ] || { say "o comando cita o rea fora da forma 'rea <subcomando> ...' (começa por '${1:-}') — vai ao MBP"; fall rea-forma-desconhecida 98; return 98; }
  sub=${2:-}
  [[ "$sub" =~ ^[a-z][a-z0-9-]*$ ]] || { say "o 2º argumento do rea não é um subcomando legível — vai ao MBP"; fall rea-forma-desconhecida 98; return 98; }
  rea_allow_has "$sub"; rc=$?
  case $rc in
    0) return 0 ;;
    1) say "o subcomando '$sub' do rea não está na lista do nó (${REA_ALLOW##*/}) — vai ao MBP"; fall "rea-fora-da-lista:$sub" 98; return 98 ;;
    *) say "não consegui ler a lista de subcomandos do rea no nó ($REA_ALLOW) — todo rea vai ao MBP"; fall rea-lista-ilegivel 98; return 98 ;;
  esac
}
scratch_clean() { "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "find $X -mindepth 1 -delete" >/dev/null 2>&1 || say "AVISO: scratch $X não foi limpo"; }   # X: o scratch da tentativa (global, como SLOT e RC)

# Uma tentativa de --exec no host da vez (use_host). Libera o slot e apaga a saída temporária antes de devolver, para a próxima tentativa partir do zero.
attempt_exec() {
  local rc
  _attempt_exec "$@"; rc=$?
  release
  [ -z "${TMPOUT:-}" ] || rm -f "$TMPOUT"; TMPOUT=""
  return $rc
}
_attempt_exec() {
  local kv p envline pl rel dest JOBDEF SECS rc pathlines wipe
  preflight || { rc=$?; log_refusal; return $rc; }
  if [ "$HOSTKIND" = linux ]; then node_exec_gate "$@" || return $?; fi
  SLOT_INFO=$(slot_info_for "exec" "$mode" "$@")
  acquire || { rc=$?; if [ $rc -eq 96 ]; then fall slots "$rc"; else fall ssh-caiu "$rc"; fi; return $rc; }
  T0=$(date +%s)
  mkdir -p "$CITY/.gc/run" 2>/dev/null; TMPOUT=$(mktemp "$CITY/.gc/run/mbp-run.XXXXXX")
  RC=0
  qargs=$(printf '%q ' "$@")
  X="gt-remote/exec/$SLOT"
  # nó: o scratch do slot começa VAZIO (o ssh que caiu no meio de uma execução anterior não pôde apagar o dela, e capturas de REA não ficam no servidor alugado); o MBP segue como era
  wipe=""; [ "$HOSTKIND" != linux ] || wipe="find $X -mindepth 1 -delete 2>/dev/null; "
  "$SSH_BIN" $SSH_OPTS "$MBP_HOST" "${wipe}mkdir -p $X/in" || { say "ssh caiu ao preparar o scratch"; fall ssh-caiu 98; return 98; }
  for p in "${pushes[@]+"${pushes[@]}"}"; do
    [ -n "$p" ] || continue
    "$RSYNC_BIN" -a -e "$SSH_BIN $SSH_OPTS" "$p" "$MBP_HOST:$X/in/" >/dev/null 2>&1 || { say "push de $p falhou"; fall push-falhou 98; scratch_clean; return 98; }
  done
  envline=""
  for kv in "${envs[@]+"${envs[@]}"}"; do [ -n "$kv" ] && envline="$envline $(printf '%q' "$kv")"; done
  if [ "$HOSTKIND" = linux ]; then
    # o que o REA pede no nó: os wrappers jadx/apktool/java do hetzner-rea-tools.sh na frente do PATH, um JDK completo por JAVA_HOME ABSOLUTO e o jar do jadx por REA_JADX_MCP_JAR (só se existe); um --env do chamador com o mesmo nome vence
    pathlines='export PATH="$HOME/.local/share/rea-tools/bin:$HOME/gt-remote/rea/bin:$HOME/.local/bin:$PATH" JAVA_HOME="$HOME/.local/share/rea-tools/jdk"'$'\n''[ ! -f "$HOME/.local/share/rea-tools/jadx-headless-mcp.jar" ] || export REA_JADX_MCP_JAR="$HOME/.local/share/rea-tools/jadx-headless-mcp.jar"'
  else
    pathlines='export PATH="$HOME/gt-remote/rea/bin:/opt/homebrew/opt/node@22/bin:/opt/homebrew/bin:$PATH"'$'\n''export GHIDRA_INSTALL_DIR="${GHIDRA_INSTALL_DIR:-/opt/homebrew/opt/ghidra/libexec}"'$'\n''export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"'
  fi
  IFS= read -r -d '' JOBDEF <<EOF || true
$pathlines
job() { cd "\$HOME/$X" || return 97; env$envline \$MBP_BG nice -n "\$MBP_NICE" $qargs; }
mbp_supervise job
EOF
  run_remote EXEC "$JOBDEF"
  # nó: 126/127 = o shell não executou ou não achou o comando (aqui, tipicamente uma ferramenta que o nó não tem): não é veredito (a sombra do pytest lê o 126/127 do mesmo jeito: shadow_no_verdict). O scratch sai SEMPRE (mesmo com --keep:
  # esta execução não vale) e o MBP roda o comando. Sem pull: não há resultado a trazer.
  if [ "$HOSTKIND" = linux ] && { [ $RC -eq 126 ] || [ $RC -eq 127 ]; }; then
    SECS=$(( $(date +%s) - T0 )); log_run "exec" "$mode" "$SLOT" "$RC" "$SECS" "$@"; scratch_clean
    say "rc=$RC no $HNAME: o shell não achou ou não executou o comando (não é veredito)"; return 98
  fi
  for pl in "${pulls[@]+"${pulls[@]}"}"; do
    rel=${pl%%:*}; dest=${pl#*:}
    [ -n "$rel" ] && [ -n "$dest" ] || continue
    "$RSYNC_BIN" -a -e "$SSH_BIN $SSH_OPTS" "$MBP_HOST:$X/$rel" "$dest" >/dev/null 2>&1 || say "pull de $rel falhou"
  done
  if [ $keep -eq 0 ]; then scratch_clean; fi
  SECS=$(( $(date +%s) - T0 ))
  if [ $RC -eq 255 ]; then say "ssh caiu durante a execução — rode local"; log_run "exec" "$mode" "$SLOT" 255 "$SECS" "$@"; return 98; fi
  if [ $RC -eq 124 ]; then say "timeout de ${RUN_TIMEOUT}s"; fi
  log_run "exec" "$mode" "$SLOT" "$RC" "$SECS" "$@"
  say "rodou em $HOSTLOG ($HNAME) slot=$SLOT secs=$SECS rc=$RC"
  return $RC
}

# ---- orquestração ------------------------------------------------------------------------------------------------------------------
if [ "$mode" = exec ]; then
  [ "$host_sel" != linux ] || { say "--exec não tem modo só-nó: use --node-first (nó Linux e, se ele não rodar, o MBP)"; exit 97; }
  # com --node-first e a bandeira do nó ligada: nó primeiro; 96..99 = ele não rodou e a cadeia segue ao MBP (a bandeira desligada é o interruptor, não uma recusa: segue calado)
  if [ "$nodefirst" = 1 ] && [ -f "$NODE_FLAG" ]; then
    [ $# -gt 0 ] || { say "faltou o comando (use -- <comando>)"; exit 97; }
    use_host linux
    attempt_exec "$@"; nrc=$?
    case $nrc in 96|97|98|99) say "o nó Linux não rodou (rc=$nrc) — tentando o MBP" ;; *) exit $nrc ;; esac
  fi
  mac_gates || exit $?
  [ $# -gt 0 ] || { say "faltou o comando (use -- <comando>)"; exit 97; }
  use_host mbp
  attempt_exec "$@"; exit $?
fi

# pytest. Com o nó possível, a validação de uso vem antes (precisa do repo); sem o nó, a ordem de sempre: as chaves do MBP primeiro (rc 99 sem olhar os argumentos).
node_possible=0
[ "$host_sel" != mbp ] && [ -f "$NODE_FLAG" ] && node_possible=1
if [ "$host_sel" = linux ] && [ $node_possible -eq 0 ]; then say "nó Linux desligado (falta $NODE_FLAG) — rode local"; exit 99; fi
if [ $node_possible -eq 0 ]; then mac_gates || exit $?; fi

if [ -z "$repo" ]; then
  case "$dir" in *whatsapp_automation*) repo=wa ;; *property_scrapers*|*property-scrapers*) repo=ps ;; *gascity-gastown-hq*) repo=hq ;; esac
fi
case "$repo" in wa|ps|hq) ;; *) say "não deduzi o repo de '$dir' — use --repo wa|ps|hq"; usage; exit 97 ;; esac
KIND=$(kind_of "$repo"); node_files_for "$repo"
if [ "$KIND" = selftest ]; then
  # hq: o alvo é UM selftest bash do próprio worktree (caminho relativo, sem "..", existente, *.selftest.sh). Qualquer outra coisa é 97 e NADA roda: a superfície do nó fica estreita.
  [ $# -gt 0 ] || { say "faltou o selftest (use -- scripts/x.selftest.sh [args])"; exit 97; }
  case "$1" in *.selftest.sh) ;; *) say "no repo hq o 1º argumento tem de ser um *.selftest.sh (veio '$1')"; exit 97 ;; esac
  case "$1" in /*|*..*) say "o selftest tem de ser caminho relativo ao worktree, sem '..' (veio '$1')"; exit 97 ;; esac
  [ -f "$dir/$1" ] && [ -d "$dir/packs" ] && [ -d "$dir/scripts" ] || { say "$dir/$1 não existe, ou $dir não é o hq (sem packs/ e scripts/) — use --dir <worktree>/.gascity-gastown-hq"; exit 97; }
else
  [ $# -gt 0 ] || { say "faltam os argumentos do pytest (use -- tests/test_x.py)"; exit 97; }
  [ -d "$dir/tests" ] || { say "$dir não tem tests/ — use --dir <worktree>"; exit 97; }
fi

if [ $node_possible -eq 1 ]; then
  if node_wanted "$@"; then
    use_host linux
    attempt_pytest "$@"; nrc=$?
    case $nrc in 96|97|98|99) ;; *) exit $nrc ;; esac
    [ "$host_sel" != linux ] || exit $nrc
    [ "$KIND" != selftest ] || { say "o nó Linux não rodou (rc=$nrc) e o hq não existe no MBP — rode local"; exit 97; }
    say "o nó Linux não rodou (rc=$nrc) — tentando o MBP"
  else
    # o nó estava ligado e NÃO foi usado por um motivo (filtro, lista mac-only, repo): uma linha no log, para o relatório contar os fallbacks
    if [ -n "$NODE_WHY" ]; then use_host linux; fall "$NODE_WHY" 98; fi
    [ "$host_sel" != linux ] || exit 98
    [ "$KIND" != selftest ] || { say "o nó Linux não entra (${NODE_WHY:-motivo acima}) e o hq não existe no MBP — rode local"; exit 97; }
  fi
  use_host mbp
  mac_gates || exit $?
fi
[ "$KIND" != selftest ] || { say "nó Linux desligado (falta $NODE_FLAG) e o hq não existe no MBP — rode local"; exit 97; }
use_host mbp
attempt_pytest "$@"
exit $?
