# UAT stack

A second, isolated instance of the production stack on the Windows host, fronted by a `uat.*` site
in IIS/ARR. It exists mainly to exercise **Payfast**, which the §6.1 dress rehearsal cannot: the
ITN is an inbound POST from Payfast's servers, so it needs a real, internet-reachable endpoint.

```bash
docker compose --env-file .env.uat \
  -f docker-compose.prod.yml -f docker-compose.uat.yml up -d
```

An overlay on `docker-compose.prod.yml`, never a replacement, so UAT tests the file that ships.

**Blocked on plan §5.3** — IIS is not configured yet. Everything below the "Containers" section
needs the production site working first, because the UAT site copies its structure.

## What is isolated, and what is shared

The overlay renames every resource the two stacks would otherwise fight over. All of these are
explicitly named in the production file, so all of them would collide:

| | Production | UAT |
|---|---|---|
| Compose project | `ttv` | `ttv-uat` |
| Containers | `ttv-api`, `ttv-auth`, `ttv-www`, `ttv-sqlserver-prod` | `ttv-uat-*` |
| Networks | `ttv-edge` 172.28.0.0/24, `ttv-data` 172.28.1.0/24 | `ttv-uat-edge` 172.29.0.0/24, `ttv-uat-data` 172.29.1.0/24 |
| Database volume | `ttv-mssql-data` | `ttv-uat-mssql-data` |
| Key ring volume | `ttv-dataprotection` | `ttv-uat-dataprotection` |
| Ports | 5001 / 5002 / 5173 | 6001 / 6002 / 6173 |
| App config | `deploy/*.env` | `deploy/uat/*.env` |

**Deliberately shared**: the media and documents libraries. Both stacks mount them `:ro`, so one
copy serves both and UAT cannot disturb 75 GB of content.

**Deliberately not shared**: logs, backups, the Data Protection certificate, and the key ring.
The key ring matters most — both hosts call `SetApplicationName("TTV")`, which is exactly what
makes a ring interoperable, so a shared volume would let the UAT containers unprotect production's
persisted grants and Duende's signing key. Give UAT its own `.pfx` too, or the separate volume
buys nothing.

## Containers

Copy the four production examples and edit:

```bash
mkdir -p deploy/uat
for f in sql api auth dbdeploy; do cp deploy/$f.env.example deploy/uat/$f.env; done
chmod 600 deploy/uat/*.env
cp .env.uat.example .env.uat && chmod 600 .env.uat
```

Then change **at minimum** these, per file:

| Key | Why |
|---|---|
| `ConnectionStrings__*` (all files) | UAT's own SQL container, its own SA password |
| `MSSQL_SA_PASSWORD` (`sql.env`) | must differ from production's |
| `ForwardedHeaders__KnownNetworks__0` | `172.29.0.0/24`, not 172.28 — see below |
| `Cors__AllowedOrigins__0` | the UAT www origin |
| `IdentityServer__Authority` / `__Audience` (`api.env`) | the UAT auth origin |
| `DataProtection__CertificatePassword` | matches UAT's own `.pfx`, and must match between `api.env` and `auth.env` |
| `IdentityServerSettings__Clients__0__ClientId` (`auth.env`) | keep it — see `auth.env.example` |
| `SystemSettings__IsTestEnvironment` | `true` for UAT, so mail is prefixed `[Test]` |
| `SystemSettings__PayfastSettings__*` | sandbox — see below |

`ForwardedHeaders__KnownNetworks__0` is the one that fails silently. Copy production's
`172.28.0.0/24` across and the `X-Forwarded-*` headers are simply ignored; the only symptom is
IdentityServer advertising `http://` URLs in its discovery document, which surfaces much later as
a broken sign-in.

The SPA image is shared with production, retargeted by `runtime-config.js` — point
`TTV_WWW_CONFIG_PATH` at a **UAT-specific copy**, or the UAT front end will call production's API.

Redirect URIs live in the database, so seed or restore, then point the client at the UAT origin the
way `deploy/rehearsal/setup.sh` does with `redirect-uris.sql`.

## Payfast — sandbox

Sandbox credentials are public and fixed:

```
SystemSettings__PayfastSettings__MerchantId=10000100
SystemSettings__PayfastSettings__MerchantKey=46f0cd694581a
SystemSettings__PayfastSettings__PayfastUrl=https://sandbox.payfast.co.za/onsite/process
SystemSettings__PayfastSettings__PayfastValidationUrl=https://sandbox.payfast.co.za/eng/query/validate
SystemSettings__PayfastSettings__ReturnUrl=https://uat-www.<domain>/order-complete
SystemSettings__PayfastSettings__CancelUrl=https://uat-www.<domain>/payment-cancel
SystemSettings__PayfastSettings__NotifyUrl=https://uat-api.<domain>/payments/confirm-payfast
```

The passphrase must match whatever is set on the sandbox account — blank if none is configured.
A mismatch fails at **Check 1**, the signature, with a clear message.

`ReturnUrl` and `CancelUrl` are **base paths, not complete URLs** — `PayfastPaymentProcessor`
appends `/{orderId}` to each. No trailing slash. `NotifyUrl` is used verbatim and must be the
public API origin reachable from Payfast's servers, never the container's internal address.

Keep all four `AllowedHosts` entries. Sandbox ITNs arrive with `pf_host` = `sandbox.payfast.co.za`;
live traffic uses `www`, `w1w` and `w2w`.

The SPA's CSP must allow **both** `www.payfast.co.za` and `sandbox.payfast.co.za`, since the onsite
engine is loaded from whichever `PUBLIC_PAYFAST_ENGINE_URL` names. This is still open — plan §5.

## IIS / ARR — the Referer requirement

Mirror the production site's rules for the three `uat.*` bindings, pointing at 6001 / 6002 / 6173.
One rule beyond the production set matters:

**The ITN handler derives `pf_host` from the `Referer` header** —
`PaymentsController.cs:50` does `new Uri(Request.Headers[Referer].ToString()).Host` and checks the
result against `AllowedHosts`. So ARR must pass `Referer` through to the API untouched.

If any hop strips it, `new Uri("")` throws, the handler logs `Could not confirm Payfast payment`
and returns **200 anyway** — deliberately, so Payfast stops retrying. The customer is charged and
the order never completes, with that single log line as the only trace. Verify the header arrives
before trusting a failed payment test, and treat `Could not confirm Payfast payment` in the API log
as the signature of this specific fault.

Everything else in the ITN path is proxy-agnostic: the signature, the amount check, and the
server-side callback to `PayfastValidationUrl` all depend on the payload rather than the network
path, so the reverse proxy cannot break them.

## Verification

- [ ] Both stacks up simultaneously: `docker ps` shows `ttv-*` and `ttv-uat-*`, no restart loops.
- [ ] `docker volume ls` shows `ttv-dataprotection` **and** `ttv-uat-dataprotection` as separate volumes.
- [ ] UAT discovery document advertises `https://uat-auth.<domain>`, not `http://` and not `auth:8080`.
- [ ] Sign in on UAT, then confirm the production session is untouched — separate key rings mean
      the two must not affect each other.
- [ ] Payfast sandbox: cart → checkout → pay → **ITN received**. Check the API log for
      `ConfirmPaymentPayfast payment ... status COMPLETE`, and the order moves to Complete.
- [ ] Deliberately break it once: an ITN with a wrong signature must be rejected at Check 1 and the
      order must stay unpaid. A payment flow that cannot fail has not been tested.
- [ ] Log files appear under UAT's own `TTV_LOGS_PATH`, not production's.

## Teardown

```bash
docker compose --env-file .env.uat -f docker-compose.prod.yml -f docker-compose.uat.yml down
```

Add `-v` only when the UAT database and key ring are genuinely disposable. It removes
`ttv-uat-mssql-data` and `ttv-uat-dataprotection` — and because the project name differs, it
cannot touch production's, which is the entire point of the `name:` override.
