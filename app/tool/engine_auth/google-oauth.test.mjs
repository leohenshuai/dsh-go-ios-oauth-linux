// SPDX-License-Identifier: MIT
import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { createServer } from 'node:net'
import http from 'node:http'
import { syncBuiltinESMExports } from 'node:module'
import { loginGoogle, refreshGoogleGrant, discoverGoogleProject, GOOGLE_IDS } from '../../assets/engine/auth/google/oauth.mjs'
import { registerGoogleProviders } from '../../assets/engine/auth/google/index.mjs'

const reply = (data, status = 200) => Response.json(data, { status })
const never = () => new Promise(() => {})
const transcript = {
  getCurrentSystemPrompt: (messages) => messages.filter((m) => m.role === 'system').map((m) => m.content).join('\n\n'),
  getCurrentTools: (messages) => messages.filter((m) => m.role === 'system').flatMap((m) => m.toolsAdded ?? []),
}
const hostImport = async (name) => name.endsWith('/transcript') ? transcript : {}
function callback(notice, extras = {}) {
  const auth = new URL(notice.url)
  const url = new URL(auth.searchParams.get('redirect_uri'))
  url.searchParams.set('state', auth.searchParams.get('state'))
  url.searchParams.set('code', 'test-authorization-code')
  for (const [key, value] of Object.entries(extras)) url.searchParams.set(key, value)
  return { auth, url }
}
function tokenFetch(requests = []) {
  return async (url, init) => {
    requests.push({ url, init })
    if (url.includes('/token')) return reply({ access_token: 'ACCESS_TEST_ONLY', refresh_token: 'REFRESH_TEST_ONLY', expires_in: 3600 })
    if (url.includes('loadCodeAssist')) return reply({ currentTier: { id: 'free-tier' }, cloudaicompanionProject: { id: 'test-project' } })
    throw new Error('unexpected mock request')
  }
}
test('successful callback response drains before the server is torn down', async (t) => {
  const original = http.createServer
  const controller = new AbortController()
  t.after(() => {
    controller.abort()
    http.createServer = original
    syncBuiltinESMExports()
  })
  http.createServer = (handler) => original((request, response) => {
    const end = response.end
    response.end = function (...args) {
      setImmediate(() => end.apply(this, args))
      return this
    }
    handler(request, response)
  })
  syncBuiltinESMExports()
  let delivered
  const grant = await loginGoogle('google-gemini-cli', {
    signal: controller.signal,
    notify(notice) {
      const { url } = callback(notice)
      url.hostname = '127.0.0.1'
      delivered = fetch(url, { signal: AbortSignal.timeout(15000) })
      delivered.catch(() => {})
    },
  }, { fetch: tokenFetch(), port: 0, timeoutMs: 15000 })
  assert.equal(grant.projectId, 'test-project')
  const response = await delivered
  assert.equal(response.status, 200)
  assert.match(await response.text(), /Authorization received/)
})

for (const id of GOOGLE_IDS) {
  test(`${id}: real loopback validates state, PKCE and discovers project`, async () => {
    const requests = [], callbacks = []
    let auth, promptSignal
    const grant = await loginGoogle(id, {
      notify(notice) {
        auth = callback(notice).auth
        const { url } = callback(notice)
        const bad = new URL(url); bad.searchParams.set('state', 'wrong')
        callbacks.push((async () => {
          // Connect over IPv4 while keeping the registered localhost redirect URI.
          bad.hostname = '127.0.0.1'; url.hostname = '127.0.0.1'
          const rejected = await fetch(bad)
          assert.equal(rejected.status, 400)
          assert.doesNotMatch(await rejected.text(), /ACCESS_TEST_ONLY|wrong|test-authorization-code/)
          const accepted = await fetch(url)
          assert.equal(accepted.status, 200)
        })())
      },
      prompt(question) { promptSignal = question.signal; return never() },
    }, { fetch: tokenFetch(requests), port: 0 })
    await Promise.all(callbacks)
    assert.equal(grant.type, 'oauth')
    assert.equal(grant.projectId, 'test-project')
    assert.equal(grant.refresh, 'REFRESH_TEST_ONLY')
    assert.equal(promptSignal.aborted, true)
    const exchange = requests[0].init.body
    assert.equal(exchange.get('grant_type'), 'authorization_code')
    assert.equal(exchange.get('redirect_uri'), auth.searchParams.get('redirect_uri'))
    assert.equal(createHash('sha256').update(exchange.get('code_verifier')).digest('base64url'), auth.searchParams.get('code_challenge'))
    assert.notEqual(exchange.get('code_verifier'), auth.searchParams.get('state'))
  })
  test(`${id}: valid pasted redirect wins and cancels loopback`, async () => {
    let pasted
    const grant = await loginGoogle(id, {
      notify(notice) { pasted = callback(notice).url.href }, prompt: async () => pasted,
    }, { fetch: tokenFetch(), port: 0 })
    assert.equal(grant.projectId, 'test-project')
    const url = new URL(pasted); url.hostname = '127.0.0.1'
    await assert.rejects(fetch(url))
  })
  test(`${id}: refresh preserves project and absent rotated refresh token`, async () => {
    const old = { type: 'oauth', access: 'old', refresh: 'old-refresh', expires: 1, projectId: 'test-project' }
    const updated = await refreshGoogleGrant(id, old, { fetch: async (_url, init) => {
      assert.equal(init.body.get('grant_type'), 'refresh_token')
      assert.equal(init.body.get('refresh_token'), 'old-refresh')
      return reply({ access_token: 'NEW_TEST_ACCESS', expires_in: 3600 })
    } })
    assert.equal(updated.refresh, old.refresh)
    assert.equal(updated.projectId, old.projectId)
    assert.equal(updated.access, 'NEW_TEST_ACCESS')
    assert.ok(updated.expires > Date.now())
  })
  test(`${id}: abort closes callback listener without token exchange`, async () => {
    const controller = new AbortController()
    let pasted
    const operation = loginGoogle(id, { signal: controller.signal, notify(notice) {
      pasted = callback(notice).url; controller.abort()
    } }, { fetch: () => assert.fail('no token exchange after cancellation'), port: 0 })
    await assert.rejects(operation, { code: 'ABORTED' })
    pasted.hostname = '127.0.0.1'
    await assert.rejects(fetch(pasted))
  })
}

test('wrong/missing state or bare code is rejected for manual callback', async () => {
  for (const bad of ['plain-code', 'http://localhost:8085/oauth2callback?code=bad']) {
    await assert.rejects(loginGoogle('google-gemini-cli', { notify() {}, prompt: async () => bad }, {
      port: 0, fetch: () => assert.fail('must not exchange invalid callback'),
    }), { code: 'INVALID_CALLBACK' })
  }
})
test('denied authorization callback terminates, without echoing provider error', async () => {
  let request
  const operation = loginGoogle('google-gemini-cli', { notify(notice) {
    const { url } = callback(notice, { error: 'denied-with-PRIVATE_TEST_TOKEN' }); url.hostname = '127.0.0.1'
    request = fetch(url)
  } }, { port: 0, fetch: () => assert.fail('denial must not exchange') })
  await assert.rejects(operation, (error) => error.code === 'ACCESS_DENIED' && !error.message.includes('PRIVATE_TEST_TOKEN'))
  await request
})
test('OAuth deadline aborts a token request after callback', async () => {
  let pasted, cancelled = false
  await assert.rejects(loginGoogle('google-gemini-cli', {
    notify(notice) { pasted = callback(notice).url.href }, prompt: async () => pasted,
  }, { port: 0, timeoutMs: 30, fetch: async (_url, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener('abort', () => { cancelled = true; reject(new Error('PRIVATE_TEST_TOKEN')) }, { once: true })
  }) }), { code: 'ABORTED' })
  assert.equal(cancelled, true)
})
test('busy fixed callback port fails before opening an auth URL', async () => {
  const server = createServer()
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  try {
    await assert.rejects(loginGoogle('google-gemini-cli', { notify: () => assert.fail('must not offer unusable URL') }, {
      port: server.address().port,
    }), { code: 'CALLBACK_UNAVAILABLE' })
  } finally { server.close() }
})
test('Gemini free tier provisions and polls its actual project', async () => {
  const bodies = []
  const project = await discoverGoogleProject('google-gemini-cli', 'TEST_ACCESS', { pollMs: 0, fetch: async (url, init) => {
    if (init.body) bodies.push(JSON.parse(init.body))
    if (url.endsWith(':loadCodeAssist')) return reply({ allowedTiers: [{ id: 'free-tier', isDefault: true }] })
    if (url.endsWith(':onboardUser')) return reply({ name: 'operations/provision-test' })
    return reply({ done: true, response: { cloudaicompanionProject: { id: 'new-project' } } })
  } })
  assert.equal(project, 'new-project')
  assert.equal(bodies[1].tierId, 'free-tier')
  assert.equal(bodies[1].cloudaicompanionProject, undefined)
})
test('Workspace requires explicit project; discovery failure never fabricates Antigravity project', async () => {
  await assert.rejects(discoverGoogleProject('google-gemini-cli', 'TEST_ACCESS', {
    fetch: async () => reply({ currentTier: { id: 'standard-tier' } }),
  }), { code: 'GOOGLE_CLOUD_PROJECT_REQUIRED' })
  assert.equal(await discoverGoogleProject('google-gemini-cli', 'TEST_ACCESS', {
    project: 'workspace-project', fetch: async () => reply({ currentTier: { id: 'standard-tier' } }),
  }), 'workspace-project')
  await assert.rejects(discoverGoogleProject('google-antigravity', 'TEST_ACCESS', { fetch: async () => reply({}) }), { code: 'PROJECT_NOT_AVAILABLE' })
})
test('project polling is bounded and sanitized HTTP errors never echo response body', async () => {
  await assert.rejects(discoverGoogleProject('google-gemini-cli', 'PRIVATE_TEST_TOKEN', { maxPolls: 0,
    fetch: async (url) => reply(url.endsWith(':loadCodeAssist') ? { allowedTiers: [{ id: 'free-tier', isDefault: true }] } : { name: 'operations/test' }),
  }), { code: 'PROJECT_PROVISIONING_TIMEOUT' })
  await assert.rejects(refreshGoogleGrant('google-gemini-cli', { type: 'oauth', refresh: 'test', projectId: 'test' }, {
    fetch: async () => new Response('PRIVATE_TEST_TOKEN', { status: 401 }),
  }), (error) => error.code === 'HTTP_401' && !JSON.stringify(error).includes('PRIVATE_TEST_TOKEN'))
})
test('registration requires working catalog seam before offering OAuth', async () => {
  let offered = false
  await assert.rejects(registerGoogleProviders({ hostImport, ctx: { get: () => ({ registerFlow() { offered = true } }) } }), { code: 'CATALOG_REGISTRATION_REQUIRED' })
  assert.equal(offered, false)
})
test('registered flows persist grant records and return no credentials', async () => {
  const records = new Map(), flows = new Map(), routes = new Map()
  const registration = await registerGoogleProviders({ hostImport, fetch: tokenFetch(),
    registerCatalogProviders(providers) { for (const p of providers) routes.set(p.id, p); return () => routes.clear() },
    ctx: { get(name) { return name === 'authorization' ? { registerFlow(flow) { flows.set(flow.key, flow); return () => flows.delete(flow.key) } } : {
      async modifyRecord(key, mutate) { const record = await mutate(records.get(key)); records.set(key, record); return record },
    } } },
  })
  for (const id of GOOGLE_IDS) {
    let pasted
    const result = await flows.get(`llm-pi-ai/${id}`).run({ notify(notice) { pasted = callback(notice).url.href }, prompt: async () => pasted })
    assert.equal(result, undefined)
    assert.equal(records.get(`llm-pi-ai/${id}`).kind, 'grant')
    assert.equal(records.get(`llm-pi-ai/${id}`).payload.type, 'oauth')
    assert.ok(routes.get(id).getModels().length)
  }
  registration.dispose()
  assert.equal(routes.size, 0); assert.equal(flows.size, 0)
})

test('abort during project discovery never persists a grant', async () => {
  const controller = new AbortController()
  const flows = new Map()
  let writes = 0, pasted
  const registration = await registerGoogleProviders({ hostImport, registerCatalogProviders: () => () => {},
    ctx: { get: (name) => name === 'authorization' ? { registerFlow: (flow) => { flows.set(flow.key, flow) } }
      : { modifyRecord: () => { writes++ } } },
    fetch: async (url, { signal }) => {
      if (url.endsWith('/token')) return reply({ access_token: 'PRIVATE_TEST_ACCESS', refresh_token: 'PRIVATE_TEST_REFRESH', expires_in: 3600 })
      return new Promise((_resolve, reject) => {
        signal.addEventListener('abort', () => reject(new Error('PRIVATE_TEST_ACCESS')), { once: true })
        controller.abort()
      })
    },
  })
  try {
    await assert.rejects(flows.get('llm-pi-ai/google-gemini-cli').run({ signal: controller.signal,
      notify: (notice) => { pasted = callback(notice).url.href }, prompt: async () => pasted,
    }), (error) => error.code === 'ABORTED' && !error.message.includes('PRIVATE_TEST'))
    assert.equal(writes, 0)
  } finally { registration.dispose() }
})
test('an already-cancelled login does not notify or fetch', async () => {
  const controller = new AbortController(); controller.abort()
  await assert.rejects(loginGoogle('google-gemini-cli', {
    signal: controller.signal, notify: () => assert.fail('cancelled login must not notify'),
  }, { fetch: () => assert.fail('cancelled login must not fetch') }), { code: 'ABORTED' })
})
test('invalid token responses and invalid grants are rejected without secret data', async () => {
  await assert.rejects(refreshGoogleGrant('google-gemini-cli', { type: 'oauth', refresh: 'PRIVATE_TEST', projectId: 'test' }, {
    fetch: async () => reply({ access_token: 'PRIVATE_TEST', expires_in: -1 }),
  }), (error) => error.code === 'INVALID_TOKEN_RESPONSE' && !error.message.includes('PRIVATE_TEST'))
  await assert.rejects(refreshGoogleGrant('google-gemini-cli', { type: 'api_key' }, {
    fetch: () => assert.fail('invalid grant must not fetch'),
  }), { code: 'INVALID_GRANT' })
})
