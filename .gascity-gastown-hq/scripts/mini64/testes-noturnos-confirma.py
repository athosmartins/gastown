#!/usr/bin/env python3
"""testes-noturnos-confirma.py — da noite COMPLETA do 64 para a lista de regressões CONFIRMADAS que a order hetzner-wa-suite-newfail lê (ga-ke5w2ie.23). Python 3.9+, só biblioteca padrão.

## Contents
  Regra · Arquivo · Três estados · Uso

REGRA (a do item wa-suite do lastro do nó, ga-r4lw72): falha NOVA numa noite COMPLETA (não estava na linha de base) que AINDA reprova na noite COMPLETA seguinte é CONFIRMADA; o id fica até o teste passar.
  Falha de uma noite só (flake) nunca é avisada. Noite que não foi COMPLETA (INERTE, FALHOU, PULADO) não chama este script: nada anda.
ARQUIVO (um só, gravado de uma vez): wa-suite.confirmed = {"v":1,"main":<sha da última noite>,"day":<dia>,"items":{id:{from,to,seen}},"pending":{id:{from,to}}}. `v`, `main` e `items` são o formato que o
  hetzner-ballast-newfail.py (fonte wa-suite) já lê; `pending` (nova na noite anterior, ainda sem a 2ª) e `day` são daqui e ele ignora. from = sha da noite COMPLETA anterior ("?" na 1ª),
  to = sha da noite em que o id apareceu, seen = sha da noite que confirmou. A mesma noite (--day igual ao do arquivo) não anda duas vezes: uma 2ª rodada no mesmo dia não confirma nada, e uma falha que só ela achou o nightly já pôs na linha de base: nunca vira pendente (só o e-mail daquela rodada a lista).
TRÊS ESTADOS: lista de hoje ou de novas que não leio (não abre, linha que não é um id em JSON) NÃO é «nenhuma falha»: rc 3 e nada é gravado (senão uma leitura ruim apagaria o que está confirmado).
  Arquivo anterior que não leio (não abre por outro motivo que ENOENT: permissão, caminho que não alcanço, elo em loop, pasta no lugar; JSON ruim; forma errada) = rc 3, nunca sobrescrito. Só ENOENT = 1ª noite.
  O que este script NÃO sabe é se uma lista de novas VAZIA que li quer dizer «nenhuma nova» ou «não sei»: o nightly a deixa vazia nos dois casos (comparação ok sem novas, ou comparação indisponível, e aí a linha de base pode
  ter avançado). Quem garante é o chamador: o driver testes-noturnos.sh só o chama com a comparação da noite «ok» (campo compare do jsonl do nightly) e a linha de base avançada nela.
USO: testes-noturnos-confirma.py ARQUIVO --day AAAA-MM-DD --sha SHA --cur FALHAS-DE-HOJE --new NOVAS-DE-HOJE   (as duas listas: um id em JSON por linha, as do hetzner-nightly-tests.sh; --new só vale de uma comparação «ok»)"""
import argparse
import json
import os
import sys


def die(rc, msg):
    print("testes-noturnos-confirma: %s" % msg, file=sys.stderr)
    sys.exit(rc)


def ids(path):
    """Ids de teste de uma lista (um JSON string por linha). Vazio (arquivo sem linhas) → set(); falhou/ilegível (não abre, linha que não é string JSON) → None."""
    try:
        with open(path, encoding="utf-8") as f:
            vals = [json.loads(x) for x in f.read().split("\n") if x]
    except (OSError, ValueError, RecursionError):
        return None
    return set(vals) if all(isinstance(v, str) for v in vals) else None


def load(path):
    """(estado, motivo). Sem o arquivo (o open diz ENOENT) → ({}, ''): 1ª noite. Falhou/ilegível (não abre por outro motivo, não é JSON, forma errada) → (None, motivo): nunca sobrescrevo o que não li."""
    # vazio (ENOENT) → 1ª noite; falhou (EACCES, ENOTDIR, ELOOP, EIO, pasta no lugar) → ilegível, nunca «1ª noite»: os.path.exists dá False em todos eles e o estado de ontem seria sobrescrito
    try:
        with open(path, encoding="utf-8") as f:
            v = json.load(f)
    except FileNotFoundError:
        return {}, ""
    except (OSError, ValueError, RecursionError) as e:
        return None, "%s ilegível (%s)" % (path, type(e).__name__)
    ok = isinstance(v, dict) and v.get("v") == 1 and isinstance(v.get("main"), str) and isinstance(v.get("day"), str)
    for key, fields in (("items", ("from", "to", "seen")), ("pending", ("from", "to"))):
        d = v.get(key) if ok else None
        ok = ok and isinstance(d, dict) and all(isinstance(x, dict) and all(isinstance(x.get(f), str) for f in fields) for x in d.values())
    return (v, "") if ok else (None, "%s com forma errada" % path)


def main(argv):
    ap = argparse.ArgumentParser(prog="testes-noturnos-confirma.py")
    ap.add_argument("file")
    for k in ("day", "sha", "cur", "new"):
        ap.add_argument("--" + k, required=True)
    a = ap.parse_args(argv)
    cur, new = ids(a.cur), ids(a.new)
    if cur is None or new is None:
        die(3, "não li as falhas de hoje (%s) ou as novas (%s): nada foi gravado (lista que não li não é lista vazia)" % (a.cur, a.new))
    old, why = load(a.file)
    if old is None:
        die(3, "%s: nada foi gravado" % why)
    if old.get("day") == a.day:
        print("testes-noturnos-confirma: a noite %s já foi processada: nada a fazer" % a.day)
        return 0
    items = {i: v for i, v in old.get("items", {}).items() if i in cur}    # confirmada que ainda reprova fica; a que passou sai
    for i, v in old.get("pending", {}).items():                               # nova ontem e reprova hoje também → confirmada agora
        if i in cur and i not in items:
            items[i] = dict(v, seen=a.sha)
    pending = {i: {"from": old.get("main", "?"), "to": a.sha} for i in sorted(new) if i not in items}
    try:
        tmp = a.file + ".tmp"
        os.makedirs(os.path.dirname(os.path.abspath(a.file)), exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"v": 1, "main": a.sha, "day": a.day, "items": items, "pending": pending}, f, sort_keys=True)
        os.replace(tmp, a.file)
    except OSError as e:
        die(3, "NÃO gravei %s (%s): a próxima noite recalcula a partir do arquivo antigo" % (a.file, e))
    print("testes-noturnos-confirma: noite %s @%s: %d confirmada(s), %d nova(s) esperando a 2ª noite" % (a.day, a.sha, len(items), len(pending)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
