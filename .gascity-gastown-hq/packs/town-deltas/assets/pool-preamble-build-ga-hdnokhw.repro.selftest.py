#!/usr/bin/env python3
"""pool-preamble-build-ga-hdnokhw.repro.selftest.py — reproduz o RARO que o gate deixou ao aprovar a ga-nx5cqvk.6 (bead ga-hdnokhw).
TRAVADO pelo repro-lock; mais casos vão em pool-preamble-build.selftest.sh, nunca aqui.

O defeito (pool-preamble-build.py): overlay_path(m, role) faz `OVERLAYS / m["roles"][role]["overlay"] / ".claude" / "settings.json"`, isto é, CONFIA que o
manifesto traz `overlay` em todo papel e como texto. Quem apaga a chave (ou a deixa em número/null) editando o manifesto à mão faz o script estourar —
KeyError (chave ausente) ou TypeError (valor que não é texto, no `/`) — com traceback e rc 1. Não é silencioso, mas o traceback aborta a conferência no
meio: nenhum dos OUTROS achados do mesmo `check` chega a ser impresso, e quem editou lê uma pilha de Python em vez do que errou.

O achado do revisor cita `check_unmanaged` e `cmd_live` (papel com `managed_overlay=false`). MEDIDO no código de antes: o gatilho citado só quebra o `check`
(`check_unmanaged`); `live` e `build` PULAM o papel `managed_overlay=false`. Já um papel GERENCIADO (dog, wa-worker, ps-worker, reviewer) sem `overlay` estoura
em `check` (check_overlays), `live` (cmd_live) e `build` (cmd_build) do mesmo jeito. É uma família — um acessor que não valida o que lê, em 4 chamadores —, por
isso o teste varre TODO papel do manifesto real, não só o Mayor.

Contrato exigido (erro DITO, nunca traceback; nada vira «sucesso» por falta de dado):
  check  rc 1, sem traceback, uma linha `✗` com o papel entre aspas simples e a palavra `overlay`, e os OUTROS achados do mesmo check continuam saindo
         (aqui: um defeito plantado em td_role_only_agents do revisor, que o check acusa sozinho).
  live   (papel gerenciado) rc 1, sem traceback, uma linha `NOT-GUARDED <papel>` que cita o `overlay`, e os OUTROS papéis continuam sendo reportados.
  build  (papel gerenciado) rc 1, sem traceback, uma linha de erro (que não seja `wrote`) com o papel entre aspas simples e `overlay`, e nenhum arquivo NOVO
         em claude-overlays (sem o nome da pasta não há onde escrever).
  Controles que já passam hoje e têm de continuar passando: o manifesto INTACTO passa o `check`; `live` e `build` seguem pulando o papel `managed_overlay=false`
  (o Mayor sem `overlay` não vira traceback nesses dois).

Caixa-preta: roda o script em subprocesso, com `python3 -I` (como os prod-tests o rodam), numa cópia descartável (PP_ASSETS_DIR), então `build` nunca escreve no repo.
PPB_UNDER_TEST=<cópia do script> roda um mutante. Uso: python3 pool-preamble-build-ga-hdnokhw.repro.selftest.py   (rc 0 = verde, 1 = o bug está de pé)
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
BUILD = Path(os.environ.get("PPB_UNDER_TEST") or HERE / "pool-preamble-build.py")
FRAGMENT = HERE.parent / "template-fragments" / "town-deltas.template.md"
REAL_OVERLAYS = HERE / "claude-overlays"
MISSING = object()                                     # «apague a chave»
PLANTED = "td_role_only_agents tem que ser uma lista"  # o que o `check` acusa sozinho do defeito de plant_other_defect()
TRACEBACK = "Traceback (most recent call last)"

RUNS = 0
CASES = 0
FAILED = []


def fatal(msg):
    print("FATAL: " + msg)
    sys.exit(2)


def make_tree(root, *mutations):
    """packs/town-deltas/{assets/claude-overlays, template-fragments} descartável, com as `mutations` aplicadas ao manifesto da CÓPIA. -> o PP_ASSETS_DIR."""
    assets = root / "packs" / "town-deltas" / "assets"
    shutil.copytree(REAL_OVERLAYS, assets / "claude-overlays")
    frag_dir = root / "packs" / "town-deltas" / "template-fragments"
    frag_dir.mkdir(parents=True)
    shutil.copy(FRAGMENT, frag_dir / FRAGMENT.name)
    mp = assets / "claude-overlays" / "pool-roles.json"
    m = json.loads(mp.read_text(encoding="utf-8"))
    for mutate in mutations:
        mutate(m)
    mp.write_text(json.dumps(m, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    return assets


def set_overlay(role, val):
    """apaga (MISSING) ou troca a chave `overlay` do papel. Mutação que não muda nada é FATAL: um controle falso passaria calado."""
    def mutate(m):
        r = m["roles"][role]
        if "overlay" not in r:
            fatal("o papel '%s' já não tem `overlay` no manifesto real: a mutação não mutaria nada" % role)
        if val is MISSING:
            del r["overlay"]
        elif r["overlay"] == val:
            fatal("o papel '%s' já tem overlay=%r no manifesto real: a mutação não mutaria nada" % (role, val))
        else:
            r["overlay"] = val
    return mutate


def plant_other_defect(m):
    """um 2º defeito, de OUTRA chave, que o `check` acusa sozinho e DEPOIS dos checks de overlay (em cmd_check, check_td_role_only roda depois de check_overlays e
    check_unmanaged): se o erro do overlay esconder os demais achados, quem editou conserta um defeito e só descobre o outro na rodada seguinte."""
    rv = m["roles"].get("reviewer", {})
    if not isinstance(rv.get("td_role_only_agents"), list):
        fatal("o manifesto real não tem roles.reviewer.td_role_only_agents (lista): o defeito plantado não mutaria nada")
    rv["td_role_only_agents"] = "gate-reviewer-remote"


def run(assets, sub):
    global RUNS
    RUNS += 1
    env = {k: v for k, v in os.environ.items() if not k.startswith("PP_")}   # PP_MANIFEST/PP_FRAGMENT do ambiente não podem desviar a cópia
    env["PP_ASSETS_DIR"] = str(assets)
    p = subprocess.run([sys.executable, "-I", str(BUILD), sub], env=env, capture_output=True, text=True, timeout=120)
    return p.returncode, p.stdout, p.stderr


def traceback_line(out, err):
    """a última linha da pilha (`KeyError: 'overlay'`) se o script estourou; None se não estourou."""
    for txt in (err, out):
        if TRACEBACK in txt:
            lines = [ln for ln in txt.strip().splitlines() if ln.strip()]
            return lines[-1]
    return None


def report(case, why):
    global CASES
    CASES += 1
    if why:
        FAILED.append(case)
        print("  FAIL %s: %s" % (case, "; ".join(why)))


def tree_files(p):
    return {str(f.relative_to(p)) for f in p.rglob("*") if f.is_file()}


def case_check(role, label, val):
    with tempfile.TemporaryDirectory(prefix="ppb-hdnokhw.") as d:
        assets = make_tree(Path(d), set_overlay(role, val), plant_other_defect)
        rc, out, err = run(assets, "check")
    why = []
    tb = traceback_line(out, err)
    if tb:
        why.append("estourou com traceback (%s): o esperado é erro dito" % tb)
    if rc != 1:
        why.append("rc=%d, esperado 1" % rc)
    if not re.search(r"^\s*✗.*'%s'.*\boverlay\b" % re.escape(role), out, re.M):
        why.append("nenhuma linha ✗ nomeia o papel '%s' e o `overlay`" % role)
    if PLANTED not in out:
        why.append("o outro defeito (td_role_only_agents do revisor) não foi acusado: o erro do overlay escondeu os demais achados do check")
    report("check | %s | overlay %s" % (role, label), why)


def case_live(role, label, val, managed):
    with tempfile.TemporaryDirectory(prefix="ppb-hdnokhw.") as d:
        assets = make_tree(Path(d), set_overlay(role, val))
        rc, out, err = run(assets, "live")
    why = []
    tb = traceback_line(out, err)
    if tb:
        why.append("estourou com traceback (%s): o esperado é erro dito" % tb)
    if rc != 1:
        why.append("rc=%d, esperado 1" % rc)
    if not re.search(r"^\s*NOT-GUARDED %s:.*\boverlay\b" % re.escape(role), out, re.M):
        why.append("nenhuma linha NOT-GUARDED %s cita o `overlay`" % role)
    others = [r for r in managed if r != role]
    if not any(re.search(r"^\s*(LIVE|INERT)\s+%s:" % re.escape(o), out, re.M) for o in others):
        why.append("nenhum dos outros papéis (%s) foi reportado: o papel sem overlay escondeu o resto do live" % ", ".join(others))
    report("live | %s | overlay %s" % (role, label), why)


def case_build(role, label, val):
    with tempfile.TemporaryDirectory(prefix="ppb-hdnokhw.") as d:
        assets = make_tree(Path(d), set_overlay(role, val))
        before = tree_files(assets / "claude-overlays")
        rc, out, err = run(assets, "build")
        after = tree_files(assets / "claude-overlays")
    why = []
    tb = traceback_line(out, err)
    if tb:
        why.append("estourou com traceback (%s): o esperado é erro dito" % tb)
    if rc != 1:
        why.append("rc=%d, esperado 1" % rc)
    msgs = [ln for ln in (out + "\n" + err).splitlines() if not ln.startswith(("wrote ", "LEMBRETE"))]
    if not any(("'%s'" % role) in ln and re.search(r"\boverlay\b", ln) for ln in msgs):
        why.append("nenhuma linha de erro nomeia o papel '%s' e o `overlay`" % role)
    if after - before:
        why.append("criou arquivo novo em claude-overlays: %s" % sorted(after - before))
    report("build | %s | overlay %s" % (role, label), why)


def control_baseline():
    """controle positivo: o manifesto INTACTO passa o `check`. Sem isto, uma cópia descartável quebrada faria toda falha abaixo parecer o bug."""
    with tempfile.TemporaryDirectory(prefix="ppb-hdnokhw.") as d:
        rc, out, err = run(make_tree(Path(d)), "check")
    if rc != 0 or "check: OK" not in out:
        fatal("controle positivo: o manifesto INTACTO deveria passar o check (rc=%d) — a cópia descartável está errada e nenhuma falha abaixo vale:\n%s" % (rc, (out + err)[-600:]))


def control_unmanaged_skipped(role, sub):
    """`live` e `build` PULAM o papel managed_overlay=false (o overlay do Mayor é feito à mão): sem `overlay` ele não vira traceback aí. Já passa hoje."""
    with tempfile.TemporaryDirectory(prefix="ppb-hdnokhw.") as d:
        assets = make_tree(Path(d), set_overlay(role, MISSING))
        rc, out, err = run(assets, sub)
    tb = traceback_line(out, err)
    report("controle | %s | %s pula o papel managed_overlay=false" % (role, sub), ["estourou com traceback (%s)" % tb] if tb else [])


def main():
    man = json.loads((REAL_OVERLAYS / "pool-roles.json").read_text(encoding="utf-8"))
    roles = list(man["roles"])
    managed = [r for r in roles if man["roles"][r].get("managed_overlay", True) is not False]
    unmanaged = [r for r in roles if r not in managed]
    if len(managed) < 2 or not unmanaged:
        fatal("o manifesto real precisa de >= 2 papéis gerenciados e >= 1 com managed_overlay=false (tem %s / %s)" % (managed, unmanaged))
    control_baseline()
    for role in roles:                                             # `check` varre TODO papel: o gatilho citado (Mayor) e a família (os gerenciados)
        for label, val in (("ausente", MISSING), ("número 5", 5), ("null", None)):
            case_check(role, label, val)
    for role in managed:                                           # `live` e `build` só olham papel gerenciado
        for label, val in (("ausente", MISSING), ("null", None)):
            case_live(role, label, val, managed)
            case_build(role, label, val)
    for role in unmanaged:
        for sub in ("live", "build"):
            control_unmanaged_skipped(role, sub)
    if FAILED:
        print("FALHOU: %d de %d caso(s) (%d execuções do script)" % (len(FAILED), CASES, RUNS))
        return 1
    print("OK: %d casos, %d execuções do script, nenhum traceback" % (CASES, RUNS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
