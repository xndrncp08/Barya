"use client";

import { useEffect, useRef, type ReactNode } from "react";
import { motion, useReducedMotion, useSpring, type HTMLMotionProps } from "motion/react";

/** Critically damped by default (no overshoot); lively springs only follow a gesture. */
export const settle = { type: "spring", bounce: 0, duration: 0.5 } as const;
export const lively = { type: "spring", bounce: 0.18, duration: 0.5 } as const;

/**
 * A light that follows a fine pointer across surfaces inside the returned ref: each `.pane` (and the other
 * lit surfaces in depth.css) gets --mx/--my at the pointer and --lit-on while hovered. CSS draws it, so no render.
 */
export function useSpotlight<T extends HTMLElement>() {
  const ref = useRef<T>(null);
  const reduce = useReducedMotion();
  useEffect(() => {
    const root = ref.current;
    if (reduce || !root || !matchMedia("(hover: hover) and (pointer: fine)").matches) return;
    let lit: HTMLElement | null = null;
    let frame = 0;
    const off = () => { cancelAnimationFrame(frame); frame = 0; lit?.style.setProperty("--lit-on", "0"); lit = null; };
    const paint = (event: PointerEvent) => {
      frame = 0;
      const surface = (event.target as Element | null)?.closest<HTMLElement>(".pane, .instrument-side, .ledger-panel") ?? null;
      if (surface !== lit) off();
      if (!surface) return;
      lit = surface;
      const box = surface.getBoundingClientRect();
      surface.style.setProperty("--mx", `${event.clientX - box.left}px`);
      surface.style.setProperty("--my", `${event.clientY - box.top}px`);
      surface.style.setProperty("--lit-on", "1");
    };
    const move = (event: PointerEvent) => {
      if (!frame) frame = requestAnimationFrame(() => paint(event));
    };
    root.addEventListener("pointermove", move, { passive: true });
    root.addEventListener("pointerleave", off);
    return () => { off(); root.removeEventListener("pointermove", move); root.removeEventListener("pointerleave", off); };
  }, [reduce]);
  return ref;
}

/**
 * A card that tilts toward a mouse pointer on springs and moves its specular highlight with it (--px/--py).
 * Touch and Reduce Motion keep it flat; it still materializes in order (`index`).
 */
export function TiltCard({ index = 0, children, ...props }: HTMLMotionProps<"li"> & { index?: number; children: ReactNode }) {
  const reduce = useReducedMotion();
  const rotateX = useSpring(0, { stiffness: 260, damping: 26 });
  const rotateY = useSpring(0, { stiffness: 260, damping: 26 });
  return <motion.li {...props}
    style={{ rotateX, rotateY, ...props.style }}
    initial={reduce ? false : { y: 18 }}
    animate={{ y: 0 }}
    transition={{ ...settle, delay: reduce ? 0 : index * 0.05 }}
    whileTap={reduce ? undefined : { scale: 0.985 }}
    onPointerMove={(event) => {
      if (reduce || event.pointerType !== "mouse") return;
      const box = event.currentTarget.getBoundingClientRect();
      const x = (event.clientX - box.left) / box.width, y = (event.clientY - box.top) / box.height;
      rotateY.set((x - 0.5) * 9);
      rotateX.set((0.5 - y) * 7);
      event.currentTarget.style.setProperty("--px", `${(x * 100).toFixed(1)}%`);
      event.currentTarget.style.setProperty("--py", `${(y * 100).toFixed(1)}%`);
    }}
    onPointerLeave={() => { rotateX.set(0); rotateY.set(0); }}>
    {children}
  </motion.li>;
}
