# `pilot:no-auto-dispatch` expira em 24 h sem dono (ga-n4iqmbp)

## Contents

• O que ele faz com cada bead · Como proteger uma bead de verdade · Operação · Limites conhecidos

**O que é.** Um passo do `approved-state-reconciler` (a cada 600 s) que dá uma segunda olhada nas beads **abertas**
com `pilot:no-auto-dispatch` há mais de 24 h (hora do último `label_added` na tabela `events`). Antes dele, nada tirava
o label: 92 em dez/2026, 264 beads em Travadas em 12/12. Código: `scripts/no_auto_dispatch_expiry.py`.

## O que ele faz com cada bead

| Situação | Resultado |
|---|---|
| label com menos de 24 h | fica (`young`) |
| tem assignee | fica (`com_dono`) — dono nunca é limpo nem trocado aqui |
| tem `pilot:park-reason:{decisao-produto,janela-motor,hardware,externo}` | fica, **nunca expira** (`park_reason`) |
| tem label de outro dono / «o pool não constrói» (`next-action:*`, `aguarda:*`, `waiting-on*`, `blocked*`, `needs:*`, `exec:manual`, `on-device`, `ctx:thin`, `gate:queued`, `gt:*`…, vocabulário de `park_labels.py`) | fica (`outro_dono`) |
| trabalho de código (bug/feature/task/chore, não é epic, sem `gate:passed`, sem filho aberto, sem `scope:needs-review`, sem `story:done`) | **volta ao pool**: `exec:auto` + `story:approved` entram, o label sai, comentário «expirou (24 h sem dono)» |
| qualquer outra (epic, ops/decision, `gate:passed`, `story:done`, filhos abertos…) | `next-action:mayor` + **uma** pergunta (dedup por `pilot.noauto_expiry_escalated_for=<epoch do label>`) |
| leitura ilegível / sem evento `label_added` / hora no futuro | **nada muda**, conta `nao_verificado` |

## Como proteger uma bead de verdade

Ponha **uma** razão do vocabulário fechado: `bd label add <id> pilot:park-reason:<decisao-produto|janela-motor|hardware|externo>`.
Valor fora da lista **não** protege.

## Operação

- Ver o que ele faria agora, sem escrever nada:
  `python3 scripts/no_auto_dispatch_expiry.py --audit --root <loja-hq> --root <loja-wa>` (a linha final traz os contadores).
- Desligar: `ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED=0` (o `APPROVED_RECONCILER_DRY_RUN=1` também cobre o passo).
- Teto por ciclo: `ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES` (padrão 10; o resto espera o próximo ciclo, `deferred`).
- A linha `no-auto-dispatch expiry: …` sai no log de todo ciclo; os contadores ficam em `state["noauto_expiry_last"]`.
  `nao_verificado` que não some entre ciclos = bead sem evento `label_added` (ex.: criada já com o label) — olhar à mão.

## Limites conhecidos

- **Bead com assignee não é tocada**, mesmo que o dono esteja dormindo: em 12/12 eram 67 de 110 (Mayor e crew). Dono morto
  é trabalho do `inflight-reclaim-guard`.
- Devolver ao pool pode ressuscitar uma bead que um worker estacionou de propósito sem usar o vocabulário: ela volta
  estacionada em ≤ 24 h (o relógio recomeça no novo `label_added`). Ping-pong limitado a uma volta por 24 h por bead.
- O fuso do servidor SQL é `SYSTEM` (UTC-3) e `created_at` é UTC: o passo tira o desvio dentro da própria consulta
  (`UNIX_TIMESTAMP(UTC_TIMESTAMP()) - UNIX_TIMESTAMP(NOW())`); um `UNIX_TIMESTAMP(created_at)` cru erra 3 h.
