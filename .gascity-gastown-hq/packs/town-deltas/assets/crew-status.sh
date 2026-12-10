#!/bin/sh
# crew-status.sh — Gas City crew footer dynamic right-side content.
# Called by tmux every status-interval (~5s) via #(...). Always exits 0.
#
# Usage: crew-status.sh <session> <agent> <configdir>
#
# Prints:  [🔔 PRECISA DE VOCÊ · ] <bead-id> · <title…> [· 📬 N] [· ✎]
# and flips the whole bar to an alert color while mail is pending.
#
# DOLT-SAFETY (the Mayor's gate): the tick itself makes ZERO blocking Dolt
# calls. `bd show` (title) and `gc mail check` (mail count) run only in
# detached BACKGROUND refreshers, guarded by a per-key lock and a TTL
# (stale-while-revalidate). The tick reads local cache files + local git +
# a tmux query — all instant. So the footer never blocks and never hammers
# Dolt at 5s, even if Dolt is slow (gc mail check was measured at ~7.5s).

SESSION="$1" AGENT="$2" CONFIGDIR="$3"
[ -z "$AGENT" ] && exit 0

gcmux() { tmux ${GC_TMUX_SOCKET:+-L "$GC_TMUX_SOCKET"} "$@"; }
# Portable timeout wrapper (timeout/gtimeout/none) for the bg refreshers.
to() {
  if command -v timeout >/dev/null 2>&1; then timeout "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$@"
  else shift; "$@"; fi
}

base="${AGENT##*.}"   # ga-iklv818: nome inteiro (batista-ma/-wa/-ps dividiam a chave "batista" e trocavam o número entre si)
# ga-iklv818: cache privado do usuário (era /tmp compartilhado: outro usuário poderia plantar link/arquivo); dono conferido.
CACHE="${GC_FOOTER_CACHE:-${HOME:-/nonexistent}/.cache/gc-footer-cache}"
(umask 077; mkdir -p "$CACHE") 2>/dev/null
{ [ -d "$CACHE" ] && [ ! -L "$CACHE" ] && [ -O "$CACHE" ]; } || exit 0
now=$(date +%s)
# Build "…" and "—" from explicit bytes — appending a literal multibyte char
# directly after a $var expansion is mis-parsed by /bin/sh under some locales
# (C.UTF-8), which silently mangles the whole string. Octal printf is locale-proof.
ELL=$(printf '\342\200\246')   # …
DASH=$(printf '\342\200\224')  # —

# --- stale-while-revalidate: read cache now; refresh in background if stale ---
# maybe_refresh <key> <ttl_sec> <cmd...>  (cmd's stdout becomes the new value)
maybe_refresh() {
  key="$1"; ttl="$2"; shift 2
  cf="$CACHE/$key"; lock="$CACHE/$key.lock"
  # Drop a stale lock (a refresher that died mid-run) older than 90s (ga-iklv818: the mail refresh may run 60s).
  if [ -d "$lock" ]; then
    lm=$(stat -f %m "$lock" 2>/dev/null || echo "$now")
    [ $(( now - lm )) -gt 90 ] && rmdir "$lock" 2>/dev/null
  fi
  fresh=0
  # ga-iklv818 (10/12 13h): a TENTATIVA também conta para o TTL ($cf.tried), não só o acerto. Antes, consulta que falhava ou
  # estourava (gc mail check >60 s sob carga) não gravava nada e o tick seguinte (5 s) disparava outra: 1 consulta contínua por
  # crew, abandonos no Dolt 306 -> 641/h das 10h às 13h. Falhou: o número em cache fica (sem cache, 0) e a próxima tentativa espera o TTL.
  for _f in "$cf" "$cf.tried"; do
    [ -f "$_f" ] || continue
    m=$(stat -f %m "$_f" 2>/dev/null || echo 0)
    [ $(( now - m )) -lt "$ttl" ] && fresh=1
  done
  if [ "$fresh" -eq 0 ] && mkdir "$lock" 2>/dev/null; then
    : > "$cf.tried" 2>/dev/null
    ( tf=$(mktemp "$CACHE/$key.XXXXXX" 2>/dev/null) || { rmdir "$lock" 2>/dev/null; exit 0; }
      if "$@" > "$tf" 2>/dev/null; then mv -f "$tf" "$cf" 2>/dev/null; else rm -f "$tf"; fi
      rmdir "$lock" 2>/dev/null ) >/dev/null 2>&1 </dev/null &
  fi
}
# ga-iklv818 (gate ga-3lykciu): bd que falha ou estoura devolvia vazio por um pipe que saía 0 → o título bom em cache virava "".
# Agora: bd tem de sair 0 e o título não pode ser vazio; senão rc 1 e o cache fica.
fetch_title() { _ft=$(to 10 bd show "$1" --json 2>/dev/null) || return 1; _ft=$(printf '%s' "$_ft" | jq -r '.[0].title // empty' 2>/dev/null) || return 1; [ -n "$_ft" ] || return 1; printf '%s\n' "$_ft"; }
# ga-iklv818: prazo 60 s (cortar em 12 s deixava a consulta abandonada no Dolt). `gc mail check` sai 0 com "<N> unread…" quando
# há correio e 1 com saída VAZIA quando a caixa está vazia (o caso normal, documentado no --help) → 0. Qualquer outro desfecho
# (rc 1 com texto no stdout OU no stderr, rc>1, estouro 124, primeira palavra que não é número) é falha: rc 1 e o cache NÃO é trocado.
fetch_mail()  {
  # gc sai 1 também em ERRO (mensagem no stderr, stdout vazio — gate ga-3lykciu): só é caixa vazia com stdout E stderr vazios
  _fe=$(mktemp "$CACHE/mail-err.XXXXXX" 2>/dev/null) || return 1
  _fm=$(to 60 gc mail check "$1" 2>"$_fe"); _rc=$?
  # as linhas 'warning: …' que o gc imprime em TODA chamada (packs editados no disco) não são erro (gate ga-iklv818 tentativa 3)
  _fes=$(grep -v '^warning:' "$_fe" 2>/dev/null | tr -d '[:space:]'); rm -f "$_fe"
  if [ "$_rc" = 1 ] && [ -z "$(printf '%s' "$_fm" | tr -d '[:space:]')" ] && [ -z "$_fes" ]; then echo 0; return 0; fi
  [ "$_rc" = 0 ] || return 1
  _fm=$(printf '%s\n' "$_fm" | awk 'NR==1{print $1; exit}')
  case "$_fm" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$_fm"
}

# --- crew color (local file, no Dolt) — re-read for the alert flip ---
CONF="$CONFIGDIR/assets/crew-theme.conf"
tbase="${base%%-*}"   # o tema (crew-theme.conf, crew-theme.sh) usa o nome CURTO: batista-wa → batista (gate ga-2isfytj); a chave do cache segue com o nome inteiro
cline=$(awk -F'|' -v a="$tbase" '/^#/{next} tolower($1)==tolower(a){print; exit}' "$CONF" 2>/dev/null)
bg=$(printf '%s' "$cline" | cut -d'|' -f3); fg=$(printf '%s' "$cline" | cut -d'|' -f4)
[ -z "$bg" ] && { bg="#4a5568"; fg="#e0e0e0"; }

# --- work_dir = pane cwd (local tmux query, no Dolt) ---
wd=$(gcmux display-message -p -t "$SESSION" '#{pane_current_path}' 2>/dev/null)

# --- active bead from branch name (custo zero, sem Dolt) ---
bead=""; title=""
if [ -n "$wd" ]; then
  branch=$(git -C "$wd" branch --show-current 2>/dev/null)
  bead=$(printf '%s' "$branch" | sed -n 's#.*/\([a-z][a-z]*-[a-z0-9][a-z0-9]*\)$#\1#p')
fi

# --- title: read cache instantly; refresh in bg (TTL 120s) ---
if [ -n "$bead" ]; then
  maybe_refresh "title-$bead" 120 fetch_title "$bead"
  title=$(cat "$CACHE/title-$bead" 2>/dev/null)
fi

# --- mail: read cache instantly; refresh in bg (TTL 300s; ga-iklv818: 25 s fazia ~20 gc mail check/min com 8 crews) ---
maybe_refresh "mail-$base" 300 fetch_mail "$AGENT"
m=$(cat "$CACHE/mail-$base" 2>/dev/null)
case "$m" in ''|*[!0-9]*) m=0 ;; esac

# --- dirty branch (local git, no Dolt) ---
dirty=""
if [ -n "$wd" ] && [ -n "$(git -C "$wd" status --porcelain 2>/dev/null | head -1)" ]; then
  dirty=" · ✎"
fi

# --- alert flip: whole bar -> alert red while mail is pending ---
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
    short=$(printf '%.46s' "$title" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null)
    [ "$(printf '%s' "$title" | wc -c)" -gt 46 ] && short="$short$ELL"
    out="$out · $short"
  fi
else
  out="$out$DASH"
fi
[ "$m" -gt 0 ] 2>/dev/null && out="$out · 📬 $m"
out="$out$dirty"

printf '%s ' "$out"
exit 0
