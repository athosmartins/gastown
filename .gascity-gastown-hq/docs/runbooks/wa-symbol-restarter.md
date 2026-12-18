## Contents

O problema · O que o job faz · Quem reinicia quando · O que ele recusa · Como ligar · Ler o log · Como provar · Limites conhecidos

# wa-symbol-restarter — reinício automático, depois do merge, só dos serviços do WA que usam o código que mudou (ga-ultd2lp.2)

## O problema
Medido em 17/12: 27 serviços do WhatsApp rodavam código de 13-15/12 porque nada os reinicia fora do `restart_policy.yaml` (o reinício das 04:07 é só de 4); o Mayor reiniciou à mão e, 1 h depois, o detector já mostrava 48 «stale» de novo (uma lib compartilhada mudou). O funil «no ar em ≤ 2 h» caiu a 71% (meta 95%). As fatias ga-ultd2lp.1.x deram alarme e medida, não o reinício.

## O que o job faz
`scripts/wa-symbol-restarter.py`, por launchd (`com.gascity.wa-symbol-restarter`, a cada 1811 s, instância única por flock). Por rodada:
1. Lê o ranqueamento por SÍMBOLO do WA (`scripts/daemon_refresh_advisory.py --json`, o mesmo do `daemon-refresh.sh`). **SYMBOL-CONFIRMED** (chama o símbolo que mudou) entra; **CLOSURE-ONLY** (só importa o arquivo) é cosmético (regra DEPLOY/RESTART HYGIENE) e **nunca** é reiniciado.
2. Classifica cada um (tabela abaixo), ordena do menos ao mais sensível e reinicia UM por vez: `launchctl kickstart -k`, pid novo vivo, estável por 10 s e, se o `restart_policy.yaml` declara `health_ports`, a porta responde.
3. Um falhou → **para tudo** e manda `notify` prio 4 (o que reiniciou antes fica dito). 2 falhas seguidas do mesmo serviço = quarentena de 6 h (os outros seguem nas rodadas seguintes).
4. Depois de reiniciar, apaga os carimbos `whatsapp_automation__*` de `.gc/pending-restart-recheck/`: o reconciler do `story-delivery` (ga-kqdrpdz) re-confere a bead na varredura seguinte e solta o `delivery:pending-restart` COM PROVA (início do processo contra o reflog do checkout). O job não mexe em bead nenhuma.

## Quem reinicia quando
| classe | quem | regra |
|---|---|---|
| `own` | `demand_dashboard.py` | pelo guardado do WA (`restart_demand_dashboard_guarded.sh`: pausa, drena, reinicia, despausa). rc 3/4/5 (rodada ou reposição em curso, dreno não acabou) = **adiado**, a fila volta; rc 1 ou sem execução = falha (a fila pode ter ficado pausada: o aviso diz) |
| `guarded` | tem entrada em `restart_guard_scripts` (central_sender, inbound_sweep, classification_dashboard…) | a guarda do WA, a qualquer hora: rc 0 reinicia; 1, 2, sem execução = adiado |
| `window` | `notify_only_locked` (frota-dashboard: força-parar o WhatsApp dos aparelhos), quem ENVIA a cliente sem guarda (`auto-response*`, `call-autoreply*`, `followup-handler`, `referral-outreach`, `inbound-reply-alerter`, `pipedrive*`) e **todo serviço que nenhuma lista cita** (ex.: `voicebot-campaign-run`, KeepAlive que conduz a campanha de voz: reiniciar sem saber de ligação em curso corta ligação) | só 00-06 h locais (`WSR_WINDOW`) e sem cliente HTTP em voo |
| `plain` | ALLOWLIST: `auto` do policy, a chave opcional `symbol_restart_plain` (lista de `.py`, no policy do WA) ou a lista `PLAIN_OK` do script (nomes que o Mayor e os dogs reiniciaram ociosos) | sem cliente HTTP em voo (ESTABLISHED na porta que o serviço escuta, 3 leituras seguidas; sem porta de escuta não há o que esperar) |
| `skip` | `sensitive_daemons` SEM guarda (webhook_receiver, conversation_monitor); clone que não é o checkout de runtime | nunca; só humano |

## O que ele recusa
- Ranqueamento, `restart_policy.yaml`, estado ou `launchctl list` ilegíveis → nada é reiniciado nessa rodada (rc 1). 3 rodadas cegas seguidas = UM aviso ao Mayor; uma leitura boa zera. Ilegível nunca vale «ocioso» nem «nada a reiniciar».
- Checkout do WA atrás de `origin/main` (`git merge-base --is-ancestor`): adia tudo. O detector compara contra `origin/main`; reiniciar com o checkout atrás não carregaria o merge e o serviço seria reiniciado de novo a cada rodada.
- O processo do ranqueamento já não existe (já reiniciado por outro caminho) ou o job não tem pid vivo no launchd: pula. O pid novo é provado contra o pid do JOB no launchd (um wrapper `.sh` tem pid diferente do `.py` que o ranqueamento vê). Mesmo serviço: no máximo 1 reinício por hora (`WSR_COOLDOWN_SEC`); um merge novo depois disso reinicia de novo na hora seguinte.

## Como ligar
O plist NÃO está carregado ao mergear (mergeado ≠ vivo); fica em `scripts/` de propósito, o deploy só instala plist de `packs/town-deltas/assets/`. Primeiro olhe o que ele faria (read-only: roda o ranqueamento, as guardas e as sondas; nenhum kickstart, estado, aviso nem carimbo):
```bash
WSR_DRY_RUN=1 python3 scripts/wa-symbol-restarter.py     # qualquer valor ≠ 0 liga o dry-run; só "0" age
cp scripts/com.gascity.wa-symbol-restarter.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.wa-symbol-restarter.plist
```
O plist vem com `WSR_DRY_RUN=0`: a 1ª rodada age. Para observar antes, ponha `WSR_DRY_RUN=1` no plist. Kill-switch: `WSR_ENABLED=0`. Registrar no `daemon-presence-watchdog.sh` DEPOIS de carregar (cada rodada escreve `start` no `.out`; 3× o intervalo = 5433 s).

## Ler o log
`.gc/logs/wa-symbol-restarter.out`: `ranking: N symbol-confirmed, M closure-only…`, depois uma linha por serviço: `RESTARTED` (pid A->B), `DEFER` (motivo: janela, cliente em voo, guarda, cooldown, checkout, `ps ilegível`: o `ps` não respondeu e o job não sabe se o processo do ranqueamento ainda existe; a próxima rodada repete), `SKIP` (quarentena, só humano, pid mudou: o `ps` respondeu «sem o processo»), `FAIL … PARO TUDO` (a prova do pid novo também diz «ps ilegível» quando foi o `ps` que não deixou provar), `WARN: estado NÃO gravado: …` (o disco não aceitou o estado DEPOIS de um reinício, de uma falha ou da zerada da contagem cega: o reinício já valeu, mas a próxima rodada não verá o cooldown, a contagem de falhas/a quarentena ou a zerada; confira o disco: se continua cheio, o gravo de antes do próximo kickstart já barra o reinício seguinte), `WOULD restart` (dry-run). Estado: `.gc/state/wa-symbol-restarter.json` (por label: `last_ok`, `fails`, `quarantine_until`; `blind`).

## Como provar
`python3 scripts/wa-symbol-restarter.selftest.py` (132 casos: política sem PyYAML, classes, janela (inclusive o relógio que cruza as 06:00 durante o ranqueamento e as sondas), leitura cega, cooldown, quarentena, ordem, falha que para tudo, wrapper `.sh` com pid do job ≠ pid do `.py`, guardado do demand, estado ilegível/que não grava, o `ps` nos três estados (vivo, sem o processo, ilegível) em `decide()` e na prova do pid novo, o disco que enche DEPOIS do kickstart, kill-switch e flock com o processo real) e `python3 scripts/wa-symbol-restarter.repro.selftest.py` (a cena do bug, travada pelo repro-lock: falha no código de antes) e `python3 scripts/wa-symbol-restarter-ga-2flavjz.repro.selftest.py` (os 2 RAROS que o gate deixou na ga-ultd2lp.2, ga-2flavjz, também travado: `ps` que não responde lido como «já reiniciado» e `save_state` calado depois do reinício; 6 falhas no código de antes). Bateria de 47 mutantes sobre o script: 47 mortos; mais 27 mutantes sobre o conserto da ga-2flavjz (inclusive o do revisor, «ps falhou = vivo», e o bug original, «ps falhou = morto»): 27 mortos, e o único que sobrevive é equivalente (`not up` ≡ `up is False` depois do ramo `None`). Na 1ª passada 7 sobreviveram e viraram casos: rc≠0 com JSON válido, motivo do kickstart, lsof contraditório, porta de saúde, aviso em dry-run, prova do pid novo contra o pid do JOB (wrapper cujo kickstart não trocou o pid) e dry-run que movia o estado corrompido. A releitura final do diff achou mais 2 defeitos reais, hoje com caso: estado que não grava ANTES do kickstart (sem gravar não há cooldown: agora não age, rc 1) e o reset da contagem de rodadas cegas que só era gravado se houvesse restart (somava rodadas não seguidas). Rode um mutante com `WSR_UNDER_TEST=<cópia>`, sob `heavy-guard.sh --max-file-mb 512`.

## Limites conhecidos
- **Custo do ranqueamento (medido 18/12, load 170-240):** ~100 s de CPU (72 s user + 28 s sys), mas a 1ª medição levou 15 min 55 s de relógio e estourou um teto de 900 s (10% de CPU: a máquina o deixa esperando); a 2ª, sem teto curto, terminou em 956 s (load 200) com 8 symbol-confirmed e 27 closure-only. Por isso o teto é `WSR_ADVISORY_TIMEOUT` = 2400 s e o intervalo 1811 s; o flock impede dois ao mesmo tempo. Estourou = rodada cega (log `BLIND`), não reinício. Por causa dessa demora a janela 00-06 h, o cooldown, `last_try`/`last_ok` e a quarentena leem o relógio (`clock()`) na hora de decidir e de agir, nunca a hora do início da rodada: ranqueamento que começa às 05:50 e termina às 06:06 adia o sender («fora da janela»); `last_ok` é a hora em que o reinício terminou. Com a máquina assim, o pior caso de uma bead mergeada entrar no ar é: espera até 1811 s pela próxima rodada + o ranqueamento + o próximo re-check do reconciler; confirme na medida diária do `pending-restart-age-alarm` depois de ligar.
- Serviço novo (nenhuma lista o cita) só reinicia na madrugada até alguém revisar que é sem estado nem envio e pô-lo em `symbol_restart_plain` (policy do WA) ou `PLAIN_OK` (script). Ao vivo em 18/12 isso segurou `assertiva` e `voicebot-campaign-run` para a janela; reiniciaram na hora só os revisados (ex.: `contacts-auth`). Poller sem porta de escuta revisado confia no SIGTERM gracioso dele.
- `window` sem guarda reinicia na madrugada sem prova de «nenhum envio em voo»: é a ordem do Mayor na ga-ultd2lp.2; o que tiver guarda emparelhada usa a guarda a qualquer hora.
- O job só reinicia; fechar a bead continua sendo do reconciler (cap de 6 re-checks por varredura): com muitas beads presas o último solta na 2ª ou 3ª varredura.
