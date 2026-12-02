# TransactX

### Distributed payments, with a visible trail of evidence

[![Release Validation CI](https://github.com/whoevenisshubham/TransactX/actions/workflows/release-validation.yml/badge.svg?branch=feat%2Fuiux-redesign)](https://github.com/whoevenisshubham/TransactX/actions/workflows/release-validation.yml)
[![Auth & Provider Postgres CI](https://github.com/whoevenisshubham/TransactX/actions/workflows/auth-provider-postgres.yml/badge.svg?branch=feat%2Fuiux-redesign)](https://github.com/whoevenisshubham/TransactX/actions/workflows/auth-provider-postgres.yml)
![Go 1.27.4](https://img.shields.io/badge/Go-1.27.4-00ADD8?logo=go&logoColor=white)
![React 19 & TypeScript 7](https://img.shields.io/badge/React_19-TypeScript_7-3178C6?logo=react&logoColor=white)
![PostgreSQL 18](https://img.shields.io/badge/PostgreSQL-18-4169E1?logo=postgresql&logoColor=white)

TransactX is a simulated, fault-tolerant payment reliability platform built across customer, merchant, and operator workspaces. Send a simulated transfer across two independent bank participants (`bank_a` and `bank_b`), follow its durable saga and double-entry ledger state, inspect independent participant evidence and Merkle bucket commitments, and trace how fenced recovery handles timeouts without phantom debits.

> **Core engineering question:** *How do you recover a distributed payment safely when independent services hold conflicting or missing observations?*

**[Explore the hosted demo](https://transactx-frontend.vercel.app)** ·
**[Scenario Library (`/showcase`)](https://transactx-frontend.vercel.app/showcase)** ·
**[Visual Gallery](docs/assets/screenshots/README.md)** ·
**[Canonical Architecture](docs/architecture.md)** ·
**[Database Reference](docs/database.md)** ·
**[Local Setup](docs/runbooks/local-development.md)**

> [!NOTE]
> **Branch & Hosting Status:** Production (`https://transactx-frontend.vercel.app`) and the Render API host (`https://transactx-demo-api.onrender.com`) track `release/transactx-v2`. The redesigned frontend (**Obsidian Carbon** dark + **Warm Editorial Alabaster** light) is deployed on the `feat/uiux-redesign` Vercel Preview ([PR #33](https://github.com/whoevenisshubham/TransactX/pull/33)); Render Auto-Deploy is disabled, so the backend enhancements stacked on `feat/uiux-redesign` and `chore/repository-professionalisation` remain staged pending PR review and release promotion.

| Obsidian Carbon (Dark · `/` Desktop) | Warm Editorial Alabaster (Light · `/` Desktop) |
| :---: | :---: |
| [![TransactX Landing Dark](docs/assets/screenshots/landing-dark.png)](docs/assets/screenshots/landing-dark.png) | [![TransactX Landing Light](docs/assets/screenshots/landing-light.png)](docs/assets/screenshots/landing-light.png) |

---

## Why This Project Exists

- **Independent Participant Authority:** The central switch orchestrates transfers across two isolated bank schemas (`bank_a`, `bank_b`), each owning its own accounts, operation log, and hold/credit truth.
- **Retry-Safe Ledger & Saga State:** User-scoped idempotency keys, deterministic bank operation IDs, integer paise amounts (`int64` / `BigInt`), and a balanced double-entry ledger prevent phantom debits or duplicate credits on retries.
- **Lease-Fenced Recovery Over Silence:** Ambiguous wire timeouts stay explicitly uncertain (`PENDING_RECONCILIATION`) rather than assuming failure; a PostgreSQL-backed transactional outbox and fenced worker (`lease_epoch`) continue safely after crashes.
- **Accountable Evidence & Cryptographic Proofs:** Reconciliation discrepancies, integrity invariants, scoped `merkle-v1` bucket commitments, and read-only incident investigations keep missing observations and source provenance visible instead of hiding behind smoothed status badges.

---

## Live Product Workspaces

Open **Explore demo** (`/demo`) on the hosted preview to switch between the shared simulation personas (no sign-up required), or browse the [Scenario Library (`/showcase`)](https://transactx-frontend.vercel.app/showcase) for 8 read-only guided stories (`192` deterministic synthetic records). See the complete [Visual Gallery](docs/assets/screenshots/README.md) and [Screenshot Manifest](docs/assets/screenshots/manifest.json) for all 16 live-captured screenshots (`1440×900` desktop + `390×844` mobile).

| Persona / Surface | Capabilities & Reliability Guarantees | Access Boundary |
| --- | --- | --- |
| **Customer** (`/`, `/pay`) | View simulated INR balance (`₹9,779.46`), resolve `name@transactx` recipients, parse decimal amounts into integer paise, review receipts, and queue account-isolated offline intents in IndexedDB (`OfflineIntentQueue` & `DurableUnresolvedStore`). | Own account, payments, and scoped offline queue |
| **Merchant** (`/merchant`, `/merchant/receive`, `/merchant/settlement`) | Share `store@transactx` payment ID, generate & export SVG/PNG QR codes, monitor incoming receipts separately from awaiting-confirmation transfers, and inspect recorded settlement routes. | Merchant-owned incoming activity |
| **Operator (`OPS_VIEWER`)** (`/console/worklist`, `/console/analytics`) | Filter the projection-backed recovery worklist, inspect central vs. participant observations, receive SSE refresh hints, view UTC measured windows, and read cited investigations. | Read-only demo viewer; mutations/chaos/reconciliation stay `ADMIN`-gated |
| **Showcase & Playground** (`/showcase`) | Inspect 8 guided payment scenarios plus client-side interactive demos (Particle Rail Topology, Procedural Web Audio, Dot-Matrix Telemetry Sentinel, 3D Isometric Vault Cube). | Read-only illustrative scenarios |

| Customer Send Flow (`/pay`) | Merchant Receive / QR (`/merchant/receive`) | Operator Analytics (`/console/analytics`) |
| :---: | :---: | :---: |
| [![Customer Send](docs/assets/screenshots/customer-send.png)](docs/assets/screenshots/customer-send.png) | [![Merchant Receive QR](docs/assets/screenshots/merchant-receive-qr.png)](docs/assets/screenshots/merchant-receive-qr.png) | [![Operator Analytics](docs/assets/screenshots/operator-analytics.png)](docs/assets/screenshots/operator-analytics.png) |

| Interactive Blueprint Explorer (`/` Modal) | Systems Playground & 3D Vault Cube (`/showcase`) | Mobile Responsive Shell (`390×844`) |
| :---: | :---: | :---: |
| [![Blueprint Explorer](docs/assets/screenshots/showcase-blueprint.png)](docs/assets/screenshots/showcase-blueprint.png) | [![Showcase Playground](docs/assets/screenshots/showcase-playground.png)](docs/assets/screenshots/showcase-playground.png) | [![Mobile Customer](docs/assets/screenshots/mobile-customer.png)](docs/assets/screenshots/mobile-customer.png) |

---

## System Architecture & Diagrams

TransactX maintains an 8-diagram Mermaid architecture suite (`docs/diagrams/*.mmd`) with pre-rendered SVGs (`docs/diagrams/*.svg`):

[![TransactX System Context Diagram](docs/diagrams/system-context.svg)](docs/diagrams/system-context.svg)

| Diagram | Topic | Source | Rendered SVG |
| --- | --- | --- | --- |
| **System Context** | Actors, SPA, API gateway, banks, PostgreSQL schemas, external OIDC & Gemini boundaries | [system-context.mmd](docs/diagrams/system-context.mmd) | [system-context.svg](docs/diagrams/system-context.svg) |
| **Containers & Topology** | Single-host Render topology (`api`, `bank-a`, `bank-b`, `worker`, `demo-host`) and internal package flow | [containers.mmd](docs/diagrams/containers.mmd) | [containers.svg](docs/diagrams/containers.svg) |
| **Payment Saga Flow** | Idempotent intake, Bank A debit hold, Bank B credit, timeout uncertainty, ledger posting, outbox commit | [payment-flow.mmd](docs/diagrams/payment-flow.mmd) | [payment-flow.svg](docs/diagrams/payment-flow.svg) |
| **Double-Entry Ledger Flow** | Debit/credit postings, account balance conservation (`SUM(entries) = 0`), integer paise invariants | [ledger-flow.mmd](docs/diagrams/ledger-flow.mmd) | [ledger-flow.svg](docs/diagrams/ledger-flow.svg) |
| **Fenced Recovery Flow** | Worker lease acquisition, `lease_epoch` fencing, participant status probe, safe terminal/pending convergence | [recovery-flow.mmd](docs/diagrams/recovery-flow.mmd) | [recovery-flow.svg](docs/diagrams/recovery-flow.svg) |
| **Offline Intent Replay** | Service Worker asset caching (`sw.js`), IndexedDB `unresolvedStore` isolation, verified-session replay | [offline-replay.mmd](docs/diagrams/offline-replay.mmd) | [offline-replay.svg](docs/diagrams/offline-replay.svg) |
| **Deployment Architecture** | Vercel SPA + Render Demo Host + Neon PostgreSQL 18 + GitHub Actions CI | [deployment.mmd](docs/diagrams/deployment.mmd) | [deployment.svg](docs/diagrams/deployment.svg) |
| **Observability & Evidence** | Outbox projections, SSE hints, bounded tracing spans, Merkle bucket proofs, grounded investigator fallback | [observability.mmd](docs/diagrams/observability.mmd) | [observability.svg](docs/diagrams/observability.svg) |

---

## Tech Stack & Engineering Toolchain

| Layer | Technology / Version | Engineering Responsibility |
| --- | --- | --- |
| **Core Backend** | **Go `1.27.4`** (`pgx/v5`, `cobra`, `uuid`, `crypto`) | HTTP API gateway (`cmd/api`), participant services (`cmd/bank-a`, `cmd/bank-b`), durable recovery & outbox worker (`cmd/worker`), migration/seed CLIs (`cmd/migrate`, `cmd/demo-seed`), Merkle & reconciliation tools (`cmd/maintain-merkle`, `cmd/rebuild-worklist`) |
| **Persistence** | **PostgreSQL 18** (`public`, `bank_a`, `bank_b` schemas) | 33 canonical paired migrations (`000001`–`000033`) with SHA-256 checksum validation (`internal/database/migrator.go`), transactional outbox, fenced leases, ledger entries, Merkle commitments, and OIDC/Gemini durability tables |
| **Frontend SPA** | **React 19**, **TypeScript 7.0.2**, **Vite 8** | Customer, Merchant, Operator, Public, and Showcase workspaces; integer paise input/formatting; View Transitions dark/light theming; procedural Web Audio; Canvas/3D showcase primitives |
| **Offline & Browser** | **IndexedDB** + static-only **`public/sw.js`** | Account-scoped offline payment intent storage and connectivity-gated replay (API & auth responses never cached) |
| **Analytics & Anomaly** | **Go + Python (`analytics/`)** | UTC measured 1m/5m windows with statistical baseline default and experimental `IsolationForest` pipeline |
| **Quality & Security** | **`oxlint`**, **`prettier`**, **`tsc -b`**, **`node --test`**, **Playwright + axe-core**, **`go test -race`**, **`govulncheck v1.10.0`** | Strict static analysis compatible with TypeScript 7, automated race detection, accessibility verification (`320px`–`1440px`), and dependency vulnerability auditing |

---

## Repository Structure

```text
TransactX/
├── analytics/                 # Offline Python IsolationForest feature/experiment pipeline
├── artifacts/                 # Committed resilience experiment & crash-matrix evidence snapshots
├── backend/
│   ├── cmd/                   # 13 Go binaries: api, bank-a, bank-b, worker, migrate, demo-host, demo-seed, etc.
│   ├── internal/              # Core domain packages: app, bank, chaos, database, http, investigator, ledger,
│   │                          # payments, projections, reconciliation, recovery, telemetry, anomaly, etc.
│   └── migrations/            # 33 canonical paired SQL migrations (000001..000033) across public, bank_a, bank_b
├── deploy/                    # Render host configs, env examples, systemd/native docs, SQL verification queries
├── docs/                      # Canonical engineering docs (docs/README.md lists canonical vs. historical)
│   ├── adr/                   # Architecture Decision Records (ADR-032..ADR-040 + ADR M3-7)
│   ├── api/                   # REST endpoint docs, JSON Schema v2, shared contracts & fixtures
│   ├── assets/screenshots/    # 16 live-captured screenshots + manifest.json + visual gallery README
│   ├── diagrams/              # 8 Mermaid (.mmd) specifications & rendered (.svg) diagrams
│   ├── reference/             # Payment kernel, security/threat model, frontend/event/investigation specs
│   └── runbooks/              # Local dev, bank recovery, OIDC PKCE, Gemini zero-spend, reconciliation runbooks
├── frontend/
│   ├── browser/               # Playwright end-to-end, fixture, accessibility, and offline-shell specs
│   ├── public/                # Static assets, manifest & static-only service worker (sw.js)
│   └── src/                   # React features (customer, merchant, ops, public, showcase, shared)
├── scripts/                   # Cross-platform PowerShell/Shell test, restore, and build orchestration helpers
├── .github/workflows/         # release-validation.yml, auth-provider-postgres.yml, demo-host-validation.yml
├── CONTRIBUTING.md            # Development setup, code conventions, PR expectations, and release discipline
├── SECURITY.md                # Threat model boundaries, responsible disclosure, and demo-environment caveats
└── render.yaml                # Render multi-process blueprint (Auto-Deploy intentionally disabled)
```

---

## Quick Start (Local Development)

> TransactX binaries do not auto-load `.env` files — inspect `.env.example` and follow [docs/runbooks/local-development.md](docs/runbooks/local-development.md) before starting against a clean PostgreSQL database. **Never point test cleanup or seed commands at a database with non-test financial state.**

### 1. Prerequisites
- **Go** `1.27.4+`
- **Node.js** `22 LTS` + `npm`
- **PostgreSQL** `18` (with `createdb` / `psql` available)

### 2. Backend Setup & Migrations

```bash
cp .env.example .env
# Export DATABASE_URL (and JWT/service secrets; see .env.example and local-development.md)

cd backend
go run ./cmd/migrate up
go run ./cmd/demo-seed

# Start Bank A, Bank B, Switch API, and Recovery Worker in separate terminals:
go run ./cmd/bank-a
go run ./cmd/bank-b
go run ./cmd/api
go run ./cmd/worker
```

*(For single-process local/Render orchestration, see [`cmd/demo-host`](backend/cmd/demo-host) and [deploy/render/README.md](deploy/render/README.md).)*

### 3. Frontend Setup

```bash
cd frontend
npm ci
npm run dev
```

---

## Quality Gates & Verification Commands

| Domain | Command | What It Verifies |
| --- | --- | --- |
| **Backend Tests + Race** | `cd backend && go test -race -count=1 ./...` | Full Go unit & package suite with Go race detector enabled |
| **Backend Vet & Vuln Scan** | `cd backend && go vet ./... && govulncheck ./...` | Static Go diagnostics and dependency CVE checks |
| **Frontend Lint & Format** | `cd frontend && npm run lint && npm run format:check` | `oxlint` rules (React/Hooks/a11y/imports) + Prettier formatting |
| **Frontend Typecheck & Build** | `cd frontend && npm run typecheck && npm run build` | Strict TypeScript 7 (`tsc -b`) + Vite production bundle |
| **Frontend Unit & Money Suite** | `cd frontend && npm test && npm run test:money` | 140 Node `--test` unit/invariant tests & integer-paise verification (`verify-money.mjs`) |
| **Playwright Fixture & Offline Specs** | `cd frontend && npm run test:browser:fixtures && npm run test:browser:offline-shell` | Role boundaries, payment/QR/operator flows, a11y (`axe-core`), and offline shell |

---

## Documentation Index

Start with **[docs/README.md](docs/README.md)** for the full map separating **canonical engineering references** from preserved historical milestone archives:

- **[Canonical Architecture](docs/architecture.md)** & **[Database Reference](docs/database.md)**
- **[Payment Kernel Engineering Reference](docs/reference/payment-kernel.md)** & **[Security & Threat Model](docs/reference/security-and-threat-model.md)**
- **[Testing & Benchmarks Reference](docs/reference/testing-and-benchmarks.md)**
- **[Operational & Integration Runbooks](docs/README.md#deployment-operations--runbooks)** (Recovery, Merkle proofs, Google OIDC PKCE, Gemini Zero-Spend Bounded Admission)
- **[Contributing Guide](CONTRIBUTING.md)** & **[Security Policy](SECURITY.md)**

---

## Simulation Boundaries & Demo Limitations

- **Simulated Financial Network:** All balances, accounts (`alice@transactx`, `bob@transactx`, `store@transactx`), and QR codes are simulated in integer paise. No real banking rails, UPI/NPCI networks, or real money are involved.
- **Public Operator Restrictions:** The shared `OPS_VIEWER` persona is strictly read-only. Reconciliation runs, chaos fault injection, routing overrides, and Merkle proof administration require explicit `ADMIN` authorization.
- **External Integrations & Free-Tier Hosting:** Optional Google OIDC (`Testing` audience) and bounded Gemini investigation synthesis fail gracefully to local session fallback and deterministic evidence summaries when unconfigured or quota-capped. The Render free-tier backend sleeps between visits, so cold-start requests can take several seconds.

---

## Contributors & Attribution

TransactX is collaborative work whose full authorship and evolution are recorded in [Git history](https://github.com/whoevenisshubham/TransactX/commits/) and [contributors](https://github.com/whoevenisshubham/TransactX/graphs/contributors). Third-party dependency licenses and self-hosted font attributions are retained in [dependency-inventory.md](docs/repository-professionalisation/dependency-inventory.md).
