import { env } from '$env/dynamic/public';
import { WebStorageStateStore } from 'oidc-client';

/**
 * Runtime configuration, set by `/runtime-config.js` — a classic <script> tag in app.html, so it
 * has already executed by the time this module evaluates. See static/runtime-config.js.
 *
 * `?? {}` rather than a hard requirement: a missing or malformed file falls back to the values
 * baked in at build time instead of taking the site down.
 */
const runtime = window.__TTV_CONFIG__ ?? {};

/**
 * Runtime value first, build-time value second, literal fallback last.
 *
 * `||` throughout, not `??`: an empty string counts as unset. Both the runtime template and an
 * unset Docker build arg produce `''` rather than `undefined`, so treating blank as "not set" is
 * what lets the template list every key for documentation without blanking out the ones it does
 * not mean to change.
 *
 * `keyof typeof env` rather than `string`: SvelteKit generates a typed `env` from the keys in
 * `.env`, so this keeps every caller's result a plain `string` — widening it to `string |
 * undefined` here quietly adds errors in `Announcement.svelte` and `api.js`.
 *
 * @param {keyof typeof env} key
 * @param {string} [fallback]
 * @returns {string}
 */
function setting(key, fallback = '') {
  return runtime[key] || env[key] || fallback;
}

export const config = {
  api: {
    baseUrl: setting('PUBLIC_API_BASEURL')
  },
  oidc: {
    authority: setting('PUBLIC_OIDC_AUTHORITY'),
    client_id: 'ttv_web_frontend',
    redirect_uri: `${window.location.origin}/authentication/login-callback`,
    response_type: 'code',
    scope: 'openid profile email role ttv_web_api',
    post_logout_redirect_uri: `${window.location.origin}/authentication/logout-callback`,
    automaticSilentRenew: true,
    silent_redirect_uri: `${window.location.origin}/authentication/silent-renew.html`,
    userStore: new WebStorageStateStore({ store: window.localStorage })
  },
  contactInfo: {
    phoneNumber: '+27 66 444 5850',
    supportEmail: 'support@teslatuitionvideos.co.za',
    address: '158 Milner Avenue, Franklin Roosevelt Park, Johannesburg 2194, South Africa'
  },
  bankAccount: {
    bankName: setting('PUBLIC_BANKACCOUNT_BANKNAME'),
    accountNumber: setting('PUBLIC_BANKACCOUNT_ACCOUNTNUMBER'),
    branchCode: setting('PUBLIC_BANKACCOUNT_BRANCHCODE')
  },
  payfast: {
    // Defaulted to the live host rather than left blank: production is the case that has to be
    // right without anyone remembering to configure it, and the sandbox is the deliberate opt-in.
    engineUrl: setting('PUBLIC_PAYFAST_ENGINE_URL', 'https://www.payfast.co.za/onsite/engine.js')
  },
  announcement: {
    active: setting('PUBLIC_ANNOUNCEMENT_ACTIVE') === 'true',
    id: setting('PUBLIC_ANNOUNCEMENT_ID'),
    title: setting('PUBLIC_ANNOUNCEMENT_TITLE'),
    message: setting('PUBLIC_ANNOUNCEMENT_MESSAGE'),
    endDate: setting('PUBLIC_ANNOUNCEMENT_ENDDATE')
  },
  isTestEnvironment: setting('PUBLIC_ISTESTENVIRONMENT') === 'true'
};

export const defaultErrorMessage = 'Something went wrong. Please refresh the page or try again.';
export const defaultPageSize = 12;
