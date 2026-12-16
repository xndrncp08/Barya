import Link from "next/link";
import { connection } from "next/server";
import { ArrowRight } from "lucide-react";
import { dateLabel } from "@/lib/money";
import { Figure } from "./ui/figure";
import { OrbitMark, OrbitTrace, Wordmark } from "./ui/orbit";
import { HeroTrajectory, ShiftDemo } from "./landing-demo";
import { ChapterIndex, DecisionDemo, HeroField, IgnitionMap } from "./landing-story";
import { balances, beforePayday, dates, lowestAhead, nextBill, nextPay, payday, today } from "./landing-sample";
import { AuthForward } from "./auth-forward";
import "./landing.css";

const chapters = [
  { id: "top", label: "Barya" },
  { id: "work", label: "Work" },
  { id: "today", label: "Today" },
  { id: "future", label: "Future" },
  { id: "decisions", label: "Decisions" },
  { id: "ignition", label: "Ignition" },
  { id: "begin", label: "Begin" },
];

/** The next 60 days of the sample forecast, drawn as the iPhone's Home draws it. */
function Spark() {
  const values = balances.slice(today, today + 61).map(Number);
  const low = Math.min(...values), high = Math.max(...values);
  const points = values.map((value, i) => `${(i / 60 * 300).toFixed(1)},${(84 - (value - low) / (high - low) * 76).toFixed(1)}`);
  return <svg className="st-spark" viewBox="0 0 300 84" preserveAspectRatio="none" aria-hidden="true">
    <path className="st-spark-area" d={`M0,84L${points.join("L")}L300,84Z`} />
    <path className="st-spark-line" d={`M${points.join("L")}`} />
  </svg>;
}

function Head({ id, number, title, children }: { id: string; number: string; title: string; children: React.ReactNode }) {
  return <header className="st-head">
    <p className="st-kicker st-rise" style={{ "--i": 0 } as React.CSSProperties}>{number}</p>
    <h2 id={id} className="st-rise" style={{ "--i": 1 } as React.CSSProperties}>{title}</h2>
    <p className="st-body st-rise" style={{ "--i": 2 } as React.CSSProperties}>{children}</p>
  </header>;
}

export default async function Landing() {
  await connection();
  return <main className="story theme-dark">
    <AuthForward />
    <header className="st-nav">
      <Link href="/" className="st-brand" aria-label="Barya home"><OrbitMark size={26} /><Wordmark height={16} /></Link>
      <Link className="st-signin" href="/workspace">Sign in</Link>
    </header>
    <ChapterIndex chapters={chapters} />

    <section id="top" className="chapter st-hero" aria-labelledby="hero-heading">
      <div className="st-backdrop" aria-hidden="true">
        <span className="st-hero-anchor" />
        <OrbitTrace className="st-orbit" />
        <HeroField />
      </div>
      <h1 id="hero-heading"><span className="st-in" style={{ "--i": 0 } as React.CSSProperties}>Money </span><span className="st-in st-metal" style={{ "--i": 1 } as React.CSSProperties}>meets time.</span></h1>
      <div className="st-hero-copy">
        <p className="st-lede st-in" style={{ "--i": 2 } as React.CSSProperties}>Barya turns the hours you work into the cash you will have, and tells you what you can spend before payday.</p>
        <div className="st-actions st-in" style={{ "--i": 3 } as React.CSSProperties}>
          <Link className="st-cta" href="/workspace">Open Barya <ArrowRight size={18} strokeWidth={1.75} aria-hidden="true" /></Link>
          <a className="st-link" href="#work">See how it works</a>
        </div>
      </div>
      <div className="st-hero-card st-in" style={{ "--i": 4 } as React.CSSProperties}>
        <p className="st-kicker">Available before payday</p>
        <Figure value={beforePayday} currency="CAD" size="hero" />
        <p className="st-card-note">Before the paycheque on {dateLabel(dates[payday], true)}, without going below zero.</p>
      </div>
      <a className="st-next" href="#work"><span className="visually-hidden">Next: Work</span></a>
    </section>

    <section id="work" className="chapter st-work" aria-labelledby="work-heading">
      <Head id="work-heading" number="01 · Work" title="See your time become income.">
        Log a shift and Barya estimates the paycheque with the CRA payroll tables, then moves your forecast in the same moment.
      </Head>
      <div className="st-stage st-rise" style={{ "--i": 3 } as React.CSSProperties}><ShiftDemo /></div>
    </section>

    <section id="today" className="chapter st-today" aria-labelledby="today-heading">
      <Head id="today-heading" number="02 · Today" title="Know what you can actually afford.">
        One number answers it: what you can spend before payday without going below zero, with every bill due before the pay already counted.
      </Head>
      <div className="st-phone st-rise" style={{ "--i": 3 } as React.CSSProperties}>
        <div className="st-phone-screen" role="group" aria-label="Today in Barya, sample">
          <div className="st-phone-top"><OrbitMark size={22} /><p><strong>Today</strong><span>{dateLabel(dates[today])}</span></p></div>
          <div className="st-phone-hero">
            <p className="st-kicker">Available before payday</p>
            <Figure value={beforePayday} currency="CAD" size="xl" />
            <p>Payday {dateLabel(dates[payday], true)} · in {payday - today} days</p>
          </div>
          <ul className="st-phone-rows">
            <li><span>Next paycheque</span><Figure value={nextPay.amount} currency="CAD" signed tone="positive" /><small>{dateLabel(dates[nextPay.index], true)}</small></li>
            <li><span>{nextBill.label}</span><Figure value={-nextBill.amount} currency="CAD" /><small>{dateLabel(dates[nextBill.index], true)}</small></li>
            <li><span>Lowest projected cash</span><Figure value={lowestAhead} currency="CAD" /><small>next 60 days</small></li>
          </ul>
          <div className="st-phone-chart"><p>Forecast</p><Spark /></div>
        </div>
      </div>
    </section>

    <section id="future" className="chapter st-future" aria-labelledby="future-heading">
      <Head id="future-heading" number="03 · Future" title="See where your money is going.">
        Ninety days of posted and projected cash, every paycheque and bill on the line. Drag through time, or use the arrow keys.
      </Head>
      <div className="st-panel st-rise" style={{ "--i": 3 } as React.CSSProperties}><HeroTrajectory /></div>
    </section>

    <section id="decisions" className="chapter st-decisions" aria-labelledby="decisions-heading">
      <Head id="decisions-heading" number="04 · Decisions" title="Explore possibilities before committing.">
        Try a purchase against your forecast. Barya shows what it would leave you, and nothing touches your ledger until you decide.
      </Head>
      <div className="st-rise" style={{ "--i": 3 } as React.CSSProperties}><DecisionDemo /></div>
    </section>

    <section id="ignition" className="chapter st-ignition-chapter" aria-labelledby="ignition-heading">
      <Head id="ignition-heading" number="05 · Ignition" title="Intelligence, all connected.">
        Eleven instruments read one ledger, so a single change reaches every forecast, alert and goal. Every result comes from rules you can inspect.
      </Head>
      <div className="st-rise" style={{ "--i": 3 } as React.CSSProperties}><IgnitionMap /></div>
    </section>

    <section id="begin" className="chapter st-closing" aria-labelledby="closing-heading">
      <div className="st-closing-main">
        <OrbitMark size={88} className="st-rise" />
        <h2 id="closing-heading" className="st-rise" style={{ "--i": 1 } as React.CSSProperties}>See your next payday before it arrives.</h2>
        <Link className="st-cta st-cta-dark st-rise" style={{ "--i": 2 } as React.CSSProperties} href="/workspace">Open Barya <ArrowRight size={18} strokeWidth={1.75} aria-hidden="true" /></Link>
      </div>
      <ul className="st-principles">
        <li><strong>Exact.</strong> Whole cents and an append-only ledger.</li>
        <li><strong>Private.</strong> Deterministic rules; no outside AI by default.</li>
        <li><strong>Everywhere.</strong> Web and iPhone, even offline.</li>
      </ul>
      <footer className="st-foot">
        <span className="st-brand"><OrbitMark size={20} /><Wordmark height={13} /></span>
        <span>Accounts are created by the administrator.</span>
      </footer>
    </section>
  </main>;
}
