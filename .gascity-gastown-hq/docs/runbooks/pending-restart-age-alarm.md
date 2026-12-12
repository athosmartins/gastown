## Contents

O problema · O que o vigia faz · A medida diária · O que ele NÃO faz · Como ligar · Ler um alarme · Como provar que funciona · Limites conhecidos

# pending-restart-age-alarm — bead do WA mergeada esperando restart há mais de 2 h (ga-ultd2lp.1)

## O problema
Medido em 12/12: 9 beads do WhatsApp mergeadas esperavam restart de daemon (`delivery:pending-restart`) por até 42 h; passaram pela janela da madrugada sem restart. Nenhum detector media a IDADE do rótulo: `gate-recovery-watchdog`, `false-executing-watchdog`, `approved-state-reconciler` e `merged-bead-janitor` só SUPRIMEM bead que o carrega. Causa medida (dog-3, comentário em ga-ultd2lp): nenhuma automação reinicia daemon fora de `restart_policy.yaml`, então a fila volta a encher em silêncio a cada merge.

## O que o vigia faz
`scripts/pending-restart-age-alarm.py`, a cada 1207 s (um run mede ~50 s). Só detecta; nenhuma bead é alterada (nem comentário: mexeria em `updated_at`, que o `story-delivery` usa como âncora).

1. `bd -C whatsapp_automation list --label delivery:pending-restart --limit 0` (sem `--limit 0` o bd trunca em 50 sem avisar).
2. Idade = agora − quando o rótulo foi posto: o evento `Added label: delivery:pending-restart` da tabela `events`; sem ele, o comentário de hold do gate. Nenhum dos dois legível → idade **DESCONHECIDA**: a bead alarma assim mesmo e o texto diz isso. Nunca vira "idade zero".
3. Passou de 2 h (estritamente): UM nudge ao `mayor/` + UM `notify`, agregados, **1 vez por bead por faixa** (>2 h, >6 h, >24 h, >72 h). Estado em `.gc/state/pending-restart-age-alarm.json`.
4. QUEM segura: o motivo que o reconciler (`story-delivery`) registrou para a bead no `.gc/logs/story-delivery.log` é a prova (ele leu o processo vivo): sai como "segura (provado pelo reconciler): <daemon>". Sem esse motivo, a lista do comentário de hold sai como "nomeados no hold do merge (podem já ter reiniciado)", nunca como "segura": ela é o que o gate suspeitava no merge, e vários daemons já reiniciaram desde então (medido em 12/12: o hold de wa-v3ljle nomeia call-autoreply, call-autoreply-outreach, inbound-reply-alerter e outros, os três já reiniciados pelo dog-3; o reconciler prova só frota-dashboard e referral-outreach).

## A medida diária
`.gc/state/pending-restart-delivery-daily.jsonl`: uma linha por dia local (hoje e ontem são recalculados a cada rodada, porque bead solta depois da meia-noite muda o dia anterior). Por bead mergeada no dia (comentário `Quality gate PASSED. Branch … merged to …`):

| categoria | regra |
|---|---|
| `on_time` | nunca ficou presa, ou o rótulo saiu / a bead fechou em ≤ 2 h do merge |
| `late` | saiu depois de 2 h |
| `not_on_air` | rótulo ainda ligado, `delivery:partial` ou `delivery:pending-vm`, e já passou de 2 h |
| `open_within_2h` | ainda dentro do prazo: fica fora da taxa |
| `close_retry_exhausted` | `delivery:close-retry-exhausted`: código no ar, só o fecho falha; contado à parte |
| `unknown` | estado atual ou evento ilegível: fora da taxa, e dito |

`rate_pct = on_time / (on_time + late + not_on_air)`; `meta_ok` = taxa ≥ 95. Sem denominador, `rate_pct` e `meta_ok` ficam `null`, nunca 0 nem 100. Leitura dos merges ilegível → a linha do dia NÃO é gravada (nunca "0 merges").

## O que ele NÃO faz
- Não reinicia daemon nenhum, não muda rótulo, não comenta bead. Quem decide o restart é o Mayor: daemon que ENVIA a cliente (referral-outreach, auto-response-v2-listener) pede restart guardado; `frota-dashboard` derruba o WhatsApp dos celulares físicos no boot.
- Não cobre `delivery:partial` nem `delivery:close-retry-exhausted` como alarme (só entram na medida).
- Não mede o ar de beads que o gate nunca mergeou.

## Como ligar
O plist NÃO está carregado ao mergear (mergeado ≠ vivo). Fica em `scripts/` de propósito: o deploy só instala `com.gascity.*.plist` de `packs/town-deltas/assets/`.
```bash
PRA_DRY_RUN=1 python3 scripts/pending-restart-age-alarm.py     # na mão: lê tudo, não envia, não grava o estado do alarme
cp scripts/com.gascity.pending-restart-age-alarm.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.pending-restart-age-alarm.plist
```
O plist vem com `PRA_DRY_RUN=0`: a primeira rodada manda UM nudge+notify com todas as beads que já passaram de 2 h. Para observar antes, ponha `PRA_DRY_RUN=1` no plist (a medida diária segue gravando). Kill-switch: `PRA_ENABLED=0`. Registrar no `daemon-presence-watchdog.sh` DEPOIS de carregar (nome em `DPW_CRITICAL` e `com.gascity.pending-restart-age-alarm|$HQ/.gc/logs/pending-restart-age-alarm.out|3600` no mapa de batimento: 3× o `StartInterval`; o `.out` ganha uma linha `start` por rodada): registrado antes de carregado, ele acusa "daemon ausente".

## Ler um alarme
Cada linha do nudge: `- <bead> — <idade> [faixa >Nh] — <quem segura>`. As mesmas linhas saem como `ALERT` no `.out`, que é o registro durável (o nudge é efêmero). Para conferir uma bead: `bd -C /Users/athos/gt/whatsapp_automation show <id>` e, no log do reconciler, `grep "Task reconciler: <id> has" .gc/logs/story-delivery.log | tail -1`.

**Detector cego:** `bd list` falhou/ilegível → rc 1, nada é lido como "nenhuma presa", o estado do alarme fica intacto. Na 3ª rodada seguida cega o Mayor recebe UM aviso "DETECTOR CEGO"; uma leitura boa zera o contador.

## Como provar que funciona
`python3 scripts/pending-restart-age-alarm.selftest.py` (163 casos: funções puras em tabela, `run_cycle` num mundo falso cujo `bd`/`gc`/`notify` falham de todo jeito, e o processo real para kill-switch e instância única). Foi provado com 30 mutantes do script (limite de 2 h inclusivo, idade desconhecida lida como zero, store ilegível lido como vazio, estado esquecido na leitura cega, repetição de alarme, canal falho marcado como enviado, id sem validação entrando em SQL, linha "0 merges", motivo do reconciler lido pela linha mais antiga, lista do hold chamada de "segura"…): todos reprovam, exceto um equivalente (o `<=` na guarda de `band_of`, já tornado estrito pela soma logo abaixo). Rode um mutante com `PRA_UNDER_TEST=<copia do script>`, sob `heavy-guard.sh --max-file-mb 512`.

## Limites conhecidos
- O horário do alarme é o do rótulo, não o do merge: ~7 min depois (o gate demora entre o merge e o hold). A medida diária conta do merge.
- O motivo do reconciler só existe para beads que ele reverificou (teto de 6 por varredura, ga-kqdrpdz): bead que ele ainda não reverificou sai só com a lista do hold, rotulada como suspeita.
- A bead `wa-emqyxx` tem o rótulo há ~9 dias sem comentário de hold: o alarme diz "sem comentário de hold do gate"; achar o dono é trabalho humano.
- `delivery:partial` e `delivery:pending-vm` entram na medida como "não no ar", mas não geram alarme próprio.
