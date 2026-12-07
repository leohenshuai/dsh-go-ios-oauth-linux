import test from 'node:test'
import assert from 'node:assert/strict'
import { createGoogleProviders } from '../../assets/engine/auth/google/index.mjs'

const hostImport = async () => ({ getCurrentSystemPrompt: () => '', getCurrentTools: () => [] })
const context = { messages: [{ role: 'user', content: 'hello', timestamp: 0 }] }
const apiKey = JSON.stringify({ token: 'fixture-only-secret', projectId: 'fixture-project' })
const partial = { response: { candidates: [{ content: { parts: [{ text: 'partial answer' }] } }] } }
const complete = { response: { candidates: [{ finishReason: 'STOP' }] } }
const serverError = { error: { code: 429, message: 'fixture-only-secret', status: 'RESOURCE_EXHAUSTED' } }

for (const id of ['google-gemini-cli', 'google-antigravity']) {
  for (const [name, chunks, expected] of [
    ['partial then stream error', [partial, serverError], 'error'],
    ['partial then unexpected EOF', [partial], 'error'],
    ['wrapped stream error', [partial, { response: serverError }], 'error'],
    ['completed stream then error', [partial, complete, serverError], 'error'],
    ['explicit completion succeeds', [partial, complete], 'stop'],
  ]) {
    test(`${id}: ${name}`, async () => {
      let calls = 0
      const providers = await createGoogleProviders({ hostImport, fetch: async () => {
        calls++
        return new Response(chunks.map(chunk => `data: ${JSON.stringify(chunk)}\n\n`).join(''),
          { headers: { 'content-type': 'text/event-stream' } })
      } })
      const provider = providers.find(p => p.id === id)
      const events = []
      const stream = provider.streamSimple(provider.getModels()[0], context, { apiKey })
      for await (const event of stream) events.push(event)
      const result = await stream.result()
      assert.equal(result.stopReason, expected)
      assert.equal(calls, 1, 'never replay a request after partial output or an explicit stream error')
      assert.equal(result.content.find(p => p.type === 'text')?.text, 'partial answer')
      assert.equal(events.some(e => e.type === 'done'), expected === 'stop')
      assert.equal(events.at(-1).type, expected === 'stop' ? 'done' : 'error')
      assert.doesNotMatch(JSON.stringify(events), /fixture-only-secret|RESOURCE_EXHAUSTED/)
    })
  }
}
