# Barya brand

**Money meets time.**

The Orbit asset set is provisional. The Option 02 reference image was unavailable during this pass. The vector was drawn from the written brief. Before release, compare it with the reference at native and notification icon sizes and overlay the silhouette, ribbon crossings, taper, star position and wordmark. Refine the source paths and regenerate the entire set after that comparison.

## Orbit artwork

Use the horizontal lockup on navigation and brand surfaces. Use the standalone symbol for compact contexts. Both use two Bézier ribbons, a citron inset and a four-point star inside the open counter. Keep the original aspect ratio and leave clear space of at least one star width.

| Asset | Use |
| --- | --- |
| `wordmark.svg` and `symbol.svg` | Forest and citron on light surfaces |
| `wordmark-dark.svg` and `symbol-dark.svg` | Ivory and citron on dark surfaces |
| `*-mono.svg` and `*-mono-inverse.svg` | Single-color printing or constrained presentation |
| `orbit.svg` | One-time introduction on dark forest surfaces |
| `app-icon.svg` | Opaque forest icon with ivory and citron ribbons |
| `app-icon-maskable.svg` | Mask-safe PWA icon composition |
| `favicon.svg` and `icons/favicon-32.png` | Browser tab |
| `social.png` | 1200 × 630 link preview |

Use the animated asset in the launch or first-use experience. The two ribbons reveal in opposing directions and the star appears after the overlap forms. The reveal runs for 780 ms without delaying interaction. Reduced-motion preferences show the complete static mark immediately. Keep everyday navigation marks static.

The Apple asset is universal, 1024 × 1024 and opaque. Platform corner masks apply to the full forest canvas. Use `Orbit` for the standalone native symbol and `Wordmark` for the adaptive horizontal lockup. Authenticated logo links target the dashboard.

## Color and type

Use the semantic names generated from [tokens.json](../../packages/design-tokens/tokens.json). Forest and Deep Jade anchor the interface. Parchment backs the light appearance, and Obsidian backs dark. Citron highlights focus and priority actions. Copper belongs to projection and supporting data. Pair financial colors with labels, plus or minus signs or chart patterns to preserve meaning without color.

The web type system uses Manrope for everyday UI and tabular financial values. Use Instrument Serif sparingly for editorial headlines and promotional graphics. Native text uses the system font with Dynamic Type and monospaced digits for amounts. The lowercase `barya` wordmark uses custom vector outlines.

- Manrope has a variable weight axis and tabular figures. [Manrope font log](https://github.com/google/fonts/blob/main/ofl/manrope/FONTLOG.txt)
- Instrument Serif is a large-size display face with Filipino coverage. [Instrument Serif upstream](https://github.com/Instrument/instrument-serif)
- Geist is an alternate variable sans with automated proofs. [Geist upstream](https://github.com/vercel/geist-font)
- Space Grotesk has a geometric voice and tabular figures. Its visual role overlaps with Manrope. [Space Grotesk upstream](https://github.com/floriankarsten/space-grotesk)
- IBM Plex Mono is suitable for fixed-width identifiers. Tabular Manrope covers financial columns. [IBM Plex upstream](https://github.com/IBM/plex)

These font families are available under the SIL Open Font License. The social graphic uses outlines from Instrument Serif Regular. See [its license notice](source/OFL-InstrumentSerif.txt). CairoSVG and Pillow are local raster-generation tools.

## Generate assets

Change `generate.py` for artwork and `packages/design-tokens/tokens.json` for colors. The generator writes the canonical asset set and the platform copies. Full raster generation requires Python, Cairo and the pinned packages in `requirements.txt`.

```sh
python3 packages/design-tokens/generate.py
python3 packages/design-tokens/generate.py --check
python3 -m venv /tmp/barya-brand-venv
/tmp/barya-brand-venv/bin/pip install -r assets/brand/requirements.txt
/tmp/barya-brand-venv/bin/python assets/brand/generate.py
```

Use `python3 assets/brand/generate.py --vectors-only` to iterate before raster generation. The shared token check covers 4.5:1 contrast for text and 3:1 for focus and chart strokes against each semantic surface.
