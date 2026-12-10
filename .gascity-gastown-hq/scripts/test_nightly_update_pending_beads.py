#!/usr/bin/env -S python3 -I
"""test_nightly_update_pending_beads.py — a fila `pending_beads` do state.json com valor torto (ga-5353jch: 2 achados RARO do gate em ga-3gh8dx7.1.1). TRAVADO pelo repro-lock: caso novo vai em OUTRO arquivo.

Contents
  Casos · Como roda

CASOS  prio que o `in (0, 1, 2, 3, 4)` deixa passar por igualdade (True == 1, 1.0 == 1) vira `--priority True` / `--priority 1.0`, o `bd create` recusa (achado do gate; o dublê do teste recusa) e a pendente nunca sai: tem de ser descartada com aviso, antes do bd ·
  `pending_beads` que não é lista (objeto solto, texto, número, booleano) é descartado INTEIRO e o stderr diz; a rodada e os holds seguem ·
  controles que já passam (o conserto errado os quebra): prio int fora da faixa continua descartada, prio int boa continua virando bead, sem state.json / null / [] não avisam nada.
Como roda: `python3 -I scripts/test_nightly_update_pending_beads.py [Classe.teste ...]`. O arnês (stubs de brew, bd e notify, `run_nu`) é o de test_nightly_update.py; NU_SCRIPT troca o alvo.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_nightly_update import Base, put  # noqa: E402

STRICT_BD = r'''#!/bin/sh
echo "$*" >> "$ST_ROOT/bd.log"
case "$3" in
  list) echo "[]";;
  create) p=""; while [ $# -gt 0 ]; do [ "$1" = "--priority" ] && p="$2"; shift; done
          case "$p" in [0-4]) echo "nu-bead-1";; *) echo "bd: prioridade invalida: $p" >&2; exit 1;; esac;;
  comment) exit 0;;
esac
'''  # dublê que recusa prioridade fora de 0-4 (o do arnês aceita qualquer coisa); a recusa do bd REAL a `True`/`1.0` não foi medida aqui (é a do achado do gate): o teste prova que o item nem chega ao bd
ITEM = {"label": "nightly-update:mini64:gh", "title": "Atualizacao noturna: gh em mini64 revertida", "desc": "mini64/gh: rolled_back", "prio": 1}


class PendingBeads(Base):
    def setUp(self):
        super().setUp()
        put(os.path.join(self.bin, "bd"), STRICT_BD)
        self.brew("gh", "2.100", "2.106")  # noite boa: nenhuma bead nova, só a fila que o state.json já traz
        os.makedirs(self.out, exist_ok=True)

    def plant(self, pending) -> None:
        put(os.path.join(self.out, "state.json"), json.dumps({"holds": {"mini64:jq": "1.9"}, "pending_beads": pending}), 0o644)

    def night(self):
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)  # a fila torta não deixa a rodada cega
        self.assertEqual(self.state()["holds"], {"mini64:jq": "1.9"}, "nem leva os holds junto")
        return r

    def assert_dropped(self, item: dict) -> None:
        self.plant([item])
        r = self.night()
        self.assertEqual(self.log("bd.log"), "", f"prio {item['prio']!r} não pode chegar ao `bd`")
        self.assertEqual(self.state()["pending_beads"], [], "e não pode ficar pendente para sempre")
        self.assertIn("ilegível", r.stderr)

    def test_bool_prio_is_dropped_before_bd(self):  # True == 1: passava, e o str() ia no `--priority True`
        self.assert_dropped(dict(ITEM, prio=True))

    def test_float_prio_is_dropped_before_bd(self):  # 1.0 == 1: passava, e o str() ia no `--priority 1.0`
        self.assert_dropped(dict(ITEM, prio=1.0))

    def test_int_prio_out_of_range_is_still_dropped(self):  # controle: já passava
        self.assert_dropped(dict(ITEM, prio=9))

    def test_int_prio_in_range_is_still_created(self):  # controle: já passava
        self.plant([dict(ITEM, prio=1)])
        r = self.night()
        self.assertRegex(self.log("bd.log"), r"create .*--priority 1\b")
        self.assertEqual(self.state()["pending_beads"], [])
        self.assertNotIn("ilegível", r.stderr)

    def test_queue_that_is_not_a_list_is_dropped_whole_and_said(self):
        for bad in (dict(ITEM), "lixo", 7, False):  # objeto solto (faltou o `[ ]`), texto, número, booleano
            with self.subTest(pending_beads=bad):
                self.plant(bad)
                r = self.night()
                self.assertEqual(self.state()["pending_beads"], [], "a fila recomeça vazia")
                self.assertEqual(self.log("bd.log"), "", "o valor torto não vira bead")
                self.assertIn("ilegível", r.stderr, "e o stderr diz que descartou: não some calado")

    def test_first_night_without_state_json_says_nothing_about_the_queue(self):  # controle: já passava (a 1ª noite não tem state.json)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("ilegível", r.stderr)
        self.assertEqual(self.state()["pending_beads"], [])

    def test_null_or_empty_queue_says_nothing(self):  # controle: já passava; só o que está lá e é torto avisa
        for pending in (None, []):
            with self.subTest(pending_beads=pending):
                self.plant(pending)
                r = self.night()
                self.assertNotIn("ilegível", r.stderr)
                self.assertEqual(self.state()["pending_beads"], [])


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    loader = unittest.defaultTestLoader
    suite = loader.loadTestsFromNames(names, sys.modules[__name__]) if names else loader.loadTestsFromTestCase(PendingBeads)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
