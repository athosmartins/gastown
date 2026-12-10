# Mini 64 · fatia 9-F1: testes noturnos do WA no 64 · runbook

## Contents

• Estado desta entrega · Onde roda o pytest: mini 16 (ga-c5qhbcz) · Coleta rápida: por que os 12 lotes de 03/12 e 04/12 não rodaram (ga-svly3kb.2.4) · Como funciona · O que cada lote prova · Operação · Aceite e o que medir na 1ª noite · Decisões e limites

Programa ga-ke5w2ie, bead ga-ke5w2ie.23 (obra F1 do `09-hetzner.md`). A suíte cheia do WA em lotes, sem rede e com teto de memória, que só rodava no nó Hetzner, passa a rodar no 64 às 02:00 (cron `0 5 * * *`, em UTC) e a order `hetzner-wa-suite-newfail` passa a ler o resultado dela. Bloqueia o cancelamento do Hetzner (16/12); ensaio em 09/12; aceite: 3 noites COMPLETO.

## Estado desta entrega

- **Provado em mundo falso, no nó Linux**: `scripts/mini64/testes-noturnos.selftest.sh` roda o driver, o `hetzner-nightly-tests.sh` REAL e o pytest + xdist de verdade, com `sandbox-exec`, `memory_pressure` e `sysctl` de mentira, em bash 5.2 e no 3.2.57 (o `/bin/bash` do macOS); `hetzner-ballast-newfail.selftest.sh` ganhou o grupo `[local]`. Mutantes: ver o comentário de entrega na bead.
- **NÃO rodado num Mac**: o formato real de `memory_pressure` e `ps`, o `sandbox-exec` de verdade, a velocidade e o pico de memória. Por isso toda dúvida termina INERTE com o motivo no relatório (nunca num número padrão), e a 1ª noite real é a prova que falta.
- **Não mudou**: `hetzner-nightly-tests.sh` (o selftest dele não está no espelho do nó: alterá-lo seria às cegas). O que era do nó vira ambiente no driver.
- **Onde vale**: a troca do `exec` das duas orders vale no host que carregar o pack depois do merge (o gate o faz sozinho; quando o pack passa a rodar no 64 é calendário do Mayor). (Atualizado em ga-c5qhbcz: o 16 passou a ser o nó do PYTEST dos lotes, com reserva própria de 2,5 GiB; o que segue vale para o runner LOCAL, isto é, para quem rodar o orquestrador inteiro num 16 sem o wrapper.) No mini de 16 GiB o runner local nasce INERTE por construção (a reserva de 16 GiB não deixa sobrar um worker: `GTN-CAP: inerte memoria-insuficiente`, e-mail ao Mayor toda noite), o nightly do nó deixa de ser disparado por esta order e o `--local` não acha arquivo (nada confirmado, rc 0): sem bateria noturna nem regressão confirmada até o corte. Voltar atrás: «Voltar atrás» abaixo.

## Onde roda o pytest: mini 16 (ga-c5qhbcz)

Relatório de 12/10: nó «mini64», 8 workers, MemoryMax 16G, carga do 64 em 110–130 de madrugada, 11 de 13 lotes estouraram prazo ou orçamento. O 64 carrega a produção; o mini 16 está ocioso à noite. Desde esta bead, **por padrão só o pytest de cada lote vai para o 16**; o orquestrador (driver + `hetzner-nightly-tests.sh`: lotes, orçamento, relatório, comparação, confirmadas, estado em `.gc/mini64-noturnos`) continua no 64.

- **Como**: o driver põe `HZN_RUN=scripts/mini64/testes-noturnos-run-m16.py`. Por lote ele (1) confere por ssh disco livre (≥ 6 GiB), a trava de uso e a venv do WA no 16; (2) `rsync --delete` da árvore do lote e de um pacote do runner (`testes-noturnos-run.py`, `gtn_fastcollect.py`, `gtn_stable_ids.py`, `quality-gate-guard.sh`) para `~/.cache/m64n-m16` do 16; (3) roda lá o **runner de verdade** (Seatbelt do gate, vigia de RSS, canário). As linhas `GTN-ISO`/`GTN-CAP` vêm só do runner que rodou no 16; o wrapper nunca as escreve, então ssh/rsync quebrado = o lote «não rodou» (rc 95 espera, 98 não rodou, 124 prazo), nunca um «sem-prova» que parece resultado.
- **Memória do 16**: mesma conta do runner, com valores do 16 (reserva 2,5 GiB, teto 10 GiB, base 2 GiB, 1,2 GiB por worker, no máximo 6 workers, 2 núcleos de folga; ajuste por `T64M16_*`, ver o cabeçalho do wrapper). O livre é lido a cada lote, então o nº de workers segue o que o 16 tem de verdade àquela hora; a reinicialização das 23:00 (`com.gascity.nightly-reboot`) deixa a memória limpa às 02:00.
- **Voltar ao 64** (sem deploy): `touch ~/gt/.gascity-gastown-hq/.gc/testes-noturnos-local.on` (qualquer coisa que exista, inclusive elo solto); apague para voltar ao 16. O driver diz na 1ª linha da saída em qual nó os lotes rodam. **Não há fallback automático**: com o 16 fora do ar os lotes ficam «não rodou» e o revezamento do nightly leva os arquivos para a noite seguinte; um fallback silencioso reabriria o problema (carga no 64).
- **Medido no 16 em 10/12** (de dia, 38–45% de memória livre, 1 worker): lote de 46 arquivos esparsos da árvore real = 1661 testes em 69 s (≈ 24 testes/s por worker, coleta incluída; pico de RSS do grupo 562M de um teto de 3665M, então base 2 GiB + 1,2 GiB por worker é folgado). Por que reserva 2,5 GiB e não 4: com 4 GiB o 16 ficava INERTE abaixo de ~45% de memória livre (medido: 41% = INERTE; de dia ele fica entre 38% e 45%), o que derrubaria os 13 lotes; com 2,5 GiB dá 1 worker a partir de ~35%; `rsync` da árvore de 249 MB: 92 s na 1ª vez, 10–24 s por lote nas seguintes (≈ 2–5 min nos 13 lotes). as 3 falhas e 12 erros desse lote têm causa de isolamento (`unable to open database file`, `PermissionError: Operation not permitted`, download de extensão do duckdb sem rede); não foram comparados com o 64.
- **O que NÃO está provado**: que os 13 lotes cabem na janela de ~13200 s. O 103.429 testes da suíte a ≈ 24 testes/s por worker seriam ~72 min com 1 worker, mas a amostra tem poucos testes lentos (e2e, browser). Só a 1ª noite real mostra; o relatório lista os lotes que não rodaram e o revezamento começa a próxima noite por eles. Conferir na 1ª noite: a linha `lotes no mini16` no início da saída, `GTN-CAP ... workers=N` e `memory_pressure` de cada lote, e a carga do 64 durante a madrugada (deve cair).
- **Prova offline**: `scripts/mini64/testes-noturnos-run-m16.selftest.sh` (39 casos: contrato, preflight com 3 tentativas de ssh, rsync, passagem do rc, quoting de 600 arquivos, trava, queda de ssh, prazo, SIGTERM, escolha do nó pelo driver; ssh/rsync/venv falsos, 7 mutantes mortos). O teste de prod da bead (`prod-tests/gascity/story-ga-c5qhbcz.sh`) roda um mini-lote de verdade no 16.

## Coleta rápida: por que os 12 lotes de 03/12 e 04/12 não rodaram (ga-svly3kb.2.4)

Nas duas primeiras noites no 64 os 12 lotes estouraram o prazo (rc 124) sem NENHUM teste sair no `.out` e com RAM baixa (`GTN-PEAK: rss_max=1278M`). Não era pytest parado, rede barrada ou o Seatbelt: era a COLETA. O pytest 9 recoleta a pasta-pai de cada arquivo dado na linha de comando (`Session.collect` chama `_collect_one_node(pasta, handle_dupes=False)` no último nível) e, a cada varredura, chama `pytest_ignore_collect` em cada entrada. Um lote tem ~525 arquivos, todos sob `tests/` (~6000 entradas), e cada worker do xdist coleta o lote INTEIRO antes de o 1º teste rodar: ~3 milhões de chamadas por worker. Medido à mão em 04/12 (coleta de 100 arquivos do lote 01: 21 CPU-s antes, 6 depois, os mesmos 1241 testes; o lote 01 inteiro, 525 arquivos: 39 CPU-s com a correção, e sem ela a coleta nem acabou em 16 min de relógio). Com o mini a load 60-90, meus processos de teste (nice 15) recebiam 5-17% de um núcleo; o do driver é `nice -n 10`, que não medi, mas a conta é a mesma: a coleta sem a correção, extrapolada (não medida até o fim) para ≥130 CPU-s por worker × 8 workers a 5-15% de núcleo, passa de 3600 s.

- **Correção**: `scripts/mini64/gtn_fastcollect.py`, carregado pelo driver com `-p gtn_fastcollect`, faz o pytest reaproveitar o cache de coleta para coletor de PASTA (arquivo dado duas vezes continua duplicando). Medido: 12880 → 322 chamadas de `pytest_ignore_collect` na árvore sintética de `gtn-fastcollect.selftest.sh` (a repro travada deste bug); mesmos 1241 testes no lote de 100 arquivos.
- **Como saber se valeu, de olho no `.out` de cada lote**: a linha `GTN-COLLECT: ativo` no resumo do pytest. `GTN-COLLECT: inerte: <motivo>` (pytest de outra versão) ou `GTN-RUN: AVISO: sem o plugin` quer dizer coleta lenta de novo: o lote roda, mas pode estourar o prazo. Com o pytest atualizado, rode `gtn-fastcollect-unit.selftest.sh` e `gtn-fastcollect.selftest.sh`.
- **Se o lote ainda estourar mesmo com a coleta rápida**: o gargalo passa a ser CPU disputada (o driver põe `nice -n 10`; `GTN-PEAK` e o ritmo `s por def test_` do relatório dizem o quanto). Aí a conversa é lotes menores ou `nice` menor, medida em cima de uma noite real, não um chute.

## Como funciona

```
order hetzner-nightly-tests (05:00Z) → mini64/testes-noturnos.sh → hetzner-nightly-tests.sh (o MESMO) → por lote: mini64/testes-noturnos-run.py
order hetzner-wa-suite-newfail (30 min) → hetzner-ballast-newfail.py --local ← .gc/mini64-noturnos/.gc/wa-suite.confirmed ← mini64/testes-noturnos-confirma.py (noite COMPLETA)
```

- O driver troca por ambiente o que era do nó: `HZN_RUN` (o lote local), `HZN_SSH=true` (o deploy ao nó vira no-op), filtro do rsync vazio e scanner de PII nulo (o 64 é a casa do dado, o 16 também é «máquina do Athos» e pode ler dado (papeis-das-maquinas, regra 1, ga-ke5w2ie.8): o filtro e o scanner existem para o que sai para o Hetzner, e o lote no 16 não passa por ele; a árvore fica no espelho persistente do 16, em casa; e a rede está barrada: os ~16 arquivos que o nó não recebia passam a rodar), `HZN_LANES=1` e `MBP_CITY` = `$CITY/.gc/mini64-noturnos`.
- **Estado próprio** em `$CITY/.gc/mini64-noturnos/.gc/` (jsonl, relatórios, `last-complete.*`, trava, scratch do nightly): a linha de base da era do nó era do netns Linux e geraria centenas de falsas «novas». A 1ª noite do 64 é «primeira rodada». O scratch de cada lote nasce em `~/.cache/m64n` (caminho curto: soquete unix de teste tem teto de 104 caracteres no macOS e um caminho sob a cidade estoura).
- **Confirmadas** (mesma regra do `wa-suite` do lastro): falha NOVA numa noite COMPLETA que continua na noite COMPLETA seguinte; flake de uma noite só nunca é avisado. A bead rolante, o label `origem:lastro-wa-suite` e o estado `newfail.json` são os de sempre.
- **Só confirma com a comparação da noite «ok»** (campo `compare` da linha do jsonl) e a linha de base avançada nela: o nightly deixa a lista de novas VAZIA também quando a comparação é indisponível (a linha de base ilegível, por exemplo), e vazia aí é «não sei». Nesse caso o driver sai 3 com `WARN: as regressões confirmadas NÃO foram atualizadas: <motivo>` e não anda nada; a noite seguinte recalcula, mas as falhas novas daquela noite podem já estar na linha de base e não serão avisadas (o relatório do nightly traz «comparação INDISPONÍVEL»).
- **Uma 2ª rodada no mesmo dia local não confirma nada** (`já foi processada: nada a fazer`, rc 0: o dia é a chave do arquivo). Se ela achar uma falha que a noite COMPLETA do dia não achou, o nightly já a põe na linha de base e ela nunca vira pendente nem confirmada (só o e-mail daquela rodada a lista). Vale também para a rodada à mão feita no mesmo dia local de uma noite automática.
- Mac-only continua fora da rodada, como no nó (mesma suíte, comparável): o perfil do gate é `allow default` (barra rede, escrita fora do scratch e `launchctl`/`osascript`, nada mais) e esses testes tocam o macOS de verdade. Relaxar = `HETZNER_MAC_ONLY_LIST` apontando para uma lista vazia.

## O que cada lote prova

Antes do pytest, sob o perfil Seatbelt do gate (`gate_base_test_sandbox_profile`, lido do `quality-gate-guard.sh` em modo lib-only: nada de perfil copiado que envelheça):

1. escrita dentro do scratch passa e fora é barrada; 2. connect TCP/UDP a IPs externos falha por EPERM/EACCES (conectou ou recusou = `GTN-ISO: nao-isolado`, a noite vira FALHOU «VAZAMENTO MEDIDO»; falhou por outro errno = `inerte`); 3. o vigia de memória MATA um filho que passa do teto (prova a cada lote). Falhou qualquer uma: o pytest NÃO roda.

Memória: livre = `memory_pressure` (% livre) × `hw.memsize`; teto = min(livre − reserva 16 GiB, 16 GiB); workers = min((teto − base 2 GiB) / 1,2 GiB, 8, núcleos − 4). O vigia soma o RSS do grupo do pytest a cada 1 s e o mata acima do teto (rc 137). A linha `GTN-CAP: MemoryMax=… MemorySwapMax=0` usa os NOMES de campo que o nightly exige: aqui o teto é só de RSS (não do kernel) e o swap do sistema NÃO é limitado (o macOS não limita swap por processo). O pico sai em `GTN-PEAK:` (arquivo `<dia>.bNN.out`).

## Operação

```bash
cd ~/gt/.gascity-gastown-hq
bash scripts/mini64/testes-noturnos.sh                          # a noite inteira, à mão (vale a trava e o relógio de 08:45Z)
tail -3 .gc/mini64-noturnos/.gc/logs/hetzner-nightly.jsonl      # um veredito por noite
less .gc/mini64-noturnos/.gc/logs/hetzner-nightly/$(date +%F).md   # o relatório (também vai por e-mail ao Mayor)
jq '{items,pending}' .gc/mini64-noturnos/.gc/wa-suite.confirmed # confirmadas e a espera da 2ª noite
touch .gc/mini64-testes-noturnos.off                            # desliga sem deploy (a noite sai PULADO, sem linha no jsonl nem e-mail: o único rastro é a saída da order); apague para religar
```

Voltar atrás: reverter as duas linhas `exec` das orders devolve a noite ao nó enquanto ele existir; o estado do 64 fica onde está. Só mover os lotes de máquina não precisa disso: a chave `.gc/testes-noturnos-local.on` (seção «Onde roda o pytest») devolve os lotes ao 64 sem deploy.

## Aceite e o que medir na 1ª noite

Aceite do Mayor: 3 noites COMPLETO e escrita fora do scratch = 0 (o perfil barra por construção e o canário prova a cada lote; as tentativas barradas devem aparecer no log do Sandbox, por exemplo `log show --predicate 'eventMessage CONTAINS "deny(1) file-write"' --last 4h`: sintaxe não conferida aqui). A medir, nesta ordem:

1. **INERTE `memoria-ilegivel`**: o formato real de `memory_pressure` difere do que `resources()` espera (`System-wide memory free percentage: NN%`). Cole a saída real em `T64_MEMORY_PRESSURE` no selftest e ajuste o regex.
2. **`GTN-PEAK`** de cada lote: recalibrar `T64_BASE_MB`/`T64_PERWORKER_MB` (hoje os do nó, ga-84gkpab; o macOS conta RSS diferente).
3. **Cabe na janela?** o relatório diz o ritmo (`s por def test_`) e o orçamento de 13 200 s.
4. **Falhas «novas» da 2ª noite**: poucas. Centenas = o perfil Seatbelt reprova algo que o netns do nó deixava passar (socket local, por exemplo: o perfil nega `network*` inteiro, sem exceção para o loopback).
5. **DNS**: o canário prova que conectar a IP externo está barrado, não que resolver nome esteja; se interessar, medir com um teste que chame `getaddrinfo` sob o perfil.

## Decisões e limites

- Decisões técnicas minhas (registradas na bead): mac-only fora; arquivos retidos pelo nó rodam; linha de base própria; chave `.off`; 1 pista (a CPU do 64 é de todos: `nice -n 10`; não usei `taskpolicy -b` porque a QoS de fundo tende a confinar ao E-core no Apple Silicon, o que não medi).
- O que o perfil não barra, ou não provei que barra: DNS e `defaults write` (cfprefsd) podem escapar (não medi), sinais para processos do mesmo usuário passam, e a leitura do dado de produção é permitida (só as pastas do `$HOME` protegidas pelo TCC são negadas). Teste que só reprova sob o perfil entra na linha de base da 1ª noite.
- Quando a fatia .9 (`fix/ga-ke5w2ie.9-hetzner-casa-nova`) entrar: trocar `F1` por `ga-ke5w2ie.23` na coluna `bead` de `hetzner-casa-nova.tsv`.
