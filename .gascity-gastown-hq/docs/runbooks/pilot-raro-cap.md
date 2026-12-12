# Teto de conserto de achado raro no Pilot (raro-de:*) · runbook

## Contents

• O que é e por que existe · O que o teto faz e onde vale · Os botões · Como ver e como desligar · O que NÃO cobre

Bead ga-dnap4dj.1 (fatia 2 da ga-dnap4dj; decisão do Athos, 11/12). Código: `packs/town-deltas/assets/pilot-dispatcher.sh`, bloco «ga-dnap4dj.1». Testes: `pilot-dispatcher.raro-cap.selftest.sh` (travado: repro-lock; monta a bead à mão), `pilot-dispatcher.raro-cap-live-shape.selftest.sh` (o par story + sling no formato REAL do HQ→dog, medido com `bd show`; nasceu da reprovação do gate ga-i5qszi6), `pilot-dispatcher.raro-cap-dogmax.selftest.sh` e `pilot-dispatcher.raro-cap-absent-vs-unread.selftest.sh` (travado, ga-0nwdkb9: sling ausente e `city.toml` ambíguo seguram; a bancada de mutantes dele é o arquivo `….mutants.selftest.sh`).

## O que é e por que existe

Conserto de achado raro = bead com rótulo `raro-de:<fonte>`, aberta pelo `quality-gate-guard.sh` quando o gate acha um defeito fora do escopo da bead que revisa. Medido em 11/12: 57 de 69 aprovadas eram raro, e elas comiam as vagas dos workers enquanto as features esperavam. A decisão: raro fica ATRÁS da feature na mesma prioridade e usa no MÁXIMO 1 de cada 4 vagas de worker, por pool.

## O que o teto faz e onde vale

- Ordem: já vinha certa de `scripts/work-order.sh` (bug = classe 1, atrás de feature = classe 0 na mesma prioridade). O teste só a trava.
- Teto de um pool = max(1, vagas / 4) (arredondado para baixo). Vagas = as REAIS: `PILOT_WA_WORKER_MAX`, `PILOT_PS_WORKER_MAX` e, para o dog, `PILOT_DOG_POOL_MAX`, senão o `max_active_sessions` do bloco `gastown.dog` do `city.toml`, senão o teto efetivo do motor. O teto do motor só entra quando o bloco NÃO EXISTE: `city.toml` com dois valores diferentes nos blocos do dog, que existe e não se lê, ou com a chave do dog que não é número é NÃO SEI (abaixo), não «sem bloco».
- Contagem = raro com status `in_progress` OU rótulo `story:in-flight` que o worker ainda tem (fora do gate: `gate:queued`, `gate:reviewing` e `gate:passed` já são entrega e não ocupam vaga), em todo store (HQ e rigs), e do pool por uma de duas formas: (a) a própria bead traz a rota `gc.routed_to` ou o dono `<pool>-N` (rig-native, e a que o gate devolve e o worker pega); (b) a rota está numa SLING: no 1º despacho HQ→dog (`gc sling`) a story fica sem `assignee` e sem `gc.routed_to` e só aponta `pilot.sling_bead`; conta enquanto a sling está viva (não fechada: o `gate-done` do dog a fecha) e roteada ou de dono do pool. As slings se leem numa chamada só (`bd list --id … --all`: a fechada volta com status `closed` e libera a vaga; a que o store não devolve é AUSENTE e vira NÃO SEI, porque «fechada» e «o store não a tem» não são a mesma coisa). Sessão `-remote-` (nó) não conta.
- Cheio (contagem ≥ teto) → o raro não abre sessão e a bead segue `story:approved` na fila, julgada de novo a cada varredura. Zero escrita só no pulo pré-claim (bead já presa a um pool); a de primeira vista paga claim e soltura em `dispatch_one` (~5 escritas por varredura, enquanto continuar segurada). Aparece no log como `ga-dnap4dj.1: <id> (conserto de achado raro) SEGURA no <pool> — …` e no evento `pilot_sweep` como `queued_pool_cap` (nome `raro_cap_queued` em `results`).
- NÃO SEI (vagas que não são número, inclusive o `city.toml` do dog ambíguo ou ilegível; contagem que não se leu — um store falhou ou não é diretório, a lista de rigs não veio ou veio sem `.rigs`, a sling de uma raro em curso não se leu, está viva sem rota nem dono ou o store da cidade não a tem, o bd devolveu lixo) → SEGURA do mesmo jeito, com o motivo no log (`sling <id> apontada pela raro <id> ausente do store da cidade`, `o max_active_sessions do bloco gastown.dog no city.toml e ambiguo ou nao se le`). Uma raro em curso cuja sling sumiu do store segura as raro dos pools onde ela não é «minha» até a bead sair de em curso ou a sling voltar: é o preço de nunca contar um 0 que ninguém leu. Ilegível nunca vira «0 em curso» e não fica no cache da varredura. Mas não é fila de capacidade: o resultado é `raro_cap_unread` (cai em `failed_other` e em `NONQUEUE_FAILS`, como a contagem de sessões ilegível, ga-oa004t), sem acender `POOL-SATURATED` nem suprimir o crew-release. Bead que não é raro nunca é segurada; rótulo que não se lê como lista de strings segue sem teto, agora com uma linha no log.
- Pontos: pulo pré-claim no `dispatch_lane` (bead já presa a um pool), `dispatch_one` ANTES de carimbar `gc.routed_to` (primeira vista: solta a claim sem carimbar rota, para a sonda própria dos workers não pegar a raro por fora), e filtro `_topup_exclude_raro_capped` nos 4 pipelines do top-up (a raro segurada sai da lista; a feature atrás dela segue).
- A contagem é lida UMA vez por pool por varredura (arquivo `.gc/pilot-raro/<pool>.n`, chave = pid do Pilot + hora de início) e soma 1 a cada raro admitida: «4 vagas e 3 raro na fila → só 1 despachada».

## Os botões

- `PILOT_RARO_CAP=off` (ou `0`): desliga a regra inteira.
- `PILOT_RARO_CAP_DIV=N` (1-99, padrão 4): o divisor. Valor que não é isso volta ao 4.
- `PILOT_DOG_POOL_MAX=N`: vagas do dog, quando o `city.toml` não as diz.
- `PILOT_RARO_STATE_DIR`: onde fica o cache da varredura (padrão `$GC_CITY/.gc/pilot-raro`).

## Como ver e como desligar

`grep 'ga-dnap4dj.1' $GC_CITY_PATH/.gc/logs/pilot-dispatcher.log | tail` mostra quem foi segurado e por quê (`N raro em curso >= teto T`, `vagas … ilegiveis`, `contagem … nao se leu`). Para soltar tudo agora: `PILOT_RARO_CAP=off` no plist do Pilot e recarregar.

## O que NÃO cobre

- Bead que o NÓ leva (`PILOT_NODE_FIRST=on`, veredito node): a vaga do nó é do nó e o teto vale para as vagas do mini. Contar o nó muda a capacidade da frota e é decisão à parte.
- A raro de primeira vista não tem pool antes da claim (o dono de um domínio pode levá-la a uma crew), então a segurada paga claim e soltura a cada varredura; derivar o pool antes da claim (rig → builder) ficou fora. E a leitura que falha não é cacheada: cada raro candidata tenta de novo (até 20 s por chamada do `bd`).
- Raro já roteado antes da regra, e raro que o GATE devolve ao pool depois de uma reprovação (o gate carimba `gc.routed_to` por conta própria): continuam visíveis às sondas dos workers.
- `pilot-missing-route-watchdog` (HQ) e o empréstimo de dog só tocam P0/P1; raro nasce P3 (fatia 1), então ficam de fora.
