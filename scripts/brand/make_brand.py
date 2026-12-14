#!/usr/bin/env python3
"""Draws docs/brand and the app's wordmark asset from the app icon art; text is converted to outlines, so no font is needed to render the files.

Needs fonttools (pip install fonttools) and two SIL Open Font License fonts from github.com/google/fonts:
  ofl/spacegrotesk/SpaceGrotesk[wght].ttf   (the wordmark)
  ofl/manrope/Manrope[wght].ttf             (the line on the social image)
Usage: make_brand.py FONT_DIR   (run from the repository root)
"""
import os, shutil, sys
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen

# Colours come from App/Resources/AppIcon.icon/icon.json: a display-p3 gradient 0.20,0.22,0.36 -> 0.05,0.06,0.14 under white art.
TOP, BOTTOM = "#33385C", "#0D0F24"
INK_LIGHT, INK_DARK = "#14162E", "#F4F5FF"
WAVE_LIGHT, WAVE_DARK = "#4A52A0", "#A9B1FF"
TAGLINE = "#C9CEFF"
# The icon's seven waveform bars as (x, height) on its 1024 grid; the wordmark reuses them so the proportions match.
BARS = [(240, 90), (325, 200), (410, 320), (490, 420), (570, 280), (655, 180), (740, 100)]

def font(path, wght):
    return instantiateVariableFont(TTFont(path), {"wght": wght})

def outline(f, text, size, x=0.0, baseline=0.0, tracking=0.0):
    """Path data for text set on one baseline; returns (d, advance)."""
    gs = f.getGlyphSet(); cmap = f.getBestCmap(); k = size / f["head"].unitsPerEm
    parts, pen_x = [], x
    for ch in text:
        name = cmap[ord(ch)]
        pen = SVGPathPen(gs, ntos=lambda v: f"{v:.2f}".rstrip("0").rstrip("."))
        gs[name].draw(TransformPen(pen, (k, 0, 0, -k, pen_x, baseline)))
        parts.append(pen.getCommands())
        pen_x += gs[name].width * k + tracking
    return " ".join(p for p in parts if p), pen_x - x - tracking

def icon_body(gid):
    wave = "".join(f'<rect x="{ax}" y="{512 - ah / 2}" width="44" height="{ah}" rx="22" fill="#fff"/>' for ax, ah in BARS)
    return (f'<defs><linearGradient id="{gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{TOP}"/><stop offset="1" stop-color="{BOTTOM}"/></linearGradient></defs>'
            f'<rect width="1024" height="1024" rx="230" fill="url(#{gid})"/>'
            f'<circle cx="512" cy="512" r="330" fill="none" stroke="#fff" stroke-opacity=".55" stroke-width="56"/>{wave}')

def icon_svg():
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024" role="img" aria-label="Meeting Recorder app icon">'
            f'{icon_body("bg")}</svg>')

def icon_group(size):
    """The icon as a scaled group; a nested svg would break some renderers' gradients."""
    return f'<g transform="scale({size / 1024})">{icon_body("ibg%d" % size)}</g>'

def bars(x, y, h, fill):
    s = h / 420.0
    out = "".join(f'<rect x="{x + (ax - 240) * s:.2f}" y="{y + (420 - ah) / 2 * s:.2f}" width="{44 * s:.2f}" height="{ah * s:.2f}" rx="{22 * s:.2f}" fill="{fill}"/>' for ax, ah in BARS)
    return out, 544 * s

def wordmark(dark, grotesk):
    """Returns (inner svg, width, height): Meeting, the icon's bars, Recorder."""
    ink, acc = (INK_DARK, WAVE_DARK) if dark else (INK_LIGHT, WAVE_LIGHT)
    d1, w1 = outline(grotesk, "Meeting", 64, 0, 64, -1)
    g, gw = bars(w1 + 22, 8, 64, acc)
    d2, w2 = outline(grotesk, "Recorder", 64, w1 + 22 + gw + 22, 64, -1)
    return f'<path d="{d1}" fill="{ink}"/>{g}<path d="{d2}" fill="{ink}"/>', w1 + 44 + gw + w2, 84

def svg(w, h, inner, label, pad=6):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{-pad} {-pad} {w + 2 * pad} {h + 2 * pad}" width="{w + 2 * pad:.0f}" height="{h + 2 * pad:.0f}" role="img" aria-label="{label}">{inner}</svg>')

def logo(dark, grotesk):
    inner, w, h = wordmark(dark, grotesk)
    return svg(96 + 22 + w, max(96, h), f'{icon_group(96)}<g transform="translate({96 + 22},{(96 - h) / 2 + 2:.1f})">{inner}</g>', "Meeting Recorder")

def social(grotesk, manrope):
    inner, w, h = wordmark(True, grotesk)
    s = min(2.0, (1280 - 2 * 110 - 224 - 36) / w)
    tag, tw = outline(manrope, "Record meetings. Keep them on your Mac.", 34, 0, 34, 0)
    x0 = (1280 - (224 + 36 + w * s)) / 2
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1280 640" width="1280" height="640" role="img" aria-label="Meeting Recorder: record meetings and keep them on your Mac">'
            f'<defs><linearGradient id="sbg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{TOP}"/><stop offset="1" stop-color="{BOTTOM}"/></linearGradient></defs>'
            f'<rect width="1280" height="640" fill="url(#sbg)"/>'
            f'<g transform="translate({x0:.1f},208)">{icon_group(224)}</g>'
            f'<g transform="translate({x0 + 260:.1f},{208 + 112 - 42 * s / 2 - 18:.1f}) scale({s})">{inner}</g>'
            f'<g transform="translate({(1280 - tw) / 2:.1f},500)"><path d="{tag}" fill="{TAGLINE}"/></g></svg>')

if __name__ == "__main__":
    fd = sys.argv[1]
    grotesk = font(f"{fd}/SpaceGrotesk[wght].ttf", 700)
    manrope = font(f"{fd}/Manrope[wght].ttf", 500)
    out, assets = "docs/brand", "App/Resources/Assets.xcassets/Wordmark.imageset"
    def write(path, text):
        with open(path, "w") as f: f.write(text + "\n")
    write(f"{out}/icon.svg", icon_svg())
    for dark in (False, True):
        t = "dark" if dark else "light"
        inner, w, h = wordmark(dark, grotesk)
        write(f"{out}/wordmark-{t}.svg", svg(w, h, inner, "Meeting Recorder"))
        write(f"{out}/logo-{t}.svg", logo(dark, grotesk))
        shutil.copyfile(f"{out}/wordmark-{t}.svg", f"{assets}/wordmark-{t}.svg")
    write(f"{out}/social.svg", social(grotesk, manrope))
