import Link from "next/link";
import { connection } from "next/server";
import { ArrowRight } from "lucide-react";
import { Figure, InstrumentLabel } from "./ui/figure";
import { OrbitMark, OrbitTrace, Wordmark } from "./ui/orbit";
import { HeroInstrument, HeroTrajectory, ShiftDemo } from "./landing-demo";
import { AuthForward } from "./auth-forward";

const sheet = [
  { title: "Exact", lines: ["Money is counted in whole cents, never floating point.", "The ledger is append-only; a correction is a reversal you can see.", "Every forecast names the ledger version it was calculated from."] },
  { title: "Private", lines: ["Pay statements are read on your device; only their text is sent.", "Balances, pay and forecasts come from deterministic rules.", "Financial data is not sent to outside AI services by default."] },
  { title: "Everywhere", lines: ["A keyboard-first web workspace with a ⌘K command palette.", "Changes made offline queue on the device and sync later.", "A native iPhone app reads the same ledger and calculations."] },
];

export default async function Landing() {
  await connection();
  return <main className="landing">
    <AuthForward />
    <div className="ambient" aria-hidden="true"><span className="glow-a" /><span className="glow-b" /><span className="glow-c" /></div>
    <header className="landing-nav">
      <Link href="/" className="landing-brand" aria-label="Barya home"><OrbitMark size={28} /><Wordmark height={18} /></Link>
      <nav aria-label="Site"><a href="#demonstration" className="text-button">How it works</a><Link className="button button-outline" href="/workspace">Sign in</Link></nav>
    </header>

    <section className="landing-hero" aria-labelledby="hero-heading">
      <OrbitTrace className="hero-orbit landing-orbit" />
      <div className="hero-top">
        <div className="hero-copy">
          <InstrumentLabel as="p">A personal financial operating system</InstrumentLabel>
          <h1 id="hero-heading">Money meets time.</h1>
          <p className="hero-lede">Barya connects the hours you work to the cash you will have. It projects your accounts forward, tells you what you can spend before payday, and explains every change.</p>
          <div className="hero-actions">
            <Link className="button button-primary button-large" href="/workspace">Open Barya <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></Link>
            <a className="text-button" href="#demonstration">Watch a shift reach the forecast</a>
          </div>
        </div>
        <HeroInstrument />
      </div>
      <HeroTrajectory />
    </section>

    <section id="demonstration" className="demonstration" aria-labelledby="demo-heading">
      <header className="section-head">
        <h2 id="demo-heading">One shift, all the way to the forecast.</h2>
        <p>Work is part of the plan. Remove a shift and the paycheque it belonged to is re-estimated, and the projection moves with it, in the same moment.</p>
      </header>
      <ShiftDemo />
    </section>

    <section className="explained" aria-labelledby="explained-heading">
      <div className="explained-copy">
        <h2 id="explained-heading">Every change, explained.</h2>
        <p>When the forecast moves, Barya shows the earlier projection, each event whose amount changed, and the record that caused it.</p>
      </div>
      <ol className="waterfall wide-waterfall" aria-label="Sample explanation">
        <li className="wf-total"><span className="wf-label">Reviewed forecast<small className="mono">Mon Dec 1</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "0%", width: "92%" }} /></span><Figure value={241_850n} currency="CAD" /></li>
        <li className="wf-down"><span className="wf-label">Paycheque, Fri Dec 11<small className="mono">Saturday shift removed</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "86%", width: "6%" }} /></span><Figure value={-16_125n} currency="CAD" signed tone="negative" /></li>
        <li className="wf-up"><span className="wf-label">Phone plan<small className="mono">Bill lowered</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "86%", width: "1.4%" }} /></span><Figure value={1_200n} currency="CAD" signed tone="positive" /></li>
        <li className="wf-total"><span className="wf-label">Current forecast<small className="mono">Today</small></span><span className="wf-track" aria-hidden="true"><span className="wf-bar" style={{ left: "0%", width: "87.4%" }} /></span><Figure value={226_925n} currency="CAD" /></li>
      </ol>
    </section>

    <section className="spec-sheet" aria-labelledby="sheet-heading">
      <h2 id="sheet-heading" className="inst">Built like an instrument</h2>
      <div className="sheet-columns">{sheet.map((column) => <section key={column.title} aria-labelledby={`sheet-${column.title}`}>
        <h3 id={`sheet-${column.title}`}>{column.title}</h3>
        <ul>{column.lines.map((line) => <li key={line}>{line}</li>)}</ul>
      </section>)}</div>
    </section>

    <section className="closing" aria-labelledby="closing-heading">
      <OrbitMark size={72} />
      <h2 id="closing-heading">See your next payday before it arrives.</h2>
      <Link className="button button-primary button-large" href="/workspace">Open Barya <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></Link>
      <p className="inst">Accounts are created by the administrator.</p>
    </section>

    <footer className="landing-foot">
      <span className="landing-brand"><OrbitMark size={22} /><Wordmark height={14} /></span>
      <span className="inst">Money meets time.</span>
    </footer>
  </main>;
}
