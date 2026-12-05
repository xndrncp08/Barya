import Link from "next/link";
import { connection } from "next/server";
import { ArrowRight } from "lucide-react";
import { Figure, InstrumentLabel, Readout } from "./ui/figure";
import { OrbitMark, Wordmark } from "./ui/orbit";
import { LandingDemo } from "./landing-demo";

// A synthetic biweekly period: shifts by day (start and end hours), with today after day 9.
const shifts: [number, number, number][] = [[1, 9, 17], [3, 13, 21], [5, 9, 15.5], [6, 9, 17], [8, 13, 21], [10, 9, 17], [12, 9, 15.5], [13, 9, 17]];
const periodDays = 14;
const payDay = 19;
const worked = 9;

function PeriodSketch() {
  const unit = 640 / (payDay + 1);
  return <svg className="period-sketch" viewBox="0 0 640 92" role="img" aria-label="Sample pay period: eight shifts, five worked and three scheduled, paid six days after the period ends.">
    <rect className="period-span" x={0} y={18} width={periodDays * unit} height={36} />
    {Array.from({ length: payDay + 1 }, (_, i) => <path key={i} className={i >= periodDays ? "day-rule after" : "day-rule"} d={`M${i * unit},18V54`} />)}
    {shifts.map(([day, from, to]) => <rect key={day} className={day < worked ? "seg worked" : "seg scheduled"} x={(day + from / 24) * unit} y={24} width={(to - from) / 24 * unit} height={24} rx={1} />)}
    <path className="period-end" d={`M${periodDays * unit},10V62`} />
    <g className="pay-marker"><path d={`M${(payDay + .5) * unit},8V62`} /><path className="pay-diamond" d={`M${(payDay + .5) * unit},30l6,6l-6,6l-6,-6z`} /></g>
    <path className="now-rule" d={`M${(worked + .4) * unit},12V60`} />
    {[0, 4, 8, 12, payDay].map((day) => <text key={day} className={day === payDay ? "axis pay" : "axis"} x={(day + .5) * unit} y={82} textAnchor="middle">{day === payDay ? "Pay" : `Day ${day + 1}`}</text>)}
  </svg>;
}

const capabilities = [
  { id: "work", title: "Work, linked to the forecast", body: "Add your job and shifts once. Barya estimates each paycheque with published CRA payroll rules, then carries the net pay into your cash forecast, so a cancelled shift moves your projected balance the moment it is removed." },
  { id: "explained", title: "Every change, explained", body: "When the forecast moves, Barya shows why: the earlier projection, each event whose amount changed, and the ledger revision that caused it." },
  { id: "time", title: "Timelines you can scrub", body: "One trajectory joins posted history to the projection. Step through it day by day, compare an old forecast with what actually happened, and open the records behind any day." },
  { id: "devices", title: "Web and native iOS", body: "A keyboard-first web workspace that keeps working offline and syncs when it reconnects, and a native iPhone app. Both read the same ledger and the same server calculations." },
  { id: "private", title: "Private by design", body: "Pay statements are read on your device; only their text is sent to Barya’s own server. The ledger is append-only, corrections are reversals, and financial data is not sent to outside AI services by default." },
] as const;

export default async function Landing() {
  await connection();
  return <main className="landing">
    <header className="landing-nav">
      <Link href="/" className="landing-brand" aria-label="Barya home"><OrbitMark size={28} /><Wordmark height={18} /></Link>
      <nav aria-label="Site"><a href="#capabilities" className="text-button">How it works</a><Link className="button button-outline" href="/workspace">Sign in</Link></nav>
    </header>

    <section className="landing-hero" aria-labelledby="hero-heading">
      <div className="hero-copy">
        <InstrumentLabel as="p">A personal financial operating system</InstrumentLabel>
        <h1 id="hero-heading">Money meets time.</h1>
        <p className="hero-lede">Barya connects the hours you work to the cash you will have. It projects your accounts forward, tells you what you can spend before payday, and explains every change to the forecast.</p>
        <div className="hero-actions">
          <Link className="button button-primary button-large" href="/workspace">Open Barya <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></Link>
          <a className="text-button" href="#capabilities">See what it does</a>
        </div>
      </div>
      <LandingDemo />
    </section>

    <section id="capabilities" className="capabilities" aria-label="Capabilities">
      {capabilities.map((item, index) => <article key={item.id} className="capability" aria-labelledby={`cap-${item.id}`}>
        <div className="capability-copy">
          <span className="unit">{String(index + 1).padStart(2, "0")}</span>
          <h2 id={`cap-${item.id}`}>{item.title}</h2>
          <p>{item.body}</p>
        </div>
        <div className="capability-figure">
          {item.id === "work" && <>
            <PeriodSketch />
            <Readout className="pay-readout" items={[
              { key: "h", label: "Hours", value: <span className="fig fig-m">60 h 30 min</span>, note: "8 shifts" },
              { key: "g", label: "Gross", value: <Figure value={130_075n} currency="CAD" size="m" /> },
              { key: "d", label: "Deductions", value: <Figure value={-21_142n} currency="CAD" size="m" />, note: "CPP, EI, tax" },
              { key: "n", label: "Net pay", value: <Figure value={108_933n} currency="CAD" size="m" tone="positive" />, note: "Estimate" },
            ]} />
          </>}
          {item.id === "explained" && <ol className="waterfall" aria-label="Sample explanation">
            <li className="wf-total"><span className="wf-label">Reviewed forecast<small className="mono">v41</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "0%", width: "92%" }} /></span><Figure value={241_850n} currency="CAD" /></li>
            <li className="wf-down"><span className="wf-label">Paycheque, Dec 11<small className="mono">Shift on Dec 6 removed</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "86%", width: "6%" }} /></span><Figure value={-16_125n} currency="CAD" signed tone="negative" /></li>
            <li className="wf-up"><span className="wf-label">Phone plan<small className="mono">Bill lowered</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "86%", width: "1.4%" }} /></span><Figure value={1_200n} currency="CAD" signed tone="positive" /></li>
            <li className="wf-total"><span className="wf-label">Current forecast<small className="mono">v43</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "0%", width: "87.4%" }} /></span><Figure value={226_925n} currency="CAD" /></li>
          </ol>}
          {item.id === "time" && <ol className="timeline-list" aria-label="Sample events">
            {([["Dec 11", "Paycheque", "estimated", "pay", 108_933n], ["Dec 15", "Rent", "planned", "bill", -124_000n], ["Dec 22", "Phone plan", "planned", "bill", -4_700n]] as const).map(([date, label, basis, mark, amount]) =>
              <li key={label}><div className="tl-row"><span className="tl-date">{date}</span><span className={`tl-mark mark-${mark} basis-${basis}`} aria-hidden="true" /><span className="tl-body"><strong>{label}</strong><small><span className={`basis basis-${basis}`}>{basis === "estimated" ? "Estimate" : "Planned"}</span></small></span><Figure value={amount} currency="CAD" signed tone={amount > 0n ? "positive" : undefined} /></div></li>)}
          </ol>}
          {item.id === "devices" && <dl className="spec-list">
            <div><dt>Web</dt><dd>Keyboard navigation, a ⌘K command palette, and an offline queue with conflict review</dd></div>
            <div><dt>iOS</dt><dd>A native SwiftUI app on the same ledger and calculations</dd></div>
            <div><dt>Sync</dt><dd>Every change carries a revision, so nothing is counted twice</dd></div>
          </dl>}
          {item.id === "private" && <dl className="spec-list">
            <div><dt>Statements</dt><dd>Read on the device; only the extracted text is sent</dd></div>
            <div><dt>Ledger</dt><dd>Append-only, exact to the cent, corrected by reversal</dd></div>
            <div><dt>Calculations</dt><dd>Balances, pay and forecasts come from deterministic rules</dd></div>
          </dl>}
        </div>
      </article>)}
    </section>

    <footer className="landing-foot">
      <span className="landing-brand"><OrbitMark size={22} /><Wordmark height={14} /></span>
      <span className="inst">Money meets time.</span>
      <Link className="text-button" href="/workspace">Open Barya <ArrowRight size={14} strokeWidth={1.5} aria-hidden="true" /></Link>
    </footer>
  </main>;
}
