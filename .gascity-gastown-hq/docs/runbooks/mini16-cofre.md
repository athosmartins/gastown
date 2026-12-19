# Cofre aberto no mini 16 e o selo da sessão de worker · runbook

## Contents

• Estado · O buraco (medido em 19/12) · Quem usa o cofre no 16 de verdade · Opções de corte · O que o selo fecha · O que o selo NÃO fecha · Instalar e provar (Mayor) · Testes · Limites da prova

Bead ga-e0au8zj (P1, achado do wa-worker-remote-mini16-1 na wa-n5s17l.6.3.2). Este doc diz por que a regra «sem credencial no nó» não era isolamento, o que o 16 guarda e quem usa, qual corte foi escolhido e o que ele deixa aberto.

## Estado

**O selo está no código e provado; NÃO está instalado no 16.** `mini16-install.py install --apply` o grava; até lá o `claude` da sessão do 16 abre sem selo e o buraco existe. Medido em 19/12 no 16 (macOS 26.6.1), só leitura e sem chamar o `secret`: o perfil carrega, barra a porta de um cofre FALSO e o `claude` de verdade roda dentro dele (`seal-check`, 2/2). Nada do que existe no 16 foi parado: o `bw serve` e os jobs seguem como estavam.

## O buraco (medido em 19/12)

A sessão de worker roda como `athos`, o mesmo usuário do `bw serve` e dos arquivos de segredo. O que a «segura» (PATH reduzido, regras do `settings.json`, guarda de clone) são regras do `claude`, não do kernel: um teste do worker caiu no `~/.local/bin/secret` real e recebeu texto. Os caminhos, todos abertos para qualquer processo do `athos`:
- **Porta:** `bw serve --port 18587 --hostname 127.0.0.1` (processo `node`, LaunchAgent `com.gastown.bw-serve` → `~/.gastown/scripts/bw-serve-foreground.sh`). Qualquer `curl` ao loopback lê o cofre inteiro; `secret` é só um `curl` com nome.
- **Arquivos em repouso (modo 0600, dono `athos`: o modo não separa dois processos do mesmo uid):** `~/.gastown/.bw-session` (a chave de sessão do cofre destrancado), `~/Library/Application Support/Bitwarden CLI/data.json` (1,6 MB), `/tmp/.gastown-shell-env` (`write-shell-env.sh`), `~/gt/shared/config/config.json` (`render-config-json.sh`), `~/.config/rclone/rclone.conf` (`render-rclone-config.sh`). Com `.bw-session` + `data.json` o `bw` CLI abre o cofre SEM passar pela porta (inferência de como o `bw` funciona; não rodei): fechar só a porta não corta nada.
- **Keychain:** o `bw-serve-foreground.sh` lê `BitwardenAPIClientId`, `BitwardenAPIClientSecret` e `BitwardenMasterPassword` com `security find-generic-password -w`. O que o launchd consegue, outro processo do mesmo uid consegue com o mesmo binário (inferência da leitura do código; não medi e não toquei no Keychain).
- **Saídas do corte:** `tmux new-window` pelo socket do host e `ssh localhost` abrem processo SEM o que quer que se ponha na sessão; `launchctl`/`osascript` também.
- Fora do cofre mas na mesma família: `~/.config/gh/hosts.yml` (token do GitHub em texto; é o Risco 2 de `gc-session-ssh.md`, o `git push` precisa dele) e `~/.gastown/claude-accounts`, `claude-pool-cred` (não medi se a sessão os lê).

## Quem usa o cofre no 16 de verdade

Lido do código e dos plists (nenhum `secret` chamado); são 580 plists no disco e 558 labels marcados `disabled` no launchd (`print-disabled`), então o que roda é pouco (`launchctl list`, 19/12):

| Job (carregado) | Usa o cofre? | Como |
|---|---|---|
| `com.whatsapp.wa-call-bridge-mini-antigo` (ponte de ligações, 5 controllers `--live`) | **sim** | `placa_supervisor.py` e `placa_ponte.js` pedem `secret asterisk-wabridge-sip`; `voz_claude.js`, `sdr_ligar.js`, `controller.js` casam com o padrão de uso do cofre (item não extraído) |
| `com.athos.mini-restic-backup` / `-check` / `-restore-test` | **sim** | `secret restic-mini-backup-password` (04:47 diário · dom 05:13 · dia 1 05:37) |
| `~/.local/bin/notify` (usado por `com.mayor.lembrete-aws-20261005` e quem chamar) | **sim** | `secret ntfy-access-token` |
| `com.gastown.bw-serve` | é o cofre | Keychain → `bw unlock` → `.bw-session` → `bw serve`; roda `write-shell-env.sh` e `render-config-json.sh` |
| `br.urbilink.scrapers.health`, `chrome-cdp*`, `claude-history-backup`, `credit-cache-updater`, `mini16-janitor`, `lexbh.v_pipeline.*`, `android-instagram`, `mockup-server`, `no-sleep`, `placa-teste`, lembretes | não (nos scripts de entrada lidos) | o `credit-cache-updater` e os `lexbh` não foram lidos até os módulos que importam: «não achei», não «não usa» |

**Conclusão:** descarregar o `bw-serve` derrubaria a ponte de ligações, o backup restic e o `notify` do 16. O corte tem que tirar o cofre da SESSÃO, não do nó. O builder de código do 16 (dog, wa-worker, gate-reviewer, kimi) não precisa de segredo no nó: a chave da conta do pool e a do Kimi são lidas no mini 64 e injetadas no ambiente da sessão (`gc-session-ssh.md`).

## Opções de corte

| | Fecha | Custo / perde |
|---|---|---|
| **A. Selo Seatbelt no `claude` da sessão (escolhida)** | porta, arquivos em repouso, exec do `secret`/`security`/`launchctl`/`osascript`, socket do tmux, `ssh` ao loopback, o próprio selo; o kernel impõe e os filhos herdam | Não é isolamento contra quem procura fuga (lista abaixo). Não mexe em job nenhum. Reversível: reinstalar sem o selo |
| B. Usuário próprio para as sessões | tudo que é arquivo/Keychain/tmux/ssh por uid | A porta do loopback segue aberta a qualquer usuário (precisa do selo A por cima ou de um proxy com checagem de uid); migra worktrees, `gh`, ssh e o provider; mexe em `gc-session-ssh` inteiro. É o passo seguinte se o 16 for pegar trabalho mais sensível |
| C. Tirar o `bw serve` do nó | porta | Derruba ponte de ligações, restic e `notify` (tabela acima); só depois de decidir a casa deles |
| D. Mais regras de `deny` no `settings.json` | nada que um `python -c` não contorne | Regra do `claude`, não do kernel: é o que já falhou |

O selo (A) é o passo 1 de B: o mesmo perfil continua valendo quando houver usuário próprio.

## O que o selo fecha

`mini16-install.py` gera o perfil (`seal_profile`) e um `claude` selado em `~/gt-remote/seal/` (`vault-seal.sb` 0644, `claude` 0755). O bloco `mini16` entrega à sessão esse `claude` (`session_env.claude`), que faz `exec sandbox-exec -f vault-seal.sb ~/.local/bin/claude "$@"`. **Falha fechado:** sem o perfil, sem `sandbox-exec` ou com perfil que não carrega, o `claude` NÃO roda. Cada regra tem um rótulo `;; canal:` e o selftest tira uma de cada vez:

| Canal | Regra |
|---|---|
| `porta`, `ssh-local` | `network-outbound` para `localhost:18587` e `localhost:22` |
| `tmux` | `network-outbound` ao socket unix `…/tmux-<uid>/gc-remote` |
| `arq-session`, `arq-bwdata`, `arq-shellenv`, `arq-cfgjson`, `arq-rclone` | ler e escrever os 5 arquivos/pastas de segredo |
| `exec-secret`, `exec-bootstrap`, `exec-security`, `exec-launchctl`, `exec-osascript` | `process-exec*` desses binários |
| `selo-imutavel` | escrever em `~/gt-remote/seal` e mexer em `~/gt-remote` (a sessão não reescreve o perfil nem o wrapper das próximas, nem move a pasta inteira para pôr outro selo no lugar; criar filhos segue livre) |
| `persist-launchd`, `persist-shell`, `persist-codigo` | escrever onde roda código FORA do selo: `~/Library/LaunchAgents`, os 7 rc do shell, `~/.gastown` (scripts do bw-serve e do restic), `~/gt` (a árvore do servidor aposentado, com a ponte de ligações), `~/.local/bin/{notify,secret}`, `~/gt-remote/{bin,shim-bin}`, `~/gt-remote/bundle/guard` e `city/settings.json`. A sessão não escreve em nenhum deles (worktree, spool e home do bundle ficam livres) |

Só vale para quem abre pelo `claude` do provider: o comando que começa por `claude` é trocado pelo caminho do wrapper (`plan_start`); sessão de teste (`/bin/sh -c …` do `prove`) não passa pelo selo.

## O que o selo NÃO fecha

- **Keychain por API** (Security framework, sem o CLI `security`): os três itens do Bitwarden seguem legíveis por quem souber chamar a API. Fechar de verdade = usuário próprio (B) ou tirar os itens do Keychain do 16 (o `bw-serve` precisa deles para reiniciar).
- **`ssh` ao endereço tailnet do próprio 16** (`mini-16.tail707232.ts.net`): só o loopback e a porta 22 do `localhost` estão barrados. Se a chave do `athos` autoriza o 16 nele mesmo, é uma fuga; não li `~/.ssh` para saber.
- **Token do `gh`** (`hosts.yml`): a sessão precisa dele para o `git push`; é o Risco 2, decisão à parte.
- **`claude-accounts` / `claude-pool-cred`:** não medi se a sessão os lê; ficaram fora do perfil para não derrubar o login do pool.
- **Exec por caminho literal.** `security`, `launchctl` e `osascript` são barrados pelo caminho. Copiá-los para outro lugar não contorna: medido em 19/12, a cópia de `/usr/bin/security` morre com SIGKILL (rc 137) mesmo sem selo. O que contorna é programa que chame a API (Security framework, XPC do launchd, p. ex. um `ctypes` em python): esse NÃO é pego, e um job novo pelo launchd sai sem selo. Uma lista de exec só do que é permitido derrubaria a ferramenta de build; não foi feita.
- **Outro código de launchd que a sessão consiga gravar** e que não está na lista de `persist-codigo` (há 580 plists no disco; li os 22 jobs carregados, não todos os scripts que eles chamam): plantar nele sai do selo no próximo disparo do job.
- **Outros tmux:** só o socket `/private/tmp/tmux-<uid>/gc-remote` do provider é barrado. O servidor `default` ou o de outro nome, se existir no 16, não é.
- Qualquer canal que ninguém listou: o selo barra o que o perfil nomeia. Um agente que PROCURA fuga acha o próximo; ele cobre o acidente (o teste que caiu no `secret` real) e o caminho óbvio de um prompt injetado.

## Instalar e provar (Mayor)

1. `python3 -I scripts/mini16-install.py seal-check` — prova o mecanismo no 16 com um cofre falso, sem instalar (rodado em 19/12: OK).
2. `python3 -I scripts/mini16-install.py install --apply` — grava o selo (passo 2b) ANTES de trocar o bloco do host; o `.bak` de `.gc/session-ssh.json` é o caminho de volta.
3. `python3 -I scripts/mini16-install.py prove` e `seal-check --require-installed` (arquivos iguais aos do instalador e `claude --version` pelo wrapper).
4. Primeira sessão real: se o `claude` não abrir, o `exit 126` do wrapper diz qual arquivo falta. **Prova com o cofre de verdade** (opcional, decisão sua): um item-isca no cofre (`canary-mini16-selo`, valor sem uso) e uma sessão que tenta `secret canary-mini16-selo`; esperado: falha.

## Testes

- `scripts/mini16-vault-seal.selftest.sh` (38 casos, ~3 s, só macOS): cofre FALSO (servidor http no lugar do `bw serve`, iscas únicas nos 5 arquivos, `secret` e `secrets-bootstrap` de mentira, socket unix no lugar do tmux, «sshd» falso), um `claude` falso que tenta os 13 canais. Controle positivo (sem selo pega tudo), a sessão como o provider a abre, rc/argumentos/chave da conta passam, outra porta e `git` seguem, falha fechado e 14 mutantes. Foi escrito antes do conserto e falhava com as 13 iscas obtidas (repro-lock). **rc 97 = o `sandbox-exec` não aplicou (fora do macOS ou dentro de outro sandbox): não verificado, não é verde.**
- `scripts/mini16-vault-seal-bypass.selftest.sh` (28 casos, ~4 s, escrito depois da revisão de segurança de 19/12, em arquivo à parte porque o anterior é travado): as saídas `mv ~/gt-remote`, escrita em LaunchAgents/rc/código de launchd/bin do provider fechadas, o trabalho normal livre, a âncora `^` do regex do tmux honrada pelo Seatbelt (um teste com `TMUX_TMPDIR` próprio e o mesmo nome `gc-remote` NÃO é barrado) e 4 mutantes. Reprova 17 casos contra o perfil anterior.
- `scripts/mini16-install.selftest.sh` (92 casos): o grupo `seal` cobre a gravação atômica e o `claude` selado no bloco do host.

## Limites da prova

O teste usa cofre FALSO de propósito: provar com o de verdade exigiria tocar no cofre. O Seatbelt do 16 (macOS 26.6.1) foi exercitado só pelo `seal-check` (porta barrada + `claude --version` dentro do perfil), não por uma sessão completa. Seatbelt (`sandbox-exec`) é marcado como obsoleto pela Apple, mas é o que o gate já usa (`quality-gate-guard.sh`); se uma atualização do macOS o remover, o wrapper falha fechado e a sessão não abre, em vez de abrir sem selo.
