# Jet's agent inside a gbox. It reads the screen through GNOME's accessibility
# tree and acts on it, answering Jet over a virtio socket: no network, no root.
#
# Run as `agent.py` to serve, or `agent.py once '<json>'` to try one request.
import json, os, socket, subprocess, sys, time, warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)

PORT = 7040


def install(source):
    home = os.path.expanduser("~")
    path = os.path.join(home, ".local/share/jet/agent.py")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(source)
    autostart = os.path.join(home, ".config/autostart/jet-agent.desktop")
    os.makedirs(os.path.dirname(autostart), exist_ok=True)
    with open(autostart, "w") as file:
        file.write(f"[Desktop Entry]\nType=Application\nName=Jet agent\nExec=python3 {path}\nNoDisplay=true\n")
    # Some programs only describe themselves when asked to.
    subprocess.run(["gsettings", "set", "org.gnome.desktop.interface", "toolkit-accessibility", "true"], check=False)
    subprocess.run(["pkill", "-f", "python3 " + path], check=False)
    subprocess.Popen(["python3", path], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print("Jet's agent is running, and starts with this desktop from now on.")


if __name__ == "install":
    install(SOURCE)
    raise SystemExit

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib


class Problem(Exception):
    pass


# Things that can be pressed or typed in, which get a ref.
CONTROLS = {
    "button", "push button", "toggle button", "check box", "radio button", "menu item", "check menu item",
    "radio menu item", "menu", "link", "entry", "text", "password text", "combo box", "list item",
    "page tab", "slider", "spin button", "icon", "table cell", "tree item", "switch",
}
# Boxes around other things, said only when they have a name.
PLAIN = {"panel", "filler", "section", "grouping", "scroll pane", "viewport", "split pane",
         "layered pane", "root pane", "redundant object", "unknown", "separator", "scroll bar"}

refs, elements = {}, {}


def ref(node):
    if node not in refs:
        refs[node] = f"e{len(refs) + 1}"
        elements[refs[node]] = node
    return refs[node]


def words(node):
    try:
        text = node.get_text_iface()
        if not text:
            return ""
        return Atspi.Text.get_text(node, 0, min(Atspi.Text.get_character_count(node), 4000))
    except GLib.Error:
        return ""


def inside(node, depth=0):
    """What the labels within something say."""
    said = []
    try:
        for index in range(min(node.get_child_count(), 20)):
            child = node.get_child_at_index(index)
            # Something with controls in it is not a label for this one.
            if child.get_role_name() in CONTROLS - {"text"}:
                return []
            name = (child.get_name() or "").strip() or (words(child).strip() if child.get_role_name() == "label" else "")
            if name:
                said.append(name)
            elif depth < 3:
                said += inside(child, depth + 1)
    except GLib.Error:
        pass
    return said


def walk():
    """Every element on screen, as (depth, node, role, name)."""
    desktop = Atspi.get_desktop(0)
    count = 0

    def visit(node, depth, above=""):
        nonlocal count
        if node is None or count > 3000 or depth > 40:
            return
        try:
            state = node.get_state_set()
            role, name = node.get_role_name(), (node.get_name() or "").strip()
            if not name and role in ("entry", "text", "password text"):
                name = (node.get_attributes() or {}).get("placeholder-text", "")
            showing = state.contains(Atspi.StateType.SHOWING)
            children = node.get_child_count()
        except GLib.Error:
            return
        if role != "application" and not showing:
            return
        count += 1
        if role in CONTROLS and role != "text" and not name:
            name = " ".join(dict.fromkeys(inside(node)))
            if name:
                yield depth, node, role, name
                return
        # A button wrapped round a button of the same name is one button.
        if name and role in CONTROLS and children == 1:
            try:
                only = node.get_child_at_index(0)
                if only.get_role_name() in CONTROLS and (only.get_name() or "").strip() == name:
                    yield from visit(only, depth, above)
                    return
            except GLib.Error:
                pass
        static = role == "text" and not state.contains(Atspi.StateType.EDITABLE)
        # A label's own text would only say it again.
        said = not (role in PLAIN and not name) and not (static and words(node).strip() in ("", above))
        if said:
            yield depth, node, "static text" if static else "textbox" if role == "text" else role, name
        for index in range(min(children, 200)):
            try:
                child = node.get_child_at_index(index)
            except GLib.Error:
                continue
            yield from visit(child, depth + (1 if said else 0), name or above)

    for index in range(desktop.get_child_count()):
        found = list(visit(desktop.get_child_at_index(index), 0))
        # A program with nothing on screen is not part of the screen.
        if len(found) > 1:
            yield from found


def snapshot(interactive=False):
    lines = []
    for depth, node, role, name in walk():
        control = role in CONTROLS or role == "textbox"
        if interactive and not control and role not in ("application", "frame", "window", "dialog"):
            continue
        line = f"{'  ' * depth}- {role}"
        if name:
            line += f" {json.dumps(name[:200], ensure_ascii=False)}"
        if control:
            line += f" [ref={ref(node)}]"
            state = node.get_state_set()
            for flag, label in ((Atspi.StateType.FOCUSED, "focused"), (Atspi.StateType.CHECKED, "checked")):
                if state.contains(flag):
                    line += f" [{label}]"
            if not state.contains(Atspi.StateType.SENSITIVE):
                line += " [disabled]"
            # GTK's menus don't say their items' names, only their keys.
            keys = (node.get_attributes() or {}).get("keyshortcuts") if not name else None
            if keys:
                line += f" [keys {keys.split()[0]}]"
        value = "" if role == "password text" else words(node).replace("\ufffc", "").strip()
        if value and value != name:
            line += ": " + json.dumps(value[:400], ensure_ascii=False)
        lines.append(line)
    return "\n".join(lines) or "nothing on screen says what it is"


def target(wanted):
    """A ref from a snapshot, or the name of a control on screen."""
    if wanted in elements:
        return elements[wanted]
    named = [(node, role, name) for _, node, role, name in walk() if (role in CONTROLS or role == "textbox") and name]
    found = [n for n in named if n[2].lower() == wanted.lower()] or [n for n in named if wanted.lower() in n[2].lower()]
    if not found:
        raise Problem(f"nothing on screen is called '{wanted}'; see jet gbox snapshot")
    if len(found) > 1:
        choices = ", ".join(f"{ref(node)} {role} {json.dumps(name)}" for node, role, name in found[:8])
        raise Problem(f"'{wanted}' could be any of: {choices}")
    return found[0][0]


def click(wanted):
    node = target(wanted)
    count = Atspi.Action.get_n_actions(node) if node.get_action_iface() else 0
    if not count:
        raise Problem(f"'{wanted}' offers nothing to press")
    names = [Atspi.Action.get_action_name(node, i).lower() for i in range(count)]
    best = next((names.index(n) for n in ("click", "press", "activate", "toggle", "jump") if n in names), 0)
    if not Atspi.Action.do_action(node, best):
        raise Problem(f"'{wanted}' didn't take the press")


KEYS = {
    "enter": 0xff0d, "tab": 0xff09, "escape": 0xff1b, "backspace": 0xff08, "delete": 0xffff, "space": 0x20,
    "left": 0xff51, "up": 0xff52, "right": 0xff53, "down": 0xff54, "home": 0xff50, "end": 0xff57,
    "pageup": 0xff55, "pagedown": 0xff56, **{f"f{i}": 0xffbd + i for i in range(1, 13)},
}
HELD = {"ctrl": 0xffe3, "shift": 0xffe1, "alt": 0xffe9, "super": 0xffeb, "cmd": 0xffeb}


def keyboard(strokes):
    """Type through GNOME's own remote desktop service: each stroke is the keys
    held together."""
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    name = "org.gnome.Mutter.RemoteDesktop"

    def call(path, interface, method, arguments=None):
        return bus.call_sync(name, path, interface, method, arguments, None, Gio.DBusCallFlags.NONE, 5000, None)

    path = call("/org/gnome/Mutter/RemoteDesktop", name, "CreateSession").unpack()[0]
    session = name + ".Session"
    call(path, session, "Start")
    try:
        time.sleep(0.1)
        for stroke in strokes:
            for down, keys in ((True, stroke), (False, stroke[::-1])):
                for key in keys:
                    call(path, session, "NotifyKeyboardKeysym", GLib.Variant("(ub)", (key, down)))
            time.sleep(0.008)
        time.sleep(0.1)
    finally:
        call(path, session, "Stop")


def keysym(character):
    if character == "\n":
        return KEYS["enter"]
    if character == "\t":
        return KEYS["tab"]
    code = ord(character)
    return code if code < 0x100 else 0x01000000 | code


def press(combination):
    *held, last = combination.split("-") if len(combination) > 1 else [combination]
    key = KEYS.get(last.lower()) or HELD.get(last.lower()) or (keysym(last) if len(last) == 1 else None)
    if key is None or any(h.lower() not in HELD for h in held):
        raise Problem(f"there is no key '{combination}'")
    keyboard([[HELD[h.lower()] for h in held] + [key]])


def fill(wanted, text):
    node = target(wanted)
    if node.get_editable_text_iface() and Atspi.EditableText.set_text_contents(node, text):
        return
    if not node.get_component_iface() or not Atspi.Component.grab_focus(node):
        raise Problem(f"'{wanted}' can't be typed in")
    press("ctrl-a")
    if text:
        type_text(text)
    else:
        press("delete")


def typing_into():
    """The box the keys are going to: the focused one, or else the only one in
    the window in front."""
    boxes, front = [], False
    for _, node, role, _ in walk():
        if role in ("frame", "window", "dialog"):
            front = node.get_state_set().contains(Atspi.StateType.ACTIVE) or (front and role == "window")
        elif role in ("textbox", "entry", "password text"):
            if node.get_state_set().contains(Atspi.StateType.FOCUSED):
                return node
            if front:
                boxes.append(node)
    return boxes[0] if len(boxes) == 1 else None


def type_text(text):
    """Keys, for what the keyboard has. The rest goes straight into the box, as
    a key the layout lacks is dropped without a word."""
    if all(c.isascii() for c in text):
        keyboard([[keysym(c)] for c in text])
        return
    node = typing_into()
    if node is None or not node.get_editable_text_iface():
        raise Problem("only plain letters can be typed here; try fill <element> <text>")
    # As typing would, over whatever is selected.
    if Atspi.Text.get_n_selections(node):
        chosen = Atspi.Text.get_selection(node, 0)
        if chosen.end_offset > chosen.start_offset:
            Atspi.EditableText.delete_text(node, chosen.start_offset, chosen.end_offset)
            try:
                Atspi.Text.set_caret_offset(node, chosen.start_offset)
            except GLib.Error:
                pass
    at = Atspi.Text.get_caret_offset(node)
    if not Atspi.EditableText.insert_text(node, at, text, len(text.encode())):
        raise Problem("the box didn't take the text")
    # Some boxes move the cursor themselves and refuse to be told.
    try:
        Atspi.Text.set_caret_offset(node, at + len(text))
    except GLib.Error:
        pass


def leave_overview():
    """GNOME starts on its overview, where a program that opens is only a
    thumbnail and takes no keys."""
    for _, node, role, name in walk():
        if role == "toggle button" and name == "Activities":
            if node.get_state_set().contains(Atspi.StateType.CHECKED):
                press("super")
                time.sleep(0.5)
            return


def launch(wanted):
    apps = [a for a in Gio.AppInfo.get_all() if a.should_show()]
    found = [a for a in apps if a.get_name().lower() == wanted.lower()] or \
            [a for a in apps if wanted.lower() in a.get_name().lower()]
    if not found:
        raise Problem(f"there is no program called '{wanted}'")
    if len(found) > 1:
        raise Problem(f"'{wanted}' could be: " + ", ".join(a.get_name() for a in found[:8]))
    # It mustn't hold on to whatever this is writing to.
    kept = os.dup(1), os.dup(2)
    with open(os.devnull, "w") as nowhere:
        os.dup2(nowhere.fileno(), 1)
        os.dup2(nowhere.fileno(), 2)
    try:
        found[0].launch([], None)
    finally:
        for number, copy in enumerate(kept, 1):
            os.dup2(copy, number)
            os.close(copy)
    time.sleep(1.5)
    leave_overview()


def wait(rest):
    timeout, text = 30.0, None
    while rest:
        option = rest.pop(0)
        if option == "--text" and rest:
            text = rest.pop(0)
        elif option == "--timeout" and rest:
            timeout = float(rest.pop(0))
        else:
            raise Problem("wait takes --text words and --timeout seconds")
    if text is None:
        raise Problem("wait for what? --text words")
    until = time.time() + timeout
    while text.lower() not in snapshot().lower():
        if time.time() > until:
            raise Problem(f"'{text}' didn't show within {timeout:g} s")
        time.sleep(0.4)


def step(words_):
    verb, rest = words_[0], list(words_[1:])
    need = {"click": 1, "open": 1, "press": 1, "type": 1, "fill": 2}.get(verb)
    if need and len(rest) < need:
        raise Problem(f"{verb} needs " + ("an element and the text" if need == 2 else "something after it"))
    if verb == "click":
        click(" ".join(rest))
    elif verb == "fill":
        fill(rest[0], " ".join(rest[1:]))
    elif verb == "type":
        type_text(" ".join(rest))
    elif verb == "press":
        for combination in rest:
            press(combination)
    elif verb == "open":
        launch(" ".join(rest))
    elif verb == "wait":
        wait(rest)
    else:
        raise Problem(f"'{verb}' can't be a step: click, fill, type, press, open or wait")
    time.sleep(0.3)


def answer(request):
    Atspi.get_desktop(0).clear_cache()
    said = []
    for number, words_ in enumerate(request.get("steps", []), 1):
        try:
            step(words_)
        except (Problem, GLib.Error, ValueError) as error:
            where = f"step {number} ({' '.join(words_)}): " if len(request["steps"]) > 1 else ""
            return {"error": where + str(error)}
    if request.get("snapshot"):
        said.append(snapshot(request.get("interactive", False)))
    return {"text": "\n".join(said)}


def serve():
    server = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    server.bind((socket.VMADDR_CID_ANY, PORT))
    server.listen()
    while True:
        connection, (who, _) = server.accept()
        with connection:
            # Only the Mac, never a program in here.
            if who != socket.VMADDR_CID_HOST:
                continue
            try:
                reply = answer(json.loads(connection.makefile("rb").readline()))
            except Exception as error:
                reply = {"error": f"the agent in the gbox failed: {error}"}
            try:
                connection.sendall(json.dumps(reply).encode() + b"\n")
            except OSError:
                pass


if len(sys.argv) > 2 and sys.argv[1] == "once":
    print(json.dumps(answer(json.loads(sys.argv[2])), ensure_ascii=False))
elif __name__ == "__main__":
    serve()
