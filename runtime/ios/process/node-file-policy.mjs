// iOS Node file effects follow the per-call DSH policy, not the Linux mount set.
// No policy means a plugin/raw invocation: retain the original scoped boundary.
// This is a compatibility fence inside the App sandbox, not an OS security sandbox.
import { isAbsolute } from 'node:path';

const inside = (root, path) => path === root || path.startsWith(root + '/');
const invalid = () => Object.assign(new Error('Invalid iOS Node file policy'), { code: 'EACCES' });

// Guard the prototype in this dedicated Worker as well as normal method calls:
// defining only own methods lets prototype.chmod.call(readHandle) mutate a file.
export function createNodeFileHandleGuard(requireDescriptor, denied, readOnly) {
  const guarded = new WeakSet();
  const methods = ['appendFile', 'chmod', 'chown', 'datasync', 'sync', 'truncate', 'utimes',
    'write', 'writeFile', 'writev', 'createWriteStream', 'writer'];
  return handle => {
    const prototype = Object.getPrototypeOf(handle);
    if (guarded.has(prototype)) return;
    for (const name of methods) {
      const original = prototype[name];
      if (typeof original !== 'function') continue;
      const check = receiver => {
        if (readOnly || !requireDescriptor(receiver).writable) throw denied();
      };
      const value = ['createWriteStream', 'writer'].includes(name)
        ? function (...args) { check(this); return Reflect.apply(original, this, args); }
        : async function (...args) { check(this); return Reflect.apply(original, this, args); };
      Object.defineProperty(prototype, name, { configurable: false, writable: false, value });
    }
    guarded.add(prototype);
  };
}

export function createNodeFilePolicy(policy, roots, realpath, stat, readOnly) {
  if (policy === undefined) return (path, _write = false) => roots.some(root => inside(root, path));
  if (!policy || !['read-only', 'workspace-write', 'danger-full-access'].includes(policy.mode)
      || readOnly !== (policy.mode === 'read-only')) throw invalid();
  const extra = policy.additionalWritableRoots ?? [];
  if (!Array.isArray(extra)) throw invalid();
  const writableRoots = [...roots, ...extra.map(root => {
    if (typeof root !== 'string' || !isAbsolute(root) || root.includes('\0')) throw invalid();
    const canonical = realpath(root);
    if (canonical === '/' || !stat(canonical).isDirectory()) throw invalid();
    return canonical;
  })];
  // The upstream DSH sandbox restricts file effects, not reads. The native iOS
  // container and security-scoped grants still decide which files actually exist
  // and are readable. A path or environment variable never creates a grant.
  return (path, write = false) => !write || policy.mode === 'danger-full-access'
    || (policy.mode === 'workspace-write' && writableRoots.some(root => inside(root, path)));
}
