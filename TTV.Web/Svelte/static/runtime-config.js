/*
 * Runtime configuration for the SPA.
 *
 * This file is deliberately NOT part of the bundle. It is a plain (non-module) script loaded from
 * app.html, which means the browser runs it to completion before any module in the application
 * evaluates — so src/lib/config.js can read it synchronously, and the ~30 modules that import
 * `config` need no change.
 *
 * The point of it is that these values can be changed **without a rebuild or a redeploy**. In the
 * container this file is bind-mounted over the copy baked into the image (see
 * deploy/www-runtime-config.js.example), so changing an announcement is: edit the file on the host,
 * refresh the browser. nginx serves it `Cache-Control: no-cache` for exactly that reason.
 *
 * Anything set here overrides the build-time PUBLIC_* value from .env. An empty string means
 * "leave the built-in value alone", which is why the copy shipped in the image sets nothing.
 * Everything here is public by definition — it is served to every visitor. No secrets.
 */
window.__TTV_CONFIG__ = {};
