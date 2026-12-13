# `pilot:no-auto-dispatch` expira em 24 h sem dono (ga-n4iqmbp)

## Contents

• O que ele faz com cada bead · Operação · Limites

Passo do `approved-state-reconciler` (a cada 600 s) que reolha as beads **abertas** com `pilot:no-auto-dispatch` há mais
de 24 h (último `label_added` na tabela `events`). Antes dele nada tirava o label: 264 beads em Travadas em 12/12.
Código: `scripts/no_auto_dispatch_expiry.py`.

## O que ele faz com cada bead

| Situação | Resultado |
|---|---|
| label com menos de 24 h; tem assignee (dono morto é do `inflight-reclaim-guard`) | fica |
| `pilot:park-reason:{decisao-produto,janela-motor,hardware,externo}` (`bd label add <id> pilot:park-reason:<valor>`; valor fora da lista não protege) | fica, **nunca expira** |
| label de outro dono / «o pool não constrói» (`next-action:*`, `aguarda:*`, `blocked*`, `exec:manual`, `gate:queued`… e o vocabulário de `park_labels.py`) | fica |
| código (bug/feature/task/chore; não é epic; sem `gate:passed`, filho aberto, `scope:needs-review` nem `story:done`) | **volta ao pool**: `exec:auto` + `story:approved`, label fora, comentário «expirou (24 h sem dono)» por último; se o comentário não sai a bead já voltou e conta `comment_failed` |
| qualquer outra | **uma** pergunta por estacionamento: o comentário primeiro, depois `next-action:mayor` e o carimbo `pilot.noauto_expiry_escalated_for=<epoch do label>`. Comentário que falha: nada mais é escrito e a próxima passada pergunta. Rótulo que falha depois do comentário: a próxima passada repete o texto (uma cópia a mais por ciclo que falha, nunca silêncio) |
| leitura ilegível, sem evento `label_added` ou hora no futuro | **nada muda**; conta `nao_verificado` |

## Operação

- Ver o que faria, sem escrever: `python3 scripts/no_auto_dispatch_expiry.py --audit --root <loja-hq> --root <loja-wa>`. Sai 3 se alguma loja ou bead não pôde ser lida: auditoria cega não é limpa.
- Desligar: `ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED=0` (`APPROVED_RECONCILER_DRY_RUN=1` também cobre o passo).
- Teto por ciclo: `ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES` (padrão 10; o resto vira `deferred`). A linha
  `no-auto-dispatch expiry: …` sai no log de todo ciclo; `nao_verificado` que não some = bead sem evento `label_added`.

## Limites

- Bead com assignee não é tocada (67 de 110 em 12/12).
- Devolver ao pool pode ressuscitar uma bead estacionada de propósito sem o vocabulário: ela volta estacionada e o relógio
  recomeça (no máximo uma volta por 24 h por bead).
- O fuso do SQL é `SYSTEM` (UTC-3) e `created_at` é UTC: o desvio sai dentro da própria consulta, arredondado ao
  múltiplo de 900 s (o desvio medido tem fração de segundo que muda a cada chamada: 10800,89 / 10800,42; ROUND ao segundo
  oscilaria entre 10800 e 10801). O carimbo `pilot.noauto_expiry_escalated_for` não depende mais dessa fração; carimbo
  gravado antes (ga-l59yjxw) é 1 s menor e continua valendo como «já perguntada».
- A releitura sem `status` legível (ausente, nulo, vazio ou não-texto) conta `nao_verificado`, não `race_skipped`.
- O teto por ciclo conta tentativas, também as que falham: 10 beads (ou mais) cuja escrita falha sempre, no começo da
  lista, adiam as outras a cada ciclo (aparece como `write_failed` e `deferred` na linha do log).
- Raiz de rig que não é pasta neste nó é pulada sem entrar em `stores_unreadable` (igual ao passo de tipo de fatia).
