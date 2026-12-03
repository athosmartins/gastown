# Mini64 17 — mini 16 como casa dos jobs de browser/GUI (ga-ke5w2ie.17)

## Contents

• Decisão e regra do 16 · Estado medido do 16 (02/12, ssh 64→16, só leitura)
• Inventário e veredito por job · Contrato de entrega por arquivo · Canário e prova
• Medição de 3 dias · Achados fora do escopo (decisão do Mayor) · Mão do Athos · Limites

## Decisão e regra do 16

- **O 16 roda só o passo de browser.** Ingestão, decisão e banco ficam no 64 ("browser no 16, banco no 64"): o 16 entrega ARQUIVO, o 64 puxa e ingere com o código que já existe.
- **A regra do 16 não muda** (`papeis-das-maquinas.md`): não envia WhatsApp, não escreve no Dolt de produção, não escreve em banco vivo do 64, não faz backup S3. Job que hoje escreve em banco vivo só vai depois de trocar o ponto de escrita para arquivo.
- **O 64 não fica sem Chrome.** Os jobs que escrevem em banco vivo ou pagam (plantas-pedir, plantas-protocolos, captcha-topup) continuam com CDP no 64 até serem refatorados; "tudo no 16" só vale para a coluna MOVE abaixo.

## Estado medido do 16 (02/12, ssh 64→16, só leitura)

| item | medido |
|---|---|
| caminho ssh | LAN `Athoss-Mac-mini-16.local` (Bonjour; o nome `Athoss-Mac-Mini.local` é do próprio 64) e tailnet `mini-16` 100.105.205.46; chave do 64 já autorizada, `BatchMode` ok nos dois |
| máquina | 16 GB, macOS com sessão gráfica (`/dev/console` = athos), **autologin = athos**; sleep barrado por caffeinate |
| Chrome | app instalado, CDP `com.athos.chrome-cdp` de pé em :9222 (Chrome 158), mais o Chrome do a10 em :9241 |
| runtime | node 22.22.3 em `/opt/homebrew/bin`; `~/.local/share/cdp-drive/node_modules/puppeteer-core`; Python do sistema 3.9.6; repo `whatsapp_automation` no mesmo commit do 64 (`79d38e20c8`) |
| rede | **Wi-Fi** (en1); Ethernet (en0) sem IP |
| disco | **5,5 GB livres** (abaixo do piso de 6 GB do `heavy-guard.sh`): job com download grande não cabe sem limpar |
| reboot | `com.gascity.nightly-reboot` (LaunchDaemon) **ainda presente**; reboots em 01/12 às 22:18 e 23:40; o Chrome volta pelo autologin |
| PATH do ssh não interativo | `secret`, `notify`, `flock` e `timeout` não aparecem (os de brew ficam em `/opt/homebrew/bin`); não conferi num shell de login |

## Inventário e veredito por job

Classificação por leitura de código (agente de pesquisa somente-leitura, 02/12), com conferência por amostra pelo dog nos pontos que decidem o canário: `pbh_protocolos_feed.js` só escreve NDJSON e não chama `notify`; o wrapper da edificação faz `select_next_combos` → `node scrape.js` → `ingest`; o venv do repo é Python 3.14.2; `notify` com severidade alta cria bead no Dolt de produção (`lib/auto_healer_dispatch.py:801`). O resto não foi reconferido: **NÃO CONFIRMADO** é a marca onde a leitura não fechou. Caminhos relativos a `whatsapp_automation/`.

**MOVE — o 16 roda só o passo de browser; o 64 ingere** (a saída vira arquivo):

| job | o que o 16 roda | o que muda |
|---|---|---|
| `pbh-protocolos-feed` ★ canário | `scripts/pbh_protocolos_feed.js` (API pública, sem login) | 64 manda `known.json`, 16 devolve NDJSON; `ingest_ndjson` (`pbh_protocolos_coleta.py:123`) fica no 64 |
| `pbh-edificacao-scrape` | `scripts/pbh_edificacao_scrape.js` | 64 manda a lista de combos (`select_next_combos`, lê o `.db` do 64) e ingere o NDJSON (wrapper linhas 130 e 165); o `notify` do `scrape.js` precisa de `NOTIFY_DISABLE=1` no 16 |
| `iptu-bh-sweep` | `lib/iptu_bh_client.py` | trocar `IPTU_BH_DB`; cortar `--ficha --apply`; fila `iptu_alvo` não pode varrer nas duas máquinas |
| `assertiva-balance-collector` | node + jar `~/.assertiva-session` | `ASSERTIVA_BALANCE_STORE` local; login dispara SMS ao titular |
| `claude-usage-collector` | `lib/claude_usage_collector.py` | `CLAUDE_USAGE_STORE` local; cortar o passo `snapshot_claude_folga_history.py` (INSERT em `credits_history.db`) |
| `motherduck-cost-daily` | `scripts/motherduck_daily_cost_check.py` | `STORE_PATH` fixo na linha 106, sem env: precisa de patch; login Google SSO |
| `discover-listings` | `scripts/discover_listings.py` | `INBOUND_SEED_FILE` e `INBOUND_DB` por env; o IP do 16 pode cair em WAF/Cloudflare |

**MOVE-AS-IS — guardas do Chrome local** (valem na máquina que hospeda o Chrome; ficam nas duas enquanto as duas tiverem Chrome): `cdp-tab-guard`, `cdp-mcp-reaper`, `chrome-headless-janitor`, `chrome-cdp-watchdog` (o plist roda a cópia `/Users/athos/chrome_cdp_watchdog.sh`, fora do repo), `orphan-playwright-chrome-watchdog`, `pipedrive-login-guard` (garante que o Chrome NÃO está logado no Pipedrive; precisa de `secret`), `assertiva-session-keepalive` e `assertiva-month-end-drain` (só junto do collector).

**FICA NO 64** (escreve em banco vivo, paga, envia ou mexe na cadeia de token): `pbh-edificacao-pipeline`, `plantas-pedir`, `plantas-protocolos` (nota no Pipedrive e Drive), `plantas-sessao` (só serve se o `pedir` mover), `assertiva-daily-sync`, `credits-balances-collector`, `pdpj-token-refresh` e `healthcheck` (2º redentor revoga a cadeia), `processo-monitor-semanal`, `pdpj_batch.py`, `formfill-autoconserto` (`bd` no Dolt de produção), `inbound-generator` (envia a corretor com chip da frota), `recarga-por-numero`, `auto-recharge-watchdog` e `captcha-topup` (pagam). `collect.py` (CLI manual) é MOVE com `PROCESSO_DB_PATH` local, mas o login de TRT3/TRF1 é **NÃO CONFIRMADO**.

O que dificulta mover, em comum:
- Todo wrapper fixa `/Users/athos/gt/whatsapp_automation` e `/Users/athos/shared/{data,config}`; no 16 esses caminhos existem, mas o `shared/config/config.json` (creds Assertiva) teria de ser copiado.
- O `cdp_driver_lock` é por máquina: o do 16 não serializa com o do 64 (default `/Users/athos/shared/data/cdp_driver.lock`; `captcha_topup.py:60` usa `/tmp/cdp-driver.lock`).
- Logins são por máquina e dependem de humano: Assertiva (SMS), claude.ai (magic-link por Gmail), MotherDuck (Google SSO), gov.br. Cookie jar não migra.
- `notify` no 16 não é inerte (acima): sem `NOTIFY_DISABLE=1` um aviso grave tenta criar bead no Dolt de produção.

## Contrato de entrega por arquivo

O 64 puxa; o 16 nunca empurra para dentro do 64.
1. 64 monta a entrada (`known.json`, `combos.json`) e copia para `~/browser-jobs/<job>/in/` no 16 (`scp`).
2. 16 roda o passo de browser sob o `cdp_driver_lock` local, com `NOTIFY_DISABLE=1`, e escreve o NDJSON em `.../out/<run_id>.ndjson`.
3. 64 copia a saída de volta e roda o ingest que já existe (UPSERT, idempotente: reingerir o mesmo arquivo é seguro).
4. **Falha** (ssh, node, saída vazia ou ilegível): o 64 NÃO ingere, mantém o estado anterior e avisa pelo `notify` do 64. Nunca vira "sem novidade" nem cai em execução local silenciosa. Saída vazia com rc 0 conta como falha até haver arquivo com a linha `kind:"run"`.
5. O 16 guarda as últimas 3 saídas (disco de 5,5 GB) e apaga o resto.

## Canário e prova

Canário: `pbh_protocolos_feed.js` (o passo node). Por quê: API pública atrás de WAF, aba real do Chrome do 16, sem login, sem banco, sem `notify`, saída de poucos KB. O `scrape.js` da edificação (o nome da bead) é o 2º passo: precisa da lista de combos do 64 e do corte do `notify`.

**Prova feita em 02/12 18:0x** (nada de produção tocado):
- No 16: `NODE_PATH=~/.local/share/cdp-drive/node_modules node scripts/pbh_protocolos_feed.js --known k.json --out run.ndjson --max-pages 1 --max-details 3`, com `k.json={"ids":[],"retry_ids":[],"watermark_ms":null}`. Resultado: rc 0, **39 s**, 5 linhas (1 `feed`, 3 `detail`, 1 `run`), 13,6 KB.
- No 64: `ingest_ndjson` desse arquivo num sqlite temporário (nunca o `shared/data/pbh_protocolos.db`): `pages_read 1`, `items_seen 10`, `new_ids 10`, `details_ok 3`, `details_bad 0`, `items_unreadable 0`, `feed_falhas 0`. O contrato 16 → 64 funciona com o parser de produção.
- Limpeza: a pasta de teste do 16 foi apagada; o 64 só tem o sqlite temporário no scratchpad do dog.

## Medição de 3 dias

O runner entrou pela ga-ke5w2ie.21; o veredito dos 3 dias é a ga-ke5w2ie.28 (não cabe numa sessão).

- **Ligar / reverter (no 64):** o arquivo `/Users/athos/shared/config/pbh_protocolos.runner` com a palavra `ssh16` liga; apagar o arquivo volta a rodar no 64 (vale na rodada seguinte, sem deploy). Na mão: `PBH_PROTOCOLOS_RUNNER=ssh16`.
- **Falha remota** (ssh, node, saída vazia/truncada/sem a linha `run`): nada é ingerido, o motivo no store começa com `ssh16:`, sai um aviso por incidente; não há execução local no lugar.
- **Medir:** `python3 scripts/pbh_protocolos_ssh16.py --relatorio --dias 3` no repo do WA (lê o store e `logs/pbh_protocolos_ssh16.jsonl`).
- **Prova de 02/12 21:05** (1 página, store temporário): ok em 43 s pela LAN; tailnet passou com host key estrita; disco do 16 em 4,9 GB, abaixo do piso; linha de base do 64 degradada em 01/12 (14/19 ok) e 02/12 (11/22 ok).

Critérios, contra a linha de base do 64 nos 3 dias anteriores:
- **Frescor:** `python3 scripts/pbh_protocolos_coleta.py --check` sem alarme; `new_ids` por dia no mesmo patamar.
- **Confiabilidade:** execuções OK ≥ 95% do agendado; falhas de ssh e do Chrome contadas à parte.
- **Custo no 16:** duração por rodada, RAM/swap e disco livre antes e depois (piso 6 GB), reinícios do Chrome.
- **Reversão:** voltar o runner para o local do 64 (uma variável) sem perder estado, porque o ingest é UPSERT.
Só depois o 2º canário (edificação) e, um a um, o resto da coluna MOVE.

## Achados fora do escopo (decisão do Mayor)

O achado 1 é a ga-ke5w2ie.20.

1. **O 16 não tem o marcador `~/.servidor-aposentado`** (`04-aposentar.md`) e tem carregados, como o 64, os mesmos 24 rótulos da família scrapers/athos: 12 `com.scrapers.*`, `br.urbilink.scrapers.health` e 11 `com.athos.*` (entre eles `mini-restic-backup`, `claude-history-backup` e `chrome-cdp-tunnel-mbp`), comparados pelo `launchctl list` nas duas máquinas em 02/12. O `com.scrapers.motherduck-s3-backup` roda aos domingos 05:30 nas duas (próximo: 06/12) e escreve no mesmo `s3://urblink-motherduck-backups/`; os scripts que o marcador protege não são os dele. Pode ser intencional para os scrapers; para backup e restic é a classe do risco nº 1 do épico. **Decisão do Mayor:** o 16 hospeda os scrapers ou eles ficam só no 64?
2. A nota de 02/12 08:1x da bead (aparelho `mini-novo` 100.74.224.18) está velha: a ga-7jsecvr removeu esse nó e aposentou o `tailscaled-userspace`. Vigente: `mini-64` 100.97.15.79 e `mini-16` 100.105.205.46 (app oficial).
3. O 16 segue com reboot noturno e disco apertado (5,5 GB); um hospedeiro de browser que reinicia às 23:00 precisa de janela no agendamento dos jobs dele.

## Mão do Athos

- **Canário: nada.** Não precisa de login.
- Quando mover Assertiva, claude.ai, MotherDuck ou gov.br: logar no Chrome do 16 (SMS, magic-link, SSO, captcha); a sessão não migra do 64.
- Decidir o achado 1 acima só se o Mayor não decidir antes.

## Limites

- Classificação por leitura de código, não por execução; só o canário foi rodado.
- Não achei, no repo, consumidor no 64 que já pegue esses arquivos: o passo "puxar e ingerir" é código novo (ga-ke5w2ie.21).
- A prova usou `StrictHostKeyChecking=no` só para sondar; a implementação fixa a chave de host do 16 no 64.
- Hetzner, MBP e o papel de reserva do 16 não entram aqui (`papeis-das-maquinas.md`).
