# Mini 64: restore de prova do backup S3 · runbook

## Contents

• Veredito · Passo 0: há backup do 64 para provar? · hq: restore real do S3 (02/12)
• WA: o que deu e por quê · Achados · Como repetir · Custo · Limites

Fatia .11 do programa ga-ke5w2ie (bead ga-ke5w2ie.11). Objetivo: provar, na máquina nova, que o backup do S3 volta a ser um banco, antes de confiar no 64 como única casa do Dolt. Base: `docs/runbooks/dolt-restore-lab.md` (o laboratório e o primeiro restore real, 19/10, no MBP).

## Veredito

- **hq: OK.** O backup que o 64 escreveu no S3 às 04:00 de 02/12 restaura de verdade no 64, a partir do `s3://` (caminho que o laboratório nunca tinha exercido): 19 de 19 tabelas com contagem IGUAL à do commit `7fscvo3pl6l7f81trdtg812spfinpqga` (manifest AS OF, igualdade exata), 470 s de busca+restore+contagem contra o RTO de 1800 s, `cleanup=ok`.
- **WA: SLOW (rc 3), conteúdo OK.** Restaura do `s3://` no 64, mas em 2373 s contra o RTO de 1800 s; as 17 tabelas versionadas batem com o vivo AS OF o commit restaurado (comparação manual, sem manifest AS OF); as 13 tabelas `dolt_ignore` não são comparáveis. Detalhe em "WA".

## Passo 0: há backup do 64 para provar?

Provar um backup que o 16 escreveu não prova o 64. Conferido em 02/12 ~18:30 (-03), no 64 (`Athoss-Mac-Mini`, `hw.memsize` 64 GB, disco de dados 971 GB):

- `com.gascity.dolt-s3-backup` carregado no 64 (`launchctl list`), e `com.gascity.dolt-restore-lab-mbp` também.
- `s3://urblink-dolt-backups/_meta/latest.json`: `run_utc` 2026-12-02T07:04:07Z, **depois** do corte (02/12 03:23 -03 = 06:23Z).
- O log local `.gc/logs/dolt-s3-backup.log` fecha com esse `latest.json`: a última linha da rodada é 04:04:07 -03, os 8 bancos `OK`, e os `livre=738xxx MB` são do disco de 1 TB do 64. hq `head=7fscvo3p…`, `issues=54758`, backup 5,2 GB; whatsapp_automation `issues=11632`, 6,2 GB.
- **Não conferido:** se o 16 ainda tem o job do backup carregado (`launchctl print-disabled` no 16). O `latest.json` e o log mostram que a rodada de 02/12 foi do 64; a escrita dupla na rodada de 03/12 04:00 só se exclui conferindo o 16 (fatia .20).

## hq: restore real do S3 (02/12)

Manifest: `bash scripts/dolt-restore-lab-mbp.sh --dry-run --db hq` (só leitura: conta cada tabela `AS OF` o head do `latest.json` no hq vivo e lista o S3). Restore: `scripts/dolt-restore-lab.sh run` com `--source s3://urblink-dolt-backups/hq`, workdir de scratch com caminho absoluto, `--rto-seconds 1800`, sem `--flatten`, lançado como job avulso do launchd (`launchctl bootstrap`, depois `bootout`), nunca do shell do agente.

| medida | valor |
|---|---|
| S3 | 52 objetos, 5.490.796 KB (5,24 GiB) |
| `fetch_s` (`aws s3 sync` direto do S3 para o 64) | 169 s (~32 MB/s) |
| `restore_s` / `count_s` | 294 s / 5 s |
| `total_s` (o que o RTO julga) | 470 s, contra 1800 s |
| tamanho | backup 5.490.795 KB → restaurado 5.499.560 KB |
| dolt | 2.3.1 (o do PATH do 64) |
| limpeza | `cleanup=ok` |
| veredito | `OK`, rc 0 |

Contagens (esperado = restaurado, as 19 tabelas): `issues` 54.758, `labels` 208.076, `comments` 64.388, `dependencies` 3.617, `child_counters` 95, `schema_migrations` 64, `custom_types` 13, `config` 11, `metadata` 2, `__gc_read_only_probe` 1, e nove tabelas vazias (0 = 0). `COUNT(*)` confere a quantidade de linhas, não o conteúdo (limite do laboratório; `dolt fsck` não foi rodado).

Comparação com 19/10 (MBP, hq com 14,4 GB): lá o envio pelo relay do mini levou 3907 s e o restore 1291 s. Agora o hq tem 5,2 GB (causa do encolhimento não verificada aqui) e a busca direta do S3 levou 169 s: o tempo de restauração cabe com folga de 3,8x no RTO de ~30 min do desenho.

## WA: o que deu e por quê

**Veredito do laboratório: SLOW (rc 3).** O backup do WA restaura de verdade no 64 a partir do `s3://`, mas busca+restore+contagem levou **2373 s (39,5 min), acima do RTO de 1800 s** (~30 min do desenho). **Fora do tempo, o conteúdo bate:** 17 de 17 tabelas versionadas com a contagem restaurada IGUAL à do banco vivo `AS OF` o commit restaurado (30 tabelas no total; as outras 13 são `dolt_ignore`).

| medida | valor |
|---|---|
| S3 | 6.534.065 KB (6,23 GiB), 141 arquivos na cópia buscada |
| `fetch_s` (`aws s3 sync`) | 176 s |
| `restore_s` / `count_s` | **2195 s** / 0 s (o lab só contou `schema_migrations`) |
| `total_s` | 2373 s, contra 1800 s (SLOW) |
| tamanho | backup 6.534.065 KB → restaurado 6.562.708 KB |
| head restaurado | `5qmpjln37ejabu9es02elm0mig5gtn3u` (`bd: create issue`, 02/12 04:02:00 -03, o commit do backup das 04:00) |
| load do mini durante a rodada | ~74/69/73 (19:12) |
| `cleanup` | `mantido` (rodado com `--keep` para a comparação abaixo); os dados restaurados foram apagados à mão depois, com `safe-clean` |

**Por que a conferência é manual.** O `latest.json` não tem o head do WA (achado 1), então o orquestrador não monta o manifest AS OF. Usei um manifest mínimo (`schema_migrations`: 64) só para o laboratório restaurar e cronometrar, com `--keep`. Depois li o head no restaurado (`dolt log -n 1`) e contei cada tabela no restaurado (`dolt sql`) e no vivo (`... AS OF '<head>'`). **Isto não é veredito do laboratório; é uma comparação feita à mão, só com contagens.**

- **17 tabelas versionadas, IGUAIS:** `issues` 11.632 (o mesmo número que o log do backup registrou), `comments` 73.730, `labels` 45.071, `dependencies` 4.716, `child_counters` 429, `schema_migrations` 64, `custom_types` 13, `config` 12, `metadata` 4 e oito tabelas vazias (0 = 0).
- **13 tabelas NÃO comparadas:** são as `dolt_ignore` (`events` 387.685, `local_metadata` 10.967, `wisps` 565, `wisp_events` 3.699, `wisp_labels` 2.002, `wisp_comments` 76, `ignored_schema_migrations` 23, `bd_events_seq` 1, `leases` 1, e vazias `bd_events_journal`, `repo_mtimes`, `wisp_child_counters`, `wisp_dependencies`). Não são versionadas, então `AS OF` devolve `table not found: wisps` (Error 1146) no vivo. Existem no restaurado com linhas, mas **não há como provar a contagem delas contra um instante**; ficam sem conclusão, nunca "iguais".

**O que o SLOW quer dizer.** O restore do WA levou 7,5x o do hq (2195 s contra 294 s) com 1,2x os bytes. A causa **não foi diagnosticada** (o `sample` do dolt não tem símbolos): o `dolt` ficou ~25 min em CPU (~0,5 core) sem gravar um byte novo depois dos primeiros 3 min de cópia, com a máquina a load ~70. A leitura honesta: o RTO do WA, medido num mini carregado, é ~40 min e passa o alvo de ~30 min; num mini ocioso pode ser menor (não medido). Decisão de se o alvo de 30 min vale para o WA é do Mayor.

## Achados

1. **O backup não grava o head do WA (bead ga-ke5w2ie.22).** `_meta/latest.json` traz `"head": ""` para `whatsapp_automation` (log: `head=?`, nas rodadas de 30/11, 01/12 e 02/12). Causa medida: `scripts/dolt-s3-backup.sh:1587` lê o head com `SELECT commit_hash FROM <db>.dolt_log ORDER BY date DESC LIMIT 1` e joga o erro fora (`2>/dev/null`); no WA essa consulta devolve `Error 1105: row read wait bigger than connection timeout`. A consulta de `dolt_branches` responde na hora (`main` → `hash`). Efeito: `dolt-restore-lab-mbp.sh --dry-run --db whatsapp_automation` sai UNKNOWN (rc 2, `latest.json sem run_utc/head valido`), então o ensaio semanal nunca terá um manifest AS OF para o WA. **Consertado em ga-ke5w2ie.22:** o noturno passa a ler o head de `dolt_branches` (branch `main`, uma linha; a mesma tabela que o `mol-dog-doctor.sh` já usa desde ga-29lbag, pelo mesmo motivo), com limite de 60 s e três respostas que não se confundem: *falhou* (o dolt saiu com erro ou não respondeu), *vazio* (sem linha: não há `main`) e *ilegível* (a linha não é um hash de commit). Só vale a partir da 1ª rodada das 04:00 depois do merge: confira `_meta/latest.json` (`databases.whatsapp_automation.head` com 32 caracteres) e o log (`whatsapp_automation: OK (… head=<32 caracteres> …)`). Se a leitura falhar, o log traz `<banco>: WARN head NÃO gravado — <motivo>` e a rodada fecha com UM alerta «o head não foi lido» (o backup em si continua valendo). Depois dessa rodada, repita `bash scripts/dolt-restore-lab-mbp.sh --dry-run --db whatsapp_automation`: o manifest AS OF do WA deve sair. Medido num banco de scratch (Dolt 2.3.1, 1 linha por commit, de 2 mil a 20 mil commits): a consulta antiga cresceu de 0,08 s para 0,15 s, a nova ficou em 0,07 s e a conferência do lab (`COUNT(*) FROM dolt_log WHERE commit_hash = …`) ficou plana (0,07 s para 0,08 s), então não há sinal de que ela estoure; o tamanho e a carga do WA de verdade não se reproduzem ali. Se o dry-run parar em «nao consegui perguntar ao dolt vivo se o commit existe», é essa conferência estourando na história do WA, e é outra bead.
2. **O caminho `s3://` do laboratório funciona** (era o "Não testado" do runbook do laboratório): `aws s3 ls --summarize` e `aws s3 sync` rodaram com a credencial do 64 e o PATH de launchd (`/opt/homebrew/bin` na frente).
3. **O reseed avulso apagava o head da entrada do banco (bead ga-ke5w2ie.29).** `scripts/dolt-backup-reseed.sh` trocava a entrada do banco em `_meta/latest.json` por `{issues, backup_size, run_utc}`, sem `head`, e o ensaio semanal lê isso como UNKNOWN naquele banco até o noturno seguinte regravar a entrada. Dentro do noturno isso se curava sozinho (o reseed roda no laço por banco e o fingerprint do noturno sai depois); o buraco era do reseed que roda **fora** dele: o do `dolt-compact-routine.sh` logo após um flatten, o do `dolt-disk-floor-guard.sh` em disco CRITICAL e o feito à mão. **Consertado em ga-ke5w2ie.29:** o reseed lê o head do backup que acabou de restaurar e conferir (`dolt_branches`, branch `main`, na cópia restaurada de verificação: é o commit que o S3 vai guardar, o que o banco vivo, que já andou, não garante) e publica `{issues, head, backup_size, run_utc}`. Um head que não dá para ler (os mesmos três estados do noturno: *falhou*, *vazio*, *ilegivel*) não segura a troca: a entrada sai com `"head": ""`, o log traz `WARN head NÃO lido do backup restaurado de <banco> — <estado>: …` e há UM alerta («o head dele NÃO foi lido»), porque o ensaio lê isso como UNKNOWN naquele banco até o noturno gravar a entrada dele. Banco efêmero (`hq`, por padrão) não passa pelo reseed, que é um no-op para ele. Não conferi contra um banco real: o nó não tem o Dolt do mini; vale olhar `databases.<banco>.head` no `latest.json` depois do primeiro reseed fora do noturno.

## Como repetir

```bash
cd ~/gt/.gascity-gastown-hq
bash scripts/dolt-restore-lab-mbp.sh --dry-run --db hq        # manifest AS OF + lista do S3 (só leitura); anote o run=…/manifest.json
# job avulso do launchd (não lance do shell do agente): ProgramArguments =
#   /bin/bash scripts/dolt-restore-lab.sh run --db hq --source s3://urblink-dolt-backups/hq --manifest <abs>/manifest.json \
#     --workdir <abs scratch> --report <abs>.json --rto-seconds 1800
# PATH do plist começa em /opt/homebrew/bin; depois do veredito: launchctl bootout gui/$UID/<label>; safe-clean <scratch>
```

- Armadilha: se o flatten do hq rodou depois do último backup, o head sumiu do vivo e dá UNKNOWN; espere o backup seguinte. (Num banco que não é efêmero, o reseed que o compact dispara depois do flatten já publica o head novo: achado 3.)
- O disco precisa de 400% do backup livre (hq ~22 GB, WA ~26 GB); o 64 tem 700+ GB.

## Custo

Cada restore puxa o prefixo inteiro do S3 para fora da AWS: hq 5,49 GB ≈ US$0,49 e WA 6,53 GB ≈ US$0,59 a US$0,09/GB (preço de lista, não conferido na fatura). Feito uma vez por banco nesta prova; sem laço. O ensaio semanal do MBP continua sendo o repetidor (S3→mini→MBP).

## Limites

- Prova que o backup restaura e que as contagens batem com o vivo no mesmo commit; não prova integridade de conteúdo (`COUNT(*)`, sem `dolt fsck`).
- É um instantâneo de 02/12: a rodada das 04:00 reescreve o prefixo. Repita depois de qualquer mudança no job do backup ou no `dolt`.
