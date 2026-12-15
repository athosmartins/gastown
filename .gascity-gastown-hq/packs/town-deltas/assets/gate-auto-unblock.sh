#!/usr/bin/env bash
# gate-auto-unblock.sh — tira o PORTEIRO HUMANO da trava do gate (ga-stu930).
#
# DECISÃO DO ATHOS (2026-08-15, textual):
#   "a trava é boa, o que questiono é a parte HUMANA. os agentes / você
#    têm que ser capazes de se auto destravarem e conduzir uma bead até
#    ela estar live depois que ela chega em 'aprovadas'"
#
# O DISJUNTOR FICA. Parar repetição cega depois de N reprovações é certo:
# 4 falhas na mesma função não são detalhe errado, é abordagem errada.
# O que sai é a exigência de um humano abrir a porta — porque medido em
# 2026-08-15, 8 de 14 beads que bateram na trava seguiam presas, algumas
# há uma semana. Trava sem porteiro é alçapão.
#
# ⚠️ ESTE SCRIPT NÃO DECIDE MÉRITO TÉCNICO. Ele aplica R1–R4, que são
# verificações mecânicas sobre o estado do git e do veredito. Quando
# nenhuma decide, ele PARA e escala (R5) — com o motivo escrito. Um
# auto-destravador que "acha" que o código está bom seria pior que a
# trava humana, não melhor.
#
# ────────────────────────────────────────────────────────────────────
# AS REGRAS, extraídas dos 8 destraves feitos à mão em 2026-08-15.
# Cada uma é o registro de uma decisão real, não uma hipótese:
#
#   R1  SEM TRABALHO → trava órfã.
#       Sem branch no remoto E sem commit próprio ⇒ não há o que revisar.
#       Limpa os labels de gate e devolve à fila.
#       (5 dos 8 casos: ga-ih4ma, ga-oko5c, ga-i0l8g, ga-aw0db, ga-avvu2)
#
#   R2  BRANCH MUDOU depois da reprovação → re-gatear direto.
#       O veredito velho fala de código que não existe mais.
#       (caso ga-nrkh92: o conserto já estava lá, e melhor que o pedido —
#        um trap EXIT cobrindo toda saída, vs o rm num ponto só)
#
#   R3  BRANCH IGUAL + veredito nomeia arquivo/mudança → trabalho
#       delimitado. Redespacha COM a instrução extraída do veredito.
#       (caso wa-uknuq: faltava UM teste, nomeado no próprio veredito)
#
#   R4  N falhas na MESMA função/mesma pergunta → escala de ESCOPO,
#       não de pessoa: exige conserto de classe + teste estrutural.
#       (caso wa-n46ay: produziu o melhor resultado do dia — um teste
#        que trava a FORMA do código e impede a 5ª rodada)
#
#       ⚠️ (ga-dv2gk, 2026-09-02): fails (gate-sha-failed:* contado sobre
#       $labels) só CRESCE — nunca prova por si só que há trabalho novo
#       desde a última vez que R4 agiu. Sem memória de "já escalei isto",
#       R4 reagia a CADA varredura enquanto fails ficasse ≥3, e algo FORA
#       deste script (o próprio portão) reaplicava gate:needs-human entre
#       varreduras — então um bead com ZERO commit novo era destravado e
#       recomentado a cada 20min, indefinidamente (medido: wa-klhib, 6
#       ciclos em 8h, nenhum avanço real — família "alerta que só
#       cresce", mesma classe que ga-9e0j8 já resolveu para R5, só que R5
#       usa cooldown de TEMPO e aqui o discriminador certo é ESTADO: um
#       commit novo que falhe de novo ainda tem que poder reescalar, o
#       que um cooldown de tempo atrasaria sem motivo). Agora R4 só age
#       de novo quando o tip da branch MUDOU desde a última vez que agiu
#       nesta bead — ver r4_already_acted()/mark_r4_acted() abaixo.
#
#   R5  Nada decidiu → escala, dizendo por que R1–R4 não bastaram.
#       Exceção rara. Sem o "por quê", vira a trava velha de novo.
#
#       ⚠️ (ga-9e0j8, 2026-08-18): R5 é a ÚNICA regra que não muta
#       nenhuma label — R1-R4 chamam strip_lock, que tira o bead do
#       filtro gate:needs-human* da PRÓXIMA varredura de main(); R5 não
#       tem esse freio natural. Sem cooldown, decide() devolvia o MESMO
#       R5|why sweep após sweep, e o bloco R5 postava um comentário
#       IDÊNTICO toda vez — medido: 60+ comentários idênticos em ~20h
#       numa bead real (wa-wpbfi), sem nunca virar algo acionável (quem
#       lê aprende a ignorar — mesma classe de dano que watchdog-fatigue
#       já causou nesta cidade, só que ao contrário: repetição sem sinal
#       novo em vez de alerta que só cresce). R5 agora passa por
#       r5_alert_eligible() antes de postar — mesmo idioma de cooldown de
#       gate-merge-survival-sweep.sh / gate-needs-human-divergence-
#       sweep.sh (stamp por bead, LOUD mas não spam): continua
#       re-escalando enquanto ninguém resolver, só que a cada
#       R5_ALERT_COOLDOWN (6h por padrão) em vez de a cada sweep, com um
#       contador de tentativa visível no comentário. O stamp só é gravado
#       por mark_r5_alerted(), chamado DEPOIS que note() confirma que o
#       comentário foi postado de verdade (ga-woesw) — uma falha de bd
#       comment não pode consumir o cooldown sem nunca ter escalado nada.
#
# ────────────────────────────────────────────────────────────────────
# ⚠️ AS SETE VARIANTES (medidas 2026-08-15) — "needs-human" é SETE
# estados diferentes achatados sob um prefixo. Tratar como um só manda
# ao Athos o que é técnico, e tenta resolver sozinho o que é dele:
#
#   gate:needs-human                      genérico            → R1–R5
#   gate:needs-human:technical            decisão técnica     → R1–R5
#   gate:needs-human:branch-content-mismatch  vínculo errado  → R1–R5
#   gate:needs-human:partial-delivery     entrega parcial     → R1–R5
#   gate:needs-human:refused              pool recusou        → NÃO TOCA
#   gate:needs-human:on-device            precisa do aparelho → NÃO TOCA
#   gate:needs-human:product              decisão do ATHOS    → NÃO TOCA
#
# As três últimas não são "o gate reprovou e ninguém revisou" — são
# estados legítimos com dono fora deste script. Destravá-las seria
# empurrar trabalho para quem não pode fazê-lo (ou, no caso de
# :product, decidir no lugar do Athos).
#
# ────────────────────────────────────────────────────────────────────
# ⚠️ UM OITAVO ESTADO, ORTOGONAL às sete variantes acima (ga-18uhg0,
# 2026-09-12): pilot:reclaim-count:escalated-at-N (ga-egd5av) NÃO é uma
# variante de gate:needs-human — é um label PILOT separado que pode
# coexistir com o genérico. R1 ("sem branch e sem commit ⇒ trava órfã,
# solta") e a escalação de reclaim-cap tiram conclusões OPOSTAS da
# MESMA evidência: pra R1, "nada construído" prova que não há o que
# revisar; pra quem escalou, "N despachos e nada construído" é
# EXATAMENTE o motivo de chamar um humano. Sem saber disso, R1 desfazia
# a escalação nos beads em que ela mais importa — medido ao vivo em
# wa-v6k32 (12/09): reclaim-cap esgotado às 06:09, AUTO-DESTRAVE limpou
# gate:needs-human às 06:21 achando "trava órfã", e o Pilot reabriu o
# ciclo despacho→reclaim→escalação→auto-limpeza (4 beads pegos na
# mesma forma: wa-v6k32, wa-xj2bt, wa-kvvmw, wa-refty).
#
# Decisão do Mayor (triagem ga-18uhg0): Opção B, patch aditivo — ver
# has_reclaim_escalation() abaixo. Nenhum label existente muda (nem o
# que inflight-reclaim-guard.py escreve, nem UNBLOCKABLE_VARIANTS); só
# ensina este script a reconhecer a forma e SEMPRE cair em R5 (chamar
# humano), que é exatamente o que ga-stu930 já queria como exceção
# rara. Rejeitada a alternativa de trocar a string do label
# (gate:needs-human:reclaim-exhausted): mudar o LITERAL arrisca tornar
# beads escalados invisíveis a qualquer consumidor que já filtre
# gate:needs-human por igualdade exata — silêncio é o modo de falha
# pior que um loop de despacho ruidoso.
#
# ────────────────────────────────────────────────────────────────────
# ⚠️ UM NONO ESTADO: ESTACIONADA DE PROPÓSITO (ga-m8u5or, 2026-10-04):
# discovery:source SEM story:approved. source_discovery.py cria a bead
# "[fonte] Avaliar scraper" já com gate:needs-human — a trava É o
# estacionamento até o sign-off do Athos —, e R1 lia "sem branch e sem
# commit" como trava órfã e a soltava ~70s depois. Agora main() PULA
# essa bead (SKIP, nenhuma label tocada) — ver has_parked_by_design().
# Três limites, cada um com cenário no selftest:
#   • só vale ENQUANTO story:approved está ausente: discovery:source é
#     proveniência permanente e sobrevive ao sign-off; aprovada, a bead é
#     trabalho comum e volta ao R1-R5 (senão aprovar a deixaria travada);
#   • roda DEPOIS das escalações de reclaim e de fix-attempt cap: evidência
#     de que o trabalho foi despachado e falhou é "um humano precisa olhar"
#     (R5) e o estacionamento não a silencia;
#   • só pula — não força R5 nem chama ninguém: a decisão é do Athos.
#
# ────────────────────────────────────────────────────────────────────
# ⚠️ UM DÉCIMO ESTADO: ESTACIONADA PELO DISPATCHER (ga-ph10ox5, 2026-11-09):
# o Step 5c do quality-gate-dispatcher.sh (ga-5w2gpw) não manda revisor para um diff que não cabe INTEIRO (6000 linhas E 400000
# bytes) nem para um que não se lê: ESTACIONA — marker em error, gate:needs-human:technical e o comentário "ga-5w2gpw PARKED
# before review" na bead —, sem veredito e sem gastar tentativa de conserto. Estacionar não é FAIL: a referência do R2 ("ponta
# posterior à última reprovação") ficava num FAIL ANTIGO e casava SEMPRE. O R2 tirava a trava que o dispatcher acabara de armar,
# a bead era re-submetida e o dispatcher estacionava de novo. Medido em wa-nen4us (09/11, 7037 linhas; números da ga-ph10ox5): 4
# estacionamentos em 67 min (05:38 a 06:45), 8 mails ao Mayor, ninguém agindo por 5 h. Commit novo não encolhe um diff acima do
# teto: o que decide se re-gatear adianta é o diff ATUAL caber.
# Agora, quando o ÚLTIMO evento do gate na bead é um desses estacionamentos (o comentário não é mais velho que a última
# reprovação, ou não há reprovação), decide() mede o diff (merge-base..ponta) com a MESMA régua do dispatcher e só deixa R2, R3
# e R4 — as três que tiram a trava e mandam a bead de volta — agirem se ele CABE:
#   acima do teto      → HOLD        (inerte: nenhuma label, nenhum comentário; o Mayor já foi avisado pelo dispatcher)
#   não deu pra medir  → SEM-MEDIDA  (inerte, e a linha-resumo conta); "não sei" nunca vira "cabe"
#   cabe               → segue para R2-R5 como antes (o branch encolheu: re-gatear volta a adiantar)
# R1 (sem trabalho único) vem antes e continua valendo; R5 só comenta e segue alcançável quando o diff cabe.
# Limites, de propósito: (a) o estacionamento por diff ILEGÍVEL (a outra face do Step 5c) é tratado igual — só um diff medido e
# inteiro libera; (b) a régua é a gate_build_diff_payload da lib gate-review-task.lib.sh, não uma contagem própria: duas contagens
# divergem, e quando divergem um diz "cabe" e o outro estaciona de novo; (c) os tetos são os GATE_DIFF_LINE_BUDGET /
# GATE_DIFF_BYTE_BUDGET DESTE ambiente (padrões da lib): se o Mayor os subir no dispatcher, tem que subir também no plist deste
# job, senão esta varredura segue segurando uma bead que o dispatcher já aceitaria (o lado inerte); (d) segurar não destrava
# nada: a bead fica parada até alguém dividir a entrega ou o Mayor decidir.
#
# ────────────────────────────────────────────────────────────────────
# ARMADILHAS MEDIDAS que este script evita POR CONSTRUÇÃO. Todas me
# pegaram em 2026-08-15; cada uma tem cenário no selftest:
#
#   A) `git log --grep=<bead>` casa o CORPO da mensagem. Commit de OUTRO
#      bead que cite o id vira falso positivo de autoria. Eu conclui que
#      wa-x92yd tinha commit de 14/08 — era de wa-q07bf, que o citava.
#      ⇒ autoria se prova por --name-only do próprio commit, nunca grep.
#
#   B) "branch não mergeada" NÃO prova trabalho pendente. `git cherry`
#      (patch-id) devolvendo '-' significa que o conteúdo já chegou por
#      outro caminho — branch órfã. Redespachar dali é redespachar casca.
#
#   C) labels de gate são ADITIVOS entre branches irmãs: gate:failed pode
#      ser de uma tentativa antiga enquanto a atual passou.
#      ⇒ ler o VEREDITO (bead fechado), não o label.
#
#   D) reprovação pode ser de PROCESSO, não de qualidade. Em ga-xt8zrf o
#      marker dizia "failed" e o revisor tinha dado verdict:PASS — o que
#      falhou foi corrida entre branches irmãs.
#      ⇒ "failed" não significa "código ruim".
#
#   E) lock_variant() só valida a PRIMEIRA label presente (head -1), mas
#      a versão original de strip_lock() removia TODAS as gate:needs-human*
#      presentes. Achado pelo revisor do gate (ga-5l5v76), não por mim:
#      um bead com ["gate:needs-human","gate:needs-human:refused"] tem a
#      bare validada como unblockable (sorta antes da sufixada) e as DUAS
#      removidas — apagando silenciosamente uma trava NAO TOCA.
#      ⇒ se QUALQUER label presente cai fora de UNBLOCKABLE_VARIANTS, o
#        bead inteiro fica de fora — ver has_protected_variant().
#
#   F) (ga-fykclp) o approved-state-reconciler (ga-gm5rv5) estaciona bead
#      técnico com next-action:mayor + "Pergunta:" e MANTÉM o gate:needs-human*.
#      Tirar só o gate deixava o next-action:mayor, e o veto do Pilot
#      (next-action:* sem verbo de build) seguia valendo: bead "destravado"
#      que nunca volta pra fila, sem alarme.
#      ⇒ strip_lock tira next-action:mayor (nome EXATO) quando ele coexiste
#        com gate:needs-human* na lista — ver carries_mayor_next_action().
#        Outros next-action:* (delegação a crew) nunca são tocados.
#      ⇒ ORDEM: next-action:mayor ANTES do gate. A varredura lista por
#        gate:needs-human*; com o gate fora e o next-action falhando, o bead
#        sairia do escopo e o veto ficaria órfão, sem retry. Falhou o
#        next-action → o gate nem é tocado e a próxima varredura tenta de novo.
#
# ────────────────────────────────────────────────────────────────────
# TEST SEAM: BD/GC/GIT/NOTIFY são sobreponíveis para o selftest hermético.
# DRY_RUN=1 → decide e loga, não muta nada.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
BD="${BD:-bd}"
GC="${GC:-gc}"
GIT="${GIT:-git}"
NOTIFY="${NOTIFY_BIN:-notify}"
DRY_RUN="${DRY_RUN:-0}"
MAYOR_ADDR="${MAYOR_ADDR:-mayor}"
LOG="${GATE_AUTO_UNBLOCK_LOG:-$CITY/.gc/logs/gate-auto-unblock.log}"

# Kill switch — mesma convenção dos irmãos (dolt-compact-routine, disk-floor-guard).
ENABLED="${GATE_AUTO_UNBLOCK_ENABLED:-1}"

# Variantes que ESTE script pode destravar. As de fora ficam de fora por
# desenho, não por esquecimento — ver bloco acima.
UNBLOCKABLE_VARIANTS="${GATE_AUTO_UNBLOCK_VARIANTS:-gate:needs-human gate:needs-human:technical gate:needs-human:branch-content-mismatch gate:needs-human:partial-delivery}"

LOCK_FILE="${GATE_AUTO_UNBLOCK_LOCK:-$CITY/.gc/runtime/gate-auto-unblock.lock}"

# R5 escalation rate-limit (ga-9e0j8) — see the R5 rule comment above for
# why this exists. Same idiom as the sibling sweeps' should_alert(): a
# stamp file per bead, cooldown gates re-alerts.
R5_ALERT_DIR="${GATE_AUTO_UNBLOCK_R5_ALERT_DIR:-$CITY/.gc/runtime/gate-auto-unblock-r5-alerted}"
R5_ALERT_COOLDOWN="${GATE_AUTO_UNBLOCK_R5_COOLDOWN:-21600}"  # 6h, matches gate-merge-survival-sweep.sh
# ga-eoic236: R5 técnico sem dono vira bead de TRIAGEM para um dog (escalacao-tecnica.sh) nas primeiras R5_TRIAGE_MAX tentativas;
# depois disso (a triagem não resolveu) volta ao caminho antigo, o comentário ao Mayor. 0 desliga a triagem.
R5_TRIAGE_MAX="${GATE_AUTO_UNBLOCK_TRIAGE_MAX:-3}"
case "$R5_TRIAGE_MAX" in ''|*[!0-9]*) R5_TRIAGE_MAX=0 ;; esac   # vazio/torto → 0 = triagem desligada: o caminho antigo, nunca uma triagem às cegas
ET_BIN="${GATE_AUTO_UNBLOCK_ET:-}"   # vazio → resolvido em r5_triagem (depois do flock: nenhum fork a mais antes da trava de instância única)

# R4 idempotency guard (ga-dv2gk) — see the R4 rule comment above for why
# this exists. Keyed by branch tip epoch, not by time: fire again only
# when the branch actually moved since the last R4 action on this bead.
R4_STATE_DIR="${GATE_AUTO_UNBLOCK_R4_STATE_DIR:-$CITY/.gc/runtime/gate-auto-unblock-r4-acted}"

# ga-ph10ox5: o comentário que o Step 5c do dispatcher (ga-5w2gpw) posta na bead-fonte ao ESTACIONAR («ga-5w2gpw PARKED before
# review (marker <id>): branch … has a diff of … / has no readable diff …»). Ancorado no começo do texto: quem só CITA a frase
# no meio de outro comentário não conta. O selftest roda o bloco real do dispatcher e prova que o texto dele casa com este padrão.
GATE_PARK_RE='^[[:space:]]*ga-5w2gpw PARKED before review'

log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG" 2>/dev/null || true; }
say() { printf '%s\n' "$*"; log "$*"; }

[ "$ENABLED" = "1" ] || { say "gate-auto-unblock: DESLIGADO (GATE_AUTO_UNBLOCK_ENABLED=0)"; exit 0; }

# ga-hi28wr: a lista do que conta como "branch de entrega" de um bead mora num
# lugar só — delivery-branch-patterns.sh, irmão deste arquivo (ga-x7m5rg).
# branch_for() lê dela em vez de ter a cópia própria que tinha (e que o
# ga-rdx5h remendou por INSTÂNCIA, só feat/). Sem a lib NENHUMA regra R1-R4 tem
# base — R1 apaga o label de verdade com base em "não achei branch", e sem a lib
# isso seria dado nunca lido. Falha de deploy, então para ALTO (rc 2, visível no
# `launchctl list`), em vez de rc 0 como as saídas fail-safe abaixo, que são
# estados legítimos. Checa as FUNÇÕES, não só `[ -r ]`: uma lib corrompida
# também não define nada. O stderr do `source` fica de propósito (lib corrompida
# tem que ser barulhenta).
_GAU_DBP="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/delivery-branch-patterns.sh"
if [ -r "$_GAU_DBP" ]; then
  source "$_GAU_DBP"
fi
if ! { type gc_delivery_branch_globs >/dev/null 2>&1 && type gc_delivery_branch_pick >/dev/null 2>&1; }; then
  say "gate-auto-unblock: delivery-branch-patterns.sh ausente/ilegível/corrompido ao lado do script ($_GAU_DBP) — sem a lista de branches de entrega não há como distinguir 'sem branch' de 'não sei'; saindo SEM tocar em nenhum bead (ga-hi28wr)"
  exit 2
fi
unset _GAU_DBP

# ga-ph10ox5: a régua de "cabe INTEIRO" do Step 5c do dispatcher mora na lib gate-review-task.lib.sh (gate_build_diff_payload).
# diff_fit() pergunta a ELA em vez de contar linhas aqui: duas contagens divergem, e quando divergem um diz "cabe" e o outro
# estaciona de novo — o loop de volta. Ao contrário de delivery-branch-patterns.sh acima, a ausência NÃO é fatal: só tira de cena a
# medição, e quem depende dela (a bead estacionada pelo dispatcher) fica inerte. O stderr do `source` fica de propósito: lib
# corrompida tem que ser barulhenta.
# ausente/ilegível → nada é carregado e diff_fit devolve "nolib" (inerte); corrompida → o source reclama no stderr e a função que
# ele não definiu segue ausente, mesmo desfecho
_GAU_GRT="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/gate-review-task.lib.sh"
if [ -r "$_GAU_GRT" ]; then
  source "$_GAU_GRT"
fi
unset _GAU_GRT

# ⚠️ (revisor, gate-run ga-2ywzoo): trava de instância única — SEM ela,
# este guard é exatamente o precedente já documentado nesta cidade
# (ga-y0g5x): StartInterval sem lock, um run que ultrapassa o próprio
# intervalo sob carga, launchd empilha execuções (4 simultâneas medidas
# no incidente real), e mutações concorrentes de bd label/comment em 3
# bancos (CITY+WA_RIG+PS_RIG) derrubaram o bd/Dolt da cidade inteira. O
# custo por run deste script ESCALA com o tamanho da fila needs-human E
# com a latência do Dolt — exatamente as duas coisas que sobem juntas
# num Dolt degradado, que é precisamente quando este guard mais rodaria.
# `flock -n` sai imediatamente (silencioso, não é erro) se outra
# instância já segura o lock — não enfileira, não espera.
exec 9>"$LOCK_FILE" 2>/dev/null || { say "gate-auto-unblock: não consegui abrir $LOCK_FILE para lock — saindo (fail-safe, não roda sem garantia de instância única)"; exit 0; }
flock -n 9 || { say "gate-auto-unblock: outra instância já rodando (lock $LOCK_FILE) — saindo"; exit 0; }

# ── helpers ────────────────────────────────────────────────────────────

# rig_dir <bead_id> → diretório do rig, derivado do prefixo.
# ⚠️ prefixo NÃO é o repo de entrega (aprendido em 2026-08-15) — isto é
# só o palpite inicial; quem usa confere.
rig_dir() {
  case "$1" in
    wa-*) printf '%s' "${WA_RIG:-/Users/athos/gt/whatsapp_automation}" ;;
    ps-*) printf '%s' "${PS_RIG:-/Users/athos/gt/property_scrapers}" ;;
    *)    printf '%s' "$CITY" ;;
  esac
}

# branch_for <rig> <bead> → nome da branch no REMOTO ("origin/<branch>") em
# stdout. TRÊS desfechos, porque "achei", "olhei e não há" e "não consegui olhar"
# levam a ações diferentes — e R1, que APAGA o label de verdade, só pode rodar
# sobre o segundo (ga-hi28wr):
#   rc 0 + nome   achou      → has_own_work decide
#   rc 0 + vazio  olhei e não há branch de entrega (R1 genuíno)
#   rc 2          não sei    → quem chama NÃO conclui "sem branch"
# Antes, `for-each-ref | awk` engolia o rc do git: um 128 (repo ilegível, lock,
# disco cheio) saía como vazio, idêntico a "não há", e disparava R1.
#
# QUAIS refs são candidatas vem de delivery-branch-patterns.sh (a mesma lista do
# GAP-2 e do Pilot): <prefixo>/<id> e <prefixo>/<id>-* pra fix feat feature
# refactor docs chore test, mais crew/*/<id>[-*]. O bare <id> e o "<id>-*" são
# globs separados, então wa-v89e3 não casa a branch de wa-v89e3.9 nem de um id
# MAIS LONGO que só começa igual (regra literal do lifecycle-auditor, ga-luyz48);
# gc_delivery_branch_pick revalida cada ref que o git devolveu. Uma só chamada de
# for-each-ref com todos os globs: ~25 ms contra ~270 ms uma por glob (medido no
# pilot-dispatcher, ga-3ebneo).
#
# ⚠️ (ga-rdx5h → ga-hi28wr) esta função já teve lista PRÓPRIA de namespaces. O
# ga-rdx5h acrescentou feat/ — conserto de INSTÂNCIA — e a lacuna voltou em
# feature/ refactor/ docs/ chore/ test/: bead entregue ali lia como "sem branch"
# → R1 → gate:needs-human removido, derrotando o circuit breaker (ga-stu930) em
# silêncio. Prefixo novo entra na lib e vale aqui sem tocar nesta função.
#
# ⚠️ (revisor, gate-run ga-oaqy39, blocking issue 2): a ESCOLHA entre vários
# candidatos continua sendo o commit TIP mais recente, NÃO a prioridade da lib
# ("fix/ primeiro"). A branch ativa de um bead pode migrar de namespace ao longo
# da vida dele; escolher por prefixo (ou pela ordem alfabética do for-each-ref)
# podia apagar a trava da branch ERRADA e deixar o trabalho real sem exame. A lib
# só decide quais refs entram na disputa. Se a busca de epoch falhar pra algum
# candidato (raro — a ref acabou de ser listada), devolve o PRIMEIRO candidato
# visto como fallback, nunca vazio quando existe pelo menos um match.
branch_for() {
  local rig="$1" id="$2" globs g refs ref name rc=0 best="" best_epoch=-1 epoch first=""
  local pats=()
  globs="$(gc_delivery_branch_globs "$id")" || return 2
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    pats+=("refs/remotes/origin/$g")
  done <<< "$globs"
  [ "${#pats[@]}" -gt 0 ] || return 2
  refs="$("$GIT" -C "$rig" for-each-ref --format='%(refname)' "${pats[@]}" 2>/dev/null </dev/null)" || rc=$?
  [ "$rc" -eq 0 ] || return 2
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    name="$(gc_delivery_branch_pick "$id" <<< "$ref")" || continue
    ref="origin/$name"
    [ -n "$first" ] || first="$ref"
    epoch="$("$GIT" -C "$rig" log -1 --format='%ct' "$ref" 2>/dev/null </dev/null)"
    if [ -n "${epoch:-}" ] && [ "$epoch" -gt "$best_epoch" ] 2>/dev/null; then
      best="$ref"
      best_epoch="$epoch"
    fi
  done <<< "$refs"
  printf '%s' "${best:-$first}"
}

# has_own_work <rig> <branch> → "yes" | "no" | "unknown" (git cherry falhou).
# Armadilha (B): usa git cherry (patch-id), não "branch --merged" (ref).
# '-' = patch já está em main por outro caminho ⇒ NÃO é trabalho único.
# "unknown" (git cherry não RODOU — lock, rig indisponível, ref stale) NÃO
# pode virar "no": um comando que falha e um comando que roda e não acha
# nada não são a mesma coisa, e só o segundo prova órfã. Achado no
# self-audit pré-gate: a versão anterior colapsava os dois em `return 1`,
# e R1 (que APAGA o label de verdade) disparava em cima de "não sei".
has_own_work() {
  local rig="$1" br="$2" out
  [ -n "$br" ] || { printf 'no'; return 0; }
  out="$("$GIT" -C "$rig" cherry origin/main "$br" 2>/dev/null)"
  if [ $? -ne 0 ]; then
    printf 'unknown'
    return 0
  fi
  if printf '%s' "$out" | grep '^+' >/dev/null; then
    printf 'yes'
  else
    printf 'no'
  fi
}

# branch_tip_epoch <rig> <branch> → epoch do último commit, ou vazio.
branch_tip_epoch() {
  "$GIT" -C "$1" log -1 --format='%ct' "$2" 2>/dev/null
}

# fetch_labels <rig> <bead> → labels crus, um por linha, via stdout.
# Devolve via CÓDIGO DE SAÍDA se bd show teve sucesso (0) ou falhou (1)
# — stdout fica vazio nos DOIS casos ("confirmado zero labels" vs "não
# consegui saber"), então quem chama TEM que checar o código de saída,
# nunca só o conteúdo.
# ⚠️ (revisor, 2ª rodada adversarial pré-resubmissão): a versão anterior
# (labels_of) era chamada em SEPARADO por lock_variant, has_protected_variant
# E strip_lock — três chamadas bd show sem cache, cada uma podendo falhar
# independente das outras. Reprodução real: has_protected_variant chama
# falha (transição momentânea, "query latency alta" já documentado como
# comportamento medido do Dolt nesta cidade) e devolve "não protegido" por
# falta de dado — mas strip_lock, chamado segundos depois, tem sua PRÓPRIA
# chamada bem-sucedida e vê o estado REAL (com uma label protegida
# co-presente) — e remove tudo que vê, sem saber que a checagem de proteção
# rodou sobre dado incompleto. Buscada UMA vez por bead em main() agora e
# propagada por parâmetro pras três funções — elimina a corrida por
# construção, não só trata a falha graciosamente.
fetch_labels() {
  local out rc
  out="$("$BD" -C "$1" show "$2" --json 2>/dev/null)"
  rc=$?
  [ "$rc" -eq 0 ] && [ -n "$out" ] || return 1
  printf '%s\n' "$out" | jq -r '.[0].labels[]?' 2>/dev/null
}

# lock_variant <labels-multilinha> → a variante de trava presente, ou vazio.
lock_variant() {
  printf '%s\n' "$1" | grep '^gate:needs-human' | head -1
}

# is_unblockable <variante> → 0 se este script pode mexer.
# ⚠️ comparação EXATA, item a item. Em 2026-08-15 eu busquei por PREFIXO
# e removi por texto EXATO: a busca achava, a remoção nunca casava, e 4
# beads ficaram "destravadas" no meu relato e travadas na realidade.
is_unblockable() {
  local v="$1" allowed
  for allowed in $UNBLOCKABLE_VARIANTS; do
    [ "$v" = "$allowed" ] && return 0
  done
  return 1
}

# has_protected_variant <labels-multilinha> → 0 se QUALQUER label
# presente cai fora de UNBLOCKABLE_VARIANTS (armadilha E). lock_variant()
# só olha a PRIMEIRA label (head -1); esta função varre TODAS as
# gate:needs-human* presentes NA LISTA JÁ BUSCADA, então detecta uma
# protegida mesmo co-presente com uma unblockable — o caso que escapava
# antes e que strip_lock() apagaria.
has_protected_variant() {
  local v
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    case "$v" in gate:needs-human*) : ;; *) continue ;; esac
    is_unblockable "$v" || return 0
  done <<< "$1"
  return 1
}

# has_reclaim_escalation <labels-multilinha> → 0 se QUALQUER label
# presente casa o prefixo pilot:reclaim-count:escalated-at- (ga-egd5av).
# Ortogonal a has_protected_variant() acima: não olha a família
# gate:needs-human*, olha um label PILOT que pode coexistir com o
# gate:needs-human genérico. Ver bloco "UM OITAVO ESTADO" no topo do
# arquivo pro porquê (ga-18uhg0, triagem do Mayor, Opção B) — main()
# usa isto pra pular decide() (e portanto R1-R4) incondicionalmente
# para este bead, forçando sempre R5.
has_reclaim_escalation() {
  local v
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    case "$v" in pilot:reclaim-count:escalated-at-*) return 0 ;; esac
  done <<< "$1"
  return 1
}

# has_parked_by_design <labels-multilinha> → 0 se a bead está estacionada de
# propósito: carrega discovery:source E NÃO carrega story:approved (ga-m8u5or).
# source_discovery.py (property_scrapers) cria "[fonte] Avaliar scraper" com
# gate:needs-human,discovery:source,scraper:build DE PROPÓSITO: a trava É o
# estacionamento até o Athos dar o sign-off (story:approved). Não houve gate
# reprovando nem ninguém esquecido — nada foi construído porque nada deveria
# ser antes da aprovação. R1 lê exatamente essa ausência ("sem branch e sem
# commit") como trava órfã, tira o gate:needs-human e "devolve à fila": medido
# 04/10, ~70s após o nascimento (68-74s), nas 3 beads de uma mesma rodada
# (ga-t7js0e, ga-5wq3hj, ga-mpfnaf) — dali em diante auto-refino, armar e o
# pilot-missing-route-watchdog as tratavam como trabalho comum e o pool de dogs
# as recusava a cada ciclo.
# ⚠️ discovery:source sozinho NÃO é o estacionamento: é PROVENIÊNCIA permanente
# (source_discovery.py BEAD_LABELS) e continua na bead depois do sign-off. A
# exceção só se justifica enquanto o sign-off AINDA NÃO aconteceu — com
# story:approved presente a bead é trabalho comum (aprovar → construir) e tem
# que voltar ao caminho R1-R5; senão R1, a única regra que tira a trava velha
# de uma bead nunca construída, ficaria desligada e o passo documentado de
# aprovar ("adicionar story:approved") deixaria a bead travada pra sempre. A
# decisão é sobre o ESTADO ATUAL (aprovada ou não), não sobre a origem.
# Mesma família de has_reclaim_escalation(): a MESMA evidência de R1 tem outra
# leitura legítima, dada por quem criou a bead. Diferente dela, aqui nenhuma
# das regras tem o que decidir — a decisão é do Athos —, então main() só PULA
# (como uma variante protegida), sem forçar R5 e sem chamar ninguém. E só pula
# DEPOIS das duas escalações (reclaim e fix-attempt cap): evidência de que o
# trabalho aconteceu e falhou é "um humano precisa olhar" e o estacionamento
# não pode silenciá-la.
has_parked_by_design() {
  local v source=0 approved=0
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    [ "$v" = "discovery:source" ] && source=1
    [ "$v" = "story:approved" ] && approved=1
  done <<< "$1"
  [ "$source" = "1" ] && [ "$approved" = "0" ]
}

# GATE_AUTO_UNBLOCK_FIX_ATTEMPT_CAP must track quality-gate-dispatcher.sh's
# own GATE_FIX_CAP (a hardcoded local there, not env-overridable — currently
# 3), so both scripts agree on what "cap exhausted" means for the SAME
# gate:fix-attempt:N label family. Overridable here only for the selftest.
GATE_AUTO_UNBLOCK_FIX_ATTEMPT_CAP="${GATE_AUTO_UNBLOCK_FIX_ATTEMPT_CAP:-3}"

# has_fix_attempt_cap_escalation <labels-multilinha> → 0 se gate:fix-attempt:N
# (dono: quality-gate-dispatcher.sh, circuit-breaker ga-55syh) está NO cap ou
# acima (ga-3pkhtc). Mesma FORMA de blind spot que has_reclaim_escalation()
# acima já corrigiu (ga-18uhg0), cap IRMÃO: um gate:needs-human(:technical)
# co-presente aqui não é uma trava órfã nem um caso pra tentativa mais forte
# — é o freio de N-tentativas que OUTRO subsistema já armou e VERIFICOU
# (gate_apply_needs_human, ga-55syh) depois de esgotar seu próprio orçamento
# de auto-retry. R1-R4 não sabem que gate:fix-attempt existe: R1 lê "sem
# commit novo ainda" (o estado normal logo após a Nª reprovação) como trava
# órfã; R4 lê as mesmas reprovações repetidas (gate-sha-failed:*, um contador
# DIFERENTE que cresce junto) como "escala de escopo, redespacha com teste
# estrutural" — os dois, sem saber, desarmam um freio desenhado pra exigir
# um humano de verdade. Confirmado ao vivo (ga-3pkhtc): um bead armado e
# verificado ("verified applied" — a mensagem estava correta no momento em
# que foi escrita) teve o label removido pela varredura seguinte do
# gate-auto-unblock.plist (StartInterval=1200s, ~20min depois — o "minutos
# depois" observado bate exato), deixando só gate:fix-attempt:3 e os
# gate-sha-failed:* como evidência (strip_lock só toca gate:needs-human*,
# nunca os contadores — por isso sobreviveram pra provar o que aconteceu).
#
# Espelha a leitura com reset-sentinel que quality-gate-dispatcher.sh JÁ usa
# pro mesmo contador (ga-26df, "Current fix-attempt count" nesse arquivo) em
# vez de um max/any ingênuo: um gate:fix-attempt:0 explícito é SEMPRE um
# reset humano deliberado e vence qualquer :N remanescente mais alto (resíduo
# de bump automático que o reset não apaga) — sem isto, este guard criaria o
# bug ESPELHO: um bead genuinamente resetado por um humano ficaria invisível
# a R1-R4 PRA SEMPRE. Dois chokepoints lendo a MESMA família de label têm que
# concordar (precedente ga-3lsy1) — esta é essa concordância, não um segundo
# idioma divergente.
has_fix_attempt_cap_escalation() {
  local v max=0 has_reset=0 n
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    case "$v" in
      gate:fix-attempt:0) has_reset=1 ;;
      gate:fix-attempt:*)
        n="${v#gate:fix-attempt:}"
        case "$n" in ''|*[!0-9]*) continue ;; esac
        [ "$n" -gt "$max" ] && max="$n"
        ;;
    esac
  done <<< "$1"
  [ "$has_reset" = "1" ] && return 1
  [ "$max" -ge "$GATE_AUTO_UNBLOCK_FIX_ATTEMPT_CAP" ]
}

# carries_mayor_next_action <labels-multilinha> — rc0 SÓ se a lista JÁ
# BUSCADA tem next-action:mayor (nome exato) E alguma gate:needs-human* ao
# mesmo tempo (ga-fykclp: "só se coexistiu com a trava"). Mesma lista que
# has_protected_variant validou — não rebusca. Sem a trava na lista, o
# next-action:mayor é do Mayor por outro motivo e não é deste script.
NEXT_ACTION_MAYOR="next-action:mayor"
carries_mayor_next_action() {
  local v has_gate=0 has_na=0
  while IFS= read -r v; do
    case "$v" in
      gate:needs-human*) has_gate=1 ;;
      "$NEXT_ACTION_MAYOR") has_na=1 ;;
    esac
  done <<< "$1"
  [ "$has_gate" = "1" ] && [ "$has_na" = "1" ]
}

# strip_lock <rig> <bead> <labels-multilinha> — remove TODAS as
# variantes gate:needs-human* PRESENTES NA LISTA JÁ FORNECIDA (mesma
# leitura que has_protected_variant já validou como segura — não
# rebusca, ver fetch_labels acima pro motivo). Só é chamada depois que
# main() confirma has_protected_variant=false sobre esta MESMA lista.
# ⚠️ (revisor, gate-run ga-oaqy39, blocking issue 1): retorna 0 SÓ se
# TODA remoção confirmou sucesso (ou DRY_RUN) — antes, `>/dev/null 2>&1`
# sem checar `$?` fazia uma `bd label remove` falha ficar indistinguível
# de sucesso pra quem chama. Ver main() pra como isto agora é usado.
#
# Retorno (ga-fykclp): 0 = tudo removido (ou DRY_RUN); 1 = uma ou mais
# variantes gate:needs-human* NÃO saíram (next-action:mayor, se havia, JÁ
# saiu); 2 = next-action:mayor não saiu e NENHUMA variante gate foi tocada.
# apply_and_report distingue os três — o comentário no bead tem que dizer o
# que de fato aconteceu com cada label, não só "falhou".
strip_lock() {
  local rig="$1" id="$2" labels="$3" v ok=1
  if carries_mayor_next_action "$labels" && [ "$DRY_RUN" != "1" ]; then
    "$BD" -C "$rig" label remove "$id" "$NEXT_ACTION_MAYOR" >/dev/null 2>&1 || return 2
  fi
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    case "$v" in gate:needs-human*) : ;; *) continue ;; esac
    if [ "$DRY_RUN" != "1" ]; then
      "$BD" -C "$rig" label remove "$id" "$v" >/dev/null 2>&1 || ok=0
    fi
  done <<< "$labels"
  [ "$ok" = "1" ]
}

# note <rig> <bead> <texto> — registra a decisão NO bead. Sem isto, o
# auto-destrave vira mutação silenciosa e ninguém audita a regra.
# ⚠️ (revisor, gate-run ga-oaqy39, blocking issue 1): retorna o exit
# status real de `bd comment` (ou 0 em DRY_RUN) — mesmo motivo do
# strip_lock acima. Pior sub-caso que isto evita: strip_lock funciona
# (label removida de verdade) e note falha — sem isto, zero rastro de
# auditoria e o script ainda afirmava sucesso, exatamente o que este
# comentário original já dizia que "não pode" acontecer.
note() {
  [ "$DRY_RUN" = "1" ] && return 0
  "$BD" -C "$1" comment "$2" "$3" >/dev/null 2>&1
}

# r5_alert_eligible <bead_id> → rc0 iff the R5 cooldown has elapsed for
# this bead (ga-9e0j8) — READ-ONLY, never persists anything. Echoes the
# attempt number this call would use on stdout either way (the still-
# cooling-down count unchanged when suppressed, or the next count when
# eligible), so main() can report a suppression WITH the running count
# instead of just going quiet.
#
# ⚠️ (revisor, gate-run ga-woesw, blocking issue 1): this used to be one
# function ("should_alert_r5") that stamped the cooldown file AS PART OF
# deciding rc0 — before the caller had even attempted note(), let alone
# learned whether it succeeded. If note() then failed (bd comment really
# failing), the stamp already said "escalated just now", so the NEXT sweep
# saw a hot cooldown and SUPPRESSED — silently eating the retry and going
# quiet for the full cooldown window even though nothing was ever actually
# posted to the bead. Same failure shape as the original bug (actionable
# escalation collapses into silence), just relocated into the fix itself.
# Splitting eligibility (this function, read-only) from commit
# (mark_r5_alerted, below) lets the caller persist the stamp ONLY after
# note() is confirmed to have succeeded — a failed attempt leaves no
# stamp, so the next sweep retries immediately instead of waiting out a
# cooldown for something that never happened.
r5_alert_eligible() {
  local id="$1"
  local stamp="$R5_ALERT_DIR/$id" last=0 count=0 age now
  now="$(date -u +%s)"
  if [ -f "$stamp" ]; then
    read -r last count < "$stamp" 2>/dev/null
    last="${last:-0}"; count="${count:-0}"
    age=$(( now - last ))
    if [ "$age" -lt "$R5_ALERT_COOLDOWN" ] 2>/dev/null; then
      printf '%s' "$count"
      return 1
    fi
  fi
  printf '%s' "$((count + 1))"
  return 0
}

# mark_r5_alerted <bead_id> <count> — persist the R5 cooldown stamp
# (format "<epoch> <count>", one file per bead under R5_ALERT_DIR). Call
# ONLY after the caller has confirmed the escalation was actually
# delivered (note() returned rc0) — same idiom as gate-merge-survival-
# sweep.sh / gate-needs-human-divergence-sweep.sh's should_alert(), but
# split out here so a failed delivery never gets recorded as a success.
# Stamped ONLY when not DRY_RUN, same convention as the sibling sweeps.
mark_r5_alerted() {
  local id="$1" count="$2"
  local stamp="$R5_ALERT_DIR/$id"
  [ "$DRY_RUN" = "1" ] && return 0
  mkdir -p "$R5_ALERT_DIR" 2>/dev/null
  printf '%s %s' "$(date -u +%s)" "$count" > "$stamp" 2>/dev/null
}

# r5_aviso_dito <bead_id> <triagem_id> → rc0 iff o aviso que cita ESTA triagem já saiu na bead travada (ga-2solq3t). READ-ONLY.
# O aviso é por triagem e não por bead: o carimbo do cooldown só diz que ALGO foi dito à bead (o comentário do caminho antigo, ao Mayor, também o
# grava), então o ramo «aberta» não pode tomá-lo por prova de que a triagem foi apontada.
# vazio (nenhum registro: o aviso nunca saiu, ou o registro se perdeu) → rc1: quem chama posta o aviso; falhou/ilegível (arquivo que não abre, ou
# que guarda o id de OUTRA triagem) → rc1 também: no pior caso UM aviso repetido na bead, nunca uma triagem que a bead não cita.
r5_aviso_dito() {
  local id="$1" tid="$2" said=""
  read -r said 2>/dev/null < "$R5_ALERT_DIR/$id.triagem"
  [ "$said" = "$tid" ]
}

# mark_r5_aviso <bead_id> <triagem_id> — grava PARA QUAL triagem o aviso já saiu (um arquivo por bead, ao lado do carimbo do cooldown). Chame SÓ
# depois que o note() confirmou o aviso (rc0): o mesmo contrato do mark_r5_alerted. Só r5_triagem chega aqui, e ele já recusa o DRY_RUN no começo.
mark_r5_aviso() {
  local id="$1" tid="$2"
  mkdir -p "$R5_ALERT_DIR" 2>/dev/null
  printf '%s' "$tid" > "$R5_ALERT_DIR/$id.triagem" 2>/dev/null
}

# r5_avisar <rig> <bead> <triagem_id> <why> — o aviso na bead travada que aponta a triagem, UMA vez por triagem. rc0 só com o bd comment confirmado;
# falhou → rc1 e nada gravado: o passe seguinte tenta de novo. Se o aviso saiu mas o registro dele não gravou, o custo é UM aviso repetido na próxima janela.
r5_avisar() {
  local rig="$1" id="$2" tid="$3" why="$4"
  note "$rig" "$id" "AUTO-DESTRAVE R5 (ga-eoic236): trava técnica sem dono — $why. A triagem $tid está aberta para um dog (lê todas as tentativas e fecha, redespacha com UM comentário e disjuntor zerado, ou fatia). Não reescalo ao Mayor enquanto ela estiver aberta." \
    || return 1
  mark_r5_aviso "$id" "$tid" || true
}

# r5_triagem <rig> <bead> <count> <why> — ga-eoic236: em vez do 6h-comentário ao Mayor que ninguém lê, abre UMA bead de triagem
# roteada ao pool dog e avisa a bead travada UMA vez por triagem (ga-2solq3t: o ramo «aberta» também avisa, se o aviso dessa triagem nunca saiu).
# rc0 = tratado (triagem aberta agora ou já aberta, e a bead travada a cita; carimbo gravado); rc1 = quem chama usa o caminho antigo (Mayor).
# vazio (triagem desligada, DRY_RUN, tentativas esgotadas) → rc1; falhou/ilegível (helper ausente, rc != 0/1 = «não sei»,
# bd comment falhou, no ramo «novo» E no «aberta») → rc1 também: «não consegui abrir a triagem» cai no Mayor, o estado antigo, nunca em silêncio.
r5_triagem() {
  local rig="$1" id="$2" count="$3" why="$4" out rc tid
  [ "$R5_TRIAGE_MAX" -gt 0 ] && [ "$count" -le "$R5_TRIAGE_MAX" ] || return 1
  [ "$DRY_RUN" = "1" ] && return 1
  [ -n "$ET_BIN" ] || ET_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/escalacao-tecnica.sh"
  [ -x "$ET_BIN" ] || return 1
  out="$(BD="$BD" ET_CITY="$CITY" "$ET_BIN" ensure "$rig" "$id" r5 "${why//$'\n'/ }" 2>/dev/null)"; rc=$?
  [ "$rc" -eq 0 ] || return 1
  tid="${out#* }"
  case "$out" in
    "aberta "*)  # já há triagem aberta: fica quieto e renova o cooldown SEM subir o contador — mas só depois de a bead travada citar ESTA triagem
      if ! r5_aviso_dito "$id" "$tid"; then
        r5_avisar "$rig" "$id" "$tid" "$why" || return 1
        say "R5 $id — triagem $tid já aberta, mas a bead travada não a citava: aviso postado agora"
      fi
      mark_r5_alerted "$id" "$((count - 1))"; say "R5 $id — triagem $tid já aberta; sem nova escalação (tentativa #$count não consumida)"; return 0 ;;
    "novo "*)
      r5_avisar "$rig" "$id" "$tid" "$why" || return 1
      mark_r5_alerted "$id" "$count"; say "R5 $id — triagem $tid aberta para o pool dog (tentativa #$count): $why"; return 0 ;;
  esac
  return 1
}

# r4_already_acted <bead_id> <tip_epoch> → rc0 iff R4 already stripped
# the lock for this bead at this EXACT branch tip (ga-dv2gk). READ-ONLY —
# mirrors r5_alert_eligible's split from its own mark function (ga-9e0j8):
# eligibility is checked separately from committing the stamp, so a
# failed apply_and_report (below) never gets recorded as if it succeeded.
# <tip_epoch> empty (branch_tip_epoch couldn't determine it) always
# returns "not acted" — "não sei" never collapses into "já fiz", same
# discipline as has_own_work's "unknown" state elsewhere in this file.
r4_already_acted() {
  local id="$1" tip="$2"
  local stamp="$R4_STATE_DIR/$id" last_tip
  [ -n "$tip" ] || return 1
  [ -f "$stamp" ] || return 1
  read -r last_tip < "$stamp" 2>/dev/null
  [ -n "${last_tip:-}" ] && [ "$last_tip" = "$tip" ]
}

# mark_r4_acted <bead_id> <tip_epoch> — persist the R4 state stamp (one
# file per bead, content is just the branch tip epoch R4 acted on). Call
# ONLY after apply_and_report has confirmed strip_lock+note both really
# succeeded — same reasoning as mark_r5_alerted: a failed attempt must
# stay unstamped, or the next sweep would wrongly suppress a retry that
# never actually happened.
mark_r4_acted() {
  local id="$1" tip="$2"
  [ "$DRY_RUN" = "1" ] && return 0
  mkdir -p "$R4_STATE_DIR" 2>/dev/null
  printf '%s' "$tip" > "$R4_STATE_DIR/$id" 2>/dev/null
}

# diff_fit <rig> <branch-ref> → UMA linha "<estado> <linhas> <bytes> <teto-linhas> <teto-bytes>" (ga-ph10ox5), estado ∈
#   fits     o diff origin/main...<branch> cabe INTEIRO (DIFF_COVERAGE=full: dentro dos dois tetos e com texto)
#   over     acima de um dos tetos (partial): o dispatcher estacionaria de novo
#   unknown  a leitura veio sem texto (git falhou, base ou ref ausente, diff vazio): não dá pra dizer se cabe
#   nolib    gate-review-task.lib.sh não carregou: não há régua
# Os números são "?" quando a lib não os deu. Quem decide é gate_build_diff_payload — a MESMA função que o Step 5c do dispatcher
# chama —, com o teto de linhas deste ambiente (GATE_DIFF_LINE_BUDGET; vazio = o padrão DA LIB, nenhuma cópia do 6000 aqui) e o
# de bytes que a lib lê do ambiente. A lib engole o rc do `git diff` (|| true): falha e vazio chegam iguais e viram "unknown",
# nunca "fits". Roda em subshell (decide() chama por $(…)): os globais DIFF_* da lib não vazam para o resto da varredura.
GAU_DIFF_RIG=""
gau_git_diff() { "$GIT" -C "$GAU_DIFF_RIG" "$@"; }
diff_fit() {
  local rig="$1" br="$2" state
  # ausente → "nolib" (inerte); a lib existe mas o git diff falhou ou voltou sem texto → "unknown" (inerte); só full vira "fits"
  type gate_build_diff_payload >/dev/null 2>&1 || { printf 'nolib ? ? ? ?'; return 0; }
  GAU_DIFF_RIG="$rig"
  gate_build_diff_payload gau_git_diff "origin/main" "$br" "" 0 "${GATE_DIFF_LINE_BUDGET:-}" "" >/dev/null 2>&1
  case "${DIFF_COVERAGE:-unknown}" in
    full)    state=fits ;;
    partial) state=over ;;
    *)       state=unknown ;;
  esac
  printf '%s %s %s %s %s' "$state" "${DIFF_RAW_TOTAL_LINES:-?}" "${DIFF_RAW_TOTAL_BYTES:-?}" "${DIFF_LIMIT_LINES:-?}" "${DIFF_LIMIT_BYTES:-?}"
}

# ── as regras ──────────────────────────────────────────────────────────
# decide <rig> <bead> <labels-multilinha> → imprime "Rn|explicação". Não
# muta. <labels-multilinha> é a mesma lista já buscada por main() (ver
# fetch_labels) — reusada aqui pra contar gate-sha-failed:* sem mais uma
# chamada bd show.
# Bead estacionada pelo dispatcher (ga-ph10ox5, ver "UM DÉCIMO ESTADO" no topo)
# imprime "HOLD|…" (diff acima do teto) ou "SEM-MEDIDA|…" (não deu pra medir)
# em vez de uma regra: nenhuma das duas muta, main() só registra e conta.
decide() {
  local rig="$1" id="$2" labels="$3" br br_rc=0 tip last_fail_epoch verdict

  br="$(branch_for "$rig" "$id")" || br_rc=$?

  # "Não consegui olhar" (ga-hi28wr) não é "olhei e não há": o R1 abaixo APAGA o
  # label de verdade. Mesmo estado que has_own_work usa pro seu "unknown" (R5 —
  # a única regra que não muta label), nunca R1.
  if [ "$br_rc" -ne 0 ]; then
    printf 'R5|não consegui listar as refs de entrega de %s no repo %s (git for-each-ref falhou ou a lista de delivery-branch-patterns.sh está inutilizável) — não dá pra confirmar se existe branch, não é seguro tratar como órfã' "$id" "$rig"
    return 0
  fi

  # R1 — sem trabalho: trava órfã.
  if [ -z "$br" ]; then
    printf 'R1|sem branch no remoto e sem commit próprio: não há o que revisar'
    return 0
  fi
  local work_state
  work_state="$(has_own_work "$rig" "$br")"
  if [ "$work_state" = "no" ]; then
    printf 'R1|branch %s existe mas git cherry não acusa trabalho único (patch já em main por outro caminho)' "$br"
    return 0
  fi
  if [ "$work_state" = "unknown" ]; then
    printf 'R5|git cherry falhou ao comparar %s com origin/main (rig indisponível, lock, ou ref stale) — não dá pra confirmar se há trabalho único, não é seguro tratar como órfã' "$br"
    return 0
  fi

  # Epoch da última reprovação, do MARKER (não do label — armadilha C).
  # ⚠️ self-audit pré-gate (resubmissão): a versão anterior usava
  # `date -d "${d:-now}"` como fallback quando $d vinha vazio (sem veredito
  # FAIL, caso normal da armadilha D) — em qualquer host onde `date -d now`
  # tenha sucesso (GNU date; BSD date FALHA nisso, o que mascarava o bug
  # neste Mac), isso substitui silenciosamente "não sei/não há" pelo epoch
  # de AGORA, e last_fail_epoch nunca mais fica vazio — quebrando a própria
  # detecção de armadilha D mais abaixo. Sem "$d" não HÁ o que parsear:
  # sai vazio, sem tentar nenhum comando de data.
  #
  # ⚠️ self-audit ciclo 3 (revisor, ga-di6t52): `bd show --json` OMITE
  # comments por padrão — precisa de --include-comments explícito
  # (confirmado ao vivo contra o bd real: .comments ausente do JSON sem a
  # flag, mesmo em bead com comentário de verdade). Sem isto, tanto
  # last_fail_epoch quanto verdict (mais abaixo) ficavam SEMPRE vazios em
  # produção — R2 e R3 nunca disparavam, e a mensagem de armadilha D em R5
  # mentia pra TODO bead, inclusive os com veredito FAIL real registrado.
  # O selftest não pegou porque o shim de `bd` sempre devolvia comments,
  # flag ou não (ver nota em gate-auto-unblock.selftest.sh). Busca UMA
  # vez com a flag e reaproveita pro verdict abaixo — antes eram duas
  # chamadas bd show por bead, e --include-comments é documentadamente
  # mais custosa ("may be slow on issues with many comments").
  # ⚠️ self-audit final (mesma classe, agora aplicada a esta PRÓPRIA
  # chamada): captura show_rc — se este bd show falhar, last_fail_epoch
  # e verdict ficam vazios pelo MESMO motivo de "confirmei vazio", mas
  # aqui o motivo real é "não consegui checar". Não-destrutivo (R2/R3 já
  # ficam seguros com last_fail_epoch/verdict vazios, e R5 nunca muta) —
  # mas a MENSAGEM de R5 não pode dizer "nenhum veredito FAIL encontrado"
  # (que implica checagem bem-sucedida) quando na verdade a checagem nem
  # rodou. show_rc alimenta essa distinção na mensagem de R5 abaixo.
  local show_json show_rc
  show_json="$("$BD" -C "$rig" show "$id" --json --include-comments 2>/dev/null)"
  show_rc=$?
  last_fail_epoch="$(printf '%s' "$show_json" \
    | jq -r '[.[0].comments[]?|select((.text//"")|test("GATE-FEEDBACK|VERDICT: FAIL"))]|last|.created_at // empty' 2>/dev/null \
    | { read -r d; [ -n "${d:-}" ] || exit 0; date -j -f '%Y-%m-%dT%H:%M:%SZ' "$d" '+%s' 2>/dev/null || date -d "$d" '+%s' 2>/dev/null; })"

  tip="$(branch_tip_epoch "$rig" "$br")"

  # ── ga-ph10ox5: bead ESTACIONADA pelo dispatcher (ga-5w2gpw) — ver "UM DÉCIMO ESTADO" no topo ──
  # Se o ÚLTIMO evento do gate nesta bead é o estacionamento (o comentário não é mais velho que a última reprovação, ou não há
  # reprovação), R2, R3 e R4 — as que tiram a trava e mandam a bead de volta — só agem se o diff ATUAL cabe; senão o dispatcher
  # estacionaria de novo e o loop volta. R1 já passou (sem trabalho único não há o que medir); R5 só comenta e fica fora desta trava.
  # vazio (nenhum comentário de estacionamento) → segue R2-R5 como antes; falhou/ilegível (jq sobre o JSON do bd show) → o mesmo
  # vazio, mas a fonte é a MESMA de last_fail_epoch e verdict: o show que falhou já deixou R2 e R3 sem referência. Resta o R4, que
  # só lê labels e nessa falha rara ainda pode agir — uma vez por ponta (ga-dv2gk) —, e a varredura seguinte já lê o park.
  local park_ts park_epoch fit f_state f_lines f_bytes f_ll f_lb
  park_ts="$(printf '%s' "$show_json" \
    | jq -r --arg re "$GATE_PARK_RE" '[.[0].comments[]?|select((.text//"")|test($re))]|last|.created_at // empty' 2>/dev/null)"
  if [ -n "$park_ts" ]; then
    # vazio/ilegível (o date não leu o carimbo) → ordem DESCONHECIDA: o estacionamento conta como o mais recente e o diff é medido;
    # nunca se presume que ele é antigo. Empate de carimbo (-ge) pelo mesmo motivo.
    park_epoch="$(date -j -f '%Y-%m-%dT%H:%M:%SZ' "$park_ts" '+%s' 2>/dev/null || date -d "$park_ts" '+%s' 2>/dev/null)"
    if [ -z "${last_fail_epoch:-}" ] || [ -z "${park_epoch:-}" ] || [ "$park_epoch" -ge "$last_fail_epoch" ] 2>/dev/null; then
      # vazio/ilegível (diff_fit morreu sem imprimir a linha) → f_state fica vazio e cai no ramo "*" abaixo: SEM-MEDIDA, inerte
      fit="$(diff_fit "$rig" "$br")"
      read -r f_state f_lines f_bytes f_ll f_lb <<< "$fit"
      case "${f_state:-}" in
        fits) : ;;   # o dispatcher aceitaria de volta: R2-R5 decidem como sempre
        over)
          printf 'HOLD|o último evento do gate nesta bead é o estacionamento do dispatcher (ga-5w2gpw), não um veredito, e o diff de %s contra origin/main segue acima do teto (%s linhas / %s bytes medidos, teto %s linhas / %s bytes): R2, R3 e R4 não re-gateiam — o dispatcher estacionaria de novo (ga-ph10ox5); dividir a entrega ou decisão do Mayor' \
            "$br" "${f_lines:-?}" "${f_bytes:-?}" "${f_ll:-?}" "${f_lb:-?}"
          return 0 ;;
        nolib)
          printf 'SEM-MEDIDA|o último evento do gate nesta bead é o estacionamento do dispatcher (ga-5w2gpw) e não há régua para medir o diff de %s: gate-review-task.lib.sh ausente ou ilegível ao lado do script — R2, R3 e R4 ficam inertes (ga-ph10ox5), a próxima varredura tenta de novo' "$br"
          return 0 ;;
        *)
          printf 'SEM-MEDIDA|o último evento do gate nesta bead é o estacionamento do dispatcher (ga-5w2gpw) e não consegui medir o diff de %s contra origin/main (git diff falhou ou voltou sem texto: base ou ref ausente, lock, rig indisponível) — não dá pra saber se o dispatcher aceitaria de volta; R2, R3 e R4 ficam inertes (ga-ph10ox5), a próxima varredura tenta de novo' "$br"
          return 0 ;;
      esac
    fi
  fi

  # R2 — branch mudou depois da reprovação.
  if [ -n "$tip" ] && [ -n "${last_fail_epoch:-}" ] && [ "$tip" -gt "$last_fail_epoch" ] 2>/dev/null; then
    printf 'R2|branch %s tem commit posterior à última reprovação: o veredito fala de código que não existe mais' "$br"
    return 0
  fi

  # R4 antes de R3: se o mesmo ponto falhou N vezes, o problema é de
  # ESCOPO. Redespachar com instrução (R3) produziria a 5ª rodada.
  # Conta sobre $labels (já buscado por main()) — não mais bd show novo.
  local fails
  fails="$(printf '%s\n' "$labels" | grep -c '^gate-sha-failed:')"
  if [ "${fails:-0}" -ge 3 ]; then
    printf 'R4|%s reprovações registradas: escala de ESCOPO — exigir conserto de classe + teste estrutural, não mais um caso' "$fails"
    return 0
  fi

  # R3 — veredito nomeia trabalho delimitado.
  # Reaproveita show_json (buscado acima com --include-comments) — mesmo
  # bug/mesmo fix que last_fail_epoch, mesma chamada bd show.
  verdict="$(printf '%s' "$show_json" \
    | jq -r '[.[0].comments[]?|select((.text//"")|test("VERDICT: FAIL"))]|last|.text // empty' 2>/dev/null)"
  if printf '%s' "$verdict" | grep -E '\.(py|sh|go|js|html|json)\b' >/dev/null; then
    # ⚠️ (revisor, gate-run ga-oaqy39, blocking issue 3): $verdict era
    # extraído e usado SÓ no teste grep -q acima — o texto nunca chegava
    # ao retorno de decide() nem ao comentário de main(), então
    # "redespachar COM a instrução do veredito" era uma alegação sem
    # efeito (comentário promete mais do que o código entrega). Sanitiza
    # pra UMA linha limitada — sem newline (main()'s `IFS='|' read -r
    # rule why <<<` só lê a primeira linha, um veredito real e
    # multi-linha truncaria em silêncio) e sem '|' (é o separador de
    # campo do protocolo Rn|why deste script) — e propaga de verdade.
    # ⚠️ (revisor, 2ª rodada adversarial): `cut -c1-200` é POR BYTE sob
    # LC_ALL=C (confirmado ao vivo neste host — locale desta cidade, e o
    # plist launchd nem seta LC_ALL/LANG, então herda C por padrão), não
    # por CARACTERE — um corte no meio de um caractere UTF-8 multi-byte
    # (ç, ã, é — este texto é majoritariamente PT-BR) produz bytes
    # inválidos que quebram o `jq` de QUALQUER leitura futura deste bead.
    # `iconv -f UTF-8 -t UTF-8 -c` descarta silenciosamente a sequência
    # incompleta ao final em vez de propagá-la — verificado empiricamente
    # (corte forçado no meio de "çã": sem isto vira erro de decode; com
    # isto, UTF-8 válido).
    local verdict_line
    verdict_line="$(printf '%s' "$verdict" | tr '\n' ' ' | tr '|' '-' | cut -c1-200 \
      | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null)"
    printf 'R3|veredito nomeia arquivo específico: trabalho delimitado, redespachar COM a instrução extraída — "%s"' "$verdict_line"
    return 0
  fi

  # R5 — nada decidiu.
  # Armadilha (D): se last_fail_epoch está vazio, não é que a branch não
  # mudou "depois" da reprovação — é que NENHUM veredito FAIL foi achado
  # (ga-xt8zrf: label dizia "failed", revisor tinha dado PASS, quem falhou
  # foi corrida entre irmãs). A mensagem de R2 tem que dizer a diferença,
  # senão o Mayor lê "houve reprovação, branch não mudou" quando na
  # verdade não há reprovação nenhuma registrada.
  local r2_why
  if [ "$show_rc" -ne 0 ]; then
    r2_why='bd show --include-comments falhou — não dá pra confirmar se há ou não veredito FAIL, não é seguro presumir nenhum (distinto de armadilha D: aqui a checagem não RODOU)'
  elif [ -z "${last_fail_epoch:-}" ]; then
    r2_why='nenhum veredito FAIL encontrado nos comentários — o label pode ser espúrio (armadilha D: reprovação de processo, não de qualidade)'
  else
    r2_why='sem commit após a reprovação'
  fi
  printf 'R5|R1 não (branch %s tem trabalho único) · R2 não (%s) · R4 não (%s reprovações, abaixo de 3) · R3 não (veredito não nomeia arquivo)' "$br" "$r2_why" "${fails:-0}"
}

# apply_and_report <rig> <id> <labels> <rule> <why> <sucesso-sufixo> —
# chamada comum a R1-R4: strip_lock + note. Devolve 0 SÓ se as duas
# confirmarem sucesso de verdade (revisor, gate-run ga-oaqy39, blocking
# issue 1) — main() reporta FALHA em vez de contar como "destravada"
# quando qualquer uma falha, em vez do say/acted++ incondicional de antes.
# ⚠️ (revisor, 2ª rodada adversarial, achado D): o TEXTO do comentário é
# escolhido DEPOIS de strip_lock rodar, não antes — a versão anterior
# montava o texto de sucesso e mandava pro note() incondicionalmente,
# então mesmo quando o log do script já dizia "FALHA", o COMENTÁRIO
# PERMANENTE no bead ainda afirmava "labels removidos... nenhum humano
# precisou olhar". O rastro de auditoria tem que refletir o que
# REALMENTE aconteceu, não o que a regra pretendia fazer.
# ⚠️ (self-audit, achando o achado D próprio, ao escrever o teste): a
# PRIMEIRA correção passava o <sucesso-sufixo> JÁ MONTADO pra dentro da
# mensagem de FALHA também ("Tentativa era: ..."), pra dar contexto — mas
# esse sufixo de sucesso ("Nenhum humano precisou olhar") é EXATAMENTE o
# tipo de frase que um leitor futuro (humano ou automação fazendo
# substring-match) pode ler fora de contexto e concluir sucesso onde
# houve falha. Agora <rule>/<why> (a DECISÃO, neutra) são compartilhados
# entre os dois casos, e o sufixo de OUTCOME ("Nenhum humano precisou
# olhar", "Re-submeter ao gate", etc.) só entra na mensagem quando o
# sucesso é REAL — a mensagem de falha nunca contém frase de sucesso.
apply_and_report() {
  local rig="$1" id="$2" labels="$3" rule="$4" why="$5" success_suffix="$6"
  local strip_rc=0 note_ok=1 note_text had_na=0
  carries_mayor_next_action "$labels" && had_na=1
  strip_lock "$rig" "$id" "$labels" || strip_rc=$?
  case "$strip_rc" in
    0)
      note_text="AUTO-DESTRAVE $rule (ga-stu930): $why. $success_suffix"
      # ga-fykclp: o rastro tem que dizer que ESTE script tirou o marcador — quem
      # investigar um next-action:mayor sumido acha aqui o porquê, e a "Pergunta:"
      # dele segue nos comentários. Se o marcador era por outro motivo, readicionar.
      [ "$had_na" = "1" ] && note_text="$note_text next-action:mayor também removido (ga-fykclp): coexistia com gate:needs-human*, e mantê-lo seguiria vetando o despacho do Pilot mesmo sem o gate. A \"Pergunta:\" dele continua nos comentários; se o marcador era por outro motivo que não a trava, readicione."
      ;;
    2)
      # next-action:mayor não saiu → o gate nem foi tentado (ver strip_lock).
      note_text="AUTO-DESTRAVE $rule FALHOU (ga-fykclp): $why — mas bd label remove next-action:mayor falhou; NENHUMA label gate:needs-human* foi tocada (o bead segue travado e a próxima varredura tenta de novo). next-action:mayor PODE AINDA ESTAR PRESENTE."
      ;;
    *)
      note_text="AUTO-DESTRAVE $rule FALHOU (ga-stu930): $why — mas bd label remove falhou pra uma ou mais variantes gate:needs-human*; label(s) podem AINDA ESTAR PRESENTES, NÃO trate este bead como destravado."
      [ "$had_na" = "1" ] && note_text="$note_text (next-action:mayor, esse sim, já foi removido.)"
      ;;
  esac
  note "$rig" "$id" "$note_text" || note_ok=0
  [ "$strip_rc" = "0" ] && [ "$note_ok" = "1" ]
}

# ── varredura ──────────────────────────────────────────────────────────
main() {
  local rig id variant rule why n=0 acted=0 labels held=0 unmeasured=0
  for rig in "$CITY" "${WA_RIG:-/Users/athos/gt/whatsapp_automation}" "${PS_RIG:-/Users/athos/gt/property_scrapers}"; do
    [ -d "$rig" ] || continue
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      n=$((n+1))
      # ⚠️ (revisor, 2ª rodada adversarial, achados A/B): labels buscadas
      # UMA vez aqui e propagadas — não mais uma chamada bd show por
      # função (lock_variant/has_protected_variant/strip_lock/decide
      # antes cada uma rebuscava, sem cache, criando uma corrida real
      # entre validar proteção e agir). Se a busca falhar, NÃO dá pra
      # confirmar proteção nem trabalho — pula o bead (a próxima
      # varredura tenta de novo), nunca trata "não consegui saber" como
      # "confirmei que está tudo bem".
      labels="$(fetch_labels "$rig" "$id")"
      if [ $? -ne 0 ]; then
        say "SKIP $id — bd show falhou ao buscar labels; não é seguro decidir sem confirmar o estado atual (próxima varredura tenta de novo)"
        continue
      fi
      variant="$(lock_variant "$labels")"
      if has_protected_variant "$labels"; then
        say "SKIP $id — carrega variante protegida (NAO TOCA) entre as labels gate:needs-human* presentes (pode coexistir com uma unblockable, ex. '$variant' — armadilha E); nenhuma label é tocada"
        continue
      fi
      if has_reclaim_escalation "$labels"; then
        # ga-18uhg0 (triagem do Mayor, Opção B): pula decide() de propósito —
        # R1-R4 tirariam conclusão OPOSTA da MESMA evidência "sem branch/
        # commit" que já escalou este bead (ga-egd5av). Nenhuma das quatro
        # pode decidir por ele; força sempre R5 (chamar humano), reusando o
        # MESMO cooldown/dedup do bloco R5 abaixo — isto não é uma escalação
        # nova, é a mesma trava, então também não deve virar spam.
        rule="R5"
        why="bead carrega pilot:reclaim-count:escalated-at-* (reclaim-cap esgotado, ga-egd5av) — R1-R4 pulados incondicionalmente: a mesma evidência 'sem branch/commit' que R1-R4 leriam já é o motivo pelo qual isto foi escalado, não uma trava órfã (triagem ga-18uhg0)"
      elif has_fix_attempt_cap_escalation "$labels"; then
        # ga-3pkhtc: mesma técnica do bloco reclaim acima, cap irmão — pula
        # decide() (e portanto R1-R4) incondicionalmente; força sempre R5.
        rule="R5"
        why="bead carrega gate:fix-attempt:N com N >= ${GATE_AUTO_UNBLOCK_FIX_ATTEMPT_CAP} (circuit-breaker de quality-gate-dispatcher.sh esgotado e VERIFICADO, ga-55syh) — R1-R4 pulados incondicionalmente: R1 leria 'sem commit novo' como trava órfã e R4 leria as reprovações repetidas como caso pra redespachar com teste mais forte; nenhuma das duas pode decidir por um bead onde outro subsistema já determinou que o auto-retry tem que parar (ga-3pkhtc)"
      elif has_parked_by_design "$labels"; then
        # ga-m8u5or: discovery:source SEM story:approved = estacionada de
        # propósito até o sign-off do Athos. Fica DEPOIS das duas escalações
        # acima de propósito (ver has_parked_by_design): cap/reclaim esgotado
        # é evidência de que alguém despachou e falhou, "um humano precisa
        # olhar" — o estacionamento não a silencia. Com story:approved o
        # predicado é falso e a bead cai no decide() abaixo (R1-R5 normais).
        say "SKIP $id — carrega discovery:source sem story:approved: parada de propósito até o sign-off do Athos, não é trava órfã (ga-m8u5or); nenhuma label é tocada"
        continue
      else
        # ⚠️ (ga-hi28wr) decide() roda ANTES do `IFS='|' read`, não dentro da
        # here-string dele: no bash 3.2 de /bin/bash (o que o plist usa) a
        # atribuição temporária de IFS já está valendo quando o `$(decide …)` da
        # here-string é expandido, e decide() inteira rodava com IFS='|'. Isso
        # nunca importou enquanto nada ali dependia de word splitting — até
        # branch_for passar a ler GC_DELIVERY_BRANCH_PREFIXES da lib com
        # `for _p in $LISTA`: com IFS='|' vira UMA palavra, nenhum glob casa,
        # branch_for devolve vazio com rc 0 e TODO bead lia como R1.
        local decided
        decided="$(decide "$rig" "$id" "$labels")"
        IFS='|' read -r rule why <<< "$decided"
      fi
      case "$rule" in
        R1)
          if apply_and_report "$rig" "$id" "$labels" "R1" "trava órfã — $why" "Labels de gate removidos; bead volta à fila. Nenhum humano precisou olhar."; then
            say "R1 $id — $why"; acted=$((acted+1))
          else
            say "FALHA R1 $id — bd label remove ou bd comment falhou (label pode ainda estar presente); verificar manualmente — $why"
          fi ;;
        R2)
          if apply_and_report "$rig" "$id" "$labels" "R2" "$why" "Re-submeter ao gate: o veredito anterior é sobre código que já mudou."; then
            say "R2 $id — $why"; acted=$((acted+1))
          else
            say "FALHA R2 $id — bd label remove ou bd comment falhou (label pode ainda estar presente); verificar manualmente — $why"
          fi ;;
        R3)
          if apply_and_report "$rig" "$id" "$labels" "R3" "$why" "Redespachado com a instrução do veredito, não com 'conserte'."; then
            say "R3 $id — $why"; acted=$((acted+1))
          else
            say "FALHA R3 $id — bd label remove ou bd comment falhou (label pode ainda estar presente); verificar manualmente — $why"
          fi ;;
        R4)
          # ga-dv2gk: idempotência por estado de branch — ver comentário
          # da regra R4 no topo do arquivo e r4_already_acted() acima.
          # Recalcula br/tip aqui (decide() não expõe: contrato "rule|why"
          # continua puro para R1/R2/R3/R5) — chamadas locais de git,
          # baratas, só neste ramo.
          # Se este segundo lookup falhar (rc 2, stdout vazio) o tip fica vazio:
          # r4_already_acted não suprime e nada é carimbado — o mesmo fallback de
          # sempre pra tip ilegível, agora também pra lookup ilegível.
          local r4_br r4_tip
          r4_br="$(branch_for "$rig" "$id")"
          r4_tip="$(branch_tip_epoch "$rig" "$r4_br")"
          if r4_already_acted "$id" "$r4_tip"; then
            say "R4 $id — escalação suprimida (mesmo tip de branch já escalado, sem commit novo desde então) — $why"
          elif apply_and_report "$rig" "$id" "$labels" "R4" "$why" "⚠️ NÃO faça o 5º conserto pontual — o padrão de repetição É o achado. Exigir teste ESTRUTURAL, que trave a forma do código."; then
            [ -n "$r4_tip" ] && mark_r4_acted "$id" "$r4_tip"
            say "R4 $id — $why"; acted=$((acted+1))
          else
            say "FALHA R4 $id — bd label remove ou bd comment falhou (label pode ainda estar presente); verificar manualmente — $why"
          fi ;;
        R5)
          local r5_count r5_rc
          r5_count="$(r5_alert_eligible "$id")"; r5_rc=$?
          if [ "$r5_rc" -eq 0 ] && r5_triagem "$rig" "$id" "$r5_count" "$why"; then
            :   # ga-eoic236: tratado pela triagem (dog); nada ao Mayor
          elif [ "$r5_rc" -ne 0 ]; then
            say "R5 $id — escalação suprimida (cooldown ${R5_ALERT_COOLDOWN}s não decorrido desde a tentativa #$r5_count; mesmo motivo, nada mudou) — $why"
          elif note "$rig" "$id" "AUTO-DESTRAVE R5 (ga-stu930): nenhuma regra decidiu — $why. Escalando ao Mayor COM o motivo, que é o que a trava antiga não fazia. (tentativa #$r5_count — próxima re-escalação só após ${R5_ALERT_COOLDOWN}s se ainda não resolvido; ga-9e0j8)"; then
            mark_r5_alerted "$id" "$r5_count"
            say "R5 $id — escalado (tentativa #$r5_count): $why"
          else
            say "FALHA R5 $id — bd comment falhou, escalação NÃO registrada no bead; verificar manualmente — $why"
          fi ;;
        HOLD)
          # ga-ph10ox5: inerte por desenho — nenhuma label, nenhum comentário; o Mayor já foi avisado pelo dispatcher ao estacionar.
          say "HOLD $id — $why"; held=$((held+1)) ;;
        SEM-MEDIDA)
          say "SEM-MEDIDA $id — $why"; unmeasured=$((unmeasured+1)) ;;
        *)
          say "ERRO $id — decide() não devolveu regra (saída: '$rule')" ;;
      esac
    done < <("$BD" -C "$rig" list --json --limit 0 2>/dev/null \
              | jq -r '.[]|select(.status!="closed")|select((.labels//[])|any(startswith("gate:needs-human")))|.id' 2>/dev/null)
  done
  say "gate-auto-unblock: $n travadas examinadas, $acted destravadas sem humano, $held seguradas (estacionadas pelo dispatcher, diff acima do teto), $unmeasured sem medir o diff"
}

main "$@"
