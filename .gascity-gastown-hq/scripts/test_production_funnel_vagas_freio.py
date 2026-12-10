"""wa-6dc94z: 📊 Painel › Funil de produção › «Vagas ocupadas» mostrava 0% (vermelho) com revisores e workers trabalhando.

Medido ao vivo em 10/12: o mini16 (cap 3) responde ao `list-running` com a lista vazia (rc 0, nenhum servidor tmux no socket do provider) e o `gate mini16` recusa
(`disco livre 13 GB abaixo do piso de 15 GB`, o freio de admissão). O indicador contava esse «0 de 3» como ocupação medida e o título do cartão (a MENOR ocupação entre
as máquinas medidas) ia a 0%, vermelho, embora o freio — não a falta de trabalho — segurasse a máquina fechada. Host que NÃO aceita sessão nova e não tem nenhuma viva não tem
ocupação a medir: é «sem leitura» (com o motivo do freio na nota), nunca 0%. E o veredito que não se consegue ler não decide por «aberto e ocioso»: também é «sem leitura».

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_vagas_freio.py`. Casos extras vão em OUTRO arquivo.
"""
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T  # noqa: E402

REASON = "disco livre 13 GB abaixo do piso de 15 GB"
# o provider falso responde às duas operações que o indicador usa: `list-running` (host em $GC_SSH_HOST) e `gate <host>` (JSON + exit 0 libera, 1 recusa, 2 não consultou)
PROV = (
    "case \"$1\" in\n"
    "list-running) case \"$GC_SSH_HOST\" in hetzner) printf 'dog-remote-a\\nwa-worker-remote-b\\n';; *) ;; esac;;\n"
    "gate) case \"$2\" in\n"
    "  mini16) printf '{\"admission\": true, \"cap\": 3, \"host\": \"mini16\", \"ok\": false, \"reason\": \"" + REASON + "\", \"slot_cap\": null}\\n'; exit 1;;\n"
    "  aberto) printf '{\"cap\": 3, \"host\": \"aberto\", \"ok\": true, \"reason\": \"host com folga\", \"slot_cap\": null}\\n'; exit 0;;\n"
    "  mudo) exit 2;;\n"
    "  lixo) printf 'isto nao e json\\n'; exit 0;;\n"
    "  nulo) printf '{\"host\": \"nulo\", \"ok\": null, \"reason\": \"dry-run\", \"slot_cap\": null}\\n'; exit 2;;\n"
    "esac;;\n"
    "esac\n"
)
HOSTS = {"hosts": {"hetzner": {"cap": 10}, "mini16": {"cap": 3}, "aberto": {"cap": 3}, "mudo": {"cap": 3}, "lixo": {"cap": 3}, "nulo": {"cap": 3}}}


class TestVagasHostFechadoPeloFreio(Mundo):
    hosts = HOSTS

    def setUp(self):
        super().setUp()
        self.prov(PROV)

    def test_host_fechado_pelo_freio_sem_sessao_nao_vira_zero_por_cento(self):
        v = M.ler_vagas(self.city, T)["mini16"]
        self.assertNotEqual(v["estado"], "ok")   # 0 de 3 num host que o freio fechou não é ocupação medida
        self.assertNotIn("pct", v)               # nunca «0%»
        self.assertNotIn("vivas", v)
        self.assertIn("disco livre 13 GB", v["nota"])   # o motivo do freio vai na nota do cartão

    def test_o_titulo_do_cartao_vale_a_menor_ocupacao_das_maquinas_que_se_mediu_e_nao_0_do_host_fechado(self):
        with open(self.city + "/.gc/session-ssh.json", "w", encoding="utf-8") as f:   # só os dois do caso real: o `aberto` (ocioso de verdade) puxaria o mínimo a 0 por direito
            json.dump({"hosts": {"hetzner": {"cap": 10}, "mini16": {"cap": 3}}}, f)
        a = M.montar(self.city, T, 1, 1)["agora"]
        self.assertEqual(a["vagas"]["hetzner"], {"estado": "ok", "vivas": 2, "cap": 10, "pct": 20.0})
        self.assertEqual(a["vagas_pior_pct"], 20.0)   # hetzner 2 de 10; o mini16 fechado não puxa o título a 0

    def test_so_um_host_remoto_e_ele_fechado_o_placar_diz_n_m_e_nao_0(self):
        # o caso do 08/12: nenhuma máquina remota com leitura útil → o indicador fica SEM número, não 0% vermelho
        with open(self.city + "/.gc/session-ssh.json", "w", encoding="utf-8") as f:
            json.dump({"hosts": {"mini16": {"cap": 3}}}, f)
        rel = M.montar(self.city, T, 1, 1)
        a = rel["agora"]
        self.assertEqual((a["vagas_pior_pct"], a["vagas_status"], a["vagas_medidas"]), (None, None, 0))
        self.assertIn("vagas n/m/80%", M.linha_placar(rel))

    def test_veredito_do_host_que_nao_se_consegue_ler_nao_decide_por_aberto_e_ocioso(self):
        v = M.ler_vagas(self.city, T)
        for h in ("mudo", "lixo", "nulo"):   # exit 2 sem saída · saída que não é JSON · `ok: null` (dry-run): não sei se o freio fechou
            self.assertEqual(v[h]["estado"], "nao_medido", h)
            self.assertNotIn("pct", v[h], h)

    def test_host_aberto_e_ocioso_segue_sendo_zero_medido(self):
        # o outro lado: o freio respondeu «livre» e não há sessão → 0 de 3 é ocupação real e fica vermelha (o conserto não esconde ociosidade de verdade)
        self.assertEqual(M.ler_vagas(self.city, T)["aberto"], {"estado": "ok", "vivas": 0, "cap": 3, "pct": 0.0})


if __name__ == "__main__":
    unittest.main()
