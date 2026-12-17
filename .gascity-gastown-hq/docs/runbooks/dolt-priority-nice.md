# Dolt em prioridade baixa (nice ≠ 0, pri < 31) — detecção, cura e prevenção (ga-0k78d4, ga-ugq1lum)

## Contents

• Por que acontece · O que o detector faz — e o que NÃO faz · Não dá pra consertar com `renice`
• Regra (doutrina) · Cura — quando o alarme disparar (Mayor/Athos, terminal nice 0)
• **Pri de agendamento (ga-ugq1lum): o mesmo sintoma com nice 0** — causa, prevenção, passo do Mayor, cura, limite
• Como fica no ar · Relacionado

**Sintoma:** notify **"Dolt em prioridade baixa"** (ou a linha `NICE ALARM` em
`.gc/logs/dolt-latency-alarm.log`). O `dolt sql-server` **vivo** roda com nice ≠ 0.
Sob contenção ele perde CPU para qualquer processo nice-0: **lento por construção**, e as
medianas de latência/conexões do alarme vizinho não apontam isso como causa.

**Quem age:** Mayor (ou Athos, num terminal nice 0). **Sessão pool/efêmera não reinicia o Dolt.**

---

## Por que acontece

1. **ga-rj7b1a** (`scripts/claude-lowprio.sh`) faz toda sessão pool/efêmera (dog, wa/ps-worker,
   gate-reviewer, refiners, deacon, boot) nascer em **nice 15**, e tudo que ela dispara herda esse
   nice. **Ainda não está no ar** (19/09: em `gate:queued`; o shell de uma sessão pool mediu nice 0)
   — o detector foi posto **antes**, e já vale hoje: qualquer pai com nice ≠ 0 produz o mesmo
   efeito (regra 3 abaixo: `cmd &` no zsh roda em nice +5).
2. O Dolt **não** é blindado disso: `gc-beads-bd.sh` (system pack, ~linha 2098) sobe o servidor
   como **filho de quem rodou** `gc dolt start|restart` — `nohup sh -c 'exec dolt sql-server …' &`,
   sem `nice`/`renice`/`taskpolicy`. Um start feito à mão de dentro de uma sessão embrulhada
   deixa o Dolt em nice 15 — o **oposto** do que ga-rj7b1a quer.
3. **Não afeta** o respawn normal: o supervisor roda em nice 0 (filho do launchd).

## O que o detector faz — e o que NÃO faz

Roda **dentro do job que já existe** (`com.gascity.dolt-latency-alarm`, launchd, a cada 60 s, com
trava de instância única): sem job novo, sem poll novo. **Só detecta** — não faz renice, restart
nem kill. Três estados, nunca colapsados:

| estado | quando | efeito |
|---|---|---|
| **ok** | nice do PID vivo = 0 | silêncio; se havia alarme ativo, limpa e avisa "Dolt voltou a nice 0" |
| **alarme** | nice ≠ 0 (positivo ou negativo) | **um** notify por episódio (marcador `/tmp/dolt-latency-alarm.nice-active`) |
| **desconhecido** | sem Dolt vivo, ou `ps` falhou / devolveu algo que não é UM inteiro | **nunca vale como 0**: não levanta nem limpa alarme; loga; após 3 ticks seguidos avisa **uma vez** "não consegui ler o nice" |

- O PID vem de `dolt_server_pid` (`scripts/dolt-pid-lib.sh`: executável `dolt` **e** socket LISTEN
  verificados), nunca de arquivo nem de `pgrep | head -1`.
- Alarme de nice e alarme de latência têm **marcadores separados** — um nunca limpa o outro.
- Kill switch: `DOLT_LATENCY_ALARM_ENABLED=0` (loga, não notifica; vale para os dois sinais).
  Limiar do "detector cego": `DOLT_NICE_UNKNOWN_NOTIFY_AFTER` (padrão 3; valor inválido volta a 3).
- Custo medido (19/09): **~53 ms** por tick (`dolt_server_pid` ~45 ms + `ps` ~3 ms), contra um
  tick inteiro de ~12–13 s dominado pelas sondas de latência que já existiam.

## Não dá pra consertar com `renice`

Baixar o nice exige root. Medido em 19/09 neste host, como o usuário do daemon:

```
renice 0 -p <pid>        → renice: <pid>: setpriority: Permission denied   (rc=1)
renice -n -15 -p <pid>   → renice: <pid>: setpriority: Permission denied   (rc=1)
renice 19 -p <pid>       → ok (subir o nice é permitido — o controle prova que o renice funciona)
```

A cura é **reiniciar o Dolt a partir de um pai nice 0**.

---

## Regra (doutrina)

1. **Não reinicie o Dolt de dentro de sessão pool/efêmera.** Escale para o Mayor com evidência
   (protocolo "Dolt trouble" do `CLAUDE.md`: coletar diagnóstico antes; nunca `kill -QUIT`).
2. **Depois de QUALQUER start/restart manual do Dolt, confira o nice:**

   ```bash
   source /Users/athos/gt/.gascity-gastown-hq/scripts/dolt-pid-lib.sh
   ps -o ni= -p "$(dolt_server_pid)"     # esperado: 0
   ```

   Saída vazia ou erro = **não consegui ler** (não é "0"). PID sempre do processo vivo.
3. **zsh:** um job em background (`cmd &`) roda em **nice +5** (opção `BG_NICE`, ligada por padrão —
   medido em 19/09: `sleep 25 &` → nice 5). Não rode `gc dolt start|restart` em background num zsh.

## Cura — quando o alarme disparar (Mayor/Athos, terminal nice 0)

1. **Confirme** o nice do PID vivo (comando da regra 2) e ache quem o subiu: siga a cadeia de pais
   (`ps -o pid=,ppid=,ni=,comm= -p <pid>`, depois `-p <ppid>`, …) até o primeiro ancestral com
   nice ≠ 0 — é a sessão embrulhada que fez o start à mão.
2. **Diagnóstico antes de reiniciar** (passos 1–2 do protocolo "Dolt trouble" do `CLAUDE.md`):
   `gc dolt sql -q "SHOW FULL PROCESSLIST"` e `gc dolt status`. Um restart às cegas destrói a evidência.
3. **Confira o SEU shell antes de agir:** `ps -o ni= -p $$` tem de dar `0`. Se não der, você
   reproduziria o problema — abra um terminal nice 0.
4. Reinicie **desse shell nice 0**: `gc dolt restart` (o Dolt nasce como filho de quem chamou).
5. **Verifique:** `ps -o ni= -p "$(dolt_server_pid)"` = 0. Em até ~2 ticks (2 min) o log traz
   `NICE alarm CLEARED` e chega o notify "Dolt voltou a nice 0".
6. Se o alarme **voltar** depois de um restart limpo, algo além de sessão pool está subindo o
   Dolt em nice ≠ 0: refaça o passo 1 antes de reiniciar de novo.

## Pri de agendamento (ga-ugq1lum): o mesmo sintoma com nice 0

**Sintoma:** notify **"Dolt: pri de agendamento baixo"** (linha `PRI ALARM` no mesmo log). `ps -o ni=`
dá `0` — o detector de nice fica **mudo** — mas `ps -o pri= -p <pid>` do Dolt dá **20** (ou 4)
enquanto uma sessão normal dá **31**. É a mesma perda de CPU sob contenção, por outra causa.

**Causa (medida em 17/12/2026 com jobs descartáveis do launchd):** o `pri` herdado vem da **classe
do job**, não do nice. Job **sem `ProcessType`** = classe "daemon": todo filho nasce em **pri 20**.

| `ProcessType` do job | pri do filho |
|---|---|
| (ausente) · `Standard` | **20** |
| `Interactive` | **31** |
| `Adaptive` · `Background` | **4** |

`nice` não mexe nisso (um shell nice 15 mediu pri 31) e `renice` não muda `pri`. Em 17/12 03:53 o
supervisor religou e o Dolt voltou de um job sem `ProcessType` (`com.gastown.dolt-server`, o
`gc dolt restart` do `dolt-hang-watchdog.sh` ou o `_resurrect_dolt` do `dolt-disk-floor-guard.sh`:
os três eram daemon-class) em pri 20 com ni 0: a cidade ficou 3–5x mais lenta por ~5 h até o Mayor
reiniciar o Dolt de um shell pri 31. O detector de nice leu `ni=0 = ok` o tempo todo.

**Prevenção (no repo):** `ProcessType Interactive` em **todo job que pode subir o Dolt** —
`com.gastown.dolt-server` (`scripts/com.gastown.dolt-server.plist`; só existia ao vivo),
`com.gascity.dolt-hang-watchdog` (`scripts/…`; só existia ao vivo), `com.gascity.dolt-disk-floor-guard`
(`packs/town-deltas/assets/…`) — e no `com.gascity.dolt-latency-alarm`, cuja prioridade é a
**referência** do detector. Trava: `bash scripts/dolt-launcher-priority.selftest.sh` descobre esses
plists pelo que eles **executam** (não por lista à mão), falha se algum não for `Interactive`, falha se
achar menos de 4 (glob quebrado não vira "tudo certo") e prova a checagem em mutantes (sem chave,
`Standard`, `Adaptive`, `Background`, plist ilegível). Com `--live` (só leitura) compara
`~/Library/LaunchAgents` com o repo e imprime `DRIFT`/`UNKNOWN`.

**Detecção (a rede por baixo):** `dolt-latency-alarm.sh` lê também `ps -o pri=` no mesmo tick, mesmos
3 estados e um notify por episódio. **Referência = o `pri` do próprio job do detector** (`$$`), nunca
o literal 31: alarme se o Dolt está **abaixo** dela. Não lê ⇒ `unknown` (nunca ok); não reinicia nada.
Marcadores próprios (`.pri-active`, `.pri-unknown`): nenhum alarme limpa outro.

**Passo do Mayor (ao vivo — o merge sozinho NÃO basta: o plist vivo só vale depois de recarregado):**

1. `bash scripts/dolt-launcher-priority.selftest.sh --live` → lista o que está em `DRIFT`.
2. Recarregue, **nesta ordem**: `com.gascity.dolt-latency-alarm` primeiro (a referência tem de ser 31
   antes de o detector julgar o Dolt), depois `com.gascity.dolt-hang-watchdog` e
   `com.gascity.dolt-disk-floor-guard` (jobs de `StartInterval`, não tocam o Dolt):
   `launchctl bootout gui/$(id -u)/<label>; cp <plist do repo> ~/Library/LaunchAgents/<label>.plist; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<label>.plist`.
   O destino leva SEMPRE o nome do **label** (`<label>.plist`): o arquivo do repo do `disk-floor-guard` é
   `packs/town-deltas/assets/dolt-disk-floor-guard.plist`, e copiar com o nome do repo deixa um segundo
   arquivo de mesmo `Label` ao lado do que o `bootstrap` recarrega (o `ProcessType` não mudaria). O plist
   vivo do `hang-watchdog` hoje NÃO traz `BEADS_DOLT_AUTO_START=0`; a cópia do repo traz (ga-d3ryi7k): o
   passo 2 fecha também essa lacuna.
3. `com.gastown.dolt-server`: **não recarregue com o Dolt no ar** (ACTIVATION SAFETY no próprio
   plist). Copie o arquivo e deixe valer no próximo boot ou numa janela de manutenção.
4. Depois do próximo start/restart do Dolt: `source scripts/dolt-pid-lib.sh; ps -o pri= -p "$(dolt_server_pid)"` = `31`
   (`dolt_server_pid` é função dessa lib, não comando). **Esta é a prova de que valeu.** O `--live` do passo 1
   lê o ARQUIVO em `~/Library/LaunchAgents`, não o job carregado: um `cp` sem `bootout`/`bootstrap` aparece
   `ok` com o launchd ainda rodando a definição velha. Para ler o job carregado:
   `launchctl print gui/$(id -u)/<label> | grep -i 'process type'`.
5. Fora do lint: `com.gascity.supervisor` (plist não versionado) também pode religar o Dolt; a classe dele não
   foi medida aqui. Confira com `launchctl print gui/$(id -u)/com.gascity.supervisor`; até lá o alarme de pri
   é a rede.

**Cura quando o alarme de pri disparar:** a mesma da seção acima — Mayor, diagnóstico antes, reinicie
de um shell com **`ps -o pri= -p $$` = 31** (`gc dolt restart`), confira o `pri` do PID novo. Nenhum
guard reinicia sozinho (um restart na base do palpite é como Dolt lento vira Dolt morto). Se o alarme
voltar depois de um restart limpo, outro job sem `ProcessType` está subindo o Dolt: ache-o na cadeia de
pais (`ps -o pid=,ppid=,pri=,comm= -p <pid>`, depois `-p <ppid>`…) e some-o ao lint.

**Limite conhecido:** como a referência é o próprio job do detector, um detector ainda **sem** o
`ProcessType` recarregado (pri 20) compara 20 com 20 e diz `ok`. Por isso o passo 2 começa por ele.
E o lint só enxerga plist **versionado**: um job novo, só ao vivo, que suba o Dolt, só aparece pelo alarme.

---

## Como fica no ar

- Job: `com.gascity.dolt-latency-alarm` (`/bin/bash`, `StartInterval` 60). Executa
  `scripts/dolt-latency-alarm.sh` **direto do checkout principal**: merge + deploy
  (`git pull --ff-only` do `origin/main`) = vivo no próximo tick. O **script** não precisa de reload;
  o `ProcessType` do **plist** precisa (passo do Mayor acima, ga-ugq1lum).
  Conferir: `launchctl print gui/$(id -u)/com.gascity.dolt-latency-alarm`.
- Estado: `/tmp/dolt-latency-alarm.nice-active` (episódio) e `.nice-unknown` (streak de "não li");
  idem `.pri-active` / `.pri-unknown` para o sinal de pri.
  Log: `.gc/logs/dolt-latency-alarm.log`.
- Teste: `bash scripts/dolt-latency-alarm.selftest.sh` (~65 s; seção 5 = detector: `ps` real contra
  `getpriority(2)` do kernel, contrato de parse, classificação dos 3 estados e ticks completos; seção 6 =
  o mesmo para o `pri`). Lint dos plists: `bash scripts/dolt-launcher-priority.selftest.sh`.

## Relacionado

ga-rj7b1a (`claude-lowprio.sh`, o nice 15 das sessões pool) · ga-nnvym3 (sling) · ga-l23lwma (pilot/gate em
`Interactive`, mesma causa) · ga-o7l5t36 (o supervisor que ficou fora do ar na religada de 17/12) ·
`scripts/dolt-hang-watchdog.sh` (hang confirmado) · `scripts/dolt-latency-alarm.sh` (este detector)
