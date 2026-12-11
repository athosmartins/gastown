#!/bin/bash
# gate-mum7z0a-latch-fs-error-ttl-and-phasec-child-repro.selftest.sh — ga-mum7z0a: os 3 achados RARO do gate em ga-wvfj70r (trinco de reserva e marca da instância declarada do quality-gate-dispatcher.sh) e os irmãos da mesma classe
#   (uma leitura ou comparação que falha lida como «ocupado», «velha demais» ou «passada concluída»), marcados «irmão» abaixo.
#
# Contents
#   O que reproduz · Controles · Como roda · Plataforma
#
# O QUE REPRODUZ (o dispatcher REAL: os blocos extraídos pelos sentinelas SELFTEST-EXTRACT, cada caso num processo bash PRÓPRIO sob set -euo pipefail, como são as varreduras de produção)
#   M  erro de FS na retomada do trinco velho era lido como «outra admissão segura» (rc 1, log «pulei marker(s) que outra admissão está reservando»); tem de ser rc 2 («não consegui criar/ler a pasta»: a rodada não reserva nada e diz isso)
#        M1 o mkdir DEPOIS do rmdir da retomada falha e não cria a pasta (disco cheio)
#        M2 a pasta dos trincos sem permissão de escrita: o rmdir recusa e a pasta do marker segue lá, vazia (só sem root)
#        M3 o rmdir da retomada é recusado numa pasta que já está vazia (EBUSY)
#        M4 o rmdir recusa e a pasta do trinco não se lê (o ls falha)
#        M5 (irmão) o ls da conferência, depois de gravar o arquivo-dono, falha: não sei se sou o único → rc 2 e a pasta que esta tomada criou é desfeita (era rc 1, «outra admissão»)
#        M6 (irmão) o date não devolve a hora diante de um trinco velho: a idade ficava negativa e o trinco «ocupado»; agora rc 2, como o stat que não devolve número
#   T  GATE_CLAIM_LATCH_TTL que o `[ -gt ]` não compara dava rc 2 do `[` e o `|| return 1` o lia como «ocupado» PARA SEMPRE; com -5 ou 0 o trinco de 5 s de OUTRA admissão parecia velho e era retomado (a exclusão cai)
#        T1 abc, 180s, 1.5, 0x10 e 20 dígitos → o padrão (180 s): o trinco velho é retomado
#        T2 -5 e 0 → o padrão: o trinco de 5 s de outra admissão NÃO é retomado
#        T3 (irmão) GATE_ADMIT_DECLARED_TTL de 20 dígitos estourava o `[ -le ]` e recusava o -2 com «mais que o TTL» numa marca fresca → o padrão (1800 s)
#   W  trinco velho que guarda o que a retomada não apaga ficava «ocupado» para sempre e CALADO
#        W1 arquivo ou pasta estranhos → rc 1 (o marker é pulado), um WARN com o marker e o nome, e o estranho continua lá
#        W2 arquivo-dono que o rm não leva → rc 1 e o mesmo WARN
#        W3 arquivo-dono E arquivo estranho → o dono sai, o estranho fica, e o WARN nomeia só o que não saiu
#        W4 arquivo estranho chamado «*» → o WARN o nomeia (o nome não vira glob dos arquivos do diretório de trabalho: era WARN calado)
#   P  o filho de Phase C do job -2 (GATE_PHASE_C_ONLY=1, herda GATE_ADMIT_INSTANCE=2) refazia a checagem da marca do job 1: sem marca ou com marca velha saía 0 com WARN, e o pai não distingue isso de uma passada concluída
#        P1 sem marca → o bloco segue (sem WARN) e não cria marca · P2 marca velha → segue, e a marca fica como estava
# CONTROLES (passam antes e depois do conserto; o conserto errado os quebra)
#   K1 o trinco velho de um dono morto é retomado (rc 0) · K2 o trinco de 5 s de outra admissão dá rc 1 SEM aviso · K3 o TTL do ambiente vale (200 s: velho com TTL 100, vivo com TTL 300)
#   K4 duas retomadas que se cruzam: a que perde recua (rc 1) SEM aviso, e o arquivo da rival fica · K5 o mkdir da retomada perdido para outra admissão que criou a pasta: rc 1 SEM aviso
#   K6 arquivo no lugar da pasta: rc 2 · K7 o -2 (sem ser o filho) sem marca recusa com WARN e não segue · K8 o -2 com a marca fresca segue · K9 o trinco velho some entre o stat e o rmdir: rc 1 SEM aviso
# COMO: cada caso roda o bloco claim-latch-fns (ou os de marca) extraído do dispatcher, num processo próprio; as falhas de FS que o disco do teste não dá (disco cheio, EBUSY) entram por funções que
#   sombreiam mkdir/rmdir/rm/stat/ls/date no processo do caso (arquivos shim-*.sh na pasta temporária); a pasta sem escrita é de verdade (chmod 555).
# PLATAFORMA: o stat do nó Linux é o GNU; o teste emula só o formato do macOS que o dispatcher usa (stat -f %m), e só onde o stat da máquina não o entende. M2 não roda como root (o root escreve em pasta 555): vira ok «pulado».
# Última linha: RESULTADO falhas=N de M: <ids vermelhos> (o repro-lock casa o conjunto exato).
set -u
# o que o chamador tem no ambiente não pode mudar o cenário
unset GATE_ADMIT_INSTANCE GATE_ROLE GATE_ADMIT_DECLARED_FILE GATE_ADMIT_DECLARED_TTL GATE_CLAIM_LATCH_DIR GATE_CLAIM_LATCH_TTL GATE_PHASE_C_ONLY GATE_ADMIT_INSTANCE_EFF GATE_ROLE_EFF GATE_LOCK_DIR
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/mum7z0a.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0; red=""
ok()  { pass=$((pass+1)); echo "ok   $1 $2"; }
bad() { fail=$((fail+1)); red="$red $1"; echo "FAIL $1 $2"; }
# chk <id> <rótulo> <condição: 0 = vale> [detalhe do vermelho]
chk() { if [ "$3" = 0 ]; then ok "$1" "$2"; else bad "$1" "$2 — ${4:-}"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
mkdir -p "$T/bin"
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"; chmod +x "$T/bin/stat" ;; esac
export PATH="$T/bin:$PATH"

FNS="$T/fns.sh"; DFN="$T/dfn.sh"; DGT="$T/dgt.sh"; LCK="$T/lck.sh"; LPA="$T/lpa.sh"
extract claim-latch-fns "$DISP" > "$FNS"; extract admit-declared-fns "$DISP" > "$DFN"; extract admit-declared-gate "$DISP" > "$DGT"; extract admit-instance-lock "$DISP" > "$LCK"
sed -n '/^_gate_lock_path_age() {$/,/^}$/p' "$DISP" > "$LPA"
if [ ! -s "$FNS" ] || [ ! -s "$DFN" ] || [ ! -s "$DGT" ] || [ ! -s "$LCK" ] || [ ! -s "$LPA" ]; then
  bad P0 "blocos do dispatcher ausentes (claim-latch-fns=$(wc -c < "$FNS") admit-declared-fns=$(wc -c < "$DFN") admit-declared-gate=$(wc -c < "$DGT") admit-instance-lock=$(wc -c < "$LCK") _gate_lock_path_age=$(wc -c < "$LPA") bytes em $DISP)"
  echo "RESULTADO falhas=$fail de $((pass+fail)):$red"; exit 1
fi

# as falhas de FS que o disco do teste não dá: funções que sombreiam o comando no processo do caso (o bloco chama mkdir/rmdir/rm/stat/ls/date pelo nome)
# o shim chama o binário de verdade POR CAMINHO (type -P), nunca pelo builtin `command`: no bash 3.2.57 uma função que termina em `command <falha>` mata o shell sob set -e até em `if !` e `||`, e o dispatcher roda no 3.2 do mini
cat > "$T/shim-enospc.sh" <<'SHIM'
MK=0; RMK=$(type -P mkdir); mkdir() { case "$*" in "$GATE_CLAIM_LATCH_DIR/ga-x") MK=$((MK+1)); if [ "$MK" -ge 2 ]; then echo "mkdir: cannot create directory: No space left on device" >&2; return 1; fi ;; esac; "$RMK" "$@" || return $?; }
SHIM
cat > "$T/shim-rival-mkdir.sh" <<'SHIM'
MK=0; RMK=$(type -P mkdir); mkdir() { case "$*" in "$GATE_CLAIM_LATCH_DIR/ga-x") MK=$((MK+1)); if [ "$MK" -ge 2 ]; then "$RMK" "$GATE_CLAIM_LATCH_DIR/ga-x"; : > "$GATE_CLAIM_LATCH_DIR/ga-x/own.7005.1700000005.15"; return 1; fi ;; esac; "$RMK" "$@" || return $?; }
SHIM
cat > "$T/shim-ebusy.sh" <<'SHIM'
rmdir() { echo "rmdir: failed to remove: Device or resource busy" >&2; return 1; }
SHIM
cat > "$T/shim-rm-fails.sh" <<'SHIM'
rm() { echo "rm: cannot remove: Permission denied" >&2; return 1; }
SHIM
# o date só falha quando quem o chama é gate_claim_latch_take: o GATE_CLAIM_LATCH_ME do carregamento do bloco também chama date, e um shim que falha sempre derruba o carregamento sob set -e (FUNCNAME vale na subcasca do $( ))
cat > "$T/shim-date-fails.sh" <<'SHIM'
RDT=$(type -P date); date() { case "${FUNCNAME[1]:-}" in gate_claim_latch_take) return 1 ;; esac; "$RDT" "$@" || return $?; }
SHIM
cat > "$T/shim-ls-fails.sh" <<'SHIM'
ls() { echo "ls: reading directory: Input/output error" >&2; return 2; }
SHIM
cat > "$T/shim-stat-vanish.sh" <<'SHIM'
RST=$(type -P stat); stat() { local a; for a; do :; done; "$RST" -c %Y "$a" 2>/dev/null || "$RST" -f %m "$a"; rm -rf "$a"; }
SHIM
cat > "$T/shim-stat-rival.sh" <<'SHIM'
RST=$(type -P stat); stat() { local a; for a; do :; done; if [ -d "$a" ] && [ ! -e "$a/own.7005.1700000005.15" ]; then : > "$a/own.7005.1700000005.15"; touch -t 202001010000 "$a"; fi; "$RST" -c %Y "$a" 2>/dev/null || "$RST" -f %m "$a"; }
SHIM

n=0; L=""; OUT=""; TAKE_RC=""
mkdir -p "$T/cwd"; : > "$T/cwd/arquivo-um"; : > "$T/cwd/arquivo-dois"   # o diretório de trabalho do filho tem nomes conhecidos: o glob de um arquivo «*» no trinco não pode depender de onde o teste roda
fresh() { n=$((n+1)); L="$T/c$n/latch"; mkdir -p "$L"; }
age() { python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$2"; }   # a pasta com a idade que o caso quer (touch -t só sabe datas absolutas)
stale_dead() { mkdir -p "$1/ga-x"; : > "$1/ga-x/own.7001.1700000001.11"; touch -t 202001010000 "$1/ga-x"; }                                    # o trinco velho de um dono que morreu sem soltar
listing() { local e; [ -d "$1" ] || return 0; if e=$(ls -A "$1" 2>/dev/null); then printf '%s' "$e" | tr '\n' ' ' | sed 's/ *$//'; else printf 'LS-FAILED'; fi; }
# lt <pasta dos trincos> <prelúdio, termina em ;> → OUT (stdout+stderr do processo) e TAKE_RC (o rc que gate_claim_latch_take devolveu; vazio = o processo morreu antes de dizer)
lt() {
  OUT=$("${BASH:-bash}" -c "cd '$T/cwd'; set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_CLAIM_LATCH_DIR='$1'; $2 . '$FNS'; if gate_claim_latch_take ga-x; then echo rc=0; else echo rc=\$?; fi" 2>&1) || true
  TAKE_RC=$(printf '%s\n' "$OUT" | sed -n 's/^rc=\([0-9]*\)$/\1/p' | tail -n 1)
}
# gt <arquivo da marca> <variáveis> → OUT; «CONTINUED eff=[..]» = a varredura seguiu depois do bloco de ligação (o EFF vem do bloco REAL admit-instance-lock)
gt() {
  OUT=$("${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_LOCK_DIR=/tmp/x.lock.d; GATE_ADMIT_DECLARED_FILE='$1'; $2; . '$LPA'; . '$LCK'; . '$DFN'; . '$DGT'; echo \"CONTINUED eff=[\$GATE_ADMIT_INSTANCE_EFF]\"" 2>&1) || true
}
mk() { n=$((n+1)); MG="$T/g$n/.gc/runtime/gate-admit-declared"; if [ "${1:-}" = fresh ]; then mkdir -p "${MG%/*}"; echo 1 > "$MG"; fi; if [ "${1:-}" = stale ]; then mkdir -p "${MG%/*}"; echo 1 > "$MG"; touch -t 202001010000 "$MG"; fi; }

echo "== M: erro de FS na retomada do trinco velho é rc 2, nunca «outra admissão» =="
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-enospc.sh';"
chk M1 "o mkdir depois do rmdir da retomada falha e não cria a pasta (disco cheio): rc 2" "$([ "$TAKE_RC" = 2 ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2; rc 1 = lido como outra admissão) saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"
if [ "$(id -u)" != 0 ]; then
  fresh; stale_dead "$L"; chmod 555 "$L"; lt "$L" ':;'; chmod 755 "$L"
  chk M2 "a pasta dos trincos sem escrita: o rmdir recusa e a pasta do marker segue lá, vazia: rc 2" "$([ "$TAKE_RC" = 2 ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2) trinco=[$(listing "$L/ga-x")]"
else ok M2 "pulado: como root a pasta 555 aceita escrita"; fi
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-ebusy.sh';"
chk M3 "o rmdir da retomada é recusado numa pasta que já está vazia (EBUSY): rc 2" "$([ "$TAKE_RC" = 2 ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2) trinco=[$(listing "$L/ga-x")]"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-ebusy.sh'; . '$T/shim-ls-fails.sh';"
chk M4 "o rmdir recusa e a pasta do trinco não se lê (o ls falha): rc 2, nunca «outra admissão»" "$([ "$TAKE_RC" = 2 ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2)"
fresh; lt "$L" ". '$T/shim-ls-fails.sh';"
chk M5 "a tomada de um trinco novo cujo ls de conferência falha (não sei se sou o único): rc 2, e a pasta que esta tomada criou é desfeita" "$([ "$TAKE_RC" = 2 ] && [ ! -e "$L/ga-x" ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2) trinco=[$(listing "$L/ga-x")]"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-date-fails.sh';"
chk M6 "o relógio não devolve a hora (date sem número) diante de um trinco velho: rc 2 PELO relógio (não pela guarda de data no futuro, ga-h2zlh7x), e nada é apagado" "$([ "$TAKE_RC" = 2 ] && ! has "$OUT" "À FRENTE" && [ "$(listing "$L/ga-x")" = "own.7001.1700000001.11" ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2; rc 1 = lido como ocupado) trinco=[$(listing "$L/ga-x")]"

echo "== T: GATE_CLAIM_LATCH_TTL que não é um prazo =="
bad_t=""
for v in abc 180s 1.5 0x10 99999999999999999999; do
  fresh; stale_dead "$L"; lt "$L" "GATE_CLAIM_LATCH_TTL='$v';"
  [ "$TAKE_RC" = 0 ] || bad_t="$bad_t [$v → rc=${TAKE_RC:-?}]"
done
chk T1 "TTL que não é número (abc, 180s, 1.5, 0x10, 20 dígitos) cai no padrão: o trinco velho é retomado (rc 0)" "$([ -z "$bad_t" ]; echo $?)" "ocupado para sempre em:$bad_t"
bad_t=""
for v in -5 0; do
  fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.7002.1700000002.12"; age "$L/ga-x" 5; lt "$L" "GATE_CLAIM_LATCH_TTL='$v';"
  [ "$TAKE_RC" = 1 ] && [ "$(listing "$L/ga-x")" = "own.7002.1700000002.12" ] || bad_t="$bad_t [$v → rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")]]"
done
chk T2 "TTL -5 ou 0 cai no padrão: o trinco de 5 s de outra admissão NÃO é retomado (rc 1, o arquivo dela fica)" "$([ -z "$bad_t" ]; echo $?)" "o trinco vivo foi tomado em:$bad_t"
mk fresh; gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE=2; GATE_ADMIT_DECLARED_TTL=99999999999999999999'
chk T3 "GATE_ADMIT_DECLARED_TTL de 20 dígitos cai no padrão (1800 s): o -2 com a marca fresca segue (eff=[2]) em vez de recusar com «mais que o TTL»" "$(has "$OUT" "CONTINUED eff=[2]" && ! has "$OUT" WARN; echo $?)" "saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-200)]"

echo "== W: trinco velho que a retomada não consegue limpar diz isso =="
bad_w=""
for kind in arquivo pasta; do
  fresh; mkdir -p "$L/ga-x"
  if [ "$kind" = arquivo ]; then : > "$L/ga-x/lixo-alheio"; name=lixo-alheio; else mkdir "$L/ga-x/pasta-alheia"; name=pasta-alheia; fi
  touch -t 202001010000 "$L/ga-x"; lt "$L" ':;'
  { [ "$TAKE_RC" = 1 ] && has "$OUT" "WARN" && has "$OUT" "ga-x" && has "$OUT" "$name" && [ -e "$L/ga-x/$name" ]; } || bad_w="$bad_w [$kind: rc=${TAKE_RC:-?} aviso=$(has "$OUT" WARN && echo sim || echo não) nome-no-aviso=$(has "$OUT" "$name" && echo sim || echo não)]"
done
chk W1 "trinco velho com arquivo ou pasta estranhos: rc 1, WARN com o marker e o nome, e o estranho NÃO é apagado" "$([ -z "$bad_w" ]; echo $?)" "calado ou errado em:$bad_w"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-rm-fails.sh';"
chk W2 "arquivo-dono que o rm não leva: rc 1 e WARN com o marker e o nome do arquivo" "$([ "$TAKE_RC" = 1 ] && has "$OUT" "WARN" && has "$OUT" "ga-x" && has "$OUT" "own.7001.1700000001.11" && [ -e "$L/ga-x/own.7001.1700000001.11" ]; echo $?)" "rc=${TAKE_RC:-?} aviso=$(has "$OUT" WARN && echo sim || echo não) saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"

fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.7001.1700000001.11"; : > "$L/ga-x/lixo-alheio"; touch -t 202001010000 "$L/ga-x"; lt "$L" ':;'
chk W3 "trinco velho com arquivo-dono E arquivo estranho: o dono sai, o estranho fica, e o WARN nomeia só o que NÃO saiu" "$([ "$TAKE_RC" = 1 ] && has "$OUT" "WARN" && has "$OUT" "lixo-alheio" && ! has "$OUT" "own.7001.1700000001.11" && [ "$(listing "$L/ga-x")" = "lixo-alheio" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/*"; touch -t 202001010000 "$L/ga-x"; lt "$L" ':;'
chk W4 "trinco velho com um arquivo estranho chamado «*»: rc 1 e o WARN o nomeia (o nome não vira glob dos arquivos do diretório de trabalho)" "$([ "$TAKE_RC" = 1 ] && has "$OUT" "mas guarda *," && [ -e "$L/ga-x/*" ]; echo $?)" "rc=${TAKE_RC:-?} saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"

echo "== P: o filho de Phase C do job -2 não refaz a checagem da marca =="
mk; gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE=2; GATE_PHASE_C_ONLY=1'
chk P1 "o filho de Phase C do -2 sem marca: o bloco segue (eff=[2]), sem WARN, e não cria marca nem pasta" "$(has "$OUT" "CONTINUED eff=[2]" && ! has "$OUT" WARN && [ ! -e "$MG" ] && [ ! -e "${MG%/*}" ]; echo $?)" "saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"
mk stale; gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE=2; GATE_PHASE_C_ONLY=1'
chk P2 "o filho de Phase C do -2 com a marca velha: o bloco segue (eff=[2]), sem WARN, e a marca fica como estava" "$(has "$OUT" "CONTINUED eff=[2]" && ! has "$OUT" WARN && [ "$(cat "$MG" 2>/dev/null)" = 1 ] && [ -n "$(find "$MG" -mtime +30 2>/dev/null)" ]; echo $?)" "saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"

echo "== K: controles =="
fresh; stale_dead "$L"; lt "$L" ':;'
chk K1 "o trinco velho de um dono morto é retomado (rc 0) sem aviso: sobra um só arquivo, o novo" "$([ "$TAKE_RC" = 0 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x" | wc -w | tr -d ' ')" = 1 ] && [ "$(listing "$L/ga-x")" != "own.7001.1700000001.11" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.7002.1700000002.12"; age "$L/ga-x" 5; lt "$L" ':;'
chk K2 "o trinco de 5 s de outra admissão: rc 1, sem aviso, e o arquivo dela fica" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x")" = "own.7002.1700000002.12" ]; echo $?)" "rc=${TAKE_RC:-?} saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.7003.1700000003.13"; age "$L/ga-x" 200; lt "$L" 'GATE_CLAIM_LATCH_TTL=100;'; k3a="$TAKE_RC"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.7003.1700000003.13"; age "$L/ga-x" 200; lt "$L" 'GATE_CLAIM_LATCH_TTL=300;'; k3b="$TAKE_RC"
chk K3 "o TTL do ambiente vale: o trinco de 200 s é velho com TTL 100 (rc 0) e vivo com TTL 300 (rc 1)" "$([ "$k3a" = 0 ] && [ "$k3b" = 1 ]; echo $?)" "TTL 100 → rc=${k3a:-?}; TTL 300 → rc=${k3b:-?}"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-stat-rival.sh';"
chk K4 "duas retomadas que se cruzam: a que perde recua (rc 1) sem aviso, e o arquivo da rival fica" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x")" = "own.7005.1700000005.15" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-rival-mkdir.sh';"
chk K5 "o mkdir da retomada perdido para outra admissão que criou a pasta: rc 1 sem aviso, e o arquivo dela fica" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x")" = "own.7005.1700000005.15" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"
fresh; stale_dead "$L"; lt "$L" ". '$T/shim-stat-vanish.sh';"
chk K9 "o trinco velho some entre o stat e o rmdir (outra admissão o soltou): rc 1 sem aviso, a próxima rodada pega" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ ! -e "$L/ga-x" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-140)]"
fresh; : > "$L/ga-x"; lt "$L" ':;'
chk K6 "um arquivo no lugar da pasta do trinco: rc 2 (nunca «tomou»)" "$([ "$TAKE_RC" = 2 ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2)"
mk; gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE=2'
chk K7 "o -2 (não é o filho) sem marca: recusa com o WARN que manda declarar GATE_ADMIT_INSTANCE=1 e não segue" "$(has "$OUT" WARN && has "$OUT" "GATE_ADMIT_INSTANCE=1" && ! has "$OUT" CONTINUED; echo $?)" "saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"
mk fresh; gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE=2'
chk K8 "o -2 (não é o filho) com a marca fresca: segue (eff=[2]), sem WARN" "$(has "$OUT" "CONTINUED eff=[2]" && ! has "$OUT" WARN; echo $?)" "saída=[$(printf '%s' "$OUT" | tr '\n' '|' | cut -c1-170)]"

echo "RESULTADO falhas=$fail de $((pass+fail)):$red"
[ "$fail" = 0 ]
