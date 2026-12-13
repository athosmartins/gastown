## Contents

O que é · O que dispara · O que ele NÃO faz · Como ligar · Ler o log · Provas · Limites e NÃO provado

# mbp-offline-alarm — o MBP não responde e o engine ainda lista sessão da cidade nele (ga-h0kb7dg)

Resto da ga-sb2oyz0, que entregou só a trava de sono (`caffeinate -i -s -w $$` no lançador do host que dorme; com a tampa fechada na bateria o macOS dorme igual). Esta fatia é o item 1 da bead; o item 2 (medir ao vivo) está em "Limites".

## O que é
`scripts/mbp-offline-alarm.py`, a cada 331 s (`com.gascity.mbp-offline-alarm`, **não carregado**: mergeado ≠ vivo). Só detecta: nenhuma bead, sessão ou arquivo da cidade muda; só o estado próprio (`.gc/state/mbp-offline-alarm.json`). Hoje o único aviso é o `[MBP-HOLD]` do inflight-reclaim-guard, depois de 6 h (ver `mbp-wa-node.md`, corte 3).

## O que dispara
As DUAS de pé por >= 10 min seguidos (`MOA_MIN_SECS`, mínimo 60; erro de digitação volta a 600):
1. **O MBP não responde na porta 22 NO NOME QUE O PROVIDER USA**: o `hosts.mbp.ssh` de `.gc/session-ssh.json` (ou `$GC_SSH_CONFIG`), o mesmo arquivo e a mesma chave que o `gc-session-ssh` lê; hoje `athos@athoss-macbook-pro`, o nome do Tailscale (`user@` cai). O provider conecta SÓ nesse nome (sem proxy, sem rota `.local`; `ssh_opts` do host não é lido aqui), então um `.local` que responde com o Tailscale mudo NÃO é «de pé»: o ssh dele falha e o guard segura a bead (medido no gate, 13/12: Tailscale `offline, last seen 5h ago` com o `.local` abrindo a 22). Uma conexão TCP, prazo `MOA_PROBE_S` (3 s) e relógio de parede de 2× isso (o mDNS pendura). RST (porta fechada) conta como sem resposta; permissão local ou erro que não é de rede é «não sei» (rodada cega). Arquivo ausente/ilegível/sem `hosts.mbp.ssh` → o alvo é o nome do Tailscale (`MBP_TS_HOST` do `mbp-host.sh`), com `WARN` no log a cada rodada e o aviso dizendo que não leu o arquivo. **O `.local` só dá contexto:** com o do provider mudo, sonda-se também o `.local` e o aviso diz «LAN RESPONDE: o notebook está de pé, só o caminho do provider caiu» (ou «também sem resposta» / «não consegui saber»); com o MBP de pé ele nem é sondado, e nunca decide.
2. **O roster** (`gc session list --json`, sem `closed`) lista >= 1 sessão `-remote-mbp` fora de closed/archived/failed-create (as que o guard também SEGURA) **com trabalho em jogo**: uma sessão que não é `asleep`, ou bead in_progress do store do WA com dono `wa-worker-remote-mbp-1..9` (o regex do guard; o selftest o compara). `asleep` sozinha, sem bead, não alarma; `bd` ilegível conta como em jogo.

O aviso é UM nudge `--delivery wait-idle` ao `mayor/` na faixa de 10 min, e de novo em 1 h, 6 h e 24 h do episódio (a faixa só sobe; rodadas perdidas dão UM aviso, na mais alta). Nudge que não entrega (rc ≠ 0, `ok` ≠ `true`, outcome fora de delivered/queued) cai no `notify`; um canal basta para marcar a faixa, os dois falhando deixa a faixa para a próxima rodada. O relógio do episódio fica no estado: lacuna > 1500 s entre rodadas decisivas, ou relógio que voltou, recomeça (nunca uma idade inflada).

**Três estados.** Roster, sonda do provider e bd ilegíveis = rodada CEGA (nada sai, o episódio aberto fica como está); 3 cegas seguidas = UM aviso «DETECTOR CEGO». Única exceção: a sonda do provider RESPONDENDO decide «MBP de pé» sozinha, com ou sem roster (o episódio fecha; o roster só importa com o MBP mudo). Estado ilegível = arquivo posto de lado em `.corrupt` e nada enviado nessa rodada; estado que não grava = nada enviado (o nudge não se desfaz; ga-v0r8pbl), o estado é gravado ANTES do envio.

## O que ele NÃO faz
Não solta bead (`mbp-node-dispatch.sh release <bead>` é decisão do Mayor, DEPOIS de conferir que a sessão não existe mais lá), não toca sessão nem MBP, não olha bead de revisor de gate (a Fase C e o disjuntor do MBP, `gate-reviewer-remote.md`, cuidam deles). Fala do ponto de vista do mini: com o mini sem rede os dois nomes ficam mudos.

## Como ligar
```bash
MOA_DRY_RUN=1 python3 -I scripts/mbp-offline-alarm.py        # na mão: lê tudo, loga, não envia (só "0" envia; o relógio grava)
cp scripts/com.gascity.mbp-offline-alarm.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.mbp-offline-alarm.plist
```
O plist vem com `MOA_DRY_RUN=0` (envia). Kill-switch: `MOA_ENABLED=0` (só `0` desliga). Registrar no `daemon-presence-watchdog.sh` DEPOIS de carregar: o rótulo em `DPW_CRITICAL` e `com.gascity.mbp-offline-alarm|$HQ/.gc/logs/mbp-offline-alarm.out|993` (3× o intervalo; o `.out` ganha uma linha `start` por rodada).

## Ler o log
Cada rodada: `mbp=down tcp=provider:down,lan:up sessoes=2 [alias:estado,…] beads=<ids|-|?|n/a>` (`?` = bd ilegível, `n/a` = não lido; `sessoes=?` = roster ilegível com o MBP de pé; `tcp=` traz só `provider` com ele de pé, `provider-fallback` quando o arquivo do provider não foi lido, e `lan` só com o do provider mudo). `EPISODIO-FIM confirmado_por=<s>s por=<mbp-de-pe|sem-sessao|nada-em-jogo> beads=…` fecha o episódio. **Item 2 da bead** (o que acontece com as beads quando o MBP dorme): comparar a lista `beads=` da 1ª rodada do episódio com a do `EPISODIO-FIM` (`grep -E 'mbp=down|EPISODIO' .gc/logs/mbp-offline-alarm.out`): a bead continuou com o alias (segura), voltou ao mini (o guard a reclamou: alias fora do roster) ou saiu da lista (entregue/fechada).

## Provas
`python3 scripts/mbp-offline-alarm.selftest.py` (Python 3.9 e 3.14; 288 verificações; ~2 s): funções puras em tabela, `run_cycle` num mundo falso cujo `gc`/`bd`/`notify` falham de todo jeito, o soquete de loopback real (porta que escuta e porta fechada, RST de verdade), o disco que quebra ANTES e DURANTE o envio (um diretório no lugar do `.tmp`), o plist lido e as duas guardas de plist do pre-push rodadas nele, e o processo real (kill-switch, lock, ponta a ponta com `gc`/`bd`/`notify` executáveis falsos). Bancada de mutantes (fora do repo, no rascunho do worker): 1ª entrega 197 de 197 mortos (`ETIMEDOUT` só no 3.9, onde `socket.timeout` não é o `TimeoutError`), NÃO refeita inteira depois do gate-fix 1. Gate-fix 1 (alvo do provider; só as linhas novas ou alteradas): 68 mutantes, 64 mortos e 4 vivos: 2 pegos com asserção nova (o `WARN` do fallback cita o nome do Tailscale e não o `.local`; o `.local` só é sondado com o provider mudo), reconferidos mortos à mão; 2 EQUIVALENTES (`probes[1:]` → `probes[:]` e `l == "lan"` → `True` em `format_alarm`: o fatiamento e o filtro se cobrem, e `_reach` só põe a `lan` na posição 1). O selftest novo, rodado contra o script de antes do conserto, dá 16 reprovações (15 verificações e o grupo `g_pure`, que nem roda sem `_provider_host`; a do caso «só o `.local` responde» entre elas).

## Limites e NÃO provado
- **Item 2 NÃO medido**: o nó que escreveu isto não alcança o mini nem o MBP. O instrumento está pronto (log por rodada e `EPISODIO-FIM`); a medida existe depois da 1ª queda real com o plist carregado.
- NÃO provado: o formato real de `gc session list --json` no mini (as 20 chaves do fixture vêm do contrato lido no fonte do motor em 14/11; o binário do mini pode divergir); que o engine lê o ssh caído como `asleep` (INFERIDO no corte 3, nunca observado: o filtro «em jogo» foi feito para os dois casos); a sonda contra o MBP real (o `hosts.mbp.ssh` e, como contexto, o `.local` do `mbp-host.sh`; Local Network do macOS para o `.local` sob launchd: um `EHOSTUNREACH` rápido lá pode ser a permissão, não a rede, e só muda a frase de contexto); `gc session nudge` e `notify` reais; a duração de um run (o teto soma 302 s < 331 s, mas não foi medida); quantas linhas `asleep` o roster real guarda do MBP (se for 0 o filtro é inócuo).
- Revisor de gate do MBP só `asleep` e sem bead no store do WA não alarma; o disjuntor do MBP o cobre pelo TIMEOUT.
