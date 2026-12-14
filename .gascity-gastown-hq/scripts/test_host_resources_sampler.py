"""wa-l2qcy7.1 — host-resources-sampler.py (CPU/RAM de cada máquina, a cada 5 min) e o campo `recursos` do production-funnel.py.

Pedido do Athos (10/12): trocar «vagas ocupadas» por CPU e RAM de CADA máquina no DIA (média e pico). Não havia série dessas duas medidas por máquina: o amostrador as grava
em `.gc/host-resources.jsonl` e o funil as lê. Regras que os testes travam: host que não responde (o MBP dorme, ssh fora) é «sem leitura», NUNCA 0%; leitura ilegível não vira número;
a média e o pico são do dia LOCAL e só das leituras que existem.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_host_resources_sampler.py`.
"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T, W  # noqa: E402  (carrega o production-funnel.py com TZ de São Paulo)

spec = importlib.util.spec_from_file_location("host_resources_sampler", os.path.join(HERE, "host-resources-sampler.py"))
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)

# saídas CRUAS do sh remoto, como o macOS e o Linux as dão (a conta é do Python, para ser testável aqui sem ter o host)
MAC = "os=Darwin\niostat= 8  6 86   2.10   2.40   2.60\nmemfree=41\n"  # `iostat -c 2 -w 1 -n 0 | tail -1`: us sy id e as 3 médias de carga (o `top` leva 10 s com o mini a load 100+)
LINUX = ("os=Linux\nstat1=cpu  4705 150 3120 16000 200 0 100 0 0 0\nstat2=cpu  4725 150 3130 16070 210 0 100 0 0 0\n"
         "mem_total=65839248\nmem_avail=41230000\n")
H = lambda s: M._utc(s)  # noqa: E731


class TestInterpretar(unittest.TestCase):
    def test_macos_cpu_e_100_menos_ocioso_e_ram_e_100_menos_livre(self):
        self.assertEqual(S.interpretar(MAC), {"cpu": 14.0, "ram": 59.0})

    def test_macos_soma_101_por_arredondamento_do_iostat_e_leitura_boa(self):
        self.assertEqual(S.interpretar("os=Darwin\niostat= 32 27 42   1.0   1.0   1.0\nmemfree=63\n"), {"cpu": 58.0, "ram": 37.0})  # leitura real de 10/12 (load 116)

    def test_macos_soma_das_tres_colunas_aceita_97_a_103_e_recusa_fora_disso(self):
        for soma, cols, bom in ((96, "30 30 36", False), (97, "30 30 37", True), (103, "30 30 43", True), (104, "30 30 44", False)):
            r = S.interpretar("os=Darwin\niostat= %s   1.0   1.0   1.0\nmemfree=63\n" % cols)
            self.assertEqual("erro" not in r, bom, soma)

    def test_linux_cpu_pelo_delta_do_proc_stat_e_ram_pelo_mem_available(self):
        # delta: total 110, ocioso (idle +70 e iowait +10 = 80) → ocupado 27,3 %; RAM: 1 − 41,23 GB/65,84 GB = 37,4 %
        self.assertEqual(S.interpretar(LINUX), {"cpu": 27.3, "ram": 37.4})

    def test_lixo_vazio_e_fora_de_faixa_nao_viram_numero(self):
        # cada caso é «ilegível»: a resposta é {"erro": …} e NENHUMA chave cpu/ram (nunca 0)
        for nome, bruto in (
            ("vazio", ""),
            ("so lixo", "isto nao e a saida\n"),
            ("so_so", "os=Plan9\n"),
            ("mac sem iostat", "os=Darwin\nmemfree=41\n"),
            ("mac iostat curto", "os=Darwin\niostat= 8  6\nmemfree=41\n"),
            ("mac iostat texto", "os=Darwin\niostat= a  b  c   2.10   2.40   2.60\nmemfree=41\n"),
            ("mac colunas que nao somam 100", "os=Darwin\niostat= 50 50 50   2.10   2.40   2.60\nmemfree=41\n"),
            ("mac ocioso >100", "os=Darwin\niostat= 1  1 130   2.10   2.40   2.60\nmemfree=41\n"),
            ("mac sem memfree", "os=Darwin\niostat= 8  6 86   2.10   2.40   2.60\nmemfree=\n"),
            ("mac memfree texto", "os=Darwin\niostat= 8  6 86   2.10   2.40   2.60\nmemfree=abc\n"),
            ("mac memfree >100", "os=Darwin\niostat= 8  6 86   2.10   2.40   2.60\nmemfree=140\n"),
            ("linux delta zero", LINUX.replace("4725 150 3130 16070 210", "4705 150 3120 16000 200")),
            ("linux mem_total zero", LINUX.replace("mem_total=65839248", "mem_total=0")),
            ("linux ocioso maior que o total", LINUX.replace("stat1=cpu  4705 150 3120 16000 200 0 100 0 0 0", "stat1=cpu  100 0 100 1000 0 0 0 0 0 0").replace("stat2=cpu  4725 150 3130 16070 210 0 100 0 0 0", "stat2=cpu  50 0 100 1200 0 0 0 0 0 0")),
            ("linux ocioso anda pra tras", LINUX.replace("stat1=cpu  4705 150 3120 16000 200 0 100 0 0 0", "stat1=cpu  100 0 100 1000 0 0 0 0 0 0").replace("stat2=cpu  4725 150 3130 16070 210 0 100 0 0 0", "stat2=cpu  400 0 100 900 0 0 0 0 0 0")),
            ("linux stat sem a palavra cpu", LINUX.replace("stat1=cpu ", "stat1=mem ")),
            ("linux avail texto", LINUX.replace("mem_avail=41230000", "mem_avail=abc")),
            ("linux avail vazio", LINUX.replace("mem_avail=41230000", "mem_avail=")),
            ("linux mem zerada", LINUX.replace("mem_total=65839248", "mem_total=0").replace("mem_avail=41230000", "mem_avail=0")),
            ("linux avail > total", LINUX.replace("mem_avail=41230000", "mem_avail=99999999")),
            ("linux stat truncada", LINUX.replace("stat2=cpu  4725 150 3130 16070 210 0 100 0 0 0", "stat2=cpu  4725")),
        ):
            r = S.interpretar(bruto)
            self.assertIn("erro", r, nome)
            self.assertNotIn("cpu", r, nome)
            self.assertNotIn("ram", r, nome)


class TestMedirHost(unittest.TestCase):
    def test_ssh_que_nao_conecta_e_erro_nunca_zero(self):
        r = S.medir_host(["ssh", "x"], 10, lambda a, i, t: (255, "", "ssh: connect to host x port 22: Operation timed out"))
        self.assertIn("255", r["erro"])  # o motivo é o do ssh, não um «ilegível» genérico
        self.assertNotIn("cpu", r)

    def test_nao_rodou_ou_estourou_o_prazo_e_erro(self):
        r = S.medir_host(["ssh", "x"], 10, lambda a, i, t: (None, "", "tempo esgotado"))
        self.assertEqual(r, {"erro": "tempo esgotado"})
        self.assertNotIn("ram", r)

    def test_sai_ok_mas_a_saida_e_lixo_e_erro(self):
        self.assertIn("erro", S.medir_host(["sh"], 10, lambda a, i, t: (0, "banner do host\n", "")))

    def test_saida_boa(self):
        self.assertEqual(S.medir_host(["sh"], 10, lambda a, i, t: (0, MAC, "")), {"cpu": 14.0, "ram": 59.0})

    def test_o_script_remoto_vai_pela_entrada_padrao_e_o_ssh_nao_pede_senha(self):
        vistos = []

        def rodar(argv, entrada, prazo):
            vistos.append((argv, entrada, prazo))
            return 0, MAC, ""
        S.medir_host(["ssh", "-o", "BatchMode=yes", "dest", "sh -s"], 33, rodar)
        self.assertEqual(vistos[0][1], S.SCRIPT_SH)
        self.assertEqual(vistos[0][2], 33)
        argv = S.argv_host("m", {"ssh": "athos@m"})
        self.assertIn("BatchMode=yes", argv)  # nunca fica esperando senha dentro do launchd
        self.assertIn("ControlPath=none", argv)  # conexão própria: o master compartilhado do provider congestiona e um quebrado trava o cliente até o prazo
        self.assertIn("ControlMaster=no", argv)

    def test_destino_ssh_que_vira_opcao_ou_tem_espaco_e_recusado(self):
        for ruim in ("-oProxyCommand=x", "-oProxyCommand", "a b", "", None, 7, "a;b"):
            with self.assertRaises(ValueError, msg=repr(ruim)):
                S.argv_host("m", {"ssh": ruim})
        with self.assertRaises(ValueError):
            S.argv_host("m", {"ssh": "athos@m", "ssh_opts": "-i /k"})  # `ssh_opts` que não é lista de textos: não roda pela metade


class TestScriptReal(unittest.TestCase):
    @unittest.skipUnless(sys.platform in ("darwin", "linux"), "mede a máquina onde roda")
    def test_o_sh_roda_aqui_e_a_saida_se_interpreta(self):
        p = subprocess.run(["sh", "-s"], input=S.SCRIPT_SH, capture_output=True, text=True, timeout=30)
        r = S.interpretar(p.stdout)
        self.assertNotIn("erro", r, p.stdout + p.stderr)
        self.assertTrue(0.0 <= r["cpu"] <= 100.0 and 0.0 <= r["ram"] <= 100.0, r)


class TestPlist(unittest.TestCase):
    """O job do launchd: um plist que aponta para um script que não existe, ou com outro rótulo, é um job que nunca roda e ninguém vê (a rodada nasce a cada 300 s)."""

    def setUp(self):
        import plistlib
        with open(os.path.join(HERE, "com.gascity.host-resources-sampler.plist"), "rb") as fh:
            self.p = plistlib.load(fh)

    def test_rotulo_intervalo_e_o_script_que_ele_chama(self):
        self.assertEqual(self.p["Label"], "com.gascity.host-resources-sampler")
        self.assertEqual(self.p["StartInterval"], 300)
        py, script = self.p["ProgramArguments"]
        self.assertTrue(py.startswith("/usr/bin/") and script.endswith("/scripts/host-resources-sampler.py"), self.p["ProgramArguments"])
        self.assertTrue(os.path.isfile(os.path.join(HERE, os.path.basename(script))))  # o caminho da produção termina no script que este repo tem

    def test_o_job_sabe_onde_e_a_cidade_e_loga_dentro_dela(self):
        self.assertEqual(self.p["EnvironmentVariables"]["GC_CITY_PATH"], "/Users/athos/gt/.gascity-gastown-hq")
        for k in ("StandardOutPath", "StandardErrorPath"):
            self.assertTrue(self.p[k].startswith("/Users/athos/gt/.gascity-gastown-hq/.gc/logs/host-resources-sampler."), self.p[k])


HOSTS = {"hosts": {"hetzner": {"cap": 10, "ssh": "hetzner-teste"}, "mbp": {"cap": 4, "ssh": "athos@mbp", "sleeps": True}, "mini16": {"cap": 3, "ssh": "athos@m16", "ssh_opts": ["-i", "/k"]}}}


class Ciclo(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.city = tmp.name
        self.out = tmp.name + "/.gc/host-resources.jsonl"
        W(tmp.name + "/.gc/session-ssh.json", json.dumps(HOSTS))

    def rodar(self, mudos=(), respostas=None):
        chamadas = []

        def f(argv, entrada, prazo):
            chamadas.append(argv)
            f.prazos.append(prazo)
            alvo = next((h for h in ("hetzner-teste", "athos@mbp", "athos@m16") if h in argv), "local")
            if alvo in mudos:
                return 255, "", "ssh: connect to host: Operation timed out"
            return 0, (respostas or {}).get(alvo, LINUX if alvo == "hetzner-teste" else MAC), ""
        f.chamadas, f.prazos = chamadas, []
        return f


class TestCiclo(Ciclo):
    def test_quatro_maquinas_e_uma_muda_vira_erro_sem_derrubar_as_outras(self):
        f = self.rodar(mudos=("athos@mbp",))
        rec = S.ciclo(self.city, 1000, f)
        self.assertEqual(set(f.prazos), {S.PRAZO_S})  # o prazo de cada host é o da constante, nunca o padrão do subprocess (sem prazo, um ssh pendurado seguraria a rodada)
        self.assertEqual(sorted(rec["hosts"]), ["hetzner", "mbp", "mini16", "mini64"])
        self.assertEqual(rec["hosts"]["mini64"], {"cpu": 14.0, "ram": 59.0})
        self.assertEqual(rec["hosts"]["hetzner"], {"cpu": 27.3, "ram": 37.4})
        self.assertIn("erro", rec["hosts"]["mbp"])
        self.assertNotIn("cpu", rec["hosts"]["mbp"])  # MBP dormindo: sem leitura, nunca 0 %
        self.assertEqual((rec["v"], rec["ts"]), (1, 1000))

    def test_o_mini_local_mede_sem_ssh_e_os_remotos_usam_o_ssh_da_config(self):
        f = self.rodar()
        S.ciclo(self.city, 1000, f)
        locais = [a for a in f.chamadas if "ssh" not in a[0]]
        self.assertEqual(len(locais), 1)
        m16 = next(a for a in f.chamadas if "athos@m16" in a)
        self.assertIn("/k", m16)  # ssh_opts do host entram (a chave certa), como no provider
        self.assertEqual(m16[-1], "sh -s")

    def test_host_que_levanta_excecao_vira_erro_e_os_outros_seguem(self):
        base = self.rodar()

        def f(argv, entrada, prazo):
            if "athos@mbp" in argv:
                raise RuntimeError("boom")
            return base(argv, entrada, prazo)
        rec = S.ciclo(self.city, 1000, f)
        self.assertIn("falha interna: RuntimeError", rec["hosts"]["mbp"]["erro"])
        self.assertIn("cpu", rec["hosts"]["mini64"])

    def test_config_ilegivel_mede_so_o_local_e_diz_porque(self):
        W(self.city + "/.gc/session-ssh.json", "{isto nao e json")
        rec = S.ciclo(self.city, 1000, self.rodar())
        self.assertEqual(list(rec["hosts"]), ["mini64"])
        self.assertIn("config", rec["nota"])

    def test_config_sem_chave_hosts_e_so_o_local_sem_nota_de_erro(self):
        W(self.city + "/.gc/session-ssh.json", "{}")
        rec = S.ciclo(self.city, 1000, self.rodar())
        self.assertEqual(list(rec["hosts"]), ["mini64"])
        self.assertNotIn("nota", rec)

    def test_host_sem_destino_ssh_e_erro_e_nao_derruba_o_ciclo(self):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": {"semdest": {"cap": 1}, "hetzner": {"cap": 10, "ssh": "hetzner-teste"}}}))
        rec = S.ciclo(self.city, 1000, self.rodar())
        self.assertIn("erro", rec["hosts"]["semdest"])
        self.assertIn("cpu", rec["hosts"]["hetzner"])


class TestMain(Ciclo):
    def main(self, f, agora="2026-12-06T22:14:00Z"):
        return S.main(["--city", self.city, "--agora", agora], rodar=f)

    def linhas(self):
        with open(self.out, encoding="utf-8") as fh:
            return [json.loads(x) for x in fh if x.strip()]

    def test_grava_uma_linha_e_diz_parcial_quando_um_host_calou(self):
        import contextlib
        import io
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = self.main(self.rodar(mudos=("athos@mbp",)))
        self.assertEqual(rc, 0)  # um host calado é normal (o MBP dorme): não é falha do job
        self.assertIn("PARCIAL 3/4", buf.getvalue())
        self.assertIn("mbp", buf.getvalue())
        self.assertEqual(len(self.linhas()), 1)

    def test_todos_ok_diz_ok(self):
        import contextlib
        import io
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            self.assertEqual(self.main(self.rodar()), 0)
        self.assertIn("OK 4/4", buf.getvalue())

    def test_nenhum_host_respondeu_e_falha_do_job_com_a_frase_literal(self):
        import contextlib
        import io
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = self.main(self.rodar(mudos=("hetzner-teste", "athos@mbp", "athos@m16", "local")))
        self.assertEqual(rc, 1)
        self.assertIn("job falhou", err.getvalue())
        self.assertTrue(all("erro" in v and "cpu" not in v for v in self.linhas()[0]["hosts"].values()))  # a linha é gravada mesmo assim: documenta a tentativa (o funil conta `tentativas`)

    def test_grava_o_arquivo_de_saida(self):
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.main(self.rodar()), 0)
        self.assertTrue(os.path.isfile(self.out))

    def test_arquivo_de_saida_que_nao_abre_e_falha_do_job_nao_silencio(self):
        import contextlib
        import io
        os.makedirs(self.out)  # um diretório no lugar do arquivo: open(…, "a") dá erro
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = self.main(self.rodar())
        self.assertEqual(rc, 1)
        self.assertIn("job falhou", err.getvalue())

    def test_outra_execucao_ainda_rodando_nao_empilha(self):
        import contextlib
        import fcntl
        import io
        os.makedirs(os.path.dirname(self.out), exist_ok=True)
        with open(self.out + ".lock", "w") as lk:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = self.main(self.rodar())
        self.assertEqual(rc, 0)
        self.assertIn("anterior ainda roda", buf.getvalue())
        self.assertFalse(os.path.exists(self.out))  # não mediu nem gravou

    def test_a_rodada_gira_o_arquivo_quando_ele_passou_do_tamanho_de_checagem(self):
        import contextlib
        import io
        from unittest import mock
        os.makedirs(os.path.dirname(self.out), exist_ok=True)
        velho = json.dumps({"v": 1, "ts": H("2026-12-01T10:00:00Z"), "hosts": {}})
        with open(self.out, "w") as fh:
            fh.write(velho + "\n")
        with mock.patch.object(S, "CHECA_BYTES", 10), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.main(self.rodar()), 0)
        self.assertEqual(len(self.linhas()), 1)  # a de 01/12 saiu, a de agora ficou

    def test_uso_errado_e_exit_2(self):
        import contextlib
        import io
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(S.main(["--agora", "ontem"], rodar=self.rodar()), 2)


class TestGirar(unittest.TestCase):
    """Retenção: hoje + ontem (dia local) e um teto de bytes; nunca começa no meio de uma linha, nunca apaga o que não leu."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.p = tmp.name + "/host-resources.jsonl"

    def linha(self, ts):
        return json.dumps({"v": 1, "ts": ts, "hosts": {"mini64": {"cpu": 1.0, "ram": 2.0}}})

    def test_corta_o_que_e_anterior_a_meia_noite_de_ontem_e_guarda_o_resto(self):
        agora = H("2026-12-06T22:14:00Z")  # 19:14 do dia 06; ontem começa em 05/12 03:00Z
        antigo, ontem, hoje = H("2026-12-05T02:59:00Z"), H("2026-12-05T03:01:00Z"), H("2026-12-06T10:00:00Z")
        with open(self.p, "w") as fh:
            fh.write("\n".join(self.linha(t) for t in (antigo, ontem, hoje)) + "\n")
        S.girar(self.p, agora, forcar=True)
        with open(self.p) as fh:
            ts = [json.loads(x)["ts"] for x in fh]
        self.assertEqual(ts, [ontem, hoje])

    def test_linha_corrompida_sai_mas_as_boas_ficam_e_o_arquivo_ilegivel_nao_e_apagado(self):
        agora = H("2026-12-06T22:14:00Z")
        with open(self.p, "w") as fh:
            fh.write(self.linha(agora) + "\n{truncada\n" + self.linha(agora - 60) + "\n")
        S.girar(self.p, agora, forcar=True)
        with open(self.p) as fh:
            self.assertEqual(len(fh.read().splitlines()), 2)
        # arquivo que não se consegue ler (é um diretório): a rotação avisa e NÃO mexe
        d = self.p + ".d"
        os.makedirs(d)
        S.girar(d, agora, forcar=True)
        self.assertTrue(os.path.isdir(d))

    def test_teto_de_bytes_larga_as_mais_antigas_inteiras(self):
        agora = H("2026-12-06T22:14:00Z")
        ts = [agora - 300 * i for i in range(50, 0, -1)]
        with open(self.p, "w") as fh:
            fh.write("\n".join(self.linha(t) for t in ts) + "\n")
        S.girar(self.p, agora, forcar=True, teto=1000)
        with open(self.p) as fh:
            ls = fh.read().splitlines()
        self.assertTrue(0 < len(ls) < 50)
        self.assertLessEqual(sum(len(x) + 1 for x in ls), 1000)
        self.assertEqual(json.loads(ls[-1])["ts"], ts[-1])  # a mais nova fica sempre
        for x in ls:
            json.loads(x)  # nenhuma linha cortada ao meio

    def test_teto_menor_que_uma_linha_ainda_guarda_a_mais_nova(self):
        agora = H("2026-12-06T22:14:00Z")
        with open(self.p, "w") as fh:
            fh.write(self.linha(agora - 300) + "\n" + self.linha(agora) + "\n")
        S.girar(self.p, agora, forcar=True, teto=10)
        with open(self.p) as fh:
            self.assertEqual([json.loads(x)["ts"] for x in fh], [agora])

    def test_arquivo_pequeno_nem_e_relido(self):
        agora = H("2026-12-06T22:14:00Z")
        with open(self.p, "w") as fh:
            fh.write(self.linha(agora - 10 * 86400) + "\n")  # velho, mas o arquivo é pequeno: a rotação barata não o toca
        S.girar(self.p, agora)
        with open(self.p) as fh:
            self.assertEqual(len(fh.read().splitlines()), 1)


# ── o funil lê ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
DIA = "2026-12-06"  # T = 19:14 local; o dia local começa em 06/12 03:00Z


def amostra(utc, **hosts):
    return json.dumps({"v": 1, "ts": H(utc), "hosts": hosts})


class Recursos(Mundo):
    hosts = {"hosts": {"hetzner": {"cap": 10}, "mbp": {"cap": 4, "sleeps": True}}}
    arquivo = None  # as linhas do host-resources.jsonl; None = o arquivo não existe

    def setUp(self):
        super().setUp()
        if self.arquivo is not None:
            W(self.city + "/.gc/host-resources.jsonl", "\n".join(self.arquivo) + "\n")

    def r(self):
        return M.ler_recursos(self.city, T)


class TestRecursosSemArquivo(Recursos):
    def test_arquivo_ausente_nao_inventa_numero(self):
        r = self.r()
        self.assertEqual(r["estado"], "ausente")
        for h in ("mini64", "hetzner", "mbp"):
            self.assertEqual(r["hosts"][h]["estado"], "sem_leitura", h)
            self.assertNotIn("cpu", r["hosts"][h], h)  # nunca 0


class TestRecursosDoDia(Recursos):
    arquivo = [
        amostra("2026-12-05T20:00:00Z", mini64={"cpu": 99.0, "ram": 99.0}),                                  # ontem: fora da conta de hoje
        amostra("2026-12-06T10:00:00Z", mini64={"cpu": 10.0, "ram": 50.0}, hetzner={"cpu": 20.0, "ram": 40.0}, mbp={"erro": "ssh 255"}),
        amostra("2026-12-06T10:05:00Z", mini64={"cpu": 30.0, "ram": 91.0}, hetzner={"cpu": 40.0, "ram": 42.0}, mbp={"erro": "ssh 255"}),
        amostra("2026-12-06T11:10:00Z", mini64={"cpu": 20.0, "ram": 60.0}, hetzner={"erro": "ssh 255"}, mbp={"erro": "ssh 255"}),
        amostra("2026-12-06T23:00:00Z", mini64={"cpu": 77.0, "ram": 77.0}),                                  # depois do «agora»: fora
    ]

    def test_media_e_pico_do_dia_local_so_das_leituras_que_existem(self):
        r = self.r()
        self.assertEqual(r["estado"], "ok")
        m = r["hosts"]["mini64"]
        self.assertEqual((m["estado"], m["amostras"], m["tentativas"]), ("ok", 3, 3))
        self.assertEqual(m["cpu"], {"media": 20.0, "pico": 30.0})
        self.assertEqual(m["ram"]["media"], 67.0)
        self.assertEqual(m["ram"]["pico"], 91.0)

    def test_pico_alto_de_ram_acende_a_partir_de_90(self):
        r = self.r()
        self.assertTrue(r["hosts"]["mini64"]["ram"]["pico_alto"])
        self.assertFalse(r["hosts"]["hetzner"]["ram"]["pico_alto"])

    def test_leitura_que_falhou_conta_como_tentativa_e_fica_fora_da_media(self):
        h = self.r()["hosts"]["hetzner"]
        self.assertEqual((h["amostras"], h["tentativas"]), (2, 3))
        self.assertEqual(h["cpu"], {"media": 30.0, "pico": 40.0})  # a 3ª tentativa (erro) NÃO entrou como 0
        self.assertIn("2 de 3", h["nota"])

    def test_host_que_so_deu_erro_hoje_e_sem_leitura_nunca_zero(self):
        m = self.r()["hosts"]["mbp"]
        self.assertEqual(m["estado"], "sem_leitura")
        self.assertNotIn("cpu", m)
        self.assertNotIn("ram", m)
        self.assertEqual((m["amostras"], m["tentativas"]), (0, 3))

    def test_por_hora_cada_hora_local_tem_a_media_ou_null(self):
        h = self.r()["hosts"]["mini64"]["horas"]
        self.assertEqual(len(h["cpu"]), 24)
        self.assertEqual((h["cpu"][7], h["cpu"][8]), (20.0, 20.0))  # 10:00Z e 10:05Z = 07h local (média 20); 11:10Z = 08h local
        self.assertIsNone(h["cpu"][0])  # hora sem leitura: null, não 0
        self.assertIsNone(h["cpu"][23])  # o dia ainda não chegou lá

    def test_o_dia_de_ontem_e_o_futuro_nao_entram(self):
        self.assertEqual(self.r()["hosts"]["mini64"]["cpu"]["pico"], 30.0)  # nem o 99 de ontem nem o 77 depois do «agora»

    def test_resumo_da_fonte_traz_o_desde_e_o_ate(self):
        r = self.r()
        self.assertEqual(r["desde"], "2026-12-06T10:00:00Z")
        self.assertEqual(r["ate"], "2026-12-06T11:10:00Z")


class TestRecursosComLixo(Recursos):
    arquivo = [
        "{truncada",
        json.dumps({"v": 1, "ts": "ontem", "hosts": {}}),
        json.dumps({"v": 1, "ts": H("2026-12-06T10:00:00Z"), "hosts": ["nao", "e", "dict"]}),
        amostra("2026-12-06T10:10:00Z", mini64={"cpu": "alto", "ram": 50.0}, hetzner={"cpu": 250.0, "ram": 10.0}, mbp={"cpu": True, "ram": 10.0}),
        amostra("2026-12-06T10:15:00Z", hetzner={"cpu": -5.0, "ram": 10.0}),
        amostra("2026-12-06T10:20:00Z", mini64={"cpu": 10.0, "ram": 20.0}),
    ]

    def test_linha_ruim_e_contada_e_as_boas_seguem(self):
        r = self.r()
        self.assertEqual(r["estado"], "ok")
        self.assertGreaterEqual(r["ilegiveis"], 3)  # truncada, ts que não é número, hosts que não é objeto
        self.assertEqual(r["hosts"]["mini64"]["cpu"], {"media": 10.0, "pico": 10.0})  # o «alto» não virou número

    def test_numero_fora_de_faixa_ou_booleano_e_ilegivel_nunca_media(self):
        r = self.r()
        for h in ("hetzner", "mbp"):  # hetzner: 250 e -5,0 (acima de 100 e abaixo de zero) · mbp: True
            self.assertEqual(r["hosts"][h]["estado"], "sem_leitura", h)
            self.assertNotIn("cpu", r["hosts"][h], h)



class TestRecursosHostTorto(Recursos):
    arquivo = [
        amostra("2026-12-06T10:00:00Z", mini64={"erro": ""}, hetzner={"erro": "x", "cpu": "alto"}, mbp={"cpu": 5.0}),   # erro vazio · erro misturado com número torto · só cpu, sem ram
        '{"v":1,"ts":NaN,"hosts":{"mini64":{"cpu":1.0,"ram":1.0}}}',                                                  # o json do Python aceita a palavra NaN como ts
        amostra("2026-12-06T10:05:00Z", mini64={"cpu": 5.0, "ram": 6.0}),
    ]

    def test_so_o_que_e_leitura_ou_erro_de_verdade_conta(self):
        r = self.r()
        self.assertEqual((r["hosts"]["mini64"]["amostras"], r["hosts"]["mini64"]["tentativas"]), (1, 1))  # o `{"erro": ""}` não é tentativa
        for h in ("hetzner", "mbp"):
            self.assertEqual((r["hosts"][h]["estado"], r["hosts"][h]["tentativas"]), ("sem_leitura", 0), h)
        self.assertEqual(r["ilegiveis"], 4)  # 3 hosts tortos + a linha de ts NaN: cada um contado, nenhum calado


class TestRecursosLimites(Recursos):
    arquivo = [amostra(t, mini64={"cpu": 10.0, "ram": 90.0}, hetzner={"cpu": 10.0, "ram": 89.9}) for t in ("2026-12-06T10:00:00Z", "2026-12-06T10:05:00Z")]

    def test_pico_de_ram_acende_em_exatamente_90_e_nao_em_89_9(self):
        h = self.r()["hosts"]
        self.assertTrue(h["mini64"]["ram"]["pico_alto"])
        self.assertFalse(h["hetzner"]["ram"]["pico_alto"])

    def test_host_com_todas_as_leituras_boas_nao_leva_nota(self):
        self.assertNotIn("nota", self.r()["hosts"]["mini64"])


class TestRecursosConfigIlegivel(Recursos):
    arquivo = [amostra("2026-12-06T10:00:00Z", mini64={"cpu": 1.0, "ram": 2.0}, hetzner={"cpu": 3.0, "ram": 4.0})]

    def setUp(self):
        super().setUp()
        W(self.city + "/.gc/session-ssh.json", "{isto nao e json")

    def test_sem_a_lista_de_hosts_aparecem_so_os_que_o_amostrador_registrou_e_a_nota_diz_porque(self):
        r = self.r()
        self.assertEqual(list(r["hosts"]), ["mini64", "hetzner"])
        self.assertIn("config dos hosts ilegível", r["nota"])
        self.assertEqual(r["estado"], "ok")


class TestRecursosArquivoIlegivel(Recursos):
    def setUp(self):
        super().setUp()
        os.makedirs(self.city + "/.gc/host-resources.jsonl")  # existe mas não abre como arquivo: ilegível ≠ ausente ≠ vazio

    def test_arquivo_que_nao_abre_e_ilegivel_e_nao_vazio(self):
        r = self.r()
        self.assertEqual(r["estado"], "ilegivel")
        self.assertEqual(r["hosts"]["mini64"]["estado"], "sem_leitura")


class TestRecursosArquivoVazio(Recursos):
    arquivo = []

    def test_arquivo_vazio_e_ok_sem_amostras_e_todos_sem_leitura(self):
        r = self.r()
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(r["hosts"]["mini64"]["estado"], "sem_leitura")
        self.assertEqual(r["hosts"]["mini64"]["amostras"], 0)


class TestMontarTrazRecursos(Recursos):
    arquivo = [amostra("2026-12-06T10:00:00Z", mini64={"cpu": 10.0, "ram": 50.0})]

    def test_o_relatorio_json_tem_recursos_e_a_fonte_no_resumo(self):
        rel = self.rel()
        self.assertEqual(rel["recursos"]["hosts"]["mini64"]["cpu"], {"media": 10.0, "pico": 10.0})
        self.assertEqual(rel["fontes"]["recursos"]["estado"], "ok")
        self.assertEqual(rel["versao"], 1)  # campo ADITIVO: o contrato do cartão não muda de versão

    def test_a_linha_do_placar_nao_muda(self):
        self.assertNotIn("recurso", M.linha_placar(self.rel()).lower())


class TestDisco(Recursos):
    """ga-3wq6wom: o amostrador também lê o disco livre de cada máquina (o Mini 16 ficou dias abaixo do piso sem ninguém ver). Três estados: leu / df não leu / sh não imprimiu a linha."""
    arquivo = [amostra("2026-12-06T10:00:00Z", mini64={"cpu": 10.0, "ram": 50.0, "disco": 481.2}, hetzner={"cpu": 20.0, "ram": 40.0, "disco_erro": "df ilegível: ''"})]

    def test_df_em_kb_vira_gb_com_uma_casa(self):
        self.assertEqual(S.interpretar_disco("os=Darwin\ndisk_kb=20971520\n"), {"disco": 20.0})
        self.assertEqual(S.interpretar_disco("disk_kb=3250585\n"), {"disco": 3.1})

    def test_df_que_nao_leu_e_erro_e_nunca_zero(self):
        for nome, bruto in (("vazio", "disk_kb=\n"), ("texto", "disk_kb=cheio\n"), ("sinal", "disk_kb=-5\n"), ("decimal", "disk_kb=1.5\n"), ("zeros demais", "disk_kb=" + "9" * 16 + "\n")):
            r = S.interpretar_disco(bruto)
            self.assertIn("disco_erro", r, nome)
            self.assertNotIn("disco", r, nome)

    def test_linha_ausente_nao_diz_nada(self):
        self.assertEqual(S.interpretar_disco(MAC), {})
        self.assertEqual(S.interpretar_disco(""), {})
        self.assertEqual(S.interpretar_disco(None), {})

    def test_zero_kb_e_leitura_valida_de_disco_cheio(self):
        self.assertEqual(S.interpretar_disco("disk_kb=0\n"), {"disco": 0.0})  # disco cheio É um número: o vigia precisa dele

    def test_medir_host_junta_o_disco_ao_cpu_ram(self):
        r = S.medir_host(["sh"], 10, lambda a, i, t: (0, MAC + "disk_kb=20971520\n", ""))
        self.assertEqual(r, {"cpu": 14.0, "ram": 59.0, "disco": 20.0})
        r = S.medir_host(["sh"], 10, lambda a, i, t: (0, LINUX + "disk_kb=\n", ""))
        self.assertEqual(set(r), {"cpu", "ram", "disco_erro"})  # cpu/ram seguem valendo: o disco ilegível não derruba a leitura

    def test_host_sem_cpu_ram_nao_leva_disco(self):
        r = S.medir_host(["sh"], 10, lambda a, i, t: (0, "os=Darwin\niostat= x\nmemfree=41\ndisk_kb=20971520\n", ""))
        self.assertIn("erro", r)
        self.assertNotIn("disco", r)

    def test_o_sh_real_imprime_a_linha_do_disco(self):
        self.assertIn("disk_kb", S.SCRIPT_SH)
        p = subprocess.run(["sh", "-s"], input=S.SCRIPT_SH, capture_output=True, text=True, timeout=60)
        d = S.interpretar_disco(p.stdout)
        self.assertTrue("disco" in d and d["disco"] > 0 or "disco_erro" in d, p.stdout)  # neste host o df lê: o número é positivo

    def test_funil_ignora_os_campos_novos(self):
        # o campo `recursos` do funil segue só com cpu e ram: `disco` e `disco_erro` não entram nem derrubam a leitura do host
        r = self.r()
        self.assertEqual(r["hosts"]["mini64"]["cpu"], {"media": 10.0, "pico": 10.0})
        self.assertNotIn("disco", r["hosts"]["mini64"])
        self.assertEqual(r["hosts"]["hetzner"]["cpu"], {"media": 20.0, "pico": 20.0})


if __name__ == "__main__":
    unittest.main()
