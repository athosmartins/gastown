#!/bin/bash
# mini16-install.selftest.sh — hermético (sem ssh, sem rede): o que o instalador do mini 16 grava e o que o wrapper do mini 64 aceita (ga-svly3kb.2.2.1).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/mini16-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/city/.gc"; cat > "$T/city/.gc/session-ssh.json" <<'J'
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"root@h","cap":4,"remote_root":"/r","remote_home":"/r/home"},"mbp":{"ssh":"a@m","cap":2,"remote_root":"/m","remote_home":"/Users/a"}}}
J
export GC_CITY_PATH="$T/city" MINI16_HOME=/Users/athos MINI16_SSH=athos@mini-16.example
python3 -I - "$HERE" "$T" <<'PY'
import importlib.util, json, os, re, subprocess, sys
here, t = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("m16", os.path.join(here, "mini16-install.py")); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
p = f = 0
def ok(c, what, d=""):
    global p, f
    if c: p += 1; print("ok  ", what)
    else: f += 1; print("FAIL", what, "::", d)
rx = re.compile(m.IDENTITY_PATTERN)
for n in ("remote-test-remote-mini16-1", "gate-reviewer-remote-mini16", "gate-reviewer-remote-mini16-3", "wa-worker-remote-mini16-gapxi4ls", "dog-remote-mini16-adhoc-AbCdEfGhIj", "dog-remote-mini16-1"):
    ok(rx.fullmatch(n), f"identity aceita {n}")
for n in ("ps-worker-remote-mini16-1", "gate-reviewer-remote-mbp-1", "gate-reviewer-remote-mini16-x", "wa-worker-remote-mini16-gapxi4ls-extra", "gate-reviewer-remote-mini16-1\n", "remote-test-remote-mini16-1234", "dog-remote-mini16-adhoc-short", "xdog-remote-mini16-1", "gate-reviewer-remote-mini16-../a"):
    ok(not rx.fullmatch(n), f"identity recusa {n!r}")
b = m.host_block()
ok(b["presence_gate"] is False and b["sleeps"] is False and b["cap"] == 3 and b["guard_layer"] == "session", "bloco: sem presença, sem sono, cap 3, guarda na sessão")
ok(b["session_env"]["path"][0] == m.SHIMBIN and "/Users/athos/.local/bin" not in b["session_env"]["path"] and not any("go/bin" in x for x in b["session_env"]["path"]), "PATH da sessão: atalho primeiro, sem ~/.local/bin nem go/bin")
ok(set(b["worktree_rigs"]) == {"gate-reviewer", "wa-worker", "dog"} and b["worktree_rigs"]["wa-worker"] == "whatsapp_automation", "worktree_rigs dos três papéis")
w = m.wrapper_config()
ok(w["gate_done_bin"] is None and "mini16" in w["log"], "wrapper: gate_done_bin nulo, log próprio")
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
r = subprocess.run([sys.executable, "-I", os.path.join(here, "mini16-install.py"), "install", "--apply"], capture_output=True, text=True, env=dict(os.environ, GC_SSH_BIN="/nonexistent-ssh"))
ok(r.returncode == 3 and "RECUSADA" in r.stdout, "install --apply com ssh inalcançável: recusa na conferência (rc 3), nada gravado", r.stdout + r.stderr)
ok(not os.path.exists(cfg.replace("session-ssh.json", "x")), "nada fora do esperado")
print(f"mini16-install.selftest: {p} ok, {f} falha(s)"); sys.exit(1 if f else 0)
PY
