#!/usr/bin/env python3
"""token-pace-mode.selftest.py — ga-nx5cqvk.5: o freio por ritmo semanal (P3, depois P2) tem que decidir certo. Hermético: store de uso, estado, log e notify sintéticos.
Cada caso existe por um erro que este freio teria: ritmo = MÉDIA das contas medidas (conta no teto pelo ritmo real; não medida fora da média, nunca 0); menos da metade medida ou
store sem conta = "não sei"; histerese (P3 100/90, P2 150/120 só após 2 h de P3); leitura em três estados (0/1/2/unknown, estado ilegível/velho/futuro = unknown, nunca 0);
medição que falha não refresca `at` nem derruba o nível; notify uma vez por MUDANÇA e que falha não derruba; kill switch; --dry-run; estado que não grava; limiar torto volta ao padrão.
Controles de mutação: cada mutante da tabela MUTANTS tem que ser reprovado por pelo menos um caso."""
import datetime as dt
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("TPM_TOOL") or HERE / "token-pace-mode.py")
NOW = dt.datetime(2026, 12, 18, 12, 0, 0, tzinfo=dt.timezone.utc)
NOW_ENV = NOW.strftime("%Y-%m-%dT%H:%M:%SZ")
NOW_S = int(NOW.timestamp())

FAILS = []
N_OK = 0


def check(name, cond, detail=""):
    global N_OK
    if cond:
        N_OK += 1
        print(f"  ✓ {name}")
    else:
        FAILS.append(name)
        print(f"  ✗ {name} {detail}")


def load_tool():
    spec = importlib.util.spec_from_file_location("token_pace_mode_under_test", TOOL)
    mod = importlib.util.module_from_spec(spec)
    sys.modules["token_pace_mode_under_test"] = mod
    spec.loader.exec_module(mod)
    return mod


def acct(label, pace, frac=0.5, ok=True, stale=False, now=NOW):
    """Conta cuja projeção linear é `pace`% com `frac` da janela decorrida (pace < 100/frac para o percentual caber em < 100), relativa a `now`."""
    pct = pace * frac
    ends = now + dt.timedelta(hours=7 * 24 * (1 - frac))
    return dict(label=label, ok=ok, stale=stale, weekly_all=dict(percent=pct, resets_at=ends.strftime("%Y-%m-%dT%H:%M:%SZ")))


def acct_capped(label, frac):
    ends = NOW + dt.timedelta(hours=7 * 24 * (1 - frac))
    return dict(label=label, ok=True, stale=False, weekly_all=dict(percent=100, resets_at=ends.strftime("%Y-%m-%dT%H:%M:%SZ")))


def fleet(pace, n=4, now=NOW):
    return [acct(f"c{i + 1}", pace, now=now) for i in range(n)]


class Env:
    """Um diretório hermético: store de uso, estado, log, notify falso."""

    def __init__(self, tmp, name):
        self.d = Path(tmp) / name
        self.d.mkdir()
        self.store = self.d / "usage.json"
        self.state = self.d / "token-pace.state"
        self.off = self.d / "token-pace.off"
        self.log = self.d / "token-pace-mode.log"
        self.notes = self.d / "notify.log"
        self.fake = self.d / "notify-fake.sh"
        self.fake.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{self.notes}"\n')
        self.fake.chmod(0o755)
        self.now, self.extra = NOW_ENV, {}

    def put(self, accounts):
        self.store.write_text(json.dumps(dict(updated_at=NOW_ENV, accounts=accounts)))

    def env(self):
        e = dict(os.environ)
        for k in [k for k in e if k.startswith("TOKEN_PACE_") or k.startswith("MTM_")]:
            del e[k]
        e.update(MTM_USAGE_STORE=str(self.store), MTM_NOW=self.now, TOKEN_PACE_STATE_FILE=str(self.state), TOKEN_PACE_OFF_FILE=str(self.off),
                 TOKEN_PACE_LOG=str(self.log), TOKEN_PACE_NOTIFY_CMD=str(self.fake), BTM_LEDGER=str(self.d / "x"), BTM_GATE_LOG=str(self.d / "y"))
        e.update(self.extra)
        return e

    def run(self, *args):
        return subprocess.run([sys.executable, "-I", str(TOOL), *args], capture_output=True, text=True, env=self.env(), timeout=60)

    def tick(self, *extra):
        r = self.run("tick", *extra)
        return r.stdout.strip(), r

    def level(self):
        return self.run("level").stdout.strip()

    def notifications(self):
        return self.notes.read_text().splitlines() if self.notes.exists() else []

    def note(self, i):                  # o i-ésimo aviso, ou "" se não saiu (a falta vira falha do caso, nunca IndexError)
        n = self.notifications()
        return n[i] if i < len(n) else ""

    def state_fields(self):
        out = {}
        if self.state.exists():
            for ln in self.state.read_text().splitlines():
                if "=" in ln:
                    k, v = ln.split("=", 1)
                    out[k] = v
        return out

    def clock(self):
        return dt.datetime.strptime(self.now, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)

    def fleet(self, pace, n=4):         # frota relativa ao relógio ATUAL do ambiente (a fração da janela não deriva quando o relógio avança)
        return fleet(pace, n, now=self.clock())

    def advance(self, seconds):
        t = self.clock() + dt.timedelta(seconds=seconds)
        self.now = t.strftime("%Y-%m-%dT%H:%M:%SZ")


# ------------------------------------------------------------------------------------------------ funções puras
def test_next_level(tpm):
    print("\n[next_level — histerese, ordem P3→P2, dwell]")
    cfg = tpm.Cfg()
    nl = lambda prev, pace, since=NOW_S, now=NOW_S: tpm.next_level(prev, pace, now, since, cfg)[0]
    check("padrões: P3 liga > 100, desliga < 90; P2 liga > 150, desliga < 120; P2 só após 2 h", (cfg.enter1, cfg.exit1, cfg.enter2, cfg.exit2, cfg.p2_after_s) == (100, 90, 150, 120, 7200), repr(cfg))
    check("no limite exato de entrada NÃO liga (acima, não igual)", nl(0, 100.0) == 0)
    check("faixa de histerese mantém ligado (95%)", nl(1, 95.0) == 1)
    check("no limite exato de saída NÃO desliga (abaixo, não igual)", nl(1, 90.0) == 1)
    check("ritmo muito alto a partir de 0 liga P3 (nunca pula direto a P2: dwell)", nl(0, 400.0) == 1)
    check("P3 parado há < 2 h: P2 ainda não", nl(1, 400.0, since=NOW_S - 7199) == 1)
    check("P3 parado há 2 h: P2 liga", nl(1, 400.0, since=NOW_S - 7200) == 2)
    check("P2 mantém na faixa 120..150 (130%)", nl(2, 130.0) == 2)
    check("P2 com ritmo < 90 desce os dois degraus de uma vez", nl(2, 80.0) == 0)
    check("P3 sempre liga antes de P2: nível 2 nunca sai de 0 num só passo", all(nl(0, p) <= 1 for p in (101, 200, 1000, 99999)))
    lvl, since = tpm.next_level(0, 120.0, NOW_S, 0, cfg)
    check("liga P3: registra o instante em que P3 começou (base do dwell)", (lvl, since) == (1, NOW_S), repr((lvl, since)))
    lvl, since = tpm.next_level(1, 120.0, NOW_S + 60, NOW_S, cfg)
    check("P3 que segue ligado mantém o instante original", (lvl, since) == (1, NOW_S), repr((lvl, since)))


def test_fleet_pace(tpm):
    print("\n[fleet_pace — média das contas medidas, conta no teto, não medidas ficam fora]")
    now = tpm.mtm.btm.parse_ts(NOW_ENV)
    fp = tpm.fleet_pace(fleet(120), now)
    fp = tpm.fleet_pace([acct("a", 80), acct("b", 120), acct("c", 160), acct("d", 200)], now)
    check("ritmo da frota = média (80+120+160+200)/4 = 140", fp["pace"] is not None and abs(fp["pace"] - 140) < 0.3, repr(fp))
    fp = tpm.fleet_pace([acct_capped("a", 0.25), acct("b", 100), acct("c", 100), acct("d", 100)], now)
    # a conta no teto com 25% da janela decorrida correu a 400% do ritmo (100% ÷ 0,25), não a "100%": (400+100+100+100)/4 = 175
    check("conta no teto entra pelo ritmo real (100% ÷ fração), sem teto de 100", fp["pace"] is not None and abs(fp["pace"] - 175) < 0.5, repr(fp))
    stale = acct("b", 300, stale=True)
    fp = tpm.fleet_pace([acct("a", 100), stale, acct("c", 100), acct("d", 100)], now)
    check("conta com leitura velha fica FORA da média (não vale 0 nem 100): 3 medidas a 100 → 100", fp["pace"] is not None and abs(fp["pace"] - 100) < 0.2 and fp["measured"] == 3, repr(fp))
    fp = tpm.fleet_pace([acct("a", 200), acct("b", 200, ok=False), acct("c", 200, ok=False), acct("d", 200, ok=False)], now)
    check("só 1 de 4 medida (< metade): ritmo None (não sei)", fp["pace"] is None and fp["measured"] == 1 and fp["total"] == 4, repr(fp))
    fp = tpm.fleet_pace([acct("a", 200), acct("b", 200), acct("c", 200, ok=False), acct("d", 200, ok=False)], now)
    fp = tpm.fleet_pace([], now)
    check("sem nenhuma conta: ritmo None (não sei), nunca 0", fp["pace"] is None and fp["total"] == 0, repr(fp))
    weird = dict(label="x", ok=True, stale=False, weekly_all=dict(percent="muito", resets_at=NOW_ENV))
    fp = tpm.fleet_pace([weird, acct("b", 100), acct("c", 100), acct("d", 100)], now)
    check("percentual ilegível fica fora da média (3 medidas), nunca vira 0", fp["measured"] == 3 and abs(fp["pace"] - 100) < 0.2, repr(fp))


# ------------------------------------------------------------------------------------------------ tick de ponta a ponta
def test_tick(tmp):
    print("\n[tick — liga, sobe, mantém, desce, desliga; notify uma vez por mudança]")
    e = Env(tmp, "tick")
    e.put(e.fleet(80))
    out, _ = e.tick()
    check("ritmo 80%: nível 0", out == "0", out)
    st = e.state_fields()
    check("o estado grava level/at/pace/measured/accounts", st.get("level") == "0" and st.get("at") == str(NOW_S) and st.get("measured") == "4" and st.get("accounts") == "4" and st.get("pace", "").startswith("80"), repr(st))

    e.advance(600); e.put(e.fleet(120))
    out, _ = e.tick()
    check("ritmo 120%: P3 liga (nível 1)", out == "1", out)
    check("liga P3: UM aviso, de prioridade 4, que diz P3", len(e.notifications()) == 1 and "-p 4" in e.note(0) and "P3" in e.note(0), repr(e.notifications()))
    out, _ = e.tick()
    check("segundo tick sem mudança mantém 1 e não repete o aviso", out == "1" and len(e.notifications()) == 1, repr(e.notifications()))
    since_p3 = e.state_fields().get("since")

    e.advance(600); e.put(e.fleet(200))
    out, _ = e.tick()
    check("ritmo 200% logo depois de ligar P3: ainda 1 (P2 espera as 2 h)", out == "1", out)
    e.advance(7200); e.put(e.fleet(200))
    out, _ = e.tick()
    check("200% com P3 parado há > 2 h: P2 liga (nível 2)", out == "2", out)
    check("liga P2: aviso novo que diz P2", len(e.notifications()) == 2 and "P2" in e.note(1), repr(e.notifications()))
    check("`since` marca a última mudança; `p3_since` segue o início do P3", e.state_fields().get("p3_since") == since_p3 and e.state_fields().get("since") != since_p3, repr(e.state_fields()))

    e.advance(600); e.put(e.fleet(130))
    out, _ = e.tick()
    check("130% (faixa 120..150) mantém P2 sem aviso", out == "2" and len(e.notifications()) == 2, f"{out} {e.notifications()}")
    e.advance(600); e.put(e.fleet(105))
    out, _ = e.tick()
    check("105% (< 120): P2 sai, P3 fica (nível 1)", out == "1", out)
    e.advance(600); e.put(e.fleet(200))
    out, _ = e.tick()
    check("novo pico (200%) logo depois de P2 sair: P2 volta na hora (a espera de 2 h é do início do P3, não da última mudança)", out == "2" and len(e.notifications()) == 4, f"{out} {e.notifications()}")
    e.advance(600); e.put(e.fleet(105))
    out, _ = e.tick()
    check("105% de novo: P2 sai outra vez", out == "1" and len(e.notifications()) == 5, f"{out} {e.notifications()}")
    e.advance(600); e.put(e.fleet(95))
    out, _ = e.tick()
    check("95% (faixa 90..100) mantém P3", out == "1" and len(e.notifications()) == 5, f"{out} {e.notifications()}")
    e.advance(600); e.put(e.fleet(70))
    out, _ = e.tick()
    check("70% (< 90): tudo solto (nível 0) com aviso de prioridade 3", out == "0" and len(e.notifications()) == 6 and "-p 3" in e.note(5), repr(e.notifications()))
    check("o aviso diz o ritmo e quantas contas foram medidas", "70" in e.note(5) and "4/4" in e.note(5), e.note(5))
    check("o aviso não carrega e-mail", all("@" not in n for n in e.notifications()))


def test_third_state(tmp):
    print("\n[três estados — medição que falha não refresca nem derruba o nível; leitor fail-open com log]")
    e = Env(tmp, "blind")
    out, _ = e.tick()
    check("store ausente e sem estado: unknown (não 0)", out == "unknown", out)

    e.put(e.fleet(130)); e.tick()
    check("preparo: P3 ligado", e.level() == "1")
    at0 = e.state_fields().get("at")
    e.advance(900)
    e.store.write_text("{isto não é json")
    out, _ = e.tick()
    check("store ilegível com estado fresco: mantém o nível 1", out == "1", out)
    check("…sem refrescar `at` (o leitor envelhece até unknown)", e.state_fields().get("at") == at0, repr(e.state_fields()))
    e.advance(7200)
    out, _ = e.tick()
    check("cego por > 2 h: o leitor volta unknown (fail-open), nunca 0 nem 1 velho", out == "unknown" and e.level() == "unknown", f"{out} {e.level()}")

    e.put([])
    out, _ = e.tick()
    check("store com `accounts: []` = não sei, nunca ritmo 0 (não desliga o freio)", out == "unknown", out)
    e.put([acct("a", 300), acct("b", 300, ok=False), acct("c", 300, ok=False), acct("d", 300, ok=False)])
    e.advance(60)
    before = dict(e.state_fields())
    out, _ = e.tick()
    check("só 1 de 4 contas medida: não decide (estado não muda)", e.state_fields() == before and out == "unknown", f"{out} {e.state_fields()}")

    e.put(e.fleet(130)); e.advance(60); e.tick()

    for name, body in (("lixo", "isto não é estado\n"), ("nível fora de 0/1/2", "level=7\nat=%d\n" % NOW_S), ("sem at", "level=1\n"), ("at do futuro", "level=1\nat=%d\n" % (NOW_S + 3600)), ("at texto", "level=1\nat=ontem\n")):
        e.state.write_text(body)
        e.now = NOW_ENV
        check(f"estado {name}: o leitor diz unknown", e.level() == "unknown", e.level())
    e.state.write_bytes(b"\xff\xfe\x00level=1\nat=1\n")
    r = e.run("level")
    check("estado com bytes que não decodificam: o leitor diz unknown (exit 0), não levanta", r.stdout.strip() == "unknown" and r.returncode == 0, f"rc={r.returncode} out={r.stdout!r} err={r.stderr[-120:]!r}")
    e.put(e.fleet(130))
    out, r = e.tick()
    check("…e o tick se recupera: mede, regrava um estado legível e devolve o nível", out == "1" and e.level() == "1" and r.returncode == 0, f"{out} rc={r.returncode} {r.stderr[-120:]!r}")
    e.state.write_text("level=1\nat=%d\n" % (NOW_S - 3600))
    check("estado fresco de 1 h: o leitor devolve o nível gravado", e.level() == "1")
    e.state.unlink()


def test_switches(tmp):
    print("\n[kill switch, dry-run, notify que falha, limiar torto]")
    e = Env(tmp, "switch")
    e.put(e.fleet(200)); e.tick()
    check("preparo: P3 ligado", e.level() == "1" and len(e.notifications()) == 1)
    e.off.write_text("")
    e.advance(60)
    out, _ = e.tick()
    check("kill switch: nível 0 mesmo com ritmo 200%", out == "0" and e.level() == "0", f"{out} {e.level()}")
    check("…avisado UMA vez, dizendo que foi à mão", len(e.notifications()) == 2 and "à mão" in e.note(1), repr(e.notifications()))
    e.advance(60); e.tick()
    check("…e não repete o aviso a cada tick", len(e.notifications()) == 2, repr(e.notifications()))

    e2 = Env(tmp, "dry")
    e2.put(e2.fleet(200))
    out, _ = e2.tick("--dry-run")
    check("--dry-run imprime o nível que decidiria (1)", out == "1", out)
    check("--dry-run não grava estado nem avisa", not e2.state.exists() and e2.notifications() == [])

    e3 = Env(tmp, "notifail")
    bad = e3.d / "notify-bad.sh"
    bad.write_text("#!/bin/sh\nexit 1\n"); bad.chmod(0o755)
    e3.extra["TOKEN_PACE_NOTIFY_CMD"] = str(bad)
    e3.put(e3.fleet(200))
    out, r = e3.tick()
    check("notify que falha não derruba a decisão (nível 1 gravado)", out == "1" and e3.level() == "1" and r.returncode == 0, f"{out} rc={r.returncode}")

    e4 = Env(tmp, "cfg")
    e4.extra.update(TOKEN_PACE_P3_ENTER="muito", TOKEN_PACE_P3_EXIT="95", TOKEN_PACE_P2_ENTER="150", TOKEN_PACE_P2_EXIT="160")
    e4.put(e4.fleet(105))
    out, _ = e4.tick()
    check("limiar em texto volta ao padrão (105% > 100 liga)", out == "1", out)
    check("…e o aviso de configuração fica no log (o limiar em texto e os limiares incoerentes)", "TOKEN_PACE_P3_ENTER" in e4.log.read_text() and "incoerentes" in e4.log.read_text(), e4.log.read_text())
    e6 = Env(tmp, "cfg3")
    e6.extra.update(TOKEN_PACE_P3_ENTER="60", TOKEN_PACE_P3_EXIT="50", TOKEN_PACE_P2_AFTER_S="0", TOKEN_PACE_P2_ENTER="100", TOKEN_PACE_P2_EXIT="80")
    e6.put(e6.fleet(120))
    out, _ = e6.tick()
    check("limiares válidos do ambiente valem (P3 60/50, P2 100/80, sem espera): 120% → nível 2", out == "2", out)

    e8 = Env(tmp, "nowrite")
    (e8.d / "afile").write_text("sou um arquivo, não uma pasta")
    e8.extra["TOKEN_PACE_STATE_FILE"] = str(e8.d / "afile" / "token-pace.state")
    e8.put(e8.fleet(200))
    out, r = e8.tick()
    check("estado que não grava: o tick não levanta (rc 0) e devolve a decisão desta varredura (nível 1)", out == "1" and r.returncode == 0, f"{out!r} rc={r.returncode} {r.stderr[-150:]!r}")
    check("…sem aviso de mudança (se repetiria a cada varredura) e com o motivo no log", e8.notifications() == [] and "não consegui gravar o estado" in e8.log.read_text() and "NÃO enviado" in e8.log.read_text(), e8.log.read_text())

    e7 = Env(tmp, "usage")
    r = e7.run("nao-existe")
    check("subcomando desconhecido é erro de uso (exit 2), não nível", r.returncode == 2 and r.stdout.strip() == "", f"rc={r.returncode} out={r.stdout!r}")


# ------------------------------------------------------------------------------------------------ mutantes
MUTANTS = [
    ("entrada com >= (liga no limite exato)", "lvl == 0 and pace > cfg.enter1", "lvl == 0 and pace >= cfg.enter1"),
    ("saída com <= (desliga no limite exato)", "lvl == 1 and pace < cfg.exit1", "lvl == 1 and pace <= cfg.exit1"),
    ("sem histerese em P3 (desliga na entrada)", "lvl == 1 and pace < cfg.exit1", "lvl == 1 and pace < cfg.enter1"),
    ("P2 sem espera (ignora o dwell)", "now - p3_since >= cfg.p2_after_s", "True"),
    ("P3 pulado: de 0 vai direto a 2", "lvl, p3_since = 1, now", "lvl, p3_since = (2 if pace > cfg.enter2 else 1), now"),
    ("não medida vale 0 na média", "        if pace is not None:\n            paces.append(pace)", "        paces.append(pace or 0.0)"),
    ("conta no teto vale 100 em vez do ritmo real", "pace = pct / frac", "pace = 100.0"),
    ("menos da metade medida ainda decide", "if not paces or len(paces) < need:", "if not paces:"),
    ("medição cega refresca `at`", "    if fp[\"pace\"] is None:\n        log(f\"NAO-MEDIDO",
     "    if fp[\"pace\"] is None:\n        write_state(state_path(), dict(level=prev, since=since, p3_since=p3_since, pace=\"\", measured=0, accounts=0, at=now_s))\n        log(f\"NAO-MEDIDO"),
    ("leitor trata estado velho como fresco", "if now_s - at > stale_s or at > now_s + 60:", "if at > now_s + 60:"),
    ("dwell conta da última mudança, não do início do P3", "nxt, p3_since = next_level(prev, fp[\"pace\"], now_s, p3_since, cfg)", "nxt, p3_since = next_level(prev, fp[\"pace\"], now_s, since, cfg)"),
    ("kill switch não força o nível 0", "    if off_path().exists():\n", "    if False:\n"),
    ("estado que não decodifica derruba o leitor", "except (OSError, ValueError):", "except OSError:"),
    ("avisa mesmo sem conseguir gravar o estado", "        if saved:\n            title, prio, body = _message(cfg, prev, nxt, fp, forced=False)", "        if True:\n            title, prio, body = _message(cfg, prev, nxt, fp, forced=False)"),
    ("dry-run grava o estado", "    saved = dry or write_state(state_path(), dict(level=nxt", "    saved = write_state(state_path(), dict(level=nxt"),
]


def test_mutants(tmp):
    print("\n[mutantes — o selftest tem que reprovar cada um]")
    src = TOOL.read_text()
    for name, old, new in MUTANTS:
        if old not in src:
            check(f"mutante '{name}': trecho a trocar existe no código", False, f"trecho ausente: {old!r}")
            continue
        mp = Path(tmp) / f"mut-{abs(hash(name))}.py"
        mp.write_text(src.replace(old, new, 1))
        env = dict(os.environ, TPM_TOOL=str(mp), TPM_NO_MUTANTS="1")
        # o mutante roda ao lado do medidor: o import do merged-token-meter é pelo caminho do arquivo, então copiamos para a pasta do original
        (HERE / f".{mp.name}").write_text(src.replace(old, new, 1))
        try:
            r = subprocess.run([sys.executable, "-B", "-I", str(Path(__file__).resolve())], capture_output=True, text=True, env=dict(env, TPM_TOOL=str(HERE / f".{mp.name}")), timeout=300)
        finally:
            (HERE / f".{mp.name}").unlink(missing_ok=True)
        check(f"mutante '{name}' reprovado por um caso", r.returncode == 1 and "FALHOU:" in r.stdout, r.stdout[-300:] + r.stderr[-300:])


def main():
    tpm = load_tool()
    with tempfile.TemporaryDirectory(prefix="tpm-selftest-") as d:
        test_next_level(tpm)
        test_fleet_pace(tpm)
        test_tick(d)
        test_third_state(d)
        test_switches(d)
        if not os.environ.get("TPM_NO_MUTANTS"):
            test_mutants(d)
    print(f"\n{N_OK} ok, {len(FAILS)} falhas")
    for f in FAILS:
        print(f"  FALHOU: {f}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
