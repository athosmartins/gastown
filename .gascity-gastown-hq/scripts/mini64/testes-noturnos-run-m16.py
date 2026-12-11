#!/usr/bin/env python3
"""testes-noturnos-run-m16.py — UM lote da suíte noturna do WA, executado no mini 16 em vez do mini 64 (ga-c5qhbcz).

## Contents
  Por que · Contrato · O que faz · Fail-closed · Ambiente

POR QUE: a noite inteira rodava no 64 (8 processos, teto de 16 GB) junto da produção, que ali tem load 110-130 de madrugada: 11 de 13 lotes estouravam prazo ou orçamento (relatório de 12/10). O 16 fica ocioso à noite
  (o Pilot só manda construção code-only para ele). O orquestrador (hetzner-nightly-tests.sh: lotes, orçamento, relatório, comparação, confirmadas) CONTINUA no 64, sem alteração; só o PYTEST de cada lote vai para o 16.

CONTRATO: o mesmo do testes-noturnos-run.py (é o HZN_RUN do nightly): `RUN --host H --repo wa --dir ARVORE -- ARGS`, com HETZNER_ISOLATE=1 e MBP_RUN_TIMEOUT_S=<prazo do lote em s>. A saída é a do runner REAL no 16
  (as linhas GTN-ISO / GTN-CAP / GTN-PEAK / GTN-FAIL e o resumo do pytest), mais linhas `GTN-M16: ...` deste wrapper; o exit é o do runner (0/1 rodou, 97 não rodou, 124 prazo, 137 teto de RSS, 143 SIGTERM).
  Este wrapper NUNCA escreve GTN-ISO nem GTN-CAP: a prova de isolamento e de teto vem só do runner que rodou no 16 (sem ela o nightly descarta o lote como «sem prova»).

O QUE FAZ: UMA sessão ssh com o 16 dura o lote inteiro e é a DONA da trava (um lote por vez no 16; dono = o shell de lá; registro `pid início` em run.lock/pid): (1) ela cria a pasta de trabalho, lê disco livre e venv do WA e TOMA A
  TRAVA, antes de qualquer rsync (o espelho é compartilhado: com a trava tomada depois, um 2º lote no vão trocava a árvore sob o 1º); (2) com a sessão aberta, rsync da ÁRVORE do lote para o espelho persistente do 16 (`--delete`: o
  espelho é a árvore, nem mais nem menos; só o que mudou trafega nos lotes seguintes) e do pacote do runner (o runner, gtn_fastcollect, gtn_stable_ids e o quality-gate-guard, com o mesmo layout relativo: o runner acha os irmãos pelo
  próprio caminho); (3) `go <prazo restante>` pelo stdin da MESMA sessão, que roda o runner com o teto de memória/CPU afinado para o 16 (T64_* abaixo) e solta a trava ao fim. Se o 64 some ou a conexão cai antes do `go`, o stdin fecha e a
  trava solta na hora (no pior caso, em GO_WAIT s, o teto do `read` de lá).

FAIL-CLOSED: qualquer coisa que impeça o lote de começar COMPLETO (ssh, rsync, disco baixo, venv ausente, preflight ilegível, link que cai no meio) sai 98 com a razão na ÚLTIMA linha (o nightly a mostra) → «não rodou»,
  resultado descartado, nova tentativa; nunca verde. Erro inesperado do próprio wrapper (ssh/rsync ausente, bug) também sai 98, nunca o exit 1 de um traceback. 16 ocupado (dono vivo da trava, runner dele ainda vivo mesmo com o shell morto, ou dono que não se prova morto) → 95 (o nightly espera sem gastar tentativa); pid reaproveitado depois de um reboot do 16 NÃO é dono (o registro leva a hora de início; só um registro de antes do conserto, sem ela, ainda lê «vivo»). Prazo estourado antes de começar o pytest → 124. Não há fallback para o 64:
  a chave de voltar ao 64 é o arquivo `$CITY/.gc/testes-noturnos-local.on` (lida pelo testes-noturnos.sh, não por aqui).

AMBIENTE (todos opcionais): T64M16_SSH (athos@athoss-mac-mini-16.local) · T64M16_SSH_BIN (ssh) · T64M16_RSYNC_BIN (rsync) · T64M16_WA_REPO (/Users/athos/gt/whatsapp_automation: o venv vem dele) · T64M16_STAGE (pasta relativa à HOME do 16, nunca a própria HOME;
  .cache/m64n-m16) · T64M16_MIN_DISK_MB (6144) · T64M16_RESERVE_MB (2560) · T64M16_CEIL_MAX_MB (10240) · T64M16_BASE_MB (2048) · T64M16_PERWORKER_MB (1200) · T64M16_MAX_WORKERS (6) · T64M16_RETRY_S (5: espera, 0 a 600, entre as 3 tentativas do preflight) · T64M16_PRE_WAIT_S (90: quanto esperar a resposta do preflight de cada tentativa) · T64M16_CPU_RESERVE (2): viram
  T64_RESERVE_MB, T64_CEIL_MAX_MB, T64_BASE_MB, T64_PERWORKER_MB, T64_MAX_WORKERS, T64_CPU_RESERVE do runner (mesma conta: workers = min((teto-base)/porworker, máx, ncpu-reserva), teto = min(livre-reserva, teto-máx)).
"""
import os
import re
import select
import shlex
import signal
import subprocess
import sys
import time

E = os.environ
HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.realpath(os.path.join(HERE, "..", ".."))   # a raiz do HQ: o layout relativo do pacote vem dela
BUNDLE = [   # tudo o que o runner lê dos irmãos (ver GUARD/PLUGIN/FASTCOLLECT em testes-noturnos-run.py)
    "scripts/mini64/testes-noturnos-run.py",
    "scripts/mini64/gtn_fastcollect.py",
    "scripts/gtn_stable_ids.py",
    "packs/town-deltas/assets/quality-gate-guard.sh",
]
SSH_OPTS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=4"]
REMOTE_PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"   # o ssh não interativo do 16 não traz /opt/homebrew/bin
TREE_RSYNC_MAX, BUNDLE_RSYNC_MAX = 900, 120   # tetos (s) dos 2 rsyncs; o `read` do `go` no 16 espera a soma + folga
GO_WAIT = TREE_RSYNC_MAX + BUNDLE_RSYNC_MAX + 180
PRE_LINE = re.compile(r"^GTN-M16-PRE .*\n", re.M)
PRE_OK = re.compile(r"^GTN-M16-PRE free_mb=([0-9]+) lock=(mine|busy) py=(ok|falta) owner=([0-9?]+)$", re.M)

CHILD = None   # o processo (grupo) em curso: o SIGTERM da order o derruba
SESS = None    # a sessão ssh dona da trava no 16 (e que depois roda o lote): o SIGTERM e o die() a derrubam também


def say(msg):
    print("GTN-M16: " + msg, flush=True)


def die(rc, msg):
    drop_session()   # fecha a sessão do 16 antes de sair: o EOF faz o shell de lá soltar a trava (a mensagem abaixo segue sendo a ÚLTIMA linha da saída, o que o nightly mostra como motivo)
    say(msg)
    sys.exit(rc)


def drop_session(grace=3):
    """Encerra a sessão do 16. Stdin fechado = o shell de lá lê EOF, sai e o trap solta a trava; só se ela não sair em `grace` s (ssh sem resposta) ou com grace=0 o grupo é morto."""
    global SESS
    p, SESS = SESS, None
    if p is None or p.poll() is not None:
        return
    try:
        p.stdin.close()
    except OSError:
        pass
    if grace:
        try:
            p.wait(timeout=grace)
            return
        except subprocess.TimeoutExpired:
            pass
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except OSError:
        pass
    p.wait()


def on_term(_sig, _frm):
    for p in (CHILD, SESS):
        if p is not None:
            try:
                os.killpg(p.pid, signal.SIGTERM)
            except OSError:
                pass
    die(143, "SIGTERM: o lote foi interrompido no 64 (o runner no 16 acaba no prazo dele e solta a trava)")


def num(name, default):
    v = E.get(name, default)
    if not re.fullmatch(r"[0-9]+", v) or int(v) <= 0:
        die(97, "uso invalido: %s=%r não é um inteiro positivo" % (name, v))
    return int(v)


def run(cmd, timeout, capture=False):
    """Roda cmd num grupo próprio, com prazo. Devolve (rc, saída|None); rc None = prazo estourado (o grupo foi morto).
    Saída capturada vazia/ilegível é problema de quem lê: aqui só se devolve o que veio."""
    global CHILD
    CHILD = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if capture else None,
                             stderr=subprocess.STDOUT if capture else None, start_new_session=True, universal_newlines=True)
    try:
        out, _ = CHILD.communicate(timeout=timeout)
        return CHILD.returncode, out
    except subprocess.TimeoutExpired:
        try:
            os.killpg(CHILD.pid, signal.SIGKILL)
        except OSError:
            pass
        CHILD.communicate()
        return None, None
    finally:
        CHILD = None


def open_session(cmd):
    """Abre a sessão ssh dona da trava. O stdin é o canal de controle (o `go`); o stderr entra no stdout: o erro do ssh vai para a mensagem do preflight e, no lote, a saída do runner chega na ordem em que saiu."""
    global SESS
    SESS = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    return SESS


def pump(p, deadline, until=None, echo=False):
    """Lê a saída da sessão `p` até o EOF, até `until(texto)` ser verdadeiro ou até o prazo. Devolve (texto, 'eof'|'achou'|'prazo'); echo=True repassa o que chega à saída deste wrapper (a do runner) e não guarda o texto.
    Leitura de fd cru: um select sobre o arquivo com buffer do Python deixaria linhas que já chegaram paradas no buffer."""
    fd, buf = p.stdout.fileno(), b""
    while True:
        text = buf.decode("utf-8", "replace")
        if until is not None and until(text):
            return text, "achou"
        wait = deadline - time.monotonic()
        if wait <= 0:
            return text, "prazo"
        if not select.select([fd], [], [], wait)[0]:
            continue
        # vazio (EOF: a sessão acabou) → 'eof' e quem chamou lê o exit dela; falhou/ilegível (erro de leitura do pipe) → o OSError sobe ao guarda do __main__ = 98 «o lote não rodou»
        chunk = os.read(fd, 65536)
        if not chunk:
            return text, "eof"
        if echo:
            sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()
        else:
            buf += chunk


def reap(p, t=10):
    """O exit da sessão que já deu EOF; None = não saiu em `t` s (quem chamou trata como sem resposta)."""
    try:
        return p.wait(timeout=t)
    except subprocess.TimeoutExpired:
        return None


def need_session(when):
    if SESS is None or SESS.poll() is not None:
        die(98, "a sessão ssh do 16 acabou %s: a trava deixou de valer e o lote não rodou" % when)


# A SESSÃO NO 16 (bash 3.2 do macOS, userland BSD: nada de GNU). O gabarito é formatado com `%` do Python: o `%%` do shell se escreve `%%%%` aqui (escrito `%%` ele sai `%`, que é outro operador, em silêncio; o caso J0 de `testes-noturnos-run-m16-janelas.selftest.sh` confere o texto renderizado). O que cada leitura faz no vazio e na falha:
#   · mkdir -p / df: vazio ou falhou → `GTN-M16-PRE erro=…` e sai 0 (o 64 lê «preflight ilegível» = 98, não rodou); venv ausente → py=falta (o 64 sai 98 com a razão)
#   · `ps -o lstart=` de mim mesmo: vazio → erro=ps (sem a minha hora de início ninguém prova que estou vivo: não pego a trava às cegas)
#   · registro run.lock/pid (`pid início`), lido UMA vez (`cat`): o pid, o início e o `jrec` que a remoção da órfã compara saem DESSA cópia, nunca de uma 2ª leitura do arquivo (se a pasta trocasse de dono entre as duas, julgava-se um registro e removia-se o de outro); só a 1ª linha conta.
#     Ausente, vazio ou lixo → «não sei» = ocupada, a não ser que a PASTA tenha mais de 2 min (o dono grava em ms: pasta velha sem registro é de um dono que morreu entre o mkdir e a gravação);
#     existe e o `cat` dele falha (não abre) → «não sei» sempre (dono vivo que não consigo ler nunca é órfão); só o pid (registro de antes do conserto) → o pid responder já basta (não há início para comparar)
#   · `ps -o lstart=` do dono: início IGUAL → vivo; DIFERENTE → pid reaproveitado (reboot do 16): órfã; vazio (o processo não existe OU o ps falhou) → o `kill -0` decide: só «No such process» é morto,
#     «not permitted» (processo de outro usuário) é vivo, qualquer outra mensagem é «não sei» = ocupada. A hora de início é lida com LC_ALL=C TZ=UTC na gravação e na leitura, sempre a mesma string (o `rea-run.sh` fixa o mesmo env pelo mesmo motivo: o `ps` muda com o TZ e o locale de quem o chama)
#   · `find -mmin +2` (idade da pasta): vazio ou falhou → «não é velha» = ocupada
#   · registro do runner `run.lock/runner.<pid do shell>` (`pid início`, gravado pelo PRÓPRIO runner um instante antes do `exec`, para o pid ser o do python): o `judge` só o lê quando o shell dono já se provou morto; ausente → sem runner (a trava é órfã);
#     existe e não abre → «não sei» = ocupada; vazio ou lixo → ocupada, a não ser que o arquivo tenha mais de 2 min; senão o runner é julgado pelo mesmo critério do dono (início igual → vivo; `ps` mudo → o `kill -0` decide). Runner vivo = trava ocupada.
#     SEM a hora de início (o `ps` mudo na hora de gravar) o runner nem roda: sai 98 «não rodou», a mesma regra do dono no preflight (erro=ps), porque um registro só com o pid, de um pid reaproveitado depois, lê «vivo» até o processo alheio sair
#   · trap de saída (`rel`) lê o MESMO registro do runner: ausente → solta; runner MORTO (início diferente, ou o `kill -0` diz «No such process») → solta; VIVO ou «não sei» (registro ilegível, `kill -0` que não decide) → olha por ele até 3 vezes, 1 s entre as olhadas (um TERM no GRUPO
#     o leva em milissegundos: é o caso «SIGTERM no meio do lote» do selftest principal; o runner de verdade trata o TERM com `sys.exit(143)` e mata o grupo do pytest) e, se segue vivo, MANTÉM a trava e os dois registros e sai: o lote seguinte lê «shell morto + runner vivo» = ocupada (95) até os dois morrerem, como no `kill -9`. O trap lê o registro com `cat` + `case`, sem depender de IFS
#   · remoção da órfã: `mv run.lock run.lock.stale.<pid>` (rename atômico: de dois contendores só um leva a pasta que julgou; quem perde o `mv` relê) e, com a pasta já fora do nome, confere se o registro que levou é o que julgou; se levou OUTRA
#     trava (um 2º contendor já a tinha refeito), a devolve e NÃO vira dono (ocupada). A devolução é `mkdir run.lock` (atômico: falha se um 3º contendor já o recriou) e, só se criou, move o CONTEÚDO de volta (o registro do dono e o do runner) e confere de novo; nunca um `mv` da pasta:
#     sobre um nome que já existe ele a ANINHARIA lá dentro (run.lock/run.lock.stale.<pid>) e o `rmdir` do dono novo falharia. Se a devolução não vale, `erro=lock` = 98 e a pasta fica em run.lock.stale.<pid> para diagnóstico (se o `mkdir` valeu e o `mv` não, sobra também um `run.lock` vazio e recém-criado, que lê «ocupada» por 2 min em vez de abrir a trava a quem já a perdeu)
#   · stdout fechado (a conexão caiu, o wrapper saiu): o shell ignora SIGPIPE (`trap '' PIPE`); sem isso o primeiro aviso que o bash escreve («Terminated» do filho morto) o mata NO MEIO do trap, entre o `rm` e o `rmdir`, e deixa a pasta da trava vazia (medido com strace; o caso G1 de `testes-noturnos-run-m16-corrida.selftest.sh` mede o guarda: stdout num pipe sem leitor + stdin EOF → sai 98 e solta a trava)
#   · `read -t` do `go`: EOF (o 64 fechou o stdin: morreu ou desistiu), prazo ou linha que não é `go <inteiro>` → sai 98 e o trap solta a trava. SEM `IFS=` na frente do `read`: um builtin com atribuição temporária que um SIGTERM
#     interrompe deixa o `IFS=` valendo DENTRO do trap de saída (medido nos bash 5.2 e 3.2.57), e o trap então lia a linha do registro inteira num campo só e nunca soltava a trava; o `rel` também não depende de IFS (cat + case)
# Limites conhecidos (janelas estreitas, não fechadas): (a) a remoção da órfã é um rename com conferência (acima), não um mutex do kernel (o `rea-run.sh` usa `lockf`, que o 16 não garante): sobra a janela de um 3º contendor criar `run.lock` entre o `mv` e a devolução,
# e aí o dono que foi tirado segue sem trava (o lote dele corre sem exclusão; quem tirou sai 98, não vira dono; nada se aninha); o `set -C` só faz perder o criador que ficou parado entre o mkdir e a gravação; (b) o dono que morre sem rodar o trap
# (kill -9, queda de energia) deixa a trava até a próxima chamada julgá-la, e um runner vivo a mantém ocupada (o trap também a mantém, no SIGTERM, enquanto o runner vive); o que sobra é o `kill -9` ou o TERM do shell nos milissegundos entre largar o runner e ele gravar o próprio
# registro (aí a trava lê órfã com o runner vivo); (c) uma sessão que cai NO MEIO do rsync solta a trava enquanto o rsync dela ainda termina: um 2º lote pode espelhar a sua árvore por cima (o 1º é descartado
# antes do `go`, 98; o 2º pode ver uma árvore misturada); (d) registro de antes do conserto (só o pid) de um pid reaproveitado lê «vivo»: não há início gravado para provar o contrário.
SESSION_SH = r'''
S=%(stage)s; W=%(wa)s; L="$S/run.lock"; got=0; owner=?; jrec=
rel() {
  local x r rp rs i a
  [ "$got" = 1 ] || return 0
  if [ -e "$L/runner.$$" ]; then
    i=0
    while :; do
      r=$(cat "$L/runner.$$" 2>/dev/null)
      case "$r" in *" "*) rp=${r%%%% *}; rs=${r#* } ;; *) rp=$r; rs= ;; esac
      case "$rp" in ""|*[!0-9]*) a=2 ;; *) alive "$rp" "$rs"; a=$? ;; esac
      [ "$a" = 1 ] && break
      i=$((i+1)); [ "$i" -lt 3 ] || return 0
      sleep 1
    done
  fi
  rm -f "$L/runner.$$"; x=$(cat "$L/pid" 2>/dev/null); case "$x" in "$$ "*|"$$") rm -f "$L/pid"; rmdir "$L" 2>/dev/null ;; esac; return 0
}
trap rel EXIT
trap '' PIPE
pstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | sed 's/  */ /g;s/^ //;s/ $//'; }
alive() {
  local cur kerr
  cur=$(pstart "$1")
  if [ -n "$cur" ]; then [ -z "$2" ] && return 0; [ "$cur" = "$2" ] && return 0; return 1; fi
  kerr=$(LC_ALL=C kill -0 "$1" 2>&1) && return 0
  case "$kerr" in
    *"No such process"*) return 1 ;;
    *"not permitted"*) return 0 ;;
  esac
  return 2
}
judge() {
  local p= st= rp= rs= a l1
  jrec=
  if [ -e "$L/pid" ]; then
    jrec=$(cat "$L/pid" 2>/dev/null) || return 2
    l1=${jrec%%%%$'\n'*}
    case "$l1" in *" "*) p=${l1%%%% *}; st=${l1#* } ;; *) p=$l1 ;; esac
  fi
  case "$p" in
    ""|*[!0-9]*) [ -n "$(find "$L" -maxdepth 0 -mmin +2 2>/dev/null)" ] && return 1; return 2 ;;
  esac
  owner=$p; alive "$p" "$st"; a=$?
  [ "$a" = 1 ] || return $a
  [ -e "$L/runner.$p" ] || return 1
  [ -r "$L/runner.$p" ] || return 2
  read -r rp rs < "$L/runner.$p"
  case "$rp" in
    ""|*[!0-9]*) [ -n "$(find "$L/runner.$p" -maxdepth 0 -mmin +2 2>/dev/null)" ] && return 1; return 2 ;;
  esac
  owner=$rp; alive "$rp" "$rs"
}
mkdir -p "$S" || { echo "GTN-M16-PRE erro=mkdir"; exit 0; }
me=$(pstart $$); [ -n "$me" ] || { echo "GTN-M16-PRE erro=ps"; exit 0; }
fk=$(df -k "$S" 2>/dev/null | awk 'NR==2{print $4}')
case "$fk" in ""|*[!0-9]*) echo "GTN-M16-PRE erro=df"; exit 0 ;; esac
y=falta; [ -x "$W/venv/bin/python" ] && y=ok
lk=2
for i in 1 2 3; do
  if mkdir "$L" 2>/dev/null; then
    if ( set -C; echo "$$ $me" > "$L/pid" ) 2>/dev/null; then lk=0; got=1; else rmdir "$L" 2>/dev/null; fi
    break
  fi
  [ -d "$L" ] || continue
  judge; [ $? = 1 ] || { lk=1; break; }
  v="$L.stale.$$"
  [ ! -e "$v" ] || { find "$v" -mindepth 1 -delete 2>/dev/null; rmdir "$v" 2>/dev/null; }
  [ ! -e "$v" ] || { lk=2; break; }
  mv "$L" "$v" 2>/dev/null || continue
  now=$(cat "$v/pid" 2>/dev/null)
  if [ "$now" = "$jrec" ]; then find "$v" -mindepth 1 -delete 2>/dev/null; rmdir "$v" 2>/dev/null; continue; fi
  lk=2
  if mkdir "$L" 2>/dev/null; then
    for f in "$v"/*; do mv "$f" "$L/" 2>/dev/null; done
    if [ "$(cat "$L/pid" 2>/dev/null)" = "$now" ]; then lk=1; owner=${now%%%% *}; rmdir "$v" 2>/dev/null; fi
  fi
  break
done
case $lk in 0) lock=mine; owner=$$ ;; 1) lock=busy ;; *) echo "GTN-M16-PRE erro=lock"; exit 0 ;; esac
echo "GTN-M16-PRE free_mb=$((fk/1024)) lock=$lock py=$y owner=$owner"
[ "$lk" = 0 ] || exit 0
read -r -t %(wait)d go || { echo "GTN-M16: o 64 não mandou o go (a conexão caiu, ou passou de %(wait)ds)"; exit 98; }
case "$go" in "go "[0-9]*) n=${go#go } ;; *) echo "GTN-M16: o go do 64 veio ilegível"; exit 98 ;; esac
case "$n" in *[!0-9]*) echo "GTN-M16: o go do 64 veio ilegível"; exit 98 ;; esac
bash -c 's=$(LC_ALL=C TZ=UTC ps -o lstart= -p $$ 2>/dev/null | sed "s/  */ /g;s/^ //;s/ $//"); [ -n "$s" ] || { echo "GTN-M16: o ps não disse a hora de início do runner: sem ela a trava não prova que ele vive"; exit 98; }; echo "$$ $s" > "$0" 2>/dev/null || { echo "GTN-M16: não consegui gravar o registro do runner na trava"; exit 98; }; exec "$@"' "$L/runner.$$" env PATH=%(path)s HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=$n HZN_WA_REPO="$W" %(tun)s "$W/venv/bin/python" -I "$S/bundle/scripts/mini64/testes-noturnos-run.py" --host linux --repo wa --dir "$S/tree" -- %(args)s </dev/null &
rp=$!
wait "$rp"; rc=$?
rm -f "$L/runner.$$"; exit $rc
'''


def main(argv):
    signal.signal(signal.SIGTERM, on_term)
    t0 = time.monotonic()
    # ---- contrato (o mesmo do runner: uso errado = 97, o pytest nem começa)
    if len(argv) < 7 or argv[0] != "--host" or argv[2] != "--repo" or argv[3] != "wa" or argv[4] != "--dir" or argv[6] != "--":
        die(97, "uso invalido: RUN --host H --repo wa --dir ARVORE -- ARGS")
    tree = argv[5]
    pargs = argv[7:]
    if E.get("HETZNER_ISOLATE") != "1":
        die(97, "uso invalido: HETZNER_ISOLATE=1 é obrigatório")
    total = num("MBP_RUN_TIMEOUT_S", "")
    if not os.path.isdir(tree):
        die(97, "uso invalido: --dir %s não é uma pasta" % tree)
    if not pargs:
        die(97, "uso invalido: sem argumentos para o pytest")
    left = lambda: total - (time.monotonic() - t0)

    ssh_target = E.get("T64M16_SSH", "athos@athoss-mac-mini-16.local")
    ssh_bin = E.get("T64M16_SSH_BIN", "ssh")
    rsync_bin = E.get("T64M16_RSYNC_BIN", "rsync")
    wa = E.get("T64M16_WA_REPO", "/Users/athos/gt/whatsapp_automation")
    stage = E.get("T64M16_STAGE", ".cache/m64n-m16")
    # a própria HOME (`.`, `./`, `./.`, `.//`: todo componente vazio ou «.») passa na expressão e faria o `rsync --delete` espelhar em $HOME/tree/; `a/./b` é só outro nome de a/b e segue valendo
    if not re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._/-]*", stage) or ".." in stage.split("/") or all(c in ("", ".") for c in stage.split("/")):
        die(97, "uso invalido: T64M16_STAGE=%r (pasta relativa à HOME do 16, sem .., e nunca a própria HOME)" % stage)
    if not re.fullmatch(r"/[A-Za-z0-9._/-]+", wa):
        die(97, "uso invalido: T64M16_WA_REPO=%r (caminho absoluto simples)" % wa)
    min_disk = num("T64M16_MIN_DISK_MB", "6144")
    pre_wait = num("T64M16_PRE_WAIT_S", "90")   # quanto esperar a linha GTN-M16-PRE de cada tentativa (o piso de 20 s só vale contra um prazo de lote curto: o teto é este)
    try:   # vazio → 5 s (o padrão); ilegível/fora de 0..600 → 97 «uso invalido» antes de tocar na rede (um float() solto estouraria só na 2ª tentativa, com traceback e exit 1)
        retry_s = float(E.get("T64M16_RETRY_S", "5"))
        if not 0 <= retry_s <= 600:
            raise ValueError(retry_s)
    except ValueError:
        die(97, "uso invalido: T64M16_RETRY_S=%r (segundos, 0 a 600)" % E.get("T64M16_RETRY_S"))
    tun = {  # o que o runner lê (T64_*) afinado para o 16: 16 GB e 10 núcleos, com o resto do 16 (construtores, restore) a proteger
        "T64_RESERVE_MB": num("T64M16_RESERVE_MB", "2560"), "T64_CEIL_MAX_MB": num("T64M16_CEIL_MAX_MB", "10240"),
        "T64_BASE_MB": num("T64M16_BASE_MB", "2048"), "T64_PERWORKER_MB": num("T64M16_PERWORKER_MB", "1200"),
        "T64_MAX_WORKERS": num("T64M16_MAX_WORKERS", "6"), "T64_CPU_RESERVE": num("T64M16_CPU_RESERVE", "2"),
    }
    for f in BUNDLE:
        if not os.path.isfile(os.path.join(ROOT, f)):
            die(97, "uso invalido: falta %s no pacote do runner (%s)" % (f, ROOT))
    sshc = [ssh_bin] + SSH_OPTS
    script = SESSION_SH % {
        "stage": '"$HOME"/' + shlex.quote(stage), "wa": shlex.quote(wa), "wait": GO_WAIT, "path": shlex.quote(REMOTE_PATH),   # a HOME é a do 16, expandida lá
        "tun": " ".join("%s=%d" % kv for kv in sorted(tun.items())), "args": " ".join(shlex.quote(a) for a in pargs)}

    # ---- (1) a sessão do 16: preflight e A TRAVA, antes de qualquer rsync. vazio/ilegível → 98 (não sei = não rodo)
    rc, semresp = None, None   # semresp: a 1ª tentativa que acabou por «prazo» (sem resposta): a sessão dela, já dona da trava, pode ainda estar de pé no 16
    for tentativa in range(3):   # o .local (mDNS) falha de vez em quando («Undefined error: 0»): 3 tentativas, 5 s entre elas, só para o que é de rede (rc 255 ou sem resposta)
        sess = open_session(sshc + [ssh_target, "bash -c " + shlex.quote(script)])
        out, how = pump(sess, time.monotonic() + min(pre_wait, max(20, left())), until=lambda s: PRE_LINE.search(s) is not None)
        if how == "achou":
            break
        rc = reap(sess) if how == "eof" else None   # sem a linha: eof → o exit diz (255 = rede); prazo → sem resposta, e a sessão é morta já abaixo
        if how == "prazo" and semresp is None:
            semresp = tentativa + 1
        drop_session(0)
        if rc not in (None, 255) or tentativa == 2:
            break
        time.sleep(retry_s)
    if how != "achou" and rc is None:
        die(98, "preflight ssh sem resposta em %ds (%s)" % (pre_wait, ssh_target))
    if how != "achou" and rc != 0:
        die(98, "ssh para %s falhou (rc=%s): %s" % (ssh_target, rc, " ".join(out.split())[-160:] or "sem saída"))
    m = PRE_OK.search(out)
    if not m:
        why = re.search(r"^GTN-M16-PRE erro=(\w+)$", out, re.M)
        die(98, "preflight ilegível (%s): %s" % (why.group(1) if why else "sem a linha GTN-M16-PRE", " ".join(out.split())[-160:] or "sem saída"))
    free_mb, lock, py, owner = int(m.group(1)), m.group(2), m.group(3), m.group(4)
    if lock == "busy":
        quem = "pid " + owner if owner != "?" else "dono que não consegui ler"
        if semresp is not None:   # a trava viva pode ser a da sessão da tentativa que ficou sem resposta (ssh meio aberto): culpar «um lote anterior» seria mentira
            die(95, "16 ocupado: a trava tem dono vivo (%s); a tentativa %d ficou sem resposta em %ds e a sessão dela pode ser esse dono (o 16 só a solta quando o sshd vê a conexão fechar, no pior caso em %d min); espere, sem gastar tentativa" % (quem, semresp, pre_wait, GO_WAIT // 60))
        die(95, "16 ocupado: um lote anterior ainda corre lá (trava viva, %s); espere, sem gastar tentativa" % quem)
    if py != "ok":
        die(98, "o venv do WA no 16 não existe (%s/venv/bin/python)" % wa)
    if free_mb < min_disk:
        die(98, "disco do 16 baixo: %d MB livres (< %d MB)" % (free_mb, min_disk))
    say("%s: %d MB de disco livre, trava tomada, venv ok" % (ssh_target, free_mb))

    # ---- (2) a árvore do lote e o pacote do runner, COM A TRAVA: a sessão do 16 segue aberta e é a dona dela
    need_session("antes do rsync da árvore")
    rs = [rsync_bin, "-a", "--timeout=120", "-e", " ".join(shlex.quote(x) for x in sshc)]
    tmo = max(60, min(TREE_RSYNC_MAX, left() * 0.5))
    rc, _ = run(rs + ["--delete", tree.rstrip("/") + "/", "%s:%s/tree/" % (ssh_target, stage)], tmo)
    if rc is None:
        die(98, "rsync da árvore estourou %ds" % tmo)
    if rc != 0:
        die(98, "rsync da árvore para o 16 falhou (rc=%s)" % rc)
    need_session("antes do rsync do pacote")
    cwd = os.getcwd()
    try:
        os.chdir(ROOT)   # -R com caminhos relativos a ./ mantém o layout (scripts/mini64/..., packs/town-deltas/assets/...)
        rc, _ = run(rs + ["-R"] + ["./" + f for f in BUNDLE] + ["%s:%s/bundle/" % (ssh_target, stage)], BUNDLE_RSYNC_MAX)
    finally:
        os.chdir(cwd)
    if rc is None or rc != 0:
        die(98, "rsync do pacote do runner para o 16 falhou (rc=%s)" % rc)
    if left() < 60:
        die(124, "o prazo do lote (%ds) acabou antes de o pytest começar (árvore e pacote levaram %ds)" % (total, total - left()))
    say("árvore e pacote no 16 em %ds; workers e teto saem da memória livre de lá, agora" % (time.monotonic() - t0))

    # ---- (3) o `go`: a MESMA sessão (dona da trava) roda o lote; a trava solta quando o runner acaba (se o 16 reinicia, o registro fica órfão e a próxima chamada o retoma)
    need_session("antes do go")
    n, lim = int(left()), int(left() + 180)   # lim: o prazo restante + 180 s de folga para o runner no 16 se encerrar sozinho; o aviso abaixo cita esta mesma conta, não uma recalculada depois
    try:
        SESS.stdin.write(b"go %d\n" % n)
        SESS.stdin.close()   # o close esvazia o buffer: é ele que manda o go
    except OSError as e:
        die(98, "não consegui mandar o go à sessão do 16 (%s): o lote não rodou" % type(e).__name__)
    _, how = pump(SESS, time.monotonic() + lim, echo=True)
    rc = reap(SESS, 30) if how == "eof" else None   # prazo (ou a sessão que não sai depois do EOF) → o grupo é morto e o resultado, descartado
    drop_session(0)
    if rc is None:
        die(98, "o ssh do lote não voltou em %ds (o runner no 16 acaba no prazo dele); resultado descartado" % lim)
    if rc == 255:
        die(98, "o ssh para o 16 caiu no meio do lote (rc=255); resultado descartado")
    sys.exit(rc)   # o exit do runner: 0/1 rodou, 95 ocupado, 97 não rodou, 124 prazo, 137 teto, 143 SIGTERM


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Exception as e:   # ssh/rsync ausente (Popen), disco do 64 cheio, bug: um traceback sairia 1 = «o pytest rodou», e sem GTN-ISO viraria «sem prova» em vez de «não rodou»
        die(98, "erro inesperado no wrapper (%s: %s); o lote não rodou" % (type(e).__name__, " ".join(str(e).split())[:160]))
