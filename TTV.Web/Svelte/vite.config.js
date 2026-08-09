import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vitest/config';
import fs from 'node:fs';

// The dev server needs HTTPS for the OIDC redirect to work, and the key pair is generated per
// machine with mkcert (see README) — so it is legitimately absent in CI and in the container
// build. Read it only if it is actually there.
//
// This used to be an unconditional readFileSync in the exported config object, which meant the
// config threw before Vite had done anything at all, and `npm run build` and `vitest` failed on
// a missing dev-only certificate just as loudly as `npm run dev` did. Paths resolve against the
// process CWD, so these still assume npm scripts are run from TTV.Web/Svelte.
function readDevCertificate() {
  const key = './cert/key.pem';
  const cert = './cert/cert.pem';

  if (!fs.existsSync(key) || !fs.existsSync(cert)) {
    return undefined;
  }

  return { key: fs.readFileSync(key), cert: fs.readFileSync(cert) };
}

export default defineConfig(({ command }) => {
  const https = readDevCertificate();

  // Only worth saying for `vite dev`. Falling back to plain HTTP is not a broken dev server, but
  // every OIDC redirect to https://localhost:5001 will fail in a way that does not point here.
  if (command === 'serve' && !https) {
    console.warn(
      '[ttv] No ./cert/key.pem and ./cert/cert.pem — starting the dev server over HTTP. ' +
        'OIDC sign-in will not work. Generate the pair with the mkcert command in README.md.'
    );
  }

  return {
    plugins: [sveltekit()],
    test: {
      include: ['src/**/*.{test,spec}.{js,ts}']
    },
    server: {
      https,
      proxy: {}
    }
  };
});
