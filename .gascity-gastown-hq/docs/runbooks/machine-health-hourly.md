# Saúde horária das máquinas

## Contents

O que é · O que mede · O que acontece quando falha · Veto · Instalar · Rodar à mão · Limites e fatia seguinte

Bead ga-3gh8dx7.3 (épico ga-3gh8dx7). **Mergeado ≠ vivo: nada aqui roda até o `launchctl bootstrap` abaixo (decisão do Mayor).**

## O que é

`scripts/machine-health-hourly.py`, de hora em hora (`com.gascity.machine-health-hourly`, RunAtLoad false: a 1ª rodada sai 1 h depois de carregar). Nasceu de 08/12: o MBP passou o dia com 0 sessões (claude 2.1.143, login expirado, sessões morrendo ao iniciar) e ninguém soube até o Athos perguntar. Mede o mini e cada host de `.gc/session-ssh.json` (mbp, mini16, hetzner).

## O que mede

1. **Login**: UMA chamada de modelo real (`claude -p`, haiku) com a chave da conta `current` do pool (a que a sessão leva no host com `claude_account`; um host sem o bloco recebe a mesma chave, e a medida vale para a conta do pool, não para o login local dele). A chave vai pela entrada padrão do ssh, nunca por argv, arquivo, estado, log, bead ou notify. Classificação do `hetzner-claude.py` (ok · quota · expired · unknown).
2. **Versão** do claude contra a MAIOR vista: igual = ok; até `MHH_VERSION_LAG_MAX` (30) atrás = aviso; mais = falha. O alvo é igualdade (o atualizador noturno da .1 a mantém); a tolerância existe para um release do dia não virar alarme. Só a linha INTEIRA do `claude --version` (`2.1.302 (Claude Code)`) é uma versão: outro texto (erro de shell, caminho com `v20.11.0` no nome, aviso do node) nunca entra na comparação nem vira a «maior vista»; vira falha («claude não roda no host») ou, se a chamada de modelo do mesmo host respondeu, «não sei».
3. **Última tentativa de sessão** do host nas últimas 2 h (`events.jsonl` do provider): `started` que morreu em 5 min com saída de falha, ou recusa de preparo/login = falha. Cada falha pesa UMA vez (`starts_ack`): vetado o host não recebe tentativa nova, e sem isso ele nunca provaria que voltou. Sessão que parou em 5 min com o `.exit` ilegível ou vazio = não sei (`sem arquivo .exit` = nenhuma falha registrada pelo lançador: vale para a parada normal e também para a sessão morta à força, e a sonda não as distingue).
4. **Presença/teto**: o veredito do provider SEM o veto. Diz se o host DEVERIA produzir. Host que dorme (MBP) que o gate recusa não é sondado: `idle`. Vale qualquer `ok: false` do gate, não só a política (Athos nele, pausa, bandeira): «MBP sem saúde ou fora do ar (rc N)», o prazo de 60 s e a checagem que não rodou entram igual, porque um notebook fechado não pode alarmar. A recusa de dias aparece em `idle_streak` (estado e linha da rodada: «idle há N rodadas»); não há notify por ela.

Estados: `healthy` · `sick` · `unknown` (nada medido falhou, mas algo não se leu: ssh mudo, cofre fechado) · `idle`. Não lido nunca vira ok nem falha.

## O que acontece quando falha

- `sick` novo: **bead P0** (`machine-health:<host>`, 1 por host: se já há uma não fechada, comenta; sem `exec:auto`, `next-action:mayor`) e **um notify P4** por rodada, só para host que DEVERIA produzir e **nunca por cota** (regra da cidade; cota também não abre bead, é da conta).
- `unknown` 3 rodadas seguidas num host que deveria produzir, ou cujo veredito de presença não se leu (`produzir=None`): notify (cego há 3 h), sem bead.
- Rodada cega (config do provider ilegível, provider que não carrega): notify (no máximo 1 a cada 6 h) e rc 1. Silêncio nunca é saúde.
- Recuperou: comentário na bead e veto apagado; **a bead não fecha sozinha** (host que oscila abriria e fecharia à toa). `bd` fora: `bead_pending` no estado e a rodada seguinte repete; o veto e o notify não dependem do `bd`. O comentário de recuperação que o `bd` recusar também repete (`recover_pending`).
- Notify que falha não some: o aviso de host fica em `notify_pending` no estado e sai na rodada seguinte; a rodada cega só marca o prazo de 6 h se o notify saiu.

## Veto

`sick` grava `<GC_HEALTH_DIR ou cidade/.gc/machine-health>/veto-<host>.json` `{until, reason}`. Quem lê: o provider (`health_veto`) recusa `gate <host>` (`saúde: <motivo>`, sem ssh; é o que o oráculo do Pilot e a lib de revisores perguntam para o MBP e o mini16) e `start` de sessão real; o `hetzner-claude.py gate` (o que `hetzner-capacity.py` e a lib de revisores perguntam para o Hetzner) devolve `unknown` com o motivo (no host com `claude_account`; sem o bloco só o provider, em `gate <host>` e `start`, lê o veto). `gc-session-ssh --dry-run start` mostra o veto vivo em `health_veto`, à parte de `would_refuse` (o instalador conta `would_refuse` como problema). A sessão `remote-test-*`/`remote-e2e-*` passa, para provar o host. Vale 3 h e cada rodada `sick`/`idle`/`unknown` renova (host que dorme doente continua vetado); `healthy` apaga. Arquivo ilegível ou com `until` a mais de 24 h **recusa** (o lado inerte): apague-o à mão se o host está bom. Vencido = sem veto: se o job parar, o host volta sozinho em 3 h.

## Instalar

`cp $GC_CITY_PATH/scripts/com.gascity.machine-health-hourly.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.machine-health-hourly.plist`. Antes, ensaio sem escrever nada: `python3 -I scripts/machine-health-hourly.py --dry-run`. Se o engine definir `GC_EXEC_STATE_DIR` para o provider, ponha a MESMA variável no plist (os eventos de sessão vêm de lá). Logs: `.gc/logs/machine-health-hourly.{out,err}`; estado: `.gc/machine-health/state.json`.

## Rodar à mão

`python3 -I scripts/machine-health-hourly.py [--json] [--dry-run]`. Uma chamada de modelo por host (centavos). Selftest: `bash scripts/machine-health-hourly.selftest.sh` (stubs; 20 casos, 31 mutantes e 2 controles).

## Limites e fatia seguinte

- Não provado ao vivo (só o selftest com stubs): o MBP de verdade (`claude -p` por ssh com a chave na env), o formato real do `.exit` de uma sessão que morre na largada (regex `saiu com N`), o ramo `admission` do mini16, o `session_env` real do host e o `hetzner-claude.py` lendo o veto de um provider real (só o selftest dele, com stub).
- A tolerância de versão (30) é palpite calibrado no caso 2.1.143 × 2.1.339; ajuste por `MHH_VERSION_LAG_MAX` no plist.
