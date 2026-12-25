#!/usr/bin/env python3
"""Bubble's Linux helper: reads the front window over AT-SPI 2.

One JSON object per line in, one per line out:
  {"id": 1, "cmd": "snapshot", "skip": [pid], "hint": {"pid": 2, "title": "x"}}
  {"id": 2, "cmd": "press", "n": 4}
  {"id": 3, "cmd": "focus", "skip": [pid]}
  {"id": 4, "cmd": "reveal", "n": 4}
  {"id": 5, "cmd": "same", "n": 4}
  {"id": 6, "cmd": "about", "n": 4}
Run once with --clipboard it only says which kinds of data the clipboard holds.
Only these fixed commands exist. Nothing received is ever run as code or as a
shell line.
"""
import json
import os
import re
import sys
import time

MAX_ELEMENTS = 400
MAX_SECONDS = 1.5
MAX_NODES = 4000
MAX_CHILDREN = 200
MAX_TEXT = 200
MAX_HIDDEN = 60  # things that need scrolling, listed after the visible ones

Atspi = None
LOAD_ERROR = None
try:
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi
    Atspi.init()
    try:
        Atspi.set_timeout(800, 1500)
    except Exception:
        pass
except Exception:  # no gi, or no typelib for Atspi
    Atspi = None
    LOAD_ERROR = ("Bubble cannot read windows yet. Install the packages "
                  "python3-gi, gir1.2-atspi-2.0 and at-spi2-core "
                  "(Fedora: python3-gobject and at-spi2-core; Arch: "
                  "python-gobject and at-spi2-core), then sign out and in.")

elements = []  # Known things of the last snapshot; number n is elements[n - 1]
window = None  # the window of the last snapshot
seen_windows = []  # every window read so far, so that each keeps one id


class Problem(Exception):
    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


def safe(fn, default=None):
    try:
        value = fn()
        return default if value is None else value
    except Exception:
        return default


def clean(text):
    return " ".join(str(text or "").split())[:MAX_TEXT]


def states(acc):
    return safe(acc.get_state_set)


def has(state_set, name):
    return bool(state_set is not None and state_set.contains(getattr(Atspi.StateType, name)))


def fresh():
    """Take in what apps have announced, and forget what was remembered."""
    try:
        from gi.repository import GLib
        context = GLib.MainContext.default()
        end = time.monotonic() + 0.1
        while context.pending() and time.monotonic() < end:
            context.iteration(False)
    except Exception:
        pass
    safe(lambda: Atspi.get_desktop(0).clear_cache())


def children(acc, box=None):
    count = max(safe(acc.get_child_count, 0), 0)
    first = 0
    if count > MAX_CHILDREN and box is not None:
        first = first_visible(acc, box, count)
    for i in range(first, min(count, first + MAX_CHILDREN)):
        child = safe(lambda: acc.get_child_at_index(i))
        if child is not None:
            yield child


def first_visible(acc, box, count):
    """Where to start in a very long list: at the row on top of the visible part."""
    for down in (4, 24, 48):
        child = safe(lambda: Atspi.Component.get_accessible_at_point(
            acc, box["x"] + min(20, box["w"] // 2), box["y"] + down, Atspi.CoordType.SCREEN))
        for _ in range(8):
            if child is None or child == acc:
                break
            parent = safe(child.get_parent)
            if parent == acc:
                index = safe(child.get_index_in_parent, -1)
                if 0 < index < count:
                    return max(0, index - 3)
                break
            child = parent
    return 0


def windows(skip):
    """(app, pid, window) for every window that is not Bubble's or the shell's."""
    desktop = Atspi.get_desktop(0)
    for app in children(desktop):
        pid = safe(app.get_process_id, -1)
        name = clean(safe(app.get_name, ""))
        if pid in skip or name in ("gnome-shell", "plasmashell", "mutter-x11-frames"):
            continue
        for win in children(app):
            yield name, pid, win


def find_window(skip, hint):
    found = list(windows(skip))
    if hint:
        # The window system says which one is in front. Another app's window is never taken for it.
        title = clean(hint.get("title"))
        pid = hint.get("pid")
        same = [w for w in found if pid and w[1] == pid]
        # Apps in a sandbox have another process number inside it.
        if not same and title:
            same = [w for w in found if clean(safe(w[2].get_name, "")) == title]
        for w in same:
            if title and clean(safe(w[2].get_name, "")) == title:
                return w
        for w in same:
            if has(states(w[2]), "ACTIVE"):
                return w
        return same[0] if len(same) == 1 else None
    for w in found:
        if has(states(w[2]), "ACTIVE"):
            return w
    # Bubble itself has the focus: stay with the window used last.
    for w in found:
        if window is not None and w[2] == window:
            return w
    showing = [w for w in found if has(states(w[2]), "SHOWING")]
    return showing[0] if showing else None


def window_id(win):
    if win not in seen_windows:
        seen_windows.append(win)
    return "atspi:%d:%d" % (os.getpid(), seen_windows.index(win))


def extents(acc):
    if safe(acc.get_component_iface) is None:
        return None
    r = safe(lambda: Atspi.Component.get_extents(acc, Atspi.CoordType.SCREEN))
    if r is None or r.width <= 0 or r.height <= 0 or r.x < -20000 or r.y < -20000:
        return None
    return {"x": r.x, "y": r.y, "w": r.width, "h": r.height}


def label_of(acc):
    name = clean(safe(acc.get_name, ""))
    if name:
        return name
    for relation in safe(acc.get_relation_set, []):
        if safe(relation.get_relation_type) == Atspi.RelationType.LABELLED_BY:
            for i in range(safe(relation.get_n_targets, 0)):
                name = clean(safe(lambda: relation.get_target(i).get_name(), ""))
                if name:
                    return name
    return clean(safe(acc.get_description, ""))


def text_of(acc):
    count = safe(lambda: Atspi.Text.get_character_count(acc), 0)
    if count <= 0:
        return ""
    return clean(safe(lambda: Atspi.Text.get_text(acc, 0, min(count, MAX_TEXT)), ""))


def value_of(acc, role, state_set):
    if role in CHECKS:
        return "checked" if has(state_set, "CHECKED") or has(state_set, "PRESSED") else "unchecked"
    if safe(acc.get_text_iface) is not None:
        text = text_of(acc)
        if text:
            return text
    if safe(acc.get_value_iface) is not None:
        number = safe(lambda: Atspi.Value.get_current_value(acc))
        if number is not None:
            return "%g" % number
    return ""


# A field that shows only these hides what is typed, whatever it calls itself.
MASKED = re.compile("^[\u2022\u25cf\u26ab\u2b24\u2217*]{2,}$")

PLAIN_CONTAINERS = ("FILLER", "PANEL", "SECTION", "SCROLL_PANE", "VIEWPORT", "SPLIT_PANE",
                    "LAYERED_PANE", "ROOT_PANE", "GLASS_PANE", "REDUNDANT_OBJECT", "UNKNOWN",
                    "SEPARATOR", "SCROLL_BAR", "FRAME", "WINDOW")


def roles(*names):
    return tuple(getattr(Atspi.Role, n) for n in names if Atspi and hasattr(Atspi.Role, n))


BORING = roles(*PLAIN_CONTAINERS)
CHECKS = roles("CHECK_BOX", "RADIO_BUTTON", "TOGGLE_BUTTON", "CHECK_MENU_ITEM", "RADIO_MENU_ITEM", "SWITCH")
PANES = roles("SCROLL_PANE", "VIEWPORT", "DOCUMENT_WEB", "DOCUMENT_FRAME")
VIEWPORTS = roles("VIEWPORT")
BARS = roles("SCROLL_BAR")
PASSWORD = roles("PASSWORD_TEXT")
WEB = roles("DOCUMENT_WEB")
MAIN_WINDOWS = roles("FRAME", "WINDOW")
LINKS = roles("LINK")
SAYS_MORE = roles("LINK", "PUSH_BUTTON", "BUTTON")
PRESSED = SAYS_MORE + CHECKS + roles("MENU_ITEM", "PAGE_TAB")


class Known:
    """A numbered thing, with what it looked like when it was read."""

    def __init__(self, acc, role, item, box, pane):
        self.acc, self.role, self.box, self.pane = acc, role, box, pane
        self.label, self.secret = item["label"], item["secret"]


class Pane:
    """A part of the window that may scroll, with its visible place."""

    def __init__(self, box, outer):
        self.box, self.bars, self.hidden, self.outer = box, [], [], outer


def overlap(a, b):
    if a is None or b is None:
        return a or b
    x, y = max(a["x"], b["x"]), max(a["y"], b["y"])
    w = min(a["x"] + a["w"], b["x"] + b["w"]) - x
    h = min(a["y"] + a["h"], b["y"] + b["h"]) - y
    return {"x": x, "y": y, "w": w, "h": h} if w > 0 and h > 0 else None


def describe(acc, role, state_set, box, offscreen):
    """The element as a dict, or None when it is not worth listing."""
    if role in BORING:
        return None
    secret = role in PASSWORD
    label = label_of(acc)
    editable = has(state_set, "EDITABLE")
    if not (label or editable or secret or safe(acc.get_action_iface) is not None):
        return None
    if box is None and not (offscreen and label):
        return None
    # A password is never read, not even its length.
    value = "" if secret or offscreen else value_of(acc, role, state_set)
    if editable and MASKED.match(value):
        secret, value = True, ""
    item = {
        "role": "password text" if secret else clean(safe(acc.get_role_name, "")),
        "label": label,
        "value": value,
        "enabled": has(state_set, "ENABLED") or has(state_set, "SENSITIVE"),
        "focused": has(state_set, "FOCUSED"),
        "secret": secret,
    }
    # Its own address in the app, which stays as long as the thing does. Without one, nothing is compared.
    own = safe(lambda: acc.path)
    if isinstance(own, str) and own:
        item["id"] = own
    if editable:
        item["editable"] = True
    if offscreen:
        item["offscreen"] = True
    item.update(box or {"x": 0, "y": 0, "w": 0, "h": 0})
    return item


def bar_ways(bar):
    """(is it upright, can it go back, can it go on) of a scroll bar, or None."""
    now = safe(lambda: Atspi.Value.get_current_value(bar))
    low = safe(lambda: Atspi.Value.get_minimum_value(bar))
    high = safe(lambda: Atspi.Value.get_maximum_value(bar))
    if now is None or low is None or high is None or high <= low:
        return None
    slack = (high - low) * 0.005
    return not has(states(bar), "HORIZONTAL"), now > low + slack, now < high - slack


def more_of(panes, frame):
    """Which ways the main list or page goes on. What is not known is left out."""
    placed = [p for p in panes if p.box is not None and (p.bars or p.hidden)]
    if not placed:
        return None

    def size(p):
        return p.box["w"] * p.box["h"]
    middle = []
    if frame:
        x, y = frame["x"] + frame["w"] / 2, frame["y"] + frame["h"] / 2
        middle = [p for p in placed if p.box["x"] <= x < p.box["x"] + p.box["w"]
                  and p.box["y"] <= y < p.box["y"] + p.box["h"]]
    pane = min(middle, key=size) if middle else max(placed, key=size)
    more = {}
    for bar in pane.bars:
        ways = bar_ways(bar)
        if ways:
            back, on = ("up", "down") if ways[0] else ("left", "right")
            more[back], more[on] = ways[1], ways[2]
    for box in pane.hidden:
        if box["y"] >= pane.box["y"] + pane.box["h"]:
            more["down"] = True
        elif box["y"] + box["h"] <= pane.box["y"]:
            more["up"] = True
    return more or None


def snapshot(request):
    global window, elements
    deadline = time.monotonic() + MAX_SECONDS
    fresh()
    hint = request.get("hint")
    found = find_window(set(request.get("skip") or []), hint)
    elements = []
    if found is None:
        window = None
        return {"app": "", "pid": (hint or {}).get("pid") or 0, "window": (hint or {}).get("title") or "",
                "frame": None, "elements": [], "page": 0}
    app, pid, window = found
    main = safe(window.get_role) in MAIN_WINDOWS
    page = 0  # how many things of a web page are listed; a browser may show only its own buttons
    frame = extents(window)
    out, hidden, panes = [], [], []
    visited = 0
    cut = False
    # (thing, the pane it is in, already out of view, part of a web page, the button it is in)
    near = [(c, None, False, False, None) for c in children(window)][::-1]
    far = []
    while near or far:
        late = not near
        if time.monotonic() > deadline or visited >= MAX_NODES or len(out) >= MAX_ELEMENTS:
            cut = not late
            break
        if late and len(hidden) >= MAX_HIDDEN:
            break
        acc, pane, off, web, button = (far if late else near).pop()
        visited += 1
        role = safe(acc.get_role)
        if role is None:
            continue
        if role in BARS:
            if pane is not None:
                pane.bars.append(acc)
            continue
        state_set = states(acc)
        showing = has(state_set, "SHOWING")
        # Hidden things count only inside something that scrolls.
        if not showing and (pane is None or not has(state_set, "VISIBLE")):
            continue
        box = extents(acc)
        clip = pane.box if pane is not None else None
        # Some apps say "showing" for what is scrolled away.
        off = off or not showing or bool(box and clip and overlap(box, clip) is None)
        item = describe(acc, role, state_set, box, off)
        if item is not None:
            if button is not None:
                item["in"] = button  # its number, once it has one
            if role in PRESSED:
                button = item
            (hidden if off else out).append((item, Known(acc, role, item, box, pane)))
            if web:
                page += 1
            if off and box and pane is not None:
                pane.hidden.append(box)
            if item["secret"]:
                continue
        inner = pane
        if role in PANES and not off:
            inner = Pane(overlap(overlap(box, frame), clip), pane)
            if pane is not None and role in VIEWPORTS:
                inner.bars = pane.bars  # a viewport is moved by the bars around it
            panes.append(inner)
        (far if off else near).extend([(c, inner, off, web or role in WEB, button) for c in children(acc, box)][::-1])
    listed = out + hidden[:MAX_HIDDEN]
    for number, (item, known) in enumerate(listed, 1):
        item["n"] = number
        elements.append(known)
    for item, _ in listed:
        if "in" in item:
            item["in"] = item["in"].get("n", 0)
    result = {"app": app, "pid": pid, "window": clean(safe(window.get_name, "")), "windowId": window_id(window),
              "frame": frame, "truncated": cut, "elements": [item for item, _ in listed]}
    if main:  # a small window of the browser, such as "Save as", has no page
        result["page"] = page
    if not hint and not has(states(window), "ACTIVE"):
        result["unsure"] = True  # nobody says which window is in front
    more = more_of(panes, frame)
    if more:
        result["more"] = more
    return result


ACTIONS = ("click", "press", "activate", "jump", "toggle", "check", "uncheck", "switch", "open", "select",
           "dodefault", "do default", "clickancestor", "click-ancestor", "click ancestor", "")


def known_thing(request):
    """The numbered element, if it is still there and still the same."""
    n = request.get("n")
    if isinstance(n, bool) or not isinstance(n, int) or not 1 <= n <= len(elements):
        raise Problem("There is no element with that number. Read the screen again.", "gone")
    known = elements[n - 1]
    safe(known.acc.clear_cache)
    state_set = states(known.acc)
    role = safe(known.acc.get_role)
    if state_set is None or role is None or has(state_set, "DEFUNCT"):
        raise Problem("That element is gone. Read the screen again.", "gone")
    if role != known.role or label_of(known.acc) != known.label:
        raise Problem("That element changed since the screen was read. Read the screen again.", "changed")
    return known, state_set


def same(request):
    """Is element n still what and where it was?"""
    known, state_set = known_thing(request)
    box = extents(known.acc)
    if not has(state_set, "SHOWING") or box is None:
        raise Problem("That element is gone. Read the screen again.", "gone")
    if known.box and any(abs(box[k] - known.box[k]) > 4 for k in ("x", "y")):
        raise Problem("That element moved. Read the screen again.", "changed")
    return {"done": True}


ABOUT_SECONDS = 0.4


def about(request):
    """What the page's code calls something without a name, and the address behind it.

    Its own id and classes, those of what is inside it, and those of a box, link or button around it.
    "whole" is false when the time was over first."""
    known, _ = known_thing(request)
    if known.secret:
        raise Problem("That is a password field, which is only for you.", "secret")
    end = time.monotonic() + max(ABOUT_SECONDS, min(float(request.get("ms") or 0) / 1000, 2))
    names, links = [], []
    left, whole = 12, True
    size = known.box["w"] * known.box["h"] if known.box else 0

    def note(acc, around=False):
        nonlocal left, whole
        if time.monotonic() > end:
            whole = False
            return False
        if left <= 0 or acc is None:
            return False
        left -= 1
        role = safe(acc.get_role)
        if role is None or role in PANES or role in MAIN_WINDOWS:
            return False
        if around and role not in SAYS_MORE:
            # A larger box names a whole part of the page.
            box = extents(acc)
            if box is None or box["w"] * box["h"] > size * 1.6:
                return True
        found = safe(acc.get_attributes, {})
        for name in [found.get("id") or ""] + str(found.get("class") or "").split():
            if name.strip():
                names.append(clean(name))
        if role in LINKS and not links:
            address = safe(lambda: acc.get_hyperlink().get_uri(0), "")
            if address:
                links.append(str(address)[:2000])
        return True

    acc = known.acc
    if note(acc):
        for i in range(min(safe(acc.get_child_count, 0), 3)):
            kid = safe(lambda: acc.get_child_at_index(i))
            if not note(kid):
                break
            for j in range(min(safe(kid.get_child_count, 0), 2)):
                if not note(safe(lambda: kid.get_child_at_index(j))):
                    break
        up = safe(acc.get_parent)
        for _ in range(3):
            if not note(up, True):
                break
            up = safe(up.get_parent)
    return {"code": " | ".join(names)[:1000], "link": links[0] if links else "", "whole": whole}


def press(request):
    known, state_set = known_thing(request)
    acc = known.acc
    if not has(state_set, "SHOWING"):
        raise Problem("That element is not in view. Read the screen again.", "gone")
    if known.secret:
        raise Problem("That is a password field, which is only for you.", "secret")
    if not (has(state_set, "ENABLED") or has(state_set, "SENSITIVE")):
        raise Problem("That is disabled right now.", "disabled")
    # A text field is "pressed" by putting the cursor in it.
    if has(state_set, "EDITABLE") and safe(lambda: Atspi.Component.grab_focus(acc), False):
        return {"done": True}
    if safe(acc.get_action_iface) is not None:
        count = safe(lambda: Atspi.Action.get_n_actions(acc), 0)
        names = [str(safe(lambda: Atspi.Action.get_action_name(acc, i), "?")).lower() for i in range(min(count, 20))]
        # Others, such as "SetFocus" or "ShowMenu", are not a press.
        index = next((names.index(a) for a in ACTIONS if a in names), None)
        if index is not None:
            try:
                if Atspi.Action.do_action(acc, index):
                    return {"done": True}
            except Exception as error:
                # An app that opens a dialog may answer only when it closes. Pressing twice would be wrong.
                if re.search("time|reply", str(error), re.I):
                    return {"done": True}
    raise Problem("That element has no action of its own.", "no-action")


def in_view(known):
    safe(known.acc.clear_cache)
    box = extents(known.acc)
    if box is None or not has(states(known.acc), "SHOWING"):
        return False
    clip = known.pane.box if known.pane is not None else None
    if clip is None:
        return True
    x, y = box["x"] + box["w"] / 2, box["y"] + box["h"] / 2
    return clip["x"] <= x < clip["x"] + clip["w"] and clip["y"] <= y < clip["y"] + clip["h"]


def wait_view(known):
    for _ in range(8):
        if in_view(known):
            return True
        time.sleep(0.05)
    return False


def reveal(request):
    """Scroll element n into view. Done only when it can be seen afterwards."""
    known, _ = known_thing(request)
    if in_view(known):
        return {"done": True}
    acc = known.acc
    if safe(lambda: Atspi.Component.scroll_to(acc, Atspi.ScrollType.ANYWHERE), False) and wait_view(known):
        return {"done": True}
    # Older apps cannot do that, but their scroll bars count in pixels and can be set.
    pane = known.pane
    box = extents(acc)
    if pane is not None and pane.box and box:
        for bar in pane.bars:
            now = safe(lambda: Atspi.Value.get_current_value(bar))
            ways = bar_ways(bar)
            if now is None or ways is None:
                continue
            at, size = ("y", "h") if ways[0] else ("x", "w")
            step = box[at] + box[size] / 2 - (pane.box[at] + pane.box[size] / 2)
            low = safe(lambda: Atspi.Value.get_minimum_value(bar), 0)
            high = safe(lambda: Atspi.Value.get_maximum_value(bar), 0)
            safe(lambda: Atspi.Value.set_current_value(bar, min(max(now + step, low), high)))
        if wait_view(known):
            return {"done": True}
    # Last try: many apps scroll to what gets the keyboard.
    if safe(lambda: Atspi.Component.grab_focus(acc), False) and wait_view(known):
        return {"done": True}
    return {"done": False}


def focus(request):
    """Try to give the last window the focus; say who has it. With "look" it only says."""
    skip = set(request.get("skip") or [])
    if window is not None and not request.get("look") and not has(states(window), "ACTIVE"):
        safe(lambda: Atspi.Component.grab_focus(window))
        time.sleep(0.15)
    fresh()
    own = False
    for app in children(Atspi.get_desktop(0)):
        if safe(app.get_process_id, -1) in skip:
            own = own or any(has(states(w), "ACTIVE") for w in children(app))
    return {"selfActive": own, "active": window is not None and has(states(window), "ACTIVE")}


def clipboard():
    """The kinds of data on the clipboard, never the data."""
    try:
        import gi
        gi.require_version("Gtk", "3.0")
        from gi.repository import Gdk, Gtk
        if not Gtk.init_check(None)[0]:
            return None
        found, targets = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_targets()
        return [t.name() for t in targets] if found else []
    except Exception:
        return None


COMMANDS = {"snapshot": snapshot, "press": press, "focus": focus, "reveal": reveal, "same": same, "about": about}


def main():
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding="utf-8", errors="replace")
    for line in sys.stdin:
        try:
            request = json.loads(line)
            ident = request["id"]
            command = COMMANDS.get(request.get("cmd"))
        except Exception:
            continue
        try:
            if command is None:
                raise Problem("Unknown command.")
            if Atspi is None:
                raise Problem(LOAD_ERROR, "missing")
            reply = {"id": ident, "ok": True, "result": command(request)}
        except Problem as problem:
            reply = {"id": ident, "ok": False, "error": str(problem), "code": problem.code}
        except Exception as error:
            reply = {"id": ident, "ok": False, "error": "Could not read the window (%s)." % type(error).__name__}
        sys.stdout.write(json.dumps(reply) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    if sys.argv[1:] == ["--clipboard"]:
        print(json.dumps(clipboard()))
    else:
        main()
