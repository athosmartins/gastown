# Atualização noturna das 3 máquinas

## Contents

O que é · O que atualiza · Como decide e volta atrás · O que acontece quando falha · Instalar · Rodar à mão · O que foi provado ao vivo e o que não foi · Achados do ensaio

Bead ga-3gh8dx7.1 (épico ga-3gh8dx7, camada 1). **Mergeado ≠ vivo: nada aqui roda até o `launchctl bootstrap` abaixo (decisão do Mayor).**

## O que é

`scripts/nightly-update.py`, todo dia às **01:30** (`com.gascity.nightly-update`, RunAtLoad false). Nasceu de 08/12: o MBP ficou o dia parado com o Claude Code 2.1.143 enquanto o mini estava na 2.1.339. O job põe o Claude Code **na mesma versão, a mais nova, nas 3 máquinas** e atualiza o que é seguro. mini64 roda o worker local; **mini16 e MBP por ssh**, com o script enviado por `python3 -I -c` (nada fica gravado lá; a chave do pool e a config vão só pela entrada padrão, nunca no argv). Os três rodam **em paralelo**; o PATH de cada um vem de `path_extra` em `.gc/session-ssh.json` (entrada que não é texto, com espaço, `;` ou vazia, e `path_extra`/`ssh_opts` que não é lista tornam a máquina `error`, com a entrada nomeada na bead: nada some calado). Janela 00-06h: o orquestrador e cada worker recusam fora dela (relógio da máquina), e depois das **04:30** não se começa item novo (rebuild do engine 04:45, restic 04:47-05:37, reseed do MBP 05:50).

## O que atualiza

| Tipo | O quê | Fumaça (o que prova que serve) |
|---|---|---|
| Claude Code | `claude update` (build nativo) | `--version` + UMA chamada real `claude -p` (haiku) com a chave da conta `current` do pool |
| brew | gh, git, python@3.13, python@3.14, bitwarden-cli, cloudflared, tailscale, jq, uv | gh: `auth token`; bw: `status`; python: importa ssl/sqlite3/json; os demais: `--version` |
| MCP / browsers | `@playwright/mcp` (em `~/.local/share/playwright-mcp`, com `playwright install chromium`), `@isaacphi/mcp-gdrive` (global) | MCP: initialize + `tools/list` com ≥ 1 ferramenta; Playwright: chromium headless abre e fecha |

A lista é o `DEFAULT_MANIFEST` do script (ou um json em `NU_MANIFEST`, que o orquestrador lê uma vez e manda a cada worker **no payload**: o caminho é do disco do mini e o worker de mini16/MBP não o abre). **Fora, e o job RECUSA o manifest que os traga** (`NEVER`): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e **tmux** (só com a cidade drenada). Ferramenta não instalada é `absent`; fórmula com `brew pin` é `pinned` (o `beads` está pinado de propósito).

## Como decide e volta atrás

Por ferramenta: versão antes → candidata (igual = `current`; igual à que já reprovou = `held`) → fumaça **antes** → atualiza → versão depois → fumaça **depois**. **Volta atrás só quando a fumaça de depois falha num passo que não falhava antes** (se já falhava, `broken_before`: nada é desfeito, vai para o resumo). Fumaça que não dá para julgar (sem chave, cota da conta, prazo) é `unknown`: fica a versão nova, `kept_unknown` com «?» no resumo, nunca «ok». A volta é **conferida** (versão == a de antes e fumaça de novo): não bateu = `rollback_failed`.

- **claude**: religa `~/.local/bin/claude` para `versions/<antes>` (troca atômica) ou `claude install <antes>`. **brew**: `brew unlink` + o keg novo vai para `<Cellar>/.nu-quarantine/` + `brew link --overwrite` (apague a quarentena à mão quando quiser: `safe-clean` não cobre o Cellar). **npm**: `npm install <pacote>@<antes>`.
- A versão que reprovou vai para `holds` em `.gc/nightly-update/state.json`: a noite seguinte **não a reinstala** (`held`) até sair outra. Para forçar de novo, apague a chave `<host>:<ferramenta>` de `holds`.

## O que acontece quando falha

- `rolled_back` / `update_failed` → bead **P1**; `rollback_failed` → bead **P0** e notify P4; máquina `unreachable` / `incomplete` / `error` → bead P1 `nightly-update:<host>:_machine`. Uma bead por (máquina, ferramenta): se já há uma aberta, o job **comenta**; `bd list` que falha = não cria, a bead fica em `pending_beads` e a noite seguinte repete. A bead não fecha sozinha.
- **MBP dormindo** = `asleep`: esperado, sem bead. Só com **prova de que o host não respondeu**: o ssh que nem terminou no prazo (`ssh sem resposta`) ou, no texto dele, `timed out` (o prazo do connect: «Operation timed out» no macOS, onde o orquestrador roda, «Connection timed out» no Linux), `Timeout, server … not responding` ou `No route to host` (`SLEEP_ERR`). **Todo outro texto é `unreachable` com bead, até no MBP**: `Connection refused` (Remote Login desligado: o notebook está acordado), `Network is unreachable` (a rede do mini), conexão fechada ou derrubada, `Bad port` (um `ssh_opts` que engoliu o host) e rc 255 sem texto algum (`-q` ou `LogLevel=QUIET` em `ssh_opts` apaga o texto do ssh, e sem texto não há prova de sono). O host que **respondeu** (`Permission denied`, `Host key verification failed`, `Could not resolve hostname`: config quebrada, `NOT_SLEEP`) também é `unreachable`, mesmo com um prazo estourado ao lado (host com dois endereços: um estoura e o outro chega e recusa). Os textos de `SLEEP_ERR` vêm do OpenSSH (o `strerror` de ETIMEDOUT e de EHOSTUNREACH), **não de uma medida neste MBP**: um notebook dormindo de verdade que diga outro texto abre uma bead por noite até o texto entrar na lista (barulho, nunca silêncio). mini16 que o ssh não alcança = `unreachable` (bead).
- **MBP em uso, pausado ou presença ilegível** = `skipped_presence`: só evidência positiva de «livre» (`mbp-presence.sh`, a mesma do offload) deixa atualizar, e a porta vale para o `mbp` mesmo que a config do provider esqueça a flag `presence_gate`. **Limite conhecido:** a presença é lida UMA vez, antes de o worker partir, e o worker roda até `NU_MACHINE_TIMEOUT_S` (90 min) sob essa leitura; se o Athos sentar no MBP depois das 01:30 com a atualização em curso, o job não percebe.
- Disco com menos de `NU_MIN_FREE_GB` (10) = `skipped_disk`. Rodada cega (config do ssh ilegível com máquina remota pedida, manifest recusado, defeito do job) = notify P4 e rc 1. Defeito do job numa máquina só vira `error` nela e as outras seguem.
- Todo dia: `.gc/logs/nightly-update.jsonl` e **`.gc/nightly-update/morning-line.txt`** (versões do claude por máquina, o que atualizou, falhas, o que não deu para julgar, máquinas de fora). **Ligar essa linha ao resumo da manhã é a fatia seguinte**: hoje não há produtor de resumo da manhã no repo para ler o arquivo.
- `python3 -I scripts/nightly-update.py --report [--nights N]`: as últimas noites e a **sequência de noites boas** (critério do épico: **3 seguidas** com as 3 máquinas `ok`, o claude na mesma versão nas 3 e nenhuma falha da atualização nem `error`; dia sem registro quebra a sequência). A sequência vale «até a última noite registrada», não «até hoje»: a linha `última noite registrada: <data> (há N dia(s))` diz a idade dessa última, e é ela que mostra que o job parou (3 noites boas de há 5 dias seguem somando 3).

## Instalar

`cp $GC_CITY_PATH/scripts/com.gascity.nightly-update.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.nightly-update.plist`. Antes, o ensaio que não instala nada (só atualiza o índice do `brew update`): `python3 -I scripts/nightly-update.py --dry-run --force-window`. O label cai na camada 5 do `mini64/camadas.tsv`. Logs: `.gc/logs/nightly-update.{out,err}`. O plist leva `BEADS_DOLT_AUTO_START=0` (regra da cidade, `bd-dolt-auto-start.md`: o job só chama o `bd` quando algo falhou, isto é, quando a infra pode estar doente, e um `bd` do launchd que não acha o servidor sem isso levanta um Dolt próprio) e `BD_ACTOR=automation`; o selftest o lê (`PlistCases`) e o pre-push roda `plist-bd-env-lint.py` nele.

## Rodar à mão

`python3 -I scripts/nightly-update.py [--dry-run] [--force-window] [--only mini16,mbp] [--report [--nights N]]`. `--force-window` ensaia fora de 00-06h e **instala de verdade** sem `--dry-run`. Selftest: `bash scripts/nightly-update.selftest.sh` (stubs; as 3 máquinas são pastas de estado atrás de um ssh de mentira; 189 mutantes, 156 casos em 9 baterias, 163 s e 168 s em duas rodadas no nó Linux; no mini sob carga leva mais: rode pelo nó, `mbp-run.sh --repo hq`). `python3 -I scripts/test_nightly_update_machines.py [Classe.teste ...]` roda só a fatia do ssh e do `--report`, e `scripts/test_nightly_update_machines_raro.py` (travado, ga-9cd9r5k) só os 4 achados RARO dela.

## O que foi provado ao vivo e o que não foi

Provado em 11/12 (`--dry-run --force-window` nas 3 máquinas, 3 min 55 s, as três `ok`): o worker viaja por ssh e roda no host; a presença do MBP deu «livre»; os JSON reais de `brew outdated`; o claude de cada máquina foi lido (mini64 2.1.346, mini16 2.1.341, MBP 2.1.299: a primeira noite real os iguala). O selftest prova, com ssh e presença de mentira, o resto da fatia: máquina que dorme, que não responde, que quebra, que morre no meio, MBP em uso/pausado, a chave fora do argv do ssh e o `--report`.

**Não provado ao vivo** (só o selftest com stubs): `claude update`, `brew upgrade` e a volta por quarentena num keg real, `npm install` e `playwright install chromium` reais, a chamada `claude -p` por ssh no MBP/mini16, o texto que um MBP dormindo de verdade imprime (`SLEEP_ERR` vem do OpenSSH, não de medida), o `NU_MANIFEST` por ssh de verdade (o selftest esconde o arquivo da «máquina» com um stub) e o `--report` sobre noites reais (o log ainda não existe). A primeira noite é o teste: olhe `morning-line.txt`, o jsonl e `--report` na manhã seguinte.

## Achados do ensaio

- **MBP: `brew update` falha** (Command Line Tools desatualizadas, o brew pede Software Update). O job segue com o índice velho e avisa no resumo; um `brew upgrade` lá pode falhar também. Quem resolve é gente: atualizar as CLT no MBP.
- mini16 e MBP estão bem atrás (gh 2.92/2.98 contra 2.107, bitwarden-cli 2026.4/2026.3 contra 2026.11, python 3.13/3.14, cloudflared): a primeira noite atualiza muita coisa de uma vez nelas, e `python@3.13/3.14` podem mexer em quem usa o python do brew (conferir o SDK do security-guidance depois: ga-j4r9o8).
- O `@playwright/mcp` do mini64 aparece `would_update` (0.0.86 → 0.0.87) e o do mini16 também (0.0.83 → 0.0.87); a primeira noite roda também o `playwright install chromium`, que o ensaio de 09/12 mostrou faltando no mini.
