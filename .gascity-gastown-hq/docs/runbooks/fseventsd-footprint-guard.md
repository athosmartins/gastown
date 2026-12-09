# Alarme da pegada do fseventsd (ga-ind9svg) · runbook

## Contents

• O que entrega · Ligar (Mayor) · Ler a história e afinar · O que NÃO cobre · Prova e o que só o mini prova

## O que entrega

08/12 o `fseventsd` do mini chegou a 27648 MB de pegada (25600 MB comprimidos) com o swap subindo 1,9 GB a cada 5 min, e o `ps` dizia **2003 MB de RSS** (`docs/research/fseventsd-2026-12-08/ps-vm.txt`): a memória comprimida não entra no RSS, então um alarme de "RSS > 4 GB" teria ficado calado o tempo todo. O guarda `scripts/fseventsd-footprint-guard.py` lê a **pegada** a cada 10 min: o MEM do `top -l 1 -stats pid,mem,cmprs`, a mesma leitura do `ram-owner-sampler.py` (o comprimido já está dentro dele, nunca é somado).

| Leitura | O que faz |
|---|---|
| pegada >= 4096 MB (`ALERT`) | 1 push forçado (`notify -p 4` com `NOTIFY_FORCE_PUSH=1` e `NOTIFY_STRICT_EXIT=1`) com os MB, o pid e o pedido de o Mayor agendar um reboot na próxima janela 00-06; repete a cada 6 h enquanto durar; só dá o alarme por encerrado abaixo de 80% do limite (3276,8 MB) |
| abaixo do limite (`OK`) | uma linha no log e a conta de rodadas cegas volta a zero |
| não deu para medir (`UNKNOWN`: `ps` ou `top` ilegível, sem `fseventsd` no `ps`, pid sem linha no `top`, erro ao medir; e também o próprio guarda quebrado: crash, ou lock velho que não solta) | não julga, **não apaga** o alarme anterior e nunca vira `OK`; 6 rodadas seguidas assim (1 h) = push "guarda cego" (com o state que não grava a conta não se sustenta: o push sai já na 1ª rodada cega e repete a cada rodada); uma leitura boa encerra o episódio (o próximo cego alarma de novo, sem esperar o cooldown do anterior) |

**O que conta como entregue.** Sem as duas variáveis o `notify` manda `-p 4` para o digest (tópico INFRA mudo, o celular não vibra) e sai 0 em todo caminho que não empurrou. Com elas, só `rc` 0 (empurrado, 2xx), 10 (segurado até as 07:00: o flush entrega) e 11 (já tinha saído) gravam o alarme como enviado; 12 (digest/teto), 13 (autodispatch), 14 (dropado), qualquer outro `rc`, binário ausente e timeout deixam `WARN NOTIFY NOT PUSHED rc=N` no log e a rodada seguinte tenta de novo. O `notify` segura todo push das 22h às 07h, mesmo forçado: o alarme da noite chega às 07:00, por isso o texto pede a **próxima** janela 00-06.

Só detecta: não reinicia o `fseventsd` e não agenda reboot (derruba sessões: decisão do Mayor). `FSG_LIMIT_MB`, `FSG_COOLDOWN_S` e `FSG_BLIND_RUNS` entram pelo `EnvironmentVariables` do plist; valor que não é inteiro >= 1 de até 9 dígitos vale o padrão e deixa um `WARN` no log (um valor torto nunca desliga o alarme).

## Ligar (Mayor)

Nada se carrega sozinho: enquanto o plist de `scripts/` não estiver carregado o `daemon-presence-watchdog` avisa (PRESENCE-DRIFT, a cada 3 h).

Em `$GC_CITY_PATH`: `cp scripts/com.gascity.fseventsd-footprint-guard.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.fseventsd-footprint-guard.plist`

Na 1ª rodada, `tail -2 $GC_CITY_PATH/.gc/logs/fseventsd-footprint-guard.log` tem de mostrar `OK pid=<N> pegada=<M>MB ...`; compare com `top -l 1 -stats pid,mem,cmprs | grep -w <N>` (a mesma ordem de grandeza). `UNKNOWN` na 1ª rodada = o formato real do macOS não é o que o código lê: avise antes de dar por ligado.

## Ler a história e afinar

Cada rodada deixa uma linha `OK`, `ALERT` ou `UNKNOWN` no log. A maior pegada das últimas 144 leituras (24 h): `grep -E ' (OK|ALERT) ' $GC_CITY_PATH/.gc/logs/fseventsd-footprint-guard.log | tail -144 | sed 's/.*pegada=//; s/MB.*//' | sort -n | tail -1`. "24 h estável" = essas 144 leituras todas `OK`, o maior número pequeno e sem tendência de subida (depois do boot o RSS era 11-19 MB). O medidor `rss-pos-boot.tsv` é RSS: não vê o comprimido, então não serve de alarme. State que não grava (disco cheio, como em 08/12: o swap enche o volume): `WARN state NÃO gravado` no log; o `ALERT` repete a cada rodada (sem `alert_ts` não há cooldown) e a conta de rodadas cegas, que só vive no state, é tratada como atingida. Estado do guarda: `.gc/fseventsd-footprint-guard.state` (`alert_ts`, `blind_ts`, `unknown_runs`; uma marca de tempo do futuro, de relógio que voltou, não cala o alarme).

## O que NÃO cobre

- Não acha a causa: o suspeito nº 1 (laboratório de Dolt de 35 GB no mini, parado em 08/12 21:2x) segue com o Mayor; o alarme só avisa antes do swap.
- Vê com até 10 min de atraso e só se `ps` e `top` responderem: sob carga extrema (load 199 em 08/12) um `top` que passa de 20 s vira `UNKNOWN`, e 1 h disso vira o push "guarda cego".
- `fseventsd` fora do `ps` (reiniciando) é "não sei", não `OK`.
- Entrega que falha de forma contínua (`rc` 12/13/14, `notify` ausente) só aparece como `WARN NOTIFY NOT PUSHED` no log, repetido a cada 10 min: não há um segundo canal. Timeout do `notify` conta como não entregue; se o push já tinha saído, o aviso repete 10 min depois (o lado seguro).

## Prova e o que só o mini prova

`fseventsd-footprint-guard.repro.selftest.sh` (o incidente de 08/12 com os números reais, travado pelo repro-lock) e `fseventsd-footprint-guard.selftest.sh` (casos de borda e uma bancada de 28 mutantes que a suíte tem de derrubar, em lotes de 6 em paralelo (`FSG_MUT_JOBS`): RSS no lugar da pegada, comprimido somado em dobro, `>` no lugar de `>=`, estado gravado antes da entrega, `notify` sem push forçado ou sem strict exit, rc 12 contado como entregue, conta cega que não vale com o state sem gravar, lock que some na corrida...), tudo por fixture; o `notify` da suíte é um stub que grava o ambiente que recebeu. **Não provado do nó:** o `ps` e o `top` reais do mini com o `fseventsd` vivo, o `notify` real chegando ao celular (medido só o roteamento, com `NOTIFY_ROUTE_TEST=1`, que não envia nada: o alarme e o aviso de guarda cego dão `digest` sem as duas variáveis e `push` com elas; o push no aparelho não foi visto) e o launchd carregando o plist.
