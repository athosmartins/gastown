# Trava de sono do MBP entre sessões (ga-z7wcapj)

## Contents

• O que é e o estado hoje · A regra · As peças · Como ligar (na ordem, quando o MBP voltar à rede) · Como desligar · Como ler e provar a noite e o dia · O que NÃO está provado · Testes

## O que é e o estado hoje
Com o offload ligado e o Athos fora, o MBP fica **acordado e na rede mesmo sem sessão da cidade nele**. Em 13/12 ele saiu do Tailscale às ~03:20 e ficou fora o dia inteiro: a trava da ga-sb2oyz0 (`caffeinate -i -s -w $$` no lançador) só vive enquanto há sessão, e o Pilot não manda trabalho a um host que não responde. O funil também só contava o MBP das 20 às 08 h pelo relógio; agora conta pela presença (ver `production-funnel.md`, indicador 8).

**Estado: MERGEADO ≠ VIVO.** Nada disto roda até: (1) o MBP voltar à rede, (2) `mbp-offload.sh keepawake install` rodar nele e (3) o job do mini ser carregado (passos em «Como ligar»). A bead pede exatamente isso: instalar só quando o MBP voltar.

## A regra
O MBP segura o sistema acordado (`caffeinate -i -s -w <pid do laço>`) só com as QUATRO condições juntas; qualquer uma que falhe, ou que não se consiga ler, solta (o sono volta a ser do macOS):
1. **O mini autorizou:** `~/gt-remote/OFFLOAD_LEASE` existe e foi renovado há ≤ 30 min. É a bandeira `.gc/mbp-offload.on` replicada COM PRAZO: mini fora do ar, ou offload desligado com o MBP fora do alcance, e a autorização vence sozinha.
2. **O Athos não pausou** (`~/gt-remote/PAUSE`, o `gascity-mbp pausar`).
3. **O Athos está fora:** a mesma regra do offload (`mbp-presence.sh`: tela bloqueada, ou 10 min sem teclado/mouse e nenhum app segurando a tela). Ele volta e a trava solta em até 30 s.
4. **O MBP está na tomada:** `caffeinate -s` só vale nela, e segurar o sono na bateria esgotaria o notebook dele.

## As peças
| Peça | Onde | O que faz |
|---|---|---|
| `scripts/mbp-keepawake.sh` | roda NO MBP, copiado para `~/gt-remote/bin/` | `check` decide (`hold=on\|off why=…`), `run` é o laço (30 s) que sobe e solta o `caffeinate`, `status` mostra tudo. Um laço por vez (o 2º fica de reserva e assume) |
| LaunchAgent `com.gascity.mbp-keepawake` | `~/Library/LaunchAgents/` do MBP | roda o `run`; `KeepAlive` só em exit ≠ 0; o script sai 75 quando ele ou a biblioteca de presença mudam no disco, e o launchd relança a cópia nova (o reseed noturno já mantém `~/gt-remote/bin` em dia) |
| `mbp-run.sh --keepawake grant\|revoke\|install\|uninstall\|status` | mini | grava/apaga a autorização no MBP; instala e descarrega o LaunchAgent. `grant` recusa (99) sem a bandeira ou com a pausa daqui |
| `mbp-offload.sh keepawake lease\|install\|uninstall\|status` | mini | `lease` reconcilia: bandeira ligada, sem pausa e sem `.gc/mbp-keepawake.off` → renova; senão revoga. Sai 0 com o MBP fora da rede (é o estado normal dele) |
| `scripts/com.gascity.mbp-keepawake-lease.plist` | mini (launchd, `StartInterval 243`) | roda o `lease`. Fica em `scripts/` de propósito: o deploy não o instala |
| `production-funnel.py` | mini | o MBP conta nas vagas quando o `gate mbp` o diz livre; «o Athos está nele / pausou / desligou» sai do jogo; sem saúde ou fora do ar é `nao_medido` e aparece em «N de M máquinas» |

## Como ligar (na ordem, quando o MBP voltar à rede)
1. **Descubra a causa de 13/12 ANTES de instalar** (a bead a deu como sono, mas não está medida: pode ter sido tampa fechada, bateria, ou o Tailscale fora com o notebook acordado). No MBP: `pmset -g log | grep -E ' (Sleep|Wake|DarkWake) ' | tail -30` (a razão de cada sono: `Idle Sleep`, `Clamshell Sleep`, `Software Sleep`…), `pmset -g` (o `sleep` na tomada) e `pmset -g batt`. Se foi `Clamshell Sleep` ou bateria, esta trava NÃO o teria evitado: diga ao Athos (decisão de produto dele) antes de prometer a noite inteira.
2. No mini: `scripts/mbp-offload.sh keepawake install`. Copia os 3 arquivos para `~/gt-remote/bin/`, escreve o plist, o valida com `plutil -lint` e o carrega (`launchctl bootstrap gui/<uid>`). rc 0 = o laço largou (o comando diz o pid); rc 98 diz o que faltou (sem sessão gráfica do Athos: o plist fica e carrega no próximo login, e NADA segura o sono até lá).
3. No mini: `cp scripts/com.gascity.mbp-keepawake-lease.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.mbp-keepawake-lease.plist`. Depois registre no `daemon-presence-watchdog.sh`: rótulo em `DPW_CRITICAL` e `com.gascity.mbp-keepawake-lease|$HQ/.gc/logs/mbp-keepawake-lease.out|729` em `DPW_HEARTBEAT` (3× o intervalo; cada rodada escreve uma linha no `.out`).
4. `scripts/mbp-offload.sh keepawake status`: o mini diz o que fará (renova/revoga) e o MBP diz `hold=` e por quê. Com o Athos fora, na tomada e a bandeira ligada: `hold=on (livre:bloqueada)`.

## Como desligar
- Sem deploy: `touch .gc/mbp-keepawake.off` (o próximo `lease`, em ≤ 4 min, revoga; apague o arquivo para voltar). `mbp-offload.sh off` e `pause` também revogam pelo mesmo caminho.
- Imediato: `mbp-offload.sh keepawake uninstall` (descarrega e apaga o LaunchAgent, revoga a autorização; o script fica em `~/gt-remote/bin`). O Athos, no MBP: `gascity-mbp pausar` solta em até 30 s.

## Como ler e provar a noite e o dia
A prova que a bead pede: **uma noite e um dia inteiros sem o MBP sumir do tailscale com o Athos fora, e vagas do MBP ocupadas ≥ 80% nesse tempo.**
- **O MBP respondeu?** `jq -r 'select(.hosts.mbp) | [.ts, (.hosts.mbp.erro // "ok")] | @tsv' .gc/host-resources.jsonl`: uma leitura a cada 5 min (`host-resources-sampler`); `erro` = sem resposta. O arquivo guarda só ontem e hoje: copie a noite antes de ela girar.
- **O MBP ficou acordado?** No MBP, `~/gt-remote/logs/keepawake.log`: uma `batida` a cada 5 min e a cada mudança de motivo, com `hold=`, `power=`, `lid=` e `ts=` (a 1ª linha de `tailscale status`). **Lacuna** entre batidas = o laço não rodou: o sistema dormiu, ou o laço caiu (confira `launchctl print gui/<uid>/com.gascity.mbp-keepawake` e `~/gt-remote/logs/keepawake.err`); **linhas contínuas com `ts=Logged out` ou `stopped`** = ficou acordado e fora do Tailscale (outra causa: esta trava não a cura).
- **As vagas?** `python3 scripts/production-funnel.py --json | jq .agora.vagas.mbp` várias vezes; `mbp-offload.sh status` mostra o modo (LIVRE/EM USO).

## O que NÃO está provado
- **Tampa fechada.** Na bateria o macOS dorme igual. Na tomada depende de o macOS honrar o `caffeinate -s` com a tampa fechada: NÃO medido (o log registra `lid=` e `power=` para a 1ª noite mostrar). E se o Athos fechar a tampa ANTES de a tela bloquear ou de 10 min ociosos, o MBP dorme como sempre dormiu: a trava só vale com ele já fora. Se isso for o hábito dele, é decisão de produto dele (política de tampa), não técnica.
- A causa de 13/12 (passo 1 de «Como ligar»).
- Nada rodou no MBP verdadeiro, no launchd nem no Tailscale: os testes usam um «MBP» de pasta com `ssh`, `rsync` e `launchctl` falsos que EXECUTAM os scripts de verdade. O que fica por medir ao vivo: o `launchctl bootstrap gui/<uid>` por ssh num macOS real e o PATH do job. (O `plutil -lint` que valida o plist gerado nos testes é o de verdade do macOS.)
- O funil agora pergunta o `gate mbp` a CADA execução (antes só havia a lista). O teto dele é 60 s; com o MBP fora do ar o ssh costuma falhar em ~5–7 s (`ConnectTimeout=5`), mas um MBP que aceita a conexão e trava depois pode levar o teto inteiro. Não foi medido ao vivo; quem chama o funil a partir do painel deve guardar o resultado por ~5 min, como o `production-funnel.md` já pede.

## Testes
Todos herméticos (nada toca o MBP, o launchd nem o Tailscale), rodam sob o `/bin/bash` 3.2 do macOS: `python3 -I scripts/test_mbp_keepawake_decisao.py` (10 casos da decisão, travados por repro-lock), `test_mbp_keepawake_decisao_bordas.py` (9: a fronteira do prazo, autorização com data no futuro, prazo com lixo, biblioteca ausente, `check` que não escreve nada), `test_mbp_keepawake_laco.py` (17: o laço sobe, solta, recria, reserva, reinicia pelo exit 75, não deixa órfão nem com `kill -9`), `test_mbp_keepawake_mini.py` (16: `grant`/`revoke`/`install`/`uninstall`/`status`, o plist gerado lido com o `plistlib`, o `lease` e a cadeia inteira do lease ao `caffeinate`) e, no funil, `test_production_funnel_presenca_notebook.py` (7, travados) e `…_extras.py` (11, com a trava anti-deriva do texto do `gate_check`).
