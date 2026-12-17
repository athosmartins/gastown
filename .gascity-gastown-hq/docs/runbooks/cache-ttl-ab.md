# A/B do TTL do cache de prompt, 1 h × 5 min (cache-ttl-ab) · runbook

## Contents

• O que é · Como ligar · Como desligar · Como ler · Como decidir · Cruzado com os outros A/B · O que NÃO mede · Testes e referências

## O que é
Medido em 17/12 no ledger do medidor de tokens (ga-evyp9le): a **escrita** de cache é 30% do gasto ponderado pelo preço e 100% dela é do nível de **1 h** (2× o preço de entrada; o de 5 min custa 1,25×, 37,5% menos por escrita). O preço dos 5 min: uma espera maior que isso (um teste longo) deixa a entrada vencer e a sessão **reescreve o contexto inteiro** em vez de lê-lo a 0,1×. Qual dos dois ganha é medida, não argumento.

Mecanismo (`claude-lowprio.sh`, bloco `CACHE-TTL-AB`, ga-evyp9le.4), **inerte** sem `.gc/cache-ttl-ab.conf`:
- **treat** = a sessão sai com `FORCE_PROMPT_CACHING_5M=1` no ambiente. A doc oficial do Claude Code (env-vars) diz que ela força o TTL de 5 min e **vence** `CLAUDE_CODE_PROMPT_CACHE_TTL` (só v2.1.242+), `CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL`, `ENABLE_PROMPT_CACHING_1H` e os settings `promptCacheTtl`/`subagentPromptCacheTtl`; uma variável decide todas as chamadas da sessão. O `argv` nunca muda.
- **control** = o ambiente como estava (assinatura dentro do uso incluído já pede 1 h sozinha).
- **Unidade e sorteio** como o A/B de effort (ga-5c3msy): o **uuid da sessão claude** (`--session-id`/`--resume` = o `sid` do ledger), SHA-256 salgado de `cache-ttl-ab:<salt>:<uuid>`, fixado antes de a sessão ver bead. Sem uuid usável: fica de fora com `WARN`.
- Sessão cujo **ambiente já decide o TTL** (`FORCE_PROMPT_CACHING_5M`, `CLAUDE_CODE_PROMPT_CACHE_TTL`, `CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL`, `ENABLE_PROMPT_CACHING_1H`, `ENABLE_PROMPT_CACHING_1H_BEDROCK`, `DISABLE_PROMPT_CACHING`) fica de fora com `SKIP` (o log traz o NOME da variável, nunca o valor): sobrescrever uma escolha de propósito faria todo braço virar «5 min» ou esconderia o control.
- Um log por lançamento inscrito: `CACHE-TTL-AB arm=<treat|control> template=… session=… uuid=… ttl=<5m|default> n=… pct=… salt=…`, em `.gc/logs/claude-lowprio.log`.

## Como ligar
Decisão do Mayor (o mecanismo é entregue desligado, como o do effort). Recomendação técnica: começar nos construtores, 50/50, o mesmo `enroll` do A/B de contexto, e ler **por papel**: o `ps-worker` (sessões de ~3 turnos, a escrita do 1º turno é 84% da escrita dele, ga-kp9vbf) é quem mais tem a ganhar; o `wa-worker` (sessões de 100+ turnos e testes longos) é quem mais tem a perder.
```
cat > $GC_CITY_PATH/.gc/cache-ttl-ab.conf <<'EOF'
salt=ga-evyp9le4-1
enroll=wa-worker gastown.dog ps-worker
treat_pct=50
EOF
```
Vale a partir da **próxima sessão lançada**, sem reload. Conferir depois de 1 h: `grep 'CACHE-TTL-AB' $GC_CITY_PATH/.gc/logs/claude-lowprio.log | tail`. Conf inválida (chave desconhecida, `treat_pct` fora de 0-100, valor com caractere fora de `[A-Za-z0-9._ -]`) vira `CACHE-TTL-AB WARN conf … ignored` e **ninguém é sorteado**.

## Como desligar
`rm $GC_CITY_PATH/.gc/cache-ttl-ab.conf` ou `touch $GC_CITY_PATH/.gc/no-cache-ttl-ab` (vale para todo lançamento novo); `GC_CACHE_TTL_AB=0` vale para um lançamento. Sessão em curso **mantém** o braço: a variável já está no ambiente do processo dela.

## Como ler
`python3 -I scripts/cache-ttl-ab-report.py [--since AAAA-MM-DD] [--json]` (padrão 14 dias). Lê as mesmas três fontes do leitor de contexto (log de lançamentos, ledger, log do gate) e **carrega** de `ctx-ab-report.py` as definições de 1ª tentativa, intent-to-treat e guarda (uma só definição para todo leitor de A/B). Saída 2 = «NÃO SEI» (entrada ausente, ilegível, sem linha útil, ou **nenhum lançamento inscrito**: o A/B está desligado ou ainda não lançou); 64 uso; 70 o leitor base não carregou.
1. **CONFORMIDADE primeiro.** O ledger separa a escrita em `cw5`/`cw1`: o treat tem de escrever ≥ 95% em 5 min e o control ≤ 5% (aritmética inteira, 95,0% está dentro e 94,9% não). `treat NÃO aplicado` = a variável não chegou ao processo (claude que a ignora, lançamento que não passou pelo wrapper); `controle contaminado` = o control escreve 5 min (o padrão mudou, ou o transcrito não traz a divisão de TTL e o medidor assume 5 min). **Qualquer um dos dois e nada abaixo vale.** Cada braço mostra também quantas sessões escreveram no nível que NÃO deviam ter usado (treat em 1 h, control em 5 min; esperado 0): separa «uma sessão fora do padrão» de «o braço inteiro não pegou». **O veredito «conforme» é por TOKENS:** poucas sessões grandes podem esconder várias que ficaram sem a variável, então se essa contagem não for ~0, trate o braço como suspeito mesmo com «conforme». Menos de 5 sessões com escrita em um braço, ou nenhuma escrita, é «sem dado», nunca «0%».
2. **Por papel × braço**: leitura, escrita e saída por turno, parcela de 5 min da escrita, custo por turno e quanto dele é escrita. É aqui que se vê o mecanismo: com esperas > 5 min a `escrita/turno` sobe no treat e a `leitura/turno` cai na mesma medida.
3. **Por bead (ITT)** e **guarda** da 1ª tentativa, idênticos aos do leitor de contexto. Um TTL não muda o que o modelo recebe, então o esperado é ~0 pp: uma queda apontaria para um efeito colateral (turnos mais lentos depois de um miss, timeouts) ou para o sorteio, não para as respostas do modelo.

## Como decidir
«5 min» só vale se **(a)** CONFORMIDADE = conforme, **(b)** o custo por bead (e por aprovada na 1ª) do treat é menor que o do control e **(c)** a guarda não acusa queda significativa. O aceite do épico («medir antes/depois no mesmo ledger e não deixar a 1ª tentativa cair abaixo de 80%») é lido com o control como o «antes» do mesmo período; o «80%» segue sem referência escrita (absoluto ou relativo ao control, ver `ctx-ab-report.md`), e quem decide é o Mayor. Os pesos são os do leitor de contexto (leitura 0,1; escrita 5 min 1,25; 1 h 2; saída 5); o medidor usa 0,05 na leitura de sonnet/opus 5.5, o que torna a leitura que uma reescrita substitui ainda mais barata: confira a conclusão com a `escrita/turno` e a `leitura/turno` em tokens, que não dependem de preço.

## Cruzado com os outros A/B
O hash é próprio (`cache-ttl-ab:`; o de effort é `effort-ab:` e o de contexto hasheia o NOME da sessão), então os três sorteios são independentes e o experimento é um fatorial. As médias de cada braço levam os outros fatores na mesma proporção, em média; para isolar uma célula, filtre os uuids pelo log.

## O que NÃO mede
- **Sessão remota fica de fora, nos dois braços.** Hetzner, mini 16 e MBP iniciam `claude` puro (o `gc-session-ssh` troca o wrapper). Com `PILOT_NODE_FIRST=on` isso pode ser a maioria dos construtores: antes de concluir, compare as sessões inscritas do relatório com as do ledger por papel (`bead-token-meter.py`). Cobrir o remoto exige carregar a mesma decisão no start do host; não foi feito aqui.
- **Carona no prefixo estático.** Leitura de cache vale para qualquer entrada viva, seja qual for o TTL de quem lê. Sessões do mesmo papel começam com o mesmo prefixo (system prompt + schemas, ~17 mil tokens dos ~57 mil da 1ª escrita, ga-kp9vbf); com metade das sessões em 1 h, o treat lê o que o control escreveu. O viés é a favor do treat, só nesse trecho; um rollout de 100% em 5 min perderia essa carona.
- **A variável é herdada** por todo `claude` que a sessão inicia (revisão pré-gate, sondas `claude -p`): o custo delas entra na bead (braço ITT), mas elas não são sessões inscritas e ficam fora das tabelas por papel.
- O revisor do gate fica fora do custo da bead (o ledger não o separa por bead), então a economia por bead é um teto.
- A troca de conta do pool em sessão viva (`claude-pool-account.py`) atinge os dois braços; seu efeito no cache não foi medido aqui.
- A doc não diz desde qual versão o `FORCE_PROMPT_CACHING_5M` existe: se o claude do pool o ignorar, a CONFORMIDADE acusa `treat NÃO aplicado` (é para isso que ela está primeiro).

## Testes e referências
- `bash packs/town-deltas/assets/claude-cache-ttl-ab.selftest.sh` (o bloco do lançador: inerte por padrão, uma variável só, ambiente já decidido, unidade = uuid, fail-open, cruzado com o effort, contrato log↔leitor, 24 mutantes embutidos; 86 checagens) e `python3 -I scripts/cache-ttl-ab-report.selftest.py` (19 testes; 34 mutantes rodados em 17/12, todos mortos).
- Bead ga-evyp9le.4 · épico ga-evyp9le · A/B de effort ga-5c3msy (`docs/reports/token-por-bead-e8.md`) · A/B de contexto ga-55vrxw (`ctx-ab-report.md`) · achado de cache ga-kp9vbf (`docs/reports/prompt-inicial-ga-kp9vbf.md`) · doc oficial: https://code.claude.com/docs/en/env-vars (consultada em 17/12).
