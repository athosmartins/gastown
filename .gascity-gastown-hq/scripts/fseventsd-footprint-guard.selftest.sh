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
exit "${STUB_RC:-0}"
EOF
chmod +x "$TMP/notify"

# setmem <caso> <mem> [<cmprs>]: só o top.txt (o state do caso fica); fx <caso> <mem> [<cmprs> [<rss_kb>]]: caso novo, fseventsd = pid 101
setmem() { printf 'Processes: 3 total\n\nPID    MEM    CMPRS\n1      7M     0B\n101    %s     %s\n' "$2" "${3:-0B}" > "$TMP/$1/top.txt"; }
fx() {
  mkdir -p "$TMP/$1"; rm -rf "$TMP/$1/state" "$TMP/$1/log" "$TMP/$1/calls" "$TMP/$1/lock"
  printf '1 0 7000 /sbin/launchd /sbin/launchd\n101 1 %s /System/Library/ %s\n' "${4:-2000}" "$FSD" > "$TMP/$1/ps.txt"; setmem "$1" "$2" "${3:-0B}"
}
# g <caso> [VAR=val ...]: uma rodada; o relógio é NOW + $T; GX troca o script; o guarda tem de sair 0 sempre
g() {
  local d="$TMP/$1" rc; shift
  env FSG_PS_FIXTURE="$d/ps.txt" FSG_TOP_FIXTURE="$d/top.txt" FSG_NOTIFY="$TMP/notify" FSG_CALLS="$d/calls" FSG_STATE="$d/state" FSG_LOG="$d/log" \
    FSG_LOCK="$d/lock" FSG_NOW_EPOCH=$((NOW + ${T:-0})) "$@" python3 "${GX:-$GUARD}" >"$d/out" 2>&1; rc=$?
  [ "$rc" -eq 0 ] || bad "$d: o guarda saiu $rc, devia sair sempre 0: $(tail -2 "$d/out")"
}
calls() { local n; n=$(grep -c . "$TMP/$1/calls" 2>/dev/null); echo "${n:-0}"; }
logg() { cat "$TMP/$1/log" 2>/dev/null; }

echo "── limite: >= alarma; o comprimido já está dentro da pegada; RSS grande com pegada pequena não é alarme ──"
fx lim-eq 4096M;           g lim-eq; eq "pegada == limite (4096 MB) alarma" "$(calls lim-eq)" 1
has "o alarme sai pelo notify -t fseventsd -p 4" "$(cat "$TMP/lim-eq/calls")" "^-t fseventsd -p 4 "
fx lim-lo 4095M 100M;      g lim-lo; eq "pegada 4095 MB (100 MB comprimidos dentro dela, nunca somados) não alarma" "$(calls lim-lo)" 0
has "o log OK traz os MB lidos" "$(logg lim-lo)" "OK pid=101 pegada=4095MB comprimido=100MB limite=4096MB"
fx rss-big 100M 0B 9000000; g rss-big; eq "RSS do ps de 8,6 GB com pegada de 100 MB não alarma" "$(calls rss-big)" 0

echo "── dedupe: 1 alarme por cooldown (6 h); entrega que falha não grava o estado ──"
fx dd 8G 4G; g dd; g dd; T=21599 g dd; eq "3 rodadas dentro do cooldown = 1 alarme" "$(calls dd)" 1
T=21600 g dd; eq "no fim do cooldown alarma de novo" "$(calls dd)" 2
fx nf 8G 4G; STUB_RC=1 g nf
has "notify rc 1: o log diz NOTIFY FAILED" "$(logg nf)" "NOTIFY FAILED rc=1"
eq "notify rc 1: o alarme NÃO fica gravado como enviado" "$(grep -c alert_ts "$TMP/nf/state")" 0
T=600 g nf; T=1200 g nf; eq "a rodada seguinte entrega (2 tentativas no total) e a outra já cala" "$(calls nf)" 2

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

if [ "${1:-}" != "--no-mutants" ] && [ -z "${FSG_UNDER_TEST:-}" ]; then
  echo "── bancada de mutantes: cada defeito plantado tem de derrubar a suíte ──"
  # mut <nome> <trecho do guarda, único> <troca>: copia guarda + lib, troca o trecho e roda a suíte inteira sobre a cópia
  mut() {
    local d="$TMP/mut-$1"; mkdir -p "$d"; cp "$SELF_DIR/ram_owner_lib.py" "$d/"
    python3 -I -c 'import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
sys.exit(0 if s.count(old) == 1 and open(dst, "w").write(s.replace(old, new)) else 1)' "$SELF_DIR/fseventsd-footprint-guard.py" "$d/fseventsd-footprint-guard.py" "$2" "$3" \
      || { bad "mutante $1: o trecho âncora não existe (ou repete) no guarda"; return; }
    if FSG_UNDER_TEST="$d/fseventsd-footprint-guard.py" bash "${BASH_SOURCE[0]}" --no-mutants >"$d/out" 2>&1; then bad "mutante $1 SOBREVIVEU"; else ok "mutante $1 morto"; fi
  }
  mut rss          'top[p][0], top[p][1], p' 'tbl[p]["rss_kb"], top[p][1], p'
  mut comprimido   'top[p][0], top[p][1], p' 'top[p][0] + top[p][1], top[p][1], p'
  mut maior        'mem_kb >= limit_mb * 1024' 'mem_kb > limit_mb * 1024'
  mut primeiro     'max(got) if got else' 'got[0] if got else'
  mut substring    'os.path.basename((n["args_head"].split() or [""])[0]) == "fseventsd"' '"fseventsd" in n["args_head"]'
  mut falta-vira-ok 'return "UNKNOWN", "pid %s fora do top' 'return "OK", "pid %s fora do top'
  mut sem-cooldown 'if last and now - last < cooldown:' 'if False:'
  mut grava-antes  '    if send(title, text, prio):
        st[key] = now' '    send(title, text, prio)
    st[key] = now'
  mut nunca-limpa  'st.pop("alert_ts", None)
    write_state' 'pass
    write_state'
  mut sempre-limpa 'elif info["mem_mb"] * 100 < limit * CLEAR_PCT:' 'else:'
  mut unknown-apaga 'st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1' 'st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1; st.pop("alert_ts", None)'
  mut cego-nunca   'if n >= blind_runs:' 'if False:'
  mut cego-sem-zerar 'st["unknown_runs"] = 0' 'pass'
  mut lock-eterno  'LOCK_STALE_S = 1800' 'LOCK_STALE_S = 10**12'
  mut erro-vira-ok 'verdict, why, info = "UNKNOWN", "erro ao medir' 'verdict, why, info = "OK", "erro ao medir'
  mut state-so-json 'except (OSError, ValueError) as e:' 'except ValueError as e:'
fi

echo "fseventsd-footprint-guard selftest: $PASS ok, $FAIL falhas"
[ "$FAIL" -eq 0 ]
