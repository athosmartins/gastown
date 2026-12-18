#!/usr/bin/env bash
# pool-preamble-build.selftest.sh — ga-aijm2v.6: prove the "preâmbulo por papel" (etapa 1) cuts what it claims and
# LOSES nothing it must keep.
#
# Uma sessão de pool nascia com ~137-147k tokens de contexto fixo (schemas de tools, CLAUDE.md/MEMORY do Mayor,
# listagem de skills, doutrina town-deltas). O corte por papel tem 2 alavancas e o risco de cada uma é um buraco
# SILENCIOSO (uma regra some do prompt de um papel; um overlay nega uma tool que o papel usa). Este teste tem 4 metades
# porque nenhuma sozinha prova isso:
#   A. GERADOR   — overlays commitados == gerados do manifesto; guardas do fragment == manifesto; núcleo presente
#                  em bloco NÃO guardado (pool-preamble-build.py check).
#   B. CONTROLES — o detector TEM DENTES: cada mutação abaixo TEM que reprovar o `check`. Um teste que só passa não prova
#                  nada (regra 7 da doutrina): sem estes controles um `check` que sempre devolve 0 ficaria verde.
#   C. FIAÇÃO    — city.toml/agent.toml: cada papel aponta pro SEU overlay e tem o TD_ROLE certo; ninguém fora do
#                  manifesto ganhou TD_ROLE (Mayor/crews/witness seguem recebendo a doutrina inteira — fail-open); os
#                  agentes sem dado de uso (boot/deacon/auto-refiner/context-check) seguem no overlay `pool`.
#                  ga-swnkfm: agente que RODA NA RAIZ (sem work_dir, ou work_dir que resolve pra raiz) só pode ter o overlay BASE
#                  fiado — o do papel vaza pro .claude/settings.json da raiz e daí pro .gc/settings.json de TODA sessão. A residência
#                  vem da config EFETIVA (agent.toml + patches do city.toml), nunca do rótulo `workdir` do manifesto (gate ga-3d1wno r1:
#                  o rótulo calado/errado pulava o incidente); o rótulo é OBRIGATÓRIO em todo papel com overlay != base (own|city-root)
#                  e é conferido CONTRA a config. `own` (revisores, ga-3d1wno) exige work_dir FIXO (sem `{{...}}`: template = um dir por
#                  sessão) e não-raiz. Work_dir que nenhum arquivo do repo declara (dog) é um 3º estado: sai como NOTA, coberto pelo guard
#                  vivo. C3 são as mutações da fiação, a partir do estado real (o teste antigo EXIGIA o pool-reviewer).
#   D. MOTOR REAL — `gc prime --strict` (o binário VIVO) em uma cidade descartável, com um agente sintético por papel:
#                  o texto renderizado é EXATAMENTE o que o manifesto promete; agente SEM TD_ROLE recebe o fragment
#                  inteiro, byte a byte igual ao fragment sem guardas; toda sentinela do núcleo aparece em TODO papel;
#                  o texto de uma seção escondida não vaza. (Prova também que `env` do agent.toml chega no template.)
#
# HERMÉTICO: não toca a cidade viva, não abre store, não cria sessão. `gc prime` sem --hook só escreve em stdout.
# Sem `go build` (disco ≥96% -> o monitor esvazia o cache no meio do build): usa só o `gc` já instalado.
# Env: PP_GC (binário do gc, default `gc`), PP_KEEP=1 (mantém o diretório temporário p/ inspeção).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="${PP_BUILD:-$SELF_DIR/pool-preamble-build.py}"
HQ="${PP_HQ:-$(cd "$SELF_DIR/../../.." && pwd)}"          # .../.gascity-gastown-hq (a raiz da cidade no git)
GC="${PP_GC:-gc}"

PASS=0; FAIL=0
ok()   { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad()  { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

[ -f "$BUILD" ] || { echo "FATAL: gerador não encontrado em $BUILD"; exit 1; }
[ -f "$HQ/city.toml" ] || { echo "FATAL: city.toml não encontrado em $HQ"; exit 1; }
command -v python3 >/dev/null || { echo "FATAL: python3 ausente"; exit 1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/pool-preamble-selftest.XXXXXX")"
cleanup() { [ "${PP_KEEP:-0}" = 1 ] && { echo "(mantido: $W)"; return; }; rm -rf "$W"; }
trap cleanup EXIT

echo "== A. gerador: overlays/guardas/núcleo vs manifesto"
if out="$(python3 "$BUILD" check 2>&1)"; then ok "pool-preamble-build.py check: $(echo "$out" | tail -1)"; else bad "check reprovou:"; echo "$out" | sed 's/^/      /'; fi
if secs="$(python3 "$BUILD" sections 2>&1)" && echo "$secs" | grep -q '^== dog:' && echo "$secs" | grep -q '^== reviewer:'; then ok "sections lista as seções entregues por papel"; else bad "sections não listou os papéis"; fi
# ga-evyp9le.3: `sections` mostra cada template REMOTO só-TD_ROLE do manifesto (nem a mais, nem a menos) com a doutrina MENOR que a de um agente sem TD_ROLE. Compara com o manifesto,
# não com uma lista fixa aqui: um 4º revisor remoto legítimo entra no manifesto e o teste o acompanha. Sem números exatos: editar o fragment não pode quebrar este pino.
if python3 -I -c '
import json, re, sys
txt = sys.stdin.read()
man = json.load(open(sys.argv[1], encoding="utf-8"))
want = sorted(a for r in man["roles"].values() for a in r.get("td_role_only_agents", []))
rows = re.findall(r"^   (\S+)\s+TD_ROLE=\S+\s+([\d,]+) chars \(antes, sem TD_ROLE: ([\d,]+);", txt, re.M)
got = sorted(r[0] for r in rows)
smaller = all(int(a.replace(",", "")) < int(b.replace(",", "")) for _, a, b in rows)
sys.exit(0 if want and got == want and smaller else 1)
' "$SELF_DIR/claude-overlays/pool-roles.json" <<<"$secs"; then ok "sections mostra os templates remotos só-TD_ROLE do manifesto, cada um com doutrina menor que a do agente sem TD_ROLE"; else bad "sections não mostrou (todos) os templates remotos só-TD_ROLE com corte"; fi

# ga-ttl3y2: pino INDEPENDENTE do manifesto. O `check` acima só prova overlay == gerado do manifesto; se a skill sair do keep dos workers E dos
# overlays regenerados juntos, nada reclamaria. Worker de pool LISTA a skill rea-scraper-first (sem skillOverrides para ela); dog e revisor a
# recebem desligada (só os workers a usam); e a skill existe no HQ com o nome da pasta no frontmatter. Lê os overlays COMMITADOS, não os gerados.
PIN_PY="$W/pin_rea_scraper_first.py"
cat > "$PIN_PY" <<'EOF'
import json, os, re, sys
ov, skill = sys.argv[1], sys.argv[2]
errs = []
for role, overlay, want in (("wa-worker", "pool-wa-worker", None), ("ps-worker", "pool-ps-worker", None), ("dog", "pool-dog", "off"), ("reviewer", "pool-reviewer", "off")):
    p = os.path.join(ov, overlay, ".claude", "settings.json")
    try:
        got = json.load(open(p, encoding="utf-8")).get("skillOverrides", {}).get("rea-scraper-first")
    except Exception as e:
        errs.append(f"{role}: não consegui ler {p}: {e!r}")
        continue
    if got != want:
        errs.append(f"{role}: skillOverrides['rea-scraper-first']={got!r}, esperado {want!r}" + (" (todo worker de pool deve LISTAR a skill)" if want is None else " (só os workers a listam)"))
try:
    txt = open(skill, encoding="utf-8").read()
except Exception as e:
    errs.append(f"SKILL.md ilegível: {e!r}")
    txt = ""
m = re.match(r"---\nname: (\S+)\ndescription: (.+)\n---\n", txt)
if not m:
    errs.append("SKILL.md sem frontmatter name/description")
else:
    if m.group(1) != "rea-scraper-first": errs.append(f"name do frontmatter = {m.group(1)!r}")
    if not m.group(2).startswith("Use when"): errs.append("description não começa com 'Use when'")
print("\n".join(errs))
sys.exit(1 if errs else 0)
EOF
if pin_out="$(python3 -I "$PIN_PY" "$SELF_DIR/claude-overlays" "$HQ/skills/rea-scraper-first/SKILL.md" 2>&1)"; then ok "skill rea-scraper-first: wa-worker/ps-worker a listam, dog/revisor a têm desligada, SKILL.md existe com frontmatter coerente"; else bad "pino da skill rea-scraper-first:"; echo "$pin_out" | sed 's/^/      /'; fi

# ga-kjmvhud: pino INDEPENDENTE do manifesto para a regra de TIPO de bead («tarefa sem código = -t ops»). O `check` acima só prova
# fragment == manifesto: se a seção saísse dos dois juntos, ou perdesse um papel nos dois, nada reclamaria. A tabela WANT é escrita à
# mão; o pino lê o texto que o gerador entrega a cada papel (role_text: a mesma referência que a metade D compara com o motor real, que
# o nó Linux não tem). Mayor/crews/refino (sem TD_ROLE) e os 3 construtores criam bead e precisam da regra; o revisor fica de fora
# (nenhum prompt de revisor manda criar bead).
PIN_TD_PY="$W/pin_tipo_de_bead.py"
cat > "$PIN_TD_PY" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ppb", sys.argv[1]); ppb = importlib.util.module_from_spec(spec); spec.loader.exec_module(ppb)
# vazio → n/a (manifesto/fragment sem blocos não passa do parse); falhou/ilegível → a exceção sobe e o pino REPROVA com a causa, nunca "sem seção"
m = ppb.load_manifest(); blocks = ppb.parse_fragment(ppb.FRAGMENT.read_text(encoding="utf-8"))
NEEDLE = "bd create -t ops"
PARTS = (NEEDLE, "-t spike", "-t decision", "-t epic")
WANT = {None: True, "dog": True, "mayor": True, "wa-worker": True, "ps-worker": True, "reviewer": False}  # None = agente sem TD_ROLE
errs = []
for role, want in WANT.items():
    text = ppb.role_text(blocks, m, role)
    if want:
        miss = [p for p in PARTS if text.count(p) != 1]
        if miss: errs.append(f"{role or 'sem TD_ROLE'}: a regra de tipo de bead deveria aparecer UMA vez, mas faltou/duplicou: {miss}")
    elif NEEDLE in text:
        errs.append(f"{role}: a regra de tipo de bead VAZOU (o revisor não cria bead de trabalho)")
for r in sorted({x["td_role"] for x in m["roles"].values()} - set(WANT)):
    errs.append(f"papel novo '{r}' no manifesto sem decisão sobre a regra de tipo de bead: acrescente-o em WANT")
sec = [b for b in blocks if any(NEEDLE in ln for ln in b["lines"])]
if len(sec) != 1:
    errs.append(f"a regra deve morar em UMA seção do fragment (achei {len(sec)})")
else:
    # um '{{' solto derruba o fragment INTEIRO de todo prompt, calado (ga-8fwusw); o parse de verdade só roda no gate (gc lint)
    stray = [ln[:70] for ln in sec[0]["lines"] if "{{" in ln or "}}" in ln]
    if stray: errs.append(f"seção '{sec[0]['id']}' tem delimitador de template no corpo: {stray}")
print("\n".join(errs))
sys.exit(1 if errs else 0)
EOF
if pin_out="$(python3 -I "$PIN_TD_PY" "$BUILD" 2>&1)"; then ok "tipo de bead (ga-kjmvhud): Mayor/crews/refino, dog, wa-worker e ps-worker recebem «tarefa sem código = -t ops» uma vez só; o revisor não; o corpo da seção não tem delimitador de template"; else bad "pino da regra de tipo de bead:"; echo "$pin_out" | sed 's/^/      /'; fi
# Controles do pino (regra 7: teste que só passa não prova nada). Cada mutante é COERENTE (fragment e manifesto mudam juntos, então o `check`
# fica verde: é o buraco que o pino existe para fechar) e SÓ o pino reprova, pelo motivo certo. Mutação que não aplicou = controle falso: falha.
PIN_TD_MUT="$W/pin_tipo_de_bead_mutants.py"
cat > "$PIN_TD_MUT" <<'EOF'
import importlib.util, json, os, re, subprocess, sys
from pathlib import Path
build, pin, frag_path, man_path, work = sys.argv[1:6]; work = Path(work)
spec = importlib.util.spec_from_file_location("ppb", build); ppb = importlib.util.module_from_spec(spec); spec.loader.exec_module(ppb)
# vazio → o marcador não é achado (count 0) e o script sai 1 com a contagem; falhou/ilegível → a exceção sobe e o controle REPROVA, nunca "sem mutantes"
frag0 = Path(frag_path).read_text(encoding="utf-8"); man0 = json.loads(Path(man_path).read_text(encoding="utf-8"))
SID = "tipo-de-bead"
marker = lambda roles: "{{ if " + ppb.guard_cond(roles) + " -}}{{/* td:" + SID + " */ -}}"
M0 = marker(man0["doctrine"]["guarded"][SID]["roles"])
if frag0.count(M0) != 1: sys.exit(f"o marcador de '{SID}' não está UMA vez no fragment (achei {frag0.count(M0)})")
def man_with(roles):
    m = json.loads(json.dumps(man0)); m["doctrine"]["guarded"][SID]["roles"] = roles; return m
gone = json.loads(json.dumps(man0)); del gone["doctrine"]["guarded"][SID]; del gone["doctrine"]["per_task"]["never_cut"][SID]
muts = [
    ("dog sai da regra", frag0.replace(M0, marker(["ps-worker", "wa-worker"])), man_with(["ps-worker", "wa-worker"]), "dog: a regra de tipo de bead deveria aparecer UMA vez"),
    ("o revisor entra na regra", frag0.replace(M0, marker(["dog", "ps-worker", "reviewer", "wa-worker"])), man_with(["dog", "ps-worker", "reviewer", "wa-worker"]), "reviewer: a regra de tipo de bead VAZOU"),
    ("'{{' solto no corpo", frag0.replace("avise o Mayor com `gc session nudge`", "avise o Mayor com `gc session nudge` {{ .X }}"), man0, "tem delimitador de template no corpo"),
    ("a regra aparece em 2 seções", frag0.replace("### Town Deltas (ADITIVO", "### Town Deltas bd create -t ops (ADITIVO", 1), man0, "(achei 2)"),
    ("a seção some do fragment e do manifesto", re.sub(re.escape(M0) + r"\n.*?\n\{\{ end -\}\}\n", "", frag0, count=1, flags=re.S), gone, "(achei 0)"),
]
errs = []
for i, (what, frag, man, want) in enumerate(muts):
    if frag == frag0 and man == man0: errs.append(f"{what}: a mutação NÃO aplicou (controle falso)"); continue
    d = work / str(i); d.mkdir(parents=True)
    (d / "frag.md").write_text(frag, encoding="utf-8"); (d / "man.json").write_text(json.dumps(man, ensure_ascii=False, indent=1), encoding="utf-8")
    env = dict(os.environ, PP_FRAGMENT=str(d / "frag.md"), PP_MANIFEST=str(d / "man.json"))
    # vazio → saída sem o motivo esperado: o controle REPROVA (rc 0 do pino também); falhou/ilegível → rc != 0 do check vira erro "mutante deveria ser coerente", nunca passa calado
    chk = subprocess.run([sys.executable, "-I", build, "check"], env=env, capture_output=True, text=True)
    pn = subprocess.run([sys.executable, "-I", pin, build], env=env, capture_output=True, text=True)
    if chk.returncode != 0: errs.append(f"{what}: o mutante deveria ser COERENTE (check verde), mas o check reprovou: {chk.stdout.strip()[:200]}")
    elif pn.returncode == 0 or want not in pn.stdout: errs.append(f"{what}: o pino NÃO reprovou por '{want}' (rc={pn.returncode}): {pn.stdout.strip()[:200]}")
print("\n".join(errs))
sys.exit(1 if errs else 0)
EOF
if pin_out="$(python3 -I "$PIN_TD_MUT" "$BUILD" "$PIN_TD_PY" "$SELF_DIR/../template-fragments/town-deltas.template.md" "$SELF_DIR/claude-overlays/pool-roles.json" "$W/pin-td-mut" 2>&1)"; then ok "controles do pino de tipo de bead: dog fora, revisor dentro, '{{' solto, regra em 2 seções e seção removida (todos coerentes, check verde) — só o pino reprova"; else bad "controles do pino de tipo de bead:"; echo "$pin_out" | sed 's/^/      /'; fi

echo "== B. controles negativos (cada mutação TEM que reprovar o check)"
# árvore descartável: a mesma estrutura packs/town-deltas/{assets/claude-overlays,template-fragments}
T="$W/mut"; mkdir -p "$T/packs/town-deltas/assets" "$T/packs/town-deltas/template-fragments"
ASSETS_SRC="$(cd "$SELF_DIR" && pwd)"
reset_tree() {
  rm -rf "$T/packs/town-deltas/assets/claude-overlays" 2>/dev/null || true
  cp -R "$ASSETS_SRC/claude-overlays" "$T/packs/town-deltas/assets/claude-overlays"
  cp "$SELF_DIR/../template-fragments/town-deltas.template.md" "$T/packs/town-deltas/template-fragments/town-deltas.template.md"
}
run_check() { PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" check 2>&1; }
expect_fail() { # $1=descrição $2=trecho esperado na saída
  local o rc; o="$(run_check)"; rc=$?
  if [ $rc -ne 0 ] && echo "$o" | grep -q -F -- "$2"; then ok "reprova: $1"; else bad "NÃO reprovou (rc=$rc): $1 — esperava '$2'"; echo "$o" | sed 's/^/      /' | head -5; fi
}
reset_tree; if o="$(run_check)"; then ok "controle positivo: cópia intacta passa"; else bad "cópia intacta deveria passar"; echo "$o" | sed 's/^/      /' | head; fi

reset_tree; sed -i.bak 's/"Bash(sudo:\*)"/"Bash(sudo:*)", "Bash"/' "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json"
expect_fail "overlay editado à mão (nega Bash)" "DIVERGE"
# ga-nx5cqvk.6: `managed_overlay: false` (o Mayor: overlay `longlived` feito à mão, só TD_ROLE). O gerador o ignora, então o `check` defende a forma: bool, overlay existente e nenhum campo
# que só o gerador lê. Cada mutação parte da cópia intacta (o Mayor já vem assim no manifesto real) e muda UMA coisa.
mayor_set() { # $1=chave $2=valor JSON | __DEL__ — muta UMA chave do papel mayor no manifesto da árvore de mutação (chave inexistente ao apagar = falha alta, nunca controle falso)
  python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" "$1" "$2" <<'PYEOF'
import json, sys
p, key, val = sys.argv[1:4]; m = json.load(open(p, encoding="utf-8")); r = m["roles"]["mayor"]
if val == "__DEL__":
    r.pop(key)
else:
    r[key] = json.loads(val)
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
}
reset_tree; mayor_set managed_overlay '"false"'
expect_fail "managed_overlay escrito como texto (\"false\"): não desliga o gerador por acaso nem passa calado" "managed_overlay tem que ser true/false"
reset_tree; mayor_set deny_tools_extra '["Agent"]'
expect_fail "papel sem overlay gerado com deny_tools_extra: o campo prometeria um corte que não acontece" "managed_overlay=false ignora 'deny_tools_extra'"
reset_tree; mayor_set overlay '"longlived-inexistente"'
expect_fail "overlay à mão que não existe (no-op silencioso no motor: a sessão nasceria sem overlay)" "managed_overlay=false mas"
reset_tree; mayor_set managed_overlay __DEL__
expect_fail "sem managed_overlay o gerador trataria o overlay do Mayor como seu e o reescreveria (perderia o corte de MCP do longlived)" "overlay 'mayor'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p, encoding="utf-8")); del m["doctrine"]["carryover_exempt_roles"]["mayor"]
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "isenção do carry-over do Mayor removida: a decisão de ele manter o CLAUDE.md tem que ser dita" "papel 'mayor' tem o CLAUDE.md excluído"
# ga-hdnokhw: `overlay` ausente ou torto num papel vira erro DITO, nunca KeyError/TypeError com traceback (que aborta o check no meio e esconde os outros achados). A reprodução está TRAVADA em
# pool-preamble-build-ga-hdnokhw.repro.selftest.py (`check` em todo papel x ausente/5/null; `live` e `build` nos papéis gerenciados x ausente/null); aqui ficam os controles que ela não tem: o achado SEGUINTE do mesmo papel e o dos OUTROS papéis
# continuam saindo (um `break`/`return` no lugar do `continue` os esconderia), texto vazio, e a forma de `live` e `build` (rc, sem traceback, os outros papéis seguem). O Mayor (check_unmanaged) e
# um papel gerenciado (check_overlays) têm caminhos diferentes: cada um tem o seu controle.
role_set() { # $1=papel $2=chave $3=valor JSON | __DEL__ — como mayor_set, para QUALQUER papel (apagar chave inexistente = falha alta, nunca controle falso)
  python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" "$1" "$2" "$3" <<'PYEOF'
import json, sys
p, role, key, val = sys.argv[1:5]; m = json.load(open(p, encoding="utf-8")); r = m["roles"][role]
if val == "__DEL__":
    r.pop(key)
else:
    r[key] = json.loads(val)
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
}
expect_fail_clean() { # $1=descrição $2...=trechos esperados (TODOS) — como expect_fail, e a saída NÃO pode ter traceback: o erro tem que ser DITO, não uma exceção do script
  local o rc desc="$1" s miss=""; shift; o="$(run_check)"; rc=$?
  for s in "$@"; do echo "$o" | grep -q -F -- "$s" || miss="$miss '$s'"; done
  if [ $rc -ne 0 ] && [ -z "$miss" ] && ! echo "$o" | grep -q -F "Traceback (most recent call last)"; then ok "reprova sem traceback: $desc"; else bad "NÃO reprovou limpo (rc=$rc, faltou:${miss:- nada}; linhas de traceback: $(echo "$o" | grep -c 'Traceback')): $desc"; echo "$o" | sed 's/^/      /' | head -5; fi
}
reset_tree; role_set mayor overlay __DEL__
expect_fail_clean "Mayor (managed_overlay=false) sem \`overlay\`: erro dito, não KeyError" "papel 'mayor': managed_overlay=false mas o manifesto não tem \`overlay\` utilizável (chave ausente)"
reset_tree; role_set mayor overlay 5
expect_fail_clean "Mayor com overlay=5 (número): erro dito, não TypeError do \`/\`" "papel 'mayor': managed_overlay=false mas o manifesto não tem \`overlay\` utilizável (veio 5)"
reset_tree; role_set mayor overlay '""'
expect_fail_clean "Mayor com overlay vazio (\"\"): não vira a pasta claude-overlays/.claude" "o manifesto não tem \`overlay\` utilizável (veio '')"
reset_tree; role_set mayor overlay __DEL__; role_set mayor deny_tools_extra '["Agent"]'
expect_fail_clean "Mayor sem \`overlay\` E com campo que só o gerador lê: os DOIS achados saem (o erro do overlay não pula a conferência dos campos ignorados)" "(chave ausente)" "managed_overlay=false ignora 'deny_tools_extra'"
reset_tree; role_set dog overlay __DEL__
expect_fail_clean "dog (gerenciado) sem \`overlay\`: erro dito pelo check_overlays, não KeyError" "overlay 'dog': o manifesto não tem \`overlay\` utilizável (chave ausente)"
reset_tree; role_set dog overlay null
expect_fail_clean "dog com overlay=null: erro dito, não TypeError do \`/\`" "overlay 'dog': o manifesto não tem \`overlay\` utilizável (veio None)"
reset_tree; role_set dog overlay __DEL__; sed -i.bak 's/"Bash(sudo:\*)"/"Bash(sudo:*)", "Bash"/' "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json"
expect_fail_clean "dog sem \`overlay\` + wa-worker editado à mão: o achado do OUTRO papel sai (o papel sem overlay é pulado, o laço não para)" "overlay 'dog': o manifesto não tem" "overlay 'wa-worker'"
run_sub() { PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" "$@" 2>&1; }
reset_tree; role_set dog overlay __DEL__; o="$(run_sub live)"; rc=$?
if [ $rc -eq 1 ] && echo "$o" | grep -q -F "NOT-GUARDED dog: o manifesto não tem \`overlay\` utilizável (chave ausente)" && echo "$o" | grep -Eq "^  (LIVE|INERT) +wa-worker:" && ! echo "$o" | grep -q "Traceback"; then ok "live: papel gerenciado sem \`overlay\` vira NOT-GUARDED dito (rc 1) e os outros papéis seguem reportados"; else bad "live com dog sem overlay (rc=$rc): esperava rc 1, NOT-GUARDED dito, o wa-worker ainda reportado e nenhum traceback"; echo "$o" | sed 's/^/      /' | head -6; fi
reset_tree; role_set dog overlay __DEL__; dog_before="$(cksum < "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json")"; o="$(run_sub build)"; rc=$?
dog_after="$(cksum 2>/dev/null < "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json")"
if [ $rc -eq 1 ] && echo "$o" | grep -q -F "papel 'dog': o manifesto não tem \`overlay\` utilizável (chave ausente): nada gerado para ele" && echo "$o" | grep -q "^wrote .*pool-wa-worker" && [ -n "$dog_before" ] && [ "$dog_before" = "$dog_after" ] && ! echo "$o" | grep -q "Traceback"; then ok "build: papel gerenciado sem \`overlay\` não gera nada para ele (o arquivo do dog fica como estava), diz o erro (rc 1) e os outros papéis são gerados"; else bad "build com dog sem overlay (rc=$rc): esperava rc 1, erro dito, wa-worker gerado, arquivo do dog intacto e nenhum traceback"; echo "$o" | sed 's/^/      /' | head -6; fi
n_mgd="$(python3 -I -c 'import json, sys; m = json.load(open(sys.argv[1], encoding="utf-8")); print(sum(1 for r in m["roles"].values() if r.get("managed_overlay", True) is not False))' "$ASSETS_SRC/claude-overlays/pool-roles.json")"
reset_tree; o="$(run_sub build)"; rc=$?
if [ $rc -eq 0 ] && [ "$n_mgd" -ge 4 ] && [ "$(echo "$o" | grep -c '^wrote ')" = "$n_mgd" ] && ! echo "$o" | grep -q "Traceback"; then ok "controle positivo do build: manifesto intacto gera os $n_mgd overlays gerenciados e sai 0 (o rc não ficou preso em 1)"; else bad "build do manifesto intacto (rc=$rc, esperava $n_mgd linhas 'wrote')"; echo "$o" | sed 's/^/      /' | head -6; fi
# ga-evyp9le.3: `td_role_only_agents` (templates REMOTOS que só ganham TD_ROLE) tem forma própria, e o `check` a defende SEM ler agents/ (ele roda também em árvores sem agents/:
# jev-preambulo, gate-taskrapida). Quem lê o agent.toml de cada um é a fiação (C), mais abaixo. Cada mutação parte da cópia intacta e muda UMA coisa.
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p, encoding="utf-8")); m["roles"]["reviewer"]["td_role_only_agents"] = "gate-reviewer-remote"
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "td_role_only_agents que não é lista (texto solto): erro dito, não 'sem remotos'" "td_role_only_agents tem que ser uma lista"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p, encoding="utf-8")); m["roles"]["reviewer"]["td_role_only_agents"].append("gate-reviewer")
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "remoto só-TD_ROLE que repete um agente que JÁ tem overlay (gate-reviewer está em agents)" "repete 'gate-reviewer'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p, encoding="utf-8")); m["roles"]["dog"]["td_role_only_agents"] = ["gate-reviewer-remote"]
json.dump(m, open(p, "w", encoding="utf-8"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "o mesmo remoto em dois papéis (um agente, um papel)" "repete 'gate-reviewer-remote'"
# ga-02cqk4: o hook PreToolUse do home-scan-guard em todo overlay de papel. Cada controle abaixo já foi provado contra o motor REAL
# (internal/overlay/merge.go rodado standalone): com matcher "Bash" o hook do overlay SUBSTITUI a entrada Bash do workdir e os 2 hooks
# dangerous-command dela somem; com "^Bash$" a entrada é anexada uma vez, idempotente, e a do workdir sobrevive.
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); del d["hooks"]
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "overlay commitado do dog sem o hook do home-scan-guard" "perdeu o hook PreToolUse do home-scan-guard"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); del m["common"]["hooks"]
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "hook sai do manifesto E dos overlays regenerados juntos (a igualdade sozinha passaria calada)" "perdeu o hook PreToolUse do home-scan-guard"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); m["common"]["hooks"]["PreToolUse"][0]["matcher"] = "Bash"
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "matcher do hook volta a 'Bash' (o motor substituiria a entrada Bash do workdir e apagaria dangerous-command)" "tem que ser '^Bash\$'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-reviewer/.claude/settings.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"] = ["isto", "não", "é", "um", "objeto"]
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "overlay com \`hooks\` que não é objeto: o check REPORTA (não vira exceção) e trata como hook sumido" "perdeu o hook PreToolUse do home-scan-guard"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["PreToolUse"][0]["hooks"][0]["command"] = 12345
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
EOF
expect_fail "hook cujo \`command\` não é texto (número): o check REPORTA em vez de estourar TypeError" "perdeu o hook PreToolUse do home-scan-guard"
if run_check | grep -q Traceback; then bad "o check ainda estoura traceback com command não-texto"; else ok "command não-texto não gera traceback"; fi
# ga-wk0qi2 (gate_run ga-vrv1tz): o hook cut-output-shadow tem que estar nos DOIS eventos que carregam a saída de um Bash. PostToolUse só dispara
# para Bash que saiu com 0; um que sai com código != 0 dispara PostToolUseFailure. Registrado só no primeiro, a medição via só os comandos que
# funcionaram — verificado ao vivo no Claude Code 2.1.284. Cada controle abaixo mexe em UM evento e TEM que reprovar.
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); del d["hooks"]["PostToolUseFailure"]
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "overlay commitado do dog sem o hook PostToolUseFailure do cut-output-shadow" "perdeu o hook PostToolUseFailure do cut-output-shadow"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); del m["common"]["hooks"]["PostToolUseFailure"]
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "PostToolUseFailure sai do manifesto E dos overlays regenerados juntos (a igualdade sozinha passaria calada)" "perdeu o hook PostToolUseFailure do cut-output-shadow"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); del m["common"]["hooks"]["PostToolUse"]
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "PostToolUse sai (só o de falha ficou): a medição perderia os comandos que funcionaram" "perdeu o hook PostToolUse do cut-output-shadow"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); m["common"]["hooks"]["PostToolUseFailure"][0]["matcher"] = "Bash"
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "matcher do PostToolUseFailure volta a 'Bash' (mescla por identidade de matcher: substituiria a entrada do workdir)" "PostToolUseFailure do cut-output-shadow com matcher 'Bash'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-reviewer/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["PostToolUseFailure"] = "isto não é uma lista"
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "PostToolUseFailure que não é lista: o check REPORTA (não vira exceção) e trata como hook sumido" "perdeu o hook PostToolUseFailure do cut-output-shadow"
if run_check | grep -q Traceback; then bad "o check estoura traceback com PostToolUseFailure malformado"; else ok "PostToolUseFailure malformado não gera traceback"; fi
# ga-fl2nek: o hook SessionStart que põe o atalho de pytest (scripts/pytest-shim/bin) na frente do PATH. Só wa-worker e ps-worker o recebem (hooks_extra);
# dog e revisor ficam byte-idênticos. Pino INDEPENDENTE do manifesto sobre os overlays COMMITADOS: se o hook sai do manifesto E dos overlays regenerados
# juntos, o `check` de igualdade passa calado — este pino não.
PIN_SHIM_PY="$W/pin_pytest_shim.py"
cat > "$PIN_SHIM_PY" <<'PYEOF'
import json, os, sys
ov = sys.argv[1]
errs = []
for role, overlay, want in (("wa-worker", "pool-wa-worker", True), ("ps-worker", "pool-ps-worker", True), ("dog", "pool-dog", False), ("reviewer", "pool-reviewer", False)):
    p = os.path.join(ov, overlay, ".claude", "settings.json")
    try:
        ss = json.load(open(p, encoding="utf-8")).get("hooks", {}).get("SessionStart", [])
    except Exception as e:
        errs.append(f"{role}: não consegui ler {p}: {e!r}")
        continue
    try:
        pre = json.load(open(p, encoding="utf-8")).get("hooks", {}).get("PreToolUse", [])
    except Exception as e:
        errs.append(f"{role}: não consegui ler {p}: {e!r}")
        continue
    pre_mine = [e for e in pre if any("pytest-shim" in h.get("command", "") for h in e.get("hooks", []))]
    # ga-7q35xn: o hook que reescreve `venv/bin/python -m pytest` — matcher PRÓPRIO (nunca `Bash`/`^Bash$`: o motor mescla por identidade de matcher e SUBSTITUIRIA os hooks do
    # home-scan-guard/dangerous-command), filtro `if` para só rodar em comando que cita pytest, e o script do hook no comando
    if want and not (len(pre_mine) == 1 and pre_mine[0].get("matcher") not in ("Bash", "^Bash$") and "venv-rewrite-hook.py" in pre_mine[0]["hooks"][0]["command"]
                     and pre_mine[0]["hooks"][0].get("if") == "Bash(*pytest*)"):
        errs.append(f"{role}: o overlay devia ter UM hook PreToolUse do pytest-shim (matcher próprio, if Bash(*pytest*), venv-rewrite-hook.py)")
    if not want and pre_mine:
        errs.append(f"{role}: o overlay não devia ter o hook PreToolUse do pytest-shim (só os workers)")
    mine = [e for e in ss if any("pytest-shim" in h.get("command", "") for h in e.get("hooks", []))]
    if want and not (len(mine) == 1 and mine[0].get("matcher") == "^(startup|resume|clear|compact)$" and "CLAUDE_ENV_FILE" in mine[0]["hooks"][0]["command"]):
        errs.append(f"{role}: o overlay devia ter UM hook SessionStart do pytest-shim (matcher ^(startup|resume|clear|compact)$, escreve em CLAUDE_ENV_FILE)")
    if not want and mine:
        errs.append(f"{role}: o overlay não devia ter o hook do pytest-shim (só os workers)")
print("\n".join(errs))
sys.exit(1 if errs else 0)
PYEOF
if pin_out="$(python3 -I "$PIN_SHIM_PY" "$SELF_DIR/claude-overlays" 2>&1)"; then ok "pytest-shim: wa-worker/ps-worker carregam o hook SessionStart (matcher próprio, CLAUDE_ENV_FILE); dog/revisor não"; else bad "pino do pytest-shim:"; echo "$pin_out" | sed 's/^/      /'; fi
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); del d["hooks"]["SessionStart"]
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "overlay commitado do wa-worker sem o hook SessionStart do pytest-shim" "perdeu o hook SessionStart de 'pytest-shim'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p))
for r in m["roles"]: m["roles"][r].pop("hooks_extra", None)  # todos os papéis: o dog também lista um (repro-lock, ga-89ix4m4)
del m["common"]["hooks_extra_defs"]
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
if run_check >/dev/null 2>&1; then ok "controle do controle: o hook sai do manifesto E dos overlays regenerados juntos e o check de igualdade passa calado (é por isso que existe o pino)"; else bad "esperava o check de igualdade passar calado com o hook fora de tudo"; fi
if python3 -I "$PIN_SHIM_PY" "$T/packs/town-deltas/assets/claude-overlays" >/dev/null 2>&1; then bad "o pino NÃO pegou o hook fora do manifesto e dos overlays"; else ok "reprova (pino independente): o hook sai do manifesto E dos overlays regenerados juntos"; fi
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p))
m["common"]["hooks_extra_defs"]["pytest-shim"]["hooks"]["SessionStart"][0]["matcher"] = "startup"
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "matcher do hook volta a 'startup' (o motor mescla por identidade de matcher: substituiria o gc prime --hook do workdir)" "hook SessionStart de 'pytest-shim' com matcher 'startup'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json" "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json" <<'PYEOF'
import json, sys
src = json.load(open(sys.argv[2]))["hooks"]["SessionStart"]
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["SessionStart"] = src
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "o hook vaza para o overlay do dog (que não o pediu)" "overlay 'dog': carrega o hook SessionStart de 'pytest-shim'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-ps-worker/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["SessionStart"][0]["hooks"][0]["command"] = ": pytest-shim; exit 0"
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "hook que não escreve em CLAUDE_ENV_FILE (o PATH nunca chegaria aos comandos Bash)" "não escreve em CLAUDE_ENV_FILE"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-reviewer/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["SessionStart"] = "isto não é uma lista"
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
if run_check | grep -q Traceback; then bad "o check estoura traceback com SessionStart malformado"; else ok "SessionStart malformado não gera traceback"; fi
# ga-7q35xn: o hook PreToolUse que reescreve `venv/bin/python -m pytest`
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p))
m["common"]["hooks_extra_defs"]["pytest-shim"]["hooks"]["PreToolUse"][0]["matcher"] = "^Bash$"
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "matcher do hook PreToolUse volta a '^Bash\$' (substituiria os hooks do home-scan-guard na mescla por identidade)" "hook PreToolUse de 'pytest-shim' com matcher '^Bash\$'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json" <<'PYEOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["hooks"]["PreToolUse"] = [e for e in d["hooks"]["PreToolUse"] if not any("pytest-shim" in h.get("command", "") for h in e.get("hooks", []))]
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "overlay commitado do wa-worker sem o hook PreToolUse do pytest-shim" "perdeu o hook PreToolUse de 'pytest-shim'"
if python3 -I "$PIN_SHIM_PY" "$T/packs/town-deltas/assets/claude-overlays" >/dev/null 2>&1; then bad "o pino NÃO pegou o wa-worker sem o PreToolUse"; else ok "reprova (pino independente): wa-worker sem o hook PreToolUse"; fi
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-dog/.claude/settings.json" "$T/packs/town-deltas/assets/claude-overlays/pool-wa-worker/.claude/settings.json" <<'PYEOF'
import json, sys
src = [e for e in json.load(open(sys.argv[2]))["hooks"]["PreToolUse"] if any("pytest-shim" in h.get("command", "") for h in e.get("hooks", []))]
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["PreToolUse"] = d["hooks"].get("PreToolUse", []) + src
json.dump(d, open(p, "w"), indent=2, ensure_ascii=False); open(p, "a").write("\n")
PYEOF
expect_fail "o hook PreToolUse vaza para o overlay do dog (que não o pediu)" "overlay 'dog': carrega o hook PreToolUse de 'pytest-shim'"
if python3 -I "$PIN_SHIM_PY" "$T/packs/town-deltas/assets/claude-overlays" >/dev/null 2>&1; then bad "o pino NÃO pegou o PreToolUse no dog"; else ok "reprova (pino independente): o hook PreToolUse no dog"; fi
# `live`: registrado != vivo. O hook é [ -f "$P" ] || exit 0, então um overlay correto com o script ausente é um no-op calado.
reset_tree
LIVEROOT="$W/liveroot"; mkdir -p "$LIVEROOT/.gascity-gastown-hq/scripts"
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)"; then bad "live deveria dar INERT (o script não existe em $LIVEROOT)"; else echo "$o" | grep -q 'INERT.*dog' && ok "live: overlay registrado + script AUSENTE = INERT, rc != 0" || bad "live: sem INERT no output: $o"; fi
: > "$LIVEROOT/.gascity-gastown-hq/scripts/home-scan-guard.sh"
# ga-fl2nek: com o guard presente e o atalho de pytest AUSENTE, os workers ficam INERT (o hook é `[ -x "$D/python3" ] || exit 0`: registrado e calado)
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)"; then bad "live deveria dar INERT para o atalho de pytest ausente"; else echo "$o" | grep -q 'INERT.*wa-worker.*pytest-shim' && ok "live: guard presente + atalho de pytest AUSENTE = INERT no worker, rc != 0" || bad "live: sem INERT do atalho no output: $o"; fi
mkdir -p "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/bin"; : > "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/bin/python3"; chmod 755 "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/bin/python3"
# ga-7q35xn: python3 executável MAS o script do hook PreToolUse ausente = o hook PreToolUse é no-op calado (`[ -f … ]`), então `live` diz INERT para ele
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)"; then bad "live deveria dar INERT sem o venv-rewrite-hook.py"; else echo "$o" | grep -q 'INERT.*wa-worker.*venv-rewrite-hook.py' && ok "live: python3 presente mas venv-rewrite-hook.py AUSENTE = INERT no worker, rc != 0" || bad "live: sem INERT do script do hook no output: $o"; fi
: > "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/venv-rewrite-hook.py"
# gate-fix (ga-fl2nek): python3 PRESENTE mas SEM bit de execução = o hook `[ -x ]` é no-op calado, então `live` diz INERT (antes dizia LIVE: o arquivo existia)
chmod 644 "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/bin/python3"
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)"; then bad "live deveria dar INERT para o atalho sem bit de execução"; else echo "$o" | grep -q 'INERT.*wa-worker.*pytest-shim' && ok "live: atalho de pytest presente mas NÃO executável = INERT no worker, rc != 0" || bad "live: sem INERT do atalho não executável no output: $o"; fi
chmod 755 "$LIVEROOT/.gascity-gastown-hq/scripts/pytest-shim/bin/python3"
# ga-89ix4m4: o hook da trava de teste é `[ -f "$P" ] || exit 0`; `live` confere o script (executável) e o motor ao lado em dog e wa-worker; revisor e ps-worker não o têm
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)"; then bad "live deveria dar INERT sem repro-lock-guard.sh"; else echo "$o" | grep -q 'INERT.*dog.*repro-lock-guard.sh' && echo "$o" | grep -q 'INERT.*wa-worker.*repro-lock.py' && ! echo "$o" | grep -q 'reviewer.*repro-lock' && ok "live: pytest-shim presente mas repro-lock-guard.sh/repro-lock.py AUSENTES = INERT em dog e wa-worker, rc != 0" || bad "live: sem INERT da trava de teste no output: $o"; fi
: > "$LIVEROOT/.gascity-gastown-hq/scripts/repro-lock.py"; : > "$LIVEROOT/.gascity-gastown-hq/scripts/repro-lock-guard.sh"; chmod 755 "$LIVEROOT/.gascity-gastown-hq/scripts/repro-lock-guard.sh"
if o="$(PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" live --gt-root "$LIVEROOT" 2>&1)" && [ "$(echo "$o" | grep -c '^  LIVE')" = "12" ]; then ok "live: guard + atalho + trava de teste presentes = 4 guards e, por worker, python3 + venv-rewrite-hook.py (2 papéis × 2) e repro-lock-guard.sh + repro-lock.py (2 papéis × 2) LIVE, rc 0"; else bad "live: esperava 12 LIVE e rc 0: $o"; fi
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); m["common"]["hooks"]["PreToolUse"][0]["hooks"][0]["if"] = "Bash(du *)"
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False); open(p, "a").write("\n")
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "hook ganha um campo 'if' (não enxerga dentro de for/do/done: o guard deixaria de pegar o incidente)" "campo 'if'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays" <<'EOF'
import json,sys
d=sys.argv[1]; p=d+"/pool-roles.json"; m=json.load(open(p)); m["common"]["deny_tools"].append("Read"); json.dump(m,open(p,"w"),indent=1,ensure_ascii=False)
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "manifesto passa a negar Read (tool essencial)" "nega tool essencial"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays" <<'EOF'
import json,sys
p=sys.argv[1]+"/pool-roles.json"; m=json.load(open(p)); m["roles"]["dog"]["deny_tools_extra"].append("Agent"); json.dump(m,open(p,"w"),indent=1,ensure_ascii=False)
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "construtor (dog) passa a negar Agent" "construtor nega tool que usa"
# gate ga-0g70nl: a 1ª versão negava ao REVISOR Monitor/TaskStop/ScheduleWakeup/Skill por uma premissa de "0 uso" que um contador cego produziu; medido
# de verdade, o gate-reviewer usa Monitor (13), TaskStop (22), ScheduleWakeup (3), Skill (3) e o refino-gate-reviewer usa Skill (3). O `check` tem que
# recusar a regressão — antes, `if td_role != "reviewer"` deixava o revisor negar qualquer coisa.
for t in Monitor TaskStop ScheduleWakeup Skill; do
  reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays" "$t" <<'EOF'
import json, sys
p = sys.argv[1] + "/pool-roles.json"; m = json.load(open(p)); m["roles"]["reviewer"]["deny_tools_extra"].append(sys.argv[2])
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False)
EOF
  PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
  expect_fail "revisor passa a negar $t (o gate-reviewer/refino-gate-reviewer a usa de verdade)" "nega tool essencial"
done
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays" <<'EOF'
import json,sys
p=sys.argv[1]+"/pool-roles.json"; m=json.load(open(p)); m["common"]["claude_md_excludes"]=[x for x in m["common"]["claude_md_excludes"] if not x.endswith("AGENTS.md")]; json.dump(m,open(p,"w"),indent=1,ensure_ascii=False)
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "exclude sem AGENTS.md (o fallback que reintroduz 24k chars)" "AGENTS.md é o fallback"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
# tira ps-worker da guarda de mockup-s3 SÓ no fragment; o manifesto continua dizendo que ps-worker recebe.
# Asserta que mutou (senão o controle seria vácuo: passaria por não ter mudado nada).
old='(eq .TD_ROLE "ps-worker") (eq .TD_ROLE "wa-worker") -}}{{/* td:mockup-s3 */ -}}'; assert old in s, "mutação não aplicou: formato da guarda mudou"
open(p,"w",encoding="utf-8").write(s.replace(old,'(eq .TD_ROLE "wa-worker") -}}{{/* td:mockup-s3 */ -}}',1))
EOF
expect_fail "guarda de mockup-s3 editada (some ps-worker) sem mexer no manifesto" "diverge do manifesto"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
# ga-yvs19w: a linha do mbp-run.sh é só dos workers ("não mexer em prompts de crew"). Alarga a guarda no fragment pra incluir agente SEM
# TD_ROLE (Mayor, crews, witness) — o manifesto continua dizendo show_unset=false. Asserta que mutou (senão o controle seria vácuo).
old='{{ if or (eq .TD_ROLE "ps-worker") (eq .TD_ROLE "wa-worker") -}}{{/* td:mbp-offload-tests */ -}}'; assert old in s, "mutação não aplicou: formato da guarda mudou"
open(p,"w",encoding="utf-8").write(s.replace(old,'{{ if or (not .TD_ROLE) (eq .TD_ROLE "ps-worker") (eq .TD_ROLE "wa-worker") -}}{{/* td:mbp-offload-tests */ -}}',1))
EOF
expect_fail "linha do mbp-run.sh vaza para agente sem TD_ROLE (Mayor/crews) — a guarda do fragment diverge do manifesto" "diverge do manifesto"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
# ga-075h15: o parágrafo do hq no nó é só dos 3 construtores de pool (dog, wa-worker, ps-worker); Mayor/crews (sem TD_ROLE) ficam byte-idênticos.
# Alarga a guarda no fragment pra incluir agente SEM TD_ROLE — o manifesto continua dizendo show_unset=false. Asserta que mutou.
old='{{ if or (eq .TD_ROLE "dog") (eq .TD_ROLE "ps-worker") (eq .TD_ROLE "wa-worker") -}}{{/* td:hq-selftest-node */ -}}'; assert old in s, "mutação não aplicou: formato da guarda mudou"
open(p,"w",encoding="utf-8").write(s.replace(old,'{{ if or (not .TD_ROLE) (eq .TD_ROLE "dog") (eq .TD_ROLE "ps-worker") (eq .TD_ROLE "wa-worker") -}}{{/* td:hq-selftest-node */ -}}',1))
EOF
expect_fail "parágrafo do hq no nó vaza para agente sem TD_ROLE (Mayor/crews) — a guarda do fragment diverge do manifesto" "diverge do manifesto"
reset_tree; sed -i.bak 's/Verifique o ARTEFATO, nunca o relato/Verifique o resultado/' "$T/packs/town-deltas/template-fragments/town-deltas.template.md"
expect_fail "núcleo perde 'verificação de artefato'" "NÚCLEO: sentinela 'verificacao-de-artefato'"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
# move a sentinela do núcleo para DENTRO de uma seção guardada: a frase continua no arquivo, mas some pra alguns papéis
needle="Secrets — Bitwarden é source of truth"; assert needle in s
s=s.replace("**"+needle+".**","**Segredos.**",1).replace("{{ end -}}\n{{ if not .TD_ROLE -}}{{/* td:witness-startup */ -}}\n","{{ end -}}\n{{ if not .TD_ROLE -}}{{/* td:witness-startup */ -}}\n"+needle+" (só aqui)\n",1)
open(p,"w",encoding="utf-8").write(s)
EOF
expect_fail "sentinela de segredos migra para seção guardada (existe no arquivo, mas não é núcleo)" "NÚCLEO: sentinela 'segredos'"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays" <<'EOF'
import json, sys
p = sys.argv[1] + "/pool-roles.json"; m = json.load(open(p)); m["roles"]["dog"]["auto_memory"] = True
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False)
EOF
PP_ASSETS_DIR="$T/packs/town-deltas/assets" python3 "$BUILD" build >/dev/null 2>&1
expect_fail "dog volta a carregar o índice de memória do Mayor (o corte que a bead manda)" "índice de memória desse papel é o do Mayor"
reset_tree; python3 - "$T/packs/town-deltas/assets/claude-overlays/pool-roles.json" <<'EOF'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); m["doctrine"]["guarded"]["claudemd-carryover"]["roles"].remove("wa-worker")
json.dump(m, open(p, "w"), indent=1, ensure_ascii=False)
EOF
expect_fail "wa-worker tem o CLAUDE.md excluído mas deixa de receber o carry-over (as regras só-do-CLAUDE.md sumiriam em silêncio)" "não recebe 'claudemd-carryover'"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
s=s.replace("{{/* td:core:rule-2 */ -}}","{{/* td:core:rule-1 */ -}}",1); open(p,"w",encoding="utf-8").write(s)
EOF
expect_fail "id de seção duplicado" "id de seção repetido"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read(); s=s.replace("\n{{ end -}}\n","\n",1); open(p,"w",encoding="utf-8").write(s)
EOF
expect_fail "guarda sem {{ end -}} (template quebraria o prompt de TODOS os agentes)" "fragment"
# ga-vhzdh5.2: o `## Contents` do arquivo-fonte mora num comentário de template ANTES do 1º marcador. O controle positivo (cópia intacta
# passa) já cobre a forma boa; estes três provam que o que a torna segura não afrouxou — cada mutação asserta que aplicou (senão seria vácua).
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
old="\n*/ -}}\n{{/* td:core:intro */ -}}"; assert old in s, "mutação não aplicou: o cabeçalho com ## Contents não está no formato esperado"
open(p,"w",encoding="utf-8").write(s.replace(old,"\n{{/* td:core:intro */ -}}",1))
EOF
expect_fail "comentário de cabeçalho sem a linha de fechamento (engoliria o fragment inteiro)" "comentário de cabeçalho só pode fechar numa linha exata"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
old="\n*/ -}}\n{{/* td:core:intro */ -}}"; assert old in s, "mutação não aplicou: o cabeçalho com ## Contents não está no formato esperado"
open(p,"w",encoding="utf-8").write(s.replace(old,"\n*/}}\n{{/* td:core:intro */ -}}",1))
EOF
expect_fail "comentário de cabeçalho fechado SEM o trim '-}}' (sobraria um \\n no prompt de todo agente)" "comentário de cabeçalho só pode fechar numa linha exata"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
old="\n*/ -}}\n{{/* td:core:intro */ -}}"; assert old in s, "mutação não aplicou: o cabeçalho com ## Contents não está no formato esperado"
open(p,"w",encoding="utf-8").write(s.replace(old,"\n*/ -}}\ntexto solto entre o cabeçalho e o 1º marcador\n{{/* td:core:intro */ -}}",1))
EOF
expect_fail "texto solto depois do comentário de cabeçalho continua reprovado (só o comentário é aceito fora de bloco)" "texto fora de qualquer bloco marcado"
reset_tree; python3 - "$T/packs/town-deltas/template-fragments/town-deltas.template.md" <<'EOF'
import sys
p=sys.argv[1]; s=open(p,encoding="utf-8").read()
old="\n*/ -}}\n{{/* td:core:intro */ -}}"; assert old in s, "mutação não aplicou: o cabeçalho com ## Contents não está no formato esperado"
open(p,"w",encoding="utf-8").write(s.replace(old,"\n*/ -}}\n{{/*\nsegundo comentário solto\n*/ -}}\n{{/* td:core:intro */ -}}",1))
EOF
expect_fail "um SEGUNDO comentário de cabeçalho reprovado (a regra é um comentário só, não 'comentários à vontade')" "texto fora de qualquer bloco marcado"

echo "== C. fiação: overlay_dir + TD_ROLE por papel (city.toml patches + agent.toml)"
wiring_check() { python3 - "$1" "$2" <<'EOF'
import json, sys, tomllib
from pathlib import Path
hq, man = Path(sys.argv[1]), json.load(open(sys.argv[2]))
city = tomllib.load(open(hq / "city.toml", "rb"))
patches = [p for p in city.get("patches", {}).get("agent", [])]
def effective(name):
    """overlay_dir (último vence), env (merge aditivo) e work_dir de um agente: patches do city.toml + o próprio agent.toml.
    work_dir None = nenhuma fonte visível AQUI o declarou (≠ "" declarado vazio)."""
    ov, env, wd = None, {}, None
    at = hq / "agents" / name / "agent.toml"
    if at.exists():
        a = tomllib.load(open(at, "rb")); ov = a.get("overlay_dir", ov); env.update(a.get("env", {})); wd = a.get("work_dir", wd)
    for p in patches:
        if p.get("name") in (name, "gastown." + name) and p.get("dir", "") == "":
            ov = p.get("overlay_dir", ov); env.update(p.get("env", {})); wd = p.get("work_dir", wd)
    return ov, env, wd
def residency(name, wd):
    """ONDE o agente roda, derivado da config EFETIVA (mesma lei de overlay-root-leak-guard.resolve_workdir), nunca do rótulo do manifesto (gate ga-3d1wno r1: o
    rótulo decidia o que a engine não lê — manifesto calado/errado pulava todo ramo do incidente e o teste passava como se soubesse).
    'root' (sem work_dir, ou work_dir que resolve pra raiz) | 'instance' (template {{...}}: um dir por sessão) | 'own' (dir fixo, não-raiz)
    | 'unseen' (nenhum agent.toml/patch do repo declara o work_dir — ex.: dog; o guard vivo lê `gc config show`) | 'unresolvable'."""
    if wd is None and not (hq / "agents" / name / "agent.toml").exists(): return "unseen"
    wd = (wd or "").strip()
    if not wd: return "root"
    if "{{" in wd: return "instance"
    p = Path(wd); p = p if p.is_absolute() else hq / p
    try: return "root" if p.resolve() == hq.resolve() else "own"
    except (OSError, RuntimeError): return "unresolvable"
errs, notes = [], []
base = "packs/town-deltas/assets/claude-overlays/"
claimed = set()
for role, r in man["roles"].items():
    for ag in r["agents"]:
        bare = ag.split(".")[-1]; claimed.add(bare)
        ov, env, wd = effective(bare if bare != "dog" else "dog")
        # wired_overlay (Mayor, 49cd6f040): papel cujo overlay próprio foi DESLIGADO de propósito (ex.: revisor, ga-swnkfm) — a fiação tem que bater com ele.
        want_name = r.get("wired_overlay", r["overlay"])
        want = base + want_name
        # ga-swnkfm (26/09): overlay_dir faz JSON-merge em <workdir>/.claude/settings.json e o .gc/settings.json de TODAS as sessões é derivado do
        # <cidade>/.claude/settings.json. Agente SEM work_dir roda na RAIZ da cidade => só o overlay BASE é seguro ali (o pool-reviewer vazou: gate-done
        # off + CLAUDE.md fora + memória off pra cidade inteira). Gate ga-3d1wno r1: a residência vem da config EFETIVA (residency()), não do rótulo;
        # o rótulo `workdir` é OBRIGATÓRIO em todo papel com overlay != base e é conferido CONTRA a config (ausente/typo/meio-revert reprovam).
        declared, base_ov = r.get("workdir"), man["base_overlay"]
        wired_non_base = want_name != base_ov
        res = residency(bare, wd)
        if ov != want:
            why = f" — o agente roda na RAIZ: lá só o overlay base `{base_ov}` é seguro (ga-swnkfm; ver overlay-root-leak-guard.py)" if res == "root" else ""
            errs.append(f"{ag}: overlay_dir={ov!r}, esperado {want!r}{why}")
        if declared not in ("own", "city-root") and (wired_non_base or declared is not None):
            errs.append(f"{ag}: manifesto tem workdir={declared!r} (ausente = None) mas o papel fia o overlay {want_name!r}; tem que ser \"own\" ou \"city-root\" — sem o rótulo o teste não sabe onde o papel roda (foi a lacuna que deixava o incidente passar)")
        if res == "root" and wired_non_base:
            errs.append(f"{ag}: roda na RAIZ da cidade ({'sem work_dir' if not (wd or '').strip() else f'work_dir={wd!r} resolve pra raiz'}; lido da config efetiva, não do manifesto) e fia o overlay {want_name!r} — na raiz só o base `{base_ov}` é seguro (foi o incidente do ga-swnkfm); dê work_dir próprio e FIXO ao agente ou fie o base")
        if declared == "own" and res == "root":
            errs.append(f"{ag}: manifesto diz workdir=own mas o agente " + ("NÃO declara work_dir" if not (wd or "").strip() else f"tem work_dir={wd!r}, que resolve pra RAIZ da cidade") + " — ele roda na RAIZ e o overlay do papel vaza pra cidade inteira (ga-swnkfm)")
        if declared == "city-root" and res in ("own", "instance"):
            errs.append(f"{ag}: manifesto diz workdir=city-root mas o agente tem work_dir={wd!r} — troque o manifesto para \"own\" (e religue o overlay do papel) ou tire o work_dir")
        # work_dir com template (`{{.AgentBase}}` etc.) o engine resolve POR SESSÃO: um diretório por sessão de revisor (~700/semana; o dir de dog já tem 507). Fixo.
        if declared == "own" and res == "instance":
            errs.append(ag + f": work_dir={wd!r} tem template — o engine resolve `{{{{.AgentBase}}}}` por SESSÃO (um diretório por sessão de revisor, ~700/semana); use um work_dir FIXO")
        if res == "unresolvable":
            errs.append(f"{ag}: não consegui resolver work_dir={wd!r} — desconhecido não é 'não-raiz'")
        # 3º estado, dito em voz alta: nenhum agent.toml/patch do repo declara o work_dir (dog). Não é 'seguro' nem 'raiz' — quem cobre é o guard vivo.
        if res == "unseen":
            notes.append(f"{ag}: nenhum agent.toml/patch do repo declara o work_dir — residência NÃO verificada aqui; coberta por overlay-root-leak-guard.py (lê `gc config show`)")
        # overlay_dir que NÃO existe é NO-OP SILENCIOSO no engine (internal/overlay: "se srcDir não existe, retorna nil"): a sessão nasce
        # SEM overlay — sem o deny de `rm -rf` (ga-q640n), sem RC off (wa-cy6we) e sem nenhum corte. Sem erro. Por isso o arquivo tem que existir.
        if ov and not (hq / ov / ".claude" / "settings.json").is_file(): errs.append(f"{ag}: overlay_dir aponta pra {ov!r} mas {ov}/.claude/settings.json NÃO existe (no-op silencioso: sessão sem overlay nenhum)")
        if env.get("TD_ROLE") != r["td_role"]: errs.append(f"{ag}: TD_ROLE={env.get('TD_ROLE')!r}, esperado {r['td_role']!r}")
    # ga-evyp9le.3: templates REMOTOS que só ganham TD_ROLE (sem overlay: o provider ignora overlay_dir/work_dir/env no host; a doutrina é renderizada na CIDADE,
    # onde o env do agent.toml vale). Aqui não há overlay nem work_dir a conferir — só o TD_ROLE, que é o que faz o revisor remoto receber 43.027 chars e não 97.897.
    # vazio → papel sem `td_role_only_agents` não confere nada; falhou/ilegível → agent.toml ausente ou que não abre é erro (nunca "sem TD_ROLE por acaso")
    # vazio → sem a chave, lista vazia; falhou/ilegível → não é lista (texto solto percorreria letra a letra): erro dito, nada é percorrido
    only = r.get("td_role_only_agents", [])
    if not isinstance(only, list):
        errs.append(f"papel {role}: td_role_only_agents não é uma lista ({type(only).__name__}): não sei quais são os remotos"); only = []
    for ag in only:
        claimed.add(ag)
        # ga-nx5cqvk.6: agente do pack BUILTIN (gastown.mayor) não tem agents/<nome>/ no repo: o TD_ROLE vem do patch do city.toml. Só vale quando NENHUMA pasta do agente existe E um patch
        # tem exatamente esse nome; qualquer outro caso (pasta sem agent.toml, nome com typo) segue no caminho antigo e reprova.
        # vazio → sem pasta e sem patch = erro do caminho antigo (agent.toml não abre); falhou/ilegível → idem, nunca "sem TD_ROLE por acaso"
        if not (hq / "agents" / ag).exists() and any(p.get("name") == ag and p.get("dir", "") == "" for p in patches):
            got = effective(ag.split(".")[-1])[1].get("TD_ROLE")
        else:
            try:
                with open(hq / "agents" / ag / "agent.toml", "rb") as fh: rem = tomllib.load(fh)
            except (OSError, tomllib.TOMLDecodeError) as e:
                errs.append(f"{ag}: td_role_only_agents lista o agente, mas agents/{ag}/agent.toml não abre ({type(e).__name__})"); continue
            got = (rem.get("env") or {}).get("TD_ROLE")
        if got != r["td_role"]: errs.append(f"{ag}: TD_ROLE={got!r}, esperado {r['td_role']!r} (template remoto só-TD_ROLE do papel {role})")
# ga-evyp9le.3: a cidade abre UM template de revisor remoto por host (hetzner, mbp, mini16...). Um novo, copiado de um velho, nasce SEM TD_ROLE e recebe a doutrina inteira
# em silêncio: toda pasta agents/*reviewer-remote*/ (qualquer família de revisor) tem que estar no manifesto do revisor (o glob olha o disco, não o manifesto, senão o template esquecido passa).
# vazio → nenhuma pasta casa = nada a conferir (cidade sem revisor remoto); falhou/ilegível → um agents/ que não existe NÃO passa no vazio: o glob de um diretório ausente volta vazio sem erro,
# então aqui reprova antes (`is_dir`), em vez de dar "nenhum revisor remoto fora do manifesto" por falta de onde olhar
if not (hq / "agents").is_dir(): errs.append(f"{hq}/agents não é um diretório: não há onde procurar templates de revisor remoto (estado desconhecido, não 'nenhum fora do manifesto')")
rev = man["roles"].get("reviewer", {})
# vazio → sem a chave, nenhum remoto reivindicado; falhou/ilegível → não é lista: não reivindica ninguém (o erro de forma já foi dito no laço dos papéis)
rev_only = rev.get("td_role_only_agents", [])
rev_claimed = {a.split(".")[-1] for a in rev.get("agents", [])} | set(rev_only if isinstance(rev_only, list) else [])
for at in sorted((hq / "agents").glob("*reviewer-remote*/agent.toml")):
    if at.parent.name not in rev_claimed:
        errs.append(f"agents/{at.parent.name}: revisor remoto FORA do manifesto — sem TD_ROLE=reviewer ele recebe a doutrina inteira (97.897 chars, não os 43.027 do revisor); liste-o em roles.reviewer.td_role_only_agents e ponha env = {{ TD_ROLE = \"reviewer\" }} no agent.toml")
# quem NÃO está no manifesto: nenhum TD_ROLE (fail-open) — varre city.toml (tudo) e todo agent.toml
import re
allowed_city = len(claimed & {"dog", "wa-worker", "ps-worker", "gastown.mayor"})
n_city = len(re.findall(r"^\s*env\s*=\s*\{[^}]*TD_ROLE", (hq / "city.toml").read_text(encoding="utf-8"), flags=re.M))
if n_city != allowed_city: errs.append(f"city.toml declara TD_ROLE em {n_city} patches; esperado {allowed_city} (dog/wa-worker/ps-worker/gastown.mayor)")
for at in sorted((hq / "agents").glob("*/agent.toml")):
    name = at.parent.name
    a = tomllib.load(open(at, "rb"))
    has = "TD_ROLE" in (a.get("env") or {})
    if has and name not in claimed: errs.append(f"agents/{name}: tem TD_ROLE mas não está no manifesto (perderia doutrina em silêncio)")
# sem dado de uso -> seguem no overlay `pool` (a promessa do manifesto: 'papéis que NÃO estão aqui seguem como antes')
for name in ("boot", "deacon", "auto-refiner", "context-check-reviewer"):
    ov, _, _ = effective(name)
    if ov != base + "pool": errs.append(f"{name}: overlay_dir={ov!r}; esperado o `pool` original (sem dado de uso para trocar)")
for n in notes: print("      ~", n)
for e in errs: print("      ✗", e)
sys.exit(1 if errs else 0)
EOF
}
wiring_check "$HQ" "$SELF_DIR/claude-overlays/pool-roles.json" && ok "fiação bate com o manifesto" || bad "fiação diverge do manifesto (ver acima)"

# C3. controles negativos da fiação — o incidente ga-swnkfm (26/09) passou por um teste de fiação que só conferia "o agente aponta pro overlay do
#     manifesto": ele EXIGIA o pool-reviewer e o pool-reviewer é justamente o que vaza quando o agente roda na raiz. HQ descartável, mesmas leis.
#     A cópia de partida é o estado REAL (revisor com work_dir próprio + pool-reviewer, ga-3d1wno); cada caso muta UMA lei e TEM que reprovar.
H="$W/hq"; mkdir -p "$H/packs/town-deltas/assets" "$H/agents"
ln -s "$SELF_DIR/claude-overlays" "$H/packs/town-deltas/assets/claude-overlays"
reset_hq() {
  # ga-evyp9le.3: recomeça de agents/ LIMPO — um caso que cria uma pasta de agente nova (ex.: gate-reviewer-remote-novo) não pode vazar para o caso seguinte
  rm -rf "$H/agents"; mkdir -p "$H/agents"
  cp "$HQ/city.toml" "$H/city.toml"; cp "$SELF_DIR/claude-overlays/pool-roles.json" "$H/man.json"
  for d in "$HQ"/agents/*/; do n="$(basename "$d")"; mkdir -p "$H/agents/$n"; [ -f "$d/agent.toml" ] && cp "$d/agent.toml" "$H/agents/$n/agent.toml"; done
  return 0
}
pyedit() { python3 - "$@" <<'EOF'
import sys
p, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(p, encoding="utf-8").read()
if old not in s: sys.exit(f"pyedit: '{old}' não está em {p}")
open(p, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
}
dropline() { # $1=arquivo $2=prefixo da linha a apagar (falha se nenhuma linha casa: mutação que não mutou nada seria um controle falso)
  python3 - "$1" "$2" <<'EOF'
import sys
p, pre = sys.argv[1], sys.argv[2]
lines = open(p, encoding="utf-8").read().split("\n")
keep = [l for l in lines if not l.startswith(pre)]
if len(keep) == len(lines): sys.exit(f"dropline: nenhuma linha começa com '{pre}' em {p}")
open(p, "w", encoding="utf-8").write("\n".join(keep))
EOF
}
man_edit() { # $1=disabled|leak — disabled: overlay do revisor DESLIGADO de propósito (city-root + wired_overlay=pool); leak: só workdir=city-root (o manifesto passa a ESPERAR o pool-reviewer na raiz)
  python3 - "$H/man.json" "$1" <<'EOF'
import json, sys
p, mode = sys.argv[1], sys.argv[2]
m = json.load(open(p, encoding="utf-8")); r = m["roles"]["reviewer"]
r["workdir"] = "city-root"
if mode == "disabled": r["wired_overlay"] = "pool"; r["_wired_overlay_why"] = "teste"
json.dump(m, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
EOF
}
man_set() { # $1=papel $2=chave $3=valor JSON | __DEL__ — muta UMA chave do manifesto (apagar chave que não existe falha: mutação que não mutou nada seria controle falso)
  python3 - "$H/man.json" "$1" "$2" "$3" <<'EOF'
import json, sys
p, role, key, val = sys.argv[1:5]
m = json.load(open(p, encoding="utf-8")); r = m["roles"][role]
if val == "__DEL__":
    if key not in r: sys.exit(f"man_set: {role} não tem a chave {key}")
    del r[key]
else:
    r[key] = json.loads(val)
json.dump(m, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
EOF
}
REVS="gate-reviewer refino-gate-reviewer"
expect_wiring_fail() { # $1=descrição $2...=trechos esperados (TODOS têm que aparecer: cada um é uma trava diferente)
  local d="$1" o rc n miss=""; shift; o="$(wiring_check "$H" "$H/man.json" 2>&1)"; rc=$?
  for n in "$@"; do echo "$o" | grep -q -F -- "$n" || miss="$miss '$n'"; done
  if [ $rc -ne 0 ] && [ -z "$miss" ]; then ok "reprova: $d"; else bad "fiação NÃO reprovou (rc=$rc): $d — faltou:${miss:- (rc=0)}"; echo "$o" | sed 's/^/      /' | head -5; fi
}
reset_hq; if o="$(wiring_check "$H" "$H/man.json" 2>&1)"; then ok "controle positivo: cópia intacta da fiação REAL (revisor com work_dir próprio + pool-reviewer) passa"; else bad "cópia intacta da fiação deveria passar"; echo "$o" | sed 's/^/      /' | head -5; fi
reset_hq; for r in $REVS; do dropline "$H/agents/$r/agent.toml" 'work_dir'; done
expect_wiring_fail "INCIDENTE: revisor com pool-reviewer SEM work_dir (o overlay vaza da raiz pra cidade inteira)" "NÃO declara work_dir"
reset_hq; man_edit leak; for r in $REVS; do dropline "$H/agents/$r/agent.toml" 'work_dir'; done
expect_wiring_fail "INCIDENTE com manifesto E agent.toml concordando no vazamento (estado do commit eb4ef5b6b: o teste antigo o EXIGIA)" "na raiz só o base"
reset_hq; man_edit disabled
expect_wiring_fail "manifesto diz city-root + overlay base, mas os revisores JÁ têm work_dir e pool-reviewer (manifesto velho / meio-revert)" "tem work_dir"
reset_hq; for r in $REVS; do pyedit "$H/agents/$r/agent.toml" 'claude-overlays/pool-reviewer"' 'claude-overlays/pool"'; dropline "$H/agents/$r/agent.toml" 'work_dir'; done
expect_wiring_fail "meio-revert: agent.toml voltou ao pool e sem work_dir, mas o manifesto ainda diz own + pool-reviewer" "overlay_dir="
reset_hq; for r in $REVS; do pyedit "$H/agents/$r/agent.toml" 'work_dir = ".gc/agents/'"$r"'"' 'work_dir = ".gc/agents/{{.AgentBase}}"'; done
expect_wiring_fail "work_dir com template {{.AgentBase}} (um diretório por SESSÃO de revisor, ~700/semana)" "tem template"
# Gate ga-3d1wno r1 (4 estados reproduzidos pelo revisor): a residência vinha do RÓTULO do manifesto, mas a engine age sobre o work_dir REAL. Manifesto calado,
# com typo ou errado pulava todo ramo do incidente e a fiação PASSAVA — o mesmo resultado de "sei que é seguro". Agora a residência sai da config efetiva.
reset_hq; man_set reviewer workdir __DEL__; for r in $REVS; do dropline "$H/agents/$r/agent.toml" 'work_dir'; done
expect_wiring_fail "INCIDENTE VERBATIM (eb4ef5b6b): manifesto SEM a chave workdir + revisor sem work_dir + pool-reviewer — o rótulo calado não pode esconder a raiz" "roda na RAIZ" "workdir=None"
reset_hq; man_set reviewer workdir '"city_root"'; for r in $REVS; do dropline "$H/agents/$r/agent.toml" 'work_dir'; done
expect_wiring_fail "typo no rótulo (city_root) + sem work_dir + pool-reviewer" "roda na RAIZ" "workdir='city_root'"
reset_hq; man_set reviewer workdir __DEL__
expect_wiring_fail "config SEGURA (work_dir próprio) mas rótulo ausente: papel novo sem workdir não passa calado" "workdir=None"
reset_hq; man_set dog workdir __DEL__
expect_wiring_fail "mesmo rótulo obrigatório no papel cujo work_dir o repo não enxerga (dog)" "gastown.dog: manifesto tem workdir=None"
for wd_root in . "$H" agents/..; do
  reset_hq; for r in $REVS; do pyedit "$H/agents/$r/agent.toml" 'work_dir = ".gc/agents/'"$r"'"' 'work_dir = "'"$wd_root"'"'; done
  expect_wiring_fail "workdir=own com work_dir='$wd_root' (= a raiz da cidade, escrito de outro jeito)" "roda na RAIZ" "resolve pra RAIZ"
done
reset_hq; dropline "$H/agents/wa-worker/agent.toml" 'work_dir'
expect_wiring_fail "a regra vale pra TODO papel, não só o revisor: wa-worker sem work_dir com overlay pool-wa-worker" "wa-worker: roda na RAIZ"
reset_hq; printf '\n[[patches.agent]]\nname = "gastown.dog"\ndir = ""\nwork_dir = "."\n' >> "$H/city.toml"
expect_wiring_fail "canal patch do city.toml: dog ganha work_dir='.' (raiz) — antes nenhum teste olhava esse canal" "gastown.dog: roda na RAIZ"
reset_hq; o="$(wiring_check "$H" "$H/man.json" 2>&1)"
if echo "$o" | grep -q -F "gastown.dog: nenhum agent.toml/patch do repo declara o work_dir"; then ok "3º estado dito em voz alta: work_dir do dog invisível ao repo sai como NOTA (não passa em silêncio)"; else bad "o 3º estado (dog sem work_dir visível) não foi reportado"; echo "$o" | sed 's/^/      /' | head -3; fi
reset_hq; man_edit disabled; for r in $REVS; do pyedit "$H/agents/$r/agent.toml" 'claude-overlays/pool-reviewer"' 'claude-overlays/pool"'; dropline "$H/agents/$r/agent.toml" 'work_dir'; done
if o="$(wiring_check "$H" "$H/man.json" 2>&1)"; then ok "caminho legítimo de DESLIGAR passa: workdir=city-root + wired_overlay=pool + overlay pool + sem work_dir"; else bad "o caminho legítimo de desligar o pool-reviewer deveria passar"; echo "$o" | sed 's/^/      /' | head -5; fi

# ga-evyp9le.3: templates REMOTOS só-TD_ROLE (revisores do Hetzner, do MBP e do 16: sem overlay, o provider ignora overlay_dir/work_dir/env no host; a doutrina é renderizada na CIDADE e
# lá o env do agent.toml vale). Antes da ga-evyp9le.3 nenhum tinha TD_ROLE e cada sessão deles pagava os 97.897 chars do fragment inteiro, não os 43.027 do revisor local. Cada caso muta UMA lei
# a partir do estado REAL e TEM que reprovar (um controle que não mutou nada seria falso: dropline/pyedit/man_set falham alto).
reset_hq; dropline "$H/agents/gate-reviewer-remote-mini16/agent.toml" 'env = '
expect_wiring_fail "REGRESSÃO que a ga-evyp9le.3 consertou: o revisor remoto do 16 perde o TD_ROLE e volta a receber a doutrina inteira" "gate-reviewer-remote-mini16: TD_ROLE=None, esperado 'reviewer'"
reset_hq; pyedit "$H/agents/gate-reviewer-remote/agent.toml" 'TD_ROLE = "reviewer"' 'TD_ROLE = "dog"'
expect_wiring_fail "revisor remoto do Hetzner com o papel errado (dog): receberia a doutrina de construtor" "gate-reviewer-remote: TD_ROLE='dog', esperado 'reviewer'"
reset_hq; man_set reviewer td_role_only_agents '["gate-reviewer-remote","gate-reviewer-remote-mini16"]'
expect_wiring_fail "o MBP sai do manifesto mas o agent.toml mantém o TD_ROLE (a doutrina mudaria em silêncio)" "agents/gate-reviewer-remote-mbp: tem TD_ROLE mas não está no manifesto" "agents/gate-reviewer-remote-mbp: revisor remoto FORA do manifesto"
reset_hq; mkdir -p "$H/agents/gate-reviewer-remote-novo"; sed -e 's/remote-mini16"/remote-novo"/' -e '/TD_ROLE/d' "$H/agents/gate-reviewer-remote-mini16/agent.toml" > "$H/agents/gate-reviewer-remote-novo/agent.toml"
expect_wiring_fail "template de revisor remoto NOVO (copiado de um velho: sem TD_ROLE e fora do manifesto) não passa calado" "agents/gate-reviewer-remote-novo: revisor remoto FORA do manifesto"
# ga-nx5cqvk.6: o Mayor (gastown.mayor, agente do pack builtin: sem pasta em agents/) ganha TD_ROLE=mayor por PATCH do city.toml. Antes ele recebia os 97.897 chars inteiros (≈ 42 mil a mais que os 55.692
# de agora, relidos a cada turno). Cada caso muta UMA lei do estado real; pyedit falha alto se o texto não está lá.
reset_hq; pyedit "$H/city.toml" 'env = { TD_ROLE = "mayor" }' ''
expect_wiring_fail "REGRESSÃO que a ga-nx5cqvk.6 consertou: o Mayor perde o TD_ROLE e volta a receber a doutrina inteira" "gastown.mayor: TD_ROLE=None, esperado 'mayor'"
reset_hq; pyedit "$H/city.toml" 'env = { TD_ROLE = "mayor" }' 'env = { TD_ROLE = "dog" }'
expect_wiring_fail "o Mayor com o papel errado (dog): receberia a doutrina de construtor" "gastown.mayor: TD_ROLE='dog', esperado 'mayor'"
reset_hq; man_set mayor td_role_only_agents '["gastown.maior"]'
expect_wiring_fail "typo no nome do agente do Mayor no manifesto: sem pasta e sem patch com esse nome NÃO vira 'sem TD_ROLE por acaso'" "gastown.maior: td_role_only_agents lista o agente, mas agents/gastown.maior/agent.toml não abre"
reset_hq; man_set mayor td_role_only_agents '[]'
expect_wiring_fail "Mayor fora do manifesto mas com TD_ROLE no city.toml: a doutrina mudaria em silêncio" "city.toml declara TD_ROLE em"
reset_hq; man_set reviewer td_role_only_agents '["gate-reviewer-remote","gate-reviewer-remote-mini16","gate-reviewer-remote-mbp","gate-reviewer-remote-fantasma"]'
expect_wiring_fail "o manifesto lista um remoto cujo agent.toml não existe (3º estado: erro dito, não 'sem TD_ROLE por acaso')" "gate-reviewer-remote-fantasma: td_role_only_agents lista o agente, mas agents/gate-reviewer-remote-fantasma/agent.toml não abre"
reset_hq; rm -rf "$H/agents"
expect_wiring_fail "agents/ ausente (HQ errado, cópia incompleta): o pino do glob não dá 'nenhum revisor remoto fora do manifesto' por falta de onde olhar" "não é um diretório"
reset_hq; o="$(wiring_check "$H" "$H/man.json" 2>&1)"
if [ -z "$o" ] || ! echo "$o" | grep -q -F "gate-reviewer-remote"; then ok "controle positivo da regra do remoto: estado real passa e nenhum dos 3 remotos é citado"; else bad "estado real da fiação cita um revisor remoto"; echo "$o" | sed 's/^/      /' | head -5; fi

# C2. os overlays TÊM que estar versionados: .gitignore ignora `.claude/` — um overlay novo fica de fora do commit em silêncio e o
#     deploy leva o city.toml apontando pra um diretório que não existe (achado na hora de commitar; use `git add -f`).
if git -C "$HQ" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  miss=""
  for f in "$SELF_DIR"/claude-overlays/pool-*/.claude/settings.json; do
    git -C "$HQ" ls-files --error-unmatch "$f" >/dev/null 2>&1 || miss="$miss ${f#$SELF_DIR/claude-overlays/}"
  done
  n_ov=$(ls -d "$SELF_DIR"/claude-overlays/pool-*/ 2>/dev/null | wc -l | tr -d ' ')
  if [ -z "$miss" ] && [ "$n_ov" -ge 4 ]; then ok "os $n_ov overlays por papel estão VERSIONADOS no git (não ficaram de fora pelo .gitignore de .claude/)"; else bad "overlay(s) NÃO versionado(s) [${miss:-nenhum listado}] (n_ov=$n_ov) — .gitignore:.claude/ os ignora; rode: git add -f <arquivo>"; fi
else
  echo "  ~ SKIP: não é um checkout git — não dá pra provar que os overlays estão versionados"
fi

echo "== D. motor real: gc prime --strict (binário vivo) em cidade descartável"
if ! command -v "$GC" >/dev/null 2>&1; then
  bad "gc não encontrado ('$GC') — esta metade não pode passar em silêncio; defina PP_GC"
else
  PP_HQ="$HQ" PP_BUILD_PY="$BUILD" PP_GC="$GC" PP_WORK="$W/city" python3 - <<'EOF' && ok "render real == referência do motor para todos os papéis + núcleo em todos + sem vazamento" || bad "render real diverge (ver acima)"
import importlib.util, os, subprocess, sys
from pathlib import Path
hq = Path(os.environ["PP_HQ"]); gc = os.environ["PP_GC"]; work = Path(os.environ["PP_WORK"])
spec = importlib.util.spec_from_file_location("ppb", os.environ["PP_BUILD_PY"]); ppb = importlib.util.module_from_spec(spec); spec.loader.exec_module(ppb)
m = ppb.load_manifest(); blocks = ppb.parse_fragment(ppb.FRAGMENT.read_text(encoding="utf-8"))
roles = [r["td_role"] for r in m["roles"].values()]
CITY = '[workspace]\nprovider = "claude"\nglobal_fragments = ["town-deltas"]\n\n[providers]\n[providers.claude]\nbase = "builtin:claude"\n\n[imports]\n[imports.town-deltas]\nsource = "packs/town-deltas"\n'
cases = [("p-unset", None)] + [("p-" + r, r) for r in roles]

def make_city(root, *, real_packs, fragment_text=None, with_env):
    """cidade descartável. real_packs=True: importa o pack DO REPO (guardas de verdade). Senão: pack mínimo cujo fragment é
    `fragment_text` (texto puro, sem guardas) — a REFERÊNCIA que o mesmo motor renderiza."""
    (root / ".gc").mkdir(parents=True); (root / "gchome").mkdir()
    (root / "pack.toml").write_text('[pack]\nname = "scratch"\nschema = 2\n'); (root / "city.toml").write_text(CITY)
    if real_packs:
        os.symlink(hq / "packs", root / "packs")
    else:
        td = root / "packs" / "town-deltas" / "template-fragments"; td.mkdir(parents=True)
        (root / "packs" / "town-deltas" / "pack.toml").write_text('[pack]\nname = "town-deltas"\nschema = 2\n')
        (td / "town-deltas.template.md").write_text(fragment_text)
    for name, role in cases:
        d = root / "agents" / name; d.mkdir(parents=True)
        env = f'env = {{ TD_ROLE = "{role}" }}\n' if (role and with_env) else ""
        (d / "agent.toml").write_text('max_active_sessions = 1\nmin_active_sessions = 0\nscope = "city"\n' + env)
        (d / "prompt.template.md").write_text(f"# {name}\nBASE-BODY\n")

clean = {k: v for k, v in os.environ.items() if not k.startswith("GC_")}
def render(root, name):
    env = dict(clean); env["GC_HOME"] = str(root / "gchome")
    for attempt in (1, 2):                      # 1 retry: o gc pode estar sob carga (Dolt quente); erro persistente reprova
        r = subprocess.run([gc, "--city", str(root), "prime", "--strict", name], cwd=root, env=env, capture_output=True, text=True, timeout=120)
        if r.returncode == 0: return r.stdout
    raise SystemExit(f"      ✗ gc prime --strict {name} ({root.name}) falhou rc={r.returncode}: {r.stderr.strip()[:300]}")

make_city(work / "real", real_packs=True, with_env=True)
errs = []
# O needle do pytest é o comando --repo wa da seção mbp-offload-tests: o mbp-run.sh em si também aparece na seção do hq (ga-075h15), que o dog recebe.
MBP_NEEDLE = '"$GC_CITY_PATH/scripts/mbp-run.sh" --repo wa -- tests/test_x.py'
HQ_NEEDLE = '--repo hq --dir <seu-worktree>/.gascity-gastown-hq -- scripts/X.selftest.sh'
for name, role in cases:
    out = render(work / "real", name)
    # REFERÊNCIA: o MESMO motor renderizando o fragment já sem guardas e sem as seções escondidas deste papel (sem env)
    ref_root = work / ("ref-" + name); make_city(ref_root, real_packs=False, fragment_text=ppb.role_text(blocks, m, role), with_env=False)
    ref = render(ref_root, name)
    if out != ref: errs.append(f"{name}: render com guardas (TD_ROLE={role}) != referência do motor sem guardas ({len(out)} vs {len(ref)} chars)"); continue
    if not out.startswith(f"# {name}\nBASE-BODY\n"): errs.append(f"{name}: corpo do agente mudou")
    for key, needle in m["doctrine"]["core_sentinels"].items():
        if needle not in out: errs.append(f"{name}: NÚCLEO '{key}' ausente do prompt renderizado")
    # ga-yvs19w: pino INDEPENDENTE do manifesto (o laço abaixo deriva "deveria estar" dele; se alguém tirar a seção dos dois, nada reclamaria).
    # Worker novo LISTA a regra do mbp-run.sh; Mayor/crews (sem TD_ROLE), dog e revisor não a recebem.
    want_mbp = role in ("wa-worker", "ps-worker")
    if (MBP_NEEDLE in out) != want_mbp: errs.append(f"{name}: regra do mbp-run.sh {'AUSENTE (todo worker de pool deve listá-la)' if want_mbp else 'VAZOU (só wa-worker/ps-worker a recebem)'}")
    # ga-075h15: o parágrafo do hq no nó é dos 3 construtores de pool; Mayor/crews (sem TD_ROLE) e revisor (recebe no texto da tarefa) não o recebem.
    want_hq = role in ("dog", "wa-worker", "ps-worker")
    if (HQ_NEEDLE in out) != want_hq: errs.append(f"{name}: parágrafo do hq no nó {'AUSENTE (dog/wa-worker/ps-worker devem listá-lo)' if want_hq else 'VAZOU (só dog/wa-worker/ps-worker o recebem)'}")
    # ga-nx5cqvk.6: pinos INDEPENDENTES do manifesto para o Mayor (se alguém tirar a seção do manifesto E do fragment, o laço abaixo não reclamaria). Texto de worker/witness
    # NÃO chega ao Mayor; quem não tem TD_ROLE (crews, witness, deacon) continua com tudo; a regra de enxugar e as seções que o Mayor usa chegam SÓ a ele / a ele também.
    for key, needle, who in (("witness-startup", "**WITNESS: o Startup Protocol Step 1/3", (None,)),
                              ("engine-window-patch", "**Bead pede rebuild+swap do engine gascity? ESCREVA o patch", (None, "dog", "wa-worker", "ps-worker")),
                              ("mayor-contexto-enxuto", "### Contexto enxuto do Mayor", ("mayor",)),
                              ("next-action-mayor-waiting", "**Vai PARAR esperando decisão de outro agente (Mayor, tipicamente)?", (None, "dog", "mayor", "wa-worker", "ps-worker"))):
        if (needle in out) != (role in who): errs.append(f"{name}: pino do Mayor '{key}' {'AUSENTE' if role in who else 'VAZOU'} (papéis que a recebem: {who})")
    for b in blocks:
        if b["cond"] is None: continue
        should = ppb.receives(m["doctrine"]["guarded"][b["id"]], role)
        if should != (b["lines"][0] in out): errs.append(f"{name}: seção '{b['id']}' {'deveria estar' if should else 'VAZOU (deveria estar escondida)'}")
    print(f"      {name:14s} {len(out):>7,} chars  == referência do motor")
for e in errs: print("      ✗", e)
sys.exit(1 if errs else 0)
EOF
fi

echo
echo "== resultado: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
