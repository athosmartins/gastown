# Mini 64: runbooks da migração · índice

Runbooks da migração da cidade para o Mac mini M5 Pro 64 GB / 1 TB (programa ga-ke5w2ie, chega na semana de 30/11): UM arquivo por fatia, nomeado `NN-nome.md`, todos com `## Contents`. Este índice é da fatia .1 e cada fatia nova acrescenta aqui a sua linha. Os scripts moram em `scripts/mini64/`. Nada disto roda contra a produção do mini 16 além de leitura; a execução real é na noite D0, pelo Mayor.

## Contents

• Arquivos · Como gerar o inventário · Como ler o inventário · Fatias do programa

## Arquivos

| arquivo | o que é | fatia |
|---|---|---|
| `README.md` | este índice | .1 |
| `01-inventario.md` | o que o Assistente de Migração NÃO leva sozinho (TCC, CLT/python, driver WCH.CN, ssh, LaunchAgents/Daemons, Keychain, contas Claude, Drive...) e o checklist «o que refazer à mão no mini novo». **Gerado** pelo script abaixo, no mini atual; só existe aqui depois da primeira rodada lá | .1 |
| `02-espera-e-camadas.md` | chave de espera (`espera.sh`) e ordem de carga em camadas (`carregar-camada.sh`) | .2 |
| `03-go-nogo.md` | o SIM/NÃO da noite (`go-nogo.sh`) e o prazo 04:30 | .3 |
| `04-aposentar.md` | aposentar o mini 16 sem volta acidental (`aposentar-servidor.sh`) | .4 |
| `05-pre-carga.md` | pré-carga diurna no dia da chegada (01/12): Assistente com rede isolada, espera ligada, permissões e logins, o que é mão do Athos | .5 |
| `06-corte.md` | a noite do corte: aposentar, celulares, delta, camadas, go/no-go, rollback, checklist dos celulares | .6 |
| `11-restore-prova.md` | restore de prova do backup S3 no 64: hq OK em 470 s, WA SLOW em 2373 s (conteúdo confere), achados e como repetir | .11 |
| `13-motherduck.md` | sair do MotherDuck, fatia 1 de 7: 1.012 arquivos citam, 110 têm conexão viva (medido por texto); travas do DuckDB local medidas (escritor aberto bloqueia até leitor; cópia crua sem CHECKPOINT perde linhas); 3 desenhos da fila de escritores; Hex; backup; degraus M0-M6 | .13 |
| `17-mini16-browser.md` | o 16 como casa dos jobs de browser/GUI: estado medido, veredito por job, contrato de entrega por arquivo, canário provado, achados | .17 |
| `../../../scripts/mini64/motherduck-inventario.py` | o scanner da fatia .13: SÓ LEITURA de texto, sai 0 completo / 1 catraca `--teto-conexao` / 3 NÃO APURADO | .13 |
| `../../../scripts/mini64/motherduck-inventario.selftest.sh` | o teste dele (árvore de mentira, sem rede; roda também no bash 3.2) | .13 |
| `../../../scripts/mini64/motherduck-inventario.raros.selftest.sh` | a trava de teste dos achados raros do marcador `nuvem-por-desenho` (marcador + escrita SQL; razão enchida com espaço, CRLF ou travessões) | .13.3.7.1, ga-tof6gc8 |
| `09-f2-hq-selftests.md` | a F2 do `09-hetzner.md`: os selftests do hq no 64, uma rodada por noite em baixa prioridade sob o Seatbelt do gate, e a comparação com o resultado do nó; como instalar, aceitar (3 rodadas) e ler | .9/F2 |
| `../../../scripts/mini64/hq-selftests-64.sh` | o que o launchd chama: heavy-guard, motor sob `taskpolicy -b`, mail ao Mayor quando a rodada não completa; com a bandeira `.gc/hq-selftests-mini16.on` chama o orquestrador do 16 no lugar do motor; `referencia`, `compara` e `perfil` vão direto ao motor | .9/F2, ga-8om9rue |
| `../../../scripts/mini64/hq-selftests-16.py` | a rodada no mini 16, disparada do 64: leva o motor por ssh, prepara o espelho completo da main no 16, lança em segundo plano, consulta e traz o resumo e o histórico para o `results.jsonl` do 64; `coletar` traz o que faltou | ga-8om9rue |
| `../../../scripts/mini64/hq-selftests-64.py` | o motor: perfil Seatbelt idêntico ao do gate, sonda do sandbox, clone local, escalonador com prazo e vazamento por grupo, teto de disco e de memória, linha de base, `referencia` e `compara` | .9/F2 |
| `../../../scripts/mini64/hq-selftests-64.selftest.sh` | o teste dele (sandbox-exec, taskpolicy, gc, ssh, heavy-guard e git de mentira; repositório de mentira; o perfil comparado com a função real do guard) | .9/F2 |
| `../../../scripts/mini64/hq-selftests-64.divergencias.tsv` | as divergências JÁ EXPLICADAS entre o 64 e o nó, que o `compara` lê (começa vazia) | .9/F2 |
| `../../../scripts/com.gascity.hq-selftests-mini64.plist` | o job: 00:30 (era 04:07; decisão do Mayor em 06/12), `ProcessType` Background, `Nice` 10, sem `RunAtLoad` | .9/F2 |
| `../../../scripts/mini64/motherduck-replica.py` | o M1 da .13: copia o `md:real_estate` para um arquivo local e confere tabela a tabela (a nuvem só recebe SELECT); sai 0 IGUAL / 1 DIFERENTE / 3 NAO-APURADO; precisa do token, só o 64 roda | .13.1 |
| `../../../scripts/mini64/motherduck-replica.selftest.sh` | o teste dele (DuckDB real em arquivos, sem token nem rede; precisa de um python com `duckdb`: `MDREP_ST_PY`; roda também no bash 3.2) | .13.1 |
| `09-f1-testes-noturnos.md` | a suíte noturna do WA no 64: lote local sob o Seatbelt do gate, teto de RSS, regressões confirmadas para a order `wa-suite-newfail`, operação e o que medir na 1ª noite | .9-F1 (.23) |
| `../../../scripts/mini64/testes-noturnos.sh` | o exec da order `hetzner-nightly-tests` no 64 (+ `-run.py` o lote, `-confirma.py` as confirmadas, `.selftest.sh`) | .9-F1 (.23) |
| `../../../scripts/mini64/hex-job-local.py` | o M5 da .13: roda as células de código de um notebook do Hex (`.py` de células ou `.json` da API) como job local, com o `md:` apontado para o instantâneo da réplica (READ_ONLY, sem token); `--so-varrer` lista o que toca o MotherDuck; sai 0 OK / 1 FALHOU / 3 NAO-APURADO | .13.5 |
| `../../../scripts/mini64/hex-job-local.selftest.sh` | o teste dele (DuckDB real em arquivos, sem token, Hex nem rede; precisa de um python com `duckdb`: `HEXJOB_ST_PY`; roda também no bash 3.2) | .13.5 |
| `../../../scripts/mini64/motherduck-backup.py` | o M2 da .13: sobe a réplica local para o S3 (o ponteiro `latest.json` só depois do manifesto) e prova a restauração (baixa, confere sha256 e cada tabela, mede o RTO); sai 0 OK / 1 DIFERENTE / 3 NAO-APURADO / 4 SLOW; precisa do `aws` do 64 | .13.2 |
| `../../../scripts/mini64/motherduck-backup.selftest.sh` | o teste dele (DuckDB real e um `aws` falso que mapeia o S3 para uma pasta; sem rede; precisa de um python com `duckdb`: `MDBKP_ST_PY`; roda também no bash 3.2) | .13.2 |
| `09-hetzner.md` | o que o nó Hetzner faz hoje, a casa nova de cada job (testes noturnos, mutação, espelho git, passo espacial SPE, `gc --full`, e o que a medição achou além), a medição do ritmo, o ensaio de 09/12, a decisão de 16/12 e o passo a passo do cancelamento | .9 |
| `.gitignore` | ignora `.inventario-work.*/`, a pasta de trabalho que sobra se o gerador for morto à força (o corpo ali ainda não passou pela varredura de segredo) | .1 |
| `../../../scripts/mini64/inventario.sh` | o gerador: SÓ LEITURA, sai 0 em menos de 2 min, escreve apenas `01-inventario.md` | .1 |
| `../../../scripts/mini64/inventario.selftest.sh` | o teste do gerador (HOME, cidade e PATH falsos; segredos plantados; matriz de falhas) | .1 |
| `../../../scripts/mini64/delta-corte.sh` | a cópia do delta da noite do corte (`06` passo 4): ensaio por padrão, `--aplicar` copia; recusa sem o Dolt do antigo provado parado | .6/.16 |
| `../../../scripts/mini64/delta-corte.selftest.sh` | o teste dele (ssh, rsync e launchctl de mentira; sem rede) | .6/.16 |
| `../../../scripts/mini64/hetzner-casa-nova.tsv` | a tabela de cada peça do nó (trabalho, launchd, order, lastro, chave, só-no-nó) com a casa nova e a ação no cancelamento; o selftest a confere contra o repo e contra o `09` | .9 |
| `../../../scripts/mini64/hetzner-aposentar.sh` | tira do launchd o túnel `-R 2293`, o vigia do firewall e os vigias do nó: plano por padrão, `aplicar` só com a chave, a citação do Athos e os 3 portões em ok; `conferir` e `desfazer` | .9 |
| `../../../scripts/mini64/hetzner-aposentar.selftest.sh` | o teste dele e da tabela (launchctl, bd e gc de mentira; sem rede) | .9 |
| `../../../scripts/mini64/hetzner-ritmo.sh` | o «ritmo segurou?»: mediana diária de beads entregues em duas janelas do `origin/main`, SEGUROU / NAO-SEGUROU / NAO-SEI; só leitura | .9 |
| `../../../scripts/mini64/hetzner-ritmo.selftest.sh` | o teste dele (repos git de mentira) | .9 |

## Como gerar o inventário

No mini atual, na pasta da cidade (`~/gt/.gascity-gastown-hq`): `bash scripts/mini64/inventario.sh`. Depois revise o `01-inventario.md` e comite.

- Rode no Terminal do usuário (sessão Aqua). Dentro do tmux do gc o launchd costuma ser a sessão Background, onde Keychain e TCC respondem diferente; o doc registra a sessão na seção 1 para quem ler saber qual foi.
- Não usa sudo, rede nem `-w`/`-g` no `security`; o doc é varrido por padrões de segredo antes de gravar (o cabeçalho conta quantas linhas foram suprimidas). Mesmo assim ele traz nomes, e-mails das contas Claude, IP e MAC da máquina e os comentários do `authorized_keys`: identificam, não são segredo; leia o doc antes de comitar.
- Rode de novo na véspera e no dia da chegada (pré-carga; era D-3 até a decisão do Athos de 29/11, ver `05-pre-carga.md`) e na noite do corte: o `git diff` do doc mostra o que mudou.
- Quem completa o que ficou «não apurado» por falta de Acesso Total ao Disco ou de sudo é o Athos, no Terminal dele.

## Como ler o inventário

«não apurado» = a sonda não conseguiu responder (comando ausente, rc diferente de zero, prazo estourado, formato inesperado, arquivo ilegível) e a linha diz por quê. «nenhum» ou 0 = o comando respondeu e a resposta era vazia. As duas coisas nunca se misturam: um «não apurado» não prova que o item não existe. «Nenhum python sem caminho» e «nenhum bw serve» dos plists valem só para os argumentos dos plists de `~/Library/LaunchAgents` que o script leu (plist binário vira «não apurado»; dos plists de `/Library` só o nome é listado).

## Fatias do programa

| fatia | tema | bead |
|---|---|---|
| .1 | inventário de dependências de máquina (esta pasta) | ga-ke5w2ie.1 |
| .2 | chave de espera de migração + ordem de carga em camadas | ga-ke5w2ie.2 |
| .3 | verificação de go/no-go + prazo 04:30 | ga-ke5w2ie.3 |
| .4 | desligar o servidor antigo sem volta acidental | ga-ke5w2ie.4 |
| .5 | pré-carga diurna (dia da chegada, 01/12; era D-3) | ga-ke5w2ie.5 |
| .6 | noite de corte (01→02/12; era sáb→dom) | ga-ke5w2ie.6 |
| .7 | limites para 64 GB/1 TB em D+1 | ga-ke5w2ie.7 |
| .8 | papel do mini 16 no setup | ga-ke5w2ie.8 |
| .9 | Hetzner: casa nova para cada job | ga-ke5w2ie.9 |
| .10 | S3: parquets RFB para o disco local | ga-ke5w2ie.10 |
| .11 | restore de prova do backup S3 | ga-ke5w2ie.11 |
| .13 | sair do MotherDuck | ga-ke5w2ie.13 |
| .14 | mídias das conversas | ga-ke5w2ie.14 |
| .15 | quantos números ligam pelo sistema (peter) | ga-ke5w2ie.15 |
| .17 | mini 16 como casa dos jobs de browser/GUI | ga-ke5w2ie.17 |
