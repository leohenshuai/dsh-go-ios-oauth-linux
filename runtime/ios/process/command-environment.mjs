// The native binding is present only in the embedded iOS host. Desktop tests
// using the composed files do not have it. Resolve once, but read on every call.
const native = (() => {
  try { return process._linkedBinding('dsh_ios_command_environment'); }
  catch { return undefined; }
})();

const empty = Object.freeze({});

export function commandEnvironmentFor(policy, command, read = native?.read) {
  // Only callers with a consumed policy ticket may populate an execution env.
  // Raw/plugin spawns and e.g. search utilities need no credentials.
  if (!policy || (command !== 'bash' && command !== 'node') || !read) return empty;
  let entries;
  try {
    const data = JSON.parse(read());
    if (!data || Array.isArray(data) || typeof data !== 'object') throw new TypeError();
    entries = Object.entries(data);
    if (!entries.every(([key, value]) => /^[A-Za-z_][A-Za-z0-9_]*$/.test(key)
      && typeof value === 'string' && !value.includes('\0'))) throw new TypeError();
  } catch {
    // Never reveal a value in a parse error or the shell tool's error output.
    throw Object.assign(new Error('Command environment variables are unavailable'), { code: 'ERR_IOS_COMMAND_ENV_UNAVAILABLE' });
  }
  return Object.freeze(Object.fromEntries(entries));
}
