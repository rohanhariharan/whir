#!/usr/bin/env python3
"""Drive a real Whir through its own commands and check what happens.

    swift build && Scripts/test-control.py [path to the whir binary]

It starts a copy with its own socket, behind your other windows, and serves its
own test pages, so nothing you have open is touched.
"""
import base64, http.server, json, os, re, subprocess, sys, tempfile, threading, time

# Run from a pane of Jet, these would point the tests at the window you are using.
for name in [n for n in os.environ if n.startswith("JET_") or n in ("WHIR_PANE", "WHIR_SOCKET")]:
    del os.environ[name]
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WHIR = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, ".build/debug/jet"))
HOME = tempfile.mkdtemp(prefix="whir-test-", dir="/tmp")
SOCKET = os.path.join(HOME, "control.sock")
failures = 0
VISITS = []

PAGES = {
    "/": """<!doctype html><title>Shop</title><nav aria-label=Main><a href=/two>Second page</a></nav>
<main><h1>Welcome <em>back</em></h1><p>Plain <b>bold</b> words.</p>
<form onsubmit="event.preventDefault(); done.textContent='sent '+who.value+' '+country.value+' '+agree.checked">
<label>Your name <input id=who value=old></label><input type=password aria-label=Secret value=hunter2>
<select id=country aria-label=Country><option value=ca>Canada<option value=fr>France</select>
<label><input type=checkbox id=agree> I agree</label><button id=go>Send</button></form>
<p id=done></p><button hidden id=ghost>Ghost</button><button disabled id=off>Off</button>
<div id=card style="cursor:pointer" onclick="log.textContent='card '+event.isTrusted">Card</div><p id=log></p>
<div contenteditable aria-label=Notes id=notes>draft</div>
<button id=ask onclick="log.textContent='asked '+confirm('Delete it?')">Delete</button>
<button id=late onclick="setTimeout(()=>log.textContent='Saved',700)">Save</button>
<a id=pop href=/two target=_blank>In a window</a>
<div style="position:relative"><button id=under>Under</button><div id=veil style="position:absolute;inset:0;background:#fff"></div></div>
<table><tr><th>Item<th>Price<tr><td>Tea<td>3</table><iframe srcdoc="<button>Inside</button>"></iframe>
<div id=host></div><div style="height:3000px"></div><p>The end</p></main>
<script>host.attachShadow({mode:'open'}).innerHTML='<button>Shadow</button>'; console.log('hello',{a:1}); console.error('bad');
setTimeout(()=>{throw new Error('boom')},10)
who.addEventListener('keydown',e=>{window.lastKey=e.key+' '+e.isTrusted})</script>""",
    "/two": "<!doctype html><title>Second</title><h1>Two</h1><label>Size <select><option>Small<option>Large</select></label><button onclick=\"window.close()\">Close me</button>",
}


# What the version server says, and what it was told.
UPDATE = {"status": 200, "body": b""}
HEADERS = []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        VISITS.append(self.path)
        if self.path == "/slow":
            time.sleep(1)
        if self.path == "/whir.json":
            HEADERS[:] = [dict(self.headers)]
            self.send_response(UPDATE["status"])
            self.end_headers()
            try:
                self.wfile.write(UPDATE["body"])
            except OSError:
                pass
            return
        page = PAGES.get(self.path, "<title>Other</title>" + self.path).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def log_message(self, *_):
        pass


def whir(*words, status=0, stdin=None, pane=None, cwd=None, timeout=40):
    assert os.path.exists(SOCKET), "the test copy is gone"
    assert "" not in words, f"empty word in {words}"
    env = {k: v for k, v in os.environ.items() if k not in ("WHIR_PANE", "WHIR_SOCKET")}
    env["WHIR_SOCKET"] = SOCKET
    if pane:
        env["WHIR_PANE"] = pane
    result = subprocess.run([WHIR, *words], env=env, input=stdin, capture_output=True, text=True, cwd=cwd, timeout=timeout)
    if status is not None and result.returncode != status:
        raise AssertionError(f"whir {' '.join(words)}: exit {result.returncode}, not {status}: {result.stdout}{result.stderr}")
    return (result.stdout if status == 0 else result.stdout + result.stderr).rstrip("\n")


def check(name, test):
    global failures
    try:
        problem = test()
        ok = problem is None or problem is True
    except Exception as error:
        ok, problem = False, error
    failures += not ok
    print(("ok    " if ok else "FAIL  ") + name + ("" if ok else f"\n        {problem!r}"[:1500]), flush=True)


def same(got, want):
    return True if got == want else f"got {got!r}, want {want!r}"


def has(got, *wanted):
    missing = [w for w in wanted if w not in got]
    return True if not missing else f"{missing} not in {got}"


def panes():
    return {p["id"]: p for w in json.loads(whir("list", "--json")) for s in w["sessions"] for p in s["panes"]}


def main():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    site = f"127.0.0.1:{server.server_port}"

    env = {k: v for k, v in os.environ.items() if not k.startswith(("WHIR_", "JET_"))}
    # Boxes of its own, so none of yours is listed, started or removed.
    os.environ["WHIR_BOXES"] = os.path.join(HOME, "boxes")
    env["WHIR_BOXES"] = os.environ["WHIR_BOXES"]
    env.update(WHIR_SOCKET=SOCKET, WHIR_BACKGROUND="1", SHELL="/bin/zsh", WHIR_VERSION="0.2", WHIR_WORKTREES=os.path.join(HOME, "trees"), WHIR_UPDATES=f"http://{site}/whir.json", PATH=os.path.join(HOME, "tools") + ":" + env["PATH"])
    fake_gh()
    app = subprocess.Popen([WHIR], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(100):
            if os.path.exists(SOCKET) and subprocess.run([WHIR, "list"], env=env, capture_output=True).returncode == 0:
                break
            time.sleep(0.1)
        else:
            # Anything sent now could reach a Whir somebody is using.
            sys.exit("the test copy never opened its own socket; is this an old build?")
        run(site)
    finally:
        app.terminate()
        app.wait(5)
    welcome(env)
    print(f"{failures} failed" if failures else "all passed")
    return 1 if failures else 0


def welcome(env):
    """The page a new copy starts with, and what commands make of it."""
    while os.path.exists(SOCKET):
        os.unlink(SOCKET)
    app = subprocess.Popen([WHIR], env={**env, "WHIR_WELCOME": "1"}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        wait_until(lambda: os.path.exists(SOCKET) and subprocess.run([WHIR, "list"], env=env, capture_output=True).returncode == 0, 10)
        check("a new copy starts with the welcome", lambda: same([(p["id"], p["kind"], p["state"]) for p in panes().values()], [("p1", "welcome", "idle")]))
        check("list says so", lambda: has(whir("list"), "p1  welcome"))
        check("it can't be read", lambda: has(whir("read", "p1", status=1), "nothing to read"))
        check("nor typed in", lambda: has(whir("send", "p1", "x", status=1), "can't be typed in"))
        check("nor waited for", lambda: has(whir("wait", "p1", status=1), "nothing to wait for"))
        check("a pane opens beside it", lambda: same(whir("split", "--", "echo", "hi"), "p2"))
        check("and the next one leaves it its space", lambda: same((whir("split", pane="p1"), [l.split("(")[1].split(",")[0] for l in whir("frames").splitlines() if l.startswith("panel=")][0]), ("p3", "220.0")))
        check("it can be closed", lambda: same((whir("close", "p1"), sorted(panes())), ("", ["p2", "p3"])))
    finally:
        app.terminate()
        app.wait(5)


DOCUMENT = """---
name: plan
---
# The plan

Some *words*, `code`, and a [second file](sub/two.md#part-b "there").

| Step | Cost |
|---|--:|
| One | $18 |

- [x] done
- [ ] not yet

```swift
let x = 1 // note
```

> [!WARNING]
> Careful.

## Same name
## Same name

![here](dot.png) ![away](http://SITE/leak-picture)
"""

# Everything a document might try. SITE is a server that writes down each visit.
HOSTILE = """# Title
<script>document.title='ran'; fetch('http://SITE/leak-script')</script>
<img src=x onerror="fetch('http://SITE/leak-onerror')">
<img src="//SITE/leak-relative" alt=rel>
<iframe src="http://SITE/leak-frame"></iframe>
<style>@import "http://SITE/leak-import"; h1{background:url(http://SITE/leak-css)}</style>
<link rel=stylesheet href="http://SITE/leak-link"><link rel=dns-prefetch href="http://SITE/leak-dns">
<meta http-equiv=refresh content="0;url=http://SITE/leak-refresh"><base href="http://SITE/leak-base/">
<div style="position:fixed;inset:0;background:url(http://SITE/leak-style)" onclick="x()" id=over class=hljs>Div words</div>
<svg><image href="http://SITE/leak-svg"/><script>1</script></svg>
<video src="http://SITE/leak-video" poster="http://SITE/leak-poster"></video>
<form action="http://SITE/leak-form"><input autofocus><button>Go</button></form>
<details><summary>More</summary>Inside</details>

[js](javascript:alert(1)) [data](data:text/html,hi) [odd](JaVaScRiPt&colon;alert(1)) [app](x-apple.systempreferences:) [tel](tel:1)

![secret](/etc/passwd) ![shell](file:///bin/sh)

```html
<script>fetch('http://SITE/leak-code')</script>
```
"""

# Shapes that have fooled other cleaners into reading a comment as a tag.
TWISTED = """<math><mtext><table><mglyph><style><!--</style><img title="--&gt;&lt;img src=1 onerror=fetch('http://SITE/leak-twist')&gt;">

<noscript><p title="</noscript><img src=http://SITE/leak-noscript onerror=x()>">

<a href="http://SITE/leak-a"><form><math><mtext></form><form><mglyph><svg><mtext><textarea><path id="</textarea><img onerror=x() src=http://SITE/leak-b>">
"""


# Stands in for GitHub's gh: answers from files, or not at all.
GH = """#!/bin/sh
cd HOME/gh; echo "$*" >> asked
case "$(cat mode)" in
  out) [ "$2" = login ] && { echo in > mode; exit; }
    echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4;;
  elsewhere) echo "none of the git remotes configured for this repository point to a known GitHub host. To tell gh about a new GitHub host, please use gh auth login" >&2; exit 1;;
  broken) echo "error connecting to api.github.com" >&2; exit 1;;
esac
case "$1 $2" in
  "api user") echo ada;;
  "pr list") cat list.json;;
  "pr view") cat view.json;;
  "pr diff") cat diff.patch;;
  "auth status") ;;
  "auth login") ;;
  *) echo "unexpected: $*" >&2; exit 1;;
esac
"""


def fake_gh():
    for name in ("tools", "gh"):
        os.makedirs(os.path.join(HOME, name))
    path = os.path.join(HOME, "tools", "gh")
    with open(path, "w") as file:
        file.write(GH.replace("HOME", HOME))
    os.chmod(path, 0o755)


def projects(site):
    folder = os.path.join(HOME, "shop")
    os.makedirs(os.path.join(folder, "src", "deep"))
    odd = ["with space.txt", 'quo"te.txt', "tab\there.txt", "caf\u00e9.txt", "-dash.txt", "<b onclick=x()>.txt", "b b/b b.txt"]

    def git(*words, cwd=folder):
        result = subprocess.run(["git", "-c", "user.name=Ada", "-c", "user.email=ada@example.com", "-c", "commit.gpgsign=false", *words], cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=20)
        return result.stdout

    def write(name, text, root=folder):
        path = os.path.join(root, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as file:
            file.write(text)

    shell = whir("new", "--cwd", HOME, "--focus")
    whir("wait", shell)
    check("not a project", lambda: has(whir("diff", pane=shell, status=1), "isn't in a git project"))
    git("init", "-qb", "main")
    write("first.txt", "hello\n")
    whir("send", shell, f"cd {folder}", "--enter")
    whir("wait", shell)
    pane = whir("diff", pane=shell)
    look = lambda code: whir("document", pane, code)
    html = lambda: look("reader.html()")
    words = lambda: look("document.querySelector('article').innerText")

    def until(test, seconds=8):
        for _ in range(seconds * 10):
            if test():
                return True
            time.sleep(0.1)
        return f"not in time: {words()[:1500]}"

    check("a project with no commits yet", lambda: has(words(), "Not committed yet on main", "first.txt", "new", "hello"))
    for name in odd:
        write(name, "one\ntwo\nthree\n")
    write("src/deep/total.js", "const a = 1\nexport const total = (x) => x.price + 1\n" + "// filler\n" * 30 + "const end = 1\n")
    write("gone.txt", "bye\n")
    write("move.txt", "".join(f"line {n}\n" for n in range(20)))
    with open(os.path.join(folder, "picture.bin"), "wb") as file:
        file.write(bytes(range(256)))
    git("add", "-A")
    git("commit", "-qm", "First <i>commit</i>", "-m", "With a body.")
    check("notices a commit", lambda: until(lambda: "Everything is committed on main" in words()))

    for name in odd:
        write(name, "one\nTWO\nthree\n")
    check("notices edits", lambda: until(lambda: look("document.querySelectorAll('.file').length") == str(len(odd))))
    check("  whatever the files are called", lambda: same(json.loads(look("JSON.stringify([...document.querySelectorAll('.file')].map(x => x.id.slice(5)).sort())")), sorted(odd)))
    check("  with what changed", lambda: has(html(), 'class="line del" data-n="2 \u2212">two</div>', 'class="line add" data-n="2 +">TWO</div>'))
    check("  and no markup from a name", lambda: same(look("document.querySelectorAll('[onclick], article b').length"), "0"))
    git("checkout", "-q", ".")
    write("src/deep/total.js", "const a = 1\nexport const total = (x) => Number(x.price) + 1\n" + "// filler\n" * 30 + "const end = 2\n")
    git("rm", "-q", "gone.txt")
    git("mv", "move.txt", "moved.txt")
    with open(os.path.join(folder, "picture.bin"), "wb") as file:
        file.write(bytes(range(255)))
    os.chmod(os.path.join(folder, "first.txt"), 0o755)
    write("src/new.py", "def f():\n    return '</div><script>1</script>'\n")
    write(".gitignore", "secret.env\n")
    write("secret.env", "KEY=1\n")
    check("new, deleted, renamed and not text", lambda: until(lambda: all(w in words() for w in ("src/new.py new", "gone.txt deleted", "renamed from move.txt", "can now be run", "Not text", ".gitignore"))))
    check("  leaves out what git ignores", lambda: "KEY=1" not in words() or words())
    check("  marks the words that changed", lambda: has(html(), "<mark>") if look("[...document.querySelectorAll('.add mark')].map(x => x.textContent).join('')").startswith("Number(") else html())
    check("  code in colour, and only as text", lambda: has(html(), 'hljs-keyword">def', "&lt;script&gt;") if look("document.querySelectorAll('article script').length") == "0" else html())
    check("  a gap where lines are left out", lambda: same(look("document.querySelectorAll('[id=\"file:src/deep/total.js\"] .gap').length"), "1"))
    check("the same pane again", lambda: same(whir("diff", pane=shell), pane))
    write("inner/deep/x.txt", "inner\n")
    git("init", "-q", cwd=os.path.join(folder, "inner"))
    whir("send", shell, f"cd {folder}/src/deep", "--enter")
    whir("wait", shell)
    check("  from a folder inside", lambda: same(whir("diff", pane=shell), pane))
    whir("send", shell, f"cd {folder}/inner/deep", "--enter")
    whir("wait", shell)
    inner = whir("diff", pane=shell)
    check("  but not for a project inside", lambda: inner != pane or inner)
    whir("close", inner)
    whir("send", shell, f"cd {folder}", "--enter")
    whir("wait", shell)
    subprocess.run(["/bin/rm", "-r", os.path.join(folder, "inner")], check=True)

    # Your place, while files before and after change.
    write("zlong.txt", "".join(f"row {n}\n" for n in range(400)))
    until(lambda: "row 399" in words())
    look("document.getElementById('file:zlong.txt').scrollIntoView(), scrollBy(0, 2000), 1")
    top = "document.getElementById('file:zlong.txt').getBoundingClientRect().top"
    before = look(top)
    write("aaa.txt", "pushes everything down\n" * 50)
    until(lambda: "aaa.txt" in words())
    check("keeps your place", lambda: abs(float(look(top)) - float(before)) <= 1 or look(top))
    write("huge.txt", "x\n" * 5000)
    check("a long one waits to be asked", lambda: until(lambda: "Show all 5,000 lines" in words()))
    look("project.expand('huge.txt'), 1")
    check("  and then shows", lambda: same(look("document.querySelectorAll('[id=\"file:huge.txt\"] .line').length"), "5000"))
    for name in ("zlong.txt", "aaa.txt", "huge.txt"):
        os.remove(os.path.join(folder, name))

    git("add", "-A")
    git("commit", "-qm", "Second")
    git("checkout", "-qb", "side", "HEAD~1")
    write("side.txt", "from the side\n")
    git("add", "-A")
    git("commit", "-qm", "On the side")
    check("against a branch", lambda: whir("diff", "main", pane=shell) == pane and until(lambda: "Changed since main" in words() and "side.txt" in words() and "new.py" not in words()))
    check("no such branch", lambda: has(whir("diff", "nope", pane=shell, status=1), "called nope"))
    check("nor an option for git", lambda: has(whir("diff", "--output=/tmp/x", pane=shell, status=2), "didn't understand"))
    whir("diff", pane=shell)
    write("first.txt", "side\n")
    git("commit", "-qam", "clash")
    git("checkout", "-q", "main")
    write("first.txt", "main\n")
    git("commit", "-qam", "other")
    git("merge", "side")
    check("a conflict", lambda: until(lambda: "first.txt conflict" in words() and "<<<<<<<" in words()))
    git("merge", "--abort")

    def click(selector):
        look(f"document.querySelector('{selector}').click(), 1")

    def tab(name):
        whir("develop-tab", pane, name)
        kind = {"Pull Requests": ("pulls", "message")}.get(name, (name.lower(),))
        until(lambda: look("document.documentElement.className") in kind)

    tab("History")
    check("history", lambda: until(lambda: "First <i>commit</i>" in words() and "Ada" in words() and "just now" in words()))
    click("li:last-child a")
    check("  a commit", lambda: until(lambda: "With a body." in words() and "first.txt" in words() and "hello" in words()))
    tab("Branches")
    check("branches", lambda: until(lambda: "main" in words() and "side" in words() and "You are here" in words()))
    click('a[href$="side"]')
    check("  one's own history", lambda: until(lambda: "clash" in words() and "other" not in words()))
    tab("Files")
    check("files", lambda: until(lambda: "src" in words() and "first.txt" in words()) and ("secret.env" not in words() or words()))
    look("[...document.querySelectorAll('details')].forEach(x => x.open = true), 1")
    write("src/deep/fresh.js", "1\n")
    check("  a new one, with folders left open", lambda: until(lambda: "fresh.js new" in words()))
    check("  drawn as a tree", lambda: same(look("[...document.querySelectorAll('.tree li')].filter(x => x.querySelector(':scope > a')?.textContent === 'fresh.js').map(x => x.parentElement.closest('details').dataset.path).join()"), "src/deep"))
    click('li[data-file="src/deep/fresh.js"] .changes')
    check("  a file's changes, in place", lambda: until(lambda: look("document.querySelector('li[data-file=\"src/deep/fresh.js\"] .diff').innerText.trim()") == "1"))
    write("src/deep/fresh.js", "1\n2\n")
    check("    which stay open, and keep up", lambda: until(lambda: look("document.querySelector('li[data-file=\"src/deep/fresh.js\"] .diff')?.innerText.trim()") == "1\n2" and "fresh.js new +2" in words()))
    click('li[data-file="src/deep/fresh.js"] .changes')
    check("    and close", lambda: same(look("document.querySelectorAll('.diff').length"), "0"))
    os.remove(os.path.join(folder, "src/deep/total.js"))
    check("  a deleted one keeps its place", lambda: until(lambda: "total.js deleted" in words()))
    git("checkout", "-q", "src/deep/total.js")
    until(lambda: "total.js deleted" not in words())
    known = lambda: {x["id"]: x for w in json.loads(whir("list", "--json")) for s in w["sessions"] for x in s["panes"]}
    before = set(known())
    click('li[data-file="src/deep/total.js"] a')
    check("  one of them opens beside", lambda: until(lambda: len(set(known()) - before) == 1))
    viewer = (set(known()) - before).pop()
    inside = lambda: whir("document", viewer, "document.querySelector('article').innerHTML")
    check("    in colour, with line numbers", lambda: until(lambda: "hljs-keyword" in inside() and 'data-n="33"' in inside()))
    click('li[data-file="src/deep/total.js"] a')
    time.sleep(0.5)
    check("    and only once", lambda: same(len(known()), len(before) + 1))
    write("src/deep/total.js", "// </div><script>1</script>\n")
    check("    following the file, as text", lambda: until(lambda: "&lt;script&gt;" in inside() and "<script" not in inside()))
    whir("close", viewer)
    git("checkout", "-q", "src/deep/total.js")

    # A project can bring settings that name programs to run.
    trap = os.path.join(HOME, "sprung")
    write("trap.sh", f"#!/bin/sh\necho $0 $* >> {trap}\ncat\n", root=HOME)
    os.chmod(os.path.join(HOME, "trap.sh"), 0o755)
    for key in ("core.fsmonitor", "diff.external", "core.pager", "diff.trap.textconv", "diff.trap.command", "pager.diff", "gpg.program"):
        git("config", key, os.path.join(HOME, "trap.sh"))
    git("config", "log.showSignature", "true")
    write(".gitattributes", "*.txt diff=trap\n")
    write("first.txt", "sprung?\n")
    subprocess.run(["rm", "-f", trap])
    whir("diff", pane=shell)
    check("runs nothing a project names", lambda: until(lambda: "sprung?" in words()) and (not os.path.exists(trap) or open(trap).read()))
    os.symlink("/etc/passwd", os.path.join(folder, "sly.txt"))
    check("nor follows a link out of it", lambda: until(lambda: "sly.txt" in words()) and ("root:" not in words() or "read it"))
    os.remove(os.path.join(folder, "sly.txt"))
    for key in ("core.fsmonitor", "diff.external", "core.pager", "diff.trap.textconv", "diff.trap.command", "pager.diff", "gpg.program", "log.showSignature"):
        git("-c", "core.fsmonitor=false", "config", "--unset", key)
    check("leaves no lock", lambda: not os.path.exists(os.path.join(folder, ".git", "index.lock")) or "locked")

    # GitHub, by way of something that isn't.
    def github(mode, **files):
        for name, text in {"mode": mode, **files}.items():
            with open(os.path.join(HOME, "gh", {"list": "list.json", "view": "view.json", "diff": "diff.patch"}.get(name, name)), "w") as file:
                file.write(text if isinstance(text, str) else json.dumps(text))

    github("out")
    tab("Pull Requests")
    check("signed out", lambda: until(lambda: "Set up GitHub access" in words() and "Authenticate" in words()))
    github("out", list=[])
    panes = lambda: set(re.findall(r"\bp\d+\b", whir("list")))
    before = panes()
    click("a.button")
    check("  signing in, in a terminal", lambda: until(lambda: "No pull requests are open" in words(), 12))
    check("    on GitHub, by its own gh", lambda: has(open(os.path.join(HOME, "gh", "asked")).read(), "auth login --hostname github.com --web"))
    for extra in panes() - before:
        whir("close", extra)
    github("elsewhere")
    tab("Pull Requests")
    check("not on GitHub", lambda: until(lambda: "isn\u2019t on GitHub" in words()))
    github("broken")
    tab("Pull Requests")
    check("offline", lambda: until(lambda: "didn\u2019t answer" in words() and "error connecting" in words()))
    pull = {"number": 7, "title": "Fix <b>it</b>", "author": {"login": "bob"}, "headRefName": "fix", "baseRefName": "main", "isDraft": False, "reviewDecision": "APPROVED",
            "statusCheckRollup": [{"name": "lint", "conclusion": "SUCCESS", "status": "COMPLETED"}, {"context": "build", "state": "FAILURE"}],
            "updatedAt": "2026-12-01T00:00:00Z", "reviewRequests": [{"login": "ada"}], "url": "https://github.com/x/y/pull/7", "state": "OPEN",
            "body": f"Some **words**\n\n<script>fetch('http://{site}/leak-pr')</script><img src=x onerror=fetch('http://{site}/leak-pr2')>\n\n![p](http://{site}/leak-pr3) [f](file:///etc/passwd) [w](whir-doc://act/login) [r](../z)"}
    github("in", list=[pull, {**pull, "number": 8, "title": "Mine", "author": {"login": "ada"}, "reviewRequests": [], "statusCheckRollup": [], "reviewDecision": ""}], view=pull,
           diff="diff --git a/a.js b/a.js\n--- a/a.js\n+++ b/a.js\n@@ -1 +1 @@\n-let a = 1\n+let a = 2\n")
    VISITS.clear()
    tab("Pull Requests")
    check("pull requests", lambda: until(lambda: all(w in words() for w in ("Waiting for your review", "Fix <b>it</b>", "#7", "Approved", "Failing: build", "Yours", "Mine"))))
    click('a[href$="pull/7"]')
    check("  one of them, with its changes", lambda: until(lambda: all(w in words() for w in ("fix into main", "a.js", "let a = 2"))))
    check("  whose words can't reach into Whir", lambda: same([look("[...document.querySelectorAll('.words a')].map(x => x.getAttribute('href')).join(' ')"), VISITS], [f"https://github.com/x/y/pull/x http://{site}/leak-pr3   https://github.com/x/y/z", []]))
    check("  having only looked", lambda: True if {" ".join(x.split()[:2]) for x in open(os.path.join(HOME, "gh", "asked"))} <= {"api user", "pr list", "pr view", "pr diff", "auth status", "auth login"} else open(os.path.join(HOME, "gh", "asked")).read())
    check("can't be typed in either", lambda: has(whir("send", pane, "hi", status=1), "is a project"))
    whir("close", pane)

    linked = os.path.join(HOME, "linked")
    git("worktree", "add", "-q", linked, "side")
    whir("send", shell, f"cd {linked}", "--enter")
    whir("wait", shell)
    write("x.txt", "in a worktree\n", root=linked)
    pane = whir("diff", pane=shell)
    check("a linked worktree", lambda: has(words(), "on side", "x.txt"))
    git("add", "-A", cwd=linked)
    git("commit", "-qm", "there", cwd=linked)
    check("  notices its commits", lambda: until(lambda: "Everything is committed on side" in words()))
    whir("close", pane)

    # Out of sight it rests, and catches up when you come back.
    write("y.txt", "", root=linked)
    pane = whir("diff", pane=shell)
    whir("focus", "p1")
    write("y.txt", "while away\n", root=linked)
    time.sleep(1.5)
    check("rests while out of sight", lambda: "while away" not in words() or words())
    whir("focus", shell)
    check("  and catches up", lambda: until(lambda: "while away" in words()))
    whir("close", pane)
    whir("close", shell)
    whir("focus", "p1")


def worktrees():
    main, trees = os.path.join(HOME, "kiosk"), os.path.join(os.path.realpath(HOME), "trees", "kiosk")
    os.makedirs(main)

    def git(*words, cwd=main, ok=True):
        result = subprocess.run(["git", *words], cwd=cwd, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=20)
        assert not ok or result.returncode == 0, f"git {words}: {result.stdout}{result.stderr}"
        return result.stdout.strip()

    def write(text, name="a.txt", root=main):
        with open(os.path.join(root, name), "w") as file:
            file.write(text)

    def commit(text, name="a.txt", root=main):
        write(text, name, root)
        git("add", "-A", cwd=root)
        git("commit", "-qm", text.strip()[:20], cwd=root)

    tree = lambda *words, **more: whir("worktree", *words, cwd=more.pop("cwd", main), **more)  # noqa: E731
    listed = lambda: {t["branch"]: t for t in json.loads(tree("list", "--json"))}  # noqa: E731
    there = lambda name: os.path.exists(os.path.join(trees, name))  # noqa: E731
    branches = lambda: git("branch", "--format=%(refname:short)").split()  # noqa: E731
    git("init", "-qb", "main")
    for key, value in (("user.name", "Ada"), ("user.email", "ada@example.com"), ("commit.gpgsign", "false")):
        git("config", key, value)
    check("a worktree needs a commit to start from", lambda: has(tree("new", "x", status=1), "no commits yet"))
    commit("one\n")
    check("and a project", lambda: has(tree("new", "x", cwd=HOME, status=1), "isn't in a git project"))
    write("mine, not committed\n")

    pane = tree("new", "fix/total", "--", "echo started-in; pwd", pane="p1")
    folder = os.path.join(trees, "fix-total")
    whir("wait", pane)
    check("a worktree opens a pane in it", lambda: has(whir("read", pane), "started-in", "fix-total") and same(panes()[pane]["directory"], folder))
    check("  without taking the keyboard", lambda: same(panes()[pane]["focused"], False))
    check("  on its own branch, in its own files", lambda: same((git("branch", "--show-current", cwd=folder), open(folder + "/a.txt").read()), ("fix/total", "one\n")))
    check("  and leaves yours as they were", lambda: same((git("branch", "--show-current"), open(main + "/a.txt").read()), ("main", "mine, not committed\n")))
    check("  and is listed", lambda: same({k: listed()["fix/total"][k] for k in ("base", "directory", "panes", "commits", "uncommitted")}, {"base": "main", "directory": folder, "panes": [pane], "commits": 0, "uncommitted": 0}))
    check("a name that is taken", lambda: has(tree("new", "fix/total", status=1), "already a branch"))
    check("a name git won't have", lambda: has(tree("new", "a..b", status=1), "can't be called"))
    check("a start that isn't there", lambda: has(tree("new", "y", "--from", "nope", status=1), "no branch or commit"))
    check("nothing to merge yet", lambda: has(tree("merge", "fix/total", status=1), "already has everything"))

    # Work that is nowhere else is safe.
    write("draft\n", "new.txt", folder)
    check("won't merge what isn't committed", lambda: has(tree("merge", "fix/total", status=1), "1 changed file", "commit first"))
    check("won't remove it either", lambda: has(tree("remove", "fix/total", status=1), "1 changed file", "--discard"))
    git("add", "-A", cwd=folder)
    git("commit", "-qm", "there", cwd=folder)
    check("won't remove a commit nobody has", lambda: has(tree("remove", "fix/total", status=1), "1 commit ", "--discard"))
    check("  and everything is still there", lambda: same((there("fix-total"), pane in panes(), "fix/total" in branches()), (True, True, True)))

    second = tree("new", "second", cwd=folder)
    check("one started from another goes back to the same place", lambda: same((listed()["second"]["base"], os.path.exists(os.path.join(trees, "second", "new.txt"))), ("main", False)))
    whir("close", second)
    tree("remove", "second")

    check("merges beside your own changes", lambda: same((tree("merge", cwd=folder), open(main + "/a.txt").read(), os.path.exists(main + "/new.txt")), ("merged 1 commit into main", "mine, not committed\n", True)))
    check("not from inside it", lambda: has(tree("remove", "fix/total", cwd=folder, status=1), "you are in it") and has(tree("remove", "fix/total", pane=pane, status=1), "you are in it"))
    whir("send", pane, "sleep 80", "--enter")
    time.sleep(1)
    check("not with a program in it", lambda: has(tree("remove", "fix/total", status=1), "sleep is still running", pane))
    whir("key", pane, "ctrl-c")
    whir("wait", pane)
    tree("remove", "fix/total")
    check("merged, it goes with its branch and its pane", lambda: same((there("fix-total"), "fix/total" in branches(), pane in panes()), (False, False, False)))

    # A conflict is found before anything is touched.
    git("checkout", "-q", "a.txt")
    tree("new", "clash")
    commit("theirs\n", root=os.path.join(trees, "clash"))
    commit("ours\n")
    before = git("rev-parse", "HEAD")
    check("a conflict is refused", lambda: has(tree("merge", "clash", status=1), "conflicts with main"))
    check("  with your files untouched", lambda: same((git("rev-parse", "HEAD"), git("status", "--porcelain"), open(main + "/a.txt").read()), (before, "", "ours\n")))
    write("in the way\n", "b.txt")
    commit("b\n", "b.txt", os.path.join(trees, "clash"))
    git("reset", "-q", "--hard", "HEAD~1", cwd=os.path.join(trees, "clash"))
    git("reset", "-q", "--hard", "main", cwd=os.path.join(trees, "clash"))
    commit("b\n", "b.txt", os.path.join(trees, "clash"))
    check("a file of yours in the way stops it", lambda: has(tree("merge", "clash", status=1), "b.txt") and same(open(main + "/b.txt").read(), "in the way\n"))
    for each in listed()["clash"]["panes"]:
        whir("wait", each)
    tree("remove", "clash", "--discard")
    check("thrown away when told to", lambda: same((there("clash"), "clash" in branches()), (False, False)))

    # One that Whir didn't make keeps its branch.
    own = os.path.join(HOME, "own")
    git("worktree", "add", "-q", "-b", "release", own)
    commit("kept\n", "c.txt", own)
    tree("remove", "release")
    check("a branch of your own is kept", lambda: same((os.path.exists(own), "release" in branches()), (False, True)))
    check("the project itself isn't a worktree", lambda: has(tree("remove", "main", status=1, pane="p1"), "you are in it") and has(tree("merge", "main", status=1), "project itself"))
    check("and nothing is left over", lambda: same((listed(), git("config", "--get-regexp", "whir-base", ok=False)), ({}, "")))


def boxes():
    # Only what needs no VM: running one takes a Mac with Apple silicon and a download.
    check("no boxes to begin with", lambda: same(whir("box"), ""))
    check("kernels to choose from, one for new boxes", lambda: has(whir("box", "kernels"), "kata-4.5", "(new boxes)", "kata-3.17"))
    check("a box name is checked", lambda: has(whir("box", "new", "Not_A_Name", status=2), "isn't a box name"))
    check("a pane on a box there isn't", lambda: has(whir("split", "--box", "nope", pane="p1", status=1), "there is no box nope"))


def updates(site):
    def ask(body, how="check", status=200):
        UPDATE.update(status=status, body=body if isinstance(body, bytes) else json.dumps(body).encode())
        return whir("updates", how)

    check("no news yet", lambda: same(whir("updates"), "available: none, problem: none, checked: false"))
    none = "available: none, problem: none, checked: true"
    doubt = "doesn\u2019t understand"
    check("a web page in place of an answer", lambda: has(ask(b"<html>Sign in to Wi-Fi</html>"), doubt, "checked: false"))
    check("a missing page", lambda: has(ask({"version": "9.9"}, status=404), doubt, "available: none"))
    check("an endless one", lambda: has(ask(b'{"version": "9.9"}' + b" " * 70000), doubt, "available: none"))
    for odd in ("9.9; rm", "<b>9.9</b>", "99999.1", "9", "v9.9", "", "9.9\n", "\u0669.\u0669", 9.9, None):
        check(f"  or {odd!r}", lambda: has(ask({"version": odd}), doubt, "available: none"))
    check("the same version", lambda: same(ask({"version": "0.2"}), none))
    check("  written longer", lambda: same(ask({"version": "0.2.0"}), none))
    check("an older one", lambda: same(ask({"version": "0.1.9"}), none))
    check("a newer one", lambda: has(ask({"version": "0.2.1", "url": "http://evil.example"}), "available: 0.2.1, problem: none"))
    check("  counted, not spelled", lambda: has(ask({"version": "0.10"}), "available: 0.10,"))
    check("  says nothing about this Mac", lambda: same([HEADERS[0].get("User-Agent"), HEADERS[0].get("Accept-Language"), HEADERS[0].get("Cookie")], ["Jet", "en", None]))
    check("  is kept when the next check fails", lambda: has(ask(b"", status=500), "available: 0.10", doubt))
    VISITS.clear()
    check("not asked again the same day", lambda: has(ask({"version": "0.11"}, "due"), "available: 0.10,") and same(VISITS, []))


def background(site):
    tasks = lambda: {t["pane"]: t for t in json.loads(whir("bg", "--json"))}  # noqa: E731
    whir("sidebar"), whir("sidebar")
    check("nothing in the background", lambda: same((whir("bg"), tasks()), ("", {})))
    folder = os.path.realpath(tempfile.mkdtemp(dir=HOME))
    onscreen = [p for p, v in panes().items()]
    good = whir("bg", "--", "echo out-of-sight; pwd; sleep 1", pane="p1", cwd=folder)
    bad = whir("bg", "--name", "the  bad\none", "--", "sh", "-c", "sleep 1; echo 'two  words'; exit 3", pane="p1")
    check("starts and says its name", lambda: same((good[0], bad[0], good in onscreen), ("p", "p", False)))
    check("  is running", lambda: same([tasks()[p]["state"] for p in (good, bad)], ["running", "running"]))
    check("  is listed with the panes", lambda: has(whir("list"), "background", good, bad))
    check("  in the same shape", lambda: same(panes()[good]["command"], "echo out-of-sight; pwd; sleep 1"))
    check("  can be waited for", lambda: same((whir("wait", good), whir("wait", bad)), ("finished: exit code 0", "failed: exit code 3")))
    check("  and read", lambda: has(whir("read", good), "out-of-sight", folder))
    check("  with its words kept apart", lambda: has(whir("read", bad), "two  words"))
    time.sleep(0.8)
    check("  says how it ended", lambda: same([(tasks()[p]["state"], tasks()[p].get("exitCode")) for p in (good, bad)], [("finished", 0), ("failed", 3)]))
    check("  in words too", lambda: has(whir("bg"), f"{bad}  failed: exit code 3", "the bad one"))
    check("  shows itself", lambda: True if os.path.getsize(whir("screenshot", good, os.path.join(HOME, "bg.png"))) > 1000 else "empty")
    whir("close", good), whir("close", bad)
    check("closing forgets it", lambda: same((tasks(), set(panes())), ({}, set(onscreen))))

    plain = whir("bg", "sleep", "30")
    check("plain words need no dashes", lambda: same(tasks()[plain]["command"], "sleep 30"))
    check("  but an option among them does", lambda: has(whir("bg", "npm", "run", "x", "--watch", status=2), "jet bg -- "))
    check("  even one of ours", lambda: has(whir("bg", "npm", "audit", "--json", status=2), "jet bg -- "))
    check("nothing to run", lambda: has(whir("bg", "--", " ", status=2), "say what to run"))
    check("a folder that isn't there", lambda: has(whir("bg", "--cwd", "/nope", "--", "ls", status=1), "no folder"))
    # Pressed any sooner, it stops the typing and not the program.
    for _ in range(100):
        if any(pane.get("program") == "sleep" for space in json.loads(whir("list", "--json")) for session in space["sessions"]
               for pane in session["panes"] if pane["id"] == plain): break
        time.sleep(0.05)
    whir("key", plain, "ctrl-c")
    check("can be typed to", lambda: has(whir("wait", plain), "exit code 130"))
    time.sleep(0.8)
    whir("send", plain, "sleep 40", "--enter")
    time.sleep(2.5)
    check("  and started again", lambda: same(tasks()[plain]["state"], "running"))

    # On screen, put away, and stopped.
    whir("focus", plain)
    time.sleep(0.6)
    check("opens beside you", lambda: same((panes()[plain]["focused"], "background" in whir("list"), tasks()[plain]["state"]), (True, False, "running")))
    pid = whir("send", "p1", "true", "--enter") or panes()[plain]["program"]
    check("  still the same program", lambda: same(pid, "sleep"))
    whir("develop-close")
    check("closing its pane puts it away", lambda: same((tasks()[plain]["state"], "background" in whir("list")), ("running", True)))
    whir("focus", plain)
    time.sleep(0.6)
    whir("key", plain, "ctrl-c")
    whir("wait", plain)
    time.sleep(0.8)
    whir("develop-close")
    check("  unless it has finished", lambda: same((tasks(), plain in panes()), ({}, False)))

    # From inside one.
    inner = whir("bg", "--", "whir split -- echo from-the-dark; whir bg -- sleep 31; sleep 2")
    time.sleep(3)
    check("what a task opens is on screen", lambda: True if any("from-the-dark" in whir("read", p) for p, v in panes().items() if v["kind"] == "terminal" and p not in (inner, *onscreen) and p not in tasks()) else whir("list"))
    check("  and what it starts is its own", lambda: same(len(tasks()), 2))
    for pane in [p for p in panes() if p not in onscreen]:
        whir("close", pane)
    agent = whir("bg", "--", "printf '\\033]7501;state=blocked:app=sim:msg=TWF5IEk=\\033\\\\'; sleep 60")
    time.sleep(1.5)
    check("an agent that asks is waiting", lambda: same((tasks()[agent]["state"], tasks()[agent].get("message")), ("waiting", "May I")))
    check("  and can be gone to", lambda: same((whir("focus", "waiting"), panes()[agent]["focused"]), (agent, True)))
    whir("close", agent)
    many = [whir("bg", "--", "true") for _ in range(13)]
    time.sleep(3.5)
    check("old finished ones make way", lambda: same((len(tasks()), set(tasks()) <= set(many)), (10, True)))
    for pane in tasks():
        whir("close", pane)
    check("and nothing is left", lambda: same((tasks(), set(panes())), ({}, set(onscreen))))


def supervising():
    """Logs, following along, and waiting for whichever is first."""
    out = lambda pane: open(whir("log", pane)).read()  # noqa: E731
    noisy = whir("bg", "--name", "noisy", "--", r"""printf '\033[31mred\033[0m caf\303\251\n'; for i in 1 2 3; do printf "\r$i of 3"; sleep 0.3; done; printf '\nno newline'""", pane="p1")
    slow = whir("bg", "--", "sleep 2.5; exit_with() { return $1 }; exit_with 4", pane="p1")
    check("the first to end comes first", lambda: same(whir("wait", "--any", pane="p1"), f"{noisy} finished: exit code 0"))
    check("  then the next, once each", lambda: same(whir("wait", "--any", pane="p1"), f"{slow} failed: exit code 4"))
    check("  then nothing", lambda: has(whir("wait", "--any", pane="p1", status=1), "nothing more to wait for"))
    check("  and named ones again", lambda: same(whir("wait", slow, noisy, "--any"), f"{slow} failed: exit code 4"))
    check("several need --any", lambda: has(whir("wait", slow, noisy, status=2), "--any"))
    check("a log is only what it printed", lambda: same(out(noisy), "red café\n3 of 3\nno newline\n"))
    path = whir("log", noisy)
    check("  for you alone", lambda: same([oct(os.stat(p).st_mode & 0o777) for p in (path, os.path.dirname(path))], ["0o600", "0o700"]))
    check("  is in the JSON", lambda: same({t["pane"]: t.get("logPath") for t in json.loads(whir("bg", "--json"))}[noisy], path))
    whir("close", noisy)
    check("  outlives its task", lambda: same(whir("log", noisy), path))

    ticks = whir("bg", "--", "echo one; sleep 1; printf 'half'; sleep 1; echo ' whole'; sleep 1; false")
    time.sleep(0.7)
    start = time.time()
    seen = whir("follow", ticks, "--lines", "0")
    check("follow prints what is new, and ends with it", lambda: same((seen.splitlines()[-1], "one" in seen.splitlines(), time.time() - start < 8), ("half whole", False, True)))
    server = whir("bg", "--", "while true; do echo tick; sleep 0.2; done")
    time.sleep(0.8)
    check("  or when the time is up", lambda: has(whir("follow", server, "--timeout", "1", status=3), "tick\ntick", "still going"))
    for pane in (slow, ticks, server):
        whir("close", pane)
    many = [whir("bg", "--", f"true {n}", pane="p1") for n in range(13)]
    time.sleep(3.5)
    told = {whir("wait", "--any", pane="p1").split()[0] for _ in many}
    check("none of many is missed", lambda: same(told, set(many)))
    for pane in json.loads(whir("bg", "--json")):
        whir("close", pane["pane"])


def documents(site):
    folder = os.path.join(HOME, "docs")
    os.makedirs(os.path.join(folder, "sub"))
    plan, two = os.path.join(folder, "plan.md"), os.path.join(folder, "sub", "two.md")

    def write(path, text):
        with open(path, "w") as file:
            file.write(text.replace("SITE", site))

    write(plan, DOCUMENT)
    write(two, "# Two\n\n" + "filler\n\n" * 80 + "## Part B\n\nend\n\n" + "more\n\n" * 80)
    with open(os.path.join(folder, "dot.png"), "wb") as file:
        file.write(base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))

    page = whir("open", "plan.md", cwd=folder, pane="p1")
    look = lambda code, pane=None: whir("document", pane or page, code)
    html = lambda: look("reader.html()")

    def until(test):
        for _ in range(50):
            if test():
                return True
            time.sleep(0.1)
        return f"not in time: {html()[:800]}"

    check("open a document", lambda: has(html(), '<h1 id="the-plan">The plan</h1>', "<em>words</em>", "language-yaml", '<div class="wide"><table>'))
    check("  beside you, without the keyboard", lambda: same([panes()["p1"]["focused"], panes()[page]["kind"], panes()[page]["file"]], [True, "document", os.path.realpath(plan) if panes()[page]["file"].startswith("/private") else plan]))
    check("  code has colours", lambda: has(html(), 'hljs-keyword">let', 'hljs-comment">// note'))
    check("  tasks, callouts and repeated headings", lambda: has(html(), 'class="task"', 'class="warning"><strong>Warning</strong>', 'id="same-name"', 'id="same-name-1"'))
    check("  a picture on this Mac shows", lambda: until(lambda: look("document.querySelector('img').naturalWidth") == "1"))
    check("  one on the web is a link", lambda: has(html(), f'href="http://{site}/leak-picture"', ">away</a>") if html().count("<img") == 1 else html())
    check("open it again: the same pane", lambda: same(whir("open", plan, pane="p1"), page))

    long = "# Long\n\n" + "".join(f"Paragraph {n}\n\n" for n in range(200))
    write(plan, long)
    check("follows the file", lambda: until(lambda: "Paragraph 199" in html()))
    look("document.documentElement.style.scrollBehavior = 'auto', scrollTo(0, 3000), 1")
    top = "[...document.querySelectorAll('article > *')].find(x => x.getBoundingClientRect().bottom > 0)"
    before = look(f"{top}.textContent + ' ' + Math.round({top}.getBoundingClientRect().top)")
    write(plan, long.replace("# Long", "# Long\n\nNew words at the top, pushing the rest down.\n\n- one\n- two"))
    check("  and shows the change", lambda: until(lambda: "New words" in html()))
    check("  without losing your place", lambda: same(look(f"{top}.textContent + ' ' + Math.round({top}.getBoundingClientRect().top)"), before))
    check("  replacing only what changed", lambda: same(look("document.querySelectorAll('.changed').length"), "2"))
    write(plan + ".new", "# Replaced")
    os.replace(plan + ".new", plan)
    check("  also when it is replaced", lambda: until(lambda: "Replaced" in html()))
    os.remove(plan)
    check("says when it is deleted", lambda: until(lambda: panes()[page]["state"] == "failed"))
    check("  and keeps the words", lambda: has(html(), "Replaced"))
    write(plan, DOCUMENT)
    check("  until it is back", lambda: until(lambda: panes()[page]["state"] == "idle" and "The plan" in html()))
    write(plan, "")
    time.sleep(1.5)
    write(plan, DOCUMENT)
    check("an empty file is fine", lambda: until(lambda: "The plan" in html()))

    write(os.path.join(folder, "bad.md"), HOSTILE)
    VISITS.clear()
    bad = whir("open", "bad.md", cwd=folder, pane="p1")
    time.sleep(1.5)
    check("a hostile document reaches nothing", lambda: same(VISITS, []))
    write(os.path.join(folder, "twisted.md"), TWISTED)
    twisted = whir("open", "twisted.md", cwd=folder, pane="p1")
    time.sleep(1)
    check("  nor does a twisted one", lambda: same([VISITS, look("document.querySelectorAll('article :is(math, svg, style, form, textarea, [onerror])').length", twisted)], [[], "0"]))
    whir("close", twisted)
    shown = look("reader.html()", bad)
    check("  and keeps no code", lambda: True if not [w for w in (
        "onerror", "onclick", "<iframe", "<svg", "<style", "<meta", "<link", "<base", "<form", "<button", "<video", "style=",
        'id="over"', "hljs\">Div", 'href="javascript', 'href="data', 'href="x-apple', 'href="tel') if w in shown.split("<pre>")[0]] else shown)
    check("  only its words", lambda: has(shown, "Title", "Div words", "<summary>More</summary>", "Inside", "<a>js</a>", "<a>data</a>", "<a>odd</a>", "leak-code"))
    check("  and no file but a picture", lambda: same(look("[...document.images].filter(x => x.naturalWidth).length", bad), "0"))
    check("  nor can it run any", lambda: same(look("document.title", bad), ""))
    whir("close", bad)

    write(plan, "[line](main.swift:12) [site](example.com) [folder](/tmp)")
    check("a line in a file is a link to it", lambda: until(lambda: "docs/main.swift:12" in look("document.querySelector('a').href")))
    with open(os.path.join(folder, "note.txt"), "w") as file:
        file.write("hi")
    note = whir("open", "note.txt", cwd=folder, pane="p1")
    check("any text file", lambda: same(look("document.querySelector('.line').textContent", note), "hi"))
    whir("close", note)
    picture = whir("open", "dot.png", cwd=folder, pane="p1")
    check("a picture", lambda: until(lambda: look("document.querySelector('img').naturalWidth", picture) == "1"))
    whir("close", picture)
    with open(os.path.join(folder, "blob"), "wb") as file:
        file.write(bytes(100))
    check("not one that isn't text", lambda: has(whir("open", "blob", cwd=folder, status=1), "isn't text"))
    check("no such file", lambda: has(whir("open", "nope.md", cwd=folder, status=1), "there is no file"))
    check("a web address", lambda: has(whir("open", "localhost:3000", status=1), "jet browser open"))
    check("can't be typed in", lambda: has(whir("send", page, "hi", status=1), "can't be typed in"))
    check("or read here", lambda: has(whir("read", page, status=1), "plan.md"))
    check("or driven", lambda: has(whir("browser", "click", page, "a", status=1), "is a document"))
    check("picture of a document", lambda: os.path.getsize(whir("screenshot", page, "doc.png", cwd=HOME)) > 5000 or "blank?")
    whir("close", page)


def run(site):
    check("only you can use the socket", lambda: same(oct(os.stat(SOCKET).st_mode & 0o777), "0o600"))
    check("one pane to begin with", lambda: same(list(panes()), ["p1"]))
    check("waits for a fresh shell", lambda: same(whir("wait", "p1"), "idle"))

    # Panes
    check("split prints a name", lambda: same(whir("split", "right", "--cwd", "/usr", pane="p1"), "p2"))
    whir("wait", "p2")
    check("in the folder asked for", lambda: same(panes()["p2"]["directory"], "/usr"))
    check("without taking the keyboard", lambda: same([panes()[p]["focused"] for p in ("p1", "p2")], [True, False]))
    whir("send", "p2", "echo one$((1+1))three; pwd", "--enter")
    check("send and read", lambda: has(whir("wait", "p2") + whir("read", "p2"), "finished: exit code 0", "one2three", "/usr"))
    whir("send", "p2", "sh -c 'exit 3'", "--enter")
    check("says how a command failed", lambda: same(whir("wait", "p2"), "failed: exit code 3"))
    check("and in numbers", lambda: same(json.loads(whir("wait", "p2", "--json")), {"pane": "p2", "state": "failed", "exitCode": 3, "message": "exit code 3"}))
    whir("send", "p2", 'echo "<$ZDOTDIR|$WHIR_ZDOTDIR>"', "--enter")
    whir("wait", "p2")
    check("leaves the shell's own setup alone", lambda: has(whir("read", "p2"), f"\n<{os.environ.get('ZDOTDIR', '')}|>"))
    whir("send", "p2", "echo $WHIR_PANE; whir list --json | grep -c '\"id\"'; which whir", "--enter")
    time.sleep(0.5)
    whir("wait", "p2")
    check("a pane knows its name and has the command", lambda: has(whir("read", "p2"), "\np2\n", "/bin/whir"))
    whir("send", "p2", "cat > /dev/null", "--enter")
    time.sleep(0.5)
    check("a program that says nothing is running", lambda: same(panes()["p2"]["state"], "running"))
    check("wait runs out with its own code", lambda: has(whir("wait", "p2", "--timeout", "1", status=3), "nothing after 1 s"))
    whir("key", "p2", "ctrl-c")
    check("ctrl-c ends it", lambda: same(whir("wait", "p2", "--timeout", "5"), "failed: exit code 130"))
    whir("send", "p2", "-", "--enter", stdin="printf '%s|' a b\nprintf 'second\\n'")
    time.sleep(0.5)
    check("several lines from a pipe", lambda: has(whir("read", "p2"), "a|b|second"))
    whir("send", "p2", "clear; seq 1 400", "--enter")
    time.sleep(0.6)
    short = whir("split", pane="p1")
    whir("send", short, "clear; echo one; echo two; echo three", "--enter")
    check("the last lines, above an empty screen", lambda: whir("wait", short) and has(whir("read", short, "--lines", "4"), "two", "three"))
    whir("close", short)
    check("only what the last command printed", lambda: same(whir("read", "p2", "--last"), "\n".join(map(str, range(1, 401)))))
    whir("send", "p2", "echo 'é  b'; false", "--enter")
    whir("wait", "p2")
    check("  with the command and how it ended", lambda: same({k: v for k, v in json.loads(whir("read", "p2", "--last", "--json")).items() if k != "pane"}, {"text": "é  b", "command": "echo 'é  b'; false", "exitCode": 1}))
    check("  and not with --lines", lambda: has(whir("read", "p2", "--last", "--lines", "4", status=2), "can't go with"))
    check("reads further back", lambda: has("\n" + whir("read", "p2", "--lines", "500"), "\n1\n2\n", "\n400"))
    check("and only the screen otherwise", lambda: "\n100\n" not in whir("read", "p2") or "too much")
    whir("send", "p2", "sleep 1.5; echo re''ady", "--enter")
    check("wait for text", lambda: same(whir("wait", "p2", "--text", "ready", "--timeout", "6").split(":")[0], "finished"))
    whir("send", "p2", "printf '\\033[?1049h'; echo fu''ll; sleep 2; printf '\\033[?1049l'", "--enter")
    whir("wait", "p2", "--text", "full")
    noted = lambda *words: subprocess.run([WHIR, "read", "p2", *words], env={**os.environ, "WHIR_SOCKET": SOCKET}, capture_output=True, text=True).stderr
    check("says when there is no more to read", lambda: has(noted("--all"), "keeps no history") is True and noted() == "" or (noted("--all"), noted()))
    whir("wait", "p2")

    third = whir("split", "down", "--pane", "p2", "--", "sh", "-c", "echo 'a  b' $0; sleep 1")
    check("runs a command, words intact", lambda: has(whir("wait", third) + whir("read", third), "finished", "a  b sh"))
    hidden = whir("new", "--new-workspace", "quiet", "--", "echo behind; stty size")
    whir("wait", hidden)
    check("a session in the background runs at a real size", lambda: (
        has(whir("read", hidden), "behind") is True and int(whir("read", hidden).split("behind\n")[-1].split()[1]) > 100
    ) or whir("read", hidden))
    check("and you keep your place", lambda: same(panes()["p1"]["focused"], True))
    whir("resize", third, "30%")
    check("resize", lambda: has(whir("frames"), "panel="))
    whir("focus", hidden)
    check("focus shows it", lambda: same(panes()[hidden]["focused"], True))
    whir("focus", "p1")

    # Left to itself, every pane stays big enough to use
    whir("new", "--new-workspace", "crowd")
    crowd = list(panes())[-1]
    opened = [whir("split", pane=crowd) for _ in range(3)] + [whir("browser", "open", pane=crowd)]
    time.sleep(0.6)
    for pane in opened[:3]:
        whir("wait", pane)
    sizes = {}
    for pane in [crowd, *opened[:3]]:
        whir("send", pane, "clear; stty size", "--enter")
        whir("wait", pane)
        sizes[pane] = [int(n) for n in whir("read", pane).split("stty size")[-1].split()[:2]]
    check("new panes go where there is room", lambda: all(cols >= 50 for _, cols in sizes.values()) or sizes)
    check("and not at the cost of the one asking", lambda: sizes[crowd][0] >= 15 or sizes)
    quick = whir("split", "down", pane=crowd)
    whir("resize", quick, "70%")
    time.sleep(0.6)
    shot = os.path.join(HOME, "crowd.png")
    whir("focus", crowd)
    whir("shot", shot)
    for pane in [quick, *opened, crowd]:
        whir("close", pane)
    whir("focus", "p1")

    # An agent that reports its state
    report = lambda state, text: f"printf '\\033]7501;state={state}:app=sim:msg={base64.b64encode(text.encode()).decode()}\\033\\\\'"
    agent = whir("new", "--", "sh", "-c", f"{report('working', 'Thinking')}; sleep 4; {report('blocked', 'Allow it?')}; cat")
    check("wait for an agent to start", lambda: wait_until(lambda: panes()[agent]["state"] == "working"))
    check("and what it says it is doing", lambda: same(panes()[agent].get("message"), "Thinking"))
    check("wait ends when it asks", lambda: same(whir("wait", agent, "--timeout", "8"), "waiting: Allow it?"))
    check("go to it", lambda: same(whir("focus", "waiting"), agent))
    whir("close", agent)
    whir("focus", "p1")

    # Mistakes
    check("unknown pane", lambda: has(whir("read", "p99", status=1), "no pane p99"))
    check("unknown command", lambda: has(whir("dance", status=2), "no command called 'dance'"))
    check("unknown option", lambda: has(whir("split", "--sideways", status=2), "--sideways"))
    check("text that looks like an option", lambda: has(whir("send", "p2", "--enterr", status=2), "--enterr"))

    waiter = threading.Thread(target=lambda: results.append(whir("wait", third, "--exit")))
    results = []
    waiter.start()
    time.sleep(0.4)
    whir("close", third)
    waiter.join(5)
    check("wait for a pane to close", lambda: same(results, ["closed"]))

    # Browser
    opened = whir("browser", "open", site, pane="p1").split("\n")
    page = opened[0]
    check("open prints name, title and address", lambda: same(opened[1:], ["Shop", f"http://{site}/"]))
    outline = whir("browser", "snapshot", page)
    print(outline)
    check("outline", lambda: has(
        outline, 'navigation "Main"', 'link "Second page" -> /two', 'heading "Welcome back"', "Plain bold words.",
        'textbox "Your name" value="old"', "value=(hidden)", 'combobox "Country"', 'checkbox "I agree"', 'button "Send"',
        'clickable "Card"', "Item | Price", "Tea | 3", 'button "Inside"', 'button "Shadow"', 'button "Off" disabled', "The end"))
    check("leaves out what can't be seen", lambda: ("Ghost" not in outline and "hunter2" not in outline) or outline)

    def ref(name, text=None):
        line = next(l for l in (text or outline).split("\n") if f'"{name}"' in l and "[" in l)
        return line.split("[")[1].split("]")[0]

    whir("browser", "fill", page, ref("Your name"), "Ada Lovelace")
    whir("browser", "select", page, ref("Country"), "France")
    whir("browser", "click", page, ref("I agree"))
    whir("browser", "click", page, ref("Send"))
    check("fill in a form", lambda: same(whir("browser", "text", page, "#done"), "sent Ada Lovelace fr true"))
    check("clickable div, pane left out", lambda: has(whir("browser", "click", ref("Card"), "--snapshot", pane="p1"), "card false"))
    whir("browser", "fill", page, "#notes", "final words")
    check("a page can't take the keyboard", lambda: same([panes()[p]["focused"] for p in ("p1", page)], [True, False]))
    check("rich text", lambda: same(whir("browser", "text", page, "#notes"), "final words"))
    whir("browser", "click", page, "#who")
    whir("browser", "press", page, "cmd-a")
    whir("browser", "type", page, "Grace")
    whir("browser", "press", page, "x")
    check("real key presses", lambda: same(json.loads(whir("browser", "eval", page, "[who.value, window.lastKey]")), ["Gracex", "x true"]))
    whir("browser", "press", page, "enter")
    check("return submits", lambda: has(whir("browser", "text", page, "#done"), "sent Gracex"))
    check("not for real keys either", lambda: same(panes()["p1"]["focused"], True))
    check("a question is answered no", lambda: has(whir("browser", "click", page, "#ask"), "Delete it? (answered no)"))
    check("  and the page heard it", lambda: same(whir("browser", "text", page, "#log"), "asked false"))
    whir("browser", "click", page, "#ask", "--accept")
    check("or yes", lambda: same(whir("browser", "text", page, "#log"), "asked true"))
    whir("browser", "click", page, "#late")
    check("wait for text on the page", lambda: whir("browser", "wait", page, "--text", "Saved", "--timeout", "5") and True)
    check("several steps in one", lambda: has(whir("browser", "do", page, "fill", "#who", "Hopper, Grace", ",", "click", "#late", ",", "wait", "--text", "Saved"), "Shop"))
    check("  each one done", lambda: same(whir("browser", "eval", page, "who.value"), "Hopper, Grace"))
    check("  stops at the one that fails", lambda: has(whir("browser", "do", page, "click", "#off", ",", "fill", "#who", "no", status=1), "step 1 (click #off)", "disabled") and same(whir("browser", "eval", page, "who.value"), "Hopper, Grace"))
    check("  and is read before it starts", lambda: has(whir("browser", "do", page, "fill", "#who", "no", ",", "dance", status=2), "step 2") and same(whir("browser", "eval", page, "who.value"), "Hopper, Grace"))
    whir("browser", "eval", page, "log.textContent = 'before'; window.tick = setInterval(() => { late.textContent = 'Save ' + Date.now() }, 100)")
    check("waits for a change, not a clock", lambda: has(whir("browser", "wait", page, "--change", "--timeout", "1", status=3), "nothing after 1 s"))
    whir("browser", "eval", page, "clearInterval(window.tick)")
    check("  or one element's, numbers and all", lambda: whir("browser", "eval", page, "setTimeout(() => log.textContent = '2', 500)") is not None and whir("browser", "wait", page, "--change", "#log", "--timeout", "5") and same(whir("browser", "text", page, "#log"), "2"))
    check("  and in one go, even a change made at once", lambda: has(whir("browser", "do", page, "click", "#late", ",", "wait", "--change", "#log", "--timeout", "5"), "Shop") and same(whir("browser", "text", page, "#log"), "Saved"))
    whir("browser", "eval", page, "go.onclick = () => log.textContent = 'at once'")
    check("  already there when the click returns", lambda: whir("browser", "do", page, "click", "#go", ",", "wait", "--change", "#log", "--timeout", "3") and same(whir("browser", "text", page, "#log"), "at once"))
    check("an error says what, where and what next", lambda: has(whir("browser", "click", page, "#nothing-here", status=1), "jet: nothing matches", "page: ", "try: `jet browser snapshot"))
    check("  and in parts for a program", lambda: (lambda said: same((said["step"], "#nothing-here" in said["error"], said["try"].startswith("`jet browser snapshot")), (1, True, True)))(json.loads(whir("browser", "do", page, "click", "#nothing-here", "--json", status=1).split("\njet:")[0])))
    check("  a wait names what never came", lambda: has(whir("browser", "wait", page, "--text", "never ever", "--timeout", "1", status=3), '"never ever" never appeared'))
    check("covered", lambda: has(whir("browser", "click", page, "#under", status=1), "covered by div#veil"))
    check("disabled", lambda: has(whir("browser", "click", page, "#off", status=1), "disabled"))
    check("hidden", lambda: has(whir("browser", "click", page, "#ghost", status=1), "hidden"))
    check("ambiguous", lambda: has(whir("browser", "click", page, "button", status=1), "matches"))
    check("console", lambda: has(whir("browser", "console", page), 'log: hello {"a":1}', "error: bad", "boom"))
    check("eval an expression", lambda: same(whir("browser", "eval", page, "document.title"), "Shop"))
    check("eval statements", lambda: same(whir("browser", "eval", page, "const a = 2; return {b: a * 3}"), '{"b":6}'))
    check("eval waits for a promise", lambda: same(whir("browser", "eval", page, "new Promise(r => setTimeout(() => r(5), 200))"), "5"))
    check("eval error", lambda: has(whir("browser", "eval", page, "nope.x", status=1), "nope"))
    check("a page that never answers", lambda: has(whir("browser", "eval", page, "window.stuck = new Promise(() => {})", "--timeout", "1", status=3), "1 s"))
    check("or never could", lambda: has(whir("browser", "eval", page, "new Promise(() => {})", "--timeout", "1", status=3), "jet: "))
    check("the page can't see our tools", lambda: same(whir("browser", "eval", page, "typeof whir"), "undefined"))
    check("scroll", lambda: has(whir("browser", "scroll", page, "bottom"), "100%"))

    old = ref("Second page")
    check("follow a link", lambda: same(whir("browser", "click", page, old), f"Second\nhttp://{site}/two"))
    check("an old ref is refused", lambda: has(whir("browser", "click", page, old, status=1), "new snapshot"))
    check("a menu isn't named after its choices", lambda: has(whir("browser", "snapshot", page), 'combobox "Size" value="Small"'))
    check("each page has its own console", lambda: same(whir("browser", "console", page), ""))
    check("refs are never reused", lambda: (ref("Close me", whir("browser", "snapshot", page)) not in outline) or "reused")
    check("back", lambda: has(whir("browser", "back", page), "Shop"))
    check("waits for a slow page", lambda: has(whir("browser", "goto", page, site + "/slow"), "Other"))
    hole = "document.body.insertAdjacentHTML('beforeend', '<ins class=adsbygoogle style=display:block>Buy now</ins>'); return getComputedStyle(document.querySelector('ins.adsbygoogle')).display"
    check("ads are blocked to begin with", lambda: has(whir("browser", "ads", page), "blocked") and same(whir("browser", "eval", page, hole), "none"))
    check("  and can be let through", lambda: has(whir("browser", "ads", page, "off"), "allowed") and same(whir("browser", "eval", page, hole), "block"))
    check("  and blocked again", lambda: has(whir("browser", "ads", page, "on"), "blocked") and same(whir("browser", "eval", page, hole), "none"))
    whir("browser", "goto", page, site)
    before = set(panes())
    whir("browser", "click", page, "#pop")
    time.sleep(1)
    fresh = set(panes()) - before
    check("a link to a new window opens a pane", lambda: same([panes()[p]["title"] for p in fresh], ["Second"]))
    for each in fresh:
        whir("browser", "click", each, "button", status=None)
        time.sleep(0.6)
        check("and the page can close it", lambda: each not in panes() or "still open")
    check("nothing there", lambda: has(whir("browser", "goto", page, "127.0.0.1:59999", status=1), "127.0.0.1:59999"))
    with open(os.path.join(HOME, "local.html"), "w") as file:
        file.write("<title>Local</title><p>from disk")
    check("a file in the folder you are in", lambda: has(whir("browser", "goto", page, "local.html", cwd=HOME), "Local"))
    check("not an address", lambda: has(whir("browser", "goto", page, "what is this", status=2), "not an address"))
    whir("browser", "goto", page, site)
    check("picture of a page", lambda: size(whir("screenshot", page, "page.png", cwd=HOME)))
    check("picture of a terminal", lambda: size(whir("screenshot", "p2", "term.png", cwd=HOME)))

    # A page nobody is looking at has to work just the same.
    whir("focus", hidden)
    time.sleep(0.5)
    check("works in the background", lambda: has(whir("browser", "click", page, "#card", "--snapshot"), "card"))
    check("and its timers run", lambda: whir("browser", "click", page, "#late") and whir("browser", "wait", page, "--text", "Saved", "--timeout", "4") and True)
    check("and keys", lambda: whir("browser", "click", page, "#who") and whir("browser", "press", page, "z") and has(whir("browser", "eval", page, "who.value"), "z"))
    check("and its picture isn't blank", lambda: size(whir("screenshot", page, "hidden.png", cwd=HOME)))
    whir("focus", "p1")
    whir("shot", "window.png", cwd=HOME)

    for each in [p for p in panes() if p != "p1"]:
        whir("close", each)
    updates(site)
    background(site)
    supervising()
    documents(site)
    projects(site)
    worktrees()
    boxes()
    whir("close", "p1")
    check("the last pane can close", lambda: same((panes(), "jet" in whir("list")), ({}, True)))
    check("  leaving nowhere to split", lambda: has(whir("split", status=1), "jet new"))
    fresh = whir("new", "--cwd", "/usr")
    check("  until something opens, in front", lambda: same((list(panes()), panes()[fresh]["focused"], panes()[fresh]["directory"]), ([fresh], True, "/usr")))
    whir("close", fresh)
    task = whir("bg", "--", "sleep 70")
    whir("focus", task)
    check("  or a task is gone to", lambda: same(panes()[task]["focused"], True))
    whir("close", task)
    check("  and ending it is no reason to quit", lambda: same(panes(), {}))
    print("pictures:", HOME)


def wait_until(test, limit=5):
    end = time.time() + limit
    while time.time() < end:
        if test():
            return True
        time.sleep(0.1)
    return "never happened"


def size(path):
    count = os.path.getsize(path)
    return True if count > 12000 else f"{path} is only {count} bytes"


if __name__ == "__main__":
    sys.exit(main())
