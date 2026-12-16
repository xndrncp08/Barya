"use client";

import { useEffect, useId, useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { motion, useReducedMotion } from "motion/react";
import { ArrowLeft, ArrowRight, Pause, Play, SkipBack, SkipForward } from "lucide-react";
import { api, type ReplayPage } from "@/lib/model";
import { cents, money, dateLabel } from "@/lib/money";
import { updateRecord } from "@/lib/offline";
import { Button, ErrorState, Skeleton } from "../ui/controls";
import { Figure } from "../ui/figure";
import { settle } from "../ui/motion";
import "./replay.css";

type Frame = ReplayPage["frames"][number];
type Channel = keyof Frame["values"];
const channels = {
  cash: "Cash", income: "Income · 30d", spending: "Spending · 30d",
  debt: "Card debt", goals: "Goals · day 90", forecast: "Cash · day 90",
};
const label = (value?: string) => value == null ? "Unavailable" : money(cents(value),"CAD");
const stamp = (f: Frame) => "v"+f.event.version+" · "+f.event.submittedAt.slice(11,19)+" UTC";
type Request = {throughDate?: string; toVersion?: number};
type Props = {owner:string;version:number;pending:boolean;offline:boolean;cached?:ReplayPage};

export function Replay({owner,version,offline,cached,pending}:Props) {
  const [request, seek] = useState<Request>({});
  const today = new Date().toISOString().slice(0,10);
  const query = useQuery({
    // Revisiting a range must refresh the single saved page, even after a quick round trip.
    queryKey:["replay", owner, version, request, today], enabled:!offline, gcTime:0, staleTime:60000,
    queryFn: async ({signal}) => {
      if (!request.toVersion && !request.throughDate && cached?.walletVersion === version &&
          cached.frames.at(-1)?.event.version === version && cached.generatedAt.startsWith(today)) {
        const age = Date.now() - Date.parse(cached.generatedAt);
        if (age >= 0 && age < 60_000) return cached;
      }
      const page = await api<ReplayPage>("replay",{owner,signal,body:request});
      if (page.frames.length && !signal.aborted) await updateRecord(owner,r =>
        r.wallet?.version===page.walletVersion ? {...r,playback:page} : r);
      return page;
    },
  });
  const live = query.data?.walletVersion===version ? query.data : undefined;
  const saved = offline || query.isError || !live;
  const page = live ?? (saved && cached && cached.walletVersion<=version ? cached : undefined);
  const first = page?.frames[0]?.event.version;
  const last = page?.frames.at(-1)?.event.version;
  return <section className="replay" aria-label="Replay">
    <header><h2>Replay</h2>
      <div className="rp-nav">
        <label>Through UTC <input type="date" min="2000-01-01" max={today} disabled={offline}
          value={request.throughDate ?? page?.frames.at(-1)?.date ?? today}
          onChange={e=>{if (e.target.value && e.target.validity.valid) seek({throughDate:e.target.value});}}/></label>
        <Button disabled={offline || !first || first<=1} onClick={()=>first && seek({toVersion:first-1})}><ArrowLeft size={16}/> Older</Button>
        <Button disabled={offline || !last || last>=version} onClick={()=>last && seek({toVersion:Math.min(last+8,version)})}>Newer <ArrowRight size={16}/></Button>
        <Button disabled={offline} onClick={()=>{seek({}); if (!request.toVersion && !request.throughDate) void query.refetch();}}>Latest</Button>
      </div>
    </header>
    {query.isPending && !offline ? <Skeleton lines={9} label="Reconstructing history"/> :
     !page ? <ErrorState retry={()=>void query.refetch()}>Sync this wallet to load Replay.</ErrorState> :
     !page.frames.length ? <p className="notice">No wallet revisions through this date.</p> :
     <>
      <p className="rp-stamp" role="status">{saved?"Saved playback · ":"Updated "}{new Date(page.generatedAt).toLocaleString("en-CA", { dateStyle: "medium", timeStyle: "short" })}
        {pending && " · Pending changes excluded"}{saved && " · Only the saved range is available"}</p>
      <Player key={owner+":"+last} frames={page.frames}/>
    </>}
  </section>;
}

function Player({frames}:{frames:Frame[]}) {
  const end = frames.length-1;
  const [index, setIndex] = useState(end);
  const [playing, play] = useState(false);
  const [speed, rate] = useState(1);
  const [channel, select] = useState<Channel>("cash");
  const reduce = useReducedMotion();
  const current = frames[index];
  const {event,values} = current;
  function jump(i:number) { play(false); setIndex(i); }
  useEffect(()=>{
    if (!playing) return;
    const timer = setTimeout(()=>{
      setIndex(index+1);
      if (index+1===end) play(false);
    },1800/speed);
    const pause = () => { if (document.hidden) play(false); };
    document.addEventListener("visibilitychange",pause);
    return ()=>{clearTimeout(timer);document.removeEventListener("visibilitychange",pause);};
  },[playing,index,end,speed]);
  const log = useRef<HTMLDivElement>(null);
  useEffect(()=>{
    const list=log.current;
    if (!list) return;
    const observer=new ResizeObserver(()=>{
      const active=list.querySelector<HTMLButtonElement>("[aria-pressed=true]");
      if (active) list.scrollTop=active.offsetTop-list.clientHeight/2+active.offsetHeight/2;
    });
    observer.observe(list);
    return ()=>observer.disconnect();
  },[]);
  useEffect(()=>{
    const list=log.current;
    const active=list?.querySelector<HTMLButtonElement>("[aria-pressed=true]");
    if (list && active && list.scrollHeight>list.clientHeight) {
      list.scrollTo({top:active.offsetTop-list.clientHeight/2+active.offsetHeight/2,behavior:reduce?"instant":"smooth"});
    }
  },[index,reduce]);
  const impacts = frames.map(f=>{
    const n=cents(f.event.forecast.change);
    return n<0n ? -n : n;
  });
  const peak=impacts.reduce((best,n,i)=>n>impacts[best]?i:best,0);
  const value = values[channel];
  return <>
    <div className="rp-deck">
      <div className="rp-scope" data-risk={current.indicators.some(m=>m.points[0].state==="critical")}>
        <div className="rp-head"><span>{dateLabel(current.date)}</span><span>{stamp(current)}</span></div>
        <div className="rp-meters">{(Object.keys(channels) as Channel[]).map(key=>
          <button type="button" key={key} aria-pressed={channel===key} onClick={()=>select(key)}>
            {channels[key]}<motion.b key={values[key]} initial={reduce?false:{opacity:.6,y:3}} animate={{opacity:1,y:0}} transition={settle}>{label(values[key])}</motion.b>
          </button>)}</div>
        <div className="rp-reading">
          <span>{channels[channel]} · {channel==="goals"?"reconstructed virtual estimate":channel==="forecast"?"reconstructed estimate":"posted"} · CAD</span>
          {value ? <Figure currency="CAD" value={cents(value)} size="xl"/> : <strong>Unavailable</strong>}
        </div>
        <div className="rp-track">
          <Path frames={frames} index={index} channel={channel}/>
          <input aria-label="Wallet revision" type="range" min={0} max={end} value={index} disabled={!end}
            aria-valuetext={stamp(current)+" · "+event.title+" · "+label(value)} onChange={e=>jump(e.target.valueAsNumber)}/>
          <div>{frames.map(f=><span key={f.event.id} aria-current={current===f?"step":undefined}>v{f.event.version}</span>)}</div>
        </div>
        <div className="rp-controls">
          <button aria-label="Previous revision" disabled={!index} onClick={()=>jump(index-1)}><SkipBack/></button>
          <button aria-label={playing?"Pause":"Play"} disabled={!end} onClick={()=>{if(index===end)setIndex(0);play(!playing);}}>{playing?<Pause/>:<Play/>}</button>
          <button aria-label="Next revision" disabled={index===end} onClick={()=>jump(index+1)}><SkipForward/></button>
          <select aria-label="Playback speed" value={speed} onChange={e=>rate(Number(e.target.value))}>
            {[0.5,1,2,4].map(n=><option key={n} value={n}>{n}×</option>)}
          </select>
        </div>
      </div>
      <div className="rp-log" ref={log}>
        <h3>Day 90 impact {impacts[peak]>0n && <Button onClick={()=>jump(peak)}>Largest · v{frames[peak].event.version}</Button>}</h3>
        {frames.map((f,i)=>{
          const change=cents(f.event.forecast.change);
          return <button key={f.event.id} aria-pressed={i===index} onClick={()=>jump(i)}>
            <small>v{f.event.version}</small><span>{f.event.title}</span>
            <b data-sign={change>0n?"up":change<0n?"down":"flat"}>{change>0n?"+":""}{money(change,"CAD")}</b>
          </button>;
        })}
      </div>
    </div>
    <div onClickCapture={()=>play(false)} className="rp-evidence">
      <article aria-label="Black Box explanation">
        <small>Black Box · {event.basis} · v{event.version}</small>
        <h3>{event.title}</h3>
        <p>{event.explanation}</p>
        <details><summary>Before and after</summary>
          {[event.forecast,...event.impacts].map((item,i)=><p key={i}><b>{item.label}</b> · {item.basis} · {item.currency} {item.before} → {item.after}<br/>{item.detail}</p>)}
          {event.records.map((r,i)=><p key={i}>{r}</p>)}
        </details>
      </article>
      <article>
        <small>30-day check · {dateLabel(current.targetDate)}</small>
        <h3>Reconstructed estimate · {label(current.expected)}</h3>
        <p>{current.actual && current.expected
          ? "Recorded "+label(current.actual)+" · Difference "+money(cents(current.actual)-cents(current.expected),"CAD")
          : "Outcome unavailable. Requires a closed day and a later cash posting by that cutoff."}</p>
        <small>This estimate uses current rules on records known then. Only CAD cash recorded by the end of that UTC day counts. Missing imports can affect the result.</small>
      </article>
      <details><summary>Gravity · dependencies</summary>
        {current.nodes.map(n=><p key={n.id}><b>{n.id} · {n.id==="Shifts"?n.value:label(n.value)}</b>{n.inputs.length>0 && " ← "+n.inputs.join(", ")}<br/>{n.detail}</p>)}
      </details>
      <details><summary>Pulse · indicators</summary>
        {current.indicators.map(m=>{
          const r=m.points[0];
          return <p key={m.id}><b>{m.name} · {r.state==="insufficient"?"Insufficient data":r.state}</b>{r.value && " · "+r.value+" "+m.unit}<br/>{r.note} {m.threshold}</p>;
        })}
      </details>
      <details><summary>Flight Plan · milestones</summary>
        {current.milestones.map(m=><p key={m.id}><b>{m.date} · {m.title}</b> · {m.basis}<br/>{m.action} {m.dependency}</p>)}
      </details>
      <details><summary>How Replay works</summary>
        <p>Each step is one revision at its UTC submission date. Income and spending total the preceding 30 days including that date. Missing entries can understate totals.</p>
        <p>Estimates use current engines on records known then. Black Box holds the date fixed to isolate each change. Original forecasts and past Sentinel alerts are unavailable.</p>
        {current.sources.map(s=><p key={s}>{s}</p>)}
      </details>
    </div>
  </>;
}

function Path({frames,index,channel}:{frames:Frame[];index:number;channel:Channel}) {
  const id=useId();
  const reduce=useReducedMotion();
  const values=frames.map(f=>f.values[channel]).map(v=>v?cents(v):undefined);
  const known=values.filter(v=>v!==undefined);
  const low=known.reduce((a,b)=>a<b?a:b,known[0]);
  const high=known.reduce((a,b)=>a>b?a:b,known[0]);
  const x=(i:number)=>values.length===1?300:9+582*i/(values.length-1);
  const y=(n:bigint)=>high===low?83:154-Number((n-low)*14000n/(high-low))/100;
  return <svg viewBox="0 0 600 168" preserveAspectRatio="none" aria-hidden="true">
    <defs><linearGradient id={id} gradientUnits="userSpaceOnUse" x1="0" x2="0" y1="0" y2="168">
      <stop stopColor="currentColor" stopOpacity=".52"/><stop offset="1" stopColor="currentColor" stopOpacity="0"/>
    </linearGradient></defs>
    {values.map((n,i)=>{
      if(n===undefined)return null;
      const prev=values[i-1];
      const path=prev===undefined?"":`M${x(i-1)} ${y(prev)} L${x(i)} ${y(n)}`;
      return <g key={i} opacity={i>index ? .4 : 1}>
        {path && <><path d={path+" V168 H"+x(i-1)+" Z"} fill={"url(#"+id+")"}/>
          <path d={path} stroke="currentColor" strokeWidth="2.5" vectorEffect="non-scaling-stroke"/></>}
        <circle cx={x(i)} cy={y(n)} r={i===index?6:3} fill={i===index?"white":"currentColor"}/>
      </g>;
    })}
    <motion.line x1="0" x2="0" y1="0" y2="168" initial={false} animate={{x:x(index)}} transition={reduce?{duration:0}:settle} stroke="white" strokeDasharray="3 4"/>
  </svg>;
}
