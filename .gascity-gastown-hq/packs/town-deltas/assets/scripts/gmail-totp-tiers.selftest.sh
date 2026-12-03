#!/usr/bin/env bash
# gmail-totp-tiers.selftest.sh (ga-5em7pzr) — casos que o gmail-totp.selftest.sh (travado pelo repro-lock) não cobre: o empate NÃO cai para o critério seguinte, a mensagem de
# ambiguidade não diz "using", e a URI do Google com porta ou usuário embutido (host de verdade) ainda vale. Mesmo harness (bw serve falso em python), outro arquivo.
#
# Contents
#   Casos · Variáveis
#
# CASOS  lista de itens ilegível não vira "nenhum item"; item sem id recusa com motivo · dois itens com URI do Google, um deles chamado 'Google Email' → exit 4 (o empate do 1º critério para a busca; não escolhe pelo nome) · a recusa por ambiguidade não afirma
#   que usou um item ("using") e não pede código · URI do Google com porta (https://accounts.google.com:443/) e com usuário embutido (https://me@mail.google.com/) vale.
# VARIÁVEIS  GMAIL_TOTP_UNDER_TEST (script a testar; padrão: o irmão deste arquivo)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
G="${GMAIL_TOTP_UNDER_TEST:-$HERE/gmail-totp}"
# vazio ou falhou → FATAL, nada é apagado: um T vazio vira o cwd de quem rodou no `cd ""` (bash 3.2) e o cleanup apagaria esse diretório
T=$(mktemp -d /tmp/gtp.XXXXXX) && [ -n "$T" ] || { echo "FATAL: sem scratch" >&2; exit 2; }
T=$(cd "$T" && pwd -P) || exit 2
case "$T" in /tmp/gtp.*|/private/tmp/gtp.*) ;; *) echo "FATAL: scratch inutilizavel: $T" >&2; exit 2 ;; esac
SRV=""
cleanup() { [ -z "$SRV" ] || kill "$SRV" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null; }
trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
n=0; fails=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
mkdir -p "$T/home"
cat > "$T/srv.py" <<'PYEOF'
import http.server, json, os, sys
fx = os.environ["FIXTURE"]; log = os.environ["REQLOG"]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        open(log, "a").write(self.path + "\n")
        mode = open(fx + ".mode").read().strip() if os.path.exists(fx + ".mode") else "ok"
        if self.path == "/list/object/items":
            if mode == "badjson": body = b"{ isto nao e json"
            elif mode == "fail": body = json.dumps({"success": False, "message": "vault locked"}).encode()
            else: body = json.dumps({"success": True, "data": {"data": json.load(open(fx))}}).encode()
        elif self.path.startswith("/object/totp/"):
            iid = self.path.rsplit("/", 1)[1]
            if mode == "totpfail": body = json.dumps({"success": False, "message": "no totp"}).encode()
            else: body = json.dumps({"success": True, "data": {"data": "CODE-" + iid}}).encode()
        else:
            self.send_response(404); self.end_headers(); return
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(os.environ["PORTFILE"], "w").write(str(s.server_address[1]))
s.serve_forever()
PYEOF
FIX="$T/items.json"; LOG="$T/req.log"; : > "$LOG"
FIXTURE="$FIX" REQLOG="$LOG" PORTFILE="$T/port" python3 -I "$T/srv.py" >/dev/null 2>&1 & SRV=$!
for i in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done; PORT=$(cat "$T/port" 2>/dev/null)
# vazio (o falso não subiu) ou ilegível → FATAL antes de qualquer chamada: com BW_SERVE_PORT vazio o gmail-totp usa a porta 18587, a do cofre DE VERDADE
case "$PORT" in ""|*[!0-9]*) echo "FATAL: o bw serve falso não subiu; nada foi testado" >&2; exit 2 ;; esac
ok 0 "harness: o bw serve falso subiu numa porta livre"
it() { jq -n --arg id "$1" --arg name "$2" --arg u "$3" --argjson uris "$4" '{id:$id,name:$name,login:{username:$u,totp:"seed",uris:$uris}}'; }
fixture() { jq -s '.' > "$FIX"; rm -f "$FIX.mode"; : > "$LOG"; }
g() { env HOME="$T/home" BW_SERVE_PORT="$PORT" bash "$G" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }
EM=athosmartins@gmail.com; GU='[{"uri":"http://www.gmail.com"}]'; AU='[{"uri":"https://signin.aws.amazon.com/"},{"uri":"https://signin.aws.amazon.com/signup?request_type=register"}]'
G2='[{"uri":"https://accounts.google.com/signin/v2/challenge/pwd"}]'

{ it id-a "Google Email" "$EM" "$GU"; it id-b "Outra conta" "$EM" "$G2"; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && ! grep -q "/object/totp/" "$LOG"; ok $? "dois itens com URI do Google, um chamado 'Google Email': exit 4 (o empate não cai para o nome; rc=$RC, saiu '$(head -c 30 "$T/out")')"
! has "$T/err" "using"; ok $? "...e a recusa por ambiguidade não diz que usou um item"
{ it id-a "x" "$EM" '[{"uri":"https://accounts.google.com:443/signin"}]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-a ]; ok $? "URI do Google com porta (accounts.google.com:443) vale (rc=$RC)"
{ it id-a "x" "$EM" '[{"uri":"https://me@mail.google.com/"}]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-a ]; ok $? "URI do Google com usuário embutido (me@mail.google.com) vale (rc=$RC)"
{ it id-a "x" "$EM" '[{"uri":"https://evil.example:443/accounts.google.com"}]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ]; ok $? "google.com só no CAMINHO da URI (host de outro site) não vale (rc=$RC)"
for shape in null '{"a":1}'; do
  echo "$shape" > "$FIX"; : > "$LOG"
  g "$EM"; [ $RC = 3 ] && [ ! -s "$T/out" ] && has "$T/err" "unexpected response" && ! has "$T/err" "no vault item"; ok $? "lista de itens ilegível ($shape) → exit 3, não vira 'nenhum item' (rc=$RC)"
done
echo '[]' > "$FIX"; g "$EM"; [ $RC = 4 ] && has "$T/err" "no vault item"; ok $? "lista vazia → exit 4, 'nenhum item' (rc=$RC)"
jq -n --arg e "$EM" '[{name:"A",login:{username:$e,totp:"s"}}]' > "$FIX"; : > "$LOG"
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && has "$T/err" "has no id" && ! grep -q "/object/totp/" "$LOG"; ok $? "item sem id → exit 4 dizendo por quê, sem pedir código (rc=$RC)"
echo "== $((n-fails))/$n ok =="
[ -z "${GMAIL_TOTP_MUTANT:-}" ] || echo "RESULT $fails/$n"
[ "$n" -gt 0 ] && [ "$fails" = 0 ]
