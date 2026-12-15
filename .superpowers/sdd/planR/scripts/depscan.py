#!/usr/bin/env python3 -I
"""Plan R ledger tooling (Task 0b): the inventory's (d) type-dependency scan, re-runnable.

  python3 -I .superpowers/sdd/planR/scripts/depscan.py [--graph B|A|L] [--root <repo>] [--list] [--simulate <file>]

Method (inv (d), with the rev 3 corrections):
  * every .swift file under Sources/BrahmaCore is stripped of comments and string literals (the code inside a string
    interpolation is kept);
  * the declarations at brace depth 0 (struct, class, enum, actor, protocol, typealias) name the top-level types; each
    top-level block (a type or an extension) carries the type names it references;
  * a reference is an upper-case identifier that is not `.`-qualified (`Foo.Bar` and `.bar` skip the member) and that the
    referencing file does not shadow with a nested declaration of the same name;
  * types declared in BrahmaSafety are below every core target and are not counted;
  * an edge (from target, to target, type) is upward when the declaring target sits above the referencing one in the graph.

Targets come from the file's path (graph B or A mapping below). `--simulate <file>` reads lines `TypeName Target` and moves
those top-level declarations (each with the references its block carries) to the named target first: the rev 3 "simulated
per declaration" count. The compiler is the final judge: free functions, extension members and globals are not seen.
"""
import os
import re
import sys
from collections import defaultdict

ORDER = {
    "B": ["Foundation", "Model", "Git", "Domain", "AgentTools", "Engine"],
    "A": ["Foundation", "Model", "Store", "Git", "Domain", "AgentTools", "Engine"],
    # Plan R rev 4 (SVC, the light split): only Foundation and Model leave BrahmaCore; everything else stays in "Core".
    "L": ["Foundation", "Model", "Core"],
}

# Graph A's 18-file Store core (inv (c)); graph A's Git takes Merge/ and these 4 Store files.
STORE_CORE_A = {
    "Migrations+DB.swift", "Migrations+GateProof.swift", "Migrations+Measure.swift", "Migrations+PR.swift",
    "Migrations+PlanO.swift", "Migrations+PlanS.swift", "Migrations+Rebuild.swift", "Migrations.swift",
    "Store+Engine.swift", "Store+Maintenance.swift", "Store+Messaging.swift", "Store+Notices.swift",
    "Store+Secrets.swift", "Store+Sessions.swift", "Store+Transcripts.swift", "Store+Usage.swift",
    "Store+WorkspacePaths.swift", "Store.swift",
}
GIT_STORE_A = {"Store+MainGuard.swift", "Store+Merge.swift", "Store+MergeQueue.swift", "Store+MergeSettings.swift"}


def target_of(rel, graph):
    """rel: path under Sources/BrahmaCore. Returns the target name, or None for files outside every layer (Exports)."""
    if graph == "L":
        t = target_of(rel, "B")
        return t if t in (None, "Foundation", "Model") else "Core"
    parts = rel.split("/")
    top = parts[0]
    name = parts[-1]
    if len(parts) == 1:
        if name in ("Exports.swift", "Umbrella.swift"):
            return None
        if name.startswith("Orchestrator") and name != "OrchestratorLock.swift":
            return "Engine"
        return "Foundation"  # Paths.swift, TerminalText.swift, OrchestratorLock.swift / EngineLock.swift
    if top in ("Util", "Platform", "Foundation"):
        return "Foundation"
    if top == "Model":
        return "Model"
    if top == "MCP":
        return "AgentTools"
    if top in ("Dev", "Tick"):
        return "Engine"
    # Task 1b Group 4 moves these two to Dev/ (Engine); the rev 3 scan counted them there already.
    if rel in ("Merge/DevMergeScenario.swift", "Release/DevReleaseScenario.swift"):
        return "Engine"
    if top == "Turns" and name == "TurnLauncher.swift":
        return "Engine"
    if graph == "B":
        if top == "Git" or rel == "Refs/SafeGit.swift":
            return "Git"
        return "Domain"
    # graph A
    if top in ("Scheduler", "Engine", "Verify"):
        return "Engine"
    if top in ("Git", "Merge") or (top == "Store" and name in GIT_STORE_A):
        return "Git"
    if top == "Store" and name in STORE_CORE_A:
        return "Store"
    return "Domain"


# ---------------------------------------------------------------- stripping

def strip(src):
    """Comments and string literals become spaces (newlines kept); code inside `\\( … )` interpolation is kept."""
    out = []
    i, n = 0, len(src)
    # stack of contexts: ("code", paren_depth_for_interp) or ("str", hashes, multiline)
    stack = [["code", 0]]
    while i < n:
        ctx = stack[-1]
        c = src[i]
        if ctx[0] == "code":
            if src.startswith("//", i):
                j = src.find("\n", i)
                j = n if j < 0 else j
                out.append(" " * (j - i))
                i = j
                continue
            if src.startswith("/*", i):
                depth, j = 1, i + 2
                while j < n and depth:
                    if src.startswith("/*", j):
                        depth += 1; j += 2
                    elif src.startswith("*/", j):
                        depth -= 1; j += 2
                    else:
                        j += 1
                out.append("".join(ch if ch == "\n" else " " for ch in src[i:j]))
                i = j
                continue
            m = re.match(r'(#*)("""|")', src[i:i + 12]) if c in '"#' else None
            if m:
                hashes = len(m.group(1))
                multi = m.group(2) == '"""'
                out.append(" " * len(m.group(0)))
                i += len(m.group(0))
                stack.append(["str", hashes, multi])
                continue
            if c == "(" and len(stack) > 1:
                ctx[1] += 1
            elif c == ")" and len(stack) > 1:
                if ctx[1] == 0:
                    stack.pop()  # end of interpolation: back into the string
                    out.append(" ")
                    i += 1
                    continue
                ctx[1] -= 1
            out.append(c)
            i += 1
            continue
        # inside a string
        _, hashes, multi = ctx
        close = ('"""' if multi else '"') + "#" * hashes
        if src.startswith(close, i):
            out.append(" " * len(close))
            i += len(close)
            stack.pop()
            continue
        esc = "\\" + "#" * hashes
        if src.startswith(esc + "(", i):
            out.append(" " * (len(esc) + 1))
            i += len(esc) + 1
            stack.append(["code", 0])
            continue
        if src.startswith(esc, i) and i + len(esc) < n:
            seg = src[i:i + len(esc) + 1]
            out.append("".join(ch if ch == "\n" else " " for ch in seg))
            i += len(esc) + 1
            continue
        out.append("\n" if c == "\n" else " ")
        i += 1
    return "".join(out)


DECL = re.compile(r"\b(struct|class|enum|actor|protocol|typealias|extension)\s+([A-Za-z_][A-Za-z0-9_]*)")
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def blocks(code):
    """Top-level blocks: list of (kind, name, text). Code between blocks is one block named None."""
    res = []
    depth = 0
    i, n = 0, len(code)
    loose_start = 0
    while i < n:
        c = code[i]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
        elif depth == 0 and (c.isalpha() or c == "_") and (i == 0 or not (code[i - 1].isalnum() or code[i - 1] in "_.")):
            m = DECL.match(code, i)
            if m and not (m.group(1) == "class" and m.group(2) in ("func", "var", "let", "subscript")):
                kind, name = m.group(1), m.group(2)
                if i > loose_start:
                    res.append(("loose", None, code[loose_start:i]))
                # find the end: typealias ends at the line end; others at the matching close brace
                if kind == "typealias":
                    j = code.find("\n", i)
                    j = n if j < 0 else j
                else:
                    j = code.find("{", m.end())
                    if j < 0:
                        j = n
                    else:
                        d = 0
                        while j < n:
                            if code[j] == "{":
                                d += 1
                            elif code[j] == "}":
                                d -= 1
                                if d == 0:
                                    j += 1
                                    break
                            j += 1
                res.append((kind, name, code[i:j]))
                i = j
                loose_start = j
                continue
        i += 1
    if loose_start < n:
        res.append(("loose", None, code[loose_start:]))
    return res


def nested_names(code):
    """Names declared below depth 0 (nested types and typealiases) and generic parameters: they shadow top-level names."""
    names = set()
    depth = 0
    for m in re.finditer(r"[{}]|\b(?:struct|class|enum|actor|protocol|typealias|associatedtype)\s+([A-Za-z_][A-Za-z0-9_]*)", code):
        tok = m.group(0)
        if tok == "{":
            depth += 1
        elif tok == "}":
            depth -= 1
        elif depth > 0 and m.group(1):
            names.add(m.group(1))
    return names


def references(text):
    refs = set()
    for m in IDENT.finditer(text):
        word = m.group(0)
        if not word[0].isupper():
            continue
        k = m.start() - 1
        while k >= 0 and text[k] in " \t":
            k -= 1
        if k >= 0 and text[k] == ".":
            continue
        refs.add(word)
    return refs


def scan(root, graph, simulate):
    core = os.path.join(root, "Sources", "BrahmaCore")
    safety = os.path.join(root, "Sources", "BrahmaSafety")
    safety_types = set()
    for dp, _, fs in os.walk(safety):
        for f in fs:
            if f.endswith(".swift"):
                code = strip(open(os.path.join(dp, f), encoding="utf-8").read())
                for kind, name, _ in blocks(code):
                    if kind not in ("loose", "extension"):
                        safety_types.add(name)
    files = {}
    for dp, _, fs in os.walk(core):
        for f in fs:
            if f.endswith(".swift"):
                p = os.path.join(dp, f)
                files[os.path.relpath(p, core)] = strip(open(p, encoding="utf-8").read())
    decl_target = defaultdict(set)   # type -> targets declaring it
    decl_file = defaultdict(set)
    file_blocks = {}
    for rel, code in files.items():
        t = target_of(rel, graph)
        bl = blocks(code)
        file_blocks[rel] = (t, bl, nested_names(code))
        for kind, name, _ in bl:
            if kind in ("loose", "extension"):
                continue
            tt = simulate.get(name, t)
            if tt is None:
                continue
            decl_target[name].add(tt)
            decl_file[name].add(rel)
    multi = {k: v for k, v in decl_target.items() if len(v) > 1}
    rank = {t: i for i, t in enumerate(ORDER[graph])}
    edges = defaultdict(lambda: defaultdict(set))  # (from,to) -> type -> {files}
    for rel, (t, bl, shadow) in file_blocks.items():
        own_top = {name for kind, name, _ in bl if kind not in ("loose", "extension")}
        for kind, name, text in bl:
            ft = t
            if kind not in ("loose", "extension") and name in simulate:
                ft = simulate[name]
            if ft is None:
                continue
            refs = references(text)
            if kind == "extension":
                refs.add(name)  # `extension Orchestrator` in a Domain file names the Orchestrator
            for ref in refs:
                if (ref == name and kind != "extension") or ref in shadow or ref in own_top or ref in safety_types:
                    continue
                if ref not in decl_target or ref in multi:
                    continue
                (tt,) = decl_target[ref]
                if rank[tt] > rank[ft]:
                    edges[(ft, tt)][ref].add(rel)
    return edges, multi, decl_file


def main(argv):
    graph, root, show, simfile = "B", os.getcwd(), False, None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--graph":
            graph = argv[i + 1]; i += 1
        elif a == "--root":
            root = argv[i + 1]; i += 1
        elif a == "--list":
            show = True
        elif a == "--simulate":
            simfile = argv[i + 1]; i += 1
        else:
            print(__doc__); return 64
        i += 1
    simulate = {}
    if simfile:
        for line in open(simfile, encoding="utf-8"):
            line = line.split("#", 1)[0].strip()
            if line:
                name, tgt = line.split()
                simulate[name] = tgt
    edges, multi, decl_file = scan(root, graph, simulate)
    total = sum(len(v) for v in edges.values())
    rank = {t: i for i, t in enumerate(ORDER[graph])}
    print(f"graph {graph}{' (simulated: ' + simfile + ')' if simfile else ''}: {total} upward type edges")
    for (ft, tt) in sorted(edges, key=lambda k: (rank[k[0]], rank[k[1]])):
        types = edges[(ft, tt)]
        print(f"  {ft}->{tt} {len(types)} ({', '.join(sorted(types))})")
        if show:
            for ty in sorted(types):
                print(f"    - {ty} ({', '.join(sorted(decl_file[ty]))}) <- {', '.join(sorted(types[ty]))}")
    print(f"multi-target names: {len(multi)}" + (f" ({', '.join(sorted(multi))})" if multi else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
