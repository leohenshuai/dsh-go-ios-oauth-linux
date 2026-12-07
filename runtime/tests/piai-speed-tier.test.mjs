import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { zstdDecompressSync } from 'node:zlib';
const prefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
assert.ok(prefix, 'locked, patched DSH_TEST_PREFIX or DSH_PREFIX is required');
const load = rel => import(pathToFileURL(resolve(prefix, 'node_modules', rel)).href);
const { Config, PiAiAdapter, serviceTierForModel, catalogDeclaresUltrafast, codexRoutingHint } = await load('@deepseek-ai/dsh-llm-pi-ai/lib/index.js');
const { createProvider } = await load('@earendil-works/pi-ai/dist/models.js');
const { openAIResponsesApi } = await load('@earendil-works/pi-ai/dist/api/openai-responses.lazy.js');
const { openAICompletionsApi } = await load('@earendil-works/pi-ai/dist/api/openai-completions.lazy.js');
const { openAICodexResponsesApi } = await load('@earendil-works/pi-ai/dist/api/openai-codex-responses.lazy.js');
const model = (id = 'gpt-6-astra', api = 'openai-responses', extra = {}) => ({ id, api, provider: 'fixture', baseUrl: 'https://example.invalid/v1', ...extra });

test('speed schema defaults, volatile value, and model overrides', () => {
  assert.equal(Config({}).speedTier.get(), 'standard');
  for (const tier of ['standard', 'fast', 'ultrafast']) assert.equal(Config({ speedTier: tier }).speedTier.get(), tier);
  assert.throws(() => Config({ speedTier: 'priority' }));
  for (const serviceTier of ['standard', 'priority', 'ultrafast']) {
    const config = Config({ providers: { fixture: { models: [{ id: 'gpt-6-astra', serviceTier }] } } });
    assert.equal(config.providers.get().fixture.models[0].serviceTier, serviceTier);
  }
  assert.throws(() => Config({ providers: { fixture: { models: [{ id: 'gpt-6-astra', serviceTier: 'fast' }] } } }));
});

test('request intent matrix: defaults, explicit standard, Astra-only fallback and xAI', () => {
  for (const id of ['gpt-6-astra', 'GPT-6-ASTRA-preview', 'openai/gpt-6-astra-plus']) {
    assert.equal(serviceTierForModel(model(id), 'standard'), undefined);
    assert.equal(serviceTierForModel(model(id), 'fast'), 'priority');
    assert.equal(serviceTierForModel(model(id), 'ultrafast'), 'ultrafast');
    assert.equal(serviceTierForModel(model(id), 'ultrafast', 'standard'), undefined);
    assert.equal(serviceTierForModel(model(id), 'standard', 'priority'), 'priority');
  }
  for (const id of ['gpt-6.1-sol', 'gpt-5', 'gpt-6.1-sol-ultrafast']) assert.equal(serviceTierForModel(model(id), 'ultrafast'), 'priority');
  for (const api of ['openai-completions', 'anthropic-messages', 'google-generative-ai']) assert.equal(serviceTierForModel(model('gpt-6-astra', api), 'ultrafast'), undefined);
  assert.equal(serviceTierForModel(model('claude-sonnet'), 'ultrafast'), undefined);
  for (const api of ['openai-responses', 'openai-completions']) {
    for (const tier of ['fast', 'ultrafast']) assert.equal(serviceTierForModel(model('grok-4', api), tier), 'priority');
    assert.equal(serviceTierForModel(model('grok-4', api), 'standard'), undefined);
    assert.equal(serviceTierForModel(model('custom-model', api, { baseUrl: 'https://api.x.ai/v1' }), 'ultrafast'), 'priority');
  }
});

test('catalog declarations gate Ultrafast, and routing hints reflect final body only', () => {
  for (const declaration of [{ service_tiers: [{ id: 'ULTRAFAST' }] }, { additional_speed_tiers: ['fast', 'ultrafast'] }]) {
    assert.equal(catalogDeclaresUltrafast(declaration), true);
    assert.equal(serviceTierForModel(model('gpt-catalog', 'openai-responses', declaration), 'ultrafast'), 'ultrafast');
  }
  for (const declaration of [{}, { service_tiers: ['ultrafast'] }, { additional_speed_tiers: ['fast'] }, { service_tiers: null }]) assert.equal(Boolean(catalogDeclaresUltrafast(declaration)), false);
  assert.equal(codexRoutingHint({ model: 'exact-id' }), 'model=exact-id');
  assert.equal(codexRoutingHint({ model: 'rewritten', service_tier: 'ultrafast' }), 'model=rewritten;tier=ultrafast');
  assert.equal(codexRoutingHint({}), undefined);
});

async function capture({ api = 'openai-responses', id = 'gpt-6-astra', speed = 'ultrafast', override, metadata = {}, follow = false, prepared = false }) {
  const requests = [];
  const server = http.createServer(async (req, res) => {
    const chunks = []; for await (const chunk of req) chunks.push(chunk);
    const bytes = Buffer.concat(chunks);
    const body = req.headers['content-encoding'] === 'zstd' ? zstdDecompressSync(bytes).toString() : bytes.toString();
    requests.push({ body: JSON.parse(body), headers: req.headers });
    res.writeHead(400, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ error: { message: 'synthetic capture', type: 'invalid_request_error' } }));
  });
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  const baseUrl = `http://127.0.0.1:${server.address().port}/v1`;
  const descriptor = { ...model(id, api, metadata), baseUrl, name: id, reasoning: false, input: ['text'], contextWindow: 10000, maxTokens: 1000, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } };
  const token = 'e30.' + Buffer.from(JSON.stringify({ 'https://api.openai.com/auth': { chatgpt_account_id: 'synthetic-account' } })).toString('base64url') + '.fake';
  const factory = api === 'openai-responses' ? openAIResponsesApi : api === 'openai-completions' ? openAICompletionsApi : openAICodexResponsesApi;
  const piProvider = createProvider({ id: 'fixture', auth: { apiKey: { name: 'fixture', resolve: async () => ({ auth: { apiKey: token }, source: 'fixture' }) } }, models: [descriptor], api: factory() });
  const profile = { provider: 'fixture', displayName: 'Fixture', piProvider, modelErrors: new Map(), configuredMaxTokens: new Map(), serviceTiers: new Map(override ? [[id, override]] : []), streamIdleTimeoutMs: 10000, maxRequestImageBytes: 1000000, requestImagePixelBudget: 1000000, requestImageMaxBytes: 1000000, retryPolicy: {}, transport: 'sse' };
  const profiles = new Map([['fixture', profile]]);
  let tier = speed;
  const adapter = new PiAiAdapter({ profiles: () => profiles, speedTier: () => tier, resolveApiKey: async () => token, auth: {} });
  const options = { provider: 'fixture', model: id, messages: [{ role: 'user', content: [{ type: 'text', text: 'capture' }] }], tools: [] };
  if (follow) options.messages.push(
    { role: 'assistant', source: { provider: 'fixture', model: id }, content: [{ type: 'tool-call', id: 'call_1', name: 'echo', arguments: '{}' }] },
    { role: 'tool', toolCallId: 'call_1', content: [{ type: 'text', text: 'tool result' }] },
  );
  try {
    const call = prepared ? await adapter.prepareCall('fixture', id) : adapter;
    const first = await Array.fromAsync(call.stream(options));
    assert.equal(first.at(-1)?.reason?.kind, 'error');
    tier = 'standard';
    const second = await Array.fromAsync(adapter.stream(options));
    assert.equal(second.at(-1)?.reason?.kind, 'error');
    assert.equal(requests.length, 2);
    assert.equal(requests[1].body.service_tier, override && override !== 'standard' ? serviceTierForModel(descriptor, tier, override) : undefined);
    return requests[0];
  } finally { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); }
}

for (const row of [
  { api: 'openai-responses', id: 'gpt-6-astra', expected: 'ultrafast' },
  { api: 'openai-responses', id: 'gpt-6.1-sol', expected: 'priority', follow: true },
  { api: 'openai-responses', id: 'gpt-catalog', metadata: { service_tiers: [{ id: 'ultrafast' }] }, expected: 'ultrafast', prepared: true },
  { api: 'openai-responses', id: 'gpt-6-astra', override: 'standard', expected: undefined },
  { api: 'openai-responses', id: 'gpt-6-astra', speed: 'standard', override: 'priority', expected: 'priority' },
  { api: 'openai-responses', id: 'grok-4', expected: 'priority' },
  { api: 'openai-completions', id: 'grok-4', expected: 'priority', follow: true },
  { api: 'openai-completions', id: 'gpt-6-astra', expected: undefined },
  { api: 'openai-codex-responses', id: 'gpt-6-astra', expected: 'ultrafast' },
]) test(`public adapter / real SDK body: ${JSON.stringify(row)}`, async () => {
  const request = await capture(row);
  assert.equal(request.body.model, row.id);
  assert.equal(request.body.service_tier, row.expected);
  if (row.api === 'openai-codex-responses') assert.equal(request.headers['x-codex-routing-hint'], `model=${row.id};tier=${row.expected}`);
});


test('real plugin apply resolves inherited/explicit model tiers and discovers Ultrafast metadata', async () => {
  const { apply } = await load('@deepseek-ai/dsh-llm-pi-ai/lib/index.js');
  let adapter, discover;
  const replaceable = () => Object.assign(() => {}, { replace() {} });
  const ctx = {
    fiber: { entry: { options: { id: 'llm-pi-ai' } } },
    inject() {}, on() {}, get() {},
    llm: {
      registerAdapter(_ids, value) { adapter = value; return replaceable(); },
      registerConfigurableProviders() { return replaceable(); },
      registerModelDiscovery(_ns, value) { discover = value; },
    },
    logger: { warn() {}, error() {} },
  };
  apply(ctx, Config({ speedTier: 'fast', providers: { fixture: {
    api: 'openai-responses', baseURL: 'http://unused.invalid/v1',
    models: [
      { id: 'gpt-inherited' },
      { id: 'gpt-opt-out', serviceTier: 'standard' },
      { id: 'gpt-catalog', serviceTier: 'ultrafast', additional_speed_tiers: ['ultrafast'] },
    ],
  } } }));
  assert.equal(adapter.config.speedTier(), 'fast');
  const profile = adapter.config.profiles().get('fixture');
  assert.equal(profile.serviceTiers.has('gpt-inherited'), false);
  assert.equal(profile.serviceTiers.get('gpt-opt-out'), 'standard');
  const resolved = adapter.current().models.getModel('fixture', 'gpt-catalog');
  assert.equal(serviceTierForModel(resolved, 'standard', profile.serviceTiers.get('gpt-catalog')), 'ultrafast');
  const server = http.createServer((_req, res) => {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ data: [
      { id: 'gpt-one', service_tiers: [{ id: 'ultrafast' }] },
      { id: 'gpt-two', additional_speed_tiers: ['ULTRAFAST'] },
      { id: 'gpt-three', additional_speed_tiers: ['fast'] },
    ] }));
  });
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  try {
    const models = await discover({ baseURL: `http://127.0.0.1:${server.address().port}/v1`, api: 'openai-responses', apiKey: 'synthetic-key' });
    assert.deepEqual(models.map(row => row.additional_speed_tiers), [['ultrafast'], ['ultrafast'], undefined]);
  } finally { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); }
});


test('Codex routing hint overrides stale headers after final onPayload replacement', async () => {
  const { streamSimple } = await load('@earendil-works/pi-ai/dist/api/openai-codex-responses.js');
  const token = 'e30.' + Buffer.from(JSON.stringify({ 'https://api.openai.com/auth': { chatgpt_account_id: 'synthetic-account' } })).toString('base64url') + '.fake';
  let captured;
  const descriptor = { ...model('gpt-6-astra', 'openai-codex-responses'), name: 'fixture', reasoning: false, input: ['text'], contextWindow: 10000, maxTokens: 1000, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } };
  const result = await streamSimple(descriptor, { messages: [{ role: 'user', content: 'capture', timestamp: 0 }] }, {
    apiKey: token, transport: 'sse', maxRetries: 0,
    headers: { 'X-Codex-Routing-Hint': 'model=stale;tier=ultrafast' },
    onPayload: body => ({ ...body, model: 'gpt-final-model', service_tier: 'priority' }),
    fetch: async (input, init) => {
      const headers = new Headers(init?.headers ?? input.headers);
      const raw = init?.body ?? await input.arrayBuffer();
      const bytes = typeof raw === 'string' ? Buffer.from(raw) : Buffer.from(raw);
      const body = JSON.parse((headers.get('content-encoding') === 'zstd' ? zstdDecompressSync(bytes) : bytes).toString());
      captured = { body, hint: headers.get('x-codex-routing-hint') };
      return Response.json({ error: { message: 'synthetic capture' } }, { status: 400 });
    },
  }).result();
  assert.equal(result.stopReason, 'error');
  assert.equal(captured.body.model, 'gpt-final-model');
  assert.equal(captured.body.service_tier, 'priority');
  assert.equal(captured.hint, 'model=gpt-final-model;tier=priority');
});
