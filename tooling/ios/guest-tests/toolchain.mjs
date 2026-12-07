// Lightweight fixture: node tooling/ios/guest-tests/toolchain.mjs (no --test, guest boot or installation).
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { installToolchainCommand, verifyToolchainCommand, toolchainScenarios } from '../engine-smoke/guest-toolchain.mjs';
import { safeScenario } from '../engine-smoke/guest-diagnostics.mjs';
import { guestDescription } from '../../../runtime/ios/guest/metadata.mjs';
import { GuestProvider } from '../../../runtime/ios/guest/provider.mjs';

assert.deepEqual(toolchainScenarios(), []);
assert.deepEqual(toolchainScenarios({ toolchain: true }), ['toolchain']);
assert.deepEqual(toolchainScenarios({ installToolchain: true }), ['toolchaininstall', 'toolchain']);
for (const scenario of ['toolchain', 'toolchaininstall']) assert.equal(safeScenario(scenario), scenario);
assert.match(installToolchainCommand, /timeout 180 apk add --no-cache git python3 curl ca-certificates/);
assert.doesNotMatch(verifyToolchainCommand, /apk add|apk upgrade|apk update/);
for (const tool of ['apk', 'git', 'python3', 'curl']) assert.ok(verifyToolchainCommand.includes(tool));
assert.match(verifyToolchainCommand, /SystemExit\(7\)/);
assert.match(verifyToolchainCommand, /host-to-python/);
const description = guestDescription({ available: true, enforcement: 'partial' });
assert.match(description, /linux_root_write/);
assert.match(description, /不能从环境可用推断已安装/);
const root = realpathSync(mkdtempSync(join(tmpdir(), 'dsh-toolchain-fixture-')));
try {
  const workspace = join(root, 'workspace'), temporary = join(root, 'temporary');
  mkdirSync(workspace); mkdirSync(temporary);
  const requests = [];
  const provider = new GuestProvider({ temporaryRoot: temporary, channel: {
    exec(request) { requests.push(request); return { finished: Promise.resolve({ exitCode: 7, signal: null, resourcesSettled: true }), signal() {} }; },
  } });
  const args = { decision: { route: 'guest' }, argv: ['bash', '-c', verifyToolchainCommand], policy: { mode: 'workspace-write', workspaceRoot: workspace }, cwd: workspace, graceMs: 10, output() {} };
  assert.equal((await provider.execute(args)).exitCode, 7);
  assert.equal(requests[0].rootWritable, false);
  assert.equal(requests[0].cwd, '/workspace');
  assert.deepEqual(requests[0].argv, ['/bin/sh', '-c', verifyToolchainCommand]);
  assert.equal(requests[0].mounts[0].host, workspace);
  assert.equal(requests[0].mounts[0].guest, '/workspace');
  await provider.execute({ ...args, argv: ['bash', '-c', installToolchainCommand], rootPermission: { expectedRootDevice: '1', expectedRootInode: '2' } });
  assert.equal(requests[1].rootWritable, true);
  assert.equal(requests[1].expectedRootInode, '2');
  await provider.dispose();
} finally { rmSync(root, { recursive: true, force: true }); }
const repo = fileURLToPath(new URL('../../../', import.meta.url));
const texts = ['zh', 'en'].map(locale => JSON.parse(readFileSync(join(repo, `app/lib/l10n/parts/ios_${locale}.arb`), 'utf8')).iosLinuxToolsBody);
for (const text of texts) {
  assert.match(text, /apk add --no-cache git python3 curl ca-certificates/);
  assert.match(text, /linux_root_write/);
  assert.match(text, /\/workspace/);
}
console.log('PASS: toolchain fixture (routing, grants, exit propagation, opt-in and bilingual guide); no real guest/tool installation tested');
