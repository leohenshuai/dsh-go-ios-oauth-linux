import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { Worker } from 'node:worker_threads';

const generated = process.env.DSH_IOS_NODE_TEST_ROOT;
if (!generated) throw new Error('Generate fixtures with node-file-policy-generate.py, then set DSH_IOS_NODE_TEST_ROOT');
const root = fs.realpathSync(resolve(generated));
const workspace = join(root, 'fixture/workspace'), temporary = join(root, 'fixture/temporary');
const external = join(root, 'fixture/external/attachment.txt');
const workerEntry = new URL('../../../runtime/tests/fixtures/ios-node-file-worker.mjs', import.meta.url);

async function run(t, mode, source, variant = 'base') {
  const pathsModule = pathToFileURL(join(root, variant, 'runtime/ohos/process/node-worker-paths.mjs')).href;
  const worker = new Worker(workerEntry, { workerData: {
    pathsModule, config: { roots: [workspace, temporary], workspaceRoots: [workspace], cwd: workspace,
      readOnly: mode === 'read-only', ...(mode === undefined ? {} : { filePolicy: { mode } }) },
    source: `import assert from 'node:assert/strict';import fs from 'node:fs';import fsp from 'node:fs/promises';
      const external=${JSON.stringify(external)};const workspace=${JSON.stringify(workspace)};${source}`,
  }, stdout: true, stderr: true });
  t.after(() => worker.terminate());
  const errors = [], output = [], stderr = [];
  worker.on('error', error => errors.push(error));
  worker.stdout.on('data', chunk => output.push(chunk));
  worker.stderr.on('data', chunk => stderr.push(chunk));
  const timeout = setTimeout(() => { errors.push(new Error('Worker timed out')); void worker.terminate(); }, 15000);
  const code = await new Promise(resolve => worker.once('exit', resolve));
  clearTimeout(timeout);
  assert.equal(code, 0, errors.map(error => error.stack).join('\n') + Buffer.concat(stderr));
  assert.deepEqual(errors, []);
  assert.match(Buffer.concat(output).toString(), /POLICY_OK/);
}

for (const mode of ['read-only', 'workspace-write', 'danger-full-access']) {
  test(`${mode}: native reads outside synthetic workspace keep all Node API forms`, async t => {
    await run(t, mode, `
      assert.equal(fs.readFileSync(external,'utf8'),'USER_UPLOAD');
      assert.equal(await new Promise((res,rej)=>fs.readFile(external,'utf8',(e,v)=>e?rej(e):res(v))),'USER_UPLOAD');
      assert.equal(await fsp.readFile(external,'utf8'),'USER_UPLOAD');
      assert.equal(await (await fs.openAsBlob(external)).text(),'USER_UPLOAD');
      const chunks=[];for await(const c of fs.createReadStream(external))chunks.push(c);
      assert.equal(Buffer.concat(chunks).toString(),'USER_UPLOAD');
      const fd=fs.openSync(external,'r');assert.equal(fs.readFileSync(fd,'utf8'),'USER_UPLOAD');fs.closeSync(fd);
      const handle=await fsp.open(external,'r');assert.equal(await handle.readFile('utf8'),'USER_UPLOAD');await handle.close();
      assert.throws(()=>process.chdir(external.replace('/attachment.txt','')),{code:'EACCES'});
      console.log('POLICY_OK');`);
  });
}

for (const mode of ['read-only', 'workspace-write']) {
  test(`${mode}: external read descriptors never acquire write authority`, async t => {
    await run(t, mode, `
      for(const action of [()=>fs.writeFileSync(external,'BAD'),()=>fs.openSync(external,'r+'),
        ()=>fs.truncateSync(external),()=>fs.unlinkSync(external),()=>fs.chmodSync(external,0o600),
        ()=>fs.renameSync(external,workspace+'/moved'),()=>fs.linkSync(external,workspace+'/hardlink')])
        assert.throws(action,{code:'EACCES'});
      const fd=fs.openSync(external,'r');
      for(const action of [()=>fs.fchmodSync(fd,0o600),()=>fs.ftruncateSync(fd),()=>fs.writeFileSync(fd,'BAD'),
        ()=>fs.createWriteStream('ignored',{fd}),()=>new fs.Utf8Stream({fd})])assert.throws(action,{code:'EACCES'});
      fs.closeSync(fd);
      const h=await fsp.open(external,'r');
      for(const action of [()=>h.chmod(0o600),()=>h.truncate(),()=>h.writeFile('BAD')])await assert.rejects(action,{code:'EACCES'});
      assert.throws(()=>h.createWriteStream(),{code:'EACCES'});
      await assert.rejects(Object.getPrototypeOf(h).chmod.call(h,0o600),{code:'EACCES'});
      await assert.rejects(Object.getPrototypeOf(h).utimes.call(h,0,0),{code:'EACCES'});
      assert.equal(Reflect.deleteProperty(Object.getPrototypeOf(h),'chmod'),false);await h.close();
      assert.equal(await fsp.readFile(external,'utf8'),'USER_UPLOAD');console.log('POLICY_OK');`);
  });
}

test('workspace-write: copy reads source, confines destination; workspace writes remain usable', async t => {
  await run(t, 'workspace-write', `
    fs.copyFileSync(external,'copy-sync');assert.equal(fs.readFileSync('copy-sync','utf8'),'USER_UPLOAD');
    await fsp.copyFile(external,'copy-promise');
    await new Promise((res,rej)=>fs.copyFile(external,'copy-callback',e=>e?rej(e):res()));
    fs.cpSync(external,'cp-sync');await fsp.cp(external,'cp-promise');
    assert.throws(()=>fs.copyFileSync('input.txt',external),{code:'EACCES'});
    await assert.rejects(fsp.cp('input.txt',external),{code:'EACCES'});
    fs.writeFileSync('written','OK');const h=await fsp.open('written','r+');await h.writeFile('YES');await h.close();
    assert.equal(fs.readFileSync('written','utf8'),'YES');console.log('POLICY_OK');`);
});

test('read-only: copying to workspace and opening workspace for writing still fail', async t => {
  await run(t, 'read-only', `
    assert.throws(()=>fs.copyFileSync(external,'denied'),{code:'EACCES'});
    await assert.rejects(fsp.copyFile(external,'denied'),{code:'EACCES'});
    assert.throws(()=>fs.openSync('input.txt','r+'),{code:'EACCES'});console.log('POLICY_OK');`);
});

test('danger-full-access: explicit per-call mode permits native host file writes', async t => {
  await run(t, 'danger-full-access', `
    const target=external+'.test-output';fs.writeFileSync(target,'FULL');assert.equal(fs.readFileSync(target,'utf8'),'FULL');
    const fd=fs.openSync(target,'r');fs.fchmodSync(fd,0o600);fs.closeSync(fd);fs.unlinkSync(target);
    console.log('POLICY_OK');`);
});

test('missing policy keeps the original raw/plugin workspace-only scope', async t => {
  await run(t, undefined, `assert.throws(()=>fs.readFileSync(external),{code:'EACCES'});console.log('POLICY_OK');`);
});

for (const mode of ['read-only', 'workspace-write']) {
  test(`${mode}: readFile write flags cannot truncate or create external files`, async t => {
    await run(t, mode, `
      for(const flag of ['w','w+','a','a+','r+']) {
        assert.throws(()=>fs.readFileSync(external,{flag}),{code:'EACCES'});
        await assert.rejects(fsp.readFile(external,{flag}),{code:'EACCES'});
        await assert.rejects(new Promise((res,rej)=>fs.readFile(external,{flag},(e,v)=>e?rej(e):res(v))),{code:'EACCES'});
      }
      const absent=external+'.must-not-create';
      assert.throws(()=>fs.readFileSync(absent,{flag:'a+'}),{code:'EACCES'});
      await assert.rejects(fsp.readFile(absent,{flag:'w+'}),{code:'EACCES'});
      assert.equal(fs.existsSync(absent),false);
      assert.equal(fs.readFileSync(external,'utf8'),'USER_UPLOAD');console.log('POLICY_OK');`);
  });
}

test('parent traversal never widens workspace-write effects', async t => {
  await run(t, 'workspace-write', `
    assert.throws(()=>fs.writeFileSync('../external/attachment.txt','BAD'),{code:'EACCES'});
    assert.throws(()=>fs.copyFileSync('input.txt','../external/attachment.txt'),{code:'EACCES'});
    console.log('POLICY_OK');`);
});

test('symlink targets never widen workspace-write effects', async t => {
  if (!fs.existsSync(join(workspace,'escape'))) return t.skip('host filesystem cannot create symlink fixture');
  await run(t, 'workspace-write', `
    assert.equal(fs.readFileSync('escape/attachment.txt','utf8'),'USER_UPLOAD');
    for(const path of ['escape/attachment.txt','../external/attachment.txt'])
      assert.throws(()=>fs.writeFileSync(path,'BAD'),{code:'EACCES'});
    assert.throws(()=>fs.cpSync('input.txt','escape/attachment.txt'),{code:'EACCES'});console.log('POLICY_OK');`);
});

for (const variant of ['base', 'guest']) {
  test(`${variant}: approved Node can read an external gzip archive without changing it`, async t => {
    await run(t, 'workspace-write', `
      import { gunzipSync } from 'node:zlib';
      const path=external.replace(/\\.txt$/, '.tar.gz');
      const bytes=gunzipSync(fs.readFileSync(path));
      assert.equal(bytes.subarray(0,9).toString(),'hello.txt');
      assert.equal(bytes.subarray(512,523).toString(),'USER_UPLOAD');
      assert.throws(()=>fs.openSync(path,'r+'),{code:'EACCES'});
      console.log('POLICY_OK');`, variant);
  });

  test(`${variant}: generated Node routes carry only the trusted per-call policy`, () => {
    const processDir = join(root, variant, 'runtime/ohos/process');
    for (const name of ['runtime.mjs','worker.mjs','node-command.mjs','node-script.mjs']) {
      assert.match(fs.readFileSync(join(processDir, name), 'utf8'), /filePolicy/);
    }
    const runtime = fs.readFileSync(join(processDir, 'runtime.mjs'), 'utf8');
    assert.match(runtime, /filePolicy: policy/);
    assert.match(runtime, /policy = prepared.policy/);
    assert.match(runtime, /\['read-only', 'workspace-write', 'danger-full-access'\]\.includes\(policy\.mode\)/);
  });
}
