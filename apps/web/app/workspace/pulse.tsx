"use client";

import { useId, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { motion, useReducedMotion } from "motion/react";
import { Activity, ArrowUpRight, Banknote, CircleDollarSign, CreditCard, Gauge, Radar, Receipt, Target, Wallet } from "lucide-react";
import { api, type PulseReport } from "@/lib/model";
import { updateRecord } from "@/lib/offline";
import { cents, dayKey, money } from "@/lib/money";
import { Button, ErrorState, Skeleton } from "../ui/controls";
import { Figure } from "../ui/figure";
import { settle } from "../ui/motion";
import "./pulse.css";

type Metric = PulseReport["indicators"][number];
type Sample = Metric["points"][number];
type Props = {
  owner: string; version: number; pending: boolean; offline: boolean; cached?: PulseReport;
  go: (destination: "gravity" | "black-box" | "flight-plan" | "inbox", metric: Metric, version: number) => void;
};
const icons = {liquidity: Wallet, runway: Gauge, spending: CircleDollarSign, stability: Banknote, savings: Target, debt: CreditCard, bills: Receipt};
const states = {healthy:"Healthy", caution:"Caution", critical:"Critical", insufficient:"Insufficient data"};
const exact = (m: Metric, p?: Sample) => p?.value === undefined ? undefined : m.unit === "days" ? BigInt(p.value) : cents(p.value);
const show = (m: Metric, n?: bigint) => n === undefined ? "—" : m.unit === "days" ? n + " days" : money(n,"CAD");
const latest = (m: Metric) => m.points.at(-1)!;

export function Pulse({owner, version, pending, offline, cached, go}: Props) {
  const today = dayKey();
  const query = useQuery({
    queryKey:["pulse",owner,version,today], enabled:!offline, staleTime:60000,
    queryFn: async ({signal}) => {
      const report = await api<PulseReport>("pulse",{owner,signal,body:{anchorDate:today}});
      await updateRecord(owner,r => r.wallet?.version === report.walletVersion ? {...r,pulse:report} : r);
      return report;
    },
  });
  const data = query.data?.walletVersion === version ? query.data : cached?.walletVersion === version ? cached : undefined;
  if (!data) return offline || query.isError || query.data
    ? <ErrorState retry={() => void query.refetch()}>Reconnect and sync this wallet to load Pulse.</ErrorState>
    : <Skeleton label="Reading Pulse" lines={9}/>;
  const saved = query.data?.walletVersion !== version || query.isError || offline || data.anchorDate !== today;
  return <div className="pulse">
    <header><h2>Pulse</h2><div role="status">
      <Activity size={16}/>{saved ? "Saved reading · " : "Updated "}{new Date(data.generatedAt).toLocaleString("en-CA", { dateStyle: "medium", timeStyle: "short" })}
    </div></header>
    {(saved || pending) && <p className="notice">As of {data.anchorDate}. Pending changes appear after sync.</p>}
    <Console report={data} go={go} />
    <details className="assumptions"><summary>Data and assumptions</summary>
      <p>Each point uses the same date, {data.anchorDate}, across recent wallet revisions. The time between revisions varies. Review thresholds are rules for recorded CAD data. Unrecorded activity can change the picture.</p>
      <p>{data.calculationVersion}</p><ul>{data.sources.map(s => <li key={s}>{s}</li>)}</ul>
    </details>
  </div>;
}

function Console({report,go}: {report: PulseReport; go: Props["go"]}) {
  const [id, select] = useState("liquidity");
  const [cursor, scrub] = useState<number>();
  const reduce = useReducedMotion();
  const metric = report.indicators.find(m => m.id === id)!;
  const points = metric.points;
  const index = cursor === undefined ? points.length - 1 : points.findIndex(p => p.version === cursor);
  const i = index < 0 ? points.length - 1 : index;
  const point = points[i];
  const amount = exact(metric,point);
  const lastChange = points.findLast((p,j) => j>0 && (p.value!==points[j-1].value || p.state!==points[j-1].state));
  const prior = exact(metric,points[i-1]);
  const change = amount !== undefined && prior !== undefined ? amount - prior : undefined;
  return <div className="pulse-layout">
    <div className="pulse-strip" role="group" aria-label="Indicators">
      {report.indicators.map(m => {
        const Icon = icons[m.id];
        const last = latest(m);
        return <button key={m.id} type="button" aria-pressed={id===m.id} data-state={last.state}
          onClick={() => { select(m.id); scrub(undefined); }}>
          <span><Icon size={16}/>{m.name}</span>
          <b>{show(m,exact(m,last))}</b>
          <small>{states[last.state]}</small>
          <Trace metric={m}/>
        </button>;
      })}
    </div>
    <section className="pane pulse-scope" aria-label="Pulse detail">
      <div className="pulse-glass" data-state={point.state}>
        <div className="pulse-status"><Radar size={18}/>{metric.name}<small>{states[point.state]}</small></div>
        <div className="pulse-current" aria-live="polite">
          {amount !== undefined && metric.unit==="CAD" ? <Figure value={amount} currency="CAD" size="xl"/> : <b>{show(metric,amount)}</b>}
          <span>v{point.version} · {metric.basis}{change !== undefined && (change===0n ? " · Unchanged" : " · "+(change>0n?"+":"")+show(metric,change)+" vs v"+points[i-1].version)}</span>
        </div>
        <div className="pulse-chart">
          <Trace metric={metric} index={i} key={id}/>
          <input type="range" min={0} max={points.length-1} value={i} disabled={points.length===1}
            aria-label={metric.name+" by revision"} aria-valuetext={"v"+point.version+" · "+show(metric,amount)+" · "+states[point.state]}
            onChange={e=>scrub(points[e.target.valueAsNumber].version)}/>
          <div>{points.map(p => <span key={p.version} aria-current={point===p?"step":undefined}>v{p.version}</span>)}</div>
        </div>
      </div>
      <motion.div key={id} className="pulse-report" initial={reduce?false:{opacity:0,y:6}} animate={{opacity:1,y:0}} transition={settle}>
        {lastChange && point!==lastChange && <Button onClick={()=>scrub(lastChange.version)}>Last change · v{lastChange.version}</Button>}
        <h3>{point.note}</h3>
        <p>{metric.formula}</p>
        <p className="pulse-limit">{metric.threshold}</p>
        <div className="pulse-actions">
          {point.version>0 && <Button onClick={()=>go("black-box",metric,point.version)}>Explain v{point.version} <ArrowUpRight size={15}/></Button>}
          <Button onClick={()=>go("gravity",metric,point.version)}>Gravity · {metric.gravityNode}</Button>
        </div>
        <h4>Current plan · v{report.walletVersion}</h4>
        {metric.alert && <p>{metric.alert}</p>}
        {metric.recommendation && <p>{metric.recommendation}</p>}
        <div className="pulse-actions">
          <Button onClick={()=>go("inbox",metric,point.version)}>Sentinel</Button>
          <Button onClick={()=>go("flight-plan",metric,point.version)}>Flight Plan</Button>
        </div>
      </motion.div>
    </section>
  </div>;
}

function Trace({metric,index}: {metric:Metric;index?:number}) {
  const gradient = useId();
  const reduce = useReducedMotion();
  const values = metric.points.map(p=>exact(metric,p));
  const known = values.filter(n => n !== undefined);
  const large = index !== undefined;
  const w = large?600:96, h = large?170:42;
  if (!known.length) return <span className="pulse-no-data" aria-hidden="true">{large?"Waiting for enough history":"···"}</span>;
  const min = known.reduce((a,b)=>a<b?a:b), max = known.reduce((a,b)=>a>b?a:b);
  // Convert only bounded drawing coordinates. Gaps stay disconnected.
  const x = (i:number) => values.length===1 ? w/2 : 8 + (w-16)*i/(values.length-1);
  const y = (n: bigint) => min===max?h/2:8+(h-16)*Number((max-n)*10000n/(max-min))/10000;
  return <svg aria-hidden="true" viewBox={"0 0 "+w+" "+h} preserveAspectRatio="none">
    <defs><linearGradient id={gradient} gradientUnits="userSpaceOnUse" x1="0" x2="0" y1="0" y2={h}>
      <stop stopColor="currentColor" stopOpacity=".35"/><stop offset="1" stopColor="currentColor" stopOpacity="0"/>
    </linearGradient></defs>
    {large && <motion.line x1={0} x2={0} y1="0" y2={h} stroke="currentColor" strokeDasharray="3 4" initial={false} animate={{x:x(index)}} transition={reduce?{duration:0}:settle}/>}
    {values.map((value,i)=>{
      if (value===undefined) return null;
      const prev=values[i-1];
      const segment=prev===undefined?"":"M"+x(i-1)+" "+y(prev)+" L"+x(i)+" "+y(value);
      return <g key={i}>
        {segment && <><path d={segment+" V"+h+" H"+x(i-1)+" Z"} fill={"url(#"+gradient+")"}/>
          <motion.path d={segment} stroke="currentColor" strokeWidth="2.5" vectorEffect="non-scaling-stroke"
            initial={reduce||!large?false:{pathLength:0}} animate={{pathLength:1}} transition={{duration:0.2,delay:i*0.035}}/></>}
        <circle cx={x(i)} cy={y(value)} r={index===i?6:large?3.5:2} fill={index===i?"white":"currentColor"} />
      </g>;
    })}
  </svg>;
}
