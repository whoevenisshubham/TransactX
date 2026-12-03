# Direct Dependency Inventory

Verified against actual import graphs on branch `chore/repository-professionalisation`.

---

## Frontend (`frontend/package.json`)

### Runtime Dependencies (15)

| Package | Version | Purpose & Verified Usage | Decision |
|---|---|---|---|
| `@fontsource-variable/dm-sans` | `^5.3.0` | Self-hosted legacy DM Sans font (`src/design/experience.css`) | Retain while legacy CSS classes exist |
| `@fontsource-variable/inter` | `^5.3.0` | Primary sans-serif UI font (`src/styles/globals.css`) | Keep |
| `@fontsource/jetbrains-mono` | `^5.3.0` | Primary monospace tabular numeric font (`src/styles/globals.css`) | Keep |
| `@fontsource/space-grotesk` | `^5.3.0` | Primary display/heading font (`src/styles/globals.css`) | Keep |
| `@radix-ui/react-dialog` | `^1.3.1` | Accessible modal/drawer primitives (`src/components/ui/{dialog,drawer}.tsx`) | Keep (used in `/design-system`) |
| `@radix-ui/react-slot` | `^1.5.0` | Polymorphic slot composition (`src/components/ui/button.tsx` — used in `AuthPage`, `DemoPage`, `GoogleCallbackPage`) | Keep |
| `@radix-ui/react-tabs` | `^1.2.1` | Accessible tab primitive (`src/components/ui/tabs.tsx` in `/design-system`) | Keep (used in `/design-system`) |
| `@radix-ui/react-tooltip` | `^1.4.1` | Accessible tooltip primitive (`src/components/ui/tooltip.tsx` in `/design-system`) | Keep (used in `/design-system`) |
| `lucide-react` | `^1.76.0` | UI icon system (22+ files across `features/*`, `components/*`, `showcase/*`) | Keep |
| `motion` | `^14.14.0` | Hardware-accelerated motion & `useReducedMotion` (`16` files across shells and public site) | Keep |
| `qrcode` | `1.5.4` | Local ISO-18004 SVG QR encoder (`src/qr.ts`) | Keep |
| `react` | `19.3.0` | Core UI runtime (`74` files) | Keep |
| `react-dom` | `19.3.0` | DOM mounting & portals (`src/main.tsx`, `BlueprintExplorerModal.tsx`) | Keep |
| `react-router-dom` | `^7.18.6` | Router provider (`src/main.tsx`) and `useLocation()` (`src/components/layout/RootLayout.tsx`) | Keep |
| `sonner` | `^2.0.8` | Toast notifications (`13` files + `src/main.tsx`) | Keep |

**Removed unused runtime dependencies:**
- `@radix-ui/react-dropdown-menu` — 0 imports across `src/`, `browser/`, `scripts/` (removed in `467adde`).
- `@tanstack/react-query` — `QueryClientProvider` mounted in `src/main.tsx`, 0 hooks (`useQuery`/`useMutation`/`useQueryClient`) used anywhere (removed in `e4a191b`, shrinking `index` chunk by ~25 kB minified / ~7.1 kB gzipped).

**Moved to `devDependencies` (in `e4a191b`):**
- `@vitejs/plugin-react` (`6.1.1`), `typescript` (`7.0.2`), `vite` (`^8.3.8`) — build/dev tooling only.

### Development Dependencies (16)

| Package | Version | Purpose |
|---|---|---|
| `@axe-core/playwright` | `4.13.0` | Automated WCAG/a11y checks in 14 Playwright test specs |
| `@playwright/test` | `1.64.0` | Browser E2E, fixture, and offline-shell test runner |
| `@tailwindcss/vite` | `^4.3.5` | Tailwind CSS v4 Vite integration (`vite.config.ts`) |
| `@types/node` | `26.6.2` | Type definitions for Node test runner & Vite config |
| `@types/qrcode` | `1.5.6` | Type definitions for `qrcode` |
| `@types/react` | `19.3.0` | React JSX type definitions |
| `@types/react-dom` | `19.3.0` | React DOM type definitions |
| `@vitejs/plugin-react` | `6.1.1` | Vite React transform plugin |
| `fake-indexeddb` | `6.2.5` | IndexedDB polyfill for Node unit/offline-experiment suites |
| `jsqr` | `1.4.0` | QR decoding verification inside `src/qr.test.ts` & `browser/merchant.fixture.spec.ts` |
| `oxlint` | `^1.96.0` | Fast AST linter with TypeScript 7, React, React Hooks, JSX-a11y, and import plugins |
| `prettier` | `^3.10.1` | Consistent formatting verification (`format:check`) and formatting (`format`) |
| `tailwindcss` | `^4.3.5` | Utility CSS engine (`src/styles/globals.css`) |
| `tsx` | `4.23.15` | TypeScript execution for `node --test` unit suites |
| `typescript` | `7.0.2` | Native TS 7 compiler & `tsc -b` typechecking |
| `vite` | `^8.3.8` | Frontend bundler & preview server |

---

## Backend (`backend/go.mod`, Go 1.27.4)

| Module | Version | Direct Usage | Decision |
|---|---|---|---|
| `github.com/coreos/go-oidc/v3` | `v3.21.0` | `internal/auth/google_provider.go` (Google OIDC verification) | Keep |
| `github.com/go-jose/go-jose/v4` | `v4.1.4` | `internal/auth/google_provider_test.go` (JWKS test signing; indirect dep of `go-oidc/v3`) | Keep |
| `github.com/golang-jwt/jwt/v5` | `v5.3.1` | `internal/auth/jwt.go` (HMAC JWT issuance/validation) | Keep |
| `github.com/google/uuid` | `v1.6.0` | All domain IDs, deterministic SHA1 operation IDs | Keep |
| `github.com/jackc/pgx/v5` | `v5.9.2` | All PostgreSQL repositories & `pgxpool` connection pooling | Keep |
| `go.opentelemetry.io/otel` | `v1.47.0` | `internal/telemetry/{links,middleware,provider}.go` | Keep |
| `go.opentelemetry.io/otel/sdk` | `v1.47.0` | `internal/telemetry/{exporter,provider}.go` | Keep |
| `go.opentelemetry.io/otel/trace` | `v1.47.0` | `internal/telemetry/{links,logger,middleware,provider}.go` | Keep |
| `golang.org/x/crypto` | `v0.59.0` | `internal/auth/password.go` (Argon2id hashing) | Keep |
| `golang.org/x/oauth2` | `v0.37.0` | `internal/auth/google_provider.go` (OAuth2 PKCE token exchange) | Keep |

`govulncheck ./...` verified **0 vulnerabilities** across all dependencies.
