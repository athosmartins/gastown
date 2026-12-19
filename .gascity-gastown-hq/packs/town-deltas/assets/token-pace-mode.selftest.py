#!/usr/bin/env python3
"""token-pace-mode.selftest.py — ga-nx5cqvk.5: o freio por ritmo semanal (P3, depois P2) tem que decidir certo. Hermético: store de uso, estado, log e notify sintéticos.
Cada caso existe por um erro que este freio teria: ritmo = MÉDIA das contas medidas (conta no teto pelo ritmo real; não medida fora da média, nunca 0); menos da metade medida ou
store sem conta = "não sei"; histerese (P3 100/90, P2 150/120 só após 2 h de P3); leitura em três estados (0/1/2/unknown, estado ilegível/velho/futuro = unknown, nunca 0);
medição que falha não refresca `at` nem derruba o nível; notify uma vez por MUDANÇA e que falha não derruba; kill switch; --dry-run; estado que não grava; limiar torto volta ao padrão.
ga-656unw5 (raros do gate): o aviso cabe folgado no `timeout` que o Pilot põe em volta do tick e nada que ele faça (pendurar, imprimir lixo) derruba o tick depois do estado gravado; estado anterior que existe e não dá
para usar DIZ isso no log (ilegível ou sem `level` 0..2: recomeça solto; nível 1/2 sem p3_since: mantém o nível e a espera do P2 recomeça), e arquivo ausente ou estado sadio não avisam; limiares numéricos incoerentes também
chegam ao log. Os dois defeitos de origem têm a trava própria: token-pace-mode-ga-656unw5.repro.selftest.py.
Controles de mutação: cada mutante da tabela MUTANTS tem que ser reprovado por pelo menos um caso."""
import datetime as dt
import importlib.util
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("TPM_TOOL") or HERE / "token-pace-mode.py")
PILOT = Path(os.environ.get("TPM_PILOT") or HERE / "pilot-dispatcher.sh")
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


def guarded(fn, *args):
    """Roda um bloco de casos. Se o PRÓPRIO bloco levantar (o código sob teste quebrou: um mutante, ou um defeito), vira UM caso reprovado com o motivo: o resumo e as linhas FALHOU: saem sempre,
    em vez de um traceback sem resumo (que a bateria de mutantes não reconhece como reprovação)."""
    try:
        fn(*args)
    except Exception:                      # é exatamente o que se quer pegar: qualquer quebra do código sob teste
        check(f"{fn.__name__} terminou sem exceção", False, " | ".join(traceback.format_exc().strip().splitlines()[-3:]))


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

    def run(self, *args, timeout=60):
        return subprocess.run([sys.executable, "-I", str(TOOL), *args], capture_output=True, text=True, env=self.env(), timeout=timeout)

    def tick(self, *extra, timeout=60):
        r = self.run("tick", *extra, timeout=timeout)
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

    # botão PILOT_TOKEN_PACE=off do Pilot (ga-8zcw617): `tick --off` grava level=0 fresco, como o arquivo, para o leitor do reconciler
    eo = Env(tmp, "offbtn")
    eo.put(eo.fleet(200)); eo.tick()
    check("--off: preparo, P3 ligado e estado em nível 1", eo.level() == "1" and eo.state_fields().get("level") == "1")
    eo.advance(60)
    out, _ = eo.tick("--dry-run", "--off")
    check("--off --dry-run: imprime 0 mas deixa o estado em 1 e não avisa", out == "0" and eo.level() == "1" and len(eo.notifications()) == 1, f"{out} {eo.level()} {eo.notifications()}")
    out, _ = eo.tick("--off")
    check("--off: imprime 0 e o leitor passa a ver 0 (mesmo com ritmo 200% e sem o arquivo off)", out == "0" and eo.level() == "0" and not eo.off.exists(), f"{out} {eo.level()}")
    check("--off: `at` do estado é o da varredura (fresco), nível 0", eo.state_fields().get("level") == "0" and eo.state_fields().get("at") == str(int(eo.clock().timestamp())), repr(eo.state_fields()))
    check("--off: avisado UMA vez, dizendo que foi o botão do Pilot", len(eo.notifications()) == 2 and "PILOT_TOKEN_PACE=off" in eo.note(1), repr(eo.notifications()))
    eo.advance(60); eo.tick("--off")
    check("--off: não repete o aviso a cada varredura", len(eo.notifications()) == 2, repr(eo.notifications()))
    eo.advance(60)
    out, _ = eo.tick()
    check("depois de soltar o botão, o freio volta a decidir pela medição (200% liga o P3 de novo)", out == "1" and eo.level() == "1", f"{out} {eo.level()}")
    eo2 = Env(tmp, "offbtn-nostore")
    out, _ = eo2.tick("--off")
    check("--off sem store de uso e sem estado: ainda grava level=0 (o botão não depende da medição)", out == "0" and eo2.level() == "0", f"{out} {eo2.level()}")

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


# ------------------------------------------------------------------------------------------------ ga-656unw5: aviso que cabe no prazo do Pilot e estado anterior inutilizável
def pilot_budget():
    """-> N de `timeout N python3 -I "$_tp_py" tick` no Pilot, ou None."""
    # vazio (o trecho não está mais lá) -> None e o caso FALHA dizendo isso, nunca um 30 de cabeça; falhou/ilegível (arquivo ausente, não decodifica) -> None, idem
    try:
        m = re.search(r'timeout\s+(\d+)\s+python3\s+-I\s+"\$_tp_py"\s+tick', PILOT.read_text())
    except (OSError, ValueError):
        return None
    return int(m.group(1)) if m else None


def hung_notify(d):
    """notify que PENDURA como o real com o ntfy.sh fora do ar: o wrapper (sh) segura um filho (o curl, sem --max-time) que não termina; os pids vão para um arquivo, para o teste não deixar processo vivo."""
    pids = d / "hung.pids"
    fake = d / "notify-hung.sh"
    fake.write_text(f'#!/bin/sh\necho $$ >> "{pids}"\nsleep 600 &\necho $! >> "{pids}"\nwait\n')
    fake.chmod(0o755)
    return fake, pids


def reap(pids):
    # vazio (o notify nem chegou a rodar) -> nada a matar; falhou/ilegível (pid que já morreu, linha torta) -> segue: o objetivo é só não deixar nada vivo
    try:
        found = pids.read_text().split()
    except (OSError, ValueError):
        return
    for p in found:
        try:
            os.kill(int(p), signal.SIGKILL)
        except (OSError, ValueError):
            pass


def test_notify_budget(tpm, tmp):
    print("\n[aviso — cabe no `timeout` do Pilot e nada que ele faça derruba o tick depois do estado gravado]")
    budget, default = pilot_budget(), getattr(tpm, "NOTIFY_TIMEOUT_S", None)
    check("o prazo padrão do aviso cabe folgado (no máximo metade) no `timeout N` que o Pilot põe em volta do tick", budget is not None and default is not None and 0 < default * 2 <= budget, f"aviso={default}s Pilot={budget}s")

    def cfg_for(**env):
        saved = dict(os.environ)
        try:
            for k in [k for k in os.environ if k.startswith("TOKEN_PACE_")]:
                del os.environ[k]
            os.environ.update(env)
            return tpm.load_cfg()
        finally:
            os.environ.clear()
            os.environ.update(saved)

    def knob_warns(c):
        return [w for w in c.warns if "TOKEN_PACE_NOTIFY_TIMEOUT_S" in w]

    c = cfg_for()
    check("sem TOKEN_PACE_NOTIFY_TIMEOUT_S: vale o padrão, sem aviso de configuração", getattr(c, "notify_timeout_s", None) == default and default is not None and not knob_warns(c), repr(getattr(c, "notify_timeout_s", None)))
    for v, want in [("2.5", 2.5)] + ([(f"{default:g}", default)] if default else []):
        c = cfg_for(TOKEN_PACE_NOTIFY_TIMEOUT_S=v)
        check(f"TOKEN_PACE_NOTIFY_TIMEOUT_S={v} (dentro de 0..padrão) vale como está", getattr(c, "notify_timeout_s", None) == want and not knob_warns(c), f"{getattr(c, 'notify_timeout_s', None)!r} {knob_warns(c)!r}")
    for v in ("0", "-3", "abc", "nan", "inf", f"{(default or 10) + 1:g}", "31"):
        c = cfg_for(TOKEN_PACE_NOTIFY_TIMEOUT_S=v)
        check(f"TOKEN_PACE_NOTIFY_TIMEOUT_S={v} (fora de 0..padrão) volta ao padrão COM aviso: o aviso nunca volta ao prazo do Pilot", default is not None and getattr(c, "notify_timeout_s", None) == default and bool(knob_warns(c)),
              f"{getattr(c, 'notify_timeout_s', None)!r} {knob_warns(c)!r}")

    for name, kill_switch in (("mudança de nível", False), ("kill switch", True)):
        e = Env(tmp, "hung-ks" if kill_switch else "hung-lvl")
        e.put(e.fleet(130))
        if kill_switch:
            e.tick()                                     # liga P3 com o notify normal; o kill switch avisa na volta ao nível 0
            e.off.write_text("")
            e.advance(60)
        fake, pids = hung_notify(e.d)
        e.extra.update(TOKEN_PACE_NOTIFY_CMD=str(fake), TOKEN_PACE_NOTIFY_TIMEOUT_S="1")
        want, t0 = ("0" if kill_switch else "1"), time.monotonic()
        try:
            out, r = e.tick(timeout=8)
        except subprocess.TimeoutExpired:
            out, r = None, None
        finally:
            reap(pids)
        took = time.monotonic() - t0
        check(f"aviso pendurado ({name}) com TOKEN_PACE_NOTIFY_TIMEOUT_S=1: o tick devolve o nível {want} (rc 0) em vez de pendurar", r is not None and r.returncode == 0 and out == want, f"out={out!r} rc={getattr(r, 'returncode', None)}")
        check("…em segundos, não no prazo inteiro do Pilot", r is not None and took < 6, f"{took:.1f}s")
        check("…e o aviso perdido deixa uma linha WARN sobre o notify no log", e.log.exists() and any("WARN" in ln and "notify" in ln for ln in e.log.read_text().splitlines()), repr(e.log.read_text().splitlines()[-2:]) if e.log.exists() else "sem log")

    e = Env(tmp, "u8")
    bad = e.d / "notify-bad-utf8.sh"
    bad.write_text("#!/bin/sh\nprintf '\\377\\376 ntfy: erro\\n'\n")
    bad.chmod(0o755)
    e.extra["TOKEN_PACE_NOTIFY_CMD"] = str(bad)
    e.put(e.fleet(130))
    out, r = e.tick()
    check("notify que imprime bytes que não decodificam não derruba o tick: rc 0 e o nível devolvido", r.returncode == 0 and out == "1", f"rc={r.returncode} out={out!r} err={r.stderr[-100:]!r}")
    check("…e a mudança de nível segue gravada", e.level() == "1", e.level())
    u8_lines = e.log.read_text().splitlines() if e.log.exists() else []        # vazio (sem log) -> []: a checagem de rc/nível acima já falha se o tick nem rodou
    check("…e um aviso ENTREGUE (rc 0) não deixa WARN de falha no log: a saída do notify nunca é lida", not any("WARN" in ln and "notify" in ln for ln in u8_lines), repr(u8_lines[-2:]))

    e = Env(tmp, "nul")
    accts = e.fleet(130)
    accts[0]["label"] = "c1\u0000x"                  # o rótulo da conta vai no texto do aviso; com NUL ele não vira argumento de processo (o subprocess levanta ValueError)
    e.put(accts)
    out, r = e.tick()
    check("texto do aviso que não vira argumento de processo (NUL no rótulo da conta) não derruba o tick: rc 0 e o nível devolvido", r.returncode == 0 and out == "1", f"rc={r.returncode} out={out!r} err={r.stderr[-100:]!r}")
    check("…a mudança de nível segue gravada e o aviso que não saiu deixa uma linha WARN sobre o notify no log",
          e.level() == "1" and e.log.exists() and any("WARN" in ln and "notify" in ln for ln in e.log.read_text().splitlines()), f"level={e.level()!r}")


def test_config_warns(tmp):
    print("\n[limiar numérico porém incoerente: volta ao padrão COM aviso no log (todo aviso de configuração chega ao log)]")
    e = Env(tmp, "cfg-incoherent")
    e.extra.update(TOKEN_PACE_P3_ENTER="100", TOKEN_PACE_P3_EXIT="120")      # tudo número: só a coerência (saída < entrada) está errada
    e.put(e.fleet(105))
    out, _ = e.tick()
    check("limiares numéricos incoerentes (P3 saída 120 >= entrada 100) voltam ao padrão: 105% > 100 liga o P3", out == "1", out)
    log_text = e.log.read_text() if e.log.exists() else ""
    check("…e o log diz que os limiares eram incoerentes (o aviso não se perde só porque nenhum valor era texto)", "incoerentes" in log_text, log_text)


def test_previous_state(tpm, tmp):
    print("\n[estado anterior — o que não dá para herdar recomeça do solto DIZENDO isso; ausente e sadio não avisam]")
    W = "/x/token-pace.state"
    rs, rsw = getattr(tpm, "restore_state", None), getattr(tpm, "read_state_why", None)
    check("restore_state e read_state_why existem", rs is not None and rsw is not None)
    if rs is None or rsw is None:
        return
    r = rs(None, None, NOW_S, W)
    check("estado AUSENTE (1ª varredura): recomeça do nível 0 SEM aviso", r == (0, NOW_S, NOW_S, []), repr(r))
    r = rs(dict(level="1", since="100", p3_since="90", at="5"), None, NOW_S, W)
    check("estado sadio: herda nível, since e p3_since, sem aviso", r == (1, 100, 90, []), repr(r))
    prev, _, _, warns = rs(None, "PermissionError: [Errno 13] Permission denied", NOW_S, W)
    check("estado que existe e não deu para ler: nível 0 e UM WARN com o caminho, o motivo e o recomeço",
          prev == 0 and len(warns) == 1 and warns[0].startswith("WARN") and W in warns[0] and "PermissionError" in warns[0] and "ilegível" in warns[0] and "recomeç" in warns[0], repr(warns))
    prev, _, _, warns = rs({}, None, NOW_S, W)
    check("arquivo sem nenhuma linha chave=valor: nível 0 e um WARN que cita `level`", prev == 0 and len(warns) == 1 and W in warns[0] and "`level`" in warns[0] and "recomeç" in warns[0], repr(warns))
    prev, _, _, warns = rs(dict(level="7"), None, NOW_S, W)
    check("level fora de 0..2: nível 0 e o WARN mostra o valor que não serviu ('7')", prev == 0 and len(warns) == 1 and "'7'" in warns[0], repr(warns))
    _, _, _, warns = rs(dict(level="x" * 500), None, NOW_S, W)
    check("level gigante: o WARN corta o valor (uma linha de log, não o arquivo inteiro)", len(warns) == 1 and len(warns[0]) < 400, repr(len(warns[0]) if warns else None))
    for name, st, want_p3 in (
        ("p3_since em texto", dict(level="1", since="100", p3_since="lixo"), 100),
        ("p3_since zero", dict(level="2", since="100", p3_since="0"), 100),
        ("p3_since negativo (valeria «parado desde sempre» e ligaria o P2 na hora)", dict(level="1", since="100", p3_since="-5"), 100),
        ("p3_since ausente", dict(level="1", since="100"), 100),
        ("since e p3_since inutilizáveis", dict(level="1", since="-5", p3_since="-9"), NOW_S),
    ):
        prev, _, p3, warns = rs(st, None, NOW_S, W)
        check(f"nível {st['level']} com {name}: p3_since volta a um instante válido ({want_p3}) e UM WARN cita `p3_since`",
              prev == int(st["level"]) and p3 == want_p3 and len(warns) == 1 and "p3_since" in warns[0] and W in warns[0], repr((prev, p3, warns)))
    r = rs(dict(level="0", since="100", p3_since="0"), None, NOW_S, W)
    check("nível 0 com p3_since=0 (o normal do nível 0): sem aviso", r[0] == 0 and r[3] == [], repr(r))
    r = rs(dict(level="1", since="lixo", p3_since="90"), None, NOW_S, W)
    check("`since` ilegível com p3_since válido: o since vira agora e NÃO avisa (campo só informativo)", (r[1], r[2], r[3]) == (NOW_S, 90, []), repr(r))

    d = Path(tmp) / "rsw"
    d.mkdir()
    (d / "bad").write_bytes(b"\xff\xfe\x00level=1\n")
    (d / "empty").write_text("")
    (d / "ok").write_text("level=1\nat=5\n")
    check("read_state_why: arquivo AUSENTE = (None, None) (a 1ª varredura não é erro)", rsw(d / "nao-existe") == (None, None), repr(rsw(d / "nao-existe")))
    got, why = rsw(d / "bad")
    check("read_state_why: bytes que não decodificam = (None, motivo com o tipo do erro)", got is None and why is not None and "UnicodeDecodeError" in why, repr((got, why)))
    got, why = rsw(d)
    check("read_state_why: pasta no lugar do arquivo = (None, motivo)", got is None and why is not None and "IsADirectoryError" in why, repr((got, why)))
    check("read_state_why: arquivo vazio = ({}, None) (existe e não traz nada: quem decide é o restore_state)", rsw(d / "empty") == ({}, None), repr(rsw(d / "empty")))
    check("read_state_why: arquivo sadio = (campos, None)", rsw(d / "ok") == ({"level": "1", "at": "5"}, None), repr(rsw(d / "ok")))
    check("read_state segue com o contrato de sempre: ausente/ilegível = None, vazio = {}, sadio = dict",
          tpm.read_state(d / "nao-existe") is None and tpm.read_state(d / "bad") is None and tpm.read_state(d / "empty") == {} and tpm.read_state(d / "ok") == {"level": "1", "at": "5"})

    def warns_of(e):
        # vazio (nenhum log ainda) -> []; os casos que ESPERAM um aviso falham por não achá-lo, nunca passam
        return [ln for ln in (e.log.read_text().splitlines() if e.log.exists() else []) if "WARN" in ln and str(e.state) in ln]

    cases = [
        ("bytes que não decodificam", lambda e: e.state.write_bytes(b"\xff\xfe\x00level=2\nsince=1\np3_since=1\nat=1\n"), ("recomeç", "UnicodeDecodeError")),
        ("level fora de 0..2", lambda e: e.state.write_text("level=7\nat=1\n"), ("recomeç", "'7'")),
        ("arquivo vazio", lambda e: e.state.write_text(""), ("recomeç", "`level`")),
        ("nível 1 sem p3_since", lambda e: e.state.write_text("level=1\nsince=%d\nat=%d\n" % (NOW_S - 9000, NOW_S - 60)), ("p3_since",)),
    ]
    for i, (name, setup, tokens) in enumerate(cases):
        e = Env(tmp, f"prev{i}")
        e.put(e.fleet(130))
        setup(e)
        out, r = e.tick()
        w = warns_of(e)
        check(f"tick com estado anterior inutilizável ({name}): segue e o log tem UM WARN com o caminho e {', '.join(tokens)}",
              r.returncode == 0 and out in ("0", "1", "2") and len(w) == 1 and all(t in w[0] for t in tokens), f"rc={r.returncode} out={out!r} {w!r}")
    e = Env(tmp, "prev-recover")
    e.put(e.fleet(130))
    e.state.write_bytes(b"\xff\x00")
    e.tick()
    check("depois do aviso o tick regrava um estado legível (o leitor volta a dizer o nível)", e.level() == "1", e.level())
    e.tick()
    check("…e a varredura seguinte NÃO repete o aviso", len(warns_of(e)) == 1, repr(warns_of(e)))

    e = Env(tmp, "prev-first")
    e.put(e.fleet(130))
    out, r = e.tick()
    check("1ª varredura (estado AUSENTE): nenhum WARN sobre o estado", r.returncode == 0 and out == "1" and warns_of(e) == [], repr(warns_of(e)))
    out, r = e.tick()
    check("2ª varredura (estado sadio, nível 1): o tick roda e nenhum WARN", r.returncode == 0 and out == "1" and warns_of(e) == [], f"rc={r.returncode} out={out!r} {warns_of(e)!r}")
    e = Env(tmp, "prev-calm")
    e.put(e.fleet(80))
    e.tick()
    e.tick()
    check("estado sadio no nível 0 (p3_since=0): nenhum WARN", e.level() == "0" and warns_of(e) == [], repr(warns_of(e)))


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
    ("kill switch não força o nível 0", "    if forced_by:\n", "    if False:\n"),
    ("--off (botão do Pilot) é ignorado", "forced_by = \"env\" if a.off else", "forced_by = False if a.off else"),
    ("--off avisa com o texto do arquivo, não do botão", "    if forced == \"env\":\n", "    if False:\n"),
    ("estado que não decodifica derruba o leitor", "except (OSError, ValueError) as e:", "except OSError as e:"),
    ("avisa mesmo sem conseguir gravar o estado", "        if saved:\n            title, prio, body = _message(cfg, prev, nxt, fp, forced=False)", "        if True:\n            title, prio, body = _message(cfg, prev, nxt, fp, forced=False)"),
    ("dry-run grava o estado", "    saved = dry or write_state(state_path(), dict(level=nxt", "    saved = write_state(state_path(), dict(level=nxt"),
    # ga-656unw5 — aviso dentro do prazo do Pilot
    ("prazo padrão do aviso volta a 30 s (o do Pilot)", "NOTIFY_TIMEOUT_S = 10\n", "NOTIFY_TIMEOUT_S = 30\n"),
    ("o aviso ignora o prazo do cfg e espera 30 s", "errors=\"replace\", timeout=timeout_s)", "errors=\"replace\", timeout=30)"),
    ("o aviso do kill switch não recebe o prazo do cfg", "notify(title, prio, body, dry, cfg.notify_timeout_s)\n        print(0)", "notify(title, prio, body, dry)\n        print(0)"),
    ("o aviso da mudança de nível não recebe o prazo do cfg", "notify(title, prio, body, dry, cfg.notify_timeout_s)\n        else:", "notify(title, prio, body, dry)\n        else:"),
    ("o knob do prazo aceita valor acima do padrão", "if not 0 < nt <= NOTIFY_TIMEOUT_S:", "if not 0 < nt:"),
    ("o knob do prazo aceita zero", "if not 0 < nt <= NOTIFY_TIMEOUT_S:", "if not 0 <= nt <= NOTIFY_TIMEOUT_S:"),
    ("saída do notify que não decodifica derruba o tick", "text=True, errors=\"replace\", timeout=timeout_s)", "text=True, timeout=timeout_s)"),
    ("texto do aviso que não vira argumento de processo derruba o tick", "except (OSError, ValueError, subprocess.SubprocessError) as e:", "except (OSError, subprocess.SubprocessError) as e:"),
    ("aviso que não responde não deixa linha no log", "    except subprocess.TimeoutExpired:\n        log(f\"WARN: notify não respondeu", "    except subprocess.TimeoutExpired:\n        pass\n        _ = (f\"WARN: notify não respondeu"),
    ("a lista de avisos do Cfg se perde quando está vazia", "warns if warns is not None else []", "warns or []"),
    # ga-656unw5 — estado anterior inutilizável
    ("estado ilegível recomeça calado", "    if why:\n        avisos.append(", "    if False:\n        avisos.append("),
    ("estado sem level 0..2 recomeça calado", "    elif st is not None and prev not in (0, 1, 2):", "    elif False:"),
    ("estado AUSENTE avisa (alarme falso na 1ª varredura)", "    except FileNotFoundError:\n        return None, None", "    except FileNotFoundError:\n        return None, \"FileNotFoundError: ausente\""),
    ("nível 1/2 sem p3_since recomeça calado", "    if prev in (1, 2) and p3_since != raw_p3:", "    if False:"),
    ("nível 0 com p3_since=0 avisa (alarme falso)", "    if prev in (1, 2) and p3_since != raw_p3:", "    if st is not None and p3_since != raw_p3:"),
    ("p3_since zero ou negativo vale", "p3_since = raw_p3 if raw_p3 is not None and raw_p3 > 0 else since", "p3_since = raw_p3 if raw_p3 is not None else since"),
    ("since zero ou negativo vale", "since = raw_since if raw_since is not None and raw_since > 0 else now_s", "since = raw_since if raw_since is not None else now_s"),
    ("valor gigante do level vai inteiro para o log", "repr(st[\"level\"][:40])", "repr(st[\"level\"])"),
    ("o tick não repassa o aviso do estado ao log", "    for w in avisos:\n        log(w)", "    for w in avisos:\n        pass"),
]


def test_mutants(tmp):
    print("\n[mutantes — o selftest tem que reprovar cada um]")
    src = TOOL.read_text()
    only = os.environ.get("TPM_ONLY_MUTANT")        # só para iterar: roda os mutantes cujo nome contém este texto (a bateria inteira leva minutos)
    for name, old, new in MUTANTS:
        if only and only not in name:
            continue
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
        guarded(test_next_level, tpm)
        guarded(test_fleet_pace, tpm)
        guarded(test_tick, d)
        guarded(test_third_state, d)
        guarded(test_switches, d)
        guarded(test_config_warns, d)
        guarded(test_notify_budget, tpm, d)
        guarded(test_previous_state, tpm, d)
        if not os.environ.get("TPM_NO_MUTANTS"):
            guarded(test_mutants, d)
    print(f"\n{N_OK} ok, {len(FAILS)} falhas")
    for f in FAILS:
        print(f"  FALHOU: {f}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
