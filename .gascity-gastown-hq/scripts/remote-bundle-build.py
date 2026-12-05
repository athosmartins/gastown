#!/usr/bin/env python3
"""remote-bundle-build.py — monta o BUNDLE de settings/hooks (e, opcionalmente, skills) que uma sessão
Claude no servidor Hetzner carrega no lugar do que o mini tem em ~/.claude, <city>/.gc/settings.json e
<workdir do papel>/.claude (ga-2hd02v.1, desenho do ga-ukxa3k).

Contents
  Uso · O que entra · Por que falha em vez de copiar · Saída · Códigos de saída

USO
  remote-bundle-build.py build --city C --claude-home ~/.claude --role dog --role-dir C/.gc/agents/dogs/gastown.dog-1 \
      --remote-root /home/runner/gt-remote/bundle --remote-home /home/runner --out OUT [--skills [--exclude-skill NOME]...] [--session-path DIR:DIR...]
      (--session-path leva o ambiente de shell LIMPO da sessão em OUT/zdot/ — ver abaixo; sem a opção o bundle não tem zdot e nada muda)
      (--guard-layer session, ga-w7qwl1.2.7: o bundle de um host cujo ~/.claude é de outra pessoa (o MBP); sem a opção, `home`, o do servidor — ver "CAMADA DA SESSÃO")
      (--skills deixa de fora, POR NOME, as de SKILLS_NOT_ON_SERVER (3, CPF/CNPJ) e SKILLS_MINI_ONLY (3, caminho do mini); --exclude-skill acrescenta nomes; o manifest lista `excluded_skills` e,
       para nome que não existe em skills/, `excluded_skills_missing` + aviso no stderr — a guarda de CPF/CNPJ continua valendo para as demais)
  remote-bundle-build.py verify OUT         # re-hasheia os arquivos e confere com o manifest (inclui o bit de execução, lido do modo, e o
                                          bundle_hash; pasta ou arquivo ilegível, symlink no lugar de arquivo e arquivo a mais são diferença, não "limpo")

O QUE ENTRA (cada hook tem UM veredito, na tabela POLICY):
  keep  — o script é portável (bash/jq/python3, sem nada de macOS) e é copiado para home/.claude/hooks/;
  swap  — o hook do mini não serve no servidor mas NÃO pode sumir: `gt tap guard cross-clone-block` (usa o binário gt e o layout de clones
          do mini) entra como `python3 -I {remote_home}/.claude/hooks/remote-clone-guard.py || exit 2` (com `"onFailure": "block"`) — em PreToolUse para Bash e também
          para Edit|Write|MultiEdit|NotebookEdit — e o remote-clone-guard.py vai junto (ga-2hd02v.1.5). `|| exit 2` porque hook que sai 1 ou
          127 (python3 ausente, arquivo apagado) falha ABERTO. O `if: Bash(git -C *)` do original não se repete: o guarda decide por dentro;
  shim  — o comando só chama `gc` (handoff, prime, nudge drain, mail check) e fica como está: no servidor `gc` é o
          atalho ssh→mini (fatia seguinte). É comparado INTEIRO, sem strip nem normalização (SHIM_RE.fullmatch): o PATH é o
          literal que o gc injeta, variável só GC_*, argumentos sem caractere de controle nem ; & | ` $ ( ) < >, e o
          subcomando executado é o do token que decidiu. O manifest lista o que o atalho precisa aceitar (shim_needs): o
          subcomando e os argumentos, exatamente como são enviados;
  drop  — não se aplica no servidor (TCC do macOS, FUSE, ntfy com tópico privado, experimento de log local, o clone vivo de produção do mini...). Só some o hook que a
          POLICY classificou: o trecho do comando escolhe a linha, mas o comando INTEIRO tem que ter a forma dele — script em
          ~/.claude/hooks/<nome do token>, `gt tap guard cross-clone-block` (swap; gt com ~/.local/bin/ opcional), `python3 -I <cidade>/scripts/<nome do token>`
          (live-clone-git-guard.py, só em PreToolUse; espaço/TAB no fim passam, ~, argumento, `&&`, `;` e newline não: ga-2w0hiow) ou o PREFIXO do wrapper
          `: <marcador>; P='<cidade>/scripts/<marcador>.sh'; [ -f "$P" ] || ` (a cauda do wrapper é gerada e não é lida: o manifest guarda o
          sha256 do comando inteiro). Guarda irmã (`gt tap guard dangerous-command`) ou comando com algo a mais NÃO é descartado: recusa.
  Dois ajustes SÓ do bundle (ga-2hd02v.1.5.9, decisões do Mayor 17/10; o settings do mini nunca é tocado): (1) os 2 hooks gc de UserPromptSubmit (`gc nudge drain`,
  `gc mail check`) ganham `"timeout": 120` (segundos) — o claude cancela hook de prompt em 30 s e o `mail check` do servidor, que vai ao mini por ssh, chega a 30 s
  (p95 23 s MEDIDO); um prazo MAIOR que o mini já tenha fica (nunca encurta) e prazo ilegível recusa; `gc prime` e `gc handoff` ficam como estão; (2) o settings de USUÁRIO
  do bundle fixa `env.DISABLE_AUTOUPDATER=1` (o claude do servidor sobe por push-bundle, não sozinho no meio de uma sessão). O manifest registra os dois: `timeout` no hook e
  `pinned_env` (o que o builder FIXOU, separado do que veio do mini).
  zdot/ (só com --session-path, ga-w7qwl1.1.5; é o que o launcher aponta em ZDOTDIR e CLAUDE_ENV_FILE): `.zshenv`, `.zprofile` e `.zshrc` só fixam o PATH
          EXPLÍCITO da sessão (atalho primeiro, depois só pastas fixas do sistema — nunca ~/.local/bin nem ~/go/bin do usuário) e `env.sh` repete o PATH e dá
          `unalias`/`unset -f` em bd gc gate-done dolt: o claude carrega funções e aliases do ~/.zshrc real no snapshot do shell, e o env.sh roda DEPOIS dele a cada comando.
          Cada pasta do PATH tem que ser uma das fixas do sistema (SYS_DIRS) ou ficar sob a pasta-mãe de --remote-root (gt-remote/); outra coisa → exit 3.
  CAMADA DA SESSÃO (--guard-layer session, ga-w7qwl1.2.7; Athos 12/10: o framework não toca o ~/.claude pessoal do MBP): NADA vai para {remote_home}/.claude. O guarda sai em guard/ (sempre, não só
          com swap) e o city/settings.json — o arquivo do `--settings` da sessão, o único que só o `claude` aberto pelo provider carrega — ganha o PreToolUse do guarda para Bash e para
          Edit|Write|MultiEdit|NotebookEdit e `"disableAllHooks": false` ESCRITO (MEDIDO no claude 2.1.314: um `disableAllHooks: true` no ~/.claude pessoal ou na pasta do projeto desliga,
          calado, o hook que vem do `--settings`; o `false` no próprio `--settings` vence os dois). A camada de USUÁRIO do mini não é lida nem entregue (o MBP tem a dele); hook `keep` em city/role
          recusa (o script iria para {remote_home}/.claude/hooks). Sem a opção (`home`, o Hetzner) a saída é a de sempre, byte a byte.
  Chaves de settings fora da lista de portáveis (modelo, statusLine, plugins...) são descartadas e registradas.
  Regra `ask` de permissão vira `deny` (ga-2hd02v.1.5): no servidor não há quem aperte a tecla, e `ask` explícita vale MESMO com
  --dangerously-skip-permissions — MEDIDO lá: `rm -rf` com só o `ask` fica parado num "Do you want to proceed?" sem fim; com `deny` é negado na hora.
  A contagem por camada vai em manifest.json → asks_to_deny.
  Só é lido o que está nomeado aqui: settings.local.json NUNCA entra (guarda permissões e segredos de sessões).

POR QUE FALHA EM VEZ DE COPIAR (três estados: sei que serve / sei que não serve / não sei — o último não vira "serve"):
  hook que não está na tabela (ou que só CONTÉM o token de uma linha, ou casa com mais de uma: vale para keep, shim e drop), grupo de hooks sem a lista `hooks`, comando de shim que ganhou mais coisa (newline, PATH
  diferente, variável que não é GC_*...), script `keep` com construção de macOS ou com
  caminho do mini, segredo, CPF/CNPJ/telefone, arquivo de dado (*.duckdb/*.db/*.csv/*.parquet/*.gz...), binário,
  symlink de skill que sai da cidade, pasta ilegível dentro de uma skill, `--skills` com a pasta vazia, ou qualquer `/Users/` sobrando no que seria enviado
  → exit 3 e NADA é escrito.

SAÍDA (OUT/): home/.claude/{settings.json,hooks/*} → {remote_home}/.claude/ (não existe com --guard-layer session; no lugar, guard/remote-clone-guard.py → {remote_root}/guard/) · city/settings.json → arquivo de --settings · zdot/* (com --session-path) → ZDOTDIR ·
  role/<papel>/.claude/{settings.json,skills/*} → .claude/ do diretório de trabalho da sessão · manifest.json (veredito
  por hook com `command` (a parte reconhecida) e `command_sha256` (do comando inteiro, drop inclusive), shim_needs, chaves descartadas, contagem de regras de permissão descartadas, sha256 de cada arquivo, bundle_hash — sem data/hora: mesma entrada, mesmo hash).

OUT: só é substituído se não existe, está vazio ou é um bundle que este builder gravou (manifest.json com version 1 e
  bundle_hash, e nada além do que o manifest lista); nunca se for (ou contiver) --city/--claude-home/--role-dir/--mini-home.
  Qualquer outra coisa em OUT, ou (com OUT existente) um OUT.old de troca anterior, → exit 3 e nada é apagado. OUT é resolvido (realpath) antes.

CÓDIGOS: 0 ok · 2 uso · 3 recusado (política/guarda/entrada ilegível/OUT que não é bundle deste builder ou não gravável) ·
  4 verify encontrou diferença ou não conseguiu ler o manifest, uma pasta ou um arquivo de OUT.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

REFUSED, MISMATCH = 3, 4


class Refused(Exception):
    pass


# (trecho do comando, veredito, motivo). O trecho só ESCOLHE a linha; quem decide é a forma: o comando INTEIRO tem que ser o hook que a
# linha classificou (keep, shim e drop), e comando que casa com nenhuma linha, ou com mais de uma, → Refused. Por isso o token de um drop
# nomeia o hook, não a família (`gt tap guard cross-clone-block`, não `gt tap guard`): uma guarda irmã cai em "sem veredito" em vez de sumir.
# O wrapper é a exceção declarada (WRAPPERS): o token é o marcador e o que se confere é o prefixo.
POLICY = [
    ("gc handoff", "shim", "ciclo de contexto: o gc de verdade roda no mini"),
    ("gc prime", "shim", "monta o prompt da sessão a partir do estado da cidade (mini)"),
    ("gc nudge drain", "shim", "entrega nudges pendentes à sessão"),
    ("gc mail check", "shim", "entrega mail pendente à sessão"),
    ("home-scan-guard", "drop", "guarda do TCC do macOS; no Linux não há TCC"),
    ("cut-output-shadow", "drop", "experimento em sombra; o log é local do mini e ninguém o agregaria"),
    ("ask-athos-relay", "drop", "barra o menu AskUserQuestion no pane de pool do MINI (ga-ij162cl); o servidor fica só com a camada 3 (varredura do mini pelo peek do provider, NÃO provado ao vivo) até o bundle levar o hook"),
    ("repro-lock-guard", "drop", "trava do teste que reproduz o bug (ga-89ix4m4): no mini o PreToolUse recusa editar o teste travado; o bundle do servidor AINDA não leva o hook (levá-lo é trabalho do builder), então no nó quem confere é o gate, que roda no mini e lê o git da submissão"),
    ("crew-stop-gate", "drop", "hook Stop das crews e do Mayor com bead própria pendente (ga-gjako09): lê o arquivo de sessões da cidade, o bd e o pane do tmux do MINI; a sessão remota é de pool (efêmera) e o próprio hook sai sem fazer nada nela"),
    ("fuse-avoidance.sh", "drop", "CloudStorage/Mobile Documents não existem no servidor"),
    ("ntfy-prompt-submit.sh", "drop", "tópico ntfy privado + CLI notify; o servidor não guarda segredo"),
    ("ntfy-on-stop.sh", "drop", "idem ntfy-prompt-submit.sh"),
    ("gt tap guard cross-clone-block", "swap", "usa o binário gt e o layout de clones do mini: no servidor vale o remote-clone-guard.py (território ~/gt-remote/git)"),
    ("live-clone-git-guard.py", "drop", "trava do clone VIVO de produção do mini (LCG_ROOTS, ~/gt/whatsapp_automation): no servidor esse clone não existe e a escrita em clone alheio é do remote-clone-guard.py"),
    ("enforce-multiple-choice-question.sh", "keep", "regra 1 do Athos vale em qualquer host (jq, falha aberta)"),
    ("enforce-mail-mcq-on-send.sh", "keep", "idem, no canal gc mail send (jq+python3, falha aberta)"),
    ("filter-bash-output.sh", "keep", "poupa tokens da cota compartilhada (jq)"),
    ("filter-test-output.sh", "keep", "idem"),
    ("filter-scraper-output.sh", "keep", "idem"),
    ("log-token-usage.sh", "keep", "grava só em ~/.claude/usage-analytics.jsonl do servidor"),
]
# drop em forma de wrapper: `: <marcador>; P='<cidade>/scripts/<marcador>.sh'; [ -f "$P" ] || <cauda gerada>` (home-scan-guard-activate.sh, overlays).
# O prefixo é conferido; a cauda é gerada e não é lida: o manifest guarda o sha256 do comando inteiro para ela ser auditável.
WRAPPERS = {"home-scan-guard", "cut-output-shadow", "ask-athos-relay", "repro-lock-guard"}
# drop do hook Stop das crews (ga-gjako09): wrapper em .py com arquivo de sessões e log sob a cidade; só o prefixo é conferido (a cauda gerada tem o sha256 no manifest), só no evento Stop.
STOP_GATES = {"crew-stop-gate"}
# drop de guarda do mini que roda de dentro da cidade (ga-2w0hiow): `python3 -I <cidade>/scripts/<token>`, a forma que o --selfcheck do próprio guarda exige. Só PreToolUse; o comando INTEIRO é conferido.
CITY_PY = {"live-clone-git-guard.py"}
GUARD, FILE_TOOLS = "remote-clone-guard.py", "Edit|Write|MultiEdit|NotebookEdit"
# O hook do guarda sai com `onFailure: "block"` (claude >= 2.1.295; o schema do 2.1.302 diz: falha = não iniciou, prazo estourado, saída fora de 0/2 ou JSON inválido, e "block" a conta como saída 2):
# sem o campo, o prazo do PRÓPRIO claude (600 s no PreToolUse, segundo a documentação; não conferido no binário) estourado deixa a chamada seguir sem conferência (MEDIDO com prazo de 2 s no teste). O `--selfcheck` do guarda aceita o campo (só esse valor) e continua aceitando o hook sem ele.
GUARD_ON_FAILURE = "block"
# Permissões da camada da SESSÃO (ga-w7qwl1.2.5, decisão do Mayor 09/11 02:23): o notebook é do dono e a sessão remota roda a bead de um canário. MEDIDO (claude 2.1.319 no mini, ver
# docs/research/ga-w7qwl1.2.5-ponto10/): sem `--dangerously-skip-permissions` o `defaultMode: manual` + `allow` fecham tudo que não está na lista; COM a flag (como o provider abre a sessão
# real) só o `deny` e o hook do guarda valem (`allow`, `defaultMode` e `ask` não barram nada). Por isso o que TEM de ser barrado está em `deny`, uma regra por buraco medido.
# Edit(./**) = o diretório de trabalho da sessão (o worktree da bead); `//caminho/**` absoluto com `*` deixava passar o clone de outra sessão e o `..` (medido).
SESSION_PERMS = {
    "defaultMode": "manual",
    "allow": ["Bash(bd show:*)", "Bash(bd comment:*)", "Bash(git add:*)", "Bash(git commit:*)", "Bash(git push origin HEAD:refs/heads/worker/*)", "Edit(./**)"],
    "deny": ["Bash(*--no-verify*)", "Bash(*--force*)", "Bash(*refs/heads/main*)", "Bash(*refs/heads/master*)", "Bash(*+HEAD*)", "Bash(git push*:*:*)",
             # além da lista do Mayor, medido sob a flag: `git push origin main` (sem refs/heads/) e `git push -f` rodavam; o prefixo `refs/heads/` não os pega
             "Bash(git push*main*)", "Bash(git push*master*)", "Bash(git push* -f*)",
             # revisao de seguranca (09/11), medido sob a flag no mini: `push --all`, `push --mirror`, `commit -n` e `push -uf` PASSAVAM. Isto fecha o que um agente confuso faria por habito;
             # NAO é fronteira: `sh -c "git push origin HEAD:refs/heads/ma\"\"in"` passa pelo texto e moveu a main no origin de teste. A fronteira é o hook do guarda (ou o origin), ver o runbook.
             "Bash(git push*--all*)", "Bash(git push*--mirror*)", "Bash(git push*--delete*)", "Bash(git push* -uf*)", "Bash(git push* -fu*)", "Bash(git commit* -n*)"],
}
# O shim é comparado INTEIRO (fullmatch, sem strip nem normalização): o que o builder decide é a string que vai para o servidor.
# O PATH é o literal que o gc injeta, não "qualquer coisa entre aspas"; variável só GC_*; nada de caractere de controle (newline = 2º comando).
GC_PATH = 'export PATH="$HOME/go/bin:$HOME/.local/bin:$PATH" && '
SHIM_RE = re.compile("(?:" + re.escape(GC_PATH) + r")?(?:GC_[A-Z_]+=[\w-]+ )*gc (handoff|prime|nudge drain|mail check)"
                     r"((?: [^\x00-\x1f\x7f;&|`$()<>]*)?)")
# Prazo dos 2 hooks gc de UserPromptSubmit NO BUNDLE do servidor (ga-2hd02v.1.5.9, decisão do Mayor 17/10): o claude cancela hook de prompt em 30 s
# e o `gc mail check` / `gc nudge drain` do servidor vão ao mini por ssh (MEDIDO: mail check p95 23 s, máx 30 s; nas últimas 60 transcrições de dog do mini,
# 148 cancelamentos de mail check e 38 de nudge drain). `timeout` é em SEGUNDOS no settings do claude. Só estes dois tokens e só em UserPromptSubmit:
# `gc prime` (SessionStart) e `gc handoff` (PreCompact) ficam como estão, e o settings do mini nunca é tocado — o prazo vale só no bundle.
UPS_SHIM_TOKENS = ("gc nudge drain", "gc mail check")
UPS_SHIM_TIMEOUT = 120
# O claude do servidor se atualizava sozinho no início da 1ª sessão (2.1.301 → 2.1.302, MEDIDO 17/10) e o symlink troca com sessão abrindo. A versão sobe por
# push-bundle, acompanhando a do mini; este env fica no settings de USUÁRIO do bundle (o que vai para {remote_home}/.claude/settings.json).
PINNED_ENV = {"DISABLE_AUTOUPDATER": "1"}

USER_KEYS = {"$schema", "cleanupPeriodDays", "env", "permissions", "hooks", "skipDangerousModePermissionPrompt",
             "skipAutoPermissionPrompt"}
CITY_KEYS = {"awaySummaryEnabled", "editorMode", "env", "hooks", "permissions", "remoteControlAtStartup",
             "skipDangerousModePermissionPrompt"}
ROLE_KEYS = {"autoMemoryEnabled", "claudeMdExcludes", "env", "hooks", "permissions", "remoteControlAtStartup",
             "skillOverrides", "autoCompactWindow", "deniedMcpServers", "disabledMcpjsonServers"}
KEYS = {"user": USER_KEYS, "city": CITY_KEYS, "role": ROLE_KEYS}

MAC_ONLY = re.compile(
    r"\b(osascript|launchctl|pbcopy|pbpaste|sysctl|mdfind|diskutil|caffeinate|taskpolicy|plutil|ioreg|pmset|vm_stat|"
    r"memory_pressure|sw_vers)\b|stat -f|date -[jv]\b|sed -i ?''|mktemp -t\b|base64 -D|/Library/|/Volumes/|/private/|/Users/")
RULE_MAC = re.compile(r"launchctl|osascript|/Users/|/Library/|/private/")
SECRETS = [
    ("chave de API", re.compile(r"sk-[A-Za-z0-9_-]{20,}")),
    ("token do GitHub", re.compile(r"gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}")),
    ("token do Slack", re.compile(r"xox[abprs]-[A-Za-z0-9-]{10,}")),
    ("chave AWS", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("chave privada", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("tópico ntfy", re.compile(r"ntfy\.sh/[A-Za-z0-9_-]{6,}")),
    ("CPF", re.compile(r"\b\d{3}\.\d{3}\.\d{3}-\d{2}\b")),
    ("CNPJ", re.compile(r"\b\d{2}\.\d{3}\.\d{3}/\d{4}-\d{2}\b")),
    ("telefone BR", re.compile(r"(?<![0-9A-Za-z])(?:(?:\+?55[\s-]?)?\(?[1-9][1-9]\)?[\s-]?(?:9\d{4}|[2-5]\d{3})[\s-]\d{4}"
                               r"|(?:\+?55)?[1-9][1-9]9\d{8})(?![0-9A-Za-z])")),
]
# Skills que NÃO vão ao servidor, por NOME (ga-2hd02v.1.5.2; decisão do Mayor, Q3): trazem valores em formato de CPF/CNPJ (consulta a cartório,
# prefeitura e TST) e o servidor não guarda dado de pessoa. A guarda de CPF/CNPJ de SECRETS NÃO é afrouxada por isso: uma 4ª skill com o mesmo formato recusa.
SKILLS_NOT_ON_SERVER = ("censec-inventario-extrajudicial", "cnd-municipal-pbh", "cnd-trabalhista-cndt")
# MEDIDO em 17/10 com as 18 skills do dog (o builder para na 1ª recusa, então a bead só conhecia as 3 de cima): outras 3 recusam, cada uma por UMA linha com caminho do mini
# (/Users/athos/gt/...: o daemon de anúncios do WA, o publicar_mockup.py, uma cópia da browser-control). São skills do WA que só funcionam com o mini; a guarda de /Users/ NÃO é afrouxada.
# Voltam ao servidor tirando o nome daqui quando a skill deixar de citar o mini (o aviso de nome inexistente denuncia lista velha).
SKILLS_MINI_ONLY = ("corrigir-imovel-do-anuncio", "rea-scraper-first", "wa-worker-session-protocol")
SKILL_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")  # nome exato de pasta em skills/: sem barra, sem glob
# PATH explícito da sessão (ga-w7qwl1.1.5): o shell da ferramenta Bash do claude NÃO pode achar o bd/dolt do usuário. Só entram pastas fixas do sistema e as de gt-remote/.
SYS_DIRS = ("/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin")
SESSION_DIR_RE = re.compile(r"/[A-Za-z0-9_./+-]+")  # vai entre aspas simples num arquivo de shell: sem espaço, aspa nem $
ZDOT_HEAD = "# gerado por remote-bundle-build.py --session-path (ga-w7qwl1.1.5): PATH explícito da sessão; nada do HOME do usuário\n"
# env.sh roda DEPOIS do snapshot do claude, ligado por `&&` ao comando: o último comando tem que sair 0 (`:`), e unalias de nome inexistente sai 1 (`|| :`)
ZDOT_ENV_TAIL = "unalias bd gc gate-done dolt 2>/dev/null || :\nunset -f bd gc gate-done dolt 2>/dev/null || :\n:\n"
DATA_SUFFIX = {".db", ".duckdb", ".sqlite", ".sqlite3", ".csv", ".parquet", ".gz", ".zip", ".tar", ".xlsx", ".pem", ".key"}
DATA_NAMES = {"settings.local.json", ".credentials.json", ".env"}
MAX_FILE = 512 * 1024


def listing_hash(items: dict[str, tuple[str, bool]]) -> str:  # items: caminho → (sha256 do conteúdo, bit de execução)
    return hashlib.sha256("".join(f"{int(ex)} {sha} {rel}\n" for rel, (sha, ex) in sorted(items.items())).encode()).hexdigest()


class Bundle:
    def __init__(self, a: argparse.Namespace):
        self.a = a
        self.session_layer = a.guard_layer == "session"
        self.city = Path(a.city).resolve()
        self.home = str(Path(a.mini_home).resolve())
        self.rules = [(str(self.city), a.remote_root + "/city"), (str(self.city.parent), a.remote_root + "/work"),
                      (self.home, a.remote_home)]
        self.files: dict[str, tuple[bytes, bool]] = {}
        self.hooks: list[dict] = []
        self.shim_needs: set[str] = set()
        self.dropped_keys: dict[str, list[str]] = {}
        self.dropped_rules: dict[str, int] = {}
        self.asks_to_deny: dict[str, int] = {}
        self.skill_count = 0
        self.excluded: list[str] = []          # skills que existiam em skills/ e ficaram de fora, por nome
        self.excluded_missing: list[str] = []  # nomes de exclusão que NÃO existem em skills/ (renomeada? removida?)
        self.swaps = 0
        self.pinned_env: dict[str, dict] = {}  # arquivo do bundle → env que o builder FIXOU (não veio do mini)

    def rewrite(self, s: str) -> str:
        # UMA passada só: o texto que uma regra escreve nunca é reescrito por outra (num destino que contém o home do mini, como o do MBP —
        # /Users/athos/gt-remote/bundle/... — a regra do home reescreveria de novo o que a da cidade acabou de escrever). Mais longa primeiro;
        # entre iguais vale a 1ª. Fronteira nos dois lados: gt-backup, gt2 e /xx/Users/... não são o caminho; sobram e a guarda de /Users/ recusa
        first = {}
        for old, new in self.rules:
            first.setdefault(old, new)
        rx = "|".join(re.escape(o) for o in sorted(first, key=len, reverse=True))
        return re.sub(r"(?<![\w.-])(?:" + rx + r")(?![\w.-])", lambda m: first[m.group(0)], s)

    def add(self, rel: str, data: bytes, ex: bool = False, allow: tuple = ()) -> None:
        name = Path(rel).name
        if name in DATA_NAMES or name.startswith(".env") or Path(rel).suffix.lower() in DATA_SUFFIX:
            raise Refused(f"{rel}: arquivo de dado/segredo não entra no bundle")
        if len(data) > MAX_FILE:
            raise Refused(f"{rel}: {len(data)} bytes passa do teto de {MAX_FILE}")
        if b"\0" in data:
            raise Refused(f"{rel}: binário não entra (só texto)")
        text = data.decode("utf-8", "replace")
        for what, rx in SECRETS:
            if rx.search(text):
                raise Refused(f"{rel}: parece conter {what}")
        # o destino pode ele mesmo começar em /Users/ (o MBP: /Users/athos/gt-remote/bundle): o que fica sob a raiz do bundle é o destino, não sobra do mini;
        # qualquer outro /Users/ continua recusando (vazio → nada a tirar e a guarda é a de sempre; o destino do servidor não tem /Users/).
        # Fronteira nos DOIS lados, como em rewrite(): /xx/Users/athos/gt-remote/bundle não é a raiz (tirá-la deixaria "/xx" e a guarda passaria)
        for d in allow:  # os destinos já validados (PATH da sessão em gt-remote/) são o destino, não sobra do mini
            text = text.replace(d, "")
        if "/Users/" in re.sub(r"(?<![\w.-])" + re.escape(self.a.remote_root.rstrip("/")) + r"(?![\w.-])", "", text):
            raise Refused(f"{rel}: caminho do mini (/Users/...) sobrando")
        self.files[rel] = (data, ex)

    def hook_verdict(self, src: str, event: str, matcher, cmd: str) -> str:
        # nenhuma linha casa → "sem veredito"; mais de uma → o comando junta hooks (o 1º token decidiria pelos outros): recusa nos dois
        hits = [row for row in POLICY if row[0] in cmd]
        if not hits:
            raise Refused(f"hook sem veredito em {src}/{event}: {cmd[:100]!r} — acrescente à POLICY (keep/shim/drop)")
        if len(hits) > 1:
            raise Refused(f"hook em {src}/{event} casa com {len(hits)} linhas da POLICY: o veredito veio de {hits[0][0]!r} mas o comando "
                          f"também traz {[h[0] for h in hits[1:]]}: {cmd[:100]!r}")
        token, verdict, why = hits[0]
        # a linha só ESCOLHEU o hook; o comando INTEIRO tem que ser ele, senão o que é decidido (a linha) não é o que o shell executa
        # (wrapper: só o prefixo é conferido, a cauda gerada não é lida — por isso o sha256 do comando inteiro vai para o manifest)
        if verdict == "shim":
            m = SHIM_RE.fullmatch(cmd)
            if not m:
                raise Refused(f"hook shim em {src}/{event} ganhou mais que um `gc ...`: {cmd[:100]!r}")
            if self.rewrite(cmd) != cmd:  # shim_needs tem que ser a string que VAI: reescrita de caminho não pode mexer nela
                raise Refused(f"hook shim em {src}/{event} tem caminho do mini: {cmd[:100]!r}")
            self.shim_needs.add(m.group(1) + m.group(2))
        elif token.endswith(".sh"):  # script em ~/.claude/hooks, keep ou drop
            m = re.fullmatch(r"(?:~|\$HOME|%s)/\.claude/hooks/([\w.-]+)" % re.escape(self.home), cmd)
            if not m:
                raise Refused(f"hook {verdict} em {src}/{event} não é só ~/.claude/hooks/<script>: {cmd[:100]!r}")
            if m.group(1) != token:  # o token casou por trecho do nome: script que ninguém classificou não vira keep nem é descartado
                raise Refused(f"hook {verdict} em {src}/{event}: {m.group(1)!r} só contém o token {token!r}, não é ele — classifique-o na POLICY")
            if verdict == "keep":
                self.keep_script(m.group(1))
        elif token in WRAPPERS:
            m = re.match(r": %s; P='%s/scripts/%s\.sh'; \[ -f \"\$P\" \] \|\| " % (token, re.escape(str(self.city)), token), cmd)
            if not m:
                raise Refused(f"hook {verdict} em {src}/{event} não é só o wrapper `: {token}; P='<cidade>/scripts/{token}.sh'; [ -f \"$P\" ] || ...`: "
                              f"{cmd[:100]!r}")
        elif token in STOP_GATES:
            c = re.escape(str(self.city))
            m = re.match(r": %s; P='%s/scripts/%s\.py'; F='%s/\.gc/%s\.sessions'; L='%s/\.gc/logs/%s\.log'; \[ -f \"\$P\" \] && \[ -s \"\$F\" \] \|\| exit 0; "
                         % (token, c, token, c, token, c, token), cmd)
            if not m:
                raise Refused(f"hook {verdict} em {src}/{event} não é só o wrapper `: {token}; P='<cidade>/scripts/{token}.py'; F=...; L=...; [ -f \"$P\" ] && [ -s \"$F\" ] || exit 0; ...`: {cmd[:100]!r}")
            if event != "Stop":  # hook de fim de turno: em outro evento não sei o que ele faria, e "não sei" não vira "descarta"
                raise Refused(f"hook {verdict} em {src}/{event}: {token!r} só é descartado em Stop")
        elif token == "gt tap guard cross-clone-block":
            m = re.fullmatch(r"(?:(?:~|\$HOME|%s)/\.local/bin/)?%s" % (re.escape(self.home), re.escape(token)), cmd)
            if not m:
                raise Refused(f"hook {verdict} em {src}/{event} não é só `{token}` (com ~/.local/bin/ opcional): {cmd[:100]!r}")
            if event != "PreToolUse":  # o guarda só tem sentido ANTES da chamada; em outro evento o swap seria uma guarda que não guarda
                raise Refused(f"hook swap em {src}/{event}: {token!r} só é trocado em PreToolUse")
        elif token in CITY_PY:
            # o interpretador, a opção e o caminho sob a cidade do build, EXATOS; só espaço/TAB no fim (não muda o que o shell roda). ~, $HOME, argumento, `&&`, `;` e newline recusam
            m = re.fullmatch(r"python3 -I %s/scripts/%s[ \t]*" % (re.escape(str(self.city)), re.escape(token)), cmd)
            if not m:
                raise Refused(f"hook {verdict} em {src}/{event} não é só `python3 -I <cidade>/scripts/{token}`: {cmd[:100]!r}")
            if event != "PreToolUse":  # trava que age ANTES da chamada: em outro evento não sei o que ela faria, e "não sei" não vira "descarta"
                raise Refused(f"hook {verdict} em {src}/{event}: {token!r} só é descartado em PreToolUse")
        else:  # linha da POLICY sem forma de comando conhecida: não sei o que ela classifica
            raise Refused(f"POLICY: a linha {token!r} ({verdict}) não tem forma de comando conhecida em hook_verdict")
        # `command` é só a parte RECONHECIDA (o resto de um wrapper não é lido) e `command_sha256` é do comando inteiro: o que foi
        # descartado fica auditável sem o manifest carregar texto que nenhuma forma conferiu
        self.hooks.append({"source": src, "event": event, "matcher": matcher, "verdict": verdict, "token": token, "reason": why,
                           "command": self.rewrite(m.group(0)), "command_sha256": hashlib.sha256(cmd.encode()).hexdigest(),
                           **({"replaced_by": self.guard_hook()["command"]} if verdict == "swap" else {})})
        return verdict

    def guard_hook(self) -> dict:
        where = f"{self.a.remote_root}/guard" if self.session_layer else f"{self.a.remote_home}/.claude/hooks"
        return {"type": "command", "command": f"python3 -I {where}/{GUARD} || exit 2", "onFailure": GUARD_ON_FAILURE}

    def session_guard(self, out: dict) -> None:
        """Camada da sessão: o guarda e o `disableAllHooks: false` ficam ESCRITOS no arquivo de --settings (o do usuário não é entregue e o do projeto/pessoal pode desligar hooks)."""
        pre = out.setdefault("hooks", {}).setdefault("PreToolUse", [])
        gh = self.guard_hook()
        # o swap do city (se houver) já pôs o guarda no grupo do Bash (junto de outros hooks) e/ou no de FILE_TOOLS: um grupo de mesmo matcher que já traz o guarda não ganha outro
        # (o guarda rodaria duas vezes); o veredito não depende da ordem (qualquer saída 2 bloqueia)
        want = [{"matcher": m, "hooks": [gh]} for m in ("Bash", FILE_TOOLS) if not any(g.get("matcher") == m and gh in g.get("hooks", []) for g in pre)]
        pre[:0] = want
        out["disableAllHooks"] = False
        perms = out.setdefault("permissions", {})
        if not isinstance(perms, dict):
            raise Refused("camada da sessão: permissions do city/settings.json não é objeto: sem como juntar a lista da sessão")
        perms["defaultMode"] = SESSION_PERMS["defaultMode"]
        for k in ("allow", "deny"):
            cur = perms.get(k, [])
            if not isinstance(cur, list):
                raise Refused(f"camada da sessão: permissions.{k} do city/settings.json não é lista: sem como juntar a lista da sessão")
            perms[k] = cur + [x for x in SESSION_PERMS[k] if x not in cur]
        self.session_perms = {"defaultMode": perms["defaultMode"], "allow": perms["allow"], "deny": perms["deny"]}

    def keep_script(self, name: str) -> None:
        if self.session_layer:  # o script iria para {remote_home}/.claude/hooks, e a camada da sessão não escreve ali: ausente ≠ descartado
            raise Refused(f"hook keep {name}: --guard-layer session não instala nada em {self.a.remote_home}/.claude (o script iria para hooks/)")
        p = Path(self.a.claude_home) / "hooks" / name
        if not p.is_file():
            raise Refused(f"hook keep {name}: {p} não existe (ausente ≠ descartado)")
        code = "\n".join(l for l in p.read_text().splitlines() if not l.lstrip().startswith("#"))
        bad = MAC_ONLY.search(code)
        if bad:
            raise Refused(f"hook keep {name}: construção de macOS/caminho do mini no código: {bad.group(0)!r}")
        if re.search(r"^\s*(?:source|\.)\s", code, re.M):  # o script que ele carrega não está no bundle: não sei se é portável
            raise Refused(f"hook keep {name}: carrega outro arquivo (source/.), que o bundle não entrega")
        self.add(f"home/.claude/hooks/{name}", p.read_bytes(), ex=True)

    def settings(self, src: str, kind: str, path: Path) -> dict:
        data = json.loads(path.read_text())
        out: dict = {}
        for k, v in data.items():
            if k not in KEYS[kind]:
                self.dropped_keys.setdefault(src, []).append(k)
            elif k == "hooks":
                out[k] = self.filter_hooks(src, v)
            elif k == "permissions":
                out[k] = self.filter_permissions(src, v)
            else:
                out[k] = json.loads(self.rewrite(json.dumps(v)))
        if not out.get("hooks"):
            out.pop("hooks", None)
        if kind == "user":  # o claude lê ~/.claude/settings.json do servidor em toda sessão; é ali que o env fixo vale para todas
            env = out.setdefault("env", {})  # vazio (o mini não tem env) → {} e entra só a fixação; ilegível (não é objeto) → recusa, nunca sobrescreve
            if not isinstance(env, dict):
                raise Refused(f"`env` em {src} não é um objeto: sem como fixar {sorted(PINNED_ENV)}")
            env.update(PINNED_ENV)
            self.pinned_env["home/.claude/settings.json"] = dict(PINNED_ENV)
        return out

    def filter_hooks(self, src: str, hooks: dict) -> dict:
        out: dict = {}
        for event, groups in hooks.items():
            kept_groups, swaps = [], self.swaps
            for g in groups:
                if not isinstance(g, dict) or not isinstance(g.get("hooks"), list):
                    raise Refused(f"grupo de hooks em {src}/{event} sem a lista `hooks` (forma plana?): sem veredito possível")
                kept = []
                for h in g["hooks"]:
                    v = self.hook_verdict(src, event, g.get("matcher"), h.get("command", "")) if h.get("type") == "command" else "keep"
                    if v == "swap":
                        h, self.swaps = self.guard_hook(), self.swaps + 1  # já está no DESTINO: não passa pela reescrita (o destino do MBP contém o home do mini)
                    elif v != "drop":
                        h = json.loads(self.rewrite(json.dumps(h)))
                    if v == "shim" and event == "UserPromptSubmit" and self.hooks[-1]["token"] in UPS_SHIM_TOKENS:
                        h = self.ups_timeout(src, event, h)
                    if v != "drop":
                        kept.append(h)
                if any(h.get("type") != "command" for h in g["hooks"]):
                    raise Refused(f"hook que não é `command` em {src}/{event}: sem veredito possível")
                if kept:
                    kept_groups.append({**g, "hooks": kept})
            if self.swaps > swaps:  # o gt vigiava só `git -C` no Bash; o guarda vigia também a escrita de arquivo no clone alheio
                kept_groups.append({"matcher": FILE_TOOLS, "hooks": [self.guard_hook()]})
            if kept_groups:
                out[event] = kept_groups
        return out

    def ups_timeout(self, src: str, event: str, h: dict) -> dict:
        """Põe o prazo de UPS_SHIM_TIMEOUT s no hook; um prazo MAIOR que o mini já tenha fica (nunca encurta); forma que não conheço recusa."""
        cur = h.get("timeout")
        # ausente → só o prazo novo; falhou/ilegível (texto, bool, <= 0, nan) → recusa: "não sei ler o prazo" não vira "sem prazo" nem 120
        if cur is not None and (isinstance(cur, bool) or not isinstance(cur, (int, float)) or not cur > 0):
            raise Refused(f"hook gc em {src}/{event} tem `timeout` que não é um número de segundos > 0 ({cur!r}): sem veredito possível")
        t = max(cur or 0, UPS_SHIM_TIMEOUT)
        self.hooks[-1]["timeout"] = t
        return {**h, "timeout": t}

    def filter_permissions(self, src: str, perms: dict) -> dict:
        out: dict = {}
        for k, v in perms.items():
            if k == "additionalDirectories":
                v = [self.rewrite(x) for x in v]
            elif isinstance(v, list):
                gone = [x for x in v if RULE_MAC.search(x)]
                if gone and k in ("deny", "ask"):  # tirar uma trava não é inerte; sem saber o que ela guardava, não envia
                    raise Refused(f"permissions.{k} em {src} tem {len(gone)} regra(s) de macOS: tirá-las enfraqueceria a trava")
                if gone:
                    self.dropped_rules[f"{src}.{k}"] = len(gone)
                v = [x for x in v if x not in gone]
            out[k] = v
        asks = out.pop("ask", [])
        if not isinstance(asks, list) or (asks and not isinstance(out.get("deny", []), list)):  # forma que não conheço: converter às cegas perde a regra
            raise Refused(f"permissions.ask ou deny em {src} não é lista: sem veredito possível")
        if asks:  # sem humano no teclado do servidor `ask` trava a sessão e vale até com --dangerously-skip-permissions; `deny` nega na hora
            out["deny"] = out.get("deny", []) + [x for x in asks if x not in out.get("deny", [])]
            self.asks_to_deny[src] = len(asks)
        return out

    def skills(self, role: str, role_dir: Path) -> None:
        sdir = role_dir / ".claude" / "skills"
        if not sdir.is_dir():
            raise Refused(f"--skills pedido mas {sdir} não existe")
        self.skill_count = 0
        entries = sorted(sdir.iterdir())
        skip = set(SKILLS_NOT_ON_SERVER) | set(SKILLS_MINI_ONLY) | set(self.a.exclude_skill)
        self.excluded = []  # preenchido no próprio laço, onde se decide: o manifest lista o que FOI pulado, não o que uma 2ª conta acha que seria
        self.excluded_missing = sorted(skip - {e.name for e in entries})
        for name in self.excluded_missing:  # antes do laço: uma skill renomeada recusa pelo CPF logo abaixo, e o aviso do nome velho tem de aparecer junto
            print(f"remote-bundle-build: AVISO: skill excluída por nome não existe em {sdir}: {name} (renomeada? a de nome novo NÃO está excluída: "
                  f"se tiver valor em formato de CPF/CNPJ o build recusa)", file=sys.stderr)
        for link in entries:
            if link.name in skip:  # por NOME e antes de resolver: o que não vai ao servidor não é lido, nem barrado por conteúdo
                self.excluded.append(link.name)
                continue
            real = link.resolve()
            if not real.is_dir() or self.city not in real.parents:
                raise Refused(f"skill {link.name}: aponta para fora da cidade ou não é diretório ({real})")
            before = len(self.files)

            def unreadable(e: OSError, skill=link.name, real=real) -> None:  # os.walk engole o erro: pasta que não lista contribuiria com 0 arquivos e o build diria "ok"
                raise Refused(f"skill {skill}: pasta ilegível {os.path.relpath(e.filename or real, real)} ({e.strerror})")
            for root, dirs, names in os.walk(real, followlinks=False, onerror=unreadable):
                for d in dirs:  # walk lista link-para-diretório em `dirs` e não desce: pularia em silêncio
                    if (Path(root) / d).is_symlink():
                        raise Refused(f"skill {link.name}: symlink interno {(Path(root) / d).relative_to(real)}")
                for n in sorted(names):
                    f = Path(root) / n
                    if f.is_symlink():
                        raise Refused(f"skill {link.name}: symlink interno {f.relative_to(real)}")
                    self.add(f"role/{role}/.claude/skills/{link.name}/{f.relative_to(real)}", f.read_bytes(), f.stat().st_mode & 0o111 != 0)
            if len(self.files) == before:  # skill é a pasta com os arquivos; pasta vazia entregaria uma skill que não existe
                raise Refused(f"skill {link.name}: diretório sem nenhum arquivo")
            self.skill_count += 1
        if not self.skill_count:  # pedido ≠ entregue: "ok 3 arquivos" com --skills não pode esconder que nenhuma skill foi
            raise Refused(f"--skills pedido mas {sdir} não tem nenhuma skill: entregaria 0")

    def zdot(self, session_path: str) -> list:
        """zdot/ com o PATH explícito. Vazio/mal formado/pasta fora das permitidas → Refused (nada é escrito): PATH que não sei se é limpo não vira "limpo"."""
        dirs = session_path.split(":")
        base = os.path.dirname(self.a.remote_root.rstrip("/"))
        for d in dirs:
            under = base not in ("", "/") and d.startswith(base + "/")
            if not SESSION_DIR_RE.fullmatch(d) or any(c.startswith(".") for c in d.split("/")) or not (d in SYS_DIRS or under):  # ".": ".." e ~/.local/bin, ~/.cargo/bin...
                raise Refused(f"--session-path: {d!r} não é pasta fixa do sistema nem fica sob {base or '?'}/ (ficaria o bd/dolt do usuário no PATH da sessão)")
        if len(set(dirs)) != len(dirs):
            raise Refused(f"--session-path: pasta repetida em {session_path!r}")
        line = f"export PATH='{session_path}'\n"
        for n in (".zshenv", ".zprofile", ".zshrc"):
            self.add(f"zdot/{n}", (ZDOT_HEAD + line).encode(), allow=tuple(dirs))
        self.add("zdot/env.sh", (ZDOT_HEAD + line + ZDOT_ENV_TAIL).encode(), allow=tuple(dirs))
        return dirs

    def build(self) -> dict:
        a = self.a
        self.session_dirs = self.zdot(a.session_path) if a.session_path is not None else None
        for src, kind, path, dest in (("user", "user", Path(a.claude_home) / "settings.json", "home/.claude/settings.json"),
                                      ("city", "city", self.city / ".gc" / "settings.json", "city/settings.json"),
                                      (f"role:{a.role}", "role", Path(a.role_dir) / ".claude" / "settings.json",
                                       f"role/{a.role}/.claude/settings.json")):
            if self.session_layer and kind == "user":  # o ~/.claude do host é do dono; esta camada não o lê nem o entrega
                continue
            out = self.settings(src, kind, path)
            if self.session_layer and kind == "city":
                self.session_guard(out)
            self.add(dest, (json.dumps(out, indent=2, sort_keys=True) + "\n").encode())
        if self.session_layer:  # sempre: o city/settings.json acima aponta para este arquivo, haja swap ou não
            self.add(f"guard/{GUARD}", Path(a.clone_guard).read_bytes(), ex=True)
        elif self.swaps:
            self.add(f"home/.claude/hooks/{GUARD}", Path(a.clone_guard).read_bytes(), ex=True)
        if a.skills:
            self.skills(a.role, Path(a.role_dir))
        return {"version": 1, "remote_root": a.remote_root, "remote_home": a.remote_home, "role": a.role,
                "install": {**({"guard": a.remote_root + "/guard"} if self.session_layer else {"home/.claude": a.remote_home + "/.claude"}),
                            "city/settings.json": a.remote_root + "/city/settings.json",
                            f"role/{a.role}/.claude": "<diretório de trabalho da sessão>/.claude", **({"zdot": a.remote_root + "/zdot"} if self.session_dirs else {})},
                **({"guard_layer": "session"} if self.session_layer else {}),
                **({"session_permissions": self.session_perms} if self.session_layer else {}),
                "session_path": self.session_dirs,
                "hooks": self.hooks, "shim_needs": sorted(self.shim_needs), "clone_guard": self.swaps > 0 or self.session_layer,
                **({"guard_on_failure": GUARD_ON_FAILURE} if self.swaps > 0 or self.session_layer else {}),
                "dropped_keys": {k: sorted(set(v)) for k, v in sorted(self.dropped_keys.items())},
                "dropped_rules": dict(sorted(self.dropped_rules.items())),
                "excluded_skills": self.excluded, "excluded_skills_missing": self.excluded_missing,
                "asks_to_deny": dict(sorted(self.asks_to_deny.items())),
                "pinned_env": dict(sorted(self.pinned_env.items())),
                "files": {rel: {"sha256": hashlib.sha256(d).hexdigest(), "exec": ex} for rel, (d, ex) in sorted(self.files.items())},
                "bundle_hash": listing_hash({rel: (hashlib.sha256(d).hexdigest(), ex) for rel, (d, ex) in self.files.items()})}


def scan(d: Path) -> tuple[set[str], list[str]]:
    """Tudo que há sob d, menos manifest.json (link para pasta conta e não é descido), e as pastas que não listou."""
    seen: set[str] = set()
    bad: list[str] = []

    def unreadable(e: OSError) -> None:  # rglob engolia a pasta que não lista: o que há dentro não foi conferido, e isso não é "limpo"
        bad.append(f"pasta ilegível {os.path.relpath(e.filename or d, d)}: {e.strerror}")
    for root, dirs, names in os.walk(d, onerror=unreadable):
        seen |= {os.path.relpath(os.path.join(root, n), d) for n in names + [x for x in dirs if os.path.islink(os.path.join(root, x))]}
    seen.discard("manifest.json")
    return seen, bad


def check_out(out: Path, protect: list) -> None:
    """A troca apaga o que estava em OUT: só passa quando OUT não existe, está vazio ou é um bundle que este builder gravou."""
    for p in protect:
        real = Path(os.path.realpath(p))
        if out == real or out in real.parents:
            raise Refused(f"OUT {out} é (ou contém) a entrada {real}: não apago")
    if not os.path.lexists(out):
        return
    if not out.is_dir():
        raise Refused(f"OUT {out} existe e não é diretório: não apago")
    old = out.with_name(out.name + ".old")
    if os.path.lexists(old):
        raise Refused(f"{old} já existe (sobra de uma troca anterior?): remova-o ou escolha outro OUT; não apago")
    if not any(out.iterdir()):
        return
    seen, bad = scan(out)
    try:
        doc = json.loads((out / "manifest.json").read_text())
        ours = doc["version"] == 1 and isinstance(doc["bundle_hash"], str) and isinstance(doc["files"], dict)
    except (OSError, ValueError, KeyError, TypeError):
        ours = False
    if not ours or bad or not seen <= set(doc["files"]):
        raise Refused(f"OUT existe e não é um bundle deste builder (sem manifest.json válido, ou com arquivo/pasta que ele não grava): "
                      f"não apago {out}")


def write_atomic(b: Bundle, manifest: dict, out: Path, protect: list) -> None:
    check_out(out, protect)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix=out.name + ".tmp.", dir=out.parent))
    try:
        tmp.chmod(0o755)
        for rel, (data, ex) in b.files.items():
            p = tmp / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
            p.chmod(0o755 if ex else 0o644)
        (tmp / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        # pasta que o builder acabou de criar: mkdir segue o umask de quem roda (0700 com umask 077) e o modo de pasta não entra no bundle_hash;
        # fixo como o dos arquivos. Sem subpasta → nada a fazer; chmod que falha → OSError sobe e vira "não consegui gravar"
        for root, dirs, _ in os.walk(tmp):
            for d in dirs:
                os.chmod(os.path.join(root, d), 0o755)
        if out.exists():
            old = out.with_name(out.name + ".old")
            os.replace(out, old)
            try:
                os.replace(tmp, out)
            except OSError:
                os.replace(old, out)  # troca falhou no meio: o bundle anterior volta, não fica OUT vazio
                raise
            try:
                shutil.rmtree(old)
            except OSError as e:  # o bundle novo JÁ está em OUT: não vira "falha ao gravar", mas o resto fica dito
                print(f"remote-bundle-build: aviso: bundle novo gravado; não consegui apagar {old}: {e}", file=sys.stderr)
        else:
            os.replace(tmp, out)
    finally:
        if tmp.exists():
            shutil.rmtree(tmp)


def verify(d: Path) -> int:
    try:
        doc = json.loads((d / "manifest.json").read_text())
        want = {rel: (info["sha256"], info["exec"]) for rel, info in doc["files"].items()}
        declared = doc.get("bundle_hash")
        if not all(isinstance(sha, str) and isinstance(ex, bool) for sha, ex in want.values()):
            raise TypeError("files[*].sha256 não é texto ou files[*].exec não é booleano")
    except (OSError, ValueError, KeyError, AttributeError, TypeError) as e:  # sem manifest legível não há o que conferir: não é "limpo"
        print(f"remote-bundle-build verify: manifest.json ilegível em {d}: {e!r}", file=sys.stderr)
        return MISMATCH
    seen, bad = scan(d)
    for rel, (sha, ex) in want.items():
        p = d / rel
        try:
            # p.is_file() segue link: um symlink no lugar do arquivo, com o mesmo conteúdo, passaria. O bit é o do modo, não de os.access
            # (que olha o usuário e a montagem: noexec dava "mudou" em bundle intacto)
            if p.is_symlink():
                bad.append(f"symlink no lugar de {rel}")
            elif not p.is_file():
                bad.append(f"falta {rel}")
            elif hashlib.sha256(p.read_bytes()).hexdigest() != sha or (p.stat().st_mode & 0o111 != 0) != ex:
                bad.append(f"mudou {rel}")
        except OSError as e:  # arquivo que não abre: não sei se mudou, e "não sei" não é "limpo"
            bad.append(f"ilegível {rel}: {e.strerror}")
    bad += [f"sobra {r}" for r in sorted(seen - set(want))]
    if declared != listing_hash(want):  # arquivo e manifest.files editados juntos só se denunciam aqui; ausente também é diferente
        bad.append("bundle_hash do manifest ausente ou diferente do recalculado a partir de manifest.files")
    for line in bad:
        print("remote-bundle-build verify:", line, file=sys.stderr)
    return MISMATCH if bad else 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="remote-bundle-build.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("--city", required=True)
    b.add_argument("--claude-home", required=True)
    b.add_argument("--role", required=True)
    b.add_argument("--role-dir", required=True)
    b.add_argument("--remote-root", required=True)
    b.add_argument("--remote-home", required=True)
    b.add_argument("--mini-home", default=str(Path.home()))
    b.add_argument("--out", required=True)
    b.add_argument("--skills", action="store_true")
    b.add_argument("--exclude-skill", action="append", default=[], metavar="NOME")
    b.add_argument("--session-path", default=None, metavar="DIR:DIR")  # o PATH explícito da sessão (zdot/); vazio = sem zdot
    b.add_argument("--guard-layer", choices=("home", "session"), default="home")  # home = o do servidor ({remote_home}/.claude/hooks); session = guard/ + city/settings.json (ga-w7qwl1.2.7)
    b.add_argument("--clone-guard", default=str(Path(__file__).resolve().parent / GUARD))  # o guarda que o swap leva; ilegível → recusa
    v = sub.add_parser("verify")
    v.add_argument("dir")
    a = ap.parse_args(argv)
    if a.cmd == "verify":
        return verify(Path(a.dir))
    if a.exclude_skill and not a.skills:  # flag que não faz nada em silêncio é pior que erro de uso
        ap.error("--exclude-skill só vale com --skills")
    for name in a.exclude_skill:
        if not SKILL_NAME.fullmatch(name):
            ap.error(f"--exclude-skill {name!r}: é o NOME exato de uma pasta em skills/ (sem barra nem glob)")
    try:
        bundle = Bundle(a)
        manifest = bundle.build()
    except Refused as e:
        print(f"remote-bundle-build: RECUSADO: {e}", file=sys.stderr)
        return REFUSED
    except (OSError, ValueError) as e:  # arquivo de entrada ausente/ilegível: não sei ≠ serve
        print(f"remote-bundle-build: RECUSADO: entrada ilegível: {e}", file=sys.stderr)
        return REFUSED
    except (AttributeError, TypeError, KeyError) as e:  # JSON válido com forma que o claude não usa (hooks como lista...)
        print(f"remote-bundle-build: RECUSADO: settings com formato inesperado: {e!r}", file=sys.stderr)
        return REFUSED
    out = Path(os.path.realpath(a.out))  # um só caminho para decidir e para agir: "." e symlink para a cidade aparecem como o que são
    try:
        write_atomic(bundle, manifest, out, [bundle.city, a.claude_home, a.role_dir, a.mini_home])
    except Refused as e:
        print(f"remote-bundle-build: RECUSADO: {e}", file=sys.stderr)
        return REFUSED
    except OSError as e:  # a entrada estava boa; o que falhou foi gravar — a mensagem não pode culpar a entrada
        print(f"remote-bundle-build: RECUSADO: não consegui gravar {out}: {e}", file=sys.stderr)
        return REFUSED
    skills_note = f", {bundle.skill_count} skills ({len(bundle.excluded)} excluídas por nome)" if a.skills else ""
    print(f"remote-bundle-build: ok {len(manifest['files'])} arquivos{skills_note}, "
          f"hash {manifest['bundle_hash'][:12]}, clone_guard={str(manifest['clone_guard']).lower()}, shim_needs={manifest['shim_needs']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
