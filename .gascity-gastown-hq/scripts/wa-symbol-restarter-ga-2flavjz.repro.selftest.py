#!/usr/bin/env python3
"""wa-symbol-restarter-ga-2flavjz.repro.selftest.py — reproduz os 2 RAROS que o gate deixou ao aprovar a ga-ultd2lp.2 (bead ga-2flavjz).
TRAVADO pelo repro-lock; mais casos vão em wa-symbol-restarter.selftest.py, nunca aqui.

Os dois defeitos têm o mesmo formato (erro lido como vazio) e estão em scripts/wa-symbol-restarter.py:
  1. um ps que NÃO responde (não roda, estoura o tempo, sai com rc fora de 0/1) era lido como «o processo do ranqueamento não existe mais»: decide() pulava o
     serviço (SKIP) com o motivo «já reiniciado depois dele», um erro escrito como «nada a fazer». Certo: ADIAR (DEFER) dizendo «ps ilegível»; a próxima rodada tenta de novo.
  2. os save_state() DEPOIS de um reinício (ok: last_ok; falha: fails/quarentena) ignoravam o retorno: se o disco enche entre o gravo de antes do kickstart e estes,
     o cooldown ou a quarentena se perde SEM uma linha no log. Certo: WARN no log, com o serviço.

Caixa-preta, como wa-symbol-restarter.repro.selftest.py: roda o script como processo, com launchctl/ps/lsof/notify/git falsos e o ranqueamento por símbolo trazido
por um arquivo (WSR_UNDER_TEST=<cópia> roda um mutante). O disco que enche é real: o fake do kickstart põe um DIRETÓRIO no lugar do arquivo temporário do estado,
e o gravo seguinte falha com erro de SO (vale até para root, onde chmod não barra).
Uso: python3 scripts/wa-symbol-restarter-ga-2flavjz.repro.selftest.py   (rc 0 = verde)
"""
import json
import os
import re
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("WSR_UNDER_TEST", os.path.join(HERE, "wa-symbol-restarter.py"))
TMP = tempfile.mkdtemp(prefix="wsr-repro-ga-2flavjz-")
FAILS = []
GETZIP, AUTO, CAMP = "com.whatsapp.getzip-api", "com.whatsapp.auto-response-v2-listener", "com.whatsapp.campaign-api"


def put(path, text, exe=False):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    if exe:
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
    return path


def item(daemon, label, pid):
    return {"daemon": daemon, "label": label, "pid": pid, "clone": "root", "stale_h": 9.5, "own_file": "daemons/" + daemon,
            "reach": {"reaches": True, "via": "device_lock", "path": []}}


BIN = os.path.join(TMP, "bin")                                                                                  # os falsos moram aqui; cada cenário tem a sua pasta em TMP/cenas (nomes nunca colidem)
os.makedirs(BIN)
PS_OK = put(os.path.join(BIN, "ps-ok"), "#!/bin/sh\necho '00:05'\n", exe=True)                                   # processo vivo, 5 s de idade
PS_RC2 = put(os.path.join(BIN, "ps-rc2"), "#!/bin/sh\necho 'ps: erro de uso' >&2\nexit 2\n", exe=True)          # ps que roda e falha (não é «sem o processo»: isso é rc 1)
PS_AUSENTE = os.path.join(BIN, "nao-existe", "ps")                                                              # ps que nem roda
LSOF = put(os.path.join(BIN, "lsof"), "#!/bin/sh\nexit 1\n", exe=True)                                           # nenhuma conexão (lsof sai 1 sem achados)
NOTIFY = put(os.path.join(BIN, "notify"), "#!/bin/sh\nexit 0\n", exe=True)
GIT = put(os.path.join(BIN, "git"), "#!/bin/sh\nexit 0\n", exe=True)                                              # o checkout contém origin/main


def scene(name, ps, break_state_on_kick=False, new_pid=True):
    """UMA rodada do script num mundo falso só deste cenário. → (rc, stdout, stderr, kicks)."""
    d = os.path.join(TMP, "cenas", name)
    os.makedirs(os.path.join(d, "state"))
    adv = put(os.path.join(d, "advisory.json"), json.dumps({
        "guarded_symbol_confirmed": [item("getzip_api.py", GETZIP, 1001), item("auto_response_v2_listener.py", AUTO, 1002)],
        "guarded_closure_only": [item("campaign_api.py", CAMP, 1003)], "advisory_text": ""}))
    policy = put(os.path.join(d, "restart_policy.yaml"), "auto_restart_enabled: true\nsensitive_daemons:\n  - central_sender.py\nrestart_guard_scripts:\n  central_sender.py: scripts/central_sender_restart_safe.py\n")
    put(os.path.join(d, "pids"), "%s 1001\n%s 1002\n%s 1003\n" % (GETZIP, AUTO, CAMP))
    # launchctl falso: `kickstart -k gui/501/<label>` anota o label, (opcional) enche o disco do estado e troca o pid; `list` imprime «pid<TAB>0<TAB>label»
    lc = put(os.path.join(d, "launchctl"), """#!/bin/sh
D="@D@"
case "$1" in
  kickstart)
    L="${3##*/}"; echo "$L" >> "$D/kicks"
    @BREAK@
    @BUMP@
    ;;
  list) awk '{printf "%s\\t0\\t%s\\n", $2, $1}' "$D/pids";;
esac
exit 0
""".replace("@D@", d)
        .replace("@BREAK@", 'mkdir -p "$D/state/wa-symbol-restarter.json.tmp"' if break_state_on_kick else ":")
        .replace("@BUMP@", """awk -v l="$L" '$1==l{$2=$2+1000} {print}' "$D/pids" > "$D/pids.n" && mv "$D/pids.n" "$D/pids" """ if new_pid else ":"), exe=True)
    env = dict(os.environ, TZ="UTC", WSR_ENABLED="1", WSR_DRY_RUN="0", WSR_ADVISORY_CMD="cat " + adv, WSR_POLICY=policy,
               WSR_LAUNCHCTL=lc, WSR_PS=ps, WSR_LSOF=LSOF, WSR_NOTIFY=NOTIFY, WSR_GIT=GIT,
               WSR_STATE_DIR=os.path.join(d, "state"), WSR_LOCK=os.path.join(d, "lock"), WSR_RECHECK_DIR=os.path.join(d, "recheck"), WSR_WA_DIR=d,
               WSR_NOW="1797601200",                                      # 2026-12-18 13:40 UTC = 13:40 local (fora da janela 00-06)
               WSR_SETTLE_SEC="0", WSR_STABLE_SEC="0", WSR_IDLE_POLL_SEC="0", WSR_VERIFY_TIMEOUT="1", WSR_POLL_SEC="0.1")
    r = subprocess.run([sys.executable, SCRIPT], env=env, capture_output=True, text=True, timeout=120)
    kicks = open(os.path.join(d, "kicks")).read().split() if os.path.exists(os.path.join(d, "kicks")) else []
    return r.returncode, r.stdout, r.stderr, kicks


def check(name, cond):
    if not cond:
        FAILS.append(name)
        print("  FAIL repro: %s" % name)


def warn_for(out, label):
    return any("WARN" in ln and label in ln for ln in out.splitlines())


print("== wa-symbol-restarter repro (ga-2flavjz): erro lido como vazio ==")
for nome, ps in (("ps ausente", PS_AUSENTE), ("ps rc 2", PS_RC2)):
    rc, out, err, kicks = scene(nome.replace(" ", "-"), ps)
    check("%s: o erro NÃO pode virar «o processo do ranqueamento não existe mais: já reiniciado»" % nome, "já reiniciado" not in out)
    check("%s: adia com «ps ilegível» (DEFER), não pula" % nome, re.search(r"DEFER %s .*ps ilegível" % re.escape(GETZIP), out) is not None)
    check("%s: nada é reiniciado e o job sai rc 0 (rc %s, kicks %s, stderr %r)" % (nome, rc, kicks, err.strip()[-120:]), kicks == [] and rc == 0)
rc, out, err, kicks = scene("disco-ok", PS_OK, break_state_on_kick=True)
check("reinício que deu certo e o disco encheu DEPOIS do gravo de antes: tem de haver WARN no log com o serviço (hoje o cooldown some calado)", warn_for(out, GETZIP))
check("(controle) o reinício aconteceu 1 vez e o job sai rc 0 (rc %s, kicks %s, stderr %r)" % (rc, kicks, err.strip()[-120:]), kicks == [GETZIP] and rc == 0 and "RESTARTED " + GETZIP in out)
rc, out, err, kicks = scene("disco-falha", PS_OK, break_state_on_kick=True, new_pid=False)
check("reinício que FALHOU e o disco encheu: WARN no log com o serviço (hoje as falhas e a quarentena somem caladas)", warn_for(out, GETZIP))
check("(controle) 1 tentativa, PARO TUDO, rc 1 (rc %s, kicks %s, stderr %r)" % (rc, kicks, err.strip()[-120:]), kicks == [GETZIP] and rc == 1 and "PARO TUDO" in out)

if FAILS:
    print("repro VERMELHO: %d falha(s)" % len(FAILS))
    sys.exit(1)
print("repro verde")
