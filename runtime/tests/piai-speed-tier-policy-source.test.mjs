// Dependency-free policy regression tests; no install, build, or provider requests.
// These exercise the exact helper source added by piai-speed-tier.diff. The full
// SDK/request integration suite is piai-speed-tier.test.mjs (requires a patched prefix).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const patch = readFileSync(new URL('../patches/piai-speed-tier.diff', import.meta.url), 'utf8');
const additions = patch.split('\n').filter(line => line.startsWith('+') && !line.startsWith('+++')).map(line => line.slice(1)).join('\n');
const start = additions.indexOf('function catalogDeclaresUltrafast(');
const end = additions.indexOf('\n}', additions.indexOf('function codexRoutingHint(')) + 2;
assert.ok(start >= 0 && end > start);
const { serviceTierForModel, catalogDeclaresUltrafast, codexRoutingHint } = vm.runInNewContext(
  additions.slice(start, end) + '\n;({serviceTierForModel, catalogDeclaresUltrafast, codexRoutingHint})', { URL });
const model = (id, api = 'openai-responses', extra = {}) => ({ id, api, provider: 'fixture', ...extra });

test('standard omits service_tier; fast requests priority without changing the model', () => {
  for (const id of ['gpt-6-astra', 'gpt-5', 'gpt-6.1-sol']) {
    assert.equal(serviceTierForModel(model(id), 'standard'), undefined);
    assert.equal(serviceTierForModel(model(id), 'fast'), 'priority');
  }
});
test('Ultrafast uses Astra family or explicit catalog declarations; otherwise priority', () => {
  for (const id of ['gpt-6-astra', 'GPT-6-ASTRA-preview', 'openai/gpt-6-astra-plus']) assert.equal(serviceTierForModel(model(id), 'ultrafast'), 'ultrafast');
  for (const id of ['gpt-5', 'gpt-6.1-sol', 'gpt-6.1-sol-ultrafast']) assert.equal(serviceTierForModel(model(id), 'ultrafast'), 'priority');
  for (const metadata of [{ service_tiers: [{ id: 'ULTRAFAST' }] }, { additional_speed_tiers: ['ultrafast'] }]) {
    assert.equal(Boolean(catalogDeclaresUltrafast(metadata)), true);
    assert.equal(serviceTierForModel(model('gpt-catalog', 'openai-responses', metadata), 'ultrafast'), 'ultrafast');
  }
});
test('invalid catalog shapes do not claim Ultrafast', () => {
  for (const metadata of [{}, { service_tiers: null }, { service_tiers: ['ultrafast'] }, { additional_speed_tiers: ['fast'] }]) assert.equal(Boolean(catalogDeclaresUltrafast(metadata)), false);
});
test('model override takes precedence including explicit Standard opt-out', () => {
  assert.equal(serviceTierForModel(model('gpt-6-astra'), 'ultrafast', 'standard'), undefined);
  assert.equal(serviceTierForModel(model('gpt-6-astra'), 'standard', 'priority'), 'priority');
  assert.equal(serviceTierForModel(model('gpt-6-astra'), 'standard', 'ultrafast'), 'ultrafast');
});
test('protocol gates reject unsupported routes; xAI falls back to priority', () => {
  for (const api of ['openai-completions', 'anthropic-messages', 'google-generative-ai']) assert.equal(serviceTierForModel(model('gpt-6-astra', api), 'ultrafast'), undefined);
  assert.equal(serviceTierForModel(model('claude-sonnet'), 'ultrafast'), undefined);
  for (const api of ['openai-completions', 'openai-responses', 'openai-codex-responses']) {
    for (const metadata of [{ provider: 'xai' }, { baseUrl: 'https://api.x.ai/v1' }]) assert.equal(serviceTierForModel(model('custom', api, metadata), 'ultrafast'), 'priority');
    assert.equal(serviceTierForModel(model('grok-4', api), 'ultrafast'), 'priority');
  }
  assert.equal(serviceTierForModel(model('gpt-6-astra', 'openai-codex-responses'), 'ultrafast'), 'ultrafast');
});
test('Codex routing hint reflects final model and tier; no tier in Standard', () => {
  assert.equal(codexRoutingHint({ model: 'exact' }), 'model=exact');
  assert.equal(codexRoutingHint({ model: 'rewritten', service_tier: 'priority' }), 'model=rewritten;tier=priority');
  assert.equal(codexRoutingHint({}), undefined);
});
