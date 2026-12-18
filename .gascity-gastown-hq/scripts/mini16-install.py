#!/usr/bin/env python3
"""mini16-install — põe o mini 16 (servidor aposentado em 02/12, sempre ligado em casa) como host do gc-session-ssh (ga-svly3kb.2.2.1).
Uso: mini16-install.py plan | install [--apply] | prove [--keep]    Doc: docs/runbooks/gc-session-ssh.md, seção "O mini 16 como host".

Irmão do `mbp-proof.py install`, SEM mexer nele: o do MBP carrega a regra de presença e o estado do notebook (free/snap/clear_markers); o 16 não dorme e não tem dono no teclado, então não herda nada disso.
O `plan` NÃO conecta ao 16: imprime o bloco e as configs e valida o bloco com `gc-session-ssh --dry-run start` (só grava .gc/runtime/mini16-install/ na cidade); quem confere o 16 é o `install --apply`.
O que o `install --apply` faz (nada antes do `--apply`; sem ele só imprime):
  0. confere ANTES de tocar no 16: a config viva (abre, é JSON e tem `hosts` objeto; bloco `mini16` vivo diferente do código = AVISO) e o wrapper do mini 64; depois NO 16: marca ~/.servidor-aposentado, ssh, tmux/python3/git/flock/claude, >= 15 GiB livres e o socket gc-remote vazio (só vale a resposta do tmux: ssh que não respondeu = «não sei» = recusa; a troca do bundle não passa por baixo de sessão viva);
  1. constrói o bundle (remote-bundle-build.py, --guard-layer session: nada vai ao ~/.claude do 16), confere aqui, envia por tar/ssh, confere LÁ (verify + bundle_hash) e troca (run/ é preservada);
  2. instala o cliente do atalho (bd, gc, gate-done → remote-shim; dolt → recusado) em ~/gt-remote/shim-bin, o spool (0700), o builder e o helper de worktree node-remote-git.sh em ~/gt-remote/bin;
  3. clona os rigs (gascity, whatsapp_automation) em ~/gt-remote/git direto do GitHub (clone parcial); vale o rc do helper E a linha `pull <rig>: ok`: ssh caído ou clone existente com OUTRA url param o install;
  4. grava a config do wrapper no mini 64 (~/.gastown/remote-shim-mini16.json) e o bloco `mini16` em .gc/session-ssh.json (relida na hora; cópia de segurança antes; os outros hosts não são tocados).
O `prove` abre e fecha uma sessão de TESTE no 16 pelo provider de verdade (gate, start, is-running, list-running, peek do PATH da sessão, stop, host vazio) e deixa o 16 como achou: o stop e o wt-rm (este, salvo com --keep) são tentados mesmo se um passo antes falhar, e um ssh ou provider que estoura o prazo vira FALHA, não traceback.
A sessão do 16 NÃO recebe credencial nem rota de produção: só fala com o mini 64 pelo atalho (spool puxado pelo remote-shim-pump) e o `dolt` do 16 é recusado por ele. É PATH reduzido e regra do claude, não sandbox: o 16 ainda guarda os arquivos do servidor aposentado (runbook, Riscos 1)."""
import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)  # a cidade VIVA (config, estado); o código pode vir de um worktree
HOST = "mini16"
SSH_TARGET = os.environ.get("MINI16_SSH") or "athos@mini-16.tail707232.ts.net"  # Tailscale (chave conferida em 05/12 contra a do .local); a LAN .local é o plano B via MINI16_SSH
MHOME = os.environ.get("MINI16_HOME", "/Users/athos").rstrip("/")
MGT = MHOME + "/gt-remote"
BUNDLE, SHIMBIN, SPOOL, MBIN, GITROOT, PROOFS = MGT + "/bundle", MGT + "/shim-bin", MGT + "/shim", MGT + "/bin", MGT + "/git", MGT + "/proof"
MINI_HOME = os.path.realpath(os.path.expanduser("~"))  # a casa no mini 64 (onde o pump roda e o segredo do pool mora)
POOL_FILE = os.environ.get("MINI16_POOL_FILE") or os.path.join(MINI_HOME, "shared", "data", "claude_pool_current_account.json")
WRAPPER_CFG = os.path.join(MINI_HOME, ".gastown", "remote-shim-mini16.json")
SOCKET = "gc-remote"
SESSION = "remote-test-remote-mini16-1"
PATHX = ["/opt/homebrew/bin", MHOME + "/.local/bin"]  # o que o PROVIDER precisa no ssh sem login (tmux, flock, claude)
# PATH da SESSÃO: o atalho PRIMEIRO (esconde o bd/gc/dolt de verdade do 16, que falam com o banco aposentado), depois as pastas fixas do sistema; nada de ~/.local/bin nem ~/go/bin.
SESSION_PATH = [SHIMBIN, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
CLAUDE_BIN = MHOME + "/.local/bin/claude"
# kimi-worker / kimi-worker-wa (ga-hymusz3): a faixa Kimi no 16; o papel é o que vem antes de `-remote-` no nome da sessão, e o `kimi-worker-wa` herda o perfil de modelo do `kimi-worker` (model_profile() do provider).
WORKTREE_RIGS = {"gate-reviewer": "gascity", "wa-worker": "whatsapp_automation", "dog": "gascity", "kimi-worker": "gascity", "kimi-worker-wa": "whatsapp_automation"}
# Perfil de modelo do papel kimi-worker (ga-do1ixn.2, trocado do OpenRouter para o plano Kimi Plus em ga-9o328cr; a MESMA forma do bloco do hetzner em .gc/session-ssh.json). Só NOMES aqui: o `secret` é o item do cofre,
# lido NO MINI 64 a cada start e injetado no ambiente da sessão; a chave nunca entra neste arquivo, na config nem no disco do 16.
KIMI_PROFILE = {"base_url": "https://api.kimi.ai/coding", "secret": "kimi-code-plan", "key_prefix": "sk-kimi-", "model": "k3.1-pro", "small_model": "k3.1-pro"}
RIGS = {"gascity": "https://github.com/athosmartins/gastown.git", "whatsapp_automation": "https://github.com/athosmartins/whatsapp-automation.git"}
# Prazos em CADEIA (ga-phpp1n9): wrapper (no mini) < cliente do atalho (neste nó) < limite do puxador (timeout_s do wrapper + 120, lido por remote-shim-pump.py a cada pedido). O wrapper corta o gate-done com SIGKILL em WRAPPER_TIMEOUT_S; o gate-done do WA leva
# 128-298 s (mediana ~240 no log do MBP; 3 das 20 últimas execuções passaram dos 300 s e morreram). Subir só um elo não adianta: o cliente com 330 s desiste (rc 125, "pode ter rodado") antes de o wrapper de 900 s cortar. O gate-done-remote.py lê o prazo do wrapper (REMOTE_SHIM_TIMEOUT_S).
WRAPPER_TIMEOUT_S = 900
CLIENT_TIMEOUT_S = 960
CAP = 3  # 16 GB de RAM, 10 núcleos: ~370 MB por sessão claude + testes (medido pelo Mayor em 04/12); sobe só com medida (docs/runbooks/gc-session-ssh.md)
# Regra Nº 4: o carimbo que deixa o provider abrir sessão REAL no host cita a fonte que um terceiro confere (`bd show ga-svly3kb.2.2.1`): o comentário do Mayor, com carimbo de hora. O pedido do Athos (03-04/12, P0) é o que a descrição da bead registra, não uma citação direta dele.
RELEASED_BY = ("gastown.mayor, comentário de 2026-12-05 11:54Z em ga-svly3kb.2.2.1 (bd show ga-svly3kb.2.2.1): bead liberada ao pool; objetivo da descrição da bead (Athos 03-04/12, P0): mini 16 no lugar do Hetzner para gate-reviewer-remote, wa-worker-remote e dog-remote"
               "; papéis kimi-worker e kimi-worker-wa: bead ga-hymusz3 (bd show ga-hymusz3; story:approved, dono gastown.mayor; a descrição da bead registra o pedido do Athos de 18/12, «qual o próximo passo pra continuar a avaliação», e a assinatura Kimi Plus paga até 01/01, ga-9o328cr)")
# A identidade que o wrapper do mini 64 aceita para o 16: a sessão de TESTE e as sessões REAIS dos três papéis. As caudas são as que o engine gera (<n>, <cauda da bead> 3-12 alnum, adhoc-<10>);
# o wrapper confere com fullmatch, então nada de sufixo a mais. Nada de ps-worker aqui (o 16 não o recebe; outro papel é decisão e bead próprias). kimi-worker e kimi-worker-wa entraram por ga-hymusz3 (a faixa Kimi no 16, no lugar do Hetzner desligado).
IDENTITY_PATTERN = r"^(remote-test-remote-mini16-[0-9]{1,3}|(gate-reviewer|wa-worker|dog|kimi-worker-wa|kimi-worker)-remote-mini16(-([0-9]{1,3}|adhoc-[A-Za-z0-9]{10}|[A-Za-z0-9]{3,12}))?)$"
MIN_FREE_KB = 15 * 1024 * 1024
# O freio do host (ga-o3jae1a): o provider só abre sessão NOVA no 16 se medir disco e memória, e com a memória livre abaixo de brake_mem_free_pct só se NÃO houver job de navegador rodando. Os jobs são o inventário da coluna MOVE
# (docs/runbooks/mini64/17-mini16-browser.md), como pedaço FIXO da linha de comando; acrescente o nome quando um job novo passar a rodar no 16, senão o freio não o vê.
BROWSER_PROCS = ["pbh_protocolos_feed.js", "pbh_edificacao_scrape.js", "iptu_bh_client.py", "claude_usage_collector.py", "motherduck_daily_cost_check.py", "discover_listings.py"]


def host_block() -> dict:
    """O bloco `mini16` de .gc/session-ssh.json. Sem presence_gate/sleeps/gui_agent: o 16 não é notebook, e o `claude auth status` dele dá loggedIn true pelo ssh (medido 04/12);
    a sessão ainda recebe a conta do POOL pela chave do cofre (claude_account), como no Hetzner e no MBP, e não a conta pessoal do 16."""
    return {"ssh": SSH_TARGET, "cap": CAP, "remote_root": BUNDLE, "remote_home": MHOME, "mini_home": MINI_HOME, "path_extra": PATHX,
            "presence_gate": False, "sleeps": False, "guard_layer": "session",
            "session_env": {"path": SESSION_PATH, "claude": CLAUDE_BIN}, "claude_account": {"current_file": POOL_FILE},
            "worktree_rigs": dict(WORKTREE_RIGS), "model_profiles": {"kimi-worker": dict(KIMI_PROFILE)}, "worktree_bin": MBIN + "/node-remote-git.sh", "worktree_git": GITROOT,
            "real_sessions_released_by": RELEASED_BY, "admission": {"brake_mem_free_pct": 20, "disk_min_gb": MIN_FREE_KB // (1024 * 1024), "browser_procs": list(BROWSER_PROCS)},
            "shim": {"spool_dir": SPOOL, "wrapper_config": WRAPPER_CFG, "idle_exit_s": 90, "poll_s": 2}}


def wrapper_config() -> dict:
    """gate_done_bin = o gate-done-remote.py (ga-csppynh): o 16 empurra direto ao origin e ele busca no origin, para o espelho, os refs da sessão -remote-mini16- antes de ler."""
    return {"city": CITY, "identity_pattern": IDENTITY_PATTERN, "nudge_pattern": "gastown\\.(mayor|deacon)", "gate_done_bin": os.path.join(CITY, "scripts", "gate-done-remote.py"),
            "log": os.path.join(MINI_HOME, ".gastown", "logs", "remote-shim-mini16.log"), "timeout_s": WRAPPER_TIMEOUT_S}


def client_config() -> dict:
    return {"transport": "spool", "spool_dir": SPOOL, "timeout_s": CLIENT_TIMEOUT_S}


def merged_config(live: dict) -> dict:
    """A config viva com o bloco do 16 posto/trocado; os outros hosts e o default_host ficam byte a byte."""
    out = json.loads(json.dumps(live))
    if not isinstance(out.get("hosts"), dict):
        raise SystemExit("session-ssh.json sem objeto `hosts`: não grava")
    out["hosts"][HOST] = host_block()
    return out


def rsh(prog: str, stdin: bytes = b"", timeout: int = 120) -> subprocess.CompletedProcess:
    cm = os.path.join(os.path.expanduser("~"), ".ssh", "cm")
    opts = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3"]
    try:
        os.makedirs(cm, 0o700, exist_ok=True)
        opts += ["-o", "ControlMaster=auto", "-o", f"ControlPath={cm}/%C", "-o", "ControlPersist=600"]
    except OSError:
        pass
    # PATH do ssh sem login: o do provider (path_extra); o prog roda em sh
    try:
        return subprocess.run([os.environ.get("GC_SSH_BIN") or "ssh", *opts, SSH_TARGET, "PATH=" + ":".join(PATHX) + ':"$PATH"; ' + prog], input=stdin, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:  # sem ssh, ou o 16 não respondeu no prazo: vira rc 255 com a causa, nunca traceback no meio do install
        return subprocess.CompletedProcess(["ssh"], 255, b"", f"{type(e).__name__}: {e}".encode())


def say(msg: str) -> None:
    print(msg, flush=True)


def provider_env(cfg_path: str) -> dict:
    return dict(os.environ, GC_SSH_CONFIG=cfg_path, GC_EXEC_STATE_DIR=os.path.join(os.path.dirname(cfg_path), "state"), GC_SSH_HOST=HOST)


def cmd_plan(_a) -> int:
    say(f"== bloco do host `{HOST}` (o que o install grava em .gc/session-ssh.json)")
    say(json.dumps(host_block(), indent=1))
    say("== config do wrapper no mini 64 (" + WRAPPER_CFG + ")\n" + json.dumps(wrapper_config(), indent=1))
    say("== config do cliente do atalho no 16 (ao lado do script)\n" + json.dumps(client_config()))
    d = os.path.join(CITY, ".gc", "runtime", "mini16-install")
    os.makedirs(d, 0o700, exist_ok=True)
    cfg = os.path.join(d, "session-ssh-plan.json")
    with open(cfg, "w") as f:
        json.dump({"hosts": {HOST: host_block()}}, f)
    bad = 0
    for name, role in ((SESSION, None), ("gate-reviewer-remote-mini16-1", "gate-reviewer"), ("wa-worker-remote-mini16-gapxi4ls", "wa-worker"), ("dog-remote-mini16-1", "dog"), ("kimi-worker-remote-mini16-1", "kimi-worker"), ("kimi-worker-wa-remote-mini16-1", "kimi-worker-wa")):
        # sessão real: o guarda de clone só vale se o ÚLTIMO --settings do comando é o do bundle (guard_layer session); a de teste não passa pelo guarda
        req = {"command": f"claude --model sonnet --settings {BUNDLE}/city/settings.json" if role else "claude --model sonnet", "work_dir": f"{GITROOT}/x/wt/{name}", "env": {k: name for k in ("GC_ALIAS", "GC_AGENT", "GC_SESSION_NAME", "GC_TEMPLATE")}, "prompt_flag": "", "prompt_suffix": ""}
        p = subprocess.run([os.path.join(HERE, "gc-session-ssh"), "--dry-run", "start", name], input=json.dumps(req).encode(), capture_output=True, env=provider_env(cfg), timeout=60)
        if p.returncode != 0:
            say(f"PROBLEMA: dry-run de {name} saiu {p.returncode}: {(p.stdout + p.stderr).decode()[-300:]}")
            bad += 1
            continue
        r = json.loads(p.stdout.decode())
        say(f"dry-run {name}: tipo {r['session_kind']} · would_refuse {r['would_refuse']} · work_dir {r['work_dir']}")
        if r["would_refuse"]:
            bad += 1
        if role and not r["work_dir"].startswith(f"{GITROOT}/{WORKTREE_RIGS[role]}/wt/{name}"):
            say(f"PROBLEMA: o worktree de {role} não caiu em {GITROOT}/{WORKTREE_RIGS[role]}/wt/")
            bad += 1
    return 1 if bad else 0


def socket_state() -> tuple:
    """(estado, texto) do socket do provider no 16. 'vazio' SÓ com a resposta do tmux (rc 1 + «no server running» ou «No such file or directory», medido no tmux 3.4: as duas saem com rc 1);
    'sessao' se ele lista algo (rc 0). O resto (ssh que não respondeu, tmux ausente ou mudo) é 'nao-sei': pergunta que falhou nunca vira «vazio»."""
    # vazio → nao-sei (saída vazia com rc 0 não prova socket vazio: um servidor sem sessão, com exit-empty off, também sai assim); falhou/ilegível (ssh caiu: rc 255; tmux ausente: rc 127) → nao-sei
    r = rsh(f"tmux -L {SOCKET} list-sessions 2>&1")   # SEM pipe: o rc que o ssh devolve é o do tmux
    out = r.stdout.decode(errors="replace").strip()
    if r.returncode == 1 and ("no server running" in out or "No such file or directory" in out):
        return "vazio", out
    if r.returncode == 0 and out:
        return "sessao", out
    return "nao-sei", f"rc {r.returncode}: {out or r.stderr.decode(errors='replace').strip()}"


def preflight() -> tuple:
    """(ok, texto). Só leitura no 16."""
    # vazio → sem as linhas marca-ok e livre_kb a saída não prova nada (recusa); falhou/ilegível (ssh caiu, rc ≠ 0) → recusa
    r = rsh('[ -f ~/.servidor-aposentado ] && echo marca-ok || echo SEM-MARCA; for c in tmux python3 git flock claude; do command -v $c >/dev/null 2>&1 || echo "FALTA $c"; done; '
            'df -k ~ | tail -1 | awk \'{print "livre_kb=" $4}\'', timeout=40)
    if r.returncode != 0:
        return False, f"ssh para {SSH_TARGET} falhou (rc {r.returncode}): {r.stderr.decode()[:200]}"
    out = r.stdout.decode()
    bad = []
    if "marca-ok" not in out:
        bad.append("o 16 não tem ~/.servidor-aposentado: este instalador só roda no servidor APOSENTADO (sem a marca não sei que a produção saiu dele)")
    bad += re.findall(r"^FALTA .*$", out, re.M)
    m = re.search(r"livre_kb=(\d+)", out)
    if not m or int(m.group(1)) < MIN_FREE_KB:
        bad.append(f"espaço livre no 16 abaixo de {MIN_FREE_KB // 1048576} GiB ({m.group(1) if m else '?'} KB)")
    s, txt = socket_state()
    if s != "vazio":
        bad.append(("há sessão aberta no socket " if s == "sessao" else "não sei se o socket está vazio: ") + SOCKET + ": " + txt[:120])
    return (not bad), "; ".join(bad) or "marca ok, ferramentas ok, espaço ok, socket vazio"


def read_live(path: str) -> tuple:
    """(config, '') ou (None, motivo). A config viva tem de abrir, ser JSON e ter `hosts` objeto: roda ANTES de qualquer mudança no 16 e de novo na hora de gravar."""
    # vazio → arquivo vazio não é JSON: devolve None; falhou/ilegível (ausente, sem permissão, JSON ruim, `hosts` fora do formato) → devolve None e o motivo, quem chama não grava o bloco
    try:
        with open(path) as f:
            live = json.load(f)
    except (OSError, ValueError) as e:
        return None, f"{path} não abre como JSON ({type(e).__name__}: {e}); GC_CITY_PATH está exportado? (cidade lida: {CITY})"
    if not isinstance(live, dict) or not isinstance(live.get("hosts"), dict):
        return None, f"{path} sem objeto `hosts`"
    return live, ""


def drift_keys(live: dict) -> list:
    """Chaves em que o bloco `mini16` VIVO difere do que o código grava ([] = sem bloco vivo, ou igual)."""
    old, new = live["hosts"].get(HOST), host_block()
    if old is None:
        return []
    if not isinstance(old, dict):
        return ["(o bloco vivo não é um objeto)"]
    return sorted(k for k in set(old) | set(new) if old.get(k) != new.get(k))


def clone_rigs() -> bool:
    """Passo 3 do install: bootstrap de cada rig NO 16. Sem pipe no comando remoto: com `| tail` o rc do ssh era o do tail e um clone existente com OUTRA url («não troco», rc 2) passava por sucesso."""
    for rig, url in RIGS.items():
        # vazio → sem a linha «pull <rig>: ok» do helper não é sucesso; falhou/ilegível (ssh caiu, helper recusou, fetch falhou: rc ≠ 0) → o install para
        r = rsh(f"GT_REMOTE_GIT={shlex.quote(GITROOT)} {shlex.quote(MBIN + '/node-remote-git.sh')} bootstrap {shlex.quote(rig)} {shlex.quote(url)} 2>&1", timeout=1500)
        out = r.stdout.decode(errors="replace").strip()
        say(f"(3) clone {rig}: rc {r.returncode} {(out or r.stderr.decode(errors='replace').strip())[-200:]}")
        if r.returncode != 0 or f"pull {rig}: ok" not in out:
            return False
    return True


def write_config_atomic(path: str, data: dict, stamp: str) -> None:
    with open(path) as f:
        old = f.read()
    with open(f"{path}.bak-{stamp}-ga-svly3kb.2.2.1", "w") as f:
        f.write(old)
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)


def finish_install(have, wc: str, cfg_live: str, stage_id: str) -> int:
    """Passo 4: o wrapper (`have` None = ausente → grava) e o bloco na config viva, RELIDA agora porque ela pode ter mudado nos minutos do install. rc 1 = o 16 já está instalado e o que falta se conserta rodando o install de novo."""
    try:
        if have is None:
            os.makedirs(os.path.dirname(WRAPPER_CFG), exist_ok=True)
            with open(WRAPPER_CFG, "w") as f:
                f.write(wc)
        say(f"(4) wrapper: {WRAPPER_CFG} {'gravado' if have is None else 'já estava igual'}")
        live, why = read_live(cfg_live)
        if live is None:
            say(f"(4) NAO GRAVEI o bloco `{HOST}`: {why}; o 16 está instalado, conserte a config e rode o install de novo (é re-executável)")
            return 1
        write_config_atomic(cfg_live, merged_config(live), stage_id)
    except OSError as e:
        say(f"(4) falhou ({type(e).__name__}: {e}); o 16 está instalado, conserte e rode o install de novo (é re-executável)")
        return 1
    say(f"(4) bloco `{HOST}` gravado em {cfg_live} (cópia {cfg_live}.bak-{stage_id}-ga-svly3kb.2.2.1)")
    return 0


def cmd_install(a) -> int:
    stage_id = time.strftime("%Y%m%d%H%M%S", time.gmtime())
    out = os.path.join(CITY, ".gc", "runtime", "mini16-install", "bundle-out")
    role_dir = os.path.join(CITY, ".gc", "agents", "dogs", "gastown.dog-1")
    builder, shim_client = os.path.join(HERE, "remote-bundle-build.py"), os.path.join(HERE, "remote-shim.py")
    helper = os.path.join(HERE, "node-remote-git.sh")
    cfg_live = os.environ.get("GC_SSH_CONFIG") or os.path.join(CITY, ".gc", "session-ssh.json")
    plan = [f"conferir ANTES de tocar no 16 a config viva {cfg_live} (abre, é JSON, tem `hosts`) e o wrapper {WRAPPER_CFG}; depois NO 16: marca ~/.servidor-aposentado, ferramentas, espaço, socket {SOCKET} vazio (resposta do tmux)",
            f"construir o bundle (--remote-root {BUNDLE} --remote-home {BUNDLE}/home, --guard-layer session, --session-path {':'.join(SESSION_PATH)}) e conferi-lo aqui",
            f"enviar por tar/ssh para {MGT}/bundle.new.{stage_id}, conferir LÁ (verify + bundle_hash) e trocar por {BUNDLE} (run/ preservada)",
            f"instalar o cliente do atalho em {SHIMBIN} (bd, gc, gate-done → remote-shim; dolt → recusado) + remote-shim.json {json.dumps(client_config())} + spool {SPOOL} (0700)",
            f"levar o builder e o node-remote-git.sh para {MBIN}; clonar {', '.join(RIGS)} em {GITROOT} (clone parcial do GitHub)",
            f"gravar {WRAPPER_CFG} (ausente → grava; igual → nada; diferente → recusa) e o bloco `{HOST}` em {cfg_live} (relida na hora; cópia .bak antes; bloco vivo diferente → AVISO; os outros hosts ficam)"]
    say("\n".join(("" if a.apply else "[dry-run] ") + f"{i}. {x}" for i, x in enumerate(plan, 1)))
    if not a.apply:
        say("[dry-run] nada foi gravado nem conectado; repita com --apply")
        return 0
    # o que se confere AQUI vem antes do primeiro ssh: o que falhasse depois deixaria o 16 meio instalado
    live, why = read_live(cfg_live)
    if live is None:
        say(f"NAO INSTALEI: {why}")
        return 1
    drift = drift_keys(live)
    if drift:
        say(f"AVISO: o bloco `{HOST}` vivo em {cfg_live} difere do que o instalador grava (chaves: {', '.join(drift)}); se o install chegar ao fim, troca o bloco pelo do código e a cópia .bak guarda o de agora")
    wc = json.dumps(wrapper_config(), indent=1) + "\n"
    # vazio → arquivo vazio é DIFERENTE do que o instalador grava (recusa abaixo); falhou/ilegível (sem permissão, ENOTDIR…) → recusa; só FileNotFoundError é «ausente»
    try:
        with open(WRAPPER_CFG) as f:
            have = f.read()
    except FileNotFoundError:
        have = None
    except OSError as e:
        say(f"NAO INSTALEI: {WRAPPER_CFG} não consigo ler ({type(e).__name__}); confira à mão")
        return 1
    if have is not None and have != wc:
        say(f"NAO INSTALEI: {WRAPPER_CFG} já existe e é diferente do que o instalador grava; confira à mão (não sobrescrevo)")
        return 1
    ok, why = preflight()
    say(f"conferência do 16: {'OK' if ok else 'RECUSADA'} — {why}")
    if not ok:
        return 3
    steps = [[sys.executable, "-I", builder, "build", "--city", CITY, "--claude-home", os.path.expanduser("~/.claude"), "--role", "dog", "--role-dir", role_dir,
              "--remote-root", BUNDLE, "--remote-home", BUNDLE + "/home", "--session-path", ":".join(SESSION_PATH), "--guard-layer", "session", "--out", out],
             [sys.executable, "-I", builder, "verify", out]]
    for st in steps:
        r = subprocess.run(st, capture_output=True, text=True)
        say(f"{st[3]}: rc {r.returncode} {(r.stdout + r.stderr).strip()[-200:]}")
        if r.returncode != 0:
            return 1
    with open(os.path.join(out, "manifest.json")) as f:
        want = json.load(f)["bundle_hash"]
    q, stage = shlex.quote, f"{MGT}/bundle.new.{stage_id}"
    r = rsh(f"umask 022; mkdir -p {q(MBIN)} {q(stage)} {q(GITROOT)} && chmod 700 {q(MGT)}")
    if r.returncode != 0:
        say(f"mkdir no 16 saiu {r.returncode}: {r.stderr.decode()[:160]}")
        return 1
    tar = subprocess.Popen(["tar", "-C", out, "-cf", "-", "."], stdout=subprocess.PIPE, env=dict(os.environ, COPYFILE_DISABLE="1"))
    x = rsh(f"tar -C {q(stage)} -xf -", tar.stdout.read(), 300)
    tar.wait()
    if tar.returncode != 0 or x.returncode != 0:
        say(f"envio do bundle falhou: tar {tar.returncode}, destino {x.returncode} {x.stderr.decode()[:160]}")
        return 1
    for src, dst in ((builder, MBIN + "/remote-bundle-build.py"), (helper, MBIN + "/node-remote-git.sh")):
        with open(src, "rb") as f:
            r = rsh(f"cat > {q(dst)} && chmod 755 {q(dst)}", f.read())
        if r.returncode != 0:
            say(f"envio de {os.path.basename(src)} saiu {r.returncode}: {r.stderr.decode()[:160]}; a pasta {stage} FICA para inspeção")
            return 1
    v = rsh(f"python3 -I {q(MBIN + '/remote-bundle-build.py')} verify {q(stage)} && python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[\"bundle_hash\"])' {q(stage + '/manifest.json')}")
    got = v.stdout.decode().strip().splitlines()[-1] if v.stdout.strip() else ""
    if v.returncode != 0 or got != want:
        say(f"verify NO 16 reprovou (rc {v.returncode}, hash {got[:12]} vs {want[:12]}): {v.stderr.decode()[:200]}; a pasta {stage} FICA para inspeção")
        return 1
    # a troca leva run/ junto e o verify do bundle novo conta qualquer arquivo de lá como sobra: a marca .stop de sessão de TESTE que o provider deixa (prova --keep, rodada morta) reprovaria.
    # O preflight já garantiu o socket vazio; só as marcas de teste do mini16 saem, qualquer outra coisa em run/ fica (e reprova, de propósito).
    swap = (f"set -e; B={q(BUNDLE)}; N={q(stage)}; O={q(MGT)}/bundle.old.{stage_id}\n"
            f'if [ -d "$B/run" ]; then find "$B/run" -maxdepth 1 -type f -name "remote-test-remote-{HOST}-[0-9]*.stop" -delete; mv "$B/run" "$N/run"; fi\n'
            f'[ ! -e "$B" ] || mv "$B" "$O"\nmv "$N" "$B"\n[ ! -d "$O" ] || find "$O" -delete\n')
    r = rsh(swap)
    if r.returncode != 0:
        say(f"troca do bundle saiu {r.returncode}: {r.stderr.decode()[:200]}")
        return 1
    v = rsh(f"python3 -I {q(MBIN + '/remote-bundle-build.py')} verify {q(BUNDLE)}")
    say(f"(1) bundle instalado em {BUNDLE} e conferido NO 16: {'OK' if v.returncode == 0 else 'FALHOU ' + v.stderr.decode()[:200]}")
    if v.returncode != 0:
        return 1
    with open(shim_client, "rb") as f:
        r = rsh(f"mkdir -p {q(SHIMBIN)} && t=$(mktemp) && cat > \"$t\" && python3 -I \"$t\" install --bin-dir {q(SHIMBIN)} --refuse-dolt --apply; rc=$?; rm -f \"$t\"; exit $rc", f.read())
    say(f"(2) cliente do atalho: rc {r.returncode} {(r.stdout + r.stderr).decode()[-200:]}")
    r2 = rsh(f"printf %s {q(json.dumps(client_config()))} > {q(SHIMBIN + '/remote-shim.json')} && mkdir -p {q(SPOOL)} && chmod 700 {q(SPOOL)}")
    say(f"(2) remote-shim.json + spool: rc {r2.returncode}")
    if r.returncode != 0 or r2.returncode != 0:
        return 1
    if not clone_rigs():
        return 1
    if finish_install(have, wc, cfg_live, stage_id) != 0:
        return 1
    say(f"INSTALAÇÃO OK; bundle_hash {want[:12]}. Prove com: mini16-install.py prove")
    return 0


def prov(args: list, stdin: str = "", timeout: int = 200, env_extra: dict = None) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env["GC_SSH_HOST"] = HOST
    env.setdefault("GC_SSH_CONFIG", os.path.join(CITY, ".gc", "session-ssh.json"))   # o provider do worktree lê a config da cidade VIVA, não a de dentro do worktree
    env.update(env_extra or {})
    try:
        return subprocess.run([os.path.join(HERE, "gc-session-ssh"), *args], input=stdin.encode(), capture_output=True, env=env, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:  # sem provider ou prazo estourado: rc 255 com a causa, como o rsh; o prove segue e ainda tenta o stop e o wt-rm do 16
        return subprocess.CompletedProcess(args, 255, b"", f"{type(e).__name__}: {e}".encode())


def cmd_prove(a) -> int:
    run = "prove" + time.strftime("%H%M%S", time.gmtime())
    checks = []

    def check(what: str, ok: bool, detail: str = "") -> bool:
        checks.append(ok)
        say(f"{'ok  ' if ok else 'FAIL'} {what}{'' if ok else ' :: ' + detail[:300]}")
        return ok

    q = shlex.quote
    g = prov(["gate", HOST], timeout=60)
    try:
        gj = json.loads(g.stdout.decode())
    except ValueError:
        gj = {}
    check("gate mini16: o provider respondeu e AVALIOU o freio (ok ou recusa com motivo; sem a chave `admission` a config viva está sem o bloco)", g.returncode in (0, 1) and isinstance(gj.get("ok"), bool) and gj.get("admission") is True, g.stdout.decode() + g.stderr.decode())
    wt = f"{GITROOT}/gascity/wt/{run}"
    r = rsh(f"GT_REMOTE_GIT={q(GITROOT)} {q(MBIN + '/node-remote-git.sh')} wt-add gascity {q(run)}", timeout=300)
    check("wt-add (helper do host) cria o worktree de teste no clone do gascity", r.returncode == 0 and "worktree" not in r.stderr.decode().lower().replace("worktrees", ""), r.stdout.decode() + r.stderr.decode())
    cmd = "/bin/sh -c 'for t in bd gc gate-done dolt; do printf \"%s=%s\\n\" $t \"$(command -v $t)\"; done; dolt version; echo PROVA-FIM; sleep 600'"
    req = {"command": cmd, "work_dir": wt, "env": {**{k: SESSION for k in ("GC_ALIAS", "GC_AGENT", "GC_SESSION_NAME", "GC_TEMPLATE")}, "GC_SESSION_ORIGIN": "ephemeral", "LANG": "en_US.UTF-8", "TERM": "xterm-256color"},
           "prompt_flag": "", "prompt_suffix": ""}
    s = prov(["start", SESSION], json.dumps(req), timeout=240)
    check("start de remote-test-remote-mini16-1 pelo provider", s.returncode == 0, s.stdout.decode() + s.stderr.decode())
    time.sleep(3)
    check("is-running: true", prov(["is-running", SESSION]).stdout.decode().strip() == "true")
    lr = prov(["list-running"], env_extra={"GC_SSH_HOST": HOST})
    check("list-running (só o mini16) lista a sessão", SESSION in lr.stdout.decode().split(), lr.stdout.decode() + lr.stderr.decode())
    pk = prov(["peek", SESSION, "40"]).stdout.decode()
    for t in ("bd", "gc", "gate-done"):
        check(f"dentro da sessão `{t}` é o atalho ({SHIMBIN}/{t})", f"{t}={SHIMBIN}/{t}" in pk, pk[-400:])
    check("dentro da sessão o `dolt` NÃO é o do 16 (recusado pelo atalho ou ausente)", re.search(r"^dolt=(" + re.escape(SHIMBIN) + r"/dolt)?$", pk, re.M) is not None and "dolt version " not in pk, pk[-400:])
    st = prov(["stop", SESSION], timeout=120)
    check("stop: rc 0", st.returncode == 0, st.stdout.decode() + st.stderr.decode())
    check("is-running: false depois do stop", prov(["is-running", SESSION]).stdout.decode().strip() == "false")
    s, txt = socket_state()
    check("o socket do provider no 16 ficou vazio (resposta do tmux; «não sei» reprova)", s == "vazio", f"{s}: {txt}")
    if not a.keep:
        r = rsh(f"GT_REMOTE_GIT={q(GITROOT)} {q(MBIN + '/node-remote-git.sh')} wt-rm gascity {q(run)}", timeout=120)
        check("wt-rm recolhe o worktree de teste", r.returncode == 0, r.stdout.decode() + r.stderr.decode())
    say(f"PROVA {'OK' if all(checks) else 'COM FALHA'}: {sum(checks)}/{len(checks)}")
    return 0 if all(checks) else 1


def main(argv: list) -> int:
    ap = argparse.ArgumentParser(prog="mini16-install", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("plan")
    i = sub.add_parser("install")
    i.add_argument("--apply", action="store_true")
    p = sub.add_parser("prove")
    p.add_argument("--keep", action="store_true", help="não recolhe o worktree de teste no fim")
    a = ap.parse_args(argv)
    return {"plan": cmd_plan, "install": cmd_install, "prove": cmd_prove}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
