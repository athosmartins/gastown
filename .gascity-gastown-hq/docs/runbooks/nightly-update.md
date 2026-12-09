# Atualização noturna das 3 máquinas

## Contents

O que é · O que atualiza · Como decide e volta atrás · O que acontece quando falha · Instalar · Rodar à mão · O que foi provado ao vivo e o que não foi · Achados do ensaio de 09/12

Bead ga-3gh8dx7.1 (épico ga-3gh8dx7, camada 1). **Mergeado ≠ vivo: nada aqui roda até o `launchctl bootstrap` abaixo (decisão do Mayor).**

## O que é

`scripts/nightly-update.py`, todo dia às **01:30** (`com.gascity.nightly-update`, RunAtLoad false). Nasceu de 08/12: o MBP ficou o dia parado com o Claude Code 2.1.143 enquanto o mini estava na 2.1.339. O job põe o Claude Code **na mesma versão, a mais nova, nas 3 máquinas** (mini64 = a que roda o job; mini16 e MBP por ssh, com o worker enviado por `python3 -I -c`: nada fica gravado lá) e atualiza o que é seguro. Fica de fora da janela 00-06h: o orquestrador e cada worker recusam fora dela (relógio da máquina), e depois das **04:30** não se começa item novo (o rebuild do engine é 04:45, o restic 04:47-05:37, o reseed do MBP 05:50).

## O que atualiza

| Tipo | O quê | Fumaça (o que prova que serve) |
|---|---|---|
| Claude Code | `claude update` (build nativo) | `--version` + UMA chamada real `claude -p` (haiku) com a chave da conta `current` do pool |
| brew | gh, git, python@3.13, python@3.14, bitwarden-cli, cloudflared, tailscale, jq, uv | gh: `auth status`; bw: `status`; python: importa ssl/sqlite3/json; os demais: `--version` |
| MCP / browsers | `@playwright/mcp` (em `~/.local/share/playwright-mcp`, com `playwright install chromium`), `@isaacphi/mcp-gdrive` (global) | MCP: initialize + `tools/list` com ≥ 1 ferramenta; Playwright: chromium headless abre e fecha |

A lista é o `DEFAULT_MANIFEST` do script (ou um json em `NU_MANIFEST`). **Fora, e o job RECUSA o manifest que os traga** (`NEVER`): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e **tmux** (só com a cidade drenada: fica de fora até haver drenagem). Ferramenta não instalada na máquina é `absent`. Fórmula com `brew pin` é `pinned` (o `beads` está pinado em 1.0.5 de propósito). Os pacotes `npx -y` (sqlite, sequential-thinking) se atualizam sozinhos a cada subida.

## Como decide e volta atrás

Por ferramenta: versão antes → candidata (igual = `current`; igual à que já reprovou = `held`) → fumaça **antes** → atualiza → versão depois → fumaça **depois**. **Volta atrás só quando a fumaça de depois falha e a de antes não tinha falhado**: se já falhava antes, não é da atualização (`broken_before`, nada é desfeito, aparece no resumo). Fumaça que não dá para julgar (sem chave do pool, cota da conta, prazo estourado) é `unknown`: a ferramenta fica na versão nova, marcada `kept_unknown` com «?» no resumo; nunca vira «ok». A volta é **conferida** (versão == a de antes **e** fumaça de novo): não bateu = `rollback_failed`.

- **claude**: religa o symlink `~/.local/bin/claude` para `versions/<antes>` (troca atômica) ou roda `claude install <antes>`.
- **brew**: `brew unlink` + o keg novo vai para `<Cellar>/.nu-quarantine/` + `brew link --overwrite`. O `brew link` liga o keg **mais novo**, por isso o novo sai do caminho (com um keg só, o `latest_keg` do brew devolve esse; verificado no fonte do brew). `HOMEBREW_NO_INSTALL_CLEANUP=1` mantém o keg antigo. Os kegs em quarentena ficam: apague à mão quando quiser (`safe-clean` não cobre o Cellar).
- **npm**: `npm install <pacote>@<antes>` (o pós-passo, que baixa o browser, não é fatal na volta: a fumaça decide).
- A versão que reprovou vai para `holds` em `.gc/nightly-update/state.json`: **a noite seguinte não a reinstala** (`held`) até sair uma versão diferente. O claude não tem como saber a candidata antes de instalar e tenta de novo toda noite.
- Pacote em dia mas com pós-passo (Playwright): o pós-passo roda assim mesmo, porque o browser que falta é o defeito comum (ver «Achados»).

## O que acontece quando falha

- `rolled_back` / `update_failed` → bead **P1**; `rollback_failed` → bead **P0** e notify P4; máquina `unreachable` / `incomplete` / `error` → bead P1 `nightly-update:<host>:_machine`. Uma bead por (máquina, ferramenta), rótulo `nightly-update:<host>:<ferramenta>`: se já há uma aberta, o job **comenta** (e `bd list` que falha = não cria, a bead fica em `pending_beads` e a noite seguinte repete). A bead **não fecha sozinha**.
- **MBP dormindo** (ssh não chega) = `asleep`, esperado, sem bead. **MBP em uso, pausado, ou presença ilegível** = `skipped_presence`: só evidência positiva de «livre» (`mbp-presence.sh`, a mesma do offload) deixa atualizar.
- Disco com menos de `NU_MIN_FREE_GB` (10) livres = `skipped_disk`. Rodada cega (config do provider ilegível com máquina remota pedida, manifest recusado, defeito do job) = notify P4 e rc 1.
- Todo dia: `.gc/logs/nightly-update.jsonl` (uma linha por ferramenta + uma de resumo) e **`.gc/nightly-update/morning-line.txt`** (a linha do resumo da manhã: versões do claude por máquina, o que atualizou, falhas, o que não deu para julgar, máquinas que ficaram de fora). **Ligar essa linha ao resumo da manhã do Athos é a fatia seguinte**: hoje não há produtor de resumo da manhã no repo para ler o arquivo.
- `python3 -I scripts/nightly-update.py --report` mostra as últimas noites e a **sequência de noites boas** (critério do épico: 3 seguidas com as 3 máquinas na mesma versão do claude e zero ferramenta quebrada pela atualização).

## Instalar

`cp $GC_CITY_PATH/scripts/com.gascity.nightly-update.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.nightly-update.plist`. Antes, o ensaio que não instala nada (só atualiza o índice do `brew update`): `python3 -I scripts/nightly-update.py --dry-run --force-window`. O label cai na camada 5 do `mini64/camadas.tsv`. Logs: `.gc/logs/nightly-update.{out,err}`.

## Rodar à mão

`python3 -I scripts/nightly-update.py [--dry-run] [--force-window] [--only mini16,mbp] [--report [--nights N]]`. `--force-window` é para ensaiar fora de 00-06h e **instala de verdade** se não houver `--dry-run`. Selftest: `bash scripts/nightly-update.selftest.sh` (47 casos com stubs e 17 mutantes em ~4 min no mini sob carga; `python3 -I scripts/test_nightly_update.py [Classe.teste ...]` roda só alguns). Para forçar de novo uma versão retida: apague a chave `<host>:<ferramenta>` de `holds` em `state.json`.

## O que foi provado ao vivo e o que não foi

Provado em 09/12 (ensaio `--dry-run` em mini64, mini16 e MBP, e a fumaça de cada ferramenta no mini): o worker viaja por ssh e roda no host; os JSON reais de `brew info/outdated`; a presença do MBP; o handshake MCP com o `@playwright/mcp` de verdade (25 ferramentas); as fumaças de brew passam hoje no mini (`gh auth status`, `bw status` incluídos).

**Não provado ao vivo** (só o selftest com stubs): `claude update` de verdade (código de saída quando já está na última), `brew upgrade` e a volta por quarentena num keg real, `npm install` e `playwright install chromium` reais, a chamada `claude -p` por ssh no MBP/mini16. A volta do brew foi lida no fonte (`resolve_latest_keg`), não executada. A primeira noite real é o teste: olhe `morning-line.txt` e o jsonl na manhã seguinte.

## Achados do ensaio de 09/12

- **MBP: `brew update` falha** (Command Line Tools desatualizadas, pede Software Update). O job segue com o índice velho e avisa no resumo; um `brew upgrade` lá provavelmente falha também. Quem resolve é gente: atualizar as CLT no MBP.
- **mini: o chromium do `@playwright/mcp` não está baixado** (a fumaça de hoje falha com «Executable doesn't exist»; o cache tem as revisões 1223/1228 e o pacote pede outra). A primeira noite roda `playwright install chromium` e deve consertar.
- mini16 e MBP estão bem atrás (gh 2.92/2.98, git 2.54, claude 2.1.340/2.1.299, bitwarden-cli 2026.4/2026.3): a primeira noite atualiza muita coisa de uma vez nelas, e `python@3.13/3.14` podem mexer em quem usa o python do brew (conferir o SDK do security-guidance depois: ga-j4r9o8).
