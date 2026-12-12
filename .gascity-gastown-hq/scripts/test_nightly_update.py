#!/usr/bin/env -S python3 -I
"""test_nightly_update.py — hermético: o brew e o resto são stubs; nada toca o brew real da máquina (ga-3gh8dx7.1, fatias 1 a 4).

Contents
  Casos · Mutantes · Como roda

CASOS  brew: atualiza · volta atrás (e retém a versão ruim na noite seguinte) · volta que NÃO volta (rollback_failed; link que mente) · já quebrava antes · pinned/ausente/atual · comando de atualizar falha · índice ilegível = error, nunca atual · worker que morre = incomplete (e diz o item em curso) · prefixo do brew ilegível = error antes de qualquer upgrade
  tabela de decisão (`decide()`, todas as 108 combinações): só `updated` com comando 0 + versão lida e diferente + fumaça ok · comando 0 e versão igual com fumaça quebrada volta atrás · versão depois ilegível nunca é updated/current e não solta a retenção · fumaça sem resposta = kept_unknown, e a volta com fumaça sem resposta diz «NÃO conferida» · linha da manhã conta `deadline` e máquina incompleta · estouro de prazo mata os netos que saíram do grupo · passo NOVO quebrado sempre volta atrás e só passo velho é broken_before (`new_fail`)
  alarme (fatia 2): rolled_back/update_failed = bead P1, rollback_failed = P0 + notify P4, máquina incompleta = bead `_machine` · UMA bead por rótulo (já há → comenta) · `bd list` que falha NÃO cria e a bead fica pendente para a noite seguinte · `create` sem id não conta · pendente torto no state.json é descartado e os holds e a fila são gravados antes do log, da linha e do `bd` (prio True/1.0 e a fila que não é lista: test_nightly_update_pending_beads.py, travado) · `holds` que não é objeto é descartado com aviso (test_nightly_update_holds.py, travado) · notify que falha diz no stderr · rodada cega faz notify P4 (o --dry-run não)
  janela e prazo: fora de 00-06h · depois das 04:30 · --force-window · --dry-run não muda nada · disco baixo · lock · manifest com NEVER (dolt, bd, tmux..., inclusive com prefixo de tap) recusado · manifest sem lista `brew` / ilegível / NU_NOW ou NU_LAST_START tortos = rodada cega · estado ilegível guardado
claude (fatia 3): atualiza com chamada real e a chave nunca vaza (log, estado, bead, notify, argv) · fumaça ruim volta o symlink e mascara a chave no erro · sem chave = kept_unknown (não ok; com o `claude update` saindo 0 não volta atrás) · cota da conta = kept_unknown, sem bead · nada mais novo = current · chave pelo provider de verdade · item `claude` torto no manifest = rodada cega
  gate da fatia 3: erro de API/rede/chave (503, «Connection error», 401) = kept_unknown, nunca volta atrás nem P0, com a versão igual ou mudada (com o `claude update` saindo 0) · só prova de defeito do binário é `fail` (sinal de falha, saiu 0 com lixo; SIGKILL e prazo não) · versão igual com a fumaça falhando = kept_unknown · a versão retida volta na hora (`held`), sem chamada de modelo NELA e sem bead, e uma versão diferente sai da retenção · symlink quebrado = error, não «ausente» · «mesma versão» só com 2+ máquinas
  gate 2 da fatia 3: a chave cortada ao meio pela janela do tail() continua mascarada (chave de 108 caracteres, todo corte varrido, nenhum trecho de 12+ caracteres em nada que o job grava) · `fail` só com ENOENT/EACCES/ENOEXEC no spawn ou sinal de falha (EAGAIN/ENOMEM, SIGKILL no --version e UMA amostra sem texto são `unknown`) · chave que o provider aceita e o worker recusaria aparece na linha da manhã · config de host torta é dita, não «nenhum host segue o pool»
  gate 3 da fatia 3: a retida cuja volta falha é `rollback_failed` (P0), não um `held` calado, e o teste passa por `held` + erro de verdade (o stub lê $0 antes de apagar a versão antiga: antes a versão nova nascia com 0 bytes e o caso caía na rota «versão ilegível», que também acaba em rollback_failed) · cada ponto de `no_failure_text…` cai no ramo que o nome promete · `result` que não é texto (null, ausente, número, lista) é `unknown`, nunca `ok` · a bead diz QUAL versão reprovou (título e descrição) · NU_KEY_CMD que sai 0 sem chave não vira «rc 0»
MUTANTES  `--mutants` aplica trocas no nightly-update.py (cópia) e exige que o teste escolhido REPROVE com cada uma (`arquivo/Classe.teste` roda o caso de outro arquivo de teste): um teste que só passa não prova nada.
Como roda: `python3 -I scripts/test_nightly_update.py [Classe.teste ...]` (NU_SCRIPT troca o alvo) · `... --mutants`. Os 7 achados RARO do gate (ga-a32iyof) têm os casos em test_nightly_update_raro.py (travado, mesmo arnês); os mutantes deles rodam por aqui («arquivo/Classe.teste»). A fatia 4 (pacotes npm: MCP e browser do Playwright) tem os casos em test_nightly_update_npm.py (mesmo arnês, stubs de npm, pós-passo e servidor MCP) e os mutantes M99-M131 daqui. Os 2 achados RARO do gate nela (ga-ynnscvo: pedido do servidor MCP com o id esperado, e o prazo de abrir o browser do Playwright) têm os casos em test_nightly_update_npm_raro.py (travado, mesmo arnês; o node de verdade roda só o snippet do browser contra um playwright-core de mentira) e os mutantes M132-M142 daqui. A fatia 5 (mini16/MBP por ssh, --report e o plist) tem os casos em test_nightly_update_machines.py e os mutantes M143-M170 daqui.
"""
from __future__ import annotations

import base64
import errno
import fcntl
import hashlib
import itertools
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.environ.get("NU_SCRIPT") or os.path.join(HERE, "nightly-update.py")
# o tamanho de uma sk-ant-oat01 de verdade (108 caracteres; o corpo é base64 de sha256, sem trecho repetido): com uma chave curta a janela do tail() a engolia inteira e o corte no meio nunca acontecia
KEY = "sk-ant-oat01-" + base64.urlsafe_b64encode(b"".join(hashlib.sha256(b"nu-key-%d" % i).digest() for i in range(3))).decode().rstrip("=")[:95]
NIGHT = "2026-12-09 01:30"

BREW = r'''#!/bin/sh
echo "$*" >> "$ST/brew.log"
C="$ST/cellar"
case "$1" in
  update) [ -e "$ST/update_fail" ] && { echo "update boom" >&2; exit 1; }; exit 0;;
  --cellar) echo "$C";;
  --prefix) [ -e "$ST/prefix_fail" ] && exit 1; cd "$(dirname "$0")/.." && pwd;;  # o prefixo é o pai da pasta do brew: <prefixo>/bin/brew, como no Homebrew de verdade
  list) ls "$C" 2>/dev/null;;
  outdated)
    [ -e "$ST/outdated_garbage" ] && { echo "isto nao e json"; exit 0; }
    printf '{"formulae":['; sep=""
    for f in $(ls "$ST/avail" 2>/dev/null); do
      pin=false; [ -e "$ST/pinned/$f" ] && pin=true
      printf '%s{"name":"%s","installed_versions":["%s"],"current_version":"%s","pinned":%s}' "$sep" "$f" "$(cat "$ST/linked/$f")" "$(cat "$ST/avail/$f")" "$pin"; sep=","
    done; printf '],"casks":[]}\n';;
  info)
    f="$3"; [ -e "$ST/info_garbage_after_upgrade" ] && [ -e "$ST/upgraded/$f" ] && { echo "isto nao e json"; exit 0; }
    lk=null; [ -s "$ST/linked/$f" ] && lk="\"$(cat "$ST/linked/$f")\""
    inst=""; sep=""; for v in $(ls "$C/$f" 2>/dev/null | sort -V); do inst="$inst$sep{\"version\":\"$v\"}"; sep=","; done
    printf '{"formulae":[{"name":"%s","linked_keg":%s,"installed":[%s]}]}\n' "$f" "$lk" "$inst";;
  upgrade)
    f="$3"; mkdir -p "$ST/upgraded"; : > "$ST/upgraded/$f"
    [ -e "$ST/upgrade_fail/$f" ] && { echo "upgrade boom" >&2; exit 1; }
    [ -e "$ST/upgrade_noop/$f" ] && exit 0  # rc 0 e a versão ligada não anda
    new=$(cat "$ST/avail/$f"); mkdir -p "$C/$f/$new"; echo "$new" > "$ST/linked/$f"; rm -f "$ST/avail/$f";;
  unlink) rm -f "$ST/linked/$2";;
  link)
    f="$3"; mkdir -p "$ST/relinked"; : > "$ST/relinked/$f"; [ -e "$ST/link_heals" ] && rm -f "$ST/upgraded/$f"
    [ -e "$ST/link_fail" ] && { echo "link boom" >&2; exit 1; }
    [ -e "$ST/link_wrong" ] && { echo bogus > "$ST/linked/$f"; exit 0; }
    ls "$C/$f" | sort -V | tail -1 > "$ST/linked/$f";;
  *) exit 0;;
esac
'''
SMOKEBREW = r'''#!/bin/sh
[ -e "$ST/break_after_upgrade/$1" ] && [ -e "$ST/upgraded/$1" ] && exit 1  # quebra DEPOIS do upgrade com a MESMA versão ligada (dependência puxada)
[ -e "$ST/hang_after_upgrade/$1" ] && [ -e "$ST/upgraded/$1" ] && [ ! -e "$ST/relinked/$1" ] && sleep 30
[ -e "$ST/hang_after_link/$1" ] && [ -e "$ST/relinked/$1" ] && sleep 30
! grep -qxF "$(cat "$ST/linked/$1" 2>/dev/null)" "$ST/bad/$1" 2>/dev/null
'''


BD = r'''#!/bin/sh
echo "$*" >> "$ST_ROOT/bd.log"
case "$3" in
  list) { [ -e "$ST_ROOT/bd_fail" ] || [ -e "$ST_ROOT/bd_list_fail" ]; } && exit 1; cat "$ST_ROOT/bd_list_out" 2>/dev/null || echo "[]";;
  create) [ -e "$ST_ROOT/bd_fail" ] && exit 1; [ -e "$ST_ROOT/bd_kill" ] && kill -9 $PPID; [ -e "$ST_ROOT/bd_noid" ] && exit 0; echo "nu-bead-1";;
  comment) [ -e "$ST_ROOT/bd_fail" ] && exit 1; exit 0;;
esac
'''
CLAUDE = r'''#!/bin/sh
V=__V__
BIN="$HOME/bin/claude"; VD="$HOME/versions"
case "$1" in
  --version) [ "$V" = "$(cat "$ST/claude_noversion" 2>/dev/null)" ] && { echo "boom: --version quebrada" >&2; exit 3; }; echo "$V (Claude Code)";;
  update)
    for f in api bad; do [ -e "$ST/claude_${f}_next" ] && mv "$ST/claude_${f}_next" "$ST/claude_$f"; done
    [ -e "$ST/claude_update_fail" ] && { echo "update boom" >&2; exit 1; }
    L=$(cat "$ST/claude_latest" 2>/dev/null); { [ -z "$L" ] || [ "$L" = "$V" ]; } && { echo "up to date"; exit 0; }
    sed "s/^V=.*/V=$L/" "$0" > "$VD/$L"; chmod +x "$VD/$L"  # a nova nasce de $0 (o symlink para a de antes) ANTES do rm: apagar a antiga primeiro deixa $0 apontando para o nada e o `>` já esvaziou versions/$L (0 bytes, não executa: ENOEXEC)
    [ -e "$ST/claude_update_rm_old" ] && rm -f "$VD/$V"
    ln -sfn "$VD/$L" "$BIN"; echo updated;;
  install) [ -e "$ST/claude_install_fail" ] && exit 1; [ -e "$VD/$2" ] || { sed "s/^V=.*/V=$2/" "$0" > "$VD/$2"; chmod +x "$VD/$2"; }; ln -sfn "$VD/$2" "$BIN";;
  -p)
    echo "$*" >> "$ST/claude_argv"  # o argv da chamada real: all_text() o varre, então «a chave nunca vai por argv» é provado, não só dito
    [ -z "$CLAUDE_CODE_OAUTH_TOKEN" ] && { echo '{"is_error":true,"result":"not logged in"}'; exit 1; }
    echo "$CLAUDE_CODE_OAUTH_TOKEN" | cut -c1-7 > "$ST/token_prefix_seen"; echo "$V" >> "$ST/p_calls"
    [ -e "$ST/claude_quota" ] && { echo "{\"is_error\":true,\"result\":\"Claude usage limit reached for token=$CLAUDE_CODE_OAUTH_TOKEN; it resets at 5pm, so wait and try again later\"}"; exit 1; }  # a chave ecoada NO MEIO do texto da cota, com 40+ caracteres depois
    case "$(cat "$ST/claude_api" 2>/dev/null)" in  # a API/rede/chave com problema: NÃO é defeito da versão, seja qual for a versão
      503) echo '{"is_error":true,"result":"API Error: 503 upstream unavailable"}'; exit 1;;
      conn) echo "Connection error." >&2; exit 1;;
      auth) echo '{"is_error":true,"result":"Invalid API key - Please run /login"}'; exit 1;;
    esac
    [ "$V" = "$(cat "$ST/claude_bad" 2>/dev/null)" ] && { echo "boom token=$CLAUDE_CODE_OAUTH_TOKEN while talking to the api, retrying later, please wait and then try again" >&2; echo "garbled output, not json"; exit 0; }  # versão ruim de verdade: sai 0 e devolve lixo; a chave ecoada NO MEIO do erro, com 60+ caracteres depois dela
    echo '{"type":"result","is_error":false,"result":"OK","duration_ms":429}';;
esac
'''
NOTIFY = '#!/bin/sh\necho "$*" >> "$ST_ROOT/notify.log"\n[ -e "$ST_ROOT/notify_fail" ] && exit 1\nexit 0\n'

SECRET = '#!/bin/sh\necho "%s"\n' % KEY


def put(path: str, text: str, mode: int = 0o755) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


def key_fragments(text: str, k: int = 12) -> list:
    """os trechos de k caracteres do CORPO da chave que aparecem em `text`. Procurar só o prefixo ou um marcador deixa passar a chave cortada ao meio: sem o sk-ant- o que sobra já não casa com a máscara."""
    body = KEY[len("sk-ant-oat01-"):]
    return [body[i:i + k] for i in range(len(body) - k + 1) if body[i:i + k] in text]


def load_module() -> dict:
    """o nightly-update.py (ou o NU_SCRIPT) carregado como módulo, para as funções puras: o worker de verdade só roda por subprocesso."""
    ns: dict = {"__name__": "nu", "__file__": SCRIPT}
    exec(compile(open(SCRIPT).read(), SCRIPT, "exec"), ns)
    return ns


class Base(unittest.TestCase):
    def setUp(self):
        self.T = tempfile.mkdtemp(prefix="nu-test-")
        self.addCleanup(shutil.rmtree, self.T, True)
        self.root, self.out, self.bin = (os.path.join(self.T, d) for d in ("st", "out", "bin"))
        put(os.path.join(self.bin, "brew"), BREW)
        put(os.path.join(self.bin, "smokebrew"), SMOKEBREW)
        put(os.path.join(self.bin, "bd"), BD)
        put(os.path.join(self.bin, "notify"), NOTIFY)
        put(os.path.join(self.bin, "secret"), SECRET)
        for d in ("cellar", "linked", "avail", "pinned", "bad", "upgrade_fail", "h/bin", "h/versions"):
            os.makedirs(os.path.join(self.st(), d), exist_ok=True)
        self.manifest = {"brew": [{"name": "gh", "smoke": [["smokebrew", "gh"]]}, {"name": "jq", "smoke": [["smokebrew", "jq"]]}]}
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def st(self) -> str:
        return os.path.join(self.root, "local")

    def brew(self, f: str, linked: str, avail: str = "", pinned: bool = False, bad: str = "") -> None:
        s = self.st()
        os.makedirs(os.path.join(s, "cellar", f, linked), exist_ok=True)
        put(os.path.join(s, "linked", f), linked + "\n", 0o644)
        if avail:
            put(os.path.join(s, "avail", f), avail + "\n", 0o644)
        if pinned:
            put(os.path.join(s, "pinned", f), "", 0o644)
        if bad:
            put(os.path.join(s, "bad", f), bad + "\n", 0o644)

    def flag(self, name: str, text: str = "1") -> None:
        put(os.path.join(self.st(), name), text + "\n", 0o644)

    def claude(self, ver: str, latest: str = "", bad: str = "", api_next: str = "", bad_next: str = "", noversion: str = "") -> None:
        vd = os.path.join(self.st(), "h", "versions")
        put(os.path.join(vd, ver), CLAUDE.replace("__V__", ver))
        link = os.path.join(self.st(), "h", "bin", "claude")
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink(os.path.join(vd, ver), link)
        for name, v in (("claude_latest", latest), ("claude_bad", bad), ("claude_api_next", api_next), ("claude_bad_next", bad_next), ("claude_noversion", noversion)):
            if v:
                self.flag(name, v)
        self.manifest["claude"] = {"bin": "~/bin/claude", "versions": "~/versions"}
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def linked_claude(self) -> str:
        return os.path.basename(os.path.realpath(os.path.join(self.st(), "h", "bin", "claude")))

    def all_text(self) -> str:
        """tudo que o job escreveu em qualquer lugar (saída, estado, logs dos stubs): para provar que a chave não vaza."""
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

    def assertNoKey(self, text: str, where: str = "") -> None:
        found = key_fragments(text)
        self.assertEqual(found[:2], [], f"{len(found)} trecho(s) de 12 caracteres da chave vazaram {where}")

    def pool_provider(self, host: dict = None) -> dict:
        """a config do provider de verdade (gc-session-ssh) com a conta do pool: o `extra` do run_nu que o faz achar a chave. `host` troca a entrada do host."""
        put(os.path.join(self.T, "acct.json"), json.dumps({"current": "pool@example.com"}), 0o644)
        ent = host or {"ssh": "hetznert", "cap": 1, "remote_root": "/x/bundle", "remote_home": "/x", "claude_account": {"current_file": os.path.join(self.T, "acct.json"), "secret": os.path.join(self.bin, "secret")}}
        put(os.path.join(self.T, "ssh.json"), json.dumps({"hosts": {"hetzner": ent}}), 0o644)
        return {"NU_KEY_CMD": "", "GC_SSH_CONFIG": os.path.join(self.T, "ssh.json")}

    def run_nu(self, *args: str, now: str = NIGHT, key: bool = True, extra: dict = None, input_: bytes = None) -> subprocess.CompletedProcess:
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": os.path.join(self.st(), "h"), "ST": self.st(), "ST_ROOT": self.root, "NU_OUT": self.out,
               "NU_BD": os.path.join(self.bin, "bd"), "NU_NOTIFY": os.path.join(self.bin, "notify"), "GC_CITY_PATH": self.T,
               "NU_MANIFEST": os.path.join(self.T, "manifest.json"), "NU_NOW": now, "NU_KEY_CMD": os.path.join(self.bin, "secret") if key else "/usr/bin/false", "NU_MIN_FREE_GB": "0.001", "NU_MACHINE_TIMEOUT_S": "120",
               "NU_MACHINES": "mini64"}  # só esta máquina: o padrão de produção são as três, e nenhum teste fora do test_nightly_update_machines.py pode chegar ao ssh
        env.update(extra or {})
        return subprocess.run([sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True, env=env, timeout=240, input=input_ and input_.decode())

    def rows(self) -> dict:
        """{ferramenta: linha} da última noite gravada."""
        out: dict = {}
        try:
            with open(os.path.join(self.out, "nightly-update.jsonl")) as f:
                for ln in f:
                    r = json.loads(ln)
                    if "tool" in r:
                        out[r["tool"]] = r
        except FileNotFoundError:
            pass
        return out

    def status(self, tool: str) -> str:
        r = self.rows().get(tool)
        return r["status"] if r else "<sem linha>"

    def read(self, rel: str) -> str:
        try:
            with open(os.path.join(self.st(), rel)) as f:
                return f.read().strip()
        except OSError:
            return ""

    def log(self, name: str) -> str:
        """bd.log / notify.log: o que os stubs de bd e notify receberam (raiz ST_ROOT, uma por teste)."""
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

    def linked(self, f: str) -> str:
        return self.read(f"linked/{f}")

class BrewCases(Base):
    def test_updated(self):
        self.brew("gh", "2.100", "2.106")
        self.brew("jq", "1.8", "")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.status("jq"), "current")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertIn("gh", open(os.path.join(self.out, "morning-line.txt")).read())
        self.assertEqual(self.state().get("holds"), {})
        self.assertEqual(self.log("bd.log"), "", "noite boa não toca no bd")
        self.assertEqual(self.log("notify.log"), "", "noite boa não notifica")

    def test_rollback_and_hold_next_night(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertEqual(self.linked("gh"), "2.100", "a versão de antes tem que voltar a ser a ligada")
        self.assertEqual(sorted(os.listdir(os.path.join(self.st(), "cellar", "gh"))), ["2.100"], "o keg novo sai do caminho")
        self.assertTrue(any(n.startswith("gh-2.106-") for n in os.listdir(os.path.join(self.st(), "cellar", ".nu-quarantine"))))
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"})
        self.assertIn("create", self.log("bd.log"))
        self.assertIn("nightly-update:mini64:gh", self.log("bd.log"))
        self.assertIn("--priority 1", self.log("bd.log"))
        self.assertIn("-p 3", self.log("notify.log"))
        upgrades = self.read("brew.log").count("upgrade")
        put(os.path.join(self.st(), "avail", "gh"), "2.106\n", 0o644)  # o brew oferece a MESMA versão ruim de novo
        r = self.run_nu()
        self.assertEqual(self.status("gh"), "held")
        self.assertEqual(self.log("bd.log").count(" create "), 1, "a retida na noite seguinte não abre outra bead")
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
        self.assertIn("NÃO VOLTOU", self.rows()["gh"]["detail"])

    def test_broken_before_is_not_rolled_back(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.st(), "bad", "gh"), "2.100\n2.106\n", 0o644)  # nem a de antes nem a de depois passam: não é da atualização
        self.run_nu()
        self.assertEqual(self.status("gh"), "broken_before")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertNotIn("create", self.log("bd.log"), "já quebrada antes não é defeito da atualização: só a linha da manhã")
        self.assertEqual(self.log("notify.log"), "")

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
        self.assertIn("-p 3", self.log("notify.log"))

    def test_unreadable_index_is_error_not_current(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("outdated_garbage")
        self.run_nu()
        self.assertEqual(self.status("gh"), "error")
        self.assertNotIn("upgrade", self.read("brew.log"))

    def test_unreadable_brew_prefix_is_error_before_any_upgrade(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("prefix_fail")  # `brew --prefix` sai com erro: não sei qual binário a fumaça exercita
        self.run_nu()
        self.assertEqual(self.status("gh"), "error")
        self.assertIn("prefixo do brew ilegível", self.rows()["gh"]["detail"])
        self.assertNotIn("upgrade", self.read("brew.log"))

    # ---- gate ga-3gh8dx7.1 tentativa 1: combinações que chegavam a um estado bom SEM prova
    def test_upgrade_ok_same_version_smoke_breaks_is_rolled_back_not_current(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("upgrade_noop/gh")  # rc 0, a versão ligada NÃO anda
        self.flag("break_after_upgrade/gh")  # mas a fumaça depois do comando falha (dependência puxada)
        self.flag("link_heals")  # e religar desfaz o estrago
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        row = self.rows()["gh"]
        self.assertEqual((row["smoke_before"], row["smoke_after"]), ("ok", "fail"))
        self.assertEqual(row["status"], "rolled_back", "fumaça quebrou depois do upgrade: não pode ficar `current`")
        self.assertEqual(self.linked("gh"), "2.100")
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"}, "reprovou a candidata (e o que ela puxou), não a versão instalada")
        self.assertIn("gh(rolled_back)", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_upgrade_ok_same_version_smoke_breaks_and_rollback_cannot_heal_is_loud(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("upgrade_noop/gh")
        self.flag("break_after_upgrade/gh")  # sem `link_heals`: a volta não conserta
        self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed")
        self.assertIn("gh(rollback_failed)", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_upgrade_ok_same_version_and_smoke_ok_with_a_known_candidate_is_not_current(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("upgrade_noop/gh")  # o brew prometeu 2.106, o comando saiu 0 e nada mudou
        self.run_nu()
        self.assertEqual(self.status("gh"), "update_failed")
        self.assertIn("2.106", self.rows()["gh"]["detail"])

    def test_unreadable_version_after_upgrade_is_never_updated_and_keeps_holds(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("info_garbage_after_upgrade")  # o upgrade anda, a leitura da versão depois não responde
        os.makedirs(self.out, exist_ok=True)
        put(os.path.join(self.out, "state.json"), json.dumps({"holds": {"mini64:gh": "2.099"}}), 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        row = self.rows()["gh"]
        self.assertEqual(row["status"], "kept_unknown", "versão depois ilegível: nunca `updated`")
        self.assertEqual(row["after"], "")
        self.assertIn("ilegível", row["detail"])
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.099"}, "só `updated` solta a retenção")
        self.assertIn("sem como julgar (?): mini64/gh", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_upgrade_command_fails_and_version_unreadable_is_a_failure_not_updated(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("upgrade_fail/gh")
        self.flag("info_garbage_after_upgrade")
        self.run_nu()
        self.assertEqual(self.status("gh"), "update_failed")
        self.assertIn("gh(update_failed)", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_unreadable_version_and_broken_smoke_is_loud(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")  # a fumaça depois falha E não dá para ler qual keg é o novo
        self.flag("info_garbage_after_upgrade")
        self.run_nu()
        self.assertEqual(self.status("gh"), "rollback_failed", "não sei o que está instalado e quebrou: o estado mais grave, nunca `rolled_back`/`current`")

    def test_smoke_with_no_answer_after_upgrade_is_kept_unknown(self):
        self.brew("gh", "2.100", "2.106")
        self.flag("hang_after_upgrade/gh")
        r = self.run_nu(extra={"NU_SMOKE_TIMEOUT_S": "1"})
        self.assertEqual(r.returncode, 0, r.stderr)
        row = self.rows()["gh"]
        self.assertEqual((row["status"], row["smoke_after"]), ("kept_unknown", "unknown"))
        self.assertEqual(self.linked("gh"), "2.106", "sem prova de que quebrou, não desfaz")

    def test_rollback_whose_smoke_gets_no_answer_says_not_verified(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        self.flag("hang_after_link/gh")  # a fumaça DEPOIS da volta estoura o prazo
        self.run_nu(extra={"NU_SMOKE_TIMEOUT_S": "1"})
        row = self.rows()["gh"]
        self.assertEqual(row["status"], "rolled_back")  # a versão voltou (conferida)
        self.assertEqual(row["smoke_back"], "unknown")
        self.assertIn("NÃO conferida", row["detail"])

    def test_decide_table_every_combination(self):
        ns = load_module()
        decide = ns["decide"]
        valid = {"updated", "current", "update_failed", "kept_unknown", "broken_before", "rollback"}
        n = 0
        for ok in (True, False):
            for after in ("", "1.0", "2.0"):  # "" = ilegível · "1.0" = igual à de antes · "2.0" = mudou
                for cand in ("?", "2.0"):
                    for sb in ("ok", "fail", "unknown"):
                        for sa in ("ok", "fail", "unknown"):
                            act, why = decide(ok, "1.0", after, cand, sb, sa)
                            key = (ok, after, cand, sb, sa)
                            n += 1
                            self.assertIn(act, valid, key)
                            if act == "updated":
                                self.assertTrue(ok and after not in ("", "1.0") and sa == "ok", key)
                            if act == "current":
                                self.assertTrue(ok and after == "1.0" and sa == "ok" and cand == "?", key)
                            if after == "":
                                self.assertNotIn(act, ("updated", "current"), key)
                            if sa == "fail":
                                nothing_installed = cand == "?" and after == "1.0"  # claude: versão igual = nada foi instalado, nada a desfazer
                                self.assertEqual(act, "broken_before" if sb == "fail" else "kept_unknown" if nothing_installed else "rollback", key)
                            else:
                                self.assertNotEqual(act, "broken_before", key)
                                if act == "rollback":  # fumaça sem resposta + comando com erro + versão mudou: ferramenta pela metade
                                    self.assertTrue(sa == "unknown" and not ok and after not in ("", "1.0"), key)
                            if act != "updated" and act != "current" and act != "rollback":
                                self.assertTrue(why or act == "broken_before", key)
        self.assertEqual(n, 2 * 3 * 2 * 3 * 3)

    def test_decide_a_new_failing_step_always_rolls_back_and_only_old_ones_are_broken_before(self):
        decide = load_module()["decide"]
        for ok, after, cand, sb in itertools.product((True, False), ("", "1.0", "2.0"), ("?", "2.0"), ("ok", "fail", "unknown")):
            nothing_installed = cand == "?" and after == "1.0"  # claude: a candidata «?» com a versão igual = nada foi instalado, então não há o que desfazer (a volta para a mesma versão só inventaria um rollback_failed): fica `kept_unknown`, só o brew tem candidata conhecida
            self.assertEqual(decide(ok, "1.0", after, cand, sb, "fail", True)[0], "kept_unknown" if nothing_installed else "rollback", (ok, after, cand, sb))
            self.assertEqual(decide(ok, "1.0", after, cand, sb, "fail", False)[0], "broken_before" if sb == "fail" else "kept_unknown" if nothing_installed else "rollback", (ok, after, cand, sb))

    def test_morning_line_counts_deadline_and_incomplete(self):
        ns = load_module()
        res = [{"host": "mini64", "state": "ok", "detail": "", "rows": [{"tool": "gh", "status": "updated"}, {"tool": "jq", "status": "deadline"}, {"tool": "git", "status": "update_failed"}], "machine": []},
               {"host": "mini16", "state": "incomplete", "detail": "o worker acabou sem a linha final (rc -9); item em curso: uv", "rows": [], "machine": []}]
        line = ns["morning_line"](res, "2026-12-09")
        self.assertIn("SEM RODAR (passou do prazo): mini64/jq", line)
        self.assertIn("update_failed", line)
        self.assertIn("NÃO TERMINOU", line)
        self.assertIn("item em curso: uv", line)

    def test_timeout_kills_children_that_left_the_process_group(self):
        ns = load_module()
        pidfile = os.path.join(self.T, "grandchild.pid")
        child = f"import os,time; os.setsid(); open({pidfile!r}, 'w').write(str(os.getpid())); time.sleep(20)"  # como um filho do brew que faz setsid
        t0 = time.time()
        r = ns["sh"](["sh", "-c", f'{sys.executable} -c "{child}" & wait'], timeout=3)
        self.assertEqual(r.why, "timeout")
        self.assertLess(time.time() - t0, 8, "o neto em outra sessão segurou o cano aberto: o `communicate` esperou por ele depois do estouro")
        try:
            pid = int(open(pidfile).read())
        except (OSError, ValueError):
            self.fail("o neto nunca escreveu o pid: teste sem efeito")
        alive = True
        try:
            for _ in range(30):
                try:
                    os.kill(pid, 0)
                except OSError:
                    alive = False
                    break
                time.sleep(0.1)
        finally:
            if alive:
                try:
                    os.kill(pid, 9)
                except OSError:
                    pass
        self.assertFalse(alive, "o neto em outra sessão sobreviveu ao estouro do prazo")

    def test_worker_that_dies_midway_is_incomplete(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.bin, "smokebrew"), '#!/bin/sh\nkill -9 $PPID\n')  # a fumaça mata o worker no meio da noite
        r = self.run_nu()
        self.assertIn("mini64: incomplete", r.stdout)
        self.assertIn("item em curso: gh", r.stdout)
        self.assertIn("NÃO TERMINOU", r.stdout)
        self.assertNotIn("NÃO atualizadas: mini64", r.stdout, "incompleta não é «não atualizou nada»: o que rodou antes conta")
        self.assertEqual(r.returncode, 0)
        self.assertIn("nightly-update:mini64:_machine", self.log("bd.log"), "máquina que caiu no meio abre bead de máquina")
        self.assertIn("-p 3", self.log("notify.log"))


class ClaudeCases(Base):
    def test_updated_with_real_call_and_key_never_leaks(self):
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "updated", r.stdout + r.stderr)
        self.assertEqual(self.linked_claude(), "2.1.341")
        self.assertEqual(self.read("token_prefix_seen"), "sk-ant-", "a chamada real tem que levar a chave")
        self.assertIn("--output-format json", self.read("claude_argv"), "o argv da chamada real tem que estar no que all_text() varre")
        self.assertNoKey(self.all_text() + r.stdout + r.stderr, "no caminho feliz (log, estado, bead, notify e argv da chamada)")
        line = open(os.path.join(self.out, "morning-line.txt")).read()
        self.assertIn("claude mini64 2.1.341", line)
        self.assertNotIn("mesma versão", line, "uma máquina só não prova «mesma versão» (vale vazio)")

    def test_rollback_relinks_and_key_is_masked_in_failure_text(self):
        self.claude("2.1.340", latest="2.1.341", bad="2.1.341")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "rolled_back", r.stdout + r.stderr)
        self.assertEqual(self.linked_claude(), "2.1.340")
        self.assertIn("nightly-update:mini64:claude", self.log("bd.log"))
        self.assertNoKey(self.all_text() + r.stdout + r.stderr, "em log, estado, bead, notify ou saída: o stub imprime a chave NO MEIO do erro, com 60+ caracteres depois, e a janela do tail() a corta ao meio")
        self.assertIn("sk-ant-***", self.rows()["claude"]["detail"])
        self.assertEqual(self.state()["holds"], {"mini64:claude": "2.1.341"})
        create = [ln for ln in self.log("bd.log").splitlines() if " create " in ln]
        self.assertEqual(len(create), 1, self.log("bd.log"))
        self.assertIn("2.1.341", create[0].split(" --type ")[0], "o TÍTULO da bead diz QUAL versão reprovou: a candidata do claude é «?» e a bead não dizia (só o log e o state.json, que quem abre a bead não lê)")
        self.assertIn("reprovou 2.1.341", create[0], "a descrição também")

    def test_no_key_is_kept_unknown_not_ok_not_rolled_back(self):
        self.claude("2.1.340", latest="2.1.341")
        self.run_nu(key=False)
        self.assertEqual(self.status("claude"), "kept_unknown")
        self.assertEqual(self.linked_claude(), "2.1.341")
        self.assertIn("sem chamada real", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_quota_is_unknown_not_a_failure(self):
        self.claude("2.1.340", latest="2.1.341")
        self.flag("claude_quota")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "kept_unknown")
        self.assertIn("cota", self.rows()["claude"]["detail"], "a linha tem que dizer que é a conta, não a versão")
        self.assertNotIn("create", self.log("bd.log"))
        self.assertNoKey(self.all_text() + r.stdout + r.stderr, "no texto da cota (o stub ecoa a chave nele)")

    def test_api_trouble_after_the_update_is_not_a_bad_version(self):
        """API 5xx, «Connection error», 401: o claude não sabe nada sobre a versão. Com o `claude update` saindo 0: não volta atrás, não abre bead, não faz notify P4 (era rollback_failed + P0 com a versão igual)."""
        for mode in ("503", "conn", "auth"):
            for latest in ("2.1.340", "2.1.341"):  # a versão não mudou · a versão mudou
                with self.subTest(mode=mode, latest=latest):
                    self.setUp()
                    self.claude("2.1.340", latest=latest, api_next=mode)
                    r = self.run_nu()
                    self.assertEqual(self.status("claude"), "kept_unknown", r.stdout + r.stderr)
                    self.assertEqual(self.linked_claude(), latest, "sem prova de defeito da versão não há volta atrás")
                    self.assertNotIn("create", self.log("bd.log"))
                    self.assertNotIn("-p 4", self.log("notify.log"))
                    self.assertEqual(self.state()["holds"], {}, "versão que ninguém provou ruim não fica retida")

    def test_smoke_fail_on_the_same_version_is_not_a_rollback(self):
        self.claude("2.1.340", latest="2.1.340", bad_next="2.1.340")  # a fumaça passa antes e o lixo aparece depois, com a MESMA versão: nada foi instalado
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "kept_unknown", r.stdout + r.stderr)
        self.assertEqual(self.rows()["claude"]["smoke_after"], "fail")
        self.assertNotIn("create", self.log("bd.log"))
        self.assertNotIn("-p 4", self.log("notify.log"))

    def test_a_new_break_hidden_behind_a_failure_that_was_already_there_is_rolled_back(self):
        """o mesmo contrato do brew (ga-a32iyof): a fumaça compara por NOME de passo. A chamada de modelo já falhava ANTES (a versão velha devolve lixo) e a versão nova passa a nem responder `--version`: é um passo NOVO falhando, então volta atrás; `broken_before` só vale se todo passo que falha depois já falhava antes."""
        self.claude("2.1.340", latest="2.1.341", bad="2.1.340", noversion="2.1.341")
        r = self.run_nu()
        row = self.rows()["claude"]
        self.assertEqual(row["smoke_before"], "fail", "a premissa: a fumaça de ANTES já falhava (no passo da chamada de modelo)")
        self.assertEqual(row["status"], "rolled_back", r.stdout + r.stderr)
        self.assertEqual(self.linked_claude(), "2.1.340")
        self.assertEqual(self.state()["holds"], {}, "não há versão lida para reter: a candidata do claude é «?» e a nova nem diz a versão")

    def test_the_same_step_failing_before_and_after_is_broken_before_not_a_rollback(self):
        """o outro lado do contrato por passo: a chamada de modelo falha antes e depois (mesmo passo) e `--version` segue ok nas duas: o defeito não é da atualização, nada é desfeito."""
        self.claude("2.1.340", latest="2.1.341", bad="2.1.340", bad_next="2.1.341")
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "broken_before", r.stdout + r.stderr)
        self.assertEqual(self.linked_claude(), "2.1.341", "nada é desfeito")
        self.assertNotIn("create", self.log("bd.log"))

    def test_held_version_is_rolled_back_at_once_with_no_model_call_on_it_and_no_bead(self):
        self.claude("2.1.340", latest="2.1.341", bad="2.1.341")
        self.run_nu()
        self.assertEqual(self.status("claude"), "rolled_back")
        self.assertEqual(self.state()["holds"], {"mini64:claude": "2.1.341"})
        calls, beads, notes = self.read("p_calls").count("2.1.341"), self.log("bd.log").count(" create "), self.log("notify.log")
        self.run_nu()  # a noite seguinte: o `claude update` traz de novo a versão que já reprovou
        self.assertEqual(self.status("claude"), "held", self.rows()["claude"]["detail"])
        self.assertEqual(self.linked_claude(), "2.1.340", "a retida não pode ficar ligada")
        self.assertEqual(self.read("p_calls").count("2.1.341"), calls, "a versão retida não ganha chamada de modelo (a fumaça de antes e a da volta ainda chamam, na versão de antes)")
        self.assertEqual(self.log("bd.log").count(" create "), beads, "a retida não abre outra bead")
        self.assertEqual(self.log("notify.log"), notes)
        self.assertEqual(self.state()["holds"], {"mini64:claude": "2.1.341"})
        self.assertIn("retidas: mini64/claude", open(os.path.join(self.out, "morning-line.txt")).read())
        self.flag("claude_latest", "2.1.342")  # uma versão DIFERENTE sai da retenção
        self.run_nu()
        self.assertEqual(self.status("claude"), "updated")
        self.assertEqual(self.state()["holds"], {})

    def test_held_version_that_cannot_be_rolled_back_is_rollback_failed(self):
        self.claude("2.1.340", latest="2.1.341", bad="2.1.341")
        self.run_nu()
        self.assertEqual(self.status("claude"), "rolled_back")
        calls = self.read("p_calls").count("2.1.341")
        self.flag("claude_update_rm_old")  # o update apaga o arquivo da versão de antes e o `claude install` falha: não há como voltar
        self.flag("claude_install_fail")
        r = self.run_nu()
        row = self.rows()["claude"]
        # o caminho do NOME (retida E a volta falhou), e não a rota «versão ilegível + ENOEXEC», que também acaba em rollback_failed mas nunca faz `held` valer: com `after` vazio o teste passava cego
        self.assertEqual(row["after"], "2.1.341", "a versão depois tem que ser LIDA (arquivo de versão de verdade), senão `held` não vale: " + row["detail"])
        self.assertEqual(row["bad_version"], "2.1.341")
        self.assertEqual(row["smoke_after"], "", "a retida volta atrás na hora: sem fumaça nela")
        self.assertIn("retida", row["detail"])
        self.assertIn("NÃO VOLTOU", row["detail"])
        self.assertEqual(self.status("claude"), "rollback_failed", r.stdout + r.stderr)  # retida E sem como voltar é P0, não o `held` calado (sem bead, ferramenta presa na versão ruim)
        self.assertEqual(self.linked_claude(), "2.1.341", "ficou ligada na versão ruim: por isso é P0")
        self.assertEqual(self.read("p_calls").count("2.1.341"), calls, "a retida não ganha chamada de modelo")
        self.assertIn("--priority 0", self.log("bd.log"))

    def test_smoke_classification_by_evidence_about_the_binary(self):
        ns = load_module()
        R = ns["R"]
        tool = ns["ClaudeTool"]({"manifest": {"claude": {"bin": "/x/claude", "versions": "/x/v"}}, "key": KEY})

        def spawn(eno):  # um spawn que falhou com esse errno
            r = R(None, "", "OSError: x", "oserror")
            r.eno = eno
            return r

        def smoke(rc, out="", err="", why="", call=None):  # a `--version` passa; a chamada de modelo dá R(rc, out, err, why), ou `call`
            ns["sh"] = lambda argv, **kw: R(0, "2.1.340 (Claude Code)") if "--version" in argv else (call or R(rc, out, err, why))
            return tool.smoke()[0]

        def version(r):  # a `claude --version` dá `r`; a chamada de modelo, se chegar lá, é um sucesso
            ns["sh"] = lambda argv, **kw: r if "--version" in argv else R(0, ok)
            return tool.smoke()[0]
        ok = '{"is_error":false,"result":"OK","duration_ms":429}'
        self.assertEqual(smoke(0, ok), "ok", "429 num campo numérico não é cota")
        self.assertEqual(smoke(-11), "fail", "morreu por SIGSEGV: defeito do binário")
        self.assertEqual(smoke(-6), "fail", "morreu por SIGABRT: defeito do binário")
        self.assertEqual(smoke(-9), "unknown", "SIGKILL pode ser o sistema sem memória: não prova nada")
        self.assertEqual(smoke(0, "lixo"), "fail", "saiu 0 mas a saída não é o que o claude devolve")
        self.assertEqual(smoke(0, '{"is_error":false,"result":""}'), "unknown", "UMA amostra sem texto (recusa, completion vazia do haiku) não prova defeito do binário: voltar atrás e reter uma versão boa custa mais que esperar a noite")
        for body in ('{"is_error":false,"result":null}', '{"is_error":false}', '{"is_error":false,"result":42}', '{"is_error":false,"result":["OK"]}'):
            self.assertEqual(smoke(0, body), "unknown", f"{body}: `result` que não é texto (null, ausente, número, lista) não prova que o modelo respondeu: str(None) é «None», truthy, e virava `ok`")
        self.assertEqual(smoke(1, '{"is_error":true,"result":"API Error: 503"}'), "unknown")
        self.assertEqual(smoke(0, '{"is_error":true,"result":"Invalid API key"}'), "unknown")
        self.assertEqual(smoke(1, "", "Connection error."), "unknown")
        self.assertEqual(smoke(1, "lixo sem json"), "unknown", "rc≠0 sem JSON: pode ser rede, chave ou proxy; não é prova da versão")
        for eno in (errno.ENOENT, errno.EACCES, errno.ENOEXEC):
            self.assertEqual(smoke(0, call=spawn(eno)), "fail", f"o spawn falhou com errno {eno}: o binário não está lá, não executa ou não tem formato")
        for eno in (errno.EAGAIN, errno.ENOMEM, errno.EMFILE, 0):
            self.assertEqual(smoke(0, call=spawn(eno)), "unknown", f"errno {eno}: falta de processo, memória ou descritor (o mini a load 56-64) é a máquina, não o binário")
        self.assertEqual(version(R(-9)), "unknown", "SIGKILL no `--version` também pode ser o sistema: a chamada de modelo já tratava assim")
        self.assertEqual(version(R(-11)), "fail", "morreu por SIGSEGV no `--version`: defeito do binário")
        self.assertEqual(version(R(1, "", "boom")), "fail", "rc≠0 num comando que só imprime a versão")
        self.assertEqual(version(R(0, "sem numero de versao")), "fail")
        self.assertEqual(version(spawn(errno.ENOENT)), "fail", "o update deixou o symlink apontando para o nada")
        self.assertEqual(version(spawn(errno.EAGAIN)), "unknown", "fork sem processo livre no `--version`: a máquina, não o binário")
        self.assertEqual(smoke(None, "", "", "timeout"), "unknown")
        ns["sh"] = lambda argv, **kw: R(None, "", "", "timeout")  # `claude --version` que estoura o prazo (máquina a load 100): não é «binário quebrado»
        self.assertEqual(tool.smoke()[0], "unknown")

    def test_the_key_is_masked_before_any_cut_so_a_cut_in_the_middle_cannot_leak_it(self):
        ns = load_module()
        self.assertIsNone(ns["QUOTA_RE"].search(KEY), "a chave de teste não pode parecer cota")
        for fn in ("tail", "one"):
            self.assertIn("sk-ant-***", ns[fn](f"token={KEY} ok", 120), f"{fn}: a chave inteira dentro da janela vira a máscara, não some")
        leaks = []
        for fn in ("tail", "one"):
            for n in (60, 100, 120, 160, 300, 600):
                for before in ("", "boom token=", "x" * 150):
                    for after in list(range(260)) + list(range(260, 760, 11)):  # todo alinhamento do corte contra a chave: antes dela, no meio, depois, fora da janela
                        if key_fragments(ns[fn](before + KEY + " " + "y" * after, n)):
                            leaks.append((fn, n, len(before), after))
        self.assertEqual(leaks[:5], [], f"{len(leaks)} corte(s) deixaram trecho da chave: cortada ao meio ela perde o sk-ant- e não casa mais com a máscara; mascare o texto INTEIRO e só então corte")

    def test_no_failure_text_of_the_model_call_carries_the_key(self):
        """os 4 pontos do smoke() que citam o texto do processo que segura a chave (sinal de falha, saiu 0 sem JSON, cota, erro de modelo), com a chave NO MEIO do texto e 60+ caracteres depois dela."""
        ns = load_module()
        R = ns["R"]
        tool = ns["ClaudeTool"]({"manifest": {"claude": {"bin": "/x/claude", "versions": "/x/v"}}, "key": KEY})
        echo = f"boom token={KEY} while talking to the api, retrying later, please wait and then try again"
        quota = json.dumps({"is_error": True, "result": f"Claude usage limit reached for token={KEY}; it resets at 5pm, so wait and try again later"})
        cases = {  # nome: (o que o processo devolve, o estado e o trecho do RAMO que o nome promete: sem eles um caso que cai noutro ramo passa mascarado do mesmo jeito e o teste não prova o ponto que nomeia)
            "sinal de falha": (R(-11, "", echo), "fail", "morreu pelo sinal"),
            "saiu 0 sem JSON": (R(0, "garbled output, not json", echo), "fail", "saiu 0 mas a saída não é o JSON"),
            "cota": (R(1, quota), "unknown", "cota/limite da conta"),
            "erro de modelo": (R(1, "", echo), "unknown", "não completou"),
        }
        for name, (res, want_state, branch) in cases.items():
            ns["sh"] = lambda argv, res=res, **kw: R(0, "2.1.340 (Claude Code)") if "--version" in argv else res
            state, why, _ = tool.smoke()
            self.assertEqual(state, want_state, f"{name}: caiu no ramo errado ({state}): {why}")
            self.assertIn(branch, why, f"{name}: o texto não é o do ramo que o nome promete: {why}")
            self.assertEqual(key_fragments(why), [], f"{name} ({state}): {why}")
            self.assertIn("sk-ant-***", why, f"{name}: a máscara tem que aparecer onde a chave estava")

    def test_sh_says_why_a_spawn_failed_by_errno(self):
        ns = load_module()
        plain, junk = os.path.join(self.T, "plain"), os.path.join(self.T, "junk")
        put(plain, "isto nao executa\n", 0o644)  # sem permissão de execução
        put(junk, "\x00\x01\x02 sem shebang e sem formato\n", 0o755)  # executável, mas nem script nem binário
        got = {k: ns["sh"]([p]).eno for k, p in (("ENOENT", os.path.join(self.T, "nao-existe")), ("EACCES", plain), ("ENOEXEC", junk))}
        self.assertEqual(got, {"ENOENT": errno.ENOENT, "EACCES": errno.EACCES, "ENOEXEC": errno.ENOEXEC})

    def test_dangling_symlink_is_error_not_absent(self):
        self.claude("2.1.340", latest="2.1.341")
        os.unlink(os.path.join(self.st(), "h", "versions", "2.1.340"))  # o symlink do claude aponta para o nada: está instalado e quebrado, não «ausente»
        self.run_nu()
        self.assertEqual(self.status("claude"), "error")

    def test_morning_line_says_same_version_only_with_two_machines(self):
        ns = load_module()
        row = lambda h, v: {"host": h, "state": "ok", "detail": "", "machine": [], "rows": [{"tool": "claude", "kind": "claude", "status": "current", "before": v, "after": v}]}
        self.assertIn("(mesma versão)", ns["morning_line"]([row("mini64", "2.1.341"), row("mini16", "2.1.341")], "2026-12-09"))
        self.assertIn("VERSÕES DIFERENTES", ns["morning_line"]([row("mini64", "2.1.341"), row("mini16", "2.1.143")], "2026-12-09"))
        self.assertNotIn("mesma versão", ns["morning_line"]([row("mini64", "2.1.341")], "2026-12-09"))

    def test_nothing_newer_is_current(self):
        self.claude("2.1.340", latest="2.1.340")
        self.run_nu()
        self.assertEqual(self.status("claude"), "current")

    def test_rollback_without_the_old_file_uses_claude_install(self):
        self.claude("2.1.340", latest="2.1.341", bad="2.1.341")
        link, old = os.path.join(self.st(), "h", "bin", "claude"), os.path.join(self.st(), "h", "versions", "2.1.340")
        os.unlink(link)
        shutil.move(old, link)  # o claude de antes é um arquivo solto e a pasta de versões não o tem: só `claude install` traz de volta
        self.run_nu()
        self.assertEqual(self.status("claude"), "rolled_back", self.rows()["claude"]["detail"])
        self.assertEqual(self.linked_claude(), "2.1.340")

    def test_key_from_the_real_provider(self):
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu(extra=self.pool_provider())
        self.assertEqual(self.status("claude"), "updated", r.stdout + r.stderr)
        self.assertEqual(self.read("token_prefix_seen"), "sk-ant-")

    def test_a_provider_key_the_worker_would_drop_is_said_in_the_morning_line(self):
        self.claude("2.1.340", latest="2.1.341")
        put(os.path.join(self.bin, "secret"), '#!/bin/sh\necho "sk-ant-oat01-abc.def=ghi0123456789"\n')  # o provider aceita (ASCII imprimível); o worker e a máscara só cobrem [A-Za-z0-9_-]
        r = self.run_nu(extra=self.pool_provider())
        self.assertEqual(self.status("claude"), "kept_unknown", r.stdout + r.stderr)
        self.assertEqual(self.read("token_prefix_seen"), "", "nenhuma chamada real com uma chave que a máscara não cobre inteira")
        self.assertIn("sem chamada real", open(os.path.join(self.out, "morning-line.txt")).read(), "o orquestrador e o worker têm que concordar no que é uma chave: senão a linha da manhã cala")

    def test_a_key_command_that_exits_0_without_a_usable_key_is_not_reported_as_rc_0(self):
        self.claude("2.1.340", latest="2.1.341")
        put(os.path.join(self.bin, "secret"), '#!/bin/sh\necho "isto nao e uma chave"\n')  # NU_KEY_CMD sai 0 e imprime lixo: o comando não falhou, não imprimiu uma chave
        r = self.run_nu()
        self.assertEqual(self.status("claude"), "kept_unknown", r.stdout + r.stderr)
        self.assertEqual(self.read("token_prefix_seen"), "", "sem chave utilizável não há chamada real")
        line = open(os.path.join(self.out, "morning-line.txt")).read()
        self.assertIn("sem chamada real", line)
        self.assertNotIn("rc 0", line, "o comando SAIU 0: «rc 0» lido como sucesso esconde a causa (não imprimiu uma chave)")
        self.assertIn("não imprimiu uma chave", line)
        self.run_nu(key=False)  # o comando que FALHA (rc≠0) continua dizendo o rc
        self.assertIn("NU_KEY_CMD rc 1", open(os.path.join(self.out, "morning-line.txt")).read())

    def test_a_malformed_host_config_is_said_not_hidden_as_no_pool_host(self):
        self.claude("2.1.340", latest="2.1.341")
        r = self.run_nu(extra=self.pool_provider({"ssh": "hetznert", "remote_root": "/x/bundle", "remote_home": "/x", "claude_account": {"current_file": "x", "secret": "x"}}))  # sem `cap`: o provider recusa o host inteiro
        self.assertEqual(self.status("claude"), "kept_unknown", r.stdout + r.stderr)
        line = open(os.path.join(self.out, "morning-line.txt")).read()
        self.assertIn("'cap'", line, "a causa (config do host torta) tem que aparecer na linha da manhã")
        self.assertNotIn("nenhum host da config segue o pool", line, "host que não deu para ler não é «nenhum host segue o pool»")

    def test_no_claude_in_the_manifest_never_touches_the_vault(self):
        self.brew("gh", "2.100", "2.106")
        put(os.path.join(self.bin, "vault"), '#!/bin/sh\necho x >> "$ST_ROOT/vault.log"\necho "%s"\n' % KEY)
        self.run_nu(extra={"NU_KEY_CMD": os.path.join(self.bin, "vault")})
        self.assertEqual(self.log("vault.log"), "")
        self.assertNotIn("claude", self.rows())

    def test_malformed_claude_item_is_blind_not_a_worker_crash(self):
        self.manifest["claude"] = {"bin": "~/bin/claude"}
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 1)
        self.assertIn("claude", r.stderr)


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
        r = self.run_nu(now="2026-12-09 04:45")
        self.assertEqual(self.status("gh"), "deadline")
        self.assertNotIn("upgrade", self.read("brew.log"))
        line = open(os.path.join(self.out, "morning-line.txt")).read()
        self.assertIn("SEM RODAR", line, "a linha da manhã tem que dizer o que NÃO rodou")
        self.assertIn("mini64/gh", line)
        self.assertIn("mini64: deadline", r.stdout)

    def test_dry_run_changes_nothing(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu("--dry-run")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.linked("gh"), "2.100")
        self.assertNotIn("upgrade", self.read("brew.log"))
        self.assertFalse(os.path.exists(os.path.join(self.out, "nightly-update.jsonl")))
        self.assertIn("would_update", r.stdout)
        self.assertEqual(self.log("bd.log") + self.log("notify.log"), "", "o ensaio não cria bead nem notifica")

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


class ManifestCases(Base):
    def test_never_list_is_refused(self):
        for name in ("dolt", "beads", "tmux", "gascity", "bd"):
            self.manifest = {"brew": [{"name": name, "smoke": [["true"]]}]}
            put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, name)
            self.assertIn("RODADA CEGA", r.stderr, name)
            self.assertIn("-p 4", self.log("notify.log"), f"{name}: rodada cega avisa")
            self.assertEqual(self.read("brew.log"), "", f"{name}: o brew nem pode ter sido chamado")  # o stub só grava brew.log quando é chamado: se a recusa falhasse, haveria `update`/`list`

    def test_default_manifest_has_nothing_from_never(self):
        ns = load_module()
        man = ns["load_manifest"]("")
        names = [i["name"].split("@")[0].lower() for i in man["brew"]]
        self.assertTrue(set(names).isdisjoint(ns["NEVER"]), names)
        self.assertTrue(len(man["brew"]) >= 8)

    def test_never_list_is_refused_with_a_tap_prefix(self):
        for name in ("homebrew/core/tmux", "homebrew/core/dolt@1", "someorg/tap/bd"):
            put(os.path.join(self.T, "manifest.json"), json.dumps({"brew": [{"name": name, "smoke": [["true"]]}]}), 0o644)
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, name)
            self.assertEqual(self.read("brew.log"), "", name)

    def test_manifest_without_a_brew_list_is_blind_not_nothing_to_do(self):
        item = [{"name": "gh", "smoke": [["true"]]}]
        for man in ({"brews": item}, {"brew": []}, {"brew": "gh"}, {"cask": item}, {"brew": ["gh"]}):
            put(os.path.join(self.T, "manifest.json"), json.dumps(man), 0o644)
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, man)
            self.assertIn("RODADA CEGA", r.stderr, man)

    def test_unparseable_now_or_last_start_is_blind_not_a_silent_fallback(self):
        self.brew("gh", "2.100", "2.106")
        r = self.run_nu(now="ontem de manhã")
        self.assertEqual(r.returncode, 1)
        self.assertIn("NU_NOW ilegível", r.stderr)
        r = self.run_nu(extra={"NU_LAST_START": "4h30"})
        self.assertEqual(r.returncode, 1)
        self.assertIn("horário ilegível", r.stderr)
        self.assertEqual(self.read("brew.log"), "")
        self.assertEqual(self.linked("gh"), "2.100")

    def test_unreadable_manifest_is_blind(self):
        r = self.run_nu(extra={"NU_MANIFEST": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)
        self.assertIn("-p 4", self.log("notify.log"))

    def test_blind_dry_run_does_not_notify(self):
        r = self.run_nu("--dry-run", extra={"NU_MANIFEST": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)
        self.assertIn("RODADA CEGA", r.stderr)
        self.assertEqual(self.log("notify.log"), "")

    def test_notify_that_fails_is_said_on_stderr(self):
        put(os.path.join(self.root, "notify_fail"), "1\n", 0o644)
        r = self.run_nu(extra={"NU_MANIFEST": os.path.join(self.T, "nao-existe.json")})
        self.assertEqual(r.returncode, 1)
        self.assertIn("notify FALHOU", r.stderr)


class BeadCases(Base):
    def test_existing_bead_is_commented_not_duplicated(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_list_out"), '[{"id":"ga-old1"}]', 0o644)
        self.run_nu()
        log = self.log("bd.log")
        self.assertIn("comment ga-old1", log)
        self.assertNotIn(" create ", log)
        self.assertEqual(self.state()["pending_beads"], [])

    def test_bd_down_keeps_it_pending_and_next_night_retries(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_fail"), "1\n", 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(len(self.state()["pending_beads"]), 1)
        self.assertIn("pendente", r.stderr)
        os.unlink(os.path.join(self.root, "bd_fail"))
        self.run_nu(now="2026-12-10 01:30")
        self.assertEqual(self.state()["pending_beads"], [])
        self.assertEqual(self.log("bd.log").count(" create "), 1)

    def test_bd_list_unreadable_never_creates_a_duplicate(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_list_fail"), "1\n", 0o644)  # só o list falha: o create funcionaria, e duplicaria uma bead que talvez exista
        self.run_nu()
        self.assertNotIn(" create ", self.log("bd.log"))
        self.assertEqual(len(self.state()["pending_beads"]), 1)

    def test_create_that_prints_no_id_stays_pending(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_noid"), "1\n", 0o644)  # sai 0 e não imprime id: não prova que a bead existe
        self.run_nu()
        self.assertEqual(len(self.state()["pending_beads"]), 1)

    def test_malformed_pending_beads_are_dropped_and_holds_survive(self):
        self.brew("gh", "2.100", "2.106")
        os.makedirs(self.out, exist_ok=True)
        put(os.path.join(self.out, "state.json"), json.dumps({"holds": {"mini64:jq": "1.9"}, "pending_beads": ["lixo", {"label": "x"}, 7]}), 0o644)
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated")
        self.assertEqual(self.state()["pending_beads"], [])
        self.assertEqual(self.state()["holds"], {"mini64:jq": "1.9"})
        self.assertIn("ilegível", r.stderr)
        self.assertEqual(self.log("bd.log"), "")

    def test_holds_are_on_disk_before_bd_runs(self):
        self.brew("gh", "2.100", "2.106", bad="2.106")
        put(os.path.join(self.root, "bd_kill"), "1\n", 0o644)  # o bd mata o orquestrador no meio do create
        r = self.run_nu()
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"}, "a retenção da versão ruim não pode morrer com o orquestrador")
        self.assertEqual(len(self.state()["pending_beads"]), 1, "a bead que ia sair tem que estar na fila")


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


def run_suite() -> int:
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    return 0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1


MUTANTS = [  # (nome, trecho exato do nightly-update.py, troca, teste que TEM que reprovar): cada mutante roda só o seu teste
    ("M1 rollback_failed escondido como rolled_back", 'row["status"] = "rollback_failed" if err else "held" if held else "rolled_back"', 'row["status"] = "held" if held else "rolled_back"', "BrewCases.test_rollback_that_does_not_roll_back"),
    ("M2 sem conferir a volta", 'if back != before or (sback == "fail" and fk - fb):', "if False:", "BrewCases.test_rollback_command_ok_but_state_wrong_is_caught"),
    ("M3 volta atrás mesmo quando já falhava antes", 'return "broken_before", ""', 'return "rollback", ""', "BrewCases.test_broken_before_is_not_rolled_back"),
    ("M4 retenção ignorada", 'if cand != "?" and holds.get(f"{host}:{tool.name}") == cand:', "if False:", "BrewCases.test_rollback_and_hold_next_night"),
    ("M5 NEVER aceita dolt", 'base in NEVER', "False", "ManifestCases.test_never_list_is_refused"),
    ("M6 janela ignorada no orquestrador", "if not a.force_window and not (WINDOW[0] <= now.hour < WINDOW[1]):", "if False:", "WindowCases.test_outside_window_does_nothing"),
    ("M7 janela ignorada no worker", 'if not cfg.get("force_window") and not (WINDOW[0] * 60 <= mins < WINDOW[1] * 60):', "if False:", "WindowCases.test_worker_refuses_outside_window_even_if_called_directly"),
    ("M9 máscara da chave removida", 'return KEY_RE.sub("sk-ant-***", " ".join(str(s).split()))', 'return " ".join(str(s).split())', "ClaudeCases.test_rollback_relinks_and_key_is_masked_in_failure_text"),
    ("M10 worker sem linha final conta como ok", "if not ended:", "if False:", "BrewCases.test_worker_that_dies_midway_is_incomplete"),
    ("M11 índice ilegível vira «nada a atualizar»", 'ctx["brew_outdated"] = {x["name"]: x for x in json.loads(o.out)["formulae"]} if o.rc == 0 else None', 'ctx["brew_outdated"] = {}', "BrewCases.test_unreadable_index_is_error_not_current"),
    ("M12 dry-run instala", 'if dry:\n            row["status"] = "would_update"', 'if False:\n            row["status"] = "would_update"', "WindowCases.test_dry_run_changes_nothing"),
    ("M13 prazo das 04:30 ignorado", 'if not cfg.get("force_window") and now.hour * 60 + now.minute >= last:', "if False:", "WindowCases.test_deadline_stops_new_items"),
    # gate ga-3gh8dx7.1 tentativa 1
    ("M14 fumaça quebrada com comando 0 e versão igual deixa de voltar atrás", 'if sa == "fail":  # fumaça quebrada', 'if sa == "fail" and not (ok and after == before):  # fumaça quebrada', "BrewCases.test_upgrade_ok_same_version_smoke_breaks_is_rolled_back_not_current"),
    ("M15 versão ilegível depois do upgrade deixa de ser tratada à parte", 'if not after:  # versão depois ilegível', 'if False:  # versão depois ilegível', "BrewCases.test_unreadable_version_after_upgrade_is_never_updated_and_keeps_holds"),
    ("M16 comando com erro + versão mudou + fumaça ok vira updated", '("updated", "") if ok else ("kept_unknown", "o comando saiu com erro', '("updated", "") if True else ("kept_unknown", "o comando saiu com erro', "BrewCases.test_decide_table_every_combination"),
    ("M17 candidata conhecida que não entrou vira current", 'if cand == "?":\n            return "current", ""', 'if True:\n            return "current", ""', "BrewCases.test_upgrade_ok_same_version_and_smoke_ok_with_a_known_candidate_is_not_current"),
    ("M18 deadline fora da linha da manhã", '("deadline", "SEM RODAR (passou do prazo)"), ', "", "WindowCases.test_deadline_stops_new_items"),
    ("M19 máquina que não rodou nada por prazo aparece como ok", 'if rows and all(x.get("status") == "deadline" for x in rows):', "if False:", "WindowCases.test_deadline_stops_new_items"),
    ("M20 fumaça sem resposta depois da volta conta como conferida", '(" (fumaça depois da volta sem resposta: NÃO conferida)" if sback == "unknown" else "")', '""', "BrewCases.test_rollback_whose_smoke_gets_no_answer_says_not_verified"),
    ("M21 NEVER com prefixo de tap passa", '.split("/")[-1].split("@")[0].lower()', '.split("@")[0].lower()', "ManifestCases.test_never_list_is_refused_with_a_tap_prefix"),
    ("M22 manifest sem lista brew vira «nada a fazer»", 'if not isinstance(brews, list) or not brews:', "if False:", "ManifestCases.test_manifest_without_a_brew_list_is_blind_not_nothing_to_do"),
    ("M23 NU_NOW torto cai no relógio de verdade", 'raise ValueError(f"NU_NOW ilegível: {raw!r} (esperava AAAA-MM-DD HH:MM)")', "return datetime.datetime.now()", "ManifestCases.test_unparseable_now_or_last_start_is_blind_not_a_silent_fallback"),
    ("M24 NU_LAST_START torto cai no padrão", 'raise ValueError(f"horário ilegível: {s!r} (esperava HH:MM)")', "return 270", "ManifestCases.test_unparseable_now_or_last_start_is_blind_not_a_silent_fallback"),
    ("M25 estouro de prazo mata só o grupo do filho", "kill_tree(p.pid)\n        try:", "os.killpg(p.pid, signal.SIGKILL)\n        try:", "BrewCases.test_timeout_kills_children_that_left_the_process_group"),
    ("M26 worker caído não diz o item em curso", '(f"; item em curso: {cur[-1]}" if cur else "")', '""', "BrewCases.test_worker_that_dies_midway_is_incomplete"),
    ("M27 retém a versão instalada em vez da candidata", 'bad = after if after and after != before else cand', 'bad = after or cand', "BrewCases.test_upgrade_ok_same_version_smoke_breaks_is_rolled_back_not_current"),
    # fatia 2: alarme
    ("M29 `bd list` que falha lido como «não há bead» cria duplicata", "    if bid is None:\n        return False", "    if False:\n        return False", "BeadCases.test_bd_list_unreadable_never_creates_a_duplicate"),
    ("M30 rodada cega sem notify", "    if not dry:  # o ensaio não acorda ninguém", "    if False:  # o ensaio não acorda ninguém", "ManifestCases.test_unreadable_manifest_is_blind"),
    ("M31 rollback_failed vira P1", 'prio = 0 if r["status"] == "rollback_failed" else 1', "prio = 1", "BrewCases.test_rollback_that_does_not_roll_back"),
    ("M32 notify de rollback_failed com prioridade comum", 'worst = 4 if any(r["status"] == "rollback_failed" for r in alarms) else 3', "worst = 3", "BrewCases.test_rollback_that_does_not_roll_back"),
    ("M33 bead que já existe é duplicada em vez de comentada", "    if bid:\n        return sh(", "    if False:\n        return sh(", "BeadCases.test_existing_bead_is_commented_not_duplicated"),
    ("M34 bead que o bd não aceitou some em vez de ficar pendente", "            if not raised:\n                pending.append(p)", "            if not raised:\n                pass", "BeadCases.test_bd_down_keeps_it_pending_and_next_night_retries"),
    ("M35 `create` sem id conta como bead criada", 'return bool(re.fullmatch(r"[A-Za-z0-9._-]+", new))', "return True", "BeadCases.test_create_that_prints_no_id_stays_pending"),
    ("M36 máquina incompleta sem bead", 'if m["state"] in ("unreachable", "incomplete", "error"):\n            out.append', 'if False:\n            out.append', "BrewCases.test_worker_that_dies_midway_is_incomplete"),
    ("M37 pendente torto no state.json entra na fila", "queue = [p for p in prior if bead_ok(p)] + todo", "queue = prior + todo", "BeadCases.test_malformed_pending_beads_are_dropped_and_holds_survive"),
    ("M38 notify que falha fica calado", "if r.rc != 0:  # notify que falha", "if False:  # notify que falha", "ManifestCases.test_notify_that_fails_is_said_on_stderr"),
    ("M39 holds só gravados depois do bd", 'write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50]', 'pass  # ({"holds": holds, "pending_beads": queue[:50]', "BeadCases.test_holds_are_on_disk_before_bd_runs"),
    ("M40 ensaio notifica a rodada cega", "    if not dry:  # o ensaio não acorda ninguém", "    if True:  # o ensaio não acorda ninguém", "ManifestCases.test_blind_dry_run_does_not_notify"),
    ("M16b cota sem a razão dita (a linha da manhã tem que dizer que é a conta)", "if QUOTA_RE.search(why):", "if False:", "ClaudeCases.test_quota_is_unknown_not_a_failure"),
    ("M41 item claude torto passa no manifest", "if cl is not None and not (", "if False and not (", "ClaudeCases.test_malformed_claude_item_is_blind_not_a_worker_crash"),
    ("M42 cofre tocado sem claude no manifest", 'pool_key() if man.get("claude") and not a.dry_run else ("", "")', "pool_key()", "ClaudeCases.test_no_claude_in_the_manifest_never_touches_the_vault"),
    # gate ga-3gh8dx7.1.2 tentativa 1: erro de API não é versão ruim; a retenção do claude existe de verdade
    ("M43 erro de API/rede/chave lido como versão ruim", 'return "unknown", f"a chamada de modelo não completou', 'return "fail", f"a chamada de modelo não completou', "ClaudeCases.test_api_trouble_after_the_update_is_not_a_bad_version"),
    ("M44 versão igual com fumaça quebrada volta atrás (rollback_failed + P0)", 'if cand == "?" and after == before:  # claude:', "if False:  # claude:", "ClaudeCases.test_smoke_fail_on_the_same_version_is_not_a_rollback"),
    ("M45 retenção do claude ignorada depois do update", 'held = cand == "?" and bool(after) and after != before and holds.get(f"{host}:{tool.name}") == after', "held = False", "ClaudeCases.test_held_version_is_rolled_back_at_once_with_no_model_call_on_it_and_no_bead"),
    ("M46 qualquer sinal conta como defeito do binário", "if -r.rc in CRASH_SIGNALS:", "if True:", "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    ("M47 sucesso lido como erro de modelo", 'if r.rc == 0 and not j.get("is_error"):', 'if False and not j.get("is_error"):', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    ("M48 symlink quebrado vira «ausente»", "return os.path.lexists(self.bin)", "return os.path.exists(self.bin)", "ClaudeCases.test_dangling_symlink_is_error_not_absent"),
    ("M49 «mesma versão» com uma máquina só", "same = len(cl) >= 2 and len(vers) == 1", "same = len(vers) == 1", "ClaudeCases.test_morning_line_says_same_version_only_with_two_machines"),
    ("M50 `claude --version` que estoura o prazo vira binário quebrado", 'if r.why == "timeout":\n            return "unknown", f"{what} sem resposta em {secs}s"', 'if False:\n            return "unknown", f"{what} sem resposta em {secs}s"', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    # gate ga-3gh8dx7.1.2 tentativa 2: a chave cortada ao meio pela janela do tail() continua mascarada; só prova do binário é `fail`
    ("M51 tail() corta antes de mascarar (a chave cortada ao meio perde o prefixo e passa)", "return mask(s)[-n:]", "return mask(str(s)[-n:])", "ClaudeCases.test_the_key_is_masked_before_any_cut_so_a_cut_in_the_middle_cannot_leak_it"),
    ("M52 qualquer erro de spawn vira defeito do binário (EAGAIN, ENOMEM)", '("fail" if r.eno in BROKEN_SPAWN else "unknown")', '"fail"', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    ("M53 UMA amostra sem texto vira defeito do binário", '("unknown", "a API respondeu e o claude não devolveu texto', '("fail", "a API respondeu e o claude não devolveu texto', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    ("M54 `claude --version` ignora quem não rodou (SIGKILL e falta de recurso viram fail)", 'died = self._ran(r, "claude --version", 60)\n        if died:', 'died = None\n        if died:', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    ("M55 chave do provider que a máscara não cobre inteira passa como «chave boa»", 'return (k, "") if KEY_RE.fullmatch(k) else ("", "chave do pool fora do formato', 'return (k, "") if True else ("", "chave do pool fora do formato', "ClaudeCases.test_a_provider_key_the_worker_would_drop_is_said_in_the_morning_line"),
    ("M56 config de host torta some atrás de «nenhum host segue o pool»", 'bad.append(f"{h}: {one(e, 100)}")', "pass", "ClaudeCases.test_a_malformed_host_config_is_said_not_hidden_as_no_pool_host"),
    ("M57 errno do spawn perdido no sh()", '"oserror", e.errno or 0)', '"oserror", 0)', "ClaudeCases.test_sh_says_why_a_spawn_failed_by_errno"),
    ("M58 texto da cota cortado sem mascarar", '"cota/limite da conta (não é da versão): " + tail(why, 100)', '"cota/limite da conta (não é da versão): " + str(why)[-100:]', "ClaudeCases.test_no_failure_text_of_the_model_call_carries_the_key"),
    ("M59 texto do sinal de falha cortado sem mascarar", 'morreu pelo sinal {-r.rc}: {tail(r.text, 120)}', 'morreu pelo sinal {-r.rc}: {r.text[-120:]}', "ClaudeCases.test_no_failure_text_of_the_model_call_carries_the_key"),
    ("M28 fumaça sem resposta depois do upgrade vira updated", 'return ("kept_unknown", "comando 0 e fumaça depois sem resposta") if ok else ("rollback", "")', 'return ("updated", "") if ok else ("rollback", "")', "BrewCases.test_smoke_with_no_answer_after_upgrade_is_kept_unknown"),
    # gate ga-3gh8dx7.1.2 tentativa 3: o teste da retida que não volta tem que PASSAR por `held` + erro de verdade
    ("M66 retida cuja volta falhou vira «held» (sem bead, sem P0, ferramenta presa na versão ruim)", 'row["status"] = "rollback_failed" if err else "held" if held else "rolled_back"', 'row["status"] = "held" if held else "rollback_failed" if err else "rolled_back"', "ClaudeCases.test_held_version_that_cannot_be_rolled_back_is_rollback_failed"),
    # gate ga-3gh8dx7.1.2 tentativa 3 (RARO do revisor): só texto de verdade em `result` prova que o modelo respondeu
    ("M67 `result` que não é texto (null, número, lista) volta a valer como resposta (str(None) é «None»)", 'return ("ok", "") if isinstance(res, str) and res.strip() else', 'return ("ok", "") if str(res).strip() else', "ClaudeCases.test_smoke_classification_by_evidence_about_the_binary"),
    # ga-5353jch: a fila pending_beads do state.json com valor torto (os casos moram em test_nightly_update_pending_beads.py, travado)
    ("M60 prio booleana volta a passar (isinstance em vez de type)", 'type(p.get("prio")) is int and', 'isinstance(p.get("prio"), int) and', "test_nightly_update_pending_beads/PendingBeads.test_bool_prio_is_dropped_before_bd"),
    ("M61 prio float volta a passar (só o bool é barrado)", 'type(p.get("prio")) is int and', 'not isinstance(p.get("prio"), bool) and', "test_nightly_update_pending_beads/PendingBeads.test_float_prio_is_dropped_before_bd"),
    ("M62 faixa da prio ignorada", ' and p["prio"] in (0, 1, 2, 3, 4)', "", "test_nightly_update_pending_beads/PendingBeads.test_int_prio_out_of_range_is_still_dropped"),
    ("M63 fila que não é lista some calada", "dropped = [] if prior is None or isinstance(prior, list) else [prior]", "dropped = []", "test_nightly_update_pending_beads/PendingBeads.test_queue_that_is_not_a_list_is_dropped_whole_and_said"),
    ("M64 valor falso que não é lista (false, 0, texto vazio) some calado", "dropped = [] if prior is None or isinstance(prior, list) else [prior]", "dropped = [prior] if prior and not isinstance(prior, list) else []", "test_nightly_update_pending_beads/PendingBeads.test_queue_that_is_not_a_list_is_dropped_whole_and_said"),
    ("M65 1ª noite (sem state.json) avisa de fila ilegível", "dropped = [] if prior is None or isinstance(prior, list) else [prior]", "dropped = [] if isinstance(prior, list) else [prior]", "test_nightly_update_pending_beads/PendingBeads.test_first_night_without_state_json_says_nothing_about_the_queue"),
    # ga-752mtvw: o VALOR de cada entrada do `holds` (os casos moram em test_nightly_update_holds_values.py, travado)
    ("M86 valor da entrada não é conferido (guarda desligada)", ".items() if not isinstance(v, str)}", ".items() if False}", "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs"),
    ("M87 só valor verdadeiro conta como torto (null, false, 0, [] e {} passam calados)", ".items() if not isinstance(v, str)}", ".items() if v and not isinstance(v, str)}", "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_falsy_value_that_is_not_text_is_said_too"),
    ("M88 só lista e objeto contam (versão sem aspas, true e null passam calados)", ".items() if not isinstance(v, str)}", ".items() if isinstance(v, (list, dict))}", "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs"),
    ("M89 texto vazio (retenção limpa à mão) avisa", ".items() if not isinstance(v, str)}", ".items() if not isinstance(v, str) or not v}", "test_nightly_update_holds_values/HoldsValues.test_text_values_are_never_said_even_when_they_do_not_match"),
    ("M90 texto sem cara de versão avisa", ".items() if not isinstance(v, str)}", ".items() if not isinstance(v, str) or not v[:1].isdigit()}", "test_nightly_update_holds_values/HoldsValues.test_text_values_are_never_said_even_when_they_do_not_match"),
    ("M91 aviso sem a chave da entrada", 'f"{k} ({type(v).__name__})"', 'f"({type(v).__name__})"', "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs"),
    ("M92 aviso sem o tipo do valor", 'f"{k} ({type(v).__name__})"', 'f"{k}"', "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs"),
    ("M93 aviso só nomeia a 1ª entrada", "for k, v in bad_holds.items())", "for k, v in list(bad_holds.items())[:1])", "test_nightly_update_holds_values/HoldsValues.test_every_bad_entry_is_named_in_one_line"),
    ("M94 aviso não diz quantas entradas", "em {len(bad_holds)} entrada(s): {one(names, 300)}:", "em {one(names, 300)}:", "test_nightly_update_holds_values/HoldsValues.test_every_bad_entry_is_named_in_one_line"),
    ("M95 entrada torta descartada sem aviso", 'print(f"nightly-update: holds do state.json com valor ilegível (não é texto) em {len(bad_holds)} entrada(s): {one(names, 300)}: descartada(s), a versão que retinham pode voltar a ser instalada", file=sys.stderr)', "pass", "test_nightly_update_holds_values/HoldsValues.test_entry_with_a_truthy_value_that_is_not_text_is_said_and_the_night_runs"),
    ("M96 avisa mas a entrada torta fica no state.json", 'state["holds"] = {k: v for k, v in state["holds"].items() if k not in bad_holds}', "pass", "test_nightly_update_holds_values/HoldsValues.test_bad_entry_of_a_tool_with_no_candidate_leaves_state_json_and_is_said_only_once"),
    ("M97 descarta também as entradas legíveis", 'state["holds"] = {k: v for k, v in state["holds"].items() if k not in bad_holds}', 'state["holds"] = {}', "test_nightly_update_holds_values/HoldsValues.test_good_entries_next_to_a_bad_one_keep_holding"),
    ("M98 o ensaio não avisa da entrada torta", "if bad_holds:", "if bad_holds and not a.dry_run:", "test_nightly_update_holds_values/HoldsValues.test_dry_run_says_it_and_leaves_state_json_as_it_was"),
    # ga-3d3a09i: o `holds` do state.json com valor torto (os casos moram em test_nightly_update_holds.py, travado)
    ("M68 holds que não é objeto segue para o worker (guarda desligada)", "if raw_holds is not None and not isinstance(raw_holds, dict):", "if False:", "test_nightly_update_holds/HoldsShape.test_holds_that_is_not_an_object_does_not_blind_the_night"),
    ("M69 holds falso que não é objeto (`[]`, texto vazio, 0, false) some calado", "if raw_holds is not None and not isinstance(raw_holds, dict):", "if raw_holds and not isinstance(raw_holds, dict):", "test_nightly_update_holds/HoldsShape.test_falsy_holds_that_is_not_an_object_is_said_too"),
    ("M70 holds sem a chave ou null avisa de forma ilegível", "if raw_holds is not None and not isinstance(raw_holds, dict):", "if not isinstance(raw_holds, dict):", "test_nightly_update_holds/HoldsShape.test_missing_null_or_empty_holds_say_nothing"),
    ("M71 a guarda joga fora também o holds que é objeto", "if raw_holds is not None and not isinstance(raw_holds, dict):", "if True:", "test_nightly_update_holds/HoldsShape.test_holds_object_still_holds_the_bad_version_and_says_nothing"),
    ("M72 holds torto descartado sem aviso", 'print(f"nightly-update: holds do state.json com forma ilegível (era {type(raw_holds).__name__}, não um objeto): descartados, começo sem holds", file=sys.stderr)', "pass", "test_nightly_update_holds/HoldsShape.test_holds_that_is_not_an_object_does_not_blind_the_night"),
    ("M73 avisa mas o holds torto segue para o worker", 'state["holds"] = {}', "pass", "test_nightly_update_holds/HoldsShape.test_holds_that_is_not_an_object_does_not_blind_the_night"),
    ("M74 o ensaio não descarta o holds torto", "if raw_holds is not None and not isinstance(raw_holds, dict):", "if raw_holds is not None and not isinstance(raw_holds, dict) and not a.dry_run:", "test_nightly_update_holds/HoldsShape.test_dry_run_with_holds_that_is_not_an_object_rehearses_and_says_so"),
    # ga-a32iyof (achados RARO): «arquivo/Classe.teste» = o caso travado de test_nightly_update_raro.py
    ("M75 quebra NOVA atrás de uma que já havia vira broken_before", 'if sb == "fail" and not new_fail:', 'if sb == "fail":', "test_nightly_update_raro/RaroCases.test_a_new_break_hidden_behind_a_failure_that_was_already_there_is_rolled_back"),
    ("M76 a volta reprova por passo que já falhava antes do upgrade", 'if back != before or (sback == "fail" and fk - fb):', 'if back != before or sback == "fail":', "test_nightly_update_raro/RaroCases.test_a_new_break_hidden_behind_a_failure_that_was_already_there_is_rolled_back"),
    ("M77 a fumaça do gh volta a precisar de rede", '["gh", "auth", "token"]', '["gh", "auth", "status"]', "test_nightly_update_raro/RaroCases.test_network_down_in_the_smoke_after_a_good_upgrade_does_not_roll_gh_back"),
    ("M78 fumaça pelo 1º binário do PATH", 'run_step(s if "/" in s[0] else [os.path.join(bindir, s[0])] + s[1:], timeout=SMOKE_TIMEOUT_S)', "run_step(s, timeout=SMOKE_TIMEOUT_S)", "test_nightly_update_raro/RaroCases.test_smoke_runs_the_binary_under_the_brew_prefix_even_with_another_one_first_on_the_path"),
    ("M79 --dry-run renomeia o state.json torto", "if not dry:\n            try:", "if True:\n            try:", "test_nightly_update_raro/RaroCases.test_dry_run_leaves_a_corrupt_state_where_it_is_so_the_next_real_run_still_warns"),
    ("M80 holds gravados depois do log", 'write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50], "last_night": night})', 'open(LOG, "a").close(); write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50], "last_night": night})', "test_nightly_update_raro/RaroCases.test_holds_are_written_even_when_the_log_cannot_be"),
    ("M81 holds gravados depois da linha da manhã", 'write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50], "last_night": night})', 'open(os.path.join(OUT, "morning-line.txt"), "a").close(); write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50], "last_night": night})', "test_nightly_update_raro/RaroCases.test_holds_are_written_even_when_the_morning_line_cannot_be"),
    ("M82 brew que não roda vira «nenhuma fórmula instalada»", 'ctx["brew_installed"] = set(li.out.split()) if li.rc == 0 else None', 'ctx["brew_installed"] = set(li.out.split()) if li.rc == 0 else (set() if li.why == "oserror" else None)', "test_nightly_update_raro/RaroCases.test_a_brew_that_does_not_run_makes_every_tool_an_error_never_absent"),
    ("M83 linha de item perdida some em silêncio", "for n in want if n not in got]", "for n in want if False]", "test_nightly_update_raro/RaroCases.test_a_tool_row_lost_on_the_way_is_an_error_not_a_silent_ok"),
    ("M84 prefixo do brew ilegível não para o item antes do upgrade", "if not bindir:\n            raise Unreadable(", "if False:\n            raise Unreadable(", "BrewCases.test_unreadable_brew_prefix_is_error_before_any_upgrade"),
    # ga-3gh8dx7.1.2 (fumaça do claude por NOME de passo, o contrato do brew da ga-a32iyof)
    ("M85 fumaça do claude sem nomear o passo que falhou (quebra nova fica escondida atrás da velha)", 'frozenset({self._step}) if st == "fail" and self._step else frozenset()', "frozenset()", "ClaudeCases.test_a_new_break_hidden_behind_a_failure_that_was_already_there_is_rolled_back"),
    # ga-3gh8dx7.1.3 (fatia 4, pacotes npm): «test_nightly_update_npm/NpmCases.teste» = o caso de test_nightly_update_npm.py
    ("M99 erro do pós-passo depois do update é ignorado (instalação meia-boca vira updated)", "return self._post() if r.rc == 0 else (False, tail(r.text))", "return (self._post() and (True, '')) if r.rc == 0 else (False, tail(r.text))", "test_nightly_update_npm/NpmCases.test_a_post_step_that_fails_after_the_update_is_a_command_error_never_updated"),
    ("M100 o update não roda o pós-passo", "return self._post() if r.rc == 0 else (False, tail(r.text))", "return (r.rc == 0, tail(r.text))", "test_nightly_update_npm/NpmCases.test_updated_runs_the_post_step_and_a_good_night_is_quiet"),
    ("M101 pós-passo que falha na volta derruba a volta", '        self._post()  # o pós-passo da volta (baixar o browser da versão antiga, em geral já baixado) NÃO é fatal: a fumaça depois da volta decide\n        return ""', '        if not self._post()[0]:\n            return "pós-passo da volta falhou"\n        return ""', "test_nightly_update_npm/NpmCases.test_the_rollback_goes_on_when_its_own_post_step_fails"),
    ("M102 servidor MCP calado até o prazo vira defeito da versão", 'return "unknown", f"servidor MCP calado por {timeout}s', 'return "fail", f"servidor MCP calado por {timeout}s', "test_nightly_update_npm/NpmCases.test_mcp_smoke_is_fail_only_with_proof_about_the_server"),
    ("M103 servidor MCP morto por SIGKILL vira defeito da versão", "if rc < 0 and -rc not in CRASH_SIGNALS:", "if False:", "test_nightly_update_npm/NpmCases.test_mcp_smoke_is_fail_only_with_proof_about_the_server"),
    ("M104 servidor MCP sem nenhuma ferramenta passa", "isinstance(tools, list) and tools else", "isinstance(tools, list) else", "test_nightly_update_npm/NpmCases.test_mcp_smoke_is_fail_only_with_proof_about_the_server"),
    ("M105 erro JSON-RPC do servidor deixa de ser dito", 'if m.get("error") is not None:', "if False:", "test_nightly_update_npm/NpmCases.test_mcp_smoke_is_fail_only_with_proof_about_the_server"),
    ("M106 pacote em dia não roda o pós-passo (o browser que falta segue faltando)", "if not dry and tool.has_refresh():", "if False:", "test_nightly_update_npm/NpmCases.test_a_current_package_with_a_missing_browser_gets_it_installed"),
    ("M107 o --dry-run baixa o browser", "if not dry and tool.has_refresh():", "if tool.has_refresh():", "test_nightly_update_npm/NpmCases.test_dry_run_installs_nothing_not_even_the_browser"),
    ("M108 pós-passo com erro e fumaça que passa vira updated (sem prova inteira)", 'if ok else ("kept_unknown", f"a fumaça que falhava passa, mas {out}', 'if True else ("kept_unknown", f"a fumaça que falhava passa, mas {out}', "test_nightly_update_npm/NpmCases.test_a_failing_smoke_that_now_passes_with_a_post_step_that_failed_is_kept_unknown_not_updated"),
    ("M109 browser que não instala e a fumaça que segue falhando ficam current (sem bead)", '"update_failed", f"a fumaça segue falhando depois do pós-passo', '"current", f"a fumaça segue falhando depois do pós-passo', "test_nightly_update_npm/NpmCases.test_a_current_package_whose_browser_cannot_be_installed_is_update_failed"),
    ("M110 fumaça sem resposta depois do pós-passo é ignorada", 'elif sa != "ok":', "elif False:", "test_nightly_update_npm/NpmCases.test_a_current_package_whose_server_does_not_answer_is_kept_unknown"),
    ("M111 pós-passo que falhou com a fumaça passando não deixa nota", 'elif not ok:\n        row["detail"]', 'elif False:\n        row["detail"]', "test_nightly_update_npm/NpmCases.test_a_current_package_with_the_browser_present_stays_current_even_if_the_post_step_fails"),
    ("M112 pasta do pacote que não dá para ler vira «ausente»", 'raise Unreadable(f"{self.name} ilegível: {e.__class__.__name__} ao procurar o pacote em {self.dir}")', "return False", "test_nightly_update_npm/NpmCases.test_unreadable_reads_are_error_never_current_or_absent"),
    ("M113 npm ls sem JSON vira «nenhum pacote global»", 'if not isinstance(deps, dict):\n            raise Unreadable(f"npm ls -g ilegível (rc {r.rc})")', "if not isinstance(deps, dict):\n            return {}", "test_nightly_update_npm/NpmCases.test_unreadable_reads_are_error_never_current_or_absent"),
    ("M114 npm ls que sai 1 com o JSON bom vira ilegível", 'deps = json.loads(r.out).get("dependencies", {} if r.rc == 0 else None)', 'deps = json.loads(r.out).get("dependencies", {}) if r.rc == 0 else None', "test_nightly_update_npm/NpmCases.test_a_global_package_is_updated_rolled_back_and_never_installed_when_absent"),
    ("M131 npm ls que falha com o JSON de erro vira «nenhum pacote global»", 'deps = json.loads(r.out).get("dependencies", {} if r.rc == 0 else None)', 'deps = json.loads(r.out).get("dependencies", {})', "test_nightly_update_npm/NpmCases.test_unreadable_reads_are_error_never_current_or_absent"),
    ("M115 candidata lida com busca solta (aceita «0.0.88-beta.1» e lixo depois da versão)", 'if not NPM_VER.fullmatch(v):\n            raise Unreadable(f"npm view', 'if ver_of(v) is None:\n            raise Unreadable(f"npm view', "test_nightly_update_npm/NpmCases.test_unreadable_reads_are_error_never_current_or_absent"),
    ("M116 `latest` mais velho rebaixa o pacote", "return v if num(v) > num(self.version()) else None", "return v if v != self.version() else None", "test_nightly_update_npm/NpmCases.test_a_latest_that_is_not_newer_never_downgrades"),
    ("M117 escopo do pacote npm fora do NEVER (@gastown/...)", 'not NEVER.intersection(re.split(r"[@/]", nm))', "not NEVER.intersection([nm])", "test_nightly_update_npm/NpmCases.test_malformed_npm_items_are_blind_not_a_worker_crash"),
    ("M118 NEVER ignorado em item npm", 'not NEVER.intersection(re.split(r"[@/]", nm)) and ', "", "test_nightly_update_npm/NpmCases.test_malformed_npm_items_are_blind_not_a_worker_crash"),
    ("M119 item npm com `dir` E `global` (ou nenhum dos dois) passa", 'bool(it.get("dir")) != bool(it.get("global"))', '(it.get("dir") or it.get("global"))', "test_nightly_update_npm/NpmCases.test_malformed_npm_items_are_blind_not_a_worker_crash"),
    ("M120 comando com palavra que não é texto passa no manifest", "a and all(isinstance(w, str) and w for w in a) for a in x)", "a for a in x)", "test_nightly_update_npm/NpmCases.test_malformed_npm_items_are_blind_not_a_worker_crash"),
    ("M121 `npm` do manifest que não é lista cai no worker", "if npms is not None and not isinstance(npms, list):", "if False:", "test_nightly_update_npm/NpmCases.test_malformed_npm_items_are_blind_not_a_worker_crash"),
    ("M122 linha de pacote npm perdida some em silêncio", '**{i["name"]: "npm" for i in man.get("npm") or []}', "**{}", "test_nightly_update_npm/NpmCases.test_a_lost_npm_row_is_an_error_not_a_silent_ok"),
    ("M123 fumaça do npm sem nomear o passo que falhou (quebra nova escondida atrás da velha)", 'return st, why, frozenset(n for n, r in zip(names, rs) if r[0] == "fail")', "return st, why, frozenset()", "test_nightly_update_npm/NpmCases.test_a_new_server_break_behind_an_old_smoke_failure_is_rolled_back"),
    ("M124 servidor MCP calado fica vivo depois da fumaça", "if p.poll() is None:", "if False:", "test_nightly_update_npm/NpmCases.test_a_silent_or_killed_server_after_the_update_is_unknown_not_a_rollback"),
    ("M125 o motivo da morte do servidor perde o stderr dele", 'txt = tail(errf.read().decode("utf-8", "replace"), 160)', 'txt = ""', "test_nightly_update_npm/NpmCases.test_mcp_smoke_is_fail_only_with_proof_about_the_server"),
    ("M126 fumaça do npm sem o servidor MCP", 'if self.item.get("mcp"):', "if False:", "test_nightly_update_npm/NpmCases.test_a_server_that_dies_after_the_update_rolls_back_and_the_bad_version_is_held"),
    ("M127 pacote global instalado sem -g", '([] if self.dir else ["-g"])', "[]", "test_nightly_update_npm/NpmCases.test_a_global_package_is_updated_rolled_back_and_never_installed_when_absent"),
    ("M128 npm instala fora da pasta do pacote", 'return sh(["npm"] + args, timeout=timeout, cwd=self.dir)', 'return sh(["npm"] + args, timeout=timeout)', "test_nightly_update_npm/NpmCases.test_updated_runs_the_post_step_and_a_good_night_is_quiet"),
    ("M129 sem a fumaça de ANTES do pós-passo o browser que faltava não é provado", "    sb, why_b, _ = tool.smoke()\n    ok, out = tool.refresh()", '    sb, why_b, _ = "ok", "", frozenset()\n    ok, out = tool.refresh()', "test_nightly_update_npm/NpmCases.test_a_current_package_with_a_missing_browser_gets_it_installed"),
    ("M130 pacote global ausente vira presente", "return self.name in self._deps()", "self._deps(); return True", "test_nightly_update_npm/NpmCases.test_a_global_package_is_updated_rolled_back_and_never_installed_when_absent"),
    # gate ga-3gh8dx7.1.3: os 2 achados RARO (ga-ynnscvo, test_nightly_update_npm_raro.py, travado)
    ("M132 pedido do servidor com `method` e `result` vira a resposta (o `method` não é olhado)", ' and "method" not in m', "", "test_nightly_update_npm_raro/NpmRaroCases.test_a_message_from_the_server_with_the_awaited_id_is_never_the_answer"),
    ("M133 linha só com o id esperado vira a resposta (sem `result` nem `error`)", ' and ("result" in m or "error" in m)', "", "test_nightly_update_npm_raro/NpmRaroCases.test_a_message_from_the_server_with_the_awaited_id_is_never_the_answer"),
    ("M134 a resposta com `error` deixa de ser resposta (o erro de verdade vira «calado»)", '("result" in m or "error" in m)', '"result" in m', "test_nightly_update_npm_raro/NpmRaroCases.test_the_answers_that_prove_a_defect_are_still_read_as_fail"),
    ("M135 a resposta com `result` deixa de ser resposta (só `error` conta)", '("result" in m or "error" in m)', '"error" in m', "test_nightly_update_npm_raro/NpmRaroCases.test_the_answers_that_prove_a_defect_are_still_read_as_fail"),
    ("M136 pedido do servidor com o id esperado volta a ser a resposta (a atualização volta atrás por ele)", 'm.get("id") == n and "method" not in m and ("result" in m or "error" in m)', 'm.get("id") == n', "test_nightly_update_npm_raro/NpmRaroCases.test_a_server_that_asks_before_it_answers_does_not_roll_the_update_back"),
    ("M137 o passo que sai com rc 75 não é unknown (o prazo de abrir o browser volta atrás)", "if r.rc == RC_SEM_PROVA:", "if False:", "test_nightly_update_npm_raro/NpmRaroCases.test_a_launch_timeout_after_the_update_keeps_the_new_version_without_a_rollback_or_a_bead"),
    ("M138 o passo que sai com rc 75 vira ok", 'return "unknown", f"{argv[0]}: sem prova (rc {r.rc})', 'return "ok", f"{argv[0]}: sem prova (rc {r.rc})', "test_nightly_update_npm_raro/NpmRaroCases.test_the_browser_smoke_tells_a_launch_timeout_from_a_browser_that_cannot_open"),
    ("M139 todo rc ≠ 0 vira unknown (o executável ausente deixa de voltar atrás)", "if r.rc == RC_SEM_PROVA:", "if r.rc:", "test_nightly_update_npm_raro/NpmRaroCases.test_a_browser_that_cannot_open_after_the_update_is_still_rolled_back"),
    ("M140 o snippet do browser sai 1 no prazo do Playwright (TimeoutError não é distinguido)", """e.name==='TimeoutError'?" + str(RC_SEM_PROVA) + ":1""", "1", "test_nightly_update_npm_raro/NpmRaroCases.test_a_launch_timeout_on_a_current_package_is_kept_unknown_not_update_failed"),
    ("M141 o snippet do browser sai rc 75 em TODO erro de abertura (o executável ausente vira unknown)", """e.name==='TimeoutError'?" + str(RC_SEM_PROVA) + ":1""", '" + str(RC_SEM_PROVA) + "', "test_nightly_update_npm_raro/NpmRaroCases.test_the_browser_smoke_tells_a_launch_timeout_from_a_browser_that_cannot_open"),
    ("M142 o snippet do browser sai com um rc que o passo não conhece (76 em vez de RC_SEM_PROVA)", """?" + str(RC_SEM_PROVA) + ":1""", "?76:1", "test_nightly_update_npm_raro/NpmRaroCases.test_the_browser_smoke_tells_a_launch_timeout_from_a_browser_that_cannot_open"),
    # fatia 5 (ga-3gh8dx7.1.4): mini16 e MBP por ssh, --report (test_nightly_update_machines.py)
    ('M161 MBP em uso atualiza','if kv.get("presence") != "livre" or kv.get("paused", "1") != "0":', 'if False:', 'test_nightly_update_machines/MachineCases.test_mbp_in_use_paused_or_with_unreadable_presence_is_not_touched'),
    ('M143 MBP pausado atualiza', ' or kv.get("paused", "1") != "0":', ':', 'test_nightly_update_machines/MachineCases.test_mbp_in_use_paused_or_with_unreadable_presence_is_not_touched'),
    ('M144 sem a porta de presença', 'if h.get("presence_gate") or hostkey == "mbp":', 'if False:','test_nightly_update_machines/MachineCases.test_mbp_in_use_paused_or_with_unreadable_presence_is_not_touched'),
    ('M145 ssh que não chega não é detectado', 'if r.rc in (255, None) and not any(read_rows(r.out)[:2]):', 'if False:', 'test_nightly_update_machines/MachineCases.test_ssh_down_mini16_is_unreachable_with_a_bead_and_the_sleeping_mbp_is_asleep_without_one'),
    ('M146 host que não dorme vira asleep (sem bead)', 'state="asleep" if asleep else "unreachable"', 'state="asleep"','test_nightly_update_machines/MachineCases.test_ssh_down_mini16_is_unreachable_with_a_bead_and_the_sleeping_mbp_is_asleep_without_one'),
    ('M147 unreachable não alarma', 'sick = [m for m in results if m["state"] in ("unreachable", "incomplete", "error")]', 'sick = [m for m in results if m["state"] in ("incomplete", "error")]', 'test_nightly_update_machines/MachineCases.test_ssh_down_mini16_is_unreachable_with_a_bead_and_the_sleeping_mbp_is_asleep_without_one'),
    ('M148 worker sem linha final conta como ok (por ssh)', 'if not ended:', 'if False:', 'test_nightly_update_machines/MachineCases.test_worker_that_dies_midway_is_incomplete_with_a_bead'),
    ('M149 chave na linha de comando do ssh', '; export PATH; exec python3 -I -c "', '; export PATH; K=" + payload.decode().split(chr(10))[0] + "; exec python3 -I -c "', 'test_nightly_update_machines/MachineCases.test_three_machines_same_version_and_the_key_never_reaches_the_ssh_argv'),
    ('M150 --only ignorado', 'wanted = list(dict.fromkeys(x for x in (a.only or os.environ.get("NU_MACHINES", "")).split(",") if x)) or list(FLEET)', 'wanted = list(FLEET)', 'test_nightly_update_machines/MachineCases.test_only_picks_the_machines_and_a_wrong_name_is_a_usage_error'),
    ('M151 nome de máquina torto aceito', 'if [w for w in wanted if w not in FLEET]:', 'if False:', 'test_nightly_update_machines/MachineCases.test_only_picks_the_machines_and_a_wrong_name_is_a_usage_error'),
    ('M152 host torto na config é aceito', 'if not isinstance(h, dict) or not isinstance(h.get("ssh"), str) or not re.fullmatch(r"[A-Za-z0-9._@][A-Za-z0-9._@-]*", h["ssh"]):', 'if not isinstance(h, dict):', 'test_nightly_update_machines/MachineCases.test_a_malformed_host_in_the_config_is_an_error_with_a_bead_and_the_others_run'),
    ('M153 config do ssh ilegível não é rodada cega', 'return blind(f"config do provider ilegível ({cfg_path}: {e.__class__.__name__}): não sei alcançar mini16/mbp", a.dry_run)', 'raw = {}', 'test_nightly_update_machines/MachineCases.test_unreadable_ssh_config_is_a_blind_round_only_when_a_remote_machine_is_wanted'),
    ('M154 defeito numa máquina derruba a rodada', 'except Exception as e:  # noqa: BLE001 — defeito do job nesta máquina', 'except ZeroDivisionError as e:  # noqa: BLE001 — defeito do job nesta máquina', 'test_nightly_update_machines/MachineCases.test_a_job_defect_in_one_machine_does_not_lose_the_others'),
    ('M155 report ignora a falha', 'n["bad"] == 0 and', 'True and', 'test_nightly_update_machines/ReportCases.test_a_failure_a_different_version_or_a_gap_breaks_the_streak'),
    ('M156 report: claude de menos de 3 máquinas serve', 'set(n["claude"]) == set(FLEET) and', 'True and', 'test_nightly_update_machines/ReportCases.test_a_night_without_proof_for_all_three_machines_is_not_a_good_night'),
    ('M157 report: estado da máquina não conta', 'all(n["hosts"].get(h) == "ok" for h in FLEET)', 'True', 'test_nightly_update_machines/ReportCases.test_a_night_without_proof_for_all_three_machines_is_not_a_good_night'),
    ('M158 report: buraco entre as noites conta', '(prev - night).days != 1', 'False', 'test_nightly_update_machines/ReportCases.test_a_failure_a_different_version_or_a_gap_breaks_the_streak'),
    ('M159 report: --nights ignorado', 'sorted(by)[-max(nights, 1):]', 'sorted(by)', 'test_nightly_update_machines/ReportCases.test_nights_limits_the_listing_and_a_torn_line_is_skipped_with_a_warning'),
    ('M160 report: linha torta pulada em silêncio', '    if skipped:\n', '    if False:\n', 'test_nightly_update_machines/ReportCases.test_nights_limits_the_listing_and_a_torn_line_is_skipped_with_a_warning'),
    ('M162 MBP sem a flag na config é tocado em uso', ' or hostkey == "mbp":', ':', 'test_nightly_update_machines/MachineCases.test_the_mbp_is_gated_by_presence_even_when_the_config_forgets_the_flag'),
    ('M163 a porta de presença vale em toda máquina com ssh', 'if h.get("presence_gate") or hostkey == "mbp":', 'if True:', 'test_nightly_update_machines/MachineCases.test_the_mbp_is_gated_by_presence_even_when_the_config_forgets_the_flag'),
    ('M164 chave recusada do MBP vira «dormindo» (stderr ignorado)', 'asleep = h.get("sleeps") and (r.rc is None or SLEEP_ERR.search(r.err)) and not NOT_SLEEP.search(r.err)', 'asleep = h.get("sleeps")', 'test_nightly_update_machines/MachineCases.test_a_ssh_that_fails_for_a_reason_other_than_sleep_is_unreachable_with_a_bead_even_on_the_sleeping_mbp'),
    ('M165 «Permission denied» não conta como config quebrada', 'r"Permission denied|Host key verification failed|Could not resolve hostname"', 'r"Host key verification failed|Could not resolve hostname"', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_that_answered_is_unreachable_even_beside_a_timeout_of_another_address'),
    ('M166 «Host key verification failed» não conta como config quebrada', 'r"Permission denied|Host key verification failed|Could not resolve hostname"', 'r"Permission denied|Could not resolve hostname"', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_that_answered_is_unreachable_even_beside_a_timeout_of_another_address'),
    ('M167 «Could not resolve hostname» não conta como config quebrada', 'r"Permission denied|Host key verification failed|Could not resolve hostname"', 'r"Permission denied|Host key verification failed"', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_that_answered_is_unreachable_even_beside_a_timeout_of_another_address'),
    ('M168 report: a idade conta da PRIMEIRA noite, não da última', '(today - max(by)).days', '(today - min(by)).days', 'test_nightly_update_machines/ReportCases.test_the_report_says_how_old_the_last_recorded_night_is'),
    ('M169 report: relógio torto cai num traceback', 'except ValueError as e:\n        print(f"nightly-update: {one(e, 200)}", file=sys.stderr)', 'except ZeroDivisionError as e:\n        print(f"nightly-update: {one(e, 200)}", file=sys.stderr)', 'test_nightly_update_machines/ReportCases.test_an_unreadable_clock_is_rc_1_with_no_made_up_age'),
    ('M170 report: log sem noite legível quebra o relatório', '    if by:  # sem nenhuma noite legível', '    if True:  # sem nenhuma noite legível', 'test_nightly_update_machines/ReportCases.test_the_report_says_how_old_the_last_recorded_night_is'),
    # ga-9cd9r5k: os 4 achados RARO da fatia 5 (test_nightly_update_machines_raro.py, travado)
    ('M171 «timed out» não prova sono', 'r"timed out|Timeout, server|No route to host"', 'r"Timeout, server|No route to host"', 'test_nightly_update_machines_raro/MachinesRaro.test_the_texts_of_a_host_that_stopped_answering_are_asleep_without_a_bead'),
    ('M172 «Timeout, server» não prova sono', 'r"timed out|Timeout, server|No route to host"', 'r"timed out|No route to host"', 'test_nightly_update_machines_raro/MachinesRaro.test_the_texts_of_a_host_that_stopped_answering_are_asleep_without_a_bead'),
    ('M173 «No route to host» não prova sono', 'r"timed out|Timeout, server|No route to host"', 'r"timed out|Timeout, server"', 'test_nightly_update_machines_raro/MachinesRaro.test_the_texts_of_a_host_that_stopped_answering_are_asleep_without_a_bead'),
    ('M174 o prazo esgotado (rc None) não prova sono', '(r.rc is None or SLEEP_ERR.search(r.err))', 'SLEEP_ERR.search(r.err)', 'test_nightly_update_machines_raro/MachinesRaro.test_an_ssh_that_hangs_until_the_machine_deadline_is_asleep_on_a_host_that_sleeps'),
    ('M175 todo texto de ssh que falhou vale como sono (a regra de antes: só o veto)', '(r.rc is None or SLEEP_ERR.search(r.err)) and not NOT_SLEEP', 'not NOT_SLEEP', 'test_nightly_update_machines_raro/MachinesRaro.test_an_ssh_failure_with_no_proof_of_sleep_is_unreachable_with_a_bead_even_on_the_sleeping_mbp'),
    ('M176 o host que respondeu dorme quando um prazo estourou ao lado', ' and not NOT_SLEEP.search(r.err)\n', '\n', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_that_answered_is_unreachable_even_beside_a_timeout_of_another_address'),
    ('M177 host que começa com «-» é entregue ao ssh', 're.fullmatch(r"[A-Za-z0-9._@][A-Za-z0-9._@-]*", h["ssh"])', 're.fullmatch(r"[A-Za-z0-9._@-]+", h["ssh"])', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_that_ssh_would_read_as_an_option_is_never_handed_to_it'),
    ('M178 host com «-» no meio é recusado', 're.fullmatch(r"[A-Za-z0-9._@][A-Za-z0-9._@-]*", h["ssh"])', 're.fullmatch(r"[A-Za-z0-9._@][A-Za-z0-9._@]*", h["ssh"])', 'test_nightly_update_machines_raro/MachinesRaro.test_a_host_with_a_dash_inside_or_a_user_is_still_handed_to_ssh'),
    ('M179 defeito do path_extra é ignorado', '    if bad + bad_opts:', '    if bad_opts:', 'test_nightly_update_machines_raro/MachinesRaro.test_a_path_extra_entry_the_job_would_drop_is_a_machine_error_naming_it'),
    ('M180 defeito do ssh_opts é ignorado', '    if bad + bad_opts:', '    if bad:', 'test_nightly_update_machines_raro/MachinesRaro.test_an_ssh_opts_entry_that_is_not_text_is_a_machine_error_naming_it'),
    ('M181 path_extra/ssh_opts que não é lista some calado', '            return [], [f"{k} não é uma lista ({one(repr(v), 40)})"]', '            return [], []', 'test_nightly_update_machines_raro/MachinesRaro.test_a_path_extra_or_ssh_opts_that_is_not_a_list_is_a_machine_error_naming_it'),
    ('M182 o padrão PATH_OK não é aplicado à entrada', 'ok is None or ok.fullmatch(x) is not None', 'True', 'test_nightly_update_machines_raro/MachinesRaro.test_a_path_extra_entry_the_job_would_drop_is_a_machine_error_naming_it'),
    ('M183 entrada que não é texto passa', 'return isinstance(x, str) and (ok is None or ok.fullmatch(x) is not None)', 'return (ok is None or ok.fullmatch(x) is not None)', 'test_nightly_update_machines_raro/MachinesRaro.test_an_ssh_opts_entry_that_is_not_text_is_a_machine_error_naming_it'),
    ('M184 chave ausente ou null vira defeito', '        if v is None:\n            return [], []\n', '', 'test_nightly_update_machines_raro/MachinesRaro.test_a_good_missing_null_or_empty_path_extra_and_ssh_opts_still_run'),
    ('M185 o defeito não nomeia a entrada', '"; ".join(bad + bad_opts)', '"defeito"', 'test_nightly_update_machines_raro/MachinesRaro.test_a_path_extra_entry_the_job_would_drop_is_a_machine_error_naming_it'),
    ('M186 o payload leva o caminho do manifest, não o manifest', 'base = {"manifest": man, "holds"', 'base = {"manifest_path": man_path, "holds"', 'test_nightly_update_machines_raro/MachinesRaro.test_the_remote_worker_gets_the_manifest_in_the_payload_not_a_path_it_cannot_open'),
    ('M187 o `manifest` do payload não vence o caminho', 'if "manifest" in cfg else load_manifest', 'if False else load_manifest', 'test_nightly_update_machines_raro/MachinesRaro.test_the_worker_uses_the_manifest_of_its_payload_and_refuses_one_that_is_not_a_manifest'),
    ('M188 `manifest` vazio ou nulo no payload cai no caminho/padrão', 'if "manifest" in cfg else load_manifest', 'if cfg.get("manifest") else load_manifest', 'test_nightly_update_machines_raro/MachinesRaro.test_the_worker_uses_the_manifest_of_its_payload_and_refuses_one_that_is_not_a_manifest'),
    ('M189 o `manifest` do payload não é validado', 'check_manifest(cfg["manifest"]) if "manifest" in cfg', 'cfg["manifest"] if "manifest" in cfg', 'test_nightly_update_machines_raro/MachinesRaro.test_the_worker_uses_the_manifest_of_its_payload_and_refuses_one_that_is_not_a_manifest'),
]


def run_mutants() -> int:
    from concurrent.futures import ThreadPoolExecutor
    src = open(SCRIPT).read()

    def passes(test: str, text: str) -> bool:
        """roda só `test` contra `text` como nightly-update.py numa pasta temporária (com o provider da chave ao lado, onde o script o procura): True = o teste passou."""
        d = tempfile.mkdtemp(prefix="nu-mut-")
        try:
            p = os.path.join(d, "nightly-update.py")
            with open(p, "w") as f:
                f.write(text)
            os.symlink(os.path.join(HERE, "gc-session-ssh"), os.path.join(d, "gc-session-ssh"))
            tfile, _, tname = test.rpartition("/")  # «arquivo/Classe.teste»: o caso mora noutro arquivo de teste (os travados da ga-5353jch, ga-3d3a09i e ga-a32iyof: test_nightly_update_pending_beads.py, test_nightly_update_holds.py, test_nightly_update_raro.py)
            return subprocess.run([sys.executable, "-I", os.path.join(HERE, tfile + ".py") if tfile else os.path.realpath(__file__), tname], env=dict(os.environ, NU_SCRIPT=p), capture_output=True, text=True, timeout=600).returncode == 0
        finally:
            shutil.rmtree(d, True)

    def one(m: tuple) -> tuple:
        name, old, new, test = m
        if src.count(old) < 1:
            return name, "INAPLICÁVEL (trecho não encontrado: ajuste o mutante)"
        if not control[test]:
            return name, "CONTROLE REPROVOU (o teste não passa nem sem o mutante nesta pasta: «morto» seria só o ambiente quebrado)"
        return name, "SOBREVIVEU" if passes(test, src.replace(old, new, 1)) else "MORTO"

    with ThreadPoolExecutor(max_workers=4) as ex:
        tests = sorted({m[3] for m in MUTANTS})
        control = dict(zip(tests, ex.map(lambda t: passes(t, src), tests)))  # sem mutante o teste TEM que passar: senão «MORTO» não prova nada (foi assim que o M56 «morria» sem o provider ao lado)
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
