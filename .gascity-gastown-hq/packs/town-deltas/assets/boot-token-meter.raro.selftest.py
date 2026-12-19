#!/usr/bin/env python3
"""boot-token-meter.raro.selftest.py — trava de teste da ga-6xerh7n (4 achados RARO do gate em ga-h92i9z3.3.1: o medidor de fichas do boot).
TRAVADO pelo repro-lock; mais casos vão em OUTRO arquivo. O selftest geral do medidor é o boot-token-meter.selftest.py (que também roda este).

Os quatro são o mesmo erro: entrada ilegível ou absurda que o medidor aceita e responde com um número ou um rótulo que parece medida e não é, ou com traceback.
 (1) msgs_untimed ilegível (linha de ledger editada à mão: string, null, ausente, true, negativo, float, lista) era lido como 0 e a sessão era MEDIDA (sondado: n=1).
     Tem de ficar fora e CONTADA, em coluna própria (msgs_untimed_ilegivel): "não sei se há mensagem sem timestamp" não é "nenhuma".
 (2) --cutover "" (variável de shell indefinida) é falso e rodava o modo base calado, exit 0. Tem de ser uso errado (exit 2), antes de ler o ledger. Irmãos do mesmo
     defeito, todos flag de texto dada em branco: --role "" (um papel de nome vazio), tone --path "" (media o fragmento padrão), tone --rev "" (lia o INDEX do git, `git
     show :arquivo`) e tone --repo "" (virava o diretório de trabalho).
 (3) claims ou buckets ilegíveis (não-lista / não-objeto, linha corrompida) saíam como sem_ancora ("spawn ocioso") e pre_ausente ("a 1ª mensagem era o claim"): rótulos
     que afirmam um fato que ninguém mediu. A sessão já ficava fora e contada; só o rótulo mentia. Passam a claims_ilegivel e buckets_ilegivel. Lista vazia e bucket sem
     `_pre` continuam sem_ancora e pre_ausente: esses SÃO fatos.
 (4) --window-days enorme (99999999) morria com OverflowError e traceback, exit 1. Tem de ser uso errado (exit 2); com --cutover, e com janela maior que o calendário
     inteiro (3.652.058 dias), vale ANTES de ler o ledger. Irmãos da mesma conta de data: --cutover colado no começo ou no fim do calendário, e um first_ts de linha que
     só estoura ao converter para UTC (0001-01-01T00:00:00+05:00), que derrubava a execução INTEIRA por UMA linha ruim: a linha passa a ser contada em sem_data.

Controles que já passam hoje: msgs_untimed=0 é medida e msgs_untimed=2 é msgs_sem_ts; --cutover só com espaço e tone --repo sem --path já eram uso errado; claims
vazia é sem_ancora; bucket {} e bucket sem `_pre` são pre_ausente; lixo ao lado de uma âncora legível não tira a âncora; --strict deixa via=ref como sem_ancora;
--window-days 365 (com e sem cutover) mede.
Uso: python3 -B -I boot-token-meter.raro.selftest.py   (rc 0 = verde; BOOT_METER_TOOL=<cópia do script> roda o teste contra um mutante)
"""
import itertools
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("BOOT_METER_TOOL") or HERE / "boot-token-meter.py")
MISSING = object()                       # campo AUSENTE da linha: o ledger de hoje sempre escreve os três, então ausente ≠ vazio
OK, BAD = [0], []
_SEQ = itertools.count()


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print(f"  FAIL {name} {str(extra)[:200]!r}")


def run(args, ledger=None):
    env = dict(os.environ, BTM_LEDGER=str(ledger or "/nonexistent/ledger.jsonl"), GC_CITY_PATH="/nonexistent")
    env.pop("BOOT_METER_SEED", None)
    p = subprocess.run([sys.executable, "-B", "-I", str(TOOL), *args], capture_output=True, text=True, env=env, timeout=120)
    return p.returncode, p.stdout, p.stderr


def pre_bucket(fresh=100000, msgs=3):
    return {"claude-sonnet-5-5|high": dict(inp=fresh - 3000, out=1000, cw5=2000, cw1=0, cr=0, think=0, msgs=msgs)}


def row(sid="s1", **over):
    """Sessão de dog LEGÍVEL e com âncora (o 1º claim), `_pre` de 100k. `over` troca campos; MISSING remove o campo."""
    r = dict(v=4, sid=sid, role="dog", first_ts="2026-12-17T10:00:00Z", msgs_untimed=0,
             claims=[dict(bead="ga-x", ts="2026-12-17T10:00:00Z", ok=True, via="claim")],
             buckets={"_pre": pre_bucket(), "ga-x": pre_bucket(777)})
    for k, v in over.items():
        if v is MISSING:
            r.pop(k, None)
        else:
            r[k] = v
    return r


def cases(w):
    ABSENT = w / "nao-existe.jsonl"                    # ledger que não existe: sair com 2 é provar que o uso errado venceu a leitura (ler primeiro dá 3)

    def ledger(*rows):
        p = w / f"l{next(_SEQ)}.jsonl"
        p.write_text("\n".join(json.dumps(r) for r in rows) + "\n", encoding="utf-8")
        return p

    def side(*rows, extra=()):
        """first-action --json do papel dog sobre as linhas dadas -> (rc, lado 'base', papel, texto)."""
        rc, out, err = run(["first-action", "--min-n", "1", "--role", "dog", "--json", *extra], ledger(*rows))
        # vazio → n/a (com rc 0 a ferramenta sempre imprime o JSON); falhou/ilegível → (rc, None, None, texto): o caso reprova COM a saída, nunca passa por não ter o que olhar
        try:
            d = json.loads(out)["papeis"]["dog"]
            return rc, d["lados"]["base"], d, err
        except (ValueError, KeyError, TypeError):
            return rc, None, None, (out + err)[-300:]

    def excluded(name, rows, reason, extra=()):
        rc, s, _, txt = side(*rows, extra=extra)
        check(name, rc == 0 and s is not None and s["n"] == 0 and s["fora"] == {reason: 1}, (rc, s, txt))

    def usage_error(name, args, ledger_path, flag=None):
        rc, out, err = run(args, ledger_path)
        check(name, rc == 2 and "uso errado" in err and (flag is None or flag in err) and "Traceback" not in err and not out.strip(), (rc, out[:80], err))

    # ---- (1) msgs_untimed ilegível ----
    print("• (1) msgs_untimed ilegível")
    for label, val in (("string", "muitas"), ("string vazia", ""), ("null", None), ("ausente", MISSING), ("true", True), ("false", False), ("negativo", -3), ("float", 2.0), ("lista", [1])):
        excluded(f"(1) msgs_untimed {label}: fora e CONTADA (msgs_untimed_ilegivel=1), nunca lida como 0", [row(msgs_untimed=val)], "msgs_untimed_ilegivel")
    rc, s, _, txt = side(row(msgs_untimed=0))
    check("(1) controle: msgs_untimed=0 é medida (n=1, nada fora)", rc == 0 and s is not None and s["n"] == 1 and s["fora"] == {}, (rc, s, txt))
    excluded("(1) controle: msgs_untimed=2 segue sendo msgs_sem_ts", [row(msgs_untimed=2)], "msgs_sem_ts")

    # ---- (2) --cutover vazio e os irmãos (flag de texto em branco) ----
    print("• (2) flag de texto em branco")
    ok_ledger = ledger(row())
    usage_error("(2) --cutover '' = uso errado (exit 2), não o modo base calado", ["first-action", "--min-n", "1", "--role", "dog", "--cutover", ""], ok_ledger, "--cutover")
    usage_error("(2) --cutover '' vence a leitura do ledger: exit 2 mesmo com o ledger ausente", ["first-action", "--cutover", ""], ABSENT, "--cutover")
    usage_error("(2) controle: --cutover só com espaço já era uso errado", ["first-action", "--cutover", "  "], ABSENT, "--cutover")
    repo = w / "repo"
    repo.mkdir()
    for a in (("init", "-q", "-b", "main"), ("add", "frag.md"), ("commit", "-q", "-m", "x")):
        if a[0] == "add":
            (repo / "frag.md").write_text("{{/* td:a */ -}}\nNUNCA faça isso. 🚨\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", *a], capture_output=True, check=True)
    for label, args, flag in (("first-action --role ''", ["first-action", "--role", ""], "--role"),
                              ("tone --path '' (sem --repo)", ["tone", "--path", ""], "--path"),
                              ("tone --rev ''", ["tone", "--repo", str(repo), "--path", "frag.md", "--rev", ""], "--rev"),
                              ("tone --repo ''", ["tone", "--repo", "", "--path", "frag.md"], "--repo")):
        usage_error(f"(2) irmão: {label} = uso errado (exit 2), nunca outro alvo calado", args, ABSENT, flag)
    usage_error("(2) controle: tone --repo sem --path já era uso errado", ["tone", "--repo", str(repo)], ABSENT)

    # ---- (3) claims e buckets ilegíveis ----
    print("• (3) claims e buckets ilegíveis")
    # os valores FALSOS que não são do tipo certo (0, "", false, {}, para claims; 0, "", false, [], para buckets) são o caso clássico de "vazio" lido no lugar de "ilegível"
    for label, val in (("string", "ga-x"), ("string vazia", ""), ("null", None), ("ausente", MISSING), ("objeto", {"a": 1}), ("objeto vazio", {}), ("número", 5), ("zero", 0), ("false", False),
                       ("lista de números", [1, 2]), ("lista de strings", ["ga-x"]), ("via desconhecida", [dict(bead="ga-x", ts="2026-12-17T10:00:00Z", ok=True, via="?")])):
        excluded(f"(3) claims {label}: claims_ilegivel, não o 'spawn ocioso' (sem_ancora)", [row(claims=val)], "claims_ilegivel")
    for label, val in (("string", "x"), ("string vazia", ""), ("null", None), ("ausente", MISSING), ("lista", [1]), ("lista vazia", []), ("número", 7), ("zero", 0), ("false", False)):
        excluded(f"(3) buckets {label}: buckets_ilegivel, não '1ª mensagem era o claim' (pre_ausente)", [row(buckets=val)], "buckets_ilegivel")
    excluded("(3) controle: claims [] é sem_ancora (spawn ocioso de verdade)", [row(claims=[])], "sem_ancora")
    excluded("(3) controle: buckets {} é pre_ausente", [row(buckets={})], "pre_ausente")
    excluded("(3) controle: buckets sem `_pre` é pre_ausente", [row(buckets={"ga-x": pre_bucket(777)})], "pre_ausente")
    rc, s, _, txt = side(row(claims=[1, dict(bead="ga-x", ts="2026-12-17T10:00:00Z", ok=True, via="claim")]))
    check("(3) controle: lixo ao lado de uma âncora legível não tira a âncora (n=1)", rc == 0 and s is not None and s["n"] == 1 and s["fora"] == {}, (rc, s, txt))
    excluded("(3) controle: --strict com só via=ref segue sem_ancora", [row(claims=[dict(bead="ga-x", ts="2026-12-17T10:00:00Z", ok=None, via="ref")])], "sem_ancora", extra=("--strict",))

    # ---- (4) --window-days enorme e o calendário ----
    print("• (4) janela e calendário")
    for n in ("99999999", "800000", "3652058", "3652059", "1000000000", "10000000000000000000000"):
        usage_error(f"(4) --window-days {n} (base) = uso errado (exit 2), sem traceback", ["first-action", "--min-n", "1", "--role", "dog", "--window-days", n], ok_ledger, "--window-days")
        usage_error(f"(4) --window-days {n} (cutover) = uso errado (exit 2), sem traceback",
                    ["first-action", "--min-n", "1", "--role", "dog", "--window-days", n, "--cutover", "2026-12-15T00:00:00Z"], ok_ledger, "--window-days")
    usage_error("(4) janela maior que o calendário vence a leitura: exit 2 mesmo com o ledger ausente", ["first-action", "--window-days", "99999999"], ABSENT, "--window-days")
    usage_error("(4) cutover + janela que sai do calendário vence a leitura: exit 2 mesmo com o ledger ausente",
                ["first-action", "--window-days", "800000", "--cutover", "2026-12-15T00:00:00Z"], ABSENT, "--window-days")
    for t in ("9999-12-31T00:00:00Z", "0001-01-01T00:00:00Z", "0001-01-01T00:00:00+05:00", "9999-12-31T23:59:59-05:00"):
        usage_error(f"(4) irmão: --cutover {t} (no limite do calendário) = uso errado (exit 2), sem traceback", ["first-action", "--min-n", "1", "--role", "dog", "--cutover", t], ok_ledger, "--cutover")
        usage_error(f"(4) irmão: --cutover {t} (no limite do calendário) vence a leitura do ledger: exit 2 com o ledger ausente", ["first-action", "--cutover", t], ABSENT, "--cutover")
    for extra in ((), ("--cutover", "2026-12-15T00:00:00Z")):
        rc, out, err = run(["first-action", "--min-n", "1", "--role", "dog", "--window-days", "365", *extra], ok_ledger)
        check(f"(4) controle: --window-days 365{' com cutover' if extra else ''} mede (exit 0)", rc == 0 and "Traceback" not in err, (rc, err))
    for ts in ("0001-01-01T00:00:00+05:00", "9999-12-31T23:59:59-05:00"):
        rc, s, d, txt = side(row(sid="boa"), row(sid="ruim", first_ts=ts))
        check(f"(4) irmão: first_ts {ts} em UMA linha: a linha é contada em sem_data e o resto vale", rc == 0 and d is not None and d["sem_data"] == 1 and s["n"] == 1, (rc, d, txt))
    rc, out, err = run(["first-action", "--min-n", "1", "--role", "dog"], ledger(row(sid="boa"), row(sid="topo", first_ts="9999-12-31T23:59:59.999999Z")))
    check("(4) irmão: sessão no último instante do calendário não vira traceback (a janela não cabe)", rc in (2, 3) and "Traceback" not in err, (rc, err))


def main():
    if not TOOL.is_file():
        print(f"boot-token-meter.raro.selftest: ferramenta ausente ({TOOL})", file=sys.stderr)
        return 2
    w = Path(tempfile.mkdtemp(prefix="boot-meter-raro."))
    try:
        print(f"boot-token-meter.raro.selftest: ferramenta = {TOOL}")
        cases(w)
    finally:
        shutil.rmtree(w, ignore_errors=True)
    print(f"\n{OK[0]} ok, {len(BAD)} falhas")
    return 1 if BAD else 0


if __name__ == "__main__":
    sys.exit(main())
