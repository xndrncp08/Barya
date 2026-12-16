"""Generate CSS and Swift from the shared palette. Use --check in CI."""

import argparse
import json
from pathlib import Path


DIRECTORY = Path(__file__).resolve().parent
PALETTE = json.loads((DIRECTORY / "tokens.json").read_text())


def luminance(color):
    channels = [int(color[index:index + 2], 16) / 255 for index in (1, 3, 5)]
    linear = [
        channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4
        for channel in channels
    ]
    return sum(channel * weight for channel, weight in zip(linear, (0.2126, 0.7152, 0.0722)))


def verify_contrast(palette):
    def check(first, second, minimum):
        high, low = sorted((luminance(palette[first]), luminance(palette[second])), reverse=True)
        ratio = (high + 0.05) / (low + 0.05)
        if ratio < minimum:
            raise ValueError(f"{first} on {second} contrast {ratio:.2f}:1 is below {minimum}:1")

    for surface in ["canvas", "surface", "surface-raised"]:
        for role in ["text", "muted", "instrument", "positive", "negative", "pending", "warning", "hypothetical"]:
            check(role, surface, 4.5)
        for role in ["focus", "chart-income", "chart-expense", "chart-projection"]:
            check(role, surface, 3)
    check("on-primary", "primary", 4.5)
    check("on-accent", "accent", 4.5)


def css_block(selector, colors, indentation=0):
    prefix = " " * indentation
    lines = [f"{prefix}{selector} {{"]
    lines.extend(f"{prefix}  --barya-{name}: {value};" for name, value in colors.items())
    lines.append(f"{prefix}}}")
    return "\n".join(lines)


def swift_name(name):
    word, *suffix = name.split("-")
    return word + "".join(part.title() for part in suffix)


def render_swift(base, light, dark):
    lines = ["// Generated from tokens.json", "import SwiftUI", "import UIKit", "", "// Colors are immutable and Sendable, so views rendered off the main actor can read them.", "nonisolated enum BaryaTokens {"]
    for name, value in base.items():
        lines.append(f"    static let {swift_name(name)} = Color(uiColor: rgb(0x{value[1:]}))")
    lines.append("")
    for name, value in light.items():
        lines.append(f"    static let {swift_name(name)} = adaptive(0x{value[1:]}, 0x{dark[name][1:]})")
    lines.extend([
        "",
        "    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {",
        "        Color(uiColor: UIColor { traits in",
        "            rgb(traits.userInterfaceStyle == .dark ? dark : light)",
        "        })",
        "    }",
        "",
        "    private static func rgb(_ value: UInt32) -> UIColor {",
        "        UIColor(",
        "            red: CGFloat((value >> 16) & 0xff) / 255,",
        "            green: CGFloat((value >> 8) & 0xff) / 255,",
        "            blue: CGFloat(value & 0xff) / 255,",
        "            alpha: 1",
        "        )",
        "    }",
        "}",
        "",
    ])
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    arguments = parser.parse_args()
    base, light, dark = (PALETTE[key] for key in ("base", "light", "dark"))
    if light.keys() != dark.keys() or base.keys() & light.keys():
        raise ValueError("Token roles must match across appearances and differ from primitive names")
    verify_contrast(light)
    verify_contrast(dark)

    css = "\n".join([
        "/* Generated from tokens.json */",
        css_block(":root", base | light),
        css_block(':root[data-theme="dark"], .theme-dark', dark),
        "@media (prefers-color-scheme: dark) {",
        css_block(':root:not([data-theme="light"])', dark, indentation=2),
        "}",
        "",
    ])
    outputs = {"tokens.css": css, "BaryaTokens.swift": render_swift(base, light, dark)}
    for name, content in outputs.items():
        path = DIRECTORY / "generated" / name
        if arguments.check:
            if not path.is_file() or path.read_text() != content:
                raise SystemExit(f"{name} is stale. Run packages/design-tokens/generate.py")
        else:
            path.parent.mkdir(exist_ok=True)
            path.write_text(content)


if __name__ == "__main__":
    main()
