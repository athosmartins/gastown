#!/usr/bin/env -S python3 -I
"""test_nightly_update.py — hermético: brew, npm, claude, ssh, bd, notify, secret e o servidor MCP são stubs; nada toca o brew, o claude, as máquinas, o notify ou o bd reais (ga-3gh8dx7.1).

Contents
  Casos · Mutantes · Como roda

CASOS  brew: atualiza · volta atrás (e retém a versão ruim na noite seguinte) · volta que NÃO volta (rollback_failed, link que mente) · já quebrava antes · pinned/ausente/atual · comando de atualizar falha · índice ilegível = error, nunca atual
  claude: atualiza com chamada real · volta o symlink · sem chave = kept_unknown · cota = kept_unknown · a chave nunca aparece em log, estado, bead, notify, argv do ssh · chave pelo provider de verdade
  npm/MCP: atualiza (pós-passo roda) · volta para a versão de antes · servidor MCP que cai · servidor sem ferramentas
  janela e prazo: fora de 00-06h · depois das 04:30 · --force-window · --dry-run não muda nada · disco baixo · lock
  3 máquinas: mini16 e mbp por ssh (o worker viaja por `-c`) · ssh fora (unreachable = bead; MBP dormindo = sem bead) · MBP em uso/pausado/presença ilegível não atualiza · worker que morre = incomplete · versões iguais ou diferentes no resumo
  manifest: NEVER (dolt, bd, tmux...) recusado · manifest ilegível = rodada cega · config ilegível com máquina remota = rodada cega
  bead: dedupe (comenta, não duplica) · bd fora = pendente e a noite seguinte repete · --report e a sequência de noites boas
MUTANTES  `--mutants` aplica trocas no nightly-update.py (cópia) e exige que a bateria REPROVE com cada uma: um teste que só passa não prova nada.
Como roda: `python3 -I scripts/test_nightly_update.py` (NU_SCRIPT troca o alvo) · `... --mutants`.
"""
from __future__ import annotations

import fcntl
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.environ.get("NU_SCRIPT") or os.path.join(HERE, "nightly-update.py")
KEY = "sk-ant-oat01-TESTKEYSECRET0123456789abcdef"
NIGHT = "2026-12-09 01:30"

BREW = r'''#!/bin/sh
echo "$*" >> "$ST/brew.log"
C="$ST/cellar"
case "$1" in
  update) [ -e "$ST/update_fail" ] && { echo "update boom" >&2; exit 1; }; exit 0;;
  --cellar) echo "$C";;
  list) ls "$C" 2>/dev/null;;
  outdated)
    [ -e "$ST/outdated_garbage" ] && { echo "isto nao e json"; exit 0; }
    printf '{"formulae":['; sep=""
    for f in $(ls "$ST/avail" 2>/dev/null); do
      pin=false; [ -e "$ST/pinned/$f" ] && pin=true
      printf '%s{"name":"%s","installed_versions":["%s"],"current_version":"%s","pinned":%s}' "$sep" "$f" "$(cat "$ST/linked/$f")" "$(cat "$ST/avail/$f")" "$pin"; sep=","
    done; printf '],"casks":[]}\n';;
  info)
    f="$3"; lk=null; [ -s "$ST/linked/$f" ] && lk="\"$(cat "$ST/linked/$f")\""
    inst=""; sep=""; for v in $(ls "$C/$f" 2>/dev/null | sort -V); do inst="$inst$sep{\"version\":\"$v\"}"; sep=","; done
    printf '{"formulae":[{"name":"%s","linked_keg":%s,"installed":[%s]}]}\n' "$f" "$lk" "$inst";;
  upgrade)
    f="$3"; [ -e "$ST/upgrade_fail/$f" ] && { echo "upgrade boom" >&2; exit 1; }
    new=$(cat "$ST/avail/$f"); mkdir -p "$C/$f/$new"; echo "$new" > "$ST/linked/$f"; rm -f "$ST/avail/$f";;
  unlink) rm -f "$ST/linked/$2";;
  link)
    f="$3"; [ -e "$ST/link_fail" ] && { echo "link boom" >&2; exit 1; }
    [ -e "$ST/link_wrong" ] && { echo bogus > "$ST/linked/$f"; exit 0; }
    ls "$C/$f" | sort -V | tail -1 > "$ST/linked/$f";;
  *) exit 0;;
esac
'''
SMOKEBREW = '#!/bin/sh\n! grep -qxF "$(cat "$ST/linked/$1" 2>/dev/null)" "$ST/bad/$1" 2>/dev/null\n'
CLAUDE = r'''#!/bin/sh
V=__V__
BIN="$HOME/bin/claude"; VD="$HOME/versions"
case "$1" in
  --version) echo "$V (Claude Code)";;
  update)
    [ -e "$ST/claude_update_fail" ] && { echo "update boom" >&2; exit 1; }
    L=$(cat "$ST/claude_latest" 2>/dev/null); { [ -z "$L" ] || [ "$L" = "$V" ]; } && { echo "up to date"; exit 0; }
    sed "s/^V=.*/V=$L/" "$0" > "$VD/$L"; chmod +x "$VD/$L"; ln -sfn "$VD/$L" "$BIN"; echo updated;;
  install) [ -e "$VD/$2" ] || { sed "s/^V=.*/V=$2/" "$0" > "$VD/$2"; chmod +x "$VD/$2"; }; ln -sfn "$VD/$2" "$BIN";;
  -p)
    [ -z "$CLAUDE_CODE_OAUTH_TOKEN" ] && { echo '{"is_error":true,"result":"not logged in"}'; exit 1; }
    echo "$CLAUDE_CODE_OAUTH_TOKEN" | cut -c1-7 > "$ST/token_prefix_seen"
    [ -e "$ST/claude_quota" ] && { echo '{"is_error":true,"result":"Claude usage limit reached"}'; exit 1; }
    [ "$V" = "$(cat "$ST/claude_bad" 2>/dev/null)" ] && { echo "boom token=$CLAUDE_CODE_OAUTH_TOKEN" >&2; echo '{"is_error":true,"result":"Invalid API key"}'; exit 1; }
    echo '{"type":"result","is_error":false,"result":"OK"}';;
esac
'''
NPM = r'''#!/bin/sh
echo "$*" >> "$ST/npm.log"
case "$1" in
  view) cat "$ST/npm_latest";;
  install)
    [ -e "$ST/npm_fail" ] && { echo "npm boom" >&2; exit 1; }
    spec=""; for a in "$@"; do case "$a" in -*|install) ;; *) spec="$a";; esac; done
    name="${spec%@*}"; ver="${spec##*@}"; mkdir -p "node_modules/$name"; printf '{"name":"%s","version":"%s"}' "$name" "$ver" > "node_modules/$name/package.json";;
  *) exit 0;;
esac
'''
MCP = r'''import json, os, sys
st = os.environ["ST"]
def rd(n, d=""):
    try: return open(os.path.join(st, n)).read().strip()
    except OSError: return d
ver = json.load(open("node_modules/@pw/mcp/package.json"))["version"]
if ver == rd("mcp_bad"): sys.exit(3)
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize": print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"protocolVersion": "2024-11-05", "capabilities": {}, "serverInfo": {"name": "stub", "version": ver}}}), flush=True)
    elif m.get("method") == "tools/list": print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"tools": [{"name": "t%d" % i} for i in range(int(rd("mcp_tools", "2")))]}}), flush=True)
'''
BD = r'''#!/bin/sh
echo "$*" >> "$ST_ROOT/bd.log"
case "$3" in
  list) { [ -e "$ST_ROOT/bd_fail" ] || [ -e "$ST_ROOT/bd_list_fail" ]; } && exit 1; cat "$ST_ROOT/bd_list_out" 2>/dev/null || echo "[]";;
  create) [ -e "$ST_ROOT/bd_fail" ] && exit 1; echo "nu-bead-1";;
  comment) [ -e "$ST_ROOT/bd_fail" ] && exit 1; exit 0;;
esac
'''
NOTIFY = '#!/bin/sh\necho "$*" >> "$ST_ROOT/notify.log"\n'
SSH = r'''#!/bin/sh
echo "$@" >> "$ST_ROOT/ssh.log"
while [ "$1" = "-o" ]; do shift 2; done
host="$1"; shift
[ -e "$ST_ROOT/ssh_down/$host" ] && { echo "ssh: connect to host $host: Operation timed out" >&2; exit 255; }
ST="$ST_ROOT/$host"; HOME="$ST/h"; export ST HOME
exec sh -c "$*"
'''
SECRET = '#!/bin/sh\necho "%s"\n' % KEY
PRESENCE = 'presence_probe() { echo "presence=$(cat "$ST/presence" 2>/dev/null)"; echo "presence_why=teste"; echo "paused=$(cat "$ST/paused" 2>/dev/null || echo 0)"; }\n'


def put(path: str, text: str, mode: int = 0o755) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


class Base(unittest.TestCase):
    machines = ("local", "mini16t", "mbpt")  # nomes das pastas de estado: mini64 (local), mini16 e mbp (o alvo do ssh)

    def setUp(self):
        self.T = tempfile.mkdtemp(prefix="nu-test-")
        self.addCleanup(shutil.rmtree, self.T, True)
        self.root, self.out, self.bin = (os.path.join(self.T, d) for d in ("st", "out", "bin"))
        for name, text in (("brew", BREW), ("smokebrew", SMOKEBREW), ("npm", NPM), ("bd", BD), ("notify", NOTIFY), ("ssh", SSH), ("secret", SECRET), ("postcmd", '#!/bin/sh\necho post >> "$ST/post.log"\n[ -e "$ST/post_fail" ] && exit 1\ntouch "$ST/browser_ok"\nexit 0\n')):
            put(os.path.join(self.bin, name), text)
        put(os.path.join(self.bin, "mcpstub.py"), MCP, 0o644)
        put(os.path.join(self.T, "presence.sh"), PRESENCE, 0o644)
        for m in self.machines:
            for d in ("cellar", "linked", "avail", "pinned", "bad", "upgrade_fail", "h/bin", "h/versions"):
                os.makedirs(os.path.join(self.root, m, d), exist_ok=True)
        self.manifest = {"brew": [{"name": "gh", "smoke": [["smokebrew", "gh"]]}, {"name": "jq", "smoke": [["smokebrew", "jq"]]}]}
        self.cfg = {"hosts": {"mini16": {"ssh": "mini16t", "path_extra": [self.bin]}, "mbp": {"ssh": "mbpt", "path_extra": [self.bin], "presence_gate": True, "sleeps": True}}}
        self.env_extra: dict = {}
        self.write_cfg()

    def st(self, m: str = "local") -> str:
        return os.path.join(self.root, m)

    def write_cfg(self) -> None:
        put(os.path.join(self.T, "ssh.json"), json.dumps(self.cfg), 0o644)
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def brew(self, f: str, linked: str, avail: str = "", m: str = "local", kegs: tuple = (), pinned: bool = False, bad: str = "") -> None:
        s = self.st(m)
        for v in (linked,) + tuple(kegs):
            os.makedirs(os.path.join(s, "cellar", f, v), exist_ok=True)
        put(os.path.join(s, "linked", f), linked + "\n", 0o644)
        if avail:
            put(os.path.join(s, "avail", f), avail + "\n", 0o644)
        if pinned:
            put(os.path.join(s, "pinned", f), "", 0o644)
        if bad:
            put(os.path.join(s, "bad", f), bad + "\n", 0o644)

    def flag(self, name: str, m: str = "local", text: str = "1") -> None:
        put(os.path.join(self.st(m), name), text + "\n", 0o644)

    def claude(self, ver: str, latest: str = "", m: str = "local", bad: str = "") -> None:
        s = self.st(m)
        vd = os.path.join(s, "h", "versions")
        put(os.path.join(vd, ver), CLAUDE.replace("__V__", ver))
        link = os.path.join(s, "h", "bin", "claude")
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink(os.path.join(vd, ver), link)
        if latest:
            self.flag("claude_latest", m, latest)
        if bad:
            self.flag("claude_bad", m, bad)
        self.manifest["claude"] = {"bin": "~/bin/claude", "versions": "~/versions"}
        self.write_cfg()

    def run_nu(self, *args: str, now: str = NIGHT, machines: str = "mini64", key: bool = True, extra: dict = None, input_: bytes = None) -> subprocess.CompletedProcess:
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": os.path.join(self.st("local"), "h"), "ST": self.st("local"), "ST_ROOT": self.root, "NU_OUT": self.out, "GC_CITY_PATH": self.T,
               "GC_SSH_CONFIG": os.path.join(self.T, "ssh.json"), "NU_MANIFEST": os.path.join(self.T, "manifest.json"), "NU_MACHINES": machines, "NU_NOW": now, "NU_SSH": os.path.join(self.bin, "ssh"),
               "NU_BD": os.path.join(self.bin, "bd"), "NU_NOTIFY": os.path.join(self.bin, "notify"), "NU_PRESENCE_SH": os.path.join(self.T, "presence.sh"),
               "NU_KEY_CMD": (os.path.join(self.bin, "secret") if key else "/usr/bin/false"), "NU_MIN_FREE_GB": "0.001", "NU_MACHINE_TIMEOUT_S": "120"}
        env.update(self.env_extra)
        env.update(extra or {})
        return subprocess.run([sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True, env=env, timeout=240, input=input_ and input_.decode())

    # ---- leitura do que o job deixou
    def rows(self, host: str = None) -> dict:
        """{(host, ferramenta): linha} da última noite gravada."""
        out: dict = {}
        try:
            with open(os.path.join(self.out, "nightly-update.jsonl")) as f:
                for ln in f:
                    r = json.loads(ln)
                    if "tool" in r and (host is None or r["host"] == host):
                        out[(r["host"], r["tool"])] = r
        except FileNotFoundError:
            pass
        return out

    def status(self, tool: str, host: str = "mini64") -> str:
        r = self.rows().get((host, tool))
        return r["status"] if r else "<sem linha>"

    def read(self, rel: str, m: str = "local") -> str:
        try:
            with open(os.path.join(self.st(m), rel)) as f:
                return f.read().strip()
        except OSError:
            return ""

    def log(self, name: str) -> str:
        try:
            with open(os.path.join(self.root, name)) as f:
                return f.read()
        except OSError:
            return ""

    def state(self) -> dict:
        try:
            with open(os.path.join(self.out, "state.json")) as f:
                return json.load(f)
        except OSError:
            return {}

    def linked(self, f: str, m: str = "local") -> str:
        return self.read(f"linked/{f}", m)

    def all_text(self) -> str:
        """tudo que o job escreveu ou mostrou em qualquer lugar: para provar que a chave não vaza."""
        chunks = []
        for base in (self.out, self.root):
            for dp, _, fs in os.walk(base):
                for fn in fs:
                    p = os.path.join(dp, fn)
                    if "/h/versions/" in p or "token_prefix_seen" in fn or os.path.islink(p):
                        continue
                    try:
                        chunks.append(open(p, errors="replace").read())
                    except OSError:
                        pass
        return "\n".join(chunks)


class BrewCases(Base):
    def test_updated(self):
        self.brew("gh", "2.100", "2.106")
        self.brew("jq", "1.8", "")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.status("jq"), "current")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertNotIn("create", self.log("bd.log"))
        self.assertEqual(self.log("notify.log"), "")
        self.assertIn("gh", open(os.path.join(self.out, "morning-line.txt")).read())
        self.assertEqual(self.state().get("holds"), {})

    def test_rollback_and_hold_next_night(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertEqual(self.linked("gh"), "2.100", "a versão de antes tem que voltar a ser a ligada")
        self.assertEqual(sorted(os.listdir(os.path.join(self.st(), "cellar", "gh"))), ["2.100"], "o keg novo sai do caminho")
        self.assertTrue(any(n.startswith("gh-2.106-") for n in os.listdir(os.path.join(self.st(), "cellar", ".nu-quarantine"))))
        self.assertIn("create", self.log("bd.log"))
        self.assertIn("nightly-update:mini64:gh", self.log("bd.log"))
        self.assertIn("--priority 1", self.log("bd.log"))
        self.assertIn("-p 3", self.log("notify.log"))
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"})
        upgrades = self.read("brew.log").count("upgrade")
        self.flag("avail_again", text="x")
        put(os.path.join(self.st(), "avail", "gh"), "2.106\n", 0o644)  # o brew oferece a MESMA versão ruim de novo
        r = self.run_nu()
        self.assertEqual(self.status("gh"), "held")
        self.assertEqual(self.read("brew.log").count("upgrade"), upgrades, "versão retida NÃO é reinstalada")
        put(os.path.join(self.st(), "avail", "gh"), "2.107\n", 0o644)  # uma versão DIFERENTE sai da retenção
        self.run_nu()
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.state()["holds"], {})

    def test_rollback_that_does_not_roll_back(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        self.flag("link_fail")
        r = self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed")
        self.assertIn("--priority 0", self.log("bd.log"))
        self.assertIn("-p 4", self.log("notify.log"))
        self.assertEqual(r.returncode, 0)

    def test_rollback_command_ok_but_state_wrong_is_caught(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        self.flag("link_wrong")  # `brew link` devolve 0 mas liga outra coisa: só a conferência pega
        self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed")
        self.assertIn("NÃO VOLTOU", self.rows()[("mini64", "gh")]["detail"])

    def test_broken_before_is_not_rolled_back(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.st(), "bad", "gh"), "2.100\n2.106\n", 0o644)  # nem a de antes nem a de depois passam: não é da atualização
        self.run_nu()
        self.assertEqual(self.status("gh"), "broken_before")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertNotIn("create", self.log("bd.log"))

    def test_pinned_absent_current(self):
        self.brew("gh", "2.100", "2.106", pinned=True)
        self.run_nu()
        self.assertEqual(self.status("gh"), "pinned")
        self.assertEqual(self.status("jq"), "absent")
        self.assertEqual(self.linked("gh"), "2.100")

    def test_upgrade_command_fails_tool_still_good(self):
        self.brew("gh", "2.100", "2.106")
        os.makedirs(os.path.join(self.st(), "upgrade_fail"), exist_ok=True)
        self.flag("upgrade_fail/gh")
        self.run_nu()
        self.assertEqual(self.status("gh"), "update_failed")
        self.assertIn("--priority 1", self.log("bd.log"))

    def test_unreadable_index_is_error_not_current(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("outdated_garbage")
        self.run_nu()
        self.assertEqual(self.status("gh"), "error")
        self.assertNotIn("upgrade", self.read("brew.log"))


class ClaudeCases(Base):
    def test_updated_with_real_call_and_key_never_leaks(self):
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "updated", r.stdout + r.stderr)
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.st(), "h", "bin", "claude"))), "2.1.341")
        self.assertEqual(self.read("token_prefix_seen"), "sk-ant-", "a chamada real tem que levar a chave")
        self.assertNotIn("TESTKEYSECRET", self.all_text() + r.stdout + r.stderr)

    def test_rollback_relinks_and_key_is_masked_in_failure_text(self):
        self.claude("2.1.340", latest="2.1.341", bad="2.1.341")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "rolled_back", r.stdout + r.stderr)
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.st(), "h", "bin", "claude"))), "2.1.340")
        self.assertIn("nightly-update:mini64:claude", self.log("bd.log"))
        self.assertNotIn("TESTKEYSECRET", self.all_text() + r.stdout + r.stderr, "o stub imprime a chave no erro: o job tem que mascarar")
        self.assertIn("sk-ant-***", self.rows()[("mini64", "claude")]["detail"])

    def test_no_key_is_kept_unknown_not_ok_not_rolled_back(self):
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu(key=False)
        self.assertEqual(self.status("claude"), "kept_unknown")
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.st(), "h", "bin", "claude"))), "2.1.341")
        self.assertIn("?", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_quota_is_unknown_not_a_failure(self):
        self.claude("2.1.340", latest="2.1.341")
        self.flag("claude_quota")
        self.run_nu()
        self.assertEqual(self.status("claude"), "kept_unknown")
        self.assertNotIn("create", self.log("bd.log"))

    def test_nothing_newer_is_current(self):
        self.claude("2.1.340", latest="2.1.340")
        self.run_nu()
        self.assertEqual(self.status("claude"), "current")

    def test_key_from_the_real_provider(self):
        self.claude("2.1.340", latest="2.1.341")
        put(os.path.join(self.T, "acct.json"), json.dumps({"current": "pool@example.com"}), 0o644)
        self.cfg["hosts"]["hetzner"] = {"ssh": "hetznert", "cap": 1, "remote_root": "/x/bundle", "remote_home": "/x", "claude_account": {"current_file": os.path.join(self.T, "acct.json"), "secret": os.path.join(self.bin, "secret")}}
        self.write_cfg()
        r = self.run_nu(extra={"NU_KEY_CMD": ""})
        self.assertEqual(self.status("claude"), "updated", r.stdout + r.stderr)
        self.assertEqual(self.read("token_prefix_seen"), "sk-ant-")


class NpmCases(Base):
    def pkg(self, ver: str, latest: str, m: str = "local"):
        d = os.path.join(self.st(m), "h", "pw")
        os.makedirs(os.path.join(d, "node_modules", "@pw", "mcp"), exist_ok=True)
        put(os.path.join(d, "node_modules", "@pw", "mcp", "package.json"), json.dumps({"name": "@pw/mcp", "version": ver}), 0o644)
        self.flag("npm_latest", m, latest)
        self.manifest = {"npm": [{"name": "@pw/mcp", "dir": "~/pw", "mcp": [sys.executable, os.path.join(self.bin, "mcpstub.py")], "post": [["postcmd"]], "smoke": []}]}
        self.write_cfg()

    def test_updated_runs_post_step(self):
        self.pkg("0.0.86", "0.0.87")
        r = self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "updated", r.stdout + r.stderr)
        self.assertIn("post", self.read("post.log"))

    def test_rollback_when_new_server_dies(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_bad", text="0.0.87")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "rolled_back")
        self.assertIn('"0.0.86"', open(os.path.join(self.st(), "h", "pw", "node_modules", "@pw", "mcp", "package.json")).read())
        self.assertEqual(self.state()["holds"], {"mini64:@pw/mcp": "0.0.87"})

    def test_server_without_tools_is_a_failure(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_tools", text="0")
        put(os.path.join(self.st(), "mcp_bad"), "", 0o644)
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "broken_before", "sem ferramentas antes E depois: não é da atualização")

    def test_post_step_failure_with_good_smoke_is_updated_and_says_so(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("post_fail")
        r = self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "updated", r.stdout)
        self.assertIn("pós-passo falhou", self.rows()[("mini64", "@pw/mcp")]["detail"])

    def browser_item(self):
        self.pkg("0.0.86", "0.0.86")  # o pacote está em dia
        self.manifest["npm"][0]["smoke"] = [["sh", "-c", 'test -e "$ST/browser_ok"']]  # a fumaça exige o browser
        self.write_cfg()

    def test_current_package_with_missing_browser_gets_it_installed(self):
        self.browser_item()
        r = self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "updated", r.stdout + r.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.st(), "browser_ok")))
        self.assertEqual(self.rows()[("mini64", "@pw/mcp")]["smoke_before"], "fail")

    def test_current_package_browser_install_failing_is_update_failed(self):
        self.browser_item()
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "update_failed")
        self.assertIn("--priority 1", self.log("bd.log"))

    def test_current_package_with_browser_present_stays_current(self):
        self.browser_item()
        self.flag("browser_ok")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "current")

    def test_rollback_ignores_a_failing_post_step(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_bad", text="0.0.87")
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "rolled_back")


class WindowCases(Base):
    def test_outside_window_does_nothing(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(now="2026-12-09 14:00")
        self.assertEqual(r.returncode, 0)
        self.assertIn("PULADO", r.stdout)
        self.assertEqual(self.read("brew.log"), "")
        self.assertEqual(self.linked("gh"), "2.100")

    def test_force_window_runs(self):
        self.brew("gh", "2.100", "2.106")
        self.run_nu("--force-window", now="2026-12-09 14:00")
        self.assertEqual(self.status("gh"), "updated")

    def test_worker_refuses_outside_window_even_if_called_directly(self):
        self.brew("gh", "2.100", "2.106")
        cfg = json.dumps({"host": "x", "now": "2026-12-09 14:00", "manifest_path": os.path.join(self.T, "manifest.json")})
        r = self.run_nu("--worker", input_=("\n" + cfg + "\n").encode())
        self.assertIn("outside_window", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")

    def test_deadline_stops_new_items(self):
        self.brew("gh", "2.100", "2.106")
        self.run_nu(now="2026-12-09 04:45")
        self.assertEqual(self.status("gh"), "deadline")
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_dry_run_changes_nothing(self):
        self.brew("gh", "2.100", "2.106")
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu("--dry-run")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.linked("gh"), "2.100")
        self.assertNotIn("upgrade", self.read("brew.log"))
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.st(), "h", "bin", "claude"))), "2.1.340")
        self.assertFalse(os.path.exists(os.path.join(self.out, "nightly-update.jsonl")))
        self.assertEqual(self.log("bd.log") + self.log("notify.log"), "")
        self.assertIn("would_update", r.stdout)

    def test_low_disk_skips_machine(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(extra={"NU_MIN_FREE_GB": "99999999"})
        self.assertIn("skipped_disk", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")

    def test_second_run_while_locked_is_skipped(self):
        os.makedirs(self.out, exist_ok=True)
        with open(os.path.join(self.out, "lock"), "w") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            self.brew("gh", "2.100", "2.106")
            r = self.run_nu()
        self.assertIn("outra rodada em curso", r.stdout)
        self.assertEqual(self.linked("gh"), "2.100")


class MachineCases(Base):
    def fleet(self, bad: dict = None):
        for m in ("local", "mini16t", "mbpt"):
            self.brew("gh", "2.100", "2.106", m=m, bad=(bad or {}).get(m, ""))
            self.claude("2.1.340", latest="2.1.341", m=m)
            self.flag("presence", m, "livre")

    def run3(self, **kw):
        return self.run_nu(machines="mini64,mini16,mbp", **kw)

    def test_three_machines_same_version(self):
        self.fleet()
        r = self.run3()
        self.assertEqual(r.returncode, 0, r.stderr)
        for h in ("mini64", "mini16", "mbp"):
            self.assertEqual(self.status("gh", h), "updated", h + r.stdout + r.stderr)
            self.assertEqual(self.status("claude", h), "updated", h)
        self.assertIn("mesma versão", open(os.path.join(self.out, "morning-line.txt")).read())
        self.assertNotIn("TESTKEYSECRET", self.log("ssh.log") + self.all_text() + r.stdout + r.stderr, "a chave vai pela entrada padrão, nunca pelo argv do ssh")
        self.assertIn("python3 -I -c", self.log("ssh.log"), "o worker viaja por -c")

    def test_one_machine_broken_does_not_stop_the_others(self):
        self.fleet(bad={"mini16t": "2.106"})
        self.run3()
        self.assertEqual(self.status("gh", "mini16"), "rolled_back")
        self.assertEqual(self.status("gh", "mini64"), "updated")
        self.assertEqual(self.status("gh", "mbp"), "updated")
        self.assertIn("nightly-update:mini16:gh", self.log("bd.log"))
        self.assertEqual(self.linked("gh", "mini16t"), "2.100")

    def test_ssh_down_mini16_is_unreachable_with_bead_and_mbp_asleep_without(self):
        self.fleet()
        for h in ("mini16t", "mbpt"):
            os.makedirs(os.path.join(self.root, "ssh_down"), exist_ok=True)
            put(os.path.join(self.root, "ssh_down", h), "", 0o644)
        r = self.run3()
        self.assertIn("mini16: unreachable", r.stdout)
        self.assertIn("mbp: asleep", r.stdout)
        self.assertIn("nightly-update:mini16:_machine", self.log("bd.log"))
        self.assertNotIn("nightly-update:mbp", self.log("bd.log"), "MBP dormindo é esperado")
        self.assertEqual(self.status("gh", "mini64"), "updated")
        self.assertIn("NÃO atualizadas", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_mbp_in_use_paused_or_unreadable_is_not_touched(self):
        for presence, paused in (("uso", "0"), ("livre", "1"), ("", "0")):
            self.fleet()
            self.flag("presence", "mbpt", presence)
            self.flag("paused", "mbpt", paused)
            r = self.run3()
            self.assertIn("mbp: skipped_presence", r.stdout, f"presence={presence!r} paused={paused}")
            self.assertEqual(self.linked("gh", "mbpt"), "2.100")
            self.assertEqual(self.read("brew.log", "mbpt"), "")
            self.assertNotIn("nightly-update:mbp", self.log("bd.log"))
            self.tearDown_state()

    def tearDown_state(self):
        shutil.rmtree(self.out, True)
        for m in self.machines:
            shutil.rmtree(self.st(m), True)
            for d in ("cellar", "linked", "avail", "pinned", "bad", "upgrade_fail", "h/bin", "h/versions"):
                os.makedirs(os.path.join(self.st(m), d), exist_ok=True)

    def test_worker_that_dies_midway_is_incomplete(self):
        self.fleet()
        put(os.path.join(self.bin, "smokebrew"), '#!/bin/sh\n[ "$ST" = "' + self.st("mini16t") + '" ] && kill -9 $PPID\n[ "$(cat "$ST/linked/$1")" != "$(cat "$ST/bad/$1" 2>/dev/null)" ]\n')
        r = self.run3()
        self.assertIn("mini16: incomplete", r.stdout)
        self.assertIn("nightly-update:mini16:_machine", self.log("bd.log"))
        self.assertEqual(self.status("gh", "mini64"), "updated")

    def test_versions_differ_is_said(self):
        self.fleet()
        self.flag("claude_latest", "mini16t", "2.1.340")  # o mini16 não achou nada mais novo
        self.run3()
        self.assertIn("VERSÕES DIFERENTES", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_config_unreadable_with_remote_machine_is_blind(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run3(extra={"GC_SSH_CONFIG": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)
        self.assertIn("-p 4", self.log("notify.log"))
        self.assertEqual(self.linked("gh"), "2.100")

    def test_config_unreadable_local_only_still_runs(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(extra={"GC_SSH_CONFIG": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")


class ManifestCases(Base):
    def test_never_list_is_refused(self):
        for name in ("dolt", "beads", "tmux", "gascity", "bd"):
            self.manifest = {"brew": [{"name": name, "smoke": [["true"]]}]}
            self.write_cfg()
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, name)
            self.assertIn("-p 4", self.log("notify.log"))
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_default_manifest_has_nothing_from_never(self):
        src = open(SCRIPT).read()
        ns: dict = {"__name__": "nu"}
        exec(compile(src, SCRIPT, "exec"), ns)
        man = ns["load_manifest"]("")
        names = [i["name"].split("@")[0].lower() for i in man["brew"]] + [i["name"].split("/")[-1].lower() for i in man["npm"]]
        self.assertTrue(set(names).isdisjoint(ns["NEVER"]), names)
        self.assertTrue(len(man["brew"]) >= 8)

    def test_unreadable_manifest_is_blind(self):
        r = self.run_nu(extra={"NU_MANIFEST": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)
        self.assertIn("-p 4", self.log("notify.log"))


class BeadCases(Base):
    def test_existing_bead_is_commented_not_duplicated(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_list_out"), '[{"id":"ga-old1"}]', 0o644)
        self.run_nu()
        log = self.log("bd.log")
        self.assertIn("comment ga-old1", log)
        self.assertNotIn(" create ", log)

    def test_bd_down_keeps_it_pending_and_next_night_retries(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_fail"), "1\n", 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(len(self.state()["pending_beads"]), 1)
        os.unlink(os.path.join(self.root, "bd_fail"))
        self.run_nu(now="2026-12-10 01:30")
        self.assertEqual(self.state()["pending_beads"], [])
        self.assertIn("create", self.log("bd.log"))


    def test_bd_list_unreadable_never_creates_a_duplicate(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_list_fail"), "1\n", 0o644)  # só o list falha: o create funcionaria, e duplicaria uma bead que talvez exista
        self.run_nu()
        self.assertNotIn(" create ", self.log("bd.log"))
        self.assertEqual(len(self.state()["pending_beads"]), 1)


class StateCases(Base):
    def test_corrupt_state_is_kept_as_evidence_and_the_night_still_runs(self):
        self.brew("gh", "2.100", "2.106")
        os.makedirs(self.out, exist_ok=True)
        put(os.path.join(self.out, "state.json"), "{ isto nao e json", 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertIn("isto nao e json", open(os.path.join(self.out, "state.json.corrupt")).read())
        self.assertIn("ilegível", r.stderr)


class ReportCases(Base):
    def night(self, d: str, versions: dict, fail: int = 0, state: str = "ok"):
        with open(os.path.join(self.out, "nightly-update.jsonl"), "a") as f:
            for h, v in versions.items():
                f.write(json.dumps({"night": d, "host": h, "machine_state": state}) + "\n")
                f.write(json.dumps({"night": d, "host": h, "tool": "claude", "kind": "claude", "status": "updated", "before": v, "after": v}) + "\n")
            for i in range(fail):
                f.write(json.dumps({"night": d, "host": "mini64", "tool": f"gh{i}", "kind": "brew", "status": "rolled_back"}) + "\n")

    def streak(self) -> int:
        r = self.run_nu("--report")
        self.assertEqual(r.returncode, 0, r.stderr)
        return int(r.stdout.strip().splitlines()[-1].split(":")[1].split("(")[0])

    def test_three_good_nights(self):
        os.makedirs(self.out, exist_ok=True)
        same = {"mini64": "2.1.341", "mini16": "2.1.341", "mbp": "2.1.341"}
        for d in ("2026-12-07", "2026-12-08", "2026-12-09"):
            self.night(d, same)
        self.assertEqual(self.streak(), 3)

    def test_failure_or_different_version_or_gap_breaks_it(self):
        os.makedirs(self.out, exist_ok=True)
        same = {"mini64": "2.1.341", "mini16": "2.1.341", "mbp": "2.1.341"}
        self.night("2026-12-06", same)
        self.night("2026-12-07", same, fail=1)
        self.night("2026-12-08", dict(same, mbp="2.1.340"))
        self.night("2026-12-09", same)
        self.assertEqual(self.streak(), 1)
        shutil.rmtree(self.out)
        os.makedirs(self.out)
        self.night("2026-12-07", same)
        self.night("2026-12-09", same)  # buraco no dia 08
        self.assertEqual(self.streak(), 1)

    def test_missing_machine_is_not_a_good_night(self):
        os.makedirs(self.out, exist_ok=True)
        for d in ("2026-12-07", "2026-12-08", "2026-12-09"):
            self.night(d, {"mini64": "2.1.341", "mini16": "2.1.341"})
        self.assertEqual(self.streak(), 0)


def run_suite() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    return 0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1


MUTANTS = [  # (nome, trecho exato do nightly-update.py, troca, teste que TEM que reprovar): cada mutante roda só o seu teste
    ("M1 rollback_failed escondido como rolled_back", 'row["status"] = "rollback_failed" if err else "rolled_back"', 'row["status"] = "rolled_back"', "BrewCases.test_rollback_that_does_not_roll_back"),
    ("M2 sem conferir a volta", 'if back != before or sback == "fail":', "if False:", "BrewCases.test_rollback_command_ok_but_state_wrong_is_caught"),
    ("M3 volta atrás mesmo quando já falhava antes", 'elif sa == "fail" and sb == "fail":', 'elif False:', "BrewCases.test_broken_before_is_not_rolled_back"),
    ("M4 retenção ignorada", 'if cand != "?" and holds.get(f"{host}:{tool.name}") == cand:', "if False:", "BrewCases.test_rollback_and_hold_next_night"),
    ("M5 NEVER aceita dolt", 'base in NEVER', "False", "ManifestCases.test_never_list_is_refused"),
    ("M6 janela ignorada no orquestrador", "if not a.force_window and not (WINDOW[0] <= now.hour < WINDOW[1]):", "if False:", "WindowCases.test_outside_window_does_nothing"),
    ("M7 janela ignorada no worker", 'if not cfg.get("force_window") and not (WINDOW[0] * 60 <= mins < WINDOW[1] * 60):', "if False:", "WindowCases.test_worker_refuses_outside_window_even_if_called_directly"),
    ("M8 presença: «uso» atualiza", 'if kv.get("presence") != "livre" or kv.get("paused", "1") != "0":', "if False:", "MachineCases.test_mbp_in_use_paused_or_unreadable_is_not_touched"),
    ("M9 máscara da chave removida", 'return KEY_RE.sub("sk-ant-***", " ".join(str(s).split()))[:n]', 'return " ".join(str(s).split())[:n]', "ClaudeCases.test_rollback_relinks_and_key_is_masked_in_failure_text"),
    ("M10 worker sem linha final conta como ok", "if not ended:", "if False:", "MachineCases.test_worker_that_dies_midway_is_incomplete"),
    ("M11 índice ilegível vira «nada a atualizar»", 'ctx["brew_outdated"] = {x["name"]: x for x in json.loads(o.out)["formulae"]} if o.rc == 0 else None', 'ctx["brew_outdated"] = {}', "BrewCases.test_unreadable_index_is_error_not_current"),
    ("M12 dry-run instala", 'if dry:\n            row["status"] = "would_update"', 'if False:\n            row["status"] = "would_update"', "WindowCases.test_dry_run_changes_nothing"),
    ("M13 prazo das 04:30 ignorado", 'if not cfg.get("force_window") and now.hour * 60 + now.minute >= last:', "if False:", "WindowCases.test_deadline_stops_new_items"),
    ("M14 bd fora cria duplicata (None lido como vazio)", "    if bid is None:\n        return False", "    if False:\n        return False", "BeadCases.test_bd_list_unreadable_never_creates_a_duplicate"),
    ("M15 chave na linha de comando do ssh", 'payload = (key + "\\n" + json.dumps(cfg) + "\\n").encode()\n        r = sh([SSH]', 'payload = (json.dumps(cfg) + "\\n").encode()\n        rcmd += " --key " + key\n        r = sh([SSH]', "MachineCases.test_three_machines_same_version"),
    ("M17 pacote em dia nunca instala o browser que falta", 'if not dry and getattr(tool, "has_refresh", lambda: False)():', 'if False:', "NpmCases.test_current_package_with_missing_browser_gets_it_installed"),
    ("M16 cota lida como falha da versão", "if QUOTA_RE.search(r.text):", "if False:", "ClaudeCases.test_quota_is_unknown_not_a_failure"),
]


def run_mutants() -> int:
    from concurrent.futures import ThreadPoolExecutor
    src = open(SCRIPT).read()

    def one(m: tuple) -> tuple:
        name, old, new, test = m
        if src.count(old) < 1:
            return name, "INAPLICÁVEL (trecho não encontrado: ajuste o mutante)"
        d = tempfile.mkdtemp(prefix="nu-mut-")
        try:
            p = os.path.join(d, "nightly-update.py")
            with open(p, "w") as f:
                f.write(src.replace(old, new, 1))
            r = subprocess.run([sys.executable, "-I", os.path.realpath(__file__), test], env=dict(os.environ, NU_SCRIPT=p), capture_output=True, text=True, timeout=600)
            return name, "MORTO" if r.returncode != 0 else "SOBREVIVEU"
        finally:
            shutil.rmtree(d, True)

    with ThreadPoolExecutor(max_workers=4) as ex:
        res = list(ex.map(one, MUTANTS))
    for name, v in res:
        print(f"{name}: {v}", file=sys.stderr)
    bad = [n for n, v in res if v != "MORTO"]
    print((f"mutantes que NÃO morreram: {'; '.join(bad)}" if bad else f"{len(MUTANTS)} mutantes, todos mortos"), file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    if "--mutants" in sys.argv:
        sys.exit(run_mutants())
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    if names:
        res = unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(unittest.defaultTestLoader.loadTestsFromNames(names, sys.modules[__name__]))
        sys.exit(0 if res.wasSuccessful() else 1)
    sys.exit(run_suite())
