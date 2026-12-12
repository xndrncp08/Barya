"use client";

import { useEffect, useRef, useState, type ComponentProps } from "react";
import { animate } from "motion";
import { useReducedMotion } from "motion/react";
import { Figure, figureParts } from "./figure";

/**
 * Animate presentation only, on a critically damped spring (it never overshoots, so no amount beyond the
 * target is ever shown), from the last displayed amount. `entrance` counts up from zero when the figure first
 * appears. Accessible text always carries the exact amount; Reduce Motion shows it immediately.
 */
export function CountingFigure({ entrance = false, ...props }: ComponentProps<typeof Figure> & { entrance?: boolean }) {
  const [shown, setShown] = useState(entrance ? 0n : props.value);
  const displayed = useRef(entrance ? 0n : props.value);
  const reduce = useReducedMotion();
  useEffect(() => {
    const from = displayed.current;
    const to = props.value;
    if (reduce) displayed.current = to;
    if (reduce || from === to) return;
    const precision = 1_000_000n;
    const controls = animate(0, 1, {
      type: "spring", bounce: 0, duration: entrance && from === 0n ? 1.1 : 0.6,
      onUpdate: (progress) => {
        const value = from + (to - from) * BigInt(Math.round(Number(precision) * Math.min(1, progress))) / precision;
        displayed.current = value;
        setShown(value);
      },
      onComplete: () => { displayed.current = to; setShown(to); },
    });
    return () => controls.stop();
  }, [props.value, entrance, reduce]);
  if (reduce || shown === props.value) return <Figure {...props} />;
  const { sign, whole, cents } = figureParts(props.value, props.currency, props.signed);
  return <span>
    <span className="visually-hidden">{sign}{whole}{cents}</span>
    <span aria-hidden="true"><Figure {...props} value={shown} /></span>
  </span>;
}
