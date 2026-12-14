#!/usr/bin/env python3
"""Draws docs/brand from the app icon art: text is converted to outlines, so no font is needed to render the files.

Needs fonttools (pip install fonttools) and the OFL fonts named below; pass the folder that holds them.
Usage: make_brand.py FONT_DIR OUT_DIR [direction]
"""
import sys, os
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

# Colours come from App/Resources/AppIcon.icon/icon.json: a display-p3 gradient 0.20,0.22,0.36 -> 0.05,0.06,0.14 under white art.
TOP, BOTTOM = "#33385C", "#0D0F24"
INK_LIGHT, INK_DARK = "#14162E", "#F4F5FF"
ACCENT_LIGHT, ACCENT_DARK = "#4A52A0", "#A9B1FF"

def font(path, wght=None):
    f = TTFont(path)
    if wght is not None and "fvar" in f:
        f = instantiateVariableFont(f, {"wght": wght})
    return f

def outline(f, text, size, x=0.0, baseline=0.0, tracking=0.0):
    """Path data for text set on one baseline; returns (d, advance)."""
    gs = f.getGlyphSet(); cmap = f.getBestCmap(); upm = f["head"].unitsPerEm; k = size / upm
    parts, pen_x = [], x
    for ch in text:
        name = cmap[ord(ch)]
        pen = SVGPathPen(gs, ntos=lambda v: f"{v:.2f}".rstrip("0").rstrip("."))
        gs[name].draw(TransformPen(pen, (k, 0, 0, -k, pen_x, baseline)))
        parts.append(pen.getCommands())
        pen_x += gs[name].width * k + tracking
    return " ".join(p for p in parts if p), pen_x - x - tracking

def bars(x, y, h, fill, scale=None):
    """The icon's seven waveform bars, scaled from the 1024 art so the bar heights stay in the icon's proportions."""
    art = [(240, 90), (325, 200), (410, 320), (490, 420), (570, 280), (655, 180), (740, 100)]
    s = h / 420.0
    out = []
    for ax, ah in art:
        out.append(f'<rect x="{x + (ax - 240) * s:.2f}" y="{y + (420 - ah) / 2 * s:.2f}" width="{44 * s:.2f}" height="{ah * s:.2f}" rx="{22 * s:.2f}" fill="{fill}"/>')
    return "".join(out), 544 * s

def icon_body(gid):
    wave = "".join(f'<rect x="{ax}" y="{512 - ah / 2}" width="44" height="{ah}" rx="22" fill="#fff"/>'
                   for ax, ah in [(240, 90), (325, 200), (410, 320), (490, 420), (570, 280), (655, 180), (740, 100)])
    return (f'<defs><linearGradient id="{gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{TOP}"/><stop offset="1" stop-color="{BOTTOM}"/></linearGradient></defs>'
            f'<rect width="1024" height="1024" rx="230" fill="url(#{gid})"/>'
            f'<circle cx="512" cy="512" r="330" fill="none" stroke="#fff" stroke-opacity=".55" stroke-width="56"/>{wave}')

def icon_svg():
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024" role="img" aria-label="Meeting Recorder app icon">'
            f'{icon_body("bg")}</svg>')

def icon_group(size):
    """The icon as a scaled group, for the logo and the social image; a nested svg would break some renderers' gradients."""
    return f'<g transform="scale({size / 1024})">{icon_body("ibg%d" % size)}</g>'

def wordmark(direction, dark, fonts):
    """Returns (inner svg, width, height) of the wordmark alone."""
    ink = INK_DARK if dark else INK_LIGHT
    acc = ACCENT_DARK if dark else ACCENT_LIGHT
    if direction == "a":    # Manrope: Meeting bold, Recorder light, one weight apart
        fb, fl = font(fonts["manrope"], 800), font(fonts["manrope"], 400)
        d1, w1 = outline(fb, "Meeting", 64, 0, 64, -1)
        d2, w2 = outline(fl, "Recorder", 64, w1 + 18, 64, -1)
        return f'<path d="{d1}" fill="{ink}"/><path d="{d2}" fill="{acc}"/>', w1 + 18 + w2, 84
    if direction == "b":    # Space Grotesk bold, the icon's waveform standing in as a pause mark between the words
        f = font(fonts["grotesk"], 700)
        d1, w1 = outline(f, "Meeting", 64, 0, 64, -1)
        g, gw = bars(w1 + 22, 8, 64, acc)
        d2, w2 = outline(f, "Recorder", 64, w1 + 22 + gw + 22, 64, -1)
        return f'<path d="{d1}" fill="{ink}"/>{g}<path d="{d2}" fill="{ink}"/>', w1 + 44 + gw + w2, 84
    if direction == "c":    # Instrument Serif, with the icon's ring as the dot of a small record mark
        f = font(fonts["serif"])
        d1, w1 = outline(f, "Meeting Recorder", 76, 0, 66, 0)
        r = 9
        return (f'<path d="{d1}" fill="{ink}"/><circle cx="{w1 + 22}" cy="{66 - 21}" r="{r}" fill="none" stroke="{acc}" stroke-width="5"/>'), w1 + 40, 90
    raise SystemExit("direction a, b or c")

def svg(w, h, inner, label, pad=6, defs=""):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{-pad} {-pad} {w + 2 * pad} {h + 2 * pad}" width="{w + 2 * pad:.0f}" height="{h + 2 * pad:.0f}" role="img" aria-label="{label}">{defs}{inner}</svg>')

def logo(direction, dark, fonts):
    inner, w, h = wordmark(direction, dark, fonts)
    ic = icon_group(96)
    return svg(96 + 22 + w, max(96, h), f'<g transform="translate(0,0)">{ic}</g><g transform="translate({96 + 22},{(96 - h) / 2 + 2:.1f})">{inner}</g>', "Meeting Recorder")

def social(direction, fonts):
    inner, w, h = wordmark(direction, True, fonts)
    s = min(2.0, (1280 - 2 * 110 - 224 - 36) / w)
    f = font(fonts["manrope"], 500)
    tag, tw = outline(f, "Record meetings. Keep them on your Mac.", 34, 0, 34, 0)
    total = 224 + 36 + w * s
    x0 = (1280 - total) / 2
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1280 640" width="1280" height="640" role="img" aria-label="Meeting Recorder: record meetings and keep them on your Mac">'
            f'<defs><linearGradient id="sbg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{TOP}"/><stop offset="1" stop-color="{BOTTOM}"/></linearGradient></defs>'
            f'<rect width="1280" height="640" fill="url(#sbg)"/>'
            f'<g transform="translate({x0:.1f},208)">{icon_group(224)}</g>'
            f'<g transform="translate({x0 + 260:.1f},{208 + 112 - 42 * s / 2 - 18:.1f}) scale({s})">{inner}</g>'
            f'<g transform="translate({(1280 - tw) / 2:.1f},500)"><path d="{tag}" fill="#C9CEFF"/></g></svg>')

if __name__ == "__main__":
    fd, out = sys.argv[1], sys.argv[2]
    pick = sys.argv[3] if len(sys.argv) > 3 else "a"
    fonts = {"manrope": f"{fd}/Manrope%5Bwght%5D.ttf", "grotesk": f"{fd}/SpaceGrotesk%5Bwght%5D.ttf", "serif": f"{fd}/InstrumentSerif-Regular.ttf"}
    os.makedirs(out, exist_ok=True)
    w = lambda n, s: open(f"{out}/{n}", "w").write(s + "\n")
    if pick == "preview":
        for d in "abc":
            for dark in (False, True):
                inner, wd, h = wordmark(d, dark, fonts)
                w(f"preview-{d}-{'dark' if dark else 'light'}.svg", svg(wd, h, inner, "Meeting Recorder"))
    else:
        w("icon.svg", icon_svg())
        for dark in (False, True):
            t = "dark" if dark else "light"
            inner, wd, h = wordmark(pick, dark, fonts)
            w(f"wordmark-{t}.svg", svg(wd, h, inner, "Meeting Recorder"))
            w(f"logo-{t}.svg", logo(pick, dark, fonts))
        w("social.svg", social(pick, fonts))
