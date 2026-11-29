## Contents
- O que existe hoje
- Como ver o que as faixas fazem
- Dispensar um alarme (isto era normal)
- Ler a contagem antes/depois
- O que cada faixa entrega (mode: live)
- Instalar o tick do disco
- Onde fica cada coisa
- O que NÃO faz ainda

# Alarmes por faixa estatística (alarm-bands) · runbook

Bead-mãe ga-4mzkfj9 (Athos, 28/11). Fatia 1 (ga-qhs5frj): núcleo estatístico. Fatia 2a (ga-wagjc6w): leitor do `bands.yaml`, episódio, estado, silêncio 22-07 h e `tick` do disco em sombra. Fatia 2b (ga-75uvbfa): a entrega (diagnóstico de só leitura, mail, bead) e `mode: live`. **Fatia 2c (ga-7a3sf7u, este runbook)**: dispensar alarme, `status` e o relatório antes/depois. Fatia 3 (ga-85l5sa9): piloto no `gate-throughput-meter`.

## O que existe hoje
Limite fixo fala do **nível** («gate abaixo de 8,0/h»); a faixa fala de **mudança**: cada métrica é julgada contra o comportamento recente dela mesma. Hoje uma métrica anda sozinha, `disk_free_delta` (queda do espaço livre do volume do Dolt e do swap, MiB/h), em `mode: shadow`: o `tick` mede, julga, abre o episódio e **conta** o que uma rodada ao vivo teria entregue (`would_deliver` no ledger), sem mandar nada. Os pisos fixos do disco seguem agindo, intocados.
- Cada faixa age **uma vez por episódio**. Episódio abre na 1ª faixa ≥ 1σ e fecha depois de `recover_after_h` em faixa 0; faixa maior no mesmo episódio sobe (`escalate`), repetição só é contada. 1σ só vai ao log; 2σ e 3σ ficam **devidas** (`actions` por faixa).
- Silêncio `22-07` (BRT): métrica com `evaluate_in_silence: false` nem é julgada; com `true` (o disco) é julgada e só a entrega espera a manhã. Se o episódio se recupera antes de a entrega sair (o silêncio a segurou, ou o envio seguiu falhando), ele fecha com a linha `WARN: episódio … fechou sem entregar a faixa Nσ` e o evento `recover` do ledger leva `undelivered`.
- Série curta, constante, velha, vazia ou corrompida **nunca** vira «faixa 0»: sai `aprendendo`, `sem ponto novo`, `sem série` ou `WARN` (rc 1 quando é problema).

## Como ver o que as faixas fazem
Da raiz da cidade, `python3 -I packs/town-deltas/assets/scripts/bands.py <cmd>`:
- `check`: valida o `bands.yaml`. **rc 2 = inválido**: as faixas ficam inertes e a linha diz qual. Nunca «sem alarme».
- `tick --dry-run`: julga o que já foi medido; não mede, não grava, não entrega. `tick`: uma rodada de verdade (o launchd faz a cada 10 min); linhas `FAIXA`, `SILÊNCIO`, `DIAGNÓSTICO`, `BEAD`, `MAIL`, `WARN`. rc 0 feito · 1 problema que não se ignora (inclui o alarme que não saiu: mail que falhou, bead com nova tentativa pendente ou **desistida** (rc 1 uma vez, na rodada em que desiste), diagnóstico que não rodou por não saber o gasto ou não poder gravá-lo, linha rasgada no ledger, estado que não gravou depois da ação; a próxima rodada tenta de novo, menos a bead desistida) · 2 config inválida · 64 uso · 70 bug.
- `status`: **lê o estado, não julga a série**. Mostra o episódio aberto de cada métrica (faixa, o que já foi entregue, diagnóstico e bead com o motivo de não haver, quando não há) e as dispensas que ainda alargam a faixa. Sem episódio aberto, diz só isso (ou «sem estado gravado»): **nunca «em faixa»**, porque métrica nunca medida, ainda aprendendo, com o coletor parado ou em silêncio dá o mesmo estado. Quem diz se a série está em faixa é `tick --dry-run --metric <m>`. **rc 2** = estado que não pôde ser lido («não medido») ou cidade que não existe. `report` e `dismiss`: seções abaixo.
- Sombra: `grep would_deliver .gc/state/bands/ledger.jsonl`. Live: `grep -E '"ev": "(deliver|bead_open|diagnose_start)"' .gc/state/bands/ledger.jsonl`.

## Dispensar um alarme (isto era normal)
`bands.py dismiss --metric <métrica> --reason "<por que era normal>"` (o mail 2σ/3σ e a bead 3σ trazem o comando pronto, com o caminho e a cidade; troque o motivo). `--episode <id>` dispensa um dos 20 últimos episódios já fechados; sem ele, o que está aberto. O que acontece:
- o episódio fecha como dispensado e **tudo o que já existe na série deixa de ser alarme**: só ponto NOVO é julgado (os mesmos dados não abrem um 2º episódio); os pontos do episódio voltam para a base;
- a faixa daquela métrica fica mais larga: `widen_step` (0,25 = +25%) por dispensa dos últimos `widen_days` (30) dias, até `widen_max` (1,0 = o dobro). São chaves da métrica no `bands.yaml`;
- o motivo (mínimo 3 letras ou números; o texto de exemplo do comando é recusado) e quem dispensou ficam no ledger (`ev: dismiss`). Só o episódio **aberto** aceita o que já existe; dispensar um **fechado** devolve os pontos dele à base e alarga a faixa, sem aceitar a série atual (os pontos dele são velhos, e aceitar calaria um padrão que está se formando). A dispensa **não fecha a bead** do episódio: a mensagem diz o id e o ledger o guarda (`bead`), e quem a fecha é o Mayor;
- **rc 1 = recusou, nada mudou** (sem motivo, cidade que não existe, episódio que não existe ou já dispensado, estado ilegível ou corrompido, estado que não gravou, outra rodada em andamento: tente de novo). **rc 3 = a dispensa aconteceu, mas o ledger não gravou**: o estado mudou e o `report` não a conta; anote o motivo à mão. Dispensar não muda `mode` nem manda nada.

## Ler a contagem antes/depois
`bands.py report [--days 7]`: por métrica, **depois** = o que as faixas fizeram nos últimos N dias (episódios, avisos entregues, beads abertas, diagnósticos, dispensas; na sombra, as entregas que teriam saído) e **antes** = quantos avisos a regra fixa antiga mandou nos N dias até o **primeiro evento** da métrica no ledger (rodada em faixa não grava evento: isto não é «quando as faixas começaram»; sem evento nenhum, os últimos N dias). O «depois» diz de quando é o 1º evento do ledger, ou que não há nenhum: um zero ali não prova que alguma rodada aconteceu. Se o log do «antes» só começa depois do início da janela (rotação), o relatório avisa que o «antes» está subcontado. `--days` menor que 1 é erro de uso (rc 64). O «antes» lê o log do próprio vigia (`legacy_log` e `legacy_pattern` da métrica, caminho relativo à cidade) e diz quantas linhas com carimbo olhou e de que dia a que dia: um zero só vale ao lado disso. **Não medido** (log ou ledger ilegível, métrica sem `legacy_log`) nunca vira 0; ledger ilegível = rc 2. Para `disk_free_delta` o «antes» é uma **subcontagem declarada**: só os mails de CRITICAL do guarda de disco.

## O que cada faixa entrega (mode: live)
Pôr uma métrica ao vivo é um commit no `bands.yaml` (`mode: live`) e `bands.py check`. Faixa 2σ: diagnóstico + mail ao Mayor. Faixa 3σ: diagnóstico + **bead** + mail (por último, porque cita os dois).
- **Diagnóstico**: um `claude -p` sem **nenhuma** ferramenta (`--tools ""`), sem identidade (nenhuma variável `GC_*`, `BD_*` ou `BEADS_*` no ambiente), sem memória, e o `CLAUDE.md`/`AGENTS.md` da cidade fica de fora (os de pastas acima da cidade e o do usuário **não**: o `claude` ainda os lê); o motor lê os trechos de log que a métrica pede (`Driver.excerpts`) e os entrega como dado em `<conteudo_externo>`. Teto `max_per_day` por dia e `max_usd` por chamada; o gasto entra no ledger **antes** (sem gravar, não gasta). `BANDS_DIAGNOSE=0` desliga na hora.
- **Bead**: nasce **estacionada para o Mayor** (`pilot:no-auto-dispatch`, dono `gastown.mayor`) com o rótulo `bands:ep:<episódio>`; o motor procura esse rótulo antes de criar, então uma resposta perdida ou uma nova tentativa acha a bead em vez de abrir outra. Com `exec:auto` ou `story:approved` em `bead.labels` ela é despachada sozinha, e aí o texto do modelo **não** vai nela.
- **Mail** ao Mayor: sem carimbo se falhar, a próxima rodada tenta de novo; diagnóstico ou bead que falham não seguram o aviso. Mail e bead que falham são refeitos na rodada seguinte (a bead até `bead.max_attempts`); o diagnóstico que falha só é refeito enquanto a faixa continuar devida por causa de um deles (até `diagnose.max_attempts`); o que deu certo não repete. Ledger ilegível = nenhum gasto novo, mas o aviso sai (e a rodada dá rc 1, com a faixa ainda devida: o diagnóstico roda quando o ledger voltar a ler). Linha rasgada no ledger (escrita cortada) **conta como gasto** até alguém apagá-la à mão; a rodada avisa com `WARN`.

## Instalar o tick do disco
Decisão do Mayor (nada se carrega sozinho). Antes, `check` e `tick --dry-run`. Instalar: `cp packs/town-deltas/assets/bands-tick.plist ~/Library/LaunchAgents/com.gascity.bands-tick.plist && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.gascity.bands-tick.plist`. Conferir: `.gc/state/bands/series/disk_free_delta.jsonl` ganha uma linha a cada ~10 min. O volume lido é `/private/var/vm`, **sem queda para outro volume**; se a leitura falha, a rodada diz `WARN` e **não grava zero**. A base precisa de ~2,5 dias de leitura: até lá sai `aprendendo`.

## Onde fica cada coisa
- `packs/town-deltas/assets/scripts/bands.yaml`: o que se julga e como (versionado). Leitor estrito de subconjunto de YAML; o resto é recusado com a linha. Os blocos `diagnose` e `bead` valem para todas as métricas.
- `.gc/state/bands/<métrica>.json`: episódio aberto (diagnóstico, bead, avisos entregues) e histórico; corrompido vai para `.corrupt-<epoch>`; ilegível ou não gravável = **nenhuma ação** (rc 1). `ledger.jsonl` ao lado: trilha de auditoria. `series/<métrica>.jsonl`: leituras do coletor.
- Selftests (`python3 -I <arquivo>`): `bands.selftest.py` (núcleo), `bands_engine.selftest.py` (leitor, episódio, estado, sombra, coletor), `bands_delivery.selftest.py` (entrega e adaptadores, com `claude`, `bd` e `gc` falsos), `bands_dismiss.selftest.py` (dispensa, relatório, `status`, linha de comando e as lacunas herdadas da 2a/2b).

## O que NÃO faz ainda
- **`legacy_pattern` não aceita barra invertida** (o leitor do YAML a recusa): use classe de caractere, como `[(]` no padrão do disco.
- **A dispensa é por métrica, não por faixa**: alargar o σ vale para as três faixas da métrica; não existe «dispensar só o 2σ». Não existe «desdispensar»: o alargamento some sozinho depois de `widen_days`.
- **Não migra vigia nenhum**: o `gate-throughput-meter` segue com a regra fixa até a fatia 3, e a única métrica do `bands.yaml` segue em sombra. Nada foi carregado: **a 1ª rodada ao vivo, com o claude de verdade, é o teste de campo**.
