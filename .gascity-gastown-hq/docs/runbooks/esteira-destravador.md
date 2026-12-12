# Esteira — destravador recorrente (ga-hh035n2) · runbook

## Contents

• O que faz · Peças · Ligar, desligar, conferir · Saídas do motor · Botões · O que NÃO foi provado

A esteira (épico ga-etjnc38, pedido do Athos em 12/12) leva beads de Travadas, Triagem e Sua vez a Aprovadas sem depender dele. Um dog roda a formula `mol-esteira-destravador` a cada 2 h (o gatilho «fila despachável do Pilot < 20» é a fatia seguinte); cada rodada comenta na ga-etjnc38 o antes/depois por coluna. Meta: Aprovadas >= 20 em >= 90% das horas. Em 12/12 o Mayor fez isto à mão (264 beads, Aprovadas 5 → 41).

## Peças
| Peça | Onde | Papel |
|---|---|---|
| order de formula | `packs/town-deltas/orders/esteira-destravador.toml` | o relógio: cooldown 2 h, `pool = "dog"` (molde do `upstream-triage`) |
| formula | `packs/town-deltas/formulas/mol-esteira-destravador.toml` | o protocolo, INLINE: o papel dog roda com skills em `off`, sem `destravar-painel` nem `wa-travadas` |
| motor | `scripts/esteira-destravador.py` | `start`, `lote`, `end`, `status` |
| teste | `scripts/test_esteira_destravador.py` | `python3 -I scripts/test_esteira_destravador.py` (3.9 e 3.11+; os de TOML pedem 3.11+) |

Estado em `$GC_CITY_PATH/.gc/esteira/`: `state.json` (último start, disparo, falhas), `rodada.lock/` (a lease da rodada ativa), `vistas.json` (beads já entregues, 12 h: a que o dog MANTÉM não volta toda rodada), `relatorios/` (texto que o `bd comment` não aceitou). Log: `.gc/logs/esteira-destravador.log`. A contagem por coluna vem do PRÓPRIO painel (`:8202/api/data`): reimplementar a regra das colunas já errou 240x (`panel_state_divergence.py`).

## Ligar, desligar, conferir
- Liga no reload do pack. `gc order show esteira-destravador`: o Source tem de ser `.../town-deltas/orders/`; `gc order history esteira-destravador` mostra os disparos.
- Desligar sem apagar nada: `touch $GC_CITY_PATH/.gc/esteira.off` (a rodada abre, vê o arquivo e encerra em silêncio); religar: apague o arquivo.
- Ver agora: `python3 -I scripts/esteira-destravador.py status` (estado, lease e as 4 colunas do painel).
- Ensaio: `start --manual` e siga os passos da formula; `--forcar` ignora o intervalo de 45 min entre rodadas.
- A esteira não consulta a janela de silêncio (o mecanismo está desligado desde 20/08, a pedido do Athos); se ele voltar, é aqui que se acrescenta.

## Saídas do motor
`0` ok · `2` estado não gravável · `3` desligada · `4` outra rodada ativa · `5` sem rodada aberta ou rodada trocada · `6` painel não medido (velho, restaurado, fora do ar, degradado e vazio) · `7` relatório não postado, texto salvo · `8` rodada recente · `64` uso · `70` exceção. 3, 4, 6 e 8 encerram a rodada em silêncio: o motivo está no log.

## Botões
`ESTEIRA_START_GAP_S` 2700 · `ESTEIRA_LEASE_S` 5400 (sem sinal de vida = rodada morta) · `ESTEIRA_LOTE_MAX` 30 (a formula pede 18 + 6 + 6: mude os dois juntos, o teste lê) · `ESTEIRA_VISTA_S` 43200 · `ESTEIRA_PAINEL_IDADE_S` 1200. Para valer no `start` que o dog roda, ponha-os no ambiente do dog.

## O que NÃO foi provado
Construída no nó Hetzner, sem o mini. Provado: o motor, ponta a ponta, contra um painel HTTP de mentira e `gc`/`bd` falsos (suíte hermética, 3.9 e 3.12). NÃO provado: (1) a order de FORMULA despachando o wisp ao pool dog (o molde é o `upstream-triage`, mas esta é nova); (2) o dog real seguindo a formula; (3) o `/api/data` real (o formato foi lido do código do painel, não de uma resposta ao vivo); (4) o efeito do modo foco do gate sobre um dog novo. Primeira vez: `status`, depois uma rodada com `start --manual`.
