# Freio de tokens por ritmo semanal (P3, depois P2) · runbook

## Contents

• O que é · A regra · Onde vale · Os botões · Como ver · O que NÃO cobre

Bead ga-nx5cqvk.5 (decisão 7 do Athos, 18/12, épico ga-nx5cqvk): acima do ritmo semanal das 4 contas o Pilot pausa P3, depois P2; P0 e P1 nunca param. Base: o medidor do P0.1 (`merged-token-meter.py`, `docs/reports/token-por-bead-mergeada-p0.md`). Código: `packs/town-deltas/assets/token-pace-mode.py` (decide) e o bloco «ga-nx5cqvk.5» do `pilot-dispatcher.sh` (aplica). Testes: `token-pace-mode.selftest.py` e `pilot-dispatcher.token-pace.selftest.sh`.

## O que é

Medido em 18/12: 3 das 4 contas no teto semanal até 24/12. O freio segura a ENTRADA de trabalho de baixa prioridade enquanto as contas gastam mais do que a semana comporta, e solta quando o ritmo volta. Só o Pilot para de abrir sessão; o que já tem sessão termina.

## A regra

- **Ritmo da frota** = média da projeção semanal de cada conta medida (% usado ÷ fração decorrida da janela, o cálculo do P0.1). Conta no teto entra pelo ritmo REAL dela (100% ÷ fração), não por 100. Conta não medida (leitura velha, percentual ilegível, janela vencida ou aberta há < 5%) fica fora da média; com menos da metade das contas medidas, ou sem conta no store, é «não sei».
- **Nível 1** — P3 e P4 pausados (os raros `raro-de:*`, todos P3, entram aqui). Liga com ritmo > 100%, desliga com < 90%.
- **Nível 2** — P2, P3 e P4 pausados. Liga com ritmo > 150% E P3 já parado há ≥ 2 h (P3 sempre liga antes); desliga com < 120% (volta ao nível 1).
- Entre a saída e a entrada o nível fica como estava (histerese). P0 e P1 nunca param, em nenhum nível.
- Todo limiar é decisão de engenharia sobre a decisão do Athos («pausa P3, depois P2»): 100/90, 150/120 e 2 h. Mudam pelo ambiente (abaixo), sem código.

Três estados, nunca dois: **medido** (nível 0/1/2), **não medido** (store ausente/ilegível, sem conta, poucas contas medidas) e **estado velho**. Não medido mantém o nível anterior e NÃO refresca `at`; passadas 2 h sem medição o leitor devolve `unknown`, e `unknown` despacha como sempre (fail-open: um sinal que ninguém soube ler nunca para a cidade) mas fica no log. Estado ausente, ilegível, com nível fora de 0..2 ou do futuro também é `unknown`, nunca 0.

## Onde vale

- **Pilot** (`_filter_candidates`, o funil de todo tier e top-up): bead com prioridade pausada não ganha sessão nova; cada uma deixa uma linha `EXCLUÍDO <id> por _filter_candidates: token-pace:P<n> nível <N>`. Prioridade ilegível (ausente, null, texto sem número, objeto) NUNCA é segurada; `"P3"` e `"3"` em texto são lidos como número. Falha do próprio filtro deixa a lista passar inteira, com `WARN` (parar P0 por erro de leitura é pior que despachar um P3 a mais). O nível é lido UMA vez por varredura, depois da emissão do painel (a coluna Aprovadas continua mostrando a fila real).
- **Reconciler** (`approved-state-reconciler.py`): ainda lê a bead segurada pelo freio como «starving — dispatch failing» (o mesmo falso alarme do modo foco do gate). A supressão é a fatia filha **ga-nx5cqvk.5.1**; até lá o alarme pode soar para P3 (nível 1) e P2/P3 (nível 2) paradas pelo freio.
- **Aviso** (`notify`, uma vez por MUDANÇA de nível, nunca por varredura): P3 pausado (prioridade 4), P2 pausado também (4), P2 liberado (3), solto (3), desligado à mão (3). O corpo diz o ritmo, quantas contas foram medidas e o ritmo de cada uma pelo `label` (nunca e-mail).

## Os botões

- `PILOT_TOKEN_PACE=off` (ou `0`) no plist do Pilot: desliga a regra inteira.
- `touch $GC_CITY_PATH/.gc/token-pace.off`: força o nível 0 no próximo `tick` (avisado uma vez); apague o arquivo para devolver ao automático.
- Ambiente do `token-pace-mode.py`: `TOKEN_PACE_P3_ENTER`/`TOKEN_PACE_P3_EXIT` (100/90), `TOKEN_PACE_P2_ENTER`/`TOKEN_PACE_P2_EXIT` (150/120), `TOKEN_PACE_P2_AFTER_S` (7200; 0 = P2 sem espera), `TOKEN_PACE_STALE_S` (7200), `TOKEN_PACE_NOTIFY_CMD` (`notify`). Valor que não é número, ou saída ≥ entrada, volta ao padrão com uma linha `WARN` no log.
- Estado `.gc/token-pace.state`: `level= since= p3_since= pace= measured= accounts= at=`. O Pilot é o único escritor (via `tick`); qualquer outro só lê.

## Como ver

```
cat $GC_CITY_PATH/.gc/token-pace.state                              # level= pace= measured= at=
python3 packs/town-deltas/assets/token-pace-mode.py level           # 0|1|2|unknown
python3 packs/town-deltas/assets/token-pace-mode.py tick --dry-run  # o que decidiria agora, sem gravar nem avisar
grep 'token-pace' $GC_CITY_PATH/.gc/logs/pilot-dispatcher.log | tail   # quem foi segurado e o nível da varredura
tail $GC_CITY_PATH/.gc/logs/token-pace-mode.log                      # cada decisão, com o ritmo de cada conta
```

## O que NÃO cobre

- **Chip no painel**: o registro visível do painel (como o chip «foco» do modo foco do gate) é uma fatia do repo `whatsapp_automation` (`daemons/painel_visibilidade.py`, o mesmo padrão de `_gate_focus_chip_html`): ela lê `.gc/token-pace.state` (campos acima; `unknown` = estado velho/ilegível, mostrar «?», nunca «solto»). Bead de acompanhamento: **wa-h990vfs** (P0, aguardando o Mayor aprovar e rotear). Até lá o registro é o `notify`, o log e este `status`.
- **Bead já roteada**: o freio segura a ENTRADA pelo Pilot. Bead que já carrega `gc.routed_to` (a que o gate devolve para conserto depois de uma reprovação, ou a roteada antes da pausa) continua visível à sonda do worker (`pool-probe.sh`, wa/ps-worker) e roda. O mesmo limite do teto de raro (`pilot-raro-cap.md`).
- **Conserto de bead P2/P3 reprovada pelo gate** fica pausado como qualquer outra P2/P3 quando ainda não está roteada. É a leitura literal da decisão; se o Athos quiser que conserto de bead já construída passe, é uma exceção a acrescentar (rótulo `gate:needs-fix`), não um defeito.
- **Crews**: o filtro vale em todo caminho que passa por `_filter_candidates` (o funil de tier e top-up do Pilot). NÃO medi se existe despacho a crew que não passe por ele; se existir, esse caminho não é freado.
- **Vigias de vazão** (`production-stall-watchdog`, `throughput-stall-watchdog`): não sabem do freio. Com P2 pausado a fila continua cheia e nada despacha — se alarmarem nessa janela, o motivo é este.
- **Depois da renovação**: contas com janela aberta há < 5% (~8 h) ficam «não medidas»; com menos da metade medida o freio mantém o nível e o estado envelhece até `unknown` (solto) em 2 h. A liberação pós-renovação é, portanto, de até 2 h.
- **Coletor do store de uso** (`shared/data/claude_usage.json`): se ele parar, o freio fica cego e solta em 2 h; o alarme de coletor parado é de quem mantém o store, não deste freio.
