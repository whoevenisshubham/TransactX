# Git Branch Inventory & Cleanup Ledger

Inspected against `origin/release/transactx-v2` (`6931a94`) and GitHub Pull Requests #1–#34 (`10` active/retained remote branches after pruning `30` verified-merged historical branches; `origin/HEAD -> origin/release/transactx-v2`).

## Active Development & Release Branches (10 Remote Branches Retained)

| Branch | Head SHA | Last Commit Date | Associated PR | Status vs `release/transactx-v2` | Action / Rationale |
|---|---|---|---|---|---|
| `release/transactx-v2` | `6931a94` | 2026-11-11 | Default / Prod target | Base (`0`/`0`) | **Keep** — GitHub default, Vercel Production & Render branch |
| `feat/uiux-redesign` | `ae01110` | 2026-11-28 | PR #33 (Open) | Ahead 36 | **Keep** — Active PR #33 head & Vercel Preview branch |
| `chore/repository-professionalisation` | Stacked on #33 | 2026-12-02 | PR #34 (Open, target `feat/uiux-redesign`) | Stacked on `ae01110` | **Active** — Repository-wide professionalisation & PR #34 final quality gate |
| `feat/frontend-rebuild-v4` | `64ddb2b` | 2026-11-24 | PR #32 (Open Draft) | Ahead 25 (`0` unique vs #33) | **Pending owner decision** — Exact ancestor of `feat/uiux-redesign` (`ae01110`); `0` unique commits (`git log origin/feat/uiux-redesign..origin/feat/frontend-rebuild-v4` is empty) — close Draft PR #32 as superseded once PR #33 is reviewed |
| `release/transactx-rc1` | `2cfaa10` | 2026-09-30 | PR #21 (Closed/Merged) | Merged (`behind=203, ahead=0`) | **Keep** — Named release candidate milestone anchor |
| `m1/foundation` | `2b9f6e6` | 2026-09-30 | Base of PR #17–#21 | Merged (`behind=202, ahead=0`) | **Keep** — Historical milestone integration base |

## Unmerged Branches Requiring Inspection / Decision (Retained — Do Not Auto-Delete)

| Branch | Head SHA | Last Commit Date | Associated PR | Ahead / Behind | Action / Rationale |
|---|---|---|---|---|---|
| `feat/final-integration` | `7e87e9d` | 2026-09-26 | None | `+4 / -253` | **Retain** — Contains 4 unmerged Sept 26 M1 recovery commits (`5b4a28a`, `773aa0a`, `9218f0b`, `7e87e9d`); verify before pruning |
| `feat/m1-final-integration` | `67390ba` | 2026-09-23 | None | `+7 / -264` | **Retain** — Contains 7 unmerged Sept 23 commits (`request-ID` tests, M1 UI polish, `AGENTS.md`); verify before pruning |
| `feat/m3-reconciliation-integrity-console` | `171806a` | 2026-09-24 | PR #4, #5 (Closed) | `+2 / -265` | **Retain / Human decision** — Unmerged M2+M3-4 merge commit (`171806a`) + `7736a1a` |
| `feat/m3/m3-4-participant-boundary` | `7736a1a` | 2026-09-21 | PR #6 (Closed) | `+1 / -302` | **Retain / Human decision** — 1 commit (`docs: document M3-4 participant boundary`), superceded in later M3 merges |

## Merged Historical Branches Safely Pruned (`origin`)

All 30 branches below were verified **100% merged (`ahead=0`, `merged=True`)** into `origin/release/transactx-v2`, had zero open PRs, and zero Vercel/Render deployment references:

| Branch | Head SHA | Last Commit Date | Closed PR(s) |
|---|---|---|---|
| `chore/m2-final-acceptance` | `0275932` | 2026-09-21 | PR #15 |
| `codex/experience-v3` | `81518ca` | 2026-10-20 | PR #28, #29, #30, #31 |
| `codex/render-neon-demo` | `426436d` | 2026-10-18 | PR #27 |
| `codex/v2-deployment-onboarding` | `fc4719b` | 2026-10-18 | PR #26 |
| `codex/v2-final-completion` | `0ebe033` | 2026-10-17 | — |
| `feat/bank-b-multibank` | `338ac0a` | 2026-09-19 | — |
| `feat/m1-customer-frontend` | `a3bf198` | 2026-09-19 | — |
| `feat/m2-0-acceptance-closure` | `eec2d42` | 2026-09-20 | PR #1 |
| `feat/m2-1-offline-foundation` | `8266302` | 2026-09-20 | PR #2 |
| `feat/m2-2-safe-offline-replay` | `33948d9` | 2026-09-20 | PR #3 |
| `feat/m2-3-health-monitor` | `163e81b` | 2026-09-20 | PR #7 |
| `feat/m2-4-routing` | `30c1cdb` | 2026-09-21 | PR #8 |
| `feat/m2-5-circuit-breaker` | `ef183b9` | 2026-09-21 | PR #9 |
| `feat/m2-6-chaos-controller` | `0b9faa8` | 2026-09-21 | PR #11 |
| `feat/m2-7-merchant-product` | `5aa7a41` | 2026-09-21 | PR #12 |
| `feat/m2-8-resilience-experiments` | `a255e07` | 2026-09-21 | PR #13 |
| `feat/m2-resilience-offline-merchant` | `ee73e8d` | 2026-09-21 | Base for M2 PRs |
| `feat/m3-8-merkle-console` | `c6bcc43` | 2026-09-28 | PR #18 |
| `feat/m3-final-acceptance` | `cee29e9` | 2026-09-29 | PR #19, #20 |
| `feat/m3-final-integration` | `297614f` | 2026-09-28 | PR #17 |
| `feat/m3/m3-0-test-integrity` | `fe9cfd1` | 2026-09-20 | — |
| `feat/m3/m3-1-canonical-reconciliation` | `8a00c19` | 2026-09-20 | — |
| `feat/m3/m3-2-merkle-bucket-engine` | `15f7b90` | 2026-09-20 | — |
| `feat/m3/m3-3-incremental-maintenance` | `4f1b762` | 2026-09-20 | — |
| `feat/merkle-reconciliation` | `338ac0a` | 2026-09-19 | — |
| `fix/m2-8-evidence-repair` | `7c6de1f` | 2026-09-21 | PR #16 |
| `v2/integration-m1-m2-m3` | `0ebe033` | 2026-10-17 | PR #25 |
| `v2/m1-product-delivery` | `bc7c167` | 2026-10-13 | PR #22 |
| `v2/m2-reliability-platform` | `e61ebd0` | 2026-10-14 | PR #24 |
| `v2/m3-investigation-analytics` | `15efc94` | 2026-10-13 | PR #23 |

## Branch Naming Convention Going Forward

```text
feat/<short-kebab-case-description>
fix/<short-kebab-case-description>
refactor/<short-kebab-case-description>
docs/<short-kebab-case-description>
test/<short-kebab-case-description>
chore/<short-kebab-case-description>
hotfix/<short-kebab-case-description>
release/<version>
```
