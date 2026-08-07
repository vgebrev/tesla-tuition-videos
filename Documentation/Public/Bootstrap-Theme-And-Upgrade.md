# Bootstrap, the custom Vapor theme, and the upgrade plan

TTV's frontend styling is a customised [Bootswatch](https://bootswatch.com) *Vapor* theme, and
Bootstrap's JavaScript is loaded as a browser global rather than as an npm dependency. This document
records how the theme is built so it is reproducible, and the plan for moving Bootstrap onto npm.

> **Written:** 2026-08-07 · **Status:** planned, not started — nothing here has been applied to the
> repository.
>
> Verified against Bootstrap **5.2.3**, Bootswatch **5.2.3** (Vapor), `@types/bootstrap` **5.2.11**,
> TypeScript **5.9.3**, Svelte **5.56.8**, SvelteKit **2.70.2**, Vite **8.2.0**. If those no longer
> match `TTV.Web/Svelte/package.json`, treat the details below as needing re-checking — particularly
> §3, which depends on TypeScript version behaviour.

---

## 1. Current state

Everything Bootstrap-related is vendored under `TTV.Web/Svelte/static/lib/` and loaded by
`<link>`/`<script>` tags in `src/app.html`. None of it is an npm dependency, so none of it can be
upgraded with npm.

| Asset | What it actually is |
|---|---|
| `static/lib/bootstrap/dist/js/bootstrap.bundle.min.js` | **Stock Bootstrap 5.2.3.** Contains no Bootswatch code |
| `static/lib/bootstrap/dist/css/bootstrap.min.css` | **Bootswatch 5.2.3 "vapor", customised** — see §2 |
| `static/lib/bootstrap-icons/` | Bootstrap Icons 1.10.5 |
| `static/lib/jquery/dist/jquery.slim.min.js` | jQuery slim — **loaded but referenced nowhere in `src/`** |

The distinction in the first two rows is the important one: **the theming is CSS-only.** The
JavaScript is unmodified upstream Bootstrap, so it can be replaced by the npm package with no visual
change whatsoever.

`@types/bootstrap` *is* an npm devDependency, used only for type-checking. Four components reach for
the `bootstrap` global:

- `src/components/common/Drawer.svelte` — `Offcanvas`
- `src/components/common/Modal.svelte` — `Modal`
- `src/components/common/Popover.svelte` — `Popover`, `Tooltip.PopoverPlacement`
- `src/components/LandingPage/Testimonials.svelte` — `Carousel`

Because the global comes from a `<script>` tag, `jsconfig.json` sets `allowUmdGlobalAccess: true` so
TypeScript will let module files (every `.svelte` component) see it.

---

## 2. The custom Vapor theme

The theme is built from a **local clone of the Bootswatch repository** (branch `v5`, at the 5.2.3
release), with the Vapor sources edited in place and rebuilt with Grunt. The build output is then
copied into `static/lib/bootstrap/dist/`.

> ⚠️ **The customisation is not currently in version control.** It exists only as uncommitted
> working-tree changes in that local clone. The TTV repository contains the compiled CSS and nothing
> else. Recovering the theme from minified CSS is possible for the colours but *loses intent* — see
> the note at the end of this section. **Committing these two SCSS files should be the first step of
> any upgrade work.**

### 2.1 `dist/vapor/_variables.scss`

Three new named colours are introduced, and the palette is re-pointed through them — replacing
Vapor's purple/magenta with teal and dark blue:

```scss
// new named colours
$blue-dark:       #052d40;
$blue-extra-dark: #050a0d;
$blue-light:      #1ba7b7;

// palette re-point           // upstream Vapor value
$gray-900:            #051a26;      // #170229
$primary:             $blue-light;  // $purple  (#6f42c1)
$secondary:           $blue-dark;   // $pink    (#ea39b8)
$light:               $blue-light;  // #44d9e8
$body-bg:             $blue-extra-dark; // #1a0933
$body-color:          $blue-light;  // $cyan    (#32fbe2)
$component-active-bg: $primary;     // $pink

// typography — "Open Sans" prepended to the existing stack
$font-family-sans-serif: "Open Sans", Lato, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
                         "Helvetica Neue", Arial, sans-serif, "Apple Color Emoji", "Segoe UI Emoji",
                         "Segoe UI Symbol";

// form controls
$input-bg:                     lighten($body-bg, 20%);  // upstream: 10%
$input-disabled-bg:            lighten($body-bg, 10%);  // upstream: 5%
$form-select-indicator-color:  $blue-light;             // new
$form-range-thumb-disabled-bg: $blue-dark;              // $purple
$list-group-hover-bg:          $secondary;              // $pink
```

### 2.2 `dist/vapor/_bootswatch.scss`

```scss
// web font: Open Sans instead of Lato
$web-font-path: "https://fonts.googleapis.com/css2?family=Open+Sans:wght@400;700&display=swap";
```

and **one deletion** — Vapor's signature gradient is removed from `body`:

```scss
// DELETED from the body { } rule:
background-image: linear-gradient(shade-color($body-bg, 10%) 0%, $body-bg 7%, $body-bg 80%,
                                  shade-color(#173e98, 50%) 100%);
```

### 2.3 `Gruntfile.js`

`SWATCHES` is reduced to `vapor` alone, with the other 25 themes commented out. This only speeds up
the build; it is not a theme change, but replicate it or the build takes far longer than needed.

> **Why the SCSS matters and the compiled CSS does not.** A handful of variables fan out into ~300
> hunks of compiled CSS, so the built file looks heavily modified while the actual intent is ~31
> lines. More importantly, two kinds of change are effectively invisible in compiled output: the
> `lighten()` percentages (they appear only as final colour values) and the **deleted** gradient
> (absence is not something a diff draws attention to). Rebuilding from the SCSS above is reliable;
> reverse-engineering from CSS is not.

### 2.4 Rebuilding

```bash
# in the Bootswatch clone, on the v5 branch
npm install
npx grunt swatch:vapor   # build just Vapor, regardless of the SWATCHES list
# or: npm run build      # runs `grunt swatch` over SWATCHES — equivalent here, since §2.3 trims
#                        # that list to vapor alone
```

Both write **two** copies: `dist/vapor/` and `docs/5/vapor/`. Only `dist/` is the source for TTV, but
expect both to show as modified in the clone.

Then copy `dist/vapor/bootstrap.min.css` (and `bootstrap.css` if wanted) into
`TTV.Web/Svelte/static/lib/bootstrap/dist/css/`.

To confirm a rebuild reproduces the current theme exactly, compare against the committed file:

```bash
cmp <clone>/dist/vapor/bootstrap.min.css \
    TTV.Web/Svelte/static/lib/bootstrap/dist/css/bootstrap.min.css
```

---

## 3. Why this needs to change: TypeScript is blocked

TTV pins TypeScript at **5.9.3** and cannot move, because **TypeScript 6 removed UMD global access**.

Verified with a minimal reproduction — identical project, compiler swapped:

| Compiler | `allowUmdGlobalAccess: true`, `bootstrap` used as a global |
|---|---|
| TypeScript 5.9.3 | compiles clean |
| TypeScript 6.0.3 | `TS2304: Cannot find name 'bootstrap'` |

`allowUmdGlobalAccess` is still *accepted* by TypeScript 6 — it does not raise `TS5023` the way a
genuinely unknown option does — it simply has no effect. There is no warning that it stopped working.

Workarounds were tested and all fail:

- **Declaring the global yourself** collides with `@types/bootstrap`'s own
  `export as namespace bootstrap`: `TS2451: Cannot redeclare block-scoped variable 'bootstrap'`.
- **`"types": []`** to suppress auto-inclusion does not help — the shim must import `bootstrap` to get
  the types, which pulls the declaration back in.
- **`moduleResolution: node10`** is deprecated in TypeScript 6 and stops functioning in 7.

The fix is to stop using the global. **An explicit `import * as bootstrap from 'bootstrap'` with
`@types/bootstrap` compiles clean under both TypeScript 6.0.3 and 7.0.2**, covering value positions
(`bootstrap.Offcanvas.getOrCreateInstance`, `new bootstrap.Carousel`) and namespace type positions
(`bootstrap.Tooltip.PopoverPlacement`, `bootstrap.Popover`) alike. The UMD restriction only ever
applied to reaching for the global.

---

## 4. The plan

Ordered; each step is independently verifiable.

### Step 0 — Get the theme sources into version control

Commit `_variables.scss` and `_bootswatch.scss` (and the `Gruntfile.js` swatch list) somewhere in
this repository. Until this is done, the theme depends on uncommitted changes on one machine.

### Step 1 — Upgrade Bootstrap and Bootswatch to 5.3.x

Re-apply the §2 edits onto Bootswatch 5.3.x's Vapor sources and rebuild. Keep the two version-locked
— the theme CSS is compiled against a specific Bootstrap version, so they must move together.

Bootstrap 5.3 introduces colour modes (`data-bs-theme`), which changes how theme colours are
declared; expect the variable overrides to need review rather than a clean re-apply.

### Step 2 — Bootstrap as an npm dependency

```bash
npm install bootstrap@5.3 @popperjs/core
```

- `bootstrap` requires `@popperjs/core` (peer, `^2.11.6`) and ships **no types of its own**, so
  `@types/bootstrap` stays.
- Add `import * as bootstrap from 'bootstrap';` to the four components in §1.
- **Remove the `<script>` tag from `src/app.html`** or Bootstrap loads twice.
- Remove `allowUmdGlobalAccess` from `jsconfig.json`, and the `bootstrap` global from
  `eslint.config.js`.
- Drop the vendored `static/lib/bootstrap/dist/js/` directory.
- **Remove jQuery** at the same time — Bootstrap 5 does not need it and nothing in `src/` references
  it.

Consider also compiling the theme through Vite (the npm `bootswatch` package ships
`dist/vapor/_variables.scss` and `_bootswatch.scss`; Vite needs the `sass` package). That removes the
dependency on a separate Grunt clone entirely and makes the theme rebuildable by anyone who clones
this repository.

### Step 3 — Unblock TypeScript

With the global gone, TypeScript can move to 6.x. Note the Svelte CLI currently scaffolds new
projects with `typescript@^6`, not 7, so 6.x is the sensible target.

---

## 5. Verification

After each step:

```bash
cd TTV.Web/Svelte
npm run lint
npm run check        # compare against the documented baseline in CLAUDE.md
npx vitest run
npm run build:prod
```

`npm run check` has a known non-zero baseline; treat a change in the count as the signal, not the
count itself.

Visual verification cannot be automated here — there is no e2e suite. Check by hand at minimum: the
landing page carousel, a modal, the nav drawer/offcanvas, a popover, and form controls in both
enabled and disabled states, since §2 alters input backgrounds specifically.
