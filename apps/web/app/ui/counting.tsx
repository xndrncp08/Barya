"use client";

import { useEffect, useRef, useState, type ComponentProps } from "react";
import { Figure } from "./figure";

const duration = 240;

/**
 * A Figure that counts to a new value over 240ms when it changes. Intermediate frames are presentation
 * only; the settled text is always the exact amount. Reduced motion, or a value too large to step
 * through floating point exactly, jumps straight to the result.
 */
export function CountingFigure(props: ComponentProps<typeof Figure>) {
  const [shown, setShown] = useState(props.value);
  const previous = useRef(props.value);
  useEffect(() => {
    const from = previous.current;
    const to = props.value;
    previous.current = to;
    if (from === to) return;
    const span = to - from;
    const instant = matchMedia("(prefers-reduced-motion: reduce)").matches || (span < 0n ? -span : span) > 9_000_000_000_000n;
    const start = performance.now();
    let frame = 0;
    const step = (now: number) => {
      const t = instant ? 1 : Math.min(1, (now - start) / duration);
      const eased = 1 - (1 - t) ** 3;
      setShown(t === 1 ? to : from + BigInt(Math.round(Number(span) * eased)));
      if (t < 1) frame = requestAnimationFrame(step);
    };
    frame = requestAnimationFrame(step);
    return () => cancelAnimationFrame(frame);
  }, [props.value]);
  return <Figure {...props} value={shown} />;
}
