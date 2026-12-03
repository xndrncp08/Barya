import Image from "next/image";
import Link from "next/link";
import { connection } from "next/server";
import { ArrowDownRight, ArrowRight, ArrowRightLeft, CalendarRange, Landmark } from "lucide-react";

export default async function Landing() {
  await connection();
  return (
    <main className="landing">
      <header className="landing-nav">
        <Link href="/" aria-label="Barya home"><Image src="/brand/wordmark-dark.svg" alt="" width={136} height={40} priority /></Link>
        <Link className="button landing-link" href="/workspace">Open workspace <ArrowRight size={17} /></Link>
      </header>
      <section className="landing-hero">
        <div className="landing-copy">
          <h1>Money meets <em>time.</em></h1>
          <p>See what you have, follow where it went, and understand what every day costs. One workspace for your accounts, transactions, and financial history.</p>
          <Link className="button button-citron" href="/workspace">Open Barya <ArrowUp /></Link>
        </div>
        <div className="landing-orbit" aria-hidden="true">
          <Image src="/brand/orbit.svg" alt="" width={520} height={520} priority />
        </div>
      </section>
      <section className="landing-features" aria-label="Inside Barya">
        <div><Landmark /><h2>Know what you hold.</h2><p>See cash, savings, and credit by currency in the same wallet.</p></div>
        <div><ArrowRightLeft /><h2>Follow the money.</h2><p>Record income, expenses, and transfers with an auditable ledger.</p></div>
        <div><CalendarRange /><h2>Go back in time.</h2><p>Scrub your financial history and inspect the entries behind a day.</p></div>
      </section>
    </main>
  );
}

function ArrowUp() {
  return <ArrowDownRight className="corner-arrow" size={20} aria-hidden="true" />;
}
