# Sourced by scripts/seed-demo.sh, seed-redteam.sh and seed-outcomes.sh before they make or run anything: where a seed may write. A
# seed creates companies, worktrees and files below BRAHMA_WORKSPACES, and the default workspaces folder, ~/Brahma, is on a
# case-insensitive disk the same folder as a source checkout at ~/brahma, which was lost that way once.
#
# seed_refusal: prints why BRAHMA_HOME or BRAHMA_WORKSPACES may not be used; nothing when both may. Refused: unset, relative, with
# a `..` part, not a folder; the default workspaces folder and the default data home, anything that resolves to one or lies inside
# it whatever its spelling, and any folder that holds one; a source checkout or anything inside one (as the engine's
# SourceTreeGuard: the home folder and those above it are not looked at), and a folder that holds a Package.swift. A path that
# can't be judged is refused.
seed_refusal() {
  python3 -I - <<'PY' || echo "the seed's folders can't be checked"
import os, pwd, sys, unicodedata
fold = lambda p: unicodedata.normalize("NFD", p).casefold()
homes = {os.path.realpath(h) for h in (os.environ.get("HOME"), pwd.getpwuid(os.getuid()).pw_dir) if h}
places = [("the default workspaces folder", "Brahma"), ("the default data home", "Library/Application Support/Brahma")]

def above(p):
    while True:
        yield p
        up = os.path.dirname(p)
        if up == p: return
        p = up

def place(p):
    # The deepest folder of it that exists, by device and inode, and the names below it: every spelling of one place is the same
    # (/System/Volumes/Data/Users/x/Brahma is /Users/x/Brahma, made or not).
    for top in above(p):
        if os.path.lexists(top):
            s = os.stat(top)
            return (s.st_dev, s.st_ino, fold(os.path.relpath(p, top)))

def same(a, b):
    return fold(a) == fold(b) or place(a) == place(b)

def refusal(var):
    given = os.environ.get(var, "")
    if not given: return f"{var} is not set; set it to a temp folder"
    if not os.path.isabs(given): return f"refusing {var}={given}: not an absolute path"
    # The engine drops a `..` by its spelling and the disk follows the link before it, so the two can mean different folders.
    if ".." in given.split("/"): return f"refusing {var}={given}: it has a .. part"
    path = os.path.realpath(given)
    for p in above(path):
        if os.path.lexists(p):
            if not os.path.isdir(p): return f"refusing {var}={given}: {p} is not a folder"
            break
    for home in homes:
        for what, tail in places:
            root = os.path.realpath(os.path.join(home, tail))
            if any(same(p, root) for p in above(path)): return f"refusing {var}={given}: it is, or lies in, {what} {root}"
            if any(same(p, path) for p in above(root)): return f"refusing {var}={given}: it holds {what} {root}"
    if os.path.lexists(os.path.join(path, "Package.swift")): return f"refusing {var}={given}: it holds a Package.swift"
    tops = {p for home in homes for p in above(home)}
    for p in above(path):
        if p != path and any(same(p, t) for t in tops): break
        if os.path.lexists(os.path.join(p, ".git")): return f"refusing {var}={given}: it is, or lies in, a git checkout ({p})"
    return None

for var in ("BRAHMA_HOME", "BRAHMA_WORKSPACES"):
    why = refusal(var)
    if why:
        print(why)
        break
PY
}
seed_guard() { # <script name>: exits 1 with the reason
  local why; why="$(seed_refusal)"
  [ -z "$why" ] || { echo "$1: refusing to seed: $why" >&2; exit 1; }
}
