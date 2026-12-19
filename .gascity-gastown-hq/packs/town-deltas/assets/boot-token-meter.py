#!/usr/bin/env python3
"""boot-token-meter.py — ga-h92i9z3.3 (épico "Trash Mountain", frente 4: tom das instruções).

A hipótese (palestra Yegge, 29/11): instrução ameaçadora faz o agente gastar fichas validando o ambiente e ficar tímido. Dois números
decidem se reescrever o tom das instruções valeu a pena:

  first-action  FICHAS ATÉ A 1ª AÇÃO ÚTIL num boot de worker. Âncora = o 1º claim de bead da sessão (o ledger de tokens guarda o que veio
                ANTES dele no bucket `_pre`; ver bead-token-meter.py). Fichas = as NOVAS (entrada + saída + escrita de cache, a definição do
                claude-quota-check); a leitura de cache vai em coluna à parte. Por papel (dog, wa-worker, ps-worker, crew), mediana e p90.
                Com --cutover, compara a janela ANTES com a janela DEPOIS (intervalo de confiança por bootstrap, semente fixa).
  tone          QUANTAS MARCAS DE AMEAÇA o texto das instruções tem (🚨 ❌ ⚠ PROIBID* NUNCA NEVER MUST CRITICAL OBRIGATÓRI* IMPERATIV* NÃO SEMPRE,
                em CAIXA ALTA — minúscula é tom calmo e não conta), mais bytes e fichas estimadas, por seção `td:`; em uma ou mais revisões
                do git (ou o arquivo em disco) para ver o antes/depois da reescrita.

Definições (cada uma é uma decisão; o selftest trava todas):
  * só conta sessão COM âncora. Sessão sem claim é spawn ocioso: o `_pre` dela é a sessão inteira, não o boot — fica fora, CONTADA em
    `sem_ancora`, nunca como custo 0. `via=ref` (worker com bead já atribuído; âncora = 1º comando que cita o bead) conta mas é sinalizada
    (`via_ref`); --strict mede só `via=claim`.
  * sessão sem `_pre` (a 1ª mensagem já era o claim), com `_pre` ilegível (não-objeto, valor não-inteiro ou negativo), sem dia legível ou com
    mensagem sem timestamp (não dá para posicionar antes/depois do claim) fica FORA e CONTADA em colunas próprias (`pre_ausente`,
    `pre_ilegivel`, `sem_data`, `msgs_sem_ts`): nenhuma vira 0.
  * "não sei" nunca ganha o rótulo de um fato. Campo que o ledger SEMPRE escreve (`claims` lista, `buckets` objeto, `msgs_untimed` inteiro >= 0) e que veio
    ausente ou de outro tipo (linha corrompida ou editada à mão) fica FORA e CONTADO em coluna própria: `claims_ilegivel` (não `sem_ancora`, que é a lista
    vazia de verdade: spawn ocioso; vale também para lista sem âncora legível e com elemento que não lê), `buckets_ilegivel` (não `pre_ausente`, que é o
    objeto sem `_pre`) e `msgs_untimed_ilegivel` (não 0: "não sei se há mensagem sem timestamp" não é "nenhuma").
  * o dia é o UTC da 1ª mensagem da sessão. Sem --cutover: janela base = os --window-days (7) dias até a sessão mais nova do ledger. Com
    --cutover T: ANTES = [T-W, T), DEPOIS = [T, T+W); sessão que começa exatamente em T é DEPOIS.
  * veredito (mediana DEPOIS − mediana ANTES, IC 95% por bootstrap): lado sem nenhuma sessão ancorada = "NÃO MEDIDO"; n < --min-n (30) em
    qualquer lado = "dados insuficientes"; IC todo < 0 = "menos fichas"; todo > 0 = "mais fichas"; senão "sem diferença detectável". Duas
    métricas, cada uma com o seu veredito: FICHAS novas (a econômica) e TURNOS até a 1ª ação (a comportamental: o agente que "valida o
    ambiente" dá mais turnos; não depende de o cache do prompt estar quente ou frio, que torna as fichas do dog bimodais — ~1/3 das sessões em ~15 k). Outras mudanças de prompt na mesma janela confundem
    a comparação — o relatório do bead diz quais.
  * crew quase não faz claim: o papel aparece como "NÃO MEDIDO" (sem âncora) ou "dados insuficientes", nunca com número inventado.

Uso:  boot-token-meter.py first-action [--cutover AAAA-MM-DDTHH:MM:SSZ] [--window-days N] [--role R ...] [--strict] [--min-n N] [--por-dia] [--json]
      boot-token-meter.py tone [--rev REV|WORKTREE ...] [--path CAMINHO] [--repo DIR] [--by-section] [--json]
Saída 0 = lido; 2 = uso errado (--cutover ilegível, vazio ou sem fuso; --window-days/--min-n que não é inteiro > 0; --window-days cuja janela sai do calendário, ano 1..9999;
--role/--path/--rev/--repo em branco, que é o que `--role "$VAR"` vira com a VAR indefinida) — sempre ANTES de ler o ledger, exceto a janela base que sai do calendário
só a partir da sessão mais nova do ledger; 3 = SEM DADO (ledger ausente, vazio ou sem linha legível; revisão/arquivo ilegível; texto vazio) — nunca "0 sessões" nem
"0 ameaças" por falta de leitura. Data ou janela fora do calendário (ano 1..9999), numa flag ou numa linha do ledger, nunca sai como traceback (exit 1).
Ambiente: BTM_LEDGER (ledger; padrão $GC_CITY_PATH/.gc/token-ledger/sessions.jsonl), BOOT_METER_SEED (semente do bootstrap; padrão fixa).
"""
import argparse
import datetime as dt
import json
import math
import os
import random
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
CITY = Path(os.environ.get("GC_CITY_PATH") or HERE.parents[2])
LEDGER = Path(os.environ.get("BTM_LEDGER") or CITY / ".gc" / "token-ledger" / "sessions.jsonl")
SCHEMA_MIN = 4                                    # o `_pre` e `claims[].via` nascem no schema 4 do ledger
DEFAULT_ROLES = ("dog", "wa-worker", "ps-worker", "crew")
CHARS_PER_TOKEN = 2.2                              # a medida de docs/pool-preamble-per-role.md (português + código): ESTIMATIVA, rotulada assim na saída
BOOT_B = 1000                                      # reamostragens do bootstrap
MAX_WINDOW_DAYS = (dt.datetime.max - dt.datetime.min).days   # 3652058: janela maior que o calendário inteiro (ano 1..9999) não cabe em data nenhuma
SEED = int(os.environ.get("BOOT_METER_SEED") or 20261218)

# as marcas de ameaça: (nome na saída, regex). Só CAIXA ALTA / emoji de alarme: a mesma palavra em minúscula é tom calmo e não conta.
MARKERS = (
    ("🚨", re.compile("🚨")), ("❌", re.compile("❌")), ("⚠", re.compile("⚠")),
    ("PROIBID*", re.compile(r"PROIBID\w*")), ("NUNCA", re.compile(r"\bNUNCA\b")), ("NEVER", re.compile(r"\bNEVER\b")),
    ("MUST", re.compile(r"\bMUST\b")), ("CRITICAL", re.compile(r"\bCRITICAL\b")), ("OBRIGATÓRI*", re.compile(r"\bOBRIGATÓRI\w*")),
    ("IMPERATIV*", re.compile(r"\bIMPERATIV\w*")), ("NÃO", re.compile(r"\bNÃO\b")), ("SEMPRE", re.compile(r"\bSEMPRE\b")),
)
SHOUT = re.compile(r"\b[A-ZÁÉÍÓÚÂÊÔÃÕÇ]{4,}\b")  # palavras em CAIXA ALTA de 4+ letras (siglas incluídas): contexto, fora do total de ameaça
TEMPLATE_COMMENT = re.compile(r"\{\{/\*.*?\*/\s*-?\}\}", re.S)      # `{{/* … */ -}}`: o prompt renderizado não paga por ele
SECTION_MARK = re.compile(r"\{\{/\*\s*(td:[\w:-]+)\s*\*/\s*-?\}\}")


class NoData(Exception):
    """SEM DADO: a leitura falhou ou veio vazia — o chamador sai com 3, nunca imprime zero."""


# ----------------------------------------------------------------------------- estatística
def median(xs):
    s = sorted(xs)
    n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def percentile(xs, p):
    s = sorted(xs)
    return s[max(0, math.ceil(p / 100 * len(s)) - 1)]


def boot_diff_ci(before, after):
    """IC 95% da diferença das medianas (DEPOIS − ANTES) por bootstrap, semente fixa: o mesmo ledger dá o mesmo veredito."""
    rng = random.Random(SEED)
    diffs = sorted(median(rng.choices(after, k=len(after))) - median(rng.choices(before, k=len(before))) for _ in range(BOOT_B))
    return diffs[int(0.025 * BOOT_B)], diffs[int(0.975 * BOOT_B) - 1]


def verdict(before, after, min_n, unit="fichas"):
    """vazio → lado sem nenhuma sessão ancorada = "NÃO MEDIDO" (nunca "dados insuficientes": não é pouco, é nada); falhou/ilegível → n < min_n
    = "dados insuficientes"; senão o IC decide."""
    if not before or not after:
        lado = "ambos os lados" if not before and not after else ("ANTES" if not before else "DEPOIS")
        return f"NÃO MEDIDO (sem âncora em {lado})", None, None
    if len(before) < min_n or len(after) < min_n:
        return "dados insuficientes", None, None
    lo, hi = boot_diff_ci(before, after)
    if hi < 0:
        return f"menos {unit}", lo, hi
    if lo > 0:
        return f"mais {unit}", lo, hi
    return "sem diferença detectável", lo, hi


# ----------------------------------------------------------------------------- ledger
def read_ledger(path):
    """Linhas JSON do ledger -> (rows, linhas_ilegiveis).
    vazio → arquivo sem nenhuma linha: NoData (nunca "0 sessões"); falhou/ilegível → OSError, ou nenhuma linha legível: NoData;
    linha ilegível isolada (JSON quebrado, não-objeto) → contada em `bad` e fora das contas, o resto vale."""
    try:
        text = Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError as e:
        raise NoData(f"ledger ilegível ({path}): {e}")
    rows, bad = [], 0
    for ln in text.splitlines():
        if not ln.strip():
            continue
        try:
            r = json.loads(ln)
        except ValueError:
            bad += 1
            continue
        if isinstance(r, dict):
            rows.append(r)
        else:
            bad += 1
    if not rows:
        raise NoData(f"ledger sem nenhuma linha legível ({path}; {bad} ilegíveis)")
    return rows, bad


def parse_ts(s):
    """ISO 8601 com fuso -> datetime UTC; None se não for (sem fuso também é None: "sem fuso" não é UTC por suposição).
    vazio → texto vazio é texto que não é data: None, como qualquer outro; falhou/ilegível → não é texto, não é ISO, não tem fuso, ou a conversão para UTC sai do
    calendário (0001-01-01T00:00:00+05:00 vira o ano 0): None, nunca OverflowError — uma linha ruim do ledger não derruba a execução inteira."""
    if not isinstance(s, str):
        return None
    try:
        d = dt.datetime.fromisoformat(s.strip().replace("Z", "+00:00"))
        return d.astimezone(dt.timezone.utc) if d.tzinfo else None
    except (ValueError, OverflowError):
        return None


def place_windows(cut, end, win):
    """Janelas {lado: (início, fim)}, cada uma o intervalo [início, fim): com cutover, ANTES [cut-win, cut) e DEPOIS [cut, cut+win); sem ele, a base vale de end-win até
    end INCLUSIVE — o fim guardado é end + 1 µs, para a sessão mais nova entrar. vazio → n/a; falhou/ilegível → a conta de data sai do calendário (ano < 1 ou > 9999):
    None, e o chamador responde uso errado (exit 2), nunca o OverflowError."""
    try:
        if cut is not None:
            return {"antes": (cut - win, cut), "depois": (cut, cut + win)}
        return {"base": (end - win, end + dt.timedelta(microseconds=1))}
    except OverflowError:
        return None


def blank_flags(args, *names):
    """Flags de texto dadas SEM texto — `--role "$VAR"` com a VAR indefinida chega como "" — entre as `names`: lista dos nomes (`--role`...), vazia se nenhuma.
    vazio → nenhuma em branco: lista vazia e a execução segue; falhou/ilegível → n/a (só inspeciona o que o argparse já entregou: None = flag não dada, texto, ou lista de
    textos). --cutover fica de fora: o parse_ts dele já recusa texto em branco."""
    blank = []
    for name in names:
        val = getattr(args, name)
        for item in (val if isinstance(val, list) else [val]):
            if item is not None and not item.strip():
                blank.append("--" + name)
    return sorted(set(blank))


def good_int(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0


def pre_cost(row):
    """`_pre` da sessão -> (estado, custo). estado: "ok" | o motivo de exclusão que o classify devolve: "pre_ausente" | "pre_ilegivel" | "buckets_ilegivel".
    vazio → `buckets` sem `_pre` = "pre_ausente" (a 1ª mensagem já era o claim: um fato; fora, contada, nunca 0); falhou/ilegível → `buckets` que não é objeto =
    "buckets_ilegivel" (o ledger sempre o escreve: não sei se havia `_pre`, então não é "pre_ausente"); `_pre` que não é objeto, com bucket que não é objeto ou
    contador que não é inteiro >= 0 = "pre_ilegivel" (fora, contada)."""
    buckets = row.get("buckets")
    if not isinstance(buckets, dict):
        return "buckets_ilegivel", None
    if "_pre" not in buckets:
        return "pre_ausente", None
    pre = buckets["_pre"]
    if not isinstance(pre, dict) or not pre:
        return "pre_ilegivel", None
    fresh = cr = msgs = 0
    for model_effort, c in pre.items():
        if not isinstance(c, dict):
            return "pre_ilegivel", None
        for k in ("inp", "out", "cw5", "cw1", "cr", "msgs"):
            if not good_int(c.get(k)):
                return "pre_ilegivel", None
        fresh += c["inp"] + c["out"] + c["cw5"] + c["cw1"]
        cr += c["cr"]
        msgs += c["msgs"]
    return "ok", dict(fresh=fresh, cr=cr, msgs=msgs)


def classify(row, strict):
    """Uma sessão -> ("medida", dict) | (motivo_de_exclusão, None). A ordem importa: a âncora vem antes de tudo (sem âncora o `_pre` nem é o boot)."""
    v = row.get("v")
    if not isinstance(v, int) or v < SCHEMA_MIN:
        return "schema_antigo", None
    # vazio → lista [] = nenhum claim = "sem_ancora" (spawn ocioso: um fato); falhou/ilegível → não é lista (o ledger sempre a escreve), ou lista sem âncora legível e com
    # elemento que não lê (não é objeto, ou `via` fora de claim|ref) = "claims_ilegivel": não sei se havia âncora, então não é "sem_ancora"
    claims = row.get("claims")
    if not isinstance(claims, list):
        return "claims_ilegivel", None
    first = None
    unreadable = False
    for c in claims:
        if not isinstance(c, dict) or c.get("via") not in ("claim", "ref"):
            unreadable = True
        elif c.get("via") == "claim" or (c.get("via") == "ref" and not strict):
            first = c
            break
    if first is None:
        return ("claims_ilegivel" if unreadable else "sem_ancora"), None
    # vazio → n/a (o ledger sempre escreve um inteiro: 0 = nenhuma mensagem sem timestamp, e a sessão vale); falhou/ilegível → ausente, null, string, bool, negativo, float,
    # lista: não sei se há mensagem sem timestamp = "msgs_untimed_ilegivel", fora e contada, nunca lida como 0
    untimed = row.get("msgs_untimed")
    if not good_int(untimed):
        return "msgs_untimed_ilegivel", None
    if untimed > 0:
        return "msgs_sem_ts", None
    t0 = parse_ts(row.get("first_ts"))
    if t0 is None:
        return "sem_data", None
    state, cost = pre_cost(row)
    if state != "ok":
        return state, None
    return "medida", dict(cost, t0=t0, via=first.get("via"))


def summarize(vals):
    return dict(n=len(vals), mediana=median(vals), p90=percentile(vals, 90)) if vals else dict(n=0, mediana=None, p90=None)


def first_action(args):
    for flag, val in (("--window-days", args.window_days), ("--min-n", args.min_n)):
        if not isinstance(val, int) or val <= 0:
            return usage(f"{flag} tem de ser inteiro > 0")
    if args.window_days > MAX_WINDOW_DAYS:
        return usage(f"--window-days {args.window_days} não cabe no calendário (no máximo {MAX_WINDOW_DAYS} dias, o ano 1 ao 9999)")
    blank = blank_flags(args, "role")
    if blank:
        return usage(f"{', '.join(blank)} sem valor (variável de shell indefinida?)")
    cut = None
    # vazio → flag não dada (None): modo base; "" não é "não dada": vai ao parse_ts, que o recusa (exit 2) em vez de rodar o modo base calado; falhou/ilegível → uso errado
    if args.cutover is not None:
        cut = parse_ts(args.cutover)
        if cut is None:
            return usage("--cutover tem de ser ISO 8601 COM fuso, dentro do calendário em UTC (ex.: 2026-12-18T21:00:00Z)")
    win = dt.timedelta(days=args.window_days)
    sides = None
    if cut is not None:
        sides = place_windows(cut, None, win)                 # com cutover só os argumentos decidem as janelas: o uso errado vence a leitura do ledger
        if sides is None:
            return usage(f"--window-days {args.window_days} em volta de --cutover {args.cutover} sai do calendário (ano 1..9999)")
    rows, bad = read_ledger(LEDGER)
    stamps = [t for t in (parse_ts(r.get("first_ts")) for r in rows) if t]
    if not stamps:
        raise NoData("ledger sem nenhuma sessão com first_ts legível")
    end = max(stamps)
    if cut is None:
        sides = place_windows(None, end, win)                 # a base ancora na sessão mais nova: só depois de ler o ledger se sabe se a janela cabe
        if sides is None:
            return usage(f"--window-days {args.window_days} a partir da sessão mais nova do ledger ({end.strftime('%Y-%m-%d')}) sai do calendário (ano 1..9999)")
    roles = args.role or list(DEFAULT_ROLES)
    out = dict(ledger=str(LEDGER), linhas=len(rows), ilegiveis=bad, cutover=args.cutover, janela_dias=args.window_days, strict=bool(args.strict),
               min_n=args.min_n, ledger_ate=end.strftime("%Y-%m-%dT%H:%M:%SZ"), papeis={})
    for role in roles:
        rec = {side: dict(vals=[], fora={}, via_ref=0, turnos=[], cache_read=[], dias={}) for side in sides}
        total_role = sem_data = 0
        for r in rows:
            if r.get("role") != role:
                continue
            total_role += 1
            why, c = classify(r, args.strict)
            side = None
            t0 = parse_ts(r.get("first_ts"))
            if t0 is None:
                sem_data += 1                             # sem dia legível não dá para pôr em janela nenhuma: CONTADA no papel, nunca calada
                continue
            side = next((s for s, (a, b) in sides.items() if a <= t0 < b), None)
            if side is None:
                continue                                  # fora das janelas = outro período, não "sem dado"
            slot = rec[side]
            if c is None:
                slot["fora"][why] = slot["fora"].get(why, 0) + 1
                continue
            slot["vals"].append(c["fresh"])
            slot["turnos"].append(c["msgs"])
            slot["cache_read"].append(c["cr"])
            slot["via_ref"] += 1 if c["via"] == "ref" else 0
            slot["dias"].setdefault(c["t0"].strftime("%Y-%m-%d"), []).append(c["fresh"])
        res = dict(sessoes_no_ledger=total_role, sem_data=sem_data, lados={})
        for side, slot in rec.items():
            s = summarize(slot["vals"])
            s.update(turnos_mediana=median(slot["turnos"]) if slot["turnos"] else None,
                     cache_read_mediana=median(slot["cache_read"]) if slot["cache_read"] else None,
                     via_ref=slot["via_ref"], fora=slot["fora"],
                     por_dia={d: dict(n=len(v), mediana=median(v)) for d, v in sorted(slot["dias"].items())})
            res["lados"][side] = s
        if cut:
            res["veredito"], lo, hi = verdict(rec["antes"]["vals"], rec["depois"]["vals"], args.min_n)
            res["dif_mediana"] = None if lo is None else dict(
                valor=median(rec["depois"]["vals"]) - median(rec["antes"]["vals"]), ic95=[lo, hi])
            # a 2ª métrica, a do comportamento: TURNOS até a 1ª ação (não depende de o cache do prompt estar quente ou frio, que é o que torna as fichas do dog bimodais)
            res["veredito_turnos"], tlo, thi = verdict(rec["antes"]["turnos"], rec["depois"]["turnos"], args.min_n, "turnos")
            res["dif_turnos"] = None if tlo is None else dict(
                valor=median(rec["depois"]["turnos"]) - median(rec["antes"]["turnos"]), ic95=[tlo, thi])
        else:
            n = res["lados"]["base"]["n"]
            res["veredito"] = "NÃO MEDIDO (sem âncora)" if n == 0 else ("dados insuficientes" if n < args.min_n else "base medida")
        out["papeis"][role] = res
    if args.json:
        print(json.dumps(out, ensure_ascii=False, indent=2, sort_keys=True))
    else:
        render_first_action(out, sides, args)
    return 0


def fmt(v):
    return "—" if v is None else (f"{v:,.0f}".replace(",", ".") if isinstance(v, (int, float)) else str(v))


def render_first_action(out, sides, args):
    print("boot-token-meter first-action — fichas NOVAS (entrada+saída+escrita de cache) antes da 1ª ação útil (1º claim de bead)")
    print(f"ledger: {out['ledger']} — {out['linhas']} linhas lidas, {out['ilegiveis']} ilegíveis; mais nova: {out['ledger_ate']}")
    for side, (a, b) in sides.items():
        print(f"janela {side}: {a.strftime('%Y-%m-%d %H:%M')}Z .. {b.strftime('%Y-%m-%d %H:%M')}Z ({out['janela_dias']} dias; dia = UTC da 1ª mensagem)"
              + ("  [só via=claim]" if out["strict"] else ""))
    for role, res in out["papeis"].items():
        print(f"\n[{role}]  sessões no ledger: {res['sessoes_no_ledger']}" + (f" (sem dia legível: {res['sem_data']})" if res["sem_data"] else "")
              + f"  — fichas: {res['veredito']}" + (f"; turnos: {res['veredito_turnos']}" if "veredito_turnos" in res else ""))
        for side, s in res["lados"].items():
            if s["n"] == 0:
                print(f"  {side:7} NÃO MEDIDO: 0 sessões com âncora na janela" + (f"  (fora: {s['fora']})" if s["fora"] else ""))
                continue
            print(f"  {side:7} n={s['n']}  mediana={fmt(s['mediana'])}  p90={fmt(s['p90'])}  turnos(med)={fmt(s['turnos_mediana'])}  "
                  f"cache-read(med)={fmt(s['cache_read_mediana'])}  via_ref={s['via_ref']}" + (f"  fora: {s['fora']}" if s["fora"] else ""))
            if args.por_dia:
                for d, v in s["por_dia"].items():
                    print(f"            {d}  n={v['n']}  mediana={fmt(v['mediana'])}")
        if res.get("dif_mediana"):
            d = res["dif_mediana"]
            print(f"  depois − antes (mediana de fichas): {fmt(d['valor'])}  IC95% [{fmt(d['ic95'][0])}, {fmt(d['ic95'][1])}]")
        if res.get("dif_turnos"):
            d = res["dif_turnos"]
            print(f"  depois − antes (mediana de turnos): {fmt(d['valor'])}  IC95% [{fmt(d['ic95'][0])}, {fmt(d['ic95'][1])}]")
    print("\nfora = sessões sem âncora (spawn ocioso) ou sem dado legível: contadas, nunca como 0. Fichas = inp+out+cw5+cw1 do bucket `_pre` do ledger.")


# ----------------------------------------------------------------------------- tone
def read_text(repo, path, rev):
    """Texto do arquivo na revisão (ou em disco) -> str.
    vazio → texto sem nada além de espaço: NoData (nunca "0 ameaças"); falhou/ilegível → git/arquivo que não abre: NoData."""
    if rev == "WORKTREE":
        p = Path(repo) / path
        try:
            text = p.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as e:
            raise NoData(f"arquivo ilegível ({p}): {e}")
    else:
        try:
            r = subprocess.run(["git", "-C", str(repo), "show", f"{rev}:{path}"], capture_output=True, timeout=60)
        except (OSError, subprocess.SubprocessError) as e:
            raise NoData(f"git show {rev}:{path} falhou: {e}")
        if r.returncode != 0:
            raise NoData(f"git show {rev}:{path} falhou (rc {r.returncode}): {r.stderr.decode('utf-8', 'replace').strip()[:200]}")
        try:
            text = r.stdout.decode("utf-8")
        except UnicodeDecodeError as e:
            raise NoData(f"{rev}:{path} não é UTF-8: {e}")
    if not text.strip():
        raise NoData(f"{rev}:{path} está vazio")
    return text


def count_marks(text):
    """Texto -> dict de marcas. O que está em `{{/* … */}}` não é renderizado e não conta."""
    body = TEMPLATE_COMMENT.sub("", text)
    marks = {name: len(rx.findall(body)) for name, rx in MARKERS}
    return dict(marcas=marks, ameaca=sum(marks.values()), caixa_alta=len(SHOUT.findall(body)), bytes=len(body.encode("utf-8")),
                fichas_est=round(len(body) / CHARS_PER_TOKEN))


def split_sections(text):
    marks = list(SECTION_MARK.finditer(text))
    if not marks:
        return {"(sem marcador td:)": text}
    secs = {"(antes do 1º marcador)": text[:marks[0].start()]}
    for i, m in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
        secs[m.group(1)] = secs.get(m.group(1), "") + text[m.end():end]
    return secs


def tone(args):
    blank = blank_flags(args, "path", "rev", "repo")
    if blank:
        return usage(f"{', '.join(blank)} sem valor (variável de shell indefinida?)")
    if args.repo is not None and not args.path:
        return usage("--repo exige --path (o caminho do arquivo dentro dele)")
    repo = Path(args.repo) if args.repo is not None else None
    if repo is None:
        top = subprocess.run(["git", "-C", str(HERE), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
        if top.returncode != 0:
            raise NoData(f"não achei a raiz do git a partir de {HERE}")
        repo = Path(top.stdout.strip()).resolve()
    path = args.path or os.path.relpath(HERE.parent / "template-fragments" / "town-deltas.template.md", repo)
    revs = args.rev or ["WORKTREE"]
    out = dict(path=path, revs={})
    for rev in revs:
        text = read_text(repo, path, rev)
        rec = count_marks(text)
        rec["secoes"] = {k: count_marks(v) for k, v in split_sections(text).items()} if args.by_section else None
        out["revs"][rev] = rec
    if len(revs) >= 2:
        a, b = out["revs"][revs[0]], out["revs"][revs[-1]]
        out["delta"] = dict(de=revs[0], para=revs[-1], ameaca=b["ameaca"] - a["ameaca"], bytes=b["bytes"] - a["bytes"],
                            fichas_est=b["fichas_est"] - a["fichas_est"])
    if args.json:
        print(json.dumps(out, ensure_ascii=False, indent=2, sort_keys=True))
        return 0
    print(f"boot-token-meter tone — marcas de ameaça (CAIXA ALTA / emoji de alarme) em {path}; fichas = bytes/chars÷{CHARS_PER_TOKEN} ESTIMADAS")
    for rev, rec in out["revs"].items():
        print(f"\n[{rev}]  ameaça={rec['ameaca']}  caixa-alta(4+)={rec['caixa_alta']}  bytes={rec['bytes']}  fichas≈{rec['fichas_est']}")
        print("  " + "  ".join(f"{k}={v}" for k, v in rec["marcas"].items()))
        if rec["secoes"]:
            for sec, s in rec["secoes"].items():
                if s["ameaca"]:
                    print(f"    {sec:34} ameaça={s['ameaca']:3}  bytes={s['bytes']}")
    if "delta" in out:
        d = out["delta"]
        print(f"\nδ {d['de']} → {d['para']}: ameaça {d['ameaca']:+d}  bytes {d['bytes']:+d}  fichas≈ {d['fichas_est']:+d}")
    return 0


def usage(msg):
    print(f"boot-token-meter: uso errado: {msg}", file=sys.stderr)
    return 2


def main(argv=None):
    ap = argparse.ArgumentParser(prog="boot-token-meter.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    fa = sub.add_parser("first-action")
    fa.add_argument("--cutover")
    fa.add_argument("--window-days", type=int, default=7)
    fa.add_argument("--role", action="append")
    fa.add_argument("--strict", action="store_true")
    fa.add_argument("--min-n", type=int, default=30)
    fa.add_argument("--por-dia", action="store_true")
    fa.add_argument("--json", action="store_true")
    tn = sub.add_parser("tone")
    tn.add_argument("--rev", action="append")
    tn.add_argument("--path")
    tn.add_argument("--repo")
    tn.add_argument("--by-section", action="store_true")
    tn.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)
    try:
        return first_action(args) if args.cmd == "first-action" else tone(args)
    except NoData as e:
        print(f"boot-token-meter: SEM DADO: {e}", file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main())
