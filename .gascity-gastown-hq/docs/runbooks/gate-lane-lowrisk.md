# Via de baixo risco do gate (gate-lane-lowrisk) · runbook

## Contents

• O que é · Quando uma mudança é elegível · A amostra e o relatório · Desligar e ajustar · Onde ver · Acrescentar um painel ou uma palavra proibida · Limites (o que NÃO faz) · Travas

Decisão do Athos em 15/12 (grill no chat do Mayor, «Libera com amostra»), bead ga-8i21njd. A revisão por IA é o gargalo do gate (4–8 revisões por hora em 15/12) e o despacho de trabalho novo fica freado pelo modo foco enquanto o gate tem fila. Uma mudança **pequena** que só mexe em teste, documento ou painel interno, e que não toca dinheiro, mensagem a cliente, lead nem segredo, vai ao merge **sem revisor**; **1 em cada 5** dessas é revisada como hoje, para medir se algum defeito escapa.

## O que é
Uma terceira via de zero revisor, ao lado da fast-lane (só doc/teste, `gate-fastlane.lib.sh`) e do remerge. Código em `packs/town-deltas/assets/gate-lane-lowrisk.lib.sh`, ligado no `quality-gate-dispatcher.sh` por blocos próprios (`lowrisk-lib-load`, `lowrisk-decide`, `lowrisk-record`, `lowrisk-push-confirm`) mais o bypass de zero revisor, que aceita `GATE_LANE=lowrisk`. Passa pelo **mesmo** `gate_finalize_run` da fast-lane: coerência de conteúdo, full-suite do rig onde ela bloqueia, rebase no merge, confirmação no push. Os 6 hard checks (2b–2g, `gate-hard-checks.sh`) já rodaram no guard em toda submissão, antes do dispatcher.
Como a fast-lane, **só concede** (nunca reprova): «não» e «não consegui saber» têm o mesmo desfecho, o gate normal, e uma recusa não escreve nenhuma variável de lane.

## Quando uma mudança é elegível
Tudo de uma vez, com evidência positiva:
- **Tamanho**: no máximo **50 linhas alteradas** (adicionadas + removidas, testes e docs contam). `GATE_LOWRISK_MAX_LINES`, de 1 a 500.
- **Arquivos**: todos são painel interno, teste ou documento, e **pelo menos um é painel**. Doc/teste sozinho é território da fast-lane: se ela recusou (interruptor desligado, scan achou algo, teste falhou), esta via **não** concede o que ela recusou (`no-panel-file`).
  - *Painel* é uma lista positiva, exata e por rig (`gate_lowrisk_path_class`). Hoje: `daemons/painel_visibilidade.py` do `whatsapp_automation`. Outro rig, rig desconhecido, cópia em outro diretório: não é painel.
  - *Doc* e *teste* são as classes da fast-lane. Prompt, `CLAUDE.md`, config, README aninhado e qualquer coisa que nenhuma lista nomeia não passam.
- **Nunca** (barra sempre, mesmo dentro do histórico de commits): caminho que nomeia **dinheiro** (pagamento, Pix, crédito, recarga, cobrança, fatura, boleto), **mensagem a cliente** (whapi, WhatsApp, envio, e-mail, SMS, campanha, template, follow-up, voicebot), **lead** (funil, classificação, Pipedrive, contato, proprietário, CPF/CNPJ, agenda) ou **segredo** (credencial, token, senha, `.env`, chave). Lista em `gate_lowrisk_never_class`, com um caso de teste por palavra, e comparada com a lista de risco da task-rapida (o que ela tem de dinheiro, mensagem e dado de cliente, esta tem também).
- **Conteúdo**: o scan da fast-lane (número de 8+ dígitos, credencial) no diff líquido, em cada commit e na mensagem de cada commit. Nas linhas **adicionadas** do painel: nenhuma chamada para fora (`requests`, `urlopen`, `socket`, e-mail), nenhuma escrita em disco ou banco, nenhum `subprocess`/`eval`/`exec`, nenhum alcance de código por nome (`getattr`, `importlib`, `__class__`...), nenhuma leitura de segredo, nenhum `\r`, nenhuma continuação por barra, e **só import de uma lista curta** de módulos que não agem para fora (`json`, `re`, `datetime`, `collections`...).
- **Testes**: todo teste alterado que tem runner roda e sai 0 (ambiente limpo, como na fast-lane); teste sem runner (js/ts/go) não é concedido.
- **Interruptor** `.gc/gate-lowrisk.off` ausente e `GATE_LOWRISK_ENABLED` igual a 1. Perguntado na decisão **e** de novo no push.
- **Sorteio por último**: `cksum(id da bead) mod 5` diferente de 0. Só mudança que já era elegível entra na amostra, e o sorteio é estável: a mesma bead cai sempre do mesmo lado, em qualquer varredura ou re-enfileiramento.

A ordem no dispatcher: fast-lane, **esta via**, task-rapida. Uma concessão deixa a task-rapida sem o que decidir; uma recusa (a amostrada inclusive) deixa a task-rapida decidir como decidiria sem esta via, então a mudança amostrada é revisada exatamente como seria antes.

## A amostra e o relatório
`python3 packs/town-deltas/assets/gate-lane-lowrisk-report.py [--days 7] [--json]` (somente leitura, lê `.gc/quality-gate.jsonl`):
- **elegíveis** = concedidas + amostradas; das concedidas: mergeadas, recusadas pelo merge, sem desfecho;
- **amostra**: PASS, FAIL do revisor, falha de merge depois de PASS (não é veredito sobre o código: fica **fora** do denominador), sem veredito;
- **% de FAIL na amostra** = FAILs do revisor / (PASS + FAILs do revisor), com o denominador à vista. Um FAIL na amostra é um defeito que a via teria deixado passar se o sorteio não o tivesse pegado;
- **estimativa de defeitos que escaparam** = esse % x as concedidas que entraram. É **estimativa**, e ruidosa em amostra pequena (o texto avisa abaixo de 20 vereditos). Sem veredito na amostra o número é *desconhecido*, nunca 0%.

Log ilegível é exit 2 (nunca «zero decisões»); linha cortada é contada e avisada; varredura DRY_RUN fica de fora; um marker decidido duas vezes é uma mudança só (vale a última decisão). O tally semanal (`gate-lane-tally.py`) conta as concessões à parte (`lr_granted`) e remete a este relatório.

## Desligar e ajustar
- **Parar a via agora**: `touch $GC_CITY/.gc/gate-lowrisk.off`. Vale na próxima varredura (o dispatcher é processo novo a cada uma) e também para o que já foi concedido e ainda não foi empurrado (a confirmação do push pergunta de novo). Voltar: apagar o arquivo. Não precisa recarregar launchd.
- Variáveis: `GATE_LOWRISK_ENABLED` (1 liga; qualquer outro valor, **vazio inclusive**, desliga), `GATE_LOWRISK_MAX_LINES` (padrão 50, 1–500), `GATE_LOWRISK_SAMPLE_EVERY` (padrão 5, 1–10; **1 amostra tudo, o que na prática desliga a via**), `GATE_LOWRISK_COMMIT_MAX` (padrão 30). `MAX_LINES` ou `SAMPLE_EVERY` ilegível não vira padrão silencioso: a decisão recusa com `cap-invalid`; `COMMIT_MAX` ilegível volta ao 30 (como na fast-lane), nunca a «sem limite». São variáveis do ambiente do dispatcher (launchd): mudar uma exige recarregar o job. O arquivo-interruptor não.
- Quer mais cautela sem desligar? `GATE_LOWRISK_SAMPLE_EVERY=2` revisa metade (mesma ressalva: recarregar o job).

## Onde ver
- Log do dispatcher: `Lane: lowrisk — low-risk lane: ...` na concessão, `Low-risk lane (ga-8i21njd): <código> — <motivo>` em toda decisão, `Low-risk lane (ga-8i21njd): branch=... Finalizing with ZERO reviewers` no merge.
- Marker: `gate.lane=lowrisk`, `gate.lane_reason`, `gate.lr_code`.
- `.gc/quality-gate.jsonl`: um evento `gate_lowrisk` por decisão (`decision` granted | sampled | refused, `code`, `draw`, `lines`) e o `dispatcher_complete` da rodada, com `lane: lowrisk` e `reason: lowrisk_mechanical_checks_no_llm_review`.
- Revogada no push (o diff mudou, a chave foi acionada): `failed_lane_revoked`, o mesmo resultado da fast-lane. Re-enfileira para o gate normal, nunca reprova, e o motivo diz «low-risk lane granted, then revoked at the push».
- Os códigos de recusa e seus textos: `gate_lowrisk_codes` (o selftest trava lista e casos juntos).

## Acrescentar um painel ou uma palavra proibida
Qualquer mudança nas listas é uma mudança em arquivo de política do gate: `gate-lane-*` é política por nome, então nem esta via nem a fast-lane a concedem, e ela vai a um revisor.
- **Painel novo**: uma linha no `case` de `gate_lowrisk_path_class` (rig + caminho exato) e casos no selftest (concede, outro rig não concede, a palavra proibida ganha). Só entra código que **lê e desenha**; se o arquivo envia, grava ou chama algo, não é painel desta via.
- **Palavra proibida**: em `gate_lowrisk_never_class`, na categoria certa, com o caso de teste. Na dúvida, acrescente: uma palavra a mais só manda mais mudança ao revisor.
- **Lista de imports** do painel (`_gate_lr_bad_import`) e **famílias de chamada proibida** (`_gate_lr_content_families`): idem, com caso de teste que falha antes.

## Limites (o que NÃO faz)
- **Não prova que a mudança está certa.** Nenhum revisor leu o diff. O que sobra de rede: os 6 hard checks do guard, o scan, os testes alterados, a coerência de conteúdo do merge, e depois do fato a amostra e o interruptor.
- **No `whatsapp_automation` a full-suite do rig, pelo que o próprio dispatcher documenta (wa-t6eoz: 45 a 60 min contra um orçamento de 600 s, então as duas rodadas estouram), não consegue bloquear um merge.** Por isso «testes do rig» não é pré-condição de elegibilidade nem rede ali; quem cobre é o que está acima. A amostra é a medição de verdade, não enfeite. (Se o rig passar a ter uma full-suite que bloqueia, ela entra sozinha: o merge é o mesmo `gate_finalize_run`.)
- **O painel é código executável.** O check de conteúdo é uma rede de nomes e formas de linha, não um parser Python; quem quiser contorná-la de má-fé consegue. A gate modela erro de worker, não worker hostil. Cada rodada de revisão de segurança achou mais uma diferença entre ler *linhas* e ler *Python* (`+++` que parece cabeçalho de diff, `;`, `\r`, continuação por barra) e cada uma virou caso de teste. O conserto de raiz é um `ast` sobre o arquivo na base e no head (os imports que o diff **adiciona**, como o interpretador os vê); fica como próximo endurecimento se a amostra mostrar escape.
- Só o painel nomeado concede hoje. Outros painéis (admin, dashboards de outros rigs) entram um a um, depois de alguém conferir que só leem.
- Não toca a fast-lane nem a task-rapida; não restaura a lane na fase C (a via finaliza no mesmo processo que decide, como a fast-lane).

## Travas
`gate-lane-lowrisk.selftest.sh` (git real, bash 3.2 do daemon: funções puras, cada código de recusa, o interruptor, a confirmação no push, o registro, os blocos do dispatcher e onde ficam), `gate-lane-lowrisk-report.selftest.sh` (o relatório contra um log de contas conhecidas), os casos novos do `gate-lane-tally.selftest.sh` e o drift guard do `gate-remerge-wiring.selftest.sh` (o bypass de zero revisor passou a aceitar `lowrisk`). Todo caso de recusa foi visto falhar antes de existir o código que o recusa.
