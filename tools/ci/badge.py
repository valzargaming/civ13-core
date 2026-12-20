"""Write the BYOND build badge: the pinned build CI compiled with, and whether it passed.

python3 tools/ci/badge.py --result passing|failing --out byond-build.svg
"""
import argparse
import json
from pathlib import Path
from xml.sax.saxutils import escape

COLOURS = {'passing': '#2ea44f', 'failing': '#cb2431'}


def text_width(text):
    # Verdana 11px averages about 6.5 px a character; badges only need a close fit.
    return int(len(text) * 6.5) + 10


def badge(label, message, colour):
    left, right = text_width(label), text_width(message)
    total = left + right
    label, message = escape(label), escape(message)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{total}" height="20" role="img" aria-label="{label}: {message}">
<title>{label}: {message}</title>
<linearGradient id="s" x2="0" y2="100%"><stop offset="0" stop-color="#bbb" stop-opacity=".1"/><stop offset="1" stop-opacity=".1"/></linearGradient>
<clipPath id="r"><rect width="{total}" height="20" rx="3" fill="#fff"/></clipPath>
<g clip-path="url(#r)"><rect width="{left}" height="20" fill="#555"/><rect x="{left}" width="{right}" height="20" fill="{colour}"/><rect width="{total}" height="20" fill="url(#s)"/></g>
<g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11">
<text x="{left / 2}" y="14">{label}</text><text x="{left + right / 2}" y="14">{message}</text></g>
</svg>
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--result', required=True, choices=sorted(COLOURS))
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    version = json.loads((root / 'tools/byond/version.json').read_text(encoding='utf-8'))['version']
    args.out.write_text(badge(f'BYOND {version}', args.result, COLOURS[args.result]), encoding='utf-8')


if __name__ == '__main__':
    main()
