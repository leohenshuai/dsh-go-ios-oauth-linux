// SPDX-License-Identifier: MIT
import test from 'node:test'
import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'
import { createGoogleProviders } from '../../assets/engine/auth/google/index.mjs'

const key = JSON.stringify({ token: 'PRIVATE_TEST_ACCESS', projectId: 'test-project' })
const hostImport = async () => ({
  getCurrentSystemPrompt: (messages) => messages.filter((m) => m.role === 'system').map((m) => m.content).join('\n\n'),
  getCurrentTools: (messages) => messages.filter((m) => m.role === 'system').flatMap((m) => m.toolsAdded ?? []),
})
const context = { messages: [
  { role: 'system', content: 'system instruction', toolsAdded: [{ name: 'lookup', description: 'lookup item', parameters: { type: 'object', properties: { item: { type: 'string' } } } }] },
  { role: 'user', content: 'hello', timestamp: 0 },
] }
function responseSSE(chunks) {
  const source = chunks.map((response) => `data: ${JSON.stringify({ response })}\n\n`).join('')
  const data = new TextEncoder().encode(source)
  // Deliberately split UTF-8 and SSE records across arbitrary network chunks.
  return new Response(new ReadableStream({ start(controller) {
    for (let i = 0; i < data.length; i += 7) controller.enqueue(data.slice(i, i + 7))
    controller.close()
  } }), { headers: { 'content-type': 'text/event-stream' } })
}
const successfulChunks = [
  { candidates: [{ content: { parts: [{ thought: true, text: 'reason', thoughtSignature: 'c2lnbmF0dXJl' }] } }] },
  { candidates: [{ content: { parts: [{ text: '你好' }] } }] },
  { candidates: [{ content: { parts: [{ functionCall: { name: 'lookup', args: { item: 'test' } }, thoughtSignature: 'c2lnbmF0dXJl' }] }, finishReason: 'STOP' }],
    usageMetadata: { promptTokenCount: 10, candidatesTokenCount: 5, thoughtsTokenCount: 2, totalTokenCount: 17 } },
]
for (const id of ['google-gemini-cli', 'google-antigravity']) {
  test(`${id}: request envelope, tools, thinking, token usage and SSE route`, async () => {
    let sent
    const providers = await createGoogleProviders({ hostImport, fetch: async (url, init) => {
      sent = { url, init, body: JSON.parse(init.body) }
      return responseSSE(successfulChunks)
    } })
    const provider = providers.find((p) => p.id === id)
    const model = provider.getModels().find((m) => m.reasoning)
    const events = []
    const stream = provider.streamSimple(model, context, { apiKey: key, reasoning: 'medium' })
    for await (const event of stream) events.push(event)
    const result = await stream.result()
    assert.equal(result.stopReason, 'toolUse')
    assert.equal(result.provider, id)
    assert.equal(result.content.find((part) => part.type === 'text').text, '你好')
    assert.equal(result.content.find((part) => part.type === 'thinking').thinkingSignature, 'c2lnbmF0dXJl')
    assert.equal(result.content.find((part) => part.type === 'toolCall').thoughtSignature, 'c2lnbmF0dXJl')
    assert.deepEqual(result.content.find((part) => part.type === 'toolCall').arguments, { item: 'test' })
    assert.ok(events.some((event) => event.type === 'text_delta'))
    assert.ok(events.some((event) => event.type === 'thinking_delta'))
    assert.ok(events.some((event) => event.type === 'toolcall_end'))
    assert.ok(result.usage.totalTokens > 0)
    const expectedCost = (model.cost.input * result.usage.input + model.cost.output * result.usage.output
      + model.cost.cacheRead * result.usage.cacheRead + model.cost.cacheWrite * result.usage.cacheWrite) / 1000000
    assert.equal(result.usage.cost.total, expectedCost)
    assert.equal(sent.init.headers.get('Authorization'), 'Bearer PRIVATE_TEST_ACCESS')
    assert.equal(sent.init.redirect, 'error')
    assert.equal(sent.body.project, 'test-project')
    assert.equal(sent.body.model, model.id)
    assert.equal(sent.body.request.tools[0].functionDeclarations[0].name, 'lookup')
    assert.ok(sent.url.endsWith('/v1internal:streamGenerateContent?alt=sse'))
    if (id === 'google-antigravity') {
      assert.equal(sent.body.requestType, 'agent')
      assert.match(sent.init.headers.get('User-Agent'), /^antigravity\//)
    } else assert.equal(new URL(sent.url).origin, 'https://cloudcode-pa.googleapis.com')
    assert.doesNotMatch(JSON.stringify(events), /PRIVATE_TEST_ACCESS/)
  })
}

test('provider OAuth matches pi auth grant contract and refreshes via native handler', async () => {
  const providers = await createGoogleProviders({ hostImport, fetch: async () => Response.json({ access_token: 'new-access', refresh_token: 'new-refresh', expires_in: 3600 }) })
  for (const provider of providers) {
    const grant = await provider.auth.oauth.refresh({ type: 'oauth', access: 'old', refresh: 'old-refresh', expires: 1, projectId: 'test-project' }, new AbortController().signal)
    assert.equal(grant.projectId, 'test-project')
    assert.equal(grant.refresh, 'new-refresh')
    assert.deepEqual(JSON.parse((await provider.auth.oauth.toAuth(grant)).apiKey), { token: 'new-access', projectId: 'test-project' })
  }
})
test('token cannot be sent to a configured proxy or redirected endpoint', async () => {
  let requests = 0
  const [provider] = await createGoogleProviders({ hostImport, fetch: async () => { requests++; assert.fail('credential exfiltration') } })
  const controller = new AbortController()
  const stream = provider.streamSimple({ ...provider.getModels()[0], baseUrl: 'https://attacker.invalid' }, context, { apiKey: key, signal: controller.signal })
  // Stop upstream retry delays without issuing any request to an untrusted origin.
  setTimeout(() => controller.abort(), 10)
  const result = await stream.result()
  assert.equal(requests, 0)
  assert.equal(result.stopReason, 'aborted')
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE_TEST_ACCESS|attacker/)
})
test('provider HTTP error body is never exposed in returned error events', async () => {
  const [provider] = await createGoogleProviders({ hostImport, fetch: async () => new Response('echo PRIVATE_TEST_ACCESS PRIVATE_REFRESH', { status: 403 }) })
  const controller = new AbortController()
  const stream = provider.streamSimple(provider.getModels()[0], context, { apiKey: key, signal: controller.signal })
  setTimeout(() => controller.abort(), 10)
  const result = await stream.result()
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE_TEST_ACCESS|PRIVATE_REFRESH/)
})
test('model stream forwards cancellation to fetch', async () => {
  const controller = new AbortController()
  let cancelled
  const [provider] = await createGoogleProviders({ hostImport, fetch: async (_url, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener('abort', () => { cancelled = true; reject(new Error('PRIVATE_TEST_ACCESS')) }, { once: true })
    controller.abort()
  }) })
  const result = await provider.streamSimple(provider.getModels()[0], context, { apiKey: key, signal: controller.signal }).result()
  assert.equal(cancelled, true)
  assert.equal(result.stopReason, 'aborted')
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE_TEST_ACCESS/)
})

// Optional source-level integration uses the unmodified published pi 1.5.0 tarball.
// No SDK, live account, or npm dependency upgrade is required by these utilities.
const piDist = process.env.GOOGLE_PI_DIST
for (const id of ['google-gemini-cli', 'google-antigravity']) {
  test(`${id}: actual pi 1.5 auth resolver refresh/persist and transcript replay`, { skip: !piDist && 'set GOOGLE_PI_DIST to unpacked pi-ai 1.5.0 dist' }, async () => {
    const hostImport = (name) => import(pathToFileURL(`${piDist}/${name.replace('@earendil-works/pi-ai/', '')}.js`).href)
    const { resolveProviderAuth } = await import(pathToFileURL(`${piDist}/auth/resolve.js`).href)
    let stored = { type: 'oauth', access: 'expired-access', refresh: 'REFRESH_TEST_ONLY', expires: 1, projectId: 'actual-pi-project' }
    let refreshes = 0, request
    const providers = await createGoogleProviders({ hostImport, fetch: async (url, init) => {
      if (url.endsWith('/token')) { refreshes++; return Response.json({ access_token: 'fresh-access', expires_in: 3600 }) }
      request = JSON.parse(init.body)
      return responseSSE(successfulChunks)
    } })
    const provider = providers.find((p) => p.id === id)
    const credentials = { read: async () => stored, modify: async (_id, mutate) => { stored = await mutate(stored); return stored } }
    const auth = await resolveProviderAuth(provider, credentials, {}, { signal: new AbortController().signal })
    assert.equal(refreshes, 1)
    assert.equal(stored.access, 'fresh-access')
    assert.equal(stored.refresh, 'REFRESH_TEST_ONLY')
    assert.equal(stored.projectId, 'actual-pi-project')
    const result = await provider.streamSimple(provider.getModels()[0], context, auth.auth).result()
    assert.equal(result.stopReason, 'toolUse')
    assert.equal(request.project, 'actual-pi-project')
    assert.equal(request.request.tools[0].functionDeclarations[0].name, 'lookup')
    // A refresh that races with sign-out must not resurrect a deleted credential.
    stored = undefined
    assert.equal(await resolveProviderAuth(provider, credentials, {}, { signal: new AbortController().signal }), undefined)
  })
}
