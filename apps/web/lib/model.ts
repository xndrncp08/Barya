import type { components } from "../../../packages/generated-clients/typescript/schema";

export type Wallet = components["schemas"]["Wallet"];
export type Entry = components["schemas"]["Entry"];
export type Account = components["schemas"]["Account"];
export type AccountKind = components["schemas"]["AccountKind"];
export type Currency = components["schemas"]["Currency"];
export type Mutation = components["schemas"]["Mutation"];
export type User = components["schemas"]["User"];
export type WalletFeedPage = components["schemas"]["WalletFeedPage"];
export type ReconciliationPreview = components["schemas"]["ReconciliationPreview"];
export type ScenarioRequest = components["schemas"]["ScenarioRequest"];
export type ScenarioPreview = components["schemas"]["ScenarioPreview"];
export type Plans = components["schemas"]["Plans"];
export type Employment = components["schemas"]["Employment"];
export type Shift = components["schemas"]["Shift"];
export type Obligation = components["schemas"]["Obligation"];
export type ForecastRequest = components["schemas"]["ForecastRequest"];
export type Forecast = components["schemas"]["Forecast"];
export type ForecastEvent = components["schemas"]["ForecastEvent"];
export type Paycheck = components["schemas"]["Paycheck"];
export type Earning = components["schemas"]["Earning"];
export type PayStatement = components["schemas"]["PayStatement"];
export type PaychequeReview = components["schemas"]["PaychequeReview"];
export type ParsedStatement = components["schemas"]["ParsedStatement"];
export type Scenario = components["schemas"]["Scenario"];
export type ScenarioChange = components["schemas"]["ScenarioChange"];
export type Branch = components["schemas"]["Branch"];
export type MultiverseResult = components["schemas"]["MultiverseResult"];
export type DecisionResult = components["schemas"]["DecisionResult"];
export type GravityID = components["schemas"]["GravityID"];
export type ReplayPage = components["schemas"]["ReplayPage"];
export type PulseReport = components["schemas"]["Pulse"];
export type Recording = components["schemas"]["Recording"];
export type FlightPlan = components["schemas"]["FlightPlan"];
export type Inbox = components["schemas"]["Inbox"];
export type Finding = components["schemas"]["Finding"];
export type SentinelPreferences = components["schemas"]["SentinelPreferences"];
export type Automation = components["schemas"]["Automation"];
export type AutopilotResult = components["schemas"]["AutopilotResult"];
export type AutopilotRun = components["schemas"]["AutopilotRun"];
export type Draft = Omit<Mutation, "id" | "expectedVersion">;

export const emptyPlans: Plans = { employments: [], shifts: [], obligations: [], earnings: [], links: [], statements: [], scenarios: [] };

export const currencies = ["CAD", "USD", "EUR", "GBP", "PHP"] as const satisfies readonly Currency[];
export const accountNames: Record<AccountKind, string> = { cash: "Cash", chequing: "Chequing", savings: "Savings", credit: "Credit card" };
export const entryNames: Record<Entry["kind"], string> = {
  expense: "Expense", income: "Income", transfer: "Transfer", opening: "Opening balance", reversal: "Reversal",
};

export class ApiError extends Error {
  constructor(readonly code: string, message: string, readonly status: number) { super(message); }
}

export async function api<T>(path: string, options?: { owner?: string; body?: unknown; signal?: AbortSignal }) {
  let response: Response;
  try {
    response = await fetch(`/api/${path}`, {
      cache: "no-store",
      method: options?.body === undefined ? "GET" : "POST",
      headers: {
        ...(options?.owner ? { "X-Barya-User": options.owner } : {}),
        ...(options?.body === undefined ? {} : { "Content-Type": "application/json" }),
      },
      body: options?.body === undefined ? undefined : JSON.stringify(options.body),
      signal: options?.signal,
    });
  } catch (error) {
    if (options?.signal?.aborted) throw error;
    throw new ApiError("network_unavailable", "The connection is unavailable.", 0);
  }
  const data = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(data?.code ?? "service_error", data?.message ?? "Barya couldn’t complete that request.", response.status);
  if (!data) throw new ApiError("invalid_response", "Barya could not read the service response.", 502);
  return data as T;
}
