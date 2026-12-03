import type {
  Account,
  ChaosScenario,
  CircuitTargetSnapshot,
  CircuitTransitionEvent,
  HealthSample,
  HealthSnapshot,
  MerchantReceiveInfo,
  Payment,
  Recipient,
  User,
} from "./types";
import { apiBaseUrl } from "./config";

export class ApiError extends Error {
  code: string;
  status: number;

  constructor(message: string, code = "REQUEST_FAILED", status = 500) {
    super(message);
    this.name = "ApiError";
    this.code = code;
    this.status = status;
  }
}

type ApiResponse<T> = { requestId: string; data: T };
type ErrorResponse = { requestId?: string; error?: { code?: string; message?: string } };

function safeErrorMessage(code: string | undefined, fallback: string): string {
  switch (code) {
    case "DEMO_DISABLED":
      return "Shared demo access is disabled on this backend. Use password sign-in or try another deployment.";
    case "DEMO_UNAVAILABLE":
      return "The shared demo account is unavailable. Please try again later.";
    case "DEMO_STARTING":
      return "The demo backend is waking up or temporarily unavailable. Try again shortly.";
    case "RATE_LIMITED":
      return "The demo is busy or its request limit was reached. Please wait a moment and try again.";
    case "DEMO_RESTRICTED":
      return "This action is disabled in the public demo.";
    case "BODY_TOO_LARGE":
      return "The request exceeds the public demo size limit.";
    case "INVALID_CREDENTIALS":
      return "Your username or password is incorrect.";
    case "INVALID_REQUEST":
      return "Please check your details and try again.";
    case "USER_ALREADY_EXISTS":
      return "An account with that payment ID already exists.";
    case "UNAUTHORIZED":
      return "Please sign in again.";
    case "RECIPIENT_NOT_FOUND":
      return "That payment ID could not be found.";
    case "INSUFFICIENT_FUNDS":
      return "Your balance is too low for this payment.";
    case "ACCOUNT_INACTIVE":
      return "The source or recipient account is inactive.";
    case "SELF_PAYMENT_NOT_ALLOWED":
      return "You cannot send a payment to your own account.";
    case "ACCOUNT_AMBIGUOUS":
      return "Your account setup needs attention before sending a payment.";
    case "IDEMPOTENCY_CONFLICT":
      return "Payment conflict: Idempotency key already used with different payment parameters.";
    case "BANK_UNAVAILABLE":
      return "Payments are temporarily unavailable. Try again shortly.";
    case "NETWORK_ERROR":
      return "We couldn't reach TransactX. Check your connection and try again.";
    case "API_ROUTE_MISCONFIGURED":
      return "The API endpoint returned a web page instead of JSON. Check that VITE_API_BASE_URL is configured for this deployment.";
    case "DEMO_GATEWAY_WAKEUP":
      return "The backend service is waking up from idle or temporarily timed out at the gateway. Wait a few seconds and retry.";
    default:
      return fallback;
  }
}

export async function apiRequest<T>(
  path: string,
  options: RequestInit = {},
  token?: string,
): Promise<T> {
  return (await apiRequestWithStatus<T>(path, options, token)).data;
}

export async function apiRequestWithStatus<T>(
  path: string,
  options: RequestInit = {},
  token?: string,
): Promise<{ data: T; status: number }> {
  let response: Response;
  try {
    response = await fetch(`${apiBaseUrl}${path}`, {
      ...options,
      headers: {
        Accept: "application/json",
        "Content-Type": "application/json",
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...options.headers,
      },
    });
  } catch (error) {
    if (options.signal?.aborted) throw error;
    throw new ApiError(
      safeErrorMessage("NETWORK_ERROR", "The request could not be completed."),
      "NETWORK_ERROR",
      0,
    );
  }

  const contentType = response.headers?.get?.("content-type")?.toLowerCase() ?? "";
  const isHtmlResponse = contentType.includes("text/html");
  const isGatewayStatus =
    response.status === 502 || response.status === 503 || response.status === 504;
  if (
    (isHtmlResponse && !isGatewayStatus) ||
    (response.status === 405 && path.startsWith("/api/"))
  ) {
    const code = "API_ROUTE_MISCONFIGURED";
    throw new ApiError(
      safeErrorMessage(code, "The request could not be completed."),
      code,
      response.status || 502,
    );
  }

  const body = (await response.json().catch(() => null)) as ApiResponse<T> | ErrorResponse | null;
  if (!response.ok) {
    const error = (body ?? {}) as ErrorResponse;
    const code =
      error.error?.code ??
      (response.status === 503
        ? "DEMO_STARTING"
        : response.status === 502 || response.status === 504
          ? "DEMO_GATEWAY_WAKEUP"
          : response.status === 429
            ? "RATE_LIMITED"
            : "REQUEST_FAILED");
    const message = safeErrorMessage(code, "The request could not be completed.");
    throw new ApiError(message, code, response.status);
  }
  if (
    path.startsWith("/api/") &&
    (body === null || typeof body !== "object" || !("data" in body))
  ) {
    const code = "API_ROUTE_MISCONFIGURED";
    throw new ApiError(safeErrorMessage(code, "The request could not be completed."), code, 502);
  }
  return { data: (body as ApiResponse<T>).data, status: response.status };
}

export const api = {
  login: (identifier: string, password: string) =>
    apiRequest<{ token: string; user: User }>("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({ identifier, password }),
    }),
  register: (form: Record<string, string>) =>
    apiRequest<User>("/api/auth/register", { method: "POST", body: JSON.stringify(form) }),
  me: (token: string) => apiRequest<User>("/api/me", {}, token),
  accounts: (token: string) => apiRequest<Account[]>("/api/accounts", {}, token),
  resolveRecipient: (identifier: string, token: string) =>
    apiRequest<Recipient>(`/api/recipients/${encodeURIComponent(identifier)}`, {}, token),
  payments: (token: string) => apiRequest<Payment[]>("/api/payments?limit=50", {}, token),
  payment: (id: string, token: string) =>
    apiRequest<Payment>(`/api/payments/${encodeURIComponent(id)}`, {}, token),
  paymentByIdempotencyKey: (key: string, token: string) =>
    apiRequest<Payment>(`/api/payments/idempotency/${encodeURIComponent(key)}`, {}, token),
  createPayment: (
    input: { recipient: string; amountPaise: number; currency: string; note?: string },
    token: string,
    idempotencyKey: string,
    clientRequestId?: string,
  ) =>
    apiRequest<Payment>(
      "/api/payments",
      {
        method: "POST",
        headers: {
          "Idempotency-Key": idempotencyKey,
          ...(clientRequestId ? { "X-Request-ID": clientRequestId } : {}),
        },
        body: JSON.stringify(input),
      },
      token,
    ),
  createPaymentWithStatus: async (
    input: { recipient: string; amountPaise: number; currency: string; note?: string },
    token: string,
    idempotencyKey: string,
    clientRequestId?: string,
  ) =>
    apiRequestWithStatus<Payment>(
      "/api/payments",
      {
        method: "POST",
        headers: {
          "Idempotency-Key": idempotencyKey,
          ...(clientRequestId ? { "X-Request-ID": clientRequestId } : {}),
        },
        body: JSON.stringify(input),
      },
      token,
    ),
  merchantReceiveInfo: (token: string) =>
    apiRequest<MerchantReceiveInfo>("/api/merchant/receive-info", {}, token),

  // OPS_ADMIN / Network Console APIs (real M2 endpoints)
  opsCircuits: (token: string) =>
    apiRequest<Record<string, CircuitTargetSnapshot>>("/api/ops/circuit", {}, token),
  opsCircuit: (targetId: string, token: string) =>
    apiRequest<CircuitTargetSnapshot>(
      `/api/ops/circuit/${encodeURIComponent(targetId)}`,
      {},
      token,
    ),
  opsCircuitEvents: (targetId: string, token: string) =>
    apiRequest<CircuitTransitionEvent[]>(
      `/api/ops/circuit/${encodeURIComponent(targetId)}/events`,
      {},
      token,
    ),
  opsHealthSnapshot: (targetId: string, token: string) =>
    apiRequest<HealthSnapshot>(`/api/ops/health/${encodeURIComponent(targetId)}`, {}, token),
  opsHealthSample: (targetId: string, token: string) =>
    apiRequest<HealthSample>(
      `/api/ops/health/${encodeURIComponent(targetId)}/sample`,
      { method: "POST" },
      token,
    ),
  opsChaosScenarios: (token: string, activeOnly = false) =>
    apiRequest<ChaosScenario[]>(
      `/api/ops/chaos/scenarios${activeOnly ? "?active=true" : ""}`,
      {},
      token,
    ),
  opsChaosScenario: (scenarioId: string, token: string) =>
    apiRequest<ChaosScenario>(
      `/api/ops/chaos/scenarios/${encodeURIComponent(scenarioId)}`,
      {},
      token,
    ),
  opsChaosStart: (
    req: {
      scenarioId: string;
      type: string;
      targetId: string;
      parameters: Record<string, unknown>;
    },
    token: string,
  ) =>
    apiRequest<ChaosScenario>(
      "/api/ops/chaos/start",
      { method: "POST", body: JSON.stringify(req) },
      token,
    ),
  opsChaosStop: (scenarioId: string, token: string) =>
    apiRequest<ChaosScenario>(
      `/api/ops/chaos/scenarios/${encodeURIComponent(scenarioId)}/stop`,
      { method: "POST" },
      token,
    ),
  opsChaosReset: (targetId: string | undefined, token: string) =>
    apiRequest<{ status: string; targetId?: string }>(
      "/api/ops/chaos/reset",
      { method: "POST", body: JSON.stringify({ targetId: targetId || "" }) },
      token,
    ),
  opsCorruptionFixture: (token: string) =>
    apiRequest<{
      mode: string;
      merkleRootMismatch: boolean;
      reconciliationDiscrepancies: number;
      baselineIntegrity: { status: string };
      corruptedIntegrity: { status: string };
    }>("/api/ops/chaos/ledger-corruption-fixture", { method: "POST" }, token),
  opsGlobalHealth: () => apiRequest<{ status: string; service: string }>("/health", {}),
  opsDbHealth: () => apiRequest<{ status: string }>("/health/db", {}),

  // OPS_ADMIN / Network Console APIs for Reconciliation and Merkle Visualization (M3-8)
  opsReconciliationRuns: (token: string, participantId?: string) =>
    apiRequest<import("./features/operations/types").ReconciliationRunsPage>(
      `/api/ops/reconciliation/runs${participantId ? `?participantId=${encodeURIComponent(participantId)}` : ""}`,
      {},
      token,
    ),
  opsReconciliationCreateRun: (
    input: { participantId: string; scopeFrom: string; scopeTo: string },
    token: string,
  ) =>
    apiRequest<import("./features/operations/types").ReconciliationRun>(
      "/api/ops/reconciliation/runs",
      { method: "POST", body: JSON.stringify(input) },
      token,
    ),
  opsReconciliationDiscrepancies: (runId: string, token: string, limit = 50, offset = 0) =>
    apiRequest<import("./features/operations/types").ReconciliationDiscrepancyPage>(
      `/api/ops/reconciliation/runs/${encodeURIComponent(runId)}/discrepancies?limit=${limit}&offset=${offset}`,
      {},
      token,
    ),
  opsIntegrityStatus: (token: string) =>
    apiRequest<import("./types").IntegrityStatusResponse>("/api/ops/integrity/status", {}, token),
  opsIntegrityCheck: (input: Record<string, unknown>, token: string) =>
    apiRequest<import("./types").IntegrityRunResult>(
      "/api/ops/integrity/check",
      { method: "POST", body: JSON.stringify(input) },
      token,
    ),
  opsIntegrityRun: (runId: string, token: string) =>
    apiRequest<import("./types").IntegrityRunResult>(
      `/api/ops/integrity/runs/${encodeURIComponent(runId)}`,
      {},
      token,
    ),
  opsRoutingDistribution: (token: string) =>
    apiRequest<{ windowHours: number; items: { targetId: string; payments: number }[] }>(
      "/api/ops/routing/distribution",
      {},
      token,
    ),
  opsActivity: (token: string, limit = 50, offset = 0) =>
    apiRequest<{ items: import("./types").ActivityEvent[]; limit: number; nextOffset?: number }>(
      `/api/ops/activity?limit=${limit}&offset=${offset}`,
      {},
      token,
    ),
  opsRuntime: (token: string) =>
    apiRequest<{ simulationMode: boolean }>("/api/ops/runtime", {}, token),
  opsReconciliationTreeRoot: (
    participantId: string,
    scopeFrom: string,
    scopeTo: string,
    token: string,
  ) =>
    apiRequest<import("./types").MerkleTreeRoot>(
      `/api/ops/reconciliation/tree/root?participantId=${encodeURIComponent(participantId)}&scopeFrom=${encodeURIComponent(scopeFrom)}&scopeTo=${encodeURIComponent(scopeTo)}`,
      {},
      token,
    ),
  opsReconciliationTreeChildren: (
    participantId: string,
    scopeFrom: string,
    scopeTo: string,
    generation: string,
    path: string,
    token: string,
  ) =>
    apiRequest<import("./types").MerkleTreeChild[]>(
      `/api/ops/reconciliation/tree/children?participantId=${encodeURIComponent(participantId)}&scopeFrom=${encodeURIComponent(scopeFrom)}&scopeTo=${encodeURIComponent(scopeTo)}&generation=${encodeURIComponent(generation)}&path=${encodeURIComponent(path)}`,
      {},
      token,
    ),
  opsReconciliationGetProof: (
    operationId: string,
    participantId: string,
    scopeFrom: string,
    scopeTo: string,
    token: string,
  ) =>
    apiRequest<import("./types").IntegrityProof>(
      `/api/ops/reconciliation/proof/${encodeURIComponent(operationId)}?participantId=${encodeURIComponent(participantId)}&scopeFrom=${encodeURIComponent(scopeFrom)}&scopeTo=${encodeURIComponent(scopeTo)}`,
      {},
      token,
    ),
  opsReconciliationVerifyProof: (
    _participantId: string,
    _scopeFrom: string,
    _scopeTo: string,
    proof: import("./types").IntegrityProof,
    token: string,
  ) =>
    apiRequest<import("./types").IntegrityVerifyProofResult>(
      "/api/ops/reconciliation/proof/verify",
      { method: "POST", body: JSON.stringify(proof) },
      token,
    ),
};
