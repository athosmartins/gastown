#!/usr/bin/env python3
"""test_esteira_destravador.py (ga-hh035n2): suíte hermética de scripts/esteira-destravador.py e dos arquivos que o cercam. Cidade, HOME, estado e relógio (ESTEIRA_NOW) são de mentira; o painel é um servidor HTTP de verdade (porta efêmera) servindo o /api/data que o daemon serve; gc e bd são executáveis falsos que gravam o argv de cada chamada, então «não disparou» se prova olhando as chamadas.
`python3 -I scripts/test_esteira_destravador.py` (3.11+ para os testes de TOML). ED_UNDER_TEST=<cópia do script ao lado dos irmãos> roda a suíte contra um mutante."""
import fcntl, importlib.util, json, os, plistlib, re, shutil, subprocess, sys, tempfile, threading, time, unittest  # noqa: E401
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

try:
    import tomllib
except ImportError:  # pragma: no cover - python < 3.11
    tomllib = None

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")
HQ, PACK = os.path.dirname(HERE), os.path.join(os.path.dirname(HERE), "packs", "town-deltas")
FAKE = '''#!/usr/bin/env python3
import json, os, sys
d, n = os.environ["FAKE_DIR"], os.path.basename(sys.argv[0])
with open(os.path.join(d, "calls.jsonl"), "a") as f:
    f.write(json.dumps([n] + sys.argv[1:]) + "\\n")
p = os.path.join(d, "rc." + n)
sys.exit(int(open(p).read()) if os.path.exists(p) else 0)
'''
GC_QUE_ABRE_UM_START = '''#!/usr/bin/env python3
import json, os
p = os.path.join(os.environ["GC_CITY_PATH"], ".gc", "esteira", "state.json")
d = json.load(open(p))
d["last_start"] = int(os.environ["ESTEIRA_NOW"]) - 60  # um dog abriu a rodada enquanto o `gc order run` ainda rodava
json.dump(d, open(p, "w"))
'''
CHAVES = {"aprovadas": "story:approved", "travadas": "story:travada", "triagem": "esteira:auto", "suavez": "sua:vez"}
PREF = {"aprovadas": "ga", "travadas": "wa", "triagem": "ps", "suavez": "ga"}


class Painel:
    """O daemon do painel: GET /api/data devolve `payload` (ou `body` cru, ou `status` != 200)."""

    def __init__(self):
        self.payload, self.status, self.body, fora = {}, 200, None, self

        class H(BaseHTTPRequestHandler):
            def do_GET(h):
                h.send_response(fora.status if h.path == "/api/data" else 404)
                h.end_headers()
                h.wfile.write(fora.body if fora.body is not None else json.dumps(fora.payload).encode())

            def log_message(h, *a):
                pass

        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = "http://127.0.0.1:%d" % self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True).start()

    def close(self):
        self.srv.shutdown()
        self.srv.server_close()


class World:
    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="esteira-")
        self.city, self.home, self.fake = (os.path.join(self.tmp, d) for d in ("city", "home", "fake"))
        for d in (os.path.join(self.city, ".gc"), os.path.join(self.home, ".gc"), self.fake):
            os.makedirs(d)
        for n in ("gc", "bd"):
            self.escreve(os.path.join(self.fake, n), FAKE, 0o755)
        self.escreve(os.path.join(self.city, "city.toml"), '[workspace]\nname = "hq"\n\n[[rigs]]\nname = "whatsapp_automation"\nprefix = "wa"\n\n[[rigs]]\nname = "sem_caminho"\nprefix = "zz"\n')
        self.escreve(os.path.join(self.city, ".gc", "site.toml"), '[[rigs]]\nname = "whatsapp_automation"\npath = "/rigs/wa"\n')
        self.now, self.painel = int(time.time()), Painel()
        self.estado_dir = os.path.join(self.city, ".gc", "esteira")
        self.lease, self.off = os.path.join(self.estado_dir, "rodada.lock"), os.path.join(self.city, ".gc", "esteira.off")
        self.publicar()

    @staticmethod
    def escreve(caminho, texto, modo=0o644):
        os.makedirs(os.path.dirname(caminho), exist_ok=True)
        with open(caminho, "w") as f:
            f.write(texto)
        os.chmod(caminho, modo)

    def close(self):
        self.painel.close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def publicar(self, rh=None, restaurado=None, hora=None, quadro=None, **n):
        c = dict(dict(aprovadas=12, travadas=214, triagem=40, suavez=9), **n)
        self.painel.payload = {"board": quadro if quadro is not None else {CHAVES[k]: [{"id": "%s-%s%d" % (PREF[k], k[:3], i), "title": "T  %s\t%d" % (k, i)} for i in range(v)] for k, v in c.items()},
                               "rig_health": rh or {}, "restaurado_de": restaurado, "refreshed_at": hora or time.strftime("%Y-%m-%d %H:%M", time.gmtime(self.now - 3 * 3600 - 30))}

    def fila(self, count, idade=120, ttl=1800, **cru):
        itens = [{"id": "ga-%d" % i} for i in range(count)] if isinstance(count, int) and 0 <= count <= 1000 else []  # o Pilot grava count = len(items), e o arquivo de mentira também; count negativo ou acima de 1000 (os casos de count torto) fica sem itens, nunca uma lista gigante
        d = dict({"generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.now - idade)), "ttl_seconds": ttl, "count": count, "items": itens}, **cru)
        self.escreve(os.path.join(self.home, ".gc", "pilot-dispatchable.json"), json.dumps(d))

    def estado(self, **kw):
        self.escreve(os.path.join(self.estado_dir, "state.json"), json.dumps(kw))

    def le_estado(self):
        with open(os.path.join(self.estado_dir, "state.json")) as f:
            return json.load(f)

    def lease_velha(self, inicio, idade):
        self.escreve(os.path.join(self.lease, "info.json"), json.dumps({"inicio": inicio, "usados": 0}))
        os.utime(self.lease, (self.now - idade, self.now - idade))

    def env(self, **extra):
        e = dict(os.environ, GC_CITY_PATH=self.city, HOME=self.home, ESTEIRA_NOW=str(self.now), ESTEIRA_PAINEL_URL=self.painel.url, FAKE_DIR=self.fake, ESTEIRA_GC=os.path.join(self.fake, "gc"), ESTEIRA_BD=os.path.join(self.fake, "bd"))
        e.update({k: str(v) for k, v in extra.items()})
        return e

    def run(self, *args, **extra):
        p = subprocess.run([sys.executable, "-I", SUT] + list(args), env=self.env(**extra), capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout, p.stderr

    def mod(self):
        with mock.patch.dict(os.environ, self.env()):
            m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("ed", SUT))
            m.__spec__.loader.exec_module(m)
        return m

    def chamadas(self, nome):
        try:
            with open(os.path.join(self.fake, "calls.jsonl")) as f:
                return [c for c in map(json.loads, f) if c[0] == nome]
        except FileNotFoundError:
            return []

    def avanca(self, s):
        self.now += s
        self.publicar()

    def abrir(self, *args, **extra):
        rc, out, _ = self.run("start", *args, **extra)
        assert rc == 0, out
        return str(self.now)


class Base(unittest.TestCase):
    def setUp(self):
        self.w = World()
        self.addCleanup(lambda: self.w.close())  # fecha o mundo de QUANDO o teste acabou: novo() troca o mundo no meio de um teste

    def novo(self):
        self.w.close()
        self.w = World()

    @staticmethod
    def ids(out):
        return [ln.split("\t")[0] for ln in out.splitlines()]


class TestPuras(Base):
    def test_decidir(self):
        n, d = self.w.now, self.w.mod().decidir
        E = lambda **kw: dict(dict(last_start=0, last_fire=0, last_try=0), **kw)  # noqa: E731
        for rotulo, fila, lease, est, esperado in (
                ("19 dispara", 19, "livre", E(), "disparar"), ("20 espera", 20, "livre", E(), "esperar"), ("0 é fila vazia de verdade, não «não sei»", 0, "livre", E(), "disparar"), ("desconhecida", None, "livre", E(), "esperar"),
                ("lease ativa", 5, "ativa", E(), "esperar"), ("lease ilegível", 5, "ilegivel", E(), "esperar"), ("lease velha", 5, "velha", E(), "disparar"),
                ("start há 3599 s", 5, "livre", E(last_start=n - 3599), "esperar"), ("start há 3600 s", 5, "livre", E(last_start=n - 3600), "disparar"), ("disparo há 3599 s", 5, "livre", E(last_fire=n - 3599), "esperar"),
                ("disparo há 3600 s", 5, "livre", E(last_fire=n - 3600), "disparar"), ("tentativa há 899 s", 5, "livre", E(last_try=n - 899), "esperar"), ("tentativa há 900 s", 5, "livre", E(last_try=n - 900), "disparar")):
            with self.subTest(rotulo):
                self.assertEqual(d(n, fila, est, lease)[0], esperado)

    def test_ler_fila(self):
        m = self.w.mod()
        for rotulo, kw, esperado in (("fresco com 14", dict(count=14), 14), ("fresco com 0", dict(count=0), 0), ("no limite do ttl", dict(count=3, idade=1800), 3), ("um segundo além do ttl", dict(count=3, idade=1801), None),
                                     ("do futuro", dict(count=3, idade=-301), None), ("bool", dict(count=True), None), ("negativo", dict(count=-1), None), ("tamanho absurdo", dict(count=10 ** 9), None),
                                     ("sem itens", dict(count=3, items="x"), None), ("ttl zero", dict(count=3, ttl=0), None), ("ttl bool", dict(count=3, ttl=True), None),
                                     ("count maior que os itens", dict(count=3, items=[{}] * 2), None), ("count menor que os itens", dict(count=2, items=[{}] * 3), None), ("count 0 com um item", dict(count=0, items=[{}]), None),
                                     ("itens nulo", dict(count=3, items=None), None)):  # count e len(items) discordando: nenhum dos dois vale; e o tipo de items se olha ANTES de contar (len(None) levantaria)
            with self.subTest(rotulo):
                self.w.fila(**kw)
                self.assertEqual(m.ler_fila(self.w.now)[0], esperado)
        caminho = os.path.join(self.w.home, ".gc", "pilot-dispatchable.json")
        os.remove(caminho)
        self.assertIn("ausente", m.ler_fila(self.w.now)[1])
        for texto in ("{not json", "[1, 2]", '{"count": 3}', '{"count": 3, "ttl_seconds": 9, "items": [], "generated_at": "ontem"}'):
            with self.subTest(texto):
                self.w.escreve(caminho, texto)
                self.assertIsNone(m.ler_fila(self.w.now)[0])

    def test_ler_painel(self):
        m, n = self.w.mod(), self.w.now
        p, erro = m.ler_painel(n)
        self.assertEqual((erro, p["parcial"], p["hora"], m.contagem(p)), (None, [], time.strftime("%H:%M", time.gmtime(n - 3 * 3600 - 30)), dict(aprovadas=12, travadas=214, triagem=40, suavez=9)))
        self.w.publicar(rh={"hq": {"status": "partial"}, "wa": {"status": "down"}, "ok": {"status": "up"}})
        self.assertEqual(m.ler_painel(n)[0]["parcial"], ["hq", "wa"])
        self.w.publicar(aprovadas=0, travadas=0, triagem=0, suavez=0)
        self.assertEqual(m.contagem(m.ler_painel(n)[0]), dict(aprovadas=0, travadas=0, triagem=0, suavez=0))  # quadro vazio de verdade, sem bucket fora do ar
        self.w.publicar(quadro={"story:approved": [{"id": "ga-1"}], "story:travada": []})
        self.assertEqual(m.contagem(m.ler_painel(n)[0]), dict(aprovadas=1, travadas=0, triagem=None, suavez=None))  # coluna ausente: não medida, não 0
        for rotulo, ajuste in (("quadro vazio", lambda: self.w.publicar(quadro={})), ("restaurado do disco", lambda: self.w.publicar(restaurado="09:40")), ("medido há 21 min", lambda: self.w.publicar(hora=time.strftime("%Y-%m-%d %H:%M", time.gmtime(n - 3 * 3600 - 1260)))),
                               ("sem refreshed_at", lambda: self.w.publicar(hora="ontem")), ("medido no futuro", lambda: self.w.publicar(hora=time.strftime("%Y-%m-%d %H:%M", time.gmtime(n - 3 * 3600 + 600)))), ("tudo zero com bucket fora do ar", lambda: self.w.publicar(rh={"hq": {"status": "down"}}, aprovadas=0, travadas=0, triagem=0, suavez=0))):
            with self.subTest(rotulo):
                ajuste()
                self.assertIsNone(m.ler_painel(n)[0])
        na = n - n % 60  # no minuto cheio: refreshed_at tem granularidade de minuto, só assim a idade é exatamente 1200 s
        self.w.publicar(hora=time.strftime("%Y-%m-%d %H:%M", time.gmtime(na - 3 * 3600 - 1200)))
        self.assertIsNotNone(m.ler_painel(na)[0])  # exatamente no limite ainda vale
        self.w.publicar()
        for body, status in ((b"{not json", 200), (None, 500)):
            self.w.painel.body, self.w.painel.status = body, status
            self.assertIn("não respondeu", m.ler_painel(n)[1])
        self.w.painel.close()
        self.assertIn("não respondeu", m.ler_painel(n)[1])
        self.w.painel = Painel()


class TestGatilho(Base):
    def gc(self):
        return self.w.chamadas("gc")

    def test_dispara_so_quando_deve(self):
        w = lambda: self.w  # noqa: E731
        for rotulo, prepara, n_gc in (
                ("fila 14", lambda: w().fila(14), 1), ("fila 20", lambda: w().fila(20), 0), ("sem arquivo da fila", lambda: None, 0), ("arquivo velho", lambda: w().fila(3, idade=1801), 0), ("count que não bate com os itens", lambda: w().fila(3, items=[]), 0),
                ("rodada ativa", lambda: (w().fila(3), w().lease_velha(1, 10)), 0), ("lease morta", lambda: (w().fila(3), w().lease_velha(1, 5401)), 1),
                ("rodada recente", lambda: (w().fila(3), w().estado(last_start=w().now - 3599)), 0), ("tentativa recente", lambda: (w().fila(3), w().estado(last_try=w().now - 899)), 0),
                ("desligada", lambda: (w().fila(3), w().escreve(w().off, "")), 0), ("trava do gatilho fresca", lambda: (w().fila(3), os.makedirs(os.path.join(w().estado_dir, "gatilho.lock"))), 0),
                ("trava do gatilho de quem morreu", lambda: (w().fila(3), os.makedirs(os.path.join(w().estado_dir, "gatilho.lock")), os.utime(os.path.join(w().estado_dir, "gatilho.lock"), (w().now - 601,) * 2)), 1)):
            with self.subTest(rotulo):
                self.novo()
                prepara()
                rc = self.w.run("gatilho")[0]
                self.assertEqual((rc, self.gc()), (0, [["gc", "--city", self.w.city, "order", "run", "esteira-destravador"]] * n_gc))
                self.assertFalse(os.path.exists(os.path.join(self.w.estado_dir, "gatilho.lock")) and n_gc)  # a trava do próprio gatilho é solta ao sair

    def test_disparo_grava_o_estado(self):
        self.w.fila(14)
        self.w.run("gatilho")
        e = self.w.le_estado()
        self.assertEqual((e["last_fire"], e["last_try"]), (self.w.now, self.w.now))

    def test_falha_do_disparo_e_nova_tentativa(self):
        self.w.fila(3), self.w.escreve(os.path.join(self.w.fake, "rc.gc"), "1")
        self.assertEqual(self.w.run("gatilho")[0], 1)  # rc 1: o order sai com falha e o order-exec-failure-watchdog o vê
        e = self.w.le_estado()
        self.assertEqual((e["last_fire"], e["last_try"]), (0, self.w.now))
        self.w.avanca(899), self.w.fila(3)
        self.w.run("gatilho")
        self.assertEqual(len(self.gc()), 1)
        self.w.avanca(1), self.w.fila(3)
        self.assertEqual((self.w.run("gatilho")[0], len(self.gc())), (1, 2))

    def test_gc_inexistente_e_falha_nao_silencio(self):
        self.w.fila(3)
        self.assertEqual(self.w.run("gatilho", ESTEIRA_GC="/nonexistent/gc")[0], 1)

    def test_estado_ilegivel_fica_inerte(self):
        self.w.fila(3)
        for texto in ("{not json", '{"last_start": "ontem"}', '{"last_try": true}', "[]"):
            with self.subTest(texto):
                self.w.escreve(os.path.join(self.w.estado_dir, "state.json"), texto)
                self.assertEqual((self.w.run("gatilho")[0], self.gc()), (2, []))

    def test_aviso_de_disparo_sem_start(self):
        for idade, avisa in ((1801, True), (1800, False)):  # dentro da janela em que o dog ainda pode pegar o wisp, nada a avisar
            self.novo()
            self.w.fila(30), self.w.estado(last_fire=self.w.now - idade)
            self.w.run("gatilho")
            with open(os.path.join(self.w.city, ".gc", "logs", "esteira-destravador.log")) as f:
                self.assertEqual("disparo de 30 min atrás sem start" in f.read(), avisa, idade)


class TestRodada(Base):
    def test_start_abre_a_rodada(self):
        rc, out, _ = self.w.run("start")
        self.assertEqual(rc, 0)
        for trecho in ("RODADA=%d gatilho=tempo" % self.w.now, "ANTES  aprovadas=12 travadas=214 triagem=40 suavez=9  (painel ", "TETO   30 beads"):
            self.assertIn(trecho, out)
        self.assertEqual((os.path.isdir(self.w.lease), self.w.le_estado()["last_start"]), (True, self.w.now))

    def test_start_mostra_a_fila_do_pilot_ou_diz_que_nao_sabe(self):
        for rotulo, prepara, linha, gravada in (("fila 14", lambda: self.w.fila(14), "FILA   pilot=14 (meta >= 20)", 14), ("sem arquivo", lambda: None, "FILA   pilot=? (meta >= 20)", None),
                                                ("count que não bate com os itens", lambda: self.w.fila(30, items=[]), "FILA   pilot=? (meta >= 20)", None)):
            with self.subTest(rotulo):
                self.novo()
                prepara()
                rc, out, _ = self.w.run("start")
                with open(os.path.join(self.w.lease, "info.json")) as f:
                    self.assertEqual((rc, linha in out, json.load(f)["fila"]), (0, True, gravada))  # a linha do dog e o que o relatório da rodada repete: «não sei» nunca vira número

    def test_start_recusas_e_o_que_nao_deixam_para_tras(self):
        w = lambda: self.w  # noqa: E731
        for rotulo, prepara, rc, lease in (
                ("desligada", lambda: w().escreve(w().off, ""), 3, False), ("painel fora", lambda: setattr(w().painel, "status", 500), 6, False), ("rodada recente (2699 s)", lambda: w().estado(last_start=w().now - 2699), 8, False),
                ("no intervalo exato (2700 s)", lambda: w().estado(last_start=w().now - 2700), 0, True), ("lease ainda viva (5400 s)", lambda: w().lease_velha(1, 5400), 4, True), ("lease morta (5401 s)", lambda: w().lease_velha(1, 5401), 0, True),
                ("estado ilegível: segue e conserta", lambda: w().escreve(os.path.join(w().estado_dir, "state.json"), "{not json"), 0, True)):
            with self.subTest(rotulo):
                self.novo()
                prepara()
                self.assertEqual((self.w.run("start")[0], os.path.isdir(self.w.lease)), (rc, lease))
        self.novo()
        self.w.abrir()
        self.assertEqual(self.w.run("start")[0], 8)
        rc, out, _ = self.w.run("start", "--forcar")
        self.assertEqual((rc, "OUTRA RODADA ATIVA" in out), (4, True))

    def test_start_que_nao_consegue_gravar_devolve_a_lease(self):
        os.makedirs(os.path.join(self.w.estado_dir, "state.json"))  # um diretório onde devia haver o arquivo: ler e gravar falham (IsADirectoryError)
        rc, out, _ = self.w.run("start")
        self.assertEqual((rc, os.path.exists(self.w.lease), "não consegui gravar" in out), (2, False, True))

    def test_start_rouba_lease_morta_e_avisa(self):
        self.w.lease_velha(1234, 5401)
        rc, out, _ = self.w.run("start")
        self.assertEqual(rc, 0)
        self.assertIn("a rodada anterior (início 1234) não fechou", out)
        with open(os.path.join(self.w.lease, "info.json")) as f:
            self.assertEqual(json.load(f)["anterior_sem_fim"], 1234)

    def test_so_um_de_varios_starts_simultaneos_abre(self):
        ps = [subprocess.Popen([sys.executable, "-I", SUT, "start", "--forcar"], env=self.w.env(), stdout=subprocess.PIPE, text=True) for _ in range(4)]
        self.assertEqual(sorted((p.communicate(), p.returncode)[1] for p in ps), [0, 4, 4, 4])

    def test_quem_abriu_a_rodada(self):
        for rotulo, estado, args, esperado in (("disparo há 1800 s", dict(last_fire=-1800), (), "fila"), ("disparo há 1801 s", dict(last_fire=-1801), (), "tempo"), ("manual", {}, ("--manual",), "manual"),
                                               ("do relógio, há 1800 s", dict(last_fire=-1800, por="relogio"), (), "relogio"), ("do relógio, há 1801 s", dict(last_fire=-1801, por="relogio"), (), "tempo"), ("rótulo torto", dict(last_fire=-60, por=7), (), "fila"),
                                               ("disparo que um start já atendeu", dict(last_fire=-600, last_start=-300, por="relogio"), ("--forcar",), "tempo")):
            with self.subTest(rotulo):
                self.novo()
                self.w.estado(**{k: self.w.now + v if k != "por" else v for k, v in estado.items()})
                self.assertIn("gatilho=" + esperado, self.w.run("start", *args)[1])

    def test_lote_exige_a_rodada_certa(self):
        self.assertEqual(self.w.run("lote", "travadas", "--rodada", "1")[0], 5)  # sem lease
        r = self.w.abrir()
        for rotulo, args, rc in (("rodada trocada", ("travadas", "--rodada", "999"), 5), ("sem --rodada", ("travadas",), 64), ("coluna que não é de lote", ("aprovadas", "--rodada", r), 64),
                                 ("N que não é número", ("travadas", "x", "--rodada", r), 64), ("sem coluna", ("--rodada", r), 64), ("posicional a mais", ("travadas", "3", "9", "--rodada", r), 64), ("opção desconhecida", ("travadas", "--rodada", r, "--nao-existe"), 64)):
            with self.subTest(rotulo):
                self.assertEqual(self.w.run("lote", *args)[0], rc)

    def test_lote_formato_stores_e_titulo(self):
        r = self.w.abrir()
        self.assertEqual(self.w.run("lote", "travadas", "2", "--rodada", r)[1], "wa-tra0\t/rigs/wa\tT travadas 0\nwa-tra1\t/rigs/wa\tT travadas 1\n")
        self.assertEqual(self.w.run("lote", "triagem", "1", "--rodada", r)[1], "ps-tri0\t?\tT triagem 0\n")  # prefixo que não resolve: «?», nunca um chute
        self.assertEqual(self.w.run("lote", "suavez", "1", "--rodada", r)[1], "ga-sua0\t%s\tT suavez 0\n" % self.w.city)

    def test_lote_teto_sem_repeticao_e_renova_a_lease(self):
        r = self.w.abrir()
        os.utime(self.w.lease, (self.w.now - 5000,) * 2)
        a = self.ids(self.w.run("lote", "travadas", "3", "--rodada", r, ESTEIRA_LOTE_MAX=5)[1])
        self.assertGreaterEqual(os.stat(self.w.lease).st_mtime, self.w.now - 2)
        b = self.ids(self.w.run("lote", "travadas", "9", "--rodada", r, ESTEIRA_LOTE_MAX=5)[1])
        self.assertEqual((a, b), (["wa-tra0", "wa-tra1", "wa-tra2"], ["wa-tra3", "wa-tra4"]))
        rc, out, err = self.w.run("lote", "travadas", "--rodada", r, ESTEIRA_LOTE_MAX=5)
        self.assertEqual((rc, out, "teto" in err), (0, "", True))
        self.w.escreve(os.path.join(self.w.lease, "info.json"), json.dumps({"inicio": int(r), "usados": "x"}))  # contador ilegível: o teto vale cheio, nada sai
        self.assertEqual(self.w.run("lote", "suavez", "1", "--rodada", r)[1], "")

    def test_lote_sem_n_entrega_o_que_falta_e_sem_painel_nao_gasta_o_teto(self):
        r = self.w.abrir()
        self.w.painel.status = 500
        rc, out, _ = self.w.run("lote", "travadas", "--rodada", r)
        self.assertEqual((rc, "PAINEL NÃO MEDIDO" in out, len(out.splitlines())), (6, True, 1))
        self.w.painel.status = 200
        self.assertEqual(len(self.w.run("lote", "travadas", "--rodada", r, ESTEIRA_LOTE_MAX=4)[1].splitlines()), 4)

    def test_vistas_valem_12_horas_e_sobrevivem_a_rodada(self):
        r = self.w.abrir()
        self.w.run("lote", "suavez", "2", "--rodada", r)
        self.w.run("end", "--rodada", r)
        self.w.avanca(43199)
        r = self.w.abrir()
        self.assertEqual(self.ids(self.w.run("lote", "suavez", "1", "--rodada", r)[1]), ["ga-sua2"])
        self.w.run("end", "--rodada", r)
        self.w.avanca(1)
        self.w.estado()
        r = self.w.abrir()
        self.assertEqual(self.ids(self.w.run("lote", "suavez", "1", "--rodada", r)[1]), ["ga-sua0"])  # a primeira saiu há 12 h exatas: volta
        self.w.escreve(os.path.join(self.w.estado_dir, "vistas.json"), "{not json")  # vistas ilegíveis não escondem bead nenhuma
        self.assertEqual(self.ids(self.w.run("lote", "suavez", "1", "--rodada", r)[1]), ["ga-sua0"])

    def test_end_relatorio_antes_depois_e_lease_solta(self):
        r = self.w.abrir()
        self.w.avanca(2400)
        self.w.publicar(aprovadas=31, travadas=190, triagem=33, suavez=3)
        rc, out, _ = self.w.run("end", "--rodada", r, "--acoes", "fechou 5, devolveu 12")
        (_, c, city, verbo, epico, texto), = self.w.chamadas("bd")
        linhas = texto.splitlines()
        self.assertEqual((rc, c, city, verbo, epico, out.strip()), (0, "-C", self.w.city, "comment", "ga-etjnc38", texto))
        self.assertIn("(40 min) · gatilho: tempo", linhas[0])
        self.assertEqual(linhas[1:4:2], ["Aprovadas 12 → 31 (+19) · Travadas 214 → 190 (-24) · Triagem 40 → 33 (-7) · Sua vez 9 → 3 (-6)", "Feito: fechou 5, devolveu 12"])
        self.assertFalse(os.path.exists(self.w.lease))
        self.assertEqual((self.w.run("end", "--rodada", r)[0], len(self.w.chamadas("bd"))), (5, 1))  # fechar duas vezes não comenta duas vezes

    def test_end_degradado_diz_interrogacao_e_avisos(self):
        self.w.lease_velha(777, 5401)
        self.w.publicar(rh={"wa": {"status": "partial"}})
        r = self.w.abrir()
        self.w.painel.status = 500
        self.w.run("end", "--rodada", r)
        texto = self.w.chamadas("bd")[0][5]
        for trecho in ("Aprovadas 12 → ? · Travadas 214 → ? · Triagem 40 → ? · Sua vez 9 → ?", "(o dog não resumiu)", "→ não medido BRT", "AVISO: leitura parcial do painel (wa)",
                       "AVISO: a rodada anterior (início %s UTC) não fechou" % time.strftime("%Y-%m-%d %H:%M", time.gmtime(777))):
            self.assertIn(trecho, texto)

    def test_end_com_bd_falhando_guarda_o_texto_e_solta_a_lease(self):
        r = self.w.abrir()
        self.w.escreve(os.path.join(self.w.fake, "rc.bd"), "1")
        rc, out, _ = self.w.run("end", "--rodada", r, "--acoes", "x")
        self.assertEqual((rc, "NÃO POSTADO" in out, os.path.exists(self.w.lease)), (7, True, False))
        with open(os.path.join(self.w.estado_dir, "relatorios", "%s.txt" % r)) as f:
            self.assertIn("Feito: x", f.read())

    def test_end_com_rodada_trocada_nao_mexe_na_lease_alheia(self):
        self.w.abrir()
        self.assertEqual(self.w.run("end", "--rodada", "999")[0], 5)
        self.assertEqual((os.path.isdir(self.w.lease), self.w.chamadas("bd")), (True, []))


class TestRelogio(Base):
    """O relógio de parede (ga-yswd1os): `gatilho --relogio`, que o launchd roda, não passa pelo despachante de orders nem pelo histórico de beads."""

    def gc(self):
        return self.w.chamadas("gc")

    def log(self):
        with open(os.path.join(self.w.city, ".gc", "logs", "esteira-destravador.log")) as f:
            return f.read()

    def test_decidir(self):
        n, d = self.w.now, self.w.mod().decidir
        E = lambda **kw: dict(dict(last_start=0, last_fire=0, last_try=0), **kw)  # noqa: E731
        for rotulo, fila, lease, est, relogio, esperado in (
                ("2 h exatas, fila cheia", 100, "livre", E(last_start=n - 7200), True, "disparar"), ("1 s antes", 100, "livre", E(last_start=n - 7199), True, "esperar"), ("fila desconhecida", None, "livre", E(last_start=n - 7200), True, "disparar"),
                ("fila vazia", 0, "livre", E(last_start=n - 7200), True, "disparar"), ("o disparo conta como rodada", 100, "livre", E(last_start=n - 9000, last_fire=n - 7199), True, "esperar"), ("o start conta", 100, "livre", E(last_start=n - 7199, last_fire=n - 9000), True, "esperar"),
                ("primeira vez, estado zerado", 100, "livre", E(), True, "disparar"), ("sem a opção só a fila decide", 100, "livre", E(last_start=n - 9000), False, "esperar"), ("rodada ativa", 100, "ativa", E(), True, "esperar"),
                ("lease ilegível", 100, "ilegivel", E(), True, "esperar"), ("lease morta", 100, "velha", E(), True, "disparar"), ("tentativa há 899 s", 100, "livre", E(last_start=n - 9000, last_try=n - 899), True, "esperar"),
                ("tentativa há 900 s", 100, "livre", E(last_start=n - 9000, last_try=n - 900), True, "disparar"), ("fila baixa, relógio ainda não", 3, "livre", E(last_start=n - 4000), True, "disparar")):
            with self.subTest(rotulo):
                self.assertEqual(d(n, fila, est, lease, relogio)[0], esperado)
        for rotulo, fila, est, esperado in (("relógio vence", 100, E(last_start=n - 7200), "relógio: 120 min sem rodada (>= 120)"), ("tentativa recente", 100, E(last_start=n - 9000, last_try=n - 899), "relógio vencido, tentativa recente"),
                                            ("relógio e fila baixa: o relógio rotula", 3, E(last_start=n - 9000), "relógio: 150 min sem rodada (>= 120)"), ("só a fila", 3, E(last_start=n - 4000), "fila 3 < 20")):
            self.assertEqual(d(n, fila, est, "livre", True)[1], esperado, rotulo)

    def test_dispara_grava_o_rotulo_e_a_opcao_torta_e_uso(self):
        self.w.estado(last_start=self.w.now - 7200), self.w.fila(200)
        self.assertEqual((self.w.run("gatilho", "--relogio")[0], self.gc()), (0, [["gc", "--city", self.w.city, "order", "run", "esteira-destravador"]]))
        e = self.w.le_estado()
        self.assertEqual((e["last_fire"], e["last_try"], e["por"]), (self.w.now, self.w.now, "relogio"))
        self.assertIn("-> disparar (relógio: 120 min sem rodada (>= 120))", self.log())
        self.assertEqual([self.w.run("gatilho", a)[0] for a in ("--nao-existe", "x")] + [len(self.gc())], [64, 64, 1])

    def test_fila_baixa_com_a_opcao_ligada_rotula_fila_nao_relogio(self):
        self.w.estado(last_start=self.w.now - 4000), self.w.fila(14)  # o relógio ainda não venceu: quem dispara é a fila
        self.assertEqual(self.w.run("gatilho", "--relogio")[0], 0)
        self.assertEqual((self.w.le_estado()["por"], "gatilho=fila" in self.w.run("start")[1]), ("fila", True))

    def test_duas_rodadas_seguidas_a_cada_2_h_com_a_fila_cheia(self):
        w, inicios = self.w, []
        w.fila(200)  # fila boa o tempo todo: só o relógio dispara
        for volta in range(2):
            self.assertEqual((len(self.gc()), w.run("gatilho", "--relogio")[0], len(self.gc())), (volta, 0, volta + 1))
            w.avanca(300), w.fila(200)  # o dog leva 5 min para pegar o wisp
            rc, out, _ = w.run("start")
            self.assertEqual((rc, "gatilho=relogio" in out), (0, True))
            inicios.append(w.now)
            w.avanca(1500), w.fila(200)  # a rodada dura 25 min
            self.assertEqual(w.run("end", "--rodada", str(inicios[-1]))[0], 0)
            self.assertIn("gatilho: relogio", w.chamadas("bd")[-1][5])  # é isto que o Mayor lê na ga-etjnc38 para saber que a porta foi a do relógio
            w.avanca(7199 - 1500), w.fila(200)
            w.run("gatilho", "--relogio")
            self.assertEqual(len(self.gc()), volta + 1, "1 s antes dos 2 h do início da rodada: nada")
            w.avanca(1), w.fila(200)
        self.assertEqual(inicios[1] - inicios[0], 7500)  # 2 h de relógio + 5 min do dog pegar o wisp, sem rodízio nenhum no meio

    def test_data_no_futuro_deixa_o_gatilho_inerte_e_o_start_cura(self):
        self.w.fila(3), self.w.estado(last_start=self.w.now + 301)
        self.assertEqual((self.w.run("gatilho", "--relogio")[0], self.gc()), (2, []))  # inerte, e o log diz por quê
        self.assertIn("ALARME state.json ilegível: formato inesperado ou data no futuro", self.log())
        rc, _, _ = self.w.run("start")  # o start segue sem a memória e a rodada que abre reescreve o arquivo
        self.assertEqual((rc, self.w.le_estado()["last_start"]), (0, self.w.now))
        self.novo(), self.w.fila(3), self.w.estado(last_start=self.w.now + 300)
        self.assertEqual((self.w.run("gatilho")[0], self.gc()), (0, []))  # até 300 s de relógio andando para trás se tolera

    def test_start_grava_no_log_as_saidas_em_silencio(self):
        self.w.abrir()
        self.assertEqual((self.w.run("start")[0], self.w.run("start", "--forcar")[0]), (8, 4))
        for linha in ("start: rodada recente (a anterior começou há 0 min, mínimo 45)", "start: outra rodada ativa (ativa)"):
            self.assertIn(linha, self.log())

    def test_botao_torto_vale_o_padrao_e_avisa(self):
        self.w.estado(last_start=self.w.now - 3600), self.w.fila(200)
        rc, _, err = self.w.run("gatilho", "--relogio", ESTEIRA_RELOGIO_S="²")  # «²».isdigit() é True e int() estoura no import: o gatilho caía com traceback
        self.assertEqual((rc, self.gc(), "ESTEIRA_RELOGIO_S='²' ignorado" in err), (0, [], True))
        self.assertEqual((self.w.run("gatilho", "--relogio", ESTEIRA_RELOGIO_S=3600)[0], len(self.gc())), (0, 1))

    def test_so_um_ladrao_por_vez_e_quem_espera_rele_a_idade(self):
        self.w.lease_velha(1, 5401)  # a lease morta que dois starts querem roubar
        with open(self.w.lease + ".ladrao", "w") as ladrao:
            fcntl.flock(ladrao, fcntl.LOCK_EX)  # o ladrão A, no meio do roubo
            b = subprocess.Popen([sys.executable, "-I", SUT, "start"], env=self.w.env(), stdout=subprocess.PIPE, text=True)
            time.sleep(1.5)
            self.assertIsNone(b.poll(), "o ladrão B espera o A, não rouba junto")
            shutil.rmtree(self.w.lease)
            self.w.lease_velha(2, 0)  # o A terminou: a lease NOVA dele
        out = b.communicate(timeout=30)[0]
        self.assertEqual((b.returncode, out.startswith("OUTRA RODADA ATIVA")), (4, True))
        with open(os.path.join(self.w.lease, "info.json")) as f:
            self.assertEqual(json.load(f)["inicio"], 2)  # a lease do A segue de pé, intacta

    def test_tomar_que_nao_consegue_ler_a_idade_nao_toma_e_diz_por_que(self):
        self.w.lease_velha(1, 5401)
        os.makedirs(self.w.lease + ".ladrao")  # um diretório onde devia haver o arquivo do flock: o open falha
        rc, out, _ = self.w.run("start")
        self.assertEqual(rc, 4)  # «não sei» não é «morta»: a lease não é tomada
        self.assertIn("tomar rodada.lock: ", self.log())
        self.assertTrue(out.startswith("LEASE ILEGÍVEL (ilegivel: ") and "OUTRA RODADA" not in out, out)  # e não se diz «outra rodada ativa»: não sei se há
        self.assertIn("start: não consegui tomar a lease (ilegivel: ", self.log())

    def test_gatilho_que_nao_consegue_tomar_a_trava_alarma_e_nao_finge_outra_instancia(self):
        # gate ga-yswd1os, 1ª reprova: «não consegui tomar a trava» saía igual a «outra instância roda» (log «pulando», exit 0) e o relógio morria com o log fresco
        for rotulo, monta in (("arquivo do flock é uma pasta", lambda w: (os.makedirs(os.path.join(w.estado_dir, "gatilho.lock")), os.makedirs(os.path.join(w.estado_dir, "gatilho.lock.ladrao")))),
                              ("a pasta do estado é um arquivo", lambda w: w.escreve(w.estado_dir, "não sou uma pasta"))):
            with self.subTest(rotulo):
                self.novo()
                self.w.fila(200)
                if rotulo.startswith("arquivo"):
                    self.w.estado(last_start=self.w.now - 7200)
                monta(self.w)
                self.assertEqual((self.w.run("gatilho", "--relogio")[0], self.gc()), (2, []))  # inerte e com exit 2: o gc nunca é chamado
                self.assertIn("ALARME não consegui tomar a trava do gatilho (ilegivel: ", self.log())
                self.assertNotIn("pulando", self.log())

    def test_gatilho_com_outra_instancia_de_verdade_pula_em_silencio(self):
        self.w.estado(last_start=self.w.now - 7200), self.w.fila(200)
        os.makedirs(os.path.join(self.w.estado_dir, "gatilho.lock"))  # a trava fresca de quem roda agora
        self.assertEqual((self.w.run("gatilho", "--relogio")[0], self.gc()), (0, []))
        self.assertIn("outra execução do gatilho em andamento — pulando", self.log())
        self.assertNotIn("ALARME", self.log())

    def test_tomar_diz_a_causa_de_cada_falha(self):
        m, t = self.w.mod(), self.w.now
        d = os.path.join(self.w.estado_dir, "x.lock")
        self.assertEqual(m.tomar(d, 600, t), (True, None))
        self.assertEqual(m.tomar(d, 600, t), (False, "ativa"))  # fresca e legível: SEI que há dono
        os.remove(d + ".ladrao")  # o arquivo do flock que a chamada acima criou
        os.makedirs(d + ".ladrao")  # no lugar dele, uma pasta: o open falha
        ok, motivo = m.tomar(d, 600, t)
        self.assertEqual((ok, motivo.startswith("ilegivel: ")), (False, True))  # não consegui ler a idade: NÃO é «ativa»
        shutil.rmtree(d + ".ladrao"), shutil.rmtree(d)
        os.makedirs(d)
        real_stat = os.stat

        def stat_que_perde_a_trava(caminho, *a, **k):
            if str(caminho) == d:
                raise FileNotFoundError("sumiu")  # o dono largou a trava entre o meu mkdir e o meu stat
            return real_stat(caminho, *a, **k)
        with mock.patch.object(m.os, "stat", side_effect=stat_que_perde_a_trava):
            self.assertEqual(m.tomar(d, 600, t), (False, "ativa"))  # largada na minha frente: perdi para uma instância de verdade

    def test_start_que_grava_durante_o_gc_order_run_nao_e_desfeito(self):
        # gate ga-yswd1os, achado médio: o gatilho segurava o state.json lido antes do `gc order run` (até 120 s) e gravava o dicionário INTEIRO depois
        w = self.w
        w.estado(last_start=w.now - 7200), w.fila(200)
        w.escreve(os.path.join(w.fake, "gc"), GC_QUE_ABRE_UM_START, 0o755)
        self.assertEqual(w.run("gatilho", "--relogio")[0], 0)
        e = w.le_estado()
        self.assertEqual((e["last_start"], e["last_fire"], e["last_try"]), (w.now - 60, w.now, w.now))  # o start do meio fica; só last_fire entrou

    def test_gravar_campos_so_toca_nos_campos_e_cura_o_arquivo_ilegivel(self):
        w = self.w
        m, zero = w.mod(), dict(last_start=0, last_fire=0, last_try=0)
        w.estado(last_start=10, last_fire=20, last_try=30, por="relogio")
        m.gravar_campos(zero, last_start=40)
        self.assertEqual(w.le_estado(), dict(last_start=40, last_fire=20, last_try=30, por="relogio"))  # o que outro gravou e eu não li continua lá
        w.escreve(os.path.join(w.estado_dir, "state.json"), "{not json")
        m.gravar_campos(dict(last_start=1, last_fire=2, last_try=3), last_fire=7)
        self.assertEqual(w.le_estado(), dict(last_start=1, last_fire=7, last_try=3))  # ilegível: parte da memória do chamador, como o start já fazia

    def test_disparo_sem_resposta_pode_ter_criado_o_wisp_e_diz_isso(self):
        w = self.w
        m = w.mod()
        w.estado(last_start=w.now - 7200), w.fila(200)
        with mock.patch.object(m, "rodar", return_value=(None, "prazo de 120s estourado")), mock.patch.dict(os.environ, w.env()):
            self.assertEqual(m.main(["gatilho", "--relogio"]), 1)
        e = w.le_estado()
        self.assertEqual((e["last_try"], e["last_fire"]), (w.now, 0))  # a tentativa vale (o repete em 15 min), o disparo não é dado como feito
        self.assertIn("o wisp PODE ter sido criado", self.log())

    def test_disparo_que_aconteceu_e_nao_gravou_last_fire_loga_o_disparo_e_alarma(self):
        w = self.w
        m = w.mod()
        w.estado(last_start=w.now - 7200), w.fila(200)
        with mock.patch.object(m, "rodar", return_value=(0, "criado")), mock.patch.object(m, "gravar_campos", side_effect=OSError("disco cheio")), mock.patch.dict(os.environ, w.env()):
            self.assertEqual(m.main(["gatilho", "--relogio"]), 2)
        self.assertIn("gc order run esteira-destravador: rc=0 criado", self.log())  # o disparo aparece no log mesmo sem o estado
        self.assertIn("o disparo ACONTECEU (rc=0) mas não consegui gravar last_fire (disco cheio)", self.log())

    def test_fila_com_ttl_nan_infinito_ou_enorme(self):
        m = self.w.mod()
        for ttl, esperado in ((float("nan"), (None, "arquivo da fila fora do contrato")), (float("inf"), (None, "arquivo da fila fora do contrato")), (10 ** 400, (3, None))):
            self.w.fila(3, ttl=ttl)
            self.assertEqual(m.ler_fila(self.w.now), esperado, repr(ttl))  # NaN/Infinity nunca viram «fresco para sempre»; um inteiro gigante não derruba a leitura

    def test_status_diz_quando_o_relogio_vence(self):
        w = self.w
        venc = lambda: json.loads(w.run("status")[1])["relogio_vence_em_min"]  # noqa: E731
        self.assertEqual(venc(), 0)  # nunca houve rodada: vence já
        w.estado(last_start=w.now - 3600)
        self.assertEqual(venc(), 60)
        w.estado(last_start=w.now - 9000)
        self.assertEqual(venc(), 0)
        w.escreve(os.path.join(w.estado_dir, "state.json"), "{not json")
        self.assertIsNone(venc())  # estado ilegível: «não sei», nunca 0


class TestLeiturasQueFalham(Base):
    def test_arquivos_ilegiveis_nao_viram_vazio(self):
        m = self.w.mod()
        with mock.patch("builtins.open", side_effect=PermissionError("negado")), mock.patch.object(m, "log") as log:
            self.assertIn("ilegível", m.ler_json("/nonexistent/x.json")[1])
            self.assertEqual(m.mapa_stores(), {"ga": self.w.city})  # sem o mapa dos rigs só o HQ resolve; o resto sai «?»
            self.assertIn("mapa de stores ilegível", log.call_args[0][0])  # e a causa vai ao log, não some
        with mock.patch("urllib.request.urlopen", side_effect=m.urllib.error.URLError("fora")):
            self.assertIn("não respondeu", m.ler_painel(self.w.now)[1])

    def test_rodar_binario_ausente_prazo_e_descendente_que_segura_o_pipe(self):
        m = self.w.mod()
        self.assertEqual(m.rodar(["sh", "-c", "echo oi; exit 3"], 5), (3, "oi"))
        self.assertIsNone(m.rodar(["/nonexistent/bin"], 5)[0])
        t0 = time.time()
        rc, motivo = m.rodar(["sh", "-c", "sleep 30 & sleep 30"], 1)  # o neto segura o pipe: só matar o GRUPO libera o communicate
        self.assertEqual((rc, "prazo" in motivo, time.time() - t0 < 10), (None, True, True))


class TestStatusUso(Base):
    def test_status(self):
        self.w.fila(14)
        s = json.loads(self.w.run("status")[1])
        self.assertEqual((s["fila"], s["lease"], s["desligada"], s["estado"]["last_start"], s["painel"]["travadas"], s["painel"]["parcial"]), (14, "livre", False, 0, 214, []))
        self.w.painel.status = 500
        self.assertIn("não respondeu", json.loads(self.w.run("status")[1])["painel"])
        for idade, esperado in ((5400, "ativa"), (5401, "velha")):
            self.novo()
            self.w.lease_velha(1, idade)
            self.assertEqual(json.loads(self.w.run("status")[1])["lease"], esperado)

    def test_uso_e_excecao(self):
        for args in ((), ("nao-existe",), ("start", "--nao-existe"), ("start", "x"), ("end", "--rodada", "1", "x"), ("end", "--rodada"), ("end",)):
            with self.subTest(args):
                self.assertEqual(self.w.run(*args)[0], 64)
        rc, _, err = self.w.run("status", ESTEIRA_NOW="abc")  # relógio ilegível: o ValueError de agora() é o imprevisto
        self.assertEqual((rc, "exceção não prevista" in err), (70, True))
        with open(os.path.join(self.w.city, ".gc", "logs", "esteira-destravador.log")) as f:
            self.assertIn("EXCEÇÃO ValueError", f.read())


class TestPacote(unittest.TestCase):
    def toml(self, rel):
        with open(os.path.join(PACK, rel), "rb") as f:
            return tomllib.load(f)

    def modulo(self):
        m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("ed", SUT))
        m.__spec__.loader.exec_module(m)
        return m

    @unittest.skipIf(tomllib is None, "tomllib é 3.11+")
    def test_orders(self):
        o, g = self.toml("orders/esteira-destravador.toml")["order"], self.toml("orders/esteira-destravador-gatilho.toml")["order"]
        self.assertEqual((o["formula"], o["pool"], o["trigger"], o["interval"], "exec" in o), ("mol-esteira-destravador", "dog", "cooldown", "2h", False))
        self.assertEqual((g["trigger"], g["interval"], g["exec"].endswith("esteira-destravador.py gatilho")), ("cooldown", "5m", True))  # termina em «gatilho»: sem --relogio, que é do launchd
        self.assertGreaterEqual(int(g["timeout"].rstrip("s")), self.modulo().CALL_TIMEOUT + 30, "o timeout da order tem de caber o pior caso do script (um `gc order run` que estoura o prazo)")

    @unittest.skipIf(tomllib is None, "tomllib é 3.11+")
    def test_formula(self):
        f, m = self.toml("formulas/mol-esteira-destravador.toml"), self.modulo()
        ids = [s["id"] for s in f["steps"]]
        self.assertEqual((f["formula"], len(ids)), ("mol-esteira-destravador", len(set(ids))))
        for i, s in enumerate(f["steps"]):
            self.assertTrue(set(s.get("needs", [])) <= set(ids[:i]), "needs só aponta para passo anterior: %s" % s["id"])
        texto = f["description"] + "\n".join(s["description"] for s in f["steps"])
        # Cada exit tem de ter a SUA instrução, no passo que roda o comando: um «\bN\b» solto no texto inteiro
        # casa «A cada 2 h», «1 a 3 linhas», «Aprovadas 5 -> 41» e deixa o guarda vazio (gate ga-q3v1evi).
        def passo(trecho):
            achados = [s["description"] for s in f["steps"] if trecho in s["description"]]
            self.assertEqual(len(achados), 1, "um só passo roda %r" % trecho)
            return achados[0]

        def linha(desc, codigo):
            # a linha do exit: «  <n>  <o que fazer>» (dois espaços depois do número)
            self.assertRegex(desc, r"(?m)^[ \t]+%d {2}\S" % codigo, "falta a linha do exit %d" % codigo)

        abrir, fechar, travadas = passo('esteira-destravador.py" start'), passo('esteira-destravador.py" end --rodada'), passo("lote travadas 18")
        for codigo in (0, 2, 3, 4, 6, 8):
            linha(abrir, codigo)
        for codigo in (0, 5, 7):
            linha(fechar, codigo)
        self.assertIn("Em 2, 3, 4, 6 e 8: encerre a rodada SEM comentar", abrir)
        self.assertIn("não comente nada", fechar)
        self.assertRegex(travadas, r"Exit 6: o painel não foi medido")
        self.assertRegex(travadas, r"Exit 5: a rodada foi trocada; termine sem comentar")
        for cmd in ('esteira-destravador.py" start', "lote travadas 18", "lote suavez 6", "lote triagem 6", 'esteira-destravador.py" end --rodada', "%d beads" % m.LOTE_MAX):
            self.assertIn(cmd, texto)
        self.assertEqual(18 + 6 + 6, m.LOTE_MAX, "os três pedidos de lote somam o teto da rodada")
        self.assertEqual(re.findall(r"(?<![\w/.:-])/(?:gate-done|refino|destravar-painel|wa-travadas|gc-[a-z]+)\b", texto), [], "token /skill vira skill_mention no boot do worker (ga-7nxfa1)")

    def test_plist_de_exemplo(self):
        with open(os.path.join(HQ, "docs", "runbooks", "esteira-destravador-gatilho.plist.example"), "rb") as f:
            cru = f.read()
        p = plistlib.loads(cru)
        a = p["ProgramArguments"]
        self.assertEqual((p["EnvironmentVariables"]["BEADS_DOLT_AUTO_START"], a[-2:], a[-3].endswith("/scripts/esteira-destravador.py"), "-I" in a), ("0", ["gatilho", "--relogio"], True, True))  # o relógio de parede é DESTE job; a order exec do despachante roda sem a opção
        self.assertTrue(p["StartInterval"] >= 120 and p["StartInterval"] % 60 != 0, "fora do degrau de 300 s/600 s: não chega junto com os outros jobs ao Dolt")
        for comentario in re.findall(rb"<!--(.*?)-->", cru, re.S):
            self.assertNotIn(b"--", comentario, "«--» dentro de comentário XML não carrega no launchd")


if __name__ == "__main__":
    unittest.main()
