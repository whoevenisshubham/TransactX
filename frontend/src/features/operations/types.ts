import type {
  ActivityEvent,
  ChaosScenario,
  CircuitTargetSnapshot,
  CircuitTransitionEvent,
  ConsoleView,
  HealthSample,
  HealthSnapshot,
  CheckStatus,
  CheckViolation,
  IntegrityCheckResult,
  IntegrityProof,
  IntegrityRunResult,
  IntegrityRunStatus,
  IntegrityRunSummary,
  IntegritySeverity,
  IntegrityStatusResponse,
  IntegrityVerifyProofResult,
  MerkleTreeChild,
  MerkleTreeRoot,
  ProofVerificationMetrics,
  User,
} from "../../types";

export type {
  ActivityEvent,
  ChaosScenario,
  CircuitTargetSnapshot,
  CircuitTransitionEvent,
  ConsoleView,
  HealthSample,
  HealthSnapshot,
  CheckStatus,
  CheckViolation,
  IntegrityCheckResult,
  IntegrityProof,
  IntegrityRunResult,
  IntegrityRunStatus,
  IntegrityRunSummary,
  IntegritySeverity,
  IntegrityStatusResponse,
  IntegrityVerifyProofResult,
  MerkleTreeChild,
  MerkleTreeRoot,
  ProofVerificationMetrics,
  User,
};

export type ChaosFaultType =
  | "BANK_OUTAGE"
  | "LATENCY"
  | "TRANSIENT_DROP"
  | "TEMPORARY_PARTITION";

export const SUPPORTED_CHAOS_TYPES: readonly ChaosFaultType[] = [
  "BANK_OUTAGE",
  "LATENCY",
  "TRANSIENT_DROP",
  "TEMPORARY_PARTITION",
] as const;

export type ConsoleIconName =
  | "overview"
  | "health"
  | "routing"
  | "reconciliation"
  | "merkle"
  | "integrity"
  | "chaos"
  | "activity"
  | "pulse"
  | "refresh";

export interface NavigationLink {
  view: ConsoleView;
  label: string;
  icon: ConsoleIconName;
}

export interface NavigationGroup {
  title: string;
  admin: boolean;
  links: NavigationLink[];
}

export interface ReconciliationRun {
  id: string;
  participantId: string;
  scopeFrom: string;
  scopeTo: string;
  startedAt: string;
  status: string;
  recordCount: number;
  discrepancyCount: number;
  canonicalRoot?: string;
  participantRoot?: string;
  canonicalVersion?: string;
  algorithmVersion?: string;
  elapsedNs: number;
  nodesVisited: number;
  recordsInspected: number;
  bytesExamined: number;
  divergentBuckets: number;
  divergentRecords: number;
  errorMessage?: string;
}

export interface ReconciliationDiscrepancy {
  id?: string;
  mismatchCategory: string;
  bucketKey: string;
  evidence?: {
    operation_id?: string;
    [key: string]: unknown;
  };
}

export interface ReconciliationRunsPage {
  items: ReconciliationRun[];
}

export interface ReconciliationDiscrepancyPage {
  items: ReconciliationDiscrepancy[];
  total?: number;
  nextOffset?: number | null;
}
