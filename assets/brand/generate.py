"""Build Orbit SVGs, web icons and the native asset catalog."""

import argparse
from io import BytesIO
import json
from pathlib import Path
import shutil
import xml.etree.ElementTree as ET


BRAND = Path(__file__).resolve().parent
ROOT = BRAND.parents[1]
WEB = ROOT / "apps/web/public/brand"
NATIVE = ROOT / "apps/ios/Barya/Assets.xcassets"
SOURCE = BRAND / "source"
BASE = json.loads((ROOT / "packages/design-tokens/tokens.json").read_text())["base"]

FRONT = (
    "M10 56C31 36 68 15 108 12C137 10 155 22 152 41"
    "C149 64 122 86 92 102C71 113 50 119 34 120"
    "C44 110 57 102 72 91C99 71 127 49 128 36"
    "C129 21 81 27 46 42C30 48 19 54 10 56Z"
)
FRONT_EDGE = (
    "M10 56C36 40 65 24 103 21C119 20 129 25 128 36"
    "C126 27 88 27 46 42C29 49 18 54 10 56Z"
)
BACK = (
    "M108 65C135 58 153 65 153 83C151 111 92 148 49 148"
    "C22 148 12 137 20 119C31 98 61 83 84 78"
    "C75 88 63 97 54 107C44 120 44 130 60 129"
    "C84 128 115 111 126 93C133 82 125 73 108 65Z"
)
BACK_EDGE = (
    "M84 78C64 89 46 103 42 117C38 133 50 137 69 134"
    "C96 130 124 111 136 94C124 117 93 138 68 143"
    "C42 149 24 140 31 123C39 103 64 87 84 78Z"
)
STAR = "M77 45C78 53 81 57 90 58C81 59 78 63 77 71C76 63 73 59 64 58C73 57 76 53 77 45Z"

WORDMARK = (
    "M0 20H15V49C20 44 27 41 35 41C50 41 61 53 61 69"
    "C61 86 50 98 35 98C27 98 20 95 15 90V96H0Z"
    "M15 69C15 78 21 84 30 84C39 84 46 78 46 69"
    "C46 60 39 55 30 55C21 55 15 60 15 69Z "
    "M94 41C102 41 109 44 114 49V43H129V96H114V90"
    "C109 95 102 98 94 98C79 98 68 86 68 69C68 53 79 41 94 41Z"
    "M83 69C83 78 89 84 98 84C107 84 114 78 114 69"
    "C114 60 107 55 98 55C89 55 83 60 83 69Z "
    "M140 43H155V52C159 45 166 41 178 42V57"
    "C166 56 155 60 155 74V96H140Z "
    "M182 43H198L211 75L224 43H240L217 98"
    "C211 113 204 121 187 121V107C195 107 200 104 204 94Z "
    "M270 41C278 41 285 44 290 49V43H305V96H290V90"
    "C285 95 278 98 270 98C255 98 244 86 244 69C244 53 255 41 270 41Z"
    "M259 69C259 78 265 84 274 84C283 84 290 78 290 69"
    "C290 60 283 55 274 55C265 55 259 60 259 69Z"
)

PALETTES = {
    "light": (BASE["forest"], "#24533C", BASE["citron"], BASE["forest"]),
    "dark": ("#F7F1DF", "#DAD6C6", BASE["citron"], BASE["citron"]),
    "mono": (BASE["obsidian"], BASE["obsidian"], BASE["obsidian"], BASE["obsidian"]),
    "mono-inverse": ("#F7F1DF", "#F7F1DF", "#F7F1DF", "#F7F1DF"),
}
REVEAL = """<style>
    @media (prefers-reduced-motion: no-preference) {
      .ribbon-back { animation: sweep-back 680ms cubic-bezier(.23,1,.32,1) both }
      .ribbon-front { animation: sweep-front 680ms 100ms cubic-bezier(.23,1,.32,1) both }
      .star { animation: starlight 250ms 430ms ease-out both; transform-origin: 77px 58px }
      @keyframes sweep-back { from { clip-path: inset(0 100% 0 0); opacity: .4 } to { clip-path: inset(0) } }
      @keyframes sweep-front { from { clip-path: inset(0 0 0 100%); opacity: .4 } to { clip-path: inset(0) } }
      @keyframes starlight { from { opacity: 0; transform: scale(.9) } }
    }
  </style>"""


def path(outline, color):
    return f'<path fill="{color}" d="{outline}"/>'


def orbit(appearance):
    front, back, accent, star = PALETTES[appearance]
    return (
        f'  <g class="ribbon-back">{path(BACK, back)}{path(BACK_EDGE, accent)}</g>\n'
        f'  <g class="ribbon-front">{path(FRONT, front)}{path(FRONT_EDGE, accent)}</g>\n'
        f'  <g class="star">{path(STAR, star)}</g>'
    )


def wordmark(color):
    return f'<path fill="{color}" fill-rule="evenodd" d="{WORDMARK}"/>'


def svg(title, width, height, body):
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" '
        f'viewBox="0 0 {width} {height}" role="img" aria-labelledby="title">\n'
        f'  <title id="title">{title}</title>\n{body}\n</svg>\n'
    )


def icon(offset, scale):
    return svg(
        "Barya",
        512, 512,
        f'  <path fill="{BASE["forest"]}" d="M0 0H512V512H0Z"/>\n'
        f'  <g transform="translate({offset} {offset}) scale({scale})">\n{orbit("dark")}\n  </g>',
    )


def write(relative, target, content):
    ET.fromstring(content)
    output = target / relative
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(content)


def raster(source, output, width, height, opaque=True):
    import cairosvg
    from PIL import Image

    output.parent.mkdir(parents=True, exist_ok=True)
    raw = cairosvg.svg2png(url=str(source), output_width=width, output_height=height)
    with Image.open(BytesIO(raw)) as rendered:
        if opaque and rendered.convert("RGBA").getextrema()[-1] != (255, 255):
            raise ValueError(f"Icon background must be opaque: {source}")
        rendered.convert("RGB" if opaque else "RGBA").save(output, optimize=True)


def catalog():
    icon_directory = NATIVE / "AppIcon.appiconset"
    raster(BRAND / "app-icon.svg", icon_directory / "AppIcon.png", 1024, 1024)
    info = {"author": "xcode", "version": 1}
    (icon_directory / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": info,
    }, indent=2) + "\n")

    for asset, stem in (("Orbit", "symbol"), ("Wordmark", "wordmark")):
        directory = NATIVE / f"{asset}.imageset"
        directory.mkdir(parents=True, exist_ok=True)
        for name in (stem, stem + "-dark"):
            shutil.copyfile(BRAND / f"{name}.svg", directory / f"{name}.svg")
        (directory / "Contents.json").write_text(json.dumps({
            "images": [
                {"filename": f"{stem}.svg", "idiom": "universal"},
                {"appearances": [{"appearance": "luminosity", "value": "dark"}],
                 "filename": f"{stem}-dark.svg", "idiom": "universal"},
            ],
            "info": info,
            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "original"},
        }, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vectors-only", action="store_true")
    args = parser.parse_args()

    assets = {}
    for theme, palette in PALETTES.items():
        suffix = "" if theme == "light" else f"-{theme}"
        symbol = orbit(theme)
        assets[f"symbol{suffix}.svg"] = svg("Barya Orbit", 160, 160, symbol)
        assets[f"wordmark{suffix}.svg"] = svg(
            "Barya", 300, 84,
            f'  <g transform="translate(0 1) scale(.5125)">\n{symbol}\n  </g>\n'
            f'  <g transform="translate(93 -1) scale(.665)">{wordmark(palette[0])}</g>',
        )
    assets["orbit.svg"] = svg("Barya Orbit", 160, 160, f"  {REVEAL}\n{orbit('dark')}")
    assets["app-icon.svg"] = icon(48, 2.6)
    assets["app-icon-maskable.svg"] = icon(77, 2.22)
    assets["favicon.svg"] = svg(
        "Barya", 56, 56,
        f'  <rect width="56" height="56" rx="11" fill="{BASE["forest"]}"/>\n'
        f'  <g transform="translate(4 4) scale(.3)">{orbit("dark")}</g>',
    )
    tagline_open, tagline_close = (SOURCE / "tagline.path").read_text().splitlines()
    assets["social.svg"] = svg(
        "Barya. Money meets time.", 1200, 630,
        f'  <path fill="{BASE["forest"]}" d="M0 0H1200V630H0Z"/>\n'
        f'  <path stroke="#385241" stroke-width="1" d="M72 67H1128M72 557H1128"/>\n'
        f'  <g transform="translate(72 93) scale(.45)">{wordmark("#F7F1DF")}</g>\n'
        f'  <g transform="translate(72 321) scale(.126 -.126)">{path(tagline_open, "#F7F1DF")}</g>\n'
        f'  <g transform="translate(72 429) scale(.126 -.126)">{path(tagline_close, "#F7F1DF")}</g>\n'
        f'  <g transform="translate(738 121) scale(2.35)">{orbit("dark")}</g>',
    )
    for filename, content in assets.items():
        write(filename, BRAND, content)
        if filename in ("symbol.svg", "symbol-dark.svg", "wordmark.svg", "wordmark-dark.svg", "orbit.svg", "favicon.svg"):
            write(filename, WEB, content)
    if args.vectors_only:
        return

    for name, source, size in (
        ("icon-192", "app-icon", 192), ("icon-512", "app-icon", 512),
        ("icon-maskable-512", "app-icon-maskable", 512), ("apple-touch-icon", "app-icon", 180),
    ):
        output = BRAND / "icons" / f"{name}.png"
        raster(BRAND / f"{source}.svg", output, size, size)
        (WEB / "icons").mkdir(exist_ok=True)
        shutil.copyfile(output, WEB / "icons" / output.name)
    raster(BRAND / "favicon.svg", BRAND / "icons" / "favicon-32.png", 32, 32, opaque=False)
    shutil.copyfile(BRAND / "icons" / "favicon-32.png", WEB / "icons" / "favicon-32.png")
    raster(BRAND / "social.svg", BRAND / "social.png", 1200, 630)
    shutil.copyfile(BRAND / "social.png", WEB / "social.png")
    catalog()


if __name__ == "__main__":
    main()
