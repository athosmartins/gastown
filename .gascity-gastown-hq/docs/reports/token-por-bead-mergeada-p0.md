# Tokens por bead MERGEADA e ritmo semanal das 4 contas (ga-nx5cqvk.1)

## Contents

• 1. O que mede · 2. Definições · 3. Como rodar · 4. Primeira leitura (18/12, `--since-days 3`)
• 5. Limites

## 1. O que mede

Decisão 2 e base da 7 do épico ga-nx5cqvk (Athos, 18/12): a métrica de economia de tokens é **tokens por bead que ENTROU**, somando todas as rodadas do gate, e as 4 contas têm que chegar vivas na renovação semanal a 160 beads/dia. `packs/town-deltas/assets/merged-token-meter.py` responde as duas coisas numa saída só. Ele reusa o ledger e a atribuição sessão→bead do `bead-token-meter.py` (ga-5c3msy, ver `token-por-bead-e8.md`); não colhe transcrito e não precifica (a métrica é em tokens).

## 2. Definições

| termo | regra |
|---|---|
| mergeada | 1º PASS **real** do gate (`dry_run` 0). Ensaio não conta, FAIL não é merge, remerge não conta de novo. O dia é o do PASS (UTC). |
| billable | entrada nova + saída + escrita de cache (a mesma conta do `scripts/claude-quota-check.sh`). A leitura de cache sai em `cache_read`, à parte: é ~25x o billable e não é o que pesa no teto. |
| custo da bead | todas as sessões atribuídas a ela (construtor, rework, **todas** as revisões e a pré-revisão), mesmo as de antes da janela. `gate_runs` = todos os vereditos reais (PASS+FAIL). |
| construtor NÃO medido | bead sem nenhuma sessão de construtor no ledger: fica fora das médias, `billable` null, contada em `coverage.unmeasured`. |
| por papel | o que cada papel de SESSÃO (`wa-worker`, `gate-reviewer`, `dog`, `crew`, `pregate-review`…) gastou ÷ beads medidas; as linhas somam o `billable_per_bead`. |
| conta chega? | ritmo = % semanal usado ÷ fração decorrida da janela (`resets_at` − 7 d). `chega` só se a projeção < 100%; `nao-chega` traz as horas até bater 100%; `no-teto` já está em 100%. Percentual null ou ilegível (texto, negativo, NaN, ±Infinity, número que nem cabe num float), `weekly_all` que não é objeto, fim da janela null ou ilegível, leitura `stale`/`ok=false`, janela vencida ou com < 5% decorrida = `nao-medido` (com o motivo), nunca `chega` nem `no-teto`. |
| store sem conta | `accounts: []` num store legível = SEM DADO (exit 3), com `accounts` e `accounts_summary` null: um sumário todo zerado se leria "ninguém está acima do ritmo" sem que nada tenha sido medido. |

## 3. Como rodar

```
python3 packs/town-deltas/assets/merged-token-meter.py report --since-days 3          # texto
python3 packs/town-deltas/assets/merged-token-meter.py report --from 2026-12-15 --json
python3 packs/town-deltas/assets/merged-token-meter.selftest.py                       # ~25 s, 77 verificações (23 delas são mutantes); roda também o merged-token-meter.raro.selftest.py (38 casos de borda da janela e das contas)
```

Exit 0 = lido; 3 = SEM DADO em alguma fonte (ledger `.gc/token-ledger/sessions.jsonl`, log `.gc/quality-gate.jsonl` ou o store de uso `shared/data/claude_usage.json`, que `MTM_USAGE_STORE`/`CLAUDE_USAGE_STORE` trocam; o store também é SEM DADO se não lista nenhuma conta); 2 = uso errado: `--from` que não é data (vale AAAA-MM-DD e o que o Python 3.11+ lê como data ISO, como `20261215` e `2026-W51-1`, normalizado para AAAA-MM-DD) e `--since-days` que não é um número finito maior que 0. As contas saem pelo `label`, nunca pelo e-mail.

## 4. Primeira leitura (18/12, `--since-days 3`)

504 mergeadas, 371 com construtor medido: **~773 mil tokens billable por bead** (913 mil em 15/12, 809 mil em 17/12, 712 mil em 18/12), 1,3 rodada de gate por bead. Por papel: `wa-worker` 543 mil, `gate-reviewer` 151 mil, `ps-worker` 55 mil, `dog` 24 mil. Contas: Athos, Terrenos e Throwaway no teto; Crypto 40% com 11,5% da janela, projeta 347% e bate 100% em ~29 h.

## 5. Limites

- 133 das 504 não têm construtor no ledger (merge de crew sem claim, ledger ainda sem a sessão): ficam fora das médias, então a média é das 371 medidas, não das 504.
- 689 sessões de revisor não têm ramo conhecido do gate (`coverage.unmapped_review_sessions`, ledger inteiro): o custo de revisão delas não entra em nenhuma bead, então o total é um piso do lado da revisão.
- O medidor não sabe quantas contas esperar: `accounts: []` é SEM DADO, mas um store com 3 das 4 contas sai como 3 contas medidas. Quem decide por `nao_chega` confere a soma do `accounts_summary` (`chega + nao_chega + no_teto + nao_medido`) contra o número de contas que espera.
- O ritmo é linear (média da janela): uma conta que gasta em rajadas pode bater o teto antes ou depois do projetado. O limiar de pausa do Pilot (P0.5) é decisão dele; este script só mede.
