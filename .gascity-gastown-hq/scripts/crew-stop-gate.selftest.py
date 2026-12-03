#!/usr/bin/env python3
"""Selftest hermético do crew-stop-gate.py (ga-gjako09). Sem rede, sem bd/tmux reais, sem tocar em .gc: tudo em diretório temporário,
com `bd` e `tmux` falsos. Cobre: o bloqueio (in_progress e open P0/P1 exec:auto), os 4 escapes (a pergunta ao Athos, b tarefa de fundo,
c espera declarada, d anti-laço), o terceiro estado (leitura que falha → «nao-sei», contado, nunca bloqueia), o rollout (lista de sessões,
chave de desligar, pool fora) e MUTANTES: o mesmo hook com uma regra arrancada tem de FALHAR no caso que a protege (teste que só passa
não prova nada). Saída 0 = tudo certo."""
from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

HOOK = Path(__file__).with_name("crew-stop-gate.py")
FALHAS: list[str] = []
OKS = 0

FAKE_BD = r"""#!/bin/sh
store=""; status=""
while [ $# -gt 0 ]; do case "$1" in -C) store=$2; shift;; --status) status=$2; shift;; esac; shift; done
f="$FAKE_BD_DIR/$(basename "$store").$status.json"
[ -f "$f" ] || { echo "fake bd: sem fixture $f" >&2; exit 1; }
[ "$(cat "$f")" = EMPTYOUT ] && exit 0
cat "$f"
"""
FAKE_TMUX = r"""#!/bin/sh
{ [ -n "$FAKE_TMUX_FILE" ] && [ -f "$FAKE_TMUX_FILE" ]; } || { echo "fake tmux: no server" >&2; exit 1; }
cat "$FAKE_TMUX_FILE"
"""
TELA_OCIOSA = "✻ Worked for 1m · done 11:44 AM\n──────\n❯ \n──────\n  [Fable 5.2] ctx: 27%\n  ⏵⏵ bypass permissions on · ↓ to manage\n"
TELA_COM_SHELL = TELA_OCIOSA.replace("on · ↓ to manage", "on · 1 shell · ← 1 agent · ↓ to manage")


def check(nome: str, cond: bool, detalhe: str = "") -> None:
    global OKS
    if cond:
        OKS += 1
    else:
        FALHAS.append(nome + (f"  [{detalhe}]" if detalhe else ""))


def bead(id_="ga-x1", assignee="oracle-wa", status="in_progress", prio=1, labels=("exec:auto",), meta=None, tipo="task", titulo="Trabalho X"):
    return {"id": id_, "assignee": assignee, "status": status, "priority": prio, "labels": list(labels),
            "metadata": meta or {}, "issue_type": tipo, "title": titulo}


def linha_user(txt="faz isso"):
    return {"type": "user", "message": {"role": "user", "content": txt}}


def tool_use(nome):
    return [{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "vou"}, {"type": "tool_use", "id": "t1", "name": nome, "input": {}}]}},
            {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t1", "content": "ok"}]}}]


class Cena:
    """Um diretório temporário com tudo que o hook lê, e um jeito de rodá-lo."""

    def __init__(self):
        self.d = Path(tempfile.mkdtemp(prefix="csg-selftest-"))
        for s in ("hq", "wa"):
            (self.d / s).mkdir()
        (self.d / "bd").mkdir()
        (self.d / "fake-bd").write_text(FAKE_BD)
        (self.d / "fake-tmux").write_text(FAKE_TMUX)
        for f in ("fake-bd", "fake-tmux"):
            (self.d / f).chmod(0o755)
        (self.d / ".gc").mkdir()
        (self.d / ".gc/crew-stop-gate.sessions").write_text("# rollout\noracle-wa  # primeira crew\n")
        self.alias = "oracle-wa"
        self.origin = "manual"
        self.tela = TELA_OCIOSA
        self.entradas = [linha_user(), *tool_use("Bash")]
        self.stdin: str | None = None
        self.ativo = False
        for s in ("hq", "wa"):
            self.bd(s, "in_progress", [])
            self.bd(s, "open", [])

    def bd(self, store, status, conteudo):
        txt = conteudo if isinstance(conteudo, str) else json.dumps(conteudo)
        (self.d / "bd" / f"{store}.{status}.json").write_text(txt)

    def sem_bd(self, store, status):
        (self.d / "bd" / f"{store}.{status}.json").unlink()

    @property
    def log(self) -> Path:
        return self.d / ".gc/logs/crew-stop-gate.log"

    def linhas_log(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def rodar(self):
        tr = self.d / "transcript.jsonl"
        if self.entradas is not None:
            tr.write_text("\n".join(json.dumps(e) for e in self.entradas) + "\n")
        (self.d / "tela.txt").write_text(self.tela) if self.tela is not None else None
        env = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.d),
            "CREW_STOP_GATE_CITY": str(self.d), "CREW_STOP_GATE_STORES": f"{self.d}/hq {self.d}/wa",
            "CREW_STOP_GATE_BD": str(self.d / "fake-bd"), "CREW_STOP_GATE_TMUX": str(self.d / "fake-tmux"),
            "FAKE_BD_DIR": str(self.d / "bd"), "TMUX_PANE": "%1", "GC_ALIAS": self.alias, "GC_SESSION_ORIGIN": self.origin,
            "GC_SESSION_ID": "ga-wisp-selftest", "CREW_STOP_GATE_BD_TIMEOUT": "5",
        }
        if self.tela is not None:
            env["FAKE_TMUX_FILE"] = str(self.d / "tela.txt")
        entrada = self.stdin if self.stdin is not None else json.dumps({"stop_hook_active": self.ativo, "transcript_path": str(tr), "session_id": "s1"})
        p = subprocess.run([sys.executable, str(HOOK)], input=entrada, capture_output=True, text=True, env=env, timeout=60)
        return p.returncode, p.stdout, p.stderr

    def limpar(self):
        shutil.rmtree(self.d, ignore_errors=True)


def bloqueou(out: str) -> bool:
    try:
        return json.loads(out).get("decision") == "block"
    except ValueError:
        return False


def ultimo_motivo(c: Cena) -> str:
    ls = c.linhas_log()
    return ls[-1] if ls else ""


# ───────────────────────────── casos ─────────────────────────────

def caso_bloqueio():
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-ip1", "oracle-wa", "in_progress", titulo="Reparo do relatório")])
    rc, out, _ = c.rodar()
    check("bloqueio/in_progress: exit 0 e decision=block", rc == 0 and bloqueou(out), out[:200])
    check("bloqueio: a razão traz o id da bead e «continue ou declare a espera»", "ga-ip1" in out and "declare a espera" in out and "wait.until" in out, out[:300])
    check("bloqueio: o log tem decisao=bloqueou com a bead", "decisao=bloqueou" in ultimo_motivo(c) and "bead=ga-ip1" in ultimo_motivo(c), ultimo_motivo(c))
    c.limpar()

    c = Cena()
    c.bd("wa", "open", [bead("wa-op0", "oracle-wa", "open", prio=0)])
    rc, out, _ = c.rodar()
    check("bloqueio/open P0 exec:auto (store do WA)", bloqueou(out), out[:200])
    c.limpar()

    # o caso real do dia 03/12: a bead era open P0 e o vigia só olhava in_progress
    c = Cena()
    c.alias = "oracle-wa-gawispi9dp0g"        # sufixo de sessão do tmux é a mesma crew
    c.bd("wa", "open", [bead("wa-uyrplx", "oracle-wa", "open", prio=0)])
    rc, out, _ = c.rodar()
    check("bloqueio: GC_ALIAS com sufixo -gawisp casa o assignee da crew", bloqueou(out), out[:200])
    c.limpar()


def caso_nao_pendentes():
    # cada uma destas NÃO pode bloquear (sem-bead-pendente)
    casos = {
        "open P2": [bead("a", status="open", prio=2)],
        "open P0 sem exec:auto": [bead("a", status="open", prio=0, labels=())],
        "de outra sessão": [bead("a", assignee="mila-wa")],
        "next-action:mayor": [bead("a", labels=("exec:auto", "next-action:mayor"))],
        "aguarda:athos": [bead("a", labels=("exec:auto", "aguarda:athos"))],
        "gate:reviewing": [bead("a", labels=("exec:auto", "gate:reviewing"))],
        "épico": [bead("a", tipo="epic")],
    }
    for nome, lista in casos.items():
        c = Cena()
        st = "open" if nome.startswith("open") else "in_progress"
        c.bd("hq", st, lista)
        rc, out, _ = c.rodar()
        check(f"não-pendente ({nome}): não bloqueia", rc == 0 and out == "" and "motivo=sem-bead-pendente" in ultimo_motivo(c), out[:100] + "|" + ultimo_motivo(c))
        c.limpar()


def esc_a():
    # (a) último tool_use do turno = AskUserQuestion
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.entradas = [linha_user(), *tool_use("Bash"), *tool_use("AskUserQuestion")]
    rc, out, _ = c.rodar()
    check("escape (a): AskUserQuestion no fim do turno libera", out == "" and "motivo=pergunta-ao-athos" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    # AskUserQuestion de um turno ANTERIOR não vale
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.entradas = [linha_user(), *tool_use("AskUserQuestion"), linha_user("respondi: A"), *tool_use("Bash")]
    rc, out, _ = c.rodar()
    check("escape (a): pergunta de turno anterior NÃO libera", bloqueou(out), out[:100])
    c.limpar()


def esc_b():
    # (b) tarefa de fundo viva no rodapé
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.tela = TELA_COM_SHELL
    rc, out, _ = c.rodar()
    check("escape (b): «1 shell» no rodapé libera", out == "" and "motivo=tarefa-em-segundo-plano" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.tela = TELA_OCIOSA.replace("on · ↓", "on · 0 shells · ↓")
    rc, out, _ = c.rodar()
    check("escape (b): «0 shells» NÃO libera", bloqueou(out), out[:100])
    c.limpar()


def esc_c():
    # (c) espera declarada
    futuro = (datetime.now(timezone.utc) + timedelta(hours=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
    passado = (datetime.now(timezone.utc) - timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": futuro, "wait.reason": "gate do ga-zzz"})])
    rc, out, _ = c.rodar()
    check("escape (c): wait.until no futuro + wait.reason libera", out == "" and "motivo=espera-declarada" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": str(int(time.time()) + 7200), "wait.reason": "epoch também vale"})])
    rc, out, _ = c.rodar()
    check("escape (c): wait.until em epoch segundos libera", out == "" and "espera-declarada" in ultimo_motivo(c), out[:100])
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": passado, "wait.reason": "x"})])
    rc, out, _ = c.rodar()
    check("escape (c): espera VENCIDA bloqueia e diz que venceu", bloqueou(out) and "espera vencida" in out, out[:300])
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": futuro})])
    rc, out, _ = c.rodar()
    check("escape (c): wait.until sem wait.reason bloqueia", bloqueou(out) and "sem wait.reason" in out, out[:300])
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": "amanhã cedo", "wait.reason": "x"})])
    rc, out, _ = c.rodar()
    check("escape (c): wait.until ilegível bloqueia (não vira espera)", bloqueou(out) and "ilegível" in out, out[:300])
    c.limpar()
    # duas beads: uma em espera, outra não → bloqueia pela segunda
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-w1", meta={"wait.until": futuro, "wait.reason": "x"}), bead("ga-w2")])
    rc, out, _ = c.rodar()
    check("escape (c): espera de UMA bead não libera a outra", bloqueou(out) and "ga-w2" in out and "ga-w1" not in out.split("\\n\\n")[0], out[:300])
    c.limpar()


def esc_d():
    # (d) anti-laço: stop_hook_active já true → nunca bloqueia de novo
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.ativo = True
    rc, out, _ = c.rodar()
    check("escape (d): stop_hook_active=true libera, sem segundo bloqueio", rc == 0 and out == "" and "motivo=stop-hook-ativo" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    # primeiro bloqueio e depois a segunda parada (ativo=true): sequência completa
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    _, o1, _ = c.rodar()
    c.ativo = True
    _, o2, _ = c.rodar()
    check("anti-laço: 1ª parada bloqueia, 2ª (stop_hook_active) passa", bloqueou(o1) and o2 == "", f"{o1[:60]}|{o2[:60]}")
    check("anti-laço: uma linha de log por decisão (2)", len(c.linhas_log()) == 2, str(c.linhas_log()))
    c.limpar()


def nsei_bd():
    # todo store falha → nao-sei, contado, nunca bloqueia
    c = Cena()
    for s in ("hq", "wa"):
        for st in ("in_progress", "open"):
            c.sem_bd(s, st)
    rc, out, _ = c.rodar()
    check("nao-sei: bd falhando (rc≠0) em tudo não bloqueia", rc == 0 and out == "" and "motivo=nao-sei:beads" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    check("nao-sei: 1º «nao-sei» conta n=1", " n=1" in ultimo_motivo(c), ultimo_motivo(c))
    c.rodar()
    check("nao-sei: o contador acumula (n=2)", " n=2" in ultimo_motivo(c), ultimo_motivo(c))
    c.limpar()

    for nome, conteudo in (("saída vazia", "EMPTYOUT"), ("JSON ruim", "{nao eh json"), ("JSON que não é lista", '{"a":1}')):
        c = Cena()
        c.bd("hq", "in_progress", conteudo)
        c.bd("hq", "open", conteudo)
        c.bd("wa", "in_progress", conteudo)
        c.bd("wa", "open", conteudo)
        rc, out, _ = c.rodar()
        check(f"nao-sei: bd com {nome} não é «nenhuma bead»", out == "" and "motivo=nao-sei:beads" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
        c.limpar()


def nsei_parcial():
    # um store cai mas o outro achou bead pendente → ainda bloqueia
    c = Cena()
    c.sem_bd("hq", "in_progress")
    c.sem_bd("hq", "open")
    c.bd("wa", "in_progress", [bead("wa-ok")])
    rc, out, _ = c.rodar()
    check("nao-sei: store que falha não apaga bead achada em outro", bloqueou(out) and "wa-ok" in out, out[:200])
    c.limpar()
    # um store cai e os outros dizem «nenhuma» → NÃO é «nenhuma bead»
    c = Cena()
    c.sem_bd("hq", "open")
    rc, out, _ = c.rodar()
    check("nao-sei: um store mudo + os outros vazios = nao-sei, não sem-bead-pendente", out == "" and "nao-sei:beads" in ultimo_motivo(c) and "falhas=hq/open" in ultimo_motivo(c), ultimo_motivo(c))
    c.limpar()


def nsei_outros():
    # transcript ausente / tela indisponível / stdin lixo
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.stdin = json.dumps({"stop_hook_active": False, "transcript_path": "/nao/existe/t.jsonl"})
    rc, out, _ = c.rodar()
    check("nao-sei: transcript ausente não bloqueia", out == "" and "nao-sei:transcript" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.tela = None                     # sem FAKE_TMUX_FILE: o tmux falso sai com rc 1
    rc, out, _ = c.rodar()
    check("nao-sei: tmux indisponível não bloqueia", out == "" and "nao-sei:tela" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.stdin = "isto não é json"
    rc, out, _ = c.rodar()
    check("nao-sei: stdin que não é JSON não bloqueia", rc == 0 and out == "" and "nao-sei:stdin" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    (c.d / ".gc/crew-stop-gate.sessions").unlink()
    (c.d / ".gc/crew-stop-gate.sessions").mkdir()      # existe mas não abre como arquivo
    rc, out, _ = c.rodar()
    check("nao-sei: lista de sessões ilegível não bloqueia", out == "" and "nao-sei:lista-de-sessoes" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()


def caso_escapes():
    esc_a(); esc_b(); esc_c(); esc_d()


def caso_nao_sei():
    nsei_bd(); nsei_parcial(); nsei_outros()


def caso_rollout():
    c = Cena()
    c.alias = "mila-wa"
    c.bd("hq", "in_progress", [bead(assignee="mila-wa")])
    rc, out, _ = c.rodar()
    check("rollout: sessão fora da lista passa calada, sem log", rc == 0 and out == "" and c.linhas_log() == [], out[:100] + str(c.linhas_log()))
    c.limpar()

    c = Cena()
    (c.d / ".gc/crew-stop-gate.sessions").unlink()
    c.bd("hq", "in_progress", [bead()])
    rc, out, _ = c.rodar()
    check("rollout: lista ausente = hook inerte (sem bloqueio, sem log)", rc == 0 and out == "" and c.linhas_log() == [], out[:100])
    c.limpar()

    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    (c.d / ".gc/crew-stop-gate.off").write_text("")
    rc, out, _ = c.rodar()
    check("chave de desligar: .gc/crew-stop-gate.off libera e registra", out == "" and "motivo=desligado" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()

    # pool fora do escopo, mesmo listado
    for alias, origem in (("gastown.dog", "ephemeral"), ("wa-worker", "manual"), ("gate-reviewer-remote-adhoc-923011f710", "manual")):
        c = Cena()
        (c.d / ".gc/crew-stop-gate.sessions").write_text(alias + "\noracle-wa\n")
        c.alias, c.origin = alias, origem
        c.bd("hq", "in_progress", [bead(assignee=alias)])
        rc, out, _ = c.rodar()
        check(f"escopo: {alias} (pool/revisor) nunca é bloqueado, nem listado", rc == 0 and out == "" and c.linhas_log() == [], out[:100])
        c.limpar()

    # Mayor: os 3 grafismos são o mesmo alias
    for graf in ("gastown__mayor", "gastown.mayor", "mayor"):
        c = Cena()
        (c.d / ".gc/crew-stop-gate.sessions").write_text("mayor\n")
        c.alias = graf
        c.bd("hq", "in_progress", [bead(assignee="gastown.mayor")])
        rc, out, _ = c.rodar()
        check(f"Mayor: GC_ALIAS={graf} casa a lista «mayor» e o assignee gastown.mayor", bloqueou(out), out[:100])
        c.limpar()

    # sem identidade: sai calado
    c = Cena()
    c.alias = ""
    rc, out, _ = c.rodar()
    check("identidade: sem GC_ALIAS/GC_SESSION_NAME o hook sai calado", rc == 0 and out == "" and c.linhas_log() == [])
    c.limpar()


def caso_log_e_robustez():
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-l1")])
    c.rodar()
    c.bd("hq", "in_progress", [])
    c.rodar()
    ls = c.linhas_log()
    check("log: uma linha por decisão, com carimbo, alias e decisao=", len(ls) == 2 and all(l.startswith("[20") and "[crew-stop-gate] alias=oracle-wa decisao=" in l for l in ls), str(ls))
    c.limpar()

    # log não gravável não derruba o turno
    c = Cena()
    c.bd("hq", "in_progress", [bead("ga-l2")])
    (c.d / ".gc/logs").write_text("é um arquivo, não um diretório")
    rc, out, _ = c.rodar()
    check("robustez: log impossível de gravar ainda bloqueia e sai 0", rc == 0 and bloqueou(out), out[:100])
    c.limpar()

    # transcript grande e com linha corrompida: lê o fim, pula a linha ruim
    c = Cena()
    c.bd("hq", "in_progress", [bead()])
    c.entradas = [linha_user(), *tool_use("AskUserQuestion")]
    rc, out, _ = c.rodar()
    tr = c.d / "transcript.jsonl"
    tr.write_text("linha corrompida {{{\n" + tr.read_text())
    c.entradas = None
    rc, out, _ = c.rodar()
    check("transcript com linha corrompida: pula a ruim e acha a pergunta", out == "" and "pergunta-ao-athos" in ultimo_motivo(c), out[:100] + ultimo_motivo(c))
    c.limpar()


# ───────────────────────────── mutantes ─────────────────────────────

def mutante(nome: str, velho: str, novo: str, caso) -> None:
    """Arranca UMA regra do hook; o caso que a protege tem de FALHAR. Se o mutante sobrevive, o teste não prova a regra."""
    src = HOOK.read_text()
    if velho not in src:
        check(f"mutante «{nome}»: o trecho a arrancar existe no hook", False, velho[:60])
        return
    tmp = Path(tempfile.mkdtemp(prefix="csg-mut-")) / "crew-stop-gate.py"
    tmp.write_text(src.replace(velho, novo, 1))
    antes = len(FALHAS)
    global OKS
    oks_antes = OKS
    caso(tmp)
    novas = len(FALHAS) - antes
    del FALHAS[antes:]               # as falhas do mutante são o resultado ESPERADO: não contam como falha da suíte
    OKS = oks_antes
    check(f"mutante «{nome}» morre (o teste correspondente falha sem a regra)", novas > 0)
    shutil.rmtree(tmp.parent, ignore_errors=True)


def com_hook(hook: Path, fn):
    def corre():
        antigo = globals()["HOOK"]
        globals()["HOOK"] = hook
        try:
            fn()
        finally:
            globals()["HOOK"] = antigo
    return corre


def mutantes():
    mutante("sem anti-laço", 'if entrada.get("stop_hook_active") is True:', "if False:", lambda h: com_hook(h, esc_d)())
    mutante("sem escape da pergunta", 'if ultimo_tool_do_turno(entradas) == "AskUserQuestion":', "if False:", lambda h: com_hook(h, esc_a)())
    mutante("sem escape de tarefa de fundo", "if tarefa_de_fundo(tela):", "if False:", lambda h: com_hook(h, esc_b)())
    mutante("espera vencida vale", "if t <= agora:", "if False:", lambda h: com_hook(h, esc_c)())
    mutante("espera sem motivo vale", 'if not str(motivo or "").strip():', "if False:", lambda h: com_hook(h, esc_c)())
    mutante("leitura que falha vira «vazio»", "if rc != 0 or not (out or \"\").strip():\n        return None", "if rc != 0 or not (out or \"\").strip():\n        return []", lambda h: com_hook(h, nsei_bd)())
    mutante("tela indisponível bloqueia", "if tela is None:\n        return liberar(alias, \"nao-sei:tela\", sessao=sid)", "if tela is None:\n        tela = \"\"", lambda h: com_hook(h, nsei_outros)())
    mutante("sem lista de sessões (age em todas)", "if alias not in lista:", "if False:", lambda h: com_hook(h, caso_rollout)())
    mutante("sem chave de desligar", "if KILL.exists():", "if False:", lambda h: com_hook(h, caso_rollout)())
    mutante("pool entra no escopo", "or POOL_RE.search(alias)", "", lambda h: com_hook(h, caso_rollout)())
    mutante("open P2 conta", "return isinstance(pr, int) and pr <= 1 and", "return isinstance(pr, int) and", lambda h: com_hook(h, caso_nao_pendentes)())
    mutante("aguarda:* conta como pendente", 'NAO_PENDENTE_PREFIXOS = ("next-action:", "waiting-on:", "aguarda:", "blocked")', 'NAO_PENDENTE_PREFIXOS = ("next-action:", "waiting-on:", "blocked")', lambda h: com_hook(h, caso_nao_pendentes)())


def main() -> int:
    if not HOOK.exists():
        print(f"FALHA: {HOOK} não existe")
        return 1
    for caso in (caso_bloqueio, caso_nao_pendentes, caso_escapes, caso_nao_sei, caso_rollout, caso_log_e_robustez):
        caso()
    mutantes()
    if FALHAS:
        print(f"crew-stop-gate.selftest: {len(FALHAS)} FALHA(S), {OKS} ok")
        for f in FALHAS:
            print("  ✗", f)
        return 1
    print(f"crew-stop-gate.selftest: OK ({OKS} verificações, 12 mutantes mortos)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
