#!/bin/bash
# mini16-install.selftest.sh — hermético (sem rede, sem o 16): o que o instalador do mini 16 grava, o que o wrapper do mini 64 aceita e como ele reage a um 16 que não responde (ga-svly3kb.2.2.1).
# O `ssh` é um falso que roda o comando AQUI, como o ssh faz no 16: rsh(), o helper node-remote-git.sh e o git rodam de verdade. FAKE_SSH derruba o ssh e FAKE_TMUX escolhe a resposta do tmux. Trocados por mentira: o provider (gc-session-ssh) no prove e, só no grupo install, o preflight e o rsh (para provar a ORDEM das conferências).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/mini16-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/city/.gc" "$T/home" "$T/fakebin"; : > "$T/home/.servidor-aposentado"; printf '#!/bin/sh\n' > "$T/fakebin/claude"; cp "$T/fakebin/claude" "$T/fakebin/flock"
cat > "$T/city/.gc/session-ssh.json" <<'J'
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"root@h","cap":4,"remote_root":"/r","remote_home":"/r/home"},"mbp":{"ssh":"a@m","cap":2,"remote_root":"/m","remote_home":"/Users/a"}}}
J
cat > "$T/fakebin/ssh" <<'S'
#!/bin/sh
for a; do l=$a; done
case "${FAKE_SSH:-}:$l" in down:*|down-tmux:*list-sessions*) echo "ssh: connect to host mini-16: Connection timed out" >&2; exit 255;; esac
exec sh -c "$l"
S
cat > "$T/fakebin/tmux" <<'S'
#!/bin/sh
case "${FAKE_TMUX:-}" in
  live) echo "remote-test-remote-mini16-1: 1 windows (created Sat Dec  5 16:56:50 2026)";;
  none) echo "no server running on /tmp/tmux-501/gc-remote"; exit 1;;
  nosock) echo "error connecting to /tmp/tmux-501/gc-remote (No such file or directory)"; exit 1;;
  silent) ;;
  missing) echo "sh: tmux: No such file or directory"; exit 127;;
  *) echo "fake tmux: FAKE_TMUX sem valor" >&2; exit 99;;
esac
S
chmod +x "$T/fakebin/ssh" "$T/fakebin/tmux" "$T/fakebin/claude" "$T/fakebin/flock"
export HOME="$T/home" PATH="$T/fakebin:$PATH" GC_SSH_BIN="$T/fakebin/ssh" GC_CITY_PATH="$T/city" MINI16_HOME=/Users/athos MINI16_SSH=athos@mini-16.example
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
python3 -I - "$HERE" "$T" <<'PY'
import argparse, contextlib, importlib.util, io, json, os, re, shutil, subprocess, sys
here, t = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("m16", os.path.join(here, "mini16-install.py")); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
CP = subprocess.CompletedProcess
p = f = 0
def ok(c, what, d=""):
    global p, f
    if c: p += 1; print("ok  ", what)
    else: f += 1; print("FAIL", what, "::", d)
def quiet(fn, *a):   # (resultado, o que foi impresso)
    b = io.StringIO()
    with contextlib.redirect_stdout(b):
        r = fn(*a)
    return r, b.getvalue()
def group(name):     # exceção num grupo vira FALHA dele e não derruba os outros
    def deco(fn):
        try: fn()
        except Exception as e: ok(False, f"{name}: exceção no teste", f"{type(e).__name__}: {e}")
    return deco
def fake(ssh=None, tmux=None):   # FAKE_SSH (down | down-tmux) e FAKE_TMUX; None apaga
    for k, v in (("FAKE_SSH", ssh), ("FAKE_TMUX", tmux)):
        if v is None: os.environ.pop(k, None)
        else: os.environ[k] = v
rx = re.compile(m.IDENTITY_PATTERN)
for n in ("remote-test-remote-mini16-1", "gate-reviewer-remote-mini16", "gate-reviewer-remote-mini16-3", "wa-worker-remote-mini16-gapxi4ls", "dog-remote-mini16-adhoc-AbCdEfGhIj", "dog-remote-mini16-1", "kimi-worker-remote-mini16-1", "kimi-worker-wa-remote-mini16-1", "kimi-worker-remote-mini16-gapxi4ls"):
    ok(rx.fullmatch(n), f"identity aceita {n}")
for n in ("ps-worker-remote-mini16-1", "kimi-worker-remote-mbp-1", "kimi-worker-remote-mini16-1\n", "kimi-worker-remote-mini16-x", "kimi-worker-wa-remote-mini16-adhoc-short", "kimi-worker-remote-mini16-../a", "kimi-wa-remote-mini16-1", "gate-reviewer-remote-mbp-1", "gate-reviewer-remote-mini16-x", "wa-worker-remote-mini16-gapxi4ls-extra", "gate-reviewer-remote-mini16-1\n", "remote-test-remote-mini16-1234", "dog-remote-mini16-adhoc-short", "xdog-remote-mini16-1", "gate-reviewer-remote-mini16-../a"):
    ok(not rx.fullmatch(n), f"identity recusa {n!r}")
b = m.host_block()
ok(b["presence_gate"] is False and b["sleeps"] is False and b["cap"] == 3 and b["guard_layer"] == "session", "bloco: sem presença, sem sono, cap 3, guarda na sessão")
ok(b["session_env"]["path"][0] == m.SHIMBIN and "/Users/athos/.local/bin" not in b["session_env"]["path"] and not any("go/bin" in x for x in b["session_env"]["path"]), "PATH da sessão: atalho primeiro, sem ~/.local/bin nem go/bin")
ok(set(b["worktree_rigs"]) == {"gate-reviewer", "wa-worker", "dog", "kimi-worker", "kimi-worker-wa"} and b["worktree_rigs"]["wa-worker"] == "whatsapp_automation", "worktree_rigs dos três papéis do 16 e dos dois da faixa Kimi")
ok(b["worktree_rigs"]["kimi-worker"] == "gascity" and b["worktree_rigs"]["kimi-worker-wa"] == "whatsapp_automation", "faixa Kimi: kimi-worker no rig gascity, kimi-worker-wa no whatsapp_automation (o rig sai do papel; sem isso o start da wa- cai sem worktree)")
kp = b["model_profiles"]["kimi-worker"]
ok(list(b["model_profiles"]) == ["kimi-worker"] and kp["secret"] == "kimi-code-plan" and kp["key_prefix"] == "sk-kimi-" and kp["base_url"].startswith("https://") and set(kp) == {"base_url", "secret", "key_prefix", "model", "small_model"}, "bloco: perfil kimi-worker (plano Kimi) só com NOMES, no formato que o provider valida; kimi-worker-wa herda este", kp)
ok(not re.search(r"sk-kimi-[A-Za-z0-9]", json.dumps(b)), "bloco: nenhuma chave no JSON do host (só o prefixo e o nome do item do cofre)")
ok(re.search(r"ga-hymusz3", b["real_sessions_released_by"]) and re.search(r"kimi-worker", b["real_sessions_released_by"]), "carimbo da liberação cita também a bead dos papéis Kimi (ga-hymusz3, conferível com bd show)", b["real_sessions_released_by"])
ok(re.search(r"ga-svly3kb\.2\.2\.1", b["real_sessions_released_by"]) and re.search(r"20\d\d-\d\d-\d\d \d\d:\d\d", b["real_sessions_released_by"]), "carimbo da liberação cita a bead e a data/hora do comentário (conferível com bd show), não só prosa", b["real_sessions_released_by"])
ad = b["admission"]
ok(ad["brake_mem_free_pct"] == 20 and ad["disk_min_gb"] == 15 and ad["browser_procs"] == m.BROWSER_PROCS and "pbh_protocolos_feed.js" in ad["browser_procs"] and all(re.fullmatch(r"[A-Za-z0-9_./-]{3,80}", n) for n in ad["browser_procs"]), "bloco: o freio (20 % de memória, piso de 15 GB, os nomes dos jobs de navegador no formato que o provider aceita)")
w = m.wrapper_config()
ok(w["gate_done_bin"] == os.path.join(m.CITY, "scripts", "gate-done-remote.py") and "mini16" in w["log"], "wrapper: gate_done_bin é o gate-done-remote.py da cidade (ga-csppynh), log próprio")
live = json.load(open(os.path.join(t, "city/.gc/session-ssh.json"))); mg = m.merged_config(live)
ok(mg["hosts"]["hetzner"] == live["hosts"]["hetzner"] and mg["hosts"]["mbp"] == live["hosts"]["mbp"] and mg["default_host"] == "hetzner" and "mini16" in mg["hosts"], "merge: hetzner, mbp e default_host intactos; mini16 entra")
ok("mini16" not in live["hosts"], "merge não muda o objeto de entrada")
cfg = os.path.join(t, "city/.gc/session-ssh.json"); m.write_config_atomic(cfg, mg, "T")
ok(json.load(open(cfg)) == mg and json.load(open(cfg + ".bak-T-ga-svly3kb.2.2.1")) == live, "gravação atômica: arquivo novo = merge; .bak = o de antes")
try:
    m.merged_config({"hosts": []}); ok(False, "merge recusa config sem objeto hosts")
except SystemExit: ok(True, "merge recusa config sem objeto hosts")
r = subprocess.run([sys.executable, "-I", os.path.join(here, "mini16-install.py"), "install"], capture_output=True, text=True, env=dict(os.environ, GC_SSH_BIN="/nonexistent-ssh"))
ok(r.returncode == 0 and "[dry-run]" in r.stdout and "nada foi gravado nem conectado" in r.stdout, "install sem --apply: só imprime o plano (rc 0, não conecta)", r.stdout + r.stderr)
before = open(cfg, "rb").read()
r = subprocess.run([sys.executable, "-I", os.path.join(here, "mini16-install.py"), "install", "--apply"], capture_output=True, text=True, env=dict(os.environ, GC_SSH_BIN="/nonexistent-ssh"))
ok(r.returncode == 3 and "RECUSADA" in r.stdout, "install --apply com ssh inalcançável: recusa na conferência (rc 3)", r.stdout + r.stderr)
extra = [x for x in os.listdir(os.path.dirname(cfg)) if (".bak" in x or ".tmp" in x) and x != "session-ssh.json.bak-T-ga-svly3kb.2.2.1"]
ok(open(cfg, "rb").read() == before and not os.path.lexists(os.path.join(t, "home/.gastown")) and extra == [], "recusa na conferência não grava nada: config viva byte a byte igual, sem wrapper (~/.gastown), sem .bak ou .tmp novo", f"{extra}")
# origin local (file://) e o helper onde o instalador o espera no 16: o resto da bateria usa o helper e o git de verdade
m.PATHX = [os.path.join(t, "sem-nada")]   # o PATH que o rsh antepõe (homebrew, ~/.local/bin) existe de verdade no mini 64 e esconderia o tmux e o claude falsos
m.MBIN, m.GITROOT = os.path.join(t, "m16/bin"), os.path.join(t, "m16/git")
os.makedirs(m.MBIN); H = shutil.copy(os.path.join(here, "node-remote-git.sh"), m.MBIN)
o, w = os.path.join(t, "origin.git"), os.path.join(t, "seed")
for c in (["git", "init", "-q", "--bare", "-b", "main", o], ["git", "init", "-q", "-b", "main", w]): subprocess.run(c, check=True)
open(os.path.join(w, "a.txt"), "w").write("a")
for c in (["add", "a.txt"], ["commit", "-qm", "um"], ["remote", "add", "o", "file://" + o], ["push", "-q", "o", "main"]): subprocess.run(["git", "-C", w, *c], check=True)
URL = "file://" + o

# QUEBRA: a pergunta ao 16 que falha (ssh caiu, tmux ausente ou mudo) virar "o socket está vazio". Só vale a resposta POSITIVA do tmux: rc 1 + a frase dele.
@group("socket")
def _():
    for tm, ssh, want in (("live", None, "sessao"), ("none", None, "vazio"), ("nosock", None, "vazio"), ("silent", None, "nao-sei"), ("missing", None, "nao-sei"), (None, None, "nao-sei"), ("none", "down", "nao-sei")):
        fake(ssh, tm); got = m.socket_state()
        ok(got[0] == want, f"socket do provider: tmux={tm} ssh={ssh} → {want}", got)
# o mesmo no preflight do install (irmão da checagem do prove): sem resposta positiva do tmux o install RECUSA
@group("preflight")
def _():
    m.MIN_FREE_KB = 1   # o df do /tmp do selftest
    for tm, ssh, want in (("none", None, True), ("live", None, False), ("silent", None, False), ("none", "down-tmux", False), ("none", "down", False)):
        fake(ssh, tm); got = m.preflight()
        ok(got[0] is want, f"preflight: tmux={tm} ssh={ssh} → {'ok' if want else 'recusa'}", got)
    fake(None, "none"); mk, fb, pa = os.path.join(t, "home/.servidor-aposentado"), os.path.join(t, "fakebin"), os.environ["PATH"]
    os.rename(mk, mk + ".x"); got = m.preflight(); os.rename(mk + ".x", mk)
    ok(got[0] is False and "servidor-aposentado" in got[1], "preflight: sem a marca ~/.servidor-aposentado → recusa (o instalador só roda no servidor APOSENTADO)", got)
    m.MIN_FREE_KB = 10**12; got = m.preflight(); m.MIN_FREE_KB = 1
    ok(got[0] is False and "espaço livre" in got[1], "preflight: espaço livre abaixo do mínimo → recusa", got)
    os.environ["PATH"] = fb + ":/usr/bin:/bin"; os.rename(fb + "/claude", t + "/claude.x"); got = m.preflight(); os.rename(t + "/claude.x", fb + "/claude"); os.environ["PATH"] = pa
    ok(got[0] is False and "FALTA claude" in got[1], "preflight: ferramenta ausente (claude) → recusa", got)
# QUEBRA: o rc do helper no 16 se perder num pipe (`| tail`): clone existente com OUTRA url ("não troco", rc 2) passava por sucesso e o install gravava wrapper e bloco
@group("clone")
def _():
    fake(); m.RIGS = {"rigx": URL}
    ok(quiet(m.clone_rigs)[0] is True, "clone: clone novo → sucesso")
    ok(quiet(m.clone_rigs)[0] is True, "clone: repetido com a MESMA url → sucesso (idempotente)")
    m.RIGS = {"rigx": "file://" + os.path.join(t, "outra.git")}
    r, out = quiet(m.clone_rigs)
    ok(r is False and "não troco" in out, "clone: clone existente com OUTRA url → FALHA e diz o motivo do helper", f"{r} {out}")
    m.RIGS = {"rigx": URL}; os.rename(o, o + ".fora")
    ok(quiet(m.clone_rigs)[0] is False, "clone: origin fora do ar (o fetch falha, helper rc 1) → FALHA")
    os.rename(o + ".fora", o); fake(ssh="down")
    ok(quiet(m.clone_rigs)[0] is False, "clone: ssh caído (rc 255, sem saída) → FALHA")
    fake(); mb0, m.MBIN = m.MBIN, os.path.join(t, "stub"); os.makedirs(m.MBIN)   # cada guarda vale sozinho: rc 0 sem a linha «pull … ok» (vazio ≠ sucesso) e «ok» com rc ≠ 0 (o rc manda, mesmo com pipe)
    for body, what in (("exit 0", "helper mudo com rc 0"), ('echo "pull rigx: ok"; exit 7', "helper que diz ok e sai com rc 7")):
        open(os.path.join(m.MBIN, "node-remote-git.sh"), "w").write("#!/bin/sh\n" + body + "\n"); os.chmod(os.path.join(m.MBIN, "node-remote-git.sh"), 0o755)
        ok(quiet(m.clone_rigs)[0] is False, f"clone: {what} → FALHA")
    m.MBIN = mb0
# QUEBRA: provider que estoura o prazo derrubar o prove com traceback e deixar sessão e worktree de teste no 16
@group("prov")
def _():
    d = os.path.join(t, "fakeprov"); os.makedirs(d); open(os.path.join(d, "gc-session-ssh"), "w").write("#!/bin/sh\nsleep 5\n"); os.chmod(os.path.join(d, "gc-session-ssh"), 0o755)
    here0, m.HERE = m.HERE, d; r = m.prov(["stop", "x"], timeout=1); m.HERE = here0
    ok(r.returncode == 255 and b"TimeoutExpired" in r.stderr, "prov: provider que estoura o prazo vira rc 255 com a causa (sem traceback)", f"{r.returncode} {r.stderr}")
GATE_OK = (0, b'{"ok": true, "admission": true}')
def fprov(calls, start_rc=0, gate=GATE_OK):   # o provider de mentira: o prove roda de verdade, com wt-add/wt-rm reais (helper + git) e o tmux de mentira, os dois pelo ssh falso
    st = {"alive": False}
    def fp(args, stdin="", timeout=200, env_extra=None):
        op = args[0]; calls.append(op)
        if op == "gate": return CP(args, gate[0], gate[1], b"")
        if op == "start": st["alive"] = start_rc == 0; return CP(args, start_rc, b"", b"" if start_rc == 0 else b"TimeoutExpired: start")
        if op == "stop": st["alive"] = False; return CP(args, 0, b"", b"")
        if op == "is-running": return CP(args, 0, b"true" if st["alive"] else b"false", b"")
        if op == "list-running": return CP(args, 0, (m.SESSION + "\n").encode(), b"")
        if op == "peek": return CP(args, 0, "".join(f"{x}={m.SHIMBIN}/{x}\n" for x in ("bd", "gc", "gate-done")).encode() + b"dolt=\nPROVA-FIM\n", b"")
        raise AssertionError("op inesperada " + op)
    return fp
# QUEBRA: "não consegui perguntar ao 16" (ssh caído só na pergunta do tmux, tmux mudo) virar "socket vazio" e o 13/13 virar critério de aceite do host
@group("prove")
def _():
    m.time.sleep = lambda s: None; subprocess.run([H, "bootstrap", "gascity", URL], check=True, env=dict(os.environ, GT_REMOTE_GIT=m.GITROOT), capture_output=True)
    for tm, ssh, rc_w, txt in (("none", None, 0, "PROVA OK: 13/13"), ("live", None, 1, "12/13"), ("silent", None, 1, "12/13"), ("none", "down-tmux", 1, "12/13")):
        fake(ssh, tm); m.prov = fprov([]); rc, out = quiet(m.cmd_prove, argparse.Namespace(keep=False))
        ok(rc == rc_w and txt in out, f"prove: tmux={tm} ssh={ssh} → rc {rc_w} e {txt}", f"rc {rc} {out[-260:]}")
    # o gate do 16 tem de ter AVALIADO o freio (a chave `admission`): config viva sem o bloco = prove reprova; o freio segurando AGORA não reprova (o prove prova o host, não a folga do momento)
    for gate, rc_w, txt, why in (((1, b'{"ok": false, "admission": true, "reason": "freio: job de navegador"}'), 0, "PROVA OK: 13/13", "o freio segurando agora NÃO reprova"),
                                 ((0, b'{"ok": true}'), 1, "12/13", "gate sem a chave admission (config viva sem o freio) reprova"), ((0, b""), 1, "12/13", "gate sem resposta reprova"),
                                 ((1, b'{"ok": false, "reason": "helper do worktree ausente"}'), 1, "12/13", "recusa que não é do freio (helper ausente) reprova")):
        fake(None, "none"); m.prov = fprov([], gate=gate); rc, out = quiet(m.cmd_prove, argparse.Namespace(keep=False))
        ok(rc == rc_w and txt in out, f"prove: {why}", f"rc {rc} {out[-260:]}")
    fake(None, "none"); calls = []; m.prov = fprov(calls, start_rc=255); rc, out = quiet(m.cmd_prove, argparse.Namespace(keep=False))
    ok(rc == 1 and "stop" in calls and os.listdir(os.path.join(m.GITROOT, "gascity", "wt")) == [], "prove: start que falha ainda tenta o stop e recolhe o worktree de teste (o 16 fica como estava)", f"rc {rc} {calls} {out[-200:]}")
# QUEBRA: o passo 4 (wrapper + bloco na config viva) estourar com traceback no 16 já instalado, ou mesclar uma config VELHA em vez da de agora
@group("finish")
def _():
    fp, wp, wc = os.path.join(t, "fin.json"), os.path.join(t, "fin/w.json"), "{}\n"; m.WRAPPER_CFG = wp
    json.dump({"default_host": "hetzner", "hosts": {"hetzner": {"ssh": "root@h"}}}, open(fp, "w"))
    r, out = quiet(m.finish_install, None, wc, fp, "S1"); now = json.load(open(fp))
    ok(r == 0 and open(wp).read() == wc and now["hosts"]["hetzner"] == {"ssh": "root@h"} and now["hosts"]["mini16"] == m.host_block() and os.path.isfile(fp + ".bak-S1-ga-svly3kb.2.2.1"), "passo 4: wrapper ausente é gravado e o bloco entra na config viva (hetzner intacto, .bak guardado)", f"rc {r} {out}")
    now["hosts"]["novo"] = {"ssh": "x@y"}; json.dump(now, open(fp, "w"))   # um host entrou DEPOIS de o install começar
    r, out = quiet(m.finish_install, wc, wc, fp, "S2")
    ok(r == 0 and "novo" in json.load(open(fp))["hosts"], "passo 4: o merge parte da config de AGORA (host que entrou durante o install não se perde)", f"rc {r} {out}")
    open(fp, "w").write("{")   # ficou ilegível no meio do install
    r, out = quiet(m.finish_install, wc, wc, fp, "S3")
    ok(r == 1 and "NAO GRAVEI" in out and open(fp).read() == "{", "passo 4: config que ficou ilegível → rc 1, diz que NÃO gravou o bloco e não toca o arquivo", f"rc {r} {out}")
    blk2 = os.path.join(t, "arquivo2"); open(blk2, "w").write("x"); m.WRAPPER_CFG = os.path.join(blk2, "w.json")
    r, out = quiet(m.finish_install, None, wc, fp, "S4")
    ok(r == 1 and "falhou" in out, "passo 4: wrapper que não dá para gravar (a pasta é um arquivo) → rc 1 com a causa, sem traceback", f"rc {r} {out}")
# QUEBRA: a config viva ou o wrapper só serem lidos DEPOIS de trocar bundle e clonar no 16 (traceback no meio, re-execução recusa o wrapper); e "não consegui ver" (ENOTDIR) lido como "ausente"
@group("install")
def _():
    seen = []; A = argparse.Namespace(apply=True)
    m.preflight = lambda: (seen.append("preflight"), (False, "teste"))[1]
    m.rsh = lambda *a, **k: (seen.append("rsh"), CP(["ssh"], 255, b"", b"x"))[1]
    def go(cfgpath, wrapper):
        seen.clear(); os.environ["GC_SSH_CONFIG"] = cfgpath; m.WRAPPER_CFG = wrapper
        return quiet(m.cmd_install, A)
    wok = os.path.join(t, "home/.gastown/w.json"); blk = os.path.join(t, "arquivo-no-lugar-da-pasta"); open(blk, "w").write("x")
    for what, body in (("ausente", None), ("não é JSON", "{"), ("hosts é lista", '{"hosts": []}')):
        c = os.path.join(t, "viva.json")
        if body is not None: open(c, "w").write(body)
        else: c = os.path.join(t, "nao-existe.json")
        rc, out = go(c, wok)
        ok(rc == 1 and seen == [] and os.path.basename(c) in out, f"install: config viva {what} → recusa ANTES de qualquer ssh (rc 1, sem preflight)", f"rc {rc} seen {seen} {out[-160:]}")
    eq = os.path.join(t, "eq.json"); json.dump(m.merged_config(live), open(eq, "w"))
    rc, out = go(eq, os.path.join(blk, "w.json"))
    ok(rc == 1 and seen == [] and "não consigo ler" in out, "install: wrapper atrás de arquivo-no-lugar-de-pasta (ENOTDIR) → recusa (rc 1), não vira 'ausente'", f"rc {rc} seen {seen} {out[-160:]}")
    rc, out = go(eq, wok)
    warn = lambda o: [l for l in o.splitlines() if l.startswith("AVISO:")]   # o texto do plano também diz "AVISO": só a linha que COMEÇA com ele é o aviso
    ok(rc == 3 and seen == ["preflight"] and warn(out) == [], "install: bloco vivo igual ao do código → sem aviso, segue para a conferência do 16", f"rc {rc} seen {seen} {warn(out)}")
    dr = json.load(open(eq)); dr["hosts"]["mini16"].update(cap=5, real_sessions_released_by="outro", extra=1); drf = os.path.join(t, "dr.json"); json.dump(dr, open(drf, "w"))
    rc, out = go(drf, wok); wl = warn(out)
    ok(rc == 3 and len(wl) == 1 and "(chaves: cap, extra, real_sessions_released_by)" in wl[0], "install: bloco vivo diferente (cap subido, carimbo outro, chave a mais) → UM aviso com exatamente essas chaves, antes de trocar em silêncio", f"rc {rc} {wl}")
    nb = json.load(open(eq)); del nb["hosts"]["mini16"]; nbf = os.path.join(t, "nb.json"); json.dump(nb, open(nbf, "w"))
    rc, out = go(nbf, wok)
    ok(rc == 3 and seen == ["preflight"] and warn(out) == [], "install: 1ª instalação (sem bloco mini16 vivo) → sem aviso", f"rc {rc} {warn(out)}")
    nb["hosts"]["mini16"] = "texto"; json.dump(nb, open(nbf, "w")); rc, out = go(nbf, wok)
    ok(len(warn(out)) == 1 and "não é um objeto" in warn(out)[0], "install: bloco vivo que não é objeto → aviso (não estoura)", f"rc {rc} {warn(out)}")
    wd, ws = os.path.join(t, "wrap-diff.json"), os.path.join(t, "wrap-same.json"); open(wd, "w").write("{}\n"); open(ws, "w").write(json.dumps(m.wrapper_config(), indent=1) + "\n")
    rc, out = go(eq, wd)
    ok(rc == 1 and seen == [] and "diferente" in out, "install: wrapper existente DIFERENTE → recusa antes de qualquer ssh (não sobrescreve)", f"rc {rc} seen {seen}")
    rc, out = go(eq, ws)
    ok(rc == 3 and seen == ["preflight"], "install: wrapper existente IGUAL → segue para a conferência do 16", f"rc {rc} seen {seen}")
@group("seal")
def _():   # ga-e0au8zj: o instalador grava o selo do cofre (perfil + claude selado) no 16, atômico, e o bloco do host entrega à sessão o claude SELADO
    spec2 = importlib.util.spec_from_file_location("m16seal", os.path.join(here, "mini16-install.py")); m2 = importlib.util.module_from_spec(spec2); spec2.loader.exec_module(m2)   # cópia nova: o grupo `install` trocou o rsh e o preflight do `m` por falsos
    h2 = os.path.join(t, "no16"); sbin = os.path.join(t, "fakebin2"); os.makedirs(sbin)
    open(os.path.join(sbin, "ssh"), "w").write('#!/bin/sh\nfor a; do l=$a; done\nexec sh -c "$l"\n'); os.chmod(os.path.join(sbin, "ssh"), 0o755)
    old_ssh = os.environ.get("GC_SSH_BIN"); os.environ["GC_SSH_BIN"] = os.path.join(sbin, "ssh")
    try:
        okw, outw = quiet(m2.install_seal, h2)
        sd = os.path.join(h2, "gt-remote", "seal"); want = m2.seal_files(h2)
        ok(okw is True and sorted(os.listdir(sd)) == ["claude", "vault-seal.sb"], "seal: install_seal grava só os dois arquivos (nenhum .new sobra)", f"{okw} {outw[-200:]} {os.listdir(sd) if os.path.isdir(sd) else 'sem pasta'}")
        ok(all(open(pth).read() == txt and (os.stat(pth).st_mode & 0o777) == md for pth, (md, txt) in want.items()), "seal: conteúdo e modo (perfil 0644, claude 0755) são os do instalador", str({k: oct(os.stat(k).st_mode & 0o777) for k in want}))
        ok(m2.host_block()["session_env"]["claude"] == m2.SEAL_DIR + "/claude" == m2.CLAUDE_BIN and m2.CLAUDE_REAL.endswith("/.local/bin/claude"), "seal: o bloco do host entrega à sessão o claude SELADO (o de verdade só entra no wrapper)", str(m2.host_block()["session_env"]))
        w = m2.seal_wrapper(m2.MHOME)
        ok(m2.CLAUDE_REAL in w and m2.SEAL_PROFILE in w and "exec /usr/bin/sandbox-exec -f" in w, "seal: o wrapper abre o claude de verdade pelo sandbox-exec com o perfil do selo", w)
        # falha na gravação (pasta que não aceita escrita) → False, e o install para ANTES de trocar o bloco do host; root ignora permissão, então só sem root
        if os.geteuid() != 0:
            ro = os.path.join(t, "so-leitura"); os.makedirs(ro); os.chmod(ro, 0o500)
            okf, outf = quiet(m2.install_seal, os.path.join(ro, "casa"))
            ok(okf is False and "rc 0" not in outf, "seal: gravação que falha → install_seal devolve False com o rc na saída", f"{okf} {outf[-200:]}")
            os.chmod(ro, 0o700)
    finally:
        if old_ssh is None: os.environ.pop("GC_SSH_BIN", None)
        else: os.environ["GC_SSH_BIN"] = old_ssh
print(f"mini16-install.selftest: {p} ok, {f} falha(s)"); sys.exit(1 if f else 0)
PY
