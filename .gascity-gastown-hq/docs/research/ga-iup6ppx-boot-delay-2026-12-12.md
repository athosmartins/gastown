## Contents
- Estado em uma linha
- Onde o tempo vai (medido)
- O que este conserto muda
- O que continua aberto
- Como medir de novo

## Estado em uma linha

O revisor do gate demora entre o spawn e o processo porque **a sessão só abre dentro do ciclo do reconciliador do supervisor**, e esse ciclo foi de ~150 s para 400-650 s (mesma carga de trabalho). Dois pesos, medidos: (1) o nó Hetzner intermitentemente fora, que o provider de sessões esperava por 25 s por pergunta, em série dentro do ciclo — **consertado neste ramo**; (2) latência por operação ~3× maior em todas as fases, com o mini a load 70-146 — **não consertado, ver "O que continua aberto"**.

## Onde o tempo vai (medido)

Atraso spawn → `POOL-ACCT SET` do revisor (dispatcher local-3h × `claude-pool-account.log` UTC), mediana por janela UTC de 12/12:

| janela | n | mediana | máx |
|---|---|---|---|
| 07-11Z | 16 | 183 s | 282 s |
| 11-14Z | 8 | 157 s | 517 s |
| 14-16Z | 11 | 559 s | 666 s |
| 16-18Z | 9 | 507 s | 790 s |
| 18-20Z | 26 | 267 s | 729 s |

Ciclo do reconciliador (`cycle.finish` em `.gc/runtime/session-reconciler-trace/`), média por hora UTC: 06-12Z 119-207 s; 13Z 396; 14Z 410; 15Z 492; 16Z 466; 17Z 481; 18Z 272; 19Z 360. Uma sessão nova espera o resto do ciclo em curso e depois chega até `start_execution` no ciclo seguinte (≈ 1,1 × ciclo): 160 s de ciclo → ~180 s de espera, 450 s → ~500 s. Bate com a tabela acima.

A carga de trabalho do ciclo não mudou (103-112 beads, 47-60 sessões desejadas por ciclo, nas 24 h). Cada fase ficou 2-5× mais lenta, por igual: `bead_reconcile_tick` 38 → 161 s, `demand_snapshot.load` 37 → 90, `forward_pass` 17 → 86, `awake_set` 18 → 51, `desired_state.build` 24 → 54 (duas vezes por ciclo), `start_execution` 2,4 → 15,7. Sondas avulsas às 16:47 local: `gc session list` 69 s; `gc version` 2,2 s de relógio para 0,5 s de CPU; `bd list` 0,45 s; `tmux -V` 0,01 s; load 70-103, CPU 44% ociosa, 30% de sistema.

Nó Hetzner (`.gc/runtime/session-ssh/hetzner/session-ssh.log`): perguntas reais que falharam por 25 s, por hora UTC: 13Z 12, 15Z 15, 17Z 41, 19Z 69 (mais as respondidas pelo fato guardado, que são baratas). O ciclo das 19:45-19:56Z levou 656 s e teve 26 falhas reais (≈ 650 s). Em 305 ciclos do dia a correlação duração × falhas reais é 0,41; ciclos com ≥ 1 falha real média 371 s, sem falha 215 s; só entre 13Z e 19Z, 453 s contra 373 s. **O nó explica parte; sem falha de nó o ciclo da tarde ainda é ~2,5× o da manhã.** O fato "host fora" vale 30 s e a cada janela UMA pergunta real voltava ao nó esperando o `timeout` inteiro; `peek` e `process-alive` nem liam o fato (o supervisor foi flagrado em `gc-session-ssh peek` de 12-25 s, um atrás do outro).

Efeito no gate: runs TIMED OUT (únicos, hora local) 11h 2, 12h 1, 13h 4, 14h 2, 15h 0, 16h 0; concluídas 15h 13, 16h 9.

## O que este conserto muda

`scripts/gc-session-ssh` (provider `exec:` do nó):
- `down_probe_timeout` (padrão 10 s, 0 desliga, máx 120, nunca passa do `timeout`): a pergunta que RE-TESTA um host que falhou há menos de 5 min usa esse prazo curto em vez dos 25 s. Primeiro contato e host fora há mais de 5 min seguem como antes. Falha renova o fato, resposta boa o apaga.
- `peek` e `process-alive` seguem as regras do `list-running`: erro rápido com o fato fresco, o ssh sem resposta o grava, a resposta boa o apaga; erro do host (sessão que não existe, tmux sem acesso) nunca vira fato.
- Efeito esperado com o nó fora (pelo desenho, ainda NÃO medido no ar): o bloqueio por janela cai de ~25 s para ≤ 10 s. Não muda o que acontece com o nó de pé. Medir depois do deploy: ciclos com falha real de nó devem aproximar-se dos sem falha.

Testes: `scripts/gc-session-ssh.down-probe.selftest.sh` (reprodução travada em commit próprio, 19 casos reprovavam antes) e `scripts/gc-session-ssh.down-probe.mutants.sh` (16 mutantes, todos devem morrer).

## O que continua aberto

1. **Latência por operação no mini (peso 2) — ga-0o4myu8.** Não achei a causa nesta passada: workload constante, sem pressão de memória (`memory_pressure` 47% livre), disco ocioso, 44% de CPU ociosa. Pistas: tempo de sistema alto (30%) com processos de vida curta aos montes (95 python, 54 bash, 51 sh) e varreduras de árvore de arquivos (`find … -path */.claude/skills` em `whatsapp_automation/crew`, `lint_daemon_deps.py`, `mutate_*.py`) disparadas por crews no mesmo horário. Um `sample` do supervisor não atribui goroutines; precisa de traço do engine (`GODEBUG`/pprof) ou bisseção de cargas.
2. **Dispatcher do gate — ga-hmagfdk.** `session_is_booting` só reconhece `creating`; a sessão fica em `start-pending`, `RECONVENE_GRACE_SECS=360` é menor que os 500-790 s de boot e o dispatcher a tira da conta de vagas ("Drained … state=start-pending age=6m-9m"), então abre um substituto enquanto a antiga ainda vai subir — mais starts na fila já lenta. E o orçamento ancora em `task-sent`, não no processo do revisor: um boot de 790 s gasta 26% dos 3000 s. (`anchor=created+0s` só apareceu em run sem revisor nomeado, `sid-empty`, 14:33.)
3. **Pilot node-first (ga-l5rikzn)** põe bead P0 no alias do nó (`dog-remote-2`) mesmo com o nó fora: este próprio ga-iup6ppx ficou 17:52 → 18:44Z parado e foi recolhido como "queue starvation".
4. O `session-ssh.log` do Hetzner está em 18 MB, 80% linhas "fato guardado" de `is-running`; `main` só poupa o log para `FailCached` (list-running).

## Como medir de novo

- Atraso de boot: pares "Verdict bead … assigned to gate-reviewer-adhoc-X" (`.gc/logs/quality-gate-dispatcher.log`, hora local) × "POOL-ACCT SET … agent=gate-reviewer-adhoc-X" (`.gc/logs/claude-pool-account.log`, UTC).
- Ciclo: registros `site_code=cycle.finish` (campo `duration_ms`) nos segmentos de `.gc/runtime/session-reconciler-trace/segments/AAAA/MM/DD/`; fases: `desired_state.build`, `demand_snapshot.load`, `session_reconcile.{awake_set,forward_pass,start_execution}`.
- Nó: linhas `FALHOU` sem "este ssh nem foi tentado" em `session-ssh.log` = perguntas reais que pagaram o prazo.
