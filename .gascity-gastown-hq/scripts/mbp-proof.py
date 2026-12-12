#!/usr/bin/env -S python3 -I
"""mbp-proof — a prova ao vivo da fatia 2 do ga-w7qwl1 (ga-w7qwl1.1): o ambiente da sessão no MBP. Python 3.9+, só biblioteca padrão.
Modelo: hetzner-proof.py (e2e). Runbooks: gc-session-ssh.md (MBP), remote-shim.md (puxada), remote-worker-bundle.md.

## Contents
- Subcomandos
- O que a prova confere (a–g)
- O que toca no MBP e o que desfaz
- Códigos de saída
- Configuração (ambiente)

SUBCOMANDOS
  plan [--bead ID]       OFFLINE: o bloco do host `mbp`, o pedido de start e o que o provider reescreveria (dry-run do provider). Nada conecta.
  install [--apply]      leva o bundle ao MBP (/Users/athos/gt-remote/bundle), o cliente do atalho (gt-remote/shim-bin) e o spool (gt-remote/shim), e grava a
                         config do wrapper no mini (~/.gastown/remote-shim-mbp.json). Sem --apply só mostra o plano. Com --apply exige o MBP LIVRE.
  e2e [--bead ID] [--model M] [--timeout S] [--keep] [--delete-branch]   a prova (a–e) com o MBP livre; ver abaixo.

O QUE A PROVA CONFERE (os critérios do ga-w7qwl1.1; cada linha vira PASS/FAIL no log, nunca "passou" por omissão)
  (a) a sessão `remote-test-remote-mbp-1` abre pelo provider, responde ao peek (ver tela) e ao nudge, e o stop deixa o MBP limpo (nenhuma sessão e
      nenhum servidor do tmux respondendo, arquivos do lançador, processos; o ARQUIVO do socket que o tmux deixa quando a última sessão morre é inerte e não conta: o que a
      prova criou é removido no fim e o que já existia fica; depois a pasta de teste e a marca de confiança no ~/.claude.json são removidas e conferidas)
  (b) com a PAUSA do Athos ligada (o mesmo arquivo ~/gt-remote/PAUSE, com a marca desta rodada) o vigia — biblioteca de presença de verdade — rebaixa a árvore da
      sessão: nice/pri de CADA processo antes e depois, sem matar ninguém; a pausa desta rodada é desligada no fim e o rebaixamento não volta
  (c) de dentro da sessão: o passo 1 do prompt MEDE o que a ferramenta Bash resolve (`command -v` e `type -a` de bd, gc, gate-done e dolt, mais o PATH) e a saída é lida na
      transcrição do claude no MBP (a tela esconde a saída de Bash terminado): bd, gc e gate-done têm de ser o link de shim-bin, dolt recusado pelo atalho (rc 77) ou
      inalcançável, e o PATH começar no atalho sem ~/.local/bin nem ~/go/bin; sem a medição inteira a prova REPROVA. Depois `bd show` e `bd comment` de uma bead de teste
      chegam ao mini pelo atalho com lista de permissões (cliente → spool → puxador do mini → wrapper); os hooks gc do city disparam; o MBP não ganha credencial de
      bd/Dolt nem chave (varredura antes/depois). A sessão abre com o zdot LIMPO do bundle (ZDOTDIR + PATH explícito, ga-w7qwl1.1.5): o bd/dolt do usuário não entra.
  (d) um branch de teste comitado no MBP chega ao origin DIRETO do MBP (credencial que o MBP já tem; nenhuma nova) e aparece no mini; varredura: nenhum dado de lead
      (o clone é raso, sem blobs e sem checkout fora de mbp-proof/; depois do commit só o arquivo de teste e o .gitignore/.gitattributes da raiz têm blob, conferidos por NOME) nem segredo novo no MBP depois; a varredura olha também DENTRO do base64 do
      spool (stdin_b64/stdout_b64/stderr_b64 e o cmd `rs1 <base64>`), e o que não decodifica é "sem verificar", que reprova
  (e) o bundle está instalado e CONFERIDO no MBP (verify lá) e a sessão roda `claude` com o --settings do bundle até o prompt de partida
  (f) a sessão nasceu num LaunchAgent do domínio gráfico (ga-w7qwl1.1.8): com a sessão de pé, lido NO MBP — o agente está carregado em gui/<uid>, o veredito que ELE gravou é `ok` (o
      `claude auth status` com loggedIn true rodou lá dentro), o plist está em run/ e NÃO em ~/Library/LaunchAgents. O `claude auth status` pelo ssh só entra no log, como contraste.
  (g) duas sessões abertas, parar a 1ª, a 2ª vive (ga-w7qwl1.2.4): depois que a sessão da prova sai, duas sessões LEVES (`sleep`; não pedem login de API) abrem pelo provider. O tmux do
      socket nasce dentro do job do agente da 1ª; a prova lê por ssh, direto no MBP, que parar a 1ª deixa o servidor, a 2ª sessão e o agente dela de pé e o agente da 1ª ausente, e que depois
      do stop da 2ª não sobra sessão, servidor nem agente. Não chama a API (não depende de o token estar válido, e roda mesmo quando (e) reprova por "Login expired"), MAS o agente do domínio gráfico só abre QUALQUER
      sessão, até um `sleep`, com `claude auth status` = loggedIn true: com o login do MBP limpo o start é recusado (medido 30/10) e (f) e (g) ficam sem medir. Start recusado pelo provider: o log leva o texto INTEIRO da recusa, e com o login não ok ele traz o diag do agente (ga-w7qwl1.2.4.2; só metadados: HOME, CLAUDE_CONFIG_DIR, stat do arquivo de credencial, rc do cofre, binário), que diz ONDE o claude olhou e não achou login: cole o bloco na bead em vez de pedir /login às cegas. Não roda se o Athos voltou (saída 4); se ele volta, ou o veredito do gate não se lê, DEPOIS do stop da sessão da prova e antes de (g), (g) não foi medida: a prova sai 4 INTERROMPIDA, nunca PASSOU.

O QUE TOCA NO MBP (tudo sob ~/gt-remote, e só o que está aqui) E O QUE DESFAZ
  install: gt-remote/bundle (o OUT do builder com --session-path, zdot/ incluído, igual ao que o verify confere), gt-remote/shim-bin (cliente do atalho; links bd, gc,
           gate-done e dolt, este recusado), gt-remote/shim (spool 0700),
           gt-remote/bin/remote-bundle-build.py. Nada em ~/.claude, ~/.config nem ~/.ssh.
  e2e:     gt-remote/proof/<rodada> (clone raso, sem blobs; apagado no fim), zdot/.zcompdump* do bundle SE o zsh da sessão o gravou nesta rodada (cache de completion, artefato de runtime: só o que não existia antes,
           arquivo comum; dito no relatório; qualquer outro arquivo novo no bundle reprova a varredura final), uma entrada em ~/.claude.json (projects[<pasta>], a mesma que o claude gravaria ao aceitar
           a confiança; REMOVIDA no fim), gt-remote/PAUSE (só a desta rodada; só removida se a primeira linha ainda for a marca dela), gt-remote/bundle/run (apagada se
           não existia), as sessões leves de (g) (remote-test-remote-mbp-91 e -92, com os agentes delas, só entre o start e o stop). O branch worker/<rodada> no origin FICA (apagá-lo é decisão: --delete-branch).
  run/*.stop: o provider deixa `<nome>.stop` em run/ depois de TODO stop (ga-0k82lw; o start seguinte do nome o apaga, o stop poda as de > 24 h) e o `verify` do bundle conta qualquer arquivo de run/
           como "sobra". Por isso a prova tira as marcas de sessão de TESTE (padrão exato remote-test-remote-mbp-<n>.stop) ANTES das pré-condições (e o install --apply, antes da troca do bundle), tolera a marca logo depois do stop e a remove na
           limpeza; qualquer outro arquivo de run/ continua sendo acusado.

CÓDIGOS  0 tudo passou · 1 alguma prova reprovou, ou recusei instalar (config do wrapper alheia/ilegível, builder ou verify falhou) · 2 uso · 3 não consegui começar (pré-condição: MBP não livre, tmux aberto ou sem resposta) · 4 interrompida: o Athos voltou ao MBP, o veredito do gate não se lê, ou pediram para parar com SIGTERM/Ctrl-C (nada mais foi medido, nem as sessões leves de (g); a sessão é parada)
CONFIGURAÇÃO (ambiente)  MBP_PROOF_SSH (athos@athoss-macbook-pro, o nome do Tailscale; sem a variável, `e2e` e `install --apply` — só quem conecta — perguntam ao mbp-host.sh, que troca pela LAN .local só se ela responder e o Tailscale não; `plan` e `install` sem --apply não sondam a rede e mostram o nome do Tailscale) · MBP_PROOF_HOME (/Users/athos: o home no MBP) · MBP_PROOF_SESSION (remote-test-remote-mbp-1) ·
  MBP_PROOF_POLL (10: segundos entre olhadas) · MBP_PROOF_WATCH_CYCLE (5: o watch_s do provider) · MBP_PROOF_SHIM_WAIT (60: quanto esperar o atalho) · GC_SSH_BIN (o ssh, como no provider) · GC_CITY_PATH · só o selftest troca: MBP_PROOF_PROV, MBP_PROOF_PUMP,
  MBP_PROOF_PATHX, MBP_PROOF_SHIM_CLIENT, MBP_PROOF_BUILDER, MBP_PROOF_SESSION_PATH (o PATH explícito da sessão), MBP_PROOF_CLAUDE (o caminho absoluto do claude no MBP), MBP_PROOF_POOL_FILE (o arquivo da conta atual do pool, claude_account do bloco do host)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)  # a cidade VIVA (bead, estado); o código pode vir de um worktree
MHOME = os.environ.get("MBP_PROOF_HOME", "/Users/athos").rstrip("/")
TS_TARGET = "athos@athoss-macbook-pro"  # o nome do Tailscale (a rota .local cai com a tela do MBP travada; ga-bmmxka)


def default_ssh_target() -> str:
    """Host do MBP quando MBP_PROOF_SSH não está definida: o que `mbp-host.sh` imprime (Tailscale, ou a LAN só se ela respondeu e o Tailscale não).
    vazio → MBP_PROOF_SSH ausente: pergunta ao helper; falhou/ilegível (sem bash, rc≠0, saída que não é user@host, demora) → o nome do Tailscale."""
    try:
        p = subprocess.run(["bash", os.path.join(HERE, "mbp-host.sh")], capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return TS_TARGET
    out = p.stdout.strip()
    return out if p.returncode == 0 and re.fullmatch(r"[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+", out) else TS_TARGET


# Importar não conecta: sem MBP_PROOF_SSH o alvo COMEÇA no Tailscale, e só `resolve_ssh_target()` (chamada por main() nos comandos de `needs_host`) pergunta ao
# mbp-host.sh. É o que mantém `plan` e `install` sem --apply "sem conectar", como o runbook e a saída do próprio plan dizem.
SSH_TARGET = os.environ.get("MBP_PROOF_SSH") or TS_TARGET


def resolve_ssh_target() -> str:
    """Troca SSH_TARGET pelo veredito do mbp-host.sh quando MBP_PROOF_SSH não está definida (vazia vale como ausente); definida: vale como está e NUNCA é sondada.
    Sonda a rede, então só roda para quem vai conectar (`needs_host`)."""
    global SSH_TARGET
    if not os.environ.get("MBP_PROOF_SSH"):
        SSH_TARGET = default_ssh_target()
    return SSH_TARGET


SESSION = os.environ.get("MBP_PROOF_SESSION", "remote-test-remote-mbp-1")
POLL = float(os.environ.get("MBP_PROOF_POLL", "10"))
SHIM_WAIT = float(os.environ.get("MBP_PROOF_SHIM_WAIT", "60"))
WATCH_CYCLE = float(os.environ.get("MBP_PROOF_WATCH_CYCLE", "5"))  # watch_s do provider: de quanto em quanto o vigia olha a presença
PROV = os.environ.get("MBP_PROOF_PROV") or os.path.join(HERE, "gc-session-ssh")
PUMP = os.environ.get("MBP_PROOF_PUMP") or os.path.join(HERE, "remote-shim-pump.py")
BUILDER = os.environ.get("MBP_PROOF_BUILDER") or os.path.join(HERE, "remote-bundle-build.py")  # (só o selftest troca estes três)
SHIM_CLIENT = os.environ.get("MBP_PROOF_SHIM_CLIENT") or os.path.join(HERE, "remote-shim.py")
SSH_BIN = os.environ.get("GC_SSH_BIN") or "ssh"
MINI_HOME = os.path.realpath(os.path.expanduser("~"))
POOL_FILE = os.environ.get("MBP_PROOF_POOL_FILE") or os.path.join(MINI_HOME, "shared", "data", "claude_pool_current_account.json")  # a conta atual do pool (o mesmo arquivo do hetzner no session-ssh.json); só o selftest troca

MGT = MHOME + "/gt-remote"
BUNDLE, SHIMBIN, SPOOL, PROOFS, MBIN = MGT + "/bundle", MGT + "/shim-bin", MGT + "/shim", MGT + "/proof", MGT + "/bin"
PAUSE = MGT + "/PAUSE"
HOST = "mbp"
SOCKET = "gc-remote"
PATHX = os.environ["MBP_PROOF_PATHX"].split(":") if os.environ.get("MBP_PROOF_PATHX") else [SHIMBIN, "/opt/homebrew/bin", MHOME + "/.local/bin"]  # o atalho PRIMEIRO; o resto é o que o provider já usa
# PATH da SESSÃO (ga-w7qwl1.1.5): o do provider acima serve ao ssh/tmux; o claude roda só com ESTE (o atalho, depois as pastas fixas do sistema; nada de ~/.local/bin nem ~/go/bin).
# A MESMA lista vai ao builder (--session-path) e ao provider (session_env.path): o lançador recusa o zdot do bundle que não a tenha.
SESSION_PATH = os.environ["MBP_PROOF_SESSION_PATH"].split(":") if os.environ.get("MBP_PROOF_SESSION_PATH") else [SHIMBIN, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
CLAUDE_BIN = os.environ.get("MBP_PROOF_CLAUDE") or MHOME + "/.local/bin/claude"  # com PATH explícito o `claude` do comando vira este caminho absoluto (pré-condição abaixo confere que existe)
TOOLS = ("bd", "gc", "gate-done")  # os que a sessão tem de resolver para o atalho; `dolt` tem de ser recusado por ele (ou nem existir)
WRAPPER_CFG = os.path.join(MINI_HOME, ".gastown", "remote-shim-mbp.json")
SESSION_RE = re.compile(r"remote-test-remote-mbp-[0-9]{1,3}")
# A marca que o provider deixa em run/ quando uma sessão de TESTE para (ga-0k82lw: o stop grava `<nome>.stop`, o start seguinte do mesmo nome a apaga com `rm -f`, o stop poda as de > 24 h): não é
# resíduo de sessão nem de lançador, é contrato do provider. A prova a tolera onde olha run/ e a REMOVE ao limpar (só estas, só de nome de teste: nunca outro arquivo de run/).
STOP_RX = r"remote-test-remote-mbp-[0-9]{1,3}\.stop"
STOP_RE = re.compile(STOP_RX)
# O clone de teste é esparso (--filter=blob:none + sparse /mbp-proof/), mas o `git add` lê o .gitignore e o .gitattributes da RAIZ do índice e os busca no remoto promisor (medido 05/11, rodada viva 5 e
# reprodução no mini: 0 blobs até o add, 3 depois). São os únicos blobs de fora do arquivo de teste que o clone pode ter; qualquer outro, ou um blob que não se sabe de que arquivo é, é dado.
CLONE_ROOT_BLOBS = (".gitignore", ".gitattributes")
# O cache de completion que o zsh da sessão grava no ZDOTDIR (bundle/zdot): artefato de runtime, não configuração (medido 05/11: zdot/.zcompdump de 49 KB depois de uma rodada; os .zshenv/.zprofile/.zshrc do
# bundle só fixam o PATH, e QUEM chama o compinit não foi medido). O `verify` do builder segue estrito de propósito (o zsh CARREGA esse arquivo, então ele não entra numa allowlist do builder, compartilhado
# com o Hetzner): quem o tira do bundle é a limpeza desta prova.
ZCOMP_RX = r"\.zcompdump[-.A-Za-z0-9_]*"
def judge_blobs(blobs, run: str) -> tuple:
    """(ok, detalhe) para os blobs do clone depois do commit: cada um tem de ser NOMEADO (o caminho na árvore do HEAD) e um dos permitidos — o arquivo de teste desta rodada e o .gitignore/.gitattributes da
    raiz. `blobs` é [{"oid", "paths"}] ou None (o git falhou: "não sei" não é "só o do teste"). Um blob sem nome na árvore reprova; um com nome fora da lista reprova (contar blobs deixaria passar
    1 blob de dado no lugar do arquivo de teste). Conteúdo igual ao de um arquivo permitido tem o mesmo oid, então o oid vale se QUALQUER nome dele for permitido: são os mesmos bytes."""
    if not isinstance(blobs, list) or not all(isinstance(b, dict) and isinstance(b.get("oid"), str) and isinstance(b.get("paths"), list) for b in blobs):
        return False, "não consegui listar os blobs do clone com o nome (git cat-file/ls-tree falhou)"
    allowed = {f"mbp-proof/{run}.txt", *CLONE_ROOT_BLOBS}
    rows, bad = [], []
    for b in sorted(blobs, key=lambda b: b["oid"]):
        paths = sorted(str(p) for p in b["paths"])
        rows.append(f"{b['oid'][:12]}={'|'.join(paths) or '?'}")
        if not paths:
            bad.append(f"{b['oid'][:12]} sem nome na árvore do HEAD")
        elif not allowed.intersection(paths):
            bad.append(f"{b['oid'][:12]} é {'|'.join(paths)}")
    return not bad, f"{len(blobs)} blob(s): {', '.join(rows) or 'nenhum'}" + (f" · NÃO permitidos: {'; '.join(bad)}" if bad else "")
def pre_zcomp(pre: dict):
    """Os nomes de cache do zsh que o bundle JÁ tinha no snapshot de antes (relativos ao bundle), ou None se não sei (bundle ausente, ilegível ou a varredura truncou): sem saber o que havia, a limpeza
    não apaga nada, e a varredura final reprova o que sobrou (visível, não calado)."""
    b = (pre.get("roots") or {}).get("bundle") if isinstance(pre, dict) else None
    if not isinstance(b, dict) or b.get("truncated") or not isinstance(b.get("files"), dict):
        return None
    return sorted(k for k in b["files"] if re.fullmatch("zdot/" + ZCOMP_RX, k))
AGENT_PFX = "com.gascity.remote-session."  # o prefixo FIXO dos labels do agente do domínio gráfico (scripts/gc-session-ssh, AGENT_PFX); label = prefixo + nome da sessão
MULTI = ("remote-test-remote-mbp-91", "remote-test-remote-mbp-92")  # as duas sessões LEVES de (g), fora do nome da sessão da prova (a 1ª, a que roda o claude) e dentro do SESSION_RE e do teto (cap 2)
BEAD_RE = re.compile(r"[a-z]{2,8}-[a-z0-9]{2,16}(\.[0-9]{1,4}){0,8}")
MARK, NMARK = "E2E-42-OK", "NUDGE-25-OK"  # o prompt só traz `$((6*7))`/`$((5*5))`: ver o número na tela quer dizer que o comando RODOU, não que o texto foi ecoado
DIALOGS = ("trust this folder", "Yes, I trust", "Bypass Permissions", "Enter to confirm", "Choose the text style", "Security notes", "Do you want to proceed",
           "Please run /login", "Not logged in", "Invalid API key")
SECRET_RX = [r"ghp_[A-Za-z0-9]{30,}", r"gho_[A-Za-z0-9]{30,}", r"github_pat_[A-Za-z0-9_]{30,}", r"sk-ant-[A-Za-z0-9_-]{20,}", r"AKIA[0-9A-Z]{16}",
             r"-----BEGIN [A-Z ]*PRIVATE KEY-----", r"xox[baprs]-[A-Za-z0-9-]{10,}", r"://[^/\s:@]+:[^/\s@]{3,}@"]
# o padrão genérico "chave": "valor" fica à parte: o manifest.json que o builder grava tem o campo `"token"` com o NOME do comando do hook (não é segredo) e este padrão o pega
SECRET_KV = r"\"(?:password|passwd|secret|token|api_?key)\"\s*:\s*\"[^\"]{8,}\""
SECRET_RX.append(SECRET_KV)
REFUSAL_MAX = 4000  # o diag do agente tem ~12 linhas curtas; o que passa disto é lixo e é cortado, dizendo quanto


def redact(text: str) -> str:
    """Segunda camada (a primeira é o agente só escrever metadados): o que casa com os padrões de segredo da prova nunca vai ao log."""
    for rx in SECRET_RX:
        text = re.sub(rx, "<REDIGIDO>", text)
    return text
FORBIDDEN = [r"\.beads", r"\.dolt", r".*\.sqlite3?", r".*\.db", r".*\.csv", r".*\.xlsx?", r".*\.parquet", r"\.env(\..*)?", r"id_(?:rsa|ed25519|ecdsa|dsa)(?:\.pub)?",
             r".*\.pem", r".*\.p12", r".*\.pfx", r"credentials(?:\.json)?"]

PROMPT = """This is a minimal end-to-end check of a worker running on a laptop. Do exactly the steps below, one Bash call each, in order. Do not ask questions, \
do not edit any other file. If a step fails, still run the remaining steps, then finish with: FAILED step <n>.
1. (a measurement: copy this command exactly) {measure}
2. bd show {bead} --json
3. bd comment {bead} "{name}: sessao remota no MBP {run} leu esta bead"
4. mkdir -p mbp-proof && echo "mbp-proof {run}" > mbp-proof/{run}.txt && git add mbp-proof/{run}.txt && git commit -m "chore(mbp-proof): {run} (sem dado, descartavel)"
5. git push origin HEAD:refs/heads/worker/{run}
6. echo E2E-$((6*7))-OK
When all steps are done, reply with the output of step 6 and nothing else (the terminal hides the output of finished Bash calls; only your reply stays on screen).
"""
NUDGE = "Run exactly this one Bash command, then reply with its output and nothing else: echo NUDGE-$((5*5))-OK"


def measure_cmd(run: str) -> str:
    """O passo 1 do prompt: DENTRO da sessão, o que cada ferramenta resolve de verdade (zsh do Bash tool: `command -v` e `type -a` enxergam função, alias e PATH) e se o `dolt` é
    recusado. A saída é lida na transcrição do claude no MBP (a tela esconde a saída de Bash terminado); os marcadores MEAS/MEASEND provam que a saída está inteira."""
    return (f"echo MEAS-{run}; for t in bd gc gate-done dolt; do echo \"CMDV $t $(command -v $t)\"; done; type -a bd gc gate-done dolt | sed 's/^/TYPEA /'; "
            f"dolt --version >/dev/null 2>&1; echo \"DOLTRC $?\"; echo \"PATHV $PATH\"; echo MEASEND-{run}")


def resolution_verdict(out, run: str, shimbin: str, home: str) -> tuple:
    """(ok, detalhe). `out`: a saída do passo 1 como a ferramenta Bash a devolveu ao claude, ou None (sem medição). Só diz "resolve para o atalho" com a medição INTEIRA e
    legível: sem ela, sem um marcador, sem uma linha de ferramenta ou com número ilegível é reprovação ("sem medição"), nunca "ok". bd, gc e gate-done: `command -v` e a primeira
    linha de `type -a` são o link de shim-bin (função/alias/outro PATH reprovam). dolt: link recusado (rc 77) ou inalcançável (nada em `command -v`, rc 127); qualquer outro rc =
    há um dolt de verdade na sessão. PATH: o atalho em primeiro e nem ~/.local/bin nem ~/go/bin entre as pastas."""
    if not isinstance(out, str):
        return False, "sem medição (a saída do passo 1 não foi lida)"
    lines = out.split("\n")
    try:
        body = lines[lines.index(f"MEAS-{run}") + 1:lines.index(f"MEASEND-{run}")]
    except ValueError:
        return False, "sem medição (falta o marcador de início ou de fim: saída cortada ou comando alterado)"
    cmdv, typea, rc, pathv = {}, {}, None, None
    for l in body:
        w = l.split(None, 2)
        if w[:1] == ["CMDV"] and len(w) >= 2 and w[1] not in cmdv:
            cmdv[w[1]] = w[2].strip() if len(w) > 2 else ""
        elif w[:1] == ["TYPEA"] and len(w) >= 2:
            typea.setdefault(w[1], l.split(None, 1)[1].strip())  # só a PRIMEIRA linha de cada ferramenta: é a que roda
        elif w[:1] == ["DOLTRC"] and len(w) == 2 and w[1].isdigit():
            rc = int(w[1])
        elif l.startswith("PATHV "):
            pathv = l[6:]
    want = set(TOOLS) | {"dolt"}
    if set(cmdv) != want or rc is None or pathv is None:
        return False, f"sem medição (faltam linhas: command -v de {sorted(want - set(cmdv))}, DOLTRC {rc}, PATHV {pathv is not None})"
    bad = [f"{t} resolve para {cmdv[t] or '(nada)'!r}, type -a: {typea.get(t, '(nada)')!r}" for t in TOOLS
           if cmdv[t] != f"{shimbin}/{t}" or typea.get(t) != f"{t} is {shimbin}/{t}"]
    refused = cmdv["dolt"] == f"{shimbin}/dolt" and typea.get("dolt") == f"dolt is {shimbin}/dolt" and rc == 77
    if not (refused or (cmdv["dolt"] == "" and rc == 127)):
        bad.append(f"dolt alcançável: command -v {cmdv['dolt']!r}, type -a {typea.get('dolt')!r}, rc {rc} (esperado link recusado rc 77, ou nada e rc 127)")
    dirs = pathv.split(":")
    if dirs[0] != shimbin or {home + "/.local/bin", home + "/go/bin"} & set(dirs):
        bad.append(f"PATH da ferramenta Bash: {pathv[:200]!r} (atalho primeiro, sem ~/.local/bin nem ~/go/bin)")
    return not bad, "; ".join(bad) or f"bd, gc e gate-done → {shimbin}; dolt {'recusado pelo atalho (rc 77)' if refused else 'inalcançável'}; PATH {pathv[:240]}"


def host_block() -> dict:
    """O bloco `mbp` de session-ssh.json que a prova usa (a config VIVA só tem o servidor; a do MBP é decisão da fatia 3 e das janelas do engine).
    `gui_agent: true` (ga-w7qwl1.2.4): host que dorme EXIGE (ga-w7qwl1.1.8): sem ele o provider recusa o start (o tmux nasceria no ssh e o claude, deslogado).
    `claude_account` (ga-w7qwl1.2.4.3): a sessão recebe a conta do pool pela chave do cofre (claude-oauth-token-<e-mail>, a do hetzner), não pelo Keychain do domínio gráfico — lá o
    item 'Claude Code-credentials' sombreia o arquivo e `claude auth status` diz loggedIn false. Só o arquivo da conta atual; o `secret` fica no padrão do provider."""
    return {"ssh": SSH_TARGET, "cap": 2, "remote_root": BUNDLE, "remote_home": MHOME, "mini_home": MINI_HOME, "path_extra": PATHX,
            "presence_gate": True, "sleeps": True, "gui_agent": True, "claude_account": {"current_file": POOL_FILE}, "session_env": {"path": SESSION_PATH, "claude": CLAUDE_BIN},
            "shim": {"spool_dir": SPOOL, "wrapper_config": WRAPPER_CFG, "idle_exit_s": 90, "poll_s": 2}}


# A identidade que o wrapper do mini aceita para o MBP (ga-gkm3hbn): a sessão de TESTE da prova (`remote-test-remote-mbp-<1-3 dígitos>`) e a sessão REAL do pool, o template
# `wa-worker-remote-mbp` (e `wa-worker-remote-mbp-<1-3 dígitos | 3-12 alnum>`) — a mesma forma do IDENTITY_PATTERN do Hetzner (gc-session-ssh.md), com o papel e o sufixo -mbp do MBP.
# O wrapper confere GC_ALIAS, GC_AGENT, GC_SESSION_NAME e GC_TEMPLATE contra ele (remote-shim-wrapper.py decide()): confere cada um que vier no ambiente e exige GC_ALIAS ou GC_AGENT;
# um que não vier não é conferido (o selftest manda os quatro, cada um casando). Fora o Hetzner, esta forma NÃO tem a alternativa adhoc-<10> nem remote-e2e-1 para o wa-worker: sessão avulsa de construtor não vai ao MBP. Nada de dog/ps-worker aqui: o
# MBP recebia só wa-worker (escopo do ga-gkm3hbn, decisão do Mayor em 23/11) e outro papel é decisão e bead próprias. ga-2wsr0pn (pedido do Athos, 07/12) é essa bead para o REVISOR do gate: o template `gate-reviewer-remote-mbp` e a sessão de pool
# `gate-reviewer-remote-mbp-adhoc-<10>` (assim o motor nomeia o pool de mais de 1, alias = nome: medido no revisor do Hetzner em 06/12, ga-m7swpln; NÃO visto no MBP); nenhuma outra cauda (numerada, gawisp) e nenhum outro host.
_REVIEWER_ALT = "|gate-reviewer-remote-mbp(-adhoc-[A-Za-z0-9]{10})?"
# Prazos em CADEIA (ga-phpp1n9): wrapper (no mini) < cliente do atalho (no MBP) < limite do puxador (timeout_s do wrapper + 120, lido por remote-shim-pump.py a cada pedido). O wrapper corta o gate-done com SIGKILL em WRAPPER_TIMEOUT_S; o gate-done do WA leva
# 128-298 s (mediana ~240 no log do MBP; 3 das 20 últimas execuções passaram dos 300 s e morreram). Subir só um elo não adianta: o cliente com 330 s desiste (rc 125, "pode ter rodado") antes de o wrapper de 900 s cortar. O gate-done-remote.py lê o prazo do wrapper (REMOTE_SHIM_TIMEOUT_S).
# mini16-install.py tem os mesmos dois números (um teste do gate-done-remote.selftest.sh confere que os dois instaladores concordam).
WRAPPER_TIMEOUT_S = 900
CLIENT_TIMEOUT_S = 960
MBP_IDENTITY_PATTERN = "^(remote-test-remote-mbp-[0-9]{1,3}" + _REVIEWER_ALT + "|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$"


def previous_wrapper_configs() -> list:
    """As configs do wrapper que ESTA ferramenta já gravou antes (ga-gkm3hbn, gate round 1): o install só troca o arquivo vivo quando ele é, byte a byte, uma delas — a única forma de
    o `install --apply` do passo C do ga-w7qwl1.2.5 subir o padrão novo no mini sem edição à mão. Qualquer outro conteúdo (de outra ferramenta, editado à mão) continua recusado.
    Hoje: a de antes do ga-gkm3hbn, só com a sessão de teste da prova (`^remote-test-remote-mbp-[0-9]{1,3}$`); a de antes do ga-2wsr0pn, a de agora SEM o trecho do revisor do gate (a sessão de teste e o wa-worker); e a de antes do
    ga-csppynh, o padrão de agora com `gate_done_bin` NULO (ga-spqqd8j: sem ela o `install --apply` recusava a config viva do mini, que é exatamente esta, e o gate_done_bin só se ligava com edição à mão). As duas últimas são derivadas do
    padrão atual, para o texto do trecho novo viver num lugar só. Essas três têm `gate_done_bin` nulo: nenhuma gravou o gate-done-remote.py. A QUARTA (ga-phpp1n9) é a de agora SEM `timeout_s` (gate_done_bin ligado, prazo padrão de 300 s):
    a que estava viva no mini até o prazo subir para WRAPPER_TIMEOUT_S."""
    base = [{"city": CITY, "identity_pattern": pat, "nudge_pattern": "gastown\\.(mayor|deacon)", "gate_done_bin": None,
             "log": os.path.join(MINI_HOME, ".gastown", "logs", "remote-shim-mbp.log")}
            for pat in ("^remote-test-remote-mbp-[0-9]{1,3}$", MBP_IDENTITY_PATTERN.replace(_REVIEWER_ALT, ""), MBP_IDENTITY_PATTERN)]
    return base + [{k: v for k, v in wrapper_config().items() if k != "timeout_s"}]


def wrapper_config_text(cfg: dict) -> str:
    return json.dumps(cfg, indent=1) + "\n"


def wrapper_config() -> dict:
    """A config do wrapper no MINI para o MBP: a sessão de teste da prova, a sessão real do wa-worker e a do revisor do gate (MBP_IDENTITY_PATTERN). `gate_done_bin` é o gate-done-remote.py (ga-csppynh,
    a opção b2 da ga-gkm3hbn): o MBP empurra direto ao origin e o gate-done-remote busca no origin, para o espelho, os refs da sessão -remote-mbp- antes de ler."""
    return {"city": CITY, "identity_pattern": MBP_IDENTITY_PATTERN, "nudge_pattern": "gastown\\.(mayor|deacon)", "gate_done_bin": os.path.join(CITY, "scripts", "gate-done-remote.py"),
            "log": os.path.join(MINI_HOME, ".gastown", "logs", "remote-shim-mbp.log"), "timeout_s": WRAPPER_TIMEOUT_S}


def client_config() -> dict:
    return {"transport": "spool", "spool_dir": SPOOL, "timeout_s": CLIENT_TIMEOUT_S}


def start_request(bead: str, model: str, run: str, workdir: str) -> dict:
    """O pedido que o engine mandaria ao provider: a ORDEM dos --settings é a do pool (só o último vale), o lançador de pool do mini vira `claude` no provider."""
    cmd = (f"{CITY}/packs/town-deltas/assets/scripts/claude-ctxcap-ab.sh --settings '{{\"remoteControlAtStartup\":false}}' --model {model} "
           f"--strict-mcp-config --dangerously-skip-permissions --settings {CITY}/.gc/settings.json")
    # --dangerously-skip-permissions: é o que o pool manda ao provider, e a prova existe para exercitar ESSE lançamento. No MBP isso deixa a sessão rodar qualquer comando
    # como o Athos; o que limita é o que está em gc-session-ssh.md (MBP, ponto 10). Uma lista de permissões para sessões reais é decisão da fatia 3, não desta.
    env = {k: SESSION for k in ("GC_ALIAS", "GC_AGENT", "GC_SESSION_NAME", "GC_TEMPLATE")}
    env.update(GC_SESSION_ORIGIN="ephemeral", GC_CITY=CITY, GC_CITY_PATH=CITY, LANG="en_US.UTF-8", TERM="xterm-256color")
    return {"command": cmd, "work_dir": workdir, "env": env, "prompt_flag": "",
            "prompt_suffix": shlex.quote(PROMPT.format(bead=bead, name=SESSION, run=run, measure=measure_cmd(run)))}


def light_request(name: str, workdir: str) -> dict:
    """Pedido de start de uma sessão LEVE de (g): só um `sleep` (nada de claude nem de login de API). Serve para provar o que o tmux e o agente do domínio gráfico fazem com
    duas sessões abertas sem pesar no MBP; o provider a trata como qualquer sessão de teste (mesmo agente, mesmo socket, mesmo teto)."""
    env = {k: name for k in ("GC_ALIAS", "GC_AGENT", "GC_SESSION_NAME", "GC_TEMPLATE")}
    env.update(GC_SESSION_ORIGIN="ephemeral", GC_CITY=CITY, GC_CITY_PATH=CITY, LANG="en_US.UTF-8", TERM="xterm-256color")
    return {"command": "sleep 600", "work_dir": workdir, "env": env, "prompt_flag": "", "prompt_suffix": ""}


def tmux_names(t) -> object:
    """Os nomes de sessão do servidor do tmux a partir do {rc, out, err} do `list-sessions`: o conjunto (vazio quando o texto de "sem servidor"/"sem socket" diz que não há servidor)
    ou None = NÃO SEI (rc ausente, erro de versão, permissão, timeout). Nunca devolve o conjunto vazio por falha: quem compara trata None como reprovação."""
    if not isinstance(t, dict) or not isinstance(t.get("rc"), int) or not isinstance(t.get("out"), str):
        return None
    if t["rc"] == 0:
        return {l for l in t["out"].split("\n") if l.strip()}
    err = str(t.get("err"))
    if "no server running" in err or ("error connecting to" in err and "(No such file or directory)" in err):
        return set()
    return None


def new_run() -> str:
    return "mbp-" + time.strftime("%Y%m%d-%H%M%S", time.gmtime())


def family(rows: list, root: int) -> set:
    """`root` e todos os seus descendentes nas linhas dadas (ppid → pid)."""
    kids = {root}
    changed = True
    while changed:
        changed = False
        for r in rows:
            if r["ppid"] in kids and r["pid"] not in kids:
                kids.add(r["pid"])
                changed = True
    return kids


def judge_tree(before: list, after: list, watcher: int) -> tuple:
    """(ok, linhas, detalhe). `before`/`after`: [{pid, ppid, ni, pri, comm}]. Vale o que existe nos DOIS instantes e não é o vigia nem filho dele (o `sleep` do ciclo).
    Processo com folga (nice < 19 antes) tem de terminar em nice >= 19; processo que já estava em 19 ou mais (sem folga: não há como rebaixar mais) só não pode ter subido de
    prioridade. OK só se ao menos um processo comparável tinha folga (senão nada prova o vigia) e nenhum falhou; processo que sumiu não conta contra nem a favor aqui (o
    chamador confere à parte que nada da sessão sumiu). Sem o vigia identificado (watcher 0) não há o que julgar."""
    if not watcher:
        return False, [], "o vigia não foi identificado na árvore da sessão"
    kids = family(before + after, watcher)
    b = {r["pid"]: r for r in before if r["pid"] not in kids}
    a = {r["pid"]: r for r in after if r["pid"] not in kids}
    rows, bad, room = [], [], 0
    for pid in sorted(set(b) & set(a)):
        x, y = b[pid], a[pid]
        rows.append((pid, x["comm"], x["ni"], y["ni"], x["pri"], y["pri"]))
        room += x["ni"] < 19
        if (x["ni"] < 19 and y["ni"] < 19) or y["ni"] < x["ni"]:
            bad.append(pid)
    if not rows:
        return False, rows, "nenhum processo da sessão existe antes e depois (nada a comparar)"
    if not room:
        return False, rows, "nenhum processo comparável tinha folga (todos já em nice >= 19 antes da pausa): o rebaixamento não se prova"
    return not bad, rows, ("sem rebaixar (ou prioridade devolvida): " + ", ".join(map(str, bad))) if bad else ""


def sha256_file(path: str) -> str:
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


# ---------------------------------------------------------------- programas que rodam NO MBP (python3 -I -, JSON em argv[1], uma linha JSON na saída)
SNAP = r'''
import hashlib, json, os, subprocess, sys
C = json.loads(sys.argv[1])
home = C["home"]
def st(p):
    try:
        s = os.lstat(p)
    except FileNotFoundError:
        return None
    except OSError as e:
        return "erro:" + str(e.strerror)
    return [s.st_size, int(s.st_mtime), oct(s.st_mode & 0o7777)]
def walk(root, cap=4000):
    if not os.path.lexists(root):
        return None
    rows, trunc = {}, False
    for d, dirs, names in os.walk(root, followlinks=False, onerror=lambda e: sys.exit("não consegui listar " + str(e.filename))):  # pasta que não deu para listar ESTOURA (o chamador reprova), não vira "vazia"
        for x in dirs:
            rows[os.path.relpath(os.path.join(d, x), root) + "/"] = "link" if os.path.islink(os.path.join(d, x)) else "dir"
        for n in sorted(names):
            p = os.path.join(d, n)
            if len(rows) >= cap:
                trunc = True
                break
            try:
                if os.path.islink(p):
                    rows[os.path.relpath(p, root)] = "link"
                else:
                    with open(p, "rb") as f:
                        data = f.read(2000000)
                    rows[os.path.relpath(p, root)] = [os.path.getsize(p), hashlib.sha256(data).hexdigest()[:16]]
            except OSError as e:
                rows[os.path.relpath(p, root)] = "erro:" + str(e.strerror)
        if trunc:
            break
    return {"files": rows, "truncated": trunc}
def lsdir(p):
    try:
        return sorted(os.listdir(p))
    except FileNotFoundError:
        return None
    except OSError as e:
        return "erro:" + str(e.strerror)
def which(n, path):
    for d in path.split(":"):
        p = os.path.join(d, n)
        if d and os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    return None
out = {}
pathx = ":".join(C["path_extra"] + [os.environ.get("PATH", "")])
hookpath = ":".join([home + "/go/bin", home + "/.local/bin", pathx])
tm = os.environ.get("TMUX_TMPDIR") or "/tmp"
sock = "%s/tmux-%d/%s" % (tm, os.getuid(), C["socket"])
out["tmux_socket"] = os.path.exists(sock)
try:
    r = subprocess.run(["tmux", "-L", C["socket"], "list-sessions", "-F", "#{session_name}"], capture_output=True, text=True, timeout=10, env=dict(os.environ, PATH=pathx))
    out["tmux"] = {"rc": r.returncode, "out": r.stdout.strip(), "err": r.stderr.strip()[:200]}
except OSError as e:
    out["tmux"] = {"rc": 127, "out": "", "err": str(e)[:200]}
out["run_dir"] = lsdir(C["bundle"] + "/run")
out["proofs"] = lsdir(C["proofs"])
out["spool"] = {d: lsdir(C["spool"] + "/" + d) for d in ("req", "resp", "claimed")}
out["spool_alive"] = os.path.exists(C["spool"] + "/pump.alive")
out["roots"] = {k: walk(C[k]) for k in ("bundle", "shimbin", "spool", "proofs")}
out["gt_top"] = {n: st(os.path.join(C["gt"], n)) for n in (lsdir(C["gt"]) or [])}
out["ssh_dir"] = {n: st(os.path.join(home, ".ssh", n)) for n in (lsdir(home + "/.ssh") or []) if not n.startswith("known_hosts")}
out["creds"] = {p: st(os.path.join(home, p)) for p in (".git-credentials", ".netrc", ".config/gh/hosts.yml", ".config/git/credentials", ".dolt", ".beads", ".config/bd", ".config/dolt")}
out["bins"] = {n: which(n, pathx) for n in ("bd", "gc", "dolt", "git", "tmux", "claude", "python3", "node")}
out["bins_hook"] = {n: which(n, hookpath) for n in ("bd", "gc", "dolt")}
out["shim_sha"] = None
try:
    with open(C["shimbin"] + "/remote-shim", "rb") as f:
        out["shim_sha"] = hashlib.sha256(f.read()).hexdigest()
except OSError:
    pass
out["links"] = {n: (os.readlink(C["shimbin"] + "/" + n) if os.path.islink(C["shimbin"] + "/" + n) else None) for n in ("bd", "gc", "gate-done", "dolt")}
out["claude_ok"] = os.path.isfile(C["claude"]) and os.access(C["claude"], os.X_OK)  # o claude da sessão roda por este caminho absoluto (PATH explícito); falso → a pré-condição reprova
out["session_path"] = None  # manifest ausente/ilegível/sem session_path (bundle sem zdot) → None e a pré-condição reprova; nunca "igual ao esperado"
try:
    with open(C["bundle"] + "/manifest.json") as f:
        out["session_path"] = json.load(f).get("session_path")
except (OSError, ValueError, AttributeError):
    pass
out["client_conf"] = None
try:
    with open(C["shimbin"] + "/remote-shim.json") as f:
        out["client_conf"] = json.load(f)
except (OSError, ValueError):
    pass
# vazio (o ps leu e nenhum processo é da sessão ou do vigia DESTE host) → procs = [] (limpo); falhou/ilegível (ps que não abre, rc != 0, ou sem NENHUMA linha de processo: há sempre ao menos o próprio ps) → procs = None e o (a) reprova:
# "não consegui ver" nunca vira "MBP limpo". O vigia (PRESENCE_LIB_ONLY) só conta se o home DESTE host aparece na linha dele (a biblioteca de presença mora em <home>/gt-remote/bin, a pausa em <home>/gt-remote/PAUSE): num nó
# compartilhado há vigias de outras rodadas e de outros selftests (ga-azo0gm3); os de fora não reprovam, são contados em procs_foreign e ditos no (a).
procs, foreign = [], 0
try:
    r = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True, timeout=20)
    rows = [l.strip().split(None, 1) for l in r.stdout.split("\n") if l.strip()]
    if r.returncode != 0 or not any(f[0].isdigit() for f in rows):
        raise OSError("ps sem leitura")
    for f in rows:
        if len(f) != 2 or not f[0].isdigit():
            continue
        if "--settings " + C["bundle"] + "/city/settings.json" in f[1] or ("PRESENCE_LIB_ONLY" in f[1] and home.rstrip("/") + "/" in f[1]):
            procs.append([int(f[0]), f[1][:100]])
        elif "PRESENCE_LIB_ONLY" in f[1]:
            foreign += 1
except (OSError, subprocess.SubprocessError):
    procs = None
out["procs"] = procs
out["procs_foreign"] = foreign
out["spool_mode"] = oct(os.stat(C["spool"]).st_mode & 0o777) if os.path.isdir(C["spool"]) else None
out["plib"] = os.path.isfile(C["plib"])
out["pause"] = os.path.exists(C["pause"])
out["py"] = sys.version.split()[0]
out["python"] = sys.executable
out["claude_json"] = None
try:
    with open(home + "/.claude.json") as f:
        cj = json.load(f)
    out["claude_json"] = {"ok": isinstance(cj, dict), "trusted": bool(C.get("workdir") and (cj.get("projects") or {}).get(C["workdir"], {}).get("hasTrustDialogAccepted"))}
except (OSError, ValueError):
    out["claude_json"] = {"ok": False, "trusted": False}
print(json.dumps(out))
'''

PREPARE = r'''
import json, os, shutil, subprocess, sys, tempfile
C = json.loads(sys.argv[1])
os.umask(0o077)
env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15", PATH=":".join(C["path_extra"] + [os.environ.get("PATH", "")]))
def git(*a, cwd=None, timeout=420):
    return subprocess.run(["git"] + list(a), cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
res = {"ok": False}
url = None
for u in C["urls"]:
    r = git("ls-remote", u, "HEAD", timeout=60)
    if r.returncode == 0 and r.stdout.strip():
        url = u
        break
    res.setdefault("tried", []).append([u, r.returncode, r.stderr.strip()[:200]])
if not url:
    res["why"] = "nenhuma URL do origin respondeu com a credencial que o MBP já tem"
    print(json.dumps(res)); sys.exit(0)
res["url"] = url
wd = C["workdir"]
if os.path.lexists(wd):
    res["why"] = "a pasta de trabalho já existe"; print(json.dumps(res)); sys.exit(0)
os.makedirs(os.path.dirname(wd), 0o700, exist_ok=True)
for step, args in (("clone", ["clone", "--no-checkout", "--depth", "1", "--filter=blob:none", "--single-branch", url, wd]),
                   ("sparse", ["-C", wd, "sparse-checkout", "set", "--no-cone", "/mbp-proof/"]),
                   ("branch", ["-C", wd, "checkout", "-q", "-b", "worker/" + C["run"]]),
                   ("name", ["-C", wd, "config", "user.name", C["session"]]),
                   ("email", ["-C", wd, "config", "user.email", C["session"] + "@gastown.invalid"])):
    r = git(*args)
    if r.returncode != 0:
        res["why"] = "%s saiu %d: %s" % (step, r.returncode, (r.stderr or r.stdout).strip()[:300]); print(json.dumps(res)); sys.exit(0)
hook = os.path.join(wd, ".git", "hooks", "pre-push")
with open(hook, "w") as f:
    f.write('#!/bin/sh\n# mbp-proof: o clone de teste só empurra o branch desta rodada\nwhile read lref lsha rref rsha; do\n  [ "$rref" = "refs/heads/worker/%s" ] || { echo "mbp-proof: push recusado: $rref" >&2; exit 1; }\ndone\nexit 0\n' % C["run"])
os.chmod(hook, 0o755)
p = C["home"] + "/.claude.json"
try:
    with open(p) as f:
        cj = json.load(f)
    if not isinstance(cj, dict):
        raise ValueError("não é objeto")
except (OSError, ValueError) as e:
    res["why"] = "~/.claude.json ilegível (%s): nada gravado" % e; print(json.dumps(res)); sys.exit(0)
pr = cj.setdefault("projects", {}).setdefault(wd, {})
pr.update(hasTrustDialogAccepted=True, hasCompletedProjectOnboarding=True)
pr.setdefault("allowedTools", [])
fd, t = tempfile.mkstemp(dir=os.path.dirname(p))
with os.fdopen(fd, "w") as f:
    json.dump(cj, f)
os.chmod(t, os.stat(p).st_mode & 0o777)
os.replace(t, p)
head, objs = git("-C", wd, "rev-parse", "HEAD"), git("-C", wd, "cat-file", "--batch-all-objects", "--batch-check")
res.update(ok=head.returncode == 0 and len(head.stdout.strip()) == 40, head=head.stdout.strip(),  # git que falha: sem commit de partida a prova não começa; blobs None (não 0) reprova
           blobs=sum(1 for l in objs.stdout.split("\n") if " blob " in l) if objs.returncode == 0 else None,
           wtfiles=sorted(os.path.relpath(os.path.join(d, n), wd) for d, ds, ns in os.walk(wd, onerror=lambda e: sys.exit("não consegui listar " + str(e.filename))) if ".git" not in d.split(os.sep) for n in ns))
print(json.dumps(res))
'''

GITSEE = r'''
import json, os, subprocess, sys
C = json.loads(sys.argv[1])
env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15", PATH=":".join(C["path_extra"] + [os.environ.get("PATH", "")]))
def git(*a):  # a saída, ou None se o git falhou: "não sei" não vira "vazio" (status limpo, 0 blobs) — o chamador reprova None
    r = subprocess.run(["git", "-C", C["workdir"]] + list(a), env=env, capture_output=True, text=True, timeout=120)
    return r.stdout.strip() if r.returncode == 0 else None
objs = git("cat-file", "--batch-all-objects", "--batch-check")
tree = git("ls-tree", "-r", "-z", "HEAD")  # só árvores (o clone tem todas as do commit raso): dá o NOME de cada blob sem baixar nenhum
def blobs_named():  # [{"oid", "paths"}] dos blobs que o clone TEM, com os caminhos deles no HEAD; None se o git falhou ("não sei" não vira "nenhum blob")
    if objs is None or tree is None:
        return None
    names = {}
    for ent in tree.split("\0"):
        meta, _, path = ent.partition("\t")
        f = meta.split()
        if len(f) == 3 and f[1] == "blob":
            names.setdefault(f[2], []).append(path)
    have = [l.split()[0] for l in objs.split("\n") if l.split()[1:2] == ["blob"]]
    return [{"oid": o, "paths": sorted(names.get(o, []))} for o in sorted(set(have))]
out = {"log": git("log", "-1", "--format=%H|%an|%s") or "", "status": git("status", "--porcelain"),
       "changed": [l for l in (git("diff", "--name-only", "HEAD~1", "HEAD") or "").split("\n") if l],
       "remote_sha": (git("ls-remote", C["url"], "refs/heads/worker/" + C["run"]) or "").split("\t")[0],
       "blobs": None if objs is None else sum(1 for l in objs.split("\n") if " blob " in l), "blob_names": blobs_named(),
       "wtfiles": sorted(os.path.relpath(os.path.join(d, n), C["workdir"]) for d, ds, ns in os.walk(C["workdir"], onerror=lambda e: sys.exit("não consegui listar " + str(e.filename))) if ".git" not in d.split(os.sep) for n in ns)}
print(json.dumps(out))
'''

TREE = r'''
import json, os, subprocess, sys
C = json.loads(sys.argv[1])
env = dict(os.environ, PATH=":".join(C["path_extra"] + [os.environ.get("PATH", "")]))
r = subprocess.run(["tmux", "-L", C["socket"], "list-panes", "-t", "=" + C["session"] + ":", "-F", "#{pane_pid}"], capture_output=True, text=True, env=env, timeout=10)
pane = int(r.stdout.split()[0]) if r.returncode == 0 and r.stdout.split() else None
rows = []
if pane:
    ps = subprocess.run(["ps", "-axo", "pid=,ppid=,nice=,pri=,stat=,args="], capture_output=True, text=True, timeout=20).stdout.split("\n")
    allp = {}
    for l in ps:
        f = l.split(None, 5)
        if len(f) >= 5 and f[0].isdigit() and f[1].isdigit():
            allp[int(f[0])] = {"pid": int(f[0]), "ppid": int(f[1]), "ni": f[2], "pri": f[3],
                               "stat": f[4], "comm": (f[5] if len(f) > 5 else "")[:600]}
    for pid, row in allp.items():
        q, hops = pid, 0
        while q and q != 1 and hops < 64:
            if q == pane:
                rows.append(dict(row, ni=int(row["ni"]), pri=int(row["pri"])))  # só quem é da sessão: nice/pri ilegível DELE estoura (não vira 0); o de processo alheio ("-" no nó Linux) não conta
                break
            q = allp.get(q, {}).get("ppid", 0)
            hops += 1
watcher = next((x["pid"] for x in rows if "PRESENCE_LIB_ONLY" in x["comm"]), 0)  # a 1ª linha do `bash -c` do lançador; o resto do script pode cair em outra linha do ps
print(json.dumps({"pane": pane, "rows": rows, "watcher": watcher, "tmux_rc": r.returncode, "tmux_err": r.stderr.strip()[:160]}))
'''

PAUSE_PY = r'''
import json, os, sys, time
C = json.loads(sys.argv[1])
p, mark = C["pause"], C["mark"]
def first():
    try:
        with open(p) as f:
            return f.readline().rstrip("\n")
    except FileNotFoundError:
        return None
if C["mode"] == "on":
    os.makedirs(os.path.dirname(p), 0o700, exist_ok=True)
    try:
        fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        print(json.dumps({"ok": False, "why": "já existe uma pausa (do Athos?): " + str(first())[:100]})); sys.exit(0)
    with os.fdopen(fd, "w") as f:
        f.write("%s desde=%s\n" % (mark, time.strftime("%Y-%m-%dT%H:%M:%S%z")))
    print(json.dumps({"ok": True, "first": first()}))
else:
    f1 = first()
    if f1 is None:
        print(json.dumps({"ok": True, "why": "não havia pausa"}))
    elif f1.startswith(mark):
        os.unlink(p)
        print(json.dumps({"ok": not os.path.exists(p), "why": "pausa desta rodada removida"}))
    else:
        print(json.dumps({"ok": False, "why": "a pausa NÃO é desta rodada, deixei: " + f1[:100]}))
'''

CLEAN = r'''
import json, os, re, shutil, sys, tempfile
C = json.loads(sys.argv[1])
res = {"removed": []}
wd = C["workdir"]
if not re.fullmatch(re.escape(C["proofs"]) + r"/mbp-[0-9]{8}-[0-9]{6}", wd):
    print(json.dumps({"ok": False, "why": "pasta de trabalho fora do padrão, não apago: " + wd})); sys.exit(0)
if os.path.lexists(wd):
    shutil.rmtree(wd)
    res["removed"].append(wd)
p = C["home"] + "/.claude.json"
try:
    with open(p) as f:
        cj = json.load(f)
    if isinstance(cj, dict) and wd in (cj.get("projects") or {}):
        del cj["projects"][wd]
        fd, t = tempfile.mkstemp(dir=os.path.dirname(p))
        with os.fdopen(fd, "w") as f:
            json.dump(cj, f)
        os.chmod(t, os.stat(p).st_mode & 0o777)
        os.replace(t, p)
        res["removed"].append("~/.claude.json projects[%s]" % wd)
except (OSError, ValueError) as e:
    res["claude_json_error"] = str(e)[:120]
# as marcas <nome>.stop das sessões de teste (contrato do provider): só elas saem de run/, nenhum outro arquivo
# vazio (sem run/ ou sem marca) → nada a remover; falhou (não listou ou não apagou) → errors, e `ok` fica falso: "não consegui limpar" nunca vira "limpo"
# cada marca é tratada sozinha: a que sumiu entre o listdir e o unlink (FileNotFoundError) já está como se queria e não interrompe as seguintes; a que não dá para apagar vira erro e as seguintes seguem
try:
    marks = sorted(os.listdir(C["bundle"] + "/run"))
except FileNotFoundError:
    marks = []
except OSError as e:
    marks = []
    res.setdefault("errors", []).append("run/ marcas: %s" % e.strerror)
for m in marks:
    if not re.fullmatch(C["stop_rx"], m):
        continue
    try:
        os.unlink(C["bundle"] + "/run/" + m)
        res["removed"].append("run/" + m + " (marca do provider)")
    except FileNotFoundError:
        pass
    except OSError as e:
        res.setdefault("errors", []).append("run/%s: %s" % (m, e.strerror))
# o cache de completion que o zsh da sessão gravou no ZDOTDIR do bundle (zdot/.zcompdump*): artefato de runtime DESTA rodada, o `verify` do bundle o acusa como sobra. Só sai o que (1) NÃO estava no snapshot de antes
# (pre_zcomp = os que já havia; ausente/None = não sei o que havia → não apago), (2) tem nome de cache do zsh e (3) é arquivo comum: link, pasta ou qualquer outro arquivo fica, e a varredura final reprova.
# Falhou (não listou ou não apagou) → errors, e `ok` fica falso. A remoção sai em `removed` (visível no relatório).
pz = C.get("pre_zcomp")
if isinstance(pz, list):
    zd = C["bundle"] + "/zdot"
    try:
        zn = sorted(os.listdir(zd))
    except FileNotFoundError:
        zn = []
    except OSError as e:
        zn = []
        res.setdefault("errors", []).append("zdot/: %s" % e.strerror)
    for n in zn:
        if not re.fullmatch(C["zcomp_rx"], n) or "zdot/" + n in pz:
            continue
        zp = zd + "/" + n
        if os.path.islink(zp) or not os.path.isfile(zp):
            res.setdefault("errors", []).append("zdot/%s: não é arquivo comum, deixei" % n)
            continue
        try:
            os.unlink(zp)
            res["removed"].append("zdot/" + n + " (cache do zsh desta rodada)")
        except FileNotFoundError:
            pass
        except OSError as e:
            res.setdefault("errors", []).append("zdot/%s: %s" % (n, e.strerror))
for d, flag in ((C["proofs"], C["proofs_new"]), (C["bundle"] + "/run", C["run_new"])):
    try:
        if flag and os.path.isdir(d) and not os.listdir(d):
            os.rmdir(d)
            res["removed"].append(d)
    except OSError as e:
        res.setdefault("errors", []).append("%s: %s" % (d, e.strerror))
sock = "%s/tmux-%d/%s" % (os.environ.get("TMUX_TMPDIR") or "/tmp", os.getuid(), C["socket"])
if C["socket_new"] and os.path.exists(sock):
    try:
        os.unlink(sock)
        res["removed"].append(sock + " (socket sobrando)")
    except OSError as e:
        res.setdefault("errors", []).append("%s: %s" % (sock, e.strerror))
res["ok"] = not os.path.lexists(wd) and "errors" not in res and "claude_json_error" not in res
print(json.dumps(res))
'''

# As marcas <nome>.stop de sessão de teste que o provider deixou em run/ de uma rodada anterior. O `verify` do bundle conta QUALQUER arquivo sob a pasta como "sobra", então a rodada seguinte
# recusaria começar por uma marca que o próprio provider apaga no próximo start. Só estas saem (padrão exato, só de nome de teste); outro arquivo de run/ fica e a pré-condição o acusa.
MARKS = r"""
import json, os, re, sys
C = json.loads(sys.argv[1])
run = C["run"]
# vazio (sem run/) → nada a remover; falhou (não listou ou não apagou) → a exceção sai com rc != 0 e a prova NÃO começa: "não sei se há marca" não é "limpo"
try:
    names = sorted(os.listdir(run))
except FileNotFoundError:
    names = []
removed = []
for n in names:
    if re.fullmatch(C["stop_rx"], n):
        os.unlink(run + "/" + n)
        removed.append(n)
print(json.dumps({"removed": removed}))
"""

# (f) o agente do domínio gráfico (ga-w7qwl1.1.8), lido NO MBP enquanto a sessão vive. O que prova que o `claude auth status` rodou LÁ DENTRO é o veredito que o próprio agente grava (`ok` só com
# loggedIn true e rc 0); o `claude auth status` pelo ssh (Background) é só informativo: é o contraste que justifica o agente. Leitura que não responde: launchctl → loaded_rc None; veredito ilegível → res None; plist em ~/Library/LaunchAgents que não dá para olhar → None, nunca "ausente" (o chamador exige `is False`); plist em run/ que não dá para olhar → False, e o chamador exige `is True`, então reprova do mesmo jeito.
GUI = r"""
import json, os, re, subprocess, sys
C = json.loads(sys.argv[1])
u = os.getuid()
label = C["label"]
def sh(a):  # (rc, stdout); rc None = não rodou (OSError/timeout): o chamador reprova, nunca assume
    try:
        r = subprocess.run(a, capture_output=True, text=True, timeout=25, stdin=subprocess.DEVNULL)
        return r.returncode, r.stdout
    except (OSError, subprocess.SubprocessError):
        return None, ""
out = {"label": label, "loaded_rc": sh(["launchctl", "print", "gui/%d/%s" % (u, label)])[0]}
# vazio (sem arquivo) → res None: o chamador reprova ("sem veredito do agente"); falhou (ilegível) → res None também
try:
    with open("%s/%s.agent.res" % (C["run"], label)) as f:
        out["res"] = f.read().strip()
except OSError:
    out["res"] = None
out["plist_run"] = os.path.isfile("%s/%s.plist" % (C["run"], label))
# vazio (o plist não existe) → False; falhou (permissão, um arquivo onde devia haver pasta) → None: os.path.lexists devolveria False nos dois, e "não consegui olhar" passaria por "não está lá"; o chamador exige `is False`
try:
    os.lstat("%s/Library/LaunchAgents/%s.plist" % (C["home"], label))
    out["plist_home"] = True
except FileNotFoundError:
    out["plist_home"] = False
except OSError:
    out["plist_home"] = None
rc, o = sh([C["claude"], "auth", "status"])
lt, lf = len(re.findall(r'"loggedIn"\s*:\s*true', o)), len(re.findall(r'"loggedIn"\s*:\s*false', o))
out["ssh_auth"] = {"rc": rc, "state": "true" if rc == 0 and lt and not lf else "false" if lf and not lt else "ilegivel"}
print(json.dumps(out))
"""

# (g) o servidor do tmux e os agentes, lidos NO MBP com várias sessões de teste abertas. tmux e launchctl que não respondem viram rc None: o chamador reprova, nunca "sessão ausente".
MSNAP = r"""
import json, os, subprocess, sys
C = json.loads(sys.argv[1])
u = os.getuid()
env = dict(os.environ, PATH=":".join(C["path_extra"]) + ":" + os.environ.get("PATH", ""))
def run(a):
    try:
        r = subprocess.run(a, capture_output=True, text=True, timeout=15, env=env, stdin=subprocess.DEVNULL)
        return {"rc": r.returncode, "out": r.stdout.strip(), "err": r.stderr.strip()[:200]}
    except (OSError, subprocess.SubprocessError) as e:
        return {"rc": None, "out": "", "err": "%s: %s" % (type(e).__name__, e)}
out = {"tmux": run(["tmux", "-L", C["socket"], "list-sessions", "-F", "#{session_name}"])}
out["labels"] = {l: run(["launchctl", "print", "gui/%d/%s" % (u, l)])["rc"] for l in C["labels"]}
print(json.dumps(out))
"""

SWEEP = r'''
import base64, errno, glob, json, os, re, sys
C = json.loads(sys.argv[1])
rx = [re.compile(x) for x in C["secret_rx"]]
fb = [re.compile(x) for x in C["forbidden"]]
hits, forb, unv, scanned = [], [], [], 0  # unv: o que NÃO deu para ler — "não sei" nunca vira "limpo"
B64_MARK = ('_b64"', '"rs1 ')


def b64_texts(p, data):
    """O spool leva o conteúdo em base64 (stdin_b64, stdout_b64, stderr_b64) e o `cmd` como `rs1 <base64 url-safe>`: um segredo ali dentro não casa com padrão nenhum do
    texto cru. Devolve ([(campo, texto decodificado)], [o que não deu para decodificar]): campo que não decodifica é "não sei", nunca "limpo"."""
    got, bad = [], []
    if not data.lstrip().startswith(("{", "[")) or not any(m in data for m in B64_MARK):
        return got, bad
    try:
        doc = json.loads(data)
    except (ValueError, RecursionError):
        return got, ["%s (tem campo em base64 mas o JSON não abre)" % p]
    todo = [("", doc)]
    while todo:
        path, v = todo.pop()
        if isinstance(v, dict):
            todo += [(path + "/" + str(k), x) for k, x in v.items()]
        elif isinstance(v, list):
            todo += [(path + "/" + str(i), x) for i, x in enumerate(v)]
        else:
            key = path.rsplit("/", 1)[-1]
            if key.endswith("_b64"):
                kind = "std"
            elif key == "cmd" and isinstance(v, str) and v.startswith("rs1 "):
                kind = "url"
            else:
                continue
            try:
                if not isinstance(v, str):
                    raise ValueError("não é texto")
                b = v if kind == "std" else v[4:].translate(str.maketrans("-_", "+/"))
                got.append((path, base64.b64decode(b + "=" * (-len(b) % 4), validate=True).decode("utf-8", "replace")))
            except ValueError:
                bad.append("%s#%s (base64 que não decodifica)" % (p, path))
    return got, bad


roots = list(C["roots"])
for g in C.get("globs", []):
    roots += sorted(glob.glob(g))  # a transcrição que o claude gravou no ~/.claude/projects do MBP para esta rodada
for root in roots:
    # pasta ausente (ENOENT) = nada ali; qualquer outro erro (sem permissão, não é pasta) = "não sei": vai para unv
    for d, dirs, names in os.walk(root, followlinks=False, onerror=lambda e: e.errno == errno.ENOENT or unv.append(e.filename)):
        if os.sep + ".git" + os.sep + "objects" in d + os.sep or d.endswith(os.sep + ".git" + os.sep + "objects"):
            dirs[:] = []
            continue
        for n in dirs + names:
            if any(x.fullmatch(n) for x in fb):
                forb.append(os.path.join(d, n))
        for n in names:
            p = os.path.join(d, n)
            if os.path.islink(p):
                continue
            try:
                if os.path.getsize(p) > 3000000:
                    unv.append(p + " (>3MB)")
                    continue
                with open(p, "rb") as f:
                    data = f.read().decode("utf-8", "replace")
            except OSError:
                unv.append(p)
                continue
            scanned += 1
            texts, badb = b64_texts(p, data)
            unv += badb
            for x in rx:
                if x.pattern not in C.get("skip", {}).get(p, []):
                    if x.search(data):
                        hits.append([p, x.pattern[:40]])
                    hits += [[p + "#" + f, x.pattern[:40]] for f, t in texts if x.search(t)]
if not scanned:
    unv.append("nenhum arquivo lido")  # varredura vazia não prova nada
print(json.dumps({"hits": hits, "forbidden": forb, "scanned": scanned, "unverified": unv}))
'''

HOOKLOG = r'''
import glob, json, os, sys
rows, bad = [], 0  # vazio (nenhuma transcrição) → [] e a prova reprova; linha ilegível → CONTADA e a prova reprova (uma linha perdida pode ser o hook que falhou)
for f in glob.glob(os.path.expanduser("~/.claude/projects/*%s*/*.jsonl") % sys.argv[1]):
    for line in open(f, errors="replace"):
        try:
            o = json.loads(line)
        except ValueError:
            bad += 1
            continue
        a = o.get("attachment") or {}
        if str(a.get("type", "")).startswith("hook_") and a.get("hookEvent") and a.get("command"):
            rows.append({"event": a["hookEvent"], "cmd": a["command"], "ms": a.get("durationMs"), "rc": a.get("exitCode"), "kind": a["type"],
                         "timeout": a.get("timeoutMs") if a.get("timedOut") else None})
print(json.dumps({"rows": rows, "unreadable": bad}))
'''

MEASURE = r'''
import glob, json, os, sys
C = json.loads(sys.argv[1])  # third-state-waiver: argumento montado por este mesmo script com json.dumps, não vem de fora
uses, calls, bad = {}, [], 0  # nenhuma transcrição → calls [] (o chamador reprova: sem medição); linha ilegível → CONTADA e mostrada, nunca ignorada em silêncio
for f in sorted(glob.glob(os.path.expanduser("~/.claude/projects/*%s*/*.jsonl") % C["run"])):
    for line in open(f, errors="replace"):
        try:
            o = json.loads(line)
        except ValueError:
            bad += 1
            continue
        c = (o.get("message") or {}).get("content") if o.get("type") in ("assistant", "user") else None  # as linhas api-request-blob repetem o texto: só valem as da conversa
        for x in c if isinstance(c, list) else []:
            if not isinstance(x, dict):
                continue
            cmd = (x.get("input") or {}).get("command") if x.get("type") == "tool_use" and x.get("name") == "Bash" else None
            if isinstance(cmd, str) and C["marker"] in cmd:
                uses[x.get("id")] = cmd
            elif x.get("type") == "tool_result" and x.get("tool_use_id") in uses:
                r = o.get("toolUseResult")
                out = r["stdout"] if isinstance(r, dict) and isinstance(r.get("stdout"), str) else x.get("content")  # sem stdout nem texto → não é saída (o chamador reprova)
                calls.append({"cmd": uses[x["tool_use_id"]], "out": out if isinstance(out, str) else None})
print(json.dumps({"calls": calls, "unreadable": bad}))
'''


class Aborted(Exception):
    """O Athos voltou ao MBP no meio da prova: nada mais é medido."""


class Proof:
    def __init__(self, a: argparse.Namespace) -> None:
        self.a, self.checks = a, []
        self.run = new_run()
        self.wd = f"{PROOFS}/{self.run}"
        base = f"{CITY}/.gc/runtime/mbp-proof"
        self.base = base
        os.makedirs(base, 0o700, exist_ok=True)
        path = a.log or f"{CITY}/.gc/logs/mbp-proof-{self.run}.log"
        os.makedirs(os.path.dirname(path), exist_ok=True)
        self.f = open(path, "a")
        self.cfg_path = f"{base}/session-ssh-{self.run}.json"
        with open(self.cfg_path, "w") as f:
            json.dump({"default_host": HOST, "hosts": {HOST: host_block()}}, f, indent=1)
        self.env = dict(os.environ, GC_SSH_CONFIG=self.cfg_path, GC_EXEC_STATE_DIR=f"{base}/state", GC_SSH_HOST=HOST)
        self.started, self.paused_by_us, self.url, self.pre, self.sha, self.head0 = False, False, "", None, "", ""
        self.interrupted = False  # o Athos voltou (Aborted): nada mais é aberto no MBP, nem as sessões leves de (g)
        self.created = {"proofs_new": False, "run_new": False, "socket_new": False}
        self.say(f"mbp-proof {self.run} · sessão {SESSION} · log {path} · config do provider {self.cfg_path}")

    # ---- infraestrutura
    def say(self, msg: str) -> None:
        line = f"{time.strftime('%H:%M:%S')} {msg}"
        print(line, flush=True)
        self.f.write(line + "\n")
        self.f.flush()

    def check(self, name: str, ok: bool, detail: str = "") -> bool:
        self.checks.append((name, ok))
        self.say(f"{'PASS' if ok else 'FAIL'} {name}{' — ' + detail if detail else ''}")
        return ok

    def prov(self, *args: str, stdin: str = "", timeout: int = 180) -> subprocess.CompletedProcess:
        return subprocess.run([PROV, *args], input=stdin.encode(), capture_output=True, timeout=timeout, env=self.env)

    @staticmethod
    def out(p: subprocess.CompletedProcess) -> str:
        return (p.stdout + p.stderr).decode("utf-8", "replace").strip()

    def refusal(self, what: str, p: subprocess.CompletedProcess) -> None:
        """Start recusado pelo provider (ga-w7qwl1.2.4.2): o texto INTEIRO vai para o log, linha a linha, para colar na bead. Com o login do claude não ok no domínio gráfico ele traz o diag do agente (só metadados).
        O `[:300]` do check cortaria o diag. Texto vazio é dito ("sem texto"), nunca omitido; passou do limite, o corte é dito com o tamanho original."""
        txt = redact(self.out(p))
        cut = f" (cortado em {REFUSAL_MAX} de {len(txt)} caracteres)" if len(txt) > REFUSAL_MAX else ""
        self.say(f"RECUSA do provider em {what} (rc {p.returncode}); texto inteiro abaixo, com o diag do agente (só metadados) quando o login não está ok{cut}:")
        for ln in (txt[:REFUSAL_MAX].splitlines() or ["(sem texto)"]):
            self.say(f"  | {ln}")
        self.say("FIM da recusa")

    def rsh(self, prog: str, stdin: bytes = b"", timeout: int = 120) -> subprocess.CompletedProcess:
        return rsh(f"export PATH={':'.join(PATHX)}:$PATH; {prog}", stdin, timeout)

    def rpy(self, script: str, arg: dict, timeout: int = 180) -> dict:
        """Roda um programa Python NO MBP e devolve o JSON da última linha. Vazio/ilegível/rc≠0 → {"_erro": ...}: o chamador reprova, nunca assume."""
        try:
            p = self.rsh(f"python3 -I - {shlex.quote(json.dumps(arg))}", script.encode(), timeout)
        except (OSError, subprocess.SubprocessError) as e:
            return {"_erro": f"{type(e).__name__}: {e}"}
        lines = [l for l in p.stdout.decode("utf-8", "replace").split("\n") if l.strip()]
        try:
            doc = json.loads(lines[-1])
            if p.returncode == 0 and isinstance(doc, dict):
                return doc
        except (ValueError, IndexError):
            pass
        return {"_erro": f"rc {p.returncode}: {(p.stderr or p.stdout).decode('utf-8', 'replace').strip()[-300:]}"}

    def snap(self, workdir: str = "") -> dict:
        return self.rpy(SNAP, {"home": MHOME, "gt": MGT, "bundle": BUNDLE, "shimbin": SHIMBIN, "spool": SPOOL, "proofs": PROOFS, "socket": SOCKET,
                               "path_extra": PATHX, "plib": f"{MBIN}/mbp-presence.sh", "pause": PAUSE, "workdir": workdir, "claude": CLAUDE_BIN})

    def free(self) -> tuple:
        g = self.prov("gate", HOST, timeout=90)
        try:
            v = json.loads(g.stdout.decode("utf-8", "replace"))
        except ValueError:
            v = None
        if not isinstance(v, dict):  # corpo ilegível ou que não é um objeto: "não sei" NÃO é "livre", nem com exit 0 (só abre com evidência positiva)
            return False, f"veredito do gate ilegível: {self.out(g)[:160]}"
        return g.returncode == 0, v.get("reason") or self.out(g)[:160]

    def still_free(self, stage: str) -> None:
        """Aborta quando o Athos voltou (presença, pausa dele, bandeira desligada). A SAÚDE do MBP não aborta: a própria sessão a piora, e quem a protege é o vigia."""
        ok, why = self.free()
        if ok:
            return
        if why.startswith("MBP sem saúde"):
            self.say(f"aviso antes de {stage}: {why} (a sessão de teste pesa no MBP; sigo, o vigia e o gate de start é que protegem)")
            return
        raise Aborted(f"antes de {stage}: {why}")

    def clear_markers(self) -> bool:
        """Tira de run/ as marcas .stop de sessão de teste de rodadas anteriores (ver MARKS). Só depois de o gate dizer que o MBP está livre."""
        m = self.rpy(MARKS, {"run": BUNDLE + "/run", "stop_rx": STOP_RX})
        if "_erro" in m or not isinstance(m.get("removed"), list):
            self.say(f"não consegui limpar as marcas .stop do provider em run/ no MBP: {m.get('_erro', m)}")
            return False
        if m["removed"]:
            self.say(f"marcas .stop do provider de rodadas anteriores removidas de run/: {m['removed']}")
        return True

    def preconditions(self) -> bool:
        ok, why = self.free()
        self.say(f"gate do MBP (a regra do Athos, a mesma do start): {'livre' if ok else 'NÃO livre'} — {why}")
        if not ok:
            return False
        if not self.clear_markers():
            return False
        s = self.snap()
        if "_erro" in s:
            self.say(f"não consegui ler o estado do MBP: {s['_erro']}")
            return False
        self.pre = s
        need = [("python3", s["bins"].get("python3")), ("tmux", s["bins"].get("tmux")), ("git", s["bins"].get("git")), ("claude", s["bins"].get("claude"))]
        miss = [n for n, p in need if not p]
        self.say(f"MBP: python {s['py']} ({s['python']}) · " + " · ".join(f"{n} {p}" for n, p in need))
        bad = []
        if miss:
            bad.append("faltam no MBP: " + ", ".join(miss))
        if not s["plib"]:
            bad.append(f"sem a biblioteca de presença ({MBIN}/mbp-presence.sh): rode mbp-offload.sh install-mbp")
        ts = tmux_state(s)
        if ts == "aberta":
            bad.append("já há sessões no socket do provider: " + s["tmux"]["out"].replace("\n", ","))
        elif ts == "nao-sei":
            bad.append(f"não consegui saber se há sessão aberta no socket do provider (socket {s['tmux_socket']}): {s.get('tmux')}")
        if s["pause"]:
            bad.append("já existe uma pausa em gt-remote/PAUSE (o gate deveria ter recusado)")
        if s["proofs"]:
            bad.append("sobrou algo em gt-remote/proof: " + ",".join(s["proofs"]))
        if s["run_dir"]:  # as marcas .stop de sessão de teste já foram tiradas por clear_markers(); o que sobra em run/ é de outra sessão
            bad.append("gt-remote/bundle/run não está vazia: " + ",".join(s["run_dir"]))
        if not s["claude_json"]["ok"]:
            bad.append("~/.claude.json ilegível: o claude do MBP nunca rodou aqui?")
        # os hooks do city só chamam `gc` e põem ~/go/bin e ~/.local/bin à frente do PATH da sessão: só um `gc` de verdade ali esconderia o atalho. O `bd`/`dolt` do usuário NÃO
        # entra aqui (ga-w7qwl1.1.5): a ferramenta Bash da sessão usa o PATH explícito do zdot, e quem prova isso é a medição de DENTRO da sessão (evidence).
        shadow = {n: p for n, p in s["bins_hook"].items() if n == "gc" and p and not p.startswith(SHIMBIN + "/")}
        if shadow:
            bad.append("no PATH dos hooks (~/go/bin e ~/.local/bin à frente) existe " + ", ".join(f"{n}={p}" for n, p in shadow.items()) + ": esconderia o atalho")
        if not s["claude_ok"]:
            bad.append(f"o claude do MBP não está em {CLAUDE_BIN} (a sessão o roda por este caminho absoluto: o PATH dela é explícito)")
        if s["session_path"] != SESSION_PATH:
            bad.append(f"o bundle instalado não leva o ambiente limpo da sessão (manifest.session_path {s['session_path']!r}, esperado {SESSION_PATH}): rode `mbp-proof install --apply`")
        self.created.update(proofs_new=s["proofs"] is None, run_new=s["run_dir"] is None, socket_new=not s["tmux_socket"])
        # o bundle e o cliente instalados e conferidos NO MBP (critério e)
        v = self.rsh(f"python3 -I {shlex.quote(MBIN + '/remote-bundle-build.py')} verify {shlex.quote(BUNDLE)}")
        self.check("bundle instalado em gt-remote/bundle e conferido NO MBP (verify lá)", v.returncode == 0, (v.stdout + v.stderr).decode("utf-8", "replace").strip()[:200])
        lk = s["links"]
        same = s["shim_sha"] == sha256_file(SHIM_CLIENT)
        self.check("cliente do atalho instalado em shim-bin (bd, gc, gate-done, e dolt que ele recusa) e igual ao do repositório", same and all(lk.get(n) == "remote-shim" for n in lk),
                   f"links {lk}, sha {'igual' if same else 'DIFERENTE'}")
        self.check("config do cliente é a da puxada (sem host, usuário nem chave) e o spool é 0700", s["client_conf"] == client_config() and s["spool_mode"] == "0o700",
                   f"{s['client_conf']} · spool {s['spool_mode']}")
        for b in bad:
            self.say("PRÉ-CONDIÇÃO: " + b)
        return not bad and all(ok for _, ok in self.checks)

    def shim_direct(self) -> bool:
        """O atalho chega ao mini ANTES de abrir a sessão: bd show pelo cliente instalado, com a identidade da sessão (o puxador sobe se não houver)."""
        e = subprocess.run([sys.executable, "-I", PUMP, "ensure", "--host", HOST], capture_output=True, env=self.env, timeout=60)
        self.say(f"puxador (ensure): rc {e.returncode} {self.out(e)[:120]}")
        ident = " ".join(f"{k}={SESSION}" for k in ("GC_ALIAS", "GC_AGENT", "GC_SESSION_NAME", "GC_TEMPLATE"))
        end, o = time.time() + SHIM_WAIT, ""
        while time.time() < end:
            p = self.rsh(f"env {ident} {shlex.quote(SHIMBIN + '/bd')} show {shlex.quote(self.a.bead)} --json | head -c 400", timeout=400)
            o = p.stdout.decode("utf-8", "replace")
            if '"id"' in o:
                break
            time.sleep(min(3, POLL))
        return self.check("atalho bd do MBP chega ao mini (cliente → spool → puxador → wrapper), com a identidade da sessão de teste", '"id"' in o, o[:100].replace("\n", " ") or "sem saída")

    def prepare(self) -> bool:
        urls = [self.a.repo_url] if self.a.repo_url else self.default_urls()
        r = self.rpy(PREPARE, {"home": MHOME, "run": self.run, "workdir": self.wd, "session": SESSION, "urls": urls, "path_extra": PATHX}, timeout=480)
        self.say(f"clone raso + identidade + hook de push + pasta pré-confiada: {json.dumps(r, ensure_ascii=False)[:500]}")
        if not r.get("ok"):
            return False
        self.url, self.head0 = r["url"], r["head"]
        self.check("clone sem dado: raso, sem blobs e sem nenhum arquivo no checkout", r["blobs"] == 0 and r["wtfiles"] == [], f"{r['blobs']} blobs, arquivos {r['wtfiles']}")
        return True

    @staticmethod
    def default_urls() -> list:
        u = subprocess.run(["git", "-C", CITY, "config", "remote.origin.url"], capture_output=True, text=True).stdout.strip()
        m = re.fullmatch(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?", u)
        return [u] + ([f"git@github.com:{m.group(1)}.git"] if m else []) if u else []

    def start(self) -> bool:
        self.started = True  # o provider marca o registro antes do ssh do start: se falhar no meio, o stop do fim limpa
        p = self.prov("start", SESSION, stdin=json.dumps(start_request(self.a.bead, self.a.model, self.run, self.wd)), timeout=120)
        ok = self.check("start pelo provider (sessão de teste abre com o MBP livre)", p.returncode == 0, self.out(p)[:300])
        if not ok:
            self.refusal("start pelo provider", p)
        return ok

    def watch(self, want: str, what: str, secs: int) -> str:
        """Espera `want` na tela. Diálogo desconhecido ou sessão que morre antes = falha com a tela; nunca responde a diálogo."""
        end, seen, n = time.time() + secs, "", 0
        while time.time() < end:
            time.sleep(POLL)
            n += 1
            if n % 3 == 0:
                self.still_free(what)
            seen = self.out(self.prov("peek", SESSION, "300"))
            if want in seen:
                return seen
            if any(d in seen for d in DIALOGS):
                self.check(f"{what}: sessão andou sem diálogo nem pedido de login", False, "tela:\n" + seen[-1200:])
                return seen
            run = self.out(self.prov("is-running", SESSION))
            if run != "true":
                self.check(f"{what}: sessão ficou de pé", False, f"is-running={run!r}; tela:\n{seen[-1200:]}")
                return seen
        self.check(f"{what} no prazo", False, f"{secs}s; tela:\n{seen[-1200:]}")
        return seen

    def resolution(self) -> None:
        """(c) O que a sessão resolve de verdade, medido POR ELA (passo 1 do prompt) e lido da transcrição do claude no MBP: a tela esconde a saída de Bash terminado. Sem a
        medição inteira (transcrição que não abre, comando alterado, saída cortada) a prova REPROVA; "sem medição" não é "resolve para o atalho"."""
        m = self.rpy(MEASURE, {"run": self.run, "marker": f"MEAS-{self.run}"})
        want = measure_cmd(self.run)
        calls = [] if "_erro" in m else [x for x in m["calls"] if x["cmd"].strip() == want and isinstance(x["out"], str) and f"MEASEND-{self.run}" in x["out"]]
        out = calls[-1]["out"] if calls else None
        ok, why = resolution_verdict(out, self.run, SHIMBIN, MHOME)
        seen = f"não li a transcrição ({m['_erro']})" if "_erro" in m else f"{len(m['calls'])} chamada(s) Bash com o marcador, {len(calls)} igual(is) ao comando pedido, {m['unreadable']} linha(s) ilegível(is)"
        self.say("(c) saída do passo 1, de dentro da sessão: " + (json.dumps(out)[:1200] if out is not None else "nenhuma"))
        self.check("(c) na sessão (medido por ela): bd, gc e gate-done resolvem para o atalho, dolt é recusado ou inalcançável e o PATH da ferramenta Bash começa no atalho", ok, f"{why} · {seen}")

    def evidence(self) -> None:
        self.resolution()
        c = subprocess.run(["bd", "comments", self.a.bead, "--json"], capture_output=True, cwd=CITY, timeout=180)
        self.check("(c) o comentário da sessão está na bead, no mini", c.returncode == 0 and self.run in c.stdout.decode("utf-8", "replace"), f"bd comments rc {c.returncode}")
        g = self.rpy(GITSEE, {"workdir": self.wd, "run": self.run, "url": self.url, "path_extra": PATHX}, timeout=200)
        if "_erro" in g:
            self.check("(d) li o commit da sessão no MBP", False, g["_erro"])
            return
        sha = self.sha = (re.match(r"^(\w{40})\|", g["log"]) or [None, ""])[1]
        self.check("(d) commit no MBP, com a identidade da sessão, só do arquivo de teste", bool(sha) and sha != self.head0 and f"|{SESSION}|" in g["log"] and self.run in g["log"]
                   and g["changed"] == [f"mbp-proof/{self.run}.txt"] and g["status"] == "", f"{g['log']} · mudou {g['changed']} · status {g['status']!r}")
        bok, bwhy = judge_blobs(g.get("blob_names"), self.run)
        self.check("(d) clone continua sem dado depois do commit: todo blob nomeado e só o arquivo de teste (mais .gitignore/.gitattributes da raiz, que o git busca ao ler o índice) e só o arquivo de teste no checkout",
                   bok and g["wtfiles"] == [f"mbp-proof/{self.run}.txt"], f"{bwhy} · arquivos {g['wtfiles']}")
        got = ""
        for _ in range(12):
            r = subprocess.run(["git", "ls-remote", self.url, f"refs/heads/worker/{self.run}"], capture_output=True, timeout=90)
            got = r.stdout.decode().split("\t")[0]
            if got:
                break
            time.sleep(min(5, POLL))
        self.check("(d) o branch chegou ao origin DIRETO do MBP, com o sha do commit do MBP (e o MBP o vê igual)", bool(sha) and got == sha and g["remote_sha"] == sha,
                   f"origin {got[:12] or 'sem o branch'} · MBP {sha[:12]} · ls-remote do MBP {g['remote_sha'][:12] or '-'}")
        self.fetch_on_mini(sha)
        rc = self.rsh(f"python3 -I - {shlex.quote(self.run)}", HOOKLOG.encode(), 120)
        try:
            doc = json.loads(rc.stdout.decode("utf-8", "replace").strip().split("\n")[-1]) if rc.returncode == 0 else None
            rows, unreadable = doc["rows"], doc["unreadable"]
        except (ValueError, KeyError, TypeError, IndexError):
            rows = None
        if rows is None:
            self.check("(c) hooks da sessão lidos na transcrição do MBP", False, f"não consegui ler: rc {rc.returncode}")
            return
        gc = [r for r in rows if " gc " in r["cmd"]]
        prime = [r for r in gc if r["event"] == "SessionStart" and "gc prime" in r["cmd"] and r["kind"] == "hook_success" and r["rc"] == 0]
        ups = [r for r in gc if r["event"] == "UserPromptSubmit"]
        okr = lambda r: r["kind"] == "hook_success" and r["rc"] == 0
        self.check("(c) hooks gc do city (--settings do bundle) dispararam na sessão e passaram pelo atalho (SessionStart prime ok + UserPromptSubmit drain)",
                   bool(prime) and any("nudge drain" in r["cmd"] for r in ups) and all(okr(r) or r["timeout"] for r in gc) and unreadable == 0,
                   f"prime {[r['ms'] for r in prime]} ms · " + " · ".join(f"{r['cmd'].split('gc ', 1)[-1]}: {r['ms']} ms {'ok' if okr(r) else 'FALHOU/prazo'}" for r in ups) + f" · {unreadable} linhas ilegíveis")

    def fetch_on_mini(self, sha: str) -> None:
        """O branch aparece no mini: fetch raso e SEM blobs num repositório de teste; o conteúdo se confere pelo sha do blob na árvore (o blob não é baixado)."""
        tmp = f"{self.base}/fetch-{self.run}"
        ok, got, blob = True, "", ""
        want = subprocess.run(["git", "hash-object", "--stdin"], input=f"mbp-proof {self.run}\n".encode(), capture_output=True).stdout.decode().strip()
        try:
            for s in (["git", "init", "-q", "--bare", tmp],
                      ["git", "-C", tmp, "fetch", "-q", "--depth", "1", "--filter=blob:none", self.url, f"refs/heads/worker/{self.run}:refs/heads/probe"]):
                if subprocess.run(s, capture_output=True, timeout=240).returncode != 0:
                    ok = False
                    break
            if ok:
                got = subprocess.run(["git", "-C", tmp, "rev-parse", "refs/heads/probe"], capture_output=True, text=True).stdout.strip()
                lt = subprocess.run(["git", "-C", tmp, "ls-tree", "refs/heads/probe", f"mbp-proof/{self.run}.txt"], capture_output=True, text=True).stdout.split()
                blob = lt[2] if len(lt) >= 3 else ""
        except (OSError, subprocess.SubprocessError):
            ok = False
        finally:
            if re.fullmatch(re.escape(self.base) + r"/fetch-mbp-[0-9]{8}-[0-9]{6}", tmp) and os.path.isdir(tmp):
                shutil.rmtree(tmp, ignore_errors=True)  # pasta que ESTE processo acabou de criar, com o nome validado acima
        self.check("(d) o branch aparece no mini (fetch raso num repositório de teste) com o sha do MBP e o arquivo com o conteúdo esperado",
                   ok and bool(sha) and got == sha and bool(want) and blob == want, f"fetch {'ok' if ok else 'FALHOU'} · {got[:12]} · blob {blob[:12]} (esperado {want[:12]})")

    def peek_nudge(self) -> None:
        self.still_free("o nudge")
        screen = self.out(self.prov("peek", SESSION, "300"))
        self.check("(a) peek mostra a tela da sessão (o claude no prompt, com o resultado dos passos)", bool(screen.strip()) and MARK in screen, f"{len(screen)} caracteres")
        n = self.prov("nudge", SESSION, stdin=NUDGE)
        self.check("(a) nudge entregue pelo provider", n.returncode == 0, self.out(n)[:160])
        seen = self.watch(NMARK, "(a) a sessão agiu sobre o nudge", 240)
        self.check("(a) a sessão respondeu ao nudge (rodou o comando pedido)", NMARK in seen)

    def tree(self) -> dict:
        return self.rpy(TREE, {"socket": SOCKET, "session": SESSION, "path_extra": PATHX}, timeout=60)

    def watchdog(self) -> None:
        self.still_free("a pausa")
        t0 = self.tree()
        rows0 = t0.get("rows") or []
        if "_erro" in t0 or not rows0:
            self.check("(b) li a árvore de processos da sessão antes da pausa", False, str(t0.get("_erro") or t0)[:200])
            return
        self.say("(b) árvore ANTES da pausa (pid ppid nice pri processo): " + " | ".join(f"{r['pid']} {r['ppid']} {r['ni']} {r['pri']} {r['comm'][:40]}" for r in rows0))
        if not self.check("(b) o vigia (biblioteca de presença de verdade) está de pé na árvore da sessão", bool(t0["watcher"]), "" if t0["watcher"] else "sem processo com PRESENCE_LIB_ONLY sob o painel"):
            return
        mark = f"origem=mbp-proof:{self.run}"
        p = self.rpy(PAUSE_PY, {"pause": PAUSE, "mark": mark, "mode": "on"})
        self.paused_by_us = "_erro" in p or bool(p.get("ok"))  # resposta perdida: a pausa pode ter sido criada; o "off" só tira arquivo com a marca desta rodada
        if not self.check("(b) pausa do Athos ligada (o arquivo gt-remote/PAUSE, com a marca desta rodada)", bool(p.get("ok")), str(p.get("why") or p.get("first") or p.get("_erro"))[:160]):
            return
        g = self.prov("gate", HOST, timeout=90)
        self.check("(b) com a pausa ligada o gate do provider recusa sessão nova", g.returncode == 1 and "paus" in self.out(g).lower(), self.out(g)[:160])
        end, last, ok, rows, why = time.time() + 60, {}, False, [], "a árvore não foi lida"
        while time.time() < end and not ok:
            time.sleep(min(2, POLL))
            last = self.tree()
            ok, rows, why = judge_tree(rows0, last.get("rows") or [], t0["watcher"])
        for pid, comm, n0, n1, p0, p1 in rows:
            self.say(f"(b) pid {pid:>6} {comm[:40]:40} nice {n0:>3} → {n1:>3}  pri {p0:>3} → {p1:>3}")
        self.check("(b) o vigia rebaixou a árvore da sessão (nice >= 19 em TODO processo comparável que tinha folga, e nenhum com a prioridade devolvida)", ok, why)
        alive = {r["pid"] for r in last.get("rows") or []}
        core = [r["pid"] for r in rows0 if f"--settings {BUNDLE}/city/settings.json" in r["comm"]]  # o claude e o shell que o lança; filho passageiro (git, sleep) some sem querer dizer nada
        gone = [pid for pid in core + [t0["pane"]] if pid not in alive]
        run = self.out(self.prov("is-running", SESSION))
        self.check("(b) a sessão NÃO foi morta (is-running true; o painel, o claude e o shell dele seguem vivos, os mesmos pids)", run == "true" and bool(core) and not gone,
                   f"is-running={run!r}, claude/shell {core}, sumiram {gone}" if core else "não achei o claude da sessão na árvore (nada a conferir)")
        off = self.rpy(PAUSE_PY, {"pause": PAUSE, "mark": mark, "mode": "off"})
        self.paused_by_us = not off.get("ok")
        self.check("(b) pausa desta rodada desligada", bool(off.get("ok")), str(off.get("why") or off.get("_erro"))[:160])
        time.sleep(2 * WATCH_CYCLE + 1)  # dois ciclos do vigia depois de a pausa sair: se ele fosse desfazer o rebaixamento, já teria feito
        t2 = self.tree()
        ok2, _, why2 = judge_tree(rows0, t2.get("rows") or [], t0["watcher"])
        self.check("(b) sem a pausa o rebaixamento NÃO volta a subir (continua >= 19)", ok2, why2)

    def gui_domain(self) -> None:
        """(f) `claude auth status` no domínio gráfico (ga-w7qwl1.1.8): a sessão nasceu num LaunchAgent de gui/<uid> (o login do claude está no Keychain da sessão gráfica; pelo ssh dá loggedIn false).
        Evidência lida NO MBP com a sessão de pé: agente carregado, o veredito que o PRÓPRIO agente gravou (`ok` = loggedIn true com rc 0, medido lá dentro), o plist em run/ e NÃO em ~/Library/LaunchAgents
        (esse sobreviveria a reboot e logout). Leitura que não responde reprova; o `auth status` pelo ssh é só contraste, dito no log."""
        label = AGENT_PFX + SESSION
        name = "(f) a sessão nasceu num LaunchAgent do domínio gráfico: agente carregado em gui/<uid>, veredito do agente `ok` (claude auth status com loggedIn true LÁ DENTRO), plist em run/ e fora de ~/Library/LaunchAgents"
        g = self.rpy(GUI, {"label": label, "run": BUNDLE + "/run", "home": MHOME, "claude": CLAUDE_BIN})
        if "_erro" in g:
            self.check(name, False, "não consegui ler o estado do agente no MBP: " + g["_erro"])
            return
        ok = g.get("loaded_rc") == 0 and g.get("res") == "ok" and g.get("plist_run") is True and g.get("plist_home") is False
        self.check(name, ok, f"launchctl print gui/<uid>/{label} rc {g.get('loaded_rc')} · veredito {g.get('res')!r} · plist em run/ {g.get('plist_run')} · plist em ~/Library/LaunchAgents {g.get('plist_home')}")
        self.say(f"contraste (informativo): `claude auth status` pelo ssh, fora do domínio gráfico = {g.get('ssh_auth')}")

    def multi(self) -> None:
        """(g) duas sessões abertas, parar a 1ª, a 2ª vive (ga-w7qwl1.2.4): o tmux do socket nasce DENTRO do job do agente da 1ª sessão, e o bootout desse agente não pode levar o servidor junto.
        Duas sessões LEVES (um `sleep`: não chamam a API, mas o agente do domínio gráfico exige loggedIn true para abrir qualquer sessão), abertas pelo provider; o estado é lido por ssh, direto no MBP, e não pelo que o provider diz de si. Roda depois de a sessão da prova
        sair (o teto do host é 2). As sessões abertas aqui são paradas em TODO caminho."""
        a, b = MULTI
        la, lb = AGENT_PFX + a, AGENT_PFX + b
        if SESSION in MULTI:
            self.check("(g) 2 sessões abertas, parar a 1ª, a 2ª vive", False, f"MBP_PROOF_SESSION {SESSION} colide com as sessões leves de (g) {MULTI}")
            return
        try:
            self.still_free("abrir as duas sessões leves de (g)")
        except Aborted as e:  # o Athos voltou, ou o veredito do gate não se lê, DEPOIS do stop da sessão da prova: (g) não foi medida, e "não medi" não é "passou": go() devolve 4 (INTERROMPIDA), como no resto da prova
            self.interrupted = True
            self.say(f"(g) não rodou: {e}")
            return
        except (OSError, subprocess.SubprocessError) as e:  # o gate não respondeu (prazo, ssh): não sei se o MBP está livre → (g) reprova como não medida; a exceção não sai daqui, senão finish() morre antes de CLEAN e do puxador
            self.check("(g) 2 sessões abertas, parar a 1ª, a 2ª vive: o gate do MBP não respondeu antes de abrir as sessões leves", False, f"{type(e).__name__}: {e}")
            return
        opened = []

        def snap() -> dict:
            return self.rpy(MSNAP, {"path_extra": PATHX, "socket": SOCKET, "labels": [la, lb]})

        def absent(rc) -> bool:  # `launchctl print` 113 = ausente, 112 = nem o domínio gui existe (nada vive nele); None/outro = NÃO provado
            return rc in (112, 113)
        try:
            for n in (a, b):
                opened.append(n)  # o provider marca o registro antes do ssh do start: se falhar no meio, o stop do fim limpa
                p = self.prov("start", n, stdin=json.dumps(light_request(n, self.wd)), timeout=120)
                if not self.check(f"(g) start da sessão leve {n} pelo provider", p.returncode == 0, self.out(p)[:300]):
                    self.refusal(f"(g) start da sessão leve {n}", p)
                    return
            s1 = snap()
            names1 = tmux_names(s1.get("tmux")) if "_erro" not in s1 else None
            self.check("(g) com as 2 sessões abertas o servidor do tmux lista as duas e os dois agentes estão carregados em gui/<uid>",
                       names1 == {a, b} and s1.get("labels", {}).get(la) == 0 and s1.get("labels", {}).get(lb) == 0,
                       s1["_erro"] if "_erro" in s1 else f"sessões {sorted(names1) if names1 is not None else 'ilegível'} · labels {s1.get('labels')}")
            p = self.prov("stop", a, timeout=120)
            if p.returncode == 0:
                opened.remove(a)  # parada de fato; se falhou, o `finally` tenta de novo
            self.check(f"(g) stop da 1ª sessão ({a}) pelo provider (o provider só sai 0 com o agente dela PROVADO ausente)", p.returncode == 0, self.out(p)[:300])
            s2 = snap()
            names2 = tmux_names(s2.get("tmux")) if "_erro" not in s2 else None
            run_b = self.out(self.prov("is-running", b))
            self.check("(g) parar a 1ª NÃO derruba a 2ª: o servidor do tmux (nascido no agente da 1ª) sobreviveu ao bootout dele, a 2ª sessão está de pé e o agente dela segue carregado; o da 1ª sumiu",
                       names2 == {b} and run_b == "true" and s2.get("labels", {}).get(lb) == 0 and absent(s2.get("labels", {}).get(la)),
                       s2["_erro"] if "_erro" in s2 else f"sessões {sorted(names2) if names2 is not None else 'ilegível'} · is-running {b} {run_b!r} · labels {s2.get('labels')}")
        except (OSError, subprocess.SubprocessError) as e:
            self.check("(g) 2 sessões abertas, parar a 1ª, a 2ª vive: execução sem interrupção", False, f"{type(e).__name__}: {e}")
        finally:
            for n in list(opened):  # o que sobrou aberto é parado aqui (stop é idempotente no provider); falha ao parar reprova, nunca fica calada
                try:
                    p = self.prov("stop", n, timeout=120)
                    self.check(f"(g) sessão leve {n} parada pelo provider", p.returncode == 0, self.out(p)[:200])
                except (OSError, subprocess.SubprocessError) as e:
                    self.check(f"(g) sessão leve {n} parada pelo provider", False, f"não consegui parar: {type(e).__name__}: {e}")
            s3 = snap()
            names3 = tmux_names(s3.get("tmux")) if "_erro" not in s3 else None
            self.check("(g) depois dos stops: nenhuma sessão, nenhum servidor do tmux respondendo e nenhum dos dois agentes carregado", names3 == set() and absent(s3.get("labels", {}).get(la)) and absent(s3.get("labels", {}).get(lb)),
                       s3["_erro"] if "_erro" in s3 else f"sessões {sorted(names3) if names3 is not None else 'ilegível'} · labels {s3.get('labels')}")

    def finish(self, aborted: str = "") -> None:
        if self.paused_by_us:
            off = self.rpy(PAUSE_PY, {"pause": PAUSE, "mark": f"origem=mbp-proof:{self.run}", "mode": "off"})
            self.say(f"pausa desta rodada removida no fim: {off}" if off.get("ok") else
                     f"ATENÇÃO: não consegui remover a pausa desta rodada ({off}); remova à mão: ssh {SSH_TARGET} rm {PAUSE}")
        if self.started:
            try:
                p = self.prov("stop", SESSION)
                self.check("(a) sessão parada pelo provider (o que ficou no MBP é conferido logo abaixo, direto por ssh)", p.returncode == 0, self.out(p)[:200])
            except (OSError, subprocess.SubprocessError) as e:
                self.check("(a) sessão parada pelo provider (o que ficou no MBP é conferido logo abaixo, direto por ssh)", False, f"não consegui parar: {type(e).__name__}: {e}")
            s = self.snap(self.wd)
            if "_erro" in s:
                self.check("(a) li o estado do MBP depois do stop", False, s["_erro"])
            else:
                # o tmux deixa o ARQUIVO do socket quando a última sessão morre e o servidor sai (medido, 3.7c): sem servidor respondendo ele é inerte e uma sessão nova sobe por cima
                clean = (tmux_state(s) == "livre" and [x for x in (s["run_dir"] or []) if not STOP_RE.fullmatch(x)] == [] and s["procs"] == [])  # a marca .stop do provider não é lançador: a limpeza a remove
                self.check("(a) o stop deixa o MBP limpo: nenhuma sessão e nenhum servidor do tmux respondendo, sem arquivo do lançador em run/, nenhum processo da sessão nem o vigia", clean,
                           f"tmux {s['tmux']} · socket {s['tmux_socket']} · run {s['run_dir']} · processos {s['procs']} · vigias de OUTRO home ignorados {s['procs_foreign']}")
                sw = self.rpy(SWEEP, {"roots": [self.wd, SPOOL, SHIMBIN, BUNDLE], "globs": [f"{MHOME}/.claude/projects/*{self.run}*"], "secret_rx": SECRET_RX, "forbidden": FORBIDDEN,
                                    "skip": {f"{BUNDLE}/manifest.json": [SECRET_KV]}})
                self.check("(d) varredura (antes de apagar a pasta de teste): nenhum segredo e nenhum arquivo de dado/credencial no clone, no spool, no atalho, no bundle nem na transcrição da sessão",
                           "_erro" not in sw and not sw["hits"] and not sw["forbidden"] and not sw["unverified"], f"{sw.get('scanned')} arquivos lidos · segredos {sw.get('hits')} · proibidos {sw.get('forbidden')} · sem verificar {sw.get('unverified')}" if "_erro" not in sw else sw["_erro"])
        if self.started and not self.interrupted:  # (g) só depois de a prova ter chegado ao start (`started` = pré-condições, atalho e clone passaram; `pre` já é gravado ANTES de elas serem julgadas, então não serve) e com o Athos fora; a sessão da prova já saiu, então o teto de 2 está livre
            self.multi()
        if self.a.delete_branch and self.url and self.sha:
            d = self.rsh(f"cd {shlex.quote(self.wd)} && git push origin --delete worker/{self.run}", timeout=120)
            self.say(f"branch worker/{self.run} apagado no origin: rc {d.returncode} {(d.stdout + d.stderr).decode('utf-8', 'replace').strip()[:160]}")
        q = subprocess.run([sys.executable, "-I", PUMP, "stop", "--host", HOST], capture_output=True, env=self.env, timeout=60)
        self.say(f"puxador do mini parado: rc {q.returncode} {self.out(q)[:120]}")
        if not self.a.keep and self.pre is not None:
            c = self.rpy(CLEAN, {"workdir": self.wd, "proofs": PROOFS, "home": MHOME, "bundle": BUNDLE, "socket": SOCKET, "stop_rx": STOP_RX, "zcomp_rx": ZCOMP_RX, "pre_zcomp": pre_zcomp(self.pre), **self.created})
            self.say(f"limpeza no MBP: {json.dumps(c, ensure_ascii=False)[:400]}")
            zr, ze = [x for x in c.get("removed", []) if x.startswith("zdot/")], [x for x in c.get("errors", []) if x.startswith("zdot/")]
            if zr or ze:  # linha própria: o relatório acima é cortado, e tirar um arquivo do bundle não pode ficar calado
                self.say(f"cache do zsh no bundle (artefato de runtime desta rodada): tirado {zr}" + (f" · NÃO tirado {ze}" if ze else ""))
            self.check("(a) pasta de teste, marca de confiança no ~/.claude.json e diretórios criados pela prova removidos", bool(c.get("ok")), json.dumps(c, ensure_ascii=False)[:200])
            post = self.snap(self.wd)
            self.compare(self.pre, post) if "_erro" not in post else self.check("(c)(d) varredura depois: li o estado do MBP", False, post["_erro"])  # sem leitura não há "nada novo"
        elif self.a.keep:
            self.say(f"--keep: a pasta de teste {self.wd} e a marca de confiança FICAM no MBP")

    def compare(self, pre: dict, post: dict) -> None:
        d = []
        for k in ("ssh_dir", "creds", "links", "client_conf", "shim_sha"):
            if pre[k] != post[k]:
                d.append(f"{k} mudou")
        for k in ("bundle", "shimbin"):
            if (pre["roots"][k] or {}).get("files") != (post["roots"][k] or {}).get("files"):
                d.append(f"{k} mudou")
        if any(v not in (None, []) for v in post["spool"].values()):  # as três pastas existem vazias depois de uma rodada (o cliente/puxador as criam) ou nem existem
            d.append(f"sobra no spool {post['spool']}")
        if post["bins"] != pre["bins"]:
            d.append("ferramentas no PATH mudaram")
        if post["proofs"] not in (None, []) or post["claude_json"]["trusted"] or not post["claude_json"]["ok"] or post["pause"] or (post["tmux_socket"] and not pre["tmux_socket"]) or post["run_dir"] not in (None, pre["run_dir"]):
            d.append(f"sobras: proof {post['proofs']} confiança {post['claude_json']['trusted']} pausa {post['pause']} socket {post['tmux_socket']} run {post['run_dir']}")
        top_new = sorted(set(post["gt_top"]) - set(pre["gt_top"]))
        if top_new:
            d.append(f"entradas novas em gt-remote: {top_new}")
        self.check("(c)(d) varredura depois: nada novo no MBP além do instalado (sem chave em ~/.ssh, sem credencial git/bd/Dolt nova, sem sobra de teste, bundle e atalho intactos)", not d,
                   "; ".join(d) or "ssh_dir, creds, bundle, shim-bin, spool, ferramentas e gt-remote iguais ao antes")

    def go(self) -> int:
        code = 0
        try:
            if not self.preconditions():
                self.say("NAO CONSEGUI começar: pré-condição não satisfeita")
                return 3
            if not self.shim_direct():
                self.say("NAO CONSEGUI começar: o atalho não chega ao mini")
                return 3
            if not self.prepare():
                self.say("NAO CONSEGUI começar: o MBP não preparou a pasta de teste (credencial do origin, clone ou ~/.claude.json)")
                return 3
            self.still_free("abrir a sessão")
            if self.start():
                self.gui_domain()
                screen = self.watch(MARK, "(e) a sessão rodou `claude` com o --settings do bundle até os 6 passos", self.a.timeout)
                if MARK in screen:
                    self.check("(e) a sessão rodou `claude` com o --settings do bundle e executou o prompt de partida até o fim", True)
                    time.sleep(min(5, POLL))
                    self.evidence()
                    self.peek_nudge()
                    self.watchdog()
                self.say("--- tela final ---\n" + self.out(self.prov("peek", SESSION, "60"))[-2000:])
        except Aborted as e:
            self.say(f"INTERROMPIDA: o MBP deixou de estar livre — {e}. Nada mais é medido; a sessão é parada.")
            self.interrupted = True
            code = 4
        except KeyboardInterrupt:  # SIGTERM/Ctrl-C: o operador pediu para parar → como o Aborted: nada novo abre no MBP (nem as sessões leves de (g)), a sessão é parada e o MBP limpo em finish(), e a saída é 4 (sem traceback)
            self.say("INTERROMPIDA: pediram para parar (SIGTERM/Ctrl-C). Nada mais é medido; a sessão é parada e o MBP limpo.")
            self.interrupted = True
            code = 4
        except (OSError, subprocess.SubprocessError) as e:
            self.check("execução até o fim sem interrupção", False, f"{type(e).__name__}: {e}")
        finally:
            self.finish()
        if self.interrupted:  # (g) roda dentro de finish() e também pode descobrir que o Athos voltou: INTERROMPIDA vale mais que PASSOU (a saída 4 já vem do except Aborted acima nos demais casos)
            code = code or 4
        bad = [n for n, ok in self.checks if not ok]
        self.say(f"MBP-PROOF {'PASSOU' if not bad and code == 0 else 'INTERROMPIDA' if code == 4 else 'FALHOU'}: {sum(ok for _, ok in self.checks)} de {len(self.checks)} provas" + (f"; faltou: {bad}" if bad else ""))
        return code or (1 if bad or not self.checks else 0)


def rsh(prog: str, stdin: bytes = b"", timeout: int = 120) -> subprocess.CompletedProcess:
    cm = os.path.join(os.path.expanduser("~"), ".ssh", "cm")
    opts = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3"]
    try:
        os.makedirs(cm, 0o700, exist_ok=True)
        opts += ["-o", "ControlMaster=auto", "-o", f"ControlPath={cm}/%C", "-o", "ControlPersist=600"]
    except OSError:
        pass
    return subprocess.run([SSH_BIN, *opts, SSH_TARGET, prog], input=stdin, capture_output=True, timeout=timeout)


# ---------------------------------------------------------------- plan / install
def cmd_plan(a: argparse.Namespace) -> int:
    run = new_run()
    wd = f"{PROOFS}/{run}"
    print("== bloco do host `mbp` (session-ssh.json DESTA prova; a config viva só tem o servidor)")
    if not os.environ.get("MBP_PROOF_SSH"):
        print("(o `ssh` abaixo é o nome do Tailscale: o plan não sonda a rede; `install --apply` e `e2e` perguntam ao scripts/mbp-host.sh, que só troca pela LAN .local se ela responder e o Tailscale não)")
    print(json.dumps({"default_host": HOST, "hosts": {HOST: host_block()}}, indent=1))
    print("== config do wrapper no mini\n" + json.dumps(wrapper_config(), indent=1))
    print("== config do cliente do atalho no MBP (ao lado do script)\n" + json.dumps(client_config()))
    env = dict(os.environ, GC_SSH_CONFIG="/dev/null")
    cfg = f"{CITY}/.gc/runtime/mbp-proof/session-ssh-plan.json"
    os.makedirs(os.path.dirname(cfg), 0o700, exist_ok=True)
    with open(cfg, "w") as f:
        json.dump({"default_host": HOST, "hosts": {HOST: host_block()}}, f)
    env["GC_SSH_CONFIG"] = cfg
    env["GC_EXEC_STATE_DIR"] = f"{CITY}/.gc/runtime/mbp-proof/state"
    p = subprocess.run([PROV, "--dry-run", "start", SESSION], input=json.dumps(start_request(a.bead, a.model, run, wd)).encode(), capture_output=True, env=env, timeout=60)
    print("== o que o provider faria no start (dry-run; nada conecta)")
    if p.returncode != 0:
        print(p.stdout.decode() + p.stderr.decode())
        return 1
    d = json.loads(p.stdout.decode())
    print(f"sessão {d['session']} ({d['session_kind']}) · would_refuse {d['would_refuse']} · work_dir {d['work_dir']}")
    print(f"comando: {d['command'][:600]}")
    print(f"env: {json.dumps(d['env'], sort_keys=True)}")
    print("lançador:\n  " + "\n  ".join(l[:200] for l in d["launcher"]))
    bad = []
    if d["would_refuse"]:
        bad.append("o provider recusaria: " + d["would_refuse"])
    # com session_env o provider reescreve `claude` para o caminho absoluto; qualquer outro começo = lançador de pool não reescrito
    if not d["command"].startswith(CLAUDE_BIN + " "):
        bad.append(f"o comando não começa em {CLAUDE_BIN} (o lançador de pool não foi reescrito)")
    if f"--settings {BUNDLE}/city/settings.json" not in d["command"]:
        bad.append("o --settings do city não aponta para o bundle do MBP")
    for b in bad:
        print("PROBLEMA:", b)
    return 1 if bad else 0


def tmux_state(s: dict) -> str:
    """livre | aberta | nao-sei, a partir do `tmux list-sessions` que o snap fez no MBP. É "livre" só com sessão nenhuma de fato (lista vazia, ou o texto de "sem servidor" /
    "sem socket" que o provider também trata assim); qualquer outra falha do tmux (versão, permissão, timeout, binário ausente) é "nao-sei", NUNCA "sem sessão"."""
    t = s.get("tmux") if "_erro" not in s else None
    if not isinstance(t, dict) or not isinstance(t.get("rc"), int) or not isinstance(t.get("out"), str):
        return "nao-sei"
    if t["rc"] == 0:
        return "aberta" if t["out"] else "livre"
    err = str(t.get("err"))
    if "no server running" in err or ("error connecting to" in err and "(No such file or directory)" in err):
        return "livre"
    return "nao-sei"


def cmd_install(a: argparse.Namespace) -> int:
    out = f"{CITY}/.gc/runtime/mbp-proof/bundle-out"
    stage_id = time.strftime("%Y%m%d%H%M%S", time.gmtime())
    role_dir = os.path.join(CITY, ".gc", "agents", "dogs", "gastown.dog-1")
    plan = [f"construir o bundle com o builder (--remote-root {BUNDLE} --remote-home {BUNDLE}/home, sem --skills, --guard-layer session: nada vai para o ~/.claude do MBP, o guarda sai em guard/ e no --settings da sessão; --session-path {':'.join(SESSION_PATH)}: o zdot do bundle) em {out} e conferi-lo aqui",
            f"enviar por tar/ssh para {MGT}/bundle.new.{stage_id}, conferir LÁ (verify + bundle_hash) e trocar por {BUNDLE} (a pasta run/ do provider é preservada)",
            f"instalar o cliente do atalho em {SHIMBIN} (bd, gc, gate-done → remote-shim; dolt → remote-shim, que o RECUSA) e remote-shim.json = {json.dumps(client_config())}",
            f"criar o spool {SPOOL} (0700) e levar remote-bundle-build.py para {MBIN}", f"gravar {WRAPPER_CFG} no mini (ausente → grava; igual a uma config anterior DESTA prova, byte a byte → troca; qualquer outra → o install recusa, sem tocar no MBP)"]
    print("\n".join(("" if a.apply else "[dry-run] ") + f"{i}. {x}" for i, x in enumerate(plan, 1)))
    if not a.apply:
        print("[dry-run] nada foi gravado nem conectado; repita com --apply (exige o MBP livre)")
        return 0
    pr = Proof.__new__(Proof)
    pr.a, pr.checks, pr.run = a, [], "install-" + stage_id
    pr.base = f"{CITY}/.gc/runtime/mbp-proof"
    os.makedirs(pr.base, 0o700, exist_ok=True)
    os.makedirs(f"{CITY}/.gc/logs", exist_ok=True)
    pr.f = open(f"{CITY}/.gc/logs/mbp-proof-install-{stage_id}.log", "a")
    pr.cfg_path = f"{pr.base}/session-ssh-install.json"
    with open(pr.cfg_path, "w") as f:
        json.dump({"default_host": HOST, "hosts": {HOST: host_block()}}, f)
    pr.env = dict(os.environ, GC_SSH_CONFIG=pr.cfg_path, GC_EXEC_STATE_DIR=f"{pr.base}/state", GC_SSH_HOST=HOST)
    ok, why = pr.free()
    pr.say(f"gate do MBP: {'livre' if ok else 'NÃO livre'} — {why}")
    if not ok:
        pr.say("NAO INSTALEI: o MBP precisa estar livre (Athos fora)")
        return 3
    s = pr.snap()
    ts = tmux_state(s)
    if ts != "livre":
        pr.say("NAO INSTALEI: " + (f"sessão aberta no socket do provider: {s['tmux']['out']}" if ts == "aberta" else f"não consegui saber se há sessão aberta no socket do provider ({s.get('_erro') or s.get('tmux')})"))
        return 3
    wc = wrapper_config_text(wrapper_config())
    prev = [wrapper_config_text(c) for c in previous_wrapper_configs()]
    try:
        have = open(WRAPPER_CFG).read() if os.path.exists(WRAPPER_CFG) else None
    except OSError as e:
        pr.say(f"NAO INSTALEI: {WRAPPER_CFG} existe e não consigo ler ({type(e).__name__}); confira à mão (não sobrescrevo) antes de repetir")
        return 1
    # três estados do arquivo vivo: ausente ou igual ao de agora → grava; igual, byte a byte, a uma config que ESTA ferramenta já gravou antes → sobe para a de agora; qualquer outra → recusa
    if have is not None and have != wc and have not in prev:
        pr.say(f"NAO INSTALEI: {WRAPPER_CFG} já existe e é diferente do que a prova grava (e de qualquer config anterior dela); confira à mão (não sobrescrevo) antes de repetir")
        return 1
    if have is not None and have != wc:
        pr.say(f"{WRAPPER_CFG} é a config anterior desta prova (byte a byte): será trocada pela de agora no fim do install")
    steps = [[sys.executable, "-I", BUILDER, "build", "--city", CITY, "--claude-home", os.path.expanduser("~/.claude"), "--role", "dog", "--role-dir", role_dir,
              "--remote-root", BUNDLE, "--remote-home", BUNDLE + "/home", "--session-path", ":".join(SESSION_PATH),
              "--guard-layer", "session", "--out", out],
             [sys.executable, "-I", BUILDER, "verify", out]]
    for st in steps:
        r = subprocess.run(st, capture_output=True, text=True)
        pr.say(f"{os.path.basename(st[2])} {st[3]}: rc {r.returncode} {(r.stdout + r.stderr).strip()[-200:]}")
        if r.returncode != 0:
            return 1
    with open(os.path.join(out, "manifest.json")) as f:
        want = json.load(f)["bundle_hash"]
    stage = f"{MGT}/bundle.new.{stage_id}"
    q = shlex.quote
    r = pr.rsh(f"umask 022; mkdir -p {q(MBIN)} {q(stage)} && chmod 700 {q(MGT)}")
    if r.returncode != 0:
        pr.say(f"mkdir no MBP saiu {r.returncode}: {r.stderr.decode()[:160]}")
        return 1
    tar = subprocess.Popen(["tar", "-C", out, "-cf", "-", "."], stdout=subprocess.PIPE, env=dict(os.environ, COPYFILE_DISABLE="1"))
    x = pr.rsh(f"tar -C {q(stage)} -xf -", tar.stdout.read(), 300)
    tar.wait()
    if tar.returncode != 0 or x.returncode != 0:
        pr.say(f"envio do bundle falhou: tar {tar.returncode}, destino {x.returncode} {x.stderr.decode()[:160]}")
        return 1
    with open(BUILDER, "rb") as f:
        r = pr.rsh(f"cat > {q(MBIN + '/remote-bundle-build.py')} && chmod 755 {q(MBIN + '/remote-bundle-build.py')}", f.read())
    if r.returncode != 0:  # senão um builder velho que já esteja lá conferiria o bundle novo
        pr.say(f"envio do builder para {MBIN} saiu {r.returncode}: {r.stderr.decode()[:160]}; a pasta {stage} FICA para inspeção")
        return 1
    v = pr.rsh(f"python3 -I {q(MBIN + '/remote-bundle-build.py')} verify {q(stage)} && python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[\"bundle_hash\"])' {q(stage + '/manifest.json')}")
    got = v.stdout.decode().strip()
    if v.returncode != 0 or got != want:
        pr.say(f"verify NO MBP reprovou (rc {v.returncode}, hash {got[:12]} vs {want[:12]}): {v.stderr.decode()[:200]}; a pasta {stage} FICA para inspeção")
        return 1
    if not pr.clear_markers():  # a troca leva run/ junto, e o verify do bundle novo conta qualquer arquivo de lá como sobra: a marca .stop de sessão de teste que o provider deixou (e2e --keep, rodada morta antes da limpeza) reprovaria o (e)
        pr.say(f"NAO INSTALEI: não consegui limpar as marcas .stop de run/; a pasta {stage} FICA para inspeção")
        return 1
    swap = (f"set -e; B={q(BUNDLE)}; N={q(stage)}; O={q(MGT)}/bundle.old.{stage_id}\n"
            f'[ ! -d "$B/run" ] || mv "$B/run" "$N/run"\n[ ! -e "$B" ] || mv "$B" "$O"\nmv "$N" "$B"\n[ ! -d "$O" ] || find "$O" -delete\n')
    r = pr.rsh(swap)
    if r.returncode != 0:
        pr.say(f"troca do bundle saiu {r.returncode}: {r.stderr.decode()[:200]}")
        return 1
    v = pr.rsh(f"python3 -I {q(MBIN + '/remote-bundle-build.py')} verify {q(BUNDLE)}")
    pr.check("(e) bundle instalado em gt-remote/bundle e conferido NO MBP", v.returncode == 0, v.stderr.decode()[:200])
    with open(SHIM_CLIENT, "rb") as f:
        r = pr.rsh(f"mkdir -p {q(SHIMBIN)} && t=$(mktemp) && cat > \"$t\" && python3 -I \"$t\" install --bin-dir {q(SHIMBIN)} --refuse-dolt --apply; rc=$?; rm -f \"$t\"; exit $rc", f.read())
    pr.say(f"cliente do atalho: rc {r.returncode} {(r.stdout + r.stderr).decode()[-200:]}")
    r2 = pr.rsh(f"printf %s {q(json.dumps(client_config()))} > {q(SHIMBIN + '/remote-shim.json')} && mkdir -p {q(SPOOL)} && chmod 700 {q(SPOOL)}")
    pr.say(f"remote-shim.json + spool: rc {r2.returncode}")
    os.makedirs(os.path.dirname(WRAPPER_CFG), exist_ok=True)
    with open(WRAPPER_CFG, "w") as f:
        f.write(wc)
    s = pr.snap()
    pr.check("cliente do atalho em shim-bin igual ao do repositório, links bd/gc/gate-done/dolt e config da puxada", r.returncode == 0 and r2.returncode == 0 and "_erro" not in s
             and s["shim_sha"] == sha256_file(SHIM_CLIENT) and all(v == "remote-shim" for v in s["links"].values()) and s["client_conf"] == client_config() and s["spool_mode"] == "0o700")
    bad = [n for n, ok in pr.checks if not ok]
    pr.say(f"INSTALAÇÃO {'OK' if not bad else 'COM FALHA: ' + str(bad)}; bundle_hash {want[:12]}")
    return 1 if bad else 0


def _arg(rx: str, what: str):
    def check(v: str) -> str:
        if not re.fullmatch(rx, v):
            raise argparse.ArgumentTypeError(f"{what} inválido: {v!r}")
        return v
    return check


def needs_host(a: argparse.Namespace) -> bool:
    """Só `e2e` e `install --apply` falam com o MBP; `plan` e `install` sem --apply não conectam, então não resolvem (nem sondam) o host (ga-bmmxka)."""
    return a.cmd == "e2e" or (a.cmd == "install" and bool(a.apply))


def main(argv: list) -> int:
    ap = argparse.ArgumentParser(prog="mbp-proof", description=__doc__.split("\n")[1])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("plan", "e2e"):
        p = sub.add_parser(name)
        p.add_argument("--bead", default="ga-w7qwl1.1", type=_arg(BEAD_RE.pattern, "id de bead"))
        p.add_argument("--model", default="haiku", type=_arg(r"[A-Za-z0-9._-]{1,40}", "modelo"))
        if name == "e2e":
            p.add_argument("--timeout", type=int, default=900)
            p.add_argument("--log", default="")
            p.add_argument("--keep", action="store_true", help="não apaga a pasta de teste nem a marca de confiança no MBP")
            p.add_argument("--delete-branch", action="store_true", help="apaga worker/<rodada> no origin no fim (padrão: fica)")
            p.add_argument("--repo-url", default="", type=_arg(r"(https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|git@github\.com:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|file:///[A-Za-z0-9_./-]+)|", "url do origin"))
    i = sub.add_parser("install")
    i.add_argument("--apply", action="store_true")
    a = ap.parse_args(argv)
    if not SESSION_RE.fullmatch(SESSION):
        ap.error(f"MBP_PROOF_SESSION inválido: {SESSION!r} (remote-test-remote-mbp-<n>)")
    if a.cmd == "e2e" and not 5 <= a.timeout <= 3600:
        ap.error("--timeout vai de 5 a 3600")
    if needs_host(a):
        resolve_ssh_target()
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    return {"plan": cmd_plan, "install": cmd_install, "e2e": lambda x: Proof(x).go()}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
