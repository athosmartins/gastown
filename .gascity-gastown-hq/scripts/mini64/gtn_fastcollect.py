"""gtn_fastcollect.py — plugin do pytest do lote noturno do mini 64 (ga-svly3kb.2.4): a pasta dos testes é varrida UMA vez por worker, não uma vez por arquivo do lote.

## Contents
  O problema · O que o plugin faz · Quando fica inerte · Onde roda

O PROBLEMA: o lote chega ao pytest como uma lista de ARQUIVOS (525 por lote, todos sob tests/, que tem ~6000 entradas). No pytest 9 `Session.collect` recoleta a pasta-pai de CADA arquivo dado na linha de comando:
  o último nível de um argumento que é arquivo roda `_collect_one_node(pasta, handle_dupes=False)` (o `False` serve a quem passa o MESMO arquivo duas vezes e quer os testes duplicados), e a recoleta chama
  `pytest_ignore_collect` em cada entrada da pasta (e `_in_venv` faz um stat por entrada). Custo por worker do xdist ≈ arquivos × entradas (525 × 6000 ≈ 3 milhões de chamadas; ~130 s de CPU por worker, extrapolado de 21 s medidos para 100 arquivos), e
  cada worker coleta o lote INTEIRO antes de o primeiro teste rodar. No 64, com `nice -n 10` e load 60-90, é o que explica os lotes de 03/12 e 04/12 que passaram de 3600 s sem nenhum teste sair (o prazo matou os 12).
O QUE O PLUGIN FAZ: troca `Session._collect_one_node` por uma versão que trata COLETOR DE PASTA (`nodes.Directory`: Dir e Package) como `handle_dupes=True`, isto é, usa o cache de coleta que o pytest já tem
  (`Session._collection_cache`, zerado a cada `perform_collect`). A pasta é varrida uma vez e cada arquivo do lote a reaproveita. O que NÃO muda: arquivo (módulo) dado duas vezes continua sendo coletado duas
  vezes (a exceção é só para pasta), e a falha de coleta de uma pasta é relatada na 1ª vez, como já era para pasta dada por nome. Medido (100 arquivos do lote 01): 21 s → 6 s de CPU, os mesmos 1241 testes.
QUANDO FICA INERTE: este pytest sem `Session._collect_one_node` ou sem `nodes.Directory`, ou com assinatura diferente de `(self, node, handle_dupes)`: não toca em nada e a coleta fica correta, só lenta. O motivo sai
  numa linha `GTN-COLLECT: ...` no resumo do pytest (quem lê o .out do lote vê se a coleta rápida valeu; inerte = coleta lenta e o lote pode estourar o prazo).
ONDE RODA: carregado pelo testes-noturnos-run.py com `-p gtn_fastcollect` (o xdist repassa o `-p` aos workers, que são quem coleta). Não é carregado pelo gate nem pelo nightly do nó."""
import inspect


def instalar(main_mod, nodes_mod):
    """(ok, texto). ok=True: a troca está feita (ou já estava). ok=False: nada foi tocado e o texto diz por quê. Nunca levanta: coleta lenta é correta, plugin que quebra a coleta não é."""
    sess = getattr(main_mod, "Session", None)
    directory = getattr(nodes_mod, "Directory", None)
    orig = getattr(sess, "_collect_one_node", None)
    if sess is None or directory is None or orig is None:
        return False, "inerte: este pytest nao tem Session._collect_one_node ou nodes.Directory (coleta correta, so lenta)"
    if getattr(orig, "_gtn_fastcollect", False):
        return True, "ativo (ja instalado)"
    try:
        params = list(inspect.signature(orig).parameters)
    except (TypeError, ValueError):
        params = None
    if params != ["self", "node", "handle_dupes"]:
        return False, "inerte: a assinatura de Session._collect_one_node nao e (self, node, handle_dupes): %r (coleta correta, so lenta)" % (params,)

    def _collect_one_node(self, node, handle_dupes=True):
        if not handle_dupes and isinstance(node, directory):
            handle_dupes = True   # pasta recoletada por arquivo dado na linha de comando: usa o cache (arquivo dado 2 vezes continua duplicando)
        return orig(self, node, handle_dupes)

    _collect_one_node._gtn_fastcollect = True
    sess._collect_one_node = _collect_one_node
    return True, "ativo"


def pytest_configure(config):
    try:
        from _pytest import main as main_mod, nodes as nodes_mod
        _, txt = instalar(main_mod, nodes_mod)
    except Exception as e:   # um import ou um getattr estranho: o plugin nunca derruba a coleta
        txt = "inerte: %s: %s (coleta correta, so lenta)" % (type(e).__name__, e)
    config._gtn_fastcollect = txt


def pytest_terminal_summary(terminalreporter):
    terminalreporter.write_line("GTN-COLLECT: %s" % getattr(terminalreporter.config, "_gtn_fastcollect", "inerte: pytest_configure nao rodou"))
