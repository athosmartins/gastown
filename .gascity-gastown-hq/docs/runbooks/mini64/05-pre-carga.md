# Mini 64: pré-carga diurna (dia da chegada, ter 01/12) · runbook

## Contents

• O que mudou no calendário · Decisão: o Assistente desloga o mini antigo · Quem faz o quê
• Véspera (seg 30/11, Mayor, no antigo) · Passo a passo da pré-carga · Energia, login automático e FileVault (Ajustes, Athos)
• Conferência de fim de dia · FALTA

Fatia .5 do programa ga-ke5w2ie (bead ga-ke5w2ie.5). Objetivo da bead: a noite do corte vira só delta (Dolt, `.gc`, dados do WA, repos). Base: `01-inventario.md` (o que não migra sozinho), `02-espera-e-camadas.md` (a chave de espera), `03-go-nogo.md` (o ensaio) e `04-aposentar.md` (o `plano`). A noite em si é o `06-corte.md`.

## O que mudou no calendário

- Plano original (grill de 25/11, ga-ke5w2ie): pré-carga em D-3 e corte na noite de sábado→domingo.
- **Decisão do Athos em 29/11** (comentários de ga-ke5w2ie.5 e .6): «primeira madrugada possível, nem precisa ser fim de semana». O mini chega na **terça 01/12**, a pré-carga é **no mesmo dia** e o corte é na **madrugada 01→02/12** se o ensaio da pré-carga der verde (ver «Conferência de fim de dia»); senão, na madrugada seguinte. Prazo do go/no-go 04:30 e WhatsApp no ar até 07:00 seguem.
- Onde `README.md`, `02` e `04` dizem «D-3», leia «dia da chegada (01/12)».

## Decisão: o Assistente desloga o mini antigo

- **Fato:** no Mac de ORIGEM o Assistente de Migração fecha os apps e encerra a sessão do usuário antes de copiar (procedimento da Apple; relatos em [discussions.apple.com/thread/254897232](https://discussions.apple.com/thread/254897232)). Sem sessão, os ~540 LaunchAgents do mini 16 param: Dolt, motor, envios do WhatsApp e o próprio tmux do Mayor. Quando termina, ele volta à tela de login, e **só um login à mão traz a cidade de volta** (o login automático só vale no boot).
- **Não medido:** quanto dura a cópia. O disco do 16 tem ~185 GB ocupados (`01-inventario.md` §1); pelo cabo Thunderbolt entre os dois minis, estimativa de 1 a 2 h.
- **Decisão do Athos (ga-ke5w2ie.5, comentário de 30/11, AskUserQuestion):** «Cópia de dia em 01/12, troca 01→02». O Assistente roda de dia em 01/12 com o Athos presente; WhatsApp, painéis e gate ficam fora ~1–2 h em horário comercial (exceção aceita por ele à regra «fora só 00h–07h»); o corte segue na madrugada 01→02. Alternativas recusadas: cópia às 00h de 01→02 com corte 02→03; sem Assistente (rsync).
- Antes de começar a cópia: avisar as crews (o logout corta o trabalho em voo). **Não** ligar a chave de espera no 16: `02` proíbe (`espera.sh ligar --aplicar` tira os plists do login, e quando o Athos entrar de novo no 16 a cidade não sobe). Envio e backup em voo são cortados pelo logout; a fila fica no banco.

## Quem faz o quê

**Athos, com as mãos (o mínimo; nada de Terminal nem sudo):**

| # | Quando | O quê | Tempo |
|---|---|---|---|
| A1 | chegada | ligar o mini novo na tomada, no monitor/teclado (switch KVM) e no cabo Thunderbolt até o mini 16. **Sem cabo de rede e sem Wi-Fi** | 5 min |
| A2 | passo 2 | cliques do Assistente nas duas máquinas; no mini novo, «Não ativar» no FileVault | 10 min + espera |
| A3 | fim da cópia | entrar de novo no mini 16 (senha) para a cidade voltar | 1 min |
| A4 | passo 3 | no mini novo: Ajustes ▸ Geral ▸ Compartilhamento ▸ ligar **Login Remoto**; e a seção «Energia, login automático e FileVault» | 10 min |
| A5 | passo 4 | Menu Apple ▸ Reiniciar no mini novo, quando o Mayor pedir | 1 min |
| A6 | passo 5 | ligar o cabo de rede no mini novo, quando o Mayor pedir | 1 min |
| A7 | passo 6 | Ajustes ▸ Privacidade e Segurança ▸ **Acesso Total ao Disco**: + para cada binário da lista do passo 6 | 10 min |
| A8 | passo 6 | no roteador: reserva DHCP **nova** para o MAC do mini novo (o 192.168.3.44 fica com o 16) | 5 min |
| A9 | só se pedir | clicar «Instalar» das Command Line Tools; entrar no Google Drive; login de conta Claude no navegador | 0–15 min |

**Mayor:** todo o resto, por ssh do mini 16 para o novo (pelo cabo Thunderbolt até o passo 5, pela LAN depois). Os `sudo pmset` do checklist 3 de `01-inventario.md` **não** são rodados: viram os cliques da seção «Energia» (o Athos não roda sudo, e nenhum LaunchDaemon root do 16 roda `pmset`: os três da cidade, `01-inventario.md` §8, são reboot noturno, guarda de snapshot e um reboot único já vencido em 08/08).

## Véspera (seg 30/11, Mayor, no antigo)

Tudo só leitura, menos o item da chave ssh:

```bash
cd ~/gt/.gascity-gastown-hq
bash scripts/mini64/inventario.sh && git diff --stat docs/runbooks/mini64/01-inventario.md   # foto nova
bash scripts/mini64/espera.sh status                     # 02, passo 1: "NÃO movidos" e "Sem linha própria"
bash scripts/mini64/aposentar-servidor.sh plano | less   # 04: ler FICAM RODANDO
GONOGO_DISCO_MIN_MB=4096 GONOGO_SWAP_MAX_MB=8192 bash scripts/mini64/go-nogo.sh --espera desligada   # 03, ensaio
crontab -l > ~/.mini64-crontab.salvo && wc -l ~/.mini64-crontab.salvo   # a espera NÃO cobre o cron (10 linhas ativas em 30/11)
```

- **Chave ssh entre os dois minis:** o `authorized_keys` do 16 tem 1 entrada, que não é a chave do próprio mini (`01-inventario.md` §6). Acrescente a `~/.ssh/id_ed25519.pub` do 16 ao `~/.ssh/authorized_keys` dele, **antes** do Assistente: ela migra junto e o 16 passa a entrar no novo (e o novo no 16) com a mesma chave.
- Conferir que `~/.android/adbkey` existe no 16 (existe em 30/11): ele migra, e os celulares reconhecem o mini novo sem pedir «Permitir» de novo.

## Passo a passo da pré-carga

1. **(A1) Ligar o mini novo isolado.** Na configuração inicial: em Wi-Fi, «Outras opções de rede ▸ Meu computador não se conecta à internet». O único cabo de dados é o Thunderbolt até o 16.
2. **(A2/A3) Assistente de Migração.** No novo: «De um Mac». No 16: Aplicativos ▸ Utilitários ▸ Assistente de Migração ▸ «Para outro Mac». Marcar o usuário `athos`, Aplicativos e Outros arquivos; **desmarcar «Computador e Ajustes de Rede»** (traz o nome e a rede do 16; o nome é trocado só no corte, ver `06-corte.md`). Nome provisório do novo: `Athoss-Mac-mini-64`. No fim, Athos entra no 16 de novo; o Mayor confere `launchctl list | grep -c com.whatsapp` e roda `python3 scripts/imparavel-check.py` lá.
3. **(A4) Primeiro login no novo.** Os ~540 plists carregam neste login (risco 2 do épico): sem rede, nada sai. Athos liga o Login Remoto e faz a seção «Energia, login automático e FileVault». O Mayor entra pelo cabo: `ssh athos@Athoss-Mac-mini-64.local` (link local do Thunderbolt Bridge).
4. **Chave de espera (02, passo 2).** No novo:

   ```bash
   cd ~/gt/.gascity-gastown-hq
   bash scripts/mini64/espera.sh ligar                                   # prévia: conferir a lista
   bash scripts/mini64/espera.sh ligar --aplicar --confirmo mini-novo    # rc 3: ler as linhas do próprio comando (stderr)
   ```

   rc 3 tem duas causas e só uma é esperada (`02`, «Saídas»): linhas `AVISO` de job já carregado no login (esperado aqui; o reboot resolve) e linhas «não consegui mover» (plist que ficou fora da espera: rodar de novo antes do reboot). Ler as duas famílias de linha na saída do próprio `ligar`; o `status` não as repete.

   **(A5)** Athos reinicia o novo (ainda sem rede); com o login automático ele volta sozinho. Depois: `espera.sh status` até `ligada` (`plists-soltos` → rodar o `ligar --aplicar --confirmo mini-novo` de novo). Fora da espera, conferir à mão: `ls /Library/LaunchDaemons` (o `com.gascity.nightly-reboot` de root, se migrou, drena e reinicia o novo a partir das 23:00, ver `06-corte.md`); `crontab -l` igual ao `~/.mini64-crontab.salvo` do 16 → esvaziar com `crontab -r` só depois de conferir que a cópia salva tem as mesmas linhas (volta na camada 5).
5. **(A6) Rede.** Só com `espera: ligada` e o cron vazio. Depois: `launchctl print gui/$(id -u) >/dev/null && echo gui-ok` **pelo ssh**: o `carregar-camada.sh` da noite precisa do domínio `gui/<uid>`; se não responder por ssh, FALTA (ver o fim).
6. **Permissões e logins, de dia** (checklist de `01-inventario.md`; marque com o mesmo valor que o inventário mostra):
   - **(A7) Acesso Total ao Disco** para: `/opt/homebrew/bin/python3`, `/opt/homebrew/bin/node`, `/opt/homebrew/bin/adb`, `/opt/homebrew/bin/dolt`, `/opt/homebrew/bin/gc`, `~/.local/bin/bd`, `~/.local/bin/claude`, `/opt/homebrew/bin/tmux`, `/usr/libexec/sshd-keygen-wrapper` (o ssh do Mayor), Terminal e iTerm (+ ▸ ⌘⇧G ▸ colar o caminho). A lista de concessões do 16 não foi lida (TCC.db sem acesso, `01` §2): esta é a lista de binários, não a de concessões.
   - **Command Line Tools e python** (Mayor): `xcode-select -p` e `/usr/bin/python3 --version` = 3.9.6 (71 plists chamam `/usr/bin/python3`, `01` §3). Faltando: `xcode-select --install` abre uma janela → A9.
   - **Driver WCH.CN:** o 16 não tem extensão nem kext da WCH (`01` §4); nada a instalar. A prova é na noite, com as placas ligadas (`ls /dev/cu.*`).
   - **Bitwarden/secret** (Mayor, no tmux da sessão gráfica, porque por ssh o Keychain pode responder «travado»): os 3 itens de partida existem? `security find-generic-password -s BitwardenAPIClientId -a athosmartins@gmail.com >/dev/null; echo rc=$?` (idem `BitwardenAPIClientSecret` e `BitwardenMasterPassword`; **nunca** `-w`). Três estados: rc 0 = presente; rc 44 com «could not be found» = respondeu e está ausente; qualquer outro rc (Keychain travado, sem sessão) = não sei, repetir no tmux da sessão gráfica, nunca contar como ausente nem presente. O `com.gastown.bw-serve` está na camada 1, então `secrets-bootstrap.sh --ensure` não acha o plist de dia: para provar, rode `bash ~/.gastown/scripts/bw-serve-foreground.sh` numa janela à parte, `secret ntfy-access-token >/dev/null && echo ok` (nunca imprima o valor) e Ctrl-C. Sem os itens: a seção «macOS Keychain» de `~/gt/SECRETS.md`.
   - **Contas Claude:** os 6 itens `Claude Code-credentials*` de `01` §12 presentes no Keychain (mesmo teste e os mesmos três estados, sem `-w`). Item ausente → `claude auth login` com o `CLAUDE_CONFIG_DIR` da pasta → A9 (clique no navegador; o código 2FA sai de `gmail-totp <e-mail>`, nunca do Athos).
   - **Google Drive:** abrir o app; se pedir login → A9. O ponto de montagem tem de ser `~/Library/CloudStorage/GoogleDrive-athosmartins@gmail.com` (`01` §13); o cron do Property Scrapers lê de lá.
   - **Chave do adb:** `ls ~/.android/adbkey` no novo. Ausente = na noite cada celular pede «Permitir» na tela (Athos).
   - **ssh:** as chaves de host do novo são outras. Não copiar `/etc/ssh/ssh_host_*` (pede sudo): no MBP, `ssh-keygen -R` dos nomes que apontam para o mini e aceitar a chave nova, na noite, depois da troca de nome (`06-corte.md`). O `~/.ssh/config` e as chaves do Hetzner migram com o usuário.
   - **(A8) IP:** nenhum código da cidade nem do WA cita `192.168.3.44` (busca em 30/11); o novo fica com reserva própria e o 16 segue com a dele.
7. **Ensaio do go/no-go no novo** (03), com a espera ligada: `bash scripts/mini64/go-nogo.sh`. De dia ele **não** dá GO por construção (Dolt, motor, painéis e túnel estão na espera, e o adb não vê celular). Verde da pré-carga = as linhas `disco`, `swap`, `espera` e `envio` em `[OK]` e as outras em `[INCERTO]`/`[NO-GO]` só pelo que ainda não carregou.

## Energia, login automático e FileVault (Ajustes, Athos)

Valores do 16 em `01-inventario.md` §15. Em Ajustes do Sistema do mini novo:

| Ajuste | Onde | Valor | pmset que cobre |
|---|---|---|---|
| Evitar o repouso automático quando o monitor estiver desligado | Energia | ligado | `sleep 0` |
| Despertar para acesso à rede | Energia | ligado (Sempre) | `womp 1` |
| Iniciar automaticamente após falta de energia | Energia | ligado | `autorestart 1` |
| Colocar discos em repouso quando possível (se a opção aparecer) | Energia | desligado | `disksleep 0` |
| Desligar o monitor quando inativo | Tela Bloqueada | 1 hora | `displaysleep 60` |
| FileVault | Privacidade e Segurança | **desativado** | (sem tela de senha no boot) |
| Iniciar sessão automaticamente como `athos` | Usuários e Grupos | ligado (fica cinza até o FileVault sair) | (login automático) |

`standby 0`, `powernap 0`, `tcpkeepalive 1` e `ttyskeepawake 1` não têm botão; com repouso desligado eles não entram em jogo. Conferência (Mayor, sem sudo): `pmset -g custom` contra `01` §15; `fdesetup status` = Off; `defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser` = athos. Por que FileVault desligado e login automático: decisão do Athos de 10/07 (o mini volta sozinho de qualquer reboot; no Apple Silicon o SSD continua cifrado pelo hardware).

## Conferência de fim de dia

O Mayor comenta em ga-ke5w2ie.5 a tabela abaixo; com tudo ✓, o corte é nesta madrugada (decisões de 29/11 e 30/11, comentários em ga-ke5w2ie.5 e .6).

| item | prova |
|---|---|
| espera | `espera.sh status` = `ligada`, e `launchctl list` sem `com.whatsapp`/`com.gascity`/`com.urblink` |
| cron | `crontab -l` vazio no novo; `~/.mini64-crontab.salvo` com as linhas do 16 |
| energia, FileVault, login automático | as três conferências da seção acima |
| Acesso Total ao Disco | foto da tela de Ajustes com os 11 itens ligados (por ssh o TCC atribui o acesso ao `sshd`, então um `ls ~/Library/Mail` pelo ssh só prova o item do ssh) |
| segredo | `secret` respondeu `ok` no teste com o serve à mão |
| contas Claude e Drive | itens do Keychain presentes; montagem do Drive listável |
| adb | `~/.android/adbkey` presente |
| gui por ssh | `gui-ok` no passo 5 |
| ensaio | go/no-go com `disco`, `swap`, `espera`, `envio` em `[OK]` |

## FALTA

- FALTA: `scripts/mini64/celulares.tsv` vazio (o go/no-go nunca dá GO); o conteúdo está na tabela de celulares de `06-corte.md` — ga-ke5w2ie.5.
- FALTA: `clientes-dashboard` `:8104` em `paineis.tsv` não carregado desde ≥24/11 (wa-ai9c1c): carregar ou tirar da lista — ga-ke5w2ie.5.
- FALTA: a espera não cobre o cron nem `/Library/LaunchDaemons` (aqui vira passo à mão) — ga-ke5w2ie.2 (follow-up).
- FALTA: se `launchctl print gui/<uid>` não responder por ssh, um jeito de o Mayor rodar as camadas dentro da sessão gráfica sem o Athos abrir o Terminal — ga-ke5w2ie.6.
