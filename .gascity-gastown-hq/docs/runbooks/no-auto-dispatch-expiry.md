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
| código (bug/feature/task/chore; não é epic; sem `gate:passed`, filho aberto, `scope:needs-review` nem `story:done`) | **volta ao pool**: `exec:auto` + `story:approved`, label fora, comentário «expirou (24 h sem dono)» |
| qualquer outra | `next-action:mayor` + **uma** pergunta por estacionamento (`pilot.noauto_expiry_escalated_for=<epoch do label>`) |
| leitura ilegível, sem evento `label_added` ou hora no futuro | **nada muda**; conta `nao_verificado` |

## Operação

- Ver o que faria, sem escrever: `python3 scripts/no_auto_dispatch_expiry.py --audit --root <loja-hq> --root <loja-wa>`.
- Desligar: `ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED=0` (`APPROVED_RECONCILER_DRY_RUN=1` também cobre o passo).
- Teto por ciclo: `ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES` (padrão 10; o resto vira `deferred`). A linha
  `no-auto-dispatch expiry: …` sai no log de todo ciclo; `nao_verificado` que não some = bead sem evento `label_added`.

## Limites

- Bead com assignee não é tocada (67 de 110 em 12/12).
- Devolver ao pool pode ressuscitar uma bead estacionada de propósito sem o vocabulário: ela volta estacionada e o relógio
  recomeça (no máximo uma volta por 24 h por bead).
- O fuso do SQL é `SYSTEM` (UTC-3) e `created_at` é UTC: o desvio sai dentro da própria consulta.
