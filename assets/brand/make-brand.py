#!/usr/bin/env python3
"""Draws the Bratty brand as plain SVG (no fonts needed). usage: bratty.py OUTDIR"""
import sys, pathlib
out = pathlib.Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
INK, INK2, CREAM, PINK, PLUM = "#17121F", "#2E2140", "#FFF4E8", "#FF3D71", "#C41F50"

def face(line, tongue, fold, anim=False):
    """The mark on a 1024 artboard: prompt wink, cursor eye, smirk, tongue."""
    eye = '<animate attributeName="opacity" values="1;1;0;0;1" keyTimes="0;.42;.44;.5;.52" dur="4s" repeatCount="indefinite"/>' if anim else ""
    pop = ('<animateTransform attributeName="transform" type="translate" values="0 -150;0 -150;0 12;0 0;0 0;0 -150" '
           'keyTimes="0;.56;.62;.66;.94;1" dur="4s" repeatCount="indefinite"/>') if anim else ""
    clip = '<clipPath id="m"><path d="M300 652Q512 772 724 628V900H300Z"/></clipPath>'
    return f'''<defs>{clip}</defs>
  <g clip-path="url(#m)"><g>{pop}<path d="M520 640H664V764A72 72 0 0 1 520 764Z" fill="{tongue}"/><path d="M592 700V768" stroke="{fold}" stroke-width="16" stroke-linecap="round"/></g></g>
  <path d="M308 312L436 412L308 512" fill="none" stroke="{line}" stroke-width="76" stroke-linecap="round" stroke-linejoin="round"/>
  <rect x="606" y="292" width="104" height="240" rx="26" fill="{line}">{eye}</rect>
  <path d="M308 652Q512 772 716 628" fill="none" stroke="{line}" stroke-width="64" stroke-linecap="round"/>'''

def letters(ink, tty):
    """Wordmark 'bratty', x-height 90, baseline 200, drawn with one round stroke."""
    b = "M14 40V200M14 155a45 45 0 1 0 90 0a45 45 0 1 0 -90 0"
    r = "M144 110V200M144 155a45 45 0 0 1 45 -45h6"
    a = "M218 155a45 45 0 1 0 90 0a45 45 0 1 0 -90 0M308 110V200"
    t = lambda x: f"M{x} 62V166a34 34 0 0 0 34 34h4"
    bar = "M352 110H508"  # one crossbar joins the two t's
    y = "M546 110V155a45 45 0 0 0 90 0M636 110V206a44 44 0 0 1 -44 44h-22"
    s = 'fill="none" stroke-width="25" stroke-linecap="round" stroke-linejoin="round"'
    return f'<path d="{b}{r}{a}" stroke="{ink}" {s}/><path d="{t(384)}{t(468)}{bar}{y}" stroke="{tty}" {s}/>'

def svg(w, h, body, vb=None, title="Bratty"):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{vb or f"0 0 {w} {h}"}" role="img" aria-label="{title}"><title>{title}</title>\n  {body}\n</svg>\n'

def tile(anim=False, c1=INK2, c2=INK):
    return f'''<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{c1}"/><stop offset="1" stop-color="{c2}"/></linearGradient></defs>
  <rect x="100" y="100" width="824" height="824" rx="186" fill="url(#g)"/>
  <rect x="103" y="103" width="818" height="818" rx="183" fill="none" stroke="#fff" stroke-opacity=".10" stroke-width="6"/>
  <g transform="translate(0 -34)">{face(CREAM, PINK, PLUM, anim)}</g>'''

def lockup(ink, tty, anim=False):
    # the tile without its margin, 200 high, then the word
    return f'<svg x="0" y="20" width="240" height="240" viewBox="100 100 824 824">{tile(anim)}</svg><g transform="translate(290 -5)">{letters(ink, tty)}</g>'

w = lambda n, s: (out / n).write_text(s)
w("icon.svg", svg(1024, 1024, tile()))
w("mark.svg", svg(1024, 1024, face(INK, PINK, PLUM), "200 200 624 680"))
w("mark-dark.svg", svg(1024, 1024, face(CREAM, PINK, PLUM), "200 200 624 680"))
w("mark-mono.svg", svg(1024, 1024, face("#000", "#000", "#fff"), "200 200 624 680"))
w("logo.svg", svg(944, 280, lockup(INK, "#E0245A")))
w("logo-dark.svg", svg(944, 280, lockup(CREAM, PINK)))
w("logo-animated.svg", svg(944, 280, lockup(INK, "#E0245A", True)))
w("logo-animated-dark.svg", svg(944, 280, lockup(CREAM, PINK, True)))
F = 'font-family="-apple-system,SF Pro Display,Helvetica,Arial,sans-serif"'
def banner(W, H, s, y):
    x = (W - 944 * s) / 2
    return svg(W, H, f'''<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#2E2140"/><stop offset="1" stop-color="#100C17"/></linearGradient></defs><rect width="{W}" height="{H}" fill="url(#bg)"/>
  <g transform="translate({x} {y}) scale({s})">{lockup(CREAM, PINK)}</g>
  <text x="{W/2}" y="{y+280*s+82}" text-anchor="middle" {F} font-size="38" font-weight="500" fill="{CREAM}" fill-opacity=".82">The terminal for agents that want attention.</text>''')
w("social-preview.svg", banner(1280, 640, .85, 150))
