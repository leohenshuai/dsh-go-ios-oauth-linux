import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join } from 'node:path';
import { runInNewContext } from 'node:vm';

const root = process.env.DSH_GPT62_TEST_ROOT;
if (!root) throw new Error('Run piai-gpt62-models.test.py with DSH_GPT62_TEST_ROOT first');
const provider = join(root, 'node_modules/@earendil-works/pi-ai/dist');
const source = fs.readFileSync(join(provider, 'api/openai-codex-responses.js'), 'utf8');
const begin = source.indexOf('function buildRequestBody(');
const end = source.indexOf('function getServiceTierCostMultiplier(', begin);
assert(begin > 0 && end > begin, 'Pinned request builder must be found exactly');
// Execute the actual patched request builder; stub only transcript dependencies,
// not the payload logic under test. No real credentials or network requests.
const build = runInNewContext(source.slice(begin, end) + '\nbuildRequestBody', {
  createGrammarToolInputProperties: () => ({}), getDeclaredTools: () => [],
  resolveTranscriptTools: context => ({ requestTools: context.tools ?? [] }),
  getResponsesToolSupport: value => value,
  convertResponsesMessages: (_model, context) => context.messages,
  convertResponsesTools: value => value,
  getInitialSystemMessage: messages => messages.find(row => row.role === 'system'),
  getSystemMessageText: message => message.content,
  CODEX_TOOL_CALL_PROVIDERS: new Set(),
});
const groups = JSON.parse(fs.readFileSync(join(provider, 'providers/data/openai-codex.json'), 'utf8'));
const catalog = groups['openai-codex-responses'];
const normalize = value => JSON.parse(JSON.stringify(value));

for (const id of ['gpt-6.2-astra', 'gpt-6.2-sol']) {
  test(`${id}: reviewer temperature defaults are omitted, exact model and payload survive`, () => {
    const model = catalog['chat:' + id];
    const messages = [{ role: 'system', content: 'Review the change' }, { role: 'user', content: 'Input' }];
    const body = build(model, { messages, tools: [] }, { temperature: 0, reasoningEffort: 'high' }, 'session');
    assert.equal(body.model, id);
    assert.equal(Object.hasOwn(body, 'temperature'), false);
    assert.equal(body.reasoning.effort, 'high');
    assert.equal(body.instructions, 'Review the change');
    assert.equal(body.store, false);assert.equal(body.stream, true);
    assert.deepEqual(normalize(body.input), messages);
  });
  test(`${id}: every declared reasoning level keeps its exact upstream wire mapping`, () => {
    const model = catalog['chat:' + id];
    for (const [level, wire] of Object.entries(model.thinkingLevelMap)) {
      if (wire === null) continue;
      const body = build(model, { messages: [], tools: [] }, { reasoningEffort: level, temperature: 0.7 }, undefined);
      assert.equal(body.reasoning.effort, wire, level);
      assert.equal(Object.hasOwn(body, 'temperature'), false);
    }
  });
  test(`${id}: tool requests retain tools and selection`, () => {
    const tools = [{ type: 'function', name: 'lookup', parameters: { type: 'object' } }];
    const body = build(catalog['chat:' + id], { messages: Object.assign([], { tools }) },
      { toolChoice: 'required', reasoningEffort: 'max', temperature: 1 }, undefined);
    assert.deepEqual(normalize(body.tools), tools);
    assert.equal(body.tool_choice, 'required');
    assert.equal(body.reasoning.effort, 'max');
  });
}

const speedPatch = fs.readFileSync(new URL('../patches/piai-speed-tier.diff', import.meta.url), 'utf8');
const additions = speedPatch.split('\n').filter(line => line.startsWith('+') && !line.startsWith('+++')).map(line => line.slice(1)).join('\n');
const speedStart = additions.indexOf('function catalogDeclaresUltrafast(');
const speedEnd = additions.indexOf('\n}', additions.indexOf('function codexRoutingHint(')) + 2;
const speedPolicy = runInNewContext(additions.slice(speedStart, speedEnd) + '\n;({serviceTierForModel,codexRoutingHint})', { URL });
const payloadStart = additions.indexOf('onPayload: (body) => {');
const payloadEnd = additions.indexOf('},', payloadStart) + 2;
assert(payloadStart > 0 && payloadEnd > payloadStart);
const headerStart = source.indexOf('for (const headers of [sseHeaders, websocketHeaders]) {');
const headerEnd = source.indexOf('const bodyJson =', headerStart);
assert(headerStart > 0 && headerEnd > headerStart, 'Feature routing headers must survive the backport');
for (const id of ['gpt-6.2-astra', 'gpt-6.2-sol']) {
  test(`${id}: existing speed onPayload and SSE/WebSocket routing hints survive`, () => {
    const model = catalog['chat:' + id];
    for (const [speed, override] of [['standard'], ['fast'], ['ultrafast'], ['ultrafast','standard']]) {
      const serviceTier = speedPolicy.serviceTierForModel(model, speed, override);
      assert.equal(serviceTier, speed === 'standard' || override === 'standard' ? undefined : 'priority');
      const body = build(model, { messages: [], tools: [] }, { temperature: 0, serviceTier: 'ultrafast' }, undefined);
      const onPayload = runInNewContext('({' + additions.slice(payloadStart, payloadEnd) + '}).onPayload', { serviceTier });
      onPayload(body);
      const sseHeaders = new Headers({ 'x-codex-routing-hint': 'stale-user-hint' });
      const websocketHeaders = new Headers({ 'x-codex-routing-hint': 'stale-user-hint' });
      runInNewContext(source.slice(headerStart, headerEnd), { body, sseHeaders, websocketHeaders });
      for (const headers of [sseHeaders, websocketHeaders]) assert.equal(headers.get('x-codex-routing-hint'), speedPolicy.codexRoutingHint(body));
      assert.equal(body.model,id);assert.equal(body.service_tier,serviceTier);
      assert.equal(Object.hasOwn(body,'temperature'),false);
    }
  });
}

test('pre-existing Codex model preserves explicitly supplied temperature', () => {
  const model = catalog['chat:gpt-5.6-sol'];
  assert(model);
  const body = build(model, { messages: [], tools: [] }, { temperature: 0.25 }, undefined);
  assert.equal(body.temperature, 0.25);
});

test('API and Codex retain different authoritative context windows and effort maps', () => {
  const api = JSON.parse(fs.readFileSync(join(provider, 'providers/data/openai.json'), 'utf8'))['openai-responses'];
  assert.equal(api['chat:gpt-6.2-sol'].contextWindow, 272000);
  assert.equal(catalog['chat:gpt-6.2-sol'].contextWindow, 500000);
  assert.equal(api['chat:gpt-6.2-sol-healthcare'].contextWindow, 1050000);
  assert.equal(api['chat:gpt-6.2-sol'].thinkingLevelMap.minimal, null);
  assert.equal(catalog['chat:gpt-6.2-sol'].thinkingLevelMap.minimal, 'low');
});
