#!/usr/bin/env bash
# Selftest do fseventsd-footprint-guard.py (ga-ind9svg): casos de borda + bancada de mutantes. O replay do incidente de 08/12 mora em
# fseventsd-footprint-guard.repro.selftest.sh (travado pelo repro-lock). Tudo por fixture: nada de ps/top/notify reais. --no-mutants pula a bancada.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${FSG_UNDER_TEST:-$SELF_DIR/fseventsd-footprint-guard.py}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (obtido: $2, esperado: $3)"; fi; }
has() { if grep -q -- "$3" <<<"$2"; then ok "$1"; else bad "$1 (sem '$3' em: $(tail -2 <<<"$2"))"; fi; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
NOW=1790000000
FSD=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/FSEvents.framework/Versions/A/Support/fseventsd
cat > "$TMP/notify" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$FSG_CALLS"
printf 'FP=%s SE=%s\n' "${NOTIFY_FORCE_PUSH:-}" "${NOTIFY_STRICT_EXIT:-}" >> "$FSG_CALLS.env"
exit "${STUB_RC:-0}"
EOF
chmod +x "$TMP/notify"

# setmem <caso> <mem> [<cmprs>]: só o top.txt (o state do caso fica); fx <caso> <mem> [<cmprs> [<rss_kb>]]: caso novo, fseventsd = pid 101
setmem() { printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n1      7M     0B\n101    %s     %s\n' "$2" "${3:-0B}" > "$TMP/$1/top.txt"; }
fx() {
  mkdir -p "$TMP/$1"; rm -rf "$TMP/$1/state" "$TMP/$1/log" "$TMP/$1/calls" "$TMP/$1/calls.env" "$TMP/$1/lock"
  printf '1 0 7000 /sbin/launchd /sbin/launchd\n101 1 %s /System/Library/ %s\n' "${4:-2000}" "$FSD" > "$TMP/$1/ps.txt"; setmem "$1" "$2" "${3:-0B}"
}
# g <caso> [VAR=val ...]: uma rodada; o relógio é NOW + $T; GX troca o script; o guarda tem de sair 0 sempre
g() {
  local d="$TMP/$1" rc; shift
  env -u NOTIFY_FORCE_PUSH -u NOTIFY_STRICT_EXIT FSG_PS_FIXTURE="$d/ps.txt" FSG_TOP_FIXTURE="$d/top.txt" FSG_NOTIFY="$TMP/notify" FSG_CALLS="$d/calls" FSG_STATE="$d/state" FSG_LOG="$d/log" \
    FSG_LOCK="$d/lock" FSG_NOW_EPOCH=$((NOW + ${T:-0})) "$@" python3 "${GX:-$GUARD}" >"$d/out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] || bad "$d: o guarda saiu $rc, devia sair sempre 0: $(tail -2 "$d/out")"
}
calls() { local n; n=$(grep -c . "$TMP/$1/calls" 2>/dev/null); echo "${n:-0}"; }
logg() { cat "$TMP/$1/log" 2>/dev/null; }

echo "── limite: >= alarma; o comprimido já está dentro da pegada; RSS grande com pegada pequena não é alarme ──"
fx lim-eq 4096M;           g lim-eq; eq "pegada == limite (4096 MB) alarma" "$(calls lim-eq)" 1
has "o alarme sai pelo notify -t fseventsd -p 4" "$(cat "$TMP/lim-eq/calls")" "^-t fseventsd -p 4 "
has "…com NOTIFY_FORCE_PUSH=1 e NOTIFY_STRICT_EXIT=1 (sem eles o notify manda p4 para o digest mudo e sai 0)" "$(cat "$TMP/lim-eq/calls.env")" "^FP=1 SE=1$"
has "…e pede a PRÓXIMA janela 00-06 (o notify segura o push da noite até as 07:00)" "$(cat "$TMP/lim-eq/calls")" "próxima janela 00-06"
fx lim-lo 4095M 100M;      g lim-lo; eq "pegada 4095 MB (100 MB comprimidos dentro dela, nunca somados) não alarma" "$(calls lim-lo)" 0
has "o log OK traz os MB lidos" "$(logg lim-lo)" "OK pid=101 pegada=4095MB comprimido=100MB limite=4096MB"
fx rss-big 100M 0B 9000000; g rss-big; eq "RSS do ps de 8,6 GB com pegada de 100 MB não alarma" "$(calls rss-big)" 0

echo "── dedupe: 1 alarme por cooldown (6 h); entrega que falha não grava o estado ──"
fx dd 8G 4G; g dd; g dd; T=21599 g dd; eq "3 rodadas dentro do cooldown = 1 alarme" "$(calls dd)" 1
T=21600 g dd; eq "no fim do cooldown alarma de novo" "$(calls dd)" 2
fx nf 8G 4G; STUB_RC=1 g nf
has "notify rc 1: o log diz NOTIFY NOT PUSHED" "$(logg nf)" "NOTIFY NOT PUSHED rc=1"
eq "notify rc 1: o alarme NÃO fica gravado como enviado" "$(grep -c alert_ts "$TMP/nf/state")" 0
T=600 g nf; T=1200 g nf; eq "a rodada seguinte entrega (2 tentativas no total) e a outra já cala" "$(calls nf)" 2

echo "── entrega: com o strict exit só rc 0/10/11 do notify são entregue; 12 digest, 13 autodispatch, 14 dropado e o resto NÃO gravam o alarme ──"
for r in 0 10 11; do
  fx "dl-$r" 8G 4G; STUB_RC=$r g "dl-$r"; T=600 STUB_RC=$r g "dl-$r"
  eq "notify rc $r = entregue: a rodada seguinte cala (1 chamada)" "$(calls dl-$r)" 1
done
for r in 12 13 14 1 124; do
  fx "nd-$r" 8G 4G; STUB_RC=$r g "nd-$r"
  has "notify rc $r: o log diz NOTIFY NOT PUSHED" "$(logg nd-$r)" "NOTIFY NOT PUSHED rc=$r"
  eq "notify rc $r: o alarme NÃO fica gravado como enviado" "$(grep -c alert_ts "$TMP/nd-$r/state")" 0
  T=600 g "nd-$r"; eq "notify rc $r: a rodada seguinte tenta de novo (2 chamadas)" "$(calls nd-$r)" 2
done
fx fu 8G 4G; echo '{"alert_ts": 1790999999}' > "$TMP/fu/state"; g fu
eq "alert_ts do FUTURO (relógio voltou, state editado) não cala o alarme" "$(calls fu)" 1

echo "── recuperação: abaixo de 80% do limite apaga o alarme; de 80% a 100% segue calado ──"
fx rc 8G 4G; g rc; setmem rc 3900M; T=60 g rc; setmem rc 4200M; T=120 g rc
eq "3900 MB (>= 80% do limite) não apaga: 4200 MB logo depois segue calado" "$(calls rc)" 1
setmem rc 100M; T=180 g rc; setmem rc 4200M; T=240 g rc
eq "100 MB apaga: voltar a 4200 MB alarma na hora" "$(calls rc)" 2

echo "── UNKNOWN: leitura que falhou não é OK nem alarme e não apaga o alarme anterior ──"
for k in top-missing no-fsevents pid-not-in-top ps-empty; do fx "u-$k" 100M; echo '{"alert_ts": 1789999000}' > "$TMP/u-$k/state"; done
rm -f "$TMP/u-top-missing/top.txt"
printf '1 0 7000 /sbin/launchd /sbin/launchd\n' > "$TMP/u-no-fsevents/ps.txt"
printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n1      7M     0B\n' > "$TMP/u-pid-not-in-top/top.txt"
: > "$TMP/u-ps-empty/ps.txt"
for k in top-missing no-fsevents pid-not-in-top ps-empty; do
  g "u-$k"; eq "$k: sem alarme" "$(calls u-$k)" 0
  has "$k: o log diz UNKNOWN" "$(logg u-$k)" " UNKNOWN "
  has "$k: o alarme anterior segue no state" "$(cat "$TMP/u-$k/state")" '"alert_ts": 1789999000'
done

echo "── cego: BLIND_RUNS rodadas UNKNOWN seguidas alarmam 1 vez por cooldown; leitura boa zera a conta ──"
fx bl 100M; rm -f "$TMP/bl/top.txt"; g bl FSG_BLIND_RUNS=3; g bl FSG_BLIND_RUNS=3
eq "2 rodadas cegas: ainda sem alarme" "$(calls bl)" 0
g bl FSG_BLIND_RUNS=3; g bl FSG_BLIND_RUNS=3; eq "3ª rodada cega: 1 alarme (a 4ª, dentro do cooldown, cala)" "$(calls bl)" 1
has "o alarme diz que a pegada NÃO está sendo vigiada" "$(cat "$TMP/bl/calls")" "NÃO está sendo vigiada"
fx bl2 100M; rm -f "$TMP/bl2/top.txt"; g bl2 FSG_BLIND_RUNS=3; g bl2 FSG_BLIND_RUNS=3; setmem bl2 100M; g bl2 FSG_BLIND_RUNS=3
rm -f "$TMP/bl2/top.txt"; g bl2 FSG_BLIND_RUNS=3; g bl2 FSG_BLIND_RUNS=3; eq "2 cegas + 1 boa + 2 cegas: a leitura boa zerou a conta" "$(calls bl2)" 0

fx bn 100M; rm -f "$TMP/bn/top.txt"; STUB_RC=12 g bn FSG_BLIND_RUNS=2; STUB_RC=12 g bn FSG_BLIND_RUNS=2
eq "guarda cego com notify rc 12 (digest): o aviso NÃO fica gravado como enviado" "$(grep -c blind_ts "$TMP/bn/state")" 0
has "…e o aviso do guarda cego também sai com o push forçado" "$(cat "$TMP/bn/calls.env")" "^FP=1 SE=1$"
fx bc 100M; rm -f "$TMP/bc/top.txt"; g bc FSG_BLIND_RUNS=2; g bc FSG_BLIND_RUNS=2; setmem bc 100M; T=60 g bc
eq "leitura boa apaga o blind_ts do episódio cego anterior" "$(grep -c blind_ts "$TMP/bc/state")" 0
rm -f "$TMP/bc/top.txt"; T=7200 g bc FSG_BLIND_RUNS=2; T=7200 g bc FSG_BLIND_RUNS=2
eq "2º episódio cego (dentro do cooldown do 1º) alarma de novo" "$(calls bc)" 2

# state que não grava (08/12: swap enchendo o volume → ENOSPC, e o load 199 deixa o top lento → UNKNOWN: as duas falhas andam juntas): a conta de rodadas cegas não sobrevive à rodada
# (read_state devolve {} e unknown_runs seria "1" para sempre), então o guarda cego nunca chegaria a BLIND_RUNS e ficaria calado. Não gravou = não sabe contar = alarma já; repetir é o lado seguro.
fx bw 100M; rm -f "$TMP/bw/top.txt"; g bw FSG_BLIND_RUNS=3 FSG_STATE=/dev/null/state
eq "UNKNOWN com o state que não grava (BLIND_RUNS=3, 1ª rodada): o aviso de guarda cego sai já" "$(calls bw)" 1
has "…o log diz que o state NÃO gravou" "$(logg bw)" "WARN state NÃO gravado"
has "…e o aviso diz que a pegada NÃO está sendo vigiada" "$(cat "$TMP/bw/calls")" "NÃO está sendo vigiada"
has "…e que o state não grava (a conta de rodadas não vale)" "$(cat "$TMP/bw/calls")" "não consegue gravar o state"
has "…com o push forçado" "$(cat "$TMP/bw/calls.env")" "^FP=1 SE=1$"
T=600 g bw FSG_BLIND_RUNS=3 FSG_STATE=/dev/null/state; T=1200 g bw FSG_BLIND_RUNS=3 FSG_STATE=/dev/null/state
eq "…e repete a cada rodada enquanto o state não grava (3 rodadas = 3 avisos: sem marca gravada o cooldown não existe)" "$(calls bw)" 3
fx bwo 100M; rm -f "$TMP/bwo/top.txt"; g bwo FSG_BLIND_RUNS=3
eq "controle: o mesmo UNKNOWN com o state gravável (1ª de 3 rodadas) segue sem aviso" "$(calls bwo)" 0
fx bwk 100M; rm -f "$TMP/bwk/top.txt"; STUB_RC=12 g bwk FSG_BLIND_RUNS=3 FSG_STATE=/dev/null/state; T=600 STUB_RC=12 g bwk FSG_BLIND_RUNS=3 FSG_STATE=/dev/null/state
eq "state que não grava + notify rc 12 (digest): tenta a cada rodada (2 chamadas), nunca dá por entregue" "$(calls bwk)" 2

echo "── guarda morto não é guarda calado: crash e lock velho que não solta contam como rodada cega ──"
# plant <fonte> <destino> <trecho único> <troca>: copia a fonte trocando o trecho (falha se o trecho não existe ou repete)
plant() {
  python3 -I -c 'import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
sys.exit(0 if s.count(old) == 1 and open(dst, "w").write(s.replace(old, new)) else 1)' "$1" "$2" "$3" "$4"
}
mkdir -p "$TMP/cc"; cp "$(dirname "$GUARD")/ram_owner_lib.py" "$TMP/cc/"
plant "$GUARD" "$TMP/cc/guard.py" '    now, st = clock(), read_state()' '    now, st = clock(), read_state(); raise RuntimeError("boom")' || bad "âncora do crash não existe no guarda"
fx cc 100M; GX="$TMP/cc/guard.py" g cc FSG_BLIND_RUNS=2; eq "1 crash: ainda sem alarme" "$(calls cc)" 0
GX="$TMP/cc/guard.py" g cc FSG_BLIND_RUNS=2; eq "2 crashes seguidos (FSG_BLIND_RUNS=2): 1 alarme de guarda cego" "$(calls cc)" 1
has "…o log diz CRASH" "$(logg cc)" " CRASH RuntimeError: boom"
has "…e o alarme diz que a pegada NÃO está sendo vigiada" "$(cat "$TMP/cc/calls")" "crash RuntimeError"
fx lb 100M; mkdir "$TMP/lb/lock"; : > "$TMP/lb/lock/preso"; python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$TMP/lb/lock"
g lb FSG_BLIND_RUNS=2; eq "lock velho que não solta (rmdir falha): 1ª rodada sem alarme" "$(calls lb)" 0
has "…o log diz que o lock não solta" "$(logg lb)" "WARN lock .* velho e não solta"
g lb FSG_BLIND_RUNS=2; eq "…2ª rodada: 1 alarme de guarda cego (não fica morto calado)" "$(calls lb)" 1
has "…que cita o lock" "$(cat "$TMP/lb/calls")" "não solta"

echo "── lock que some entre o mkdir que falhou e o stat (a outra rodada soltou): tenta o mkdir de novo, não é lock velho que não solta ──"
# o stat é trocado por um que apaga o lock e levanta FileNotFoundError (a corrida real); take_lock tem de devolver True (lock meu), não None
mkdir -p "$TMP/lv"; rm -rf "$TMP/lv/lock"; mkdir "$TMP/lv/lock"
LV=$(FSG_LOCK="$TMP/lv/lock" FSG_LOG="$TMP/lv/log" python3 -I -c 'import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
real = os.stat
def racing(path, *a, **k):
    if os.fspath(path) == g.LOCK:
        os.rmdir(g.LOCK)
    return real(path, *a, **k)
os.stat = racing
print(g.take_lock())' "$GUARD" 2>&1)
eq "lock que sumiu entre o mkdir e o stat: take_lock devolve True (pegou o lock) e não None" "$LV" "True"
fx lv2 8G 4G; g lv2; eq "controle: a rodada normal sem corrida alarma" "$(calls lv2)" 1

echo "── quem é o fseventsd: 1º token do ps; vários = o pior; faltar no top com outro já acima do limite ainda alarma ──"
fx dc 100M
printf '1 0 7000 /sbin/launchd /sbin/launchd\n101 1 2000 /System/Library/ %s\n201 100 900 /usr/bin/grep grep fseventsd /var/log/system.log\n202 100 900 /usr/bin/tail tail -f /var/log/fseventsd.log\n' "$FSD" > "$TMP/dc/ps.txt"
printf 'Processes: 4 total\n\nPID    MEM    CMPRS\n101    100M   0B\n201    9G     0B\n202    9G     0B\n' > "$TMP/dc/top.txt"
g dc; eq "grep/tail que só citam o nome (9 GB cada) não são o fseventsd" "$(calls dc)" 0
fx mu 100M; printf '1 0 7000 /sbin/launchd /sbin/launchd\n101 1 2000 /System/Library/ %s\n102 1 2000 /System/Library/ %s\n' "$FSD" "$FSD" > "$TMP/mu/ps.txt"
printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n101    100M   0B\n102    5G     1G\n' > "$TMP/mu/top.txt"
g mu; eq "2 fseventsd (100 MB e 5 GB): vale o pior" "$(calls mu)" 1
has "o alarme cita o pid do pior" "$(cat "$TMP/mu/calls")" "pid 102"
printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n101    100M   0B\n' > "$TMP/mu/top.txt"; rm -f "$TMP/mu/state" "$TMP/mu/calls"; g mu
eq "o 2º fseventsd sem linha no top: não dá para dizer OK" "$(calls mu)" 0
has "…e o log diz UNKNOWN" "$(logg mu)" " UNKNOWN pid \[102\] fora do top"
printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n101    5G     0B\n' > "$TMP/mu/top.txt"; g mu
eq "…mas com o 1º já acima do limite alarma mesmo assim" "$(calls mu)" 1

echo "── ambiente torto nunca desliga o alarme ──"
for v in abc 0 1234567890; do fx "ev-$v" 4200M; g "ev-$v" FSG_LIMIT_MB=$v; eq "FSG_LIMIT_MB=$v → padrão 4096: 4200 MB alarma" "$(calls ev-$v)" 1; done
has "…e o log avisa WARN" "$(logg ev-abc)" "WARN FSG_LIMIT_MB='abc'"
fx ev-8000 4200M; g ev-8000 FSG_LIMIT_MB=8000; eq "FSG_LIMIT_MB=8000 vale: 4200 MB não alarma" "$(calls ev-8000)" 0

echo "── lock: rodada em andamento pula; lock velho de rodada morta é largado ──"
fx lk 8G 4G; mkdir "$TMP/lk/lock"; g lk; eq "lock fresco: pula, sem alarme" "$(calls lk)" 0
has "…e o log diz SKIP" "$(logg lk)" " SKIP "
python3 -c 'import os,sys; os.utime(sys.argv[1], (1, 1))' "$TMP/lk/lock"; g lk
eq "lock de 1970: roda e alarma" "$(calls lk)" 1
[ ! -d "$TMP/lk/lock" ] && ok "o lock é solto no fim da rodada" || bad "o lock ficou depois da rodada"

echo "── state torto, que é um diretório ou em pasta ausente = vazio (alarma de novo); erro ao medir = UNKNOWN, nunca OK ──"
fx sc 8G 4G; echo '{{{' > "$TMP/sc/state"; g sc; eq "state ilegível: alarma" "$(calls sc)" 1
has "…com WARN no log" "$(logg sc)" "WARN state ilegível"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$TMP/sc/state" && ok "…e o state é regravado como JSON válido" || bad "state continua torto"
fx sd 8G 4G; mkdir "$TMP/sd/state"; g sd; eq "state que é um diretório (IsADirectoryError): tratado como vazio, alarma" "$(calls sd)" 1
has "…com WARN de leitura" "$(logg sd)" "WARN state ilegível (IsADirectoryError)"
has "…e WARN de que não gravou" "$(logg sd)" "WARN state NÃO gravado"
fx ne 8G 4G; g ne FSG_STATE="$TMP/nonexistent-dir/state"; eq "pasta do state ausente (nonexistent-dir): alarma" "$(calls ne)" 1
[ -f "$TMP/nonexistent-dir/state" ] && ok "…e cria a pasta e grava o state" || bad "o state não foi gravado na pasta nova"
mkdir -p "$TMP/cr"; cp "$GUARD" "$TMP/cr/guard.py"
printf 'def ps_snapshot(f=None):\n    raise RuntimeError("boom")\ndef top_mem_snapshot(f=None):\n    return None, 0\n' > "$TMP/cr/ram_owner_lib.py"
fx cr 8G 4G; GX="$TMP/cr/guard.py" g cr; eq "a leitura estoura: sem alarme" "$(calls cr)" 0
has "…e o log diz UNKNOWN erro ao medir (RuntimeError)" "$(logg cr)" " UNKNOWN erro ao medir (RuntimeError: boom)"

echo "── bordas que os mutantes do lastro (ga-o1239um) mostraram sem teste: cada número do guarda é preso pelo valor, no degrau exato ──"
# EQUIVALENT 8e2d058515 94f7521090: judge `max(got) if got else (0, 0, 0)` -> `(1, 0, 0)` / `(0, 1, 0)`: o 1º e o 2º zero são KB e só entram em `// 1024`, e 1 KB é 0 MB do mesmo jeito; o fallback só vale com `got` vazio, onde o veredito é UNKNOWN e `info` nem é lido por run() (o 3º zero, o pid, tem caso próprio: "UNKNOWN 0 0 0" acima)
# EQUIVALENT 6d4cca3356: `sys.path.insert(0, <pasta do script>)` -> `insert(1, ...)`: rodando como script o sys.path[0] já é a pasta do script, então a pasta entra na busca de qualquer jeito e ram_owner_lib vem do mesmo lugar
# CLEAR_PCT = 80: 3277 MB é 80,0005% de 4096 (não apaga), 3276 MB é 79,98% (apaga); com 81 o degrau de cima apagaria
fx rb 8G 4G; g rb; setmem rb 3277M; T=60 g rb; setmem rb 4200M; T=120 g rb
eq "3277 MB (logo acima de 80% do limite) não apaga o alarme: 4200 MB logo depois segue calado" "$(calls rb)" 1
setmem rb 3276M; T=180 g rb; setmem rb 4200M; T=240 g rb
eq "3276 MB (logo abaixo de 80%) apaga: voltar a 4200 MB alarma na hora" "$(calls rb)" 2
# o log mora numa pasta que ainda não existe: o guarda a cria (se não criasse, o veredito de cada rodada se perdia calado)
fx lg 100M; g lg FSG_LOG="$TMP/lg/nova-pasta/guarda.log"
[ -s "$TMP/lg/nova-pasta/guarda.log" ] && ok "o log em pasta que não existe é criado e gravado" || bad "o log em pasta ausente não foi gravado"
# env_int: o piso (1), o teto de dígitos (9) e o corte exato; valor torto cai no padrão (4096) e nunca desliga o alarme
fx ev-z 100M; g ev-z FSG_LIMIT_MB=0; eq "FSG_LIMIT_MB=0 → padrão 4096: 100 MB NÃO alarma (limite 0 alarmaria tudo)" "$(calls ev-z)" 0
has "…e o log avisa WARN do 0" "$(logg ev-z)" "WARN FSG_LIMIT_MB='0'"
fx ev-1 100M; g ev-1 FSG_LIMIT_MB=1; eq "FSG_LIMIT_MB=1 vale (o menor aceito): 100 MB alarma" "$(calls ev-1)" 1
fx ev-9 4200M; g ev-9 FSG_LIMIT_MB=999999999; eq "FSG_LIMIT_MB com 9 dígitos vale (o maior aceito): 4200 MB não alarma" "$(calls ev-9)" 0
# o aviso do guarda cego sai com prioridade 3 (o alarme da pegada, 4)
has "o aviso de guarda cego sai por notify -t 'fseventsd: guarda cego' -p 3" "$(cat "$TMP/bl/calls")" "^-t fseventsd: guarda cego -p 3 "
# padrões sem env: a 6ª rodada cega seguida alarma (não a 5ª nem a 7ª); o cooldown de 21600 s tem o degrau exato
fx bdef 100M; rm -f "$TMP/bdef/top.txt"
for i in 1 2 3 4 5; do T=$((i * 60)) g bdef; done
eq "5 rodadas cegas sem env (padrão FSG_BLIND_RUNS=6): ainda sem alarme" "$(calls bdef)" 0
T=360 g bdef; eq "a 6ª rodada cega seguida alarma (o padrão é 6)" "$(calls bdef)" 1
fx cdef 100M
for i in 1 2 3 4 5; do T=$((i * 60)) GX="$TMP/cc/guard.py" g cdef; done
eq "5 crashes sem env (padrão 6, pelo blind_round): ainda sem alarme" "$(calls cdef)" 0
T=360 GX="$TMP/cc/guard.py" g cdef; eq "o 6º crash seguido alarma (o padrão do blind_round também é 6)" "$(calls cdef)" 1
T=$((360 + 21599)) GX="$TMP/cc/guard.py" g cdef; eq "crash 21599 s depois: dentro do cooldown, cala" "$(calls cdef)" 1
T=$((360 + 21600)) GX="$TMP/cc/guard.py" g cdef; eq "crash 21600 s depois: o cooldown do blind_round (21600) acabou, alarma de novo" "$(calls cdef)" 2
# o notify é chamado com teto de 15 s (um notify pendurado não segura a rodada de 10 min); só o subprocess.run é trocado, o guarda real roda
TO=$(FSG_LOG="$TMP/to.log" python3 -I -c 'import importlib.util, subprocess, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
seen = {}
class R: returncode = 0
def fake(cmd, **kw):
    seen.update(kw); return R()
subprocess.run = fake
print(g.send("t", "x", 3), seen.get("timeout"), seen.get("capture_output"))' "$GUARD" 2>&1)
eq "send(): notify com timeout=15 s, saída capturada (não vaza no log do launchd) e entrega (rc 0)" "$TO" "True 15 True"
# judge() sem linha do fseventsd no top: UNKNOWN com o pid 0 (nunca um pid inventado)
mkdir -p "$TMP/jd"; printf '1 0 7000 /sbin/launchd /sbin/launchd\n101 1 2000 /System/Library/ %s\n' "$FSD" > "$TMP/jd/ps.txt"
printf 'Processes: 2 total\n\nPID    MEM    CMPRS\n1      7M     0B\n' > "$TMP/jd/top.txt"
JD=$(FSG_PS_FIXTURE="$TMP/jd/ps.txt" FSG_TOP_FIXTURE="$TMP/jd/top.txt" FSG_LOG="$TMP/jd/log" python3 -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
v, why, info = g.judge(4096)
print(v, info["pid"], info["mem_mb"], info["cmprs_mb"])' "$GUARD" 2>&1)
eq "judge() com o fseventsd fora do top: UNKNOWN e pegada zerada (pid 0, 0 MB, 0 MB)" "$JD" "UNKNOWN 0 0 0"
# lock: pasta do lock que não existe (mkdir falha com outro erro que não FileExistsError) → segue SEM lock e mede; o lock com exatamente 1800 s já é velho
fx lx 8G 4G; g lx FSG_LOCK="$TMP/lx/sem-pai/outro/lock"; eq "lock indisponível (pasta-pai ausente): segue sem lock e alarma" "$(calls lx)" 1
has "…e o log avisa WARN lock indisponível" "$(logg lx)" "WARN lock indisponível"
TL=$(FSG_LOCK="$TMP/lx/borda" FSG_LOG="$TMP/lx/log2" python3 -I -c 'import importlib.util, os, sys, time
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
class S: st_mtime = 1000.0
real_stat, real_time = os.stat, time.time
os.stat = lambda p, *a, **k: S() if os.fspath(p) == g.LOCK else real_stat(p, *a, **k)
out = []
for age in (1799, 1800):
    os.mkdir(g.LOCK)
    time.time = lambda age=age: 1000.0 + age
    out.append(str(g.take_lock()))
    try:
        os.rmdir(g.LOCK)
    except OSError:
        pass
print(" ".join(out))' "$GUARD" 2>&1)
eq "lock com 1799 s segue vivo (False); com exatos 1800 s já é velho e é largado (True)" "$TL" "False True"
TS=$(FSG_LOCK="$TMP/lx/some" FSG_LOG="$TMP/lx/log3" python3 -I -c 'import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
def mk(p): raise FileExistsError(p)
def st(p, *a, **k): raise FileNotFoundError(p)
os.mkdir, os.stat = mk, st
print(g.take_lock())' "$GUARD" 2>&1)
eq "o lock some entre o mkdir e o stat nas duas tentativas: take_lock desiste com False (nunca True)" "$TS" "False"
# …e o teto é EXATAMENTE duas tentativas: um mkdir que só cederia na 3ª (o lock some entre o mkdir e o stat nas duas primeiras) já é "outra rodada tem o lock" (False), nunca um laço que insiste
T3=$(FSG_LOCK="$TMP/lx/some3" FSG_LOG="$TMP/lx/log4" python3 -I -c 'import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
calls = []
def mk(p):
    calls.append(p)
    if len(calls) < 3: raise FileExistsError(p)
def st(p, *a, **k): raise FileNotFoundError(p)
os.mkdir, os.stat = mk, st
print(g.take_lock(), len(calls))' "$GUARD" 2>&1)
eq "o mkdir só cederia na 3ª tentativa: take_lock para na 2ª (False, 2 mkdirs) e não insiste" "$T3" "False 2"

if [ "${1:-}" != "--no-mutants" ] && [ -z "${FSG_UNDER_TEST:-}" ]; then
  echo "── bancada de mutantes: cada defeito plantado tem de derrubar a suíte ──"
  # mut <nome> <trecho do guarda, único> <troca>: copia guarda + lib, troca o trecho e roda a suíte inteira sobre a cópia. Em lotes de FSG_MUT_JOBS (6) em paralelo: serial,
  # 25 suítes passam do teto de execução de um revisor (o gate parou no 4º mutante). Cada suíte tem o próprio mktemp; o veredito de cada uma vem do rc gravado em $d/rc.
  MUT_NAMES=(); MUT_JOBS="${FSG_MUT_JOBS:-6}"
  mut_collect() {
    wait
    local n rc
    for n in "${MUT_NAMES[@]+"${MUT_NAMES[@]}"}"; do
      # vazio (sem arquivo rc) / ilegível → NÃO é "morto": suíte que não terminou conta como falha da bancada
      rc=$(cat "$TMP/mut-$n/rc" 2>/dev/null)
      case "$rc" in
        0) bad "mutante $n SOBREVIVEU" ;;
        [1-9]*) ok "mutante $n morto" ;;
        *) bad "mutante $n: a suíte não terminou (sem rc)" ;;
      esac
    done
    MUT_NAMES=()
  }
  mut() {
    local d="$TMP/mut-$1"; mkdir -p "$d"; cp "$SELF_DIR/ram_owner_lib.py" "$d/"
    plant "$SELF_DIR/fseventsd-footprint-guard.py" "$d/fseventsd-footprint-guard.py" "$2" "$3" \
      || { bad "mutante $1: o trecho âncora não existe (ou repete) no guarda"; return; }
    ( FSG_UNDER_TEST="$d/fseventsd-footprint-guard.py" bash "${BASH_SOURCE[0]}" --no-mutants >"$d/out" 2>&1; echo $? > "$d/rc" ) &
    MUT_NAMES+=("$1")
    [ "${#MUT_NAMES[@]}" -ge "$MUT_JOBS" ] && mut_collect
    return 0
  }
  mut rss          'top[p][0], top[p][1], p' 'tbl[p]["rss_kb"], top[p][1], p'
  mut comprimido   'top[p][0], top[p][1], p' 'top[p][0] + top[p][1], top[p][1], p'
  mut maior        'mem_kb >= limit_mb * 1024' 'mem_kb > limit_mb * 1024'
  mut primeiro     'max(got) if got else' 'got[0] if got else'
  mut substring    'os.path.basename((n["args_head"].split() or [""])[0]) == "fseventsd"' '"fseventsd" in n["args_head"]'
  mut falta-vira-ok 'return "UNKNOWN", "pid %s fora do top' 'return "OK", "pid %s fora do top'
  mut sem-cooldown 'if last and 0 <= now - last < cooldown:' 'if False:'
  mut grava-antes  '    if send(title, text, prio):
        st[key] = now' '    send(title, text, prio)
    st[key] = now'
  mut nunca-limpa  'st.pop("alert_ts", None)
    write_state' 'pass
    write_state'
  mut sempre-limpa 'elif info["mem_mb"] * 100 < limit * CLEAR_PCT:' 'else:'
  mut unknown-apaga 'st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1' 'st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1; st.pop("alert_ts", None)'
  mut cego-nunca   'if n >= blind_runs or not kept:' 'if False:'
  mut cego-sem-zerar 'st["unknown_runs"] = 0' 'pass'
  mut lock-eterno  'LOCK_STALE_S = 1800' 'LOCK_STALE_S = 10**12'
  mut erro-vira-ok 'verdict, why, info = "UNKNOWN", "erro ao medir' 'verdict, why, info = "OK", "erro ao medir'
  mut state-so-json 'except (OSError, ValueError) as e:' 'except ValueError as e:'
  mut sem-force-push 'NOTIFY_ENV = {"NOTIFY_STRICT_EXIT": "1", "NOTIFY_FORCE_PUSH": "1"}' 'NOTIFY_ENV = {"NOTIFY_STRICT_EXIT": "1"}'
  mut sem-strict-exit 'NOTIFY_ENV = {"NOTIFY_STRICT_EXIT": "1", "NOTIFY_FORCE_PUSH": "1"}' 'NOTIFY_ENV = {"NOTIFY_FORCE_PUSH": "1"}'
  mut digest-entregue 'NOTIFY_OK_RC = (0, 10, 11)' 'NOTIFY_OK_RC = (0, 10, 11, 12)'
  mut segurado-nao-entregue 'NOTIFY_OK_RC = (0, 10, 11)' 'NOTIFY_OK_RC = (0, 11)'
  mut qualquer-rc 'if rc in NOTIFY_OK_RC:' 'if True:'
  mut marca-do-futuro 'if last and 0 <= now - last < cooldown:' 'if last and now - last < cooldown:'
  mut blind-ts-fica 'st.pop("blind_ts", None)' 'pass'
  mut crash-nao-conta 'blind_round("crash %s" % type(e).__name__)' 'pass'
  mut lock-preso-nao-conta 'blind_round("lock %s não solta" % LOCK)' 'pass'
  mut cego-state-calado 'if n >= blind_runs or not kept:' 'if n >= blind_runs:'
  mut cego-state-ignora 'kept = write_state(st)' 'kept = write_state(st) or True'
  mut notify-sem-captura 'capture_output=True' 'capture_output=False'
  mut lock-3-tentativas 'for _ in range(2):' 'for _ in range(3):'
  mut lock-sumiu-vira-cego 'except FileNotFoundError:
                continue' 'except FileNotFoundError:
                return None'
  mut_collect
fi

echo "fseventsd-footprint-guard selftest: $PASS ok, $FAIL falhas"
[ "$FAIL" -eq 0 ]
