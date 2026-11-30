# Mini 64: noite do corte · runbook

## Contents

• Calendário e premissas · De onde o Mayor conduz · Linha do tempo · 1. Antes das 00:00 · 2. Aposentar o antigo · 3. Celulares e nomes (Athos)
• 4. Delta · 5. Camadas 0 a 4 · 6. Go/no-go e envios · 7. Rollback · 8. Até as 07:00 e D+1 · Celulares: checklist · FALTA

Fatia .6 do programa ga-ke5w2ie (bead ga-ke5w2ie.6). Quem conduz é o Mayor; os comandos são os das fatias .2 (`02-espera-e-camadas.md`), .3 (`03-go-nogo.md`) e .4 (`04-aposentar.md`). A pré-carga é o `05-pre-carga.md`. «Antigo» = mini 16 (M4, `Athoss-Mac-mini`); «novo» = mini 64.

## Calendário e premissas

- Plano original (grill 25/11): corte na noite de sábado→domingo, três dias depois da pré-carga. **Decisões do Athos:** 29/11, primeira madrugada possível; 30/11 (ga-ke5w2ie.5, comentário de 30/11), cópia pelo Assistente **de dia em 01/12** e troca na **madrugada ter→qua 01→02/12**. Se a conferência de fim de dia de `05-pre-carga.md` não fechou, o corte vai para a madrugada seguinte; não há outra data combinada.
- Regras desta noite: WhatsApp fora só entre 00:00 e 07:00 (a parada de ~1–2 h de dia em 01/12, para a cópia, foi a exceção aceita pelo Athos em `05`, não vale para a noite); **sem GO às 04:30 vale NO-GO** (`03`); o rollback real só existe até o 1º envio ou escrita no novo.
- Celulares: **decisão do grill de 25/11 (ga-ke5w2ie): os 8 celulares vão para o mini 64 por USB direto**; o hub o Athos já tem (comentário de 29/11 em ga-ke5w2ie.6). O que muda de máquina são os cabos dos hubs, não os celulares.
- Antes de começar: a conferência de fim de dia da pré-carga comentada em ga-ke5w2ie.5 e o cabo Thunderbolt entre os dois minis ainda ligado (é por ele que passa o delta).

## De onde o Mayor conduz

Uma ordem só, para não ficar sem condutor quando o motor do antigo para: **o Mayor conduz a noite inteira do mini NOVO**, numa sessão aberta à mão antes de tocar no antigo.

1. 23:30, do antigo: `ssh athos@Athoss-Mac-mini-64.local 'tmux new -d -s corte -c ~/gt/.gascity-gastown-hq'` e, dentro dela, `claude` (a conta já conferida no Keychain na pré-carga, `05` passo 6). Não depende do motor do novo: o supervisor só sobe na camada 1.
2. O Mayor do antigo comenta em ga-ke5w2ie.6 o handoff (estado da conferência de fim de dia e «próximo passo: seção 1») e manda a sessão `corte` seguir. Dali em diante o tmux do Mayor no antigo pode morrer com o motor dele sem efeito na noite.
3. A sessão `corte` roda no novo os passos 1, 4 (o delta puxa do antigo) e 5 a 8, e roda no antigo, por ssh pelo cabo Thunderbolt, os passos 2 e 4 (parar o Dolt). Depois do passo 3 os nomes trocam (antigo `Athoss-Mac-mini-16.local`, novo `Athoss-Mac-mini.local`): use os nomes novos no ssh dali em diante. Pré-requisito, na seção 1: `gui-ok` nas duas máquinas pelo ssh; sem ele, **não começar** (o `launchctl` por ssh sem o domínio gráfico pode responder «não carregado» para um job que está carregado, `03` limite 4).

## Linha do tempo

Horários são metas; os pontos de decisão são os que mandam.

| hora | quem | passo | sai quando |
|---|---|---|---|
| 23:00–00:00 | (sozinho) | reboot noturno do antigo (e do novo, se o LaunchDaemon migrou) | os dois de pé depois do reboot ou com SKIP no log |
| 23:30 | Mayor | sessão `corte` no novo e handoff |
| 00:00 | Mayor (`corte`) | 2. aposentar o antigo | `conferir` rc 0 ou 6 |
| 00:10 | **Athos** | 3. cabos dos hubs e nomes | `adb devices` = 8 `device` no novo |
| 00:20 | Mayor (`corte`) | 4. parar o Dolt do antigo e delta | delta conferido |
| 01:00 | Mayor | 5. camadas 0 a 4 | go de cada camada |
| até 04:30 | Mayor | 6. go/no-go | GO; senão 7. rollback |
| depois do GO | Mayor | 6. camada 5 (envios), espera desligada | `go-nogo.sh --espera desligada` = GO |
| 07:00 | — | WhatsApp no ar | 8. |

## 1. Antes das 00:00

- **Reboot noturno.** `com.gascity.nightly-reboot` (root, 23:00) drena a cidade e reinicia por volta de 23:40, com teto até ~00:30 (`scripts/nightly-reboot.sh`, `DRAIN_REBOOT_AT` e `DRAIN_MAX_SECS`). Não comece o passo 2 com o antigo drenando: `sysctl kern.boottime` mostra o boot de hoje, ou o log `.gc/logs/nightly-reboot*.log` diz SKIP. No novo, se `ls /Library/LaunchDaemons` mostrou o mesmo plist na pré-carga, a mesma regra vale (com a espera ligada o reboot do novo é inofensivo; o problema é ele cair no meio do passo 5).
- No novo: `bash scripts/mini64/espera.sh status` = `ligada`; `GONOGO_PRAZO=04:30 bash scripts/mini64/go-nogo.sh` com `disco`, `swap`, `espera` e `envio` em `[OK]`.
- No antigo: `bash scripts/mini64/aposentar-servidor.sh plano | less`, lendo FICAM RODANDO (`04`).
- `gui-ok` pelo ssh nas duas máquinas: `ssh <máquina> 'launchctl print gui/$(id -u) >/dev/null && echo gui-ok || echo SEM-GUI'`. Só `gui-ok` vale; `SEM-GUI` ou ssh que não responde = não começar.
- Comentar em ga-ke5w2ie.6: hora de início, os dois `kern.boottime`, a saída curta do status.

## 2. Aposentar o antigo

No antigo, por ssh a partir da sessão `corte`, nesta ordem (`04`, «Passo a passo da noite do corte»):

```bash
cd ~/gt/.gascity-gastown-hq
bash scripts/mini64/aposentar-servidor.sh aplicar    # envios → cloudflared → backups → motor → reboot-noturno
bash scripts/mini64/aposentar-servidor.sh conferir   # rc 6 = só faltam os passos com sudo; rc 4: ver abaixo
launchctl list > /tmp/mini64-ll.txt; echo rc=$?                 # rc 0 = respondeu
grep -E 'central-sender|campaign|voicebot|com\.gascity\.' /tmp/mini64-ll.txt  # nada
```

Terceiro estado: «nada» só vale com o `launchctl list` em rc 0 **e** a lista com os jobs que ficam (ex.: `com.gastown.dolt-server`). rc ≠ 0 ou lista vazia = não respondeu, não «aposentado»: repetir; persistindo, NO-GO da noite.

- O rc 6 é esperado: o reboot noturno é LaunchDaemon de root e o Athos não roda sudo. Resíduo aceito: o antigo segue reiniciando às 23:00 com envios, túnel e backups desabilitados (o `disable` sobrevive ao reboot), e o `conferir` depois de um reboot diz se algo voltou.
- **Motor do antigo.** Decisão do Mayor em 26/11 (comentários de ga-ke5w2ie.4 e .8): o motor (supervisor, pilot, despachante do gate, guardas) também se aposenta, porque dois motores sobre os mesmos pools dão despacho em dobro. Desde ga-ke5w2ie.16 é a camada `motor` do `aposentar-camadas.tsv` (`04`, «A lista»): o `aplicar` acima já faz o `disable` + `bootout` de `com.gascity.supervisor`, `com.gascity.pilot`, `com.gascity.quality-gate-dispatcher` e do resto de `com.gascity.*`, e o `conferir` os confere (`[ok]` = descarregado **e** desabilitado). Sem passo à mão. Como o Mayor já conduz do novo (seção «De onde o Mayor conduz»), parar este motor não derruba quem conduz.
- **rc 4 conhecido.** O plano de 30/11 tem 4 ILEGIVEIS que o `plistlib` não lê: `br.urblink.traco-bim.catalogo.plist` (o rótulo tem linha exata e é aposentado assim mesmo), `com.athos.ckan_pbh.plist` e os dois `com.google.keystone.*` (de terceiro). Com eles o `aplicar` e o `conferir` saem rc 4. Vale como o rc 6 só se as linhas `[NAO SEI]` da CONFERENCIA forem exatamente esses 4 arquivos e todas as outras forem `[ok]` ou o `[PENDENTE]` do reboot noturno; qualquer `[FALHA]` ou outro `[NAO SEI]` = repetir, e persistindo, NO-GO.
- **Cron do antigo** (10 linhas ativas em 30/11; a espera e o `aposentar` não cobrem cron). Sem isto, depois do corte as mesmas linhas rodam nas duas máquinas:

  ```bash
  crontab -l > ~/.mini64-crontab.antigo; echo rc=$?; wc -l < ~/.mini64-crontab.antigo   # rc 0 e o mesmo número de linhas do ~/.mini64-crontab.salvo
  crontab -r                                                                            # só depois da cópia conferida
  crontab -l; echo rc=$?                                                                # esperado: «crontab: no crontab for athos», rc 1
  ```

  Qualquer outra saída do último comando = o cron do antigo não foi retirado: repetir antes do passo 5. No rollback: `crontab ~/.mini64-crontab.antigo`.
- Não mexer na Wi-Fi nem na chave AWS do antigo esta noite (`04`, passos manuais 3 e 4: decisão aberta, não bloqueia o corte).

## 3. Celulares e nomes (Athos)

O único passo da noite com as mãos do Athos (~15 min); depois ele pode dormir.

1. Mudar para o novo, **na mesma posição**, os cabos que saem do antigo (`lib/usb_porta_religa.py` do WA, `PORTAS_MINI`): traseira 1 = hub4; traseira 2 = switch KVM; traseira 3 = hub7 (placas de som); frente 4 = hub10 (celulares). Os celulares e os cabos deles não saem do hub.
2. O Mayor, no novo: `adb devices -l` até os 8 seriais da checklist abaixo em `device`. Algum em `unauthorized`: o Athos toca «Permitir» na tela daquele celular (só acontece se o `~/.android/adbkey` não migrou). `ls /dev/cu.*` deve mostrar as portas `cu.usbmodem*` de `01-inventario.md` §4.
3. Nomes (Ajustes ▸ Geral ▸ Compartilhamento ▸ Nome do host local): antigo → `Athoss-Mac-mini-16`; novo → `Athoss-Mac-mini` e Nome do computador «Athos’s Mac mini» (`01`, checklist 1). O admin-dashboard do WA reconhece a máquina por esse nome (`daemons/admin_dashboard.py`, `_KNOWN_HOSTNAMES`).
4. Depois (Mayor, no MBP): `ssh-keygen -R Athoss-Mac-mini.local` e `ssh-keygen -R athoss-mac-mini`, conectar e aceitar a chave nova (`01`, checklist 7, sem sudo).

## 4. Delta

O Dolt do antigo tem de estar parado para a cópia ser consistente (com envios e motor já parados, ninguém mais escreve). No antigo, coletando o estado antes, como pede a regra do Dolt (`~/gt/CLAUDE.md`):

```bash
source scripts/dolt-pid-lib.sh; dolt_server_pid; gc dolt status        # ANOTAR o PID na bead (vazio = não sei: parar aqui)
pgrep -fl '[d]olt sql-server'                                          # anotar também; o [d] evita achar o próprio shell do ssh
launchctl bootout gui/$(id -u)/com.gastown.dolt-server                 # KeepAlive: sem bootout ele volta
```

**Prova de parado, sem o detector da lib** (o detector só vê Dolt com porta em LISTEN e devolve vazio também quando não sabe; vazio nunca é «parado», `03` limite 1). As três leituras têm de responder, e responder «parado» (o `delta-corte.sh` abaixo as refaz sozinho e recusa sem elas):

| leitura | parado | não sei (= NÃO copiar) |
|---|---|---|
| `launchctl list com.gastown.dolt-server; echo rc=$?` | rc 113 e «Could not find service» | rc 0 (ainda carregado) ou qualquer outro rc ou mensagem |
| `kill -0 <PID anotado>; echo rc=$?` | rc 1 e «No such process» | rc 0 (vivo) ou outra mensagem |
| `pgrep -fl '[d]olt sql-server'; echo rc=$?` | rc 1, sem linhas | rc 0 (algum Dolt de pé) ou rc ≥ 2 |

Repetir as três depois de 30 s (um Dolt subindo de novo aparece entre uma leitura e outra). Depois do bootout, nada de `bd` nem `gc` no antigo: um `bd` sem `BEADS_DOLT_AUTO_START=0` pode subir um Dolt local (`docs/runbooks/bd-dolt-auto-start.md`). Nunca `kill -QUIT`, nunca `gc dolt stop && gc dolt start` às cegas. Para religar no rollback: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gastown.dolt-server.plist`.

**A cópia: `scripts/mini64/delta-corte.sh`** (ga-ke5w2ie.6), na sessão `corte`, **no novo** (ele puxa do antigo pelo ssh do cabo Thunderbolt, chave do passo «Véspera» de `05`):

```bash
cd ~/gt/.gascity-gastown-hq
bash scripts/mini64/delta-corte.sh --origem athos@Athoss-Mac-mini-16.local --pid-dolt <PID anotado>             # ensaio (rsync -n): itens por pasta
bash scripts/mini64/delta-corte.sh --origem athos@Athoss-Mac-mini-16.local --pid-dolt <PID anotado> --aplicar   # copia e confere
```

- **Recusa sem copiar nada (rc 1)** se alguma leitura não responder ou não disser o esperado: `gui-ok` do antigo pelo ssh; o antigo com hostname diferente do novo (nomes trocados no passo 3); as três leituras da tabela acima dizendo «parado», duas vezes com 30 s entre elas; o Dolt do **novo** descarregado (`launchctl list` rc 113) e sem processo. Uso errado = rc 2.
- **Copia** `~/gt` (inclui `.beads/dolt` e `.gc`), `~/shared` inteiro (os 26 GB de `data`, `config` e os bancos soltos como `health.db`) e `~/.gastown`, com `rsync -a` **sem `--delete`**: nunca apaga no destino, dentro ou fora de `.dolt/` (arquivo velho a mais no novo é inofensivo; a falta não). **Exclui sempre** as pastas `Library/LaunchAgents` e `LaunchAgents.mini64-espera`, `.mini64-espera`, `.servidor-aposentado` e as duas cópias do crontab. Lista do copiado em `$TMPDIR/mini64-delta.<pid>.log`.
- **Confere** (rc 3 se algo falhar, nunca «ok» por falta de resposta): o Dolt do antigo seguiu parado durante a cópia; um 2º `rsync -n` do banco não tem nada a copiar; o novo tem pelo menos tantos arquivos no banco quanto o antigo. rc 3 = não carregar a camada 0: ler a linha `FALHA` e rodar de novo (só copia o que falta).
- Teste: `bash scripts/mini64/delta-corte.selftest.sh` (ssh, rsync e launchctl de mentira; sem rede).

## 5. Camadas 0 a 4

No novo, na sessão `corte` (`gui-ok` da seção 1). Cada camada: primeiro sem `--aplicar` (prévia), depois com, e só segue com o go dela (`02`, passo 3):

| camada | comando | go |
|---|---|---|
| 0 dolt | `bash scripts/mini64/carregar-camada.sh 0 --aplicar` | `gc dolt status`; `bd -C ~/gt/.gascity-gastown-hq list -n 1` e o mesmo em `~/gt/whatsapp_automation` |
| 1 motor | `... 1 --aplicar` | `launchctl list com.gascity.supervisor` com PID; `gc session list`; `secrets-bootstrap.sh --status` rc 0 (o bw-serve é desta camada) |
| 2 backups | `... 2 --aplicar --confirmo antigo-aposentado` | só com o `conferir` do passo 2 em rc 0 ou 6 |
| 3 painéis | `... 3 --aplicar` | `curl -i http://127.0.0.1:<porta><caminho>` de cada linha de `paineis.tsv` |
| 4 cloudflared | `... 4 --aplicar --confirmo conector-unico` | `cloudflared tunnel info <id>` com 1 conector, o do novo |

- Camada 1 = **escrita no novo** (o motor grava beads). Daqui em diante um rollback perde o que o motor do novo gravou; anote a hora na bead.
- A sessão `corte` segue conduzindo depois da camada 1; o Mayor que o motor do novo sobe recebe o estado por comentário em ga-ke5w2ie.6 (cada camada e o próximo passo) quando a noite fechar.
- rc 3 em qualquer camada: reler as linhas `FALHA` e rodar a mesma camada de novo (`02`, «Saídas»).

## 6. Go/no-go e envios

```bash
bash scripts/mini64/go-nogo.sh        # espera LIGADA; 0 GO · 1 NO-GO · 2 INCERTO
```

- **GO** (até 04:30): `carregar-camada.sh 5 --aplicar --confirmo antigo-aposentado`; `espera.sh status` = `carga-completa`; `espera.sh desligar --aplicar`; `crontab ~/.mini64-crontab.salvo` (o cron volta); `go-nogo.sh --espera desligada` = GO.
- **NO-GO / INCERTO:** o que fazer em cada linha está em `03`. INCERTO conhecido (`gc session list` ou `imparavel-check.py` passando de 20 s, visto no 16 sob carga, comentário de 29/11 em ga-ke5w2ie.5): ler à mão, e só o Mayor decide seguir, registrando a leitura manual em ga-ke5w2ie.6. **Às 04:30 sem GO: rollback.**

## 7. Rollback

Só vale antes da camada 5 (1º envio). Ordem:

1. Novo: `espera.sh ligar --aplicar --confirmo mini-novo` (devolve os plists à espera; os jobs seguem carregados), depois `launchctl bootout gui/$(id -u) <plist>` para cada plist em `~/Library/LaunchAgents.mini64-espera/`, terminando pelo Dolt. Não testado: FALTA um descarregador de camada (ga-ke5w2ie.6).
2. Antigo: `launchctl bootstrap` do Dolt (passo 4) **primeiro**, `crontab ~/.mini64-crontab.antigo` e `aposentar-servidor.sh desfazer --sim-tenho-certeza` (`04`, «Desfazer»: religa motor → backups → cloudflared → envios; o `br.urblink.traco-bim.catalogo`, sem plist legível, só é reabilitado e volta no próximo login). O que o motor do novo gravou depois da camada 1 fica só no novo (anotar).
3. Cabos dos hubs de volta ao antigo e nomes de volta: o Athos, de manhã, antes das 07:00 se possível. Até lá o antigo envia sem celulares; os envios por aparelho falham e ficam na fila.
4. Comentar em ga-ke5w2ie.6 a causa e a nova data (próxima madrugada).

## 8. Até as 07:00 e D+1

- 07:00: `launchctl list com.whatsapp.central-sender` com PID; os primeiros envios do dia saem do novo (log do sender); `cloudflared-conectores` = 1.
- No antigo, depois de qualquer reboot: `aposentar-servidor.sh conferir` antes de tudo.
- `bash scripts/mini64/inventario.sh` no novo e `git diff` contra a foto do antigo.
- D+1: limites para 64 GB/1 TB (ga-ke5w2ie.7) e restore de prova do backup S3 no novo (ga-ke5w2ie.11); as duas dependem desta bead.

## Celulares: checklist

Fonte: `adb devices -l` no 16 (30/11, 11:4x: 8 aparelhos em `device`) cruzado com o repo do WA: `shared/config/inbound_ondevice_phones.json` (canais, só o rótulo; números de fora), `shared/config/bancada_placa.json` (posição na parede) e `shared/config/frota_aparelhos.json` (nome; G22 e G32 antigos não estão nele). Seriais mascarados nos 4 últimos, como no `01-inventario.md` §5; os completos estão em `scripts/mini64/celulares.tsv` (lidos do `adb devices -l` do 16 em 30/11, ga-ke5w2ie.16), que o `go-nogo.sh` confere.

| pos | aparelho | modelo (adb) | serial | canais (WhatsApp) | `device` no novo |
|---|---|---|---|---|---|
| P1 | A03 azul | SM_A037M | …4XPF | A03 normal, A03 business | [ ] |
| P2 | A06 prata | SM_A065M | …P8MP | A06 normal, A06 business, A06 dual (usuário 95) | [ ] |
| P3 | A10 preto | SM_A107M | …20GW | A10 normal, A10 business, A10 dual (usuário 95) | [ ] |
| P4 | G32 | moto_g32 | …7463 | G32 normal, G32 business | [ ] |
| P5 | G22 | moto_g22 | …0835 | G22 normal, G22 business | [ ] |
| P6 | TCL | 5033E | …TOJV | TCL normal | [ ] |
| P7 | G32 vermelho (G32R) | moto_g32 | …XZ4P | G32R business | [ ] |
| P8 | Note20 bronze | SM_N981B | …3CTH | Note20 normal, Note20 business, Note20 dual (usuário 95) | [ ] |

8 aparelhos, 17 canais. O **celular** A03 está na frota e no adb (`01` §5 o contou como visível) e vai para o novo como os outros 7; o que segue desligado é a **placa de som** dele (`01`, checklist 10, que esperava 0 por confundir as duas coisas; religar a placa só com ordem do Athos, ga-ke5w2ie.15).

## FALTA

- Fechados em ga-ke5w2ie.16 (30/11): script do delta (seção 4), camada `motor` no `aposentar-camadas.tsv` (seção 2) e `celulares.tsv` (checklist).
- FALTA: descarregar camadas no novo para o rollback (seção 7) — ga-ke5w2ie.6.
- FALTA: `PORTAS_MINI` de `lib/usb_porta_religa.py` é a numeração das portas do M4; no M5 Pro a ordem lógica pode ser outra (o religar da porta de um celular travado lê dela) — ga-ke5w2ie.7, com bead no rig WA.
- FALTA: o `aposentar-servidor.sh` não retira o cron do antigo (aqui é passo à mão, seção 2) — ga-ke5w2ie.4 (follow-up).
- FALTA: tirar o reboot noturno do antigo sem sudo (o `aposentar` termina em rc 6) — ga-ke5w2ie.4 (follow-up); resíduo aceito nesta noite.
- FALTA: `com.gastown.painel-prod-deploy-sync` e `com.gastown.property-scrapers-crew` ficam rodando no antigo (FICAM RODANDO do plano de 30/11, sem regra): decidir se seguem lá depois do corte — ga-ke5w2ie.4 (follow-up).
