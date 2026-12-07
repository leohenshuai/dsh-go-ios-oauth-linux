// SPDX-License-Identifier: MIT
// OAuth protocol/client constants derived from @mariozechner/pi-ai 0.55.3.
import { createHash, randomBytes } from 'node:crypto'
import { createServer } from 'node:http'
import { setTimeout as wait } from 'node:timers/promises'
import { CLIENTS } from './clients.mjs'

const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const PROD = 'https://cloudcode-pa.googleapis.com'
const DAILY = 'https://daily-cloudcode-pa.sandbox.googleapis.com'
const metadata = { ideType: 'IDE_UNSPECIFIED', platform: 'PLATFORM_UNSPECIFIED', pluginType: 'GEMINI' }
export const GOOGLE_IDS = Object.freeze(Object.keys(CLIENTS))
export const recordKeyFor = (id) => `llm-pi-ai/${id}`
export function googleError(code) { return Object.assign(new Error(`Google authorization: ${code}`), { code }) }
function aborted(signal) { if (signal?.aborted) throw googleError('ABORTED') }
async function json(fetcher, url, init, signal) {
  aborted(signal)
  let response
  try { response = await fetcher(url, { ...init, signal, redirect: 'error' }) }
  catch { aborted(signal); throw googleError('NETWORK_ERROR') }
  // Never propagate response bodies, statusText or transport errors: these can contain credentials.
  if (!response.ok) { await response.body?.cancel(); throw googleError(`HTTP_${response.status}`) }
  try { return await response.json() } catch { throw googleError('INVALID_RESPONSE') }
}
function projectId(value) { return typeof value === 'string' && value ? value : value?.id }

export async function discoverGoogleProject(id, access, { fetch: fetcher = globalThis.fetch, signal, project, pollMs = 5000, maxPolls = 60 } = {}) {
  const headers = { Authorization: `Bearer ${access}`, 'Content-Type': 'application/json',
    'User-Agent': 'google-api-nodejs-client/9.15.1', 'X-Goog-Api-Client': 'google-cloud-sdk vscode_cloudshelleditor/0.1',
    'Client-Metadata': JSON.stringify(metadata) }
  const request = (endpoint, method, body) => json(fetcher, `${endpoint}/v1internal${method}`, {
    method: body === undefined ? 'GET' : 'POST', headers, ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  }, signal)
  if (id === 'google-antigravity') {
    for (const endpoint of [PROD, DAILY]) {
      try {
        const data = await request(endpoint, ':loadCodeAssist', { metadata })
        const found = projectId(data.cloudaicompanionProject)
        if (found) return found
      } catch (error) { aborted(signal); if (!['HTTP_404', 'HTTP_503', 'NETWORK_ERROR'].includes(error.code)) throw error }
    }
    // Unlike upstream, never invent the shared fallback project rising-fact-p41fc.
    throw googleError('PROJECT_NOT_AVAILABLE')
  }
  let data
  try { data = await request(PROD, ':loadCodeAssist', { metadata: { ...metadata, duetProject: project }, cloudaicompanionProject: project }) }
  catch (error) {
    // An explicit project may be required by Workspace/VPC-SC policies; do not pretend a 403 is eligible.
    throw error
  }
  const found = projectId(data.cloudaicompanionProject)
  if (data.currentTier) {
    if (found || project) return found || project
    throw googleError('GOOGLE_CLOUD_PROJECT_REQUIRED')
  }
  const tierId = data.allowedTiers?.find((tier) => tier.isDefault)?.id ?? 'legacy-tier'
  if (tierId !== 'free-tier' && !project) throw googleError('GOOGLE_CLOUD_PROJECT_REQUIRED')
  let operation = await request(PROD, ':onboardUser', {
    tierId, metadata, ...(tierId === 'free-tier' ? {} : { cloudaicompanionProject: project }),
  })
  for (let i = 0; !operation.done && i < maxPolls; i++) {
    if (typeof operation.name !== 'string' || !/^operations\/[a-zA-Z0-9_./-]+$/.test(operation.name)) throw googleError('INVALID_OPERATION')
    await wait(pollMs, undefined, { signal })
    operation = await request(PROD, `/${operation.name}`)
  }
  aborted(signal)
  if (operation.error) throw googleError('PROJECT_PROVISIONING_FAILED')
  if (!operation.done) throw googleError('PROJECT_PROVISIONING_TIMEOUT')
  const result = projectId(operation.response?.cloudaicompanionProject) || project
  if (!result) throw googleError('PROJECT_NOT_AVAILABLE')
  return result
}

async function tokenGrant(id, params, old, { fetch: fetcher = globalThis.fetch, signal } = {}) {
  const client = CLIENTS[id]
  if (!client) throw googleError('UNKNOWN_PROVIDER')
  const data = await json(fetcher, TOKEN_URL, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ client_id: client.clientId, client_secret: client.clientSecret, ...params }),
  }, signal)
  if (typeof data.access_token !== 'string' || !data.access_token || !Number.isFinite(data.expires_in) || data.expires_in <= 0 || !(data.refresh_token || old?.refresh)) throw googleError('INVALID_TOKEN_RESPONSE')
  return { ...old, type: 'oauth', access: data.access_token, refresh: data.refresh_token || old.refresh,
    expires: Date.now() + data.expires_in * 1000 - Math.min(300000, data.expires_in * 100) }
}
export async function refreshGoogleGrant(id, grant, options = {}) {
  if (grant?.type !== 'oauth' || !grant.refresh || !grant.projectId) throw googleError('INVALID_GRANT')
  return tokenGrant(id, { grant_type: 'refresh_token', refresh_token: grant.refresh }, grant, options)
}

/** Validates both the loopback callback and the pasted full redirect URL. Bare codes are rejected. */
function callbackCode(value, redirect, state) {
  let url
  try { url = new URL(value) } catch { throw googleError('INVALID_CALLBACK') }
  const expected = new URL(redirect)
  if (url.origin !== expected.origin || url.pathname !== expected.pathname || url.searchParams.get('state') !== state) throw googleError('INVALID_CALLBACK')
  if (url.searchParams.has('error')) throw googleError('ACCESS_DENIED')
  const code = url.searchParams.get('code')
  if (!code) throw googleError('INVALID_CALLBACK')
  return code
}

/** Engine-only: returns a grant; authorization flow stores it and returns no token to the app. */
export async function loginGoogle(id, session, options = {}) {
  const client = CLIENTS[id]
  if (!client) throw googleError('UNKNOWN_PROVIDER')
  const parentSignal = options.signal ?? session.signal
  aborted(parentSignal)
  const deadline = new AbortController()
  const signal = AbortSignal.any([deadline.signal, ...(parentSignal ? [parentSignal] : [])])
  const verifier = randomBytes(32).toString('base64url')
  const state = randomBytes(32).toString('base64url')
  const challenge = createHash('sha256').update(verifier).digest('base64url')
  // Fixed published installed-app redirect ports, not a web-app redirect URI.
  const port = options.port ?? client.port
  let redirect = `http://localhost:${port}${client.path}`
  let resolveCode, rejectCode
  const result = new Promise((resolve, reject) => { resolveCode = resolve; rejectCode = reject })
  // A callback can reject while onAuth/prompt is being arranged.
  result.catch(() => {})
  const server = createServer((req, res) => {
    try {
      const url = new URL(req.url, redirect)
      if (url.pathname !== client.path) { res.writeHead(404).end(); return }
      const code = callbackCode(url.href, redirect, state)
      res.writeHead(200, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }).end('Authorization received. Return to the app.')
      resolveCode(code)
    } catch (error) {
      res.writeHead(400, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }).end('Invalid authorization callback.')
      if (error.code === 'ACCESS_DENIED') rejectCode(error)
    }
  })
  const promptAbort = new AbortController()
  const onAbort = () => rejectCode(googleError(deadline.signal.aborted ? 'OAUTH_TIMEOUT' : 'ABORTED'))
  signal.addEventListener('abort', onAbort, { once: true })
  const timer = setTimeout(() => deadline.abort(), options.timeoutMs ?? 600000)
  timer.unref?.()
  try {
    await new Promise((resolve, reject) => { server.once('error', () => reject(googleError('CALLBACK_UNAVAILABLE'))); server.listen(port, '127.0.0.1', resolve) })
    redirect = `http://localhost:${server.address().port}${client.path}`
    aborted(signal)
    const params = new URLSearchParams({ client_id: client.clientId, response_type: 'code', redirect_uri: redirect,
      scope: client.scopes.join(' '), code_challenge: challenge, code_challenge_method: 'S256', state, access_type: 'offline', prompt: 'consent' })
    session.notify({ url: `https://accounts.google.com/o/oauth2/v2/auth?${params}`, message: '在浏览器中完成 Google 授权' })
    if (session.prompt) {
      Promise.resolve().then(() => session.prompt({ kind: 'text', message: '如无法自动返回，请粘贴完整回调网址', signal: promptAbort.signal }))
        .then((value) => resolveCode(callbackCode(value, redirect, state)), (error) => { if (!promptAbort.signal.aborted) rejectCode(googleError('ABORTED')) })
        .catch((error) => rejectCode(error))
    }
    const code = await result
    promptAbort.abort()
    aborted(signal)
    const grant = await tokenGrant(id, { grant_type: 'authorization_code', code, redirect_uri: redirect, code_verifier: verifier }, undefined, { ...options, signal })
    grant.projectId = await discoverGoogleProject(id, grant.access, { ...options, signal })
    aborted(signal)
    return grant
  } finally {
    clearTimeout(timer)
    promptAbort.abort()
    signal?.removeEventListener('abort', onAbort)
    server.close()
    // Do not destroy a successful/denied callback while its response is still
    // queued for the socket. close() stops accepting; active replies drain.
    server.closeIdleConnections?.()
  }
}
