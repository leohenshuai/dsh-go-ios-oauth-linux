// Read-only checks for in-process Node hosts without an authorized OS temp dir.
// This is not a substitute for toolchain.mjs or the real Simulator smoke.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installToolchainCommand, verifyToolchainCommand, toolchainScenarios } from '../engine-smoke/guest-toolchain.mjs';
import { safeScenario } from '../engine-smoke/guest-diagnostics.mjs';
import { guestDescription } from '../../../runtime/ios/guest/metadata.mjs';
import { startGuestModel } from '../engine-smoke/guest-model.mjs';
assert.equal(typeof startGuestModel, 'function'); // Import only; never start HTTP/native work.
assert.deepEqual(toolchainScenarios(), []);
assert.deepEqual(toolchainScenarios({ toolchain: true }), ['toolchain']);
assert.deepEqual(toolchainScenarios({ installToolchain: true }), ['toolchaininstall', 'toolchain']);
for (const name of ['toolchain', 'toolchaininstall']) assert.equal(safeScenario(name), name);
assert.match(installToolchainCommand, /timeout 180 apk add --no-cache git python3 curl ca-certificates/);
assert.match(installToolchainCommand, /toolchain-install-ok/);
assert.match(verifyToolchainCommand, /SystemExit\(7\)/);
assert.doesNotMatch(verifyToolchainCommand, /apk add|apk upgrade|apk update/);
assert.match(guestDescription({ available: true, enforcement: 'partial' }), /linux_root_write/);
const read = path => readFileSync(new URL(path, import.meta.url), 'utf8');
for (const locale of ['en', 'zh']) {
  const arb = JSON.parse(read(`../../../app/lib/l10n/parts/ios_${locale}.arb`));
  for (const key of ['iosLinuxToolsCopy', 'iosLinuxToolsCopied', 'iosLinuxToolsCopyFailed']) assert.equal(typeof arb[key], 'string');
  const text = arb.iosLinuxToolsBody;
  assert.match(text, /apk add --no-cache git python3 curl ca-certificates/);
  assert.match(text, /linux_root_write/);
  assert.match(text, /\/workspace/);
}
const drive = read('../engine-smoke/guest-drive.mjs');
assert.match(drive, /cpSync\(rootfs, copy, \{ recursive: true, force: false, errorOnExist: true \}\)/);
assert.match(drive, /mode==='toolchaininstall'\?300000:120000/);
assert.match(drive, /toolchain-python\.txt/);
console.log('PASS: read-only toolchain opt-in, model import, bilingual guidance and smoke wiring contracts (not native/tool execution)');
