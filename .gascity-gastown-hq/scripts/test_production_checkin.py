"""ga-nx5cqvk.4: testes do check-in de produção de custo zero (scripts/production-checkin.py).

Duas camadas. (1) As REGRAS e a presença/cadência, importando o módulo e passando dados escritos aqui à mão (nada é calculado do que o script classifica). (2) A rodada INTEIRA como o launchd a roda: o script real num
subprocesso, com um funil falso (JSON fixo), um `bd` e um `notify` falsos que gravam o que receberam, e os arquivos de entrada (ritmo, fila, override) numa pasta temporária.

O que cada grupo trava, e por quê:
  - os TRÊS estados de cada regra (anomalia · ok · não medido): «não medido» nunca acorda ninguém e nunca vira ok (célula sem valor, hora parcial, rótulo ilegível, arquivo ausente/velho/torto);
  - presença: só evidência positiva de «Athos no notebook» vale `ativo`; override manual vence e vence só até o `ate`;
  - cadência: ausente mede mais, ativo/sem saber mede de hora em hora, fila só de P2 espaça;
  - efeitos: anomalia → 1 bead + 1 notify; a mesma anomalia não repete antes de 3 h; notify que falha NÃO conta como avisado; funil que falha é rodada CEGA (rc 1 + aviso), não «tudo certo»; `--dry-run` não escreve nada;
  - resumo do dia: 1 por dia, a partir das 21 h locais.

Rodar: `python3 -B -I .gascity-gastown-hq/scripts/test_production_checkin.py`.
"""
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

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


def funil(horas, recursos=None, vagas=None):
    d = {"versao": 1, "horas": horas, "dias": [], "agora": {"vagas": vagas or {}}}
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
        a = PC.regra_maquina_cheia(funil([], rec_ok(mini16=serie(50.0, 91.5))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "anomalia")

    def test_pico_antigo_ja_baixou_nao_e_anomalia(self):
        a = PC.regra_maquina_cheia(funil([], rec_ok(mini16=serie(95.0, 60.0))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")

    def test_cpu_alta_nao_conta(self):
        # a série de CPU do `rec_ok` é 99% o dia todo: o mini fica assim trabalhando
        a = PC.regra_maquina_cheia(funil([], rec_ok(mini16=serie(40.0, 41.0))), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")

    def test_host_sem_leitura_e_citado_mas_nao_derruba_os_medidos(self):
        r = rec_ok(mini16=serie(40.0))
        r["hosts"]["hetzner"] = {"estado": "sem_leitura"}
        a = PC.regra_maquina_cheia(funil([], r), 400.0)
        self.assertEqual(estados(a)["maquina_cheia"], "ok")
        self.assertIn("hetzner", [x for x in a if x["kind"] == "maquina_cheia"][0]["texto"])

    def test_nenhuma_maquina_lida_e_nao_medido(self):
        r = {"estado": "ok", "hosts": {"mini16": {"estado": "sem_leitura"}}}
        self.assertEqual(estados(PC.regra_maquina_cheia(funil([], r), 400.0))["maquina_cheia"], "nao_medido")

    def test_recursos_ausente_ou_ilegivel_e_nao_medido(self):
        for r in (None, {"estado": "ausente", "hosts": {}}, {"estado": "ilegivel"}, {"estado": "ok", "hosts": "torto"}):
            with self.subTest(r=r):
                self.assertEqual(estados(PC.regra_maquina_cheia(funil([], r), 400.0))["maquina_cheia"], "nao_medido")

    def test_disco(self):
        self.assertEqual(estados(PC.regra_maquina_cheia(funil([]), 5.9))["disco_baixo"], "anomalia")
        self.assertEqual(estados(PC.regra_maquina_cheia(funil([]), 6.0))["disco_baixo"], "ok")
        self.assertEqual(estados(PC.regra_maquina_cheia(funil([]), None))["disco_baixo"], "nao_medido")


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
        for torta in ({"usado_pct": None, "decorrido_pct": 10}, {"usado_pct": "90", "decorrido_pct": 10}, {"usado_pct": 130, "decorrido_pct": 10}, {"usado_pct": True, "decorrido_pct": 10}, "x"):
            with self.subTest(torta=torta):
                self.assertEqual(PC.regra_ritmo("ok", self.pace({"a": torta}), AGORA)[0]["estado"], "nao_medido")

    def test_uma_conta_torta_nao_esconde_uma_fora_do_ritmo(self):
        a = PC.regra_ritmo("ok", self.pace({"a": {"usado_pct": None, "decorrido_pct": 10}, "b": {"usado_pct": 90, "decorrido_pct": 10}}), AGORA)[0]
        self.assertEqual(a["estado"], "anomalia")


class Presenca(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.ssh = os.path.join(self.tmp.name, "session-ssh.json")
        self.ov = os.path.join(self.tmp.name, "override")
        with open(self.ssh, "w") as f:
            json.dump({"hosts": {"hetzner": {"cap": 10}, "mbp": {"cap": 4, "presence_gate": True}, "mini16": {"cap": 3, "presence_gate": False}}}, f)
        PC.SSH_CONFIG, PC.OVERRIDE_FILE = self.ssh, self.ov

    def vagas(self, estado, nota=""):
        return funil([], vagas={"mbp": {"estado": estado, "nota": nota}})

    def test_athos_no_notebook_com_motivo_positivo_e_ativo(self):
        for why in ("input_recente", "tela_em_uso", "forcado"):
            with self.subTest(why=why):
                self.assertEqual(PC.presenca(self.vagas("fora_da_janela", f"Athos está no MBP (presença=uso, motivo={why})"), AGORA)[0], "ativo")

    def test_motivo_que_nao_e_positivo_e_nao_sei(self):
        for why in ("ilegivel:tela", "bloqueada", "ocioso", "inventado"):
            with self.subTest(why=why):
                self.assertEqual(PC.presenca(self.vagas("fora_da_janela", f"Athos está no MBP (presença=uso, motivo={why})"), AGORA)[0], "nao_sei")

    def test_notebook_aberto_e_medido_e_ausente(self):
        self.assertEqual(PC.presenca(self.vagas("ok"), AGORA)[0], "ausente")

    def test_notebook_nao_medido_ou_fechado_e_nao_sei(self):
        for e in ("nao_medido", "fechada", "x"):
            with self.subTest(e=e):
                self.assertEqual(PC.presenca(self.vagas(e), AGORA)[0], "nao_sei")

    def test_sem_veredito_do_notebook_e_nao_sei(self):
        self.assertEqual(PC.presenca(funil([]), AGORA)[0], "nao_sei")
        self.assertEqual(PC.presenca(None, AGORA)[0], "nao_sei")

    def test_config_ausente_ou_torta_nao_chuta_mbp(self):
        os.remove(self.ssh)
        self.assertEqual(PC.presenca(self.vagas("ok"), AGORA)[0], "nao_sei")
        with open(self.ssh, "w") as f:
            f.write("{torto")
        self.assertEqual(PC.presenca(self.vagas("ok"), AGORA)[0], "nao_sei")

    def test_override_vale_ate_o_ate_e_vence_o_notebook(self):
        with open(self.ov, "w") as f:
            json.dump({"estado": "ausente", "ate": AGORA + 60}, f)
        self.assertEqual(PC.presenca(self.vagas("fora_da_janela", "Athos está no MBP (presença=uso, motivo=input_recente)"), AGORA)[0], "ausente")
        self.assertEqual(PC.presenca(self.vagas("ok"), AGORA + 61)[0], "ausente")  # vencido: volta ao notebook, que diz ausente
        self.assertEqual(PC.presenca(self.vagas("fora_da_janela", "Athos está no MBP (presença=uso, motivo=input_recente)"), AGORA + 61)[0], "ativo")

    def test_override_torto_e_ignorado_e_avisa(self):
        for conteudo in ("{torto", json.dumps({"estado": "talvez", "ate": AGORA + 60}), json.dumps({"estado": "ativo"}), json.dumps([1])):
            with self.subTest(conteudo=conteudo):
                with open(self.ov, "w") as f:
                    f.write(conteudo)
                est, why = PC.presenca(self.vagas("ok"), AGORA)
                self.assertEqual(est, "ausente")  # o notebook decide
                self.assertIn("override de presença", why)  # o torto não some em silêncio: a presença diz que o ignorou


class Cadencia(unittest.TestCase):
    def test_matriz(self):
        self.assertEqual(PC.cadencia_min("ausente", False), 20)
        self.assertEqual(PC.cadencia_min("ativo", False), 60)
        self.assertEqual(PC.cadencia_min("nao_sei", False), 60)
        self.assertEqual(PC.cadencia_min("ausente", True), 120)  # fila só de P2: espaçada mesmo com o Athos fora
        self.assertEqual(PC.cadencia_min("ativo", True), 120)
        self.assertEqual(PC.cadencia_min("ausente", None), 20)   # «não sei» da fila não espaça

    def fila(self, prioridades, gerado=AGORA - 60, ttl=1800):
        t = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(gerado))
        return {"generated_at": t, "ttl_seconds": ttl, "items": [{"id": f"x{i}", "priority": p} for i, p in enumerate(prioridades)]}

    def com_fila(self, d):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        p = os.path.join(tmp.name, "q.json")
        with open(p, "w") as f:
            f.write(d if isinstance(d, str) else json.dumps(d))
        PC.QUEUE_FILE = p
        return PC.fila_so_p2(AGORA)

    def test_so_p2_ou_pior(self):
        self.assertTrue(self.com_fila(self.fila(["2", "3", "4"])))
        self.assertTrue(self.com_fila(self.fila([2, 3])))

    def test_tem_p0_ou_p1(self):
        self.assertFalse(self.com_fila(self.fila(["3", "1", "3"])))
        self.assertFalse(self.com_fila(self.fila(["0"])))

    def test_fila_vazia_nao_e_so_p2(self):
        self.assertFalse(self.com_fila(self.fila([])))

    def test_horario_de_verao_nao_envelhece_a_fila(self):
        # julho de 2027 em Nova York (EDT): o `generated_at` UTC de 60 s atrás é fresco, não de 1 h atrás
        antes = os.environ.get("TZ")
        os.environ["TZ"] = "America/New_York"
        time.tzset()
        try:
            verao = 1_815_000_000.0
            self.assertEqual(time.localtime(verao).tm_isdst, 1)
            tmp = tempfile.TemporaryDirectory()
            self.addCleanup(tmp.cleanup)
            p = os.path.join(tmp.name, "q.json")
            with open(p, "w") as f:
                json.dump(self.fila(["3"], gerado=verao - 60), f)
            PC.QUEUE_FILE = p
            self.assertTrue(PC.fila_so_p2(verao))
        finally:
            if antes is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = antes
            time.tzset()

    def test_nao_sei(self):
        self.assertIsNone(self.com_fila("{torto"))
        self.assertIsNone(self.com_fila(self.fila(["3"], gerado=AGORA - 3600)))      # arquivo velho (ttl vencido)
        self.assertIsNone(self.com_fila(self.fila(["3", "sem"])))                     # um item sem prioridade legível
        self.assertIsNone(self.com_fila({"items": "x", "generated_at": "2026-01-01T00:00:00Z"}))
        PC.QUEUE_FILE = "/nao/existe/q.json"
        self.assertIsNone(PC.fila_so_p2(AGORA))


# ------------------------------------------------------------------ a rodada inteira (subprocesso)

BD_FALSO = """#!/bin/sh
# registra a chamada; `list` devolve o que PCI_TEST_LIST diz; `create` devolve um id; PCI_TEST_BD_RC força o rc de tudo
printf '%s\n' "$*" | tr '\n' ' ' >> "$PCI_TEST_DIR/bd.log"; echo >> "$PCI_TEST_DIR/bd.log"
[ -n "$PCI_TEST_BD_RC" ] && exit "$PCI_TEST_BD_RC"
case " $* " in
  *" list "*) echo "${PCI_TEST_LIST:-[]}" ;;
  *" create "*) echo "ga-teste1" ;;
esac
exit 0
"""
NOTIFY_FALSO = """#!/bin/sh
echo "$@" >> "$PCI_TEST_DIR/notify.log"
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
            "PCI_PACE_FILE": os.path.join(self.d, "pace.json"), "PCI_QUEUE_FILE": os.path.join(self.d, "fila.json"),
            "PCI_OVERRIDE_FILE": os.path.join(self.d, "override"), "PCI_SSH_CONFIG": os.path.join(self.d, "ssh.json"),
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
        rc, res, _ = self.rodar("--force", agora=AGORA + 3 * 3600 + 1)
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertEqual(len(self.log("notify.log")), 2)

    def test_anomalia_que_persiste_comenta_a_bead_aberta_em_vez_de_criar_outra(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, _ = self.rodar("--force", PCI_TEST_LIST=json.dumps([{"id": "ga-aberta"}]))
        self.assertEqual(rc, 0, res)
        bd = self.log("bd.log")
        self.assertFalse([l for l in bd if " create " in f" {l} "])
        self.assertTrue([l for l in bd if " comment ga-aberta " in f" {l} "])

    def test_notify_que_falha_nao_conta_como_avisado(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, err = self.rodar("--force", agora=AGORA, PCI_TEST_NOTIFY_RC="7")
        self.assertIn("notify falhou", err)
        self.assertIsNone(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"])
        rc, res, _ = self.rodar("--force", agora=AGORA + 60)  # notify de volta: repete já na rodada seguinte
        self.assertEqual(res["avisar_agora"], ["zero_mergeadas"])
        self.assertEqual(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"], AGORA + 60)

    def test_bd_que_falha_nao_marca_avisado_e_repete(self):
        self.escrever_funil(funil([hora("2026-12-18T15", merg=0)]))
        rc, res, _ = self.rodar("--force", agora=AGORA, PCI_TEST_BD_RC="1")
        self.assertIsNone(res["bead"])
        self.assertEqual(self.log("notify.log"), [])
        self.assertIsNone(self.estado()["anomalias"]["zero_mergeadas"]["ultimo_aviso"])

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
        rc, res, _ = self.rodar(agora=AGORA + 5 * 60)  # presença «não sei» → 60 min
        self.assertFalse(res["rodou"])
        self.assertEqual(len(self.log("funil.log")), n)
        rc, res, _ = self.rodar(agora=AGORA + 61 * 60)
        self.assertTrue(res["rodou"])

    def test_ausente_mede_a_cada_20_min(self):
        with open(os.path.join(self.d, "override"), "w") as f:
            json.dump({"estado": "ausente", "ate": AGORA + 86400}, f)
        self.rodar("--force", agora=AGORA)
        self.assertFalse(self.rodar(agora=AGORA + 19 * 60)[1]["rodou"])
        self.assertTrue(self.rodar(agora=AGORA + 21 * 60)[1]["rodou"])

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

    def test_limitador_fora_do_ritmo_acorda(self):
        with open(os.path.join(self.d, "pace.json"), "w") as f:
            json.dump({"gerado_em": time.time(), "contas": {"a": {"usado_pct": 80, "decorrido_pct": 30}}}, f)
        rc, res, _ = self.rodar("--force")
        self.assertEqual(res["avisar_agora"], ["conta_fora_do_ritmo"])

    def test_uso_errado_sai_com_2(self):
        self.assertEqual(self.rodar("--nao-existe")[0], 2)


class Resumo(unittest.TestCase):
    def setUp(self):
        Rodada.setUp(self)  # reaproveita o cenário
        self.addCleanup(self.tmp.cleanup)

    rodar, log, estado, escrever_funil = Rodada.rodar, Rodada.log, Rodada.estado, Rodada.escrever_funil

    def epoch_local(self, hh):
        t = time.localtime(AGORA)
        return time.mktime((t.tm_year, t.tm_mon, t.tm_mday, hh, 30, 0, 0, 0, -1))

    def test_resumo_so_depois_das_21h_e_uma_vez_por_dia(self):
        self.rodar("--force", agora=self.epoch_local(15))
        self.assertEqual(self.log("notify.log"), [])
        rc, res, _ = self.rodar(agora=self.epoch_local(21))  # o resumo pendente fura a cadência
        self.assertTrue(res["rodou"])
        self.assertIn("resumo", res)
        self.assertEqual(len(self.log("notify.log")), 1)
        self.assertIn("Resumo do dia", self.log("notify.log")[0])
        rc, res, _ = self.rodar("--force", agora=self.epoch_local(22))
        self.assertNotIn("resumo", res)
        self.assertEqual(len(self.log("notify.log")), 1)

    def test_resumo_cujo_notify_falha_repete(self):
        self.rodar("--force", agora=self.epoch_local(21), PCI_TEST_NOTIFY_RC="3")
        self.assertNotIn("resumo_dia", self.estado())
        self.rodar("--force", agora=self.epoch_local(22))
        self.assertIn("resumo_dia", self.estado())


if __name__ == "__main__":
    unittest.main(verbosity=1)
