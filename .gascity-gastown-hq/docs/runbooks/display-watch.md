## Contents
- O que a vigia registra
- Vocabulário do log
- Onde ficam o estado e os logs
- Como confirmar que está viva
- Quem alarma se ela morrer
- O limite conhecido: a trava sem rastro
- Selftests

# display-watch — a vigia do monitor do mini 64 · runbook

Bead de origem ga-8esv8zx.1 (vigia); registro no daemon-presence-watchdog em ga-xows6b7. Serve para cruzar a próxima queda de tela do mini 64 com as trocas do KVM, com hora. **Só detecta**: não corrige nada.

## O que a vigia registra

Uma rodada (`scripts/display-watch.sh`, ~0,3 s, a cada 120 s pelo launchd, `com.gascity.display-watch`) faz duas leituras:

1. **Monitores.** Lê o `ioreg` (classe `IOMobileFramebuffer`), tira os `ProductName`, compara com a leitura boa anterior e registra a mudança.
2. **Relatórios de travamento.** Lista a pasta de diagnóstico (`/Library/Logs/DiagnosticReports`, com `Retired/`) e registra cada relatório NOVO de WindowServer (`*WindowServer*.spin` / `.ips`) ou panic de watchdog.

Cada leitura tem três estados: **tem**, **não tem** e **não sei**. Uma leitura que falha grava `nao-sei` e NÃO mexe no estado guardado, então uma falha do `ioreg` nunca vira "perdeu o monitor".

## Vocabulário do log

Cada linha vem como `[AAAA-MM-DD HH:MM:SS] <fonte>: <coisa>`.

| Linha | Quer dizer |
|---|---|
| `monitores: inicio (NOME)` | primeira leitura (ou estado anterior vazio): ponto de partida, não é evento |
| `monitores: PERDEU (antes: NOME)` | o `ioreg` respondeu e não há monitor |
| `monitores: VOLTOU (NOME)` | havia "nenhum" e voltou um monitor |
| `monitores: MUDOU (A -> B)` | trocou de monitor sem passar por "nenhum" |
| `monitores: nao-sei (ioreg saiu N)` | o `ioreg` falhou; estado guardado intacto |
| `monitores: nao-sei (estado anterior ilegivel; agora: X)` | não deu para ler o estado guardado; não compara, não sobrescreve |
| `relatorios: inicio (N ja existentes)` | primeira rodada: semeia a lista de vistos, os relatórios antigos NÃO viram trava |
| `relatorios: nao-sei (...)` | pasta ou lista de vistos ilegível; nada é semeado nem alarmado |
| `TRAVA: relatorio novo <arquivo>` | apareceu um relatório de WindowServer / panic que não estava na lista de vistos (uma vez só) |
| `lock ativo: outra execucao em andamento ...` | a rodada anterior ainda segurava o lock; esta saiu sem ler (no máx. 1 linha a cada 5 min) |

Linha de `nao consegui gravar o estado` = o disco recusou a gravação; o estado não avançou (e o heartbeat abaixo também não).

## Onde ficam o estado e os logs

Tudo sob `$GC_CITY_PATH` (`/Users/athos/gt/.gascity-gastown-hq`):

- `.gc/logs/display-watch.log` — o **log de eventos** (o vocabulário acima). Só cresce quando algo acontece: um log parado há dias é o estado NORMAL de uma vigia saudável.
- `.gc/logs/display-watch.err.log` — stderr do launchd (único caminho que o plist define).
- `.gc/display-watch/displays` — o **estado**: os nomes dos monitores da última leitura boa. É reescrito (tmp + `mv`) em TODA rodada com leitura boa do `ioreg`, mudando ou não.
- `.gc/display-watch/seen-reports` — relatórios já vistos. `lock/` (diretório, instância única; velho > 10 min é retomado), `lock-noted` (limita o aviso de lock a 1 a cada 5 min).
- Plist: `scripts/com.gascity.display-watch.plist` (`StartInterval` 120, `RunAtLoad`). Instalado em `~/Library/LaunchAgents/`.

## Como confirmar que está viva

```sh
launchctl print gui/$(id -u)/com.gascity.display-watch | grep -E 'state|last exit|runs|run interval'
stat -f '%Sm' /Users/athos/gt/.gascity-gastown-hq/.gc/display-watch/displays   # < 3 min atrás
```

- `launchctl print` mostra o job carregado e o `last exit code = 0`.
- O `mtime` de `displays` tem de ter menos de ~3 ciclos (6 min). **Não** use o `.log` para isso: ele só anda em evento.
- `displays` parado com o job carregado = o launchd não está disparando, ou o `ioreg` falha toda rodada, ou há um lock morto (a vigia fica cega por até 10 min até retomar).

## Quem alarma se ela morrer

O `daemon-presence-watchdog` (`scripts/daemon-presence-watchdog.sh`) trata `com.gascity.display-watch` como crítico:

- **Descarregado** (`bootout`, plist no disco): o sweep acusa e religa (`bootstrap`).
- **Carregado mas cega**: o heartbeat é `.gc/display-watch/displays` com limite de **360 s** (3 ciclos; > 2x o `StartInterval`). Estado mais velho que isso = WEDGE: `launchctl kickstart -k` + alerta. Arquivo ausente = sem veredito (o watchdog não acusa o que nunca rodou).
- O alarme NÃO usa o `.log`: ele daria WEDGE em toda vigia saudável. Um rodada com `ioreg` falhando também deixa o heartbeat parar, de propósito: uma vigia que não enxerga não pode parecer viva.
- Um lock **vivo** dura ~0,3 s e nunca chega perto de 360 s, então não dá WEDGE falso. Só um lock deixado por uma rodada que morreu cega a vigia, e isso é alarme legítimo.

Para um teste real: descarregue o job (`launchctl bootout gui/$(id -u)/com.gascity.display-watch`); no sweep seguinte o watchdog acusa o rótulo e o recarrega. Carregado e rodando, o sweep não o acusa.

## O limite conhecido: a trava sem rastro

A vigia só vê o que deixa rastro: um relatório de WindowServer/panic, ou uma mudança no `ioreg`. Uma trava em que o WindowServer não escreve relatório E o monitor continua listado (como a queda de 02/12 às 11:30) **não deixa linha nenhuma**. O único sinal que sobra é o reinício: `last reboot` (e `last -x shutdown reboot`). Se o Athos relatar uma queda sem `PERDEU`/`VOLTOU`/`TRAVA` no log, confira o `last reboot` antes de concluir que a vigia falhou.

Quando o job estava descarregado ou o `ioreg` falhava, o log também fica mudo: confirme a vigia viva (seção acima) antes de tratar "log vazio" como "nada aconteceu".

## Selftests

- `scripts/display-watch.selftest.sh` — hermético (ioreg e pasta de relatórios falsos): início, falha = nao-sei, PERDEU/VOLTOU, TRAVA uma vez só, lock.
- `scripts/daemon-presence-watchdog.selftest.sh` (seção display-watch) — registro no watchdog: rótulo no `DPW_CRITICAL`, limite > 2x o `StartInterval` do plist, e roda o script de verdade para provar que o arquivo do heartbeat avança em rodada sem mudança e NÃO avança com `ioreg` falhando; mutantes (rótulo tirado, heartbeat no `.log`, limite baixo/alto, script que só grava na mudança).
- `bash scripts/daemon-presence-watchdog.sh --selftest` — cenário 22h: o sweep com a entrada real vira WEDGE + `kickstart` com o estado velho e passa limpo com o novo.
