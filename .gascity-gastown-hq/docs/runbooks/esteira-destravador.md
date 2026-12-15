# Esteira — destravador recorrente (ga-hh035n2) · runbook

## Contents

• O que faz · Peças · O relógio de 2 h · Ligar, desligar, conferir · Saídas do motor · Botões · O que NÃO foi provado

A esteira (épico ga-etjnc38, pedido do Athos em 12/12) leva beads de Travadas, Triagem e Sua vez a Aprovadas sem depender dele. Um dog roda a formula `mol-esteira-destravador` a cada 2 h (relógio de parede: o launchd; a order de formula é o piso) e na hora em que a fila despachável do Pilot cai abaixo de 20; cada rodada comenta na ga-etjnc38 o antes/depois por coluna. Meta: Aprovadas >= 20 em >= 90% das horas. Em 12/12 o Mayor fez isto à mão (264 beads, Aprovadas 5 → 41).

## Peças
| Peça | Onde | Papel |
|---|---|---|
| order de formula | `packs/town-deltas/orders/esteira-destravador.toml` | o piso do relógio: cooldown 2 h servido pelo despachante (período real = múltiplo do rodízio), `pool = "dog"` (molde do `upstream-triage`) |
| formula | `packs/town-deltas/formulas/mol-esteira-destravador.toml` | o protocolo, INLINE: o papel dog roda com skills em `off`, sem `destravar-painel` nem `wa-travadas` |
| order exec | `packs/town-deltas/orders/esteira-destravador-gatilho.toml` | piso do gatilho por fila, SEM `--relogio` (pedida a cada 5 min, servida a cada ~35) |
| launchd | `scripts/com.gascity.esteira-destravador-gatilho.plist` | o relógio de parede (2 h) e a perna rápida da fila: `gatilho --relogio`, 291 s; instalar e provar: cabeçalho do plist (ga-yswd1os) |
| motor | `scripts/esteira-destravador.py` | `gatilho [--relogio]`, `start`, `lote`, `end`, `status` |
| teste | `scripts/test_esteira_destravador.py` | `python3 -I scripts/test_esteira_destravador.py` (3.9 e 3.11+; os de TOML pedem 3.11+) |

Estado em `$GC_CITY_PATH/.gc/esteira/`: `state.json` (último start, último disparo e última tentativa), `rodada.lock/` (a lease da rodada ativa), `vistas.json` (beads já entregues, 12 h: a que o dog MANTÉM não volta toda rodada), `relatorios/` (texto que o `bd comment` não aceitou). Log: `.gc/logs/esteira-destravador.log`. A contagem por coluna vem do PRÓPRIO painel (`:8202/api/data`): reimplementar a regra das colunas já errou 240x (`panel_state_divergence.py`).

## O relógio de 2 h
Bead ga-yswd1os. A order de formula declara `cooldown = 2h`, mas o despachante de orders do motor olha cada order UMA vez por rodízio (no máximo 4 por tick; mediana de ~35 min entre duas olhadas na mesma order, p90 ~67 min: `docs/pending-engine-window/ga-ieo0wz1-order-dispatch-cap.README.md`) e, é a inferência abaixo, o rodízio estica com o Dolt lento. Então 2 h é um PISO e o período entre dois disparos é um múltiplo do rodízio: `ceil(2 h / rodízio) × rodízio`, ~2 h 20 com rodízio de 35 min e ~3 h 20 com 100 min. Em 12/12 o `gc order history` mostrou o disparo das 15:12 e a rodada seguinte só começou às 18:43 (3 h 31 min), na janela de Dolt lento que o Mayor mediu (17:34-19:25, `i/o timeout`): é o que um rodízio de ~100 min daria. Esta é a causa PROVÁVEL (o documento do despachante mais a conta acima), NÃO medida: o rodízio daquela janela e a hora real do 2º disparo estão no supervisor.log e nos wisps `order-run:esteira-destravador` do mini, fora do alcance do nó que construiu isto.
O conserto não depende dela: `gatilho --relogio` (launchd) dispara `gc order run esteira-destravador` quando faz >= 2 h desde o início ou o disparo da última rodada, com a fila que estiver (cheia, vazia ou desconhecida). Decide lendo `state.json`, a lease da rodada (uma pasta) e o arquivo da fila do Pilot: sem despachante, sem histórico de beads, sem Dolt para DECIDIR. O `gc order run` ainda escreve no Dolt: se falhar, o job sai 1 (o order-exec-failure-watchdog vê) e tenta de novo em 15 min, em vez de esperar outro rodízio.
**Provar (Mayor, depois de instalar o plist):** `status` mostra `relogio_vence_em_min`; duas rodadas seguidas cujo relatório na ga-etjnc38 diz «gatilho: relogio», com os inícios 2 h 0-10 min um do outro. «gatilho: tempo» é a porta da order de formula; «fila», a da fila < 20.
**As duas portas:** a rodada que chegar em 2º lugar a menos de 45 min da outra sai em silêncio (exit 8, que agora vai ao log). Fora dessa janela a order de formula ainda pode abrir uma rodada extra por período dela: se `gc order run` reiniciar o cooldown dela (NÃO provado 1) as extras somem; se não, suba o `interval` dela para um piso (ex.: `6h`) depois de ver duas rodadas «relogio» seguidas.

## Ligar, desligar, conferir
- Liga no reload do pack. `gc order show esteira-destravador` e `esteira-destravador-gatilho`: o Source tem de ser `.../town-deltas/orders/`; `gc order history esteira-destravador` mostra os disparos.
- Relógio de parede e perna rápida da fila: instale o plist de exemplo (passos no cabeçalho dele). Sem ele o relógio de 2 h é só a order de formula (piso) e o gatilho por fila corre a cada ~35 min, não a cada 5.
- Desligar sem apagar nada: `touch $GC_CITY_PATH/.gc/esteira.off` (orders e rodadas honram); religar: apague o arquivo.
- Ver agora: `python3 -I scripts/esteira-destravador.py status` (estado, lease, fila do Pilot e as 4 colunas do painel).
- Ensaio: `start --manual` e siga os passos da formula; `--forcar` ignora o intervalo de 45 min entre rodadas.
- Linha do log «ATENÇÃO: disparo de N min atrás sem start»: o `gc order run` saiu 0 e nenhum dog abriu a rodada (pool cheio, modo foco no gate, ou o motor não despachou a order de formula).
- A esteira não consulta a janela de silêncio (o mecanismo está desligado desde 20/08, a pedido do Athos); se ele voltar, é aqui que se acrescenta.

## Saídas do motor
`0` ok · `1` o disparo falhou (o order sai com falha e o order-exec-failure-watchdog o vê) · `2` o gatilho ficou inerte com alarme no log: estado ilegível ou não gravável (inerte A CADA ciclo até um `start` rodar e reescrever o arquivo), trava do gatilho que não consegui tomar (permissão, disco: não é o mesmo que «outra instância rodando», que sai 0 com «pulando»), ou disparo que aconteceu sem eu conseguir gravar `last_fire` · `3` desligada · `4` outra rodada ativa, ou lease que não consegui tomar (o log diz qual: «LEASE ILEGÍVEL» não é «outra rodada») · `5` sem rodada aberta ou rodada trocada · `6` painel não medido (velho, restaurado, fora do ar, degradado e vazio) · `7` relatório não postado, texto salvo · `8` rodada recente · `64` uso · `70` exceção. 3, 4, 6 e 8 encerram a rodada em silêncio: o motivo está no log.

## Botões
`ESTEIRA_FILA_MIN` 20 · `ESTEIRA_GAP_FILA_S` 3600 (entre disparos por fila) · `ESTEIRA_RELOGIO_S` 7200 (o relógio de parede do `gatilho --relogio`) · `ESTEIRA_RETRY_S` 900 (depois de falha) · `ESTEIRA_START_GAP_S` 2700 · `ESTEIRA_LEASE_S` 5400 (sem sinal de vida = rodada morta) · `ESTEIRA_LOTE_MAX` 30 (a formula pede 18 + 6 + 6: mude os dois juntos, o teste lê) · `ESTEIRA_VISTA_S` 43200 · `ESTEIRA_PAINEL_IDADE_S` 1200. Para valer nas orders, ponha-os no plist ou no ambiente do supervisor.

## O que NÃO foi provado
Construída no nó Hetzner, sem o mini. Provado: o motor, ponta a ponta, contra um painel HTTP de mentira e `gc`/`bd` falsos (suíte hermética, 3.9 e 3.12). NÃO provado: (1) `gc order run` numa order de FORMULA (se dispara e se reinicia o cooldown de 2 h); (2) o dog real seguindo a formula; (3) o `/api/data` real (o formato foi lido do código do painel, não de uma resposta ao vivo); (4) `launchctl`, a perna rápida e o relógio de parede AO VIVO (a prova de duas rodadas seguidas é hermética, com relógio falso: a viva é a da seção «O relógio de 2 h»); (5) o efeito do modo foco do gate sobre um dog novo (fila do gate > 15: o pool só pega conserto, e a rodada pode esperar dog mesmo disparada na hora: outra causa possível de atraso, que o relógio não cura); (6) a causa do atraso de 12/12 (inferida, ver acima). Primeira vez: `status`, depois uma rodada com `start --manual`.
