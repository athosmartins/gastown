# Distância dos upstreams — levantamento de 08/12/2026

## Contents

- Motor gc (gascity) · beads (bd) · Dolt · gastown · Demais ferramentas · Ordem

Levantamento só-leitura por dois agentes do Mayor (08/12 ~09:40), números de `git rev-list`/`gh`/`brew`/`npm`.

## Motor gc (gascity)
- Vivo: engwin-20261023, separado do upstream em 05/06/2026. Upstream: 4.198 commits à frente (v1.3 → v1.5.1+), diff em 13.379 arquivos.
- Nosso: 84 commits no vivo (+13 em engine-window-20261114, +1 em 20261208). 1 PR enviado (#3118), fechado sem merge.
- Upstream já cobre: perf do reconcile (#3097, #7884/#7889/#7894), hooks <1 s (#8102), gc ready 3,5 s (#8082), nudge dead-letter/poller (#7891, #5775, #6342), config-drift de pool (#7694, #8746), pending-create/creation waves (#8420, #8181, #6105, #8776 — o nosso ga-h2y6rsc), Dolt só em 127.0.0.1 (#3361).
- Riscos: reconciler v2 (#7824, breaking), exige Dolt ≥ 2.6.0, schema novo de beads, packs gastown/dolt fora do binário (o comando `gc dolt` continua existindo).
- Desconhecido: quantos dos ~90 patches nossos ainda fazem falta.

## beads (bd)
- Vivo 1.1.0 (861fd98b9), separado em 09/08. Upstream 1.091 à frente (v1.3.4; v1.4.0-rc.4). Carregamos 3 commits, 2 já aceitos lá; resta wa-msxg5.

## Dolt
- 2.3.1 → 2.8.0 (23 releases). 2.3.0/2.3.1 quebram DOLT_RESET('--hard') em alguns bancos; sql_mode estrito ≥2.3.3; ON DUPLICATE KEY UPDATE exige UPDATE ≥2.4.0. Alvo: 2.6.x.

## gastown
- Upstream em manutenção (13 commits desde agosto). Nada a puxar.

## Demais ferramentas
- Claude Code 2.1.339 (9 de 24 sessões ainda em 2.1.334–336; trocam ao reiniciar). autoUpdates off.
- Janela da noite: gh 2.92→2.106, git 2.54→2.56, tmux 3.7c→3.8 (só com cidade drenada), python 3.13/3.14 (conferir SDK do security-guidance depois — ga-j4r9o8), bitwarden-cli, cloudflared, tailscale, playwright-mcp 0.0.83→0.0.86, uv 0.8.5.
- Quebrados/remover: MCP discord (sem docker), browserless (pacote sumiu), sentry (0.29 vs 4.7, sem token), puppeteer (descontinuado, 3 cópias), MCP github (token mal formatado), CLI ~/.local/bin/tailscale quebrado, node 26 não linkado, browsers antigos do Playwright; codex/gemini sem uso (conferir quem chama `gc prime --hook-format codex`).
- ~/.claude/security 636 MB e crescendo.

## Ordem
1. Dolt → 2.6.x sozinho, com backup, testando o gc atual contra ele.
2. Re-base do gc + bd sobre o upstream numa cidade de teste; reaplicar só o que o upstream não resolveu.
3. PR upstream do que sobrar.
