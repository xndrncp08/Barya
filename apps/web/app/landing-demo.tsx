"use client";

import { useState } from "react";
import { dateLabel, money } from "@/lib/money";
import { addDays } from "@/lib/intelligence";
import { ChartFrame, ChartLegend, type ChartMarker } from "./ui/chart";
import { Figure, InstrumentLabel, Readout, UnitTag } from "./ui/figure";

// Synthetic sample: 30 posted days and 45 projected, with fortnightly pay and two planned bills.
const start = "2026-11-01";
const today = 30;
const length = 76;
const pay = 114_680n;
const dates = Array.from({ length }, (_, i) => addDays(start, i));
const events: { index: number; label: string; amount: bigint; mark: ChartMarker["mark"] }[] = [];
for (const at of [6, 20, 34, 48, 62]) events.push({ index: at, label: "Paycheque", amount: pay, mark: "pay" });
for (const at of [15, 45]) events.push({ index: at, label: "Rent", amount: -124_000n, mark: "bill" });
for (const at of [22, 52]) events.push({ index: at, label: "Phone plan", amount: -4_700n, mark: "bill" });
const balances: bigint[] = [];
let running = 96_420n;
for (let i = 0; i < length; i++) {
  if (i > 0 && i <= today && i % 2 === 0) running -= BigInt((i * 37) % 25 + 12) * 100n;
  for (const event of events) if (event.index === i) running += event.amount;
  balances.push(running);
}
const payday = 34;
const lowest = balances.slice(today, payday).reduce((a, b) => a < b ? a : b);

/** The Today instrument and trajectory, drawn by the product's own components from synthetic data. */
export function LandingDemo() {
  const [index, setIndex] = useState(today);
  const past = index <= today;
  const happening = events.filter((event) => event.index === index);
  return <div className="demo">
    <div className="demo-instrument">
      <h2 className="instrument-label">Available before payday <UnitTag tone="estimated">EST</UnitTag></h2>
      <Figure value={lowest} currency="CAD" size="hero" />
      <p className="instrument-sentence">is the most you can spend before your next paycheque on <strong>{dateLabel(dates[payday], true)}</strong> without going below zero.</p>
      <Readout className="instrument-facts" items={[
        { key: "h", label: "Horizon", value: <span className="mono">{payday - today} days</span> },
        { key: "b", label: "Basis", value: <span className="basis-line"><UnitTag tone="confirmed">Posted</UnitTag><UnitTag tone="estimated">Est</UnitTag><UnitTag tone="planned">Plan</UnitTag></span> },
        { key: "c", label: "Since reviewed", value: <Figure value={-16_125n} currency="CAD" signed tone="negative" /> },
      ]} />
    </div>
    <div className="chart-readout">
      <InstrumentLabel>{index === today ? "Today" : past ? `${today - index} days ago` : `In ${index - today} days`} · {dateLabel(dates[index])}</InstrumentLabel>
      <Figure value={balances[index]} currency="CAD" size="m" />
      <UnitTag tone={past ? "confirmed" : "estimated"}>{past ? "Posted" : "Projected"}</UnitTag>
      <span className="readout-events">{happening.map((event) => `${event.label} ${event.amount > 0n ? "+" : ""}${money(event.amount, "CAD")}`).join(" · ") || "No recorded changes"}</span>
    </div>
    <ChartFrame label="Sample cash trajectory" dates={dates} currency="CAD" index={index} onIndex={setIndex} today={today} height={220} compactHeight={170}
      series={[
        { id: "posted", label: "Posted cash", values: balances.map((value, i) => i <= today ? value : undefined), line: "solid" },
        { id: "projected", label: "Projected cash", values: balances.map((value, i) => i >= today ? value : undefined), line: "dashed", tone: "muted" },
      ]}
      markers={events.map((event) => ({ index: event.index, mark: event.mark, basis: event.index <= today ? "confirmed" : event.mark === "pay" ? "estimated" : "planned" }))}
      valueText={(i) => `${dateLabel(dates[i])}, ${money(balances[i], "CAD")}`} />
    <ChartLegend />
    <p className="demo-note inst">Synthetic sample data. Drag the trajectory, or focus it and use the arrow keys.</p>
  </div>;
}
