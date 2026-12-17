# supervisor-restart-watchdog — o supervisor morto é religado em ~2 min (ga-o7l5t36)

## Contents

• O que aconteceu em 17/12 · O que o vigia faz agora · Parada deliberada (hold) · KeepAlive: o que o launchd faz e o que falta · Deploy (reload do job) · Provar que funciona · Ler o que ele fez · O que NÃO está resolvido

## O que aconteceu em 17/12
O supervisor (`com.gascity.supervisor`) recebeu SIGTERM às 03:53:25, saiu com **código 0** e ficou 4h40 parado: painéis das crews mortos (143), nenhuma sessão nova, nada despachado, até o Athos ver no celular às 08:3x. O plist tem `KeepAlive = {SuccessfulExit: false, Crashed: true}`: o launchd só religa saída **não-zero** ou crash; um SIGTERM tratado com saída 0 conta como "o job quis sair". O `supervisor-restart-watchdog` rodou a cada 15 min (7 amostras) e gravou `pid:null, fds_state:no_pid, guard_action:unreadable`, que ele lia como "não consegui contar os fds, sem ação". Um job **carregado e sem pid** é um estado próprio (morto), diferente de "vivo" e de "o `launchctl print` não respondeu".

## O que o vigia faz agora
`scripts/supervisor-restart-watchdog.sh`, job `com.gascity.supervisor-restart-watchdog`, **a cada 60 s depois do reload do job** (seção Deploy; até lá o launchd segue rodando a cópia antiga do plist, a cada 900 s):

| estado | o que faz |
|---|---|
| vivo (tem pid) | nada; se havia um registro de queda, remove-o, grava `recovered` e, se houve religamento, avisa p3 que voltou (esse aviso **sempre** fala, mesmo no meio da fase de 30 em 30 min; só sai depois que o registro foi removido) |
| morto há < 45 s | só anota o instante (`.gc/state/supervisor-liveness.json`): o launchd pode estar subindo o job |
| morto há ≥ 45 s | `launchctl kickstart gui/<uid>/com.gascity.supervisor` (sem `-k`: não há processo para matar), espera até 60 s por um pid, `notify -p 4` ("relaunched") |
| religar não pegou | `notify -p 5`; nova tentativa só depois de 120 s; da 4ª tentativa em diante o aviso é de 30 em 30 min. Um aviso que não saiu não conta como enviado (ver «Aviso que não saiu», abaixo) |
| `launchctl print` vazio/ilegível | **não sei**: não faz nada (o `daemon-presence-watchdog` cuida de job descarregado) |
| `.gc/supervisor-hold` | parada deliberada, ver abaixo |
| não consegue gravar o estado (`.gc/state/`) | **não religa** (uma tentativa que não dá para limitar poderia se repetir a cada minuto) e avisa p5, no máximo 1 por 30 min, na 1ª vista e na hora de religar. Se o registro da queda não sai depois que o supervisor voltou, o aviso é outro (1 por 30 min), não um por minuto |
| carimbo do estado no futuro (relógio voltou) | queda, último religar ou último aviso: é lido como ilegível. Guarda a cópia (`.unreadable.<epoch>`), recomeça a carência e não religa por palpite |

A duração que os avisos citam ("DOWN at least N s") conta da **primeira vez que o vigia viu** o job sem pid: a queda real pode ser até um tick mais antiga.

**Aviso que não saiu.** Todo aviso passa por uma função só (`_srw_deliver`): ele saiu quando o `notify` existe no PATH **e** termina com 0 em 20 s. Se não saiu (ausente, falhou ou estourou o tempo), o log diz `WARN: notify …` e o vigia **não** anota «avisei»: nem o `last_notify_epoch` do estado, nem o carimbo dos alarmes «não consigo agir» (em `TMPDIR`), nem o do lembrete de KeepAlive. A próxima rodada que tiver esse aviso para mandar tenta de novo (o lembrete de KeepAlive: a próxima amostra, 14 min depois). Um carimbo para um aviso que ninguém recebeu calaria o aviso seguinte, que funcionaria, pelo prazo inteiro (30 min; 24 h no KeepAlive). A exceção, por desenho, são os avisos «religado» e «voltou»: quando eles saem o registro da queda já foi removido, então, se o `notify` deles falhar, só o `WARN` e o ledger dizem. O teste `supervisor-liveness-edges.selftest.sh` (E10) reprova se algo fora de `_srw_deliver` chamar o `notify`: a próxima cópia desta regra escrita à mão não passa.

A parte cara (lsof, contador `runs`, ledger `supervisor-restart-watchdog.jsonl`) continua **1 vez a cada 14 min** (`SRW_SAMPLE_EVERY=840`): a cadência do ledger e o custo não mudaram. Eventos de liveness vão para um ledger próprio, `.gc/logs/supervisor-liveness.jsonl` (o ledger de amostras assume `delta_since_last` em toda linha).

## Parada deliberada (hold)
Quer parar o supervisor de propósito (manutenção, janela do motor)? Antes: `touch $GC_CITY_PATH/.gc/supervisor-hold`. Com o arquivo **com menos de 2 h**, o vigia não religa (evento `hold`). Passadas 2 h o hold **vence** e ele religa e avisa: hold esquecido repetiria este incidente. Terminou a manutenção: `rm $GC_CITY_PATH/.gc/supervisor-hold`. Hold que existe mas cuja idade não se lê → não religa e avisa p5 (inerte sob dúvida). `gc supervisor stop` **sem** hold será desfeito em ~1-2 min por este vigia, e, com o KeepAlive=true abaixo, pelo próprio launchd em segundos; para parar de verdade, hold + `gc supervisor stop`, ou `launchctl bootout`.

## KeepAlive: o que o launchd faz e o que falta
A amostra audita o KeepAlive de dois lugares, que podem discordar: o job **carregado** (`launchctl print` mostra `semaphores = { successful exit => 0 }` na política condicional) e o **arquivo** plist. Campos `keepalive_loaded` (`conditional` | `not_conditional` | `unknown`) e `keepalive_file` (`always` | `conditional` | `never` | `absent` | `unreadable`) em cada linha do ledger. `not_conditional` só sai de um `print` que tem a linha `state =` (todo `print` real de job tem; conferido em jobs reais em 17/12) e não tem o semáforo; um `print` sem as duas coisas é `unknown`, nunca "tudo certo". Enquanto o job **carregado** for condicional, há um aviso p3 por dia (um lembrete que não saiu não conta: a amostra seguinte tenta de novo). O aviso olha só o job carregado: um plist regravado como condicional sem o job ser recarregado aparece apenas como `keepalive_file=conditional` no ledger, sem aviso, até o próximo reload.

Para o launchd também religar saída limpa (o vigia passa a ser a 2ª linha, não a única):
```bash
P=~/Library/LaunchAgents/com.gascity.supervisor.plist
cp "$P" "$P.bak-$(date +%Y%m%d-%H%M)"
plutil -replace KeepAlive -bool true "$P"
# o arquivo só vale quando o job é recarregado — janela quieta, o supervisor reinicia (`GC_SUPERVISOR_PRESERVE_SESSIONS_ON_SIGNAL=1` pede que as sessões sobrevivam):
launchctl bootout gui/$(id -u)/com.gascity.supervisor && launchctl bootstrap gui/$(id -u) "$P"
```
Atenção: `gc supervisor install` regrava esse plist com o KeepAlive condicional do motor. A auditoria acima avisa (p3) quando o job **carregado** volta a ser condicional; se só o arquivo for regravado, confira `keepalive_file` no ledger (não há aviso). O texto do plist vem do motor (patch de motor: janela).

## Deploy (reload do job)
O plist do repo (`scripts/supervisor-restart-watchdog.plist`, agora `StartInterval=60`) **não** é copiado sozinho: o do `~/Library/LaunchAgents` é uma cópia antiga. Depois que o script novo estiver na raiz `~/gt` (o `town-root-reconciler` puxa em ~25 s depois do merge):
```bash
cp $GC_CITY_PATH/scripts/supervisor-restart-watchdog.plist ~/Library/LaunchAgents/com.gascity.supervisor-restart-watchdog.plist
launchctl bootout gui/$(id -u)/com.gascity.supervisor-restart-watchdog; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.supervisor-restart-watchdog.plist
launchctl print gui/$(id -u)/com.gascity.supervisor-restart-watchdog | grep 'run interval'   # 60 seconds
```
Reload antes do script novo estar na raiz faria o script ANTIGO rodar (e gravar ledger + lsof) a cada 60 s: não faça nessa ordem.

**Até o reload o job carregado segue com `StartInterval=900`**: um supervisor morto é religado 15 a 30 min depois da saída (a 1ª amostra anota a queda, a seguinte religa), não em ~2 min. Nenhum guarda acusa a diferença entre o plist do repo e o job carregado; só o `grep 'run interval'` acima mostra (60 seconds = recarregado).

## Provar que funciona
`bash scripts/supervisor-liveness.selftest.sh` (launchctl falso, relógio posto à mão; reproduz a queda por SIGTERM e prova religar em ≤ 180 s, carência, cooldown, hold, "não sei"; é o teste travado do bug, não se edita), `bash scripts/supervisor-liveness-edges.selftest.sh` (os cantos que o anterior não alcança: limite exato dos 45 s, hold ilegível, os quatro finais de um `kickstart`, "voltou" depois de várias tentativas, estado sem escrita, carimbos no futuro, aviso que não saiu — inclusive o lembrete de KeepAlive e o `notify` fora do PATH —, `print` que não se reconhece, e o detector que só admite uma chamada ao `notify`) e `bash scripts/supervisor-restart-watchdog.selftest.sh` (contador, guarda de fds, sample gate, auditoria de KeepAlive). O teste de produção `packs/town-deltas/assets/prod-tests/gascity/story-ga-xuo89c.sh` espelha a seção K desse último (as duas mutações de `launchctl`): mexeu em uma, mexa na outra no mesmo commit. Prova **ao vivo** (derruba o supervisor de verdade; só com o Mayor, em janela): `launchctl kill SIGTERM gui/$(id -u)/com.gascity.supervisor`, e conferir em ≤ 3 min um pid novo + a notificação + a linha `relaunched` em `.gc/logs/supervisor-liveness.jsonl`.

## Ler o que ele fez
```bash
tail -5 $GC_CITY_PATH/.gc/logs/supervisor-liveness.jsonl | jq -c .
jq -s '[.[]|select(.action=="relaunched")]|length' $GC_CITY_PATH/.gc/logs/supervisor-liveness.jsonl   # religamentos
```
Uma linha de **amostra** (`supervisor-restart-watchdog.jsonl`) com `fds_state=no_pid` e `guard_action=unreadable` diz só o que a guarda de fds viu (job sem pid, nada para contar); o que o vigia fez com o job parado está em `supervisor-liveness.jsonl`.

## O que NÃO está resolvido
- **Quem mandou o SIGTERM às 03:53 não foi identificado.** Nenhum script/ordem da cidade manda TERM ao supervisor (`launchctl stop/kill/bootout`, `pkill`); o `hetzner-nightly-tests` levou 'signal: terminated' 6 s antes, mas o prazo dele (3h50 desde as 02:00) não tinha vencido: parece vítima do mesmo desligamento, não causa. O log do macOS de 03:53:48 mostra dezenas de agentes do sistema recebendo TERM juntos (domínio `gui/501` derrubado, sem reboot): a causa está fora do código da cidade (atualização/política do macOS?). Sem log do launchd daquela hora não dá para provar mais.
- **Dolt volta com prioridade 20** depois de um religar (renasce do launchd, não de um shell prioridade 31): ficou 3-5× mais lento até um `gc dolt restart` manual. Este vigia relança o supervisor, não corrige a prioridade do Dolt: bead à parte.
- Alarme "crew fixada com painel morto": o `crew-no-session-alarm` só cobre as crews em `CREWS_ALWAYS_UP` (hoje `oracle-wa`).
- **«Religado» e «voltou» não são repetidos** se o `notify` deles falhar (o registro da queda já saiu): só o `WARN` no log e o ledger dizem. Os avisos de «não pegou» e de «não consigo agir» são repetidos (ver «Aviso que não saiu»).
- **Saída 0 em laço.** Um supervisor que sai com 0 de novo logo depois de religado gera um aviso p4 `relaunched` a cada ~2-3 min, sem limite: o launchd cobre crash, não este laço. É barulho, não silêncio, e `supervisor-liveness.jsonl` mostra o laço.
- **Carimbo dos alarmes «não consigo agir» em caminho previsível (`ga-tbrbnax`).** Os alarmes `state-unwritable`, `state-unremovable` e `hold-unreadable` se limitam por um arquivo `${TMPDIR:-/tmp}/supervisor-liveness.<chave>.stamp`, criado com `: >`: se alguém plantou um symlink nesse caminho, o `: >` trunca o alvo dele. Exige um processo do **mesmo usuário** (por exemplo, um com escrita restrita ao `TMPDIR`). Para um agente do launchd o `TMPDIR` costuma ser o diretório temporário por usuário (0700), o que **não foi conferido no mini 64**; sem `TMPDIR` o caminho cai em `/tmp`, onde qualquer usuário local escreve. O conserto está pronto e testado em `origin/fix/ga-tbrbnax` (diretório privado 0700, sem symlink, `O_EXCL`) e é o passo seguinte a este merge: ele se apoia em `_srw_deliver`, então o carimbo passa a ser criado **depois** de o aviso sair.
- **Formato do `launchctl print`.** Se um dia a linha `pid = N` deixar de ser reconhecida com o job rodando, o vigia o lê como «morto» e tenta `kickstart` sem `-k` (não mata nada): aviso p5 (`kickstart FAILED` se o `launchctl` sair com código ≠ 0, `no pid within …` se sair com 0 e o pid continuar sem ser lido) a cada 120 s nas 3 primeiras tentativas e depois a cada 30 min. Exigir a linha `state =` antes de ler «sem pid» como morto evitaria isso, mas o `launchctl` falso do teste travado (`supervisor-liveness.selftest.sh`, que não se edita) não imprime essa linha.
- **O reload do plist (60 s) e a prova ao vivo (SIGTERM de verdade, em janela) ainda não foram feitos** e são do Mayor (ga-m02idta). Os testes usam `launchctl` falso. O formato do `launchctl print` (bloco `semaphores`, linha `state =`, job parado sem linha `pid =`, `last exit code = 0`) foi conferido em jobs reais em 17/12; o que **não** foi conferido ao vivo é o código de saída de `launchctl kickstart` (sem `-k`) num job que já está rodando. O religar trata qualquer saída diferente de zero como "não pegou" e avisa p5, mesmo que o supervisor tenha voltado nesse intervalo (a rodada seguinte o vê vivo e avisa que voltou).
