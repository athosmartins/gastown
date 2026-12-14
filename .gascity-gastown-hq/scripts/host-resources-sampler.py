#!/usr/bin/env python3
"""host-resources-sampler.py — CPU% e RAM% de CADA máquina da cidade, a cada 5 min, para o cartão «Funil de produção» (wa-l2qcy7.1). Python 3.9+, só biblioteca padrão.

Contents
  Uso · O que mede · Três estados · Saída

USO  host-resources-sampler.py [--city DIR] [--agora ISO|epoch] [--out ARQUIVO]
  Roda por launchd (com.gascity.host-resources-sampler, StartInterval 300). Mede o mini local (`mini64`) e cada host de .gc/session-ssh.json (hetzner, mbp, mini16…) por UM ssh cada, em paralelo,
  e acrescenta UMA linha a .gc/host-resources.jsonl: {"v":1,"ts":<epoch>,"hosts":{"mini64":{"cpu":14.0,"ram":59.0,"disco":481.2},"mbp":{"erro":"ssh 255 …"}}}. `disco` = GB livres do $HOME (`df -Pk`, a MESMA leitura do freio do gc-session-ssh); df que não leu = `disco_erro`, nunca 0. Só lê as máquinas: não abre sessão, não escreve nelas.
  O production-funnel.py lê esse arquivo e dá a média e o pico do dia local (campo `recursos` do JSON do funil).
O QUE MEDE  CPU% = 100 − ocioso (macOS: `iostat -c 2 -w 1`, a 2ª linha é o delta de 1 s; Linux: delta de /proc/stat em 1 s, ocioso = idle + iowait). RAM% = memória em uso (macOS: 100 − «System-wide memory free
  percentage» do `memory_pressure`, a MESMA leitura do freio de admissão do gc-session-ssh; Linux: 100 × (1 − MemAvailable/MemTotal)). O `top` NÃO serve: com o mini a load 100+ ele leva ~10 s por chamada.
  O sh remoto só imprime texto cru (chave=valor); a conta e a validação são deste arquivo, para serem testáveis sem ter o host.
TRÊS ESTADOS  host que mede = {"cpu","ram"}; host que NÃO mede (ssh 255, prazo, saída ilegível, número fora de 0..100) = {"erro": motivo} e NENHUMA chave cpu/ram: o MBP dorme e «sem leitura» nunca vira 0%.
  Retenção: ontem + hoje (dia local) e um teto de bytes; a rotação que falha só avisa, nunca bloqueia a amostra nem apaga o que não leu.
SAÍDA  uma linha de veredito no stdout: «OK n/n», «PARCIAL k/n (sem leitura: …)» (host calado é normal, exit 0) · exit 1 + «job falhou: …» no stderr se NENHUM host mediu ou a linha não foi gravada ·
  exit 0 + «execução anterior ainda roda» se a rodada anterior segue de pé (flock) · 2 = uso errado · 3 = erro interno nosso.
"""
from __future__ import annotations

import argparse
import calendar
import concurrent.futures
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import time

DEFAULT_CITY = "/Users/athos/gt/.gascity-gastown-hq"
LOCAL = "mini64"
PRAZO_S = 60  # por host, em paralelo (cabe nos 300 s da rodada): abrir o ssh ao Hetzner a 99% de CPU levou 6–25 s em 10/12; o sh em si leva ~1 s
CHECA_BYTES, TETO_BYTES = 256 * 1024, 1024 * 1024  # a rotação só relê o arquivo acima de 256 KB (ontem + hoje = ~150 KB); o teto de 1 MB é guarda contra arquivo fugido, a idade é quem corta
DEST_OK = re.compile(r"[A-Za-z0-9._@:-]+")  # destino ssh: nada que comece com «-» (viraria opção do ssh) nem com espaço
NUM = re.compile(r"[0-9]+(?:\.[0-9]+)?")
INTEIRO = re.compile(r"[0-9]+")
JSON_RUIM = (ValueError, RecursionError)  # `json.load(s)` num texto fundo demais levanta RecursionError, que NÃO é ValueError: quem lê JSON de fora (a config editada à mão, uma linha do jsonl) pega os dois, senão o job cai com exit 3 por um texto torto (wa-0wdqt8; o mesmo nome e a mesma tupla do production-funnel.py)

# sh puro (dash/macOS): só imprime chave=valor. O `iostat` do macOS imprime dois cabeçalhos e duas linhas (desde o boot e o delta de 1 s): fica a última.
SCRIPT_SH = r"""u=$(uname -s)
echo "os=$u"
case "$u" in
Darwin)
  printf 'iostat=%s\n' "$(iostat -c 2 -w 1 -n 0 2>/dev/null | tail -1)"
  printf 'memfree=%s\n' "$(memory_pressure 2>/dev/null | sed -n 's/^System-wide memory free percentage: \([0-9][0-9]*\)%.*/\1/p' | head -1)"
  ;;
Linux)
  printf 'stat1=%s\n' "$(head -1 /proc/stat)"
  sleep 1
  printf 'stat2=%s\n' "$(head -1 /proc/stat)"
  printf 'mem_total=%s\n' "$(sed -n 's/^MemTotal: *\([0-9]*\) kB.*/\1/p' /proc/meminfo)"
  printf 'mem_avail=%s\n' "$(sed -n 's/^MemAvailable: *\([0-9]*\) kB.*/\1/p' /proc/meminfo)"
  ;;
esac
printf 'disk_kb=%s\n' "$(df -Pk "$HOME" 2>/dev/null | awk 'NR == 2 && $4 ~ /^[0-9]+$/ { print $4 }')"
"""


def _utc(s):
    try:
        return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError, OverflowError):
        return None


def _pct(txt):
    """Um número 0..100 escrito em decimal puro, ou None (texto, sinal, vazio ou acima de 100 valem o mesmo: ilegível). O regex já exclui o sinal: não há piso a conferir."""
    if not isinstance(txt, str) or not NUM.fullmatch(txt.strip()):
        return None
    v = float(txt)
    return v if v <= 100.0 else None


def _contadores(txt, minimo):
    """`cpu  user nice system idle iowait irq softirq steal …` -> lista de inteiros, ou None se a linha é curta ou tem lixo."""
    p = txt.split() if isinstance(txt, str) else []
    if len(p) < 1 + minimo or p[0] != "cpu" or not all(INTEIRO.fullmatch(x) for x in p[1:1 + minimo]):
        return None
    return [int(x) for x in p[1:1 + minimo]]


def interpretar(bruto):
    """A saída crua do SCRIPT_SH -> {"cpu": %, "ram": %} (1 casa) ou {"erro": motivo}. Qualquer campo que não se lê = erro: nunca 0."""
    # vazio → erro «saída vazia»; falhou/ilegível (SO desconhecido, campo ausente, texto no lugar do número, fora de 0..100, soma errada, delta nulo) → {"erro": motivo} sem cpu/ram
    kv = {}
    for ln in (bruto or "").splitlines():
        k, sep, v = ln.partition("=")
        if sep and k in ("os", "iostat", "memfree", "stat1", "stat2", "mem_total", "mem_avail"):
            kv[k] = v
    so = kv.get("os")
    if so == "Darwin":
        c = kv.get("iostat", "").split()
        us, sy, ocioso = (_pct(x) for x in c[:3]) if len(c) >= 3 else (None, None, None)  # us sy id (+ as 3 cargas)
        if None in (us, sy, ocioso) or not 97.0 <= us + sy + ocioso <= 103.0:  # inteiros arredondados: 32+27+42 = 101 é leitura boa; 50+50+50 é coluna errada
            return {"erro": "iostat ilegível: %r" % kv.get("iostat", "")[:60]}
        livre = _pct(kv.get("memfree", ""))
        if livre is None:
            return {"erro": "memory_pressure ilegível: %r" % kv.get("memfree", "")[:30]}
        return {"cpu": round(100.0 - ocioso, 1), "ram": round(100.0 - livre, 1)}
    if so == "Linux":
        a, b = _contadores(kv.get("stat1"), 8), _contadores(kv.get("stat2"), 8)
        if a is None or b is None:
            return {"erro": "/proc/stat ilegível"}
        dt, di = sum(b) - sum(a), (b[3] + b[4]) - (a[3] + a[4])  # idle + iowait
        if dt <= 0 or not 0 <= di <= dt:
            return {"erro": "/proc/stat sem delta válido (total %d, ocioso %d)" % (dt, di)}
        tot, disp = kv.get("mem_total", ""), kv.get("mem_avail", "")
        if not (INTEIRO.fullmatch(tot) and INTEIRO.fullmatch(disp)) or int(tot) <= 0 or int(disp) > int(tot):
            return {"erro": "/proc/meminfo ilegível (MemTotal %r, MemAvailable %r)" % (tot[:12], disp[:12])}
        return {"cpu": round(100.0 * (1 - di / dt), 1), "ram": round(100.0 * (1 - int(disp) / int(tot)), 1)}
    return {"erro": "saída sem sistema reconhecido: %r" % (bruto or "")[:60]}


def interpretar_disco(bruto):
    """A saída crua do SCRIPT_SH -> {"disco": GB livres (1 casa)} | {"disco_erro": motivo} | {} (o sh não imprimiu a linha `disk_kb`: nada a dizer, o campo some). ga-3wq6wom: o Mini 16 ficou dias abaixo do piso de 15 GB sem que ninguém visse."""
    # vazio → linha `disk_kb=` sem número (o df não leu o $HOME): {"disco_erro"}, NUNCA «disco 0» nem «cheio de folga»; falhou/ilegível (texto, sinal, zeros demais) → {"disco_erro"}; linha ausente → {} (leitura que não houve)
    for ln in (bruto or "").splitlines():
        k, sep, v = ln.partition("=")
        if sep and k == "disk_kb":
            v = v.strip()
            if not INTEIRO.fullmatch(v) or len(v) > 15:
                return {"disco_erro": "df ilegível: %r" % v[:30]}
            return {"disco": round(int(v) / 1048576.0, 1)}
    return {}


def rodar_real(argv, entrada, prazo):
    """-> (rc, stdout, stderr); (None, "", motivo) quando não rodou ou estourou o prazo."""
    # vazio → (rc, "", ""): rodou e não imprimiu nada; falhou → (None, "", motivo): quem chama lê «sem leitura», nunca resposta vazia
    try:
        p = subprocess.run(argv, input=entrada, capture_output=True, text=True, errors="replace", timeout=prazo)
    except subprocess.TimeoutExpired:
        return None, "", "tempo esgotado (%ss)" % prazo
    except OSError as e:
        return None, "", "não rodou: %s" % e
    return p.returncode, p.stdout, p.stderr


def medir_host(argv, prazo, rodar):
    r"""Roda o SCRIPT_SH (pela entrada padrão) e devolve {"cpu","ram"} ou {"erro"}."""
    rc, out, err = rodar(argv, SCRIPT_SH, prazo)
    if rc is None:
        return {"erro": err or "não rodou"}
    if rc != 0:
        return {"erro": ("rc %s: %s" % (rc, " ".join((err or "sem mensagem").split())))[:160]}
    r = interpretar(out)
    if "erro" not in r:  # host que não mediu cpu/ram fica só com o erro (o vigia do disco lê a falta de `disco` como «não sei», nunca como folga)
        r.update(interpretar_disco(out))
    return r


def argv_host(nome, cfg):
    """O ssh de UM host da config (BatchMode, conexão própria e os `ssh_opts` do host, como a chave). Levanta ValueError se a config do host não presta."""
    dest, opts = cfg.get("ssh") if isinstance(cfg, dict) else None, cfg.get("ssh_opts", []) if isinstance(cfg, dict) else []
    if not isinstance(dest, str) or not DEST_OK.fullmatch(dest) or dest.startswith("-"):
        raise ValueError("host %s sem destino ssh válido na config" % nome)
    if not isinstance(opts, list) or not all(isinstance(x, str) for x in opts):
        raise ValueError("host %s com ssh_opts que não é lista de textos" % nome)
    # conexão PRÓPRIA, sem ControlMaster: o master de ~/.ssh/cm é do provider e do mbp-run (uns 10 clientes juntos) e congestiona; um master quebrado trava o cliente até o prazo (10/12: «read from master failed: Broken pipe», 2 de 3 rodadas em 60 s no Hetzner). Conexão nova leva ~6 s (15–25 s com o nó a 99% de CPU) e não deixa master de pé depois do job do launchd
    a = [os.environ.get("GC_SSH_BIN") or "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2", "-o", "ControlMaster=no", "-o", "ControlPath=none"]
    return a + opts + [dest, "sh -s"]


def ciclo(city, agora, rodar):
    """Uma rodada: mede o local e cada host da config, em paralelo -> o registro {"v","ts","hosts"[,"nota"]}."""
    cfg = os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json")
    nota = None
    # vazio → config sem a chave `hosts` = {} (só o mini local, sem nota); falhou/ilegível (não abre, não é JSON, aninhado fundo demais, `hosts` não é objeto) → só o local e a `nota` com o motivo: o resto fica SEM registro, nunca com 0
    try:
        with open(cfg, encoding="utf-8") as fh:
            hosts = json.load(fh).get("hosts", {})
        if not isinstance(hosts, dict):
            raise ValueError("hosts não é um objeto")
    except (OSError, *JSON_RUIM, AttributeError):
        hosts, nota = {}, "config dos hosts ilegível: %s" % cfg
    alvos, res = [(LOCAL, ["sh", "-s"])], {}
    for h, c in sorted(hosts.items()):
        try:
            alvos.append((h, argv_host(h, c)))
        except ValueError as e:
            res[h] = {"erro": str(e)}
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(alvos)) as ex:
        fut = {h: ex.submit(medir_host, a, PRAZO_S, rodar) for h, a in alvos}
        for h, f in fut.items():
            try:
                res[h] = f.result()
            except Exception as e:  # um host que quebra por dentro não derruba os outros
                res[h] = {"erro": "falha interna: %s: %s" % (type(e).__name__, e)}
    rec = {"v": 1, "ts": int(agora), "hosts": {h: res[h] for h in [LOCAL] + sorted(x for x in res if x != LOCAL)}}
    if nota:
        rec["nota"] = nota
    return rec


def girar(path, agora, forcar=False, teto=None):
    """Mantém ontem + hoje (dia local) e, acima do teto de bytes, larga as linhas mais antigas INTEIRAS (a mais nova fica sempre). Só relê o arquivo se passou de CHECA_BYTES (ou `forcar`)."""
    teto = TETO_BYTES if teto is None else teto
    # vazio → arquivo ainda não existe ou é pequeno: nada a girar; falhou/ilegível (qualquer erro de leitura/escrita) → avisa no stderr e NÃO mexe: a amostra nunca fica refém da rotação e um arquivo que não se leu não é apagado
    try:
        if not forcar and os.stat(path).st_size < CHECA_BYTES:
            return
        lt = time.localtime(agora)
        corte = time.mktime((datetime.date(lt.tm_year, lt.tm_mon, lt.tm_mday) - datetime.timedelta(days=1)).timetuple())
        mantidas = []
        with open(path, encoding="utf-8", errors="replace") as fh:
            for ln in fh:
                ln = ln.strip()
                try:
                    d = json.loads(ln)
                except JSON_RUIM:
                    continue  # linha corrompida ou funda demais para o decodificador: sai (é higiene do arquivo, não leitura de dado)
                ts = d.get("ts") if isinstance(d, dict) else None
                if isinstance(ts, (int, float)) and ts >= corte:  # um bool vale 1 e nunca passa do corte
                    mantidas.append(ln)
        total, ini = 0, len(mantidas)
        for i in range(len(mantidas) - 1, -1, -1):
            n = len(mantidas[i].encode("utf-8")) + 1
            if total + n > teto and ini < len(mantidas):
                break
            total, ini = total + n, i
        mantidas = mantidas[ini:]
        tmp = path + ".rotate.tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write("\n".join(mantidas) + ("\n" if mantidas else ""))
        os.replace(tmp, path)
    except OSError as e:
        print("(aviso: rotação de %s falhou: %s)" % (path, e), file=sys.stderr)


def veredito(rec):
    """-> (n medidos, n total, linha de resumo). A `nota` do registro (config dos hosts ilegível: só o mini local foi medido) também rebaixa para PARCIAL: «OK 1/1» diria que a máquina inteira foi lida (wa-v24hdn)."""
    h = rec["hosts"]
    ok = [n for n, v in h.items() if "cpu" in v]
    falhas = ["%s: %s" % (n, v.get("erro", "?")) for n, v in h.items() if "cpu" not in v]
    nota = rec.get("nota")  # vazio → registro sem `nota` (ausente ou texto vazio) = nada a avisar; presente → o motivo entra na linha e o veredito é PARCIAL
    if not falhas and not nota:
        return len(ok), len(h), "OK %d/%d · %s" % (len(ok), len(h), " · ".join("%s cpu %g%% ram %g%%" % (n, h[n]["cpu"], h[n]["ram"]) for n in ok))
    avisos = ([str(nota)] if nota else []) + (["sem leitura: %s" % "; ".join(falhas)] if falhas else [])
    return len(ok), len(h), "PARCIAL %d/%d (%s)" % (len(ok), len(h), "; ".join(avisos))


def main(argv=None, rodar=rodar_real):
    ap = argparse.ArgumentParser(prog="host-resources-sampler.py", add_help=True)
    ap.add_argument("--city", default=os.environ.get("GC_CITY_PATH") or DEFAULT_CITY)
    ap.add_argument("--agora", default=None, help="ISO 8601 com Z ou epoch (para teste)")
    ap.add_argument("--out", default=None)
    a = ap.parse_args(argv)
    agora = time.time() if a.agora is None else (float(a.agora) if re.fullmatch(r"\d+(\.\d+)?", a.agora) else _utc(a.agora))
    if agora is None:
        print("uso: host-resources-sampler.py [--city DIR] [--agora ISO|epoch] [--out ARQUIVO]", file=sys.stderr)
        return 2
    out = a.out or os.path.join(a.city, ".gc", "host-resources.jsonl")
    try:
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out + ".lock", "w") as lk:
            try:
                fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                print("host-resources-sampler: execução anterior ainda roda; pulei esta rodada")
                return 0
            rec = ciclo(a.city, agora, rodar)
            n_ok, n, linha = veredito(rec)
            try:
                with open(out, "a", encoding="utf-8") as fh:  # a linha é gravada MESMO sem host medido: ela documenta a tentativa (o funil conta `tentativas`)
                    fh.write(json.dumps(rec, ensure_ascii=True, separators=(",", ":")) + "\n")
            except OSError as e:
                print("host-resources-sampler: job falhou: não gravei %s: %s" % (out, e), file=sys.stderr)
                return 1
            girar(out, agora)
    except OSError as e:
        print("host-resources-sampler: job falhou: %s" % e, file=sys.stderr)
        return 1
    except Exception as exc:  # um traceback aqui custa CPU num mini já saturado: mensagem curta e exit 3
        print("host-resources-sampler: job falhou: erro interno: %s: %s" % (type(exc).__name__, exc), file=sys.stderr)
        return 3
    if not n_ok:
        print("host-resources-sampler: job falhou: nenhum host mediu (%s)" % linha, file=sys.stderr)
        return 1
    print("host-resources-sampler: " + linha)
    return 0


if __name__ == "__main__":
    sys.exit(main())
