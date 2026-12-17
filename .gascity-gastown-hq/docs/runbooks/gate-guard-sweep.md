# Guard do gate: varredura com vários marcadores (GATE_GUARD_*) · runbook

## Contents

• O que a varredura faz · Os botões GATE_GUARD_* · O fetch do clone · Como ler o log · Saúde da rodada: o guard morto avisa (ga-gn8qv3eg) · Medida de 10/12 · O caminho de volta

Origem: ga-78zeb8u (varredura com vários marcadores), ga-ma34d8x (o `git fetch` colidia entre os filhos; auditoria ga-xegimg2, achados E1–E3), ga-91qjup8 (os 3 achados RARO do gate no trinco do fetch: dono = o processo que roda, `08`/`09`, trava sem pid), ga-8tiqaqg (RARO do gate em ga-91qjup8: o dono vivo que não consegue gravar o pid), ga-17pqrgg (RARO do gate em ga-8tiqaqg: a releitura do pid só conferia dígitos, e uma gravação cortada no meio da linha também é número). Código: `packs/town-deltas/assets/quality-gate-guard.sh` (`gate_run_sweep`, `gate_process_one_marker`, `gate_fetch_origin`).

## O que a varredura faz
Uma varredura paga uma vez o custo fixo (passos 0/0b/0d) e depois leva os marcadores prontos na ordem do gate (prioridade do bead de origem > feature > idade, ga-96kuvs9), em ondas de até `GATE_GUARD_PARALLEL` lado a lado. Cada marcador roda num subshell próprio (`GATE_LOG_TAG=<id>` põe `[<id>] ` na frente de cada linha do log; quem lê esse log por regex — `third-state-arm-coverage.py` — aceita a marca opcional). O driver limpa o diretório dos `handoff.*` ao sair por qualquer caminho (`gate_sweep_cleanup`, trap EXIT; o sinal TERM/INT chama a mesma função). A fase serial (claim e validação) é um marcador por vez: o filho avisa o fim dela por um arquivo (`handoff.*`) e só então o próximo começa; só as checagens duras (E11, bash 3.2, PSC, HC) se sobrepõem — e elas usam **o mesmo clone** do rig.

## Os botões GATE_GUARD_*
Todos são lidos do ambiente do launchd job; valor vazio ou não numérico volta ao padrão, e 0 também (menos nos dois `FETCH_*`, onde 0 vale: sem espera). Zeros à esquerda (`08`, `09`) valem como decimal.

| Botão | Padrão | Efeito |
|---|---|---|
| `GATE_GUARD_MAX_MARKERS_PER_SWEEP` | 9 | marcadores por varredura. **=1 é o comportamento antigo** (um marcador, no mesmo processo): é o caminho de volta |
| `GATE_GUARD_PARALLEL` | 3 | marcadores lado a lado numa onda |
| `GATE_GUARD_SWEEP_BUDGET_SECONDS` | 900 | nenhuma onda nova começa depois disso; a onda em curso termina |
| `GATE_GUARD_HANDOFF_WAIT_SECONDS` | 180 | quanto esperar o fim da fase serial de um marcador antes de largar o próximo (a espera se limita; o log avisa) |
| `GATE_GUARD_READ_TRIES` / `GATE_GUARD_READ_RETRY_WAIT_SECONDS` | 2 / 5 | leitura da lista de prontos: tentativas e espera entre elas |
| `GATE_GUARD_FETCH_LOCK_WAIT_SECONDS` | 60 | quanto um fetch espera a vez no clone antes de buscar sem a trava |
| `GATE_GUARD_FETCH_RETRY_WAIT_SECONDS` | 2 | espera antes da única nova tentativa de um fetch que falhou |

`GATE_GUARD_LIB_ONLY=1` não é um botão de produção: carrega só as funções puras (selftests e o dispatcher).

## O fetch do clone
Os filhos de uma onda fazem `git fetch origin main <branch>` no **mesmo** `$RIG_PATH`; dois ao mesmo tempo colidem na trava de `refs/remotes/origin/main` (`cannot lock ref`, rc=1 — 12 de 18 no repro da auditoria). Antes, o primeiro fetch falho virava `nao-consegui-medir / fetch-falhou` (E11, bash 3.2, PSC, HC: passa como «não medido») ou, em CBC e ABT (`|| true`), lia um `origin/main` velho.

`gate_fetch_origin <rig> <branch>` (rc 0 buscou, rc 1 não buscou):
- um fetch por vez por clone: trava `mkdir` em `<git-dir>/gate-fetch.lock.d` (macOS não tem `flock`); o `pid` gravado é o do PROCESSO que roda a função: num filho `( … ) &` da onda o `$$` é o do driver (vivo) e o `$BASHPID` não existe no bash 3.2 do mini, então o pid vem do `PPID` de um `sh -c 'echo $PPID'` (se o `sh` não responder grava o `$$`: o irmão espera o teto, nunca retoma uma trava viva); dono morto (`kill -0`) é retomado; trava sem pid usável (ausente, vazio ou não numérico: o dono morreu entre o `mkdir` e a gravação) é retomada quando tem 5 s ou mais pelo mtime do diretório (idade ilegível vale como recente); o dono VIVO que não consegue gravar um pid INTEIRO e confirmado não segura a trava: depois de gravar ele relê o arquivo (com o `read` do shell, que não faz fork, e uma linha sem fim de linha vale como não gravada: no bash 3.2 do mini um `$(cat …)` logo depois de um `echo` cortado lê junto o resto que não coube no arquivo, e o `4` gravado vira `49897`) e só o aceita se for igual ao `$$` ou ao `PPID` de um segundo `sh -c 'echo $PPID'` rodado dali (nunca dentro de um `$( )`, cujo subshell seria o pai desse `sh`); dígitos não bastam, porque uma gravação cortada no meio da linha (`9` de `97023`) também é número, e um irmão lê um pid que não existe ou não é do mesmo usuário (para um usuário comum, todo pid de 1 a 9) como o de um dono morto: retoma a trava em pleno fetch do dono, e o fim do fetch do dono apaga a trava que o irmão tomou. Arquivo vazio, cortado, ilegível, que o segundo `sh` não confirma ou que ele confirma com outro número (disco cheio, quota, diretório da trava sem escrita) vale como não gravado: o dono solta a trava na hora, busca sem ela e deixa `FETCH-LOCK-NOPID` no log (o fetch de um irmão ao mesmo tempo pode colidir: a nova tentativa cobre). Resta uma janela curta (o tempo de um `sh` de uma linha), entre a gravação cortada e essa soltura, em que um irmão pode ler o pid errado; esperar além do limite busca sem a trava — a trava evita colisão, não é necessária para o fetch estar certo;
- **uma** nova tentativa depois da espera; só então devolve 1, e o chamador diz «não medido». CBC e ABT deixaram de ler ref velha: sem fetch, sem sha, sem medida.
- os blocos extraídos pelos selftests (`SELFTEST-EXTRACT`) levam uma linha-reserva (só o retry) para rodar sem o guard; dentro do guard vale a função daqui.

## Como ler o log
- `FETCH-RETRY rig=… branch=… rc=… locked=0|1 err=…` — o 1º fetch falhou; a nova tentativa vem a seguir. Se foi colisão, `err=` traz `cannot lock ref`.
- `FETCH-FAILED …` — as duas tentativas falharam; o passo diz «não medido» (`reason=fetch-falhou` no `HARDCHECK` / `SKILLMENTION-CHECK`, `_E11_WHY=fetch-falhou`).
- `FETCH-LOCK-NOPID rig=… branch=… lock=…` — o `mkdir` da trava deu certo mas o pid do dono não ficou inteiro no arquivo (vazio, cortado no meio da linha, ilegível, ou que o `sh` não confirmou como o deste processo): a trava foi solta e o fetch seguiu SEM ela (as linhas `FETCH-RETRY` / `FETCH-FAILED` que vierem depois dizem `locked=0`). Quer dizer disco cheio, quota ou o diretório git do clone sem escrita: olhe `df` e as permissões de `<git-dir>` antes de culpar o fetch.
- Contar: `grep -c 'FETCH-RETRY' .gc/logs/quality-gate-guard.log` (colisões salvas) contra `grep -c 'FETCH-FAILED'` (perdas de verdade). `locked=0` com colisão é a espera que estourou, ou um `FETCH-LOCK-NOPID` logo antes.

## Saúde da rodada: o guard morto avisa (ga-gn8qv3eg)
Caso de 15/12 21:35 a 16/12 21:17: o guard saiu com rc=1 no passo 0b.1 em TODA rodada, 12 marcadores ready ficaram sem admissão e o dispatcher só dizia «Found 0 queued marker(s)», igual a fila vazia. A causa (`bd show unknown` sob `set -e`) foi consertada em aeee3c80f; o que faltava era alguém saber. Quatro peças:
- **Rodada ruim** (`ggr_verdict`): o processo saiu com código ≠ 0 SEM ter chegado ao fim da varredura (`GATE_GUARD_REACHED_END`, posto onde `gate_run_sweep` termina). Varredura que chegou ao fim é boa seja qual for o pior filho: filho que estaciona o marcador como queued sai 1 de propósito (47 de 470 varreduras do log ao vivo). Rodada que não deixou rastro (`kill -9`, queda de energia) é achada na rodada seguinte: cada rodada grava `open=1` ao entrar e `open=0` ao sair. SIGTERM fora do laço multi-marcador lê como rodada boa (medido: o bash roda o trap com rc 0 e só então reenvia o sinal); dentro dele `gate_sweep_on_signal` sai 143 e conta como ruim.
- **Aviso**: `GATE_GUARD_BAD_ROUNDS_ALARM` (padrão 3) rodadas ruins seguidas mandam UM mail ao mayor + UM notify, com o último passo logado; nada mais até uma rodada boa zerar a contagem. Mail e notify falhando juntos deixam `alerted=0` e a próxima rodada ruim tenta de novo. O trap nunca muda o código de saída do guard. Estado: `.gc/runtime/quality-gate-guard-rounds.state` (`GATE_GUARD_ROUNDS_STATE`); no log, as linhas `round health:`.
- **Segunda linha, pelo efeito** (`gate-health-monitor.py`, `[READY-STALL]`): marcador `gate-status:ready` há mais de 30 min e zero `guard_queued` nesses 30 min, sem cota esgotada (`cota=LIMITED` na última linha de headroom do dispatcher) nem o job do guard descarregado no launchd. Vale mesmo quando o guard nem sobe (erro de sintaxe). Um aviso por episódio. Botões: `GATE_READY_STALL_SEC` (1800), `GATE_READY_STALL_POLL_SEC` (300). O monitor é um processo longo: depois do merge precisa de `launchctl kickstart -k gui/$(id -u)/com.gascity.gate-health-monitor` para carregar o código novo.
- **Origem**: o passo 6 do dispatcher não segue mais sem id de run. Create que falha devolve o marcador a `gate-status:ready` e a jornada sai 1; antes seguia com o id `unknown` e o passo 7 criava verdicts `gate-run:unknown`.
Auditoria da classe «`VAR=$(bd|gc|git ...)` sem `||` no topo do guard» (`gate-guard-unguarded-reads.selftest.sh`): 7 leituras de git (`ls-remote`, `for-each-ref`, `log`) mataram a rodada se a origin caísse; agora caem no vazio. Testes: `gate-guard-round-health`, `gate-ready-stall` (python), `gate-run-id-required`, `gate-guard-unguarded-reads`.

## Medida de 10/12
Log do guard, 09/12 14:09 (primeira varredura em paralelo) até 10/12 00:30: 5 181 linhas, 115 inícios de marcador, **0** linhas com `fetch-falhou`. As 28 anteriores (03/12, 08/12 e 09/12 até as 02:30) são todas de uma varredura de um marcador só, do mesmo bead (ma-kbh.2), sem colisão possível. Ou seja: a frequência da colisão em produção **não está provada** — o repro da auditoria (12 de 18) disparou os fetches juntos, e a fase serial talvez já escalone os filhos o bastante (não medido). O conserto é por precaução e agora mede: depois do deploy, `FETCH-RETRY` conta as colisões que existiam e antes ficavam invisíveis.

## O caminho de volta
`GATE_GUARD_MAX_MARKERS_PER_SWEEP=1` volta ao um-marcador-por-varredura (sem filhos, sem colisão). O fetch com trava não tem botão próprio: sem concorrência ele custa um `mkdir` e um `rmdir`.
