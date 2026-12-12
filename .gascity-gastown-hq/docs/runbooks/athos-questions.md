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

Quem grava sem o script (worker de outro rig no nó) segue esta tabela; o `list` revalida e mostra o que não fecha como DEFEITO, com o motivo.

## Os três comandos
`python3 -I $GC_CITY_PATH/scripts/athos-questions.py <cmd>` (no nó Hetzner: `.gascity-gastown-hq/scripts/` do worktree do rig gascity).
- `ask <bead> --contexto … --pergunta …? --opcao "rótulo | ganha …; perde …"` (2 a 4 vezes; `--store <pasta do rig>` para bead de outro rig): valida, grava metadata, comentário «Pergunta:», rótulos `aguarda:athos` + `next-action:mayor` (onde o nó deixa) e nudge a `gastown.mayor` NA HORA (o relay repete a partir dos rótulos, mas não está provado de pé: o nudge não depende dele). Repetir a mesma pergunta não duplica nem nudga de novo (só nudga se os rótulos não puderem sair); uma diferente a substitui e limpa a resposta velha. Sai 1 se NINGUÉM foi avisado (rótulos fora e nudge falhou).
- `list [--top 4] [--json]`: as prontas, as mais destravadoras primeiro (prioridade, depois quantas beads dependem dela, depois idade); `--json` traz o payload do AskUserQuestion (1ª opção «(Recomendada)»). A seção «SEM PERGUNTA PRONTA» lista os defeitos: `aguarda:athos`, `next-action:athos*`/`mayor`, `story:needs-approval`, `blocked-reason:decision`, `exec:manual` sem dono, pergunta torta, respondida com rótulo sobrando. Loja ou lista de rigs que não leu = «NÃO CONFERI» e saída 1, nunca «sem perguntas».
- `answer <bead> --opcao N|rótulo` ou `--texto "…"` (o «Other»): SÓ Mayor, crew ou terminal; sessão de pool é recusada (regra Nº 4: worker não fala pelo Athos). Grava a resposta VERBATIM com a data (a prova citável), tira `aguarda:athos`, `next-action:mayor`/`athos*` e `blocked-reason:decision` UM por chamada, RELÊ a bead para conferir e acorda o worker (`gc.session_name`; sessão morta: reabra o despacho). `story:needs-approval` e `exec:manual` ficam (outra máquina de estados): o `list` segue mostrando a bead.

## Quem alimenta, quem lê, quem acorda
- Alimentam: workers de pool (o hook de AskUserQuestion e a REGRA Nº 1 do fragmento mandam o `ask`) e o destravador (ga-hh035n2: «juntar pergunta de produto» = `ask`).
- Lê: o Mayor a cada check-in e quando o relay (`ask-athos-relay.py`, a cada 3 min) ou o `ask` o acordam.
- Fora desta entrega: o painel WA e o texto do Pilot («next-action:athos-decide + athos.acao»); a bead assim parada aparece como defeito no `list`.

## Alerta «Decisão pendente»: um por bead
`next-action-coordinator-alert.sh` (ordem de 15 min) manda UM alerta (notify, mail e comentário) por bead enquanto o rótulo `next-action:mayor|deacon` ficar. O ledger esquece a bead quando o rótulo sai, só de loja lida com sucesso (leitura que falhou não apaga nada): pergunta nova depois de uma resposta alerta de novo. Antes: re-alerta a cada 4 h (o código; a bead dizia 6 h). `NEXT_ACTION_ALERT_COOLDOWN_S=0` (padrão) nunca re-alerta; `N>0` re-alerta a cada N segundos (opt-in).

## Provado e NÃO provado
Provado (hermético): `scripts/test_athos_questions.py` (26 casos, 97 mutantes mortos) e o selftest do alerta (27 casos, 9 mutantes); `bash -n` e o selftest do alerta no bash 3.2.57; vizinhos (30 selftests que citam o fragmento, o alerta e o relay): 23 verdes e os 7 não-verdes iguais na base. NÃO provado ao vivo: o `ask` por um dog remoto real (6 chaves num `bd update --set-metadata` pelo atalho), o `answer` no mini com o `bd label remove` real, o nudge a `gastown.mayor` pelo nó e o Mayor adotar o check-in.
