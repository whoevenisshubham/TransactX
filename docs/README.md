# TransactX Documentation

This documentation index distinguishes **current canonical references** from **historical milestone acceptance and specification archives**.

---

## Start Here

- **[Project Overview & Quick Start](../README.md)** — Product capabilities, screenshots, stack summary, local setup, and demo limits
- **[Canonical Architecture](architecture.md)** — Routed two-phase settlement, health monitoring, adaptive routing, circuit breakers, chaos injection, Merkle reconciliation, and integrity invariants
- **[Architecture Diagrams](diagrams/system-context.mmd)** — Full 8-diagram Mermaid suite (`system-context`, `containers`, `payment-flow`, `ledger-flow`, `recovery-flow`, `offline-replay`, `deployment`, `observability`)
- **[Database & Schema Reference](database.md)** — Central vs. participant authority (`public`, `bank_a`, `bank_b`), migrations `000001`–`000033`, and financial invariants
- **[Local Development Guide](runbooks/local-development.md)** — Running API, Bank A, Bank B, Worker, PostgreSQL, and Vite locally
- **[Contributing Guide](../CONTRIBUTING.md)** & **[Security Policy](../SECURITY.md)**

---

## Canonical Engineering Reference

### Core Architecture & Decisions
- [System Architecture](architecture.md)
- [Design Decisions Log](decisions.md)
- [Architecture Decision Records (`ADR-032` – `ADR-040`)](adr/ADR-032-shared-recovery-serialization.md) (shared recovery serialization, durable scheduling, transactional outbox, worklist projections, read-only investigator, analytics/anomaly model, crash safety, RBAC, OpenTelemetry tracing)
- [Financial Integrity ADR (`ADR M3-7`)](adr-m3-7-financial-integrity.md)
- [Payment Kernel Reference](reference/payment-kernel.md)
- [Distributed Architecture](reference/distributed-architecture.md) · [Event Architecture](reference/event-architecture.md) · [Frontend Architecture](reference/frontend-architecture.md)
- [Investigation Architecture](reference/investigation-architecture.md) · [Analytics & ML](reference/analytics-and-ml.md) · [Observability & Reliability](reference/observability-and-reliability.md)
- [Security & Threat Model](reference/security-and-threat-model.md) · [Risk Register](reference/risk-register.md) · [Technology Decisions](reference/technology-decisions.md)

### API Contracts & Fixtures
- [Customer & Account Endpoints](api/customer-accounts.md)
- [Operational Endpoints](api/operations.md)
- [Shared Contracts & Error Shapes](api/shared-contracts.md)
- [Canonical JSON Schema (`v2.schema.json`)](api/contracts/v2.schema.json) and [Contract Test Fixtures](api/contracts/fixtures/manifest.json)
- [Scenario Library](api/scenario-library.md)

### Deployment, Operations & Runbooks
- [Hosted Demo Deployment (Render / Vercel / Neon)](../deploy/render/README.md)
- [Native Deployment, Systemd & Backup Design](deployment/native-deployment-and-backup.md) · [Native Worker](deployment/native-worker.md) · [Migrations](deployment/migrations.md) · [Restore Rehearsal](../deploy/RESTORE_REHEARSAL.md)
- **Operational Runbooks**: [Bank Outage Recovery](runbooks/bank-outage-recovery.md) · [Central Pending Continuation](runbooks/central-pending-continuation.md) · [Routed Payment Recovery](runbooks/routed-payment-recovery.md) · [Pending Reconciliation](runbooks/pending-reconciliation.md) · [Operation Presence](runbooks/operation-presence.md) · [Payment Evidence](runbooks/payment-evidence.md) · [Reconciliation Integrity & Traces](runbooks/reconciliation-integrity-and-traces.md) · [Projections & Anomaly Analytics](runbooks/projections-and-anomaly-analytics.md)
- **Integration Runbooks**: [Google Sign-In (OIDC PKCE)](runbooks/google-sign-in.md) · [Gemini Bounded Admission](runbooks/gemini-zero-spend.md) · [Demo Enrichment](runbooks/demo-enrichment.md)

### Testing, Experiments & Frontend Overhaul
- [Testing & Benchmarks Reference](reference/testing-and-benchmarks.md)
- [Reconciliation Experiments](reconciliation-experiments.md) & [Resilience Experiments](resilience-experiments.md)
- [Frontend Release Readiness Audit](frontend/release-readiness-audit.md) · [Effect Coverage Matrix](frontend/effect-coverage-matrix.md) · [Visual Transformation Progress](frontend/transformation-progress.md)
- [Screenshot Gallery](assets/screenshots/README.md) & [Screenshot Manifest](assets/screenshots/manifest.json)

### Repository Professionalisation Audits (`chore/repository-professionalisation`)
- [Acceptance Checklist](repository-professionalisation/acceptance-checklist.md)
- [Direct Dependency Inventory](repository-professionalisation/dependency-inventory.md)
- [Git Branch Inventory & Cleanup](repository-professionalisation/branch-inventory.md)

---

## Historical Specifications & Milestone Archive

The documents below are preserved as **engineering history and audit provenance** from M1–M3 and M20-R.5/R.6 milestones. Where setup commands or branch names differ from current HEAD, the canonical references above take precedence.

- **Specifications & Release Records**: [Technical Specification](TransactX-Technical-Specification.md) · [Final Architecture Snapshot](TRANSACTX_FINAL_ARCHITECTURE.md) · [Demo Runbook](TRANSACTX_DEMO_RUNBOOK.md) · [Verification & Limitations](TRANSACTX_VERIFICATION_AND_LIMITATIONS.md) · [Backend Release Report](reference/backend-release-report.md) · [Delivery Report](next-gen/DELIVERY_REPORT.md) · [v3.0.0 Hosted Release Notes](releases/v3.0.0-hosted.md) · [Errata (M20-R.5.2)](errata-m20r5-2.md)
- **Milestone Acceptance Reports (`M20-R.5` / `M20-R.6`)**: `docs/TRANSACTX_M20R5_*`, `docs/TRANSACTX_M20R6_*`, and [`docs/next-gen/state/`](next-gen/state/INTEGRATION_VERIFICATION.md)
- **Package Integration Handoff Notes**: [`backend/internal/investigator/`](../backend/internal/investigator/) and [`backend/internal/anomaly/INTEGRATION.md`](../backend/internal/anomaly/INTEGRATION.md)
