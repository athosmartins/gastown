#!/usr/bin/env -S python3 -I
"""test_nightly_update_holds_values.py — o VALOR de cada entrada do `holds` do state.json (ga-752mtvw: achado RARO do gate em ga-3d3a09i, irmão do `holds` que não é objeto). TRAVADO pelo repro-lock: caso novo vai em OUTRO arquivo.

Contents
  Casos · Como roda

CASOS  entrada de `holds` cujo valor não é texto (`null`, `true`, `false`, `0`, `1`, `2.106` sem aspas, `["2.106"]`, `[]`, `{"v": "2.106"}`, `{}`): nunca igualava a candidata, então a versão que o humano quis reter era reinstalada com rc 0 e o stderr vazio; a entrada de uma ferramenta sem candidata seguia no state.json depois da rodada, calada (as 10 formas medidas por sonda antes do conserto) ·
  tem de sair do `holds` com UMA linha no stderr que diz quantas entradas, as chaves e o tipo de cada uma (o ensaio também, sem gravar nada); as entradas legíveis ao lado continuam valendo e a noite roda ·
  controles que já passam (o conserto errado os quebra): texto de OUTRA versão, texto vazio (vale como retenção limpa) e texto sem cara de versão não avisam nada.
Como roda: `python3 -I scripts/test_nightly_update_holds_values.py [Classe.teste ...]`. O arnês (stubs de brew, bd e notify, `run_nu`) é o de test_nightly_update.py; NU_SCRIPT troca o alvo.
"""
from __future__ import annotations

import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_nightly_update import Base, put  # noqa: E402

SAID = r"holds do state\.json com valor ilegível"  # o começo do aviso: os regex ancoram nele, não numa palavra solta
TRUTHY = [(True, "bool"), (1, "int"), (2.106, "float"), (["2.106"], "list"), ({"v": "2.106"}, "dict")]  # 2.106 sem aspas é JSON válido: a versão vira número
FALSY = [(None, "NoneType"), (False, "bool"), (0, "int"), ([], "list"), ({}, "dict")]


class HoldsValues(Base):
    def setUp(self):
        super().setUp()
        self.brew("gh", "2.100", "2.106")  # tem candidata: é aí que o worker consulta os holds
        self.brew("jq", "1.7")  # sem candidata: a entrada dele só passa pela regravação
        os.makedirs(self.out, exist_ok=True)

    def night(self, holds, *args, bad=""):
        """sandbox novo (o upgrade da rodada anterior já mexeu no stub do brew), `holds` plantado e uma rodada."""
        self.setUp()
        if bad:
            self.brew("gh", "2.100", "2.106", bad=bad)  # a 2.106 reprova na fumaça: volta atrás
        put(os.path.join(self.out, "state.json"), json.dumps({"holds": holds, "pending_beads": []}), 0o644)
        return self.run_nu(*args)

    def test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs(self):
        for bad, kind in TRUTHY:
            with self.subTest(value=bad):
                r = self.night({"mini64:gh": bad})
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.status("gh"), "updated", "a retenção que não dá para ler não vale: a noite roda")
                self.assertRegex(r.stderr, SAID + rf".*mini64:gh \({kind}\)", "o stderr diz qual entrada e que tipo era: a retenção não some calada")
                self.assertEqual(self.log("notify.log"), "", "noite boa: ninguém é acordado")

    def test_entry_with_a_falsy_value_that_is_not_text_is_said_too(self):
        for bad, kind in FALSY:  # um `if valor` no lugar do teste de tipo os deixaria passar calados
            with self.subTest(value=bad):
                r = self.night({"mini64:gh": bad})
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.status("gh"), "updated")
                self.assertRegex(r.stderr, SAID + rf".*mini64:gh \({kind}\)", "falso não é texto: sumir calado é o mesmo defeito")

    def test_bad_entry_of_a_tool_with_no_candidate_leaves_state_json_and_is_said_only_once(self):
        r = self.night({"mini64:jq": ["1.9"]})  # o jq não tem candidata: o worker nem consulta a entrada
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(r.stderr, SAID + r".*mini64:jq \(list\)")
        self.assertEqual(self.state().get("holds"), {}, "a entrada torta sai do state.json: a regravação não a leva para a noite seguinte")
        again = self.run_nu()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertNotIn("holds", again.stderr, "e a noite seguinte não repete o aviso")

    def test_good_entries_next_to_a_bad_one_keep_holding(self):
        r = self.night({"mini64:gh": "2.106", "mini64:jq": ["1.9"]})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "held", "a retenção legível continua valendo")
        self.assertEqual(self.linked("gh"), "2.100", "e a versão retida não foi instalada")
        self.assertRegex(r.stderr, SAID + r".*mini64:jq \(list\)")
        self.assertNotIn("mini64:gh", r.stderr, "o aviso nomeia só a entrada torta")
        self.assertEqual(self.state().get("holds"), {"mini64:gh": "2.106"}, "e o state.json fica só com a legível")

    def test_every_bad_entry_is_named_in_one_line(self):
        r = self.night({"mini64:gh": 2.106, "mini64:jq": None})
        said = [ln for ln in r.stderr.splitlines() if "holds do state.json" in ln]
        self.assertEqual(len(said), 1, "UMA linha para todas as entradas: " + r.stderr)
        self.assertRegex(said[0], r"2 entrada\(s\)")
        self.assertIn("mini64:gh (float)", said[0])
        self.assertIn("mini64:jq (NoneType)", said[0])

    def test_dry_run_says_it_and_leaves_state_json_as_it_was(self):
        r = self.night({"mini64:gh": ["2.106"]}, "--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("gh: would_update", r.stdout, "o ensaio mostra a atualização que a noite faria")
        self.assertRegex(r.stderr, SAID + r".*mini64:gh \(list\)", "o ensaio diz também: o aviso não espera a rodada de verdade")
        self.assertEqual(self.state().get("holds"), {"mini64:gh": ["2.106"]}, "o ensaio não grava nada")

    def test_version_that_fails_again_is_held_again_after_the_loss_was_said(self):
        r = self.night({"mini64:gh": ["2.106"]}, bad="2.106")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertRegex(r.stderr, SAID + r".*mini64:gh \(list\)", "a retenção que não valeu custou uma tentativa: o stderr diz por quê")
        self.assertEqual(self.state().get("holds"), {"mini64:gh": "2.106"}, "e a retenção nova da noite ocupa o lugar da torta")

    def test_text_values_are_never_said_even_when_they_do_not_match(self):  # controle: já passava
        for ok in ("2.105", "", "lixo"):  # outra versão; texto vazio (vale como retenção limpa); texto sem cara de versão
            with self.subTest(value=ok):
                r = self.night({"mini64:gh": ok})
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(self.status("gh"), "updated", "texto que não é a candidata não retém nada")
                self.assertNotIn("holds", r.stderr)


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    loader = unittest.defaultTestLoader
    suite = loader.loadTestsFromNames(names, sys.modules[__name__]) if names else loader.loadTestsFromTestCase(HoldsValues)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
