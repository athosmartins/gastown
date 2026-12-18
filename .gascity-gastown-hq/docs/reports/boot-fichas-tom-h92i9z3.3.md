# Tom das instruções e fichas até a 1ª ação útil do boot — base "antes" (ga-h92i9z3.3)

## Contents

• 1. A hipótese · 2. O que mudou no prompt · 3. O que o medidor mede
• 4. Base "antes" (ledger vivo, 18/12 22:00Z, janela de 7 dias) · 5. Controle A/A
• 6. Como medir o "depois" · 7. Limites e confusões

## 1. A hipótese

Palestra do Yegge ("Trash Mountain", épico ga-h92i9z3, frente 4): instrução em tom de ameaça (🚨, PROIBIDO, ❌, caixa alta) faz o agente gastar fichas validando o ambiente e ficar tímido. Esta história troca o tom por contexto de antecessor + handoff e mede as fichas até a 1ª ação útil do boot, antes e depois. **Esta entrega traz a mudança e a base "antes". O "depois" só existe com ≥ 72 h de prompt novo no ar (seção 6); até lá a hipótese segue NÃO MEDIDA, não confirmada.**

## 2. O que mudou no prompt

Só no fragmento `packs/town-deltas/template-fragments/town-deltas.template.md` (renderizado em todo agente): intro, REGRA Nº 1–4 e AUTONOMIA. Mesmas regras, mesmos números, mesmos comandos, mesmos títulos fixados (pinned por testes e pelo manifesto). Mudou o tom: sai 🚨 / PROIBIDO / ❌ / SEMPRE / OBRIGATÓRIO / caixa alta enfática, entra a origem de cada regra ("vêm de agentes que passaram por aqui antes de você", "O que produziu esta regra", "Medido em 14/08") e o que fazer em vez do que não fazer.

Contagem pelo próprio medidor (`boot-token-meter.py tone --rev <base> --rev WORKTREE --by-section`; texto renderizado, sem comentários `{{/* */}}`):

| | base (34a56241b) | depois | Δ |
|---|---|---|---|
| marcas de ameaça (total) | 133 | 109 | −24 |
| intro (`td:core:intro`) | 1 | 0 | |
| REGRA Nº 1 (`rule-1`) | 7 | 0 | |
| REGRA Nº 2 (`rule-2`) | 5 | 0 | |
| REGRA Nº 3 (`rule-3`) | 8 | 1 | uma sobra de propósito: o texto literal da UI `"⚠️ ninguém escreveu o que você precisa fazer"` |
| REGRA Nº 4 (`rule-4`) | 3 | 0 | |
| AUTONOMIA (`autonomy`) | 1 | 0 | |
| bytes do fragmento renderizado | 117.249 | 117.341 | +92 (+0,08%, ≈ +63 fichas estimadas) |

Não foram tocadas as seções de guarda de dano (`rm-rf-safe-clean`, `cloudstorage-hang`, `secrets`, `dano-ao-vivo`, `worktree-commit-hygiene`, `pool-probe-script`) nem as de papel (`witness-startup`, `engine-window-patch`, `mockup-s3`...): ali a ênfase carrega semântica fixada e mexer sem medir o "depois" desta primeira leva seria trocar duas variáveis de uma vez. Se o "depois" mostrar efeito, a segunda leva é por essas seções.

## 3. O que o medidor mede

`packs/town-deltas/assets/boot-token-meter.py first-action`:

| termo | regra |
|---|---|
| fichas | entrada nova + saída + escrita de cache (cache-read fica à parte: não pesa no teto). |
| 1ª ação útil | o 1º `claim` de bead da sessão (ledger SCHEMA 4: `claims[0]`). Tudo antes dele cai no balde `_pre`. |
| âncora | sessão com claim. `via=claim` = claim feito pelo agente; `via=ref` = bead pré-atribuída (worker de pool: âncora mais fraca, vale como o spawn). `--strict` descarta `via=ref`. |
| fora, contado por lado | `sem_ancora`, `pre_ausente`, `pre_ilegivel`, `msgs_sem_ts`, `schema_antigo`, `sem_data`: nenhuma entra na mediana, todas aparecem na saída. |
| veredito | mediana DEPOIS − ANTES com IC 95% por bootstrap (B=1000, semente fixa 20261218): lado sem sessão ancorada = **NÃO MEDIDO**; n < 30 num lado = **dados insuficientes**; IC todo < 0 = **menos fichas**; todo > 0 = **mais fichas**; senão **sem diferença detectável**. Duas métricas, cada uma com veredito: **fichas** e **turnos** até a 1ª ação. |

Por que turnos além de fichas: ~1/4 das sessões de dog bootam em 15–20 mil fichas (cache do prompt quente) e o resto em ~80 mil (frio): a distribuição é bimodal e a mediana de fichas oscila conforme a mistura. Turnos até a 1ª ação não depende do cache e é onde "validar o ambiente" apareceria como comportamento.

## 4. Base "antes" (ledger vivo, 18/12 22:00Z, janela de 7 dias)

57.302 linhas lidas, 0 ilegíveis. Fichas novas até o 1º claim, só sessões com âncora:

| papel | n | mediana | p90 | turnos (med) | via_ref | fora (sem âncora) |
|---|---|---|---|---|---|---|
| dog | 457 | 80.280 | 104.295 | 4 | 20 | 504 |
| wa-worker | 1.325 | 107.149 | 132.526 | 2 | 863 | 338 |
| ps-worker | 112 | 111.114 | 128.075 | 2 | 58 | 12 |
| crew | **NÃO MEDIDO** | | | | | 18 (nenhuma sessão com claim) |

Com `--strict` (só claim feito pelo agente): dog n=437 mediana 80.280; wa-worker n=462 mediana 110.988 (p90 203.254); ps-worker n=54 mediana 113.824. **Crew não tem âncora na janela**: 0 sessões de crew com claim registrado (18 sem âncora), então a métrica de fichas até o 1º claim não existe para ela. Não é zero, é lacuna: medir a crew pede outra âncora (1ª escrita/commit) e fica fora desta história.

## 5. Controle A/A

Mesma ferramenta, com o corte posto onde nada mudou (janelas de 2 dias): dog, cortes 14/12 e 16/12 12:00Z → "sem diferença detectável" nos dois (diferença de medianas +1,1 mil e −1,1 mil). wa-worker idem (−1,7 mil e +0,7 mil). ps-worker "dados insuficientes" (n < 30 num lado). O IC do dog é largo (chega a dezenas de milhares de fichas) por causa da bimodalidade acima: **um "depois" só é lido como efeito se o IC ficar inteiro de um lado do zero**; mediana menor sem IC não vale.

## 6. Como medir o "depois"

1. Hora do deploy do fragmento novo = `CUTOVER` (ISO com fuso, UTC): a do merge/deploy da história, conferida no log do gate.
2. Esperar ≥ 72 h e ≥ 30 sessões ancoradas por lado e por papel (o dog junta isso em ~1 dia; ps-worker é o mais lento).
3. Rodar:

```
python3 -I packs/town-deltas/assets/boot-token-meter.py first-action --cutover <CUTOVER> --window-days 7 --por-dia
python3 -I packs/town-deltas/assets/boot-token-meter.py first-action --cutover <CUTOVER> --window-days 7 --strict
python3 -I packs/town-deltas/assets/boot-token-meter.py tone --rev <sha-base> --rev WORKTREE --by-section
```

4. Ler os dois vereditos por papel (fichas e turnos). Registrar na bead de medição o que saiu, inclusive "sem diferença detectável": é resposta válida e fecha a hipótese como não confirmada para esta leva.

## 7. Limites e confusões

* **Outras mudanças de prompt na mesma janela.** O "depois" mistura tudo que mudou no fragmento e nos overlays entre `CUTOVER − 7 d` e `CUTOVER + 7 d`. Antes de concluir, listar `git log -- packs/town-deltas/template-fragments packs/town-deltas/claude-overlays` nessa janela e dizer quais mudanças andaram juntas (ex.: contexto enxuto do Mayor, ga-nx5cqvk.6, só afeta o Mayor).
* **Boot de pool vs 1ª ação.** `via=ref` mede "tokens até o claim registrado", e o claim do worker de pool já veio pré-atribuído: a âncora é o spawn. Serve para comparar antes/depois no mesmo papel, não para comparar papéis entre si.
* **Fichas do prompt não são o alvo.** O fragmento ficou +92 bytes (+0,08%). Se o "depois" cair, é comportamento (menos turnos/validações), não prompt menor.
* **Dia 15/12 do dog** (n=40, mediana 28 mil) destoa dos demais dias (78–81 mil) sem causa achada: o medidor mostra com `--por-dia`; não foi excluído.
* **A medição de tom conta marcas, não o efeito delas.** Marca de ameaça ≠ timidez: a ferramenta mede o que mudou no texto, e o `first-action` mede se o comportamento mudou. Só o 2º responde a hipótese.
