"use client";

import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { motion, useReducedMotion } from "motion/react";
import { ArrowUpRight, Banknote, CalendarClock, CircleAlert, CreditCard, Orbit, Radar, Receipt, Route, Target, WalletCards } from "lucide-react";
import { api, type Draft, type FlightPlan as Plan, type Wallet } from "@/lib/model";
import { updateRecord } from "@/lib/offline";
import { cents, dayKey, dateLabel, money } from "@/lib/money";
import { ChartFrame, type ChartMarker } from "../ui/chart";
import { Button, ErrorState, SegmentedControl, Skeleton } from "../ui/controls";
import { Figure, UnitTag } from "../ui/figure";
import { lively } from "../ui/motion";
import { Dialog } from "./forms";
import "./flight-plan.css";

type Step = Plan["milestones"][number];
const topics = {
  paycheck: ["Payroll", Banknote, "paycheques", "Paycheques"],
  obligation: ["Bill", Receipt, "future", "Forecast"],
  scheduled: ["Scheduled", WalletCards, "wallet", "Ledger"],
  debt: ["Credit", CreditCard, "wallet", "Accounts"],
  shortfall: ["Shortfall", CircleAlert, "decisions", "Decision Lab"],
  goal: ["Savings", Target, "goals", "Goals"],
  opportunity: ["Opportunity", Orbit, "multiverse", "Multiverse"],
  sentinel: ["Sentinel", Radar, "inbox", "Inbox"],
} as const;
const tools = { gravity: "Gravity", multiverse: "Multiverse", decisions: "Decision Lab", goals: "Goals" } as const;
type Props = {
  owner: string; wallet: Wallet; pending: boolean; offline: boolean; cached?: Plan;
  submit: (draft: Draft, version: number) => Promise<void>;
  initial?: string;
  go: (destination: typeof topics[Step["kind"]][2] | keyof typeof tools, id: string) => void;
};

export function FlightPlan(props: Props) {
  const { wallet, owner, offline, cached } = props;
  const today = dayKey();
  const query = useQuery({
    queryKey: ["flight-plan", owner, wallet.version, today],
    staleTime: 60_000,
    enabled: !offline,
    queryFn: async ({ signal }) => {
      const plan = await api<Plan>("flight-plan", { owner, signal, body: { anchorDate: today } });
      await updateRecord(owner, record => record.wallet?.version === plan.walletVersion ? { ...record, flightPlan: plan } : record);
      return plan;
    },
  });
  const plan = query.data?.walletVersion === wallet.version ? query.data : cached?.walletVersion === wallet.version ? cached : undefined;
  if (!plan) {
    if (offline || query.isError || query.data) return <ErrorState retry={() => void query.refetch()}>Reconnect and sync this wallet to load its 90-day Flight Plan.</ErrorState>;
    return <Skeleton lines={8} label="Building Flight Plan" />;
  }
  return <div className="flight-plan">
    {(offline || query.isError || props.pending || today !== plan.anchorDate) && <p className="notice" role="status">
      Saved plan from {dateLabel(plan.anchorDate)} · v{plan.walletVersion}. Pending changes appear after sync.</p>}
    <Roadmap {...props} plan={plan} key={plan.walletVersion + plan.anchorDate} />
  </div>;
}

function Roadmap({ plan, wallet, submit, go, pending, initial }: Props & { plan: Plan }) {
  const reduce = useReducedMotion();
  const [filter, setFilter] = useState("All");
  const [focus, setFocus] = useState(initial ?? "");
  const [review, setReview] = useState(false);
  const [error, setError] = useState("");
  const detail = useRef<HTMLElement>(null);
  const steps = plan.milestones;
  const risks = steps.filter(s => s.attention);
  const visible = filter === "Attention" ? risks : filter === "Goals" ? steps.filter(s => s.kind === "goal") : steps;
  const step = visible.find(s => s.id === focus) ?? visible.find(s => s.kind === "shortfall") ?? visible[0];
  const [category, Icon, destination, label] = topics[step.kind];
  const goal = wallet.plans.goals?.find(g => g.id === step.goalId);
  const canChange = goal && step.proposedDeadline && !pending && plan.anchorDate === dayKey();
  const alternatives = (Object.keys(tools) as (keyof typeof tools)[]).filter(k => k !== destination);
  return <>
    <header className="fp-head">
      <div><h2>Flight Plan</h2><p title={`Ledger version ${plan.walletVersion}`}>{dateLabel(plan.anchorDate, true)} – {dateLabel(plan.points.at(-1)!.date)} · CAD</p></div>
      <SegmentedControl label="Milestones" value={filter} onChange={value => {setFocus(""); setFilter(value);}}
        options={[{value:"All", label:"All " + steps.length}, ...(risks.length ? [{value:"Attention", label:"Attention " + risks.length}] : []),
          ...(steps.some(s => s.kind === "goal") ? [{value:"Goals", label:"Goals"}] : [])]} />
    </header>
    <div className="fp-body">
      <section ref={detail} className="fp-detail pane" aria-label="Selected milestone" tabIndex={-1}>
        <FlightChart key={"cash:" + step.id} plan={plan} step={step} />
        <motion.div className="fp-action" key={step.id} initial={reduce ? false : {opacity:0,y:6}} animate={{opacity:1,y:0}} transition={lively}>
          <div className="fp-basis"><Icon size={18} /> {category} · {dateLabel(step.date)} <UnitTag tone={step.basis}>{step.basis}</UnitTag></div>
          <h3 aria-live="polite">{step.title}</h3>
          {step.amount && <p className="fp-impact">{step.metric} <b>{money(cents(step.amount),"CAD")}</b></p>}
          <p>{step.action}</p><p className="fp-why">{step.dependency}</p>
          <div className="fp-links">
            {canChange && <Button icon={CalendarClock} variant="primary" onClick={() => { setError(""); setReview(true); }}>Review deadline</Button>}
            <Button onClick={() => go(destination, step.id)}>{label}<ArrowUpRight size={15} /></Button>
            {alternatives.map(k => <Button variant="ghost" key={k} onClick={() => go(k, step.id)}>{tools[k]}</Button>)}
          </div>
        </motion.div>
      </section>
      <ol className="fp-route" aria-label="Milestone timeline">{visible.map(s => {
        const [name, Glyph] = topics[s.kind];
        return <li key={s.id}><button type="button" aria-current={step === s ? "step" : undefined} data-alert={s.attention}
          onClick={() => {
            setFocus(s.id);
            if (matchMedia("(max-width: 860px)").matches) {
              detail.current?.focus({preventScroll:true});
              detail.current?.scrollIntoView({behavior:reduce ? "instant" : "smooth", block:"start"});
            }
          }}>
          <time dateTime={s.date}>{dateLabel(s.date,true)}</time><span className="fp-beacon"><Glyph size={17} /></span>
          <span><small>{name}{s.attention && " · Review"}</small><b>{s.title}</b>
            {s.amount && <span>{money(cents(s.amount),"CAD")} · {s.metric}</span>}</span>
        </button></li>;
      })}</ol>
    </div>
    <details className="assumptions"><summary>Calculation and sources</summary><p>{plan.calculationVersion}</p>
      <ul>{plan.sources.map(source => <li key={source}>{source}</li>)}</ul></details>
    {review && canChange && <Dialog title="Change goal deadline?" close={() => setReview(false)}>
      <p>Move {goal.name} from {dateLabel(goal.deadline)} to {dateLabel(step.proposedDeadline!)}?</p>
      <p>This is the estimated completion date. Changing it can reorder goals of equal priority. Your plan will recalculate after sync. No money moves.</p>
      {error && <p role="alert">{error}</p>}
      <div className="fp-links"><Button onClick={() => setReview(false)}>Cancel</Button>
        <Button variant="primary" onClick={async () => {
          try { await submit({kind:"goal",goal:{...goal,deadline:step.proposedDeadline!}},plan.walletVersion); setReview(false); }
          catch (e) { setError(e instanceof Error ? e.message : "Could not save this change."); }
        }}>Confirm deadline</Button></div>
    </Dialog>}
  </>;
}

function FlightChart({ plan, step }: {plan: Plan; step: Step}) {
  const dates = plan.points.map(p => p.date);
  const [index, setIndex] = useState(() => dates.indexOf(step.date));
  const values = plan.points.map(p => cents(p.balance));
  const markers: ChartMarker[] = plan.milestones.filter(s => s.kind === "paycheck" || s.kind === "obligation")
    .map(s => ({ index: dates.indexOf(s.date), basis: s.basis, mark: s.kind === "paycheck" ? "pay" : "bill" }));
  return <div className="fp-flight">
    <div className="fp-status"><Route size={18} />{index ? "Estimated cash" : "Opening cash"} · {dateLabel(dates[index])}</div>
    <Figure value={values[index]} currency="CAD" size="xl" />
    <ChartFrame label="Flight Plan cash" currency="CAD" dates={dates} index={index} onIndex={setIndex}
      markers={markers} height={188} compactHeight={155} series={[{id:"cash",label:"Cash",values,line:"dashed"}]}
      valueText={i => dateLabel(dates[i]) + " · " + money(values[i],"CAD")} />
  </div>;
}
