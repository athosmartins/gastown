## Contents

O problema · O que o vigia faz · O que ele NÃO faz · Como ligar · Ler um alarme · Como provar que funciona · Limites conhecidos

# pending-restart-age-alarm — bead do WA mergeada esperando restart há mais de 2 h (ga-ultd2lp.1.1 e .1.2)

Entrega em 3 fatias (a bead original estourou o teto E11 de tamanho de diff): `.1.1` o alarme (idade, faixas, nudge/notify); **`.1.2` QUEM segura** (daemon lido do log do reconciler e do hold do gate, abaixo); `.1.3` a medida diária "no ar em ≤ 2 h" ainda não entrou.

## O problema
Medido em 12/12: 9 beads do WhatsApp mergeadas esperavam restart de daemon (`delivery:pending-restart`) por até 42 h; passaram pela janela da madrugada sem restart. Nenhum detector media a IDADE do rótulo: `gate-recovery-watchdog`, `false-executing-watchdog`, `approved-state-reconciler` e `merged-bead-janitor` só SUPRIMEM bead que o carrega. Causa medida (dog-3, comentário em ga-ultd2lp): nenhuma automação reinicia daemon fora de `restart_policy.yaml`, então a fila volta a encher em silêncio a cada merge.

## O que o vigia faz
`scripts/pending-restart-age-alarm.py`, a cada 1207 s (um run mede ~50 s). Só detecta; nenhuma bead é alterada (nem comentário: mexeria em `updated_at`, que o `story-delivery` usa como âncora).

1. `bd -C whatsapp_automation list --label delivery:pending-restart --limit 0` (sem `--limit 0` o bd trunca em 50 sem avisar).
2. Idade = agora − quando o rótulo foi posto: o evento `Added label: delivery:pending-restart` da tabela `events`; sem ele, o comentário de hold do gate. Nenhum dos dois legível, ou um horário no futuro (além de 300 s de folga de relógio) → idade **DESCONHECIDA**: a bead alarma assim mesmo, numa frase própria ("idade DESCONHECIDA", sem afirmar que passou de 2 h). Nunca vira "idade zero".
   O aviso de idade desconhecida tem registro PRÓPRIO no estado (`unknown`: bead → quando avisei) e **não gasta a faixa >2 h**: se a idade ficar legível depois e passar de 2 h, o alarme conhecido sai. Repete a cada 24 h enquanto a idade seguir desconhecida (`PRA_UNKNOWN_REPEAT`).
3. Passou de 2 h (estritamente): UM nudge ao `mayor/` + UM `notify`, agregados, **1 vez por bead por faixa** (>2 h, >6 h, >24 h, >72 h). Estado em `.gc/state/pending-restart-age-alarm.json`.
4. QUEM segura (só nas até `PRA_MAX_DETAIL`=12 beads por rodada; 1 `bd comments` cada): o motivo que o reconciler (`story-delivery`) registrou para a bead no `.gc/logs/story-delivery.log` (últimos 4 MB) é a prova, porque ele leu o processo vivo na varredura que escreveu a linha: sai como "segura (provado pelo reconciler): <daemon>". Sem esse motivo, a lista do comentário de hold sai como "nomeados no hold do merge (podem já ter reiniciado)", nunca como "segura": é o que o gate suspeitava no merge, e vários daemons já reiniciaram desde então (medido em 12/12: o hold de wa-v3ljle nomeia call-autoreply, call-autoreply-outreach, inbound-reply-alerter e outros, três já reiniciados; o reconciler prova só frota-dashboard e referral-outreach). Três estados em cada leitura: `bd comments` falhou ou não veio como lista → "não consegui ler os comentários"; veio sem comentário de hold → "sem comentário de hold do gate"; log do reconciler ilegível → o nudge termina com "o story-delivery.log não pôde ser lido" (nunca a falta de motivo vira "sem motivo").

## O que ele NÃO faz
- Não reinicia daemon nenhum, não muda rótulo, não comenta bead. Quem decide o restart é o Mayor: daemon que ENVIA a cliente (referral-outreach, auto-response-v2-listener) pede restart guardado; `frota-dashboard` derruba o WhatsApp dos celulares físicos no boot.
- Não cobre `delivery:partial` nem `delivery:close-retry-exhausted` como alarme.
- Não mede o ar de beads que o gate nunca mergeou.

## Como ligar
O plist NÃO está carregado ao mergear (mergeado ≠ vivo). Fica em `scripts/` de propósito: o deploy só instala `com.gascity.*.plist` de `packs/town-deltas/assets/`.
```bash
PRA_DRY_RUN=1 python3 scripts/pending-restart-age-alarm.py     # na mão: lê tudo, não envia, não grava o estado do alarme (qualquer valor ≠ 0 liga o dry-run; só "0" envia)
cp scripts/com.gascity.pending-restart-age-alarm.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.pending-restart-age-alarm.plist
```
O plist vem com `PRA_DRY_RUN=0`: a primeira rodada manda UM nudge+notify com todas as beads que já passaram de 2 h. Para observar antes, ponha `PRA_DRY_RUN=1` no plist. Kill-switch: `PRA_ENABLED=0`. Registrar no `daemon-presence-watchdog.sh` DEPOIS de carregar (nome em `DPW_CRITICAL` e `com.gascity.pending-restart-age-alarm|$HQ/.gc/logs/pending-restart-age-alarm.out|3600` no mapa de batimento: 3× o `StartInterval`; o `.out` ganha uma linha `start` por rodada): registrado antes de carregado, ele acusa "daemon ausente".

## Ler um alarme
Cada linha do nudge: `- <bead> — <idade> [faixa >N h] — <quem segura>`. As mesmas linhas saem como `ALERT` no `.out`, que é o registro durável (o nudge é efêmero). Para conferir uma bead: `bd -C /Users/athos/gt/whatsapp_automation show <id>` e, no log do reconciler, `grep "Task reconciler: <id> has" .gc/logs/story-delivery.log | tail -1`.

**Detector cego:** `bd list` falhou/ilegível → rc 1, nada é lido como "nenhuma presa", o estado do alarme fica intacto. Registro da lista sem `id` legível (`registros_sem_id` no log) conta como resposta PARCIAL: nessa rodada ninguém é esquecido do estado. Só um dos canais de âncora ilegível (`events` ou `comments`) também dá `WARN` no log. Na 3ª rodada seguida cega o Mayor recebe UM aviso "DETECTOR CEGO"; uma leitura boa zera o contador.

## Como provar que funciona
`python3 scripts/pending-restart-age-alarm.selftest.py` (funções puras em tabela, `run_cycle` num mundo falso cujo `bd`/`gc`/`notify` falham de todo jeito, e o processo real para kill-switch e instância única). Reprova com 20 mutantes (medido na correção do gate 1, 20 de 20 mortos): limite de 2 h inclusivo, idade desconhecida que gasta a faixa 0, que nunca repete ou que repete com data no futuro, âncora no futuro lida como idade zero, folga de relógio zero, registro sem id que apaga o estado, dry-run só com `1`, `WARN` só quando os dois canais falham, cabeçalho e notify que afirmam ">2 h" para idade desconhecida, store ilegível lido como vazio, canal falho marcado como enviado, estado esquecido na leitura cega, alarme repetido na mesma faixa, kill-switch ignorado, dry-run que envia, id sem validação entrando em SQL, forma errada de `unknown` aceita, `unknown` não gravado. A fatia .1.2 acrescenta 21 mutantes de "quem segura" (último hold vence, `KEY=` só na coluna 0, linha mais antiga do log, prefixo de id, hold chamado de "segura", log ilegível lido como vazio, `bd comments` ilegível lido como "sem hold", teto de detalhe, `-C` do store…): 21 de 21 mortos. Os dois equivalentes da 1ª rodada (o `<=` na guarda de `band_of`; `_sql` devolvendo `[]` em vez de `None`) ficaram de fora desta bateria. Rode um mutante com `PRA_UNDER_TEST=<copia do script>`, sob `heavy-guard.sh --max-file-mb 512`.

## Limites conhecidos
- O horário do alarme é o do rótulo, não o do merge: ~7 min depois (o gate demora entre o merge e o hold).
- O motivo do reconciler só existe para beads que ele reverificou (teto de 6 por varredura, ga-kqdrpdz): bead ainda não reverificada sai só com a lista do hold, rotulada como suspeita.
- A bead `wa-emqyxx` tem o rótulo há ~9 dias sem comentário de hold: se também faltar o evento, a idade fica DESCONHECIDA e o alarme repete a cada 24 h, e a linha diz "sem comentário de hold do gate"; achar o dono é trabalho humano.
- Idade conhecida não repete depois de >72 h (a última faixa): a bead segue na lista do `bd`, mas o alarme não a cita de novo.
- `delivery:partial` e `delivery:pending-vm` não geram alarme próprio.
