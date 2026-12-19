#!/usr/bin/env python3
"""token-pace-mode.py — ga-nx5cqvk.5 (épico "Economia de tokens P0", decisão 7 do Athos, 18/12): acima do ritmo semanal o Pilot pausa P3, depois P2. P0 e P1 NUNCA param.

## Contents
  Regra · Três estados · Subcomandos e ambiente

## Regra
Ritmo da frota = MÉDIA da projeção semanal de cada conta medida (o cálculo do merged-token-meter.py, P0.1). Conta no teto entra pelo ritmo REAL (100% ÷ fração decorrida),
não por 100. Conta NÃO medida fica fora da média; com menos da metade medida (ou sem conta no store) a frota é "não sei" e o freio não decide.
  nível 0 solto · nível 1 P3/P4 pausados (liga > 100%, desliga < 90%) · nível 2 P2/P3/P4 pausados (liga > 150% E P3 parado há >= 2 h, desliga < 120% e volta ao nível 1).
Entre a saída e a entrada o nível fica como estava (histerese). P3 sempre liga antes de P2 e P2 sempre desliga antes de P3. Quem aplica é o Pilot (_filter_candidates).

## Três estados
Decisão: ritmo medido / não medido (store ausente, ilegível, sem conta, poucas contas): não medido NÃO muda o nível e NÃO refresca `at`; passadas STALE_S (2 h) o leitor devolve
`unknown`. Leitura (`level`): 0 / 1 / 2 / unknown; estado ausente, ilegível, nível fora de 0..2, `at` velho ou do futuro = unknown, nunca 0. Quem lê `unknown` despacha como
sempre (fail-open) mas LOGA, para "solto" e "ninguém soube dizer" não parecerem a mesma coisa.
Quando o estado ANTERIOR não dá para herdar, o tick DIZ isso numa linha WARN com o caminho e o motivo: arquivo que existe e é ilegível, ou sem `level` 0..2, recomeça solto (nível 0); nível 1/2 sem `p3_since` válido mantém o
nível, mas a espera do P2 recomeça (o `since` ocupa o lugar do p3_since). Arquivo ausente (a 1ª varredura) recomeça solto sem aviso. Aviso (notify) que pendura ou falha (inclusive texto que não vira argumento de processo) não
derruba o tick: o estado já está gravado e o Pilot precisa do nível.

## Subcomandos e ambiente
  tick [--dry-run] [--off]  mede, decide, grava .gc/token-pace.state, avisa (notify) na MUDANÇA de nível e imprime o nível em vigor (0|1|2|unknown), o contrato do Pilot. --dry-run não grava nem avisa.
                    --off = o botão PILOT_TOKEN_PACE=off do operador (ga-8zcw617): mesmo efeito do arquivo token-pace.off (grava level=0 com `at` fresco, avisa uma vez, imprime 0), para quem só LÊ o
                    estado (o reconciler) deixar de ver o nível 1/2 antigo e voltar a alarmar P2/P3; o Pilot o passa em toda varredura em que o botão está off.
  level             só lê o estado e imprime 0|1|2|unknown.
  Estado: level= since= p3_since= pace= measured= accounts= at=. Kill switch: touch .gc/token-pace.off (nível 0, avisado uma vez). Log: .gc/logs/token-pace-mode.log.
  TOKEN_PACE_{STATE_FILE,OFF_FILE,LOG,NOTIFY_CMD,NOTIFY_TIMEOUT_S,STALE_S,P3_ENTER,P3_EXIT,P2_ENTER,P2_EXIT,P2_AFTER_S}; limiar torto volta ao padrão com WARN no log. MTM_USAGE_STORE/MTM_NOW: os do medidor.
  NOTIFY_TIMEOUT_S (padrão 10, só encurta) é o prazo do aviso: o tick inteiro tem de caber no `timeout 30` que o Pilot põe em volta dele.
"""
import argparse
import datetime as dt
import importlib.util
import math
import os
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
CITY = Path(os.environ.get("GC_CITY_PATH") or os.environ.get("GC_CITY") or "/Users/athos/gt/.gascity-gastown-hq")
LEVEL_WORDS = {0: "nada pausado", 1: "P3 pausado", 2: "P2 e P3 pausados"}
# Prazo do aviso (notify), em segundos. O Pilot põe `timeout 30` em volta do tick (pilot-dispatcher.sh) e o estado já está gravado quando o aviso sai: um aviso que pendura até o fim desse prazo faz o Pilot matar o tick,
# a varredura solta com "could not run" e o aviso se perde (o tick seguinte não vê mudança). Por isso o aviso cabe FOLGADO no prazo do Pilot (o selftest lê o `timeout N` de lá e exige no máximo metade);
# TOKEN_PACE_NOTIFY_TIMEOUT_S só encurta.
NOTIFY_TIMEOUT_S = 10


def _load_mtm():
    spec = importlib.util.spec_from_file_location("merged_token_meter", HERE / "merged-token-meter.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules["merged_token_meter"] = mod
    spec.loader.exec_module(mod)
    return mod


mtm = _load_mtm()


def _path(env, rel):
    return Path(os.environ.get(env) or CITY / rel)


def state_path():
    return _path("TOKEN_PACE_STATE_FILE", ".gc/token-pace.state")


def off_path():
    return _path("TOKEN_PACE_OFF_FILE", ".gc/token-pace.off")


def log_path():
    return _path("TOKEN_PACE_LOG", ".gc/logs/token-pace-mode.log")


class Cfg:
    """Limiares do freio. Padrões = a decisão; o ambiente os troca."""

    def __init__(self, enter1=100.0, exit1=90.0, enter2=150.0, exit2=120.0, p2_after_s=7200, stale_s=7200, warns=None, notify_timeout_s=NOTIFY_TIMEOUT_S):
        self.enter1, self.exit1, self.enter2, self.exit2 = enter1, exit1, enter2, exit2
        # a MESMA lista que o chamador recebeu: `warns or []` trocava uma lista ainda vazia por outra, e o aviso que o load_cfg acrescenta depois (limiares incoerentes) não chegava ao log
        self.p2_after_s, self.stale_s, self.warns = p2_after_s, stale_s, warns if warns is not None else []
        self.notify_timeout_s = notify_timeout_s


def load_cfg():
    warns = []

    def num(name, default, integer=False):
        # vazio (variável ausente ou em branco) -> o padrão, sem aviso; falhou/ilegível (texto, NaN, infinito, negativo) -> o padrão COM aviso no log: um limiar torto nunca desliga o freio calado
        raw = os.environ.get(name)
        if raw is None or not raw.strip():
            return default
        try:
            v = float(raw)
            if not math.isfinite(v) or v < 0:
                raise ValueError(raw)
            return int(v) if integer else v
        except ValueError:
            warns.append(f"WARN: {name}={raw!r} não é um número válido (>= 0); usando o padrão {default}")
            return default

    d = Cfg()
    nt = num("TOKEN_PACE_NOTIFY_TIMEOUT_S", NOTIFY_TIMEOUT_S)
    # fora de (0, padrão] -> o padrão COM aviso: zero mataria o aviso na largada e acima do padrão ele deixaria de caber folgado no prazo do Pilot (o knob só encurta)
    if not 0 < nt <= NOTIFY_TIMEOUT_S:
        warns.append(f"WARN: TOKEN_PACE_NOTIFY_TIMEOUT_S={nt:g} fora de (0, {NOTIFY_TIMEOUT_S:g}]: o aviso tem de caber folgado no `timeout` do Pilot; usando {NOTIFY_TIMEOUT_S:g}")
        nt = NOTIFY_TIMEOUT_S
    c = Cfg(num("TOKEN_PACE_P3_ENTER", d.enter1), num("TOKEN_PACE_P3_EXIT", d.exit1), num("TOKEN_PACE_P2_ENTER", d.enter2), num("TOKEN_PACE_P2_EXIT", d.exit2),
            num("TOKEN_PACE_P2_AFTER_S", d.p2_after_s, True), max(1, num("TOKEN_PACE_STALE_S", d.stale_s, True)), warns, notify_timeout_s=nt)
    # histerese invertida (saída >= entrada) ou P2 que liga antes do P3: os quatro limiares voltam juntos ao padrão — meia correção deixaria o freio piscando
    if not (c.exit1 < c.enter1 < c.enter2 and c.exit2 < c.enter2):
        warns.append(f"WARN: limiares incoerentes (P3 {c.exit1:g}/{c.enter1:g}, P2 {c.exit2:g}/{c.enter2:g}: precisa saída < entrada e P3 < P2); usando os padrões")
        c.enter1, c.exit1, c.enter2, c.exit2 = d.enter1, d.exit1, d.enter2, d.exit2
    return c


# ------------------------------------------------------------------------------------------------ decisão
def next_level(prev, pace, now, p3_since, cfg):
    """-> (nível, p3_since). Puro. P3 liga acima de enter1; P2 só liga com P3 já parado há p2_after_s; P2 desliga antes de P3 (histerese nos dois degraus)."""
    lvl = prev
    if lvl == 0 and pace > cfg.enter1:
        lvl, p3_since = 1, now
    if lvl == 1 and pace > cfg.enter2 and now - p3_since >= cfg.p2_after_s:
        lvl = 2
    if lvl == 2 and pace < cfg.exit2:
        lvl = 1
    if lvl == 1 and pace < cfg.exit1:
        lvl = 0
    return lvl, p3_since


def fleet_pace(accounts, now):
    """-> dict(pace|None, measured, total, need, per, why). Média da projeção das contas MEDIDAS; menos da metade medida (ou nenhuma conta) = pace None."""
    per, paces = [], []
    for i, a in enumerate(accounts):
        p = mtm.project_account(a, now, i)
        v, pace = p["verdict"], None
        # vazio (nao-medido, sem ritmo) -> fora da média, nunca 0; falhou/ilegível (a data da janela, já lida pelo medidor, não relê) -> a conta fica fora
        if v in ("chega", "nao-chega"):
            pace = p["projected_pct"]
        elif v == "no-teto":
            try:
                end = mtm.btm.parse_ts(p["resets_at"])
                frac = (now - (end - dt.timedelta(hours=mtm.WEEK_H))).total_seconds() / (mtm.WEEK_H * 3600.0)
                if frac > 0:
                    pct = float(p["percent"])
                    pace = pct / frac
            except Exception:
                pace = None
        per.append(dict(label=p["label"], verdict=v, pace=None if pace is None else round(pace, 1)))
        if pace is not None:
            paces.append(pace)
    total = len(accounts)
    need = max(1, math.ceil(total / 2)) if total else 1
    if not paces or len(paces) < need:
        why = "store de uso sem nenhuma conta" if not total else f"só {len(paces)} de {total} contas medidas (precisa de {need})"
        return dict(pace=None, measured=len(paces), total=total, need=need, per=per, why=why)
    return dict(pace=sum(paces) / len(paces), measured=len(paces), total=total, need=need, per=per, why=None)


# ------------------------------------------------------------------------------------------------ estado
def read_state_why(path):
    """-> (campos, motivo). `campos` = dict chave->valor do arquivo ({} se não tem nenhuma linha `chave=valor`), ou None se não deu para ler. `motivo` só vem quando o arquivo EXISTE e não deu para ler (sem permissão,
    não decodifica, é uma pasta): arquivo AUSENTE é (None, None), a 1ª varredura, não um erro. Linha sem `=` é ignorada."""
    # vazio (arquivo sem nenhuma linha `chave=valor`) -> ({}, None); ausente -> (None, None); falhou/ilegível (sem permissão, não decodifica, pasta no lugar) -> (None, "<Erro>: <texto>"). Para o leitor os três são "não sei" (unknown, solto COM log),
    # nunca "nível 0 medido"; para o tick (restore_state) só o ausente recomeça calado: o vazio e o ilegível recomeçam DIZENDO que perderam o nível
    try:
        text = Path(path).read_text()
    except FileNotFoundError:
        return None, None
    except (OSError, ValueError) as e:       # ValueError cobre UnicodeDecodeError
        return None, f"{type(e).__name__}: {e}"[:200]
    out = {}
    for ln in text.splitlines():
        if "=" in ln:
            k, v = ln.split("=", 1)
            out.setdefault(k.strip(), v.strip())
    return out, None


def read_state(path):
    """-> dict de campos, ou None. Arquivo ausente/ilegível = None (o leitor diz unknown); linha sem `=` é ignorada. O motivo de uma falha está em read_state_why."""
    return read_state_why(path)[0]


def restore_state(st, why, now_s, where):
    """-> (prev, since, p3_since, avisos): o que o tick herda do estado gravado (`st`, `why` = o que read_state_why devolveu). O que não dá para herdar recomeça SOLTO (nível 0, o lado inerte: solto, como o leitor ao dizer unknown) e vira uma
    linha WARN em `avisos`, porque o nível e o p3_since de antes se perdem (um P2 na faixa 120..150 é solto antes da hora e a espera do P2 recomeça). Nível 1/2 sem p3_since válido mantém o nível e põe o `since` no lugar do p3_since, também com aviso.
    Arquivo AUSENTE (a 1ª varredura) recomeça solto, sem aviso."""
    # vazio (ausente: st e why são None) -> nível 0 SEM aviso, o começo normal; falhou/ilegível (existe e não deu para ler, não traz `level` 0..2, ou nível 1/2 sem p3_since aproveitável) -> nível 0 (ou o since no lugar do p3_since) COM aviso, nunca calado
    avisos = []
    prev = _int((st or {}).get("level"))
    if why:
        avisos.append(f"WARN: estado anterior {where} ilegível ({why}) — recomeçando do nível 0: o nível e o p3_since de antes se perderam")
    elif st is not None and prev not in (0, 1, 2):
        got = repr(st["level"][:40]) if "level" in st else "chave ausente"
        avisos.append(f"WARN: estado anterior {where} sem `level` 0..2 aproveitável (level: {got}) — recomeçando do nível 0: o nível e o p3_since de antes se perderam")
    if prev not in (0, 1, 2):
        prev = 0
    raw_since, raw_p3 = _int((st or {}).get("since")), _int((st or {}).get("p3_since"))
    since = raw_since if raw_since is not None and raw_since > 0 else now_s                  # zero, negativo ou lixo não é instante: um p3_since "desde sempre" ligaria o P2 na hora
    p3_since = raw_p3 if raw_p3 is not None and raw_p3 > 0 else since
    if prev in (1, 2) and p3_since != raw_p3:
        got = repr(st["p3_since"][:40]) if "p3_since" in st else "chave ausente"
        avisos.append(f"WARN: estado anterior {where}: nível {prev} sem `p3_since` válido (p3_since: {got}) — usando {p3_since}; a espera do P2 recomeça daí")
    return prev, since, p3_since, avisos


def _int(v):
    try:
        return int(v)
    except (TypeError, ValueError):
        return None


def level_from_state(st, now_s, stale_s):
    """'0' | '1' | '2' | 'unknown'. Ausente, nível fora de 0..2, `at` ilegível, velho ou do futuro = unknown (nunca 0)."""
    if not st:
        return "unknown"
    lvl, at = st.get("level"), _int(st.get("at"))
    if lvl not in ("0", "1", "2") or at is None:
        return "unknown"
    if now_s - at > stale_s or at > now_s + 60:
        return "unknown"
    return lvl


def write_state(path, fields):
    """-> True se o estado ficou gravado, False se não (com log). Nunca levanta: o tick ainda tem a decisão a devolver ao Pilot."""
    p = Path(path)
    tmp = p.with_name(p.name + f".tmp.{os.getpid()}")
    try:
        p.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text("".join(f"{k}={v}\n" for k, v in fields.items()))
        os.replace(tmp, p)
        return True
    except OSError as e:
        log(f"WARN: não consegui gravar o estado {p} ({type(e).__name__}: {e})")
        try:
            tmp.unlink()
        except OSError:
            pass
        return False


def log(msg):
    line = f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] [token-pace] {msg}\n"
    try:
        p = log_path()
        p.parent.mkdir(parents=True, exist_ok=True)
        with open(p, "a") as f:
            f.write(line)
    except OSError:
        sys.stderr.write(line)


def notify(title, prio, msg, dry, timeout_s=NOTIFY_TIMEOUT_S):
    if dry:
        log(f"[dry-run] avisaria: {title} — {msg}")
        return
    # vazio (o aviso não saiu) -> a decisão já está no estado e no log; falhou (comando ausente, saída != 0, demora além de `timeout_s`, texto que não vira argumento de processo) -> uma linha no log, nunca derruba o tick nem o segura além do prazo:
    # o estado já está gravado e o Pilot precisa do nível. A saída do notify nunca é lida, então `errors="replace"`: bytes inválidos nela não viram exceção (e, com rc 0, também não são falha nem entram no log)
    try:
        r = subprocess.run([os.environ.get("TOKEN_PACE_NOTIFY_CMD") or "notify", "-t", title, "-p", str(prio), msg], capture_output=True, text=True, errors="replace", timeout=timeout_s)
        if r.returncode != 0:
            log(f"WARN: notify falhou (rc={r.returncode}, título={title!r}) — a mudança está no estado e neste log")
    except subprocess.TimeoutExpired:
        log(f"WARN: notify não respondeu em {timeout_s:g}s (título={title!r}) — o aviso se perdeu; a mudança está no estado e neste log")
    except (OSError, ValueError, subprocess.SubprocessError) as e:      # ValueError: o texto do aviso (rótulo de conta incluso) tem NUL ou não codifica, então não vira argumento de processo
        log(f"WARN: notify falhou ({type(e).__name__}) — a mudança está no estado e neste log")


def _fmt(x):
    return "n/a" if x is None else f"{x:.0f}"


def _who(fp):
    return ", ".join(f"{p['label']} {p['pace']:.0f}%" for p in fp["per"] if p["pace"] is not None) or "nenhuma conta medida"


def _message(cfg, prev, nxt, fp, forced):
    """`forced`: False | True (arquivo token-pace.off) | "env" (o botão PILOT_TOKEN_PACE=off do Pilot, `tick --off`)."""
    # (título, prioridade, corpo) da mudança prev -> nxt. O corpo diz o que parou, por quê e quando volta; o rótulo da conta, nunca o e-mail.
    ritmo = f"ritmo da frota {_fmt(fp['pace'])}% da semana ({fp['measured']}/{fp['total']} contas medidas: {_who(fp)})"
    off_hint = "Desligar à mão: touch .gc/token-pace.off"
    if forced == "env":
        return ("🔋 Freio de tokens DESLIGADO à mão", 3, f"Botão PILOT_TOKEN_PACE=off ligado no Pilot: P3 e P2 voltam a despachar. {ritmo}.")
    if forced:
        return ("🔋 Freio de tokens DESLIGADO à mão", 3, f"Arquivo token-pace.off presente: P3 e P2 voltam a despachar. {ritmo}.")
    if nxt == 0:
        return ("🔋 Freio de tokens solto", 3, f"{ritmo} caiu abaixo de {cfg.exit1:g}%. O Pilot volta a despachar P3 e P2.")
    if nxt == 2:
        return ("🔋 Freio de tokens: P2 PAUSADO também", 4,
                f"{ritmo}, acima de {cfg.enter2:g}% com P3 já parado. O Pilot para de despachar P2 e P3; P0 e P1 seguem. P2 volta abaixo de {cfg.exit2:g}%. {off_hint}")
    if prev == 2:
        return ("🔋 Freio de tokens: P2 liberado, P3 segue parado", 3, f"{ritmo} caiu abaixo de {cfg.exit2:g}%. P3 volta abaixo de {cfg.exit1:g}%.")
    return ("🔋 Freio de tokens: P3 PAUSADO", 4,
            f"{ritmo}, acima de {cfg.enter1:g}%. O Pilot para de despachar P3 (raros inclusos); P0, P1 e P2 seguem. P2 também para se passar de {cfg.enter2:g}% "
            f"com P3 parado há {cfg.p2_after_s / 3600:g} h. Volta abaixo de {cfg.exit1:g}%. {off_hint}")


# ------------------------------------------------------------------------------------------------ subcomandos
def cmd_tick(a):
    cfg = load_cfg()
    now = mtm.now_utc()
    now_s = int(now.timestamp())
    for w in cfg.warns:
        log(w)
    sp = state_path()
    st, st_why = read_state_why(sp)
    # estado ausente ou sem nível aproveitável: recomeça do solto (o leitor segue dizendo unknown até o próximo estado gravado); só o ausente (1ª varredura) recomeça calado, o resto (inclusive nível 1/2 sem p3_since) diz no log o que perdeu
    prev, since, p3_since, avisos = restore_state(st, st_why, now_s, sp)
    for w in avisos:
        log(w)
    dry = a.dry_run

    # vazio/falhou na leitura do store -> NÃO MEDIDO: nível e `at` ficam como estavam (o leitor envelhece até unknown), com o motivo no log
    accts, why = mtm.load_store(mtm.USAGE_STORE)
    fp = fleet_pace(accts, now) if accts is not None else dict(pace=None, measured=0, total=0, need=1, per=[], why=why)

    # vazio (sem --off e sem arquivo token-pace.off) -> segue pela medição normal; falhou/ilegível (stat do arquivo off com erro) -> o que `exists()` já decidia antes do --off (nunca um 0 inventado por este código)
    forced_by = "env" if a.off else (True if off_path().exists() else False)
    if forced_by:
        # o aviso só sai depois de o estado ficar gravado: sem estado o `prev` seguinte seria o antigo e o mesmo aviso se repetiria a cada varredura
        saved = dry or write_state(state_path(), dict(level=0, since=now_s if prev != 0 else since, p3_since=0, pace=_fmt(fp["pace"]), measured=fp["measured"],
                                                      accounts=fp["total"], at=now_s))
        if prev != 0:
            log((f"botão PILOT_TOKEN_PACE=off do Pilot (tick --off)" if forced_by == "env" else f"kill switch {off_path()} presente") + f" — freio forçado a 0 (era {prev})")
            if saved:
                title, prio, body = _message(cfg, prev, 0, fp, forced=forced_by)
                notify(title, prio, body, dry, cfg.notify_timeout_s)
        print(0)
        return 0

    if fp["pace"] is None:
        log(f"NAO-MEDIDO ({fp['why']}) — nível {prev} mantido, `at` não refrescado (o leitor vira unknown depois de {cfg.stale_s}s)")
        print(level_from_state(st, now_s, cfg.stale_s))
        return 0

    nxt, p3_since = next_level(prev, fp["pace"], now_s, p3_since, cfg)
    if nxt != prev:
        since = now_s
    if nxt == 0:
        p3_since = 0
    # grava ANTES de avisar: o aviso é por MUDANÇA em relação ao estado gravado, então sem gravar ele se repetiria a cada varredura; a decisão ainda vale para esta varredura
    saved = dry or write_state(state_path(), dict(level=nxt, since=since, p3_since=p3_since, pace=f"{fp['pace']:.1f}", measured=fp["measured"], accounts=fp["total"], at=now_s))
    if nxt != prev:
        log(f"MUDOU {prev} -> {nxt}: ritmo {fp['pace']:.1f}% ({fp['measured']}/{fp['total']} contas: {_who(fp)})")
        if saved:
            title, prio, body = _message(cfg, prev, nxt, fp, forced=False)
            notify(title, prio, body, dry, cfg.notify_timeout_s)
        else:
            log("aviso de mudança NÃO enviado: o estado não pôde ser gravado e o aviso se repetiria a cada varredura")
    else:
        log(f"nível {nxt} ({LEVEL_WORDS[nxt]}) ritmo {fp['pace']:.1f}% ({fp['measured']}/{fp['total']} contas) — P3 liga >{cfg.enter1:g}/desliga <{cfg.exit1:g}; P2 liga >{cfg.enter2:g}/desliga <{cfg.exit2:g}")
    print(nxt)
    return 0


def cmd_level(a):
    print(level_from_state(read_state(state_path()), int(mtm.now_utc().timestamp()), load_cfg().stale_s))
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    tk = sub.add_parser("tick")
    tk.add_argument("--dry-run", action="store_true")
    tk.add_argument("--off", action="store_true", help="o botão PILOT_TOKEN_PACE=off do Pilot: força o nível 0 no estado (como o arquivo token-pace.off)")
    sub.add_parser("level")
    a = p.parse_args(argv)
    return cmd_level(a) if a.cmd == "level" else cmd_tick(a)


if __name__ == "__main__":
    sys.exit(main())
