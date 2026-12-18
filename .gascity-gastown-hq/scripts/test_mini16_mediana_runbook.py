"""ga-lpqesoq — RARO do gate em ga-1av98jm.3: o trecho «Medida da mediana» do runbook mini16-janitor.md.

O trecho dizia «cobrindo N dia(s)» pela distância da PRIMEIRA amostra da janela até agora. Um buraco de dias no meio (amostrador parado, ssh do mini16 falhando: essas linhas
caem no `continue` sem contagem) ainda imprimia ≥ 2,9 dias, sem «NÃO sobe», com a mediana calculada de muito menos que as ~864 amostras (3 dias × 288 por dia).

O teste extrai o bloco python do PRÓPRIO runbook (o que o operador copia), roda sobre um host-resources.jsonl sintético e confere o que ele diz.
Classes (a regra 2 do runbook: lida e ≥ limite / lida e abaixo / não consegui ler ou cobertura insuficiente):
  1. buraco no meio da janela de 3 dias: cobertura por CONTAGEM abaixo de ~90% de 864 tem de dizer «NÃO sobe»;
  2. janela cheia e contínua NÃO leva o aviso (o aviso não pode virar ruído permanente) e mostra a contagem contra a esperada;
  3. linhas sem leitura do mini16 (torta, sem o campo, sem `ts`) saem CONTADAS na saída, e a falta de `ts` não derruba o trecho com traceback;
  4. cobertura por tempo menor que 3 dias continua dizendo «MENOS DE 3 DIAS: NÃO sobe»; sem nenhuma amostra continua «NAO-SEI» com rc 1.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_mini16_mediana_runbook.py`.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
RUNBOOK = os.path.join(HERE, "..", "docs", "runbooks", "mini16-janitor.md")
PASSO = 300  # uma amostra a cada 5 min
DIA = 86400
ESPERADAS = 3 * 288


def trecho():
    """O bloco python do «Medida da mediana», exatamente como está no runbook."""
    with open(RUNBOOK, encoding="utf-8") as f:
        texto = f.read()
    m = re.search(r"Medida da mediana.*?<<'PY'\n(.*?)\nPY\n", texto, re.S)
    if not m:
        raise AssertionError("o runbook não tem mais o bloco «Medida da mediana» com heredoc 'PY'")
    return m.group(1)


def linha(ts, disco=40.0):
    return json.dumps({"ts": ts, "hosts": {"mini16": {"disco": disco}}})


class Mediana(unittest.TestCase):
    def roda(self, linhas):
        with tempfile.TemporaryDirectory() as tmp:
            arq = os.path.join(tmp, "host-resources.jsonl")
            with open(arq, "w", encoding="utf-8") as f:
                f.write("\n".join(linhas) + "\n")
            # o mesmo comando do runbook: python3 -I - <arquivo> <<'PY' ... PY
            r = subprocess.run([sys.executable, "-I", "-", arq], input=trecho(), capture_output=True, text=True, timeout=60)
        return r.returncode, r.stdout, r.stderr

    def serie(self, de_dias_atras, ate_dias_atras, disco=40.0):
        agora = time.time()
        ini, fim = agora - de_dias_atras * DIA, agora - ate_dias_atras * DIA
        out, t = [], ini
        while t <= fim:
            out.append(linha(t, disco))
            t += PASSO
        return out

    # 1 — o achado: buraco de ~2 dias no meio, pontas cheias
    def test_buraco_no_meio_diz_nao_sobe(self):
        linhas = self.serie(2.98, 2.48) + self.serie(0.5, 0.0)  # ~150 + ~150 amostras de 864 esperadas
        rc, out, err = self.roda(linhas)
        self.assertEqual(rc, 0, err)
        self.assertIn("NÃO sobe", out, "buraco de dias no meio da janela: a cobertura por contagem é ~35 por cento e tem de barrar o degrau. Saída: %r" % out)

    def test_buraco_mostra_a_contagem_contra_a_esperada(self):
        linhas = self.serie(2.98, 2.48) + self.serie(0.5, 0.0)
        rc, out, err = self.roda(linhas)
        self.assertIn(str(ESPERADAS), out, "a saída tem de dizer quantas amostras eram esperadas (864). Saída: %r" % out)

    # 2 — janela cheia: sem aviso
    def test_janela_cheia_nao_leva_aviso(self):
        linhas = self.serie(2.99, 0.0)
        rc, out, err = self.roda(linhas)
        self.assertEqual(rc, 0, err)
        self.assertNotIn("NÃO sobe", out, "janela contínua de 3 dias não pode levar aviso. Saída: %r" % out)
        self.assertIn(str(ESPERADAS), out, "mesmo sem aviso a saída mostra a contagem contra a esperada. Saída: %r" % out)

    # 3 — linhas sem leitura contadas; `ts` ausente não derruba
    def test_linhas_sem_leitura_saem_contadas(self):
        linhas = self.serie(2.99, 0.0)
        linhas += ["{torta", json.dumps({"ts": time.time(), "hosts": {"mini16": {}}}), json.dumps({"ts": time.time(), "hosts": {"mini16": {"disco": None}}})]
        rc, out, err = self.roda(linhas)
        self.assertEqual(rc, 0, err)
        self.assertRegex(out, r"\b3 linha", "3 linhas sem leitura têm de aparecer contadas. Saída: %r" % out)

    def test_linha_sem_ts_nao_derruba_o_trecho(self):
        linhas = self.serie(2.99, 0.0) + [json.dumps({"hosts": {"mini16": {"disco": 41.0}}})]
        rc, out, err = self.roda(linhas)
        self.assertEqual(rc, 0, "linha com disco e sem ts derrubou o trecho: %r" % err)
        self.assertNotIn("Traceback", err)
        self.assertRegex(out, r"\b1 linha", "a linha sem ts conta como sem leitura. Saída: %r" % out)

    # 4 — o que já valia continua valendo
    def test_menos_de_3_dias_continua_barrando(self):
        linhas = self.serie(2.0, 0.0)  # contínuo, mas só 2 dias
        rc, out, err = self.roda(linhas)
        self.assertEqual(rc, 0, err)
        self.assertIn("MENOS DE 3 DIAS", out)
        self.assertIn("NÃO sobe", out)

    def test_sem_amostra_diz_nao_sei(self):
        rc, out, err = self.roda(["{torta"])
        self.assertEqual(rc, 1)
        self.assertIn("NAO-SEI", out)


if __name__ == "__main__":
    unittest.main()
