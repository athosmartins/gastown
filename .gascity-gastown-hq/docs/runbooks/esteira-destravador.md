# Esteira — destravador recorrente (ga-hh035n2) · runbook

## Contents

• O que faz · Peças · Ligar, desligar, conferir · Saídas do motor · Botões · O que NÃO foi provado

A esteira (épico ga-etjnc38, pedido do Athos em 12/12) leva beads de Travadas, Triagem e Sua vez a Aprovadas sem depender dele. Um dog roda a formula `mol-esteira-destravador` a cada 2 h e na hora em que a fila despachável do Pilot cai abaixo de 20; cada rodada comenta na ga-etjnc38 o antes/depois por coluna. Meta: Aprovadas >= 20 em >= 90% das horas. Em 12/12 o Mayor fez isto à mão (264 beads, Aprovadas 5 → 41).

## Peças
| Peça | Onde | Papel |
|---|---|---|
| order de formula | `packs/town-deltas/orders/esteira-destravador.toml` | o relógio: cooldown 2 h, `pool = "dog"` (molde do `upstream-triage`) |
| formula | `packs/town-deltas/formulas/mol-esteira-destravador.toml` | o protocolo, INLINE: o papel dog roda com skills em `off`, sem `destravar-painel` nem `wa-travadas` |
| order exec | `packs/town-deltas/orders/esteira-destravador-gatilho.toml` | piso do gatilho por fila (pedida a cada 5 min, servida a cada ~35) |
| launchd | `docs/runbooks/esteira-destravador-gatilho.plist.example` | perna rápida, 291 s; pronta, NÃO instalada |
| motor | `scripts/esteira-destravador.py` | `gatilho`, `start`, `lote`, `end`, `status` |
| teste | `scripts/test_esteira_destravador.py` | `python3 -I scripts/test_esteira_destravador.py` (3.9 e 3.11+; os de TOML pedem 3.11+) |

Estado em `$GC_CITY_PATH/.gc/esteira/`: `state.json` (último start, último disparo e última tentativa), `rodada.lock/` (a lease da rodada ativa), `vistas.json` (beads já entregues, 12 h: a que o dog MANTÉM não volta toda rodada), `relatorios/` (texto que o `bd comment` não aceitou). Log: `.gc/logs/esteira-destravador.log`. A contagem por coluna vem do PRÓPRIO painel (`:8202/api/data`): reimplementar a regra das colunas já errou 240x (`panel_state_divergence.py`).

## Ligar, desligar, conferir
- Liga no reload do pack. `gc order show esteira-destravador` e `esteira-destravador-gatilho`: o Source tem de ser `.../town-deltas/orders/`; `gc order history esteira-destravador` mostra os disparos.
- Perna rápida: instale o plist de exemplo (passos no cabeçalho dele). Sem ele o gatilho por fila corre a cada ~35 min, não a cada 5.
- Desligar sem apagar nada: `touch $GC_CITY_PATH/.gc/esteira.off` (orders e rodadas honram); religar: apague o arquivo.
- Ver agora: `python3 -I scripts/esteira-destravador.py status` (estado, lease, fila do Pilot e as 4 colunas do painel).
- Ensaio: `start --manual` e siga os passos da formula; `--forcar` ignora o intervalo de 45 min entre rodadas.
- Linha do log «ATENÇÃO: disparo de N min atrás sem start»: o `gc order run` saiu 0 e nenhum dog abriu a rodada (pool cheio, modo foco no gate, ou o motor não despachou a order de formula).
- A esteira não consulta a janela de silêncio (o mecanismo está desligado desde 20/08, a pedido do Athos); se ele voltar, é aqui que se acrescenta.

## Saídas do motor
`0` ok · `1` o disparo falhou (o order sai com falha e o order-exec-failure-watchdog o vê) · `2` estado ilegível ou não gravável (o gatilho fica inerte um ciclo; o próximo `start` reescreve o arquivo) · `3` desligada · `4` outra rodada ativa · `5` sem rodada aberta ou rodada trocada · `6` painel não medido (velho, restaurado, fora do ar, degradado e vazio) · `7` relatório não postado, texto salvo · `8` rodada recente · `64` uso · `70` exceção. 3, 4, 6 e 8 encerram a rodada em silêncio: o motivo está no log.

## Botões
`ESTEIRA_FILA_MIN` 20 · `ESTEIRA_GAP_FILA_S` 3600 (entre disparos por fila) · `ESTEIRA_RETRY_S` 900 (depois de falha) · `ESTEIRA_START_GAP_S` 2700 · `ESTEIRA_LEASE_S` 5400 (sem sinal de vida = rodada morta) · `ESTEIRA_LOTE_MAX` 30 (a formula pede 18 + 6 + 6: mude os dois juntos, o teste lê) · `ESTEIRA_VISTA_S` 43200 · `ESTEIRA_PAINEL_IDADE_S` 1200. Para valer nas orders, ponha-os no plist ou no ambiente do supervisor.

## O que NÃO foi provado
Construída no nó Hetzner, sem o mini. Provado: o motor, ponta a ponta, contra um painel HTTP de mentira e `gc`/`bd` falsos (suíte hermética, 3.9 e 3.12). NÃO provado: (1) `gc order run` numa order de FORMULA (se dispara e se reinicia o cooldown de 2 h); (2) o dog real seguindo a formula; (3) o `/api/data` real (o formato foi lido do código do painel, não de uma resposta ao vivo); (4) `launchctl` e a perna rápida; (5) o efeito do modo foco do gate sobre um dog novo. Primeira vez: `status`, depois uma rodada com `start --manual`.
