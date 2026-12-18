# Preâmbulo por papel (ga-aijm2v.6, etapa 1)

## Contents

• O problema, medido (25/09, transcritos reais, papel pelo beacon `[gascity] <alias>`) · O que muda
• Sonda, rodada 2 (correção do veredito ga-0g70nl) · Achados que custaram caro (o que NÃO repetir)
• Revisores: `pool-reviewer` com `work_dir` próprio (incidente ga-swnkfm, 26/09; religado em ga-3d1wno)
• Templates remotos: revisores só com `TD_ROLE` (ga-evyp9le.3, 17/12) — o que mudou, como verificar, o que NÃO foi feito (dog remoto, overlay no host, medição no ledger)
• Mayor: `TD_ROLE=mayor` (ga-nx5cqvk.6, 18/12) — o que sai do prompt, o que o corte vale (medido), deploy e o que NÃO foi feito
• Deploy e reversão · Verificar ANTES do deploy (e sempre que mexer nas listas de deny)
• Verificar (depois do deploy) — mesmo script do "antes" · Não feito (achados, cada um vale um bead)

**Estado:** código + testes prontos no branch `feat/ga-aijm2v.6-preambulo-por-papel`; NADA está vivo até o gate mergear e a cidade recarregar.
Em sonda real (`claude -p`, Sonnet, flags reais do pool) o 1º turno cai **≈ -53k (dog), -52k (wa-worker), -52k (ps-worker), -58k (revisor)**
tokens, fora a doutrina (mais -2 a -12k). O revisor era -68k na 1ª versão; caiu 10k quando Monitor/TaskStop/ScheduleWakeup/Skill (que ele USA) deixaram de ser negadas —
ver "Sonda, rodada 2". O número definitivo é o de sessões vivas depois do deploy — comandos na seção "Verificar".

## O problema, medido (25/09, transcritos reais, papel pelo beacon `[gascity] <alias>`)

| papel | sessões (24h) | 1º turno, mediana (tokens) |
|---|---|---|
| dog | 230 | 147.532 |
| wa-worker | 117 | 171.230 |
| gate-reviewer | 158 (776 em 7d) | 130.177 |
| refino-gate-reviewer | 15 | 131.900 |
| auto-refiner | 10 | 92.717 |
| (`claude -p` do auto-response do WA, sem beacon) | 175 | 63.727 |

Decomposição do 1º turno de um **dog** (medida com sondas: uma sessão que só responde "OK", com/sem cada peça):

| peça | tokens | como foi medida |
|---|---|---|
| doutrina (o `gc prime`, 105.953 chars) | **48.674** | sonda SEM tools, com o texto do prime como dado, menos a sonda sem ele. 2,2 chars/token (PT + markup tokeniza mal) |
| schemas de tools (32 tools, 234.555 chars) | ≈ 60.000 | `Artifact` sozinho tem 53.640 chars. O `-p` só manda 24 tools; a sessão viva manda mais |
| CLAUDE.md do Athos + CLAUDE.md do gt + MEMORY.md do Mayor | ≈ 12.000 | 8.521 + 14.869 + 19.030 chars |
| listagem de skills (140) | ≈ 10.000 | 33k chars |
| base (system prompt, hooks, contexto de sessão) | ≈ 13.000 | sonda sem tools = 25,3k, menos ≈ 12,5k de instruções |

Soma ≈ 144k dos 147,5k medidos; o resto são partes vivas que o `-p` não reproduz (lista de agentes, deferred tools, beacon).

Alavancas, cumulativas, sonda Sonnet (baseline = overlay `pool` de hoje = **76.212**): negar tools sem uso **52.368 (-23,8k)** →
+ autoMemory off e excluir CLAUDE.md **41.630 (-10,7k)** → + excluir AGENTS.md e skills off **21.768 (-19,9k)**.

## O que muda

Fonte única: `packs/town-deltas/assets/claude-overlays/pool-roles.json`. `pool-preamble-build.py build` gera um overlay por papel;
o selftest reprova se o commitado divergir.

| papel | overlay | TD_ROLE | sonda (1º turno) | doutrina renderizada |
|---|---|---|---|---|
| dog | `pool-dog` | dog | ≈ 23.215 † | -6,4k chars (esconde 10,3k, devolve 3,9k de carry-over) |
| wa-worker | `pool-wa-worker` | wa-worker | 24.235 | -4,3k (esconde 6,6k, devolve 2,3k) |
| ps-worker | `pool-ps-worker` | ps-worker | 23.937 | -4,3k |
| gate-reviewer, refino-gate-reviewer | `pool-reviewer`, com `work_dir` próprio (ga-3d1wno) — **vivo só depois de reload + prova de spawn** (ver "Revisores" abaixo) | reviewer | ≈ 18.660 † | -27,0k (vale desde já: `TD_ROLE` é env, não overlay) |

† rodada 1 (23.058 e 8.228) + o delta medido na rodada 2 (+157 e +10.432). wa-worker e ps-worker têm overlay idêntico ao da rodada 1.

Ficam como estavam (overlay `pool`, sem `TD_ROLE`): boot, deacon, auto-refiner, context-check-reviewer (sem dado de uso pra decidir), e
Mayor, crews, witness, refinery, polecat — que recebem a doutrina INTEIRA, byte-idêntica à de antes (provado no `gc prime` real).

1. **Tools**: nome BARE em `permissions.deny` REMOVE o schema do contexto (medido; vale sob `--dangerously-skip-permissions`).
   **Regra: uma tool só é negada a um papel se esse papel mediu ZERO chamadas** nos transcritos retidos (~8 dias, 18-26/09, ANTES do overlay), contando `tool_use`
   **por bloco**. Em `common.deny_tools` só vão as com zero em TODOS os papéis medidos (dog 208 sessões, wa-worker 69, gate-reviewer 825, refino-gate-reviewer 38);
   as que algum papel usa (`CronDelete` dog 1, `PushNotification` gate-reviewer 1) são negadas só aos papéis que mediram zero (`deny_tools_extra`).
   (O veredito do gate citou `EnterWorktree`/`ExitWorktree` em uso no dog, 1/2 chamadas: **não se sustenta** — o scanner por bloco e um grep exato do registro `tool_use` em TODOS os transcritos
   retidos, Mayor e crews inclusos, dão 0/0; um grep frouxo por `"name":"EnterWorktree"` também casa schemas de tool citados em sessões do Mayor. Ficam em `common`.) **O revisor USA** Monitor (13 chamadas, 10 sessões — a forma sancionada de esperar uma suíte longa, porque
   `sleep` em foreground é bloqueado), TaskStop (23), ScheduleWakeup (3), Skill (6: `refino` x3 no refino-gate-reviewer; `verification-before-completion` x2 e `browser-control` x1 no
   gate-reviewer), WebFetch/WebSearch/AskUserQuestion/PushNotification (1 cada) e SendMessage (1) — nada disso é negado. Só `Agent`, `ListAgents` e `CronDelete` (0 no revisor) ficam negadas a ele, além do `common`.
   **ps-worker tem 0 sessões nos transcritos (SEM DADO, não "zero uso")**: herda a lista do wa-worker e o `denied-attempts` pós-deploy é o que a valida.
2. **CLAUDE.md**: `claudeMdExcludes` no overlay (projeto). Precisa incluir `AGENTS.md`: ao excluir o CLAUDE.md o Claude Code cai no AGENTS.md (24k chars).
3. **Memória, por papel**: `autoMemoryEnabled` carrega o índice do PROJETO da sessão. Dog e revisores (árvore do HQ) carregam o índice do **Mayor** (19k chars) → `false`, como a bead manda.
   wa-worker/ps-worker carregam o índice do **próprio rig** (WA: 105 linhas, 216 arquivos de lições operacionais) → **mantido** (`true` explícito): é conhecimento de trabalho, custa ~5k tokens
   e cortá-lo arriscaria a taxa do gate. O selftest exige `false` nos papéis do Mayor (`common.mayor_memory_roles`). As sondas de worker desta doc foram com memória off: some ~5k.
4. **Skills**: `skillOverrides` — `off` (exceto a lista `keep`) no dog e no revisor; `name-only` nos workers (mantém o nome, some a descrição: não esconde ferramenta de domínio).
   O revisor mantém `refino` (o refino-gate-reviewer a invoca: é o critério que ele revisa), `browser-control` e `core.gc-*` (o rodapé do prompt manda usá-las); a tool `Skill` volta, com a listagem enxuta.
   Skills de PLUGIN (`superpowers:*`) NÃO respondem a `skillOverrides` em nenhuma grafia testada; só `enabledPlugins:false` (feito só no revisor).
5. **Carry-over (achado do red-team antes de submeter)**: excluir CLAUDE.md/AGENTS.md tira regras que só viviam lá. Auditei 15 sondas de regra contra fragment, prompts dos pools
   e o prime real do dog: **9 sem nenhuma outra entrega** (2 delas são a mesma regra de restart). As relevantes viraram 2 seções guardadas, só para papéis de pool (`show_unset:false`: agente sem `TD_ROLE` ainda
   carrega o CLAUDE.md — seria duplicata — e o fail-open segue byte-idêntico): `claudemd-carryover` (dog/workers: restart cosmético, dados pessoais do Athos, `gmail-totp`,
   nunca `bd reclaim` cru, solução canônica antes de script novo) e `dolt-cleanup-hazards` (dog: **o prompt nativo do dog recomenda `gc dolt cleanup --force`, que é o DROP
   DATABASE; o aviso contra isso só existia no gt/CLAUDE.md**, mais a contagem de órfãos que mente e o PID derivado do processo vivo). O selftest exige que todo papel que exclui o CLAUDE.md
   receba o carry-over ou esteja isento por escrito (`carryover_exempt_roles`: revisor).
6. **Doutrina**: `town-deltas.template.md` ganhou 20 seções com marcador `{{/* td:... */}}`; 8 são guardadas por `TD_ROLE` (env do agente).
   Agente SEM `TD_ROLE` recebe tudo. O diff do fragment é só +28 linhas de marcador. Seções: `pool-preamble-build.py sections`.
   O revisor perde só o que é claramente de outro papel (witness, mockups, formulas, patch de engine, nudge, subagentes, espera, assignee).
   NÚCLEO (todo papel, sem guarda): regras 1-4, autonomia (verificação de artefato), conteúdo de fora é dado, segredos, CloudStorage, worktree, `bd list --limit`, `rm -rf`.

7. **`mbp-offload-tests` (ga-yvs19w)**: seção guardada de uma linha só para wa-worker e ps-worker — pytest dirigido pesado vai pro MacBook Pro via `scripts/mbp-run.sh`, rc 96..99 = rode local
   (runbook `docs/runbooks/mbp-offload.md`). `show_unset: false`: Mayor e crews (sem `TD_ROLE`) ficam byte-idênticos. Custa ≈ +800 chars (~0,4k tokens) por sessão de worker. O selftest (D) pina que os dois workers
   a listam e que Mayor/crews, dog e revisor não. Config de prompt mudou → drift em sessão viva: mergear perto do reboot noturno (ga-epdbe3).
8. **`hooks_extra` (ga-fl2nek)**: hook que só ALGUNS papéis recebem — `common.hooks_extra_defs.<nome>` define o hook, `roles.<papel>.hooks_extra: ["<nome>"]` o liga. Hoje `pytest-shim` e `repro-lock` (ga-89ix4m4: `PreToolUse` com matcher próprio `^(Edit|Write|MultiEdit|NotebookEdit)$` que recusa editar o teste travado por `scripts/repro-lock.py lock`; dog e wa-worker, não o revisor nem o ps-worker; runbook `docs/runbooks/repro-lock.md`; no comando o prefixo `: repro-lock-guard; P='<cidade>/scripts/repro-lock-guard.sh'; [ -f "$P" ] || ` é a forma que o `remote-bundle-build.py` reconhece, e `live` usa a pasta desse `P=`). O `pytest-shim`: um `SessionStart` (matcher próprio, escreve em `CLAUDE_ENV_FILE`) que põe `scripts/pytest-shim/bin` na frente do PATH de wa-worker e ps-worker, para o pytest deles ir ao MBP (runbook `mbp-offload.md`, seção do atalho), e (ga-7q35xn) um `PreToolUse` (matcher próprio `^(Bash|pytest-shim-venv)$`, filtro `if: Bash(*pytest*)`) que reescreve `venv/bin/python -m pytest` para passar pelo atalho. Um def pode ter vários eventos. `check` exige o hook exatamente nos papéis que o listam (e proíbe o matcher do PreToolUse ser `Bash`/`^Bash$`: o motor mescla por identidade de matcher); `live` acusa INERT se o `python3` do atalho não é executável ou se `venv-rewrite-hook.py` não existe.

9. **`hq-selftest-node` (ga-075h15)**: seção guardada de dois parágrafos (o do nó Linux e, desde a ga-vln2py, o do guarda de disco) para dog, wa-worker e ps-worker — bateria `*.selftest.sh` do hq com mais de ~60 s vai ao nó Linux via `scripts/mbp-run.sh --repo hq` (rc 96..99 = rode local; rc ≠ 0 do nó = rode a mesma bateria local antes de chamar de defeito; a ida e volta custa ~1 min, medido). `show_unset: false`: Mayor e crews byte-idênticos; revisor NÃO a recebe aqui — ele a recebe no texto da tarefa (`gate_hq_selftest_rules`, ver `docs/runbooks/mbp-offload.md`, item "Quem manda o hq ao nó"). Classificada em `per_task.never_cut`. Custa ≈ +2,5k chars (~1,2k tokens) por sessão (1,1k do nó + 1,3k do guarda de disco da ga-vln2py) desses três papéis. Config de prompt mudou → drift em sessão viva: mergear perto do reboot noturno (ga-epdbe3).

10. **`tipo-de-bead` (ga-kjmvhud, follow-up da wa-dmdx25; Athos 07/12)**: seção guardada de ~0,9k chars (≈ +400 tokens por sessão) com a regra «tarefa SEM código nasce `bd create -t ops` (religar aparelho, conferir no ar, cadastro, pedido externo; termina sem commit e sem gate); pesquisa = `spike`, decisão = `decision`, contêiner = `epic`; na dúvida, "isto vai gerar diff?"». Motivo: o 🏁 Done do painel separa «com código × sem código» pelo tipo, e `bd create` sem `-t` faz `task` (= com código). Vai a **quem cria bead**: agentes sem `TD_ROLE` (Mayor, crews, refino, witness, deacon...) e dog, wa-worker e ps-worker; o revisor não (byte-idêntico, 42.354 chars). `show_unset` no padrão (true). Classificada em `per_task.never_cut` (relevância não é função do texto da tarefa). **Não foi pelo bloco E12** (`e12-arms.sh`): ele é o TRATAMENTO de um A/B (ga-4q2zo5), só a metade `treated` o recebe e o texto dele é a variável medida. O selftest (A) pina quem a recebe, independente do manifesto, pelo `role_text` (roda no nó Linux, que não tem o motor da metade D) e traz 5 mutantes coerentes (`check` verde) que só o pino reprova. **Fora do repo:** o tipo `ops` precisa estar em `types.custom` de cada rig (`bd -C <rig> config set types.custom "<valor atual>,ops"`; a ga-kjmvhud lista os que faltavam em 07/12); a última linha da seção («O `bd` recusou `-t ops`…») cobre o rig que ainda não o tem e pode sair quando todos tiverem. Os criadores de bead da cidade que usam `--type=task` para coisa sem código (warrant do deacon/witness/`crew-hang-detector.sh`) só devem trocar para `ops` depois disso. Config de prompt mudou → drift em sessão viva: mergear perto do reboot noturno (ga-epdbe3).

## Sonda, rodada 2 (correção do veredito ga-0g70nl)

Mesmo harness para todas as linhas (`claude -p`, Sonnet, `--strict-mcp-config`, diretório descartável, turno "Responda apenas: OK"; overlay = `.claude/settings.json` do papel):

| overlay | 1ª versão (`4f7ac3b0`) | corrigido | delta | por quê |
|---|---|---|---|---|
| dog | 21.152 | 21.309 | +157 | só `CronDelete` volta (o dog a usou 1x) |
| revisor | 6.840 | 17.272 | +10.432 | `Monitor`, `TaskStop`, `ScheduleWakeup`, `Skill` (listagem enxuta), `WebFetch`, `WebSearch`, `AskUserQuestion`, `PushNotification` voltam |
| wa-worker | — | 22.870 | 0 | overlay inalterado |
| ps-worker | — | 22.724 | 0 | overlay inalterado |
| base `pool` (referência) | 46.075 | | | |

⚠️ Este harness mede a base `pool` em **46.075**, não nos 76.212 da rodada 1 (aquele carregava mais contexto), então **compare linhas dentro de uma rodada, nunca valores entre rodadas** —
por isso o † acima soma só o DELTA medido. O corte do dog e do wa-worker (critério ≥ 40k) NÃO depende do revisor; o número que vale é o de sessões vivas (seção "Verificar").
Custo consciente no revisor: as 4 tools de 1 uso cada (`WebFetch`, `WebSearch`, `AskUserQuestion`, `PushNotification`) custam parte desses +10k e têm alternativa (`curl` via Bash, `notify`,
e `AskUserQuestion` num pool sem humano só penduraria a sessão); negá-las é o próximo corte — mas pela regra "zero chamada" elas ficam até o `denied-attempts` pós-deploy dizer que ninguém as usa.

## Achados que custaram caro (o que NÃO repetir)

- **A ferramenta de medição estava CEGA a ~90% das chamadas de tool, e por isso as listas de deny partiram de uma premissa falsa** (veredito do gate ga-0g70nl). O Claude Code grava **um registro JSONL por
  bloco de conteúdo** (thinking / text / tool_use), todos com o **mesmo `message.id`**; a 1ª versão de `scan_session` deduplicava por `message.id` ANTES de contar `tool_use`, então só via o 1º registro de cada
  mensagem (medido por mim nos 1.354 transcritos retidos: o scanner antigo via 3.858 dos 35.781 `tool_use` dos papéis de pool, ~11% — dog 7%, wa-worker 12%, revisores 12%). Resultado: `denied-attempts --strict` dizia "nenhuma tentativa de tool negada" quando havia 49 (gate-reviewer 45, refino-gate-reviewer 4, dog 1),
  e as listas negavam ao revisor Monitor/TaskStop/ScheduleWakeup/Skill por "0 uso" (o que o revisor faz de fato é esperar suíte com Monitor). **Ausência de detecção foi lida como ausência de uso** — a família
  error-vs-empty. Consertado: tokens/turnos seguem por `message.id` (o `usage` se repete em cada registro), `tool_use` conta por id do BLOCO. O selftest agora usa o layout real (3 registros por id) e reprova o código antigo.
  Prova com dado real: o scanner novo contra o manifesto reprovado devolve 49 tentativas e exit 1; contra o manifesto corrigido, exit 0.

- **`.gitignore` ignora `.claude/`**: os overlays novos ficariam FORA do commit e o deploy levaria o `city.toml` apontando pra diretório inexistente. `git add -f`. O selftest agora reprova.
- **`overlay_dir` inexistente é NO-OP SILENCIOSO** no engine: a sessão nasce sem overlay algum — sem o deny de `rm -rf` (ga-q640n), sem RC off (wa-cy6we). O selftest checa que o arquivo existe.
- **A doc do Claude Code (via subagente) errou**: disse que `RemoteTrigger`/`Cron*` não saem por deny. Saem (medido). E sua "receita segura" excluía `**/CLAUDE.md`, o que tiraria o CLAUDE.md DO REPO dos workers do WA.
- **wa-worker e ps-worker não têm o princípio de propulsão** no prompt (0 menções, sem include). Não é regressão (nunca tiveram), mas o núcleo pede. Não adicionei texto sem decisão.
- **O gate varia sozinho**: 1ª tentativa aprovada foi 76-88% em 6 janelas de 48h e **57,6% nas últimas 24h de 25/09, com esta mudança fora do ar**. Confunde o guardrail; a ferramenta mostra o histórico e só alarma abaixo dele.
- **O mount do Google Drive está quebrado** (bead gt-xu3c5): um hook do usuário bloqueou até um comando meu que só CONTINHA o caminho. O carry-over manda ler o Drive pela API (`lib/gdrive_reader.py`), não pelo caminho que o CLAUDE.md original citava.
- `name-only` mantém a skill invocável (medido: o Skill tool devolveu "Launching skill" e o modelo concluiu a tarefa) — por isso é o modo dos workers.
- Um revisor usou `SendMessage` 1 vez (avisou o Mayor de um gate-run órfão): por isso ele FICA para revisores (custa ~2,1k tokens).

## Revisores: `pool-reviewer` com `work_dir` próprio (incidente ga-swnkfm, 26/09; religado em ga-3d1wno)

Os revisores (gate-reviewer, refino-gate-reviewer) **não tinham `work_dir`: rodavam na RAIZ da cidade**. `overlay_dir` faz JSON-merge em `<workdir>/.claude/settings.json`,
e o `<cidade>/.gc/settings.json` — o `--settings` de TODAS as sessões — é derivado desse arquivo (engine: `installClaude` = defaults embutidos + `<cidade>/.claude/settings.json`).
O `pool-reviewer` fiado na raiz virou a config da cidade inteira: `gate-done` OFF (builder não conseguia submeter ao gate), CLAUDE.md do Athos/gt fora, memória off, deny de `Agent`/`EnterWorktree`.
O merge (`internal/overlay/merge.go`) **só adiciona chave**, então reverter o `overlay_dir` não limpou: a sobra voltou (2ª ocorrência) e só saiu limpando os DOIS arquivos à mão.

Estado (ga-3d1wno): cada revisor tem `work_dir` **FIXO e próprio** — `.gc/agents/gate-reviewer` e `.gc/agents/refino-gate-reviewer`, relativos à cidade como `.gc/agents/deacon` — e o overlay `pool-reviewer` fiado
(a sonda mediu ≈ -58k tokens no 1º turno do revisor, ver o topo). O merge do overlay agora cai só no `.claude/settings.json` desses dirs, não na raiz. **Nunca `{{.AgentBase}}` no `work_dir` do revisor:** o engine resolve por SESSÃO,
um diretório por sessão de revisor (~700/semana; o dir de dog já tem 507). Vale só no repo: **fica vivo depois do gate mergear, do reload da config (Mayor agenda) e da prova de spawn real abaixo.** Até lá os revisores seguem no `pool`, na raiz.
O manifesto declara isso (`roles.reviewer.workdir = "own"` diz ONDE roda; `wired_overlay` só existe quando o overlay fiado difere do do papel, ex. `"pool"` enquanto `workdir = "city-root"`) e três coisas enforçam:
1. `pool-preamble-build.selftest.sh` (C/C3): a residência sai da config EFETIVA (`agent.toml` + patches do `city.toml`), nunca do rótulo — agente sem `work_dir`, ou com `work_dir` que resolve pra raiz (`.`, caminho absoluto, `agents/..`), só pode ter o overlay base. O rótulo `workdir` (`own`|`city-root`) é OBRIGATÓRIO em todo papel com overlay ≠ base e é conferido CONTRA a config: ausente, com typo ou em meio-revert reprova (o gate ga-3d1wno r1 mostrou que decidir pelo rótulo deixava o incidente passar com manifesto calado). `own` exige `work_dir` FIXO (sem `{{`). `work_dir` que nenhum arquivo do repo declara (hoje o dog) é um 3º estado — sai como NOTA, e quem cobre é o guard vivo. As mutações partem do estado real e cobrem o incidente verbatim, o rótulo calado e com typo, a raiz escrita de três jeitos, o canal patch do `city.toml`, o meio-revert, o template e o caminho legítimo de desligar.
2. `scripts/overlay-root-leak-guard.py` (+ `.selftest.sh`, order `overlay-root-leak-guard` a cada 10 min): lê `gc config show` E os dois arquivos vivos; vermelho se agente na raiz tem overlay de papel, se dois agentes com overlays diferentes dividem um `work_dir`, ou se raiz/`.gc` já contêm chave de papel. `rc 2` = não consegui saber (nunca "limpo").
3. Um crash do guard sai `rc 2`, não `rc 1`: erro não se passa por achado.

### Prova de spawn real (depois do merge + reload; o teste sintético não pega o que o incidente pegou)

Com o gate ocioso (≤ 1 dos 3 revisores ativos), UM revisor de teste pelo mesmo caminho do dispatcher (`quality-gate-dispatcher.sh`: `session new gate-reviewer --no-attach --json`):
```bash
CITY=/Users/athos/gt/.gascity-gastown-hq; G=$CITY/packs/town-deltas/assets/scripts/overlay-root-leak-guard.py; SHA="${TMPDIR:-/tmp}/ovl-root-before.sha"
gc session list --json | jq -r '.sessions[] | select(.template=="gate-reviewer") | [.session_name,.state,.work_dir] | @tsv'  # 0. o reload pegou? sessões NOVAS: work_dir = $CITY/.gc/agents/gate-reviewer
python3 $G --no-alarm; echo "guard rc=$?"                                    # 1. baseline: 0. Se não for 0 (rc 2 = lock ocupado ou não consegui saber: repita), PARE (raiz já suja: ver ga-swnkfm)
shasum -a 256 $CITY/.claude/settings.json $CITY/.gc/settings.json > "$SHA"
S=$(gc --city $CITY session new gate-reviewer --no-attach --title "prova ga-3d1wno" --json | jq -r .session_name); echo "session=$S"   # 2. sem tarefa: nada o aciona
for i in $(seq 1 60); do st=$(gc --city $CITY session list --json | jq -r --arg s "$S" '.sessions[] | select(.session_name==$s) | .state'); [ "$st" = active ] && [ -s $CITY/.gc/agents/gate-reviewer/.claude/settings.json ] && break; sleep 5; done; echo "state=$st"   # 2b. ESPERE: `--no-attach` volta em state=creating (até ~210s, ga-flfo) e o overlay só cai no work_dir quando o runtime sobe. Sem esta espera 3a/3b passam NO VÁCUO. Se não chegou a active + arquivo: PARE, `gc session kill "$S"`, nada foi provado
jq -e '.permissions.deny | contains(["Agent"])' $CITY/.gc/agents/gate-reviewer/.claude/settings.json  # 3a. true = pool-reviewer caiu NO work_dir novo (o base `pool` dá false)
shasum -a 256 -c "$SHA"; python3 $G --no-alarm; echo "guard rc=$?"           # 3b. 2x OK e rc 0 = a raiz e o .gc/settings.json ficaram byte-idênticos. rc 2 = lock ocupado/desconhecido: REPITA, não é "limpo"
gc session kill "$S"                                                         # 4. mate o revisor de teste
```
Vazou (3b falhou, ou o guard deu rc 1)? Reverta TUDO junto (abaixo) e limpe os dois arquivos da raiz: o merge nunca remove chave (ver o histórico no comentário do Mayor em ga-swnkfm). Nos primeiros 10 min do reload, olhe `gate-rate` e o `session-reconciler-trace`.
A economia medida em sessão viva e a taxa de aprovação do braço novo saem dos mesmos comandos de "Verificar (depois do deploy)" abaixo, com `CUT` = o UTC do 1º revisor spawnado depois do reload.

### Reverter os revisores (TUDO junto — o selftest (C) reprova meio-revert)

`overlay_dir` dos 2 `agent.toml` de volta a `.../claude-overlays/pool`, TIRE o `work_dir` deles e, no manifesto, `roles.reviewer.workdir = "city-root"` + `wired_overlay = "pool"` (+ `_wired_overlay_why` com o porquê). Sem o `work_dir` o revisor volta pra raiz, onde só o overlay base é seguro.

## Templates remotos: revisores só com `TD_ROLE` (ga-evyp9le.3, 17/12)

**Estado:** código + testes no branch da bead; nada vale até o gate mergear e a cidade recarregar a config. Revisor remoto é sessão efêmera (`wake_mode = "fresh"`): o corte vale a partir do spawn seguinte.

**O problema.** O ledger do `bead-token-meter` (17/12) mostrou 118-136k tokens de cache escritos por sessão de revisor/dog antes de trabalhar, contra os 53k (revisor) e 74k (dog) do E8 de 01/10. As sessões remotas (Hetzner, MBP, mini 16) rodam num host cujo provider ignora `overlay_dir`, `work_dir` e `env` (`runbooks/gc-session-ssh.md`, «O que o `start` NÃO faz»), então não têm overlay de papel — e até aqui também não tinham `TD_ROLE`. Mas a doutrina é renderizada pelo `gc prime` do lado da CIDADE (o `gc prime --hook` do host é o atalho para o mini 64), e lá o `env` do `agent.toml` chega ao template: é o que o selftest (D) prova com o motor real, num agente de `agents/<nome>/agent.toml`. Medido offline (`pool-preamble-build.py sections`, o mesmo número que o gate vê): o `gate-reviewer-remote*` recebia **97.897 chars** de doutrina; o `gate-reviewer` local, com `TD_ROLE=reviewer`, **43.027**.

**O que mudou.** Os 3 revisores remotos ganharam `env = { TD_ROLE = "reviewer" }` no `agent.toml` e entraram no manifesto em `roles.reviewer.td_role_only_agents` — lista separada de `agents` de propósito: eles NÃO têm overlay nem `work_dir` que o host leia, então a fiação de overlay (selftest C) não se aplica a eles; só o `TD_ROLE`.

| agente | antes (sem `TD_ROLE`) | depois | corte |
|---|---|---|---|
| `gate-reviewer-remote` (Hetzner), `-mbp`, `-mini16` | 97.897 chars | 43.027 chars | 54.870 chars ≈ 24.940 tokens |

Tokens = chars ÷ 2,2 (a razão medida na seção "O problema, medido": PT + markup tokeniza mal) — **estimativa**; o número que vale é o do 1º turno em sessão viva. A conta de custo é de contexto, não de uma vez só: esses ≈ 25k tokens saem da escrita de cache do 1º turno (2× o preço de entrada) e de TODA leitura de cache dos turnos seguintes (0,1×, ≈ 32 turnos por sessão de revisor no E8).

**O que NÃO muda:** o revisor continua recebendo o mesmo conjunto do revisor local (as 17 seções que o manifesto lista, incluindo o núcleo inteiro); `e12-crew-doctrine.sh check` segue `current (18 targets)` e o E12 não é tocado (o revisor não recebe a seção E12 e o prompt dele não cita `gate-done`). Overlay, tools, skills e CLAUDE.md do revisor remoto não mudam (ver "Não feito").

**Proteções (selftest `pool-preamble-build.selftest.sh`):** (B) a forma do campo — lista de nomes, sem repetir um agente que já tem overlay nem pôr o mesmo remoto em dois papéis; (C) o `agent.toml` de cada remoto tem o `TD_ROLE` do papel (3º estado: `agent.toml` que não abre é erro dito, não "sem TD_ROLE"), e **toda** pasta `agents/*reviewer-remote*/` do disco tem de estar no manifesto — o template de revisor remoto novo, copiado de um velho, nasce sem `TD_ROLE` e receberia a doutrina inteira em silêncio. `reset_hq` do C3 agora recomeça de `agents/` limpo (um caso que cria pasta de agente não vaza para o seguinte).

**Verificar depois do deploy** (no mini 64, motor real; o selftest (D) e este passo só rodam onde o `gc` é o de verdade):
```bash
gc prime --strict gate-reviewer-remote-mini16 | wc -c        # depois do deploy
# a MESMA linha com a linha `env` apagada do agent.toml (cópia descartável) dá + 54.870 chars: é a diferença esperada, exata
```
O número de sessão viva e o A/B no ledger: `CUT` = UTC do 1º revisor remoto spawnado depois do reload; `bead-token-meter.py report --from <dia do CUT>`, papel `gate-reviewer` (junta locais e remotos; o alias `gate-reviewer-remote-…` os separa) e, onde os transcritos estão (no 16/MBP/Hetzner, não no mini 64), `pool-preamble-measure.py first-turn --since-hours 72 --cutover $CUT`. Guardrail: `gate-rate` (1ª tentativa aprovada ≥ 80%) — se alarmar, reverta e só depois investigue o regime do gate (ver "Achados que custaram caro").

**Reverter:** apague a linha `env` dos 3 `agent.toml` E a lista `td_role_only_agents` do manifesto, JUNTOS, e a regra «todo `*reviewer-remote*` está no manifesto» do selftest (C) — um dos três sozinho reprova, de propósito: voltar a dar a doutrina inteira ao revisor remoto tem de ser decisão consciente.

**Não feito (achados, cada um vale um bead):**
- **Dog remoto (`dog-remote`, `dog-remote-mini16`) fica com a doutrina inteira (97.897 chars).** Dar-lhe `TD_ROLE=dog` cortaria 18.533 chars (≈ 8.400 tokens), mas (a) o bloco E12 do prompt deles é um *marked region* próprio (dois dos 18 alvos do `e12-crew-doctrine.sh`) e a seção E12 do fragment é entregue ao papel `dog`: com os dois, o texto do tratamento sairia DUAS vezes — a região tem de sair dos 2 prompts, e o gerador (`EXTRA` e a regra de cobertura, que hoje só lê os patches do `city.toml`) e o `(18 targets)` do selftest `e12-builder-coverage` mudam juntos; (b) o papel `dog` traz seções que um dog remoto não usa ou já tem de outra fonte — `hq-selftest-node` 6.404, `claudemd-carryover` 2.310 (compensa um CLAUDE.md que o remoto NÃO exclui) e `dolt-cleanup-hazards` 1.566: 10.280 chars —, então o corte certo é um papel «remoto» próprio, não o `dog` do mini 64. Não fiz por tocar o A/B E12 e por o motor `gc prime --strict` (que roda os selftests do E12) não existir no 16.
- **O overlay de papel nunca chega à sessão remota (o maior corte, ≈ 50k tokens por sessão).** Medido na própria sessão de um dog do 16: o worktree tem `.claude/commands` e `.claude/skills` do repo e **nenhum `.claude/settings.json`**; as tools de `common.deny_tools` (`Artifact`, `Workflow`, `EnterPlanMode`, `RemoteTrigger`, ...) estão carregadas com schema inteiro, a listagem completa de skills está no prompt e o `AGENTS.md` do repo entra no contexto. No código: `gc-session-ssh start` não copia `role/<papel>/.claude/settings.json` do bundle para o worktree (só `city/settings.json` vai por `--settings`, e é um por host), e não vi o papel chegar ao `wt-add` (`node-remote-git.sh`/`hetzner-remote-git.sh`: nenhuma referência a `role/` nem a `settings.local.json`). A sonda de 25/09 deu −23,8k (tools) −10,7k (CLAUDE.md/memória) −19,9k (AGENTS.md/skills) para o dog e −58k para o revisor. Caminho: o `start` do provider escrever, depois do `wt-add`, o `.claude/settings.local.json` do worktree a partir do papel do nome da sessão (selftest do provider + `install --apply` no 16 são do Mayor).
- **O medidor não enxerga o dog remoto como `dog`.** `ROLE_RES` (em `bead-token-meter.py` e `pool-preamble-measure.py`) só conhece `^gastown\.dog-\d+`; `dog-remote-mini16-1` e `dog-remote-<cauda da bead>` caem em `other:<alias>`, uma «classe» por sessão. O revisor remoto cai em `gate-reviewer` (`^gate-reviewer`), junto com o local. Para medir o boot do dog remoto antes/depois, agrupe por prefixo `other:dog-remote`; mudar `ROLE_RES` altera as séries históricas do E8, então é decisão à parte.
- **`e12-crew-doctrine.sh coverage` reprova no HEAD por `agents/batista-ma/prompt.template.md`** (cita `gate-done`, tem o marcador E12, mas não está em `E12_EXTRA_AGENTS`). Reproduzido em `4dc8cca9e` (06/12) e em `origin/main` de 17/12, sem relação com esta mudança (os conjuntos de falha dos selftests do E12 são idênticos com e sem ela). O passo 2d do gate roda `coverage` para qualquer diff em `pool-roles.json`, `city.toml`, fragment ou prompt de agente: se o gate vivo não o pegou nos merges de 10-15/12, é porque o kill-switch `.gc/e12-coverage-gate.off` está ligado ou ele roda onde o resultado difere — vale o Mayor conferir.

## Mayor: `TD_ROLE=mayor` (ga-nx5cqvk.6, 18/12)

**Estado:** código + testes no branch `feat/ga-nx5cqvk.6-mayor-contexto-enxuto`; NADA está vivo até o gate mergear, a cidade recarregar e o Mayor reiniciar. Épico ga-nx5cqvk (Athos 18/12: «Mayor enxuga o próprio contexto»).

**O problema.** O Mayor não tinha `TD_ROLE` e recebia a doutrina inteira, inclusive o texto de OUTROS papéis. Ledger do `bead-token-meter` (07-18/12, 12 dias): ~650 turnos/dia, cache-read mediana 152 M tokens/dia, contexto médio 160-570 k por turno; o 1º turno de uma conversa nova é ~127 k (transcrito 1c16e3f8, 02/12). Cada char fixo é relido a cada turno.

**O que muda.** Papel `mayor` no manifesto, só `TD_ROLE` (`managed_overlay: false`: o overlay do Mayor é o `longlived`, feito à mão; sem deny de tool, sem corte de CLAUDE.md/skills). Fiação: `env = { TD_ROLE = "mayor" }` no patch `gastown.mayor` do `city.toml` (agente do pack builtin, sem `agents/<nome>/`). Crews seguem SEM `TD_ROLE` (ga-yvs19w).

| seção | chars | Mayor |
|---|---|---|
| witness-startup | 19.463 | sai (só witness) |
| engine-window-patch | 11.193 | sai; ponteiro de 1 linha na seção nova |
| mockup-s3 | 7.318 | sai |
| patrol-bootstrap | 2.664 | sai (refinery/deacon) |
| assignee-when-building | 1.958 | sai |
| graph-v2-formulas | 1.686 | sai |
| nudge-permission-dialog, research-only-channels, next-action-mayor-waiting, tipo-de-bead, ram-heavy-hetzner | 11,9 mil | **fica** (o Mayor usa) |
| mayor-contexto-enxuto (nova) | 1.348 | entra: leitura enxuta + ponteiro da janela do motor |

**O que vale (medido).** Render real do motor (`gc prime --strict`, selftest D): sem `TD_ROLE` 97.600 chars → mayor 55.586 (**-42.014, -43%**) ≈ **-19 mil tokens por turno** (2,2 chars/token, como no resto deste doc). Vezes ~650 turnos/dia ≈ 12 M tokens de cache-read/dia ≈ **8% da mediana diária do Mayor**. É o corte seguro, não o grande: o contexto cresce com a conversa (160-570 k), e isso o corte de doutrina não toca (ver «Não feito»). O número definitivo é o do ledger 24 h depois do deploy (1º turno e pós-compactação do Mayor).

**Provas.** `pool-preamble-build.selftest.sh` (99 ok): render real == referência do motor para o papel novo, pinos independentes do manifesto (witness e engine-window NÃO chegam ao Mayor; a seção nova SÓ a ele; next-action-mayor-waiting chega), 9 controles negativos novos (Mayor perde o TD_ROLE, papel errado, nome com typo, `managed_overlay` como texto, campo que só o gerador lê, overlay inexistente, isenção do carry-over removida).

**`overlay` ausente ou torto (ga-hdnokhw, RARO que o gate deixou nesta fatia).** Apagar `roles.<papel>.overlay` do manifesto (ou pôr número/null nele) fazia o script estourar KeyError/TypeError — com traceback, que abortava o `check` no meio e escondia os outros achados. Não era só o Mayor: `live` e `build` quebravam igual para papel gerenciado (os dois pulam o `managed_overlay: false`, então o gatilho citado pelo revisor só pegava o `check`). Agora `overlay_path` devolve `None` e cada chamador DIZ o erro: `check` — uma linha `✗` por papel (gerenciado ou não; o Mayor ainda tem os campos ignorados conferidos); `live` — `NOT-GUARDED <papel>` e rc 1; `build` — não gera nada para o papel, diz o erro e sai 1. O papel é pulado e os demais seguem. Prova: `pool-preamble-build-ga-hdnokhw.repro.selftest.py` (travada pelo repro-lock; `check` em todo papel do manifesto × `overlay` ausente/5/null, `live` e `build` nos papéis gerenciados × ausente/null: 31 dos 33 casos reprovavam no código de antes, os outros 2 são controles) e 10 controles novos no `pool-preamble-build.selftest.sh` (o achado seguinte do mesmo papel e o de outros papéis continuam saindo, texto vazio, forma de `live` e `build`). A seção D do selftest (`gc prime --strict`) exige o `gc` de verdade e não roda no nó do mini 16: lá medi 108 ok e só ela falhando, como já falhava antes.

**Deploy.** O `env` muda a config do Mayor; ele (wake_mode=resume) deve reiniciar UMA vez e voltar na mesma conversa — aplique num reinício planejado (antes do reboot noturno). Antes: `gc prime gastown.mayor | wc -c` (~133 mil). Depois do reload: ~91 mil e `gc prime gastown.mayor | grep -c 'Contexto enxuto do Mayor'` = 1, `... | grep -c 'WITNESS: o Startup Protocol'` = 0. Reverter: apague a linha `env` do patch (sem `TD_ROLE` a doutrina volta inteira, byte-idêntica).

**Não feito (bead ga-nx5cqvk.7).** (1) Janela de compactação do Mayor (900 k, decisão do Athos 31/08 em ga-ymrx1, quando a base era ~260 k): a base hoje é ~105-130 k, então uma janela menor já não entra em loop, mas muda o comportamento do Mayor que o Athos usa — medir 24 h depois e levar a ele em múltipla escolha. (2) Handoff por ciclo. (3) Schemas de tool (~60 k tokens) e skills (~10 k) do Mayor: só o que ele mediu zero uso. (4) Crews: não mexe.

## Deploy e reversão

- Config mudou (`overlay_dir` + `env`) → o reconciler pode ver drift em sessões de pool vivas. Sessões `wake_mode=fresh` com trabalho atribuído e revisor com veredito pendente têm isenção; ainda assim, **Mayor agenda o reload** e olha o `session-reconciler-trace` nos primeiros 10 min. Pool é efêmero: o corte vale a partir do spawn seguinte.
- Reverter UM papel: no `city.toml` (dog/wa-worker/ps-worker) volte `overlay_dir` para `.../claude-overlays/pool` e apague a linha `env`. Sem `TD_ROLE` a doutrina volta inteira. Os revisores têm receita própria (seção "Reverter os revisores"): mexer só no `overlay_dir` deles reprova o selftest.
- Mudar algo: edite `pool-roles.json` → `python3 packs/town-deltas/assets/pool-preamble-build.py build` → `git add -f` se overlay novo → `pool-preamble-build.selftest.sh`.
  Skill nova aparece na listagem inteira até ser classificada (fail-open): `pool-preamble-build.py new-skills` lista as não classificadas.

## Verificar ANTES do deploy (e sempre que mexer nas listas de deny)

```bash
A=packs/town-deltas/assets/pool-preamble-measure.py
python3 $A denied-attempts --since-hours 240 --strict   # SEM --cutover: os transcritos são de ANTES do overlay = a demanda real. Tem que sair 0.
```
Papel do manifesto sem nenhuma sessão na amostra aparece como **SEM DADO** (hoje: ps-worker) — não como "sem tentativas". Transcrito apagado no meio da varredura é descartado e CONTADO.

## Verificar (depois do deploy) — mesmo script do "antes"

```bash
CUT=<UTC do 1º spawn depois do reload, ex. 2026-09-26T14:00:00Z>
A=packs/town-deltas/assets/pool-preamble-measure.py
python3 $A first-turn      --since-hours 72 --cutover $CUT          # dog e wa-worker: queda >= 40k tokens?
python3 $A denied-attempts --since-hours 72 --cutover $CUT --strict # alguém tentou tool que negamos? (sai 1)
python3 $A gate-rate       --cutover $CUT --window-hours 48         # guardrail: 1ª tentativa aprovada (vê o histórico!)
```
Se `gate-rate` alarmar: reverta a seção/overlay que explica (ver "Reverter") — mas só depois de descartar o regime ruim do gate de 25/09.

## Não feito (achados, cada um vale um bead)

- **O prompt nativo do dog repete o mesmo one-liner de `work_query` ~5x** (~23k chars ≈ 10k tokens): Startup 1a/1b/1c + tabela de comandos. Vive no pack `maintenance`/gastown embutido → override de `prompt_template` ou patch de engine (janela do Mayor).
- boot/deacon/auto-refiner/context-check-reviewer ainda no `pool` (auto-refiner precisa da skill `refino`).
- wa-worker carrega ~68k chars de CLAUDE.md do rig WA (≈19k tokens) que este corte não toca — é do rig.
- `claude -p` do auto-response do WA (`lib/auto_response`): 128 sessões/dia × 64k tokens, 110k chars de CLAUDE.md. Fora do escopo (é aplicação, não pool) — candidato a `--setting-sources`/`claudeMdExcludes`.
- `AskUserQuestion` em pool sem humano pendura a sessão; 1 uso em ~8 dias (um revisor). Custa ~1,8k tokens; fica por ora — junto com `WebFetch`/`WebSearch`/`PushNotification` no revisor (ver "Sonda, rodada 2").
