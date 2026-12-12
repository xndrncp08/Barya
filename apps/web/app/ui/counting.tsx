"use client";

import { useEffect, useRef, useState, type ComponentProps } from "react";
import { Figure, figureParts } from "./figure";

const duration = 240;

/** Animate presentation only, from the last displayed amount. Accessible text stays exact. */
export function CountingFigure(props: ComponentProps<typeof Figure>) {
  const [shown, setShown] = useState(props.value);
  const displayed = useRef(props.value);
  useEffect(() => {
    const from = displayed.current;
    const to = props.value;
    if (from === to) return;
    const motion = matchMedia("(prefers-reduced-motion: reduce)");
    const start = performance.now();
    let frame = 0;
    const step = (now: number) => {
      const t = motion.matches ? 1 : Math.min(1, (now - start) / duration);
      const eased = 1 - (1 - t) ** 3;
      const precision = 1_000_000n;
      const value = from + (to - from) * BigInt(Math.round(Number(precision) * eased)) / precision;
      displayed.current = value;
      setShown(value);
      if (t < 1) frame = requestAnimationFrame(step);
    };
    frame = requestAnimationFrame(step);
    return () => cancelAnimationFrame(frame);
  }, [props.value]);
  if (shown === props.value) return <Figure {...props} />;
  const { sign, whole, cents } = figureParts(props.value, props.currency, props.signed);
  return <span>
    <span className="visually-hidden">{sign}{whole}{cents}</span>
    <span aria-hidden="true"><Figure {...props} value={shown} /></span>
  </span>;
}
