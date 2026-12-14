# crew-stop-gate — hook Stop para crew e Mayor (ga-gjako09)

## Contents

• O que é · A soltura do `crew-idle-wake` (ga-tnd1fg2) · Quando bloqueia
• Escapes (o turno encerra sem bloqueio) · Declarar espera (escape c) · Três estados · Rollout
• Chaves · Log e como ler o número · Ativar e prova ao vivo · Limites conhecidos

## O que é
Hook `Stop` do Claude Code (`scripts/crew-stop-gate.py`). Quando uma sessão de crew (ou o Mayor) tenta encerrar o turno **tendo bead
própria pendente**, o hook devolve `decision=block` com o id da bead e «continue ou declare a espera». Nasceu de 03/12: a oracle-wa
encerrou o turno duas vezes prometendo trabalho («I'm working on it now under wa-uyrplx») e ficou parada 34 min e ~2 h. O vigia
`crew-idle-wake` não pegou porque a bead era `open` P0 e ele só olhava `in_progress` (corrigido na ga-tnd1fg2: ver «A soltura do `crew-idle-wake`» abaixo). Este hook age no instante da parada.

## A soltura do `crew-idle-wake` (ga-tnd1fg2)
O vigia lê também a bead `open` P0/P1 `exec:auto` com dono, respeita a espera declarada e, com 2 ordens sem efeito e 1 h de ociosidade acumulada, solta a P0/P1 ao pool com a nota de contexto.
- **Fica com a crew:** P2, a bead com `pilot:no-auto-dispatch`/`no-auto-dispatch`, a bead em retry de gate e toda bead PARADA por outro motivo; o Mayor nunca é esvaziado (as ordens de sempre valem).
- **Falha fechada:** o vigia só solta o que reconhece como seguro e NÃO copia a lista de recusa do Pilot. A bead só sai se, ao mesmo tempo: `issue_type` é `task`, `bug` ou `feature`; título e descrição são texto, a descrição não é vazia e não traz 🚨, `DECISAO`, «só o Athos decide», rebuild ou «diagnóstico»; a metadata não tem `pilot.*` (a marca `pilot.dispatched_at` da própria crew não conta) nem `gc.root_bead_id`/`gc.formula_contract`/`gc.kind`; nenhum rótulo é das famílias `pilot:*`, `gate:*`, `gate-*`, `depends-on:*`, `needs*`, `story:epic-split` nem do park canônico. Campo ausente, ilegível ou de tipo errado é dúvida, e dúvida = a bead segue com a crew (o log diz o motivo, uma vez por bead).
- **Park canônico:** `scripts/park_labels.py` (`PARK_LABELS`, `GATE_PARK_LABELS`, `story:done`, o teto de `pilot:reclaim-count`), carregado em tempo de execução — rótulo novo no canônico vale sem mexer no vigia; canônico que não carrega = «não sei» = nada é solto (as ordens seguem).
- **Marcas da própria crew:** `story:in-flight`, `pilot:dispatched`, `pilot:dispatching` e `pilot:reclaim-count` abaixo do teto nunca vetam: o reclaim as tira.
- **Não é a lista do hook de parada**, que só exclui `gate:queued|reviewing|merging|passed` e os prefixos: o gate mantém a crew-autora como dona da `gate:needs-human`, e soltá-la a deixaria sem dono e fora do pool.
- **Bead já `open` e sem marcas do Pilot** só perde o dono (`--if-assignee`): o script de reclaim soma 1 em `pilot:reclaim-count` e, no teto de 3, a bead vira `gate:needs-human`.
- **A nota de contexto leva minutos:** a bead é RELIDA depois dela e antes do reclaim; se mudou (espera declarada, next-action, retenção, outro dono ou status) a soltura é «adiada» sem tocar em nada.
- **A soltura só vale pela RELEITURA:** `open`, sem dono e sem as marcas do Pilot (`pilot:dispatched`, `pilot:dispatching`, `story:in-flight`, metadata `pilot.dispatched_at`). O rc do `pilot-manual-reclaim.sh` é lido, e uma bead que saiu da crew mas ficou marcada (o Pilot não a vê) é «encalhada»: segunda rodada do script e, se continua, mail ao Mayor com o comando à mão.
- **O relógio é de ociosidade, não de parede:** soma só o intervalo entre duas observações com a crew ociosa; tela que não se leu ou não se reconheceu (`desconhecida`) não soma.

## Quando bloqueia
Sessão **listada** em `.gc/crew-stop-gate.sessions` e com bead atribuída a ela (mesmo alias; `-gawispXXXX` e os 3 grafismos do Mayor contam
como o mesmo) em:
- `in_progress`; ou
- `open` com prioridade P0/P1 **e** label `exec:auto`.

Não contam: épicos; beads com `next-action:*`, `waiting-on:*`, `aguarda:*`, `blocked*`, `gate:queued|reviewing|merging|passed` (a bola está com
outra pessoa ou com o gate). Stores lidos: cidade, whatsapp_automation, property_scrapers (os mesmos do `crew-idle-wake`).
Pool workers, revisores do gate e dogs ficam **fora** (protocolo próprio de drain), mesmo se listados.

## Escapes (o turno encerra sem bloqueio)
| | Escape | Como o hook vê |
|---|---|---|
| a | pergunta ao Athos | último `tool_use` do turno atual no transcript é `AskUserQuestion` |
| b | tarefa de fundo viva | rodapé do pane do tmux mostra `N shells/tasks/monitors/agents` (N ≥ 1) |
| c | espera declarada | metadata da bead `wait.until` no futuro **e** `wait.reason` não vazio |
| d | anti-laço | `stop_hook_active` já é true: nunca bloqueia duas vezes seguidas |

## Declarar espera (escape c)
```
bd update <id> --set-metadata wait.until=2026-12-03T18:00:00Z --set-metadata wait.reason="gate do ga-xxxx"
```
`wait.until`: ISO-8601 (sem fuso = UTC) ou epoch em segundos. Vencida, sem motivo ou ilegível **não vale** (a mensagem do bloqueio diz qual).
Quando a espera termina, a bead volta a ser pendente sozinha: não há o que limpar.

## Três estados
Leitura que não respondeu (bd ausente/timeout/rc≠0/saída vazia/JSON ruim, tmux indisponível, transcript ausente, stdin que não é JSON, exceção)
**nunca bloqueia**: o turno passa e a linha do log diz `decisao=liberou motivo=nao-sei:<fonte>` com contador acumulado `n=` (arquivo
`.gc/state/crew-stop-gate/nao-sei.count`). Um store que falha não apaga a bead achada em outro; «nenhuma bead» só vale se TODOS os stores responderam.
O wrapper do comando também é fail-open: python que cai (rc≠0, sintaxe, ausente) vira `nao-sei:wrapper rc=N` no log e exit 0 — nunca bloqueio.

## Rollout
1. **24 h só na `oracle-wa`**: a lista é semeada pelo ativador com `oracle-wa`.
2. Depois de 24 h sem falso bloqueio (ver «Log»), o Mayor acrescenta as demais crews e o Mayor (`mayor` cobre `gastown__mayor`/`gastown.mayor`) em
   `.gc/crew-stop-gate.sessions` — **sem reativar nada**: o hook já está registrado em todas as crews; a lista é quem decide, e vale na próxima parada.
3. Lista ausente ou vazia = hook inerte.

## Chaves
- Desligar tudo: `touch .gc/crew-stop-gate.off` (apague para religar). Registra `decisao=liberou motivo=desligado`.
- Tirar uma crew: apague a linha dela de `.gc/crew-stop-gate.sessions`.

## Log e como ler o número
`.gc/logs/crew-stop-gate.log`, uma linha por decisão de sessão listada:
```
[2026-12-03 14:56:38Z] [crew-stop-gate] alias=oracle-wa decisao=bloqueou motivo=bead-pendente bead=wa-gnsvjy
[…] alias=oracle-wa decisao=liberou motivo=pergunta-ao-athos|tarefa-em-segundo-plano|espera-declarada|stop-hook-ativo|sem-bead-pendente|desligado|nao-sei:<fonte>
```
Número do dia: `grep -c decisao=bloqueou` (quantas vezes impediu uma parada calada) e `grep -c 'motivo=nao-sei'` (quantas vezes não soube — se for alto, o
hook está cego, não protegendo). Falso bloqueio = `bloqueou` seguido, na mesma sessão, de `stop-hook-ativo` sem a crew ter feito nada.

## Ativar e prova ao vivo
```
scripts/crew-stop-gate-activate.sh --check     # GUARDED / INERT / NOT-GUARDED por alvo
scripts/crew-stop-gate-activate.sh             # registra o Stop em crew/witness/refinery de cada rig + raiz da cidade (Mayor); semeia a lista
```
- O ativador só escreve nos `settings.json` por rig (gitignored) e no override da raiz da cidade, com backup `.bak.<epoch>`; nunca em `~/.claude/settings.json`.
- **MERGED ≠ LIVE**: a sessão só lê o hook novo ao (re)iniciar. A oracle-wa precisa reiniciar (decisão do Mayor/Athos: reiniciar derruba o turno em curso).
- `INERT` = registrado, mas o script ainda não existe no checkout principal (o ativador é inofensivo antes do merge).
- Prova de 1 bloqueio real: reiniciar a oracle-wa, esperar ela encerrar um turno com bead própria pendente e achar `decisao=bloqueou` no log + a mensagem na sessão.
  Antes do restart, a mesma decisão foi reproduzida em dry-run com dados reais (bd real, tmux simulado ocioso): `alias=oracle-wa decisao=bloqueou bead=wa-gnsvjy`.

## Limites conhecidos
- (a) se o Athos já respondeu a pergunta e o agente encerra o turno só com texto, o último `tool_use` do turno ainda é a pergunta: o turno passa.
- (b) a leitura do rodapé do tmux é a mesma do `crew-idle-wake`; se o Claude Code mudar o texto do rodapé, o escape b deixa de ver tarefa de fundo (o hook bloqueia uma vez; o anti-laço evita o resto).
- O bloqueio vale **uma vez por parada**: se a crew encerrar de novo sem agir, o hook deixa passar (a rede de baixo é o `crew-idle-wake`).
- Só bead com **assignee igual ao alias**: trabalho sem dono não é visto aqui.

Selftests: `scripts/crew-stop-gate.selftest.py` (hook, 12 mutantes) e `scripts/crew-stop-gate-activate.selftest.sh` (ativador + comando gerado sob sh/bash/zsh).
