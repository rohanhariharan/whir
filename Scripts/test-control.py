#!/usr/bin/env python3
"""Drive a real Whir through its own commands and check what happens.

    swift build && Scripts/test-control.py [path to the whir binary]

It starts a copy with its own socket, behind your other windows, and serves its
own test pages, so nothing you have open is touched.
"""
import base64, http.server, json, os, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WHIR = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, ".build/debug/whir"))
HOME = tempfile.mkdtemp(prefix="whir-test-", dir="/tmp")
SOCKET = os.path.join(HOME, "control.sock")
failures = 0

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


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/slow":
            time.sleep(1)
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

    env = {k: v for k, v in os.environ.items() if not k.startswith("WHIR_")}
    env.update(WHIR_SOCKET=SOCKET, WHIR_BACKGROUND="1", SHELL="/bin/zsh")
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
    print(f"{failures} failed" if failures else "all passed")
    return 1 if failures else 0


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
    check("or never could", lambda: has(whir("browser", "eval", page, "new Promise(() => {})", "--timeout", "1", status=3), "whir: "))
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
    check("the last pane stays", lambda: has(whir("close", "p1", status=1), "quit Whir"))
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
