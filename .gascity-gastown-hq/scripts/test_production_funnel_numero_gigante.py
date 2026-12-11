"""wa-v24hdn (raro do gate de wa-l2qcy7.1): um número que não cabe em float, escrito à mão num arquivo que o funil lê, derrubava o relatório inteiro.

O inteiro de Python não tem teto e o float tem (~1,8e308): `math.isfinite(10**400)` levanta OverflowError («int too large to convert to float»). Um `ts` assim numa linha do
host-resources.jsonl subia até o `main` e o funil saía com 3 («erro interno») em vez de contar a linha em `ilegiveis`. O revisor citou o `ts`; a CLASSE são as três leituras abaixo, todas medidas
no código de hoje:
  · o `ts` do host-resources.jsonl (OverflowError em `math.isfinite`);
  · o `count=` da fila no log do pilot (400 dígitos: OverflowError na média da fila; 4400: ValueError do limite de 4300 dígitos do `int()`);
  · o `cap` do host no session-ssh.json (OverflowError em `100.0 * vivas / cap`).
O contrato é o de sempre: o que não se consegue ler é `ilegiveis` / «host sem cap válido», nunca um crash e nunca um número inventado.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_numero_gigante.py`. Casos extras vão em OUTRO arquivo.
"""
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import AGORA, M, SCRIPT, Mundo, T, W  # noqa: E402

GIGANTE = 10 ** 400   # 401 dígitos: maior que o maior float, e abaixo do limite de 4300 dígitos que o `int()` aceita ler de texto
BOA = {"v": 1, "ts": M._utc("2026-12-06T10:00:00Z"), "hosts": {"mini64": {"cpu": 10.0, "ram": 50.0}}}   # uma amostra do dia, boa


def linha_recursos(ts):
    # o `ts` é escrito à mão: o inteiro gigante vai CRU no JSON (é JSON válido), não como float
    return '{"v":1,"ts":%d,"hosts":{"mini64":{"cpu":99.0,"ram":99.0}}}' % ts


class TestTsGiganteNaoDerrubaOFunil(Mundo):
    def escreve(self, *linhas):
        W(self.city + "/.gc/host-resources.jsonl", "\n".join(linhas) + "\n")

    def test_ts_inteiro_gigante_e_ilegivel_e_o_resto_do_arquivo_segue(self):
        for ts in (GIGANTE, -GIGANTE):   # o positivo e o negativo estouram igual
            self.escreve(linha_recursos(ts), json.dumps(BOA))
            r = M.ler_recursos(self.city, T)
            self.assertEqual((r["estado"], r["ilegiveis"]), ("ok", 1), "ts %s" % ("positivo" if ts > 0 else "negativo"))
            m = r["hosts"]["mini64"]
            self.assertEqual((m["amostras"], m["cpu"]["media"]), (1, 10.0))   # os 99 % da linha torta nunca entram na média

    def test_o_relatorio_inteiro_sai_e_diz_quantas_linhas_nao_leu(self):
        self.escreve(linha_recursos(GIGANTE), json.dumps(BOA))
        rel = self.rel()
        self.assertEqual(rel["fontes"]["recursos"]["ilegiveis"], 1)

    def test_pela_linha_de_comando_sai_0_e_nao_3(self):
        self.escreve(linha_recursos(GIGANTE), json.dumps(BOA))
        env = dict(os.environ, TZ="America/Sao_Paulo", BD_BIN=self.bd, GC_BIN=self.gc)
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--city", self.city, "--agora", AGORA, "--json"], env=env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr[-300:])
        self.assertEqual(json.loads(p.stdout)["fontes"]["recursos"]["ilegiveis"], 1)


class TestCountGiganteNoLogDoPilot(Mundo):
    pilot = None   # cada teste escreve o seu log

    def log(self, count):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join([
            "[2026-12-04 08:00:00] [pilot-dispatcher] === Pilot sweep start ===",   # o log começa antes do dia: cobre a janela inteira
            "[2026-12-06 10:00:00] [pilot-dispatcher] Emitted dispatchable queue (ga-a,ga-b) (count=7, tier=x)",
            "[2026-12-06 10:05:00] [pilot-dispatcher] Emitted dispatchable queue (ga-a,ga-b) (count=%s, tier=x)" % count,
        ]) + "\n")
        return os.path.join(self.city, ".gc", "logs", "pilot-dispatcher.log")

    def test_count_que_nao_e_tamanho_de_fila_e_ilegivel_e_a_outra_linha_segue(self):
        for digitos in (10, 400, 4400):   # 400 estoura na média (float); 4400 passa do limite do int(); 10 já não é fila de ninguém
            f = M.ler_pilot(self.log("9" * digitos))
            self.assertEqual((f.estado, f.ilegiveis), ("ok", 1), "%d dígitos" % digitos)
            self.assertEqual([(k, n) for _, k, n in f.ev], [("fila", 7)], "%d dígitos" % digitos)   # só a linha boa vira amostra da fila

    def test_o_relatorio_inteiro_sai_com_o_count_gigante_no_log(self):
        self.log("9" * 400)
        rel = self.rel()
        self.assertEqual(rel["fontes"]["pilot_log"]["ilegiveis"], 1)
        self.assertEqual(self.dia(rel, "2026-12-06")["fila"]["valor"], 7.0)   # a média é só da amostra que se leu


class TestCapGiganteNaConfigDosHosts(Mundo):
    def cfg(self, cap):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": {"srv": {"cap": cap}}}))

    def test_cap_que_nao_cabe_em_float_e_host_sem_cap_valido_nunca_um_percentual(self):
        self.cfg(GIGANTE)
        with mock.patch.object(M, "run", return_value=(0, "sessao-1\n")):   # 1 sessão viva: é aqui que `100.0 * vivas / cap` estourava
            v = M.ler_vagas(self.city, T)["srv"]
        self.assertEqual((v["estado"], v["nota"]), ("nao_medido", "host sem cap válido"))
        self.assertNotIn("pct", v)

    def test_cap_normal_continua_medido(self):
        self.cfg(4)   # controle: o conserto não pode tirar a conta de quem tem cap de verdade
        with mock.patch.object(M, "run", return_value=(0, "sessao-1\n")):
            v = M.ler_vagas(self.city, T)["srv"]
        self.assertEqual((v["estado"], v["vivas"], v["cap"], v["pct"]), ("ok", 1, 4, 25.0))


if __name__ == "__main__":
    unittest.main()
