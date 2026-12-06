"""Testes de production-funnel.py (ga-le91q43): logs de amostra, fonte ausente/ilegível → null (nunca 0), bd/gc/provider falsos. Hora local FIXA: São Paulo."""
import ast
import importlib.util
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr
from unittest import mock

os.environ["TZ"] = "America/Sao_Paulo"
time.tzset()
SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "production-funnel.py")
spec = importlib.util.spec_from_file_location("production_funnel", SCRIPT)
M = importlib.util.module_from_spec(spec)
spec.loader.exec_module(M)

AGORA = "2026-12-06T22:14:00Z"  # 19:14 locais; o dia local 06/12 começa às 03:00Z
T = M._utc(AGORA)
PILOT = [
    "[2026-12-04 08:00:00] [pilot-dispatcher] === Pilot sweep start ===",
    "[2026-12-05 10:05:00] [pilot-dispatcher] Dispatch complete: sling_bead=ga-s1 target=dog slot=dog-1 reuse=0 session_state=none",
    "[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=dog-remote-1 (ga-2hd02v.1.14)",
    "[2026-12-06 11:05:00] [pilot-dispatcher]   Dispatch complete (rig-native): bead=wa-b target=wa-worker slot=wa-worker-1 (ga-mfeip)",
    "[2026-12-06 11:20:00] [pilot-dispatcher] Dispatch complete: sling_bead=ga-s2 target=dog slot=dog-2 reuse=0 session_state=none",
    "[2026-12-06 11:21:00] [pilot-dispatcher] DRY_RUN=1 — WOULD DISPATCH (tier=bug lane=small rig_native=0):",
    "[2026-12-06 11:22:00] [pilot-dispatcher] ga-9: não é um despacho — Dispatch complete: citado no meio do texto",
    "continuação sem carimbo",
    "[2026-12-06 18:30:00] [pilot-dispatcher] Emitted dispatchable queue → /x/pilot-dispatchable.json (count=30, ttl=900s, wa-u5r1).",
    "[2026-12-06 18:50:00] [pilot-dispatcher] Emitted dispatchable queue → /x/pilot-dispatchable.json (count=10, ttl=900s, wa-u5r1).",
    "[2026-12-06 19:10:00] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 ===",
]


def J(ts, ev, **k):
    return json.dumps(dict(ts=ts, event=ev, **k), separators=(",", ":"))


def V(ts, bead, res, run, rig="gascity", dry="0", remerge="0"):
    return J(ts, "dispatcher_complete", bead=bead, result=res, gate_run=run, dry_run=dry, remerge=remerge, rig=rig)


GATE = [
    J("2026-12-03T12:00:00Z", "gate_lane", x=1),
    J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-a", marker="m1"),
    J("2026-12-06T13:10:00Z", "guard_queued", bead="ga-b", marker="m2"),
    V("2026-12-06T14:00:00Z", "ga-a", "FAIL", "r1"),
    V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r2"),
    V("2026-12-06T15:30:00Z", "ga-b", "PASS", "r3"),
    V("2026-12-06T15:30:00Z", "ga-b", "PASS", "r3"),  # o mesmo gate_run duas vezes: um veredito só
    V("2026-12-06T15:40:00Z", "ga-c", "PASS", "r4", dry="1"),
    V("2026-12-06T15:50:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5"),
    V("2026-12-06T21:00:00Z", "wa-z", "PASS", "r6", rig="whatsapp_automation", remerge="1"),
    '{"event":"dispatcher_complete", not json',
]
BEADS = {"hq": [{"id": "ga-a", "status": "closed", "closed_at": "2026-12-06T15:30:00Z"}, {"id": "ga-b", "status": "open"}],
         "wa": [{"id": "wa-z", "status": "open"}]}
BD = "b = json.load(open(%r))\na = sys.argv[1:]\nstore, ids = a[a.index('-C') + 1], a[a.index('--id') + 1].split(',')\nprint(json.dumps([r for r in b.get(store, []) if r['id'] in ids]))\n"
GCRIGS = "print(json.dumps({'rigs': [{'name': 'gascity', 'hq': True, 'path': %r}, {'name': 'whatsapp_automation', 'hq': False, 'path': %r}]}))\n"
SSH = "case \"$GC_SSH_HOST\" in mini16) printf 'a\\nb\\nc\\n';; mbp) ;; capbool) printf 'a\\n';; *) exit 3;; esac\n"
HOSTS = {"hosts": {"mini16": {"cap": 4}, "mbp": {"cap": 6, "presence_gate": True}, "caido": {"cap": 2}, "semcap": {}, "capbool": {"cap": True}}}


def W(path, txt, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(txt)
    if mode:
        os.chmod(path, mode)


class Mundo(unittest.TestCase):
    """Uma cidade falsa por teste: logs, JSONL, bd/gc falsos (Python) e o provider falso (sh)."""
    pilot, gate, beads, hosts = PILOT, GATE, BEADS, HOSTS

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = self.d = tmp.name
        self.city = c = d + "/city"
        if self.pilot is not None:
            W(c + "/.gc/logs/pilot-dispatcher.log", "\n".join(self.pilot) + "\n")
        if self.gate is not None:
            W(c + "/.gc/quality-gate.jsonl", "\n".join(self.gate) + "\n")
        W(c + "/.gc/session-ssh.json", json.dumps(self.hosts))
        W(c + "/scripts/gc-session-ssh", "#!/bin/sh\n" + SSH, 0o755)
        W(d + "/beads.json", json.dumps({c: self.beads["hq"], c + "/wa": self.beads["wa"]}))
        self.bd = self.fake("bd", BD % (d + "/beads.json"))
        self.gc = self.fake("gc", GCRIGS % (c, c + "/wa"))
        for nome, v in (("BD_BIN", self.bd), ("GC_BIN", self.gc)):
            p = mock.patch.object(M, nome, v)
            p.start()
            self.addCleanup(p.stop)

    def fake(self, nome, corpo):
        p = "%s/fake-%s" % (self.d, nome)
        W(p, "#!/usr/bin/env python3\nimport json, sys\n" + corpo, 0o755)
        return p

    def rel(self, dias=4, horas=3):
        return M.montar(self.city, T, dias, horas)

    def dia(self, rel, rot):
        return next(r for r in rel["dias"] if r["dia"] == rot)


class TestFontes(Mundo):
    def test_contagens_do_dia_com_as_tres_formas_de_despacho_e_o_que_fica_de_fora(self):
        h = self.dia(self.rel(), "2026-12-06")
        v = {k: h[k]["valor"] for k in ("mergeadas", "revisadas", "despachadas", "enviadas", "fila", "aprovacao_1a", "no_ar_2h")}
        # dry-run, SKIPPED, o gate_run repetido e a linha com «Dispatch complete» no meio do texto não contam; o remerge é mergeada mas não é revisada
        self.assertEqual(v, {"mergeadas": 3, "revisadas": 3, "despachadas": 3, "enviadas": 2, "fila": 20.0, "aprovacao_1a": 66.7, "no_ar_2h": 50.0})
        self.assertEqual((h["aprovacao_1a"]["n"], h["no_ar_2h"]["n"]), (3, 2))  # n<5: o % aparece mas sem status
        self.assertEqual((h["aprovacao_1a"]["status"], h["no_ar_2h"]["status"]), (None, None))

    def test_log_que_nao_cobre_a_janela_e_null_e_zero_medido_e_zero(self):
        rel = self.rel()
        d3, d4 = self.dia(rel, "2026-12-03"), self.dia(rel, "2026-12-04")
        self.assertIsNone(d3["mergeadas"]["valor"])
        self.assertIn("só cobre desde", d3["mergeadas"]["nota"])
        self.assertEqual(d4["mergeadas"]["valor"], 0)           # o gate cobre o 04/12 e não houve merge: 0 MEDIDO
        self.assertIsNone(d4["despachadas"]["valor"])           # o log do Pilot só começa às 08:00 locais do 04/12: não cobre o dia
        self.assertEqual(self.dia(rel, "2026-12-05")["despachadas"]["valor"], 1)
        self.assertEqual(rel["fontes"]["gate_jsonl"]["ilegiveis"], 1)  # a linha «not json» com a palavra-chave é contada, não omitida

    def test_horas_e_amostras_da_fila(self):
        horas = {r["hora"]: r for r in self.rel()["horas"]}
        self.assertEqual(horas["2026-12-06T18"]["fila"]["valor"], 20.0)
        self.assertIsNone(horas["2026-12-06T19"]["fila"]["valor"])
        self.assertIn("nenhuma amostra", horas["2026-12-06T19"]["fila"]["nota"])
        self.assertEqual(horas["2026-12-06T18"]["mergeadas"]["valor"], 1)   # o remerge das 21:00Z
        self.assertTrue(horas["2026-12-06T19"]["parcial"])

    def test_primeira_tentativa_e_o_primeiro_veredito_do_bead_no_arquivo_inteiro(self):
        self.assertEqual(M.primeiras(M.ler_gate(self.city + "/.gc/quality-gate.jsonl")), [(M._utc("2026-12-06T14:00:00Z"), "prim", False), (M._utc("2026-12-06T15:30:00Z"), "prim", True), (M._utc("2026-12-06T21:00:00Z"), "prim", True)])

    def test_retrato_no_passado_nao_conta_o_que_veio_depois_de_agora(self):
        rel = M.montar(self.city, M._utc("2026-12-06T16:00:00Z"), 2, 2)   # 13:00 locais: ga-a (12:00) e ga-b (12:30) já tinham passado; o remerge das 18:00 locais não
        h = rel["dias"][-1]
        self.assertEqual((h["mergeadas"]["valor"], h["enviadas"]["valor"], h["despachadas"]["valor"]), (2, 2, 3))
        self.assertEqual(rel["fontes"]["entregas"]["sem_leitura"], 0)

    def test_veredito_sem_bead_conta_em_ilegiveis(self):
        W(self.city + "/.gc/quality-gate.jsonl", V("2026-12-06T15:00:00Z", "", "PASS", "r9") + "\n")
        f = M.ler_gate(self.city + "/.gc/quality-gate.jsonl")
        self.assertEqual((len(f.ev), f.ilegiveis, M.primeiras(f)), (1, 1, []))


class TestSemFonte(Mundo):
    def test_arquivo_ausente_ilegivel_e_vazio(self):
        for ler in (M.ler_pilot, M.ler_gate):
            f = ler("/nonexistent/x.log")
            self.assertEqual((f.estado, f.ev, f.cobre(0)), ("ausente", [], False))
            with mock.patch("builtins.open", side_effect=PermissionError("negado")):
                self.assertEqual(ler(self.city + "/x").estado, "ilegivel")
            W(self.d + "/vazio", "")
            f = ler(self.d + "/vazio")
            self.assertEqual((f.estado, f.cobre(T)), ("ok", False))  # arquivo vazio não cobre janela nenhuma: null, nunca 0

    def test_carimbo_impossivel_conta_em_ilegiveis(self):
        W(self.d + "/p.log", "[2026-12-06 10:00:00] [pilot-dispatcher] Dispatch complete: a\n[2026-12-06 99:00:00] [pilot-dispatcher] Dispatch complete: b\n")
        f = M.ler_pilot(self.d + "/p.log")
        self.assertEqual((len(f.ev), f.ilegiveis), (1, 1))

    def test_cidade_sem_nada_sai_tudo_null_com_o_motivo(self):
        rel = M.montar(self.d + "/nao-existe", T, 2, 2)
        h = rel["dias"][-1]
        for k in ("mergeadas", "revisadas", "despachadas", "enviadas", "fila", "aprovacao_1a", "no_ar_2h"):
            self.assertIsNone(h[k]["valor"], k)
        self.assertIn("ausente", h["mergeadas"]["nota"])
        self.assertEqual((rel["fontes"]["pilot_log"]["estado"], rel["agora"]["vagas_pior_pct"]), ("ausente", None))


class TestStatus(unittest.TestCase):
    def test_taxa_vai_por_ritmo_e_a_janela_curta_nao_tem_status(self):
        meio, dia = 43200, 86400
        for v, st in ((80, "verde"), (79, "amarelo"), (56, "amarelo"), (55, "vermelho")):
            self.assertEqual(M.celula("mergeadas", v, meio, dia)["status"], st, v)   # esperado até as 12h = 80
        self.assertEqual(M.celula("mergeadas", 80, meio, dia)["esperado"], 80.0)
        self.assertIsNone(M.celula("mergeadas", 0, 8000, dia)["status"])             # 9% do dia decorrido (< 10%)
        self.assertEqual([M.celula("despachadas", v, 3600, 3600)["status"] for v in (9, 8, 5)], ["verde", "amarelo", "vermelho"])   # hora cheia: 200/24 = 8,3 esperado
        self.assertIsNone(M.celula("mergeadas", None, dia, dia)["status"])

    def test_pct_e_nivel(self):
        for v, st in ((80, "verde"), (72, "amarelo"), (71.9, "vermelho")):
            self.assertEqual(M.celula("aprovacao_1a", v, 1, 1, n=10)["status"], st, v)
        for v, st in ((20, "verde"), (14, "amarelo"), (13.9, "vermelho")):
            self.assertEqual(M.celula("fila", v, 1, 1)["status"], st, v)
        self.assertIsNone(M.celula("aprovacao_1a", 100, 1, 1, n=4)["status"])        # n<5


class TestEntrega(Mundo):
    def merges(self):
        h = 3600
        return {"ga-a": (T - 6 * h, "gascity"), "ga-b": (T - 4 * h, "gascity"), "wa-z": (T - 1 * h, "whatsapp_automation"), "ga-x": (T - 5 * h, "gascity"),
                "ga-c": (T - 8 * h, "gascity"), "ga-d": (T - 8 * h, "gascity"), "ga-e": (T - 8 * h, "gascity"), "xx-1": (T - 5 * h, "rig-que-nao-existe")}

    def test_no_prazo_atrasada_pendente_e_sem_leitura(self):
        hq = [{"id": "ga-a", "status": "closed", "closed_at": M.iso(T - 6 * 3600 + 1800)}, {"id": "ga-b", "status": "open"},
              {"id": "ga-c", "status": "closed", "closed_at": M.iso(T - 5 * 3600)}, {"id": "ga-d"}, {"id": "ga-e", "status": "closed"}]
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": [{"id": "wa-z", "status": "open"}]}))
        res, sem = M.ler_entrega(self.city, self.merges(), T)
        # ga-a fechada em 30 min · ga-b aberta há 4 h · ga-c fechada 3 h depois · wa-z aberta há 1 h (pendente) · ga-d veio sem status, ga-e fechada sem closed_at, ga-x o bd não devolveu, xx-1 é de um rig sem store
        self.assertEqual(res, {"ga-a": "no_prazo", "ga-b": "atrasada", "ga-c": "atrasada", "wa-z": "pendente"})
        self.assertEqual(sem, 4)

    def test_bd_que_falha_ou_responde_torto_deixa_o_rig_sem_leitura_nunca_no_prazo(self):
        for corpo in ("sys.exit(1)\n", "print('{not json')\n", "print(json.dumps({'error': 'no issues found'}))\n", "print('')\n", "print('5')\n"):
            with mock.patch.object(M, "BD_BIN", self.fake("bd2", corpo)):
                self.assertEqual(M.ler_entrega(self.city, self.merges(), T), ({}, 8), corpo)
        with mock.patch.object(M.subprocess, "run", side_effect=subprocess.TimeoutExpired("bd", 1)):
            self.assertEqual(M.ler_entrega(self.city, self.merges(), T), ({}, 8))

    def test_gc_rig_list_que_falha_ou_vem_torto_deixa_so_o_hq(self):
        for corpo in ("sys.exit(1)\n", "print('{not json')\n", "print(json.dumps({'rigs': [{'name': 'whatsapp_automation'}]}))\n", "print(json.dumps({'rigs': 'x'}))\n"):
            with mock.patch.object(M, "GC_BIN", self.fake("gc2", corpo)):
                res, _ = M.ler_entrega(self.city, {"ga-b": (T - 4 * 3600, "gascity"), "wa-z": (T - 4 * 3600, "whatsapp_automation")}, T)
            self.assertEqual(res, {"ga-b": "atrasada"}, corpo)

    def test_id_de_bead_com_lixo_nao_vai_para_o_argv_do_bd(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1"), V("2026-12-06T15:10:00Z", "--limit 1;x", "PASS", "r2")]) + "\n")
        log = self.d + "/bd-argv.log"
        with mock.patch.object(M, "BD_BIN", self.fake("bd3", "open(%r, 'a').write(' '.join(sys.argv) + '\\n')\nprint('[]')\n" % log)):
            rel = self.rel()
        with open(log, encoding="utf-8") as f:
            argv = f.read()
        self.assertIn("--id ga-a", argv)
        self.assertNotIn("limit 1;x", argv)
        self.assertEqual(rel["fontes"]["entregas"], {"estado": "nao_medido", "sem_leitura": 2})   # ga-a que o bd não devolveu + o id inválido: nenhum some sem rastro

    def test_entrega_parcial_avisa_na_celula_e_na_fonte(self):
        W(self.d + "/beads.json", json.dumps({self.city: BEADS["hq"], self.city + "/wa": []}))   # o store do WA não devolve o wa-z
        rel = self.rel()
        c = self.dia(rel, "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["nota"], rel["fontes"]["entregas"]), (50.0, "parcial: 1 de 3 merges sem leitura de entrega ficaram fora", {"estado": "parcial", "sem_leitura": 1}))

    def test_merges_sem_nenhuma_leitura_e_nao_medido_no_relatorio(self):
        with mock.patch.object(M, "BD_BIN", self.fake("bd2", "sys.exit(1)\n")):
            rel = self.rel()
        c = self.dia(rel, "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["nota"], rel["fontes"]["entregas"]["estado"]), (None, "bd/gc sem leitura das entregas", "nao_medido"))


class TestVagas(Mundo):
    def test_pct_por_host_cap_invalido_provider_que_falha_e_notebook_de_dia(self):
        v = M.ler_vagas(self.city, T)   # 19:14 locais: o notebook (presence_gate) só conta à noite
        self.assertEqual(v["mini16"], {"estado": "ok", "vivas": 3, "cap": 4, "pct": 75.0})
        self.assertEqual(v["mbp"]["estado"], "fora_da_janela")
        self.assertEqual(v["caido"]["estado"], "nao_medido")   # o provider saiu 3: nunca «0 vivas»
        self.assertEqual((v["semcap"]["estado"], v["capbool"]["estado"]), ("nao_medido", "nao_medido"))   # `true` não é um cap de 1

    def test_notebook_a_noite_vazio_e_zero_medido(self):
        v = M.ler_vagas(self.city, M._utc("2026-12-07T01:00:00Z"))   # 22:00 locais
        self.assertEqual(v["mbp"], {"estado": "ok", "vivas": 0, "cap": 6, "pct": 0.0})

    def test_config_ausente_torta_ou_sem_hosts(self):
        cfg = self.city + "/.gc/session-ssh.json"
        for txt, chaves in (("{not json", ["_config"]), ("[]", ["_config"]), ('{"hosts": []}', ["_config"]), ('{"hosts": null}', ["_config"]), ('{"hosts": {}}', []), ("{}", [])):
            W(cfg, txt)
            self.assertEqual(sorted(M.ler_vagas(self.city, T)), chaves, txt)
        os.remove(cfg)
        self.assertEqual(sorted(M.ler_vagas(self.city, T)), ["_config"])

    def test_provider_que_nao_roda_ou_estoura_o_prazo(self):
        for efeito in (OSError("sem exec"), subprocess.TimeoutExpired("gc-session-ssh", 1)):
            with mock.patch.object(M.subprocess, "run", side_effect=efeito):
                self.assertEqual(M.ler_vagas(self.city, T)["mini16"]["estado"], "nao_medido")

    def test_a_maquina_local_aparece_como_nao_medida_e_a_linha_diz_quantas(self):
        a = self.rel()["agora"]
        self.assertEqual((a["vagas_pior_pct"], a["vagas_status"], a["vagas_medidas"], a["vagas_total"]), (75.0, "amarelo", 1, 5))
        self.assertEqual(a["vagas"]["local"]["estado"], "nao_medido")


class TestCli(Mundo):
    def roda(self, *args, city=None):
        env = dict(os.environ, TZ="America/Sao_Paulo", BD_BIN=self.bd, GC_BIN=self.gc)
        return subprocess.run([sys.executable, "-I", SCRIPT, "--city", city or self.city, "--agora", AGORA, *args], env=env, capture_output=True, text=True)

    def test_linha_do_placar_e_json_do_relatorio(self):
        p = self.roda()
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout.count("\n"), 1)
        for pedaco in ("Funil 06/12 19:14", "merge 3/160 🔴", "desp 3/200", "gate 2/200", "rev 3/200", "1ª tentativa 66.7%/80% ⚪", "no ar≤2h 50%/95% ⚪", "fila 20/20 🟢", "vagas 75%/80% 🟡 (1 de 5 máquinas)"):
            self.assertIn(pedaco, p.stdout)
        rel = json.loads(self.roda("--json", "--dias", "2", "--horas", "5").stdout)
        self.assertEqual((len(rel["dias"]), len(rel["horas"]), rel["versao"], rel["metas"]["mergeadas"]), (2, 5, 1, 160))
        self.assertEqual(sorted(k for k in rel["dias"][-1] if isinstance(rel["dias"][-1][k], dict)), sorted(("mergeadas", "revisadas", "despachadas", "enviadas", "fila", "aprovacao_1a", "no_ar_2h")))

    def test_uso_errado_sai_2_e_cidade_sem_nada_sai_0_com_n_m(self):
        for args in (["--dias", "0"], ["--horas", "9999"], ["--agora", "ontem"]):
            self.assertEqual(self.roda(*args).returncode, 2, args)
        p = self.roda(city=self.d + "/nao-existe")
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout.count("n/m"), 8)

    def test_erro_interno_sai_3_sem_traceback(self):
        err = io.StringIO()
        with mock.patch.object(M, "montar", side_effect=RuntimeError("boom")), redirect_stderr(err):
            self.assertEqual(M.main(["--city", self.city]), 3)
        self.assertIn("erro interno: RuntimeError: boom", err.getvalue())
        self.assertNotIn("Traceback", err.getvalue())

    def test_a_sintaxe_vale_no_python_3_9_do_mini(self):
        with open(SCRIPT, encoding="utf-8") as f:
            ast.parse(f.read(), feature_version=(3, 9))
        self.assertTrue(os.stat(SCRIPT).st_mode & stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
