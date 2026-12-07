// SPDX-License-Identifier: MIT
// Runs against an extracted, specialized iOS runtime (never a user's installed app).
import assert from 'node:assert/strict'
import { readFile, writeFile, unlink } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'

const runtime = process.env.DSH_OAUTH_RUNTIME

test('specialized host loads Google catalogs before restored profiles and registers native OAuth flows', {
  skip: !runtime && 'set DSH_OAUTH_RUNTIME to extracted iOS runtime files',
}, async (t) => {
  const lib = join(runtime, 'node_modules/@deepseek-ai/dsh-llm-pi-ai/lib')
  const source = await readFile(join(lib, 'index.js'), 'utf8')
  assert.ok(source.includes('createAppGoogleProviders'), 'must test the specialized adapter, not upstream')
  const instrumented = join(lib, `oauth-integration-${process.pid}.mjs`)
  await writeFile(instrumented, source + '\nexport { catalogProviders, catalogModels, resolveProfiles, registerPiAiFlows };\n')
  t.after(() => unlink(instrumented))
  const originalFetch = globalThis.fetch
  const requests = []
  globalThis.fetch = async (url, init) => {
    requests.push({ url, init })
    return new Response('data: ' + JSON.stringify({ response: {
      candidates: [{ content: { parts: [{ text: 'integration-ok' }] }, finishReason: 'STOP' }],
      usageMetadata: { promptTokenCount: 2, candidatesTokenCount: 1, totalTokenCount: 3 },
    } }) + '\n\n', { headers: { 'content-type': 'text/event-stream' } })
  }
  t.after(() => { globalThis.fetch = originalFetch })
  const adapter = await import(pathToFileURL(instrumented).href)
  const ids = ['google-gemini-cli', 'google-antigravity']
  const restored = adapter.resolveProfiles(Object.fromEntries(ids.map((id) => [id, { displayName: id }])))
  for (const id of ids) {
    assert.ok(adapter.catalogProviders().has(id))
    assert.ok(adapter.catalogModels(id).size > 0)
    const profile = restored.get(id)
    assert.equal(profile.catalogError, undefined)
    assert.ok(profile.piProvider.auth.oauth)
    const grant = { type: 'oauth', access: 'fixture-access', refresh: 'fixture-refresh', expires: Date.now() + 60000, projectId: 'fixture-project' }
    const auth = await profile.piProvider.auth.oauth.toAuth(grant)
    const model = profile.piProvider.getModels()[0]
    const output = await profile.piProvider.streamSimple(model, { messages: [
      { role: 'system', content: 'System instruction.' },
      { role: 'user', content: [{ type: 'text', text: 'hello' }], timestamp: 0 },
    ] }, auth).result()
    assert.equal(output.stopReason, 'stop')
    assert.ok(output.content.some((part) => part.type === 'text' && part.text === 'integration-ok'))
    const request = requests.at(-1)
    assert.equal(new Headers(request.init.headers).get('Authorization'), 'Bearer fixture-access')
    assert.equal(JSON.parse(request.init.body).project, 'fixture-project')
  }
  const flows = new Map()
  adapter.registerPiAiFlows({ authorization: { registerFlow(flow) { flows.set(flow.key, flow) } }, logger: { warn() {} } }, {})
  for (const id of ['openai-codex', 'anthropic', 'github-copilot', 'kimi-coding', 'openrouter', 'xai', ...ids]) {
    assert.ok(flows.get(`llm-pi-ai/${id}`)?.methods.some((method) => method.id === 'oauth'), id)
  }
})
