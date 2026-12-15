#!/bin/bash
# Plan R ledger tooling (Task 0b): the inventory's hand counts, re-runnable on any tree.
#   .superpowers/sdd/planR/scripts/counts.sh [repo-root]        (default: this checkout)
# Prints: the schedule(now:) statement list, the Orchestrator's stored members and task slots, the OrchestratorLock/
# EngineLock sites, the Store file counts, the Store(path: sites, the Sources/BrahmaCore|brahma literals per test file, the
# guard allowlist sizes, the .swift count per test target and the safety-lint and display-lint baseline totals.
# Read-only. Uses grep, awk and python3 -I (no package build).
set -uo pipefail
root="${1:-$(cd "$(dirname "$0")/../../../.." && pwd)}"
cd "$root" || exit 1
orch=Sources/BrahmaCore/Orchestrator.swift
[ -f "$orch" ] || orch=$(find Sources -name Orchestrator.swift -path '*Brahma*' | head -1)

echo "== tree: $(git rev-parse --short HEAD 2>/dev/null || echo '?')  ($root)"

echo
echo "== schedule(now:) statements at the body's top level ($orch)"
awk '
  /private func schedule\(now: Date\) throws \{/ { on = 1; next }
  on && /^    \}$/ { exit }
  on && /^        [^ \/}]/ { printf "%5d  %s\n", NR, substr($0, 9, 150) }
' "$orch"

echo
echo "== Orchestrator stored members (4-space indent, not computed) and task slots"
python3 -I - "$orch" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read().split("\n")
depth = 0; members = []; slots = []
in_actor = False
for i, line in enumerate(src, 1):
    code = re.sub(r'"(?:[^"\\]|\\.)*"', '""', line.split("//")[0])
    if not in_actor and re.match(r"public actor Orchestrator\b", line):
        in_actor = True
    if in_actor and depth == 1:
        m = re.match(r"    (?:(?:public|private|fileprivate|internal|package|nonisolated|lazy|weak|unowned|static|private\(set\)|public private\(set\))\s+)*(let|var)\s+([A-Za-z_]\w*)", line)
        if m and not re.match(r"    (?:\w+\s+)*static\s", line):
            rest = line[m.end():]
            computed = m.group(1) == "var" and re.search(r"\{\s*$", rest) is not None and "didSet" not in rest
            computed = computed or (m.group(1) == "var" and re.search(r"\{\s*(get|[a-z_]\w*\s*[\.\(&|=!<>]|tasks\.|\w+\.isEmpty)", rest) is not None and "didSet" not in rest)
            if not computed:
                members.append((i, m.group(2)))
                if "resumeIdleWaitersIfIdle()" in rest:
                    slots.append((i, m.group(2)))
    before = depth
    depth += code.count("{") - code.count("}")
    if in_actor and before > 0 and depth == 0:
        break  # the actor's closing brace: members of later types are not the Orchestrator's
print(f"stored members: {len(members)}")
print(f"task slots (didSet resumeIdleWaitersIfIdle): {len(slots)}: " + ", ".join(n for _, n in slots))
print("members: " + ", ".join(n for _, n in members))
PY
grep -n 'private var isIdle' -A4 "$orch" | sed 's/^/  /'

echo
echo "== lock sites (acquire / acquireForEngine; readers: holder / holderStart)"
grep -rnE '(OrchestratorLock|EngineLock)\.(acquire|acquireForEngine)\(' Sources | sed 's/^/  /'
echo "  readers:"
grep -rnE '(OrchestratorLock|EngineLock)\.(holder|holderStart)\(' Sources | sed 's/^/    /'

echo
echo "== Store"
store_dir=$(find Sources -type d -name Store -path '*Brahma*' | head -1)
echo "files in $store_dir: $(find "$store_dir" -name '*.swift' | wc -l | tr -d ' ')"
echo "files declaring 'extension Store' in it: $(grep -rlE '^(public |package )?extension Store\b' "$store_dir" | wc -l | tr -d ' ')"
echo "files declaring 'extension Store' outside it: $(grep -rlE '^(public |package )?extension Store\b' Sources | grep -v "^$store_dir/" | wc -l | tr -d ' ')"
echo "Store(path: sites: Sources $(grep -roE '\bStore\(path:' Sources | wc -l | tr -d ' '), Tests $(grep -roE '\bStore\(path:' Tests | wc -l | tr -d ' ')"
grep -rnE '\bStore\(path:' Sources | sed 's/^/  /'

echo
echo "== Sources/BrahmaCore|Sources/brahma literals per test file"
grep -roE 'Sources/(BrahmaCore|brahma)\b' Tests --include='*.swift' | cut -d: -f1 | sort | uniq -c | sort -rn | sed 's/^/  /'
echo "  total: $(grep -roE 'Sources/(BrahmaCore|brahma)\b' Tests --include='*.swift' | wc -l | tr -d ' ') in $(grep -rlE 'Sources/(BrahmaCore|brahma)\b' Tests --include='*.swift' | wc -l | tr -d ' ') files"
echo "  Sources-relative \"BrahmaCore/…\" literals (not counted above):"
grep -rnoE '"BrahmaCore/[A-Za-z0-9+/._-]*' Tests --include='*.swift' | cut -d: -f1 | sort | uniq -c | sed 's/^/    /'

echo
echo "== guard allowlist sizes"
python3 -I - <<'PY'
import json, re, os
def read(p):
    return open(p, encoding="utf-8").read() if os.path.exists(p) else ""
def find(name):
    for dp, _, fs in os.walk("Tests"):
        if name in fs:
            return os.path.join(dp, name)
    return None
def strings_in(block):
    return re.findall(r'"((?:[^"\\]|\\.)*)"', block)
def block_after(text, pattern):
    m = re.search(pattern, text, re.S)
    if not m: return None
    i = text.index("[", m.end() - 1)
    d = 0
    for j in range(i, len(text)):
        if text[j] == "[": d += 1
        elif text[j] == "]":
            d -= 1
            if d == 0: return text[i:j + 1]
    return None
rows = []
egg = read(find("EngineGitGuardTests.swift"))
b = block_after(egg, r"static let gitCommandFiles: Set<String> = \[")
rows.append(("EngineGitGuardTests.gitCommandFiles", len(strings_in(b)) if b else "?"))
mg = read(find("MainGuardTests.swift"))
b = block_after(mg, r"(?:let allowed|static let mainWriters): Set<String> = \[")
rows.append(("MainGuardTests main writers", f"{len(strings_in(b)) if b else '?'} + the MCP/ prefix"))
es = read(find("EmergencyStopTests.swift"))
rows.append(("EmergencyStopTests MCP dir", len(re.findall(r'"Sources/BrahmaCore/MCP"|MovedPaths\.current\("Sources/BrahmaCore/MCP"\)', es))))
nk = read(find("NoKeychainTests.swift"))
b = block_after(nk, r"(?:for target in |static let roots(?:: \[String\])? = )\[")
rows.append(("NoKeychainTests roots", len(strings_in(b)) if b else "?"))
st = read(find("SecretTests.swift"))
rows.append(("SecretTests file reads", len(re.findall(r'"Sources/brahma/(?:RunCommand|CLISupport)\.swift"', st))))
aw = read(find("AwakeTimeTests.swift"))
b = block_after(aw, r"for dir in \[")
rows.append(("AwakeTimeTests roots", len(strings_in(b)) if b else "?"))
ei = read(find("ExtensionImporterTests.swift"))
rows.append(("ExtensionImporterTests reads", len(re.findall(r'"Sources/BrahmaCore/Extensions/ExtensionImporter\.swift"', ei))))
sl = read(find("SafetyLintTests.swift"))
b = block_after(sl, r"static let scanned = \[")
rows.append(("SafetyLint.scanned", len(strings_in(b)) if b else "computed"))
b = block_after(sl, r"static let pathCodeAlso = \[")
rows.append(("SafetyLint.pathCodeAlso", len(strings_in(b)) if b else "?"))
b = block_after(sl, r"static let pathRemoveAllowed: \[String: String\] = \[")
rows.append(("SafetyLint.pathRemoveAllowed", len(re.findall(r'^\s*"Sources/[^"]*":', b, re.M)) if b else "?"))
for k, v in rows:
    print(f"  {k}: {v}")
PY

echo
echo "== .swift files per test target"
for d in Tests/*/; do printf '  %-24s %s\n' "$(basename "$d")" "$(find "$d" -name '*.swift' | wc -l | tr -d ' ')"; done
echo "  test files with '@testable import BrahmaCore': $(grep -rl '@testable import BrahmaCore' Tests --include='*.swift' | wc -l | tr -d ' ')"

echo
echo "== lint baselines"
python3 -I - <<'PY'
import json, os
def per_rule(path):
    d = json.load(open(path, encoding="utf-8"))
    return {r: (sum(f.values()), len(f)) for r, f in d.items()}
p = "Tests/BrahmaCoreTests/Fixtures/safety-lint-baseline.json"
if os.path.exists(p):
    rules = per_rule(p)
    d = json.load(open(p, encoding="utf-8"))
    roots = {}
    for files in d.values():
        for f, n in files.items():
            r = f.split("/")[1]
            roots[r] = roots.get(r, 0) + n
    print(f"  safety lint: {len(rules)} rules, {sum(v[0] for v in rules.values())} hits; by root: " + ", ".join(f"{k} {v}" for k, v in sorted(roots.items(), key=lambda x: -x[1])))
    print("    " + "; ".join(f"{r} {h}/{n}" for r, (h, n) in sorted(rules.items(), key=lambda x: -x[1][0])))
for p in ["Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json"]:
    if os.path.exists(p):
        rules = per_rule(p)
        print(f"  display lint: {len(rules)} rules, {sum(v[0] for v in rules.values())} hits: " + "; ".join(f"{r} {h}/{n}" for r, (h, n) in sorted(rules.items()) if h))
PY
