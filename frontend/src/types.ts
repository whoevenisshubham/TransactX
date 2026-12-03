export type User = {
  id: string;
  name: string;
  paymentIdentifier: string;
  role: string;
};

export type Account = {
  accountNumber: string;
  balancePaise: number;
  status: string;
  bankCode?: string;
  bankName?: string;
};

export type Recipient = {
  name: string;
  paymentIdentifier: string;
  status: string;
};

export type Payment = {
  id: string;
  amountPaise: number;
  currency: string;
  note?: string;
  origin: string;
  state: string;
  createdAt: string;
  completedAt?: string;
  failureReason?: string;
  senderName: string;
  senderPaymentIdentifier: string;
  receiverName: string;
  receiverPaymentIdentifier: string;
  direction: "SENT" | "RECEIVED";
  sourceBankName?: string;
  sourceBankCode?: string;
  destinationBankName?: string;
  destinationBankCode?: string;
  durationMs?: number;
};

export type MerchantReceiveInfo = {
  paymentIdentifier: string;
  accountNumber: string;
  accountStatus: string;
};

export type View = "home" | "pay" | "transactions" | "details";
export type MerchantView = "m-home" | "m-receive" | "m-incoming" | "m-settlement" | "m-search";
export type ConsoleView =
  | "c-overview"
  | "c-worklist"
  | "c-payment-evidence"
  | "c-analytics"
  | "c-investigation"
  | "c-health"
  | "c-routing"
  | "c-reconciliation"
  | "c-merkle"
  | "c-integrity"
  | "c-chaos"
  | "c-activity";

export type HealthSnapshot = {
  targetId: string;
  score: number;
  availabilityScore: number;
  successScore: number;
  latencyPenalty: number;
  timeoutPenalty: number;
  sampleCount: number;
  windowStartedAt: string;
  computedAt: string;
};

export type HealthSample = {
  TargetID: string;
  SampledAt: string;
  Available: boolean;
  Latency: number;
  Outcome: "SUCCESS" | "FAILURE" | "TIMEOUT";
  CorrelationID: string;
};

export type CircuitTargetSnapshot = {
  executionTargetId: string;
  state: "CLOSED" | "OPEN" | "HALF_OPEN";
  openedAt?: string;
  halfOpenedAt?: string;
  failureCount: number;
  timeoutCount: number;
  consecutiveSuccesses: number;
  activeProbes: number;
  successfulProbes: number;
  restorationStep: number;
  maxRestorationSteps: number;
  restorationProgress: number;
  lastEvaluatedAt: string;
};

export type CircuitTransitionEvent = {
  id?: number;
  executionTargetId: string;
  previousState: "CLOSED" | "OPEN" | "HALF_OPEN";
  newState: "CLOSED" | "OPEN" | "HALF_OPEN";
  reason: string;
  transitionedAt: string;
  failureCount: number;
  timeoutCount: number;
  consecutiveSuccesses: number;
  activeProbes: number;
  successfulProbes: number;
  restorationStep: number;
  cooldownDurationMs: number;
  rollingWindowMs: number;
  details?: Record<string, unknown>;
  eventType: string;
};

export type ActivityEvent = {
  id: string;
  category: "CIRCUIT" | "CHAOS" | "RECONCILIATION" | "INTEGRITY" | "ROUTING";
  eventType: string;
  severity: "INFO" | "WARNING" | "ERROR";
  occurredAt: string;
  targetId?: string;
  title: string;
  summary: string;
  details: Record<string, unknown>;
};

export type ChaosScenario = {
  id: string;
  scenarioId: string;
  type: string;
  targetId: string;
  parameters: {
    durationMs?: number;
    latencyMs?: number;
    dropCount?: number;
    dropRate?: number;
    errorMessage?: string;
  };
  startedAt: string;
  expiresAt: string;
  stoppedAt?: string;
  active: boolean;
  mode: string;
  createdBy: string;
  stoppedBy?: string;
  createdAt: string;
  updatedAt: string;
};

export type LogicalRegion = {
  Start: string;
  End: string;
};

export type NodeRef = {
  ParticipantID: string;
  ScopeID: string;
  Generation: string;
  Path: string;
  Region: LogicalRegion;
};

export type MerkleTreeRoot = {
  rootHex: string;
  algorithm: string;
  version: string;
  ref: NodeRef;
  region: LogicalRegion;
};

export type MerkleTreeChild = {
  hashHex: string;
  ref: NodeRef;
  region: LogicalRegion;
};

export type ProofStep = {
  hashHex?: string;
  position: "LEFT" | "RIGHT" | "PROMOTED";
};

export type BucketID = {
  partition: string;
  start: string;
  widthNs: number;
};

export type IntegrityProof = {
  operationId: string;
  record: Record<string, unknown>;
  leafHashHex: string;
  bucketId: BucketID;
  participantId: string;
  scopeFrom: string;
  scopeTo: string;
  generation: string;
  canonicalVersion: string;
  algorithmVersion: string;
  bucketRootHex: string;
  expectedRootHex: string;
  bucketPath: ProofStep[];
  globalPath: ProofStep[];
  generationMetrics: {
    durationNs: number;
    bucketSiblingCount: number;
    globalSiblingCount: number;
    totalSiblingCount: number;
    serializedSizeBytes?: number;
  };
};

export type IntegritySeverity = "CRITICAL" | "HIGH" | "MEDIUM" | "LOW" | "INFO";

export type CheckStatus = "PASS" | "FAIL" | "ERROR" | "NOT_APPLICABLE";

export type CheckViolation = {
  entityId?: string;
  description: string;
  details?: Record<string, unknown>;
};

export type IntegrityCheckResult = {
  runId: string;
  code: string;
  severity: IntegritySeverity;
  status: CheckStatus;
  message: string;
  observed?: string;
  violations?: CheckViolation[];
  error?: string;
  startedAt: string;
  completedAt: string;
};

export type IntegrityRunSummary = {
  totalChecks: number;
  passed: number;
  failed: number;
  errors: number;
  notApplicable: number;
};

export type IntegrityRunStatus = "RUNNING" | "COMPLETED" | "FAILED";

export type IntegrityRunResult = {
  runId: string;
  scope?: { from: string; to: string };
  participantId?: string;
  status: IntegrityRunStatus;
  summary: IntegrityRunSummary;
  checks: IntegrityCheckResult[];
  errorMessage?: string;
  startedAt: string;
  completedAt: string;
};

export type IntegrityStatusResponse = {
  runs: IntegrityRunResult[];
  total: number;
};

export type ProofVerificationMetrics = {
  durationNs: number;
  stepsEvaluated: number;
  rootVerified: boolean;
};

export type IntegrityVerifyProofResult = {
  valid: boolean;
  reconstructedBucketRoot?: string;
  reconstructedRoot: string;
  metrics?: ProofVerificationMetrics;
};
