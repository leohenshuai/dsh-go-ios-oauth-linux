// SPDX-License-Identifier: MIT
import { readFileSync } from 'node:fs'
import { AssistantMessageEventStream } from './vendor/utils/event-stream.js'
import { streamGoogleGeminiCli, streamSimpleGoogleGeminiCli } from './vendor/providers/google-gemini-cli.js'
import { GOOGLE_IDS, loginGoogle, refreshGoogleGrant, recordKeyFor, googleError } from './oauth.mjs'

const catalog = JSON.parse(readFileSync(new URL('./models.json', import.meta.url), 'utf8'))
const allowedOrigins = new Set(['https://cloudcode-pa.googleapis.com', 'https://daily-cloudcode-pa.sandbox.googleapis.com'])
const labels = { 'google-gemini-cli': 'Google Gemini CLI', 'google-antigravity': 'Google Antigravity' }

/** Engine-only fetch. Never forward OAuth credentials to configured proxy/baseURL overrides. */
function safeModelFetch(fetcher, apiKey) {
  let token
  try { token = JSON.parse(apiKey).token } catch { throw googleError('INVALID_GRANT') }
  if (typeof token !== 'string' || !token) throw googleError('INVALID_GRANT')
  return async (input, init) => {
    const url = new URL(input)
    if (!allowedOrigins.has(url.origin) || url.pathname !== '/v1internal:streamGenerateContent' || url.username || url.password) throw googleError('UNTRUSTED_ENDPOINT')
    const headers = new Headers(init.headers)
    // Host-supplied header overlays must not replace this grant's bearer.
    headers.set('Authorization', `Bearer ${token}`)
    let response
    try { response = await fetcher(url.href, { ...init, headers, redirect: 'error' }) }
    catch { throw googleError(init.signal?.aborted ? 'ABORTED' : 'MODEL_NETWORK_ERROR') }
    if (response.ok) return response
    await response.body?.cancel()
    // Preserve status and Retry-After only, never a body/statusText that might echo a token.
    return new Response('Google model request failed', { status: response.status,
      headers: response.headers.has('retry-after') ? { 'retry-after': response.headers.get('retry-after') } : {} })
  }
}

/** Create native pi 1.5 Providers backed by the isolated MIT Google CLI wire implementation. */
export async function createGoogleProviders({ hostImport, fetch: fetcher = globalThis.fetch, project } = {}) {
  if (typeof hostImport !== 'function') throw googleError('HOST_IMPORT_REQUIRED')
  const { getCurrentSystemPrompt, getCurrentTools } = await hostImport('@earendil-works/pi-ai/utils/transcript')
  const toLegacy = (context) => ({
    systemPrompt: getCurrentSystemPrompt(context.messages), tools: getCurrentTools(context.messages),
    messages: context.messages.filter((message) => message.role !== 'system'),
  })
  return GOOGLE_IDS.map((id) => {
    const oauth = {
      name: labels[id], isSubscription: true, loginLabel: `Sign in with ${labels[id]}`,
      login: (interaction) => loginGoogle(id, {
        signal: interaction.signal,
        notify: (notice) => interaction.notify({ type: 'auth_url', url: notice.url, instructions: notice.message }),
        prompt: (prompt) => interaction.prompt({ type: 'manual_code', message: prompt.message, signal: prompt.signal }),
      }, { fetch: fetcher, project }),
      refresh: (grant, signal) => refreshGoogleGrant(id, grant, { fetch: fetcher, signal }),
      async toAuth(grant) {
        if (grant.type !== 'oauth' || !grant.access || !grant.projectId) throw googleError('INVALID_GRANT')
        // pi's API key slot is an engine-private transport, not a Remote response.
        return { apiKey: JSON.stringify({ token: grant.access, projectId: grant.projectId }) }
      },
    }
    const stream = (simple) => (model, context, options = {}) => {
      const output = new AssistantMessageEventStream()
      ;(async () => {
        try {
          const fetch = safeModelFetch(fetcher, options.apiKey)
          const upstream = (simple ? streamSimpleGoogleGeminiCli : streamGoogleGeminiCli)(
            { ...model, provider: id }, toLegacy(context), {
              ...options, fetch, ...(options.reasoning === 'off' ? { reasoning: undefined } : {}),
            })
          for await (const event of upstream) {
            if (event.type === 'error') {
              // Parser, callbacks, provider and network exceptions can all echo secret input.
              event.error.errorMessage = options.signal?.aborted ? 'Google request aborted' : 'Google model request failed'
            }
            output.push(event)
          }
          output.end()
        } catch {
          const reason = options.signal?.aborted ? 'aborted' : 'error'
          output.push({ type: 'error', reason, error: {
            role: 'assistant', content: [], api: 'google-gemini-cli', provider: id, model: model.id,
            usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0,
              cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
            stopReason: reason, timestamp: Date.now(), errorMessage: 'Google model request failed',
          } })
          output.end()
        }
      })()
      return output
    }
    return { id, name: labels[id], baseUrl: catalog[id][0].baseUrl, auth: { oauth },
      getModels: () => structuredClone(catalog[id]), stream: stream(false), streamSimple: stream(true) }
  })
}

/**
 * Registration contract: the host adapter must expose registerCatalogProviders(providers).
 * It must merge these Providers AND their getModels() catalogs before profile validation,
 * and skip its built-in flow generation for these ids (this module owns the flows).
 * Missing route support fails BEFORE offering any login; never login-only success.
 */
export async function registerGoogleProviders({ hostImport, ctx, registerCatalogProviders, fetch: fetcher = globalThis.fetch, project } = {}) {
  const providers = await createGoogleProviders({ hostImport, fetch: fetcher, project })
  const register = registerCatalogProviders ?? (await hostImport('@deepseek-ai/dsh-llm-pi-ai')).registerCatalogProviders
  if (typeof register !== 'function') throw googleError('CATALOG_REGISTRATION_REQUIRED')
  const credentials = ctx.get('credentials')
  const authorization = ctx.get('authorization')
  if (!credentials || !authorization) throw googleError('AUTH_SERVICES_REQUIRED')
  const disposers = []
  const dispose = () => { for (const fn of disposers.splice(0).reverse()) fn() }
  try {
    const unregister = register(providers)
    if (typeof unregister === 'function') disposers.push(unregister)
    for (const provider of providers) {
      const unregisterFlow = authorization.registerFlow({
        key: recordKeyFor(provider.id), label: provider.name, methods: [{ id: 'oauth', label: `Sign in with ${provider.name}` }],
        async run(session) {
          const grant = await loginGoogle(provider.id, session, { fetch: fetcher, project })
          if (session.signal?.aborted) throw googleError('ABORTED')
          await credentials.modifyRecord(recordKeyFor(provider.id), () => {
            if (session.signal?.aborted) throw googleError('ABORTED')
            return { kind: 'grant', payload: grant }
          })
          // Intentionally void: no token, grant, or internal API key crosses appAuth.
        },
      })
      if (typeof unregisterFlow === 'function') disposers.push(unregisterFlow)
    }
    ctx.effect?.(() => dispose, 'appAuth: Google providers')
    return { providers, dispose }
  } catch (error) { dispose(); throw error }
}

export const registerGoogleOAuth = registerGoogleProviders
