# Bloqueio que já acabou e mãe fatiada que já terminou (ga-btu250l, fatia 1)

## Contents

• O que ele faz com cada bead · Operação · Limites e o que NÃO está provado

Passo do `approved-state-reconciler` (a cada 600 s, sem restart): tira de uma bead o rótulo de bloqueio cuja bloqueadora
já foi entregue, e fecha a mãe fatiada (`story:epic-split`) cujas fatias já foram entregues. Antes dele nada fazia
isso (Travadas = 264 em 12/12). Código: `scripts/esteira_relacoes.py`.

## O que ele faz com cada bead

| Situação | Resultado |
|---|---|
| `blocked-on:X` ou `pool:refused:stacked-on-unmerged-X` em bead open/blocked/deferred, X **fechada** | rótulo sai (um `bd label remove` por rótulo), releitura confirma, 1 comentário |
| idem, X com `gate:passed` + `delivery:partial` ou `delivery:close-retry-exhausted` (mergeada e ainda aberta) | idem |
| X aberta, em andamento ou adiada; ou só com `delivery:close-retry-exhausted` sem `gate:passed` (não prova merge: wa-mhtcn4) | **fica** |
| X não existe em nenhum store (texto livre como `blocked-on:ata-dedicada`) ou é a própria bead | fica; conta `unknown` |
| um store não responde (bd falha, JSON torto, envelope de erro que não é «no issues found») | fica; conta `unreadable` e lista a bead |
| bead `in_progress` (tem dono vivo) | nem é lida |
| mãe `story:epic-split` **aberta**, sem dono, sem espera (`aguarda:*`, `next-action:*`, `needs-human*`, `exec:manual`, em voo ou no gate), com ≥ 1 fatia e **todas** fechadas com prova (`gate:passed` ou `story:done`, ou outra mãe fatiada já fechada) | `bd close` com as fatias no motivo; releitura confirma `closed` |
| mãe sem fatia, com fatia aberta/em andamento/bloqueada/adiada, ou fechada sem prova (wontfix, duplicada) | fica; conta `no_slices` / `pending` / `unproven` |
| lista de fatias ilegível | fica; conta `shells unreadable` (nunca «sem fatias») |

## Operação

- Ver o que faria, sem escrever: `python3 scripts/esteira_relacoes.py --audit` (lojas de `ARC_RIG_ROOTS`; sai 0 só se
  não há nada a fazer e nada ilegível).
- Desligar: `ARC_ESTEIRA_RELACOES_ENABLED=0` (`APPROVED_RECONCILER_DRY_RUN=1` também cobre o passo).
- Teto por ciclo: `ARC_ESTEIRA_RELACOES_MAX_FIXES` (padrão 25 beads, as duas regras somam; o resto vira `deferred`).
  A linha `relacoes: …` sai no log de todo ciclo.

## Limites e o que NÃO está provado

- Provado no nó contra um `bd` de mentira que imita o real (id inexistente sai com envelope de erro, `label remove` só
  vale com 1 rótulo) e, só em leitura, contra o `bd` real (`list --label/--parent/--status …,closed`, `show`). **Nenhum
  ciclo vivo foi rodado**; `--limit 0` é o do `feature_slice_type.py`, que já roda no mini.
- Fechar mãe é irreversível pelo passo (reabrir é manual): por isso exige as três condições e para na dúvida.
- Só a fatia 1 da ga-btu250l: regras 3 e 6. A 1 já está no patch ga-y5z6hzh (falta a janela do motor), a 2 é doutrina;
  4, 5, 7, 8 e 9 são fatias à parte.
