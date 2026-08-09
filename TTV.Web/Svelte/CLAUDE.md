# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is a SvelteKit e-learning platform for Tesla Tuition Videos (TTV), an educational service providing video lessons primarily for chemistry and science subjects. The application supports user authentication, course management, shopping cart functionality, payment processing, and administrative features.

## Development Commands

```bash
# Development — port 5173 is mandatory (seeded OIDC redirect URIs + backend CORS)
npm run dev -- --port 5173 --strictPort
npm run dev -- --open    # Start dev server and open browser

# Building
npm run build            # Production build
npm run build:uat        # UAT environment build
npm run build:prod       # Production environment build
npm run preview          # Preview production build

# Quality Assurance
npm run lint             # Run prettier and eslint checks
npm run format           # Format code with prettier
npm run check            # svelte-kit sync + svelte-check against jsconfig.json
npm run check:watch      # Run type checking in watch mode
npm run test             # Run vitest (watch mode; `npx vitest run` for one-shot)
```

`npm run check` reports 23 pre-existing errors — that's the baseline, not a regression.

## Architecture Overview

### Core Structure

- **SvelteKit 2** with static adapter (SPA: `ssr = false`, `fallback: index.html`)
- **Svelte 5 runtime, legacy (non-runes) syntax throughout** — `export let`, `$:` and `<slot>`
  everywhere, zero runes. Don't introduce `$state`/`$props`/`$derived` into existing components
- **JavaScript with JSDoc types**, not TypeScript — no `.ts` sources, only `.d.ts` declarations
- **Component-based architecture** with shared components in `src/components/`
- **Route-based pages** in `src/routes/` following SvelteKit conventions
- **Centralized API layer** via `src/lib/api.js` with authentication handling
- **Type definitions** in `src/lib/types.d.ts` covering all domain entities

### Authentication

- Uses **OIDC/OAuth2** via the deprecated `oidc-client@1.11.5` — _not_ `oidc-client-ts`, which has
  a different API. A vendored copy at `static/lib/oidc-client/` backs silent renew
- Managed through `src/lib/auth.js` with reactive stores
- Automatic token handling in API requests
- Silent token renewal and callback handling

### State Management

- **Svelte stores** for component state (no external state library)
- Store patterns defined in component-specific `.js` files (e.g., `learning-path.js`)
- Authentication state centralized in `authStore`

### Key Architectural Patterns

#### Component Organization

- **Feature-based folders**: Components grouped by functionality (`Admin/`, `LearningPath/`
  (singular), `Checkout/`, `ShoppingCart/`, `NavMenu/`, etc.)
- **Common components**: Reusable UI elements in `components/common/`
- **Layout components**: Navigation and structure in `NavMenu/`, `AppFooter.svelte`

#### API Integration

- Centralized `api.js` provides HTTP methods (get, post, put, delete)
- Automatic Bearer token injection for authenticated requests
- Base URL configuration via environment variables

#### Type System

- JSDoc annotations over plain JavaScript, checked with `checkJs` + `strict` via `jsconfig.json`
- Ambient `.d.ts` declarations for all domain entities in `src/lib/types.d.ts`
- Store state types for predictable state management
- External library type declarations (oidc-client, payfast)

## Configuration

### Environment Variables

The app uses public environment variables prefixed with `PUBLIC_`:

- `PUBLIC_API_BASEURL` - Backend API base URL
- `PUBLIC_OIDC_AUTHORITY` - Identity provider authority
- `PUBLIC_PAYFAST_ENGINE_URL` - Payfast onsite engine (sandbox vs live)
- `PUBLIC_BANKACCOUNT_*` - Bank transfer payment details
- `PUBLIC_ANNOUNCEMENT_*` - Site-wide announcements
- `PUBLIC_ISTESTENVIRONMENT` - Test environment flag

These are **build-time defaults**, not the final word. Every one of them can be overridden at run
time — see below.

### Runtime configuration (`static/runtime-config.js`)

`src/app.html` loads `/runtime-config.js` as a **classic** `<script>`, which sets
`window.__TTV_CONFIG__`. `src/lib/config.js` prefers those values over the build-time `PUBLIC_*`
ones, treating an empty string as "not set".

The ordering is the mechanism, and it is not incidental: classic scripts execute during parsing
while module scripts are deferred, so `window.__TTV_CONFIG__` is guaranteed to exist before any
module evaluates. That is what keeps `config` a **synchronous** import — `auth.js` builds its
`UserManager` from `config.oidc` at module scope, and roughly thirty modules import it, so a
`fetch()`-based config would have forced all of them async.

In production the _directory_ holding this file is bind-mounted into the www container and nginx
serves it `no-cache`, so changing a site announcement is: edit the file on the host, refresh the
browser. No rebuild, no redeploy, no restart. It replaces the old practice of hand-editing
`_app/env.js` in the deployed output, which a `read_only` container makes impossible.

Two things that bite:

- **Mount the directory, never the file.** A single-file bind mount binds an inode, and vim,
  VS Code and `sed -i` all save by writing a new file and renaming over the old one — the container
  then serves the pre-edit content forever.
- **`PUBLIC_ANNOUNCEMENT_ENDDATE` must be a real date even when the banner is off.**
  `Announcement.svelte` evaluates `new Date(endDate) >= new Date()`; a blank string is an Invalid
  Date, which compares false, so the banner never appears however `ACTIVE` is set.

### Payfast onsite engine

Loaded **on demand** by `src/components/Checkout/checkout.js`, not from a `<script>` tag in
`app.html`. `loadPayfastEngine()` injects it from `config.payfast.engineUrl` and caches the
promise, so the sandbox/live host is configuration rather than a manual edit of built output, and
visitors who never reach checkout never load a third-party script. A future CSP must allow both
`www.payfast.co.za` and `sandbox.payfast.co.za`.

### Key Configuration Files

- **svelte.config.js**: Adapter configuration, aliases (`$components` → `src/components`)
- **vite.config.js**: HTTPS dev server with local certificates, plus the vitest config
- **eslint.config.js**: ESLint 10 flat config with Svelte and Prettier integration. Note `@eslint/js`
  must stay an explicit devDependency — ESLint 10 no longer exposes it transitively
- **jsconfig.json**: `checkJs`/`strict`; extends `.svelte-kit/tsconfig.json`, which only exists
  after `svelte-kit sync` — the `prepare` script runs that automatically on `npm install`. Also sets
  `allowUmdGlobalAccess` so components can reach the vendored Bootstrap global (see below)
- **.npmrc**: `engine-strict=true`, so transitive engine constraints are hard install errors.
  Node 22.12+ or 24.x is required

### Vendored libraries

`static/lib/` holds libraries loaded by `<link>`/`<script>` tags in `src/app.html` rather than
bundled: Bootswatch 5.2.3 "vapor" (under a `bootstrap/` folder name), Bootstrap Icons 1.10.5,
jQuery slim, and a copy of `oidc-client` for the silent-renew iframe. None of these are npm
dependencies, so they can't be upgraded with npm.

`bootstrap` is reached as a global, and the two tools need telling separately:

- **ESLint** — listed under `languageOptions.globals` in `eslint.config.js`.
- **TypeScript** — comes from the `@types/bootstrap` devDependency, which declares a _UMD_ global.
  TypeScript hides UMD globals from module files (every `.svelte` component counts), so
  `jsconfig.json` sets `"allowUmdGlobalAccess": true`. A `"globals"` key in `jsconfig.json` does
  **not** work — it is not a TypeScript option and is silently ignored.

## Domain Model

### Core Entities

- **Lesson**: Video content with pricing, tags, and ownership
- **Order**: Purchase transactions with payment tracking
- **User**: OIDC-authenticated users with roles
- **LearningPath**: Structured curriculum with hierarchical items
- **DiscountVoucher**: Promotional codes with balance tracking

### Business Logic

- **Shopping cart**: Lesson selection with price calculation
- **Payment processing**: Multiple methods (Bank transfer, Payfast, PayPal)
- **Content access**: Ownership-based lesson access control
- **Administrative features**: Order management, discount voucher issuance

## Development Notes

### HTTPS Development

The development server runs with HTTPS using local certificates in the `cert/` directory. This is
required for OIDC authentication flows.

`cert/` is gitignored — generate the pair per machine, keeping the exact filenames, since
`vite.config.js` reads `./cert/key.pem` and `./cert/cert.pem` literally:

```bash
mkcert -key-file cert/key.pem -cert-file cert/cert.pem localhost 127.0.0.1 ::1
```

Two consequences worth knowing:

- The paths resolve against the **process CWD**, so npm scripts must be run from
  `TTV.Web/Svelte/`.
- The read is conditional. Without the pair, `npm run build` and `vitest` work normally and
  `npm run dev` falls back to HTTP with a warning — OIDC sign-in will not work in that state. This
  used to be an unconditional `readFileSync` in the top-level exported config, which meant a
  missing dev-only certificate failed _every_ Vite invocation.

### Component Aliases

Use `$components` alias instead of relative imports:

```javascript
import LessonCard from '$components/common/LessonCard.svelte';
```

### API Error Handling

All API responses follow the `Result<T>` or `ResultOf<T>` pattern with `isSuccess` and `message` fields for consistent error handling.

### State Management Pattern

Components typically follow this pattern:

1. Import component-specific store (e.g., `learningPathsStore`)
2. Use reactive statements for side effects
3. Call store actions for data mutations
4. Handle loading and error states consistently
