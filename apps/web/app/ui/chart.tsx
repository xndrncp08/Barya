"use client";

import { useEffect, useId, useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import type { Currency } from "@/lib/model";
import { dateLabel, money } from "@/lib/money";
import { scale } from "@/lib/intelligence";

export type Basis = "confirmed" | "estimated" | "planned" | "hypothetical";
export type Mark = "pay" | "bill" | "in" | "out" | "move";
export type ChartSeries = {
  id: string; label: string; values: (bigint | undefined)[];
  /** Solid for posted or historical, dashed for estimated or projected, dotted for hypothetical. */
  line: "solid" | "dashed" | "dotted";
  tone?: "text" | "muted" | "hypothetical" | "warning"; dash?: string;
};
export type ChartMarker = { index: number; mark: Mark; basis: Basis };

/** The rendered width of an element, so charts draw at device pixels with crisp text. */
export function useWidth<T extends HTMLElement>(fallback = 720) {
  const ref = useRef<T>(null);
  const [width, setWidth] = useState(fallback);
  useEffect(() => {
    const element = ref.current;
    if (!element) return;
    const observer = new ResizeObserver(([entry]) => setWidth(Math.max(240, Math.round(entry.contentRect.width))));
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  return [ref, width] as const;
}

const compactMoney = (value: bigint, currency: Currency) => money(value, currency).replace(/\.00$/, "");

/** A line path through defined values; gaps start a new segment. Linear only, so no value is invented. */
function linePath(values: (bigint | undefined)[], x: (index: number) => number, y: (value: bigint) => number) {
  let d = "";
  let open = false;
  values.forEach((value, index) => {
    if (value === undefined) { open = false; return; }
    d += `${open ? "L" : "M"}${x(index).toFixed(1)},${y(value).toFixed(1)}`;
    open = true;
  });
  return d;
}

function Marker({ mark, basis, cx, cy, small }: { mark: Mark; basis: Basis; cx: number; cy: number; small: boolean }) {
  const r = small ? 2.5 : 3.5;
  const className = `mk mk-${mark} mk-${basis}`;
  if (mark === "pay") return <path className={className} d={`M${cx},${cy - r - 1}L${cx + r + 1},${cy + r}H${cx - r - 1}Z`} />;
  if (mark === "bill") return <path className={className} d={`M${cx - r - 1},${cy - r}H${cx + r + 1}L${cx},${cy + r + 1}Z`} />;
  if (mark === "move") return <path className={className} d={`M${cx},${cy - r}L${cx + r},${cy}L${cx},${cy + r}L${cx - r},${cy}Z`} />;
  return <circle className={className} cx={cx} cy={cy} r={r} />;
}

/**
 * The shared chart foundation: exact bigint-to-pixel scaling, a light grid with mono labels, a zero line
 * and shortfall band, event markers by basis, a crosshair that follows the pointer or the keyboard, and a
 * data table for assistive technology. The frame is a slider; the parent renders the readout.
 */
export function ChartFrame({ label, dates, series, markers = [], currency, index, onIndex, today, height = 280, compactHeight = 200, valueText, caption, annotation, crosshair = true }: {
  label: string; dates: string[]; series: ChartSeries[]; markers?: ChartMarker[]; currency: Currency;
  index: number; onIndex: (index: number) => void; today?: number; height?: number; compactHeight?: number;
  valueText: (index: number) => string; caption?: string;
  /** One marked point, such as the low point before payday. */
  annotation?: { index: number; value: bigint; label: string };
  crosshair?: boolean;
}) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const pattern = useId();
  const plot = useId();
  const [tableOpen, setTableOpen] = useState(false);
  const narrow = width < 600;
  const h = narrow ? compactHeight : height;
  const lane = markers.length ? 24 : 0;
  const top = 20;
  const bottom = h - lane - 22;
  const last = Math.max(1, dates.length - 1);
  // A gutter keeps value labels clear of the lines.
  const inset = narrow ? 44 : 56;
  const x = (i: number) => inset + i * (width - inset - 2) / last;
  const { y, ticks, min } = scale(series.flatMap((item) => item.values.filter((value): value is bigint => value !== undefined)), top, bottom);
  const zero = y(0n);
  const selected = Math.min(Math.max(0, index), dates.length - 1);

  const at = (clientX: number) => {
    const box = ref.current!.getBoundingClientRect();
    onIndex(Math.min(dates.length - 1, Math.max(0, Math.round((clientX - box.left - inset) / (box.width - inset - 2) * last))));
  };
  const keys = (event: KeyboardEvent) => {
    const steps: Record<string, number> = { ArrowLeft: -1, ArrowRight: 1, ArrowDown: -1, ArrowUp: 1, PageDown: -30, PageUp: 30 };
    let next: number | undefined;
    if (event.key in steps) next = selected + steps[event.key] * (event.shiftKey ? 7 : 1);
    else if (event.key === "Home") next = 0;
    else if (event.key === "End") next = dates.length - 1;
    else if (event.key.toLowerCase() === "t" && today !== undefined) next = today;
    if (next === undefined) return;
    event.preventDefault();
    onIndex(Math.min(dates.length - 1, Math.max(0, next)));
  };

  const count = narrow ? 3 : width < 900 ? 5 : 7;
  const labels = Array.from({ length: count }, (_, k) => Math.round(k * last / (count - 1)))
    .filter((i, k, all) => all.indexOf(i) === k && (today === undefined || i === today || Math.abs(i - today) > last / (count * 1.6)));
  // One marker per day, or per week when days are under 8px apart; the most significant kind shows, with a count.
  const bin = (width - inset) / last < 8 ? 7 : 1;
  const groups = new Map<number, ChartMarker[]>();
  for (const marker of markers) {
    const key = bin === 1 ? marker.index : Math.min(dates.length - 1, Math.floor(marker.index / bin) * bin + 3);
    groups.set(key, [...(groups.get(key) ?? []), marker]);
  }
  const rank: Mark[] = ["pay", "bill", "out", "in", "move"];
  const shown = [...groups].map(([at, group]) => {
    const lead = [...group].sort((a, b) => rank.indexOf(a.mark) - rank.indexOf(b.mark))[0];
    return { index: at, mark: lead.mark, basis: group.some(({ basis }) => basis === "confirmed") ? "confirmed" as Basis : lead.basis, count: group.length };
  });

  return <figure className="chart">
    <div ref={ref} className="chart-frame" role="slider" tabIndex={0} aria-label={label} aria-valuemin={0} aria-valuemax={dates.length - 1} aria-valuenow={selected}
      aria-valuetext={valueText(selected)} onKeyDown={keys}
      onPointerDown={(event: PointerEvent) => { event.currentTarget.setPointerCapture(event.pointerId); at(event.clientX); }}
      onPointerMove={(event: PointerEvent) => { if (event.buttons) at(event.clientX); }}>
      <svg viewBox={`0 0 ${width} ${h}`} style={{ width: "100%", height: h }} aria-hidden="true">
        <defs><pattern id={pattern} width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><path d="M0,0V6" className="hatch" /></pattern>
          {/* Lines stay inside the plot even when a series runs past the date axis. */}
          <clipPath id={plot}><rect x={inset} y={0} width={Math.max(0, width - inset)} height={h} /></clipPath></defs>
        {min < 0n && <rect className="shortfall" x={inset} y={zero} width={width - inset} height={Math.max(0, bottom - zero)} fill={`url(#${pattern})`} />}
        {ticks.map((tick) => <g key={String(tick)} className={tick === 0n ? "grid zero" : "grid"}>
          <path d={`M${inset},${y(tick).toFixed(1)}H${width}`} />
          <text x={inset - 8} y={y(tick) + 4} textAnchor="end">{compactMoney(tick, currency)}</text>
        </g>)}
        {today !== undefined && <g className="today-rule"><path d={`M${x(today)},${top - 6}V${bottom}`} />{annotation?.index !== today && <text x={x(today) + 5} y={top - 8}>Today</text>}</g>}
        <g clipPath={`url(#${plot})`}>{series.map((item) => {
          const d = linePath(item.values, x, y);
          return d && <path key={item.id} className={`ln ln-${item.line} tone-${item.tone ?? "text"}`} d={d}
            style={{ d: `path("${d}")`, ...(item.dash ? { strokeDasharray: item.dash } : {}) } as React.CSSProperties} />;
        })}</g>
        {lane > 0 && <path className="lane" d={`M${inset},${bottom + 0.5}H${width}`} />}
        {shown.map((marker) => <g key={marker.index}><Marker mark={marker.mark} basis={marker.basis} cx={x(marker.index)} cy={bottom + 11} small={false} />
          {marker.count > 1 && <text className="mk-count" x={x(marker.index) + 6} y={bottom + 22}>{marker.count}</text>}</g>)}
        {annotation && <g className="annotation"><circle cx={x(annotation.index)} cy={y(annotation.value)} r={5} />
          <text x={Math.min(Math.max(x(annotation.index), inset + 80), width - 80)} y={y(annotation.value) - 12 < top ? y(annotation.value) + 22 : y(annotation.value) - 12} textAnchor="middle">{annotation.label}</text></g>}
        {labels.map((i) => <text key={i} className="axis" x={x(i)} y={h - 5} textAnchor={i === 0 ? "start" : i === last ? "end" : "middle"}>{i === today ? "" : dateLabel(dates[i], true)}</text>)}
        {crosshair && <g className="crosshair" style={{ transform: `translateX(${x(selected).toFixed(1)}px)` }}>
          <path d={`M0,${top - 6}V${bottom}`} />
          {series.map((item) => item.values[selected] !== undefined && <circle key={item.id} className={`tone-${item.tone ?? "text"}`} cy={y(item.values[selected]!)} r={3.5} />)}
        </g>}
      </svg>
    </div>
    <details className="chart-data" onToggle={(event) => setTableOpen(event.currentTarget.open)}>
      <summary>Data table</summary>
      {tableOpen && <div className="table-scroll"><table className="data-table">
        <caption>{caption ?? label}</caption>
        <thead><tr><th scope="col">Date</th>{series.map((item) => <th key={item.id} scope="col">{item.label}</th>)}</tr></thead>
        <tbody>{dates.map((date, i) => <tr key={date}><th scope="row">{dateLabel(date)}</th>
          {series.map((item) => <td key={item.id}>{item.values[i] === undefined ? "–" : money(item.values[i]!, currency)}</td>)}</tr>)}</tbody>
      </table></div>}
    </details>
  </figure>;
}

export function ChartLegend({ predicted = false, hypothetical = false }: { predicted?: boolean; hypothetical?: boolean }) {
  return <ul className="legend" aria-label="Legend">
    <li><span className="key key-solid" />Posted</li>
    <li><span className="key key-dashed" />Projected</li>
    {predicted && <li><span className="key key-predicted" />Earlier forecast</li>}
    {hypothetical && <li><span className="key key-dotted" />What-if</li>}
    <li><svg width="10" height="10" aria-hidden="true"><path d="M5 1 L9 8 H1 Z" className="mk mk-pay mk-confirmed" /></svg>Pay</li>
    <li><svg width="10" height="10" aria-hidden="true"><path d="M1 2 H9 L5 9 Z" className="mk mk-bill mk-confirmed" /></svg>Bill</li>
    <li><svg width="10" height="10" aria-hidden="true"><circle cx="5" cy="5" r="3.5" className="mk mk-in mk-confirmed" /></svg>In</li>
    <li><svg width="10" height="10" aria-hidden="true"><circle cx="5" cy="5" r="3.5" className="mk mk-out mk-confirmed" /></svg>Out</li>
    <li><svg width="10" height="10" aria-hidden="true"><circle cx="5" cy="5" r="3.5" className="mk mk-in mk-estimated" /></svg>Hollow: estimate or plan</li>
  </ul>;
}
