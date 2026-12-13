# Orbital design system

Orbital is Barya's interface language. The Orbit mark, forest lighting and fine elliptical curves connect Today and sign-in across web and iOS. Porcelain and carbon surfaces carry the rest of the workspace, with separate layouts for accounts, shifts and cash projections.

## Audit of the previous interface (2026-12-04)

- **Repetition.** Every workspace opened with the same forest-green hero block over rounded cards. Today and Future were visually interchangeable.
- **Wasted space.** Serif page titles took about 90px of height, and a 216px sidebar took width on a MacBook. On phones, the card stacks were desktop components squeezed narrower.
- **Fragmentation.** Metrics sat in separate boxes, so they did not compare: income, spending and net were three tiles rather than one readout.
- **Charts.** Area fills had no axes, scale or units. Estimated and confirmed values looked identical, and the history and forecast charts did not join.
- **Type.** Manrope plus a display serif read as editorial, not instrumented. Numbers were bold but unaligned across rows.
- **Colour.** Green dominated surfaces, citron dominated actions, and both lost meaning through overuse.

## Principles

1. **One dominant instrument per workspace.** Each workspace leads with the single figure or visualization that answers its question. Today answers what you can spend before payday; Work, what this period pays; Future, where your cash is heading.
2. **Group by purpose.** Use a raised surface for a distinct task. Use fine rules within ledgers, readouts and timelines to keep related figures aligned.
3. **Numbers are the interface.** Use tabular figures throughout. Cents are set lighter than whole dollars. Signs are explicit. A unit or basis label accompanies every estimate.
4. **Basis is always visible.** Confirmed, estimated, planned and hypothetical values differ in line style and label, never by colour alone.
5. **Motion follows interaction.** Figures animate to a new value and trajectories reveal their plotted range. Scrubbing follows the pointer or finger. Reduced Motion presents each state directly.
6. **Show only what works.** Nothing interactive-looking appears unless it is implemented.

## Tokens

Light and dark share the same hierarchy. Tokens in `packages/design-tokens` generate CSS and Swift.

| Role | Dark | Light |
| --- | --- | --- |
| Void (page) | `#08090A` | `#F5F6F7` |
| Carbon (pane) | `#101214` | `#FFFFFF` |
| Graphite (raised, hover) | `#181B1E` | `#EEF0F2` |
| Structure (borders, rules) | `#2A2E32` | `#D9DDE1` |
| Text | `#F2F4F5` | `#101214` |
| Secondary | `#A0A6AD` | `#525A62` |
| Instrument (labels, axes) | `#858D95` | `#5F6973` |
| Citron (signature accent) | `#C7EF59` | `#4F6B00` text, `#C7EF59` fills |
| Forest (brand moments only) | `#123628` | `#123628` |
| Positive | `#5FD3A0` | `#11734A` |
| Negative | `#FF7A6B` | `#B3261E` |
| Warning | `#F2C14E` | `#8A5A00` |
| Hypothetical | `#8FB8FF` | `#2D5FB3` |
| Pending sync | `#F2C14E` (with a pulse) | `#8A5A00` |

Every text pair must meet WCAG AA (4.5:1 for body text, 3:1 for large figures and chart strokes) in both appearances, as checked by `packages/design-tokens/verify_contrast`.

Citron is reserved for focus, the current selection, the primary action of a view and brand moments; it never fills large surfaces. Forest anchors Today’s balance and the account gate. The remaining workspaces use quieter tints and the adaptive surfaces.

## Type

- **Geist Sans** (SIL OFL) for interface text and figures; **Geist Mono** for instrument labels, dates on axes, versions and units. Mono is never used for paragraphs.
- **Scale:** 12/16 instrument, 13/18 secondary, 15/22 body, 17/24 emphasis, 22/28 section, 32–68 for workspace figures and up to 92px for the primary web instrument. iOS uses Dynamic Type with tabular figures and a 64-point primary amount at the default text size.
- **Labels:** sentence case at 12px in Instrument colour. Uppercase is used only for short Mono unit tags (`CAD`, `EST`, `V42`), with +4% tracking.
- **Money:** the `Figure` component renders sign, currency symbol, whole part and cents (cents at 70% size and Secondary weight). Tabular figures, never truncated: long values wrap at the currency boundary instead.

## Geometry and icons

- **Spacing:** a 4px base grid; the scale is 4, 8, 12, 16, 24, 32, 48, 64.
- **Radius.** Use 9–12px for controls and 16–24px for raised panes and brand surfaces.
- **Rules:** 1px Structure.
- **Elevation.** A soft shadow lifts high-priority surfaces. Use translucent material on navigation and chart tooltips where context remains visible.
- **Icons:** Lucide at a 1.5 stroke, 16px in dense rows and 20px in navigation. SF Symbols on iOS. No emoji.

## Shell

- **Desktop (1024px and up).** A 172px rail holds the Orbit mark and wordmark, four workspaces (Today, Money, Work, Future, on keys `1`–`4`) and the account menu. The top bar holds the workspace's contextual sub-navigation as text tabs with a citron underline, plus the command palette (`⌘K`) and the view's primary action.
- **Tablet.** An 80px rail keeps the icons and workspace labels. Split panes become a single column where needed.
- **Phone.** A floating bottom tab bar with four workspaces (44px targets, labels always shown, safe-area aware). Sub-navigation is a horizontally scrolling segmented strip. Primary actions open bottom sheets. Command search lives in the header.

## Workspaces

- **Today: mission control.**
  - The primary instrument is *Available before payday*: the lowest projected balance between today and the next estimated paycheque. It shows its horizon, its basis (posted cash with estimates and plans), its change since the reviewed forecast, and its provenance (ledger version and calculation).
  - On web, the payday band plots the estimate inside the balance panel. On iOS, a separate trajectory joins recorded and projected cash. Both show the zero line and event markers.
  - Then the mission briefing (forecast causes and inbox findings, each sourced) and a compact event timeline.
- **Money: precision ledger.**
  - Web account cards show individual balances above the ledger. On iOS, net position leads the account list, with cash and card balances together by currency.
  - The ledger is a dense table: sticky header, right-aligned tabular amounts, keyboard row navigation (↑/↓, Enter to inspect), an inline inspector pane on desktop or a sheet on phone, search, filters and a compact or comfortable density toggle.
- **Work: employment telemetry.**
  - A pay-period track runs from period start to pay date, with shifts as segments: scheduled shifts are outlined, worked shifts filled, and the pay date marked.
  - It sits beside a pay readout (hours, gross, deductions, net) and the cheque breakdown table.
  - *Cost in time* is a first-class instrument: type a price and read hours and shifts.
  - Paycheques review and statements use the same table language.
- **Future: flight deck.** One continuous trajectory spans past and projected cash:
  - zoom levels of 30 days, 90 days and 1 year;
  - a scrubbing crosshair with a readout;
  - event markers by basis;
  - a shortfall band;
  - forecast-versus-actual overlays;
  - scenario branches.

  *What changed* shows previous and current values, a waterfall of contributions, and each contribution's source records and timing.
- **Settings.** The web account menu opens the security controls and sign-out. On iOS, the account, access, privacy and Lock Screen settings each have a dedicated section.

## Charts

Web charts use SVG and share `ChartFrame`, with bigint amounts mapped to the plot. iOS uses Swift Charts with integer minor units. Both use gradient fills behind the primary series:

- Mono axis labels in Instrument colour, a light horizontal grid, a zero line when negative values appear.
- A crosshair with an exact amount and date. Web supports pointer, touch and keyboard scrubbing. iOS supports horizontal chart selection and Audio Graphs.
- Web charts have a data table alternative.

Line styles: solid for confirmed or historical, dashed for estimated or projected, dotted for hypothetical. Planned obligations appear as tick markers. Lines use linear interpolation between daily points; smoothing is never used, because it would invent intermediate values.

## Composition

`apps/web/app/editorial.css` lays each workspace out as a composed page rather than a grid of equal boxes.

- **Raised and unboxed.** Heroes and interactive tools stay raised: the balance, the flight instrument, account cards, the ledger and Cost in time. Reading sections are unboxed on the workspace light: a headline with a citron tick, hairline rules and generous whitespace.
- **Asymmetry.** Every page has a primary column and a narrower margin for context.
  - **Today:** the briefing column (7) sits beside the dispatch (5). The readouts beside the balance form a margin of large numerals, and the agenda is a timeline with large day numerals in a gutter.
  - **Money:** on wide screens, a sticky wallet column of cards sits beside the ledger.
  - **Work:** paycheques form the main column, with Cost in time as a raised tool beside it.
  - **Future:** the deck head and trajectory are one dark flight instrument in both appearances. The timeline (Ahead) and the Bills margin sit below it as the page.
  - **Settings:** Security is a ruled sheet, with label and state on the left and explanation and actions on the right.
- **Light mode.** White surfaces on porcelain get defined borders and deeper, cooler shadows instead of highlights, and the canvas carries a faint wash of the workspace light.
- **Charts.** Tooltips are glass and move on a spring. The crosshair is a fine dashed rule, markers respond to hover, and keyboard focus is ringed.

### iPhone

The native app is composed for one-handed reading, not scaled from the web. The shared pieces live in `Shared/Orbital.swift`.
- **`HeroStage`.** Full-bleed enamel (forest, deep space or copper) runs under the status bar and rounds off at the bottom. Its content is set in the dark appearance, so it reads on the enamel in both modes.
  - **Today:** the header and balance live in the forest hero. The inbox floats over the hero's edge as the page's one glass element (Liquid Glass on iOS 26, material before it). Trajectory, Briefing, Next up and Recent are editorial sections; quick actions and Cost in time stay raised as tools.
  - **Sign-in and onboarding:** the forest hero carries a native particle orbit (`OrbitRings`) above the title, and the form rises over the hero's lower edge.
- **`EnamelPane`.** Raised instruments in enamel. On Future, the readout and chart form one deep-space instrument; on Work, the pay period sits on copper.
- **Money.** Net position is the page's hero, with glass chips for cash and cards. Accounts are physical cards in a snapping carousel: jade chequing, parchment-gold savings, and carbon credit with a copper glow, carbon in both appearances. Each card turns slightly as it passes, ticks a haptic, and zooms into its statement comparison (iOS 18).
- **`EditorialSection`.** A headline with a citron tick over a hairline. Sections settle in by scale and offset as they scroll in (`scrollReveal`), never by transparency.
- **Settings and Inbox.**
  - Settings opens on a forest-enamel account card. Its rows carry system-style tinted icon tiles (`SettingsLabel`) that scale with Dynamic Type, and VoiceOver reads only the titles.
  - Inbox opens on an enamel summary of Sentinel's findings.
- **Sheets and forms.**
  - Every sheet uses `orbitalSheet()`: a visible grabber and a 30-point corner radius.
  - The transaction form sits on the workspace light, and its decimal pad gets a Done key.
  - An amount turning invalid shows inline and gives a warning haptic.
- **Charts.** To scrub, touch and hold, then slide. A vertical swipe always scrolls the page, a tap selects one day, each day ticks a selection haptic, and crossing zero warns. VoiceOver uses the Audio Graph.

## Depth

`apps/web/app/depth.css` layers light and material over the tokens; iOS mirrors it in `Shared/Orbital.swift`.

- **Ambient light per workspace.** Each workspace has its own light: Today is first light over the forest (citron, forest, amber), Money is cool jade and parchment, Work is copper, and Future is deep space (blue, violet, a citron star).
  - On the web, `.desk[data-page]` sets three registered colours, so changing workspace cross-fades the light. Soft radial glows drift on 40–60 second periods over grain and faint orbit field lines.
  - On iOS, `orbitalLight` is set per tab, and `OrbitalCanvas` draws it as a mesh gradient (iOS 18) whose control points drift.
- **Surfaces.** Panes stay opaque for legibility. Depth comes from a lit top edge, layered shadows (`--lift-1` to `--lift-3`) and a pointer spotlight (`useSpotlight`).
- **Glass.** Glass is reserved for floating chrome: the rail, top bar, popovers, dialogs and the sign-in card. It never stacks on other glass.
- **Heroes.** Each hero has its own composition:
  - Today's balance sits on forest enamel above a lit planet horizon, with a slow aurora and a satellite tracing an orbit (`OrbitTrace`; `OrbitalField` on iOS).
  - Future's flight deck is a field of stars in deep space.
  - Work's period track carries copper light.
  - Accounts are physical cards: jade chequing, parchment-gold savings, and brushed-carbon credit with a copper glow. Each tilts toward the pointer on springs (`TiltCard`) with a moving specular highlight.
- **Sign-in.** The Orbit mark sits inside a living field: particle rings on tilted ellipses around a soft core, anchored to the mark, with pointer parallax (`ui/orbit-scene.tsx`, React Three Fiber). The scene loads on sign-in from 1024px wide. Small screens, Reduce Motion and browsers without WebGL 2 use CSS. The field draws on demand after its entrance, capped at 1.25× resolution.

## Motion

- **Durations:** 120ms for state changes, 200ms for panels, 320ms for trajectory redraws.
- **Easing.** Use a short ease-out for ordered web entrances and a SwiftUI spring for press feedback. Chart scrubbing tracks direct input.
- **Figures.** Animate display amounts over 240ms and announce the exact amount to assistive technology.
- **Orbit mark:** draws once at launch and on sign-in, and never loops.
- **Springs.** Motion (`motion/react`) drives interactive springs. The house spring is critically damped (`settle`); a little bounce (`lively`) is used only where a gesture carries momentum, such as the rail's selection pill. CSS uses the same curves as `linear()` easings (`--settle`, `--spring`).
- **Entrances.** View content materializes in reading order using transforms, so text is never half-transparent while being read or checked for contrast. Dialogs and popovers materialize from glass. Trajectories draw in with a clip reveal that works for solid, dashed and dotted bases alike.
- **Figures.** Hero amounts count up on entrance, and every amount moves to a new value on a critically damped spring. It never overshoots, so no amount beyond the target is ever displayed.
- **Scroll.** Where scroll-driven animations are supported, field lines rise and hero orbits sink as the page scrolls.
- **Reduced Motion.** Show amounts, charts and interface states immediately. Ambient drift, aurora, satellites, parallax, tilt and entrances stop. Reduce Transparency makes the chrome solid and removes the ambient light, and Increase Contrast removes decorative light and draws solid borders.

## Verification

- **Screens:** screenshots at 320, 390, 430, 768, 1024, 1280, 1440 and 1920px, in dark and light, for each workspace.
- **Automated checks:** axe on every workspace, keyboard-only journeys, and the contrast checker.
- **Review:** an independent visual review of the actual screenshots, which must answer whether the result still reads as a generic finance dashboard.

## Implementation (web, 2026-12-05)

**Components** live in `apps/web/app/ui`:
- `Figure` (sign, whole part and cents, tabular) with `CountingFigure` for figures that count to new values; `InstrumentLabel`, `UnitTag` and `Readout`.
- `Button`, `IconButton`, `Input`, `Select`, `SegmentedControl` (sliding thumb), `Tabs` (moving underline), `StatusIndicator`, `EmptyState`, `Skeleton` and `ErrorState`.
- `ChartFrame`: exact bigint scaling, grid with mono labels, zero line and hatched shortfall band, event markers by basis, a crosshair driven by pointer or keyboard (arrows, Shift for weeks, Page keys, Home, End, `T` for today), and a data table rendered on demand.
- `OrbitMark` and `Wordmark`: the approved paths with colours from CSS, and the one-time reveal.

The ledger table (`EntryRows`), event timeline (`EventRows`), native `<dialog>` (a bottom sheet on phones) and the `popover` account menu complete the set. No dependencies were added: the long-ledger case does not need virtualization at current wallet sizes, and motion is CSS and SVG.

**Deviations from the specification above:**
- *Sync status* sits in the top bar with its word label (`Connected`, `Offline`, `Sync interrupted`), not in the rail: those labels do not fit 64px. The rail keeps the mark, the workspaces and the account.
- *Rail breakpoint.* The rail is used from 768px; the bottom tab bar below 768px. Panes collapse to one column below 1024px, and Today's three columns become two below 1280px.
- *Primary action in light appearance* is a near-black fill with a citron label, so citron still marks the one primary action while meeting contrast on white.
- *Cents* are always set in the Secondary colour; they shrink to 70% only from 22px figures up, where the smaller size stays legible.
- *Reviewed and earlier forecasts* are drawn as a fine muted dotted line (`1 4`), distinct from hypothetical branches, which use the hypothetical hue with a dotted line and a per-branch dash pattern. Branches are named in the readout and table, never told apart by colour alone.
- *View transitions* move panes by transform only, without fading, so automated contrast checks never sample a half-transparent frame.
- *Today's chart* is a compact band from now to payday with the low point marked, inside the primary instrument; its readout appears only while scrubbing. The full trajectory belongs to Future's flight deck (30D, 90D and 1Y, with Multiverse's baseline for the year, branch overlays and forecast-versus-actual).
- *Below Today's instrument* is a day-grouped agenda of the next 14 days (events and shifts together) beside a single log column: Sentinel findings, changes since the last visit, the month and accounts. On phones Today is the instrument, the band, the briefing and links.
- *Value labels* sit in a 44–56px gutter left of the plot. *Event markers* show one marker per day with a count, binned by week when days fall closer than 8px.
- *Versions* (rule sets, calculation and ledger versions) live in a provenance popover; people read "Alberta 2026 tables" and dates such as "Fri Nov 20", including inside server text.
- *Citron in light appearance:* the current workspace is a citron cell in the rail, primary figures carry a citron underline, and selection bars, the pay-date mark and the low-point mark are citron with a dark outline.
- *Content* is capped at 1440px and centred, with the top bar aligned to it.
- *Type floor:* 12px for text and labels, 11px for uppercase unit tags.
