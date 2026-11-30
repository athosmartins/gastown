# Mini 64: inventário de dependências de máquina

Gerado por scripts/mini64/inventario.sh em 2026-11-29T22:33:51Z UTC no host Athoss-Mac-mini.local, SÓ LEITURA. «não apurado» = a sonda não conseguiu responder (e a seção diz por quê); «nenhum» = respondeu vazio. 0 linha(s) com cara de segredo foram suprimidas. Rode de novo quando a máquina mudar.

## Contents

• Resumo
• 1. Máquina e rede
• 2. TCC e Acesso Total ao Disco
• 3. Command Line Tools e Python
• 4. Drivers de sistema (WCH.CN das placas)
• 5. Placas USB e celulares (A03)
• 6. Chaves e hosts ssh
• 7. LaunchAgents do usuário (~/Library/LaunchAgents)
• 8. LaunchDaemons do sistema e sudoers
• 9. Homebrew
• 10. Portas em escuta (TCP)
• 11. Keychain e segredos (só NOMES, nunca valores)
• 12. Contas Claude (só quais)
• 13. Google Drive (File Provider)
• 14. bw serve (Bitwarden)
• 15. Energia (pmset)
• Checklist: o que refazer à mão no mini novo


## Resumo

| seção | estado |
|---|---|
| 1. Máquina e rede | parcial: 3 não apurado(s) |
| 2. TCC e Acesso Total ao Disco | parcial: 2 não apurado(s) |
| 3. Command Line Tools e Python | ok |
| 4. Drivers de sistema (WCH.CN das placas) | ok |
| 5. Placas USB e celulares (A03) | parcial: 1 não apurado(s) |
| 6. Chaves e hosts ssh | ok |
| 7. LaunchAgents do usuário (~/Library/LaunchAgents) | ok |
| 8. LaunchDaemons do sistema e sudoers | ok |
| 9. Homebrew | ok |
| 10. Portas em escuta (TCP) | ok |
| 11. Keychain e segredos (só NOMES, nunca valores) | parcial: 1 não apurado(s) |
| 12. Contas Claude (só quais) | ok |
| 13. Google Drive (File Provider) | ok |
| 14. bw serve (Bitwarden) | parcial: 1 não apurado(s) |
| 15. Energia (pmset) | ok |

## 1. Máquina e rede

- sessão do launchd (Aqua = Terminal do usuário; Background = tmux do gc, onde Keychain e TCC podem responder diferente): `Background`
- hostname: `Athoss-Mac-mini.local`
- ComputerName: `Athos’s Mac mini`
- LocalHostName: `Athoss-Mac-mini`
- HostName: (não definido)
- macOS: `ProductName:		macOS ProductVersion:		26.6.1 BuildVersion:		25G76`
- modelo · chip · RAM (bytes): `Mac16,10 Apple M4 17179869184`
- arquitetura: `arm64`
- disco dos dados: `Filesystem      Size    Used   Avail Capacity iused ifree %iused  Mounted on /dev/disk3s5   228Gi   186Gi   5.6Gi    98%    5.5M   59M    9%   /System/Volumes/Data`
- portas de rede (nome · dispositivo · MAC; o MAC é o que vai na reserva DHCP do roteador):
```
Hardware Port: Ethernet
Device: en0
Ethernet Address: 1c:f6:4c:65:fd:f9
Hardware Port: Ethernet Adapter (en5)
Device: en5
Ethernet Address: 36:1b:68:b2:dd:86
Hardware Port: Ethernet Adapter (en6)
Device: en6
Ethernet Address: 36:1b:68:b2:dd:87
Hardware Port: Ethernet Adapter (en7)
Device: en7
Ethernet Address: 36:1b:68:b2:dd:89
Hardware Port: Thunderbolt Bridge
Device: bridge0
Ethernet Address: 36:43:3f:e3:aa:c0
Hardware Port: Wi-Fi
Device: en1
Ethernet Address: 1c:f6:4c:72:7d:83
Hardware Port: Thunderbolt 1
Device: en2
Ethernet Address: 36:43:3f:e3:aa:c0
Hardware Port: Thunderbolt 2
Device: en3
Ethernet Address: 36:43:3f:e3:aa:c4
Hardware Port: Thunderbolt 4
Device: en4
Ethernet Address: 36:43:3f:e3:aa:cc
```
- en0: sem IPv4
- IPv4 de en1: `192.168.3.44`
- en2: sem IPv4
- en3: sem IPv4
- **não apurado**: networksetup -getinfo MT65xx Preloader 2: formato inesperado
- **não apurado**: networksetup -getinfo MT65xx Preloader: formato inesperado
- **não apurado**: networksetup -getinfo Model 100: formato inesperado
- serviço `Ethernet`: DHCP Configuration;
- (+4 serviços de rede não consultados; só os 4 primeiros)

## 2. TCC e Acesso Total ao Disco

Binários e apps que a cidade usa (caminho · versão); no mini novo cada um precisa das permissões da tabela mais abaixo:

- python3 → `/opt/homebrew/bin/python3` · Python 3.14.5
- node → `/opt/homebrew/bin/node` · v22.22.3
- adb → `/opt/homebrew/bin/adb` · Android Debug Bridge version 1.0.41
- dolt → `/opt/homebrew/bin/dolt` · dolt version 2.3.1
- gc → `/opt/homebrew/bin/gc` · engwin-20261023
- bd → `/Users/athos/.local/bin/bd` · bd version 1.1.0 (861fd98b9)
- claude → `/Users/athos/.local/bin/claude` · 2.1.332 (Claude Code)
- tmux → `/opt/homebrew/bin/tmux` · tmux 3.7c
- sshd → /usr/sbin/sshd (do sistema; o TCC dele aparece como sshd ou sshd-keygen-wrapper)
- Terminal.app `2.15`
- iTerm.app `3.6.11`

Concessões já dadas (auth_value=2 no TCC.db; só linhas de binário ou app da cidade):
- **não apurado**: /Users/athos/Library/Application Support/com.apple.TCC/TCC.db: sqlite3 falhou (rc=1: Error: unable to open database "/Users/athos/Library/Application Support/com.apple.TCC/TCC.db": authorization denied). Sem Acesso Total ao Disco este processo não lê o TCC.db: abra Ajustes ▸ Privacidade e Segurança ▸ Acesso Total ao Disco e anote a lista à mão
- **não apurado**: /Library/Application Support/com.apple.TCC/TCC.db: sqlite3 falhou (rc=1: Error: unable to open database "/Library/Application Support/com.apple.TCC/TCC.db": authorization denied). Sem Acesso Total ao Disco este processo não lê o TCC.db: abra Ajustes ▸ Privacidade e Segurança ▸ Acesso Total ao Disco e anote a lista à mão

## 3. Command Line Tools e Python

- Command Line Tools: `26.6.0.0.1781586589`
- xcode-select -p: `/Library/Developer/CommandLineTools`
- pythons (caminho · versão · plists que o citam direto):
  - `/Library/Developer/CommandLineTools/usr/bin/python3` · Python 3.9.6 · 0 plist(s)
  - `/Users/athos/.property-scrapers/runtime/main/venv/bin/python3` · Python 3.11.15 · 3 plist(s)
  - `/Users/athos/.pyenv/versions/3.11.5/bin/python3` · Python 3.11.5 · 3 plist(s)
  - `/Users/athos/gt/traco-bim/.venv/bin/python` · Python 3.14.5 · 3 plist(s)
  - `/Users/athos/gt/whatsapp_automation/venv/bin/python` · Python 3.14.5 · 39 plist(s)
  - `/Users/athos/gt/whatsapp_automation/venv/bin/python3` · Python 3.14.5 · 60 plist(s)
  - `/Users/athos/gt/whatsapp_automation/venv/bin/python3.14` · Python 3.14.5 · 11 plist(s)
  - `/opt/homebrew/bin/python3` · Python 3.14.5 · 62 plist(s)
  - `/opt/homebrew/bin/python3.11` · Python 3.11.15 · 5 plist(s)
  - `/opt/homebrew/opt/python@3.14/bin/python3.14` · Python 3.14.5 · 3 plist(s)
  - `/usr/bin/python3` · Python 3.9.6 · 71 plist(s)
  - `/usr/local/bin/python3`: não existe nesta máquina
  - (+4 caminhos de python citados pelos plists não listados; só os 10 mais citados)
- plists de ~/Library/LaunchAgents com argumento python SEM caminho (o PATH do launchd decide, em geral /usr/bin/python3 = o das CLT; comando dentro de bash -c não é decomposto; dos plists de /Library só o nome é listado): 7 python3;
- caminhos de python citados dentro dos wrappers dos plists (488 lidos, 4 citados e ausentes; texto, não resolvido):
```
92 /venv/bin/python3
9 /usr/bin/python3
7 /opt/homebrew/bin/python3
6 /.venv/bin/python
5 /venv/bin/python
5 /bin/python
4 /voicebot-venv/bin/python
3 /python
2 /venv/bin/python3.14
2 /opt/homebrew/bin/python3.11
2 /Users/athos/gt/whatsapp_automation/venv/bin/python3.14
1 /usr/bin/python3.
1 /jq/python3
1 /gt-remote/venv-wa/bin/python
1 /git/python3
1 /curl/python3
1 /bin/python3
1 /Users/athos/gt/whatsapp_automation/venv/bin/python3
1 /Users/athos/gt/whatsapp_automation/venv/bin/python
1 /.gc/recall-venv/bin/python3
```

## 4. Drivers de sistema (WCH.CN das placas)

- extensões de sistema: nenhuma da WCH entre as listadas (apurado)
- kexts: nenhum da WCH entre os carregados (apurado)
- portas seriais (/dev/cu.*, só nomes):
```
cu.Bluetooth-Incoming-Port
cu.debug-console
cu.usbmodemR9QN70820GW2
cu.usbmodemR9QT9004XPF2
cu.usbmodemR9XY605P8MP2
cu.usbmodemRXCT1013CTH2
```

## 5. Placas USB e celulares (A03)

- **não apurado**: system_profiler SPUSBDataType: formato inesperado
- celulares no adb (8; serial mascarado nos 4 últimos)
```
…0835 · device · moto_g22
…7463 · device · moto_g32
…TOJV · device · 5033E
…20GW · device · SM_A107M
…4XPF · device · SM_A037M
…P8MP · device · SM_A065M
…3CTH · device · SM_N981B
…XZ4P · device · moto_g32
```
- A03 visível no adb: 1 (o esperado é 0: a placa do A03 fica desligada)

## 6. Chaves e hosts ssh

- nomes em ~/.ssh (conteúdo de chave privada NÃO é lido):
```
agent
authorized_keys
cm
config
config.bak-20261018-mbp
google_compute_engine
google_compute_engine.pub
google_compute_known_hosts
hetzner_dados_ingest
hetzner_dados_ingest.pub
hetzner_ops
hetzner_ops.pub
hetzner_teste_urblink
hetzner_teste_urblink.pub
id_ed25519
id_ed25519.pub
known_hosts
known_hosts.old
```
- google_compute_engine.pub: 3072 SHA256:a9XUhuLwKsuJ1dINnB23QEn+tDjerluVF/BRMp+Aif4 (RSA)
- hetzner_dados_ingest.pub: 256 SHA256:FjPEIhIXBudncY722w51XZrEF+tp+wSJyKbmUB85PSs (ED25519)
- hetzner_ops.pub: 256 SHA256:cx0cEMgS3ncKE9+ftKK1PNqkvAVzZXpgzE5rVAZkI7s (ED25519)
- hetzner_teste_urblink.pub: 256 SHA256:3ukQedKvFrnGZQ0fjm+KaOWGdjSE6ogqsjdutxIr6qs (ED25519)
- id_ed25519.pub: 256 SHA256:CjE57VObOSB/8/9wlvJ6CqlNE8n4CwfSqKGIRc8yvww (ED25519)
- chaves que entram NO mini (authorized_keys; o comentário diz de qual máquina): 1 entrada(s)
```
256 SHA256:sN6QCJAQDmQL7mnm0yy+1S3ZCX2YlWEI0KzLPIfNrRE athosmartins@gmail.com (ED25519)
```
- hosts em que o mini confia (known_hosts; entradas com hash não têm nome): 10 entrada(s)
```
256 SHA256:3ZqQC3JHFoM9vMmHdxk14svM0TYvlAWzKRAFvYYNm90 athoss-macbook-pro (ED25519)
3072 SHA256:QOWxUmWHfcmASUJzfyhH9ZLpJSkN5rBr7+AEhk6QZCo athoss-macbook-pro (RSA)
256 SHA256:wEhZbjUykNdbgirkNyYfwSqJGnEnxfn8BeiGVHCe3AQ athoss-macbook-pro (ECDSA)
256 SHA256:3ZqQC3JHFoM9vMmHdxk14svM0TYvlAWzKRAFvYYNm90 100.125.52.71 (ED25519)
256 SHA256:3ZqQC3JHFoM9vMmHdxk14svM0TYvlAWzKRAFvYYNm90 athoss-macbook-pro.local (ED25519)
256 SHA256:3ZqQC3JHFoM9vMmHdxk14svM0TYvlAWzKRAFvYYNm90 192.168.3.30 (ED25519)
256 SHA256:mufBfzT0QueuQ2XNaTfnIUg4PM2SWjaRjULzK+NWAJo 2.31.41.222 (ED25519)
3072 SHA256:Ak+yaLObhliHbg77tUv6cMRSy7/uWR7pzqTWCgTf7kM 2.31.41.222 (RSA)
256 SHA256:+NusMnvJDBSCAXIwbsfRJQGdQNF3GKKb5dy5z5/ra/Q 2.31.41.222 (ECDSA)
3072 SHA256:ZnOcphy2ppfnY87WA6MN1jMHjWam1foz9oCMlSSL7as 149.78.186.104 (RSA)
```
- chave de host ssh_host_ecdsa_key.pub: 256 SHA256:ODd0AXxd9/JMpzvV7a3ZvrVzVqK4Kc9MrXyAojCNOcI (ECDSA) (é isto que o known_hosts de MBP, Hetzner e GCP guarda)
- chave de host ssh_host_ed25519_key.pub: 256 SHA256:l76eaydLMhtwyMXPzQHkPUPE+mNSnUeKuHqSN198S+o (ED25519) (é isto que o known_hosts de MBP, Hetzner e GCP guarda)
- chave de host ssh_host_rsa_key.pub: 3072 SHA256:UhJTjY1d6B5YNbzqkzdzk5nWNqVj3dnEMGyml77zpgI (RSA) (é isto que o known_hosts de MBP, Hetzner e GCP guarda)
- ~/.ssh/config (Host · HostName · Port · User · IdentityFile):
```
Host athoss-macbook-pro.local
    HostName athoss-macbook-pro
Host hetzner-teste
  HostName 2.31.41.222
  User runner
  IdentityFile ~/.ssh/hetzner_teste_urblink
Host hetzner-ops
  HostName 2.31.41.222
  User ops
  IdentityFile ~/.ssh/hetzner_ops
```
- Login remoto (systemsetup precisa de admin; sem ele isto sai não apurado): `You need administrator access to run this tool... exiting!`

## 7. LaunchAgents do usuário (~/Library/LaunchAgents)

- 572 plists lidos (0 em formato binário: só o nome do arquivo). Prefixos da cidade levam *; «desabilitados» = override do launchctl; «Disabled» = chave no plist.

| prefixo | plists | desabilitados | carregados | Disabled no arquivo |
|---|---|---|---|---|
| com.whatsapp * | 256 | 5 | 251 | 0 |
| com.gascity * | 139 | 2 | 137 | 0 |
| com.urblink * | 104 | 1 | 102 | 0 |
| br.urblink * | 15 | 3 | 12 | 0 |
| com.athos * | 13 | 0 | 11 | 1 |
| com.scrapers | 13 | 0 | 12 | 0 |
| com.gastown | 10 | 1 | 9 | 0 |
| com.phoneproxy | 5 | 2 | 3 | 0 |
| com.google | 3 | 1 | 0 | 0 |
| com.realestate | 2 | 0 | 2 | 0 |
| com.peter | 2 | 0 | 1 | 0 |
| com.lexbh | 2 | 0 | 2 | 0 |
| org.freedesktop | 1 | 0 | 1 | 0 |
| com.whatsapp-automation | 1 | 0 | 1 | 0 |
| com.thies | 1 | 0 | 1 | 0 |

(+5 prefixos omitidos; os da cidade vêm primeiro)

- desabilitados pelo launchctl entre os plists da pasta (até 40):
```
br.urblink.construtoras
br.urblink.empresas
br.urblink.motherduck-dashboard
com.gascity.city-night-window
com.gascity.reconciler-stall-detector
com.gastown.property-scrapers-crew
com.google.GoogleUpdater.wake
com.phoneproxy.relay
com.phoneproxy.relay-a10s
com.urblink.zapic-gost
com.whatsapp.analytics-dashboard
com.whatsapp.clientes-dashboard
com.whatsapp.procob-dashboard
com.whatsapp.transcription
com.whatsapp.webhook-receiver
```

## 8. LaunchDaemons do sistema e sudoers

- /Library/LaunchDaemons: 6 plist(s), 3 com prefixo da cidade:
```
com.athos.reboot-once-0700.plist
com.gascity.disk-snapshot-guard.plist
com.gascity.nightly-reboot.plist
```
- /Library/LaunchAgents (nomes):
```
com.google.keystone.agent.plist
com.google.keystone.xpcservice.plist
com.logi.optionsplus.plist
com.logitech.LogiRightSight.Agent.plist
```
- desabilitados no domínio system: 3
- /etc/sudoers.d (só nomes; o conteúdo NÃO é lido): nenhum (o comando respondeu vazio)

## 9. Homebrew

- brew leaves:
```
awscli
bash
beads
bitwarden-cli
blueutil
cliclick
cloudflared
coreutils
flock
gh
ghidra
git
git-filter-repo
go
hcloud
hex-inc/hex-cli/hex
htop
jq
libredwg
node@22
openjdk@17
pandoc
pipx
poppler
potrace
pyenv
pytest
python@3.11
python@3.12
python@3.13
rclone
restic
ripgrep
scrcpy
shellcheck
sleepwatcher
tesseract-lang
tippecanoe
tmux
tree
(+2 linhas omitidas)
```
- brew casks:
```
android-platform-tools
blackhole-2ch
brave-browser
font-inter
gcloud-cli
google-chrome
ungoogled-chromium
```

## 10. Portas em escuta (TCP)

Só nome do processo e porta. Sem sudo o lsof enxerga só os processos deste usuário (daemons de root, como o sshd, ficam de fora).
```
2293 · sshd
4723 · node
5000 · ControlCenter
5001 · Python
5037 · adb
5050 · Python
5599 · Python
5600 · Python
7000 · ControlCenter
7265 · Raycast
7679 · Google Drive
7842 · Python
7843 · Python
8081 · Python
8082 · Python
8084 · Python
8085 · Python
8086 · Python
8088 · ssh
8090 · Python
8095 · Python
8096 · Python
8097 · Python
8098 · Python
8099 · Python
8109 · Python
8199 · Python
8200 · Python
8202 · Python
8203 · Python
8204 · Python
8206 · Python
8207 · Python
8208 · Python
8209 · Python
8372 · gc-1.1.1-engwin1023
8765 · Python
8766 · Python
8767 · Python
8768 · Python
(+22 linhas omitidas)
```

## 11. Keychain e segredos (só NOMES, nunca valores)

- varridas 25 raízes de código (177 candidatas ausentes, não contadas); os nomes saem do TEXTO do código e não provam que o item existe:
- itens do Keychain que o código cita (-s NOME; nome montado por variável fica de fora, as contas Claude estão na seção 12): referências · nome · no Keychain · classe de acesso (final «u» = ThisDeviceOnly, NÃO migra):
  - 2× `Claude Code-credentials` · presente · classe de acesso não apurada
  - 1× `Item-%s` · ausente
  - 1× `Device-Only-Item` · ausente
- itens do cofre que o código pede ao comando secret (nomes; o cofre NÃO é consultado):
```
76 motherduck-token
46 pipedrive-api-key
21 deepseek-api-key
6 google-sheets
4 google_api_key_json
4 deepgram-api-key
4 carto-api-key
4 bearer
4 anti-captcha
2 whapi-channel-a-token
2 wavoip-device-token-g35-business
2 wa-auto-response-admin-token
2 ntfy-access-token
2 hex-api-token
2 google-sheets-service-account
2 google-maps-api-key
2 elevenlabs-api-key
2 claude-oauth-token-
2 Athos
1 whapi-token
1 token
1 k
1 Hetzner
```

## 12. Contas Claude (só quais)

- claude: `2.1.332 (Claude Code)`
- por pasta de conta: e-mail do perfil · .credentials.json · item do Keychain (nome derivado do caminho absoluto) · presença:
  - `.claude` · terrenos.incorporacoes@gmail.com · .credentials.json existe · `Claude Code-credentials` · presente
  - `.gastown/claude-pool-cred` · sem .claude.json · .credentials.json existe · `Claude Code-credentials-50adeaf1` · presente
  - `.gastown/claude-accounts/athosb85` · athosb85@gmail.com · sem .credentials.json · `Claude Code-credentials-3839ec1f` · presente
  - `.gastown/claude-accounts/athoscrypto` · athoscrypto@gmail.com · sem .credentials.json · `Claude Code-credentials-1b9e5c89` · presente
  - `.gastown/claude-accounts/terrenos` · terrenos.incorporacoes@gmail.com · sem .credentials.json · `Claude Code-credentials-449cf556` · presente
  - `.gastown/claude-accounts/throw.away.amb` · throw.away.amb@gmail.com · sem .credentials.json · `Claude Code-credentials-d0aeaa6c` · presente

## 13. Google Drive (File Provider)

- Google Drive.app: `134.0`
- Google Drive: rodando
- extensões File Provider do Google:
```
     com.google.drivefs.fpext(134.0)
```
- pontos de montagem que o código espera sob ~/Library/CloudStorage (lidos do CÓDIGO; a pasta NÃO é aberta, porque dispara o aviso de TCC):
```
GoogleDrive-...
GoogleDrive-athos
GoogleDrive-athos@example
GoogleDrive-athos@example.test
GoogleDrive-athosmartins@gmail.com
GoogleDrive-canary@example.test
GoogleDrive-x@example.com
```

## 14. bw serve (Bitwarden)

- **não apurado**: bw: bw estourou o prazo
- rodando agora (só porta e hostname; o resto da linha de comando não é copiado):
```
bw serve --port 18587 --hostname 127.0.0.1
```
- plists de ~/Library/LaunchAgents (não os de /Library) com «bw serve» direto nos argumentos: nenhum
- wrappers de plist que sobem «bw serve»: bw-serve-foreground.sh motherduck_sync_daemon.py classification-dashboard-wrapper.sh credits-balances-collector-wrapper.sh cadastro_dolt_coverage_cache.py documentos_unicos_coverage_cache.py hex_job_monitor.py owner_consolidator_coverage_cache.py 

## 15. Energia (pmset)

- pmset -g custom:
```
AC Power:
 Sleep On Power Button 1
 autorestartatconnect 0
 lowpowermode         0
 standby              0
 ttyskeepawake        1
 powernap             0
 womp                 1
 displaysleep         60
 networkoversleep     0
 sleep                0
 tcpkeepalive         1
 autorestart          1
 disksleep            0
 SleepServices        0
```
- pmset -g sched (ligar, desligar ou acordar agendado): nenhum (o comando respondeu vazio)

## Checklist: o que refazer à mão no mini novo

Nada daqui roda sozinho: a ordem de carga e a chave de espera são das fatias .2 e .5. Marque um item só depois de ver no mini novo o MESMO valor que este inventário mostra.

1. [ ] Nome: Ajustes do Sistema ▸ Geral ▸ Compartilhamento ▸ Nome do computador = «Athos’s Mac mini» e Nome do host local = «Athoss-Mac-mini».
2. [ ] IP de LAN: no roteador, mover a reserva DHCP de 192.168.3.44 (MAC atual 1c:f6:4c:72:7d:83) para o MAC do mini novo (Ajustes ▸ Rede ▸ Ethernet ▸ Detalhes ▸ Hardware).
3. [ ] Energia, no Terminal do mini novo (valores do mini atual):
   - `sudo pmset -c standby 0`
   - `sudo pmset -c ttyskeepawake 1`
   - `sudo pmset -c powernap 0`
   - `sudo pmset -c womp 1`
   - `sudo pmset -c displaysleep 60`
   - `sudo pmset -c sleep 0`
   - `sudo pmset -c tcpkeepalive 1`
   - `sudo pmset -c autorestart 1`
   - `sudo pmset -c disksleep 0`
4. [ ] Command Line Tools: Terminal ▸ `xcode-select --install` ▸ Instalar. Depois `python3 --version` deve dar «Python 3.9.6» (CLT do mini atual: 26.6.0.0.1781586589).
5. [ ] Acesso Total ao Disco: Ajustes ▸ Privacidade e Segurança ▸ Acesso Total ao Disco ▸ + ▸ ⌘⇧G ▸ colar o caminho ▸ Abrir, para CADA binário da seção TCC (python3, node, adb, dolt, gc, bd, claude, tmux, sshd, Terminal/iTerm). Repetir em Automação, Acessibilidade e Gravação de Tela se a tabela listar.
6. [ ] Driver WCH.CN: instalar o driver serial da WCH (pacote do fabricante), Ajustes ▸ Privacidade e Segurança ▸ Permitir a extensão ▸ reiniciar; com as placas ligadas (a do A03 NÃO), `ls /dev/cu.wchusbserial*` tem de listar as portas da seção Drivers.
7. [ ] Chaves de host do ssh: as impressões estão na seção ssh. Ou copiar /etc/ssh/ssh_host_* do mini atual para o novo (sudo, dono root, 600 nas privadas, depois reiniciar o sshd) ANTES do corte, ou em MBP, Hetzner e GCP rodar `ssh-keygen -R 192.168.3.44` e `ssh-keygen -R Athoss-Mac-mini.local` (e o nome ou porta que cada um usa) e aceitar a chave nova.
8. [ ] LaunchDaemons e sudoers: recriar os arquivos que a seção LaunchDaemons lista, dono root:wheel, e só carregar na ordem da fatia .2 (o conteúdo de sudoers.d NÃO foi lido: copiar do mini atual com visudo -c).
9. [ ] Keychain: para cada item «ausente» da seção Keychain refazer a gravação; os «ThisDeviceOnly: SIM» NÃO migram nem com o Assistente.
10. [ ] A03: a placa do A03 continua DESLIGADA no mini novo; só religar com ordem do Athos (bead ga-ke5w2ie.15).
11. [ ] bw serve: `bw login` e `bw unlock` no mini novo; recarregar o job que sobe o serve na porta da seção bw serve (depois da chave de espera).
12. [ ] Contas Claude: para cada pasta da seção Contas Claude, `claude auth login --email <e-mail da linha>` com CLAUDE_CONFIG_DIR apontando para a pasta; conferir que o item do Keychain da linha ficou «presente».
13. [ ] Google Drive: instalar o Google Drive para computador, entrar com a conta do código, Ajustes ▸ Privacidade e Segurança ▸ Arquivos e Pastas ▸ conferir o acesso; o ponto de montagem em ~/Library/CloudStorage tem de ter o mesmo nome da seção Google Drive.
