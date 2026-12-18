# Mini 64: sair do MotherDuck · runbook (fatia 1: inventário medido e plano)

## Contents

• Veredito · O que foi medido · Como o código fala com o MotherDuck hoje · O que o DuckDB local muda (medido) · Quem escreve, o Hex e o backup · Plano em degraus · M1: réplica local e paridade · M2: backup no S3 e restore de prova · M3: leitores · M4: escritores em fila única · M5: notebooks do Hex como jobs locais · O que não foi verificado · Como repetir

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

## M3: leitores

**Estado (18/12):** a chave existe na main do WA e nenhum arquivo versionado a liga; leitores migrados nas fatias .13.3.1 a .13.3.4 e, no 2º lote de scripts (ga-ke5w2ie.13.3.7), mais 13 scripts; teto da catraca **66** (67 no merge do 2º lote, 66 depois da fatia .13.4; a main do WA `2681400768` media 84 antes do 2º lote); não há réplica real conhecida (o M1 ainda não rodou contra o MotherDuck). A idade da réplica passou a ser conferida pelo código (ga-bsilyuz, `643459781d` na main do WA): réplica mais velha que `MD_READ_MAX_AGE_SECONDS` (padrão 48 h) dá `MdReplicaIndisponivel`; o marcador de publicação e o agendamento do M1 seguem em aberto. **Não ligue em produção** antes de fechar o que resta do 1º item de «Fora desta fatia».

`lib/db.py::connect_md_read()` do WhatsApp (bead .13.3, na main do WA como `0c4fce812f` desde 03/12; a tabela de degraus acima chama esta fatia de .13.4 e o `bd` numerou uma a menos: .13.3, com seis filhas, uma por pasta, mais este runbook) é a chave local de LEITURA. Desligada (padrão) é o MotherDuck de sempre; ligada com `MD_READ_LOCAL_DIR=<pasta do M1>`, cada chamada abre uma instância DuckDB em memória, faz `ATTACH '<pasta>/<MD_DATABASE>.duckdb' AS "<banco>" (READ_ONLY)` e `USE`: `ops.x` e `real_estate.ops.x` resolvem como no `md:`, e quem abre fecha. Migrados: `lib/terreno_declividade.py` e `lib/estudo_isca/dados.py`. `get_md_conn()` (conexão em cache por thread, a que lê `MD_TEST_LOCAL` em teste), os escritores e tudo que ainda abre `md:` por conta própria **ignoram a chave** e seguem no MotherDuck.

- **Contrato** (lido na main do WA, `6b8d9c4c3f`, e executado com o `lib/db.py` REAL contra um fixture local: duckdb 1.4.4, sem token nem rede, 25 verificações): a variável é lida a CADA chamada (um job do launchd só a muda ao recarregar o plist); vazia ou só com espaços = desligada; o caminho vale como veio e o relativo resolve contra o cwd do PROCESSO (o de um job do launchd é o `WorkingDirectory` do plist, ou `/` sem ele: use caminho absoluto); o arquivo é `<pasta>/<MD_DATABASE>.duckdb` (`MD_DATABASE`, padrão `real_estate`). Pasta ou arquivo ausente, arquivo de 0 bytes, arquivo que não é DuckDB ou travado por um escritor = `MdReplicaIndisponivel` (um `RuntimeError`), nunca «sem dado» e nunca cai calada no MotherDuck: `terreno_declividade` repassa o `RuntimeError`; o estudo isca o converte em `DadosIndisponiveis`. Só a réplica é imposta como `READ_ONLY`: com a chave desligada a conexão é um `duckdb.connect("md:…")` comum.
- **Idade máxima** (ga-bsilyuz, lido em `lib/db.py` da main do WA `643459781d`; o código não foi executado ao escrever esta linha): `connect_md_read()`, `attach_md_read()` e `get_md_read_conn()` conferem o mtime da réplica ANTES de abrir, a cada chamada (em `get_md_read_conn()` antes do cache: com o M1 parado o arquivo não muda, só o relógio anda). `MD_READ_MAX_AGE_SECONDS` ausente, vazia ou só com espaços = **48 h** (172800 s); número finito maior que zero = esse valor; qualquer outro («abc», `0`, negativo, `nan`, `inf`) levanta `MdReplicaIndisponivel` e NÃO volta ao padrão calado. Réplica mais velha que o valor, ou com data mais de 60 s à frente do relógio (a idade não dá para saber), também dá `MdReplicaIndisponivel`, nunca o MotherDuck no lugar. A conferência só vale com a chave ligada; desligada, nada muda.
- **Por que `ATTACH` e não `duckdb.connect(caminho)`:** o M1 publica por `os.replace` (inode novo a cada rodada) e o cache de instâncias do DuckDB é por caminho: com outra conexão do processo aberta, `duckdb.connect(caminho, read_only=True)` devolve a publicação VELHA (medido: a nova tinha 7 linhas e ele ainda devolvia as 5 da velha; o `ATTACH` via 7). Cada `connect_md_read()` pega o inode atual; quem já estava aberto segue no antigo, que só sai do disco quando a última conexão fecha: conexão esquecida (o `gerar_tudo` do estudo isca não fecha a sua, achado baixo da revisão) segura os GB do arquivo velho.
- **Chave desligada e token:** `MOTHERDUCK_TOKEN` do ambiente ou o cofre pelo caminho absoluto `/Users/athos/.local/bin/secret motherduck-token` (10 s; falha vira vazio); sem token, `ValueError`. A 1ª fatia mudou isto para os dois leitores migrados: antes chamavam `secret` pelo PATH, agora não; onde o `secret` só existe no PATH e `MOTHERDUCK_TOKEN` não está no ambiente, a chave desligada levanta em vez de ler (alto, como o `get_md_conn()` já fazia).
- **Antes de ligar um consumidor, os quatro:** (1) **réplica pronta e local:** M1 com `REPLICA: IGUAL` na última rodada de cada um de 3 dias seguidos, e a pasta no disco da máquina onde o processo roda (a réplica nasce no 64: noutra máquina a pasta não existe e a chave só dá `MdReplicaIndisponivel`); (2) **as tabelas dele existem na réplica:** o M1 lista só `BASE TABLE` e as copia por `CREATE TABLE AS`, então view, sequência e macro da nuvem NÃO vão e **o `IGUAL` do M1 não as vê: a view nem entra na lista**; a consulta que depende delas falha alto no 1º uso com a chave ligada (`CatalogException`). Rode a consulta abaixo nos dois lados, numa conexão de `connect_md_read()` (chave desligada = nuvem, precisa de token; ligada = réplica), trocando a lista pelas tabelas do consumidor: esperado `BASE TABLE` em toda linha; linha que falta do lado da réplica é tabela ausente; (3) **idade aceita fixada:** o processo a confere sozinho (`MD_READ_MAX_AGE_SECONDS`, padrão 48 h, ver «Idade máxima»); fixe no plist do job o valor que o consumidor aceita («Defasagem por consumidor», abaixo) ou registre que aceita as 48 h do padrão; (4) **saída igual por 3 dias**. Os dois últimos estão abaixo.

```sql
-- linha a menos → a tabela não existe nesse lado (vazio = nenhuma existe; NÃO é «tudo certo»); falhou → NÃO SEI: não ligue
SELECT table_schema || '.' || table_name AS tabela, table_type
FROM information_schema.tables
WHERE table_catalog = current_database()
  AND (table_schema, table_name) IN (('ops','mega_data_set'), ('ops','mega_data_set_grouped'), ('pbh','zoneamento'), ('pbh','ade_areas'), ('pesquisa_mercado','empreendimentos_unified_summary'), ('pesquisa_mercado','empreendimentos_unified_detailed'), ('pbh','valor_m2_zonas'), ('pbh','bairro_popular'), ('pf','cpf_consolidado'), ('pessoas_empresas','monitoramento_cpf'))
ORDER BY 1;
```

- **Ligar e voltar, por processo (launchd):** a chave é do PROCESSO: no plist do job que roda o leitor (só dele), em `EnvironmentVariables`, `MD_READ_LOCAL_DIR` = caminho ABSOLUTO da pasta do M1 (um wrapper que lança o python precisa exportá-la; o plist ao vivo só o 64 mostra). Prove que a pasta abre com o MESMO valor que vai no plist (o shell de quem opera não é o ambiente do launchd: que a chave chega ao job é a prova do próximo item) e só então recarregue o job, só ele:

```bash
cd ~/gt/whatsapp_automation   # a raiz do checkout do WhatsApp: o `lib` é importado dela
# vazio → n/a (imprime o catálogo); falhou → traceback com MdReplicaIndisponivel e o caminho: a réplica NÃO serve, não ligue
MD_READ_LOCAL_DIR=<pasta do M1> venv/bin/python -c "from lib.db import connect_md_read as c; con = c(); print(con.execute('select current_database()').fetchone()[0]); con.close()"   # esperado: real_estate
launchctl bootout gui/$(id -u)/<label> 2>/dev/null
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<label>.plist
launchctl print gui/$(id -u)/<label> | grep -E 'state|runs|last exit'
```

- **A chave chegou ao job?** O pior modo de falha deste desenho é calado: nome da variável errado, plist errado ou wrapper que não a exporta deixam o job no MotherDuck SEM erro, e quem ligou acredita que lê a réplica. A prova que falha se a chave não chegou (só em job offline, que pode errar uma vez): na 1ª recarga aponte `MD_READ_LOCAL_DIR` para uma pasta VAZIA; o log do job tem de mostrar `MdReplicaIndisponivel` citando essa pasta; se o job rodou normal, a chave não chegou: não prossiga. Depois ponha a pasta do M1 e recarregue de novo.
- **Voltar:** tire a chave do plist (ou deixe-a vazia: vazia é desligada) e repita `bootout`/`bootstrap`: nenhum dado se move e a chamada seguinte já vai ao MotherDuck. O 1º `MdReplicaIndisponivel` num job com a chave de verdade ligada é motivo de voltar; confira a pasta que a mensagem cita e se ela fala de idade («acima da máxima», «o M1 parou de publicar?»): nesse caso o M1 não publicou dentro de `MD_READ_MAX_AGE_SECONDS`, e a prova de 3 dias do M1 é a que falhou, não a chave.
- **Paridade de 3 dias, por consumidor** (critério do degrau: «painel igual por 3 dias»; não é a do M1, que prova a CÓPIA): logo depois da rodada diária do M1 (`REPLICA: IGUAL`), com uma amostra FIXA de entradas reais, a mesma nos 3 dias, rode a leitura do consumidor nos dois modos no mesmo processo e compare o retorno. Comparar logo depois do M1 separa os dois defeitos: a nuvem ainda não andou, então diferença ali é de CONSULTA (função, macro, view ou fuso que o DuckDB local resolve diferente do MotherDuck), não de defasagem. Para o estudo isca compare o que `poligono`, `lancamentos` (com o mesmo `hoje`), `zoneamento` e `restricoes` devolvem para a conexão de `_md()` nos dois modos, e NÃO rode `gerar_tudo` duas vezes só para isso: ele chama o Overpass e o Street View. Anexe na bead o log do M1 e a saída da comparação de cada dia.

```python
# no 64, na raiz do checkout do WhatsApp, python da venv; LOTKEYS = a MESMA amostra de lotes reais nos 3 dias
import os
from lib.terreno_declividade import declividade_do_motherduck as ler
LOTKEYS = ["<zona><quarteirão><lote>", "..."]   # ex.: "001002003" = zona 001 + quarteirão 002 + lote 003 (3 dígitos cada, às vezes com uma letra)
# vazio → {} (a amostra não tem linha: não prova nada); falhou → levanta uma exceção e o script para: NAO-APURADO, nunca «igual»
os.environ.pop("MD_READ_LOCAL_DIR", None);          nuvem = ler(LOTKEYS)
os.environ["MD_READ_LOCAL_DIR"] = "<pasta do M1>";  replica = ler(LOTKEYS)
print("IGUAL" if nuvem and nuvem == replica else "DIFERENTE ou VAZIO (não prova nada)")
```

- **Defasagem por consumidor** (critério do degrau: «defasagem medida e aceita»): a idade do que o consumidor lê é a idade do arquivo da réplica MAIS a duração da rodada do M1 (ele copia tabela por tabela e só publica no fim: uma tabela copiada no começo de uma rodada longa é mais velha que o arquivo; a linha `réplica: N bytes · rodada de X s` da saída diz quanto), mais o atraso que a nuvem já tem sobre a fonte (escritores: o `motherduck_sync_daemon`, que reage a arquivos do Drive, e o `sync_to_motherduck.py` do property_scrapers, diário; o ciclo real de cada tabela não foi medido). O M1 não está agendado: hoje a idade é «quando alguém o rodou à mão». O que o código confere é só a idade do ARQUIVO (o mtime da publicação, ver «Idade máxima»): réplica acima de `MD_READ_MAX_AGE_SECONDS` não é lida, mas abaixo do limite o consumidor lê a idade do arquivo SOMADA à duração da rodada e ao atraso da nuvem, e isso o limite não mede.

| consumidor (WA) | lê | quando roda | o que a réplica velha faz com ele | defasagem aceita |
|---|---|---|---|---|
| `lib/terreno_declividade.py` | `ops.mega_data_set_grouped` (DECLIVIDADE, DESNIVEL) | na materialização (offline), nunca no clique do usuário | lote que entrou depois da publicação não tem linha: sai «sem informação», o mesmo caminho do lote sem dado, sem erro; consulta que falha levanta; réplica acima da idade máxima nem abre (`MdReplicaIndisponivel`, repassado como `RuntimeError`) | a fixar ao ligar; sem valor fixado vale o padrão de 48 h do código |
| `lib/estudo_isca/dados.py` | `ops.mega_data_set`, `ops.mega_data_set_grouped`, `pbh.zoneamento`, `pbh.ade_areas`, `pesquisa_mercado.empreendimentos_unified_summary` | por estudo (`gerar_tudo`, tudo ou nada) | lançamentos só entram com R$/m² medido nos últimos 183 dias (6 meses): réplica velha (dentro da idade máxima) tira os mais novos do mapa SEM erro e só levanta `DadosIndisponiveis` se não sobrar nenhum; réplica acima da idade máxima levanta `MdReplicaIndisponivel`, que o estudo isca converte em `DadosIndisponiveis`; `layers.json` grava só `gerado_em` (a data de hoje), não a idade da réplica | a fixar ao ligar; sem valor fixado vale o padrão de 48 h do código |

- **Regra para fixar o valor** (proposta minha, a validar pelo Mayor ao ligar cada consumidor): não adianta exigir réplica mais fresca que a própria fonte da tabela; e a idade máxima tem de ser CONFERIDA pelo processo, não por quem lembrar: sem isso a defasagem é um terceiro estado («não sei quão velha») que o consumidor lê como dado novo, e o estudo isca mostra o custo (o erro só vem quando nenhum lançamento sobra; antes disso o mapa sai sem os novos e sem aviso). A conferência existe desde ga-bsilyuz (ver «Idade máxima»); o que continua a decidir ao ligar cada consumidor é o VALOR: o padrão de 48 h só cobre «uma rodada diária do M1 perdida», e um consumidor que não aceita isso fixa `MD_READ_MAX_AGE_SECONDS` menor no plist do job.
- **Ler a idade hoje** (único sinal: depois de uma rodada do M1 real contra um arquivo local, a pasta tem só `<banco>.duckdb` e um `.motherduck-replica.lock` vazio, nenhum marcador; o mtime é o do fim da rodada, a ~50 ms do fim do processo nesse ensaio; é esse mtime que o `lib/db.py` confere contra `MD_READ_MAX_AGE_SECONDS`, então o comando abaixo mostra a mesma idade que o código vê, útil para saber quanta folga falta antes de a réplica deixar de abrir):

```bash
# vazio → n/a (imprime um número); falhou (rc ≠ 0: arquivo ausente ou ilegível) → NÃO SEI a idade: trate como réplica indisponível, nunca como «recente»
python3 -I -c "import os,sys,time; print(int(time.time()-os.stat(sys.argv[1]).st_mtime))" <pasta do M1>/real_estate.duckdb   # segundos desde o fim da rodada que a publicou (86400 = 1 dia)
```

- **Verificador que FICA no MotherDuck (marcador, ga-ke5w2ie.13.3.7.1):** arquivo que confere o ESTADO ATUAL da nuvem (a réplica daria «ok» sobre dado velho) leva, numa linha própria de comentário, `md-inventario: nuvem-por-desenho — <razão de 20+ caracteres>`; o scanner o tira da conta de conexão viva e o lista à parte (sinal `nuvem` no tsv). Marcador sem razão, ou no fim de uma linha de código, NÃO tira nada da conta e sai como AVISO: a razão é o que o revisor lê para aceitar a exceção. Os 20 caracteres são de texto (espaço repetido, espaço no fim, o `\r` do CRLF e razão só de travessões não contam). Marcador num arquivo que TAMBÉM tem comando de escrita SQL (a regex DML do «escritor provável») não tira nada da conta nem do escritor e sai como AVISO: o arquivo é contado e a regra abaixo vale. O marcador vale pelo arquivo (não pela linha da conexão) e uma linha com cara de comentário dentro de docstring também conta: o controle é o humano que lê a razão. Hoje são 4 do WA (`anuncio_a_mao`, `cadastro_dolt_coverage_cache`, `documentos_unicos_coverage_cache`, `mds_bbox_key_regression_check`). Quem ESCREVE no MotherDuck não usa o marcador: `reparar_cpf_carimbado_sem_resposta.py` fica no MotherDuck (o `--apply` faz UPDATE; o scanner não o vê porque a tabela vem de f-string) e segue contado.
- **Teto da catraca:** `motherduck-inventario.py --raiz wa=<checkout> --teto-conexao N` sai 1 se a conexão `md:` viva passar de N. **Valor vigente: 66**, medido em 18/12 sobre a branch da fatia ga-ke5w2ie.13.4 (em cima da main do WA `23ac05920b`): `--teto-conexao 66` sai rc 0 e `65` sai rc 1; o que saiu da conta foi `scripts/carregar_zonas_valor_m2.py`, 1º escritor na fila (ver «M4»). As leituras anteriores: 67 (2º lote de scripts, ga-ke5w2ie.13.3.7, sobre a main `2681400768`, que media 84) e 86 (03/12, sobre `6b8d9c4c3f`). É só do WA: com `--raiz ps=` junto o total soma o do property_scrapers. O número NÃO está gravado em arquivo nenhum (o WA inteiro não cita o scanner; no HQ só o scanner, o selftest, o README e este runbook o citam): a catraca é manual. Quem abre o PR de cada fatia roda o scanner na main com a fatia dentro, passa o valor medido (a catraca só desce) e troca o **86** acima na mesma mudança. Os 86 são `scripts/` 57 · `daemons/` 13 · `lib/` 10 · `analysis/` 3 · `services/` 1 · `processo_lookup/` 1 · `experiments/` 1; 29 não são escritor provável (entre eles o próprio `lib/db.py`, que fica): é onde o M3 pode descer, e os 57 escritores prováveis são do M4 (o rótulo é teto, então alguns podem ser leitores e sair antes). O teto conta ARQUIVOS com string de conexão própria, não processos: migrar um leitor o tira da conta, mas só a chave ligada o tira do MotherDuck.
- **NÃO verificado:** nenhuma réplica real foi lida nem comparada com a nuvem (só fixtures locais, e a nuvem foi simulada por um arquivo); a conferência de idade (ga-bsilyuz) foi só LIDA no `lib/db.py` da main do WA, não executada aqui, e nenhum mtime de publicação real do 64 foi posto contra ela; o `launchctl` no 64 (o idioma de `bootout`/`bootstrap` é o dos outros runbooks, não foi rodado aqui) e o cwd padrão `/` de um job sem `WorkingDirectory`; o probe e a consulta de tipo rodaram só em DuckDB local 1.4.4 no Linux, não no MotherDuck, e a versão do `duckdb` do 64 não foi conferida; se as cinco tabelas do 1º lote são tabela ou view na nuvem (a revisão da 1ª fatia também não pôde conferir): só o 64 com token responde, e é o item (2) acima.
- **Fora desta fatia (pedir ao Mayor):** (1) **sinal de idade na réplica** (achado MÉDIO da revisão da 1ª fatia, veredito ga-lzqx5uj): a conferência de idade no `connect_md_read` está feita (ga-bsilyuz, `643459781d`: idade máxima `MD_READ_MAX_AGE_SECONDS`, padrão 48 h, `MdReplicaIndisponivel` quando passa), então réplica que parou de ser republicada deixa de ser lida em vez de servir dado velho em silêncio; seguem em aberto o marcador de publicação (hoje o M1 não grava nenhum: o único sinal é o mtime do arquivo) e o agendamento do M1 (sem ele a réplica só se renova «quando alguém rodou à mão» e, passadas as 48 h, o consumidor ligado para de ler); (2) a conta automática dos «3 dias seguidos» (a mesma pedida no M1); (3) as outras filhas, .13.3.1 a .13.3.5: cada uma migra SÓ leitores puros (nunca escritor), com teste que falha na base, desce o teto e confere ANTES de ligar que a consulta roda na réplica.

## M4: escritores em fila única

**Estado (18/12):** a PEÇA existe na main do WA (bead ga-ke5w2ie.13.4) e nenhum arquivo versionado liga a chave; 1 escritor migrado (`scripts/carregar_zonas_valor_m2.py`); teto da catraca **66**. **Não ligue em produção:** não há arquivo-mestre local real nem instantâneo de leitura publicado a partir dele (itens de «Fora desta fatia»).

`lib/db.py::md_escrita()` do WhatsApp é a fila única dos escritores (desenho B, «fila começa como `flock` do arquivo»). Uso: `with md_escrita() as con: ...`. Desligada (padrão) devolve o `get_md_conn()` de sempre, sem fechá-lo ao sair: nada muda. Ligada com `MD_WRITE_LOCAL_DIR=<pasta>`, o arquivo-mestre é `<pasta>/<MD_DATABASE>.duckdb` e cada `with`: (1) toma o `flock` de `<arquivo>.lock`, esperando até `MD_WRITE_LOCK_TIMEOUT_SECONDS` (padrão 300 s); (2) abre o arquivo para escrita; (3) entrega a conexão; (4) ao sair faz `CHECKPOINT`, fecha e solta a vez. O MotherDuck não é tocado, nem como plano B.

- **Por que `flock` e não só o lock do DuckDB:** um processo com o arquivo aberto para escrita bloqueia os outros, mas o DuckDB falha na hora («Could not set lock») em vez de esperar a vez, e vários escritores só convivem dentro de UM processo. O `flock` faz a espera; o `CHECKPOINT` ao sair é o que impede o caso 5a (cópia crua do arquivo sem checkpoint perde linhas: ficam no `.wal`). O `flock` do SO solta sozinho se o processo morrer: não sobra lock preso.
- **O que não se sabe vira erro, nunca banco novo nem MotherDuck:** arquivo-mestre ausente, de 0 bytes ou que não abre (inclusive aberto por um processo FORA da fila), lock que não solta no prazo, prazo ilegível (`abc`, `0`, `-5`, `nan`, `inf`: não vira o padrão calado), uso aninhado no mesmo thread (falha na hora, não espera o prazo contra si mesmo) e `CHECKPOINT` que falha levantam `MdEscritaIndisponivel`. O arquivo-mestre nasce do cutover (cópia do MotherDuck provada pelo M2), NUNCA de uma escrita: um escritor com a pasta errada não cria um banco vazio.
- **Quem já escreve por ela:** `scripts/carregar_zonas_valor_m2.py` (carga em tabela de passagem + promoção, sem mudar a lógica). Com a chave desligada o caminho é o de antes (token do ambiente ou do cofre); sem token a mensagem segue `motherduck-token vazio no vault`; os `✅` só saem depois de o `md_escrita()` sair, porque é a saída que confirma o `CHECKPOINT`.
- **Medido (duckdb 1.4.4, Python 3.14, macOS):** 30 testes novos (24 da fila, 6 do 1º escritor), 28 falham em `origin/main`; 5 processos × 12 escritas simultâneas = 60 linhas distintas, nenhuma perdida nem duplicada; o arquivo cru copiado logo depois do `with` tem todas as linhas e não sobra `.wal`. Um arquivo de 0 bytes é recusado pelo próprio DuckDB 1.4.4 («not a valid DuckDB database file»); a guarda da fila dá a causa na mensagem.
- **Volta:** desligar a chave (apagar `MD_WRITE_LOCAL_DIR` do ambiente do processo) devolve o escritor ao MotherDuck. O arquivo-mestre local, se já recebeu escritas que a nuvem não tem, precisa ser reconciliado ANTES: o M4 só passa com o M2 provado e 1 semana sem escrita perdida (tabela de degraus).
- **NÃO verificado:** nenhuma escrita real foi feita contra um arquivo-mestre de produção; o desempenho do `flock` sob os escritores contínuos (o upsert do `motherduck_sync_daemon` segura a fila por minutos: é o candidato a gargalo que, segundo o desenho, transformaria o `flock` em serviço); `flock` em volume de rede (o arquivo-mestre deve ficar em disco local do 64); o prazo padrão de 300 s não foi calibrado contra a duração real de nenhum escritor.
- **Fora desta fatia (pedir ao Mayor):** (1) o instantâneo de leitura publicado A PARTIR do arquivo-mestre (hoje o M1 copia da nuvem; no desenho B o escritor publica depois do `CHECKPOINT`, no gancho do `motherduck_sync_daemon` e em `lib/mds_consumers.d/`); (2) migrar os demais escritores prováveis (o scanner segue contando 65, inclusive o 1º migrado, que ainda cita `motherduck-token` na mensagem de erro): cada filha migra SÓ escritores, uma pasta por vez, com teste que falha na base, baixa o teto e prova que a escrita cai no arquivo-mestre; (3) o `motherduck_sync_daemon` (6 mil linhas, conexão `md:` própria e longa) merece uma filha só dele; (4) a catraca conta ARQUIVOS com string `md:` própria: o escritor migrado sai da conta de conexão (67 → 66), mas com a chave desligada segue no MotherDuck (pelo `get_md_conn()` do `lib/db.py`, que já está na conta) e segue listado como escritor provável; só a chave ligada o tira da nuvem.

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
