"use client";

import { useEffect } from "react";
import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { api, type AutopilotResult, type Currency, type Inbox } from "@/lib/model";
import { logVersion, type VersionLog } from "@/lib/intelligence";
import { dayKey } from "@/lib/money";

/** Sentinel findings, paycheques awaiting a decision, bills and Autopilot messages at one wallet version. */
export function useInbox(owner: string, version: number | undefined, offline: boolean) {
  const today = dayKey();
  return useQuery({
    queryKey: ["inbox", owner, today, version],
    enabled: version !== undefined && !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<Inbox>("inbox", { owner, signal, body: { anchorDate: today } }),
  });
}

/** Rules, history and envelopes; a dry run writes nothing. */
export function useAutopilot(owner: string, version: number | undefined, offline: boolean) {
  const today = dayKey();
  return useQuery({
    queryKey: ["autopilot", owner, today, version],
    enabled: version !== undefined && !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<AutopilotResult>("autopilot/run", { owner, signal, body: { anchorDate: today, dryRun: true } }),
  });
}

export const reviewKey = (owner: string) => `barya-autopilot-review:${owner}`;
export function reviewing(owner: string) {
  try { return localStorage.getItem(reviewKey(owner)) ?? undefined; } catch { return undefined; }
}

/**
 * Runs enabled Autopilot rules shortly after each synced revision and whenever the workspace returns to
 * the foreground. Runs are idempotent on the server, so repeats and other devices never double them.
 * A rule under review on this device holds the run until the person confirms it.
 */
export function useForegroundAutopilot(owner: string, version: number | undefined, ready: boolean) {
  const client = useQueryClient();
  useEffect(() => {
    if (!ready || version === undefined) return;
    let timer: number | undefined;
    const controller = new AbortController();
    const schedule = () => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        if (document.visibilityState !== "visible" || reviewing(owner)) return;
        void api<AutopilotResult>("autopilot/run", { owner, signal: controller.signal, body: { anchorDate: dayKey() } })
          .then((result) => { if (result.runs.length) void client.invalidateQueries({ queryKey: ["autopilot", owner] }); })
          .catch(() => undefined);
      }, 2500);
    };
    schedule();
    document.addEventListener("visibilitychange", schedule);
    return () => { controller.abort(); window.clearTimeout(timer); document.removeEventListener("visibilitychange", schedule); };
  }, [client, owner, ready, version]);
}

const logKey = (owner: string, currency: Currency) => `barya-forecast-log:${owner}:${currency}`;
export function readLog(owner: string, currency: Currency): VersionLog {
  try { return JSON.parse(localStorage.getItem(logKey(owner, currency)) ?? "[]") as VersionLog; } catch { return []; }
}
/** Records the first wallet version this device projected each day, so Chronos can check old forecasts. */
export function recordForecast(owner: string, currency: Currency, date: string, version: number) {
  try { localStorage.setItem(logKey(owner, currency), JSON.stringify(logVersion(readLog(owner, currency), date, version))); }
  catch { /* Without storage, forecast-versus-actual starts again on the next visit. */ }
}
