# Mini 64 · fatia 9 / F2: selftests do hq no mini 64 (lastro de baixa prioridade, sob Seatbelt) · runbook

## Contents

• Estado desta entrega · O que roda, quando e como · Instalar e conferir · A aceitação: 3 rodadas com o nó como referência · Ler o resultado · A cópia persistente do repositório (ga-svly3kb.2.5.1) · O mktemp e a árvore que um selftest apagou (ga-svly3kb.2.5.2) · No mini 16 (ga-8om9rue) · O que o Seatbelt muda · Limites e o que não foi medido · Parar e voltar atrás · Quando revisar

Programa ga-ke5w2ie, bead ga-ke5w2ie.24: a F2 da seção «Pedidos ao Mayor» do `09-hetzner.md` (`lastro-hq-selftests` na tabela de jobs). Hoje o item `hq-selftests` do lastro do nó roda todo `*.selftest.sh` do hq contra o `origin/main` para achar vermelho antes do gate; sem o servidor pago essa rodada precisa de casa. A casa nova é o 64: **uma rodada por noite, em baixa prioridade, sob o mesmo Seatbelt que o gate já põe em todo pytest**, e um comparador que põe o resultado do 64 ao lado do que o nó achou na mesma ponta.

## Estado desta entrega

- **Feito e testado com comandos de mentira**, no nó Linux, com o Python 3.9.25 e o GNU bash 3.2.57 de verdade: `scripts/mini64/hq-selftests-64.py` (o motor), `hq-selftests-64.sh` (o que o launchd chama), `hq-selftests-64.selftest.sh` (o teste, com sandbox-exec, taskpolicy, gc, ssh, heavy-guard e git falsos e um repositório git de mentira), `scripts/com.gascity.hq-selftests-mini64.plist`, a linha própria em `camadas.tsv` e a tabela `hq-selftests-64.divergencias.tsv` (começa vazia). O selftest compara o perfil do sandbox, byte a byte, com a função REAL do guard do gate (`gate_base_test_sandbox_profile`, `quality-gate-guard.sh`): se um dos dois mudar sozinho, o gate reprova.
- **O que prova o teste**: 324 verificações em 11 seções (`HQ64_SECOES="S3 S7"` roda só algumas; o arquivo inteiro leva ~95 s num nó carregado). Os casos são derivados à mão. Baterias de mutantes: **174** na 1ª entrega (trocas de propósito no motor, no wrapper, no plist e na linha da camada: numa 1ª passada de 163, 17 sobreviveram, e cada um virou teste ou código morto removido; o driver dessa bateria não está no repositório e ela **não foi reexecutada** depois da correção do gate) e **48** na correção do gate (cada linha nova do motor e do wrapper, uma troca por vez numa CÓPIA e só as seções que a cobrem; todos reprovados, mais um controle sem troca que sobrevive e uma âncora errada que o driver recusa). O motor passa a suíte inteira também com o Python 3.9.25 de verdade, e o wrapper roda (S9) e passa o `bash -n` (S10) no bash 3.2.57 de verdade, quando a máquina tem um.
- **Não rodado no mini de verdade**: o `sandbox-exec`, o `taskpolicy`, o launchd, o `ps` do macOS e o python3 das Command Line Tools. Nenhuma rodada real aconteceu, então **não há número de duração nem de memória do 64**; os números abaixo são do nó.
- **Não feito, de propósito**: instalar o plist (é do Mayor, e a seção «Instalar e conferir» tem os comandos); registrar o job no `daemon-presence-watchdog.sh` (arquivo crítico alheio; o aviso de plist em `scripts/` não carregado já chega ao Mayor, ver abaixo); mexer em `hetzner-casa-nova.tsv` e no `09-hetzner.md` (ainda estão no branch `fix/ga-ke5w2ie.9-hetzner-casa-nova`: quando entrarem, a coluna `bead` da linha `lastro-hq-selftests` troca `F2` por `ga-ke5w2ie.24`).
- **O que o nó mostra hoje** (medido em 02/12 no `~/gt-remote/ballast`, rodada completa de 14:12Z, ponta `6f90157a2`): 449 selftests rodados, 380 passaram, 58 reprovaram, 11 estouraram o prazo de 1200 s, 210 pulados por serem só-macOS; 8624 s de relógio a 4 núcleos, 30160 s somados dos selftests (13200 s deles são os 11 prazos); 4 rodadas completas desde 30/11. O 64 roda **todos** os selftests, inclusive os 210 que o nó pula.

## O que roda, quando e como

| o quê | valor | onde se muda |
|---|---|---|
| quando | todo dia 00:30 (decisão do Mayor em 06/12, comentário da ga-svly3kb.2.5 e commit e9d66822a: a janela de 5 h fecha às 05:30; era 04:07, fora das marcas :00/:30). **Sem RunAtLoad**: instalar não dispara a rodada | `StartCalendarInterval` do plist |
| janela | 5 h (`HQ_SELFTESTS_BUDGET_S`, 18000): depois dela nenhum selftest novo começa, **nem no reteste dos reprovados**; o que está rodando termina no prazo dele; a rodada vira `incompleto` e NADA vai para a linha de base | `EnvironmentVariables` do plist |
| paralelismo | 10 (`HQ_SELFTESTS_JOBS` no plist desde 06/12, commit e9d66822a; sem a variável o motor usa 4, o do nó); o reteste dos reprovados usa metade e vale a mesma janela: reprovado que não deu tempo (ou não deu para disparar) de refazer deixa a rodada `incompleto`, nunca «reprovou duas vezes» na linha de base | idem |
| prazo por selftest | 1200 s (`HQ_SELFTEST_TIMEOUT`, o nome que o nó usa); TERM, 10 s, KILL no grupo inteiro | idem |
| prioridade | plist: `ProcessType` Background, `Nice` 10, `LowPriorityIO`; o wrapper roda o motor sob `taskpolicy -b` e o motor põe `taskpolicy -b` em cada selftest | plist e wrapper |
| sandbox | o perfil do gate (rede inteira negada, escrita só no scratch, `launchctl` e `osascript` negados, pastas do TCC sem leitura), `sandbox-exec -p`. Antes de rodar, duas sondas: (1) escrever dentro do scratch passa e escrever logo fora é recusado, senão nada roda (`sandbox-nao-prende`); (2) o comando INTEIRO de um selftest (`taskpolicy -b`, `env -i`, `sandbox-exec` com o perfil da rodada e o bash) executa um `exit 0`, senão nada roda (`prefixo-nao-roda`): sem a 2ª, um `taskpolicy` que recusa o `-b` faria os ~660 selftests saírem iguais e a rodada ficaria «completa» com tudo vermelho | `perfil` do motor |
| árvore | `git fetch origin main` em `~/gt` (falhar não para: `pull=falhou`, segue com o `origin/main` que o clone já tem); depois a ponta entra numa **cópia persistente** do repositório (`<estado>/repo-cache.git`, bare, FORA do scratch) só por fetch do que mudou, e a árvore da rodada é um `clone --shared` dela em `<estado>/scratch/<rodada>/tree` (os objetos vêm por alternates; os `*.selftest.sh` rodam a partir do hq dessa árvore). A isolação de antes fica: a cópia foi feita com `--no-hardlinks` (nenhum objeto compartilhado com `~/gt`) e mora fora do scratch, onde o sandbox não grava. Antes a rodada copiava o `~/gt` inteiro a cada noite (880 MB; 143 s de dia, mais de 900 s de madrugada com os testes do WA no mesmo mini: `clone-falhou` em 05/12 04:07, ga-svly3kb.2.5.1). O tempo da cópia vai no resumo (`clone_s`) | |
| ambiente do selftest | `env -i`: PATH fixo (a pasta `<estado>/shim` na frente, com o `mktemp` que respeita o `TMPDIR`; depois o Homebrew e as sbin), `HOME` e `TMPDIR` dentro do scratch, identidade git `gt@no`, `CI=1`; nada de `GC_*`, `BEADS_*` nem token. A 3ª sonda (depois do sandbox e do prefixo): um `mktemp -d` nu, pelo comando COMPLETO, tem de dar uma pasta dentro do `TMPDIR`, senão `mktemp-nao-funciona` e nada roda | `ambiente_do_selftest`, `MKTEMP_SHIM` |
| ordem | os mais lentos da rodada anterior primeiro (os sem duração conhecida vão antes de todos) | |
| tetos | disco: abaixo de 4000 MB livres a rodada nem começa e, no meio, é abortada (o `DISK_PUSH_STOP_MB` do heavy-guard); memória: a soma do RSS dos selftests passou de 6144 MB (`HQ_SELFTESTS_RSS_CEILING_MB`) → o grupo MAIOR é morto e vira `memoria` (inconclusivo); um arquivo por selftest com no máximo 512 MB | |
| onde fica | `<cidade>/.gc/hq-selftests-mini64/`: `last`, `failed`, `durations` (a linha de base, no formato do nó), `results.jsonl` (uma linha por desfecho, o formato das linhas do nó), `rounds/<id>/` (`results.tsv`, `summary.json`, a cauda do log de quem não passou; ficam as 30 últimas), `referencia/<sha>/`, `lock`, `scratch/`, `shim/` (o `mktemp`; o motor o regrava a cada rodada), `githome/` (o HOME vazio do git da cura da árvore), `curas/` (onde a cura monta a árvore nova antes de renomeá-la para o scratch; vazia fora de uma cura) | |
| logs do launchd | `<cidade>/.gc/logs/hq-selftests-mini64.out` (uma linha `BALLAST-SUMMARY` por rodada: o batimento) e `.err` | plist |

## Instalar e conferir

Quem instala é o Mayor, no mini 64 (Terminal do usuário). Antes, o que o motor exige e que o selftest só provou com falsos:

```bash
cd ~/gt/.gascity-gastown-hq
ls -l /usr/bin/sandbox-exec /usr/sbin/taskpolicy && python3 --version        # 3.9 ou mais novo
python3 scripts/mini64/hq-selftests-64.py perfil /private/tmp/x "$HOME" | head -4   # o perfil do gate
python3 scripts/mini64/hq-selftests-64.py run --sha "$(git rev-parse origin/main)" --jobs 2 --budget-s 600   # um teste curto na mão
```

O teste curto na mão termina `incompleto` de propósito (600 s não cobrem a lista) e prova o caminho todo: perfil, sonda, clone, sandbox, taskpolicy, resumo, limpeza do scratch. Chame o **motor**, não o wrapper: o wrapper manda mail ao Mayor com rc 3, e `incompleto` é rc 3. Depois, o plist:

```bash
cp scripts/com.gascity.hq-selftests-mini64.plist ~/Library/LaunchAgents/ && plutil -lint ~/Library/LaunchAgents/com.gascity.hq-selftests-mini64.plist
launchctl bootout gui/$(id -u)/com.gascity.hq-selftests-mini64 2>/dev/null
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.hq-selftests-mini64.plist
launchctl print gui/$(id -u)/com.gascity.hq-selftests-mini64 | grep -E 'state|runs|last exit|program'
launchctl kickstart gui/$(id -u)/com.gascity.hq-selftests-mini64      # a 1ª rodada pelo caminho do launchd, sem esperar as 00:30
tail -n 3 .gc/logs/hq-selftests-mini64.out
```

Enquanto o plist não estiver carregado, o `daemon-presence-watchdog` avisa o Mayor a cada 3 h («PRESENCE-DRIFT»: plist de `scripts/` não carregado). Para segurar de propósito: `launchctl disable gui/$(id -u)/com.gascity.hq-selftests-mini64` (o aviso respeita). A linha de `camadas.tsv` põe o job na camada 5: ele carrega por último e não disputa CPU com a subida da cidade.

## A aceitação: 3 rodadas com o nó como referência

O nó guarda só a ÚLTIMA rodada completa dele (`hq-selftests.last`, `.failed`, `.durations`), então a comparação só vale **na mesma ponta**. Por isso a rodada de aceitação é fixada (`--sha`) e não mexe na linha de base da produção. Três vezes, uma por noite ou à mão:

```bash
bash scripts/mini64/hq-selftests-64.sh referencia                # imprime «ponta XXXXXXXXX do nó: N selftests, M reprovados»
bash scripts/mini64/hq-selftests-64.sh run --sha XXXXXXXXX      # o 64 NA MESMA ponta, baixa prioridade, sob o Seatbelt
bash scripts/mini64/hq-selftests-64.sh compara                  # rc 0 IGUAL-AO-NO · rc 1 DIVERGE · rc 3 INCONCLUSIVO ou NAO-SEI
```

**Aceite** = nas 3 rodadas: resultado `completo` dentro da janela; `peak_rss_mb` abaixo do teto e nenhum `memoria`; `leaked` lido (não null); e o `compara` com rc 0. O `compara` separa: iguais; vermelhos nos dois; **só no 64** e **só no nó**; **sem referência** (os 210 que o nó pulou, e os que o nó rodou até estourar o prazo de 1200 s e o 64 passou: o nó não deu veredito, não há o que igualar); **inconclusivos** (o 64 não soube — prazo, ambiente ou memória — num selftest que o nó rodou, **seja qual for o lado do nó**: verde, vermelho ou sem veredito; ou o 64 reprovou um que o nó estourou o prazo); e **sumiu** (o nó rodou um arquivo que a rodada do 64 não tem, na mesma ponta: anomalia). Só no 64, só no nó e sumiu são divergências: cada uma ou vira defeito do selftest (bead) ou ganha uma linha em `hq-selftests-64.divergencias.tsv` com a CAUSA, depois de alguém ler o log em `rounds/<id>/logs/`. **Inconclusivo não se explica na tabela** (um lado `inconclusivo_64` nela é tabela torta): resolve-se dando veredito ao selftest (rodar a aceitação de novo com `--per-test-s` maior, consertar o ambiente que faltou ou o selftest). Enquanto sobrar um, o veredito é `INCONCLUSIVO` (rc 3), **nunca** `IGUAL-AO-NO`: o texto lista cada um e o `COMPARA:` traz as contagens; aceitar mesmo assim, com inconclusivos conhecidos, é decisão do Mayor, registrada na bead. Divergência sem explicação (`DIVERGE`, rc 1) manda sobre o inconclusivo; o texto mostra os dois. Rc 3 quer dizer que não dá para afirmar «igual»: `NAO-SEI` (referência de outra ponta, arquivo que falta ou não abre, rodada incompleta, tabela torta) ou `INCONCLUSIVO`; **nunca** quer dizer «igual». Se o nó completar outra rodada antes de você rodar o 64, rode `referencia` de novo e use a ponta nova.

## Ler o resultado

A linha `BALLAST-SUMMARY` do `.out` (e a mesma em `results.jsonl` e em `rounds/<id>/summary.json`) tem as chaves da do nó: `total pass fail flaky ambiente timeout skipped_mac compare new_fail_n new_fail fail_names flaky_names timeout_names secs secs_tests load1_start load1_end leaked leak_names`, mais `host`, `sandbox`, `jobs`, `fixado`, `memoria`, `peak_rss_mb` (o maior da soma amostrada a cada 5 s; null = nenhuma leitura valeu), `rss_cego` e `df_ilegivel` (amostras que não deu para ler). `new_fail` = reprovou agora e não estava na última rodada completa; `compare` diz `primeira` (sem linha de base), `ok`, `indisponivel` (o `failed` existe e não abre: `new_fail` fica desconhecido, o `failed` NÃO é reescrito e `durations` e `last` andam; o stderr diz isso a cada noite em que acontece, e um `failed` que continua sem abrir desliga o `new_fail` até alguém consertá-lo) ou `fixada`. Selftest que reprova é dado: o rc da rodada é 0.

| `result` | o que é | rc | o que fazer |
|---|---|---|---|
| `completo` | todos os selftests tiveram veredito | 0 | ler `new_fail` |
| `sem-novidade` | a ponta é a da última rodada completa; nada rodou | 0 | nada; `--forcar` repete |
| `incompleto` | a janela acabou (na rodada ou no reteste dos reprovados), ou um selftest (ou o reteste de um) não pôde ser disparado; nada foi gravado como linha de base | 3 | ler `por_que` (`janela` · `disparo` · `reteste` · `sem-resultado`), `feitos`/`total`, `pendentes` e `primeiro_pendente` (onde a fila parou), `nao_disparados` e, se o reteste ficou pela metade, `reteste_pendentes`/`reteste_nomes` (quem reprovou e não foi refeito); `secs`, `secs_tests`, `load1_*`, `peak_rss_mb` e `lentos` dizem se foi lentidão, carga ou memória (ver abaixo) |
| `troca-falhou` | a rodada completou e a linha `completo` já saiu (e está no histórico), mas a troca dos arquivos da linha de base falhou; esta é a ÚLTIMA linha do resumo, a que o mail cita; a ponta (`last`) não anda e a mesma rodada repete na noite seguinte | 3 | ver o `.err` (disco, permissão em `<estado>/`) |
| `interrompido` | TERM ou INT (o launchd parando o job): grupos mortos, scratch apagado | 143/130 | nada |
| `ocupado` | outra rodada segura a trava | 4 | nada (não manda mail) |
| `heavy-guard-recusou` `disco-baixo` `disco-ilegivel` | o disco está no piso, ou não deu para ler: a rodada NÃO rodou (não é falha de teste) | 3 | liberar disco |
| `sem-sandbox` `sandbox-nao-prende` `prefixo-nao-roda` `mktemp-nao-funciona` `shim-falhou` `sem-taskpolicy` `sem-bash` `home-ilegivel` | uma proteção (ou o `mktemp` que os selftests usam) não está provada: nada roda | 3 | consertar a máquina; `mktemp-nao-funciona` traz `motivo` (`mktemp-rc-N`) e `shim-falhou` o erro de gravar `<estado>/shim/` |
| `config-invalida` | variável ou flag torta (nunca vira o padrão calado) | 2 | corrigir |
| `sem-main` `sha-ausente` `git-falhou` `repo-ilegivel` `cache-falhou` `clone-falhou` `checkout-falhou` `arvore-sem-scripts` `sem-testes` `listagem-falhou` `scratch-ilegivel` `trava-ilegivel` `gravacao-falhou` | não consegui montar ou fechar a rodada; o resumo diz qual | 3 | ver o `.err` |

Com qualquer rc que não seja 0, 4, 130 nem 143 (os 2 e 3 da tabela, mas também um 1, 127 ou 137 de um motor que nem chegou a imprimir o resumo) o wrapper manda `gc mail send mayor/` («hq-selftests 64: <resultado>», com `sem-resumo` quando não houve resumo); com 0, 4, 130 e 143 não. Selftest vermelho **não** gera mail: é dado técnico, e quem o lê depois da aceitação é uma decisão do Mayor (seção «Quando revisar»).

## A cópia persistente do repositório (ga-svly3kb.2.5.1)

- **O que é**: `<estado>/repo-cache.git`, um repositório bare feito UMA vez com `clone --bare --local --no-hardlinks` do `~/gt` e atualizado a cada rodada por `git fetch <~/gt> +<sha>:refs/hq64/ponta` (só o delta). A árvore da rodada empresta os objetos dela (`clone --shared`).
- **Semear de dia**: a primeira cópia custa o mesmo que o clone antigo (medido em 05/12 com load ~94: 292 s). Faça-a antes da primeira noite: `taskpolicy -b python3 scripts/mini64/hq-selftests-64.py semear` (imprime uma linha `HQ64-CACHE: {...}`; rc 0 pronta, 3 não consegui, 4 outra rodada segura a trava). Sem isso a primeira rodada semeia com prazo próprio de 3600 s.
- **Refazer**: `... semear --refazer` apaga a cópia e semeia de novo. A rodada só refaz sozinha, UMA vez, quando a sonda da cópia (`git --git-dir=<cópia> rev-parse --git-dir`) responde «not a git repository» (rc 128); fetch que estoura o prazo, `~/gt` que não responde, sonda que estoura o prazo, git que não executa ou que recusa a cópia (dono suspeito) NÃO apagam a cópia e a rodada sai `cache-falhou` (rc 3, mail ao Mayor). Todo `git` sobre a cópia usa `--git-dir=` (nunca `-C`: a pasta da cópia mora dentro do repositório de produção, e uma que deixou de ser repositório faria o git subir e usar o `~/gt`) e o ambiente leva `GIT_CEILING_DIRECTORIES=<estado>`.
- **O que o resumo mostra**: `clone_s` (segundos de cópia + checkout da rodada). A aceitação da ga-svly3kb.2.5 (3 rodadas noturnas seguidas sem `clone-falhou`) lê isso e o desfecho.
- **Não faz**: não mudei o horário nessa entrega (era 04:07, dentro da janela dos noturnos do WA, 00:00-05:38; o Mayor o levou para 00:30 em 06/12): o custo que estourava era a cópia inteira, que saiu da rodada. Se `clone_s` voltar a passar de alguns minutos, o horário é o próximo número a medir.

## O mktemp e a árvore que um selftest apagou (ga-svly3kb.2.5.2)

- **O que aconteceu**: as rodadas de 12/12 e 15/12 terminaram `incompleto` com 487 e 512 selftests «não disparados» (`[Errno 2] No such file or directory: .../tree/.gascity-gastown-hq` no `.err`): o hq da árvore da rodada sumiu no meio. Reproduzido no mini 16 (macOS, o mesmo Seatbelt, `env -i`, `taskpolicy -b`, cwd na árvore): o culpado era `mol-do-work-shared-root-isolation.selftest.sh`.
- **A cadeia**: (1) o `/usr/bin/mktemp` do macOS **ignora o `TMPDIR`** quando não recebe um caminho (medido: `env -i TMPDIR=<pasta existente> mktemp -d` cria em `/var/folders/.../T`), e o Seatbelt só deixa gravar no scratch: `TMP="$(mktemp -d)"` falhava; (2) o selftest seguia com `TMP=""`: o `cd` do `run_guard` falhava e o `PWD_AFTER` saía o cwd REAL; (3) o `rm -rf "$NEWDIR4"` apagava o hq da árvore, e os selftests seguintes ficavam sem cwd.
- **Por que só 2 das 4 noites**: sem `durations` (nunca houve rodada `completo`) a fila é a lista em ordem alfabética, sempre a mesma, e o culpado fica na posição ~292-303 de ~800. As rodadas de 13/12 e 14/12 (179 e 191 feitos) fecharam a janela de 5 h antes de chegar lá; as de 12/12 e 15/12 chegaram e perderam a árvore. As listas de cada noite foram reconstruídas do histórico git (a ponta do `origin/main` às 03:30Z) e os totais batem com os da bead (793, 805, 816, 827).
- **Também**: ~600 chamadas de `mktemp` nu em 914 arquivos do hq reprovavam sob o Seatbelt: parte das reprovações «só no 64» é isso, e some com o conserto.
- **O que mudou**: (1) o selftest culpado falha fechado (`AMBIENTE`, rc 97) sem pasta descartável e só apaga o que está dentro do `$TMP`; (2) o motor põe `<estado>/shim/mktemp` na frente do PATH dos selftests: sem caminho, a pasta sai sob o `TMPDIR` (como o `mktemp` do GNU que o nó usa); com caminho, ou com qualquer forma que ele não conhece, repassa intacto. Uma sonda (`mktemp -d` pelo comando COMPLETO, sob o Seatbelt) prova isso antes de a rodada começar: `mktemp-nao-funciona` ou `shim-falhou` (rc 3, nada roda); (3) antes de CADA disparo o motor confere a árvore (`arvore_ok`: o hq e o `.git`). Se sumiu, monta uma árvore NOVA a partir da cópia persistente e passa a disparar nela, em `<scratch>/tree.N` (até 10 por rodada). Ela é MONTADA numa pasta privada do motor (`<estado>/curas/arvore-XXXX`: `mkdtemp`, 0700, fora do scratch) e só depois RENOMEADA para o scratch, porque `tree.N` é um caminho previsível e fica onde os selftests gravam: um selftest ainda em voo poderia pré-criá-lo como elo para uma pasta de fora, e o git da cura (sem sandbox) escreveria através dele. O `rename` não segue elo: com um elo, um arquivo ou uma pasta cheia no lugar a cura falha (e a seguinte tenta o N seguinte); o resumo diz `arvore_curada` e `arvore_suspeitos` (quem estava rodando, ou tinha acabado de terminar, quando se achou o estrago). Passando do teto, ou se a cura falha, o selftest NÃO é disparado (vai para os «não disparados»): a rodada fica `incompleto`, nunca verde, e o resumo diz o motivo em `arvore_cura_erro` (ga-km5kon6: antes, com o hq de pé e só o `.git` da raiz sumido, o selftest ainda disparava numa árvore sem git e a rodada podia fechar `completo`). A cura só vê o diretório sumido, não arquivo apagado ou editado por dentro. **A cura nunca toca na árvore velha** (a limpeza do fim da rodada a leva): nem git, nem `chmod`, nem `rmtree`. O motivo é de segurança (revisão automática do ga-svly3kb.2.5.2): o scratch é o que os selftests GRAVAM e a cura roda FORA do sandbox, então um `core.fsmonitor` ou filtro plantado no `.git/config` da árvore velha, ou em `<scratch>/home/.gitconfig`, executaria o que o selftest quisesse fora do Seatbelt (de propósito ou por um `git config` descuidado); e um `chmod` com selftests ainda vivos corre o risco de um deles trocar uma pasta por um elo no meio do caminho. O git da cura usa um `HOME` vazio do próprio motor (`<estado>/githome`) e `GIT_CONFIG_GLOBAL=/dev/null`, e lê só a cópia persistente, que o sandbox não deixa gravar.
- **O resumo do `incompleto` agora diz por quê**: `por_que` (`janela` · `disparo` · `reteste` · `sem-resultado`), `pendentes`, `primeiro_pendente` (onde a fila parou), `janela_s`, `jobs`, `per_test_s`, `clone_s`, `secs`, `secs_tests` (a soma do tempo dos selftests), `load1_start`/`load1_end`, `peak_rss_mb`, `rss_cego`, `df_ilegivel`, as contagens `pass fail timeout memoria ambiente` e `lentos` (os 8 que mais levaram, `rel:segundos`). Antes só havia `feitos` e `nao_disparados`, e a bead não tinha como responder se foi prazo, memória ou disco.
- **Como ler uma noite que não fechou**: `por_que=janela` = a janela fechou com selftest por começar. Então `secs_tests` ÷ (`jobs` × `janela_s`) perto de 1 quer dizer que os `jobs` lugares ficaram cheios a janela inteira (lentidão, não preguiça do motor); olhe `timeout` e `lentos` (perto de `per_test_s` = o selftest está levando o prazo todo), `load1_*` (a máquina estava ocupada?) e a prioridade (`taskpolicy -b`, `Nice` e `LowPriorityIO` empilhados). `peak_rss_mb` perto do teto de memória ou `memoria` > 0 = memória; `df_ilegivel` > 0 = o disco não foi lido. Sem `durations` a fila é sempre a mesma: um `primeiro_pendente` igual de noite para noite quer dizer que o fim da lista nunca é visitado.
- **Se `arvore_suspeitos` não for vazio**: um selftest apagou a árvore (o stderr diz «a árvore da rodada sumiu ... Por perto: ...»). Conserte esse selftest como o da ga-svly3kb.2.5.2: sem pasta descartável sai 97 e nunca apaga o que não está dentro dela. A cura é a rede de segurança, não o conserto.

## No mini 16 (ga-8om9rue)

- **Por quê**: as rodadas de 06/12 (4 jobs) e de 07/12 (10 jobs, `pull=falhou`) pararam em 240/691 e 248/701, `incompleto`: a vazão não sobe com o paralelismo. É compatível com o `taskpolicy -b` de um 64 a ~60% de CPU de madrugada ficar restrito aos núcleos de eficiência; **hipótese, não medida**. O 16 (10 núcleos, 16 GB) fica ocioso à noite.
- **Ligar e desligar**: a bandeira `<cidade>/.gc/hq-selftests-mini16.on`; o plist NÃO muda. Com ela o wrapper chama `scripts/mini64/hq-selftests-16.py` no lugar do motor e o 64 só dispara (sem heavy-guard nem taskpolicy: são do 64); sem ela, tudo como antes. **Sem plano B**: o 16 fora do ar é `16-ssh-falhou` (rc 3 e o mail de sempre ao Mayor), nunca uma rodada no 64 em silêncio.
- **Em ordem**: (1) o orquestrador envia o motor por ssh e o 16 confere o hash antes de publicar em `~/gt-remote/hq-selftests/bin/`; (2) o 16 deixa um espelho COMPLETO só da main em `~/gt-remote/hq-selftests/mirror.git`, criado com a URL do clone do instalador (a mesma credencial do git do host) e posto em dia TODA noite, com até 3 tentativas (falhou = `16-preparo-falhou`, passo 76, e o mail: nunca uma rodada calada sobre a main velha); (3) lança lá o MESMO motor, em segundo plano e com a saída em arquivos do 16 (uma conexão que cai não mata a rodada); (4) consulta de 60 em 60 s: `VIVO`, `FIM <rc>` ou `SUMIU` (só vale na 2ª vez seguida; ssh mudo ou resposta torta é «não sei» e nunca vira «sumiu»; 60 seguidas = `16-sem-resposta`); (5) traz o resumo (a linha `BALLAST-SUMMARY` vai ao `.out` do 64 e o rc do motor é o do wrapper, que manda o mail como sempre) e as linhas novas do histórico do 16 para o `results.jsonl` do 64 (idempotente pelo `run`).
- **O que muda no 16**: `HQ64_HOST=mini16` (o `host` das linhas); `nice -n 10` no lugar do `taskpolicy -b` (`HQ16_PRIORIDADE=fundo` volta ao fundo); janela de 6 h e teto de memória de 4096 MB são PADRÕES: `HQ_SELFTESTS_BUDGET_S`, `HQ_SELFTESTS_RSS_CEILING_MB` e `--budget-s`, se definidos, os trocam SEM aviso (hoje o plist só define `HQ_SELFTESTS_JOBS`; o resumo não traz a janela que valeu: confira o plist); os jobs vêm do plist (`HQ_SELFTESTS_JOBS=10`); o prazo por selftest (`HQ_SELFTEST_TIMEOUT`) e o piso de disco (`DISK_PUSH_STOP_MB`) só seguem para o 16 se o plist os definir (hoje não: valem os padrões do motor). O estado fica em `~/gt-remote/hq-selftests/state/` do 16 (`last`, `failed`, `durations`, `rounds/<id>/` com o log de quem não passou, as 30 últimas): a linha de base do 16 é só dele, e `referencia`/`compara` NÃO valem para rodadas do 16.
- **Por que um espelho e não o clone do instalador**: `~/gt-remote/git/gascity/repo.git` é PARCIAL (`blob:none`) e o git hermético do motor, sem credencial e sem rede, não busca os blobs que faltam. Medido no git 2.43: o fetch da cópia aborta («could not fetch ... from promisor remote», rc 128) e o checkout sai sem os arquivos. O espelho é completo só da main e o `fetch` do próprio motor o põe em dia a cada noite.

Provar à mão e ligar (no 64, na cidade; a 1ª vez traz a história inteira da main ao 16 e leva minutos):

```bash
python3 scripts/mini64/hq-selftests-16.py run --sha "$(git rev-parse origin/main)" --budget-s 900   # prova curta: termina `incompleto` de propósito e não mexe na linha de base; chame o orquestrador, não o wrapper (rc 3 manda mail)
touch .gc/hq-selftests-mini16.on                                                                      # a rodada das 00:30 passa a ser no 16; apagar o arquivo volta ao 64
tail -n 1 .gc/logs/hq-selftests-mini64.out; tail -n 1 .gc/hq-selftests-mini64/results.jsonl          # de manhã: o resumo (host mini16) e a linha do histórico
python3 scripts/mini64/hq-selftests-16.py coletar                                                     # só se a conexão caiu: traz do 16 as linhas do histórico que faltam
```

| `result` | o que é | o que fazer |
|---|---|---|
| `16-ssh-falhou` | não falei com o 16 (ssh recusou, caiu ou estourou o prazo; o envio, o lançamento e a coleta tentam 3 vezes) | rede, tailnet, chave; se a rodada já tinha sido lançada ela segue lá: `coletar` |
| `16-envio-falhou` `16-lancamento-falhou` | o comando remoto saiu com rc ≠ 0 (`rc` e `motivo` no resumo) | ler o `motivo` |
| `16-preparo-falhou` | o campo `passo`: 70 pasta, 71 falta python3, git ou shasum, 72 o hash do motor no 16 não bate, 73 não publicou, 74 sem o clone do instalador (`mini16-install.py install --apply`), 75 config do espelho, 76 o fetch da main falhou nas 3 tentativas (toda noite, não só na 1ª) | o `passo` e o `motivo` |
| `16-sem-resposta` | 60 consultas seguidas (1 h) sem resposta: a rodada pode estar viva | `coletar` quando o 16 voltar |
| `16-motor-sumiu` | nem rc nem processo: o 16 reiniciou no meio? | `run.<id>.err` em `state/` do 16 |
| `16-prazo` | passou a janela, o prazo de um selftest e 2 h: o orquestrador pediu o TERM ao motor (o campo `parar` diz se chegou, abaixo) | ver o 16 |
| `16-motor-sem-resumo` `16-coleta-falhou` | o motor saiu sem linha de resumo, ou não consegui ler a saída dele | `stderr` e `rc_motor` no resumo |
| `16-sem-motor` `config-invalida` | o arquivo do motor não abre ou tem 0 bytes; flag ou variável torta (rc 2) | corrigir |
| `interrompido` | TERM do launchd: o orquestrador pede o TERM ao motor do 16 (rc 143). Se o motor ouviu e parou, o resumo é o dele (`interrompido`: prova que chegou); senão o do orquestrador traz o campo `parar`: `enviado` · `nada` (não havia motor vivo) · `nao-repassado` (o 16 não ouviu: a rodada de lá segue até a janela acabar). Um TERM durante o preparo só é visto quando ele termina | `parar` = `nao-repassado`: `coletar` quando o 16 voltar |

O ssh usa `MINI16_SSH` (a variável do instalador; padrão `athos@mini-16.tail707232.ts.net`).

### O `pull=falhou` de 07/12

- **O que sei**: o `git fetch origin main` em `~/gt` saiu com rc ≠ 0; o motor segue com o `origin/main` que o clone já tem («código velho não é código errado»), então isso NÃO causou o `incompleto`. O resumo só guardava «falhou»: a causa ficava no `.err` do 64.
- **O que NÃO sei**: a causa. Este nó não lê o `.err` do 64. Hipóteses a conferir lá: disputa da lock da ref com outro git em `~/gt` (o reconciliador de raiz puxa a cada ~25 s e outros jobs rodam nas marcas :00/:30, onde 00:30 cai) ou a rede. Para ler agora: `grep 'git fetch falhou' $CITY/.gc/logs/hq-selftests-mini64.err | tail -3`.
- **O que mudou**: até 3 tentativas (espera de 10 s e depois 20 s), `GIT_TERMINAL_PROMPT=0` e o resumo passa a carregar `pull_rc`, `pull_erro` (160 caracteres, sem credencial embutida em URL) e `pull_tentativas` (também quando passou na 2ª ou na 3ª). No 16 o fetch é de um espelho que só esta rodada toca: sem a disputa de ref com outros jobs.

### O que NÃO está provado

- **Nada rodou no 16 de verdade.** Provado no nó Linux: o orquestrador contra um ssh de mentira que roda o comando local com outro HOME (o motor de verdade e um de mentira; o ssh que cai, pisca ou não responde; o hash que não bate; o clone do instalador ausente; o TERM; o histórico torto ou ilegível), o espelho completo e o fluxo hermético com o git 2.43, o wrapper no bash 3.2.57. NÃO provado: o `sandbox-exec`, o `nice`, o `ps`, o `find` e o `shasum` do macOS, o ssh pelo tailnet, o motor lançado com `nohup` seguir de pé depois que o ssh que o lançou fecha (a prova curta acima confere: cada consulta é uma conexão nova), o fetch do GitHub com a credencial do 16, o tamanho e o tempo da 1ª cópia do espelho e a duração da rodada.
- **`nice` no lugar do `-b` é inferência** da vazão que não subiu com o paralelismo. Se a rodada no 16 também acabar `incompleto`, ler `secs`, `secs_tests`, `peak_rss_mb` e `load1_*` do resumo antes de mexer em jobs ou janela.
- **Memória**: o 16 tem 16 GB. O freio de admissão do instalador só segura sessão NOVA (memória livre abaixo de 20%): uma rodada de 10 jobs pode acioná-lo por horas, e a cadeia do Pilot cai então no destino seguinte.
- **Reinício noturno**: em 02/12 o 16 tinha o `com.gascity.nightly-reboot` (reinícios às 22:18 e 23:40). Conferir que a hora dele não cai em 00:30-06:30: um reinício no meio vira `16-motor-sumiu`.
- **Aceite da bead**: 1 rodada `completo` numa noite, lida no `.out` e no `results.jsonl` do 64 depois de ligar a bandeira.

## O que o Seatbelt muda

O nó roda os selftests sem sandbox; no 64 cada um roda preso. O que isso derruba, e que aparece como «só no 64» na primeira rodada:

- **Rede inteira negada, inclusive o loopback e socket unix.** Selftest que sobe um servidor local, ou fala com um `tmux` de verdade, reprova (o Seatbelt NÃO é um netns: o perfil do gate nega `network*` sem exceção, ver `09-hetzner.md`). Liberar o loopback seria **alargar** o perfil do gate; isso é decisão do Mayor com os números da 1ª rodada na mão, não do motor.
- **Escrita só no scratch** (e `/dev/null`, `/dev/tty*`): o `mktemp` nu funciona porque o motor põe o seu próprio na frente do PATH (o `/usr/bin/mktemp` do macOS IGNORA o `TMPDIR`: ver «O mktemp e a árvore que um selftest apagou»); `mktemp` com um modelo sob `$TMPDIR` também; caminho fixo em `/tmp` ou escrita em `~/` reprova.
- **`launchctl` e `osascript` não executam.** Os selftests que usam um falso no PATH não são afetados; os que chamam o de verdade reprovam.
- **`HOME` é do scratch**: sem `~/.gitconfig` nem `~/.local/bin` (`notify`, `secret`, `gmail`...).
- **Ambiente limpo**: nada do que o launchd, o Pilot ou o Mayor exportam chega ao selftest.
- **Pastas do TCC sem leitura** (Desktop, Documents, Downloads, Pictures, Movies, Music, CloudStorage, Mobile Documents): varrê-las abriria o pedido de permissão do macOS.
- **A lista só-macOS não existe aqui**: os 210 selftests que o nó pula rodam, e são os mais sujeitos a depender do mundo de verdade do mini.

## Limites e o que não foi medido

- **Duração e memória do 64: não medidas.** O nó levou 8,6 a 9,5 ks a 4 núcleos; sob `taskpolicy -b` o macOS pode confinar o job aos núcleos de eficiência e a rodada ficar bem mais lenta. A janela de 5 h é uma estimativa: `incompleto` na 1ª rodada é um resultado possível e informativo, não um defeito.
- O **pico de memória** é a soma do RSS amostrada a cada 5 s: piso do pico, não o pico. O `memory.peak` do nó (máx 1584 MB) inclui cache de arquivo; os dois números não se comparam 1 a 1.
- **O que foge do grupo de processos não é achado.** O nó tem um subreaper do kernel Linux (`world-run.py`); o macOS não tem equivalente. O scratch some e o grupo do selftest morre, mas um processo que o selftest solte com `setsid` ou duplo fork sobrevive.
- O `ps -axo pgid=` e o `ps -axo pid=,pgid=,rss=` do macOS foram **assumidos** iguais aos do Linux; se um falhar, o motor diz `leaked: null` e `peak_rss_mb: null`, e nunca mata o que não conseguiu ver.
- O `failed` que o nó guarda é a lista COMPLETA (58 nomes); o resumo dele em `results.jsonl` corta em 25. O `referencia` traz a lista inteira por ssh.
- Sem o nó (a partir do cancelamento, 16/12) `referencia` e `compara` perdem o sentido; o resto (a rodada noturna) é o que fica.
- **O perfil do Seatbelt é o do gate, e o gate nega o exec por caminho literal** (`/bin/launchctl`, `/usr/bin/osascript`): uma cópia desses binários dentro do scratch executaria. É o limite do perfil compartilhado, que o selftest S1 prende byte a byte à função do guard; endurecê-lo (exec só de caminhos de sistema, `mach-lookup` negado) é decisão do Mayor no guard, não deste job. Os selftests rodados são código do hq já mergeado: o sandbox protege de acidente (rede, escrita fora do scratch, `launchctl` de verdade), não de código hostil.
- **A limpeza do scratch e a leitura dos logs rodam fora do sandbox, sobre uma pasta que o selftest escreve**: o motor não segue elo na limpeza (um link para uma pasta de fora não muda a permissão dela) e só copia para `rounds/<id>/logs/` um log que continua sendo arquivo comum (um log trocado por elo ou FIFO some da pasta da rodada, nunca é lido). A marca `.hq64-scratch` não é exigida para apagar a pasta que o motor criou nesta rodada (um selftest que a apaga não impede a limpeza); para varrer a sobra de uma rodada que morreu (kill -9) ela continua sendo exigida, e sem ela a pasta fica no disco e o stderr diz.

## Parar e voltar atrás

`launchctl bootout gui/$(id -u)/com.gascity.hq-selftests-mini64` (a rodada em andamento recebe TERM, mata os grupos e apaga o scratch) e, para não voltar no próximo login, `launchctl disable gui/$(id -u)/com.gascity.hq-selftests-mini64`. O nó continua com o lastro dele até o cancelamento: nada aqui o toca. A pasta `<cidade>/.gc/hq-selftests-mini64/` é só estado deste job.

## Quando revisar

- Quando o `gate_base_test_sandbox_profile` do `quality-gate-guard.sh` mudar: o S1 do selftest reprova até o motor acompanhar.
- Quando o Mayor abrir a F1 (testes noturnos às 02:00 no 64): conferir que as duas rodadas não se atropelam (esta começa às 00:30 e a janela vai até as 05:30).
- Quando a 1ª rodada real acontecer: preencher `hq-selftests-64.divergencias.tsv` com as causas, e decidir se o loopback entra no perfil e se o guard endurece a negação de exec (ver «Limites»).
- Depois da aceitação: decidir quem lê o resultado da noite (uma order «newfail», como as dos outros itens do lastro, e o registro no `daemon-presence-watchdog.sh` com o batimento do `.out`), e então apagar `referencia`, `compara` e a tabela de divergências junto com o cancelamento do nó.
