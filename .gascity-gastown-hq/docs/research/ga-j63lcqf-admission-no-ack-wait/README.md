# ga-j63lcqf · a admissão do gate não espera o ACK de um revisor cujo nudge foi recusado

## Contents

• Estado do mundo · Causa · O que mudou · O que NÃO mudou · Aceite (depois do deploy; por outro dog)
• Limites

## Estado do mundo

Medido em 13/12 16:48–16:57 no `.gc/logs/quality-gate-dispatcher.log`: uma rodada de admissão levou ~8,5 min para admitir UMA revisão. Pré-admissão ~65 s, criar run + revisor ~30 s, e ~4 min no laço de ACK do Step 7b (`state=creating`, 4 tentativas, `Re-fila … NÃO entregue`), tudo com o lock do gate. Resultado: 5–6 admissões/h com teto de revisores 8, fila 16 e 1–2 runs em voo; 200 revisões/dia pedem ~8–9/h.

## Causa

ga-86aie91 já pula o laço quando o nudge foi ACEITO para todos os slots (`REVIEWER_NUDGE_SENT=1`; 1798 de 1800 admissões em 14/10–01/11). O caso de 13/12 é o outro: a sessão do revisor ainda está em `creating` (o supervisor só roda o start depois), o 1º nudge é recusado, `REVIEWER_NUDGE_SENT=0` e `gate_ack_loop_needed` manda rodar o laço: `ACK_MAX_RETRIES=4` × `ACK_WAIT_SECS=20` mais um `peek` e um nudge por tentativa, re-enfileirando para a MESMA sessão `creating`, que recusa de novo.

O laço não ganha nada aqui. A tarefa já está na verdict bead (atribuída à sessão, tarefa embutida como comentário, ga-67hae); o prompt do `gate-reviewer` trata essa bead como canal PRIMÁRIO (poll de 15 em 15 s, até 8×, contado a partir do momento em que o revisor sobe) e o nudge como atalho. E o laço nunca abortou nem re-spawnou nada: só reenviava o nudge e avisava (`never ACKed`). Revisor que nunca sobe é do Phase C (sessão primária confirmada fechada → re-fila, ga-peb71d), do timeout do run (âncora `task-sent-at`) e do gate-recovery-watchdog; nenhum lê a flag de ACK.

## O que mudou

`quality-gate-dispatcher.sh`:

- `gate_ack_loop_needed`: um slot ainda sem ACK conta como "feito" também quando `REVIEWER_POINTER_OK[k]` é exatamente `1` (assignment verificado E tarefa relida embutida: é o sinal que o próprio dispatcher já usava para mandar só um ponteiro). Flag `0`, ausente, vazia, lixo (`x`, `2`) ou array não declarado = canal não provado = laço como antes (estado inerte). Um slot não provado entre provados mantém o laço. `GATE_ACK_SKIP=0` e `.gc/gate-ack-skip.off` voltam o laço antigo, como antes.
- **Correção (ga-ga16cn9):** o canal durável só vale para revisor LOCAL. `gate_deliver_review_task` força o ponteiro a 0 para slot remoto (o atalho do nó não devolve corpo de comentário), mas `REVIEWER_POINTER_OK[k]` continua 1 para ele; então `gate_ack_loop_needed` e o aviso da entrega inicial também exigem `! gate_slot_is_remote` (o mesmo teste de `REVIEWER_TEMPLATE`, uma função só). Slot remoto com o 1º nudge recusado mantém o laço, porque o nudge é o único portador da tarefa; template vazio ou não preenchido = local, como antes. Não disparava enquanto os revisores remotos estavam desligados (sem `gate-remote*.on`).
- Step 7b: o log do pulo diz por quê (`Step 7b (ga-j63lcqf): N of M reviewer slot(s) have no accepted task nudge yet …`) quando algum slot pulado teve o nudge recusado; o texto do ga-86aie91 fica para o caso "todos aceitos".
- Entrega inicial: o aviso `Initial queue/submit … failed` deixa de prometer `Step 7b will retry` para um slot com canal provado e diz que o revisor puxa a tarefa da verdict bead.
- `gate_peek_baseline_fill` não tira o `peek` para esse slot (pergunta a mesma função; o soft ACK que o leria não roda).

Testes: `gate-ack-durable-skip.selftest.sh` (travado por repro-lock; 30 asserções sobre o texto REAL da função, da região do Step 7b e do baseline, em bash 5 e no `/bin/bash` 3.2), `gate-ack-durable-skip.mutants.selftest.sh` (7 mutantes + as linhas de log), e os 3 mutantes de `gate-ack-skip.selftest.sh` que miravam a linha antiga foram reapontados para a nova.

## O que NÃO mudou

A entrega durável (assign + comentário embutido + releitura), o nudge do 1º envio (continua tentado), a resolução do ga-rpegl5m para spawn que aborta, o Phase C, o timeout do run, o watchdog, o `DISPATCHING_TTL`. A re-entrega do Phase C (`gate_phase_c_redeliver_task`) só vale para revisor remoto e não foi tocada.

## Aceite (depois do deploy; por outro dog)

Critério do bead: com fila ≥ 6, uma rodada admite ≥ 3 runs em < 3 min (log `Multi-admit`); numa hora viva ≥ 8 admissões, com aborts de spawn ≤ 19/dia.

```
grep -c 'Step 7b (ga-j63lcqf)' .gc/logs/quality-gate-dispatcher.log      # rodadas que pularam por este caminho
grep -c 'Multi-admit' .gc/logs/quality-gate-dispatcher.log
grep -c 'Gate-run bead' .gc/logs/quality-gate-dispatcher.log            # por hora
grep -c 'gate:spawn-abort' .gc/logs/quality-gate-dispatcher.log         # por dia
```

## Limites

Não há medida pós-mudança aqui: o dispatcher que roda é o do launchd, e o deploy é do fluxo normal do gate. A projeção (a rodada perde os ~4 min do laço: ~8,5 → ~4,5 min) é aritmética sobre os trechos medidos em 13/12, não medição. Se um revisor demora mais que a janela do próprio poll (~2 min) entre a atribuição e subir, ele ainda acha a bead: o poll conta a partir de quando ELE sobe. O que o laço antigo dava a mais era uma segunda cópia do nudge quando a sessão saía de `creating` — atalho, não canal.
