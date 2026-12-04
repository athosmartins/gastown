#!/bin/bash
# Selftest de net-watch.sh (ga-25k6vro). Hermético: ifconfig/route/ssh/networkQuality/notify falsos,
# relógio falso (NETWATCH_NOW_EPOCH), fuso UTC. Nada sai da máquina e nenhum aviso real é enviado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$HERE/net-watch.sh"
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
FAIL=0
ok()  { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; FAIL=1; }

export TZ=UTC
BASE=$(date -u -j -f '%Y-%m-%d %H:%M:%S' '2026-12-03 10:00:00' +%s 2>/dev/null || date -u -d '2026-12-03 10:00:00' +%s)
DAY=86400
FX="$T/fx"; mkdir -p "$FX"

# ---- falsos -------------------------------------------------------------------------------
# runner: `<runner> probe|quality`; o conteúdo vem de $FX/<maquina>.<op>, o rc de $FX/<maquina>.<op>.rc
cat > "$T/fake-runner.sh" <<'EOF'
#!/bin/bash
m="$1"; op="$2"
echo "$m $op" >> "$FAKE_FX/calls"
[ "$op" = quality ] && echo "$m" >> "$FAKE_FX/quality.calls"
[ -f "$FAKE_FX/$m.$op" ] && cat "$FAKE_FX/$m.$op"
if [ -f "$FAKE_FX/$m.$op.rc" ]; then exit "$(cat "$FAKE_FX/$m.$op.rc")"; fi
exit 0
EOF
cat > "$T/fake-notify.sh" <<'EOF'
#!/bin/bash
# Notify falso que fala o contrato REAL do scripts/notify (policy_exit; gate-fix 2 de ga-25k6vro). Grava "<FORCE_PUSH>|<args>" a cada tentativa.
# SEM NOTIFY_STRICT_EXIT=1 todo caminho que NAO empurrou sai 0 (e o chamador leria 0 como "entregue"); COM ele: 0 = push entregue,
# 10 = segurado ate as 7h, 11 = dedup, 12 = digest/teto, 13 = autodispatch, 14 = dropado. Transporte (notify.fail) sai 1 nos dois modos.
# Dedup como o real: mesmo TITULO com push entregue ha < 30 min (mesmo com corpo diferente) nao empurra; titulo+corpo identicos idem.
# O que de fato empurrou fica em $FAKE_FX/pushed.tsv (epoch<TAB>titulo<TAB>corpo); tentativas sem o strict, em $FAKE_FX/nostrict.calls.
echo "${NOTIFY_FORCE_PUSH:-}|$*" >> "$FAKE_NOTIFY_OUT"
[ "${NOTIFY_STRICT_EXIT:-}" = 1 ] || echo "$*" >> "$FAKE_FX/nostrict.calls"
pol() { [ "${NOTIFY_STRICT_EXIT:-}" = 1 ] && exit "$1"; exit 0; }
title=""; while getopts t:p: o; do case $o in t) title=$OPTARG;; esac; done; shift $((OPTIND - 1)); body="$*"
[ -e "$FAKE_FX/notify.fail" ] && exit 1
[ -e "$FAKE_FX/notify.held" ] && { echo "Segurado ate as 7h (silencio 22h-7h, wa-hlyupm): $title"; pol 10; }
[ -e "$FAKE_FX/notify.digest" ] && { echo "Global rate-capped (>=8 pushes/60min): logged to digest, not pushed"; pol 12; }
now=${NETWATCH_NOW_EPOCH:-$(date +%s)}
if [ -f "$FAKE_FX/pushed.tsv" ]; then
  while IFS=$'\t' read -r ep t b; do
    [ $((now - ep)) -lt 1800 ] || continue
    if [ "$t" = "$title" ] && [ "$b" = "$body" ]; then echo "Deduped (identical push within 30min): $title"; pol 11; fi
    if [ "$t" = "$title" ]; then echo "Deduped (same subject within 30min, body differs): $title"; pol 11; fi
  done < "$FAKE_FX/pushed.tsv"
fi
printf '%s\t%s\t%s\n' "$now" "$title" "$body" >> "$FAKE_FX/pushed.tsv"
exit 0
EOF
chmod +x "$T/fake-notify.sh"
export FAKE_FX="$FX"

SC=0
new_scn() { # estado/log/notify novos por cenário
  SC=$((SC + 1))
  export NETWATCH_STATE_DIR="$T/s$SC" NETWATCH_LOG="$T/s$SC.log" FAKE_NOTIFY_OUT="$T/n$SC.out"
  : > "$FAKE_NOTIFY_OUT"; : > "$NETWATCH_LOG"
  rm -f "$FX"/*
  export NETWATCH_NOTIFY_CMD="$T/fake-notify.sh"
  export NETWATCH_RUNNER_MINI64="bash $T/fake-runner.sh mini64"
  export NETWATCH_RUNNER_MINI16="bash $T/fake-runner.sh mini16"
  export NETWATCH_QUALITY_AFTER=2359          # nos cenários de rede, o teste diário não roda
  export NETWATCH_PROBE_SECS=10 NETWATCH_QUALITY_SECS=10
}
tick() { NETWATCH_NOW_EPOCH=$((BASE + $1)) bash "$W"; }
LOGF() { echo "$NETWATCH_LOG"; }
notes() { wc -l < "$FAKE_NOTIFY_OUT" | tr -d ' '; }
pushed() { if [ -f "$FX/pushed.tsv" ]; then wc -l < "$FX/pushed.tsv" | tr -d ' '; else echo 0; fi; }   # pushes que o notify falso de fato entregou
has()  { grep -qE -- "$2" "$1"; }

# fx_probe <maquina> <media|none> <active|inactive> <interface-da-rota|nenhuma>
fx_probe() {
  local m="$1" media="$2" st="$3" rif="$4"
  {
    echo '##ifconfig'
    echo 'en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500'
    echo '	ether 02:00:00:00:00:00'
    if [ "$media" = none ]; then echo '	media: autoselect (none)'
    else echo "	media: autoselect ($media <full-duplex,flow-control>)"; fi
    echo "	status: $st"
    echo '##route'
    if [ "$rif" = nenhuma ]; then echo 'route: writing to routing socket: not in table'
    else printf '   route to: default\ndestination: default\n    gateway: 192.168.3.1\n  interface: %s\n' "$rif"; fi
  } > "$FX/$m.probe"
  rm -f "$FX/$m.probe.rc"
}
fx_good() { fx_probe mini64 1000baseT active en0; fx_probe mini16 1000baseT active en0; }
fx_quality() { # <maquina> <dl-bps> <ul-bps>
  printf '{\n  "dl_throughput" : %s,\n  "ul_throughput" : %s,\n  "base_rtt" : 20.5\n}\n' "$2" "$3" > "$FX/$1.quality"
}

# ============================================================================================
# 1) 1ª execução: registra o início, sem aviso
new_scn; fx_good
tick 0
has "$(LOGF)" 'mini64: inicio \[ok\] en0 active 1000baseT, rota por en0' && ok "inicio mini64" || bad "inicio mini64"
has "$(LOGF)" 'mini16: inicio \[ok\]' && ok "inicio mini16" || bad "inicio mini16"
[ "$(notes)" = 0 ] && ok "inicio sem aviso" || bad "inicio avisou"
# leitura igual não grava linha nova (só MUDANÇA entra no log)
L0=$(wc -l < "$(LOGF)"); tick 120; tick 240
[ "$(wc -l < "$(LOGF)")" = "$L0" ] && ok "leitura igual nao polui o log" || bad "log cresceu sem mudanca"

# 2) 1000 -> 100 Mbps no mini 16: MUDOU no log; aviso só aos 10 min; uma vez só; "normalizado" depois
new_scn; fx_good; tick 0
fx_probe mini16 100baseTX active en0
tick 120
has "$(LOGF)" 'mini16: MUDOU \[ok -> lento\] en0 active 1000baseT, rota por en0 -> en0 active 100baseTX, rota por en0' && ok "MUDOU ok->lento no log" || bad "MUDOU lento"
tick 660                       # 540 s no estado ruim
[ "$(notes)" = 0 ] && ok "540 s de 100 Mbps: ainda sem aviso" || bad "avisou antes de 10 min"
tick 720                       # 600 s
[ "$(notes)" = 1 ] && ok "600 s de 100 Mbps: 1 aviso" || bad "nao avisou aos 10 min ($(notes))"
has "$FAKE_NOTIFY_OUT" '^1\|-t Rede mini 16: cabo lento -p 4 Rede do mini 16: o cabo \(en0\) negociou só 100 Mbps \(100baseTX\) desde 10:02 \(há 10 min\)' && ok "aviso: push forcado, maquina, 100 Mbps e desde quando" || bad "texto/flags do aviso: $(cat "$FAKE_NOTIFY_OUT")"
tick 840; tick 960; tick 1080
[ "$(notes)" = 1 ] && ok "estado igual nao repete o aviso" || bad "repetiu aviso ($(notes))"
fx_probe mini16 1000baseT active en0
tick 1200
has "$(LOGF)" 'mini16: MUDOU \[lento -> ok\]' && ok "MUDOU lento->ok no log" || bad "volta nao registrada"
[ "$(notes)" = 1 ] && ok "normalizado so apos estabilidade (nao no 1o ok)" || bad "normalizou cedo"
tick 1320
[ "$(notes)" = 1 ] && ok "120 s de ok: ainda nao normaliza" || bad "normalizou com 120 s"
tick 1440
[ "$(notes)" = 2 ] && has "$FAKE_NOTIFY_OUT" 'Rede do mini 16 normalizada: en0 active 1000baseT, rota por en0 \(ruim das 10:02 às 10:20\)' && ok "1 aviso de normalizado, com a janela ruim" || bad "normalizado: $(cat "$FAKE_NOTIFY_OUT")"
tick 1560
[ "$(notes)" = 2 ] && ok "normalizado nao repete" || bad "normalizado repetiu"

# 3) oscilação curta (< 10 min) nunca avisa; só o log registra
new_scn; fx_good; tick 0
fx_probe mini16 100baseTX active en0; tick 120; tick 240; tick 360
fx_probe mini16 1000baseT active en0;  tick 480; tick 600
[ "$(notes)" = 0 ] && ok "100 Mbps por 6 min: sem aviso" || bad "avisou em oscilacao curta"
[ "$(grep -c 'MUDOU' "$(LOGF)")" = 2 ] && ok "as duas trocas ficaram no log" || bad "trocas no log: $(grep -c MUDOU "$(LOGF)")"

# 4) depois do aviso, um "ok" de 1 leitura não normaliza nem re-avisa quando volta ao ruim
new_scn; fx_good; tick 0
fx_probe mini16 100baseTX active en0; tick 60; tick 700         # alerta (640 s)
[ "$(notes)" = 1 ] || bad "preparo do cenario 4 ($(notes))"
fx_probe mini16 1000baseT active en0; tick 820                  # 1 leitura boa
fx_probe mini16 100baseTX active en0; tick 940; tick 1700
[ "$(notes)" = 1 ] && ok "blip de 1 leitura: nem normalizado nem 2o aviso" || bad "blip gerou aviso ($(notes))"

# 5) cabo sem link, Wi-Fi e sem rota: cada um com seu texto
new_scn; fx_good; tick 0
fx_probe mini64 none inactive en1; tick 120; tick 800
has "$(LOGF)" 'mini64: MUDOU \[ok -> inativo\]' && ok "inativo no log" || bad "inativo log"
has "$FAKE_NOTIFY_OUT" 'Rede do mini 64: cabo sem link \(en0 inativo\) desde 10:02 .*rota padrão por en1' && ok "aviso de en0 inativo" || bad "aviso inativo: $(cat "$FAKE_NOTIFY_OUT")"
new_scn; fx_good; tick 0
fx_probe mini64 1000baseT active en1; tick 120; tick 800
has "$FAKE_NOTIFY_OUT" 'saindo pelo Wi-Fi \(en1\) em vez do cabo \(en0\)' && ok "aviso de rota pelo Wi-Fi" || bad "aviso wifi: $(cat "$FAKE_NOTIFY_OUT")"
new_scn; fx_good; tick 0
fx_probe mini16 1000baseT active nenhuma; tick 120; tick 800
has "$FAKE_NOTIFY_OUT" 'sem rota padrão \(sem internet\)' && ok "aviso de sem rota padrao" || bad "aviso semrota: $(cat "$FAKE_NOTIFY_OUT")"
new_scn; fx_good; tick 0
fx_probe mini16 2500Base-T active en0; tick 120
has "$(LOGF)" 'MUDOU \[ok -> ok\]' && [ "$(notes)" = 0 ] && ok "2500 Mbps e ok (so loga a mudanca de media)" || bad "2500Base-T"
fx_probe mini16 10baseT active en0; tick 240; tick 900
has "$FAKE_NOTIFY_OUT" 'só 10 Mbps \(10baseT\)' && ok "10baseT tambem e lento" || bad "10baseT"

# 6) NÃO-SEI: ssh falha / saída ilegível. Nunca vira ok nem caiu; estado bom e relógio ficam.
new_scn; fx_good; tick 0
echo 255 > "$FX/mini16.probe.rc"; : > "$FX/mini16.probe"
tick 120
has "$(LOGF)" 'mini16: nao-sei — leitura falhou \(rc 255' && ok "ssh falhou = nao-sei no log" || bad "nao-sei log: $(cat "$(LOGF)")"
has "$(LOGF)" 'estado bom anterior mantido: active\|1000baseT\|en0' && ok "estado bom anterior mantido" || bad "estado bom perdido"
! grep -qE 'MUDOU|PERDEU|caiu' "$(LOGF)" && ok "falha de leitura nao vira mudanca/queda" || bad "falha virou mudanca"
L1=$(wc -l < "$(LOGF)"); tick 240; tick 360
[ "$(wc -l < "$(LOGF)")" = "$L1" ] && ok "mesmo nao-sei nao repete linha" || bad "nao-sei repetiu linha"
tick 1800                       # 1680 s sem leitura (< 30 min)
[ "$(notes)" = 0 ] && ok "28 min sem leitura: sem aviso" || bad "avisou nao-sei cedo"
tick 1920                       # 1800 s
[ "$(notes)" = 1 ] && has "$FAKE_NOTIFY_OUT" 'sem leitura há 30 min' && ok "30 min sem leitura: 1 aviso" || bad "aviso nao-sei: $(cat "$FAKE_NOTIFY_OUT")"
tick 2040; tick 2160
[ "$(notes)" = 1 ] && ok "nao-sei nao repete o aviso" || bad "nao-sei repetiu aviso"
rm -f "$FX/mini16.probe.rc"; fx_probe mini16 1000baseT active en0
tick 2280
has "$(LOGF)" 'mini16: leitura voltou \[ok\] igual a antes' && ok "leitura voltou no log" || bad "voltou: $(cat "$(LOGF)")"
[ "$(notes)" = 2 ] && has "$FAKE_NOTIFY_OUT" 'a leitura voltou \(agora: ok' && ok "aviso de leitura voltou" || bad "aviso voltou: $(cat "$FAKE_NOTIFY_OUT")"

# 6b) não-sei no meio de um estado ruim NÃO reinicia o relógio dos 10 min
new_scn; fx_good; tick 0
fx_probe mini16 100baseTX active en0; tick 60
echo 255 > "$FX/mini16.probe.rc"; tick 180; tick 300; tick 420
rm -f "$FX/mini16.probe.rc"
tick 700                         # 640 s desde que ficou lento
[ "$(notes)" = 1 ] && ok "nao-sei no meio nao reinicia o relogio do estado ruim" || bad "relogio reiniciado ($(notes))"

# 6c) saídas ilegíveis com rc 0 também são não-sei (nunca "1000" nem "100" por chute)
new_scn; fx_good; tick 0
printf 'ifconfig: interface en0 does not exist\n' > "$FX/mini16.probe"; tick 120
has "$(LOGF)" 'mini16: nao-sei — saida incompleta' && ok "saida sem marcadores = nao-sei" || bad "saida incompleta"
printf '##ifconfig\nen0: flags=8863\n\tmedia: autoselect (1000baseT)\n##route\n  interface: en0\n' > "$FX/mini16.probe"; tick 240
has "$(LOGF)" 'nao-sei — status de en0 ilegivel' && ok "sem status = nao-sei" || bad "sem status"
printf '##ifconfig\n\tmedia: autoselect (lixo)\n\tstatus: active\n##route\n  interface: en0\n' > "$FX/mini16.probe"; tick 360
has "$(LOGF)" 'nao-sei — media de en0 ilegivel' && ok "media ilegivel com link ativo = nao-sei" || bad "media ilegivel"
printf '##ifconfig\n\tmedia: autoselect (1000baseT)\n\tstatus: active\n##route\nbla bla\n' > "$FX/mini16.probe"; tick 480
has "$(LOGF)" 'nao-sei — rota padrao ilegivel' && ok "rota ilegivel = nao-sei (nao 'sem rota')" || bad "rota ilegivel"
[ "$(grep -c 'semrota' "$(LOGF)")" = 0 ] && ok "rota ilegivel nao vira semrota" || bad "semrota falso"

# 6d) runner que estoura o prazo = não-sei (rc 124), sem pendurar
new_scn; fx_good; tick 0
cat > "$T/hang-runner.sh" <<'EOF'
#!/bin/bash
sleep 30
EOF
export NETWATCH_RUNNER_MINI16="bash $T/hang-runner.sh" NETWATCH_PROBE_SECS=1
S0=$(date +%s); tick 120; S1=$(date +%s)
has "$(LOGF)" 'mini16: nao-sei — leitura falhou \(rc 124' && ok "prazo estourado = nao-sei (rc 124)" || bad "prazo: $(cat "$(LOGF)")"
[ $((S1 - S0)) -lt 15 ] && ok "nao pendurou no runner lento ($((S1 - S0)) s)" || bad "pendurou $((S1 - S0)) s"
export NETWATCH_PROBE_SECS=10

# 6e) leitura rápida NUNCA vira 124 (regressão: ao fim da leitura o script mata o sleep do vigia do prazo; sem o
# kill -0 o vigia acordava, marcava "estourou" e uma leitura boa virava rc 124 sob carga). O pkill falso demora 1 s
# para devolver, o que força a corrida: o vigia acorda enquanto o script ainda está limpando.
mkdir -p "$T/shim"
printf '#!/bin/bash\n/usr/bin/pkill "$@"; sleep 1; exit 0\n' > "$T/shim/pkill"; chmod +x "$T/shim/pkill"
new_scn; fx_good
export NETWATCH_PROBE_SECS=1
PATH="$T/shim:$PATH" tick 0
export NETWATCH_PROBE_SECS=10
! has "$(LOGF)" 'rc 124' && has "$(LOGF)" 'mini64: inicio \[ok\]' && ok "leitura rapida com limpeza lenta: nenhum 124 falso" || bad "124 falso: $(grep 'rc 124' "$(LOGF)" | head -2)"

# 7) notify falha: nada fica marcado como avisado; a passada seguinte tenta de novo e avisa uma vez
new_scn; fx_good; tick 0
fx_probe mini16 100baseTX active en0; tick 60
: > "$FX/notify.fail"
tick 700
has "$(LOGF)" 'aviso FALHOU' && ok "falha do notify registrada" || bad "falha do notify nao registrada"
rm -f "$FX/notify.fail"
tick 820
OKS=$(grep -c 'aviso enviado' "$(LOGF)")
[ "$OKS" = 1 ] && ok "retenta e envia apos a falha" || bad "reenvio: $OKS enviados"
tick 940
[ "$(grep -c 'aviso enviado' "$(LOGF)")" = 1 ] && ok "depois de enviado, nao repete" || bad "repetiu apos retry"

# 8) estado guardado ilegível: nao-sei, nada é alterado
new_scn; fx_good; tick 0
if [ "$(id -u)" = 0 ]; then
  # root le qualquer arquivo: o chmod 000 nao produz "ilegivel". Pulado e dito (nao passa nem reprova calado); o campo torto abaixo cobre o ramo.
  echo "skip - 8: chmod 000 nao barra root (id 0): caso pulado; o caso do campo numerico torto abaixo cobre o estado ilegivel"
else
  chmod 000 "$NETWATCH_STATE_DIR/mini16.state"
  fx_probe mini16 100baseTX active en0
  tick 120
  has "$(LOGF)" 'mini16: nao-sei \(estado guardado ilegivel' && ok "estado ilegivel = nao-sei" || bad "estado ilegivel"
  chmod 644 "$NETWATCH_STATE_DIR/mini16.state"
  grep -q 'key=active|1000baseT|en0' "$NETWATCH_STATE_DIR/mini16.state" && ok "estado ilegivel nao foi sobrescrito" || bad "estado sobrescrito"
fi
printf 'reading=x\ncat=ok\ncat_since=abc\n' > "$NETWATCH_STATE_DIR/mini16.state"
tick 240
has "$(LOGF)" 'mini16: nao-sei \(estado guardado ilegivel' && ok "campo numerico torto = estado ilegivel" || bad "campo torto"

# 9) lock: execução concorrente sai sem ler
new_scn; fx_good
mkdir "$NETWATCH_STATE_DIR" 2>/dev/null; mkdir "$NETWATCH_STATE_DIR/lock"
tick 0
[ ! -s "$FX/calls" ] 2>/dev/null && ok "lock recente: nao leu nada" || bad "rodou com lock"
has "$(LOGF)" 'lock ativo' && ok "lock registrado" || bad "lock sem registro"
rmdir "$NETWATCH_STATE_DIR/lock"; tick 60
[ -d "$NETWATCH_STATE_DIR/lock" ] && bad "lock nao foi solto" || ok "lock solto ao sair"

# 10) máquina/valores inválidos: inerte e dito
new_scn
NETWATCH_WIRED_IF='en0;x' bash "$W" 2>"$T/err" ; RC=$?
[ "$RC" = 1 ] && grep -q 'WIRED_IF invalido' "$T/err" && ok "interface torta recusada (nao vira comando)" || bad "interface torta rc=$RC"
NETWATCH_BAD_AFTER=abc bash "$W" 2>"$T/err"; RC=$?
[ "$RC" = 1 ] && ok "valor numerico torto recusado" || bad "numerico torto rc=$RC"

# ============================================================================================
# 11) TESTE DIÁRIO (networkQuality)
q_seed() { # <maquina> <dias-atras> <dl> <ul> [low] — linha de histórico boa
  local ep=$((BASE - $2 * DAY)) d; d=$(date -u -r "$ep" '+%Y-%m-%d' 2>/dev/null || date -u -d "@$ep" '+%Y-%m-%d')
  printf '%s\t%s\t%s\t%s\tok\t%s\n' "$ep" "$d" "$3" "$4" "${5:-0}" >> "$NETWATCH_STATE_DIR/quality-$1.tsv"
}
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"
export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440; q_seed mini16 4 450 470
fx_quality mini16 400000000 410000000
fx_quality mini64 150000000 160000000
# antes das 06:30 não roda
NETWATCH_QUALITY_AFTER=1100 tick 0
[ ! -s "$FX/quality.calls" ] 2>/dev/null && ok "antes da hora marcada nao mede" || bad "mediu antes da hora"
tick 0
[ "$(grep -c mini16 "$FX/quality.calls")" = 1 ] && [ "$(grep -c mini64 "$FX/quality.calls")" = 1 ] && ok "mede 1x em cada mini" || bad "medicoes: $(cat "$FX/quality.calls" 2>/dev/null)"
has "$(LOGF)" 'mini16: qualidade dl=400 ul=410 Mbps \(mediana 7d: dl 435 ul 455; limite 50%; normal\)' && ok "linha da medicao com mediana de 7 dias" || bad "linha medicao: $(grep qualidade "$(LOGF)")"
has "$(LOGF)" 'mini64: qualidade dl=150 ul=160 Mbps \(sem base' && ok "sem base (< 3 medicoes) nao julga" || bad "sem base"
[ "$(notes)" = 0 ] && ok "medicao normal nao avisa" || bad "avisou medicao normal"
tick 120; tick 240
[ "$(grep -c mini16 "$FX/quality.calls")" = 1 ] && ok "1 medicao por dia (nao repete no mesmo dia)" || bad "mediu de novo no dia"

# dia seguinte: abaixo de 50% em download -> 1 aviso; no outro dia, de novo baixo -> sem repetir
BASE=$((BASE + DAY)); fx_quality mini16 100000000 410000000; tick 0
has "$(LOGF)" 'mini16: qualidade dl=100 ul=410 .*BAIXA' && ok "download < 50% da mediana = BAIXA" || bad "baixa: $(grep qualidade "$(LOGF)")"
[ "$(notes)" = 1 ] && has "$FAKE_NOTIFY_OUT" 'Teste diário do mini 16: 100 Mbps de download e 410 de upload, abaixo de 50% da mediana dos últimos 7 dias' && ok "1 aviso de qualidade" || bad "aviso qualidade: $(cat "$FAKE_NOTIFY_OUT")"
BASE=$((BASE + DAY)); fx_quality mini16 90000000 405000000; tick 0
[ "$(notes)" = 1 ] && ok "baixa de novo no dia seguinte: nao repete o aviso" || bad "repetiu aviso de qualidade"
# a medição baixa NÃO entra na linha de base: depois de vários dias baixos, a mediana não "se acostuma"
BASE=$((BASE + DAY)); fx_quality mini16 95000000 400000000; tick 0
# só a ÚLTIMA linha vale (a 1ª do log também diz 435): sem as 3 baixas a mediana é de {400,420,430,440,450} = 430; com elas seria 420
grep 'mini16: qualidade' "$(LOGF)" | tail -1 | grep -q 'mediana 7d: dl 430' && ok "dias baixos nao contaminam a mediana" || bad "mediana contaminada: $(grep 'mini16: qualidade' "$(LOGF)" | tail -1)"
# upload baixo também conta
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
fx_quality mini16 430000000 100000000; tick 0
[ "$(notes)" = 1 ] && ok "upload < 50% tambem avisa" || bad "upload nao avisou"

# medição que falha: 3 tentativas por dia, linha 'falhou' no histórico, nunca vira aviso de "baixa"
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
echo 1 > "$FX/mini16.quality.rc"; printf 'garbage' > "$FX/mini16.quality"
tick 0; tick 120; tick 240; tick 360; tick 480
[ "$(grep -c mini16 "$FX/quality.calls")" = 3 ] && ok "falha: no maximo 3 tentativas no dia" || bad "tentativas: $(grep -c mini16 "$FX/quality.calls")"
[ "$(grep -c 'mini16: qualidade FALHOU' "$(LOGF)")" = 3 ] && [ "$(notes)" = 0 ] && ok "falha registrada e sem aviso de queda" || bad "falha: $(grep qualidade "$(LOGF)")"
# JSON sem os campos, rc 0: também é falha, não "0 Mbps"
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
printf '{ "error_code" : 7 }\n' > "$FX/mini16.quality"
tick 0
has "$(LOGF)" 'mini16: qualidade FALHOU' && [ "$(notes)" = 0 ] && ok "JSON sem throughput = falhou (nao 0 Mbps, nao aviso)" || bad "json vazio: $(grep qualidade "$(LOGF)")"
# rc != 0 com JSON de aparência boa (processo morto/estourou o prazo no meio) = falhou, nunca uma medição
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
fx_quality mini16 100000000 100000000; echo 124 > "$FX/mini16.quality.rc"
tick 0
has "$(LOGF)" 'mini16: qualidade FALHOU \(tentativa 1/3; rc 124' && [ "$(notes)" = 0 ] && ok "rc 124 com JSON valido = falhou (nao BAIXA)" || bad "rc ignorado: $(grep 'mini16: qualidade' "$(LOGF)")"
# throughput 0 = falhou, não "0 Mbps" (que acusaria 100% de queda)
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
fx_quality mini16 0 0
tick 0
has "$(LOGF)" 'mini16: qualidade FALHOU' && [ "$(notes)" = 0 ] && ok "throughput 0 = falhou (nao aviso de queda)" || bad "zero virou medicao: $(grep 'mini16: qualidade' "$(LOGF)")"
# máquina sem leitura boa agora: não gasta tentativa
new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
echo 255 > "$FX/mini16.probe.rc"; fx_quality mini64 100000000 100000000
tick 0
! grep -q mini16 "$FX/quality.calls" 2>/dev/null && ok "mini sem leitura nao tenta o teste" || bad "tentou medir sem leitura"

# ============================================================================================
# 12) AVISO DIÁRIO COM O NOTIFY FORA (gate-fix 1, ga-25k6vro): "tentei avisar e falhou" não é "já avisei".
q_prep() { new_scn; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
  q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440; }
last_note() { tail -n1 "$FAKE_NOTIFY_OUT"; }
last_has() { last_note | grep -qE -- "$1"; }      # a ultima nota casa com o padrao (has() recebe ARQUIVO, nao texto)
# a) o notify falha no dia da queda; no dia seguinte, ainda baixo e com o notify de volta, o aviso TEM que sair
q_prep; fx_quality mini16 100000000 410000000; : > "$FX/notify.fail"
tick 0
has "$(LOGF)" 'mini16: qualidade dl=100 ul=410 .*BAIXA' && has "$(LOGF)" 'aviso FALHOU' && [ "$(notes)" = 1 ] && ok "12a: aviso de qualidade falhou (1 tentativa, dita no log)" || bad "12a preparo: $(grep -E 'qualidade|aviso' "$(LOGF)")"
rm -f "$FX/notify.fail"; BASE=$((BASE + DAY)); fx_quality mini16 90000000 405000000; tick 0
[ "$(notes)" = 2 ] && last_has 'Teste diário do mini 16: 90 Mbps de download' && has "$(LOGF)" 'aviso enviado .*Teste diário' && ok "12a: queda que nao foi avisada avisa no dia seguinte (falha nao vira 'ja avisei')" || bad "12a: aviso perdido ($(notes) tentativas): $(grep -E 'qualidade|aviso' "$(LOGF)")"
BASE=$((BASE + DAY)); fx_quality mini16 85000000 400000000; tick 0
[ "$(notes)" = 2 ] && ok "12a: depois de entregue, a baixa seguinte nao repete" || bad "12a: repetiu apos entregue ($(notes))"
# b) mesmo dia: o notify volta na passada seguinte (2 min depois) e o aviso sai SEM novo teste e sem repetir
q_prep; fx_quality mini16 100000000 410000000; : > "$FX/notify.fail"
tick 0; rm -f "$FX/notify.fail"; tick 120
[ "$(notes)" = 2 ] && last_has 'Teste diário do mini 16: 100 Mbps de download e 410 de upload' && ok "12b: passada seguinte do mesmo dia entrega o aviso devido" || bad "12b: $(cat "$FAKE_NOTIFY_OUT")"
[ "$(grep -c mini16 "$FX/quality.calls")" = 1 ] && ok "12b: reentrega nao refaz o teste" || bad "12b: refez o teste ($(grep -c mini16 "$FX/quality.calls"))"
tick 240; tick 360
[ "$(notes)" = 2 ] && ok "12b: entregue uma vez, nao repete nas passadas seguintes" || bad "12b: repetiu ($(notes))"
# c) o processo morreu entre gravar a linha baixa e avisar: a passada seguinte avisa (linha de hoje, baixa, sem marcador)
q_prep; q_seed mini16 0 100 410 1
tick 0
[ "$(notes)" = 1 ] && last_has 'Teste diário do mini 16: 100 Mbps de download e 410 de upload, abaixo de 50% da mediana dos últimos 7 dias\.' && ok "12c: linha baixa sem marcador (sem mediana gravada) e avisada, sem inventar numero" || bad "12c: $(cat "$FAKE_NOTIFY_OUT")"
# d) entregue, dia normal, baixo de novo: avisa de novo (o marcador vale por período baixo, não para sempre)
q_prep; fx_quality mini16 100000000 410000000; tick 0
BASE=$((BASE + DAY)); fx_quality mini16 430000000 450000000; tick 0
BASE=$((BASE + DAY)); fx_quality mini16 90000000 410000000; tick 0
[ "$(notes)" = 2 ] && ok "12d: nova baixa depois de um dia normal avisa de novo" || bad "12d: $(notes) avisos"
# e) a linha gravada leva a mediana, para o aviso reentregue citar os mesmos números
q_prep; fx_quality mini16 100000000 410000000; : > "$FX/notify.fail"; tick 0; rm -f "$FX/notify.fail"; tick 120
[ "$(notes)" = 2 ] && last_has 'dos últimos 7 dias \(430/450\)\.' && ok "12e: aviso reentregue cita a mediana da medicao" || bad "12e: $(notes) avisos; $(last_note)"
# f) linha baixa de hoje sem número legível (histórico mexido à mão): não avisa e diz no log — nunca texto com número inventado
q_prep; q_seed mini16 0 abc 410 1; fx_quality mini16 400000000 410000000; tick 0
[ "$(notes)" = 0 ] && has "$(LOGF)" 'mini16: qualidade nao-sei \(linha baixa sem numeros legiveis' && ok "12f: linha baixa sem numero legivel: sem aviso, dito no log" || bad "12f: $(notes) avisos; $(grep qualidade "$(LOGF)")"

# ============================================================================================
# 13) O PRÓPRIO CANAL CAIU JUNTO (internet fora): o aviso de queda não sai na hora, e depois da volta sai UM aviso dizendo a janela
new_scn; fx_good; tick 0
fx_probe mini64 1000baseT active nenhuma; tick 120
: > "$FX/notify.fail"
tick 780; tick 900; tick 1020
has "$(LOGF)" 'aviso FALHOU' && ok "13: sem internet, o aviso falha e fica dito no log" || bad "13 preparo"
grep -qx 'owed_cat=semrota' "$NETWATCH_STATE_DIR/mini64.state" && ok "13: o aviso nao entregue fica DEVIDO no estado guardado" || bad "13: estado: $(cat "$NETWATCH_STATE_DIR/mini64.state")"
fx_good
tick 1140                          # voltou (10:19); canal ainda fora
tick 1380                          # 240 s estável: devido, mas o notify ainda falha
N_FAIL=$(notes)
rm -f "$FX/notify.fail"; tick 1500
last_has 'Rede do mini 64: ficou sem internet das 10:02 às 10:19 e o aviso não saiu na hora' && ok "13: depois da volta, 1 aviso com a janela da queda" || bad "13: $(tail -n2 "$FAKE_NOTIFY_OUT")"
[ "$(notes)" = $((N_FAIL + 1)) ] && ok "13: reentrega so apos o canal voltar (uma entrega)" || bad "13: contagem $(notes) vs $N_FAIL"
tick 1620; tick 1740
[ "$(notes)" = $((N_FAIL + 1)) ] && ok "13: aviso de recuperacao nao repete" || bad "13: repetiu ($(notes))"
# 13b) quando o aviso da queda JÁ saiu, a volta continua sendo só "normalizada" (sem o aviso extra)
new_scn; fx_good; tick 0
fx_probe mini64 1000baseT active nenhuma; tick 120; tick 780
grep -qx 'owed_cat=' "$NETWATCH_STATE_DIR/mini64.state" && ok "13b: aviso entregue baixa o devido do estado guardado" || bad "13b: estado: $(cat "$NETWATCH_STATE_DIR/mini64.state")"
fx_good; tick 900; tick 1140; tick 1260; tick 1380
[ "$(notes)" = 2 ] && ! grep -q 'não saiu na hora' "$FAKE_NOTIFY_OUT" && ok "13b: aviso entregue na hora: so queda + normalizada" || bad "13b: $(cat "$FAKE_NOTIFY_OUT")"
# 13c) a categoria muda enquanto o canal está fora: a janela citada é a da fase ruim em curso (hora e frase da MESMA fase)
new_scn; fx_good; tick 0
fx_probe mini64 100baseTX active en0; tick 120      # lento desde 10:02
: > "$FX/notify.fail"
tick 780                                            # 660 s lento: devido, notify falha
fx_probe mini64 1000baseT active nenhuma; tick 900  # sem rota desde 10:15
tick 1560                                           # 660 s sem rota: devido de novo, notify falha
fx_good; tick 1680; tick 1920                       # voltou 10:28; 240 s estável, notify ainda falha
N_FAIL=$(notes)
rm -f "$FX/notify.fail"; tick 2040
last_has 'ficou sem internet das 10:15 às 10:28 e o aviso não saiu na hora' && ! last_has '10:02' && ok "13c: janela e frase sao da fase ruim em curso" || bad "13c: $(last_note)"
[ "$(notes)" = $((N_FAIL + 1)) ] && ok "13c: uma entrega so" || bad "13c: contagem $(notes) vs $N_FAIL"
# 13d) uma fase foi avisada, a seguinte não (canal fora): a volta é UMA só mensagem ("normalizada") e não sobra devido para um 2º aviso
new_scn; fx_good; tick 0
fx_probe mini64 100baseTX active en0; tick 120; tick 780    # lento 10:02: aviso entregue aos 10 min
fx_probe mini64 1000baseT active nenhuma; tick 900          # sem rota desde 10:15
: > "$FX/notify.fail"
tick 1560                                                   # 660 s sem rota: devido, notify falha
fx_good; tick 1680; tick 1920                               # voltou 10:28; "normalizada" tenta e falha
rm -f "$FX/notify.fail"; tick 2040                          # entrega
N_DEL=$(notes)
tick 2160; tick 2280
[ "$(notes)" = "$N_DEL" ] && ! grep -q 'não saiu na hora' "$FAKE_NOTIFY_OUT" && grep -q 'normalizada' "$FAKE_NOTIFY_OUT" && ok "13d: a mensagem de volta zera o devido (sem 2o aviso)" || bad "13d: $(cat "$FAKE_NOTIFY_OUT")"
# 13e) owed_start torto = estado ilegível (como os demais campos numéricos): nada é alterado e fica dito UMA vez
new_scn; fx_good; tick 0
printf 'reading=x\nkey=active|1000baseT|en0\ncat=ok\ncat_since=%s\nowed_cat=semrota\nowed_start=abc\n' "$BASE" > "$NETWATCH_STATE_DIR/mini16.state"
tick 120
[ "$(grep -cF 'mini16: nao-sei (estado guardado ilegivel' "$(LOGF)")" = 1 ] && grep -q 'owed_start=abc' "$NETWATCH_STATE_DIR/mini16.state" && ok "13e: owed_start torto = estado ilegivel, arquivo intacto" || bad "13e: $(cat "$(LOGF)")"

# ============================================================================================
# 14) CONTRATO DO NOTIFY (gate-fix 2, ga-25k6vro). O notify falso acima fala o contrato real: sem NOTIFY_STRICT_EXIT=1 todo caminho que
# NAO empurrou sai 0; com ele 0 = empurrou, 10 = segurado ate as 7h, 11 = dedup, 12 = digest/teto. Aqui se prova que o vigia (a) pede o
# strict e le o rc, (b) usa um TITULO por condicao (o notify descarta pelo titulo por 30 min, mesmo com corpo diferente) e (c) so da por
# entregue o que o contrato diz que entregou. Cada cenario roda de novo contra mutantes do script (mut14): todos tem que morrer.
V14=1; F14=0
o14() { [ "$V14" = 1 ] && echo "ok   - $1"; return 0; }
b14() { F14=$((F14 + 1)); [ "$V14" = 1 ] && { echo "FAIL - $1"; tail -n3 "$NETWATCH_LOG" 2>/dev/null | sed 's/^/       log: /'; tail -n3 "$FAKE_NOTIFY_OUT" 2>/dev/null | sed 's/^/       notify: /'; }; return 0; }
c14() { local d="$1"; shift; if "$@"; then o14 "$d"; else b14 "$d"; fi; }      # <descricao> <comando...>: ok se sair 0
nothas() { ! grep -qE -- "$2" "$1"; }
state_has() { grep -qx "$2" "$NETWATCH_STATE_DIR/$1.state"; }                  # <maquina> <linha-exata>
fx_lento() { fx_probe mini16 100baseTX active en0; }

s14a() { # queda avisada e "normalizada" 7-11 min depois: titulos diferentes, as DUAS empurram; toda chamada leva o strict
  local W="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  fx_lento; tick 120; tick 720                                          # queda avisada 10:12
  fx_good; tick 840; tick 1080                                          # volta 10:14, estavel 240 s
  c14 "14a: queda + normalizada (< 30 min): as DUAS empurram de verdade" [ "$(pushed)" = 2 ]
  c14 "14a: a normalizada chegou" has "$FX/pushed.tsv" 'normalizada'
  c14 "14a: um titulo por condicao (2 pushes, 2 titulos)" [ "$(cut -f2 "$FX/pushed.tsv" | sort -u | wc -l | tr -d ' ')" = 2 ]
  c14 "14a: toda chamada ao notify leva NOTIFY_STRICT_EXIT=1" [ ! -s "$FX/nostrict.calls" ]
  c14 "14a: o log so diz 'enviado' para o que empurrou" [ "$(grep -c 'aviso enviado' "$NETWATCH_LOG")" = 2 ]
}
s14b() { # teste diario < 30 min depois de um aviso de rede da mesma maquina: nao pode colidir
  local W="$1"; q_prep; export NETWATCH_MACHINES=mini16 NETWATCH_QUALITY_AFTER=1020
  fx_quality mini16 100000000 410000000
  tick 0; fx_lento; tick 120; tick 720; tick 1260                       # queda 10:12; teste das 10:21 (baixo)
  c14 "14b: aviso de rede e teste diario (9 min depois) empurram os dois" [ "$(pushed)" = 2 ]
  c14 "14b: o teste diario chegou" has "$FX/pushed.tsv" 'Teste diário do mini 16'
  c14 "14b: marcador 'avisado' gravado (o aviso do teste saiu de verdade)" grep -q 'avisado' "$NETWATCH_STATE_DIR/quality-mini16.tsv"
}
s14c() { # rc 12 (digest/teto global de 8 pushes/h) = NAO entregue: continua devido, retenta, e entrega uma vez
  local W="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  fx_lento; tick 120; : > "$FX/notify.digest"; tick 720
  c14 "14c: rc 12 = NAO entregue, dito no log" has "$NETWATCH_LOG" 'aviso FALHOU \(rc 12'
  c14 "14c: o aviso continua DEVIDO no estado guardado" state_has mini16 'owed_cat=lento'
  c14 "14c: nao foi marcado como avisado" state_has mini16 'alert_cat='
  tick 840
  c14 "14c: a passada seguinte retenta" [ "$(notes)" = 2 ]
  rm -f "$FX/notify.digest"; tick 960
  c14 "14c: com o teto livre, entrega (1 push)" [ "$(pushed)" = 1 ]
  tick 1080; tick 1200
  c14 "14c: entregue, nao repete" [ "$(notes)" = 3 ] && c14 "14c: devido baixado" state_has mini16 'owed_cat='
  c14 "14c: toda chamada leva o strict" [ ! -s "$FX/nostrict.calls" ]
}
s14d() { # rc 10 (segurado ate as 7h; o flush empurra) = entregue: nao retenta, nao diz FALHOU
  local W="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  fx_lento; tick 120; : > "$FX/notify.held"; tick 720
  c14 "14d: rc 10 dito no log como segurado" has "$NETWATCH_LOG" 'aviso segurado ate as 7h'
  c14 "14d: conta como entregue (alert_cat gravado)" state_has mini16 'alert_cat=lento'
  tick 840; tick 960
  c14 "14d: nao retenta o que o notify segurou" [ "$(notes)" = 1 ]
  c14 "14d: nao e FALHOU" nothas "$NETWATCH_LOG" 'aviso FALHOU'
}
s14e() { # rc 11 com CORPO diferente (o titulo saiu ha < 30 min) = NAO entregue: continua devido e entrega quando a janela do notify passa
  local W="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  printf '%s\t%s\t%s\n' $((BASE + 300)) 'Rede mini 16: cabo lento' 'texto de outra queda' > "$FX/pushed.tsv"
  fx_lento; tick 120; tick 720
  c14 "14e: rc 11 com corpo diferente = NAO entregue" has "$NETWATCH_LOG" 'aviso FALHOU \(rc 11'
  c14 "14e: continua devido" state_has mini16 'owed_cat=lento'
  tick 840
  c14 "14e: retenta na passada seguinte" [ "$(notes)" = 2 ]
  tick 2160                                                             # 1860 s depois do push antigo: a janela de 30 min passou
  c14 "14e: passada a janela do notify, entrega" [ "$(pushed)" = 2 ]
  c14 "14e: dito como enviado" has "$NETWATCH_LOG" 'aviso enviado'
}
s14f() { # rc 11 IDENTICO (o mesmo titulo+texto ja saiu ha < 30 min) = entregue. So resgata texto byte a byte igual (a "normalizada", por exemplo);
  # o aviso de queda e o de "sem leitura" levam "ha N min" no corpo, que muda a cada passada: depois de um prazo estourado (rc 124, pode ter
  # entregue) o texto novo sai como rc 11 NAO idêntico = FALHOU, e o aviso sai de novo ~30 min depois (at-least-once: duplicado, nunca perdido).
  local W="$1" body ttl; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  fx_lento; tick 120; tick 720
  body=$(cut -f3 "$FX/pushed.tsv" | head -n1); ttl=$(cut -f2 "$FX/pushed.tsv" | head -n1)
  c14 "14f: preparo: a queda empurrou uma vez" [ "$(pushed)" = 1 ]
  new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  printf '%s\t%s\t%s\n' $((BASE + 660)) "$ttl" "$body" > "$FX/pushed.tsv"
  fx_lento; tick 120; tick 720
  c14 "14f: rc 11 identico = ja tinha saido, conta como entregue" has "$NETWATCH_LOG" 'aviso ja tinha saido'
  c14 "14f: alert_cat gravado" state_has mini16 'alert_cat=lento'
  tick 840; tick 960
  c14 "14f: nao retenta" [ "$(notes)" = 1 ]
  c14 "14f: nao e FALHOU" nothas "$NETWATCH_LOG" 'aviso FALHOU'
}
s14g() { # "sem leitura" (30 min) e "leitura voltou" 3 min depois: titulos distintos, os dois empurram
  local W="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; tick 0
  echo 255 > "$FX/mini16.probe.rc"; : > "$FX/mini16.probe"; tick 120; tick 1920
  rm -f "$FX/mini16.probe.rc"; fx_good; tick 2100
  c14 "14g: sem leitura + leitura voltou (3 min depois): os DOIS empurram" [ "$(pushed)" = 2 ]
  c14 "14g: leitura voltou chegou" has "$FX/pushed.tsv" 'a leitura voltou'
}
mut14() { # <nome> <expressao-sed> <cenarios...>: o mutante tem que reprovar pelo menos um assert
  local n="$1" ex="$2" sc; shift 2
  sed -e "$ex" "$W" > "$T/mut-$n.sh"
  if cmp -s "$W" "$T/mut-$n.sh"; then bad "mutante $n: o sed nao mudou o script (padrao velho)"; return; fi
  V14=0; F14=0
  for sc in "$@"; do "s14$sc" "$T/mut-$n.sh"; done
  local killed=$F14; V14=1; F14=0
  [ "$killed" -gt 0 ] && ok "mutante $n morto ($killed asserts reprovaram)" || bad "mutante $n SOBREVIVEU"
}

for sc in a b c d e f g; do "s14$sc" "$W"; done
[ "$F14" = 0 ] || FAIL=1
mut14 sem-strict       's/NOTIFY_STRICT_EXIT=1 //' a c
mut14 titulo-fixo      's/^ttl() {.*/ttl() { echo "Rede $1"; }/' a b g
mut14 rc12-entregue    's/^    12) .*/    12) return 0 ;;/' c
mut14 rc11-qualquer    's/\*"Deduped (identical push"\*)/*)/' e
mut14 rc10-nao-entregue 's/^\(    10) .*\)return 0 ;;$/\1return 1 ;;/' d
mut14 rc11-ident-nao   '/Deduped (identical push/s/return 0/return 1/' f

# ============================================================================================
# 15) GATE-FIX 3 (ga-25k6vro): o terceiro estado nunca vira "alguem segura" nem "1a vez" nem "sem base".
#   a-d) o LOCK: mkdir que falha SEM lock existente (aqui: um ARQUIVO no lugar do diretorio do lock; vale como root, ao contrario do chmod)
#        e lock velho que nao sai = NAO-SEI (exit 3, dito no log e no stderr), nunca o 0 de "lock ativo" que deixava o vigia cego e mudo.
#   e-f) estado guardado ilegivel: relogio a parte, UM aviso em UNK_AFTER, UM "voltou"; o aviso que nao saiu continua devido.
#   g)   estado existente e vazio = ilegivel (o st_save nunca grava vazio), nao "1a vez".
#   h)   awk da mediana que falha = nao-sei (tentativa sem resultado), nao "sem base" com low=0.
#   i)   texto: cabo sem link sem rota padrao nao diz "rota padrao por nenhuma".
# Cada cenario roda de novo contra mutantes do script (mut15): todos tem que morrer.
old_ts() { date -u -v-"$1"M '+%Y%m%d%H%M' 2>/dev/null || date -u -d "$1 minutes ago" '+%Y%m%d%H%M'; }   # <minutos> → AAAAMMDDhhmm (BSD e GNU)
run15() { NETWATCH_NOW_EPOCH=$((BASE + $1)) bash "$W15" 2>"$T/err15"; RC15=$?; }                           # <segundos-desde-BASE>; rc em RC15, stderr em $T/err15
s15a() { # lock = ARQUIVO (mkdir falha com EEXIST e nao ha diretorio de lock): nao-sei, exit 3
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; : > "$NETWATCH_STATE_DIR/lock"
  run15 0
  c14 "15a: lock que nao da para assumir sai 3 (nao o 0 de 'alguem segura')" [ "$RC15" = 3 ]
  c14 "15a: nao leu nada" [ ! -s "$FX/calls" ]
  c14 "15a: o log diz nao-sei e o motivo do mkdir" has "$NETWATCH_LOG" 'nao-sei: nao consegui assumir o lock .*mkdir: .*(File exists|exists)'
  c14 "15a: o log NAO afirma 'lock ativo'" nothas "$NETWATCH_LOG" 'lock ativo'
  c14 "15a: o stderr do launchd diz a verdade" has "$T/err15" 'net-watch: nao-sei: nao consegui assumir o lock'
  run15 120
  c14 "15a: a passada seguinte tambem diz (nao fica calado), sempre 3" [ "$RC15" = 3 ] && [ "$(grep -c 'nao-sei: nao consegui assumir o lock' "$NETWATCH_LOG")" = 2 ]
}
s15b() { # lock velho (40 min) que NAO sai (diretorio nao vazio: rmdir falha): nao-sei, com o erro do rmdir, nunca silencio
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR/lock"; : > "$NETWATCH_STATE_DIR/lock/preso"
  touch -t "$(old_ts 40)" "$NETWATCH_STATE_DIR/lock"
  run15 0
  c14 "15b: lock velho que nao sai = exit 3" [ "$RC15" = 3 ]
  c14 "15b: nao leu nada" [ ! -s "$FX/calls" ]
  c14 "15b: o log diz o rmdir que falhou (nao fica mudo)" has "$NETWATCH_LOG" 'nao-sei: nao consegui assumir o lock .*rmdir do lock velho'
  c14 "15b: o stderr tambem" has "$T/err15" 'rmdir do lock velho'
  c14 "15b: o lock preso continua la (nada foi apagado a forca)" [ -e "$NETWATCH_STATE_DIR/lock/preso" ]
}
s15c() { # lock velho (40 min, vazio) = execucao que morreu: retomado, le, e solta ao sair
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR/lock"
  touch -t "$(old_ts 40)" "$NETWATCH_STATE_DIR/lock"
  run15 0
  c14 "15c: lock velho vazio e retomado: exit 0" [ "$RC15" = 0 ]
  c14 "15c: a passada leu" [ -s "$FX/calls" ]
  c14 "15c: dito no log" has "$NETWATCH_LOG" 'lock velho .* retomado'
  c14 "15c: o lock foi solto ao sair" [ ! -d "$NETWATCH_STATE_DIR/lock" ]
}
s15d() { # lock RECENTE (diretorio, 1 min): alguem segura de verdade = exit 0 sem ler, 1 linha de log por 5 min
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR/lock"
  run15 0; local rc1="$RC15"; run15 60
  c14 "15d: lock recente sai 0 sem ler" [ "$rc1" = 0 ] && [ "$RC15" = 0 ] && [ ! -s "$FX/calls" ]
  c14 "15d: 'lock ativo' dito uma vez so (nota de 5 min)" [ "$(grep -c 'lock ativo' "$NETWATCH_LOG")" = 1 ]
  c14 "15d: o lock alheio NAO foi apagado" [ -d "$NETWATCH_STATE_DIR/lock" ]
}
bad_state() { printf 'reading=x\ncat=ok\ncat_since=abc\n' > "$NETWATCH_STATE_DIR/mini16.state"; }     # campo numerico torto = ilegivel (vale como root)
s15e() { # estado ilegivel: 1 aviso aos 30 min (UNK_AFTER), nenhum repetido, 1 "voltou" quando conserta
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; bad_state
  run15 0; run15 1799
  c14 "15e: antes de 30 min nao avisa" [ "$(pushed)" = 0 ]
  c14 "15e: ilegivel nao le a maquina" [ ! -s "$FX/calls" ]
  run15 1800; run15 1920; run15 2040
  c14 "15e: aos 30 min UM aviso (e nao repete)" [ "$(pushed)" = 1 ] && has "$FX/pushed.tsv" 'estado do vigia está ilegível há 30 min'
  rm -f "$NETWATCH_STATE_DIR/mini16.state"; run15 2160
  c14 "15e: estado refeito: UM 'voltou' (2 pushes no total)" [ "$(pushed)" = 2 ] && has "$FX/pushed.tsv" 'voltou a ser legível'
  c14 "15e: o relogio da cegueira foi apagado" [ ! -e "$NETWATCH_STATE_DIR/mini16.blind" ]
  run15 2280
  c14 "15e: depois do 'voltou' nada mais sai" [ "$(pushed)" = 2 ]
}
s15f() { # o aviso de estado ilegivel que o notify nao entregou continua devido (nao vira "ja avisei"), e o "voltou" tambem
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; bad_state
  : > "$FX/notify.fail"; run15 0; run15 1800; run15 1920
  c14 "15f: notify fora: nada empurrado, dito como FALHOU" [ "$(pushed)" = 0 ] && has "$NETWATCH_LOG" 'aviso FALHOU .*estado ilegivel'
  rm -f "$FX/notify.fail"; run15 2040
  c14 "15f: notify de volta: o aviso devido sai" [ "$(pushed)" = 1 ] && has "$FX/pushed.tsv" 'ilegível há'
}
s15g() { # estado EXISTENTE e vazio (truncado): ilegivel, nunca "1a vez" (que apagaria relogios, alert_cat e owed em silencio)
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; : > "$NETWATCH_STATE_DIR/mini16.state"
  run15 0
  c14 "15g: estado vazio = nao-sei no log" has "$NETWATCH_LOG" 'mini16: nao-sei \(estado guardado ilegivel'
  c14 "15g: nao leu e nao sobrescreveu" [ ! -s "$FX/calls" ] && [ ! -s "$NETWATCH_STATE_DIR/mini16.state" ]
  c14 "15g: nao logou 'inicio' (a 1a vez)" nothas "$NETWATCH_LOG" 'inicio \['
}
s15h() { # awk da mediana falha: nao-sei, a medicao nao e gravada como "ok/sem base"; a tentativa conta e a seguinte refaz
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
  q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
  fx_quality mini16 400000000 410000000
  local h="$NETWATCH_STATE_DIR/quality-mini16.tsv" okn
  PATH="$T/fakebin:$PATH" NETWATCH_NOW_EPOCH=$BASE bash "$W15" 2>"$T/err15"; RC15=$?
  okn=$(awk -F'\t' '$5=="ok"{n++} END{print n+0}' "$h")
  c14 "15h: awk da mediana falhou: nao-sei no log" has "$NETWATCH_LOG" 'mini16: qualidade nao-sei \(nao consegui calcular a mediana'
  c14 "15h: NAO vira 'sem base'" nothas "$NETWATCH_LOG" 'sem base'
  c14 "15h: nenhuma medicao 'ok' nova foi gravada (nada de low=0 que zera o 'avisado')" [ "$okn" = 3 ]
  c14 "15h: conta como tentativa sem resultado" [ "$(awk -F'\t' '$5=="falhou"{n++} END{print n+0}' "$h")" = 1 ]
  c14 "15h: sem aviso" [ "$(pushed)" = 0 ]
  NETWATCH_NOW_EPOCH=$((BASE + 120)) bash "$W15" 2>"$T/err15"
  c14 "15h: com o awk de volta a passada seguinte mede e julga" has "$NETWATCH_LOG" 'mini16: qualidade dl=400 ul=410 .*mediana 7d: dl 430'
  export NETWATCH_QUALITY_AFTER=2359
}
s15j() { # awk do juizo "abaixo de 50% da mediana" falha: nao-sei, nada de linha ok "normal" (que zeraria o "avisado"); a seguinte julga
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; mkdir -p "$NETWATCH_STATE_DIR"; export NETWATCH_QUALITY_AFTER=0630
  q_seed mini16 1 430 450; q_seed mini16 2 440 460; q_seed mini16 3 420 440
  fx_quality mini16 100000000 410000000
  local h="$NETWATCH_STATE_DIR/quality-mini16.tsv" okn
  PATH="$T/fakebin-md:$PATH" NETWATCH_NOW_EPOCH=$BASE bash "$W15" 2>"$T/err15"
  okn=$(awk -F'\t' '$5=="ok"{n++} END{print n+0}' "$h")
  c14 "15j: juizo falhou: nao-sei no log" has "$NETWATCH_LOG" 'mini16: qualidade nao-sei \(nao consegui julgar a medicao'
  c14 "15j: NAO loga 'normal'" nothas "$NETWATCH_LOG" 'normal'
  c14 "15j: nenhuma linha 'ok' nova" [ "$okn" = 3 ]
  c14 "15j: conta como tentativa sem resultado" [ "$(awk -F'\t' '$5=="falhou"{n++} END{print n+0}' "$h")" = 1 ]
  c14 "15j: sem aviso" [ "$(pushed)" = 0 ]
  NETWATCH_NOW_EPOCH=$((BASE + 120)) bash "$W15" 2>"$T/err15"
  c14 "15j: com o awk de volta a passada seguinte julga BAIXA" has "$NETWATCH_LOG" 'mini16: qualidade dl=100 ul=410 .*BAIXA'
  export NETWATCH_QUALITY_AFTER=2359
}
s15i() { # cabo sem link e sem rota padrao: o texto nao diz "rota padrao por nenhuma"
  W15="$1"; new_scn; export NETWATCH_MACHINES=mini16; fx_good; run15 0
  fx_probe mini16 none inactive nenhuma; run15 120; run15 800
  c14 "15i: texto: cabo sem link e sem rota padrao" has "$FX/pushed.tsv" 'cabo sem link \(en0 inativo\) e sem rota padrão desde'
  c14 "15i: nao diz 'rota padrão por nenhuma'" nothas "$FX/pushed.tsv" 'por nenhuma'
}
mkdir -p "$T/fakebin"
cat > "$T/fakebin/awk" <<EOF
#!/bin/bash
# awk que falha so na conta da mediana (a unica chamada com -v minn=...); o resto e o awk de verdade
for a in "\$@"; do case "\$a" in minn=*) echo "awk: falha simulada" >&2; exit 2;; esac; done
exec "$(command -v awk)" "\$@"
EOF
chmod +x "$T/fakebin/awk"
mkdir -p "$T/fakebin-md"
cat > "$T/fakebin-md/awk" <<EOF
#!/bin/bash
# awk que falha so no juizo "abaixo da mediana" (a unica chamada com -v md=...); o resto e o awk de verdade
for a in "\$@"; do case "\$a" in md=*) echo "awk: falha simulada" >&2; exit 2;; esac; done
exec "$(command -v awk)" "\$@"
EOF
chmod +x "$T/fakebin-md/awk"
mut15() { # <nome> <expressao-sed> <cenarios...>
  local n="$1" ex="$2" sc; shift 2
  sed -e "$ex" "$W" > "$T/mut15-$n.sh"
  if cmp -s "$W" "$T/mut15-$n.sh"; then bad "mutante $n: o sed nao mudou o script (padrao velho)"; return; fi
  V14=0; F14=0
  for sc in "$@"; do "s15$sc" "$T/mut15-$n.sh"; done
  local killed=$F14; V14=1; F14=0
  [ "$killed" -gt 0 ] && ok "mutante $n morto ($killed asserts reprovaram)" || bad "mutante $n SOBREVIVEU"
}
V14=1; F14=0
for sc in a b c d e f g h i j; do "s15$sc" "$W"; done
[ "$F14" = 0 ] || FAIL=1
mut15 mkdir-falhou-vira-ativo 's/^  if \[ -d "\$LOCK" \]; then$/  if true; then/'                      a
mut15 lock-preso-sai-0        's/|| lock_blind "nao consegui assumir o lock \$LOCK (\$LOCK_WHY)"/|| exit 0/'   a b
mut15 nao-retoma-lock-velho   's/if LOCK_ERR=\$(rmdir "\$LOCK" 2>&1); then LOCK_TOOK=1;/if false; then LOCK_TOOK=1;/' c
mut15 sem-aviso-de-cegueira   's/^    blind_tick "\$m" "\$label"$/    :/'                                           e f
mut15 alerted-na-falha        '/"estado ilegivel")"/s/if send /if ! send /'                                          e f
mut15 juizo-falho-vira-normal 's/^    case "\$low" in 0|1) ;; \*)$/    case "$low" in *) ;; 0|1)/'                 j
mut15 vazio-e-1a-vez          's/^  \[ -s "\$f" \] || return 2$/  [ -s "$f" ] || return 1/'                          g
mut15 base-falhou-vira-sem-base 's/ || base="nao-sei"/ || :/'                                                         h
mut15 texto-por-nenhuma       's/if \[ "\$rif" = nenhuma \]; then echo "Rede do \$label: cabo sem link/if false; then echo "Rede do $label: cabo sem link/' i
unset NETWATCH_MACHINES
export NETWATCH_QUALITY_AFTER=2359

echo
[ "$FAIL" = 0 ] && echo "net-watch.selftest: TUDO OK" || echo "net-watch.selftest: FALHOU"
exit "$FAIL"
