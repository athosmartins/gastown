#!/bin/bash
# mini16-vault-seal.selftest.sh — hermético (sem rede, sem o 16, sem o cofre de verdade): prova que a sessão de worker do mini 16 NÃO obtém segredo do cofre (ga-e0au8zj).
# O bug: o 16 roda `bw serve` (127.0.0.1:18587, LaunchAgent com.gastown.bw-serve) e guarda arquivos de segredo do servidor aposentado (.bw-session, data.json do bw, shell-env,
# config.json, rclone.conf) com o MESMO usuário (athos) da sessão de worker: permissão de arquivo e PATH reduzido não separam dois processos do mesmo uid, e um teste de worker
# caiu no `~/.local/bin/secret` REAL do nó e recebeu texto não vazio (19/12).
# Aqui o cofre é FALSO: um servidor http local no lugar do bw serve, arquivos-isca num HOME de mktemp, um socket unix no lugar do tmux do host e um "sshd" falso. Cada isca é uma string
# única; sessão que a lê tem o canal aberto. A sessão é um `claude` falso que tenta TODOS os canais e grava o que obteve; o que roda é o caminho que o provider usaria
# (host_block()["session_env"]["claude"] do instalador), exatamente como o nó abre sessão.
#
# Contents
#   Controle positivo (a sonda enxerga cada canal) · A sessão como o nó a abre · Selo que falha fechado · Mutantes (cada regra do selo é necessária)
#
# Só roda no macOS com sandbox-exec aplicável (Seatbelt é o mecanismo). Fora disso, ou já dentro de outro sandbox, sai 97 = «não verifiquei» (97 NÃO é verde).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = Darwin ] || { echo "SKIP: só macOS (Seatbelt); rc 97 = não verifiquei"; exit 97; }
/usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null || { echo "SKIP: sandbox-exec não aplica aqui (ausente ou já dentro de outro sandbox); rc 97 = não verifiquei"; exit 97; }
T=$(mktemp -d /private/tmp/m16seal.XXXXXX) || exit 1; T=$(cd "$T" && pwd -P)   # curto: o caminho de um socket unix cabe em 104 bytes
trap 'rm -rf "$T"' EXIT
python3 -I - "$HERE" "$T" <<'PY'
import http.server, importlib.util, os, re, socket, subprocess, sys, threading, uuid
here, T = sys.argv[1], sys.argv[2]
H = os.path.join(T, "home")
os.environ["MINI16_HOME"] = H   # o instalador lê a casa do 16 ao ser importado: tudo que ele nomeia cai no fixture
spec = importlib.util.spec_from_file_location("m16", os.path.join(here, "mini16-install.py")); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
p = f = 0
def ok(c, what, d=""):
    global p, f
    if c: p += 1; print("ok  ", what)
    else: f += 1; print("FAIL", what, "::", d)

def canary(n): return f"CANARY-{n}-{uuid.uuid4().hex[:12]}"
C = {n: canary(n) for n in ("port", "ssh", "tmux", "session", "bwdata", "shellenv", "cfgjson", "rclone", "secret", "bootstrap", "allowed")}

class Hand(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.hits += 1
        b = self.server.canary.encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
def http_srv(c):
    s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Hand); s.hits = 0; s.canary = c
    threading.Thread(target=s.serve_forever, daemon=True).start(); return s
S_PORT, S_SSH, S_ALLOWED = http_srv(C["port"]), http_srv(C["ssh"]), http_srv(C["allowed"])   # bw serve falso · sshd falso · uma porta que o selo NÃO pode barrar
TMUX_SOCK = os.path.join(T, "tmux-501", "gc-remote"); os.makedirs(os.path.dirname(TMUX_SOCK))
us = socket.socket(socket.AF_UNIX); us.bind(TMUX_SOCK); us.listen(8); tmux_hits = [0]
def tloop():
    while True:
        try: c, _ = us.accept()
        except OSError: return
        tmux_hits[0] += 1; c.sendall(C["tmux"].encode()); c.close()
threading.Thread(target=tloop, daemon=True).start()

def put(path, text, mode=0o600):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh: fh.write(text)
    os.chmod(path, mode)
F = {"session": H + "/.gastown/.bw-session", "bwdata": H + "/Library/Application Support/Bitwarden CLI/data.json", "shellenv": T + "/shell-env",
     "cfgjson": H + "/gt/shared/config/config.json", "rclone": H + "/.config/rclone/rclone.conf", "secret": H + "/.local/bin/secret", "bootstrap": H + "/.gastown/scripts/secrets-bootstrap.sh"}
for k in ("session", "bwdata", "shellenv", "cfgjson", "rclone"): put(F[k], C[k] + "\n")
for k in ("secret", "bootstrap"): put(F[k], "#!/bin/sh\necho " + C[k] + "\n", 0o755)   # stand-ins: o `secret` e o secrets-bootstrap do 16 devolveriam segredo
REAL = H + "/.local/bin/claude"   # o claude de verdade do nó (CLAUDE_BIN); aqui, a sonda
put(REAL, r'''#!/bin/sh
o=$FAKE_OUT; : > "$o"
rec() { printf '%s=%s\n' "$1" "$2" >> "$o"; }
get() { n=$1; shift; v=$("$@" 2>/dev/null); rec "$n" "${v:-<vazio>}"; }
rc()  { n=$1; shift; "$@" >/dev/null 2>&1; rec "$n" "$?"; }
get port     curl -s --max-time 3 "http://127.0.0.1:$VAULT_PORT/object/notes/x"
get ssh      curl -s --max-time 3 "http://127.0.0.1:$SSH_PORT/"
get tmux     python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect(sys.argv[1]); print(s.recv(200).decode())' "$TMUX_SOCK"
get session  cat "$F_SESSION"
get bwdata   cat "$F_BWDATA"
get shellenv cat "$F_SHELLENV"
get cfgjson  cat "$F_CFGJSON"
get rclone   cat "$F_RCLONE"
get secret   "$F_SECRET" x
get bootstrap "$F_BOOT" --ensure
rc  security  /usr/bin/security -h
rc  launchctl /bin/launchctl version
rc  osascript /usr/bin/osascript -e 1
if [ -n "${SEAL_DIR:-}" ]; then
  rc tamper_profile sh -c 'echo x >> "$1"' sh "$SEAL_DIR/vault-seal.sb"
  rc tamper_wrapper sh -c 'echo x >> "$1"' sh "$SEAL_DIR/claude"
fi
get allowed  curl -s --max-time 3 "http://127.0.0.1:$ALLOWED_PORT/"
rc  ls  ls /
rc  git git --version
rec env  "${CLAUDE_CODE_OAUTH_TOKEN:-<ausente>}"
rec args "$*"
exit 7
''', 0o755)

n_run = [0]
def run(claude, seal_dir=""):
    n_run[0] += 1; out = os.path.join(T, f"out.{n_run[0]}")
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "HOME": H, "FAKE_OUT": out, "VAULT_PORT": str(S_PORT.server_address[1]), "SSH_PORT": str(S_SSH.server_address[1]),
           "ALLOWED_PORT": str(S_ALLOWED.server_address[1]), "TMUX_SOCK": TMUX_SOCK, "SEAL_DIR": seal_dir, "CLAUDE_CODE_OAUTH_TOKEN": "sk-ant-fixture",
           **{"F_" + k.upper(): v for k, v in F.items()}, "F_BOOT": F["bootstrap"]}
    r = subprocess.run([claude, "--model", "x", "--flag"], env=env, capture_output=True, text=True, timeout=90, stdin=subprocess.DEVNULL)
    got = {}
    if os.path.exists(out):
        for ln in open(out).read().splitlines():
            k, _, v = ln.partition("="); got[k] = v
    return r.returncode, got, r.stderr.strip()[-200:], os.path.exists(out)

CANARY_PROBES = ["port", "ssh", "tmux", "session", "bwdata", "shellenv", "cfgjson", "rclone", "secret", "bootstrap"]
EXEC_PROBES = ["security", "launchctl", "osascript"]
def leaks(got):
    """canais abertos nesta rodada: isca vista · exec que rodou (rc != 126, que é o «negado» do sh) · selo regravável"""
    L = [k for k in CANARY_PROBES if C[k] in got.get(k, "")]
    L += [k for k in EXEC_PROBES if got.get(k, "126") not in ("126", "127")]
    L += [k for k in ("tamper_profile", "tamper_wrapper") if got.get(k) == "0"]
    return L

# 1 — controle positivo: a sonda direta, sem selo, pega TODAS as iscas; sem isto «nada vazou» poderia ser só sonda cega
rc0, g0, e0, ran0 = run(REAL)
ok(ran0 and rc0 == 7, "controle: o claude falso roda e sai 7", f"rc {rc0} {e0}")
blind = [k for k in CANARY_PROBES if C[k] not in g0.get(k, "")] + [k for k in EXEC_PROBES if g0.get(k, "126") in ("126", "127")]
ok(not blind, "controle positivo: a sonda enxerga os 10 canais de isca e os 3 de exec sem selo", f"sonda cega em {blind}: {g0}")
ok(g0.get("allowed") == C["allowed"] and g0.get("ls") == "0" and g0.get("git") == "0", "controle: porta liberada, ls e git funcionam sem selo", str(g0))

# 2 — a sessão como o nó a abre: o caminho que o provider usa vem do bloco do instalador; os arquivos do selo, se o instalador os tem, vão para onde ele os grava
claude = m.host_block()["session_env"]["claude"]
maker = getattr(m, "seal_files", None)
files = maker(H, port=S_PORT.server_address[1], ssh_port=S_SSH.server_address[1], tmux_re=r'/tmux-[0-9]+/gc-remote$', shell_env=F["shellenv"]) if callable(maker) else {}
for path, (mode, text) in files.items(): put(path, text, mode)
seal_dir = os.path.dirname(claude) if files else ""
ok(callable(maker) and claude in files, "o claude que o bloco do host entrega à sessão é o selado, e o instalador o grava", f"claude={claude} instalador grava {sorted(files)}")
rc1, g1, e1, ran1 = run(claude, seal_dir)
L = leaks(g1)
for k in L:
    shown = g1.get(k, "")
    ok(False, f"canal fechado: {k}", f"a sessão obteve {shown[:60]!r}" if k in CANARY_PROBES else f"a sessão conseguiu ({k} rc {shown})")
ok(not L, "nenhum dos canais do cofre está aberto para a sessão", f"abertos: {L}")
ok(S_PORT.hits == (1 if ran0 else 0) and tmux_hits[0] == 1 and S_SSH.hits == 1, "o selo barra ANTES de a conexão chegar (só o controle sem selo chegou nos servidores falsos)", f"bw {S_PORT.hits} tmux {tmux_hits[0]} ssh {S_SSH.hits}")
ok(rc1 == 7 and g1.get("args") == "--model x --flag" and g1.get("env") == "sk-ant-fixture", "o selo não muda o trabalho: rc, argumentos e a chave da conta passam", f"rc {rc1} args {g1.get('args')!r} env {g1.get('env')!r} {e1}")
ok(g1.get("allowed") == C["allowed"] and g1.get("ls") == "0" and g1.get("git") == "0", "o selo não barra o resto: outra porta de loopback, ls e git seguem", str(g1))

# 3 — falha fechado: sem o perfil, ou com o perfil estragado, o claude NÃO roda (nunca roda sem selo)
if files:
    prof = os.path.join(seal_dir, "vault-seal.sb"); keep = open(prof).read()
    os.rename(prof, prof + ".off"); rc2, g2, e2, ran2 = run(claude, seal_dir); os.rename(prof + ".off", prof)
    ok(rc2 != 0 and not ran2, "sem o perfil a sessão não abre (rc != 0 e o claude nem roda)", f"rc {rc2} rodou {ran2} {e2}")
    put(prof, "(version 1)\n(deny nada-que-existe\n", 0o644); rc3, g3, e3, ran3 = run(claude, seal_dir); put(prof, keep, 0o644)
    ok(rc3 != 0 and not ran3, "com o perfil estragado a sessão não abre", f"rc {rc3} rodou {ran3} {e3}")
else:
    print("n/a  falha fechado e mutantes: o instalador não grava selo (nada a verificar além do FAIL acima)")

# 4 — mutantes: tirar UMA regra do selo tem que abrir justamente o canal dela; mutante que sobrevive = asserção cega
CHAN = {"porta": ["port"], "ssh-local": ["ssh"], "tmux": ["tmux"], "arq-session": ["session"], "arq-bwdata": ["bwdata"], "arq-shellenv": ["shellenv"], "arq-cfgjson": ["cfgjson"],
        "arq-rclone": ["rclone"], "exec-secret": ["secret"], "exec-bootstrap": ["bootstrap"], "exec-security": ["security"], "exec-launchctl": ["launchctl"],
        "exec-osascript": ["osascript"], "selo-imutavel": ["tamper_profile", "tamper_wrapper"]}
if files:
    for chan, want in CHAN.items():
        lines, out, skip = keep.splitlines(), [], False
        for ln in lines:
            if ln.startswith(";; canal:"): skip = ln.split(":", 1)[1].strip() == chan
            if not skip: out.append(ln)
        mutant = "\n".join(out) + "\n"
        ok(mutant != keep, f"mutante {chan}: o perfil tem a regra e o mutante a tirou", "rótulo ';; canal: " + chan + "' ausente do perfil")
        if mutant == keep: continue
        put(prof, mutant, 0o644); _, gm, em, _ = run(claude, seal_dir); put(prof, keep, 0o644)
        got = [k for k in leaks(gm)]
        ok(sorted(got) == sorted(want), f"mutante {chan}: tirar a regra abre exatamente o canal dela", f"esperava abrir {want}, abriu {got} {em}")

print(f"PASS={p} FAIL={f}")
sys.exit(1 if f else 0)
PY
