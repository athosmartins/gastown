#!/usr/bin/env python3
"""wa-symbol-restarter-ga-bcldlqu.repro.selftest.py — reproduz o bug da ga-bcldlqu (TRAVADO pelo repro-lock; mais casos vão em OUTRO arquivo).

O BUG (dry-run do Mayor, 19/12 05:14, WSR_DRY_RUN=1): o restarter diria «WOULD restart» para ~30 serviços por staleness COSMÉTICA, e o ranqueamento real da
mesma noite (23 symbol-confirmed + 13 closure-only) mostra por quê:
  1. notify_only_locked virava classe `window` (frota-dashboard: força-para o WhatsApp dos celulares no boot, ~1 min/aparelho) ou `own` (demand-dashboard: a
     autorização do Athos de 21/09 vale só para o restart MANUAL do Mayor) — o reinício AUTOMÁTICO ocorria às 00-06 h (e o demand-dashboard a qualquer hora);
  2. 20 dos 23 symbol-confirmed têm como ÚNICA prova o mesmo símbolo terminal `shared_data_dir` (commit 8ffdd41cd2: com WA_SHARED_DATA em branco nada muda em
     produção). «Chamam o símbolo» é verdade para 20 serviços de uma vez — não discrimina «quem USA o símbolo novo»; reiniciar a frota por isso é decisão humana.
Os 3 restantes têm símbolo PRÓPRIO que de fato mudou (classify_on_the_fly, NotebookClassifier.classify, consultar): continuam reiniciando (controle positivo).

O QUE ESTE TESTE FIXA (caixa-preta: roda scripts/wa-symbol-restarter.py como processo, com launchctl/ps/lsof/notify falsos; o ranqueamento é a lista desta noite):
  A. notify_only_locked (frota_dashboard.py, demand_dashboard.py) NUNCA reinicia, dentro e fora da janela, real e dry-run, e mesmo com a política sem a chave;
  B. closure-only (as 13 de hoje): 0 kickstart e 0 «WOULD restart»;
  C. serviço cuja prova é só um símbolo terminal de fan-out (≥ 4 serviços do mesmo ranqueamento) não reinicia, e o log diz por quê;
  D. controles positivos: quem tem símbolo próprio continua reiniciando (plain a qualquer hora; window só dentro de 00-06 h).
Uso: python3 scripts/wa-symbol-restarter-ga-bcldlqu.repro.selftest.py   (rc 0 = verde)
"""
import calendar
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "wa-symbol-restarter.py")
TMP = tempfile.mkdtemp(prefix="wsr-ga-bcldlqu-")
FAILS = []

# o ranqueamento REAL de 19/12 (daemon_refresh_advisory.py --json, 05:2x): (daemon, label, via, caminho de chamada até o símbolo alterado — o último é o símbolo)
SYM = [
    ('app_construtoras_api.py', 'com.whatsapp.app-construtoras-api', 'blueprint', ('api_links', 'listar_links', 'construtoras_com_associacao', '_shared', 'shared_data_dir')),
    ('assertiva_app.py', 'br.urblink.assertiva', 'direct', ('shared_data_dir',)),
    ('auto_response_canary_daemon.py', 'com.whatsapp.auto-response-canary', 'direct', ('shared_data_dir',)),
    ('auto_response_v2_listener.py', 'com.whatsapp.auto-response-v2-listener', 'direct', ('classify_on_the_fly',)),
    ('call_autoreply.py', 'com.urblink.call-autoreply', 'graph', ('reply_to_existing_chat', 'DeviceHumanSender', 'shared_data_dir')),
    ('call_autoreply_outreach.py', 'com.urblink.call-autoreply-outreach', 'graph', ('reply_to_existing_chat', 'DeviceHumanSender', 'shared_data_dir')),
    ('call_vcard_notifier_daemon.py', 'com.whatsapp.call-vcard-notifier', 'direct', ('shared_data_dir',)),
    ('campaign_api.py', 'com.whatsapp.campaign-api', 'graph', ('CampaignManager', '_enrich_owner_docs', '_alerta_enrich_zerado', 'send_notification', 'send', 'DeviceHumanSender', 'shared_data_dir')),
    ('central_sender.py', 'com.whatsapp.central-sender', 'graph', ('send', 'DeviceHumanSender', 'shared_data_dir')),
    ('chip_ban_watchdog.py', 'com.whatsapp.chip-ban-watchdog', 'graph', ('DeviceRig', 'estado_por_aparelho', '_sem_pausas', '_telefones_de_sdr', 'banco_sdr', 'shared_data_dir')),
    ('clientes_dashboard.py', 'com.whatsapp.clientes-dashboard', 'graph', ('disparar', '_em_segundo_plano', 'processar', 'tentar_pipedrive_de_novo', '_conn_log', 'caminho_log', 'shared_data_dir')),
    ('demand_dashboard.py', 'com.whatsapp.demand-dashboard', 'direct', ('shared_data_dir',)),
    ('fleet_alert_confirm_webhook.py', 'com.whatsapp.fleet-alert-confirm-webhook', 'graph', ('confirm_absence', 'save_absence', '_conn', '_default_db_path', 'shared_data_dir')),
    ('followup_handler.py', 'com.whatsapp.followup-handler', 'graph', ('NtfyClient', 'send', 'DeviceHumanSender', 'shared_data_dir')),
    ('frota_dashboard.py', 'com.whatsapp.frota-dashboard', 'graph', ('ler_chips', 'caminho_chip_pool', 'shared_data_dir')),
    ('getzip_api.py', 'com.whatsapp.getzip-api', 'direct', ('consultar',)),
    ('getzip_dashboard.py', 'com.whatsapp.getzip-dashboard', 'direct', ('shared_data_dir',)),
    ('inbound_reply_alerter.py', 'com.urblink.inbound-reply-alerter', 'direct', ('NotebookClassifier.classify',)),
    ('pipedrive_ib_daemon.py', 'com.whatsapp.pipedrive-ib-daemon', 'graph', ('revalidate_blocked_deals', 'current_stage_deals', 'connect', 'assignments_db_path', 'shared_data_dir')),
    ('pipedrive_webhook.py', 'com.whatsapp.pipedrive-webhook', 'graph', ('caminho_cache', 'shared_data_dir')),
    ('referral_outreach_daemon.py', 'com.whatsapp.referral-outreach', 'graph', ('veta_auto_resposta', '_achar', '_caminho', 'shared_data_dir')),
    ('server.py', 'com.urblink.contacts-auth', 'graph', ('registrar', 'Gravador', 'abrir_leitor_geoip', 'shared_data_dir')),
    ('voicebot_campaign.py', 'com.urblink.voicebot-campaign-run', 'graph', ('cards_abertos', 'caminho_pipedrive', 'shared_data_dir')),
]
CLO = [
    ('app.py', 'br.urblink.processo'),
    ('ban_risk_dashboard.py', 'com.whatsapp.ban-risk-dashboard'),
    ('campaign_state_watcher.py', 'com.whatsapp.campaign-state-watcher'),
    ('daemon_dashboard.py', 'com.whatsapp.daemon-dashboard'),
    ('ficha360_app.py', 'com.whatsapp.ficha360'),
    ('inbound_document_bubble_tap_daemon.py', 'com.urblink.inbound-document-bubble-tap'),
    ('inbound_document_interpreter_daemon.py', 'com.urblink.inbound-document-interpreter'),
    ('inbound_image_interpreter_daemon.py', 'com.urblink.inbound-image-interpreter'),
    ('inbound_media_downloader_daemon.py', 'com.urblink.inbound-media-downloader'),
    ('public_docs_dashboard.py', 'com.whatsapp.public-docs-dashboard'),
    ('referral_handoff_daemon.py', 'com.whatsapp.referral-handoff'),
    ('voicebot_callback_watch.py', 'com.urblink.voicebot-callback-watch'),
    ('wa_reserva_escuta_servico.py', 'com.urblink.wa-reserva-escuta'),
]
LOCKED = {"com.whatsapp.frota-dashboard", "com.whatsapp.demand-dashboard"}
CLOSURE = {label for _, label in CLO}
HUB_ONLY = {label for _, label, _, path in SYM if path[-1] == "shared_data_dir"} - LOCKED          # só `shared_data_dir` os prova (20 − 2 trancados = 18)
OWN_SYMBOL = {label: path[-1] for _, label, _, path in SYM if path[-1] != "shared_data_dir"}       # símbolo próprio que mudou de verdade (3)
PLAIN_OWN = "com.whatsapp.getzip-api"                                                               # plain: reinicia a qualquer hora
WINDOW_OWN = ("com.whatsapp.auto-response-v2-listener", "com.urblink.inbound-reply-alerter")        # window: só 00-06 h

assert len(SYM) == 23 and len(CLO) == 13 and len(HUB_ONLY) == 18 and len(OWN_SYMBOL) == 3, "a lista de hoje mudou: o teste perdeu o chão"

T_IN = calendar.timegm((2026, 12, 18, 3, 0, 0))        # 03:00 UTC = 03:00 local (TZ=UTC): dentro de 00-06 h
T_OUT = calendar.timegm((2026, 12, 18, 13, 40, 0))     # 13:40: fora da janela


def put(base, name, text, exe=False):
    p = os.path.join(base, name)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)
    if exe:
        os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)
    return p


def item(daemon, label, pid, via, path):
    return {"daemon": daemon, "label": label, "pid": pid, "clone": "root", "stale_h": 2.9, "own_file": "daemons/" + daemon,
            "reach": {"reaches": True, "via": via, "path": list(path), "warnings": []}}


POLICY_LOCKED = ("auto_restart_enabled: true\nsensitive_daemons:\n  - central_sender.py\nrestart_guard_scripts:\n  central_sender.py: scripts/central_sender_restart_safe.py\n"
                 "notify_only_locked:\n  - frota_dashboard.py\n  - demand_dashboard.py\n")
POLICY_NO_KEY = "auto_restart_enabled: true\nsensitive_daemons:\n  - central_sender.py\nrestart_guard_scripts:\n  central_sender.py: scripts/central_sender_restart_safe.py\n"


def run(tag, now, dry, policy_text):
    """(kicks, saída do script, marcador do guardado próprio do demand, rc). Cada rodada com pasta, estado e launchctl falso novos."""
    base = os.path.join(TMP, tag)
    lc = os.path.join(base, "lc")
    os.makedirs(lc)
    pids = {}
    items = []
    for i, (daemon, label, via, path) in enumerate(SYM):
        pids[label] = 2000 + i
        items.append(item(daemon, label, pids[label], via, path))
    clo = []
    for j, (daemon, label) in enumerate(CLO):
        pids[label] = 3000 + j
        clo.append({"daemon": daemon, "label": label, "pid": pids[label], "clone": "root", "stale_h": 2.9, "own_file": "daemons/" + daemon,
                    "reach": {"reaches": False, "via": None, "path": [], "warnings": []}})
    adv = put(base, "advisory.json", json.dumps({"guarded_symbol_confirmed": items, "guarded_closure_only": clo, "advisory_text": "-"}))
    pol = put(base, "restart_policy.yaml", policy_text)
    with open(os.path.join(lc, "pids"), "w") as f:
        for label, pid in pids.items():
            f.write("%s %s\n" % (label, pid))
    # guarda de envio do central-sender: libera; guardado próprio do demand-dashboard: se RODAR, deixa o marcador (não pode rodar — é trancado)
    put(base, "scripts/central_sender_restart_safe.py", "import sys\nsys.exit(0)\n")
    marker = os.path.join(lc, "own_ran")
    put(base, "scripts/restart_demand_dashboard_guarded.sh", "#!/bin/sh\necho ran >> \"%s\"\nexit 0\n" % marker, exe=True)
    launchctl = put(base, "launchctl", """#!/bin/sh
D="%s"
case "$1" in
  kickstart) L="${3##*/}"; echo "$L" >> "$D/kicks"
             awk -v l="$L" '$1==l{$2=$2+1000} {print}' "$D/pids" > "$D/pids.n" && mv "$D/pids.n" "$D/pids";;
  list) awk '{printf "%%s\\t0\\t%%s\\n", $2, $1}' "$D/pids";;
esac
exit 0
""" % lc, exe=True)
    fake_ps = put(base, "ps", "#!/bin/sh\necho '00:05'\n", exe=True)
    fake_lsof = put(base, "lsof", "#!/bin/sh\nexit 1\n", exe=True)
    fake_notify = put(base, "notify", "#!/bin/sh\nexit 0\n", exe=True)
    fake_git = put(base, "git", "#!/bin/sh\nexit 0\n", exe=True)
    env = dict(os.environ, TZ="UTC", WSR_ENABLED="1", WSR_DRY_RUN="1" if dry else "0",
               WSR_ADVISORY_CMD="cat " + adv, WSR_POLICY=pol,
               WSR_LAUNCHCTL=launchctl, WSR_PS=fake_ps, WSR_LSOF=fake_lsof, WSR_NOTIFY=fake_notify, WSR_GIT=fake_git,
               WSR_STATE_DIR=os.path.join(base, "state"), WSR_LOCK=os.path.join(base, "lock"),
               WSR_RECHECK_DIR=os.path.join(base, "recheck"), WSR_WA_DIR=base,
               WSR_NOW=str(now), WSR_SETTLE_SEC="0", WSR_STABLE_SEC="0", WSR_VERIFY_TIMEOUT="5", WSR_POLL_SEC="0", WSR_IDLE_POLL_SEC="0")
    r = subprocess.run([sys.executable, SCRIPT], env=env, capture_output=True, text=True, timeout=300)
    kicks = open(os.path.join(lc, "kicks")).read().split() if os.path.exists(os.path.join(lc, "kicks")) else []
    return kicks, r.stdout + r.stderr, os.path.exists(marker), r.returncode


def check(name, cond):
    if not cond:
        FAILS.append(name)
        print("  FAIL repro: %s" % name)


def would(out):
    return {ln.split()[3] for ln in out.splitlines() if " WOULD restart " in ln}


print("== wa-symbol-restarter repro (ga-bcldlqu) ==")
try:
    for tag, now, dry, pol in (("real-in", T_IN, False, POLICY_LOCKED), ("real-out", T_OUT, False, POLICY_LOCKED),
                               ("real-in-semchave", T_IN, False, POLICY_NO_KEY), ("dry-in", T_IN, True, POLICY_LOCKED), ("dry-out", T_OUT, True, POLICY_LOCKED)):
        kicks, out, own_ran, rc = run(tag, now, dry, pol)
        acted = would(out) if dry else set(kicks)          # dry-run só loga «WOULD restart» (nenhum kickstart); real: o que o launchctl falso recebeu
        in_window = now == T_IN
        check("[%s] o script rodou sem erro (rc %s; saída: %s)" % (tag, rc, out.strip()[-200:]), rc == 0)
        check("[%s] trancado (notify_only_locked) agiu: %s" % (tag, sorted(acted & LOCKED)), not (acted & LOCKED))
        check("[%s] o guardado próprio do demand-dashboard RODOU (a autorização do Athos é só do restart manual)" % tag, not own_ran)
        check("[%s] closure-only agiu (staleness cosmética): %s" % (tag, sorted(acted & CLOSURE)), not (acted & CLOSURE))
        check("[%s] %d serviço(s) cuja única prova é o símbolo de fan-out `shared_data_dir` agiram: %s" % (tag, len(acted & HUB_ONLY), sorted(acted & HUB_ONLY)), not (acted & HUB_ONLY))
        check("[%s] controle positivo: %s (símbolo próprio, plain) deveria reiniciar" % (tag, PLAIN_OWN), PLAIN_OWN in acted)
        for w in WINDOW_OWN:
            check("[%s] controle positivo: %s (símbolo próprio, window, %s da janela) %s" % (tag, w, "dentro" if in_window else "fora",
                  "deveria reiniciar" if in_window else "não deveria reiniciar"), (w in acted) == in_window)
        check("[%s] o log não diz que o fan-out segurou os serviços" % tag, "fan-out" in out)
finally:
    shutil.rmtree(TMP, ignore_errors=True)

if FAILS:
    print("repro VERMELHO: %d falha(s)" % len(FAILS))
    sys.exit(1)
print("repro verde")
