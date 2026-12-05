# Orbital design system

Orbital is Barya's interface language: instrumentation for a financial life. It favours precise numbers, continuous workspaces and engineered motion over decoration. Every element must carry information, set hierarchy, support an interaction or express the brand.

## Audit of the previous interface (2026-12-04)

- **Repetition.** Every workspace opened with the same forest-green hero block over rounded cards. Today and Future were visually interchangeable.
- **Wasted space.** Serif page titles took about 90px of height, and a 216px sidebar took width on a MacBook. On phones, the card stacks were desktop components squeezed narrower.
- **Fragmentation.** Metrics sat in separate boxes, so they did not compare: income, spending and net were three tiles rather than one readout.
- **Charts.** Area fills had no axes, scale or units. Estimated and confirmed values looked identical, and the history and forecast charts did not join.
- **Type.** Manrope plus a display serif read as editorial, not instrumented. Numbers were bold but unaligned across rows.
- **Colour.** Green dominated surfaces, citron dominated actions, and both lost meaning through overuse.

## Principles

1. **One dominant instrument per workspace.** Each workspace leads with the single figure or visualization that answers its question. Today answers what you can spend before payday; Work, what this period pays; Future, where your cash is heading.
2. **Continuous surfaces, structural lines.** Use panes separated by 1px rules, not floating cards. Group related numbers in one readout.
3. **Numbers are the interface.** Use tabular figures throughout. Cents are set lighter than whole dollars. Signs are explicit. A unit or basis label accompanies every estimate.
4. **Basis is always visible.** Confirmed, estimated, planned and hypothetical values differ in line style and label, never by colour alone.
5. **Motion explains change.** Figures roll to new values, trajectories redraw from the old path, and panels slide from where they were opened. Nothing moves without a reason, and reduced motion removes it.
6. **Show only what works.** Nothing interactive-looking appears unless it is implemented.

## Tokens

Dark is the flagship appearance; light is designed separately, not inverted. Tokens live in `packages/design-tokens` and generate CSS and Swift.

| Role | Dark | Light |
| --- | --- | --- |
| Void (page) | `#08090A` | `#F5F6F7` |
| Carbon (pane) | `#101214` | `#FFFFFF` |
| Graphite (raised, hover) | `#181B1E` | `#EEF0F2` |
| Structure (borders, rules) | `#2A2E32` | `#D9DDE1` |
| Text | `#F2F4F5` | `#101214` |
| Secondary | `#A0A6AD` | `#525A62` |
| Instrument (labels, axes) | `#7C848C` | `#66707A` |
| Citron (signature accent) | `#C7EF59` | `#4F6B00` text, `#C7EF59` fills |
| Forest (brand moments only) | `#123628` | `#123628` |
| Positive | `#5FD3A0` | `#11734A` |
| Negative | `#FF7A6B` | `#B3261E` |
| Warning | `#F2C14E` | `#8A5A00` |
| Hypothetical | `#8FB8FF` | `#2D5FB3` |
| Pending sync | `#F2C14E` (with a pulse) | `#8A5A00` |

Every text pair must meet WCAG AA (4.5:1 for body text, 3:1 for large figures and chart strokes) in both appearances, as checked by `packages/design-tokens/verify_contrast`.

Citron is reserved for focus, the current selection, the primary action of a view and brand moments; it never fills large surfaces. Forest appears in the app icon, launch, the landing hero and empty states.

## Type

- **Geist Sans** (SIL OFL) for interface text and figures; **Geist Mono** for instrument labels, dates on axes, versions and units. Mono is never used for paragraphs.
- **Scale:** 12/16 instrument, 13/18 secondary, 15/22 body, 17/24 emphasis, 22/28 section, 32/36 workspace figure, 56–72 for the primary instrument. Tracking: −2% from 22px up, −3.5% for figures from 32px up.
- **Labels:** sentence case at 12px in Instrument colour. Uppercase is used only for short Mono unit tags (`CAD`, `EST`, `V42`), with +4% tracking.
- **Money:** the `Figure` component renders sign, currency symbol, whole part and cents (cents at 70% size and Secondary weight). Tabular figures, never truncated: long values wrap at the currency boundary instead.

## Geometry and icons

- **Spacing:** a 4px base grid; the scale is 4, 8, 12, 16, 24, 32, 48, 64.
- **Radius:** 4px for controls, 8px for sheets and dialogs, 0 for panes inside the shell.
- **Rules:** 1px Structure.
- **Elevation:** only for overlays (one shadow token) and the command palette.
- **Icons:** Lucide at a 1.5 stroke, 16px in dense rows and 20px in navigation. SF Symbols on iOS. No emoji.

## Shell

- **Desktop (1024px and up).** A 64px rail holds the Orbit mark, the four workspaces (Today, Money, Work, Future, on keys `1`–`4`), sync status and account. The top bar holds the workspace's contextual sub-navigation as text tabs with a citron underline, plus the command palette (`⌘K`) and the view's primary action.
- **Tablet.** The same layout; panes collapse to a single column below 1024px.
- **Phone.** A bottom tab bar with four workspaces (44px targets, labels always shown, safe-area aware). Sub-navigation is a horizontally scrolling segmented strip. Primary actions open bottom sheets. Command search lives in the header.

## Workspaces

- **Today: mission control.**
  - The primary instrument is *Available before payday*: the lowest projected balance between today and the next estimated paycheque. It shows its horizon, its basis (posted cash with estimates and plans), its change since the reviewed forecast, and its provenance (ledger version and calculation).
  - Beneath it, a trajectory band joins the past 30 days (solid) to the next 60 (dashed for estimates), with a zero line and event ticks.
  - Then the mission briefing (forecast causes and inbox findings, each sourced) and a compact event timeline.
- **Money: precision ledger.**
  - Accounts form a readout strip, with each balance and its kind.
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

  *What changed* is a diagnostic: previous and current values, a waterfall of contributions, and each contribution's source records and timing.

## Charts

All charts are custom SVG with exact bigint-to-pixel mapping. They share one foundation (`ChartFrame`):

- Mono axis labels in Instrument colour, a light horizontal grid, a zero line when negative values appear.
- A crosshair with a readout, and keyboard scrubbing.
- An accessible table alternative.

Line styles: solid for confirmed or historical, dashed for estimated or projected, dotted for hypothetical. Planned obligations appear as tick markers. Lines use linear interpolation between daily points; smoothing is never used, because it would invent intermediate values.

## Motion

- **Durations:** 120ms for state changes, 200ms for panels, 320ms for trajectory redraws.
- **Easing:** `cubic-bezier(.2,.8,.2,1)`. No springs on data.
- **Figures:** count to new values over 240ms, digits only.
- **Orbit mark:** draws once at launch and on sign-in, and never loops.
- **Reduced motion:** all transitions become instant cross-fades.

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
