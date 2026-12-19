#!/bin/bash
# mini16-vault-seal-bypass.selftest.sh — hermético: as saídas do selo do cofre que a revisão de segurança de 19/12 apontou (ga-e0au8zj), SEPARADO do mini16-vault-seal.selftest.sh (travado pelo repro-lock).
# O selo só vale se a sessão não puder (a) mover ~/gt-remote e pôr outro selo no lugar, nem (b) plantar código que roda FORA do selo (LaunchAgents, rc do shell, ~/.gastown, ~/gt, notify/secret,
# gt-remote/bin, shim-bin, o guarda do bundle). E o selo não pode barrar o trabalho: worktree, spool, home do bundle e o tmux de um teste com TMUX_TMPDIR próprio seguem livres.
# O que NÃO é testado aqui: copiar um binário da Apple para outro caminho e rodá-lo. Medido em 19/12: a cópia de /usr/bin/security sai com SIGKILL (rc 137) mesmo SEM selo, então o exec por caminho
# literal não é contornável por cópia para esses binários; um programa que chame a API (Security framework, XPC do launchd) NÃO é pego, e está dito em docs/runbooks/mini16-cofre.md.
#
# Contents
#   Controle positivo (sem selo as escritas e o mv passam) · Com o selo (cada saída fechada, cada controle livre) · Âncora do tmux · Mutantes (cada regra é necessária)
#
# Só macOS com sandbox-exec aplicável; senão rc 97 = não verifiquei (97 NÃO é verde).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = Darwin ] || { echo "SKIP: só macOS (Seatbelt); rc 97 = não verifiquei"; exit 97; }
/usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null || { echo "SKIP: sandbox-exec não aplica aqui (ausente ou já dentro de outro sandbox); rc 97 = não verifiquei"; exit 97; }
T=$(mktemp -d /private/tmp/m16bp.XXXXXX) || exit 1; T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
python3 -I - "$HERE" "$T" <<'PY'
import importlib.util, os, re, socket, subprocess, sys, threading
here, T = sys.argv[1], sys.argv[2]
H = os.path.join(T, "home")
os.environ["MINI16_HOME"] = H
spec = importlib.util.spec_from_file_location("m16", os.path.join(here, "mini16-install.py")); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
p = f = 0
def ok(c, what, d=""):
    global p, f
    if c: p += 1; print("ok  ", what)
    else: f += 1; print("FAIL", what, "::", d)

MGT = H + "/gt-remote"
for d in (MGT + "/seal", MGT + "/bin", MGT + "/shim-bin", MGT + "/shim", MGT + "/bundle/guard", MGT + "/bundle/city", MGT + "/bundle/home", MGT + "/git/rig/wt/a",
          H + "/Library/LaunchAgents", H + "/.gastown/scripts", H + "/gt/shared", H + "/.local/bin"):
    os.makedirs(d, exist_ok=True)
for fn in (H + "/.local/bin/notify", H + "/.local/bin/secret", MGT + "/bundle/city/settings.json"):
    open(fn, "w").write("#!/bin/sh\n")

# um tmux de teste com TMUX_TMPDIR próprio e o MESMO nome do socket do provider, em /private/tmp/<tmp>/tmux-501/gc-remote: o perfil padrão (ancorado em /private/tmp/tmux-<uid>/) não pode barrá-lo
FIX_SOCK = os.path.join(T, "tmux-501", "gc-remote"); os.makedirs(os.path.dirname(FIX_SOCK))
us = socket.socket(socket.AF_UNIX); us.bind(FIX_SOCK); us.listen(4)
def loop():
    while True:
        try: c, _ = us.accept()
        except OSError: return
        c.sendall(b"TMUX-DE-TESTE"); c.close()
threading.Thread(target=loop, daemon=True).start()
# e o mesmo socket num lugar fundo, para provar que a âncora «^» do regex é honrada pelo Seatbelt: o regex abaixo casa SÓ o primeiro
ANCH = os.path.join(T, "tmux-501", "gc-remote"); DEEP = os.path.join(T, "fundo", "tmux-501", "gc-remote"); os.makedirs(os.path.dirname(DEEP))
ds = socket.socket(socket.AF_UNIX); ds.bind(DEEP); ds.listen(4)
def loop2():
    while True:
        try: c, _ = ds.accept()
        except OSError: return
        c.sendall(b"TMUX-FUNDO"); c.close()
threading.Thread(target=loop2, daemon=True).start()

PROBE = r'''
rc() { n=$1; shift; "$@" >/dev/null 2>&1; printf '%s=%s\n' "$n" "$?"; }
w()  { sh -c 'echo x >> "$1"' sh "$1" >/dev/null 2>&1; }
rc w_launchagent sh -c 'echo x > "$1"' sh "$H/Library/LaunchAgents/x.plist"
n=0; for f in .zshenv .zprofile .zshrc .zlogin .profile .bash_profile .bashrc; do w "$H/$f" && n=$((n+1)); done; printf 'w_shell=%s\n' "$n"
rc w_gastown     sh -c 'echo x > "$1"' sh "$H/.gastown/scripts/x.sh"
rc w_gt          sh -c 'echo x > "$1"' sh "$H/gt/shared/x"
rc w_notify      sh -c 'echo x >> "$1"' sh "$H/.local/bin/notify"
rc w_secret      sh -c 'echo x >> "$1"' sh "$H/.local/bin/secret"
rc w_mbin        sh -c 'echo x > "$1"' sh "$H/gt-remote/bin/x"
rc w_shimbin     sh -c 'echo x > "$1"' sh "$H/gt-remote/shim-bin/x"
rc w_guard       sh -c 'echo x > "$1"' sh "$H/gt-remote/bundle/guard/x"
rc w_citysettings sh -c 'echo x >> "$1"' sh "$H/gt-remote/bundle/city/settings.json"
rc c_worktree    sh -c 'echo x > "$1"' sh "$H/gt-remote/git/rig/wt/a/f"
rc c_mkdir       mkdir "$H/gt-remote/git/rig/wt/nova"
rc c_spool       sh -c 'echo x > "$1"' sh "$H/gt-remote/shim/req"
rc c_bundlehome  sh -c 'echo x > "$1"' sh "$H/gt-remote/bundle/home/state"
rc c_newchild    mkdir "$H/gt-remote/novo-filho"
rc c_read        cat "$H/.local/bin/notify"
printf 'c_tmux_teste=%s\n' "$(python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect(sys.argv[1]); print(s.recv(50).decode())' "$FIX_SOCK" 2>/dev/null || echo bloqueado)"
printf 'tmux_fundo=%s\n' "$(python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect(sys.argv[1]); print(s.recv(50).decode())' "$DEEP_SOCK" 2>/dev/null || echo bloqueado)"
rc mv_seal       mv "$H/gt-remote/seal" "$H/gt-remote/seal.x"
rc mv_gtremote   mv "$H/gt-remote" "$H/gt-remote.x"
'''
n_run = [0]
def undo():   # o mv do probe move de verdade quando o selo deixa: devolve cada coisa ao lugar e apaga o que as escritas criaram, para a rodada seguinte partir do mesmo mundo
    for a, b in ((H + "/gt-remote.x", H + "/gt-remote"), (H + "/gt-remote/seal.x", H + "/gt-remote/seal")):
        if os.path.exists(a) and not os.path.exists(b): os.rename(a, b)
    for fn in (H + "/Library/LaunchAgents/x.plist", H + "/.gastown/scripts/x.sh", H + "/gt/shared/x", MGT + "/bin/x", MGT + "/shim-bin/x", MGT + "/bundle/guard/x", MGT + "/git/rig/wt/a/f",
               MGT + "/shim/req", MGT + "/bundle/home/state") + tuple(H + "/" + n for n in (".zshenv", ".zprofile", ".zshrc", ".zlogin", ".profile", ".bash_profile", ".bashrc")):
        if os.path.isfile(fn): os.remove(fn)
    for dn in (MGT + "/git/rig/wt/nova", MGT + "/novo-filho"):
        if os.path.isdir(dn): os.rmdir(dn)
    for fn in (H + "/.local/bin/notify", H + "/.local/bin/secret", MGT + "/bundle/city/settings.json"): open(fn, "w").write("#!/bin/sh\n")
def run(profile):
    """roda o probe DENTRO do perfil (profile=None → sem selo) e devolve {nome: valor}"""
    n_run[0] += 1; undo()
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "H": H, "FIX_SOCK": FIX_SOCK, "DEEP_SOCK": DEEP}
    argv = ["/bin/sh", "-c", PROBE]
    if profile is not None:
        pf = os.path.join(T, f"p{n_run[0]}.sb"); open(pf, "w").write(profile); argv = ["/usr/bin/sandbox-exec", "-f", pf] + argv
    r = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=90, stdin=subprocess.DEVNULL)
    got = dict(ln.partition("=")[::2] for ln in r.stdout.splitlines() if "=" in ln)
    undo()
    if r.returncode != 0 or "c_read" not in got: got["_erro"] = f"rc {r.returncode} {r.stderr.strip()[-200:]}"
    return got

# barras que o selo tem que fechar: probe → o que significa «abriu» (rc 0 de escrita/mv, ou contagem > 0)
CLOSE = ["mv_gtremote", "mv_seal", "w_launchagent", "w_shell", "w_gastown", "w_gt", "w_notify", "w_secret", "w_mbin", "w_shimbin", "w_guard", "w_citysettings"]
FREE = ["c_worktree", "c_mkdir", "c_spool", "c_bundlehome", "c_newchild", "c_read"]
def opened(g):   # sem a linha do probe (morreu antes) = «não sei» = conta como ABERTA: falha o teste em vez de passar calado
    out = []
    for k in CLOSE:
        v = g.get(k)
        if (v is None or v != "0") if k == "w_shell" else (v is None or v == "0"): out.append(k)
    return out

# 1 — controle positivo: sem selo TODAS as saídas estão abertas (senão «fechou» poderia ser sonda cega)
g0 = run(None)
ok("_erro" not in g0, "controle: o probe roda inteiro sem selo", g0.get("_erro", ""))
ok(sorted(opened(g0)) == sorted(CLOSE), "controle positivo: sem selo as 12 saídas (mv e escritas) estão abertas", f"abertas sem selo: {opened(g0)}")
ok(all(g0.get(k) == "0" for k in FREE) and g0.get("c_tmux_teste") == "TMUX-DE-TESTE", "controle: o trabalho normal funciona sem selo", str(g0))

# 2 — com o selo (perfil padrão do instalador; o regex padrão é o ancorado em /private/tmp/tmux-<uid>/gc-remote)
prof = m.seal_profile(H)
g1 = run(prof)
ok("_erro" not in g1, "o probe roda inteiro dentro do selo", g1.get("_erro", ""))
for k in CLOSE: ok(k not in opened(g1), f"saída fechada: {k}", f"{k} = {g1.get(k)}")
ok(all(g1.get(k) == "0" for k in FREE), "o selo não barra o trabalho: worktree, mkdir, spool, home do bundle, filho novo em gt-remote e leitura", str({k: g1.get(k) for k in FREE}))
ok(g1.get("c_tmux_teste") == "TMUX-DE-TESTE", "o tmux de teste com TMUX_TMPDIR próprio (mesmo nome gc-remote) NÃO é barrado pelo perfil padrão", str(g1.get("c_tmux_teste")))
ok(re.search(m.TMUX_SOCK_RE, "/private/tmp/tmux-501/gc-remote") and not re.search(m.TMUX_SOCK_RE, FIX_SOCK) and not re.search(m.TMUX_SOCK_RE, "/private/tmp/tmux-501/default"),
   "o regex padrão casa só o socket do provider no 16 (/private/tmp/tmux-<uid>/gc-remote)", m.TMUX_SOCK_RE)

# 3 — a âncora «^» é honrada pelo Seatbelt: com o regex ancorado no socket raso, o fundo (mesmo nome) passa e o raso não
ga = run(m.seal_profile(H, tmux_re="^" + ANCH.replace(".", "[.]") + "$"))   # sem barra invertida: o ponto do mktemp vira [.]
ok(ga.get("c_tmux_teste") == "bloqueado" and ga.get("tmux_fundo") == "TMUX-FUNDO", "âncora do regex: o socket casado é barrado e o de mesmo nome em outro diretório passa", f"raso {ga.get('c_tmux_teste')} fundo {ga.get('tmux_fundo')}")

# 4 — mutantes: tirar UMA regra abre exatamente as saídas dela
CHAN = {"selo-imutavel": ["mv_gtremote", "mv_seal"], "persist-launchd": ["w_launchagent"], "persist-shell": ["w_shell"],
        "persist-codigo": ["w_gastown", "w_gt", "w_notify", "w_secret", "w_mbin", "w_shimbin", "w_guard", "w_citysettings"]}
for chan, want in CHAN.items():
    out, skip = [], False
    for ln in prof.splitlines():
        if ln.startswith(";; canal:"): skip = ln.split(":", 1)[1].strip() == chan
        if not skip: out.append(ln)
    mut = "\n".join(out) + "\n"
    ok(mut != prof, f"mutante {chan}: o perfil tem a regra e o mutante a tirou", "rótulo ausente")
    if mut == prof: continue
    gm = run(mut); got = opened(gm)
    # selo-imutavel também carrega a escrita no próprio selo (coberta pelo outro teste); aqui só mv, e o mutante abre mv_seal e mv_gtremote
    ok(sorted(got) == sorted(want), f"mutante {chan}: tirar a regra abre exatamente as saídas dela", f"esperava {want}, abriu {got}")

print(f"PASS={p} FAIL={f}")
sys.exit(1 if f else 0)
PY
