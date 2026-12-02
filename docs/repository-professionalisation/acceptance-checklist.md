# Repository Professionalisation Acceptance Checklist

- **Branch:** `chore/repository-professionalisation` (branched from `feat/uiux-redesign` at `ae01110719f8a58db7897e48408e60d838397834`)
- **PR #34:** [#34](https://github.com/whoevenisshubham/TransactX/pull/34) (`chore/repository-professionalisation` -> `feat/uiux-redesign`, unmerged)
- **Base PR:** [#33](https://github.com/whoevenisshubham/TransactX/pull/33) (`feat/uiux-redesign` -> `release/transactx-v2`)
- **Draft PR:** [#32](https://github.com/whoevenisshubham/TransactX/pull/32) (`feat/frontend-rebuild-v4` -> `release/transactx-v2`; exact ancestor of `ae01110`, `0` unique commits — recommended to close as superseded)

Status legend: `[x]` Implemented and verified | `[~]` Partially completed | `[!]` Blocked | `[ ]` Not completed | `[N/A]` Genuinely not applicable

## Completion Matrix (Baseline at `ae01110` vs Overhaul Scope)

| Workstream | Baseline (`0b9e4fb`, `467adde`, `ae01110`) | Overhaul Executed on `chore/repository-professionalisation` | Verification Status |
|---|---|---|---|
| Frontend source audit & fixes | Deleted 5 unused files in `src/public/`, removed 12 divider lines in `main.tsx` | Removed dead `theme.tsx`, `ArchitectureTopologyDiagram.tsx`, `@tanstack/react-query` (`index` chunk `-25 kB`); fixed `SpotlightCard`, `AnimatedCounter`, `CommandPalette`, `BlueprintExplorerModal`, `MerkleView` keyboard selection, `WorkspaceShell` `workspace` prop, `HealthObservationCard` pure render, `useResource` stale-key/superseded-loader guards, `exhaustive-deps`, `set-state-in-effect`, and typed ops contracts (`e4a191b`, PR #34 follow-ups) | Verified (`oxlint` `0` err / `38` WAI-ARIA `prefer-tag-over-role`, `tsc -b`, `137/137`, `160/160` Playwright, `3/3` offline-shell) |
| Frontend lint/format tooling | Added `typecheck` alias; ESLint failed due to TS 7.0 peer dep | Configured `oxlint@^1.96.0` + `prettier@^3.10.1` across 105 TS/TSX files, triaged all 113 warnings down to 38 justified WAI-ARIA `prefer-tag-over-role` notices, enforced in `release-validation.yml` | Verified (`0` errors, Prettier clean) |
| Frontend dependency audit | Uninstalled `@radix-ui/react-dropdown-menu` | Inventoried all 15 runtime + 16 dev deps (`dependency-inventory.md`), dropped unused `@tanstack/react-query`, moved Vite/TS tooling to `devDependencies` (`e4a191b`) | Verified (`npm run build`, `npm test`) |
| Backend Go audit | Ran `go vet ./...`, `go test ./...`, `govulncheck ./...` | Wired bank service tokens, fixed worker/chaos races, `projections` `GetEvent` error backoff/non-stall, `telemetry` `GetTrace` fail-closed partial/corrupt-JSON protection, UTF-8 truncation, `MaxBytesReader`, `mime.ParseMediaType`, adapter deduplication, `gofmt -l` `0` + `.gitattributes` LF rule & CI gate (`e4410aa`, PR #34 follow-ups) | Verified (`go test ./...`, `-race`, `go vet`, `gofmt -l`, `govulncheck`) |
| SQL migrations & database docs | Counted 66 migrations (of 69 SQL files) | Classified all 69 SQL files (`66` migrations `000001`–`000033` + `3` verification SQL scripts), updated `docs/database.md` (`000020`–`000033` parity, schema ownership, `scenario_type`, micro-USD bounds), preserved `.up.sql` checksum immutability | Verified (`database_test`, `docs/database.md` cross-checked) |
| PowerShell, shell & deploy scripts | Untouched | Audited `16` `.ps1`, `8` `.sh`, `render.yaml`, env templates; added `BANK_*_SERVICE_TOKEN` to `.env.example`, fixed `TX_RECOVERY_LEASE` env keys, fixed `psql` exit check in `test-restore-safety.ps1`, guarded `$PgCtl` in `verify-merkle-postgres-restart.ps1` (`f29cbea`) | Verified (reviewed & committed) |
| Comments audit | Removed 12 lines in `main.tsx` | Audited Go/TS/SQL comments, removed misleading `FOR UPDATE SKIP LOCKED` & stale `4-step` / resolved Future Work notes, preserved financial invariants | Verified (`e4410aa`, `e4a191b`) |
| Repository clutter & secrets | Confirmed `.agents/` ignored | Tightened `.gitignore` for `artifacts/`, removed superseded `run-1791811565-windows/` & superseded `ADR-036.md`, ran zero-hit secret scan across 788 tracked files (`f29cbea`, `e4410aa`) | Verified (`git ls-files` scan: 0 hits) |
| README overhaul | Changed 1 line (PR #32 -> #33) | Rewrote `README.md` with CI/tech badges, live Preview dark/light & workspace screenshots, 8 Mermaid SVG architecture links, verified toolchain (`Go 1.27.4`, `Node 22`, `node --test`, `oxlint`), honest Render backend parity disclosure | Verified (130 Markdown relative links: 0 missing) |
| Fresh Preview screenshots | Explicitly skipped | Captured 16 live Vercel Preview (`ae01110`) screenshots across desktop dark/light, customer, merchant, operator, showcase, blueprint, 3D vault, and 390px mobile; visually verified every PNG; added `manifest.json` & `README.md` | Verified (16/16 visually inspected via `read_file`) |
| Architecture diagrams & SVGs | Added 8 `.mmd` files | Enriched & code-verified all 8 `.mmd` sources and rendered all 8 SVGs via `@mermaid-js/mermaid-cli@12.2.0` (`docs/diagrams/*.svg`) | Verified (8/8 `.mmd` & `.svg` rendered exit 0) |
| Documentation architecture | Updated 1 line in `docs/README.md` | Classified 124 docs under `docs/` into Canonical Engineering Reference vs Historical Specifications in `docs/README.md` | Verified (`docs/README.md` links checked) |
| Branch inventory & cleanup | Counted 33 merged / 6 unmerged | Inventoried all 39 remote branches (`branch-inventory.md`), safely pruned 30 merged branches on `origin`, preserved all 4 unmerged candidate branches & release anchors | Verified (`git push origin --delete`, 9 retained) |
| GitHub presentation | Added PR/issue templates & `SECURITY.md` | Audited all 3 workflows (`contents: read` permissions), wired `oxlint`/`tsc -b`/`prettier` in CI, verified templates, security policy, and repo metadata | Verified (`.github/workflows/*` read & verified) |

---

## Detailed Checklist

### A. Repository inventory
- [x] Complete current tracked-file inventory (`790` tracked files pre-overhaul verified via `git ls-files`; post-cleanup tracked scan `788` prior to SVG/screenshot additions)
- [x] Complete ignored-file inventory (`git status --ignored -s`)
- [x] Complete root-directory review (`README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `render.yaml`, `.gitignore`, `.gitattributes`, `.env.example`)
- [x] Complete frontend tree review (`frontend/src`, `frontend/browser`, `frontend/public`, `frontend/package.json`)
- [x] Complete backend tree review (`13` binaries under `backend/cmd/`, all packages under `backend/internal/`)
- [x] Complete database/migration inventory (`69` SQL files: `66` migrations `000001`–`000033` + `3` verification SQL scripts under `deploy/verification/`)
- [x] Complete scripts inventory (`16` `.ps1` + `8` `.sh` audited across `scripts/`, `backend/scripts/`, `deploy/scripts/`)
- [x] Complete configuration inventory (`.env.example`, `deploy/env/local-staging.env.example`, `deploy/caddy/`, `render.yaml`, `.github/workflows/`)
- [x] Complete documentation inventory (`124` files under `docs/` classified in `docs/README.md`)
- [x] Complete image and asset inventory (`docs/images/`, `docs/assets/screenshots/` with `manifest.json`)

### B. Frontend
- [x] Feature boundaries audited (`src/features/{customer,merchant,ops,public}`, `src/ops`, `src/showcase`)
- [x] Duplicate modules investigated (`ConsoleSkeleton` deduplicated into `src/features/operations/ConsoleIcon.tsx` in `e4a191b`)
- [x] Compatibility facades investigated (`src/console.tsx` cleaned of 9 unused re-exports in `e4a191b`)
- [x] Unused components checked (removed unused `ArchitectureTopologyDiagram.tsx` & dead `src/theme.tsx` in `e4a191b`)
- [x] Unused exports checked (removed unused exports across `src/console.tsx`, `src/features/public/index.ts`, and 23 unused symbols in `e4a191b`)
- [x] Redundant state investigated (`AnimatedCounter` stale closure fixed in `MotionPrimitives.tsx`)
- [x] React effects investigated (`SendMoneyPage.tsx` unmount cancellation/error catch; `CommandPalette.tsx` timeout cleanup in `e4a191b`)
- [x] TypeScript safety reviewed (typed `ReconciliationRun`, `ReconciliationDiscrepancy`, `ReconciliationRunsPage`, `ReconciliationDiscrepancyPage`, `IntegrityProof.record` in `e4a191b`)
- [x] Async lifecycle reviewed (`SendMoneyPage.tsx` `getActive()` & `PaymentResult.refresh()`)
- [x] CSS duplication investigated (`SpotlightCard.tsx` silent `ACCENT_MAP` accent bug fixed in `e4a191b`)
- [x] Design tokens reviewed (Obsidian Carbon & Warm Editorial Alabaster tokens verified against live Preview & CSS)
- [x] Dependencies audited (`docs/repository-professionalisation/dependency-inventory.md`; unused `@tanstack/react-query` dropped in `e4a191b`)
- [x] Genuine frontend fixes implemented (`e4a191b`)
- [x] Existing functionality preserved (zero financial state-machine or offline store invariants relaxed)
- [x] Regression tests passed (`137/137` Node `--test` + `verify-money.mjs` + Vite build `1.52s`)

### C. Frontend developer tooling
- [x] Real linting implemented (`frontend/.oxlintrc.json`, `oxlint@^1.96.0` chosen due to `typescript-eslint@8.74` rejecting `typescript@7.0.2`)
- [x] Typecheck separated (`npm run typecheck` -> `tsc -b --pretty false`, `npm run lint` -> `oxlint`)
- [x] Format check implemented (`frontend/.prettierrc.json`, `frontend/.prettierignore`, `prettier --check`, `8ee812b`)
- [x] Formatting policy documented (Prettier config & CI enforcement + `README.md` table)
- [x] CI invokes real lint (`.github/workflows/release-validation.yml` runs `npm run lint`)
- [x] CI invokes typecheck (`.github/workflows/release-validation.yml` runs `npm run typecheck`)
- [x] CI invokes formatting verification (`.github/workflows/release-validation.yml` runs `npm run format:check`)

### D. Backend
- [x] Every major Go package reviewed (`app`, `bank`, `bankservice`, `chaos`, `circuit`, `config`, `database`, `demohost`, `health`, `http`, `investigator`, `ledger`, `operations`, `outbox`, `payments`, `projections`, `reconciliation`, `recovery`, `telemetry`)
- [x] Package boundaries evaluated (`internal/http` vs `internal/app` adapter deduplication)
- [x] Dead code checked (removed `storeUnavailable()`, `routedAdaptersFor`, unused `recovery/scheduler.go` `mu`, duplicate `app/investigator_adapters.go`, superseded `ADR-036.md` in `e4410aa`)
- [x] Duplicate logic checked (`NewEvidenceSource`/`NewRecoveryReader`/`NewTraceReader`/`NewAnalyticsReader` exported from `internal/http` and reused in `internal/app` in `e4410aa`)
- [x] Error handling reviewed (`projections/service.go`, `projections/projector.go`, `telemetry/store.go` `rows.Err()`, `http/handler.go` nil DB guard in `e4410aa`)
- [x] Context handling reviewed (propagated across worker, bank adapters, and handlers)
- [x] Concurrency reviewed (`chaos/controller.go` `RLock()` on clock/sleep readers, `app/worker.go` `mu.Lock()` around `w.cancel`)
- [x] Goroutine lifecycle reviewed (`worker_test.go` race regression test for `Run()`/`Stop()`)
- [x] Timer/resource cleanup reviewed (body read capped via `http.MaxBytesReader` on `reconciliationVerifyProof` in `e4410aa`)
- [x] Database transactions reviewed (`FOR UPDATE SKIP LOCKED` misleading non-tx query cleaned in `app/worker.go`, outbox tx discipline intact)
- [x] SQL query patterns reviewed (parameterized `pgx` queries across repositories)
- [x] Backend dependencies audited (`backend/go.mod` `go 1.27.4`, 10 direct modules in `dependency-inventory.md`)
- [x] Genuine fixes implemented (`e4410aa`)
- [x] Financial invariants preserved (integer `int64` money, idempotency, fenced `lease_epoch`, outbox, Merkle scope)
- [x] Regression tests added where needed (`worker_test.go`, `telemetry_test.go` UTF-8 rune truncation test, `health_handler_test.go` nil DB test in `e4410aa`)
- [x] Go tests passed (`go test ./...` exited 0 across all packages)
- [x] Race tests run or limitation documented (`go test -race -count=1 ./...` passed across all packages on Windows `amd64`)
- [x] Go vet passed (`go vet ./...` exited 0)
- [x] gofmt verified (Added `*.go text eol=lf` in `.gitattributes`, normalized formatting with `gofmt -w .` -> `gofmt -l .` returns 0 files, and added explicit `Format check (gofmt)` step in `.github/workflows/release-validation.yml`)

### E. Database
- [x] Every SQL file classified (`66` migrations `000001`–`000033` + `3` verification SQL scripts under `deploy/verification/`)
- [x] Up migration count recorded (`33` `.up.sql` files)
- [x] Down migration count recorded (`33` `.down.sql` files; technical debt in historical `000015.down.sql` noted in `docs/database.md`)
- [x] Schema ownership documented (`public`, `bank_a`, `bank_b` in `docs/database.md`)
- [x] Constraints checked (`scenario_type` check constraint values, ledger balance constraints documented)
- [x] Indexes checked (migration indexes inventoried; minor duplicate index technical debt documented without altering applied checksums)
- [x] Relationships checked (`docs/database.md` verified against `000001`–`000033`)
- [x] Migration ordering checked (monotonic `000001`..`000033`)
- [x] Historical migration safety preserved (zero applied `.up.sql` files modified; `internal/database/migrator.go` SHA-256 verification preserved)
- [x] Database documentation updated (`docs/database.md` expanded for `000020`–`000033`, micro-USD cost bounds, and `bank-b`/`worker` migration ownership)

### F. Scripts and configuration
- [x] All PowerShell scripts reviewed (`16` `.ps1` files)
- [x] All shell scripts reviewed (`8` `.sh` files)
- [x] Backup scripts reviewed (`deploy/scripts/` shell & PowerShell helpers)
- [x] Restore scripts reviewed (`scripts/test-restore-safety.ps1` `TEST-RESTORE-10` `$LASTEXITCODE` guard added in `f29cbea`)
- [x] Process supervision reviewed (`backend/scripts/verify-merkle-postgres-restart.ps1` `$PgCtl` guard + env cleanup in `f29cbea`; `render.yaml` & `cmd/demo-host`)
- [x] Caddy configuration reviewed (`deploy/caddy/` inspected)
- [x] Render configuration reviewed (`render.yaml` & `deploy/render/` inspected; Auto-Deploy intentionally disabled)
- [x] Docker configuration reviewed (`deploy/render/Dockerfile` & `.dockerignore`)
- [x] Environment templates reviewed (`.env.example`, `deploy/env/local-staging.env.example` aligned with `config.go` in `f29cbea`)
- [x] Git ignore files reviewed (`.gitignore` updated to whitelist tracked `artifacts/` while ignoring transient dirs in `f29cbea`)
- [x] Relevant fixes implemented (`f29cbea`)

### G. Code comments
- [x] Frontend comments audited (removed misleading `"4-step"` comment in `SendMoneyPage.tsx`, `12` divider comments earlier)
- [x] Backend comments audited (removed misleading `FOR UPDATE SKIP LOCKED` comment & resolved future-work notes in `backend/internal/reconciliation/README.md`)
- [x] SQL comments audited (migration comments preserved intact)
- [x] Script comments audited (`.ps1` and `.sh` comments accurate)
- [x] Redundant comments removed (`e4410aa`, `e4a191b`)
- [x] Important invariant comments preserved (double-entry ledger, fenced `lease_epoch`, outbox, offline isolation)
- [x] Stale comments corrected (`SendMoneyPage.tsx`, `worker.go`, `reconciliation/README.md`)
- [x] Generic filler removed

### H. Repository hygiene
- [x] Agent-specific files searched (`.agents/` gitignored; zero scratch artifacts tracked in repo)
- [x] Temporary files checked (zero temporary build/log files staged)
- [x] Generated artefacts checked (superseded `artifacts/v2/crash_matrix/run-1791811565-windows/` removed in `f29cbea`)
- [x] Logs checked (no stray runtime logs tracked)
- [x] Scratch files checked (workspace free of scratch helpers; browser/script scratch kept outside workspace)
- [x] Duplicate assets checked (old fixture screenshots under `docs/images/` left for historical reference where referenced, live captures separated cleanly into `docs/assets/screenshots/`)
- [x] Unreferenced files investigated (removed `theme.tsx`, `ArchitectureTopologyDiagram.tsx`, `ADR-036.md`)
- [x] Secrets scanned (`788` tracked text files scanned for AWS/Google/GitHub/private-key/`_vercel_share` tokens -> `0` hits)
- [x] Dependency vulnerabilities checked (`govulncheck ./...` -> `No vulnerabilities found.`)
- [x] `.gitignore` verified
- [x] Genuine redundant items safely removed (`e4410aa`, `e4a191b`, `f29cbea`)

### I. README
- [x] Existing README audited
- [x] Opening section materially improved (badges, problem statement, quick links, Preview & Render parity note, dark/light hero captures)
- [x] Current screenshots included (`docs/assets/screenshots/*.png`)
- [x] Architecture link verified (`docs/architecture.md`, `docs/diagrams/*.svg`)
- [x] Feature descriptions verified (matches Preview + backend packages)
- [x] Technology stack verified (`Go 1.27.4`, `React 19`, `TypeScript 7.0.2`, `Vite 8`, `PostgreSQL 18`, `oxlint`, `node --test`)
- [x] Setup commands verified (`docs/runbooks/local-development.md` & `go run ./cmd/*`)
- [x] Test commands verified (`go test -race`, `go vet`, `govulncheck`, `npm run lint/typecheck/format:check/test/test:money/build`)
- [x] Deployment details verified (Render `release/transactx-v2` parity note, Vercel Preview vs Prod)
- [x] Documentation index linked (`docs/README.md`)
- [x] All images load correctly on GitHub (verified `14/14` in `README.md`, `16/16` in `docs/assets/screenshots/README.md`, and `docs/diagrams/*.svg` on `chore/repository-professionalisation`)
- [x] All internal links verified (`130` relative Markdown links across `7` core docs checked -> `0` missing)

### J. Screenshots and visual assets
- [x] Latest Preview deployment identified (`https://transactx-frontend-git-feat-u-52c6cd-whoevenisshubhams-projects.vercel.app`)
- [x] Exact source commit recorded (`ae01110719f8a58db7897e48408e60d838397834`)
- [x] Landing dark captured (`docs/assets/screenshots/landing-dark.png`)
- [x] Landing light captured (`docs/assets/screenshots/landing-light.png`)
- [x] Customer dark captured (`docs/assets/screenshots/customer-dark.png` + `customer-send.png`)
- [x] Customer light captured (`docs/assets/screenshots/customer-light.png`)
- [x] Merchant captured (`docs/assets/screenshots/merchant-dashboard.png`)
- [x] QR captured (`docs/assets/screenshots/merchant-receive-qr.png`)
- [x] Settlement captured (`docs/assets/screenshots/merchant-settlement.png`)
- [x] Operations worklist captured (`docs/assets/screenshots/operator-worklist.png`)
- [x] Operations analytics captured (`docs/assets/screenshots/operator-analytics.png`)
- [x] Showcase captured (`docs/assets/screenshots/showcase-overview.png`)
- [x] Blueprint Explorer captured (`docs/assets/screenshots/showcase-blueprint.png`)
- [x] 3D prism captured (`docs/assets/screenshots/showcase-playground.png`)
- [x] Representative mobile screenshots captured (`mobile-landing.png`, `mobile-customer.png`, `mobile-merchant.png` at `390×844`)
- [x] Every screenshot inspected (all `16` inspected via `read_file`)
- [x] Screenshot manifest added (`docs/assets/screenshots/manifest.json` + `README.md` gallery)
- [x] Old screenshot references updated (`README.md` updated to `docs/assets/screenshots/`)
- [x] Binary image changes verified in Git diff (`ae0cf01`, 16 PNGs + `manifest.json` + `README.md`)

### K. Architecture
- [x] System context verified (`docs/diagrams/system-context.mmd` & `.svg`)
- [x] Container diagram verified (`docs/diagrams/containers.mmd` & `.svg`)
- [x] Payment lifecycle verified (`docs/diagrams/payment-flow.mmd` & `.svg`)
- [x] Ledger diagram verified (`docs/diagrams/ledger-flow.mmd` & `.svg`)
- [x] Recovery/saga diagram verified (`docs/diagrams/recovery-flow.mmd` & `.svg`)
- [x] Offline replay diagram verified (`docs/diagrams/offline-replay.mmd` & `.svg`)
- [x] Deployment diagram verified (`docs/diagrams/deployment.mmd` & `.svg`)
- [x] Operations/observability diagram verified (`docs/diagrams/observability.mmd` & `.svg`)
- [x] Mermaid rendering passed (`@mermaid-js/mermaid-cli@12.2.0`, 8/8 exited 0)
- [x] SVG exports created where appropriate (`8` `.svg` files under `docs/diagrams/`)
- [x] Architecture references updated (`README.md`, `docs/README.md`)

### L. Documentation
- [x] All documentation classified (`docs/README.md`)
- [x] Canonical files established (`docs/architecture.md`, `docs/database.md`, `docs/reference/*`, `docs/runbooks/*`, `docs/api/*`, `docs/adr/*`)
- [x] Historical files identified (`docs/TRANSACTX_*`, `docs/next-gen/DELIVERY_REPORT.md`, milestone errata/reports)
- [x] Duplicate instructions addressed (canonical precedence banner in `docs/README.md`)
- [x] Documentation index improved (`docs/README.md`)
- [x] Architecture reference improved (`docs/diagrams/` SVG links + `README.md`)
- [x] Database reference verified (`docs/database.md` synced to migrations `000001`–`000033`)
- [x] API documentation checked (`docs/api/customer-accounts.md`, `operations.md`, `shared-contracts.md`, `v2.schema.json`)
- [x] Setup guide verified (`docs/runbooks/local-development.md` linked from `README.md` & `.env.example`)
- [x] Testing guide verified (`docs/reference/testing-and-benchmarks.md` + `README.md` commands)
- [x] Operations documentation verified (`docs/runbooks/*`)
- [x] Security documentation reviewed (`SECURITY.md` + `docs/reference/security-and-threat-model.md`)
- [x] All internal links checked (`130` links across `7` core docs -> `0` missing)

### M. Git and branch management
- [x] All remote branches inventoried (`39` remote branches audited in `docs/repository-professionalisation/branch-inventory.md`)
- [x] All local branches inventoried (`branch-inventory.md`)
- [x] Branch SHAs recorded (`branch-inventory.md`)
- [x] PR associations checked (PRs #1–#33 cross-referenced)
- [x] Deployment associations checked (`release/transactx-v2` Render/Vercel Prod, `feat/uiux-redesign` Vercel Preview)
- [x] Unique unmerged work identified (`feat/final-integration`, `feat/m1-final-integration`, `feat/m3-reconciliation-integrity-console`, `feat/m3/m3-4-participant-boundary`)
- [x] Obsolete merged branches identified (`30` verified `ahead=0` merged branches)
- [x] Safe cleanup executed (`30` merged branches deleted on `origin`; `9` retained)
- [x] Active naming convention documented (`branch-inventory.md` & `CONTRIBUTING.md`)
- [x] Critical branches retained (`release/transactx-v2`, `feat/uiux-redesign`, `feat/frontend-rebuild-v4`, `release/transactx-rc1`, `m1/foundation`)
- [x] Historical work preserved (no tags, commits, or unmerged branches deleted)
- [x] Final branch list recorded (`branch-inventory.md` — `10` remote branches on `origin`, PR #32 superseded analysis)

### N. GitHub
- [x] PR template reviewed (`.github/PULL_REQUEST_TEMPLATE.md`)
- [x] Bug template reviewed (`.github/ISSUE_TEMPLATE/bug_report.md`)
- [x] Feature template reviewed (`.github/ISSUE_TEMPLATE/feature_request.md`)
- [x] Security policy reviewed (`SECURITY.md`)
- [x] CI workflows reviewed (`release-validation.yml`, `auth-provider-postgres.yml`, `demo-host-validation.yml`)
- [x] Workflow permissions reviewed (all 3 workflows enforce minimal `contents: read`)
- [x] Dependency management reviewed (`dependency-inventory.md` + `govulncheck`)
- [x] Repository metadata reviewed (description, homepage `https://transactx-frontend.vercel.app`, 8 topics verified)
- [x] Badge accuracy verified (`README.md` CI workflow badges target `release-validation.yml` & `auth-provider-postgres.yml` on `feat/uiux-redesign`)
- [x] Final PR diff inspected (`PR #34`: `chore/repository-professionalisation` -> `feat/uiux-redesign`, cleanly reviewed across CodeRabbit & CI)

### O. Final verification
- [x] Frontend lint passed (`npm run lint` -> `0 errors`, `38` intentional WAI-ARIA `prefer-tag-over-role` warnings across `154` files)
- [x] Frontend typecheck passed (`npm run typecheck` -> `tsc -b --pretty false`, `0` errors)
- [x] Frontend formatting check passed (`npm run format:check` -> `All matched files use Prettier code style!`)
- [x] Frontend unit tests passed (`npm test` -> `137/137` passed via `node --import tsx --test`)
- [x] Money tests passed (`npm run test:money` -> exited `0`)
- [x] Frontend build passed (`npm run build` -> Vite built cleanly)
- [x] Playwright suite passed (`npx playwright test --workers=2` -> `160/160` passed in `8.0m`)
- [x] Axe checks passed (verified inside Playwright fixture suite across 14 axe-core specs)
- [x] Offline-shell suite passed (`npm run test:browser:offline-shell` -> `3/3` passed in `15.1s`)
- [x] Backend tests passed (`go test ./...` -> all packages exited `0`)
- [x] Backend race tests run or limitation documented (`go test -race -count=1 ./...` -> all packages exited `0`)
- [x] Go vet passed (`go vet ./...` -> exited `0`)
- [x] Static analysis run or limitation documented (`oxlint`, `tsc -b`, `go vet`, `gofmt -l` -> `0` errors)
- [x] Vulnerability scan completed or limitations documented (`govulncheck ./...` -> `No vulnerabilities found.`)
- [x] Secret scan completed (`818` tracked files scanned -> `0` hits; documentation-only `_vercel_share` text note in checklist)
- [x] Markdown links verified (`130` relative links across `10` docs -> `0` missing)
- [x] Mermaid diagrams verified (`8` `.mmd` + `8` `.svg` including re-rendered `offline-replay.svg`, `payment-flow.svg`, `recovery-flow.svg`)
- [x] Images verified (`16` live Preview PNGs inspected with `read_file`)
- [x] Git diff checked (`git diff --check` exited `0`)
- [x] Final PR checks passed (Re-verified `backend`, `frontend`, `disposable-postgres`, `Vercel Preview Comments`, and `CodeRabbit` all `success` on final PR #34 HEAD)
