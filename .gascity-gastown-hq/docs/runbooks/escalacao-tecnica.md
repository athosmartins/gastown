# Escalação técnica sem dono → triagem de dog (ga-eoic236) · runbook

## Contents

• O problema · Peças · O que acontece · Interruptores · Provar · Limites e o que NÃO foi provado

## O problema
Bead presa no disjuntor do gate (`gate:needs-human:technical`, 3 reprovações) ou parada em `next-action:mayor` só gerava um comentário/mail ao Mayor, repetido a cada 6 h (até 11x por bead). Medido em 13/12: 39 beads com `next-action:mayor`, 768 mails «Decisão pendente» sem leitor. O probe do pool exclui bead com `gate:needs-human*` e `next-action:*`, então a bead travada não pode ser ela mesma o trabalho de um dog: faltava uma bead de TRABALHO.

## Peças
| Peça | Onde | Papel |
|---|---|---|
| helper | `packs/town-deltas/assets/escalacao-tecnica.sh` | `ensure <rig> <bead> <origem> <motivo>`: abre UMA bead de triagem (label `triagem-tecnica`, metadata `gc.routed_to=gastown.dog`, `triagem.alvo`, `triagem.rig`, `triagem.origem`), com o protocolo INLINE na descrição (dog roda com skills em «off») |
| R5 | `gate-auto-unblock.sh` (`r5_triagem`) | a trava técnica sem regra que decida abre a triagem em vez do comentário ao Mayor; a varredura roda a cada 20 min (launchd) |
| alerta | `scripts/next-action-coordinator-alert.sh` (`triagem_tecnica`, `triagem_em_dia`) | `next-action:mayor` técnico novo abre a triagem em vez do mail (roda a cada 15 min; reconsulta o helper a cada 6 h) |
| testes | `gate-auto-unblock-triagem.selftest.sh` (o bug, travado), `gate-auto-unblock-triagem-raro.selftest.sh` (os 2 raros do gate, ga-2solq3t, travado), `escalacao-tecnica.selftest.sh` (helper, fallbacks e o que depende do mecanismo) | herméticos |

## O que acontece
1. O helper lê as triagens (`bd list --all --label triagem-tecnica`). Saídas: `novo <id>` · `aberta <id>` (já há uma VIVA para o alvo — qualquer situação do bd menos `closed`, então `blocked`, `deferred`, `pinned` e `hooked` também a seguram, e situação vazia ou que o helper não conhece vale como viva: o inerte é não duplicar; nada a fazer; em regra UMA por alvo, ver Limites) · `teto` (já há `ET_OPEN_MAX`=8 vivas) · `esgotada` (o alvo já teve `ET_PER_ALVO_MAX`=3 triagens: não resolveu) · `velha <id>` (a triagem viva tem mais de `ET_STALE_S`=24 h e ninguém a fechou: foco do gate ligado, dog caído, ou parada em `blocked`/`deferred` sem dono) · rc 2 «não sei» (bd falhou, veio ilegível, ou a triagem viva tem `created_at` que não se lê: nunca vira «não há» nem «fresca»; sem `created_at` nenhum a dedup vale).
2. **Qualquer saída que não seja `novo`/`aberta` (teto, esgotada, velha, não sei) devolve ao caminho antigo** (comentário ao Mayor no R5, mail no alerta): a falha cai no estado de antes, nunca em silêncio.
3. R5: nas primeiras `GATE_AUTO_UNBLOCK_TRIAGE_MAX` (3) tentativas abre a triagem e comenta UMA vez por triagem na bead travada apontando-a; com a triagem aberta fica quieto e renova o cooldown de 6 h sem gastar tentativa. **O aviso vem antes do silêncio (ga-2solq3t):** o ramo «aberta» só fica quieto depois de a bead travada citar ESTA triagem. Quem lembra qual triagem já foi citada é o arquivo `<bead>.triagem` ao lado do carimbo do cooldown (`.gc/runtime/gate-auto-unblock-r5-alerted/`), gravado só depois que o `bd comment` confirmou; o carimbo do cooldown sozinho não serve, porque o comentário do caminho antigo ao Mayor também o grava. Se o aviso falha (no «novo» ou no «aberta») o R5 cai no comentário ao Mayor, nada é gravado e o passe seguinte tenta de novo; se o registro some ou não abre, o custo é UM aviso repetido na janela seguinte. Da 4ª em diante volta a escalar ao Mayor (a triagem não resolveu).
4. Alerta: só o alvo `mayor`, bead `open`, sem `aguarda:athos`, `athos.acao`, `impacto:dano-ao-vivo`, `needs:engine-window`, `needs-human`, `next-action:athos*`, `pilot:park-reason:*` nem `gate:needs-human:product|refused|on-device` (esses são do Mayor/Athos: o mail segue). `next-action:deacon` não muda. **Abrir a triagem não marca o episódio como alertado (só o mail marca):** grava o carimbo `<chave>#triagem` e o alerta fica quieto até `NEXT_ACTION_ALERT_TRIAGEM_RECHECK_S` (6 h); na reconsulta `aberta` renova o carimbo e velha / teto / esgotada / «não sei» mandam o mail de sempre, uma vez por episódio (o log diz «não segura a bead (<motivo>)»). No alerta o helper roda com `ET_PER_ALVO_MAX=1`: UMA triagem por episódio; fechada com o rótulo ainda lá, ela não resolveu e o mail sai na reconsulta seguinte. O caminho da triagem não dispara o `notify` imediato que o mail dispara: só o comentário na bead.
5. O dog lê todas as tentativas e escolhe UMA saída, registrada na bead: **fechar** (com prova), **redespachar** (UM comentário consolidado, trava e `gate:fix-attempt:N` tirados uma label por chamada) ou **fatiar** (`bd create --parent`). Pergunta de produto vai ao Athos por `athos-questions.py ask` (múltipla escolha); o que só o Mayor destrava fica com `next-action:mayor` + «Pergunta:» + `gc nudge mayor`. Fecha a triagem com `--reason`.

## Interruptores
`GATE_AUTO_UNBLOCK_TRIAGE_MAX=0` (R5 volta ao comentário ao Mayor) · `NEXT_ACTION_ALERT_TRIAGEM=0` (alerta volta ao mail, na hora) · `NEXT_ACTION_ALERT_TRIAGEM_RECHECK_S` (21600) · `ET_OPEN_MAX` (8) · `ET_PER_ALVO_MAX` (3) · `ET_STALE_S` (86400). Um valor vazio ou torto vale o padrão (teto) ou 0 (liga/desliga): nunca «sem teto».

## Provar
- Triagens vivas (qualquer situação menos `closed`, a mesma regra do helper): `bd list --label triagem-tecnica --json --limit 0 | jq '[.[]|select(.status!="closed")]|length'`.
- Idade das travas técnicas: `bd list --json --limit 0 | jq '[.[]|select(.status!="closed")|select((.labels//[])|index("gate:needs-human:technical"))]|length'` nas três lojas (HQ, WA, PS); a meta é nenhuma com mais de 6 h em 24 h.
- Mails «Decisão pendente» ao Mayor: `gc mail inbox mayor` (ou o painel) antes/depois; a meta é cair mais de 80%.

## Limites e o que NÃO foi provado
- **Modo foco do gate** (`.gc/gate-focus.state` ligado): o pool só pega bead de conserto (`gate:needs-fix`, `gate:fix-attempt:*`, `origem:auto-healer-notify`, `impacto:dano-ao-vivo`); a triagem espera como qualquer outro trabalho de dog. Com o foco desligado (hoje) entra no probe normal.
- **UMA aberta por alvo é regra, não garantia**: listar e criar não têm trava, e R5 (20 min) e alerta (15 min) são processos separados; uma bead com as duas marcas pode ganhar duas triagens se as varreduras coincidirem: trabalho repetido de dog, não dano.
- **Pai fatiado** (passo 2c): se o pai ainda leva `next-action:mayor`, o alerta o devolve ao Mayor na reconsulta seguinte (uma triagem por episódio, depois o mail). É o lado seguro; tirar o rótulo do pai ao fatiar não foi medido.
- **Fila antiga**: as 40 beads `next-action:mayor` que já constavam no ledger do alerta (`next-action-coordinator-alert-seen.json`) NÃO entram: o alerta é único por episódio. Só as novas e as travas R5 passam pela triagem.
- Provado: o helper e os dois ganchos, ponta a ponta, contra `bd`/`gc` falsos. NÃO provado: um dog real seguindo o protocolo da descrição e fechando a triagem; o `bd list --all --label` e o filtro por metadata contra o Dolt real (o shape é o do `bd list --json`, lido, não medido ao vivo); a queda dos mails (precisa de 24 h de operação).
