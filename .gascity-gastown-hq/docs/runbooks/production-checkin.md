# Check-in de produção (script, custo zero)

## Contents

O que é · O que mede · Presença e cadência · O que acontece numa anomalia · Contrato do ritmo semanal · Instalar · Rodar à mão · Limites

Bead ga-nx5cqvk.4 (decisão 6 do épico ga-nx5cqvk, «Economia de tokens P0»). **Mergeado ≠ vivo: nada roda até o `launchctl bootstrap` abaixo. Quem carrega o plist (e tira o cron horário do Mayor) é o Mayor.**

## O que é

`scripts/production-checkin.py` substitui a conferência horária que o Mayor fazia com modelo. A medida é script (zero token): roda o `production-funnel.py --json` (só lê), aplica as regras e só uma **anomalia** acorda uma sessão curta de pool, nunca o Mayor. Job: `com.gascity.production-checkin`, a cada 5 min; o script mede só quando a hora da cadência chegou.

## O que mede

Cada regra tem **três estados**: anomalia · ok · **não medido**. Não medido nunca vira ok nem acorda ninguém; aparece no resumo e no JSON com o motivo.

| Regra | Anomalia quando | Não medido quando |
|---|---|---|
| `zero_mergeadas` | a última hora **completa** teve 0 mergeadas (normais + `raro-de:*`) | célula sem valor, só hora parcial, 0 normais com rótulo ilegível |
| `fila_baixa` | fila despachável < 20 na hora mais recente com leitura | nenhuma hora com leitura |
| `maquina_cheia` | RAM ≥ 90% na hora mais recente de uma máquina medida (CPU não conta: o mini trabalha a 90%) | `recursos` ausente/ilegível ou nenhum host com RAM lida |
| `disco_baixo` | < 6 GB livres na cidade (o piso do `heavy-guard`) | `disk_usage` falhou |
| `conta_fora_do_ritmo` | uma conta usou da semana mais que a fração já decorrida + 5 pontos | `.gc/token-pace.json` ausente, torto, velho (> 6 h) ou sem conta válida |

Funil que não roda, estoura 7 min ou devolve JSON sem `horas` = **rodada cega**: notify (no máximo 1 a cada 6 h) e rc 1. Silêncio nunca é produção saudável.

## Presença e cadência

Presença do Athos, em ordem: (1) **override manual** `.gc/athos-presence.override` = `{"estado":"ativo|ausente","ate":<epoch>}` (vale até `ate`; torto ou vencido é ignorado e a razão diz isso); (2) o **veredito do notebook** no funil: «Athos está no MBP» com motivo positivo (`input_recente`, `tela_em_uso`, `forcado`) = ativo; notebook aberto e medido = ausente; qualquer outra coisa = **não sei**.

| Situação | Cadência |
|---|---|
| Athos ausente | 20 min |
| Athos ativo ou não sei | 60 min (o ritmo do cron antigo) |
| fila despachável só de P2 ou pior (sobre qualquer presença) | 120 min |

Ativo recebe só anomalia e o resumo do dia. Resumo: 1 notify por dia, a partir das 21 h locais (fura a cadência, repete se o notify falhou).

## O que acontece numa anomalia

Anomalia nova, ou que persiste depois de 3 h: **uma bead P0** (`task`, `origem:production-checkin`, `gc.routed_to=gastown.dog` — `PCI_ROUTE` muda; **sem** `story:approved`/`exec:auto`, aprovação é do Athos) e **um notify P4**. Se já há uma bead aberta com o rótulo, comenta nela. O aviso só conta se o notify saiu (rc 0) e a bead existe; senão repete na rodada seguinte. Anomalia que o funil volta a medir como ok sai do estado (a próxima ocorrência avisa na hora); **não medido não resolve**.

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

- Presença mede o **notebook**, não a conversa pelo celular: quem fala com o Mayor só pelo celular usa o override.
- O funil leva de ~9 s a minutos; o script espera até 7 min e o `flock` impede rodadas sobrepostas.
- O freio (P3 → P2 quando passa do ritmo) é da ga-nx5cqvk.5; aqui o limitador só **avisa**.
