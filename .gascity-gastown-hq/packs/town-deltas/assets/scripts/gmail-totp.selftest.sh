#!/usr/bin/env bash
# gmail-totp.selftest.sh (ga-5em7pzr) — hermético: um "bw serve" falso (python http.server) serve itens de fixture; nada toca o cofre de verdade, o launchd nem a rede.
#
# Contents
#   Casos · Variáveis
#
# CASOS  um item com TOTP para o e-mail → o código dele (como sempre) · DOIS itens com TOTP para o mesmo e-mail, um com URI do Google e o outro da AWS (o caso real de
#   athosmartins@gmail.com, 02/12) → vale o do Google, o stderr diz qual item foi usado e o /object/totp do item da AWS NUNCA é pedido · sem URI do Google, o nome 'Google Email'
#   desempata · dois itens com URI do Google, ou nenhum critério → erro 4 listando os nomes, sem pedir código nenhum · host parecido com o do Google (google.com.evil.example,
#   notgoogle.com) não vale como Google · URI ausente/nula/não-texto não derruba · nenhum item → 4 · cofre fora → 5 · JSON torto → 3 · success:false → 4 · o código vai SÓ no stdout.
# VARIÁVEIS  GMAIL_TOTP_UNDER_TEST (script a testar; padrão: o irmão deste arquivo, packs/town-deltas/assets/scripts/gmail-totp)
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

{ it id-g "Google Email" outro@x.test "$GU"; it id-o "Other" other@x.test '[]'; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && has "$T/err" "no vault item with a TOTP for $EM"; ok $? "nenhum item com TOTP para o e-mail → exit 4, nada no stdout"
{ it id-1 "Google Email" "$EM" "$GU"; it id-x "Outro" other@x.test '[]'; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-1 ] && [ ! -s "$T/err" ]; ok $? "um item só: o código dele no stdout e nada no stderr (comportamento de sempre)"
g "  $(printf %s "$EM" | tr a-z A-Z)  "; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-1 ]; ok $? "e-mail em caixa alta e com espaços casa o mesmo item"
# --- o caso real: AWS + Google com o mesmo usuário ---
{ it id-aws "AWS Console" "$EM" "$AU"; it id-goo "Google Email" "$EM" "$GU"; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-goo ]; ok $? "AWS + Google com o mesmo e-mail: vale o item do Google (rc=$RC, saiu '$(head -c 40 "$T/out")')"
has "$T/err" "Google Email" && has "$T/err" "id-goo" && ! has "$T/err" CODE-; ok $? "...e o stderr diz QUAL item foi usado (nome e id) sem imprimir o código"
! grep -q "id-aws" "$LOG"; ok $? "...e o /object/totp do item da AWS NUNCA é pedido (o segredo da AWS não sai do cofre)"
[ "$(cat "$T/out" | wc -l | tr -d ' ')" = 1 ] && ! has "$T/out" "gmail-totp:"; ok $? "...e o stdout tem só o código"
{ it id-goo "Google Email" "$EM" "$GU"; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ "$(cat "$T/out")" = CODE-id-goo ]; ok $? "a ordem dos itens no cofre não muda a escolha (Google primeiro ou depois)"
# --- URI do Google em outras formas ---
{ it id-a "x" "$EM" "$G2"; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-a ]; ok $? "accounts.google.com também vale como URI do Google"
{ it id-a "x" "$EM" '[{"uri":"gmail.com"}]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ "$(cat "$T/out")" = CODE-id-a ]; ok $? "URI sem esquema (gmail.com) também vale"
{ it id-a "x" "$EM" '[{"uri":"https://mail.google.com/mail"}]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ "$(cat "$T/out")" = CODE-id-a ]; ok $? "subdomínio do Google (mail.google.com) vale"
# --- host parecido NÃO vale ---
for h in 'https://google.com.evil.example/login' 'https://notgoogle.com/' 'https://evilgmail.com/' 'https://google.com@evil.example/'; do
  { it id-a "x" "$EM" "[{\"uri\":\"$h\"}]"; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
  g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && ! grep -q "/object/totp/" "$LOG"; ok $? "host parecido ($h) NÃO conta como Google: ambíguo → exit 4, nenhum código pedido"
done
# --- empate ---
{ it id-a "Conta A" "$EM" "$GU"; it id-b "Conta B" "$EM" "$G2"; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && has "$T/err" "2 items carry a TOTP" && has "$T/err" "Conta A" && has "$T/err" "Conta B" && ! grep -q "/object/totp/" "$LOG"; ok $? "dois itens com URI do Google → exit 4 listando os dois nomes e sem pedir código (nunca chuta)"
{ it id-a "AWS Console" "$EM" "$AU"; it id-b "Banco" "$EM" '[{"uri":"https://banco.example/"}]'; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && ! grep -q "/object/totp/" "$LOG"; ok $? "dois itens sem nada de Google → exit 4 (ambíguo como antes)"
# --- o nome 'Google Email' só desempata quando a URI não decide ---
{ it id-n "Google Email" "$EM" '[]'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 0 ] && [ "$(cat "$T/out")" = CODE-id-n ] && has "$T/err" "Google Email"; ok $? "sem URI do Google, o nome 'Google Email' desempata (e o stderr diz)"
{ it id-n "Google Email" "$EM" '[]'; it id-m "google email" "$EM" '[]'; } | fixture
g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ]; ok $? "dois itens com o nome 'Google Email' → exit 4"
{ it id-g "Conta" "$EM" "$GU"; it id-n "Google Email" "$EM" '[]'; } | fixture
g "$EM"; [ "$(cat "$T/out")" = CODE-id-g ]; ok $? "a URI do Google vale mais que o nome (decide antes dele)"
# --- URI torta não derruba ---
{ jq -n --arg e "$EM" '{id:"id-1",name:"A",login:{username:$e,totp:"s",uris:[null,{"uri":null},{"uri":5},{},"x"]}}'; it id-aws "AWS Console" "$EM" "$AU"; } | fixture
g "$EM"; [ $RC = 4 ] && has "$T/err" "2 items carry a TOTP"; ok $? "URI nula/não-texto/ausente não derruba: sem Google no item, vira ambíguo (exit 4, sem traceback)"
{ jq -n --arg e "$EM" '{id:"id-1",name:"A",login:{username:$e,totp:"s"}}'; it id-goo "Google Email" "$EM" "$GU"; } | fixture
g "$EM"; [ "$(cat "$T/out")" = CODE-id-goo ]; ok $? "item sem a chave 'uris' (o bw omite) não derruba e perde para o item com URI do Google"
# --- falhas do cofre: nunca viram código nem 'sem ambiguidade' ---
{ it id-1 "Google Email" "$EM" "$GU"; } | fixture; echo badjson > "$FIX.mode"; g "$EM"; [ $RC = 3 ] && [ ! -s "$T/out" ]; ok $? "JSON torto do bw serve → exit 3, nada no stdout (rc=$RC)"
echo fail > "$FIX.mode"; g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ] && has "$T/err" "vault locked"; ok $? "success:false do bw serve → exit 4 com a mensagem dele (rc=$RC)"
echo totpfail > "$FIX.mode"; g "$EM"; [ $RC = 4 ] && [ ! -s "$T/out" ]; ok $? "o item é achado mas o /object/totp falha → exit 4, nada no stdout (rc=$RC)"
rm -f "$FIX.mode"; kill "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null; SRV=""
g "$EM"; [ $RC = 5 ] && [ ! -s "$T/out" ]; ok $? "cofre (bw serve) fora → exit 5, nada no stdout (rc=$RC)"
g; [ $RC = 2 ] && has "$T/err" usage; ok $? "sem argumento → exit 2 (uso)"
echo "== $((n-fails))/$n ok =="
[ -z "${GMAIL_TOTP_MUTANT:-}" ] || echo "RESULT $fails/$n"
[ "$n" -gt 0 ] && [ "$fails" = 0 ]
