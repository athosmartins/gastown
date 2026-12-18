#!/usr/bin/env bash
# crew-rc-name-unique.selftest.sh — ga-ph3yfui: no two agents may be launched with the same Remote Control name.
#
# WHY. Measured 17/12 15:00-15:10 by the Mayor (bead ga-ph3yfui): batista-ma and batista-wa were both on provider
# claude-rc-batista, so both were launched with `--remote-control Batista`. Three fresh batista-ma sessions ended
# "dead-runtime" in under a minute while batista-wa (same flag) stayed up; with the pane respawned by hand as
# `--remote-control 'Batista MA'` the same agent stayed up. That A/B points at the Remote Control name as the cause (what
# the Claude CLI does with a duplicate is not visible from here), and a spare name costs one provider block, so two
# sessions that can be alive together must never share one.
# Nothing checked it: the crew selftests walk fixed lists of crews (batista-ma was in neither when it was added), and
# peter-rc-provider.selftest.sh checks WHICH agents sit on a claude-rc* provider, not that they sit on different ones.
#
# WHAT. A static check on the committed text (the convention of peter-rc-provider.selftest.sh: `gc config show` needs
# local state that a clean checkout does not have). Every agent that reaches a provider -- agents/*/agent.toml and the
# [[patches.agent]] / [[rigs.patches]] blocks of city.toml -- is resolved to its provider's --remote-control name,
# following `base` when it names another provider. Every source is keyed on ONE identity, 'rig/name' (bare 'name' for a city
# agent): an agent.toml with `scope = "rig"` runs once per [[rigs]] entry, so a [[patches.agent]] dir/name or [[rigs.patches]]
# replaces exactly the instance it moves (ga-84hqsxn). Reported:
#   1. two agents with the same fixed name (case and spacing ignored), whether or not they share one provider;
#   2. two providers that declare the same fixed name (a copied block whose name was not changed);
#   3. an agent (or the workspace default) on a provider that city.toml does not define and that is not one of gc's builtin
#      presets (BUILTIN_PROVIDERS): a typo or a block never written, not "a builtin";
#   4. a workspace default provider with a fixed name (every agent without a provider line would share it);
#   5. a file that cannot be read or parsed, a section of the wrong shape, a provider whose args cannot be read, a `base`
#      that names nothing or forms a cycle, an agent.toml whose dir/scope has the wrong type or value, a [[rigs]] entry
#      without a name, or fewer than two named agents (a comparison over nothing would pass vacuously).
# A bare `--remote-control` with no name is not a collision: the Claude app generates a different name per launch.
# Part A runs the detector on small fixture trees (each failure above must be reported, distinct names must stay quiet),
# so a detector that stopped detecting turns this red. Part B runs it on the real city.toml and agents/.
# Env: RC_UNIQUE_CITY_TOML, RC_UNIQUE_AGENTS_DIR (the real tree by default).
# Exit: 0 ok, 1 a check failed, 2 an input is missing, 97 python3 without tomllib (environment, not a verdict). bash 3.2 safe.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_TOML="${RC_UNIQUE_CITY_TOML:-$SELF_DIR/../../../city.toml}"
AGENTS_DIR="${RC_UNIQUE_AGENTS_DIR:-$SELF_DIR/../../../agents}"

# vazio → n/a (a path is always set); falhou/ilegível → FATAL exit 2: a missing input is never read as "no collision"
[ -f "$CITY_TOML" ] || { echo "FATAL: city.toml not found at $CITY_TOML" >&2; exit 2; }
[ -d "$AGENTS_DIR" ] || { echo "FATAL: agents dir not found at $AGENTS_DIR" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "ENV: python3 missing, so no verdict" >&2; exit 97; }

exec python3 -I -B - "$CITY_TOML" "$AGENTS_DIR" <<'PY'
import glob
import os
import shutil
import sys
import tempfile

try:
    import tomllib
except ImportError:
    print("ENV: this python3 has no tomllib (3.11+): city.toml cannot be read here, so there is no verdict")
    sys.exit(97)

RC_FLAG = "--remote-control"
# The built-in agent presets listed in the gt repo's README.md ("Built-in agent presets"): the only provider names city.toml may use
# without defining them. Any other name that no [providers.<name>] defines is reported (ga-84hqsxn), so a preset gc adds later turns
# this check red with a plain message (add it here) -- never silent, which is the safe side for a detector.
BUILTIN_PROVIDERS = frozenset(["claude", "gemini", "codex", "cursor", "auggie", "amp", "opencode", "copilot", "pi", "omp"])
PASS = 0
FAIL = 0


def report(ok, text):
    global PASS, FAIL
    if ok:
        PASS += 1
        print("  ok   " + text)
    else:
        FAIL += 1
        print("  FAIL " + text)


def norm(name):
    return " ".join(name.split()).casefold()


def load_toml(path):
    # vazio → a file with no keys parses to {} (nothing declared); falhou/ilegível → OSError or TOMLDecodeError goes up to the caller, which reports it: never read as "no Remote Control"
    with open(path, "rb") as f:
        return tomllib.load(f)


def as_table(value, where, problems):
    # vazio → n/a (callers pass {} for an absent key); falhou/ilegível → anything but a table is reported and read as {}, so the rest still runs on what is readable
    if isinstance(value, dict):
        return value
    problems.append("city.toml: %s is not a table" % where)
    return {}


def as_list(value, where, problems):
    # vazio → n/a (callers pass [] for an absent key); falhou/ilegível → anything but an array is reported and read as [], so the rest still runs on what is readable
    if isinstance(value, list):
        return value
    problems.append("city.toml: %s is not an array" % where)
    return []


def as_name(value, where, problems):
    # vazio → None: no provider of its own (an empty string counts the same); falhou/ilegível → a non-string is reported and read as none
    if value is None or value == "":
        return None
    if isinstance(value, str):
        return value
    problems.append("%s: provider is not a string" % where)
    return None


def identity(rig_dir, name):
    """The one identity every source is keyed on: 'rig/name' for an agent that lives in a rig, the bare name for a city agent.
    agents/*/agent.toml, [[patches.agent]] and [[rigs.patches]] all go through here, so a patch lands on the entry it overrides."""
    return "%s/%s" % (rig_dir, name) if rig_dir else name


def rc_name_of(args):
    """None = no Remote Control; "" = the flag without a name (the app picks one per launch); else the fixed name. The last flag wins."""
    found = None
    for i, a in enumerate(args):
        if a == RC_FLAG:
            nxt = args[i + 1] if i + 1 < len(args) else ""
            found = "" if (nxt == "" or nxt.startswith("-")) else nxt
        elif a.startswith(RC_FLAG + "="):
            found = a[len(RC_FLAG) + 1:]
    return found


def own_args(name, pdef):
    if not isinstance(pdef, dict):
        raise ValueError("provider %s is not a table" % name)
    # vazio → no args_append: the provider adds no flags; falhou/ilegível → anything but a list of strings raises (reported), never "no flags"
    args = pdef.get("args_append", [])
    if not (isinstance(args, list) and all(isinstance(a, str) for a in args)):
        raise ValueError("provider %s: args_append is not a list of strings" % name)
    return args


def effective_args(name, providers, trail=()):
    if name in trail:
        raise ValueError("provider base cycle: " + " -> ".join(trail + (name,)))
    own = own_args(name, providers[name])
    # vazio → no base, or a builtin:* one: nothing to inherit; falhou/ilegível → a base that is not a string, or that names neither builtin:* nor a provider of city.toml, raises (reported)
    base = providers[name].get("base", "")
    if not isinstance(base, str):
        raise ValueError("provider %s: base is not a string" % name)
    if base in providers:
        return effective_args(base, providers, trail + (name,)) + own
    if base and not base.startswith("builtin:"):
        raise ValueError("provider %s: base '%s' is neither builtin:* nor a provider defined in city.toml" % (name, base))
    return list(own)


def analyze(city_path, agents_dir):
    """-> (problems, stats). Reads city_path and agents_dir, changes nothing."""
    problems = []
    try:
        city = load_toml(city_path)
    except (OSError, tomllib.TOMLDecodeError) as e:
        return ["cannot read city.toml: %s" % e], {"named": 0, "unnamed": 0}
    # vazio → no [providers] table: nothing defines a name, and every claude-rc* reference below is reported as undefined; falhou/ilegível → reported by as_table
    providers = as_table(city.get("providers", {}), "[providers]", problems)

    uses = {}  # agent identity (see identity()) -> provider name; agents/*/agent.toml first, then the city.toml patches (the more specific word) override

    def claim(ident, prov, where):
        name = as_name(prov, where, problems)
        if name is not None:  # None = no provider of its own: it runs on the workspace default, checked below
            uses[ident] = name

    # vazio → no [[rigs]]: a rig-scoped agent then has no instance at all; falhou/ilegível → a wrong shape is reported by as_table / as_list, and a rig without a usable name is reported below (its instances cannot be named)
    rigs = [as_table(r, "a [[rigs]] entry", problems) for r in as_list(city.get("rigs", []), "[[rigs]]", problems)]
    rig_names = []
    for rig in rigs:
        if isinstance(rig.get("name"), str) and rig["name"]:
            rig_names.append(rig["name"])
        else:
            problems.append("city.toml: a [[rigs]] entry has no name, so its agents cannot be told apart")

    if not os.path.isdir(agents_dir):
        problems.append("agents dir not found: %s" % agents_dir)
    # vazio → no agent.toml at all: nothing to compare, and the fewer-than-two check below refuses to pass on it; falhou/ilegível → glob yields [] on an unreadable dir, the same refusal
    for path in sorted(glob.glob(os.path.join(glob.escape(agents_dir), "*", "agent.toml"))):
        agent = os.path.basename(os.path.dirname(path))
        where = "agents/%s/agent.toml" % agent
        try:
            doc = load_toml(path)
        except (OSError, tomllib.TOMLDecodeError) as e:
            problems.append("cannot read %s: %s" % (where, e))
            continue
        # vazio → no dir/scope line: a city agent, identity = the bare dir name; falhou/ilegível → a dir that is not a string, or a scope that is neither "city" nor "rig", is reported and the agent is read as a city agent (it is still compared)
        rig_dir = doc.get("dir")
        if rig_dir is not None and not isinstance(rig_dir, str):
            problems.append("%s: dir is not a string" % where)
            rig_dir = None
        scope = doc.get("scope")
        if scope is not None and scope not in ("city", "rig"):
            problems.append("%s: scope is neither \"city\" nor \"rig\"" % where)
            scope = None
        # a rig-scoped agent without a dir of its own runs once per rig, as 'rig/name': the same identity a [[patches.agent]] dir/name
        # or a [[rigs.patches]] names, so a patch replaces the instance it moves instead of leaving a stale bare entry (ga-84hqsxn)
        if scope == "rig" and not rig_dir:
            idents = [identity(r, agent) for r in rig_names]
        else:
            idents = [identity(rig_dir, agent)]
        # vazio → no provider line: the agent runs on the workspace default; falhou/ilegível → a non-string provider is reported by claim()
        for ident in idents:
            claim(ident, doc.get("provider"), where)

    # vazio → no [patches] or no agent patches: every agent keeps its own file's provider; falhou/ilegível → a wrong shape is reported by as_table / as_list
    patches = as_table(city.get("patches", {}), "[patches]", problems)
    for p in as_list(patches.get("agent", []), "[[patches.agent]]", problems):
        p = as_table(p, "a [[patches.agent]] entry", problems)
        # vazio → no dir/name given: identity "?" without a dir prefix; falhou/ilegível → n/a (dict.get does not raise)
        ident = identity(str(p.get("dir")) if p.get("dir") else "", str(p.get("name", "?")))
        claim(ident, p.get("provider"), "city.toml [[patches.agent]] %s" % ident)

    # vazio → no rigs, or rigs without patches: nothing to add; falhou/ilegível → a wrong shape is reported by as_table / as_list
    for rig in rigs:
        for p in as_list(rig.get("patches", []), "[[rigs.patches]]", problems):
            p = as_table(p, "a [[rigs.patches]] entry", problems)
            # vazio → no rig name/agent given: "?" in the identity; falhou/ilegível → n/a (dict.get does not raise)
            ident = identity(str(rig.get("name", "?")), str(p.get("agent", "?")))
            claim(ident, p.get("provider"), "city.toml [[rigs.patches]] %s" % ident)

    named = {}  # normalized fixed name -> [(agent, provider, name as written)]
    unnamed = 0
    for ident, prov in sorted(uses.items()):
        if prov not in providers:
            # a name no [providers.<name>] defines is fine only when it is one of gc's builtin presets (codex, gemini...: no Remote Control flag of ours);
            # a typo ('claude_rc-x') or a block that was never written used to fall through here as "a builtin" and was never checked (ga-84hqsxn)
            if prov not in BUILTIN_PROVIDERS:
                problems.append("agent %s uses provider %s, which city.toml does not define and gc does not ship as a builtin" % (ident, prov))
            continue
        try:
            nm = rc_name_of(effective_args(prov, providers))
        except ValueError as e:
            problems.append(str(e))  # names its provider; identical lines (one bad provider reached through two agents) collapse at the end
            continue
        if nm is None:
            continue
        if not nm.strip():
            unnamed += 1
            continue
        named.setdefault(norm(nm), []).append((ident, prov, nm))
    for key in sorted(named):
        group = named[key]
        if len(group) > 1:
            who = sorted(g[0] for g in group)
            problems.append("agents %s and %s share the Remote Control name '%s' (provider %s)" % (
                ", ".join(who[:-1]), who[-1], group[0][2], ", ".join(sorted({g[1] for g in group}))))

    declared = {}  # a provider's OWN fixed name (not inherited) -> [(provider, name as written)]
    for pname, pdef in sorted(providers.items()):
        try:
            nm = rc_name_of(own_args(pname, pdef))
        except ValueError as e:
            problems.append(str(e))
            continue
        if nm and nm.strip():
            declared.setdefault(norm(nm), []).append((pname, nm))
    for key in sorted(declared):
        if len(declared[key]) > 1:
            names = sorted(d[0] for d in declared[key])
            problems.append("providers %s and %s declare the same Remote Control name '%s'" % (
                ", ".join(names[:-1]), names[-1], declared[key][0][1]))

    # vazio → no [workspace] or no provider there: nothing is inherited; falhou/ilegível → reported by as_table / as_name; a name that is neither defined nor a builtin preset is reported like an agent's (same class, ga-84hqsxn)
    ws = as_name(as_table(city.get("workspace", {}), "[workspace]", problems).get("provider"), "city.toml [workspace]", problems)
    if ws is not None and ws not in providers and ws not in BUILTIN_PROVIDERS:
        problems.append("the workspace default provider %s is not defined in city.toml and gc does not ship it as a builtin" % ws)
    if ws is not None and ws in providers:
        try:
            ws_name = rc_name_of(effective_args(ws, providers))
        except ValueError as e:
            problems.append("workspace default provider %s: %s" % (ws, e))
            ws_name = None
        if ws_name and ws_name.strip():
            problems.append("the workspace default provider %s carries the fixed Remote Control name '%s': every agent without a provider line of its own would share it" % (ws, ws_name))

    total = sum(len(v) for v in named.values())
    if total < 2:
        problems.append("only %d agent(s) with a fixed Remote Control name were found: a comparison over fewer than two would pass vacuously (did city.toml or agents/ change shape?)" % total)
    return list(dict.fromkeys(problems)), {"named": total, "unnamed": unnamed}


def rc(name):
    return ["--remote-control", name, "--model", "opus"]


def prov(name, args, base="builtin:claude"):
    return '[providers.%s]\nbase = "%s"\nargs_append = [%s]\n' % (name, base, ", ".join('"%s"' % a for a in args))


def city_text(provs, workspace="plain", extra=""):
    head = '[workspace]\nprovider = "%s"\n[providers]\n[providers.plain]\nbase = "builtin:claude"\n' % workspace
    return head + "".join(provs) + extra


def on(provider):
    return 'provider = "%s"\n' % provider


def check(label, city_toml, agents, expect):
    """Write a fixture tree, run the detector on it and report whether it said what it must (expect None = nothing at all)."""
    tmp = tempfile.mkdtemp(prefix="rc-unique-")
    try:
        with open(os.path.join(tmp, "city.toml"), "w") as f:
            f.write(city_toml)
        for name, body in agents.items():
            os.makedirs(os.path.join(tmp, "agents", name))
            with open(os.path.join(tmp, "agents", name, "agent.toml"), "w") as f:
                f.write(body)
        problems, _ = analyze(os.path.join(tmp, "city.toml"), os.path.join(tmp, "agents"))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    joined = "\n".join(problems)
    if expect is None:
        report(not problems, label + ("" if not problems else " -- got: " + joined))
    else:
        missing = [s for s in expect if s not in joined]
        report(not missing, label + ("" if not missing else " -- missing %r in: %s" % (missing, joined or "<no problems>")))


def run_controls():
    cases = [
        ("distinct fixed names stay quiet",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b")}, "plain", None),
        ("two agents on ONE provider are reported (the ga-ph3yfui shape)",
         [prov("a", rc("Alpha"))], {"x": on("a"), "y": on("a")}, "plain",
         ["agents x and y share the Remote Control name 'Alpha' (provider a)"]),
        ("two providers with one name that differs only in case and spacing are reported",
         [prov("a", rc("Batista MA")), prov("b", rc(" batista  ma"))], {"x": on("a"), "y": on("b")}, "plain",
         ["agents x and y share the Remote Control name"]),
        ("a bare --remote-control on several agents is not a collision",
         [prov("a", ["--remote-control", "--model", "opus"]), prov("b", ["--remote-control", "--model", "sonnet"]), prov("e", ["--remote-control"]),
          prov("c", rc("Gamma")), prov("d", rc("Delta"))],
         {"x": on("a"), "y": on("b"), "v": on("e"), "z": on("c"), "w": on("d")}, "plain", None),
        ("the --remote-control=NAME spelling counts as a name too",
         [prov("a", ["--remote-control=Alpha", "--model", "opus"]), prov("b", rc("Alpha"))], {"x": on("a"), "y": on("b")}, "plain",
         ["agents x and y share the Remote Control name 'Alpha'"]),
        ("an agent on an undefined claude-rc* provider is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b"), "z": on("claude-rc-ghost")}, "plain",
         ["agent z uses provider claude-rc-ghost, which city.toml does not define"]),
        ("an agent.toml that cannot be parsed is reported, not skipped",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b"), "z": "provider = \n"}, "plain",
         ["cannot read agents/z/agent.toml"]),
        ("an agent whose provider is not a string is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b"), "z": "provider = 7\n"}, "plain",
         ["agents/z/agent.toml: provider is not a string"]),
        ("a provider that only inherits another's name through base is reported",
         [prov("a", rc("Alpha")), prov("b", [], base="a")], {"x": on("a"), "y": on("b")}, "plain",
         ["agents x and y share the Remote Control name 'Alpha'"]),
        ("a provider whose base names nothing that exists is reported, not read as no inheritance",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"), base="claude-rc-ghost")], {"x": on("a"), "y": on("b")}, "plain",
         ["provider b: base 'claude-rc-ghost' is neither builtin:* nor a provider defined in city.toml"]),
        ("a provider whose args_append cannot be read is reported, not read as no flags",
         ['[providers.a]\nbase = "builtin:claude"\nargs_append = "oops"\n', prov("b", rc("Beta")), prov("c", rc("Gamma"))],
         {"x": on("a"), "y": on("b"), "z": on("c")}, "plain",
         ["provider a: args_append is not a list of strings"]),
        ("a [[patches.agent]] that moves an agent onto another's provider is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta")), prov("c", rc("Gamma"))], {"x": on("a"), "y": on("b"), "z": on("c")}, "plain",
         ["agents x and y share the Remote Control name 'Alpha' (provider a)"],
         '[[patches.agent]]\nname = "y"\nprovider = "a"\n'),
        ("a [[rigs.patches]] that puts a rig agent on a taken provider is reported",
         [prov("a", rc("Alpha")), prov("c", rc("Gamma"))], {"x": on("a"), "z": on("c")}, "plain",
         ["agents r1/w and x share the Remote Control name 'Alpha' (provider a)"],
         '[[rigs]]\nname = "r1"\n[[rigs.patches]]\nagent = "w"\nprovider = "a"\n'),
        ("a workspace default with a fixed name is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta")), prov("c", rc("Gamma"))], {"x": on("b"), "y": on("c")}, "a",
         ["the workspace default provider a carries the fixed Remote Control name 'Alpha'"]),
        ("a base cycle is reported and does not hang",
         [prov("a", rc("Alpha"), base="b"), prov("b", rc("Beta"), base="a")], {"x": on("a"), "y": on("b")}, "plain",
         ["provider base cycle"]),
        ("two providers that declare one name are reported even when no agent pair collides",
         [prov("a", rc("Alpha")), prov("b", rc("Alpha")), prov("c", rc("Gamma"))], {"x": on("a"), "y": on("c")}, "plain",
         ["providers a and b declare the same Remote Control name 'Alpha'"]),
        ("fewer than two named agents refuses to pass vacuously",
         [prov("a", rc("Alpha"))], {"x": on("a")}, "plain",
         ["would pass vacuously"]),
        # ga-84hqsxn: one identity for every source
        ("a rig-scoped agent moved to another provider by a [[patches.agent]] dir/name leaves no stale bare entry behind",
         [prov("a", rc("Alpha")), prov("b", rc("Beta")), prov("c", rc("Gamma"))],
         {"x": 'scope = "rig"\n' + on("a"), "y": on("a"), "z": on("b")}, "plain", None,
         '[[rigs]]\nname = "r1"\n[[patches.agent]]\ndir = "r1"\nname = "x"\nprovider = "c"\n'),
        ("the rig that patch does not touch keeps the old provider and is still reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta")), prov("c", rc("Gamma"))],
         {"x": 'scope = "rig"\n' + on("a"), "y": on("a"), "z": on("b")}, "plain",
         ["agents r2/x and y share the Remote Control name 'Alpha' (provider a)"],
         '[[rigs]]\nname = "r1"\n[[rigs]]\nname = "r2"\n[[patches.agent]]\ndir = "r1"\nname = "x"\nprovider = "c"\n'),
        ("one rig-scoped agent on a fixed name collides with itself across two rigs",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": 'scope = "rig"\n' + on("a"), "z": on("b")}, "plain",
         ["agents r1/x and r2/x share the Remote Control name 'Alpha' (provider a)"],
         '[[rigs]]\nname = "r1"\n[[rigs]]\nname = "r2"\n'),
        ("an agent.toml with its own dir is keyed 'dir/name', so a patch on that dir/name replaces it",
         [prov("a", rc("Alpha")), prov("b", rc("Beta")), prov("c", rc("Gamma"))],
         {"x": 'dir = "r1"\n' + on("a"), "y": on("a"), "z": on("b")}, "plain", None,
         '[[patches.agent]]\ndir = "r1"\nname = "x"\nprovider = "c"\n'),
        ("a scope that is neither city nor rig is reported, not read as city silently",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": 'scope = "galaxy"\n' + on("a"), "y": on("b")}, "plain",
         ["agents/x/agent.toml: scope is neither \"city\" nor \"rig\""]),
        ("a dir that is not a string is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": "dir = 7\n" + on("a"), "y": on("b")}, "plain",
         ["agents/x/agent.toml: dir is not a string"]),
        ("a [[rigs]] entry without a name is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b")}, "plain",
         ["a [[rigs]] entry has no name"],
         '[[rigs]]\nprefix = "r"\n'),
        # ga-84hqsxn: a provider nobody defines and gc does not ship is a typo or a missing block, never "a builtin"
        ("an agent on a provider that is neither defined nor a builtin (a typo) is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b"), "z": on("claude_rc-typo")}, "plain",
         ["agent z uses provider claude_rc-typo, which city.toml does not define and gc does not ship as a builtin"]),
        ("an agent on a builtin provider that city.toml does not define stays quiet",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b"), "z": on("codex")}, "plain", None),
        ("a workspace default that is neither defined nor a builtin is reported",
         [prov("a", rc("Alpha")), prov("b", rc("Beta"))], {"x": on("a"), "y": on("b")}, "claud",
         ["the workspace default provider claud is not defined in city.toml and gc does not ship it as a builtin"]),
    ]
    for case in cases:
        label, provs, agents, workspace, expect = case[:5]
        extra = case[5] if len(case) > 5 else ""  # city.toml text after the providers: patches, rigs
        check(label, city_text(provs, workspace, extra), agents, expect)

    # whole-file fixtures: a city.toml that cannot be parsed, and sections whose SHAPE is wrong (a table or array where the other kind belongs)
    ab = prov("a", rc("Alpha")) + prov("b", rc("Beta"))
    two = {"x": on("a"), "y": on("b")}
    plain_ws = '[workspace]\nprovider = "plain"\n'
    check("a city.toml that cannot be parsed is reported", "this is = = not toml\n", two, ["cannot read city.toml"])
    check("a [providers] that is not a table is reported", 'providers = "oops"\n' + plain_ws, two, ["city.toml: [providers] is not a table"])
    check("a [[patches.agent]] that is not an array is reported",
          '[patches]\nagent = "oops"\n' + plain_ws + "[providers]\n" + ab, two, ["city.toml: [[patches.agent]] is not an array"])
    check("a [workspace] that is not a table is reported", 'workspace = "oops"\n[providers]\n' + ab, two, ["city.toml: [workspace] is not a table"])


def main():
    city_path, agents_dir = sys.argv[1], sys.argv[2]
    print("A. controls: the detector reports each failure and stays quiet on distinct names")
    run_controls()
    print("B. real tree")
    problems, stats = analyze(city_path, agents_dir)
    if not problems:
        report(True, "%d agents have a fixed Remote Control name and all are different (%d more use a bare --remote-control)" % (stats["named"], stats["unnamed"]))
    for p in problems:
        report(False, p)
    print("== %d passed, %d failed ==" % (PASS, FAIL))
    sys.exit(1 if FAIL else 0)


main()
PY
