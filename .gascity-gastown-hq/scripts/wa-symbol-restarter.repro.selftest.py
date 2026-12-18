#!/usr/bin/env python3
"""wa-symbol-restarter.repro.selftest.py — reproduz o bug da ga-ultd2lp.2 (TRAVADO pelo repro-lock; mais casos vão em OUTRO arquivo).

O BUG (medido 17/12): merge no WA que toca o código de um serviço vivo NÃO o reinicia — nenhuma automação reinicia daemon fora do
restart_policy.yaml. 27 serviços rodavam código de 13-15/12; o «no ar em 2 h» caiu para 71%. O Mayor reiniciou à mão, um por vez.

O QUE ESTE TESTE FIXA (a menor cena que prova o conserto, caixa-preta: roda scripts/wa-symbol-restarter.py como processo, com
launchctl/ps/lsof/notify falsos e o ranqueamento por símbolo trazido por um arquivo):
  1. um serviço SYMBOL-CONFIRMED (alcança o símbolo que mudou), sem estado e ocioso, é reiniciado SOZINHO (kickstart -k, 1 vez);
  2. um serviço só CLOSURE-ONLY (importa o arquivo, não usa o símbolo: staleness cosmética) NÃO é reiniciado;
  3. serviço que ENVIA a cliente (auto-response-v2-listener) fora da janela 00-06 e sem guarda de envio em voo NÃO é reiniciado.
Hoje o script não existe: nenhum kickstart sai, e o teste reprova com «FAIL repro: sem kickstart».
Uso: python3 scripts/wa-symbol-restarter.repro.selftest.py   (rc 0 = verde)
"""
import json
import os
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "wa-symbol-restarter.py")
TMP = tempfile.mkdtemp(prefix="wsr-repro-")
FAILS = []


def put(name, text, exe=False):
    p = os.path.join(TMP, name)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)
    if exe:
        os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)
    return p


def item(daemon, label, pid, reaches):
    return {"daemon": daemon, "label": label, "pid": pid, "clone": "root", "stale_h": 9.5,
            "own_file": "daemons/" + daemon,
            "reach": {"reaches": reaches, "via": "device_lock" if reaches else None, "path": []}}


# o ranqueamento que o daemon_refresh_advisory.py --json devolveria
ADV = put("advisory.json", json.dumps({
    "guarded_symbol_confirmed": [
        item("getzip_api.py", "com.whatsapp.getzip-api", 1001, True),
        item("auto_response_v2_listener.py", "com.whatsapp.auto-response-v2-listener", 1002, True),
    ],
    "guarded_closure_only": [item("campaign_api.py", "com.whatsapp.campaign-api", 1003, False)],
    "advisory_text": "",
}))
POLICY = put("restart_policy.yaml", "auto_restart_enabled: true\nsensitive_daemons:\n  - central_sender.py\nrestart_guard_scripts:\n  central_sender.py: scripts/central_sender_restart_safe.py\n")

LC = os.path.join(TMP, "lc")
os.makedirs(LC)
for label, pid in (("com.whatsapp.getzip-api", 1001), ("com.whatsapp.auto-response-v2-listener", 1002), ("com.whatsapp.campaign-api", 1003)):
    with open(os.path.join(LC, "pids"), "a") as f:
        f.write("%s %s\n" % (label, pid))
# launchctl falso: `kickstart -k gui/501/<label>` anota o label e troca o pid; `list` imprime «pid<TAB>0<TAB>label»
FAKE_LAUNCHCTL = put("launchctl", """#!/bin/sh
D="%s"
case "$1" in
  kickstart) L="${3##*/}"; echo "$L" >> "$D/kicks"
             awk -v l="$L" '$1==l{$2=$2+1000} {print}' "$D/pids" > "$D/pids.n" && mv "$D/pids.n" "$D/pids";;
  list) awk '{printf "%%s\\t0\\t%%s\\n", $2, $1}' "$D/pids";;
esac
exit 0
""" % LC, exe=True)
FAKE_PS = put("ps", "#!/bin/sh\necho '00:05'\n", exe=True)          # processo vivo, 5 s de idade
FAKE_LSOF = put("lsof", "#!/bin/sh\nexit 1\n", exe=True)            # nenhuma conexão ESTABLISHED (lsof sai 1 sem achados)
FAKE_NOTIFY = put("notify", "#!/bin/sh\necho \"$@\" >> \"%s/notify\"\nexit 0\n" % LC, exe=True)
FAKE_GIT = put("git", "#!/bin/sh\nexit 0\n", exe=True)               # checkout contém origin/main (merge-base --is-ancestor = 0)

env = dict(os.environ, TZ="UTC", WSR_ENABLED="1", WSR_DRY_RUN="0",
           WSR_ADVISORY_CMD="cat " + ADV, WSR_POLICY=POLICY,
           WSR_LAUNCHCTL=FAKE_LAUNCHCTL, WSR_PS=FAKE_PS, WSR_LSOF=FAKE_LSOF, WSR_NOTIFY=FAKE_NOTIFY, WSR_GIT=FAKE_GIT,
           WSR_STATE_DIR=os.path.join(TMP, "state"), WSR_LOCK=os.path.join(TMP, "lock"),
           WSR_RECHECK_DIR=os.path.join(TMP, "recheck"), WSR_WA_DIR=TMP,
           WSR_NOW="1797601200",                                      # 2026-12-18 13:40 UTC = 13:40 local (fora da janela 00-06)
           WSR_SETTLE_SEC="0", WSR_STABLE_SEC="0", WSR_VERIFY_TIMEOUT="5", WSR_POLL_SEC="0")

r = subprocess.run([sys.executable, SCRIPT], env=env, capture_output=True, text=True, timeout=120)
kicks = []
if os.path.exists(os.path.join(LC, "kicks")):
    kicks = open(os.path.join(LC, "kicks")).read().split()


def check(name, cond):
    if not cond:
        FAILS.append(name)
        print("  FAIL repro: %s" % name)


print("== wa-symbol-restarter repro (ga-ultd2lp.2) ==")
check("sem kickstart de com.whatsapp.getzip-api (symbol-confirmed, ocioso, sem estado)", kicks.count("com.whatsapp.getzip-api") == 1)
check("kickstart em closure-only (com.whatsapp.campaign-api): staleness cosmética não reinicia", "com.whatsapp.campaign-api" not in kicks)
check("kickstart em serviço que envia a cliente fora da janela 00-06 e sem guarda", "com.whatsapp.auto-response-v2-listener" not in kicks)
check("o script rodou sem erro (rc %s; stderr: %s)" % (r.returncode, r.stderr.strip()[-200:]), r.returncode == 0)

if FAILS:
    print("repro VERMELHO: %d falha(s)" % len(FAILS))
    sys.exit(1)
print("repro verde")
