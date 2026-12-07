## Contents
• O que mede · Os 8 indicadores · Status e três estados · Contrato do JSON (cartão do painel) · Como rodar · O que NÃO faz

Bead ga-le91q43. Script `scripts/production-funnel.py` · testes `python3 -I scripts/test_production_funnel.py` (39 casos; 54 mutantes do script na entrega do gate-fix 2, todos mortos).

## O que mede
Decisão do Athos (06/12, vale até 20/12): **160 mergeadas/dia** (principal), 200 despachadas, 200 enviadas ao gate, 200 revisadas, 80% de aprovação na 1ª tentativa, ≥ 95% das mergeadas no ar em ≤ 2 h, fila despachável ≥ 20, vagas ocupadas ≥ 80% por máquina (mini 64, mini 16 e MBP à noite). Base 07/11–05/12: nov 57 mergeadas/dia, 02–05/12 89/dia, revisões de 3 a 5 por hora o dia todo. O script só lê; devolve por hora e por dia os indicadores, a meta e o status.

## Os 8 indicadores
| # | indicador | definição | fonte |
|---|---|---|---|
| 1 | mergeadas | veredito PASS fora do dry-run (o merge é parte da rodada: merge que falha sai FAIL). Merge manual do Mayor não entra | `.gc/quality-gate.jsonl`, `dispatcher_complete` |
| 2 | despachadas | linhas `Dispatch complete` (sling, `(node)` e `(rig-native)`: exclusivas por despacho) | `.gc/logs/pilot-dispatcher.log` (hora local) |
| 3 | enviadas ao gate | `guard_queued` (marcador aceito na fila; recusa na entrada, como a do E11, não entra) | `quality-gate.jsonl` |
| 4 | revisadas | PASS ou FAIL, sem dry-run, sem `remerge=1` e sem `reviewers=0` (o remerge e a faixa rápida rodam sem revisor; linha sem o campo `reviewers` conta) | `quality-gate.jsonl` |
| 5 | 1ª tentativa | PASS ÷ beads cujo 1º veredito (no arquivo inteiro, a conta do `gate-refusal-meter`) cai na janela; o remerge não é tentativa e fica fora | `quality-gate.jsonl` |
| 6 | no ar ≤ 2 h | dos beads mergeados há ≥ 2 h: os `closed` em ≤ 2 h do merge ÷ todos. Aberta há > 2 h ou fechada depois = atrasada; < 2 h = pendente (fora). Sem leitura (rig sem store, bead que o bd não devolveu, sem `closed_at`, merge sem id de bead válido) fica fora do %, mas é contada à parte | `bd -C <store do rig> list --all --id …`, rigs por `gc rig list --json` (prazo 120 s: o gate mediu 21–46 s). Um bead com 2 vereditos PASS conta 2 no indicador 1 e 1 aqui (a 1ª merge); a sobra vai em `fontes.entregas.repetidas` |
| 7 | fila despachável | média das amostras `Emitted dispatchable queue … (count=N)` da janela | `pilot-dispatcher.log` |
| 8 | vagas | `list-running` ÷ `cap` do host, só no INSTANTE (lido na execução, mesmo com `--agora`); o MBP (`presence_gate`) só conta das 20 às 08 h; vale o MENOR % dos hosts medidos. Host que dorme (`sleeps`, o notebook) com lista vazia = NÃO medido: o provider tira da lista, em silêncio (rc 0, sem stdout nem stderr), o notebook que não respondeu e não tem sessão nossa registrada, e «ligado sem sessão» sai igual. Com sessão na lista ele respondeu e é medido | `.gc/session-ssh.json` + `scripts/gc-session-ssh` |

O gate vem do JSONL, não do texto `Gate run complete`: é o mesmo evento, mas o JSONL traz o bead, marca o dry-run e carimba em UTC. Dia e hora são os locais da máquina.

## Status e três estados
- Taxas (1–4): esperado = meta × (tempo decorrido ÷ 24 h); verde ≥ esperado, amarelo ≥ 70%, vermelho abaixo. Percentuais (5, 6, 8): verde ≥ meta, amarelo ≥ 90% da meta. Fila (7): amarelo ≥ 70% de 20. Janela com < 10% decorrido, ou % com n < 5, fica sem status. As faixas são de exibição (`PISO`, `MIN_FRAC`, `MIN_N` no topo do script).
- Cada célula é um número (0 medido inclui) ou `null` com `nota`. Fonte que não abre, que não cobre a janela inteira (o log é girado: a cobertura começa na 1ª linha datada) ou `bd`/`gc`/provider que falha, ou notebook (`sleeps`) com lista vazia, dá `null`, nunca 0. Entregas sem leitura de NENHUMA merge = não medido, nunca "todos no prazo". Lidas só em parte (o `gc rig list` estourou o prazo, um rig sem store, um bead que o `bd` não devolveu): `fontes.entregas.estado: parcial` com `nota` do motivo se foi o `gc`, e em CADA célula do indicador 6 (hora e dia) `merges`, `sem_leitura` e a `nota` «entregas lidas X de Y merges da janela», com ou sem valor. A linha do placar diz `(entregas lidas X de Y)` e, com mais de 10% das merges da janela sem leitura (`MAX_SEM`), a célula perde o status: o valor sai das lidas e não ganha cor. `fontes.*.ilegiveis` conta as linhas que não deu para ler (inclui veredito sem `gate_run` ou sem bead legível).

## Contrato do JSON (cartão do painel)
`production-funnel.py --json` → `{versao, gerado_em, meta_ate, metas, fontes{pilot_log, gate_jsonl{estado, desde, ate, ilegiveis}, entregas{estado, merges, sem_leitura, repetidas?, nota?}}, agora{vagas{host{estado, vivas, cap, pct, nota}}, vagas_pior_pct, vagas_status, vagas_medidas, vagas_total}, dias[], horas[]}`. Cada linha de `dias`/`horas` traz `dia|hora`, `parcial`, `decorrido` e os 7 indicadores (`mergeadas, revisadas, despachadas, enviadas, fila, aprovacao_1a, no_ar_2h`), cada um `{valor|null, meta, status verde|amarelo|vermelho|null, esperado?, n?, nota?}` (o `no_ar_2h` traz também `merges` e `sem_leitura`). O cartão do dia corrente = `dias[-1]` + `agora`. Sem `--json` sai UMA linha (o placar).

## Como rodar
`production-funnel.py [--json] [--dias N=7] [--horas N=24] [--agora ISO|epoch] [--city DIR]`; `--agora` tira o retrato de um instante passado (o que o log tem depois dele não conta; as vagas seguem lidas no instante da execução, e só a janela da noite usa o `--agora`). Exit 0 = impresso, 2 = uso errado, 3 = erro interno (mensagem curta, sem traceback). Só lê: não grava nada seu (o `gc-session-ssh list-running` guarda o próprio cache de 10 s), não agenda, não escreve em bead. Custo: lê o JSONL e o log do Pilot por inteiro, 1 `bd` por rig e 1 `list-running` por host. Medido ao vivo pelo gate em 07/12: 43 s, quase tudo no `gc rig list --json` (21–31 s numa leitura, 46 s noutra). Com o Dolt lento o pior caso passa de 6 min (120 s o `gc`, 60 s por consulta de rig, 40 s por host): quem chama a partir do painel deve guardar o resultado por ~5 min e rodar fora do pedido.

## O que NÃO faz
- **O cartão do painel** mora no repo do WA: bead própria, que lê este JSON.
- **Vagas por hora/dia**: só o instante. Série histórica pede um amostrador que grave a cada N min (próxima fatia).
- **Vagas do mini 64** (a máquina local): sai `local: nao_medido`, porque o teto é dinâmico por pool (`pool-ceiling`), sem um número único. A linha do placar diz quantas máquinas foram medidas.
- **O denominador das vagas** é o `cap` do `session-ssh.json`. O teto efetivo do MBP (o menor entre `cap` e o `slot_cap` da checagem de RAM) e o freio `admission` do mini 16 só barram sessão NOVA: um host parado no teto efetivo aparece com ocupação abaixo da real. Com máquina sem medir (o mini 64, o notebook sem sessão, um host que falhou), vale o menor dos MEDIDOS, que é um teto do menor de todos: vermelho e amarelo já valem, o verde é só dos medidos, e a linha do placar diz `(N de M máquinas)`.
- Os marcadores via `bd` (`type:quality-gate-marker`) foram trocados pelo `guard_queued`, que dá a mesma contagem sem custo no Dolt.
