## Contents
- Resposta curta
- O que foi medido (12/12, 19:50-20:10 BRT)
- O ciclo não deu um degrau às 13Z
- Dose-resposta: ciclo × revisores/refinadores vivos
- O que foi descartado
- Alavancas (nada aplicado)
- Como reproduzir

## Resposta curta
ga-0o4myu8 (peso 2 de ga-iup6ppx). A latência 3× por operação **não vem de um código novo nem do engine**: é fome de CPU por criação de processos. O mini cria ~400 processos/s (o contador de PID andou 4232 em ~10 s), com load 113-125, ~30% user, ~30% sys, ~40% ocioso, e cada `bd`/`gc`/`tmux` do ciclo espera na fila do escalonador. A mesma saturação já estava medida em 11/11 (ga-qg1dw5z.4: ~246 processos/s, 47% sys). O ciclo acompanha quantas sessões claude de revisor/refinador estão vivas (≤11 procs → 158 s; ≥16 → 380-435 s). Não há patch de engine a preparar e nenhum script isolado explica o fator 3×; o critério (ciclo médio ≤ 200 s) só se cumpre com menos sessões concorrentes ou menos forks por sessão (alavancas abaixo, nada aplicado).

## O que foi medido (12/12, 19:50-20:10 BRT)
- `gc version`: 3-9,9 s de relógio para ~0,5 s de CPU (user 0,2 + sys 0,35); `bd --version` 0,9 s; `git --version` 0,25-0,63 s; `/usr/bin/true` 0,16-0,34 s. A fatia do nice 15 do dog entra nisto; o supervisor (nice 0) sofre a mesma fila (`gc session list` = 69 s no relato do bead).
- Não é disco: `/usr/bin/time -l` → 1132 faltas de página, 0 operações de leitura de bloco, 2340-3128 trocas de contexto involuntárias.
- Não é o escalonador do Go: `GOMAXPROCS=1/2/4/10` dá o mesmo tempo (4-8 s).
- Não é carga de cidade/pack: com `GC_CITY*` removidas continua ~4 s.
- Fases do `gc version` (`GODEBUG=inittrace=1`): runtime até 0,26 s, inits prontos em ~0,7-1,1 s, primeiro aviso de pack em ~1,2-1,4 s, saída em 7,7-8,9 s. Os ~6,5 s finais são código de usuário (cobra) que quase não é escalonado (amostra: thread principal em `mallocgc`, não bloqueada).
- Sistema: 845-897 processos, 41-44 rodando, ~5300 threads; compressor de memória parado (0 compressões, ~2,5 mil descompressões/5 s); ~354 mil faltas/s, coerente com fork/exec contínuo.
- Origem dos nascimentos (amostrador libproc 30 ms, 30 s, 3045 nascimentos vistos; subestima): tmux 660 · flow-ledger-collector.sh 261 · hetzner-mirror.sh 247 · selftest do pilot-dispatcher 197 · lifecycle-correctness-auditor 169 · story-delivery 146 · context-check-dispatcher 127 · painel_visibilidade.py 111 · quality-gate-dispatcher 105. Cauda longa: nenhum dono passa de ~9% (exceto os filhos do tmux, 22%).
- Filhos diretos do tmux (25 s): `crew-status.sh` de **uma** crew 103 (≈19 forks por volta da barra, 5 s), `~/.claude/statusline.sh` 50, hooks `fuse-avoidance.sh` 9, mais as próprias sessões claude novas. Cada sessão viva soma forks de barra e de hook.

## O ciclo não deu um degrau às 13Z
Média de `cycle.finish` por hora UTC (BRT = UTC-3), 08-12/12: lento é a regra (250-500 s na maior parte das horas); as janelas rápidas são exceção (12/09 06-09Z, 12/12 04-12Z = 01:00-09:00 BRT, ciclo 119-215 s). O "salto às 13Z" é a volta da janela rápida para o regime normal (10:00 BRT, com o Athos e os agentes em atividade), não uma regressão que começou ali. Tabela completa: saída de `cycle-vs-procs.py`.

## Dose-resposta: ciclo × revisores/refinadores vivos
`n_reviewer_procs` (amostrador de utilização, processos `claude.*gate-reviewer`) por hora × ciclo médio da mesma hora, 120 horas desde 26/09:

| procs | horas | ciclo médio |
|---|---|---|
| 8-11 | 6 | 158 s |
| 12-15 | 16 | 319 s |
| 16-19 | 63 | 378 s |
| 20-23 | 29 | 435 s |
| 24-27 | 6 | 388 s |

Correlação r = 0,35 (refino: 0,38; `dolt_cpu`: 0,03). Na janela rápida de 12/12 os procs eram 9-13 (revisor) e 9-13 (refino); nas lentas, 16-22. É correlação de médias horárias, confundida com o horário (volume de trabalho dos agentes): indica a direção, não prova a causa. Tetos hoje: `gate-reviewer` 8 (Mayor 07/12 23:5x, 6→8 "modo foco", com a nota "volta a 6 quando o foco desligar"), `refino-gate-reviewer` 3, `auto-refiner` 3.

## O que foi descartado
- `dolt` (38% de um núcleo em 1 amostra; r = 0,03 com o ciclo), `demand_dashboard.py` (31% na `top`, mas a amostra de 3 s mostra a thread parada em semáforo/poll), compressor de memória, E/S de disco, escalonador do Go, carga de cidade/pack.
- Peso 1 (sonda ssh de 25 s no nó Hetzner caído) é outro conserto (`fix/ga-iup6ppx-ssh-down-probe`).

## Alavancas (nada aplicado)
1. Reduzir a concorrência de claude: `gate-reviewer` de volta a 6 (nota do próprio Mayor) e/ou `auto-refiner`/`refino-gate-reviewer` a 2. Troca vazão do gate por latência do ciclo: **decisão do Mayor**. Teste que prova ou refuta: baixar os tetos por ~2 h e comparar o ciclo médio com a tabela acima.
2. Admissão adaptativa: o dispatcher só sobe mais um revisor/refinador se o último `cycle.finish` < ~200 s (freio por saturação em vez de teto fixo).
3. Menos forks por sessão: `crew-status.sh` faz ~19 forks por volta (date, awk, cut×2, git×2, tmux×2, sed, head, stat, cat, iconv, wc…); `~/.claude/statusline.sh` e `fuse-avoidance.sh` (fora do repo) idem. Medir antes: contar forks por volta com `births2`-style sampler.
4. Não rodar selftests/pytest no mini em horário comercial (o selftest do pilot-dispatcher sozinho deu 197 nascimentos em 30 s); o trabalho de código já está majoritariamente no nó (ga-qg1dw5z.4).

## Como reproduzir
```
python3 -I docs/research/ga-0o4myu8-latencia-por-operacao/cycle-vs-procs.py "$GC_CITY_PATH"
```
Limites: o amostrador de nascimentos foi um poller de 30 ms (cada passada leva ~180 ms sob esta carga) e subconta; as medições de `gc version` rodaram em nice 15; correlação por hora não é experimento.
