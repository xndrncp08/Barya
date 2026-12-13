"use client";

import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { motion, useReducedMotion } from "motion/react";
import { ArrowRight, ChevronLeft, ChevronRight, Radio } from "lucide-react";
import { api, type Entry, type Recording, type Wallet } from "@/lib/model";
import { cents, dayKey, money } from "@/lib/money";
import { updateRecord } from "@/lib/offline";
import { Button, ErrorState, Skeleton } from "../ui/controls";
import { settle } from "../ui/motion";
import "./black-box.css";

type Event = Recording["events"][number];
type Props = {
  initial?: number; owner: string; wallet: Wallet; offline: boolean; pending: boolean; cached?: Recording;
  chooseEntry: (entry: Entry) => void;
  go: (to: "gravity" | "goals" | "flight-plan" | "inbox" | "multiverse" | "paycheques", node?: Event["path"][number]) => void;
};
const cad = (n: bigint) => money(n, "CAD");
const signed = (n: bigint) => (n > 0n ? "+" : "") + cad(n);
const clock = (event: Event) => new Date(event.submittedAt).toLocaleString("en-CA", { dateStyle: "medium", timeStyle: "medium" });

export function BlackBox(props: Props) {
  const { wallet, owner, offline, pending, cached } = props;
  const [end, setEnd] = useState<number>();
  const toVersion = Math.min(end ?? wallet.version, wallet.version);
  const fromVersion = Math.max(0, toVersion - 8);
  const anchorDate = dayKey();
  const query = useQuery({
    queryKey: ["black-box", owner, anchorDate, toVersion],
    enabled: !offline && toVersion > 0,
    staleTime: 60000,
    queryFn: async ({ signal }) => {
      const data = await api<Recording>("black-box", { owner, body: { anchorDate, fromVersion, toVersion }, signal });
      if (toVersion === wallet.version) await updateRecord(owner, r => r.wallet?.version === toVersion ? { ...r, recording: data } : r);
      return data;
    },
  });
  const saved = cached?.events.at(-1)?.version === toVersion ? cached : undefined;
  const data = query.data ?? saved;
  return <div className="black-box">
    <header className="bb-head">
      <div><h2>Black Box</h2><p>Revision history · 90-day CAD outlook</p>
        {wallet.version > 0 && <a className="text-button" href="#replay">Explore history in Replay</a>}
      </div>
      {wallet.version > 0 && <div className="bb-controls">
        <Button disabled={!fromVersion || offline} aria-label="Earlier revisions" onClick={() => setEnd(fromVersion)}><ChevronLeft size={17} /></Button>
        <span>v{fromVersion} → v{toVersion}</span>
        <Button disabled={toVersion === wallet.version || offline} aria-label="Later revisions" onClick={() => setEnd(toVersion + 8 >= wallet.version ? undefined : toVersion + 8)}><ChevronRight size={17} /></Button>
        {end !== undefined && <Button onClick={() => setEnd(undefined)}>Latest</Button>}
      </div>}
    </header>
    {(pending || offline || (data && query.isError)) && <p role="status" className="notice">Showing recorded revisions only. Pending changes appear after sync.</p>}
    {!wallet.version ? <p className="pane bb-info">Add an account to begin recording wallet history.</p> :
      data ? <Playback {...props} data={data} key={data.anchorDate + toVersion} /> :
      query.isError || offline ? <ErrorState retry={() => void query.refetch()}>Reconnect and sync to retrieve these revisions.</ErrorState> :
      <Skeleton label="Replaying wallet revisions" lines={9} />}
  </div>;
}

function Playback({data, wallet, go, chooseEntry, initial}: Props & {data: Recording}) {
  const reduce = useReducedMotion();
  const events = data.events;
  const [index, select] = useState(() => {
    const target = events.findIndex(e => e.version === initial);
    return target < 0 ? events.length - 1 : target;
  });
  const timeline = useRef<HTMLOListElement>(null);
  function choose(i: number) {
    select(i);
    const strip = timeline.current;
    const row = strip?.children[events.length - 1 - i];
    if (strip && row instanceof HTMLElement && strip.scrollWidth > strip.clientWidth) {
      strip.scrollTo({ left: row.offsetLeft, behavior: reduce ? "instant" : "smooth" });
    }
  }
  const current = events[index];
  const entry = wallet.entries.find(e => e.id === current.id);
  const start = cents(events[0].forecast.before);
  const values = [start, ...events.map(e => cents(e.forecast.after))];
  const high = values.reduce((a,b) => a > b ? a : b);
  const low = values.reduce((a,b) => a < b ? a : b);
  // Only pixel positions use Number. All displayed amounts and deltas stay in minor units.
  const y = (v: bigint) => high === low ? 50 : 9 + Number((high - v) * 8200n / (high - low)) / 100;
  const selected = cents(current.forecast.change);
  const focus = current.path[0];
  return <>
    <section className="bb-deck" aria-label="Estimated ending cash waterfall">
      <div className="bb-line"><Radio size={16} /> As of {data.anchorDate} · Estimated ending cash</div>
      <div className="bb-total">{cad(values.at(-1)!)} <small>{signed(values.at(-1)! - start)} over {events.length} {events.length === 1 ? "revision" : "revisions"}</small></div>
      <div className="bb-plot">
        {events.map((e,i) => {
          const before = y(values[i]), after = y(values[i+1]);
          const direction = values[i+1] === values[i] ? "flat" : after > before ? "down" : "up";
          return <button key={e.id} aria-label={"v" + e.version + " " + e.title + ", " + signed(cents(e.forecast.change))}
            aria-pressed={index === i} onClick={() => choose(i)}>
            <i style={{top:before+"%"}} /><i style={{top:after+"%"}} />
            <motion.b className={direction} style={{top:Math.min(before,after)+"%",height:Math.abs(before-after)+"%"}}
              initial={reduce ? false : {scaleY:0}} animate={{scaleY:1}} transition={{...settle, delay:i*0.03}} />
            <span>v{e.version}</span>
          </button>;
        })}
      </div>
      <div className="bb-readout" aria-live="polite"><span>v{current.version-1} · {cad(values[index])}</span><ArrowRight size={16} />
        <span>v{current.version} · {cad(values[index+1])}</span><strong>{signed(selected)}</strong></div>
    </section>
    <div className="bb-body">
      <ol ref={timeline} aria-label="Recorded events" className="bb-events">
        {[...events].reverse().map((e,i) => <li key={e.id}><button aria-current={current.id===e.id ? "step" : undefined} onClick={() => choose(events.length - 1 - i)}>
          <small>v{e.version} · {e.basis}</small><span>{e.title}</span><b>{signed(cents(e.forecast.change))}</b>
        </button></li>)}
      </ol>
      <motion.section className="bb-info pane" key={current.id} aria-label="Revision diagnosis" initial={reduce ? false : {opacity:0,y:5}} animate={{opacity:1,y:0}} transition={settle}>
        <small>v{current.version} · {current.kind} · {current.basis}</small>
        <h3>{current.title}</h3>
        <time dateTime={current.submittedAt}>{clock(current)} · local time</time>
        <p>{current.explanation}</p>
        <details open><summary>Gravity · {current.path.join(" → ")}</summary>
          {[current.forecast,...current.impacts].map((item,i) =>
            <div className="bb-impact" key={i}>
              <div><b>{item.label}</b><small>{item.basis} · {item.currency}</small></div>
              <div><span>{money(cents(item.before),item.currency)} → {money(cents(item.after),item.currency)}</span>
                <b>{cents(item.change)>0n ? "+" : ""}{money(cents(item.change),item.currency)}</b></div>
              {item.detail && <p>{item.detail}</p>}
            </div>)}
        </details>
        <details><summary>Supporting records</summary>
          <p>Mutation · {current.id}</p><p>Recorded · {current.submittedAt}</p>
          {current.records.map((r,i) => <p key={i}>{r}</p>)}
          {current.impacts.filter(i => i.sourceId).map((item,i) => <p key={i}>{item.label} · {item.sourceId}</p>)}
          <p>{data.calculationVersion} · {data.sources.join(" · ")}</p>
          {entry && <Button onClick={() => chooseEntry(entry)}>View ledger entry</Button>}
        </details>
        <p className="bb-note">Open the current plan</p>
        <div className="bb-controls">
          <Button onClick={() => go("gravity",focus)}>Gravity</Button>
          {(focus==="Income" || focus==="Shifts") && <Button onClick={() => go("paycheques")}>Paycheques</Button>}
          <Button onClick={() => go("goals")}>Goals</Button>
          <Button onClick={() => go("flight-plan")}>Flight Plan</Button>
          <Button onClick={() => go("inbox")}>Sentinel</Button>
          <Button onClick={() => go("multiverse")}>Multiverse</Button>
        </div>
      </motion.section>
    </div>
  </>;
}
