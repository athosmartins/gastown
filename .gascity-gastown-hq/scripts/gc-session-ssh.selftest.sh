#!/usr/bin/env bash
# gc-session-ssh.selftest.sh — hermético: o "ssh" é um falso que roda o comando no próprio mini, o tmux usa um TMUX_TMPDIR de mktemp
# (nunca toca o tmux de verdade), cidade/home/config são fixtures. Nada conecta em servidor nenhum.
#
# Contents
#   Casos · Controle negativo (mutantes) · Variáveis
#
# CASOS (grupos, na ordem): proto — operação desconhecida/não suportada sai 2 sem ssh · dry — o comando de start leva os MESMOS itens do
#   local (--settings da cidade reescrito para o do bundle, --dangerously-skip-permissions, --model, --remote-control só quando pedido, o
#   --settings inline do pool), prompt com/sem flag, env filtrado (GC_* sim; token/PATH não; env_allow traz o token de volta), campos
#   ignorados listados, nenhum /Users/ no que sairia, nenhuma conexão · live — sessão de verdade num tmux de teste: start, is-running,
#   list-running (prefixo), nudge→peek, send-keys, interrupt, process-alive, get-last-activity, clear-scrollback, stop idempotente,
#   cwd e env no host, prompt de 40 KB com aspas/$()/crase chega íntegro e sem executar nada, lançador some, nome EXATO (pfx-a ≠ pfx-ab),
#   comando que não existe / que morre → start falha dizendo por quê e não deixa sessão · cap — teto do host (N+1 recusa), existente
#   recusa, parar libera, outro host conta à parte, 4 starts em paralelo com teto 2 abrem 2, e as execuções remotas não se sobrepõem
#   (flock) · down — ssh fora do ar/mudo/sem marcadores/com ruído: start recusa dizendo o host, list-running é ERRO (nunca lista vazia),
#   nada pela metade, meta continua funcionando · meta — set/get/remove/stop, chave inválida, nada no "servidor" · ident (ga-lghlwgc) — o start grava GC_SESSION_ID, GC_INSTANCE_TOKEN e GC_RUNTIME_EPOCH no meta ANTES de abrir a tmux (é por aí que o motor lê o runtime remoto como da própria sessão): já gravada quando o 1º comando da sessão roda, sem inventar o que o env não trouxe, valor torto fora, start recusado (nome existente, teto) NÃO troca a identidade de quem roda, start que falha na abertura apaga o que gravou, recomeço leva a nova, meta que não grava não derruba o start, stop apaga · conf — config
#   ausente, cap ausente/0/string, host desconhecido, destino ssh com '-', raiz com espaço, nome de sessão inválido: exit 1, sem ssh ·
#   guard — caminho do mini que sobra no comando/env/workdir recusa e nada abre · terr — o tmux do host existe mas não consegue olhar
#   (socket sem permissão): is-running, list-running, process-alive, start, stop, interrupt, nudge, send-keys, peek, clear-scrollback e
#   get-last-activity dão ERRO com o motivo, nunca "false"/"vazio"/"há vaga"/"parou"; já a sessão AUSENTE (tmux respondeu) dá rc 0 nas
#   operações de melhor esforço (grupo live), e stop só diz que parou se a sessão sumiu (tmux falso que não derruba, grupo live) ·
#   gate (ga-2hd02v.1.5) — sessão REAL só abre com `real_sessions_released_by` (texto não vazio) E com o remote-clone-guard.py do host idêntico ao do
#   repositório E o --selfcheck dele aprovando as settings do host; sem isso exit 1 dizendo o motivo, nada aberto, nada pela metade; a sessão mínima de
#   teste (remote-e2e-<x>, remote-test-<x>, e só ela) abre sempre; o dry-run diz qual é qual; o resto dos grupos roda COM o portão ligado e satisfeito ·
#   mbp (ga-w7qwl1) — host de presença (notebook que dorme): `presence_gate`/`sleeps`/`path_extra` validados na config; start só abre com a regra de
#   presença livre (pausa, bandeira, slot_cap e vigia de prioridade), a política local do guarda de clone vale ANTES dela; list-running tolera host
#   que dorme e mantém o registro de sessões; recusa clara do host limpa o registro; /Users/ de outro home recusa.
#   memgate (ga-ixr6fh4) — o `gate <host>` repassa ao oráculo do MBP a memória livre que o --check já lê (mem_free_pct): só inteiro ASCII de 0 a 100 (até 3 dígitos) vira número; vazio, texto, sinal, decimal, não-ASCII,
#   zeros demais e acima de 100 viram null (nunca um número inventado); o gate segue liberando com o Athos fora e recusando com ele usando, e o dry-run continua sem consultar.
#   adm (ga-o3jae1a) — o freio do host (bloco `admission`, o mini 16): o `gate <host>` e o `start` de sessão REAL só liberam com disco no piso, memória livre lida e, abaixo do piso de memória, sem job de navegador rodando (nome fixo da lista na linha de comando);
#   leitura que falha ou vem incompleta, ssh fora e bloco mal formado = «não sei» = recusa (a chave `admission` diz que o freio foi avaliado), o dry-run não consulta, a sessão de teste não passa pelo freio, host sem o bloco segue como era.
#   lay (ga-w7qwl1.2.7) — a camada de guarda da SESSÃO: num host que dorme (o MBP) `guard_layer` é "session" por padrão (outro valor, e "home" ali, recusa a config sem ssh;
#   o servidor segue "home"); o `start` real confere o guarda e o --selfcheck do BUNDLE (<raiz>/guard, <raiz>/city/settings.json, com o python3 do PATH da sessão) e NÃO lê nem escreve nada em
#   $HOME/.claude (nem com ele ilegível, envenenado ou chmod 000); o último --settings do comando tem que ser o do bundle (nenhum, outro, ou o do bundle antes de outro recusa); python3
#   ausente ou quebrado = a sessão não abre (exit 12) e nada muda fora dela; o worktree (worktree_rigs/wt-add) e o session_env (ZDOTDIR/PATH/claude absoluto) convivem NO MESMO host; Hetzner igual.
#   gui (ga-w7qwl1.1.8) — o tmux do MBP nasce num LaunchAgent POR SESSÃO do domínio gráfico (launchd/claude falsos em $T/extra): o plist fica em <raiz>/run (nunca em ~/Library/LaunchAgents), o label tem o prefixo
#   fixo, o tmux server nasce no domínio gráfico e o claude da sessão enxerga o login, o claude só roda `auth status` e o Keychain não é tocado; o stop faz bootout, apaga e PROVA a ausência (print rc 113; 112 = sem
#   o domínio; rc 1 ou label ainda carregado = o stop FALHA e a sessão fica no registro); o start recusa (exit 1, com a causa, nada aberto/carregado/em run/, evento 'refused') sem sessão gráfica, com o claude
#   deslogado, ilegível, contraditório, travado, com plutil/bootstrap/tmux do agente falhando; varre antes de criar o novo as órfãs do prefixo (só arquivos, só no domínio, carregada+arquivos), poupa a de sessão
#   viva e o que não é nosso, e se não prova a ausência de uma órfã não cria o agente novo; teto, nome repetido, sessão que morre logo e a regra de presença vêm antes/limpam; config de gui_agent/gui_wait_s/gui_proof_s.
#   diag (ga-w7qwl1.2.4.2) — com o login NÃO ok (deslogado ou ilegível) o agente grava <label>.agent.diag com SÓ metadados (uid, HOME, CLAUDE_CONFIG_DIR, stat do arquivo de credencial sem lê-lo, 3 campos de uma lista
#   fixa do `auth status`, rc do cofre por `security find-generic-password -s` SEM -w/-g, realpath do claude) ANTES do veredito; a recusa do start o imprime depois da causa e o agent_down o apaga; e-mail, organização, token e
#   conteúdo de credencial plantados não chegam à mensagem, ao estado nem a run/; cofre sem resposta em 5 s, arquivo ausente / ilegível / fora do alcance do stat e diag que não deu para gravar são estados distintos; o caminho
#   de sucesso e as recusas que não são de login não consultam o cofre.
#   gacct (ga-w7qwl1.2.4.3) — host de domínio gráfico COM `claude_account` + sessão claude: o agente confere o login pelo LANÇADOR (`sh <lançador> --auth-check`, ramo antes do `rm -f -- "$0"`, que roda `auth status` com
#   CLAUDE_CODE_OAUTH_TOKEN=<chave da conta do pool> só nessa linha), porque no domínio gráfico o item 'Claude Code-credentials' do Keychain sombreia o arquivo e o `auth status` puro diz loggedIn false (a recusa
#   DESLOGADO determinística das rodadas 3 e 4 do MBP); a chave NÃO entra no script do agente, no argv, no diag, nos eventos nem no dry-run (varredura de vazamento com controle positivo), o lançador se apaga, o cofre é
#   lido uma vez; host sem claude_account, perfil de modelo (chave vazia de propósito) e host que não é gráfico seguem exatamente como antes; cofre sem item / fechado recusa antes do ssh. (ga-w7qwl1.2.4.4) A sessão que NÃO roda o
#   claude (a leve `sleep` da prova (g) do MBP) não tem login a conferir: o agente dela não leva conferência, ela não ganha a chave nem abre o cofre, e a dispensa fica dita (`login_check` = lancador / agente / dispensado no
#   dry-run e no evento 'started'); a recusa do caminho da chave diz que o claude não aceitou a CHAVE, não manda logar no MBP. Os testes de recusa de login do gui/diag usam o CHOLD (um `claude` falso), não mais um `cat`.
#   prep (ga-2hd02v.1.5.9) — o start grava a identidade git POR worktree e a confiança da pasta em ~/.claude.json do host, e qualquer falha derruba o start sem abrir nada: espelho BARE (sem
#   extensions.worktreeConfig: o core.bare sai do config compartilhado e o commit do worktree continua funcionando, autor = a sessão), modo 600 e o resto do arquivo preservados, idempotente, uma identidade por
#   worktree; pasta ausente / comum, ~/.claude.json ausente / ilegível (intacto, byte a byte) / com forma estranha, config.worktree travado, identidade que o git não lê de volta → exit 1 com o motivo, nenhum
#   lançador, a pasta ausente não vira diretório; dry-run mostra o `prepare`; worktree_prepare explícito nos dois sentidos, padrão LIGADO no servidor e DESLIGADO no host de presença (notebook), não-booleano recusa sem ssh.
#   wt (ga-2hd02v.1.7 e 1.8) — o start cria o worktree da sessão (wt-add) e o stop o recolhe (wt-rm) SÓ quando nada se perde: papel mapeado em `worktree_rigs` abre DENTRO do worktree do wt-add (com identidade e
#   confiança), o guarda de clone olha o worktree JÁ criado, wt-add / preparo / guarda que falham deixam o host como estava, teto e 'já existe' recusam ANTES de criar; o stop recolhe o limpo e publicado e MANTÉM
#   o sujo, o não publicado e o que o git não consegue ler (e nunca muda o rc do stop); papel sem mapa e host sem a chave = como antes; nomes que o engine gera (dog-remote-<cauda>, dog-remote-adhoc-<10>) não são
#   pedido de host (host fora da config no meio do nome segue recusando); o identity_pattern do runbook casa com eles e só com eles; contrato com o hetzner-remote-git.sh de verdade (caminhos e formatos).
#   lr (ga-it7qiq.5) — cache de TTL curto do list-running: a 2ª chamada dentro do prazo não faz ssh e o prefixo filtra a lista guardada; start e stop invalidam (o start antes E depois do ssh dele, e uma resposta lida
#   antes de um start que só chega depois dele não é guardada: ssh falso que SEGURA a resposta); erro, ssh fora e resposta cortada continuam erro e nada fica guardado, e cache vencido + host fora do ar é erro, não a lista
#   velha; cache vencido, do futuro, vazio, ilegível ou de forma errada pergunta ao host; [] é resposta; geração ilegível = sem cache; dry-run não usa nem altera; list_cache_s (0 desliga, padrão 10, 0-120, o resto recusa a
#   config); só o host com cache é poupado; lista do cache não mexe no registro de sessões; falha ao invalidar não derruba o start; o start renova a idade do registro ao terminar (ga-jv069r2: a poda só apaga registro mais velho que a pergunta,
#   e a geração, que pode não gravar, não é a única prova de um start ao lado dela; os casos do start que termina DURANTE a pergunta, com e sem escrita em lr/, estão em gc-session-ssh.list-running-poda.selftest.py). A base de cfg()/cfgm() fixa list_cache_s=0 em todo host: os outros grupos esperam um ssh por list-running.
#   lrd (ga-sml4tqk) — host FORA do ar: o fato "o host não respondeu" (só ssh 255 / tempo esgotado) também é guardado por list_down_cache_s s (30 por padrão, 0 desliga, teto 60; list_cache_s 0 desliga os dois) e devolve ERRO rápido sem ssh, nunca
#   lista, nem vazia: 20 list-running seguidos com o ssh levando 1 s para falhar = 1 ssh, todos rc 1, bem abaixo de 20 s; resposta cortada/sem marcadores NÃO é guardada; vence o prazo = pergunta de novo; host de volta, start e stop apagam o
#   fato; arquivo torto/ilegível/vazio/de outra geração/do futuro = pergunta ao host (nunca um "fora" inventado); dry-run não usa; list_down_cache_s validada (o resto recusa a config).
#   abort (ga-0k82lw) — o start que o mini ABANDONOU (prazo do provider estourado; provider morto com kill -9 na parte lenta) não deixa tmux no host, com o ssh falso dos dois jeitos: plain (fecha o canal ao matar o provider) e orphan (deixa o
#   script do host gravável, como o sshd com ControlMaster); o stop que chega na parte lenta do start com o provider vivo faz o start desistir dizendo que foi abandonado; controles: start lento dentro do prazo abre, stop e depois start novo do mesmo nome abre.
#   exit (ga-3y30i7y) — o stop LÊ o <nome>.exit (a única prova de por que a sessão morreu) ANTES de apagá-lo e o diz no session-ssh.log e no evento `stopped` (campo `exit`): sessão que abre, vive 1 s e sai com 3 → «saiu com 3»; quatro estados que nunca viram um ao outro (o texto · arquivo vazio · sem arquivo · ilegível: não é arquivo comum, o head não lê, run/ que não dá para olhar, resposta sem a linha); texto de 2 linhas e 600 bytes vira UMA linha de até 300 (nenhuma linha forjada no log); stop de sessão que vivia não acusa o rc do próprio stop; --dry-run não lê nem grava.
#   exit-tail (ga-fyl5khc) — `saiu com 1` não diz POR QUÊ: o lançador, quando o comando sai com rc != 0, lê o FIM do pane (`tmux capture-pane`, depois da saída: o comando segue com tty) para <nome>.tail (0600; chave/Bearer/TOKEN= cobertos; falha da captura vira o motivo no próprio arquivo) e o stop o lê antes de apagá-lo: campo `exit_tail` do evento + linha `exit-tail:` do log (últimos 400 bytes, uma linha; vazio · ilegível · sem .tail = sem campo, nunca um virando o outro); o `exit` não muda.
#   term (ga-azo0gm3) — a rodada que morre por TERM do `timeout` do lastro não deixa o MUNDO dela (servidor tmux, agente setsid do launchd falso, vigia, pasta): o bloco TERMSAFE deste arquivo é EXTRAÍDO e dirigido numa instância sintética com mundo de
#   verdade, na estrutura da campanha de mutantes (raiz → `$(bash instância | tail -1)` → aninhada): (a) o leitor do pipe morre ANTES do TERM e a aninhada ainda limpa, com o controle do harness (o cleanup ANTIGO deixa o mundo) · (b) a raiz só sai depois da
#   aninhada que limpa devagar e ignora o TERM repetido · (c) TERM em dobro numa raiz sem filhas, 8 vezes. Só no Linux (a corrida foi medida no nó: bash 5.2, timeout 9.4).
#   snap (ga-9m8pn3b.1) — is-running e get-last-activity respondem de UM snapshot por host (cache do list-running e um de atividade, mesma geração start/stop e mesmo list_cache_s): 4 sessões x as duas operações = no máximo 2 ssh (eram 8,
#   ~9 s do `gc session list`); o carimbo é o mesmo do tmux; start/stop invalidam; vencido pergunta de novo; host fora = ERRO rápido (fato guardado), tmux sem acesso = ERRO, nunca false/vazio guardado; list_cache_s=0 como antes.
# CONTROLE NEGATIVO: (bloco TERMSAFE, grupo term, `smutant` = cópia DESTE arquivo: sem `trap : PIPE`, a raiz que não espera as aninhadas, o cleanup que não ignora o sinal repetido, a aninhada que sai do registro antes de limpar; sem mutante para os traps de
#   TERM/INT/HUP: a corrida do TERM em dobro é probabilística, 12 de 40 sem eles) · cada guarda é removida do script (sed numa cópia) e o grupo que a cobre TEM que passar a falhar: teto do host, nome
#   exato (sessão, is-running, start), alvo de painel =nome:, guarda de /Users/, filtro de env, exit 2 das desconhecidas, marcador de fim,
#   erro de ssh, flock, "tmux sem acesso" tolerado como "sem servidor", o `has` que engole o erro do tmux, melhor esforço da sessão
#   ausente, o stop que não confere que a sessão sumiu, e o portão (sem a liberação, liberação de qualquer tipo, nome de teste frouxo ou sem
#   âncora, sem conferir o sha do guarda, sem rodar o --selfcheck, script do host que sai 0, guarda irmão ilegível), e a regra de presença do MBP (grupo mbp: guarda de /Users/, validação da config, recusa/pausa/slot_cap, vigia, PATH extra,
#   registro de sessões do list-running); a camada da sessão (grupo lay: o último --settings, o guarda e o settings do bundle no lugar do ~/.claude, o PATH da sessão na conferência, o padrão por host que dorme, a recusa do home num host que dorme, a validação do valor, a chave guard do dry-run); um mutante por trava, a conta sai no resumo da rodada; no grupo gui são 33 (gui: bootout/arquivos/prova de ausência do stop e da recusa, a varredura de órfãs e a ordem dela, o veredito do `auth status` (ilegível, rc, contraditório), plist fora de run/, label sem prefixo, KeepAlive, Aqua, validação da config, e os do start em duas chamadas: o piso da 2ª chamada, o rc 14 do abandonado contra o 15 do gui_agent, as funções do agente na 2ª, e o de sucesso que também grava diag; 15 do grupo diag: o diag nunca gravado, gravado depois do veredito, não impresso na recusa (e a recusa calada sobre o diag que não deu para gravar), ilegível sem diag, deixado em run/ pelo agent_down, com a saída crua do claude, com o conteúdo da credencial, o cofre com -w, sem prazo, qualquer rc lido como 'existe', CLAUDE_CONFIG_DIR ignorada, stat que falha lido como 'ausente', arquivo ilegível dito legível, valor sem sanitizar; 5 do grupo abort: a marca <nome>.stop do stop, ga-0k82lw — o stop não a grava, o preparo do start não a apaga, a 2ª chamada não olha para ela, o stop não poda as marcas antigas (> 24 h), a poda sem limite de idade leva a marca recém-gravada; 21 do grupo lr: o cache nunca lido, start sem invalidar antes / depois, stop sem invalidar, start sem renovar a idade do registro ao terminar, gravação sem conferir a geração, prazo e relógio, geração e forma do arquivo, dry-run, list_cache_s em cinco formas, geração ilegível ou ausente, registro acertado com lista do cache, falha ao invalidar derrubando o start; 26 do grupo wt: wt-add/wt-rm do provider, o guarda DEPOIS do wt-add, o recolhimento só do que não perde trabalho e os nomes do engine; 9 do ambiente limpo da sessão, grupo mbp: session_env, ZDOTDIR, PATH explícito e claude absoluto, ga-w7qwl1.1.5).
#   Mais: contra um stub que só sai 0, quase tudo falha.
# VARIÁVEIS: GCSSH_REG (INTERNA: a rodada raiz cria o registro das instâncias ainda limpando e as aninhadas herdam o caminho; não a defina) · GCSSH_UNDER_TEST (script a testar) · GCSSH_ONLY (grupos separados por vírgula) · GCSSH_NO_MUTANTS=1 · GCSSH_MUTANTS_ONLY=<grupo> (pula os casos e roda só os mutantes desse grupo) · GCSSH_SHARD=K/N (pula os casos e roda só os mutantes de ordem ≡ K mod N; K e N decimais sem sinal nem zero à esquerda, N de 1 a 9999, K de 0 a N-1, senão exit 2; o stub só no K=0: a campanha de mutantes em N processos). Rodar ZERO casos e ZERO mutantes (grupo que não existe em GCSSH_ONLY/GCSSH_MUTANTS_ONLY, fatia K/N sem mutante nenhum) FALHA com 'NADA RODOU' (exit 1), nunca sai como '0/0 ok'; o grupo `shard` prova isso
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${GCSSH_UNDER_TEST:-$HERE/gc-session-ssh}"
for v in $(env | sed -n 's/^\(GC_[A-Za-z0-9_]*\)=.*/\1/p') TMUX TMUX_PANE GC_SSH_HOST GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL; do unset "$v"; done  # + a identidade git do ambiente: o runner do nó exporta GIT_AUTHOR_*=gt, que vence o config do worktree e fazia o teste 'autor certo' do grupo prep reprovar no Linux (medido 18/10)  # o "servidor" é esta máquina: nada do ambiente de quem roda (ex.: GC_INSTANCE_TOKEN) pode vazar para as sessões de teste
for v in ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_BASE_URL ANTHROPIC_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL ANTHROPIC_SMALL_FAST_MODEL CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CODE_SUBAGENT_MODEL; do unset "$v"; done  # o claude falso roda neste processo: não herda o fornecedor real da sessão que executa a suíte
T=$(mktemp -d /tmp/gcs.XXXXXX) && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }  # curto: o caminho do socket do tmux tem limite de ~100 caracteres
SOCK="gct$$"
export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR" "$T/bin" "$T/home" "$T/remote/home" "$T/state"
# TERMSAFE:BEGIN (ga-azo0gm3) — o mundo desta rodada (pasta, servidores tmux, agentes do launchd falso e seus vigias) tem que sair TAMBÉM quando o `timeout` do lastro a mata. Medido no nó (bash 5.2, timeout 9.4): a rodada
# ANINHADA do laço de mutantes (`$(bash "$0" 2>&1 | tail -1)`) escreve num pipe cujo leitor (o `tail`) morreu no TERM em grupo; ao colher o filho morto o bash escreve "Terminated" no stderr, leva SIGPIPE NO MEIO do
# cleanup e o corta (0/15 completos com o leitor morto antes do TERM); e o `timeout` manda o TERM DUAS vezes ao filho direto, que então morre sem rodar o trap em ~30 % (12/40). Por isso: `trap : PIPE` (handler vazio:
# ao contrário de `trap '' PIPE` os executáveis filhos NÃO herdam o "ignorar"), TERM/INT/HUP viram `exit` (que roda o trap EXIT), e a RAIZ só apaga o mundo dela depois das aninhadas (o `timeout` que a viu sair não pode
# deixar para trás uma rodada ainda limpando). O grupo `term` extrai ESTE bloco e o dirige.
[ -n "${GCSSH_REG:-}" ] || { GCSSH_REG="$T/instances"; ROOT=1; export GCSSH_REG; }   # a raiz cria o registro (uma pasta, um arquivo por instância ainda limpando); as aninhadas herdam o caminho (variável interna)
mkdir -p "$GCSSH_REG" 2>/dev/null; : > "$GCSSH_REG/$$" 2>/dev/null   # falhou → a instância não consta e a raiz não a espera: a rede do item varre o que sobrar
cleanup() {
  local p i f s
  trap '' TERM INT HUP   # sinal repetido não corta o cleanup
  if [ "${ROOT:-0}" = 1 ]; then   # vazio → nada a esperar; falhou/ilegível (ls) → idem; instância ainda viva depois de 30 s → segue sem ela, nunca espera para sempre
    for p in $(ls "$GCSSH_REG" 2>/dev/null); do
      [ "$p" = "$$" ] && continue
      i=0; while kill -0 "$p" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.2; i=$((i+1)); done
    done
  fi
  for f in "$T"/lc/loaded/*.pid; do [ -e "$f" ] && kill -s TERM -- "-$(cat "$f")" 2>/dev/null; done
  for s in "$SOCK" "${SOCK}b" "${SOCK}m"; do tmux -L "$s" kill-server 2>/dev/null; done
  chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null
  [ "${ROOT:-0}" = 1 ] || rm -f "$GCSSH_REG/$$" 2>/dev/null   # a aninhada sai do registro por ÚLTIMO: a raiz só segue quando o mundo dela já não existe
}
trap cleanup EXIT
trap : PIPE; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
# TERMSAFE:END
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }
RR="$T/remote/gt-remote/bundle"; RH="$T/remote/home"; CITY=/Users/test/gt/.city

cat > "$T/bin/ssh" <<'EOF'
#!/bin/sh
# ssh falso: registra, simula falhas (FAKE_SSH_*) e roda o comando remoto aqui mesmo (sem as opções -o/-t, sem o destino)
[ -z "${FAKE_SSH_LOG:-}" ] || printf '%s\n' "ssh $*" >> "$FAKE_SSH_LOG"
[ -z "${FAKE_SSH_FAIL:-}" ] || { [ -z "${FAKE_SSH_FAIL_AFTER:-}" ] || sleep "$FAKE_SSH_FAIL_AFTER"; echo "ssh: connect to host fakehost port 22: Connection timed out" >&2; exit 255; }  # FAKE_SSH_FAIL_AFTER=N: o host fora leva N s para falhar (o ConnectTimeout de verdade)
[ -z "${FAKE_SSH_HANG:-}" ] || exec sleep 30
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -*) shift;; *) break;; esac; done
[ -z "${FAKE_SSH_FAIL_HOST:-}" ] || [ "$FAKE_SSH_FAIL_HOST" != "$1" ] || { echo "ssh: connect to host $1 port 22: Operation timed out" >&2; exit 255; }
[ -z "${FAKE_SSH_CUT_HOST:-}" ] || [ "$FAKE_SSH_CUT_HOST" != "$1" ] || FAKE_SSH_CUT=1
shift
[ -z "${FAKE_SSH_NOISE:-}" ] || echo "bashrc: bem-vindo ao servidor"
[ -z "${FAKE_SSH_DELAY:-}" ] || sleep "$FAKE_SSH_DELAY"  # ssh lento: o comando só roda depois de N s
if [ -n "${FAKE_SSH_JUNK:-}" ]; then cat >/dev/null; echo "saida sem marcadores"; exit 0; fi
[ -z "${FAKE_SSH_TIMES:-}" ] || echo "B $$ $(python3 -c 'import time;print(time.time())')" >> "$FAKE_SSH_TIMES"
if [ -n "${FAKE_SSH_CUT:-}" ]; then sh -c "$*" | grep -v '@@GC-END@@'; exit 0; fi
if [ -n "${FAKE_SSH_RAN_255:-}" ]; then sh -c "$*" >/dev/null 2>&1; echo "Connection reset by peer" >&2; exit 255; fi  # o script RODOU no host, a conexão caiu depois
if [ -n "${FAKE_SSH_ORPHAN:-}" ]; then  # script do host solto dos canais do chamador (escrever em stdout/stderr nunca falha): o sshd com ControlMaster segue drenando os pipes do filho depois da morte do cliente (ga-0k82lw)
  o=$(mktemp -d); cat > "$o/in"; sh -c "$*" < "$o/in" > "$o/out" 2> "$o/err"; rc=$?; cat "$o/out"; cat "$o/err" >&2; rm -rf "$o"; exit $rc
fi
sh -c "$*"; rc=$?
[ -z "${FAKE_SSH_AFTER_MARK:-}" ] || : > "$FAKE_SSH_AFTER_MARK"  # o comando já rodou no "host" e a resposta ainda não voltou (o teste do cache espera por este arquivo)
[ -z "${FAKE_SSH_DELAY_AFTER:-}" ] || sleep "$FAKE_SSH_DELAY_AFTER"  # resposta lenta: a lista é lida AGORA e só chega ao chamador N s depois
[ -z "${FAKE_SSH_TIMES:-}" ] || echo "E $$ $(python3 -c 'import time;print(time.time())')" >> "$FAKE_SSH_TIMES"
exit $rc
EOF
chmod +x "$T/bin/ssh"

cfg() {  # cfg CAP [TIMEOUT] [EXTRA-JSON-do-host-a]  → $T/cfg.json (host a: socket $SOCK; host b: socket ${SOCK}b, teto 1)
  jq -n --argjson cap "$1" --argjson to "${2:-25}" --argjson extra "${3:-{\}}" --arg rr "$RR" --arg rh "$RH" --arg s "$SOCK" \
    '{default_host:"a", hosts:{a:({ssh:"fakehost",cap:$cap,remote_root:$rr,remote_home:$rh,socket:$s,mini_home:"/Users/test",timeout:$to,start_timeout:$to,real_sessions_released_by:"selftest",worktree_prepare:false}+$extra),
      b:{ssh:"fakehost",cap:1,remote_root:$rr,remote_home:$rh,socket:($s+"b"),mini_home:"/Users/test",real_sessions_released_by:"selftest",worktree_prepare:false}}} | .hosts |= map_values({list_cache_s:0} + .)' > "$T/cfg.json"  # list_cache_s:0 em todos os hosts: os grupos (menos lr) esperam um ssh por list-running; quem liga o cache passa list_cache_s no EXTRA
}
pv() {  # pv ARGS... < entrada  → RC, $T/out, $T/err
  env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_LOG="$T/ssh.log" \
    "$P" "$@" >"$T/out" 2>"$T/err"; RC=$?
}
nossh() { [ ! -s "$T/ssh.log" ]; }
fresh() { : > "$T/ssh.log"; }
req() {  # req COMMAND [WORKDIR] [EXTRA-JSON] → JSON do start
  jq -n --arg c "$1" --arg w "${2:-$CITY/.gc/agents/dog}" --argjson x "${3:-{\}}" \
    '{work_dir:$w, command:$c, env:{GC_CITY:"'"$CITY"'", GC_AGENT:"dog-1", GC_DIR:($w)}} + $x'
}
GUARDF=remote-clone-guard.py
install_host() {  # o guarda e as settings do "servidor" ($RH/.claude), como o bundle os instala; o guarda é o IRMÃO do script em teste (o que o provider confere)
  local src; src="$(dirname "$P")/$GUARDF"; [ -f "$src" ] || src="$HERE/$GUARDF"
  mkdir -p "$RH/.claude/hooks"; cp "$src" "$RH/.claude/hooks/$GUARDF"
  jq -n --arg c "python3 -I $RH/.claude/hooks/$GUARDF || exit 2" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]},{matcher:"Edit|Write|MultiEdit|NotebookEdit",hooks:[{type:"command",command:$c}]}]}}' > "$RH/.claude/settings.json"
}
MSET="--settings $RR/city/settings.json"; CHOLD="claude hold /dev/null $MSET"; HOLD="sh -c cat sh $MSET"  # o comando de um host de camada `session` TEM de carregar o settings do bundle (o último --settings); HOLD é o `cat` que mantém a sessão de pé, com ele (ga-w7qwl1.2.4.4: o agente do domínio gráfico só confere o login de quem RODA o claude; CHOLD é o `claude` falso que se mantém de pé, para os testes de recusa/espera do login)
install_session() {  # a camada da SESSÃO do bundle ($RR/guard + $RR/city/settings.json), como `remote-bundle-build.py build --guard-layer session` a instala; o guarda é o IRMÃO do script em teste. NADA sob $RH/.claude
  local src; src="$(dirname "$P")/$GUARDF"; [ -f "$src" ] || src="$HERE/$GUARDF"
  mkdir -p "$RR/guard" "$RR/city"; cp "$src" "$RR/guard/$GUARDF"
  jq -n --arg c "python3 -I $RR/guard/$GUARDF || exit 2" '{disableAllHooks:false,hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]},{matcher:"Edit|Write|MultiEdit|NotebookEdit",hooks:[{type:"command",command:$c}]}]}}' > "$RR/city/settings.json"
}
count() { tmux -L "${2:-$SOCK}" list-sessions 2>/dev/null | grep -c . ; }
group() { [ -z "${GCSSH_ONLY:-}" ] || case ",$GCSSH_ONLY," in *",$1,"*) return 0;; *) return 1;; esac; }
cfg 3; install_host

g_proto() {
  fresh; pv frobnicate x </dev/null; [ $RC = 2 ] && [ ! -s "$T/out" ] && nossh; ok $? "proto: operação desconhecida sai 2, sem saída e sem ssh"
  for op in copy-to check-image watch-startup run-live; do fresh; pv $op x a b </dev/null; [ $RC = 2 ] && nossh; ok $? "proto: $op (conhecida, não suportada) sai 2 sem ssh"; done
  fresh; pv </dev/null; [ $RC = 2 ] && nossh; ok $? "proto: sem argumentos sai 2"
}

g_dry() {
  local pool="$CITY/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh --settings '{\"remoteControlAtStartup\":false}' --model sonnet --strict-mcp-config --dangerously-skip-permissions --effort xhigh --settings $CITY/.gc/settings.json --session-id 1a9a7c40-03ef-4caa-8412-df9368f6a538"
  local wpool="claude --settings '{\"remoteControlAtStartup\":false}' --model sonnet --strict-mcp-config --dangerously-skip-permissions --effort xhigh --settings $RR/city/settings.json --session-id 1a9a7c40-03ef-4caa-8412-df9368f6a538"
  local crew="claude --remote-control --model opus --dangerously-skip-permissions --effort high --settings $CITY/.gc/settings.json --session-id 77d574bf-bb7f-4ae1-be33-6f72cf73b68a"
  local wcrew="claude --remote-control --model opus --dangerously-skip-permissions --effort high --settings $RR/city/settings.json --session-id 77d574bf-bb7f-4ae1-be33-6f72cf73b68a"
  fresh; pv --dry-run start dog-1 < <(req "$pool"); local got; got=$(jq -r .command "$T/out" 2>/dev/null)
  [ $RC = 0 ] && [ "$got" = "$wpool" ]; ok $? "dry: comando do pool = o local com a cidade e o --settings reescritos (mesmos itens, mesma ordem), e o lançador do mini vira claude no host"
  has "$T/out" '--dangerously-skip-permissions' && has "$T/out" '--model sonnet' && has "$T/out" 'remoteControlAtStartup'; ok $? "dry: --dangerously-skip-permissions, --model e o --settings inline do pool presentes"
  ! echo "$got" | grep -q -- '--remote-control'; ok $? "dry: pool não ganha --remote-control que não pediu"
  fresh; pv --dry-run start dog-1 < <(req "$CITY/packs/town-deltas/assets/scripts/claude-lowprio.sh --x"); [ "$(jq -r .command "$T/out")" = "claude --x" ]; ok $? "dry: o lançador claude-lowprio.sh também vira claude no host"
  for c in "$CITY/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh.bak --x|$RR/city/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh.bak --x" \
           "$CITY/packs/outro/assets/scripts/claude-ctxcap-ab.sh --x|$RR/city/packs/outro/assets/scripts/claude-ctxcap-ab.sh --x" \
           "env X=1 $CITY/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh --x|env X=1 $RR/city/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh --x"; do
    fresh; pv --dry-run start dog-1 < <(req "${c%%|*}"); [ "$(jq -r .command "$T/out")" = "${c##*|}" ]; ok $? "dry: parecido com o lançador, mas não é: fica como veio (${c%%|*})"
  done
  fresh; pv --dry-run start thies-wa < <(req "$crew"); got=$(jq -r .command "$T/out")
  [ "$got" = "$wcrew" ] && echo "$got" | grep -q -- '--remote-control'; ok $? "dry: sessão com --remote-control leva --remote-control"
  echo "$got" | grep -q -- "--settings $RR/city/settings.json"; ok $? "dry: --settings aponta para o arquivo que o bundle instala ($RR/city/settings.json)"
  ! grep -q '/Users/' "$T/out"; ok $? "dry: nenhum /Users/ no que sairia para o host"
  nossh; ok $? "dry: não conectou"
  pv --dry-run start dog-1 < <(req "claude --x" "$CITY/.gc/agents/dog" '{"prompt_suffix":"'"'"'olá mundo'"'"'","prompt_flag":"--prompt"}')
  [ "$(jq -r .command "$T/out")" = "claude --x --prompt 'olá mundo'" ]; ok $? "dry: prompt_flag + prompt_suffix entram depois do comando, como no tmux local"
  pv --dry-run start dog-1 < <(req "claude --x" "$CITY/.gc/agents/dog" '{"prompt_suffix":"'"'"'olá'"'"'"}')
  [ "$(jq -r .command "$T/out")" = "claude --x 'olá'" ]; ok $? "dry: prompt_suffix sem flag entra como argumento posicional"
  pv --dry-run start dog-1 < <(req "claude" "$CITY/.gc/agents/dog" '{"env":{"GC_CITY":"'"$CITY"'","GC_DIR":"'"$CITY"'/.gc/agents/dog","GC_HOME":"/Users/test/.gc","GC_INSTANCE_TOKEN":"segredo","PATH":"/x","ANTHROPIC_API_KEY":"k","LANG":"C","pre_start":"x"},"pre_start":["mkdir /x"],"copy_files":[{"src":"/a","rel_dst":"b"}]}')
  [ "$(jq -r .env.GC_CITY "$T/out")" = "$RR/city" ] && [ "$(jq -r .env.GC_DIR "$T/out")" = "$RR/city/.gc/agents/dog" ] && [ "$(jq -r .env.GC_HOME "$T/out")" = "$RH/.gc" ]; ok $? "dry: env GC_CITY/GC_DIR/GC_HOME reescritos para o host"
  [ "$(jq -r '.env | has("GC_INSTANCE_TOKEN") or has("PATH") or has("ANTHROPIC_API_KEY")' "$T/out")" = false ] && [ "$(jq -r .env.LANG "$T/out")" = C ]; ok $? "dry: token, PATH e chave de API NÃO vão; LANG vai"
  [ "$(jq -r '.env_dropped | join(",")' "$T/out")" = "ANTHROPIC_API_KEY,GC_INSTANCE_TOKEN,PATH,pre_start" ]; ok $? "dry: o que foi descartado vem listado (só os nomes)"
  [ "$(jq -r '.ignored | join(",")' "$T/out")" = "pre_start,copy_files" ]; ok $? "dry: campos que o provider não executa vêm listados como ignored"
  ! grep -q segredo "$T/out"; ok $? "dry: o valor do token não aparece na saída"
  cfg 3 25 '{"env_allow":["GC_INSTANCE_TOKEN"]}'; pv --dry-run start dog-1 < <(req "claude" | jq '.env.GC_INSTANCE_TOKEN="t0k"')
  [ "$(jq -r .env.GC_INSTANCE_TOKEN "$T/out")" = t0k ]; ok $? "dry: env_allow na config traz o token de volta (decisão explícita, não padrão)"
  cfg 3
  pv --dry-run start remote-e2e-1 < <(req claude); [ "$(jq -r .session_kind "$T/out")" = teste ]; ok $? "dry: remote-e2e-1 é sessão de teste"
  pv --dry-run start dog-1 < <(req claude); [ "$(jq -r .session_kind "$T/out")" = real ]; ok $? "dry: dog-1 é sessão real"
  # o dry-run diz o que o start de verdade faria com a recusa de política: sessão real sem liberação NÃO pode parecer que abriria (gate ga-iczduy)
  pv --dry-run start dog-1 < <(req claude); [ "$(jq -r .would_refuse "$T/out")" = null ]; ok $? "dry: sessão real liberada → would_refuse null"
  jq 'del(.hosts.a.real_sessions_released_by)' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"
  pv --dry-run start dog-1 < <(req claude); [ $RC = 0 ] && jq -e '.would_refuse | strings | test("real_sessions_released_by")' "$T/out" >/dev/null; ok $? "dry: sessão real SEM liberação → would_refuse diz a chave que falta (rc=$RC)"
  pv --dry-run start remote-e2e-1 < <(req claude); [ "$(jq -r .would_refuse "$T/out")" = null ]; ok $? "dry: sessão de teste sem liberação → would_refuse null (ela abre)"
  pv start dog-1 < <(req claude); [ $RC = 1 ]; ok $? "dry: (controle) o start de verdade dessa mesma sessão recusa (rc=$RC)"; cfg 3
}

g_live() {
  local op real r1
  cfg 3; mkdir -p "$RH"; fresh
  pv start live-1 < <(req "cat"); ok $RC "live: start abre a sessão (rc=$RC $(head -c 200 "$T/err"))"
  pv is-running live-1 </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "live: is-running true"
  pv list-running live </dev/null; [ "$(cat "$T/out")" = live-1 ]; ok $? "live: list-running por prefixo lista a sessão"
  pv list-running outro </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ]; ok $? "live: list-running com outro prefixo não lista"
  pv nudge live-1 < <(printf 'ola mundo'); ok $RC "live: nudge rc 0"; sleep 0.5
  pv peek live-1 20 </dev/null; has "$T/out" 'ola mundo'; ok $? "live: peek mostra o que o nudge digitou"
  pv send-keys live-1 x y z </dev/null; sleep 0.3; pv peek live-1 20 </dev/null; has "$T/out" 'xyz'; ok $? "live: send-keys envia cada tecla"
  pv process-alive live-1 < <(printf 'cat\n'); [ "$(cat "$T/out")" = true ]; ok $? "live: process-alive cat → true"
  pv process-alive live-1 < <(printf 'nao-existe-xyz\n'); [ "$(cat "$T/out")" = false ]; ok $? "live: process-alive de processo que não roda → false"
  pv get-last-activity live-1 </dev/null; grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$T/out"; ok $? "live: get-last-activity em RFC3339"
  # ga-2hd02v.11: saída SEM input tem de contar como atividade (session_activity só anda com input; o engine dormia a sessão no meio do trabalho)
  pv start live-out < <(req "sh -c 'sleep 3; echo saida-sem-input; exec cat'"); t0=$(date +%s); sleep 4.5
  pv get-last-activity live-out </dev/null; la=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$(cat "$T/out")" +%s 2>/dev/null || date -u -d "$(cat "$T/out")" +%s 2>/dev/null)
  [ -n "$la" ] && [ "$la" -ge $((t0 + 2)) ]; ok $? "live: get-last-activity anda com a SAÍDA da sessão, sem input (t0=$t0 la=${la:-?})"
  pv stop live-out </dev/null
  pv clear-scrollback live-1 </dev/null; ok $RC "live: clear-scrollback rc 0"
  pv start live-int < <(req "sh -c 'trap \"echo GOT-INT\" INT; while :; do sleep 0.2; done'"); pv interrupt live-int </dev/null; sleep 0.5; pv peek live-int 20 </dev/null
  has "$T/out" 'GOT-INT'; ok $? "live: interrupt chega à sessão (Ctrl-C)"
  pv stop live-int </dev/null; pv stop live-1 </dev/null; ok $RC "live: stop rc 0"
  pv is-running live-1 </dev/null; [ "$(cat "$T/out")" = false ]; ok $? "live: depois do stop, is-running false"
  pv list-running live </dev/null; [ ! -s "$T/out" ]; ok $? "live: depois do stop, fora do list-running"
  pv stop live-1 </dev/null; [ $RC = 0 ]; ok $? "live: stop de sessão que não existe é idempotente"
  pv stop nunca-existiu </dev/null; [ $RC = 0 ]; ok $? "live: stop de nome desconhecido rc 0"
  for op in interrupt clear-scrollback get-last-activity; do pv $op nunca-existiu </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ]; ok $? "live: $op de sessão que não existe: rc 0 e nada na saída (melhor esforço, como manda o contrato do exec)"; done
  pv nudge nunca-existiu < <(printf x); [ $RC = 0 ]; ok $? "live: nudge de sessão que não existe: rc 0 (melhor esforço)"
  pv send-keys nunca-existiu k </dev/null; [ $RC = 0 ]; ok $? "live: send-keys de sessão que não existe: rc 0 (melhor esforço)"
  pv start live-env < <(req "sh -c 'pwd > $T/pwd.out; echo \"\$GC_AGENT:\${GC_INSTANCE_TOKEN:-sem}\" > $T/env.out; exec cat'" | jq '.env.GC_INSTANCE_TOKEN="x"')
  [ "$(cat "$T/pwd.out" 2>/dev/null)" = "$(cd "$RR/city/.gc/agents/dog" && pwd -P)" ]; ok $? "live: a sessão roda no work_dir reescrito (e ele foi criado)"
  [ "$(cat "$T/env.out" 2>/dev/null)" = "dog-1:sem" ]; ok $? "live: env chega (GC_AGENT) e o token não"
  ls "$RR/run" 2>/dev/null | grep -q '\.sh$'; [ $? != 0 ]; ok $? "live: o lançador se apagou ao rodar (prompt/env não ficam em disco)"
  pv stop live-env </dev/null
  local prompt; prompt=$(python3 -c "
import sys
sys.stdout.write('linha1 \$(touch $T/PWNED) \`touch $T/PWNED2\` \'aspas\' \"dq\"\nlinha2 $CITY/x\n' + 'abc ' * 10000)")
  local want="${prompt//$CITY/$RR/city}"
  pv start live-pr < <(req "sh -c 'printf %s \"\$1\" > $T/prompt.out; exec cat' sh" "$CITY/.gc/agents/dog" "$(jq -n --arg s "$(python3 -c "import shlex,sys;print(shlex.quote(sys.argv[1]))" "$prompt")" '{prompt_suffix:$s}')")
  [ "$(cat "$T/prompt.out" 2>/dev/null)" = "$want" ]; ok $? "live: prompt de 40 KB com aspas, \$() e crase chega íntegro (e com o caminho da cidade reescrito)"
  [ ! -e "$T/PWNED" ] && [ ! -e "$T/PWNED2" ]; ok $? "live: nada do prompt foi executado"
  pv stop live-pr </dev/null
  pv start live-nf < <(req "nao-existe-xyz --x"); [ $RC = 1 ] && has "$T/err" 'comando não encontrado'; ok $? "live: comando que não existe → start falha dizendo qual"
  pv is-running live-nf </dev/null; [ "$(cat "$T/out")" = false ]; ok $? "live: ...e não deixa sessão"
  pv start live-die < <(req "sh -c 'exit 3'"); [ $RC = 1 ] && has "$T/err" 'saiu com 3'; ok $? "live: comando que morre logo → start falha com o código de saída"
  pv start pfx-ab < <(req "cat"); pv start pfx-a < <(req "cat"); ok $RC "live: nome EXATO: pfx-a abre com pfx-ab já aberto (não é 'already exists' por prefixo; rc=$RC)"; pv stop pfx-a </dev/null
  pv is-running pfx-ab </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "live: nome EXATO: parar pfx-a não toca em pfx-ab"
  pv is-running pfx-a </dev/null; [ "$(cat "$T/out")" = false ]; ok $? "live: nome EXATO: is-running pfx-a não casa pfx-ab por prefixo"
  pv stop pfx-a </dev/null; pv is-running pfx-ab </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "live: nome EXATO: stop de pfx-a que já não existe NÃO derruba pfx-ab (o tmux casaria por prefixo)"
  pv stop pfx-ab </dev/null
  # stop só diz que parou se a sessão sumiu: um tmux que não derruba (um falso na frente do verdadeiro no PATH do "host") é erro
  real=$(command -v tmux); mkdir -p "$T/home/.local/bin"
  printf '#!/bin/sh\nfor a in "$@"; do case "$a" in kill-session|list-panes) exit 1;; esac; done\nexec %s "$@"\n' "$real" > "$T/home/.local/bin/tmux"; chmod +x "$T/home/.local/bin/tmux"
  pv start live-st < <(req "cat"); pv stop live-st </dev/null; r1=$RC
  [ $r1 = 1 ] && has "$T/err" 'continua aberta' && [ "$(count)" = 1 ]; ok $? "live: stop de uma sessão que o tmux não derruba é ERRO e a sessão segue lá, não 'parou' (rc=$r1)"
  rm -f "$T/home/.local/bin/tmux"; pv stop live-st </dev/null; [ $RC = 0 ] && [ "$(count)" = 0 ]; ok $? "live: ...e com o tmux de verdade o mesmo stop derruba"
}

g_cap() {
  cfg 2; fresh
  pv start c-1 < <(req cat); pv start c-2 < <(req cat); pv start c-3 < <(req cat)
  [ $RC = 1 ] && has "$T/err" 'teto' && has "$T/err" 'host a'; ok $? "cap: com teto 2, a 3ª sessão NÃO abre e o erro diz o teto (rc=$RC)"
  [ "$(count)" = 2 ]; ok $? "cap: o host tem exatamente 2 sessões"
  pv start c-1 < <(req cat); [ $RC = 1 ] && has "$T/err" 'already exists'; ok $? "cap: nome que já existe → 'already exists' (vira ErrSessionExists no engine)"
  pv stop c-1 </dev/null; pv start c-3 < <(req cat); ok $RC "cap: parar libera a vaga"
  GC_SSH_HOST=b pv start b-1 < <(req cat); [ $RC = 0 ]; ok $? "cap: o teto é POR host — o host b conta à parte (rc=$RC)"
  GC_SSH_HOST=b pv start b-2 < <(req cat); [ $RC = 1 ] && has "$T/err" 'teto'; ok $? "cap: host b com teto 1 recusa a 2ª"
  [ "$(count)" = 2 ] && [ "$(count x "${SOCK}b")" = 1 ]; ok $? "cap: contagens separadas (a=2, b=1)"
  for s in c-2 c-3; do pv stop $s </dev/null; done; GC_SSH_HOST=b pv stop b-1 </dev/null
  cfg 2; rm -f "$T/times"; : > "$T/times"
  for i in 1 2 3 4; do (FAKE_SSH_TIMES="$T/times" env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_TIMES="$T/times" "$P" start par-$i < <(req cat) >/dev/null 2>&1; echo $? >> "$T/par.rc") & done; wait
  [ "$(count)" = 2 ] && [ "$(grep -c '^0$' "$T/par.rc")" = 2 ]; ok $? "cap: 4 starts em paralelo com teto 2 abrem exatamente 2 (abriu $(count))"
  python3 - "$T/times" <<'EOF'
import sys
ev = sorted((float(l.split()[2]), l.split()[0]) for l in open(sys.argv[1]) if len(l.split()) == 3)
depth = peak = 0
for _, k in ev:
    depth += 1 if k == "B" else -1
    peak = max(peak, depth)
sys.exit(0 if peak == 1 else 1)
EOF
  ok $? "cap: as execuções remotas dos starts não se sobrepõem (flock no mini)"
  for i in 1 2 3 4; do pv stop par-$i </dev/null; done
}

g_down() {
  cfg 3; fresh
  FAKE_SSH_FAIL=1 pv start d-1 < <(req cat); [ $RC = 1 ] && has "$T/err" 'host a' && has "$T/err" 'Connection timed out'; ok $? "down: ssh fora do ar → start recusa e a mensagem diz o host e o motivo (rc=$RC)"
  FAKE_SSH_FAIL=1 pv list-running d </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "down: list-running com ssh fora é ERRO, não lista vazia"
  FAKE_SSH_FAIL=1 pv is-running d-1 </dev/null; [ $RC = 1 ]; ok $? "down: is-running com ssh fora é erro"
  FAKE_SSH_FAIL=1 pv stop d-1 </dev/null; [ $RC = 1 ]; ok $? "down: stop com ssh fora é erro (não finge ter parado)"
  has "$T/state/a/session-ssh.log" 'start d-1 FALHOU'; ok $? "down: o erro fica registrado em <estado>/session-ssh.log"
  [ "$(count)" = 0 ] && [ ! -e "$RR/run/d-1.sh" ]; ok $? "down: nada pela metade (sem sessão, sem lançador)"
  FAKE_SSH_FAIL=1 pv set-meta d-1 k < <(printf v) && FAKE_SSH_FAIL=1 pv get-meta d-1 k </dev/null; [ "$(cat "$T/out")" = v ]; ok $? "down: meta (no mini) segue funcionando com o servidor fora"
  cfg 3 2; FAKE_SSH_HANG=1 pv start d-2 < <(req cat); [ $RC = 1 ] && has "$T/err" 'não respondeu'; ok $? "down: ssh mudo → start desiste no prazo e diz que o host não respondeu"
  cfg 3; FAKE_SSH_JUNK=1 pv is-running d-1 </dev/null; [ $RC = 1 ] && has "$T/err" 'sem marcadores'; ok $? "down: resposta sem marcadores é erro (não vira 'false')"
  FAKE_SSH_CUT=1 pv list-running d </dev/null; [ $RC = 1 ] && has "$T/err" 'sem marcadores'; ok $? "down: resposta cortada (sem o marcador de fim) é erro"
  pv start d-3 < <(req cat); FAKE_SSH_NOISE=1 pv is-running d-3 </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "down: ruído de .bashrc antes da resposta não vira dado"
  pv stop d-3 </dev/null
  pv list-running d </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ]; ok $? "down: com o ssh de volta, a lista está limpa"
}

g_meta() {
  cfg 3
  pv set-meta m-1 chave.um < <(printf 'valor 1'); ok $RC "meta: set-meta"
  pv get-meta m-1 chave.um </dev/null; [ "$(cat "$T/out")" = 'valor 1' ]; ok $? "meta: get-meta devolve o valor"
  pv get-meta m-1 outra </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ]; ok $? "meta: chave ausente = vazio, rc 0"
  pv remove-meta m-1 chave.um </dev/null; pv get-meta m-1 chave.um </dev/null; [ ! -s "$T/out" ]; ok $? "meta: remove-meta"
  pv get-meta m-1 '../x' </dev/null; [ $RC = 1 ]; ok $? "meta: chave com '..' ou '/' recusa"
  pv set-meta m-2 k < <(printf 'v'); pv stop m-2 </dev/null; pv get-meta m-2 k </dev/null; [ ! -s "$T/out" ]; ok $? "meta: stop limpa o meta da sessão"
  pv set-meta m-3 k < <(printf 'SEGREDO-DO-META'); ! grep -rq 'SEGREDO-DO-META' "$T/remote" 2>/dev/null; ok $? "meta: o valor fica no mini, não no 'servidor'"
}

idreq() {  # idreq COMANDO ID TOKEN ÉPOCA → JSON do start com a identidade que o motor passa no env (texto vazio = o motor não a passa)
  req "$1" | jq --arg id "$2" --arg tk "$3" --arg ep "$4" '(if $id != "" then .env.GC_SESSION_ID=$id else . end) | (if $tk != "" then .env.GC_INSTANCE_TOKEN=$tk else . end) | (if $ep != "" then .env.GC_RUNTIME_EPOCH=$ep else . end)'
}
idmeta() { pv get-meta "$1" "$2" </dev/null; cat "$T/out"; }  # idmeta SESSÃO CHAVE → o que o get-meta devolve (nada = vazio)

g_ident() {  # ga-lghlwgc: o motor lê o runtime remoto pelo get-meta (GC_SESSION_ID, GC_INSTANCE_TOKEN); sem identidade ele reverte o create pendente como «de outra sessão» e a sessão vira órfã
  local i mdir="$T/state/a/meta"
  cfg 3; fresh
  pv start id-1 < <(idreq cat ga-wisp-id1 tok-id1 2); ok $RC "ident: start com identidade no env abre (rc=$RC $(head -c 200 "$T/err"))"
  [ "$(idmeta id-1 GC_SESSION_ID)" = ga-wisp-id1 ]; ok $? "ident: get-meta GC_SESSION_ID devolve o id da sessão que o start recebeu"
  [ "$(idmeta id-1 GC_INSTANCE_TOKEN)" = tok-id1 ]; ok $? "ident: get-meta GC_INSTANCE_TOKEN devolve o token do start"
  [ "$(idmeta id-1 GC_RUNTIME_EPOCH)" = 2 ]; ok $? "ident: get-meta GC_RUNTIME_EPOCH devolve a época do start"
  # a identidade já está no mini quando o processo da sessão nasce: o motor pode ver a sessão viva antes de o start voltar, e é nesse instante que ele reverte o create
  pv start id-2 < <(idreq "sh -c 'cat $mdir/id-2/GC_SESSION_ID > $T/idseen.out 2>&1; echo \"\${GC_INSTANCE_TOKEN:-sem}\" > $T/idenv.out; exec cat'" ga-wisp-id2 tok-id2 3)
  for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/idseen.out" ] && break; sleep 0.3; done
  [ "$(cat "$T/idseen.out" 2>/dev/null)" = ga-wisp-id2 ]; ok $? "ident: a identidade já estava gravada quando o 1º comando da sessão rodou (viu: $(head -c 80 "$T/idseen.out" 2>/dev/null))"
  [ "$(cat "$T/idenv.out" 2>/dev/null)" = sem ]; ok $? "ident: o token continua FORA do env da sessão (o filtro de segredo não mudou)"
  pv start id-3 < <(idreq cat "" "" ""); ok $RC "ident: start sem identidade no env abre"
  [ -z "$(idmeta id-3 GC_SESSION_ID)$(idmeta id-3 GC_INSTANCE_TOKEN)$(idmeta id-3 GC_RUNTIME_EPOCH)" ]; ok $? "ident: sem identidade no env o provider não inventa nenhuma (o get-meta segue vazio)"
  pv start id-1 < <(idreq cat ga-wisp-outra tok-outra 9); [ $RC = 1 ] && has "$T/err" 'already exists'; ok $? "ident: nome que já existe recusa (rc=$RC)"
  [ "$(idmeta id-1 GC_SESSION_ID)" = ga-wisp-id1 ] && [ "$(idmeta id-1 GC_INSTANCE_TOKEN)" = tok-id1 ]; ok $? "ident: o start recusado NÃO troca a identidade da sessão que já roda"
  pv start id-cap < <(idreq cat ga-wisp-cap tok-cap 1); [ $RC = 1 ] && has "$T/err" 'teto'; ok $? "ident: start recusado pelo teto do host (rc=$RC)"
  [ -z "$(idmeta id-cap GC_SESSION_ID)$(idmeta id-cap GC_INSTANCE_TOKEN)$(idmeta id-cap GC_RUNTIME_EPOCH)" ]; ok $? "ident: o start recusado pelo teto não deixa identidade"
  pv stop id-2 </dev/null; pv stop id-3 </dev/null
  pv start id-nf < <(idreq "nao-existe-xyz --x" ga-wisp-nf tok-nf 1); [ $RC = 1 ] && has "$T/err" 'comando não encontrado'; ok $? "ident: comando que não existe → o start falha (rc=$RC)"
  [ -z "$(idmeta id-nf GC_SESSION_ID)$(idmeta id-nf GC_INSTANCE_TOKEN)$(idmeta id-nf GC_RUNTIME_EPOCH)" ]; ok $? "ident: o start que falha na abertura apaga a identidade que gravou (não sobra identidade de runtime que não existe)"
  pv start id-bad < <(idreq cat "ga wisp" 'tok;touch x' 4); ok $RC "ident: start com identidade torta abre"
  [ -z "$(idmeta id-bad GC_SESSION_ID)$(idmeta id-bad GC_INSTANCE_TOKEN)" ] && [ "$(idmeta id-bad GC_RUNTIME_EPOCH)" = 4 ]; ok $? "ident: valor com espaço ou ';' não é gravado; o valor limpo da mesma chamada é"
  pv stop id-bad </dev/null
  pv start id-r < <(idreq cat ga-wisp-r tok-A 1); tmux -L "$SOCK" kill-session -t "=id-r" 2>/dev/null; pv start id-r < <(idreq cat ga-wisp-r tok-B 2)
  [ "$(idmeta id-r GC_INSTANCE_TOKEN)" = tok-B ] && [ "$(idmeta id-r GC_RUNTIME_EPOCH)" = 2 ]; ok $? "ident: sessão de mesmo nome que recomeça (a tmux caiu sem stop) leva a identidade NOVA"
  mkdir -p "$mdir"; : > "$mdir/id-ro"  # a pasta de meta da sessão não pode ser criada: já existe um ARQUIVO com o nome dela
  pv start id-ro < <(idreq cat ga-wisp-ro tok-ro 1); ok $RC "ident: meta que não dá para gravar NÃO derruba o start (rc=$RC $(head -c 200 "$T/err"))"
  has "$T/state/a/session-ssh.log" 'gravei GC_SESSION_ID'; ok $? "ident: ...e o motivo fica no session-ssh.log"
  rm -f "$mdir/id-ro"; pv stop id-ro </dev/null
  pv stop id-r </dev/null; pv stop id-1 </dev/null
  [ -z "$(idmeta id-1 GC_SESSION_ID)$(idmeta id-1 GC_INSTANCE_TOKEN)$(idmeta id-1 GC_RUNTIME_EPOCH)" ]; ok $? "ident: stop apaga a identidade (o get-meta volta a vazio)"
}

g_conf() {
  local good; cfg 3; good=$(cat "$T/cfg.json")
  rm -f "$T/cfg.json"; fresh; pv is-running x </dev/null; [ $RC = 1 ] && has "$T/err" 'sem configuração' && nossh; ok $? "conf: config ausente → exit 1 dizendo onde procurou, sem ssh"
  echo "$good" | jq 'del(.hosts.a.cap)' > "$T/cfg.json"; fresh; pv is-running x </dev/null; [ $RC = 1 ] && has "$T/err" "'cap'" && nossh; ok $? "conf: sem cap não abre nem consulta (não há teto padrão)"
  echo "$good" | jq '.hosts.a.cap=0' > "$T/cfg.json"; pv start c-0 < <(req cat); [ $RC = 1 ] && has "$T/err" "'cap'"; ok $? "conf: cap 0 recusa"
  echo "$good" | jq '.hosts.a.cap="3"' > "$T/cfg.json"; pv is-running x </dev/null; [ $RC = 1 ]; ok $? "conf: cap como texto recusa"
  echo "$good" | jq '.hosts.a.ssh="-oProxyCommand=x"' > "$T/cfg.json"; fresh; pv is-running x </dev/null; [ $RC = 1 ] && nossh; ok $? "conf: destino ssh começando com '-' recusa (injeção de opção)"
  echo "$good" | jq '.hosts.a.remote_root="/home/a b"' > "$T/cfg.json"; fresh; pv is-running x </dev/null; [ $RC = 1 ] && nossh; ok $? "conf: raiz remota com espaço recusa"
  echo "$good" > "$T/cfg.json"; GC_SSH_HOST=nao-existe pv is-running x </dev/null; [ $RC = 1 ] && has "$T/err" 'nao-existe'; ok $? "conf: host desconhecido recusa dizendo o nome"
  for bad in 'a;b' 'a b' '../x' '' 'a$(x)'; do fresh; pv is-running "$bad" </dev/null; [ $RC = 1 ] && nossh; ok $? "conf: nome de sessão inválido '$bad' recusa sem ssh"; done
}

g_guard() {
  cfg 3; fresh
  pv start g-1 < <(req "/Users/outro/bin/x --y"); [ $RC = 1 ] && has "$T/err" 'caminho do mini' && nossh; ok $? "guard: caminho do mini no comando recusa, sem ssh (rc=$RC)"
  pv start g-2 < <(req "claude" "/Users/outro/trab"); [ $RC = 1 ] && has "$T/err" 'work_dir' && nossh; ok $? "guard: work_dir fora das regras com /Users/ recusa"
  pv start g-3 < <(req "claude" | jq '.env.GC_X="/Users/outro/x"'); [ $RC = 1 ] && has "$T/err" 'env GC_X' && nossh; ok $? "guard: env com caminho do mini recusa"
  pv --dry-run start g-4 < <(req "claude" | jq '.env.GC_X="/Users/test/gt/.city/x"'); [ $RC = 0 ]; ok $? "guard: caminho que as regras sabem reescrever NÃO é recusado"
  [ "$(count)" = 0 ]; ok $? "guard: nenhuma sessão aberta"
}

g_terr() {  # o tmux do host responde mas não consegue olhar (socket sem permissão): "não sei" não vira "false", "lista vazia" nem "tem vaga"
  [ "$(id -u)" != 0 ] || { echo "skip terr: root ignora chmod"; return 0; }
  cfg 2; fresh; local sd="$TMUX_TMPDIR/tmux-$(id -u)" r1 op
  pv start te-1 < <(req cat); ok $RC "terr: (preparo) uma sessão aberta (rc=$RC)"
  chmod 000 "$sd"
  pv is-running te-1 </dev/null; r1=$RC; [ $r1 = 1 ] && [ ! -s "$T/out" ] && has "$T/err" 'Permission denied'; ok $? "terr: is-running com tmux sem acesso é ERRO dizendo o motivo, não 'false' (rc=$r1)"
  pv list-running te </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "terr: list-running com tmux sem acesso é erro, não lista vazia"
  pv process-alive te-1 < <(printf 'cat\n'); [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "terr: process-alive com tmux sem acesso é erro, não 'false'"
  pv start te-2 < <(req cat); [ $RC = 1 ] && has "$T/err" 'Permission denied'; ok $? "terr: start com tmux sem acesso recusa dizendo o motivo (não conta 0 sessões)"
  for op in interrupt clear-scrollback get-last-activity; do pv $op te-1 </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "terr: $op com tmux sem acesso é erro (não finge ter feito)"; done
  pv nudge te-1 < <(printf x); [ $RC = 1 ]; ok $? "terr: nudge com tmux sem acesso é erro (não finge ter entregue)"
  pv send-keys te-1 k </dev/null; [ $RC = 1 ]; ok $? "terr: send-keys com tmux sem acesso é erro"
  pv peek te-1 5 </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "terr: peek com tmux sem acesso é erro, não tela vazia"
  pv stop te-1 </dev/null; [ $RC = 1 ]; ok $? "terr: stop com tmux sem acesso é erro (não finge ter parado)"
  chmod 700 "$sd"
  [ "$(count)" = 1 ]; ok $? "terr: ...e nada foi aberto (só a sessão de antes)"
  pv is-running te-1 </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "terr: com o acesso de volta, is-running volta a dizer true"
  pv stop te-1 </dev/null
}


# ---------- mbp: o MBP como host (ga-w7qwl1) — regra de presença no start, host pelo nome da sessão, vigia de prioridade, eventos ----------
cfgm() {  # cfgm [EXTRA-JSON-do-host-m]  → $T/cfg.json com a (padrão, sem regra), m (o "MBP": presença, PATH extra, dorme) e h (home em /Users, só dry-run)
  mkdir -p "$T/extra" "$T/lib"
  jq -n --argjson extra "${1:-{\}}" --arg rr "$RR" --arg rh "$RH" --arg s "$SOCK" --arg chk "$T/bin/fake-check" --arg lib "$T/lib/presence.sh" --arg ex "$T/extra" --arg sb "$T/shim-bin" --arg cl "$T/claude" \
    '{default_host:"a", hosts:{a:{ssh:"fakehost",cap:3,remote_root:$rr,remote_home:$rh,socket:$s,mini_home:"/Users/test",real_sessions_released_by:"selftest",worktree_prepare:false},
      m:({ssh:"fakembp",cap:2,remote_root:$rr,remote_home:$rh,socket:($s+"m"),mini_home:"/Users/test",presence_gate:true,sleeps:true,watch_s:1,
         gate_cmd:[$chk],presence_lib:$lib,path_extra:[$ex],session_env:{path:[$sb,"/usr/bin","/bin"],claude:$cl},gui_agent:true,real_sessions_released_by:"selftest"}+$extra),
      h:{ssh:"fakehost",cap:1,remote_root:"/Users/athos/gt-remote/bundle",remote_home:"/Users/athos",socket:($s+"h"),mini_home:"/Users/test",real_sessions_released_by:"selftest",worktree_prepare:false}}} | .hosts |= map_values({list_cache_s:0} + .)' > "$T/cfg.json"
}
setup_mbp() {
  mkdir -p "$T/lib" "$T/extra"
  cat > "$T/bin/fake-check" <<EOF
#!/bin/sh
# falso do \`mbp-run.sh --check\`: a resposta vem do arquivo $T/chk.mode
case "\$(cat "$T/chk.mode" 2>/dev/null)" in
  livre)    printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=%s\n' "\${SLOT:-3}"; exit 0 ;;
  slot1)    printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=1\n'; exit 0 ;;
  # ga-ixr6fh4: a linha mem_free_pct do --check (o memory_pressure do MBP): número, vazia, texto, acima de 100, negativa, decimal, dígitos não ASCII, com zeros demais
  livremem)     printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=52\n'; exit 0 ;;
  livremem0)    printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=\n'; exit 0 ;;
  livrememx)    printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=abc\n'; exit 0 ;;
  livremem101)  printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=101\n'; exit 0 ;;
  livrememneg)  printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=-5\n'; exit 0 ;;
  livrememdec)  printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=52.5\n'; exit 0 ;;
  livrememuni)  printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=٥٢\n'; exit 0 ;;
  livrememlong) printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=0052\n'; exit 0 ;;
  livremem100)  printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=100\n'; exit 0 ;;
  livremem0pct) printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\nmem_free_pct=0\n'; exit 0 ;;
  uso)      printf 'presence=uso\npresence_why=input_recente\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\n'; exit 0 ;;
  pausado)  printf 'presence=livre\npaused=1\npaused_local=0\noffload_flag=on\nslot_cap=3\n'; exit 99 ;;
  semsaude) printf 'presence=livre\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\n'; exit 98 ;;
  pausalocal) printf 'presence=livre\npaused=0\npaused_local=1\noffload_flag=on\nslot_cap=3\n'; exit 0 ;;
  flagoff)  printf 'presence=livre\npaused=0\npaused_local=0\noffload_flag=off\nslot_cap=3\n'; exit 0 ;;
  semcap)   printf 'presence=livre\npaused=0\npaused_local=0\noffload_flag=on\n'; exit 0 ;;
  cap0)     printf 'presence=livre\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=0\n'; exit 0 ;;
  sempresenca) printf 'paused=0\npaused_local=0\noffload_flag=on\nslot_cap=3\n'; exit 0 ;;
  lixo)     echo banana; exit 0 ;;
  *)        exit 0 ;;   # vazio: saiu 0 sem dizer nada
esac
EOF
  chmod +x "$T/bin/fake-check"
  # biblioteca de presença falsa (o modo vem de $T/pres.mode, a pausa de $T/pres.pause): as mesmas variáveis da mbp-presence.sh de verdade
  printf 'presence_eval() { PR_MODE=$(cat "%s/pres.mode" 2>/dev/null || echo uso); PR_PAUSED=0; [ -e "%s/pres.pause" ] && PR_PAUSED=1; return 0; }\n' "$T" "$T" > "$T/lib/presence.sh"
  echo livre > "$T/pres.mode"; rm -f "$T/pres.pause"
  zdot_put "$T/shim-bin:/usr/bin:/bin"; install_session
  setup_gui
}
# ---- o domínio gráfico falso (ga-w7qwl1.1.8): tudo em $T/extra, que é o path_extra do host m (vem ANTES do PATH do sistema) ----
# launchctl: `print gui/<uid>` = a lista de serviços (rc 112 sem o domínio), `print gui/<uid>/<label>` (113 = ausente), `bootstrap` LANÇA o ProgramArguments do plist num grupo de processos próprio e com ambiente limpo
# (como o launchd: sem PATH do usuário, FAKE_LAUNCHD=1 marca "nasceu no gui"; só o TMUX_TMPDIR passa, para o tmux de teste cair na pasta de teste), `bootout` mata o grupo e esquece o label.
# lc.mode: stuck (bootout não remove), printfail (print do label dá rc 1: "não sei"), nogui (sem o domínio), bootfail (bootstrap falha).
setup_gui() {
  mkdir -p "$T/extra"; local py rt; py=$(command -v python3); rt=$(command -v tmux)
  cat > "$T/extra/launchctl" <<'EOF'
#!/bin/sh
LC=@T@/lc; MODE=$(cat @T@/lc.mode 2>/dev/null); CD=$(cat @T@/lc.cfgdir 2>/dev/null)
printf '%s\n' "launchctl $*" >> @T@/lc.log
case "$1" in
print)
  case "$2" in
    gui/*/*) [ "$MODE" != nogui ] || exit 112; [ "$MODE" != printfail ] || exit 1; [ -e "$LC/loaded/${2#gui/*/}" ] || exit 113; exit 0;;
    gui/*) { [ "$MODE" != nogui ] && [ -d "$LC/gui" ]; } || { echo "Bad request." >&2; exit 112; }
      printf 'gui/501 = {\n\ttype = login\n\tservices = {\n'
      for f in "$LC"/loaded/*; do case "$f" in *.pid) continue;; esac; [ -e "$f" ] || continue; printf '\t\t%6s  0  \t%s\n' "$(cat "$f.pid" 2>/dev/null || echo -)" "$(basename "$f")"; done
      printf '\t}\n\tdisabled services = {\n\t\t"com.gascity.remote-session.decoy" => disabled\n\t}\n}\n'; exit 0;;
  esac;;
bootstrap)
  [ "$MODE" != bootfail ] || { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
  { [ "$MODE" != nogui ] && [ -d "$LC/gui" ]; } || exit 112
  [ -f "$3" ] || { echo "Bootstrap failed: 2: No such file or directory" >&2; exit 2; }
  json=$(@PY@ -c 'import plistlib,sys,json;print(json.dumps(plistlib.load(open(sys.argv[1],"rb"))))' "$3") || exit 133
  label=$(printf '%s' "$json" | jq -r .Label); a1=$(printf '%s' "$json" | jq -r '.ProgramArguments[0]'); a2=$(printf '%s' "$json" | jq -r '.ProgramArguments[1]')
  [ ! -e "$LC/loaded/$label" ] || { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
  mkdir -p "$LC/loaded"; echo "$3" > "$LC/loaded/$label"
  if [ "$(printf '%s' "$json" | jq -r .RunAtLoad)" = true ]; then
    env -i HOME="$HOME" PATH=/usr/bin:/bin TMUX_TMPDIR="$TMUX_TMPDIR" FAKE_LAUNCHD=1 ${CD:+"CLAUDE_CONFIG_DIR=$CD"} @PY@ -c 'import os,sys; os.setsid(); os.execv(sys.argv[1], sys.argv[1:])' "$a1" "$a2" </dev/null >/dev/null 2>&1 &
    echo $! > "$LC/loaded/$label.pid"
  fi
  exit 0;;
bootout)
  l=${2#gui/*/}; [ -e "$LC/loaded/$l" ] || exit 113
  [ "$MODE" != stuck ] || exit 0
  pid=$(cat "$LC/loaded/$l.pid" 2>/dev/null); [ -z "$pid" ] || kill -s TERM -- "-$pid" 2>/dev/null
  rm -f "$LC/loaded/$l" "$LC/loaded/$l.pid"; exit 0;;
esac
exit 64
EOF
  cat > "$T/claude" <<'EOF'
#!/bin/sh
# claude falso: só entende `auth status`, e o login depende de ONDE roda (FAKE_LAUNCHD=1 = dentro do launchd gui), como o do MBP (medido 19/10: pelo ssh loggedIn false, no gui true)
[ "$1" != hold ] || { printf %s "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}" > "$2"; exec cat; }  # a sessão do teste do grupo gacct: grava a chave que recebeu na env e fica de pé
printf '%s FAKE_LAUNCHD=%s\n' "$*" "${FAKE_LAUNCHD:-0}" >> @T@/claude.log
printf '%s|%s\n' "$*" "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}" >> @T@/claude.tokenv  # a chave (de mentira) que cada chamada recebeu na env: UNSET = a env nem existia
[ "$1 $2" = "auth status" ] || exit 64
m=$(cat @T@/auth.mode 2>/dev/null); [ -n "$m" ] || m=in
case "$m" in
  in)      if [ "${FAKE_LAUNCHD:-}" = 1 ]; then printf '{\n  "loggedIn": true,\n  "authMethod": "claude.ai"\n}\n'; exit 0; else printf '{\n  "loggedIn": false\n}\n'; exit 1; fi;;
  out)     printf '{\n  "loggedIn": false\n}\n'; exit 1;;
  out0)    printf '{\n  "loggedIn": false\n}\n'; exit 0;;
  outpii)  printf '{\n  "loggedIn": false,\n  "authMethod": "claude.ai",\n  "email": "leak@example.invalid",\n  "orgName": "LeakOrg",\n  "accessToken": "sk-ant-oat01-LEAKEDTOKEN0123456789"\n}\n'; exit 1;;
  truerc)  printf '{\n  "loggedIn": true\n}\n'; exit 1;;
  garbage) echo banana; exit 0;;
  both)    printf '"loggedIn": true\n"loggedIn": false\n'; exit 0;;
  tok)     if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then printf '{\n  "loggedIn": true,\n  "authMethod": "oauth_token"\n}\n'; exit 0; else printf '{\n  "loggedIn": false\n}\n'; exit 1; fi;;  # o MBP de verdade (medido 30/10): no domínio gráfico o login do arquivo é ofuscado pelo item do Keychain, e só a chave na env vale
  crash)   exit 2;;
  hang)    exec sleep 60;;
  slow)    sleep 7; printf '{\n  "loggedIn": true,\n  "authMethod": "claude.ai"\n}\n'; exit 0;;
esac
exit 0
EOF
  printf '#!/bin/sh\ncase " $* " in *" new-session "*) [ ! -e @T@/tmux.fail ] || { echo "create session failed: boom" >&2; exit 1; };; esac\nexec @RT@ "$@"\n' > "$T/extra/tmux"
  printf '#!/bin/sh\n[ ! -e @T@/plutil.fail ] || { echo "plist: Invalid" >&2; exit 1; }\n[ -x /usr/bin/plutil ] || exit 0\nexec /usr/bin/plutil "$@"\n' > "$T/extra/plutil"
  cat > "$T/extra/security" <<'EOF'
#!/bin/sh
echo "security $*" >> @T@/security.log
[ ! -s @T@/security.sleep ] || sleep "$(cat @T@/security.sleep)"
[ ! -s @T@/security.rc ] || exit "$(cat @T@/security.rc)"
exit 1
EOF
  sed -i.bak -e "s|@T@|$T|g" -e "s|@PY@|$py|g" -e "s|@RT@|$rt|g" "$T/extra/launchctl" "$T/claude" "$T/extra/tmux" "$T/extra/plutil" "$T/extra/security"; rm -f "$T"/extra/*.bak "$T"/claude.bak
  chmod +x "$T/extra/launchctl" "$T/claude" "$T/extra/tmux" "$T/extra/plutil" "$T/extra/security"; lcreset
}
lcreset() {  # o domínio gráfico existe e está vazio (agentes de antes são mortos); claude logado; nenhuma falha ligada
  local f; for f in "$T"/lc/loaded/*.pid; do [ -e "$f" ] && kill -s TERM -- "-$(cat "$f")" 2>/dev/null; done
  find "$T/lc" -mindepth 1 -delete 2>/dev/null; mkdir -p "$T/lc/gui" "$T/lc/loaded"; : > "$T/lc.log"; : > "$T/claude.log"; : > "$T/claude.tokenv"; : > "$T/security.log"; echo in > "$T/auth.mode"; rm -f "$T/lc.mode" "$T/tmux.fail" "$T/plutil.fail" "$T/security.rc" "$T/security.sleep" "$T/lc.cfgdir"
}
zdot_put() {  # zdot_put PATH — os 4 arquivos que o remote-bundle-build.py --session-path instala em <raiz>/zdot (a linha do PATH é a que o provider confere)
  mkdir -p "$RR/zdot" "$T/shim-bin"; for f in .zshenv .zprofile .zshrc env.sh; do printf "export PATH='%s'\n" "$1" > "$RR/zdot/$f"; done
}
mode() { echo "$1" > "$T/chk.mode"; }
nicen() { ps -o nice= -p "$1" 2>/dev/null | tr -d ' '; }
wait_nice() {  # wait_nice PID MIN SEGUNDOS → 0 se o nice de PID chegou a MIN
  local i n; for i in $(seq 1 $(( $3 * 4 ))); do n=$(nicen "$1"); [ -n "$n" ] && [ "$n" -ge "$2" ] 2>/dev/null && return 0; sleep 0.25; done; return 1
}

g_mbp() {
  setup_mbp; cfgm; fresh; local pid i m
  # --- dry-run: o que o start do MBP leva ---
  mode livre; pv --dry-run start w-remote-m-0 < <(req "claude --x"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = m ]; ok $? "mbp: o nome w-remote-m-0 escolhe o host m (dry-run)"
  [ "$(jq -r '.gate[0]' "$T/out")" = "$T/bin/fake-check" ] && [ "$(jq -r '.path_extra[0]' "$T/out")" = "$T/extra" ]; ok $? "mbp: o dry-run mostra a checagem de presença e o PATH extra do host"
  jq -r '.launcher[]' "$T/out" | grep -q '^nice -n 10 sh -c '; ok $? "mbp: a sessão do MBP nasce em nice 10"
  jq -r '.launcher[]' "$T/out" | grep -q 'taskpolicy -b -p'; ok $? "mbp: o lançador leva o vigia que rebaixa a árvore (renice 19 + taskpolicy -b)"
  nossh; ok $? "mbp: dry-run não conecta nem consulta a presença"
  [ "$(jq -r '.session_env | "\(.path) \(.claude) \(.zdot)"' "$T/out")" = "$T/shim-bin:/usr/bin:/bin $T/claude $RR/zdot" ] && [ "$(jq -r .command "$T/out")" = "$T/claude --x" ]
  ok $? "mbp: o dry-run mostra a session_env e o claude do comando vira o caminho absoluto"
  L=$(jq -r '.launcher[]' "$T/out"); w=$(printf '%s\n' "$L" | grep -n '^bash -c' | cut -d: -f1); e=$(printf '%s\n' "$L" | grep -n '^export PATH=' | cut -d: -f1); r=$(printf '%s\n' "$L" | grep -n '^nice -n 10 sh -c' | cut -d: -f1)
  printf '%s\n' "$L" | grep -qxF "export ZDOTDIR=$RR/zdot" && printf '%s\n' "$L" | grep -qxF "export CLAUDE_ENV_FILE=$RR/zdot/env.sh" && printf '%s\n' "$L" | grep -qxF "export PATH=$T/shim-bin:/usr/bin:/bin" && [ "${w:-9}" -lt "${e:-0}" ] && [ "${e:-9}" -lt "${r:-0}" ]
  ok $? "mbp: o lançador exporta ZDOTDIR, CLAUDE_ENV_FILE e o PATH explícito DEPOIS do vigia (que usa o PATH do host) e ANTES do comando"
  pv --dry-run start w-1 < <(req "claude --x"); [ "$(jq -r .host "$T/out")" = a ] && [ "$(jq -r .gate "$T/out")" = null ] && ! jq -r '.launcher[]' "$T/out" | grep -q 'taskpolicy\|^nice '; ok $? "mbp: nome sem -remote- continua no host padrão, sem regra de presença nem vigia (o servidor Linux não muda)"
  # ga-sb2oyz0: o MBP liberado em força total dormiu de madrugada (ssh/ping fora, mDNS ainda anunciando) com sessão da cidade nele — nada segurava o sono. O lançador do host que dorme segura o sistema acordado enquanto a sessão existe.
  # vazio (sem `caffeinate` no host) → o lançador AVISA no pane, nunca fica calado; o aviso e a trava só existem no host que dorme (o servidor Linux não muda).
  mode livre; pv --dry-run start w-remote-m-0 < <(req "claude --x"); L=$(jq -r '.launcher[]' "$T/out")
  printf '%s\n' "$L" | grep -qF 'caffeinate -i -s -w $$'; ok $? "mbp: o lançador do host que dorme segura o sistema acordado (caffeinate -i -s -w \$\$: preso ao pid do lançador, some quando a sessão acaba)"
  k=$(printf '%s\n' "$L" | grep -n 'caffeinate -i -s -w' | head -1 | cut -d: -f1); e=$(printf '%s\n' "$L" | grep -n '^export PATH=' | cut -d: -f1); r=$(printf '%s\n' "$L" | grep -n '^nice -n 10 sh -c' | cut -d: -f1)
  [ -n "$k" ] && [ "$k" -lt "${e:-0}" ] && [ "$k" -lt "${r:-0}" ]; ok $? "mbp: ...a trava nasce ANTES do PATH explícito (usa o caffeinate do host) e antes do comando (k=${k:-?} e=${e:-?} r=${r:-?})"
  printf '%s\n' "$L" | grep 'caffeinate -i -s -w' | grep -q 'ausente'; ok $? "mbp: ...e sem caffeinate no host o lançador diz que a sessão NÃO segura o sono (aviso, não silêncio)"
  pv --dry-run start w-1 < <(req "claude --x"); ! jq -r '.launcher[]' "$T/out" | grep -q 'caffeinate'; ok $? "mbp: o host que NÃO dorme não leva a trava de sono (o servidor Linux não muda)"
  pv --dry-run start w-remote-zz-1 < <(req "claude"); [ $RC = 1 ] && has "$T/err" "'zz'" && nossh; ok $? "mbp: nome que pede um host que a config não tem recusa dizendo qual, sem ssh"
  GC_SSH_HOST=a pv --dry-run start w-remote-m-1 < <(req "claude"); [ "$(jq -r .host "$T/out")" = a ]; ok $? "mbp: \$GC_SSH_HOST (decisão explícita de quem opera) vale mais que o nome"
  # --- /Users/ no home do próprio host: o do MBP vale, o de outro usuário não ---
  GC_SSH_HOST=h pv --dry-run start x-1 < <(req "claude --d /Users/test/trab" "$CITY/.gc/agents/dog" '{"env":{"GC_CITY":"'"$CITY"'","GC_HOME":"/Users/test/.gc"}}')
  [ $RC = 0 ] && [ "$(jq -r .env.GC_HOME "$T/out")" = /Users/athos/.gc ] && jq -r .command "$T/out" | grep -q -- '--d /Users/athos/trab'; ok $? "mbp: com home /Users/athos no host, o caminho do mini vira o do MBP e passa (rc=$RC $(head -c 150 "$T/err"))"
  GC_SSH_HOST=h pv --dry-run start x-2 < <(req "claude --d /Users/outro/trab"); [ $RC = 1 ] && has "$T/err" 'caminho do mini'; ok $? "mbp: /Users/ de OUTRO usuário continua recusado mesmo num host cujo home é /Users/..."
  # --- gate: só evidência positiva de "Athos fora e MBP saudável" abre sessão ---
  fresh; mode livre; pv start w-remote-m-1 < <(req "$HOLD"); ok $RC "mbp: Athos fora e MBP saudável → o start abre (rc=$RC $(head -c 200 "$T/err"))"
  [ "$(count x "${SOCK}m")" = 1 ] && [ "$(count)" = 0 ]; ok $? "mbp: a sessão está no socket do host m, não no do padrão"
  jq -e 'select(.event=="started" and .host=="m" and .session=="w-remote-m-1")' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "mbp: o start deixa uma linha 'started' em <estado>/m/events.jsonl (insumo do placar)"
  [ -e "$T/state/m/running/w-remote-m-1" ]; ok $? "mbp: ...e registra a sessão como aberta por nós"
  for m in uso pausado semsaude pausalocal flagoff semcap cap0 sempresenca lixo vazio; do
    mode $m; fresh; pv start w-remote-m-9 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'não abro sessão nova' && nossh && [ "$(count x "${SOCK}m")" = 1 ]
    ok $? "mbp: checagem '$m' → start recusado, sem ssh e sem sessão nova (rc=$RC $(head -c 120 "$T/err"))"
  done
  mode uso; pv start w-remote-m-9 < <(req "$HOLD"); has "$T/err" 'Athos está no MBP' && has "$T/err" 'input_recente'; ok $? "mbp: a recusa por uso diz que o Athos está no MBP e por quê"
  mode pausado; pv start w-remote-m-9 < <(req "$HOLD"); has "$T/err" 'pausado'; ok $? "mbp: a recusa por pausa/bandeira (rc 99) diz isso"
  mode semsaude; pv start w-remote-m-9 < <(req "$HOLD"); has "$T/err" 'sem saúde'; ok $? "mbp: a recusa por MBP sem saúde (rc 98) diz isso"
  jq -e 'select(.event=="refused" and .host=="m" and (.reason|test("Athos está no MBP")))' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "mbp: cada recusa vira linha 'refused' com o motivo no events.jsonl"
  mkdir -p "$T/noexec"; cfgm '{"gate_cmd":["'"$T"'/noexec/nao-existe"]}'; mode livre; fresh; pv start w-remote-m-9 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'não consegui rodar a checagem' && nossh; ok $? "mbp: checagem que não roda → recusa (não abre 'por falta de resposta')"
  cfgm; mode livre; pv start w-remote-m-2 < <(req "$HOLD"); ok $RC "mbp: com tudo de volta ao normal, o próximo start abre sozinho"
  # --- o teto é o menor entre o do host e o slot_cap da checagem ---
  pv stop w-remote-m-2 </dev/null; pv stop w-remote-m-1 </dev/null; mode slot1; pv start w-remote-m-1 < <(req "$HOLD"); pv start w-remote-m-2 < <(req "$HOLD")
  [ $RC = 1 ] && has "$T/err" 'teto' && [ "$(count x "${SOCK}m")" = 1 ]; ok $? "mbp: cap 2 no host, slot_cap 1 na checagem → a 2ª sessão não abre (vale o menor)"
  [ ! -e "$T/state/m/running/w-remote-m-2" ]; ok $? "mbp: start que o host recusou com clareza (teto) não fica no registro de sessões nossas"
  # --- gate <host>: o veredito de um start agora, sem abrir nada ---
  mode livre; fresh; pv gate m </dev/null; [ $RC = 0 ] && [ "$(jq -r .ok "$T/out")" = true ] && [ "$(jq -r .slot_cap "$T/out")" = 3 ] && [ "$(jq -r .cap "$T/out")" = 2 ]; ok $? "mbp: gate m com o Athos fora → ok, exit 0, com o slot_cap e o cap"
  mode uso; pv gate m </dev/null; [ $RC = 1 ] && [ "$(jq -r .ok "$T/out")" = false ] && jq -r .reason "$T/out" | grep -q 'Athos está no MBP'; ok $? "mbp: gate m com o Athos usando → exit 1 e o motivo"
  pv gate a </dev/null; [ $RC = 0 ] && jq -r .reason "$T/out" | grep -q 'não tem regra de presença'; ok $? "mbp: gate de um host sem regra de presença → ok (o servidor Linux não depende do Athos)"
  pv gate zz </dev/null; [ $RC = 1 ]; ok $? "mbp: gate de host desconhecido → exit 1"
  pv gate "" </dev/null; [ $RC = 2 ] && has "$T/err" 'falta o host'; ok $? "mbp: gate com host VAZIO → exit 2 (uso), não o veredito do default_host (gate ga-ie7fcr)"
  mode livre; pv --dry-run gate m </dev/null; [ $RC = 2 ] && [ "$(jq -r .ok "$T/out")" = null ]; ok $? "mbp: gate em dry-run num host com presença → exit 2 e ok=null (não 'libera')"
  mode livre; GC_SSH_DRYRUN=1 pv gate m </dev/null; [ $RC = 2 ]; ok $? "mbp: GC_SSH_DRYRUN=1 vazado → gate exit 2, não 'sempre libera'"
  [ "$(count x "${SOCK}m")" = 1 ]; ok $? "mbp: gate não abre nem fecha nenhuma sessão"
  # --- list-running: todos os hosts; o notebook dormindo não derruba a lista ---
  pv stop w-remote-m-1 </dev/null; pv start w-a-1 < <(req "$HOLD"); mode livre; pv start w-remote-m-3 < <(req "$HOLD")
  pv list-running w- </dev/null; [ $RC = 0 ] && has "$T/out" w-a-1 && has "$T/out" w-remote-m-3; ok $? "mbp: list-running junta as sessões de todos os hosts"
  GC_SSH_HOST=m pv list-running w- </dev/null; [ "$(cat "$T/out")" = w-remote-m-3 ]; ok $? "mbp: \$GC_SSH_HOST fixa o list-running num host só"
  FAKE_SSH_FAIL_HOST=fakembp pv list-running w- </dev/null; [ $RC = 1 ] && has "$T/err" fakembp; ok $? "mbp: notebook fora do ar COM sessão nossa registrada → list-running é erro (não sei o que há lá)"
  pv stop w-remote-m-3 </dev/null; FAKE_SSH_FAIL_HOST=fakembp pv list-running w- </dev/null; [ $RC = 0 ] && has "$T/out" w-a-1 && has "$T/state/m/session-ssh.log" 'não conta'; ok $? "mbp: notebook fora do ar SEM sessão nossa → só ele sai da lista (a do servidor continua), e o log diz"
  # ga-mswg06s: com o fato "fora" guardado (list_down_cache_s) a linha 'não conta' sai UMA vez por janela, não a cada list-running (o session-ssh.log chegou a 208 MB com o MBP fora)
  cfgm '{"list_cache_s":30,"list_down_cache_s":30}'; rm -rf "$T/state/m/lr"; : > "$T/state/m/session-ssh.log"; fresh; nf=0
  for i in $(seq 1 30); do GC_SSH_HOST=m FAKE_SSH_FAIL_HOST=fakembp pv list-running w- </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] || nf=$((nf+1)); done
  [ "$nf" = 0 ] && [ "$(grep -c 'não conta' "$T/state/m/session-ssh.log")" = 1 ] && [ "$(grep -c fakembp "$T/ssh.log")" = 1 ]; ok $? "mbp: 30 list-running com o notebook fora e sem sessão nossa (todos rc 0, lista vazia): 1 ssh e 1 linha 'não conta' no log (linhas=$(grep -c 'não conta' "$T/state/m/session-ssh.log"), falhas=$nf)"
  cfgm
  pv stop w-a-1 </dev/null
  FAKE_SSH_FAIL_HOST=fakehost pv list-running w- </dev/null; [ $RC = 1 ] && has "$T/err" fakehost; ok $? "mbp: o host que NÃO dorme, fora do ar e sem sessão registrada, continua sendo erro (nunca lista vazia)"
  mode livre; pv start w-remote-m-4 < <(req "$HOLD"); tmux -L "${SOCK}m" kill-session -t =w-remote-m-4 2>/dev/null; pv list-running w- </dev/null; [ ! -e "$T/state/m/running/w-remote-m-4" ]; ok $? "mbp: sessão que o host já não tem sai do registro quando o host responde (o registro se corrige sozinho)"
  touch -t 203001010000 "$T/state/m/running/w-remote-m-7"; pv list-running w- </dev/null; [ -e "$T/state/m/running/w-remote-m-7" ]; ok $? "mbp: registro mais novo que a pergunta (start em curso) não é apagado pelo list-running"
  rm -f "$T/state/m/running/w-remote-m-7"
  FAKE_SSH_CUT_HOST=fakembp pv list-running w- </dev/null; [ $RC = 1 ] && has "$T/err" 'sem marcadores'; ok $? "mbp: notebook que RESPONDEU cortado, mesmo sem sessão registrada, é erro (só 'não respondeu' sai da lista) (rc=$RC)"
  mode livre; FAKE_SSH_RAN_255=1 pv start w-remote-m-6 < <(req "$HOLD"); [ $RC = 1 ] && [ -e "$T/state/m/running/w-remote-m-6" ]; ok $? "mbp: start ambíguo (o script rodou, o ssh caiu depois) fica no registro (rc=$RC)"
  FAKE_SSH_FAIL_HOST=fakembp pv list-running w- </dev/null; [ $RC = 1 ]; ok $? "mbp: ...e com o notebook fora do ar o list-running diz 'não sei' (erro), não 'nada nosso lá'"
  pv stop w-remote-m-6 </dev/null
  # --- PATH extra do host ---
  pv start w-remote-m-5 < <(req "sh -c 'echo \$PATH > $T/path.out; echo \$ZDOTDIR \$CLAUDE_ENV_FILE > $T/zd.out; exec cat' sh $MSET"); sleep 0.5
  [ "$(cat "$T/path.out" 2>/dev/null)" = "$T/shim-bin:/usr/bin:/bin" ]; ok $? "mbp: o PATH da sessão é EXATAMENTE o da session_env (atalho + pastas do sistema), sem o PATH do ssh nem ~/.local/bin"
  [ "$(cat "$T/zd.out" 2>/dev/null)" = "$RR/zdot $RR/zdot/env.sh" ]; ok $? "mbp: a sessão leva ZDOTDIR=<raiz>/zdot e CLAUDE_ENV_FILE=<raiz>/zdot/env.sh"
  case "$(tmux -L "${SOCK}m" show-environment -g PATH 2>&1)" in "PATH=$T/extra:"*) true;; *) false;; esac; ok $? "mbp: o PATH do HOST (tmux, ps, renice) segue começando pelo path_extra (Homebrew do MBP)"
  pv stop w-remote-m-5 </dev/null
  # ga-sb2oyz0 (execução): com um `caffeinate` no PATH do host, a sessão o chama preso a um pid VIVO enquanto ela roda, e ele some quando a sessão acaba (o sono volta a ser do sistema). O falso registra os argumentos e espera o pid de -w.
  mkdir -p "$T/home/.local/bin"; : > "$T/caff.log"
  cat > "$T/home/.local/bin/caffeinate" <<EOF2
#!/bin/sh
echo "caffeinate \$*" >> "$T/caff.log"
while [ \$# -gt 0 ]; do [ "\$1" = -w ] && { w=\$2; break; }; shift; done
[ -n "\$w" ] || exit 2
while kill -0 "\$w" 2>/dev/null; do sleep 0.2; done
EOF2
  chmod +x "$T/home/.local/bin/caffeinate"
  mode livre; pv start w-remote-m-11 < <(req "sh -c 'exec sleep 300' sh $MSET"); ok $RC "mbp: (preparo) sessão com a trava de sono (rc=$RC $(head -c 150 "$T/err"))"
  for i in $(seq 1 40); do [ -s "$T/caff.log" ] && break; sleep 0.25; done
  wp=$(sed -n 's/^caffeinate -i -s -w \([0-9][0-9]*\)$/\1/p' "$T/caff.log" | head -1)
  [ -n "$wp" ] && kill -0 "$wp" 2>/dev/null; ok $? "mbp: a sessão em curso chama caffeinate -i -s -w <pid vivo> (log: $(head -c 120 "$T/caff.log" | tr '\n' '|'))"
  pv stop w-remote-m-11 </dev/null
  for i in $(seq 1 40); do pgrep -f "$T/home/.local/bin/caffeinate" >/dev/null || break; sleep 0.25; done
  ! pgrep -f "$T/home/.local/bin/caffeinate" >/dev/null && { [ -z "$wp" ] || ! kill -0 "$wp" 2>/dev/null; }; ok $? "mbp: sessão encerrada → a trava de sono termina junto (o MBP volta a poder dormir; nenhum caffeinate sobrou desta bateria)"
  rm -f "$T/home/.local/bin/caffeinate"
  # --- vigia: o Athos volta (ou pausa) com a sessão rodando → a árvore cai para prioridade de fundo, uma vez, e a sessão NÃO é morta ---
  # `renice`/`taskpolicy` falsos no PATH do "host" só registram o pid: o nice real não serve de prova aqui (quem roda o teste pode já
  # estar em prioridade de fundo — o `ps` do mini mostra 20 até para `nice -n 10`); o que vale é QUEM foi rebaixado e QUANDO.
  mkdir -p "$T/home/.local/bin"; : > "$T/demote.log"
  for t in renice taskpolicy; do printf '#!/bin/sh\necho "%s $*" >> "%s/demote.log"\n' "$t" "$T" > "$T/home/.local/bin/$t"; chmod +x "$T/home/.local/bin/$t"; done
  echo livre > "$T/pres.mode"; rm -f "$T/pres.pause" "$T/wpid.out"
  pv start w-remote-m-6 < <(req "sh -c 'echo \$\$ > $T/wpid.out; exec sleep 300' sh $MSET"); ok $RC "mbp: (preparo) sessão de longa duração (rc=$RC $(head -c 150 "$T/err"))"; sleep 3; pid=$(cat "$T/wpid.out" 2>/dev/null)
  [ -n "$pid" ] && [ ! -s "$T/demote.log" ]; ok $? "mbp: com o Athos fora, ninguém é rebaixado (pid=$pid, $(wc -l < "$T/demote.log") chamadas)"
  echo uso > "$T/pres.mode"; for i in $(seq 1 40); do grep -q "^taskpolicy -b -p $pid\$" "$T/demote.log" && break; sleep 0.25; done
  grep -q "^renice -n 19 -p $pid\$" "$T/demote.log" && grep -q "^taskpolicy -b -p $pid\$" "$T/demote.log"; ok $? "mbp: o Athos voltou → o processo da sessão (pid $pid) leva renice 19 + taskpolicy -b em poucos segundos"
  m=$(wc -l < "$T/demote.log"); echo livre > "$T/pres.mode"; sleep 3
  ! grep -vE '^(renice -n 19 -p [0-9]+|taskpolicy -b -p [0-9]+)$' "$T/demote.log" | grep -q .; ok $? "mbp: ...e quando ele sai de novo nada sobe a prioridade (só há chamadas de rebaixamento)"
  pv is-running w-remote-m-6 </dev/null; [ "$(cat "$T/out")" = true ] && kill -0 "$pid" 2>/dev/null; ok $? "mbp: a sessão em curso NÃO é morta (termina o que estava fazendo)"
  # vazio (pgrep rc 1) → passa; falhou/ilegível (rc 2/3) → FAIL, nunca "nenhum sobrou". Casa o caminho da biblioteca falsa, que é argumento do vigia e único por bateria ($T vem do mktemp): o 'PRESENCE_LIB_ONLY=1' de antes casava também o vigia de OUTRA bateria rodando em paralelo (revisor/dog no mini) e reprovava à toa (ga-3gaf8g)
  pv stop w-remote-m-6 </dev/null; sleep 2; pgrep -f "$T/lib/presence.sh" >/dev/null; [ $? = 1 ]; ok $? "mbp: o vigia termina junto com a sessão (nenhum sobrou DESTA bateria; o de outra rodando em paralelo não conta)"
  : > "$T/demote.log"; rm -f "$T/wpid.out"; : > "$T/pres.pause"; echo livre > "$T/pres.mode"
  pv start w-remote-m-7 < <(req "sh -c 'echo \$\$ > $T/wpid.out; exec sleep 300' sh $MSET"); sleep 1; pid=$(cat "$T/wpid.out" 2>/dev/null)
  for i in $(seq 1 40); do grep -q "^taskpolicy -b -p $pid\$" "$T/demote.log" && break; sleep 0.25; done
  grep -q "^taskpolicy -b -p $pid\$" "$T/demote.log"; ok $? "mbp: a pausa do Athos (arquivo de pausa) também rebaixa a sessão em curso"
  pv stop w-remote-m-7 </dev/null; rm -f "$T/pres.pause" "$T/home/.local/bin/renice" "$T/home/.local/bin/taskpolicy"
  # --- o ambiente da sessão é do bundle: sem ele (ou de outro PATH) a sessão NÃO abre; e o comando tem que existir no PATH da SESSÃO ---
  mode livre; mv "$RR/zdot" "$RR/zdot.off"; fresh; pv start w-remote-m-9 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'zdot ausente ou com PATH diferente' && [ "$(count x "${SOCK}m")" = 0 ]
  ok $? "mbp: sem o zdot do bundle no host o start recusa dizendo por quê e nada fica aberto (rc=$RC)"
  mv "$RR/zdot.off" "$RR/zdot"; zdot_put "/usr/local/bin:/usr/bin:/bin"; pv start w-remote-m-9 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'zdot ausente ou com PATH diferente' && [ "$(count x "${SOCK}m")" = 0 ]
  ok $? "mbp: zdot com PATH diferente do da session_env (bundle de outra lista) → recusa, nada aberto (rc=$RC)"
  zdot_put "$T/shim-bin:/usr/bin:/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/extra/so-no-host"; chmod +x "$T/extra/so-no-host"
  pv start w-remote-m-9 < <(req "so-no-host $MSET"); [ $RC = 1 ] && has "$T/err" 'comando não encontrado' && [ "$(count x "${SOCK}m")" = 0 ]
  ok $? "mbp: comando que só existe no PATH do host (path_extra) não existe para a sessão: 127, nada aberto (rc=$RC)"
  # --- sem a biblioteca de presença no host não há vigia, então não há sessão ---
  mv "$T/lib/presence.sh" "$T/lib/presence.sh.off"; fresh; pv start w-remote-m-8 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'biblioteca de presença' && [ "$(count x "${SOCK}m")" = 0 ]; ok $? "mbp: sem a biblioteca de presença no host o start recusa (uma sessão sem vigia não abre) (rc=$RC)"
  mv "$T/lib/presence.sh.off" "$T/lib/presence.sh"
  # --- nada de segredo novo no MBP: o env é o mesmo filtro do servidor ---
  pv --dry-run start w-remote-m-0 < <(req claude '' '{"env":{"GC_CITY":"'"$CITY"'","GC_INSTANCE_TOKEN":"x","ANTHROPIC_API_KEY":"k","GITHUB_TOKEN":"g","LANG":"C"}}' | jq '.work_dir="'"$CITY"'/.gc/agents/dog"')
  [ "$(jq -r '.env | has("GC_INSTANCE_TOKEN") or has("ANTHROPIC_API_KEY") or has("GITHUB_TOKEN")' "$T/out")" = false ]; ok $? "mbp: token, chave de API e credencial do GitHub NÃO vão para o MBP"
  jq -r .work_dir "$T/out" | grep -q "^$RR/"; ok $? "mbp: o diretório de trabalho fica dentro da raiz do bundle (gt-remote), nunca no resto do home do Athos"
  # --- config: a regra de presença não pode ser desligada por engano, e sem default_host o host vem do nome ---
  for v in '"true"' 1 null '"sim"'; do
    cfgm '{"presence_gate":'"$v"'}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'presence_gate'" && nossh; ok $? "mbp: presence_gate=$v (não é true/false) recusa a config, sem ssh (rc=$RC)"
  done
  cfgm '{"sleeps":"talvez"}'; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'sleeps'"; ok $? "mbp: sleeps que não é booleano recusa a config"
  cfgm '{"presence_gate":false}'; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'exige presence_gate'; ok $? "mbp: notebook (sleeps) sem a regra de presença recusa a config"
  cfgm '{"session_env":null}'; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'session_env' é obrigatório" && nossh; ok $? "mbp: notebook (sleeps) sem session_env recusa a config, sem ssh (rc=$RC)"
  for v in '"/usr/bin"' '{}' '{"path":[],"claude":"/c"}' '{"path":["/usr/bin"]}' '{"path":["/usr/bin"],"claude":"c"}' '{"path":["/usr/bin","/usr/bin"],"claude":"/c"}' \
           '{"path":["/home/x/.local/bin"],"claude":"/c"}' '{"path":["/a/../b"],"claude":"/c"}' '{"path":["bin"],"claude":"/c"}' '{"path":["/usr/bin"],"claude":"/c","extra":1}' '{"path":"/usr/bin","claude":"/c"}'; do
    cfgm '{"session_env":'"$v"'}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "session_env" && nossh; ok $? "mbp: session_env $v recusa a config (nunca vira 'sem ambiente'), sem ssh (rc=$RC)"
  done
  cfgm; pv --dry-run start w-1 < <(req "$HOLD"); [ $RC = 0 ] && [ "$(jq -r .session_env "$T/out")" = null ]; ok $? "mbp: host que NÃO dorme segue sem session_env (nada muda para o servidor) (rc=$RC)"
  cfgm '{"gate_cmd":"mbp-run.sh --check"}'; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'gate_cmd'"; ok $? "mbp: gate_cmd em texto (não lista) recusa a config"
  cfgm; jq 'del(.default_host)' "$T/cfg.json" > "$T/cfg.nd" && mv "$T/cfg.nd" "$T/cfg.json"; setup_mbp; mode livre
  pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = m ]; ok $? "mbp: sem default_host o nome da sessão ainda escolhe o host (rc=$RC $(head -c 120 "$T/err"))"
  cfgm; pv --dry-run start dog-remote-1 < <(req "$HOLD"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = a ]; ok $? "mbp: <papel>-remote-<n> (número do pool, a forma do patch do engine) vai ao default_host, não pede o host '1' (rc=$RC $(head -c 120 "$T/err"))"
  # sozinho o caso acima não separa o `isdigit`: a regra de cauda (o número no FIM do nome não pede host) devolve o mesmo default_host. Com sufixo só o `isdigit` salva.
  pv --dry-run start dog-remote-1-2 < <(req "$HOLD"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = a ]; ok $? "mbp: um número nunca é host, nem com sufixo (<papel>-remote-<n>-<m> vai ao default_host, não recusa 'host 1') (rc=$RC $(head -c 120 "$T/err"))"
  jq 'del(.default_host)' "$T/cfg.json" > "$T/cfg.nd" && mv "$T/cfg.nd" "$T/cfg.json"
  pv start w-remote-m-1 < <(req "$HOLD"); pv list-running w- </dev/null; [ $RC = 0 ] && has "$T/out" w-remote-m-1; ok $? "mbp: sem default_host o list-running ainda junta os hosts (rc=$RC $(head -c 120 "$T/err"))"
  pv stop w-remote-m-1 </dev/null
  cfg 3
}

# ---------- memgate: o gate repassa a memória livre que o --check já lê (ga-ixr6fh4) — o oráculo do MBP decide o teto de sessões por ela ----------
# Só inteiro ASCII de 0 a 100 (até 3 dígitos) vira número; vazio, texto, sinal, decimal, não-ASCII, zeros demais e acima de 100 viram null, nunca um número inventado. O gate segue liberando: quem decide o que fazer com a memória é o oráculo.
g_memgate() {
  setup_mbp; cfgm; fresh; local m
  mode livremem; pv gate m </dev/null; [ $RC = 0 ] && [ "$(jq -r .ok "$T/out")" = true ] && [ "$(jq -r .mem_free_pct "$T/out")" = 52 ] && [ "$(jq -r '.mem_free_pct | type' "$T/out")" = number ] && [ "$(jq -r .slot_cap "$T/out")" = 3 ] && [ "$(jq -r .cap "$T/out")" = 2 ]
  ok $? "memgate: gate m repassa mem_free_pct (52, número) junto do slot_cap e do cap (rc=$RC $(head -c 200 "$T/out"))"
  for m in livremem100:100 livremem0pct:0; do
    mode "${m%%:*}"; pv gate m </dev/null; [ $RC = 0 ] && [ "$(jq -r '.mem_free_pct | type' "$T/out")" = number ] && [ "$(jq -r .mem_free_pct "$T/out")" = "${m##*:}" ]
    ok $? "memgate: nas pontas da faixa (${m##*:}%) mem_free_pct vira o número (rc=$RC $(head -c 200 "$T/out"))"
  done
  for m in livremem0 livrememx livremem101 livrememneg livrememdec livrememuni livrememlong livre; do
    mode $m; pv gate m </dev/null; [ $RC = 0 ] && [ "$(jq -r .ok "$T/out")" = true ] && jq -e 'has("mem_free_pct") and .mem_free_pct == null' "$T/out" >/dev/null
    ok $? "memgate: checagem '$m' (memória vazia, texto, acima de 100, negativa, decimal, dígitos não ASCII, zeros demais, ou sem a linha): o gate segue liberando e mem_free_pct é null (rc=$RC $(head -c 200 "$T/out"))"
  done
  mode uso; pv gate m </dev/null; [ $RC = 1 ] && [ "$(jq -r .ok "$T/out")" = false ]
  ok $? "memgate: com o Athos usando o gate recusa como antes (a memória não muda a presença)"
  mode livremem; pv --dry-run gate m </dev/null; [ $RC = 2 ] && [ "$(jq -r .ok "$T/out")" = null ]
  ok $? "memgate: o dry-run continua sem consultar nada (exit 2, ok null)"  # --- ga-dzexg3i: o oráculo diz o que o start diria. Host com worktree_rigs e SEM o helper do wt-add executável recusa o gate (o Pilot só olhava "libera" e dava a bead como avisada para um alias que nunca existiu) ---
  local hb="$T/mbp-helper.sh"; printf '#!/bin/sh\nexit 0\n' > "$hb"; chmod +x "$hb"; rm -f "$T/mbp-nohelper.sh"
  cfgm "$(jq -nc --arg b "$hb" '{worktree_rigs:{w:"gascity"},worktree_bin:$b}')"; fresh; mode livre; pv gate m </dev/null
  [ $RC = 0 ] && [ "$(jq -r .ok "$T/out")" = true ]; ok $? "memgate: helper do worktree presente e executável no host → o gate libera como antes (rc=$RC $(head -c 200 "$T/out"))"
  cfgm "$(jq -nc --arg b "$T/mbp-nohelper.sh" '{worktree_rigs:{w:"gascity"},worktree_bin:$b}')"; fresh; mode livre; pv gate m </dev/null
  [ $RC = 1 ] && [ "$(jq -r .ok "$T/out")" = false ] && jq -e '.reason | contains("helper do worktree") and contains("worktree_bin")' "$T/out" >/dev/null; ok $? "memgate: helper AUSENTE no host (o incidente do MBP) → o gate recusa dizendo o helper e a chave, mesmo com o Athos fora e a máquina saudável (rc=$RC $(head -c 260 "$T/out"))"
  printf '#!/bin/sh\nexit 0\n' > "$T/mbp-noexec.sh"; chmod -x "$T/mbp-noexec.sh"; cfgm "$(jq -nc --arg b "$T/mbp-noexec.sh" '{worktree_rigs:{w:"gascity"},worktree_bin:$b}')"; fresh; mode livre; pv gate m </dev/null
  [ $RC = 1 ] && [ "$(jq -r .ok "$T/out")" = false ]; ok $? "memgate: helper que existe mas NÃO é executável também recusa (rc=$RC)"
  FAKE_SSH_FAIL_HOST=fakembp pv gate m </dev/null; [ $RC = 1 ] && [ "$(jq -r .ok "$T/out")" = false ]; ok $? "memgate: ssh que não responde ao conferir o helper recusa ('não sei' não é 'libera') (rc=$RC $(head -c 200 "$T/out"))"
  cfgm "$(jq -nc --arg b "$T/mbp-nohelper.sh" '{worktree_bin:$b}')"; fresh; mode livre; pv gate m </dev/null
  [ $RC = 0 ] && [ "$(jq -r .ok "$T/out")" = true ] && nossh; ok $? "memgate: host SEM worktree_rigs não confere helper nenhum (nada de ssh a mais): o gate segue liberando (rc=$RC)"
  cfgm "$(jq -nc --arg b "$T/mbp-nohelper.sh" '{worktree_rigs:{w:"gascity"},worktree_bin:$b}')"; fresh; mode uso; pv gate m </dev/null
  [ $RC = 1 ] && has "$T/out" "Athos está no MBP" && nossh; ok $? "memgate: com o Athos usando, a recusa de presença vem primeiro e nem toca o host (rc=$RC)"
  cfgm "$(jq -nc --arg b "$T/mbp-nohelper.sh" '{worktree_rigs:{w:"gascity"},worktree_bin:$b}')"; fresh; mode livre; pv --dry-run gate m </dev/null
  [ $RC = 2 ] && nossh; ok $? "memgate: o dry-run segue sem consultar nem o helper (exit 2, sem ssh)"
}

# ---------- adm: o freio do host (ga-o3jae1a) — o mini 16 só recebe sessão NOVA quando mede folga; leitura que falha vale «não sei», e «não sei» não abre ----------
# memory_pressure, df e ps são falsos em $T/admbin (path_extra do host), guiados por FAKE_MEM, FAKE_DF_KB e FAKE_PS; o df só mente com FAKE_DF_KB definido e o ps só quando chamado do jeito do freio (-axww), o resto do provider usa os de verdade.
g_adm() {
  local D='{"brake_mem_free_pct":20,"disk_min_gb":15,"browser_procs":["pbh_protocolos_feed.js","iptu_bh_client.py"]}' JOB='node scripts/pbh_protocolos_feed.js --known k.json' GB=1048576 b
  cfga() { cfg 3 25 "$(jq -nc --argjson a "${1:-$D}" --arg p "$T/admbin" '{admission:$a,path_extra:[$p]}')"; fresh; }
  mkdir -p "$T/admbin"
  printf '#!/bin/sh\n[ -n "${FAKE_MEM:-}" ] || exit 0\nprintf "The system has 17179869184 (1048576 pages).\\nSystem-wide memory free percentage: %%s%%%%\\n" "$FAKE_MEM"\n' > "$T/admbin/memory_pressure"
  printf '#!/bin/sh\nH="Filesystem 1024-blocks Used Available Capacity Mounted on"\ncase "${FAKE_DF_KB:-}" in\n  "") for d in /usr/bin /bin; do [ -x "$d/df" ] && exec "$d/df" "$@"; done ;;\n  none) echo "$H" ;;\n  *) echo "$H"; echo "/dev/disk3s5 488245288 100 $FAKE_DF_KB 21%% /System/Volumes/Data" ;;\nesac\n' > "$T/admbin/df"
  printf '#!/bin/sh\ncase "$*" in\n  *-axww*) [ -z "${FAKE_PS_FAIL:-}" ] || exit 1; printf "%%s\\n" /sbin/launchd "${FAKE_PS:-}" ;;\n  *) for d in /usr/bin /bin; do [ -x "$d/ps" ] && exec "$d/ps" "$@"; done ;;\nesac\n' > "$T/admbin/ps"
  chmod +x "$T/admbin"/*
  gj() { jq -c "$1" "$T/out"; }
  cfga; FAKE_MEM=45 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj '[.ok,.admission,.mem_free_pct,.disk_gb,.browser,.cap]')" = '[true,true,45,43,false,3]' ]; ok $? "adm: folga (45 % livre, 43 GB, nenhum job) → o gate libera e diz o que mediu e que o freio FOI avaliado (rc=$RC $(head -c 220 "$T/out"))"
  FAKE_PS="$JOB" FAKE_MEM=17 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.admission,.mem_free_pct,.browser]')" = '[false,true,17,true]' ] && jq -e '.reason | contains("freio") and contains("17%") and contains("20%")' "$T/out" >/dev/null; ok $? "adm: job de navegador rodando com 17 % livres → o freio recusa, com a medida e o piso na razão (rc=$RC $(head -c 220 "$T/out"))"
  FAKE_MEM=17 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj .ok)" = true ]; ok $? "adm: memória baixa SEM job de navegador não freia (o freio exige os dois; quem limita o resto é o cap)"
  FAKE_PS="$JOB" FAKE_MEM=45 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj '[.ok,.browser]')" = '[true,true]' ]; ok $? "adm: job rodando com memória folgada libera, e o JSON diz que há job"
  FAKE_PS="$JOB" FAKE_MEM=20 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ]; ok $? "adm: borda — 20 % livres com job NÃO freia (o piso é «abaixo de 20 %»)"
  FAKE_PS="$JOB" FAKE_MEM=19 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ]; ok $? "adm: borda — 19 % livres com job freia"
  FAKE_PS="x ./iptu_bh_client.py --ficha" FAKE_MEM=10 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj .browser)" = true ]; ok $? "adm: o 2º nome da lista também vale (nome fixo dentro da linha de comando, não só no começo)"
  FAKE_PS="vim notas-sobre-pbh_protocolos_feed" FAKE_MEM=10 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj .browser)" = false ]; ok $? "adm: linha que só PARECE o job (nome fora da lista) não conta"
  FAKE_MEM=45 FAKE_DF_KB=$((15*GB)) pv gate a </dev/null; [ $RC = 0 ]; ok $? "adm: disco no piso (15 GB) libera"
  FAKE_MEM=45 FAKE_DF_KB=$((14*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.disk_gb]')" = '[false,14]' ] && jq -e '.reason | contains("disco")' "$T/out" >/dev/null; ok $? "adm: disco abaixo do piso recusa, mesmo com memória folgada e sem job (rc=$RC $(head -c 200 "$T/out"))"
  for m in "" abc 101 -5 4.5; do FAKE_MEM=$m FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.mem_free_pct]')" = '[false,null]' ] && jq -e '.reason | contains("não sei")' "$T/out" >/dev/null; ok $? "adm: memória ilegível ('$m') → «não sei» e recusa, nunca 0 e nunca «livre» (rc=$RC $(head -c 160 "$T/out"))"; done
  FAKE_MEM=45 FAKE_DF_KB=none pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.disk_gb]')" = '[false,null]' ]; ok $? "adm: disco ilegível → «não sei» e recusa"
  FAKE_PS_FAIL=1 FAKE_PS="$JOB" FAKE_MEM=17 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.browser]')" = '[false,null]' ]; ok $? "adm: o ps falha com a memória abaixo do piso → não sei se há job: recusa (rc=$RC $(head -c 200 "$T/out"))"
  FAKE_PS_FAIL=1 FAKE_MEM=45 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj '[.ok,has("browser"),.browser]')" = '[true,true,null]' ]; ok $? "adm: o ps falha mas a memória está folgada → a leitura não muda o veredito, libera e diz browser null"
  for b in '{}' '[]' '"x"' '7' '{"brake_mem_free_pct":20,"disk_min_gb":15,"browser_procs":[]}' '{"brake_mem_free_pct":20,"disk_min_gb":15}' '{"brake_mem_free_pct":"20","disk_min_gb":15,"browser_procs":["a.js"]}' '{"brake_mem_free_pct":0,"disk_min_gb":15,"browser_procs":["a.js"]}' '{"brake_mem_free_pct":100,"disk_min_gb":15,"browser_procs":["a.js"]}' '{"brake_mem_free_pct":20,"disk_min_gb":0,"browser_procs":["a.js"]}' '{"brake_mem_free_pct":20,"disk_min_gb":15,"browser_procs":["a b"]}' '{"brake_mem_free_pct":20,"disk_min_gb":15,"browser_procs":["a.js\"; x"]}' '{"brake_mem_free_pct":true,"disk_min_gb":15,"browser_procs":["a.js"]}'; do
    cfga "$b"; FAKE_MEM=45 FAKE_DF_KB=$((43*GB)) pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj '[.ok,.admission]')" = '[false,true]' ] && jq -e '.reason | contains("admission")' "$T/out" >/dev/null && nossh; ok $? "adm: bloco $b → recusa dizendo que o freio está mal configurado, sem ssh (sem freio configurado não abre sessão)"
  done
  cfga; FAKE_SSH_FAIL=1 FAKE_MEM=45 pv gate a </dev/null; [ $RC = 1 ] && [ "$(gj .ok)" = false ] && jq -e '.reason | contains("não consegui medir")' "$T/out" >/dev/null; ok $? "adm: ssh fora → recusa dizendo que não mediu (rc=$RC $(head -c 200 "$T/out"))"
  cfga; FAKE_MEM=45 pv --dry-run gate a </dev/null; [ $RC = 2 ] && [ "$(gj .ok)" = null ] && nossh; ok $? "adm: o dry-run não consulta o host (exit 2, ok null, sem ssh): um GC_SSH_DRYRUN vazado não vira «sempre libera»"
  cfg 3; fresh; pv gate a </dev/null; [ $RC = 0 ] && [ "$(gj 'has("admission")')" = false ] && nossh; ok $? "adm: host SEM o bloco admission segue como era (libera, sem ssh, sem a chave admission no JSON): o Hetzner e o MBP não mudam"
  cfg 3 25 "$(jq -nc --argjson a "$D" '{presence_gate:true,admission:$a}')"; fresh; pv gate a </dev/null; [ $RC = 1 ] && has "$T/err" "admission"; ok $? "adm: admission num host com presence_gate recusa a config (a presença já decide; um dos dois seria ignorado em silêncio)"
  cfga; FAKE_PS="$JOB" FAKE_MEM=17 FAKE_DF_KB=$((43*GB)) pv start adm-1 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "freio" && [ "$(count)" = 0 ]; ok $? "adm: o START real também freia (o veredito do gate é o do start) e nada abre (rc=$RC $(head -c 200 "$T/err"))"
  FAKE_PS="$JOB" FAKE_MEM=17 FAKE_DF_KB=$((43*GB)) pv start remote-test-adm-1 < <(req "$HOLD"); ok $RC "adm: a sessão de TESTE (a prova do instalador) abre mesmo com o freio ligado (rc=$RC $(head -c 160 "$T/err"))"; pv stop remote-test-adm-1 </dev/null
  FAKE_MEM=45 FAKE_DF_KB=$((43*GB)) pv start adm-2 < <(req "$HOLD"); ok $RC "adm: com folga a sessão real abre (rc=$RC $(head -c 200 "$T/err"))"; pv stop adm-2 </dev/null
  cfg 3
}

# ---------- gui: o tmux do MBP nasce num LaunchAgent do domínio gráfico (ga-w7qwl1.1.8) — as 7 condições do Mayor (19/10) viram casos ----------
nload() { ls "$T/lc/loaded" 2>/dev/null | grep -vc '\.pid$'; }  # quantos labels o launchd falso tem carregados
nrun() { ls "$RR/run" 2>/dev/null | grep -c '^com\.gascity\.remote-session\.'; }  # quantos arquivos de agente sobram em <raiz>/run
evt() { jq -e --arg e "$1" --arg s "$2" 'select(.event==$e and .session==$s)' "$T/state/m/events.jsonl" >/dev/null 2>&1; }
lcline() { grep -n "$1" "$T/lc.log" | tail -1 | cut -d: -f1; }  # número da ÚLTIMA linha do log do launchctl que casa (vazio = nunca)
gui_refuse() {  # gui_refuse DESCRIÇÃO FRAGMENTO-DO-ERRO [auth.mode [lc.mode [arquivo-de-falha]]] — start recusado: exit 1 com a causa, nada aberto, nada carregado, nada em run/, evento 'refused', Keychain só com a consulta de atributos (login não ok) e nunca outra coisa, claude só 'auth status' no gui
  lcreset; [ -z "${3:-}" ] || echo "$3" > "$T/auth.mode"; [ -z "${4:-}" ] || echo "$4" > "$T/lc.mode"; [ -z "${5:-}" ] || : > "$T/$5"
  mkdir -p "$T/state/m"; : > "$T/state/m/events.jsonl"; fresh
  pv start w-remote-m-9 < <(req "$CHOLD")
  [ $RC = 1 ] && has "$T/err" "$2" && [ "$(count x "${SOCK}m")" = 0 ] && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ] && [ ! -e "$T/state/m/running/w-remote-m-9" ] && ! grep -qvxF 'security find-generic-password -s Claude Code-credentials' "$T/security.log" \
    && ! grep -qv '^auth status FAKE_LAUNCHD=1$' "$T/claude.log" && jq -e 'select(.event=="refused" and .session=="w-remote-m-9" and (.reason|startswith("gui_agent:")))' "$T/state/m/events.jsonl" >/dev/null 2>&1
  ok $? "gui: $1 → start recusado (exit 1) com a causa, nada aberto/carregado/em run/, evento 'refused' (rc=$RC $(head -c 140 "$T/err"))"
}

g_gui() {
  setup_mbp; cfgm '{"gui_proof_s":2}'; mode livre; fresh; local L=com.gascity.remote-session. b p o bn i v k rc
  mkdir -p "$T/state/m/running"; find "$T/state/m/running" -mindepth 1 -delete; : > "$T/state/m/events.jsonl"; : > "$T/state/m/session-ssh.log"  # o grupo mbp usa os mesmos nomes (w-remote-m-N): evento, registro e log dele não podem valer aqui
  # --- dry-run: o desenho (1: plist em <raiz>/run · 2: label de prefixo fixo · 5: o único comando do claude é `auth status`) ---
  pv --dry-run start w-remote-m-0 < <(req "claude --x")
  [ $RC = 0 ] && [ "$(jq -r .gui_agent.label "$T/out")" = "${L}w-remote-m-0" ] && [ "$(jq -r .gui_agent.plist "$T/out")" = "$RR/run/${L}w-remote-m-0.plist" ]; ok $? "gui: o dry-run mostra o agente: label com o prefixo fixo e o plist em <raiz>/run (rc=$RC)"
  ! grep -q 'LaunchAgents' "$T/out"; ok $? "gui: nada aponta para ~/Library/LaunchAgents (um agente que sobrevive a logout/reboot reabriria sessão sozinho)"
  jq -r '.gui_agent.plist_xml[]' "$T/out" > "$T/plist.out"
  grep -q '<key>RunAtLoad</key><true/>' "$T/plist.out" && grep -q '<key>KeepAlive</key><false/>' "$T/plist.out" && grep -q '<string>Aqua</string>' "$T/plist.out"; ok $? "gui: o plist roda ao carregar, NÃO se reergue sozinho (KeepAlive false) e só carrega na sessão Aqua"
  [ "$(jq -r '.gui_agent.bootstrap | join(" ")' "$T/out")" = "launchctl bootstrap gui/<uid> $RR/run/${L}w-remote-m-0.plist" ]; ok $? "gui: o carregamento é um bootstrap no domínio gui/<uid> do plist que está em run/"
  jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"
  [ "$(grep -cF "$T/claude" "$T/agent.out")" = 1 ] && grep -qxF "cl=$T/claude" "$T/agent.out" && [ "$(grep -cE '(^|[;&|(] *)"\$cl"' "$T/agent.out")" = 1 ] && grep -qF '$("$cl" auth status ' "$T/agent.out" \
    && ! grep -qiE 'keychain|setup-token|add-generic|delete-generic|logout|auth login|api[_-]?key|token' "$T/agent.out"; ok $? "gui: o agente só EXECUTA o claude uma vez, para 'auth status' (o caminho dele aparece uma vez, em cl=, e o resto só o resolve) e nada nele mexe em credencial (5)"
  sl=$(grep 'security' "$T/agent.out"); [ "$(printf '%s\n' "$sl" | grep -c .)" = 1 ] && printf '%s' "$sl" | grep -qF 'security find-generic-password -s "Claude Code-credentials" >/dev/null 2>&1;' && ! printf '%s' "$sl" | grep -qE ' -[a-zA-Z]*[wg]( |$)'; ok $? "gui: a ÚNICA menção a 'security' é 'find-generic-password -s' SEM -w/-g (só atributos: existe/não existe), com a saída descartada (ga-w7qwl1.2.4.2)"
  grep -qF "new-session -d -s w-remote-m-0" "$T/agent.out" && grep -qF "sh $RR/run/w-remote-m-0.sh" "$T/agent.out" && jq -r '.launcher[]' "$T/out" | grep -q 'taskpolicy -b -p'; ok $? "gui: a sessão que o agente abre é o MESMO lançador, com o vigia de prioridade (o agente não contorna a regra do MBP) (7)"
  nossh; ok $? "gui: o dry-run não conecta"
  pv --dry-run start w-1 < <(req "claude --x"); [ $RC = 0 ] && [ "$(jq -r .gui_agent "$T/out")" = null ]; ok $? "gui: host sem gui_agent (o servidor Linux) não ganha agente"
  # --- start: o tmux nasce no domínio gráfico, o claude da sessão enxerga o login, nada fora de run/, Keychain intocado ---
  lcreset; fresh; rm -f "$T/inside.out"
  pv start w-remote-m-1 < <(req "sh -c '$T/claude auth status > $T/inside.out 2>&1; exec cat' sh $MSET"); ok $RC "gui: sessão gráfica + claude logado → o start abre (rc=$RC $(head -c 200 "$T/err"))"
  for i in $(seq 1 20); do [ -s "$T/inside.out" ] && break; sleep 0.5; done
  [ "$(count x "${SOCK}m")" = 1 ] && [ "$(tmux -L "${SOCK}m" show-environment -g FAKE_LAUNCHD 2>&1)" = FAKE_LAUNCHD=1 ]; ok $? "gui: o tmux server nasceu DENTRO do domínio gráfico (o ambiente dele é o do launchd, não o do ssh)"
  grep -q '"loggedIn": true' "$T/inside.out" 2>/dev/null; ok $? "gui: o claude de dentro da sessão enxerga o login (o que pelo ssh sozinho dá false)"
  [ -e "$T/lc/loaded/${L}w-remote-m-1" ] && [ -f "$RR/run/${L}w-remote-m-1.plist" ] && [ -f "$RR/run/${L}w-remote-m-1.agent.sh" ]; ok $? "gui: o agente está carregado e o plist e o script ficam em <raiz>/run"
  grep -qx "launchctl bootstrap gui/$(id -u) $RR/run/${L}w-remote-m-1.plist" "$T/lc.log"; ok $? "gui: o bootstrap foi no domínio gui/<uid> com o plist de run/"
  [ ! -e "$RH/Library/LaunchAgents" ] && [ -z "$(find "$T" -name "${L}*" -not -path "$T/lc/*" -not -path "$RR/run/*" 2>/dev/null)" ]; ok $? "gui: nada foi gravado em ~/Library/LaunchAgents nem fora de run/ (1)"
  [ -s "$T/claude.log" ] && ! grep -qv '^auth status FAKE_LAUNCHD=1$' "$T/claude.log" && [ ! -s "$T/security.log" ] && [ ! -e "$RR/run/${L}w-remote-m-1.agent.diag" ]; ok $? "gui: o claude só rodou 'auth status', sempre dentro do domínio gráfico; com o login ok o Keychain não foi tocado e nenhum diag foi gravado (5)"
  [ "$(cat "$RR/run/${L}w-remote-m-1.agent.res" 2>/dev/null)" = ok ] && ! grep -rqs 'claude\.ai' "$RR/run" "$T/state" "$T/err"; ok $? "gui: a saída do 'auth status' (e-mail, organização) não é gravada em lugar nenhum: só o veredito 'ok'"
  evt started w-remote-m-1; ok $? "gui: o start deixa a linha 'started' no events.jsonl"
  # --- 3: o stop faz bootout, apaga e PROVA a ausência ---
  : > "$T/lc.log"; pv stop w-remote-m-1 </dev/null; rc=$RC
  b=$(lcline "^launchctl bootout .*${L}w-remote-m-1\$"); p=$(lcline "^launchctl print gui/[0-9]*/${L}w-remote-m-1\$")
  [ $rc = 0 ] && [ -n "$b" ] && [ -n "$p" ] && [ "$p" -gt "$b" ]; ok $? "gui: o stop faz bootout e DEPOIS confere pelo launchctl print que o label sumiu (3) (rc=$rc bootout@${b:-nunca} print@${p:-nunca})"
  [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ] && [ "$(count x "${SOCK}m")" = 0 ]; ok $? "gui: depois do stop não sobra agente carregado, plist, script nem veredito em run/ (3)"
  evt stopped w-remote-m-1 && [ ! -e "$T/state/m/running/w-remote-m-1" ]; ok $? "gui: stop completo → linha 'stopped' e a sessão sai do registro"
  pv start w-remote-m-1 < <(req "$HOLD"); ok $RC "gui: depois do stop o mesmo nome abre de novo (o label foi liberado de verdade) (rc=$RC $(head -c 160 "$T/err"))"; pv stop w-remote-m-1 </dev/null
  # --- 3: sem prova, o stop FALHA (e o registro da sessão fica): bootout que não removeu · launchctl print que não deu para ler ---
  pv start w-remote-m-2 < <(req "$HOLD"); echo stuck > "$T/lc.mode"; : > "$T/state/m/events.jsonl"; pv stop w-remote-m-2 </dev/null
  [ $RC = 1 ] && has "$T/err" 'a ausência NÃO foi provada' && [ -e "$T/lc/loaded/${L}w-remote-m-2" ] && [ -e "$T/state/m/running/w-remote-m-2" ] && ! evt stopped w-remote-m-2; ok $? "gui: bootout que não removeu o label → o stop FALHA ('ausência NÃO foi provada'), mantém o registro e não anuncia 'stopped' (3) (rc=$RC $(head -c 140 "$T/err"))"
  rm -f "$T/lc.mode"; pv stop w-remote-m-2 </dev/null; [ $RC = 0 ] && [ "$(nload)" = 0 ] && evt stopped w-remote-m-2 && [ ! -e "$T/state/m/running/w-remote-m-2" ]; ok $? "gui: com o launchd de volta ao normal o mesmo stop termina e limpa (rc=$RC)"
  pv start w-remote-m-2 < <(req "$HOLD"); echo printfail > "$T/lc.mode"; : > "$T/state/m/events.jsonl"; pv stop w-remote-m-2 </dev/null  # eventos zerados: o 'stopped' do mesmo nome, do caso acima, não pode valer aqui
  [ $RC = 1 ] && has "$T/err" 'launchctl print rc=1' && [ -e "$T/state/m/running/w-remote-m-2" ] && ! evt stopped w-remote-m-2 && [ "$(nload)" = 0 ]; ok $? "gui: launchctl print que não deu para ler (rc 1) NÃO vale como ausência, mesmo com o label de fato removido: o stop falha (3) (rc=$RC $(head -c 140 "$T/err"))"
  rm -f "$T/lc.mode"; pv stop w-remote-m-2 </dev/null; [ $RC = 0 ] && evt stopped w-remote-m-2; ok $? "gui: ...e lido de novo (113) o stop termina (rc=$RC)"
  pv start w-remote-m-2 < <(req "$HOLD"); echo nogui > "$T/lc.mode"; : > "$T/state/m/events.jsonl"; pv stop w-remote-m-2 </dev/null
  [ $RC = 0 ] && evt stopped w-remote-m-2; ok $? "gui: sem o domínio gui (print rc 112) nada vive nele: conta como ausência provada — decisão de projeto, o Mayor escreveu 113 (rc=$RC $(head -c 140 "$T/err"))"
  # --- 6: sem sessão gráfica, ou com o claude deslogado/ilegível no domínio gráfico, o start RECUSA (exit != 0, com o motivo) ---
  gui_refuse "sem sessão gráfica (o claude não alcançaria o Keychain)" 'não há sessão gráfica' "" nogui; ! grep -q ' bootstrap ' "$T/lc.log"; ok $? "gui: ...e sem sessão gráfica nada chegou a ser carregado"
  gui_refuse "claude deslogado no domínio gráfico (loggedIn false, rc 1)" 'DESLOGADO' out
  gui_refuse "claude deslogado no domínio gráfico (loggedIn false, rc 0)" 'DESLOGADO' out0
  gui_refuse "auth status ilegível (rc 0 e sem loggedIn)" 'não consegui ler o login' garbage; ! grep -rqs banana "$T/err" "$T/state"; ok $? "gui: ...e a saída ilegível do claude não vai para a mensagem nem para o estado"
  gui_refuse "auth status que quebra (rc 2, sem saída)" 'não consegui ler o login' crash
  gui_refuse "loggedIn true com rc 1 (sinal em que não se confia)" 'não consegui ler o login' truerc
  gui_refuse "true e false na mesma saída (contraditória)" 'não consegui ler o login' both
  cfgm '{"gui_proof_s":2,"gui_wait_s":2}'; gui_refuse "auth status que trava" 'não respondeu em 2s' hang; cfgm '{"gui_proof_s":2}'
  gui_refuse "plutil reprova o plist" 'plutil -lint' "" "" plutil.fail
  gui_refuse "launchctl bootstrap que falha" 'launchctl bootstrap do agente' "" bootfail
  gui_refuse "tmux do agente que não abre a sessão" 'o tmux do agente não abriu a sessão' "" "" tmux.fail; has "$T/err" boom; ok $? "gui: ...e a causa do tmux vem na mensagem"
  # --- ga-w7qwl1.2.4.4: o login do claude só importa a sessão que RODA o claude. O $HOLD é um `cat`: com o claude deslogado no domínio gráfico ele abre (as sessões leves da prova (g) do MBP; rodadas 3 e 4 de 30/10, onde o agente as recusava 'DESLOGADO') ---
  lcreset; echo out > "$T/auth.mode"; : > "$T/state/m/events.jsonl"; fresh
  pv start w-remote-m-7 < <(req "$HOLD")
  [ $RC = 0 ] && [ "$(count x "${SOCK}m")" = 1 ] && [ -e "$T/lc/loaded/${L}w-remote-m-7" ] && [ "$(cat "$RR/run/${L}w-remote-m-7.agent.res" 2>/dev/null)" = ok ] && [ ! -s "$T/claude.log" ] && [ ! -e "$RR/run/${L}w-remote-m-7.agent.diag" ]; ok $? "gui: sessão que NÃO roda o claude (um cat) abre mesmo com o claude deslogado no domínio gráfico: a conferência é dispensada, o claude nem é consultado e nenhum diag é gravado (rc=$RC $(head -c 160 "$T/err"))"
  jq -e 'select(.event=="started" and .session=="w-remote-m-7" and .login_check=="dispensado")' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "gui: ...e o evento 'started' DIZ que o login foi dispensado (login_check=dispensado): a dispensa fica visível, não calada"
  pv stop w-remote-m-7 </dev/null; [ $RC = 0 ] && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ]; ok $? "gui: ...e o stop dela recolhe o agente e os arquivos (rc=$RC)"
  pv start w-remote-m-7 < <(req "$CHOLD"); [ $RC = 1 ] && has "$T/err" 'DESLOGADO' && [ "$(nload)" = 0 ]; ok $? "gui: ...mas a sessão que RODA o claude, com o claude deslogado, segue recusada: a dispensa é só para quem não o roda (rc=$RC $(head -c 120 "$T/err"))"
  echo in > "$T/auth.mode"; lcreset
  pv --dry-run start w-remote-m-7 < <(req "$HOLD"); a=$(jq -r .gui_agent.login_check "$T/out"); jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"
  pv --dry-run start w-remote-m-7 < <(req "$CHOLD"); b=$(jq -r .gui_agent.login_check "$T/out")
  [ "$a" = dispensado ] && [ "$b" = agente ] && ! grep -qF '"$cl" auth status' "$T/agent.out" && ! grep -q '^o=\$(' "$T/agent.out" && grep -q 'new-session' "$T/agent.out"; ok $? "gui: dry-run: login_check=dispensado (cat) e =agente (claude); o script do agente da dispensada não tem 'auth status' a executar mas ainda abre a sessão (a=$a b=$b)"
  lcreset; echo out > "$T/auth.mode"; echo stuck > "$T/lc.mode"; : > "$T/state/m/events.jsonl"; pv start w-remote-m-9 < <(req "$CHOLD")
  [ $RC = 1 ] && has "$T/err" 'DESLOGADO' && has "$T/err" 'a ausência NÃO foi provada' && [ -e "$T/lc/loaded/${L}w-remote-m-9" ]; ok $? "gui: recusa cujo agente não se conseguiu remover diz as DUAS coisas (a causa e que o agente ficou) — nunca 'limpo' calado (rc=$RC)"
  # --- 4: o start varre os agentes órfãos do prefixo ANTES de criar o novo (o w-remote-m-9 acima já é uma: só no domínio, sem arquivos) ---
  rm -f "$T/lc.mode"; echo in > "$T/auth.mode"
  pv start w-remote-m-2 < <(req "$HOLD"); pv start w-remote-m-1 < <(req "$HOLD")
  tmux -L "${SOCK}m" kill-session -t =w-remote-m-1  # a sessão some por fora: o agente fica carregado e os arquivos em run/ (o stop nunca rodou)
  printf x > "$RR/run/${L}w-remote-m-5.plist"; printf x > "$RR/run/${L}w-remote-m-5.agent.sh"; printf x > "$RR/run/${L}w-remote-m-5.agent.diag"; printf x > "$RR/run/${L}w-remote-m-5.agent.diag.sec"  # só arquivos (start que morreu no meio, com o diag e o marcador do cofre)
  echo "$RR/run/${L}w-remote-m-6.plist" > "$T/lc/loaded/${L}w-remote-m-6"  # só no domínio (stop que apagou os arquivos mas não derrubou)
  echo x > "$T/lc/loaded/com.apple.fake"; printf x > "$RR/run/outro.plist"; printf x > "$RR/run/${L}w-remote-m-7.plist.bak"  # NÃO são nossos: outro prefixo, outro nome, outro sufixo
  [ -e "$T/lc/loaded/${L}w-remote-m-1" ] && [ -f "$RR/run/${L}w-remote-m-1.plist" ] && [ -f "$RR/run/${L}w-remote-m-1.agent.sh" ] && [ -f "$RR/run/${L}w-remote-m-5.plist" ] && [ -e "$T/lc/loaded/${L}w-remote-m-6" ] && [ -e "$T/lc/loaded/com.apple.fake" ]; ok $? "gui: precondição da varredura — as órfãs (1 carregada+arquivos, 5 só arquivos, 6 só no domínio) e o que não é nosso estão montados ANTES do start; sem isso os casos abaixo passariam no vazio"
  : > "$T/lc.log"; pv start w-remote-m-3 < <(req "$HOLD"); ok $RC "gui: start com órfãs pendentes abre (rc=$RC $(head -c 200 "$T/err"))"
  [ ! -e "$T/lc/loaded/${L}w-remote-m-9" ]; ok $? "gui: a sobra da recusa acima (carregada, sem arquivos) também foi varrida, já pelo start seguinte (4)"
  [ ! -e "$T/lc/loaded/${L}w-remote-m-1" ] && [ ! -e "$RR/run/${L}w-remote-m-1.plist" ] && [ ! -e "$RR/run/${L}w-remote-m-1.agent.sh" ] && [ ! -e "$RR/run/${L}w-remote-m-1.agent.res" ]; ok $? "gui: órfã de sessão que sumiu por fora (carregada + arquivos) é varrida (4)"
  [ ! -e "$RR/run/${L}w-remote-m-5.plist" ] && [ ! -e "$RR/run/${L}w-remote-m-5.agent.sh" ] && [ ! -e "$RR/run/${L}w-remote-m-5.agent.diag" ] && [ ! -e "$RR/run/${L}w-remote-m-5.agent.diag.sec" ]; ok $? "gui: órfã que só tem arquivos em run/ é varrida, com o diag e o marcador do cofre (4)"
  [ ! -e "$T/lc/loaded/${L}w-remote-m-6" ]; ok $? "gui: órfã que só está carregada no domínio é varrida (4)"
  [ -e "$T/lc/loaded/${L}w-remote-m-2" ] && [ -f "$RR/run/${L}w-remote-m-2.plist" ] && ! grep -q "^launchctl bootout .*${L}w-remote-m-2\$" "$T/lc.log"; ok $? "gui: o agente de uma sessão VIVA não é tocado pela varredura (4)"
  [ -e "$T/lc/loaded/com.apple.fake" ] && [ -f "$RR/run/outro.plist" ] && [ -e "$RR/run/${L}w-remote-m-7.plist.bak" ] && ! grep -q 'decoy' "$T/lc.log"; ok $? "gui: o que não é do prefixo (ou não tem a forma de agente nosso) fica: a varredura não é faxina geral (4)"
  o=$(lcline "^launchctl bootout .*${L}w-remote-m-1\$"); bn=$(lcline "^launchctl bootstrap .*${L}w-remote-m-3.plist\$")
  [ -n "$o" ] && [ -n "$bn" ] && [ "$o" -lt "$bn" ]; ok $? "gui: a varredura vem ANTES de criar o agente novo (bootout@${o:-nunca} < bootstrap@${bn:-nunca}) (4)"
  has "$T/state/m/session-ssh.log" "start w-remote-m-3: gui_agent: varreu o agente órfão ${L}w-remote-m-1" && has "$T/state/m/session-ssh.log" "gui_agent: varreu o agente órfão ${L}w-remote-m-5" && has "$T/state/m/session-ssh.log" "gui_agent: varreu o agente órfão ${L}w-remote-m-6"; ok $? "gui: cada órfã varrida fica no log do provider"
  pv stop w-remote-m-2 </dev/null; pv stop w-remote-m-3 </dev/null; rm -f "$RR/run/outro.plist" "$RR/run/${L}w-remote-m-7.plist.bak"
  lcreset; echo "$RR/run/${L}w-remote-m-6.plist" > "$T/lc/loaded/${L}w-remote-m-6"; echo stuck > "$T/lc.mode"; : > "$T/state/m/events.jsonl"; : > "$T/lc.log"
  pv start w-remote-m-4 < <(req "$HOLD")
  [ $RC = 1 ] && has "$T/err" 'a ausência NÃO foi provada' && ! grep -q "^launchctl bootstrap .*${L}w-remote-m-4" "$T/lc.log" && [ "$(count x "${SOCK}m")" = 0 ] && [ ! -e "$T/state/m/running/w-remote-m-4" ] && [ "$(nrun)" = 0 ] \
    && jq -e 'select(.event=="refused" and .session=="w-remote-m-4" and (.reason|startswith("gui_agent:")))' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "gui: órfã que a varredura não consegue provar ausente → o start recusa e NÃO cria o agente novo (4) (rc=$RC $(head -c 140 "$T/err"))"
  rm -f "$T/lc.mode"; pv start w-remote-m-4 < <(req "$HOLD"); [ $RC = 0 ] && [ ! -e "$T/lc/loaded/${L}w-remote-m-6" ] && [ -e "$T/lc/loaded/${L}w-remote-m-4" ]; ok $? "gui: ...e com o launchd de volta ao normal o mesmo start varre a órfã e abre (rc=$RC)"
  pv stop w-remote-m-4 </dev/null
  # --- o resto do start: teto, nome repetido, sessão que morre logo, regra de presença antes de tudo (7) ---
  lcreset; pv start w-remote-m-1 < <(req "$HOLD"); pv start w-remote-m-2 < <(req "$HOLD"); : > "$T/lc.log"
  pv start w-remote-m-3 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'teto' && [ ! -s "$T/lc.log" ] && [ ! -e "$RR/run/${L}w-remote-m-3.plist" ]; ok $? "gui: host no teto → recusa antes de tocar no launchd (nenhum launchctl, nenhum arquivo) (rc=$RC)"
  pv start w-remote-m-1 < <(req "$HOLD"); [ $RC != 0 ] && ! grep -q '^launchctl bootstrap' "$T/lc.log" && [ "$(count x "${SOCK}m")" = 2 ]; ok $? "gui: nome que já existe → não cria um segundo agente para ele (rc=$RC)"
  pv stop w-remote-m-1 </dev/null; pv stop w-remote-m-2 </dev/null
  lcreset; pv start w-remote-m-9 < <(req "sh -c 'exit 3' sh $MSET"); [ $RC = 1 ] && has "$T/err" 'terminou logo após abrir' && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ]; ok $? "gui: sessão que morre logo depois de abrir leva o agente junto, provado — não deixa órfão (rc=$RC $(head -c 140 "$T/err"))"
  lcreset; mode uso; fresh; pv start w-remote-m-9 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'Athos está no MBP' && [ ! -s "$T/lc.log" ] && [ "$(nrun)" = 0 ] && nossh; ok $? "gui: Athos usando o MBP → o start recusa ANTES de tocar no launchd: a regra de presença vem primeiro e o agente não a contorna (7) (rc=$RC)"
  mode livre
  # --- o start são DUAS chamadas ssh (ga-0k82lw): o que a 1.8 põe dentro delas tem que caber nas regras desse desenho ---
  # a 2ª chamada carrega o agente e espera o veredito do login (até gui_wait_s): com o prazo do start já gasto, o piso dela tem que cobrir essa espera, senão o ssh é cortado com o agente ainda subindo
  lcreset; echo slow > "$T/auth.mode"; cfgm '{"gui_proof_s":2,"start_timeout":3}'; fresh
  pv start w-remote-m-8 < <(req "$CHOLD"); [ $RC = 0 ] && [ "$(count x "${SOCK}m")" = 1 ] && [ -e "$T/lc/loaded/${L}w-remote-m-8" ]; ok $? "gui: 'auth status' de 7 s com start_timeout 3 → a 2ª chamada tem o piso do veredito (OPEN_MIN + gui_wait_s) e o start abre (rc=$RC $(head -c 140 "$T/err"))"
  pv stop w-remote-m-8 </dev/null; echo in > "$T/auth.mode"; cfgm '{"gui_proof_s":2}'
  # o stop chega na parte lenta do start: a 2ª chamada desiste ANTES de carregar o agente (a 1ª só LEU o launchd, na varredura) — e é o rc 14 ('abandonado'), não o 15 da recusa do domínio gráfico (um evento 'refused' de gui_agent para um start que o mini abandonou seria mentira)
  lcreset; : > "$T/state/m/events.jsonl"; fresh; rm -f "$T/slow.mark"
  printf '#!/bin/sh\n: > "%s"\nsleep 4\nexec "%s" "$@"\n' "$T/slow.mark" "$(command -v sha256sum)" > "$T/extra/sha256sum"; chmod +x "$T/extra/sha256sum"  # a sessão w-remote-* é REAL: o portão roda sha256sum no host, na 1ª chamada
  env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" "$P" start w-remote-m-9 < <(req "$HOLD") >"$T/out.bg" 2>"$T/err.bg" & i=$!
  waitfor "$T/slow.mark"; pv stop w-remote-m-9 </dev/null; rc=$RC; wait $i; k=$?; rm -f "$T/extra/sha256sum"
  [ -e "$T/slow.mark" ] && [ $rc = 0 ] && [ $k = 1 ] && has "$T/err.bg" 'abandonado' && ! grep -q ' bootstrap ' "$T/lc.log" && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ] && [ "$(count x "${SOCK}m")" = 0 ] \
    && ! jq -e 'select(.event=="refused" and .session=="w-remote-m-9")' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "gui: stop no meio da parte lenta do start → o start desiste ('abandonado') sem carregar agente e sem evento 'refused' de gui_agent (stop rc=$rc, start rc=$k: $(head -c 120 "$T/err.bg"))"
  rm -f "$T/state/m/running/w-remote-m-9"
  # --- config: gui_agent é decisão explícita; no notebook é obrigatória; o agente precisa do claude que confere o login ---
  for v in '"true"' 1 null; do cfgm '{"gui_agent":'"$v"'}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'gui_agent'" && nossh; ok $? "gui: gui_agent=$v (não é true/false) recusa a config, sem ssh (rc=$RC)"; done
  cfgm '{"gui_agent":false}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'gui_agent' é obrigatório" && nossh; ok $? "gui: notebook (sleeps) sem gui_agent recusa a config — senão o tmux nasceria no ssh e a sessão, deslogada (rc=$RC)"
  cfgm; jq '.hosts.a.gui_agent=true' "$T/cfg.json" > "$T/cfg.nd" && mv "$T/cfg.nd" "$T/cfg.json"; fresh; pv --dry-run start w-1 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "session_env.claude" && nossh; ok $? "gui: gui_agent num host sem session_env.claude recusa a config (o agente não teria como conferir o login) (rc=$RC)"
  for k in gui_wait_s gui_proof_s; do for v in 0 601 '"x"'; do cfgm '{"'$k'":'"$v"'}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "$k" && nossh; ok $? "gui: $k=$v recusa a config, sem ssh (rc=$RC)"; done; done
  lcreset; cfg 3
}

g_gate() {  # a sessão REAL só abre com a liberação E o guarda conferido no host; a de teste abre sempre
  local good rb nm h st
  cfg 3; good=$(cat "$T/cfg.json"); fresh
  # sem liberação e sem guarda no host: só a sessão de teste abre
  echo "$good" | jq 'del(.hosts.a.real_sessions_released_by)' > "$T/cfg.json"; find "$RH/.claude" -mindepth 1 -delete 2>/dev/null
  for nm in remote-e2e-1 remote-test-x_Y-2; do pv start $nm < <(req "$HOLD"); ok $RC "gate: $nm (sessão mínima de teste) abre sem liberação e sem guarda no host (rc=$RC $(head -c 150 "$T/err"))"; pv stop $nm </dev/null; done
  # com o guarda bom no host, mas sem liberação: a real não abre
  install_host; fresh
  pv start g-real < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'real_sessions_released_by' && has "$T/err" 'g-real' && nossh && [ "$(count)" = 0 ]; ok $? "gate: sessão real SEM a chave de liberação recusa dizendo a chave, sem ssh e sem abrir (rc=$RC)"
  for rb in '""' '"   "' 'true' '1' 'null' '[]' '{"a":1}'; do
    echo "$good" | jq ".hosts.a.real_sessions_released_by=$rb" > "$T/cfg.json"; fresh
    pv start g-real < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'real_sessions_released_by' && nossh && [ "$(count)" = 0 ]; ok $? "gate: liberação $rb não é liberação (só texto não vazio), recusa sem ssh"
  done
  # nomes que PARECEM de teste mas não são
  echo "$good" | jq 'del(.hosts.a.real_sessions_released_by)' > "$T/cfg.json"
  # (`my_remote-e2e-1` e não `my-remote-e2e-1`: o `-remote-<x>` com hífen o host_of lê como host `<x>` e recusa ANTES do guarda — ver o caso abaixo)
  for nm in remote-e2e- remote-e2e1 my_remote-e2e-1 remote-e2e remote-testing-1 Remote-E2E-1 remote-test remote_e2e-1 dog_remote-test-1; do
    fresh; pv start $nm < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'real_sessions_released_by' && nossh; ok $? "gate: '$nm' NÃO é sessão de teste (nome exato remote-e2e-<x> / remote-test-<x>) e recusa (rc=$RC)"
  done
  # com hífen antes do `remote-`, duas regras recusam (o host_of do ga-w7qwl1 e o guarda de clone): basta que ALGUMA recuse, sem ssh e sem abrir nada
  for nm in my-remote-e2e-1 dog-remote-test-1; do
    fresh; pv start $nm < <(req "$HOLD"); [ $RC = 1 ] && { has "$T/err" 'real_sessions_released_by' || has "$T/err" 'o nome pede o host'; } && nossh && [ "$(count)" = 0 ]; ok $? "gate: '$nm' (prefixo com hífen) recusa, por qualquer das duas regras, sem ssh e sem abrir (rc=$RC)"
  done
  # com a liberação, o host decide
  echo "$good" > "$T/cfg.json"
  fresh; pv start g-ok < <(req "$HOLD"); ok $RC "gate: liberada + guarda idêntico + settings aprovadas → a sessão real abre (rc=$RC $(head -c 200 "$T/err"))"
  pv is-running g-ok </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "gate: ...e está de pé"; pv stop g-ok </dev/null
  find "$RH/.claude/hooks" -name "$GUARDF" -delete
  fresh; pv start g-nog < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'ausente ou diferente' && has "$T/err" 'hetzner-claude.py sync-guard' && [ "$(count)" = 0 ] && [ ! -e "$RR/run/g-nog.sh" ]; ok $? "gate: guarda AUSENTE no host → recusa dizendo o guarda e o comando que o conserta (ga-2w0hiow), nada aberto, nenhum lançador (rc=$RC)"
  install_host; printf '\n# adulterado\n' >> "$RH/.claude/hooks/$GUARDF"
  fresh; pv start g-dif < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'ausente ou diferente' && has "$T/err" 'hetzner-claude.py sync-guard' && [ "$(count)" = 0 ]; ok $? "gate: guarda do host DIFERENTE do repositório (1 linha a mais) → recusa e diz o comando que o conserta (rc=$RC)"
  install_host; st="$RH/.claude/settings.json"; h=$(cat "$st")
  local mut='sem o || exit 2 (falha aberta)@@.hooks.PreToolUse|=map(.hooks|=map(.command|=sub(" \\|\\| exit 2$";"")))
sem o grupo de Edit/Write@@.hooks.PreToolUse|=map(select(.matcher=="Bash"))
sem o grupo de Bash@@.hooks.PreToolUse|=map(select(.matcher!="Bash"))
sem MultiEdit na lista@@.hooks.PreToolUse[1].matcher="Edit|Write|NotebookEdit"
com disableAllHooks@@.disableAllHooks=true
chamando outro guarda@@.hooks.PreToolUse|=map(.hooks|=map(.command|=sub("remote-clone-guard";"outro-guard")))
com onFailure continue (a falha aberta de volta, ga-14qtcy9)@@.hooks.PreToolUse|=map(.hooks|=map(.onFailure="continue"))
com onFailure fora do enum (Block)@@.hooks.PreToolUse|=map(.hooks|=map(.onFailure="Block"))
sem hooks nenhum@@del(.hooks)'
  while IFS= read -r ln; do
    [ -n "$ln" ] || continue; d=${ln%%@@*}; expr=${ln#*@@}
    printf '%s' "$h" | jq "$expr" > "$st"; fresh
    pv start g-set < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && [ "$(count)" = 0 ]; ok $? "gate: settings do host $d → o --selfcheck reprova e nada abre (rc=$RC $(head -c 120 "$T/err"))"
  done <<< "$mut"
  printf '%s' "$h" | jq '.hooks.PreToolUse|=map(.hooks|=map(.onFailure="block"))' > "$st"; fresh
  pv start g-onf < <(req "$HOLD"); ok $RC "gate: settings do host com onFailure \"block\" nos hooks do guarda (a forma que o bundle gera, ga-14qtcy9) → o --selfcheck aprova e a sessão real abre (rc=$RC $(head -c 160 "$T/err"))"; pv stop g-onf </dev/null
  printf '{ isto não é json' > "$st"; fresh; pv start g-set < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && [ "$(count)" = 0 ]; ok $? "gate: settings do host ilegíveis (JSON quebrado) → recusa"
  rm -f "$st"; fresh; pv start g-set < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && [ "$(count)" = 0 ]; ok $? "gate: settings do host AUSENTES → recusa"
  install_host
  # o provider precisa do guarda do repositório para conferir o do host; sem ele não há como conferir → recusa antes de qualquer ssh
  mkdir -p "$T/noguard"; cp "$P" "$T/noguard/gc-session-ssh"; chmod +x "$T/noguard/gc-session-ssh"; fresh
  ( P="$T/noguard/gc-session-ssh"; pv start g-nogi < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'não consegui ler' && nossh && [ "$(count)" = 0 ] ); ok $? "gate: sem o guarda do repositório ao lado do provider, a real recusa antes de qualquer ssh"
  ( P="$T/noguard/gc-session-ssh"; pv start remote-e2e-9 < <(req "$HOLD"); RCX=$RC; pv stop remote-e2e-9 </dev/null; exit $RCX ); ok $? "gate: ...mas a de teste abre (não depende do guarda)"
  find "$T/noguard" -mindepth 1 -delete; rmdir "$T/noguard"
  cfg 3; install_host
}

# --- lay (ga-w7qwl1.2.7): a camada de guarda da SESSÃO — host que dorme (o MBP) guarda o guarda e as settings no BUNDLE (<raiz>/guard, <raiz>/city/settings.json) e o ~/.claude pessoal do dono não é lido nem escrito ---
tree_sig() {  # tree_sig PASTA → assinatura (caminhos + conteúdo) da árvore; ABSENT se a pasta não existe: o que o teste compara antes e depois do start
  [ -e "$1" ] || { echo ABSENT; return; }
  ( cd "$1" && find . | LC_ALL=C sort | while IFS= read -r f; do if [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum < "$f")"; else printf '%s dir\n' "$f"; fi; done )
}
mzero() { [ "$(count x "${SOCK}m")" = 0 ] && [ ! -e "$RR/run/$1.sh" ]; }  # mzero SESSÃO: nada aberto no host m e nenhum lançador deixado
# ---------- diag: com o login NÃO ok o agente do domínio gráfico grava <label>.agent.diag (SÓ metadados) e a recusa o imprime (ga-w7qwl1.2.4.2) ----------
# Medido em 30/10 no MBP: `claude auth status` por ssh = loggedIn true e dentro do agente = false, e a prova só sabia pedir /login às cegas. O diag diz ONDE o claude olhou (HOME, CLAUDE_CONFIG_DIR, o arquivo de
# credencial por stat, o cofre por rc, o binário) sem ler nem imprimir credencial. Mesmos launchd/claude/security falsos do grupo gui; o claude falso `outpii` solta e-mail, organização e um token plantados.
g_diag() {
  setup_mbp; cfgm '{"gui_proof_s":2}'; mode livre; fresh; local L=com.gascity.remote-session. credn real
  mkdir -p "$T/state/m/running"; find "$T/state/m/running" -mindepth 1 -delete; : > "$T/state/m/events.jsonl"; : > "$T/state/m/session-ssh.log"
  mkdir -p "$T/home/.claude"; printf '{"claudeAiOauth":{"accessToken":"sk-ant-oat01-PLANTEDSECRET0123456789"}}' > "$T/home/.claude/.credentials.json"
  credn=$(wc -c < "$T/home/.claude/.credentials.json" | tr -d ' '); real=$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$T/claude")
  leak() { ! grep -rqsE 'sk-ant|PLANTEDSECRET|LEAKEDTOKEN|leak@example|LeakOrg' "$T/err" "$T/state" "$RR" "$T/claude.log" "$T/security.log" "$T/lc.log" "$T/ssh.log"; }
  dstart() {  # dstart AUTH.MODE [security.rc [security.sleep [CLAUDE_CONFIG_DIR]]] → start recusado; o diag que a recusa imprimiu está em $T/err
    lcreset; echo "$1" > "$T/auth.mode"; [ -z "${2:-}" ] || echo "$2" > "$T/security.rc"; [ -z "${3:-}" ] || echo "$3" > "$T/security.sleep"; [ -z "${4:-}" ] || printf '%s' "$4" > "$T/lc.cfgdir"
    mkdir -p "$T/state/m"; : > "$T/state/m/events.jsonl"; fresh; pv start w-remote-m-9 < <(req "$CHOLD")
  }
  # --- o diag completo, com e-mail, organização e token na saída do claude e no arquivo de credencial: nada disso sai; o veredito só vem DEPOIS do diag (o cofre demora 1 s) ---
  dstart outpii 44 1
  [ $RC = 1 ] && has "$T/err" 'DESLOGADO' && has "$T/err" 'diagnostico do agente (so metadados):' && has "$T/err" "uid=$(id -u)" && has "$T/err" "HOME=$T/home" && has "$T/err" 'CLAUDE_CONFIG_DIR=nao-definida' \
    && has "$T/err" "credenciais_home=$T/home/.claude/.credentials.json existe=sim legivel=sim tamanho_bytes=$credn" && has "$T/err" 'auth_status_rc=1' && has "$T/err" 'auth_status_campos="loggedIn":false "authMethod":"claude.ai"' \
    && has "$T/err" 'item_cofre_claude=ausente (rc=44)' && has "$T/err" "claude=$T/claude real=$real"
  ok $? "diag: login deslogado → a recusa traz a causa E o diag (uid, HOME, CLAUDE_CONFIG_DIR, stat do arquivo de credencial, campos do auth status, cofre, binário), gravado ANTES do veredito (rc=$RC $(head -c 160 "$T/err"))"
  head -n 1 "$T/err" | grep -q 'DESLOGADO'; ok $? "diag: a CAUSA vem primeiro (o evento 'refused' guarda os 200 primeiros caracteres: o diag não pode empurrar a causa para fora)"
  jq -e 'select(.event=="refused" and .session=="w-remote-m-9" and (.reason|startswith("gui_agent: start recusado")) and (.reason|contains("DESLOGADO")))' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "diag: o evento 'refused' continua começando pela causa"
  leak && ! has "$T/err" 'authMethod": "' && ! has "$T/err" 'accessToken'; ok $? "diag: nenhum e-mail, organização, token nem conteúdo do arquivo de credencial chega à mensagem, ao estado, ao log nem a run/ (grep do plantado = 0)"
  [ "$(grep -c . "$T/security.log")" = 1 ] && grep -qxF 'security find-generic-password -s Claude Code-credentials' "$T/security.log"; ok $? "diag: o cofre recebeu UMA consulta, 'find-generic-password -s' SEM -w/-g (só existe/não existe)"
  [ "$(nrun)" = 0 ] && [ "$(nload)" = 0 ] && [ ! -e "$T/state/m/running/w-remote-m-9" ]; ok $? "diag: depois da recusa o diag e o marcador do cofre não sobram em run/ e o agente não fica carregado"
  # --- o cofre tem três respostas, e "não sei" não vira "ausente" ---
  dstart out 0; [ $RC = 1 ] && has "$T/err" 'item_cofre_claude=existe (rc=0)'; ok $? "diag: cofre com o item (rc 0) → 'existe' (rc=$RC)"
  dstart out 36; [ $RC = 1 ] && has "$T/err" 'item_cofre_claude=nao-sei (rc=36)' && ! has "$T/err" 'item_cofre_claude=ausente'; ok $? "diag: rc do cofre que não é 0 nem 44 (36 = interação não permitida) → 'nao-sei', NUNCA 'ausente' (rc=$RC)"
  cfgm '{"gui_proof_s":2,"gui_wait_s":12}'; dstart out "" 10
  [ $RC = 1 ] && has "$T/err" 'DESLOGADO' && has "$T/err" 'item_cofre_claude=nao-sei (sem resposta em 5s)' && ! has "$T/err" 'não respondeu em'; ok $? "diag: cofre que não responde (diálogo esperando alguém) tem prazo de 5 s: o veredito sai, e o diag diz 'sem resposta', não 'ausente' (rc=$RC $(head -c 200 "$T/err"))"
  cfgm '{"gui_proof_s":2}'
  # --- CLAUDE_CONFIG_DIR: definida ou não, e o caminho só com caracteres de caminho ---
  dstart out 44 "" "$T/cfg dir;pwn"
  [ $RC = 1 ] && has "$T/err" "CLAUDE_CONFIG_DIR=definida:$T/cfg dirpwn" && has "$T/err" "credenciais_config_dir=$T/cfg dirpwn/.credentials.json existe=nao" && has "$T/err" 'credenciais_home='; ok $? "diag: CLAUDE_CONFIG_DIR definida aparece (e o arquivo dentro dela é olhado à parte); o que não é caractere de caminho sai do valor (rc=$RC $(head -c 200 "$T/err"))"
  # --- o arquivo de credencial: tem / não tem / não consegui olhar (três estados), sempre por stat, sem lê-lo ---
  mv "$T/home/.claude/.credentials.json" "$T/cred.keep"; dstart out 44
  [ $RC = 1 ] && has "$T/err" "credenciais_home=$T/home/.claude/.credentials.json existe=nao" && ! has "$T/err" 'existe=nao-sei'; ok $? "diag: arquivo de credencial ausente → 'existe=nao' (rc=$RC)"
  mv "$T/cred.keep" "$T/home/.claude/.credentials.json"
  if [ "$(id -u)" != 0 ]; then
    chmod 000 "$T/home/.claude/.credentials.json"; dstart out 44; chmod 600 "$T/home/.claude/.credentials.json"
    [ $RC = 1 ] && has "$T/err" "existe=sim legivel=nao tamanho_bytes=$credn"; ok $? "diag: arquivo que existe mas ESTE processo não lê → 'existe=sim legivel=nao' (rc=$RC)"
    chmod 000 "$T/home/.claude"; dstart out 44; chmod 700 "$T/home/.claude"
    [ $RC = 1 ] && has "$T/err" 'existe=nao-sei (Permission denied)' && ! grep -qE 'credenciais_home=.* existe=nao$' "$T/err"; ok $? "diag: pasta que o stat não alcança (sem permissão) → 'existe=nao-sei', NUNCA 'existe=nao' (rc=$RC $(head -c 200 "$T/err"))"
  fi
  # --- login ilegível também ganha o diag, sem a saída crua do claude ---
  dstart garbage; [ $RC = 1 ] && has "$T/err" 'não consegui ler o login' && has "$T/err" 'auth_status_rc=0' && has "$T/err" 'auth_status_campos=nenhum-campo-reconhecido' && ! has "$T/err" banana; ok $? "diag: auth status ilegível → diag com 'nenhum-campo-reconhecido' (não é 'loggedIn false') e sem a saída crua (rc=$RC)"
  dstart truerc; [ $RC = 1 ] && has "$T/err" 'auth_status_rc=1' && has "$T/err" 'auth_status_campos="loggedIn":true'; ok $? "diag: loggedIn true com rc 1 (em que não se confia) → diag mostra os dois sinais (rc=$RC)"
  # --- o diag que não deu para gravar é um 3º estado, dito (e o veredito sai mesmo assim) ---
  mkdir -p "$RR/run/${L}w-remote-m-9.agent.diag.tmp"; dstart out 44; rmdir "$RR/run/${L}w-remote-m-9.agent.diag.tmp"
  [ $RC = 1 ] && has "$T/err" 'DESLOGADO' && has "$T/err" 'diagnostico do agente: nao foi gravado' && ! has "$T/err" 'uid='; ok $? "diag: diag que não pôde ser gravado → a recusa continua com a causa e diz 'nao foi gravado' (não fica calada, nem imprime lixo) (rc=$RC)"
  # --- o que NÃO é recusa de login não consulta o cofre nem imprime diag ---
  gui_refuse "tmux do agente que não abre a sessão" 'o tmux do agente não abriu a sessão' "" "" tmux.fail; [ ! -s "$T/security.log" ] && ! has "$T/err" 'diagnostico do agente'; ok $? "diag: recusa que não é de login (o tmux do agente) NÃO consulta o cofre e não imprime diag"
  gui_refuse "plutil reprova o plist" 'plutil -lint' "" "" plutil.fail; [ ! -s "$T/security.log" ] && ! has "$T/err" 'diagnostico do agente'; ok $? "diag: plutil que reprova o plist NÃO consulta o cofre e não imprime diag"
  rm -f "$T/home/.claude/.credentials.json"; rmdir "$T/home/.claude" 2>/dev/null; lcreset
}

g_lay() {
  local st="$RR/city/settings.json" gf="$RR/guard/$GUARDF" h ln d expr sig w c nm v n1=dog-remote-m-gajoin01 pool
  setup_mbp; cfgm; mode livre
  find "$RH/.claude" -mindepth 1 -delete 2>/dev/null; rmdir "$RH/.claude" 2>/dev/null  # o notebook NÃO tem a camada de guarda no ~/.claude: o padrão é o host não ter nada ali
  # --- o que o dry-run diz ---
  fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 0 ] && jq -e --arg g "$gf" --arg s "$st" '.guard == {"layer":"session","file":$g,"settings":$s} and .would_refuse == null' "$T/out" >/dev/null; ok $? "lay: host que dorme (m) tem a camada 'session' por padrão e o dry-run diz onde ficam o guarda e as settings (no bundle) (rc=$RC $(head -c 160 "$T/err"))"
  ! grep -qF "$RH/.claude/" "$T/out"; ok $? "lay: ...e nada no dry-run aponta para dentro do ~/.claude do host"
  fresh; pv --dry-run start w-1 < <(req "$HOLD"); [ $RC = 0 ] && jq -e 'has("guard") | not' "$T/out" >/dev/null; ok $? "lay: o host padrão (o servidor Linux, sem 'sleeps') segue na camada 'home': o dry-run não traz 'guard' (rc=$RC)"
  # --- a abertura real não lê nem escreve no ~/.claude do host ---
  fresh; pv start w-remote-m-1 < <(req "$HOLD"); ok $RC "lay: start real SEM nenhum ~/.claude no host abre (a camada vem do bundle) (rc=$RC $(head -c 220 "$T/err"))"
  [ ! -e "$RH/.claude" ]; ok $? "lay: ...e o start NÃO criou o ~/.claude do host"
  pv stop w-remote-m-1 </dev/null; [ ! -e "$RH/.claude" ]; ok $? "lay: ...nem o stop"
  mkdir -p "$RH/.claude/hooks" "$RH/.claude/projects/x"; printf '{"disableAllHooks":true,"hooks":{}}' > "$RH/.claude/settings.json"; printf 'isto nao e python(' > "$RH/.claude/hooks/$GUARDF"; echo historico > "$RH/.claude/projects/x/s.jsonl"
  sig=$(tree_sig "$RH/.claude"); fresh; pv start w-remote-m-2 < <(req "$HOLD"); ok $RC "lay: ~/.claude do host ENVENENADO (disableAllHooks, guarda quebrado) não atrapalha o start: a sessão usa o do bundle (rc=$RC $(head -c 220 "$T/err"))"
  [ "$(tree_sig "$RH/.claude")" = "$sig" ]; ok $? "lay: ...e a árvore do ~/.claude do host ficou byte a byte como estava (nada escrito, nada apagado)"
  pv stop w-remote-m-2 </dev/null; [ "$(tree_sig "$RH/.claude")" = "$sig" ]; ok $? "lay: ...nem o stop mexe nela"
  chmod 000 "$RH/.claude"; fresh; pv start w-remote-m-3 < <(req "$HOLD"); w=$RC; chmod 755 "$RH/.claude"; ok $w "lay: ~/.claude do host SEM permissão nenhuma (000) → o start abre: nada ali é LIDO (rc=$w $(head -c 220 "$T/err"))"
  pv stop w-remote-m-3 </dev/null; [ "$(tree_sig "$RH/.claude")" = "$sig" ]; ok $? "lay: ...e a árvore segue intacta depois"
  # --- guarda do bundle: ausente, diferente do repositório ---
  mv "$gf" "$gf.off"; fresh; pv start w-remote-m-4 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'ausente ou diferente' && has "$T/err" 'guard-layer session' && ! has "$T/err" 'sync-guard' && mzero w-remote-m-4; ok $? "lay: guarda AUSENTE em <raiz>/guard → recusa dizendo como reinstalar o bundle (e não o sync-guard do servidor), nada aberto, nenhum lançador (rc=$RC $(head -c 200 "$T/err"))"
  mv "$gf.off" "$gf"; printf '\n# adulterado\n' >> "$gf"; fresh; pv start w-remote-m-4 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'ausente ou diferente' && mzero w-remote-m-4; ok $? "lay: guarda do bundle DIFERENTE do repositório (1 linha a mais) → recusa, nada aberto (rc=$RC)"
  install_session
  # --- settings do bundle: o --selfcheck reprova o que desliga ou enfraquece o guarda ---
  h=$(cat "$st")
  local mut='sem o || exit 2 (falha aberta)@@.hooks.PreToolUse|=map(.hooks|=map(.command|=sub(" \\|\\| exit 2$";"")))
sem o grupo de Edit/Write@@.hooks.PreToolUse|=map(select(.matcher=="Bash"))
sem o grupo de Bash@@.hooks.PreToolUse|=map(select(.matcher!="Bash"))
sem MultiEdit na lista@@.hooks.PreToolUse[1].matcher="Edit|Write|NotebookEdit"
com disableAllHooks=true@@.disableAllHooks=true
SEM o disableAllHooks:false explícito (um disableAllHooks:true pessoal ou do projeto o desligaria sem ninguém ver)@@del(.disableAllHooks)
chamando outro guarda@@.hooks.PreToolUse|=map(.hooks|=map(.command|=sub("remote-clone-guard";"outro-guard")))
com onFailure continue (a falha aberta de volta, ga-14qtcy9)@@.hooks.PreToolUse|=map(.hooks|=map(.onFailure="continue"))
com onFailure fora do enum (Block)@@.hooks.PreToolUse|=map(.hooks|=map(.onFailure="Block"))
sem hooks nenhum@@del(.hooks)'
  while IFS= read -r ln; do
    [ -n "$ln" ] || continue; d=${ln%%@@*}; expr=${ln#*@@}
    printf '%s' "$h" | jq "$expr" > "$st"; fresh
    pv start w-remote-m-5 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && mzero w-remote-m-5; ok $? "lay: settings do bundle $d → o --selfcheck reprova e nada abre (rc=$RC $(head -c 120 "$T/err"))"
  done <<< "$mut"
  printf '%s' "$h" | jq '.hooks.PreToolUse|=map(.hooks|=map(.onFailure="block"))' > "$st"; fresh
  pv start w-remote-m-5 < <(req "$HOLD"); ok $RC "lay: settings do bundle com onFailure \"block\" nos hooks do guarda (a forma que o builder gera, ga-14qtcy9) → o --selfcheck aprova e a sessão real abre (rc=$RC $(head -c 160 "$T/err"))"; pv stop w-remote-m-5 </dev/null
  printf '%s' "$h" | jq --arg rh "$RH" --arg g "$GUARDF" '.hooks.PreToolUse|=map(.hooks|=map(.command|="python3 -I \($rh)/.claude/hooks/\($g) || exit 2"))' > "$st"; fresh
  pv start w-remote-m-5 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && mzero w-remote-m-5; ok $? "lay: settings do bundle com o hook apontando para o guarda do ~/.claude do host (a camada de casa) → reprova: na sessão o guarda é o do bundle (rc=$RC)"
  printf '{ isto não é json' > "$st"; fresh; pv start w-remote-m-5 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && mzero w-remote-m-5; ok $? "lay: settings do bundle ilegíveis (JSON quebrado) → recusa"
  rm -f "$st"; fresh; pv start w-remote-m-5 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && mzero w-remote-m-5; ok $? "lay: settings do bundle AUSENTES → recusa"
  install_session; fresh; pv start w-remote-m-5 < <(req "$HOLD"); ok $RC "lay: (controle) com o bundle reinstalado o mesmo start abre (rc=$RC $(head -c 160 "$T/err"))"; pv stop w-remote-m-5 </dev/null
  # --- o COMANDO tem de carregar o settings do bundle como o ÚLTIMO --settings (é o único que o claude lê) ---
  for ln in "sem nenhum --settings@@sh -c cat" "só outro --settings@@sh -c cat sh --settings /outro/settings.json" "o do bundle e depois outro@@sh -c cat sh --settings $st --settings /outro/settings.json" "forma --settings=outro por último@@sh -c cat sh --settings $st --settings=/outro/settings.json" "--settings sem valor@@sh -c cat sh --settings" "aspas que não fecham@@sh -c 'cat sh --settings $st"; do
    d=${ln%%@@*}; c=${ln#*@@}; fresh; pv start w-remote-m-6 < <(req "$c"); [ $RC = 1 ] && has "$T/err" 'último --settings' && has "$T/err" 'guarda de clone só vale' && nossh && mzero w-remote-m-6; ok $? "lay: comando $d → a sessão real recusa dizendo o --settings que faltou, sem ssh e sem abrir (rc=$RC $(head -c 160 "$T/err"))"
  done
  for ln in "outro e depois o do bundle@@sh -c cat sh --settings /outro/settings.json --settings $st" "forma --settings=<bundle>@@sh -c cat sh --settings=$st" "inline do pool e depois o do bundle@@sh -c cat sh --settings {\"remoteControlAtStartup\":false} --settings $st"; do
    d=${ln%%@@*}; c=${ln#*@@}; fresh; pv start w-remote-m-6 < <(req "$c"); ok $RC "lay: comando $d → abre: vale o ÚLTIMO (rc=$RC $(head -c 160 "$T/err"))"; pv stop w-remote-m-6 </dev/null
  done
  pool="$CITY/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh --settings '{\"remoteControlAtStartup\":false}' --model sonnet --strict-mcp-config --dangerously-skip-permissions --effort xhigh --settings $CITY/.gc/settings.json --session-id 1a9a7c40-03ef-4caa-9a56-1b1b6e0e3a11"
  fresh; pv --dry-run start w-remote-m-0 < <(req "$pool"); c="$T/claude --settings {\"remoteControlAtStartup\":false} --model sonnet --strict-mcp-config --dangerously-skip-permissions --effort xhigh --settings $st --session-id 1a9a7c40-03ef-4caa-9a56-1b1b6e0e3a11"
  [ $RC = 0 ] && [ "$(jq -r .command "$T/out" | tr -d "'")" = "$c" ] && jq -e '.would_refuse == null' "$T/out" >/dev/null; ok $? "lay: o comando de pool do mini (lançador + --settings inline + --settings da cidade) vira claude absoluto com o settings do BUNDLE por último, e o dry-run não vê recusa (rc=$RC $(jq -r '.would_refuse // empty' "$T/out" 2>/dev/null | head -c 160))"
  fresh; pv --dry-run start w-remote-m-0 < <(req "claude --model sonnet"); [ $RC = 0 ] && jq -e '.would_refuse | strings | contains("--settings")' "$T/out" >/dev/null; ok $? "lay: ...e um claude sem --settings o dry-run já mostra como recusa (would_refuse), sem ssh (rc=$RC)"
  # --- python3 faltando ou quebrado NA PATH DA SESSÃO: a sessão não abre (falha fechada) e nada muda fora dela ---
  mkdir -p "$T/nopy" "$T/badpy"; for bn in sh cat env; do ln -sf "$(command -v $bn)" "$T/nopy/$bn"; ln -sf "$(command -v $bn)" "$T/badpy/$bn"; done
  printf '#!/bin/sh\nexit 1\n' > "$T/badpy/python3"; chmod +x "$T/badpy/python3"
  command -v python3 >/dev/null; ok $? "lay: (premissa) o python3 EXISTE no PATH do ssh deste teste: a falta abaixo é só na PATH da sessão"
  sig=$(tree_sig "$RH/.claude"); w=$(tree_sig "$RR/city")
  for ln in "python3 AUSENTE da PATH da sessão (existe na do ssh)@@nopy" "python3 QUEBRADO na PATH da sessão (sai 1)@@badpy"; do
    d=${ln%%@@*}; v=${ln#*@@}; cfgm '{"session_env":{"path":["'"$T/$v"'"],"claude":"'"$T"'/claude"}}'; zdot_put "$T/$v"; fresh; : > "$T/lc.log"
    pv start w-remote-m-7 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" 'selfcheck' && mzero w-remote-m-7; ok $? "lay: $d → a sessão real NÃO abre, nenhum lançador (rc=$RC $(head -c 160 "$T/err"))"
    [ "$(tree_sig "$RH/.claude")" = "$sig" ] && [ "$(tree_sig "$RR/city")" = "$w" ] && ! grep -q bootstrap "$T/lc.log"; ok $? "lay: ...e nada mudou fora dela (~/.claude do host, o city do bundle, nenhum agente gráfico carregado)"
  done
  cfgm; zdot_put "$T/shim-bin:/usr/bin:/bin"; fresh; pv start w-remote-m-7 < <(req "$HOLD"); ok $RC "lay: (controle) com o python3 de volta na PATH da sessão o mesmo start abre (rc=$RC $(head -c 160 "$T/err"))"; pv stop w-remote-m-7 </dev/null
  # --- config: guard_layer ---
  for v in '"x"' '""' 'true' 'null' '1' '[]' '"Session"'; do
    cfgm '{"guard_layer":'"$v"'}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'guard_layer'" && nossh; ok $? "lay: guard_layer=$v não é \"home\"/\"session\" → config recusada dizendo a chave, sem ssh (rc=$RC)"
  done
  # num host que NÃO dorme o único freio de valor ruim é a validação de tipo/valor (no que dorme, qualquer coisa que não seja "session" já recusa por outro motivo)
  for v in '"x"' '""' 'true' 'null' '1' '[]' '"Session"'; do
    cfg 3; jq --argjson v "$v" '.hosts.a.guard_layer=$v' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv --dry-run start w-1 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'guard_layer'" && nossh; ok $? "lay: guard_layer=$v num host que NÃO dorme também recusa a config dizendo a chave, sem ssh (rc=$RC)"
  done
  cfgm '{"guard_layer":"home"}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 1 ] && has "$T/err" "'guard_layer'" && has "$T/err" 'dorme' && nossh; ok $? "lay: guard_layer \"home\" num host que DORME (o notebook do dono) recusa a config: o guarda iria para o ~/.claude pessoal (rc=$RC)"
  cfgm '{"guard_layer":"session"}'; fresh; pv --dry-run start w-remote-m-0 < <(req "$HOLD"); [ $RC = 0 ] && jq -e '.guard.layer == "session"' "$T/out" >/dev/null; ok $? "lay: guard_layer \"session\" explícito no host que dorme vale (rc=$RC)"
  cfg 3; jq '.hosts.a.guard_layer="session"' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv --dry-run start w-1 < <(req "$HOLD"); [ $RC = 0 ] && jq -e '.guard.layer == "session"' "$T/out" >/dev/null; ok $? "lay: ...e um host que NÃO dorme também pode optar por 'session' (rc=$RC)"
  # --- o servidor (camada home) não muda ---
  cfg 3; install_host; find "$RR/guard" -mindepth 1 -delete 2>/dev/null; rmdir "$RR/guard" 2>/dev/null; rm -f "$st"; fresh
  pv start w-9 < <(req cat); ok $RC "lay: SERVIDOR (camada home): a sessão real abre só com o guarda e as settings do ~/.claude, SEM <raiz>/guard nem <raiz>/city/settings.json e com um comando sem --settings (rc=$RC $(head -c 200 "$T/err"))"; pv stop w-9 </dev/null
  find "$RH/.claude/hooks" -name "$GUARDF" -delete; fresh; pv start w-9 < <(req cat); [ $RC = 1 ] && has "$T/err" 'sync-guard' && ! has "$T/err" 'guard-layer'; ok $? "lay: ...e sem o guarda do ~/.claude o servidor recusa com o conserto de sempre (sync-guard) (rc=$RC)"
  install_host
  # --- o caso JUNTO: worktree do provider + ambiente da sessão (ZDOTDIR/PATH/claude absoluto) + camada de guarda, no MESMO host (o runbook: "Nenhum teste junta os dois") ---
  setup_mbp; cfgm '{"worktree_rigs":{"dog":"gascity"}}'; mode livre; wtmirror; mkdir -p "$RH/.claude"; printf '{"pessoal":true}' > "$RH/.claude/settings.json"; sig=$(tree_sig "$RH/.claude"); v=$(cksum < "$RH/.claude.json"); w=$(WTD $n1)
  fresh; pv --dry-run start $n1 < <(req "claude --model sonnet $MSET" "$CITY/.gc/agents/dogs/dog-remote-1"); [ $RC = 0 ] && jq -e --arg w "$w" --arg c "$T/claude --model sonnet $MSET" --arg p "$T/shim-bin:/usr/bin:/bin" '.host == "m" and .work_dir == $w and .command == $c and .session_env.path == $p and .guard.layer == "session" and .would_refuse == null and (.worktree.add | endswith("wt-add gascity '$n1'"))' "$T/out" >/dev/null; ok $? "lay: JUNTO — dry-run: host m, pasta = a do wt-add, claude absoluto, PATH da session_env, camada de guarda 'session', sem recusa (rc=$RC $(head -c 160 "$T/err"))"
  fresh; pv start $n1 < <(req "sh -c 'pwd -P > $T/j.pwd; echo \$PATH > $T/j.path; echo \$ZDOTDIR \$CLAUDE_ENV_FILE > $T/j.zd; exec cat' sh $MSET" "$CITY/.gc/agents/dogs/dog-remote-1"); ok $RC "lay: JUNTO — start real abre (worktree do provider + ambiente da sessão + guarda do bundle) (rc=$RC $(head -c 250 "$T/err"))"; sleep 0.7
  [ "$(git -C "$w" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] && has "$T/rg.log" "wt-add gascity $n1 GR=$RH/gt-remote/git" && [ "$(cat "$T/j.pwd" 2>/dev/null)" = "$(cd "$w" 2>/dev/null && pwd -P)" ]; ok $? "lay: ...a sessão roda DENTRO do worktree que o wt-add criou (cwd = $(cat "$T/j.pwd" 2>/dev/null))"
  [ "$(cat "$T/j.path" 2>/dev/null)" = "$T/shim-bin:/usr/bin:/bin" ] && [ "$(cat "$T/j.zd" 2>/dev/null)" = "$RR/zdot $RR/zdot/env.sh" ]; ok $? "lay: ...com o PATH da session_env e o ZDOTDIR / CLAUDE_ENV_FILE do bundle (PATH='$(cat "$T/j.path" 2>/dev/null)' zdot='$(cat "$T/j.zd" 2>/dev/null)')"
  [ "$(tree_sig "$RH/.claude")" = "$sig" ] && [ "$(cksum < "$RH/.claude.json")" = "$v" ]; ok $? "lay: ...e nem o ~/.claude do host nem o ~/.claude.json (a confiança da pasta: worktree_prepare é falso no notebook) mudaram"
  : > "$T/rg.log"; pv stop $n1 </dev/null; [ $RC = 0 ] && mzero $n1 && has "$T/rg.log" "wt-rm gascity $n1" && [ ! -e "$w" ] && [ "$(tree_sig "$RH/.claude")" = "$sig" ]; ok $? "lay: ...e o stop derruba a sessão e recolhe o worktree limpo, sem tocar no ~/.claude do host (rc=$RC)"
  wtmirror '{"disableAllHooks":true}'; fresh; pv start $n1 < <(req "$HOLD" "$CITY/.gc/agents/dogs/dog-remote-1"); [ $RC = 1 ] && has "$T/err" 'disableAllHooks' && mzero $n1 && [ ! -e "$w" ] && has "$T/rg.log" "wt-rm gascity $n1"; ok $? "lay: JUNTO — o guarda do bundle olha o worktree JÁ criado: disableAllHooks que vem no checkout recusa a sessão e o worktree é desfeito (rc=$RC $(head -c 200 "$T/err"))"
  wtmirror; mv "$gf" "$gf.off"; fresh; pv start $n1 < <(req "$HOLD" "$CITY/.gc/agents/dogs/dog-remote-1"); [ $RC = 1 ] && has "$T/err" 'ausente ou diferente' && mzero $n1 && [ ! -e "$w" ] && has "$T/rg.log" "wt-rm gascity $n1"; ok $? "lay: JUNTO — guarda do bundle ausente: a sessão não abre e o worktree que o start tinha criado é desfeito (rc=$RC)"
  mv "$gf.off" "$gf"; [ "$(tree_sig "$RH/.claude")" = "$sig" ]; ok $? "lay: ...e o ~/.claude do host continua como estava"
  cfg 3; install_host
}

# --- prep (ga-2hd02v.1.5.9): o start grava a identidade git e a confiança da pasta POR WORKTREE; qualquer falha = o start falha e nada abre ---
mkmirror() {  # mkmirror — espelho BARE do servidor (<home>/gt-remote/git/gascity/repo.git) com 1 commit e nenhum worktree; ~/.claude.json do host com a conta e um projeto alheio
  local g=$RH/gt-remote/git/gascity; find "$RH/gt-remote" -mindepth 1 -delete 2>/dev/null; find "$T/seed" -mindepth 1 -delete 2>/dev/null; mkdir -p "$g" "$T/seed"
  git init -q "$T/seed/s" && git -C "$T/seed/s" -c user.name=seed -c user.email=seed@x commit -q --allow-empty -m seed && git clone -q --bare "$T/seed/s" "$g/repo.git"
  printf '{"userID":"u-123","projects":{"/alheio":{"hasTrustDialogAccepted":false,"keep":1}}}' > "$RH/.claude.json"; chmod 600 "$RH/.claude.json"
}
wtadd() { git -C "$RH/gt-remote/git/gascity/repo.git" worktree add -q --detach "../wt/$1" >/dev/null 2>&1; }  # wtadd NOME → $RH/gt-remote/git/gascity/wt/NOME
WTD() { echo "$RH/gt-remote/git/gascity/wt/$1"; }
sess_zero() { [ "$(count)" = 0 ] && [ ! -e "$RR/run/$1.sh" ]; }  # nada aberto e nenhum lançador deixado
g_prep() {
  local nm=remote-e2e-1 w
  cfg 3 25 '{"worktree_prepare":true}'; install_host; mkmirror; wtadd s1; w=$(WTD s1); fresh
  pv start $nm < <(req cat "$w"); ok $RC "prep: start numa pasta que é worktree do espelho BARE abre (rc=$RC $(head -c 250 "$T/err"))"
  [ "$(git -C "$w" config --get user.name)" = "$nm" ] && [ "$(git -C "$w" config --get user.email)" = "$nm@gastown.invalid" ]; ok $? "prep: ...com a identidade git da sessão (user.name = o nome da sessão, e-mail @gastown.invalid) valendo no worktree"
  git -C "$w" commit -q --allow-empty -m "da sessão" 2>"$T/gerr"; [ "$(git -C "$w" log -1 --format='%an <%ae>')" = "$nm <$nm@gastown.invalid>" ]; ok $? "prep: ...e um commit feito DENTRO do worktree sai com o autor certo (o espelho bare não quebra o commit: $(head -c 120 "$T/gerr"))"
  jq -e --arg w "$w" '.projects[$w] == {"hasTrustDialogAccepted":true,"hasCompletedProjectOnboarding":true,"allowedTools":[]}' "$RH/.claude.json" >/dev/null; ok $? "prep: ...e a pasta pré-confiada em ~/.claude.json do host (sem diálogo de confiança)"
  jq -e '.userID == "u-123" and .projects["/alheio"] == {"hasTrustDialogAccepted":false,"keep":1}' "$RH/.claude.json" >/dev/null; ok $? "prep: ...sem mexer no resto do arquivo (conta, projeto alheio com a confiança dele)"
  [ "$(python3 -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$RH/.claude.json")" = 0o600 ]; ok $? "prep: ...e o modo 600 do ~/.claude.json se mantém (a troca atômica não afrouxa o arquivo da conta)"
  local rg=$RH/gt-remote/git/gascity/repo.git
  [ -z "$(git config --file "$rg/config" --get core.bare)" ] && [ "$(git config --file "$rg/config.worktree" --get core.bare)" = true ] && [ "$(git config --file "$rg/config" --get extensions.worktreeConfig)" = true ]; ok $? "prep: ...o core.bare do espelho saiu do config compartilhado e foi para o config.worktree (extensions.worktreeConfig ligado), senão o commit dos worktrees quebraria"
  pv is-running $nm </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "prep: ...e a sessão está de pé"; pv stop $nm </dev/null
  # reinício: idempotente, não duplica nada
  fresh; pv start $nm < <(req cat "$w"); ok $RC "prep: segundo start do mesmo worktree (idempotente) abre (rc=$RC)"; pv stop $nm </dev/null
  jq -e --arg w "$w" '(.projects | length) == 2' "$RH/.claude.json" >/dev/null; ok $? "prep: ...e o ~/.claude.json não ganhou entrada duplicada"
  # a identidade é POR worktree: a segunda sessão não herda nem muda a primeira
  wtadd s2; fresh; pv start prep-two < <(req cat "$(WTD s2)"); ok $RC "prep: segunda sessão em OUTRO worktree abre (rc=$RC)"; pv stop prep-two </dev/null
  [ "$(git -C "$(WTD s2)" config --get user.name)" = prep-two ] && [ "$(git -C "$w" config --get user.name)" = "$nm" ]; ok $? "prep: ...cada worktree guarda a identidade da SUA sessão (a do s1 continua remote-e2e-1)"
  # --- falhas: o start falha, nada abre, nenhum lançador, e a mensagem diz o motivo ---
  fresh; pv start prep-no < <(req cat "$RH/gt-remote/git/gascity/wt/nao-existe"); [ $RC = 1 ] && has "$T/err" 'preparo da sessão prep-no recusado' && has "$T/err" 'não existe'; ok $? "prep: pasta que NÃO existe → start falha dizendo que tem de ser um worktree já criado (rc=$RC)"
  sess_zero prep-no; ok $? "prep: ...nada aberto e a pasta NÃO foi criada pelo start" ; [ ! -e "$RH/gt-remote/git/gascity/wt/nao-existe" ]; ok $? "prep: ...(a pasta ausente não vira diretório comum)"
  mkdir -p "$RH/plain"; fresh; pv start prep-pl < <(req cat "$RH/plain"); [ $RC = 1 ] && has "$T/err" 'não é um worktree git'; ok $? "prep: pasta comum (não git) → start falha: sessão não abre sem identidade (rc=$RC)"; sess_zero prep-pl; ok $? "prep: ...nada aberto"
  wtadd s3; mv "$RH/.claude.json" "$T/claude.bak"; fresh; pv start prep-nj < <(req cat "$(WTD s3)"); [ $RC = 1 ] && has "$T/err" 'confiança da pasta' && [ ! -e "$RH/.claude.json" ]; ok $? "prep: ~/.claude.json AUSENTE → start falha e NÃO cria um arquivo no lugar do login do claude (rc=$RC)"; sess_zero prep-nj; ok $? "prep: ...nada aberto"
  printf '{ isto não é json' > "$RH/.claude.json"; cp "$RH/.claude.json" "$T/claude.bad"; fresh; pv start prep-bj < <(req cat "$(WTD s3)"); [ $RC = 1 ] && has "$T/err" 'confiança da pasta' && cmp -s "$RH/.claude.json" "$T/claude.bad"; ok $? "prep: ~/.claude.json ILEGÍVEL → start falha e o arquivo fica byte a byte como estava (rc=$RC)"; sess_zero prep-bj; ok $? "prep: ...nada aberto"
  printf '{"projects":["x"]}' > "$RH/.claude.json"; fresh; pv start prep-bl < <(req cat "$(WTD s3)"); [ $RC = 1 ] && has "$T/err" 'confiança da pasta'; ok $? "prep: ~/.claude.json com forma que não conheço (projects como lista) → start falha (rc=$RC)"; sess_zero prep-bl; ok $? "prep: ...nada aberto"
  cp "$T/claude.bak" "$RH/.claude.json"
  wtadd s4; : > "$RH/gt-remote/git/gascity/repo.git/worktrees/s4/config.worktree.lock"; fresh; pv start prep-lk < <(req cat "$(WTD s4)"); [ $RC = 1 ] && has "$T/err" 'identidade git'; ok $? "prep: identidade que o git não consegue gravar (config.worktree travado) → start falha (rc=$RC)"; sess_zero prep-lk; ok $? "prep: ...nada aberto"
  jq -e --arg w "$(WTD s4)" '.projects[$w] == null' "$RH/.claude.json" >/dev/null; ok $? "prep: ...e a confiança NÃO foi gravada (a identidade vem antes: sem ela nada mais acontece)"
  # a identidade gravada tem que ser a que VALE: um git que lê outra coisa derruba o start
  wtadd s5; mkdir -p "$T/home/.local/bin"; real=$(command -v git)
  printf '#!/bin/sh\ncase "$*" in *"config --get user.name"*) echo outra-pessoa; exit 0;; esac\nexec %s "$@"\n' "$real" > "$T/home/.local/bin/git"; chmod +x "$T/home/.local/bin/git"
  fresh; pv start prep-ot < <(req cat "$(WTD s5)"); [ $RC = 1 ] && has "$T/err" 'não ficou valendo'; ok $? "prep: identidade gravada mas que não é a que o git LÊ (outra camada a sobrepõe) → start falha (rc=$RC)"; sess_zero prep-ot; ok $? "prep: ...nada aberto"
  find "$T/home/.local/bin" -name git -delete
  # --- dry-run e configuração ---
  fresh; pv --dry-run start $nm < <(req cat "$w"); [ $RC = 0 ] && jq -e --arg w "$w" --arg n "$nm" --arg tf "$RH/.claude.json" '.prepare == {"git_user":$n,"git_email":($n+"@gastown.invalid"),"trust_file":$tf,"work_dir":$w}' "$T/out" >/dev/null; ok $? "prep: dry-run diz o que gravaria (identidade, e-mail, arquivo de confiança, pasta)"; nossh; ok $? "prep: ...sem conectar"
  cfg 3 25 '{"worktree_prepare":false}'; fresh; pv start prep-off < <(req cat "$RH/plain"); ok $RC "prep: worktree_prepare=false → pasta comum abre (o notebook do Athos tem identidade e confiança dele) (rc=$RC)"; pv stop prep-off </dev/null
  [ "$(git -C "$RH/plain" config --get user.name 2>/dev/null)" != prep-off ]; ok $? "prep: ...e nenhuma identidade foi gravada"
  cfg 3; jq 'del(.hosts.a.worktree_prepare)' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv start prep-df < <(req cat "$RH/plain"); [ $RC = 1 ] && has "$T/err" 'não é um worktree git'; ok $? "prep: SEM a chave num host sem regra de presença o preparo vale (padrão LIGADO: servidor nunca abre sem identidade) (rc=$RC)"
  setup_mbp; cfgm; fresh; pv --dry-run start w-remote-m-0 < <(req cat "$RH/plain"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = m ] && jq -e '.prepare == null' "$T/out" >/dev/null; ok $? "prep: SEM a chave num host de presença (notebook do Athos) o padrão é DESLIGADO (dry-run: prepare nulo)"
  cfgm '{"worktree_prepare":true}'; fresh; pv --dry-run start w-remote-m-0 < <(req cat "$RH/plain"); [ $RC = 0 ] && jq -e '.prepare != null' "$T/out" >/dev/null; ok $? "prep: ...e worktree_prepare=true no notebook liga (a chave explícita vale nos dois sentidos)"
  for v in '"false"' '"true"' '0' '1' 'null' '[]'; do
    cfg 3; jq ".hosts.a.worktree_prepare=$v" "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv start prep-cf < <(req cat "$RH/plain"); [ $RC = 1 ] && has "$T/err" "'worktree_prepare'" && nossh; ok $? "prep: worktree_prepare=$v não é true/false → config recusada dizendo a chave, sem ssh (rc=$RC)"
  done
  cfg 3; install_host
}

# --- wt (ga-2hd02v.1.7): o start cria o worktree da sessão (wt-add) e o stop o recolhe (wt-rm) SÓ quando nada se perde; nomes de sessão que o ENGINE gera ---
RGBIN="$RH/gt-remote/bin/hetzner-remote-git.sh"; RGREPO="$RH/gt-remote/git/gascity/repo.git"; export FAKE_RG_LOG="$T/rg.log"
install_rg() {  # um hetzner-remote-git.sh falso com o contrato do verdadeiro (GT_REMOTE_GIT + <sub> <rig> <bead>; branch worker/<bead> sobre origin/main), sem pull nem espelho; FAKE_RG_FAIL=add|rm faz falhar
  mkdir -p "$RH/gt-remote/bin"
  cat > "$RGBIN" <<'EOF'
#!/bin/sh
[ -n "${GT_REMOTE_GIT:-}" ] || { echo "fake hetzner-remote-git: GT_REMOTE_GIT não veio" >&2; exit 3; }
sub=${1:-}; rig=${2:-}; bead=${3:-}; r="$GT_REMOTE_GIT/$rig/repo.git"; p="$GT_REMOTE_GIT/$rig/wt/$bead"
echo "$sub $rig $bead GR=$GT_REMOTE_GIT" >> "${FAKE_RG_LOG:-/dev/null}"
case "$sub" in
  wt-add) if [ "${FAKE_RG_FAIL:-}" = addpartial ]; then  # o worktree sai criado e o checkout esparso morre (como o die 3 do script verdadeiro)
            git -C "$r" worktree add -q --no-checkout -b "worker/$bead" "$p" refs/remotes/origin/main >&2; echo "hetzner-remote-git: checkout esparso falhou em $p (de propósito)" >&2; exit 3; fi
          [ "${FAKE_RG_FAIL:-}" != add ] || { echo "hetzner-remote-git: wt-add falhou (de propósito)" >&2; exit 3; }
          [ ! -e "$p" ] || { echo "wt-add: $p já existe"; exit 0; }
          git -C "$r" worktree add -q -b "worker/$bead" "$p" refs/remotes/origin/main >&2 || exit 3
          echo "{\"bead\":\"$bead\",\"pull\":\"ok\"}";;
  wt-rm)  [ "${FAKE_RG_FAIL:-}" != rm ] || { echo "hetzner-remote-git: não removi (de propósito)" >&2; exit 3; }
          git -C "$r" worktree remove --force "$p" >&2 && git -C "$r" worktree prune && echo "wt-rm: $bead removido";;
  *) exit 2;;
esac
EOF
  chmod +x "$RGBIN"
}
wtmirror() {  # wtmirror [CONTEÚDO de .claude/settings.json no commit] → o espelho do servidor com refs/remotes/origin/main (de onde o wt-add verdadeiro parte) + o script falso
  mkmirror; local br g=$RGREPO
  if [ -n "${1:-}" ]; then
    mkdir -p "$T/seed/s/.claude"; printf '%s' "$1" > "$T/seed/s/.claude/settings.json"; br=$(git -C "$T/seed/s" symbolic-ref --short HEAD)
    git -C "$T/seed/s" add -A && git -C "$T/seed/s" -c user.name=seed -c user.email=seed@x commit -q -m cfg && git -C "$T/seed/s" push -q "$g" "HEAD:refs/heads/$br"
  fi
  git -C "$g" update-ref refs/remotes/origin/main "$(git -C "$g" rev-parse HEAD)"; install_rg; : > "$T/rg.log"
}
g_wt() {
  local n1=dog-remote-gapxi4ls n2=dog-remote-adhoc-0fc28155dd n3=dog-remote-gabroken1 n4=dog-remote-gawtrmfail w nm v ev="$T/state/a/events.jsonl" eng="$CITY/.gc/agents/dogs/dog-remote-1"
  local base='{"worktree_prepare":true,"worktree_rigs":{"dog":"gascity"}}'
  evwt() { jq -e -s --arg s "$1" --arg v "$2" 'map(select(.session==$s and .event=="stopped")) | last | .worktree | startswith($v)' "$ev" >/dev/null 2>&1; }  # evwt SESSÃO removed|kept|none: o último 'stopped' dela diz o que houve com o worktree
  tmux -L "$SOCK" kill-server 2>/dev/null; cfg 3 25 "$base"; install_host; wtmirror
  # --- dry-run ---
  fresh; pv --dry-run start $n1 < <(req cat "$eng"); w=$(WTD $n1)
  [ $RC = 0 ] && [ "$(jq -r .work_dir "$T/out")" = "$w" ] && jq -e --arg w "$w" '.worktree.rig == "gascity" and .worktree.path == $w and (.worktree.add | endswith("wt-add gascity '$n1'"))' "$T/out" >/dev/null; ok $? "wt: dry-run de sessão de pool (dog-remote-<cauda>) mostra o wt-add, o rig e a pasta do wt-add — e ignora o work_dir do template"
  nossh; ok $? "wt: ...sem conectar"
  [ "$(jq -r .worktree.start_timeout "$T/out")" = 150 ]; ok $? "wt: ...e o prazo do start sobe ao piso de 150 s (a config pedia 25 s: o wt-add puxa o espelho antes de criar)"
  cfg 3 400 "$base"; fresh; pv --dry-run start $n1 < <(req cat "$eng"); [ "$(jq -r .worktree.start_timeout "$T/out")" = 400 ]; ok $? "wt: ...e prazo de config MAIOR que o piso vale (400 s)"; cfg 3 25 "$base"
  fresh; pv --dry-run start wa-worker-remote-gaabc12 < <(req cat "$eng"); [ $RC = 0 ] && jq -e 'has("worktree") | not' "$T/out" >/dev/null && [ "$(jq -r .work_dir "$T/out")" = "$RR/city/.gc/agents/dogs/dog-remote-1" ]; ok $? "wt: dry-run de papel SEM mapa não traz 'worktree' e mantém o work_dir de sempre"
  # --- ga-do1ixn.6.1: o engine chama TODA sessão automática <template>-gawisp…; o PAPEL escolhe o rig, nunca a cauda da story ---
  local knh=kimi-worker-remote-gawisp8wtc8 knw=kimi-worker-wa-remote-gawisp8wtc8 kw warepo="$RH/gt-remote/git/whatsapp_automation/repo.git"
  git clone -q --bare "$T/seed/s" "$warepo" && git -C "$warepo" update-ref refs/remotes/origin/main "$(git -C "$warepo" rev-parse HEAD)"
  cfg 3 25 '{"worktree_prepare":true,"worktree_rigs":{"dog":"gascity","kimi-worker":"gascity","kimi-worker-wa":"whatsapp_automation"},"model_profiles":{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"moonshotai/kimi-k3.1-pro","small_model":"moonshotai/kimi-k2.7-code"}}}'
  fresh; pv --dry-run start "$knh" < <(req cat "$eng"); [ $RC = 0 ] && [ "$(jq -r .worktree.rig "$T/out")" = gascity ] && [ "$(jq -r .work_dir "$T/out")" = "$(WTD "$knh")" ]; ok $? "wt: Kimi GA com nome real <template>-gawisp… escolhe worktree do gascity (rc=$RC)"
  fresh; pv --dry-run start "$knw" < <(req "claude --x" "$eng"); kw="$RH/gt-remote/git/whatsapp_automation/wt/$knw"; [ $RC = 0 ] && [ "$(jq -r .worktree.rig "$T/out")" = whatsapp_automation ] && [ "$(jq -r .work_dir "$T/out")" = "$kw" ] && [ "$(jq -r .model_profile.model "$T/out")" = moonshotai/kimi-k3.1-pro ]; ok $? "wt: Kimi WA com o MESMO formato de nome escolhe o rig WA e herda o perfil Kimi, sem perfil duplicado (rc=$RC)"
  fresh; pv --dry-run start kimi-worker-wa-remote-adhoc-0fc28155dd < <(req cat "$eng"); [ $RC = 0 ] && [ "$(jq -r .worktree.rig "$T/out")" = whatsapp_automation ]; ok $? "wt: a cauda adhoc do engine NÃO muda o rig do papel WA (rc=$RC)"
  fresh; pv start "$knw" < <(req cat "$eng"); ok $RC "wt: start do Kimi para bead WA abre dentro do worktree do whatsapp_automation (rc=$RC $(head -c 200 "$T/err"))"
  has "$T/rg.log" "wt-add whatsapp_automation $knw" && [ "$(git -C "$kw" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; ok $? "wt: ...o wt-add recebeu o rig WA e criou o worktree no repositório dele"
  : > "$T/rg.log"; pv stop "$knw" </dev/null; [ $RC = 0 ] && [ ! -e "$kw" ] && has "$T/rg.log" "wt-rm whatsapp_automation $knw"; ok $? "wt: stop do MESMO Kimi WA reproduz a escolha do rig e recolhe o worktree WA (rc=$RC)"
  cfg 3 25 "$base"
  # --- start: cria o worktree, abre dentro dele ---
  fresh; pv start $n1 < <(req cat "$eng"); ok $RC "wt: start de sessão de pool com papel mapeado abre (rc=$RC $(head -c 250 "$T/err"))"
  [ "$(git -C "$w" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] && has "$T/rg.log" "wt-add gascity $n1 GR=$RH/gt-remote/git"; ok $? "wt: ...o worktree veio do wt-add, em <home>/gt-remote/git/<rig>/wt/<sessão>, com GT_REMOTE_GIT apontando o mesmo lugar"
  v=$(tmux -L "$SOCK" display-message -p -t "=$n1:" '#{pane_current_path}' 2>/dev/null); [ -n "$v" ] && [ "$v" = "$(cd "$w" 2>/dev/null && pwd -P)" ]; ok $? "wt: ...e a sessão abriu DENTRO dele (não no work_dir do template)"
  [ "$(count)" = 1 ] && [ ! -e "$RR/city/.gc/agents/dogs/dog-remote-1" ]; ok $? "wt: ...e a pasta do template não virou diretório no host"
  [ "$(git -C "$w" config --get user.name)" = "$n1" ] && jq -e --arg w "$w" '.projects[$w].hasTrustDialogAccepted == true' "$RH/.claude.json" >/dev/null; ok $? "wt: ...com a identidade git e a confiança da pasta gravadas (o preparo roda DEPOIS do wt-add)"
  : > "$T/rg.log"; fresh; pv start $n1 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'already exists' && [ -d "$w" ] && [ ! -s "$T/rg.log" ]; ok $? "wt: start de sessão que já existe é recusado SEM chamar o wt-add nem o wt-rm: o worktree dela fica (rc=$RC)"
  # --- stop: limpo e sem nada a publicar → recolhe ---
  v=$(git -C "$RGREPO" rev-parse -q --verify "refs/heads/worker/$n1" 2>/dev/null); [ -n "$v" ]; ok $? "wt: (antes do stop o branch worker/<sessão> existe)"
  mkdir -p "$RR/run"; printf 'saiu com 5\n' > "$RR/run/$n1.exit"  # ga-3y30i7y: a resposta do stop leva a linha EXIT (a causa) e a linha WT (o worktree); cada leitor pega a SUA
  : > "$T/rg.log"; pv stop $n1 </dev/null; [ $RC = 0 ] && [ "$(count)" = 0 ] && [ -d "$RH/gt-remote/git/gascity/wt" ] && [ ! -e "$w" ]; ok $? "wt: stop com o worktree limpo e sem nada a publicar derruba a sessão e recolhe o worktree (rc=$RC)"
  has "$T/rg.log" "wt-rm gascity $n1" && evwt $n1 removed; ok $? "wt: ...pelo wt-rm, e o evento 'stopped' diz worktree=removed"
  jq -e -s --arg s "$n1" 'map(select(.session==$s and .event=="stopped")) | last | .worktree == "removed" and .exit == "saiu com 5"' "$ev" >/dev/null 2>&1; ok $? "wt: ...e o MESMO evento traz o .exit lido ('saiu com 5'): a linha EXIT e a linha WT da mesma resposta não se confundem"
  [ -z "$(git -C "$RGREPO" rev-parse -q --verify "refs/heads/worker/$n1" 2>/dev/null)" ]; ok $? "wt: ...e o branch worker/<sessão> (nada nele que o origin não tenha) sai junto"
  # --- stop: onde há risco de perder trabalho, MANTÉM ---
  pv start $n2 < <(req cat "$eng"); ok $RC "wt: (segunda sessão, nome adhoc do engine) abre (rc=$RC $(head -c 200 "$T/err"))"; w=$(WTD $n2); echo x > "$w/novo.txt"
  : > "$T/rg.log"; pv stop $n2 </dev/null; [ $RC = 0 ] && [ "$(count)" = 0 ] && [ -f "$w/novo.txt" ] && ! has "$T/rg.log" wt-rm && evwt $n2 kept; ok $? "wt: stop com arquivo novo no worktree derruba a sessão e MANTÉM o worktree (sem wt-rm; o arquivo continua) (rc=$RC)"
  rm -f "$w/novo.txt"; git -C "$w" commit -q --allow-empty -m wip; : > "$T/rg.log"; pv stop $n2 </dev/null
  [ $RC = 0 ] && [ -d "$w" ] && ! has "$T/rg.log" wt-rm && evwt $n2 kept; ok $? "wt: stop com commit que o origin não tem MANTÉM o worktree (rc=$RC)"
  git -C "$RGREPO" update-ref "refs/remotes/origin/worker/$n2" "$(git -C "$w" rev-parse HEAD)"; : > "$T/rg.log"; pv stop $n2 </dev/null
  [ $RC = 0 ] && [ ! -e "$w" ] && has "$T/rg.log" "wt-rm gascity $n2" && evwt $n2 removed; ok $? "wt: ...e depois que o origin tem o commit, o MESMO stop (repetido: idempotente) recolhe o worktree (rc=$RC)"
  pv start $n3 < <(req cat "$eng"); w=$(WTD $n3); printf 'gitdir: /nao/existe\n' > "$w/.git"; : > "$T/rg.log"; pv stop $n3 </dev/null
  [ $RC = 0 ] && [ -d "$w" ] && ! has "$T/rg.log" wt-rm && evwt $n3 kept; ok $? "wt: git que NÃO consegue ler o worktree → MANTÉM (não consegui saber nunca vira 'limpo') (rc=$RC)"
  pv start $n4 < <(req cat "$eng"); w=$(WTD $n4); : > "$T/rg.log"; FAKE_RG_FAIL=rm pv stop $n4 </dev/null
  [ $RC = 0 ] && [ "$(count)" = 0 ] && [ -d "$w" ] && evwt $n4 kept; ok $? "wt: wt-rm que falha NÃO derruba o stop: a sessão parou, o worktree fica e o evento diz kept (rc=$RC $(head -c 200 "$T/err"))"
  pv stop dog-remote-gaghost0 </dev/null; [ $RC = 0 ] && evwt dog-remote-gaghost0 none; ok $? "wt: stop de sessão que nunca teve worktree sai 0 e o evento diz none (rc=$RC)"
  : > "$T/rg.log"; pv stop wa-worker-remote-gaabc12 </dev/null; [ $RC = 0 ] && [ ! -s "$T/rg.log" ]; ok $? "wt: stop de papel SEM mapa não toca no wt-rm (como antes) (rc=$RC)"
  pv --dry-run stop wa-worker-remote-gaabc12 </dev/null; ! has "$T/out" wtclean; ok $? "wt: ...e o script do stop dele não leva o recolhimento"
  # --- start que falha depois de criar o worktree: desfaz; antes de criar: não cria ---
  wtmirror; w=$(WTD dog-remote-gaaddfail); FAKE_RG_FAIL=add pv start dog-remote-gaaddfail < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'wt-add' && sess_zero dog-remote-gaaddfail && [ ! -e "$w" ]; ok $? "wt: wt-add que falha derruba o start dizendo qual: nada aberto, nenhum worktree (rc=$RC)"
  cfg 3 25 '{"worktree_prepare":false,"worktree_rigs":{"dog":"gascity"}}'; wtmirror; w=$(WTD dog-remote-gaaddfail2); FAKE_RG_FAIL=add pv start dog-remote-gaaddfail2 < <(req cat "$eng")
  [ $RC = 1 ] && has "$T/err" 'wt-add' && sess_zero dog-remote-gaaddfail2 && [ ! -e "$w" ]; ok $? "wt: ...e MESMO sem o preparo (worktree_prepare=false, onde nada mais confere a pasta) o wt-add que falha derruba o start: a pasta não vira um diretório comum com a sessão dentro (rc=$RC)"; cfg 3 25 "$base"
  # --- ga-dzexg3i: a recusa do preparo vira evento refused (o placar lê events.jsonl); helper do wt-add por host (worktree_bin/worktree_git), padrão = o do Hetzner ---
  refev() { jq -e -s --arg s "$1" 'map(select(.session==$s and .event=="refused" and (.reason | startswith("preparo do worktree")))) | length == 1' "$ev" >/dev/null 2>&1; }  # refev SESSÃO: exatamente 1 refused de preparo dela
  wtmirror; FAKE_RG_FAIL=add pv start dog-remote-gaadevt01 < <(req cat "$eng"); [ $RC = 1 ] && refev dog-remote-gaadevt01; ok $? "wt: wt-add que falha grava o evento refused 'preparo do worktree' (antes só ia ao log e o placar via 0 recusa) (rc=$RC)"
  wtmirror; rm -f "$RGBIN"; pv start dog-remote-gamissbin1 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'wt-add' && sess_zero dog-remote-gamissbin1 && refev dog-remote-gamissbin1; ok $? "wt: helper do wt-add AUSENTE no host (o incidente do MBP, 24-25/11) recusa o start e grava refused (rc=$RC $(head -c 160 "$T/err"))"; install_rg
  local mb="$RH/mbp-wt" nm1=dog-remote-gambp0001 nm2=dog-remote-gambp0002
  mkdir -p "$mb/bin"; cp "$RGBIN" "$mb/bin/mbp-git.sh"; ln -sfn "$RH/gt-remote/git" "$mb/git"; rm -f "$RGBIN"
  cfg 3 25 "$(jq -nc --arg b "$mb/bin/mbp-git.sh" --arg g "$mb/git" '{worktree_prepare:true,worktree_rigs:{dog:"gascity"},worktree_bin:$b,worktree_git:$g}')"; : > "$T/rg.log"
  fresh; pv --dry-run start $nm1 < <(req cat "$eng"); [ $RC = 0 ] && jq -e --arg b "$mb/bin/mbp-git.sh" --arg p "$mb/git/gascity/wt/$nm1" '(.worktree.add | startswith($b + " wt-add")) and (.worktree.rm | startswith($b + " wt-rm")) and .worktree.path == $p and .work_dir == $p' "$T/out" >/dev/null; ok $? "wt: worktree_bin/worktree_git no dry-run: wt-add, wt-rm e a pasta saem do helper e da raiz do host (rc=$RC)"
  wtmirror; rm -f "$RGBIN"; pv start $nm1 < <(req cat "$eng"); [ $RC = 0 ] && [ -d "$mb/git/gascity/wt/$nm1" ] && has "$T/rg.log" "wt-add gascity $nm1 GR=$mb/git"; ok $? "wt: ...e o start usa o helper do host (o do Hetzner nem existe aqui) com GT_REMOTE_GIT = worktree_git (rc=$RC $(head -c 160 "$T/err"))"
  : > "$T/rg.log"; pv stop $nm1 </dev/null; [ $RC = 0 ] && has "$T/rg.log" "wt-rm gascity $nm1 GR=$mb/git"; ok $? "wt: ...e o stop recolhe pelo MESMO helper (rc=$RC)"
  for v in 'worktree_bin="rel/helper.sh"' 'worktree_bin=5' 'worktree_bin="/a b"' 'worktree_bin="-x"' 'worktree_git="rel/git"' 'worktree_git=["/x"]' 'worktree_git="/"'; do
    cfg 3 25 "$base"; jq ".hosts.a.${v%%=*}=${v#*=}" "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv start dog-remote-gacf0002 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" "'${v%%=*}'" && nossh; ok $? "wt: $v → config recusada dizendo a chave, sem ssh (rc=$RC)"
  done
  cfg 3 25 "$base"; install_rg
  wtmirror '{"disableAllHooks":true}'; w=$(WTD dog-remote-gaguard01); pv start dog-remote-gaguard01 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'disableAllHooks' && sess_zero dog-remote-gaguard01; ok $? "wt: o guarda de clone olha o worktree JÁ criado: disableAllHooks que vem no checkout recusa a sessão real (rc=$RC $(head -c 200 "$T/err"))"
  [ ! -e "$w" ] && has "$T/rg.log" "wt-rm gascity dog-remote-gaguard01"; ok $? "wt: ...e o worktree que o start tinha criado é desfeito (wt-rm)"
  wtmirror; w=$(WTD dog-remote-gaprep001); cp "$RH/.claude.json" "$T/claude.ok"; printf '{ nao e json' > "$RH/.claude.json"; pv start dog-remote-gaprep001 < <(req cat "$eng")
  [ $RC = 1 ] && has "$T/err" 'confiança da pasta' && sess_zero dog-remote-gaprep001 && [ ! -e "$w" ] && has "$T/rg.log" "wt-rm gascity dog-remote-gaprep001"; ok $? "wt: preparo que falha depois do wt-add (confiança da pasta) derruba o start e desfaz o worktree (rc=$RC)"; cp "$T/claude.ok" "$RH/.claude.json"
  cfg 1 25 "$base"; wtmirror; pv start dog-remote-gacap0001 < <(req cat "$eng"); ok $RC "wt: (teto 1) primeira sessão abre"; : > "$T/rg.log"; pv start dog-remote-gacap0002 < <(req cat "$eng")
  [ $RC = 1 ] && has "$T/err" 'no teto' && ! has "$T/rg.log" "dog-remote-gacap0002" && [ ! -e "$(WTD dog-remote-gacap0002)" ]; ok $? "wt: host no teto recusa ANTES de criar o worktree (nenhum wt-add) (rc=$RC)"; pv stop dog-remote-gacap0001 </dev/null
  # --- sem a chave / papel sem mapa / nome impróprio / chave inválida: como hoje, ou recusa sem ssh ---
  cfg 3 25 '{"worktree_prepare":true}'; wtmirror; pv start dog-remote-gaplain01 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'não existe' && ! has "$T/rg.log" wt-add; ok $? "wt: SEM worktree_rigs o start é o de hoje (a pasta tem que existir) e não chama o wt-add (rc=$RC)"
  cfg 3 25 "$base"; pv start wa-worker-remote-gaplain02 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'não existe' && ! has "$T/rg.log" wt-add; ok $? "wt: papel que não está no mapa (wa-worker) também é o de hoje (rc=$RC)"
  fresh; pv start dog-remote-GAUP < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'worktree' && nossh; ok $? "wt: nome que não serve de nome de worktree (maiúscula) recusa SEM ssh (rc=$RC)"
  for v in '{"dog":"Bad Rig"}' '["dog"]' '{"dog":1}' '"dog"' '{"Dog":"gascity"}' '{"dog":"gascity/x"}' '{"kimi-worker":{"ga":"gascity"}}' '{"kimi-worker":{"ga":1}}' '{"kimi-worker":{"wa":"gascity/x"}}' '{"kimi-worker":{"xx":"gascity"}}' '{"kimi-worker":[]}' '{"kimi-worker":{"ga":"gascity","wa":null}}'; do
    cfg 3 25 "$base"; jq ".hosts.a.worktree_rigs=$v" "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv start dog-remote-gacf0001 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" "'worktree_rigs'" && nossh; ok $? "wt: worktree_rigs=$v → config recusada dizendo a chave, sem ssh (rc=$RC)"
  done
  # --- nomes que o ENGINE gera: <modelo>-<cauda-da-bead> e <modelo>-adhoc-<10>; o pedido de host continua recusando host desconhecido ---
  cfg 3 25 "$base"
  for nm in dog-remote-gapxi4ls dog-remote-adhoc-0fc28155dd dog-remote-1 w-remote-zzz; do fresh; pv --dry-run start $nm < <(req cat "$eng"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = a ]; ok $? "wt: nome '$nm' → host padrão (cauda de bead / adhoc / número / fim de nome), não pedido de host (rc=$RC $(head -c 160 "$T/err"))"; done
  fresh; pv --dry-run start w-remote-zzz-1 < <(req cat "$eng"); [ $RC = 1 ] && has "$T/err" 'zzz' && nossh; ok $? "wt: 'w-remote-zzz-1' (host pedido fora da config) continua recusando (rc=$RC)"
  fresh; pv --dry-run start w-remote-b-1 < <(req cat "$eng"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = b ]; ok $? "wt: 'w-remote-b-1' (host da config) continua indo para esse host (rc=$RC)"
  # --- identidade do atalho: o identity_pattern do runbook casa com o que o engine gera para o dog-remote, e só com isso ---
  local doc="$HERE/../docs/runbooks/gc-session-ssh.md" rx; rx=$(sed -n 's/^IDENTITY_PATTERN=//p' "$doc" 2>/dev/null)
  [ "$(printf '%s\n' "$rx" | grep -c .)" = 1 ]; ok $? "wt: o runbook traz UM identity_pattern canônico (linha IDENTITY_PATTERN=…)"
  python3 -I - "$rx" <<'PY'; ok $? "wt: o identity_pattern casa com alias/template/sessão que o engine gera (dog-remote-1, dog-remote, dog-remote-gapxi4ls, dog-remote-adhoc-…, e o kimi-worker-remote da ga-do1ixn.5) e recusa os locais, os de outro papel e as misturas"
import re, sys
rx = re.compile(sys.argv[1])  # vazio ou inválido → o programa cai (rc ≠ 0) e o teste reprova
yes = ["remote-e2e-1", "kimi-worker-remote", "kimi-worker-remote-1", "kimi-worker-remote-gawispabc12", "kimi-worker-remote-adhoc-0fc28155dd", "kimi-worker-wa-remote", "kimi-worker-wa-remote-1", "kimi-worker-wa-remote-gawisp8wtc8", "kimi-worker-wa-remote-adhoc-0fc28155dd", "dog-remote", "dog-remote-1", "dog-remote-gapxi4ls", "dog-remote-adhoc-0fc28155dd", "gate-reviewer-remote-2", "gate-reviewer-remote-adhoc-48ac5cece9", "wa-worker-remote-adhoc-1254849098", "wa-worker-remote-gawisp79e1", "ps-worker-remote", "ps-worker-remote-1", "ps-worker-remote-gaabc1234", "ps-worker-remote-adhoc-1254849098"]
no = ["kimi-worker-1", "kimi-remote-1", "kimi-worker-remote-", "kimi-worker-remote-adhoc-", "kimi-worker-wa-1", "kimi-worker-wa-remote-", "kimi-worker-wa-remote-gawisp8wtc8-x", "gastown.dog-4", "dog-gapxi4ls", "gastown.mayor", "dog", "mayor-remote-1", "dog-remote-", "dog-remote-a", "dog-remote-adhoc-", "dog-remote-adhoc-12345678901", "dog-remote-gapxi4ls-x", "dog-remote/../x", "x-dog-remote-1", "remote-e2e-2", "ps-worker-1", "ps-worker", "ps-remote-1", "ps-worker-remote-", "ps-worker-remote-adhoc-"]
bad = [x for x in yes if not rx.fullmatch(x)] + [x for x in no if rx.fullmatch(x)]
print("fora do esperado:", bad, file=sys.stderr) if bad else None
sys.exit(1 if bad else 0)
PY
  # --- 1.8: acabamentos do veredito do gate da 1.7 ---
  cfg 3 2 "$base"; wtmirror; pv start dog-remote-gafloor01 < <(req cat "$eng"); ok $RC "wt: (1.8) start com prazo de config 2 s abre (vale o piso de 150 s) (rc=$RC $(head -c 160 "$T/err"))"
  FAKE_SSH_DELAY=4 pv stop dog-remote-gafloor01 </dev/null; [ $RC = 0 ] && [ "$(count)" = 0 ] && evwt dog-remote-gafloor01 removed; ok $? "wt: ...e o stop de sessão com worktree também leva piso de prazo: ssh lento (4 s) com prazo de config 2 s ainda termina, recolhe e sai 0 (rc=$RC $(head -c 160 "$T/err"))"
  FAKE_SSH_DELAY=4 pv stop wa-worker-remote-gafloor02 </dev/null; [ $RC = 1 ] && has "$T/err" 'não respondeu'; ok $? "wt: ...e o stop de papel SEM worktree segue com o prazo da config (estoura em 2 s e diz o host): o piso é só de quem recolhe worktree (rc=$RC)"
  cfg 3 25 '{"worktree_prepare":false}'; mkdir -p "$RH/plain"; pv start dog-remote-UPPER1 < <(req cat "$RH/plain"); ok $RC "wt: (sessão aberta ANTES de existir o mapa, com nome que não serve de nome de worktree) abre (rc=$RC)"
  cfg 3 25 "$base"; pv stop dog-remote-UPPER1 </dev/null; [ $RC = 0 ] && [ "$(count)" = 0 ] && has "$T/state/a/session-ssh.log" 'stop dog-remote-UPPER1' && has "$T/state/a/session-ssh.log" 'sem recolhimento'; ok $? "wt: ...com o mapa ligado, o stop dela DERRUBA a sessão do mesmo jeito (sem recolher worktree) e o log diz por quê — nome impróprio nunca impede o stop (rc=$RC $(head -c 160 "$T/err"))"
  wtmirror; w=$(WTD dog-remote-gapartial1); FAKE_RG_FAIL=addpartial pv start dog-remote-gapartial1 < <(req cat "$eng")
  [ $RC = 1 ] && sess_zero dog-remote-gapartial1 && [ ! -e "$w" ] && [ -z "$(git -C "$RGREPO" rev-parse -q --verify refs/heads/worker/dog-remote-gapartial1 2>/dev/null)" ]; ok $? "wt: wt-add que morre DEPOIS de criar o worktree (checkout esparso) → o start desfaz o que criou: nem pasta nem branch sobram, e o retry da mesma bead não bate em 'incompleto' (rc=$RC)"
  wtmirror; w=$(WTD dog-remote-gapre0001); git -C "$RGREPO" worktree add -q -b worker/dog-remote-gapre0001 "$w" refs/remotes/origin/main; echo guardado > "$w/precioso.txt"; FAKE_RG_FAIL=add pv start dog-remote-gapre0001 < <(req cat "$eng")
  [ $RC = 1 ] && [ -f "$w/precioso.txt" ] && [ -n "$(git -C "$RGREPO" rev-parse -q --verify refs/heads/worker/dog-remote-gapre0001 2>/dev/null)" ]; ok $? "wt: wt-add que falha numa pasta que JÁ existia antes do start NÃO a desfaz (o desfazer é só do que este start criou) (rc=$RC)"
  wtmirror; pv start dog-remote-gawarn001 < <(req cat "$eng"); ok $RC "wt: (sessão para o aviso do git) abre (rc=$RC)"; w=$(WTD dog-remote-gawarn001); mkdir -p "$T/home/.local/bin"; v=$(command -v git)
  printf '#!/bin/sh\ncase "$*" in *"status --porcelain"*) echo "warning: aviso inofensivo do git" >&2;; esac\nexec %s "$@"\n' "$v" > "$T/home/.local/bin/git"; chmod +x "$T/home/.local/bin/git"
  : > "$T/rg.log"; pv stop dog-remote-gawarn001 </dev/null; [ $RC = 0 ] && [ -d "$w" ] && ! has "$T/rg.log" wt-rm && evwt dog-remote-gawarn001 kept && has "$ev" 'avisou'; ok $? "wt: git que AVISA em stderr ao ler o worktree (rc 0: pode não ter olhado parte da árvore) → o worktree é MANTIDO, com o motivo 'avisou' e não 'alteração': 'não consegui saber' nunca vira 'limpo' (rc=$RC)"
  find "$T/home/.local/bin" -name git -delete; pv stop dog-remote-gawarn001 </dev/null; [ $RC = 0 ] && [ ! -e "$w" ] && evwt dog-remote-gawarn001 removed; ok $? "wt: ...e sem o aviso o MESMO stop (repetido) recolhe o worktree limpo (rc=$RC)"
  [ -n "$(sed -n 's/.*\(gracefulStopAll\).*/\1/p' "$HERE/../docs/runbooks/hetzner-hardening.md" | head -1)" ] && [ -n "$(sed -n 's/.*\(gracefulStopAll\).*/\1/p' "$doc" | head -1)" ]; ok $? "wt: os dois runbooks avisam que trocar [session] provider para hybrid derruba TODAS as sessões em execução (gracefulStopAll) — não existe 'recarga suave' para elas"
  # --- contrato com o script de verdade: o caminho que o provider calcula é o que o hetzner-remote-git.sh monta ---
  grep -qF 'GR=${GT_REMOTE_GIT:-$HOME/gt-remote/git}' "$HERE/hetzner-remote-git.sh" && grep -qF 'path="$GR/$RIG/wt/$bead"' "$HERE/hetzner-remote-git.sh" && grep -qF 'g() { git -C "$GR/$RIG/repo.git" "$@"; }' "$HERE/hetzner-remote-git.sh"; ok $? "wt: contrato: <git>/<rig>/wt/<sessão> e <git>/<rig>/repo.git são o que o hetzner-remote-git.sh monta"
  grep -qF "RE_RIG='^[a-z][a-z0-9_-]{0,40}\$'; RE_BEAD='^[a-z0-9][a-z0-9._-]{0,60}\$'" "$HERE/hetzner-remote-git.sh"; ok $? "wt: contrato: os formatos de rig e de nome de worktree que o provider valida são os do script"
  cfg 3; install_host
}

g_acct() {  # a sessão claude do host nasce na conta 'current' do pool do mini (ga-2hd02v.7.1): a chave é lida NO MINI pelo `secret` e vai só pela entrada padrão do ssh
  local KA=sk-ant-FAKEalfa-0123456789abcdef KB=sk-ant-FAKEbeta-0123456789abcdef pool="$T/pool.json" vault="$T/vault" sl="$T/secret.log" extra mode bad x r1
  extra=$(jq -n --arg f "$pool" --arg s "$T/bin/secret" '{claude_account:{current_file:$f,secret:$s}}')
  mkdir -p "$vault" "$T/tmp" "$T/home/.local/bin"; : > "$sl"
  printf '%s\n' "$KA" > "$vault/claude-oauth-token-alfa@example.test"; printf '%s\n' "$KB" > "$vault/claude-oauth-token-beta@example.test"
  # o "secret" do cofre: um arquivo por item em $FAKE_VAULT; FAKE_SECRET_MODE simula cofre fechado (rc 1, com chaves-isca em stdout e stderr), item ausente (rc 4) e saída sem forma de chave
  cat > "$T/bin/secret" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${FAKE_SECRET_LOG:-/dev/null}"
case "${FAKE_SECRET_MODE:-}" in
  locked) echo "sk-ant-DECOYOUT0000000000000000"; echo "Error: vault is locked sk-ant-DECOYERR0000000000000000" >&2; exit 1;;
  notfound) echo "Not found: $1" >&2; exit 4;;
  garbage) echo "naoeumachave-0123456789abcdef"; exit 0;;
  rc4other) echo "erro qualquer" >&2; exit 4;;
  spaced) echo "sk-ant-FAKEspaced 0123456789abcdef"; exit 0;;
esac
[ -f "$FAKE_VAULT/$1" ] || { echo "Not found: $1" >&2; exit 4; }
cat "$FAKE_VAULT/$1"
EOF
  chmod +x "$T/bin/secret"
  printf '#!/bin/sh\nprintf %%s "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}" > "$1"\nexec cat\n' > "$T/home/.local/bin/claude"; chmod +x "$T/home/.local/bin/claude"  # o claude do "host": grava a env que recebeu
  export FAKE_VAULT="$vault" FAKE_SECRET_LOG="$sl"
  setpool() { printf '{"current":"%s","since":"2026-10-20T20:00:00Z","reason":"selftest"}\n' "$1" > "$pool"; }
  leaks() {  # 0 = a chave $1 apareceu em algum lugar por onde NÃO pode passar (argv do ssh, saída, estado/log do mini, disco do host, ps, scrollback, ambiente do tmux)
    local k="$1" s found=1
    for s in "$T/ssh.log" "$T/out" "$T/err" "$sl"; do has "$s" "$k" && found=0; done
    grep -rqF "$k" "$T/state" "$RR" "$RH" "$T/tmp" 2>/dev/null && found=0
    ps -eo args= | grep -F "$k" | grep -vF grep | grep -q . && found=0
    for s in $(tmux -L "$SOCK" list-sessions -F '#{session_name}' 2>/dev/null); do tmux -L "$SOCK" capture-pane -p -S - -t "=$s:" 2>/dev/null | grep -qF "$k" && found=0; done
    tmux -L "$SOCK" show-environment -g 2>/dev/null | grep -qF "$k" && found=0
    return $found
  }
  setpool alfa@example.test; cfg 3 25 "$extra"; fresh
  pv --dry-run start remote-test-ac1 < <(req "claude $T/ac1.out"); r1=$RC
  [ $r1 = 0 ] && [ "$(jq -r '.claude_account.current' "$T/out")" = alfa@example.test ] && [ ! -s "$sl" ] && ! has "$T/out" "$KA" && nossh; ok $? "acct: dry-run diz de qual conta seria a chave, NÃO lê o cofre e não mostra chave nenhuma (rc=$r1)"
  jq -r '.launcher[]' "$T/out" | grep -qE "^CLAUDE_CODE_OAUTH_TOKEN='<chave da conta atual do pool: não lida no dry-run>' sh -c " && ! has "$T/out" 'export CLAUDE_CODE_OAUTH_TOKEN'; ok $? "acct: a chave entra como prefixo do comando final do lançador (só o claude a herda), não como export"
  fresh; TMPDIR="$T/tmp" pv start remote-test-ac1 < <(req "claude $T/ac1.out"); ok $RC "acct: start de sessão claude abre (rc=$RC $(head -c 200 "$T/err"))"
  [ "$(cat "$T/ac1.out" 2>/dev/null)" = "$KA" ]; ok $? "acct: a sessão do host nasce com CLAUDE_CODE_OAUTH_TOKEN = a chave da conta current do pool (alfa)"
  [ "$(grep -c . "$sl")" = 1 ] && has "$sl" "claude-oauth-token-alfa@example.test"; ok $? "acct: o cofre foi lido UMA vez, pelo item da conta atual"
  ! leaks "$KA"; ok $? "acct: a chave não aparece no argv do ssh, na saída, no estado/log do mini, no disco do host, no ps, no scrollback nem no ambiente do tmux"
  printf '%s' "$KA" > "$T/tmp/controle"; leaks "$KA"; r1=$?; rm -f "$T/tmp/controle"; ok $r1 "acct: (controle positivo) a varredura de vazamento acusa a chave quando ela está de fato no disco do host"
  setpool beta@example.test; fresh; TMPDIR="$T/tmp" pv start remote-test-ac2 < <(req "claude $T/ac2.out"); r1=$RC
  [ $r1 = 0 ] && [ "$(cat "$T/ac2.out" 2>/dev/null)" = "$KB" ]; ok $? "acct: o pool do mini trocou de conta → a sessão NOVA nasce com a chave da conta nova (beta) (rc=$r1)"
  ! leaks "$KB"; ok $? "acct: ...e a chave da conta nova também não vaza"
  for mode in locked notfound garbage spaced rc4other; do
    : > "$sl"; fresh; FAKE_SECRET_MODE=$mode pv start remote-test-ac3 < <(req "claude $T/ac3.out"); r1=$RC
    [ $r1 = 1 ] && nossh && has "$T/err" 'gc-session-ssh start: ' && [ ! -e "$T/ac3.out" ] && [ "$(count)" = 2 ] && ! has "$T/err" DECOY && ! has "$T/out" DECOY && ! ls "$RR/run" 2>/dev/null | grep -q ac3; ok $? "acct: secret '$mode' → o start RECUSA (rc 1) sem ssh, sem sessão, sem lançador, sem repetir o que o secret escreveu, e NÃO cai no login fixo do nó (rc=$r1)"
  done
  FAKE_SECRET_MODE=notfound pv start remote-test-ac3 < <(req "claude $T/ac3.out"); has "$T/err" 'sem chave cadastrada' && has "$T/err" beta@example.test; ok $? "acct: conta atual SEM item no cofre → o motivo diz 'sem chave cadastrada' e a conta (não é cofre ilegível)"
  FAKE_SECRET_MODE=locked pv start remote-test-ac3 < <(req "claude $T/ac3.out"); has "$T/err" 'ilegível' && has "$T/err" beta@example.test; ok $? "acct: cofre fechado → o motivo diz 'ilegível' e a conta"
  FAKE_SECRET_MODE=rc4other pv start remote-test-ac3 < <(req "claude $T/ac3.out"); has "$T/err" 'ilegível' && ! has "$T/err" 'sem chave cadastrada'; ok $? "acct: rc 4 SEM 'Not found' no stderr não é 'sem chave cadastrada': é cofre ilegível"
  grep -q '"event": "refused"' "$T/state/a/events.jsonl" && grep -q 'chave da conta Claude beta@example.test' "$T/state/a/events.jsonl" && [ ! -e "$T/state/a/running/remote-test-ac3" ]; ok $? "acct: a recusa vira evento refused (placar do host) com a conta, e a sessão não fica registrada como aberta"
  for bad in AUSENTE '{' '[]' '{}' '{"current":""}' '{"current":5}' '{"current":"a b@x.test"}' '{"current":"-x@y.test"}' '{"current":"x@y.test\nz"}' '{"current":"nao-e-email"}'; do
    if [ "$bad" = AUSENTE ]; then rm -f "$pool"; else printf '%s\n' "$bad" > "$pool"; fi
    : > "$sl"; fresh; pv start remote-test-ac4 < <(req "claude $T/ac4.out"); r1=$RC
    [ $r1 = 1 ] && nossh && [ ! -s "$sl" ] && [ ! -e "$T/ac4.out" ] && has "$T/err" 'conta atual'; ok $? "acct: arquivo do pool $bad → recusa (rc 1) dizendo que não sabe a conta atual, sem ssh e sem tocar no cofre (rc=$r1)"
  done
  setpool alfa@example.test; : > "$sl"; FAKE_SECRET_MODE=locked pv start acct-cl2 < <(req "claudette x"); [ ! -s "$sl" ]; ok $? "acct: comando que só COMEÇA com 'claude' (claudette) não é o claude: o cofre não é tocado"
  jq 'del(.hosts.a.real_sessions_released_by)' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; : > "$sl"; FAKE_SECRET_MODE=locked pv start acct-real < <(req "claude x"); r1=$RC
  [ $r1 = 1 ] && has "$T/err" real_sessions_released_by && [ ! -s "$sl" ]; ok $? "acct: a política local (sessão real sem liberação) vale ANTES do cofre: recusa pela política e o cofre não é tocado (rc=$r1)"; cfg 3 25 "$extra"
  : > "$sl"; FAKE_SECRET_MODE=locked pv start acct-cat < <(req "cat"); r1=$RC
  [ $r1 = 0 ] && [ ! -s "$sl" ]; ok $? "acct: sessão que NÃO é claude não toca no cofre (nem com ele fechado) e abre normalmente (rc=$r1)"; pv stop acct-cat </dev/null
  cfg 3; : > "$sl"; fresh; pv start remote-test-ac5 < <(req "claude $T/ac5.out"); r1=$RC
  [ $r1 = 0 ] && [ "$(cat "$T/ac5.out" 2>/dev/null)" = UNSET ] && [ ! -s "$sl" ]; ok $? "acct: host SEM o bloco claude_account = como antes: nenhuma env nova e o cofre não é tocado (rc=$r1)"
  for bad in '"texto"' '[]' '{}' '{"current_file":"relativo.json"}' '{"current_file":"/x/p.json","extra":1}' '{"current_file":5}' '{"current_file":"/x/p.json","secret":"relativo"}'; do
    cfg 3 25 "{\"claude_account\":$bad}"; fresh; pv start remote-test-ac6 < <(req "claude $T/ac6.out"); r1=$RC
    [ $r1 = 1 ] && nossh && has "$T/err" 'gc-session-ssh start: host a: ' && has "$T/err" claude_account; ok $? "acct: claude_account mal formado ($bad) recusa a config nomeando a chave, sem ssh (rc=$r1)"
  done
  for x in remote-test-ac1 remote-test-ac2 remote-test-ac5; do pv stop $x </dev/null; done
  rm -f "$T/home/.local/bin/claude" "$T/bin/secret"; unset FAKE_VAULT FAKE_SECRET_LOG; cfg 3
}

g_gacct() {  # ga-w7qwl1.2.4.3: host que dorme (gui_agent) COM claude_account — o agente do domínio gráfico confere o login com a chave do cofre, no mesmo ambiente em que a sessão vai rodar
  # Medido no MBP (30/10, rodadas 3 e 4 da prova): no domínio gráfico o `claude auth status` dá loggedIn false (o item "Claude Code-credentials" do Keychain ofusca o .credentials.json) e o start era recusado
  # 'DESLOGADO' em 100% das vezes, MESMO com a chave do pool no cofre — porque a conferência rodava ANTES de a chave existir em qualquer lugar do host que não o lançador. O fake `claude` modo `tok` faz o mesmo: sem a chave na env, false.
  setup_mbp; local KA=sk-ant-FAKEalfa-0123456789abcdef pool="$T/pool.json" vault="$T/vault" sl="$T/secret.log" L=com.gascity.remote-session. extra r1 i s found N=remote-test-remote-m
  mkdir -p "$vault" "$T/tmp"; : > "$sl"; printf '%s\n' "$KA" > "$vault/claude-oauth-token-alfa@example.test"
  printf '{"current":"alfa@example.test","since":"2026-11-02T20:00:00Z","reason":"selftest"}\n' > "$pool"
  cat > "$T/bin/secret" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${FAKE_SECRET_LOG:-/dev/null}"
case "${FAKE_SECRET_MODE:-}" in
  notfound) echo "Not found: $1" >&2; exit 4;;
  locked) echo "Error: vault is locked" >&2; exit 1;;
esac
[ -f "$FAKE_VAULT/$1" ] || { echo "Not found: $1" >&2; exit 4; }
cat "$FAKE_VAULT/$1"
EOF
  chmod +x "$T/bin/secret"; export FAKE_VAULT="$vault" FAKE_SECRET_LOG="$sl"
  extra=$(jq -n --arg f "$pool" --arg s "$T/bin/secret" '{claude_account:{current_file:$f,secret:$s}}')
  gleaks() {  # 0 = a chave $1 apareceu onde NÃO pode: argv do ssh, saída, erro, estado/log do mini, <raiz> (run/ com agente, plist, veredito, diag), disco do host, ps, scrollback, ambiente do tmux do host m
    local k="$1" f found=1
    for f in "$T/ssh.log" "$T/out" "$T/err" "$sl" "$T/lc.log"; do has "$f" "$k" && found=0; done
    grep -rqF "$k" "$T/state" "$RR" "$RH" "$T/tmp" "$T/lc" 2>/dev/null && found=0
    ps -eo args= | grep -F "$k" | grep -vF grep | grep -q . && found=0
    for f in $(tmux -L "${SOCK}m" list-sessions -F '#{session_name}' 2>/dev/null); do tmux -L "${SOCK}m" capture-pane -p -S - -t "=$f:" 2>/dev/null | grep -qF "$k" && found=0; done
    tmux -L "${SOCK}m" show-environment -g 2>/dev/null | grep -qF "$k" && found=0
    return $found
  }
  cfgm "$extra"; mode livre; fresh; lcreset; mkdir -p "$T/state/m/running"; find "$T/state/m/running" -mindepth 1 -delete; : > "$T/state/m/events.jsonl"; : > "$T/state/m/session-ssh.log"
  # --- dry-run: o desenho (a conferência do agente passa pelo lançador; o lançador a atende ANTES de se apagar; o agente continua sem nenhuma chave) ---
  pv --dry-run start $N-0 < <(req "claude --x $MSET"); r1=$RC; jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"; jq -r '.launcher[]' "$T/out" > "$T/launch.out"
  [ $r1 = 0 ] && [ "$(jq -r '.claude_account.current' "$T/out")" = alfa@example.test ] && [ "$(grep -c -- '--auth-check' "$T/agent.out")" = 1 ] && grep -qF "sh $RR/run/$N-0.sh --auth-check" "$T/agent.out" && ! grep -qF '$("$cl" auth status ' "$T/agent.out"; ok $? "gacct: host gráfico com claude_account → o agente confere o login pelo lançador (sh <lançador> --auth-check), não rodando o claude solto (rc=$r1)"
  ! grep -qiE 'token|<chave|sk-ant|oauth' "$T/agent.out" && [ "$(grep -cE '(^|[;&|(] *)"\$cl"' "$T/agent.out")" = 0 ] && grep -qxF "cl=$T/claude" "$T/agent.out"; ok $? "gacct: ...e o script do agente continua sem chave, sem a palavra 'token' e sem EXECUTAR o claude (a chave só existe no lançador)"
  a=$(grep -n -- '--auth-check' "$T/launch.out" | head -1 | cut -d: -f1); b=$(grep -nxF 'rm -f -- "$0"' "$T/launch.out" | head -1 | cut -d: -f1)
  [ "$(grep -c -- '--auth-check' "$T/launch.out")" = 1 ] && [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; ok $? "gacct: o lançador atende --auth-check ANTES do 'rm -f -- \"\$0\"' (a conferência não pode apagar o lançador que a sessão ainda vai rodar) (linha ${a:-nunca} < ${b:-nunca})"
  sed -n "${a:-1}p" "$T/launch.out" | grep -qE "^if \[ \"\\\$1\" = --auth-check \]; then CLAUDE_CODE_OAUTH_TOKEN='<chave da conta atual do pool: não lida no dry-run>' $T/claude auth status; exit \\\$\?; fi\$"; ok $? "gacct: ...com a chave como PREFIXO do comando (nunca argv nem export) e o único comando é '<claude> auth status'"
  nossh && [ ! -s "$sl" ]; ok $? "gacct: o dry-run não conecta nem abre o cofre"
  [ "$(jq -r .gui_agent.login_check "$T/out")" = lancador ]; ok $? "gacct: dry-run: login_check=lancador (a conferência do agente passa pelo lançador)"
  # --- sem claude_account: tudo como antes (o agente roda o claude, o lançador não tem --auth-check) ---
  cfgm; pv --dry-run start $N-0 < <(req "claude --x $MSET"); jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"; jq -r '.launcher[]' "$T/out" > "$T/launch.out"
  grep -qF '$("$cl" auth status ' "$T/agent.out" && ! grep -q -- '--auth-check' "$T/agent.out" "$T/launch.out"; ok $? "gacct: host gráfico SEM claude_account = como antes: o agente roda o claude, e nada de --auth-check no agente nem no lançador"
  cfgm "$extra"; pv --dry-run start $N-0 < <(req "sh -c cat sh $MSET"); jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"; jq -r '.launcher[]' "$T/out" > "$T/launch.out"
  [ "$(jq -r .gui_agent.login_check "$T/out")" = dispensado ] && ! grep -qF '"$cl" auth status' "$T/agent.out" && ! grep -q -- '--auth-check' "$T/agent.out" "$T/launch.out" && [ "$(jq -r .claude_account "$T/out")" = null ]; ok $? "gacct: sessão que NÃO é claude num host com claude_account não ganha chave NEM conferência de login: login_check=dispensado, o agente não roda o claude e não há --auth-check"
  cfgm "$(jq -n --argjson e "$extra" '$e + {model_profiles:{"kimi-worker":{base_url:"https://openrouter.ai/api",secret:"openrouter-api-key",key_prefix:"sk-or-",model:"moonshotai/kimi-k3.1-pro",small_model:"moonshotai/kimi-k2.7-code"}}}')"
  pv --dry-run start kimi-worker-remote-m-1 < <(req "claude --x $MSET"); jq -r '.gui_agent.script[]' "$T/out" > "$T/agent.out"; jq -r '.launcher[]' "$T/out" > "$T/launch.out"
  grep -qF "CLAUDE_CODE_OAUTH_TOKEN='' " "$T/launch.out" && ! grep -q -- '--auth-check' "$T/agent.out" "$T/launch.out" && [ "$(jq -r .gui_agent.login_check "$T/out")" = agente ]; ok $? "gacct: sessão de perfil de modelo (OAuth VAZIO de propósito) não ganha --auth-check: conferir 'login' com a env vazia seria conferir o que ela não usa"
  cfgm "$(jq -n --argjson e "$extra" '$e + {gui_agent:false,sleeps:false}')"; pv --dry-run start $N-0 < <(req "claude --x"); jq -r '.launcher[]' "$T/out" > "$T/launch.out"
  [ $RC = 0 ] && [ "$(jq -r .gui_agent "$T/out")" = null ] && grep -q "^CLAUDE_CODE_OAUTH_TOKEN='<chave" "$T/launch.out" && ! grep -q -- '--auth-check' "$T/launch.out"; ok $? "gacct: host SEM gui_agent (o servidor) com claude_account e session_env: a chave segue no comando final e o lançador NÃO ganha --auth-check (só o agente gráfico o usa) (rc=$RC)"
  # --- ga-w7qwl1.2.4.4: o start de verdade num host SEM gui_agent não tem agente nem conferência: o evento 'started' não leva login_check (dizer 'dispensado' ali seria informação falsa) ---
  cfgm "$(jq -n --argjson e "$extra" '$e + {gui_agent:false,sleeps:false}')"; mkdir -p "$T/state/m"; : > "$T/state/m/events.jsonl"; fresh
  pv start $N-5 < <(req "$HOLD"); r1=$RC
  [ $r1 = 0 ] && jq -e 'select(.event=="started" and .session=="'$N-5'")' "$T/state/m/events.jsonl" >/dev/null 2>&1 && ! jq -e 'select(.event=="started" and has("login_check"))' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "gacct: host SEM gui_agent: o start abre e o evento 'started' NÃO leva login_check (não há conferência de login a dispensar) (rc=$r1 $(head -c 160 "$T/err"))"
  pv stop $N-5 </dev/null; [ $RC = 0 ] && [ "$(count x "${SOCK}m")" = 0 ]; ok $? "gacct: ...e o stop dela fecha a sessão (rc=$RC)"
  cfgm "$extra"
  # --- start de verdade: o login é conferido COM a chave, no domínio gráfico, e a sessão nasce com a mesma chave ---
  lcreset; echo tok > "$T/auth.mode"; : > "$sl"; fresh; rm -f "$T/gm1.out"
  TMPDIR="$T/tmp" pv start $N-1 < <(req "claude hold $T/gm1.out $MSET"); r1=$RC; ok $r1 "gacct: start com a chave do pool no cofre e o login do gráfico SÓ válido com a chave na env → o start abre (rc=$r1 $(head -c 220 "$T/err"))"
  for i in $(seq 1 20); do [ -s "$T/gm1.out" ] && break; sleep 0.5; done
  [ "$(cat "$T/gm1.out" 2>/dev/null)" = "$KA" ]; ok $? "gacct: a sessão nasce com CLAUDE_CODE_OAUTH_TOKEN = a chave da conta current do pool (o lançador seguiu de pé depois da conferência)"
  [ "$(cat "$RR/run/${L}$N-1.agent.res" 2>/dev/null)" = ok ] && [ "$(grep -c '^auth status|' "$T/claude.tokenv")" = 1 ] && grep -qxF "auth status|$KA" "$T/claude.tokenv"; ok $? "gacct: o 'auth status' rodou UMA vez e recebeu a chave do cofre na env (o veredito do agente é 'ok')"
  [ -s "$T/claude.log" ] && ! grep -qv '^auth status FAKE_LAUNCHD=1$' "$T/claude.log"; ok $? "gacct: ...dentro do domínio gráfico (FAKE_LAUNCHD=1), e a sessão do gráfico não rodou outro comando do claude além do 'auth status'"
  [ "$(grep -c . "$sl")" = 1 ] && has "$sl" "claude-oauth-token-alfa@example.test"; ok $? "gacct: o cofre foi lido UMA vez (pelo start), não pelo agente nem pela conferência"
  [ ! -e "$RR/run/$N-1.sh" ] && [ ! -e "$RR/run/${L}$N-1.agent.diag" ]; ok $? "gacct: o lançador (que tem a chave) se apagou ao abrir a sessão e nenhum diag foi gravado"
  ! gleaks "$KA"; ok $? "gacct: a chave não aparece no argv do ssh, na saída, no estado do mini, em <raiz>/run, no ps, no scrollback, no ambiente do tmux nem no plist/agente"
  printf '%s' "$KA" > "$RR/run/controle"; gleaks "$KA"; r1=$?; rm -f "$RR/run/controle"; ok $r1 "gacct: (controle positivo) a varredura acusa a chave quando ela está de fato em <raiz>/run"
  jq -e 'select(.event=="started" and .session=="'$N-1'" and .login_check=="lancador")' "$T/state/m/events.jsonl" >/dev/null 2>&1; ok $? "gacct: o evento 'started' da sessão claude diz login_check=lancador"
  pv stop $N-1 </dev/null; [ $RC = 0 ] && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ]; ok $? "gacct: o stop recolhe o agente e os arquivos (rc=$RC)"
  # --- ga-w7qwl1.2.4.4: sessão que NÃO roda o claude (a leve da prova (g)) num host com claude_account: abre SEM chave, SEM conferir o login (o modo tok dá false sem a chave: antes era 'DESLOGADO') e sem abrir o cofre ---
  lcreset; echo tok > "$T/auth.mode"; : > "$sl"; fresh; : > "$T/state/m/events.jsonl"
  pv start $N-4 < <(req "$HOLD"); r1=$RC
  [ $r1 = 0 ] && [ "$(nload)" = 1 ] && [ ! -s "$sl" ] && [ ! -s "$T/claude.tokenv" ] && [ ! -s "$T/claude.log" ] && [ "$(cat "$RR/run/${L}$N-4.agent.res" 2>/dev/null)" = ok ] && jq -e 'select(.event=="started" and .session=="'$N-4'" and .login_check=="dispensado")' "$T/state/m/events.jsonl" >/dev/null 2>&1 && ! gleaks "$KA"
  ok $? "gacct: sessão leve (cat) com claude_account e o login do gráfico SÓ válido com a chave: abre (a prova (g) do MBP), sem ler o cofre, sem rodar o claude, sem chave em lugar nenhum e com a dispensa dita no evento (rc=$r1 $(head -c 160 "$T/err"))"
  pv stop $N-4 </dev/null; [ $RC = 0 ] && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ]; ok $? "gacct: ...e o stop dela recolhe o agente e os arquivos (rc=$RC)"
  # --- a chave não vale login: o veredito 'deslogado' ainda recusa, e o lançador com a chave não fica no host ---
  for s in out garbage truerc; do  # truerc: loggedIn true com rc 1 — o rc do claude tem que chegar ao agente pelo lançador (exit $?), senão o 'sinal em que não se confia' passaria
    lcreset; echo "$s" > "$T/auth.mode"; : > "$sl"; fresh; : > "$T/state/m/events.jsonl"
    pv start $N-2 < <(req "claude hold $T/gm2.out $MSET"); r1=$RC
    [ $r1 = 1 ] && { has "$T/err" 'não aceitou a chave da conta do pool' || has "$T/err" 'não consegui ler o login'; } && ! has "$T/err" 'faça o login' && ! has "$T/err" DESLOGADO && [ "$(count x "${SOCK}m")" = 0 ] && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ] && [ ! -e "$RR/run/$N-2.sh" ] && [ ! -e "$T/gm2.out" ] && evt refused $N-2 && ! gleaks "$KA"
    ok $? "gacct: 'auth status' $s com a chave na env → o start RECUSA (exit 1), nada aberto/carregado, o lançador com a chave não sobra em run/ e a chave não vaza nem pela mensagem nem pelo diag (rc=$r1 $(head -c 120 "$T/err"))"
  done
  # --- sem chave no cofre, o start nem chega ao agente ---
  for s in notfound locked; do
    lcreset; echo tok > "$T/auth.mode"; fresh; FAKE_SECRET_MODE=$s pv start $N-3 < <(req "claude hold $T/gm3.out $MSET"); r1=$RC
    [ $r1 = 1 ] && nossh && [ "$(nload)" = 0 ] && [ "$(nrun)" = 0 ] && [ ! -s "$T/claude.tokenv" ]; ok $? "gacct: cofre '$s' → o start recusa antes de qualquer ssh, sem agente e sem rodar o claude, e NÃO cai no login do nó (rc=$r1)"
  done
  rm -f "$T/bin/secret"; unset FAKE_VAULT FAKE_SECRET_LOG; cfgm; lcreset
}

g_prof() {  # perfil de modelo por papel (ga-do1ixn.2): a sessão <papel>-remote-* do papel listado nasce apontada para o fornecedor do perfil, com a chave DELE e nunca a da conta do pool
  local KO=sk-or-v1-FAKEkimi0123456789abcdef KA=sk-ant-FAKEalfa-0123456789abcdef pool="$T/pool.json" vault="$T/vault" sl="$T/secret.log" prof extra mode bad r1 f
  prof='{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"moonshotai/kimi-k3.1-pro","small_model":"moonshotai/kimi-k2.7-code"}}'
  extra=$(jq -n --arg f "$pool" --arg s "$T/bin/secret" --argjson mp "$prof" '{claude_account:{current_file:$f,secret:$s}, model_profiles:$mp}')
  mkdir -p "$vault" "$T/tmp" "$T/home/.local/bin"; : > "$sl"
  printf '%s\n' "$KO" > "$vault/openrouter-api-key"; printf '%s\n' "$KA" > "$vault/claude-oauth-token-alfa@example.test"
  printf '{"current":"alfa@example.test","since":"2026-10-26T20:00:00Z","reason":"selftest"}\n' > "$pool"
  cat > "$T/bin/secret" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${FAKE_SECRET_LOG:-/dev/null}"
case "${FAKE_SECRET_MODE:-}" in
  locked) echo "sk-or-DECOYOUT0000000000000000"; echo "Error: vault is locked sk-or-DECOYERR0000000000000000" >&2; exit 1;;
  notfound) echo "Not found: $1" >&2; exit 4;;
  noprefix) echo "sk-ant-FAKEwrongkind0123456789"; exit 0;;
  spaced) echo "sk-or-FAKEspaced 0123456789abcdef"; exit 0;;
esac
[ -f "$FAKE_VAULT/$1" ] || { echo "Not found: $1" >&2; exit 4; }
cat "$FAKE_VAULT/$1"
EOF
  chmod +x "$T/bin/secret"
  # o claude do "host": grava o que recebeu (UNSET ≠ vazio: o perfil manda OAUTH e API_KEY VAZIOS de propósito)
  cat > "$T/home/.local/bin/claude" <<'EOF'
#!/bin/sh
for v in ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL ANTHROPIC_SMALL_FAST_MODEL CLAUDE_CODE_SUBAGENT_MODEL; do
  eval "printf '%s=%s\n' $v \"\${$v-UNSET}\""
done > "$1"
exec cat
EOF
  chmod +x "$T/home/.local/bin/claude"
  export FAKE_VAULT="$vault" FAKE_SECRET_LOG="$sl"
  envis() { grep -qxF "$2" "$1" 2>/dev/null; }  # envis ARQUIVO LINHA
  pleaks() {  # 0 = a chave $1 apareceu onde não pode (argv do ssh, saída, estado do mini, disco do host, ps, scrollback, ambiente do tmux)
    local k="$1" s found=1
    for s in "$T/ssh.log" "$T/out" "$T/err" "$sl"; do has "$s" "$k" && found=0; done
    grep -rqF "$k" "$T/state" "$RR" "$RH" "$T/tmp" 2>/dev/null && found=0
    ps -eo args= | grep -F "$k" | grep -vF grep | grep -q . && found=0
    for s in $(tmux -L "$SOCK" list-sessions -F '#{session_name}' 2>/dev/null); do tmux -L "$SOCK" capture-pane -p -S - -t "=$s:" 2>/dev/null | grep -qF "$k" && found=0; done
    tmux -L "$SOCK" show-environment -g 2>/dev/null | grep -qF "$k" && found=0
    return $found
  }
  cfg 12 25 "$extra"; fresh
  pv --dry-run start kimi-worker-remote-p1 < <(req "claude $T/p1.out"); r1=$RC
  [ $r1 = 0 ] && [ "$(jq -r '.model_profile.model' "$T/out")" = moonshotai/kimi-k3.1-pro ] && [ "$(jq -r '.claude_account' "$T/out")" = null ] && [ ! -s "$sl" ] && ! has "$T/out" "$KO" && nossh; ok $? "prof: dry-run mostra o perfil do papel, NÃO lê o cofre, não mostra a chave e não abre ssh (rc=$r1)"
  f=$(jq -r '.launcher[]' "$T/out" | grep -E ' sh -c ')
  printf '%s' "$f" | grep -qF "ANTHROPIC_BASE_URL=https://openrouter.ai/api " && printf '%s' "$f" | grep -qF "CLAUDE_CODE_OAUTH_TOKEN='' " && printf '%s' "$f" | grep -qF "ANTHROPIC_API_KEY='' " && printf '%s' "$f" | grep -qF "ANTHROPIC_AUTH_TOKEN='<chave do perfil" && ! has "$T/out" 'export ANTHROPIC'; ok $? "prof: fornecedor, chave e os dois vazios entram como PREFIXO do comando final, não como export"
  fresh; TMPDIR="$T/tmp" pv start kimi-worker-remote-p1 < <(req "claude $T/p1.out"); ok $RC "prof: start da sessão do papel com perfil abre (rc=$RC $(head -c 200 "$T/err"))"
  envis "$T/p1.out" "ANTHROPIC_AUTH_TOKEN=$KO" && envis "$T/p1.out" ANTHROPIC_BASE_URL=https://openrouter.ai/api; ok $? "prof: a sessão nasce com a chave do perfil e o endereço do fornecedor"
  envis "$T/p1.out" CLAUDE_CODE_OAUTH_TOKEN= && envis "$T/p1.out" ANTHROPIC_API_KEY= && ! has "$T/p1.out" "$KA"; ok $? "prof: CLAUDE_CODE_OAUTH_TOKEN e ANTHROPIC_API_KEY chegam VAZIOS (não UNSET) e a chave da conta do pool não está em lugar nenhum da sessão"
  envis "$T/p1.out" ANTHROPIC_MODEL=moonshotai/kimi-k3.1-pro && envis "$T/p1.out" ANTHROPIC_DEFAULT_SONNET_MODEL=moonshotai/kimi-k3.1-pro && envis "$T/p1.out" ANTHROPIC_DEFAULT_OPUS_MODEL=moonshotai/kimi-k3.1-pro && envis "$T/p1.out" CLAUDE_CODE_SUBAGENT_MODEL=moonshotai/kimi-k3.1-pro && envis "$T/p1.out" ANTHROPIC_DEFAULT_HAIKU_MODEL=moonshotai/kimi-k2.7-code && envis "$T/p1.out" ANTHROPIC_SMALL_FAST_MODEL=moonshotai/kimi-k2.7-code; ok $? "prof: os slots de modelo (principal, sonnet, opus, subagente = model; haiku e small-fast = small_model)"
  [ "$(grep -c . "$sl")" = 1 ] && has "$sl" openrouter-api-key && ! has "$sl" claude-oauth-token; ok $? "prof: o cofre foi lido UMA vez, pelo item do perfil — a conta do pool nem foi consultada"
  ! pleaks "$KO"; ok $? "prof: a chave do perfil não aparece no argv do ssh, na saída, no estado do mini, no disco do host, no ps, no scrollback nem no ambiente do tmux"
  printf '%s' "$KO" > "$T/tmp/controle"; pleaks "$KO"; r1=$?; rm -f "$T/tmp/controle"; ok $r1 "prof: (controle positivo) a varredura acusa a chave quando ela está de fato no disco do host"
  : > "$sl"; fresh; pv --dry-run start kimi-worker-wa-remote-gawisp8wtc8 < <(req "claude $T/pwa.out"); r1=$RC
  [ $r1 = 0 ] && [ "$(jq -r '.model_profile.model' "$T/out")" = moonshotai/kimi-k3.1-pro ] && [ "$(jq -r '.claude_account' "$T/out")" = null ] && [ ! -s "$sl" ] && ! has "$T/out" "$KO" && nossh; ok $? "prof: o papel kimi-worker-wa herda o MESMO perfil Kimi no dry-run, sem segunda entrada de segredo e sem ler o cofre (rc=$r1)"
  fresh; TMPDIR="$T/tmp" pv start kimi-worker-wa-remote-gawisp8wtc8 < <(req "claude $T/pwa.out"); r1=$RC
  [ $r1 = 0 ] && envis "$T/pwa.out" "ANTHROPIC_AUTH_TOKEN=$KO" && envis "$T/pwa.out" ANTHROPIC_MODEL=moonshotai/kimi-k3.1-pro && envis "$T/pwa.out" CLAUDE_CODE_OAUTH_TOKEN= && ! has "$T/pwa.out" "$KA"; ok $? "prof: o start real do papel WA usa a chave e o modelo Kimi, nunca a conta Claude do pool (rc=$r1)"
  for mode in locked notfound noprefix spaced; do
    : > "$sl"; fresh; FAKE_SECRET_MODE=$mode pv start kimi-worker-remote-p2 < <(req "claude $T/p2.out"); r1=$RC
    [ $r1 = 1 ] && nossh && [ ! -e "$T/p2.out" ] && ! has "$T/err" DECOY && ! has "$sl" claude-oauth-token && has "$T/err" 'NÃO cai na conta do pool' && ! ls "$RR/run" 2>/dev/null | grep -q p2; ok $? "prof: secret '$mode' → o start RECUSA (rc 1) sem ssh, sem sessão, sem repetir o que o secret escreveu, e NÃO cai na conta do pool (rc=$r1)"
  done
  grep -q 'chave do perfil openrouter-api-key' "$T/state/a/events.jsonl" && [ ! -e "$T/state/a/running/kimi-worker-remote-p2" ]; ok $? "prof: a recusa vira evento refused com o item, e a sessão não fica registrada como aberta"
  : > "$sl"; fresh; TMPDIR="$T/tmp" pv start dog-remote-p3 < <(req "claude $T/p3.out"); r1=$RC
  [ $r1 = 0 ] && envis "$T/p3.out" "CLAUDE_CODE_OAUTH_TOKEN=$KA" && envis "$T/p3.out" ANTHROPIC_BASE_URL=UNSET && ! has "$sl" openrouter-api-key; ok $? "prof: papel FORA do mapa (dog) segue na conta do pool, sem nada do perfil (rc=$r1)"
  : > "$sl"; FAKE_SECRET_MODE=locked pv start kimi-worker-remote-p4 < <(req "cat"); r1=$RC
  [ $r1 = 0 ] && [ ! -s "$sl" ]; ok $? "prof: sessão do papel que NÃO é claude não toca no cofre e abre normalmente (rc=$r1)"; pv stop kimi-worker-remote-p4 </dev/null
  cfg 12 25 "$(jq -n --arg f "$pool" --arg s "$T/bin/secret" '{claude_account:{current_file:$f,secret:$s}}')"; : > "$sl"; fresh; TMPDIR="$T/tmp" pv start kimi-worker-remote-p5 < <(req "claude $T/p5.out"); r1=$RC
  [ $r1 = 0 ] && envis "$T/p5.out" "CLAUDE_CODE_OAUTH_TOKEN=$KA" && envis "$T/p5.out" ANTHROPIC_BASE_URL=UNSET; ok $? "prof: host SEM model_profiles = como antes, até para o nome do papel (rc=$r1)"
  cfg 12 25 "{\"model_profiles\":$prof}"; : > "$sl"; fresh; pv start kimi-worker-remote-p6 < <(req "claude $T/p6.out"); r1=$RC
  [ $r1 = 1 ] && nossh && [ ! -e "$T/p6.out" ] && has "$T/err" 'chave do perfil'; ok $? "prof: perfil sem claude_account usa o secret de <mini_home>; secret que não roda = recusa, sem ssh (rc=$r1)"
  for bad in '"texto"' '[]' '{"Kimi":{}}' '{"kimi-worker":{}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"m"}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"m","small_model":"s","extra":1}}' \
      '{"kimi-worker":{"base_url":"http://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"m","small_model":"s"}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"-x","key_prefix":"sk-or-","model":"m","small_model":"s"}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":"a b","small_model":"s"}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"","model":"m","small_model":"s"}}' \
      '{"kimi-worker":{"base_url":"https://openrouter.ai/api","secret":"openrouter-api-key","key_prefix":"sk-or-","model":5,"small_model":"s"}}'; do
    cfg 12 25 "{\"model_profiles\":$bad}"; fresh; pv start kimi-worker-remote-p7 < <(req "claude $T/p7.out"); r1=$RC
    [ $r1 = 1 ] && nossh && has "$T/err" model_profiles; ok $? "prof: model_profiles mal formado ($(printf '%s' "$bad" | head -c 60)…) recusa a config nomeando a chave, sem ssh (rc=$r1)"
  done
  cfg 12 25 "$extra"; for x in kimi-worker-remote-p1 kimi-worker-wa-remote-gawisp8wtc8 dog-remote-p3 kimi-worker-remote-p5; do pv stop $x </dev/null; done
  rm -f "$T/home/.local/bin/claude" "$T/bin/secret"; unset FAKE_VAULT FAKE_SECRET_LOG; cfg 3
}

# ---------- lr: cache de TTL curto do list-running (ga-it7qiq.5) — só resposta BOA entra, start/stop invalidam, erro nunca vira lista ----------
calls() { wc -l < "$T/ssh.log" | tr -d ' '; }
lrv() { GC_SSH_HOST=a pv "$@"; }  # um host só: o número de linhas do ssh.log é o número de perguntas ao host
age() { jq ".ts -= $2" "$1" > "$1.x" && mv "$1.x" "$1"; }  # envelhece o cache em $2 s
waitfor() { local i; for i in $(seq 1 200); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
bgenv() {  # bgenv LOG-DO-SSH SAÍDA ARGS... → o provider em segundo plano com o ssh falso registrando em outro log (as variáveis FAKE_SSH_* vêm de quem chama)
  local lg="$1" out="$2"; shift 2
  GC_SSH_HOST=a env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_LOG="$lg" "$P" "$@" >"$out" 2>"$out.err"; echo $? > "$out.rc"
}
g_lr() {
  local LR="$T/state/a/lr" C="$T/state/a/lr/cache.json" bad x pid
  # os grupos de antes (acct, wt…) deixam sessões no socket do host a, e com cap 3 o 1º start deste grupo bateria no teto: parte de um socket e de um estado limpos (só o socket DE TESTE, em $TMUX_TMPDIR)
  tmux -L "$SOCK" kill-server 2>/dev/null
  cfg 3 25 '{"list_cache_s":30}'; rm -rf "$LR" "$T/state/a/running"; fresh
  [ "$(count)" = 0 ]; ok $? "lr: ponto de partida: nenhuma sessão no socket do host a"
  pv start lr-1 < <(req cat); ok $RC "lr: o start abre a sessão (rc=$RC $(head -c 150 "$T/err"))"
  [ ! -e "$C" ] && [ -s "$LR/gen" ]; ok $? "lr: o start troca a geração e deixa o cache vazio"
  fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ] && [ -s "$C" ]; ok $? "lr: 1ª chamada pergunta ao host (1 ssh), devolve a lista e guarda a resposta (rc=$RC)"
  fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && nossh; ok $? "lr: 2ª chamada dentro do prazo vem do cache: a mesma lista e nenhum ssh (rc=$RC)"
  fresh; lrv list-running outro </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] && nossh; ok $? "lr: o cache guarda a lista inteira e o prefixo filtra na saída (outro prefixo → vazio, sem ssh)"
  fresh; lrv list-running "" </dev/null; [ "$(cat "$T/out")" = lr-1 ] && nossh; ok $? "lr: prefixo vazio lista tudo, também do cache"
  # --- start e stop invalidam ---
  pv start lr-2 < <(req cat); [ $RC = 0 ] && [ ! -e "$C" ]; ok $? "lr: start apaga o cache (rc=$RC)"
  fresh; lrv list-running lr </dev/null; [ "$(sort "$T/out" | tr '\n' ' ')" = "lr-1 lr-2 " ] && [ "$(calls)" = 1 ]; ok $? "lr: depois do start a lista inclui a sessão nova (pergunta ao host, não serve a de antes)"
  fresh; lrv list-running lr </dev/null; nossh; pv stop lr-2 </dev/null; [ $RC = 0 ] && [ ! -e "$C" ]; ok $? "lr: stop apaga o cache (rc=$RC)"
  fresh; lrv list-running lr </dev/null; [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: depois do stop a sessão sumiu da lista (pergunta ao host)"
  pv stop lr-nao-existe </dev/null; fresh; lrv list-running lr </dev/null; [ "$(calls)" = 1 ]; ok $? "lr: stop de sessão que não existe também invalida (não sei o que o host fez no meio)"
  # --- prazo, relógio e forma do arquivo ---
  fresh; lrv list-running lr </dev/null; nossh; age "$C" 100; fresh; lrv list-running lr </dev/null; [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ] && jq -e '.ts > (now - 20)' "$C" >/dev/null; ok $? "lr: cache vencido pergunta ao host de novo e renova o carimbo"
  age "$C" -1000; fresh; lrv list-running lr </dev/null; [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: carimbo no FUTURO (relógio que voltou) não prova frescor: pergunta ao host"
  for bad in '.live="lr-1"' '.live=[1,2]' '.live=null' '.gen="outra"' 'del(.gen)' 'del(.ts)' '.ts=true' '.ts="agora"' 'del(.live)'; do
    fresh; lrv list-running lr </dev/null; jq "$bad" "$C" > "$C.x" && mv "$C.x" "$C"; fresh; lrv list-running lr </dev/null
    [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: cache com a forma errada ($bad) é ignorado: pergunta ao host (rc=$RC)"
  done
  fresh; lrv list-running lr </dev/null; echo 'isto não é json' > "$C"; fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ] && jq -e '.live == ["lr-1"]' "$C" >/dev/null; ok $? "lr: cache ilegível é ignorado e reescrito (rc=$RC)"
  : > "$C"; fresh; lrv list-running lr </dev/null; [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: cache VAZIO (arquivo de 0 bytes) é ignorado, não lido como lista vazia"
  # --- erro nunca vira lista nem fica guardado ---
  cfg 3 25 '{"list_cache_s":30,"list_down_cache_s":0}'  # o fato 'host fora' (grupo lrd) fica DESLIGADO aqui: estes casos encadeiam falhas e cada uma tem que chegar ao host
  rm -f "$C"; fresh; FAKE_SSH_FAIL=1 lrv list-running lr </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ] && [ ! -e "$C" ]; ok $? "lr: host fora do ar = erro e NADA guardado (rc=$RC)"
  fresh; FAKE_SSH_CUT=1 lrv list-running lr </dev/null; [ $RC = 1 ] && has "$T/err" 'sem marcadores' && [ ! -e "$C" ]; ok $? "lr: resposta cortada = erro e NADA guardado (rc=$RC)"
  fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: com o host de volta a resposta é a de verdade (as falhas não deixaram lista nem 'vazio' guardados)"
  age "$C" 100; fresh; FAKE_SSH_FAIL=1 lrv list-running lr </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ]; ok $? "lr: cache VENCIDO + host fora do ar = erro (a lista velha não é servida no lugar do erro) (rc=$RC)"
  # --- resposta vazia é resposta; a geração vale ---
  pv stop lr-1 </dev/null; fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] && [ "$(calls)" = 1 ] && jq -e '.live == []' "$C" >/dev/null; ok $? "lr: o host respondeu que não tem sessão nossa → [] guardado (rc=$RC)"
  fresh; lrv list-running lr </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] && nossh; ok $? "lr: ...e [] vem do cache como resposta, sem ssh"
  pv start lr-1 < <(req cat); fresh; lrv list-running lr </dev/null; [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: start depois do [] guardado: a lista nova aparece (o [] não fica preso)"
  # --- o registro de sessões nossas só é acertado com resposta do host ---
  mkdir -p "$T/state/a/running"; touch -t 202001010000 "$T/state/a/running/fantasma1"; age "$C" 100; fresh; lrv list-running lr </dev/null
  [ ! -e "$T/state/a/running/fantasma1" ] && [ -e "$T/state/a/running/lr-1" ]; ok $? "lr: resposta do host acerta o registro (fantasma sai, sessão viva fica)"
  touch -t 202001010000 "$T/state/a/running/fantasma2"; fresh; lrv list-running lr </dev/null; nossh; [ -e "$T/state/a/running/fantasma2" ]; ok $? "lr: lista vinda do cache NÃO mexe no registro (o host não foi perguntado)"
  rm -f "$T/state/a/running/fantasma2"
  # --- dry-run, 0 e padrão ---
  fresh; cp "$C" "$T/c.before"; lrv --dry-run list-running lr </dev/null; [ $RC = 0 ] && has "$T/out" '"script"' && nossh && cmp -s "$C" "$T/c.before"; ok $? "lr: dry-run mostra o que rodaria, não usa nem altera o cache (rc=$RC)"
  cfg 3 25 '{"list_cache_s":0}'; rm -rf "$LR"; fresh; lrv list-running lr </dev/null; lrv list-running lr </dev/null; [ "$(calls)" = 2 ] && [ ! -e "$C" ]; ok $? "lr: list_cache_s 0 desliga: 2 chamadas, 2 ssh e nada guardado"
  cfg 3; jq 'del(.hosts.a.list_cache_s)' "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; lrv list-running lr </dev/null; lrv list-running lr </dev/null; [ "$(calls)" = 1 ] && [ -s "$C" ]; ok $? "lr: sem list_cache_s o padrão (10 s) vale: 2 chamadas, 1 ssh"
  for bad in '"10"' true false -1 121 1.5 null '[]' '{}'; do
    cfg 3 25 "{\"list_cache_s\":$bad}"; fresh; lrv list-running lr </dev/null; [ $RC = 1 ] && has "$T/err" "'list_cache_s'" && nossh; ok $? "lr: list_cache_s=$bad recusa a config nomeando a chave, sem ssh (rc=$RC)"
  done
  cfg 3 25 '{"list_cache_s":120}'; fresh; lrv list-running lr </dev/null; [ $RC = 0 ]; ok $? "lr: 120 (o teto) é aceito (rc=$RC)"
  # --- vários hosts: só o host com cache é poupado ---
  cfg 3 25 '{"list_cache_s":30}'; rm -rf "$LR"; fresh; pv list-running lr </dev/null; fresh; pv list-running lr </dev/null
  [ $RC = 0 ] && [ "$(cat "$T/out")" = lr-1 ] && [ "$(calls)" = 1 ]; ok $? "lr: sem \$GC_SSH_HOST junta os hosts; o host com cache é poupado e o sem cache (b) é perguntado (rc=$RC, ssh=$(calls))"
  # --- geração ilegível: sem cache nesta chamada, nem lido nem gravado ---
  rm -rf "$LR/gen" "$C"; mkdir -p "$LR/gen"; fresh; lrv list-running lr </dev/null; lrv list-running lr </dev/null; [ $RC = 0 ] && [ "$(calls)" = 2 ] && [ ! -e "$C" ]; ok $? "lr: geração que não consigo ler = não sei se o cache vale → pergunta ao host sempre e não grava (rc=$RC)"
  rmdir "$LR/gen"
  # --- invalidar não pode derrubar o start ---
  mkdir -p "$LR"; chmod 500 "$LR"; pv start lr-9 < <(req cat); x=$RC; chmod 700 "$LR"
  [ $x = 0 ] && has "$T/state/a/session-ssh.log" 'não consegui trocar a geração'; ok $? "lr: não conseguir invalidar o cache (pasta sem escrita) não derruba o start, e a falha vai para o log (rc=$x)"
  pv stop lr-9 </dev/null
  # --- corrida: um list-running que estava em curso durante um start ---
  cfg 3 25 '{"list_cache_s":30}'; rm -rf "$LR"; lrv list-running lr </dev/null; rm -f "$T/bg1.out"* "$T/ssh.bg1.log"
  ( FAKE_SSH_DELAY=3 bgenv "$T/ssh.bg1.log" "$T/bg1.out" start lr-5 < <(req cat) ) & pid=$!
  waitfor "$T/ssh.bg1.log"; fresh; lrv list-running lr </dev/null
  [ "$(calls)" = 1 ]; ok $? "lr: com um start EM CURSO o list-running não serve o cache de antes (pergunta ao host)"
  wait $pid; [ "$(cat "$T/bg1.out.rc" 2>/dev/null)" = 0 ]; ok $? "lr: ...e o start lento terminou bem (rc=$(cat "$T/bg1.out.rc" 2>/dev/null) $(head -c 150 "$T/bg1.out.err" 2>/dev/null))"
  fresh; lrv list-running lr </dev/null; [ "$(sort "$T/out" | tr '\n' ' ')" = "lr-1 lr-5 " ] && [ "$(calls)" = 1 ]; ok $? "lr: ...e depois dele a lista tem a sessão nova (a resposta de antes, guardada no meio, morreu com o fim do start)"
  rm -f "$C" "$T/bg2.out"* "$T/ssh.bg2.log" "$T/mark2"
  ( FAKE_SSH_AFTER_MARK="$T/mark2" FAKE_SSH_DELAY_AFTER=3 bgenv "$T/ssh.bg2.log" "$T/bg2.out" list-running lr </dev/null ) & pid=$!
  waitfor "$T/mark2"; pv start lr-6 < <(req cat); x=$RC
  wait $pid; [ $x = 0 ] && [ "$(cat "$T/bg2.out.rc" 2>/dev/null)" = 0 ] && [ ! -e "$C" ]; ok $? "lr: resposta lida ANTES de um start, que só chega depois dele, não é guardada (start rc=$x, list rc=$(cat "$T/bg2.out.rc" 2>/dev/null))"
  fresh; lrv list-running lr </dev/null; has "$T/out" lr-6 && [ "$(calls)" = 1 ]; ok $? "lr: ...e a lista seguinte tem a sessão do start (pergunta ao host)"
  for x in lr-1 lr-5 lr-6; do pv stop $x </dev/null; done; rm -f "$T/state/a/running/"* 2>/dev/null; cfg 3
  # --- o start renova a idade do registro ao terminar (ga-jv069r2): o list-running só apaga registro mais VELHO que a pergunta, e é a idade (não lr/gen, que pode não gravar) que cobre o start que terminou durante ela ---
  rm -f "$T/bg3.out"* "$T/ssh.bg3.log"
  ( FAKE_SSH_DELAY=2 bgenv "$T/ssh.bg3.log" "$T/bg3.out" start lr-7 < <(req cat) ) & pid=$!
  waitfor "$T/ssh.bg3.log"; touch -t 202001010000 "$T/state/a/running/lr-7"  # o registro nasceu ANTES do ssh; aqui ele fica velho de propósito, no meio do start (o ssh falso já registrou a chamada e dorme 2 s)
  wait $pid; [ "$(cat "$T/bg3.out.rc" 2>/dev/null)" = 0 ] && [ -e "$T/state/a/running/lr-7" ] && [ -z "$(find "$T/state/a/running/lr-7" -mmin +1)" ]; ok $? "lr: o start renova a idade do registro ao terminar (o registro envelhecido no meio do start volta a ser mais novo que uma pergunta que começou antes do fim) (rc=$(cat "$T/bg3.out.rc" 2>/dev/null))"
  pv stop lr-7 </dev/null; rm -f "$T/state/a/running/"* 2>/dev/null
}

# ---------- lrd: host FORA do ar — o fato "não respondeu" também é guardado por pouco tempo, e devolve ERRO rápido (ga-sml4tqk) ----------
g_lrd() {
  local LR="$T/state/a/lr" D="$T/state/a/lr/down.json" i s t0 bad x
  down() { rm -rf "$LR"; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; }  # estado limpo (sem lista guardada que esconda a falha) + o host fora visto uma vez: o fato 'fora' fica guardado
  cfg 3 25 '{"list_cache_s":30,"list_down_cache_s":30}'; rm -rf "$LR"; fresh; mkdir -p "$T/state/a"; : > "$T/state/a/session-ssh.log"
  t0=$SECONDS; bad=0
  for i in $(seq 1 20); do
    FAKE_SSH_FAIL=1 FAKE_SSH_FAIL_AFTER=1 lrv list-running "" </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ] || bad=$((bad+1))
  done
  s=$((SECONDS - t0))
  [ "$bad" = 0 ]; ok $? "lrd: host fora → 20 list-running seguidos dão ERRO (rc 1) e nenhum devolve lista, nem vazia (falhas=$bad)"
  [ "$(calls)" = 1 ]; ok $? "lrd: ...e só a 1ª chamada tenta o ssh (ssh=$(calls); sem o cache do host fora seriam 20)"
  [ "$s" -lt 12 ]; ok $? "lrd: ...as 20 chamadas levam ${s}s (sem o cache do host fora: 20 s ou mais, o ssh leva 1 s para falhar)"
  has "$T/err" 'Connection timed out' && has "$T/err" 'guardado'; ok $? "lrd: o erro rápido leva o motivo do ssh e diz que veio do que está guardado"
  # ga-mswg06s: as 19 chamadas que só leram o fato guardado não escrevem no session-ssh.log; só a que tentou o ssh registra a queda (com o MBP fora o log chegou a 208 MB)
  [ "$(grep -c 'list-running.*FALHOU' "$T/state/a/session-ssh.log")" = 1 ] && [ "$(wc -c < "$T/state/a/session-ssh.log" | tr -d ' ')" -lt 2000 ]; ok $? "lrd: ...e só a que tentou o ssh vai para o session-ssh.log: 1 linha em 20 chamadas ($(grep -c . "$T/state/a/session-ssh.log") linhas, $(wc -c < "$T/state/a/session-ssh.log" | tr -d ' ') bytes)"
  : > "$T/state/a/session-ssh.log"; bad=0
  for i in $(seq 1 100); do FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ $RC = 1 ] || bad=$((bad+1)); done  # o MBP fora por vários minutos, uma chamada atrás da outra
  [ "$bad" = 0 ] && [ "$(wc -c < "$T/state/a/session-ssh.log" | tr -d ' ')" -lt 2000 ]; ok $? "lrd: 100 chamadas seguidas com o host fora (todas rc 1) deixam o session-ssh.log abaixo de 2 KB, não 14 KB (agora $(wc -c < "$T/state/a/session-ssh.log" | tr -d ' ') bytes, falhas=$bad)"
  # erro misto: um host só pelo fato guardado e outro que falhou DE VERDADE agora → a falha nova é registrada, não some junto com a repetida
  rm -rf "$LR"; FAKE_SSH_FAIL=1 pv list-running "" </dev/null; : > "$T/state/a/session-ssh.log"; FAKE_SSH_FAIL=1 pv list-running "" </dev/null
  [ $RC = 1 ] && has "$T/err" 'guardado' && [ "$(grep -c 'list-running.*FALHOU' "$T/state/a/session-ssh.log")" = 1 ]; ok $? "lrd: dois hosts fora, um pelo fato guardado e o outro pelo ssh de verdade: a falha nova é registrada (rc=$RC, linhas=$(grep -c 'list-running.*FALHOU' "$T/state/a/session-ssh.log"))"
  rm -rf "$LR"; : > "$T/state/a/session-ssh.log"
  [ ! -e "$LR/cache.json" ]; ok $? "lrd: o host fora não deixa LISTA guardada (cache.json ausente)"
  # --- vence o prazo: pergunta ao host de novo; o host de volta apaga o fato ---
  age "$D" 100; fresh; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ $RC = 1 ] && [ "$(calls)" = 1 ] && jq -e '.ts > (now - 20)' "$D" >/dev/null; ok $? "lrd: fato vencido pergunta ao host de novo e, ainda fora, renova o carimbo (rc=$RC)"
  # o fato vencido volta a ser pergunta ao host: a queda que ainda dura é registrada de novo (uma linha por janela, não uma por chamada)
  : > "$T/state/a/session-ssh.log"; age "$D" 100; fresh; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ "$(grep -c 'list-running.*FALHOU' "$T/state/a/session-ssh.log")" = 1 ] && [ "$(calls)" = 1 ]; ok $? "lrd: fato vencido e host ainda fora: UMA linha nova no log (a que tentou o ssh), a 2ª chamada da janela não escreve (ssh=$(calls))"
  age "$D" 100
  fresh; lrv list-running "" </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] && [ "$(calls)" = 1 ] && [ ! -e "$D" ] && [ -s "$LR/cache.json" ]; ok $? "lrd: host de volta = a resposta de verdade, o fato 'fora' some e a lista passa a ser guardada (rc=$RC)"
  # --- só "não respondeu" é guardado: resposta cortada e sem marcadores continuam erro de cada chamada ---
  rm -rf "$LR"
  fresh; FAKE_SSH_CUT=1 lrv list-running "" </dev/null; [ $RC = 1 ] && [ ! -e "$D" ] && [ ! -e "$LR/cache.json" ]; ok $? "lrd: resposta cortada (o host respondeu torto) = erro e NADA guardado: nem lista nem 'fora' (rc=$RC)"
  fresh; FAKE_SSH_JUNK=1 lrv list-running "" </dev/null; [ $RC = 1 ] && [ ! -e "$D" ] && [ ! -e "$LR/cache.json" ]; ok $? "lrd: resposta sem marcadores = erro e NADA guardado: nem lista nem 'fora' (rc=$RC)"
  # --- ssh mudo (tempo esgotado) também é "não respondeu" ---
  cfg 3 2 '{"list_cache_s":30,"list_down_cache_s":30}'; rm -rf "$LR"; fresh; FAKE_SSH_HANG=1 lrv list-running "" </dev/null; x=$RC
  fresh; FAKE_SSH_HANG=1 lrv list-running "" </dev/null; [ $x = 1 ] && [ $RC = 1 ] && nossh && has "$T/err" 'não respondeu'; ok $? "lrd: ssh mudo (tempo esgotado) vira o fato 'fora': a 2ª chamada é erro rápido, sem ssh (rc=$x/$RC)"
  # --- start e stop invalidam ---
  cfg 3 25 '{"list_cache_s":30,"list_down_cache_s":30}'; rm -rf "$LR"; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ -s "$D" ]; ok $? "lrd: ponto de partida: o fato 'fora' está guardado"
  pv stop lrd-x </dev/null; [ ! -e "$D" ]; ok $? "lrd: stop apaga o fato 'fora'"
  FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ -s "$D" ]; FAKE_SSH_FAIL=1 pv start lrd-x < <(req cat); [ $RC = 1 ] && [ ! -e "$D" ]; ok $? "lrd: start (que também falha, com o host fora) apaga o fato 'fora' (rc=$RC)"
  # --- forma errada, carimbo do futuro, outra geração, arquivo ilegível: pergunta ao host, nunca erro inventado ---
  for bad in '.msg=1' '.msg=""' 'del(.msg)' '.gen="outra"' 'del(.gen)' 'del(.ts)' '.ts=true' '.ts="agora"'; do
    down; jq "$bad" "$D" > "$D.x" && mv "$D.x" "$D"; fresh; lrv list-running "" </dev/null
    [ $RC = 0 ] && [ "$(calls)" = 1 ]; ok $? "lrd: fato com a forma errada ($bad) é ignorado: pergunta ao host, que respondeu (rc=$RC)"
  done
  down; age "$D" -1000; fresh; lrv list-running "" </dev/null; [ $RC = 0 ] && [ "$(calls)" = 1 ]; ok $? "lrd: carimbo no FUTURO (relógio que voltou) não prova nada: pergunta ao host (rc=$RC)"
  for x in 'isto não é json' ''; do
    down; printf '%s' "$x" > "$D"; fresh; lrv list-running "" </dev/null; [ $RC = 0 ] && [ "$(calls)" = 1 ]; ok $? "lrd: arquivo do fato 'fora' ilegível/vazio ('${x:-vazio}') é ignorado: pergunta ao host (rc=$RC)"
  done
  # --- dry-run não usa, 0 desliga, list_cache_s 0 desliga tudo, validação da chave ---
  down; fresh; lrv --dry-run list-running "" </dev/null; [ $RC = 0 ] && has "$T/out" '"script"' && nossh; ok $? "lrd: dry-run não usa o fato 'fora' (mostra o que rodaria) (rc=$RC)"
  cfg 3 25 '{"list_cache_s":30,"list_down_cache_s":0}'; rm -rf "$LR"; fresh; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ "$(calls)" = 2 ] && [ ! -e "$D" ]; ok $? "lrd: list_down_cache_s 0 desliga: 2 chamadas, 2 ssh e nada guardado"
  cfg 3 25 '{"list_cache_s":0}'; rm -rf "$LR"; fresh; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ "$(calls)" = 2 ] && [ ! -e "$D" ]; ok $? "lrd: list_cache_s 0 desliga o cache do list-running INTEIRO, também o do host fora"
  cfg 3 25 '{"list_cache_s":30}'; rm -rf "$LR"; fresh; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; FAKE_SSH_FAIL=1 lrv list-running "" </dev/null; [ "$(calls)" = 1 ] && [ -s "$D" ]; ok $? "lrd: sem list_down_cache_s o padrão (30 s) vale: 2 chamadas, 1 ssh"
  for bad in '"30"' true false -1 61 1.5 null '[]' '{}'; do
    cfg 3 25 "{\"list_cache_s\":30,\"list_down_cache_s\":$bad}"; fresh; lrv list-running "" </dev/null; [ $RC = 1 ] && has "$T/err" "'list_down_cache_s'" && nossh; ok $? "lrd: list_down_cache_s=$bad recusa a config nomeando a chave, sem ssh (rc=$RC)"
  done
  cfg 3 25 '{"list_cache_s":30,"list_down_cache_s":60}'; rm -rf "$LR"; fresh; lrv list-running "" </dev/null; [ $RC = 0 ]; ok $? "lrd: 60 (o teto) é aceito (rc=$RC)"
  rm -rf "$LR" "$T/state/a/running"; cfg 3
}

g_snap() {  # ga-9m8pn3b.1: is-running e get-last-activity respondem de UM snapshot por host (cache do list-running e de atividade), não de 1 ssh por sessão
  # medido 02/12 no mini 64: `gc session list --json` fazia ~8 chamadas seriais (is-running + get-last-activity de cada sessão remota), ~1,2 s cada, ~9 s dos ~21 s
  local LR="$T/state/a/lr" i bad sd="$TMUX_TMPDIR/tmux-$(id -u)" exp
  iso() { jq -en --arg t "$(cat "$T/out")" '($t|fromdateiso8601) as $e | $e > (now-900) and $e <= (now+5)' >/dev/null 2>&1; }
  tmux -L "$SOCK" kill-server 2>/dev/null
  cfg 8 25 '{"list_cache_s":30}'; rm -rf "$LR" "$T/state/a/running"; fresh; bad=0
  for i in 1 2 3 4; do pv start snap-$i < <(req cat); [ $RC = 0 ] || bad=1; done
  [ $bad = 0 ] && [ "$(count)" = 4 ]; ok $? "snap: ponto de partida: 4 sessões abertas no host a"
  # --- 4 sessões x (is-running + get-last-activity) = 8 perguntas: o snapshot responde todas com no máximo 2 ssh (um da lista, um da atividade) ---
  fresh; bad=0
  for i in 1 2 3 4; do
    lrv is-running snap-$i </dev/null; { [ $RC = 0 ] && [ "$(cat "$T/out")" = true ]; } || bad=1
    lrv get-last-activity snap-$i </dev/null; { [ $RC = 0 ] && iso; } || bad=1
  done
  [ $bad = 0 ]; ok $? "snap: as 4 sessões dão is-running=true e get-last-activity com carimbo ISO recente"
  [ "$(calls)" -le 2 ]; ok $? "snap: 8 perguntas (4 sessões x is-running + get-last-activity) = no máximo 2 ssh dentro do prazo (foram $(calls); sem o snapshot são 8)"
  fresh; lrv get-last-activity snap-1 </dev/null; exp=$(tmux -L "$SOCK" display-message -p -t "=snap-1:" '#{session_activity} #{window_activity}' | tr ' ' '\n' | sort -n | tail -1)
  [ "$(cat "$T/out")" = "$(jq -rn --argjson e "$exp" '$e|todate')" ] && nossh; ok $? "snap: o carimbo do snapshot é o MESMO que o tmux dá para a sessão (o maior de session_activity e window_activity) e vem do cache (sem ssh)"
  fresh; lrv is-running snap-nao </dev/null; [ $RC = 0 ] && [ "$(cat "$T/out")" = false ] && nossh; ok $? "snap: sessão que o host não tem = false (o host respondeu na lista guardada), sem ssh novo"
  fresh; lrv get-last-activity snap-nao </dev/null; [ $RC = 0 ] && [ ! -s "$T/out" ] && nossh; ok $? "snap: get-last-activity de sessão ausente = rc 0 e nada impresso, como antes (melhor esforço)"
  # --- start e stop invalidam os dois snapshots ---
  pv start snap-5 < <(req cat); fresh; lrv is-running snap-5 </dev/null; [ "$(cat "$T/out")" = true ] && [ "$(calls)" = 1 ]; ok $? "snap: depois do start a sessão nova aparece como true (pergunta ao host, não serve o false de antes)"
  fresh; lrv get-last-activity snap-5 </dev/null; { [ $RC = 0 ] && iso; } && [ "$(calls)" = 1 ]; ok $? "snap: ...e o snapshot de atividade também foi invalidado pelo start (1 ssh, com a sessão nova)"
  pv stop snap-5 </dev/null; fresh; lrv is-running snap-5 </dev/null; [ "$(cat "$T/out")" = false ] && [ "$(calls)" = 1 ]; ok $? "snap: depois do stop a sessão some (false, pergunta ao host)"
  # --- prazo: snapshot vencido pergunta de novo ---
  lrv is-running snap-1 </dev/null; lrv get-last-activity snap-1 </dev/null
  [ -s "$LR/cache.json" ] && [ -s "$LR/act.json" ]; ok $? "snap: os dois snapshots (lr/cache.json e lr/act.json) ficam guardados depois da resposta do host"
  age "$LR/cache.json" 100; fresh; lrv is-running snap-1 </dev/null; [ "$(cat "$T/out")" = true ] && [ "$(calls)" = 1 ]; ok $? "snap: lista vencida (is-running) pergunta ao host de novo"
  age "$LR/act.json" 100; fresh; lrv get-last-activity snap-1 </dev/null; { [ $RC = 0 ] && iso; } && [ "$(calls)" = 1 ]; ok $? "snap: atividade vencida (get-last-activity) pergunta ao host de novo"
  # --- erro nunca vira resposta: host fora e tmux sem acesso ---
  rm -rf "$LR"; fresh; bad=0
  for i in 1 2 3 4 5; do FAKE_SSH_FAIL=1 lrv is-running snap-1 </dev/null; { [ $RC = 1 ] && [ ! -s "$T/out" ]; } || bad=1; done
  [ $bad = 0 ]; ok $? "snap: host fora: is-running é ERRO nas 5 vezes e nunca imprime false"
  [ "$(calls)" = 1 ]; ok $? "snap: ...e o fato 'host fora' vale para as 5 (1 ssh tentado, não 5 prazos de ssh um atrás do outro; foram $(calls))"
  rm -rf "$LR"; fresh; bad=0
  for i in 1 2 3 4 5; do FAKE_SSH_FAIL=1 lrv get-last-activity snap-1 </dev/null; { [ $RC = 1 ] && [ ! -s "$T/out" ]; } || bad=1; done
  [ $bad = 0 ] && [ "$(calls)" = 1 ]; ok $? "snap: host fora: get-last-activity é ERRO nas 5 vezes (nada impresso) e 1 só ssh tentado (foram $(calls))"
  if [ "$(id -u)" != 0 ]; then
    rm -rf "$LR"; chmod 000 "$sd"
    lrv is-running snap-1 </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ] && has "$T/err" 'Permission denied'; ok $? "snap: tmux sem acesso (cache frio): is-running é ERRO com o motivo, não false"
    lrv get-last-activity snap-1 </dev/null; [ $RC = 1 ] && [ ! -s "$T/out" ] && has "$T/err" 'Permission denied'; ok $? "snap: tmux sem acesso (cache frio): get-last-activity é ERRO com o motivo, não vazio"
    chmod 700 "$sd"; fresh; lrv is-running snap-1 </dev/null; [ "$(cat "$T/out")" = true ] && [ "$(calls)" = 1 ]; ok $? "snap: com o acesso de volta is-running diz true: o erro de antes não ficou guardado como resposta"
    fresh; lrv get-last-activity snap-1 </dev/null; { [ $RC = 0 ] && iso; } && [ "$(calls)" = 1 ]; ok $? "snap: ...e get-last-activity também (nenhum 'vazio' guardado)"
  else echo "skip snap: root ignora chmod"; fi
  # --- list_cache_s=0 desliga: como antes, 1 ssh por pergunta, nada guardado ---
  cfg 8 25 '{"list_cache_s":0}'; rm -rf "$LR"; fresh
  for i in 1 2 3 4; do lrv is-running snap-$i </dev/null; lrv get-last-activity snap-$i </dev/null; done
  [ "$(calls)" = 8 ] && [ ! -e "$LR/cache.json" ] && [ ! -e "$LR/act.json" ]; ok $? "snap: list_cache_s=0 = 1 ssh por pergunta (8) e nenhum snapshot guardado (foram $(calls))"
  for i in 1 2 3 4; do pv stop snap-$i </dev/null; done; rm -rf "$LR" "$T/state/a/running"; cfg 3
}

g_abort() {  # ga-0k82lw: o start que o mini ABANDONOU (prazo do provider estourado, ou o engine mata o processo no meio) não pode deixar sessão no host: o script do host ainda roda e abriria a tmux "depois do close"
  local bin="$T/home/.local/bin" real i pid mode srt brc; real=$(command -v sha256sum); mkdir -p "$bin"
  slowhost() {  # passo lento ANTES do new-session: o portão de uma sessão real roda `sha256sum` no host (real_gate); o falso marca que começou, espera $1 s e chama o de verdade
    rm -f "$T/slow.mark"; printf '#!/bin/sh\n: > "%s"\nsleep %s\nexec "%s" "$@"\n' "$T/slow.mark" "$1" "$real" > "$bin/sha256sum"; chmod +x "$bin/sha256sum"
  }
  for mode in plain orphan; do  # orphan = o ssh falso solta o script do host dos canais do chamador (stdout/stderr em arquivo: escrever nunca falha), como o sshd com ControlMaster, que segue drenando os pipes do filho depois da morte do cliente (medido com ssh de verdade); sem ele o teste não separa "o host percebe o canal fechado" de "o start não abre nada na parte lenta"
    if [ $mode = orphan ]; then export FAKE_SSH_ORPHAN=1; else unset FAKE_SSH_ORPHAN; fi
    cfg 3 2; slowhost 5; fresh
    pv start abort-1-$mode < <(req cat); [ $RC = 1 ] && has "$T/err" 'não respondeu em 2s'; ok $? "abort/$mode: prazo do start estourado → o start falha dizendo o prazo (rc=$RC)"
    sleep 6   # o passo lento acaba aqui e o script do host (que ninguém espera mais) seguiria até o new-session
    [ "$(count)" = 0 ]; ok $? "abort/$mode: ...e o host NÃO ganha a sessão depois (o script abandonado não a abre) (tmux: $(count))"
    tmux -L "$SOCK" kill-server 2>/dev/null
    cfg 3; slowhost 5; fresh
    env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" "$P" start abort-2-$mode < <(req cat) >"$T/out" 2>"$T/err" & pid=$!
    waitfor "$T/slow.mark"; kill -9 $pid; wait $pid 2>/dev/null   # o engine aborta o create e mata o processo do provider: nenhum handler roda, o ssh e o script do host ficam órfãos
    sleep 7
    [ "$(count)" = 0 ]; ok $? "abort/$mode: provider morto no meio do start (kill -9) → o host NÃO ganha a sessão (tmux: $(count))"
    tmux -L "$SOCK" kill-server 2>/dev/null
  done
  unset FAKE_SSH_ORPHAN
  cfg 3; slowhost 4; fresh  # o engine fecha a sessão com o provider do start VIVO na parte lenta (a 1ª chamada ainda não gravou o lançador): o stop não acha sessão e volta 0; o start não pode abrir a tmux depois
  env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" "$P" start abort-4 < <(req cat) >"$T/out.bg" 2>"$T/err.bg" & pid=$!
  waitfor "$T/slow.mark"; pv stop abort-4 </dev/null; srt=$RC; wait $pid; brc=$?
  [ $srt = 0 ] && [ $brc != 0 ] && has "$T/err.bg" 'abandonado'; ok $? "abort: stop no meio da parte lenta do start → o start desiste dizendo que foi abandonado (stop rc=$srt, start rc=$brc: $(head -c 120 "$T/err.bg"))"
  [ "$(count)" = 0 ]; ok $? "abort: ...e o host NÃO ganha a sessão (tmux: $(count))"
  cfg 3; slowhost 0; fresh  # controle: um stop de ANTES de um start novo do mesmo nome (a marca ficou no host) não o impede: o preparo da 1ª chamada apaga a marca
  pv stop abort-4 </dev/null; pv start abort-4 < <(req cat); [ $RC = 0 ] && [ "$(count)" = 1 ]; ok $? "abort: (controle) stop e depois um start novo do mesmo nome abre a sessão (rc=$RC, tmux: $(count))"
  pv stop abort-4 </dev/null
  cfg 3; slowhost 0; fresh; mkdir -p "$RR/run"; : > "$RR/run/old-x.stop"; touch -t 202001010000 "$RR/run/old-x.stop"  # a marca de um stop de anos atrás: ninguém mais a apagaria
  pv stop abort-5 </dev/null; [ $RC = 0 ] && [ ! -e "$RR/run/old-x.stop" ] && [ -e "$RR/run/abort-5.stop" ]; ok $? "abort: o stop poda a marca .stop antiga (> 24 h) e mantém a que acabou de gravar (rc=$RC)"
  cfg 3; slowhost 2; fresh
  pv start abort-3 < <(req cat); ok $RC "abort: (controle) start lento mas dentro do prazo abre a sessão (rc=$RC $(head -c 160 "$T/err"))"
  [ "$(count)" = 1 ]; ok $? "abort: (controle) ...e ela está no host (tmux: $(count))"
  pv stop abort-3 </dev/null; rm -f "$bin/sha256sum" "$T/state/a/running/"* 2>/dev/null; cfg 3
}

g_exit() {  # ga-3y30i7y: duas sessões do MBP abriram, a tmux sumiu 7 s e 14 s depois e o stop do motor apagou o <nome>.exit (o lançador o grava quando o claude sai com rc != 0) SEM LER: a causa se perdeu
  local ev="$T/state/a/events.jsonl" lg="$T/state/a/session-ssh.log" bin="$T/home/.local/bin" x r1
  exv() { jq -r -s --arg s "$1" 'map(select(.session==$s and .event=="stopped")) | last | .exit' "$ev" 2>/dev/null; }  # exv SESSÃO: o `exit` do último 'stopped' dela (null = sem evento ou sem o campo)
  gone() { local i=0; while [ "$(count)" != 0 ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i+1)); done; [ "$(count)" = 0 ]; }  # espera a sessão morrer sozinha (até 15 s)
  tmux -L "$SOCK" kill-server 2>/dev/null; cfg 3; mkdir -p "$RH" "$RR/run" "$bin"; fresh
  # o caso do motor: a sessão abre (a conferência de 1 s do start passa), o comando sai com 3 depois, e SÓ ENTÃO vem o stop
  pv start ex-late < <(req "sh -c 'sleep 5; exit 3'"); ok $RC "exit: (controle) a sessão abre: ainda vive 1 s depois do new-session (rc=$RC $(head -c 160 "$T/err"))"
  gone; ok $? "exit: ...e morre sozinha logo depois (o motor só enxerga 'no server running'; o rc 3 é lido pelo stop, no caso seguinte)"
  pv stop ex-late </dev/null; [ $RC = 0 ] && [ "$(exv ex-late)" = "saiu com 3" ]; ok $? "exit: o stop depois da morte põe 'saiu com 3' no evento stopped (rc=$RC exit=$(exv ex-late))"
  has "$lg" "stop ex-late exit: saiu com 3"; ok $? "exit: ...e no session-ssh.log"
  [ ! -e "$RR/run/ex-late.exit" ]; ok $? "exit: ...e o .exit continua sendo apagado depois de lido (não sobra em run/)"
  pv start ex-ok < <(req cat); pv stop ex-ok </dev/null; [ $RC = 0 ] && [ "$(exv ex-ok)" = "sem arquivo .exit" ] && has "$lg" "stop ex-ok exit: sem arquivo .exit"; ok $? "exit: stop de sessão que vivia → 'sem arquivo .exit' (nunca o 'saiu com' do próprio stop) no evento e no log (rc=$RC exit=$(exv ex-ok))"
  : > "$RR/run/ex-empty.exit"; pv stop ex-empty </dev/null; [ $RC = 0 ] && [ "$(exv ex-empty)" = "arquivo .exit vazio" ]; ok $? "exit: arquivo .exit VAZIO → 'arquivo .exit vazio' (não 'sem arquivo', não 'ilegível') (rc=$RC exit=$(exv ex-empty))"
  printf '  \n \n' > "$RR/run/ex-blank.exit"; pv stop ex-blank </dev/null; [ $RC = 0 ] && [ "$(exv ex-blank)" = "arquivo .exit vazio" ]; ok $? "exit: arquivo só com espaços e quebras não tem o que dizer → 'arquivo .exit vazio', não um texto em branco (rc=$RC exit=$(exv ex-blank))"
  # pasta no lugar do arquivo, com um head que NÃO reclama dela (o de outro sistema pode ler 0 bytes e sair 0): só arquivo comum é lido, e pasta é «não consegui ler», nunca «arquivo vazio»
  mkdir "$RR/run/ex-dir.exit"; printf '#!/bin/sh\ncase "$*" in *.exit*) exit 0;; esac\nexec %s "$@"\n' "$(command -v head)" > "$bin/head"; chmod +x "$bin/head"
  pv stop ex-dir </dev/null; [ $RC = 0 ] && [ "$(exv ex-dir)" = "ilegível" ]; ok $? "exit: .exit que é uma pasta → 'ilegível' mesmo com um head que sai 0 sem ler (não 'arquivo .exit vazio') (rc=$RC exit=$(exv ex-dir))"; rm -f "$bin/head"; rmdir "$RR/run/ex-dir.exit"
  # o head que falha (dublê no PATH do "host", só para o .exit): o arquivo existe e tem texto, e mesmo assim o stop não pode dizer «sem arquivo» nem inventar um texto
  printf 'saiu com 3\n' > "$RR/run/ex-head.exit"; printf '#!/bin/sh\ncase "$*" in *.exit*) echo "head: leitura negada" >&2; exit 1;; esac\nexec %s "$@"\n' "$(command -v head)" > "$bin/head"; chmod +x "$bin/head"
  pv stop ex-head </dev/null; [ $RC = 0 ] && [ "$(exv ex-head)" = "ilegível" ]; ok $? "exit: arquivo que o head não consegue ler → 'ilegível' (nem o texto, nem 'sem arquivo'), e o stop segue (rc=$RC exit=$(exv ex-head))"; rm -f "$bin/head"
  # run/ que não é pasta (o mkdir do stop falha e o arquivo não dá para olhar): «não consegui olhar» nunca vira «não existe»
  printf 'saiu com 3\n' > "$RR/run/ex-rundir.exit"; mv "$RR/run" "$RR/run.keep"; : > "$RR/run"
  pv stop ex-rundir </dev/null; r1=$RC; x=$(exv ex-rundir); rm -f "$RR/run"; mv "$RR/run.keep" "$RR/run"
  [ $r1 = 0 ] && [ "$x" = "ilegível" ]; ok $? "exit: run/ que não dá para olhar → 'ilegível', nunca 'sem arquivo' (rc=$r1 exit=$x)"
  # o tr que não devolve nada: a linha EXIT chega sem texto, e o texto vazio não pode ser gravado como se fosse um estado
  printf 'saiu com 3\n' > "$RR/run/ex-tr.exit"; printf '#!/bin/sh\nexit 1\n' > "$bin/tr"; chmod +x "$bin/tr"
  pv stop ex-tr </dev/null; r1=$RC; x=$(exv ex-tr); rm -f "$bin/tr"
  [ $r1 = 0 ] && [ -n "$x" ] && [ "${x#ilegível}" != "$x" ]; ok $? "exit: resposta do host sem texto → 'ilegível ...', nunca o texto vazio (rc=$r1 exit=$x)"
  { printf 'saiu com 9\nFORJADA 2026-12-08T00:00:00Z linha de log falsa\n'; head -c 600 /dev/zero | tr '\0' x; } > "$RR/run/ex-big.exit"
  pv stop ex-big </dev/null; x=$(exv ex-big)
  [ $RC = 0 ] && [ "${#x}" = 300 ] && [ "${x#saiu com 9 FORJADA}" != "$x" ] && [ "$(grep -c FORJADA "$lg")" = 1 ] && ! grep -q '^FORJADA' "$lg"; ok $? "exit: arquivo de 2 linhas e 600 bytes → o host lê SÓ 300 bytes e as 2 linhas viram UMA no evento e no log (a 2ª não vira linha forjada do log) (rc=$RC len=${#x})"
  # ga-fyl5khc: `saiu com 1` não diz POR QUÊ. O lançador guarda o fim do pane (capture-pane, DEPOIS que o comando saiu: o claude segue com tty) em <nome>.tail e o stop o lê antes de apagá-lo: campo `exit_tail` do evento + linha `exit-tail:` do log
  etv() { jq -r -s --arg s "$1" 'map(select(.session==$s and .event=="stopped")) | last | .exit_tail' "$ev" 2>/dev/null; }  # etv SESSÃO: o `exit_tail` do último 'stopped' dela (null = sem evento ou sem o campo)
  fresh; pv start ex-boom < <(req "sh -c 'sleep 2; echo boom >&2; exit 1'"); ok $RC "exit-tail: (controle) a sessão que vai escrever 'boom' e sair com 1 abre (rc=$RC $(head -c 160 "$T/err"))"
  gone; pv stop ex-boom </dev/null; x=$(etv ex-boom)
  [ $RC = 0 ] && [ "$(exv ex-boom)" = "saiu com 1" ] && [ "${x#*boom}" != "$x" ]; ok $? "exit-tail: o stopped traz exit='saiu com 1' (inalterado) E exit_tail com o 'boom' do stderr (rc=$RC exit=$(exv ex-boom) tail=$x)"
  has "$lg" "stop ex-boom exit-tail: " && grep -F "stop ex-boom exit-tail: " "$lg" | grep -qF boom; ok $? "exit-tail: ...e o session-ssh.log traz a linha 'exit-tail:' com o 'boom'"
  [ ! -e "$RR/run/ex-boom.tail" ] && [ ! -e "$RR/run/ex-boom.exit" ]; ok $? "exit-tail: ...e o .tail (como o .exit) é apagado depois de lido"
  # o tty do claude fica intacto: o comando continua vendo um terminal (a captura é DEPOIS da saída, nunca um pipe no comando)
  pv start ex-tty < <(req "sh -c 'sleep 2; [ -t 1 ] && [ -t 2 ] && echo tem-tty >&2 || echo sem-tty >&2; exit 1'"); gone; pv stop ex-tty </dev/null; x=$(etv ex-tty)
  [ "${x#*tem-tty}" != "$x" ]; ok $? "exit-tail: o comando segue com tty (stdout e stderr são terminal) (tail=$x)"
  # o que importa é o FIM da saída (o erro vem por último), numa linha só, e a chave da conta nunca vai para o log
  pv start ex-end < <(req "sh -c 'sleep 2; seq 1 100 >&2; echo FORJADA 2026-12-08T00:00:00Z linha de log falsa >&2; echo ultima-linha-xyz >&2; exit 1'"); gone; pv stop ex-end </dev/null; x=$(etv ex-end)
  [ "${x%ultima-linha-xyz}" != "$x" ] && [ "${x#1 2 3 }" = "$x" ] && [ "${#x}" -le 400 ] && [ "$(grep -c '^FORJADA' "$lg")" = 0 ] && [ "$(grep -c 'stop ex-end exit-tail: ' "$lg")" = 1 ]; ok $? "exit-tail: 100 linhas de saída → vale o FIM (termina em 'ultima-linha-xyz', não começa em '1 2 3'), <= 400 bytes, e as linhas viram UMA no log (a forjada não vira linha do log) (len=${#x})"
  pv start ex-sec < <(req "sh -c 'sleep 2; echo segredo sk-ant-oat01-AAAA1111zzz Bearer eyJ.abc-DEF CLAUDE_CODE_OAUTH_TOKEN=lixo9999 fim >&2; exit 1'"); gone; pv stop ex-sec </dev/null; x=$(etv ex-sec)
  [ "${x#*segredo}" != "$x" ] && [ "${x#*fim}" != "$x" ] && ! grep -qE 'AAAA1111|eyJ\.abc|lixo9999' "$ev" "$lg"; ok $? "exit-tail: chave/token que apareça na saída é coberto antes de ir ao evento e ao log (o resto da linha fica) (tail=$x)"
  # a captura falha (dublê do tmux no PATH do host, só para o capture-pane): o MOTIVO vai no .tail, nunca um arquivo vazio que o stop leria como "pane em branco"
  printf '#!/bin/sh\ncase "$1" in capture-pane) echo "no pane" >&2; exit 1;; esac\nexec %s "$@"\n' "$(command -v tmux)" > "$bin/tmux"; chmod +x "$bin/tmux"
  pv start ex-capf < <(req "sh -c 'sleep 2; echo boom >&2; exit 1'"); gone; pv stop ex-capf </dev/null; x=$(etv ex-capf); rm -f "$bin/tmux"
  [ "$(exv ex-capf)" = "saiu com 1" ] && [ "${x#captura falhou: no pane}" != "$x" ]; ok $? "exit-tail: capture-pane que falha → o .tail diz 'captura falhou: no pane' (nunca vazio, nunca 'boom' inventado) e o exit segue 'saiu com 1' (exit=$(exv ex-capf) tail=$x)"
  # sessão que vivia (stop do motor) e sessão que saiu com 0: sem .tail, sem campo (nunca um 'vazio' inventado)
  pv start ex-live < <(req cat); pv stop ex-live </dev/null; [ $RC = 0 ] && [ "$(etv ex-live)" = null ] && ! has "$lg" "stop ex-live exit-tail"; ok $? "exit-tail: stop de sessão que vivia → sem exit_tail e sem linha no log (rc=$RC tail=$(etv ex-live))"
  pv start ex-zero < <(req "sh -c 'sleep 2; echo adeus >&2; exit 0'"); gone; pv stop ex-zero </dev/null; [ $RC = 0 ] && [ "$(etv ex-zero)" = null ]; ok $? "exit-tail: comando que sai 0 não deixa .tail (nada a explicar) (tail=$(etv ex-zero))"
  # a leitura do .tail no stop: quatro estados, nenhum vira outro (arquivo que o lançador deixou; aqui à mão)
  { head -c 600 /dev/zero | tr '\0' x; printf 'FIM-DO-ARQUIVO\n'; } > "$RR/run/ex-tbig.tail"; pv stop ex-tbig </dev/null; x=$(etv ex-tbig)
  [ $RC = 0 ] && [ "${#x}" = 399 ] && [ "${x%FIM-DO-ARQUIVO}" != "$x" ]; ok $? "exit-tail: arquivo de 615 bytes → o host lê os ÚLTIMOS 400 bytes (399 caracteres: a quebra final é tirada pela leitura) e termina em 'FIM-DO-ARQUIVO' (rc=$RC len=${#x})"
  printf 'a\033[31mb\r\nc\td\n' > "$RR/run/ex-tctl.tail"; pv stop ex-tctl </dev/null; x=$(etv ex-tctl)
  [ "$x" = "a [31mb  c d" ] || [ "$x" = "a [31mb  c d " ]; ok $? "exit-tail: controle (ESC, CR, LF, TAB) vira espaço: uma linha, sem terminal sequestrado (tail=$(printf %s "$x" | od -c | head -2 | tr -s ' ' | tr '\n' '|'))"
  : > "$RR/run/ex-tempty.tail"; pv stop ex-tempty </dev/null; [ $RC = 0 ] && [ "$(etv ex-tempty)" = "arquivo .tail vazio" ]; ok $? "exit-tail: .tail VAZIO → 'arquivo .tail vazio' (o pane estava em branco; não 'ilegível', não sumiço do campo) (tail=$(etv ex-tempty))"
  printf '  \n \n' > "$RR/run/ex-tblank.tail"; pv stop ex-tblank </dev/null; [ $RC = 0 ] && [ "$(etv ex-tblank)" = "arquivo .tail vazio" ]; ok $? "exit-tail: .tail só com espaços → 'arquivo .tail vazio', não texto em branco (tail=$(etv ex-tblank))"
  mkdir "$RR/run/ex-tdir.tail"; printf '#!/bin/sh\nexit 0\n' > "$bin/tail"; chmod +x "$bin/tail"
  pv stop ex-tdir </dev/null; [ $RC = 0 ] && [ "$(etv ex-tdir)" = "ilegível" ]; ok $? "exit-tail: .tail que é pasta → 'ilegível' mesmo com um tail que sai 0 sem ler (nunca 'arquivo .tail vazio') (tail=$(etv ex-tdir))"; rm -f "$bin/tail"; rmdir "$RR/run/ex-tdir.tail" 2>/dev/null
  printf 'boom\n' > "$RR/run/ex-ttail.tail"; printf '#!/bin/sh\nexit 1\n' > "$bin/tail"; chmod +x "$bin/tail"; pv stop ex-ttail </dev/null; x=$(etv ex-ttail); rm -f "$bin/tail"
  [ $RC = 0 ] && [ "$x" = "ilegível" ]; ok $? "exit-tail: tail que falha → 'ilegível' (o arquivo existe e tem texto: nem sumiço, nem 'vazio') (rc=$RC tail=$x)"
  printf 'boom\n' > "$RR/run/ex-ttr.tail"; printf '#!/bin/sh\nexit 1\n' > "$bin/tr"; chmod +x "$bin/tr"; pv stop ex-ttr </dev/null; x=$(etv ex-ttr); rm -f "$bin/tr"
  [ $RC = 0 ] && [ -n "$x" ] && [ "${x#ilegível}" != "$x" ]; ok $? "exit-tail: resposta do host sem texto → 'ilegível ...', nunca o texto vazio (tail=$x)"
  # um .tail velho do mesmo nome não vaza para a sessão nova: o start o apaga junto com o .exit
  printf 'velho\n' > "$RR/run/ex-stale.tail"; pv start ex-stale < <(req cat); [ ! -e "$RR/run/ex-stale.tail" ]; ok $? "exit-tail: o start apaga um .tail velho do mesmo nome (rc=$RC)"; pv stop ex-stale </dev/null
  fresh; pv --dry-run stop ex-dry </dev/null; [ $RC = 0 ] && [ "$(exv ex-dry)" = null ] && ! has "$lg" "stop ex-dry exit"; ok $? "exit: --dry-run não lê nem grava nada (rc=$RC)"
  nossh; ok $? "exit: ...e não conecta"
}

g_term() {  # ga-azo0gm3: a rodada que morre por TERM do `timeout` não deixa o MUNDO dela (servidor tmux, agente setsid, pasta). O bloco TERMSAFE deste arquivo é EXTRAÍDO e dirigido numa instância sintética com um mundo de verdade, na MESMA
  # estrutura da campanha de mutantes (raiz → `$(bash instância | tail -1)` → aninhada). (a) o leitor do pipe morre ANTES do TERM: o "Terminated" do filho morto não pode cortar o cleanup (com o cleanup ANTIGO e lento o mundo sobra 24 de 24, medido com a máquina cheia);
  # (b) a aninhada limpa devagar (tmux de brinquedo, 1 s por kill-server) e a raiz, que recebe o TERM em dobro e um terceiro no meio da espera, só pode sair DEPOIS dela; (c) TERM em dobro numa raiz sem filhas, 8 vezes (como o
  # `timeout` faz: um ao filho, um ao grupo; sem o trap de TERM a raiz perdia o cleanup em 12 de 40 envios): não há mutante para (c), a corrida é probabilística. Falha deste grupo desmonta o mundo que sobrou (nó compartilhado).
  local blk="$T/termsafe.sh" inst="$T/term.inst.sh" rdy="$T/term.ready" shim="$T/term.shim" k bad ip tp r1 r2 tn1 tn2 ts1 ts2 tt ss
  [ "$(uname -s)" = Linux ] || { ok 0 "term: pulado fora do Linux (a corrida do SIGPIPE e do TERM em dobro foi medida no nó: bash 5.2, timeout 9.4)"; return 0; }
  sed -n '/^# TERMSAFE:BEGIN/,/^# TERMSAFE:END/p' "$0" > "$blk"
  [ "$(grep -c '^cleanup() {' "$blk")" = 1 ] && [ "$(grep -c '^trap : PIPE; ' "$blk")" = 1 ]; ok $? "term: o bloco TERMSAFE está neste arquivo (cleanup + trap : PIPE)"
  mkdir -p "$shim"; printf '#!/bin/sh\ncase "$*" in *kill-server*) [ -z "${SLOWKILL:-}" ] || sleep 1;; esac\nexec %s "$@"\n' "$(command -v tmux)" > "$shim/tmux"; chmod +x "$shim/tmux"
  cat > "$inst" <<'EOF'
#!/bin/bash
# instância sintética: o bloco TERMSAFE de verdade + um mundo de verdade (servidor tmux no socket dela, agente que sai do grupo com setsid, pasta), e o corpo do MODO
set -u
BLK=$1; RDY=$2; MODE=$3
T=$(mktemp -d /tmp/gcs.XXXXXX) && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }; SOCK="gct$$"
export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR" "$T/lc/loaded"
. "$BLK"
tmux -L "$SOCK" new-session -d -s w "sleep 600"
python3 -I -c 'import os,sys; os.setsid(); os.execvp("sh", ["sh", "-c", "while :; do sleep 1; done", "agente:" + sys.argv[1]])' "$T" < /dev/null > /dev/null 2>&1 &
echo $! > "$T/lc/loaded/ag.pid"
echo "UP $$ $T $SOCK" >> "$RDY"
case $MODE in
  root)   r=$(SLOWKILL=${NSLOW:-} bash "$0" "$BLK" "$RDY" nested 2>&1 | tail -1) ;;   # a estrutura do laço de mutantes
  nested) sleep 100; echo depois ;;                                                    # filho em primeiro plano morto pelo TERM, e uma escrita depois
  solo)   r=$(sleep 100 | tail -1) ;;
esac
EOF
  up_n() { local c=0; while [ "$(grep -c '^UP ' "$rdy" 2>/dev/null)" -lt "$1" ] && [ "$c" -lt 100 ]; do sleep 0.2; c=$((c+1)); done; [ "$(grep -c '^UP ' "$rdy" 2>/dev/null)" -ge "$1" ]; }   # até 20 s: o mundo da instância subiu
  # gone T SOCK — a pasta saiu e nada vivo leva a pasta ou o socket dela. vazio (ps leu e ninguém casa) → saiu; falhou/ilegível (ps rc != 0 ou sem nenhuma linha: há sempre ao menos o próprio ps) → "não sei" = NÃO saiu
  gone() { local o; o=$(ps -axo command= 2>/dev/null) || return 1; [ -n "$o" ] || return 1; [ ! -e "$1" ] && ! printf '%s\n' "$o" | grep -qF -e "$1" -e "-L $2 "; }
  down() {  # desmonta o que sobrou de um mundo sintético (o teste vermelho não deixa órfão no nó): servidor, grupo do agente, pasta
    [ -d "$1" ] || return 0
    TMUX_TMPDIR="$1/tmux" tmux -L "$2" kill-server 2>/dev/null; [ ! -s "$1/lc/loaded/ag.pid" ] || kill -s TERM -- "-$(cat "$1/lc/loaded/ag.pid")" 2>/dev/null
    chmod -R u+rwX "$1" 2>/dev/null; find "$1" -mindepth 1 -delete 2>/dev/null; rmdir "$1" 2>/dev/null; return 0
  }
  # case_a BLOCO — a aninhada com o leitor do pipe morto ANTES do TERM. Devolve 0 = o mundo dela saiu · 1 = sobrou (e é desmontado aqui) · 2 = o mundo nem subiu; CA_SEEN=1 se a leitura o viu de pé antes do TERM
  case_a() {
    local b=$1 cr cn ct cs; CA_SEEN=0; : > "$rdy"; rm -f "$T/term.fifo"; mkfifo "$T/term.fifo"
    cat "$T/term.fifo" > /dev/null & cr=$!
    env -u GCSSH_REG SLOWKILL=1 PATH="$shim:$PATH" bash "$inst" "$b" "$rdy" nested > "$T/term.fifo" 2>&1 & cn=$!   # cleanup LENTO (1 s por kill-server): o SIGPIPE cai sempre DENTRO dele (cleanup antigo: o mundo sobra 24 de 24 sob carga; sem isto, 8 de 10 quieto e bem menos com a máquina cheia)
    up_n 1 || { kill -KILL "$cr" "$cn" 2>/dev/null; return 2; }
    read -r _ _ ct cs < <(grep '^UP ' "$rdy" | head -n 1)
    ! gone "$ct" "$cs" && CA_SEEN=1
    kill -KILL "$cr" 2>/dev/null; wait "$cr" 2>/dev/null; sleep 0.2
    kill -TERM "$cn" 2>/dev/null; pkill -TERM -x -P "$cn" sleep 2>/dev/null; wait "$cn" 2>/dev/null; sleep 0.3   # só o `sleep` em primeiro plano (filho do PID da instância), não o agente
    gone "$ct" "$cs" && return 0; down "$ct" "$cs"; return 1
  }
  # (a)
  case_a "$blk"; r1=$?
  ok $([ "$CA_SEEN" = 1 ] && echo 0 || echo 1) "term: (a) controle positivo: o mundo da aninhada existe antes do prazo e a leitura o enxerga"
  ok $([ $r1 = 0 ] && echo 0 || echo 1) "term: (a) o leitor do pipe morreu antes do TERM: a aninhada ainda limpa o mundo dela (pasta, servidor e agente) (rc=$r1)"
  # controle do HARNESS: com o cleanup ANTIGO (uma linha, sem `trap : PIPE`) o mesmo caso DEIXA o mundo (medido: 24 de 24 com o cleanup lento); em 3 tentativas basta UMA
  cat > "$T/term.old.sh" <<'EOF'
cleanup() { for f in "$T"/lc/loaded/*.pid; do [ -e "$f" ] && kill -s TERM -- "-$(cat "$f")" 2>/dev/null; done; for s in "$SOCK" "${SOCK}b" "${SOCK}m"; do tmux -L "$s" kill-server 2>/dev/null; done; chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null; }
trap cleanup EXIT
EOF
  bad=1; for k in 1 2 3; do case_a "$T/term.old.sh"; [ $? = 1 ] && { bad=0; break; }; done
  ok $bad "term: (a) controle do harness: com o cleanup ANTIGO o mesmo caso DEIXA o mundo (o caso reproduz o defeito de campo)"
  # (b)
  : > "$rdy"
  set -m; ( exec env -u GCSSH_REG PATH="$shim:$PATH" NSLOW=1 bash "$inst" "$blk" "$rdy" root ) > "$T/term.out" 2>&1 < /dev/null & tp=$!; set +m
  up_n 2; ok $? "term: (b) a raiz e a aninhada sobem os mundos delas"
  read -r _ _ tn1 ts1 < <(grep '^UP ' "$rdy" | sed -n 1p); read -r _ _ tn2 ts2 < <(grep '^UP ' "$rdy" | sed -n 2p)
  kill -TERM "$tp" 2>/dev/null; kill -TERM -- "-$tp" 2>/dev/null; sleep 0.5; kill -TERM "$tp" 2>/dev/null   # o `timeout` manda um TERM ao filho e outro ao grupo; um terceiro chega com a raiz já esperando a aninhada
  wait "$tp" 2>/dev/null
  gone "$tn2" "$ts2"; r2=$?; gone "$tn1" "$ts1"; r1=$?
  [ $r2 = 0 ] || down "$tn2" "$ts2"; [ $r1 = 0 ] || down "$tn1" "$ts1"
  ok $r2 "term: (b) quando a raiz sai, o mundo da aninhada (que limpa devagar) JÁ não existe: ninguém vê a raiz sair com uma rodada ainda limpando"
  ok $r1 "term: (b) ...e o mundo da própria raiz também saiu"
  # (c)
  bad=0
  for k in 1 2 3 4 5 6 7 8; do
    : > "$rdy"; set -m; ( exec env -u GCSSH_REG PATH="$shim:$PATH" bash "$inst" "$blk" "$rdy" solo ) > /dev/null 2>&1 < /dev/null & ip=$!; set +m
    up_n 1 || { bad=$((bad+1)); kill -KILL "$ip" 2>/dev/null; continue; }
    read -r _ _ tt ss < <(grep '^UP ' "$rdy" | head -n 1)
    kill -TERM "$ip" 2>/dev/null; kill -TERM -- "-$ip" 2>/dev/null; wait "$ip" 2>/dev/null
    gone "$tt" "$ss" || { bad=$((bad+1)); down "$tt" "$ss"; }
  done
  [ "$bad" = 0 ]; ok $? "term: (c) TERM em dobro numa raiz sem filhas, 8 vezes: o mundo sai em todas (falhas: $bad)"
}

# --- trust (ga-oonv3sa): host SEM preparo (o MBP) + sessão claude de worktree gerenciado. O claude abre a pasta sem confiança gravada no diálogo «Quick safety check» com «No, exit» PRÉ-SELECIONADO e o Enter do motor a mata com rc 1;
#   a trava de teste do bug (o claude falso com a regra MEDIDA) é gc-session-ssh.claude-trust.selftest.sh. Aqui o resto: a chave claude_trust, o dry-run, as formas de «sem confiança», os erros de leitura e o que o seed grava e preserva ---
g_trust() {
  local base='{"worktree_rigs":{"dog":"gascity"}}' eng="$CITY/.gc/agents/dogs/dog-remote-1" cj="$RH/.claude.json" cmd='claude --dangerously-skip-permissions' ev="$T/state/a/events.jsonl" bef="$T/cj.before" nm=dog-remote-t1 v w
  cfgx() { cfg 3 25 "$(jq -nc --argjson b "$base" --argjson x "$1" '$b + $x')"; }  # cfgx EXTRA → o host a (sem preparo, como o MBP) com o mapa de worktrees mais o extra
  tpv() { PATH="$T/xbin:$PATH" pv "$@"; }  # um `claude` no PATH do «host», de pé até o stop
  rs() { tmux -L "$SOCK" kill-server 2>/dev/null; wtmirror; }  # clone, ~/.claude.json e nenhuma sessão: de volta ao começo
  cjput() { printf '%s' "$1" > "$cj"; chmod 600 "$cj"; }  # cjput JSON → o ~/.claude.json do host
  refused() {  # refused NOME DESCRIÇÃO [FRAGMENTO] — start recusado: rc 1 com claude_trust e o motivo, nada aberto, nenhum worktree (o wt-add nem rodou), ~/.claude.json byte a byte como estava, evento 'refused'
    local s=$1 d=$2 f=${3:-claude_trust}
    if [ -e "$cj" ]; then cp "$cj" "$bef"; else rm -f "$bef"; fi; : > "$T/rg.log"; fresh
    tpv start "$s" < <(req "$cmd" "$eng"); [ $RC = 1 ] && has "$T/err" claude_trust && has "$T/err" "$f"; ok $? "trust: $d → start recusado dizendo claude_trust e o motivo (rc=$RC: $(head -c 150 "$T/err"))"
    sess_zero "$s" && [ ! -d "$(WTD "$s")" ] && ! has "$T/rg.log" wt-add; ok $? "trust: ...nada aberto, nenhum worktree, e o wt-add nem rodou (recusar não custa um pull do espelho)"
    if [ -e "$bef" ]; then cmp -s "$bef" "$cj"; else [ ! -e "$cj" ]; fi; ok $? "trust: ...e o ~/.claude.json do host ficou byte a byte como estava"
    jq -e -s --arg s "$s" 'map(select(.session==$s and .event=="refused")) | length > 0' "$ev" >/dev/null 2>&1; ok $? "trust: ...e o evento 'refused' diz por quê (o placar o lê)"
  }
  opened() {  # opened NOME DESCRIÇÃO — o start abre e a sessão está de pé
    tpv start "$1" < <(req "$cmd" "$eng"); ok $RC "trust: $2 → o start abre (rc=$RC: $(head -c 150 "$T/err"))"
    pv is-running "$1" </dev/null; [ "$(cat "$T/out")" = true ]; ok $? "trust: ...e a sessão está de pé"
  }
  mkdir -p "$T/xbin"; printf '#!/bin/sh\nexec sleep 600\n' > "$T/xbin/claude"; chmod +x "$T/xbin/claude"
  cfgx '{}'; install_host; rs
  # --- dry-run: o que o start faria, e quando não há nada a conferir ---
  fresh; pv --dry-run start $nm < <(req "$cmd" "$eng"); [ $RC = 0 ] && jq -e --arg f "$cj" --arg k "$RGREPO" '.claude_trust == {"mode":"check","file":$f,"key":$k}' "$T/out" >/dev/null; ok $? "trust: dry-run de sessão claude de worktree gerenciado num host SEM preparo e sem a chave → modo check (o padrão), o ~/.claude.json do host e a chave do CLONE"
  nossh; ok $? "trust: ...sem conectar"
  cfgx '{"claude_trust":"seed"}'; fresh; pv --dry-run start $nm < <(req "$cmd" "$eng"); [ $RC = 0 ] && [ "$(jq -r .claude_trust.mode "$T/out")" = seed ]; ok $? "trust: ...claude_trust=seed no host vira modo seed"
  for v in '{"claude_trust":"off"}' '{"worktree_prepare":true}'; do
    cfgx "$v"; fresh; pv --dry-run start $nm < <(req "$cmd" "$eng"); [ $RC = 0 ] && jq -e '.claude_trust == null' "$T/out" >/dev/null; ok $? "trust: dry-run com $v → nada a conferir (com preparo o servidor já grava a confiança do worktree)"
  done
  cfgx '{}'; fresh; pv --dry-run start $nm < <(req cat "$eng"); [ $RC = 0 ] && jq -e '.claude_trust == null' "$T/out" >/dev/null; ok $? "trust: dry-run de comando que NÃO é o claude → nada a conferir (só o claude abre o diálogo)"
  fresh; pv --dry-run start wa-worker-remote-t9 < <(req "$cmd" "$eng"); [ $RC = 0 ] && jq -e '.claude_trust == null' "$T/out" >/dev/null; ok $? "trust: dry-run de papel SEM worktree do provider → nada a conferir"
  setup_mbp; cfgm '{"worktree_rigs":{"dog":"gascity"}}'; fresh; GC_SSH_HOST=m pv --dry-run start $nm < <(req "$cmd" "$eng"); [ $RC = 0 ] && [ "$(jq -r .host "$T/out")" = m ] && [ "$(jq -r .claude_trust.mode "$T/out")" = check ]; ok $? "trust: dry-run no host de presença (o notebook): sem preparo por padrão, então modo check"
  for v in '"x"' 'true' '1' 'null' '[]' '"Check"'; do
    cfgx '{}'; jq ".hosts.a.claude_trust=$v" "$T/cfg.json" > "$T/cfg2.json" && mv "$T/cfg2.json" "$T/cfg.json"; fresh; pv start $nm < <(req "$cmd" "$eng"); [ $RC = 1 ] && has "$T/err" "'claude_trust'" && nossh; ok $? "trust: claude_trust=$v não é check/seed/off → config recusada dizendo a chave, sem ssh (rc=$RC)"
  done
  for v in check seed; do
    cfgx "{\"worktree_prepare\":true,\"claude_trust\":\"$v\"}"; fresh; pv start $nm < <(req "$cmd" "$eng"); [ $RC = 1 ] && has "$T/err" "'claude_trust'" && has "$T/err" 'um dos dois seria ignorado em silêncio' && nossh; ok $? "trust: worktree_prepare=true junto de claude_trust=$v é contraditório (o preparo já grava a confiança do worktree) → config recusada, sem ssh (rc=$RC)"
  done
  cfgx '{"worktree_prepare":true,"claude_trust":"off"}'; fresh; pv --dry-run start $nm < <(req "$cmd" "$eng"); [ $RC = 0 ] && jq -e '.claude_trust == null and .prepare != null' "$T/out" >/dev/null; ok $? "trust: ...mas claude_trust=off explícito junto do preparo vale (nada a conferir; o preparo segue)"
  # --- check (o padrão): a sessão que morreria não abre; só um objeto com hasTrustDialogAccepted true (booleano) conta ---
  cfgx '{}'; rs; refused dog-remote-c1 "clone sem NENHUMA marca de confiança" 'No, exit'
  for v in '{"hasTrustDialogAccepted":false}' '{"hasTrustDialogAccepted":"true"}' '{"hasTrustDialogAccepted":1}' '{"hasTrustDialogAccepted":null}' '{"keep":1}' 'null' '"x"'; do
    rs; cjput "$(jq -nc --arg k "$RGREPO" --argjson e "$v" '{userID:"u-123",projects:{($k):$e}}')"; refused dog-remote-c2 "entrada do clone $v"
  done
  rs; cjput "$(jq -nc --arg k "$RGREPO" '{userID:"u-123",projects:{($k):{hasTrustDialogAccepted:true}}}')"; cp "$cj" "$bef"
  opened dog-remote-o1 "clone confiado (a chave do common dir)"; cmp -s "$bef" "$cj"; ok $? "trust: ...e o ~/.claude.json não foi regravado (check só lê)"; pv stop dog-remote-o1 </dev/null
  rs; cjput "$(jq -nc --arg k "$(WTD dog-remote-o2)" '{userID:"u-123",projects:{($k):{hasTrustDialogAccepted:true}}}')"
  opened dog-remote-o2 "worktree confiado pelo próprio caminho (como o preparo do servidor grava)"; pv stop dog-remote-o2 </dev/null
  rs; rm -f "$cj"; refused dog-remote-r1 "~/.claude.json AUSENTE (nunca vira um arquivo novo no lugar do login do claude)" FileNotFoundError
  rs; printf '{ isto não é json' > "$cj"; refused dog-remote-r2 "~/.claude.json ILEGÍVEL" JSONDecodeError
  rs; cjput '{"projects":["x"]}'; refused dog-remote-r3 "projects que não é um objeto" 'projects não é um objeto'
  rs; cjput '[]'; refused dog-remote-r4 "arquivo que não é um objeto JSON"
  cfgx '{"worktree_rigs":{"dog":"nope"}}'; rs; refused dog-remote-r5 "clone que não existe no host" 'não existe no host'
  # --- off e sessão que não é claude: como antes ---
  cfgx '{"claude_trust":"off"}'; rs; opened dog-remote-z1 "claude_trust=off numa pasta sem confiança (o de antes)"; pv stop dog-remote-z1 </dev/null
  cfgx '{}'; rs; fresh; tpv start dog-remote-z2 < <(req cat "$eng"); ok $RC "trust: comando que não é o claude passa pelo padrão check sem conferência (rc=$RC)"; pv stop dog-remote-z2 </dev/null
  # --- seed: UMA chave por clone, sem perder nada do resto ---
  cfgx '{"claude_trust":"seed"}'; rs; chmod 640 "$cj"
  opened dog-remote-s1 "seed num clone sem confiança"
  jq -e --arg k "$RGREPO" '.projects[$k] == {"hasTrustDialogAccepted":true,"allowedTools":[]} and .userID == "u-123" and .projects["/alheio"] == {"hasTrustDialogAccepted":false,"keep":1} and (.projects | length) == 2' "$cj" >/dev/null; ok $? "trust: ...grava só a chave do common dir do clone e preserva o resto (conta, projeto alheio com a confiança dele)"
  [ "$(python3 -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$cj")" = 0o640 ]; ok $? "trust: ...o modo do arquivo (640) se mantém (a troca atômica não o muda)"
  has "$T/state/a/session-ssh.log" "claude_trust: gravou $RGREPO"; ok $? "trust: ...e o session-ssh.log diz que gravou, e qual chave"
  cp "$cj" "$bef"; pv stop dog-remote-s1 </dev/null; opened dog-remote-s2 "2ª sessão do mesmo clone"; cmp -s "$bef" "$cj"; ok $? "trust: ...não regrava o arquivo (já confiado) nem ganha chave nova"; pv stop dog-remote-s2 </dev/null
  rs; cjput "$(jq -nc --arg k "$RGREPO" '{userID:"u-123",projects:{($k):{hasTrustDialogAccepted:false,keep:7}}}')"
  opened dog-remote-s3 "seed com a entrada do clone já existente e sem confiança"; jq -e --arg k "$RGREPO" '.projects[$k] == {"hasTrustDialogAccepted":true,"keep":7,"allowedTools":[]}' "$cj" >/dev/null; ok $? "trust: ...a entrada existente é MESCLADA (o campo alheio fica, a confiança liga)"; pv stop dog-remote-s3 </dev/null
  rs; mkdir -p "$T/dots"; mv "$cj" "$T/dots/claude.json"; ln -s "$T/dots/claude.json" "$cj"
  opened dog-remote-s4 "seed com ~/.claude.json que é um LINK (arquivo de dotfiles)"; [ -L "$cj" ] && jq -e --arg k "$RGREPO" '.projects[$k].hasTrustDialogAccepted == true' "$T/dots/claude.json" >/dev/null; ok $? "trust: ...a gravação segue o link (o link continua link e o arquivo de verdade ganha a chave)"; pv stop dog-remote-s4 </dev/null
  rm -f "$cj"; find "$T/dots" -mindepth 1 -delete 2>/dev/null
  rs; printf '{ isto não é json' > "$cj"; refused dog-remote-f1 "seed com ~/.claude.json ILEGÍVEL: não grava nada" JSONDecodeError
  rs; cjput "$(jq -nc --arg k "$RGREPO" '{projects:{($k):"x"}}')"; refused dog-remote-f2 "seed com a entrada do clone que não é objeto" 'não é um objeto'
  cfg 3; install_host
}

g_shard() {  # o filtro do PRÓPRIO selftest (GCSSH_SHARD, GCSSH_ONLY, GCSSH_MUTANTS_ONLY): fatia inválida, ou filtro que não pega nada, não pode sair verde (gate de 23/10 da ga-w7qwl1.1.8: GCSSH_SHARD=10/10 rodava zero e saía 0)
  # cada filho é ESTE arquivo com um filtro; os de recusa levam GCSSH_NO_MUTANTS=1: se a validação voltar a deixar passar, o filho roda "zero casos" e não a campanha de mutantes
  local s oo rr
  shard_child() { env -u GCSSH_ONLY -u GCSSH_NO_MUTANTS -u GCSSH_MUTANTS_ONLY -u GCSSH_SHARD -u GCSSH_MUTANT GCSSH_UNDER_TEST="$P" "$@" bash "$0" 2>&1; }  # o filho NÃO herda os filtros de quem roda este grupo (GCSSH_ONLY=shard pulava o bloco de mutantes do controle positivo)
  for s in 10/10 3/3 0/0 5 /3 3/ 1x/2 1/2x 1/2/3 -1/3 1/-3 ' 1/3' '1/ 3' '1 /3' '1/3 ' 08/10 00/10 0/00 1/0 1/010 1.5/3 12345/99999 99999999999999999999/100000000000000000001; do
    oo=$(shard_child GCSSH_NO_MUTANTS=1 GCSSH_SHARD="$s"); rr=$?
    [ $rr = 2 ] && [ "$(printf '%s\n' "$oo" | grep -c 'GCSSH_SHARD tem que ser K/N')" = 1 ]; ok $? "shard: GCSSH_SHARD='$s' é recusada com exit 2 e a causa (rc=$rr: $(printf '%s' "$oo" | head -c 90))"
  done
  # fatia VÁLIDA que não pega nada: passa pela validação (não é exit 2) e a falha é a de "nada rodou" (exit 1), nunca um 0/0 verde
  for s in 0/1 0/2 1/2 9/10 0/9999 9998/9999; do
    oo=$(shard_child GCSSH_NO_MUTANTS=1 GCSSH_SHARD="$s"); rr=$?
    [ $rr = 1 ] && printf '%s\n' "$oo" | grep -q 'NADA RODOU'; ok $? "shard: GCSSH_SHARD='$s' é aceita, e sem nada para rodar o selftest falha com 'NADA RODOU' (rc=$rr: $(printf '%s' "$oo" | head -c 90))"
  done
  oo=$(shard_child GCSSH_SHARD=9998/9999); rr=$?
  [ $rr = 1 ] && printf '%s\n' "$oo" | grep -q 'NADA RODOU' && ! printf '%s\n' "$oo" | grep -q 'mutante '; ok $? "shard: fatia válida que cai em ZERO mutantes (9998/9999, mutantes ligados) falha em vez de '0/0 ok' (rc=$rr: $(printf '%s' "$oo" | tail -c 90))"
  oo=$(shard_child GCSSH_NO_MUTANTS=1 GCSSH_ONLY=grupo-que-nao-existe); rr=$?
  [ $rr = 1 ] && printf '%s\n' "$oo" | grep -q 'NADA RODOU'; ok $? "shard: GCSSH_ONLY com grupo que não existe (erro de digitação) falha em vez de '0/0 ok' (rc=$rr: $(printf '%s' "$oo" | tail -c 90))"
  oo=$(shard_child GCSSH_MUTANTS_ONLY=grupo-que-nao-existe); rr=$?
  [ $rr = 1 ] && printf '%s\n' "$oo" | grep -q 'NADA RODOU'; ok $? "shard: GCSSH_MUTANTS_ONLY com grupo que não existe falha em vez de '0/0 ok' (rc=$rr: $(printf '%s' "$oo" | tail -c 90))"
  # controle positivo: fatia válida que PEGA um mutante roda exatamente esse e sai 0 (a ordem 1 é o primeiro mutante do arquivo; N=9999 > o total, então só a ordem K cai na fatia)
  oo=$(shard_child GCSSH_SHARD=1/9999); rr=$?
  [ $rr = 0 ] && [ "$(printf '%s\n' "$oo" | grep -c '^ok   mutante .* pego')" = 1 ] && printf '%s\n' "$oo" | grep -q '^== final: 1/1 ok ==$' && ! printf '%s\n' "$oo" | grep -q 'NADA RODOU'; ok $? "shard: (controle) GCSSH_SHARD=1/9999 roda exatamente 1 mutante, pego, e sai 0 (rc=$rr: $(printf '%s' "$oo" | tail -c 110))"
}

all() { group proto && g_proto; group dry && g_dry; group live && g_live; group cap && g_cap; group down && g_down; group meta && g_meta; group ident && g_ident; group conf && g_conf; group guard && g_guard; group terr && g_terr; group gate && g_gate; group lay && g_lay; group prep && g_prep; group wt && g_wt; group mbp && g_mbp; group memgate && g_memgate; group adm && g_adm; group gui && g_gui; group diag && g_diag; group acct && g_acct; group gacct && g_gacct; group prof && g_prof; group lr && g_lr; group lrd && g_lrd; group snap && g_snap; group abort && g_abort; group exit && g_exit; group trust && g_trust; group term && g_term; group shard && g_shard; return 0; }

if [ -n "${GCSSH_MUTANT:-}" ]; then all; echo "RESULT $fails/$n"; exit $((fails > 0)); fi
# GCSSH_SHARD=K/N: dois decimais canônicos (sem sinal, sem espaço, sem zero à esquerda: `[ 3 = 03 ]` é falso e $((mn % 010)) é octal, então a fatia ficaria vazia ou trocada sem aviso), N de 1 a 9999 e K de 0 a N-1
# vazio → vale 0/1 (todos os mutantes); qualquer outra forma, ou K >= N → exit 2 e nada roda (nunca um "0/0 ok" verde: o gate de 23/10 reproduziu GCSSH_SHARD=10/10 saindo 0 sem rodar nada)
shard_bad() { echo "GCSSH_SHARD tem que ser K/N (decimais sem sinal nem zero à esquerda, N de 1 a 9999, K de 0 a N-1): '${GCSSH_SHARD}'"; exit 2; }
shv=${GCSSH_SHARD:-0/1}
case "$shv" in */*/*|*[!0123456789/]*|/*|*/) shard_bad;; */*) ;; *) shard_bad;; esac
shk=${shv%/*}; shn=${shv#*/}
case "$shk" in 0|[1-9]*) ;; *) shard_bad;; esac
case "$shn" in [1-9]*) ;; *) shard_bad;; esac
[ ${#shk} -le 4 ] && [ ${#shn} -le 4 ] && [ "$shk" -lt "$shn" ] || shard_bad
[ -n "${GCSSH_MUTANTS_ONLY:-}${GCSSH_SHARD:-}" ] || { all; echo "== $((n-fails))/$n ok =="; }  # GCSSH_MUTANTS_ONLY=grupo ou GCSSH_SHARD=K/N: pula os casos e roda só os mutantes (do grupo / da fatia K de N)

[ -n "${GCSSH_NO_MUTANTS:-}" ] || [ -n "${GCSSH_ONLY:-}" ] || {
  echo "-- controle negativo: cada guarda removida TEM que fazer o grupo que a cobre falhar"
  mn=0; : "${GCSSH_SHARD:=0/1}"
  mutant() {  # mutant GRUPOS DESCRIÇÃO SED-EXPR  (a cópia mutada tem que diferir do original, senão o mutante não testou nada)
    mn=$((mn+1)); [ $((mn % ${GCSSH_SHARD#*/})) = "${GCSSH_SHARD%/*}" ] || return  # GCSSH_SHARD=K/N: só o mutante de ordem ≡ K (mod N); a ordem conta TODOS, de qualquer grupo
    [ -z "${GCSSH_MUTANTS_ONLY:-}" ] || case ",$1," in *",$GCSSH_MUTANTS_ONLY,"*) ;; *) return;; esac
    local m="$T/mut.$RANDOM"; mkdir -p "$m"; sed -e "$3" "$P" > "$m/gc-session-ssh"; chmod +x "$m/gc-session-ssh"; cp "$(dirname "$P")/$GUARDF" "$m/$GUARDF" 2>/dev/null
    if cmp -s "$P" "$m/gc-session-ssh"; then ok 1 "mutante '$2': o sed não mudou nada (o teste do mutante está errado)"; return; fi
    local r; r=$(GCSSH_MUTANT=1 GCSSH_ONLY="$1" GCSSH_UNDER_TEST="$m/gc-session-ssh" bash "$0" 2>&1 | tail -1)
    case "$r" in "RESULT 0/"*) ok 1 "mutante '$2' NÃO foi pego ($r)";; "RESULT "*) ok 0 "mutante '$2' pego ($r)";; *) ok 1 "mutante '$2': execução sem resultado ($r)";; esac
  }
  mutant cap "teto do host" 's/\[ "\$n" -lt @CAP@ \]/true/'
  mutant live "nome exato (sessão)" 's/return q("=" + name)  # sessão/return q(name)  # sessão/'
  mutant live "nome exato no is-running (grep -x do has)" 's/grep -qxF -- "\$1"/grep -qF -- "$1"/'
  mutant live "nome exato no start (grep -x do 'já existe')" 's/grep -qxF -- @NAME@/grep -qF -- @NAME@/'
  mutant live "alvo de painel (=nome:)" 's/return q("=" + name + ":")/return q("=" + name)/'
  mutant guard "guarda de /Users/ (nenhum /Users/ é recusado)" 's/if any(u != cfg.home for u in/if any(False for u in/'
  mutant mbp "guarda de /Users/ (qualquer /Users/ é recusado, até o home do host)" 's/if any(u != cfg.home for u in/if any(True for u in/'
  mutant mbp "presence_gate fora de true/false aceito" 's/if k in h and not isinstance(h\[k\], bool):/if False:/'
  mutant mbp "list-running exige default_host" 's/^    cfg_hosts = load_config()\[2\].get("hosts")$/    cfg_hosts = Cfg().names/'
  mutant mbp "sem regra de presença no start" 's/if cfg.gate and not dry:/if False:/'
  mutant mbp "gate com host vazio avalia o default_host" 's/        if op == "gate" and not arg:  #/        if False:  #/'
  mutant mbp "gate em dry-run libera" 's/    if cfg.gate and dry:/    if False:/'
  mutant mbp "presença ilegível passa (só 'uso' explícito recusa)" 's/if kv.get("presence") != "livre":/if kv.get("presence") == "uso":/'
  mutant mbp "pausa local ignorada" 's/if kv.get("paused") != "0" or kv.get("paused_local") != "0":/if kv.get("paused") != "0":/'
  mutant mbp "rc 99 (pausa/bandeira) não reconhecido" 's/if r.returncode == 99:/if False:/'
  mutant mbp "slot_cap da checagem ignorado" 's/cap = min(cap, g\["slot_cap"\])/pass/'
  mutant mbp "host pelo nome da sessão" 's/return m.group(1) if m else ""/return ""/'
  mutant mbp "sem vigia de prioridade" 's/^    if cfg.gate:  # o vigia nasce.*$/    if False:/'
  mutant mbp "sem conferir o zdot do bundle" 's/^    if cfg.spath:  # o zdot do bundle/    if False:  # o zdot do bundle/'
  mutant mbp "sem ZDOTDIR no lançador" 's/out += \[f"export ZDOTDIR={q(cfg.zdot)}", /out += [/'
  mutant mbp "sem CLAUDE_ENV_FILE no lançador" "s/f\"export CLAUDE_ENV_FILE={q(cfg.zdot + '\/env.sh')}\", //"
  mutant mbp "sem o PATH explícito no lançador" 's/, f"export PATH={q(cfg.spath)}"\]/]/'
  mutant mbp "claude sem o caminho absoluto" 's/^    if cfg.claude_bin:  #/    if False:  #/'
  mutant mbp "comando conferido no PATH do host, não no da sessão" 's/(PATH={q(cfg.spath)}; {look})" if cfg.spath else look/{look}" if cfg.spath else look/'
  mutant mbp "notebook sem session_env aceito" 's/^            if self.sleeps:$/            if False:/'
  mutant mbp "session_env com pasta oculta/repetida aceito" 's/if len(set(dirs)) != len(dirs) or any(c.startswith(".") for d in dirs for c in d.split("\/")):/if False:/'
  mutant mbp "session_env mal formado aceito" 's/if not isinstance(v, dict) or set(v) != {"path", "claude"} or not isinstance(v\["path"\], list) or not v\["path"\]:/if not isinstance(v, dict):/'
  mutant mbp "PATH extra do host" 's/"".join(d + ":" for d in cfg.path_extra)/""/'
  mutant mbp "host que dorme sempre ignorado no list-running" 's/if cfg.sleeps and not cfg.known():/if cfg.sleeps:/'
  mutant mbp "host que NÃO dorme também ignorado no list-running" 's/if cfg.sleeps and not cfg.known():/if not cfg.known():/'
  mutant mbp "registro de sessões nunca marcado" 's/^                open(f, "a").close()/                pass/'
  mutant mbp "list-running engole qualquer falha de host que dorme" 's/except Unreachable as e:  #/except Fail as e:  #/'
  mutant mbp "registro só depois do start confirmado" 's/^        cfg.mark(name, True)$/        pass/'
  mutant mbp "recusa clara do host não limpa o registro" 's/^            cfg.mark(name, False)$/            pass/'
  mutant mbp "list-running apaga registro mais novo que a pergunta" 's/older = os.stat(os.path.join(run_d, m)).st_mtime < t0/older = bool(os.stat(os.path.join(run_d, m)))/'
  mutant mbp "notebook sem regra de presença aceito" 's/if self.sleeps and not self.gate:/if False:/'
  mutant mbp "número do pool lido como host" 's/if m and m.group(1).isdigit():/if False:/'
  mutant memgate "mem_free_pct acima de 100 vira número" 's/ and int(mem_raw) <= 100//'
  mutant memgate "mem_free_pct com dígito não ASCII vira número" 's/mem_raw.isascii() and //'
  mutant memgate "mem_free_pct com zeros demais vira número" 's/ and len(mem_raw) <= 3//'
  mutant memgate "mem_free_pct não é repassado no JSON do gate" 's/, "mem_free_pct": mem}/}/'
  mutant memgate "mem_free_pct ilegível vira 0 (um número inventado)" 's/\(mem = int(mem_raw) if .*\) else None$/\1 else 0/'
  mutant memgate "o gate não confere o helper do worktree (libera um host que o start recusa)" 's/^        why = wt_helper_gap(cfg)$/        why = ""/'
  mutant memgate "helper ausente conta como presente (rc do teste ignorado)" 's/^    if rc:$/    if False:/'
  mutant memgate "host que não responde ao conferir o helper vira 'libera'" 's/^        return f"não consegui conferir o helper do worktree em/        return ""  # f"não consegui conferir o helper do worktree em/'
  mutant dry "lançador de pool do mini não vira claude" 's/^    command = re.sub(.*$/    command = m.map(req.get("command") or "")/'
  mutant dry "lançador de pool: sem a âncora do começo (env X=1 <lançador> também vira)" 's/re.sub("^" + /re.sub("" + /'
  mutant dry "lançador de pool: sem a fronteira do fim (<lançador>.bak também vira)" 's/ + r"(?=\\s|\$)", "claude"/ + "", "claude"/'
  mutant dry "lançador de pool: de qualquer pasta de packs (packs/outro também vira)" 's#^POOL_WRAPPER = "/packs/town-deltas/assets/scripts/#POOL_WRAPPER = "/packs/[^ ]*/#'
  mutant dry "filtro de env" 's/ or (SECRETISH.search(k) and k not in cfg.env_allow)//;s/not ENV_OK.fullmatch(k)/False/'
  mutant proto "exit 2 das desconhecidas" 's/        return 2$/        return 0/'
  mutant down "marcador de fim" 's/if BEGIN not in lines or END not in lines:/if BEGIN not in lines:/'
  mutant down "erro de ssh (rc 255)" 's/if p.returncode == 255:/if False:/'
  # identidade do runtime (ga-lghlwgc): cada peça que faz o motor ler a tmux do nó como da própria sessão, uma de cada vez
  mutant ident "o start não grava a identidade" 's/^                stamped = meta_stamp(cfg, name, req.get("env"))$/                stamped = []/'
  mutant ident "identidade gravada também com o preparo recusado" 's/^            if rc == 0:  # preparou sem abrir nada/            if True:  # preparou sem abrir nada/'
  mutant ident "start que falha na abertura deixa a identidade" 's/^            meta_unstamp(cfg, name, stamped)  # recusa clara/            pass  # recusa clara/'
  mutant ident "valor torto gravado" 's|^IDENT_OK = re.compile(.*$|IDENT_OK = re.compile(r".*")|'
  mutant ident "o token fica de fora" 's/^IDENT_KEYS = ("GC_SESSION_ID", "GC_INSTANCE_TOKEN", "GC_RUNTIME_EPOCH")/IDENT_KEYS = ("GC_SESSION_ID", "GC_RUNTIME_EPOCH")/'
  mutant ident "a época fica de fora" 's/^IDENT_KEYS = ("GC_SESSION_ID", "GC_INSTANCE_TOKEN", "GC_RUNTIME_EPOCH")/IDENT_KEYS = ("GC_SESSION_ID", "GC_INSTANCE_TOKEN")/'
  mutant ident "escrita de meta que falha derruba o start" 's/^            cfg.log(f"start {name}: n.*gravei {k} no meta.*$/            raise/'
  mutant ident "chave ausente no env derruba o start" 's/^        if not isinstance(v, str) or not IDENT_OK.fullmatch(v):/        if False:/'
  mutant cap "flock no mini" 's/fcntl.flock(lf, fcntl.LOCK_EX)/pass/'
  mutant terr "tmux sem acesso tolerado como 'sem servidor'" 's/\*"error connecting to"\*"(No such file or directory)"\*/*"error connecting to"*/'
  mutant terr "has engole o erro do tmux (vira 'false')" 's/s=\$(sessions) || return 2;/s=$(sessions);/'
  mutant live "melhor esforço: sessão ausente passa a dar erro" 's/\[ "\$r" -ne 1 \] || exit 0;/true;/'
  mutant live "stop não confere que a sessão sumiu" 's/\[ \$? -eq 1 \] || { echo "sessão @NAME@ continua/true || { echo "sessão @NAME@ continua/'
  mutant gate "sem a chave de liberação" 's/    if not cfg.released:/    if False:/'
  mutant gate "liberação de qualquer tipo (str() em vez de só texto)" 's/rb.strip() if isinstance(rb, str) else ""/str(rb).strip() if rb is not None else ""/'
  mutant gate "nome de teste sem o hífen (remote-e2e1 vira teste)" 's/remote-(?:e2e|test)-\[A-Za-z0-9_-\]+/remote-(?:e2e|test)[A-Za-z0-9_-]*/'
  mutant gate "nome de teste sem âncora (my-remote-e2e-1 vira teste)" 's/if TEST_RE.fullmatch(name):/if TEST_RE.search(name):/'
  mutant gate "sem conferir o sha do guarda" 's/\[ "\$h" = {sha} \] ||/true ||/'
  mutant gate "sem rodar o --selfcheck" 's/o=\$({py} -I {g} --selfcheck {st} {q(work_dir)} 2>&1)/o=$(true)/'
  mutant gate "script do host que sai 0 (a recusa vira 'abriu')" 's/exit {EX_POLICY}/exit 0/g'
  mutant gate "guarda do repositório ilegível passa" 's/^        raise Fail(f"sessão real {name!r} recusada: não consegui ler.*$/        sha = ""/'
  # camada da SESSÃO (ga-w7qwl1.2.7): cada peça que tira o guarda do ~/.claude pessoal do host, uma de cada vez
  mutant lay "o último --settings do comando não precisa ser o do bundle" 's/if used != bundle_settings:/if False:/'
  mutant lay "vale o PRIMEIRO --settings, não o último" 's/last = argv\[i + 1\] if i + 1 < len(argv) else ""/last = last or (argv[i + 1] if i + 1 < len(argv) else "")/'
  mutant lay "a sessão confere o guarda do ~/.claude do host" 's/g, st = q(f"{cfg.root}\/guard\/{GUARD}"), q(bundle_settings)/g, st = q(f"{cfg.home}\/.claude\/hooks\/{GUARD}"), q(bundle_settings)/'
  mutant lay "o --selfcheck lê o settings.json PESSOAL do host" 's/g, st = q(f"{cfg.root}\/guard\/{GUARD}"), q(bundle_settings)/g, st = q(f"{cfg.root}\/guard\/{GUARD}"), q(f"{cfg.home}\/.claude\/settings.json")/'
  mutant lay "o python3 da conferência ignora o PATH da sessão" 's/py = f"env PATH={q(cfg.spath)} python3" if cfg.spath else "python3"/py = "python3"/'
  mutant lay "host que dorme usa a camada home por padrão" 's/h.get("guard_layer", "session" if self.sleeps else "home")/h.get("guard_layer", "home")/'
  mutant lay "camada home aceita em host que dorme" 's/if self.sleeps and self.guard_layer != "session":/if False:/'
  mutant lay "guard_layer de qualquer valor é aceito" 's/if not isinstance(self.guard_layer, str) or self.guard_layer not in ("home", "session"):/if False:/'
  mutant lay "o dry-run não diz onde fica o guarda" 's/} if cfg.guard_layer == "session" else {}),/} if False else {}),/'
  mutant prep "sem o preparo no start" 's/\.replace("@PREP@", prepare_script(cfg))/.replace("@PREP@", "")/'
  mutant prep "sem gravar a identidade git" 's/^git -C "\$W" config --worktree user.name "\$N" \&\& git -C "\$W" config --worktree user.email "\$N@gastown.invalid" || pfail/true || pfail/'
  mutant prep "sem conferir que a identidade gravada é a que vale" 's/^\[ "\$(git -C "\$W" config --get user.name)" = "\$N" \] \&\& \[ "\$(git -C "\$W" config --get user.email)" = "\$N@gastown.invalid" \] || pfail/true || pfail/'
  mutant prep "core.bare não sai do config compartilhado (o commit do worktree quebra)" 's/ \&\& git -C "\$C" config --unset core.bare;/;/'
  mutant prep "sem conferir que a pasta é worktree git" 's/^\[ "\$(git -C "\$W" rev-parse --is-inside-work-tree 2>\/dev\/null)" = true \] || pfail/true || pfail/'
  mutant prep "pasta ausente não recusa (o mkdir do start a criaria)" 's/^\[ -d "\$W" \] || pfail/true || pfail/'
  mutant prep "sem gravar a confiança da pasta" 's/pr.update(hasTrustDialogAccepted=True, hasCompletedProjectOnboarding=True)/pr.update(hasCompletedProjectOnboarding=True)/;s/ and back\["hasTrustDialogAccepted"\] is True//'
  mutant prep "~/.claude.json ausente/ilegível vira {} e é regravado" 's/^    d = json.load(open(p))  #/    d = {}  #/'  # âncora no CÓDIGO, não no texto do comentário (reescrito, o padrão antigo deixou de casar e o mutante virou no-op)
  mutant prep "a recusa do preparo sai 0 (o start 'abriu' sem sessão)" 's/exit @EXPREP@/exit 0/'
  mutant prep "preparo desligado por padrão" 's/self.prepare = h.get("worktree_prepare", not self.gate)/self.prepare = h.get("worktree_prepare", False)/'
  mutant prep "preparo ligado por padrão também no notebook" 's/self.prepare = h.get("worktree_prepare", not self.gate)/self.prepare = h.get("worktree_prepare", True)/'
  mutant prep "worktree_prepare fora de true/false aceito" 's/if "worktree_prepare" in h and not isinstance(h\["worktree_prepare"\], bool):/if False:/'
  mutant prep "o dry-run não diz o preparo" 's/prepare=({"git_user": name,.*$/prepare=None,/'
  mutant dry "o dry-run não diz a recusa de política que o start daria" 's/            would_refuse = str(e)/            pass/'
  mutant dry "o dry-run diz 'teste' para tudo" 's/session_kind="teste" if TEST_RE.fullmatch(name) else "real"/session_kind="teste"/'
  mutant wt "o start não chama o wt-add" 's/\.replace("@WTADD@", wtadd_sh(wt, name) if wt else "")/.replace("@WTADD@", "")/'
  mutant wt "wt-add que falha não derruba o start" 's/; exit {EX_PREP}; }}\\n"/; true; }}\\n"/'
  mutant wt "wt-add sem GT_REMOTE_GIT (o script cairia no HOME dele)" 's/GT_REMOTE_GIT={q(wt\[.git.\])} {q(wt/{q(wt/'
  mutant wt "sem o piso do prazo do start" 's/start_timeout = max(cfg.start_timeout, WT_START_FLOOR) if wt else cfg.start_timeout/start_timeout = cfg.start_timeout/'
  mutant wt "o work_dir do template vale no lugar do worktree" 's/        p\["work_dir"\] = wt\["path"\].*$/        pass/'
  mutant wt "guarda de clone ANTES do wt-add (aprova a pasta ausente)" 's/replace("@GATE0@", "" if wt else gate).replace("@GATE1@", gate if wt else "")/replace("@GATE0@", gate).replace("@GATE1@", "")/'
  mutant wt "start que falha depois do wt-add não recolhe o worktree" 's/            + "trap .*$/            + "")/'
  mutant wt "stop recolhe mesmo com alteração não commitada" '/\[ -z "\$wst" \] ||/d'
  mutant wt "stop recolhe mesmo com commit que o origin não tem" 's/\[ "\$wpub" -eq 1 \] ||/true ||/'
  mutant wt "git que não lê o worktree vira 'limpo'" 's/wst=\$(git -C @WT@ status --porcelain 2>"\$wse") ||.*$/wst=$(git -C @WT@ status --porcelain 2>\/dev\/null) || :/;s/wh=\$(git -C @WT@ rev-parse HEAD 2>\/dev\/null) ||.*$/wh=$(git -C @WT@ rev-parse HEAD 2>\/dev\/null) || :/'
  mutant wt "wt-rm que falha derruba o stop" 's/wtclean\\nexit 0"/wtclean"/;s/echo "WT kept wt-rm falhou: \$(printf %s "\$wo" | tail -n 1)"; return 0;/exit 1;/'
  mutant wt "stop sem GT_REMOTE_GIT no wt-rm" 's/wo=\$(GT_REMOTE_GIT=@GR@ @BIN@ wt-rm/wo=$(@BIN@ wt-rm/'
  mutant wt "o branch publicado fica no repositório" '/\[ -z "\$wb" \] || git -C @REPO@ update-ref -d/d'
  mutant wt "papel fora do mapa também ganha worktree" 's/rig = cfg.wt_rigs.get(m.group(1)) if m else None/rig = next(iter(cfg.wt_rigs.values()), None) if m else None/'
  mutant wt "nome impróprio para worktree aceito" 's/    if not WT_NAME_RE.fullmatch(name):/    if False:/'
  mutant wt "worktree_rigs de qualquer forma aceito" 's/        if not isinstance(wr, dict) or not all(.*$/        if False:/'
  mutant wt "cauda de bead lida como pedido de host" 's/if m.group(2) == "" or m.group(1) == "adhoc":/if m.group(1) == "adhoc":/'
  mutant wt "adhoc lido como pedido de host" 's/if m.group(2) == "" or m.group(1) == "adhoc":/if m.group(2) == "":/'
  mutant wt "pedido de host no meio do nome vira cauda (host errado cai no padrão)" 's/if m.group(2) == "" or m.group(1) == "adhoc":/if True:/'
  mutant wt "stop com worktree sem o piso de prazo" 's/max(cfg.timeout, WT_STOP_FLOOR) if wt else 0)/0)/'
  mutant wt "stop com nome impróprio para worktree falha em vez de derrubar a sessão" 's/    except Fail as e:  # stop: nome/    except OSError as e:  # stop: nome/'
  mutant wt "wt-add que morre no meio não é desfeito" 's/ || wtundo; echo/ || true; echo/'
  mutant wt "o desfazer pega até a pasta que já existia antes do start" 's/\[ \\"\$wpre\\" -eq 1 \] || wtundo;/wtundo;/'
  mutant wt "o desfazer não tira o branch novo" 's/\[ "\$wub" = "\$wum" \] \&\& git/false \&\& git/'
  mutant wt "o desfazer não chama o wt-rm" 's/^  GT_REMOTE_GIT=@GR@ @BIN@ wt-rm @RIG@ @NAME@ >\/dev\/null 2>\&1$/  :/'
  mutant wt "aviso do git em stderr é jogado fora (parte da árvore não lida vira 'limpo')" 's/status --porcelain 2>"\$wse"/status --porcelain 2>\/dev\/null/'
  mutant wt "o preparo recusado só vai ao log, sem o evento refused (o placar não vê)" 's/^            cfg.event("refused", name, reason="preparo do worktree: "/            pass  # cfg.event("refused", name, reason="preparo do worktree: "/'
  mutant wt "worktree_bin ignorado: o helper volta a ser o do Hetzner" 's/^            "bin": cfg.wt_bin}/            "bin": f"{cfg.home}\/gt-remote\/bin\/hetzner-remote-git.sh"}/'
  mutant wt "worktree_git ignorado: a raiz dos clones volta a ser a do Hetzner" 's/^    gr = cfg.wt_git  #/    gr = f"{cfg.home}\/gt-remote\/git"  #/'
  mutant wt "worktree_bin mal formado vira 'ausente' em silêncio (padrão do Hetzner)" 's|self.wt_bin = self.need(h, "worktree_bin", PATH_RE, self.home + |self.wt_bin = (h.get("worktree_bin") if isinstance(h.get("worktree_bin"), str) and PATH_RE.fullmatch(h.get("worktree_bin")) else None) or (self.home + |'
  mutant acct "claude_account nunca lido (a sessão nunca ganha a chave)" 's/^        if ca is not None:$/        if False:/'
  mutant acct "claude_account de qualquer forma aceito" 's/            if not isinstance(ca, dict) or set(ca) - {"current_file", "secret"}:/            if False:/'
  mutant acct "sessão que não é claude também ganha a chave (e toca no cofre)" 's/^    elif cfg.acct and runs_claude(p\["command"\]):$/    elif cfg.acct:/'
  mutant acct "claudette lido como claude (sem a fronteira do fim)" '/^CLAUDE_CMD = /s/(?=\\s|\$)//'
  mutant acct "o dry-run lê o cofre e imprime a chave" 's/^            secrets\[OAUTH_ENV\] = "<chave da conta atual do pool: não lida no dry-run>"$/            secrets[OAUTH_ENV] = acct_key(cfg, acct_view["current"] or "x@y.z")/'
  mutant acct "e-mail da conta de qualquer forma (vai para o argv do secret)" 's/^ACCT_EMAIL = re.compile(.*$/ACCT_EMAIL = re.compile(r".+")/'
  mutant acct "saída do secret com rc != 0 aceita como chave" 's/    if r.returncode == 0 and tok.startswith("sk-ant-")/    if tok.startswith("sk-ant-")/'
  mutant acct "saída sem sk-ant- aceita como chave" 's/ and tok.startswith("sk-ant-") and len(tok) > 16//'
  mutant acct "chave com espaço no meio aceita" 's/ and not any(c.isspace() for c in tok)//'
  mutant acct "rc 4 sem 'Not found' lido como conta sem chave" 's/ and "not found" in r.stderr.decode("utf-8", "replace").lower()//'
  mutant acct "recusa da chave sem evento refused" 's/^                cfg.event("refused", name, reason=f"chave da conta Claude {email} indisponível")$/                pass/'
  mutant acct "chave como export (o vigia e o resto do lançador a herdam)" 's/    assign = "".join(f"{k}={q(v)} " for k, v in (secrets or {}).items())/    assign = "".join(f"export {k}={q(v)}; " for k, v in (secrets or {}).items())/'
  mutant acct "mensagem de recusa repete o que o secret escreveu" 's/ilegível (cofre fechado ou secret falhou, rc={r.returncode}/ilegível (cofre fechado ou secret falhou, rc={r.returncode} saída={tok}/'
  mutant lr "cache nunca lido" 's/^        if hit is not None:$/        if False:/'
  mutant lr "start não invalida ANTES do ssh" 's/^        lr_invalidate(cfg)  # o list-running guardado deixa.*$/        pass/'
  mutant lr "start não invalida DEPOIS do ssh" 's/^            lr_invalidate(cfg)  # depois do ssh do start$/            pass/'
  mutant lr "stop não invalida" 's/^            lr_invalidate(cfg)  # stop, depois.*$/            pass/'
  mutant lr "start não renova a idade do registro ao terminar" 's/^            cfg.renew(name)  # em TODO.*$/            pass/'
  mutant lr "resposta lida antes de um start/stop é gravada mesmo assim" 's/^    if gen is not None and lr_gen(cfg) == gen:/    if gen is not None:/'
  mutant lr "prazo ignorado (cache vale para sempre)" 's/return live if 0 <= time.time() - ts < cfg.list_ttl else None/return live/'
  mutant lr "relógio que voltou (idade negativa) vale" 's/return live if 0 <= time.time() - ts < cfg.list_ttl/return live if time.time() - ts < cfg.list_ttl/'
  mutant lr "geração gravada no arquivo ignorada" 's/if c.get("gen") != gen or not isinstance(ts, (int, float))/if not isinstance(ts, (int, float))/'
  mutant lr "forma da lista não conferida" 's/ or not isinstance(live, list) or not all(isinstance(x, str) for x in live)//'
  mutant lr "dry-run usa o cache" 's/    gen = None if dry or not cfg.list_ttl else lr_gen(cfg)/    gen = None if not cfg.list_ttl else lr_gen(cfg)/'
  mutant lr "list_cache_s 0 ainda grava" 's/    gen = None if dry or not cfg.list_ttl else lr_gen(cfg)/    gen = None if dry else lr_gen(cfg)/'
  mutant lr "list_cache_s de qualquer forma aceito" 's/        if not isinstance(self.list_ttl, int) or isinstance(self.list_ttl, bool) or not 0 <= self.list_ttl <= LIST_TTL_MAX:/        if False:/'
  mutant lr "list_cache_s booleano aceito" 's/ or isinstance(self.list_ttl, bool)//'
  mutant lr "list_cache_s negativo aceito" 's/or not 0 <= self.list_ttl <= LIST_TTL_MAX:/or not -9 <= self.list_ttl <= LIST_TTL_MAX:/'
  mutant lr "list_cache_s sem teto" 's/or not 0 <= self.list_ttl <= LIST_TTL_MAX:/or not 0 <= self.list_ttl:/'
  mutant lr "sem list_cache_s o cache fica desligado" 's/h.get("list_cache_s", LIST_TTL)/h.get("list_cache_s", 0)/'
  mutant lr "geração ilegível vale como 'sem invalidação'" '/ValueError = bytes que não são texto/{n;s/return None/return ""/;}'
  mutant lr "geração ausente conta como ilegível (cache nunca liga antes do 1º start)" '/^def lr_gen/,/^def lr_invalidate/s/^        return ""$/        return None/'
  mutant lr "lista do cache reconcilia o registro de sessões" 's/if not dry and t0 is not None:/if not dry:/'
  mutant lr "falha ao invalidar derruba o start" 's/^        cfg.log(f"list-running: não consegui trocar a geração do cache.*$/        raise/'
  # lrd (ga-sml4tqk): o fato "o host não respondeu" — cada guarda do cache negativo removida TEM que reprovar o grupo
  mutant lrd "fato 'fora' nunca lido (cada chamada paga o ssh)" 's/^        down = lr_down_read(cfg, gen) if cfg.down_ttl else None$/        down = None/'
  mutant lrd "prazo do fato 'fora' ignorado (vale para sempre)" 's/return (msg, int(age)) if 0 <= age < cfg.down_ttl else None/return (msg, int(age))/'
  mutant lrd "relógio que voltou (idade negativa) vale como 'fora'" 's/return (msg, int(age)) if 0 <= age < cfg.down_ttl/return (msg, int(age)) if age < cfg.down_ttl/'
  mutant lrd "geração gravada no fato 'fora' ignorada" 's/    if c.get("gen") != gen or not isinstance(ts, (int, float)) or not isinstance(msg, str) or not msg:/    if not isinstance(ts, (int, float)) or not isinstance(msg, str) or not msg:/'
  mutant lrd "motivo vazio no fato 'fora' aceito" 's/ or not isinstance(msg, str) or not msg:/ or not isinstance(msg, str):/'
  mutant lrd "resposta cortada também vira 'fora' (só o ssh que não respondeu pode)" 's/^    except Unreachable as e:  # só "não respondeu"/    except Fail as e:  # só "não respondeu"/'
  mutant lrd "start e stop não apagam o fato 'fora'" 's/(("cache.json", cfg.list_ttl), ("down.json", cfg.down_ttl))/(("cache.json", cfg.list_ttl),)/'
  mutant lrd "host de volta não apaga o fato 'fora'" 's/^            os.unlink(lr_path(cfg, "down.json"))  # o host respondeu.*$/            pass/'
  mutant lrd "list_down_cache_s de qualquer forma aceito" 's/^        if not isinstance(self.down_ttl, int) or isinstance(self.down_ttl, bool) or not 0 <= self.down_ttl <= LIST_DOWN_TTL_MAX:/        if False:/'
  mutant lrd "list_down_cache_s sem teto" 's/or not 0 <= self.down_ttl <= LIST_DOWN_TTL_MAX:/or not 0 <= self.down_ttl:/'
  mutant lrd "list_down_cache_s booleano aceito" 's/ or isinstance(self.down_ttl, bool)//'
  mutant lrd "sem list_down_cache_s o fato 'fora' fica desligado" 's/h.get("list_down_cache_s", LIST_DOWN_TTL)/h.get("list_down_cache_s", 0)/'
  mutant lrd,mbp "o fato guardado volta a ser registrado no log (UnreachableCached vira Unreachable)" 's/raise UnreachableCached(f"/raise Unreachable(f"/'
  mutant lrd "erro que só repete o fato guardado volta a ser registrado no log" 's/        if isinstance(e, FailCached):  # só o fato guardado/        if False:  # só o fato guardado/'
  mutant lrd "falha nova de um host fora some junto com a repetida do fato guardado" 's/                bad_fresh = bad_fresh or not isinstance(e, UnreachableCached)/                pass/'
  mutant mbp "linha 'não conta' do host que dorme sai a cada chamada" 's/                if not isinstance(e, UnreachableCached):  # a do fato guardado/                if True:  # a do fato guardado/'
  mutant lrd "list_cache_s 0 ainda guarda o fato 'fora'" 's/    gen = None if dry or not cfg.list_ttl else lr_gen(cfg)/    gen = None if dry else lr_gen(cfg)/'
  mutant lrd "dry-run usa o fato 'fora'" 's/    gen = None if dry or not cfg.list_ttl else lr_gen(cfg)/    gen = None if not cfg.list_ttl else lr_gen(cfg)/'
  mutant abort "stop não grava a marca <nome>.stop" 's/mkdir -p @RUN@ && : > @RUN@\/@NAME@\.stop/true/'
  mutant abort "1ª chamada do start não apaga a marca (um stop antigo trava o start novo)" 's/^    prep_body = """rm -f @STOPF@$/    prep_body = """true/'
  mutant abort "2ª chamada do start não olha a marca (abre depois do stop)" 's/^\[ ! -e @STOPF@ \] || .*$/true/'
  mutant abort "stop não poda as marcas .stop antigas (elas se acumulam para sempre)" 's/^find @RUN@ -maxdepth 1 -name .*\.stop. -mmin +1440 .*$/true/'
  mutant abort "a poda não tem limite de idade (leva a marca que o stop acabou de gravar)" 's/ -mmin +1440//'
  # gui (ga-w7qwl1.1.8): (3) o stop prova a ausência · (4) o start varre as órfãs · (6) recusa sem gui/deslogado/ilegível · (1)(2) onde e com que nome o agente nasce
  mutant gui "stop sem bootout (o label continua carregado)" 's/^  launchctl bootout "gui\/\$U\/\$1" >\/dev\/null 2>&1$/  :/'
  mutant gui "agent_down não apaga os arquivos do agente" 's/^  rm -f -- @RUN@\/"\$1"\.plist .*$/  :/'
  mutant gui "agent_down não prova a ausência" 's/^  agent_gone "\$1" || return 1$/  :/'
  mutant gui "prova de ausência aceita qualquer resposta (até 'ainda carregado')" 's/case \$gr in 113|112) return 0;; esac/case $gr in *) return 0;; esac/'
  mutant gui "prova de ausência aceita 'não deu para ver' (rc 1)" 's/case \$gr in 113|112) return 0;; esac/case $gr in 113|112|1) return 0;; esac/'
  mutant gui "domínio gui inexistente (rc 112) não vale como ausência" 's/case \$gr in 113|112) return 0;; esac/case $gr in 113) return 0;; esac/'
  mutant gui "stop não chama o agent_down" 's/ + "agent_down " + q(gui_files(cfg, name)\["label"\]) + " || exit 1"/ + ":"/'
  mutant gui "stop que não provou a ausência termina assim mesmo" 's/" || exit 1"$/" || true"/'
  mutant gui "start sem varredura de órfãs" 's/^agent_sweep || exit 15$/:/'
  mutant gui "varredura depois de criar o agente novo (apaga o próprio agente)" 's/prep_body\.replace("@AGENT0@", agent0)/prep_body.replace("@AGENT0@", "")/;s/\.replace("@NEWSESS@", newsess)/.replace("@NEWSESS@", newsess + agent0)/'
  mutant gui "varredura apaga também o agente de sessão viva" '/grep -qxF -- "\${gl#@PFX@}" && continue/d'
  mutant gui "varredura sem o filtro do prefixo (apaga o que não é nosso)" "s/grep -E '^@PFXRE@\[A-Za-z0-9_-\]+\\\$' | sort -u/grep -E '.' | sort -u/"
  mutant gui "varredura só olha os arquivos de run/ (não o domínio)" "s/; printf '%s\\\\n' \"\\\$gd\" | awk -v p=@PFX@ 'index(\\\$NF,p)==1{print \\\$NF}'; }/; }/"
  mutant gui "varredura só olha o domínio (não os arquivos de run/)" 's/{ ls @RUN@ 2>\/dev\/null | sed -n/{ : | sed -n/'
  mutant gui "órfã que não se conseguiu remover não impede o start" 's/^    agent_down "\$gl" || return 1$/    agent_down "$gl" || true/'
  mutant gui "recusa do start deixa o agente carregado" 's/rm -f @LAUNCH@; agent_down @LABEL@; exit 15; }/rm -f @LAUNCH@; exit 15; }/g'
  mutant gui "start aceita qualquer veredito do agente" 's/^\[ "\$gv" = ok \] || {/true || {/'
  mutant gui "login ilegível passa" 's/^if \[ "\$rc" -ne 0 \] || \[ "\$lt" -eq 0 \] || \[ "\$lf" -ge 1 \]; then say "ilegivel rc=\$rc"; exit 0; fi$/:/'
  mutant gui "rc do auth status ignorado (true com rc 1 passa)" 's/if \[ "\$rc" -ne 0 \] || \[ "\$lt" -eq 0 \]/if [ "$lt" -eq 0 ]/'
  mutant gui "true e false juntos na saída passam" 's/ || \[ "\$lf" -ge 1 \]; then say "ilegivel/; then say "ilegivel/'
  mutant gui "plist em ~/Library/LaunchAgents" 's/^    base = f"{cfg.root}\/run\/{label}"$/    base = f"{cfg.home}\/Library\/LaunchAgents\/{label}"/'
  mutant gui "label sem o prefixo fixo" 's/^    label = AGENT_PFX + name$/    label = name/'
  mutant gui "agente que se reergue sozinho (KeepAlive true)" 's/<key>KeepAlive<\/key><false\/>/<key>KeepAlive<\/key><true\/>/'
  mutant gui "agente que carrega fora da sessão gráfica (sem LimitLoadToSessionType)" '/<key>LimitLoadToSessionType<\/key>/d'
  mutant gui "notebook sem gui_agent aceito" 's/^        if self.sleeps and not self.gui:$/        if False:/'
  mutant prof "model_profiles nunca lido (o papel cai na conta do pool)" 's/^        mp = h.get("model_profiles", {})$/        mp = {}/'
  mutant prof "model_profiles de qualquer forma aceito" 's/        if not isinstance(mp, dict) or not all(isinstance(k, str) and ROLE_RE.*$/        if False:/'
  mutant prof "campo do perfil sem validação" 's/                if not isinstance(v\[k\], str) or not rx.fullmatch(v\[k\]) or v\[k\].startswith("-"):/                if False:/'
  mutant prof "chave do perfil ilegível vira chave vazia (a sessão abre sem chave)" 's/^    raise Fail(f"chave do perfil ({item}) ilegível (rc=.*$/    return ""/'
  mutant prof "perfil não esvazia o OAuth (a Anthropic fica de reserva calada)" 's/"ANTHROPIC_API_KEY": "", OAUTH_ENV: "",/"ANTHROPIC_API_KEY": "",/'
  mutant prof "perfil não esvazia a ANTHROPIC_API_KEY" 's/"ANTHROPIC_API_KEY": "", OAUTH_ENV: "",/OAUTH_ENV: "",/'
  mutant prof "perfil e conta do pool juntos (o elif vira if)" 's/^    elif cfg.acct and runs_claude(p\["command"\]):$/    if cfg.acct and runs_claude(p["command"]):/'
  mutant prof "qualquer papel ganha o perfil" 's/    return cfg.profiles.get(role) if m else None/    return next(iter(cfg.profiles.values()), None) if m else None/'
  mutant prof "Kimi WA sem herdar o perfil do GA" 's/    if role == "kimi-worker-wa":/    if False:/'
  mutant prof "chave sem o key_prefix aceita" 's/ and tok.startswith(prof\["key_prefix"\]) and len(tok) > 16//'
  mutant prof "chave do perfil com rc != 0 aceita" 's/    if r.returncode == 0 and tok.startswith(prof/    if tok.startswith(prof/'
  mutant prof "slot haiku com o modelo grande" 's/"ANTHROPIC_DEFAULT_HAIKU_MODEL": small/"ANTHROPIC_DEFAULT_HAIKU_MODEL": big/'
  mutant prof "o dry-run lê o cofre do perfil" 's/^            secrets.update(profile_env(prof, f"<chave do perfil.*$/            secrets.update(profile_env(prof, profile_key(cfg, prof)))/'
  mutant gui "gui_agent fora de true/false aceito" 's/if "gui_agent" in h and not isinstance(h\["gui_agent"\], bool):/if False:/'
  mutant gui "gui_agent sem o claude da session_env aceito" 's/if self.gui and not self.claude_bin:/if False:/'
  mutant gui "sessão que morre logo depois de abrir deixa o agente" 's/\.replace("@ADOWN@", adown)/.replace("@ADOWN@", "")/'
  mutant gui "recusa do domínio gráfico sem a linha 'refused'" 's/^        if rc == EX_GUI:$/        if False:/'
  mutant gui "órfã varrida não vai para o log" 's/if ln.startswith("gui_agent: varreu"):/if False:/'
  mutant gui "2ª chamada sem o piso do veredito do agente (o ssh é cortado com o agente subindo)" 's/max(OPEN_MIN + (cfg.gui_wait if cfg.gui else 0), int(/max(OPEN_MIN, int(/'
  mutant gui "start abandonado lido como recusa do domínio gráfico (o rc 14 vira o do gui_agent)" 's/^EX_GUI = 15/EX_GUI = 14/;s/exit 15/exit 14/g'
  mutant gui "2ª chamada sem as funções do agente (agent_down e o U do gui/<uid> não existem lá)" 's/\.replace("@AGENT1@", agent1)/.replace("@AGENT1@", "")/'
  # diag (ga-w7qwl1.2.4.2): cada guarda do diagnóstico de login removida TEM que reprovar o grupo diag (ou o gui, nos casos do caminho de sucesso)
  mutant diag "diag nunca gravado (o agente só dá o veredito)" 's/then diag || :; fi$/then :; fi/'
  mutant diag "veredito publicado ANTES do diag (a recusa lê o diag cedo demais)" 's/^if \[ "\$rc" -ne 0 \] || \[ "\$lt" -eq 0 \] || \[ "\$lf" -ge 1 \]; then diag || :; fi$/:/;s/then say deslogado; exit 0; fi$/then say deslogado; diag; exit 0; fi/'
  mutant diag "a recusa não imprime o diag" 's/head -c 2000 @DIAG@ >&2;/:;/'
  mutant diag "a recusa de login não diz que o diag não foi gravado" 's/else echo "diagnostico do agente: nao foi gravado" >&2; fi;; esac/else :; fi;; esac/'
  mutant diag "login ilegível não ganha o diag na recusa" 's/case "\$gv" in deslogado|ilegivel\*)/case "$gv" in deslogado)/'
  mutant diag "agent_down deixa o diag em run/" 's/ @RUN@\/"\$1"\.agent\.diag\*$//'
  mutant diag "diag com a saída crua do auth status (e-mail, organização, token)" 's/echo "auth_status_campos=\${js:-nenhum-campo-reconhecido}"/echo "auth_status_campos=$o"/'
  mutant diag "diag com o conteúdo do arquivo de credencial" 's/tamanho_bytes=\$(clean "\$m")/tamanho_bytes=$(clean "$m") $(cat "$1")/'
  mutant diag "consulta ao cofre com -w (lê o segredo)" 's/security find-generic-password -s/security find-generic-password -w -s/'
  mutant diag "consulta ao cofre sem prazo (diálogo esperando alguém trava o agente)" 's/\[ "\$si" -lt 5 \]/[ "$si" -lt 500 ]/'
  mutant diag "qualquer rc do cofre vira 'existe'" 's/0) echo "existe (rc=0)";; 44)/*) echo "existe (rc=0)";; 44)/'
  mutant diag "CLAUDE_CONFIG_DIR definida lida como não definida" 's/if \[ "\${CLAUDE_CONFIG_DIR+x}" = x \]; then echo "CLAUDE_CONFIG_DIR=definida/if false; then echo "CLAUDE_CONFIG_DIR=definida/'
  mutant diag "stat que não alcança o arquivo lido como 'existe=nao'" 's/\*) echo "existe=nao-sei (\$(clean "\${m##\*: }"))";; esac/*) echo "existe=nao";; esac/'
  mutant diag "arquivo que o processo não lê dito legível" 's/if \[ -r "\$1" \]; then r=sim; else r=nao; fi/r=sim/'
  mutant diag "valor sem tirar o que não é caractere de caminho" 's/LC_ALL=C tr -cd [^|]*| //'
  mutant gui "o caminho de SUCESSO também consulta o cofre e grava diag" 's/^e=\$(tmux/diag; e=$(tmux/'
  # gacct (ga-w7qwl1.2.4.3): o agente do domínio gráfico confere o login pelo lançador, com a chave do pool na env; cada peça, uma de cada vez
  mutant gacct "a conferência nunca passa pelo lançador (volta o 'DESLOGADO' do MBP)" 's/^    return bool(cfg.gui and (secrets or {}).get(OAUTH_ENV))$/    return False/'
  mutant gacct "a conferência passa pelo lançador em qualquer host com chave (o servidor também)" 's/^    return bool(cfg.gui and (secrets or {}).get(OAUTH_ENV))$/    return bool((secrets or {}).get(OAUTH_ENV))/'
  mutant gacct "chave VAZIA (perfil de modelo) também ganha a conferência pelo lançador" 's/^    return bool(cfg.gui and (secrets or {}).get(OAUTH_ENV))$/    return bool(cfg.gui and OAUTH_ENV in (secrets or {}))/'
  mutant gacct "o agente de host gráfico sempre confere pelo lançador (até sem chave)" 's/ --auth-check" if login == "lancador" else / --auth-check" if True else /'
  mutant gacct "o agente chama o lançador sem o --auth-check (apagaria o lançador e abriria uma sessão)" 's/ --auth-check" if login == "lancador" else / " if login == "lancador" else /'
  mutant gacct "o lançador atende --auth-check DEPOIS de se apagar" 's/^    out = \["#!\/bin\/sh"\]$/    out = ["#!\/bin\/sh", "rm -f -- $0"]/;s/^    out += \[.rm -f -- "\$0".,/    out += [/'
  mutant gacct "a chave vai como export (fica no ambiente do shell do lançador)" 's/then {OAUTH_ENV}={q(secrets\[OAUTH_ENV\])} {q(cfg.claude_bin)} auth status; exit/then export {OAUTH_ENV}={q(secrets[OAUTH_ENV])}; {q(cfg.claude_bin)} auth status; exit/'
  mutant gacct "o lançador confere com o claude do PATH, não o da session_env" 's/{q(secrets\[OAUTH_ENV\])} {q(cfg.claude_bin)} auth status; exit/{q(secrets[OAUTH_ENV])} claude auth status; exit/'
  mutant gacct "o lançador perde o rc do claude (exit 0)" 's/auth status; exit \$?; fi/auth status; exit 0; fi/'
  mutant gacct "o lançador confere sem a chave (a env nem existe)" 's/then {OAUTH_ENV}={q(secrets\[OAUTH_ENV\])} {q(cfg.claude_bin)} auth status/then {q(cfg.claude_bin)} auth status/'
  # ga-w7qwl1.2.4.4: o login do claude só importa a sessão que RODA o claude (as leves da prova (g) do MBP não o rodam)
  mutant gui,gacct "a sessão que não roda o claude também é conferida (volta o 'DESLOGADO' da leve, medido 30/10)" 's/return "agente" if runs_claude(p\["command"\]) else "dispensado"/return "agente"/'
  mutant gui,gacct "TODA sessão sem chave é dispensada (a sessão claude deslogada abriria)" 's/return "agente" if runs_claude(p\["command"\]) else "dispensado"/return "dispensado"/'
  mutant gui,gacct "o agente da sessão dispensada leva a conferência do mesmo jeito" 's/chk = "" if login == "dispensado" else subst/chk = "" if False else subst/'
  mutant gui,gacct "o dry-run não diz o modo do login" 's/login_check=lmode, script=/script=/'
  mutant gui,gacct "o evento 'started' não diz o modo do login (a dispensa ficaria calada)" 's/cfg.event("started", name, \*\*({"login_check": lmode} if cfg.gui else {}))/cfg.event("started", name)/'
  mutant gui,gacct "o evento 'started' do host sem gui_agent também carrega login_check" 's/\*\*({"login_check": lmode} if cfg.gui else {}))/**({"login_check": lmode} if True else {}))/'
  mutant gui,gacct "a recusa do caminho da chave manda logar no MBP (remédio errado)" 's/GM_DESLOGADO\["lancador" if lmode == "lancador" else "agente"\]/GM_DESLOGADO["agente"]/'
  mutant gui,gacct "a recusa sem chave diz que o claude não aceitou a chave" 's/GM_DESLOGADO\["lancador" if lmode == "lancador" else "agente"\]/GM_DESLOGADO["lancador"]/'
  # bloco TERMSAFE (ga-azo0gm3): o mutante é uma cópia DESTE arquivo rodada só com o grupo `term` (o provider em teste segue o de verdade); só no Linux, onde o grupo roda. Sem mutante para os traps de TERM/INT/HUP: a corrida do TERM em dobro
  # é probabilística (12 de 40 sem o trap de TERM) e um mutante que às vezes sobrevive é pior que nenhum.
  mutant adm "memória ilegível passa (só o disco é conferido)" 's/if mem is None or disk is None:/if disk is None:/'
  mutant adm "disco ilegível passa (só a memória é conferida)" 's/if mem is None or disk is None:/if mem is None:/'
  mutant adm "memória acima de 100 vira número" 's/^    if mem is not None and mem > 100:$/    if False:/'
  mutant adm "o freio dispara sem job de navegador" 's/if mem < pct and b:/if mem < pct:/'
  mutant adm "o freio dispara sem olhar a memória" 's/if mem < pct and b:/if b:/'
  mutant adm "o piso do freio é «até 20 %» e não «abaixo de 20 %»" 's/if mem < pct and b:/if mem <= pct and b:/'
  mutant adm "ps que falhou com a memória baixa vira «sem job»" 's/if mem < pct and b is None:/if False:/'
  mutant adm "ps que falhou recusa até com a memória folgada" 's/if mem < pct and b is None:/if b is None:/'
  mutant adm "disco no piso recusa" 's/if disk < gb:/if disk <= gb:/'
  mutant adm "disco sem piso" 's/if disk < gb:/if False:/'
  mutant adm "bloco admission mal formado aceito" 's/    if not (isint(pct, 1, 99) and/    if False and (isint(pct, 1, 99) and/'
  mutant adm "o veredito de recusa não diz que o freio foi avaliado" 's/{"host": cfg.host, "ok": False, "reason": why, "slot_cap": None, "admission": True}/{"host": cfg.host, "ok": False, "reason": why, "slot_cap": None}/'
  mutant adm "o veredito de folga não diz que o freio foi avaliado" 's/"reason": "host com folga", "slot_cap": None, "admission": True}/"reason": "host com folga", "slot_cap": None}/'
  mutant adm "ssh fora vira exceção solta em vez de recusa" 's/    except Fail as e:  # ssh fora ou sem resposta/    except ZeroDivisionError as e:  # ssh fora ou sem resposta/'
  mutant adm "o start real não freia" 's/if cfg.admission is not None and not dry and not TEST_RE.fullmatch(name):/if False:/'
  mutant adm "a sessão de teste também freia" 's/ and not TEST_RE.fullmatch(name):  # freio do host/:  # freio do host/'
  mutant adm "o dry-run do gate mede o host" 's/^    if cfg.admission is not None and dry:  #/    if False:  #/'
  mutant adm "admission junto de presence_gate aceito" 's/if self.admission is not None and self.gate:/if False:/'
  # ga-3y30i7y: o stop lê o <nome>.exit antes de apagá-lo (um mutante por decisão: a leitura, a ordem, cada estado, o achatamento, o corte, o rótulo de quem não respondeu, o evento, o log, o filtro da linha EXIT)
  mutant exit "o stop não lê o .exit (a causa some, como antes)" 's/\.replace("@EXITSH@", EXIT_SH)/.replace("@EXITSH@", "")/'
  mutant exit "o .exit é apagado ANTES da leitura" 's/^\(if \[ -n "\$pids" \]; then kill -TERM \$pids 2>\/dev\/null; sleep 1; kill -KILL \$pids 2>\/dev\/null; fi\)$/\1; rm -f @RUN@\/@NAME@.exit/'
  mutant exit "run/ que não dá para olhar vira 'sem arquivo'" 's/^if \[ ! -x @RUN@ \]; then echo "EXIT ilegível"$/if false; then echo "EXIT ilegível"/'
  mutant exit "arquivo ausente vira 'ilegível' (o head tenta e falha)" 's/^elif \[ ! -e "\$xf" \]; then echo "EXIT sem arquivo .exit"$/elif false; then echo "EXIT sem arquivo .exit"/'
  mutant exit "pasta no lugar do arquivo é lida pelo head (um head que sai 0 a leria como arquivo vazio)" 's/^elif \[ -f "\$xf" \] && xv=/elif xv=/'
  mutant exit "o head que não lê vira 'sem arquivo'" 's/^else echo "EXIT ilegível"; fi$/else echo "EXIT sem arquivo .exit"; fi/'
  mutant exit "arquivo vazio vira 'sem arquivo'" 's/\*) echo "EXIT arquivo .exit vazio";; esac/*) echo "EXIT sem arquivo .exit";; esac/'
  mutant exit "arquivo só com espaços vai para o ramo do texto (vira texto em branco; o vazio de verdade continua vazio)" 's/case "\$xv" in \*\[!\[:space:\]\]\*) printf/case "$xv" in *?*) printf/'
  mutant exit "o texto lido não é achatado em uma linha (a 2ª linha do arquivo se perde)" 's/ | tr .\\n\\r. .  .)"/)"/'
  mutant exit "o host lê o arquivo inteiro (sem o corte de 300 bytes)" 's/head -c 300/head -c 100000/'
  mutant exit "resposta sem a linha EXIT diz 'sem arquivo .exit'" 's/ or "ilegível (o host não devolveu a leitura)"/ or "sem arquivo .exit"/'
  mutant exit "linha EXIT sem texto é gravada vazia" 's/ or "ilegível (o host não devolveu a leitura)"//'
  mutant exit "o evento stopped não traz o exit" 's/cfg.event("stopped", name, exit=exit_txt, /cfg.event("stopped", name, /'
  mutant exit "o session-ssh.log não traz o exit" '/^        cfg.log(f"stop {name} exit: {exit_txt}")$/d'
  mutant exit,wt "o filtro da linha EXIT aceita qualquer linha (a do worktree entra no lugar)" 's/if ln.startswith("EXIT ")\]/if True]/'
  # ga-fyl5khc: o fim da saída do comando (o lançador guarda o fim do pane em <nome>.tail; o stop o lê). Um mutante por decisão: a captura, o FIM (não o começo), a cobertura de segredo, o motivo da falha, cada estado da leitura, o achatamento, o corte, a limpeza, o evento e o log
  mutant exit "o pane capturado é descartado (o .tail sai vazio)" 's/capture-pane -p -J -S -60 -t "\$TMUX_PANE" 2>&1); then :/capture-pane -p -J -S -60 -t "$TMUX_PANE" 2>\&1); then tl=""/'
  mutant exit "a captura que falha vira arquivo vazio (o motivo se perde)" 's/else tl="captura falhou: \$tl"; fi/else tl=""; fi/'
  mutant exit "o lançador guarda o COMEÇO do pane, não o fim" 's/ | tail -n 40 | tail -c 4096 | sed -E / | head -n 40 | head -c 4096 | sed -E /'
  mutant exit "a chave sk-ant-... na saída não é coberta" 's/s#sk-ant-\[A-Za-z0-9_-\]+#sk-ant-\*\*\*#g; //'
  mutant exit "o Bearer na saída não é coberto" 's/ s#\[Bb\]earer\[\[:space:\]\]+\[A-Za-z0-9._~+\/=-\]+#Bearer \*\*\*#g;//'
  mutant exit "TOKEN=... na saída não é coberto" 's/; s#(TOKEN|KEY|SECRET|PASSWORD|token|key|secret|password)=\[^\[:space:\]\]+#\\1=\*\*\*#g"/"/'
  mutant exit "o stop não lê o .tail" 's/^if \[ -e "\$tf" \]; then$/if false; then/'
  mutant exit "o stop lê o COMEÇO do .tail" 's/tv=\$(tail -c 400 /tv=$(head -c 400 /'
  mutant exit "o host lê o .tail inteiro (sem o corte de 400 bytes)" 's/tv=\$(tail -c 400 /tv=$(tail -c 100000 /'
  mutant exit "controles do .tail não viram espaço" "s/ | tr '\\\\000-\\\\037\\\\177' ' ')\";;/)\";;/"
  mutant exit ".tail em branco vira sem linha (o campo some)" 's/\*) echo "TAIL arquivo .tail vazio";; esac/*) :;; esac/'
  mutant exit ".tail que não dá para ler vira 'arquivo .tail vazio'" 's/^  else echo "TAIL ilegível"; fi$/  else echo "TAIL arquivo .tail vazio"; fi/'
  mutant exit "pasta no lugar do .tail é lida (um tail que sai 0 a leria como vazio)" 's/^  if \[ -f "\$tf" \] && tv=/  if tv=/'
  mutant exit "resposta TAIL sem texto é gravada vazia" 's/(tail_txt\[-1\] or "ilegível (o host não devolveu a leitura)")/tail_txt[-1]/'
  mutant exit "sem linha TAIL vira 'ilegível' no evento" 's/ if tail_txt else None$/ if tail_txt else "ilegível"/'
  mutant exit "o stop não apaga o .tail" 's/@RUN@\/@NAME@.exit @RUN@\/@NAME@.tail$/@RUN@\/@NAME@.exit/'
  mutant exit "o start não apaga o .tail velho" 's/rm -f @EXITF@ @TAILF@;/rm -f @EXITF@;/'
  mutant exit "o evento stopped não traz o exit_tail" 's/\*\*({"exit_tail": tail_txt} if tail_txt is not None else {}), //'
  mutant exit "o session-ssh.log não traz o exit-tail" 's/cfg.log(f"stop {name} exit-tail: {tail_txt}")/pass/'
  # ga-oonv3sa: a confiança do claude no clone (um mutante por decisão: o modo, cada chave que vale, o valor que vale, quando entra, a ordem, o padrão, a validação, a gravação)
  mutant trust "check não recusa (o que seria recusa vira seed)" 's/^    if mode != "seed":$/    if False:/'
  mutant trust "o seed não liga a confiança" 's/^    e.update(hasTrustDialogAccepted=True)$/    e.update()/'
  mutant trust "a chave do clone não conta como confiança" 's/^    if trusted(pr, w) or trusted(pr, c):$/    if trusted(pr, w):/'
  mutant trust "a chave do worktree não conta como confiança" 's/^    if trusted(pr, w) or trusted(pr, c):$/    if trusted(pr, c):/'
  mutant trust "qualquer valor verdadeiro vale como confiança (só o booleano true vale)" 's/e.get("hasTrustDialogAccepted") is True/e.get("hasTrustDialogAccepted")/'
  mutant trust "check/seed junto do preparo aceito (um dos dois seria ignorado em silêncio)" 's/^        if ct != "off" and self.prepare:$/        if False:/'
  mutant trust "comando que não é o claude também confere" 's/ or not runs_claude(command):$/:/'
  mutant trust "sessão sem worktree do provider também confere" 's/ or not wt or not runs_claude/ or not runs_claude/'
  mutant trust "claude_trust=off não desliga" 's/    if cfg.claude_trust == "off" or not wt/    if not wt/'
  mutant trust "a conferência roda DEPOIS do wt-add (recusar custa um pull do espelho)" 's/@AGENT0@@TRUST@@WTADD@/@AGENT0@@WTADD@@TRUST@/'
  mutant trust "o padrão de host sem preparo é off" 's/h.get("claude_trust", "off" if self.prepare else "check")/h.get("claude_trust", "off")/'
  mutant trust "claude_trust fora de check/seed/off aceito" 's/^        if ct not in ("check", "seed", "off"):$/        if False:/'
  mutant trust "a gravação não segue o link do ~/.claude.json" 's/os.path.realpath(sys.argv\[1\])/sys.argv[1]/'
  mutant trust "o log não repete a linha «gravou»" 's/("gui_agent: varreu", "claude_trust: gravou")/("gui_agent: varreu",)/'
  mutant trust "o seed não diz que gravou" 's/^    print(f"claude_trust: gravou {c}", file=sys.stderr)$/    pass/'
  mutant trust "o dry-run não mostra claude_trust" '/^ *claude_trust=({"mode": cfg.claude_trust/d'
  mutant trust "o modo do arquivo não é mantido" 's/^    os.chmod(t, os.stat(p).st_mode & 0o777)$/    pass/'
  mutant trust "clone que não existe segue como se existisse" 's/^C=$(cd "$R" && pwd -P) || tfail "o clone $R não existe no host"$/C="$R"/'
  mutant trust "projects que não é objeto não é visto" 's/^    assert isinstance(pr, dict), "projects não é um objeto"$/    pass/'
  mutant trust "entrada do clone que não é objeto não é vista" 's/^    assert isinstance(e, dict), "a entrada do clone não é um objeto"$/    pass/'
  mutant trust "o seed não põe allowedTools" 's/^    e.setdefault("allowedTools", \[\])$/    pass/'
  mutant trust "o seed substitui a entrada do clone em vez de mesclar" 's/^    e = pr.setdefault(c, {})$/    e = pr[c] = {}/'
  smutant() {  # smutant GRUPO DESCRIÇÃO SED-EXPR…  (mesma contagem de ordem/fatia do `mutant`)
    mn=$((mn+1)); [ $((mn % ${GCSSH_SHARD#*/})) = "${GCSSH_SHARD%/*}" ] || return
    [ -z "${GCSSH_MUTANTS_ONLY:-}" ] || case ",$1," in *",$GCSSH_MUTANTS_ONLY,"*) ;; *) return;; esac
    [ "$(uname -s)" = Linux ] || return 0
    local g=$1 d=$2 m="$T/smut.$RANDOM" r e; shift 2; mkdir -p "$m"; cp "$0" "$m/self.sh"
    for e in "$@"; do sed -i.bak -e "$e" "$m/self.sh"; done; rm -f "$m/self.sh.bak"
    if cmp -s "$0" "$m/self.sh"; then ok 1 "mutante '$d': o sed não mudou nada (o teste do mutante está errado)"; return; fi
    r=$(GCSSH_MUTANT=1 GCSSH_ONLY="$g" GCSSH_UNDER_TEST="$P" bash "$m/self.sh" 2>&1 | tail -1)
    case "$r" in "RESULT 0/"*) ok 1 "mutante '$d' NÃO foi pego ($r)";; "RESULT "*) ok 0 "mutante '$d' pego ($r)";; *) ok 1 "mutante '$d': execução sem resultado ($r)";; esac
  }
  smutant term "sem o trap : PIPE (o Terminated do filho morto corta o cleanup da aninhada)" 's/^trap : PIPE; //'
  smutant term "a raiz não espera as aninhadas (o timeout vê a raiz sair com uma rodada ainda limpando)" 's/^  if \[ "\${ROOT:-0}" = 1 \]; then   # vazio/  if false; then   # vazio/'
  smutant term "o cleanup não ignora o sinal repetido (um TERM no meio da espera o corta)" "/^  trap '' TERM INT HUP   # sinal repetido/d"
  smutant term "a aninhada se tira do registro ANTES de limpar (a raiz não a vê e não espera)" '/^  \[ "\${ROOT:-0}" = 1 \] || rm -f "\$GCSSH_REG\/\$\$"/d' 's/^  local p i f s$/  local p i f s; [ "${ROOT:-0}" = 1 ] || rm -f "$GCSSH_REG\/$$" 2>\/dev\/null/'
  [ -n "${GCSSH_MUTANTS_ONLY:-}" ] || [ "${GCSSH_SHARD%/*}" != 0 ] || {
  echo "-- contra um stub que só sai 0 (a versão 'anterior' não tinha provider nenhum)"
  printf '#!/bin/sh\nexit 0\n' > "$T/stub"; chmod +x "$T/stub"
  r=$(GCSSH_MUTANT=1 GCSSH_ONLY="proto,dry,cap,down,ident,conf,guard,gate,lay,prep,wt,adm,gui,diag,acct,gacct,prof" GCSSH_UNDER_TEST="$T/stub" bash "$0" 2>&1 | tail -1); echo "stub: $r"
  case "$r" in "RESULT 0/"*|"") ok 1 "stub deveria falhar quase tudo ($r)";; *) ok 0 "stub falha os casos novos ($r)";; esac
  }
  echo "== final: $((n-fails))/$n ok =="
}
# rodar ZERO casos e ZERO mutantes não é sucesso: GCSSH_ONLY / GCSSH_MUTANTS_ONLY com grupo que não existe, GCSSH_NO_MUTANTS junto de outro filtro, ou uma fatia K/N sem nenhum mutante. n é o contador de ok() deste processo (não uma leitura de fora).
[ "$n" -gt 0 ] || { echo "== NADA RODOU: 0 casos e 0 mutantes (GCSSH_ONLY='${GCSSH_ONLY:-}' GCSSH_MUTANTS_ONLY='${GCSSH_MUTANTS_ONLY:-}' GCSSH_SHARD='${GCSSH_SHARD:-}' GCSSH_NO_MUTANTS='${GCSSH_NO_MUTANTS:-}': algum filtro aponta para um grupo ou uma fatia vazia) =="; exit 1; }
[ "$fails" = 0 ]
