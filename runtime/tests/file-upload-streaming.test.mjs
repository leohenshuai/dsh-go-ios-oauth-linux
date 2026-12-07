import assert from 'node:assert/strict';
import { readFile, mkdtemp, mkdir, readdir, rm, open, unlink, stat } from 'node:fs/promises';
import { constants } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import { join, dirname, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import vm from 'node:vm';
import test from 'node:test';

// Tests the actual locked Host staging kernel, not a reimplementation. Set
// these to the unpacked 0.2.2-rc.1 package files; no runtime build is needed.
const localPath = process.env.DSH_ATTACHMENT_LOCAL_JS;
const uploadPath = process.env.DSH_FILE_UPLOAD_JS;
const enabled = Boolean(localPath && uploadPath);
const local = enabled ? await readFile(localPath, 'utf8') : '';
const upload = enabled ? await readFile(uploadPath, 'utf8') : '';
function fn(source, name) {
  const start = source.indexOf(`async function ${name}(`);
  assert.ok(start >= 0, `missing ${name}`);
  const end = source.indexOf('\n}', start) + 2;
  assert.ok(end > start);
  return source.slice(start, end);
}
function kernel() {
  class AttachmentError extends Error {}
  const scope = vm.createContext({
    open, unlink, constants, createHash, randomUUID, join, dirname, resolve,
    AttachmentError,
    // The durability barrier is outside this streaming kernel test.
    ensureDurableHome: async path => { await mkdir(path, { recursive: true }); return path; },
    ensureDurableDirectory: async path => mkdir(path, { recursive: true }),
  });
  vm.runInContext(`${fn(local, 'removeTemporary')}\n${fn(local, 'stageImmutableObject')}\nthis.stage = stageImmutableObject;`, scope);
  return scope.stage;
}

test('locked Host stages >200 MiB with bounded producer memory', { skip: !enabled }, async () => {
  const root = await mkdtemp(join(tmpdir(), 'dsh-stream-test-'));
  try {
    const stage = kernel();
    const block = Buffer.alloc(64 * 1024, 17);
    const count = 201 * 16 + 1;
    const baseline = process.memoryUsage().external;
    let peak = baseline;
    async function* data() {
      for (let i = 0; i < count; i++) {
        peak = Math.max(peak, process.memoryUsage().external);
        yield block;
      }
    }
    const result = await stage(root, data());
    assert.equal(result.bytes, count * block.length);
    assert.ok(result.bytes > 200 * 1024 * 1024);
    assert.equal((await stat(result.path)).size, result.bytes);
    assert.ok(peak - baseline < 16 * 1024 * 1024, `external-memory growth: ${peak - baseline}`);
    await unlink(result.path);
    assert.deepEqual(await readdir(join(root, 'tmp')), []);
  } finally { await rm(root, { recursive: true, force: true }); }
});

for (const failure of ['source failure', 'cancel']) {
  test(`locked Host cleans partial spool on ${failure}`, { skip: !enabled }, async () => {
    const root = await mkdtemp(join(tmpdir(), 'dsh-stream-test-'));
    const abort = new AbortController();
    try {
      async function* data() {
        yield Buffer.alloc(64 * 1024);
        if (failure === 'cancel') abort.abort(new Error('cancelled'));
        else throw new Error('source failed');
        yield Buffer.alloc(64 * 1024);
      }
      await assert.rejects(kernel()(root, data(), abort.signal));
      assert.deepEqual(await readdir(join(root, 'tmp')), []);
    } finally { await rm(root, { recursive: true, force: true }); }
  });
}

test('locked binary route and storage have no ordinary-file 200 MiB policy', { skip: !enabled }, () => {
  assert.match(upload, /requestBody: "streaming"/);
  assert.match(upload, /saveFileStream\(/);
  const storage = fn(local, 'stageImmutableObject');
  assert.match(storage, /await handle.writeFile\(chunk\)/);
  assert.doesNotMatch(storage, /200\s*\*|209715200|Buffer\.concat/);
  assert.match(local, /DEFAULT_MAX_MESSAGE_IMAGE_BYTES = 200 \* 1024 \* 1024/);
});
