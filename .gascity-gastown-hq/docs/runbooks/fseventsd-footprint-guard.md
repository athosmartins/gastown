# Alarme da pegada do fseventsd (ga-ind9svg) · runbook

## Contents

• O que entrega · Ligar (Mayor) · Ler a história e afinar · O que NÃO cobre · Prova e o que só o mini prova

## O que entrega

08/12 o `fseventsd` do mini chegou a 27648 MB de pegada (25600 MB comprimidos) com o swap subindo 1,9 GB a cada 5 min, e o `ps` dizia **2003 MB de RSS** (`docs/research/fseventsd-2026-12-08/ps-vm.txt`): a memória comprimida não entra no RSS, então um alarme de "RSS > 4 GB" teria ficado calado o tempo todo. O guarda `scripts/fseventsd-footprint-guard.py` lê a **pegada** a cada 10 min: o MEM do `top -l 1 -stats pid,mem,cmprs`, a mesma leitura do `ram-owner-sampler.py` (o comprimido já está dentro dele, nunca é somado).

| Leitura | O que faz |
|---|---|
| pegada >= 4096 MB (`ALERT`) | 1 push (`notify -p 4`) com os MB, o pid e o pedido de o Mayor agendar um reboot na janela 00-06; repete a cada 6 h enquanto durar; só dá o alarme por encerrado abaixo de 80% do limite (3276,8 MB) |
| abaixo do limite (`OK`) | uma linha no log e a conta de rodadas cegas volta a zero |
| não deu para medir (`UNKNOWN`: `ps` ou `top` ilegível, sem `fseventsd` no `ps`, pid sem linha no `top`, erro ao medir) | não julga, **não apaga** o alarme anterior e nunca vira `OK`; 6 rodadas seguidas assim (1 h) = push "guarda cego" |

Só detecta: não reinicia o `fseventsd` e não agenda reboot (derruba sessões: decisão do Mayor). `FSG_LIMIT_MB`, `FSG_COOLDOWN_S` e `FSG_BLIND_RUNS` entram pelo `EnvironmentVariables` do plist; valor que não é inteiro >= 1 de até 9 dígitos vale o padrão e deixa um `WARN` no log (um valor torto nunca desliga o alarme).

## Ligar (Mayor)

Nada se carrega sozinho: enquanto o plist de `scripts/` não estiver carregado o `daemon-presence-watchdog` avisa (PRESENCE-DRIFT, a cada 3 h).

Em `$GC_CITY_PATH`: `cp scripts/com.gascity.fseventsd-footprint-guard.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.fseventsd-footprint-guard.plist`

Na 1ª rodada, `tail -2 $GC_CITY_PATH/.gc/logs/fseventsd-footprint-guard.log` tem de mostrar `OK pid=<N> pegada=<M>MB ...`; compare com `top -l 1 -stats pid,mem,cmprs | grep -w <N>` (a mesma ordem de grandeza). `UNKNOWN` na 1ª rodada = o formato real do macOS não é o que o código lê: avise antes de dar por ligado.

## Ler a história e afinar

Cada rodada deixa uma linha `OK`, `ALERT` ou `UNKNOWN` no log. A maior pegada das últimas 144 leituras (24 h): `grep -E ' (OK|ALERT) ' $GC_CITY_PATH/.gc/logs/fseventsd-footprint-guard.log | tail -144 | sed 's/.*pegada=//; s/MB.*//' | sort -n | tail -1`. "24 h estável" = essas 144 leituras todas `OK`, o maior número pequeno e sem tendência de subida (depois do boot o RSS era 11-19 MB). O medidor `rss-pos-boot.tsv` é RSS: não vê o comprimido, então não serve de alarme. Estado do guarda: `.gc/fseventsd-footprint-guard.state` (`alert_ts`, `blind_ts`, `unknown_runs`).

## O que NÃO cobre

- Não acha a causa: o suspeito nº 1 (laboratório de Dolt de 35 GB no mini, parado em 08/12 21:2x) segue com o Mayor; o alarme só avisa antes do swap.
- Vê com até 10 min de atraso e só se `ps` e `top` responderem: sob carga extrema (load 199 em 08/12) um `top` que passa de 20 s vira `UNKNOWN`, e 1 h disso vira o push "guarda cego".
- `fseventsd` fora do `ps` (reiniciando) é "não sei", não `OK`.

## Prova e o que só o mini prova

`fseventsd-footprint-guard.repro.selftest.sh` (o incidente de 08/12 com os números reais, travado pelo repro-lock) e `fseventsd-footprint-guard.selftest.sh` (casos de borda e uma bancada de 16 mutantes que a suíte tem de derrubar: RSS no lugar da pegada, comprimido somado em dobro, `>` no lugar de `>=`, estado gravado antes da entrega...), tudo por fixture. **Não provado do nó:** o `ps` e o `top` reais do mini com o `fseventsd` vivo, o `notify` chegando ao celular e o launchd carregando o plist.
