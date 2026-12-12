#!/usr/bin/env -S python3 -I
"""test_nightly_update_machines.py — fatia 5 de ga-3gh8dx7.1 (bead ga-3gh8dx7.1.4): mini16 e MBP por ssh (com presença) e o --report. Hermético, no arnês de test_nightly_update.py: o ssh é um stub que roda o comando numa «máquina» (pasta de estado + HOME próprios) e a presença é um stub; nada toca ssh, máquina ou rede reais.

Contents
  Casos · Mutantes · Como roda

CASOS  3 máquinas na mesma versão, e a chave nunca no argv do ssh · máquina quebrada não para as outras · ssh fora: mini16 = unreachable com bead, MBP = asleep sem bead · MBP em uso, pausado, presença ilegível ou script de presença ilegível não é tocado · worker que morre = incomplete com bead · versões diferentes ditas · config do ssh ilegível com máquina remota = rodada cega (só o mini segue) · --only escolhe, nome torto é uso errado · host torto na config = error com bead · defeito do job numa máquina não derruba as outras · --report: 3 noites boas seguidas, falha/versão diferente/buraco/máquina faltando quebram a sequência, --nights limita e linha torta é pulada com aviso · gate-fix 1: o MBP tem a porta de presença mesmo sem a flag na config · ssh que falha por chave, host key ou nome é unreachable com bead até no MBP · o --report diz a idade da última noite e relógio torto é rc 1 · o plist (BEADS_DOLT_AUTO_START e BD_ACTOR, 01:30, RunAtLoad false, o guard de script ausente; mutantes do plist: à mão, o arnês só muta o script).
MUTANTES  os desta fatia (M132 em diante; o M131 é da fatia 4) moram na lista MUTANTS de test_nightly_update.py como «test_nightly_update_machines/Classe.teste».
Como roda: `python3 -I scripts/test_nightly_update_machines.py [Classe.teste ...]` (NU_SCRIPT troca o alvo).
"""
from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no caminho de import
from test_nightly_update import Base, load_module, put  # noqa: E402

# ssh de mentira: roda o comando na «máquina» $ST_ROOT/<host> (estado e HOME dela); ssh_down/<host> = host que não responde (rc 255, como o ssh); o texto do arquivo, se houver, é o stderr dele (vazio = o prazo esgotado de um notebook dormindo)
SSH = r'''#!/bin/sh
echo "$@" >> "$ST_ROOT/ssh.log"
while [ "$1" = "-o" ]; do shift 2; done
host="$1"; shift
[ -e "$ST_ROOT/ssh_down/$host" ] && { { [ -s "$ST_ROOT/ssh_down/$host" ] && cat "$ST_ROOT/ssh_down/$host" || echo "ssh: connect to host $host: Operation timed out"; } >&2; exit 255; }
ST="$ST_ROOT/$host"; HOME="$ST/h"; export ST HOME
exec sh -c "$*"
'''
PRESENCE = 'presence_probe() { echo "presence=$(cat "$ST/presence" 2>/dev/null)"; echo "presence_why=teste"; echo "paused=$(cat "$ST/paused" 2>/dev/null || echo 0)"; }\n'
DIRS = ("cellar", "linked", "avail", "pinned", "bad", "upgrade_fail", "h/bin", "h/versions")


class Fleet(Base):
    cur = "local"  # a «máquina» em que brew()/claude()/flag()/linked() mexem: local = mini64; mini16t e mbpt = os alvos do ssh

    def setUp(self):
        super().setUp()
        put(os.path.join(self.bin, "ssh"), SSH)
        put(os.path.join(self.T, "presence.sh"), PRESENCE, 0o644)
        for m in ("mini16t", "mbpt"):
            for d in DIRS:
                os.makedirs(os.path.join(self.root, m, d), exist_ok=True)
        self.cfg = {"hosts": {"mini16": {"ssh": "mini16t", "path_extra": [self.bin]}, "mbp": {"ssh": "mbpt", "path_extra": [self.bin], "presence_gate": True, "sleeps": True}}}
        self.env = {"NU_SSH": os.path.join(self.bin, "ssh"), "NU_PRESENCE_SH": os.path.join(self.T, "presence.sh"), "GC_SSH_CONFIG": os.path.join(self.T, "ssh.json")}
        self.write_cfg()

    def write_cfg(self) -> None:
        put(os.path.join(self.T, "ssh.json"), json.dumps(self.cfg), 0o644)

    def st(self, m: str = None) -> str:
        return os.path.join(self.root, m or self.cur)

    def fleet(self, bad: dict = None) -> None:
        for m in ("local", "mini16t", "mbpt"):
            self.cur = m
            self.brew("gh", "2.100", "2.106", bad=(bad or {}).get(m, ""))
            self.claude("2.1.340", latest="2.1.341")
            self.flag("presence", "livre")
        self.cur = "local"

    def at(self, m: str, f: str) -> str:
        """a versão ligada de `f` na máquina `m`."""
        self.cur = m
        try:
            return self.linked(f)
        finally:
            self.cur = "local"

    def run3(self, *args: str, **kw):
        kw["extra"] = dict(self.env, **kw.get("extra", {}))
        return self.run_nu("--only", "mini64,mini16,mbp", *args, **kw)

    def hstatus(self, host: str, tool: str) -> str:
        try:
            with open(os.path.join(self.out, "nightly-update.jsonl")) as f:
                got = [json.loads(x) for x in f]
        except OSError:
            return "<sem log>"
        return next((r["status"] for r in reversed(got) if r.get("host") == host and r.get("tool") == tool), "<sem linha>")

    def morning(self) -> str:
        with open(os.path.join(self.out, "morning-line.txt")) as f:
            return f.read()


class MachineCases(Fleet):
    def test_three_machines_same_version_and_the_key_never_reaches_the_ssh_argv(self):
        self.fleet()
        r = self.run3()
        self.assertEqual(r.returncode, 0, r.stderr)
        for h in ("mini64", "mini16", "mbp"):
            self.assertEqual(self.hstatus(h, "gh"), "updated", h + r.stdout + r.stderr)
            self.assertEqual(self.hstatus(h, "claude"), "updated", h)
        self.assertIn("mesma versão", self.morning())
        self.assertIn("python3 -I -c", self.log("ssh.log"), "o worker viaja por -c: nada fica gravado na máquina")
        self.assertNoKey(self.log("ssh.log") + self.all_text() + r.stdout + r.stderr, "no argv do ssh, nos logs ou na saída")

    def test_one_machine_broken_does_not_stop_the_others(self):
        self.fleet(bad={"mini16t": "2.106"})
        self.run3()
        self.assertEqual(self.hstatus("mini16", "gh"), "rolled_back")
        self.assertEqual((self.hstatus("mini64", "gh"), self.hstatus("mbp", "gh")), ("updated", "updated"))
        self.assertIn("nightly-update:mini16:gh", self.log("bd.log"))
        self.assertEqual(self.at("mini16t", "gh"), "2.100")

    def test_ssh_down_mini16_is_unreachable_with_a_bead_and_the_sleeping_mbp_is_asleep_without_one(self):
        self.fleet()
        for h in ("mini16t", "mbpt"):
            put(os.path.join(self.root, "ssh_down", h), "", 0o644)
        r = self.run3()
        self.assertIn("mini16: unreachable", r.stdout)
        self.assertIn("mbp: asleep", r.stdout)
        self.assertIn("nightly-update:mini16:_machine", self.log("bd.log"))
        self.assertNotIn("nightly-update:mbp", self.log("bd.log"), "MBP dormindo é esperado")
        self.assertEqual(self.hstatus("mini64", "gh"), "updated")
        self.assertIn("NÃO atualizadas", self.morning())
        self.assertIn("1 máquina(s) com problema", self.log("notify.log"), "só o mini16 conta: o MBP dormindo não alarma")

    def test_mbp_in_use_paused_or_with_unreadable_presence_is_not_touched(self):
        self.fleet()
        for presence, paused, ps in (("uso", "0", ""), ("livre", "1", ""), ("", "0", ""), ("livre", "0", "nao-existe.sh")):
            self.cur = "mbpt"
            self.flag("presence", presence)
            self.flag("paused", paused)
            self.cur = "local"
            r = self.run3(extra={"NU_PRESENCE_SH": os.path.join(self.T, ps)} if ps else {})
            self.assertIn("mbp: skipped_presence", r.stdout, f"presence={presence!r} paused={paused} ps={ps!r}")
            self.assertEqual(self.at("mbpt", "gh"), "2.100")
            self.assertFalse(os.path.exists(os.path.join(self.root, "mbpt", "brew.log")), "nem o brew rodou")
            self.assertNotIn("nightly-update:mbp", self.log("bd.log"))

    def test_the_mbp_is_gated_by_presence_even_when_the_config_forgets_the_flag(self):
        self.fleet()
        del self.cfg["hosts"]["mbp"]["presence_gate"]  # a flag é do provider (gc-session-ssh): esquecida lá, o job não pode passar a atualizar um MBP em uso
        self.write_cfg()
        for m in ("mbpt", "mini16t"):  # o MBP em uso e, de controle, o mini16 «em uso» também: a porta é só do notebook
            self.cur = m
            self.flag("presence", "uso")
        self.cur = "local"
        r = self.run3()
        self.assertIn("mbp: skipped_presence", r.stdout, r.stdout + r.stderr)
        self.assertEqual((self.at("mbpt", "gh"), self.at("mini16t", "gh")), ("2.100", "2.106"), "o MBP não é tocado; o mini16 não tem porta e atualiza")

    def test_a_ssh_that_fails_for_a_reason_other_than_sleep_is_unreachable_with_a_bead_even_on_the_sleeping_mbp(self):
        self.fleet()
        for why, token in (("Permission denied (publickey).", "Permission denied"), ("Host key verification failed.", "Host key verification"), ("ssh: Could not resolve hostname mbpt: Name or service not known", "Could not resolve hostname")):
            put(os.path.join(self.root, "ssh_down", "mbpt"), why + "\n", 0o644)
            for f in ("bd.log", "notify.log"):  # um log por volta: o `create` de uma volta não pode provar a seguinte
                if os.path.exists(os.path.join(self.root, f)):
                    os.unlink(os.path.join(self.root, f))
            r = self.run3()
            self.assertIn("mbp: unreachable", r.stdout, why + r.stdout + r.stderr)
            self.assertIn(token, r.stdout, "o motivo do ssh aparece, para quem abrir a bead")
            self.assertIn("não rodou em mbp: unreachable", self.log("bd.log"), why)
            self.assertIn("1 máquina(s) com problema", self.log("notify.log"), why)

    def test_worker_that_dies_midway_is_incomplete_with_a_bead(self):
        self.fleet()
        put(os.path.join(self.bin, "smokebrew"), '#!/bin/sh\n[ "$ST" = "' + self.st("mini16t") + '" ] && kill -9 $PPID\n[ "$(cat "$ST/linked/$1")" != "$(cat "$ST/bad/$1" 2>/dev/null)" ]\n')
        r = self.run3()
        self.assertIn("mini16: incomplete", r.stdout)
        self.assertIn("nightly-update:mini16:_machine", self.log("bd.log"))
        self.assertEqual(self.hstatus("mini64", "gh"), "updated")

    def test_different_claude_versions_are_said(self):
        self.fleet()
        self.cur = "mini16t"
        self.flag("claude_latest", "2.1.340")  # o mini16 não achou nada mais novo
        self.cur = "local"
        self.run3()
        self.assertIn("VERSÕES DIFERENTES", self.morning())

    def test_unreadable_ssh_config_is_a_blind_round_only_when_a_remote_machine_is_wanted(self):
        self.fleet()
        gone = {"GC_SSH_CONFIG": os.path.join(self.T, "nao-existe.json")}
        r = self.run3(extra=gone)
        self.assertEqual(r.returncode, 1)
        self.assertIn("-p 4", self.log("notify.log"))
        self.assertEqual(self.at("local", "gh"), "2.100", "rodada cega não atualiza nem o mini")
        for bad in ("{json torto", '{"hosts": []}'):  # JSON corrompido e `hosts` que não é objeto: o mesmo, rodada cega
            put(os.path.join(self.T, "ssh.json"), bad, 0o644)
            self.assertEqual(self.run3().returncode, 1, bad)
            self.assertEqual(self.at("local", "gh"), "2.100", bad)
        r = self.run_nu("--only", "mini64", extra=dict(self.env, **gone))
        self.assertEqual((r.returncode, self.hstatus("mini64", "gh")), (0, "updated"), r.stderr)

    def test_only_picks_the_machines_and_a_wrong_name_is_a_usage_error(self):
        self.fleet()
        r = self.run_nu("--only", "mini16", extra=self.env)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("mini16t", self.log("ssh.log"))
        self.assertNotIn("mbpt", self.log("ssh.log"))
        self.assertEqual((self.at("local", "gh"), self.at("mini16t", "gh")), ("2.100", "2.106"))
        self.assertEqual(self.run_nu("--only", "mini99", extra=self.env).returncode, 2)

    def test_a_malformed_host_in_the_config_is_an_error_with_a_bead_and_the_others_run(self):
        self.fleet()
        self.cfg["hosts"]["mini16"]["ssh"] = "mini16t; rm -rf /"
        self.write_cfg()
        r = self.run3()
        self.assertIn("mini16: error", r.stdout)
        self.assertIn("nightly-update:mini16:_machine", self.log("bd.log"))
        self.assertEqual((self.hstatus("mini64", "gh"), self.hstatus("mbp", "gh")), ("updated", "updated"))

    def test_a_job_defect_in_one_machine_does_not_lose_the_others(self):
        ns = load_module()

        def boom(label, *a):
            if label == "mbp":
                raise RuntimeError("defeito de teste")
            return {"host": label, "state": "ok", "detail": "", "rows": [], "machine": []}
        ns["run_machine"] = boom
        got = {x["host"]: x for x in (ns["run_safe"](h) for h in ("mini64", "mbp"))}
        self.assertEqual((got["mini64"]["state"], got["mbp"]["state"]), ("ok", "error"))
        self.assertIn("RuntimeError", got["mbp"]["detail"])


class PlistCases(unittest.TestCase):
    """o plist que o job entrega: o selftest antigo não o lia, e foi dele que veio o bloqueio do gate (BEADS_DOLT_AUTO_START ausente)."""
    PLIST = os.path.join(HERE, "com.gascity.nightly-update.plist")
    SCRIPT_IN_PLIST = "/Users/athos/gt/.gascity-gastown-hq/scripts/nightly-update.py"

    def load(self) -> dict:
        with open(self.PLIST, "rb") as f:
            return plistlib.load(f)

    def test_it_carries_what_the_city_demands_of_every_plist_it_loads(self):
        env = self.load()["EnvironmentVariables"]
        self.assertEqual(env.get("BEADS_DOLT_AUTO_START"), "0", "o bd que o launchd sobe sem isto levanta um Dolt próprio quando não acha o servidor (ga-d3ryi7k, 23/11), e este job só chama o bd quando algo falhou")
        self.assertEqual(env.get("BD_ACTOR"), "automation", "o `bd comment` do job (o `create` leva --actor) sai com o ator da automação, não com o do usuário")
        for lint in ("plist-bd-env-lint.py", "plist-comment-lint.py"):  # as duas guardas de plist do pre-push, nos mesmos termos
            r = subprocess.run([sys.executable, "-I", os.path.join(HERE, lint), self.PLIST], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, lint + r.stdout + r.stderr)

    def test_it_runs_at_0130_without_run_at_load_and_the_guard_alarms_when_the_script_is_gone(self):
        d = self.load()
        self.assertEqual((d["StartCalendarInterval"], d["RunAtLoad"]), ({"Hour": 1, "Minute": 30}, False))
        home = tempfile.mkdtemp(prefix="nu-plist-")
        self.addCleanup(shutil.rmtree, home, True)
        put(os.path.join(home, ".local", "bin", "notify"), '#!/bin/sh\necho "$*" >> "$HOME/notify.log"\n')

        def guard(script: str):  # o comando do plist com o script e o python do mini trocados pelos do teste: o que muda é só o caminho
            cmd = d["ProgramArguments"][2].replace(self.SCRIPT_IN_PLIST, script).replace("/usr/bin/python3", sys.executable)
            return subprocess.run(["/bin/bash", "-c", cmd], env={"HOME": home, "PATH": "/usr/bin:/bin"}, capture_output=True, text=True, timeout=60)
        r = guard(os.path.join(home, "nao-existe.py"))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        with open(os.path.join(home, "notify.log")) as f:
            self.assertIn("nao existe", f.read(), "script ausente avisa em vez de falhar calado")
        put(os.path.join(home, "ok.py"), "import sys; print('isolado', sys.flags.isolated)\n", 0o644)
        r = guard(os.path.join(home, "ok.py"))
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "isolado 1"), r.stderr)


class ReportCases(Base):
    SAME = {"mini64": "2.1.341", "mini16": "2.1.341", "mbp": "2.1.341"}

    def night(self, d: str, versions: dict, fail: int = 0, states: dict = None) -> None:
        """`versions`: o claude lido por máquina. `states`: o estado de cada máquina (padrão «ok» para as de `versions`; None = a linha da máquina não existe)."""
        os.makedirs(self.out, exist_ok=True)
        with open(os.path.join(self.out, "nightly-update.jsonl"), "a") as f:
            for h, st in dict({h: "ok" for h in versions}, **(states or {})).items():
                if st:
                    f.write(json.dumps({"night": d, "host": h, "machine_state": st}) + "\n")
            for h, v in versions.items():
                f.write(json.dumps({"night": d, "host": h, "tool": "claude", "kind": "claude", "status": "updated", "before": v, "after": v}) + "\n")
            for i in range(fail):
                f.write(json.dumps({"night": d, "host": "mini64", "tool": f"gh{i}", "kind": "brew", "status": "rolled_back"}) + "\n")

    def streak(self, *args: str) -> int:
        r = self.run_nu("--report", *args)
        self.assertEqual(r.returncode, 0, r.stderr)
        return int(r.stdout.strip().splitlines()[-1].split(":")[1].split("(")[0])

    def test_three_good_nights_in_a_row(self):
        for d in ("2026-12-07", "2026-12-08", "2026-12-09"):
            self.night(d, self.SAME)
        self.assertEqual(self.streak(), 3)

    def test_a_failure_a_different_version_or_a_gap_breaks_the_streak(self):
        for what, nights in (("falha da atualização", {"2026-12-07": {}, "2026-12-08": {"fail": 1}, "2026-12-09": {}}), ("versão diferente", {"2026-12-07": {}, "2026-12-08": {"v": dict(self.SAME, mbp="2.1.340")}, "2026-12-09": {}}),
                             ("buraco no dia 08", {"2026-12-07": {}, "2026-12-09": {}}), ("controle: sem defeito", {"2026-12-07": {}, "2026-12-08": {}, "2026-12-09": {}})):
            for d, kw in nights.items():
                self.night(d, kw.get("v", self.SAME), fail=kw.get("fail", 0))
            self.assertEqual(self.streak(), 3 if what.startswith("controle") else 1, what)  # a noite ruim fica NO MEIO: só a leitura da sequência inteira a pega, e o fim sozinho (a última noite) não
            os.unlink(os.path.join(self.out, "nightly-update.jsonl"))

    def test_a_night_without_proof_for_all_three_machines_is_not_a_good_night(self):
        two = {"mini64": "2.1.341", "mini16": "2.1.341"}
        for what, versions, states in (("sem a leitura do claude do MBP", two, {"mbp": "ok"}), ("sem o estado do MBP", self.SAME, {"mbp": None}), ("MBP incompleto", self.SAME, {"mbp": "incomplete"})):
            self.night("2026-12-09", versions, states=states)
            self.assertEqual(self.streak(), 0, what)
            os.unlink(os.path.join(self.out, "nightly-update.jsonl"))
        self.night("2026-12-09", self.SAME)
        self.assertEqual(self.streak(), 1, "controle: as três com prova")

    def test_nights_limits_the_listing_and_a_torn_line_is_skipped_with_a_warning(self):
        for d in ("2026-12-07", "2026-12-08", "2026-12-09"):
            self.night(d, self.SAME)
        with open(os.path.join(self.out, "nightly-update.jsonl"), "a") as f:
            f.write('{"night": "2026-12-09", "host\n{"night": "ontem", "host": "mini64"}\n')
        r = self.run_nu("--report", "--nights", "2")
        self.assertEqual((r.stdout.count("BOA"), "2026-12-07" in r.stdout), (2, False), r.stdout)
        self.assertIn("2 linha(s) do log ilegível", r.stderr)
        self.assertEqual(self.streak(), 3, "a linha torta não desfaz as noites boas")

    def test_the_report_says_how_old_the_last_recorded_night_is(self):
        for d in ("2026-12-07", "2026-12-08", "2026-12-09"):
            self.night(d, self.SAME)
        r = self.run_nu("--report", now="2026-12-14 09:00")
        self.assertIn("última noite registrada: 2026-12-09 (há 5 dia(s))", r.stdout)
        self.assertEqual(r.stdout.strip().splitlines()[-1], "sequência de noites boas até a última: 3 (meta 3)", "a sequência segue sendo a última linha e não é desfeita: a idade vai ao lado, e quem lê vê que o job parou")
        self.assertIn("(há 0 dia(s))", self.run_nu("--report", now="2026-12-09 09:00").stdout)
        os.unlink(os.path.join(self.out, "nightly-update.jsonl"))
        with open(os.path.join(self.out, "nightly-update.jsonl"), "w") as f:  # só linhas tortas: nenhuma noite para datar, e a sequência é 0 (sem a idade inventada)
            f.write('{"night": "ontem", "host": "mini64"}\nnão é json\n')
        r = self.run_nu("--report", now="2026-12-14 09:00")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("última noite registrada", r.stdout)
        self.assertEqual(r.stdout.strip().splitlines()[-1], "sequência de noites boas até a última: 0 (meta 3)")

    def test_an_unreadable_clock_is_rc_1_with_no_made_up_age(self):
        self.night("2026-12-09", self.SAME)
        r = self.run_nu("--report", now="ontem")
        self.assertEqual((r.returncode, r.stdout), (1, ""), r.stderr)
        self.assertIn("NU_NOW ilegível", r.stderr)
        self.assertNotIn("Traceback", r.stderr)


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    mod = sys.modules[__name__]
    suite = unittest.defaultTestLoader.loadTestsFromNames(names, mod) if names else unittest.defaultTestLoader.loadTestsFromModule(mod)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
