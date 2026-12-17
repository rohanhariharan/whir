#!/usr/bin/env python3
"""Draws Whir's icon as Icon Composer documents: four trapezoids around a point.

Whir.icon has one blade in colour, for the pane you are in. Inverted.icon has
the whole wheel in colour. Run Scripts/build-icon.sh, which calls this.
"""
import json
import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
# Orange to blue. The palette goes on to two near-blacks, which the tile swallows.
COLORS = ["#e83500", "#ff8722", "#eecb7a", "#a1e8d4", "#40ceef", "#0a8ac5"]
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


def picture(quarters, top=None, bottom=None):
    """Blades in white, or in colour between two heights."""
    paint, defs = "#ffffff", ""
    if top is not None:
        stops = "".join(f'<stop offset="{i / (len(COLORS) - 1):.2f}" stop-color="{c}"/>' for i, c in enumerate(COLORS))
        defs = f'<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="512" y1="{top}" x2="512" y2="{bottom}">{stops}</linearGradient></defs>'
        paint = "url(#g)"
    body = "".join(polygon(q, paint) for q in quarters)
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{defs}{body}</svg>\n'


def document(name, layers):
    folder = os.path.join(HERE, name + ".icon")
    os.makedirs(os.path.join(folder, "Assets"), exist_ok=True)
    for layer, svg in layers.items():
        with open(os.path.join(folder, "Assets", layer + ".svg"), "w") as file:
            file.write(svg)
    content = {
        "fill": {"linear-gradient": ["srgb:0.15000,0.15000,0.17000,1.00000", "srgb:0.04700,0.04700,0.05900,1.00000"]},
        "groups": [
            {
                "name": layer,
                "layers": [{"image-name": layer + ".svg", "name": layer, "glass": False}],
                # Glass would dull the colours. The tile gets its light either way.
                "shadow": {"kind": "neutral", "opacity": 0.5},
                "specular": True,
                "translucency": {"enabled": False, "value": 0.5},
            }
            for layer in layers
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }
    with open(os.path.join(folder, "icon.json"), "w") as file:
        json.dump(content, file, indent=2)
        file.write("\n")


document("Whir", {"lit": picture([0], 185, 500), "rest": picture([1, 2, 3])})
document("Inverted", {"wheel": picture([0, 1, 2, 3], 170, 854)})
