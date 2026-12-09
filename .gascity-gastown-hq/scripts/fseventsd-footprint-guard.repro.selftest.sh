#!/usr/bin/env bash
# Repro (ga-ind9svg): o incidente de 08/12 repetido com os números reais. O fseventsd chegou a 27648 MB de pegada (25600 MB comprimidos) e
# o `ps` mostrava só 2003 MB de RSS: um alarme de "RSS > 4 GB" não dispararia. O guarda tem de olhar a pegada (`top` MEM) e alarmar.
# Hoje não existe guarda nenhum do fseventsd: o teste falha porque nada alarma.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/fseventsd-footprint-guard.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# `ps -eo pid=,ppid=,rss=,comm=,args=`: a linha de docs/research/fseventsd-2026-12-08/ps-vm.txt (19:47, RSS 2050880 KB; o comm do macOS vem cortado)
cat > "$TMP/ps.txt" <<'EOF'
1 0 7000 /sbin/launchd /sbin/launchd
101 1 2050880 /System/Library/ /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/FSEvents.framework/Versions/A/Support/fseventsd
EOF
# `top -l 1 -stats pid,mem,cmprs`: o alerta das 19:38 dizia fseventsd 27648 MB com 25600 MB comprimidos (o top escreve 27G e 25G)
cat > "$TMP/top.txt" <<'EOF'
Processes: 521 total, 3 running, 518 sleeping, 2530 threads
PhysMem: 15G used (2204M wired, 6347M compressor), 296M unused.

PID    MEM    CMPRS
1      7M     0B
101    27G    25G
EOF
printf '#!/bin/sh\necho "$@" >> "%s/notify.calls"\n' "$TMP" > "$TMP/notify"; chmod +x "$TMP/notify"

if [ -f "$GUARD" ]; then
  FSG_PS_FIXTURE="$TMP/ps.txt" FSG_TOP_FIXTURE="$TMP/top.txt" FSG_NOTIFY="$TMP/notify" \
    FSG_STATE="$TMP/state" FSG_LOG="$TMP/log" FSG_LOCK="$TMP/lock" python3 "$GUARD" >/dev/null 2>&1
fi
n=$(grep -c . "$TMP/notify.calls" 2>/dev/null); : "${n:=0}"

if [ "$n" -eq 1 ] && grep -q 'fseventsd' "$TMP/notify.calls" && grep -q '27648' "$TMP/notify.calls"; then
  echo "  ✓ incidente 08/12: pegada de 27648 MB (RSS do ps só 2003 MB) gera 1 alarme que cita o fseventsd e os MB"
else
  echo "  ✗ incidente 08/12: fseventsd com pegada de 27648 MB (RSS do ps 2003 MB) NÃO gerou 1 alarme (alarmes: $n)"
  exit 1
fi
