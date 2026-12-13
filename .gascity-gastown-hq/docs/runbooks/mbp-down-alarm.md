# mbp-down-alarm — o MBP caiu da rede com sessão nossa nele: UM nudge ao Mayor em ~10 min (ga-srhemd7)

## Contents

• O problema · O que o job faz e o que não faz · Ligar, ensaiar, desligar, conferir · Limites e o que fica para outra bead

## O problema
A sessão `wa-worker-remote-mbp-N` mora no MBP (notebook): tampa fechada na bateria, wifi trocando de rede ou reinício a tiram da rede com a sessão ainda registrada no mini. O que existia: o `inflight-reclaim-guard.py` SEGURA a bead de alias do MBP enquanto o roster tem a sessão e só avisa UMA vez por teto de 6 h (`RECLAIM_MBP_HOLD_ALERT_SECS`); o `node-ghost-release.py` exclui o MBP de propósito; o provider `gc-session-ssh` só registra a falha em `<estado>/mbp/session-ssh.log`. Ninguém avisava o Mayor em minutos. A trava de sono (ga-sb2oyz0) reduz a causa; este job fecha o aviso das quedas que ela não cobre.

## O que o job faz e o que não faz
`scripts/mbp-down-alarm.py`, a cada 67 s (`com.gascity.mbp-down-alarm`). Só detecta: não toca sessão nem bead e não escreve em bead.
- **Arma** com sessão registrada: `<estado>/mbp/running/` não vazio (o registro do provider) OU ilegível (aí o aviso diz que não sabe das sessões). `<estado>` = `$GC_EXEC_STATE_DIR` ou `<cidade>/.gc/runtime/session-ssh`, o mesmo do provider; o host se chama `mbp` (`MBP_DOWN_HOST`). Sem sessão registrada o MBP fora é normal: o job fica quieto e nem sonda.
- **Sonda**: conexão TCP na porta 22 dos DOIS nomes do `mbp-host.sh` (Tailscale e `.local`; `MBP_TS_HOST`, `MBP_LAN_HOST`), em paralelo, 3 s. Algum aceita = no ar. Nenhum aceita e todos falharam por rede (prazo, recusou, nome não resolve, sem rota) = fora. Erro nosso ou lista de endereços torta = cego.
- **Episódio**: a 1ª rodada sem resposta abre o relógio; com 600 s (`MBP_DOWN_AFTER_S`, a recomendação da bead; mínimo 60) sai UM `gc session nudge mayor/ --delivery wait-idle` com quanto tempo e desde quando, a última resposta que o job viu, as sessões registradas, o detalhe da sonda e as beads in_progress de dono `wa-worker-remote-mbp-1..9` (loja do WA, `MBP_DOWN_STORES`). Qualquer resposta do MBP zera o episódio: nova queda = novo aviso. Não há aviso de "voltou" (o `.out` registra).
- **Três estados**: registro ou bd ilegível nunca viram "0 sessões" nem "nenhuma bead" (o aviso diz "NÃO consegui ler"); sonda cega por 600 s = UM aviso "NÃO SEI se o MBP está no ar"; estado do próprio job ilegível = nada é enviado, o arquivo vai para `.corrupt` e a rodada seguinte recomeça; estado que não grava = nada é enviado (o nudge não se desfaz); nudge não entregue (`delivered`/`queued` é o que vale) = o episódio segue "não avisado" e tenta de novo na rodada seguinte.

## Ligar, ensaiar, desligar, conferir
O plist NÃO é carregado ao mergear (mergeado ≠ vivo; a fonte fica em `scripts/` de propósito). No mini:
```bash
cp scripts/com.gascity.mbp-down-alarm.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.mbp-down-alarm.plist
tail -n 3 .gc/logs/mbp-down-alarm.out    # a 1ª linha de cada rodada é `start` (o batimento); depois `quieto` ou `armado: ...`
```
Ensaio: `MBP_DOWN_DRY_RUN=1` no plist (recarregar) loga `DRY_RUN: avisaria ...` e não envia (o relógio do episódio é gravado mesmo assim). Desligar: `MBP_DOWN_ENABLED=0` no plist (recarregar) ou `launchctl bootout gui/$(id -u)/com.gascity.mbp-down-alarm`. Provar: `python3 scripts/mbp-down-alarm.selftest.py` (3.12 e 3.9).

## Limites e o que fica para outra bead
- A sonda é de REDE (TCP/22): não vê ssh pendurado com a porta aberta nem sessão que morreu com o MBP no ar (isso é do `is-running` e do reclaim guard). Se o próprio mini perde a rede, a sonda também falha e o texto traz o erro (`ENETUNREACH`, nome que não resolve): olhe o lado do mini antes de acordar o MBP.
- Registrar no daemon-presence-watchdog não foi feito aqui (o `.out` ganha uma linha `start` em TODA rodada, então serve de batimento; limite > 2 x 67 s). O `.out` cresce ~180 KB/dia (2 linhas por rodada) e o `log-reaper.sh` só corta os caminhos da lista dele e os `*.log` de pastas globbadas: pôr `.gc/logs/mbp-down-alarm.out` nessa lista é o passo seguinte, também não feito aqui. O destino do aviso é o Mayor (`MBP_DOWN_MAYOR`, `mayor/`); com o Mayor ocupado o `wait-idle` enfileira.
- O job do `mbp-run.sh` (a vaga) também não segura o sono do MBP (o `caffeinate -i -s -w $$` do script remoto só vale em Darwin, e a trava do ga-sb2oyz0 cobre as sessões do provider): fica para bead própria.
