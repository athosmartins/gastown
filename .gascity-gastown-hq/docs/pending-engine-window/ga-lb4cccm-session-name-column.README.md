# ga-lb4cccm — busca de sessão por `session_name` sem varrer 62 mil linhas

Dog `gastown.dog-3`, 2026-12-13. Base: `consolidated/engine-window-20261209` @ `29dcc792c6` (o `gc-1.1.1-engwin1209b` vivo).

## O que entrega

| Arquivo | O que é |
|---|---|
| `ga-lb4cccm-session-name-column.patch` | 2 commits (`git am`): (1) o teste que reproduz o bug, travado por `repro-lock` (`d9f861e1e9`); (2) o conserto (`654b103df2`). Só toca `third_party/beads/internal/storage/{sqlbuild,issueops}`. |
| `ga-lb4cccm-session-name-column.bd-repo.diff` | O mesmo conserto (sem o prefixo `third_party/beads/`) para o repo `/Users/athos/gt/beads` (main `15cda8b31`). `git apply --check` passou. Fica de reserva para a próxima sincronização do vendor. |
| este README | O DDL de operação, a verificação, o rollback e a ordem na janela. |

**São DUAS peças e a ordem não importa.** O código funciona antes e depois do DDL (ver «Por que a ordem não importa»).

1. **DDL de operação** (sem migração numerada): coluna gerada `gc_session_name` + índice, em `issues` e em `wisps`.
2. **Engine** (este patch): a busca por `session_name` passa a emitir `gc_session_name = ?` junto do predicado JSON de sempre quando a coluna existe.

## Medido (Dolt 2.3.1, banco descartável com 62.857 issues, 14.818 do tipo session, 1.587 wisps)

| | antes | depois |
|---|---|---|
| a consulta do `processlist` (CLI) | 7,0 s, `Table` (varredura) | ~1 ms, `IndexedTableAccess(issues) index: [issues.gc_session_name]` |
| `PREPARE`/`EXECUTE` por servidor, o caminho do driver Go | **8,2 s** | **0,014 s**, mesmas linhas |
| `wisps` | varredura | `IndexedTableAccess(wisps)` |
| DDL nas duas tabelas (62k linhas) | — | 21 s |
| sonda de existência da coluna | `INFORMATION_SCHEMA` ~46 ms | `SHOW COLUMNS … LIKE` ~2 ms (a escolhida) |

Semântica conferida no banco descartável: valor com maiúsculas diferentes não casa com o minúsculo; valor de 900 caracteres é achado (a coluna guarda os 255 primeiros e o predicado JSON, mantido, tira a colisão); chave ausente e `metadata` NULL dão `NULL`; valor numérico vira texto como já virava; `UPDATE` do `session_name` move o valor no índice (o nome antigo deixa de casar).

## Desvios do texto da bead (decisões técnicas minhas)

* **Nome `gc_session_name`, não `session_name`.** A bead dizia «coluna gerada `session_name`». O prefixo deixa claro que a coluna é da cidade, não do esquema do beads, e não colide com uma coluna futura do upstream.
* **`LEFT(…, 255)` na expressão.** `VARCHAR(255)` com uma expressão sem corte faria o INSERT de um `session_name` longo falhar em modo estrito.
* **Sem migração numerada (`0065_…`).** Uma migração aplicada pelo gc novo empurra `schema_migrations` à frente do `bd` CLI vivo (1.1.0 dev) e o `SchemaSkewError` derruba todo `bd` antigo (escape: `BD_IGNORE_SCHEMA_SKEW=1`). DDL de operação não mexe em `schema_migrations`.
* **O predicado JSON continua na consulta.** A coluna só estreita; o conjunto de linhas é exatamente o de antes.

## Por que a ordem não importa

O engine pergunta ao banco, na MESMA transação da busca, `SHOW COLUMNS FROM issues LIKE 'gc_session_name'` (e o mesmo em `wisps`), **só** quando o filtro tem a chave `session_name`. Coluna ausente, resposta vazia, erro na sonda, backend sem `SHOW COLUMNS`: cai no caminho JSON de hoje (mesmas linhas, devagar). Nada fica em cache, então rodar ou desfazer o DDL vale na próxima busca, sem reiniciar nada.

* engine novo + DDL ainda não rodou → igual a hoje.
* DDL rodou + engine velho → igual a hoje (a coluna só ocupa espaço de índice; é VIRTUAL).
* os dois → 8 s viram ~15 ms.

## DDL (por banco; o `hq` é o que importa: 14.818 sessões)

Dentro da janela 00–06h, com o servidor vivo (não pede parada). Banco a banco (`gc dolt list`: `beads dc gastown hq lexbh marketing property_scrapers whatsapp_automation`); comece pelo `hq`. Pule a tabela que o banco não tem.

```sql
-- confere antes: vazio = ainda não existe
SHOW COLUMNS FROM issues LIKE 'gc_session_name';
SHOW COLUMNS FROM wisps  LIKE 'gc_session_name';

ALTER TABLE issues
  ADD COLUMN gc_session_name VARCHAR(255)
      GENERATED ALWAYS AS (LEFT(JSON_UNQUOTE(JSON_EXTRACT(metadata, '$."session_name"')), 255)) VIRTUAL,
  ADD INDEX idx_issues_gc_session_name (gc_session_name);

ALTER TABLE wisps
  ADD COLUMN gc_session_name VARCHAR(255)
      GENERATED ALWAYS AS (LEFT(JSON_UNQUOTE(JSON_EXTRACT(metadata, '$."session_name"')), 255)) VIRTUAL,
  ADD INDEX idx_wisps_gc_session_name (gc_session_name);
```

Dolt avisa se a coluna já existe (erro 1060): rodar duas vezes não estraga, só falha.

### Verificação (tem de mostrar `IndexedTableAccess`)

```sql
EXPLAIN FORMAT=TREE SELECT i.id FROM issues i
 WHERE gc_session_name = 'wa-worker-adhoc-000042'
   AND JSON_UNQUOTE(JSON_EXTRACT(metadata,'$."session_name"')) = 'wa-worker-adhoc-000042';
-- esperado: IndexedTableAccess(issues) / index: [issues.gc_session_name]
```

Depois do engine novo: `time gc session list` (alvo < 5 s; era 46,7 s) e uma varredura do Pilot (alvo < 5 min; era 30 min). O `processlist` não pode mais mostrar o `JSON_UNQUOTE(JSON_EXTRACT(metadata,'$."session_name"'))=…` sozinho por 8 s.

### Rollback (a qualquer momento; o engine volta ao caminho JSON na busca seguinte)

```sql
ALTER TABLE issues DROP INDEX idx_issues_gc_session_name, DROP COLUMN gc_session_name;
ALTER TABLE wisps  DROP INDEX idx_wisps_gc_session_name,  DROP COLUMN gc_session_name;
```

### Cuidados medidos

* Nenhum caminho do beads/gc usa `INSERT … SELECT *` nem `SELECT *` com as linhas de `issues`/`wisps` (grep em `third_party/beads`, `internal`, `cmd`, e nos scripts da cidade): o move entre planos usa lista de colunas (`InsertIssueStrictInTx`, `persistenceColumns`), a hidratação usa `IssueSelectColumns`. Os dois `SELECT *` que existem (`dolt_history_issues`, `doctor/perf_dolt.go`) leem o resultado por nome ou descartam.
* A coluna é VIRTUAL: nada novo é gravado em linha; só o índice. Um `dolt_commit` do banco depois do DDL leva a mudança de esquema para o histórico/backup como qualquer outra.
* Banco novo (clone fresco) nasce sem a coluna: o engine cai no JSON e o DDL acima se aplica a ele quando valer a pena.

## Aplicar o código

```bash
git -C <src do engine na janela> am --3way ga-lb4cccm-session-name-column.patch   # ou: git apply
cd third_party/beads && go vet ./internal/storage/sqlbuild/ ./internal/storage/issueops/ \
  && go test ./internal/storage/sqlbuild/ ./internal/storage/issueops/ -count=1
```

Validado no MBP (`mbp-run.sh --go`) sobre a base `29dcc792c6`: ver o comentário na bead. O patch aplica limpo na árvore de `29dcc792c6` (`git apply --check`). NÃO foi construído o binário `gc` (`cmd/gc`): a mudança só ADICIONA API exportada (`FilterTables.SessionNameColumn`, `AppendMetadataClausesFor`, constantes) e não muda assinatura nenhuma.

## O que NÃO cobre (de propósito, para não inchar o patch)

* `doltTransaction.SearchIssues` (`third_party/beads/internal/storage/dolt/transaction.go`, ~803/818): busca DENTRO de transação de escrita, com JSON próprio. Não é o caminho do `gc session list`.
* `sqlbuild/ready.go:209` (filtro de metadata do `bd ready`) e a pilha `internal/storage/domain/db`: usam `FilterTables` sem a sonda e ficam no caminho JSON.
* Outras chaves de metadata (`alias`, `template`): a bead pedia «se for barato». O mesmo molde serve (outra coluna + outra constante), mas cada uma custa um índice a mais por tabela; só vale quando medirmos a consulta delas no `processlist`.
