"use client";

import { useEffect, useRef, useState } from "react";
import { useInView, useReducedMotion } from "motion/react";
import { Pause, Play } from "lucide-react";
import { dateLabel, money } from "@/lib/money";
import { addDays } from "@/lib/intelligence";
import { ChartFrame, ChartLegend, type ChartMarker } from "./ui/chart";
import { Figure, InstrumentLabel, UnitTag } from "./ui/figure";
import { CountingFigure } from "./ui/counting";

// Synthetic sample: 30 posted days and 60 projected, with fortnightly pay and planned bills.
const start = "2026-11-01";
const today = 30;
const length = 91;
const dates = Array.from({ length }, (_, i) => addDays(start, i));
const events: { index: number; label: string; amount: bigint; mark: ChartMarker["mark"] }[] = [];
for (const at of [6, 20, 34, 48, 62, 76, 90]) events.push({ index: at, label: "Paycheque", amount: 114_680n, mark: "pay" });
for (const at of [15, 45, 75]) events.push({ index: at, label: "Rent", amount: -124_000n, mark: "bill" });
for (const at of [22, 52, 82]) events.push({ index: at, label: "Phone plan", amount: -4_700n, mark: "bill" });
const balances: bigint[] = [];
let running = 96_420n;
for (let i = 0; i < length; i++) {
  if (i > 0 && i <= today && i % 2 === 0) running -= BigInt((i * 37) % 25 + 12) * 100n;
  for (const event of events) if (event.index === i) running += event.amount;
  balances.push(running);
}
const sampleLow = balances.slice(today, 34).reduce((a, b) => a < b ? a : b);

export function HeroInstrument() {
  return <div className="hero-instrument">
    <p className="instrument-label">Available before payday <UnitTag tone="estimated">Est</UnitTag></p>
    <Figure value={sampleLow} currency="CAD" size="hero" />
    <p className="instrument-sentence">before the paycheque on <strong>{dateLabel(dates[34], true)}</strong>, without going below zero.</p>
  </div>;
}

/** A wide trajectory drawn by the product's chart from synthetic data; drag or use the arrow keys. */
export function HeroTrajectory() {
  const [index, setIndex] = useState(today);
  const past = index <= today;
  const happening = events.filter((event) => event.index === index);
  return <div className="hero-trajectory">
    <div className="chart-readout">
      <InstrumentLabel>{index === today ? "Today" : past ? `${today - index} days ago` : `In ${index - today} days`} · {dateLabel(dates[index])}</InstrumentLabel>
      <Figure value={balances[index]} currency="CAD" size="m" />
      <UnitTag tone={past ? "confirmed" : "estimated"}>{past ? "Posted" : "Projected"}</UnitTag>
      <span className="readout-events">{happening.map((event) => `${event.label} ${event.amount > 0n ? "+" : ""}${money(event.amount, "CAD")}`).join(" · ") || "Synthetic sample data"}</span>
    </div>
    <ChartFrame label="Sample cash trajectory" dates={dates} currency="CAD" index={index} onIndex={setIndex} today={today} height={300} compactHeight={200}
      series={[
        { id: "posted", label: "Posted cash", values: balances.map((value, i) => i <= today ? value : undefined), line: "solid" },
        { id: "projected", label: "Projected cash", values: balances.map((value, i) => i >= today ? value : undefined), line: "dashed" },
      ]}
      annotation={{ index: balances.indexOf(sampleLow, today), value: sampleLow, label: `Low before payday ${money(sampleLow, "CAD").replace(/\.\d\d$/, "")}` }}
      markers={events.map((event) => ({ index: event.index, mark: event.mark, basis: event.index <= today ? "confirmed" : event.mark === "pay" ? "estimated" : "planned" }))}
      valueText={(i) => `${dateLabel(dates[i])}, ${money(balances[i], "CAD")}`} />
    <ChartLegend />
  </div>;
}

// One sample biweekly week: Monday to Sunday, start and end hours. Saturday is the shift that comes and goes.
const week: [string, number, number][] = [["Mon", 9, 17], ["Tue", 13, 21], ["Wed", 0, 0], ["Thu", 9, 17.5], ["Fri", 9, 15], ["Sat", 9, 17], ["Sun", 0, 0]];
const rate = 2_150n;
const sampleDays = Array.from({ length: 31 }, (_, i) => addDays("2026-12-05", i));

/**
 * Shift, paycheque, forecast: removing one shift lowers the cheque it belongs to and moves the projection.
 * It cycles on its own unless reduced motion is preferred, and can be paused or stepped by hand.
 */
export function ShiftDemo() {
  const [removed, setRemoved] = useState(false);
  const [playing, setPlaying] = useState(true);
  const [index, setIndex] = useState(0);
  const host = useRef<HTMLDivElement>(null);
  const visible = useInView(host);
  const reduce = useReducedMotion();
  useEffect(() => {
    if (!playing || reduce || !visible) return;
    let timer: number | undefined;
    const sync = () => {
      window.clearInterval(timer);
      if (!document.hidden) timer = window.setInterval(() => setRemoved(value => !value), 3200);
    };
    sync();
    document.addEventListener("visibilitychange",sync);
    return () => { window.clearInterval(timer); document.removeEventListener("visibilitychange",sync); };
  }, [playing,reduce,visible]);
  const hours = week.reduce((total, [day, from, to]) => total + (removed && day === "Sat" ? 0 : to - from), 0) * 2;
  const gross = rate * BigInt(Math.round(hours * 100)) / 100n;
  const deductions = gross * 1_620n / 10_000n;
  const net = gross - deductions;
  const values = sampleDays.map((_, i) => 182_440n - BigInt(i) * 1_100n + (i >= 6 ? net : 0n) - (i >= 10 ? 124_000n : 0n));
  return <div ref={host} className="shift-demo">
    <div className="demo-stage">
      <InstrumentLabel>1 · Shift</InstrumentLabel>
      <svg viewBox="0 0 280 120" role="img" aria-label={removed ? "Saturday's shift removed; five shifts remain this week." : "Six shifts this week, including Saturday."}>
        {week.map(([day, from, to], i) => <g key={day}>
          <text className="axis" x={i * 40 + 20} y={114} textAnchor="middle">{day}</text>
          <rect className="day-col" x={i * 40 + 6} y={8} width={28} height={92} />
          {to > from && <rect className={`seg ${day === "Sat" ? removed ? "seg-gone" : "seg-flash" : "worked"}`} x={i * 40 + 10} y={8 + (from - 6) / 18 * 92} width={20} height={(to - from) / 18 * 92} rx={1} />}
        </g>)}
      </svg>
      <p className="demo-caption">{removed ? "Saturday’s shift is cancelled." : "Saturday 9:00–17:00 is on the schedule."}</p>
    </div>
    <div className="demo-stage">
      <InstrumentLabel>2 · Paycheque</InstrumentLabel>
      <dl className="demo-cheque">
        <div><dt>Hours</dt><dd className="fig">{hours} h</dd></div>
        <div><dt>Gross</dt><dd><CountingFigure value={gross} currency="CAD" /></dd></div>
        <div><dt>Deductions</dt><dd><CountingFigure value={-deductions} currency="CAD" /></dd></div>
        <div className="total"><dt>Net, Dec 11</dt><dd><CountingFigure value={net} currency="CAD" size="l" tone="positive" /></dd></div>
      </dl>
    </div>
    <div className="demo-stage demo-forecast">
      <InstrumentLabel>3 · Forecast</InstrumentLabel>
      <ChartFrame label="Sample forecast after the paycheque" dates={sampleDays} currency="CAD" index={index} onIndex={setIndex} today={0} height={150} compactHeight={150}
        series={[{ id: "projected", label: "Projected cash", values, line: "dashed" }]} crosshair={false}
        markers={[{ index: 6, mark: "pay", basis: "estimated" }, { index: 10, mark: "bill", basis: "planned" }]}
        valueText={(i) => `${dateLabel(sampleDays[i])}, ${money(values[i], "CAD")}`} />
      <p className="demo-caption">Projected cash on {dateLabel(sampleDays[30], true)}: <CountingFigure value={values[30]} currency="CAD" /></p>
    </div>
    <div className="demo-controls">
      <button className="button button-outline" onClick={() => { setPlaying(false); setRemoved(!removed); }}>{removed ? "Restore the Saturday shift" : "Remove the Saturday shift"}</button>
      <button className="text-button" onClick={() => setPlaying(!playing)} aria-pressed={!playing}>{playing ? <Pause size={14} aria-hidden="true" /> : <Play size={14} aria-hidden="true" />}{playing ? "Pause" : "Play"}</button>
      <span className="inst">Synthetic sample. Barya’s estimates use the published CRA payroll tables.</span>
    </div>
  </div>;
}
