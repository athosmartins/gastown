"""ga-jutun0n (achado RARO do gate em ga-z03ze0m): o que `despachadas` conta depende da REDAÇÃO exata das linhas que o pilot-dispatcher.sh escreve no log.
O funil lê o log com duas regex (`DESPACHO` e `TOPUP`, production-funnel.py); se alguém reescrever a linha no dispatcher, a regex para de casar e `despachadas` cai em silêncio para o que sobrou, sem sinal nenhum.
Os outros testes do funil alimentam a regex com linhas ESCRITAS À MÃO neste lado, então não veem a deriva. Este lê o EMISSOR: pega a instrução `log "…"` do próprio dispatcher, roda-a no bash com o `log()` de verdade
(só o `date` é fixado) e passa a linha que ela produz pelo `ler_pilot` e pela célula `despachadas`.

- a linha de SUCESSO do top-up do pool (`ga-93yxc: pool top-up — <pool> session spawned for <bead>. […]`) conta, com o id da bead (com ponto também);
- a linha de TENTATIVA do top-up (`… — spawning.`) NÃO conta: o spawn pode falhar;
- as 3 linhas `Dispatch complete` (sling, node, rig-native) contam, cada uma com o id da bead;
- o número de instruções emissoras é fixo (1 sucesso, 1 tentativa, 3 `Dispatch complete`): reescrever UMA das três sem mexer nas outras deixaria as outras passando, e o contador cobre isso. Achou 0 ou 2+ → o teste REPROVA (nunca pula) e diz o que atualizar.
  Um 4º emissor legítimo também reprova: é uma forma nova de despacho, e quem a escreve decide se a `DESPACHO` a cobre.
- o dispatcher ilegível, vazio, sem o `log()` ou com a linha que não roda no bash → reprova (vazio e falhou não podem dar o mesmo resultado que «conta»); `TestFalhaDoProprioLevantamento` prova cada um desses estados.

Variável de ambiente `PILOT_DISPATCHER_SH` troca o dispatcher lido (é como se prova que o teste pega a reescrita: mutante do dispatcher).
Rode: `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_emissor_pilot.py`.
"""
import os
import re
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, W  # noqa: E402

DISPATCHER = os.environ.get("PILOT_DISPATCHER_SH") or os.path.join(HERE, "..", "packs", "town-deltas", "assets", "pilot-dispatcher.sh")
CARIMBO = "2026-12-06 10:07:00"  # o `date` do `log()` devolve isto: dentro da janela do dia 06 que os outros testes do funil usam
CABECA = "[2026-12-05 09:00:00] [pilot-dispatcher] === Pilot sweep start ==="
VARS = {  # o que as instruções emissoras leem; o id da bead de cada uma é o que o teste confere depois
    "_pool": "wa-worker", "_live": "1", "_max": "10", "_global": "2", "GC_VARIABLE_SESSION_MAX": "19",
    "_pending": "wa-x.4.2",
    "STORY_ID": "ga-st1", "_PNF_ALIAS": "dog-remote-1", "_SLING_TARGET": "dog", "BUILDER_TARGET": "dog-1",
    "SLING_BEAD_ID": "ga-sl1", "_DISPATCH_REUSE": "0", "_DISPATCH_SESS_STATE": "none",
}
# (nome, o que identifica a instrução emissora no dispatcher, quantas existem); o id de bead que cada uma escreve vem de VARS e é conferido nos testes
EMISSORES = (
    ("sucesso", lambda t: "pool top-up — " in t and " session spawned for " in t, 1),
    ("tentativa", lambda t: "pool top-up — " in t and t.endswith(" — spawning.\""), 1),
    ("dispatch_sling", lambda t: t.startswith("log \"Dispatch complete: sling_bead="), 1),
    ("dispatch_node", lambda t: t.startswith("log \"Dispatch complete (node): "), 1),
    ("dispatch_rig_native", lambda t: t.startswith("log \"Dispatch complete (rig-native): "), 1),
)
# a contagem total de `log "Dispatch complete` tem de bater com as 3 acima: a 4ª forma (ou uma reescrita que escapa dos 3 filtros) aparece aqui
TOTAL_DISPATCH = 3


def _ler_dispatcher(path):
    # vazio → arquivo sem linhas: os achados abaixo dão 0 emissores e REPROVAM; falhou/ilegível → devolve o erro, e todo teste reprova com ele (nunca pula, nunca conta como «nada a conferir»)
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read().split("\n"), None
    except OSError as e:
        return [], "não consegui ler o dispatcher %s: %s" % (path, e)


def _instrucoes_log(linhas):
    """As linhas que são UMA instrução `log "…"` inteira (as que o dispatcher escreve no log que o funil lê)."""
    return [t for t in (ln.strip() for ln in linhas) if t.startswith("log \"") and t.endswith("\"")]


def _renderizar(def_log, instrucao):
    """Roda a instrução emissora no bash com o `log()` do dispatcher e devolve (rc, stdout, stderr). Só o `date` é um stub (hora fixa, para a linha cair na janela do teste)."""
    script = "date() { echo '%s'; }\n%s\n%s\n" % (CARIMBO, def_log, instrucao)
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LC_ALL": "C"}
    env.update(VARS)
    p = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


def _levantar(path):
    """Acha, roda e confere as instruções emissoras do dispatcher em `path`. Devolve (erro, {nome: linha que o dispatcher escreve no log}); erro = None só se TUDO foi achado e rodou limpo."""
    linhas = {}
    corpo, err = _ler_dispatcher(path)
    if err:
        return err, linhas
    instrs = _instrucoes_log(corpo)
    defs = [t for t in (ln.strip() for ln in corpo) if re.match(r"log\(\)\s*\{.*\}$", t)]
    if len(defs) != 1:
        return "achei %d definições de `log()` de uma linha no dispatcher (esperava 1): o teste não sabe mais como a linha do log nasce — atualize-o" % len(defs), linhas
    for nome, acha, qtd in EMISSORES:
        achadas = [t for t in instrs if acha(t)]
        if len(achadas) != qtd:
            return ("emissor «%s»: achei %d instruções `log \"…\"` no dispatcher, esperava %d. Se alguém reescreveu a linha: a regex `%s` do production-funnel.py (e este teste) precisam acompanhar, "
                    "senão `despachadas` cai em silêncio. Achadas: %r" % (nome, len(achadas), qtd, "TOPUP" if nome in ("sucesso", "tentativa") else "DESPACHO", achadas)), linhas
        rc, out, serr = _renderizar(defs[0], achadas[0])
        saida = out.rstrip("\n").split("\n") if out else []
        if rc != 0 or len(saida) != 1 or not saida[0].startswith("[%s] [pilot-dispatcher] " % CARIMBO):
            return "emissor «%s»: a instrução não rodou limpa no bash com o `log()` do dispatcher (rc=%s, stdout=%r, stderr=%r): %s" % (nome, rc, out, serr, achadas[0]), linhas
        linhas[nome] = saida[0]
    total = [t for t in instrs if t.startswith("log \"Dispatch complete")]
    if len(total) != TOTAL_DISPATCH:
        return ("achei %d instruções `log \"Dispatch complete…` no dispatcher, esperava %d (sling, node, rig-native). Forma nova de despacho, ou uma das três reescrita? A `DESPACHO` do production-funnel.py "
                "tem de cobri-la. Achadas: %r" % (len(total), TOTAL_DISPATCH, total)), linhas
    return None, linhas


class Emissor(Mundo):
    pilot = [CABECA]
    erro = None
    linhas = {}   # nome → a linha que o dispatcher de verdade escreve no log

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.erro, cls.linhas = _levantar(DISPATCHER)

    def setUp(self):
        if self.erro:
            self.fail(self.erro)
        super().setUp()

    def eventos(self, *nomes):
        """Passa as linhas que o dispatcher escreve pelo `ler_pilot` de verdade e devolve (eventos [(tipo, bead)], ilegiveis)."""
        p = self.d + "/pilot-emissor.log"
        W(p, "\n".join([CABECA] + [self.linhas[n] for n in nomes]) + "\n")
        f = M.ler_pilot(p)
        self.assertEqual(f.estado, "ok")
        return [(k, n) for _t, k, n in f.ev], f.ilegiveis


class TestLinhaQueOPilotEscreve(Emissor):
    def test_a_linha_de_sucesso_do_top_up_conta_com_o_id_da_bead_e_o_ponto_final_nao_entra_nele(self):
        ev, ileg = self.eventos("sucesso")
        self.assertEqual((ev, ileg), ([("despacho", "wa-x.4.2")], 0), "linha emitida: %r" % self.linhas["sucesso"])

    def test_a_linha_de_tentativa_do_top_up_nao_conta(self):
        ev, ileg = self.eventos("tentativa")
        self.assertEqual((ev, ileg), ([], 0), "linha emitida: %r" % self.linhas["tentativa"])

    def test_cada_uma_das_tres_formas_de_dispatch_complete_conta_com_o_id_da_bead(self):
        for nome, bead in (("dispatch_sling", "ga-sl1"), ("dispatch_node", "ga-st1"), ("dispatch_rig_native", "ga-st1")):
            with self.subTest(nome):
                ev, ileg = self.eventos(nome)
                self.assertEqual((ev, ileg), ([("despacho", bead)], 0), "linha emitida: %r" % self.linhas[nome])


class TestCelulaDespachadas(Emissor):
    def test_as_linhas_do_dispatcher_viram_despachadas_e_a_tentativa_fica_de_fora(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join([CABECA] + [self.linhas[n] for n in self.linhas]) + "\n")
        cel = self.dia(self.rel(dias=2, horas=12), "2026-12-06")["despachadas"]
        # 4 despachos (3 formas de Dispatch complete + o sucesso do top-up) sobre 3 beads (ga-st1 vem por duas formas: node e rig-native) → valor 3, reenvios 1; a tentativa não entra
        self.assertEqual((cel["valor"], cel["reenvios"], cel.get("unidade")), (3, 1, "beads"), "linhas emitidas: %r" % self.linhas)
        self.assertFalse(cel.get("despacho_sem_bead"), "alguma linha do dispatcher perdeu o id da bead: %r" % cel)


class TestFalhaDoProprioLevantamento(unittest.TestCase):
    """Os três estados da leitura do dispatcher: achou / não achou / não consegui ler. Os dois últimos têm de dar ERRO, nunca o mesmo resultado de «achou»."""

    def escreve(self, texto):
        import tempfile
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        p = tmp.name + "/d.sh"
        W(p, texto)
        return p

    def test_dispatcher_que_nao_existe_e_erro_e_nao_zero_emissores_achados(self):
        erro, linhas = _levantar("/nao/existe/pilot-dispatcher.sh")
        self.assertIn("não consegui ler o dispatcher", erro or "")
        self.assertEqual(linhas, {})

    def test_dispatcher_ilegivel_por_ser_diretorio_e_erro(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            erro, linhas = _levantar(d)
        self.assertIn("não consegui ler o dispatcher", erro or "")
        self.assertEqual(linhas, {})

    def test_dispatcher_vazio_reprova_em_vez_de_nada_a_conferir(self):
        erro, linhas = _levantar(self.escreve(""))
        self.assertIn("definições de `log()`", erro or "")
        self.assertEqual(linhas, {})

    def test_dispatcher_com_log_mas_sem_os_emissores_reprova(self):
        erro, linhas = _levantar(self.escreve("log()  { echo \"[$(date '+%Y-%m-%d %H:%M:%S')] [pilot-dispatcher] $*\"; }\n"))
        self.assertIn("emissor «sucesso»: achei 0", erro or "")
        self.assertEqual(linhas, {})

    def test_dispatcher_de_verdade_levanta_sem_erro(self):
        erro, linhas = _levantar(DISPATCHER)
        self.assertIsNone(erro)
        self.assertEqual(sorted(linhas), sorted(n for n, _a, _q in EMISSORES))


if __name__ == "__main__":
    unittest.main()
