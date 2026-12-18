# Check-in de produção (script, custo zero)

## Contents

O que é · O que mede · Cadência · O que acontece numa anomalia · Contrato do ritmo semanal · Instalar · Rodar à mão · Limites

Beads ga-nx5cqvk.4 / .4.1 (decisão 6 do épico ga-nx5cqvk, «Economia de tokens P0»). **Mergeado ≠ vivo: nada roda até o `launchctl bootstrap` abaixo. Quem carrega o plist (e tira o cron horário do Mayor) é o Mayor.**

## O que é

`scripts/production-checkin.py` substitui a conferência horária que o Mayor fazia com modelo. A medida é script (zero token): roda o `production-funnel.py --json` (só lê), aplica as regras e só uma **anomalia** acorda uma sessão curta de pool, nunca o Mayor. Job: `com.gascity.production-checkin`, a cada 5 min; o script mede só quando a hora da cadência chegou. Esta fatia (.4.1) é o núcleo; a presença do Athos e o resumo do dia chegam na ga-nx5cqvk.4.2.

## O que mede

Cada regra tem **três estados**: anomalia · ok · **não medido**. Não medido nunca vira ok nem acorda ninguém; aparece no JSON com o motivo.

| Regra | Anomalia quando | Não medido quando |
|---|---|---|
| `zero_mergeadas` | alguma hora **completa** ainda não examinada teve 0 mergeadas (normais + `raro-de:*`); a janela do funil é de 3 h e o estado guarda a última hora já vista, então a deriva da cadência não deixa hora passar | célula sem valor, só hora parcial, 0 normais com rótulo ilegível |
| `fila_baixa` | fila despachável < 20 na hora mais recente com leitura | nenhuma hora com leitura |
| `maquina_cheia` | RAM ≥ 90% na hora mais recente de uma máquina medida (CPU não conta: o mini trabalha a 90%); o texto diz a hora da leitura | `recursos` ausente/ilegível, nenhum host com RAM lida, ou a última leitura do host tem mais de 2 h (essa máquina fica «sem leitura»: leitura velha não é «agora») |
| `disco_baixo` | < 6 GiB livres na cidade (= os 6144 MB do `DISK_HEAVY_MIN_MB`, o piso do `heavy-guard`) | `disk_usage` falhou |
| `conta_fora_do_ritmo` | uma conta usou da semana mais que a fração já decorrida + 5 pontos | `.gc/token-pace.json` ausente, torto, velho (> 6 h) ou sem conta válida |

Funil que não roda, estoura 7 min ou devolve JSON sem `horas` = **rodada cega**: notify (no máximo 1 a cada 6 h) e rc 1. Silêncio nunca é produção saudável.

## Cadência

Fixa: 60 min entre medidas (o ritmo do cron horário antigo); `--force` mede já. O job dispara a cada 5 min e o script sai sem medir quando ainda não é a hora.

## O que acontece numa anomalia

Anomalia nova, ou que persiste depois de 3 h: **uma bead P0** (`task`, `origem:production-checkin`, `gc.routed_to=gastown.dog` — `PCI_ROUTE` muda; **sem** `story:approved`/`exec:auto`, aprovação é do Athos) e **um notify P4**. Se já há uma bead **viva** com o rótulo (aberta, em andamento, bloqueada ou adiada: a que um dog já pegou continua sendo a mesma), comenta nela. O aviso só conta se a bead existe **e** o notify **chegou**: o script chama `notify` com `NOTIFY_FORCE_PUSH=1` (sem isso o roteador manda a mensagem ao resumo, em silêncio) e `NOTIFY_STRICT_EXIT=1` (um rc por desfecho). Contam **rc 0** (push com 2xx) e **rc 10** (segurado até as 7h pelo silêncio 22h–7h: está no `history.db` e o flush das 7h o empurra). **11** (dedup: push de mesmo título < 30 min, que calaria a anomalia *seguinte*), **12** (resumo/teto), **13**, **14**, **1** e qualquer outro rc = não chegou: o preço de repetir é, no máximo, um push repetido depois da janela do dedup, nunca um aviso perdido. Se não chegou a ninguém, a cadência não anda: o tick de 5 min seguinte mede de novo (a bead já criada não é recriada nem recomentada, só o notify repete), a causa vai ao stderr e o exit é **3**. Se a `bd` falhou, o notify é tentado assim mesmo com «bead NÃO criada» (no máximo 1 a cada 3 h, porque o notify não depende do Dolt). Anomalia que o funil volta a medir como ok sai do estado (a próxima ocorrência avisa na hora); **não medido não resolve**.

## Contrato do ritmo semanal

O medidor de tokens por merge (ga-nx5cqvk.1) e o freio (ga-nx5cqvk.5) gravam `.gc/token-pace.json`:

```json
{"gerado_em": 1800000000, "contas": {"conta1": {"usado_pct": 42.0, "decorrido_pct": 38.0}}}
```

`usado_pct` = % da semana já gasto; `decorrido_pct` = % da semana que já passou. Sem o arquivo, o limitador aparece como **não medido**, nunca como ok.

## Instalar

```
cp scripts/com.gascity.production-checkin.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.production-checkin.plist
```

Depois de 2 rodadas sem rodada cega no `.gc/logs/production-checkin.{out,err}`, o Mayor remove o cron horário dele. Parar: `launchctl bootout gui/$(id -u)/com.gascity.production-checkin`.

## Rodar à mão

`python3 -I scripts/production-checkin.py --dry-run --force --json` mede agora e imprime a decisão sem escrever estado, criar bead nem avisar. Estado: `.gc/production-checkin/state.json` (escrita atômica, instância única por `flock`). Testes: `python3 -B -I scripts/test_production_checkin.py`.

## Limites

- Rodada cega (funil que não roda) segue a cadência de 60 min, não o tick de 5 min: o funil pode levar minutos e repeti-lo empilharia carga. O notify cego sai no máximo 1 a cada 6 h.
- Com o modo foco do gate ligado (`.gc/gate-focus.state`), workers genéricos só pegam conserto, falha de produção do autoconserto e dano-ao-vivo: a bead do check-in pode ficar parada, e as anomalias seguintes viram comentário nela. O notify não depende disso e continua sendo tentado. Se isso morder, a bead precisa de um rótulo que o modo foco deixe passar (decisão do Mayor; fica para a .4.2).
- Estado que não grava (disco cheio, permissão) é exit 3 e o cooldown pode se perder: o aviso pode repetir a cada tick até o disco voltar.
- Estado que não lê (JSON torto ou de 0 bytes, editado à mão, ou que não é um objeto JSON): a rodada recomeça do zero (cadência, cooldowns dos avisos, bead pendente e hora examinada voltam ao início: pode repetir um aviso, e só a última hora completa é examinada) e **diz uma linha no stderr** (`.gc/logs/production-checkin.err`), com a causa; exit 0. O `--json` traz o mesmo texto em `nota_estado`. Sem `--dry-run` o arquivo é regravado no fim da rodada (se a gravação falhar, ele fica como estava e o stderr diz «não gravei o estado»), então essa linha é a pista que sobra. Estado **ausente** é a 1ª rodada e não diz nada. (ga-1dd5hvr)
- O funil leva de ~9 s a minutos; o script espera até 7 min e o `flock` impede rodadas sobrepostas.
- O freio (P3 → P2 quando passa do ritmo) é da ga-nx5cqvk.5; aqui o limitador só **avisa**.
