#!/usr/bin/env python3
"""rc-reconnect.py (ga-sl1osnn): o Mayor e as crews nomeadas voltam ao Remote Control (RC) sozinhos depois de uma troca de conta do Claude, SEM matar a sessão.

POR QUE  A troca de conta no mini (04/12 ~17:30) derrubou o RC de todas de uma vez («Remote Control disconnected — signed-in claude.ai account or organization changed on this machine») e nada religou; o Mayor
  religou à mão com /remote-control. O login-rc-restore religa MATANDO a sessão (conversa nova): o Athos não quer.
O QUE FAZ  A cada 60 s (launchd) lê o pane (tmux -L gascity) do Mayor e de cada crew nomeada. DESCONECTADA = a última linha «Remote Control disconnected» (só a que COMEÇA com a frase) é posterior à última
  «/remote-control is active» e o rodapé não mostra «/rc active». Desconectada pelo motivo da TROCA DE CONTA (os outros motivos pedem /login: SKIP no log) e com o prompt OCIOSO, caixa VAZIA (sem «esc to interrupt»,
  diálogo ou rascunho): digita UMA vez «/remote-control» + Enter por desconexão (episódio nome@criada, gravado ANTES da tecla), espera RCR_VERIFY_S e confere («/remote-control is active» = CONFIRMED; diálogo aberto
  pela NOSSA digitação = UM Esc). Desconectada há RCR_ALARM_S (30 min) sem voltar: UM `notify -p 3` por passe. Nunca mata: só list-sessions, capture-pane e send-keys.
TRÊS ESTADOS  Leitura que não respondeu (lista do tmux, pane, agents/, estado) nunca vira «conectada», «ociosa», «sem sessão» nem «sem episódio»: não digita e o episódio fica como estava (lista: exit 3;
  o resto conta em `nao-sei`). Estado ilegível cega UM passe (avisa, regrava o estado) e o seguinte digita. Episódio só acaba com PROVA de que o RC voltou (ou com a sessão): a linha da queda que rola para fora da janela
  não o encerra, e um «is active» a mais com a sessão caída de novo é OUTRA desconexão; uma linha de queda a mais, RCR_ALARM_S depois da digitação, também (AGAIN; antes disso é a MESMA: a tentativa que falhou a reimprime).
  Digitação que estourou o prazo é desconhecida: a marca é desfeita e o passe seguinte lê a caixa (texto nosso = só o Enter; vazia = digita).
USO  rc-reconnect.py [--dry-run] (lê tudo; não digita, não grava, não avisa). Log: .gc/logs/rc-reconnect.log. Desliga: RCR_ENABLED=0 ou .gc/rc-reconnect.off. Saída 0 avaliou · 2 uso · 3 tmux ilegível ou trava
  (.gc/rc-reconnect.lock) que não abriu · 4 outra instância. Botões, instalação e o que NÃO está provado: docs/runbooks/rc-reconnect.md.
"""
import fcntl
import json
import os
import re
import subprocess
import sys
import time

CITY_DEFAULT = "/Users/athos/gt/.gascity-gastown-hq"
MAYORS = ("gastown__mayor", "gastown.mayor", "mayor")
TAG = "rc-reconnect:"
# a linha da queda («Remote Control disconnected — <motivo> — run /remote-control …», doc oficial errors.md) e a da volta: só a que COMEÇA assim, depois de qualquer glifo/recuo que não seja palavra nem o `❯`/`>`
# do eco de uma digitação (uma frase que as cita no meio de um texto nunca conta)
DISC_RE = re.compile(r"^[^\w/❯>]*Remote Control disconnected\b")
ACTIVE_RE = re.compile(r"^[^\w/❯>]*/remote-control is active\b")
FOOTER_RE = re.compile(r"(?<![\w/])/rc active\b")  # o indicador do rodapé, que só existe enquanto CONECTADO
RULE_RE = re.compile(r"^\s*[─━]{8,}\s*$")  # a régua de cima e a de baixo da caixa de entrada
# o ÚNICO motivo que `/remote-control` sozinho resolve (doc: «Remote Control stopped because the signed-in account changed»); o texto quebra em linhas na largura do pane, daí \s+
REASON_RE = re.compile(r"signed-in\s+claude\.ai\s+account\s+or\s+organization\s+changed")
DIALOG_RE = re.compile(r"Do you want to proceed\?|requires confirmation|Enter to select|Esc to cancel")
BUSY_RE = re.compile(r"esc to interrupt|…[^(\n]*\(\d+[hms]")
PLACEHOLDER_RE = re.compile(r'^Try ".*"$')  # sugestão apagada de conversa sem turno: não é rascunho
NO_SERVER_RE = re.compile(r"no server running|no sessions|error connecting to .*\(No such file or directory\)")  # o tmux da cidade não está de pé: nenhuma sessão, não é falha
TAIL, FOOT, RETRY_S = 40, 12, 600  # linhas do fim do pane que valem para «ocioso?» e para o rodapé; espera entre dois avisos que não foram entregues
NOTIFY_OK = (0, 10, 11)  # `notify` com NOTIFY_STRICT_EXIT=1: entregue, segurado, dedup (a mesma regra do login-rc-restore.py)
WAITING = {"working": "ocupada (turno em andamento)", "dialog": "com um diálogo aberto", "draft": "com texto na caixa de entrada", "unknown": "sem o prompt do claude à vista"}

def draft(lines):
    """o texto na caixa de entrada (depois do último `❯` das últimas TAIL linhas; a sugestão apagada não conta): '' = caixa vazia, None = sem o prompt do claude à vista."""
    prompt = next((x for x in reversed(lines[-TAIL:]) if x.lstrip().startswith("❯")), None)
    text = None if prompt is None else prompt.lstrip()[1:].strip()
    return "" if text is not None and PLACEHOLDER_RE.match(text) else text

def pane_state(lines):
    """'idle' (prompt com caixa vazia) | 'working' | 'dialog' | 'draft' | 'unknown' (sem prompt do Claude à vista), pelas últimas linhas (já sem as vazias)."""
    tail = lines[-TAIL:]
    if DIALOG_RE.search("\n".join(tail[-FOOT:])):
        return "dialog"
    if BUSY_RE.search("\n".join(tail)):
        return "working"
    text = draft(lines)
    return "unknown" if text is None else "draft" if text else "idle"

def footer(lines):
    """o rodapé do claude: as linhas depois da última régua das últimas FOOT (a borda de baixo da caixa de entrada). Sem régua à vista, essas FOOT inteiras (só pode errar para o lado de «conectada»)."""
    tail = lines[-FOOT:]
    last = max((i for i, x in enumerate(tail) if RULE_RE.match(x)), default=-1)
    return tail[last + 1:]

def rc_state(lines):
    """('connected' | 'disconnected' | 'none', motivo) pelo pane lido: 'none' = nem a queda nem a volta à vista. O motivo é a linha da queda mais as 2 seguintes (o texto quebra na largura do pane),
    até a régua ou o prompt da caixa."""
    if any(FOOTER_RE.search(x) for x in footer(lines)):  # o indicador vivo do rodapé; a mesma frase numa conversa (acima da caixa) não é o indicador
        return "connected", ""
    down = up = -1
    for i, x in enumerate(lines):
        if DISC_RE.match(x):
            down = i
        elif ACTIVE_RE.match(x):
            up = i
    if down < 0:  # a janela é o FIM da conversa: sem linha de queda à vista, um «is active» visível é mais novo que qualquer queda que rolou para fora
        return ("connected" if up >= 0 else "none"), ""
    if up > down:
        return "connected", ""
    reason = [lines[down].strip()]
    for x in lines[down + 1:down + 3]:
        if x.lstrip().startswith(("─", "❯")):
            break
        reason.append(x.strip())
    return "disconnected", " ".join(reason)

def crews(agents_dir):
    """{nome do agente: work_dir} das crews nomeadas, ou None se não deu para ler (agents/ ou um agent.toml que existe e não abre). Pasta SEM agent.toml não é crew."""
    # vazio ({}): só o Mayor é alvo; falhou (None): quem chama conta nao-sei e segue só com o Mayor — um toml ilegível não vira «não é crew» em silêncio
    try:
        names = sorted(os.listdir(agents_dir))
    except OSError:
        return None
    out = {}
    for n in names:
        try:
            with open(os.path.join(agents_dir, n, "agent.toml"), encoding="utf-8") as fh:
                txt = fh.read()
        except FileNotFoundError:
            continue
        except (OSError, ValueError):
            return None
        wd = re.search(r'^work_dir\s*=\s*"([^"]*)"', txt, re.M)
        mx = re.search(r"^max_active_sessions\s*=\s*(\d+)", txt, re.M)
        slug = re.search(r"/crew/([^/]+)$", wd.group(1)) if wd else None
        if slug and slug.group(1) != "worker" and not (mx and int(mx.group(1)) > 1):
            out[n] = wd.group(1)
    return out

def num(v, default):
    try:
        return max(float(str(v).strip()), 0.0)
    except (TypeError, ValueError):
        return default

class Job:
    def __init__(self, env, dry=False):
        g = env.get
        self.dry = dry
        self.city = g("GC_CITY_PATH") or CITY_DEFAULT
        self.tmux = [g("RCR_TMUX") or "tmux", "-L", g("RCR_TMUX_SOCKET") or "gascity"]
        self.notify = g("RCR_NOTIFY") or "notify"
        self.timeout, self.scroll = num(g("RCR_TIMEOUT_S"), 20), int(num(g("RCR_SCROLLBACK"), 1500))
        self.gap, self.verify, self.alarm_s = num(g("RCR_KEY_GAP_S"), 1.0), num(g("RCR_VERIFY_S"), 6.0), num(g("RCR_ALARM_S"), 1800.0)
        gc_dir = os.path.join(self.city, ".gc")
        self.state_path, self.lock_path = os.path.join(gc_dir, "rc-reconnect.state.json"), os.path.join(gc_dir, "rc-reconnect.lock")
        self.off_path, self.log_path = os.path.join(gc_dir, "rc-reconnect.off"), os.path.join(gc_dir, "logs", "rc-reconnect.log")
        self.enabled = g("RCR_ENABLED", "1") != "0"

    now = staticmethod(time.time)

    def run(self, argv, env=None):
        """(rc, stdout, stderr); rc None = não rodou ou estourou o prazo: nunca uma resposta vazia."""
        try:
            p = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, encoding="utf-8", errors="replace", timeout=self.timeout,
                               env=dict(os.environ, **env) if env else None)
        except (OSError, subprocess.SubprocessError):
            return None, "", ""
        return p.returncode, p.stdout, p.stderr

    def log(self, msg):
        line = "[%s] %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)
        if self.dry:
            return print(line)
        try:
            os.makedirs(os.path.dirname(self.log_path), exist_ok=True)
            with open(self.log_path, "a", encoding="utf-8") as fh:
                fh.write(line + "\n")
        except OSError as ex:
            sys.stderr.write("WARN: cannot append to %s: %s\n" % (self.log_path, ex))

    def sessions(self):
        """[(nome tmux, criada em epoch)] ou None."""
        # vazio ([]): o tmux da cidade não está de pé («no server running») ou não tem sessão: nenhum alvo; falhou/ilegível (estouro, outro erro, linha ruim): None, nunca []
        rc, out, err = self.run(self.tmux + ["list-sessions", "-F", "#{session_name}\t#{session_created}"])
        if rc is not None and rc != 0 and NO_SERVER_RE.search(err or ""):
            return []
        if rc != 0:
            return None
        rows = []
        for ln in out.splitlines():
            n, _, c = ln.partition("\t")
            if not n or not c.isdigit():
                return None
            rows.append((n, int(c)))
        return rows

    def pane(self, name):
        """as linhas não vazias do pane (histórico + tela) ou None (não leu)."""
        # vazio (pane sem texto): [] → «nenhuma desconexão à vista»; falhou (estouro, sessão que sumiu entre a lista e a leitura): None, nada é digitado e o episódio fica como estava
        rc, out, _ = self.run(self.tmux + ["capture-pane", "-p", "-J", "-t", "=%s:" % name, "-S", "-%d" % self.scroll])
        return [x.rstrip() for x in out.splitlines() if x.strip()] if rc == 0 else None

    def press(self, name, *keys):
        """True se o tmux aceitou a tecla (send-keys sem -l: nome de tecla, ex.: Enter, Escape)."""
        rc, _, _ = self.run(self.tmux + ["send-keys", "-t", "=%s:" % name] + list(keys))
        return rc == 0

    def type_line(self, name, text):
        """True se o texto foi digitado (o Enter vai em OUTRA chamada: quebra de linha dentro do texto já enviaria a linha); False se o tmux recusou ou não respondeu a tempo (o texto PODE ter entrado: o passe seguinte lê a caixa)."""
        rc, _, _ = self.run(self.tmux + ["send-keys", "-t", "=%s:" % name, "-l", text])
        if rc != 0:
            return False
        time.sleep(self.gap)
        if not self.press(name, "Enter"):
            self.log("ERROR %s: o texto foi digitado mas o Enter falhou: a linha espera na caixa de entrada" % name)
        return True

    def save(self, eps):
        try:
            save_state(self.state_path, {"v": 1, "eps": eps})
        except OSError as ex:
            self.log("WARN: cannot save %s: %s" % (self.state_path, ex))
            return False
        return True

def load_eps(path):
    """({chave nome@criada: episódio}, problema ou None). Vazio (sem arquivo) → ({}, None); ilegível ou de outro formato → ({}, texto): quem chama não digita nesse passe. Registro ruim dentro de um estado legível é só descartado."""
    # vazio (arquivo ausente): ({}, None), 1ª vez; falhou/ilegível (JSON ruim, permissão, formato estranho): ({}, motivo), e quem chama não digita nesse passe
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except FileNotFoundError:
        return {}, None
    except (OSError, ValueError) as ex:
        return {}, "ilegível (%s)" % ex
    raw = d.get("eps") if isinstance(d, dict) else None
    if not isinstance(raw, dict):
        return {}, "formato inesperado"
    eps = {}
    for k, v in raw.items():
        if isinstance(v, dict) and all(isinstance(v.get(f), (int, float)) for f in ("first", "typed", "alarm", "alarm_try")):
            # estado de antes de reason/ups/downs/gone: reason vazio não digita (inerte) e ups/downs «infinitos» só duram até o 1º passe baixá-los (sem contagem anterior, nenhuma linha é «a mais»)
            eps[k] = dict(v, name=str(v.get("name") or k.rpartition("@")[0]), why=str(v.get("why") or ""), reason=str(v.get("reason") or ""),
                          ups=v["ups"] if isinstance(v.get("ups"), int) else 10**9, downs=v["downs"] if isinstance(v.get("downs"), int) else 10**9, gone=int(bool(v.get("gone"))))
    return eps, None

def save_state(path, state):
    tmp = "%s.tmp%d" % (path, os.getpid())
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(state, fh, sort_keys=True)
    os.replace(tmp, path)

def hhmm(ts):
    return time.strftime("%H:%M", time.localtime(ts))

def describe(ep):  # o que se fez nesta sessão, para o aviso
    if ep["typed"]:
        return "digitei /remote-control às %s e não voltou" % hhmm(ep["typed"])
    return {"reason": "o motivo pede /login: não digito"}.get(ep["why"]) or "não digitei: %s" % WAITING.get(ep["why"], "não consegui digitar")

def ring(job, title, msg):
    """ONE `notify -p 3` (strict exit, forced push); True = delivered."""
    rc, _, _ = job.run([job.notify, "-p", "3", "-t", title, msg], {"NOTIFY_STRICT_EXIT": "1", "NOTIFY_FORCE_PUSH": "1"})
    job.log("ALARM %s: %s" % ("sent" if rc in NOTIFY_OK else "NOT delivered (notify rc=%s), retried in %d min" % (rc, RETRY_S // 60), msg))
    return rc in NOTIFY_OK

def run_pass(job):
    """→ (exit, contagens). Episódio = uma desconexão de uma sessão (nome@criada): digitada UMA vez, esquecida só com prova de que o Remote Control voltou (ou quando a sessão some); a linha da queda que sai da janela não é prova."""
    c = dict.fromkeys(("alvos", "desconectadas", "digitou", "confirmou", "espera", "nao-sei", "alarmes"), 0)
    now = job.now()
    rows = job.sessions()
    if rows is None:
        job.log("ERROR: não consegui avaliar, nada digitado: tmux list-sessions não respondeu")
        return 3, c
    known = crews(os.path.join(job.city, "agents"))
    if known is None:
        c["nao-sei"] += 1
        job.log("WARN: agents/ ou um agent.toml ilegível: só o Mayor é alvo neste passe")
    eps, problem = load_eps(job.state_path)
    if problem:  # estado ilegível não é «nenhum episódio»: este passe não digita (não sabe o que já digitou); o fim do passe regrava o estado e o seguinte digita
        c["nao-sei"] += 1
        job.log("WARN: %s %s: não digito neste passe; o estado é regravado e o próximo passe segue" % (job.state_path, problem))
    live = {"%s@%d" % r for r in rows}
    for key in [k for k in eps if k not in live]:  # a lista de sessões foi LIDA (não é None): a sessão que sumiu leva o episódio
        del eps[key]
    down, plan, typed = [], [], []
    for name, created in sorted(rows):
        alias = name if name in MAYORS else re.sub(r"-gawisp[a-z0-9]+$", "", name)
        if alias not in MAYORS and alias not in (known or {}):
            continue
        c["alvos"] += 1
        key = "%s@%d" % (name, created)
        lines = job.pane(name)
        if lines is None:
            c["nao-sei"] += 1
            job.log("UNKNOWN %s: capture-pane não respondeu: nada digitado e o episódio fica como estava" % name)
            continue
        st, reason = rc_state(lines)
        ep, ups, downs = eps.get(key), sum(1 for x in lines if ACTIVE_RE.match(x)), sum(1 for x in lines if DISC_RE.match(x))
        if ep is not None and (st == "connected" or st == "disconnected" and ups > ep["ups"]):  # voltou; ou voltou e caiu de novo sem passe nenhum ver (um «is active» novo na tela): o episódio acabou
            del eps[key]
            job.log("CONFIRMED %s: o Remote Control voltou (digitei às %s)" % (name, hhmm(ep["typed"])) if ep["typed"] else "RECOVERED %s: o Remote Control voltou sozinho" % name)
            c["confirmou"] += 1 if ep["typed"] else 0
            ep = None
        if ep is not None and ep["typed"] and downs > ep["downs"] and now - ep["typed"] >= job.alarm_s:
            # uma linha de queda a mais (sem ela à vista a contagem é 0), passada a janela da digitação (dentro dela, a tentativa que falhou reimprime a linha: a MESMA desconexão): o episódio velho nunca viu o RC voltar e engoliria
            # a queda nova (sem digitar, sem log, sem aviso); sem ele o `DOWN` abaixo abre o novo (a linha à vista a mais garante `disconnected`)
            job.log("AGAIN %s: linha de queda nova na tela, %d min depois de eu digitar (às %s) sem o Remote Control voltar: é outra desconexão, episódio novo" % (name, (now - ep["typed"]) // 60, hhmm(ep["typed"])))
            ep = None
        if ep is not None and st == "none":  # a linha da queda saiu da janela (saída longa, tela limpa) e nada diz que o RC voltou: segue desconectada até haver prova
            st, reason = "disconnected", ep["reason"]  # vazio (estado antigo, sem o motivo) não casa a troca de conta: não digita
            if not ep["gone"]:
                ep["gone"] = 1
                job.log("KEPT %s: a linha da queda saiu da janela do pane e nada diz que o Remote Control voltou: o episódio continua" % name)
        if st != "disconnected":
            continue
        c["desconectadas"] += 1
        if ep is None:
            ep = eps[key] = {"name": name, "first": now, "typed": 0, "alarm": 0, "alarm_try": 0, "why": "", "gone": 0}
            job.log("DOWN %s: Remote Control desconectado — %s" % (name, reason[:140]))
        ep["ups"], ep["downs"], ep["reason"] = ups, downs, reason[:200]  # a base de «voltou» e de «queda a mais» é o que a tela mostra agora (o que rolar para fora depois não vira «volta»); o motivo fica para quando a queda rolar para fora
        down.append(key)
        tag, msg = ep["why"], None
        if not REASON_RE.search(reason):
            tag, msg = "reason", "SKIP %s: o motivo da queda não se resolve com /remote-control sozinho (pede /login, ou outro tomou a sessão): não digito — %s" % (name, reason[:160])
        elif ep["typed"]:
            tag = "typed"  # já digitado nesta desconexão: espera o RC voltar; se não voltar, o alarme avisa
        else:
            tag = pane_state(lines)
            if tag == "draft" and draft(lines) == "/remote-control":  # o nosso texto ficou na caixa (o tmux estourou o prazo ao digitar): só falta o Enter
                tag = "ours"
            if tag in ("idle", "ours"):
                plan.append((name, key, tag == "ours"))
            else:
                c["nao-sei" if tag == "unknown" else "espera"] += 1
                msg = "WAIT %s: Remote Control desconectado, a sessão está %s: digito quando estiver ociosa" % (name, WAITING[tag])
        if tag != ep["why"]:
            ep["why"] = tag
            if msg:
                job.log(msg)
    for name, key, ours in ([] if problem else plan):
        ep = eps[key]
        if job.dry:
            c["digitou"] += 1
            job.log(("WOULD submit %s: o /remote-control que está na caixa receberia o Enter (dry-run)" if ours else "WOULD type %s: Remote Control desconectado e a sessão ociosa: digitaria /remote-control (dry-run)") % name)
            continue
        ep["typed"], ep["why"] = now, "typed"
        saved = job.save(eps)  # a marca vai ao disco ANTES da tecla: sem ela repetiria a tecla a cada passe
        if not (saved and (job.press(name, "Enter") if ours else job.type_line(name, "/remote-control"))):
            ep["typed"], ep["why"] = 0, "idle"  # a tecla não saiu ou o tmux não confirmou: a marca desfeita vai ao disco no fim do passe; o próximo passe lê a caixa (texto nosso = só o Enter, vazia = digita)
            c["nao-sei"] += 1
            job.log("ERROR %s: %s" % (name, "o tmux não confirmou a tecla (recusou ou estourou o prazo): o próximo passe lê a caixa e decide" if saved else "não consegui gravar o estado: não digito"))
            continue
        c["digitou"] += 1
        typed.append((name, key))
        job.log(("SUBMITTED %s: o /remote-control que ficou na caixa foi enviado com o Enter" if ours else "TYPED %s: Remote Control desconectado (troca de conta) e a sessão ociosa: digitei /remote-control") % name)
    if typed:
        time.sleep(job.verify)
        for name, key in typed:
            # vazio ([]): nenhuma linha de volta à vista, segue PENDING; falhou (None): não confirma nem fecha nada, os passes seguintes leem de novo
            lines = job.pane(name)
            if lines is not None and rc_state(lines)[0] == "connected":
                del eps[key]
                down.remove(key)
                c["confirmou"] += 1
                job.log("CONFIRMED %s: «/remote-control is active» à vista %ds depois da digitação" % (name, int(job.now() - now)))
            elif lines is not None and pane_state(lines) == "dialog":
                ok = job.press(name, "Escape")  # só diz «mandei» quando o tmux aceitou a tecla; recusada = a sessão segue presa no diálogo que a NOSSA digitação abriu
                c["nao-sei"] += 0 if ok else 1
                job.log("DIALOG %s: a digitação abriu um diálogo: mandei UM Esc para fechá-lo (não digito de novo)" % name if ok else
                        "ERROR %s: a digitação abriu um diálogo e o tmux recusou o Esc: a sessão segue presa nele" % name)
            else:
                job.log("PENDING %s: ainda sem «/remote-control is active»: o RC leva alguns segundos; os próximos passes conferem" % name)
    due = [eps[k] for k in sorted(down) if not eps[k]["alarm"] and now - eps[k]["first"] >= job.alarm_s and now - eps[k]["alarm_try"] >= RETRY_S]
    if due:
        msg = "Remote Control segue DESCONECTADO há %d+ min: %s. Religar à mão: digitar /remote-control no pane (ou /login, se o motivo pedir)." % (
            job.alarm_s // 60, "; ".join("%s (%s)" % (ep["name"], describe(ep)) for ep in due))
        if job.dry:
            job.log("WOULD notify: %s" % msg)
        else:
            for ep in due:
                ep["alarm_try"] = now  # o relógio é gravado antes de pedir: um aviso que trava também conta
            if not job.save(eps):
                job.log("ERROR: não consegui gravar o estado: não aviso (sem a marca repetiria o aviso a cada passe)")
            elif ring(job, "Remote Control: sessão sem reconectar", msg):
                for ep in due:
                    ep["alarm"] = now
                c["alarmes"] += 1
                job.save(eps)
    if not job.dry:
        job.save(eps)
    return 0, c

def is_off(job):
    # vazio (sem o arquivo .off) → ligado; ilegível (permissão, laço de symlink, EIO) → desligado: os.path.exists leria «ausente» e digitaria
    if not job.enabled:
        return True
    try:
        os.stat(job.off_path)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    return True

def main(argv=None, env=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv not in ([], ["--dry-run"]):
        sys.stderr.write("usage: rc-reconnect.py [--dry-run]\n")
        return 2
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")  # sob o launchd o locale pode ser C: as linhas levam acento
    except (AttributeError, ValueError):
        pass
    job = Job(os.environ if env is None else env, argv == ["--dry-run"])
    if is_off(job):
        print("%s desligado (RCR_ENABLED=0 ou .gc/rc-reconnect.off)" % TAG)
        return 0
    fh = None
    if not job.dry:  # o ensaio só lê: não toma a trava e roda com o job vivo
        try:
            os.makedirs(os.path.dirname(job.lock_path), exist_ok=True)
            fh = open(job.lock_path, "a")
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("%s outra instância em curso" % TAG)
            fh.close()
            return 4
        except OSError as ex:
            print("%s NÃO consegui a trava %s: %s" % (TAG, job.lock_path, ex))
            return 3
    try:
        code, c = run_pass(job)
    finally:
        if fh:
            fh.close()
    if code != 0:
        print("%s NÃO consegui avaliar (ver %s)" % (TAG, job.log_path))
        return code
    print("%s %s%s" % (TAG, " ".join("%s=%d" % kv for kv in c.items()), " (dry-run)" if job.dry else ""))
    return 0

if __name__ == "__main__":
    sys.exit(main())
