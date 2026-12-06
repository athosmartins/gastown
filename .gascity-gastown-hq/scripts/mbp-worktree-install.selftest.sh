#!/usr/bin/env bash
# mbp-worktree-install.selftest.sh — hermético: o «MBP» é uma pasta temporária (o ssh falso roda o comando LOCAL), a origem é um bare local em file://, o veredito de presença e o do provider são scripts falsos. ga-pvnh5al.
#
# Contents
#   O que prova
#
# O QUE PROVA: o defeito (o gate do provider recusava o host por falta do helper do worktree, e o MBP nunca recebia bead) some depois do `apply`; o `apply` valida a config ANTES de tocar no MBP, só instala com o MBP LIVRE
#   («não sei» não instala), só grava a config DEPOIS de o helper estar lá com o sha256 certo e o clone feito, e repetir não regrava nada.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; INST="$HERE/mbp-worktree-install.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/mbp-wt-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$T/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
mkdir -p "$HOME" "$T/city/.gc" "$T/mbphome"
O="$T/origin.git"; git init -q --bare -b main "$O"; W="$T/seed"; git init -q -b main "$W"; echo a > "$W/a.txt"; git -C "$W" add a.txt; git -C "$W" commit -qm um; git -C "$W" remote add o "file://$O"; git -C "$W" push -q o main
# ssh falso: ignora as opções, roda o comando (último argumento) numa shell LOCAL; FAKE_SSH_FAIL_SEND / FAKE_SSH_CORRUPT estragam o envio do helper
cat > "$T/ssh" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE_SSH_LOG"
prog="${@: -1}"
[ -n "${FAKE_SSH_AUTH:-}" ] && case "$prog" in *" bootstrap "*) echo "bootstrap rig=x url=y"; echo "pull x: ERRO failed to get: -25308" >&2; exit 1;; esac
case "$prog" in *"cat >"*) [ -n "${FAKE_SSH_FAIL_SEND:-}" ] && exit 1; [ -n "${FAKE_SSH_CORRUPT:-}" ] && { cat > /dev/null; printf garbage | exec bash -c "$prog"; } ;; esac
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
mbp = {"ssh": "fake@mbp", "cap": 4, "remote_home": home, "remote_root": home + "/gt-remote/bundle", "presence_gate": True, "sleeps": True, "gui_agent": True, "worktree_rigs": {"wa-worker": "whatsapp_automation"}}
cfg = {"default_host": "hetzner", "hosts": {"hetzner": {"ssh": "h", "cap": 10, "worktree_rigs": {"dog": "gascity"}}, "mbp": mbp}}
if variant == "sem-bloco": del cfg["hosts"]["mbp"]
elif variant == "sem-rigs": del mbp["worktree_rigs"]
elif variant == "alheio": mbp["worktree_bin"] = "/outro/helper.sh"
elif variant == "sem-home": del mbp["remote_home"]
if variant == "torto":
    open(cfg_path, "w").write("{nao e json")
else:
    json.dump(cfg, open(cfg_path, "w"), indent=2)
PYEOF
}
run() { "$INST" "$@" > "$T/out" 2>&1; echo $?; }
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }
reset() { : > "$T/ssh.log"; find "$T/mbphome" -mindepth 1 -delete 2>/dev/null; unset FAKE_SSH_FAIL_SEND FAKE_SSH_CORRUPT FAKE_SSH_AUTH T_CHECK_MODE; rm -f "$CFG".bak-*; mkcfg "${1:-ok}"; }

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
for v in sem-bloco sem-rigs alheio sem-home torto; do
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

echo "== repetir é seguro"
h1=$(sha "$CFG"); nb=$(ls "$CFG".bak-* | wc -l)
[ "$(run apply)" = 0 ] && [ "$(sha "$CFG")" = "$h1" ] && [ "$(ls "$CFG".bak-* | wc -l)" = "$nb" ] && ok "2º apply: rc 0, config igual e nenhuma cópia nova" || no "repetição" "$(cat "$T/out")"

echo "== falhas no meio NÃO deixam a config gravada"
reset; h0=$(sha "$CFG"); export FAKE_SSH_FAIL_SEND=1
[ "$(run apply)" = 1 ] && [ "$(sha "$CFG")" = "$h0" ] && ok "envio do helper que falha: rc 1 e config intacta" || no "envio falho" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export FAKE_SSH_CORRUPT=1
[ "$(run apply)" = 1 ] && grep -q "NÃO confere" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "helper que chega estragado (sha256 diferente): rc 1 e config intacta" || no "helper estragado" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export MBP_WT_URL_WHATSAPP_AUTOMATION="file://$T/nao-existe.git"
[ "$(run apply)" = 1 ] && grep -q "clone de whatsapp_automation NÃO confere" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone que falha (origem inexistente): rc 1 e config intacta (o gate seguiria recusando: sem lorota)" || no "clone falho" "$(cat "$T/out")"
export MBP_WT_URL_WHATSAPP_AUTOMATION="file://$O"
reset; h0=$(sha "$CFG"); export FAKE_SSH_AUTH=1
[ "$(run apply)" = 4 ] && grep -q "CAUSA: o git do MBP não autentica" "$T/out" && grep -q "NÃO foi gravada" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone que para por autenticação (-25308, o caso real do MBP): rc 4, a causa dita, config intacta" || no "auth" "$(cat "$T/out")"
cat > "$T/classif.py" <<'CLEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("inst", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
for t in ("pull x: ERRO failed to get: -25308", "fatal: could not read Username for 'https://github.com': terminal prompts disabled", "git@github.com: Permission denied (publickey).", "remote: Invalid username or password. fatal: Authentication failed"):
    assert m.diagnose_git_auth(t), t
for t in ("", None, "fatal: unable to access: Could not resolve host: github.com", "fatal: repository 'file:///x' does not exist", "No space left on device", "ERRO fetch timeout"):
    assert m.diagnose_git_auth(t) == "", t
CLEOF
python3 "$T/classif.py" "$INST" && ok "o classificador de autenticação: só os textos de auth; rede, URL e disco continuam rc 1" || no "classificador"

echo "mbp-worktree-install.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
