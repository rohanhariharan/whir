#!/usr/bin/env python3
"""Draws Jet's icon as an Icon Composer document: a jet climbing, with a block
cursor for its exhaust, over soft splotches of a horizon at dusk.

The jet is white on the splotches, in colour on black when macOS shows dark
icons, and glass in the clear and tinted styles. Run Scripts/build-icon.sh,
which calls this."""
import json, os, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.join(HERE, "Jet.icon", "Assets")

HORIZON = ("#101a3a", [("#2457c5", 520, 480, 620, 1), ("#ff6a3d", 180, 920, 520, .95), ("#ffb35c", 660, 960, 420, .9), ("#0a0d20", 850, 120, 520, .9)])
# The same places, bright enough to be seen as a shape on black.
LIT = ("#6f8dff", [("#4c9bff", 520, 420, 560, 1), ("#ff6a3d", 200, 800, 520, 1), ("#ffc06a", 660, 860, 420, 1), ("#a9d4ff", 780, 200, 480, .9)])

JET = ('<g transform="translate(512 512) scale(1.1) translate(-512 -516)">'
       '<polygon points="512,196 556,290 560,412 790,588 790,626 560,566 552,646 512,630 472,646 464,566 234,626 234,588 464,412 468,290" '
       'fill="#fff" stroke="#fff" stroke-width="40" stroke-linejoin="round"/>'
       '<rect x="468" y="696" width="88" height="140" rx="12" fill="#fff"/></g>')


def svg(defs, body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><defs>{defs}</defs>{body}</svg>\n'


def splotches(mix):
    base, spots = mix
    square = '<rect width="1024" height="1024" fill="{}"/>'
    defs, body = "", square.format(base)
    for i, (colour, x, y, reach, strength) in enumerate(spots):
        # Places were set on the drafts' tile, which had a margin around it.
        x, y, reach = (x - 100) * 1024 / 824, (y - 100) * 1024 / 824, reach * 1024 / 824
        stops = "".join(f'<stop offset="{o}" stop-color="{colour}" stop-opacity="{strength * a:.3f}"/>'
                        for o, a in [(0, 1), (.2, .9), (.4, .66), (.6, .36), (.8, .12), (1, 0)])
        defs += f'<radialGradient id="s{i}" gradientUnits="userSpaceOnUse" cx="{x:.0f}" cy="{y:.0f}" r="{reach:.0f}">{stops}</radialGradient>'
        body += square.format(f"url(#s{i})")
    return svg(defs, body)


def look(default, dark, tinted):
    return [{"value": default}, {"appearance": "dark", "value": dark}, {"appearance": "tinted", "value": tinted}]


def group(name, image, hidden, glass):
    return {
        "name": name,
        "layers": [{"image-name": image, "name": name, "glass": glass, "hidden-specializations": look(*hidden)}],
        "shadow": {"kind": "neutral", "opacity": 0.5},
        "specular": True,
        "translucency": {"enabled": glass, "value": 0.5},
    }


os.makedirs(ASSETS, exist_ok=True)
for name, content in {"white": svg("", JET), "sky": splotches(HORIZON), "lit": splotches(LIT)}.items():
    with open(os.path.join(ASSETS, name + ".svg"), "w") as file:
        file.write(content)
# Splotches as pixels, so every renderer draws the same blur.
subprocess.run(["swift", os.path.join(HERE, "layers.swift"), ASSETS], check=True)
BLACK = {"solid": "srgb:0.00000,0.00000,0.00000,1.00000"}
with open(os.path.join(HERE, "Jet.icon", "icon.json"), "w") as file:
    json.dump({
        "fill-specializations": look(BLACK, BLACK, "automatic"),
        "groups": [
            group("white", "white.svg", (False, True, True), False),
            group("color", "color.png", (True, False, True), False),
            group("glass", "white.svg", (True, True, False), True),
            group("sky", "sky.png", (False, True, True), False),
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }, file, indent=2)
    file.write("\n")
