"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { CalendarRange, Pause, Rewind } from "lucide-react";
import { api, type Currency, type Entry, type Forecast, type ForecastEvent, type MultiverseResult, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, dayLabel, history, money } from "@/lib/money";
import { daysBetween, earlierProjection, pastForecast } from "@/lib/intelligence";
import { Figure, InstrumentLabel, UnitTag } from "../ui/figure";
import { ChartFrame, ChartLegend, type ChartMarker } from "../ui/chart";
import { SegmentedControl, Skeleton } from "../ui/controls";
import { EntryRows, EventRows, markOf } from "./figures";
import { readLog } from "./queries";
import { EventDetail } from "./today";
import { Dialog } from "./forms";

const zooms = [{ value: 30, label: "30D" }, { value: 90, label: "90D" }, { value: 365, label: "1Y" }] as const;
type Day = { date: string; balance: bigint; past: boolean; entries: Entry[]; events: ForecastEvent[]; predicted?: bigint };
const longDate = (date: string) => new Intl.DateTimeFormat("en-CA", { weekday: "long", month: "long", day: "numeric", year: "numeric", timeZone: "UTC" }).format(new Date(`${date}T12:00:00Z`));
const reduced = () => typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;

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
  const markers: ChartMarker[] = days.flatMap((day, i) => [
    ...day.entries.filter((entry) => entry.kind !== "opening").map((entry): ChartMarker => ({ index: i, mark: markOf(entry), basis: "confirmed" })),
    ...day.events.map((item): ChartMarker => ({ index: i, mark: markOf(item), basis: item.basis })),
  ]);
  const showCompare = compare && comparison;
  const count = (day: Day) => day.past ? day.entries.length : day.events.length;
  return <div className="chronos-view">
    <section className="pane chronos-stage" aria-labelledby="chronos-date">
      <div className="chronos-head">
        <div className="chronos-readout" aria-live={playing ? "off" : "polite"}>
          <InstrumentLabel>{selected.date === today ? "Today" : selected.past ? `${daysBetween(selected.date, today)} days ago · posted` : `In ${daysBetween(today, selected.date)} days · projected`}</InstrumentLabel>
          <h2 id="chronos-date">{longDate(selected.date)}</h2>
          <p className="chronos-balance"><Figure value={selected.balance} currency={currency} size="xl" tone={selected.balance < 0n ? "negative" : undefined} />
            <UnitTag tone={selected.past ? "confirmed" : "estimated"}>{selected.past ? "Posted" : "Projected"}</UnitTag></p>
          {selected.predicted !== undefined && compare && <p className="chronos-versus">Forecast from {dateLabel(past![0], true)} expected <Figure value={selected.predicted} currency={currency} /> · <Figure value={selected.balance - selected.predicted} currency={currency} signed tone="auto" /> actual difference</p>}
        </div>
        <div className="chronos-controls">
          <SegmentedControl label="Zoom" value={span} options={zooms} onChange={(value) => { setSpan(value); setCursor(today); }} />
          <button className="button button-outline" onClick={play} aria-pressed={playing}>{playing ? <Pause size={16} strokeWidth={1.5} aria-hidden="true" /> : <Rewind size={16} strokeWidth={1.5} aria-hidden="true" />}{playing ? "Stop" : "Replay last month"}</button>
          <button className="text-button" onClick={() => setCursor(today)}><CalendarRange size={16} strokeWidth={1.5} aria-hidden="true" /> Today</button>
          {past && <label className="check"><input type="checkbox" checked={compare} onChange={(event) => setCompare(event.target.checked)} />Forecast vs actual</label>}
        </div>
      </div>
      {loading ? <Skeleton lines={6} label="Projecting the months ahead" /> :
        <ChartFrame label="Chronos timeline" dates={days.map(({ date }) => date)} currency={currency} index={index} onIndex={move} today={todayIndex} height={330} compactHeight={240}
          markers={markers} valueText={(i) => `${dateLabel(days[i].date)}, ${money(days[i].balance, currency)}, ${count(days[i])} ${count(days[i]) === 1 ? "event" : "events"}`}
          series={[
            ...(showCompare ? [{ id: "predicted", label: "Earlier forecast", values: days.map((day) => day.predicted), line: "dashed" as const, tone: "muted" as const, dash: "1 4" }] : []),
            { id: "posted", label: "Posted cash", values: days.map((day, i) => i <= todayIndex ? day.balance : undefined), line: "solid" },
            { id: "projected", label: "Projected cash", values: days.map((day, i) => i >= todayIndex ? day.balance : undefined), line: "dashed" },
          ]} />}
      <ChartLegend predicted={!!showCompare} />
    </section>

    <section className="pane chronos-inspector" aria-labelledby="inspector-heading">
      <header className="pane-head"><h2 id="inspector-heading">{selected.past ? "Posted that day" : "Expected that day"}</h2>
        <InstrumentLabel>{dateLabel(selected.date)}</InstrumentLabel></header>
      {selected.past ? <EntryRows entries={selected.entries} accounts={wallet.accounts} choose={chooseEntry} /> :
        <EventRows events={selected.events} currency={currency} open={(item) => {
          const entry = item.kind === "scheduled" ? wallet.entries.find(({ id }) => id === item.sourceId) : undefined;
          if (entry) chooseEntry(entry); else setEvent(item);
        }} />}
      {!selected.past && daysBetween(today, selected.date) > 120 && <p className="form-note">Balances reach 365 days; individual events are listed for the first 120.</p>}
    </section>

    <section className="pane chronos-nearby" aria-labelledby="nearby-heading">
      <header className="pane-head"><h2 id="nearby-heading">Around this day</h2><InstrumentLabel>Seven days either side</InstrumentLabel></header>
      <div className="table-wrap"><table className="data-table nearby-table">
        <caption className="visually-hidden">Balances and activity around {dateLabel(selected.date)}</caption>
        <thead><tr><th scope="col">Day</th><th scope="col">Balance</th><th scope="col">Change</th><th scope="col">Activity</th></tr></thead>
        <tbody>{days.slice(Math.max(0, index - 7), index + 8).map((day, offset) => {
          const at = Math.max(0, index - 7) + offset;
          const previous = at > 0 ? days[at - 1].balance : day.balance;
          const change = day.balance - previous;
          const activity = day.past ? day.entries.length : day.events.length;
          return <tr key={day.date} aria-current={at === index ? "date" : undefined} className={day.date === today ? "is-today" : undefined}>
            <th scope="row"><button className="text-button" onClick={() => move(at)}>{day.date === today ? "Today" : dayLabel(day.date)}</button></th>
            <td><Figure value={day.balance} currency={currency} tone={day.balance < 0n ? "negative" : undefined} /></td>
            <td>{change === 0n ? "–" : <Figure value={change} currency={currency} signed tone="auto" />}</td>
            <td>{activity ? `${activity} ${day.past ? "posted" : "expected"}` : "–"}</td>
          </tr>;
        })}</tbody>
      </table></div>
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
