"""ga-3wq6wom — host-disk-floor-watch.py: piso de disco furado vira UMA bead P0 + UM mail ao Mayor + UM notify, nunca uma linha de log (o Mini 16 ficou dias com 3-8 GB livres, 12.632 «piso furado» no log do guard, ninguém avisado).

Regras que os testes travam:
  · três estados por host (ABAIXO / OK / MEIO) mais NÃO SEI; «não sei» (host cego, df ilegível, amostrador parado) NUNCA vira folga nem incidente;
  · incidente só com 3 amostras seguidas abaixo do piso; recuperação só com 3 seguidas em piso + 2 GB (histerese);
  · um incidente = uma bead + um mail + um notify; rodadas seguintes só lembram (notify) a cada 6 h; bd que não lista não cria (duplicata é pior que esperar);
  · o estado grava ANTES de abrir o incidente e antes do notify de host cego (sem gravar, nada disso sai); mail, notify e lembretes gravam DEPOIS de enviar (sem gravar, repetem: barulho, nunca silêncio);
  · bead aberta achada pelo bd NÃO prova que alguém foi avisado: o mail e o notify saem de novo (save que falhou, `bd create` que criou e estourou o prazo);
  · host que sumiu das 3 últimas amostras (mas está no config ou tem incidente/cegueira no estado) vira NÃO SEI no resumo, nunca «nada a dizer»;
  · --dry-run não move estado corrompido, não cria pasta nem lock e não diz «avisado»; pasta de estado/lock que não abre, ou rodada que quebra por dentro = UM notify por rodada, nunca silêncio;
  · config sem a chave `hosts`, com `hosts` vazio ou com piso torto (float, texto, 0) = nota visível à frente do resumo e no stderr;
  · estado que não grava = barulho (notify a cada rodada), nunca silêncio; o mail não sai sem estado (seria uma bead por rodada). Os 5 achados RARO de ga-g69qn7l moram em `test_host_disk_floor_watch_raros.py`.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_host_disk_floor_watch.py`.
"""
import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "host-disk-floor-watch.py")
spec = importlib.util.spec_from_file_location("host_disk_floor_watch", SCRIPT)
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)

T0 = 1_800_000_000.0  # «agora» fixo das rodadas
MIN = 60.0
FAKE = r"""#!/bin/sh
# registra a chamada e responde como o teste mandou (a pasta do fake traz os arquivos de resposta)
D="$(dirname "$0")"
printf '%s\n' "$(basename "$0") $(printf '%s' "$*" | tr '\n' ' ')" >> "$D/calls.log"
case "$(basename "$0")" in
  bd)
    case "$*" in
      *" list "*) [ -f "$D/bd-list.rc" ] && exit "$(cat "$D/bd-list.rc")"; cat "$D/bd-list.json" 2>/dev/null || echo '[]' ;;
      *" create "*) if [ -f "$D/bd-create.rc" ]; then [ -f "$D/bd-create.cria" ] && echo '[{"id":"ga-criada"}]' > "$D/bd-list.json"; exit "$(cat "$D/bd-create.rc")"; fi; echo "ga-novabead" ;;
      *" comment "*) [ -f "$D/bd-comment.rc" ] && exit "$(cat "$D/bd-comment.rc")"; exit 0 ;;
    esac ;;
  gc) [ -f "$D/gc.rc" ] && exit "$(cat "$D/gc.rc")"; exit 0 ;;
  notify) [ -f "$D/notify.rc" ] && exit "$(cat "$D/notify.rc")"; exit 0 ;;
esac
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.city = os.path.join(self.tmp.name, "city")
        self.bin = os.path.join(self.tmp.name, "bin")
        self.state = os.path.join(self.tmp.name, "state")
        os.makedirs(os.path.join(self.city, ".gc"))
        os.makedirs(self.bin)
        for n in ("bd", "gc", "notify"):
            p = os.path.join(self.bin, n)
            with open(p, "w") as fh:
                fh.write(FAKE)
            os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)
        self.config({"hosts": {"mini16": {"cap": 3, "admission": {"disk_min_gb": 15}}, "mbp": {"cap": 4, "sleeps": True}}})

    # -- montagem
    def config(self, d):
        with open(os.path.join(self.city, ".gc", "session-ssh.json"), "w") as fh:
            json.dump(d, fh)

    def amostras(self, linhas, fim=T0 - MIN):
        """linhas: lista de {host: leitura}, da mais antiga à mais nova; a última é `fim`, as outras a cada 5 min para trás."""
        n = len(linhas)
        with open(os.path.join(self.city, ".gc", "host-resources.jsonl"), "w") as fh:
            for i, hs in enumerate(linhas):
                fh.write(json.dumps({"v": 1, "ts": fim - 300 * (n - 1 - i), "hosts": hs}) + "\n")

    def resp(self, nome, conteudo):
        with open(os.path.join(self.bin, nome), "w") as fh:
            fh.write(str(conteudo))

    def calls(self):
        try:
            with open(os.path.join(self.bin, "calls.log")) as fh:
                return fh.read().splitlines()
        except FileNotFoundError:
            return []

    def n(self, prefixo):
        return sum(1 for c in self.calls() if prefixo in c)

    def rodar(self, agora=T0, *extra):
        env = dict(os.environ, GC_CITY_PATH=self.city, HDW_STATE_DIR=self.state, HDW_BD=os.path.join(self.bin, "bd"),
                   HDW_GC=os.path.join(self.bin, "gc"), HDW_NOTIFY=os.path.join(self.bin, "notify"), PATH="/usr/bin:/bin")
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--city", self.city, "--agora", str(agora), *extra], capture_output=True, text=True, env=env, timeout=120)
        return p

    def estado(self):
        with open(os.path.join(self.state, "state.json")) as fh:
            return json.load(fh)


def ok(g, **k):
    return dict({"cpu": 10.0, "ram": 40.0, "disco": g}, **k)


class TestAvaliar(unittest.TestCase):
    """O veredito é puro: sem relógio, sem disco, sem rede."""

    def av(self, valores, piso=15, **kw):
        am = [(T0 - 300 * (len(valores) - 1 - i), {"h": ok(v) if v is not None else {"erro": "ssh 255"}}) for i, v in enumerate(valores)]
        return W.avaliar("h", am, piso, kw.get("agora", T0))

    def test_tres_abaixo_e_incidente(self):
        self.assertEqual(self.av([8.6, 3.1, 3.1])[0], "ABAIXO")

    def test_so_duas_abaixo_nao_abre(self):
        self.assertEqual(self.av([20, 3.1, 3.1])[0], "MEIO")

    def test_uma_amostra_so_nao_abre(self):
        self.assertEqual(self.av([3.1])[0], "MEIO")

    def test_exatamente_no_piso_nao_e_abaixo(self):
        self.assertEqual(self.av([15, 15, 15])[0], "MEIO")  # o gate também deixa abrir sessão com disk_gb >= piso

    def test_histerese_na_faixa_entre_o_piso_e_piso_mais_2(self):
        self.assertEqual(self.av([16, 16, 16])[0], "MEIO")  # voltou ao piso mas ainda não folgou: não fecha incidente
        self.assertEqual(self.av([17, 17, 17])[0], "OK")

    def test_oscilar_em_volta_do_piso_nao_abre_nem_fecha(self):
        self.assertEqual(self.av([14.9, 15.1, 14.9])[0], "MEIO")

    def test_buraco_no_meio_nao_e_abaixo(self):
        self.assertEqual(self.av([3, 3, None])[0], "NAO_SEI")  # a mais nova é a que vale: sem `disco` nela, não sei
        self.assertEqual(self.av([3, None, 3])[0], "MEIO")  # buraco dentro das 3 últimas: nem ABAIXO nem OK
        self.assertEqual(self.av([3, 3, None, 3])[0], "MEIO")

    def test_host_cego_agora_e_nao_sei_nunca_folga(self):
        v, d = self.av([30, 30, None])
        self.assertEqual(v, "NAO_SEI")
        self.assertIn("ssh 255", d["motivo"])

    def test_df_ilegivel_e_nao_sei_com_o_motivo(self):
        am = [(T0 - 600 + 300 * i, {"h": {"cpu": 1, "ram": 1, "disco_erro": "df ilegível: ''"}}) for i in range(3)]
        v, d = W.avaliar("h", am, 15, T0)
        self.assertEqual(v, "NAO_SEI")
        self.assertIn("df ilegível", d["motivo"])

    def test_amostra_velha_e_nao_sei(self):
        v, d = W.avaliar("h", [(T0 - 3600, {"h": ok(3)})] * 3, 15, T0)
        self.assertEqual(v, "NAO_SEI")
        self.assertIn("amostrador", d["motivo"])

    def test_numero_torto_vale_ausente(self):
        for torto in (True, "3", -1, float("nan"), float("inf"), None, [3]):
            am = [(T0 - 300 * (2 - i), {"h": {"disco": torto}}) for i in range(3)]
            self.assertEqual(W.avaliar("h", am, 15, T0)[0], "NAO_SEI", repr(torto))

    def test_zero_gb_e_disco_cheio_e_abaixo(self):
        self.assertEqual(self.av([0, 0, 0])[0], "ABAIXO")

    def test_sem_amostra_nao_sei(self):
        self.assertEqual(W.avaliar("h", [], 15, T0)[0], "NAO_SEI")


class TestConfig(Base):
    def test_piso_da_admissao_e_o_do_vigia(self):
        cfg, nota = W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))
        self.assertEqual(cfg["mini16"], (15, False))
        self.assertEqual(cfg["mbp"], (W.DEFAULT_PISO_GB, True))
        self.assertEqual(nota, "")

    def test_disk_floor_gb_vale_sem_admissao(self):
        self.config({"hosts": {"mini64": {"disk_floor_gb": 30}}})
        self.assertEqual(W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))[0]["mini64"], (30, False))

    def test_piso_torto_cai_no_padrao_com_nota(self):
        for torto in (0, -3, "15", True, 5000, 1.5):
            self.config({"hosts": {"h": {"admission": {"disk_min_gb": torto}}}})
            cfg, nota = W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))
            self.assertEqual(cfg["h"][0], W.DEFAULT_PISO_GB, repr(torto))
            self.assertIn("ilegível", nota)

    def test_config_ilegivel_nao_cala_o_vigia(self):
        with open(os.path.join(self.city, ".gc", "session-ssh.json"), "w") as fh:
            fh.write("{ isto não é json")
        cfg, nota = W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))
        self.assertEqual(cfg, {})
        self.assertIn("piso padrão", nota)
        # e a rodada ainda acusa um disco cheio com o piso padrão
        self.amostras([{"mini16": ok(2.0)}] * 3)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.n("bd -C %s create" % self.city), 1)

    def test_config_ausente_idem(self):
        os.remove(os.path.join(self.city, ".gc", "session-ssh.json"))
        self.amostras([{"mini16": ok(2.0)}] * 3)
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(self.n(" create "), 1)


class TestIncidente(Base):
    def abaixo(self, g=3.1):
        self.amostras([{"mini16": ok(g)}] * 3)

    def test_abaixo_abre_uma_bead_um_mail_um_notify(self):
        self.abaixo()
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(self.n("gc mail send mayor"), 1)
        self.assertEqual(self.n("notify -t"), 1)
        c = next(c for c in self.calls() if " create " in c)
        for esperado in ("--type bug", "--priority 0", "disk-floor:mini16", "next-action:mayor", "origem:host-disk-floor-watch", "3.1 GB"):
            self.assertIn(esperado, c)
        self.assertNotIn("exec:auto", c)  # a bead é de gente: o vigia não manda robô limpar disco
        st = self.estado()["mini16"]
        self.assertTrue(st["aberto"] and st["mail_ok"] and st["notify_ok"])
        self.assertEqual(st["bead"], "ga-novabead")

    def test_rodada_seguinte_nao_duplica_nada(self):
        self.abaixo()
        self.rodar()
        self.resp("bd-list.json", json.dumps([{"id": "ga-novabead"}]))
        for k in (1, 2, 3):
            self.amostras([{"mini16": ok(3.1)}] * 3, fim=T0 + 300 * k - MIN)  # o amostrador segue gravando
            self.assertEqual(self.rodar(T0 + 300 * k).returncode, 0)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(self.n("gc mail send"), 1)
        self.assertEqual(self.n("notify -t"), 1)  # abaixo do período de lembrete: silêncio

    def test_lembrete_a_cada_6h_so_notify(self):
        self.abaixo()
        self.rodar()
        self.amostras([{"mini16": ok(3.1)}] * 3, fim=T0 + 6 * 3600 - MIN)
        self.assertEqual(self.rodar(T0 + 6 * 3600).returncode, 0)
        self.assertEqual(self.n("notify -t"), 2)
        self.assertEqual(self.n("gc mail send"), 1)
        self.assertEqual(self.n(" create "), 1)

    def test_bd_que_nao_lista_nao_cria(self):
        self.abaixo()
        self.resp("bd-list.rc", 1)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.n(" create "), 0)
        self.assertEqual(self.n("gc mail send"), 0)
        self.assertNotIn("aberto", self.estado().get("mini16", {}))
        # volta o bd: na rodada seguinte abre
        os.remove(os.path.join(self.bin, "bd-list.rc"))
        self.rodar(T0 + 300)
        self.assertEqual(self.n(" create "), 1)

    def test_lista_ilegivel_tambem_nao_cria(self):
        self.abaixo()
        self.resp("bd-list.json", "isto não é json")
        self.rodar()
        self.assertEqual(self.n(" create "), 0)

    def test_bead_ja_aberta_com_o_rotulo_e_adotada_sem_duplicar(self):
        self.abaixo()
        self.resp("bd-list.json", json.dumps([{"id": "ga-velha"}]))  # estado perdido, bead da rodada anterior ainda aberta
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(self.n(" create "), 0)
        self.assertEqual(self.estado()["mini16"]["bead"], "ga-velha")
        self.assertEqual(self.n("gc mail send mayor"), 1)  # o vigia NÃO sabe se alguém foi avisado quando ela nasceu: mail duplicado é barato, alarme P0 perdido é o incidente
        self.assertEqual(self.n("notify -t"), 1)
        self.assertEqual(self.n("bd -C %s comment ga-velha" % self.city), 1)
        st = self.estado()["mini16"]
        self.assertTrue(st["mail_ok"] and st["notify_ok"])  # depois de mandar, vale como avisado: a rodada seguinte não repete

    def test_create_que_falha_tenta_de_novo_na_rodada_seguinte(self):
        self.abaixo()
        self.resp("bd-create.rc", 1)
        self.rodar()
        self.assertEqual(self.n("gc mail send"), 0)
        os.remove(os.path.join(self.bin, "bd-create.rc"))
        self.rodar(T0 + 300)
        self.assertEqual(self.n("gc mail send"), 1)
        self.assertTrue(self.estado()["mini16"]["aberto"])

    def test_mail_que_falha_repete_so_o_mail(self):
        self.abaixo()
        self.resp("gc.rc", 1)
        self.rodar()
        self.assertFalse(self.estado()["mini16"]["mail_ok"])
        self.assertTrue(self.estado()["mini16"]["aberto"])
        os.remove(os.path.join(self.bin, "gc.rc"))
        self.rodar(T0 + 300)
        self.assertTrue(self.estado()["mini16"]["mail_ok"])
        self.assertEqual(self.n(" create "), 1)  # a bead não se repete
        self.assertEqual(self.n("notify -t"), 1)

    def test_notify_que_falha_repete_na_rodada_seguinte(self):
        self.abaixo()
        self.resp("notify.rc", 1)
        self.rodar()
        self.assertFalse(self.estado()["mini16"]["notify_ok"])
        os.remove(os.path.join(self.bin, "notify.rc"))
        self.rodar(T0 + 300)
        self.assertTrue(self.estado()["mini16"]["notify_ok"])

    def test_estado_que_nao_grava_so_manda_o_notify_nunca_o_mail(self):
        # ga-g69qn7l: antes era silêncio (nenhum aviso, só exit 1), contra a regra do arquivo («duplicata a cada 10 min é melhor que silêncio»)
        self.abaixo()
        os.makedirs(self.state)
        os.makedirs(os.path.join(self.state, "state.json.tmp"))  # o .tmp é uma pasta: o os.replace não tem como gravar
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertEqual(self.n("gc mail send"), 0)  # sem estado o mail sairia (e viraria uma bead) a cada rodada
        self.assertEqual(self.n("notify -t"), 1)
        self.assertIn("estado", next(c for c in self.calls() if "notify -t" in c))

    def test_recuperou_comenta_a_bead_e_fecha_o_incidente_no_estado(self):
        self.abaixo()
        self.rodar()
        self.amostras([{"mini16": ok(21.0)}] * 3, fim=T0 + 3600)
        self.assertEqual(self.rodar(T0 + 3600 + MIN).returncode, 0)
        self.assertEqual(self.n("bd -C %s comment ga-novabead" % self.city), 1)
        self.assertFalse(self.estado()["mini16"]["aberto"])
        self.assertEqual(self.n("bd -C %s close" % self.city), 0)  # quem fecha a bead é gente

    def test_na_faixa_da_histerese_o_incidente_segue_aberto(self):
        self.abaixo()
        self.rodar()
        self.amostras([{"mini16": ok(16.0)}] * 3, fim=T0 + 3600)
        self.rodar(T0 + 3600 + MIN)
        self.assertTrue(self.estado()["mini16"]["aberto"])
        self.assertEqual(self.n("bd -C %s comment" % self.city), 0)

    def test_comentario_que_falha_mantem_o_incidente_aberto(self):
        self.abaixo()
        self.rodar()
        self.resp("bd-comment.rc", 1)
        self.amostras([{"mini16": ok(21.0)}] * 3, fim=T0 + 3600)
        self.rodar(T0 + 3600 + MIN)
        self.assertTrue(self.estado()["mini16"]["aberto"])  # tenta de novo na rodada seguinte, não perde o fechamento
        os.remove(os.path.join(self.bin, "bd-comment.rc"))
        self.rodar(T0 + 3600 + 300 + MIN)
        self.assertFalse(self.estado()["mini16"]["aberto"])

    def test_novo_incidente_depois_de_recuperar_abre_outra_bead_e_outro_mail(self):
        self.abaixo()
        self.rodar()
        self.amostras([{"mini16": ok(21.0)}] * 3, fim=T0 + 3600)
        self.rodar(T0 + 3600 + MIN)
        self.resp("bd-list.json", "[]")  # a bead velha foi fechada por gente
        self.amostras([{"mini16": ok(4.0)}] * 3, fim=T0 + 7200)
        self.rodar(T0 + 7200 + MIN)
        self.assertEqual(self.n(" create "), 2)
        self.assertEqual(self.n("gc mail send"), 2)

    def test_hosts_independentes(self):
        self.amostras([{"mini16": ok(3.0), "mini64": ok(300.0)}] * 3)
        self.rodar()
        self.assertEqual(self.n(" create "), 1)
        self.assertIn("disk-floor:mini16", next(c for c in self.calls() if " create " in c))

    def test_host_sem_piso_declarado_usa_o_padrao(self):
        self.amostras([{"mini64": ok(W.DEFAULT_PISO_GB - 1.0)}] * 3)
        self.rodar()
        self.assertEqual(self.n(" create "), 1)
        self.amostras([{"mini64": ok(W.DEFAULT_PISO_GB + 1.0)}] * 3, fim=T0 + 3600)
        self.rodar(T0 + 3600 + MIN)  # mesmo estado aberto: 11 GB não passa de piso + 2
        self.assertTrue(self.estado()["mini64"]["aberto"])

    def test_dry_run_nao_toca_em_nada(self):
        self.abaixo()
        p = self.rodar(T0, "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.calls(), [])
        self.assertIn("dry-run", p.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.state, "state.json")))


class TestCego(Base):
    def test_arquivo_ausente_e_rodada_cega_com_notify_e_exit_1(self):
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertIn("CEGA", p.stderr)
        self.assertEqual(self.n("notify -t Vigia de disco CEGO"), 1)
        self.assertEqual(self.n(" create "), 0)

    def test_cego_nao_repete_o_notify_antes_de_6h(self):
        self.rodar()
        self.rodar(T0 + 300)
        self.assertEqual(self.n("notify -t Vigia de disco CEGO"), 1)
        self.rodar(T0 + 6 * 3600 + 1)
        self.assertEqual(self.n("notify -t Vigia de disco CEGO"), 2)

    def test_arquivo_vazio_e_cego(self):
        open(os.path.join(self.city, ".gc", "host-resources.jsonl"), "w").close()
        self.assertEqual(self.rodar().returncode, 1)

    def test_so_lixo_no_arquivo_e_cego(self):
        with open(os.path.join(self.city, ".gc", "host-resources.jsonl"), "w") as fh:
            fh.write("lixo\n{\"ts\": true, \"hosts\": {}}\n[1,2]\n")
        self.assertEqual(self.rodar().returncode, 1)

    def test_amostrador_parado_e_cego(self):
        self.amostras([{"mini16": ok(3.0)}] * 3, fim=T0 - 2 * 3600)
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertIn("amostrador", p.stderr)
        self.assertEqual(self.n(" create "), 0)  # amostra velha NÃO é prova de disco cheio

    def test_linha_torta_no_meio_e_ignorada(self):
        with open(os.path.join(self.city, ".gc", "host-resources.jsonl"), "w") as fh:
            for i in range(3):
                fh.write(json.dumps({"v": 1, "ts": T0 - MIN - 300 * (2 - i), "hosts": {"mini16": ok(3.0)}}) + "\n")
                fh.write("{torta\n")
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(self.n(" create "), 1)

    def test_host_cego_que_nao_dorme_leva_um_notify_aos_30_min(self):
        leitura = {"mini16": {"erro": "ssh 255 timeout"}, "mbp": {"erro": "ssh 255"}}
        for k in range(8):
            self.amostras([leitura] * 3, fim=T0 + 300 * k - MIN)
            self.rodar(T0 + 300 * k)
        self.assertEqual(self.n("sem leitura"), 1)  # só o mini16: o MBP dorme, calado não é defeito
        self.assertIn("mini16", next(c for c in self.calls() if "sem leitura" in c))
        self.assertEqual(self.n(" create "), 0)  # cego NUNCA abre incidente de disco cheio

    def test_estado_que_deixou_de_gravar_nao_cala_o_host_cego(self):
        # ga-g69qn7l, irmão do achado 2: o notify de 30 min era `salvar_st() and notify(...)`: estado sem gravar = host cego calado
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            json.dump({"mini16": {"cego_desde": T0 - 3600}}, fh)  # a contagem de cegueira já estava no estado
        os.makedirs(os.path.join(self.state, "state.json.tmp"))  # e agora o disco não grava mais
        self.amostras([{"mini16": {"erro": "ssh 255"}}] * 3)
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertEqual(self.n("sem leitura"), 1)
        self.assertIn("o estado não grava", p.stdout)
        self.amostras([{"mini16": {"erro": "ssh 255"}}] * 3, fim=T0 + 300 - MIN)
        self.rodar(T0 + 300)
        self.assertEqual(self.n("sem leitura"), 2)  # sem gravar, repete: barulho, nunca silêncio

    def test_o_resumo_diz_nao_sei_em_voz_alta(self):
        self.amostras([{"mini16": {"cpu": 1.0, "ram": 1.0}}] * 3)  # sampler antigo: sem o campo `disco`
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("mini16: NÃO SEI", p.stdout)

    def test_voltar_a_ler_zera_a_contagem_de_cegueira(self):
        for k in range(8):
            leitura = {"mini16": {"erro": "x"}} if k in (0, 1, 2, 3, 4) else {"mini16": ok(40.0)}
            self.amostras([leitura] * 3, fim=T0 + 300 * k - MIN)
            self.rodar(T0 + 300 * k)
        self.assertEqual(self.n("sem leitura"), 0)
        self.assertNotIn("cego_desde", self.estado()["mini16"])


class TestEstadoCorrompido(Base):
    def test_estado_ilegivel_recomeca_e_guarda_o_arquivo(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            fh.write("{ corrompido")
        self.amostras([{"mini16": ok(40.0)}] * 3)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.state, "state.json.corrompido")))
        self.assertIn("recomeço", p.stderr)

    def test_estado_corrompido_com_disco_cheio_nao_duplica_a_bead_aberta(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            fh.write("[]")  # válido como JSON, errado como estado
        self.amostras([{"mini16": ok(3.0)}] * 3)
        self.resp("bd-list.json", json.dumps([{"id": "ga-velha"}]))
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(self.n(" create "), 0)

    def test_estado_de_host_torto_recomeca_so_aquele_host(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            json.dump({"mini16": "torto"}, fh)
        self.amostras([{"mini16": ok(40.0)}] * 3)
        self.assertEqual(self.rodar().returncode, 0)


class TestUso(Base):
    def test_agora_torto_e_uso(self):
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--city", self.city, "--agora", "ontem"], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 2)

    def test_duas_rodadas_ao_mesmo_tempo_a_segunda_pula(self):
        import fcntl
        os.makedirs(self.state)
        with open(os.path.join(self.state, "lock"), "w") as lk:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.amostras([{"mini16": ok(3.0)}] * 3)
            p = self.rodar()
        self.assertEqual(p.returncode, 0)
        self.assertIn("pulei", p.stdout)
        self.assertEqual(self.calls(), [])


class TestAdocaoNaoAssumeAviso(Base):
    """Bloqueio 1 do gate (ga-6asphb3): bead aberta achada por bead_find NÃO prova que alguém foi avisado."""

    def abaixo(self):
        self.amostras([{"mini16": ok(3.1)}] * 3)

    def test_estado_que_nao_gravou_depois_de_criar_a_bead_avisa_na_rodada_seguinte(self):
        self.abaixo()
        os.makedirs(self.state)
        os.makedirs(os.path.join(self.state, "state.json.tmp"))  # o save não tem como gravar
        p1 = self.rodar()
        self.assertEqual(p1.returncode, 1)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(self.n("gc mail send"), 0)  # sem estado, o mail não sai (rodada 1); só o notify «o estado não grava» (ga-g69qn7l)
        self.assertEqual(self.n("notify -t"), 1)
        os.rmdir(os.path.join(self.state, "state.json.tmp"))  # o disco voltou
        self.resp("bd-list.json", json.dumps([{"id": "ga-novabead"}]))  # a bead da rodada 1 está aberta
        p2 = self.rodar(T0 + 300)
        self.assertEqual(p2.returncode, 0, p2.stderr)
        self.assertEqual(self.n(" create "), 1)  # não duplica a bead
        self.assertEqual(self.n("gc mail send mayor"), 1)  # mas o Mayor É avisado: o único rastro antes era a P0
        self.assertEqual(self.n("notify -t"), 2)  # o da rodada 1 (estado) + o do incidente

    def test_create_que_cria_e_depois_erra_nao_deixa_o_incidente_mudo(self):
        self.abaixo()
        self.resp("bd-create.rc", 1)  # o bd criou a bead e voltou rc 1 / estourou o prazo (Dolt lento sob pressão de disco)
        self.resp("bd-create.cria", "1")
        self.rodar()
        self.assertEqual(self.n("gc mail send"), 0)
        self.assertEqual(self.n("sem bead"), 1)  # o bd está fora: o notify «sem bead» sai (ga-g69qn7l)
        os.remove(os.path.join(self.bin, "bd-create.rc"))
        p2 = self.rodar(T0 + 300)
        self.assertEqual(p2.returncode, 0, p2.stderr)
        self.assertEqual(self.n(" create "), 1)  # a rodada 2 adotou a bead criada pela 1
        self.assertEqual(self.estado()["mini16"]["bead"], "ga-criada")
        self.assertEqual(self.n("gc mail send mayor"), 1)
        self.assertEqual(self.n("notify -t"), 2)  # o «sem bead» da rodada 1 + o do incidente

    def test_adotada_com_mail_que_falha_repete_so_o_mail(self):
        self.abaixo()
        self.resp("bd-list.json", json.dumps([{"id": "ga-velha"}]))
        self.resp("gc.rc", 1)
        self.rodar()
        self.assertFalse(self.estado()["mini16"]["mail_ok"])
        os.remove(os.path.join(self.bin, "gc.rc"))
        self.rodar(T0 + 300)
        self.assertTrue(self.estado()["mini16"]["mail_ok"])
        self.assertEqual(self.n("notify -t"), 1)


class TestHostAusente(Base):
    """Bloqueio 2 do gate: host fora das 3 últimas amostras NÃO é «nada a dizer»."""

    def sem_mini16(self, k):
        self.amostras([{"mini64": ok(400.0)}] * 3, fim=T0 + 300 * k - MIN)

    def test_incidente_aberto_de_host_que_sumiu_das_amostras_fala_nao_sei_e_avisa_aos_30_min(self):
        self.amostras([{"mini16": ok(3.1), "mini64": ok(400.0)}] * 3)
        self.rodar()
        self.assertTrue(self.estado()["mini16"]["aberto"])
        for k in range(1, 9):
            self.sem_mini16(k)
            p = self.rodar(T0 + 300 * k)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("mini16: ", p.stdout)  # o host não some do resumo
        self.assertIn("mini16: NÃO SEI", p.stdout)
        self.assertEqual(self.n("sem leitura"), 1)  # o mini16 não dorme: 30 min cego = UM notify
        self.assertIn("mini16", next(c for c in self.calls() if "sem leitura" in c))
        self.assertTrue(self.estado()["mini16"]["aberto"])  # cego não fecha incidente

    def test_host_do_config_que_nunca_foi_amostrado_nao_e_folga(self):
        for k in range(8):
            self.sem_mini16(k)
            p = self.rodar(T0 + 300 * k)
            self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("mini16: NÃO SEI", p.stdout)
        self.assertEqual(self.n("sem leitura"), 1)
        self.assertEqual(self.n(" create "), 0)  # cego NUNCA abre incidente de disco cheio

    def test_host_que_dorme_ausente_aparece_no_resumo_sem_notify(self):
        for k in range(8):
            self.sem_mini16(k)
            p = self.rodar(T0 + 300 * k)
        self.assertIn("mbp: NÃO SEI", p.stdout)
        self.assertNotIn("mbp", " ".join(c for c in self.calls() if "sem leitura" in c))  # o MBP dorme: calado não é defeito

    def test_voltou_a_aparecer_zera_a_cegueira(self):
        for k in range(3):
            self.sem_mini16(k)
            self.rodar(T0 + 300 * k)
        self.amostras([{"mini16": ok(40.0), "mini64": ok(400.0)}] * 3, fim=T0 + 3000)
        self.rodar(T0 + 3000 + MIN)
        self.assertNotIn("cego_desde", self.estado()["mini16"])


class TestDryRunNaoMuda(Base):
    def test_dry_run_nao_renomeia_estado_corrompido(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            fh.write("{ corrompido")
        self.amostras([{"mini16": ok(40.0)}] * 3)
        p = self.rodar(T0, "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.state, "state.json")))
        self.assertFalse(os.path.exists(os.path.join(self.state, "state.json.corrompido")))

    def test_dry_run_nao_cria_a_pasta_nem_o_lock(self):
        self.amostras([{"mini16": ok(40.0)}] * 3)
        self.assertEqual(self.rodar(T0, "--dry-run").returncode, 0)
        self.assertFalse(os.path.exists(self.state))

    def test_dry_run_nao_diz_avisado_para_host_cego(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            json.dump({"mini16": {"cego_desde": T0 - 3600}}, fh)
        self.amostras([{"mini16": {"erro": "ssh 255"}}] * 3)
        p = self.rodar(T0, "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("avisado", p.stdout.replace("dry-run: avisaria", ""))
        self.assertIn("dry-run", p.stdout)
        self.assertEqual(self.calls(), [])


class TestEstadoNaoAbre(Base):
    def test_pasta_de_estado_que_nao_abre_vira_um_notify_por_rodada_nao_silencio(self):
        self.amostras([{"mini16": ok(3.0)}] * 3)
        with open(self.state, "w") as fh:  # a «pasta» de estado é um arquivo: makedirs falha
            fh.write("x")
        for k in range(2):
            p = self.rodar(T0 + 300 * k)
            self.assertEqual(p.returncode, 1)
        self.assertEqual(self.n("notify -t"), 2)  # um por rodada: duplicata a cada 10 min é melhor que silêncio
        self.assertIn("FALHOU", next(c for c in self.calls() if "notify -t" in c))
        self.assertEqual(self.n(" create "), 0)

    def test_rodada_que_quebra_por_dentro_tambem_vira_notify_nao_traceback_mudo(self):
        os.makedirs(self.state)
        with open(os.path.join(self.state, "state.json"), "w") as fh:
            json.dump({"mini16": {"aberto": True, "cego_desde": "ontem"}}, fh)  # tipo torto: a conta de minutos estoura
        self.amostras([{"mini64": ok(400.0)}] * 3)
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertEqual(self.n("notify -t"), 1)
        self.assertIn("FALHOU", next(c for c in self.calls() if "notify -t" in c))


class TestConfigNotaVisivel(Base):
    def test_config_sem_a_chave_hosts_diz_a_nota(self):
        self.config({"outra": 1})
        cfg, nota = W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))
        self.assertEqual(cfg, {})
        self.assertIn("hosts", nota)

    def test_config_com_hosts_vazio_diz_a_nota(self):
        self.config({"hosts": {}})
        self.assertIn("hosts", W.ler_config(os.path.join(self.city, ".gc", "session-ssh.json"))[1])

    def test_nota_vem_no_comeco_da_linha_e_no_stderr(self):
        self.config({"hosts": {"mini16": {"admission": {"disk_min_gb": 12.5}}}})  # o freio do gate só aceita inteiro: 12.5 não vale
        self.amostras([{"mini16": ok(40.0)}] * 3)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        linha = p.stdout.strip()
        self.assertTrue(linha.startswith("host-disk-floor-watch: NOTA:"), linha)
        self.assertIn("piso de mini16 ilegível", p.stderr)


class TestPlist(unittest.TestCase):
    PLIST = os.path.join(HERE, "com.gascity.host-disk-floor-watch.plist")

    def test_plist_existe_e_aponta_para_o_script(self):
        import plistlib
        with open(self.PLIST, "rb") as fh:
            d = plistlib.load(fh)
        self.assertEqual(d["Label"], "com.gascity.host-disk-floor-watch")
        self.assertTrue(d["ProgramArguments"][-1].endswith("/scripts/host-disk-floor-watch.py"))
        self.assertGreaterEqual(d["StartInterval"], 300)  # não mais rápido que o amostrador: ler a mesma amostra duas vezes não diz nada novo
        self.assertTrue(d["RunAtLoad"])
        self.assertIn("GC_CITY_PATH", d["EnvironmentVariables"])


if __name__ == "__main__":
    unittest.main()
