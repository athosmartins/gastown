#!/usr/bin/env bash
# mbp-worktree-install-key.selftest.sh — ga-kh8d3mi: o `apply` dá ao MBP a chave de deploy SOMENTE LEITURA (a decisão do Athos, 06/12: «chave só de leitura no MBP») e só segue com ela registrada.
# Hermético: o «MBP» é uma pasta (o ssh do instalador roda o comando LOCAL), o `gh` é um script que guarda as chaves de deploy num JSON, o `ssh` do git é um script que serve o bare local. Nada de rede.
# O QUE PROVA: a chave nasce NO MBP (privada 0600 em dir 0700, nunca em argumento nenhum), o known_hosts vem do `gh api meta` (pinado), a pública é registrada com read_only=true e RELIDA, o clone nasce com
#   core.sshCommand e pushurl https; repetir não recria nada; cada falha (gh fora, host keys ruins, GitHub gravando com escrita, chave já registrada com escrita) para ANTES do clone, com a config intacta.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; INST="$HERE/mbp-worktree-install.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/mbp-key-st.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$T/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset NODE_GIT_ALLOW_FILE MBP_WT_URL_WHATSAPP_AUTOMATION GIT_SSH_COMMAND GIT_SSH
mkdir -p "$HOME" "$T/city/.gc" "$T/mbphome" "$T/gitbin"
O="$T/origin.git"; git init -q --bare -b main "$O"; W="$T/seed"; git init -q -b main "$W"; echo a > "$W/a.txt"; git -C "$W" add a.txt; git -C "$W" commit -qm um; git -C "$W" remote add o "file://$O"; git -C "$W" push -q o main
printf '%s\n' '#!/bin/bash' 'echo "$*" >> "$FAKE_SSH_LOG"' 'exec bash -c "${@: -1}"' > "$T/ssh"                                  # o ssh do INSTALADOR: roda o comando numa shell local
printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$GIT_SSH_LOG"' '[ -z "$FAKE_GIT_HOSTKEY" ] || { echo "Host key verification failed." >&2; exit 255; }' 'exec git upload-pack "$ORIGIN"' > "$T/gitbin/ssh"                          # o ssh do GIT no «MBP»: serve o bare local
cat > "$T/gh" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]; open(os.environ["FAKE_GH_LOG"], "a").write(" ".join(a) + "\n")
if a[:1] != ["api"] or os.environ.get("FAKE_GH_DOWN"): sys.stderr.write("gh: HTTP 403\n"); sys.exit(1)
store = os.environ["FAKE_GH_STORE"]; keys = json.load(open(store)) if os.path.exists(store) else []
method, fields, path, i, r = "GET", {}, None, 0, a[1:]
while i < len(r):
    if r[i] == "-X": method = r[i + 1]; i += 2
    elif r[i] in ("-f", "-F"): k, v = r[i + 1].split("=", 1); fields[k] = v; i += 2
    else: path = r[i]; i += 1
path, _, qs = path.partition("?"); qd = dict(x.split("=", 1) for x in qs.split("&") if "=" in x)   # per_page/page como o GitHub: a lista vem fatiada
if path == "meta":
    print(json.dumps({"ssh_keys": ["junk no spaces"] if os.environ.get("FAKE_GH_BADMETA") else ["ssh-ed25519 AAAAfakeed", "ecdsa-sha2-nistp256 AAAAfakeec", "ssh-rsa AAAAfakersa"]}))
elif path.endswith("/keys") and os.environ.get("FAKE_GH_NOKEYS"): sys.stderr.write("gh: HTTP 404 Not Found\n"); sys.exit(1)
elif path.endswith("/keys") and method == "GET":
    pp, pg = int(qd.get("per_page", 30)), int(qd.get("page", 1))
    if os.environ.get("FAKE_GH_PAGE2FAIL") and pg >= 2: sys.stderr.write("gh: HTTP 502\n"); sys.exit(1)
    print(json.dumps([] if os.environ.get("FAKE_GH_BLINDREAD") else keys[(pg - 1) * pp: pg * pp]))
elif path.endswith("/keys") and method == "POST":
    keys.append({"id": len(keys) + 1, "title": fields["title"], "key": fields["key"], "read_only": fields.get("read_only") == "true" and not os.environ.get("FAKE_GH_IGNORE_RO")})
    json.dump(keys, open(store, "w")); print(json.dumps(keys[-1]))
elif method == "DELETE": json.dump([k for k in keys if str(k["id"]) != path.rsplit("/", 1)[1]], open(store, "w"))
EOF
chmod +x "$T/ssh" "$T/gitbin/ssh" "$T/gh"
printf '#!/bin/bash\nprintf "presence=livre\\nidle_s=9999\\n"\n' > "$T/check.sh"
printf '#!/bin/bash\nif [ -x "%s/gt-remote/bin/node-remote-git.sh" ]; then echo "{\\"ok\\": true}"; else echo "{\\"ok\\": false, \\"reason\\": \\"sem helper\\"}"; fi\n' "$T/mbphome" > "$T/gate.sh"; chmod +x "$T/check.sh" "$T/gate.sh"
GITDIR="$(dirname "$(command -v git)")"
export GC_CITY_PATH="$T/city" GC_SSH_BIN="$T/ssh" FAKE_SSH_LOG="$T/ssh.log" GIT_SSH_LOG="$T/gitssh.log" ORIGIN="$O" MBP_WT_CHECK="$T/check.sh" MBP_WT_GATE="$T/gate.sh"
export MBP_WT_GH="$T/gh" FAKE_GH_LOG="$T/gh.log" FAKE_GH_STORE="$T/gh-store.json" MBP_WT_REMOTE_PATH="$T/gitbin:$GITDIR:/usr/bin:/bin:/usr/sbin:/sbin"
CFG="$T/city/.gc/session-ssh.json"; S="$T/mbphome/gt-remote/secrets"; KEY="$S/deploy-whatsapp_automation"; CL="$T/mbphome/gt-remote/git/whatsapp_automation/repo.git"
SLUG=athosmartins/whatsapp-automation
reset() { : > "$T/ssh.log"; : > "$T/gh.log"; : > "$T/gitssh.log"; rm -f "$T/gh-store.json" "$CFG".bak-*; find "$T/mbphome" -mindepth 1 -delete 2>/dev/null; unset FAKE_GH_DOWN FAKE_GH_BADMETA FAKE_GH_NOKEYS FAKE_GH_IGNORE_RO FAKE_GH_BLINDREAD FAKE_GH_PAGE2FAIL FAKE_GIT_HOSTKEY
  python3 -c "import json,sys; json.dump({'default_host':'hetzner','hosts':{'mbp':{'ssh':'fake@mbp','remote_home':sys.argv[2],'worktree_rigs':{'wa-worker':'whatsapp_automation'}}}}, open(sys.argv[1],'w'))" "$CFG" "$T/mbphome"; }
run() { "$INST" "$@" > "$T/out" 2>&1; echo $?; }
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
posts() { grep -c -- '-X POST' "$T/gh.log"; }
[ -n "$(sha "$0")" ] || { echo "FAIL sha: shasum não lê $0"; exit 1; }

echo "== plan: diz a chave, o known_hosts e o registro; não conecta nem grava"
reset; h0=$(sha "$CFG")
[ "$(run plan)" = 0 ] && grep -q "^1b\. no MBP: gerar .*deploy-whatsapp_automation (ed25519, 0600; dir 0700" "$T/out" && grep -q "^1c\. registrar a PÚBLICA como deploy key SOMENTE LEITURA em $SLUG" "$T/out" && grep -q "^1a\. no MBP: se já há clone de whatsapp_automation com outra url" "$T/out" && [ ! -s "$T/ssh.log" ] && [ ! -s "$T/gh.log" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "plan: 1a, 1b e 1c, nenhum ssh, nenhum gh, config intacta" || no "plan" "$(cat "$T/out")"

echo "== o caminho feliz: a chave nasce no MBP e é registrada SOMENTE LEITURA"
reset; r=$(run apply)
[ "$r" = 0 ] && ok "apply: rc 0" || no "apply" "rc $r $(cat "$T/out")"
[ "$(mode "$S")" = 700 ] && [ "$(mode "$KEY")" = 600 ] && ok "dir de segredos 0700 e chave privada 0600" || no "modos" "$(mode "$S") $(mode "$KEY")"
pubblob=$(ssh-keygen -y -f "$KEY" | cut -d' ' -f1,2)
python3 - "$T/gh-store.json" "$pubblob" <<'PYEOF' && ok "o GitHub (falso) recebeu UMA chave: a pública do MBP, read_only=true" || no "registro"
import json, sys
k = json.load(open(sys.argv[1])); assert len(k) == 1 and k[0]["key"] == sys.argv[2] and k[0]["read_only"] is True, k
PYEOF
[ "$(sed -n 2p "$KEY" | cut -c1-30)" != "" ] && ! grep -qF "$(sed -n 2p "$KEY")" "$T/gh.log" "$T/ssh.log" && ok "a privada nunca aparece nos argumentos do gh nem do ssh" || no "privada vazou"
[ "$(grep -c '^github.com ' "$S/known_hosts")" = 3 ] && grep -qx 'github.com ssh-ed25519 AAAAfakeed' "$S/known_hosts" && ok "known_hosts do MBP = as 3 host keys do gh api meta" || no "known_hosts" "$(cat "$S/known_hosts")"
case "$(git -C "$CL" config core.sshCommand)" in *"-i $KEY "*"UserKnownHostsFile=$S/known_hosts") ok "o clone nasceu com core.sshCommand (chave e known_hosts do MBP)" ;; *) no "core.sshCommand" "$(git -C "$CL" config core.sshCommand)" ;; esac
[ "$(git -C "$CL" config remote.origin.pushurl)" = "https://github.com/$SLUG.git" ] && [ "$(git -C "$CL" config remote.origin.url)" = "git@github.com:$SLUG.git" ] && ok "url de leitura ssh e pushurl https" || no "urls do clone"
git -C "$CL" rev-parse -q --verify refs/remotes/origin/main >/dev/null && grep -q -- "-i $KEY " "$T/gitssh.log" && ok "o clone buscou o origin pela chave" || no "clone pela chave"
grep -q worktree_bin "$CFG" && grep -q "somente leitura" "$T/out" && ok "a config ganhou worktree_bin e o apply disse «somente leitura»" || no "config/mensagem" "$(cat "$T/out")"

echo "== repetir não recria nada"
k1=$(sha "$KEY"); kh1=$(sha "$S/known_hosts")
[ "$(run apply)" = 0 ] && [ "$(posts)" = 1 ] && [ "$(sha "$KEY")" = "$k1" ] && [ "$(sha "$S/known_hosts")" = "$kh1" ] && grep -q "já registrada" "$T/out" && ok "2º apply: rc 0, mesma chave, mesmo known_hosts, nenhum POST novo" || no "repetição" "posts=$(posts) $(cat "$T/out")"

echo "== falhas que param ANTES do clone, com a config intacta"
reset; h0=$(sha "$CFG"); export FAKE_GH_DOWN=1
[ "$(run apply)" = 1 ] && grep -q "não consegui as host keys do GitHub" "$T/out" && [ ! -d "$CL" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "gh fora do ar: rc 1 (sem host keys não há known_hosts pinado), nada registrado, sem clone, config intacta" || no "gh fora" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export FAKE_GH_BADMETA=1
[ "$(run apply)" = 1 ] && grep -q "não consegui as host keys do GitHub" "$T/out" && [ "$(posts)" = 0 ] && [ ! -e "$S/known_hosts" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "host keys fora do formato: rc 1, nenhum known_hosts gravado, nada registrado" || no "host keys ruins" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); export FAKE_GH_NOKEYS=1
[ "$(run apply)" = 5 ] && grep -q "CHAVE NÃO REGISTRADA" "$T/out" && grep -q "^ssh-ed25519 AAAA" "$T/out" && grep -q "DESMARCADO" "$T/out" && [ ! -d "$CL" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "sem acesso às chaves de deploy (gh sem admin): rc 5, a pública e o passo a passo impressos, sem clone, config intacta" || no "sem admin" "$(cat "$T/out")"
! grep -q "PRIVATE KEY" "$T/out" && ok "o que se imprime é só a pública" || no "imprimiu a privada"
reset; h0=$(sha "$CFG"); export FAKE_GH_IGNORE_RO=1
[ "$(run apply)" = 5 ] && grep -q "COM escrita" "$T/out" && grep -q "apaguei" "$T/out" && grep -q -- '-X DELETE' "$T/gh.log" && [ "$(cat "$T/gh-store.json")" = "[]" ] && [ ! -d "$CL" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "GitHub que grava COM escrita: a chave é apagada, rc 5, sem clone, config intacta" || no "gravou com escrita" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); mkdir -p "$S"; ssh-keygen -q -t ed25519 -N '' -f "$KEY"
python3 -c "import json,sys; json.dump([{'id':7,'title':'x','key':sys.argv[1],'read_only':False}], open(sys.argv[2],'w'))" "$(ssh-keygen -y -f "$KEY" | cut -d' ' -f1,2)" "$T/gh-store.json"
[ "$(run apply)" = 5 ] && grep -q "NÃO é somente leitura" "$T/out" && [ "$(posts)" = 0 ] && ! grep -q -- '-X DELETE' "$T/gh.log" && [ ! -d "$CL" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "chave JÁ registrada com escrita: rc 5, não cria outra nem apaga a de quem pôs, sem clone" || no "já com escrita" "$(cat "$T/out")"

echo "== estado que o apply de 05/12 deixou no MBP (gate-fix 1, ga-kh8d3mi): clone VAZIO com origin https — migra, não trava para sempre"
CLD="$(dirname "$CL")"
mkclone() { mkdir -p "$CLD" && git init -q --bare "$CL" && git -C "$CL" remote add origin "$1"; }   # o clone do apply antigo: bare criado, origin posto, fetch nunca passou
reset; mkclone "https://github.com/$SLUG.git"; echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" > "$CLD/last-pull-error"
r=$(run apply)
[ "$r" = 0 ] && [ "$(git -C "$CL" config remote.origin.url)" = "git@github.com:$SLUG.git" ] && [ "$(git -C "$CL" config remote.origin.pushurl)" = "https://github.com/$SLUG.git" ] && ok "clone vazio com origin https: apply rc 0, origin vira ssh e pushurl https" || no "migração do clone vazio" "rc $r $(cat "$T/out")"
git -C "$CL" rev-parse -q --verify refs/remotes/origin/main >/dev/null && grep -q -- "-i $KEY " "$T/gitssh.log" && ok "e o clone migrado buscou o origin pela chave" || no "buscou depois de migrar"
grep -q "worktree_bin" "$CFG" && [ "$(run apply)" = 0 ] && [ "$(posts)" = 1 ] && ok "repetir o apply depois da migração: rc 0, nenhuma chave nova" || no "repetição pós-migração" "$(cat "$T/out")"

echo "== clone que JÁ TEM DADOS com outra url: recusa ANTES de gerar/registrar chave, com o remédio na mensagem"
reset; h0=$(sha "$CFG"); mkclone "https://github.com/$SLUG.git"; git -C "$CL" fetch -q "file://$O" 'refs/heads/*:refs/remotes/origin/*'
r=$(run apply)
[ "$r" = 1 ] && [ "$(posts)" = 0 ] && [ ! -e "$KEY" ] && [ "$(git -C "$CL" config remote.origin.url)" = "https://github.com/$SLUG.git" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "clone com origin/main e url https: rc 1, nenhuma chave gerada nem registrada, origin e config intactos" || no "clone com dados" "rc $r posts=$(posts) $(cat "$T/out")"
grep -q "já tem dados" "$T/out" && grep -q "apague" "$T/out" && ok "a mensagem diz que há dados e o que fazer (apagar o clone à mão e repetir)" || no "mensagem do remédio" "$(cat "$T/out")"
reset; mkclone "https://github.com/$SLUG.git"; mkdir -p "$CLD" && date +%s > "$CLD/last-pull-ok"
r=$(run apply)
[ "$r" = 1 ] && [ "$(posts)" = 0 ] && [ "$(git -C "$CL" config remote.origin.url)" = "https://github.com/$SLUG.git" ] && ok "clone sem refs mas com last-pull-ok (já buscou uma vez): recusa, não adivinha que está vazio" || no "last-pull-ok" "rc $r $(cat "$T/out")"

reset; h0=$(sha "$CFG"); mkclone "https://github.com/$SLUG.git"; mkdir -p "$CLD/wt/wa-1"
r=$(run apply)
[ "$r" = 1 ] && [ "$(posts)" = 0 ] && [ ! -e "$KEY" ] && grep -q "já tem dados" "$T/out" && ok "clone sem refs mas com wt/ (já serviu worktree): recusa, nenhuma chave" || no "wt/" "rc $r posts=$(posts) $(cat "$T/out")"
reset; h0=$(sha "$CFG"); mkdir -p "$CLD" && git init -q --bare "$CL"   # bare SEM origin: não sei o que é
r=$(run apply)
[ "$r" = 1 ] && [ "$(posts)" = 0 ] && [ ! -e "$KEY" ] && grep -q "não consegui ler o estado do clone" "$T/out" && ! grep -q "já tem dados" "$T/out" && [ "$(sha "$CFG")" = "$h0" ] && ok "clone sem origin legível: rc 1 «não consegui ler», não é lido como vazio nem como dados; nenhuma chave" || no "clone ilegível" "rc $r posts=$(posts) $(cat "$T/out")"
reset; mkdir -p "$CLD" && echo "não sou uma pasta" > "$CL"
r=$(run apply)
[ "$r" = 1 ] && [ "$(posts)" = 0 ] && [ -f "$CL" ] && grep -q "não consegui ler o estado do clone" "$T/out" && ok "repo.git que é um ARQUIVO: rc 1, intacto, nenhuma chave" || no "repo.git arquivo" "rc $r posts=$(posts) $(cat "$T/out")"

echo "== o ssh do clone recusa o host do GitHub (rotação das host keys): diagnóstico próprio, não «outra falha»"
reset; export FAKE_GIT_HOSTKEY=1
r=$(run apply)
[ "$r" = 4 ] && grep -q "known_hosts pinado" "$T/out" && grep -q "Repita o .apply." "$T/out" && ! grep -q worktree_bin "$CFG" && ok "Host key verification failed: rc 4 com o remédio (repetir o apply refaz o known_hosts), config não gravada" || no "host key" "rc $r $(cat "$T/out")"

echo "== o resto do estado de um apply anterior: chave 0644, known_hosts velho e dir 0755 — o apply conserta"
reset; mkdir -p "$S"; chmod 755 "$S"; ssh-keygen -q -t ed25519 -N '' -f "$KEY"; chmod 644 "$KEY"; echo "github.com ssh-ed25519 AAAAvelha" > "$S/known_hosts"
r=$(run apply)
[ "$r" = 0 ] && [ "$(mode "$S")" = 700 ] && [ "$(mode "$KEY")" = 600 ] && ! grep -q AAAAvelha "$S/known_hosts" && [ "$(grep -c '^github.com ' "$S/known_hosts")" = 3 ] && ok "dir 0700, chave 0600 e known_hosts refeito a partir do gh api meta" || no "estado antigo da pasta de segredos" "rc $r $(mode "$S") $(mode "$KEY") $(cat "$T/out")"

echo "== chave já registrada: a releitura e a mensagem não mentem sobre o estado (gate-fix 1, achados medium/low)"
reset; export FAKE_GH_NOKEYS=1
[ "$(run apply)" = 5 ] && grep -q "CHAVE NÃO REGISTRADA" "$T/out" && ok "gh sem acesso às chaves: segue «CHAVE NÃO REGISTRADA» (nada foi criado)" || no "headline sem acesso" "$(cat "$T/out")"
reset; h0=$(sha "$CFG"); mkdir -p "$S"; ssh-keygen -q -t ed25519 -N '' -f "$KEY"
python3 -c "import json,sys; json.dump([{'id':7,'title':'x','key':sys.argv[1],'read_only':False}], open(sys.argv[2],'w'))" "$(ssh-keygen -y -f "$KEY" | cut -d' ' -f1,2)" "$T/gh-store.json"
[ "$(run apply)" = 5 ] && ! grep -q "CHAVE NÃO REGISTRADA" "$T/out" && grep -q "ESTADO DA CHAVE" "$T/out" && ok "chave já registrada COM escrita: o aviso diz «estado da chave», não manda colar de novo uma chave que já existe" || no "headline com escrita" "$(cat "$T/out")"
reset; python3 -c "import json; json.dump([{'id': i, 'title': 'o%d' % i, 'key': 'ssh-ed25519 AAAAoutra%d' % i, 'read_only': True} for i in range(1, 131)], open('$T/gh-store.json', 'w'))"
[ "$(run apply)" = 0 ] && [ "$(posts)" = 1 ] && ok "130 chaves de deploy no repo (> 1 página): o apply registra a nossa e relê até achá-la" || no "paginação" "posts=$(posts) $(cat "$T/out")"
[ "$(run apply)" = 0 ] && [ "$(posts)" = 1 ] && grep -q "já registrada" "$T/out" && ok "…e o 2º apply a acha na 2ª página (não cria duplicata)" || no "paginação, 2º apply" "posts=$(posts) $(cat "$T/out")"

reset; export FAKE_GH_BLINDREAD=1
r=$(run apply)
[ "$r" = 5 ] && [ "$(posts)" = 1 ] && grep -q "DESCONHECIDO" "$T/out" && grep -q "ESTADO DA CHAVE" "$T/out" && ! grep -q "CHAVE NÃO REGISTRADA" "$T/out" && [ ! -d "$CL" ] && ok "POST feito mas a releitura não vê a chave: rc 5 «estado desconhecido», não manda colar de novo, sem clone" || no "releitura cega" "rc $r $(cat "$T/out")"
reset; h0=$(sha "$CFG"); python3 -c "import json; json.dump([{'id': i, 'title': 'o%d' % i, 'key': 'ssh-ed25519 AAAAoutra%d' % i, 'read_only': True} for i in range(1, 131)], open('$T/gh-store.json', 'w'))"; export FAKE_GH_PAGE2FAIL=1
r=$(run apply)
[ "$r" = 5 ] && [ "$(posts)" = 0 ] && ! grep -q -- '-X DELETE' "$T/gh.log" && grep -q "não consegui listar as chaves de deploy" "$T/out" && [ ! -d "$CL" ] && [ "$(sha "$CFG")" = "$h0" ] && ok "a 2ª página da lista falha: lista parcial não vale — nada registrado, nada apagado, sem clone" || no "página 2 falha" "rc $r posts=$(posts) $(cat "$T/out")"

echo "== URL que não é ssh (o selftest do instalador) não toca em chave nem em gh"
reset; export NODE_GIT_ALLOW_FILE=1 MBP_WT_URL_WHATSAPP_AUTOMATION="file://$O"
[ "$(run apply)" = 0 ] && [ ! -s "$T/gh.log" ] && [ ! -e "$S" ] && ok "url file://: rc 0, nenhum gh e nenhuma pasta de segredos" || no "url não-ssh" "$(cat "$T/out")"

echo "mbp-worktree-install-key.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
