#!/usr/bin/env bash
# mbp-worktree-install.selftest.sh — hermético: o «MBP» é uma pasta temporária (o ssh falso roda o comando LOCAL), a origem é um bare local em file://, o veredito de presença e o do provider são scripts falsos. ga-pvnh5al.
#
# Contents
#   O que prova
#
# O QUE PROVA: o defeito (o gate do provider recusava o host por falta do helper do worktree, e o MBP nunca recebia bead) some depois do `apply`; o `apply` valida a config ANTES de tocar no MBP, só instala com o MBP LIVRE
#   («não sei» não instala), só grava a config DEPOIS de o helper estar lá com o sha256 certo e o clone feito, e repetir não regrava nada.
#   ga-k7psquz (lastro hq-mutants): cada ponto de falha diz o que houve com o código certo (mensagem, rc, corte do texto, tempo limite, formato da config regravada, releitura que não bate).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; INST="$HERE/mbp-worktree-install.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/mbp-wt-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$T/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
mkdir -p "$HOME" "$T/city/.gc" "$T/mbphome"
O="$T/origin.git"; git init -q --bare -b main "$O"; W="$T/seed"; git init -q -b main "$W"; echo a > "$W/a.txt"; git -C "$W" add a.txt; git -C "$W" commit -qm um; git -C "$W" remote add o "file://$O"; git -C "$W" push -q o main
# ssh falso: ignora as opções, roda o comando (último argumento) numa shell LOCAL; FAKE_SSH_FAIL_SEND / FAKE_SSH_CORRUPT estragam o envio do helper, FAKE_SSH_NOISE é o stderr dele (e do clone);
# FAKE_SSH_BOOT = quiet|okline|noise estraga só o clone (rc 0 sem a linha «pull», linha «pull» com rc 3, stderr longo); FAKE_SSH_KILL mata o instalador (o pai) no 1º ssh
cat > "$T/ssh" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE_SSH_LOG"
prog="${@: -1}"
[ -n "${FAKE_SSH_KILL:-}" ] && { kill -KILL "$PPID"; exit 0; }
[ -n "${FAKE_SSH_AUTH:-}" ] && case "$prog" in *" bootstrap "*) echo "bootstrap rig=x url=y"; echo "pull x: ERRO failed to get: -25308" >&2; exit 1;; esac
case "${FAKE_SSH_BOOT:-}:$prog" in quiet:*" bootstrap "*) echo "bootstrap rig=x"; exit 0;; okline:*" bootstrap "*) echo "pull whatsapp_automation: ok"; exit 3;; noise:*" bootstrap "*) printf '%s' "$FAKE_SSH_NOISE" >&2; exit 1;; esac
case "$prog" in *"cat >"*) [ -n "${FAKE_SSH_FAIL_SEND:-}" ] && { printf '%s' "${FAKE_SSH_NOISE:-}" >&2; exit 1; }; [ -n "${FAKE_SSH_CORRUPT:-}" ] && { cat > /dev/null; printf garbage | bash -c "$prog"; exit; } ;; esac
exec bash -c "$prog"
EOF
chmod +x "$T/ssh"
# presença falsa (livre por padrão) e gate falso: «ok» só se o helper EXISTE e é executável (a mesma pergunta do provider de verdade)
printf '#!/bin/bash\nf="$T_CHECK_MODE"\ncase "$f" in uso) printf "presence=uso\\npresence_why=input_recente\\n"; exit 98;; mudo) exit 0;; sem) exit 127;; *) printf "presence=livre\\nidle_s=9999\\n"; exit 0;; esac\n' > "$T/check.sh"
printf '#!/bin/bash\nif [ -x "%s/gt-remote/bin/node-remote-git.sh" ]; then echo "{\\"ok\\": true, \\"host\\": \\"mbp\\"}"; else echo "{\\"ok\\": false, \\"reason\\": \\"o host mbp não tem o helper do worktree executável\\"}"; fi\n' "$T/mbphome" > "$T/gate.sh"
chmod +x "$T/check.sh" "$T/gate.sh"
export GC_CITY_PATH="$T/city" GC_SSH_BIN="$T/ssh" FAKE_SSH_LOG="$T/ssh.log" MBP_WT_CHECK="$T/check.sh" MBP_WT_GATE="$T/gate.sh" MBP_WT_URL_WHATSAPP_AUTOMATION="file://$O"
CFG="$T/city/.gc/session-ssh.json"
mkcfg() { python3 - "$CFG" "$T/mbphome" "$1" <<'PYEOF'
import json, sys
cfg_path, home, variant = sys.argv[1:4]
mbp = {"ssh": "fake@mbp", "cap": 4, "remote_home": home, "remote_root": home + "/gt-remote/bundle", "presence_gate": True, "sleeps": True, "gui_agent": True, "nota": "n" + chr(227) + "o", "worktree_rigs": {"wa-worker": "whatsapp_automation"}}
cfg = {"default_host": "hetzner", "hosts": {"hetzner": {"ssh": "h", "cap": 10, "worktree_rigs": {"dog": "gascity"}}, "mbp": mbp}}
if variant == "sem-bloco": del cfg["hosts"]["mbp"]
elif variant == "sem-rigs": del mbp["worktree_rigs"]
elif variant == "alheio": mbp["worktree_bin"] = "/outro/helper.sh"
elif variant == "sem-home": del mbp["remote_home"]
elif variant == "sem-hosts": del cfg["hosts"]
elif variant == "raiz-lista": cfg = []
if variant == "torto":
    open(cfg_path, "w").write("{nao e json")
else:
    json.dump(cfg, open(cfg_path, "w"), indent=2)
PYEOF
}
run() { "$INST" "$@" > "$T/out" 2>&1; echo $?; }
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }
# o `sha` vazio nos DOIS lados faria «antes = depois» passar de graça: sem ele lendo este arquivo, o selftest nem começa
[ -n "$(sha "$0")" ] || { echo "FAIL sha: nem shasum nem sha256sum leem $0"; exit 1; }
reset() { : > "$T/ssh.log"; find "$T/mbphome" -mindepth 1 -delete 2>/dev/null; unset FAKE_SSH_FAIL_SEND FAKE_SSH_CORRUPT FAKE_SSH_AUTH FAKE_SSH_KILL FAKE_SSH_BOOT FAKE_SSH_NOISE T_CHECK_MODE; rm -f "$CFG".bak-*; mkcfg "${1:-ok}"; }

echo "== antes: o defeito (o gate do provider recusa o host por falta do helper)"
reset; "$T/gate.sh" | grep -q '"ok": false' && ok "antes do apply o veredito diz «não tem o helper do worktree executável»" || no "gate antes"

echo "== plan não conecta nem grava"
reset; h0=$(sha "$CFG"); [ "$(run plan)" = 0 ] && grep -q "node-remote-git.sh" "$T/out" && grep -q "whatsapp_automation" "$T/out" && ok "plan: rc 0 e diz o helper e o rig" || no "plan" "$(cat "$T/out")"
[ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "plan: nenhum ssh e a config intacta" || no "plan tocou em algo"

echo "== MBP que não está livre (ou que não sei se está) não recebe nada"
for modo in uso mudo sem; do
  reset; h0=$(sha "$CFG"); export T_CHECK_MODE=$modo
  [ "$(run apply)" = 3 ] && grep -q "NAO INSTALEI" "$T/out" && [ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && [ -z "$(ls -A "$T/mbphome")" ] && ok "presença «$modo»: rc 3, nenhum ssh, config e MBP intactos" || no "presença $modo" "$(cat "$T/out")"
done

echo "== config inválida: recusa ANTES de tocar no MBP"
for v in sem-bloco sem-rigs alheio sem-home sem-hosts raiz-lista torto; do
  reset "$v"; h0=$(sha "$CFG")
  [ "$(run apply)" = 1 ] && grep -q "NAO INSTALEI" "$T/out" && [ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "config «$v»: rc 1, nenhum ssh, config intacta" || no "config $v" "$(cat "$T/out")"
done

echo "== o caminho feliz"
reset; export T_CHECK_MODE=livre; r=$(run apply)
[ "$r" = 0 ] && ok "apply: rc 0" || no "apply" "rc $r $(cat "$T/out")"
HB="$T/mbphome/gt-remote/bin/node-remote-git.sh"
[ -x "$HB" ] && [ "$(sha "$HB")" = "$(sha "$HERE/node-remote-git.sh")" ] && ok "o helper está no MBP, executável e IGUAL (sha256) ao do repositório" || no "helper"
git -C "$T/mbphome/gt-remote/git/whatsapp_automation/repo.git" rev-parse -q --verify refs/remotes/origin/main >/dev/null && ok "o rig foi clonado (origin/main no clone do MBP)" || no "clone"
python3 - "$CFG" "$T/mbphome" <<'PYEOF' && ok "a config ganhou worktree_bin/worktree_git e NADA mais mudou (outro host e as outras chaves iguais)" || no "config depois"
import json, sys
c = json.load(open(sys.argv[1])); h = sys.argv[2]
m = c["hosts"]["mbp"]
assert m["worktree_bin"] == h + "/gt-remote/bin/node-remote-git.sh" and m["worktree_git"] == h + "/gt-remote/git", m
assert m["gui_agent"] is True and m["presence_gate"] is True and m["cap"] == 4 and m["worktree_rigs"] == {"wa-worker": "whatsapp_automation"}
assert c["hosts"]["hetzner"] == {"ssh": "h", "cap": 10, "worktree_rigs": {"dog": "gascity"}} and c["default_host"] == "hetzner"
PYEOF
ls "$CFG".bak-*-ga-pvnh5al >/dev/null 2>&1 && ok "cópia de segurança da config gravada" || no "backup"
"$T/gate.sh" | grep -q '"ok": true' && grep -q "ok=True" "$T/out" && ok "depois: o veredito do provider libera, e o apply o mostrou" || no "gate depois" "$(cat "$T/out")"
# leituras daqui: vazio (sha sem saída, linha ou acento ausentes) → reprova; falhou/ilegível (grep sem arquivo) → reprova: nunca «passa por vazio»
w12=$(sha "$HERE/node-remote-git.sh" | cut -c1-12)
grep -qF "helper instalado e conferido (sha256 $w12)" "$T/out" && grep -q "ok=True reason=$" "$T/out" && ok "o apply diz os 12 primeiros caracteres do sha256 do helper e o veredito SEM motivo («reason=» vazio, nunca «None»)" || no "mensagens do apply" "$(cat "$T/out")"
grep -q "n$(printf '\303\243')o" "$CFG" && grep -qx '  "hosts": {' "$CFG" && ok "a config regravada guarda o acento cru (sem \\u) e o recuo de 2 espaços" || no "formato da config"

echo "== repetir é seguro"
h1=$(sha "$CFG"); nb=$(ls "$CFG".bak-* | wc -l)
[ "$(run apply)" = 0 ] && [ "$(sha "$CFG")" = "$h1" ] && [ "$(ls "$CFG".bak-* | wc -l)" = "$nb" ] && ok "2º apply: rc 0, config igual e nenhuma cópia nova" || no "repetição" "$(cat "$T/out")"

echo "== falhas no meio NÃO deixam a config gravada"
reset; h0=$(sha "$CFG"); export FAKE_SSH_FAIL_SEND=1
[ "$(run apply)" = 1 ] && [ "$(sha "$CFG")" = "$h0" ] && ok "envio do helper que falha: rc 1 e config intacta" || no "envio falho" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export FAKE_SSH_CORRUPT=1
[ "$(run apply)" = 1 ] && grep -q "NÃO confere" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "helper que chega estragado (sha256 diferente): rc 1 e config intacta" || no "helper estragado" "$(cat "$T/out")"
# «NÃO confere» também sai do CLONE: o que prova que parou no helper é a frase própria, os dois sha (12 caracteres) e nenhuma chamada de bootstrap no log (que existe: tem o envio)
printf garbage > "$T/garbage"; g12=$(sha "$T/garbage" | cut -c1-12)
grep -qF "o helper no MBP NÃO confere (rc 0, sha $g12 vs $w12)" "$T/out" && grep -q "cat >" "$T/ssh.log" && ! grep -q " bootstrap " "$T/ssh.log" && ok "helper estragado: a mensagem traz os dois sha e o clone NEM começou" || no "msg do helper estragado" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export MBP_WT_URL_WHATSAPP_AUTOMATION="file://$T/nao-existe.git"
[ "$(run apply)" = 1 ] && grep -q "clone de whatsapp_automation NÃO confere" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone que falha (origem inexistente): rc 1 e config intacta (o gate seguiria recusando: sem lorota)" || no "clone falho" "$(cat "$T/out")"
export MBP_WT_URL_WHATSAPP_AUTOMATION="file://$O"
reset; h0=$(sha "$CFG"); export FAKE_SSH_AUTH=1
[ "$(run apply)" = 4 ] && grep -q "CAUSA: o git do MBP não autentica" "$T/out" && grep -q "NÃO foi gravada" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone que para por autenticação (-25308, o caso real do MBP): rc 4, a causa dita, config intacta" || no "auth" "$(cat "$T/out")"
echo "== cada ponto de falha diz o que houve, com o código certo (ga-k7psquz: o que o operador lê)"
# ssh ausente: sem resposta é rc 255, nunca «ok»; check de presença que não roda (OSError, não só rc≠0): «não sei» não instala
reset; h0=$(sha "$CFG")
[ "$(GC_SSH_BIN="$T/nao-existe" run apply)" = 1 ] && grep -q "envio do helper saiu 255: FileNotFoundError" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "ssh ausente: rc 1, «saiu 255: FileNotFoundError», config intacta" || no "ssh ausente" "$(cat "$T/out")"
reset; h0=$(sha "$CFG")
[ "$(MBP_WT_CHECK="$T/nao-existe" run apply)" = 3 ] && grep -q "não respondeu (FileNotFoundError)" "$T/out" && [ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "check de presença que não roda: rc 3, nenhum ssh" || no "check ausente" "$(cat "$T/out")"
# o 1º ssh mata o instalador (SIGKILL) logo depois da linha «MBP:»: só o que saiu com flush chega ao arquivo (rc 137)
reset; export FAKE_SSH_KILL=1
[ "$(run apply)" = 137 ] && grep -q "^MBP: livre" "$T/out" && ok "morto no 1º ssh: a linha «MBP: livre» já estava no arquivo (flush)" || no "flush" "$(cat "$T/out")"
for v in torto sem-bloco; do
  reset "$v"; h0=$(sha "$CFG")
  [ "$(run plan)" = 1 ] && grep -q "^plan: " "$T/out" && [ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "plan com config «$v»: rc 1 e diz por quê" || no "plan $v" "$(cat "$T/out")"
done
[ "$("$INST" bogus > "$T/out" 2>&1; echo $?)" = 2 ] && "$INST" --help 2>&1 | grep -q "Uso: mbp-worktree-install.py plan | apply" && ok "uso: comando desconhecido = rc 2; --help traz a linha «Uso»" || no "uso" "$(cat "$T/out")"
mkdir -p "$T/solo"; cp "$INST" "$T/solo/"; reset; h0=$(sha "$CFG")
[ "$("$T/solo/mbp-worktree-install.py" apply > "$T/out" 2>&1; echo $?)" = 1 ] && grep -q "NAO INSTALEI: não consegui ler .*node-remote-git.sh (FileNotFoundError)" "$T/out" && [ ! -s "$T/ssh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "sem o helper ao lado do instalador: rc 1 e nenhum ssh" || no "helper ausente" "$(cat "$T/out")"
# stderr longo (200 «A» e depois 240 «B»): o envio mostra os 200 PRIMEIROS caracteres e o clone os 240 ÚLTIMOS; igualdade exata com o corte do ruído (linha ausente → vazio ≠ esperado → reprova)
N="$(head -c 200 /dev/zero | tr '\0' A)$(head -c 240 /dev/zero | tr '\0' B)"
reset; export FAKE_SSH_FAIL_SEND=1 FAKE_SSH_NOISE="$N"
[ "$(run apply)" = 1 ] && [ "$(sed -n 's/^envio do helper saiu 1: //p' "$T/out")" = "${N:0:200}" ] && ok "envio que falha com stderr longo: rc 1 e a mensagem leva os 200 primeiros caracteres" || no "ruído do envio" "$(cat "$T/out")"
for b in quiet:0 okline:3 noise:1; do
  reset; h0=$(sha "$CFG"); export FAKE_SSH_BOOT="${b%:*}" FAKE_SSH_NOISE="$N"
  [ "$(run apply)" = 1 ] && grep -q "clone de whatsapp_automation NÃO confere (rc ${b#*:})" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone «${b%:*}»: rc 1 (vale o rc E a linha «pull …: ok»), a mensagem diz rc ${b#*:}, config intacta" || no "clone $b" "$(cat "$T/out")"
done
[ "$(sed -n 's/^clone de whatsapp_automation NÃO confere (rc 1): //p' "$T/out")" = "${N: -240}" ] && ok "clone «noise» (a última volta): a mensagem leva os 240 ÚLTIMOS caracteres" || no "ruído do clone" "$(cat "$T/out")"
# o veredito do provider: a ÚLTIMA linha vale (ruído antes não atrapalha) e um «não» por OUTRO motivo é mostrado com o motivo (200 caracteres)
printf '#!/bin/bash\necho "aviso: ruido antes do veredito"\nexec "%s"\n' "$T/gate.sh" > "$T/gate-ruido.sh"
cat > "$T/gate-outro.sh" <<'EOF'
#!/bin/bash
printf '{"ok": false, "reason": "%s"}\n' "$(head -c 300 /dev/zero | tr '\0' R)"
EOF
chmod +x "$T/gate-ruido.sh" "$T/gate-outro.sh"
reset; r=$(MBP_WT_GATE="$T/gate-ruido.sh" run apply)
[ "$r" = 0 ] && grep -q "ok=True reason=$" "$T/out" && ok "veredito com ruído antes do JSON: vale a ÚLTIMA linha" || no "gate com ruído" "$(cat "$T/out")"
reset; r=$(MBP_WT_GATE="$T/gate-outro.sh" run apply)
[ "$r" = 0 ] && grep -q "ok=False reason=R" "$T/out" && [ "$(grep "^veredito do provider agora" "$T/out" | tr -cd R | wc -c | tr -d ' ')" = 200 ] && ok "o provider segue «não» por OUTRO motivo: rc 0 e o motivo aparece (200 caracteres)" || no "gate com outro motivo" "$(cat "$T/out")"
cat > "$T/classif.py" <<'CLEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("inst", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
for t in ("pull x: ERRO failed to get: -25308", "fatal: could not read Username for 'https://github.com': terminal prompts disabled", "git@github.com: Permission denied (publickey).", "remote: Invalid username or password. fatal: Authentication failed"):
    assert m.diagnose_git_auth(t), t
for t in ("", None, "fatal: unable to access: Could not resolve host: github.com", "fatal: repository 'file:///x' does not exist", "No space left on device", "ERRO fetch timeout"):
    assert m.diagnose_git_auth(t) == "", t
CLEOF
python3 "$T/classif.py" "$INST" && ok "o classificador de autenticação: só os textos de auth; rede, URL e disco continuam rc 1" || no "classificador"

echo "== por dentro, em processo (ga-k7psquz): check_block, patch_config, os tempos limite e o rc da gravação que falha"
mkdir -p "$T/pc"; reset
cat > "$T/inproc.py" <<'IPEOF'
import contextlib, importlib.util, io, json, os, subprocess, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("inst", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
D = sys.argv[2]; bad = []
def chk(name, got, want):  # falhou → «raised X» (nunca igual ao esperado); vazio → comparado como qualquer valor
    try: got = got() if callable(got) else got
    except Exception as e: got = "raised " + type(e).__name__
    if got != want: bad.append(name); print("FAIL %s :: got %r, want %r" % (name, got, want))
def blk(**kw):
    b = {"ssh": "u@h", "remote_home": "/h", "worktree_rigs": {"wa-worker": "whatsapp_automation"}}; b.update(kw); return b
# check_block: toda recusa é (None, None, motivo, False); o bloco são traz bloco, motivo "" e ja_igual False (sem worktree_bin/worktree_git ainda)
for n, cfg in (("sem-bloco", {"hosts": {}}), ("sem-ssh", {"hosts": {"mbp": blk(ssh="")}}), ("sem-rigs", {"hosts": {"mbp": blk(worktree_rigs={})}}), ("rig-sem-url", {"hosts": {"mbp": blk(worktree_rigs={"x": "rig-sem-url-zz"})}}), ("alheio", {"hosts": {"mbp": blk(worktree_bin="/outro")}})):
    chk("check_block " + n, lambda cfg=cfg: (lambda r: (r[0], r[1], bool(r[2]), r[3] is False))(m.check_block(cfg)), (None, None, True, True))
chk("check_block são", lambda: (lambda r: (r[0] is not None, r[2], r[3]))(m.check_block({"hosts": {"mbp": blk()}})), (True, "", False))
# patch_config: sem arquivo, sem bloco, gravação que falha, releitura que não bate (3 jeitos) e o controle que grava
pp, real = m.paths(blk()), os.replace
def wr(name, cfg): p = os.path.join(D, name); open(p, "w").write(json.dumps(cfg)); return p
def pc(name, rep):
    os.replace = rep
    try: return m.patch_config(pp, wr(name, {"hosts": {"mbp": blk()}}))
    finally: os.replace = real
def tamper(how):
    def rep(a, b):
        real(a, b); c = json.load(open(b)); k = c["hosts"]["mbp"]
        if how == "bin": k["worktree_bin"] = "/x"
        if how == "git": k["worktree_git"] = "/x"
        open(b, "w").write("{" if how == "json" else json.dumps(c))
    return rep
def boom(a, b): raise OSError("boom")
chk("patch_config sem arquivo", lambda: m.patch_config(pp, os.path.join(D, "nao-existe.json"))[0], False)
chk("patch_config sem bloco", lambda: m.patch_config(pp, wr("sb.json", {"hosts": {}}))[0], False)
chk("patch_config controle", lambda: pc("ok.json", real)[0], True)
chk("patch_config gravação falha", lambda: (lambda r: (r[0], "(OSError: boom)" in r[1]))(pc("w.json", boom)), (False, True))
for how, frag in (("bin", "(valores diferentes)"), ("git", "(valores diferentes)"), ("json", "não é um JSON válido")):
    chk("patch_config releitura " + how, lambda how=how, frag=frag: (lambda r: (r[0], "gravei, mas a releitura não bateu" in r[1], frag in r[1]))(pc("rb-" + how + ".json", tamper(how))), (False, True, True))
# cmd_apply inteiro contra o MBP falso, com `subprocess` trocado por um proxy que anota (programa, timeout, text) e delega
calls = []
class Spy:
    CompletedProcess, TimeoutExpired = subprocess.CompletedProcess, subprocess.TimeoutExpired
    def run(argv, *a, **kw): calls.append((os.path.basename(argv[0]), kw.get("timeout"), kw.get("text"))); return subprocess.run(argv, *a, **kw)
m.subprocess = Spy
with contextlib.redirect_stdout(io.StringIO()): rc = m.cmd_apply(None)
chk("cmd_apply rc", rc, 0)
chk("cmd_apply tempos limite", calls, [("check.sh", 120, True), ("ssh", 120, None), ("ssh", 120, None), ("ssh", 1500, None), ("gate.sh", 120, True)])
m.patch_config = lambda p: (False, "x")
with contextlib.redirect_stdout(io.StringIO()): rc = m.cmd_apply(None)
chk("cmd_apply com gravação que falha: rc", rc, 1)
print("DONE %d" % len(bad))
IPEOF
# vazio (sem «DONE») ou falhou (traceback) → reprova: só «DONE 0» no FIM passa
pyo=$(python3 "$T/inproc.py" "$INST" "$T/pc" 2>&1); printf '%s\n' "$pyo" | grep '^FAIL'
case "$pyo" in *"DONE 0") ok "em processo: check_block, patch_config, tempos limite e rc da gravação que falha" ;; *) no "em processo" "$pyo" ;; esac

echo "mbp-worktree-install.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
