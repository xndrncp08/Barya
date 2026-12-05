import type { ReactNode } from "react";
import type { Currency } from "@/lib/model";
import { money } from "@/lib/money";

type Tone = "positive" | "negative" | "muted" | "hypothetical";

/** Splits a formatted amount into sign, whole part and cents. The parts join back to the exact text. */
export function figureParts(value: bigint, currency: Currency, signed = false) {
  const text = money(value, currency);
  const negative = text.startsWith("-");
  const body = negative ? text.slice(1) : text;
  const dot = body.lastIndexOf(".");
  return {
    sign: negative ? "−" : signed && value > 0n ? "+" : "",
    whole: dot < 0 ? body : body.slice(0, dot),
    cents: dot < 0 ? "" : body.slice(dot),
  };
}

/**
 * Money set as an instrument: explicit sign, whole units, lighter cents and tabular digits. The text
 * content is the formatted amount, so it reads and copies as one value.
 */
export function Figure({ value, currency, signed = false, tone, size, className = "" }: {
  value: bigint; currency: Currency; signed?: boolean; tone?: Tone | "auto"; size?: "s" | "m" | "l" | "xl" | "hero"; className?: string;
}) {
  const { sign, whole, cents } = figureParts(value, currency, signed);
  const resolved = tone === "auto" ? value > 0n ? "positive" : value < 0n ? "negative" : undefined : tone;
  return <span className={`fig${size ? ` fig-${size}` : ""}${resolved ? ` ${resolved}` : ""}${className ? ` ${className}` : ""}`}>{sign}{whole}<span className="fig-c">{cents}</span></span>;
}

/** Sentence-case label in the instrument voice. */
export function InstrumentLabel({ children, as: Tag = "span", id }: { children: ReactNode; as?: "span" | "h2" | "h3" | "p" | "dt"; id?: string }) {
  return <Tag className="inst" id={id}>{children}</Tag>;
}

/** A short mono unit or basis tag, such as CAD, EST or V42. */
export function UnitTag({ children, tone }: { children: ReactNode; tone?: "estimated" | "planned" | "confirmed" | "hypothetical" | "warning" | "negative" }) {
  return <span className={`unit${tone ? ` unit-${tone}` : ""}`}>{children}</span>;
}

export type ReadoutItem = { label: ReactNode; value: ReactNode; note?: ReactNode; key?: string };

/** Related figures in one strip, separated by structural rules so they compare at a glance. */
export function Readout({ items, className = "" }: { items: ReadoutItem[]; className?: string }) {
  return <dl className={`readout ${className}`}>{items.map((item, index) =>
    <div key={item.key ?? index}><dt>{item.label}</dt><dd>{item.value}{item.note && <small>{item.note}</small>}</dd></div>)}</dl>;
}

/** Versions and calculations behind a figure, one click away instead of in the reading line. */
export function Provenance({ items, label = "Provenance" }: { items: [string, ReactNode][]; label?: string }) {
  return <details className="provenance-pop"><summary>{label}</summary>
    <dl>{items.map(([name, value]) => <div key={name}><dt>{name}</dt><dd>{value}</dd></div>)}</dl></details>;
}
