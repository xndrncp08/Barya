"use client";

import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { ArrowDownRight, ArrowUpRight, BriefcaseBusiness, ChartNoAxesCombined, CreditCard, Landmark, Minus, Orbit, Plus, Receipt, Target, Wallet, Workflow, type LucideIcon } from "lucide-react";
import { api, type Branch, type Currency, type MultiverseResult, type Scenario, type Wallet as Ledger } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { addDays } from "@/lib/intelligence";
import { Button, Input, Select, SegmentedControl, Skeleton } from "../ui/controls";
import { Dialog } from "./forms";
import "./gravity.css";

type Node = NonNullable<Branch["gravity"]>[number];
type ID = Node["id"];
type Comparison = { baseline: Branch; branch: Branch; currency: Currency };
const layout: Record<ID, [number, number, LucideIcon]> = {
  Shifts: [21, 17, BriefcaseBusiness], Accounts: [50, 10, Wallet], Autopilot: [79, 17, Workflow],
  Income: [14, 41, ArrowUpRight], Forecast: [50, 47, Orbit], Goals: [86, 41, Target],
  Expenses: [15, 65, Receipt], Loans: [85, 65, Landmark],
  Credit: [32, 84, CreditCard], "Net worth": [66, 84, ChartNoAxesCombined],
};

export function Gravity({ wallet, currency, owner, offline, pending, initial }: {
  initial?: ID;
  wallet: Ledger; currency: Currency; owner: string; offline: boolean; pending: boolean;
}) {
  const today = dayKey();
  const [days, setDays] = useState(90);
  const [choice, setChoice] = useState("");
  const [draft, setDraft] = useState<Scenario>();
  const [amount, setAmount] = useState("");
  const saved = wallet.plans.scenarios.filter((s) => !s.archived);
  const quick = choice === "purchase" || choice === "income";
  const scenario = saved.find((s) => s.id === choice);
  const body = { currency, anchorDate: today, days, scenarioIds: scenario ? [scenario.id] : [], draft };
  const result = useQuery({
    queryKey: ["gravity", owner, wallet.version, body],
    staleTime: 60_000,
    enabled: !offline && !pending,
    queryFn: ({ signal }) => api<MultiverseResult>("multiverse/evaluate", { owner, body, signal }),
  });
  const data = result.data;
  return <div className="gravity">
    <form className="gravity-controls" onSubmit={(event) => {
      event.preventDefault();
      if (!quick || cents(amount) <= 0n) return;
      setDraft({ id: crypto.randomUUID(), name: choice === "income" ? "Extra income tomorrow" : "Purchase tomorrow",
        refresh: "live", baseVersion: wallet.version, archived: false, changes: [{ kind: choice, date: addDays(today, 1), amount }] });
    }}>
      <Select label="Compare with current plan" value={choice} onChange={(e) => { setChoice(e.target.value); setDraft(undefined); }}>
        <option value="">Current plan</option><option value="purchase">Purchase tomorrow</option><option value="income">Extra income tomorrow</option>
        {saved.length > 0 && <optgroup label="Multiverse">{saved.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</optgroup>}
      </Select>
      {quick && <><Input label={"Amount (" + currency + ")"} required inputMode="decimal" pattern="[0-9]{1,11}([.][0-9]{1,2})?" value={amount}
        onChange={(e) => { setAmount(e.target.value); setDraft(undefined); }} />
        <Button type="submit" disabled={!/^\d{1,11}(\.\d{1,2})?$/.test(amount) || cents(amount) <= 0n}>Compare</Button></>}
      <SegmentedControl label="Horizon" options={[30,90,365].map(value => ({ value, label: value === 365 ? "1Y" : value+"D" }))} value={days} onChange={setDays} />
    </form>
    {offline || pending ? <p role="status">Reconnect and sync changes to trace your plan.</p> :
      result.isError ? <p role="alert">{result.error.message} <button className="text-button" onClick={() => void result.refetch()}>Retry</button></p> :
      !data ? <Skeleton lines={6} label="Tracing cash flows" /> :
      <GravityMap initial={initial} baseline={data.baseline} branch={data.branches[0] ?? data.baseline} currency={currency} />}
    <p className="form-note">Explore saved plans in <a href="#multiverse">Multiverse</a> or test a shift, loan or purchase in <a href="#decisions">Decision Lab</a>. Comparisons never change the ledger.</p>
  </div>;
}

export function GravityLink(props: Comparison) {
  const [open, setOpen] = useState(false);
  return <>
    <Button icon={Orbit} onClick={() => setOpen(true)}>Trace in Gravity</Button>
    {open && <Dialog title="Gravity" className="gravity-dialog" close={() => setOpen(false)}><GravityMap {...props} /></Dialog>}
  </>;
}

function GravityMap({ baseline, branch, currency, initial }: Comparison & { initial?: ID }) {
  const [focus, select] = useState<ID>(initial ?? "Forecast");
  const [zoom, setZoom] = useState(1);
  const [view, setView] = useState("Map");
  const viewport = useRef<HTMLDivElement>(null);
  const nodes = branch.gravity ?? [];
  const selected = nodes.find(n => n.id === focus);
  if (!selected || !baseline.gravity) return <p>Gravity requires an updated projection service.</p>;
  const compare = branch.id !== baseline.id;
  function value(n: Node, delta = false) {
    const before = delta && baseline.gravity?.find(b => b.id === n.id);
    const count = n.id === "Shifts";
    const parse = count ? BigInt : cents;
    const amount = parse(n.value) - (before ? parse(before.value) : 0n);
    if (delta && !amount) return "";
    return (delta && amount > 0n ? "+" : "") + (count ? String(amount) : money(amount, currency));
  }
  const changed = nodes.filter(n => compare && value(n, true));
  const path = new Set<ID>([focus]);
  function walk(id: ID, upstream: boolean) {
    for (const next of nodes) {
      if (path.has(next.id)) continue;
      if (upstream ? nodes.find(n => n.id === id)?.inputs.includes(next.id) : next.inputs.includes(id)) {
        path.add(next.id);
        walk(next.id, upstream);
      }
    }
  }
  walk(focus, true);
  walk(focus, false);
  function magnify(next: number) {
    setZoom(next);
    requestAnimationFrame(() => {
      const el = viewport.current;
      if (el) el.scrollTo(el.scrollWidth * layout[focus][0] / 100 - el.clientWidth / 2, el.scrollHeight * layout[focus][1] / 100 - el.clientHeight / 2);
    });
  }
  const output = nodes.filter(n => n.inputs.includes(focus));
  return <section className="gravity-frame pane" aria-label="Gravity">
    <header><div><h2>{branch.name}</h2><p className="inst">{compare ? "Hypothetical" : "Estimated"} · {currency} · v{branch.evaluatedAt} · through {dateLabel(branch.points.at(-1)!.date)}</p></div>
      <SegmentedControl label="Gravity view" options={["Map","List"].map(value => ({ value, label: value }))} value={view} onChange={setView} />
    </header>
    {branch.evaluatedAt !== baseline.evaluatedAt && <p className="notice">Pinned scenario. Differences from v{baseline.evaluatedAt} include wallet changes.</p>}
    <div className="gravity-body">
      {view === "Map" ? <div className="gravity-sky">
        <div className="gravity-window" ref={viewport}>
          <div className="gravity-system" style={{ width: zoom*100+"%", height: zoom*100+"%" }}>
            <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
              {[19, 30, 39, 46].map(r => <ellipse key={r} cx="50" cy="47" rx={r} ry={r*.96} className="gravity-track" />)}
              <ellipse cx="50" cy="47" rx="58" ry="22" transform="rotate(-28 50 47)" className="gravity-track" />
              {nodes.flatMap(node => node.inputs.map(id => {
                const [x,y] = layout[id], [u,v] = layout[node.id];
                const d = "M"+x+" "+y+" Q"+((x+u)/2+(v-y)*.19)+" "+((y+v)/2-(u-x)*.19)+" "+u+" "+v;
                const active = path.has(id) && path.has(node.id);
                return <g key={id+node.id} className={active ? "lit" : ""}><path d={d} />
                  {active && <path key={focus+branch.id} pathLength="1" className="gravity-signal" d={d} />}</g>;
              }))}
            </svg>
            {nodes.map(n => {
              const [x,y,Icon] = layout[n.id];
              const delta = compare && value(n, true);
              return <button key={n.id} className="gravity-node" data-lit={path.has(n.id)} data-center={n.id==="Forecast"}
                aria-label={[n.id,delta,value(n)].filter(Boolean).join(" ")} aria-pressed={focus===n.id} style={{ left: x+"%", top: y+"%" }} onClick={() => select(n.id)}>
                <span><Icon aria-hidden size={n.id==="Forecast" ? 29 : 19} strokeWidth={1.6} /></span>
                <b>{n.id}</b>{delta && <small>{delta}</small>}
              </button>;
            })}
          </div>
        </div>
        <div className="gravity-reading" aria-hidden>{focus} · {value(selected)}</div>
        <div className="gravity-zoom"><button aria-label="Zoom out" disabled={zoom===1} onClick={() => magnify(zoom-.5)}><Minus size={16} /></button>
          <button aria-label={"Reset zoom "+zoom*100+"%"} onClick={() => magnify(1)}>{zoom*100}%</button>
          <button aria-label="Zoom in" disabled={zoom===2} onClick={() => magnify(zoom+.5)}><Plus size={16} /></button></div>
      </div> : <div className="gravity-list">{nodes.map(n => <button key={n.id} aria-pressed={focus===n.id} onClick={() => select(n.id)}>
        <span>{n.id}<small>{n.inputs.length ? "From "+n.inputs.join(", ") : "No incoming paths"}</small></span><strong>{value(n)}</strong></button>)}</div>}
      <aside className="gravity-insight">
        <div aria-live="polite" aria-atomic="true" key={focus}><h3>{focus}</h3>
          <strong>{value(selected)}</strong>
          {compare && <p>{value(selected,true) || "Unchanged"} vs current plan</p>}
          <p>{selected.detail}</p>
        </div>
        {focus==="Goals" && branch.goals?.map(g => <p key={g.id}>{g.name} · {money(cents(g.projected),currency)} · {g.completion ? dateLabel(g.completion) : "Beyond forecast"}</p>)}
        {nodes.filter(n => selected.inputs.includes(n.id) || output.includes(n)).map(n => <button key={n.id} onClick={() => select(n.id)}>
          <span>{output.includes(n) ? <ArrowUpRight size={16}/> : <ArrowDownRight size={16}/>} {output.includes(n) ? "Feeds" : "From"} {n.id}</span>{value(n)}</button>)}
        {!selected.inputs.length && !output.length && <p>No active paths in this period.</p>}
        {compare && <><h3>Changes vs current plan</h3>
          {!changed.length && <p>No change to these totals.</p>}
          {changed.map(n => <button key={n.id} onClick={() => select(n.id)}>{n.id}<b>{value(n,true)}</b></button>)}</>}
      </aside>
    </div>
  </section>;
}
