# ga-kzulj9w.6 · a admissão do gate: o que sai da rota crítica

## Contents

Estado do mundo · O que foi medido · O que mudou · Projeção (NÃO medida) · Aceite: como medir depois do deploy · O que ficou de fora e por quê

## Estado do mundo

Entregue no código, ainda NÃO no ar: o dispatcher precisa de reload (mergeado ≠ vivo) e o efeito só se mede com fila ≥ 10 por 1 h depois disso. Antes (10/12 12:00-16:41, 47 rodadas que admitiram): rodada mediana **233 s**, média 273 s, **12,7 admissões/h implícitas**, ~10/h reais (o resto é rodada sem admissão: DEFER do Dolt quente, marker devolvido à fila). Duas fatias dessa rodada eram trabalho cujo resultado a rodada jogava fora; as duas saíram da rota crítica.

## O que foi medido

`python3 -I docs/research/ga-86aie91-ack-wait/segments.py .gc/logs/quality-gate-dispatcher.log --since "2026-12-10 12:00:00"`:

| trecho | mediana | média | p90 |
|---|---|---|---|
| pré-admissão (início → `Found N queued`) | 5 s | 35 s | 86 s |
| headroom / pool-ceiling | 31 s | 33 s | 38 s |
| escolher, reivindicar, fetch, rebase, gate-run bead | 74 s | 71 s | 105 s |
| spawn do revisor e entrega da tarefa | 110 s | 130 s | 209 s |
| laço de ACK (7b) | 0 s | 3 s | 1 s |
| rodada inteira | 233 s | 273 s | 408 s |

Dentro do headroom e do spawn (cada chamada `gc` custa 12-35 s com o mini a load 110+; medido chamada a chamada, 10/12 16:4x):

* **`gc session peek` do baseline do ACK: 34-35 s** (3 sessões vivas, 35,1 / 34,4 / 35,4 s) por admissão, em série, com o lock do gate. O baseline só é lido pelo Step 7b, e o 7b não roda quando a fila de nudges aceitou a tarefa (ga-86aie91: 1798 de 1800 admissões). A mediana `embedded → submitted` do log (35,5 s) é esse peek.
* **Sonda de cota: 15 s por rodada, sempre.** `timeout 15 claude-quota-check.sh --quiet` devolve 124 (medido: rc=124 em 15 s; o scan dos transcritos leva ~140 s a load alto). Os logs de 09 e 10/12 têm **482 de 482** leituras do headroom com `cota=ilegivel(fail-open)`: a rodada esperava 15 s por um "unknown" que teria sem esperar. Mediana do headroom 31 s ≈ `gc session list` 13 s + amostra de CPU do Dolt 2,5 s + essa sonda 15 s.
* Não mexido (medido, fica para depois): `gc session new` ~49 s, `wake` + `pin` ~10 s, fetch do rig ~16 s, auto-rebase ~24 s, `gc session list` do teto global ~13 s.

## O que mudou

`packs/town-deltas/assets/quality-gate-dispatcher.sh`:

* **Baseline do ACK só quando alguém vai lê-lo.** `gate_peek_baseline_eager` (pergunta ao próprio `gate_ack_loop_needed` sobre um slot aceito: só a chave de desligamento do pulo, `GATE_ACK_SKIP=0` ou `.gc/gate-ack-skip.off`, muda a resposta) decide se o peek vem antes da entrega, como sempre; senão `gate_peek_baseline_fill`, uma vez depois do laço de spawn, o tira só se `gate_ack_loop_needed` disser que o laço vai rodar, e só para slot sem baseline. O fill não deixa slot sem baseline quando vê o laço necessário (baseline vazio daria ACK imediato com qualquer saída). Uma janela fica aberta (ga-naxxqkv): o laço do 7b pergunta de novo se roda, e o arquivo `.gc/gate-ack-skip.off` pode surgir entre o fill e essa pergunta; aí o laço roda com baseline vazio e dá ACK mole em qualquer saída. Custa uma linha de log «ACK (session-alive)» que pode não ser verdade, não um re-enfileiramento: o fill só pulou porque todo slot sem ACK já tem o nudge aceito, e a re-fila de um slot assim é dispensada (rc 10) de qualquer jeito.
* **Sonda de cota com espera.** `gate_quota_state`: exit 124 grava `.gc/runtime/gate-quota-timeout-at`; enquanto o carimbo tiver menos de `GATE_QUOTA_BACKOFF_SECS` (900), a resposta é `unknown` sem chamar o verificador. Três estados intactos: `ok`/`limited` só vêm do exit 0/2 do verificador (nunca do carimbo, que só produz `unknown`); carimbo ilegível, vazio, lixo, no futuro ou relógio ilegível = sem carimbo = pergunta, como antes; ok/limited apagam o carimbo; falha rápida (exit 1) não grava. `GATE_QUOTA_TIMEOUT_SECS` (15) e `GATE_QUOTA_BACKOFF_SECS` com valor torto caem no padrão, nunca em "sem prazo" nem "espera para sempre". Custo declarado: com a espera ligada, um `limited` que o verificador responderia dentro de 15 s demora até 15 min para ser visto — antes ele nunca era visto enquanto o prazo estourava. O carimbo é da admissão (ga-naxxqkv): o headroom e o freio do E5 (`gate_quota_limited`) são fail-open em `unknown` e o usam; a Phase C, cujo `unknown` decide um veredito (estouro tratado como genuíno = caminho de FAIL, onde a cota esgotada pede re-fila), pergunta com `gate_quota_limited fresh`, que consulta o verificador qualquer que seja o carimbo e ainda o grava ou limpa; custo declarado: até 15 s por run vencido enquanto o verificador não responder (o que a Phase C pagava antes do ga-kzulj9w.6). Carimbo só de dígitos é número decimal mesmo com zero à esquerda (`10#`: `0900` matava a função); `GATE_QUOTA_TIMEOUT_SECS` com zero em qualquer grafia (`00`) ou com unidade (`1m`) cai no padrão. Número tem teto de tamanho (ga-65sruds): com 19 dígitos ou mais o inteiro de 64 bits do `[` estoura (reclama no stderr) e o `$(( ))` dá a volta calado; por isso o carimbo e `GATE_QUOTA_BACKOFF_SECS` (nos dois os zeros à esquerda são grafia e não contam; ga-fuxjvbl deu ao knob a isenção que só o carimbo tinha: `0000000000000000900` vale 900 e 19 zeros valem 0, sem espera) e o relógio não valem nessa forma: carimbo e relógio = pergunta (um relógio assim nunca grava carimbo), o knob = o padrão (900). Fora do teto, de propósito: um knob de 10 a 18 dígitos vale como foi escrito, e `GATE_QUOTA_TIMEOUT_SECS` gigante não faz ruído (o timeout(1) do GNU o aceita; o do mini não foi medido).

Prova: `gate-kzulj9w6-admit-path-repro.selftest.sh` (travada em commit próprio, vermelha no HEAD anterior: 1 peek numa entrega aceita; 2ª leitura de cota levou 15 s) e `gate-kzulj9w6-admit-path.selftest.sh` (texto real extraído, bash 3.2 e 5; 38 mutantes, um por guarda). Os defeitos que o gate achou ao aprová-la (ga-naxxqkv: carimbo com zero à esquerda, `GATE_QUOTA_TIMEOUT_SECS=00`, a Phase C cega pelo carimbo da admissão) têm a reprodução travada em `gate-naxxqkv-quota-stamp-repro.selftest.sh`. O achado que o gate deixou ao aprovar a ga-naxxqkv (carimbo de 19+ dígitos faz o `[` reclamar no stderr; ga-65sruds) e os irmãos que a sonda achou (o knob de espera e o relógio) têm a reprodução travada em `gate-65sruds-quota-number-size-repro.selftest.sh`.

## Projeção (NÃO medida)

Peek (−35 s na mediana) + sonda de cota (−15 s em ~2 de cada 3 rodadas: as rodadas distam ~5 min e a espera é de 15) = ~−45 s de 233 s (~20%): rodada mediana ~190 s, 284 → ~240 s por admissão implícita, **~15/h** (hoje 12,7). É projeção sobre a mediana; load 110+ muda cada chamada. O critério do bead (≥ 12 revisores abertos/h por 1 h com fila ≥ 10, sem mais FAIL por needs-rebase) só se fecha medindo depois do deploy.

## Aceite: como medir depois do deploy

Por OUTRO dog que não o que implementou, depois do merge, do reload do `com.gascity.quality-gate-dispatcher` e com `Delivery sweep … result=PASS`, numa hora cheia com fila ≥ 10:

```bash
cd "$GC_CITY_PATH"
python3 -I docs/research/ga-86aie91-ack-wait/segments.py .gc/logs/quality-gate-dispatcher.log --since "YYYY-MM-DD HH:00:00" --hourly
# o peek saiu da rota: o log não o mostra; o sinal é o trecho "spawn do revisor e entrega" (110 s → ~75 s)
# a sonda de cota é perguntada 1 vez por 15 min: a época no carimbo só muda a cada pergunta (e `date +%s` menos ela, < 900 entre perguntas)
cat .gc/runtime/gate-quota-timeout-at; date +%s
# nenhum run perdido
bash scripts/gate-queue-composition.sh
```

Critério: ≥ 12 admissões/h em 1 h com fila ≥ 10; o trecho "headroom" mediano de 31 s para ≤ 20 s; o trecho "spawn e entrega" de 110 s para ≤ 80 s; nenhum aumento de FAIL por needs-rebase.

## O que ficou de fora e por quê

* **Auto-rebase e pin/submit assíncronos (opção b do bead).** O auto-rebase decide o SHA que o revisor lê: movê-lo para depois do spawn muda o que se revisa. O pin (~5-10 s) só se esconderia atrás de ~5 s de trabalho (a atribuição e o comentário da bead), pouco para o risco de um processo em segundo plano dentro da rota crítica; a entrega da tarefa, que sobrou com ~1 s sem o peek, não tem o que cobrir. Um pipeline entre rodadas (a cauda de uma rodada atrás do início da seguinte) exige estado novo entre processos e fica como desenho, só se a medição depois do deploy ainda faltar admissões.
* **Admitir em paralelo (opção a).** Já medido sem ganho em 09/12 (ga-kzulj9w.4: o mutex do rebase por repo e o timeout de i/o do Dolt dividem o mesmo gargalo; o job `-2` está desligado).
* **O verificador de cota em si é lento** (`find` + `grep -l` sobre ~1900 pastas de projeto, ~140 s): consertá-lo (limitar o scan às últimas horas e aos arquivos recentes) é bead à parte. Enquanto ele não responde, a espera acima evita pagar o prazo a cada rodada.
* **`gc session list` do teto global (~13 s por rodada)**: em rodada cheia a leitura do zelador (~13 s) já a traz; reaproveitar uma na outra é uma economia de ~13 s em 1 de cada 4 rodadas, com a leitura do teto global (um freio de swap) mais velha. Não feito sem medir.
