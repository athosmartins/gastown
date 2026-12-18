# Crew parada >4 h sem conversa do Athos compacta ao acordar (ga-nx5cqvk.3)

## Contents
- Decisão · O que faz · Presença (como se lê) · Quando compacta · Onde atua e onde NÃO atua · Estados e log · Liga/desliga · Como ver funcionando · Limites conhecidos

## Decisão
Decisão 5 do épico de economia de tokens (ga-nx5cqvk, Athos 18/12): 83% do custo é `cache_creation` (o contexto recarregado do zero). A crew que acorda depois de horas parada paga o contexto inteiro no 1º turno e em todos os seguintes.
Só a crew **parada há mais de 4 h e sem conversa do Athos** é compactada ao acordar; crew **em conversa** (fala humana nas últimas 4 h) não é tocada. Revoga em parte o «não mexer nas crews» de 17/12 (ga-evyp9le).

## O que faz
`packs/town-deltas/assets/scripts/crew-wake-compact.py`, chamado pelo `crew-idle-wake.py` logo antes da **1ª ordem de retomada** do episódio (a crew parada com bead pendente: o «acordar»).
Se as condições fecham, digita `/compact` (`gc session nudge --delivery immediate`, o mesmo caminho do compactador noturno) e **segura a ordem** até a prova: um `compact_boundary` no transcript depois do envio.
A passada não bloqueia: o estado fica em `st["wc"]` (`.gc/state/crew-idle-wake/<sessão>.json`) e a prova é lida nas passadas seguintes (a cada 2 min). Depois da compactação a ordem sai na cadência de sempre (a tela mudou: mais 10 min ociosa).

## Presença (como se lê)
Presença = **a última mensagem humana no transcript** (`~/.claude/projects/*/<sessionId>.jsonl`). Conta como humana:
- registro `user`, não meta/sidechain/resumo de compactação, com `origin.kind` ausente ou `human`, cujo texto **não** começa por um prefixo de máquina (`MAQUINA` no script: `[vigia`, `[gascity]`, `[ga-… boot]`, `Gate FAIL/PASS`, `GATE-FEEDBACK`, `Mayor:`, `[nudge`, `<system-reminder>`, `<task-notification>`, `/compact`…);
- a resposta a AskUserQuestion (`tool_result` «questions have been answered»);
- o que o humano digita **com a crew no meio de um turno**: o claude NÃO grava isso como `user`, e sim como `attachment` com `attachment.type == queued_command` (`origin.kind` `human` ou ausente, `humanTurn: true`; `prompt` em texto ou em lista de blocos — imagem sozinha conta), com o mesmo filtro de prefixo de máquina. `queued_command` de `task-notification` e de `peer` (outro agente) é máquina e não conta. Só esses dois `origin.kind` são máquina declarada; um `origin.kind` que não é `human`, ausente, `task-notification` nem `peer` (um kind novo, ex.: fala por Remote Control) vale **não sei** — nos dois caminhos, `user` e `queued_command` — porque pode ser o Athos e a crew não pode ser compactada no meio da conversa (ga-hn472h5; medido nos transcripts do Mayor em 18/12: só `human`, `task-notification` e `peer`). Registro `user` só com imagem (sem texto) conta como fala, igual ao `queued_command`; imagem dentro de `tool_result` é saída de ferramenta e não conta. Medido nos transcripts do Mayor (254 task-notification, 63 humanos, 5 peer, 2 humanos com `<system-reminder>`); sem esta regra uma conversa com a crew ocupada era lida como «ociosa» (achado do gate, 18/12).

**Erro para o lado seguro.** Nenhum campo do jsonl separa o Athos de um nudge digitado no pane por outro agente (medido em crew-context-note.py). Texto digitado que não se reconhece como máquina **conta como conversa** e a crew não é compactada.
Prefixo novo de máquina que passe a poluir a presença: acrescentar em `MAQUINA` (e um caso no selftest). O custo do erro é só «não compactou».
Um `queued_command` de forma que o leitor não reconhece (prompt que não é texto nem lista de blocos, `origin` que não é objeto) não vira «ociosa»: vale **não sei** enquanto for mais novo que a última fala comprovada.

Três estados, nunca colapsados: **conversa** (última fala humana < 4 h, ou no futuro) · **ociosa** (≥ 4 h, ou NENHUMA fala humana numa janela lida que alcança ≥ 4 h para trás) · **não sei** (sem timestamp legível, janela curta demais, transcript ilegível). Só «ociosa» abre a porta.

## Quando compacta
TODAS: presença ociosa · contexto ≥ `WAKECMP_MIN_TOKENS` (250000, o piso do compactador noturno) · as provas de parada do `nightly-session-compact.py` (registro do processo idle, último turno terminado, sem tarefa em segundo plano, pane num prompt **vazio** e sem diálogo; reusadas por import) · não é o Mayor (contexto dele = story .6) · interruptor ligado · tentativas do episódio < 2.
Compactação sem prova em 15 min, falha (`Error during compaction`) ou dúvida **não segura a ordem**: a crew segue o caminho de sempre. Falha de import do módulo = o vigia segue sem compactar.

## Onde atua e onde NÃO atua
Atua na crew nomeada que o `crew-idle-wake` vigia e que está parada com trabalho pendente. **Não** atua quando o acordar é feito por outro caminho que já entrega trabalho junto (um `gc session wake` seguido de nudge do Pilot/gate): a mensagem chega antes de qualquer decisão. Para esses caminhos o script também roda sozinho: `crew-wake-compact.py <sessão> [--dry-run] [--json]` (exit 0 = enviado/nada a fazer, 3 = não sei). Ligá-lo nos dispatchers é uma próxima fatia, não esta.

## Estados e log
`.gc/logs/crew-wake-compact.log` (texto: `<sessão>: <veredito>: <motivo>`; vereditos `compactar|conversa|pequena|ocupada|nao-sei|fora`) e `.gc/logs/crew-wake-compact.jsonl` (um registro por desfecho: `compactada` com `tokens_before/tokens_after/duration_ms`, `sem-prova`, `falhou`).

## Liga/desliga
- Desligar: `touch .gc/state/crew-wake-compact.disabled` ou `WAKECMP_ENABLED=0` (arquivo ilegível = desligado).
- Ensaio: `crew-wake-compact.py <sessão> --dry-run` decide e não digita; o vigia em `--dry-run` loga «DRY-RUN compactaria agora».
- Knobs: `WAKECMP_HUMAN_IDLE_S` (14400) · `WAKECMP_MIN_TOKENS` · `WAKECMP_TAIL_BYTES` (janela lida, 32 MiB) · `WAKECMP_CONFIRM_S` (900) · `WAKECMP_MAX_TENT` (2) · `NSC_*` (gc, tmux, HOME, idle).

## Como ver funcionando
`grep -E 'COMPACTADA|/compact enviado|conversa:' .gc/logs/crew-wake-compact.log | tail` · `tail -3 .gc/logs/crew-wake-compact.jsonl`. Testes: `python3 packs/town-deltas/assets/scripts/crew-wake-compact.selftest.py` (65 casos) e `prod-tests/gascity/story-ga-nx5cqvk.3.sh`.

## Limites conhecidos
- O primeiro caso real depende de uma crew parada >4 h com contexto ≥ 250k e bead pendente; até lá o log só mostra decisões «conversa/pequena/não sei».
- Mensagem do Mayor sem o prefixo `Mayor:` conta como conversa (erro seguro): a crew não compacta naquele dia. Medir a taxa de «conversa» no log antes de afrouxar qualquer filtro.
- Só o `attachment/queued_command` (a mensagem JÁ entregue à crew) é lido; o registro `queue-operation` (enfileirou/removeu) não carrega origem e não é lido. Mensagem humana enfileirada que a sessão nunca chegou a receber (sessão morta no meio do turno) não vira presença.
- `gc session nudge` do /compact que falha (rc ≠ 0) libera a ordem de retomada na hora e conta a tentativa; resposta ilegível (rc 0) continua esperando a prova, porque pode ter sido digitada.
- Depois da compactação a ordem de retomada espera mais ~10 min (a tela mudou); não custa token.
