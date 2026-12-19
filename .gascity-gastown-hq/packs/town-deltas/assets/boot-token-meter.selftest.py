#!/usr/bin/env python3
"""boot-token-meter.selftest.py — ga-h92i9z3.3: o medidor de fichas até a 1ª ação útil e o contador de marcas de ameaça têm que estar certos, senão a
conclusão "o tom novo gastou menos fichas" (ou "não mudou nada") sai de um número errado. Hermético: ledger e repositório git sintéticos em
diretório temporário; nunca lê o ledger vivo.

Cada caso existe por um erro que esta medição teria:
  * sessão SEM claim é spawn ocioso: o `_pre` dela é a sessão inteira. Contar como 0 derruba a mediana; contar o valor dela a infla (~9 M). Fica
    fora e CONTADA (`sem_ancora`).
  * `_pre` ausente, ilegível (string, negativo, bool, bucket que não é objeto, contador faltando), mensagem sem timestamp, 1ª mensagem sem dia,
    schema velho: cada um fora e em coluna própria — nenhum vira 0.
  * "fichas" = entrada + saída + escrita de cache; a leitura de cache (9,9 M) vai à parte e não mexe na mediana.
  * ANTES [T-7d, T), DEPOIS [T, T+7d]: a sessão que começa exatamente em T é DEPOIS; sessão velha demais não entra na base.
  * veredito: n < 30 = "dados insuficientes"; IC todo abaixo de 0 = "menos fichas", todo acima = "mais fichas", cruzando 0 = "sem diferença
    detectável"; a mesma entrada dá a mesma saída (semente fixa).
  * papel sem âncora = "NÃO MEDIDO" (crew), nunca 0. Ledger ausente/vazio/lixo = SEM DADO (exit 3); linha ruim isolada é contada e o resto vale.
    Uso errado (--cutover sem fuso ou ilegível, --window-days 0, --min-n 0) = exit 2, antes de tentar ler o ledger.
  * tone: marca só em CAIXA ALTA ("nunca" minúsculo é tom calmo); o que está em `{{/* … */}}` não é renderizado e não conta; por seção `td:`;
    revisão inexistente / arquivo ausente / texto vazio = SEM DADO (exit 3), nunca "0 ameaças"; delta entre revisões.
  * entrada ilegível ou absurda (ga-6xerh7n): campo que o ledger sempre escreve e veio ausente ou de outro tipo (claims, buckets, msgs_untimed), flag de texto em
    branco (--cutover "", --role "", tone --path/--rev/--repo ""), --window-days e datas fora do calendário moram no boot-token-meter.raro.selftest.py (travado
    pelo repro-lock). Este selftest o roda contra a ferramenta e contra cada mutante.
  * controles de mutação: cada mutante da tabela MUTANTS tem que ser reprovado por pelo menos um caso (deste arquivo ou do selftest travado).
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("BOOT_METER_TOOL") or HERE / "boot-token-meter.py")
RARO = HERE / "boot-token-meter.raro.selftest.py"       # a trava de teste da ga-6xerh7n; BOOT_METER_TOOL também o aponta para um mutante


def run_raro(tool):
    """O selftest travado contra `tool` -> (verde, detalhe). vazio → n/a (o selftest sempre imprime a linha de resumo); falhou/ilegível → arquivo ausente, estouro de
    prazo, rc != 0 ou sem a linha ' 0 falhas' = NÃO verde, com a 1ª falha (ou a cauda da saída): nunca 'passou por não ter o que rodar'."""
    try:
        r = subprocess.run([sys.executable, "-B", "-I", str(RARO)], capture_output=True, text=True, env=dict(os.environ, BOOT_METER_TOOL=str(tool)), timeout=300)
    except (OSError, subprocess.SubprocessError) as e:
        return False, repr(e)
    if r.returncode == 0 and " 0 falhas" in r.stdout:
        return True, ""
    first = next((ln.strip() for ln in r.stdout.splitlines() if "FAIL" in ln), "")
    return False, (first or (r.stdout[-200:] + r.stderr[-200:]).strip())[:200]


class Suite:
    def __init__(self, tool, quiet=False):
        self.tool = Path(tool)
        self.quiet = quiet                    # o mutante roda a mesma suíte sem imprimir
        self.fails = []
        self.n_ok = 0

    def check(self, name, cond, detail=""):
        if cond:
            self.n_ok += 1
            if not self.quiet:
                print(f"  ✓ {name}")
        else:
            self.fails.append(name)
            if not self.quiet:
                print(f"  ✗ {name} {detail}")

    def run(self, args, ledger=None, env=None):
        e = dict(os.environ, BTM_LEDGER=str(ledger or "/nonexistent/ledger.jsonl"), GC_CITY_PATH="/nonexistent")
        e.pop("BOOT_METER_SEED", None)
        e.update(env or {})
        p = subprocess.run([sys.executable, "-I", str(self.tool), *args], capture_output=True, text=True, env=e, timeout=300)
        return p.returncode, p.stdout, p.stderr

    def js(self, args, ledger, env=None):
        rc, out, err = self.run([*args, "--json"], ledger, env)
        try:
            return rc, json.loads(out), err
        except ValueError:
            return rc, None, out + err


def pre_bucket(fresh, cr=0, msgs=3):
    return {"claude-sonnet-5-5|high": dict(inp=fresh - 3000, out=1000, cw5=2000, cw1=0, cr=cr, think=0, msgs=msgs)}


def row(role="dog", ts="2026-12-17T10:00:00Z", fresh=100000, cr=0, claims="claim", pre="ok", v=4, msgs_untimed=0, msgs=3):
    r = dict(v=v, sid=f"s-{role}-{ts}-{fresh}", role=role, first_ts=ts, claims=[], buckets={}, msgs_untimed=msgs_untimed)
    if claims:
        r["claims"] = [dict(bead="ga-x", ts=ts, ok=True, via=claims)]
    if pre == "ok":
        r["buckets"] = {"_pre": pre_bucket(fresh, cr, msgs), "ga-x": pre_bucket(777)}
    elif pre == "ausente":
        r["buckets"] = {"ga-x": pre_bucket(777)}
    elif pre == "string":
        r["buckets"] = {"_pre": {"m|h": dict(inp="muito", out=1, cw5=1, cw1=1, cr=0, think=0, msgs=1)}}
    elif pre == "negativo":
        r["buckets"] = {"_pre": {"m|h": dict(inp=-5, out=1, cw5=1, cw1=1, cr=0, think=0, msgs=1)}}
    elif pre == "bool":
        r["buckets"] = {"_pre": {"m|h": dict(inp=True, out=1, cw5=1, cw1=1, cr=0, think=0, msgs=1)}}
    elif pre == "nao-objeto":
        r["buckets"] = {"_pre": {"m|h": 12345}}
    elif pre == "sem-contador":
        r["buckets"] = {"_pre": {"m|h": dict(inp=5, out=1, cw5=1, cr=0, think=0, msgs=1)}}
    return r


def write_ledger(path, rows, extra_lines=()):
    Path(path).write_text("\n".join([json.dumps(r) for r in rows] + list(extra_lines)) + "\n", encoding="utf-8")


def git(repo, *a):
    return subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", *a], capture_output=True, text=True, check=True)


SAMPLE_BAD = """{{ define "x" }}
{{/* td:core:a */ -}}
🚨 PROIBIDO fazer isso. NUNCA faça; nunca mais. ⚠️ NÃO faça, não faça. MUST CRITICAL
{{/* td:core:b */ -}}
SEMPRE confira. sempre. {{/* um comentário com 🚨 NUNCA NÃO dentro: não é renderizado, não conta */ -}}
{{ end }}
"""
SAMPLE_CALM = """{{ define "x" }}
{{/* td:core:a */ -}}
Quem passou por aqui antes viu o bead voltar sem teste; por isso confira o teste antes de fechar.
{{/* td:core:b */ -}}
Confira o resultado do comando. O estado atual está no bead.
{{ end }}
"""


def cases(S, w):
    L = w / "ledger.jsonl"
    # ---- first-action: estatística básica, âncora, exclusões ----
    write_ledger(L, [row(fresh=v * 1000, ts=f"2026-12-1{i}T10:00:00Z") for i, v in enumerate((100, 200, 300, 400, 500), start=1)])
    rc, d, err = S.js(["first-action", "--min-n", "3", "--role", "dog"], L)
    s = d["papeis"]["dog"]["lados"]["base"] if d else {}
    S.check("mediana e p90 de 5 sessões (300k / 500k)", rc == 0 and s.get("n") == 5 and s.get("mediana") == 300000 and s.get("p90") == 500000, str((rc, s, err)[:3]))
    write_ledger(L, [row(fresh=v * 1000, ts=f"2026-12-1{i}T10:00:00Z") for i, v in enumerate((100, 200, 300, 400), start=1)])
    rc, d, _ = S.js(["first-action", "--min-n", "3", "--role", "dog"], L)
    S.check("mediana de contagem par = média dos dois do meio (250k)", d and d["papeis"]["dog"]["lados"]["base"]["mediana"] == 250000)

    write_ledger(L, [row(fresh=100000, ts="2026-12-15T10:00:00Z"), row(fresh=300000, ts="2026-12-16T10:00:00Z", cr=9_999_999),
                     row(fresh=9_000_000, ts="2026-12-16T11:00:00Z", claims=None), row(fresh=8_000_000, ts="2026-12-16T12:00:00Z", claims=None)])
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog"], L)
    s = d["papeis"]["dog"]["lados"]["base"] if d else {}
    S.check("sessão sem claim fica fora e é contada (sem_ancora=2), mediana intacta", s.get("n") == 2 and s.get("fora", {}).get("sem_ancora") == 2 and s.get("mediana") == 200000, str(s))
    S.check("leitura de cache fica à parte: não entra nas fichas", s.get("cache_read_mediana") == 4999999.5 and s.get("mediana") == 200000, str(s))

    write_ledger(L, [row(fresh=100000, claims="claim"), row(fresh=200000, claims="ref"), row(fresh=300000, claims="claim")])
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog"], L)
    s = d["papeis"]["dog"]["lados"]["base"]
    S.check("via=ref entra e é sinalizada (via_ref=1, n=3)", s["n"] == 3 and s["via_ref"] == 1)
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog", "--strict"], L)
    s = d["papeis"]["dog"]["lados"]["base"]
    S.check("--strict mede só via=claim; a via=ref vira sem_ancora", s["n"] == 2 and s["via_ref"] == 0 and s["fora"].get("sem_ancora") == 1 and s["mediana"] == 200000, str(s))

    bad = [row(pre="ausente"), row(pre="string"), row(pre="negativo"), row(pre="bool"), row(pre="nao-objeto"), row(pre="sem-contador"),
           row(msgs_untimed=2), row(v=3), row(ts=None), row(fresh=50000)]
    write_ledger(L, bad)
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog"], L)
    r = d["papeis"]["dog"]
    s = r["lados"]["base"]
    S.check("só a sessão legível é medida (n=1, 50k)", s["n"] == 1 and s["mediana"] == 50000, str(s))
    S.check("_pre ausente contado à parte (pre_ausente=1)", s["fora"].get("pre_ausente") == 1, str(s["fora"]))
    S.check("_pre ilegível (string/negativo/bool/não-objeto/sem contador) = pre_ilegivel=5", s["fora"].get("pre_ilegivel") == 5, str(s["fora"]))
    S.check("mensagem sem timestamp = msgs_sem_ts=1; schema velho = schema_antigo=1", s["fora"].get("msgs_sem_ts") == 1 and s["fora"].get("schema_antigo") == 1, str(s["fora"]))
    S.check("sessão sem dia legível contada no papel (sem_data=1), fora das janelas", r["sem_data"] == 1, str(r))

    # ---- janelas e cutover ----
    old = row(ts="2026-11-01T10:00:00Z", fresh=999000)
    write_ledger(L, [old, row(ts="2026-12-12T10:00:00Z", fresh=100000), row(ts="2026-12-18T10:00:00Z", fresh=200000)])
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog"], L)
    S.check("base = 7 dias até a sessão mais nova; sessão de novembro fica de fora", d["papeis"]["dog"]["lados"]["base"]["n"] == 2 and d["papeis"]["dog"]["lados"]["base"]["mediana"] == 150000)
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog", "--window-days", "30"], L)
    S.check("--window-days 30 ainda deixa de fora a sessão de 47 dias atrás", d["papeis"]["dog"]["lados"]["base"]["n"] == 2)

    T = "2026-12-15T00:00:00Z"
    write_ledger(L, [row(ts="2026-12-14T23:59:59Z", fresh=100000), row(ts="2026-12-15T00:00:00Z", fresh=200000), row(ts="2026-12-15T00:00:01Z", fresh=300000),
                     row(ts="2026-12-07T23:59:59Z", fresh=900000), row(ts="2026-12-22T00:00:00Z", fresh=800000)])
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog", "--cutover", T], L)
    a, b = d["papeis"]["dog"]["lados"]["antes"], d["papeis"]["dog"]["lados"]["depois"]
    S.check("cutover: 1 sessão ANTES (as de fora da janela não entram)", a["n"] == 1 and a["mediana"] == 100000, str(a))
    S.check("cutover: sessão exatamente em T é DEPOIS (n=2, mediana 250k)", b["n"] == 2 and b["mediana"] == 250000, str(b))

    # ---- veredito ----
    def population(before_base, after_base, nb=40, na=40, before_msgs=3, after_msgs=3):
        rs = [row(ts=f"2026-12-{9 + i % 6:02d}T10:{i:02d}:00Z", fresh=before_base + i * 100, msgs=before_msgs + i % 3) for i in range(nb)]
        rs += [row(ts=f"2026-12-{15 + i % 4:02d}T10:{i:02d}:00Z", fresh=after_base + i * 100, msgs=after_msgs + i % 3) for i in range(na)]
        return rs
    write_ledger(L, population(100000, 60000))
    rc1, d1, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    r = d1["papeis"]["dog"]
    S.check("DEPOIS 40k mais barato → 'menos fichas', IC todo < 0", r["veredito"] == "menos fichas" and r["dif_mediana"]["ic95"][1] < 0 and r["dif_mediana"]["valor"] < 0, str(r))
    write_ledger(L, population(60000, 100000))
    rc, d, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    S.check("DEPOIS mais caro → 'mais fichas'", d["papeis"]["dog"]["veredito"] == "mais fichas" and d["papeis"]["dog"]["dif_mediana"]["ic95"][0] > 0)
    write_ledger(L, population(100000, 100000))
    rc, d, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    S.check("mesma distribuição → 'sem diferença detectável' (IC cruza 0), nas duas métricas", d["papeis"]["dog"]["veredito"] == "sem diferença detectável"
            and d["papeis"]["dog"]["veredito_turnos"] == "sem diferença detectável", str(d["papeis"]["dog"]))
    write_ledger(L, population(100000, 100000, before_msgs=9, after_msgs=3))
    rc, d, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    r = d["papeis"]["dog"]
    S.check("fichas iguais mas 6 turnos a menos → fichas 'sem diferença', turnos 'menos turnos' (a 2ª métrica é independente)", r["veredito"] == "sem diferença detectável"
            and r["veredito_turnos"] == "menos turnos" and r["dif_turnos"]["valor"] == -6, str(r))
    write_ledger(L, population(100000, 100000, before_msgs=3, after_msgs=9))
    rc, d, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    S.check("6 turnos a mais → 'mais turnos'", d["papeis"]["dog"]["veredito_turnos"] == "mais turnos")
    write_ledger(L, population(100000, 60000, nb=29, na=40))
    rc, d, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    S.check("29 sessões ANTES (< 30) → 'dados insuficientes', sem IC", d["papeis"]["dog"]["veredito"] == "dados insuficientes" and d["papeis"]["dog"]["dif_mediana"] is None)
    write_ledger(L, population(100000, 60000))
    rc2, d2, _ = S.js(["first-action", "--role", "dog", "--cutover", T], L)
    S.check("mesma entrada, mesma saída (semente fixa)", json.dumps(d1, sort_keys=True) == json.dumps(d2, sort_keys=True))

    # ---- papel sem âncora ----
    write_ledger(L, [row(role="crew", claims=None, fresh=5_000_000), row(role="dog")])
    rc, out, _ = S.run(["first-action", "--min-n", "1"], L)
    S.check("crew sem claim = 'NÃO MEDIDO', nunca número", rc == 0 and "[crew]" in out and "NÃO MEDIDO" in out and "5.000.000" not in out, out[-400:])
    rc, d, _ = S.js(["first-action", "--role", "crew", "--cutover", T], L)
    S.check("crew com cutover: sem âncora nos dois lados = 'NÃO MEDIDO', não 'dados insuficientes'", d["papeis"]["crew"]["veredito"].startswith("NÃO MEDIDO (sem âncora em ambos")
            and d["papeis"]["crew"]["veredito_turnos"].startswith("NÃO MEDIDO"), str(d["papeis"]["crew"]))
    rc, d, _ = S.js(["first-action", "--role", "crew"], L)
    c = d["papeis"]["crew"]
    S.check("crew em JSON: n=0, mediana null (não 0), veredito NÃO MEDIDO", c["lados"]["base"]["n"] == 0 and c["lados"]["base"]["mediana"] is None and c["veredito"].startswith("NÃO MEDIDO"), str(c))

    # ---- ledger: ausente / vazio / lixo / linha ruim ----
    rc, _, err = S.run(["first-action"], w / "nao-existe.jsonl")
    S.check("ledger ausente = SEM DADO (exit 3)", rc == 3 and "SEM DADO" in err, f"{rc} {err}")
    (w / "vazio.jsonl").write_text("", encoding="utf-8")
    rc, _, err = S.run(["first-action"], w / "vazio.jsonl")
    S.check("ledger vazio = SEM DADO (exit 3) pela leitura do ledger, não '0 sessões'", rc == 3 and "SEM DADO" in err and "nenhuma linha legível" in err, f"{rc} {err}")
    (w / "lixo.jsonl").write_text("não é json\n[1,2]\n{quebrado\n", encoding="utf-8")
    rc, _, err = S.run(["first-action"], w / "lixo.jsonl")
    S.check("ledger só com lixo = SEM DADO (exit 3), 3 linhas ilegíveis", rc == 3 and "3 ilegíveis" in err, f"{rc} {err}")
    write_ledger(L, [row()], extra_lines=["{quebrado"])
    rc, d, _ = S.js(["first-action", "--min-n", "1", "--role", "dog"], L)
    S.check("uma linha ruim entre as boas: contada (ilegiveis=1), o resto vale", rc == 0 and d["ilegiveis"] == 1 and d["papeis"]["dog"]["lados"]["base"]["n"] == 1)

    # ---- uso errado (exit 2) vence a leitura ----
    for name, args in (("--cutover sem fuso", ["--cutover", "2026-12-15T00:00:00"]), ("--cutover lixo", ["--cutover", "ontem"]),
                       ("--window-days 0", ["--window-days", "0"]), ("--min-n 0", ["--min-n", "0"])):
        rc, _, err = S.run(["first-action", *args], w / "nao-existe.jsonl")
        S.check(f"uso errado ({name}) = exit 2, antes de ler o ledger", rc == 2 and "uso errado" in err, f"{rc} {err}")

    # ---- tone ----
    f = w / "frag.md"
    f.write_text(SAMPLE_BAD, encoding="utf-8")
    rc, d, err = S.js(["tone", "--repo", str(w), "--path", "frag.md", "--by-section"], None)
    r = d["revs"]["WORKTREE"] if d else {}
    m = r.get("marcas", {})
    S.check("tone: conta 🚨 PROIBID* NUNCA ⚠ NÃO MUST CRITICAL SEMPRE em CAIXA ALTA (total 8)", r.get("ameaca") == 8 and m.get("🚨") == 1 and m.get("NUNCA") == 1 and m.get("⚠") == 1 and m.get("NÃO") == 1, str(r))
    S.check("tone: minúscula (nunca/não/sempre) e `{{/* … */}}` não contam", m.get("NUNCA") == 1 and m.get("SEMPRE") == 1 and m.get("🚨") == 1)
    S.check("tone: por seção td: (a=7, b=1)", r["secoes"]["td:core:a"]["ameaca"] == 7 and r["secoes"]["td:core:b"]["ameaca"] == 1, str(r.get("secoes")))
    f.write_text(SAMPLE_CALM, encoding="utf-8")
    rc, d, _ = S.js(["tone", "--repo", str(w), "--path", "frag.md"], None)
    S.check("tone: texto calmo = ameaça 0 COM bytes lidos (0 medido ≠ 0 por falta de leitura)", rc == 0 and d["revs"]["WORKTREE"]["ameaca"] == 0 and d["revs"]["WORKTREE"]["bytes"] > 100)
    rc, _, err = S.run(["tone", "--repo", str(w), "--path", "nao-existe.md"], None)
    S.check("tone: arquivo ausente = SEM DADO (exit 3)", rc == 3 and "SEM DADO" in err, f"{rc} {err}")
    (w / "vazio.md").write_text("  \n", encoding="utf-8")
    rc, _, err = S.run(["tone", "--repo", str(w), "--path", "vazio.md"], None)
    S.check("tone: texto vazio = SEM DADO (exit 3), não '0 ameaças'", rc == 3 and "SEM DADO" in err, f"{rc} {err}")
    rc, _, err = S.run(["tone", "--repo", str(w)], None)
    S.check("tone: --repo sem --path = uso errado (exit 2)", rc == 2, f"{rc} {err}")

    repo = w / "repo"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    (repo / "frag.md").write_text(SAMPLE_BAD, encoding="utf-8")
    git(repo, "add", "frag.md")
    git(repo, "commit", "-q", "-m", "antes")
    (repo / "frag.md").write_text(SAMPLE_CALM, encoding="utf-8")
    git(repo, "commit", "-q", "-am", "depois")
    rc, d, err = S.js(["tone", "--repo", str(repo), "--path", "frag.md", "--rev", "HEAD~1", "--rev", "HEAD"], None)
    S.check("tone: antes/depois por revisão do git (8 → 0, delta -8)", rc == 0 and d["revs"]["HEAD~1"]["ameaca"] == 8 and d["revs"]["HEAD"]["ameaca"] == 0 and d["delta"]["ameaca"] == -8, str((rc, err)))
    a, b = d["revs"]["HEAD~1"], d["revs"]["HEAD"]
    S.check("tone: bytes são os do texto RENDERIZADO (sem `{{/* … */}}`) e o delta é depois − antes", d and a["bytes"] < len(SAMPLE_BAD.encode("utf-8"))
            and d["delta"]["bytes"] == b["bytes"] - a["bytes"] and d["delta"]["fichas_est"] == b["fichas_est"] - a["fichas_est"], str(d))
    rc, _, err = S.run(["tone", "--repo", str(repo), "--path", "frag.md", "--rev", "nao-existe-rev"], None)
    S.check("tone: revisão inexistente = SEM DADO (exit 3)", rc == 3 and "SEM DADO" in err, f"{rc} {err}")


MUTANTS = (
    ("sessão sem claim vira custo 0", 'return ("claims_ilegivel" if unreadable else "sem_ancora"), None', 'return "medida", dict(fresh=0, cr=0, msgs=0, t0=parse_ts(row.get("first_ts")), via=None)'),
    ("borda da janela invertida (T vira ANTES)", "a <= t0 < b", "a < t0 <= b"),
    ("veredito troca o sinal", 'if hi < 0:\n        return f"menos {unit}"', 'if lo < 0:\n        return f"menos {unit}"'),
    ("marca de ameaça sem CAIXA ALTA", 're.compile(r"\\bNUNCA\\b")', 're.compile(r"\\bNUNCA\\b", re.I)'),
    ("fichas somam a leitura de cache", 'fresh += c["inp"] + c["out"] + c["cw5"] + c["cw1"]', 'fresh += c["inp"] + c["out"] + c["cw5"] + c["cw1"] + c["cr"]'),
    ("contador negativo aceito", "v >= 0", "True"),
    ("comentário de template conta", 'body = TEMPLATE_COMMENT.sub("", text)', "body = text"),
    ("mediana par pega só o de cima", "(s[n // 2 - 1] + s[n // 2]) / 2", "s[n // 2]"),
    ("--strict deixa via=ref entrar", '(c.get("via") == "ref" and not strict)', '(c.get("via") == "ref")'),
    ("mensagem sem timestamp medida mesmo assim", 'return "msgs_sem_ts", None', 'pass'),
    ("_pre ausente vira 0", 'return "pre_ausente", None', 'return "ok", dict(fresh=0, cr=0, msgs=0)'),
    ("lado vazio vira 'dados insuficientes'", 'if not before or not after:', 'if False:'),
    ("turnos usam o veredito das fichas", 'res["veredito_turnos"], tlo, thi = verdict(rec["antes"]["turnos"], rec["depois"]["turnos"], args.min_n, "turnos")', 'res["veredito_turnos"], tlo, thi = verdict(rec["antes"]["vals"], rec["depois"]["vals"], args.min_n, "turnos")'),
    ("ledger vazio não é SEM DADO", "    if not rows:\n        raise NoData", "    if False:\n        raise NoData"),
    # os que o selftest travado (boot-token-meter.raro.selftest.py, ga-6xerh7n) tem que reprovar: cada um devolve um dos defeitos de lá
    ("msgs_untimed ilegível é lido como 0", 'if not good_int(untimed):\n        return "msgs_untimed_ilegivel", None', "if not good_int(untimed):\n        untimed = 0"),
    ("claims que não é lista vira 'spawn ocioso'", 'if not isinstance(claims, list):\n        return "claims_ilegivel", None', 'if not isinstance(claims, list):\n        return "sem_ancora", None'),
    ("claims com elemento ilegível e sem âncora vira 'spawn ocioso'", 'return ("claims_ilegivel" if unreadable else "sem_ancora"), None', 'return "sem_ancora", None'),
    ("buckets que não é objeto vira '1ª mensagem era o claim'", 'if not isinstance(buckets, dict):\n        return "buckets_ilegivel", None', 'if not isinstance(buckets, dict):\n        return "pre_ausente", None'),
    ("--cutover vazio roda o modo base calado", "if args.cutover is not None:", "if args.cutover:"),
    ("flag de texto em branco aceita (first-action)", 'blank = blank_flags(args, "role")\n    if blank:', 'blank = blank_flags(args, "role")\n    if False:'),
    ("flag de texto em branco aceita (tone)", 'blank = blank_flags(args, "path", "rev", "repo")\n    if blank:', 'blank = blank_flags(args, "path", "rev", "repo")\n    if False:'),
    ("janela que sai do calendário vira traceback", "except OverflowError:\n        return None", "except KeyError:\n        return None"),
    ("data fora do calendário numa linha derruba a execução", "except (ValueError, OverflowError):", "except ValueError:"),
    ("teto da janela removido", "if args.window_days > MAX_WINDOW_DAYS:", "if False:"),
)


def main():
    w = Path(tempfile.mkdtemp(prefix="boot-meter-selftest."))
    try:
        S = Suite(TOOL)
        print(f"boot-token-meter.selftest: ferramenta = {TOOL}")
        cases(S, w)
        green, detail = run_raro(TOOL)
        S.check("selftest travado (boot-token-meter.raro.selftest.py) verde contra a ferramenta", green, detail)
        n_ok, fails = S.n_ok, S.fails
        mutant_fails = []
        if os.environ.get("BOOT_METER_SKIP_MUTANTS") != "1" and not fails:
            src = Path(TOOL).read_text(encoding="utf-8")
            print("controles de mutação:")
            jobs = []
            for i, (name, old, new) in enumerate(MUTANTS):
                if src.count(old) != 1:
                    mutant_fails.append(f"mutante '{name}': o trecho a trocar aparece {src.count(old)}x (esperado 1) — a tabela MUTANTS ficou velha")
                    print(f"  ✗ {mutant_fails[-1]}")
                    continue
                mp = w / f"mutante{i}.py"
                mp.write_text(src.replace(old, new), encoding="utf-8")
                mw = w / f"m{i}"
                mw.mkdir()
                jobs.append((name, mp, mw))

            def one(job):
                name, mp, mw = job
                MS = Suite(mp, quiet=True)
                try:
                    cases(MS, mw)
                except Exception as e:                       # um mutante que derruba a suíte inteira também foi pego
                    MS.fails.append(f"suíte caiu: {type(e).__name__}")
                green, detail = run_raro(mp)                 # o selftest travado também julga o mutante
                if not green:
                    MS.fails.append(f"selftest travado: {detail}")
                return name, MS.fails

            with ThreadPoolExecutor(max_workers=4) as pool:      # cada suíte é só subprocesso: threads bastam
                for name, mfails in pool.map(one, jobs):
                    if mfails:
                        n_ok += 1
                        print(f"  ✓ mutante '{name}' reprovado por: {mfails[0]}")
                    else:
                        mutant_fails.append(f"mutante '{name}' SOBREVIVEU")
                        print(f"  ✗ {mutant_fails[-1]}")
        fails = fails + mutant_fails
        print(f"\n{n_ok} ok, {len(fails)} falha(s)")
        for f in fails:
            print(f"  FALHOU: {f}")
        return 1 if fails else 0
    finally:
        shutil.rmtree(w, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
