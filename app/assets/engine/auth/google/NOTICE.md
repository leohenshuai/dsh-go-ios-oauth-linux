# Google OAuth / provider integration

## Scope and provenance

This directory adds Google Gemini CLI and Antigravity without replacing pi-ai 1.5.0.

- Source package: `@mariozechner/pi-ai@0.55.3` (MIT), npm tarball `https://registry.npmjs.org/@mariozechner/pi-ai/-/pi-ai-0.55.3.tgz`.
- Upstream repository: `https://github.com/badlogic/pi-mono`, tag `v0.55.3`.
- `LICENSE` is the verbatim upstream license at that tag (Copyright 2025 Mario Zechner).
- `clients.mjs`: public installed-application OAuth client constants/scopes/redirects from `dist/utils/oauth/google-gemini-cli.js` and `google-antigravity.js`. These are the published MIT application's identifiers, not user tokens or private web-client secrets.
- `models.json`: only the two Google CLI provider entries extracted from `dist/models.generated.js`; static catalog/pricing, not a claim of account-specific model availability.
- `vendor/providers/google-gemini-cli.js`, `google-shared.js`, `transform-messages.js`, `simple-options.js`, `vendor/utils/event-stream.js`, `sanitize-unicode.js`: minimal dependency closure from that release. `vendor/models.js` contains only upstream `calculateCost`.

Modifications to upstream code:

1. Both provider `fetch` calls use per-request `options.fetch`, never a global fetch replacement.
2. `buildBaseOptions` retains that fetch option.
3. Google shared code replaces the SDK-only enum imports with the exact wire string constants actually used by this file. No Google SDK installation is needed.
4. Source map comments removed because their source maps are not vendored; SPDX/source headers added.
5. In-stream Google errors now fail through the existing sanitized error channel. Partial content followed by EOF without a finish reason is not reported as a successful answer and is not automatically replayed. Previously displayed content is retained; normal text/tool completions still require an explicit terminal reason.

The new `oauth.mjs` and `index.mjs` are a focused rewrite around this protocol: independent PKCE verifier/state, strict full redirect validation, cancellable loopback/manual-input race, whole-flow abort/deadline, bounded onboarding polling, sanitized errors, and native pi 1.5 transcript/auth integration. Antigravity's upstream invented fallback project is intentionally NOT retained. A missing discovered project refuses authorization instead of claiming a working account.

## Exports

```js
import {
  createGoogleProviders,
  registerGoogleProviders, // alias: registerGoogleOAuth
} from './google/index.mjs'
```

`createGoogleProviders({hostImport, fetch?, project?})` returns `Promise<Provider[]>` for native pi 1.5.0. It imports only `@earendil-works/pi-ai/utils/transcript` through the host and adapts system sections/tool deltas with the canonical host helpers. Provider OAuth handlers use native `login/refresh/toAuth`, so pi's credential-store lock owns refresh and sign-out races. The wire stream returns real text/thinking/toolcall/usage/error events, preserving thought signatures.

`registerGoogleProviders({hostImport, ctx, registerCatalogProviders?, fetch?, project?})` registers catalog Providers first, then the two `ctx.authorization.registerFlow` entries. It returns `{providers, dispose}` and attaches cleanup through `ctx.effect` when available. It requires `ctx.get('credentials')` and `ctx.get('authorization')`.

If no registration callback is passed, it loads `registerCatalogProviders` from `@deepseek-ai/dsh-llm-pi-ai`. **That export does not exist in the unpatched baseline.** It intentionally throws `CATALOG_REGISTRATION_REQUIRED` before exposing a login if this necessary host seam is missing. No login-only pretend success.

The callback contract is synchronous: `registerCatalogProviders(providers) -> cleanupFunction?`. It must install providers **and their model catalogs** before settings/profile validation. Do not just add an LLM directory label.

Records are exactly:

```js
key = 'llm-pi-ai/google-gemini-cli' // or llm-pi-ai/google-antigravity
record = {
  kind: 'grant',
  payload: { type: 'oauth', access, refresh, expires, projectId },
}
```

A flow's `run(session)` deliberately resolves `undefined`. Remote/app polling must never expose the record or the engine-private JSON API-key transport from `oauth.toAuth`.

## Required host adapter hook (parent-owned changes)

The current adapter caches its catalog inside `catalogProviders()` and obtains defaults directly from `getBuiltinModels(provider)`. Merely registering a standalone provider cannot pass its route resolution. Add this narrowly scoped seam in `@deepseek-ai/dsh-llm-pi-ai/lib/index.js` (runtime patch, NOT implemented in this directory):

```js
const appCatalogProviders = new Map()

function registerCatalogProviders(providers) {
  const previous = providers.map(p => [p.id, appCatalogProviders.get(p.id)])
  for (const provider of providers) {
    appCatalogProviders.set(provider.id, provider)
    providerIndex?.set(provider.id, provider)
  }
  return () => {
    for (const [id, before] of previous) {
      if (before) {
        appCatalogProviders.set(id, before)
        providerIndex?.set(id, before)
      } else {
        appCatalogProviders.delete(id)
        providerIndex?.delete(id)
      }
    }
  }
}
// Add registerCatalogProviders to the existing export list.
```

Update `catalogProviders()` initialization to append app entries:

```js
providerIndex ??= new Map([
  ...builtinProviders().filter(servesChat).map(p => [p.id, p]),
  ...appCatalogProviders,
])
```

In `catalogModels(provider)`, replace only the `const models = getBuiltinModels(provider)` line:

```js
const models = appCatalogProviders.get(provider)?.getModels() ?? getBuiltinModels(provider)
```

When `registerGoogleProviders` owns the flows, add this at the start of the existing `registerPiAiFlows` provider loop to avoid duplicate flow keys:

```js
if (appCatalogProviders.has(providerId)) continue
```

### Startup ordering (important for saved signed-in routes)

Catalog registration must happen **before** `llm-pi-ai.apply` calls `profiles()`, not only in the later AppAuth constructor. Otherwise persisted Google settings fail validation during startup, before the constructor can run. One concrete solution in the parent-owned adapter patch is to seed the catalog at module initialization using the installed assets' absolute path:

```js
const { createGoogleProviders } = await import('/opt/dsh-app/auth/google/index.mjs')
registerCatalogProviders(await createGoogleProviders({ hostImport: s => import(s) }))
```

Then the AppAuth constructor can call `registerGoogleProviders({hostImport, ctx})` to register flows and replace the seed with lifecycle-owned instances. Ensure the asynchronous registration completes before accepting `appAuth/begin` (or initialize it in the plugin async apply hook). Seed initialization should be conditional only on this platform's packaged assets; do not catch-and-ignore errors.

An alternative is to let the adapter's existing `registerPiAiFlows` register the providers' native OAuth handlers automatically. In that integration mode do **not** add the skip and do **not** call `registerGoogleProviders` again; seed with `createGoogleProviders` only. This is the smallest host-side integration because the baseline already translates pi notices/prompts and stores grants.

No new protocol entry is required in `PROTOCOLS` for ordinary Google routes: leave profile `api` unset so `buildProvider` uses `reuseCatalogProvider`. The imported catalog's API is `google-gemini-cli`; do not rewrite it to the public API-key Gemini protocol, and do not add `apiKeyEnv` for these OAuth routes.

Add the two provider ids to bridge/UI provider metadata (callback ports 8085 and 51121) in parent-owned code. Ensure asset packaging copies this directory recursively, including `vendor`, `models.json`, and `LICENSE`.

## Runtime behavior and limitations

- Callback binds IPv4 loopback only; published redirects use localhost:8085/oauth2callback and localhost:51121/oauth-callback. A busy port fails before displaying a URL. Mobile browser callback routing still requires real-device verification.
- Manual fallback requires the complete redirect URL including state, not an unchecked bare code.
- Optional explicit Workspace project is the `project` option. Accounts whose organization blocks automatic project discovery fail with an actionable project-required/error code instead of fabricated eligibility.
- Production/sandbox Antigravity discovery is attempted only against Google-owned endpoints. Missing managed project, policy denials, or failed provisioning are not login successes.
- The model transport only sends credentials to the two hard-coded Google origins, rejects credential-bearing endpoint overrides, and disables redirects. Error response bodies are discarded; parser/transport errors become generic public messages.
- Static MIT model catalog is not an entitlement guarantee. Quota and model eligibility are ultimately checked by the actual Google request.
- No real account authorization, entitlement, quota, or iOS browser round trip was tested.

## Tests

```sh
node --test app/tool/engine_auth/google*.test.mjs
# Also exercise actual published pi 1.5 auth resolver and transcript helpers:
GOOGLE_PI_DIST=/path/to/pi-ai-1.5.0/package/dist \
  node --test app/tool/engine_auth/google*.test.mjs
```

`GOOGLE_PI_DIST` is only a source-level test fixture path. It is not a production dependency or credential environment variable. Tests never call Google with a real account.
