// Startup smoke test for the actual expanded, packaged iOS runtime.
// Importing only raw sources misses manifest/loader drift at installed startup.
import assert from 'node:assert/strict';
import { readFileSync, realpathSync, statSync } from 'node:fs';
import { isAbsolute, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

assert(process.argv[2], 'Pass the expanded runtime files directory');
const prefix = realpathSync(resolve(process.argv[2]));
assert(statSync(prefix).isDirectory());
const guest = join(prefix, 'runtime/ios/guest');
const mapping = JSON.parse(readFileSync(join(guest, 'overrides.json'), 'utf8'));
assert(mapping && typeof mapping === 'object' && !Array.isArray(mapping));
for (const [source, target] of Object.entries(mapping)) {
  assert(source && !isAbsolute(source) && !source.includes('\\') && !source.includes('\0') && !source.split('/').some(part => part === '..' || part === '.'));
  assert.equal(target, 'runtime/ios/guest/overrides/' + source);
  assert(statSync(join(prefix, source)).isFile(), 'Missing original module: ' + source);
  assert(statSync(join(prefix, target)).isFile(), 'Missing generated override: ' + target);
}
// Check the packed ordinary iOS modules before installing any guest hooks.
const packaged = name => readFileSync(join(prefix, name), 'utf8');
for (const name of ['runtime.mjs', 'worker.mjs', 'node-command.mjs', 'node-script.mjs']) {
  assert.match(packaged('runtime/ohos/process/' + name), /filePolicy/,
    `Missing trusted Node policy propagation without the guest: ${name}`);
}
assert.match(packaged('runtime/ohos/process/node-worker-paths.mjs'), /createNodeFilePolicy/);
const executor = packaged('node_modules/@deepseek-ai/dsh-bash-sandbox/lib/index.js');
assert.doesNotMatch(executor, /mode === "danger-full-access"[^\n]*super\.execute\(spec\)/,
  'iOS full-access shell bypasses the trusted one-use ticket without the guest');
assert.match(executor, /await this\.confine\(spec\.command,/);
// Execute the same first import used by the installed guest preload. Retain
// the loader's fixed whitelist checks; never derive approval from the manifest.
await import(pathToFileURL(join(guest, 'overrides.mjs')).href);
const command = await import(pathToFileURL(join(prefix, 'runtime/ohos/process/node-command.mjs')).href);
const script = await import(pathToFileURL(join(prefix, 'runtime/ohos/process/node-script.mjs')).href);
const paths = await import(pathToFileURL(join(prefix, 'runtime/ohos/process/node-worker-paths.mjs')).href);
assert.equal(typeof command.nodeCommand, 'function');
assert.equal(typeof script.createNodeScriptWorker, 'function');
assert.equal(typeof paths.installNodeWorkerPaths, 'function');
assert.match(command.nodeCommand.toString(), /filePolicy/, 'Node command did not use the iOS override');
assert.match(script.createNodeScriptWorker.toString(), /filePolicy/, 'Node Worker factory did not use the iOS override');
assert.match(paths.installNodeWorkerPaths.toString(), /createNodeFilePolicy/, 'Node path policy did not use the iOS override');
console.log('Installed guest override startup smoke passed: ' + Object.keys(mapping).length + ' fixed modules, including all Node policy overrides.');
