#!/usr/bin/env bash
# pool-preamble-measure.selftest.sh — ga-aijm2v.6: a ferramenta que MEDE o corte tem que estar certa, senão o critério de aceite
# ("caiu >= 40k tokens, medido") vira número sem lastro. Fixtures sintéticas, hermético (PPM_PROJECTS / PPM_GATE_LOG).
# Cada caso existe por um erro real que a 1ª versão da ferramenta teve ou poderia ter:
#   * mensagem <synthetic> de uso 0 contada como "1º turno = 0" (corrompia a cauda baixa — achado medindo o baseline)
#   * sessão de subagente (isSidechain) contada como sessão de pool
#   * "1ª tentativa" contando re-execução de bead cuja 1ª execução foi ANTES da janela
#   * linhas ilegíveis do log do gate derrubando a leitura (havia 20 de 14.6k) / dry_run contado como rodada real
#   * veredito de queda sem controle histórico (o gate varia sozinho: um corte arbitrário mostrou -25 pontos, p~0)
#   * tool_use contada DEPOIS do dedup por message.id: o Claude Code grava 1 registro por bloco (thinking/text/tool_use) com o MESMO id, então só
#     ~1 de cada 9 tool_use era vista e "nenhuma tentativa de tool negada" significava "não consegui ver" (gate ga-0g70nl, bloqueante 1)
#   * terceiro estado em todo lugar: papel sem sessão = SEM DADO; queda significativa sem histórico = "não sei"; sessão sem timestamp != "sem sessão";
#     transcrito apagado no meio da varredura não derruba a medição e é CONTADO
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$SELF_DIR/pool-preamble-measure.py"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
W="$(mktemp -d "${TMPDIR:-/tmp}/pool-measure-selftest.XXXXXX")"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/projects/-p1"

echo "== first-turn: papel pelo beacon, before/after pelo corte, ruído fora"
python3 - "$W/projects/-p1" <<'EOF'
import json, sys
d = sys.argv[1]
def sess(name, alias, ts, first, extra=()):
    rows = [{"type": "user", "timestamp": ts, "message": {"content": f"[gascity] {alias} • {ts}\n\n# ctx"}}]
    rows.append({"type": "assistant", "timestamp": ts, "message": {"id": "m0", "model": "<synthetic>", "usage": {"input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}, "content": []}})
    rows.append({"type": "assistant", "timestamp": ts, "message": {"id": "m1", "usage": {"input_tokens": 2, "cache_creation_input_tokens": first - 502, "cache_read_input_tokens": 500}, "content": [{"type": "tool_use", "name": "Bash"}, {"type": "tool_use", "name": "SendMessage"}]}})
    rows.append({"type": "assistant", "isSidechain": True, "timestamp": ts, "message": {"id": "s1", "usage": {"input_tokens": 9, "cache_creation_input_tokens": 999999, "cache_read_input_tokens": 0}, "content": [{"type": "tool_use", "name": "Artifact"}]}})
    rows += list(extra)
    open(f"{d}/{name}.jsonl", "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
# antes do corte (23/09): dog 1502 e 1702 ; depois: dog 502 e 702 ; um gate-reviewer só depois ; um beacon desconhecido
sess("a", "gastown.dog-1", "2026-09-20T10:00:00Z", 1502); sess("b", "gastown.dog-2", "2026-09-21T10:00:00Z", 1702)
sess("c", "gastown.dog-3", "2026-09-26T10:00:00Z", 502);  sess("d", "gastown.dog-4", "2026-09-27T10:00:00Z", 702)
sess("e", "gate-reviewer-adhoc-abc123", "2026-09-26T11:00:00Z", 900); sess("f", "refino-gate-reviewer-adhoc-1", "2026-09-26T12:00:00Z", 800)
# controle positivo do denied-attempts: um dog DEPOIS do corte que chama Workflow (negada a todo papel de pool).
# Layout REAL do Claude Code: UM registro JSONL por bloco de conteúdo, todos com o MESMO message.id (thinking / text / tool_use), cada um
# repetindo o `usage`. Aqui a tool_use é o 3º registro do id "m9": um dedup por message.id ANTES de contar tool_use (a 1ª versão da ferramenta)
# NÃO a enxerga. O controle antigo punha a tool_use no 1º e único registro do id — passava no vácuo (veredito do gate ga-0g70nl).
U = {"input_tokens": 1, "cache_creation_input_tokens": 10, "cache_read_input_tokens": 10}
wf = [[{"type": "thinking", "thinking": "vou chamar Workflow"}], [{"type": "text", "text": "chamando"}], [{"type": "tool_use", "id": "toolu_wf1", "name": "Workflow", "input": {}}]]
sess("g", "gastown.dog-5", "2026-09-26T13:00:00Z", 600, extra=[{"type": "assistant", "timestamp": "2026-09-26T13:00:01Z", "message": {"id": "m9", "usage": U, "content": b}} for b in wf])
EOF
out="$(PPM_PROJECTS="$W/projects" python3 "$TOOL" first-turn --since-hours 100000 --cutover 2026-09-23T00:00:00Z --json)"
cat > "$W/chk.py" <<'EOF'
import json, sys
d = json.load(sys.stdin)["roles"]; errs = []
def chk(c, m):
    if not c: errs.append(m)
dog = d["dog"]
chk(dog["before"]["n"] == 2 and dog["before"]["median"] == 1602, "dog antes: %r" % (dog["before"],))
chk(dog["after"]["n"] == 3 and dog["after"]["median"] == 600, "dog depois: %r" % (dog["after"],))
chk(d["gate-reviewer"]["after"]["median"] == 900 and d["gate-reviewer"]["before"]["n"] == 0, "gate-reviewer (beacon gate-reviewer-adhoc-*)")
chk("refino-gate-reviewer" in d and d["refino-gate-reviewer"]["after"]["median"] == 800, "refino-gate-reviewer não pode cair em gate-reviewer (ordem das regras)")
chk(all(v["after"]["median"] != 1000501 for v in d.values() if v["after"]["n"]), "subagente (isSidechain) foi contado como sessão")
chk(all(v["before"]["p10"] != 0 for v in d.values() if v["before"]["n"]), "synthetic de uso 0 virou 1º turno = 0")
print("\n".join("      ✗ " + e for e in errs)); sys.exit(1 if errs else 0)
EOF
echo "$out" | python3 "$W/chk.py" && ok "papéis por beacon, corte before/after, sidechain e synthetic-0 ignorados" || bad "first-turn diverge (ver acima)"
echo "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin)["roles"]; print("   dog antes/depois:", d["dog"]["before"]["median"], "->", d["dog"]["after"]["median"])'

echo "== denied-attempts: tool negada aparece; sessão anterior ao corte não conta"
o="$(PPM_PROJECTS="$W/projects" python3 "$TOOL" denied-attempts --since-hours 100000 --cutover 2026-09-23T00:00:00Z 2>&1)"
echo "$o" | grep -q "dog: tentou tool NEGADA: {'Workflow': 1}" && ok "controle positivo: dog que chamou Workflow (negada) FOI sinalizado" || { bad "não sinalizou o dog que chamou Workflow"; echo "$o" | sed 's/^/      /'; }
# gate-reviewer chamou SendMessage: NÃO é negada ao revisor (fica por decisão do manifesto) -> sem alerta pra ele
echo "$o" | grep -q 'gate-reviewer: tentou' && bad "sinalizou SendMessage do revisor, que NÃO é negada" || ok "SendMessage do revisor não é sinalizada (fica por decisão do manifesto)"
PPM_PROJECTS="$W/projects" python3 "$TOOL" denied-attempts --since-hours 100000 --cutover 2026-09-23T00:00:00Z --strict >/dev/null 2>&1; [ $? -eq 1 ] && ok "--strict sai 1 quando há tentativa" || bad "--strict deveria sair 1"
PPM_PROJECTS="$W/projects" python3 "$TOOL" denied-attempts --since-hours 100000 --cutover 2026-09-27T00:00:00Z --strict >/dev/null 2>&1; [ $? -eq 0 ] && ok "sessões ANTERIORES ao corte não contam (sai 0)" || bad "sessão anterior ao corte contou"

echo "== terceiro estado: ausência de dado NÃO pode virar 'tudo certo'"
PPM_PROJECTS="$W/projects" python3 "$TOOL" denied-attempts --since-hours 100000 --cutover 2099-01-01T00:00:00Z >"$W/o1" 2>&1; rc=$?
{ [ $rc -eq 2 ] && grep -q 'SEM AMOSTRA' "$W/o1" && ! grep -q 'nenhuma tentativa de tool negada' "$W/o1"; } && ok "denied-attempts sem NENHUMA sessão depois do corte -> SEM AMOSTRA (exit 2), não 'nenhuma tentativa'" || { bad "denied-attempts com zero sessões deveria ser SEM AMOSTRA (rc=$rc)"; sed 's/^/      /' "$W/o1"; }
PPM_PROJECTS="$W/projects" python3 "$TOOL" first-turn --since-hours 100000 --roles nao-existe >"$W/o2" 2>&1; rc=$?
{ [ $rc -eq 2 ] && grep -q 'SEM AMOSTRA' "$W/o2"; } && ok "first-turn sem sessão -> SEM AMOSTRA (exit 2), não tabela vazia" || { bad "first-turn vazio deveria ser SEM AMOSTRA (rc=$rc)"; sed 's/^/      /' "$W/o2"; }
PPM_PROJECTS="$W/nao-existe" python3 "$TOOL" first-turn --since-hours 24 >"$W/o3" 2>&1; rc=$?
{ [ $rc -ne 0 ] && grep -q 'não encontrado' "$W/o3"; } && ok "diretório de transcritos ausente falha ALTO" || { bad "diretório ausente deveria falhar alto (rc=$rc)"; sed 's/^/      /' "$W/o3"; }

echo "== gate-rate: só 1ª execução do bead, dry_run/ilegível fora, histórico como controle"
python3 - "$W/gate.jsonl" <<'EOF'
import json, sys, datetime as dt
T = dt.datetime(2026, 9, 25, 0, 0, tzinfo=dt.timezone.utc); rows = []
def run(bead, ts, res, dry="0", ev="dispatcher_complete", rig="gascity"):
    rows.append(json.dumps({"ts": ts.strftime("%Y-%m-%dT%H:%M:%SZ"), "event": ev, "bead": bead, "rig": rig, "result": res, "dry_run": dry}))
h = lambda x: dt.timedelta(hours=x)
for i in range(10): run(f"b{i}", T - h(30), "PASS" if i < 8 else "FAIL")          # ANTES: 8/10
for i in range(10): run(f"a{i}", T + h(5), "PASS" if i < 4 else "FAIL")           # DEPOIS: 4/10
run("b0", T + h(6), "FAIL")                                                       # re-execução de bead cuja 1ª foi antes: NÃO conta como 1ª tentativa do depois
run("a99", T + h(7), "FAIL", dry="1")                                             # dry-run: fora
run("a98", T + h(7), "PASS", ev="guard_queued")                                   # outro evento: fora
rows.append("{ isto não é json")                                                  # linha ilegível: pula e conta
for w in (1, 2, 3):                                                               # histórico: 3 janelas de 48h com 20 beads a 80%
    for i in range(20): run(f"h{w}_{i}", T - h(48 * w) - h(30), "PASS" if i < 16 else "FAIL")
open(sys.argv[1], "w").write("\n".join(rows) + "\n")
EOF
o="$(PPM_GATE_LOG="$W/gate.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z --window-hours 48 --history-windows 3 2>&1)"; rc=$?
echo "$o" | grep -q 'ANTES .*8/10' && echo "$o" | grep -q 'DEPOIS .*4/10' && ok "ANTES 8/10 e DEPOIS 4/10 (re-execução, dry-run e outro evento não entram)" || { bad "contagem 1ª tentativa errada:"; echo "$o" | sed 's/^/      /'; }
echo "$o" | grep -q 'linhas ilegíveis do log ignoradas: 1' && ok "linha ilegível pulada E contada" || bad "linha ilegível não foi contada"
{ [ $rc -eq 1 ] && echo "$o" | grep -q 'VEREDITO: ALERTA'; } && ok "queda significativa E abaixo de todo o histórico -> ALERTA (exit 1)" || { bad "esperava ALERTA (rc=$rc)"; echo "$o" | sed 's/^/      /' | tail -6; }
echo "== classify_fail_reason(): formas REAIS que quality-gate-dispatcher.sh produz, íntegras E truncadas a 200 chars (gate-fix-1, ga-w3yvoz)"
# quality-gate-dispatcher.sh:8901 grava só `head -1 | tr '\n' ' ' | cut -c1-200` de FAIL_REASONS no log --
# o texto que classify_fail_reason() recebe em produção é SEMPRE a versão truncada, nunca o texto completo.
# O veredito do gate (ga-j3fjog) pegou 3 formas mecânicas reais que a 1ª versão perdia (virava "review"):
# verdict:TIMEOUT por revisor, no-verdict-label, e "Post-merge integrity check failed" (não começa com
# "Merge failed", cai fora do startswith). Também cobre o caso NEGATIVO que a 1ª correção introduziria se só
# trocasse o marcador sem entender o porquê: o fail-safe de comentário ilegível (ga-w7pm55 fail-safe) usa o
# MESMO texto de label ("Reviewer N verdict:pending: ...") do caso genuinamente mecânico -- casar o label cru
# confundiria os dois; o marcador certo é a frase que só existe no template mecânico.
o="$(python3 - "$TOOL" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ppm", sys.argv[1])
ppm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ppm)
cfr = ppm.classify_fail_reason

cases = [
    ("verdict:TIMEOUT por revisor (dispatcher ~9945-9950, no reviewer judgment)",
     "Reviewer 1 verdict:TIMEOUT: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment). No reviewer judgment was recorded — the reviewer died or drained before delivering a verdict, so this is an infrastructure failure, not a code rejection: re-submit the SAME commit with /gate-done, no code change needed (ga-w7pm55).",
     "mechanical"),
    ("no-verdict-label (nenhum label verdict: presente; dispatcher ~9945-9950)",
     "Reviewer 1 no-verdict-label: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment). No reviewer judgment was recorded — the reviewer died or drained before delivering a verdict, so this is an infrastructure failure, not a code rejection: re-submit the SAME commit with /gate-done, no code change needed (ga-w7pm55).",
     "mechanical"),
    ("Post-merge integrity check failed (dispatcher ~7238-7244, NÃO começa com 'Merge failed')",
     "Post-merge integrity check failed: merge silently dropped branch changes.",
     "mechanical"),
    ("top-level TIMEOUT, Phase C (dispatcher ~10509)",
     "TIMEOUT: reviewers did not submit verdicts within 30 minutes.",
     "mechanical"),
    ("Merge failed after all-PASS verdict (dispatcher ~7147)",
     "Merge failed after all-PASS verdict. Merge result: conflict. Check git state of rig gascity.",
     "mechanical"),
    ("REGRESSÃO: fail-safe de comentário ilegível, label verdict:pending (ga-w7pm55 fail-safe, dispatcher ~9938) -- FAIL real de revisor, NUNCA mecânico mesmo casando 'verdict:pending'",
     "Reviewer 1 verdict:pending: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment); its comments could not be read this sweep, so a reviewer FAIL cannot be ruled out (ga-w7pm55 fail-safe).",
     "review"),
    ("revisor real, veredito no label (dispatcher ~9938 FAIL_COMMENT branch)",
     "Reviewer 1 FAIL: VERDICT: FAIL — race condition in shared cache",
     "review"),
    ("revisor real, label perdeu a corrida mas comentário ancorado (dispatcher ~9938)",
     "Reviewer 1 FAIL: VERDICT: FAIL — off-by-one in the retry cap",
     "review"),
]

bad_cases = []
for label, reason, expect in cases:
    got = cfr(reason)
    tag = "OK " if got == expect else "BAD"
    print(f"{tag} integral   | {label} | want={expect} got={got}")
    if got != expect:
        bad_cases.append(label + " (integral)")
    truncated = reason[:200]
    got_t = cfr(truncated)
    tag_t = "OK " if got_t == expect else "BAD"
    print(f"{tag_t} truncado200 | {label} | want={expect} got={got_t}")
    if got_t != expect:
        bad_cases.append(label + " (truncado a 200 chars, como o log real grava)")

sys.exit(1 if bad_cases else 0)
EOF
)"
rc=$?
echo "$o" | sed 's/^/      /'
[ $rc -eq 0 ] && ok "classify_fail_reason(): todas as 8 formas reais, íntegras e truncadas a 200 chars, classificadas certo" || bad "classify_fail_reason(): pelo menos uma forma real classificada errado (ver linhas BAD acima)"

echo "== gate-rate: mesmas formas reais, fim-a-fim pelo comando (não só a função isolada) (ga-w3yvoz)"
python3 - "$W/gate_mech.jsonl" <<'EOF'
import json, sys, datetime as dt
T = dt.datetime(2026, 9, 25, tzinfo=dt.timezone.utc); rows = []
def run(bead, ts, res, reason=None):
    r = {"ts": ts.strftime("%Y-%m-%dT%H:%M:%SZ"), "event": "dispatcher_complete", "bead": bead, "rig": "gascity", "result": res, "dry_run": "0"}
    if reason is not None: r["reason"] = reason
    rows.append(json.dumps(r))
h = lambda x: dt.timedelta(hours=x)
# ANTES: 5 FAILs -- 2 de revisão real, 1 timeout de topo, 1 verdict:TIMEOUT por revisor (truncado a 200
# chars como o dispatcher realmente grava), 1 fail-safe de comentário ilegível (verdict:pending -- tem que
# ficar "review", não "mechanical", mesmo casando o label) (2/5 mecânicos)
run("b0", T - h(30), "PASS"); run("b1", T - h(30), "PASS")
run("b2", T - h(30), "FAIL", "Reviewer 1 FAIL: VERDICT: FAIL ")
run("b3", T - h(30), "FAIL", "Reviewer 1 FAIL: VERDICT: FAIL (lens: CORRECTNESS)")
run("b4", T - h(30), "FAIL", "TIMEOUT: reviewers did not submit verdicts within 30 minutes.")
run("b5", T - h(30), "FAIL", "Reviewer 1 verdict:TIMEOUT: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment). No reviewer judgment was recorded — the reviewer died or drained before deli")
run("b6", T - h(30), "FAIL", "Reviewer 1 verdict:pending: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment); its comments could not be read this sweep, so a reviewer FAIL cannot be rule")
# DEPOIS: 3 FAILs -- 1 de revisão real, 1 merge-quebrado-apos-PASS, 1 post-merge-integrity (2/3 mecânicos)
run("a0", T + h(5), "PASS")
run("a1", T + h(5), "FAIL", "Reviewer 1 FAIL: VERDICT: FAIL ")
run("a2", T + h(5), "FAIL", "Merge failed after all-PASS verdict. Merge conflict.")
run("a3", T + h(5), "FAIL", "Post-merge integrity check failed: merge silently dropped branch changes.")
open(sys.argv[1], "w").write("\n".join(rows) + "\n")
EOF
o="$(PPM_GATE_LOG="$W/gate_mech.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z --window-hours 48 --history-windows 1 2>&1)"
echo "$o" | grep -q 'MECÂNICOS.*ANTES 2/5.*DEPOIS 2/3' && ok "breakdown mecânico/revisão fim-a-fim: ANTES 2/5, DEPOIS 2/3 (inclui verdict:TIMEOUT truncado e post-merge-integrity certos, fail-safe verdict:pending NÃO contado)" || { bad "breakdown mecânico ausente ou errado:"; echo "$o" | sed 's/^/      /'; }
# controle: FAILs sem campo "reason" (fixture antiga, sem essa informação) não podem ser CHUTADOS como mecânicos --
# terceiro estado (não sei classificar) tem que cair no lado conservador (review), nunca inflar a contagem mecânica.
o2="$(PPM_GATE_LOG="$W/gate.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z --window-hours 48 --history-windows 3 2>&1)"
echo "$o2" | grep -q 'MECÂNICOS.*ANTES 0/2.*DEPOIS 0/6' && ok "FAIL sem 'reason': classificado como revisão (0 mecânicos), não inventado" || { bad "FAIL sem 'reason' classificado errado:"; echo "$o2" | sed 's/^/      /'; }

# cenário 2: queda pequena/ruidosa DENTRO do histórico não pode alarmar
python3 - "$W/gate.jsonl" <<'EOF'
import json, sys, datetime as dt
T = dt.datetime(2026, 9, 25, tzinfo=dt.timezone.utc); rows = []
def run(bead, ts, res):
    rows.append(json.dumps({"ts": ts.strftime("%Y-%m-%dT%H:%M:%SZ"), "event": "dispatcher_complete", "bead": bead, "rig": "gascity", "result": res, "dry_run": "0"}))
h = lambda x: dt.timedelta(hours=x)
for i in range(40): run(f"b{i}", T - h(30), "PASS" if i < 32 else "FAIL")       # ANTES 80%
for i in range(40): run(f"a{i}", T + h(5), "PASS" if i < 30 else "FAIL")        # DEPOIS 75%  (ruído)
for w, ok_ in ((1, 28), (2, 30)):                                                # histórico 70% e 75%: o DEPOIS está DENTRO da faixa
    for i in range(40): run(f"h{w}_{i}", T - h(48 * w) - h(30), "PASS" if i < ok_ else "FAIL")
open(sys.argv[1], "w").write("\n".join(rows) + "\n")
EOF
o="$(PPM_GATE_LOG="$W/gate.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z --window-hours 48 --history-windows 2 2>&1)"; rc=$?
{ [ $rc -eq 0 ] && ! echo "$o" | grep -q 'VEREDITO: ALERTA'; } && ok "queda dentro da faixa histórica NÃO alarma (exit 0)" || { bad "alarmou queda dentro do ruído histórico (rc=$rc)"; echo "$o" | sed 's/^/      /' | tail -6; }
o="$(PPM_GATE_LOG="$W/none.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z 2>&1)"; rc=$?
{ [ $rc -ne 0 ] && echo "$o" | grep -q 'não encontrado'; } && ok "log ausente falha ALTO (não devolve 0/0 como se fosse ok)" || bad "log ausente deveria falhar alto (rc=$rc)"

echo "== tool_use contada por BLOCO (gate ga-0g70nl, bloqueante 1): registros de um mesmo message.id"
mkdir -p "$W/unit/-p"
python3 - "$W/unit/-p" <<'EOF'
import json, sys
d = sys.argv[1]; U = {"input_tokens": 1, "cache_creation_input_tokens": 100, "cache_read_input_tokens": 50}
def rec(mid, blocks, ts="2026-09-26T10:00:00Z", usage=U):
    return {"type": "assistant", "timestamp": ts, "message": {"id": mid, "usage": usage, "content": blocks}}
rows = [{"type": "user", "timestamp": "2026-09-26T10:00:00Z", "message": {"content": "[gascity] gastown.dog-9 • 2026-09-26T10:00:00\n\n# ctx"}},
        # m20: thinking / text / tool_use(Workflow) em 3 registros do MESMO id
        rec("m20", [{"type": "thinking", "thinking": "x"}]), rec("m20", [{"type": "text", "text": "y"}]),
        rec("m20", [{"type": "tool_use", "id": "toolu_w1", "name": "Workflow", "input": {}}]),
        # m21: DUAS tool_use Bash de ids diferentes em registros diferentes do mesmo message.id
        rec("m21", [{"type": "tool_use", "id": "toolu_b1", "name": "Bash", "input": {}}]),
        rec("m21", [{"type": "tool_use", "id": "toolu_b2", "name": "Bash", "input": {}}]),
        # o MESMO registro repetido (mesmo id de bloco): não pode contar duas vezes
        rec("m21", [{"type": "tool_use", "id": "toolu_b1", "name": "Bash", "input": {}}]),
        # 2 tool_use no MESMO registro
        rec("m22", [{"type": "tool_use", "id": "toolu_r1", "name": "Read", "input": {}}, {"type": "tool_use", "id": "toolu_r2", "name": "Read", "input": {}}]),
        # bloco SEM id (o real sempre traz; sem ele só resta a posição): conta 1 E o residual é declarado, não calado
        rec("m23", [{"type": "tool_use", "name": "Glob", "input": {}}]),
        # subagente: fora
        dict(rec("s1", [{"type": "tool_use", "id": "toolu_s1", "name": "Artifact", "input": {}}]), isSidechain=True)]
open(d + "/u.jsonl", "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
EOF
cat > "$W/unit_chk.py" <<'EOF'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("ppm", sys.argv[1]); ppm = importlib.util.module_from_spec(spec); spec.loader.exec_module(ppm)
s = ppm.scan_session(sys.argv[2] + "/-p/u.jsonl"); errs = []
def chk(c, m):
    if not c: errs.append(m)
chk(s is not None, "scan_session devolveu None")
t = dict(s["tools"]) if s else {}
chk(t.get("Workflow") == 1, f"Workflow no 3º registro do message.id: esperado 1, veio {t.get('Workflow')} (dedup por message.id antes de contar tool_use)")
chk(t.get("Bash") == 2, f"2 Bash de ids diferentes em registros do mesmo message.id + 1 registro repetido: esperado 2, veio {t.get('Bash')}")
chk(t.get("Read") == 2, f"2 tool_use no mesmo registro: esperado 2, veio {t.get('Read')}")
chk("Artifact" not in t, "tool_use de subagente (isSidechain) foi contada")
chk(t.get("Glob") == 1, f"tool_use sem id: esperado 1 (por posição), veio {t.get('Glob')}")
chk(ppm.NOID[0] == 1, f"tool_use sem id tem que ser CONTADA como residual (NOID), veio {ppm.NOID[0]}")
chk("sem id de bloco" in ppm.scan_notes(), "scan_notes não declara o residual de tool_use sem id")
# tokens/turnos continuam por message.id: 4 ids distintos com uso, 1º turno = 151
chk(s and s["turns"] == 4, f"turnos: 1 por message.id (m20, m21, m22, m23): esperado 4, veio {s and s['turns']}")
chk(s and s["first"] == 151, f"1º turno: esperado 151, veio {s and s['first']}")
print("\n".join("      ✗ " + e for e in errs)); sys.exit(1 if errs else 0)
EOF
python3 "$W/unit_chk.py" "$TOOL" "$W/unit" && ok "tool_use por bloco (dedup pelo id do BLOCO); tokens/turnos seguem por message.id; subagente fora" || bad "contagem de tool_use por bloco errada (ver acima)"
# controle: o MESMO checker tem que REPROVAR o código antigo (dedup por message.id antes de contar) — senão o teste passa no vácuo
python3 - "$TOOL" "$W/old_measure.py" <<'EOF'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
# reintroduz o defeito: conta tool_use só quando a mensagem é NOVA, depois do dedup (o código de 4f7ac3b0)
m = re.search(r"                for i, b in enumerate\(msg.get\(\"content\"\) or \[\]\):.*?tools\[b.get\(\"name\"\)\] \+= 1\n", s, re.S)
assert m, "não achei o bloco de contagem por bloco para reintroduzir o defeito"
s = s.replace(m.group(0), "", 1)
s = s.replace("                turns += 1\n", "                turns += 1\n                for b in msg.get(\"content\") or []:\n                    if isinstance(b, dict) and b.get(\"type\") == \"tool_use\":\n                        tools[b.get(\"name\")] += 1\n", 1)
open(sys.argv[2], "w", encoding="utf-8").write(s)
EOF
if python3 "$W/unit_chk.py" "$W/old_measure.py" "$W/unit" >/dev/null 2>&1; then bad "o checker passou no código ANTIGO — teste vácuo"; else ok "controle negativo: o mesmo checker REPROVA o dedup por message.id (código de 4f7ac3b0)"; fi
# e2e com o layout real: o denied-attempts tem que ver o Workflow do 3º registro (fixture g acima) mesmo com --strict
PPM_PROJECTS="$W/projects" python3 "$W/old_measure.py" denied-attempts --since-hours 100000 --cutover 2026-09-23T00:00:00Z >"$W/o_old" 2>&1
grep -q "Workflow" "$W/o_old" && bad "o código ANTIGO enxergou o Workflow do 3º registro — fixture não reproduz o defeito" || ok "controle negativo e2e: o código antigo diria 'nenhuma tentativa' para o dog que chamou Workflow (o defeito do gate)"

echo "== terceiro estado no denied-attempts: papel do manifesto SEM sessão = SEM DADO, não 'sem tentativas'"
o="$(PPM_PROJECTS="$W/projects" python3 "$TOOL" denied-attempts --since-hours 100000 --cutover 2026-09-27T00:00:00Z 2>&1)"; rc=$?
{ [ $rc -eq 0 ] && echo "$o" | grep -q 'SEM DADO' && echo "$o" | grep 'SEM DADO' | grep -q 'ps-worker' && echo "$o" | grep 'SEM DADO' | grep -q 'wa-worker'; } && ok "wa-worker e ps-worker (0 sessões) listados como SEM DADO; exit 0 (há dado nos outros papéis)" || { bad "papel sem sessão não foi listado como SEM DADO (rc=$rc)"; echo "$o" | sed 's/^/      /'; }
echo "$o" | grep -q 'papéis SEM DADO acima não foram avaliados' && ok "a frase 'nenhuma tentativa' vem qualificada (não cobre os papéis sem dado)" || bad "'nenhuma tentativa' sem ressalva apesar de papéis sem dado"

echo "== first-turn: sessão existe mas sem timestamp legível != 'nenhuma sessão'; % arredondada; p90 por rank; transcrito que some é contado"
mkdir -p "$W/pnots/-p" "$W/pround/-p" "$W/pp90/-p"
python3 - "$W" <<'EOF'
import json, sys
W = sys.argv[1]
def sess(d, name, alias, ts, first, stamp=True):
    r = [{"type": "user", "message": {"content": f"[gascity] {alias} • x\n\n# ctx"}},
         {"type": "assistant", "message": {"id": "m1", "usage": {"input_tokens": 1, "cache_creation_input_tokens": first - 1, "cache_read_input_tokens": 0}, "content": []}}]
    if stamp:
        for x in r: x["timestamp"] = ts
    open(f"{W}/{d}/-p/{name}.jsonl", "w").write("\n".join(json.dumps(x) for x in r) + "\n")
sess("pnots", "a", "gastown.dog-1", "", 500, stamp=False)                       # existe, mas sem timestamp
sess("pround", "a", "gastown.dog-1", "2026-09-20T10:00:00Z", 1000); sess("pround", "b", "gastown.dog-2", "2026-09-26T10:00:00Z", 639)   # -36,1%: floor daria -37%
for i in range(10): sess("pp90", f"s{i}", f"gastown.dog-{i}", "2026-09-26T10:00:00Z", 1000 * (i + 1))                                   # 1000..10000: p90 por rank = 9000
EOF
o="$(PPM_PROJECTS="$W/pnots" python3 "$TOOL" first-turn --since-hours 100000 --cutover 2026-09-23T00:00:00Z 2>&1)"; rc=$?
{ [ $rc -eq 2 ] && echo "$o" | grep -q 'timestamp ilegível' && ! echo "$o" | grep -q 'nenhuma sessão de pool com transcrito'; } && ok "1 sessão sem timestamp: SEM AMOSTRA diz 'timestamp ilegível' (não 'nenhuma sessão')" || { bad "sessão sem timestamp descrita como ausente (rc=$rc)"; echo "$o" | sed 's/^/      /'; }
o="$(PPM_PROJECTS="$W/pround" python3 "$TOOL" first-turn --since-hours 100000 --cutover 2026-09-23T00:00:00Z 2>&1)"
echo "$o" | grep -E '^dog ' | grep -q -- '-36%' && ! echo "$o" | grep -E '^dog ' | grep -q -- '-37%' && ok "-361 sobre 1000 (-36,1%) sai -36%, não -37% (arredonda, não piso)" || { bad "percentual negativo mal arredondado"; echo "$o" | sed 's/^/      /'; }
p90="$(PPM_PROJECTS="$W/pp90" python3 "$TOOL" first-turn --since-hours 100000 --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["roles"]["dog"]["after"]["p90"])')"
[ "$p90" = "9000" ] && ok "p90 de n=10 é o 9º valor (9000), não o máximo" || bad "p90 de n=10 deveria ser 9000, veio '$p90'"
python3 - "$TOOL" "$W/pp90" <<'EOF' && ok "transcrito que some entre o glob e o stat: sessão descartada, CONTADA em VANISHED, medição segue" || bad "transcrito sumido derrubou a varredura ou não foi contado"
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("ppm", sys.argv[1]); ppm = importlib.util.module_from_spec(spec); spec.loader.exec_module(ppm)
ppm.PROJECTS = ppm.Path(sys.argv[2]); real = os.path.getmtime; gone = str(ppm.PROJECTS / "-p" / "s3.jsonl")
def flaky(p):
    if str(p) == gone: raise FileNotFoundError(2, "No such file or directory", str(p))
    return real(p)
os.path.getmtime = flaky
got = list(ppm.sessions(100000))
errs = []
if len(got) != 9: errs.append(f"esperava 9 sessões (10 - 1 sumida), vieram {len(got)}")
if ppm.VANISHED[0] != 1: errs.append(f"VANISHED deveria ser 1, é {ppm.VANISHED[0]}")
if ppm.scan_session(str(ppm.PROJECTS / "-p" / "nao-existe.jsonl")) is not None or ppm.VANISHED[0] != 2: errs.append("scan_session de arquivo inexistente deveria devolver None e contar")
print("\n".join("      ✗ " + e for e in errs)); sys.exit(1 if errs else 0)
EOF

echo "== gate-rate: queda significativa SEM janela histórica = 'não sei' (exit 2), nunca 'sem significância'"
python3 - "$W/gate_nohist.jsonl" <<'EOF'
import json, sys, datetime as dt
T = dt.datetime(2026, 9, 25, tzinfo=dt.timezone.utc); rows = []
def run(bead, ts, res): rows.append(json.dumps({"ts": ts.strftime("%Y-%m-%dT%H:%M:%SZ"), "event": "dispatcher_complete", "bead": bead, "rig": "gascity", "result": res, "dry_run": "0"}))
h = lambda x: dt.timedelta(hours=x)
for i in range(40): run(f"b{i}", T - h(30), "PASS" if i < 36 else "FAIL")   # ANTES 90%
for i in range(40): run(f"a{i}", T + h(5), "PASS" if i < 20 else "FAIL")    # DEPOIS 50%; nenhuma janela histórica com n>=20
open(sys.argv[1], "w").write("\n".join(rows) + "\n")
EOF
o="$(PPM_GATE_LOG="$W/gate_nohist.jsonl" python3 "$TOOL" gate-rate --cutover 2026-09-25T00:00:00Z --window-hours 48 --history-windows 2 2>&1)"; rc=$?
{ [ $rc -eq 2 ] && echo "$o" | grep -q 'SEM CONTROLE HISTÓRICO' && ! echo "$o" | grep -q 'sem significância'; } && ok "queda 90% -> 50% (p~0) sem histórico: 'SEM CONTROLE HISTÓRICO', exit 2 (não 'sem significância', exit 0)" || { bad "queda significativa sem histórico mal classificada (rc=$rc)"; echo "$o" | sed 's/^/      /' | tail -5; }

# ── lastro hq-mutants (ga-5mnu1pp): os limites, defaults e saidas que as fixtures acima nunca poem num valor exato ─────────────────────
# Em processo: cada funcao do script recebe a entrada exata (transcrito na idade-limite com o relogio fixo, sessao no segundo do corte, bead no
# instante exato de cada janela, p exatamente 0.10, 40 beads). Os valores esperados saem das regras do docstring e de tabela de Wilson.
# NAO matavel, de proposito: L327 `r["rig"] == rig` -> `!=` (67bdc90f2d: mech_fails so e chamada sem rig, o `rig is None` ja decide);
# L332 `ts < hi_a` -> `<=` (7396ce259a: com o corte no passado ou em now, hi_a >= corte e nenhuma janela de bucket() contem hi_a: o rig entra na lista, fica com n=0 e a linha nao sai;
#   so com o corte NO FUTURO eles divergem, ver o EQUIVALENT abaixo);
# L189 `len(v) - 1` -> `len(v) - 0` (7c813362ab: ceil(0.9*n) - 1 e sempre menor que n, o min() nunca escolhe o outro lado).
# EQUIVALENT 7c813362ab: `len(v) - 1` -> `len(v) - 0`: ceil(0.9*n) - 1 e sempre menor que n, o min() nunca escolhe o outro lado
# EQUIVALENT 67bdc90f2d: `r["rig"] == rig` -> `!=`: mech_fails so e chamada sem rig, o `rig is None` ja decide
# EQUIVALENT 7396ce259a: `ts < hi_a` -> `<=` em rig_names: com o corte no passado ou em now (hi_a >= corte) nenhuma janela de bucket() contem hi_a, o rig fica com n=0 e a linha so sai com n>0; so com o corte NO FUTURO (hi_a = now cai dentro da janela ANTES) e um rig cujo unico bead esta EXATAMENTE em now os dois divergem (o mutante lista o rig que o ANTES ja conta, o original nao): o relogio real tem microssegundos e o log segundos, entao so um relogio fixo chega la, e um caso que o mate fixaria a omissao do original (medido em 3.9, 3.12 e 3.14, ga-u7idiy2)
echo "== lastro: bordas, defaults e saidas (em processo)"
cat > "$W/lastro.py" <<'EOF'
import argparse, contextlib, datetime, importlib.util, io, json, os, sys, time
from pathlib import Path
from unittest import mock
sys.dont_write_bytecode = True
tool, W = sys.argv[1], sys.argv[2] + "/lastro"
os.makedirs(W, exist_ok=True)
os.environ["PPM_PROJECTS"], os.environ["PPM_GATE_LOG"] = W + "/projects", W + "/gate-x.jsonl"
spec = importlib.util.spec_from_file_location("ppm2", tool)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
fails = []
def chk(name, got, want):
    if callable(got):
        try: got = got()
        except BaseException as e: got = "raised " + repr(e)
    if got != want: fails.append("FAIL " + name + ": got " + repr(got)[:300] + " want " + repr(want)[:300])
def run(fn, *a):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
        try: r = fn(*a)
        except SystemExit as e: r = "exit %s" % (e.code,)
        except Exception as e: r = "raised " + repr(e)
    return r, " ".join(buf.getvalue().split()), buf.getvalue()
def wr(name, rows):
    p = W + "/" + name
    open(p, "w").write("".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in rows))
    return p
NS = argparse.Namespace

# scan_notes, role_of
m.VANISHED[0] = 2
chk("scan_notes: vanished transcripts are counted", m.scan_notes(), "  (transcritos que sumiram durante a varredura e ficaram de fora: 2)")
m.VANISHED[0] = 0
chk("role_of: an unknown alias keeps 28 characters and what precedes -adhoc-", (m.role_of("x" * 40), m.role_of("foo-adhoc-123")), ("other:" + "x" * 28, "other:foo"))

# one transcript: the FIRST timestamp, the FIRST user message, a usage with one key, a message with no usage
rows = [{"type": "user", "timestamp": "2026-09-20T10:00:00Z", "message": {"content": "[gascity] wa-worker-1 • ts"}},
        {"type": "user", "timestamp": "2026-09-20T11:00:00Z", "message": {"content": "hello"}},
        {"type": "assistant", "timestamp": "2026-09-20T12:00:00Z", "message": {"id": "a1", "usage": {"input_tokens": 10}, "content": []}},
        {"type": "assistant", "timestamp": "2026-09-20T13:00:00Z", "message": {"id": "a2", "content": []}}]
s = m.scan_session(wr("s1.jsonl", rows))
chk("scan_session: start is the FIRST timestamp, the role comes from the FIRST user message, a missing usage key counts 0 and a message with no usage is no turn", (s["start"].isoformat(), s["role"], s["first"], s["turns"]), ("2026-09-20T10:00:00+00:00", "wa-worker", 10, 1))

# sessions(): a transcript exactly at the age limit stays, half a second older goes (the clock is fixed)
os.makedirs(W + "/pj/-p", exist_ok=True)
good = [{"type": "user", "timestamp": "2026-09-20T10:00:00Z", "message": {"content": "[gascity] gastown.dog-1 • ts"}}, {"type": "assistant", "timestamp": "2026-09-20T10:00:01Z", "message": {"id": "m", "usage": {"input_tokens": 5}, "content": []}}]
FIXED = 1000000000.0
for name, age in (("edge", 3600), ("older", 3600.5)):
    p = wr("pj/-p/" + name + ".jsonl", good); os.utime(p, (FIXED - age, FIXED - age))
m.PROJECTS = Path(W + "/pj")
with mock.patch.object(time, "time", return_value=FIXED): got = [os.path.basename(x["path"]) for x in m.sessions(1)]
chk("sessions: a transcript exactly since_hours old stays, half a second older goes", got, ["edge.jsonl"])

# first-turn: the cutover is inclusive for 'after', a session with no start is counted, a role may miss a side, p10/p90, the JSON, the exits
def S(role, start, first): return {"role": role, "start": m.parse_ts(start) if start else None, "first": first, "tools": m.Counter()}
sess = [S("dog", "2026-09-22T00:00:00Z", 300), S("dog", "2026-09-23T00:00:00Z", 400), S("gone", "2026-09-20T00:00:00Z", 500), S("newr", "2026-09-25T00:00:00Z", 700), S("dog", None, 1)]
CLEAN = "(varredura completa: nenhum transcrito sumiu; toda tool_use tinha id)"
with mock.patch.object(m, "sessions", side_effect=lambda since, roles=None: iter(sess)):
    r, t, raw = run(m.cmd_first_turn, NS(roles="", cutover="2026-09-23T00:00:00Z", since_hours=24, json=False))
    chk("first-turn with a cutover: rc 0, a session AT the cutover is after it, one with no start is counted, 33% of +100 over 300", (r, "(sessões sem timestamp legível: 1)" in t, "dog 1 300 1 400 +100 33%" in t), (0, True, True))
    chk("first-turn: a role missing a side shows 0 for it, never a median of nothing", ("gone 1 500 0 0 (falta amostra de um dos lados)" in t, "newr 0 0 1 700 (falta amostra de um dos lados)" in t), (True, True))
    chk("first-turn with a cutover: a scan that lost nothing says so", CLEAN in t, True)
    r, t, raw = run(m.cmd_first_turn, NS(roles="", cutover=None, since_hours=24, json=False))
    chk("first-turn without a cutover: rc 0, and the same sentence when nothing was lost", (r, t.startswith(CLEAN + " papel")), (0, True))
v20 = [S("other:façade", None, 100 * i) for i in range(1, 21)] + [S("small", None, 10 * i) for i in range(1, 6)]
with mock.patch.object(m, "sessions", side_effect=lambda since, roles=None: iter(v20)):
    r, t, raw = run(m.cmd_first_turn, NS(roles="", cutover=None, since_hours=24, json=True))
d = json.loads(raw)["roles"]
chk("first-turn --json: rc 0, 2-space indent, text unescaped", (r, raw.startswith("{\n  \"cutover\""), "other:façade" in raw), (0, True, True))
chk("first-turn --json: median, p10 (a tenth of the list, at least one value) and p90 of 20 values and of 5", (d["other:façade"]["after"], d["small"]["after"]), ({"n": 20, "median": 1050, "p10": 150, "p90": 1800}, {"n": 5, "median": 30, "p10": 10, "p90": 50}))

# denied-attempts: against a small manifest
man = wr("man.json", [json.dumps({"common": {"deny_tools": ["Workflow"]}, "roles": {"d": {"agents": ["gastown.dog"]}, "w": {"agents": ["wa-worker"]}}})])
def D(role, start, tools): return {"role": role, "start": m.parse_ts(start), "tools": m.Counter(tools)}
dsess = [D("dog", "2026-09-26T00:00:00Z", {"Workflow": 2, "Read": 1}), D("wa-worker", "2026-09-25T00:00:00Z", {"Workflow": 5})]
with mock.patch.object(m, "MANIFEST", Path(man)), mock.patch.object(m, "sessions", side_effect=lambda since, roles=None: iter(dsess)):
    r, t, raw = run(m.cmd_denied, NS(since_hours=48, cutover="2026-09-26T00:00:00Z", strict=False))
    chk("denied-attempts: a session AT the cutover is counted (before it is not), the count is printed, a denied tool is reported, and without --strict the exit is 0", (r, "(depois do corte): {'dog': 1}" in t, "dog: tentou tool NEGADA: {'Workflow': 2}" in t), (0, True, True))
    chk("denied-attempts --strict: the same finding exits 1", run(m.cmd_denied, NS(since_hours=48, cutover="2026-09-26T00:00:00Z", strict=True))[0], 1)
    r, t, raw = run(m.cmd_denied, NS(since_hours=48, cutover="2026-10-01T00:00:00Z", strict=False))
    chk("denied-attempts: with no session after the cutover it says nenhuma, and exits 2", (r, "(depois do corte): nenhuma" in t), (2, True))

# the statistics
chk("wilson: (0, 0) when there is nothing, and the 95% Wilson interval of 3 in 10", (m.wilson(0, 0), tuple(round(x, 4) for x in m.wilson(3, 10))), ((0.0, 0.0), (0.1078, 0.6032)))
chk("norm_cdf: 0 is 0.5 and 1.96 is 0.975", (m.norm_cdf(0), round(m.norm_cdf(1.96), 3)), (0.5, 0.975))

# load_gate: a line that is not JSON and a record with a bad ts are both counted
m.GATE_LOG = Path(wr("gate-bad.jsonl", ["not json", {"event": "dispatcher_complete", "dry_run": "0", "result": "PASS", "ts": "nope", "bead": "x"}, {"event": "dispatcher_complete", "dry_run": "0", "result": "PASS", "ts": "2026-01-01T00:00:00Z", "bead": "y"}]))
runs, bad = m.load_gate()
chk("load_gate: one good record, two unreadable lines", (len(runs), bad), (1, 2))

# gate-rate
def G(bead, ts, res, rig="ra", reason=""): return {"ts": ts, "event": "dispatcher_complete", "bead": bead, "rig": rig, "result": res, "reason": reason, "dry_run": "0"}
def blk(prefix, start, n, k, rig="ra"):
    t0 = m.parse_ts(start)
    return [G("%s%d" % (prefix, i), (t0 + datetime.timedelta(hours=i)).strftime("%Y-%m-%dT%H:%M:%SZ"), "PASS" if i < k else "FAIL", rig) for i in range(n)]
def gr(rows, w=48, hw=2, cut="2026-01-10T00:00:00Z"):
    m.GATE_LOG = Path(wr("g.jsonl", rows))
    return run(m.cmd_gate_rate, NS(cutover=cut, window_hours=w, history_windows=hw))
T1 = [G("B1", "2026-01-08T00:00:00Z", "FAIL", "rx", "TIMEOUT x"), G("B2", "2026-01-08T12:00:00Z", "PASS", "rb"), G("B3", "2026-01-09T00:00:00Z", "PASS", "rb"), G("B4", "2026-01-09T12:00:00Z", "FAIL", "rb", "Reviewer 1 FAIL"),
      G("A1", "2026-01-10T00:00:00Z", "FAIL", "ra", "TIMEOUT y"), G("A2", "2026-01-10T12:00:00Z", "PASS", "rb"), G("A3", "2026-01-11T00:00:00Z", "PASS", "rb"), G("A4", "2026-01-12T00:00:00Z", "PASS", "rc")]
r, t, raw = gr(T1)
chk("gate-rate: a bead exactly at the window start is before, one exactly at the cut is after, one exactly at the end is out; the intervals are Wilson in percent", ("ANTES 2/4 = 50.0% IC95% [15.0%, 85.0%]" in t, "DEPOIS 2/3 = 66.7% IC95% [20.8%, 93.9%]" in t), (True, True))
chk("gate-rate: the per-rig lines follow the same edges (a rig whose only bead is AT the window start is listed, one only at the end is not)", ("rig rx antes 0/1 depois 0/0" in t, "rig ra antes 0/0 depois 0/1" in t, "rig rb antes 2/3 depois 2/2" in t, "rig rc" in t), (True, True, True, False))
chk("gate-rate: mechanical FAILs are counted on the same edges (1 of 2 before, 1 of 1 after)", "ANTES 1/2 DEPOIS 1/1" in t, True)
chk("gate-rate: a rising rate is OK (rc 0) and a sample under 40 is called small", (r, "VEREDITO: OK — sem queda. [amostra pequena: <40 beads num lado]" in t), (0, True))
r, t, raw = gr([G("B1", "2026-01-09T00:00:00Z", "FAIL", "ra", "TIMEOUT x")])
chk("gate-rate: one side with no beads is SEM AMOSTRA (exit 2), after the mechanical line that one side is enough to print", (r, "VEREDITO: SEM AMOSTRA de um dos lados" in t, "ANTES 1/1 DEPOIS 0/0" in t), (2, True, True))
chk("gate-rate: the header gives the window after the cut in whole hours (2000, not 1999)", "janela 2000h antes x 2000h depois" in gr([], w=2000, hw=0)[1], True)
B40, A40 = blk("b", "2026-01-08T00:00:00Z", 40, 28), blk("a", "2026-01-10T00:00:00Z", 40, 24)
HIST = blk("p", "2026-01-06T00:00:00Z", 20, 12) + blk("q", "2026-01-04T00:00:00Z", 20, 14)
r, t, raw = gr(B40 + A40 + HIST)
chk("gate-rate: the history is the two 48 h windows before the first one, each from n>=20, and its range", ("histórico (2 janelas de 48h anteriores, n>=20): 60%(n=20) 70%(n=20)" in t, "faixa histórica: 60% a 70%" in t), (True, True))
chk("gate-rate: delta, z and p come from the pooled rate; exactly 40 beads is not a small sample", ("delta = -10.0 pontos (z=-0.94; P(queda por acaso)=0.17)" in t, "[amostra pequena" in t), (True, False))
chk("gate-rate: a drop that lands exactly ON the lowest historical rate is inside the historical range", (r, "VEREDITO: abaixo do ANTES mas dentro da faixa histórica (o gate varia sozinho) (p=0.17)." in t), (0, True))
r, t, raw = gr(B40 + A40)
chk("gate-rate: with no usable history a non-significant drop is just not significant, exit 0", (r, "abaixo do ANTES mas sem significância (p=0.17)." in t), (0, True))
r, t, raw = gr(B40 + blk("a", "2026-01-10T00:00:00Z", 40, 28))
chk("gate-rate: equal rates are OK, exit 0", (r, "VEREDITO: OK — sem queda." in t, "[amostra pequena" in t), (0, True, False))
with mock.patch.object(m, "norm_cdf", return_value=0.10):
    r, t, raw = gr(B40 + blk("a", "2026-01-10T00:00:00Z", 40, 20) + HIST)
    chk("gate-rate: p exactly 0.10 is not below 0.10: below the history it is still no alert", (r, "ALERTA" in t), (0, False))
    r, t, raw = gr(B40 + A40)
    chk("gate-rate: p exactly 0.10 with no history is not 'sem controle histórico' either", (r, "SEM CONTROLE" in t), (0, False))

# main(): the defaults, the usage errors, the help line
seen = {}
with mock.patch.object(m, "cmd_first_turn", side_effect=lambda a: seen.update(ft=a) or 0), mock.patch.object(m, "cmd_denied", side_effect=lambda a: seen.update(dn=a) or 0), mock.patch.object(m, "cmd_gate_rate", side_effect=lambda a: seen.update(gr=a) or 0):
    m.main(["first-turn"]); m.main(["denied-attempts"]); m.main(["gate-rate", "--cutover", "2026-01-10T00:00:00Z"])
chk("main: the defaults are 24 h, 48 h, a 48 h window and 6 history windows", (seen["ft"].since_hours, seen["dn"].since_hours, seen["gr"].window_hours, seen["gr"].history_windows), (24, 48, 48, 6))
chk("main: no command, and gate-rate with no --cutover, are usage errors (exit 2)", (run(m.main, [])[0], run(m.main, ["gate-rate"])[0]), ("exit 2", "exit 2"))
chk("main --help: the description is the first line of the docstring", "MEDE" in run(m.main, ["--help"])[1], True)

print("\n".join(fails))
print("DONE", len(fails))
EOF
LOUT="$(python3 "$W/lastro.py" "$TOOL" "$W" 2>&1)"
case "$LOUT" in *"DONE 0") ok "lastro: bordas das janelas, tabela de Wilson, defaults e saidas do script, todos nos valores exatos" ;; *) bad "lastro: $LOUT" ;; esac

# ── tool-usage (ga-nx5cqvk.7.1): uso real de tool/skill do Mayor — os TRÊS estados e a borda zero/não-zero em valores exatos ─────────────
# Cada caso existe por um erro que a medição teria: ler transcrito ilegível como "zero uso" (esconderia do Mayor uma tool que ele usa);
# a retomada pós-compactação do Mayor NÃO tem beacon (a 1ª msg é "<artifact-content-authored-by-others/> The summarized…"): sem o diretório como último recurso
# 3 das 4 sessões do Mayor da janela real sumiam; uso ANTES da janela / de subagente / de OUTRO papel contado como uso do Mayor (esconderia candidata a corte).
echo "== tool-usage: usada / não usada / ILEGÍVEL, borda zero x não-zero, janela, papel por beacon e por diretório (valores exatos)"
cat > "$W/tuse.py" <<'EOF'
import json, os, subprocess, sys, time
tool, W = sys.argv[1], sys.argv[2] + "/tu"
os.makedirs(W, exist_ok=True)
fails = []
def chk(name, got, want):
    if got != want: fails.append("FAIL " + name + ": got " + repr(got)[:500] + " want " + repr(want)[:500])
def put(P, d, name, rows):
    os.makedirs(P + "/" + d, exist_ok=True)
    open(P + "/" + d + "/" + name, "w").write("".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in rows))
def U(ts, text, **kw): return dict({"type": "user", "timestamp": ts, "message": {"content": text}}, **kw)
def A(ts, blocks, mid="m", **kw): return dict({"type": "assistant", "timestamp": ts, "message": {"id": mid, "content": blocks}}, **kw)
def TU(i, name, inp=None): return {"type": "tool_use", "id": i, "name": name, "input": inp or {}}
def T(name, desc, **kw): return dict({"name": name, "description": desc, "input_schema": {"type": "object"}}, **kw)
def SHAPE(ts, *tools): return {"type": "api-request-shape", "timestamp": ts, "shape": {"tools": list(tools)}}
def LISTING(ts, gamma):
    return {"type": "attachment", "timestamp": ts, "attachment": {"type": "skill_listing", "names": ["alpha", "beta", "gamma", "core.gc-work", "plug:thing"],
            "content": "- alpha: first skill\n- beta: second\n- fake: x\n- gamma" + gamma + "\n- core.gc-work: gc work\n- plug:thing: p\n"}}
def DELTA(ts, **a): return {"type": "attachment", "timestamp": ts, "attachment": dict({"type": "deferred_tools_delta"}, **a)}
SL = lambda name, ts="2026-12-08T09:00:00Z": {"type": "user", "timestamp": ts, "uuid": "u-" + name, "message": {"content": "<command-message>%s</command-message>\n<command-name>/%s</command-name>" % (name, name)}}
BASH105, BASH109, BASH113 = T("Bash", "b" * 40), T("Bash", "b" * 44), T("Bash", "b" * 48)   # 105 / 109 / 113 caracteres em JSON compacto
T_WF = T("Workflow", "w" * 60)                                            # 129
T_GREP = T("Grep", "g" * 20)                                              # 85
T_LAZY = T("Lazy", "l", defer_loading=True)                               # adiada, com linha na listagem diferida (5 caracteres)
T_LAZY2 = T("Lazy2", "l", defer_loading=True)                             # adiada SEM linha na listagem: custo não medido
T_EARLY = T("Early", "e" * 10)                                            # 76: só existe num shape ANTERIOR à janela
T_ADV = {"type": "advisor_x", "name": "advisor", "defer_loading": True}   # tool de SERVIDOR: o uso não aparece como tool_use
T_PH = T("DeferredToolPlaceholder", "p", defer_loading=True)
M = "-Users-athos-gt--gascity-gastown-hq--gc-agents-mayor"                # rótulo = últimos 24 caracteres do diretório
def clean(P):
    put(P, M, "s1.jsonl", [
        A("2026-12-06T23:59:59Z", [TU("t-pre", "Workflow")], "m0"),                    # 1 s ANTES da janela: Workflow NÃO foi usada nela
        A("2026-12-07T00:00:00Z", [TU("t-edge", "Lazy")], "m1"),                       # EXATAMENTE em --since: conta (>=) — a borda zero/não-zero da Lazy
        U("2026-12-07T10:00:00Z", "[gascity] gastown.mayor • 2026-12-07T10:00:00Z\n\n# ctx"),   # a 1ª mensagem de usuário é o beacon
        SL("oldcmd", "2026-12-06T12:00:00Z"),                                          # /comando antes da janela: não conta
        SHAPE("2026-12-07T10:00:01Z", BASH105, T_WF, T_GREP, T_LAZY, T_LAZY2, T_ADV, T_PH), LISTING("2026-12-07T10:00:02Z", ""),
        DELTA("2026-12-07T10:00:03Z", addedNames=["Lazy", "Other"], addedLines=["Lazy", "Other"], removedNames=[]),
        A("2026-12-07T10:01:00Z", [{"type": "thinking", "thinking": "x"}], "m2"), A("2026-12-07T10:01:01Z", [TU("t1", "Bash")], "m2"),   # 1 registro por bloco, mesmo message.id
        A("2026-12-07T10:01:01Z", [TU("t1", "Bash")], "m2"),                           # o MESMO bloco repetido: conta 1 vez
        A("2026-12-07T10:01:01Z", [TU("t1b", "Bash")], "m2"),                          # OUTRO bloco (id diferente) da mesma message.id e mesma posição: conta (o defeito do gate ga-0g70nl)
        A("2026-12-07T10:01:02Z", [TU("t2", "Bash")], "m3"),
        A("2026-12-07T10:02:00Z", [TU("t3", "Skill", {"skill": "alpha"})], "m4"),
        A("2026-12-07T10:02:01Z", [TU("t4", "Skill", {"skill": "gc-work", "args": "x"})], "m5"),   # 'gc-work' credita 'core.gc-work' (sufixo)
        A("2026-12-07T10:03:00Z", [TU("t-sc", "Grep")], "m6", isSidechain=True),       # subagente: NÃO é do Mayor
        SL("beta"), SL("beta"),                                                        # o MESMO registro duas vezes: conta 1
        SHAPE("2026-12-10T00:00:00Z", T("Workflow", "w" * 600)),                       # EXATAMENTE em --until: fora (exclusivo), o schema da Workflow segue 129
        A("2026-12-10T00:00:00Z", [TU("t-until", "Other")], "m7"),                     # EXATAMENTE em --until: fora (exclusivo)
    ])
    put(P, M, "s11.jsonl", [                                                           # sem beacon (retomada): papel pelo diretório; tem o estado de contexto MAIS RECENTE
        U("2026-12-05T00:00:00Z", "<artifact-content-authored-by-others/> The summarized conversation…"),
        SHAPE("2026-12-05T00:00:01Z", T_EARLY),                                       # ANTES da janela: o estado de contexto não é cortado por --since
        SHAPE("2026-12-09T12:00:00Z", BASH113), LISTING("2026-12-09T12:00:01Z", ": described"),
        A("2026-12-09T12:00:02Z", [TU("t13", "Bash")], "k1"),
    ])
    put(P, M, "s2.jsonl", [                                                            # retomada pós-compactação: SEM beacon, papel pelo diretório
        U("2026-12-08T10:00:00Z", "<artifact-content-authored-by-others/> The summarized conversation…"),
        SHAPE("2026-12-08T10:00:30Z", BASH109), LISTING("2026-12-08T10:00:40Z", ": older text"),    # mais ANTIGO que o do s11, lido DEPOIS dele: não pode vencer
        {"type": "api-request-shape", "timestamp": "2026-12-08T10:00:20Z", "shape": {"tools": ["lixo", {"description": "sem nome"}, 5]}},   # registros malformados: pulados, o transcrito segue legível
        {"type": "api-request-shape", "timestamp": "2026-12-08T10:00:21Z", "shape": "lixo"}, {"type": "attachment", "timestamp": "2026-12-08T10:00:22Z", "attachment": "lixo"},
        DELTA("2026-12-08T10:00:45Z", addedNames=["Gone", "mcp__srv__a", "mcp__srv__b"], addedLines=["Gone", "mcp__srv__a", "mcp__srv__b"]),
        DELTA("2026-12-08T10:00:46Z", addedNames=["Odd"]),                             # sem addedLines nem removedNames: o custo cai no nome
        DELTA("2026-12-08T10:00:50Z", removedNames=["Gone"]),                          # sem addedNames: retirada da tool
        A("2026-12-08T10:01:00Z", [TU("t6", "Bash")], "n1"), A("2026-12-08T10:02:00Z", [TU("t7", "Skill", {"skill": "alpha"})], "n2"),
        A("2026-12-08T10:03:00Z", [TU("t8", "Skill", {"skill": ""})], "n3"), {"type": "user", "timestamp": "2026-12-08T10:04:00Z", "uuid": "u-exit", "message": {"content": "<command-name>/exit</command-name>"}},
        A("2026-12-08T10:05:00Z", [{"type": "tool_use", "name": "Noid", "input": {}}], "n-noid"), A("2026-12-08T10:05:00Z", [{"type": "tool_use", "name": "Noid", "input": {}}], "n-noid"),   # sem id: chave = (message.id, posição, nome), conta 1
        {"type": "assistant", "message": {"id": "n-nots", "content": [TU("t-nots", "Undated")]}},                # sem timestamp: conta como dentro da janela (nunca esconde um uso) e é CONTADO
    ])
    put(P, M, "s5.jsonl", [U("2026-12-01T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-01T10:00:01Z", T("Ghost", "g")), A("2026-12-01T10:01:00Z", [TU("t14", "Ghost")], "g1")])   # mtime na janela, eventos fora
    put(P, "-dogs--gc-agents-dogs-gastown-dog-3", "s3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-3 • x"), A("2026-12-08T10:01:00Z", [TU("t9", "Workflow")], "o1")])   # outro papel
    put(P, "-dogs--gc-agents-dogs-gastown-dog-4", "s3b.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-4 • x")])                                                        # outro papel (2º)
    put(P, "-other", "s4.jsonl", [U("2026-12-08T10:00:00Z", "oi sem beacon"), A("2026-12-08T10:01:00Z", [TU("t10", "Lazy")], "p1")])                                         # papel indecidível
    put(P, M, "s0-old.jsonl", [U("2026-12-01T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-01T10:01:00Z", [TU("t11", "Workflow")], "q1")])
    os.utime(P + "/" + M + "/s0-old.jsonl", (time.time() - 40 * 86400,) * 2)             # mtime antes da janela: nem é aberto
def cli(P, *args):
    r = subprocess.run([sys.executable, tool, "tool-usage", "--since", "2026-12-07T00:00:00Z", "--until", "2026-12-10T00:00:00Z", "--chars-per-token", "4"] + list(args),
                       env=dict(os.environ, PPM_PROJECTS=P), capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr

# ── V1: tudo legível ──
P1 = W + "/v1"; clean(P1)
rc, out, err = cli(P1, "--json"); d = json.loads(out)
chk("V1 rc 0 e leitura completa", (rc, d["complete"], d["cut_applied"]), (0, True, False))
chk("V1 contabilidade das sessões", (d["files_in_mtime_window"], d["sessions_read"], d["role_src"], d["other_roles"], d["undecidable_role"], d["out_of_window"], d["unreadable_in_scope"]),
    (7, 3, {"beacon": 1, "diretório": 2}, 2, 1, 1, []))
chk("V1 1º evento na janela é o da borda --since; o último é o do s11 (lido ANTES do s2, que tem um mais antigo)", (d["first"], d["last"]), ("2026-12-07T00:00:00+00:00", "2026-12-09T12:00:02+00:00"))
chk("V1 evento sem timestamp é contado", d["undated_events"], 1)
by = {x["name"]: x for x in d["tools"]}
row = lambda n, *f: tuple(by[n][k] for k in f)
chk("V1 ordem: zero uso primeiro (maiores antes), depois os usados", [x["name"] for x in d["tools"]],
    ["Workflow", "Grep", "Early", "mcp__srv__a", "mcp__srv__b", "Other", "Odd", "Lazy2", "advisor", "Bash", "Lazy", "Noid", "Skill", "Undated"])
chk("V1 Bash: 5 usos (t1 uma vez só, t1b na mesma message.id, t2, t6, t13) em 3 sessões; o schema MAIS RECENTE (113, do s11) vence o do s2 lido depois: 29 tokens", row("Bash", "calls", "sessions", "kind", "chars", "tokens"), (5, 3, "carregada", 113, 29))
chk("V1 Skill: 4 usos (alpha×2, gc-work, nome vazio) em 2 sessões — a tool Skill não está na wire list, então sem custo medido", row("Skill", "calls", "sessions", "kind", "tokens"), (4, 2, "não medida", None))
chk("V1 Lazy: UM uso exatamente em --since (>=) = NÃO é zero; adiada, 5 chars, 2 tokens", row("Lazy", "calls", "sessions", "kind", "chars", "tokens"), (1, 1, "adiada", 5, 2))
chk("V1 Workflow: uso 1 s antes da janela, de OUTRO papel e shape EXATAMENTE em --until não contam = ZERO uso, 129 chars, 33 tokens", row("Workflow", "calls", "sessions", "kind", "chars", "tokens"), (0, 0, "carregada", 129, 33))
chk("V1 Grep: só em sidechain = ZERO; 85 chars, 22 tokens", row("Grep", "calls", "chars", "tokens"), (0, 85, 22))
chk("V1 Other: uso EXATAMENTE em --until fica fora (exclusivo) = ZERO; adiada, 6 chars, 2 tokens", row("Other", "calls", "kind", "chars", "tokens"), (0, "adiada", 6, 2))
chk("V1 Early: schema só de ANTES da janela ainda conta (estado de contexto não é cortado por --since); 76 chars, 19 tokens", row("Early", "calls", "kind", "chars", "tokens"), (0, "carregada", 76, 19))
chk("V1 Odd: delta sem addedLines cai no nome (3+1 = 4 chars, 1 token); Lazy2: adiada sem linha = custo NÃO medido (None)", (row("Odd", "kind", "chars", "tokens"), row("Lazy2", "kind", "chars", "tokens")), (("adiada", 4, 1), ("adiada", None, None)))
chk("V1 mcp__srv__a/b: 11+1 = 12 chars, 3 tokens cada; Gone foi retirada; Ghost (sessão sem evento na janela) não entra", (row("mcp__srv__a", "kind", "chars", "tokens"), row("mcp__srv__b", "chars", "tokens"), "Gone" in by, "Ghost" in by), (("adiada", 12, 3), (12, 3), False, False))
chk("V1 Undated e Noid: usadas, fora dos schemas = não medida; o bloco sem id repetido conta 1", (row("Undated", "calls", "kind"), row("Noid", "calls", "kind")), ((1, "não medida"), (1, "não medida")))
chk("V1 advisor é tool de servidor (o uso não vira tool_use): kind servidor, nunca candidata; o placeholder do harness nem aparece", (row("advisor", "kind", "calls"), "DeferredToolPlaceholder" in by), (("servidor", 0), False))
chk("V1 candidatas a tool = só zero uso com leitura completa, maiores primeiro", [x["name"] for x in d["cand_tools"]], ["Workflow", "Grep", "Early", "mcp__srv__a", "mcp__srv__b", "Other", "Odd", "Lazy2"])
lev = {x["name"]: x["lever"] for x in d["cand_tools"]}
chk("V1 alavanca: tool carregada tira o schema; adiada só a linha; MCP avisa que não há precedente", [lev["Workflow"], lev["Other"], lev["mcp__srv__a"]],
    ['permissions.deny += ["Workflow"] — tira o schema do contexto',
     'permissions.deny += ["Other"] — tira só a linha da listagem diferida (o schema já não ocupa contexto)',
     'permissions.deny += ["mcp__srv__a"] — tira só a linha da listagem diferida (o schema já não ocupa contexto) [tool MCP: nenhum mcp__ em deny_tools do manifesto, sem precedente medido — validar no corte]'])
chk("V1 custo total das carregadas = Bash 29 + Workflow 33 + Grep 22 + Early 19", d["tokens_tools_loaded"], 103)
sk = {x["name"]: x for x in d["skills"]}
chk("V1 skills: zero uso primeiro (maiores antes); 'fake' dentro de descrição NÃO vira skill; a linha em branco final não conta", [x["name"] for x in d["skills"]], ["gamma", "plug:thing", "beta", "core.gc-work", "alpha"])
chk("V1 alpha: 2 usos via Skill, 0 via /cmd, 2 sessões; 21 chars = 6 tokens", (sk["alpha"]["calls"], sk["alpha"]["via_skill"], sk["alpha"]["via_slash"], sk["alpha"]["sessions"], sk["alpha"]["chars"], sk["alpha"]["tokens"]), (2, 2, 0, 2, 21, 6))
chk("V1 beta: /beta digitado (o registro repetido conta 1), entrada de 2 linhas (a 2ª começa com '- fake') = 25 chars = 7 tokens", (sk["beta"]["calls"], sk["beta"]["via_skill"], sk["beta"]["via_slash"], sk["beta"]["chars"], sk["beta"]["tokens"]), (1, 0, 1, 25, 7))
chk("V1 core.gc-work creditada pelo uso 'gc-work' (sufixo): 1 uso, 24 chars = 6 tokens", (sk["core.gc-work"]["calls"], sk["core.gc-work"]["sessions"], sk["core.gc-work"]["chars"], sk["core.gc-work"]["tokens"]), (1, 1, 24, 6))
chk("V1 gamma: ZERO uso; listagem MAIS RECENTE (s11, 19 chars) vence a do s2 lida depois = 5 tokens; plug:thing 16 chars = 4", (sk["gamma"]["calls"], sk["gamma"]["chars"], sk["gamma"]["tokens"], sk["plug:thing"]["chars"], sk["plug:thing"]["tokens"]), (0, 19, 5, 16, 4))
chk("V1 candidatas a skill = gamma e plug:thing; total da listagem 6+7+5+6+4", ([x["name"] for x in d["cand_skills"]], d["tokens_skill_listing"]), (["gamma", "plug:thing"], 28))
chk("V1 uso fora da listagem (nome vazio, comando nativo) fica VISÍVEL; /oldcmd de antes da janela não", [(x["name"], x["calls"], x["sessions"]) for x in d["skills_outside_listing"]], [("(Skill sem nome)", 1, 1), ("exit", 1, 1)])
chk("V1 a alavanca da skill é o skillOverrides; a de plugin cita o enabledPlugins", [x["lever"] for x in d["cand_skills"]],
    ['skillOverrides["gamma"] = "off"', 'skillOverrides["plug:thing"] = "off" (ou enabledPlugins {"<plugin plug>": false}: esconde TODAS as skills dele)'])
rc, out, err = cli(P1)
chk("V1 texto: cabeçalho, contabilidade e a frase 'nada foi cortado'", (rc,
    "janela [2026-12-07T00:00:00+00:00 , 2026-12-10T00:00:00+00:00)  papéis: mayor" in out,
    "sessões LIDAS no escopo: 3 (papel por beacon: 1, por diretório: 2)" in out, "ILEGÍVEIS no escopo: 0" in out,
    "outros papéis 2, sem papel decidível 1" in out, "sem evento na janela 1" in out, "eventos sem timestamp contados como dentro da janela 1" in out, "(2 tool_use sem id de bloco: contadas por posição" in out,
    "NADA FOI CORTADO e nenhuma config foi tocada. O corte é do Mayor." in out), (0,) + (True,) * 8)
chk("V1 texto: candidatas agrupadas (MCP por servidor, avulsas, skills)", (
    "tools carregadas/avulsas (6, ≈ 77 tokens)" in out, "tools MCP adiadas, por servidor (2 tools em 1 servidores" in out, "- mcp__srv: 2 tools, ≈ 6 tokens" in out,
    "skills (2, ≈ 9 tokens de listagem)" in out, "- Lazy2 [adiada, custo não medi]" in out, "- Early [carregada, ~19 tokens]" in out), (True,) * 6)

# ── V2: ilegível de OUTRO diretório (papel não verificável) é VISÍVEL mas não trava ──
P2 = W + "/v2"; clean(P2); os.makedirs(P2 + "/-other/s9.jsonl")
rc, out, err = cli(P2, "--json"); d = json.loads(out)
chk("V2 ilegível fora do diretório do Mayor: contado como não verificável, leitura segue completa", (rc, d["complete"], len(d["unreadable_role_unverifiable"]), d["unreadable_in_scope"], d["files_in_mtime_window"]), (0, True, 1, [], 8))

# ── V3: ILEGÍVEL no escopo (não abre / linha corrompida / vazio / registro que não é objeto / link quebrado) nunca vira zero uso ──
P3 = W + "/v3"; clean(P3); MD = P3 + "/" + M
os.makedirs(MD + "/s6-long-name.jsonl")                                        # diretório com nome de transcrito: open() falha
put(P3, M, "s7.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), "{isto não é json", A("2026-12-08T10:01:00Z", [TU("t12", "Workflow")], "r1")])
open(MD + "/s8.jsonl", "w").close()                                            # vazio: não prova que nada foi usado
put(P3, M, "s9.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), "[1, 2]"])   # JSON válido que não é registro
os.symlink(W + "/nao-existe-alvo", MD + "/s10.jsonl")                          # link quebrado: o stat falha e o transcrito NÃO some calado
rc, out, err = cli(P3, "--json"); d = json.loads(out)
chk("V3 rc 2 e leitura INCOMPLETA", (rc, d["complete"]), (2, False))
chk("V3 cinco ilegíveis no escopo, cada um com rótulo (24 últimos do diretório / 8 primeiros do arquivo) e motivo", sorted(d["unreadable_in_scope"]),
    [["town-hq--gc-agents-mayor/s10.json", "não leu (FileNotFoundError)"], ["town-hq--gc-agents-mayor/s6-long-", "não leu (IsADirectoryError)"],
     ["town-hq--gc-agents-mayor/s7.jsonl", "1 linha(s) JSON ilegível(is)"], ["town-hq--gc-agents-mayor/s8.jsonl", "nenhum registro (arquivo vazio)"],
     ["town-hq--gc-agents-mayor/s9.jsonl", "1 linha(s) JSON ilegível(is)"]])
chk("V3 NENHUMA candidata é declarada (zero nas sessões lidas não é zero uso)", (d["cand_tools"], d["cand_skills"]), ([], []))
by = {x["name"]: x for x in d["tools"]}
chk("V3 a sessão ilegível não é lida pela metade: o uso do Workflow nela não entra (0) e ela não é contada como lida", (by["Workflow"]["calls"], d["sessions_read"]), (0, 3))
rc, out, err = cli(P3)
chk("V3 texto: 'nenhuma declarada — leitura INCOMPLETA (5 …' e nada cortado", (rc, "nenhuma declarada — leitura INCOMPLETA (5 transcrito(s) ilegível(is)" in out, "NADA FOI CORTADO. Este comando só mede." in out, "== CANDIDATAS A CORTE" in out), (2, True, True, False))
rc, out, err = cli(P3, "--roles", "dog", "--json"); d = json.loads(out)
chk("V3 --roles dog: os ilegíveis do diretório do Mayor saem do escopo mas são CONTADOS à parte; a leitura dos dogs é completa", (rc, d["complete"], d["sessions_read"], d["unreadable_other_dirs"], d["unreadable_in_scope"]), (0, True, 2, 2, []))

# ── V4: sem amostra e sem diretório ──
P4 = W + "/v4"; os.makedirs(P4 + "/-x")
rc, out, err = cli(P4)
chk("V4 nenhum transcrito = SEM AMOSTRA (exit 2), nunca uma tabela de zeros", (rc, "SEM AMOSTRA" in out, "== TOOLS" in out), (2, True, False))
rc, out, err = cli(P4, "--json"); d = json.loads(out)
chk("V4 --json sem sessão: leitura NÃO completa, sem candidatas", (rc, d["complete"], d["sessions_read"], d["cand_tools"], d["cand_skills"]), (2, False, 0, [], []))
rc, out, err = cli(W + "/nao-existe")
chk("V4 diretório de transcritos ausente: erro explícito, não 'sem sessão'", (rc != 0, "diretório de transcritos não encontrado" in err), (True, True))
rc, out, err = cli(P1, "--roles", "dog")
chk("V4 --roles dog lê só as sessões dos dogs (beacon) e o Mayor sai do escopo", (rc, "sessões LIDAS no escopo: 2" in out), (0, True))
P5 = W + "/v5"; put(P5, "-dogs--gc-agents-dogs-gastown-dog-3", "s3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-3 • x"), A("2026-12-08T10:01:00Z", [TU("t9", "Workflow")], "o1")])
rc, out, err = cli(P5, "--roles", "dog", "--json"); d = json.loads(out)
chk("V5 UMA sessão lida e nada ilegível já é leitura completa (exit 0); a tool dela tem 1 uso em 1 sessão", (rc, d["complete"], d["sessions_read"], [(x["name"], x["calls"], x["sessions"]) for x in d["tools"]]), (0, True, 1, [("Workflow", 1, 1)]))
print("\n".join(fails))
print("DONE", len(fails))
EOF
TOUT="$(python3 "$W/tuse.py" "$TOOL" "$W" 2>&1)"
case "$TOUT" in *"DONE 0") ok "tool-usage: 3 estados (usada / zero / ILEGÍVEL), bordas since/until, sidechain, papel por beacon e diretório, tokens e alavancas nos valores exatos" ;; *) bad "tool-usage: $TOUT" ;; esac
cat > "$W/tuse_main.py" <<'EOF'
import importlib.util, sys
from unittest import mock
spec = importlib.util.spec_from_file_location("ppm3", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
seen = {}
with mock.patch.object(m, "cmd_tool_usage", side_effect=lambda a: seen.update(tu=a) or 0):
    m.main(["tool-usage"])
a = seen["tu"]
got = (a.roles, a.since_hours, a.since, a.until, a.chars_per_token, a.json)
want = ("mayor", 24, None, None, 4.0, False)
try:
    m.main(["tool-usage", "--since", "2026-12-07T00:00:00Z", "--since-hours", "5"])
    excl = "aceitou os dois"
except SystemExit as e:
    excl = "exit %s" % e.code
print("OK" if (got, excl) == (want, "exit 2") else "FAIL %r %r" % (got, excl))
EOF
[ "$(python3 "$W/tuse_main.py" "$TOOL" 2>/dev/null | tail -1)" = "OK" ] && ok "main: tool-usage tem papel mayor, 24 h, 4 caracteres/token por padrão; --since e --since-hours são excludentes" || bad "main: defaults/exclusão do tool-usage"

echo; echo "== resultado: $PASS ok, $FAIL falha(s)"; [ "$FAIL" -eq 0 ]
