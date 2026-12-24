#!/usr/bin/env python3
"""Build the README diagrams as .excalidraw scenes (light + dark).

Usage: python3 docs/diagrams/gen.py [OUTDIR]   (default: docs/diagrams)
Writes each scene of SCENES as NAME.excalidraw and NAME-dark.excalidraw. Layout as code: fixed
coordinates, fixed seeds, so a second run gives the same files. Excalifont, sketchy strokes (Excalidraw style).
Then render.py exports each scene to SVG. Hand edits to a scene are overwritten: change this file instead.
"""

import json
import random
import sys

LIGHT = {"bg": "#ffffff", "ink": "#1e1e1e", "muted": "#6b737c", "claude": "#d97757", "stop": "#c92a2a"}
DARK = {"bg": "#0d1117", "ink": "#d0d7de", "muted": "#8b949e", "claude": "#d97757", "stop": "#ff8787"}
# light fill -> dark fill (same hue, low luminance)
FILLS = {
    "blue": ("#a5d8ff", "#1b3a57"),
    "green": ("#b2f2bb", "#1d4428"),
    "teal": ("#c3fae8", "#143f37"),
    "red": ("#ffc9c9", "#562525"),
    "violet": ("#d0bfff", "#35275c"),
    "yellow": ("#ffec99", "#4a3f12"),
    "claude": ("#f9d9cb", "#5c2f1f"),
    "gray": ("#e9ecef", "#262c33"),
    "none": ("transparent", "transparent"),
}
EXCALIFONT = 5
CHAR_W = 0.5  # average glyph width / font size, enough to size free text


class Scene:
    def __init__(self, dark):
        self.dark = dark
        self.pal = DARK if dark else LIGHT
        self.els = []
        self.n = 0
        self.rnd = random.Random(42)

    def _base(self, kind, x, y, w, h, **kw):
        self.n += 1
        el = {
            "id": f"{kind[:2]}{self.n}",
            "type": kind,
            "x": x,
            "y": y,
            "width": w,
            "height": h,
            "angle": 0,
            "strokeColor": self.pal["ink"],
            "backgroundColor": "transparent",
            "fillStyle": "solid",
            "strokeWidth": 2,
            "strokeStyle": "solid",
            "roughness": 1,
            "opacity": 100,
            "groupIds": [],
            "frameId": None,
            "roundness": None,
            "seed": self.rnd.randint(1, 2**31 - 1),
            "version": 1,
            "versionNonce": self.rnd.randint(1, 2**31 - 1),
            "isDeleted": False,
            "boundElements": [],
            "updated": 1,
            "link": None,
            "locked": False,
        }
        el.update(kw)
        self.els.append(el)
        return el

    def text(self, x, y, s, size=20, align="left", w=None, color=None, container=None, valign="top"):
        lines = s.split("\n")
        h = len(lines) * size * 1.25
        if w is None:
            w = max(len(line) for line in lines) * size * CHAR_W
        return self._base(
            "text",
            x,
            y,
            w,
            h,
            text=s,
            originalText=s,
            fontSize=size,
            fontFamily=EXCALIFONT,
            textAlign=align,
            verticalAlign=valign,
            containerId=container,
            lineHeight=1.25,
            autoResize=True,
            strokeColor=self.pal.get(color, color) or self.pal["ink"],
        )

    def note(self, x, y, s, size=18, color="muted"):
        return self.text(x, y, s, size=size, color=color)

    def box(self, x, y, w, h, label="", fill="gray", size=20, dashed=False, ellipse=False, stroke=None, width=2):
        el = self._base(
            "ellipse" if ellipse else "rectangle",
            x,
            y,
            w,
            h,
            backgroundColor=FILLS[fill][1 if self.dark else 0],
            strokeStyle="dashed" if dashed else "solid",
            strokeWidth=width,
            strokeColor=self.pal.get(stroke, stroke) or self.pal["ink"],
            roundness=None if ellipse else {"type": 3},
        )
        if label:
            th = (label.count("\n") + 1) * size * 1.25
            t = self.text(
                x + 6, y + (h - th) / 2, label, size=size, align="center", w=w - 12, container=el["id"], valign="middle"
            )
            el["boundElements"].append({"type": "text", "id": t["id"]})
        return el

    def frame(self, x, y, w, h, title, size=22, stroke="muted", width=2, dashed=True):
        el = self.box(x, y, w, h, fill="none", dashed=dashed, stroke=stroke, width=width)
        self.text(x + 14, y + 10, title, size=size, color=stroke)
        return el

    def arrow(self, pts, both=False, dashed=False, start=None, end=None, color=None):
        x0, y0 = pts[0]
        rel = [[px - x0, py - y0] for px, py in pts]
        xs = [p[0] for p in rel]
        ys = [p[1] for p in rel]
        el = self._base(
            "arrow",
            x0,
            y0,
            max(xs) - min(xs),
            max(ys) - min(ys),
            points=rel,
            lastCommittedPoint=None,
            startArrowhead="arrow" if both else None,
            endArrowhead="arrow",
            elbowed=False,
            strokeStyle="dashed" if dashed else "solid",
            strokeColor=self.pal.get(color, color) or self.pal["ink"],
            roundness={"type": 2} if len(pts) == 2 else None,
            startBinding=None,
            endBinding=None,
        )
        for key, tgt in (("startBinding", start), ("endBinding", end)):
            if tgt is not None:
                el[key] = {"elementId": tgt["id"], "focus": 0, "gap": 4}
                tgt["boundElements"].append({"type": "arrow", "id": el["id"]})
        return el

    def doc(self):
        return {
            "type": "excalidraw",
            "version": 2,
            "source": "https://excalidraw.com",
            "elements": self.els,
            "appState": {"viewBackgroundColor": self.pal["bg"], "gridSize": None},
            "files": {},
        }


def functional(dark):
    """The owner's path through the app. Drawn tall: on a phone the README is about 360 px wide."""
    s = Scene(dark)
    s.text(40, 20, "Wealth Manager SH: how it works for you", size=30)
    s.note(40, 64, "solid: the iPhone app (this repository) · dashed: outside it", size=20)

    s.frame(40, 110, 420, 790, "On your iPhone", dashed=False)
    setup = s.box(60, 160, 380, 100, "1. Set up: backend address\nand client certificate", fill="claude", size=22)
    banks = s.box(60, 310, 380, 100, "2. Add or repair a bank", fill="blue", size=22)
    refresh = s.box(60, 460, 380, 100, "3. Refresh, and keep\na copy on the phone", fill="blue", size=22)
    see = s.box(
        60, 610, 380, 130, "4. See net worth, accounts,\ntransactions, spending,\ninvestments, history", fill="green", size=22
    )
    edit = s.box(60, 790, 380, 90, "5. Correct categories\nand credit types", fill="teal", size=22)

    s.frame(540, 260, 260, 640, "Outside the app")
    page = s.box(560, 310, 220, 100, "Powens page:\nbank sign-in", fill="violet", size=22, dashed=True)
    backend = s.box(560, 460, 220, 420, "Your own\nbackend:\nstores the\nbank data\nand your\ncorrections", fill="yellow", size=22, dashed=True)

    s.arrow([(250, 260), (250, 310)], start=setup, end=banks)
    s.arrow([(250, 410), (250, 460)], start=banks, end=refresh)
    s.arrow([(250, 560), (250, 610)], start=refresh, end=see)
    s.arrow([(250, 740), (250, 790)], start=see, end=edit)
    s.arrow([(440, 360), (560, 360)], start=banks, end=page)
    s.arrow([(670, 410), (670, 460)], start=page, end=backend)
    s.arrow([(560, 510), (440, 510)], start=backend, end=refresh)
    s.arrow([(440, 835), (560, 835)], start=edit, end=backend)
    return s.doc()


def architecture(dark):
    """The parts and who calls whom. Drawn tall, same reason."""
    s = Scene(dark)
    s.text(40, 20, "Wealth Manager SH: what it is made of", size=30)
    s.note(40, 64, "solid: the iPhone app (this repository) · dashed: outside it", size=20)

    s.frame(40, 110, 760, 320, "iPhone app", dashed=False)
    app = s.box(60, 160, 720, 70, "App/: SwiftUI screens", fill="blue", size=22)
    keychain = s.box(120, 290, 190, 120, "Keychain:\nclient\ncertificate", fill="claude", size=22)
    core = s.box(355, 290, 210, 120, "WealthCore/:\nAPI client,\ncalculations", fill="green", size=22)
    files = s.box(610, 290, 170, 120, "Files: cache,\nunsent edits", fill="teal", size=22)

    s.frame(130, 510, 670, 310, "Your backend")
    caddy = s.box(355, 560, 210, 90, "Caddy: checks\nthe certificate", fill="yellow", size=22, dashed=True)
    server = s.box(355, 710, 210, 90, "Backend app:\n/api/*", fill="yellow", size=22, dashed=True)
    db = s.box(610, 710, 170, 90, "SQLite", fill="gray", size=22, dashed=True)

    powens = s.box(
        40, 900, 760, 100, "Powens: bank connection service\nbank sign-in page, bank data", fill="violet", size=22, dashed=True
    )

    s.arrow([(460, 230), (460, 290)], start=app, end=core)
    s.arrow([(310, 350), (355, 350)], start=keychain, end=core)
    s.arrow([(565, 350), (610, 350)], both=True, start=core, end=files)
    s.arrow([(460, 410), (460, 560)], start=core, end=caddy)
    s.note(476, 456, "HTTPS + client certificate", size=20)
    s.arrow([(460, 650), (460, 710)], start=caddy, end=server)
    s.arrow([(565, 755), (610, 755)], both=True, start=server, end=db)
    s.arrow([(460, 800), (460, 900)], start=server, end=powens)
    s.note(476, 834, "refresh, sign-in link,\ninvestments", size=20)
    s.arrow([(160, 900), (160, 605), (355, 605)], start=powens, end=caddy)
    s.note(176, 660, "bank data by\nsigned webhook", size=20)
    s.arrow([(85, 230), (85, 900)], start=app, end=powens)
    s.note(100, 456, "opens the sign-in page", size=20)
    return s.doc()


SCENES = (("functional", functional), ("architecture", architecture))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "docs/diagrams"
    for name, fn in SCENES:
        for dark, suffix in ((False, ""), (True, "-dark")):
            with open(f"{out}/{name}{suffix}.excalidraw", "w") as f:
                json.dump(fn(dark), f, indent=1)
                f.write("\n")


if __name__ == "__main__":
    main()
