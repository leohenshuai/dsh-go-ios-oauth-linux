// Exercise the actual installed loader in isolated Workers, not a copied validator.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { pathToFileURL } from 'node:url';
import { Worker } from 'node:worker_threads';

const prefix = process.env.DSH_TEST_PREFIX;
assert(prefix, 'Pass DSH_TEST_PREFIX from the unpacked iOS runtime ZIP');
const guest = join(resolve(prefix), 'runtime/ios/guest');
const loader = fs.readFileSync(join(guest, 'overrides.mjs'), 'utf8');
const mapping = JSON.parse(fs.readFileSync(join(guest, 'overrides.json'), 'utf8'));
const nodes = new Set(['runtime/ohos/process/node-command.mjs', 'runtime/ohos/process/node-script.mjs', 'runtime/ohos/process/node-worker-paths.mjs']);
for (const source of nodes) assert(Object.hasOwn(mapping, source), 'Packaged Node override is missing: ' + source);

async function launch(t, values = mapping, source = loader) {
  const root = fs.mkdtempSync(join(process.env.DSH_OVERRIDE_TEST_TMPDIR ?? tmpdir(), 'guest-loader-contract-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const directory = join(root, 'runtime/ios/guest');
  fs.mkdirSync(directory, { recursive: true });
  const entry = join(directory, 'overrides.mjs');
  fs.writeFileSync(entry, source);
  fs.writeFileSync(join(directory, 'overrides.json'), JSON.stringify(values));
  const worker = new Worker(pathToFileURL(entry), { stdout: true, stderr: true });
  t.after(() => worker.terminate());
  worker.stdout.resume();worker.stderr.resume();
  const errors = [];
  worker.on('error', error => errors.push(error.message));
  const deadline = setTimeout(() => { errors.push('Worker timed out'); void worker.terminate(); }, 10000);
  const code = await new Promise(resolve => worker.once('exit', resolve));
  clearTimeout(deadline);
  return { code, errors };
}
function rejected(result) {
  assert.equal(result.code, 1);
  assert.match(result.errors.join('\n'), /Guest override manifest differs from the fixed iOS module whitelist/);
}

test('actual packaged manifest passes the actual installed loader', async t => {
  const result = await launch(t);
  assert.deepEqual(result, { code: 0, errors: [] });
});
test('old nine-entry whitelist reproduces the reported installed startup crash', async t => {
  const declaration = /const approved = new Set\((\[[\s\S]*?\])\);/;
  const values = JSON.parse(loader.match(declaration)[1]);
  const old = values.filter(value => !nodes.has(value));
  assert.equal(old.length, 9);
  const source = loader.replace(declaration, 'const approved = new Set(' + JSON.stringify(old) + ');');
  rejected(await launch(t, mapping, source));
});
test('missing approved source remains rejected', async t => {
  const values = { ...mapping };delete values[[...nodes][0]];
  rejected(await launch(t, values));
});
test('unknown source remains rejected even with the same entry count', async t => {
  const values = { ...mapping };delete values[[...nodes][0]];
  values['runtime/unapproved.mjs'] = 'runtime/ios/guest/overrides/runtime/unapproved.mjs';
  rejected(await launch(t, values));
});
test('replacement path redirection remains rejected', async t => {
  const values = { ...mapping, [[...nodes][0]]: '../outside.mjs' };
  rejected(await launch(t, values));
});
