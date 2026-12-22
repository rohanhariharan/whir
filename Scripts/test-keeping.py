#!/usr/bin/env python3
"""Do terminals outlive the window, and come back exactly as they were?

    python3 Scripts/test-keeping.py <path to the whir binary>

Runs a copy in the background with its own socket, and quits and kills it over
and over. Nothing it starts is left running, and your own Whir isn't touched."""

import glob
import json
import os
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time

WHIR = os.path.abspath(sys.argv[1])
HOME = tempfile.mkdtemp(prefix="whir-keep-", dir="/tmp")
SOCKET = os.path.join(HOME, "control.sock")
SHELLS = os.path.join(HOME, "control.shells")
LAYOUT = os.path.join(HOME, "control.layout.json")
failures = 0
app = None


def check(name, question):
    global failures
    try:
        answer = question()
    except Exception as error:  # noqa: BLE001
        answer = f"{type(error).__name__}: {error}"
    if answer is True:
        print(f"ok    {name}", flush=True)
    else:
        failures += 1
        print(f"FAIL  {name}\n        {str(answer)[:700]}", flush=True)


def same(got, want):
    return True if got == want else f"got {got!r}, want {want!r}"


def until(question, seconds=8):
    end = time.time() + seconds
    while True:
        try:
            answer = question()
        except Exception as error:  # noqa: BLE001
            answer = repr(error)
        if answer is True or time.time() > end:
            return answer
        time.sleep(0.1)


# Run from a pane of Jet, these would point the tests at the window you are using.
for name in [n for n in os.environ if n.startswith("JET_") or n in ("WHIR_PANE", "WHIR_SOCKET")]:
    del os.environ[name]


def environment(**more):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("WHIR_", "JET_"))}
    env.update(WHIR_SOCKET=SOCKET, WHIR_BACKGROUND="1", WHIR_KEEP="1", SHELL="/bin/zsh", ZDOTDIR=HOME, **more)
    # Agents' own records, kept apart from yours.
    env.update(CLAUDE_CONFIG_DIR=os.path.join(HOME, "claude"), XDG_DATA_HOME=os.path.join(HOME, "data"))
    env["PATH"] = os.path.join(HOME, "bin") + ":" + env.get("PATH", "/usr/bin:/bin")
    return env


def whir(*words):
    result = subprocess.run([WHIR, *words], env=environment(), capture_output=True, text=True, timeout=40)
    if result.returncode:
        raise AssertionError(f"whir {' '.join(words)}: {result.stdout}{result.stderr}")
    return result.stdout.rstrip("\n")


def launch():
    global app
    app = subprocess.Popen([WHIR, "-NSQuitAlwaysKeepsWindows", "NO"], env=environment(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(100):
        if os.path.exists(SOCKET) and subprocess.run([WHIR, "list"], env=environment(), capture_output=True).returncode == 0:
            return time.sleep(0.6)
        time.sleep(0.1)
    sys.exit("the test copy never opened its socket")


def crash():
    app.send_signal(signal.SIGKILL)
    app.wait(5)


def leave(how):
    programs = whir("quit", how)
    app.wait(8)
    return programs


def keepers():
    out = subprocess.run(["pgrep", "-f", f"__keep {SHELLS}"], capture_output=True, text=True).stdout
    return sorted(int(pid) for pid in out.split())


def panes():
    return [p["id"] for w in json.loads(whir("list", "--json")) for s in w["sessions"] for p in s["panes"]]


def shape():
    """The layout, without what is allowed to change."""
    place = json.load(open(LAYOUT))
    place.pop("window", None)
    return place


def script(name, text):
    path = os.path.join(HOME, name)
    with open(path, "w") as file:
        file.write(text)
    return path


def dial(shell):
    line = socket.socket(socket.AF_UNIX)
    line.settimeout(4)
    line.connect(os.path.join(SHELLS, shell))
    return line


def frame(kind, payload=b""):
    if isinstance(payload, dict):
        payload = json.dumps(payload).encode()
    return struct.pack(">BI", kind, len(payload)) + payload


# Bytes that arrived behind the frame being waited for.
HEARD = {}


def hear(line, wanted, seconds=4):
    """The payload of the next frame of this kind."""
    end = time.time() + seconds
    while time.time() < end:
        data = HEARD.pop(line, b"")
        while len(data) >= 5 and len(data) >= 5 + struct.unpack(">I", data[1:5])[0]:
            kind, size = struct.unpack(">BI", data[:5])
            payload, data = data[5:5 + size], data[5 + size:]
            if kind == wanted:
                HEARD[line] = data
                return payload
        HEARD[line] = data + line.recv(1 << 16)
    return None


HELLO = {"cols": 90, "rows": 30, "cellWidth": 8, "cellHeight": 16, "keeps": True, "screenFormat": 0}


def direct():
    """Talk to a keeper without the app, as another version or a stranger might."""
    shell = json.load(open(LAYOUT))["workspaces"][0]["sessions"][0]["root"]
    while "pane" not in shell:
        shell = shell["halves"][0]
    shell = shell["pane"]["shell"]
    whir("send", "p1", "echo $((40+2))-marks", "--enter")
    time.sleep(0.8)
    crash()
    pids = keepers()
    for junk in (b"", b"\x01", b"hello there\n" * 50, frame(1, b"not json"), frame(1, {"cols": 1}), struct.pack(">BI", 2, 0xFFFFFFFF), frame(99, b"?"), frame(4)):
        line = dial(shell)
        line.sendall(junk)
        line.close()
    time.sleep(0.3)
    check("strangers talking nonsense change nothing", lambda: same(keepers(), pids))
    line = dial(shell)
    line.sendall(frame(1, HELLO))
    check("another version is sent the screen as text", lambda: True if b"42-marks" in (hear(line, 34) or b"") else "no")
    line.sendall(frame(77, b"from the future") + frame(3, {"cols": -5, "rows": 0, "cellWidth": -1, "cellHeight": 1 << 40}) + frame(2, b"echo $((50+5))-ok\r"))
    check("  and unknown or odd requests do no harm", lambda: until(lambda: True if b"55-ok" in (hear(line, 35) or b"") else "no"))
    second = dial(shell)
    second.sendall(frame(1, HELLO))
    check("a second window takes over from the first", lambda: True if hear(second, 32) else "no")
    # One that stops listening while a lot is said, then goes.
    second.sendall(frame(2, b"clear; seq 1 900000; echo $((60+6))-end\r"))
    time.sleep(2)
    line.close()
    second.close()
    launch()
    check("a window that stopped listening holds nothing up for long", lambda: until(lambda: True if "66-end" in whir("read", "p1") else whir("read", "p1")[-200:], 15))


def run():
    # Stand-ins for agents come first, ahead of what zsh's own files add.
    open(os.path.join(HOME, ".zshrc"), "w").write(f"PS1='%% '\npath=({os.path.join(HOME, 'bin')} $path)\n")
    launch()
    check("one shell, one keeper", lambda: same((panes(), len(keepers())), (["p1"], 1)))
    check("only you can reach it", lambda: same([oct(os.stat(p).st_mode & 0o777) for p in [SHELLS, *glob.glob(SHELLS + "/*")]], ["0o700", "0o600"]))

    # Something of everything.
    count = script("count.sh", "i=0; while :; do i=$((i+1)); echo tick $i; sleep 0.2; done\n")
    full = script("full.py", """
import sys, termios, tty
tty.setraw(0)
sys.stdout.write("\\x1b[?1049h\\x1b[?2004h\\x1b[?1002h\\x1b[?1006h\\x1b[>1u\\x1b[2J\\x1b[3;5H\\x1b[1;31mRED ROOM\\x1b[0m\\x1b[7;9H")
sys.stdout.flush()
while True:
    key = sys.stdin.buffer.raw.read(64)
    if b"q" in key: break
    sys.stdout.write("\\x1b[9;1H" + repr(key) + "   "); sys.stdout.flush()
sys.stdout.write("\\x1b[<u\\x1b[?1002l\\x1b[?1006l\\x1b[?2004l\\x1b[?1049l"); sys.stdout.flush()
""")
    whir("send", "p1", "echo before-the-room; seq 1 300; cd /usr/lib", "--enter")
    until(lambda: "\n300" in whir("read", "p1"))
    ticking = whir("split", "--", f"sh {count}")
    room = whir("split", "down", "--", f"stty -echo; echo behind-the-room; python3 {full}")
    note = script("note.md", "# A note\n\nStill here.\n")
    page = whir("open", note)
    whir("resize", ticking, "30")
    until(lambda: "RED ROOM" in whir("read", room))
    time.sleep(1.2)
    everyone, map_before, before = panes(), shape(), whir("read", "p1", "--lines", "400")
    last = whir("read", "p1", "--last")
    pids = keepers()
    check("what is running is known", lambda: True if len(everyone) == 4 else everyone)

    crash()
    check("a crash leaves the shells running", lambda: same(keepers(), pids))
    time.sleep(1.5)
    launch()
    check("every pane is back, with its name", lambda: same(panes(), everyone))
    check("  in its place", lambda: until(lambda: same(shape(), map_before)))
    check("  with the same shells", lambda: same(keepers(), pids))
    check("  with everything it said", lambda: same(whir("read", "p1", "--lines", "400"), before))
    check("  knowing where its last command was", lambda: same((whir("read", "p1", "--last"), last.endswith("\n300")), (last, True)))
    check("  in its folder", lambda: until(lambda: True if "/usr/lib" in whir("list") else whir("list")))

    def ticks():
        return [int(line.split()[1]) for line in whir("read", ticking, "--lines", "500").split("\n") if line.startswith("tick ") and line[5:].isdigit()]

    check("what ran on kept running, and nothing is missing", lambda: same(ticks(), list(range(1, len(ticks()) + 1))))
    first = len(ticks())
    check("  and it goes on", lambda: until(lambda: len(ticks()) > first))
    check("a full-screen program is still drawn", lambda: True if "RED ROOM" in whir("read", room) else whir("read", room))
    whir("key", room, "ctrl-a")
    check("  takes keys the way it asked for them", lambda: until(lambda: True if "[97;5u" in whir("read", room) else whir("read", room)))
    whir("key", room, "q")
    check("  and leaves what was behind it", lambda: until(lambda: True if "behind-the-room" in whir("read", room) and "RED" not in whir("read", room) else whir("read", room)))
    check("the document is back", lambda: until(lambda: True if "Still here" in whir("document", page, "document.body.innerText") else "no"))
    whir("send", ticking, "x")
    inner = "echo I-am-$WHIR_PANE; whir list | grep -c zsh"
    whir("send", "p1", inner, "--enter")
    check("commands typed in an old pane reach the new window", lambda: until(lambda: True if "I-am-p1" in whir("read", "p1", "--lines", "6") else whir("read", "p1", "--lines", "6")))
    fresh = whir("split")
    check("a new pane takes no old name", lambda: True if fresh not in everyone else fresh)
    whir("close", fresh)
    check("closing a pane ends its keeper", lambda: until(lambda: same(keepers(), pids)))

    # Tasks out of sight.
    beat = script("beat.sh", "i=0; while :; do i=$((i+1)); echo beat $i; sleep 0.2; done\n")
    tasks = lambda: {t["pane"]: t for t in json.loads(whir("bg", "--json"))}  # noqa: E731
    quiet, shown = whir("bg", "--name", "heart", "--", f"sh {beat}"), whir("bg", "--", "sleep 300")
    brief = whir("bg", "--", "sleep 2; exit_with() { return $1; }; exit_with 4")
    whir("focus", shown)
    time.sleep(1.2)
    was = tasks()
    crash()
    time.sleep(2.5)
    launch()
    now = tasks()
    check("tasks are still in the background", lambda: same([(p, t["command"], t.get("name"), t["started"]) for p, t in now.items()], [(p, t["command"], t.get("name"), t["started"]) for p, t in was.items()]))

    def beats():
        return [int(line.split()[1]) for line in whir("read", quiet, "--lines", "500").split("\n") if line.startswith("beat ") and line[5:].isdigit()]

    check("  having missed nothing", lambda: True if len(beats()) > 10 and beats()[:10] == list(range(1, 11)) else beats())
    check("  the one on screen is on screen", lambda: same([shown in whir("list").split("background")[i] for i in (0, 1)], [True, False]))
    check("  and one that ended meanwhile says how, and when", lambda: until(lambda: same((tasks()[brief]["state"], tasks()[brief].get("exitCode"), tasks()[brief]["ended"] - tasks()[brief]["started"] in (2, 3)), ("failed", 4, True))))
    for pane in (quiet, shown, brief):
        whir("close", pane)

    # While nobody is looking.
    ask = script("ask.py", """
import sys, termios, time, tty, select
old = termios.tcgetattr(0)
tty.setcbreak(0)
time.sleep(2)
sys.stdout.write("\\x1b[6n"); sys.stdout.flush()
got = sys.stdin.buffer.raw.read(32) if select.select([0], [], [], 4)[0] else b"nothing"
termios.tcsetattr(0, termios.TCSADRAIN, old)
print("answered", repr(got))
""")
    half = script("half.py", """
import sys, time
sys.stdout.write("half\\x1b[3"); sys.stdout.flush()
time.sleep(5)
print("2mgreen\\x1b[0m done", flush=True)
""")
    whir("send", "p1", f"python3 {ask}", "--enter")
    whir("send", room, f"python3 {half}", "--enter")
    loud = whir("split", "--", "sleep 1.5; seq 1 60000; echo loud-done")
    gone = whir("split")
    whir("send", gone, "sleep 1.5; exit", "--enter")
    time.sleep(1.2)
    crash()
    time.sleep(3)
    launch()
    check("a question asked while away was answered", lambda: until(lambda: True if "answered b'\\x1b[" in whir("read", "p1", "--lines", "8") else whir("read", "p1", "--lines", "8")))
    check("an escape sequence cut in two is whole again", lambda: until(lambda: True if "halfgreen done" in whir("read", room, "--lines", "8") else whir("read", room, "--lines", "8")))

    def numbers():
        lines = whir("read", loud, "--lines", "70000").split("\n")
        got = [int(x) for x in lines if x.isdigit()]
        return same((len(got), got[:1] and got == list(range(1, 60001)), any(l == "loud-done" for l in lines)), (60000, True, True))

    check("a lot of output while away is all there", lambda: until(numbers))
    check("a shell that ended while away is gone", lambda: True if gone not in panes() else panes())
    check("  and the rest closed up around it", lambda: True if loud in panes() and room in panes() else panes())

    # What an agent last said, which is worth most after being away.
    whir("send", room, "clear; printf '\\033]7501;state=blocked:app=sim:msg=TWF5IEk=\\033\\\\'; sleep 60", "--enter")
    status = lambda: [p for w in json.loads(whir("list", "--json")) for s in w["sessions"] for p in s["panes"] if p["id"] == room][0]  # noqa: E731
    time.sleep(1)
    check("an agent asks something", lambda: until(lambda: same((status().get("state"), status().get("message")), ("waiting", "May I"))))
    told = status().get("state")
    crash()
    launch()
    check(f"an agent is still {told}", lambda: until(lambda: same(status().get("state"), told)))

    # A window of another size.
    crash()
    place = json.load(open(LAYOUT))
    place["window"][2] -= 300
    json.dump(place, open(LAYOUT, "w"))
    launch()
    whir("send", "p1", "stty size", "--enter")
    check("a smaller window reflows, and the shell is told", lambda: until(lambda: True if len([l for l in whir("read", "p1", "--lines", "5").split("\n") if l.replace(" ", "").isdigit()]) else whir("read", "p1", "--lines", "5")))

    direct()

    # Damage.
    here = panes()
    victims = keepers()
    crash()
    open(LAYOUT, "w").write('{"workspaces": [{"na')
    launch()
    check("a damaged layout loses no shells", lambda: same((len([p for p in panes()]), keepers()), (len(victims), victims)))
    crash()
    place = json.load(open(LAYOUT))
    shell = place["workspaces"][0]["sessions"][0]["root"]["pane"]["shell"]
    place["workspaces"][0]["sessions"] = [{"root": {"pane": {"kind": "terminal", "id": "p1", "shell": shell}}}] * 3 + [
        {"root": {"pane": {"kind": "terminal", "id": "p99999999999999999999", "shell": "../../../etc/passwd"}}},
        {"root": {"halves": []}}, {"root": {}}]
    place["active"] = -4
    json.dump(place, open(LAYOUT, "w"))
    launch()
    check("nor does one that makes no sense", lambda: same((len(panes()), len(set(panes())), keepers()), (len(victims), len(victims), victims)))
    one = keepers()[0]
    os.kill(one, signal.SIGKILL)
    check("a keeper that dies takes one terminal with it", lambda: until(lambda: same(sum("stopped unexpectedly" in whir("read", p) for p in panes()), 1)))
    for pane in panes():
        if "stopped unexpectedly" in whir("read", pane):
            whir("close", pane)
    time.sleep(0.4)

    restart()

    # Leaving on purpose.
    pids = keepers()
    whir("send", panes()[0], "sleep 333 & sleep 444", "--enter")
    time.sleep(1)
    programs = leave("keep")
    check("the question names what is running", lambda: True if programs.split().count("sleep") == 1 else programs)
    check("keeping keeps", lambda: same(keepers(), pids))
    launch()
    check("  and is there next time", lambda: same(len(panes()), len(pids)))
    leave("stop")
    check("stopping stops everything", lambda: until(lambda: same(keepers(), [])))
    check("  and what ran in it", lambda: until(lambda: same(subprocess.run(["pgrep", "-f", "^sleep (333|444)$"], capture_output=True, text=True).stdout, "")))
    check("  leaving nothing to go back to", lambda: same((os.listdir(SHELLS), os.path.exists(LAYOUT)), ([], False)))
    launch()
    check("so the next start is a fresh one", lambda: same(panes(), ["p1"]))

    # With only a task left there is still something to come back to.
    task = whir("bg", "--", "sleep 555")
    time.sleep(1)
    whir("quit", "decide-keep")
    whir("send", "p1", "exit", "--enter")
    check("a task outlives the last pane", lambda: until(lambda: same((app.poll(), len(keepers()), list(panes())), (None, 1, [task]))))
    leave("keep")
    launch()
    check("  and comes back beside a new one", lambda: same((len(panes()), list(tasks())), (2, [task])))
    whir("close", task)
    whir("send", panes()[0], "exit", "--enter")
    check("the last shell's exit leaves the window open", lambda: until(lambda: same((app.poll(), keepers(), panes()), (None, [], []))))
    leave("stop")


def restart():
    """The Mac restarts: the app and every keeper are stopped from outside."""
    import shutil
    import sqlite3
    import uuid
    # A copy of a system program is stopped by macOS, so the stand-ins are made:
    # each waits as many seconds as it is told, and takes nothing else.
    os.makedirs(os.path.join(HOME, "bin"), exist_ok=True)
    source = script("agent.c", "#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { int n = c == 2 ? atoi(v[1]) : 0; if (n < 1) return 2; sleep(n); return 0; }\n")
    subprocess.run(["cc", "-O", source, "-o", os.path.join(HOME, "bin", "claude")], check=True)
    shutil.copy(os.path.join(HOME, "bin", "claude"), os.path.join(HOME, "bin", "opencode"))
    project = os.path.realpath(tempfile.mkdtemp(dir=HOME))
    for pane in panes()[1:]:
        whir("close", pane)
    claude_pane = whir("split", "--cwd", project)
    opencode_pane = whir("split", "--cwd", project)
    plain = whir("split", "--cwd", "/usr/bin")
    task = whir("bg", "--", "sleep 666")
    whir("send", claude_pane, "claude 601", "--enter")
    whir("send", opencode_pane, "opencode 602", "--enter")
    pid = lambda n: int(until(lambda: subprocess.run(["pgrep", "-f", f"^{n}$"], capture_output=True, text=True).stdout.split()[0]))  # noqa: E731
    conversation = str(uuid.uuid4())
    os.makedirs(os.path.join(HOME, "claude", "sessions"), exist_ok=True)
    json.dump({"pid": pid("claude 601"), "sessionId": conversation, "cwd": project, "startedAt": time.time() * 1000, "kind": "interactive"},
              open(os.path.join(HOME, "claude", "sessions", f"{pid('claude 601')}.json"), "w"))
    os.makedirs(os.path.join(HOME, "data", "opencode"), exist_ok=True)
    db = sqlite3.connect(os.path.join(HOME, "data", "opencode", "opencode.db"))
    db.execute("CREATE TABLE session_v2 (id TEXT, directory TEXT, parent_id TEXT, time_archived INTEGER, time_updated INTEGER)")
    now = int(time.time() * 1000) + 500
    db.executemany("INSERT INTO session_v2 VALUES (?, ?, ?, NULL, ?)", [
        ("ses_older0000000000000", project, None, now - 3_600_000),
        ("ses_theone00000000000000", project, None, now),
        ("ses_achild000000000000000", project, "ses_theone00000000000000", now + 10),
        ("ses_elsewhere0000000000", "/tmp", None, now + 20),
    ])
    db.commit()
    db.close()

    def agents():
        place = json.load(open(LAYOUT))
        found = {}

        def walk(node):
            if node.get("pane", {}).get("agent"):
                found[node["pane"]["id"]] = node["pane"]["agent"]
            for half in node.get("halves") or []:
                walk(half)
        for workspace in place["workspaces"]:
            for group in workspace["sessions"]:
                walk(group["root"])
        return found

    check("an agent's conversation is written down", lambda: until(lambda: same(agents(), {
        claude_pane: {"agent": "claude", "id": conversation, "folder": project},
        opencode_pane: {"agent": "opencode", "id": "ses_theone00000000000000", "folder": project},
    })))
    before = [pane for pane in panes() if pane != task]

    def restart_now():
        cut = keepers()
        app.send_signal(signal.SIGKILL)
        app.wait(5)
        for keeper in cut:
            os.kill(keeper, signal.SIGKILL)
        until(lambda: same(keepers(), []))
        launch()

    restart_now()
    check("after a restart every pane is back", lambda: same(panes(), before))
    check("  with a new shell in its folder", lambda: until(lambda: True if whir("list", "--json").count(project) >= 2 and "/usr/bin" in whir("list") else whir("list")))
    check("  but not a task", lambda: same((task in whir("list"), subprocess.run(["pgrep", "-f", "^sleep 666$"], capture_output=True).returncode), (False, 1)))
    check("Claude Code opens its conversation again", lambda: until(lambda: True if f"claude --resume {conversation}" in whir("read", claude_pane) else whir("read", claude_pane)))
    check("  and OpenCode its own", lambda: until(lambda: True if "opencode --session ses_theone00000000000000" in whir("read", opencode_pane) else whir("read", opencode_pane)))
    check("  and a plain shell is just a shell", lambda: True if "--resume" not in whir("read", plain) and "--session" not in whir("read", plain) else whir("read", plain))
    check("an agent that has gone is forgotten", lambda: until(lambda: same(agents(), {})))
    restart_now()
    check("  so nothing is opened twice", lambda: True if whir("read", claude_pane).count("--resume") == 0 else whir("read", claude_pane))

    # A packaged copy keeps its settings under its bundle's name. Whatever was
    # set there is put back.
    domain = "dev.ptype.whir" if ".app/Contents/MacOS/" in WHIR else "jet"
    was = subprocess.run(["defaults", "read", domain, "whir.reopensAgents"], capture_output=True, text=True)
    subprocess.run(["defaults", "write", domain, "whir.reopensAgents", "-bool", "false"])
    try:
        whir("send", claude_pane, "claude 603", "--enter")
        json.dump({"pid": pid("claude 603"), "sessionId": conversation, "cwd": project, "startedAt": time.time() * 1000},
                  open(os.path.join(HOME, "claude", "sessions", f"{pid('claude 603')}.json"), "w"))
        until(lambda: same(list(agents()), [claude_pane]))
        restart_now()
        check("with the setting off, the pane comes back without it", lambda: True if claude_pane in panes() and "--resume" not in whir("read", claude_pane) else whir("read", claude_pane))
    finally:
        if was.returncode == 0:
            subprocess.run(["defaults", "write", domain, "whir.reopensAgents", "-bool", was.stdout.strip()])
        else:
            subprocess.run(["defaults", "delete", domain, "whir.reopensAgents"])
    for pane in panes()[1:]:
        whir("close", pane)


try:
    run()
finally:
    if app and app.poll() is None:
        app.kill()
    for pid in keepers():
        os.kill(pid, signal.SIGTERM)
print(f"{failures} failed" if failures else "all passed")
sys.exit(1 if failures else 0)
