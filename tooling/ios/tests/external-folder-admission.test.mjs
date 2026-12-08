import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = path => readFileSync(new URL('../../../' + path, import.meta.url), 'utf8');
const guest = read('runtime/ios/guest/native/guest_backend.c');
const host = read('runtime/ios/host/ios_host.cc');
const swift = read('app/ios/Runner/EngineChannel.swift');
const section = (source, begin, end) => {
  const start = source.indexOf(begin);
  assert(start >= 0, begin);
  const finish = source.indexOf(end, start + begin.length);
  assert(finish > start, end);
  return source.slice(start, finish);
};

test('scope gate uses the host start lock and checks a joined generation', () => {
  const reserve = section(host, 'int dsh_host_external_folder_begin()', 'void dsh_host_external_folder_end()');
  assert.match(reserve, /lock\(host_mutex\)[\s\S]*host->State\(\)\.phase[\s\S]*phase != "exited" && phase != "error"[\s\S]*external_folder_scope = true/);
  const start = section(host, 'int dsh_host_start(', 'void dsh_host_stop()');
  assert.match(start, /lock\(host_mutex\)[\s\S]*if \(external_folder_scope\) throw[\s\S]*next->Start/);
});

test('external authorization can lease settled Linux without expanding installation changes', () => {
  const begin = section(guest, 'int dsh_guest_begin_external_access(void)', 'void dsh_guest_end_external_access(void)');
  assert.match(begin, /pthread_mutex_lock\(&gate\)[\s\S]*external_access \|\| install_change[\s\S]*DSH_GUEST_COLD[\s\S]*DSH_GUEST_READY[\s\S]*external_access = 1/);
  const install = section(guest, 'int dsh_guest_begin_install_change(void)', 'void dsh_guest_end_install_change(void)');
  assert.match(install, /state != DSH_GUEST_COLD \|\| install_change \|\| external_access/);
  const initialize = section(guest, 'int dsh_guest_initialize(', 'static char *pack(');
  assert.match(initialize, /install_change \|\| external_access.+EBUSY/);
  const start = section(guest, 'int dsh_guest_start_with_permissions(', 'int dsh_guest_start_with_clock(');
  assert.match(start, /external_access \|\| state == DSH_GUEST_RUNNING \? EBUSY/);
  const wait = section(guest, 'int dsh_guest_wait(', 'enum dsh_guest_state dsh_guest_status(');
  assert.match(wait, /unmount_job\(\)[\s\S]*state = e \? DSH_GUEST_QUARANTINED : DSH_GUEST_READY/);
  assert.match(swift, /NativeGuestKernelAccess\.shared\.reserveExternalAccess\(\)/);
});

test('workspace copy serializes with reset, recovery install, and engine startup', () => {
  const copy = section(swift, 'static func acquireExternalCopyGate()', 'private static let notice');
  assert.match(copy, /acquireWorkspaceMutation\(\)[\s\S]*dsh-runtime-reset\.json[\s\S]*acquireExternalFolderGate\(\)/);
  const install = section(swift, 'private func install(done:', '// MARK: Reset');
  assert.match(install, /acquireWorkspaceMutation\(\)[\s\S]*resetSelection\(\)[\s\S]*wipe\(keeping: kept\)[\s\S]*releaseWorkspace\(\)/);
  const reset = section(swift, 'private func reset(keep:', 'private var resetFile');
  assert.match(reset, /acquireWorkspaceMutation\(\)[\s\S]*releaseWorkspace: releaseWorkspace/);
  assert.match(reset, /guard DispatchTime\.now\(\) < deadline else \{\s+releaseWorkspace\(\)/);
  assert.match(reset, /try wipe\(keeping: kept\) \}\s+releaseWorkspace\(\)/);
  const start = section(swift, 'private func begin(_ environment:', 'try native?.begin(');
  assert.match(start, /acquireWorkspaceMutation\(\)[\s\S]*defer \{\s+releaseWorkspace\(\)[\s\S]*collect\(\)[\s\S]*cleanInterruptedImports\(\)/);
  const channel = read('app/ios/Runner/ExternalFoldersChannel.swift');
  assert.match(section(channel, 'case "copyIntoWorkspace":', 'case "configureMount":'), /acquireExternalCopyGate\(\)[\s\S]*defer \{ release\(\) \}[\s\S]*ExternalWorkspaceCopy\.publish/);
});

test('live folder grants originate in native picker records, not the Linux request', () => {
  const registry = read('app/ios/Runner/ExternalFolderBookmarks.swift');
  const nativeRequest = section(read('runtime/ios/guest/native/guest_backend.h'), 'struct dsh_guest_request {', 'struct dsh_guest_result');
  assert.doesNotMatch(nativeRequest, /external|alias|\bfd\b/);
  assert.match(registry, /let url = try Self\.resolve\(record\.bookmark\)[\s\S]*startAccessingSecurityScopedResource\(\)[\s\S]*O_DIRECTORY \| O_NOFOLLOW \| O_CLOEXEC/);
  assert.match(swift, /openConfiguredMounts\(\)[\s\S]*entries\[index\]\.fd = mount\.descriptor[\s\S]*Unmanaged\.passRetained\(batch\)[\s\S]*release\.pointee = IOSExternalMountBatch\.release/);
});

test('Linux mounts borrow directory descriptors and cannot override per-job read-only', () => {
  const start = section(guest, 'int dsh_guest_start_with_permissions(', 'int dsh_guest_start_with_clock(');
  const wait = section(guest, 'int dsh_guest_wait(', 'enum dsh_guest_state dsh_guest_status(');
  assert.match(guest, /dsh_root_new_workspace\(entries\[i\]\.fd, workspace_readonly \|\| !entries\[i\]\.writable\)/);
  assert.match(start, /dsh_bound_mount\(external_job\.points\[i\], external_roots\[i\]/);
  assert.match(wait, /if \(!e\) e = dsh_job_bridge_destroy\(job\);\s*if \(!e\) \{\s*bridge = NULL;\s*e = unmount_job\(\);[\s\S]*?if \(!external_job\.mounted\) release_external_scope\(\);\s*\}/);
  assert(wait.indexOf('release_external_scope();') < wait.indexOf('root_readonly(0)'));
  const release = section(guest, 'static void release_external_scope(void)', 'static int acquire_external_job(');
  assert.match(release, /external_job\.release = NULL;\s*external_job\.lease = NULL;\s*if \(release\) release\(lease\);/);
});

test('mountpoint recovery does not delete directories inherited from an earlier run', () => {
  const prepare = section(guest, 'static int prepare_external_points(void)', 'static int remove_external_points(void)');
  const remove = section(guest, 'static int remove_external_points(void)', 'static int unmount_job(void)');
  const empty = section(guest, 'static int external_empty_dir(', 'static int external_check_dir(');
  assert.match(prepare, /if \(created\) external_job\.owned_points \|=/);
  assert.match(prepare, /else e = external_empty_dir\(external_job\.points\[i\]\)/);
  assert.match(empty, /O_NOFOLLOW_[\s\S]*n > 0 \? EEXIST/);
  assert.match(remove, /if \(!\(external_job\.owned_points & \(1u << i\)\)\) continue;[\s\S]*generic_rmdirat/);
});
