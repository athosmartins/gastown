#!/usr/bin/env python3
"""wa-symbol-restarter.py — reinicia sozinho, depois do merge, SÓ os serviços do WA que usam o código que mudou (ga-ultd2lp.2; runbook: docs/runbooks/wa-symbol-restarter.md).

PROBLEMA (medido 17/12): 27 serviços do WA rodavam código de 13-15/12 porque nada os reinicia fora do restart_policy.yaml; «no ar em 2 h» caiu a 71%.
A CADA RODADA (launchd) lê o ranqueamento por SÍMBOLO do WA (daemon_refresh_advisory.py --json) e reinicia, UM por vez e do menos ao mais sensível, só os SYMBOL-CONFIRMED;
CLOSURE-ONLY nunca é reiniciado: é o que só importa o arquivo mudado (cosmético) E o que o ranqueamento não conseguiu PROVAR (processo não reconfirmado na 2ª leitura, closure não resolvível,
SyntaxError no diff, entrypoint ausente em origin/main; o log conta estes à parte, «sem prova»): na dúvida não reinicia, e quem ficou sem prova só entra numa rodada seguinte em que a prova exista. Reinício = kickstart -k, pid novo vivo e estável, porta de saúde se houver; um falhou -> PARA TUDO e avisa.
CLASSES (primeira que casa; o que nenhuma lista cita cai em window): skip = clone que não é o checkout de runtime, **notify_only_locked (frota_dashboard, demand_dashboard: NUNCA sozinho, a nenhuma hora; ga-bcldlqu)** ou sensível
SEM guarda · own = guardado próprio do WA (rc 3/4/5 = adiado; hoje sem membro: o único, demand_dashboard, está trancado) · guarded = tem guarda em restart_guard_scripts (rc 0 reinicia) · window = quem ENVIA a cliente (SENDERS) e o que nenhuma lista cita: só 00-06 h ·
plain = revisado como sem estado nem envio (allowlist). window e plain só sem cliente HTTP em voo.
FAN-OUT (ga-bcldlqu): SYMBOL-CONFIRMED vale «chama um símbolo que mudou», não «cosmético ou não». Se o símbolo TERMINAL da prova (último elo de reach.path) é o mesmo de HUB_MIN (4) ou mais serviços do MESMO ranqueamento, é
mudança de infraestrutura compartilhada (19/12: `shared_data_dir`, 20 de 23): nenhum desses reinicia sozinho (SKIP no log, com o símbolo e a contagem); reinício em massa é do Mayor. O ranqueamento dá UM caminho por serviço: quem tem o hub como
caminho fica de fora mesmo que outro símbolo alterado também o alcançasse (lado inerte). Item sem path legível não tem terminal e vale como antes.
TRÊS ESTADOS em toda leitura (tem / não tem / não consegui ler): ranqueamento ou política ilegíveis -> nada é reiniciado (rc 1; 3 rodadas cegas seguidas avisam o Mayor); estado
ilegível ou que não grava -> idem (rc 1) e CONTA como rodada cega; checkout do WA atrás de origin/main ou ilegível -> adia tudo (reiniciar não carregaria o merge: tempestade); ps ilegível -> adia o serviço (e reprova a
prova do pid novo, dizendo «ps ilegível»); estado que não grava DEPOIS de um reinício -> WARN no log (o reinício não se desfaz; o gravo de antes do próximo kickstart barra o seguinte). Mesmo serviço: 1 restart por
COOLDOWN_SEC (contado da HORA EM QUE O REINÍCIO TERMINOU, não do começo da rodada); 2 falhas sem sucesso entre elas = quarentena. RELÓGIO: a janela 00-06, o cooldown, last_try/last_ok e a quarentena leem clock() na
hora de decidir e de agir (o ranqueamento leva ~16 min de relógio: a hora do início da rodada já não vale). Depois de reiniciar apaga os carimbos de re-check do reconciler (ele solta o pending-restart com prova).
WSR_ENABLED=0 -> no-op. WSR_DRY_RUN != 0 -> só loga (leituras e guardas rodam; nenhum kickstart, estado, notify nem carimbo). Instância única (flock).
"""
import fcntl
import json
import os
import re
import shlex
import subprocess
import sys
import time
import urllib.request

E = os.environ.get
CITY = E("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
WA_DIR = E("WSR_WA_DIR", "/Users/athos/gt/whatsapp_automation")
POLICY = E("WSR_POLICY", os.path.join(WA_DIR, "daemons", "restart_policy.yaml"))
STATE_DIR = E("WSR_STATE_DIR", os.path.join(CITY, ".gc", "state"))
LOCK_PATH = E("WSR_LOCK", os.path.join(CITY, ".gc", "wa-symbol-restarter.lock"))
RECHECK_DIR = E("WSR_RECHECK_DIR", os.path.join(CITY, ".gc", "pending-restart-recheck"))
ADVISORY_CMD = E("WSR_ADVISORY_CMD") or "%s %s --json" % (sys.executable, os.path.join(WA_DIR, "scripts", "daemon_refresh_advisory.py"))
LAUNCHCTL, PS, LSOF, GIT, NOTIFY = (E("WSR_LAUNCHCTL", "launchctl"), E("WSR_PS", "ps"), E("WSR_LSOF", "lsof"), E("WSR_GIT", "git"), E("WSR_NOTIFY", "notify"))
ENABLED = E("WSR_ENABLED", "1") == "1"
DRY_RUN = E("WSR_DRY_RUN", "0") != "0"            # só "0" age: "1", vazio ou erro de digitação ficam no lado inerte
WINDOW = tuple(int(x) for x in E("WSR_WINDOW", "0-6").split("-"))   # [início, fim) em hora local
COOLDOWN_SEC, QUARANTINE_SEC, BLIND_AFTER = int(E("WSR_COOLDOWN_SEC", "3600")), int(E("WSR_QUARANTINE_SEC", "21600")), int(E("WSR_BLIND_AFTER", "3"))
SETTLE_SEC, STABLE_SEC, VERIFY_TIMEOUT, POLL_SEC = (float(E("WSR_SETTLE_SEC", "2")), float(E("WSR_STABLE_SEC", "10")), float(E("WSR_VERIFY_TIMEOUT", "90")), float(E("WSR_POLL_SEC", "2")))
ADVISORY_TIMEOUT, CALL_TIMEOUT, OWN_TIMEOUT = int(E("WSR_ADVISORY_TIMEOUT", "2400")), int(E("WSR_CALL_TIMEOUT", "30")), int(E("WSR_OWN_TIMEOUT", "1200"))
IDLE_READS, IDLE_POLL_SEC = 3, float(E("WSR_IDLE_POLL_SEC", "1"))
HEALTH_TIMEOUT = float(E("WSR_HEALTH_TIMEOUT", "25"))
# quem ENVIA a cliente e não tem guarda de envio em voo: só na janela da madrugada (ordem do Mayor na ga-ultd2lp.2)
SENDERS = ("auto-response", "call-autoreply", "followup-handler", "central-sender", "referral-outreach", "inbound-reply-alerter", "pipedrive")
# nomes (substring de label+daemon) que o Mayor (17/12) e os dogs (12/12) reiniciaram ociosos, sem estado nem envio: o ÚNICO jeito de entrar em plain além do `auto` do policy
PLAIN_OK = ("contacts-auth", "campaign-api", "chip-ban-watchdog", "inbound-document-bubble-tap", "call-vcard-notifier", "procob-api", "ban-risk-dashboard", "clientes-dashboard",
            "getzip-api", "fleet-alert-confirm-webhook", "campaign-state-watcher")
OWN_GUARD = {"demand_dashboard.py": "scripts/restart_demand_dashboard_guarded.sh"}      # só alcançável se o serviço sair de LOCKED_FLOOR E do notify_only_locked (hoje o demand está nos dois: a classe `own` não ocorre)
# TRAVA HUMANA (ga-bcldlqu): nunca reinicia sozinho, a nenhuma hora. frota-dashboard força-para o WhatsApp dos celulares no boot (~1 min/aparelho); a autorização do Athos de 21/09 para o demand-dashboard
# vale só para o restart MANUAL do Mayor. É um PISO no código, somado ao notify_only_locked do policy: política sem a chave (load_policy a lê como []) não destrava os dois. Soltar um deles = decisão do Athos (Regra 4).
LOCKED_FLOOR = ("frota_dashboard.py", "demand_dashboard.py")
# FAN-OUT: um símbolo alterado que é o TERMINAL da prova de HUB_MIN ou mais serviços do MESMO ranqueamento (ex.: `shared_data_dir`, que 20 de 23 chamam) é mudança de infraestrutura compartilhada. «Chama o símbolo» é
# verdade para todos de uma vez e não separa quem USA o comportamento novo (o `shared_data_dir` de 19/12 não muda nada em produção com WA_SHARED_DATA em branco): reinício em massa por isso é decisão do Mayor, não do relógio.
# O ranqueamento informa UM caminho por serviço (até o símbolo alterado mais próximo): um serviço cujo caminho termina no hub fica de fora mesmo que OUTRO símbolo alterado também o alcançasse (lado inerte; o Mayor decide).
# Piso 2: com 1 ou menos todo símbolo seria hub e nada reiniciaria nunca.
HUB_MIN = max(2, int(E("WSR_HUB_MIN", "4")))
RANK = {"plain": 0, "guarded": 1, "own": 2, "window": 3}      # do menos ao mais sensível
STATE_FILE = os.path.join(STATE_DIR, "wa-symbol-restarter.json")
# WSR_NOW (só selftest/repro) para o relógio. vazio → relógio real; ilegível (não numérico) → ValueError AQUI, na importação: o job morre antes de ler ou agir, nada é reiniciado
NOW_FIXED = int(E("WSR_NOW")) if E("WSR_NOW") else None


def clock():
    """A hora de AGORA, lida na hora de decidir e de agir. Nunca a do início da rodada: o ranqueamento leva ~16 min de relógio e cada reinício soma settle+estável+saúde (ga-ultd2lp.2, gate 1)."""
    return NOW_FIXED if NOW_FIXED is not None else int(time.time())


def log(msg):
    print("%s %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), msg), flush=True)


def sh(argv, timeout):
    """(rc, stdout) ou None: o comando não rodou (não achado, estourou o tempo). None NUNCA vale como 'vazio'."""
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    return r.returncode, r.stdout


def read_advisory():
    # vazio (listas vazias) → nada a reiniciar; falhou/ilegível → ("blind", motivo): NADA é reiniciado nesta rodada
    r = sh(shlex.split(ADVISORY_CMD), ADVISORY_TIMEOUT)
    if r is None or r[0] != 0:
        return "blind", "ranqueamento não rodou (rc %s)" % (r[0] if r else "sem execução")
    try:
        d = json.loads(r[1])
        sym, clo = d["guarded_symbol_confirmed"], d["guarded_closure_only"]
    except (ValueError, KeyError, TypeError):
        return "blind", "ranqueamento ilegível (JSON fora do formato)"
    if not isinstance(sym, list) or not isinstance(clo, list):
        return "blind", "ranqueamento ilegível (listas)"
    good, bad = [], 0
    # closure-only sem `reach.note` (ou item torto) → não conta como «sem prova»: vale cosmético, que também não reinicia; só `note` preenchida conta, e contar errado só muda o texto do log, nunca um reinício
    unproven = sum(1 for c in clo if isinstance(c, dict) and isinstance(c.get("reach"), dict) and c["reach"].get("note"))
    for it in sym:
        ok = (isinstance(it, dict) and isinstance(it.get("daemon"), str) and isinstance(it.get("label"), str) and re.fullmatch(r"[A-Za-z0-9._-]+", it["label"])
              and isinstance(it.get("pid"), int) and isinstance(it.get("reach"), dict) and it["reach"].get("reaches") is True)
        if ok:
            good.append(it)
        else:
            bad += 1
    return "ok", (good, len(clo), bad, unproven)


def load_policy():
    # vazio/sem as chaves de que a segurança depende → None (ilegível): sem 'sensitive_daemons' o job reiniciaria quem não deve
    try:
        raw = open(POLICY, encoding="utf-8").read()
    except (OSError, UnicodeDecodeError):
        return None
    out, key, kind = {}, None, None
    for line in raw.splitlines():
        line = line.split(" #", 1)[0].rstrip()
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if line[0] not in " \t":
            k, _, v = s.partition(":")
            out[k.strip()], key, kind = (None, k.strip(), None) if not v.strip() else (v.strip().strip("'\""), None, None)
        elif key and s.startswith("- "):
            if kind != "list":
                out[key], kind = [], "list"
            out[key].append(s[2:].strip().strip("'\""))
        elif key and ":" in s:
            if kind != "dict":
                out[key], kind = {}, "dict"
            k, _, v = s.partition(":")
            out[key][k.strip()] = v.strip().strip("'\"")
    ok = isinstance(out.get("sensitive_daemons"), list) and isinstance(out.get("restart_guard_scripts"), dict)
    if ok and not isinstance(out.get("notify_only_locked"), list):
        out["notify_only_locked"] = []
    return out if ok else None


def classify(it, pol):
    """(classe, motivo). Primeira regra que casa. plain é ALLOWLIST (auto/symbol_restart_plain do policy, PLAIN_OK); o que nenhuma lista cita cai em window, nunca em plain."""
    d, name = it["daemon"], (it["label"] + " " + it["daemon"]).replace("_", "-").lower()
    if it.get("clone") != "root":
        return "skip", "clone %s não é o checkout de runtime" % it.get("clone")
    # tem (piso do código OU notify_only_locked do policy) → skip; não tem → segue; policy ilegível nem chega aqui (load_policy devolve None e a rodada é cega). Vem ANTES de OWN_GUARD e das guardas: trava humana não se contorna por guarda
    if d in LOCKED_FLOOR or d in pol["notify_only_locked"]:
        return "skip", "notify_only_locked: trava humana (efeito físico no aparelho / autorização do Athos vale só para o restart manual do Mayor)"
    if d in OWN_GUARD:
        return "own", OWN_GUARD[d]
    if d in pol["restart_guard_scripts"]:
        return "guarded", pol["restart_guard_scripts"][d]
    if d in pol["sensitive_daemons"]:
        return "skip", "sensível sem guarda de envio em voo: só humano"
    if any(s in name for s in SENDERS):
        return "window", "envia a cliente, sem guarda"
    if d in (pol.get("auto") or []) or d in (pol.get("symbol_restart_plain") or []) or any(n in name for n in PLAIN_OK):
        return "plain", "revisado: sem estado nem envio"
    return "window", "serviço que nenhuma lista cita (não revisado, ex.: campanha de voz): só na madrugada"


def terminal_symbol(it):
    """O símbolo alterado que prova o item: o ÚLTIMO elo de reach.path (a cadeia entrypoint → … → símbolo). None = não sei dizer qual é."""
    # tem (lista não vazia só de str) → o último elo; vazio/ausente/torto → None: o item fica SEM chave de fan-out e vale o `reaches` do ranqueamento, como antes (o ranqueamento real sempre preenche o path)
    p = it["reach"].get("path")
    return p[-1] if isinstance(p, list) and p and all(isinstance(x, str) and x for x in p) else None


def fanout_hubs(cands):
    """{símbolo terminal: nº de serviços} para os símbolos que provam HUB_MIN ou mais serviços DESTE ranqueamento (conta serviços distintos, de qualquer classe)."""
    # vazio (nenhum item com terminal legível) → {}: nada é hub e o ranqueamento vale como veio; falhou/ilegível → o item sem terminal não conta para ninguém (não vira hub nem tira outro de hub)
    por_simbolo = {}
    for it in cands:
        sym = terminal_symbol(it)
        if sym:
            por_simbolo.setdefault(sym, set()).add(it["label"])
    return {sym: len(labels) for sym, labels in por_simbolo.items() if len(labels) >= HUB_MIN}


def in_window(now):
    return WINDOW[0] <= time.localtime(now).tm_hour < WINDOW[1]


def lc_pid(label):
    # sem a linha → (ok, None) = não carregado; rc≠0/ilegível → ("err", motivo): quem chama adia, nunca "sem pid"
    r = sh([LAUNCHCTL, "list"], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        return "err", "launchctl list falhou"
    for line in r[1].splitlines():
        c = line.split("\t")
        if len(c) >= 3 and c[2] == label:
            return "ok", int(c[0]) if c[0].isdigit() else None
    return "ok", None


def alive(pid):
    """True (vivo) | False (o processo não existe) | None (não sei): None NUNCA vale como morto nem como vivo; quem chama adia ou reprova a prova, dizendo «ps ilegível»."""
    # vazio (ps rc 1, sem linha) → False: o processo não existe; falhou/ilegível (não rodou, estourou o tempo, rc fora de 0/1, saída que contradiz o rc) → None
    r = sh([PS, "-o", "etime=", "-p", str(pid)], CALL_TIMEOUT)
    if r is None or r[0] not in (0, 1) or (r[0] == 0) != bool(r[1].strip()):
        return None
    return r[0] == 0


def local_port(name):
    m = re.search(r":(\d+)(?:->|$)", name)
    return m.group(1) if m else None


def listen_ports(pid):
    # sem ouvinte (lsof rc 1 e saída vazia) → set(): nada a esperar; falhou/ilegível/rc 1 com saída → None (adia)
    r = sh([LSOF, "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"], CALL_TIMEOUT)
    if r is None or r[0] not in (0, 1):
        return None
    names = [l for l in r[1].splitlines() if l.startswith("n")]
    if r[0] == 1 and names:
        return None
    return {p for p in (local_port(n) for n in names) if p}


def idle(pid):
    """(True|False|None, motivo): sem cliente HTTP em voo (ESTABLISHED na porta que o serviço escuta) em IDLE_READS leituras seguidas."""
    for i in range(IDLE_READS):
        ports = listen_ports(pid)
        if ports is None:
            return None, "lsof ilegível (LISTEN)"
        if ports:
            r = sh([LSOF, "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:ESTABLISHED", "-Fn"], CALL_TIMEOUT)
            if r is None or r[0] not in (0, 1):
                return None, "lsof ilegível (ESTABLISHED)"
            n = sum(1 for l in r[1].splitlines() if l.startswith("n") and "->" in l and local_port(l) in ports)
            if n:
                return False, "%d cliente(s) em voo" % n
        if i < IDLE_READS - 1:
            time.sleep(IDLE_POLL_SEC)
    return True, "sem cliente em voo"


def guard_rc(script):
    # rc 0 = pode; 1 = não; não rodou → None. Só 0 libera (None e qualquer outro valor adiam)
    r = sh([sys.executable, os.path.join(WA_DIR, script), "--quiet"], CALL_TIMEOUT)
    return None if r is None else r[0]


def checkout_synced():
    # rc 0 = origin/main já está no checkout; 1 = atrás/divergente; outro/falhou = não sei. Só 0 libera.
    r = sh([GIT, "-C", WA_DIR, "merge-base", "--is-ancestor", "origin/main", "HEAD"], CALL_TIMEOUT)
    return None if r is None or r[0] not in (0, 1) else r[0] == 0


def healthy(port):
    # sem resposta ou erro de HTTP em HEALTH_TIMEOUT s → False (a prova de saúde falha; nunca «sem porta, então saudável»: quem chama só testa quando há porta declarada)
    end = time.time() + HEALTH_TIMEOUT
    while time.time() < end:
        try:
            if urllib.request.urlopen("http://127.0.0.1:%d/" % port, timeout=3).status < 400:
                return True
        except Exception:  # noqa: BLE001 — qualquer erro de HTTP = ainda não saudável
            pass
        time.sleep(POLL_SEC)
    return False


def kick_and_verify(it, pol):
    """(True, 'pid A->B') ou (False, motivo). Pid novo vivo, estável STABLE_SEC, e porta de saúde se o policy declara."""
    label, old = it["label"], it["lc_pid"]
    r = sh([LAUNCHCTL, "kickstart", "-k", "gui/%d/%s" % (os.getuid(), label)], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        return False, "kickstart falhou (rc %s)" % (r[0] if r else "sem execução")
    time.sleep(SETTLE_SEC)
    end, new, ps_cego = time.time() + VERIFY_TIMEOUT, None, False
    while time.time() < end:
        st, p = lc_pid(label)
        if st == "ok" and p and p != old:
            # vazio (ps rc 1) → ainda não é o pid novo: tenta de novo; falhou/ilegível → também não prova nada: tenta de novo, e o motivo final diz «ps ilegível»
            up = alive(p)
            ps_cego = ps_cego or up is None
            if up:
                new = p
                break
        time.sleep(POLL_SEC)
    if new is None:
        return False, "sem pid novo vivo em %ds%s" % (VERIFY_TIMEOUT, " (ps ilegível: não deu para provar)" if ps_cego else "")
    time.sleep(STABLE_SEC)
    st, p = lc_pid(label)
    # vazio (ps rc 1) → «não ficou estável»; falhou/ilegível → reprova do mesmo jeito, dizendo «ps ilegível» (o ps só é lido se o launchd confirma o pid)
    up = alive(new) if st == "ok" and p == new else False
    if up is None:
        return False, "ps ilegível: não provei que o pid novo %d ficou estável" % new
    if not up:
        return False, "pid novo %d não ficou estável em %ds" % (new, STABLE_SEC)
    port = (pol.get("health_ports") or {}).get(it["daemon"])
    if str(port or "").isdigit() and not healthy(int(port)):
        return False, "porta %s não respondeu" % port
    return True, "pid %d->%d" % (old, new)


def state_ok(d):
    # forma do estado de que decide()/run_cycle() dependem: labels = {label: {campos numéricos}}, blind = inteiro. Outra forma = ilegível (o chamador trata como STATE-ERROR), nunca AttributeError/TypeError no meio da rodada
    num = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool)  # noqa: E731
    if not isinstance(d, dict) or not isinstance(d.get("labels", {}), dict):
        return False
    if "blind" in d and not (isinstance(d["blind"], int) and not isinstance(d["blind"], bool)):
        return False
    return all(isinstance(ls, dict) and all(num(ls[k]) for k in ("last_ok", "last_try", "fails", "quarantine_until") if k in ls) for ls in d.get("labels", {}).values())


KEEP = object()         # load_state(): o arquivo de estado existe e NÃO se leu nem se pôs de lado → fica como está, e nada o sobrescreve (o 3º estado, ao lado de «vazio» {} e «lixo» None)


def set_aside():
    """O CONTEÚDO do estado é lixo (JSON torto, forma torta, bytes que não são UTF-8): o arquivo vai inteiro para .corrupt, e None deixa a rodada cega regravar do zero.
    Dry-run não move nada. Não conseguiu pôr de lado → KEEP: regravar por cima, sem cópia dos bytes, os perderia."""
    if DRY_RUN:
        return None
    try:
        os.replace(STATE_FILE, STATE_FILE + ".corrupt")
    except OSError:
        return KEEP
    return None


def load_state():
    # vazio/ausente → {}; conteúdo ruim → posto de lado (.corrupt) e None: sem cooldown conhecido a rodada fica inerte;
    # não consegui LER (permissão, E/S) ou não consegui pôr de lado → KEEP: o arquivo pode ter cooldown e quarentena válidos, então não é tocado nem regravado
    try:
        raw = open(STATE_FILE, encoding="utf-8").read()
    except FileNotFoundError:
        return {}
    except UnicodeDecodeError:
        return set_aside()
    except OSError:
        return KEEP
    try:
        d = json.loads(raw)
        if state_ok(d):
            return d
    except (ValueError, RecursionError):
        pass
    return set_aside()


def save_state(st):
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with open(STATE_FILE + ".tmp", "w", encoding="utf-8") as f:
            json.dump(st, f)
        os.replace(STATE_FILE + ".tmp", STATE_FILE)
        return True
    except OSError:
        return False


def save_warn(st, perde):
    """save_state() DEPOIS do efeito (o reinício já saiu; a contagem cega já foi zerada em memória): não gravou (disco cheio, permissão) → uma linha WARN no log com o que a próxima rodada deixa de ver.
    Não para a rodada: se o disco continua cheio, o gravo de ANTES do próximo kickstart já barra o reinício seguinte."""
    if not save_state(st):
        log("WARN: estado NÃO gravado: %s" % perde)


def notify(title, msg, prio):
    """True só se o aviso saiu (rc 0). notify ausente/ntfy fora → WARN no log e False: quem guarda «já avisei» só guarda com True. Dry-run não avisa: False."""
    if DRY_RUN:
        return False
    r = sh([NOTIFY, "-t", title, "-p", str(prio), msg], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        log("WARN: aviso não entregue (%s): %s" % ("notify sem execução" if r is None else "notify rc %d" % r[0], title))
        return False
    return True


def blind(st, why, save=True):
    st["blind"] = st.get("blind", 0) + 1
    log("BLIND %s (%d/%d)" % (why, st["blind"], BLIND_AFTER))
    alert = st["blind"] >= BLIND_AFTER and not st.get("blind_alerted")
    # o estado (contagem) é gravado ANTES do aviso (notify não se desfaz). Estado que não grava, ou que existe e não se leu (save=False: regravá-lo destruiria o cooldown e a quarentena que guarda), é o caso à parte (1º ramo abaixo): não há onde travar nada, então o aviso sai a cada rodada.
    # «já avisei» só trava DEPOIS do aviso sair: perdido (notify ausente, ntfy fora), a próxima rodada cega tenta de novo. Travado e não gravado: WARN no log (o aviso vai repetir a cada rodada cega).
    if DRY_RUN:
        return 1
    if not save:
        sem_onde = "estado ilegível deixado como está"
    elif not save_state(st):
        sem_onde = "estado não grava"
    else:
        sem_onde = None
    if sem_onde:
        # sem onde gravar a contagem nem o «já avisei»: avisa a CADA rodada (o job está cego E mudo se calar; repete até o estado gravar ou ser lido)
        log("WARN: %s: contagem de rodadas cegas não se acumula; aviso a cada rodada" % sem_onde)
        notify("wa-symbol-restarter CEGO", "Nenhum serviço do WA está sendo reiniciado: %s (%s; este aviso se repete a cada rodada)." % (why, sem_onde), 4)
    elif alert and notify("wa-symbol-restarter CEGO", "%d rodadas sem ler: %s. Nenhum serviço do WA está sendo reiniciado." % (st["blind"], why), 4):
        st["blind_alerted"] = True
        save_warn(st, "o «já avisei» não ficou no arquivo: o aviso se repete a cada rodada cega")
    return 1


def decide(it, klass, why, pol, st, now, synced):
    """('go'|'defer'|'skip', motivo)."""
    ls = st.setdefault("labels", {}).get(it["label"], {})
    if klass == "skip":
        return "skip", why
    if ls.get("quarantine_until", 0) > now:
        return "skip", "em quarentena até %s (2 falhas seguidas)" % time.strftime("%H:%M", time.localtime(ls["quarantine_until"]))
    if now - ls.get("last_ok", 0) < COOLDOWN_SEC:
        return "defer", "reiniciado há %d min (cooldown %d min)" % ((now - ls["last_ok"]) // 60, COOLDOWN_SEC // 60)
    if synced is not True:
        return "defer", "checkout do WA %s" % ("atrás de origin/main" if synced is False else "ilegível")
    s, p = lc_pid(it["label"])
    if s != "ok":
        return "defer", p
    if p is None:
        return "skip", "sem pid vivo no launchd agora (não carregado ou parado)"
    # vazio (ps rc 1, sem linha) → SKIP «já reiniciado»; falhou/ilegível (ps não rodou, rc fora de 0/1, saída que contradiz o rc) → DEFER «ps ilegível»: a próxima rodada repete a leitura
    up = alive(it["pid"])
    if up is None:
        return "defer", "ps ilegível (não sei se o processo do ranqueamento, pid %s, ainda existe)" % it["pid"]
    if not up:
        return "skip", "o processo do ranqueamento (pid %s) não existe mais: já reiniciado depois dele" % it["pid"]
    it["lc_pid"] = p          # pid do JOB no launchd (wrapper .sh ≠ filho .py do ranqueamento): é contra ele que o pid novo se prova
    if klass == "window" and not in_window(now):
        return "defer", "fora da janela %02d-%02d h (%s)" % (WINDOW[0], WINDOW[1], why)
    if klass == "guarded":
        rc = guard_rc(why)
        return ("go", "guarda OK") if rc == 0 else ("defer", "guarda %s recusou (rc %s)" % (why, rc))
    if klass in ("plain", "window"):
        ok, m = idle(it["pid"])
        return ("go", m) if ok else ("defer", m)
    return "go", "guardado próprio"


def restart_own(it, why):
    r = sh(["bash", os.path.join(WA_DIR, why), "--motivo", "wa-symbol-restarter (ga-ultd2lp.2): merge tocou o código do demand-dashboard", "ga-ultd2lp.2"], OWN_TIMEOUT)
    if r is not None and r[0] in (3, 4, 5):
        return "defer", "guardado recusou (rc %d: rodada/reposição em curso, ou dreno não acabou; a fila volta)" % r[0]
    if r is None or r[0] != 0:
        return "fail", "guardado falhou (%s): a fila de envio pode ter ficado PAUSADA, conferir" % ("sem execução/tempo" if r is None else "rc %d" % r[0])
    return "ok", "guardado completo"


def clear_rechecks():
    # pasta ausente → nada a limpar; ilegível → WARN no log (o carimbo só limita a frequência: o reconciler reconfere de qualquer jeito em até 30 min)
    try:
        for f in os.listdir(RECHECK_DIR):
            if f.startswith("whatsapp_automation__"):
                os.remove(os.path.join(RECHECK_DIR, f))
    except FileNotFoundError:
        pass
    except OSError as e:
        log("WARN: carimbos de re-check não limpos (%s)" % e)


def run_cycle():
    log("start")
    st = load_state()
    if st is KEEP:
        log("STATE-ERROR estado que não consigo ler nem pôr de lado: o arquivo fica como está, nada é reiniciado nesta rodada")
        return blind({}, "estado ilegível (o arquivo não pôde ser lido nem posto de lado)", save=False)
    if st is None or (not DRY_RUN and not save_state(st)):
        log("STATE-ERROR estado ilegível ou sem gravar: nada é reiniciado nesta rodada")
        return blind(st if st is not None else {}, "estado ilegível ou sem gravar")      # conta como rodada cega: 3 seguidas avisam o Mayor
    status, adv = read_advisory()
    pol = load_policy() if status == "ok" else None
    if status != "ok" or pol is None:
        return blind(st, adv if status != "ok" else "restart_policy.yaml ilegível ou sem as chaves de segurança")
    if st.get("blind") or st.get("blind_alerted"):
        st["blind"], st["blind_alerted"] = 0, False      # leitura boa zera a contagem de rodadas cegas SEGUIDAS: gravada já, não só se houver restart
        if not DRY_RUN:
            save_warn(st, "a contagem de rodadas cegas não foi zerada no arquivo: a próxima rodada cega soma à anterior")
    cands, n_closure, n_bad, n_unproven = adv
    log("ranking: %d symbol-confirmed, %d closure-only (não reinicia; %d deles SEM PROVA: race/closure/SyntaxError/entrypoint, o resto é cosmético), %d item(ns) ilegível(is)" % (len(cands), n_closure, n_unproven, n_bad))
    hubs = fanout_hubs(cands)
    for sym, n in sorted(hubs.items()):
        log("fan-out: «%s» é o terminal da prova de %d serviços (≥ %d): quem o tem como prova NÃO reinicia sozinho (decisão do Mayor)" % (sym, n, HUB_MIN))
    plan = []
    for it in cands:
        k, w = classify(it, pol)
        sym = terminal_symbol(it)
        # trancado/sensível/clone já são skip pelo motivo MAIS FORTE (fica o dele); o resto, se a prova que o ranqueamento deu termina no símbolo de fan-out, também não reinicia sozinho
        if k != "skip" and sym in hubs:
            k, w = "skip", "a prova que o ranqueamento deu (um caminho por serviço) termina em «%s», terminal da prova de %d serviços deste ranqueamento (fan-out ≥ %d): mudança de infraestrutura compartilhada não diz quem USA o novo; reinício em massa é do Mayor" % (sym, hubs[sym], HUB_MIN)
        plan.append((RANK.get(k, 9), it["label"], it, k, w))
    plan.sort(key=lambda x: (x[0], x[1]))
    synced = checkout_synced() if any(p[3] != "skip" for p in plan) else True
    done, failed, stopped = [], None, False
    for _, label, it, klass, why in plan:
        verdict, m = decide(it, klass, why, pol, st, clock(), synced)
        if verdict != "go":
            log("%s %s [%s]: %s" % (verdict.upper(), label, klass, m))
            continue
        # a hora em que se AGE (as sondas de «ocioso» e as guardas levaram segundos): vale para a janela e para o last_try; o cooldown já foi lido ao decidir e o last_ok é lido quando o reinício termina
        t_act = clock()
        if klass == "window" and not in_window(t_act):
            log("DEFER %s [%s]: saiu da janela %02d-%02d h durante as sondas (%s)" % (label, klass, WINDOW[0], WINDOW[1], why))
            continue
        if DRY_RUN:
            log("WOULD restart %s [%s]: %s" % (label, klass, m))
            continue
        ls = st["labels"].setdefault(label, {})
        ls["last_try"] = t_act
        if not save_state(st):                          # sem gravar não há cooldown nem quarentena: não age
            log("STATE-ERROR sem gravar o estado antes de reiniciar %s: paro (nada foi reiniciado por esta rodada depois daqui)" % label)
            stopped = True
            break
        if klass == "own":
            res, m2 = restart_own(it, why)
        else:
            good, m2 = kick_and_verify(it, pol)
            res = "ok" if good else "fail"
        if res == "defer":
            log("DEFER %s [%s]: %s" % (label, klass, m2))
        elif res == "ok":
            ls.update(last_ok=clock(), fails=0)
            save_warn(st, "%s foi reiniciado, mas o cooldown (last_ok) não ficou no arquivo: a próxima rodada não o verá" % label)
            done.append(label)
            log("RESTARTED %s [%s]: %s" % (label, klass, m2))
        else:
            ls["fails"] = ls.get("fails", 0) + 1
            if ls["fails"] >= 2:
                ls["quarantine_until"] = clock() + QUARANTINE_SEC
            save_warn(st, "%s falhou (falha %d): %s não ficou no arquivo, a próxima rodada não a verá" % (label, ls["fails"], "a quarentena" if ls["fails"] >= 2 else "a contagem de falhas"))
            failed = (label, m2, ls["fails"])
            log("FAIL %s [%s]: %s — PARO TUDO" % (label, klass, m2))
            break
    if done:
        clear_rechecks()
        notify("WA: serviços reiniciados por símbolo", "Reiniciei %d serviço(s) que usam código mergeado: %s" % (len(done), ", ".join(done)), 3)
    if failed:
        notify("wa-symbol-restarter PAROU", "%s: %s (falha %d%s). Parei todos os reinícios desta rodada; reiniciados antes: %s." % (
            failed[0], failed[1], failed[2], ", quarentena de %dh" % (QUARANTINE_SEC // 3600) if failed[2] >= 2 else "", ", ".join(done) or "nenhum"), 4)
    log("end done=%d failed=%s" % (len(done), failed[0] if failed else "-"))
    return 1 if failed or stopped else 0


def main():
    if not ENABLED:
        log("WSR_ENABLED=0: no-op")
        return 0
    os.makedirs(os.path.dirname(LOCK_PATH), exist_ok=True)
    lock = open(LOCK_PATH, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        log("outra instância em andamento: saindo")
        return 0
    return run_cycle()


if __name__ == "__main__":
    sys.exit(main())
