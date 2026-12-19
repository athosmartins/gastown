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
# ga-adj4k4a: empate de first/last. scan_usage L647 `ts < first` -> `<=` (968145fb7b) e L648 `ts > last` -> `>=` (3a0fffd645), e collect_usage L847 `res[k] < g[k]` -> `<=` (8edaeaebe3) e `res[k] > g[k]` -> `>=` (95e54ddb0d)
#   num empate o mutante regrava um evento do MESMO instante; so a grafia dele pode mudar, e so com offset diferente (parse_ts guarda o offset que recebe), que transcrito e fixture nao trazem.
#   (ga-1kt5k6m: os ids dos 4 envelheceram quando a edd33a8ca acrescentou linhas acima deles — eram 9616ec7e9d, 6ddacf12a6, 9e74c7206a e 0e1bd79b79; a razao foi relida contra o codigo de hoje e segue valendo):
# EQUIVALENT 968145fb7b 3a0fffd645 8edaeaebe3 95e54ddb0d: empate de first/last (`>` -> `>=` e `<` -> `<=`, por sessao em scan_usage e entre sessoes em collect_usage): o mutante regrava um evento do MESMO instante, entao so a grafia dele muda, e so se o offset diferir (parse_ts mantem o offset que recebe, `-03:00` x `Z`); o transcrito do Claude Code grava `Z` (medido nos timestamps de uma sessao real) e as fixtures tambem, entao nenhuma entrada chega la, e um caso que o mate fixaria um desempate que ninguem escolheu (medido em 3.14 com o mesmo instante em `Z` e `-03:00`, duas sessoes e um transcrito so: tudo em `Z` os quatro dao a saida do original; misturando offsets so a grafia de first/last diverge, o instante impresso e o mesmo)
# ga-1kt5k6m: resolve_listing L464 zera `orphan` (503244a383, False -> True) e `unk` (1e26cada0f, False -> True) quando chega uma listagem inicial; os dois so sao lidos no `if state is None` do fim da funcao, e depois de uma inicial `state` nunca mais volta a ser None.
# EQUIVALENT 503244a383 1e26cada0f: `orphan` e `unk` zerados na listagem inicial (False -> True): sao gravacao morta, so se leem em `if state is None` no fim de resolve_listing, e depois de uma inicial `state` ja e um dict e nao volta a None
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

# ga-1kt5k6m (lastro hq-mutants): o que o motor mostrou que nenhum caso fixava
# resolve_listing: um registro SEM isInitial depois da listagem inicial deixa a listagem NÃO medida, com o motivo; sem ele a mesma listagem é medida
# vazio → sem nenhum registro: (None, 'nenhum registro skill_listing'); falhou/ilegível → o registro sem isInitial derruba a listagem e o motivo sobe
t1, t2 = m.parse_ts("2026-12-08T10:00:00Z"), m.parse_ts("2026-12-08T10:00:01Z")
chk("resolve_listing: registro sem isInitial DEPOIS da listagem inicial = listagem NÃO medida, com o motivo", m.resolve_listing([(t1, 0, "I", {"a": 5}, True, {}), (t2, 1, "?", {}, True, {})]),
    (None, "registro sem isInitial (inteira ou parcial?)"))
chk("resolve_listing: a mesma listagem inicial sem o registro torto é medida (data, tamanhos, apelidos)", m.resolve_listing([(t1, 0, "I", {"a": 5}, True, {"a": ["b"]})]), ((t1, {"a": 5}, {"a": ["b"]}), None))
# scan_usage devolve o alias do beacon (o 1º token depois de '[gascity]'), '' quando a 1ª mensagem de usuário não tem beacon
# vazio → 1ª mensagem sem beacon: alias ''; falhou/ilegível → o transcrito que não abre devolve state unreadable e nem chega ao alias
bk = lambda txt: [{"type": "user", "timestamp": "2026-12-08T10:00:00Z", "message": {"content": txt}}, {"type": "assistant", "timestamp": "2026-12-08T10:01:00Z", "message": {"id": "m", "content": [{"type": "tool_use", "id": "t", "name": "Bash", "input": {}}]}}]
su = lambda n, rows: m.scan_usage(wr(n, rows), m.parse_ts("2026-12-07T00:00:00Z"), None)
r_b, r_n = su("al1.jsonl", bk("[gascity] gastown.mayor • 2026-12-08T10:00:00Z\n\nctx")), su("al2.jsonl", bk("sem beacon nenhum"))
chk("scan_usage: o alias é o 1º token do beacon, não o beacon inteiro; sem beacon é ''", (r_b["state"], r_b["alias"], r_n["state"], r_n["alias"]), ("ok", "gastown.mayor", "ok", ""))
# resolve_listing: no empate de data vale a ORDEM do arquivo (2º campo do registro), não a ordem em que a lista chega
# vazio → sem registro: (None, 'nenhum registro skill_listing'); falhou/ilegível → o desempate não lê nada, só ordena
chk("resolve_listing: empate de data: a listagem inicial de ordem MAIOR vence mesmo vindo ANTES na lista", m.resolve_listing([(t1, 1, "I", {"a": 2}, True, {}), (t1, 0, "I", {"a": 1}, True, {})]), ((t1, {"a": 2}, {}), None))

print("\n".join(fails))
print("DONE", len(fails))
EOF
LOUT="$(python3 "$W/lastro.py" "$TOOL" "$W" 2>&1)"
case "$LOUT" in *"DONE 0") ok "lastro: bordas das janelas, tabela de Wilson, defaults e saidas do script, todos nos valores exatos" ;; *) bad "lastro: $LOUT" ;; esac

# ── tool-usage (ga-nx5cqvk.7.1): uso real de tool/skill do Mayor — os TRÊS estados e a borda zero/não-zero em valores exatos ─────────────
# Cada caso existe por um erro que a medição teria: ler transcrito ilegível como "zero uso" (esconderia do Mayor uma tool que ele usa);
# a retomada pós-compactação do Mayor NÃO tem beacon (a 1ª msg é "<artifact-content-authored-by-others/> The summarized…"): sem o diretório como último recurso
# 3 das 4 sessões do Mayor da janela real sumiam; uso ANTES da janela / de subagente / de OUTRO papel contado como uso do Mayor (esconderia candidata a corte).
# Gate 1/3 (V6-V11): a listagem de skills foi tomada do ÚLTIMO registro, que quase sempre é um delta de 1 skill (isInitial=false) — tabela, custo e candidatas saíam de um
# pedaço e o texto dizia "leitura completa" (parcial lido como completo); a listagem é a última INICIAL + os deltas depois dela, e sem inicial/coerente com `names` é "não medida".
# Mesma classe: @menção e invoked_skills são canais de uso reais (gate-done sumia como "zero uso"), subagente do Mayor usa tool/skill que o Mayor não usa, papel não verificável
# e uso sem data não podem ficar de fora da conta calados, e registro de uso sem nome legível torna o transcrito ILEGÍVEL.
# Gate 2/3 (V12-V17): (1) apelido da listagem ('- ship-local (ship): …') não creditava o uso digitado (/ship) e a skill em uso saía candidata, e 'não casei o uso com nenhuma skill' era lido como
# 'ninguém usou' — agora credita pelo apelido e, sobrando uso sem atribuição (fora comando nativo), nenhuma skill é candidata; (2) sem nenhum schema/linha diferida lido o relatório dizia
# 'total ≈ 0 tokens, leitura completa, rc 0' — agora 'tools NÃO medidas', rc 2, e soma com custo não lido é LIMITE INFERIOR; (3) da mesma classe, e baratas: custo da linha diferida ilegível = 'não medi'
# (não o tamanho do nome), retirada de tool vale pela data entre sessões, registro de contexto sem data é contado, --chars-per-token <= 0 é erro de uso.
echo "== tool-usage: usada / não usada / ILEGÍVEL, borda zero x não-zero, janela, papel por beacon e por diretório (valores exatos)"
cat > "$W/tuse.py" <<'EOF'
import collections, json, os, subprocess, sys, time
tool, W = sys.argv[1], sys.argv[2] + "/tu"
os.makedirs(W, exist_ok=True)
fails = []
class Dd(dict):                                                          # campo que o código sob teste não emite = {} (vazio, aninhado, nunca igual ao valor esperado): vira FAIL com nome, não um KeyError que esconde os outros casos
    def __missing__(self, k): return Dd()
JL = lambda t: json.loads(t, object_hook=Dd) if t.strip() else Dd(CAIU="o comando não imprimiu nada (caiu)")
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
    return {"type": "attachment", "timestamp": ts, "attachment": {"type": "skill_listing", "isInitial": True, "skillCount": 5, "names": ["alpha", "beta", "gamma", "core.gc-work", "plug:thing"],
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
        A("2026-12-07T10:03:00Z", [TU("t-sc", "Grep")], "m6", isSidechain=True),       # turno de subagente INLINE: NÃO é uso do Mayor, é de SUBAGENTE (Grep sai da lista de corte: ga-n63u2k2)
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
        {"type": "user", "timestamp": "2026-12-08T10:04:00Z", "uuid": "u-exit", "message": {"content": "<command-name>/exit</command-name>"}},
        A("2026-12-08T10:05:00Z", [{"type": "tool_use", "name": "Noid", "input": {}}], "n-noid"), A("2026-12-08T10:05:00Z", [{"type": "tool_use", "name": "Noid", "input": {}}], "n-noid"),   # sem id: chave = (message.id, posição, nome), conta 1
        {"type": "assistant", "message": {"id": "n-nots", "content": [TU("t-nots", "Undated")]}},                # sem timestamp: conta como dentro da janela (nunca esconde um uso) e é CONTADO
    ])
    put(P, M, "s5.jsonl", [U("2026-12-01T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-01T10:00:01Z", T("Ghost", "g")), A("2026-12-01T10:01:00Z", [TU("t14", "Ghost")], "g1")])   # mtime na janela, eventos fora
    put(P, "-dogs--gc-agents-dogs-gastown-dog-3", "s3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-3 • x"), SHAPE("2026-12-08T10:00:30Z", T_WF), A("2026-12-08T10:01:00Z", [TU("t9", "Workflow")], "o1")])   # outro papel
    put(P, "-dogs--gc-agents-dogs-gastown-dog-4", "s3b.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-4 • x"), SHAPE("2026-12-08T10:00:30Z", T_WF)])                                                        # outro papel (2º)
    put(P, "-other", "s4.jsonl", [U("2026-12-08T10:00:00Z", "oi sem beacon"), A("2026-12-08T10:01:00Z", [TU("t10", "Lazy")], "p1")])                                         # papel indecidível
    put(P, M, "s0-old.jsonl", [U("2026-12-01T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-01T10:01:00Z", [TU("t11", "Workflow")], "q1")])
    os.utime(P + "/" + M + "/s0-old.jsonl", (time.time() - 40 * 86400,) * 2)             # mtime antes da janela: nem é aberto
def cli(P, *args):
    r = subprocess.run([sys.executable, tool, "tool-usage", "--since", "2026-12-07T00:00:00Z", "--until", "2026-12-10T00:00:00Z", "--chars-per-token", "4"] + list(args),
                       env=dict(os.environ, PPM_PROJECTS=P), capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr

# ── V1: tudo legível ──
P1 = W + "/v1"; clean(P1)
rc, out, err = cli(P1, "--json"); d = JL(out)
chk("V1 rc 0 e leitura completa", (rc, d["complete"], d["cut_applied"]), (0, True, False))
chk("V1 contabilidade das sessões", (d["files_in_mtime_window"], d["sessions_read"], d["role_src"], d["other_roles"], d["undecidable_role"], d["out_of_window"], d["unreadable_in_scope"]),
    (7, 3, {"beacon": 1, "diretório": 2}, 2, 1, 1, []))
chk("V1 1º evento na janela é o da borda --since; o último é o do s11 (lido ANTES do s2, que tem um mais antigo)", (d["first"], d["last"]), ("2026-12-07T00:00:00+00:00", "2026-12-09T12:00:02+00:00"))
chk("V1 evento sem timestamp é contado", d["undated_events"], 1)
by = {x["name"]: x for x in d["tools"]}
row = lambda n, *f: tuple(by[n][k] for k in f)
chk("V1 ordem: zero uso primeiro (maiores antes), depois os usados", [x["name"] for x in d["tools"]],
    ["Workflow", "Grep", "Early", "mcp__srv__a", "mcp__srv__b", "Other", "Lazy2", "Odd", "advisor", "Bash", "Lazy", "Noid", "Skill", "Undated"])
chk("V1 Bash: 5 usos (t1 uma vez só, t1b na mesma message.id, t2, t6, t13) em 3 sessões; o schema MAIS RECENTE (113, do s11) vence o do s2 lido depois: 29 tokens", row("Bash", "calls", "sessions", "kind", "chars", "tokens"), (5, 3, "carregada", 113, 29))
chk("V1 Skill: 3 usos (alpha×2, gc-work) em 2 sessões — a tool Skill não está na wire list, então sem custo medido", row("Skill", "calls", "sessions", "kind", "tokens"), (3, 2, "não medida", None))
chk("V1 Lazy: UM uso exatamente em --since (>=) = NÃO é zero; adiada, 5 chars, 2 tokens", row("Lazy", "calls", "sessions", "kind", "chars", "tokens"), (1, 1, "adiada", 5, 2))
chk("V1 Workflow: uso 1 s antes da janela, de OUTRO papel e shape EXATAMENTE em --until não contam = ZERO uso, 129 chars, 33 tokens", row("Workflow", "calls", "sessions", "kind", "chars", "tokens"), (0, 0, "carregada", 129, 33))
chk("V1 Grep: só em sidechain INLINE = ZERO uso do Mayor (calls, sessions) e 1 de SUBAGENTE (ga-n63u2k2: antes lia 'zero uso nos dois'); 85 chars, 22 tokens", row("Grep", "calls", "sub_calls", "sessions", "chars", "tokens"), (0, 1, 0, 85, 22))
chk("V1 Other: uso EXATAMENTE em --until fica fora (exclusivo) = ZERO; adiada, 6 chars, 2 tokens", row("Other", "calls", "kind", "chars", "tokens"), (0, "adiada", 6, 2))
chk("V1 Early: schema só de ANTES da janela ainda conta (estado de contexto não é cortado por --since); 76 chars, 19 tokens", row("Early", "calls", "kind", "chars", "tokens"), (0, "carregada", 76, 19))
chk("V1 Odd (delta sem addedLines) e Lazy2 (adiada sem linha): custo NÃO medido (None) — o tamanho do NOME nunca vira o custo da linha que não se leu", (row("Odd", "kind", "chars", "tokens"), row("Lazy2", "kind", "chars", "tokens")), (("adiada", None, None), ("adiada", None, None)))
chk("V1 mcp__srv__a/b: 11+1 = 12 chars, 3 tokens cada; Gone foi retirada; Ghost (sessão sem evento na janela) não entra", (row("mcp__srv__a", "kind", "chars", "tokens"), row("mcp__srv__b", "chars", "tokens"), "Gone" in by, "Ghost" in by), (("adiada", 12, 3), (12, 3), False, False))
chk("V1 Undated e Noid: usadas, fora dos schemas = não medida; o bloco sem id repetido conta 1", (row("Undated", "calls", "kind"), row("Noid", "calls", "kind")), ((1, "não medida"), (1, "não medida")))
chk("V1 advisor é tool de servidor (o uso não vira tool_use): kind servidor, nunca candidata; o placeholder do harness nem aparece", (row("advisor", "kind", "calls"), "DeferredToolPlaceholder" in by), (("servidor", 0), False))
chk("V1 candidatas a tool = só zero uso (no Mayor E no subagente, inline ou em arquivo) com leitura completa, maiores primeiro; Grep (só em sidechain inline) fica em held_tools, à parte",
    ([x["name"] for x in d["cand_tools"]], [x["name"] for x in d["held_tools"]]), (["Workflow", "Early", "mcp__srv__a", "mcp__srv__b", "Other", "Lazy2", "Odd"], ["Grep"]))
chk("V1 entradas de schema que NÃO se leram são CONTADAS, não somem: no s2, 'lixo', o objeto sem nome e o 5 (3) + o shape que é o texto 'lixo' (1) = 4; o schema antigo VÁLIDO que perdeu para o mais recente não conta", d["shape_entries_skipped"], 4)
lev = {x["name"]: x["lever"] for x in d["cand_tools"]}
chk("V1 alavanca: tool carregada tira o schema; adiada só a linha; MCP avisa que não há precedente", [lev["Workflow"], lev["Other"], lev["mcp__srv__a"]],
    ['permissions.deny += ["Workflow"] — tira o schema do contexto',
     'permissions.deny += ["Other"] — tira só a linha da listagem diferida (o schema já não ocupa contexto)',
     'permissions.deny += ["mcp__srv__a"] — tira só a linha da listagem diferida (o schema já não ocupa contexto) [tool MCP: nenhum mcp__ em deny_tools do manifesto, sem precedente medido — validar no corte]'])
chk("V1 custo total das carregadas = Bash 29 + Workflow 33 + Grep 22 + Early 19, mas é LIMITE INFERIOR: advisor (servidor) e Noid/Skill/Undated (usadas, sem schema na lista) não têm custo lido",
    (d["tokens_tools_loaded"], d["tokens_tools_loaded_is_lower_bound"], d["tokens_tools_loaded_unmeasured"], d["tools_measurable"], d["skills_trusted"], d["skills_unattributed"], d["undated_context_records"]),
    (103, True, ["advisor", "Noid", "Skill", "Undated"], True, True, [], 0))
sk = {x["name"]: x for x in d["skills"]}
chk("V1 skills: zero uso primeiro (maiores antes); 'fake' dentro de descrição NÃO vira skill; a linha em branco final não conta", [x["name"] for x in d["skills"]], ["gamma", "plug:thing", "beta", "core.gc-work", "alpha"])
chk("V1 alpha: 2 usos via Skill, 0 via /cmd, 2 sessões; 21 chars = 6 tokens", (sk["alpha"]["calls"], sk["alpha"]["via_skill"], sk["alpha"]["via_slash"], sk["alpha"]["sessions"], sk["alpha"]["chars"], sk["alpha"]["tokens"]), (2, 2, 0, 2, 21, 6))
chk("V1 beta: /beta digitado (o registro repetido conta 1), entrada de 2 linhas (a 2ª começa com '- fake') = 25 chars = 7 tokens", (sk["beta"]["calls"], sk["beta"]["via_skill"], sk["beta"]["via_slash"], sk["beta"]["chars"], sk["beta"]["tokens"]), (1, 0, 1, 25, 7))
chk("V1 core.gc-work creditada pelo uso 'gc-work' (sufixo): 1 uso, 24 chars = 6 tokens", (sk["core.gc-work"]["calls"], sk["core.gc-work"]["sessions"], sk["core.gc-work"]["chars"], sk["core.gc-work"]["tokens"]), (1, 1, 24, 6))
chk("V1 gamma: ZERO uso; listagem MAIS RECENTE (s11, 19 chars) vence a do s2 lida depois = 5 tokens; plug:thing 16 chars = 4", (sk["gamma"]["calls"], sk["gamma"]["chars"], sk["gamma"]["tokens"], sk["plug:thing"]["chars"], sk["plug:thing"]["tokens"]), (0, 19, 5, 16, 4))
chk("V1 candidatas a skill = gamma e plug:thing; total da listagem 6+7+5+6+4", ([x["name"] for x in d["cand_skills"]], d["tokens_skill_listing"]), (["gamma", "plug:thing"], 28))
chk("V1 uso fora da listagem (comando nativo) fica VISÍVEL mas não derruba a confiança (exit é nativo); /oldcmd de antes da janela não", [(x["name"], x["calls"], x["sessions"]) for x in d["skills_outside_listing"]], [("exit", 1, 1)])
chk("V1 a alavanca da skill é o skillOverrides; a de plugin cita o enabledPlugins", [x["lever"] for x in d["cand_skills"]],
    ['skillOverrides["gamma"] = "off"', 'skillOverrides["plug:thing"] = "off" (ou enabledPlugins {"<plugin plug>": false}: esconde TODAS as skills dele)'])
rc, out, err = cli(P1)
chk("V1 texto: cabeçalho, contabilidade e a frase 'nada foi cortado'", (rc,
    "janela [2026-12-07T00:00:00+00:00 , 2026-12-10T00:00:00+00:00)  papéis: mayor" in out,
    "sessões LIDAS no escopo: 3 (papel por beacon: 1, por diretório: 2)" in out, "ILEGÍVEIS no escopo: 0" in out,
    "outros papéis 2, sem papel decidível 1" in out, "sem evento na janela 1" in out, "eventos sem timestamp contados como dentro da janela 1" in out, "(2 tool_use sem id de bloco: contadas por posição" in out,
    "NADA FOI CORTADO e nenhuma config foi tocada. O corte é do Mayor." in out), (0,) + (True,) * 8)
chk("V1 texto: o total das carregadas diz LIMITE INFERIOR, quais tools não têm custo lido e quantas entradas de schema ilegíveis ficaram de fora",
    "total das carregadas ≥ 103 tokens (LIMITE INFERIOR: 4 tool(s) sem custo lido — advisor, Noid, Skill, Undated) (+ 4 entrada(s) de schema ilegível(is), puladas sem custo lido)" in out, True)
chk("V1 texto: candidatas agrupadas (MCP por servidor, avulsas, skills)", (
    "tools carregadas/avulsas (5, ≥ 54 tokens (2 sem custo medido))" in out, "tools MCP adiadas, por servidor (2 tools em 1 servidores" in out, "- mcp__srv: 2 tools, ≈ 6 tokens" in out,
    "skills (2, ≈ 9 tokens de listagem)" in out, "- Lazy2 [adiada, custo não medi]" in out, "- Early [carregada, ~19 tokens]" in out,
    "NÃO candidatas — zero uso no Mayor mas USADAS por subagente dele" in out and "(1): Grep×1" in out, "- Grep [" not in out), (True,) * 8)
# layout das duas tabelas (ga-adj4k4a): o mutante 0b80a72149 (`8 -> 9` na largura de «sessões» da tabela SKILLS) sobrevivia, e mais 14 trocas de largura das duas tabelas com ele, porque nenhum caso lia as LINHAS das tabelas em texto (só o --json e as frases de cada seção).
# Cabeçalho + 1ª linha de cada tabela, em LITERAL (montar o esperado com a largura do código repetiria o cálculo): prendem a largura de cada coluna e o alinhamento (rótulo à esquerda, números à direita).
chk("V1 texto: tabela TOOLS no layout exato (cabeçalho e 1ª linha: largura e alinhamento de cada coluna)",
    "  tool                                              usos   subag.   sessões        custo    ~tokens\n"
    "  Workflow                                             0        0         0    carregada         33\n" in out, True)
chk("V1 texto: tabela SKILLS no layout exato (cabeçalho e 1ª linha: largura e alinhamento de cada coluna)",
    "  skill                                             usos   via Skill   via /cmd   via @   subag.   invoked   sessões    ~tokens\n"
    "  gamma                                                0           0          0       0        0         0         0          5\n" in out, True)

# ── V2: ilegível de OUTRO diretório (papel não verificável) é VISÍVEL mas não trava ──
P2 = W + "/v2"; clean(P2); os.makedirs(P2 + "/-other/s9.jsonl")
rc, out, err = cli(P2, "--json"); d = JL(out)
chk("V2 ilegível de papel NÃO verificável (podia ser do Mayor): VISÍVEL e a leitura fica INCOMPLETA, sem candidatas (fail-closed)", (rc, d["complete"], len(d["unreadable_role_unverifiable"]), d["unreadable_in_scope"], d["files_in_mtime_window"], d["cand_tools"], d["cand_skills"]), (2, False, 1, [], 8, [], []))
rc, out, err = cli(P2)
chk("V2 texto: nomeia o transcrito de papel não verificável e não declara candidata", (rc, "ILEGÍVEIS de papel NÃO verificável" in out, "nenhuma declarada — leitura INCOMPLETA (0 transcrito(s) ilegível(is) no escopo, 1 de papel não verificável)" in out, "== CANDIDATAS A CORTE" in out), (2, True, True, False))

# ── V3: ILEGÍVEL no escopo (não abre / linha corrompida / vazio / registro que não é objeto / link quebrado) nunca vira zero uso ──
P3 = W + "/v3"; clean(P3); MD = P3 + "/" + M
os.makedirs(MD + "/s6-long-name.jsonl")                                        # diretório com nome de transcrito: open() falha
put(P3, M, "s7.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), "{isto não é json", A("2026-12-08T10:01:00Z", [TU("t12", "Workflow")], "r1")])
open(MD + "/s8.jsonl", "w").close()                                            # vazio: não prova que nada foi usado
put(P3, M, "s9.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), "[1, 2]"])   # JSON válido que não é registro
os.symlink(W + "/nao-existe-alvo", MD + "/s10.jsonl")                          # link quebrado: o stat falha e o transcrito NÃO some calado
rc, out, err = cli(P3, "--json"); d = JL(out)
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
rc, out, err = cli(P3, "--roles", "dog", "--json"); d = JL(out)
chk("V3 --roles dog: os ilegíveis do diretório do Mayor saem do escopo mas são CONTADOS à parte; a leitura dos dogs é completa", (rc, d["complete"], d["sessions_read"], d["unreadable_other_dirs"], d["unreadable_in_scope"]), (0, True, 2, 2, []))

# ── V4: sem amostra e sem diretório ──
P4 = W + "/v4"; os.makedirs(P4 + "/-x")
rc, out, err = cli(P4)
chk("V4 nenhum transcrito = SEM AMOSTRA (exit 2), nunca uma tabela de zeros", (rc, "SEM AMOSTRA" in out, "== TOOLS" in out), (2, True, False))
rc, out, err = cli(P4, "--json"); d = JL(out)
chk("V4 --json sem sessão: leitura NÃO completa, sem candidatas", (rc, d["complete"], d["sessions_read"], d["cand_tools"], d["cand_skills"]), (2, False, 0, [], []))
rc, out, err = cli(W + "/nao-existe")
chk("V4 diretório de transcritos ausente: erro explícito, não 'sem sessão'", (rc != 0, "diretório de transcritos não encontrado" in err), (True, True))
rc, out, err = cli(P1, "--roles", "dog")
chk("V4 --roles dog lê só as sessões dos dogs (beacon) e o Mayor sai do escopo", (rc, "sessões LIDAS no escopo: 2" in out), (0, True))
P5 = W + "/v5"; put(P5, "-dogs--gc-agents-dogs-gastown-dog-3", "s3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-3 • x"), SHAPE("2026-12-08T10:00:30Z", T_WF), A("2026-12-08T10:01:00Z", [TU("t9", "Workflow")], "o1")])
rc, out, err = cli(P5, "--roles", "dog", "--json"); d = JL(out)
chk("V5 UMA sessão lida e nada ilegível já é leitura completa (exit 0); a tool dela tem 1 uso em 1 sessão", (rc, d["complete"], d["sessions_read"], [(x["name"], x["calls"], x["sessions"]) for x in d["tools"]]), (0, True, 1, [("Workflow", 1, 1)]))
# ── V6: a listagem de skills é a ÚLTIMA INICIAL (isInitial=true, inteira) + os DELTAS depois dela (isInitial=false, só o que foi acrescentado) ──
# Erro real (gate 1/3): guardar só o último registro e tratá-lo como a listagem inteira — o último é quase sempre um delta de 1 skill, e a tabela, o custo
# e as candidatas saíam de um pedaço (1 skill de ~150) com o texto 'leitura completa'. Também: entrada 'nome (apelido): …' e 'nome' sozinho eram perdidas no parse.
import re
def LST(ts, ini, entries, **kw):
    a = {"type": "skill_listing", "content": "".join(l + "\n" for _, l in entries), "names": [n for n, _ in entries], "skillCount": len(entries)}
    if ini is not None: a["isInitial"] = ini
    a.update(kw)
    return {"type": "attachment", "timestamp": ts, "attachment": a}
def ATT(ts, **a): return {"type": "attachment", "timestamp": ts, "attachment": a}
T_NOUSE, T_SUBONLY = T("NoUse", "n" * 10), T("SubOnly", "s" * 10)           # 76 / 78 caracteres em JSON compacto
# V6a: o caso do gate, isolado — inicial de 3 skills e, DEPOIS, um delta de 1: a listagem tem as 4 (nunca só a do último registro)
P6a = W + "/v6a"
put(P6a, M, "s.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"),
                        LST("2026-12-08T10:00:01Z", True, [("alpha", "- alpha: a"), ("beta", "- beta: b"), ("core.gc-work", "- core.gc-work (gc-work): w")]),
                        LST("2026-12-08T11:00:00Z", False, [("delta", "- delta: d")]), A("2026-12-08T11:01:00Z", [TU("t", "Bash")], "m")])
rc, out, err = cli(P6a, "--json"); d = JL(out)
chk("V6a inicial + delta posterior = as 4 skills (a do apelido 'core.gc-work (gc-work): …' inclusa), com os caracteres/tokens exatos e total 16 (o último registro sozinho daria 1 skill de 3 tokens)",
    ([(x["name"], x["chars"], x["tokens"]) for x in d["skills"]], d["tokens_skill_listing"], [x["name"] for x in d["cand_skills"]]),
    ([("core.gc-work", 28, 7), ("alpha", 11, 3), ("delta", 11, 3), ("beta", 10, 3)], 16, ["core.gc-work", "alpha", "delta", "beta"]))

def v6(P):
    put(P, M, "a1.jsonl", [
        U("2026-12-07T10:00:00Z", "[gascity] gastown.mayor • 2026-12-07T10:00:00Z\n\n# ctx"),
        SHAPE("2026-12-07T10:00:01Z", BASH105, T_NOUSE, T_SUBONLY),
        LST("2026-12-07T10:00:02Z", True, [("s-a", "- s-a: aaaa"), ("s-b", "- s-b: bbbb"), ("s-c", "- s-c: cccc")]),
        LST("2026-12-07T10:05:00Z", False, [("s-d", "- s-d: dddddd")]),                                        # delta: acrescenta s-d
        LST("2026-12-08T10:00:00Z", True, [("s-a", "- s-a: aaaa"), ("s-b", "- s-b: bbbb")]),                    # nova INICIAL: REINICIA (s-c e s-d saem)
        LST("2026-12-08T10:10:00Z", False, [("s-e", "- s-e: e"), ("s-f", "- s-f")]),                           # delta com uma entrada SEM descrição
        LST("2026-12-08T10:20:00Z", False, [("s-g", "- s-g (gg): gg")]),                                       # delta com entrada 'nome (apelido): descrição' — o ÚLTIMO registro é um delta de 1 skill
        LST("2026-12-07T09:00:00Z", False, [("s-old", "- s-old: o")]),                                         # registro ANTIGO lido DEPOIS: ordena pelo timestamp, antes da 1ª inicial, não conta
        ATT("2026-12-08T11:00:00Z", type="invoked_skills", skills=[{"name": "s-a", "path": "projectSettings:s-a", "content": "x"}]),
        ATT("2026-12-08T11:30:00Z", type="invoked_skills", skills=[{"name": "s-a", "path": "projectSettings:s-a", "content": "x"}]), ATT("2026-12-08T11:31:00Z", type="invoked_skills", skills=[]), ATT("2026-12-08T11:32:00Z", type="invoked_skills"),   # a mesma skill de novo: 1 sessão; lista vazia/ausente é legítima (ninguém citado)
        dict(ATT("2026-12-08T12:00:00Z", type="skill_mention", skillName="s-e"), uuid="mn1"), dict(ATT("2026-12-08T12:00:00Z", type="skill_mention", skillName="s-e"), uuid="mn1"),   # o MESMO registro duas vezes: conta 1
        SL("s-b"),
        A("2026-12-08T13:00:00Z", [TU("n1", "Bash")], "w1"),
    ])
    put(P, M + "/a1/subagents", "agent-x.jsonl", [                                                              # subagente do Mayor: o uso dele NÃO é do Mayor, mas conta como "alguém usa"
        {"type": "user", "timestamp": "2026-12-08T11:00:00Z", "isSidechain": True, "message": {"content": "tarefa"}},
        A("2026-12-06T23:00:00Z", [TU("x0", "Early")], "x0", isSidechain=True),                                 # antes da janela: não conta
        A("2026-12-08T11:00:01Z", [TU("x1", "Skill", {"skill": "s-f"})], "x1", isSidechain=True), A("2026-12-08T11:00:02Z", [TU("x2", "SubOnly")], "x2", isSidechain=True),
        A("2026-12-08T11:00:02Z", [TU("x2", "SubOnly")], "x2", isSidechain=True),                               # o mesmo bloco de novo: conta 1
        A("2026-12-10T00:00:00Z", [TU("x3", "SubOnly")], "x3", isSidechain=True),                               # EXATAMENTE em --until: fora
    ])
    put(P, M + "/a1/subagents", "agent-y.jsonl", [{"type": "user", "timestamp": "2026-12-08T11:05:00Z", "message": {"content": "sem tool_use"}}])   # subagente que não usou nada: legível, vale zero
P6 = W + "/v6"; v6(P6)
rc, out, err = cli(P6, "--json"); d = JL(out)
chk("V6 rc 0, leitura completa, 1 sessão e 2 arquivos de subagente", (rc, d["complete"], d["sessions_read"], d["subagent_files_read"], d["skills_measurable"], d["skill_listing_unmeasured_sessions"]), (0, True, 1, 2, True, {}))
sk = collections.defaultdict(Dd, {x["name"]: x for x in d["skills"]})   # skill que a medição não trouxe = campos ausentes: FAIL com nome, não KeyError
chk("V6 a listagem é a ÚLTIMA INICIAL + os 3 deltas dela: s-a s-b (inicial) + s-e s-f s-g; s-c/s-d (reiniciada) e s-old (antigo) fora",
    [x["name"] for x in d["skills"]], ["s-g", "s-a", "s-f", "s-b", "s-e"])
chk("V6 custo em caracteres e tokens exatos: s-a 12→3, s-b 12→3, s-e 9→3, s-f 6 ('- s-f' sem descrição)→2, s-g 15 ('nome (apelido): …')→4; total 15",
    ([(x["name"], x["chars"], x["tokens"]) for x in d["skills"]], d["tokens_skill_listing"]), ([("s-g", 15, 4), ("s-a", 12, 3), ("s-f", 6, 2), ("s-b", 12, 3), ("s-e", 9, 3)], 15))
chk("V6 canais de uso: s-b via /comando 1; s-e via @menção 1 (o registro repetido conta 1); s-f só em subagente 1; s-a em invoked_skills de 1 sessão (sem contagem de uso)",
    [(n, sk[n]["calls"], sk[n]["via_slash"], sk[n]["via_mention"], sk[n]["sub_calls"], sk[n]["invoked_sessions"]) for n in ("s-b", "s-e", "s-f", "s-a", "s-g")],
    [("s-b", 1, 1, 0, 0, 0), ("s-e", 1, 0, 1, 0, 0), ("s-f", 0, 0, 0, 1, 0), ("s-a", 0, 0, 0, 0, 1), ("s-g", 0, 0, 0, 0, 0)])
chk("V6 candidata a skill = SÓ s-g (zero uso no Mayor E no subagente E fora de invoked_skills); s-a (invoked) e s-f (subagente) ficam de fora, listadas à parte",
    ([x["name"] for x in d["cand_skills"]], [x["name"] for x in d["held_skills"]]), (["s-g"], ["s-a", "s-f"]))
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V6 tools: SubOnly só em subagente (1 uso dele; o repetido conta 1 e o de --until não) e NoUse sem uso; Skill do subagente aparece como não medida",
    ([x["name"] for x in d["tools"]], by["SubOnly"]["calls"], by["SubOnly"]["sub_calls"], by["Skill"]["sub_calls"], by["Bash"]["calls"], "Early" in by),
    (["SubOnly", "NoUse", "Skill", "Bash"], 0, 1, 1, 1, False))
chk("V6 candidata a tool = só NoUse; SubOnly (zero no Mayor, usada por subagente) fica à parte; custo das carregadas Bash 27 + NoUse 19 + SubOnly 20",
    ([x["name"] for x in d["cand_tools"]], [x["name"] for x in d["held_tools"]], d["tokens_tools_loaded"]), (["NoUse"], ["SubOnly"], 66))
rc, out, err = cli(P6)
chk("V6 texto: cabeçalho com os arquivos de subagente, as seções 'NÃO candidatas' e a candidata de skill", (rc,
    "sessões LIDAS no escopo: 1 (papel por beacon: 1, por diretório: 0) + 2 arquivo(s) de subagente delas" in out,
    "zero uso no Mayor E nos subagentes dele, em TODAS as 1 sessões lidas (+ 2 arquivos de subagente), leitura completa" in out,
    "NÃO candidatas — zero uso no Mayor mas USADAS por subagente dele" in out and "SubOnly×1" in out,
    "NÃO candidatas — zero uso no Mayor na janela, mas citadas em invoked_skills" in out and "s-a (invoked em 1 sessões, subag. ×0), s-f (invoked em 0 sessões, subag. ×1)" in out,
    "skills (1, ≈ 4 tokens de listagem)" in out, "- s-g [~4 tokens]" in out), (0,) + (True,) * 6)

# ── V7: só deltas (sem listagem inicial) NÃO viram tabela: a skill fica 'não medida' e nenhuma skill é candidata; as tools seguem medidas ──
P7 = W + "/v7"
put(P7, M, "d1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105, T_NOUSE),
                        LST("2026-12-08T10:00:02Z", False, [("s-z", "- s-z: z")]), SL("s-z"), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P7, M, "d2.jsonl", [U("2026-12-08T11:00:00Z", "<artifact-content-authored-by-others/> resumo"), LST("2026-12-08T11:00:01Z", None, [("s-y", "- s-y: y")]),   # sem isInitial: inteira ou parcial?
                        A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
put(P7, M, "d3.jsonl", [U("2026-12-08T12:00:00Z", "<artifact-content-authored-by-others/> resumo"), A("2026-12-08T12:01:00Z", [TU("b3", "Bash")], "b3")])   # sem nenhum registro de listagem
rc, out, err = cli(P7, "--json"); d = JL(out)
chk("V7 as tools seguem medidas e completas (rc 0, NoUse candidata); a skill NÃO: sem tabela, sem candidata, sem custo, com o motivo de cada sessão contado",
    (rc, d["complete"], d["skills_measurable"], d["skills"], d["cand_skills"], d["held_skills"], d["tokens_skill_listing"], [x["name"] for x in d["cand_tools"]], d["skill_listing_unmeasured_sessions"]),
    (0, True, False, [], [], [], None, ["NoUse"], {"só deltas (isInitial=false), sem listagem inicial na sessão": 1, "registro sem isInitial (inteira ou parcial?), sem listagem inicial": 1, "nenhum registro skill_listing": 1}))
chk("V7 o uso de skill continua medido (sem custo) em skills_used_unlisted e NÃO é chamado de 'fora da listagem'", (d["skills_used_unlisted"], d["skills_outside_listing"]), ([{"name": "s-z", "calls": 1, "sessions": 1}], []))
rc, out, err = cli(P7)
chk("V7 texto: 'listagem NÃO medida', os motivos e 'skills: nenhuma candidata declarada'; não imprime tabela de skills", (rc, "== SKILLS: listagem NÃO medida" in out, "só deltas (isInitial=false), sem listagem inicial na sessão ×1" in out,
    "skills: nenhuma candidata declarada — a listagem de skills NÃO foi medida" in out, "== SKILLS na listagem" in out, "usos de skill medidos (sem custo): s-z×1" in out), (0, True, True, True, False, True))

# ── V8: a listagem tem de bater com `names`/`skillCount`; inicial incoerente ou delta incoerente depois dela = NÃO medida (nunca a tabela de um parse furado) ──
P8 = W + "/v8"
put(P8, M, "k1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:00Z", BASH105), LST("2026-12-08T10:00:01Z", True, [("s-a", "- s-a: a"), ("s-b", "- s-b: b")], names=["s-a", "s-b", "s-sumida"], skillCount=3),
                        A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])                                    # names cita s-sumida que o content não traz
put(P8, M, "k2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), LST("2026-12-08T11:00:01Z", True, [("s-a", "- s-a: a")]), LST("2026-12-08T11:00:02Z", False, [("s-b", "- s-b: b")], skillCount=9),
                        A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])                                    # o delta diz skillCount 9 com 1 nome: incoerente
put(P8, M, "k3.jsonl", [U("2026-12-08T12:00:00Z", "[gascity] gastown.mayor • x"), dict(LST("2026-12-08T12:00:01Z", True, [("s-a", "- s-a: a")]), timestamp=None),   # listagem SEM data: não dá para ordenar → some
                        A("2026-12-08T12:01:00Z", [TU("b3", "Bash")], "b3")])
rc, out, err = cli(P8, "--json"); d = JL(out)
chk("V8 nenhuma das 3 sessões tem listagem medida: skill NÃO medida, cada motivo contado; tools completas",
    (rc, d["complete"], d["skills_measurable"], d["skills"], d["cand_skills"], d["skill_listing_unmeasured_sessions"]),
    (0, True, False, [], [], {"listagem inicial não bate com names/skillCount": 1, "delta não bate com names/skillCount": 1, "nenhum registro skill_listing": 1}))
P8b = W + "/v8b"; put(P8b, M, "k1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), LST("2026-12-08T10:00:01Z", True, [("s-a", "- s-a: a")]), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P8b, M, "k2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), LST("2026-12-08T11:00:01Z", True, [("s-a", "- s-a: a"), ("s-b", "- s-b: b")], names=None), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
rc, out, err = cli(P8b, "--json"); d = JL(out)
chk("V8b uma sessão com listagem medida basta para a tabela (a incoerente só é contada); sem `names` não há como conferir e vale como NÃO medida",
    (d["skills_measurable"], [x["name"] for x in d["skills"]], d["skill_listing_unmeasured_sessions"]), (True, ["s-a"], {"listagem inicial não bate com names/skillCount": 1}))
rc, out, err = cli(P8b)
chk("V8b texto: avisa que a listagem vem da sessão que a trouxe medida e quantas não", "a listagem vem da sessão mais recente que a trouxe medida; não medida em listagem inicial não bate com names/skillCount ×1" in out, True)

# ── V9: transcrito só com eventos SEM timestamp: o uso conta (nunca esconde um uso) e a sessão entra na janela ──
P9 = W + "/v9"
put(P9, M, "u1.jsonl", [{"type": "user", "message": {"content": "[gascity] gastown.mayor • x"}}, SHAPE("2026-12-08T13:00:00Z", BASH105), {"type": "assistant", "message": {"id": "z1", "content": [TU("z1", "Bash")]}},
                        {"type": "user", "uuid": "uz", "message": {"content": "<command-name>/s-q</command-name>"}},
                        A("2026-12-08T13:00:01Z", [{"type": "tool_use", "id": "n2", "input": {}}], "w2")])   # tool_use SEM nome: rótulo explícito (não vira None nem derruba a ordenação)
rc, out, err = cli(P9, "--json"); d = JL(out)
chk("V9 sessão sem data (+1 registro datado): lida (1), dentro da janela por ter uso sem data, 2 eventos sem data contados; Bash 1 uso, /s-q 1 uso, tool sem nome 1 uso com rótulo",
    (rc, d["complete"], d["sessions_read"], d["out_of_window"], d["undated_events"], {x["name"]: x["calls"] for x in d["tools"]}, [(x["name"], x["calls"]) for x in d["skills_used_unlisted"]]),
    (0, True, 1, 0, 2, {"Bash": 1, "(tool sem nome)": 1}, [("s-q", 1)]))
P9b = W + "/v9b"
put(P9b, M, "u1.jsonl", [{"type": "user", "message": {"content": "[gascity] gastown.mayor • x"}}, {"type": "assistant", "message": {"id": "z1", "content": [TU("z1", "Bash")]}}])
rc, out, err = cli(P9b, "--json"); d = JL(out)
chk("V9b transcrito SÓ com eventos sem data: o uso não some (a sessão entra: 1 lida, Bash 1 uso, 1 evento sem data) — antes caía em 'sem evento na janela' levando o uso junto; sem nenhum schema as tools ficam NÃO medidas (rc 2, leitura completa)",
    (rc, d["complete"], d["tools_measurable"], d["sessions_read"], d["out_of_window"], d["undated_events"], {x["name"]: x["calls"] for x in d["tools"]}), (2, True, False, 1, 0, 1, {"Bash": 1}))

P9c = W + "/v9c"
put(P9c, M, "c1.jsonl", [{"type": "user", "message": {"content": "[gascity] gastown.mayor • x"}}, {"type": "user", "uuid": "uq", "message": {"content": "<command-name>/s-q</command-name>"}}])      # só um /comando sem data
put(P9c, M, "c2.jsonl", [{"type": "user", "message": {"content": "[gascity] gastown.mayor • x"}}, {"type": "attachment", "uuid": "um", "attachment": {"type": "skill_mention", "skillName": "s-m"}}])   # só uma @menção sem data
rc, out, err = cli(P9c, "--json"); d = JL(out)
chk("V9c /comando e @menção SEM data, cada um sozinho no transcrito: os dois usos contam e as 2 sessões entram (1 evento sem data cada)",
    (rc, d["complete"], d["sessions_read"], d["out_of_window"], d["undated_events"], [(x["name"], x["calls"]) for x in d["skills_used_unlisted"]]), (2, True, 2, 0, 2, [("s-m", 1), ("s-q", 1)]))   # rc 2: sem schema as tools não são medidas

# ── V11: registro de uso de skill SEM nome legível (@menção sem skillName / invoked_skills com item sem nome ou lista que não é lista) não é atribuível: o transcrito vira ILEGÍVEL ──
P11 = W + "/v11"
put(P11, M, "m1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), ATT("2026-12-08T10:01:00Z", type="skill_mention", skillName="")])
put(P11, M, "m2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), ATT("2026-12-08T11:01:00Z", type="invoked_skills", skills=[{"name": "s-a"}, {"name": ""}, "lixo"])])
put(P11, M, "m3.jsonl", [U("2026-12-08T12:00:00Z", "[gascity] gastown.mayor • x"), ATT("2026-12-08T12:01:00Z", type="invoked_skills", skills="s-a")])
put(P11, M, "m4.jsonl", [U("2026-12-08T13:00:00Z", "[gascity] gastown.mayor • x"), ATT("2026-12-06T13:01:00Z", type="skill_mention", skillName="")])   # a menção sem nome é de ANTES da janela: não importa
rc, out, err = cli(P11, "--json"); d = JL(out)
chk("V11 três sessões ilegíveis (menção sem nome; 2 itens sem nome legível em invoked_skills; lista que não é lista); a de antes da janela segue legível; nenhuma candidata",
    (rc, d["complete"], d["sessions_read"], sorted(d["unreadable_in_scope"]), d["cand_tools"], d["cand_skills"]),
    (2, False, 1, [["town-hq--gc-agents-mayor/m1.jsonl", "1 registro(s) skill_mention/invoked_skills sem nome legível (uso não atribuível)"],
                   ["town-hq--gc-agents-mayor/m2.jsonl", "2 registro(s) skill_mention/invoked_skills sem nome legível (uso não atribuível)"],
                   ["town-hq--gc-agents-mayor/m3.jsonl", "1 registro(s) skill_mention/invoked_skills sem nome legível (uso não atribuível)"]], [], []))

# ── V10: arquivo de SUBAGENTE ilegível/vazio faz a sessão inteira ILEGÍVEL (sem ele não se sabe se o subagente usou a tool): nunca zero uso ──
P10 = W + "/v10"
put(P10, M, "u2.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T10:01:00Z", [TU("c1", "Bash")], "c1")])
put(P10, M, "u3.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T11:01:00Z", [TU("c2", "Bash")], "c2")])
put(P10, M, "u4.jsonl", [U("2026-12-08T12:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T12:01:00Z", [TU("c3", "Bash")], "c3")])
put(P10, M + "/u2/subagents", "agent-bad.jsonl", [A("2026-12-08T10:02:00Z", [TU("s1", "Workflow")], "s1", isSidechain=True), "{isto não é json"])
os.makedirs(P10 + "/" + M + "/u3/subagents", exist_ok=True); open(P10 + "/" + M + "/u3/subagents/agent-empty.jsonl", "w").close()
put(P10, M + "/u4/subagents", "agent-ok.jsonl", [{"type": "user", "timestamp": "2026-12-08T12:02:00Z", "isSidechain": True, "message": {"content": "x"}}, "[1, 2]"])   # registro que não é objeto
rc, out, err = cli(P10, "--json"); d = JL(out)
chk("V10 três sessões ilegíveis pelo subagente (linha corrompida / vazio / registro que não é objeto), cada uma com motivo; nenhuma candidata; o uso do Workflow no arquivo corrompido não entra",
    (rc, d["complete"], d["sessions_read"], sorted(d["unreadable_in_scope"]), d["cand_tools"], d["cand_skills"]),
    (2, False, 0, [["town-hq--gc-agents-mayor/u2.jsonl", "subagente agent-bad.jsonl: linha JSON ilegível"], ["town-hq--gc-agents-mayor/u3.jsonl", "subagente agent-empty.jsonl: nenhum registro (arquivo vazio)"],
                   ["town-hq--gc-agents-mayor/u4.jsonl", "subagente agent-ok.jsonl: registro que não é objeto"]], [], []))

# ── V12: o APELIDO da listagem credita o uso ('- ship-local (ship): …' e o Mayor digita /ship) ──
# Erro real (gate 2/3): o parse jogava o apelido fora, então /ship dava ship-local com 0 usos e ele saía como CANDIDATA A CORTE com 'leitura completa' (cortaria uma skill em uso).
P12 = W + "/v12"
put(P12, M, "al.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                         LST("2026-12-08T10:00:02Z", True, [("ship-local", "- ship-local (ship): On GitHub"), ("core.gc-agents", "- core.gc-agents (gc-agents): Managing"), ("idle", "- idle (idl, ocioso): i"), ("plain", "- plain: p")]),
                         SL("ship"), A("2026-12-08T10:05:00Z", [TU("a1", "Skill", {"skill": "gc-agents"})], "a1"), A("2026-12-08T10:06:00Z", [TU("a2", "Bash")], "a2")])
rc, out, err = cli(P12, "--json"); d = JL(out)
sk = collections.defaultdict(Dd, {x["name"]: x for x in d["skills"]})
chk("V12 /ship credita ship-local (apelido) e a Skill 'gc-agents' credita core.gc-agents UMA vez (apelido e sufixo batem: sem contar em dobro); nenhuma skill 'fora da listagem'",
    ([(n, sk[n]["calls"], sk[n]["via_slash"], sk[n]["via_skill"], sk[n]["sessions"]) for n in ("ship-local", "core.gc-agents")], d["skills_outside_listing"], d["skills_unattributed"], d["skills_trusted"]),
    ([("ship-local", 1, 1, 0, 1), ("core.gc-agents", 1, 0, 1, 1)], [], [], True))
chk("V12 controle: a skill COM apelido que ninguém usou continua candidata (o apelido não esconde skill ociosa) — idle e plain; ship-local e core.gc-agents saem da lista de corte",
    ([x["name"] for x in d["cand_skills"]], [(x["name"], x["chars"]) for x in d["skills"] if x["name"] in ("idle", "plain")]), (["idle", "plain"], [("idle", 24), ("plain", 11)]))
P12b = W + "/v12b"       # o apelido digitado por um SUBAGENTE do Mayor também tira a skill da lista de corte (fica 'não candidata')
put(P12b, M, "al2.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), LST("2026-12-08T10:00:02Z", True, [("idle", "- idle (idl, ocioso): i"), ("plain", "- plain: p")]),
                           A("2026-12-08T10:06:00Z", [TU("a2", "Bash")], "a2")])
put(P12b, M + "/al2/subagents", "agent-z.jsonl", [A("2026-12-08T10:07:00Z", [TU("z1", "Skill", {"skill": "ocioso"})], "z1", isSidechain=True)])
rc, out, err = cli(P12b, "--json"); d = JL(out)
chk("V12b o segundo apelido da lista ('ocioso'), usado por subagente, credita idle: ele sai das candidatas e fica em held (subag. 1); plain segue candidata",
    ([x["name"] for x in d["cand_skills"]], [(x["name"], x["sub_calls"]) for x in d["held_skills"]], d["skills_unattributed"]), (["plain"], [("idle", 1)], []))

# ── V13: uso que não casa com NENHUMA skill da listagem (e não é comando nativo) = candidatas de skill NÃO confiáveis (fail-closed) ──
# 'não consegui atribuir o uso' não é 'a skill não foi usada': o nome pode ser uma skill listada por outro nome. Comando nativo (exit, compact…) é ruído conhecido e não derruba nada.
P13 = W + "/v13"
put(P13, M, "un.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105, T_NOUSE), LST("2026-12-08T10:00:02Z", True, [("unused", "- unused: u"), ("alpha", "- alpha: a")]),
                         SL("mystery"), SL("exit"), SL("compact"), SL("alpha"), A("2026-12-08T10:01:00Z", [TU("n1", "Skill", {"skill": ""})], "n1"), A("2026-12-08T10:02:00Z", [TU("n2", "Bash")], "n2")])
rc, out, err = cli(P13, "--json"); d = JL(out)
chk("V13 dois usos sem skill atribuída (/mystery e a Skill sem nome): skill NÃO confiável, nenhuma candidata de skill; exit/compact (nativos) não entram; a leitura e as tools seguem completas (rc 0, NoUse candidata)",
    (rc, d["complete"], d["skills_measurable"], d["skills_trusted"], [(x["name"], x["calls"]) for x in d["skills_unattributed"]], d["cand_skills"], [x["name"] for x in d["cand_tools"]]),
    (0, True, True, False, [("(Skill sem nome)", 1), ("mystery", 1)], [], ["NoUse"]))
chk("V13 a tabela de skills continua (medida), os usos fora da listagem aparecem, e 'unused' NÃO vira candidata",
    ([x["name"] for x in d["skills"]], [(x["name"], x["calls"]) for x in d["skills_outside_listing"]]), (["unused", "alpha"], [("(Skill sem nome)", 1), ("compact", 1), ("exit", 1), ("mystery", 1)]))
rc, out, err = cli(P13)
chk("V13 texto: 'N uso(s) sem skill atribuída (…): candidatas de skill NÃO confiáveis', sem lista de candidatas de skill, e nada cortado",
    (rc, "skills: nenhuma candidata declarada — 2 uso(s) sem skill atribuída ((Skill sem nome)×1, mystery×1): candidatas de skill NÃO confiáveis" in out,
     "skillOverrides" in out, "- unused [" in out, "NADA FOI CORTADO e nenhuma config foi tocada. O corte é do Mayor." in out), (0, True, False, False, True))
P13b = W + "/v13b"      # nome só em invoked_skills (presença) que não casa com nada: também derruba a confiança
put(P13b, M, "un2.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), LST("2026-12-08T10:00:02Z", True, [("unused", "- unused: u")]),
                           ATT("2026-12-08T10:01:00Z", type="invoked_skills", skills=[{"name": "ghost", "path": "x", "content": "x"}]), A("2026-12-08T10:02:00Z", [TU("n2", "Bash")], "n2")])
rc, out, err = cli(P13b, "--json"); d = JL(out)
chk("V13b 'ghost' só em invoked_skills e fora da listagem: não confiável, sem candidata (1 sessão de invoked)", (d["skills_trusted"], [(x["name"], x["invoked_sessions"]) for x in d["skills_unattributed"]], d["cand_skills"]), (False, [("ghost", 1)], []))

# ── V14: tools NÃO medidas (nenhum schema e nenhuma linha da listagem diferida lidos) ≠ 'medi e não há nada para cortar' ──
# Erro real (gate 2/3): sem api-request-shape o relatório dizia 'total das carregadas ≈ 0 tokens', 'leitura completa', rc 0 — igual a um corte sem ganho.
P14 = W + "/v14"
put(P14, M, "nt.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), LST("2026-12-08T10:00:02Z", True, [("unused", "- unused: u")]), A("2026-12-08T10:02:00Z", [TU("n2", "Bash")], "n2")])
rc, out, err = cli(P14, "--json"); d = JL(out)
chk("V14 --json: tools_measurable false, rc 2, nenhuma candidata de tool (a skill segue medida e candidata)",
    (rc, d["complete"], d["tools_measurable"], d["cand_tools"], [x["name"] for x in d["cand_skills"]], [(x["name"], x["calls"], x["kind"], x["tokens"]) for x in d["tools"]]), (2, True, False, [], ["unused"], [("Bash", 1, "não medida", None)]))
rc, out, err = cli(P14)
chk("V14 texto: o título da tabela e a seção de candidatas dizem 'schemas NÃO medidos', não imprimem total nem 'tools carregadas/avulsas', e o exit é 2",
    (rc, "total das carregadas custo NÃO medido (nenhum schema nem linha da listagem diferida foi lido" in out, "  tools: schemas NÃO medidos — nenhum api-request-shape nem deferred_tools_delta foi lido" in out,
     "tools carregadas/avulsas" in out, "≈ 0 tokens" in out, "- unused [" in out, "NADA FOI CORTADO e nenhuma config foi tocada. O corte é do Mayor." in out), (2, True, True, False, False, True, True))
P14b = W + "/v14b"     # só a listagem diferida (sem api-request-shape) JÁ é medida: uma entrada lida basta
put(P14b, M, "nd.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), DELTA("2026-12-08T10:00:01Z", addedNames=["mcp__srv__a"], addedLines=["mcp__srv__a"]), A("2026-12-08T10:02:00Z", [TU("n2", "Bash")], "n2")])
rc, out, err = cli(P14b, "--json"); d = JL(out)
chk("V14b uma linha da listagem diferida lida = tools medidas (rc 0): a adiada sem uso é candidata", (rc, d["tools_measurable"], [x["name"] for x in d["cand_tools"]]), (0, True, ["mcp__srv__a"]))

# ── V15: a listagem diferida vale pela DATA entre sessões (retirada numa sessão mais nova tira a tool; adição mais nova a devolve), qualquer que seja a ordem dos arquivos ──
# Erro real (gate 2/3, baixo): dict.update na ordem do glob + retirada só dentro da sessão = tool retirada numa sessão mais nova continuava 'adiada' e virava candidata a um deny já inútil.
P15 = W + "/v15"
put(P15, M, "b-old.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), DELTA("2026-12-08T10:00:02Z", addedNames=["ToolX", "ToolY", "ToolR"], addedLines=["ToolX", "ToolY", "ToolR"]),
                            A("2026-12-08T10:01:00Z", [TU("o1", "Bash")], "o1")])
put(P15, M, "a-new.jsonl", [U("2026-12-09T10:00:00Z", "<artifact-content-authored-by-others/> resumo"), SHAPE("2026-12-09T10:00:01Z", BASH105), DELTA("2026-12-09T10:00:02Z", addedNames=["ToolZ", "ToolR"], addedLines=["ToolZ", "ToolR"], removedNames=["ToolX"]),
                            A("2026-12-09T10:01:00Z", [TU("o2", "Bash")], "o2")])
put(P15, M, "c-mid.jsonl", [U("2026-12-08T20:00:00Z", "<artifact-content-authored-by-others/> resumo"), SHAPE("2026-12-08T20:00:01Z", BASH105), DELTA("2026-12-08T20:00:02Z", removedNames=["ToolR"]),
                            A("2026-12-08T20:01:00Z", [TU("o3", "Bash")], "o3")])
rc, out, err = cli(P15, "--json"); d = JL(out)
chk("V15 ToolX retirada na sessão mais NOVA (a-new, lida ANTES da antiga) fica fora; ToolR retirada numa sessão do meio e ADICIONADA de novo na mais nova fica; ToolY e ToolZ ficam",
    sorted(x["name"] for x in d["tools"] if x["kind"] == "adiada"), ["ToolR", "ToolY", "ToolZ"])

# ── V16: --chars-per-token inválido = erro de uso (exit 2), nunca um ZeroDivisionError no meio do relatório nem tokens negativos ──
r16 = {v: cli(P1, "--chars-per-token", v) for v in ("0", "-4", "nan", "inf", "abc")}
chk("V16 0, negativo, NaN, infinito e texto são recusados no argparse (exit 2, mensagem nomeando a opção) e não imprimem relatório", {v: (r[0], "chars-per-token" in r[2], "Traceback" in r[2], r[1] == "") for v, r in r16.items()},
    {v: (2, True, False, True) for v in r16})

# ── V17: registro de CONTEXTO (schema/listagem/linha diferida) sem timestamp não dá para ordenar: fica de fora, mas é CONTADO e dito (não some calado) ──
P17 = W + "/v17"
put(P17, M, "ud.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), dict(SHAPE("x", T_WF), timestamp=None),
                         dict(LST("x", True, [("s-a", "- s-a: a")]), timestamp=None), dict(DELTA("x", addedNames=["mcp__srv__a"], addedLines=["a"]), timestamp=None), A("2026-12-08T10:02:00Z", [TU("n2", "Bash")], "n2")])
rc, out, err = cli(P17, "--json"); d = JL(out)
chk("V17 3 registros de contexto sem data ficam fora (Workflow e mcp__srv__a não aparecem) e são contados", (d["undated_context_records"], sorted(x["name"] for x in d["tools"])), (3, ["Bash"]))
rc, out, err = cli(P17)
chk("V17 texto: o cabeçalho avisa 'registros de schema/listagem sem timestamp IGNORADOS 3'", "registros de schema/listagem sem timestamp IGNORADOS 3" in out, True)

# ── V18..V23 (ga-n63u2k2): os 4 RAROS que o gate deixou na ga-nx5cqvk.7.1. A REPRODUÇÃO travada é pool-preamble-measure-ga-n63u2k2.repro.selftest.py (o contrato de cada um, na classe toda);
# aqui os casos que ela não cobre (dedup, o que segue ignorado, contagens e textos exatos, o irmão da classe em collect_usage) e, no V23, o essencial dela de novo. Pasta sem permissão: o teste PULA (e diz) onde o root a lista.
import atexit
LOCKED, SKIPS = [], []
atexit.register(lambda: [os.chmod(p, 0o700) for p in LOCKED if os.path.exists(p)])        # devolve a permissão antes de o `rm -rf "$W"` do trap
def lock_dir(p):
    os.chmod(p, 0); LOCKED.append(p)
    try: os.listdir(p)
    except PermissionError: return True
    return False                                                                           # lista mesmo assim (root, ou FS que ignora o modo): o chamador pula o caso

# V18 (F1): turno de SUBAGENTE gravado INLINE no arquivo do Mayor é uso de SUBAGENTE. Erro real (RARO do gate): era descartado sem contar em lugar nenhum e a tool/skill usada só por ele
# lia 'zero uso no Mayor E nos subagentes' = candidata a corte. Aqui: a dedup contra o arquivo do subagente (mesmo id de bloco = 1) e o que continua IGNORADO no sidechain.
P18 = W + "/v18"
put(P18, M, "i1.jsonl", [
    U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105, T_GREP, T_NOUSE), LST("2026-12-08T10:00:02Z", True, [("s-a", "- s-a: a"), ("s-b", "- s-b: b")]),
    A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1"),
    A("2026-12-08T10:02:00Z", [TU("i1", "Grep")], "i1", isSidechain=True), A("2026-12-08T10:02:00Z", [TU("i1", "Grep")], "i1", isSidechain=True),     # o MESMO bloco duas vezes: conta 1
    A("2026-12-08T10:02:01Z", [TU("i2", "Skill", {"skill": "s-a"})], "i2", isSidechain=True),
    U("2026-12-08T10:03:00Z", "<command-name>/s-b</command-name>", isSidechain=True, uuid="sc-slash"),                                          # /comando de sidechain: NÃO credita s-b
    dict(ATT("2026-12-08T10:03:01Z", type="skill_mention", skillName="s-b"), isSidechain=True, uuid="sc-mention"),                              # @menção de sidechain: idem
    dict(SHAPE("2026-12-08T10:03:02Z", T("SideOnly", "s" * 10)), isSidechain=True)])                                                            # schema de sidechain: NÃO é do contexto do Mayor
put(P18, M + "/i1/subagents", "agent-x.jsonl", [
    U("2026-12-08T10:04:00Z", "tarefa", isSidechain=True),
    A("2026-12-08T10:02:00Z", [TU("i1", "Grep")], "i1", isSidechain=True),            # o mesmo bloco i1 que já está inline: NÃO conta de novo
    A("2026-12-08T10:04:01Z", [TU("f2", "Grep")], "f2", isSidechain=True)])           # outro bloco: conta
rc, out, err = cli(P18, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]}); sk = collections.defaultdict(Dd, {x["name"]: x for x in d["skills"]})
chk("V18 Grep: o bloco inline repetido e o MESMO bloco no arquivo do subagente contam 1, o bloco f2 só do arquivo +1 = 2 de subagente e 0 do Mayor; a Skill inline (s-a) também é de subagente",
    (rc, d["complete"], by["Grep"]["calls"], by["Grep"]["sub_calls"], by["Grep"]["sessions"], by["Skill"]["calls"], by["Skill"]["sub_calls"], d["subagent_files_read"]), (0, True, 0, 2, 0, 0, 1, 1))
chk("V18 candidatas: só NoUse (tool) e s-b (skill); Grep e s-a ficam em held (uso de subagente); /s-b e @s-b de SIDECHAIN não creditam s-b, e o schema de sidechain (SideOnly) não entra na tabela",
    ([x["name"] for x in d["cand_tools"]], [x["name"] for x in d["held_tools"]], [x["name"] for x in d["cand_skills"]], [x["name"] for x in d["held_skills"]],
     sk["s-a"]["sub_calls"], sk["s-a"]["calls"], (sk["s-b"]["calls"], sk["s-b"]["sub_calls"]), "SideOnly" in [x["name"] for x in d["tools"]]),
    (["NoUse"], ["Grep"], ["s-b"], ["s-a"], 1, 0, (0, 0), False))
P18b = W + "/v18b"      # o ÚNICO evento do transcrito na janela é um uso inline SEM data: a sessão entra (nunca esconde um uso), como o uso sem data do Mayor
put(P18b, M, "o1.jsonl", [U("2026-12-01T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-01T10:00:01Z", BASH105, T_GREP),
                          {"type": "assistant", "isSidechain": True, "message": {"id": "u", "content": [TU("u1", "Grep")]}}])
rc, out, err = cli(P18b, "--json"); d = JL(out)
chk("V18b sessão cujo único evento na janela é um uso inline SEM data: lida (1), não 'fora da janela' (0), 1 evento sem data; Grep = de subagente (held), Bash sem uso em lugar nenhum = candidata",
    (rc, d["sessions_read"], d["out_of_window"], d["undated_events"], [x["name"] for x in d["held_tools"]], [x["name"] for x in d["cand_tools"]]), (0, 1, 0, 1, ["Grep"], ["Bash"]))

# V19 (F2): entrada/registro de schema que NÃO se leu é CONTADO e deixa o total das carregadas como LIMITE INFERIOR. Erro real (RARO do gate): era pulado calado e o total saía dito exato.
P19 = W + "/v19"
put(P19, M, "h1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"),
                         SHAPE("2026-12-08T10:00:01Z", BASH105, "lixo", {"name": ""}),                                          # 2 entradas ilegíveis num registro bom
                         {"type": "api-request-shape", "timestamp": "2026-12-08T10:00:02Z", "shape": "lixo"},                   # registro inteiro que não é objeto (1)
                         {"type": "api-request-shape", "timestamp": "2026-12-08T10:00:03Z", "shape": {"tools": 5}},             # `tools` que não é lista (1)
                         {"type": "api-request-shape", "timestamp": "2026-12-08T10:00:04Z", "shape": {"tools": []}},            # lista vazia: um registro sem tools (nada ilegível nele), NÃO conta
                         {"type": "api-request-shape", "timestamp": "2026-12-10T00:00:00Z", "shape": "lixo"},                   # EXATAMENTE em --until: fora do escopo, NÃO conta
                         dict(SHAPE("x", "lixo"), timestamp=None),                                                              # sem data: vai para o contador de contexto sem data, NÃO para este
                         A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P19, "--json"); d = JL(out)
chk("V19 4 puladas (2 entradas + shape texto + tools número); `tools: []`, o registro em --until e o sem data não contam; total = só a Bash legível (27) e é LIMITE INFERIOR sem nenhuma tool 'não medida'",
    (rc, d["shape_entries_skipped"], d["undated_context_records"], d["tokens_tools_loaded"], d["tokens_tools_loaded_is_lower_bound"], d["tokens_tools_loaded_unmeasured"]), (0, 4, 1, 27, True, []))
rc, out, err = cli(P19)
chk("V19 texto: só entradas puladas (nenhuma tool sem custo) diz '(LIMITE INFERIOR: 4 entrada(s) de schema ilegível(is), puladas sem custo lido)'",
    "total das carregadas ≥ 27 tokens (LIMITE INFERIOR: 4 entrada(s) de schema ilegível(is), puladas sem custo lido)" in out, True)

# V20 (F3): deferred_tools_delta torto = transcrito ILEGÍVEL. Erro real (RARO do gate): item não-hasheável estourava TypeError (a execução inteira morria), número/null estouravam na ordenação e ''/texto no lugar da lista viravam 'tools' de nome lixo.
P20 = W + "/v20"
put(P20, M, "g1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), DELTA("2026-12-08T10:00:02Z", addedNames=[["x"]]),
                         DELTA("2026-12-08T10:00:03Z", removedNames="Gone"), DELTA("2026-12-08T10:00:04Z", addedNames=["ok"], addedLines=["ok"]), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P20, M, "g2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T11:00:01Z", BASH105), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])      # outra sessão, boa
rc, out, err = cli(P20, "--json"); d = JL(out)
chk("V20 dois deltas tortos na MESMA sessão = UM transcrito ILEGÍVEL (a contagem e a causa no motivo); a outra sessão segue lida; rc 2 e nenhuma candidata",
    (rc, d["complete"], d["sessions_read"], d["unreadable_in_scope"], d["cand_tools"], d["cand_skills"]),
    (2, False, 1, [["town-hq--gc-agents-mayor/g1.jsonl", "2 registro(s) deferred_tools_delta com nome de tool ilegível (a listagem diferida não é atribuível)"]], [], []))
P20b = W + "/v20b"
put(P20b, M, "g3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), dict(DELTA("x", addedNames=[["x"]]), timestamp=None), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P20b, "--json"); d = JL(out)
chk("V20b delta torto SEM data não dá para ordenar: fica de fora e é CONTADO como registro de contexto sem data (não torna o transcrito ILEGÍVEL)", (rc, d["complete"], d["undated_context_records"], d["unreadable_in_scope"]), (0, True, 1, []))
P20c = W + "/v20c"      # o contrato de addedLines que JÁ valia segue: linha que não é texto ou lista de outro tamanho = custo NÃO medido (None), nunca o tamanho do nome; campos null = vazio legítimo
put(P20c, M, "g4.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a", "mcp__srv__b"], addedLines=[5, "mcp__srv__b"]),
                          DELTA("2026-12-08T10:00:03Z", addedNames=["mcp__srv__c", "mcp__srv__d"], addedLines=["mcp__srv__c"]),
                          DELTA("2026-12-08T10:00:04Z", addedNames=None, addedLines=None, removedNames=["mcp__srv__x"]), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P20c, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V20c a: linha não-texto = None; b: 'mcp__srv__b'+1 = 12; c e d: lista mais curta que os nomes = None nos dois; removedNames de tool que nunca entrou não aparece; leitura completa (rc 0)",
    (rc, d["complete"], [(n, by[n]["kind"], by[n]["chars"]) for n in ("mcp__srv__a", "mcp__srv__b", "mcp__srv__c", "mcp__srv__d")], "mcp__srv__x" in by),
    (0, True, [("mcp__srv__a", "adiada", None), ("mcp__srv__b", "adiada", 12), ("mcp__srv__c", "adiada", None), ("mcp__srv__d", "adiada", None)], False))

# V21 (F4): a pasta de subagentes lista com os MESMOS nomes do glob '*.jsonl' de antes (só .jsonl, sem ponto na frente); a que existe e não lista é ILEGÍVEL, com a causa no motivo.
# Erro real (RARO do gate): glob.glob engole o OSError e lia a pasta que não lista como '0 arquivos de subagente' = zero uso.
def v21_session(P, name):
    put(P, M, name + ".jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105, T_GREP), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
P21 = W + "/v21"; v21_session(P21, "z1")
put(P21, M + "/z1/subagents", "agent-ok.jsonl", [A("2026-12-08T10:02:00Z", [TU("z1", "Grep")], "z1", isSidechain=True)])
put(P21, M + "/z1/subagents", ".oculto.jsonl", ["{isto não é json"])      # ponto na frente: o glob nunca o listou
put(P21, M + "/z1/subagents", "notas.txt", ["{isto não é json"])          # não é .jsonl
rc, out, err = cli(P21, "--json"); d = JL(out)
chk("V21 só agent-ok.jsonl é lido (o oculto e o .txt ficam fora, como no glob): 1 arquivo, Grep de subagente, leitura completa", (rc, d["complete"], d["subagent_files_read"], [x["name"] for x in d["held_tools"]], d["unreadable_in_scope"]), (0, True, 1, ["Grep"], []))
P21b = W + "/v21b"; v21_session(P21b, "z2"); os.makedirs(P21b + "/" + M + "/z2/subagents/agent-d.jsonl")
rc, out, err = cli(P21b, "--json"); d = JL(out)
chk("V21b um DIRETÓRIO com nome de arquivo de subagente: o open falha = ILEGÍVEL (como antes), com a causa", (rc, d["complete"], d["unreadable_in_scope"]), (2, False, [["town-hq--gc-agents-mayor/z2.jsonl", "subagente agent-d.jsonl: não leu (IsADirectoryError)"]]))
P21c = W + "/v21c"; v21_session(P21c, "z3"); os.makedirs(P21c + "/" + M + "/z3"); open(P21c + "/" + M + "/z3/subagents", "w").write("isto não é uma pasta\n")
rc, out, err = cli(P21c, "--json"); d = JL(out)
chk("V21c `subagents` é um ARQUIVO: ILEGÍVEL com a causa exata (antes: 0 arquivos = zero uso); sem candidatas", (rc, d["complete"], d["unreadable_in_scope"], d["cand_tools"]),
    (2, False, [["town-hq--gc-agents-mayor/z3.jsonl", "subagentes: pasta existe e não lista (NotADirectoryError)"]], []))
P21d = W + "/v21d"; v21_session(P21d, "z4"); os.makedirs(P21d + "/" + M + "/z4/subagents")
if lock_dir(P21d + "/" + M + "/z4/subagents"):
    rc, out, err = cli(P21d, "--json"); d = JL(out)
    chk("V21d `subagents` com modo 000: ILEGÍVEL com a causa exata (PermissionError)", (rc, d["complete"], d["unreadable_in_scope"]), (2, False, [["town-hq--gc-agents-mayor/z4.jsonl", "subagentes: pasta existe e não lista (PermissionError)"]]))
else: SKIPS.append("V21d")
P21e = W + "/v21e"; v21_session(P21e, "z5"); os.makedirs(P21e + "/" + M + "/z5"); put(W, "v21e-real", "agent-l.jsonl", [A("2026-12-08T10:02:00Z", [TU("z5", "Grep")], "z5", isSidechain=True)])
os.symlink(W + "/v21e-real", P21e + "/" + M + "/z5/subagents")
rc, out, err = cli(P21e, "--json"); d = JL(out)
chk("V21e `subagents` que é link para uma pasta lista como pasta (o glob também seguia o link): 1 arquivo, Grep de subagente", (rc, d["complete"], d["subagent_files_read"], [x["name"] for x in d["held_tools"]]), (0, True, 1, ["Grep"]))

# V22 (irmão de F4, mesma falha em collect_usage): a PASTA DE PROJETO que existe e não lista lia como 'sem transcritos' (o glob engolia o OSError). Agora é ILEGÍVEL, triada pelo
# papel do diretório como um transcrito ilegível: do Mayor = no escopo; sem papel conhecido = papel NÃO verificável (podia ser do Mayor); de outro papel = só contado à parte.
def v22(P, with_dog=False):
    put(P, M, "p1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
    if with_dog: put(P, "-dogs--gc-agents-dogs-gastown-dog-3", "s3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.dog-3 • x"), SHAPE("2026-12-08T10:00:30Z", T_WF), A("2026-12-08T10:01:00Z", [TU("t9", "Workflow")], "o1")])
P22a = W + "/v22a"; v22(P22a); put(P22a, "-Users-athos-x--gc-agents-mayor", "q1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T10:01:00Z", [TU("b9", "Bash")], "q1")])
if lock_dir(P22a + "/-Users-athos-x--gc-agents-mayor"):
    rc, out, err = cli(P22a, "--json"); d = JL(out)
    chk("V22a pasta de projeto do Mayor que não lista: ILEGÍVEL no escopo (causa exata), leitura INCOMPLETA, rc 2, sem candidatas; a outra pasta do Mayor segue lida",
        (rc, d["complete"], d["sessions_read"], d["unreadable_in_scope"], d["cand_tools"]), (2, False, 1, [["-Users-athos-x--gc-agents-mayor"[-24:] + "/*", "pasta de projeto não lista (PermissionError)"]], []))   # o rótulo é os 24 últimos caracteres do nome da pasta + '/*' (a pasta inteira)
else: SKIPS.append("V22a")
P22b = W + "/v22b"; v22(P22b); put(P22b, "-other", "r1.jsonl", [U("2026-12-08T10:00:00Z", "oi sem beacon")])
if lock_dir(P22b + "/-other"):
    rc, out, err = cli(P22b, "--json"); d = JL(out)
    chk("V22b pasta SEM papel conhecido que não lista: papel NÃO verificável (podia ser do Mayor) = leitura INCOMPLETA, visível à parte, não 'no escopo'",
        (rc, d["complete"], d["unreadable_role_unverifiable"], d["unreadable_in_scope"]), (2, False, [["-other/*", "pasta de projeto não lista (PermissionError)"]], []))
else: SKIPS.append("V22b")
P22c = W + "/v22c"; v22(P22c, with_dog=True)
if lock_dir(P22c + "/" + M):
    rc, out, err = cli(P22c, "--roles", "dog", "--json"); d = JL(out)
    chk("V22c --roles dog: a pasta do Mayor que não lista é de OUTRO papel: contada à parte (unreadable_other_dirs), a leitura dos dogs segue completa", (rc, d["complete"], d["sessions_read"], d["unreadable_other_dirs"], d["unreadable_in_scope"]), (0, True, 1, 1, []))
else: SKIPS.append("V22c")
P22d = W + "/v22d"; v22(P22d)
if lock_dir(P22d):
    rc, out, err = cli(P22d)
    chk("V22d a raiz dos transcritos que existe e não lista: falha ALTA (rc != 0, mensagem com a causa), nunca 'SEM AMOSTRA'", (rc != 0, "diretório de transcritos não lista" in err, "PermissionError" in err, "SEM AMOSTRA" in out), (True, True, True, False))
else: SKIPS.append("V22d")
P22e = W + "/v22e"; v22(P22e); open(P22e + "/arquivo-solto", "w").write("x\n"); put(P22e, ".oculta", "h1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T10:01:00Z", [TU("h1", "Workflow")], "h1")])
rc, out, err = cli(P22e, "--json"); d = JL(out)
chk("V22e controle: um arquivo solto na raiz e uma pasta oculta (ponto na frente) seguem FORA, como no glob: não são ILEGÍVEIS, e o uso da pasta oculta não conta", (rc, d["complete"], d["sessions_read"], d["unreadable_in_scope"], d["unreadable_role_unverifiable"], "Workflow" in [x["name"] for x in d["tools"]]), (0, True, 1, [], [], False))
# V23: o essencial do repro travado TAMBÉM aqui — o repro é um arquivo à parte e este selftest é o do script, então ele cobre sozinho: uso inline fora da janela, nome de tool que não é texto,
# nome de delta que não é texto, addedLines que não é lista, delta torto depois de --until.
P23 = W + "/v23"
put(P23, M, "k1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105, T_GREP, {"name": ["x"]}, {"name": 5}, {"name": ""}), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1"),
                         A("2026-12-06T23:59:59Z", [TU("w1", "Grep")], "w1", isSidechain=True),                       # 1 s ANTES da janela: não conta
                         A("2026-12-10T00:00:00Z", [TU("w2", "Grep")], "w2", isSidechain=True)])                     # EXATAMENTE em --until: fora (exclusivo)
rc, out, err = cli(P23, "--json"); d = JL(out)
chk("V23 uso inline antes da janela e em --until não contam (Grep segue candidata, sem subagente); nome de tool lista/número/'' = 3 entradas puladas e nada estoura",
    (rc, d["complete"], [x["name"] for x in d["cand_tools"]], [x["name"] for x in d["held_tools"]], d["shape_entries_skipped"], d["tokens_tools_loaded_is_lower_bound"]), (0, True, ["Grep"], [], 3, True))
for i, (label, fields) in enumerate([("addedNames: item '' (vazio)", dict(addedNames=[""])), ("removedNames: item número", dict(removedNames=[5])), ("addedNames: texto no lugar da lista", dict(addedNames="Lazy")),
                                      ("addedNames: item lista (não hasheável)", dict(addedNames=[["x"]]))]):
    Pd = W + "/v23d%d" % i
    put(Pd, M, "k2.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), DELTA("2026-12-08T10:00:02Z", **fields), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
    rc, out, err = cli(Pd, "--json"); d = JL(out)
    chk("V23 delta com %s: transcrito ILEGÍVEL (rc 2, motivo cita deferred_tools_delta), nenhuma candidata, sem traceback" % label,
        (rc, d["complete"], [("deferred_tools_delta" in w) for _, w in d["unreadable_in_scope"]], d["cand_tools"], "Traceback" in err), (2, False, [True], [], False))
P23e = W + "/v23e"
put(P23e, M, "k3.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a", "mcp__srv__b"], addedLines="xy"),     # addedLines que não é lista: custo NÃO medido nas duas, nunca 2 de um caractere
                          DELTA("2026-12-10T00:00:00Z", addedNames=[["x"]]),                                                # torto EXATAMENTE em --until: fora do escopo, não derruba
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P23e, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V23e addedLines texto = custo não medido (None) nas duas; delta torto em --until fica fora (leitura completa, rc 0)",
    (rc, d["complete"], [(by[n]["kind"], by[n]["chars"]) for n in ("mcp__srv__a", "mcp__srv__b")]), (0, True, [("adiada", None)] * 2))
# V24: a rota nova do sidechain. `tool_uses` assumia `message` objeto e `content` lista: registro assistant torto estourava com traceback (no Mayor já era assim) e o turno de subagente inline,
# que antes era ignorado sem ser lido, passou a chegar nele. Agora o registro assistant que não se lê = transcrito ILEGÍVEL (não se sabe que tool_use ele traz): nunca traceback, nunca 'sem tool_use'.
def v24(P, name, rec, sub=None):
    rows = [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")] + list(rec)
    put(P, M, name + ".jsonl", rows)
    if sub is not None: put(P, M + "/" + name + "/subagents", "agent-m.jsonl", sub)
def AR(ts, msg, **kw): return dict({"type": "assistant", "timestamp": ts, "message": msg}, **kw)          # registro assistant com `message` do jeito que vier
V24_WHY = "1 registro(s) assistant com message/content ilegível (os tool_use dele não se leem)"
V24_CASES = [("assistant do Mayor com message texto", AR("2026-12-08T10:02:00Z", "texto solto")),
             ("assistant SIDECHAIN com message lista", AR("2026-12-08T10:02:00Z", ["x"], isSidechain=True)),
             ("assistant do Mayor com content número", AR("2026-12-08T10:02:00Z", {"id": "m", "content": 5})),
             ("assistant SIDECHAIN com content objeto (um bloco solto, fora de lista)", AR("2026-12-08T10:02:00Z", {"id": "m", "content": {"type": "tool_use", "name": "Grep"}}, isSidechain=True)),
             ("assistant SIDECHAIN SEM data com message texto (conta: nunca esconde um uso)", dict(AR("x", "texto solto", isSidechain=True), timestamp=None))]
for i, (label, rec) in enumerate(V24_CASES):
    Pm = W + "/v24-%d" % i; v24(Pm, "a1", [rec])
    rc, out, err = cli(Pm, "--json"); d = JL(out)
    chk("V24 %s: transcrito ILEGÍVEL (rc 2, motivo exato), sem traceback" % label, (rc, d["complete"], d["unreadable_in_scope"], "Traceback" in err), (2, False, [["town-hq--gc-agents-mayor/a1.jsonl", V24_WHY]], False))
Pm = W + "/v24-dois"; v24(Pm, "a5", [AR("2026-12-08T10:02:00Z", "texto solto"), AR("2026-12-08T10:02:01Z", ["x"], isSidechain=True)])
rc, out, err = cli(Pm, "--json"); d = JL(out)
chk("V24 um registro torto do Mayor e outro do sidechain na MESMA sessão somam no mesmo motivo: 2 registro(s)", (rc, d["unreadable_in_scope"]),
    (2, [["town-hq--gc-agents-mayor/a5.jsonl", V24_WHY.replace("1 registro(s)", "2 registro(s)")]]))
Pm = W + "/v24-sub"; v24(Pm, "a2", [], sub=[AR("2026-12-08T10:02:00Z", "texto solto", isSidechain=True)])
rc, out, err = cli(Pm, "--json"); d = JL(out)
chk("V24 assistant com message texto no arquivo do SUBAGENTE: transcrito ILEGÍVEL com o nome do arquivo e a causa, sem traceback", (rc, d["complete"], d["unreadable_in_scope"], "Traceback" in err),
    (2, False, [["town-hq--gc-agents-mayor/a2.jsonl", "subagente agent-m.jsonl: registro assistant com message/content ilegível"]], False))
Pm = W + "/v24-ok"      # controles: o que NÃO é ilegível — content texto (não tem bloco tool_use), message ausente, content null; e o torto ANTES da janela, no Mayor e no sidechain (só vale o que está no escopo)
v24(Pm, "a3", [AR("2026-12-08T10:02:00Z", {"id": "m", "content": "só texto"}), {"type": "assistant", "timestamp": "2026-12-08T10:02:01Z"},
               AR("2026-12-08T10:02:02Z", {"id": "m2", "content": None}, isSidechain=True), AR("2026-12-06T23:00:00Z", "texto solto"), AR("2026-12-06T23:00:01Z", ["x"], isSidechain=True)])
rc, out, err = cli(Pm, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V24 controles: content texto / message ausente / content null não são ilegíveis, e o torto fora da janela fica fora: leitura completa (rc 0), Bash com 1 uso", (rc, d["complete"], d["unreadable_in_scope"], by["Bash"]["calls"]), (0, True, [], 1))
Pm = W + "/v24-id"      # id de bloco / message.id que não são texto (lista = não hasheável: `key in seen` estourava TypeError): o id segue valendo como chave (dedup incluída), nada some nem derruba;
                        # só o bloco SEM id cai na contagem por posição e no residual 'sem id de bloco'
A4 = AR("2026-12-08T10:02:00Z", {"id": ["m"], "content": [{"type": "tool_use", "id": ["x"], "name": "Grep", "input": {}}]})                       # id de bloco lista
v24(Pm, "a4", [A4, A4,                                                                                                                         # o MESMO bloco duas vezes: conta 1
               AR("2026-12-08T10:02:01Z", {"id": 7, "content": [{"type": "tool_use", "id": 9, "name": "Grep", "input": {}}]}),                  # id de bloco número
               AR("2026-12-08T10:02:02Z", {"id": ["n"], "content": [{"type": "tool_use", "name": "Grep", "input": {}}]})])                      # sem id de bloco, message.id lista: por posição
rc, out, err = cli(Pm, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V24 id de bloco / message.id que não é texto: 3 usos distintos da Grep (o repetido conta 1), sem traceback, leitura completa", (rc, d["complete"], by["Grep"]["calls"], "Traceback" in err), (0, True, 3, False))
rc, out, err = cli(Pm)
chk("V24 texto: o residual 'tool_use sem id de bloco' mostra só o 1 que de fato não tem id", "(1 tool_use sem id de bloco: contadas por posição" in out, True)
# ── V25 (ga-1kt5k6m, lastro hq-mutants): desempates de schema, cabeçalho de eventos, corte de 6 nomes e rótulo de subagente ilegível ──
# O schema MAIS RECENTE de cada tool vale; dentro de uma sessão (shapes em ordem crescente ou decrescente no arquivo) e entre sessões, inclusive num EMPATE de data (a sessão lida por último, em ordem de nome, vence).
# vazio → o comando não imprimiu nada: JL devolve CAIU e o chk acusa; falhou/ilegível → idem (rc != 0 entra na tupla comparada)
P25a = W + "/v25a"
put(P25a, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), SHAPE("2026-12-08T10:00:02Z", BASH113), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25a, "--json"); d = JL(out)
chk("V25a dois shapes da Bash na mesma sessão, o mais novo é o último do arquivo: vale o mais novo (113 caracteres = 29 tokens, não os 27 do antigo)", (rc, d["tokens_tools_loaded"]), (0, 29))
P25b = W + "/v25b"
put(P25b, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:02Z", BASH113), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25b, "--json"); d = JL(out)
chk("V25b os mesmos dois shapes com o mais novo PRIMEIRO no arquivo: o antigo, lido depois, não o substitui (113 caracteres = 29 tokens)", (rc, d["tokens_tools_loaded"]), (0, 29))
P25c = W + "/v25c"
put(P25c, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P25c, M, "w2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH113), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
rc, out, err = cli(P25c, "--json"); d = JL(out)
chk("V25c duas sessões com o shape da Bash no MESMO instante e tamanhos diferentes: a lida por último (w2, 113 caracteres = 29 tokens) vence o empate, não a primeira (27)", (rc, d["tokens_tools_loaded"]), (0, 29))
P25d = W + "/v25d"
put(P25d, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P25d, M, "w2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T09:00:00Z", BASH113), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
rc, out, err = cli(P25d, "--json"); d = JL(out)
chk("V25d o shape MAIS NOVO está na sessão lida primeiro (w1, 27 tokens) e a lida depois (w2) tem um mais antigo: o mais novo vale", (rc, d["tokens_tools_loaded"]), (0, 27))
# cabeçalho: o 1º e o último evento da janela (com eventos) e '-' sem nenhum
rc, out, err = cli(P25a)
chk("V25e cabeçalho com eventos: 'eventos entre <1º> e <último>' com as duas datas reais (não o '-' do padrão)", "| eventos entre 2026-12-08 10:00:00+00:00 e 2026-12-08 10:01:00+00:00" in out, True)
# vazio → sem nenhuma sessão na janela: o '-' dos dois lados; falhou/ilegível → o comando não imprimiu nada e o chk acusa
P25e = W + "/v25e"; os.makedirs(P25e + "/" + M, exist_ok=True)
rc, out, err = cli(P25e)
chk("V25f cabeçalho sem nenhum evento: 'eventos entre - e -'", "| eventos entre - e -" in out, True)
# o corte de 6 nomes das tools sem custo lido: 6 cabem inteiras, a 7ª vira ', …' e some do texto
def unm_names(n): return ["U%d" % i for i in range(1, n + 1)]
P25g = W + "/v25g"
put(P25g, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105)] + [A("2026-12-08T10:%02d:00Z" % (i + 1), [TU("x%d" % i, n)], "x%d" % i) for i, n in enumerate(unm_names(6))])
rc, out, err = cli(P25g)
chk("V25g exatamente 6 tools usadas sem custo lido: as 6 por nome e SEM reticências", "(LIMITE INFERIOR: 6 tool(s) sem custo lido — U1, U2, U3, U4, U5, U6)" in out, True)
P25h = W + "/v25h"
put(P25h, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105)] + [A("2026-12-08T10:%02d:00Z" % (i + 1), [TU("x%d" % i, n)], "x%d" % i) for i, n in enumerate(unm_names(7))])
rc, out, err = cli(P25h)
chk("V25h 7 tools usadas sem custo lido: só as 6 primeiras por nome, a 7ª fica de fora e o texto fecha com ', …'", "(LIMITE INFERIOR: 7 tool(s) sem custo lido — U1, U2, U3, U4, U5, U6, …)" in out, True)
# arquivo de subagente ilegível: o rótulo no motivo é o nome do arquivo cortado em 24 caracteres, qualquer que seja a causa (não abre / linha corrompida / vazio / registro que não é objeto)
# vazio → arquivo de subagente sem nenhum registro: ILEGÍVEL (nunca zero uso); falhou/ilegível → cada causa sobe com o mesmo rótulo curto
P25i = W + "/v25i"
LONG = "agent-" + "a" * 30 + ".jsonl"                                             # 36 caracteres: o rótulo fica com 'agent-' + 18 a
for n in ("w1", "w2", "w3", "w4"): put(P25i, M, n + ".jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), A("2026-12-08T10:01:00Z", [TU(n, "Bash")], n)])
os.makedirs(P25i + "/" + M + "/w1/subagents/" + LONG)                                # diretório com nome de arquivo de subagente: open() falha
put(P25i, M + "/w2/subagents", LONG, [A("2026-12-08T10:02:00Z", [TU("s2", "Workflow")], "s2", isSidechain=True), "{isto não é json"])
os.makedirs(P25i + "/" + M + "/w3/subagents", exist_ok=True); open(P25i + "/" + M + "/w3/subagents/" + LONG, "w").close()
put(P25i, M + "/w4/subagents", LONG, [{"type": "user", "timestamp": "2026-12-08T10:02:00Z", "isSidechain": True, "message": {"content": "x"}}, "[1, 2]"])
rc, out, err = cli(P25i, "--json"); d = JL(out)
LB = "subagente agent-" + "a" * 18 + ": "
chk("V25i subagente com nome longo que não abre / tem linha corrompida / está vazio / traz registro que não é objeto: cada motivo leva os 24 primeiros caracteres do nome ('agent-' + 18 a) e a causa",
    (rc, sorted(d["unreadable_in_scope"])), (2, [["town-hq--gc-agents-mayor/w1.jsonl", LB + "não leu (IsADirectoryError)"], ["town-hq--gc-agents-mayor/w2.jsonl", LB + "linha JSON ilegível"],
                                                 ["town-hq--gc-agents-mayor/w3.jsonl", LB + "nenhum registro (arquivo vazio)"], ["town-hq--gc-agents-mayor/w4.jsonl", LB + "registro que não é objeto"]]))
# empate entre sessões na listagem de skills: a lida por último vence (a sessão w2, listagem maior), como no schema
# vazio → o comando não imprimiu nada: JL devolve CAIU e o chk acusa; falhou/ilegível → idem
P25j = W + "/v25j"
put(P25j, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), LISTING("2026-12-08T10:00:02Z", ""), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P25j, M, "w2.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T11:00:01Z", BASH105), LISTING("2026-12-08T10:00:02Z", ": " + "x" * 40), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
rc, out, err = cli(P25j, "--json"); d_tie = JL(out)
P25k = W + "/v25k"
put(P25k, M, "w1.jsonl", [U("2026-12-08T11:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T11:00:01Z", BASH105), LISTING("2026-12-08T10:00:02Z", ": " + "x" * 40), A("2026-12-08T11:01:00Z", [TU("b2", "Bash")], "b2")])
rc, out, err = cli(P25k, "--json"); d_big = JL(out)
P25l = W + "/v25l"
put(P25l, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), LISTING("2026-12-08T10:00:02Z", ""), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25l, "--json"); d_small = JL(out)
chk("V25j duas sessões com a listagem de skills no MESMO instante e tamanhos diferentes: vale a da sessão lida por último (a maior), não a da primeira",
    (d_tie["tokens_skill_listing"] == d_big["tokens_skill_listing"], d_tie["tokens_skill_listing"] != d_small["tokens_skill_listing"], d_big["tokens_skill_listing"] > d_small["tokens_skill_listing"]), (True, True, True))
# a linha da listagem diferida: a marca MAIS RECENTE de cada tool vale, na ordem crescente do arquivo e na decrescente
# vazio → o comando não imprimiu nada: JL devolve CAIU e o chk acusa; falhou/ilegível → idem
def dln(n): return "mcp__srv__a" + "x" * (n - 11)                                       # nome de n caracteres: a linha lida tem n + 1
P25m = W + "/v25m"
put(P25m, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a"], addedLines=[dln(20)]), DELTA("2026-12-08T10:00:03Z", addedNames=["mcp__srv__a"], addedLines=[dln(40)]),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25m, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25m a mesma tool adiada duas vezes, a mais nova por último no arquivo: vale a linha mais nova (40 + 1 = 41 caracteres)", (rc, by["mcp__srv__a"]["chars"]), (0, 41))
P25n = W + "/v25n"
put(P25n, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:03Z", addedNames=["mcp__srv__a"], addedLines=[dln(40)]), DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a"], addedLines=[dln(20)]),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25n, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25n os mesmos dois registros com o mais novo PRIMEIRO no arquivo: o antigo, lido depois, não o substitui (41 caracteres)", (rc, by["mcp__srv__a"]["chars"]), (0, 41))
# a retirada também obedece à data: uma retirada ANTIGA lida depois de uma adição nova não a desfaz
P25o = W + "/v25o"
put(P25o, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:03Z", addedNames=["mcp__srv__a"], addedLines=[dln(40)]), DELTA("2026-12-08T10:00:02Z", removedNames=["mcp__srv__a"]),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25o, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25o a retirada mais ANTIGA lida depois da adição nova não a desfaz: a tool segue adiada, com a linha de 41 caracteres", (rc, by["mcp__srv__a"]["kind"], by["mcp__srv__a"]["chars"]), (0, "adiada", 41))
# servidores MCP das candidatas: o de MAIOR custo somado vem primeiro, mesmo que a maior tool avulsa seja de outro
# vazio → nenhuma candidata MCP: a seção não sai; falhou/ilegível → o comando não imprimiu nada e o chk acusa
P25p = W + "/v25p"
put(P25p, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__s1__" + "p" * 30, "mcp__s2__" + "a" * 22, "mcp__s2__" + "b" * 22, "mcp__s2__" + "c" * 22],
                                addedLines=["mcp__s1__" + "p" * 30, "mcp__s2__" + "a" * 22, "mcp__s2__" + "b" * 22, "mcp__s2__" + "c" * 22]),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25p)
chk("V25p servidores MCP das candidatas: s2 (3 tools de 8 tokens = 24) vem antes de s1 (1 tool de 10 tokens), que tem a maior tool",
    (rc, "- mcp__s1: 1 tools" in out, "- mcp__s2: 3 tools" in out and out.index("- mcp__s2: 3 tools") < out.index("- mcp__s1: 1 tools")), (0, True, True))
# servidor MCP com tools de custo NÃO medido: elas valem 0 na soma que ordena os servidores (s1 = 10 tokens à frente de s2 = 9 + duas sem custo)
# vazio → nenhuma candidata MCP: a seção não sai; falhou/ilegível → o comando não imprimiu nada e o chk acusa
P25r = W + "/v25r"
put(P25r, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__s1__" + "p" * 30, "mcp__s2__" + "a" * 26], addedLines=["mcp__s1__" + "p" * 30, "mcp__s2__" + "a" * 26]),
                          DELTA("2026-12-08T10:00:03Z", addedNames=["mcp__s2__n1", "mcp__s2__n2"]),                      # sem addedLines: custo NÃO medido (None)
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25r)
chk("V25r servidores MCP: s1 (1 tool de 10 tokens) vem antes de s2 (9 tokens + 2 tools sem custo medido, que somam 0 e não 1 cada)",
    (rc, "- mcp__s1: 1 tools" in out, "- mcp__s2: 3 tools" in out and out.index("- mcp__s1: 1 tools") < out.index("- mcp__s2: 3 tools")), (0, True, True))
# transcrito com mtime EXATAMENTE em --since entra na janela (>=); um segundo antes não
# vazio → nenhum transcrito na janela: 0; falhou/ilegível → o comando não imprimiu nada e o chk acusa
P25q = W + "/v25q"
put(P25q, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
put(P25q, M, "w2.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b2", "Bash")], "b2")])
SINCE = __import__("calendar").timegm((2026, 12, 7, 0, 0, 0))
os.utime(P25q + "/" + M + "/w1.jsonl", (SINCE, SINCE)); os.utime(P25q + "/" + M + "/w2.jsonl", (SINCE - 1, SINCE - 1))
rc, out, err = cli(P25q)
chk("V25q dois transcritos, um com mtime EXATAMENTE em --since e outro 1 s antes: só o do instante exato entra ('mtime na janela: 1', 1 sessão lida)", (rc, "transcritos com mtime na janela: 1 | sessões LIDAS no escopo: 1 " in out), (0, True))
# EMPATE de data na listagem diferida de UMA sessão: o registro que vem DEPOIS no arquivo vale (adição sobre adição; retirada sobre adição)
# vazio → o comando não imprimiu nada: JL devolve CAIU e o chk acusa; falhou/ilegível → idem
P25s = W + "/v25s"
put(P25s, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a"], addedLines=[dln(20)]), DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__a"], addedLines=[dln(40)]),
                          DELTA("2026-12-08T10:00:02Z", addedNames=["mcp__srv__g"], addedLines=[dln(20)]), DELTA("2026-12-08T10:00:02Z", removedNames=["mcp__srv__g"]),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25s, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25s no MESMO instante: a adição que vem depois no arquivo vale (41 caracteres) e a retirada que vem depois de uma adição a desfaz (a tool sai da tabela)", (rc, by["mcp__srv__a"]["chars"], "mcp__srv__g" in by), (0, 41, False))
# papel decidido só pelo DIRETÓRIO (1ª mensagem sem beacon): o cabeçalho conta 0 por beacon, não 1
# vazio → nenhuma sessão lida por beacon: o contador não existe e vale 0; falhou/ilegível → o comando não imprimiu nada e o chk acusa
P25t = W + "/v25t"
put(P25t, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "mensagem sem beacon"), SHAPE("2026-12-08T10:00:01Z", BASH105), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25t)
chk("V25t sessão sem beacon, papel pelo diretório: o cabeçalho diz 'papel por beacon: 0, por diretório: 1'", (rc, "(papel por beacon: 0, por diretório: 1)" in out), (0, True))
# tool_use com nome que não é texto (5) ou é texto vazio: os dois caem no rótulo '(tool sem nome)', nunca viram uma linha de nome 5 / '' (que estourava a ordenação)
# vazio → nome '' = sem nome; falhou/ilegível → nome que não é texto = sem nome (o registro segue legível: o bloco é contado)
P25u = W + "/v25u"
put(P25u, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          A("2026-12-08T10:01:00Z", [TU("e1", ""), {"type": "tool_use", "id": "e2", "name": 5, "input": {}}, TU("b1", "Bash")], "e")])
rc, out, err = cli(P25u, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25u tool_use com nome '' e com nome número: as duas chamadas contam em '(tool sem nome)' (2 usos), sem traceback", (rc, sorted(by), by["(tool sem nome)"]["calls"], "Traceback" in err), (0, ["(tool sem nome)", "Bash"], 2, False))
# schema com acento: o tamanho é em CARACTERES do JSON compacto (40 'ã' = 40), não em escapes \uXXXX (40 'ã' viraria 240 caracteres)
# vazio → o shape é fixo, não há leitura vazia aqui; falhou/ilegível → o comando não imprimiu nada e o chk acusa (rc entra na tupla comparada)
P25v = W + "/v25v"
put(P25v, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", T("Bash", "ã" * 40)), A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25v, "--json"); d = JL(out)
by = collections.defaultdict(Dd, {x["name"]: x for x in d["tools"]})
chk("V25v schema da Bash com 40 'ã' na descrição: 105 caracteres (não os 305 do JSON escapado) e 27 tokens", (rc, by["Bash"]["chars"], by["Bash"]["tokens"]), (0, 105, 27))
# o MESMO registro (mesmo uuid) repetido com o /comando escrito de outro jeito (com e sem a barra, com espaço): é UM uso, a chave é (uuid, nome) e não o trecho inteiro
# vazio → registro sem uuid não se deduplica (cada um conta); falhou/ilegível → idem
P25w = W + "/v25w"
put(P25w, M, "w1.jsonl", [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • x"), SHAPE("2026-12-08T10:00:01Z", BASH105),
                          U("2026-12-08T10:00:02Z", "<command-name>/s-w</command-name>", uuid="uw"), U("2026-12-08T10:00:02Z", "<command-name> s-w </command-name>", uuid="uw"),
                          A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "b1")])
rc, out, err = cli(P25w, "--json"); d = JL(out)
chk("V25w o mesmo uuid com o /comando escrito de dois jeitos (/s-w e ' s-w '): 1 uso de s-w, não 2", (rc, [(x["name"], x["calls"]) for x in d["skills_used_unlisted"]]), (0, [("s-w", 1)]))
for s in SKIPS: print("SKIP " + s + ": a pasta com modo 000 ainda lista neste ambiente (root?)")

print("\n".join(fails))
print("DONE", len(fails))
EOF
TOUT="$(python3 "$W/tuse.py" "$TOOL" "$W" 2>&1)"
case "$TOUT" in *"DONE 0") ok "tool-usage: 3 estados (usada / zero / ILEGÍVEL), bordas since/until, sidechain (inline e em arquivo), papel por beacon e diretório, schema/delta/pasta ilegíveis, tokens e alavancas nos valores exatos" ;; *) bad "tool-usage: $TOUT" ;; esac
echo "$TOUT" | grep '^SKIP ' | sed 's/^/      /'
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
