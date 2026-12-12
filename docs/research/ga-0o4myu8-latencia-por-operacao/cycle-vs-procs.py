#!/usr/bin/env python3
"""ga-0o4myu8 — ciclo do reconciliador (cycle.finish) por hora UTC e contra o nº de revisores/refinadores vivos.

Uso: python3 -I cycle-vs-procs.py [CIDADE]      (CIDADE padrão: $GC_CITY_PATH)
Só leitura: lê .gc/runtime/session-reconciler-trace/segments/**/segment-*.jsonl e .gc/machine-utilization.jsonl.
Saída: (1) tabela dia × hora UTC com a média do ciclo em s; (2) correlação hora a hora e faixas de n_reviewer_procs.
"""
import collections, glob, json, math, os, sys, time

city = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("GC_CITY_PATH", ".")

# --- ciclos: média por hora UTC ---
cyc = collections.defaultdict(list)
# vazio (nenhum segmento) → tabela vazia e o aviso abaixo; falhou/ilegível (linha que não é JSON, sem duration_ms ou sem ts) → a linha é pulada, nunca vira 0 s
for f in sorted(glob.glob(os.path.join(city, ".gc/runtime/session-reconciler-trace/segments/*/*/*/segment-*.jsonl"))):
    for line in open(f, errors="replace"):
        if "cycle.finish" not in line:
            continue
        try:
            r = json.loads(line)
        except ValueError:
            continue
        d = r.get("duration_ms")
        ts = r.get("ts") or r.get("time") or r.get("timestamp")
        if not isinstance(d, (int, float)) or not isinstance(ts, str):
            continue
        cyc[ts[5:13]].append(d / 1000.0)  # "MM-DDTHH"
if not cyc:
    sys.exit("nenhum cycle.finish encontrado em " + city)

# --- amostrador: n_reviewer_procs por hora UTC ---
util = collections.defaultdict(list)
# vazio (arquivo sem a chave) → hora sem amostra, fora da correlação; falhou/ilegível (arquivo ausente, linha torta) → idem, a correlação sai com menos horas
up = os.path.join(city, ".gc/machine-utilization.jsonl")
if os.path.exists(up):
    for line in open(up, errors="replace"):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        ts, v = r.get("ts"), r.get("n_reviewer_procs")
        if isinstance(ts, (int, float)) and isinstance(v, (int, float)):
            util[time.strftime("%m-%dT%H", time.gmtime(ts))].append(v)

days = sorted({k[:5] for k in cyc})
print("média do ciclo (s) por hora UTC   [BRT = UTC-3]")
print("dia   " + " ".join("%3d" % h for h in range(24)))
for dd in days:
    cells = []
    for h in range(24):
        v = cyc.get("%sT%02d" % (dd, h))
        cells.append("%3d" % (sum(v) / len(v)) if v else "  -")
    print(dd + "  " + " ".join(cells))

xs, ys = [], []
for h, v in cyc.items():
    if util.get(h):
        xs.append(sum(util[h]) / len(util[h]))
        ys.append(sum(v) / len(v))
if len(xs) > 2:
    n = len(xs)
    mx, my = sum(xs) / n, sum(ys) / n
    sx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    sy = math.sqrt(sum((y - my) ** 2 for y in ys))
    r = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / (sx * sy) if sx and sy else float("nan")
    print("\nn_reviewer_procs × ciclo médio: %d horas, r = %.2f (correlação, não causa)" % (n, r))
    bins = collections.defaultdict(list)
    for x, y in zip(xs, ys):
        bins[int(x // 4) * 4].append(y)
    for k in sorted(bins):
        print("  %2d-%2d procs: %3d horas, ciclo médio %4.0f s" % (k, k + 3, len(bins[k]), sum(bins[k]) / len(bins[k])))
