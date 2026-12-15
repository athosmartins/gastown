# ga-byzxcno (d) — `bd show <id que não existe>` não varre mais 65 mil linhas

Dog `gastown.dog-2`, 2026-12-15. Sling `ga-9oyagdr` da umbrella `ga-byzxcno`. Base do `.patch`: `origin/main` do gc @ `29dcc792c6` (o mesmo de `ga-lb4cccm`; `utils/` é idêntico em `consolidated/engine-window-20261215` @ `c6adf3afa7`, `git apply --check` rc=0 nos dois). Base do `.bd-repo.diff`: `/Users/athos/gt/beads` main `15cda8b31`, `git apply --check` rc=0.

## O que entrega

| Arquivo | O que é |
|---|---|
| `ga-byzxcno-partial-id-miss-anchored.patch` | 2 commits (`git am`): (1) `35d35811e3` o teste que reproduz o bug, travado por `repro-lock`; (2) `9a96c862f9` o conserto. Só toca `third_party/beads/internal/utils/{id_parser.go,id_parser_miss_test.go}`. |
| `ga-byzxcno-partial-id-miss-anchored.bd-repo.diff` | O mesmo conserto sem o prefixo `third_party/beads/`, para `/Users/athos/gt/beads`. **É este que vale para o `bd` CLI** (`~/.local/bin/bd`, que é construído no repo do beads, não no gc: `janela-manutencao-bd-e-engine.md`, Passo 1). |
| este README | Medidas, semântica, o que muda de comportamento, ordem na janela. |

Nada foi construído nem trocado. O `bd` vivo (1.1.0 dev `main@ba0fb4195ad4`, 09/12) segue como estava.

## A causa

`ResolvePartialID` (`internal/utils/id_parser.go`) tenta o id exato (duas vezes) e, se não existe, cai numa busca por substring: `SearchIssueIDs(searchPart)` → `LOWER(title) LIKE '%x%' OR id LIKE '%x%'` em `issues`, e, sem achado, a mesma em `wisps`. O título nunca é usado (o filtro em Go descarta o que não casa por id), mas a cláusula faz a varredura inteira. No `processlist` do hq são as consultas de 3-8 s com `LIKE '%ncm2%'`, `'%5d3lpj%'`, `'%jjh7w%'`… no topo.

## Medido (hq vivo, 65.855 issues, 6.668 wisps, load ~90, 15/12 ~10h BRT; só leituras)

| | antes | depois |
|---|---|---|
| `bd show ga-zzzq9x` (não existe), CLI inteiro | **16,0 s, 11,1 s** (rc 1) | projeção ~1-2 s (piso do CLI: `bd show` de id que existe = 1,0-1,5 s). **Não medido de ponta a ponta**: o binário novo não foi construído. |
| `bd show wa-zzzq9x` (prefixo de outro rig) | **18,8 s** | idem |
| SQL do caminho de falta, conexão direta (pymysql), issues+wisps | 4,0 s e 5,2 s | **8, 14 e 19 ms** (`id LIKE 'ga-zzzq9x%'` em `issues`, e em `wisps` as formas `ga-zzzq9x%` e `ga-wisp-zzzq9x%`) |
| 10 s é o timeout do cliente | estoura | folga de 2 ordens de grandeza |

Abandons «client connection went away» por hora (log do Dolt): 21h 362, 22h 883, 23h 751, 00h 1065, 01h 1318, 02h 146, 03h 536, 04h 727, 05h 779, 06h 511, 07h 469, 08h 393, 09h 1122 (base normal ~300/h). O gate: «spawn hit a transient» 6 às 00h, 4 às 09h. **Esta peça só tira uma das fontes** (a do id que não existe); as outras do `processlist` estão listadas no comentário da bead.

## O que muda (e o que não)

* **Prefixo digitado** (`ga-…`, `wa-…`, `hacker-news-…`, `wisp-…`): os candidatos vêm de buscas ancoradas (`IssueFilter.IDPrefix` → `id LIKE '<prefixo>-<hash>%'`, faixa da chave primária) para cada prefixo conhecido (`issue_prefix` + `allowed_prefixes`); para wisps também `<prefixo>-wisp-<hash>%`. O filtro em Go que decide o que casa **não mudou**.
* **Hash nu** (`4ar`, `t3s`): inalterado — continua a busca por substring e continua achando `aap-4ar` a partir de `4ar` (GH#1513).
* **Estreitamento deliberado:** prefixo digitado ancora. `bd-4ar` deixa de resolver `aap-4ar` por acidente (antes o prefixo configurado era descartado do hash e a busca varria todos os prefixos). Ninguém digita isso de propósito; está no teste (`TypedPrefixAbbreviationStillResolves`, caso `bd-4ar`).
* Prefixo estrangeiro digitado (`wa-abc`) segue sem resolver abreviação (já não resolvia: o hash incluía o prefixo); só deixa de custar uma varredura para dizer «não achei».
* Sem LIKE curinga vindo do chamador: `hashPart` já passou por `looksLikePartialIDHash` (`[0-9A-Za-z.-]`). Prefixo de config com `_` casaria a mais; o filtro em Go limpa.
* Custo no caso de falta: antes 2 varreduras; agora 1 consulta por prefixo conhecido (issues+wisps) + 2 por prefixo (wisps). Com 1 prefixo: 3 round-trips de ~ms.

## Validação (MBP, `mbp-run.sh --exec --go`)

* Vermelho no código de hoje, pelo motivo certo: `TestResolvePartialID_TypedPrefixMissIsNotAScan` falha nos 4 casos («issued 2 unanchored free-text search(es) (full scan)»); `…AbbreviationStillResolves/bd-4ar` falha («= "aap-4ar"; want not-found»).
* Verde com o conserto: `go vet ./internal/utils/` limpo; `go test ./internal/utils -count=1` ok (os 4 testes novos passam). Os testes que usam Dolt real (`TestResolvePartialID*`, `_CrossPrefix`, `_AllowedPrefixes`, `_Wisp`, `_TitleFalsePositive`) **ficaram SKIP** no MBP (sem Docker): a equivalência com o caminho antigo está nos 4 testes novos contra um dublê que modela `IDPrefix`/substring, e o SQL real foi medido à mão no hq vivo. **Rodar a suíte inteira com Dolt na janela** (`go test ./internal/utils` onde o container sobe).

## Ordem na janela

1. Aplicar no repo do beads: `cd /Users/athos/gt/beads && git apply ga-byzxcno-partial-id-miss-anchored.bd-repo.diff` (ou `git am` do `.patch` com `--directory`), `go vet ./internal/utils/ && go test ./internal/utils -count=1` com Dolt.
2. Construir o `bd` pelo Passo 1 do `janela-manutencao-bd-e-engine.md` (guardar o antigo; o `bd` mais novo pode auto-migrar o schema: conferir a contagem de tabelas antes). **Esta peça não toca schema.**
3. Medir: `time bd show ga-zzzq9x` (alvo < 3 s; era 11-19 s) e, no log do Dolt, os abandons/h e o «spawn hit a transient» do gate nas horas seguintes.
4. O `.patch` do gc só importa quando o gc for ressincronizado com o vendor; é reserva.

Rollback: voltar o `bd` guardado (`bd.pre-upgrade-<data>`); nada em disco/banco muda.

## O que NÃO cobre

* Os **chamadores** que perguntam por id que não existe (id de bead apagada, `wa-*` perguntado ao hq, a hipótese Portaria `ga-p5q3`): a amostragem por `ps` pegou 3 processos (curtos demais); atribuir por conexão exige o log de consultas do Dolt (janela do motor). O conserto no `bd` corta o custo de cada um, mesmo sem achar quem.
* O `gc session list` (59,8 s / 29,6 s / 29,4 s medidos): as consultas `JSON_EXTRACT(metadata,'$.alias')`, `$.template`, `issue_type='session'` e os joins de label precisam de coluna gerada + índice (mesmo molde de `ga-lb4cccm`) — DDL de operação na janela 00-06h.
