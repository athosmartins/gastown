# Mini 64 · fatia 9: Hetzner — casa nova para cada job, medição e cancelamento · runbook

## Contents

• Estado desta entrega · O que o nó faz hoje e a casa nova de cada job · As peças do nó (launchd, orders, lastro, chaves) · A medição: o ritmo · Ensaio e decisão (09→16/12) · Cancelamento, passo a passo · Voltar atrás · O que se perde (aceito) · Pedidos ao Mayor · Como foi medido · Quando revisar

Programa ga-ke5w2ie, fatia .9. Decisão do Athos no grill de 25/11, citável no comentário do Mayor em ga-ke5w2ie.9 de 25/11 15:34: manter o Hetzner por 2 semanas depois do corte enquanto os jobs migram para o 64 e o 16 e se mede; **se o ritmo segurar, cancelar**. O corte foi na noite de 01→02/12, então o mais cedo que se cancela é **16/12**. Este doc diz, para cada coisa que o nó faz, onde ela passa a rodar; como se mede «o ritmo segurou»; e o que o Mayor roda no dia. Quem decide cancelar é o Athos, em múltipla escolha (seção «Ensaio e decisão»): sem resposta citável o estado que fica é o inerte, o servidor continua.

## Estado desta entrega

- **Feito e testado com comandos de mentira** (launchctl, bd, gc e git falsos, no nó Linux, bash 5.2): este runbook; `scripts/mini64/hetzner-casa-nova.tsv` (53 linhas: o que é cada peça do nó e a casa dela); `scripts/mini64/hetzner-aposentar.sh` (+ selftest, 105 casos) que tira do launchd o túnel, o vigia do firewall e os vigias; `scripts/mini64/hetzner-ritmo.sh` (+ selftest, 30 casos) que mede o ritmo. O selftest do `aposentar` confere a tabela contra o repo (cada plist, order e item de lastro do nó tem linha e cada linha existe) e contra este doc.
- **Não rodado contra o mini de verdade**: nenhum dos dois scripts. O `aposentar` só roda a partir de 16/12, com a chave e a citação do Athos (`--confirmo` e `--decisao`). **Compatibilidade com o macOS**: os dois selftests rodam inteiros (o harness e o script) num GNU bash 3.2.57 aarch64 e com `gawk --posix` no lugar do `awk`, e os 4 `.sh` passam no `bash -n` 3.2.57 (a regra do guard do gate); é o bash 3.2 do GNU, não o `/bin/bash` com os remendos da Apple, e o launchctl, o bd, o gc e o git são de mentira. Mutantes: 47 quebras de propósito nos dois scripts (33 no `aposentar`, 14 no `ritmo`), todas reprovadas pelo selftest final.
- **Não construído**: as obras F1 a F6 da seção «Pedidos ao Mayor» (testes noturnos no 64, selftests do hq no 64, SPE local, `gc --full` local, Traço BIM, mutação). Sessão de dog remoto não abre bead (`bd create` não passa pelo atalho), por isso estão descritas aqui e no comentário de entrega, para o Mayor abrir.
- **Não removido**: nada. Tirar o túnel hoje cortaria o próprio caminho dos construtores do nó até o mini (o `git push` e os atalhos `bd`/`gc` passam por ele).

## O que o nó faz hoje e a casa nova de cada job

As 5 primeiras linhas são as que a bead nomeia; as outras foram achadas medindo o nó em 02/12 e entram porque a bead diz «cada job». **Bloqueia** = o cancelamento espera a prova da casa nova. `F1`..`F6` = obras de «Pedidos ao Mayor».

| job (`id` na tabela) | hoje | casa nova | por quê, e prova | bloqueia |
|---|---|---|---|---|
| `testes-noturnos` | a order `hetzner-nightly-tests` (05:00 UTC) chama `hetzner-nightly-tests.sh`, que roda a suíte cheia do WA em lotes, sem rede e com teto de memória, só no nó: o `HETZNER_ISOLATE=1` do `mbp-run.sh` sai 97 em qualquer host que não seja Linux (`mbp-run.sh:1181`). O lastro `wa-suite` roda a MESMA suíte sem parar | **64**, 02:00, UMA rodada diária sob o perfil Seatbelt que o gate já põe em todo pytest (`quality-gate-guard.sh:4270`: `(deny network*)` e `(deny file-write*)` fora do scratch) — F1 | a suíte pede reserva de 6 GB e teto até 20 GB (`hetzner-nightly-tests.md`, «Teto de memória»): não cabe no 16 e o MBP só roda com o Athos fora. O Seatbelt NÃO é um netns: o perfil do gate nega `network*` inteiro, sem exceção para o loopback, então teste que abre socket local vai reprovar e a 1ª rodada não tem comparação. Prova: 3 noites seguidas COMPLETO, sem escrita fora do scratch | não |
| `mutacao` | o lastro roda `hq-mutants` e `wa-mutants`; as orders `*-newfail` viram os sobreviventes em bead. O motor (`hq-mutate.py`) roda cada mutante na jaula Landlock `hq-sandbox-run.py`, que é do kernel Linux (sai 97 sem ele) | **nenhuma** (aposentada) | existia para ocupar a CPU ociosa do servidor pago (Athos 14/10, «servidor pago trabalha sempre»); sem servidor pago não há CPU ociosa a amortizar, e mutante é script que pode apagar arquivo: sem jaula pronta no macOS não roda no 64. Reabrir = F6 | não |
| `espelho-git` | `hetzner-mirror-{sshd,sync,maint,tunnel}` no mini servem o espelho filtrado (nome + pasta + CONTEÚDO) que o nó usa como origin, pelo túnel reverso `-R 2293`; o nó nunca fala com o GitHub | **nenhuma** (acaba com o nó) | o filtro e o túnel existem porque o nó é de fora (sem dado, sem GitHub). O 16 está em casa e lê o repo direto pela rede local; o desenho da ponte dele é a pergunta aberta 2 de `papeis-das-maquinas.md`, não deste doc. O túnel sai no grupo padrão do executor; o sshd, o sync e a manutenção só com `--grupos ...,espelho` (se o 16 for usar o espelho, ficam) | não |
| `passo-espacial-spe` | o `build_spe_alert.py` lê `SPE_ALERT_ONDE` (padrão `auto` = o nó, e se ele falha cai no mini); o plist `com.whatsapp.lotes-rebuild` põe `LOTES_ADJ_ONDE=auto`. `LOTES_FICHA_ONDE` e `SEM_LEAD_TILES_ONDE` já são `local` por padrão. No nó: o usuário `dados` com os entrypoints `lotes-adjacencia`, `lotes-tiles` e `synth` | **64, local** — F3: `SPE_ALERT_ONDE=local` e `LOTES_ADJ_ONDE=local` nos plists do WA + 3 rodadas medidas (tempo, RAM) | o motivo do nó era a RAM do 16 (geojson de 1,4 GB, RTREE, ponto-em-polígono; regra do `heavy-guard`, ga-1p1i5jr.14: job de mais de ~1 GB não roda no mini); o 64 tem 64 GB. De quebra, o cadastro de lote + proprietário deixa de sair de casa (a exceção estreita de 11/11, ga-qg1dw5z, deixa de ser necessária). **Esquecer não quebra**: o código já cai no local sozinho e marca `local (fallback: nó indisponível)`; só gasta o ssh de 20 s por rodada | não |
| `gc-full` | `hqswap.sh` leva o hq ao nó (14 GB em 20/10; 2,5 GB em 16/11, depois do flatten de 11/11), roda `dolt gc --full --archive-level=0 --incremental-file-size=1073741824` e traz de volta (`hq-gc-hetzner-swap.md`). Medido em 20/10 no hq de 14 GB: pelo SQL (`DOLT_GC('--full')`) estourou a RAM do nó (31,1 GB); pela CLI com o Dolt parado, 200 s, pico 8,3 GB, 15 G → 5,5 G; rede ~6,7 MB/s (ida ~35 min, volta ~14 min) | **64, no lugar**, com o Dolt parado na janela 00:00–06:00 — F4 | as duas razões do nó (RAM e disco do 16) somem com 64 GB e 1 TB, e some a viagem do banco pela rede. É o item «`gc --full` do hq local» do título da ga-ke5w2ie.7 e o flatten da ga-wnwdsmg. F4 = `hqswap.sh` em modo local + ensaio numa CÓPIA no 64 antes da janela real | não |
| `construtores-remotos` | `dog-remote`, `wa-worker-remote` e `ps-worker` remoto (sombra), roteados pelo Pilot | **64** (pools locais: teto local 6 e wa-worker 4 desde 02/12) e as 2–3 vagas do **16** | a ga-ke5w2ie.7 sobe os tetos em degraus, medindo 24 h entre um e outro. Desligar = `PILOT_NODE_FIRST`, `PILOT_WA_NODE_ROUTE` e `PILOT_PS_NODE_ROUTE` fora de `on`/`label`/`auto` (seção «Ensaio»). Prova: o ritmo | **sim** |
| `revisores-do-gate-remotos` | `gate-reviewer-remote` abre quando a bandeira do nó está ligada e o nó tem vaga (`quality-gate-dispatcher.sh`, «node first») | **64** (revisor local) | com a bandeira `hetzner-node.on` apagada o gate abre revisor local; o teto do 64 passa a ser o gate e as contas Claude (`papeis-das-maquinas.md`), e o ritmo mostra se segurou | **sim** |
| `baterias-pytest-do-gate` | `mbp-run.sh` segue a cadeia nó → MBP → mini com a bandeira ligada | **64** (e o MBP só com o Athos fora) | sem a bandeira cai na cadeia de sempre (`mbp-offload.sh node off`; `mbp-run.sh` já tem os códigos 96–99) | **sim** |
| `lastro-hq-selftests` | o lastro roda todos os `*.selftest.sh` do hq contra o main (~12.555 s de selftest por rodada) para achar vermelho antes do gate | **64**, launchd de baixa prioridade sob o mesmo Seatbelt — F2 | os selftests pedem ~1,6 GB no pico (`memory.peak` medido no lastro, máx 1584 MB) e o gate já os roda sob Seatbelt | não |
| `bateria-de-agentes` | as orders `hetzner-agent-battery*` medem a taxa de acerto por papel em tarefas reais (v1: só mede e avisa, não bloqueia merge); exigem a bandeira do nó e o executor remoto | **nenhuma** (aposentada) | sem o nó o executor não tem onde rodar; levar ao 64 é F6, só se o Mayor ainda usa o relatório | não |
| `rodada-de-raspadores` | a rodada diária (`com.scrapers.daily`) já roda no mini; o nó só complementava (`hetzner-scrape-eligible.txt`) | **64** (já é a casa) | 8 dos 51 endereços medidos em 16/10 o Cloudflare barra pelo IP do nó; nada a mover | não |
| `ferramentas-rea` | REA/APK pesado: `rea-run.sh` segue a cadeia nó → MBP → mini | **MBP** (rajada) e o mini | sem a bandeira volta ao MBP, que era a casa do REA pesado antes do nó (`hetzner-rea-tools.md`) | não |
| `traco-bim` | `~/gt-remote/traco-bim` no nó: 1,9 GB (dado municipal estático, apps, venv), fila de 6 vagas, `segura_noturno.py`, cron `runs-vivos-touch`; `salvos/` tem 7 itens | **64** — feito em 03/12 (ga-ke5w2ie.27) | os 7 itens de `salvos/` estão no 64 (3.649 arquivos, digests iguais aos do nó) em `~/gt/traco-bim/pesquisa/hetzner-traco-bim-20261202/salvos`; o servidor do 64 roda sem o nó (`TRACO_VIAB_NO` fora dos plists) e um estudo real fechou lá sem `remoto.json` (526 s, 3 opções); a semente de 1,16 GB, o venv e `apps/` não se movem (o 64 tem o dado original: 307.663 lotes contra 296.986 da semente de 25/10); `segura_noturno` e `runs-vivos-touch` só protegiam a bateria de ablação contra o noturno do nó e não vão (se a bateria voltar, o dono a relança: a cópia está em `pesquisa/hetzner-traco-bim-20261202/registro/`) | não |
| `traco-bim-noturno` | a regressão noturna do Traço BIM (`br.urblink.traco-bim.noturno`, 02:30) roda NO nó: `motor/noturno.py` chama `scripts/remoto.sh` | **a decidir** — `wa-gi1po0`: passa a rodar no 64, ou se aposenta | cancelado o Hetzner ela pula toda noite (rc 96–99, «noite pulada» e `notify -p 2`): sem o dono dizer onde ela mora, o cancelamento troca uma regressão por um aviso por dia | **sim** |

## As peças do nó (launchd, orders, lastro, chaves)

Tudo está em `hetzner-casa-nova.tsv`; o selftest reprova peça nova do nó sem linha e linha sem peça. A coluna `grupo` decide o que o executor retira.

**Launchd no mini** (o executor tira, nesta ordem; `disable` + `bootout`, o plist fica no disco para o `desfazer`). Grupo padrão: `vigias` = `com.gascity.hetzner-occupancy-watch` (a cada 15 min, avisa servidor ocioso), `com.gascity.hetzner-idle-session-reaper` (10 min, fecha sessão remota sem bead), `com.gascity.hetzner-capacity-step` (3 min, teto de sessões do nó), `com.gascity.hetzner-guard-sync` (3 min, guarda de clone e hooks), `com.gascity.hetzner-audit` (05:41), `com.gascity.wa-schema-dbs` (05:17, DDL sem linha para o nó); `firewall` = `com.gascity.hetzner-fw-ip-watch` (10 min, regra do firewall da nuvem com o IP do mini); `tunel` = `com.gascity.hetzner-mirror-tunnel` (o `-R 2293`); e por último, do grupo `vigias`, `com.gascity.node-ghost-release` (devolve ao Pilot a bead de alias do nó sem sessão: retirá-lo antes deixaria o que sobrar preso). Só com `--grupos ...,espelho`: `com.gascity.hetzner-mirror-sync`, `com.gascity.hetzner-mirror-maint` e `com.gascity.hetzner-mirror-sshd`.

**Orders do gc** (somem no commit de limpeza): `hetzner-nightly-tests` e `hetzner-wa-suite-newfail` ganham casa nova (F1: trocam o host e passam a ler o resultado do 64); `hetzner-node-reseed`, `hetzner-daily-report`, `hetzner-agent-battery`, `hetzner-agent-battery-alert`, `hetzner-agent-battery-merge`, `hetzner-hq-mutants-newfail` e `hetzner-wa-mutants-newfail` não têm.

**Lastro do nó**: `hq-selftests` (64, F2), `wa-suite` (64, F1), `hq-mutants`, `wa-mutants` e `queima` (nenhuma; o `queima` só enchia CPU).

**Chaves que mandam trabalho ao nó** (variáveis do plist do Pilot e a bandeira): `PILOT_NODE_FIRST` (`on` leva bead de dog), `PILOT_WA_NODE_ROUTE` e `PILOT_PS_NODE_ROUTE` (`label` e `auto` levam; `off` e `shadow` não; valor desconhecido o Pilot trata como `off`), `hetzner-node.on` (a bandeira: baterias, revisores do gate, REA e bateria de agentes). Somem depois do cancelamento: `PILOT_WA_NODE_SPAWN`, `PILOT_WA_NODE_SLOTS`, `PILOT_WA_NODE_EXEMPT`.

**Só no nó** (cai com o servidor, nada a retirar à mão; medido em 02/12): 4 jobs no cron do `runner` (governo do lastro a cada minuto, limpeza do `/tmp` a cada 10 min, apagador de `wa_test_*` de hora em hora, proteção das cópias do Traço BIM a cada 10 min) e 1 timer systemd (`gt-dados-sweep.timer`, 04:17 UTC), mais o usuário `dados`.

## A medição: o ritmo

«Ritmo» = **beads entregues por dia**. O grill falou em «~55 beads aprovadas/dia» no 16; aqui conta-se o que chega ao `main`, que é o que o git mostra. `scripts/mini64/hetzner-ritmo.sh` conta, por dia, os ids de bead distintos no assunto dos commits do `origin/main` dos 3 repos da cidade e compara a **mediana diária** de duas janelas (a mediana, porque fim de semana e dia de manutenção não devem puxar o número; dia sem entrega conta 0):

- **base** = os 14 dias antes do corte, com o nó ligado e construindo: `2026-11-18:2026-12-01`;
- **teste** = os 7 dias do ensaio, com o nó sem receber trabalho: `2026-12-09:2026-12-15`.

```bash
cd ~/gt/.gascity-gastown-hq
for r in "$(git rev-parse --show-toplevel)" ~/gt/whatsapp_automation ~/gt/property_scrapers; do git -C "$r" fetch origin; done
bash scripts/mini64/hetzner-ritmo.sh --base 2026-11-18:2026-12-01 --teste 2026-12-09:2026-12-15   # rc 0 SEGUROU, 1 NAO-SEGUROU, 3 NAO-SEI
```

**Segurou** = a mediana do teste ≥ **90%** da da base (`--minimo-pct`, proposta minha: um piso mais baixo aceita perder mais velocidade para poupar os ~€57/mês do nó, e esse equilíbrio é do Athos; mude o argumento, não o script). O script nunca devolve SEGUROU na dúvida: repo que não abre, ponta do `origin/main` mais de 2 dias antes do fim da janela (faltou `git fetch`), janela com menos de 5 dias, base sem entrega com id → **NAO-SEI**, rc 3. Também diz quanto do que foi entregue o nó construiu (autor `-remote-`), que é o que sai da conta.

**Medido em 02/12, só no repo da cidade (HQ), só para mostrar o formato**: 18→27/11, 63 entregas em 10 dias, mediana 5,5/dia, **54% construídas pelo nó**; 28/11→02/12 deu 55% da base, mas essa janela contém o corte e não é um teste. Os 3 repos juntos ainda não foram medidos.

## Ensaio e decisão (09→16/12)

1. **Até 09/12**: o nó segue como está. As obras F1–F5 entram e rodam; cada job com `bloqueia=sim` precisa da prova.
2. **09/12, ensaio** (Mayor): desliga o que manda trabalho ao nó e **deixa o servidor ligado** (o rollback é religar as chaves). `mbp-offload.sh node off` (a bandeira); no plist do Pilot, `PILOT_NODE_FIRST`, `PILOT_WA_NODE_ROUTE` e `PILOT_PS_NODE_ROUTE` em `off`, reinstalar e `launchctl bootout` + `bootstrap` (`hetzner-capacity.md`, «Desligar»). Sem reiniciar o Pilot, `scripts/hetzner-capacity.py pause --reason "ensaio ga-ke5w2ie.9"` (e `resume`) trava o envio ao nó no próximo veredito do oráculo de capacidade, que o Pilot (dog) e o `wa-node-dispatch.sh` consultam e o `ps-node-dispatch.sh` só no modo pilot: serve de botão rápido; para o cancelamento valem as chaves do plist. Bead que já está no nó termina lá ou volta pelo reclaim; o portão 3 do executor mostra quando esvaziou.
3. **16/12, decisão**: `hetzner-ritmo.sh` (SEGUROU?) + `hetzner-aposentar.sh plano` (os 3 portões em ok?) + as provas dos jobs `bloqueia=sim`. O Mayor leva o número ao Athos em múltipla escolha, **recomendação primeiro**:
   1. **Cancelar agora** (recomendado se SEGUROU e sem bloqueio): ganha ~€0,078/h (~€57/mês; preço de 13/10 na ga-zri39b, o custo real sai do `hetzner-daily-report.sh`) e o fim de manter o nó; perde a rede de regressão cheia até a F1 e a mutação (seção «O que se perde»).
   2. **Esperar mais 1 semana**: ganha o tempo de fechar o que bloqueia ou de ver o ritmo estabilizar; perde ~€13.
   3. **Manter o Hetzner**: ganha a capacidade remota de volta; perde a simplicidade que a troca buscava.
   4. Outra instrução (texto livre).

## Cancelamento, passo a passo

Só depois de 16/12 e da resposta citável do Athos (`ga-ke5w2ie.9#<comentário>, <data>`): a autorização velha ou herdada não vale (regra Nº 4 da cidade). O Mayor executa, nesta ordem:

0. **Antes**: o que vale salvar do nó: `~/gt-remote/traco-bim/salvos/` (já está no 64: ga-ke5w2ie.27, 03/12) e o que o dono do Traço BIM apontar (F5); o histórico do lastro, se alguém o quiser. Conferir `runs/` vazio.
1. `bash scripts/mini64/hetzner-aposentar.sh plano` — lista os 9 rótulos (12 com `espelho`), mostra o estado de cada um e os 3 portões: bandeira apagada, Pilot **carregado** sem mandar trabalho ao nó (lê o `launchctl print`, não o arquivo), nenhuma bead em andamento com dono `-remote` em nenhuma loja. Cada portão tem 3 estados e só `ok` passa; `NAO SEI` recusa.
2. `bash scripts/mini64/hetzner-aposentar.sh aplicar --confirmo cancelar-hetzner --decisao "<bead, comentário e data da decisão do Athos>"` — a citação (≥ 20 caracteres) vai para `.gc/logs/hetzner-aposentar.log` ANTES de agir; depois `disable` + `bootout` de cada rótulo na ordem da tabela e conferência (rc 0 / 3 portão / 4 pendência).
3. `bash scripts/mini64/hetzner-aposentar.sh conferir` agora e **depois do próximo reboot** (o `disable` é o que persiste; a conferência pega o que voltou).
4. **O servidor** (`hcloud`, token do cofre: `secret Hetzner --field notes`, como o `hetzner-daily-report.sh`): `hcloud server list -l projeto=ga-27oza3`, depois `hcloud server delete <nome>`. Apagar o servidor não apaga o resto: listar e apagar o que sobrar do projeto — `hcloud firewall list`, `hcloud volume list`, `hcloud image list --type snapshot`, `hcloud primary-ip list`, `hcloud ssh-key list` — e só dar por feito com as listas vazias. Não é um comando do script: apagar é do Mayor com a autorização citada (ga-zri39b: «NÃO apague o servidor (isso é do Mayor ao fim do teste)»).
5. **No mini**: `~/.ssh/config` (`Host hetzner-teste` e `hetzner-ops`), as chaves `hetzner_ops`, `hetzner_teste_urblink` e `hetzner_dados_ingest` e o `known_hosts` do IP do nó; revogar o token do `hcloud` no console da Hetzner e apagar o item `Hetzner` do cofre.
6. **Commit de limpeza pelo gate** (ainda não escrito: só se sabe a lista, e a lista é a tabela): apagar tudo marcado `apagar` ou `depois` (orders, itens de lastro, scripts e plists `hetzner-*`, o `hetzner-remote-git.sh`, as variáveis do plist do Pilot), os mais de 300 arquivos que citam o nó (327 em 02/12, sem o CHANGELOG: `grep -rli hetzner`), os parágrafos de prompt que mandam «rode no Hetzner» (o `heavy-guard.sh` com rc 75 e o bloco de ≥ 1 GB do fragmento do dog), a seção Hetzner e a regra 3 de `papeis-das-maquinas.md`, e por último este doc, a tabela e os dois scripts (o selftest T reprova linha sem peça: apagar peça e linha juntas).

## Voltar atrás

Enquanto o servidor existir: `hetzner-aposentar.sh desfazer --confirmo religar-hetzner` (enable de todos, depois bootstrap na ordem inversa) e religar as chaves do Pilot e a bandeira (`mbp-offload.sh node on`). Depois do `hcloud server delete` **não há volta**: refazer o nó é seguir os runbooks `hetzner-*` do zero (travas, `dados`, venvs de 5,6 GB, semente), e isso nunca foi ensaiado de ponta a ponta.

## O que se perde (aceito)

- **Mutação** (`hq-mutants`, `wa-mutants`) e as 2 orders `*-newfail`: o sinal «este teste não protege esta linha» some até alguém fazer a F6.
- **Suíte cheia contínua e noturna** entre o cancelamento e a F1; o gate por branch segue.
- **O netns**: a rede dos testes passa a ser barrada por perfil Seatbelt (`sandbox-exec`, legado do macOS) e não por namespace do kernel.
- **A bateria de agentes** (taxa de acerto por papel).
- **A CPU ociosa do servidor pago** absorvendo trabalho: o ganho de capacidade que o Athos pediu em 14/10; a troca para o 64 é a resposta.

## Pedidos ao Mayor

O dog remoto não cria bead; estas ficam para o Mayor abrir (cada uma com o que a prova exige):

1. **F1** (HQ): testes noturnos e `wa-suite` no 64 sob o Seatbelt do gate; `hetzner-nightly-tests.sh` com host local, memória por `memory_pressure` no lugar de `/proc/meminfo`, 1 pista; as orders `hetzner-nightly-tests` e `hetzner-wa-suite-newfail` apontando para o resultado novo. Aceite: 3 noites COMPLETO, escrita fora do scratch = 0.
2. **F2** (HQ): `hq-selftests` no 64 (launchd, `taskpolicy -b`, mesmo Seatbelt). Aceite: 3 rodadas com o resultado do nó como referência.
3. **F3** (rig WA): `SPE_ALERT_ONDE=local` e `LOTES_ADJ_ONDE=local` nos plists; **confira em `main`**: li o código na cópia do WA que o nó guarda (de 24/11). Aceite: 3 rodadas com tempo e RAM medidos; depois, `wa-l4nveg` (mover o build noturno do SPE para o nó, «freada») deixa de ter objeto.
4. **F4** (HQ, janela do Mayor): `hqswap.sh` em modo local e ensaio numa cópia no 64. Aceite: contagens iguais antes/depois na MESMA cópia congelada, pico de RAM e tempo registrados.
5. **F5** (dono do Traço BIM): **feito em 03/12 (ga-ke5w2ie.27)**: estudos e `salvos/` no 64. Resta a regressão noturna, `wa-gi1po0` (linha `traco-bim-noturno`): **bloqueia o cancelamento** até alguém dizer onde ela mora.
6. **F6** (opcional, só se o Athos quiser de volta): mutação e bateria de agentes sob Seatbelt.

Decisões que também são do Mayor: se o `espelho` entra no cancelamento (se o 16 vai ou não usar o espelho como ponte); o piso de 90% do ritmo (é uma proposta); o dia do ensaio.

## Como foi medido

No nó (`urblink-teste-1`, Linux aarch64, 02/12 ~21:10Z, só leitura de nomes, tamanhos e contagens; nenhum conteúdo): `crontab -l` (4 jobs), `systemctl list-timers` (o único do projeto: `gt-dados-sweep.timer`), `ss -ltn` (`127.0.0.1:2293` em LISTEN: o túnel está de pé), `getent passwd dados` e `/etc/gt-dados/entrypoints` (`lotes-adjacencia`, `lotes-tiles`, `synth`), `du` das pastas de `~/gt-remote` (`traco-bim` 1,9 GB, `venv-wa` 5,6 GB, `mirror` 1,3 GB), `ls ~/gt-remote/traco-bim/runs` (vazio). No repo: `scripts/hetzner-ballast.items.txt` (5 itens), os 10 plists com «hetzner» no Label e mais 2 que entram à mão (`com.gascity.node-ghost-release` e `com.gascity.wa-schema-dbs`), as 9 orders `hetzner-*`, `com.gascity.pilot.plist` (as chaves) e `git log origin/main` pelo `hetzner-ritmo.sh`. No código do WA (cópia `~/gt-remote/wa-base`, de 24/11): `build_spe_alert.py:51` e `spe_alert_dados.py`, `lot_adjacency_no.py`, `lotes_tiles_no.py`, `lot_ficha_extra_no.py` (as 4 chaves `*_ONDE`), `launchd/com.whatsapp.lotes-rebuild.plist:10`. O que NÃO foi medido: a carga do nó ao longo dos dias, o custo real da fatura, e os mesmos arquivos em `main` do WA.

## Quando revisar

- Quando uma peça nova do nó entrar no repo: o selftest `hetzner-aposentar.selftest.sh` (bloco T) reprova até ela ganhar linha na tabela e casa nova.
- Quando o Mayor abrir as obras F1–F6: pôr o id da bead real no campo `bead` da tabela no lugar de `F1`..`F6`.
- No cancelamento: o passo 6 apaga este doc, a tabela e os scripts; `papeis-das-maquinas.md` perde a seção Hetzner.
