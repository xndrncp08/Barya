"use client";

import { useEffect, useId, useLayoutEffect, useRef, useState, type ButtonHTMLAttributes, type InputHTMLAttributes, type ReactNode, type SelectHTMLAttributes } from "react";
import type { LucideIcon } from "lucide-react";
import { CircleAlert, RotateCw } from "lucide-react";

type Variant = "primary" | "secondary" | "ghost" | "danger";
const variants: Record<Variant, string> = { primary: "button button-primary", secondary: "button button-outline", ghost: "text-button", danger: "text-button danger" };

export function Button({ variant = "secondary", icon: Icon, children, className = "", ...props }: ButtonHTMLAttributes<HTMLButtonElement> & { variant?: Variant; icon?: LucideIcon }) {
  return <button type="button" className={`${variants[variant]} ${className}`} {...props}>{Icon && <Icon size={16} strokeWidth={1.5} aria-hidden="true" />}{children}</button>;
}

export function IconButton({ label, icon: Icon, className = "", ...props }: ButtonHTMLAttributes<HTMLButtonElement> & { label: string; icon: LucideIcon }) {
  return <button type="button" className={`icon-button ${className}`} aria-label={label} {...props}><Icon size={16} strokeWidth={1.5} aria-hidden="true" /></button>;
}

/** A labelled input with its hint and validation message announced through aria-describedby. */
export function Input({ label, hint, error, className = "", ...props }: InputHTMLAttributes<HTMLInputElement> & { label: ReactNode; hint?: ReactNode; error?: string }) {
  const id = useId();
  const described = [hint && `${id}-hint`, error && `${id}-error`].filter(Boolean).join(" ") || undefined;
  return <label className={`field ${className}`}><span className="field-label">{label}</span>
    <input aria-invalid={error ? true : undefined} aria-describedby={described} {...props} />
    {hint && <small id={`${id}-hint`} className="field-hint">{hint}</small>}
    {error && <small id={`${id}-error`} className="field-error" role="alert">{error}</small>}
  </label>;
}

export function Select({ label, children, className = "", ...props }: SelectHTMLAttributes<HTMLSelectElement> & { label: ReactNode }) {
  return <label className={`field ${className}`}><span className="field-label">{label}</span><select {...props}>{children}</select></label>;
}

/** Mutually exclusive options; the selection indicator slides between equal segments. */
export function SegmentedControl<T extends string | number>({ label, options, value, onChange, className = "" }: {
  label: string; options: readonly { value: T; label: ReactNode }[]; value: T; onChange: (value: T) => void; className?: string;
}) {
  const index = Math.max(0, options.findIndex((option) => option.value === value));
  return <div className={`segmented ${className}`} role="group" aria-label={label} style={{ "--count": options.length, "--index": index } as React.CSSProperties}>
    <span className="segmented-thumb" aria-hidden="true" />
    {options.map((option) => <button key={String(option.value)} type="button" aria-pressed={option.value === value} onClick={() => onChange(option.value)}>{option.label}</button>)}
  </div>;
}

export type TabItem = { key: string; label: ReactNode; href: string; count?: ReactNode };

/** Contextual sub-navigation: links with a citron underline that moves to the current view. */
export function Tabs({ label, items, current, onSelect }: { label: string; items: readonly TabItem[]; current: string; onSelect: (key: string) => void }) {
  const list = useRef<HTMLDivElement>(null);
  const [bar, setBar] = useState<{ left: number; width: number }>();
  useLayoutEffect(() => {
    const measure = () => {
      const active = list.current?.querySelector<HTMLElement>("[aria-current=page]");
      setBar(active ? { left: active.offsetLeft, width: active.offsetWidth } : undefined);
    };
    measure();
    const observer = new ResizeObserver(measure);
    if (list.current) observer.observe(list.current);
    return () => observer.disconnect();
  }, [current, items.length]);
  useEffect(() => { list.current?.querySelector<HTMLElement>("[aria-current=page]")?.scrollIntoView?.({ block: "nearest", inline: "nearest" }); }, [current]);
  return <nav className="tabs" aria-label={label}><div className="tabs-list" ref={list}>
    {items.map((item) => <a key={item.key} href={item.href} aria-current={item.key === current ? "page" : undefined}
      onClick={(event) => { event.preventDefault(); onSelect(item.key); }}>{item.label}{item.count !== undefined && <span className="tab-count">{item.count}</span>}</a>)}
    {bar && <span className="tabs-bar" aria-hidden="true" style={{ transform: `translateX(${bar.left}px)`, width: bar.width }} />}
  </div></nav>;
}

export type SyncState = "connected" | "connecting" | "offline" | "interrupted" | "expired";

/** Sync status as a dot and a word; pending changes pulse until they reach Barya. */
export function StatusIndicator({ state, label, pending = 0 }: { state: SyncState; label: string; pending?: number }) {
  return <span className={`status status-${state}${pending ? " status-pending" : ""}`}><span className="status-dot" aria-hidden="true" /><span className={state === "connected" && !pending ? "status-label visually-hidden" : "status-label"}>{label}</span></span>;
}

export function EmptyState({ icon: Icon, title, children, action }: { icon?: LucideIcon; title?: string; children?: ReactNode; action?: ReactNode }) {
  return <div className="empty-state">
    {Icon && <Icon size={20} strokeWidth={1.5} aria-hidden="true" />}
    {title && <p className="empty-title">{title}</p>}
    {children && <p>{children}</p>}
    {action}
  </div>;
}

export function Skeleton({ lines = 3, label = "Loading" }: { lines?: number; label?: string }) {
  return <div className="skeleton" role="status" aria-label={label}>{Array.from({ length: lines }, (_, index) => <span key={index} />)}</div>;
}

export function ErrorState({ children, retry }: { children: ReactNode; retry?: () => void }) {
  return <div className="error-state" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /><p>{children}</p>
    {retry && <Button variant="ghost" icon={RotateCw} onClick={retry}>Try again</Button>}</div>;
}

/** Whether a media query matches, for layouts that change structure rather than style. */
export function useMedia(query: string, fallback = false) {
  const [matches, setMatches] = useState(fallback);
  useEffect(() => {
    const media = matchMedia(query);
    const change = () => setMatches(media.matches);
    change();
    media.addEventListener("change", change);
    return () => media.removeEventListener("change", change);
  }, [query]);
  return matches;
}
