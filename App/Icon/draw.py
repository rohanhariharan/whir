#!/usr/bin/env python3
"""Draws Whir's icon as an Icon Composer document: four trapezoids around a point.

The wheel is white on the gradient, and in colour on black when macOS shows dark
icons. Clear and tinted icons get a wheel of glass. Run Scripts/build-icon.sh,
which calls this.
"""
import json
import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
# Orange to blue.
COLORS = ["#e83500", "#ff8722", "#eecb7a", "#a1e8d4", "#40ceef", "#0a8ac5"]
# The same, with a deeper middle that white can be seen on.
TILE = ["#e83500", "#ff7d1a", "#f0ad4a", "#5fc9b8", "#2bb9e0", "#0a7fb8"]
TURN = 20         # degrees the wheel is tilted, so that it looks caught turning
LONG, WIDE, SLANT = 352, 290, 168
ROUND, GAP = 31, 8


def blade():
    """One blade, pulled in by the radius that a round stroke gives back."""
    corners = [(0, 0), (WIDE, SLANT), (WIDE, LONG), (0, LONG)]
    inset, edges = GAP / 2 + ROUND, []
    for (ax, ay), (bx, by) in zip(corners, corners[1:] + corners[:1]):
        size = math.hypot(bx - ax, by - ay)
        edges.append((ax - (by - ay) / size * inset, ay + (bx - ax) / size * inset, bx - ax, by - ay))
    points = []
    for (ax, ay, adx, ady), (bx, by, bdx, bdy) in zip(edges[-1:] + edges, edges):
        along = ((bx - ax) * bdy - (by - ay) * bdx) / (adx * bdy - ady * bdx)
        points.append((ax + adx * along, ay + ady * along))
    return points


def polygon(quarter, paint):
    turn = math.radians(TURN + quarter * 90)
    points = " ".join(
        f"{512 + x * math.cos(turn) + y * math.sin(turn):.1f},{512 + x * math.sin(turn) - y * math.cos(turn):.1f}" for x, y in blade()
    )
    return f'<polygon points="{points}" fill="{paint}" stroke="{paint}" stroke-width="{2 * ROUND}" stroke-linejoin="round"/>'


def svg(body, top=None, bottom=None, colors=COLORS):
    stops = "".join(f'<stop offset="{i / (len(colors) - 1):.2f}" stop-color="{c}"/>' for i, c in enumerate(colors))
    defs = "" if top is None else (
        f'<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="512" y1="{top}" x2="512" y2="{bottom}">{stops}</linearGradient></defs>'
    )
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{defs}{body}</svg>\n'


def wheel(paint):
    return "".join(polygon(quarter, paint) for quarter in range(4))


def look(default, dark, tinted):
    """A value for each of the styles macOS has. Clear icons use the tinted one."""
    return [{"value": default}, {"appearance": "dark", "value": dark}, {"appearance": "tinted", "value": tinted}]


def group(name, hidden, glass):
    return {
        "name": name,
        "layers": [{"image-name": name + ".svg", "name": name, "glass": glass, "hidden-specializations": look(*hidden)}],
        "shadow": {"kind": "neutral", "opacity": 0.5},
        "specular": True,
        "translucency": {"enabled": glass, "value": 0.5},
    }


BLACK = {"solid": "srgb:0.00000,0.00000,0.00000,1.00000"}
pictures = {
    "white": svg(wheel("#ffffff")),
    "color": svg(wheel("url(#g)"), 170, 854),
    "glass": svg(wheel("#ffffff")),
    "sky": svg('<rect width="1024" height="1024" fill="url(#g)"/>', 0, 1024, TILE),
}
folder = os.path.join(HERE, "Whir.icon")
os.makedirs(os.path.join(folder, "Assets"), exist_ok=True)
for name, content in pictures.items():
    with open(os.path.join(folder, "Assets", name + ".svg"), "w") as file:
        file.write(content)
with open(os.path.join(folder, "icon.json"), "w") as file:
    json.dump({
        "fill-specializations": look(BLACK, BLACK, "automatic"),
        # From the front to the back. Glass would dull the colours, so only the
        # clear icon's wheel is made of it.
        "groups": [
            group("white", (False, True, True), False),
            group("color", (True, False, True), False),
            group("glass", (True, True, False), True),
            group("sky", (False, True, True), False),
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }, file, indent=2)
    file.write("\n")
