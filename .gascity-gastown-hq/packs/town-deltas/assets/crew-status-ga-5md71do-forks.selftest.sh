#!/bin/bash
# crew-status-ga-5md71do-forks.selftest.sh — ga-5md71do.1: a volta quente da barra das crews (caches frescos, o caso de 99% dos ticks)
# cria poucos processos EXTERNOS, e a saída continua idêntica byte a byte.
#
# Contents
#   O que prova · Como · Por que o teto é exato
#
# O QUE PROVA: (1) a saída de cada cenário é a mesma de antes do corte (valores dourados gerados com o crew-status.sh de antes da fatia);
#   (2) o número de execs de um tick quente não passa do teto de cada cenário; (3) nenhum dos comandos que a fatia trocou por builtins
#   (cut, cat, wc, sed, awk, head, mkdir, rm) volta ao caminho quente: se alguém reintroduzir UM deles, o teste reprova mesmo que a soma
#   ainda coubesse no teto. Antes da fatia: 21 execs por tick (6 stat, 2 tmux, 2 git, 2 cut, 2 cat, wc, sed, mkdir, iconv, head, date, awk).
# COMO: cada comando externo comum do PATH vira um link para um registrador (shim) que anota o nome e repassa ao comando real;
#   `printf`/`read`/`case` são builtins e o shim não os vê, que é o ponto. tmux falso (devolve o diretório do repo de teste e anota o resto),
#   repositório git de verdade na branch fix/ga-abc12, cache isolado por GC_FOOTER_CACHE, mtime recente (a volta é quente, ninguém atualiza em
#   segundo plano). Vale no sh do mini (bash 3.2) e no do nó (dash): o mesmo número nos dois.
# POR QUE O TETO É EXATO: teto folgado deixa uma reintrodução passar calada. Os números abaixo são os medidos (date 1 + stat 2 + tmux 2 + git 2,
#   mais 1 iconv quando o texto mostrado tem byte fora do ASCII seguro); subir o teto exige dizer na bead por quê.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewfk.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/shim" "$T/real" "$T/cache" "$T/assets" "$T/repo" "$T/repo-main"
RP="$PATH"
cat > "$T/shimbin" <<'SH'
#!/bin/sh
n=${0##*/}; echo "$n" >> "$FORKLOG"
OLDIFS=$IFS; IFS=:
for d in $REALPATH; do [ -x "$d/$n" ] && { IFS=$OLDIFS; exec "$d/$n" "$@"; }; done
exit 127
SH
chmod +x "$T/shimbin"
for c in date mkdir awk cut git sed cat wc iconv stat jq grep tr rm mv mktemp find uname touch rmdir head tail id sleep timeout gtimeout expr basename dirname ls tee sort uniq readlink tmux gc bd; do ln -s "$T/shimbin" "$T/shim/$c"; done
# tmux falso: display-message devolve o diretório do repo ($WD), o resto é anotado
cat > "$T/real/tmux" <<'SH'
#!/bin/sh
case "$*" in *display-message*) [ -n "${WD:-}" ] && echo "$WD" ;; *) echo "$*" >> "$TMUXLOG" ;; esac
exit 0
SH
# gc e bd falsos: nenhum refresh de um teste deste arquivo pode chegar ao gc/bd de verdade
printf '#!/bin/sh\nexit 1\n' > "$T/real/gc"; printf '#!/bin/sh\nexit 1\n' > "$T/real/bd"
chmod +x "$T/real/tmux" "$T/real/gc" "$T/real/bd"
for r in repo repo-main; do ( cd "$T/$r" && git init -q -b main . && git -c user.name=t -c user.email=t@x commit -q --allow-empty -m i ); done
( cd "$T/repo" && git checkout -q -b fix/ga-abc12 )
printf 'batista|x|#7a2e2e|#f0d0d0\n' > "$T/assets/crew-theme.conf"
AG=batista-wa; C="$T/cache"; export GC_FOOTER_CACHE="$C" FORKLOG="$T/log" TMUXLOG="$T/tmux.log" REALPATH="$T/real:$RP" GC_TMUX_SOCKET=
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
# cenario <nome> <título|-> <correio> <repo> <sujo 0/1> <teto de execs> <saída esperada> <status-style esperado>
cenario() {
  local nome="$1" title="$2" mail="$3" repo="$4" dirty="$5" teto="$6" want="$7" style="$8" out n b
  rm -f "$C"/* "$T/f" 2>/dev/null; : > "$T/tmux.log"
  [ "$title" != - ] && printf '%s\n' "$title" > "$C/title-ga-abc12"
  [ "$mail" != - ] && echo "$mail" > "$C/mail-$AG"
  [ "$dirty" = 1 ] && echo x > "$T/$repo/f" || rm -f "$T/$repo/f"
  : > "$FORKLOG"
  out=$(WD="$([ "$repo" = none ] && echo "" || echo "$T/$repo")" PATH="$T/shim:/nonexistent" "${SH_BIN:-/bin/sh}" "$EXE" "sess" "x.$AG" "$T" 2>"$T/err"); local rc=$?
  n=$(wc -l < "$FORKLOG" | tr -d ' ')
  chk $([ "$rc" = 0 ] && [ "$out" = "$want" ]; echo $?) "$nome: saída idêntica à de antes do corte (rc $rc) [$out]"
  chk $(grep -q "status-style $style" "$T/tmux.log"; echo $?) "$nome: a barra fica na cor esperada ($style)"
  chk $([ "$n" -le "$teto" ]; echo $?) "$nome: $n execs por tick (teto $teto)"
  b=$(grep -cxE 'cut|cat|wc|sed|awk|head|mkdir|rm' "$FORKLOG")
  chk $([ "$b" = 0 ]; echo $?) "$nome: nenhum cut/cat/wc/sed/awk/head/mkdir/rm no caminho quente (achei $b: $(grep -xE 'cut|cat|wc|sed|awk|head|mkdir|rm' "$FORKLOG" | sort | uniq -c | tr '\n' ' '))"
}
ASCII46='Barra das crews: cortar os forks por volta do crew-status.sh (~19 por 5 s) — opção 3'   # os 46 primeiros bytes são ASCII: o corte nunca cai no meio de uma letra
ACC='Revisao da selecao de criancas e das acoes deção do código-fonte e da seleção'   # o byte 46 cai no meio de «ç» (2 bytes): o iconv -c tira o meio byte da ponta
cenario ascii-quente   "$ASCII46" 3 repo 0 7 "🔔 PRECISA DE VOCÊ · ga-abc12 · Barra das crews: cortar os forks por volta do … · 📬 3 " 'bg=#c0392b,fg=#ffffff'
cenario acento-sujo    "$ACC"     3 repo 1 8 "🔔 PRECISA DE VOCÊ · ga-abc12 · Revisao da selecao de criancas e das acoes de… · 📬 3 · ✎ " 'bg=#c0392b,fg=#ffffff'
cenario curto-sem-alerta "Titulo curto" 0 repo 0 7 "ga-abc12 · Titulo curto " 'bg=#7a2e2e,fg=#f0d0d0'
cenario curto-acentuado  "Título curto" 0 repo 0 8 "ga-abc12 · Título curto " 'bg=#7a2e2e,fg=#f0d0d0'   # fora do ASCII seguro o iconv -c roda sempre (1 exec a mais), como antes
cenario sem-bead       -          0 repo-main 0 6 "— " 'bg=#7a2e2e,fg=#f0d0d0'
cenario sem-tmux       -          0 none 0 4 "— " 'bg=#7a2e2e,fg=#f0d0d0'
echo "crew-status ga-5md71do.1 forks selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]
