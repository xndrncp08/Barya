"use client";

import { useEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { CalendarRange, Pause, Rewind } from "lucide-react";
import { api, type Currency, type Entry, type Forecast, type ForecastEvent, type MultiverseResult, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, history, money } from "@/lib/money";
import { daysBetween, earlierProjection, pastForecast, scale } from "@/lib/intelligence";
import { EntryRows, EventRows, useWidth } from "./figures";
import { readLog } from "./queries";
import { EventDetail } from "./today";
import { Dialog } from "./forms";

const zooms = [{ days: 30, label: "30D" }, { days: 90, label: "90D" }, { days: 365, label: "1Y" }] as const;
type Mark = "pay" | "bill" | "in" | "out" | "move";
type Day = { date: string; balance: bigint; past: boolean; entries: Entry[]; events: ForecastEvent[]; predicted?: bigint };
const longDate = (date: string) => new Intl.DateTimeFormat("en-CA", { weekday: "long", month: "long", day: "numeric", year: "numeric", timeZone: "UTC" }).format(new Date(`${date}T12:00:00Z`));
const reduced = () => typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;

function markOf(item: Entry | ForecastEvent): Mark {
  if ("accountId" in item) return item.kind === "income" ? "in" : item.kind === "expense" ? "out" : "move";
  if (item.kind === "paycheck") return "pay";
  if (item.kind === "obligation") return "bill";
  return cents(item.amount) >= 0n ? "in" : "out";
}

export function Chronos({ owner, wallet, currency, offline, chooseEntry, go }: {
  owner: string; wallet: Wallet; currency: Currency; offline: boolean; chooseEntry: (entry: Entry) => void; go: (destination: "future" | "work") => void;
}) {
  const today = dayKey();
  const [span, setSpan] = useState<30 | 90 | 365>(90);
  const [compare, setCompare] = useState(true);
  const [event, setEvent] = useState<ForecastEvent>();
  const forecast = useQuery({
    queryKey: ["chronos", owner, currency, today, wallet.version],
    enabled: !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<Forecast>("forecast", { owner, signal, body: { currency, anchorDate: today, days: 120 } }),
  });
  const year = useQuery({
    queryKey: ["chronos-year", owner, currency, today, wallet.version],
    enabled: !offline && span === 365,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<MultiverseResult>("multiverse/evaluate", { owner, signal, body: { currency, anchorDate: today, days: 365 } }),
  });
  // The oldest forecast this device recorded at least a week ago, recomputed exactly at that version.
  const [past] = useState(() => pastForecast(readLog(owner, currency), today));
  const earlier = useQuery({
    queryKey: ["chronos-past", owner, currency, past, wallet.version],
    enabled: !offline && !!past,
    queryFn: ({ signal }) => api<Forecast>("forecast", { owner, signal, body: {
      currency, anchorDate: past![0], days: Math.min(120, Math.max(7, daysBetween(past![0], today))),
      ...(past![1] < wallet.version ? { compareVersion: past![1] } : {}),
    } }),
  });

  const days = useMemo<Day[]>(() => {
    const entries = new Map<string, Entry[]>();
    for (const entry of wallet.entries) if (entry.currency === currency) entries.set(entry.date, [...(entries.get(entry.date) ?? []), entry]);
    const events = new Map<string, ForecastEvent[]>();
    for (const item of forecast.data?.currency === currency ? forecast.data.events : []) events.set(item.date, [...(events.get(item.date) ?? []), item]);
    const predicted = new Map((earlier.data?.currency === currency ? earlierProjection(earlier.data) : []).map(({ date, balance }) => [date, balance]));
    const past = history(wallet, currency, span + 1, today).map(({ date, balance }): Day =>
      ({ date, balance, past: true, entries: entries.get(date) ?? [], events: [], predicted: predicted.get(date) }));
    const ahead = span === 365 ? year.data?.currency === currency ? year.data.baseline.points : [] : forecast.data?.currency === currency ? forecast.data.points.slice(0, span) : [];
    return [...past, ...ahead.map(({ date, balance }): Day => ({ date, balance: cents(balance), past: false, entries: [], events: events.get(date) ?? [] }))];
  }, [currency, earlier.data, forecast.data, span, today, wallet, year.data]);

  const todayIndex = span;
  const [cursor, setCursor] = useState<string>(today);
  const index = Math.max(0, days.findIndex(({ date }) => date === cursor));
  const selected = days[index] ?? days[todayIndex];
  const move = (next: number) => setCursor(days[Math.min(days.length - 1, Math.max(0, next))].date);

  const [playing, setPlaying] = useState(false);
  const timer = useRef<number>(undefined);
  useEffect(() => () => window.clearTimeout(timer.current), []);
  function play() {
    if (playing) { window.clearTimeout(timer.current); setPlaying(false); return; }
    const start = Math.max(0, todayIndex - 30);
    // Reduced motion steps a week at a time instead of sweeping day by day.
    const [step, delay] = reduced() ? [7, 650] : [1, 90];
    let at = start;
    setPlaying(true);
    const tick = () => {
      setCursor(days[at].date);
      if (at >= todayIndex) { setPlaying(false); return; }
      at = Math.min(todayIndex, at + step);
      timer.current = window.setTimeout(tick, delay);
    };
    tick();
  }

  const loading = !forecast.data && !forecast.isError;
  const comparison = days.some((day) => day.predicted !== undefined);
  return <div className="chronos-view">
    <section className="chronos-stage" aria-labelledby="chronos-date">
      <div className="chronos-readout" aria-live={playing ? "off" : "polite"}>
        <p className="chronos-tense">{selected.date === today ? "Today" : selected.past ? `${daysBetween(selected.date, today)} days ago · posted` : `In ${daysBetween(today, selected.date)} days · projected`}</p>
        <h2 id="chronos-date">{longDate(selected.date)}</h2>
        <p className={`chronos-balance figure ${selected.balance < 0n ? "short" : ""}`}>{money(selected.balance, currency)}</p>
        {selected.predicted !== undefined && compare && <p className="chronos-versus">Forecast from {dateLabel(past![0], true)} expected <span className="figure">{money(selected.predicted, currency)}</span> · <span className="figure">{selected.balance - selected.predicted >= 0n ? "+" : ""}{money(selected.balance - selected.predicted, currency)}</span> actual difference</p>}
      </div>
      <div className="chronos-controls">
        <div className="period-toggle" role="group" aria-label="Zoom">{zooms.map((zoom) =>
          <button key={zoom.days} aria-pressed={span === zoom.days} onClick={() => { setSpan(zoom.days); setCursor(today); }}>{zoom.label}</button>)}</div>
        <button className="chronos-button" onClick={play} aria-pressed={playing}>{playing ? <Pause size={15} /> : <Rewind size={15} />}{playing ? "Stop" : "Replay last month"}</button>
        <button className="chronos-button" onClick={() => setCursor(today)}><CalendarRange size={15} /> Today</button>
        {past && <label className="chronos-check"><input type="checkbox" checked={compare} onChange={(event) => setCompare(event.target.checked)} />Forecast vs actual</label>}
      </div>
      {loading ? <p className="chronos-wait" role="status">Projecting the months ahead…</p> :
        <Timeline days={days} index={index} todayIndex={todayIndex} currency={currency} compare={compare && comparison} move={move} span={span} />}
      <ul className="chronos-legend" aria-label="Legend">
        <li><span className="key-line past" />Posted cash</li><li><span className="key-line future" />Projection</li>
        {compare && comparison && <li><span className="key-line predicted" />Earlier forecast</li>}
        <li><svg width="12" height="12" aria-hidden="true"><path d="M6 1 L11 10 H1 Z" className="mark-pay" /></svg>Paycheque</li>
        <li><svg width="12" height="12" aria-hidden="true"><path d="M1 2 H11 L6 11 Z" className="mark-bill" /></svg>Bill</li>
        <li><svg width="12" height="12" aria-hidden="true"><circle cx="6" cy="6" r="4" className="mark-in" /></svg>Income</li>
        <li><svg width="12" height="12" aria-hidden="true"><circle cx="6" cy="6" r="4" className="mark-out" /></svg>Spending</li>
        <li><svg width="12" height="12" aria-hidden="true"><circle cx="6" cy="6" r="4" className="hollow" /></svg>Estimate (hollow)</li>
      </ul>
    </section>

    <section className="chronos-inspector" aria-labelledby="inspector-heading">
      <header><h2 id="inspector-heading">{selected.past ? "Posted that day" : "Expected that day"}</h2>
        <span className="muted">{dateLabel(selected.date)}</span></header>
      {selected.past ? <EntryRows entries={selected.entries} accounts={wallet.accounts} choose={chooseEntry} /> :
        <EventRows events={selected.events} currency={currency} open={(item) => {
          const entry = item.kind === "scheduled" ? wallet.entries.find(({ id }) => id === item.sourceId) : undefined;
          if (entry) chooseEntry(entry); else setEvent(item);
        }} />}
      {!selected.past && daysBetween(today, selected.date) > 120 && <p className="form-note">Balances reach 365 days; individual events are listed for the first 120.</p>}
    </section>

    <details className="assumptions chronos-notes">
      <summary>What Chronos shows</summary>
      <ul>
        <li>Up to today, the line is posted cash in cash, chequing and savings accounts, rebuilt from your ledger day by day.</li>
        <li>After today it is the server’s projection: estimated paycheques, planned bills and posted future-dated entries{span === 365 ? ", extended to a year by Multiverse’s baseline" : ""}. The shaded band is cash below zero.</li>
        <li>{past ? <>Forecast vs actual recomputes the forecast this device recorded on {dateLabel(past[0])} (ledger version {past[1]}) and draws what it expected for days that have now passed. The difference is what actually happened that the plan did not know.</> :
          "Forecast vs actual appears once this device has a forecast at least a week old to check against what was posted."}</li>
      </ul>
    </details>

    {event && <Dialog title={event.kind === "paycheck" ? "Paycheque estimate" : event.description} close={() => setEvent(undefined)}>
      <div className="drill"><EventDetail event={event} wallet={wallet} currency={currency} go={go} /></div>
    </Dialog>}
  </div>;
}

function Timeline({ days, index, todayIndex, currency, compare, move, span }: {
  days: Day[]; index: number; todayIndex: number; currency: Currency; compare: boolean; move: (index: number) => void; span: number;
}) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const height = width < 600 ? 250 : 330;
  const left = 8;
  const right = width < 600 ? 8 : 64;
  const lane = height - 44;
  const bottom = lane - 18;
  const values = days.flatMap((day) => compare && day.predicted !== undefined ? [day.balance, day.predicted] : [day.balance]);
  const { y, ticks } = scale(values, 24, bottom);
  const x = (i: number) => left + i * (width - left - right) / Math.max(1, days.length - 1);
  const path = (from: number, to: number, value: (day: Day) => bigint | undefined) => {
    let d = "";
    for (let i = from; i <= to; i++) {
      const v = value(days[i]);
      if (v === undefined) continue;
      d += `${d ? "L" : "M"}${x(i).toFixed(2)},${y(v).toFixed(2)}`;
    }
    return d;
  };
  const last = days.length - 1;
  const zero = y(0n);
  const selected = days[index];
  const at = (clientX: number) => {
    const box = ref.current!.getBoundingClientRect();
    move(Math.round((clientX - box.left - left) / (width - left - right) * last));
  };
  const keys = (event: KeyboardEvent) => {
    const steps: Record<string, number> = { ArrowLeft: -1, ArrowRight: 1, ArrowDown: -1, ArrowUp: 1, PageDown: -30, PageUp: 30 };
    if (event.key in steps) move(index + steps[event.key] * (event.shiftKey ? 7 : 1));
    else if (event.key === "Home") move(0);
    else if (event.key === "End") move(last);
    else if (event.key.toLowerCase() === "t") move(todayIndex);
    else return;
    event.preventDefault();
  };
  const labels = [0, Math.round(last / 4), todayIndex, Math.round(last * 3 / 4), last].filter((value, i, all) => all.indexOf(value) === i && (value === todayIndex || Math.abs(value - todayIndex) > last / 9));
  const events = selected.past ? selected.entries.length : selected.events.length;
  return <div ref={ref} className="timeline" role="slider" tabIndex={0} aria-label="Chronos timeline" aria-valuemin={0} aria-valuemax={last} aria-valuenow={index}
    aria-valuetext={`${dateLabel(selected.date)}, ${money(selected.balance, currency)}, ${events} ${events === 1 ? "event" : "events"}`}
    onKeyDown={keys} onPointerDown={(event: PointerEvent) => { event.currentTarget.setPointerCapture(event.pointerId); at(event.clientX); }}
    onPointerMove={(event: PointerEvent) => { if (event.buttons) at(event.clientX); }}>
    <svg viewBox={`0 0 ${width} ${height}`} style={{ width: "100%", height }} aria-hidden="true">
      <rect className="past-field" x={left} y={0} width={Math.max(0, x(todayIndex) - left)} height={lane} />
      {zero < bottom && <rect className="shortfall-band" x={left} y={zero} width={width - left - right} height={bottom - zero} />}
      {ticks.map((tick) => <g key={String(tick)} className={tick === 0n ? "tick zero" : "tick"}>
        <path d={`M${left},${y(tick)} H${width - right}`} />
        {width >= 600 && <text x={width - right + 8} y={y(tick) + 4}>{money(tick, currency).replace(/\.00$/, "")}</text>}
      </g>)}
      {compare && <path className="line-predicted" d={path(0, todayIndex, (day) => day.predicted)} />}
      <path className="area-past" d={`${path(0, todayIndex, (day) => day.balance)} L${x(todayIndex)},${bottom} L${x(0)},${bottom} Z`} />
      <path className="line-past" d={path(0, todayIndex, (day) => day.balance)} />
      <path className="line-future" d={path(todayIndex, last, (day) => day.balance)} />
      <g className="today-marker"><path d={`M${x(todayIndex)},10 V${lane}`} /><text x={x(todayIndex)} y={9} textAnchor="middle">Today</text></g>
      {days.map((day, i) => {
        const marks = [...day.entries.map(markOf), ...day.events.map(markOf)].slice(0, 3);
        const hollow = day.events.map((event) => event.basis !== "confirmed");
        return marks.map((mark, j) => <Marker key={`${day.date}-${j}`} mark={mark} cx={x(i)} cy={lane + 9 + j * 10} hollow={!day.past && hollow[j - day.entries.length]} small={span === 365} />);
      })}
      <path className="lane-rule" d={`M${left},${lane + 1} H${width - right}`} />
      {labels.map((i) => <text key={i} className="axis-label" x={x(i)} y={height - 4} textAnchor={i === 0 ? "start" : i === last ? "end" : "middle"}>{i === todayIndex ? "" : dateLabel(days[i].date, true)}</text>)}
      <g className="cursor" style={{ transform: `translateX(${x(index)}px)` }}>
        <path d={`M0,14 V${lane}`} />
        <circle cy={y(selected.balance)} r={5} />
      </g>
    </svg>
  </div>;
}

function Marker({ mark, cx, cy, hollow, small }: { mark: Mark; cx: number; cy: number; hollow: boolean; small: boolean }) {
  const r = small ? 2.6 : 3.6;
  const className = `mark-${mark}${hollow ? " hollow" : ""}`;
  if (mark === "pay") return <path className={className} d={`M${cx},${cy - r - 1} L${cx + r + 1},${cy + r} H${cx - r - 1} Z`} />;
  if (mark === "bill") return <path className={className} d={`M${cx - r - 1},${cy - r} H${cx + r + 1} L${cx},${cy + r + 1} Z`} />;
  return <circle className={className} cx={cx} cy={cy} r={mark === "move" ? r - 1 : r} />;
}
