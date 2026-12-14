#!/bin/sh
# crew-status.sh — Gas City crew footer dynamic right-side content.
# Called by tmux every status-interval (~5s) via #(...). Always exits 0.
#
# Usage: crew-status.sh <session> <agent> <configdir>
#
# Prints:  [🔔 PRECISA DE VOCÊ · ] <bead-id> · <title…> [· 📬 N[?]] [· ✎]
# and flips the whole bar to an alert color while mail is pending.
#
# DOLT-SAFETY (the Mayor's gate): the tick itself makes ZERO blocking Dolt
# calls. `bd show` (title) and `gc mail check` (mail count) run only in
# detached BACKGROUND refreshers, guarded by a per-key lock and a TTL
# (stale-while-revalidate). The tick reads local cache files + local git +
# a tmux query — all instant. So the footer never blocks, even if Dolt is
# slow (gc mail check was measured at ~7.5s). Dolt sees at most ONE refresh
# per key at a time (the lock), every call has a hard deadline (gc 60 s, bd
# 10 s, +5 s to kill what ignores TERM), an answer is reused for its TTL
# (mail 300 s, title 120 s) and an ATTEMPT, failed or not, also waits that TTL
# before the next one (the .tried stamp, ga-iklv818): a failed refresh keeps the
# old cache and never makes 1 call per 5 s tick. A mail count older than 2×TTL
# (gc failing, or the refresh not back yet) is shown as '📬 N?'. With no count at all, '📬 ?' says the last attempt failed or its refresher
# died (ga-nppi7iv); a cache/stamp dated in the future (clock stepped back) is never "fresh", and a cache so dated also gets the '?'.
#
# FORK BUDGET (ga-5md71do.1): a hot tick (caches fresh) execs only date + 2 stat + 2 tmux + 2 git (+1 iconv when the shown text has a byte outside
# plain ASCII) = 7, was 21; everything else is shell builtins (read/case/parameter expansion), and crew-status-ga-5md71do-forks.selftest.sh locks
# the ceiling and the list of commands that must NOT come back (cut, cat, wc, sed, awk, head, mkdir, rm). Before adding a command here, read it.

SESSION="$1" AGENT="$2" CONFIGDIR="$3"
[ -z "$AGENT" ] && exit 0

gcmux() { tmux ${GC_TMUX_SOCKET:+-L "$GC_TMUX_SOCKET"} "$@"; }
# Deadline wrapper for the bg refreshers: `to <secs> <cmd...>`, needs timeout or gtimeout (coreutils); -k 5 also kills what ignores TERM.
# Without either there is no way to bound the call, so it does NOT run (rc 127 = the refresh failed, the cache stays): a gc that never
# ends would outlive the 90 s stale-lock drop, a second refresher would start, and the first one's rmdir would free the second's lock.
to() {
  if command -v timeout >/dev/null 2>&1; then timeout -k 5 "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout -k 5 "$@"
  else return 127; fi
}
# mtime of a file in seconds, left in $MT (no $(...): that was a subshell fork per call). Two stat flavours: GNU (`-c %Y`; there `stat -f` is
# "filesystem" and prints junk) and BSD/macOS (the mini: no -c, answers `-f %m`). ga-5md71do.1: the flavour that answered is remembered in
# $STATF, so the next call asks the right one first (before: on the mini every call forked a `stat -c` that always failed, then `stat -f`).
# bash (the mini's sh) sets OSTYPE, so there the first try is already BSD; elsewhere the first try is GNU, as before. A flavour that answers
# junk (a GNU stat run as `-f %m`) is not a number: it falls through to the other one.
# vazio/falhou/ilegível (nenhuma forma do stat respondeu com número) → MT='' e cada chamador diz o que '' vale
STATF=""; case "${OSTYPE:-}" in darwin*) STATF=bsd ;; esac
mtime() {
  MT=""
  if [ "$STATF" = bsd ]; then
    MT=$(stat -f %m "$1" 2>/dev/null) || MT=""
    case "$MT" in ''|*[!0-9]*) MT=$(stat -c %Y "$1" 2>/dev/null) || MT=""; case "$MT" in ''|*[!0-9]*) MT="" ;; *) STATF=gnu ;; esac ;; esac
  else
    MT=$(stat -c %Y "$1" 2>/dev/null) || MT=""
    case "$MT" in ''|*[!0-9]*) MT=$(stat -f %m "$1" 2>/dev/null) || MT=""; case "$MT" in ''|*[!0-9]*) MT="" ;; *) STATF=bsd ;; esac ;; esac
  fi
}

base="${AGENT##*.}"   # ga-iklv818: nome inteiro (batista-ma/-wa/-ps dividiam a chave "batista" e trocavam o número entre si)
# ga-iklv818: cache privado do usuário (era /tmp compartilhado: outro usuário poderia plantar link/arquivo); dono conferido.
CACHE="${GC_FOOTER_CACHE:-${HOME:-/nonexistent}/.cache/gc-footer-cache}"
# ga-5md71do.1: o diretório já existe em 99,9% das voltas; o subshell + mkdir só rodam quando falta (vazio → cria; falhou → o teste abaixo sai 0)
[ -d "$CACHE" ] || (umask 077; mkdir -p "$CACHE") 2>/dev/null
{ [ -d "$CACHE" ] && [ ! -L "$CACHE" ] && [ -O "$CACHE" ]; } || exit 0
now=$(date +%s)
MAIL_TTL=300   # correio: consulta no máximo 1x a cada 5 min, tenha dado certo ou não (a tentativa conta: $cf.tried)
LOCK_MAX=90    # trinco de refresher mais velho que isto é de refresher morto (o refresh mais longo é o gc: 60 s + 5 s do -k); o carimbo .tried sem cache e sem trinco vale o mesmo
# "…" and "—": standalone single-quoted assignments (a literal multibyte char appended directly after a $var expansion is mis-parsed by /bin/sh
# under some locales (C.UTF-8) and mangles the whole string; here no expansion touches them, and they are only ever concatenated as WHOLE variables).
# ga-5md71do.1: was `$(printf '\342\200\246')`, a subshell fork each, every tick.
ELL='…'
DASH='—'

# --- stale-while-revalidate: read cache now; refresh in background if stale ---
# maybe_refresh <key> <ttl_sec> <cmd...>  (cmd's stdout becomes the new value)
# Quem espera: o cache novo (acerto) e o carimbo $key.tried (tentativa, acerto ou não; ga-iklv818) seguram o refresh por $ttl s.
# ga-z4oexn5: cmd que sai ≠ 0 (ou um mv que falha) deixa o cache como está e grava o marcador $key.fail ("a última tentativa falhou": a barra
# mostra '📬 ?' quando não há número em cache); sucesso apaga o marcador. O marcador NÃO segura nada: quem segura é o $key.tried. O refresh que
# começa também varre os temporários tmp.* com mais de 10 min (resto de um refresher morto por kill -9).
maybe_refresh() {
  key="$1"; ttl="$2"; shift 2
  cf="$CACHE/$key"; lock="$CACHE/$key.lock"; ff="$CACHE/$key.fail"
  CFMT=""   # ga-5md71do.1: o mtime do cache lido logo abaixo fica aqui para a barra não pedir o mesmo stat de novo
  # Drop a stale lock (a refresher that died mid-run) older than $LOCK_MAX s: o refresh mais longo é o gc, 60 s + 5 s do -k (ga-iklv818, ga-z4oexn5).
  # ga-nppi7iv: trinco datado mais de $LOCK_MAX s À FRENTE (o relógio voltou, o refresher morreu) também cai: idade negativa não é «recente», senão o
  # trinco travava todo refresh até o relógio alcançá-lo. Avanço pequeno (acerto de relógio) fica: pode ser de um refresher vivo.
  if [ -d "$lock" ]; then
    # vazio/ilegível → lm=$now (idade 0: o trinco fica e a próxima volta tenta de novo)
    mtime "$lock"; lm=${MT:-$now}
    { [ $(( now - lm )) -gt "$LOCK_MAX" ] || [ $(( lm - now )) -gt "$LOCK_MAX" ]; } && rmdir "$lock" 2>/dev/null
  fi
  fresh=0
  # ga-nppi7iv: idade NEGATIVA (cache ou carimbo datado no futuro: o relógio voltou) não vale «fresco» e não segura o refresh; o refresh que roda
  # regrava o carimbo com a data de agora (e o cache, se der certo) e, para o cache assim datado, a barra põe '?' na contagem enquanto isso (abaixo).
  if [ -f "$cf" ]; then
    # vazio/ilegível → m=0 (velho: refaz)
    mtime "$cf"; CFMT=$MT; m=${MT:-0}
    [ $(( now - m )) -ge 0 ] && [ $(( now - m )) -lt "$ttl" ] && fresh=1
  fi
  # ga-iklv818 (10/12 13h): a TENTATIVA também conta para o TTL ($cf.tried), não só o acerto. Antes, consulta que falhava ou
  # estourava (gc mail check >60 s sob carga) não gravava nada e o tick seguinte (5 s) disparava outra: 1 consulta contínua por
  # crew, abandonos no Dolt 306 -> 641/h das 10h às 13h. Falhou: o número em cache fica (sem cache, 0) e a próxima tentativa espera o TTL.
  if [ "$fresh" -eq 0 ] && [ -f "$cf.tried" ]; then
    # vazio/ilegível → tm=$now (tentativa recém-feita: espera, não martela o Dolt)
    mtime "$cf.tried"; tm=${MT:-$now}
    [ $(( now - tm )) -ge 0 ] && [ $(( now - tm )) -lt "$ttl" ] && fresh=1
  fi
  if [ "$fresh" -eq 0 ] && mkdir "$lock" 2>/dev/null; then
    # ga-f5878ll: TODO marcador que este script grava (.tried, .fail) usa printf, nunca ':' — ':' é builtin especial e o redirecionamento que falha MATA o sh
    # (aqui, o shell principal: a barra inteira sairia vazia, com o trinco de pé). Com printf só o próprio printf falha; o '2>/dev/null' vem ANTES do '>' para
    # que a mensagem do redirecionamento que falha também suma. Marcador que não grava: .tried → o TTL não segura e o próximo tick tenta (o trinco segura).
    printf '' 2>/dev/null > "$cf.tried"
    ( find "$CACHE" -maxdepth 1 -type f -name 'tmp.*' -mmin +10 -exec rm -f {} + 2>/dev/null
      # ga-nppi7iv: sem temporário não há como tentar: grava o marcador .fail (sem cache, a barra diz '📬 ?' em vez de calar) e solta o trinco. printf, não ':':
      # se o diretório não aceita nem o marcador, o redirecionamento que falha MATA o sh (':' é builtin especial) e o trinco ficaria; aqui só falha o printf.
      tf=$(mktemp "$CACHE/tmp.$key.XXXXXX" 2>/dev/null) || { printf '' 2>/dev/null > "$ff"; rmdir "$lock" 2>/dev/null; exit 0; }
      # ga-f5878ll: o mesmo no ramo em que o gc falhou: o .fail que não grava não pode matar o refresher antes do rmdir (o trinco ficaria até o LOCK_MAX)
      if "$@" > "$tf" 2>/dev/null && mv -f "$tf" "$cf" 2>/dev/null; then rm -f "$ff"; else rm -f "$tf"; printf '' 2>/dev/null > "$ff"; fi
      rmdir "$lock" 2>/dev/null ) >/dev/null 2>&1 </dev/null &
  fi
}
# ga-iklv818 (gate ga-3lykciu): bd que falha ou estoura devolvia vazio por um pipe que saía 0 → o título bom em cache virava "".
# Agora: bd tem de sair 0 e o título não pode ser vazio; senão rc 1 e o cache fica.
fetch_title() { _ft=$(to 10 bd show "$1" --json 2>/dev/null) || return 1; _ft=$(printf '%s' "$_ft" | jq -r '.[0].title // empty' 2>/dev/null) || return 1; [ -n "$_ft" ] || return 1; printf '%s\n' "$_ft"; }
# ga-iklv818: prazo 60 s (cortar em 12 s deixava a consulta abandonada no Dolt). `gc mail check` sai 0 com "<N> unread…" quando
# há correio e 1 com saída VAZIA quando a caixa está vazia (o caso normal, documentado no --help) → 0. Qualquer outro desfecho
# (rc 1 com texto no stdout OU no stderr, rc>1, estouro 124, primeira palavra que não é número) é falha: rc 1 e o cache NÃO é trocado.
# ga-z4oexn5: o gc real avisa 'warning: builtin pack "<nome>" …' no stderr (pack editado no disco; medido no mini em 10/12 com a caixa vazia:
# rc 1, stdout vazio, 3 linhas, todas assim); só essas linhas são ignoradas: qualquer OUTRA, mesmo escrita 'warning: …', é erro e não é caixa vazia.
fetch_mail()  {
  # gc sai 1 também em ERRO (mensagem no stderr, stdout vazio — gate ga-3lykciu): só é caixa vazia com stdout E stderr vazios
  _fe=$(mktemp "$CACHE/tmp.mail-err.XXXXXX" 2>/dev/null) || return 1
  _fm=$(to 60 gc mail check "$1" 2>"$_fe"); _rc=$?
  # vazio → o stderr sem as linhas do pack está limpo (com rc 1 e stdout vazio é caixa vazia); falhou/ilegível (grep rc ≥ 2) → falha, o cache fica
  _fes=$(grep -v '^warning: builtin pack' "$_fe" 2>/dev/null); _gr=$?
  rm -f "$_fe"
  [ "$_gr" -le 1 ] || return 1
  _fes=$(printf '%s' "$_fes" | tr -d '[:space:]')
  if [ "$_rc" = 1 ] && [ -z "$(printf '%s' "$_fm" | tr -d '[:space:]')" ] && [ -z "$_fes" ]; then echo 0; return 0; fi
  [ "$_rc" = 0 ] || return 1
  _fm=$(printf '%s\n' "$_fm" | awk 'NR==1{print $1; exit}')
  case "$_fm" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$_fm"
}

# --- crew color (local file, no Dolt) — re-read for the alert flip ---
CONF="$CONFIGDIR/assets/crew-theme.conf"
tbase="${base%%-*}"   # o tema (crew-theme.conf, crew-theme.sh) usa o nome CURTO: batista-wa → batista (gate ga-2isfytj); a chave do cache segue com o nome inteiro
# ga-5md71do.1: era awk + 2x (printf | cut) = 7 processos por volta. Agora o tema é lido com `read` (zero processos). O `tolower` do awk só muda o
# resultado se algum nome (do tema ou da crew) tem letra que não é [a-z0-9._-]; nesse caso, e só nele, vale o awk de antes, exatamente.
# vazio (sem linha da crew no tema) → cores padrão; falhou/ilegível (tema que não abre) → cores padrão
SAFE='abcdefghijklmnopqrstuvwxyz0123456789._-'
# ASCII que o corte de 46 bytes nunca deixa pela metade (lista explícita, sem faixa [a-z]: faixa depende do locale); o '-' fica por último de propósito
ASCII_OK='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:;()/_~+=?!#@&%-'
bg=""; fg=""; _hit=0; _plain=1
case "$tbase" in *[!"$SAFE"]*) _plain=0 ;; esac
if [ "$_plain" = 1 ] && [ -r "$CONF" ]; then
  while IFS='|' read -r _n _e _b _f _x || [ -n "$_n" ]; do
    case "$_n" in '#'*) continue ;; esac
    case "$_n" in *[!"$SAFE"]*) _plain=0; break ;; esac
    if [ "$_hit" = 0 ] && [ "$_n" = "$tbase" ]; then _hit=1; bg=$_b; fg=$_f; fi
  done < "$CONF"
fi
if [ "$_plain" = 0 ]; then
  cline=$(awk -F'|' -v a="$tbase" '/^#/{next} tolower($1)==tolower(a){print $3 "|" $4; exit}' "$CONF" 2>/dev/null)
  bg=${cline%%|*}; fg=${cline#*|}; [ -n "$cline" ] || { bg=""; fg=""; }
fi
[ -z "$bg" ] && { bg="#4a5568"; fg="#e0e0e0"; }

# --- work_dir = pane cwd (local tmux query, no Dolt) ---
# ga-5md71do.1: tmux direto, sem a função gcmux: `$(gcmux …)` forkava um subshell só para a função chamar o tmux
wd=$(tmux ${GC_TMUX_SOCKET:+-L "$GC_TMUX_SOCKET"} display-message -p -t "$SESSION" '#{pane_current_path}' 2>/dev/null)

# --- active bead from branch name (custo zero, sem Dolt) ---
bead=""; title=""
if [ -n "$wd" ]; then
  branch=$(git -C "$wd" branch --show-current 2>/dev/null)
  # ga-5md71do.1: era `printf | sed -n 's#.*/\([a-z][a-z]*-[a-z0-9][a-z0-9]*\)$#\1#p'` (2 processos). Mesma regra em case: o id é o que vem depois da
  # última '/' (a classe não tem '/'), com UM hífen: letras minúsculas, '-', minúsculas ou dígitos. Vazio (sem branch, detached, sem id) → sem bead.
  case "$branch" in
    */*)
      _id=${branch##*/}
      case "$_id" in
        *-*)
          _w=${_id%%-*}; _r=${_id#*-}
          case "$_w" in ''|*[!abcdefghijklmnopqrstuvwxyz]*) ;; *)
            case "$_r" in ''|*[!abcdefghijklmnopqrstuvwxyz0123456789]*) ;; *) bead=$_id ;; esac ;;
          esac ;;
      esac ;;
  esac
fi

# --- title: read cache instantly; refresh in bg (TTL 120s) ---
if [ -n "$bead" ]; then
  maybe_refresh "title-$bead" 120 fetch_title "$bead"
  # ga-5md71do.1: era `$(cat …)`. vazio (arquivo sem texto) → título vazio, a barra só mostra o id; falhou/ilegível (não abre) → o mesmo, título vazio.
  # Só a 1ª linha (o refresher grava uma): `read -r` com IFS vazio não corta espaço nem barra invertida.
  title=""; IFS= read -r title 2>/dev/null < "$CACHE/title-$bead" || true
fi

# --- mail: read cache instantly; refresh in bg (MAIL_TTL 300s; ga-iklv818: 25 s fazia ~20 gc mail check/min com 8 crews) ---
maybe_refresh "mail-$base" "$MAIL_TTL" fetch_mail "$AGENT"
# ga-z4oexn5: contagem velha ou desconhecida não parece fresca. Sem cache → m=0, e '?' só se a última tentativa falhou (senão é a 1ª volta ou o
# refresh ainda está rodando). Com cache: '?' se o texto não é número, se a idade passa de 2×MAIL_TTL, se a idade é NEGATIVA (data no futuro: o
# relógio voltou, ga-nppi7iv) ou se a idade não foi lida.
# ga-nppi7iv: sem cache e sem .fail, o carimbo .tried com mais de $LOCK_MAX s e SEM trinco vivo é de um refresher que morreu antes de gravar
# qualquer coisa (kill -9, reboot): '?', não o silêncio de «sem correio». Carimbo mais novo, ou com o trinco de pé, é refresher começando/rodando.
mf="$CACHE/mail-$base"; m=0; unk=0
if [ -f "$mf" ]; then
  # vazio (arquivo sem texto) → m=0 e '?'; falhou/ilegível (cat falhou, texto que não é número) → m=0 e '?': nunca vale "sem correio"
  # ga-5md71do.1: era `$(cat …)`; agora `read` (sem processo). Texto depois da 1ª linha (cache com mais de uma linha; linhas em branco no fim não
  # contam, como no `$(cat)`) deixa o valor fora de [0-9]: '?', como antes, nunca um número aceito só por ser a 1ª linha.
  m=""; _x=""
  { IFS= read -r m || true; while IFS= read -r _l || [ -n "$_l" ]; do _x="$_x$_l"; done; } 2>/dev/null < "$mf"
  [ -n "$_x" ] && m="$m+"
  case "$m" in ''|*[!0-9]*) m=0; unk=1 ;; esac
  # vazio/ilegível (mtime não lido) → idade desconhecida, '?'. O mtime do cache já foi lido no maybe_refresh (CFMT, o mesmo arquivo): só
  # se ele não leu (o refresher criou o arquivo entre a leitura e agora) pede de novo, e aí o '' vale '?' como antes.
  cm=$CFMT; [ -n "$cm" ] || { mtime "$mf"; cm=$MT; }
  if [ -z "$cm" ] || [ $(( now - cm )) -gt $(( 2 * MAIL_TTL )) ] || [ $(( now - cm )) -lt 0 ]; then unk=1; fi
elif [ -f "$mf.fail" ]; then unk=1
elif [ -f "$mf.tried" ] && [ ! -d "$mf.lock" ]; then
  # vazio/ilegível (mtime do carimbo não lido) → não dá para dizer que o refresher está vivo: '?'; idade negativa também é desconhecida: '?'
  mtime "$mf.tried"; tt=$MT
  if [ -z "$tt" ] || [ $(( now - tt )) -gt "$LOCK_MAX" ] || [ $(( now - tt )) -lt 0 ]; then unk=1; fi
fi

# --- dirty branch (local git, no Dolt) ---
dirty=""
# ga-5md71do.1: sem `| head -1` (um processo a menos): a saída do status vai para uma variável; vazio → limpo; falhou (git sai ≠ 0 sem texto) → limpo, como antes
if [ -n "$wd" ]; then
  _st=$(git -C "$wd" status --porcelain 2>/dev/null)
  [ -n "$_st" ] && dirty=" · ✎"
fi

# --- alert flip: whole bar -> alert red while mail is pending (a contagem velha > 0 mantém o alerta: o '?' diz que pode estar desatualizada) ---
if [ "$m" -gt 0 ] 2>/dev/null; then
  gcmux set-option -t "$SESSION" status-style "bg=#c0392b,fg=#ffffff" 2>/dev/null
else
  gcmux set-option -t "$SESSION" status-style "bg=$bg,fg=$fg" 2>/dev/null
fi

# --- compose right-side string (iconv -c strips any mid-multibyte cut) ---
out=""
[ "$m" -gt 0 ] 2>/dev/null && out="🔔 PRECISA DE VOCÊ · "
if [ -n "$bead" ]; then
  out="$out$bead"
  if [ -n "$title" ]; then
    # ga-5md71do.1: era `printf | iconv` + `printf | wc -c` (3 processos). O corte em 46 BYTES é o mesmo printf (builtin); título mais longo que 46 bytes é
    # o que difere do corte (era `wc -c > 46`); o iconv só roda se o corte tem byte fora do ASCII seguro (um corte no meio de uma letra acentuada).
    short=$(printf '%.46s' "$title")
    [ "$short" != "$title" ] && _cut=1 || _cut=0
    case "$short" in *[!"$ASCII_OK"]*) short=$(printf '%s' "$short" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null) ;; esac
    [ "$_cut" = 1 ] && short="$short$ELL"
    out="$out · $short"
  fi
else
  out="$out$DASH"
fi
q=""; [ "$unk" -eq 1 ] && q="?"
if [ "$m" -gt 0 ] 2>/dev/null; then out="$out · 📬 $m$q"
elif [ "$unk" -eq 1 ]; then out="$out · 📬 ?"
fi
out="$out$dirty"

printf '%s ' "$out"
exit 0
