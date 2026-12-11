#!/usr/bin/env python3
"""Renders the Talkative app icon for every target into Graphics/AppIcon.iconset.

The artwork is three layers drawn on a 1024-unit square:
  Back    gradient field
  Middle  speech bubble
  Front   voice waveform

Requires: rsvg-convert (brew install librsvg) and the Xcode command line tools.
Run:      python3 Graphics/AppIcon.iconset/Source/make.py
"""
import subprocess
import tempfile
from pathlib import Path

SRC = Path(__file__).resolve().parent
OUT = SRC.parent

DEFS = """
<defs>
  <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0" stop-color="#3A1C9C"/>
    <stop offset="0.55" stop-color="#7B2FF7"/>
    <stop offset="1" stop-color="#F0368C"/>
  </linearGradient>
  <radialGradient id="glow" cx="0.25" cy="0.15" r="0.8">
    <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.30"/>
    <stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="bubble" gradientUnits="userSpaceOnUse" x1="0" y1="228" x2="0" y2="830">
    <stop offset="0" stop-color="#FFFFFF"/>
    <stop offset="1" stop-color="#EFE8FF"/>
  </linearGradient>
  <linearGradient id="wave" gradientUnits="userSpaceOnUse" x1="260" y1="0" x2="764" y2="0">
    <stop offset="0" stop-color="#5B2BE0"/>
    <stop offset="1" stop-color="#F0368C"/>
  </linearGradient>
  <filter id="soft" x="-20%" y="-20%" width="140%" height="150%">
    <feDropShadow dx="0" dy="18" stdDeviation="22" flood-color="#1B0B55" flood-opacity="0.35"/>
  </filter>
  <filter id="macshadow" x="-20%" y="-20%" width="140%" height="140%">
    <feDropShadow dx="0" dy="10" stdDeviation="10" flood-color="#000" flood-opacity="0.30"/>
  </filter>
</defs>
"""

# Waveform: (height) per bar, centred on y=468.
BARS = [84, 190, 310, 150, 350, 230, 120, 70]
BAR_W, BAR_GAP, MID_Y = 42, 24, 468


def back(w, h):
    return (f'<rect width="{w}" height="{h}" fill="url(#bg)"/>'
            f'<rect width="{w}" height="{h}" fill="url(#glow)"/>')


def middle(shadow=True):
    f = ' filter="url(#soft)"' if shadow else ''
    return (f'<g{f} fill="url(#bubble)">'
            '<rect x="192" y="228" width="640" height="480" rx="150"/>'
            '<path d="M312 640 L262 822 Q258 838 274 830 L500 700 Z" '
            'stroke="url(#bubble)" stroke-width="20" stroke-linejoin="round"/>'
            '</g>')


def front():
    total = len(BARS) * BAR_W + (len(BARS) - 1) * BAR_GAP
    x = 512 - total / 2
    out = ['<g fill="url(#wave)">']
    for bh in BARS:
        out.append(f'<rect x="{x:.1f}" y="{MID_Y - bh / 2:.1f}" width="{BAR_W}" '
                   f'height="{bh}" rx="{BAR_W / 2}"/>')
        x += BAR_W + BAR_GAP
    out.append('</g>')
    return ''.join(out)


def art(layers, w, h, scale=1.0, cx=None):
    """Place the 1024-unit artwork centred in a w x h canvas."""
    s = min(w, h) / 1024 * scale
    cx = w / 2 if cx is None else cx
    tx, ty = cx - 512 * s, h / 2 - 512 * s
    body = ''
    if 'back' in layers:
        body += back(w, h)
    inner = ''
    if 'middle' in layers:
        inner += middle()
    if 'front' in layers:
        inner += front()
    if inner:
        body += f'<g transform="translate({tx:.2f} {ty:.2f}) scale({s:.5f})">{inner}</g>'
    return body


def svg(w, h, body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
            f'viewBox="0 0 {w} {h}">{DEFS}{body}</svg>')


def render(svg_text, path, px_w, px_h, opaque=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile('w', suffix='.svg', delete=False) as f:
        f.write(svg_text)
    subprocess.run(['rsvg-convert', '-w', str(px_w), '-h', str(px_h), f.name, '-o', str(path)],
                   check=True)
    Path(f.name).unlink()
    if opaque:
        subprocess.run(['swift', str(SRC / 'flatten.swift'), str(path)], check=True)


ALL = ('back', 'middle', 'front')


def mac():
    # Rounded-rect tile on a transparent canvas, per the macOS icon grid.
    body = ('<g filter="url(#macshadow)"><clipPath id="tile">'
            '<rect x="100" y="100" width="824" height="824" rx="185"/></clipPath>'
            '<g clip-path="url(#tile)"><g transform="translate(100 100) scale(0.8046875)">'
            + art(ALL, 1024, 1024) + '</g></g></g>')
    text = svg(1024, 1024, body)
    for pt in (16, 32, 128, 256, 512):
        render(text, OUT / f'icon_{pt}x{pt}.png', pt, pt)
        render(text, OUT / f'icon_{pt}x{pt}@2x.png', pt * 2, pt * 2)


def square(folder):
    # Full-bleed, opaque; the system applies the mask (rounded rect / circle).
    render(svg(1024, 1024, art(ALL, 1024, 1024)), OUT / folder / 'AppIcon-1024.png',
           1024, 1024, opaque=True)


def layered(folder, w, h, sizes, scale=1.0):
    for name, layers in (('Back', ('back',)), ('Middle', ('middle',)), ('Front', ('front',))):
        text = svg(w, h, art(layers, w, h, scale))
        for suffix, k in sizes:
            render(text, OUT / folder / f'{name}{suffix}.png', w * k, h * k,
                   opaque=(name == 'Back'))


def top_shelf(name, w, h):
    icon_cx = w / 2 - 330
    body = art(ALL, w, h, scale=0.78, cx=icon_cx)
    body += (f'<text x="{icon_cx + 250}" y="{h / 2 + 62}" font-family="SF Pro Display, '
             f'Helvetica Neue, Helvetica" font-weight="700" font-size="176" '
             f'letter-spacing="-3" fill="#FFFFFF">Talkative</text>')
    text = svg(w, h, body)
    render(text, OUT / 'tvOS' / f'{name}.png', w, h, opaque=True)
    render(text, OUT / 'tvOS' / f'{name}@2x.png', w * 2, h * 2, opaque=True)


if __name__ == '__main__':
    mac()
    square('iOS')        # iPhone + iPad
    square('watchOS')
    layered('visionOS', 1024, 1024, [('', 1)])
    layered('tvOS/Icon', 400, 240, [('', 1), ('@2x', 2)], scale=1.12)
    layered('tvOS/AppStore', 1280, 768, [('', 1)], scale=1.12)
    top_shelf('TopShelf', 1920, 720)
    top_shelf('TopShelfWide', 2320, 720)
    (SRC / 'AppIcon.svg').write_text(svg(1024, 1024, art(ALL, 1024, 1024)))
    print('Rendered into', OUT)
