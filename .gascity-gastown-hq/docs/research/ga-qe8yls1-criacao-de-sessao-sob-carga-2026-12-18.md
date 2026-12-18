# ga-qe8yls1 — criação de sessão sob carga: onde vão os ~40-50 s

## Contents

- Estado em uma linha
- Carimbos usados
- Resultado: primeira partida depois da troca do engine
- Para onde vai o tempo (anatomia de um tick)
- O "~3 min" da ga-cteherb não se reproduz
- Cauda ≥ 120 s
- Verificação ao vivo, com carga registrada
- Alavancas não aplicadas
- Como medir de novo (4 armadilhas)

## Estado em uma linha

Com o engine `engwin1216a` (faixa rápida + tick sem reload/ordens), uma sessão nova fica pronta em **mediana 39-86 s por template** (p90 61-292 s) com o mini a load 144-250, mas a barra da bead (**10 seguidas < 2 min com load ≥ 80**) **NÃO foi cumprida na medida ao vivo com load registrado**: de 12 criações, 7 seguidas levaram 44-93 s (load1 135-219), depois 4 seguidas levaram 122-138 s (load1 177-203); a maior sequência foi 7. O tempo é espera pelo tick (leituras bd/Dolt em série, mais lentas quanto maior o load) e a faixa rápida não iniciou nenhuma das 12. Nenhum corte foi aplicado; as candidatas estão em "Alavancas".

## Carimbos usados

Tudo vem do bead da sessão (`gc:session`) e do tmux; nenhum número é estimado.

| carimbo | de onde | o que marca |
|---|---|---|
| T0 | `created_at` do bead da sessão | a sessão passa a existir (para pool: decisão `reconciler.pool.min_fill` no tick) |
| T1 | `metadata.last_woke_at` | o tick executa a partida (`awake_set` termina) |
| T2 | `#{session_created}` do tmux | o tmux existe (termina `start_execution`) |
| T3 | `metadata.creation_complete_at` | `post_start_observe` acabou; o `claude` já está de pé |

Caso medido do início ao fim, esta própria sessão (`dog-gala09b12`): T0 14:17:12Z, T1 14:17:49Z, T2 14:17:54Z, T3 14:18:02Z, primeiro prompt 14:18:00Z. Criação→tmux 42 s; tmux→pronto 8 s; total 50 s.

## Resultado: primeira partida depois da troca do engine

População: beads de sessão com `generation == "2"` (a primeira partida real; ver armadilhas), criados depois de 17/12 01:50Z (troca para `engwin1216a`, o binário já tem a faixa rápida). Dos 1387 beads criados desde a troca: **943 medidos**; 72 primeiras partidas sem `creation_complete_at` válido (7%: falha ou sessão fechada antes de ficar pronta — **não** contam como rápidas), 47 de geração 1 (nunca partiram) e 325 de gerações ≥ 3 (religadas).

| janela (hora local, UTC-3) | n | mediana / p90 / máx (s) | ≥ 120 s |
|---|---|---|---|
| 16/12 22:50-24h (1ª hora depois da troca) | 27 | 396 / 590 / 682 | 27 (100%) |
| 17/12 21h-24h (noite do "~3 min") | 93 | 70 / 121 / 510 | 11 (12%) |
| 18/12 03h-08h | 91 | 47 / 82 / 103 | 0 |
| 18/12 08h-11:30 (load 144-250) | 87 | 64 / 101 / 139 | 4 (5%) |
| tudo depois da 1ª hora (17/12 00h em diante) | 916 | 51 / 95 / — | 39 (4,3%) |

Por template, desde a troca: `gastown.dog` n=355 mediana 39 s p90 61 s; `wa-worker` n=134 mediana 62 s p90 110 s; `gate-reviewer` n=318 mediana 63 s p90 105 s; remotos (`*-remote-*`) 65-86 s. Desde 18/12 06Z: 178 criações, 4 acima de 120 s (122-139 s), e a maior sequência seguida abaixo de 120 s tem 119 sessões.

## Para onde vai o tempo (anatomia de um tick)

Tick `cycle-86c68ef1c5618cd2` (14:17:04.7Z, 49,4 s), o que criou a sessão acima:

| offset no ciclo | fase |
|---|---|
| +7,2 s | `reconciler.pool.min_fill` cria o bead (T0 = 14:17:12) |
| +18,9 s | `demand_snapshot.load` termina (12,9 s no total) |
| +27,2 s e +35,6 s | `desired_state.build` termina, duas vezes (8,3 s + 7,9 s) |
| +38,3 s | começa `session_reconcile` |
| +44,9 s | `awake_set` termina → T1 (`last_woke_at`) |
| +49,4 s | `start_execution` termina → T2 (tmux) |

Em 169 ciclos recentes (segmentos 19-21 de 18/12): `cycle.finish` mediana 47 s, p90 61 s, máx 122 s; por ciclo `demand_snapshot.load` 11,9 s + `desired_state.build` 16,1 s (2 chamadas) = 28 s, mais 11 s de `forward_pass` + `awake_set` + `start_execution`. Do `min_fill` ao início do `session_reconcile`: mediana 29 s, p90 34 s (n=26) — é exatamente a "espera" mediana de 29 s dos beads de `gastown.dog`. A conta fecha: **~29 s de espera dentro do tick + ~11 s de reconcile/partida + ~8 s de observação = 40-50 s**.

Fase (c) `start_call` e (d) tmux→pronto não dominam: `start_call` mediana 4-6 s e `post_start_observe` 2-3 s nos templates locais (434 partidas bem-sucedidas em `supervisor.log`; `start_call` 10-15 s nos remotos).

A faixa rápida iniciou 67 das 434 partidas bem-sucedidas do `supervisor.log` (15%); as 46 com bead limpo levaram mediana 46 s (contra 62-63 s dos `wa-worker`/`gate-reviewer` no geral). Não medi por que ela pega tão pouca coisa: o tick só publica o estado desejado para ela (`publishDesired`) depois das duas reconstruções, e a sessão do `min_fill` nasce antes disso (hipótese, não conferida).

## O "~3 min" da ga-cteherb não se reproduz

A base eram 3 sessões `wa-worker-adhoc` "criadas ~22:42" de 17/12 com tmux às 22:44:12, 22:45:09 e 22:45:13 (comentário de 18/12 01:49Z). Os três nomes não estão no comentário e a criação tem precisão de minuto. Na janela, o bead de primeira partida mais próximo (`wa-worker-adhoc-abec79b06c`, T0 01:42:23Z, T3 01:44:18Z) levou 115 s; outros dois eram religados (gerações 3 e 7, `creation_complete_at` reescrito horas depois). A noite inteira (17/12 21h-24h, n=93) teve mediana 70 s e 12% ≥ 120 s: os ~3 min eram a cauda daquela noite, não o típico.

## Cauda ≥ 120 s

66 de 943 (7,0%) desde a troca; 27 delas são a 1ª hora depois da própria troca (todas as 27 criadas ali, supervisor recém-subido); depois disso 39 de 916 (4,3%). 38 das 66 não têm `last_woke_at` e não dá para separar espera de partida; das 28 separáveis, 22 são dominadas por **espera antes da partida** e 6 mistas, nenhuma por `start_call`. Origem: 56 `manual` (adhoc: gate-reviewer, wa-worker), 10 `ephemeral`.

## Verificação ao vivo, com carga registrada

Método: um sampler de load (`sysctl -n vm.loadavg`, nº de `claude`, nº de sessões tmux) de 14:29:39Z a 14:51:22Z (61 amostras, load1 mínimo 120, nenhuma abaixo de 80) e todas as primeiras partidas (`generation == "2"`) criadas depois das 14:30Z, cada uma cruzada com as amostras dentro da sua janela criação→pronto.

| T0 (UTC) | template | T0→T1 espera | T1→T3 partida | total | load1 na janela | iniciada por |
|---|---|---|---|---|---|---|
| 14:31:56 | wa-worker-remote-mini16 | 76 s | 17 s | 93 s | 143-219 | tick |
| 14:32:07 | gate-reviewer | 65 | 11 | 76 | 143-219 | tick |
| 14:36:58 | gate-reviewer | n/d | n/d | 70 | 156-161 | tick |
| 14:40:26 | gate-reviewer | 64 | 7 | 71 | 137-140 | tick |
| 14:40:34 | wa-worker | 56 | 11 | 67 | 135-140 | tick |
| 14:41:26 | gate-reviewer | 58 | 8 | 66 | 135-147 | tick |
| 14:42:32 | gate-reviewer | 34 | 10 | 44 | 153-156 | tick |
| 14:45:07 | wa-worker-remote-mini16 | 100 | 31 | **131** | 193-203 | tick |
| 14:45:54 | wa-worker | 119 | 19 | **138** | 177-203 | tick |
| 14:46:09 | gate-reviewer | 104 | 18 | **122** | 177-203 | tick |
| 14:47:52 | gate-reviewer | 122 | 9 | **131** | 177-188 | tick |
| 14:49:04 | gastown.dog | 51 | 23 | 74 | 180-191 | tick |

"Iniciada por" = o nome aparece (ou não) nas linhas `fast start lane: starting` do `supervisor.log`; 11 das 12 são `manual` (adhoc), exatamente o tipo que a faixa rápida foi feita para pegar. Os ciclos do tick no período duraram 33-66 s (14:40-14:51Z); no bloco lento (14:45-14:48Z) 62-66 s, e a espera de 100-122 s é de até dois ciclos. A partida (T1→T3, 7-31 s) não explica os 4 lentos; a espera, sim.

Leitura (12 pontos numa janela só: indicativa, não um ajuste): as 4 acima de 120 s caíram com load1 177-203; as 7 mais rápidas, com 135-160. Fora desta janela, desde 18/12 06Z (03h local) houve 4 de 178 primeiras partidas acima de 120 s, sem load registrado por sessão (não há histórico de load com carimbo).

Sobre a faixa rápida: o `supervisor.log` (desde 02:53 local) tem 59 linhas dela, 4-11 por hora até 11:28:51 local (14:28Z), e nenhuma depois, durante os ~25 min desta medida; ela pegou 65 sessões desde 06:08Z contra 178 primeiras partidas medidas na janela. Os desvios silenciosos de `fastStartLanePass` (`return 0` sem log: reload pendente, pressão de disco/Dolt, `startMu` ocupado, `desired.State[name]` ausente, liveness incerta, backoff L2) não deixam rastro; **a causa de ela perder estas sessões não está provada**.

## Alavancas não aplicadas

Nenhuma foi aplicada nem validada; todas são de engine (janela do Mayor) ou de carga. O tempo restante está provado e é espera pelo tick; a ordem sugerida é medir antes de cortar:

0. **Diagnóstico barato primeiro:** fazer `fastStartLanePass` registrar (limitado a uma linha por razão a cada ~60 s) por que devolveu 0 quando havia sessão elegível. Hoje a faixa perde sessões `manual` sem rastro e é a única alavanca desenhada para este problema.
1. `refreshDesiredStateWithSessionBeads` roda duas vezes por tick (`cmd/gc/city_runtime.go`, antes e depois de `syncBeadsAndUpdateIndex`): 16,1 s por ciclo no total. A segunda existe para o reconciliador ver os metadados que a sincronização grava; cortá-la ou torná-la incremental muda o contrato do tick e pede revisão própria.
2. `demand_snapshot.load` (11,9 s por ciclo) é onde nasce a sessão do pool; iniciar a sessão logo depois do `min_fill` (sem esperar as duas reconstruções) cortaria até ~29 s dos ~40 s de criação→tmux.
3. Menos forks por volta (ga-0o4myu8) reduz as três juntas.

Engine é janela do Mayor: patch em `docs/pending-engine-window/`, Go validado no MBP, nunca build no mini.

## Como medir de novo (4 armadilhas)

1. **Sessões adhoc são wisps e o `bd` as esconde.** `bd list --label gc:session --all --created-after <t> --limit 0 --json` devolve só 460 beads em 2,5 dias e **nenhum `wa-worker`**; com `--include-infra` volta 1671 (1211 wisps). `bd query 'ephemeral=true …'` também não as lista.
2. **Use só `generation == "2"`.** Geração 1 é o bead ainda sem partida (T3 − T0 ≈ 0-1 s: parece "rápido" e não é); geração ≥ 3 reescreve `creation_complete_at` a cada religada (T3 − T0 vira horas). O `last_woke_at` fica vazio em boa parte dos adhoc, então o corte espera/partida só existe para metade.
3. **`supervisor.log` não tem carimbo de tempo nas linhas `session lifecycle:`**; dão a duração (`start_call`, `post_start_observe`) e o desfecho, não o instante. Os instantes estão no bead e em `.gc/runtime/session-reconciler-trace/segments/AAAA/MM/DD/` (`cycle_start`, `cycle_offset_ms`, `site_code`).
4. **Não há histórico de load com carimbo.** `host-resources-sampler.out` não tem hora nem load average. Para provar "load ≥ 80" meça para a frente: uma linha a cada 15 s (`sysctl -n vm.loadavg`, nº de `claude`, nº de sessões tmux) e cruze com o T0 de cada sessão.
