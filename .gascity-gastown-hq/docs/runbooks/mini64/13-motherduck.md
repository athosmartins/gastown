# Mini 64: sair do MotherDuck · runbook (fatia 1: inventário medido e plano)

## Contents

• Veredito · O que foi medido · Como o código fala com o MotherDuck hoje · O que o DuckDB local muda (medido) · Quem escreve, o Hex e o backup · Plano em degraus · M1: réplica local e paridade · M2: backup no S3 e restore de prova · M5: notebooks do Hex como jobs locais · O que não foi verificado · Como repetir

Fatia .13 do programa ga-ke5w2ie (bead ga-ke5w2ie.13), **fatia 1 de 7**. Decisão do Athos (grill de 25/11): sair do MotherDuck de vez, só depois da migração feita e testada; o Mayor liberou a execução em 02/12 (comentário da bead, 17:3x -03: «Athos mandou para Aprovadas»). Esta fatia só LÊ texto de código (nada é executado, nenhum client é instanciado, não há rede): mede, desenha e entrega o scanner que repete a medição. Nada liga, troca ou desliga.

## Veredito

- **O MotherDuck segue em uso, intocado.** A saída de verdade são as fatias .13.2 a .13.7 abaixo (o dog-remote não cria bead: o Mayor corta; cada uma tem de caber no teto E11 do gate, ~950 linhas).
- **Não é trocar uma string.** Medido: um processo com o arquivo DuckDB aberto para escrita bloqueia QUALQUER outro processo, até o leitor `read_only`. Hoje processos separados abrem o `md:` ao mesmo tempo (só os daemons do WhatsApp com conexão são 13, fora os scripts agendados); com um arquivo local só um deles pode. A fila de escritores é o coração do desenho.
- **O tamanho é menor que «~1.200 arquivos».** Dos 1.012 arquivos dos 3 repos que o nó espelha e que citam MotherDuck, **110 têm string de conexão viva**; o resto é teste, doc, plist e menção.
- **Pré-condição que a descrição da bead não diz:** hoje o único backup do que o MotherDuck guarda é o export semanal em Parquet (abaixo). Depois da saída o arquivo local passa a ser a ÚNICA cópia: backup local→S3 e restore de prova vêm ANTES de cortar os escritores.

## O que foi medido

Por `scripts/mini64/motherduck-inventario.py` em 02/12 (~7 s, só leitura), em worktrees limpos do espelho do nó:

| raiz (main) | arquivos varridos | com sinal | código com conexão `md:` | desses, escritor provável | código só com token | testes | plists |
|---|---|---|---|---|---|---|---|
| WhatsApp `51ec8223e` | 12.100 | 855 | 88 (+0 config) | 57 | 17 | 387 | 41 |
| property_scrapers `0c826de` | 308 | 95 | 20 (+1 yaml) | 16 | 2 | 33 | 7 |
| cidade `507f20c9f` | 2.048 | 62 | 1 | 0 | 2 | 12 | 1 |
| **total** | | **1.012** | **110 vivas** | **73** | **21** | **432** | **49** |

- Os 88 do WhatsApp: `scripts/` 57, `daemons/` 13, `lib/` 12, `analysis/` 3, e 1 em cada de `services/`, `processo_lookup/`, `experiments/`. Os 20 do property_scrapers estão todos em `scripts/`.
- Os outros ~880 arquivos: 230 de código que só citam (nomes, comentários), 432 testes, 133 docs, 49 plists, 26 configs e 11 changelogs. Teste não se reescreve: já existe a chave local (próxima seção).
- Bancos nas strings: `real_estate` em 61 arquivos; `x` e `analytics` só aparecem em teste e `other_db` num exemplo em `experiments/`. Um só banco, vários esquemas (`pessoas_empresas`, `pbh`, `pesquisa_mercado`, `ops`, `pf`, `leiloes`, `contagem`, lidos nos cabeçalhos abaixo).
- **Lacuna medida do scanner:** quem chama o ponto único sem citar a palavra. Dos 25 arquivos de código do WhatsApp que citam `get_md_conn` (um é o próprio `lib/db.py`), só 2 escapam (`services/enrichment/itbi_scraper.py`, `services/enrichment/owner_consolidator.py`). Repita com `grep -rlw get_md_conn` (e `_md_connect`: 10 arquivos de código).
- «Escritor provável» é TETO: o arquivo tem comando de escrita SQL, que pode mirar um SQLite local. Dos 65 escritores prováveis do WhatsApp (conexão ou token), só 4 têm plist que cita o script nos argumentos (`motherduck_sync_daemon`, `owner_stale_detect`, `reabrir_lotes_obito`, `voicebot_campaign`); os outros 61 são chamados por wrapper, por outro script ou à mão, e o plist ao vivo só o 64 mostra.
- Fora desta medição: lexbh, traco-bim e demais rigs que o nó não espelha, os clones de crew e o mini 16.

## Como o código fala com o MotherDuck hoje

- **Ponto único existe:** `lib/db.py` do WhatsApp, `get_md_conn()` (uma conexão por thread, banco `MD_DATABASE`, padrão `real_estate`; token de `MOTHERDUCK_TOKEN` ou do cofre `secret motherduck-token`, caminho do `secret` fixo em `/Users/athos/.local/bin`). A variável `MD_TEST_LOCAL` troca a conexão por um arquivo DuckDB local: **a chave local já existe**, hoje só para teste.
- **Mas há cópias:** 11 outros módulos de `lib/` e 57 scripts têm string de conexão própria (`_md_connect`, `_md_conn`, `conectar_motherduck`, `_md_token`...). Trocar só o `lib/db.py` não move esses.
- O property_scrapers não tem ponto único: 20 scripts abrem `md:real_estate` direto. Os notebooks do Hex (abaixo) também.
- `lib/mds_consumers.d/` registra os consumidores da tabela `ops.mega_data_set` e o `motherduck_sync_daemon.py` dispara a reconstrução deles depois de cada sync: esse gancho é onde publicar o instantâneo no desenho B.
- O pin `duckdb==1.4.4` do notebook do Hex existe porque a 1.5.x quebra a extensão do MotherDuck; sem MotherDuck o pin deixa de ter esse motivo, mas processos que compartilham arquivo têm de rodar a MESMA versão (nos dois venvs do nó é a 1.4.4; a do 64 não foi conferida).

## O que o DuckDB local muda (medido)

Experimento em arquivo local de scratch (duckdb 1.4.4, sem rede, sem MotherDuck), processos separados (script em «Como repetir»):

| # | situação | resultado |
|---|---|---|
| 1 | escritor com o arquivo aberto; outro processo abre para escrita | **falha**: `IO Error: Could not set lock on file … Conflicting lock` |
| 2 | escritor aberto; outro processo abre `read_only=True` | **falha**, o mesmo erro |
| 3 | um leitor `read_only` aberto; outro processo abre `read_only` | abre (1000 linhas) |
| 4 | leitor `read_only` aberto; outro processo abre para escrita | **falha** |
| 5a | copiar o `.duckdb` cru com o escritor aberto, SEM `CHECKPOINT` | **cópia incompleta em silêncio**: 1000 de 6000 linhas (o resto está no `.wal`) |
| 5b | o mesmo, depois de `CHECKPOINT` | 6000 de 6000 |
| 6 | 4 threads/cursores escrevendo no MESMO processo | 0 erros, 6080 linhas |
| 7 | linhas fora do checkpoint (existe o `.wal`): copiar o par `.duckdb`+`.wal` e abrir `read_only` | **o `read_only` repete o `.wal` em memória**: 6080 de 6080, sem mexer nos arquivos; o `.duckdb` cru, sem o `.wal`, só tem 6000 (caso 5b) |

Consequências: (a) leitor e escritor nunca dividem o mesmo arquivo aberto; (b) muitos leitores só convivem entre si; (c) vários escritores só convivem DENTRO de um processo (testado com inserts de linhas distintas; conflito na mesma linha não foi testado); (d) todo instantâneo e todo backup do arquivo vivo exigem `CHECKPOINT` antes (5a é o jeito de perder dado sem erro); (e) um `.wal` ao lado do arquivo faz o `read_only` ver linhas que o arquivo cru não tem (caso 7): por isso o backup do M2 recusa arquivo com `.wal`.

**Três desenhos para a fila de escritores** (decisão técnica, minha, a validar pelo Mayor antes da fatia .13.4):

| | A. serviço dono do arquivo | B. escritor único + instantâneos de leitura (recomendado) | C. um arquivo por esquema |
|---|---|---|---|
| como | um processo abre o arquivo e atende todos por rede local | o escritor mantém o arquivo, faz `CHECKPOINT` e publica um instantâneo imutável; leitores abrem o instantâneo `read_only` | cada esquema num arquivo com dono próprio; leitores fazem ATTACH dos instantâneos |
| ganha | dado sempre fresco; 1 cópia; threads escrevem sem erro (caso 6) | o leitor só troca a string por um caminho (o SQL é o mesmo dialeto); muitos leitores em paralelo (caso 3); sem serviço no meio | escritores de esquemas diferentes não esperam um ao outro |
| perde | reescreve as 110 conexões (cliente novo, tipos, resultados grandes); novo ponto único de falha | defasagem = cadência de publicação; instantâneo de 7-17 GB só é barato com clone APFS (não medido); os escritores ainda precisam de fila | todo nome qualificado `real_estate.esquema.tabela` muda de catálogo: risco alto de quebrar consulta |

Recomendação: **B, com a fila começando como `flock` do arquivo** (cada escritor abre, escreve, fecha) e só virando serviço se o lock virar gargalo. Falta medir no 64 quanto dura cada escrita e quanta defasagem cada leitor tolera. Suposição NÃO medida: painéis toleram minutos; o `inbound_linker` (consulta por mensagem recebida, segundo o comentário de `lib/db.py`) pode não tolerar.

## Quem escreve, o Hex e o backup

- **Escritores conhecidos (lidos nos cabeçalhos):** `daemons/motherduck_sync_daemon.py` (WhatsApp; vigia arquivos do Drive e faz upsert nos esquemas `pessoas_empresas`, `pbh`, `pesquisa_mercado`, `ops`; plist `com.realestate.motherduck-sync`, sempre ligado; a fatia .4 já o trata como o escritor da camada «envios») e `scripts/sync_to_motherduck.py` (property_scrapers; `pesquisa_mercado.*`, `ops.mercado_sync_meta`; produção diária em `com.scrapers.daily`). Os demais `build_*`/`load` estão na lista que o `--tsv` imprime.
- **Hex:** `scripts/hex_job_monitor.py` vigia projetos Hex (um deles, «Prioritize for Outreach», é o ÚNICO produtor de GROUP ID) e `scripts/hex_notebook_mega_enrichment.py` lê o `real_estate` com `MOTHERDUCK_TOKEN` guardado no Hex. Esses projetos rodam na nuvem do Hex e não alcançam um arquivo no 64. Opções: (1) **portar para jobs locais no 64** (parte das células já está versionada, em `hex_cells/` e no script do mega_enrichment; falta conferir se a do «Prioritize for Outreach» está; recomendado; perde a UI e o agendador do Hex); (2) alimentar o Hex com Parquet no S3 (egresso: contraria a decisão «S3 sem egresso»); (3) expor o 64 por túnel (disponibilidade e superfície de ataque). Fica para a fatia .13.6; se o Hex deixa de existir como ferramenta do Athos é decisão de produto dele, a perguntar então. Medido e construído na seção «M5» abaixo.
- **Backup hoje:** o export semanal em Parquet de `scripts/backup_to_s3.py` (property_scrapers; `COPY … TO 's3://…'`, sem passar pelo disco; plist `com.scrapers.motherduck-s3-backup`, domingo 05:30) cobre só os esquemas «irrecuperáveis» (`pesquisa_mercado`, `ops.mega_data_set`, `leiloes`, `contagem`, `pbh_dev.cadastro_change_events`, quase todo `pessoas_empresas` e `pf`); `rfb`, `gov.pgfn` e o ETL bruto do `pbh` são reconstruíveis e ficam fora. O backup diário antigo (`backup_motherduck.py`, cópia local de 7,5 GB) falhava toda noite, segundo o cabeçalho do `backup_to_s3.py` (ps-fwo7); não conferi se ainda roda.
- **Backup depois:** o escritor faz `CHECKPOINT` e exporta os mesmos esquemas para o S3 (ou publica o arquivo), com **restore de prova** nos moldes de `11-restore-prova.md` antes de qualquer corte de escritor.

## Plano em degraus

Proposta: um degrau só avança com o critério do anterior provado, e cada um tem volta (estes degraus M0-M6 são do fluxo de DADOS, outro eixo das camadas 0-5 de plists da `02-espera-e-camadas.md`). Execução real é do Mayor; cancelar o MotherDuck é irreversível e custa dinheiro: exige autorização do Athos CITÁVEL (Regra Nº 4), e «ele aprovou a saída» não vale.

| degrau | o que | onde | volta | passa quando | fatia |
|---|---|---|---|---|---|
| M0 | inventário, travas, desenho (esta fatia) | nó | n/a | scanner repete a medição | .13.1 (feita) |
| M1 | réplica local de leitura + paridade: o MotherDuck segue dono; um job gera o arquivo local com `CHECKPOINT`, conta e soma cada tabela contra a nuvem, mede tamanho e tempo | 64 (precisa do token) | apagar o arquivo | 100% das tabelas em paridade por 3 dias seguidos | .13.2 |
| M2 | backup local→S3 + restore de prova do arquivo local | 64 | n/a | restore de prova OK (tempo e contagens) | .13.3 |
| M3 | leitores: chave local em `lib/db.py` + migrar as conexões próprias para ele; painéis primeiro, consulta por mensagem por último; a catraca `--teto-conexao` do scanner desce a cada PR | WhatsApp, property_scrapers | variável de ambiente por processo | painel igual por 3 dias; defasagem medida e aceita por consumidor | .13.4 (várias, por pasta) |
| M4 | escritores: lock/fila e alvo local; MotherDuck vira espelho somente leitura | WhatsApp, property_scrapers | alvo de volta no MotherDuck | M2 provado ANTES; 1 semana sem escrita perdida | .13.5 |
| M5 | Hex: projetos viram jobs locais | WhatsApp | projeto Hex intacto | saída dos jobs igual à do Hex | .13.6 |
| M6 | congelar o MotherDuck (somente leitura) por 14 dias, depois cancelar (~R$ 200/mês) | Athos | só até cancelar | 14 dias sem consulta ao MotherDuck e 2 backups semanais restaurados | .13.7 |

Quando o MotherDuck sair, trocar a linha dele em `docs/runbooks/papeis-das-maquinas.md` por «saiu em <data>» (já pedido lá).

## M1: réplica local e paridade

`scripts/mini64/motherduck-replica.py` (bead .13.1; a tabela acima chama esta fatia de .13.2, o `bd` numerou uma a menos) copia cada tabela do `md:real_estate` para `<pasta>/real_estate.duckdb` e confere uma a uma: contagem e soma do hash das linhas, medidas na nuvem antes e depois da cópia e na réplica. O MotherDuck só recebe SELECT. A primeira rodada é à mão, no 64 (precisa do token e de ~40 GB livres), com o python da venv do WhatsApp, que é a que importa o duckdb:

```bash
cd ~/gt/.gascity-gastown-hq && PYV=~/gt/whatsapp_automation/venv/bin/python
$PYV scripts/mini64/motherduck-replica.py --destino <pasta no 64> --esquemas <um esquema pequeno> --tsv /tmp/replica.tsv   # ensaio: rodada parcial, não publica
$PYV scripts/mini64/motherduck-replica.py --destino <pasta no 64> --tsv /tmp/replica.tsv                                    # inteira: só publica se todas as tabelas forem IGUAL
```

- **Saída:** uma linha por tabela, o resumo, tamanho e tempo, e a última linha `REPLICA: IGUAL | DIFERENTE | NAO-APURADO` (rc 0 / 1 / 3). O `--tsv` guarda por tabela o estado, as contagens, os segundos e as tentativas. `--so-conferir` compara a réplica publicada com a nuvem sem copiar nem escrever.
- **M1 passa** quando a última rodada de cada dia sai `IGUAL`, por 3 dias seguidos. A conta automática dos dias é a próxima fatia (a pedir ao Mayor); até lá vale o log diário.
- Tabela que a nuvem mexe durante a cópia fica `movendo` e é refeita (`--tentativas`); sem estabilizar, a rodada sai `NAO-APURADO`, nunca `IGUAL`. Se uma tabela quente nunca estabiliza, rode no horário de menor escrita.
- **NÃO foi executado contra o MotherDuck** (token e rede só no 64): o `ATTACH 'md:<banco>'` com o token pela variável `motherduck_token`, o consumo de cota, o tempo e o tamanho reais ficam para a 1ª rodada. Se TODAS as tabelas saírem `DIFERENTE: contagem igual, conteúdo diferente`, o que diverge é o hash entre o duckdb da nuvem e o local (confira as versões; aqui é a 1.4.4).
- Views, sequências, macros e restrições não são copiadas (`CREATE TABLE AS`): se a nuvem as tem, o M3 precisa delas antes de trocar um leitor.

## M2: backup no S3 e restore de prova

`scripts/mini64/motherduck-backup.py` (bead .13.2; a tabela de degraus acima a chama de .13.3, o `bd` numerou uma a menos) sobe para o S3 o `<banco>.duckdb` que o M1 publicou e prova que o backup volta a ser um banco, nos moldes de `11-restore-prova.md`. Duas ações, com o python da venv do WhatsApp (o que importa o `duckdb`) e o `aws` do 64:

```bash
cd ~/gt/.gascity-gastown-hq && PYV=~/gt/whatsapp_automation/venv/bin/python
$PYV scripts/mini64/motherduck-backup.py subir  --arquivo <pasta da réplica>/real_estate.duckdb --s3 s3://urblink-motherduck-backups/duckdb-local
$PYV scripts/mini64/motherduck-backup.py provar --s3 s3://urblink-motherduck-backups/duckdb-local --scratch <pasta com espaço> [--rto-segundos 1800] [--manter]
```

- **`subir`:** fotografa cada tabela (contagem + soma do hash das linhas, a MESMA conta do M1, importada dele: o manifesto é comparável com a paridade) e o sha256 do arquivo; sobe o arquivo para `<s3>/<banco>/<AAAAMMDDTHHMMSSZ>/`, confere o tamanho lá (`head-object`), grava o `manifest.json` e SÓ ENTÃO move o ponteiro `<s3>/<banco>/latest.json`: quem lê o ponteiro sempre vê um backup completo. Nada é apagado no S3. O manifesto guarda também a versão do `duckdb` e o nome da máquina: o ponteiro é o do último `subir` de QUALQUER máquina, então só o 64 deve rodá-lo (risco nº 1 do épico: dois servidores vivos). `BACKUP: OK` rc 0 · `DIFERENTE` rc 1 (o S3 guarda outro tamanho) · `NAO-APURADO` rc 3.
- **Recusas (rc 3, nada é publicado):** `.wal` ao lado do arquivo (caso 7); arquivo que não abre (aberto para escrita por outro processo, corrompido), vazio ou sem tabela; arquivo que mudou durante a rodada (o M1 publicou outra réplica: inode, tamanho ou mtime); outra rodada de `subir` na mesma pasta (flock); `aws` que falha ou passa do `--timeout-s3` (o grupo inteiro do `aws` é encerrado, SIGINT primeiro para ele abortar o multipart, SIGKILL se não sair). SIGTERM/SIGINT também saem 3 e apagam o restaurado.
- **`provar`:** recusa se o `--scratch` não tem livre 1,2 x o tamanho do manifesto (ou o `--min-livre-gb` dado); baixa o backup do ponteiro (ou `--instantaneo <carimbo>`) para uma pasta de trabalho dentro de `--scratch`, confere o sha256 contra o manifesto, abre o arquivo `read_only`, refaz a conta de cada tabela e compara com o manifesto (igual, diferente, ausente, sobra); o restaurado é apagado no fim (`--manter` o deixa; a linha `limpeza:` antes do veredito diz se deu certo). `RESTORE: OK` rc 0 · `SLOW` rc 4 (conteúdo certo, passou do RTO de 1800 s) · `DIFERENTE` rc 1 · `NAO-APURADO` rc 3. Só lê o S3. O cabeçalho diz a máquina e a versão do `duckdb` do backup e a versão desta prova: o hash pode mudar entre versões.
- **Custo:** a prova puxa o arquivo inteiro para fora da AWS (US$ 0,09/GB de lista, não conferido na fatura; a saída imprime a conta): ≈ US$ 1,5 por prova de 17 GB. O grill disse «S3 sem egresso»; a prova é a exceção que o plano (M2 e M6) pede. Uma por vez, sem laço.
- **Não verificado:** o `aws` e o S3 reais (a credencial é do 64; o selftest usa um `aws` falso que mapeia o S3 para uma pasta; `s3 cp` de/para `-`, `s3api head-object --query ContentLength --output text` e `AWS_REQUEST_CHECKSUM_CALCULATION=when_required` (do `dolt-s3-backup.sh`) seguem a documentação do aws-cli v2, não foram rodados); o tempo de fotografar e de refazer a conta em 7-17 GB (a busca a ~32 MB/s do `11-restore-prova.md` dá ≈ 9 min para 17 GB: é conta, não medida); o arquivo real (só existe depois da 1ª rodada do M1 no 64). O prefixo `duckdb-local/` é proposta minha, para não se misturar com o export em Parquet do `backup_to_s3.py`, cujo layout não conferi (o repo do property_scrapers não está neste nó). Falta uma regra de ciclo de vida no bucket (expirar carimbos antigos e `AbortIncompleteMultipartUpload`): sem ela o prefixo cresce um arquivo por rodada.
- **Fora desta fatia (pedir ao Mayor):** agendamento (plist e cadência), alerta quando o backup ou a prova falham e a conta de «prova OK N vezes». O M2 só passa (critério do degrau) com um `RESTORE: OK` do arquivo real no 64.

## M5: notebooks do Hex como jobs locais

`scripts/mini64/hex-job-local.py` (bead .13.5; a tabela acima chama esta fatia de .13.6) roda as células de CÓDIGO de um notebook do Hex como job local: todo `duckdb.connect("md:<banco>…")` abre `<pasta da réplica>/<banco>.duckdb` READ_ONLY (o instantâneo do M1), por esse caminho o MotherDuck não é contatado, o token não é usado e escrever no `md:` falha (só o `duckdb.connect` é redirecionado; `ATTACH 'md:…'` é recusado). O projeto no Hex fica intacto (a volta é não agendar o job). Entrada: `.py` de células (`# CELL N — rótulo`) ou `.json` de células da API do Hex.

- **Medido (só texto; `--so-varrer` nos 10 exports de `docs/hex_exports/raw/` do WhatsApp, 1.317 células, 599 de código; o índice deles diz «Last updated: 2026-02-17»):** nesses 10, **0 células tocam o MotherDuck** (nenhum `md:`, token ou `real_estate`) e 0 são SQL; o `duckdb` ali lê arquivos `.duckdb` baixados do Drive (e há uma comparação em memória no Status Summarizado). Pelo que a varredura de TEXTO enxerga, eles não dependem do MotherDuck e não precisam sair do Hex para o MotherDuck sair; a varredura não vê string de conexão montada em pedaços, `ATTACH` escrito em duas linhas nem célula SQL do Hex (não varrida), e os exports são de 17/02/2026: o número vale como «nada achado por texto», não como prova de independência (refeito em 03/12/2026 no mini, com o `hex-job-local.py` já corrigido, mesmos totais: 1.317 células, 599 de código, 0 tocam, 12 `pip`). Não estão nos exports os projetos de depois (o runbook do mapa cita «Create MDS Grouped» e «Iptu Parser» e fala de «a conexão MotherDuck do Hex»): se algum lê o MotherDuck, só um export fresco mostra. Se o Hex deixa de ser ferramenta do Athos é outra decisão (de produto), para depois. Os 10 têm célula com `pip install` (12 no total): o runner a recusa (`pip`, `pip3`, `conda`, `apt`, `brew`), então instale antes e passe `--pular N`.
- **O leitor confirmado** é `scripts/hex_notebook_mega_enrichment.py` do property_scrapers (12 células: a 2 abre `md:real_estate` com o token do Hex; a 3 cita `ops.mega_data_set`, `market.quintoandar`, `market.loft`, `market.anuar_donato`; a 1 instala pacotes).
- **Rodar** (no 64, python da venv do WhatsApp): `$PYV scripts/mini64/hex-job-local.py NOTEBOOK --replica <pasta do M1> [--var GOOGLE_API_KEYS=@ARQ] [--set OUTPUT_FOLDER_ID=<pasta de teste>] [--pular 1] [--tsv ARQ]`. `--set` troca uma constante DEPOIS da célula que a define, e só se ela for TEXTO (bool, número ou lista: NAO-APURADO, a rodada para): rode a 1ª vez com a saída apontada para uma pasta de teste, nunca sobre a de produção. `--var` mascara o valor, cada linha dele e cada pedaço separado por espaço, vírgula, `=`, `:` ou `&` (6+ caracteres) nas mensagens de erro e no `--tsv`; o fim de linha de um `@ARQUIVO` não entra no valor. O `--tsv` é zerado e marcado `# NAO-APURADO` na partida (rodada recusada nunca deixa o arquivo vazio nem o ledger da rodada anterior); `--tsv` e `--replica` relativos resolvem na partida. `--so-varrer` lista, por célula, conexão, ATTACH, token, escrita provável e as tabelas citadas por extenso.
- **Veredito:** última linha `HEXJOB: OK | FALHOU | NAO-APURADO` (rc 0 / 1 / 3; `--so-varrer`: `VARRIDO`). Uma célula com erro é FALHOU; sem instantâneo, instantâneo que existe mas não abre, instantâneo republicado no meio da rodada, recusa engolida pelo notebook, SQL do Hex, `ATTACH 'md:…'`, `pip install` ou código fora das células é NAO-APURADO, nunca OK.
- **Fora desta fatia (a pedir ao Mayor):** o comparador «saída do job = saída do Hex» (o critério do M5; o runner só produz a saída local), o agendamento no 64 com prazo externo, e a lista VIVA dos projetos do Hex que leem o MotherDuck (export fresco com o `hex` autenticado, que só o mini/64 tem, e `--so-varrer` em cada um).
- **NÃO verificado:** nenhum notebook real rodou de ponta a ponta (sem Hex, MotherDuck, Drive nem geopandas neste nó): o parser leu os 10 exports e o `.py` real, o redirecionamento foi provado com DuckDB real em arquivos. O export da API é do rascunho e o schedule do Hex roda a versão PUBLICADA; o Hex ordena as células pelo grafo e o runner pelo documento; variável de INPUT não vem no export (`--var`); SQL ou função que só o serviço do MotherDuck oferece falha na réplica.

## O que não foi verificado

- **Só o 64 mede:** tamanho real por tabela (o «17 GB» é a cifra do grill; o backup local antigo tinha 7,5 GB sem 3 tabelas grandes), consumo e consultas no MotherDuck (`motherduck_usage_sampler.py`, `com.urblink.motherduck-cost-daily`), plists ao vivo, versão do `duckdb` e do Python lá, duração de cada escrita, clone APFS do instantâneo.
- A medição é de TEXTO: não prova que o código roda, nem que um arquivo citado está em uso; `md:` sem aspas (shell, `.env`) nunca conta como conexão (só entra, como token ou menção, se o arquivo trouxer `motherduck_token` ou a palavra); string montada em pedaços e `md:` entre aspas dentro de docstring mudam o número. Serve para dimensionar e para a catraca, não como prova.
- O experimento de travas vale para duckdb 1.4.4 no Linux; repita no 64 se a versão ou o sistema de arquivos diferirem.
- Não conferi quem lê o `ops.mega_data_set` além do registro de `lib/mds_consumers.d/`, nem a duração da janela entre o `CHECKPOINT` e a publicação do instantâneo.

## Como repetir

```bash
# um checkout limpo por rig (o scanner pula repo aninhado, link e binário e os conta no cabeçalho)
python3 scripts/mini64/motherduck-inventario.py --raiz wa=<checkout WA> --raiz ps=<checkout PS> --raiz cidade=<cidade> --tsv /tmp/md.tsv
python3 scripts/mini64/motherduck-inventario.py --raiz wa=<checkout WA> --teto-conexao <N>   # catraca: rc 1 se a conexão viva passar de N; rc 3 = NÃO APURADO
bash scripts/mini64/motherduck-inventario.selftest.sh                                         # o teste do scanner (árvore de mentira)
```

Experimento de travas (python do venv que tem o duckdb; só escreve num diretório temporário):

```python
import os, shutil, subprocess, sys, tempfile, duckdb
d = tempfile.mkdtemp(); db = os.path.join(d, "a.duckdb")
def filho(cod): r = subprocess.run([sys.executable, "-I", "-c", cod], capture_output=True, text=True); return "FALHOU (Could not set lock)" if "Could not set lock" in r.stderr else (r.stdout or r.stderr).strip()[-60:]
w = duckdb.connect(db); w.execute("create table t as select range i from range(1000)")
print(1, filho(f"import duckdb; duckdb.connect({db!r})")); print(2, filho(f"import duckdb; duckdb.connect({db!r}, read_only=True)")); w.close()
r1 = subprocess.Popen([sys.executable, "-I", "-c", f"import duckdb,time; c=duckdb.connect({db!r}, read_only=True); print('ok', flush=True); time.sleep(5)"], stdout=subprocess.PIPE, text=True); r1.stdout.readline()
print(3, filho(f"import duckdb; print(duckdb.connect({db!r}, read_only=True).execute('select count(*) from t').fetchone())")); print(4, filho(f"import duckdb; duckdb.connect({db!r})")); r1.wait()
w = duckdb.connect(db); w.execute("set checkpoint_threshold='1GB'"); w.execute("insert into t select range+100000 from range(5000)")
shutil.copy(db, d + "/cru.duckdb"); print("5a", filho(f"import duckdb; print(duckdb.connect({d + '/cru.duckdb'!r}, read_only=True).execute('select count(*) from t').fetchone())"))
w.execute("checkpoint"); shutil.copy(db, d + "/cp.duckdb"); print("5b", filho(f"import duckdb; print(duckdb.connect({d + '/cp.duckdb'!r}, read_only=True).execute('select count(*) from t').fetchone())"))
import threading; erros = []
def escreve(k):
    try: c = w.cursor(); [c.execute("insert into t values (?)", [10**7 + k * 100 + j]) for j in range(20)]
    except Exception as e: erros.append(str(e)[:80])
ts = [threading.Thread(target=escreve, args=(k,)) for k in range(4)]; [t.start() for t in ts]; [t.join() for t in ts]
print(6, "erros:", len(erros), "linhas:", w.execute("select count(*) from t").fetchone()[0])
os.makedirs(d + "/par"); shutil.copy(db, d + "/par/a.duckdb"); shutil.copy(db + ".wal", d + "/par/a.duckdb.wal")   # o escritor segue aberto: as 80 linhas do caso 6 estão só no .wal
print(7, filho(f"import duckdb; print(duckdb.connect({d + '/par/a.duckdb'!r}, read_only=True).execute('select count(*) from t').fetchone())"))
w.close(); shutil.rmtree(d)
```
