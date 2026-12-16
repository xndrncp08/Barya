"use client";

import dynamic from "next/dynamic";
import { useEffect, useRef, useState } from "react";
import { useInView, useReducedMotion } from "motion/react";
import { dateLabel, money } from "@/lib/money";
import { ChartFrame, ChartLegend } from "./ui/chart";
import { useMedia } from "./ui/controls";
import { CountingFigure } from "./ui/counting";
import { balances, beforePayday, dates, events, lowestAhead, today } from "./landing-sample";

const OrbitScene = dynamic(() => import("./ui/orbit-scene"), { ssr: false });

/** The particle orbit behind the hero, on large screens without Reduce Motion. */
export function HeroField() {
  const show = useMedia("(min-width: 1024px) and (prefers-reduced-motion: no-preference)");
  return show ? <OrbitScene anchor=".st-hero-anchor" /> : null;
}

/** Links to each chapter; the one in view is marked current. Scrolling stays native. */
export function ChapterIndex({ chapters }: { chapters: { id: string; label: string }[] }) {
  const [active, setActive] = useState(chapters[0].id);
  useEffect(() => {
    const observer = new IntersectionObserver((entries) => {
      for (const entry of entries) if (entry.isIntersecting) setActive(entry.target.id);
    }, { rootMargin: "-45% 0px -45% 0px" });
    for (const { id } of chapters) {
      const element = document.getElementById(id);
      if (element) observer.observe(element);
    }
    return () => observer.disconnect();
  }, [chapters]);
  return <nav className="st-index" aria-label="Chapters" data-light={active === chapters.at(-1)!.id || undefined}>
    <ol>{chapters.map(({ id, label }) => <li key={id}>
      <a href={`#${id}`} aria-current={active === id ? "location" : undefined}><span>{label}</span></a>
    </li>)}</ol>
  </nav>;
}

const window60 = dates.slice(today, today + 61);
const plan = balances.slice(today, today + 61);
const planMarkers = events.filter((event) => event.index >= today && event.index <= today + 60)
  .map((event) => ({ index: event.index - today, mark: event.mark, basis: event.mark === "pay" ? "estimated" as const : "planned" as const }));

/** A purchase tried against the sample forecast. Nothing here writes anywhere, as in Decision Lab. */
export function DecisionDemo() {
  const [dollars, setDollars] = useState(450);
  const [index, setIndex] = useState(0);
  const cost = BigInt(dollars) * 100n;
  const tried = plan.map((value) => value - cost);
  const before = beforePayday - cost;
  const short = tried.findIndex((value) => value < 0n);
  const verdict = short >= 0
    ? { tone: "negative", label: "Not yet", text: `Cash would fall below zero on ${dateLabel(window60[short], true)}.` }
    : before < 20_000n
      ? { tone: "warning", label: "Tight", text: "Less than $200 would be left before payday." }
      : { tone: "positive", label: "Comfortable", text: "Every bill before payday is still covered." };
  return <div className="st-decision">
    <div className="st-decision-panel">
      <label htmlFor="st-purchase" className="st-kicker">A purchase today</label>
      <output htmlFor="st-purchase" className="st-amount fig">{money(cost, "CAD").replace(/\.00$/, "")}</output>
      <input id="st-purchase" type="range" min={0} max={2000} step={25} value={dollars}
        onChange={(event) => setDollars(Number(event.target.value))} aria-valuetext={money(cost, "CAD")}
        style={{ "--fill": `${dollars / 20}%` } as React.CSSProperties} />
      <p className={`st-verdict st-verdict-${verdict.tone}`} aria-live="polite"><strong>{verdict.label}.</strong> {verdict.text}</p>
      <dl className="st-facts">
        <div><dt>Left before payday</dt><dd><CountingFigure value={before} currency="CAD" size="l" tone="auto" /></dd></div>
        <div><dt>Lowest in 60 days</dt><dd><CountingFigure value={lowestAhead - cost} currency="CAD" size="l" tone="auto" /></dd></div>
      </dl>
    </div>
    <div className="st-decision-chart">
      <ChartFrame label="Sample forecast with and without the purchase" dates={window60} currency="CAD" index={index} onIndex={setIndex} today={0} height={320} compactHeight={220}
        series={[
          { id: "plan", label: "Current plan", values: plan, line: "dashed" },
          { id: "tried", label: "With the purchase", values: tried, line: "dotted", tone: "hypothetical" },
        ]}
        markers={planMarkers}
        valueText={(i) => `${dateLabel(window60[i])}: plan ${money(plan[i], "CAD")}, with the purchase ${money(tried[i], "CAD")}`} />
      <ChartLegend hypothetical />
    </div>
  </div>;
}

const instruments = [
  { name: "Pulse", line: "Cash cushion, spending pace and runway, measured from your own ledger." },
  { name: "Sentinel", line: "Missing deposits and unusual bills, found with the evidence attached." },
  { name: "Flight Plan", line: "The next 90 days, every paycheque and bill in order." },
  { name: "Black Box", line: "How each change moved your outlook, revision by revision." },
  { name: "Replay", line: "Your wallet on any past day, reconstructed exactly." },
  { name: "Gravity", line: "Every account, shift and bill, and how hard each pulls on the forecast." },
  { name: "Multiverse", line: "Branch your plan and compare futures side by side." },
  { name: "Chronos", line: "Move through posted and projected cash, one day at a time." },
  { name: "Decision Lab", line: "Try a purchase against your forecast before you commit." },
  { name: "Goals", line: "Savings deadlines checked against the cash you will really have." },
  { name: "Autopilot", line: "Rules that set money aside, previewed before they run." },
];

/** Eleven instruments around one forecast. Selecting one names what it does; it cycles until someone takes over. */
export function IgnitionMap() {
  const [selected, setSelected] = useState(0);
  const [held, setHeld] = useState(false);
  const host = useRef<HTMLDivElement>(null);
  const visible = useInView(host, { amount: 0.4 });
  const reduce = useReducedMotion();
  useEffect(() => {
    if (held || reduce || !visible) return;
    const timer = window.setInterval(() => { if (!document.hidden) setSelected((value) => (value + 1) % instruments.length); }, 2600);
    return () => window.clearInterval(timer);
  }, [held, reduce, visible]);
  const take = (i: number) => { setHeld(true); setSelected(i); };
  return <div ref={host} className="st-ignition" onPointerEnter={() => setHeld(true)}>
    <div className="st-map">
      <svg className="st-map-lines" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
        <ellipse cx="50" cy="50" rx="41" ry="39" />
        <ellipse cx="50" cy="50" rx="24" ry="23" />
        {instruments.map((_, i) => {
          const [x, y] = place(i);
          return <line key={i} x1="50" y1="50" x2={x} y2={y} data-on={i === selected || undefined} />;
        })}
      </svg>
      <div className="st-core" aria-hidden="true"><span>Forecast</span></div>
      <div role="group" aria-label="Ignition instruments">
        {instruments.map(({ name, line }, i) => {
          const [x, y] = place(i);
          return <button key={name} type="button" className="st-node" style={{ left: `${x}%`, top: `${y}%` }} aria-pressed={i === selected}
            aria-describedby={`st-node-${i}`} onClick={() => take(i)} onFocus={() => take(i)}>
            {name}<span id={`st-node-${i}`} className="visually-hidden">{line}</span>
          </button>;
        })}
      </div>
    </div>
    <div className="st-readout" aria-live={held ? "polite" : "off"}>
      <p className="st-kicker">{String(selected + 1).padStart(2, "0")} / {instruments.length}</p>
      <h3>{instruments[selected].name}</h3>
      <p>{instruments[selected].line}</p>
    </div>
  </div>;
}

function place(i: number): [number, number] {
  const angle = -Math.PI / 2 + i * (2 * Math.PI / instruments.length);
  return [50 + 41 * Math.cos(angle), 50 + 39 * Math.sin(angle)];
}
