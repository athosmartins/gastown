#!/usr/bin/env python3
"""mbp-worktree-install — dá ao host `mbp` o helper de worktree e o clone que o provider exige para abrir um `wa-worker` (ga-pvnh5al).
Uso: mbp-worktree-install.py plan | apply     Doc: docs/runbooks/mbp-wa-node.md, «Por que o Pilot nunca ofereceu nada ao MBP»

POR QUE EXISTE. `gc-session-ssh gate mbp` (o veredito que o oráculo do Pilot lê) recusa o host quando o helper do worktree não está executável nele: «o host mbp não tem o helper do worktree executável … o start
dos papéis de worktree_rigs morreria no wt-add» (a checagem nasceu do 25/11, quando o Pilot dava a bead como «avisada» para um alias que nunca existiu). O MBP nunca teve esse helper (só o Hetzner e o mini 16 têm), nem
`worktree_bin`/`worktree_git` no bloco dele; o oráculo dizia «não» todo dia e o MBP ficava ocioso (medido 05/12: ocioso 10 h, offered=0 taken=0).

O QUE FAZ (`apply`; sem ele nada é conectado nem gravado). Tudo sob ~/gt-remote do MBP, nada em ~/.claude, ~/.config nem ~/.ssh:
  0. confere ANTES de tocar no MBP: o bloco `mbp` da config viva (.gc/session-ssh.json) existe, tem `ssh`/`remote_home` e `worktree_rigs`, e NÃO tem `worktree_bin`/`worktree_git` diferentes dos nossos (valor alheio = recusa, não sobrescreve);
     o MBP livre (`scripts/mbp-run.sh --check` rc 0 e presence=livre: Athos fora). Qualquer «não sei» (check que não responde, saída sem `presence=`) = não instala;
  1. envia scripts/node-remote-git.sh (o mesmo do mini 16: busca DIRETO do GitHub, sem o espelho do Hetzner) para <home>/gt-remote/bin e CONFERE LÁ o sha256 e o modo;
  1b. rig com URL ssh (ga-kh8d3mi: o git do MBP não lê o Keychain fora da sessão gráfica; decisão do Athos, 06/12: «chave só de leitura no MBP»): gera NO MBP um par ed25519 em <home>/gt-remote/secrets
     (dir 0700, chave 0600, sem senha; a PRIVADA nunca sai de lá), grava lá o known_hosts com as host keys do GitHub (de `gh api meta` no mini: pinadas, nunca ssh-keyscan) e registra a PÚBLICA como
     deploy key SOMENTE LEITURA em <dono>/<repo> (`gh api`, relida: se o GitHub gravou com escrita, apaga e falha). Sem permissão de admin no gh → rc 5 com a chave e o passo a passo;
  2. clona os rigs de `worktree_rigs` em <home>/gt-remote/git (clone parcial; os de URL ssh com a chave, o known_hosts e o pushurl https) — vale o rc do helper E a linha `pull <rig>: ok`;
  3. SÓ DEPOIS grava `worktree_bin` e `worktree_git` no bloco `mbp` da config viva (cópia de segurança antes; arquivo temporário + replace; relida na hora). Os outros hosts e chaves não são tocados;
  4. relê o veredito do provider (`gc-session-ssh gate mbp`) e o imprime: a prova de que a falha do helper saiu (o veredito pode seguir «não» por OUTRO motivo, e então diz qual).
Repetir é seguro: o que já está igual não é regravado (nenhuma cópia nova de segurança).
CÓDIGOS  0 ok · 1 falhou (config inválida, envio, clone, gravação, chave) · 2 uso · 3 não instalei: o MBP não está livre ou não consegui saber · 4 o clone parou porque o git do MBP NÃO autentica no GitHub
         (Keychain travado, -25308, ou a chave de deploy não vale): ver runbook mbp-wa-node.md; a config NÃO foi gravada · 5 a chave pública NÃO foi registrada no GitHub (gh sem admin, rede, chave com escrita):
         ela é impressa com o passo a passo (GitHub > repo > Settings > Deploy keys > Add deploy key, «Allow write access» DESMARCADO); registrada, repita o apply.
CONFIGURAÇÃO (ambiente, para o selftest): GC_CITY_PATH · GC_SSH_BIN (o ssh) · MBP_WT_CHECK (o comando do veredito de presença; padrão <cidade>/scripts/mbp-run.sh --check) · MBP_WT_GATE (o do gate do provider; padrão
  <cidade>/scripts/gc-session-ssh gate mbp) · MBP_WT_URL_<RIG> (a URL do rig; só o selftest troca, com NODE_GIT_ALLOW_FILE=1 no ambiente do MBP falso) · MBP_WT_GH (o gh; padrão `gh`) ·
  MBP_WT_REMOTE_PATH (o PATH do MBP onde o helper roda; padrão /opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin).
REVOGAR a chave: GitHub > repo > Settings > Deploy keys > Delete (ou `gh api -X DELETE repos/<dono>/<repo>/keys/<id>`); o MBP perde a leitura na hora. Detalhe: docs/runbooks/mbp-wa-node.md.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)  # a cidade VIVA (config); o código pode vir de um worktree
CONFIG = os.path.join(CITY, ".gc", "session-ssh.json")
HELPER_SRC = os.path.join(HERE, "node-remote-git.sh")
SSH = os.environ.get("GC_SSH_BIN") or "ssh"
RIG_URLS = {"gascity": "https://github.com/athosmartins/gastown.git", "whatsapp_automation": "https://github.com/athosmartins/whatsapp-automation.git"}
SSH_URLS = {"whatsapp_automation": "git@github.com:athosmartins/whatsapp-automation.git"}  # o MBP LÊ por chave de deploy (ga-kh8d3mi) e EMPURRA pelo https de RIG_URLS (pushurl)
RE_SSH_URL = re.compile(r"^git@github\.com:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)\.git$")
RE_HOST_KEY = re.compile(r"^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256) [A-Za-z0-9+/=]+$")
GH = shlex.split(os.environ.get("MBP_WT_GH") or "gh")
REMOTE_PATH = os.environ.get("MBP_WT_REMOTE_PATH") or "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
HOST = "mbp"
TAG = "ga-pvnh5al"
TAG_KEY = "ga-kh8d3mi"


def say(msg: str) -> None:
    print(msg, flush=True)


def rig_url(rig: str) -> str:
    return os.environ.get("MBP_WT_URL_" + rig.upper()) or SSH_URLS.get(rig) or RIG_URLS.get(rig, "")


def paths(block: dict) -> dict:
    home = str(block.get("remote_home") or "").rstrip("/")
    return {"bin": f"{home}/gt-remote/bin/node-remote-git.sh", "git": f"{home}/gt-remote/git", "bindir": f"{home}/gt-remote/bin", "secrets": f"{home}/gt-remote/secrets"}


def load_config(path: str = CONFIG):
    """(config, motivo). vazio (arquivo ausente) → (None, motivo); falhou/ilegível (JSON torto, sem `hosts` objeto) → (None, motivo): nunca uma config «vazia» que deixaria gravar por cima."""
    try:
        with open(path, encoding="utf-8") as f:
            cfg = json.load(f)
    except OSError as exc:
        return None, f"não consegui ler {path} ({type(exc).__name__})"
    except ValueError:
        return None, f"{path} não é um JSON válido"
    if not isinstance(cfg, dict) or not isinstance(cfg.get("hosts"), dict):
        return None, f"{path} não tem `hosts` como objeto"
    return cfg, ""


def check_block(cfg: dict):
    """(bloco, caminhos, motivo, ja_igual). O bloco `mbp` tem de existir, dizer `ssh`/`remote_home`/`worktree_rigs`; worktree_bin/worktree_git já presentes e DIFERENTES dos nossos = recusa (decisão de quem pôs)."""
    block = cfg["hosts"].get(HOST)
    if not isinstance(block, dict):
        return None, None, f"a config viva não tem o bloco `{HOST}` (abrir o host é decisão do Mayor, não deste instalador)", False
    for k in ("ssh", "remote_home"):
        if not isinstance(block.get(k), str) or not block[k].strip():
            return None, None, f"o bloco `{HOST}` está sem `{k}`", False
    if not isinstance(block.get("worktree_rigs"), dict) or not block["worktree_rigs"]:
        return None, None, f"o bloco `{HOST}` está sem `worktree_rigs` (nenhum papel de worktree a servir)", False
    unknown = [r for r in set(block["worktree_rigs"].values()) if not rig_url(r)]
    if unknown:
        return None, None, f"sem URL conhecida para o(s) rig(s) {unknown}", False
    p = paths(block)
    want = {"worktree_bin": p["bin"], "worktree_git": p["git"]}
    for k, v in want.items():
        if k in block and block[k] != v:
            return None, None, f"o bloco `{HOST}` já tem {k}={block[k]!r}, diferente de {v!r}: confira à mão (não sobrescrevo)", False
    return block, p, "", all(block.get(k) == v for k, v in want.items())


def rsh(target: str, prog: str, stdin: bytes = b"", timeout: int = 120) -> subprocess.CompletedProcess:
    """Um ssh com o script na linha de comando (e dados pela entrada padrão). Sem resposta (timeout, ssh ausente) → rc 255 e o motivo em stderr: nunca um «ok» por falta de erro."""
    try:
        return subprocess.run([SSH, "-o", "BatchMode=yes", "-o", "ConnectTimeout=20", target, prog], input=stdin, capture_output=True, timeout=timeout)
    except (subprocess.TimeoutExpired, OSError) as exc:
        return subprocess.CompletedProcess([], 255, b"", f"{type(exc).__name__}".encode())


def free_verdict():
    """(livre, motivo). Só `rc 0` E `presence=livre` liberam; qualquer outra coisa — rc≠0, saída sem `presence=`, check que não roda — é «não sei», e «não sei» não instala."""
    cmd = shlex.split(os.environ.get("MBP_WT_CHECK") or f"{CITY}/scripts/mbp-run.sh --check")
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    except (subprocess.TimeoutExpired, OSError) as exc:
        return False, f"o veredito de presença não respondeu ({type(exc).__name__})"
    kv = dict(l.split("=", 1) for l in r.stdout.splitlines() if "=" in l)
    if r.returncode != 0:
        return False, f"mbp-run.sh --check saiu {r.returncode} (presence={kv.get('presence', '?')}, motivo={kv.get('presence_why', '?')})"
    if kv.get("presence") != "livre":
        return False, f"presence={kv.get('presence', 'ausente')}: o MBP não está livre"
    return True, f"livre (idle_s={kv.get('idle_s', '?')})"


def patch_config(block_paths: dict, path: str = CONFIG):
    """Grava worktree_bin/worktree_git no bloco `mbp` (cópia de segurança antes, temporário + replace, relida). (ok, mensagem). Já igual → (True, «já estava») sem cópia nova."""
    cfg, why = load_config(path)
    if cfg is None:
        return False, why
    block, p, why, igual = check_block(cfg)
    if block is None:
        return False, why
    if igual:
        return True, "o bloco já tinha worktree_bin/worktree_git (nada regravado)"
    backup = f"{path}.bak-{time.strftime('%Y%m%d-%H%M%S')}-{TAG}"
    try:
        with open(path, "rb") as f, open(backup, "xb") as b:
            b.write(f.read())
        block["worktree_bin"], block["worktree_git"] = p["bin"], p["git"]
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(cfg, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.replace(tmp, path)
    except OSError as exc:
        return False, f"não consegui gravar a config ({type(exc).__name__}: {exc}); a cópia de segurança, se saiu, é {backup}"
    cfg2, why2 = load_config(path)
    b2 = (cfg2 or {}).get("hosts", {}).get(HOST, {})
    if cfg2 is None or b2.get("worktree_bin") != p["bin"] or b2.get("worktree_git") != p["git"]:
        return False, f"gravei, mas a releitura não bateu ({why2 or 'valores diferentes'}); restaure {backup}"
    return True, f"gravado worktree_bin/worktree_git no bloco `{HOST}` (cópia: {backup})"


AUTH_MARKS = ("-25308", "could not read username", "could not read password", "permission denied (publickey)", "terminal prompts disabled", "authentication failed", "host key verification failed")


def diagnose_git_auth(text: str) -> str:
    """O texto de um clone que falhou por AUTENTICAÇÃO (e não por rede, URL ou disco), ou "". `-25308` é o erro do osxkeychain quando o git roda fora da sessão gráfica (ssh sem GUI, Keychain sem interação):
    a credencial que o Athos usa no Mac existe, mas esta sessão não consegue lê-la. Texto que não casa → "" (outra falha: segue como rc 1, nunca rotulada como autenticação por palpite)."""
    low = (text or "").lower()
    if "host key verification failed" in low:
        return ("o ssh do MBP recusou o host do GitHub: o known_hosts pinado (gt-remote/secrets/known_hosts, de `gh api meta` no dia do apply) não bate com as host keys que o GitHub serve agora (rotação). "
                "Repita o `apply`: ele refaz o known_hosts a partir de `gh api meta` (nada mais muda); não aceite a chave nova no 1º contato.")
    if any(m in low for m in AUTH_MARKS):
        return ("o git do MBP não autentica no GitHub nesta sessão (ssh sem interface gráfica: Keychain travado, -25308, ou a chave de deploy não vale). Nenhum worktree de wa-worker nasce no MBP sem o clone: "
                "a decisão do Athos é uma chave de deploy SOMENTE LEITURA deste repo (rig de URL ssh); se a URL do rig ainda é https, ou a chave foi revogada no GitHub, confira docs/runbooks/mbp-wa-node.md")
    return ""


def gh_api(*args, body: bool = True):
    """(dado, motivo). gh ausente, timeout, rc≠0 ou resposta que não é JSON → (None, motivo): «não sei» nunca vira lista vazia nem «registrada». body=False (DELETE, sem corpo) → (True, "")."""
    try:
        r = subprocess.run([*GH, "api", *args], capture_output=True, text=True, timeout=60)
    except (subprocess.TimeoutExpired, OSError) as exc:
        return None, f"gh não respondeu ({type(exc).__name__})"
    if r.returncode != 0:
        return None, f"gh api {' '.join(args)} saiu {r.returncode}: {(r.stderr or r.stdout).strip()[:200]}"
    if not body:
        return True, ""
    try:
        return json.loads(r.stdout), ""
    except ValueError:
        return None, f"gh api {' '.join(args)}: a resposta não é JSON"


def key_blob(pub: str) -> str:
    """«tipo base64» da chave pública (sem o comentário: é o que o GitHub devolve e o que se compara); forma estranha → "" (nunca compara com vazio)."""
    f = (pub or "").split()
    return " ".join(f[:2]) if len(f) >= 2 and f[0].startswith("ssh-") and f[1] else ""


def github_host_keys():
    """(texto de known_hosts, motivo): as host keys PUBLICADAS pelo GitHub (`gh api meta`, TLS autenticado) — pinadas, nunca ssh-keyscan (aprender no 1º contato é o que o StrictHostKeyChecking existe para evitar)."""
    meta, why = gh_api("meta")
    keys = [k.strip() for k in (meta.get("ssh_keys") if isinstance(meta, dict) else None) or [] if isinstance(k, str) and RE_HOST_KEY.match(k.strip())]
    if not keys:
        return None, f"não consegui as host keys do GitHub ({why or 'gh api meta veio sem ssh_keys'})"
    return "".join(f"github.com {k}\n" for k in keys), ""


MAX_KEY_PAGES = 30   # 3000 chaves de deploy: mais que isso não é um repo normal, e o apply diz que não consegue listar (em vez de adivinhar)


def list_deploy_keys(path: str):
    """(lista COMPLETA, motivo). Segue as páginas de 100 até uma página curta. Uma página que falha, que não é lista, ou o teto de páginas → (None, motivo): lista PARCIAL nunca é devolvida
    (a chave «que não apareceu» numa lista cortada levaria a registrar duplicata ou a dar a chave por ausente)."""
    out = []
    for page in range(1, MAX_KEY_PAGES + 1):
        # página lida → soma e segue até uma página com menos de 100 (a última); falhou/não veio lista → (None, motivo) e o chamador não registra nem apaga nada
        chunk, why = gh_api(f"{path}?per_page=100&page={page}")
        if not isinstance(chunk, list):
            return None, f"página {page}: {why or 'a resposta não é uma lista'}"
        out += chunk
        if len(chunk) < 100:
            return out, ""
    return None, f"mais de {MAX_KEY_PAGES * 100} chaves de deploy: não listo tudo"


def register_deploy_key(slug: str, pub: str, title: str):
    """(ok, mensagem, colar). Só «ok» com a chave LIDA DE VOLTA no GitHub como somente leitura. Já registrada e leitura → ok sem recriar; já registrada COM escrita → recusa (não escolho por quem pôs);
    gravada pelo GitHub com escrita → apaga e recusa; qualquer falha do gh → não registrada (nunca «ok» por falta de erro). `colar` = True só quando SEI que nenhuma chave nossa ficou no GitHub
    (então colar a pública à mão é o remédio); False quando ela existe ou pode existir (o remédio é conferir/apagar lá, colar de novo daria «key is already in use»)."""
    blob, path = key_blob(pub), f"repos/{slug}/keys"
    if not blob:
        return False, "a chave pública que o MBP devolveu não tem a forma «ssh-… base64»", True
    def find(keys):
        return next((k for k in keys if isinstance(k, dict) and " ".join(str(k.get("key", "")).split()[:2]) == blob), None) if isinstance(keys, list) else None
    # lista vazia → a chave não está (segue para registrar); lista que falhou ou veio parcial → nada é registrado nem apagado: não sei se está
    keys, why = list_deploy_keys(path)
    if keys is None:
        return False, f"não consegui listar as chaves de deploy de {slug}: {why}", True
    k = find(keys)
    if k is not None:
        if k.get("read_only") is True:
            return True, f"chave de deploy já registrada em {slug}, somente leitura (id {k.get('id')})", False
        return False, f"a chave já registrada em {slug} (id {k.get('id')}) NÃO é somente leitura: apague-a no GitHub (Settings > Deploy keys) e repita; não registro outra igual", False
    made, why = gh_api("-X", "POST", path, "-f", f"title={title}", "-f", f"key={blob}", "-F", "read_only=true")
    if not isinstance(made, dict):
        return False, f"não consegui registrar a chave em {slug}: {why or 'resposta inesperada'}", True
    def apaga(kid, dono):
        # apagou → o GitHub não guarda mais a chave (colar à mão serve); não apagou → ela segue lá COM escrita (conferir/apagar no GitHub)
        gone, dwhy = gh_api("-X", "DELETE", f"{path}/{kid}", body=False)
        return f"o GitHub gravou a chave de {slug} COM escrita ({dono}); " + (f"apaguei (id {kid})" if gone else f"NÃO consegui apagar (id {kid}: {dwhy}): apague à mão"), bool(gone)
    # a resposta do POST diz read_only=False → o GitHub já respondeu «com escrita»: apago pelo id dela sem depender da releitura; read_only ausente ou True → a releitura decide
    if made.get("read_only") is False and made.get("id") is not None:
        msg, gone = apaga(made.get("id"), "resposta do POST: read_only=False")
        return False, msg, gone
    # relida com a chave presente → confere read_only; lista que falhou ou sem a chave → «estado desconhecido» (não apago, não declaro registrada, não mando colar de novo)
    keys, why = list_deploy_keys(path)
    k = find(keys)
    if k is None:
        return False, f"registrei (id {made.get('id')}, o POST respondeu read_only={made.get('read_only')!r}), mas a releitura de {slug} não achou a chave ({why or 'ausente'}): o estado dela no GitHub é DESCONHECIDO; confira em Settings > Deploy keys que está somente leitura, ou apague-a", False
    if k.get("read_only") is not True:
        msg, gone = apaga(k.get("id"), f"releitura: read_only={k.get('read_only')!r}")
        return False, msg, gone
    return True, f"chave de deploy registrada em {slug}, somente leitura (id {k.get('id')})", False


def ensure_deploy_key(target: str, p: dict, rig: str, url: str):
    """(rc, env do helper). Gera a chave no MBP (se faltar), grava o known_hosts pinado lá e registra a pública no GitHub como somente leitura. rc 0 = pronta; 1 = falhou; 5 = pública NÃO registrada."""
    m = RE_SSH_URL.match(url)
    q, key, kh, push = shlex.quote, f"{p['secrets']}/deploy-{rig}", f"{p['secrets']}/known_hosts", RIG_URLS.get(rig, "")
    if not m or not push.startswith("https://github.com/"):
        say(f"NAO INSTALEI: URL ssh {url!r} ou pushurl {push!r} fora do formato do GitHub")
        return 1, ""
    r = rsh(target, f"umask 077; mkdir -p {q(p['secrets'])} && chmod 700 {q(p['secrets'])} && {{ [ -f {q(key)} ] || ssh-keygen -q -t ed25519 -N '' -C {q('gt-remote deploy key ' + rig)} -f {q(key)}; }} "
                    f"&& chmod 600 {q(key)} && [ -n \"$(find {q(key)} -maxdepth 0 -perm 600)\" ] && ssh-keygen -y -f {q(key)}")
    pub = r.stdout.decode(errors="replace").strip()
    if r.returncode != 0 or not key_blob(pub):
        say(f"NAO INSTALEI: a chave {key} no MBP não ficou pronta (rc {r.returncode}): {r.stderr.decode(errors='replace')[:200]}")
        return 1, ""
    hosts, why = github_host_keys()
    if hosts is None:
        say(f"NAO INSTALEI: {why}")
        return 1, ""
    w = rsh(target, f"umask 022; t={q(kh)}.new.$$ && cat > \"$t\" && chmod 644 \"$t\" && mv \"$t\" {q(kh)} && cat {q(kh)}", hosts.encode())
    if w.returncode != 0 or w.stdout.decode(errors="replace") != hosts:
        say(f"NAO INSTALEI: o known_hosts do MBP ({kh}) não ficou igual ao do GitHub (rc {w.returncode}): {w.stderr.decode(errors='replace')[:200]}")
        return 1, ""
    ok, msg, colar = register_deploy_key(m.group(1), pub, f"gt-remote {HOST} {rig} (somente leitura, {TAG_KEY})")
    say(msg)
    if not ok and colar:
        say(f"CHAVE NÃO REGISTRADA. Registre à mão: GitHub > {m.group(1)} > Settings > Deploy keys > Add deploy key; cole a linha abaixo e deixe «Allow write access» DESMARCADO; depois repita o apply.\n{pub}")
        return 5, ""
    if not ok:
        say(f"ESTADO DA CHAVE: ela existe ou pode existir no GitHub (veja a linha acima); NÃO cole de novo (daria «key is already in use»). Em GitHub > {m.group(1)} > Settings > Deploy keys, confira que esta pública está SOMENTE LEITURA "
            f"(ou apague-a) e repita o apply.\n{pub}")
        return 5, ""
    return 0, f"NODE_GIT_SSH_KEY={q(key)} NODE_GIT_KNOWN_HOSTS={q(kh)} NODE_GIT_PUSH_URL={q(push)} "


CLONE_STATES = ("absent", "same", "empty", "data", "error", "migrated")


def clone_state(target: str, p: dict, rig: str, url: str, mutate: bool = False):
    """(estado, origin atual). Olha o clone de `rig` NO MBP antes de gerar ou registrar qualquer chave. Estados: absent (não há clone: o bootstrap cria), same (origin já é `url`), empty (outra url, nunca buscou nada),
    data (outra url e já tem refs, last-pull-ok ou worktrees), error (não consegui ler, ou o MBP respondeu algo que não é um estado). Só `empty` migra, e só com mutate=True (troca o origin → migrated);
    `data` e `error` NUNCA são tocados: o origin de um clone que já trabalhou não se troca por palpite, e «não li» não é «vazio»."""
    q = shlex.quote
    cl = f"{p['git']}/{rig}/repo.git"
    lines = [
        f"gr={q(p['git'])}; rig={q(rig)}; url={q(url)}; cl=\"$gr/$rig/repo.git\"",
        # ausente (nem pasta nem arquivo) → absent (pasta pai ilegível cai aqui também: o bootstrap então falha ao criar, alto, sem tocar em nada); existe mas não é pasta → error (não sei o que é, não toco)
        "[ -e \"$cl\" ] || { echo STATE=absent; exit 0; }",
        "[ -d \"$cl\" ] || { echo STATE=error; exit 0; }",
        # origin lido → compara com `url`; sem origin ou git falhou → error (o bootstrap recusaria de qualquer jeito, e trocar o que não li não)
        "cur=$(git -C \"$cl\" config --get remote.origin.url) || { echo STATE=error; exit 0; }",
        "echo \"URL=$cur\"",
        "[ \"$cur\" != \"$url\" ] || { echo STATE=same; exit 0; }",
        # nenhuma ref → vazio (segue); alguma ref → data; git falhou → error (nunca lido como «sem refs»)
        "refs=$(git -C \"$cl\" for-each-ref --count=1 refs/) || { echo STATE=error; exit 0; }",
        "[ -z \"$refs\" ] || { echo STATE=data; exit 0; }",
        # last-pull-ok e wt/ ausentes → vazio; qualquer um presente → data (já buscou ou já serviu worktree, mesmo sem refs hoje)
        "{ [ ! -e \"$gr/$rig/last-pull-ok\" ] && [ ! -e \"$gr/$rig/wt\" ]; } || { echo STATE=data; exit 0; }",
    ]
    if mutate:
        # set-url deu certo → migrated; falhou → error (o origin segue como estava e o apply para com rc 1)
        lines.append("git -C \"$cl\" remote set-url origin \"$url\" && echo STATE=migrated || echo STATE=error")
    else:
        lines.append("echo STATE=empty")
    # a resposta tem de trazer UM `STATE=` conhecido e rc 0; sem isso (ssh caiu, saída estranha) → error, nunca absent/empty
    r = rsh(target, f"PATH={q(REMOTE_PATH)}; export PATH\n" + "\n".join(lines))
    out = r.stdout.decode(errors="replace").splitlines()
    states = [x[6:] for x in out if x.startswith("STATE=")]
    cur = next((x[4:] for x in out if x.startswith("URL=")), "")
    if r.returncode != 0 or len(states) != 1 or states[0] not in CLONE_STATES:
        return "error", cur
    return states[0], cur


def sha256_file(p: str) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        h.update(f.read())
    return h.hexdigest()


def cmd_plan(a) -> int:
    cfg, why = load_config()
    if cfg is None:
        say(f"plan: {why}")
        return 1
    block, p, why, igual = check_block(cfg)
    if block is None:
        say(f"plan: {why}")
        return 1
    say(f"1. enviar {HELPER_SRC} para {block['ssh']}:{p['bin']} (modo 755) e conferir o sha256 lá")
    for rig in sorted(set(block["worktree_rigs"].values())):
        if RE_SSH_URL.match(rig_url(rig)):
            say(f"1a. no MBP: se já há clone de {rig} com outra url — vazio: troco o origin para {rig_url(rig)} depois da chave; com dados ou ilegível: recuso ANTES de gerar ou registrar chave")
            say(f"1b. no MBP: gerar {p['secrets']}/deploy-{rig} (ed25519, 0600; dir 0700; a privada nunca sai de lá) e gravar {p['secrets']}/known_hosts com as host keys do GitHub (gh api meta)")
            say(f"1c. registrar a PÚBLICA como deploy key SOMENTE LEITURA em {RE_SSH_URL.match(rig_url(rig)).group(1)} (gh api; sem admin → rc 5 com o passo a passo) e reler")
        say(f"2. clonar {rig} ({rig_url(rig)}) em {p['git']} pelo helper (clone parcial)")
    say(f"3. gravar no bloco `{HOST}` de {CONFIG}: worktree_bin={p['bin']} worktree_git={p['git']}" + (" (JÁ estão lá: nada a gravar)" if igual else ""))
    say("4. reler o veredito do provider (gc-session-ssh gate mbp)")
    say("[plan] nada foi conectado nem gravado; repita com `apply` (exige o MBP livre)")
    return 0


def cmd_apply(a) -> int:
    cfg, why = load_config()
    if cfg is None:
        say(f"NAO INSTALEI: {why}")
        return 1
    block, p, why, igual = check_block(cfg)
    if block is None:
        say(f"NAO INSTALEI: {why}")
        return 1
    try:
        want_sha = sha256_file(HELPER_SRC)
    except OSError as exc:
        say(f"NAO INSTALEI: não consegui ler {HELPER_SRC} ({type(exc).__name__})")
        return 1
    livre, why = free_verdict()
    say(f"MBP: {why}")
    if not livre:
        say("NAO INSTALEI: o MBP precisa estar livre (Athos fora)")
        return 3
    target, q = block["ssh"], shlex.quote
    with open(HELPER_SRC, "rb") as f:
        r = rsh(target, f"umask 022; mkdir -p {q(p['bindir'])} && t={q(p['bin'])}.new.$$ && cat > \"$t\" && chmod 755 \"$t\" && mv \"$t\" {q(p['bin'])}", f.read())
    if r.returncode != 0:
        say(f"envio do helper saiu {r.returncode}: {r.stderr.decode(errors='replace')[:200]}")
        return 1
    v = rsh(target, f"[ -x {q(p['bin'])} ] && (shasum -a 256 {q(p['bin'])} 2>/dev/null || sha256sum {q(p['bin'])}) | cut -d' ' -f1")
    got = v.stdout.decode().strip()
    if v.returncode != 0 or got != want_sha:
        say(f"o helper no MBP NÃO confere (rc {v.returncode}, sha {got[:12] or '?'} vs {want_sha[:12]})")
        return 1
    say(f"helper instalado e conferido (sha256 {want_sha[:12]})")
    for rig in sorted(set(block["worktree_rigs"].values())):
        env = f"GT_REMOTE_GIT={q(p['git'])} " + (f"NODE_GIT_ALLOW_FILE={q(os.environ['NODE_GIT_ALLOW_FILE'])} " if os.environ.get("NODE_GIT_ALLOW_FILE") else "")
        if RE_SSH_URL.match(rig_url(rig)):
            # o clone que um apply anterior deixou (https, vazio) trava o bootstrap para sempre: olho ANTES de gerar ou registrar chave
            state, cur = clone_state(target, p, rig, rig_url(rig))
            if state in ("data", "error"):
                if state == "data":
                    say(f"NAO INSTALEI: o clone de {rig} no MBP ({p['git']}/{rig}/repo.git) tem origin {cur[:160]!r}, não {rig_url(rig)}, e já tem dados (refs, last-pull-ok ou worktrees): não troco o origin de um clone que já trabalhou. "
                        f"Nenhuma chave foi gerada nem registrada e a config NÃO foi gravada. Remédio: apague {p['git']}/{rig} no MBP (confira antes que nenhuma sessão usa um worktree dali) e repita o apply.")
                else:
                    say(f"NAO INSTALEI: não consegui ler o estado do clone de {rig} no MBP ({p['git']}/{rig}/repo.git); sem saber, não gero nem registro chave e não toco no clone. Confira o MBP à mão e repita o apply.")
                return 1
            if state == "empty":
                say(f"clone de {rig} no MBP está VAZIO (nunca buscou nada) com origin {cur[:160]!r}: troco para {rig_url(rig)} depois da chave")
            rc, extra = ensure_deploy_key(target, p, rig, rig_url(rig))
            if rc:
                say("A config NÃO foi gravada (o veredito do provider segue recusando o host, de propósito).")
                return rc
            env += extra
            if state == "empty":
                # migrated → o bootstrap abaixo vê a url igual; qualquer outra coisa → para aqui, com o origin como estava
                if clone_state(target, p, rig, rig_url(rig), mutate=True)[0] != "migrated":
                    say(f"NAO INSTALEI: não consegui trocar o origin do clone vazio de {rig} para {rig_url(rig)}; a config NÃO foi gravada.")
                    return 1
                say(f"clone de {rig}: origin trocado para {rig_url(rig)} (estava vazio)")
        r = rsh(target, f"{env}PATH={q(REMOTE_PATH)} {q(p['bin'])} bootstrap {q(rig)} {q(rig_url(rig))}", timeout=1500)
        out = r.stdout.decode(errors="replace")
        if r.returncode != 0 or f"pull {rig}: ok" not in out:
            say(f"clone de {rig} NÃO confere (rc {r.returncode}): {(out + r.stderr.decode(errors='replace'))[-240:]}")
            diag = diagnose_git_auth(out + r.stderr.decode(errors="replace"))
            if diag:
                say("CAUSA: " + diag + "\nA config NÃO foi gravada (o veredito do provider segue recusando o host, de propósito).")
                return 4
            return 1
        say(f"clone de {rig}: pull {rig}: ok")
    ok, msg = patch_config(p)
    say(msg)
    if not ok:
        return 1
    gate = shlex.split(os.environ.get("MBP_WT_GATE") or f"{CITY}/scripts/gc-session-ssh gate {HOST}")
    try:
        g = subprocess.run(gate, capture_output=True, text=True, timeout=120)
        verdict = json.loads(g.stdout.strip().splitlines()[-1]) if g.stdout.strip() else {}
    except (subprocess.TimeoutExpired, OSError, ValueError):
        verdict = {}
    say(f"veredito do provider agora: ok={verdict.get('ok')} reason={str(verdict.get('reason') or '')[:200]}" if verdict else "veredito do provider: não consegui ler (confira à mão: gc-session-ssh gate mbp)")
    return 0


def main(argv: list) -> int:
    ap = argparse.ArgumentParser(prog="mbp-worktree-install", description=__doc__.split("\n")[1])
    ap.add_argument("cmd", choices=("plan", "apply"))
    a = ap.parse_args(argv)
    return {"plan": cmd_plan, "apply": cmd_apply}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
