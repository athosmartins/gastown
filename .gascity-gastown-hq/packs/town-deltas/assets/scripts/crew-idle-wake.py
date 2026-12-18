#!/usr/bin/env python3
"""crew-idle-wake — crew PARADA no prompt com trabalho em andamento recebe a ordem de retomar COMO INPUT (ga-esorlre.14).

## Contents
- Por que existe · O que conta como «parada» · O que conta como «trabalho pendente» · O que faz · Falhas · Uso

Por que existe (ga-esorlre.12, noite 25-26/11): depois do reboot das 23:40 a peter-wa e a oracle-wa ficaram paradas no
prompt até o Athos digitar de manhã. O vigia antigo (agent-stuck-escalation) não acordou nenhuma das duas:
  - peter-wa (wa-axkxf5.34): 359 passadas suprimidas por «PARK canônico» — a marca era `pilot:no-auto-dispatch`, que
    com dono quer dizer «não despache, o dono está fazendo», não «parada esperando decisão»;
  - oracle-wa: o .jsonl não teve NENHUMA escrita de 02:55Z a 08:53Z, mas o vigia leu «transcript avançando»,
    «AskUserQuestion pendente» e «gc session list falhou» — os três suprimem;
  - e o aviso que ele manda passa por `gc session nudge`, que numa sessão ociosa vira reminder diferido: só aparece
    quando um humano digita.
Este vigia não lê transcript nem `gc session list` (que estourava 30 s sob carga): decide pela TELA do tmux e pelas beads.

O que conta como «parada» (todas, na mesma passada e na anterior):
  - a tela do pane não tem «esc to interrupt» (o Claude Code só mostra isso com turno rodando);
  - não há pergunta aberta na tela (AskUserQuestion: «Enter to select»; permissão: «Do you want to proceed?») —
    aí a vez é de um humano, e quem cuida do prompt de permissão é o agent-stuck-escalation;
  - a caixa de entrada está vazia (ninguém digitando);
  - a tela é IGUAL à da passada anterior há IDLE_MIN_SEC (padrão 600 s).

O que conta como «trabalho pendente»: bead `in_progress` atribuída à sessão (assignee = alias, ou o nome tmux
`<alias>-ga…`) e, desde a ga-tnd1fg2, bead `open` P0/P1 `exec:auto` atribuída a ela (o caso wa-uyrplx do oracle-wa, 03/12: P0 aberta, o vigia só olhava in_progress).
Bead open P2+ não conta. NÃO conta: bead que espera outra pessoa ou o gate (`next-action:*`, `waiting-on:*`, `aguarda:*`, `blocked*`, `needs-human*`,
`gate:queued|reviewing|merging|passed`) nem bead com ESPERA DECLARADA vigente (metadata `wait.until` no futuro + `wait.reason`, a mesma regra do crew-stop-gate).
`pilot:no-auto-dispatch` (e o alias `no-auto-dispatch`) CONTA como pendente (é o caso do Peter: a crew recebe a ordem), mas NUNCA é solta: o Pilot está proibido de despachá-la, e soltar só a deixaria sem dono.
A soltura vale só para CREW: o Mayor segue recebendo as ordens de sempre e nunca é esvaziado.
Épico (issue_type ou título «EPIC:») e os rótulos de espera/retenção acima também tiram da conta a bead in_progress. A soltura FALHA FECHADA (gate ga-8347ueg): só solta o que reconhece como seguro (veta_bead: issue_type task/bug/feature; título e descrição em texto, a descrição não vazia e sem 🚨, DECISAO, «só o Athos decide», rebuild,
diagnóstico; metadata sem `pilot.*` (fora a marca da própria crew) nem gc.root_bead_id/gc.formula_contract/gc.kind; nenhum rótulo das famílias pilot:*, gate:*, depends-on:*, needs*, story:epic-split nem do park canônico
(scripts/park_labels.py, carregado em tempo de execução; ausente = nada é solto)). O vigia NÃO copia a lista de recusa do Pilot: o que ele não entende é dúvida, e dúvida = a bead segue com a crew (o log diz o motivo,
uma vez por bead). Não vale a lista do crew-stop-gate (que só exclui gate:queued|reviewing|merging|passed e os prefixos): é o Pilot que receberia a bead solta, e o gate MANTÉM a crew-autora como dona da gate:needs-human.
As marcas do trabalho da própria crew (story:in-flight, pilot:dispatched, pilot:dispatching) e o contador pilot:reclaim-count abaixo do teto nunca vetam. `pilot:no-auto-dispatch`/`no-auto-dispatch` conta como pendente mas nunca é solta.

O que faz: escreve a ordem no pane (`tmux send-keys -l` + Enter em outra chamada) — vira um turno de verdade. Conta as
tentativas; 3 seguidas sem a bead andar (updated_at) → mail ao Mayor (uma vez por episódio) e para de insistir até ela
andar. A tela não zera as tentativas: a própria ordem injetada muda a tela. A crew que TRABALHA (ocupada, pergunta, digitando) depois do prazo de graça de uma ordem
zera o episódio inteiro (tentativas, mail, soltura): rearma as 3 ordens e o mail «não reage» se ela voltar a ficar ociosa.

Soltura (ga-tnd1fg2, decisão do Athos 03/12: crew ociosa fica aberta e NÃO puxa da fila; P0/P1 presa com crew parado vai ao pool após 1 h): com >= 2 ordens sem efeito, a crew ainda parada e o
ociosidade ACUMULADA do episódio >= 1 h (só soma o tempo observado ocioso; a crew que trabalhou depois de uma ordem recomeça do zero), UMA bead P0/P1 `exec:auto` da crew por passada: (1) a nota de contexto é gravada ANTES (crew-context-note.py; exit 0 = há nota, qualquer outro = NÃO solta);
(2) pilot-manual-reclaim.sh (nunca `bd reclaim` cru) — o rc dele É lido: ≠ 0 ou sem resposta nunca vira «solta»; (3) relê a bead: só conta como solta se está `open`, sem dono e SEM as marcas do Pilot
(pilot:dispatched, pilot:dispatching, story:in-flight, metadata pilot.dispatched_at: com elas a varredura do Pilot não a vê, o caso wa-2txhl) — bead `open` que ainda é da crew perde o dono por
`bd update --assignee "" --if-assignee <dono>`; bead já solta mas ainda marcada ganha UMA segunda rodada do script, e se continua marcada é «encalhada» (mail ao Mayor na hora); (4) comentário «saiu do crew X
por ociosidade» (falha dele vai ao log). P1 depois de P0; P2 fica com a crew. Soltura que não confirma: tenta de novo na passada seguinte e, na 2ª falha, mail ao Mayor (uma vez; o mail que falhou é
repetido a cada passada até sair). Nota de contexto com rc 5 («gravei, mas não sei se entrou») não é repetida às cegas: falha definitiva, mail.

Falhas (nunca injeta nem solta sob dúvida): `tmux` ou `bd` que não respondem → nenhuma injeção na passada, log «não sei»; com store ilegível ou tela que não se leu NADA é solto;
5 passadas seguidas sem conseguir ler → mail ao Mayor (o vigia está cego). Store de beads ilegível (com outro legível) →
as sessões com bead nele não recebem ordem nesta passada e o estado do episódio delas (tentativas, avisado) fica como estava.

Uso: crew-idle-wake.py [--dry-run]   (launchd a cada 120 s; kill switch: .gc/state/crew-idle-wake.disabled)
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

CITY = Path(os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq"))
STATE_DIR = Path(os.environ.get("CREW_IDLE_WAKE_STATE", CITY / ".gc/state/crew-idle-wake"))
LOG = Path(os.environ.get("CREW_IDLE_WAKE_LOG", CITY / ".gc/logs/crew-idle-wake.log"))
KILL = CITY / ".gc/state/crew-idle-wake.disabled"
STORES = os.environ.get("CREW_IDLE_WAKE_STORES",
                        f"{CITY} /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers").split()
IDLE_MIN_SEC = int(os.environ.get("CREW_IDLE_WAKE_IDLE_SEC", "600"))
MAX_KICKS = int(os.environ.get("CREW_IDLE_WAKE_MAX_KICKS", "3"))
BLIND_ALARM_PASSES = 5
# gate ga-d0n3664: lista POSITIVA — o vigia só digita no pane do Mayor e das crews nomeadas de load_crews() (a regra da
# camada 1). Pool, dog, reviewer ou sessão de nome que ninguém cadastrou: fora, e contada na linha final da passada.
AGENTS_DIR = Path(os.environ.get("CREW_IDLE_WAKE_AGENTS", CITY / "agents"))
# gate ga-vf585df / ga-ff2… / ga-8347ueg: a soltura só solta o que RECONHECE como seguro (veta_bead, mais abaixo); as listas daqui são a camada de RÓTULO, e nenhuma delas pretende ser a lista de recusa do Pilot
# («dois guichês com listas diferentes» foi o defeito do ga-bwtrrf, e cada gate achou mais um item que a cópia não tinha: o espelho foi trocado por uma regra que falha fechada). Três fontes de veto por rótulo:
#   1. os rótulos que o Pilot recusa e que este vigia CONHECE (PILOT_VETO_*: `_filter_candidates`, `_pilot_hold_or_escalate`, `needs:engine-window`) — um PISO, não a cadeia inteira: o selftest (seção I) confere que cada um
#      deles está vetado, mas rótulo do Pilot que não está aqui cai nas famílias não reconhecidas (pilot:*, gate:*, depends-on:*, needs*, story:epic-split) ou no texto/tipo/metadata de veta_bead();
#   2. as listas CANÔNICAS de park (scripts/park_labels.py: PARK_LABELS + GATE_PARK_LABELS + story:done, e o teto de reclaim), carregadas em tempo de execução: rótulo novo no canônico passa a valer aqui sem mexer neste arquivo.
#      Canônico que não carrega (arquivo ausente/ilegível) = NÃO sei = nada é solto (as ordens seguem);
#   3. as marcas do trabalho da PRÓPRIA crew (story:in-flight, pilot:dispatched, pilot:dispatching) NUNCA vetam: o reclaim as tira.
# O gate MANTÉM a crew-autora viva como dona de uma bead `gate:needs-human`: soltá-la a deixaria sem dono, sem next-action e vetada ao pool.
PILOT_VETO_EXATOS = {"story:needs-human", "story:needs-approval", "needs-human", "needs-human-decision", "pilot:no-auto-dispatch", "no-auto-dispatch", "story:needs-device", "on-device", "engine-window:pending",
                     "framework:engine", "story:awaiting-external-merge", "pinned", "gt:message", "story:blocked", "needs:engine-window"}
PILOT_VETO_PREFIXOS = ("gate:needs-human", "needs-human", "pool:refused", "pilot:refused-reason:")      # gate:needs-human:technical, needs-human*, pool:refused:<motivo>…
# «não despache, o dono está fazendo» (o caso do Peter): CONTA como pendente (a crew recebe a ordem), mas nunca é solta. O retry de gate (gate:failed, gate:needs-fix, gate:needs-rebase) é igual: pendente e nunca solto,
# só que quem o veta é veta_soltura() (as famílias gate:*/pilot:*), não uma lista própria
NAO_DESPACHAR_EXATOS = {"pilot:no-auto-dispatch", "no-auto-dispatch"}
# (as marcas do trabalho da PRÓPRIA crew — story:in-flight, pilot:dispatched, pilot:dispatching — não estão em nenhuma dessas listas: nunca vetam; o selftest I2 trava isso)
def _park_labels_padrao() -> Path:
    """<cidade>/scripts/park_labels.py: relativo a ESTE arquivo (packs/town-deltas/assets/scripts/ → 4 acima = a cidade); numa pasta rasa (cópia em /tmp) cai em CITY/scripts: nunca levanta no import."""
    try:
        return Path(__file__).resolve().parents[4] / "scripts" / "park_labels.py"
    except IndexError:
        return CITY / "scripts" / "park_labels.py"


PARK_LABELS_PATH = Path(os.environ.get("CREW_IDLE_WAKE_PARK_LABELS") or _park_labels_padrao())
_PARK_CACHE: dict = {}


def park_labels():
    """O módulo canônico scripts/park_labels.py, ou None («não sei»). Carrega UMA vez por processo; ausente, ilegível ou sem a API esperada → None e uma linha no log (nunca um conjunto vazio que deixasse soltar)."""
    if "mod" not in _PARK_CACHE:
        mod = None
        try:
            import importlib.util
            spec = importlib.util.spec_from_file_location("park_labels_canonico", PARK_LABELS_PATH)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            if not (hasattr(mod, "PARK_LABELS") and hasattr(mod, "GATE_PARK_LABELS") and callable(getattr(mod, "label_matches", None)) and callable(getattr(mod, "is_reclaim_exhausted", None))):
                raise AttributeError("falta PARK_LABELS/GATE_PARK_LABELS/label_matches/is_reclaim_exhausted")
        except Exception as exc:  # noqa: BLE001 — qualquer falha de carga é «não sei»
            log(f"park_labels.py indisponível ({PARK_LABELS_PATH}: {type(exc).__name__}: {exc}) — NADA é solto nesta passada; as ordens seguem")
            mod = None
        _PARK_CACHE["mod"] = mod
    return _PARK_CACHE["mod"]


NAO_PENDENTE_PREFIXOS = ("next-action:", "waiting-on:", "aguarda:", "blocked")
NAO_PENDENTE_EXATOS = {"gate:queued", "gate:reviewing", "gate:merging", "gate:passed", "story:done"}   # story:done = já concluída: a ordem de «retome» não adianta (e nunca é solta: ver veta_soltura)
# ga-tnd1fg2: soltura de P0/P1 presa com crew parado. 2 ordens sem efeito E o episódio ocioso há 1 h (decisão do Athos 03/12)
RELEASE_MIN_KICKS = int(os.environ.get("CREW_IDLE_WAKE_RELEASE_KICKS", "2"))
RELEASE_AFTER_SEC = int(os.environ.get("CREW_IDLE_WAKE_RELEASE_SEC", "3600"))
RELEASE_FAILS_MAX = 2     # soltura que não confirma 2 passadas seguidas: mail ao Mayor (uma vez) e a bead segue com a crew
# o relógio da soltura é de OCIOSIDADE, não de parede (gate da ga-tnd1fg2): soma só o tempo entre observações em que a crew estava ociosa; um intervalo maior que isto entre duas
# passadas (vigia parado, máquina travada) não conta mais que isto; atividade que não é a resposta imediata a uma ordem (passada o prazo de graça) recomeça o episódio
# as marcas que escondem uma bead open sem dono da varredura do Pilot (as mesmas que o pilot-manual-reclaim.sh tira e confere)
MARCAS_PILOT = ("pilot:dispatched", "pilot:dispatching", "story:in-flight")
MARCA_PILOT_META = "pilot.dispatched_at"
FALHAS_DEFINITIVAS = ("encalhada", "nota-incerta", "retida")   # estados em que repetir às cegas é errado: contam como RELEASE_FAILS_MAX de uma vez
OCIOSO_PASSO_MAX_S = int(os.environ.get("CREW_IDLE_WAKE_PASSO_MAX", "900"))
ATIVIDADE_GRACA_S = int(os.environ.get("CREW_IDLE_WAKE_ATIVIDADE_GRACA", "900"))
NOTE_TIMEOUT = int(os.environ.get("CREW_IDLE_WAKE_NOTE_TIMEOUT", "900"))   # crew-context-note espera a crew até 300 s e o resumo até 120 s
_ASSETS = Path(__file__).resolve().parent.parent
NOTE_SCRIPT = os.environ.get("CREW_IDLE_WAKE_NOTE_SCRIPT") or str(_ASSETS / "scripts" / "crew-context-note.py")
RECLAIM_SCRIPT = os.environ.get("CREW_IDLE_WAKE_RECLAIM_SCRIPT") or str(_ASSETS / "pilot-manual-reclaim.sh")
# toda sessão do gc (Mayor e crews) vive no servidor tmux da cidade, não no padrão (gate ga-lw03yn6): sob o launchd não há $TMUX
TMUX = [os.environ.get("CREW_IDLE_WAKE_TMUX") or "tmux", "-L", os.environ.get("CREW_IDLE_WAKE_TMUX_SOCKET") or "gascity"]
# leitura da tela = a MESMA da camada 1 (boot-first-turn.py, ga-esorlre.13), que veio do nightly-session-compact.py
_DUR = r"([0-9]+h[ \t]+)?([0-9]+m[ \t]+)?[0-9]+s"
_GLYPH = r"(✻|✽|✳|✶|✢|✺|✹|·|\*)"
DIALOG_RE = re.compile(r"Do you want to proceed\?|requires confirmation|Enter to select|Esc to cancel")
BUSY_RE = re.compile(r"(…|\.\.\.)[^(]*\(" + _DUR + "|esc to interrupt")
SPIN_RE = re.compile(r"^\s*" + _GLYPH + r"\s+\S+(…|\.\.\.)", re.M)
FOOT_RE = re.compile(r"\b\d+ (?:shells?|bash(?:es)?|tasks?|monitors?)\b")
MENU_RE = re.compile(r"^\s*❯\s*\d+\.\s")
PLACEHOLDER_RE = re.compile(r'^Try ".*"$')   # a sugestão de conversa sem turno: caixa VAZIA
_DRY = False      # --dry-run: nada é gravado no estado (gate ga-lw03yn6: o ensaio consumia o alarme real)


def log(msg: str) -> None:
    linha = f"[{datetime.now():%Y-%m-%d %H:%M:%S}] [crew-idle-wake] {msg}"
    print(linha)
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("a") as fh:
            fh.write(linha + "\n")
    except OSError:
        pass


def rodar(cmd, timeout=30):
    """(rc, stdout, stderr). Timeout/binário ausente → (None, "", "") = «não respondeu», nunca «vazio»."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except (subprocess.TimeoutExpired, OSError):
        return None, "", ""


# ───────────────────────────── leituras ─────────────────────────────

def sessoes_tmux(run=rodar):
    """Nomes das sessões tmux. vazio → [] (nenhuma sessão); falhou/ilegível → None (não sei)."""
    rc, out, err = run([*TMUX, "ls", "-F", "#{session_name}"], timeout=15)
    if rc == 0:
        return [l.strip() for l in out.splitlines() if l.strip()]
    return [] if rc is not None and ("no server running" in err or "no sessions" in err) else None


def beads_em_andamento(store, run=rodar):
    """Beads in_progress do store. vazio → []; falhou/ilegível → None (sessões com bead neste store ficam sem ordem nesta passada)."""
    rc, out, _ = run(["bd", "-C", store, "list", "--status", "in_progress", "--limit", "0", "--json"], timeout=60)
    if rc != 0:
        return None
    if not (out or "").strip():
        return None          # gate ga-vww9tud: o bd imprime «[]» quando não há bead; stdout VAZIO com rc 0 é «não sei», não «nenhuma»
    try:
        dados = json.loads(out)   # third-state-waiver: JSON corrompido coberto no caso 6c/6d e stdout vazio no 6g e store ausente no 6h de crew-idle-wake.selftest.py (o check não lê selftest .py)
    except ValueError:
        return None
    return dados if isinstance(dados, list) else None


def beads_abertas(store, run=rodar):
    """Beads OPEN P0/P1 exec:auto COM DONO do store (ga-tnd1fg2). vazio → []; falhou/ilegível → None (mesma regra de beads_em_andamento: o store fica «ilegível» nesta passada).
    O filtro do bd é só para não trazer a fila inteira; o filtro que vale é o daqui (status, prioridade e dono relidos de cada bead)."""
    rc, out, _ = run(["bd", "-C", store, "list", "--status", "open", "--label", "exec:auto", "--priority-max", "1", "--limit", "0", "--json"], timeout=60)
    if rc != 0 or not (out or "").strip():
        return None          # stdout VAZIO com rc 0 é «não sei» (o bd imprime «[]» quando não há bead)
    try:
        dados = json.loads(out)   # third-state-waiver: JSON corrompido, stdout vazio e rc≠0 cobertos nos casos S4 e S7 de crew-idle-wake-release.selftest.py (o check não lê selftest .py)
    except ValueError:
        return None
    if not isinstance(dados, list):
        return None
    abertas = [b for b in dados if isinstance(b, dict) and b.get("status") == "open" and str(b.get("assignee") or "").strip()]
    sem_prio = [b.get("id") for b in abertas if not isinstance(b.get("priority"), int) or isinstance(b.get("priority"), bool)]
    if sem_prio:   # prioridade ausente ou torta NÃO vira P0/P1 (estado inerte), mas a bead não some em silêncio
        log(f"{store}: {len(sem_prio)} bead(s) aberta(s) com dono e prioridade ilegível, fora da conta: {', '.join(map(str, sem_prio[:5]))}")
    return [b for b in abertas if p01_exec_auto(b)]      # NÃO `liberavel`: no-auto-dispatch conta como pendente (recebe ordem), só não é solta


def ler_bead(store, bead_id, run=rodar):
    """A bead relida do store. falhou/ilegível/vazia → None («não sei»: quem chama NÃO conta a soltura como feita)."""
    rc, out, _ = run(["bd", "-C", store, "show", bead_id, "--json"], timeout=60)
    if rc != 0 or not (out or "").strip():
        return None
    try:
        d = json.loads(out)   # third-state-waiver: show falho/vazio/corrompido coberto nos casos S3 e S7 de crew-idle-wake-release.selftest.py (o check não lê selftest .py)
    except ValueError:
        return None
    d = d[0] if isinstance(d, list) and d else d
    return d if isinstance(d, dict) else None


def tela(sess, run=rodar):
    """As últimas 40 linhas do pane. vazio → "" (pane sem texto); falhou → None."""
    rc, out, _ = run([*TMUX, "capture-pane", "-p", "-t", sess, "-S", "-40"], timeout=15)
    return out if rc == 0 else None


# ───────────────────────────── decisões (puras) ─────────────────────────────

MAYORS = ("gastown__mayor", "gastown.mayor", "mayor")   # os 3 grafismos do Mayor (mesma classe do boot-first-turn.py, camada 1)


def dono_da_sessao(sess: str, assignee: str) -> bool:
    """Mesma equivalência da camada 1 (boot-first-turn.owns), gate ga-r62eowk: `oracle-wa`, `oracle-wa/` e `oracle-wa-gawispOUTRA`
    (outra instância da crew) são donos de `oracle-wa-gawispgux5v0`; `mayor`, `mayor/`, `gastown.mayor` e `gastown__mayor` são
    donos da sessão do Mayor."""
    a = (assignee or "").strip().rstrip("/") if isinstance(assignee, str) else ""
    if not a:
        return False
    alias = sess if sess in MAYORS else re.sub(r"-gawisp[a-z0-9]+$", "", sess)
    nomes = {sess, alias} | (set(MAYORS) if alias in MAYORS else set())
    return a in nomes or any(re.fullmatch(re.escape(n) + r"-gawisp[a-z0-9]+", a) for n in nomes)


def load_crews():
    """Crews nomeadas = a MESMA regra da camada 1 (scripts/boot-first-turn.py, crews()): agents/<n>/agent.toml com
    work_dir .../crew/<slug>, slug != worker e max_active_sessions <= 1. Pasta sem agent.toml não é crew. agents/ ilegível ou
    um agent.toml que existe e não abre → None («não sei quem é crew»: só o Mayor fica no escopo)."""
    try:
        names = sorted(os.listdir(AGENTS_DIR))   # third-state-waiver: agents/ ausente coberto no caso 7i de crew-idle-wake.selftest.py (o check não lê selftest .py)
    except OSError:
        return None
    out = set()
    for n in names:
        try:
            txt = (AGENTS_DIR / n / "agent.toml").read_text(encoding="utf-8")   # third-state-waiver: agent.toml ausente (sem-toml) no caso 7a e ilegível no 7j de crew-idle-wake.selftest.py
        except FileNotFoundError:
            continue
        except (OSError, ValueError):
            return None
        wd = re.search(r'^work_dir\s*=\s*"([^"]*)"', txt, re.M)
        mx = re.search(r"^max_active_sessions\s*=\s*(\d+)", txt, re.M)
        slug = re.search(r"/crew/([^/]+)$", wd.group(1)) if wd else None
        if slug and slug.group(1) != "worker" and not (mx and int(mx.group(1)) > 1):
            out.add(n)
    return out


def e_vigiada(nome: str, crews) -> bool:
    return nome in MAYORS or re.sub(r"-gawisp[a-z0-9]+$", "", nome) in (crews or ())


def _ate(valor):
    """wait.until → epoch (float) ou None se ilegível. ISO-8601 (sem fuso = UTC) ou epoch em segundos: a mesma leitura do crew-stop-gate."""
    t = str(valor).strip()
    if re.fullmatch(r"\d{9,11}(\.\d+)?", t):
        return float(t)
    try:
        d = datetime.fromisoformat(t.replace("Z", "+00:00"))
    except ValueError:
        return None
    return (d if d.tzinfo else d.replace(tzinfo=timezone.utc)).timestamp()


def espera_declarada(bead: dict, agora: float) -> bool:
    """Espera declarada VIGENTE = wait.until no futuro + wait.reason não vazio (a regra do crew-stop-gate). Sem as duas, ilegível ou vencida → False: a crew não ganha escudo por um
    campo torto, e a ordem volta a valer quando a espera vence."""
    meta = bead.get("metadata") if isinstance(bead.get("metadata"), dict) else {}
    ate, motivo = meta.get("wait.until"), meta.get("wait.reason")
    if ate in (None, "") or not str(motivo or "").strip():
        return False
    t = _ate(ate)
    if t is None:   # wait.until ilegível: sem escudo (a ordem continua valendo), mas a linha de log deixa o campo torto à vista
        log(f"espera declarada ilegível em {bead.get('id')}: wait.until={str(ate)[:40]!r} não é data nem epoch — não conta como espera")
        return False
    return t > agora


def prioridade_p01(bead: dict) -> bool:
    """P0/P1. prioridade ausente ou que não é inteiro → False («não sei» nunca vira P0/P1)."""
    p = bead.get("priority")
    return isinstance(p, int) and not isinstance(p, bool) and p <= 1


def pendente(bead: dict, agora=None) -> bool:
    labels = set(bead.get("labels") or [])
    if labels & NAO_PENDENTE_EXATOS:
        return False
    if any(l.startswith(NAO_PENDENTE_PREFIXOS) for l in labels):
        return False
    if retencao_humana(labels):          # decisão humana, dispositivo, janela do engine, recusa do pool…: não é trabalho que a ordem de «retome» adiante
        return False
    if espera_declarada(bead, agora if agora is not None else time.time()):
        return False
    # a mesma exclusão do crew-stop-gate: épico não é trabalho que a crew «faz» (e o pool não pega épico)
    if str(bead.get("issue_type") or "") == "epic" or re.match(r"(?i)^(EPIC|ÉPICO)[:\s]", str(bead.get("title") or "")):
        return False
    if bead.get("status") == "open":
        # bead aberta só conta se for P0/P1 exec:auto (o resto da fila aberta com dono não é «trabalho em andamento» da crew)
        return p01_exec_auto(bead)
    return True


def p01_exec_auto(bead: dict) -> bool:
    """P0/P1 exec:auto: o que a bead OPEN precisa ser para contar como trabalho pendente da crew."""
    return prioridade_p01(bead) and "exec:auto" in set(bead.get("labels") or [])


def _veta_pelo_pilot(l: str) -> bool:
    return l in PILOT_VETO_EXATOS or l.startswith(PILOT_VETO_PREFIXOS)


def retencao_humana(labels) -> list:
    """Rótulos que PARAM a bead (não é trabalho pendente e nunca é solta): os rótulos de retenção do Pilot que o vigia conhece e as famílias canônicas de human/dispositivo/blocked/não-pronta. `pilot:no-auto-dispatch` e o retry de gate
    NÃO entram (contam como pendentes, e veta_soltura() impede a soltura)."""
    ls = set(labels or [])
    achados = {l for l in ls if _veta_pelo_pilot(l) and l not in NAO_DESPACHAR_EXATOS}
    pk = park_labels()
    if pk is not None:
        familias = (getattr(pk, "NEEDS_HUMAN_LABELS", frozenset()) | getattr(pk, "MANUAL_EXEC_LABELS", frozenset()) | getattr(pk, "BLOCKED_FAMILY_LABELS", frozenset())
                    | getattr(pk, "NOT_READY_LABELS", frozenset()) | frozenset({getattr(pk, "PILOT_HELD_LABEL", "pilot:held")}))
        achados |= {l for l in ls if any(pk.label_matches(l, base) for base in familias)}
    return sorted(achados)


# gate ga-8347ueg (6º gate da mesma classe): a soltura NÃO espelha a lista de recusa do Pilot — cada gate achava «mais uma» recusa que a cópia não tinha, e a bead solta ficava sem dono e fora do pool.
# A regra é a contrária: SÓ SOLTA O QUE RECONHECE COMO SEGURO. Tudo o que o vigia não entende (tipo, texto, metadata, família de rótulo) é dúvida, e dúvida = a bead segue com a crew.
TIPOS_SEGUROS = frozenset({"task", "bug", "feature"})            # issue_type exato (o bd devolve minúsculo); decision/epic/chore/ausente/ilegível: dúvida
# famílias de rótulo que o vigia não conhece a fundo: qualquer uma presente = dúvida (o Pilot e o gate as usam para reter, e rótulo novo nasce nelas). As marcas da PRÓPRIA crew e o contador de
# reclaim (o teto é do park canônico) ficam de fora: o reclaim as tira / o contador não retém
FAMILIAS_NAO_RECONHECIDAS = ("pilot:", "gate:", "gate-", "depends-on:", "needs")
ROTULOS_NAO_RECONHECIDOS = frozenset({"story:epic-split"})
CONTADOR_RECLAIM_RE = re.compile(r"^pilot:reclaim-count:\d+$")
# metadata do Pilot/da fórmula que tira a bead da varredura (passo/raiz de fórmula graph.v2, wrapper de sling): `pilot.*` (menos a marca da própria crew) e os três `gc.*` abaixo, com valor não vazio
METADATA_GC_NAO_SEGURA = ("gc.root_bead_id", "gc.formula_contract", "gc.kind")
# texto: o que o Pilot recusa por título/descrição, aqui de forma PROPOSITALMENTE mais larga (um superconjunto só tira soltura, nunca a dá: nada para manter em dia com o pilot-dispatcher.sh)
TEXTO_DECISAO_TITULO_RE = re.compile(r"^\s*(DECIS[ÃA]O|DECISION)\b", re.I)
TEXTO_NAO_SEGURO_RE = re.compile(r"🚨|s[óo] o athos decide|rebuild|\bswap\b|bin[áa]rio|\bbinary\b|town bounce|engine[ -]window|diagn[óo]stico|n[ãa]o prop[õo]e implementa|decis[ãa]o de arquitetura", re.I)


def _rotulo_nao_reconhecido(l: str) -> bool:
    if l in MARCAS_PILOT or CONTADOR_RECLAIM_RE.match(l):
        return False
    return l in ROTULOS_NAO_RECONHECIDOS or l.startswith(FAMILIAS_NAO_RECONHECIDAS)


def veta_soltura(labels) -> list:
    """Veto por RÓTULO: os rótulos do Pilot que o vigia conhece (um piso, não a cadeia dele), TODO o canônico de park (PARK_LABELS + GATE_PARK_LABELS + story:done + teto de reclaim), «não despache» e as famílias que não reconhece
    (pilot:*, gate:*, depends-on:*, needs*, story:epic-split). As marcas do trabalho da PRÓPRIA crew nunca vetam. Canônico que não carrega → um veto «park_labels.py indisponível» (sob dúvida, nada é solto).
    Isto é UMA das camadas de veta_bead(), que olha a bead inteira; etiquetas que não são texto não passam por aqui (veta_bead as recusa antes)."""
    ls = {l for l in (labels or []) if isinstance(l, str)}
    achados = {l for l in ls if _veta_pelo_pilot(l) or _rotulo_nao_reconhecido(l)}
    pk = park_labels()
    if pk is None:
        achados.add("park_labels.py indisponível")
    else:
        bases = frozenset(pk.PARK_LABELS) | frozenset(pk.GATE_PARK_LABELS) | {"story:done"}
        achados |= {l for l in ls if any(pk.label_matches(l, base) for base in bases)}
        if pk.is_reclaim_exhausted(sorted(ls)):
            achados.add("pilot:reclaim-count (teto)")
    return sorted(achados)


def veta_bead(bead) -> list:
    """Os motivos pelos quais a bead NÃO é solta ao pool; lista vazia = o vigia a reconhece como segura. FALHA FECHADA: o que não está lá, não é do tipo esperado ou não se entende vira motivo
    (campo ausente/ilegível ≠ campo vazio ≠ campo limpo). Exige, ao mesmo tempo: issue_type em TIPOS_SEGUROS; título e descrição em texto, a descrição não vazia (o Pilot não despacha descrição vazia) e
    sem 🚨 / DECISAO / «só o Athos decide» / rebuild / diagnóstico…; metadata objeto (ou ausente: o bd omite a chave quando vazia), sem `pilot.*` (fora a marca da própria crew) nem gc.root_bead_id/gc.formula_contract/gc.kind; etiquetas em texto e
    sem o veto de rótulo de veta_soltura()."""
    # cada leitura abaixo: vazio (descrição em branco/ausente, metadata {} ou chave ausente — o bd OMITE `metadata` e `description` quando vazios) → motivo próprio ou segue, conforme a regra;
    # falhou/ilegível (campo presente com tipo errado, título/tipo/etiquetas ausentes) → SEMPRE motivo de veto, nunca «limpo»
    if not isinstance(bead, dict):
        return ["bead ilegível"]
    # etiquetas: o bd omite a chave SÓ quando a bead não tem nenhuma; aqui a bead já passou por p01_exec_auto (exige exec:auto) ou é a releitura de uma bead que o tinha — sem a chave é leitura ruim, não «sem etiquetas»
    labels = bead.get("labels")
    if not isinstance(labels, list) or not all(isinstance(l, str) for l in labels):
        return ["etiquetas ilegíveis"]
    achados = list(veta_soltura(labels))
    tipo = bead.get("issue_type")
    if not isinstance(tipo, str) or tipo not in TIPOS_SEGUROS:
        achados.append(f"issue_type:{tipo!r} (só {'/'.join(sorted(TIPOS_SEGUROS))})")
    # vazio (chave ausente — o bd a omite quando o texto é vazio — ou "") → veta como «descrição vazia», o motivo certo; falhou/ilegível (presente e não é texto) → veta como «descrição ilegível»
    titulo, desc = bead.get("title"), bead.get("description", "")
    if not isinstance(titulo, str):
        achados.append("título ilegível")
    if not isinstance(desc, str):
        achados.append("descrição ilegível")
    elif not desc.strip():
        achados.append("descrição vazia (o Pilot não despacha)")
    if isinstance(titulo, str) and TEXTO_DECISAO_TITULO_RE.search(titulo):
        achados.append("título de DECISAO")
    texto = f"{titulo if isinstance(titulo, str) else ''} {desc if isinstance(desc, str) else ''}"
    achou = TEXTO_NAO_SEGURO_RE.search(texto)
    if achou:
        achados.append(f"texto: «{achou.group(0).strip()[:30]}»")
    # vazio (chave ausente — o bd a omite quando o objeto é vazio, inclusive na releitura depois do reclaim que tirou a única chave, pilot.dispatched_at — ou {}) → lida como {}, sem veto de metadata;
    # falhou/ilegível (presente e não é objeto) → veta como «metadata ilegível»
    meta = bead.get("metadata", {})
    if not isinstance(meta, dict):
        achados.append("metadata ilegível")
    else:
        achados += [f"metadata {k}" for k in sorted(meta) if str(k).startswith("pilot.") and k != MARCA_PILOT_META]
        achados += [f"metadata {k}" for k in METADATA_GC_NAO_SEGURA if str(meta.get(k) or "").strip()]
    return achados


def liberavel(bead: dict) -> bool:
    """Só P0/P1 exec:auto vai ao pool (o pool só pega o que é exec:auto; P2 fica com a crew) e SÓ SE o vigia reconhece a bead inteira como segura (veta_bead: tipo, texto, metadata e rótulos): soltá-la
    a deixaria sem dono, sem next-action e fora do pool, e o comentário «Volta ao pool» seria falso (gates ga-vf585df, ga-v6va80l e ga-8347ueg). Qualquer dúvida ou leitura ruim = False."""
    try:
        return p01_exec_auto(bead) and not veta_bead(bead)
    except (AttributeError, TypeError, ValueError):   # bead de formato que nem p01_exec_auto lê: dúvida = não solta
        return False


def marcas_do_pilot(bead: dict) -> list:
    """As marcas do Pilot que a bead ainda leva (as de MARCAS_PILOT e a metadata pilot.dispatched_at). Lista vazia = nenhuma marca; quem chama garante antes que as etiquetas foram lidas."""
    achadas = [l for l in (bead.get("labels") or []) if l in MARCAS_PILOT]
    meta = bead.get("metadata")
    if isinstance(meta, dict) and str(meta.get(MARCA_PILOT_META) or "").strip():
        achadas.append(MARCA_PILOT_META)
    return achadas


def estado_da_tela(texto: str) -> str:
    """'ociosa' SÓ com o prompt do Claude à vista, nada rodando, nenhum diálogo, caixa vazia (a sugestão «Try "..."» conta
    como vazia) e nenhum trabalho de fundo no rodapé. Senão: 'ocupada' | 'pergunta' | 'digitando' | 'desconhecida' (tela que
    o vigia não soube ler — pane vazio, shell, transcript: nunca recebe ordem). Mesmas regras de boot-first-turn.read_pane."""
    linhas = [x.rstrip() for x in texto.splitlines() if x.strip()]
    prompt = next((x for x in reversed(linhas) if x.lstrip().startswith("❯")), None)
    if DIALOG_RE.search("\n".join(linhas[-12:])):
        return "pergunta"
    if BUSY_RE.search(texto):
        return "ocupada"
    if SPIN_RE.search(texto) or prompt is None:
        return "desconhecida"
    if MENU_RE.match(prompt):
        return "pergunta"
    rascunho = prompt.lstrip()[1:].strip()
    if rascunho and not PLACEHOLDER_RE.match(rascunho):
        return "digitando"
    if any("·" in x and FOOT_RE.search(x) for x in linhas[-3:]):
        return "ocupada"
    return "ociosa"


def assinatura(texto: str) -> str:
    # a linha de status muda sozinha (contexto, relógio, workers): compara só o corpo acima das réguas da caixa
    corpo = texto.split("\n───")[0] if "\n───" in texto else texto
    return hashlib.sha256(corpo.encode()).hexdigest()[:16]


def mensagem(ids, minutos: int) -> str:
    lista = ", ".join(ids[:5])
    return (f"[vigia ga-esorlre.14] Você está parado há {minutos} min com trabalho em andamento: {lista}. "
            f"Retome agora (bd show + último comentário/handoff da bead) e siga até terminar. "
            f"Se está esperando alguém, registre na bead (next-action:mayor + comentário, ou AskUserQuestion ao Athos) "
            f"em vez de ficar parado.")


# ───────────────────────────── estado ─────────────────────────────

def ler_estado(nome: str) -> dict:
    try:
        return json.loads((STATE_DIR / f"{nome}.json").read_text())   # third-state-waiver: estado ilegível/corrompido coberto no caso 6e/6f de crew-idle-wake.selftest.py
    except (OSError, ValueError):
        return {}


def gravar_estado(nome: str, st: dict) -> None:
    if _DRY:
        return
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    (STATE_DIR / f"{nome}.json").write_text(json.dumps(st))


def mail_mayor(assunto: str, corpo: str, dry: bool, run=rodar) -> bool:
    """True só se o mail SAIU. Falhou → False e quem chama NÃO marca como avisado (tenta de novo na próxima passada)."""
    if dry:
        log(f"DRY-RUN mail ao Mayor: {assunto}")
        return False
    rc, _, _ = run(["gc", "mail", "send", "mayor/", "-s", assunto, "-m", corpo], timeout=60)
    if rc != 0:
        log(f"mail ao Mayor FALHOU ({assunto}) — tento de novo na próxima passada")
        return False
    return True


def injetar(sess: str, texto: str, dry: bool, run=rodar) -> bool:
    if dry:
        log(f"DRY-RUN injetaria em {sess}: {texto[:90]}…")
        return True
    rc1, _, _ = run([*TMUX, "send-keys", "-t", sess, "-l", texto], timeout=15)
    if rc1 != 0:
        return False      # o texto não entrou: nem tenta o Enter
    time.sleep(1)
    rc2, _, _ = run([*TMUX, "send-keys", "-t", sess, "Enter"], timeout=15)
    return rc2 == 0


def _rodada_reclaim(bid: str, store: str, run):
    """UMA rodada do pilot-manual-reclaim.sh + releitura. Devolve (problema | None, bead relida | None). `problema` = o rc≠0 (com o fim do stderr) ou «não respondeu» — o script sai 1 DEPOIS de o
    `bd reclaim` já ter solto a bead quando não consegue confirmar que as marcas do Pilot saíram (wa-2txhl), então o rc nunca é descartado e a releitura nunca é dispensada."""
    rc, _, err = run(["bash", RECLAIM_SCRIPT, bid, store], timeout=120)
    problema = None
    if rc is None:
        problema = "o pilot-manual-reclaim.sh não respondeu (estourou 120 s ou não executa)"
    elif rc != 0:
        problema = f"pilot-manual-reclaim.sh saiu {rc}: {(err or '').strip()[-200:] or 'sem mensagem'}"
    return problema, ler_bead(store, bid, run)


def soltar(sess: str, bead: dict, store: str, ordens: int, parado_min: int, dry: bool, run=rodar):
    """Solta UMA bead P0/P1 de uma crew parada (ga-tnd1fg2). Devolve ("solta"|"adiada"|"nao-solta"|"nao-sei"|"encalhada"|"retida"|"nota-incerta"|"dry", motivo). Nada se solta sem a nota de contexto ANTES, e só
    como solta o que a RELEITURA da bead mostra: `open`, sem dono, SEM as marcas do Pilot e SEM rótulo que o Pilot não despacha. O rc do reclaim é lido (≠ 0 ou sem resposta nunca vira «solta»), mas quem decide
    é a releitura: «encalhada» = a bead já saiu da crew e ainda leva marcas que a escondem do Pilot (precisa de mão); «retida» = saiu da crew e leva retenção humana / «não despache» (sem dono e vetada ao pool);
    «nota-incerta» = a nota saiu com rc 5 (não repetir às cegas); «adiada» = a nota acordou a crew e a bead MUDOU (dono, status, espera declarada, next-action, retenção) antes do reclaim: nada foi tocado.
    A nota leva minutos: a bead é RELIDA depois dela e antes do reclaim, não se decide pelo instantâneo do começo da passada."""
    bid = bead["id"]
    if dry:
        log(f"DRY-RUN soltaria {bid} de {sess} (nota de contexto + reclaim)")
        return "dry", ""
    rc, out_nota, _ = run([sys.executable or "python3", NOTE_SCRIPT, bid, sess, "--store", store], timeout=NOTE_TIMEOUT)
    if rc == 5:
        # a nota «gravou, mas não sei se entrou — NÃO repita a chamada às cegas» (contrato do crew-context-note.py): nada é solto e a soltura não é repetida sozinha
        return "nota-incerta", "a nota de contexto saiu com rc=5 (gravei, mas não sei se entrou): não repito às cegas"
    if rc != 0:
        # exit 0 = HÁ nota; 3 = nada gravado; 4 = outra execução ainda monta; None = não respondeu: em todos o estado inerte é NÃO soltar
        if rc is None:   # sem resposta (timeout): não sei se a nota entrou — não digo «não gravada»
            return "nao-solta", f"a nota de contexto não respondeu em {NOTE_TIMEOUT}s (não sei se foi gravada): nada foi solto"
        return "nao-solta", f"a nota de contexto não está gravada (crew-context-note rc={rc})"
    # rc 0 = HÁ nota na bead, mas o caminho diz que nota: «nao-extraido» é um aviso de que o contexto NÃO foi extraído (quem pega a bead no pool lê isso, não «gravada»)
    # vazio/ilegível (stdout sem JSON, sem o campo) → «nota de contexto pedida» sem afirmar mais do que se sabe
    try:
        caminho_nota = str((json.loads(out_nota) if (out_nota or "").strip() else {}).get("caminho") or "")
    except (ValueError, AttributeError):
        caminho_nota = ""
    desc_nota = {"nao-extraido": "contexto NÃO extraído (a nota diz que não foi possível)", "crew": "nota de contexto gravada pela crew ([contexto-de-saida])",
                 "conversa": "nota de contexto gravada a partir da conversa ([contexto-de-saida])", "ja-tem-nota": "já havia nota de contexto recente na bead"}.get(caminho_nota, "nota de contexto pedida (rc 0)")
    # a nota acordou a crew por nudge e levou minutos: a bead pode ter mudado (a crew declarou espera, pôs next-action, pediu decisão humana, andou). Relê ANTES de reclamar; mudou → nada é tocado
    # vazio/ilegível (releitura sem resposta ou sem etiquetas) → «não sei», nada é reclamado
    atual = ler_bead(store, bid, run)
    if atual is None or not isinstance(atual.get("labels"), list):
        return "nao-sei", "não consegui reler a bead depois da nota: nada foi reclamado"
    mudou = atual.get("status") != bead.get("status") or str(atual.get("assignee") or "").strip() != str(bead.get("assignee") or "").strip()
    if mudou or not pendente(atual) or not liberavel(atual):
        return "adiada", ("a bead mudou depois da nota (dono ou status diferentes)" if mudou else
                          f"a bead deixou de ser solta depois da nota (retenção/espera/next-action: {'; '.join(veta_bead(atual)) or 'espera ou next-action'})")
    if atual.get("status") == "open" and not marcas_do_pilot(atual):
        # bead JÁ open e sem as marcas do Pilot: o reclaim não tem lease para soltar e o script SOMARIA +1 em pilot:reclaim-count (no MAX_RECLAIMS=3 do inflight-reclaim-guard a bead vira gate:needs-human):
        # só tira o dono (--if-assignee, abaixo), sem gastar uma «greve» de reclaim à toa (gate ga-v6va80l, não bloqueante)
        problema, depois = None, atual
    else:
        problema, depois = _rodada_reclaim(bid, store, run)
    for segunda in (False, True):
        # vazio (a bead não está mais com a crew) → segue; falhou/ilegível (releitura sem resposta ou sem etiquetas) → «não sei», nada é afirmado
        if depois is None:
            return "nao-sei", (problema + "; " if problema else "") + "não consegui reler a bead depois do reclaim"
        if not isinstance(depois.get("labels"), list):
            return "nao-sei", "a releitura não trouxe as etiquetas: não dá para confirmar que as marcas do Pilot saíram"
        dono = str(depois.get("assignee") or "").strip()
        if depois.get("status") == "open" and dono and dono_da_sessao(sess, dono) and not problema:
            # a bead open atribuída à crew não tem lease para reclamar: o reclaim canônico não tira o dono dela. Só tira se o dono ainda é o que lemos (--if-assignee)
            run(["bd", "-C", store, "update", bid, "--assignee", "", "--if-assignee", dono], timeout=60)
            depois = ler_bead(store, bid, run)
            if depois is None:
                return "nao-sei", "não consegui reler a bead depois de tirar o dono"
            if not isinstance(depois.get("labels"), list):
                return "nao-sei", "a releitura não trouxe as etiquetas: não dá para confirmar que as marcas do Pilot saíram"
            dono = str(depois.get("assignee") or "").strip()
        solta = depois.get("status") == "open" and not dono
        if not solta:
            return ("nao-sei" if problema and "não respondeu" in problema else "nao-solta"), (
                (problema + "; " if problema else "") + f"depois do reclaim a bead está status={depois.get('status')!r} dono={dono!r}")
        marcas = marcas_do_pilot(depois)
        if not marcas:
            break
        # open e sem dono, MAS com marcas do Pilot: a varredura do Pilot a exclui (wa-2txhl) — NÃO é «solta ao pool». Uma segunda rodada do script antes de desistir (NÃO é idempotente no contador:
        # cada rodada soma 1 em pilot:reclaim-count, e no teto MAX_RECLAIMS=3 do inflight-reclaim-guard a bead vira gate:needs-human; por isso é UMA só)
        if segunda:
            return "encalhada", (f"a bead saiu da crew e está open sem dono, mas ainda leva {','.join(marcas)}: o Pilot não a vê"
                                 + (f" ({problema})" if problema else "") + f" — rode à mão: bash {RECLAIM_SCRIPT} {bid} {store}")
        problema, depois = _rodada_reclaim(bid, store, run)
    # a bead saiu da crew: ainda é algo que o vigia reconhece como seguro? (retenção, «não despache», tipo, texto ou metadata podem ter aparecido entre a releitura e o reclaim) → sem dono e fora do pool:
    # NÃO é «solta ao pool», e o comentário «Volta ao pool» seria falso
    veto = veta_bead(depois)
    if veto:
        return "retida", f"a bead saiu da crew mas leva {'; '.join(veto)}: está sem dono e o vigia não a reconhece como segura para o pool — decida à mão (devolva a dono ou tire a retenção)"
    rc_c, _, err_c = run(["bd", "-C", store, "comment", bid,
                          f"saiu do crew {sess} por ociosidade: {ordens} ordem(ns) sem efeito, ociosa há ~{parado_min} min (acumulados); {desc_nota}. Volta ao pool."], timeout=60)
    avisos = []
    if caminho_nota == "nao-extraido":
        avisos.append("contexto NÃO extraído: a nota diz que não foi possível; quem pega a bead lê isso")
    if problema:
        avisos.append(f"o reclaim reclamou mas a releitura mostra a bead solta e sem marcas ({problema})")
    if rc_c != 0:
        avisos.append(f"o comentário «saiu do crew» NÃO foi gravado (rc={rc_c}: {(err_c or '').strip()[-100:] or 'sem mensagem'}); a soltura vale")
    return "solta", "; ".join(avisos)


def ocioso_min_atual(st: dict) -> int:
    return int(st.get("ocioso_acum", 0) // 60)


def avisar_falha_de_soltura(sess: str, st: dict, ocioso_min: int, dry: bool, run=rodar) -> None:
    """Mail ao Mayor (uma vez por episódio) quando uma bead estourou RELEASE_FAILS_MAX tentativas de soltura. Mail que falha NÃO marca `solt_avisado`: a próxima passada tenta de novo
    (a bead já saiu das candidatas, então sem esta chamada o aviso nunca mais seria reentrado)."""
    pendentes = [i for i, n in st.get("solt_falhas", {}).items() if n >= RELEASE_FAILS_MAX]
    if not pendentes or st.get("solt_avisado"):
        return
    bid = pendentes[0]
    est, why = (st.get("solt_motivo", {}).get(bid) or ["nao-sei", "motivo não registrado"])[:2]
    situacao = {"encalhada": "A bead JÁ saiu da crew e ficou open sem dono com marcas do Pilot (ele não a vê): limpe à mão com pilot-manual-reclaim.sh.",
                "nao-sei": "Não sei em que estado a bead ficou: confira com bd show antes de qualquer coisa.",
                "nota-incerta": "A nota de contexto pode ter entrado ou não: confira a bead antes de soltar à mão.",
                "retida": "A bead JÁ saiu da crew e está sem dono, mas leva algo que o vigia não reconhece como seguro para o pool (retenção humana, «não despache», tipo, texto ou metadata): o motivo vem acima. Devolva a um dono ou tire o que a retém."}.get(
        est, "A bead segue com a crew; decida: soltar à mão (pilot-manual-reclaim.sh) ou acordar a crew.")
    if mail_mayor(f"crew-idle-wake: não consegui soltar {bid} de {sess}",
                  f"{bid} está presa com {sess}, ociosa há {ocioso_min} min (acumulados) depois de {st.get('tentativas', 0)} ordens, e a soltura ao pool não confirmou ({est}: {why}). {situacao}", dry, run):
        st["solt_avisado"] = True
        gravar_estado(sess, st)      # o caminho que chamou pode não gravar depois (sem candidata, cai nas ordens): sem isto o mail que SAIU se repetiria a cada passada


# ───────────────────────────── passada ─────────────────────────────

_WC_CACHE: dict = {}


def wake_compact():
    """O módulo crew-wake-compact.py (ga-nx5cqvk.3: crew parada >4 h sem conversa humana compacta ao acordar), ou None.
    vazio/falhou (arquivo ausente, ilegível, sem `ciclo`) → None e UMA linha no log por processo: a ordem de retomada segue SEM compactar (este vigia nunca depende do módulo)."""
    if "mod" not in _WC_CACHE:
        mod = None
        try:
            import importlib.util
            spec = importlib.util.spec_from_file_location("crew_wake_compact", Path(__file__).with_name("crew-wake-compact.py"))
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            if not callable(getattr(mod, "ciclo", None)):
                raise AttributeError("falta ciclo()")
        except Exception as exc:  # noqa: BLE001 — qualquer falha de carga é «não sei»
            log(f"crew-wake-compact.py indisponível ({type(exc).__name__}: {exc}) — as ordens seguem sem compactar")
            mod = None
        _WC_CACHE["mod"] = mod
    return _WC_CACHE["mod"]


def passada(dry: bool = False, run=rodar, agora=None) -> int:
    relogio_real = agora is None      # passada de verdade: depois de uma soltura (a nota leva minutos) o relógio é relido; no selftest o `agora` é o do teste
    agora = agora or time.time()
    cego = ler_estado("_cego")
    sess_list = sessoes_tmux(run)
    # gate ga-vww9tud: store configurado que sumiu não é descartado em silêncio — `bd -C` num caminho ausente sai rc≠0 → None → «ilegível»
    lidos = {s: beads_em_andamento(s, run) for s in STORES}
    abertas = {s: beads_abertas(s, run) for s in STORES}   # ga-tnd1fg2: open P0/P1 exec:auto com dono
    crews = load_crews()
    if crews is None:
        log(f"NÃO SEI quais sessões são crews: {AGENTS_DIR} ilegível — nesta passada só o Mayor está no escopo")
    if sess_list is None or all(v is None for v in lidos.values()):
        n = cego.get("passadas", 0) + 1
        gravar_estado("_cego", {"passadas": n, "avisado": cego.get("avisado", False)})
        log(f"NÃO SEI: tmux={'falhou' if sess_list is None else 'ok'}, stores ilegíveis — nenhuma injeção ({n} seguida(s))")
        if n >= BLIND_ALARM_PASSES and not cego.get("avisado"):
            if mail_mayor("crew-idle-wake cego", f"{n} passadas seguidas sem ler tmux/beads: crew parada não seria acordada.", dry, run):
                gravar_estado("_cego", {"passadas": n, "avisado": True})
        return 0
    gravar_estado("_cego", {"passadas": 0, "avisado": False})
    andamento = [b for v in lidos.values() if v for b in v]
    beads, vistos, loja_da_bead = [], set(), {}
    for store in STORES:
        for b in (lidos[store] or []) + (abertas[store] or []):
            if isinstance(b, dict) and b.get("id") not in vistos:
                vistos.add(b.get("id"))
                beads.append(b)
                loja_da_bead[b.get("id")] = store
    # store com QUALQUER das duas leituras falha é ilegível: «sem trabalho» pode ser só a bead que não veio, e nada é solto com leitura parcial
    ilegiveis = [st for st in STORES if lidos[st] is None or abertas[st] is None]
    for store in ilegiveis:
        log(f"store ilegível nesta passada: {store} — sessões com bead nele ficam sem ordem nesta passada")
    # gate ga-r62eowk: bead em andamento cujo dono não casa sessão viva nenhuma é «não sei de quem é» — contada e nomeada no log,
    # nunca misturada em silêncio às casadas
    orfas = [b.get("id") for b in andamento if (b.get("assignee") or "").strip() and not any(dono_da_sessao(x, b.get("assignee")) for x in sess_list)]
    if orfas:
        log(f"{len(orfas)} bead(s) em andamento sem sessão viva do dono: {', '.join(map(str, orfas[:8]))}{' …' if len(orfas) > 8 else ''}")
    injetadas = 0
    soltas = 0
    fora = [x for x in sess_list if not e_vigiada(x, crews)]
    for sess in sess_list:
        if not e_vigiada(sess, crews):
            continue
        minhas = [b for b in beads if dono_da_sessao(sess, b.get("assignee", ""))]
        trabalho = [b["id"] for b in minhas if pendente(b, agora)]
        st = ler_estado(sess)
        if not trabalho:
            # gate ga-c2ci9f8: com algum store ilegível, «sem trabalho» pode ser só a bead que não veio — o estado do episódio
            # (tentativas, avisado) fica como está; só uma leitura completa de todos os stores pode zerá-lo
            if st and not ilegiveis:
                gravar_estado(sess, {})
            continue
        texto = tela(sess, run)
        if texto is None:
            # vazio (tela sem texto) cai em «desconhecida» mais abaixo; falhou (tmux sem resposta) → «não sei»: registra a passada cega como observação DESCONHECIDA, para que o intervalo até a próxima
            # observação ociosa não entre em `ocioso_acum` (não sei ≠ ociosa). As ordens e a soltura seguem inertes nesta passada. Sem estado gravado (sem episódio) não há observação anterior a proteger
            if st:
                st["ult_obs"], st["ult_estado"] = agora, "desconhecida"
                gravar_estado(sess, st)
            log(f"{sess}: não li a tela — sem veredito")
            continue
        estado = estado_da_tela(texto)
        if estado == "desconhecida":
            log(f"{sess}: não reconheci o prompt do Claude na tela — sem ordem nesta passada")
        sig = assinatura(texto)
        # progresso de verdade = a bead andou (updated_at; no bd 1.1.0 só bd update o move — bd comment e bd label NÃO, então
        # crew que só comenta conta como parada e o teto de 3 ordens limita o custo). A tela NÃO serve pra
        # isso: a própria ordem injetada muda a tela, e o teto de tentativas nunca dispararia.
        prog = max(str(b.get("updated_at") or "") for b in minhas if b["id"] in trabalho)
        # gate ga-z3s8i5y: com algum store ilegível o `prog` só vê parte das beads — «mudou» pode ser só a bead que não veio.
        # «A bead andou» (e o episódio recomeçar) só com TODOS os stores lidos E um prog gravado completo; senão vale o gravado.
        # gate ga-anzip7u: episódio que nasce com store ilegível grava o prog como «parcial»; quando todos os stores leem,
        # adota o prog completo SEM zerar tentativas/avisado (subir ali é a bead que não veio, não a bead que andou).
        if "prog" not in st:
            st = {"prog": prog, "tentativas": 0, "avisado": False, "parcial": bool(ilegiveis)}
        elif st.get("parcial"):
            if not ilegiveis:
                st.update({"prog": prog, "parcial": False})
                gravar_estado(sess, st)
        elif st.get("prog") != prog and not ilegiveis:
            st = {"prog": prog, "tentativas": 0, "avisado": False, "parcial": False}
        # ga-tnd1fg2 (gate): o relógio da soltura é de OCIOSIDADE. Soma o intervalo desde a observação anterior SÓ quando a crew está ociosa agora; tela que não se leu ou não se reconheceu
        # não soma (não sei ≠ ociosa). Atividade (ocupada, pergunta aberta, digitando) fora do prazo de graça depois de uma ordem recomeça o episódio: a crew respondeu trabalhando.
        ult = st.get("ult_obs", agora)
        if estado == "ociosa" and st.get("ult_estado") == "ociosa":   # só o intervalo entre DUAS observações ociosas: a 1ª depois de uma atividade não herda o tempo em que ela trabalhava
            st["ocioso_acum"] = st.get("ocioso_acum", 0) + max(0, min(agora - ult, OCIOSO_PASSO_MAX_S))
        elif estado in ("ocupada", "pergunta", "digitando") and agora - st.get("ult_ordem", -1e18) > ATIVIDADE_GRACA_S:
            st.update({"ocioso_acum": 0, "tentativas": 0, "avisado": False, "solt_falhas": {}, "solt_avisado": False, "solt_vetos": {}})
        st["ult_obs"], st["ult_estado"] = agora, estado
        gravar_estado(sess, st)
        if estado != "ociosa" or st.get("sig") != sig:
            # tela mudou (ou não está ociosa): só o relógio da ociosidade recomeça; as tentativas seguem até a bead andar
            st.update({"sig": sig, "desde": agora} if estado == "ociosa" else {"sig": None, "desde": agora})
            gravar_estado(sess, st)
            continue
        parado = agora - st.get("desde", agora)
        if parado < IDLE_MIN_SEC:
            continue
        # só CRIAÇÃO de crew solta bead (decisão do Athos 03/12 fala em «crew»): o Mayor fica ocioso por desenho enquanto o Athos está fora; as ordens de sempre valem para ele, a soltura não
        if st.get("tentativas", 0) >= RELEASE_MIN_KICKS and st.get("ocioso_acum", 0) >= RELEASE_AFTER_SEC and sess not in MAYORS:
            avisar_falha_de_soltura(sess, st, ocioso_min_atual(st), dry, run)    # o mail da falha que não saiu da vez anterior volta a ser tentado
            # a soltura estaria na vez, mas o vigia não reconhece a bead como segura: a crew segue com ela, e o log diz por quê UMA vez por bead e motivo (a passada roda a cada 2 min)
            # vazio (nenhum motivo) → candidata; falhou/ilegível (campo ausente, tipo errado) → é motivo de veto, nunca candidata
            vetos_vistos = st.get("solt_vetos") if isinstance(st.get("solt_vetos"), dict) else {}
            for b in minhas:
                if b["id"] in trabalho and p01_exec_auto(b):
                    motivos = "; ".join(veta_bead(b))
                    if motivos and vetos_vistos.get(b["id"]) != motivos:
                        log(f"{sess}: {b['id']} (P{b.get('priority')}) não solta ao pool: {motivos} — o vigia só solta o que reconhece como seguro; a bead segue com a crew")
                        vetos_vistos[b["id"]] = motivos
                        st["solt_vetos"] = vetos_vistos
                        gravar_estado(sess, st)
            # P0 antes de P1 (a ordem das listas é in_progress antes de open, não prioridade)
            candidatas = sorted((b for b in minhas if b["id"] in trabalho and liberavel(b) and st.get("solt_falhas", {}).get(b["id"], 0) < RELEASE_FAILS_MAX),
                                key=lambda b: b.get("priority"))
            if candidatas and not ilegiveis and not soltas:
                alvo = candidatas[0]
                ocioso_min = int(st.get("ocioso_acum", 0) // 60)
                est, why = soltar(sess, alvo, loja_da_bead.get(alvo["id"], STORES[0]), st.get("tentativas", 0), ocioso_min, dry, run)
                if relogio_real:
                    agora = time.time()
                if est == "solta":
                    soltas += 1
                    log(f"{sess}: {alvo['id']} (P{alvo.get('priority')}) SOLTA ao pool: {st.get('tentativas', 0)} ordem(ns) sem efeito, {ocioso_min} min ociosa acumulados; nota de contexto pedida antes (rc 0)"
                        + (f" — AVISO: {why}" if why else ""))
                    gravar_estado(sess, st)
                    break      # a nota levou minutos: as beads/sessões lidas no começo da passada estão defasadas — as demais esperam a próxima passada (2 min)
                if est == "dry":
                    continue
                if est == "adiada":
                    log(f"{sess}: {alvo['id']} soltura ADIADA ({why}) — nada foi reclamado, não conta como falha")
                    gravar_estado(sess, st)
                    break
                falhas = dict(st.get("solt_falhas", {}))
                # encalhada / nota-incerta: repetir às cegas é errado (a bead já saiu da crew com marcas; a nota pode já ter entrado) — contam como o teto de uma vez, e o mail sai já
                falhas[alvo["id"]] = RELEASE_FAILS_MAX if est in FALHAS_DEFINITIVAS else falhas.get(alvo["id"], 0) + 1
                st["solt_falhas"] = falhas
                st["solt_motivo"] = dict(st.get("solt_motivo", {}), **{alvo["id"]: [est, why]})
                destino = {"encalhada": "a bead JÁ saiu da crew e o Pilot pode não vê-la: mail ao Mayor", "retida": "a bead JÁ saiu da crew, sem dono e com retenção: mail ao Mayor",
                           "nao-sei": "estado da bead não confirmado", "nota-incerta": "sem repetir a nota às cegas"}.get(est, "a bead segue com a crew")
                log(f"{sess}: {alvo['id']} NÃO solta ({est}: {why}) — falha {falhas[alvo['id']]}/{RELEASE_FAILS_MAX}, {destino}")
                avisar_falha_de_soltura(sess, st, ocioso_min, dry, run)
                gravar_estado(sess, st)
                break
        if st.get("tentativas", 0) >= MAX_KICKS:
            if not st.get("avisado") and mail_mayor(
                    f"crew {sess} não reage ao vigia (ga-esorlre.14)",
                    f"{sess} parada há {int(parado // 60)} min com {', '.join(trabalho)}; {MAX_KICKS} ordens ENTREGUES no pane "
                    f"sem a bead andar. Confira com gc session peek {sess}.", dry, run):
                st["avisado"] = True
                gravar_estado(sess, st)
            continue
        # ga-nx5cqvk.3 (decisão 5 do épico de tokens): a 1ª ordem do episódio de uma crew parada >4 h SEM conversa humana é precedida de /compact (o «acordar»); crew em conversa não é tocada.
        # «esperar» = a compactação está em curso (a prova é um compact_boundary, lida nas passadas seguintes): a ordem fica para depois, sem contar tentativa. Qualquer dúvida/falha = «seguir».
        if st.get("tentativas", 0) == 0 and sess not in MAYORS:
            wc = wake_compact()
            if wc is not None:
                acao = wc.ciclo(sess, st, agora, dry)
                gravar_estado(sess, st)
                if acao == "esperar":
                    continue
        msg = mensagem(trabalho, int(parado // 60))
        if not injetar(sess, msg, dry, run):
            # o vigia não conseguiu digitar: NÃO conta como ordem entregue (o mail do teto afirma «ordens entregues») e o
            # relógio não recomeça — tenta de novo na próxima passada
            log(f"{sess}: parada {int(parado // 60)} min com {', '.join(trabalho)} → send-keys FALHOU, não contado")
            continue
        st["tentativas"] = st.get("tentativas", 0) + 1
        st["ult_ordem"] = agora      # a resposta imediata à ordem (busy curto) não conta como «a crew voltou a trabalhar»
        st["desde"] = agora          # a próxima tentativa só depois de mais IDLE_MIN_SEC parada
        gravar_estado(sess, st)
        log(f"{sess}: parada {int(parado // 60)} min com {', '.join(trabalho)} → ordem no pane "
            f"(tentativa {st['tentativas']}/{MAX_KICKS}{', dry-run' if dry else ''})")
        injetadas += 1
    log(f"passada ok: {len(sess_list)} sessão(ões), {len(fora)} fora do escopo, {len(andamento)} bead(s) em andamento, "
        f"{len(beads) - len(andamento)} aberta(s) P0/P1 com dono, {injetadas} ordem(ns), {soltas} solta(s)")
    return injetadas


def main() -> int:
    if KILL.exists():
        log("kill switch ligado — nada a fazer")
        return 0
    import fcntl
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    trava = open(STATE_DIR / "_instancia.lock", "w")
    try:      # instância única: com a máquina carregada uma passada pode passar de 120 s, e o launchd empilharia outra
        fcntl.flock(trava, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        log("outra passada ainda rodando — esta sai sem fazer nada")
        return 0
    global _DRY
    _DRY = "--dry-run" in sys.argv
    passada(dry=_DRY)
    return 0


if __name__ == "__main__":
    sys.exit(main())
