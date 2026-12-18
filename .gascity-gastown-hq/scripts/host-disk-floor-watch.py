#!/usr/bin/env -S python3 -I
"""host-disk-floor-watch.py — vigia do DISCO LIVRE de cada máquina da cidade: piso furado vira incidente que alguém age, não linha de log (ga-3wq6wom).

Contents
  Por quê · O que lê · Estados · Incidente · Não faz · Env · Códigos

POR QUÊ  12/12-13/12: o Mini 16 passou o dia com 3-8 GB livres (piso de abertura de sessão: 15 GB) e as 3 vagas dele ficaram paradas. O `disk-snapshot-guard` (root) registrou «piso furado» 12.632 vezes e só rodava `tmutil thinlocalsnapshots`
  (libera ~0 MB ali); o alerta ia para um log que ninguém lê. Faltava quem MEDISSE o disco de fora da máquina e AVISASSE quem age.
O QUE LÊ  `.gc/host-resources.jsonl` (o host-resources-sampler.py grava a cada 5 min o campo `disco` = GB livres do $HOME de cada máquina, a MESMA leitura do freio do gc-session-ssh) e `.gc/session-ssh.json` (piso do host:
  `admission.disk_min_gb`, ou `disk_floor_gb`; sem nenhum dos dois vale DEFAULT_PISO_GB; `sleeps: true` = host que dorme, calado não é defeito). Só LÊ arquivo e fala com `bd`/`gc mail`/`notify`; não abre ssh.
ESTADOS  por host, três leituras (nunca duas): ABAIXO = as 3 últimas amostras (15 min) com `disco` < piso · OK = as 3 últimas ≥ piso + 2 GB (histerese: 15 GB que oscila em 14,9/15,1 não abre e fecha incidente a cada rodada) ·
  MEIO = o resto (amostras faltando no meio, ou na faixa entre o piso e piso + 2): não abre, não fecha, não avisa · NÃO SEI = a amostra mais nova não tem `disco` (ssh fora, df ilegível) ou é mais velha que 15 min (o amostrador parou).
  «Não sei» NUNCA vira folga nem piso furado. Host que NÃO dorme e fica cego por 30 min leva UM notify (por episódio). Arquivo ausente, ilegível, vazio ou velho = rodada CEGA: notify (1 a cada 6 h) e exit 1.
INCIDENTE  ABAIXO sem incidente aberto → UMA bead P0 (`disk-floor:<host>`, `next-action:mayor`, `origem:host-disk-floor-watch`) + UM mail ao Mayor + UM notify P4. Se já há uma bead aberta com o rótulo, é ela que vale (o estado perdido não duplica a bead),
  mas o vigia NÃO sabe se alguém foi avisado quando ela nasceu (o save pode ter falhado, o `bd create` pode ter criado e estourado o prazo): então o mail e o notify saem DE NOVO. Mail repetido é barato; alarme P0 perdido é o incidente.
  Enquanto durar: lembrete (só notify) a cada 6 h. OK de novo → comentário na bead e incidente fechado no estado (a bead quem fecha é gente: fechar sozinho esconderia a causa).
  GRAVAÇÃO  o estado é gravado antes do comentário «reassumiu» e antes do notify de host cego. O resto (mail_ok / notify_ok / lembretes) é gravado DEPOIS do envio: se o disco não grava, o aviso se REPETE a cada rodada (barulho, nunca silêncio).
  ESTADO QUE NÃO GRAVA  depois do `bd create` (ou de adotar a bead), o notify sai MESMO ASSIM, dizendo que o estado não grava, a cada rodada; o mail NÃO sai (seria uma bead nova por rodada) e o comentário «reassumiu» só é postado depois de gravar. Host cego: o notify de 30 min também sai sem gravar.
  BD FORA  ABAIXO e `bd list` ou `bd create` sem resposta útil: sem bead não há mail (o mail é uma bead), mas o notify não depende do bd. UM notify «sem bead» por episódio (estado `sem_bead_aviso`), lembrete a cada 6 h enquanto o bd não voltar, e a saída diz «sem bead»; não cria nada às cegas (duplicata é pior que esperar).
  CONFIG  `session-ssh.json` ausente, ilegível, sem hosts ou com piso torto: a rodada segue com o piso padrão e leva UM notify (1 a cada 6 h; estado `_nota_aviso`, zerado quando a config volta a ler). Sem ele o piso declarado do mini16 (`admission.disk_min_gb`; o valor vigente se lê em `.gc/session-ssh.json`, não aqui) cairia calado para o padrão (DEFAULT_PISO_GB).
HOSTS  a lista de cada rodada = hosts das 3 últimas amostras ∪ hosts do config ∪ hosts com incidente aberto ou cegueira em curso no estado: host que SUMIU das amostras vira NÃO SEI (host que não dorme leva o notify de 30 min), nunca «nada a dizer».
NÃO FAZ  não apaga arquivo, não mexe em snapshot, não liga nem desliga job de nenhuma máquina. É detecção pura (ga-3wq6wom, escopo (2) do Mayor): quem libera disco é o guard da máquina ou gente, depois de ler a bead.
Env: GC_CITY_PATH · HDW_STATE_DIR (estado; sem ele, `<cidade>/.gc/host-disk-watch`) · HDW_BD · HDW_GC · HDW_NOTIFY (binários; de teste) · HDW_MAYOR (endereço do mail, padrão `mayor`)
  `--city DIR` troca a cidade de TUDO: amostras, config, `bd -C`, cwd do `gc mail` e a pasta de estado (só HDW_STATE_DIR, posto de propósito, ganha dele).
CÓDIGOS  0 rodou (host abaixo do piso NÃO muda o código: o alarme é a bead, o mail e o notify) · 1 rodada cega, estado que não grava ou job que falhou (lock que não funciona, pasta de estado, defeito do vigia: notify «FALHOU») · 2 uso.
  Só «outra instância tem o lock» (EWOULDBLOCK/EAGAIN) pula a rodada com exit 0; qualquer outro erro do flock é falha.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import math
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)
BD, GC, NOTIFY = os.environ.get("HDW_BD", "bd"), os.environ.get("HDW_GC", "gc"), os.environ.get("HDW_NOTIFY", "notify")
MAYOR = os.environ.get("HDW_MAYOR", "mayor")

DEFAULT_PISO_GB = 10  # host sem piso declarado na config (hoje só o mini16 declara um, em `admission.disk_min_gb`; o valor vigente está em `.gc/session-ssh.json`): abaixo disso o Dolt/git/build já esbarram em ENOSPC
HISTERESE_GB = 2  # voltar de ABAIXO exige piso + isto
K = 3  # amostras seguidas (15 min a 5 min cada) para dizer ABAIXO ou OK
VELHA_S = 900  # amostra mais nova que isto = o amostrador parou
CEGO_S = 1800  # host que não dorme sem leitura há tanto tempo = um notify
LEMBRETE_S = 21600  # incidente que segue aberto: notify de novo a cada 6 h (mail e bead só no início)
LEITURA_MAX_BYTES = 2 * 1024 * 1024
HOST_RE = re.compile(r"[A-Za-z0-9._-]{1,40}")
JSON_RUIM = (ValueError, RecursionError)


def state_dir(city: str) -> str:
    """Pasta do estado da cidade EM USO (a do --city, não a do ambiente). HDW_STATE_DIR, posto de propósito, ganha."""
    # vazio → HDW_STATE_DIR ausente ou em branco = a pasta padrão da cidade pedida; falhou/ilegível → não se aplica (ler o ambiente não falha)
    return os.environ.get("HDW_STATE_DIR") or os.path.join(city, ".gc", "host-disk-watch")


def one(s, n: int = 160) -> str:
    return " ".join(str(s).split())[:n]


def sh(argv: list, timeout: int = 45, cwd: str = None):
    """(rc, stdout, stderr); rc None = nem rodou ou estourou o prazo (nunca um rc inventado)."""
    try:
        p = subprocess.run(argv, capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL, cwd=cwd)
    except (subprocess.TimeoutExpired, OSError) as e:
        return None, "", "%s: %s" % (e.__class__.__name__, one(e, 80))
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


# ---------------------------------------------------------------- leitura: amostras e config


def num_gb(v):
    """GB livres como número finito >= 0, ou None. Bool, texto, NaN, infinito e negativo valem o mesmo: ilegível (nunca 0, que seria «disco cheio»)."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    f = float(v)
    return f if math.isfinite(f) and 0 <= f <= 1e6 else None


def ler_amostras(path: str):
    """Lista de (ts, {host: dict}) em ordem de tempo, ou None se o arquivo não pôde ser lido."""
    # vazio → [] (o amostrador ainda não gravou, ou girou o arquivo): o chamador trata como rodada cega; falhou/ilegível (não abre, não é texto) → None, o MESMO resultado cego; linha torta é descartada (higiene, não dado)
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            tam = fh.tell()
            fh.seek(max(0, tam - LEITURA_MAX_BYTES))
            bruto = fh.read().decode("utf-8", "replace")
    except OSError:
        return None
    out = []
    for ln in bruto.splitlines():
        try:
            d = json.loads(ln)
        except JSON_RUIM:
            continue
        ts = d.get("ts") if isinstance(d, dict) else None
        hs = d.get("hosts") if isinstance(d, dict) else None
        if isinstance(ts, bool) or not isinstance(ts, (int, float)) or not math.isfinite(ts) or not isinstance(hs, dict):
            continue
        out.append((float(ts), hs))
    out.sort(key=lambda x: x[0])
    return out


def ler_config(path: str):
    """({host: (piso_gb, dorme)}, nota). Config que não se lê = {} + nota: cada host cai no piso padrão (mais cedo ou mais tarde acusa, nunca cala)."""
    # vazio → config sem a chave `hosts` (ou com `hosts` vazio) = {} + nota (o piso declarado do Mini 16 se perderia calado); falhou/ilegível (não abre, não é JSON, `hosts` não é objeto) → {} + nota com o motivo
    try:
        with open(path, encoding="utf-8") as fh:
            hosts = json.load(fh).get("hosts")
        if not isinstance(hosts, dict):
            raise ValueError("hosts não é um objeto")
    except (OSError, AttributeError, *JSON_RUIM):
        return {}, "config dos hosts ilegível ou sem a chave hosts (%s): piso padrão de %d GB em todos" % (path, DEFAULT_PISO_GB)
    if not hosts:
        return {}, "config dos hosts sem nenhum host (%s): piso padrão de %d GB em todos" % (path, DEFAULT_PISO_GB)
    out, notas = {}, []
    for h, c in hosts.items():
        if not isinstance(c, dict):
            continue
        adm = c.get("admission") if isinstance(c.get("admission"), dict) else {}
        piso = adm.get("disk_min_gb", c.get("disk_floor_gb"))
        if piso is None:
            piso = DEFAULT_PISO_GB
        elif isinstance(piso, bool) or not isinstance(piso, int) or not 1 <= piso <= 1000:
            notas.append("piso de %s ilegível: uso %d GB" % (h, DEFAULT_PISO_GB))
            piso = DEFAULT_PISO_GB
        out[h] = (piso, c.get("sleeps") is True)
    return out, "; ".join(notas)


# ---------------------------------------------------------------- o veredito (puro)


def avaliar(host: str, amostras: list, piso: float, agora: float):
    """-> (veredito, detalhe). Veredito: ABAIXO | OK | MEIO | NAO_SEI. Puro: sem relógio, sem disco, sem rede."""
    # vazio → sem amostra nenhuma = NAO_SEI; falhou/ilegível (host ausente do registro, `disco` ausente/texto/negativo) → o valor daquela amostra é None e o host NÃO conta como ABAIXO nem como OK
    if not amostras:
        return "NAO_SEI", {"motivo": "sem amostra"}
    ts_novo = amostras[-1][0]
    if agora - ts_novo > VELHA_S:
        return "NAO_SEI", {"motivo": "última amostra tem %d min (o amostrador parou?)" % ((agora - ts_novo) // 60)}
    ult = amostras[-K:]
    vals = []
    for _ts, hs in ult:
        r = hs.get(host)
        vals.append(num_gb(r.get("disco")) if isinstance(r, dict) else None)
    det = {"valores": vals, "livre": vals[-1]}
    if vals[-1] is None:
        r = ult[-1][1].get(host)
        motivo = one(r.get("disco_erro") or r.get("erro") or "sem o campo disco", 100) if isinstance(r, dict) else "host ausente da amostra"
        return "NAO_SEI", dict(det, motivo=motivo)
    if len(vals) == K and all(v is not None for v in vals):
        if all(v < piso for v in vals):
            return "ABAIXO", det
        if all(v >= piso + HISTERESE_GB for v in vals):
            return "OK", det
    return "MEIO", det


# ---------------------------------------------------------------- estado e efeitos


def ler_estado(path: str, dry: bool = False):
    """dict do estado. Ausente = {} (primeira rodada). Corrompido = {} + o arquivo vai para .corrompido (a bead aberta com o rótulo é quem impede a duplicata); em --dry-run o arquivo NÃO é movido."""
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
        if not isinstance(d, dict):
            raise ValueError("não é objeto")
        return d
    except FileNotFoundError:
        return {}
    except (OSError, *JSON_RUIM):
        if dry:
            print("host-disk-floor-watch: estado ilegível, recomeço do zero (dry-run: o arquivo %s não foi movido)" % path, file=sys.stderr)
            return {}
        try:
            os.replace(path, path + ".corrompido")
        except OSError:
            pass
        print("host-disk-floor-watch: estado ilegível, recomeço do zero (guardado em %s.corrompido)" % path, file=sys.stderr)
        return {}


def salvar(path: str, st: dict) -> bool:
    """True = gravou. False = NÃO gravou: quem chama não envia aviso nenhum (sem estado, o mesmo mail sairia a cada rodada)."""
    tmp = path + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(st, fh, ensure_ascii=True, separators=(",", ":"), sort_keys=True)
        os.replace(tmp, path)
        return True
    except OSError as e:
        print("host-disk-floor-watch: não gravei o estado %s: %s" % (path, e), file=sys.stderr)
        return False


def notify(title: str, body: str) -> bool:
    rc = sh([NOTIFY, "-t", title, "-p", "4", body], 30)[0]
    if rc != 0:
        print("host-disk-floor-watch: o notify falhou (rc %s): %s" % (rc, one(title + ": " + body, 140)), file=sys.stderr)
    return rc == 0


def mail_mayor(assunto: str, corpo: str, city: str) -> bool:
    rc, _o, err = sh([GC, "mail", "send", MAYOR, "-s", assunto, "-m", corpo, "--notify"], 60, cwd=city)
    if rc != 0:
        print("host-disk-floor-watch: o mail ao %s falhou (rc %s): %s" % (MAYOR, rc, one(err, 140)), file=sys.stderr)
    return rc == 0


def bead_find(host: str, city: str):
    """id da bead NÃO fechada do host; "" = lista lida e vazia; None = não sei (bd falhou ou resposta ilegível): então NÃO se cria, duplicata é pior que esperar a próxima rodada."""
    rc, out, _ = sh([BD, "-C", city, "list", "--label", "disk-floor:" + host, "--limit", "5", "--json"])
    try:
        rows = json.loads(out) if rc == 0 else None
    except JSON_RUIM:
        rows = None
    if not isinstance(rows, list):
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    return ids[0] if ids else ("" if not rows else None)


def bead_criar(host: str, livre, piso, det: dict, city: str):
    """id da bead nova, ou None se o bd não deixou (a rodada seguinte tenta de novo)."""
    desc = ("O vigia host-disk-floor-watch mediu o disco livre de %s abaixo do piso nas 3 últimas amostras (15 min): %s GB (piso %s GB).\n\n"
            "O QUE FAZER: ler a causa na máquina (df -h, snapshots APFS, /private/tmp, caches, .gc-worktrees) e liberar o que é descartável (safe-clean; nunca .dolt/ nem dados do WA). "
            "Conferir o efeito com `scripts/gc-session-ssh gate %s` (o freio de abertura de sessão).\n"
            "O vigia só DETECTA: não apaga nada. A bead fecha quando o livre passa de piso + %d GB e a causa tem dono. Origem do vigia: ga-3wq6wom.") % (host, ", ".join("?" if v is None else "%g" % v for v in det.get("valores", [])), piso, host, HISTERESE_GB)
    rc, out, _ = sh([BD, "-C", city, "create", "--title", "Disco de %s abaixo do piso: %s GB livres (piso %s GB)" % (host, "?" if livre is None else "%g" % livre, piso),
                     "--type", "bug", "--priority", "0", "--silent", "--actor", "host-disk-floor-watch", "--description", desc,
                     "--labels", "disk-floor:%s,origem:host-disk-floor-watch,next-action:mayor" % host])
    new = out.strip().splitlines()[-1] if rc == 0 and out.strip() else ""
    return new if re.fullmatch(r"[A-Za-z0-9._-]+", new) else None


def bead_comment(bid: str, texto: str, city: str) -> bool:
    return sh([BD, "-C", city, "comment", bid, "host-disk-floor-watch: " + one(texto, 500)])[0] == 0


def avisar_sem_bead(host: str, livre, piso, motivo: str, st: dict, agora: float) -> str:
    """ABAIXO com o bd fora (não listou, ou não criou): sem bead não há mail (o mail é uma bead), mas o notify não depende do bd. UM por episódio, lembrete a cada 6 h. -> a linha do resumo."""
    base = "%s: ABAIXO %g GB < %s GB, mas %s" % (host, livre, piso, motivo)
    # vazio → chave ausente = nunca avisou neste episódio (avisa); falhou/ilegível (valor que não é número: estado torto) → vale o mesmo: avisa de novo, barulho em vez de silêncio
    ultimo = st.get("sem_bead_aviso")
    if isinstance(ultimo, (int, float)) and not isinstance(ultimo, bool) and agora - ultimo < LEMBRETE_S:
        return base + ": sem bead, repito na rodada seguinte (o notify «sem bead» já saiu; se o bd seguir fora, o próximo vem 6 h depois dele)"
    titulo = "Disco de %s abaixo do piso e o bd está fora: sem bead" % host
    corpo = ("%g GB livres em %s, piso %s GB, nas 3 últimas amostras (15 min), e %s. Não abri bead nem mandei mail ao Mayor (o mail é uma bead). "
             "O vigia tenta de novo a cada rodada; enquanto o bd não voltar, este aviso se repete a cada 6 h. Silêncio aqui NÃO é folga.") % (livre, host, piso, motivo)
    if notify(titulo, corpo):
        st["sem_bead_aviso"] = agora
        return base + ": sem bead, notify «sem bead» enviado, repito na rodada seguinte"
    return base + ": sem bead e o notify «sem bead» também falhou, repito na rodada seguinte"


def aplicar(host: str, ver: str, det: dict, piso, st: dict, agora: float, salvar_st, dry: bool, dorme: bool, city: str):
    """Efeitos de UM host. -> (linhas do resumo, erro_de_estado: True se o estado não gravou). `st` é o estado DESTE host e muda no lugar."""
    linhas = []
    livre = det.get("livre")
    if ver == "NAO_SEI":
        desde = st.setdefault("cego_desde", agora)
        if not dorme and agora - desde >= CEGO_S and not st.get("cego_avisado"):
            if dry:
                linhas.append("%s: cego %d min (dry-run: avisaria)" % (host, (agora - desde) // 60))
            else:
                gravou = salvar_st()  # gravou → a contagem de cegueira sobrevive à rodada; NÃO gravou → o notify sai mesmo assim (barulho a cada rodada, nunca silêncio) e o resumo diz que o estado não grava
                if notify("Disco de %s: sem leitura" % host, "Sem leitura do disco de %s há %d min (%s). Silêncio aqui NÃO é folga." % (host, (agora - desde) // 60, det.get("motivo", "?"))):
                    st["cego_avisado"] = True
                    linhas.append("%s: cego %d min, avisado%s" % (host, (agora - desde) // 60, "" if gravou else " (o estado não grava: repito a cada rodada)"))
        if not linhas:
            linhas.append("%s: NÃO SEI (%s)" % (host, det.get("motivo", "?")))  # o resumo diz «não sei» em voz alta: calado pareceria folga
        return linhas, False
    st.pop("cego_desde", None)
    st.pop("cego_avisado", None)
    if ver != "ABAIXO":
        st.pop("sem_bead_aviso", None)  # voltou ao piso (ou ficou na faixa do meio): o episódio «ABAIXO e o bd fora» acabou
    if ver == "ABAIXO":
        if not st.get("aberto"):
            if dry:
                return ["%s: ABAIXO %g GB < %s GB (dry-run: abriria incidente)" % (host, livre, piso)], False
            bid = bead_find(host, city)
            if bid is None:
                return [avisar_sem_bead(host, livre, piso, "o bd não leu a lista", st, agora)], False
            adotada = bool(bid)
            if not bid:
                bid = bead_criar(host, livre, piso, det, city)
            if bid is None:
                return [avisar_sem_bead(host, livre, piso, "o bd não criou a bead", st, agora)], False
            # bead achada por bead_find = NÃO sei se alguém foi avisado (save que falhou, `bd create` que criou e estourou o prazo): mail_ok/notify_ok ficam False e o aviso sai de novo
            st.update(aberto=True, bead=bid, desde=agora, mail_ok=False, notify_ok=False, ultimo_aviso=agora)
            st.pop("sem_bead_aviso", None)  # a bead existe: o aviso «sem bead» cumpriu o papel
            if not salvar_st():
                # sem estado não há como saber o que já saiu, e o mail repetido seria uma bead nova por rodada: só o notify, a cada rodada, dizendo o que falta
                notify("Disco de %s abaixo do piso: %g GB livres (o estado do vigia não grava)" % (host, livre),
                       "Bead %s (P0) existe, mas o vigia não consegue gravar o estado: o mail ao Mayor não sai e este aviso se repete a cada rodada até gravar. Ler a bead e liberar disco." % bid)
                return ["%s: ABAIXO e a bead %s existe, mas o estado não gravou: só o notify (a cada rodada), o mail não sai" % (host, bid)], True
            if adotada:  # depois de gravar: o comentário promete «mail e notify saem de novo», e só saem com o estado gravado
                bead_comment(bid, "vigia reassumiu o incidente (bead já aberta; não sei se o aviso original saiu, então mail e notify saem de novo): %g GB livres, piso %s GB." % (livre, piso), city)
        assunto = "Disco de %s abaixo do piso: %g GB livres (piso %s GB)" % (host, livre, piso)
        if not st.get("mail_ok") and not dry:
            corpo = ("Disco de %s: %g GB livres, piso %s GB, nas 3 últimas amostras (15 min). Bead P0 %s.\nO vigia só detecta: quem libera disco é o guard da máquina ou gente.\nConferir: scripts/gc-session-ssh gate %s" % (host, livre, piso, st.get("bead"), host))
            if mail_mayor(assunto, corpo, city):
                st["mail_ok"] = True
        if not dry and (not st.get("notify_ok") or agora - st.get("ultimo_aviso", 0) >= LEMBRETE_S):
            if notify(assunto, "Bead %s. %s" % (st.get("bead"), "Lembrete: segue abaixo do piso." if st.get("notify_ok") else "Incidente novo.")):
                st["notify_ok"], st["ultimo_aviso"] = True, agora
        linhas.append("%s: ABAIXO %g GB < %s GB (bead %s)" % (host, livre, piso, st.get("bead")))
        return linhas, not dry and not salvar_st()
    if ver == "OK" and st.get("aberto"):
        if dry:
            return ["%s: OK %g GB (dry-run: fecharia o incidente)" % (host, livre)], False
        bid = st.get("bead")
        if isinstance(bid, str) and bid and not bead_comment(bid, "recuperou: %g GB livres (piso %s GB + %d de folga) desde as últimas 3 amostras. A causa e o fechamento da bead são de gente." % (livre, piso, HISTERESE_GB), city):
            return ["%s: OK %g GB, mas o comentário na bead %s não saiu: incidente segue aberto até sair" % (host, livre, bid)], False
        st.update(aberto=False)
        st.pop("mail_ok", None), st.pop("notify_ok", None)
        return ["%s: OK %g GB (incidente %s encerrado)" % (host, livre, bid)], not salvar_st()
    return ["%s: %s %s GB (piso %s)" % (host, ver, "?" if livre is None else "%g" % livre, piso)], False


# ---------------------------------------------------------------- a rodada


def quando(st: dict, chave: str) -> float:
    """Epoch gravado em `st[chave]`; 0 se faltar ou não for número (estado torto = nunca avisou: avisa de novo, barulho em vez de silêncio)."""
    # vazio → chave ausente = 0 (nunca avisou); falhou/ilegível (texto, bool, NaN, infinito) → 0, o MESMO lado do barulho
    v = st.get(chave)
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) else 0.0


def cega(motivo: str, st: dict, agora: float, estado_path: str, dry: bool) -> int:
    print("host-disk-floor-watch: rodada CEGA: %s" % motivo, file=sys.stderr)
    if not dry and agora - st.get("_cega_aviso", 0) >= LEMBRETE_S:
        if notify("Vigia de disco CEGO", "O vigia de disco não leu o amostrador: %s. Silêncio aqui NÃO é folga." % one(motivo, 250)):
            st["_cega_aviso"] = agora
            salvar(estado_path, st)
    return 1


def rodar(city: str, agora: float, dry: bool) -> int:
    amostras = ler_amostras(os.path.join(city, ".gc", "host-resources.jsonl"))
    estado_path = os.path.join(state_dir(city), "state.json")
    st = ler_estado(estado_path, dry)
    if amostras is None:
        return cega("host-resources.jsonl não abre", st, agora, estado_path, dry)
    if not amostras:
        return cega("host-resources.jsonl sem nenhuma amostra", st, agora, estado_path, dry)
    if agora - amostras[-1][0] > VELHA_S:
        return cega("a última amostra tem %d min (o amostrador host-resources-sampler parou)" % ((agora - amostras[-1][0]) // 60), st, agora, estado_path, dry)
    st.pop("_cega_aviso", None)
    cfg, nota = ler_config(os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json"))
    # vazio → nota "" = config lida e boa: zera o relógio do aviso (o próximo episódio avisa já); falhou/ilegível → nota com o motivo: UM notify (1 a cada 6 h) e a rodada segue com o piso padrão nos hosts afetados
    if not nota:
        st.pop("_nota_aviso", None)
    elif not dry and agora - quando(st, "_nota_aviso") >= LEMBRETE_S:
        if notify("Vigia de disco: config dos hosts com problema", "%s. O vigia segue com o piso padrão onde a config falhou: disco entre o piso declarado e o padrão pode não acusar. Silêncio aqui NÃO é folga." % one(nota, 300)):
            st["_nota_aviso"] = agora
    # vazio → sem host extra do config nem do estado; falhou/ilegível (config {} + nota; estado torto: valor que não é objeto) → aquele host não entra na lista, e a nota (ou o estado recomeçado) diz isso em voz alta
    cegos = {h for h, v in st.items() if isinstance(v, dict) and (v.get("aberto") or v.get("cego_desde") is not None)}
    hosts = sorted(h for h in ({h for _ts, hs in amostras[-K:] for h in hs} | set(cfg) | cegos) if isinstance(h, str) and HOST_RE.fullmatch(h))
    resumo, falha_estado = [], False
    for h in hosts:
        piso, dorme = cfg.get(h, (DEFAULT_PISO_GB, False))
        ver, det = avaliar(h, amostras, piso, agora)
        if not isinstance(st.get(h), dict):  # estado do host ausente (ou torto) = recomeça só este host
            st[h] = {}
        hs = st[h]
        linhas, err = aplicar(h, ver, det, piso, hs, agora, lambda: salvar(estado_path, st), dry, dorme, city)
        resumo += linhas
        falha_estado = falha_estado or err
    if not dry and not salvar(estado_path, st):
        falha_estado = True
    if nota:
        print("host-disk-floor-watch: NOTA: %s" % nota, file=sys.stderr)
    print("host-disk-floor-watch: %s%s" % (("NOTA: " + nota + " · ") if nota else "", " · ".join(resumo)))
    return 1 if falha_estado else 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="host-disk-floor-watch.py")
    ap.add_argument("--city", default=CITY)
    ap.add_argument("--agora", default=None, help="epoch (para teste)")
    ap.add_argument("--dry-run", action="store_true", help="só calcula e imprime: nenhum bd, mail, notify nem estado")
    a = ap.parse_args(argv)
    if a.agora is not None and not re.fullmatch(r"\d+(\.\d+)?", a.agora):
        print("uso: host-disk-floor-watch.py [--city DIR] [--agora EPOCH] [--dry-run]", file=sys.stderr)
        return 2
    agora = time.time() if a.agora is None else float(a.agora)
    if a.dry_run:  # só lê: sem pasta de estado, sem lock, sem nada para trancar
        return rodar(a.city, agora, True)
    try:
        pasta = state_dir(a.city)
        os.makedirs(pasta, exist_ok=True)
        with open(os.path.join(pasta, "lock"), "w") as lk:
            try:
                fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:  # EWOULDBLOCK/EAGAIN = outra instância tem o lock. Qualquer outro OSError (ENOLCK, EBADF, FS sem lock) NÃO é «ocupado»: sobe ao `except Exception` abaixo (notify + exit 1)
                print("host-disk-floor-watch: execução anterior ainda roda; pulei esta rodada")
                return 0
            return rodar(a.city, agora, a.dry_run)
    except Exception as e:  # OSError (pasta/lock) ou um defeito do próprio vigia (estado com tipo torto, bug): em qualquer caso o vigia não vigiou
        print("host-disk-floor-watch: job falhou: %s" % e, file=sys.stderr)
        # sem pasta de estado ou lock, ou com a rodada quebrada, o vigia não tem como abrir incidente: avisa a CADA rodada (duplicata a cada 10 min é melhor que o silêncio em que o log ninguém lê)
        notify("Vigia de disco FALHOU", "O vigia de disco não rodou (%s). Nenhum disco está sendo vigiado: silêncio aqui NÃO é folga." % one(e, 200))
        return 1


if __name__ == "__main__":
    sys.exit(main())
