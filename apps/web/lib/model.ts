import type { components, operations } from "../../../packages/generated-clients/typescript/schema";

export type Wallet = components["schemas"]["Wallet"];
export type Entry = components["schemas"]["Entry"];
export type Account = components["schemas"]["Account"];
export type AccountKind = components["schemas"]["AccountKind"];
export type Currency = components["schemas"]["Currency"];
export type Mutation = components["schemas"]["Mutation"];
export type User = components["schemas"]["User"];
export type Changes = operations["changes"]["responses"][200]["content"]["application/json"];
export type ReconciliationPreview = components["schemas"]["ReconciliationPreview"];
export type ScenarioRequest = components["schemas"]["ScenarioRequest"];
export type ScenarioPreview = components["schemas"]["ScenarioPreview"];
export type Draft = Omit<Mutation, "id" | "expectedVersion">;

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
