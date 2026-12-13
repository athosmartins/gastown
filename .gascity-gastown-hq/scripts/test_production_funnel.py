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
# ga-c, ga-f, ga-j, ga-k, ga-n e ga-r: beads sem rótulo nenhum (sem a chave `labels`) dos testes que contam mergeadas de verdade. Desde o ga-dnap4dj.2 a mergeada de bead que o bd não devolve é «rótulo ilegível» e fica FORA do valor de `mergeadas`;
# os testes que medem outra coisa (dedupe, remerge, 1ª tentativa) precisam que o rótulo se leia como «não é conserto raro»
BEADS = {"hq": [{"id": "ga-a", "status": "closed", "closed_at": "2026-12-06T15:30:00Z"}, {"id": "ga-b", "status": "open"}] + [{"id": "ga-" + x, "status": "open"} for x in "cfjknr"],
         "wa": [{"id": "wa-z", "status": "open"}]}
BD = "b = json.load(open(%r))\na = sys.argv[1:]\nstore, ids = a[a.index('-C') + 1], a[a.index('--id') + 1].split(',')\nprint(json.dumps([r for r in b.get(store, []) if r['id'] in ids]))\n"
GCRIGS = "print(json.dumps({'rigs': [{'name': 'gascity', 'hq': True, 'path': %r}, {'name': 'whatsapp_automation', 'hq': False, 'path': %r}]}))\n"
# mbp sai 0 sem imprimir nada: a forma que o gc-session-ssh de verdade dá ao notebook (`sleeps`) que não respondeu e não tem sessão nossa registrada (medido com o provider e um ssh que sai 255); caido sai ≠ 0, como o host comum que não responde
SSH = "case \"$GC_SSH_HOST\" in mini16) printf 'a\\nb\\nc\\n';; mbp) ;; capbool) printf 'a\\n';; *) exit 3;; esac\n"
HOSTS = {"hosts": {"mini16": {"cap": 4}, "mbp": {"cap": 6, "presence_gate": True, "sleeps": True}, "caido": {"cap": 2}, "semcap": {}, "capbool": {"cap": True}}}
NOITE_T = M._utc("2026-12-07T01:00:00Z")  # 22:00 locais. A hora NÃO decide mais se o MBP conta (a presença dele decide, ga-z7wcapj): os testes de vagas usam esta e a das 14 h para provar que o relógio não mexe no resultado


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
        self.prov(SSH)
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

    def prov(self, corpo):
        W(self.city + "/scripts/gc-session-ssh", "#!/bin/sh\n" + corpo, 0o755)

    def rel(self, dias=4, horas=3):
        return M.montar(self.city, T, dias, horas)

    def dia(self, rel, rot):
        return next(r for r in rel["dias"] if r["dia"] == rot)


class TestFontes(Mundo):
    def test_contagens_do_dia_com_as_tres_formas_de_despacho_e_o_que_fica_de_fora(self):
        h = self.dia(self.rel(), "2026-12-06")
        v = {k: h[k]["valor"] for k in ("mergeadas", "revisadas", "despachadas", "enviadas", "fila", "aprovacao_1a", "no_ar_2h")}
        # dry-run, SKIPPED, o gate_run repetido e a linha com «Dispatch complete» no meio do texto não contam; o remerge é mergeada mas não é revisada nem 1ª tentativa. revisadas conta BEADS (ga-a FAIL e depois PASS é uma bead e 1 reenvio, decisão do Athos 13/12, ga-qzosno7)
        self.assertEqual(v, {"mergeadas": 3, "revisadas": 2, "despachadas": 3, "enviadas": 2, "fila": 20.0, "aprovacao_1a": 50.0, "no_ar_2h": 50.0})
        self.assertEqual((h["aprovacao_1a"]["n"], h["no_ar_2h"]["n"]), (2, 2))  # n<5: o % aparece mas sem status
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
        # o remerge das 21:00Z (wa-z) não é tentativa: a repetição de uma rodada já aprovada, sem revisor
        self.assertEqual(M.primeiras(M.ler_gate(self.city + "/.gc/quality-gate.jsonl")), [(M._utc("2026-12-06T14:00:00Z"), "prim", False), (M._utc("2026-12-06T15:30:00Z"), "prim", True)])

    def test_retrato_no_passado_nao_conta_o_que_veio_depois_de_agora(self):
        rel = M.montar(self.city, M._utc("2026-12-06T16:00:00Z"), 2, 2)   # 13:00 locais: ga-a (12:00) e ga-b (12:30) já tinham passado; o remerge das 18:00 locais não
        h = rel["dias"][-1]
        self.assertEqual((h["mergeadas"]["valor"], h["enviadas"]["valor"], h["despachadas"]["valor"]), (2, 2, 3))
        self.assertEqual(rel["fontes"]["entregas"], {"estado": "ok", "merges": 2, "sem_leitura": 0})

    def test_bead_com_dois_pass_conta_duas_mergeadas_e_uma_entrega_e_a_sobra_aparece_em_repetidas(self):
        h = self.gate_com(V("2026-12-06T15:00:00Z", "ga-j", "PASS", "r1"), V("2026-12-06T16:00:00Z", "ga-j", "PASS", "r2"))
        e = self.rel()["fontes"]["entregas"]
        self.assertEqual((h["mergeadas"]["valor"], e["merges"], e["repetidas"]), (2, 1, 1))   # o 1 e o 6 não medem a mesma população: a diferença tem nome, não some

    def test_veredito_sem_bead_conta_em_ilegiveis(self):
        W(self.city + "/.gc/quality-gate.jsonl", V("2026-12-06T15:00:00Z", "", "PASS", "r9") + "\n")
        f = M.ler_gate(self.city + "/.gc/quality-gate.jsonl")
        self.assertEqual((len(f.ev), f.ilegiveis, M.primeiras(f)), (1, 1, []))

    def gate_com(self, *linhas):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join((GATE[0],) + linhas) + "\n")
        return self.dia(self.rel(), "2026-12-06")

    def test_o_mesmo_gate_run_com_resultado_diferente_conta_os_dois_e_o_igual_conta_um(self):
        # r1: FAIL 3x e depois PASS; r2: PASS e depois FAIL (gate_run que reaparece no log de verdade): o merge nunca some, a linha repetida não conta de novo
        h = self.gate_com(*[V("2026-12-06T14:00:00Z", "ga-j", "FAIL", "r1")] * 3, V("2026-12-06T15:00:00Z", "ga-j", "PASS", "r1"),
                          V("2026-12-06T15:10:00Z", "ga-k", "PASS", "r2"), V("2026-12-06T15:20:00Z", "ga-k", "FAIL", "r2"))
        # 4 vereditos de 2 beads: revisadas conta as 2 beads e os outros 2 vão em `reenvios` (ga-qzosno7); a linha repetida (r1 FAIL 3x) segue valendo um veredito só
        self.assertEqual((h["mergeadas"]["valor"], h["revisadas"]["valor"], h["revisadas"]["reenvios"]), (2, 2, 2))

    def test_linha_de_veredito_torta_nao_derruba_o_relatorio_e_nao_some_da_conta(self):
        tortas = (J("2026-12-06T15:00:00Z", "dispatcher_complete", bead=["x"], result="PASS", gate_run="r1", dry_run="0", remerge="0", rig="gascity"),
                  J("2026-12-06T15:10:00Z", "dispatcher_complete", bead="ga-a", result="PASS", gate_run=["r"], dry_run="0", remerge="0", rig="gascity"),
                  J("2026-12-06T15:20:00Z", "dispatcher_complete", result="PASS", dry_run="0", remerge="0", rig="gascity"))
        h, rel = self.gate_com(*tortas), self.rel()
        # as três contam como merge (as duas sem gate_run legível nunca se deduplicam entre si); as três aparecem em `ilegiveis`; as duas sem id de bead valem `sem_leitura` no indicador 6
        # e (ga-dnap4dj.2) `rotulo_ilegivel` no indicador 1: sem id de bead não há rótulo para ler, então ficam FORA do valor (1 = a ga-a) e nunca viram «não é raro»; 1 + 0 + 2 = as 3 PASS, nenhuma some
        self.assertEqual((h["mergeadas"]["valor"], h["mergeadas"]["raros"], h["mergeadas"]["rotulo_ilegivel"]), (1, 0, 2))
        self.assertEqual((rel["fontes"]["gate_jsonl"]["ilegiveis"], rel["fontes"]["entregas"]["sem_leitura"]), (3, 2))

    def test_revisada_e_a_rodada_com_revisor_e_a_1a_tentativa_nao_e_remerge(self):
        rapida = J("2026-12-06T15:00:00Z", "dispatcher_complete", bead="ga-f", result="PASS", gate_run="r1", dry_run="0", remerge="0", rig="gascity", reviewers=0, lane="fast")
        normal = J("2026-12-06T15:10:00Z", "dispatcher_complete", bead="ga-n", result="FAIL", gate_run="r2", dry_run="0", remerge="0", rig="gascity", reviewers=2)
        remerges = [J("2026-12-06T15:%d:00Z" % m, "dispatcher_complete", bead=b, result="PASS", gate_run="r%d" % m, dry_run="0", remerge="1", rig="gascity", reviewers=0) for m, b in ((20, "ga-n"), (30, "ga-r"))]
        h = self.gate_com(rapida, normal, *remerges)
        # a faixa rápida e o remerge são merge sem revisor: mergeadas conta, revisadas não; a faixa rápida é 1ª tentativa; o remerge não é tentativa (ga-r só tem esse veredito)
        self.assertEqual((h["mergeadas"]["valor"], h["revisadas"]["valor"], h["aprovacao_1a"]["n"], h["aprovacao_1a"]["valor"]), (3, 1, 2, 50.0))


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
        self.assertEqual(M.celula("mergeadas", 80, 8640, dia)["status"], "verde")    # exatamente 10%: já tem status
        self.assertEqual([M.celula("despachadas", v, 3600, 3600)["status"] for v in (9, 8, 5)], ["verde", "amarelo", "vermelho"])   # hora cheia: 200/24 = 8,3 esperado
        self.assertIsNone(M.celula("mergeadas", None, dia, dia)["status"])

    def test_entrega_com_mais_de_10_por_cento_sem_leitura_perde_o_status_e_diz_quantas(self):
        c = M.celula("no_ar_2h", 60, 1, 1, n=10, sem=(1, 10))   # 10% sem leitura: ainda tem status
        self.assertEqual((c["status"], c["merges"], c["sem_leitura"]), ("vermelho", 10, 1))
        c = M.celula("no_ar_2h", 60, 1, 1, n=10, sem=(2, 10))   # 20%: o valor fica, o status não
        self.assertEqual((c["valor"], c["status"], c["merges"], c["sem_leitura"]), (60, None, 10, 2))
        c = M.celula("no_ar_2h", 99, 1, 1, n=10, sem=(0, 10))   # tudo lido: 0 medido
        self.assertEqual((c["status"], c["sem_leitura"]), ("verde", 0))
        self.assertNotIn("sem_leitura", M.celula("mergeadas", 1, 1, 1))   # a cobertura é só da população lida por partes

    def test_pct_e_nivel(self):
        for v, st in ((80, "verde"), (72, "amarelo"), (71.9, "vermelho")):
            self.assertEqual(M.celula("aprovacao_1a", v, 1, 1, n=10)["status"], st, v)
        for v, st in ((20, "verde"), (14, "amarelo"), (13.9, "vermelho")):
            self.assertEqual(M.celula("fila", v, 1, 1)["status"], st, v)
        self.assertIsNone(M.celula("aprovacao_1a", 100, 1, 1, n=4)["status"])        # n<5
        self.assertEqual(M.celula("aprovacao_1a", 100, 1, 1, n=5)["status"], "verde")   # n=5 já tem status


class TestEntrega(Mundo):
    def merges(self):
        h = 3600
        return {"ga-a": (T - 6 * h, "gascity"), "ga-b": (T - 4 * h, "gascity"), "wa-z": (T - 1 * h, "whatsapp_automation"), "ga-x": (T - 5 * h, "gascity"),
                "ga-c": (T - 8 * h, "gascity"), "ga-d": (T - 8 * h, "gascity"), "ga-e": (T - 8 * h, "gascity"), "xx-1": (T - 5 * h, "rig-que-nao-existe")}

    def test_no_prazo_atrasada_pendente_e_sem_leitura(self):
        hq = [{"id": "ga-a", "status": "closed", "closed_at": M.iso(T - 6 * 3600 + 1800)}, {"id": "ga-b", "status": "open"},
              {"id": "ga-c", "status": "closed", "closed_at": M.iso(T - 5 * 3600)}, {"id": "ga-d"}, {"id": "ga-e", "status": "closed"}]
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": [{"id": "wa-z", "status": "open"}]}))
        res, nota = M.ler_entrega(self.city, self.merges(), T)
        # ga-a fechada em 30 min · ga-b aberta há 4 h · ga-c fechada 3 h depois · wa-z aberta há 1 h (pendente) · ga-d veio sem status, ga-e fechada sem closed_at, ga-x o bd não devolveu, xx-1 é de um rig sem store
        self.assertEqual(res, {"ga-a": "no_prazo", "ga-b": "atrasada", "ga-c": "atrasada", "wa-z": "pendente"})
        self.assertEqual((len(self.merges()) - len(res), nota), (4, None))   # o gc respondeu: nenhuma nota

    def test_a_fronteira_de_2_h_e_inclusiva_na_fechada_e_na_aberta(self):
        h = 3600
        merges = {"ga-1": (T - 8 * h, "gascity"), "ga-2": (T - 8 * h, "gascity"), "ga-3": (T - 2 * h, "gascity"), "ga-4": (T - 2 * h + 1, "gascity")}
        hq = [{"id": "ga-1", "status": "closed", "closed_at": M.iso(T - 6 * h)}, {"id": "ga-2", "status": "closed", "closed_at": M.iso(T - 6 * h + 1)}, {"id": "ga-3", "status": "open"}, {"id": "ga-4", "status": "open"}]
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": []}))
        # fechada em exatamente 2 h = no prazo, 1 s depois = atrasada; aberta há exatamente 2 h = atrasada, 1 s a menos = ainda pendente
        self.assertEqual(M.ler_entrega(self.city, merges, T)[0], {"ga-1": "no_prazo", "ga-2": "atrasada", "ga-3": "atrasada", "ga-4": "pendente"})

    def test_bd_que_falha_ou_responde_torto_deixa_o_rig_sem_leitura_nunca_no_prazo(self):
        corpo_bom_e_rc_1 = "print(json.dumps([{'id': 'ga-a', 'status': 'closed', 'closed_at': %r}]))\nsys.exit(1)\n" % M.iso(T - 6 * 3600 + 1800)   # a resposta que valeria «no prazo», mas o bd saiu 1
        for corpo in ("sys.exit(1)\n", "print('{not json')\n", "print(json.dumps({'error': 'no issues found'}))\n", "print('')\n", "print('5')\n", corpo_bom_e_rc_1):
            with mock.patch.object(M, "BD_BIN", self.fake("bd2", corpo)):
                self.assertEqual(M.ler_entrega(self.city, self.merges(), T), ({}, None), corpo)
        with mock.patch.object(M.subprocess, "run", side_effect=subprocess.TimeoutExpired("bd", 1)):
            res, nota = M.ler_entrega(self.city, self.merges(), T)
        self.assertEqual(res, {})
        self.assertIn("gc rig list sem resposta válida (rc None)", nota)   # o prazo estourado do gc não some: a nota diz o porquê

    def test_gc_rig_list_que_falha_ou_vem_torto_deixa_so_o_hq_e_diz_por_que(self):
        for corpo, rc in (("sys.exit(1)\n", 1), ("print('{not json')\n", 0), ("print(json.dumps({'rigs': [{'name': 'whatsapp_automation'}]}))\n", 0), ("print(json.dumps({'rigs': 'x'}))\n", 0)):
            with mock.patch.object(M, "GC_BIN", self.fake("gc2", corpo)):
                res, nota = M.ler_entrega(self.city, {"ga-b": (T - 4 * 3600, "gascity"), "wa-z": (T - 4 * 3600, "whatsapp_automation")}, T)
            self.assertEqual(res, {"ga-b": "atrasada"}, corpo)
            self.assertIn("gc rig list sem resposta válida (rc %d)" % rc, nota, corpo)

    def test_gc_rig_list_tem_prazo_acima_dos_21_a_46_s_que_ele_leva_ao_vivo(self):
        with mock.patch.object(M, "run", return_value=(0, "{}")) as run:
            M.ler_entrega(self.city, {"ga-b": (T - 4 * 3600, "gascity")}, T)
        self.assertEqual(run.call_args_list[0].args[0][1:], ["--city", self.city, "rig", "list", "--json"])   # a 1ª chamada é o gc
        self.assertGreaterEqual(run.call_args_list[0].args[1], 90)

    def test_id_de_bead_com_lixo_nao_vai_para_o_argv_do_bd(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1"), V("2026-12-06T15:10:00Z", "--limit 1;x", "PASS", "r2")]) + "\n")
        log = self.d + "/bd-argv.log"
        with mock.patch.object(M, "BD_BIN", self.fake("bd3", "open(%r, 'a').write(' '.join(sys.argv) + '\\n')\nprint('[]')\n" % log)):
            rel = self.rel()
        with open(log, encoding="utf-8") as f:
            argv = f.read()
        self.assertIn("--id ga-a", argv)
        self.assertNotIn("limit 1;x", argv)
        self.assertEqual(rel["fontes"]["entregas"], {"estado": "nao_medido", "merges": 2, "sem_leitura": 2})   # ga-a que o bd não devolveu + o id inválido: nenhum some sem rastro

    def test_entrega_parcial_avisa_na_celula_e_na_fonte(self):
        W(self.d + "/beads.json", json.dumps({self.city: BEADS["hq"], self.city + "/wa": []}))   # o store do WA não devolve o wa-z
        rel = self.rel()
        c = self.dia(rel, "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["nota"], c["merges"], c["sem_leitura"]), (50.0, "entregas lidas 2 de 3 merges da janela", 3, 1))
        self.assertEqual(rel["fontes"]["entregas"], {"estado": "parcial", "merges": 3, "sem_leitura": 1})

    def test_merges_sem_nenhuma_leitura_e_nao_medido_no_relatorio(self):
        with mock.patch.object(M, "BD_BIN", self.fake("bd2", "sys.exit(1)\n")):
            rel = self.rel()
        c = self.dia(rel, "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["nota"], rel["fontes"]["entregas"]["estado"]), (None, "entregas lidas 0 de 3 merges da janela", "nao_medido"))

    def test_gc_fora_do_ar_aparece_na_fonte_e_a_entrega_do_wa_fica_sem_leitura(self):
        with mock.patch.object(M, "GC_BIN", self.fake("gc2", "sys.exit(1)\n")):
            e = self.rel()["fontes"]["entregas"]
        self.assertEqual((e["estado"], e["merges"], e["sem_leitura"]), ("parcial", 3, 1))   # ga-a e ga-b são do HQ e foram lidos; wa-z não
        self.assertIn("gc rig list sem resposta válida (rc 1)", e["nota"])

    def test_placar_diz_quantas_entregas_foram_lidas_quando_so_parte_foi(self):
        sem_aviso = M.linha_placar(self.rel())   # tudo lido: nada a avisar (o caso sem aviso 1º: o positivo só vale se este passa)
        self.assertIn("no ar≤2h 50%/95% ⚪ · fila", sem_aviso)
        self.assertNotIn("entregas lidas", sem_aviso)
        W(self.d + "/beads.json", json.dumps({self.city: BEADS["hq"], self.city + "/wa": []}))   # o store do WA não devolve o wa-z
        self.assertIn("no ar≤2h 50%/95% ⚪ (entregas lidas 2 de 3) · fila", M.linha_placar(self.rel()))
        with mock.patch.object(M, "GC_BIN", self.fake("gc2", "sys.exit(1)\n")):   # gc fora: só o HQ lido
            self.assertIn("(entregas lidas 2 de 3)", M.linha_placar(self.rel()))
        with mock.patch.object(M, "BD_BIN", self.fake("bd2", "sys.exit(1)\n")):   # nada lido: n/m, e a linha diz 0 de 3
            self.assertIn("no ar≤2h n/m/95% ⚪ (entregas lidas 0 de 3)", M.linha_placar(self.rel()))

    def test_gc_fora_e_a_maioria_das_merges_em_rig_nao_lido_o_valor_sai_sem_cor(self):
        gate = [GATE[0]] + [V("2026-12-06T15:%02d:00Z" % m, "ga-h%d" % m, "PASS", "h%d" % m) for m in range(6)] + [V("2026-12-06T16:%02d:00Z" % m, "wa-w%d" % m, "PASS", "w%d" % m, rig="whatsapp_automation") for m in range(20)]
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join(gate) + "\n")
        hq = [{"id": "ga-h%d" % m, "status": "closed", "closed_at": "2026-12-06T15:%02d:30Z" % m} for m in range(6)]
        wa = [{"id": "wa-w%d" % m, "status": "closed", "closed_at": "2026-12-06T16:%02d:30Z" % m} for m in range(20)]
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": wa}))
        c = self.dia(self.rel(), "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["status"], c["merges"], c["sem_leitura"]), (100.0, "verde", 26, 0))   # gc respondendo: as 26 lidas, todas no prazo
        with mock.patch.object(M, "GC_BIN", self.fake("gc2", "sys.exit(1)\n")):
            rel = self.rel()
        c = self.dia(rel, "2026-12-06")["no_ar_2h"]
        self.assertEqual((c["valor"], c["n"], c["status"], c["merges"], c["sem_leitura"]), (100.0, 6, None, 26, 20))   # 6 lidas no prazo e 20 sem leitura: o valor sai, a cor não
        self.assertIn("no ar≤2h 100%/95% ⚪ (entregas lidas 6 de 26)", M.linha_placar(rel))


class TestVagas(Mundo):
    def test_pct_por_host_cap_invalido_provider_que_falha_e_notebook_sem_veredito(self):
        v = M.ler_vagas(self.city, T)   # 19:14 locais; o provider falso não responde `gate`, então o notebook (presence_gate) fica sem veredito de presença (o relógio não decide mais)
        self.assertEqual(v["mini16"], {"estado": "ok", "vivas": 3, "cap": 4, "pct": 75.0})
        self.assertEqual(v["mbp"]["estado"], "nao_medido")
        self.assertEqual(v["caido"]["estado"], "nao_medido")   # o provider saiu 3: nunca «0 vivas»
        self.assertIn("rc 3", v["caido"]["nota"])              # e o motivo vai na nota
        self.assertEqual((v["semcap"]["estado"], v["capbool"]["estado"]), ("nao_medido", "nao_medido"))   # `true` não é um cap de 1

    def test_notebook_sem_veredito_de_presenca_nao_e_medido_porque_vazio_nao_distingue_ligado_de_fora_do_ar(self):
        for quando in (T, NOITE_T):   # a hora não muda nada
            v = M.ler_vagas(self.city, quando)["mbp"]   # SSH falso: o mbp sai 0 sem nada (nem lista, nem veredito), igual ao notebook que não respondeu
            self.assertEqual((v["estado"], v["cap"]), ("nao_medido", 6))
            self.assertIn("não li o veredito de presença", v["nota"])
            self.assertNotIn("pct", v)   # nunca «0%»

    def test_lista_vazia_de_host_que_dorme_sem_veredito_de_presenca_segue_ambigua_e_o_notebook_com_veredito_e_medido(self):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": {"mbp": {"cap": 4, "presence_gate": True, "sleeps": True}, "so_gate": {"cap": 4, "presence_gate": True}, "srv": {"cap": 4}, "dorme": {"cap": 4, "sleeps": True}}}))
        self.prov("case \"$1\" in gate) printf '{\"ok\": true, \"reason\": \"host com folga\"}\\n';; *) printf '\\n  \\n';; esac\n")   # os quatro respondem 0 e só linhas em branco: nenhuma sessão; o veredito de abertura diz «livre» (wa-6dc94z)
        v = M.ler_vagas(self.city, NOITE_T)
        # `dorme` (sleeps sem presence_gate: a config que o provider recusa) não tem veredito de presença: o provider cala o que não responde, então a lista vazia dele segue ambígua
        self.assertEqual(v["dorme"]["estado"], "nao_medido")
        # o notebook de verdade (presence_gate) tem o veredito, que prova o MBP de pé: vazio é ociosidade real, 0 medido (ga-z7wcapj); sem `sleeps` o provider dá erro (≠ 0) no host que não responde, então vazio com rc 0 também é host de pé
        self.assertEqual((v["mbp"], v["so_gate"], v["srv"]), ({"estado": "ok", "vivas": 0, "cap": 4, "pct": 0.0},) * 3)
        self.prov("case \"$1\" in gate) printf '{\"ok\": true, \"reason\": \"host com folga\"}\\n';; *) printf 'a\\n\\n  \\nb\\n';; esac\n")   # o mesmo notebook com 2 sessões (e linhas em branco no meio)
        self.assertEqual(M.ler_vagas(self.city, NOITE_T)["mbp"], {"estado": "ok", "vivas": 2, "cap": 4, "pct": 50.0})

    def cfg_hosts(self, hosts):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": hosts}))

    def test_host_fechado_pelo_freio_e_fechada_com_o_motivo_e_fica_fora_das_medidas(self):
        # wa-6dc94z: o mini16 do 10/12 (0 de 3 vermelho com o disco abaixo do piso); o host com sessão viva é medido sem perguntar ao freio (o gate o recusaria)
        self.cfg_hosts({"srv": {"cap": 4}, "fechado": {"cap": 3}})
        self.prov("case \"$1\" in list-running) case \"$GC_SSH_HOST\" in srv) printf 'a\\nb\\n';; esac;; gate) printf '{\"ok\": false, \"reason\": \"disco livre 13 GB\\\\n   abaixo do piso de 15 GB\"}\\n'; exit 1;; esac\n")
        v = M.ler_vagas(self.city, T)
        self.assertEqual(v["srv"], {"estado": "ok", "vivas": 2, "cap": 4, "pct": 50.0})
        self.assertEqual((v["fechado"]["estado"], v["fechado"]["cap"]), ("fechada", 3))
        self.assertNotIn("pct", v["fechado"])
        self.assertEqual(v["fechado"]["nota"], "0 sessões e fechado para sessão nova (disco livre 13 GB abaixo do piso de 15 GB): o 0 de 3 não é ocupação")   # motivo numa linha só
        rel = M.montar(self.city, T, 1, 1)
        a = rel["agora"]
        self.assertEqual((a["vagas_pior_pct"], a["vagas_status"], a["vagas_medidas"], a["vagas_total"]), (50.0, "vermelho", 1, 3))   # o fechado conta no total e não nas medidas: a linha diz «1 de 3»
        self.assertIn("vagas 50%/80% 🔴 (1 de 3 máquinas)", M.linha_placar(rel))

    def test_motivo_do_freio_vai_cortado_a_160_caracteres(self):
        self.cfg_hosts({"fechado": {"cap": 3}})
        self.prov("case \"$1\" in gate) printf '{\"ok\": false, \"reason\": \"%s\"}\\n' \"$(printf 'x%.0s' $(seq 1 400))\"; exit 1;; esac\n")
        self.assertIn("(" + "x" * 160 + ")", M.ler_vagas(self.city, T)["fechado"]["nota"])
        self.assertNotIn("x" * 161, M.ler_vagas(self.city, T)["fechado"]["nota"])

    def test_veredito_do_freio_contraditorio_ou_que_nao_roda_e_nao_medido_e_o_motivo_vai_na_nota(self):
        self.cfg_hosts({"srv": {"cap": 4}})
        for corpo in ("printf '{\"ok\": true}\\n'; exit 1", "printf '{\"ok\": false}\\n'; exit 0", "printf '{\"ok\": \"sim\"}\\n'; exit 0", "printf '{\"ok\": 1}\\n'; exit 0", "printf '{\"ok\": 0}\\n'; exit 1",
                      "printf '[true]\\n'; exit 0", "printf '{\"ok\": true}\\n'; exit 2", "printf '{\"ok\": false}\\n'; exit 2", "printf '{\"ok\": false}\\n'; exit 99", "exit 0"):   # exit 2 = «não consultei»: nem um `ok: false` com ele vale «fechado»
            self.prov("case \"$1\" in gate) " + corpo + ";; esac\n")
            v = M.ler_vagas(self.city, T)["srv"]
            self.assertEqual((v["estado"], v["cap"]), ("nao_medido", 4), corpo)
            self.assertNotIn("pct", v, corpo)
            self.assertIn("não li o veredito de abertura do host (gate sem veredito legível (rc", v["nota"], corpo)
        with mock.patch.object(M, "run", side_effect=[(0, ""), (None, "")]):   # o `gate` não rodou ou estourou o prazo
            self.assertEqual(M.ler_vagas(self.city, T)["srv"]["estado"], "nao_medido")

    def test_json_do_freio_corrompido_ou_truncado_e_veredito_nao_lido_e_nao_decide_nem_aberto_nem_fechado(self):
        # production-funnel.py, `ler_freio`: o `gate` respondeu, mas o JSON veio corrompido/truncado: com exit 0 ou 1 o corpo não prova nada, e nem o exit nem o texto viram «aberto» ou «fechado»
        for rc in (0, 1):
            for corpo in ('{"ok": true, "reason": "json corrupt', '{{{ not json', "garbage", '{"ok": fals'):
                with mock.patch.object(M, "run", return_value=(rc, corpo)):
                    self.assertEqual(M.ler_freio(self.city, "srv"), (None, "gate sem veredito legível (rc %d)" % rc), (rc, corpo))
        self.cfg_hosts({"srv": {"cap": 4}})
        with mock.patch.object(M, "run", side_effect=[(0, ""), (0, '{"ok": true, "reason": "json corrupt')]):   # 0 sessões vivas e o veredito truncado: não se sabe se está ocioso
            v = M.ler_vagas(self.city, T)["srv"]
        self.assertEqual((v["estado"], v["cap"]), ("nao_medido", 4))
        self.assertNotIn("pct", v)

    def test_o_freio_so_e_perguntado_quando_nao_ha_sessao_viva(self):
        self.cfg_hosts({"srv": {"cap": 4}})
        with mock.patch.object(M, "run", return_value=(0, "a\n")) as r:
            self.assertEqual(M.ler_vagas(self.city, T)["srv"]["vivas"], 1)
        self.assertEqual([c.args[0][1] for c in r.call_args_list], ["list-running"])   # nem um `gate`: host com sessão viva tem ocupação real, aberto ou fechado

    def test_as_fronteiras_antigas_das_20_e_das_8_h_nao_mudam_nada_a_presenca_decide(self):
        # 19:59 · 20:00 · 07:59 · 08:00 locais (UTC-3): as fronteiras do relógio antigo (ga-z7wcapj). Com o MESMO veredito de presença, o resultado é o mesmo nas quatro
        self.prov("case \"$1\" in gate) printf '{\"ok\": true, \"reason\": \"Athos fora e MBP saudável\"}\\n';; *) printf 'a\\nb\\n';; esac\n")
        r = [M.ler_vagas(self.city, M._utc(x))["mbp"] for x in ("2026-12-06T22:59:00Z", "2026-12-06T23:00:00Z", "2026-12-07T10:59:00Z", "2026-12-07T11:00:00Z")]
        self.assertEqual(r, [{"estado": "ok", "vivas": 2, "cap": 6, "pct": 33.3}] * 4)

    def test_o_placar_nao_puxa_o_pior_para_zero_por_notebook_que_nao_se_sabe_se_esta_ligado(self):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": {"mbp": {"cap": 4, "presence_gate": True, "sleeps": True}, "srv": {"cap": 4}, "srv2": {"cap": 4}}}))
        self.prov("case \"$GC_SSH_HOST\" in srv) printf 'a\\nb\\nc\\n';; srv2) printf 'a\\nb\\n';; esac\n")
        rel = M.montar(self.city, NOITE_T, 1, 1)
        a = rel["agora"]
        self.assertEqual((a["vagas_pior_pct"], a["vagas_status"], a["vagas_medidas"], a["vagas_total"]), (50.0, "vermelho", 2, 4))   # srv 75% e srv2 50%: vale o menor; o mbp e o local não foram medidos
        self.assertIn("vagas 50%/80% 🔴 (2 de 4 máquinas)", M.linha_placar(rel))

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
        # medida só o mini16; contam no total, sem medida, o mbp (o provider falso não traz o veredito de presença: não sei se o Athos está nele), o caido, o semcap, o capbool e a máquina local
        self.assertEqual((a["vagas_pior_pct"], a["vagas_status"], a["vagas_medidas"], a["vagas_total"]), (75.0, "amarelo", 1, 6))
        self.assertEqual(a["vagas"]["local"]["estado"], "nao_medido")


class TestCli(Mundo):
    def roda(self, *args, city=None):
        env = dict(os.environ, TZ="America/Sao_Paulo", BD_BIN=self.bd, GC_BIN=self.gc)
        return subprocess.run([sys.executable, "-I", SCRIPT, "--city", city or self.city, "--agora", AGORA, *args], env=env, capture_output=True, text=True)

    def test_linha_do_placar_e_json_do_relatorio(self):
        p = self.roda()
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout.count("\n"), 1)
        for pedaco in ("Funil 06/12 19:14", "merge 3/160 🔴", "desp 3/200", "gate 2/200", "rev 2/200", "1ª tentativa 50%/80% ⚪", "no ar≤2h 50%/95% ⚪", "fila 20/20 🟢", "vagas 75%/80% 🟡 (1 de 6 máquinas)"):
            self.assertIn(pedaco, p.stdout)
        self.assertNotIn("entregas lidas", p.stdout)
        rel = json.loads(self.roda("--json", "--dias", "2", "--horas", "5").stdout)
        self.assertEqual((rel["dias"][-1]["no_ar_2h"]["merges"], rel["dias"][-1]["no_ar_2h"]["sem_leitura"]), (3, 0))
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
