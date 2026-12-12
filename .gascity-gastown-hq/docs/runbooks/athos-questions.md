## Contents
- O que é
- O registro: metadata `athos.*`
- Os três comandos
- Quem alimenta, quem lê, quem acorda
- Alerta «Decisão pendente»: um por bead
- Provado e NÃO provado

## O que é
ga-ow5rrme (fatia de ga-etjnc38). Decisão do Athos em 12/12: ele NÃO entra no Kanban para destravar; o Mayor leva as perguntas de produto à conversa dele (AskUserQuestion, até 4 por vez, recomendação 1ª, assim que houver uma) e aplica a resposta na bead na hora. Antes: dezenas de correios «Decisão pendente» por dia (~400 correios/dia ao Mayor, no total, segundo a bead) e perguntas soltas em comentário. Agora: UMA fila, `scripts/athos-questions.py`, lida das próprias beads (nenhum arquivo à parte para desalinhar). Pergunta TÉCNICA não entra: bead que espera o Athos sem pergunta pronta é defeito do destravador (ga-hh035n2), que decide ou escreve a pergunta.

## O registro: metadata `athos.*`
O dog remoto só grava `athos.*`/`story.*` e não tem `bd label`; por isso o registro mora na metadata da bead:
| chave | conteúdo |
|---|---|
| `athos.contexto` | 1 linha, 10 a 240 caracteres: o problema e por que a decisão importa, em termos de produto/negócio |
| `athos.pergunta` | 1 linha que termina em `?` |
| `athos.opcoes` | JSON `[{"opcao": rótulo ≤ 40, "efeito": "Ganha …; perde …"}]`, 2 a 4; a 1ª é a recomendação |
| `athos.pergunta_em`, `athos.resposta`, `athos.resposta_em` | carimbo UTC; a resposta VERBATIM (vazia = aberta); o carimbo dela |

Quem grava sem o script (worker de outro rig no nó) segue esta tabela, e se a bead já tinha resposta zera `athos.resposta` e `athos.resposta_em` (senão a pergunta nova conta como respondida); o `list` revalida e mostra o que não fecha como DEFEITO, com o motivo.

## Os três comandos
`python3 -I $GC_CITY_PATH/scripts/athos-questions.py <cmd>` (no nó Hetzner: `.gascity-gastown-hq/scripts/` do worktree do rig gascity).
- `ask <bead> --contexto … --pergunta …? --opcao "rótulo | ganha …; perde …"` (2 a 4 vezes; `--store <pasta do rig>` para bead de outro rig): valida, grava metadata, comentário «Pergunta:», rótulos `aguarda:athos` + `next-action:mayor` (onde o nó deixa) e nudge a `gastown.mayor` NA HORA (o relay repete a partir dos rótulos, mas não está provado de pé: o nudge não depende dele). Repetir a mesma pergunta não duplica nem nudga de novo (só nudga se os rótulos não puderem sair); uma diferente a substitui e limpa a resposta velha. Sai 1 se NINGUÉM foi avisado (rótulos fora e nudge falhou).
- `list [--top 4] [--json]`: as prontas, as mais destravadoras primeiro (prioridade, depois quantas beads dependem dela, depois idade); `--json` traz o payload do AskUserQuestion (1ª opção «(Recomendada)»). A seção «SEM PERGUNTA PRONTA» lista os defeitos: `aguarda:athos`, `next-action:athos*`/`mayor`, `story:needs-approval`, `blocked-reason:decision`, `exec:manual` sem dono, pergunta torta, respondida com rótulo sobrando. Loja ou lista de rigs que não leu = «NÃO CONFERI» e saída 1, nunca «sem perguntas».
- `answer <bead> --opcao rótulo|N [--visto <carimbo do list>]` ou `--texto "…"` (o «Other»): SÓ o Mayor, ou um terminal sem identidade GC_*; qualquer outra sessão é recusada (regra Nº 4: ninguém mais fala pelo Athos; é lista de permissão, então um papel novo também é recusado). Use o RÓTULO que o AskUserQuestion devolve (o número vale para quem acabou de ler o `list`) e `--visto` com o carimbo do `list`: se a pergunta mudou depois que você a levou ao Athos, recusa em vez de gravar a escolha dele numa pergunta que ele não viu. Ordem: metadata `athos.resposta`/`_em`, comentário-prova (VERBATIM, com a data), `aguarda:athos`, `next-action:mayor`/`athos*` e `blocked-reason:decision` UM por chamada, RELEITURA para conferir, nudge ao worker (`gc.session_name`; sessão morta: reabra o despacho). Comentário-prova que falha = saída 1 com o texto a gravar à mão. `story:needs-approval` e `exec:manual` ficam (outra máquina de estados): o `list` segue mostrando a bead como «respondida, aplique a resposta».

## Quem alimenta, quem lê, quem acorda
- Alimentam: workers de pool (o hook de AskUserQuestion e a REGRA Nº 1 do fragmento mandam o `ask`) e o destravador (ga-hh035n2: «juntar pergunta de produto» = `ask`).
- Lê: o Mayor a cada check-in e quando o relay (`ask-athos-relay.py`, a cada 3 min) ou o `ask` o acordam.
- Fora desta entrega: o painel WA e o texto do Pilot («next-action:athos-decide + athos.acao»); a bead assim parada aparece como defeito no `list`.

## Alerta «Decisão pendente»: um por bead
`next-action-coordinator-alert.sh` (ordem de 15 min) manda UM alerta (notify, mail e comentário) por bead enquanto o rótulo `next-action:mayor|deacon` ficar. O ledger esquece a bead quando o rótulo sai OU ela deixa a lista open/in_progress que o script lê (um episódio é o rótulo contínuo numa bead ativa; voltar de `blocked` com o rótulo alerta uma vez de novo), só de loja lida com sucesso (leitura que falhou não apaga nada): pergunta nova depois de uma resposta alerta de novo. Antes: re-alerta a cada 4 h (o código; a bead dizia 6 h). `NEXT_ACTION_ALERT_COOLDOWN_S=0` (padrão) nunca re-alerta; `N>0` re-alerta a cada N segundos (opt-in).

## Provado e NÃO provado
Provado (hermético): `scripts/test_athos_questions.py` (28 casos, 103 mutantes mortos) e o selftest do alerta (27 casos, 9 mutantes); `bash -n` e o selftest do alerta no bash 3.2.57; vizinhos (30 selftests que citam o fragmento, o alerta e o relay): 23 verdes e os 7 não-verdes iguais na base. Provado ao vivo (12/12, bead ga-ow5rrme, chaves `athos.probe_*` já zeradas): um `bd update --set-metadata` pelo atalho com 7 chaves, valor vazio, JSON e acentos; tudo volta como STRING em `bd show --json`. NÃO provado ao vivo: o `ask` inteiro por um dog remoto (comentário, `bd label` recusado, nudge), o `answer` no mini com o `bd label remove` real, o nudge a `gastown.mayor` pelo nó e o Mayor adotar o check-in.
