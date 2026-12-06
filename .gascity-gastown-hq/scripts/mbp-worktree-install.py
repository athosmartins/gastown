#!/usr/bin/env python3
"""mbp-worktree-install — dá ao host `mbp` o helper de worktree e o clone que o provider exige para abrir um `wa-worker` (ga-pvnh5al).
Uso: mbp-worktree-install.py plan | apply     Doc: docs/runbooks/mbp-wa-node.md, «Por que o Pilot nunca ofereceu nada ao MBP»

POR QUE EXISTE. `gc-session-ssh gate mbp` (o veredito que o oráculo do Pilot lê) recusa o host quando o helper do worktree não está executável nele: «o host mbp não tem o helper do worktree executável … o start
dos papéis de worktree_rigs morreria no wt-add» (a checagem nasceu do 25/11, quando o Pilot dava a bead como «avisada» para um alias que nunca existiu). O MBP nunca teve esse helper (só o Hetzner e o mini 16 têm), nem
`worktree_bin`/`worktree_git` no bloco dele; o oráculo dizia «não» todo dia e o MBP ficava ocioso (medido 05/12: ocioso 10 h, offered=0 taken=0).

O QUE FAZ (`apply`; sem ele nada é conectado nem gravado). Tudo sob ~/gt-remote do MBP, nada em ~/.claude, ~/.config nem ~/.ssh:
  0. confere ANTES de tocar no MBP: o bloco `mbp` da config viva (.gc/session-ssh.json) existe, tem `ssh`/`remote_home` e `worktree_rigs`, e NÃO tem `worktree_bin`/`worktree_git` diferentes dos nossos (valor alheio = recusa, não sobrescreve);
     o MBP livre (`scripts/mbp-run.sh --check` rc 0 e presence=livre: Athos fora). Qualquer «não sei» (check que não responde, saída sem `presence=`) = não instala;
  1. envia scripts/node-remote-git.sh (o mesmo do mini 16: busca DIRETO do GitHub, sem o espelho do Hetzner; a credencial é a do git do MBP) para <home>/gt-remote/bin e CONFERE LÁ o sha256 e o modo;
  2. clona os rigs de `worktree_rigs` em <home>/gt-remote/git (clone parcial) — vale o rc do helper E a linha `pull <rig>: ok`;
  3. SÓ DEPOIS grava `worktree_bin` e `worktree_git` no bloco `mbp` da config viva (cópia de segurança antes; arquivo temporário + replace; relida na hora). Os outros hosts e chaves não são tocados;
  4. relê o veredito do provider (`gc-session-ssh gate mbp`) e o imprime: a prova de que a falha do helper saiu (o veredito pode seguir «não» por OUTRO motivo, e então diz qual).
Repetir é seguro: o que já está igual não é regravado (nenhuma cópia nova de segurança).
CÓDIGOS  0 ok · 1 falhou (config inválida, envio, clone, gravação) · 2 uso · 3 não instalei: o MBP não está livre ou não consegui saber · 4 o clone parou porque o git do MBP NÃO autentica no GitHub fora da sessão gráfica
         (Keychain travado, -25308, ou sem chave ssh): precisa de decisão do Athos sobre como o MBP recebe o código (runbook mbp-wa-node.md); a config NÃO foi gravada.
CONFIGURAÇÃO (ambiente, para o selftest): GC_CITY_PATH · GC_SSH_BIN (o ssh) · MBP_WT_CHECK (o comando do veredito de presença; padrão <cidade>/scripts/mbp-run.sh --check) · MBP_WT_GATE (o do gate do provider; padrão
  <cidade>/scripts/gc-session-ssh gate mbp) · MBP_WT_URL_<RIG> (a URL do rig; só o selftest troca, com NODE_GIT_ALLOW_FILE=1 no ambiente do MBP falso).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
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
HOST = "mbp"
TAG = "ga-pvnh5al"


def say(msg: str) -> None:
    print(msg, flush=True)


def rig_url(rig: str) -> str:
    return os.environ.get("MBP_WT_URL_" + rig.upper()) or RIG_URLS.get(rig, "")


def paths(block: dict) -> dict:
    home = str(block.get("remote_home") or "").rstrip("/")
    return {"bin": f"{home}/gt-remote/bin/node-remote-git.sh", "git": f"{home}/gt-remote/git", "bindir": f"{home}/gt-remote/bin"}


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


AUTH_MARKS = ("-25308", "could not read username", "could not read password", "permission denied (publickey)", "terminal prompts disabled", "authentication failed")


def diagnose_git_auth(text: str) -> str:
    """O texto de um clone que falhou por AUTENTICAÇÃO (e não por rede, URL ou disco), ou "". `-25308` é o erro do osxkeychain quando o git roda fora da sessão gráfica (ssh sem GUI, Keychain sem interação):
    a credencial que o Athos usa no Mac existe, mas esta sessão não consegue lê-la. Texto que não casa → "" (outra falha: segue como rc 1, nunca rotulada como autenticação por palpite)."""
    low = (text or "").lower()
    if any(m in low for m in AUTH_MARKS):
        return ("o git do MBP não autentica no GitHub nesta sessão (ssh sem interface gráfica: Keychain travado, -25308, ou sem chave ssh). Nenhum worktree de wa-worker nasce no MBP sem o clone: "
                "decisão do Athos sobre como o MBP recebe o código (espelho empurrado pelo mini, ou credencial de leitura SÓ deste repo) — ver docs/runbooks/mbp-wa-node.md")
    return ""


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
        r = rsh(target, f"{env}PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin {q(p['bin'])} bootstrap {q(rig)} {q(rig_url(rig))}", timeout=1500)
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
