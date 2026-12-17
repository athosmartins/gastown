# Witness: conversa nova quando o contexto cresce (ga-evyp9le.1)

## Contents
- O que mudou e por quê
- Como o script decide
- Botões
- Inspecionar à mão sem mudar nada (`--dry-run`)
- Como conferir que funciona
- Medir antes e depois (o aceite da bead)
- A premissa que não foi verificada, e a rede embaixo dela
- O que ficou de fora

Épico ga-evyp9le (tokens). Filha .1: witnesses.

## O que mudou e por quê
- **Medido em 17/12 até 10:56** no ledger do `bead-token-meter` (`.gc/token-ledger/sessions.jsonl`): os witnesses (gastown, lexbh, wa, ps) eram **7 sessões, ~440 mil tokens de contexto por turno, 221 turnos, 12,9% do gasto ponderado do dia**, todos em `--effort max`.
- Um witness é **uma conversa só**: cada ciclo de patrulha (~2 min, um wisp) acrescenta caixa de correio, lista de sessões e listas de beads ao mesmo contexto, e todo turno o relê do cache. A regra de reinício que a fórmula já tinha ("RSS > 1500 MB ou o contexto parece pesado") **nunca disparava**: o RSS era o de `ps -o rss= -p $$`, o do shell da ferramenta Bash e não o do claude, e "parece pesado" é palpite do modelo.
- Agora, **no fim de cada ciclo, depois do burn** (`mol-witness-patrol`, `next-iteration`, subitem 5), o witness roda `packs/town-deltas/assets/scripts/witness-context-check.py`. Só o **exit 10** dispara `gc runtime request-restart`. O controller sobe uma sessão nova, que acha o próximo wisp já atribuído (`gc hook`).
- **Não** usei `--autocompact`: o Athos decidiu em 31/08 (`city.toml`, ga-ymrx1) não baixar a janela de compactação, porque com o teto perto do contexto base a sessão entra em loop de compactação. O reinício não compacta, mas teria a mesma armadilha (teto abaixo da base = reinício a todo ciclo); por isso o piso de crescimento abaixo.

## Como o script decide
Mede o contexto da **própria sessão** (total de entrada do último request real do transcrito: input + cache lido + cache criado). Acha a sessão subindo a árvore de processos até o ancestral com registro em `<claude home>/sessions/<pid>.json`, e lê `<claude home>/projects/*/<sessionId>.jsonl` (cabeça de 1 MiB para o 1º request, cauda de 4 MiB para o último).

| Veredito (exit) | Quando |
|---|---|
| `restart` (10) | contexto **> 150000** e crescimento desde o 1º request **>= 40000** e processo com **>= 600 s** e nenhuma decisão de restart anterior no log para ESTA conversa **e** a linha deste restart já GRAVADA no log (antes do exit 10) |
| `stay` (0) | abaixo do teto · `growth-below-min` (base já alta: não reinicia a todo ciclo) · `session-too-young` (no máximo 6 reinícios/h por witness) · `restart-already-decided` (o log já tem um restart decidido para ESTA conversa e ela continua aqui: ver a premissa abaixo) |
| `unknown` (3) | não deu para medir, consultar ou gravar o que um restart exige: `no-claude-in-ancestry`, `registry-unreadable`, `transcript-missing`, `transcript-unreadable`, `no-usage-in-tail`, `no-usage-in-head`, `ps-failed`, `ps-unreadable`, `no-city-path` (`GC_CITY_PATH` vazio), `kill-switch-file-unreadable`, `restart-log-unreadable`, `restart-log-unwritable`, `crash`. **Nunca reinicia** |
| `off` (0) | chave ligada: `kill-switch-env` (`WITNESS_CTX_RESTART` desligado), `kill-switch-env-unrecognized` (valor que não se entende), `kill-switch-file` |

Cada `restart`, `unknown` e `restart-already-decided` vai para `$GC_CITY_PATH/.gc/logs/witness-context.log` (uma linha, com o agente e o `sid`; gira para `.1` acima de 1 MiB). Um `stay` comum não escreve nada. **A linha do `restart` é a trava da guarda de premissa e entra ANTES do exit 10**: se não der para gravá-la (sem `GC_CITY_PATH`, sem `.gc/logs`, sem permissão, disco cheio) a resposta é `unknown restart-log-unwritable` (ou `no-city-path`), nunca `restart`. Sem o log a guarda fica cega e só o piso de idade seguraria um reinício que gira sem rastro. Para `unknown` e `restart-already-decided` a gravação é só observação: falhar nunca muda o veredito.

## Botões
- `WITNESS_CTX_MAX_TOKENS` (150000; aceita 20000-2000000), `WITNESS_CTX_MIN_GROWTH` (40000), `WITNESS_CTX_MIN_AGE` (600 s): valor torto cai no padrão e a linha diz `cfg_bad=<nome>`.
- Desligar tudo, **sem recarregar nada** (vale no próximo ciclo): `touch $GC_CITY_PATH/.gc/no-witness-ctx-restart`; religar: apagar o arquivo. Se **não dá para saber se o arquivo existe** (permissão, `.gc` que não é pasta), o checador não reinicia: `unknown kill-switch-file-unreadable`.
- Só numa chamada: `WITNESS_CTX_RESTART`. Ligado: vazio, `1`, `on`, `true`, `yes`. Desligado: `0`, `off`, `false`, `no`, `disabled` (maiúsculas e espaços não contam). **Qualquer outro valor também desliga** (`kill-switch-env-unrecognized`): a chave existe para parar reinícios, então uma que ninguém consegue ler para também (antes, só `0` valia e `off` deixava tudo ligado).
- Reverter de vez: reverter o commit da ga-evyp9le.1 (wisps já despejados mantêm o texto novo até serem queimados, ≤ 2 min cada).

## Inspecionar à mão sem mudar nada (`--dry-run`)
Rodar o checador à mão **sem** a flag, dentro de uma sessão de witness (depuração, ou o Mayor), grava `verdict=restart` com o `sid` dela sempre que a decisão for restart (acima do teto, com o crescimento e a idade mínimos). O run da fórmula logo depois responde `restart-already-decided` e essa conversa não é mais reiniciada (até o `max_session_age`, 5 h), sem que ninguém tenha pedido restart. Para olhar sem deixar rastro:
```bash
python3 -I "$GC_CITY_PATH/packs/town-deltas/assets/scripts/witness-context-check.py" --dry-run
```
Lê, decide e imprime a mesma linha de um run de verdade (mesmo exit, mais `dry_run=1`) e **não grava nada**: nem a trava, nem `unknown`, nem `restart-already-decided`. Um `dry_run` não sabe dizer se o log seria gravável (um run de verdade responderia `restart-log-unwritable`). Não esconda o log tirando `GC_CITY_PATH` do ambiente, como se fazia: sem cidade o checador responde `no-city-path` para o que seria um restart. O que a fórmula roda **nunca** leva a flag.

## Como conferir que funciona
No mini 64, depois do merge e do primeiro ciclo novo de cada witness (o wisp guarda o texto da fórmula de quando foi despejado; o próximo despejo já traz o subitem 5):
1. `tail -20 "$GC_CITY_PATH/.gc/logs/witness-context.log"`: tem de aparecer `verdict=restart` para os witnesses de rigs ativos (estimativa: wa e ps crescem mais depressa, um rig ocioso leva bem mais ciclos até o teto; é o log que diz).
2. `grep -c 'verdict=unknown' "$GC_CITY_PATH/.gc/logs/witness-context.log"`: se for quase tudo, o `reason=` diz o que quebrou (o mais provável de ser ambiental é `no-claude-in-ancestry` ou `transcript-missing`).
3. **Depois de um restart, o `sid` do restart seguinte do mesmo witness tem de ser outro.** Se for o mesmo, a linha `restart-already-decided` aparece e o witness para de reiniciar (ver a premissa).
4. `gc session list` do witness: o esperado, não medido aqui, é o contador de geração e o `last_woke_at` da sessão avançarem depois da linha de restart. O id de sessão do gc pode continuar o mesmo: quem muda é o `sid` do claude (item 3).

## Medir antes e depois (o aceite da bead)
Antes (17/12 ~10:56, do ledger, preço da API como aproximação): witness = 12,9% do gasto ponderado, 7 sessões, ~440k de contexto por turno, 221 turnos, effort max.

Depois, no **mesmo ledger e com o mesmo comando** que gerou a linha de base (a janela abre depois do primeiro ciclo novo de cada witness, e convém ao menos 24 h):
```bash
python3 packs/town-deltas/assets/bead-token-meter.py harvest
python3 packs/town-deltas/assets/bead-token-meter.py report --from <AAAA-MM-DD> [--json]
```
Comparar, para o papel witness (se o relatório os agrupar sob outro nome, achá-los pelo template `*/gastown.witness`): **contexto por turno** (alvo < 150k), **turnos por sessão**, **participação no gasto ponderado** (era 12,9%; a bead espera ~8-10% do total a menos) e quantas sessões por dia (cada restart é uma sessão nova: o custo de bota entra aqui). Trava do épico: a 1ª aprovação do gate não pode cair abaixo de 80%; witness não escreve código, então o esperado é nenhuma mudança, mas registre o número.

## A premissa que não foi verificada, e a rede embaixo dela
A premissa: **`gc runtime request-restart` começa uma conversa NOVA**. A evidência é de leitura (`docs/runbooks/boot-resume-conversa.md` e `scripts/live-conversation-capture.py`: `restart_requested=true` significa "a fresh conversation was already requested"). Esta sessão (mini 16) não tem `gc config show` nem acesso ao motor, então **não foi medida ao vivo**.

A rede: se o `sid` ainda é o mesmo depois de um restart, o script acha o `verdict=restart` anterior com esse `sid` no log, responde `restart-already-decided` e **para de reiniciar**, em vez de girar a cada 10 minutos sem limpar nada.

**O que essa razão prova, e o que não prova.** A linha do restart é gravada quando o script DECIDE, antes de o pedido de restart rodar. Então `restart-already-decided` diz só «um restart já foi decidido para esta conversa e ela continua aqui». Há duas causas e o log sozinho não separa:
- **(a) o pedido nunca rodou** (`gc` ou Dolt fora do ar e a chamada falhou rápido, o passo foi pulado, o comando não foi digitado): a conversa segue gorda até o `max_session_age` (5 h) trocá-la, e não há nada de errado com o `wake_mode`;
- **(b) o pedido rodou e a conversa não trocou** (por exemplo `wake_mode = resume` no witness): aí sim o Mayor olha o `wake_mode` no `gc config show`.

Para separar: `gc session list` do witness. Contador de geração e `last_woke_at` avançaram depois da linha de restart? Então é (b). Não avançaram? Então é (a).

## O que ficou de fora
- **Validade da trava (a linha de restart expirar depois de N minutos): NÃO feito** (ga-s7n0hge, que escolheu reescrever a razão em vez de expirar). Uma trava que expira faria o witness cuja premissa de fato quebrou (`wake_mode = resume`) reiniciar sem limpar nada a cada N minutos, que é o giro invisível que a guarda existe para impedir. O preço de não expirar é uma conversa a mais por até 5 h quando o pedido nunca rodou: limitado, e agora a razão diz só o que sabe. Reavaliar se o log mostrar `restart-already-decided` em witnesses cujo `gc session list` não avançou.
- **effort max para high nos witnesses: NÃO feito.** Hoje cai em `--effort max` (`city.toml` ~linha 725 deixou os papéis por rig "alone on purpose"). A mudança é `option_defaults = { effort = "high" }` em cada um dos 5 blocos `[[rigs.patches]] agent = "witness"`, mas **só `provider` e `env` têm precedente nesse tipo de bloco**, e uma chave que o motor não aceite ali pode derrubar a recarga do `city.toml` da cidade inteira. Conferir com `gc config show` no mini 64 antes de aplicar. O E8 (`docs/reports/token-por-bead-e8.md`) mediu effort em no máximo 4% do gasto: é a alavanca menor.
- **Enxugar as listas de beads do `recover-orphaned-beads`** (`gc bd list --json --limit=0` despeja o JSON inteiro, com descrições): reduz o crescimento por ciclo e, com isso, o número de reinícios. Mexe nas leituras de órfãos (doutrina de três estados), então é bead própria.
- **deacon e refinery** têm o mesmo gatilho (`formulas/mol-deacon-patrol.toml` ~linhas 92 e 500, `packs/town-deltas/formulas/mol-refinery-patrol.toml` ~linha 131); o do deacon é o mesmo RSS-de-`$$`. O script não depende do papel (só o nome e as variáveis `WITNESS_CTX_*` dizem witness).
