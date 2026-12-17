# Leitor do A/B de janela de contexto (ctx-ab-report) · runbook

## Contents

• O que é · Como rodar · Como ler · O que NÃO mede
• Leitura de 17/12 (retrato datado; rode de novo antes de agir) · Por que a 1ª leitura à mão errou

## O que é
`scripts/ctx-ab-report.py` junta três fontes pelo uuid da sessão e pelo id da bead:
- `.gc/logs/claude-lowprio.log`: a linha `CTX-AB arm=… uuid=…` de cada lançamento (uuid = `sid` do ledger).
- `.gc/token-ledger/sessions.jsonl`: tokens por sessão e por bead (leitura de cache, escrita, saída, turnos).
- `.gc/quality-gate.jsonl`: veredito do gate; 1ª tentativa = o 1º veredito real da bead (mesma definição do `gate-refusal-meter.py`).

## Como rodar
`python3 -I scripts/ctx-ab-report.py [--since AAAA-MM-DD] [--json]` (padrão: 14 dias; ~1 s). Bateria: `python3 -I scripts/ctx-ab-report.selftest.py` (17 testes; 11 mutantes rodados em 17/12 — limiar do z, ordem de «sem hora», atribuição pós-veredito, contagem de lacunas, desempate de veredito pela ordem do arquivo —, todos mortos). Saída 2 = «NÃO SEI»: uma das três entradas está ausente, ilegível ou sem linha útil, e nada foi contado (nunca vira zero).

## Como ler
- **Por papel x braço:** contexto relido por turno (`cache_read / turnos`) e custo por turno, em unidades de preço (entrada = 1; leitura de cache 0,1; escrita 1h 2; saída 5). Sessão com menos de 3 turnos fica de fora.
- **Por bead, intent-to-treat:** a bead pertence ao braço da sessão inscrita MAIS ANTIGA que a tocou (o sorteio que produziu a 1ª entrega), mesmo que a correção caia no outro braço. **Só vale se essa sessão começou ANTES do 1º veredito:** se a sessão da 1ª entrega não foi inscrita (ou não está no ledger), a mais antiga inscrita é uma sessão de correção, o sorteio dela não é o da 1ª entrega, e a bead fica fora dos dois braços e entra na LACUNAS (sessão sem hora conta como desconhecida). O custo da bead soma TODAS as sessões que a tocaram, então a correção é paga pelo braço que a causou.
- **Guarda:** diferença de aprovação na 1ª tentativa (treat − control) com z de duas proporções; `queda significativa` quando z ≤ −1,96, `NÃO CONCLUSIVO` quando um braço tem menos de 30 beads, `sem dado` abaixo de 5.
- **LACUNAS:** linha ilegível (ledger, log do gate, ou linha `CTX-AB` do lançador com formato diferente), veredito sem bead/hora (hora vazia ou que não seja `AAAA-MM-DDTHH:MM:SSZ` conta aqui e não vira o 1º veredito), uuid com braço ou template em conflito (fora da conta), beads sem sessão inscrita antes do 1º veredito. Nada é descartado em silêncio. Sessão inscrita sem hora (ou com hora que não é um horário) fica fora das médias de contexto (o cabeçalho diz quantas). Dois vereditos da mesma bead com a mesma hora: vale o que está antes no arquivo (desempate por `(ts, linha)`, igual ao `gate-refusal-meter.py`, então os dois leitores escolhem o mesmo 1º veredito).

## O que NÃO mede
- **O revisor do gate fica fora do custo da bead** (o ledger não o separa por bead). Estimativa à parte, 15/11–17/12: ~0,36 M por veredito, contra ~0,84 M de economia por bead no builder, então cada recusa a mais custa pouco em token; o preço está na latência e na meta de 1ª tentativa, não no custo.
- **Não mede qualidade além do primeiro veredito** (conserto, retrabalho depois do merge).
- **O número «80%» do aceite** (ga-evyp9le.2) está sem referência escrita: absoluto (desde 15/11 nenhum braço chega lá: 77,7% no `control` e 68,0% no `treat`; só o `control` da última semana passa, 81,9%) ou relativo ao `control`. O leitor mostra o delta contra o `control`; quem decide a leitura é o Mayor.

## Leitura de 17/12 (retrato datado; rode de novo antes de agir)
Rodado às 15:23Z, já com a exclusão das beads cuja sessão inscrita mais antiga é posterior ao 1º veredito (86 beads em `--since 2026-11-15`; 188 desde 05/10; 28 na última semana). `--since 2026-11-15`: 685 beads em `control` e 678 em `treat`:
- Contexto por turno no `wa-worker`: 269 k (control) → 118 k (treat). Média da cidade ≈ 184 k porque o sorteio é 50/50. (Não depende da atribuição por bead.)
- Custo por bead: −18,7% no `treat`; por aprovada na 1ª tentativa: −7,1%.
- 1ª tentativa: 77,7% (control) → 68,0% (treat), −9,7 pp, z = −4,01: queda significativa. Desde 05/10 (1.153 × 1.168 beads) o gap é menor: 72,3% → 67,6%, −4,8 pp, z = −2,51, também significativo. Na última semana (`--since 2026-12-10`, 299 × 290 beads): 81,9% → 77,2%, −4,7 pp, z = −1,42, sem queda significativa. O sentido é o mesmo nas três janelas, a magnitude varia, então a conclusão abaixo é «provável», não «provada».
- Conclusão: a janela de 200 k economiza token de verdade (−16% a −21% por bead nas três janelas; −7% a −16% por aprovada na 1ª) e provavelmente custa aprovação (−4,7 a −9,7 pp). Subir `treat_pct` para 100 com essa janela arrisca derrubar a 1ª tentativa; a decisão é do Mayor.

## Por que a 1ª leitura à mão errou
Ela só punha a bead num braço quando TODAS as sessões de builder caíam nele. Bead que precisou de correção (2ª sessão, outro sorteio) virou «mixed» e fechou com ~20% de aprovação; as que passaram de primeira, com uma sessão só, ficaram nos braços. Resultado: 74,6% × 73,1%, quase empatado. O intent-to-treat não tem esse filtro, e é o que o script faz.

A 1ª versão do script tinha a mesma falha por outro caminho (reprovada no gate, 17/12): quando a sessão da 1ª entrega não estava inscrita, a mais antiga inscrita era a sessão de correção depois de um FAIL, e a bead era creditada ao braço sorteado para ESSA sessão de correção. O leitor agora exige que a sessão comece antes do 1º veredito; sem isso a bead fica fora e aparece na LACUNAS. Efeito medido: os números absolutos subiram (73,0% → 77,7% no `control`, 63,9% → 68,0% no `treat`); o delta quase não mexeu.
