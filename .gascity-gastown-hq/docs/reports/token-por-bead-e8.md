# E8 — tokens por bead aprovada: o medidor, o baseline de 7 dias e o que o dado diz sobre modelo e effort

## Contents

• 1. O que foi entregue · 2. Baseline de 7 dias (24/09–01/10) · 3. Onde o dinheiro está
• 4. O A/B de effort: o que o volume permite, o que está pronto, o que decidir
• 5. E2 (crews de `medium` para `high`): encerrado sem conclusão · 6. Limites e o que NÃO foi medido
• 7. Reproduzir e verificar

Bead ga-5c3msy (P0, filha de ga-ufskhy). Janela: 24/09–01/10/2026 (dias UTC inteiros), transcritos locais + arquivo permanente do S3 (`s3://urblink-claude-history-backup`), log do gate. Somente leitura sobre transcritos e gate; o que a bead entrega e o que ficou para o Mayor decidir estão nas seções 1 e 4; o encerramento do E2, na 5.

**Em 8 linhas**

1. **O medidor existe e foi conferido onde dá para conferir**: `bead-token-meter.py` dá tokens e US$ por papel × modelo × effort, por bead e por bead aprovada, a partir dos transcritos. Conferido contra uma recontagem independente (8/8 sessões idênticas) e contra o ramo do gate (81/81 atribuições batem). **Limite conhecido**: linhas do ledger de schema antigo (v2) podem ter *claim fantasma* (um comando que só citou `bd update <id> --claim` virava claim e levava as respostas da sessão inteira); o `report` conta e avisa quantas há na janela, e `harvest` (transcrito ainda existe) ou `backfill-s3` (S3) as refazem no schema atual (v4) — **exceto** quando a cópia nova é mais pobre (menos mensagens ou menos tokens, ex.: o S3 só tem o arquivo de topo e a linha tem os de subagente): aí a linha antiga FICA como estava, é contada e avisada, e a refeita que entra no lugar de uma de schema antigo é guardada antes em `sessions.jsonl.replaced-<ts>`. Os transcritos são apagados pelo reaper 24h depois da morte da sessão; um **ledger durável** + uma order a cada 30 min impedem que o histórico evapore (o histórico de 7 dias foi recuperado do S3).
2. **Linha de base (7 dias): ≈ US$ 12,6 mil a preço de lista, 404 beads aprovadas → US$ 31 por bead aprovada, sistema inteiro** (US$ 1,5–2,0 mil/dia). **51% desse total depende de um preço ASSUMIDO**: o Sonnet 5 (anterior ao 5.5) não tem preço na tabela da bead; assumi o do 5.5. Os tokens são exatos; o US$ não.
3. **Onde o custo está**: nos builders 53–72% do US$ é *leitura de cache* (o wa-worker roda a ~330 mil tokens de contexto por turno, ~90 turnos por sessão), 16–30% é escrita de cache e só **12–17% é saída** — a única parte em que o effort age. **Effort é alavanca de 2ª ordem** (teto ≈ 2–4% do gasto do wa-worker); o **tamanho do contexto × nº de turnos** é a de 1ª.
4. **O critério "1ª aprovação não cai mais que 3 pp" não é verificável**: pede ~4.200 beads por braço (≈ 333 dias no volume do wa-worker). Custo/bead −30% se vê em 14 dias; −10% pede 126. Um A/B por bead só enxerga efeitos grandes — a métrica primária tem que ser por mensagem.
5. **A aprovação caiu quando o modelo mudou, e o custo por aprovada triplicou** (wa-worker: 62% → 38% na 1ª tentativa; US$ 33 → US$ 104 por bead aprovada na 1ª), no mesmo dia em que o revisor também foi de Sonnet 5 → 5.5. Observacional; não separa construtor de revisor.
6. **O mecanismo do A/B de effort está pronto e INERTE** (`claude-lowprio.sh`, só age se existir `.gc/effort-ab.conf`; kill-switch sem reload). **Não ativei**: a decisão de ligar é do Mayor, com os números da seção 4 na mão.
7. **Maior alavanca medida, fora do escopo desta bead**: um teto de contexto de ~250 mil nos wa-workers mexe em até **22% do gasto deles** (US$ 825 em 7 dias), contra 2–4% do effort. Mas a janela de compactação tem uma decisão do Athos (31/08) que só ele reabre — seção 4.
8. **E2 (crews de `medium` para `high`) encerrado sem conclusão**: das mensagens de crew em sessões iniciadas depois da mudança, só 32% rodaram em `high` (o peter-wa, 47% do volume, 3%); mila e digo não tiveram sessão; só 20 branches de crew nomeado receberam veredito, e ver +10 pp pede ≈ 378 por braço. Nenhuma config de crew foi alterada — seção 5.

---

## 1. O que foi entregue

| Peça | Onde | O que faz |
|---|---|---|
| Medidor | `packs/town-deltas/assets/bead-token-meter.py` | `harvest` (transcritos → ledger), `report` (tokens/US$ por papel, bead, coorte, aprovada, composição, teto de contexto, poder), `backfill-s3`, `prices` |
| Ledger | `.gc/token-ledger/sessions.jsonl` (5.655 sessões) | uma linha por sessão; sobrevive à remoção do transcrito pelo reaper; idempotente, incremental, com `flock` |
| Colheita periódica | `orders/token-ledger-harvest.toml` + `assets/scripts/token-ledger-harvest.sh` | a cada 30 min (medido: 1 s incremental, ~10 s a varredura completa de 1,8 mil transcritos); log em `.gc/logs/token-ledger-harvest.log` |
| Braço de effort | `assets/scripts/claude-lowprio.sh` (bloco "EFFORT A/B") | decide o braço por SHA-256 do **UUID da sessão do claude** (`--session-id`, ou o `--resume` da mesma sessão) e reescreve só o valor depois de `--effort`; **inerte sem conf**; fail-open (sem UUID utilizável, não sorteia e avisa) |
| Testes | `bead-token-meter.selftest.py`, `claude-effort-ab.selftest.sh`, `token-ledger-harvest.selftest.sh` | cada caso existe por um erro real ou plausível; cada mutante do script é reprovado por pelo menos um caso. Quantos casos e mutantes: a linha `<N> ok, 0 falhas` de cada um (o número não é repetido aqui para não envelhecer) |

**Como o medidor conta (as armadilhas medidas)**

* O Claude Code grava **um registro por bloco** (thinking/text/tool_use) e todos repetem o `usage` da mesma resposta: 512 registros para 187 respostas num worker. Somar linhas inflaria o gasto ~2,7×. Conta-se por `message.id`, entre o transcrito e os de subagente.
* O **effort de cada turno está gravado** no transcrito (`effort`), assim como o modelo: o baseline não infere nada da config.
* Preço: escrita de cache 5 min = 1,25× a entrada, 1 h = 2×, leitura = 0,1×. Modelo sem preço = "n/p" (nunca US$ 0).
* **Bead de um worker = `bd update <id> --claim` cujo resultado confirma ESSE id ("Updated issue: <id>")**. Quatro estados, nunca colapsados: *ok* (confirmado: é o bead), *failed* (erro: não conta), *unconfirmed* (resultado VISÍVEL que não confirma nada — heredoc, `echo` ou mensagem de commit que só cita o claim, saída cortada: NÃO é claim e não abre bucket; fica contado) e *noresult* (nenhum resultado no transcrito: conta, sinalizado como menos firme). Dois claims num comando (`A && B`) têm um tool_use id e um resultado: cada um recebe o seu estado pelo id que o resultado nomeia, e as respostas depois deles vão para um bucket de grupo, rateado igual. Id citado na 1ª mensagem NÃO conta: o preâmbulo do papel cita ~93 beads de doutrina. Worker com bead já atribuído (sem claim) cai na referência mais citada em `bd show|comment|heartbeat|close|label|update|reopen` — um comando de claim nunca é referência (3 de 294 beads). Crew e Mayor (sessões conversacionais) não ganham bead.
* Revisor: o cabeçalho `QUALITY GATE REVIEW — … for branch: X` chega **dentro de um tool_result**, e pode vir antes um *exemplo* de doutrina; o medidor guarda todos os ramos citados e fica com o que o log do gate conhece. O `gc bd show` quebra o cabeçalho em ~80 colunas logo depois de um hífen do ramo (`crew/wa-worker/wa-` ⏎ `x5g89`); o medidor junta a linha de continuação (também na leitura por `cat -n`) — sem isso o ramo truncado não está na ponte do gate.
* Sessão de pool sem claim e sem referência = **spawn ocioso**, linha própria (12/12 amostradas de fato só sondaram a fila e saíram). Sessão de pool cujo único claim não confirmou ou não tem timestamp **não** é ociosa nem de bead: não dá para saber se pegou bead, e vai para uma contagem própria (seção 2), nunca para o custo de ocioso.

## 2. Baseline de 7 dias (24/09–01/10)

Reproduzir: `python3 packs/town-deltas/assets/bead-token-meter.py report --from 2026-09-24 --assume-price claude-sonnet-5=claude-sonnet-5-5`.

**Regimes (UTC, % das mensagens)** — o que mudou, e quando:

| | até 24/09 | 25/09 | 26–27/09 | 28/09 | desde 29/09 |
|---|---|---|---|---|---|
| builders e revisor | Sonnet 5, **effort max** (100%) | xhigh em 74–86% das msgs (ga-ttwzqd) | Sonnet 5 **xhigh** (100%) | Sonnet 5.5 entra (wa 8%, dog 17%, revisor 26%) | **Sonnet 5.5 xhigh** (100%) |

Builder e revisor trocaram de modelo **no mesmo dia** (ambos usam o alias `sonnet`).

**Por coorte do construtor** (modelo e effort da 1ª sessão do bead; custo de retrabalho incluído). "aprov." = aprovada em alguma rodada.

| coorte | beads | 1ª-PASS (IC95%) | build US$/bead | revisão US$/bead | Mtok/bead | US$ por 1ª-aprovada | US$ por aprovada |
|---|---|---|---|---|---|---|---|
| wa-worker Sonnet 5 xhigh | 95 | 62% (52–71) | 16,75 | 3,47 | 72 | 32,6 | 20,4 |
| wa-worker Sonnet 5 **max** | 57 | 68% (56–79) | 15,81 | 2,91 | 65 | 27,4 | 18,7 |
| wa-worker **Sonnet 5.5 xhigh** | 29 | **38%** (23–56) | **33,68** | 5,88 | **137** | **104,3** | 44,1 |
| dog Sonnet 5 xhigh | 77 | 55% (43–65) | 11,55 | 3,59 | 44 | 27,8 | 15,1 |
| dog **Sonnet 5.5 xhigh** | 24 | **38%** (21–57) | 11,40 | 4,72 | 46 | 43,0 | 18,4 |
| dog Sonnet 5 max | 7 | 71% (36–92) | 14,81 | 2,63 | 57 | 24,4 | 17,4 |

⚠ **A coluna "revisão" (`US$/bead`) — e as que a somam (US$ por 1ª-aprovada e por aprovada) — é PISO nesta tabela.** Ela foi medida antes do schema v4 do ledger, quando o ramo do revisor vinha truncado sempre que o `gc bd show` quebrava o cabeçalho em ~80 colunas (`crew/wa-worker/wa-`), e o custo daquela revisão não chegava ao bead. Em 01/10 (re-medido no fim do dia: `harvest` de todos os transcritos locais em ledger de rascunho, com o medidor de antes e o de agora, mesmos 533 transcritos de revisor), a correção atribui a um bead 46 sessões (279 Mtok, 11,5% dos 2.438 Mtok de revisor) que antes ficavam com um ramo que o gate não conhece. A tabela não foi refeita: o ledger vivo ainda tem linhas v3 de transcritos que o reaper já apagou, e só `harvest` + `backfill-s3` as refazem — rode os dois e depois o `report` para a tabela corrente (uma linha de schema antigo cuja única cópia nova é mais pobre, a de sessão com subagente, fica v<4 de propósito e o `report` a conta). O tamanho do viés por coorte não foi medido. Não são afetados: `build US$/bead`, Mtok/bead e a taxa de 1ª-PASS (vêm do construtor e do log do gate).

294 de 415 beads da janela têm construtor de pool medido (71%); dos 121 restantes, 89 foram construídos por crew (sessão conversacional, sem atribuição por bead), 28 têm branch `fix/feat` sem dono identificável e 4 são lacuna real. **US$ por bead aprovada, sistema inteiro: 12.591 ÷ 404 = US$ 31** (inclui crews, Mayor, produto, revisores, refino e spawns ociosos).

**Leitura**: as linhas Sonnet 5 → 5.5 são o único contraste com amostra, e ele é *observacional*: modelo do construtor, modelo do revisor, o prompt do revisor (E0) e o mix de beads mudaram juntos. Ele sustenta "o custo e a reprovação subiram junto com o 5.5", **não** "o 5.5 construtor é pior". O custo por mensagem também subiu com o 5.5 no mesmo effort (saída/msg do wa-worker 938 → 1.297; turnos por sessão 98 → 116) — coerente com a nota da bead de que os níveis de effort do 5.5 foram *recalibrados* em relação ao Sonnet 5.

## 3. Onde o dinheiro está

**Composição do custo** (% do US$; saída inclui thinking):

| papel | US$ (7 d) | entrada nova | **saída** | escrita de cache | **leitura de cache** | msgs/sessão | contexto/msg | thinking (% da saída) |
|---|---|---|---|---|---|---|---|---|
| wa-worker | 3.659 | 0% | **12,0%** | 15,8% | **72,2%** | 87 | 331 mil | 52% |
| dog | 2.581 | 0% | **17,0%** | 29,9% | 53,1% | 22 | 213 mil | 44% |
| gate-reviewer | 1.717 | 0% | 20,9% | 31,6% | 47,5% | 32 | 152 mil | 69% |
| crew | 2.982 | 0% | 5,9% | 21,5% | 72,6% | 268 | 444 mil | 30% |

* **Effort age só na saída** (e, indiretamente, no nº de turnos). Saída = 12% do gasto do wa-worker; thinking é pouco mais da metade disso. Um corte de 30% do thinking vale ≈ **2% do gasto do wa-worker**, de 30% de *toda* a saída ≈ 3,6%. Experimento natural (mesmo modelo, Sonnet 5, `max` → `xhigh`): o thinking por mensagem caiu 33% no wa-worker e 41% no revisor, e só 5% no dog — o efeito existe, o teto é pequeno.
* **O gasto é contexto × turnos**: o wa-worker roda a **331 mil tokens de contexto por turno** (média da semana; nas últimas 40 h, 40 sessões, todas Sonnet 5.5: mediana 332 mil, p90 601 mil, máx 866 mil) e ~87 turnos por sessão; o contexto do 1º turno de um wa-worker recém-nascido é 110 mil (dog 74 mil, ps-worker 84 mil, revisor 53 mil — `pool-preamble-measure.py first-turn`).
* **Teto de contexto** (limite SUPERIOR da economia de compactar antes — ignora o custo da compactação e o risco de qualidade): US$ de leitura de cache *acima* do teto, como % do gasto total do papel:

| papel | acima de 150k | acima de 250k | acima de 350k |
|---|---|---|---|
| wa-worker | 39,3% (US$ 1.446) | **22,4% (US$ 825)** | 11,7% (US$ 431) |
| dog | 19,7% | 8,7% | 3,6% |
| gate-reviewer | 7,8% | 0,6% | 0,0% |
| ps-worker | 0,6% | 0% | 0% |

* **Spawn ocioso**: 1.056 de 1.556 sessões de dog (68%) não acharam trabalho — US$ 517 — **mas quase tudo foi em 24–27/09 (369/398 em 24/09) e caiu a ~0 a partir de 28/09** (5/73, 7/68, 2/81, 0/13): já está resolvido, não há o que fazer. O **ps-worker segue ocioso** (97% na semana: 266 de 275 sessões, US$ 113 ≈ US$ 16/dia, 0,9% do gasto; 74/79 em 29/09, 42/46 em 30/09). wa-worker: 18% ocioso na semana (88 de 478); 0 em 30/09 e 01/10.

## 4. O A/B de effort: o que o volume permite, o que está pronto, o que decidir

**Poder de um A/B por bead** (alfa 5%, poder 80%, braços 50/50, todos os beads do papel entrando):

| papel | beads/dia | CV do US$/bead | custo −10% | custo −20% | custo −30% | 1ª aprovação ±10 pp | ±5 pp | ±3 pp |
|---|---|---|---|---|---|---|---|---|
| wa-worker | 25 | 1,01 | 1.597/braço (126 d) | 399 (31 d) | **177 (14 d)** | 387 (30 d) | 1.531 (120 d) | **4.227 (333 d)** |
| dog | 16 | 1,16 | 2.127 (262 d) | 532 (65 d) | 236 (29 d) | 390 (48 d) | 1.568 (193 d) | 4.359 (536 d) |

Duas consequências: (i) **"não cair mais que 3 pp" não pode ser o critério** — nenhum experimento por bead fecha isso; (ii) **a métrica primária do A/B tem que ser por MENSAGEM/turno** (saída e thinking por mensagem, milhares de amostras por semana), e a aprovação vira *trava de segurança*: parar e escalar se, com ≥ 40 beads por braço, o braço `high` estiver ≥ 10 pp abaixo do controle — é um alarme, não um teste (só detecta queda grande).

**O que está pronto (inerte)**. Em `claude-lowprio.sh`, com `.gc/effort-ab.conf` presente, cada sessão enrolada lançada em `control_effort` cai num braço por `SHA-256("effort-ab:<salt>:<uuid da sessão>")`. **A unidade de sorteio é a SESSÃO**, identificada pelo próprio UUID do claude — o mesmo que é o nome do transcrito e o `sid` do ledger, então a unidade sorteada é a que o medidor lê. **Não é o nome da sessão**: o nome (`dog-gan6flz6` para o alias `gastown.dog-4`, medido em 01/10) é único por lançamento hoje, mas isso é convenção do pool, não promessa, e o alias que se repete (`gastown.dog-N`, `wa-worker-adhoc-*`) é o que o ledger mostra; hashear um nome que se repete faria do *slot* a unidade (poucos blocos, cada um preso a um braço para sempre e confundido com o regime de carga) enquanto todo lançamento continuaria logando um `arm=` limpo — foi o achado da 3ª rodada do gate, e há casos de teste com nome repetido. O braço depende só do UUID aleatório e é fixado **antes** de a sessão ver qualquer bead, então é independente de QUAL bead ela pega (o mais antigo pronto). Mas a unidade continua sendo a sessão, não o bead (o A/B do E3 hasheia o id do bead): uma sessão que constrói vários beads dá a todos o mesmo braço. Medido no ledger de 01/10: 1,17 beads por sessão de dog (599 em 512) e 1,12 por sessão de wa-worker (459 em 408; uma construiu 14) — o agrupamento é pequeno, e a seção 6 do `report` imprime sessões e beads/sessão por papel para que a conta de poder acima seja lida com isso. O log `.gc/logs/claude-lowprio.log` grava cada decisão com o UUID; o transcrito grava o effort efetivo (`effort`), então "o braço chegou no processo?" é um join. O `report` já coorta por **effort efetivo** — é a própria análise.

**Para ligar** (decisão do Mayor — ver recomendação abaixo):

```
cat > $GC_CITY_PATH/.gc/effort-ab.conf <<'EOF'
salt=ga-5c3msy-1
enroll=wa-worker gastown.dog ps-worker
control_effort=xhigh
treat_effort=high
treat_pct=50
EOF
```
Desligar: `rm .gc/effort-ab.conf` (ou `touch .gc/no-effort-ab`); vale na próxima sessão lançada, sem reload. Conferir depois de 1 h: `grep 'EFFORT-AB arm=' .gc/logs/claude-lowprio.log | tail`.

**Recomendação (técnica; o Mayor decide)**

1. **Ligar o A/B só no wa-worker** (o maior gasto e o de maior efeito natural do effort), 50/50, e ler a **saída/thinking por mensagem** semanalmente. Esperar ~3% de ganho de custo; só vale se a trava de aprovação ficar quieta. Se o objetivo é *menos tokens*, este é o experimento de menor retorno.
2. **O de maior retorno é o teto de contexto nos wa-workers** (até 22% do gasto deles, ≈ US$ 110/dia). A janela de compactação foi decidida pelo Athos em 31/08 ("900k em todos os 7"; reabrir só com decisão dele) por causa de um *loop de compactação* nos papéis de vida longa, cuja base é ~260 mil tokens. O contexto do 1º turno do wa-worker é **110 mil** — um teto de 300 mil deixaria ~190 mil de folga, contra os ~40 mil da época do loop. Mas o loop de 31/08 foi medido *na volta da compactação* (260 mil, com resumo e releitura), e a nota do próprio config diz que "o piso seguro tem que ser ≫ o contexto base medido na hora, não um palpite": a base pós-compactação do wa-worker não está medida aqui. É decisão de risco do Athos, não minha. O mesmo mecanismo do braço serve (acrescentar uma chave de variável de ambiente por braço). Não implementei: precisa do "sim" dele.
3. **ps-worker ocioso** (US$ 16/dia): corrigir quando alguém mexer no reconciler do pool; o do dog já se resolveu sozinho em 28/09.

## 5. E2 (crews de `medium` para `high`): encerrado sem conclusão

**Não dá para dizer se `high` ajuda os crews, e esta bead não altera config de crew**: manter `high` ou voltar a `medium` segue com o Mayor. A regra original do E2 era reverter "se não subir" — e "não subir" não pôde ser medido.

O E2 (Athos, 29/09: "testar alto por 48h"; commit `b473ff267`; leitura marcada para 01/10 ~21h) comparava a 1ª aprovação das branches de crew construídas por sessões iniciadas depois de 29/09 21:00 com a linha de base de 37%. Medido em 01/10 ~03h, do ledger e do log do gate (`token-por-bead-e8/e2-readout.py`; saída arquivada em `e2-readout.out.txt`):

* **O braço `high` quase não existiu.** Das 2.969 mensagens Opus de sessões de crew iniciadas depois do começo do E2, só **32% rodaram em `high`**; 39% em `medium` e 29% em `xhigh`. O peter-wa, que gerou 47% dessas mensagens, rodou 3% em `high` (62% `xhigh`, 35% `medium`). Batista, oracle e thies ficaram em 54–59% `high` e o resto em `medium` — dentro da mesma sessão. Não investiguei por que há `medium` em sessão nova; o dado só mostra que a mudança de config não valeu de modo uniforme.
* **Poucas sessões, poucas branches.** 7 sessões de crew (batista 2, oracle 3, peter 1, thies 1); mila-wa e digo-wa não tiveram nenhuma. Só **20 branches de crew nomeado** tiveram 1º veredito do gate depois do começo do E2 (9 PASS = 45%, IC95% 26–66%), e o dado não separa o effort de cada construtor. Enxergar 37% → 47% pede ≈ 378 branches por braço.
* O comentário do Mayor em ga-ufskhy (01/10) dizia que o E2 "perdeu amostra com as crews suspensas". O dado confirma e acrescenta: mesmo onde houve sessão, o effort não foi uniforme.
* Cuidado ao reler: `crew/wa-worker/*` e `crew/ps-worker/*` são branches de **construtores de pool** com o prefixo `crew/`; entram na contagem do gate (dezenas por dia) mas não são crews nomeados. A medição acima exclui os dois.

## 6. Limites e o que NÃO foi medido

* **US$ = preço de lista da API**, não fatura. **US$ 6,4 mil de 12,6 mil usam o preço do Sonnet 5.5 para o Sonnet 5** (`--assume-price`, rotulado com `~` na saída). Sem a suposição o relatório mostra "n/p" e deixa esses tokens fora do total. Tokens/Mtok por bead não dependem de preço. Haiku 4.5, Opus 4.7 e Sonnet 4.6 não têm preço na tabela (196 Mtok, fora do total).
* **Os arquivos de subagente restaurados do S3 não foram baixados** (1.970 objetos, 451 MB): o custo de toda sessão restaurada do S3 é um **piso** (só o arquivo de topo); nos transcritos locais os subagentes entram. **Isto inclui os construtores wa-worker — o coorte principal deste estudo.** Medido em 05/10 nos 474 transcritos locais (harvest para um ledger de teste; o ledger vivo não foi tocado): **7 de 54 sessões wa-worker usam subagente**, e **~15% dos tokens dessas sessões** (88 de 577 Mtok; ~5% de todo o wa-worker local) estão nos arquivos de subagente. O revisor do gate tinha medido 8 de 42 sessões e 15,5% em 01/10 — a mesma ordem de grandeza. Dog (0 de 44) e ps-worker (0 de 3) não usaram subagente nessa amostra. Logo, o US$/bead do wa-worker na tabela da seção 4 vale como piso para as sessões que vieram do S3, e a comparação de custo entre coortes não deve ser lida como exata para ele.
* **A colheita de transcritos pode não ler a origem — e agora diz.** Raiz de transcritos ausente/sem permissão/vazia, projeto ilegível, ou um transcrito que existe mas não abre (permissão, I/O), saía como "nada a colher" ou "sumiu no meio" (resumo normal, exit 0, order verde, e o reaper apagava o transcrito 24h depois). Hoje é o alarme `SEM ENTRADA` na 1ª linha e exit 6 (formato do transcrito mudou = exit 5); só `FileNotFoundError` (o reaper apagou entre a listagem e a abertura) continua sendo "sumiu no meio". O que deu para ler é colhido e o ledger é escrito — nada do que já estava nele se perde. O teste de produção confere que a última colheita agendada LEU transcritos e que o ledger acompanha o transcrito mais novo em disco. Subagente que existe mas não abre também é contado (`files_unreadable`), no ledger, na colheita e no `report`.
* **Construtor = 1ª sessão do bead** (intenção de tratar). Crew e Mayor ficam sem atribuição por bead. Sessão de revisor sem ramo conhecido do gate fica fora do custo de revisão por bead (entra no total do sistema) e é contada na seção 3 do `report`. Medido em 01/10 nos 533 transcritos de revisor locais (o ledger inteiro contra o log do gate inteiro; a linha da seção 3 do `report` é só da janela e usa a ponte da janela, por isso o número dela é outro), depois do v4: 0 com ramo desconhecido do gate, 427 com ramo conhecido e 106 sem ramo (57 Mtok) — nenhuma dessas 106 contém o cabeçalho nem a frase "You are reviewer" (conferido nos arquivos), então não há ramo a descobrir. Antes do v4 eram 46 desconhecidas (279 Mtok) + as mesmas 106 (a diferença é o cabeçalho quebrado, ver o aviso sob a tabela da seção 4).
* **A comparação Sonnet 5 × 5.5 é observacional** (construtor, revisor, prompt do revisor e mix mudaram juntos). Aprovação é a **1ª rodada real do gate** (a mesma definição do `pool-preamble-measure.py`); 20 linhas ilegíveis do log do gate são ignoradas e contadas.
* **O custo da pré-revisão do E3 não aparece aqui**: `pre-gate-review.sh` roda `claude -p --no-session-persistence` (0 sessões `pregate-review` no ledger), então não deixa transcrito; o custo exato está nas linhas próprias dela (`pre-gate-apuracao.py`). O `rev US$/bead` da tabela é só de revisores do gate.
* **A integridade do histórico restaurado**: o backup do S3 rodou todo dia às 04:00 (88 execuções, 0 erro no log), sem `--delete`; o reaper só apaga transcrito morto há > 24 h, então sempre há um backup no meio. Nenhum buraco de dia na janela.

## 7. Reproduzir e verificar

Os números deste relatório são um retrato de 01/10 ~03h (ledger de 5.655 sessões). Repetir o `report` algumas horas depois deu US$ 12.688 ÷ 409 = US$ 31,02 (eram 12.591 ÷ 404 = US$ 31): +0,8% por mais dados, sem mudar nenhuma conclusão. A janela é aberta (`--from`), então o total só cresce.

```
python3 packs/town-deltas/assets/bead-token-meter.py harvest                 # ledger (a order faz isso sozinha). exit 0 ok · 5 formato do transcrito mudou · 6 transcritos ilegíveis (nunca "nada a colher") · 7 o lock do ledger não pôde ser tomado (erro de flock que não é contenção; "outra colheita em curso" é só EWOULDBLOCK/EAGAIN e sai 0)
python3 packs/town-deltas/assets/bead-token-meter.py report --from 2026-09-24 --assume-price claude-sonnet-5=claude-sonnet-5-5 [--json]
python3 packs/town-deltas/assets/bead-token-meter.py backfill-s3 --since 2026-09-24   # histórico que o reaper já apagou (lotes de 400 MB, guarda de disco); também refaz no schema atual as linhas v<4 sem transcrito local — sem nunca trocar uma linha por uma cópia mais pobre (a linha com subagentes fica; o texto conta quantas) e guardando em `sessions.jsonl.replaced-<ts>` a de schema antigo que sai
python3 packs/town-deltas/assets/bead-token-meter.selftest.py ; bash packs/town-deltas/assets/claude-effort-ab.selftest.sh ; bash packs/town-deltas/assets/token-ledger-harvest.selftest.sh
python3 docs/reports/token-por-bead-e8/e2-readout.py                          # seção 5: mistura de effort e amostra de branches do E2 (saída arquivada ao lado)
python3 packs/town-deltas/assets/merged-token-meter.py report --since-days 3          # ga-nx5cqvk.1: tokens por bead MERGEADA (por dia e papel, todas as rodadas) + ritmo semanal das contas; ver token-por-bead-mergeada-p0.md
```
Cobertura de teste que a 1ª versão do medidor não tinha e o teste achou: o pré-filtro de linhas dependia do espaçamento do JSON (formato novo = zero mensagens lidas, silenciosamente) — hoje lê igual e há um alarme quando ≥ 25% das sessões grandes de uma colheita voltam com 0 respostas.
