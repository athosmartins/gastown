#!/usr/bin/env -S python3 -I
"""test_nightly_update.py — hermético: o brew e o resto são stubs; nada toca o brew real da máquina (ga-3gh8dx7.1, fatia 1).

Contents
  Casos · Mutantes · Como roda

CASOS  brew: atualiza · volta atrás (e retém a versão ruim na noite seguinte) · volta que NÃO volta (rollback_failed; link que mente) · já quebrava antes · pinned/ausente/atual · comando de atualizar falha · índice ilegível = error, nunca atual · worker que morre = incomplete
  janela e prazo: fora de 00-06h · depois das 04:30 · --force-window · --dry-run não muda nada · disco baixo · lock · manifest com NEVER (dolt, bd, tmux...) recusado · manifest ilegível = rodada cega · estado ilegível guardado
MUTANTES  `--mutants` aplica trocas no nightly-update.py (cópia) e exige que o teste escolhido REPROVE com cada uma: um teste que só passa não prova nada.
Como roda: `python3 -I scripts/test_nightly_update.py [Classe.teste ...]` (NU_SCRIPT troca o alvo) · `... --mutants`.
"""
from __future__ import annotations

import fcntl
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.environ.get("NU_SCRIPT") or os.path.join(HERE, "nightly-update.py")
NIGHT = "2026-12-09 01:30"

BREW = r'''#!/bin/sh
echo "$*" >> "$ST/brew.log"
C="$ST/cellar"
case "$1" in
  update) [ -e "$ST/update_fail" ] && { echo "update boom" >&2; exit 1; }; exit 0;;
  --cellar) echo "$C";;
  list) ls "$C" 2>/dev/null;;
  outdated)
    [ -e "$ST/outdated_garbage" ] && { echo "isto nao e json"; exit 0; }
    printf '{"formulae":['; sep=""
    for f in $(ls "$ST/avail" 2>/dev/null); do
      pin=false; [ -e "$ST/pinned/$f" ] && pin=true
      printf '%s{"name":"%s","installed_versions":["%s"],"current_version":"%s","pinned":%s}' "$sep" "$f" "$(cat "$ST/linked/$f")" "$(cat "$ST/avail/$f")" "$pin"; sep=","
    done; printf '],"casks":[]}\n';;
  info)
    f="$3"; lk=null; [ -s "$ST/linked/$f" ] && lk="\"$(cat "$ST/linked/$f")\""
    inst=""; sep=""; for v in $(ls "$C/$f" 2>/dev/null | sort -V); do inst="$inst$sep{\"version\":\"$v\"}"; sep=","; done
    printf '{"formulae":[{"name":"%s","linked_keg":%s,"installed":[%s]}]}\n' "$f" "$lk" "$inst";;
  upgrade)
    f="$3"; [ -e "$ST/upgrade_fail/$f" ] && { echo "upgrade boom" >&2; exit 1; }
    new=$(cat "$ST/avail/$f"); mkdir -p "$C/$f/$new"; echo "$new" > "$ST/linked/$f"; rm -f "$ST/avail/$f";;
  unlink) rm -f "$ST/linked/$2";;
  link)
    f="$3"; [ -e "$ST/link_fail" ] && { echo "link boom" >&2; exit 1; }
    [ -e "$ST/link_wrong" ] && { echo bogus > "$ST/linked/$f"; exit 0; }
    ls "$C/$f" | sort -V | tail -1 > "$ST/linked/$f";;
  *) exit 0;;
esac
'''
SMOKEBREW = '#!/bin/sh\n! grep -qxF "$(cat "$ST/linked/$1" 2>/dev/null)" "$ST/bad/$1" 2>/dev/null\n'


def put(path: str, text: str, mode: int = 0o755) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


class Base(unittest.TestCase):
    def setUp(self):
        self.T = tempfile.mkdtemp(prefix="nu-test-")
        self.addCleanup(shutil.rmtree, self.T, True)
        self.root, self.out, self.bin = (os.path.join(self.T, d) for d in ("st", "out", "bin"))
        put(os.path.join(self.bin, "brew"), BREW)
        put(os.path.join(self.bin, "smokebrew"), SMOKEBREW)
        for d in ("cellar", "linked", "avail", "pinned", "bad", "upgrade_fail", "h"):
            os.makedirs(os.path.join(self.st(), d), exist_ok=True)
        self.manifest = {"brew": [{"name": "gh", "smoke": [["smokebrew", "gh"]]}, {"name": "jq", "smoke": [["smokebrew", "jq"]]}]}
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def st(self) -> str:
        return os.path.join(self.root, "local")

    def brew(self, f: str, linked: str, avail: str = "", pinned: bool = False, bad: str = "") -> None:
        s = self.st()
        os.makedirs(os.path.join(s, "cellar", f, linked), exist_ok=True)
        put(os.path.join(s, "linked", f), linked + "\n", 0o644)
        if avail:
            put(os.path.join(s, "avail", f), avail + "\n", 0o644)
        if pinned:
            put(os.path.join(s, "pinned", f), "", 0o644)
        if bad:
            put(os.path.join(s, "bad", f), bad + "\n", 0o644)

    def flag(self, name: str, text: str = "1") -> None:
        put(os.path.join(self.st(), name), text + "\n", 0o644)

    def run_nu(self, *args: str, now: str = NIGHT, extra: dict = None, input_: bytes = None) -> subprocess.CompletedProcess:
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": os.path.join(self.st(), "h"), "ST": self.st(), "NU_OUT": self.out, "GC_CITY_PATH": self.T,
               "NU_MANIFEST": os.path.join(self.T, "manifest.json"), "NU_NOW": now, "NU_MIN_FREE_GB": "0.001", "NU_MACHINE_TIMEOUT_S": "120"}
        env.update(extra or {})
        return subprocess.run([sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True, env=env, timeout=240, input=input_ and input_.decode())

    def rows(self) -> dict:
        """{ferramenta: linha} da última noite gravada."""
        out: dict = {}
        try:
            with open(os.path.join(self.out, "nightly-update.jsonl")) as f:
                for ln in f:
                    r = json.loads(ln)
                    if "tool" in r:
                        out[r["tool"]] = r
        except FileNotFoundError:
            pass
        return out

    def status(self, tool: str) -> str:
        r = self.rows().get(tool)
        return r["status"] if r else "<sem linha>"

    def read(self, rel: str) -> str:
        try:
            with open(os.path.join(self.st(), rel)) as f:
                return f.read().strip()
        except OSError:
            return ""

    def state(self) -> dict:
        try:
            with open(os.path.join(self.out, "state.json")) as f:
                return json.load(f)
        except OSError:
            return {}

    def linked(self, f: str) -> str:
        return self.read(f"linked/{f}")

class BrewCases(Base):
    def test_updated(self):
        self.brew("gh", "2.100", "2.106")
        self.brew("jq", "1.8", "")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.status("jq"), "current")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertIn("gh", open(os.path.join(self.out, "morning-line.txt")).read())
        self.assertEqual(self.state().get("holds"), {})

    def test_rollback_and_hold_next_night(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertEqual(self.linked("gh"), "2.100", "a versão de antes tem que voltar a ser a ligada")
        self.assertEqual(sorted(os.listdir(os.path.join(self.st(), "cellar", "gh"))), ["2.100"], "o keg novo sai do caminho")
        self.assertTrue(any(n.startswith("gh-2.106-") for n in os.listdir(os.path.join(self.st(), "cellar", ".nu-quarantine"))))
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"})
        upgrades = self.read("brew.log").count("upgrade")
        self.flag("avail_again", text="x")
        put(os.path.join(self.st(), "avail", "gh"), "2.106\n", 0o644)  # o brew oferece a MESMA versão ruim de novo
        r = self.run_nu()
        self.assertEqual(self.status("gh"), "held")
        self.assertEqual(self.read("brew.log").count("upgrade"), upgrades, "versão retida NÃO é reinstalada")
        put(os.path.join(self.st(), "avail", "gh"), "2.107\n", 0o644)  # uma versão DIFERENTE sai da retenção
        self.run_nu()
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.state()["holds"], {})

    def test_rollback_that_does_not_roll_back(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        self.flag("link_fail")
        r = self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed")
        self.assertEqual(r.returncode, 0)

    def test_rollback_command_ok_but_state_wrong_is_caught(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        self.flag("link_wrong")  # `brew link` devolve 0 mas liga outra coisa: só a conferência pega
        self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed")
        self.assertIn("NÃO VOLTOU", self.rows()["gh"]["detail"])

    def test_broken_before_is_not_rolled_back(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.st(), "bad", "gh"), "2.100\n2.106\n", 0o644)  # nem a de antes nem a de depois passam: não é da atualização
        self.run_nu()
        self.assertEqual(self.status("gh"), "broken_before")
        self.assertEqual(self.linked("gh"), "2.106")

    def test_pinned_absent_current(self):
        self.brew("gh", "2.100", "2.106", pinned=True)
        self.run_nu()
        self.assertEqual(self.status("gh"), "pinned")
        self.assertEqual(self.status("jq"), "absent")
        self.assertEqual(self.linked("gh"), "2.100")

    def test_upgrade_command_fails_tool_still_good(self):
        self.brew("gh", "2.100", "2.106")
        os.makedirs(os.path.join(self.st(), "upgrade_fail"), exist_ok=True)
        self.flag("upgrade_fail/gh")
        self.run_nu()
        self.assertEqual(self.status("gh"), "update_failed")

    def test_unreadable_index_is_error_not_current(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("outdated_garbage")
        self.run_nu()
        self.assertEqual(self.status("gh"), "error")
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_worker_that_dies_midway_is_incomplete(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.bin, "smokebrew"), '#!/bin/sh\nkill -9 $PPID\n')  # a fumaça mata o worker no meio da noite
        r = self.run_nu()
        self.assertIn("mini64: incomplete", r.stdout)
        self.assertEqual(r.returncode, 0)


class WindowCases(Base):
    def test_outside_window_does_nothing(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(now="2026-12-09 14:00")
        self.assertEqual(r.returncode, 0)
        self.assertIn("PULADO", r.stdout)
        self.assertEqual(self.read("brew.log"), "")
        self.assertEqual(self.linked("gh"), "2.100")

    def test_force_window_runs(self):
        self.brew("gh", "2.100", "2.106")
        self.run_nu("--force-window", now="2026-12-09 14:00")
        self.assertEqual(self.status("gh"), "updated")

    def test_worker_refuses_outside_window_even_if_called_directly(self):
        self.brew("gh", "2.100", "2.106")
        cfg = json.dumps({"host": "x", "now": "2026-12-09 14:00", "manifest_path": os.path.join(self.T, "manifest.json")})
        r = self.run_nu("--worker", input_=("\n" + cfg + "\n").encode())
        self.assertIn("outside_window", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")

    def test_deadline_stops_new_items(self):
        self.brew("gh", "2.100", "2.106")
        self.run_nu(now="2026-12-09 04:45")
        self.assertEqual(self.status("gh"), "deadline")
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_dry_run_changes_nothing(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu("--dry-run")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.linked("gh"), "2.100")
        self.assertNotIn("upgrade", self.read("brew.log"))
        self.assertFalse(os.path.exists(os.path.join(self.out, "nightly-update.jsonl")))
        self.assertIn("would_update", r.stdout)

    def test_low_disk_skips_machine(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(extra={"NU_MIN_FREE_GB": "99999999"})
        self.assertIn("skipped_disk", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")

    def test_second_run_while_locked_is_skipped(self):
        os.makedirs(self.out, exist_ok=True)
        with open(os.path.join(self.out, "lock"), "w") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            self.brew("gh", "2.100", "2.106")
            r = self.run_nu()
        self.assertIn("outra rodada em curso", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")


class ManifestCases(Base):
    def test_never_list_is_refused(self):
        for name in ("dolt", "beads", "tmux", "gascity", "bd"):
            self.manifest = {"brew": [{"name": name, "smoke": [["true"]]}]}
            put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, name)
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_default_manifest_has_nothing_from_never(self):
        src = open(SCRIPT).read()
        ns: dict = {"__name__": "nu"}
        exec(compile(src, SCRIPT, "exec"), ns)
        man = ns["load_manifest"]("")
        names = [i["name"].split("@")[0].lower() for i in man["brew"]]
        self.assertTrue(set(names).isdisjoint(ns["NEVER"]), names)
        self.assertTrue(len(man["brew"]) >= 8)

    def test_unreadable_manifest_is_blind(self):
        r = self.run_nu(extra={"NU_MANIFEST": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)


class StateCases(Base):
    def test_corrupt_state_is_kept_as_evidence_and_the_night_still_runs(self):
        self.brew("gh", "2.100", "2.106")
        os.makedirs(self.out, exist_ok=True)
        put(os.path.join(self.out, "state.json"), "{ isto nao e json", 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertIn("isto nao e json", open(os.path.join(self.out, "state.json.corrupt")).read())
        self.assertIn("ilegível", r.stderr)


def run_suite() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    return 0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1


MUTANTS = [  # (nome, trecho exato do nightly-update.py, troca, teste que TEM que reprovar): cada mutante roda só o seu teste
    ("M1 rollback_failed escondido como rolled_back", 'row["status"] = "rollback_failed" if err else "rolled_back"', 'row["status"] = "rolled_back"', "BrewCases.test_rollback_that_does_not_roll_back"),
    ("M2 sem conferir a volta", 'if back != before or sback == "fail":', "if False:", "BrewCases.test_rollback_command_ok_but_state_wrong_is_caught"),
    ("M3 volta atrás mesmo quando já falhava antes", 'elif sa == "fail" and sb == "fail":', 'elif False:', "BrewCases.test_broken_before_is_not_rolled_back"),
    ("M4 retenção ignorada", 'if cand != "?" and holds.get(f"{host}:{tool.name}") == cand:', "if False:", "BrewCases.test_rollback_and_hold_next_night"),
    ("M5 NEVER aceita dolt", 'base in NEVER', "False", "ManifestCases.test_never_list_is_refused"),
    ("M6 janela ignorada no orquestrador", "if not a.force_window and not (WINDOW[0] <= now.hour < WINDOW[1]):", "if False:", "WindowCases.test_outside_window_does_nothing"),
    ("M7 janela ignorada no worker", 'if not cfg.get("force_window") and not (WINDOW[0] * 60 <= mins < WINDOW[1] * 60):', "if False:", "WindowCases.test_worker_refuses_outside_window_even_if_called_directly"),
    ("M10 worker sem linha final conta como ok", "if not ended:", "if False:", "BrewCases.test_worker_that_dies_midway_is_incomplete"),
    ("M11 índice ilegível vira «nada a atualizar»", 'ctx["brew_outdated"] = {x["name"]: x for x in json.loads(o.out)["formulae"]} if o.rc == 0 else None', 'ctx["brew_outdated"] = {}', "BrewCases.test_unreadable_index_is_error_not_current"),
    ("M12 dry-run instala", 'if dry:\n            row["status"] = "would_update"', 'if False:\n            row["status"] = "would_update"', "WindowCases.test_dry_run_changes_nothing"),
    ("M13 prazo das 04:30 ignorado", 'if not cfg.get("force_window") and now.hour * 60 + now.minute >= last:', "if False:", "WindowCases.test_deadline_stops_new_items"),
]


def run_mutants() -> int:
    from concurrent.futures import ThreadPoolExecutor
    src = open(SCRIPT).read()

    def one(m: tuple) -> tuple:
        name, old, new, test = m
        if src.count(old) < 1:
            return name, "INAPLICÁVEL (trecho não encontrado: ajuste o mutante)"
        d = tempfile.mkdtemp(prefix="nu-mut-")
        try:
            p = os.path.join(d, "nightly-update.py")
            with open(p, "w") as f:
                f.write(src.replace(old, new, 1))
            r = subprocess.run([sys.executable, "-I", os.path.realpath(__file__), test], env=dict(os.environ, NU_SCRIPT=p), capture_output=True, text=True, timeout=600)
            return name, "MORTO" if r.returncode != 0 else "SOBREVIVEU"
        finally:
            shutil.rmtree(d, True)

    with ThreadPoolExecutor(max_workers=4) as ex:
        res = list(ex.map(one, MUTANTS))
    for name, v in res:
        print(f"{name}: {v}", file=sys.stderr)
    bad = [n for n, v in res if v != "MORTO"]
    print((f"mutantes que NÃO morreram: {'; '.join(bad)}" if bad else f"{len(MUTANTS)} mutantes, todos mortos"), file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    if "--mutants" in sys.argv:
        sys.exit(run_mutants())
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    if names:
        res = unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(unittest.defaultTestLoader.loadTestsFromNames(names, sys.modules[__name__]))
        sys.exit(0 if res.wasSuccessful() else 1)
    sys.exit(run_suite())
