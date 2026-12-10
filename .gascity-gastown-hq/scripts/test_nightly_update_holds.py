#!/usr/bin/env -S python3 -I
"""test_nightly_update_holds.py — o `holds` do state.json com valor torto (ga-3d3a09i: achado RARO do gate em ga-5353jch, irmão de classe da fila `pending_beads`). TRAVADO pelo repro-lock: caso novo vai em OUTRO arquivo.

Contents
  Casos · Como roda

CASOS  `holds` que não é objeto (lista, texto, número, `true`; e os falsos `[]`, `""`, `0`, `false`, que o `or {}` calava). Antes do conserto: lista de texto, texto, número e `true` deixavam a rodada CEGA (rc 1, notify P4, state.json deixado como estava) e a lista de pares perdia a atualização da noite (o worker errava o item em `holds.get`, rc 0, sem aviso) ·
  tem de ser descartado INTEIRO com aviso no stderr, a noite roda (o ensaio também) e o state.json é regravado, com a retenção nova da noite no lugar do valor torto ·
  controles que já passam (o conserto errado os quebra): `holds` objeto continua retendo a versão ruim; sem a chave, `null`, `{}` e a 1ª noite (sem state.json) não avisam nada.
Como roda: `python3 -I scripts/test_nightly_update_holds.py [Classe.teste ...]`. O arnês (stubs de brew, bd e notify, `run_nu`) é o de test_nightly_update.py; NU_SCRIPT troca o alvo.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_nightly_update import Base, put  # noqa: E402


class HoldsShape(Base):
    def setUp(self):
        super().setUp()
        self.brew("gh", "2.100", "2.106")  # tem candidata: é aí que o worker consulta os holds
        os.makedirs(self.out, exist_ok=True)

    def plant(self, **fields) -> None:
        put(os.path.join(self.out, "state.json"), json.dumps(dict({"pending_beads": []}, **fields)), 0o644)

    def night(self, holds, *args):
        """sandbox novo (o upgrade da rodada anterior já mexeu no stub do brew), `holds` plantado e uma rodada."""
        self.setUp()
        self.plant(holds=holds)
        return self.run_nu(*args)

    def test_holds_that_is_not_an_object_does_not_blind_the_night(self):
        for bad in (["mini64:jq"], [["mini64:jq", "1.9"]], "lixo", 7, True):  # lista de texto, lista de pares (o `dict()` aceita), texto, número, booleano
            with self.subTest(holds=bad):
                r = self.night(bad)
                self.assertEqual(r.returncode, 0, "o state.json torto não deixa a rodada cega: " + r.stderr)
                self.assertEqual(self.status("gh"), "updated", "e a noite atualiza: o worker não erra o item por causa dos holds")
                self.assertEqual(self.log("notify.log"), "", "noite boa: ninguém é acordado")
                self.assertEqual(self.state().get("holds"), {}, "os holds recomeçam vazios e o state.json é regravado")
                self.assertRegex(r.stderr, r"holds.*ilegível", "e o stderr diz que descartou: não some calado")

    def test_falsy_holds_that_is_not_an_object_is_said_too(self):
        for bad in ([], "", 0, False):  # o `or {}` os calava: viravam {} sem uma palavra
            with self.subTest(holds=bad):
                r = self.night(bad)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.status("gh"), "updated")
                self.assertEqual(self.state().get("holds"), {})
                self.assertRegex(r.stderr, r"holds.*ilegível", "falso não é objeto: sumir calado é o mesmo defeito")

    def test_dry_run_with_holds_that_is_not_an_object_rehearses_and_says_so(self):
        r = self.night("lixo", "--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("gh: would_update", r.stdout, "o ensaio mostra a atualização que a noite faria, não um item com defeito")
        self.assertRegex(r.stderr, r"holds.*ilegível")
        self.assertEqual(self.state().get("holds"), "lixo", "e o ensaio não grava nada: o state.json fica como estava")

    def test_the_night_after_the_discard_keeps_its_own_hold(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")  # a 2.106 reprova na fumaça: volta atrás e fica retida
        self.plant(holds="lixo")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertEqual(self.state().get("holds"), {"mini64:gh": "2.106"}, "a retenção desta noite entra no lugar do valor torto")

    def test_holds_object_still_holds_the_bad_version_and_says_nothing(self):  # controle: já passava
        r = self.night({"mini64:gh": "2.106"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "held", "a versão que já reprovou continua retida")
        self.assertEqual(self.linked("gh"), "2.100", "e não foi instalada")
        self.assertEqual(self.state().get("holds"), {"mini64:gh": "2.106"})
        self.assertNotIn("holds", r.stderr)

    def test_missing_null_or_empty_holds_say_nothing(self):  # controle: já passava; só o que está lá e é torto avisa
        for name, state in (("sem a chave", {"pending_beads": []}), ("null", {"holds": None, "pending_beads": []}), ("objeto vazio", {"holds": {}, "pending_beads": []}), ("sem state.json", None)):
            with self.subTest(holds=name):
                self.setUp()
                if state is not None:
                    put(os.path.join(self.out, "state.json"), json.dumps(state), 0o644)
                r = self.run_nu()
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.status("gh"), "updated")
                self.assertNotIn("holds", r.stderr)


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    loader = unittest.defaultTestLoader
    suite = loader.loadTestsFromNames(names, sys.modules[__name__]) if names else loader.loadTestsFromTestCase(HoldsShape)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
