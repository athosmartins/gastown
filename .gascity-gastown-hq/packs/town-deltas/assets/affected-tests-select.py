#!/usr/bin/env python3
"""affected-tests-select.py — ga-l0gc8p9 (auto-melhoria .2, classe wrong-scope, mecanismo «o diff deixa vermelho um teste que já existia»).

Escolhe, entre os testes que JÁ EXISTEM na base e que o diff NÃO toca, os que provavelmente exercitam os arquivos que o diff mudou. Quem os RODA (base e ponta, no sandbox) é o guard,
passo 5b-pre2b; este script só LÊ o git (diff e blobs da base como DADO: nada é importado nem executado).

  python3 -I affected-tests-select.py --rig DIR --base SHA --tip SHA [--max 8] [--generic-max 12]

Seleção (errar aqui custa tempo de teste, nunca uma recusa):
  * candidato = teste da BASE (py: test_*.py/*_test.py; js: *.test.*/*.spec.*; sh: *.selftest.sh) que o diff não altera, não apaga e não cria (esses são do 5b-pre2);
  * cada arquivo mudado (M/D/T) dá agulhas: nome com extensão (peso 3), radical de código com 5+ letras (1); um A só vale por diretório (2+ componentes, 1) e por extensão de dado
    como «*.plist» (1), porque é assim que um teste que varre uma pasta reage a um arquivo novo; uma agulha casa o texto do teste como palavra inteira;
  * agulha que casa mais de --generic-max testes é genérica (README.md, utils.py) e é DESCARTADA; par por nome (test_<x>.py, <x>_test.py, <x>.selftest.sh, <x>.test.js) soma 10;
  * ordena por peso e caminho; devolve os --max primeiros (o resto vira capped=N). Caminhos relativos ao --rig.
Saída, TAB entre campos: TEST<TAB>caminho<TAB>py|js|sh<TAB>peso<TAB>mudados (até 3) · NOTE<TAB>texto ·
  TOTALS state=<ok|too-many-changes> changed= tests_changed= needles= generic= candidates= matched= selected= capped= · UNREAD<TAB>motivo (git falhou; rc 2: nunca «nenhum teste afetado»).
Exit: 0 relato impresso (inclusive «nenhum teste casou») · 2 não consegui ler · 64 uso."""
import argparse
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
CODE_EXT = frozenset(["py", "js", "mjs", "cjs", "jsx", "ts", "tsx", "sh"])
SKIP_DIR = re.compile(r"(^|/)(vendor|node_modules|\.gc-worktrees|\.beads|dist|build|retired)/")
CONTROL = re.compile(r"[\x00-\x1f\x7f]")
NEEDLE_CAP, CHANGED_CAP, MAX_BLOB = 400, 400, 1 << 20  # needles kept; changed files above which nothing is selected; bytes of a test read


class Unread(Exception):
    """git did not answer (or answered something unreadable): rc 2, never 'no test is affected'."""


def kind_of(path):
    """The guard's gate_base_test_kind, by NAME only (the guard asks its own function again before running anything)."""
    b = path.rsplit("/", 1)[-1]
    if b.endswith(".selftest.sh"):
        return "sh"
    if re.match(r"^(test_.*|.*_test)\.py$", b):
        return "py"
    return "js" if re.match(r"^.*\.(test|spec)\.(js|mjs|cjs|jsx|ts|tsx)$", b) else "none"


def git(rig, args, data=None):
    try:
        r = subprocess.run(["git", "-C", rig, "-c", "core.quotePath=false"] + args, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        raise Unread("git: %s" % type(e).__name__)
    if r.returncode != 0:
        raise Unread("git %s rc=%d" % (args[0], r.returncode))
    return r.stdout


def safe_path(raw):
    """A path of the branch is DATA: invalid UTF-8 or a control character (a newline would forge an output line) makes it unusable -> None."""
    try:
        s = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    return None if (not s or CONTROL.search(s)) else s


def changed_files(rig, base, tip):
    """([(status, path)], ignored) of base..tip relative to the rig; renames OFF (a moved file is a D plus an A)."""
    parts = git(rig, ["diff", "--name-status", "-z", "--no-renames", "--relative", base, tip, "--"]).split(b"\0")
    if parts and parts[-1] == b"":
        parts.pop()
    if len(parts) % 2:
        raise Unread("diff-unparsable")
    res, bad = [], 0
    for i in range(0, len(parts), 2):
        st, p = parts[i].decode("ascii", "replace")[:1], safe_path(parts[i + 1])
        if st not in ("A", "M", "D", "T"):
            raise Unread("diff-status")
        if p is None:
            bad += 1
        else:
            res.append((st, p))
    return res, bad


def tree_tests(rig, base):
    """[(path, blob)] of the tests of the base (relative to the rig), minus skipped directories and unusable names."""
    res = []
    for rec in git(rig, ["ls-tree", "-r", "-z", base]).split(b"\0"):
        if not rec:
            continue
        meta, _, name = rec.partition(b"\t")
        f = meta.split()
        if len(f) != 3 or not name:
            raise Unread("ls-tree-unparsable")
        p = safe_path(name) if f[1] == b"blob" else None
        if p and kind_of(p) != "none" and not SKIP_DIR.search("/" + p):
            res.append((p, f[2].decode("ascii")))
    return res


def blobs(rig, shas):
    """{sha: text} through ONE `git cat-file --batch`, each blob cut at MAX_BLOB."""
    if not shas:
        return {}
    out, res, pos = git(rig, ["cat-file", "--batch"], ("\n".join(shas) + "\n").encode("ascii")), {}, 0
    for sha in shas:
        nl = out.find(b"\n", pos)
        head = out[pos:nl].split() if nl >= 0 else []
        if len(head) != 3 or head[1] != b"blob" or not head[2].isdigit():
            raise Unread("cat-file-header")
        size = int(head[2])
        body = out[nl + 1:nl + 1 + size]
        if len(body) != size:
            raise Unread("cat-file-short")
        res[sha] = body[:MAX_BLOB].decode("utf-8", "replace")
        pos = nl + 1 + size + 1
    return res


def word(s):
    return re.compile(r"(?<![A-Za-z0-9_])" + re.escape(s) + r"(?![A-Za-z0-9_])")


def needles_for(status, path):
    """[(needle, weight, literal, regex)] of ONE changed file. The literal is a substring pre-filter (C speed) for the regex."""
    base = path.rsplit("/", 1)[-1]
    stem, dot, ext = base.rpartition(".")
    if not dot:
        stem, ext = base, ""
    out = []
    if status != "A":
        out.append((base, 3, base, word(base)))
        if ext in CODE_EXT and len(stem) >= 5:
            out.append((stem, 1, stem, word(stem)))
    d = path.rsplit("/", 1)[0] if "/" in path else ""
    if d.count("/") >= 1:
        out.append((d + "/", 1, d, re.compile(r"(?<![A-Za-z0-9_.\-])" + re.escape(d) + r"(?![A-Za-z0-9_])")))
    if ext and ext not in CODE_EXT:
        out.append(("*." + ext, 1, "." + ext, re.compile(r"(?<![A-Za-z0-9_])\*?\." + re.escape(ext) + r"(?![A-Za-z0-9_])")))
    return out


def pair_names(path):
    """Test file names that pair with a production file by name (dash and underscore are the same letter)."""
    s = (path.rsplit("/", 1)[-1].rpartition(".")[0] or path).replace("-", "_").lower()
    return set(["test_%s.py" % s, "%s_test.py" % s, "%s.selftest.sh" % s] + ["%s.%s.%s" % (s, k, e) for k in ("test", "spec") for e in ("js", "mjs", "cjs", "jsx", "ts", "tsx")])


def select(rig, base, tip, max_n, generic_max):
    diff, bad_diff = changed_files(rig, base, tip)
    notes = ["%d changed path(s) with a control character or invalid UTF-8 were ignored" % bad_diff] if bad_diff else []
    touched = set(p for _, p in diff if kind_of(p) != "none")
    prod = sorted((st, p) for st, p in diff if kind_of(p) == "none")
    t = dict(changed=len(prod), tests_changed=len(touched), needles=0, generic=0, candidates=0, matched=0, selected=0, capped=0)
    if len(prod) > CHANGED_CAP:
        return [], notes, "too-many-changes", t
    cands = [(p, b) for p, b in tree_tests(rig, base) if p not in touched]
    t["candidates"] = len(cands)
    if not prod or not cands:
        return [], notes, "ok", t
    text = blobs(rig, sorted(set(b for _, b in cands)))
    hits, owners = {}, {}  # (needle, weight) -> (literal, regex, {test paths}); (needle, weight) -> [changed files that gave it]
    for st, p in prod:
        for n, w, lit, rx in needles_for(st, p):
            if (n, w) not in hits and len(hits) >= NEEDLE_CAP:
                notes.append("needle-cap %d reached: later changed files give no needle" % NEEDLE_CAP)
                break
            hits.setdefault((n, w), (lit, rx, set()))
            owners.setdefault((n, w), []).append(p)
    t["needles"] = len(hits)
    for path, sha in cands:
        for lit, rx, hit in hits.values():
            if lit in text[sha] and rx.search(text[sha]):
                hit.add(path)
    weight, via = {}, {}
    for (n, w), (lit, rx, hit) in sorted(hits.items()):
        if len(hit) > generic_max:
            t["generic"] += 1
            notes.append("generic needle %r (weight %d) matches %d tests: dropped" % (n, w, len(hit)))
            continue
        for test in hit:
            weight[test] = weight.get(test, 0) + w
            via.setdefault(test, []).extend(x for x in owners[(n, w)] if x not in via.get(test, []))
    for _, p in prod:
        for test, _ in cands:
            if test.rsplit("/", 1)[-1].lower() in pair_names(p):
                weight[test] = weight.get(test, 0) + 10
                via.setdefault(test, []).append(p)
    ranked = sorted(weight.items(), key=lambda x: (-x[1], x[0]))
    t["matched"], t["selected"], t["capped"] = len(ranked), min(max_n, len(ranked)), max(0, len(ranked) - max_n)
    return [(x, kind_of(x), w, ",".join(list(dict.fromkeys(via.get(x, [])))[:3])) for x, w in ranked[:max_n]], notes, "ok", t


def main(argv):
    ap = argparse.ArgumentParser(prog="affected-tests-select.py")
    ap.add_argument("--rig", required=True)
    ap.add_argument("--base", required=True)
    ap.add_argument("--tip", required=True)
    ap.add_argument("--max", type=int, default=8)
    ap.add_argument("--generic-max", type=int, default=12)
    try:
        a = ap.parse_args(argv)
    except SystemExit:
        return 64
    sha = re.compile(r"^[0-9a-fA-F]{7,64}$")
    if a.max < 1 or a.generic_max < 1 or not os.path.isdir(a.rig) or not sha.match(a.base) or not sha.match(a.tip):
        sys.stderr.write("affected-tests-select: bad arguments\n")
        return 64
    try:
        lines, notes, state, t = select(a.rig, a.base, a.tip, a.max, a.generic_max)
    except Unread as e:
        print("UNREAD\t%s" % e)
        return 2
    for row in lines:
        print("TEST\t%s\t%s\t%d\t%s" % row)
    for n in notes:
        print("NOTE\t%s" % CONTROL.sub("?", n))
    print("TOTALS state=%s changed=%d tests_changed=%d needles=%d generic=%d candidates=%d matched=%d selected=%d capped=%d" % ((state,) + tuple(t[k] for k in (
        "changed", "tests_changed", "needles", "generic", "candidates", "matched", "selected", "capped"))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
