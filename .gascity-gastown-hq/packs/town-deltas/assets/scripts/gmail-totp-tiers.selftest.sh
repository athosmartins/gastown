#!/usr/bin/env bash
# gmail-totp-tiers.selftest.sh (ga-5em7pzr) — casos que o gmail-totp.selftest.sh (travado pelo repro-lock) não cobre: o empate NÃO cai para o critério seguinte, a mensagem de
# ambiguidade não diz "using", e a URI do Google com porta ou usuário embutido (host de verdade) ainda vale. Mesmo harness (bw serve falso em python), outro arquivo.
#
# Contents
#   Casos · Variáveis
#
# CASOS  dois itens com URI do Google, um deles chamado 'Google Email' → exit 4 (o empate do 1º critério para a busca; não escolhe pelo nome) · a recusa por ambiguidade não afirma
#   que usou um item ("using") e não pede código · URI do Google com porta (https://accounts.google.com:443/) e com usuário embutido (https://me@mail.google.com/) vale.
# VARIÁVEIS  GMAIL_TOTP_UNDER_TEST (script a testar; padrão: o irmão deste arquivo)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
G="${GMAIL_TOTP_UNDER_TEST:-$HERE/gmail-totp}"
T=$(cd "$(mktemp -d /tmp/gtp.XXXXXX)" && pwd -P); SRV=""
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
[ -n "$PORT" ]; ok $? "harness: o bw serve falso subiu numa porta livre"
it() { jq -n --arg id "$1" --arg name "$2" --arg u "$3" --argjson uris "$4" '{id:$id,name:$name,login:{username:$u,totp:"seed",uris:$uris}}'; }
fixture() { jq -s '.' > "$FIX"; rm -f "$FIX.mode"; : > "$LOG"; }
g() { env HOME="$T/home" BW_SERVE_PORT="${PORT_OVERRIDE:-$PORT}" bash "$G" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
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
echo "== $((n-fails))/$n ok =="
[ -z "${GMAIL_TOTP_MUTANT:-}" ] || echo "RESULT $fails/$n"
[ "$n" -gt 0 ] && [ "$fails" = 0 ]
