"""ga-nx5cqvk.4.1: testes do núcleo do check-in de produção de custo zero (scripts/production-checkin.py).

Duas camadas. (1) As REGRAS, importando o módulo e passando dados escritos aqui à mão. (2) A rodada INTEIRA como o launchd a roda: o script real num subprocesso, com um funil falso (JSON fixo), um `bd` e um `notify` falsos que gravam o que receberam.

O que cada grupo trava, e por quê:
  - os TRÊS estados de cada regra (anomalia · ok · não medido): «não medido» nunca acorda ninguém e nunca vira ok;
  - efeitos: anomalia → 1 bead + 1 notify; a mesma anomalia não repete antes de 3 h; notify ou bd que falha NÃO conta como avisado; funil que falha é rodada CEGA (rc 1 + aviso), não «tudo certo»; `--dry-run` não escreve nada.

Rodar: `python3 -B -I .gascity-gastown-hq/scripts/test_production_checkin.py`.
"""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "production-checkin.py")


def carregar():
    loader = importlib.machinery.SourceFileLoader("production_checkin_sob_teste", SCRIPT)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


PC = carregar()
AGORA = 1_800_000_000.0  # um instante fixo; as regras recebem `agora`, nada depende do relógio


def cel(valor, **extra):
    d = {"valor": valor, "meta": 1, "status": "ok"}
    d.update(extra)
    return d


def hora(h, merg=5, fila=50, parcial=False, **extra):
    return {"hora": h, "parcial": parcial, "decorrido": 1.0, "mergeadas": cel(merg, **extra), "fila": cel(fila)}


def funil(horas, recursos=None):
    d = {"versao": 1, "horas": horas, "dias": []}
    if recursos is not None:
        d["recursos"] = recursos
    return d


def rec_ok(**ram_por_host):
    """recursos do funil: cada host com a série `horas.ram` dada (lista de 24 com None nas horas sem leitura)."""
    return {"estado": "ok", "hosts": {h: {"estado": "ok", "horas": {"ram": s, "cpu": [99.0] * 24}} for h, s in ram_por_host.items()}}


def serie(*lidas):
    return list(lidas) + [None] * (24 - len(lidas))


def estados(achados):
    return {a["kind"]: a["estado"] for a in achados}


def mc(f, disco, hora=1):
    return PC.regra_maquina_cheia(f, disco, hora)


class RegraZeroMergeadas(unittest.TestCase):
    def test_zero_na_hora_completa_e_anomalia(self):
        a = PC.regra_zero_mergeadas(funil([hora("h1", merg=3), hora("h2", merg=0)]))
        self.assertEqual(a["estado"], "anomalia")
        self.assertIn("h2", a["texto"])

    def test_mergeada_na_hora_e_ok(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=0), hora("h2", merg=4)]))["estado"], "ok")

    def test_so_a_ultima_hora_completa_conta(self):
        # a hora 0 antiga não pesa; a parcial no fim (a hora em curso) também não
        a = PC.regra_zero_mergeadas(funil([hora("h1", merg=0), hora("h2", merg=7), hora("h3", merg=0, parcial=True)]))
        self.assertEqual(a["estado"], "ok")

    def test_raro_de_conta_como_mergeada(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=0, raros=2)]))["estado"], "ok")

    def test_celula_sem_valor_e_nao_medido_nunca_zero(self):
        a = PC.regra_zero_mergeadas(funil([hora("h1", merg=None, nota="fonte ausente")]))
        self.assertEqual(a["estado"], "nao_medido")

    def test_rotulo_ilegivel_com_zero_normais_e_nao_medido(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=0, rotulo_ilegivel=3)]))["estado"], "nao_medido")

    def test_so_hora_parcial_e_nao_medido(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=0, parcial=True)]))["estado"], "nao_medido")

    def test_sem_horas_e_nao_medido(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([]))["estado"], "nao_medido")
        self.assertEqual(PC.regra_zero_mergeadas({})["estado"], "nao_medido")
        self.assertEqual(PC.regra_zero_mergeadas(None)["estado"], "nao_medido")

    def test_valor_booleano_ou_nan_nao_e_numero(self):
        for torto in (True, False, float("nan"), "0", [0]):
            with self.subTest(valor=torto):
                self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=torto)]))["estado"], "nao_medido")


class RegraZeroMergeadasDesde(unittest.TestCase):
    def test_hora_zerada_no_meio_e_examinada_mesmo_com_a_ultima_ok(self):
        f = funil([hora("h1", merg=3), hora("h2", merg=0), hora("h3", merg=5)])
        a = PC.regra_zero_mergeadas(f, desde="h1")
        self.assertEqual(a["estado"], "anomalia")
        self.assertIn("h2", a["texto"])
        self.assertNotIn("h3", a["texto"])

    def test_hora_ja_examinada_nao_volta(self):
        f = funil([hora("h1", merg=0), hora("h2", merg=5)])
        self.assertEqual(PC.regra_zero_mergeadas(f, desde="h1")["estado"], "ok")

    def test_sem_hora_nova_vale_a_ultima(self):
        f = funil([hora("h1", merg=3), hora("h2", merg=0)])
        self.assertEqual(PC.regra_zero_mergeadas(f, desde="h2")["estado"], "anomalia")  # --force na mesma hora: a mesma resposta

    def test_primeira_vez_ou_desde_torto_olha_so_a_ultima(self):
        f = funil([hora("h1", merg=0), hora("h2", merg=5)])
        for desde in (None, 7, ["h1"]):
            with self.subTest(desde=desde):
                self.assertEqual(PC.regra_zero_mergeadas(f, desde=desde)["estado"], "ok")

    def test_hora_sem_leitura_seguida_de_hora_ok_continua_nao_medida(self):
        # gate 2/3, RARO: antes a regra devolvia o achado da ÚLTIMA hora, e o «ok» dela apagava a hora sem leitura
        f = funil([hora("h1", merg=3), hora("h2", merg=True), hora("h3", merg=5)])
        a = PC.regra_zero_mergeadas(f, desde="h1")
        self.assertEqual(a["estado"], "nao_medido")
        self.assertIn("h2", a["texto"])
        self.assertEqual(a["ate"], "h1")  # a marca «examinei» não passa de uma hora sem leitura: a próxima rodada a vê de novo

    def test_hora_zerada_depois_de_hora_sem_leitura_ainda_e_anomalia(self):
        a = PC.regra_zero_mergeadas(funil([hora("h1", merg=3), hora("h2", merg=True), hora("h3", merg=0)]), desde="h1")
        self.assertEqual(a["estado"], "anomalia")
        self.assertEqual(a["ate"], "h1")

    def test_marca_examinada_anda_ate_a_ultima_hora_lida(self):
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=3), hora("h2", merg=5), hora("h3", merg=0)]), desde="h1")["ate"], "h3")
        self.assertEqual(PC.regra_zero_mergeadas(funil([hora("h1", merg=3), hora("h2", merg=5)]))["ate"], "h2")  # primeira vez: só a última
        self.assertIsNone(PC.regra_zero_mergeadas(funil([hora("h1", merg=True)]))["ate"])  # nada lido: nada examinado

    def test_hora_parcial_nunca_e_examinada(self):
        f = funil([hora("h1", merg=3), hora("h2", merg=0, parcial=True)])
        self.assertEqual(PC.regra_zero_mergeadas(f, desde="h0")["estado"], "ok")


class RegraFila(unittest.TestCase):
    def test_abaixo_de_20_e_anomalia(self):
        a = PC.regra_fila_baixa(funil([hora("h1", fila=19)]))
        self.assertEqual(a["estado"], "anomalia")

    def test_20_e_ok_fronteira(self):
        self.assertEqual(PC.regra_fila_baixa(funil([hora("h1", fila=20)]))["estado"], "ok")

    def test_zero_medido_e_anomalia(self):
        self.assertEqual(PC.regra_fila_baixa(funil([hora("h1", fila=0)]))["estado"], "anomalia")

    def test_usa_a_hora_mais_recente_com_leitura(self):
        a = PC.regra_fila_baixa(funil([hora("h1", fila=5), hora("h2", fila=60), hora("h3", fila=None)]))
        self.assertEqual(a["estado"], "ok")  # h3 sem leitura é pulada; vale h2, não h1

    def test_nenhuma_leitura_e_nao_medido(self):
        self.assertEqual(PC.regra_fila_baixa(funil([hora("h1", fila=None)]))["estado"], "nao_medido")
        self.assertEqual(PC.regra_fila_baixa(funil([]))["estado"], "nao_medido")


class RegraMaquinaCheia(unittest.TestCase):
    def test_ram_alta_na_ultima_hora_e_anomalia(self):
        a = mc(funil([], rec_ok(mini16=serie(50.0, 91.5))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "anomalia")

    def test_ram_exatamente_90_e_anomalia_fronteira(self):
        self.assertEqual(estados(mc(funil([], rec_ok(mini16=serie(90.0))), 400.0))["maquina_cheia"], "anomalia")
        self.assertEqual(estados(mc(funil([], rec_ok(mini16=serie(89.9))), 400.0))["maquina_cheia"], "ok")

    def test_pico_antigo_ja_baixou_nao_e_anomalia(self):
        a = mc(funil([], rec_ok(mini16=serie(95.0, 60.0))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")

    def test_cpu_alta_nao_conta(self):
        # a série de CPU do `rec_ok` é 99% o dia todo: o mini fica assim trabalhando
        a = mc(funil([], rec_ok(mini16=serie(40.0, 41.0))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")

    def test_host_sem_leitura_e_citado_mas_nao_derruba_os_medidos(self):
        r = rec_ok(mini16=serie(40.0))
        r["hosts"]["hetzner"] = {"estado": "sem_leitura"}
        a = mc(funil([], r), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")
        self.assertIn("hetzner", [x for x in a if x["kind"] == "maquina_cheia"][0]["texto"])

    def test_nenhuma_maquina_lida_e_nao_medido(self):
        r = {"estado": "ok", "hosts": {"mini16": {"estado": "sem_leitura"}}}
        self.assertEqual(estados(mc(funil([], r), 400.0))["maquina_cheia"], "nao_medido")

    def test_recursos_ausente_ou_ilegivel_e_nao_medido(self):
        for r in (None, {"estado": "ausente", "hosts": {}}, {"estado": "ilegivel"}, {"estado": "ok", "hosts": "torto"}):
            with self.subTest(r=r):
                self.assertEqual(estados(mc(funil([], r), 400.0))["maquina_cheia"], "nao_medido")

    def test_leitura_velha_nao_vale_como_agora(self):
        # série lida só às 0h: às 2h ainda vale (fronteira), às 3h já é velha = sem leitura, nunca «RAM cheia» nem «ok»
        for hora_atual, esperado in ((0, "anomalia"), (2, "anomalia"), (3, "nao_medido"), (20, "nao_medido")):
            with self.subTest(hora_atual=hora_atual):
                self.assertEqual(estados(mc(funil([], rec_ok(mini16=serie(95.0))), 400.0, hora_atual))["maquina_cheia"], esperado)

    def test_leitura_de_hora_futura_e_sem_leitura(self):
        self.assertEqual(estados(mc(funil([], rec_ok(mini16=serie(None, 95.0))), 400.0, 0))["maquina_cheia"], "nao_medido")

    def test_texto_diz_a_hora_da_leitura_e_a_maquina_velha_nao_derruba_a_fresca(self):
        r = rec_ok(mini16=serie(None, None, None, 40.0), mbp=serie(95.0))  # a mbp leu a 95% às 0h: às 3h isso é velho, não «cheia agora»
        a = [x for x in mc(funil([], r), 400.0, 3) if x["kind"] == "maquina_cheia"][0]
        self.assertEqual(a["estado"], "ok")
        self.assertIn("mbp (última leitura às 0h)", a["texto"])
        r = rec_ok(mini16=serie(50.0, 93.0))
        self.assertIn("93% às 1h", [x for x in mc(funil([], r), 400.0, 1) if x["kind"] == "maquina_cheia"][0]["texto"])

    def test_disco(self):
        self.assertEqual(estados(mc(funil([]), 5.9))["disco_baixo"], "anomalia")
        self.assertEqual(estados(mc(funil([]), 6.0))["disco_baixo"], "ok")
        self.assertEqual(estados(mc(funil([]), None))["disco_baixo"], "nao_medido")


class RegraRitmo(unittest.TestCase):
    def pace(self, contas, gerado=AGORA - 60):
        return {"gerado_em": gerado, "contas": contas}

    def test_arquivo_ausente_e_nao_medido(self):
        a = PC.regra_ritmo("ausente", None, AGORA)[0]
        self.assertEqual(a["estado"], "nao_medido")
        self.assertIn("limitador", a["texto"])

    def test_arquivo_torto_e_nao_medido(self):
        self.assertEqual(PC.regra_ritmo("ilegivel", "JSONDecodeError", AGORA)[0]["estado"], "nao_medido")
        self.assertEqual(PC.regra_ritmo("ok", ["lista"], AGORA)[0]["estado"], "nao_medido")

    def test_arquivo_velho_ou_do_futuro_e_nao_medido(self):
        self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": 99, "decorrido_pct": 10}}, gerado=AGORA - 7 * 3600), AGORA)[0]["estado"], "nao_medido")
        self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": 99, "decorrido_pct": 10}}, gerado=AGORA + 3600), AGORA)[0]["estado"], "nao_medido")

    def test_conta_acima_do_ritmo_e_anomalia(self):
        a = PC.regra_ritmo("ok", self.pace({"conta1": {"usado_pct": 60, "decorrido_pct": 40}, "conta2": {"usado_pct": 30, "decorrido_pct": 40}}), AGORA)[0]
        self.assertEqual(a["estado"], "anomalia")
        self.assertIn("conta1", a["texto"])
        self.assertNotIn("conta2", a["texto"])

    def test_folga_de_5_pontos(self):
        self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": 45, "decorrido_pct": 40}}), AGORA)[0]["estado"], "ok")
        self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": 45.1, "decorrido_pct": 40}}), AGORA)[0]["estado"], "anomalia")

    def test_conta_sem_numero_valido_nao_vira_ok(self):
        for torta in ({"usado_pct": None, "decorrido_pct": 10}, {"usado_pct": "90", "decorrido_pct": 10}, {"usado_pct": -1, "decorrido_pct": 10}, {"usado_pct": True, "decorrido_pct": 10}, "x"):
            with self.subTest(torta=torta):
                self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": torta}), AGORA)[0]["estado"], "nao_medido")

    def test_conta_acima_de_100_por_cento_e_anomalia_nao_falta_de_leitura(self):
        # gate 2/3, RARO: usado_pct > 100 (a conta passou da cota; o limitador pode arredondar para cima) é o PIOR fora-do-ritmo, não «sem leitura»
        for u in (100.4, 130):
            with self.subTest(usado=u):
                a = PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": u, "decorrido_pct": 10}}), AGORA)[0]
                self.assertEqual(a["estado"], "anomalia")
                self.assertIn("a ", a["texto"])
        self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": 50, "decorrido_pct": 130}}), AGORA)[0]["estado"], "nao_medido")  # o decorrido > 100 segue torto

    def test_uma_conta_torta_nao_esconde_uma_fora_do_ritmo(self):
        a = PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": None, "decorrido_pct": 10}, "b": {"usado_pct": 90, "decorrido_pct": 10}}), AGORA)[0]
        self.assertEqual(a["estado"], "anomalia")


# ------------------------------------------------------------------ a rodada inteira (subprocesso)

BD_FALSO = f"""#!{sys.executable}
# registra a chamada. `list` devolve as linhas de PCI_TEST_LIST que casam com --status (lista separada por vírgula; sem --status = tudo que não é closed, como o bd) e --label: o filtro é HONRADO, senão o teste passaria com qualquer --status.
# `create` devolve um id. PCI_TEST_BD_RC força o rc de tudo; PCI_TEST_BD_FAIL=list,create,comment força só esses subcomandos.
import json, os, sys
a = sys.argv[1:]
open(os.path.join(os.environ["PCI_TEST_DIR"], "bd.log"), "a").write(" ".join(a).replace("\\n", " ") + "\\n")
cmd = a[2] if len(a) > 2 else ""
if os.environ.get("PCI_TEST_BD_RC") or cmd in os.environ.get("PCI_TEST_BD_FAIL", "").split(","):
    sys.stderr.write("bd: Dolt indisponivel\\n")
    sys.exit(int(os.environ.get("PCI_TEST_BD_RC") or 1))
def arg(n):
    return a[a.index(n) + 1] if n in a else None
if cmd == "list":
    st = (arg("--status") or "open,in_progress,blocked,deferred").split(",")
    rows = [r for r in json.loads(os.environ.get("PCI_TEST_LIST", "[]")) if r.get("status", "open") in st and arg("--label") in r.get("labels", [arg("--label")])]
    print(json.dumps(rows))
elif cmd == "create":
    print("ga-teste1")
"""
NOTIFY_FALSO = """#!/bin/sh
# imita o notify de verdade: registra a mensagem e o env recebido. Sem NOTIFY_FORCE_PUSH a mensagem destes avisos cai no resumo (DEFAULT=digest): com NOTIFY_STRICT_EXIT=1 isso é rc 12, SEM ele o notify sai 0 do mesmo jeito (o defeito que o gate achou).
# Com FORCE_PUSH o rc é o de PCI_TEST_NOTIFY_RC (padrão 0 = push com 2xx; 10 segurado até as 7h; 11 dedup; 12 resumo; 13 autodespacho; 14 dropado; 1 transporte).
echo "$@" >> "$PCI_TEST_DIR/notify.log"
echo "FORCE_PUSH=${NOTIFY_FORCE_PUSH-} STRICT_EXIT=${NOTIFY_STRICT_EXIT-}" >> "$PCI_TEST_DIR/notify.env.log"
if [ "${NOTIFY_FORCE_PUSH-}" != "1" ]; then
  [ "${NOTIFY_STRICT_EXIT-}" = "1" ] && exit 12
  exit 0
fi
exit "${PCI_TEST_NOTIFY_RC:-0}"
"""
FUNIL_FALSO = """import os, sys
d = os.environ["PCI_TEST_DIR"]
if os.environ.get("PCI_TEST_FUNNEL_RC"):
    sys.stderr.write("boom")
    sys.exit(int(os.environ["PCI_TEST_FUNNEL_RC"]))
open(os.path.join(d, "funil.log"), "a").write("x\\n")
sys.stdout.write(open(os.path.join(d, "funil.json")).read())
"""


class Rodada(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = self.tmp.name
        for nome, txt in (("bd", BD_FALSO), ("notify", NOTIFY_FALSO), ("funil.py", FUNIL_FALSO)):
            p = os.path.join(self.d, nome)
            with open(p, "w") as f:
                f.write(txt)
            os.chmod(p, 0o755)
        self.escrever_funil(funil([hora("2026-12-18T15", merg=8, fila=88)], recursos=rec_ok(mini16=serie(50.0, 55.0))))
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.d, "GC_CITY_PATH": self.d, "PCI_TEST_DIR": self.d,
            "PCI_BD": os.path.join(self.d, "bd"), "PCI_NOTIFY": os.path.join(self.d, "notify"),
            "PCI_FUNNEL": os.path.join(self.d, "funil.py"), "PCI_STATE_DIR": os.path.join(self.d, "st"),
            "PCI_PACE_FILE": os.path.join(self.d, "pace.json"),
            "PCI_DISK_FREE_GB": "400",
        }

    def escrever_funil(self, d):
        with open(os.path.join(self.d, "funil.json"), "w") as f:
            json.dump(d, f)

    def rodar(self, *args, agora=None, **env):
        # o funil falso é um script Python (o script o chama como `python3 -I <funil> …`); ignora os argumentos e só devolve o JSON.
        e = dict(self.env, **env)
        a = list(args) + (["--agora", str(agora)] if agora is not None else [])
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--json"] + a, capture_output=True, text=True, env=e, timeout=120)
        try:
            return p.returncode, json.loads(p.stdout) if p.stdout.strip().startswith("{") else p.stdout, p.stderr
        except ValueError:
            return p.returncode, p.stdout, p.stderr

    def log(self, nome):
        try:
            with open(os.path.join(self.d, nome)) as f:
                return f.read().splitlines()
        except FileNotFoundError:
            return []

    def estado(self):
        with open(os.path.join(self.d, "st", "state.json")) as f:
            return json.load(f)

    def test_produzao_saudavel_nao_acorda_ninguem(self):
        rc, res, _ = self.rodar("--force")
        self.assertEqual(rc, 0, res)
        self.assertEqual(self.log("bd.log"), [])
        self.assertEqual(self.log("notify.log"), [])
        self.assertEqual(estados(res["achados"])["conta_fora_do_ritmo"], "nao_medido")

    def test_anomalia_cria_uma_bead_e_um_notify(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0, fila=88)]))
        rc, res, _ = self.rodar("--force")
        self.assertEqual(rc, 0, res)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        criou = [l for l in self.log("bd.log") if " create " in f" {l} "]
        self.assertEqual(len(criou), 1)
        self.assertIn("--priority 0", criou[0])
        self.assertIn("gc.routed_to", criou[0])
        self.assertIn("origem:production-checkin", criou[0])
        self.assertNotIn("story:approved", criou[0])  # aprovação é do Athos: a bead automática não a carrega
        self.assertEqual(len(self.log("notify.log")), 1)
        self.assertEqual(res["bead"], "ga-teste1")

    def test_mesma_anomalia_nao_repete_antes_de_3h(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        self.rodar("--force", agora=AGORA)
        rc, res, _ = self.rodar("--force", agora=AGORA + 3600)
        self.assertEqual(res["avisar_agora"], [])
        self.assertEqual(len(self.log("notify.log")), 1)
        self.assertEqual(self.rodar("--force", agora=AGORA + 3 * 3600 - 1)[1]["avisar_agora"], [])
        rc, res, _ = self.rodar("--force", agora=AGORA + 3 * 3600)  # fronteira: 3 h exatas já repete
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertEqual(len(self.log("notify.log")), 2)

    def test_anomalia_que_persiste_comenta_a_bead_viva_em_vez_de_criar_outra(self):
        # a bead que um dog já pegou está `in_progress`, não `open`: é a MESMA bead (ga-nx5cqvk.4.1, gate 1/3, bloqueante 1)
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        for status in ("open", "in_progress", "blocked", "deferred"):
            with self.subTest(status=status):
                rc, res, _ = self.rodar("--force", PCI_TEST_LIST=json.dumps([{"id": "ga-viva", "status": status}]))
                self.assertEqual(rc, 0, res)
                bd = self.log("bd.log")
                self.assertFalse([l for l in bd if " create " in f" {l} "])
                self.assertTrue([l for l in bd if " comment ga-viva " in f" {l} "])
                os.remove(os.path.join(self.d, "bd.log"))
                shutil.rmtree(os.path.join(self.d, "st"))

    def test_bead_fechada_nao_conta_como_viva(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, _ = self.rodar("--force", PCI_TEST_LIST=json.dumps([{"id": "ga-velha", "status": "closed"}]))
        self.assertEqual(res["bead"], "ga-teste1")
        self.assertTrue([l for l in self.log("bd.log") if " create " in f" {l} "])

    def test_notify_que_falha_nao_conta_como_avisado(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar("--force", agora=AGORA, PCI_TEST_NOTIFY_RC="7")
        self.assertIn("notify NÃO entregou", err)
        self.assertIsNone(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"])
        rc, res, _ = self.rodar("--force", agora=AGORA + 60)  # notify de volta: repete já na rodada seguinte
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA + 60)

    def test_notify_que_falha_nao_cria_a_bead_de_novo_no_tick_seguinte(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar(agora=AGORA, PCI_TEST_NOTIFY_RC="7")
        self.assertEqual(rc, 3)
        self.assertFalse(res["entregue"])
        self.assertNotIn("ultima_rodada", self.estado())  # a cadência não andou
        rc, res, _ = self.rodar(agora=AGORA + 300, PCI_TEST_LIST=json.dumps([{"id": "ga-teste1", "status": "open"}]))  # o tick de 5 min mede de novo
        self.assertEqual((rc, res["rodou"], res["bead"]), (0, True, "ga-teste1"))
        bd = self.log("bd.log")
        self.assertEqual(len([l for l in bd if " create " in f" {l} "]), 1)
        self.assertFalse([l for l in bd if " comment " in f" {l} "])  # a bead desta ocorrência já existe: só o notify repete
        self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA + 300)
        self.assertEqual(self.estado()["ultima_rodada"], AGORA + 300)

    def test_bd_que_falha_ainda_avisa_o_humano_e_repete_no_tick_seguinte(self):
        # gate 1/3, bloqueante 2: bead não criada e silêncio total, com a linha de saída igual à do sucesso
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar(agora=AGORA, PCI_TEST_BD_RC="1")
        self.assertEqual(rc, 3)
        self.assertIsNone(res["bead"])
        self.assertFalse(res["entregue"])
        self.assertIn("bd list falhou", err)
        n = self.log("notify.log")
        self.assertEqual(len(n), 1)
        self.assertIn("bead NÃO criada", n[0])
        self.assertIsNone(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"])
        self.assertNotIn("ultima_rodada", self.estado())
        self.assertNotIn("hora_zero_vista", self.estado())  # a hora zerada não foi «examinada»: o tick seguinte a vê de novo
        rc, res, _ = self.rodar(agora=AGORA + 300, PCI_TEST_BD_RC="1")  # sem --force: o tick de 5 min mede de novo, mas não repete o notify
        self.assertEqual((rc, res["rodou"]), (3, True))
        self.assertEqual(len(self.log("notify.log")), 1)
        rc, res, _ = self.rodar(agora=AGORA + 3 * 3600, PCI_TEST_BD_RC="1")  # o aviso «sem bead» tem o cooldown de 3 h
        self.assertEqual(len(self.log("notify.log")), 2)
        rc, res, _ = self.rodar(agora=AGORA + 3 * 3600 + 300)  # o bd volta: bead criada, notify com o id, estado fecha
        self.assertEqual((rc, res["bead"]), (0, "ga-teste1"))
        self.assertIn("ga-teste1", self.log("notify.log")[-1])
        self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA + 3 * 3600 + 300)
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T15")

    def test_linha_de_saida_diz_quando_nao_entregou(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        e = dict(self.env, PCI_TEST_BD_FAIL="create")
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--force"], capture_output=True, text=True, env=e, timeout=120)
        self.assertEqual(p.returncode, 3)
        self.assertIn("NÃO ENTREGUE", p.stdout)
        self.assertIn("bd create falhou", p.stderr)

    def limpar(self):
        """volta ao estado de antes da primeira rodada (estado e registros das chamadas), para um subTest não herdar o do anterior."""
        shutil.rmtree(os.path.join(self.d, "st"), ignore_errors=True)
        for n in ("bd.log", "notify.log", "notify.env.log"):
            if os.path.exists(os.path.join(self.d, n)):
                os.remove(os.path.join(self.d, n))

    # ---- gate 2/3, bloqueantes 1 e 2: o notify sai 0 em TODO caminho que não empurrou (segurado, dedup, resumo)
    def test_notify_e_chamado_com_force_push_e_strict_exit(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        self.assertEqual(self.rodar("--force")[0], 0)
        self.assertEqual(self.log("notify.env.log"), ["FORCE_PUSH=1 STRICT_EXIT=1"])
        self.limpar()
        self.rodar("--force", PCI_TEST_FUNNEL_RC="5")  # a rodada cega também
        self.assertEqual(self.log("notify.env.log"), ["FORCE_PUSH=1 STRICT_EXIT=1"])
        self.limpar()
        self.rodar("--force", PCI_TEST_BD_RC="1")  # e o aviso «sem bead»
        self.assertEqual(self.log("notify.env.log"), ["FORCE_PUSH=1 STRICT_EXIT=1"])

    def test_notify_que_nao_empurrou_nao_conta_como_entregue(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        for rc_notify in (11, 12, 13, 14, 1, 99):
            with self.subTest(rc_notify=rc_notify):
                self.limpar()
                e = dict(self.env, PCI_TEST_NOTIFY_RC=str(rc_notify))
                p = subprocess.run([sys.executable, "-I", SCRIPT, "--force", "--agora", str(AGORA)], capture_output=True, text=True, env=e, timeout=120)
                self.assertEqual(p.returncode, 3)
                self.assertIn("NÃO ENTREGUE", p.stdout)
                self.assertIn(f"o notify NÃO entregou (rc {rc_notify}", p.stderr)
                self.assertNotIn("ultima_rodada", self.estado())  # a cadência não andou
                self.assertNotIn("hora_zero_vista", self.estado())
                self.assertIsNone(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"])
                rc, res, _ = self.rodar("--force", agora=AGORA + 60)  # o notify volta: o tick seguinte repete e fecha o estado
                self.assertEqual((rc, res["entregue"]), (0, True))
                self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA + 60)
                self.assertEqual(self.estado()["ultima_rodada"], AGORA + 60)
                self.assertEqual(len([l for l in self.log("bd.log") if " create " in f" {l} "]), 1)  # a bead não foi recriada

    def test_notify_segurado_ate_as_7h_conta_como_entregue(self):
        # rc 10 = gravado no history.db e empurrado pelo flush das 7h: chegou, repetir só o duplicaria
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar("--force", agora=AGORA, PCI_TEST_NOTIFY_RC="10")
        self.assertEqual((rc, res["entregue"]), (0, True))
        self.assertEqual(err, "")
        self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA)
        self.rodar("--force", agora=AGORA + 300, PCI_TEST_NOTIFY_RC="10")
        self.assertEqual(len(self.log("notify.log")), 1)

    def test_rodada_cega_com_notify_que_nao_empurrou_repete_na_cadencia_seguinte(self):
        rc, res, err = self.rodar("--force", agora=AGORA, PCI_TEST_FUNNEL_RC="5", PCI_TEST_NOTIFY_RC="12")
        self.assertEqual(rc, 1)
        self.assertIn("o notify NÃO entregou (rc 12", err)
        self.assertNotIn("cego_avisado", self.estado())
        rc, res, err = self.rodar("--force", agora=AGORA + 3600, PCI_TEST_FUNNEL_RC="5")  # o notify voltou
        self.assertEqual(err, "")
        self.assertEqual(self.estado()["cego_avisado"], AGORA + 3600)
        self.assertEqual(len(self.log("notify.log")), 2)

    def test_aviso_sem_bead_com_notify_que_nao_empurrou_repete_no_tick_seguinte(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar(agora=AGORA, PCI_TEST_BD_RC="1", PCI_TEST_NOTIFY_RC="12")
        self.assertEqual(rc, 3)
        self.assertNotIn("sem_bead_avisado", self.estado())  # o cooldown de 3 h só vale para o aviso que chegou
        self.rodar(agora=AGORA + 300, PCI_TEST_BD_RC="1", PCI_TEST_NOTIFY_RC="12")
        self.assertEqual(len(self.log("notify.log")), 2)

    # ---- gate 2/3, RARO
    def test_lista_de_beads_sem_id_nao_cria_bead_duplicada(self):
        # `bd list` respondeu linhas, mas nenhuma com `id` em texto (o formato mudou): «não há bead» seria um palpite
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar("--force", PCI_TEST_LIST=json.dumps([{"status": "open", "nome": "sem id"}, {"status": "open", "id": 7}]))
        self.assertEqual(rc, 3)
        self.assertFalse([l for l in self.log("bd.log") if " create " in f" {l} "])
        self.assertIn("bd list falhou", err)
        self.assertIn("NÃO criada", self.log("notify.log")[0])  # o humano é avisado do mesmo jeito
        self.assertNotIn("ultima_rodada", self.estado())

    def test_hora_sem_leitura_antes_de_hora_ok_nao_move_a_marca_examinada(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=4)]))
        self.rodar("--force", agora=AGORA)
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T15")
        self.escrever_funil(funil([hora("2026-12-18T15", merg=4), hora("2026-12-18T16", merg=True), hora("2026-12-18T17", merg=6)]))
        rc, res, _ = self.rodar("--force", agora=AGORA + 3700)
        self.assertEqual(estados(res["achados"])["zero_mergeadas"], "nao_medido")
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T15")  # a T16 não foi examinada: a próxima rodada a vê de novo
        self.escrever_funil(funil([hora("2026-12-18T16", merg=0), hora("2026-12-18T17", merg=6)]))  # o funil mediu a T16: era zero
        rc, res, _ = self.rodar("--force", agora=AGORA + 7300)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T17")

    def test_pasta_de_estado_que_nao_abre_e_exit_3_com_a_causa(self):
        arquivo = os.path.join(self.d, "arquivo")
        with open(arquivo, "w") as f:
            f.write("x")
        rc, saida, err = self.rodar("--force", PCI_STATE_DIR=os.path.join(arquivo, "sub"))  # um arquivo no lugar da pasta-pai
        self.assertEqual(rc, 3)  # 1 é só da rodada cega
        self.assertIn("NÃO MEDI", err)
        self.assertNotIn("Traceback", err)
        self.assertEqual(self.log("funil.log"), [])

    def test_disco_e_medido_em_gib_como_o_piso_do_heavy_guard(self):
        class Uso:
            free = 6 * 2**30  # exatamente os 6144 MB do piso
        with unittest.mock.patch.dict(os.environ), unittest.mock.patch.object(PC.shutil, "disk_usage", return_value=Uso):
            os.environ.pop("PCI_DISK_FREE_GB", None)
            self.assertEqual(PC.disco_livre_gib(), 6.0)
        f = funil([hora("h1")])
        self.assertEqual(mc(f, 6.0)[-1]["estado"], "ok")  # no piso exato ainda não é baixo
        self.assertEqual(mc(f, 5.9)[-1]["estado"], "anomalia")

    def test_estado_que_nao_grava_e_falha_visivel(self):
        os.makedirs(os.path.join(self.d, "st", "state.json"))  # um diretório no lugar do arquivo: ler = ilegível, gravar = erro
        rc, res, err = self.rodar("--force")
        self.assertEqual(rc, 3)
        self.assertIn("não gravei o estado", err)

    def test_entrada_de_anomalia_torta_no_estado_nao_estoura(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        os.makedirs(os.path.join(self.d, "st"))
        with open(os.path.join(self.d, "st", "state.json"), "w") as f:
            json.dump({"anomalias": {"zero_mergeadas": "torta", "fila_baixa": 7}}, f)
        rc, res, err = self.rodar("--force")
        self.assertEqual(rc, 0, err)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])

    def test_disco_nan_do_ambiente_e_nao_medido(self):
        rc, res, _ = self.rodar("--force", PCI_DISK_FREE_GB="nan")
        self.assertEqual(estados(res["achados"])["disco_baixo"], "nao_medido")

    def test_hora_zerada_que_a_cadencia_pulou_ainda_e_examinada(self):
        # rodada 1 viu até h15; a rodada 2, 62 min depois, já tem h16 (zero) e h17 (ok): h16 não pode passar sem exame
        self.escrever_funil(funil([hora("2026-12-18T15", merg=4)]))
        self.rodar("--force", agora=AGORA)
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T15")
        self.escrever_funil(funil([hora("2026-12-18T15", merg=4), hora("2026-12-18T16", merg=0), hora("2026-12-18T17", merg=6)]))
        rc, res, _ = self.rodar("--force", agora=AGORA + 3700)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertIn("T16", [a for a in res["achados"] if a["kind"] == "zero_mergeadas"][0]["texto"])
        self.assertEqual(self.estado()["hora_zero_vista"], "2026-12-18T17")

    def test_anomalia_resolvida_sai_do_estado_e_volta_a_avisar(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        self.rodar("--force", agora=AGORA)
        self.escrever_funil(funil([hora("2026-12-18T16", merg=6)]))
        self.rodar("--force", agora=AGORA + 600)
        self.assertEqual(self.estado()["anomalias"], {})
        self.escrever_funil(funil([hora("2026-12-18T17", merg=0)]))
        rc, res, _ = self.rodar("--force", agora=AGORA + 1200)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])  # nova ocorrência, sem esperar as 3 h

    def test_nao_medido_nao_resolve_nem_acorda(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        self.rodar("--force", agora=AGORA)
        self.escrever_funil(funil([hora("2026-12-18T16", merg=None)]))
        rc, res, _ = self.rodar("--force", agora=AGORA + 600)
        self.assertEqual(res["avisar_agora"], [])
        self.assertIn("zero_mergeadas", self.estado()["anomalias"])  # sem leitura não é «voltou ao normal»
        self.assertEqual(len(self.log("notify.log")), 1)

    def test_funil_que_falha_e_rodada_cega(self):
        rc, res, _ = self.rodar("--force", PCI_TEST_FUNNEL_RC="5")
        self.assertEqual(rc, 1)
        self.assertTrue(res["cego"])
        notificados = self.log("notify.log")
        self.assertEqual(len(notificados), 1)
        self.assertIn("CEGO", notificados[0])
        self.assertEqual(self.log("bd.log"), [])

    def test_funil_que_devolve_lixo_e_rodada_cega(self):
        for lixo in ("[]", '{"sem":"horas"}'):
            with self.subTest(lixo=lixo):
                with open(os.path.join(self.d, "funil.json"), "w") as f:
                    f.write(lixo)
                rc, res, _ = self.rodar("--force")
                self.assertEqual(rc, 1)
                self.assertTrue(res["cego"])
        with open(os.path.join(self.d, "funil.json"), "w") as f:
            f.write("{torto")
        self.assertEqual(self.rodar("--force")[0], 1)

    def test_rodada_cega_avisa_so_a_cada_6h(self):
        self.rodar("--force", agora=AGORA, PCI_TEST_FUNNEL_RC="5")
        self.rodar("--force", agora=AGORA + 3600, PCI_TEST_FUNNEL_RC="5")
        self.assertEqual(len(self.log("notify.log")), 1)
        self.rodar("--force", agora=AGORA + 6 * 3600 + 1, PCI_TEST_FUNNEL_RC="5")
        self.assertEqual(len(self.log("notify.log")), 2)

    def test_ainda_nao_e_a_hora_nao_roda_o_funil(self):
        self.rodar("--force", agora=AGORA)
        n = len(self.log("funil.log"))
        rc, res, _ = self.rodar(agora=AGORA + 5 * 60)  # cadência fixa de 60 min
        self.assertFalse(res["rodou"])
        self.assertEqual(len(self.log("funil.log")), n)
        rc, res, _ = self.rodar(agora=AGORA + 61 * 60)
        self.assertTrue(res["rodou"])

    def test_dry_run_nao_escreve_nem_cria_nem_avisa(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, _ = self.rodar("--force", "--dry-run")
        self.assertEqual(rc, 0)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertFalse(os.path.exists(os.path.join(self.d, "st")))
        self.assertEqual(self.log("bd.log"), [])
        self.assertEqual(self.log("notify.log"), [])

    def test_estado_ilegivel_recomeca_e_diz(self):
        os.makedirs(os.path.join(self.d, "st"))
        with open(os.path.join(self.d, "st", "state.json"), "w") as f:
            f.write("{torto")
        rc, res, _ = self.rodar("--force")
        self.assertEqual(rc, 0)
        self.assertIn("ilegível", res["nota_estado"])

    # ---- ga-1dd5hvr: o estado anterior ilegível aparece no que o launchd registra, não só no --json. O teste que REPRODUZ o bug (a rodada sem --json) está em test_production_checkin_estado_ilegivel.py (travado); aqui ficam os outros casos.
    def rodar_sem_json(self, *args, **env):
        """como o launchd roda (sem --json): -> (rc, stdout, stderr)."""
        p = subprocess.run([sys.executable, "-I", SCRIPT] + list(args), capture_output=True, text=True, env=dict(self.env, **env), timeout=120)
        return p.returncode, p.stdout, p.stderr

    def escrever_estado_bruto(self, texto):
        os.makedirs(os.path.join(self.d, "st"), exist_ok=True)
        with open(os.path.join(self.d, "st", "state.json"), "w") as f:
            f.write(texto)

    def test_estado_ilegivel_diz_a_causa_nos_dois_canais(self):
        # o arquivo é reescrito no fim da rodada: a causa da leitura é a única pista do que havia de errado, e vai igual no stderr e no JSON
        for nome, texto, causa in (("torto", "{torto", "JSONDecodeError"), ("vazio", "", "JSONDecodeError"), ("lista", "[]", "list")):
            with self.subTest(estado=nome):
                self.limpar()
                self.escrever_estado_bruto(texto)
                rc, res, err = self.rodar("--force")
                self.assertEqual(rc, 0, err)
                self.assertIn(causa, res["nota_estado"])
                self.assertIn("recomeçou do zero", res["nota_estado"])
                self.assertIn("production-checkin: " + res["nota_estado"], err)

    def test_estado_que_e_uma_pasta_e_dito_alem_do_exit_3_de_nao_gravar(self):
        os.makedirs(os.path.join(self.d, "st", "state.json"))  # um diretório no lugar do arquivo: ler = ilegível, gravar = erro
        rc, out, err = self.rodar_sem_json("--force")
        self.assertEqual(rc, 3)
        self.assertIn("estado anterior ilegível", err)
        self.assertIn("não gravei o estado", err)

    def test_dry_run_com_estado_ilegivel_diz_e_nao_mexe_no_arquivo(self):
        self.escrever_estado_bruto("{torto")
        rc, out, err = self.rodar_sem_json("--force", "--dry-run")
        self.assertEqual(rc, 0, err)
        self.assertIn("estado anterior ilegível", err)
        with open(os.path.join(self.d, "st", "state.json")) as f:
            self.assertEqual(f.read(), "{torto")  # --dry-run não escreve: a pista continua no arquivo

    def test_rodada_cega_com_estado_ilegivel_diz_o_estado_e_avisa_o_funil(self):
        self.escrever_estado_bruto("{torto")
        rc, out, err = self.rodar_sem_json("--force", PCI_TEST_FUNNEL_RC="5")
        self.assertEqual(rc, 1)
        self.assertIn("estado anterior ilegível", err)  # dito antes de o funil rodar: vale em toda saída da rodada, não só na normal
        self.assertIn("CEGO", self.log("notify.log")[0])

    def test_estado_ilegivel_e_dito_uma_vez_so_e_o_tick_seguinte_le_o_estado_regravado(self):
        self.escrever_estado_bruto("{torto")
        rc, out, err = self.rodar_sem_json()
        self.assertEqual(err.count("estado anterior ilegível"), 1)
        rc, out, err = self.rodar_sem_json()  # o tick de 5 min seguinte: o estado já foi regravado, lê e vê que ainda não é a hora
        self.assertEqual((rc, err), (0, ""))
        self.assertIn("ainda não é a hora", out)

    def test_limitador_fora_do_ritmo_acorda(self):
        with open(os.path.join(self.d, "pace.json"), "w") as f:
            json.dump({"gerado_em": time.time(), "contas": {"a": {"usado_pct": 80, "decorrido_pct": 30}}}, f)
        rc, res, _ = self.rodar("--force")
        self.assertEqual(res["avisar_agora"], ["conta_fora_do_ritmo"])

    def test_uso_errado_sai_com_2(self):
        self.assertEqual(self.rodar("--nao-existe")[0], 2)


if __name__ == "__main__":
    unittest.main(verbosity=1)
