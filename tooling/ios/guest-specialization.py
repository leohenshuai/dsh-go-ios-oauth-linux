"""Exact iOS-only guest additions."""
import json
import re

FILES = ('runtime/ios/guest/preload-selector.cjs', 'runtime/ios/guest/overrides.mjs', 'runtime/ios/guest/bootstrap.mjs', 'runtime/ios/guest/suspended.mjs', 'runtime/ios/guest/native-channel.mjs', 'runtime/ios/guest/channel.mjs', 'runtime/ios/guest/paths.mjs', 'runtime/ios/guest/provider.mjs', 'runtime/ios/guest/route.mjs', 'runtime/ios/guest/file-paths.mjs', 'runtime/ios/guest/delivery.mjs', 'runtime/ios/guest/metadata.mjs', 'runtime/ios/guest/cleanup-budget.mjs', 'runtime/ios/guest/virtual-filesystem.mjs')
EDITS = {'runtime/ohos/process/index.mjs': (('  get temporaryRoot() { return this.backend.temporaryRoot; }',
                                     '  get temporaryRoot() { return this.backend.temporaryRoot; }\n'
                                     '  isHostPath(path) { return this.backend.roots.some(root => path === root || '
                                     'path.startsWith(root + "/")); }'),
                                    ('  get temporaryRoot() { return this.backend.temporaryRoot; }',
                                     '  get temporaryRoot() { return this.backend.temporaryRoot; }\n'
                                     '  get guestMetadata() { return this.backend.virtual.guestMetadata; }'),
                                    # HarmonyOS's own Linux (TinyEMU) isn't on iOS: gh, python3 and pip
                                    # stay with the virtual shell, whose routing hands them to the iOS guest.
                                    ('    this.linux = createLinuxControl();\n'
                                     '    // Agent and plugin commands such as gh, python3 and pip run in the App\'s Linux.\n'
                                     '    this.backend = new CommandRouter({ ...config, onSpillFailure },\n'
                                     '      { linux: roots => createLinuxCommandBackend({ control: this.linux, ...roots, onSpillFailure }) });',
                                     '    // iOS: its own Linux guest takes gh, python3 and pip through the virtual shell.\n'
                                     '    this.backend = new CommandRouter({ ...config, onSpillFailure });'),
                                    ("    ctx.inject(['webServer'], webCtx => registerLinuxControlRoutes(webCtx, this.linux));\n"
                                     "    ctx.effect(() => () => this.linux.shutdown(), 'ohos Linux joined shutdown');\n",
                                     '')),
 'node_modules/@deepseek-ai/dsh-tool-fs/lib/index.js': (('\t\t...cwd !== void 0 ? { cwd } : {},\n'
                                                         '\t\tsignal: exec.signal',
                                                         '\t\t...cwd !== void 0 ? { cwd } : {},\n'
                                                         '\t\t...exec.agent === void 0 ? {} : { iosGuestWorkspaceRoot: '
                                                         'exec.agent.session.header.cwd },\n'
                                                         '\t\tsignal: exec.signal'),),
 'node_modules/@deepseek-ai/dsh-fs-local/lib/index.js': (('import { FileSystem, FsError, FsTargetKey, FsVersion } from '
                                                          '"@deepseek-ai/dsh-fs";',
                                                          'import { FileSystem, FsError, FsTargetKey, FsVersion } from '
                                                          '"@deepseek-ai/dsh-fs";\n'
                                                          'const guestFilePath = (...args) => '
                                                          "globalThis[Symbol.for('dsh.go.ios.guest.owner')]?.filePath?.(...args) "
                                                          '?? args[0];'),
                                                         ('\tasync resolve(path, opts) {\n'
                                                          '\t\tif (opts?.signal?.aborted) throw new FsError("resolve '
                                                          'aborted", "FS_ABORTED");',
                                                          '\tasync resolve(path, opts) {\n'
                                                          '\t\tif (opts?.signal?.aborted) throw new FsError("resolve '
                                                          'aborted", "FS_ABORTED");\n'
                                                          '\t\tpath = guestFilePath(path, opts, '
                                                          'this.ctx.get("subprocess"));'),
                                                         ('\tasync lstat(path, opts, signal) {\n'
                                                          '\t\tif (signal?.aborted) throw new FsError("lstat aborted", '
                                                          '"FS_ABORTED");',
                                                          '\tasync lstat(path, opts, signal) {\n'
                                                          '\t\tif (signal?.aborted) throw new FsError("lstat aborted", '
                                                          '"FS_ABORTED");\n'
                                                          '\t\tpath = guestFilePath(path, opts, '
                                                          'this.ctx.get("subprocess"), { followFinalLink: false });')),
 'node_modules/@deepseek-ai/dsh-tool-fs-search/lib/index.js': (('import { isAbsolute, join, parse, relative, sep } '
                                                                'from "node:path";',
                                                                'import { isAbsolute, join, parse, relative, sep } '
                                                                'from "node:path";\n'
                                                                'const guestFilePath = (...args) => '
                                                                "globalThis[Symbol.for('dsh.go.ios.guest.owner')]?.filePath?.(...args) "
                                                                '?? args[0];'),
                                                               ('\t\t\tif (typeof ctx.subprocess.prepare !== '
                                                                '"function") throw Object.assign(new Error("iOS '
                                                                '搜索需要提供受限执行票据的 subprocess 后端"), { code: '
                                                                '"ERR_OHOS_CONFINEMENT_UNAVAILABLE" });',
                                                                '\t\t\t// Both pinned argv builders put the sole '
                                                                'search path after a final --.\n'
                                                                '\t\t\t// Pattern/include flags remain byte-identical, '
                                                                'even when they look like paths.\n'
                                                                '\t\t\tif (exec.agent !== void 0 && command.at(-2) === '
                                                                '"--") {\n'
                                                                '\t\t\t\tcommand[command.length - 1] = '
                                                                'guestFilePath(command.at(-1), { '
                                                                'iosGuestWorkspaceRoot: workspaceRoot }, '
                                                                'ctx.subprocess);\n'
                                                                '\t\t\t}\n'
                                                                '\t\t\tif (typeof ctx.subprocess.prepare !== '
                                                                '"function") throw Object.assign(new Error("iOS '
                                                                '搜索需要提供受限执行票据的 subprocess 后端"), { code: '
                                                                '"ERR_OHOS_CONFINEMENT_UNAVAILABLE" });')),
 'runtime/ohos/process/worker.mjs': (("import { Bash, defineCommand } from './build/just-bash/index.js';",
                                      "import { Bash, defineCommand, parse } from './build/just-bash/index.js';"),
                                     ('filesystem.seal();',
                                      'let routing;\n'
                                      'if (workerData.iosGuestRouting === true) {\n'
                                      "  const { routingTransform } = await import('../../ios/guest/route.mjs');\n"
                                      '  routing = routingTransform(argv, { shellCommands, parse });\n'
                                      '  bash.registerTransformPlugin(routing.plugin);\n'
                                      '}\n'
                                      'filesystem.seal();'),
                                     ("  if (result.exitCode === 127 && !linuxClient.unavailable) result.stderr += result.stderrKind === 'bytes'",
                                      "  if (routing?.decision && routing.decision.route !== 'virtual') {\n"
                                      '    parentPort.postMessage({ guestRoute: routing.decision });\n'
                                      '  } else {\n'
                                      "  if (result.exitCode === 127 && !linuxClient.unavailable) result.stderr += result.stderrKind === 'bytes'"),
                                     ('  parentPort.postMessage({ exitCode: result.exitCode });',
                                      '  parentPort.postMessage({ exitCode: result.exitCode });\n  }'),
                                     ('const filesystem = createFilesystem(roots, policy);',
                                      'let executionFilesystem = createFilesystem;\n'
                                      'if (workerData.iosGuestTemporaryRoot) {\n'
                                      '  ({ createFilesystem: executionFilesystem } = await '
                                      'import("../../ios/guest/virtual-filesystem.mjs"));\n'
                                      '}\n'
                                      'const filesystem = executionFilesystem(roots, policy, '
                                      'workerData.iosGuestTemporaryRoot ? [{ mountPoint: "/tmp", root: '
                                      'workerData.iosGuestTemporaryRoot }] : []);')),
 'runtime/ohos/process/runtime.mjs': (('  #createOwnedGitServer;',
                                       '  #createOwnedGitServer;\n'
                                       '  #guest;\n'
                                       '  #guestOutput;\n'
                                       '  #guestTemporaryRoot;\n'
                                       '  #guestOwner;\n'
                                       '  get guestMetadata() { return this.#guest?.metadata ?? null; }'),
                                      ('    this.onSpillFailure = onSpillFailure;',
                                       '    this.onSpillFailure = onSpillFailure;\n'
                                       '    // Only the installed, trusted main-process bootstrap publishes this '
                                       'owner.\n'
                                       "    const owner = globalThis[Symbol.for('dsh.go.ios.guest.owner')];\n"
                                       '    this.#guest = internals.guestProvider ?? owner?.provider;\n'
                                       '    this.#guestTemporaryRoot = owner?.temporaryRoot;\n'
                                       '    this.#guestOwner = owner;\n'
                                       '    if (this.#guestTemporaryRoot) this.roots = distinctRoots([...this.roots, '
                                       'this.#guestTemporaryRoot]);\n'
                                       '    this.#guestOutput = internals.deliverGuestOutput ?? owner?.deliverOutput;'),
                                      ("        if (failures.length) throw new AggregateError(failures, 'Virtual process resources did not retire');\n"
                                       '      }).then(() => settle(), settle);',
                                       "        if (failures.length) throw new AggregateError(failures, 'Virtual process resources did not retire');\n"
                                       '      }).then(async () => {\n'
                                       '        if (!state.guestRoute || state.stopped || state.failure || '
                                       'state.providerFailure) return;\n'
                                       '        state.worker = undefined;\n'
                                       '        state.resources = undefined;\n'
                                       '        state.guestAbort = new AbortController();\n'
                                       '        const deliverGuest = async (label, bytes) => {\n'
                                       '          const signal = state.guestAbort.signal;\n'
                                       "          if (signal.aborted) throw Object.assign(new Error('Guest output "
                                       "delivery cancelled'), { name: 'AbortError', code: 'ABORT_ERR' });\n"
                                       '          if (collected[label]) { collected[label].push(bytes); return; }\n'
                                       '          await this.#guestOutput(output[label] ?? process[label], bytes, '
                                       'signal);\n'
                                       '        };\n'
                                       '        try {\n'
                                       '          state.outcome = await this.#guest.execute({ ...state.guestContext, '
                                       'decision: state.guestRoute,\n'
                                       '            temporaryRoot: this.temporaryRoot, signal: '
                                       'state.guestAbort.signal,\n'
                                       '            graceMs: spec.graceMs, output: deliverGuest });\n'
                                       '        } catch (error) {\n'
                                       "          if (state.stopped && error.code === 'ABORT_ERR') return;\n"
                                       "          if (error.code === 'ERR_IOS_GUEST_FAULTED') throw error;\n"
                                       '          state.failure = error;\n'
                                       '        }\n'
                                       '      }).then(() => settle(), settle);'),
                                      ('        state.stopped = true;\n        try { state.workspace?.retire(); }',
                                       '        state.stopped = true;\n'
                                       '        state.guestAbort?.abort();\n'
                                       '        try { state.workspace?.retire(); }'),
                                      ('          } else {\n            const send = message => state.worker.postMessage(message);',
                                       '          } else {\n'
                                       '            state.guestContext = { argv: [name, ...argv.slice(1)], cwd, '
                                       'policy, env,\n'
                                       "              stdin: typeof spec.stdio.stdin === 'object' ? "
                                       "spec.stdio.stdin.data : '' };\n"
                                       '            const send = message => state.worker.postMessage(message);'),
                                      ('            if (state.resources?.handle(message)) return;\n'
                                       '            if (message.failure)',
                                       '            if (state.resources?.handle(message)) return;\n'
                                       '            if (message.guestRoute) { state.guestRoute = message.guestRoute; '
                                       'return; }\n'
                                       '            if (message.failure)'),
                                      ('            if (!state.outcome && !state.failure && !state.stopped) '
                                       'state.failure = new Error(`虚拟进程 worker 未报告结果，退出码 ${exitCode}`);',
                                       '            if (!state.outcome && !state.failure && !state.stopped && '
                                       '!state.guestRoute) state.failure = new Error(`虚拟进程 worker 未报告结果，退出码 '
                                       '${exitCode}`);'),
                                      ('      const observations = await Promise.allSettled(handles.map(handle => '
                                       'handle.waitForExit()));',
                                       '      const observations = await Promise.allSettled([...handles.map(handle => '
                                       'handle.waitForExit()), this.#guest?.dispose()]);'),
                                      ('                roots, linuxCommands: linux?.commands ?? [],\n                env, stdin:',
                                       # A paused Linux (a run that did not finish) hands ordinary
                                       # scripts back to the virtual shell, as if it were not installed.
                                       '                roots, linuxCommands: linux?.commands ?? [], iosGuestRouting: !!this.#guest && '
                                       'this.#guest.metadata?.suspended !== true, iosGuestTemporaryRoot: '
                                       'this.#guestTemporaryRoot,\n'
                                       '                env, stdin:'),
                                      (': distinctRoots([policy?.workspaceRoot ?? cwd, '
                                       'this.temporaryRoot]);',
                                       ': distinctRoots([policy?.workspaceRoot ?? cwd, '
                                       'this.#guestTemporaryRoot ?? this.temporaryRoot]);'),
                                      ('...commandVariables, TMPDIR: this.temporaryRoot',
                                       '...commandVariables, TMPDIR: this.#guestTemporaryRoot ? "/tmp" : this.temporaryRoot'),
                                      ('      const owner = this.#temporaryOwner;',
                                       '      await this.#guestOwner?.dispose();\n'
                                       '      const owner = this.#temporaryOwner;')),
 'runtime/ohos/capabilities/snapshot.mjs': (('import { readPublicationCapabilities }',
                                             "const guestMetadataView = () => ({ v: 1, source: 'none', state: "
                                             "'unavailable', installed: 'unknown', available: false, enforcement: "
                                             "'unknown', python: 'unknown' });\n"
                                             'import { readPublicationCapabilities }'),
                                            ('    v: 1, bootId, platform:',
                                             "    iosGuest: ctx.get('subprocess')?.guestMetadata ?? "
                                             'guestMetadataView(undefined, false),\n'
                                             '    v: 1, bootId, platform:')),
 'node_modules/@deepseek-ai/dsh-tool-bash/lib/index.js': (('function bashDescription(ctx) {',
                                                            'function bashDescription(ctx) {\n\tconst guestMetadata = ctx.get("subprocess")?.guestMetadata;'),
                                                           ('import z from "@deepseek-ai/schemastery";',
                                                           'const guestDescription = metadata => '
                                                           "globalThis[Symbol.for('dsh.go.ios.guest.owner')]?.description?.(metadata) "
                                                           "?? '可选 Linux 环境尚未启用。';\n"
                                                           'import z from "@deepseek-ai/schemastery";'),
                                                          ('。没有系统进程、PTY、Python 或 WASM；',
                                                           '。当前虚拟 shell 本身没有系统进程、PTY、Python 或 WASM；'),
                                                          (' + ohos;',
                                                           " + (ohos ? (guestMetadata ? '' : ohos + '\\n') + "
                                                           "guestDescription(guestMetadata) : "
                                                           "'');"))}
# Root grants exist only in exact installed-iOS replacements. Default modules stay byte-identical.
FILES += ('runtime/ios/guest/root-grants.mjs',)
EDITS['node_modules/@deepseek-ai/dsh-tool-bash/lib/index.js'] += (
    ('\t\t\t\tworkdir: {', '\t\t\t\tlinux_root_write: { type: "string", description: "Optional nonempty reason requesting one-call permission to modify the installed Linux system disk (packages/configuration). Always asks independently of workspace mode; omit for ordinary reads or workspace/tmp writes." },\n\t\t\t\tworkdir: {'),
    ('\t\t\t\tconst policy = approvedMode', '\t\t\t\tlet policy = approvedMode'),
    ('\t\t\t\tconst dshEnv = ctx.shellEnv.collect(exec);',
     '\t\t\t\tif (args.linux_root_write !== void 0) {\n'
     '\t\t\t\t\tconst owner = globalThis[Symbol.for("dsh.go.ios.guest.owner")];\n'
     '\t\t\t\t\tif (!owner) throw new Error("Linux system-disk approval requires the installed iOS owner");\n'
     '\t\t\t\t\tpolicy = await owner.authorizeRootWrite({ reason: args.linux_root_write, command: args.command, cwd: workdir, policy, approver: ctx.get("approval"), agent: exec.agent, callId: exec.callId, signal: exec.signal });\n'
     '\t\t\t\t}\n\t\t\t\tconst dshEnv = ctx.shellEnv.collect(exec);'),
)
EDITS['runtime/ohos/process/runtime.mjs'] += (
    ('    const token = randomUUID();', '    const rootGrant = this.#guestOwner?.prepareRootGrant(argv, policy, signal);\n    const token = randomUUID();'),
    ('{ argv: [...argv], policy: { ...policy, workspaceRoot }, grant, signal, cancel }', '{ argv: [...argv], policy: { ...policy, workspaceRoot }, grant, rootGrant, signal, cancel }'),
    ('    let policy, grant;', '    let policy, grant;\n    let rootPermission;'),
    ('      policy = prepared.policy;', '      policy = prepared.policy;\n      rootPermission = this.#guestOwner?.activateRootGrant(prepared.rootGrant, argv, policy, realpathSync(resolve(spec.cwd)), spec.signal);'),
    ('state.guestContext = { argv: [name, ...argv.slice(1)], cwd, policy, env,', 'state.guestContext = { argv: [name, ...argv.slice(1)], cwd, policy, rootPermission, env, commandVariables,'),
)
# Native iOS Node obeys trusted per-call policy even without the optional guest.
# Raw invocations without tickets remain workspace-scoped in both variants.
FILES += ('runtime/ios/process/node-file-policy.mjs', 'runtime/ios/process/command-environment.mjs')
BASE_EDITS = {}
BASE_EDITS['node_modules/@deepseek-ai/dsh-bash-sandbox/lib/index.js'] = (
    ('\t\tif (mode === "danger-full-access") return SandboxBashExecutor.decorateResult(await super.execute(spec), (result) => ({\n'
     '\t\t\t...result,\n\t\t\tsandbox: {\n\t\t\t\tmode,\n\t\t\t\tdenied: false\n\t\t\t}\n\t\t}));\n',
     '\t\t// iOS needs the trusted per-call ticket even in danger-full-access.\n'),
)
BASE_EDITS['runtime/ohos/process/runtime.mjs'] = (
    ("import { randomUUID } from 'node:crypto';",
     "import { randomUUID } from 'node:crypto';\nimport { commandEnvironmentFor } from '../../ios/process/command-environment.mjs';"),
    ('const env = { ...scrubbedParentEnv(), ...spec.env, TMPDIR:',
     'const commandVariables = commandEnvironmentFor(policy, name);\n           const env = { ...scrubbedParentEnv(), ...spec.env, ...commandVariables, TMPDIR:'),
    ("    if (policy.mode !== 'read-only' && policy.mode !== 'workspace-write') throw new Error('非法的受限运行模式');",
     "    if (!['read-only', 'workspace-write', 'danger-full-access'].includes(policy.mode)) throw new Error('非法的受限运行模式');"),
    ('workspaceRoots: [policy?.workspaceRoot ?? cwd], readOnly: policy?.mode === \'read-only\', env: workerEnv,',
     'workspaceRoots: [policy?.workspaceRoot ?? cwd], readOnly: policy?.mode === \'read-only\', filePolicy: policy, env: workerEnv,'),
)
BASE_EDITS['runtime/ohos/process/worker.mjs'] = (
    ('readOnly: policy?.mode === \'read-only\' }))]',
     'readOnly: policy?.mode === \'read-only\', filePolicy: policy }))]'),
)
BASE_EDITS['runtime/ohos/process/node-command.mjs'] = (
    ('nodeCommand({ roots, workspaceRoots, readOnly })',
     'nodeCommand({ roots, workspaceRoots, readOnly, filePolicy })'),
    ('args, cwd: ctx.cwd, roots, workspaceRoots, readOnly,',
     'args, cwd: ctx.cwd, roots, workspaceRoots, readOnly, filePolicy,'),
)
BASE_EDITS['runtime/ohos/process/node-script.mjs'] = (
    ('workspaceRoots, readOnly = false, env,', 'workspaceRoots, readOnly = false, filePolicy, env,'),
    ('workspaceRoots: canonicalWorkspaces, readOnly, stdin:',
     'workspaceRoots: canonicalWorkspaces, readOnly, filePolicy, stdin:'),
)
BASE_EDITS['runtime/ohos/process/node-worker-paths.mjs'] = (
    ("import fs from 'node:fs';", "import fs from 'node:fs';\nimport { createNodeFilePolicy, createNodeFileHandleGuard } from '../../ios/process/node-file-policy.mjs';"),
    ('const owned = { fd, handle };', 'const owned = { fd, handle, writable };'),
    ('const rememberDescriptor = (fd, handle) => {', 'const rememberDescriptor = (fd, handle, writable = false) => {'),
    ('const permitted = path => roots.some(root => inside(root, path));',
     'const permitted = createNodeFilePolicy(config.filePolicy, roots, actualRealpath, original.statSync, readOnly);'),
    ('const checkPath = (path, noFollow = false, ancestor = false) => {',
     'const checkPath = (path, noFollow = false, ancestor = false, write = false) => {'),
    ("const allowed = value => permitted(value) || (ancestor && (value === '/' || roots.some(root => inside(value, root))));",
     "const allowed = value => permitted(value, write) || (!write && ancestor && (value === '/' || roots.some(root => inside(value, root))));"),
    ('const rebase = (value, { fd = false, prefix = false, noFollow = false, ancestor = false } = {}) => {',
     'const rebase = (value, { fd = false, prefix = false, noFollow = false, ancestor = false, write = false } = {}) => {'),
    ('requireDescriptor(value); return value;',
     'if (write && !requireDescriptor(value).writable) throw denied();\n      requireDescriptor(value); return value;'),
    ('checkPath(path, noFollow, ancestor);', 'checkPath(path, noFollow, ancestor, write);'),
    ('''const protectFileHandle = handle => {
    rememberDescriptor(handle.fd, handle);
    if (!readOnly) return handle;
    for (const name of ['appendFile', 'chmod', 'chown', 'datasync', 'sync', 'truncate', 'utimes', 'write', 'writeFile', 'writev', 'createWriteStream', 'writer']) {
      if (typeof handle[name] !== 'function') continue;
      Object.defineProperty(handle, name, { configurable: true, writable: true, value: ['createWriteStream', 'writer'].includes(name)
        ? function () { throw denied(); }
        : async function () { throw denied(); } });
    }
    return handle;
  };''',
     '''const guardFileHandle = createNodeFileHandleGuard(requireDescriptor, denied, readOnly);
  const canWritePath = path => {
    try { checkPath(pathString(path), false, false, true); return !readOnly; }
    catch (error) { if (error.code === 'EACCES') return false; throw error; }
  };
  const protectFileHandle = (handle, writable) => {
    rememberDescriptor(handle.fd, handle, writable);
    guardFileHandle(handle);
    return handle;
  };'''),
    ('if (args[0]?.fd !== undefined) requireDescriptor(args[0].fd);',
     'if (args[0]?.fd !== undefined && !requireDescriptor(args[0].fd).writable) throw denied();'),
    ('dest: rebase(args[0].dest)', 'dest: rebase(args[0].dest, { write: true })'),
    ('if (rule.stream && args[1]?.fd !== undefined && args[1]?.fd !== null) { requireDescriptor(args[1].fd); continue; }',
     'if (rule.stream && args[1]?.fd !== undefined && args[1]?.fd !== null) {\n        const owned = requireDescriptor(args[1].fd);\n        if ((rule.write || flagsWrite(args[1]?.flags)) && !owned.writable) throw denied();\n        continue;\n      }'),
    ('if (readOnly && (rule.write || (rule.open && flagsWrite(args[1])) || (rule.stream && flagsWrite(args[1]?.flags)))) throw denied();',
     "const readFileWrite = operation === 'readFile' && flagsWrite(args[1]?.flag);\n    if (readOnly && (rule.write || readFileWrite || (rule.open && flagsWrite(args[1])) || (rule.stream && flagsWrite(args[1]?.flags)))) throw denied();"),
    ('args[index] = rebase(args[index], rule);',
     "const sourceRead = ['copyFile', 'cp'].includes(operation) && index === 0;\n      const write = !sourceRead && (rule.write || readFileWrite || (rule.open && flagsWrite(args[1])) || (rule.stream && flagsWrite(args[1]?.flags)));\n      args[index] = rebase(args[index], { ...rule, write });"),
    ("checkPath(isAbsolute(target) ? target : dirname(pathString(args[1])) + '/' + target);",
     "checkPath(isAbsolute(target) ? target : dirname(pathString(args[1])) + '/' + target, false, false, true);"),
    ('checkPath(source); checkPath(dest, true);', 'checkPath(source); checkPath(dest, false, false, true);'),
    ('if (!error) rememberDescriptor(fd);', 'if (!error) rememberDescriptor(fd, undefined, canWritePath(transformed[0]));'),
    ("if (operation === 'open' && completion === 'sync') rememberDescriptor(result);",
     "if (operation === 'open' && completion === 'sync') rememberDescriptor(result, undefined, canWritePath(transformed[0]));"),
    ('const value = await invoke(this, args);',
     "const writable = operation === 'open' ? canWritePath(rebase(args[0])) : false;\n      const value = await invoke(this, args);"),
    ("return operation === 'open' ? protectFileHandle(value) : value;",
     "return operation === 'open' ? protectFileHandle(value, writable) : value;"),
    ('if (readOnly && write) throw denied();', 'if (write && (readOnly || !owned.writable)) throw denied();'),
    ('[rebase(path)]', '[rebase(path, { write: true })]'),
)
for name, changes in BASE_EDITS.items():
    EDITS[name] = changes + EDITS.get(name, ())

INPUT_GUARDS = {'runtime/ohos/lifecycle/budget.mjs': ('export class ActiveBudgetClock {', '  constructor(bootId, onPendingChange = () => {}) {'),
 'runtime/ohos/lifecycle/coordinator.mjs': ("import { ActiveBudgetClock } from './budget.mjs';",
                                            '    this.bootId = bootId;\n'
                                            '    this.clock = new ActiveBudgetClock(bootId, () => this.#updateNativePolling());'),
 'runtime/ohos/lifecycle/index.mjs': ('Object.defineProperty(globalThis, lifecycleSymbol, { value: coordinator, '
                                      'configurable: false, writable: false });',)}
def validate_override_manifest(loader, mapping):
    """Reject whitelist/generator drift before an otherwise valid IPA is built."""
    declarations = re.findall(rb'const approved = new Set\((\[[\s\S]*?\])\);', loader)
    if len(declarations) != 1:
        raise ValueError('iOS override loader must declare one fixed whitelist')
    approved = json.loads(declarations[0])
    if (not isinstance(approved, list) or not approved or
            any(not isinstance(name, str) for name in approved) or len(set(approved)) != len(approved)):
        raise ValueError('iOS override loader fixed whitelist is invalid')
    expected = {name: 'runtime/ios/guest/overrides/' + name for name in EDITS}
    if set(approved) != set(expected) or mapping != expected:
        raise ValueError('iOS override manifest differs from the fixed loader whitelist')


def specialize(name, original, *, base_only=False):
    data = original
    for before, after in (BASE_EDITS if base_only else EDITS)[name]:
        before, after = before.encode(), after.encode()
        if data.count(before) != 1:
            raise ValueError('iOS guest input differs from verified shared source: ' + name)
        data = data.replace(before, after)
    return data
