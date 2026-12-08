import assert from 'node:assert/strict';
import test from 'node:test';
import { commandEnvironmentFor } from '../../../runtime/ios/process/command-environment.mjs';
import { guestEnvironment } from '../../../runtime/ios/guest/paths.mjs';

const policy = Object.freeze({ mode: 'workspace-write' });

test('trusted virtual shell and direct Node read a new snapshot each call', () => {
  const previous = process.env.EXAMPLE;
  let reads = 0;
  const read = () => JSON.stringify(++reads === 1 ? { EXAMPLE: 'quoted $text\n字' } : {});
  assert.deepEqual(commandEnvironmentFor(undefined, 'bash', read), {});
  assert.deepEqual(commandEnvironmentFor(policy, 'rg', read), {});
  const first = commandEnvironmentFor(policy, 'bash', read);
  assert.deepEqual(first, { EXAMPLE: 'quoted $text\n字' });
  assert(Object.isFrozen(first));
  assert.deepEqual(commandEnvironmentFor(policy, 'node', read), {});
  assert.equal(reads, 2);
  assert.equal(process.env.EXAMPLE, previous);
});

test('bad native snapshots fail without including values', () => {
  for (const snapshot of ['not-json', '[]', '{"EXAMPLE":8}', '{"BAD=NAME":"secret"}', '{"EXAMPLE":"text\\u0000"}']) {
    assert.throws(() => commandEnvironmentFor(policy, 'node', () => snapshot), {
      code: 'ERR_IOS_COMMAND_ENV_UNAVAILABLE', message: 'Command environment variables are unavailable',
    });
  }
});

test('guest accepts the explicit command snapshot but not arbitrary parent variables', () => {
  const guest = guestEnvironment({ TERM: 'ansi', APP_PRIVATE: 'do-not-copy' }, '/workspace', {
    EXAMPLE: 'chosen value', PATH: 'does not overwrite the fixed guest default',
  });
  assert.equal(guest.EXAMPLE, 'chosen value');
  assert.equal(guest.APP_PRIVATE, undefined);
  assert.equal(guest.TERM, 'ansi');
  assert.equal(guest.PWD, '/workspace');
  assert.equal(guest.PATH, '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin');
});
