# Leitor do A/B de janela de contexto (ctx-ab-report) · runbook

## Contents

• O que é · Como rodar · Como ler · O que NÃO mede · Leitura de 17/12 (retrato datado) · Por que a 1ª leitura à mão errou

Bead ga-evyp9le.2 (épico de tokens ga-evyp9le). Somente leitura: não abre bead, não manda nada, não toca em `.gc/context-ab.conf`. Lê o A/B que `claude-ctxcap-ab.sh` (ga-55vrxw) roda desde 05/10 nos pools `gastown.dog`, `wa-worker` e `ps-worker`: cada lançamento sorteia `treat` (`--autocompact 200000`) ou `control` (automático).

## O que é
`scripts/ctx-ab-report.py` junta três fontes pelo uuid da sessão e pelo id da bead:
- `.gc/logs/claude-lowprio.log`: a linha `CTX-AB arm=… uuid=…` de cada lançamento (uuid = `sid` do ledger).
- `.gc/token-ledger/sessions.jsonl`: tokens por sessão e por bead (leitura de cache, escrita, saída, turnos).
- `.gc/quality-gate.jsonl`: veredito do gate; 1ª tentativa = o 1º veredito real da bead (mesma definição do `gate-refusal-meter.py`).

## Como rodar
`python3 -I scripts/ctx-ab-report.py [--since AAAA-MM-DD] [--json]` (padrão: 14 dias; ~1 s). Bateria: `python3 -I scripts/ctx-ab-report.selftest.py` (8 testes; 11 mutantes do leitor, todos mortos). Saída 2 = «NÃO SEI»: uma das três entradas está ausente, ilegível ou sem linha útil, e nada foi contado (nunca vira zero).

## Como ler
- **Por papel x braço:** contexto relido por turno (`cache_read / turnos`) e custo por turno, em unidades de preço (entrada = 1; leitura de cache 0,1; escrita 1h 2; saída 5). Sessão com menos de 3 turnos fica de fora.
- **Por bead, intent-to-treat:** a bead pertence ao braço da sessão MAIS ANTIGA que a tocou (o sorteio que produziu a 1ª entrega), mesmo que a correção caia no outro braço. O custo da bead soma TODAS as sessões que a tocaram, então a correção é paga pelo braço que a causou.
- **Guarda:** diferença de aprovação na 1ª tentativa (treat − control) com z de duas proporções; `queda significativa` quando z ≤ −1,96, `NÃO CONCLUSIVO` quando um braço tem menos de 30 beads, `sem dado` abaixo de 5.
- **LACUNAS:** linha ilegível, veredito sem bead/hora, uuid sorteado em dois braços (fora da conta). Nada é descartado em silêncio.

## O que NÃO mede
- **O revisor do gate fica fora do custo da bead** (o ledger não o separa por bead). Estimativa à parte, 15/11–17/12: ~0,36 M por veredito, contra ~0,84 M de economia por bead no builder, então cada recusa a mais custa pouco em token; o preço está na latência e na meta de 1ª tentativa, não no custo.
- **Não mede qualidade além do primeiro veredito** (conserto, retrabalho depois do merge).
- **O número «80%» do aceite** (ga-evyp9le.2) está sem referência escrita: absoluto (nenhum braço chega lá: 73,0% e 63,9%) ou relativo ao `control`. O leitor mostra o delta contra o `control`; quem decide a leitura é o Mayor.

## Leitura de 17/12 (retrato datado; rode de novo antes de agir)
`--since 2026-11-15`, 727 beads em `control` e 720 em `treat`:
- Contexto por turno no `wa-worker`: 269 k (control) → 118 k (treat). Média da cidade ≈ 184 k porque o sorteio é 50/50.
- Custo por bead: −18,8% no `treat`; por aprovada na 1ª tentativa: −7,2%.
- 1ª tentativa: 73,0% (control) → 63,9% (treat), −9,2 pp, z = −3,75: queda significativa. Desde 05/10 o gap é menor (66,7% → 62,8%) e na última semana (`--since 2026-12-10`, 314 × 301 beads) também: 77,7% → 74,1%, −3,6 pp, z = −1,05, sem queda significativa; o sentido é o mesmo nas três janelas, a magnitude varia, então a conclusão abaixo é «provável», não «provada».
- Conclusão: a janela de 200 k economiza token de verdade (−15% a −19% por bead nas três janelas) e provavelmente custa aprovação (−3,6 a −9,2 pp). Subir `treat_pct` para 100 com essa janela arrisca levar a cidade abaixo dos 70% do programa ga-ufskhy; a decisão é do Mayor.

## Por que a 1ª leitura à mão errou
Ela só punha a bead num braço quando TODAS as sessões de builder caíam nele. Bead que precisou de correção (2ª sessão, outro sorteio) virou «mixed» e fechou com ~20% de aprovação; as que passaram de primeira, com uma sessão só, ficaram nos braços. Resultado: 74,6% × 73,1%, quase empatado. O intent-to-treat não tem esse filtro, e é o que o script faz.
