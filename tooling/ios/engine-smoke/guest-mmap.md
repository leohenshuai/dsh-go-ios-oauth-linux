# Confined file mappings, readonly shared mappings, Python and Node

`guest-kernel-probe.c` runs the production DshGuest backend directly on an
iOS Simulator. Use an isolated, disposable copy of the fakefs root published
by `guest-install.swift`. Each copy must have its own parent directory because
the interrupted-task marker belongs to that parent. Never use an app's live
installation. The fixture grants root writes only to this disposable kernel;
the app's per-call approval path is unchanged.

Build the host harness with Xcode clang for `arm64-apple-ios15.0-simulator`,
the SDK sysroot, `-I runtime/ios/guest/native`, `-F` pointing at the freshly
built simulator guest output, `-framework DshGuest`, and an rpath to that output.
Run through `xcrun simctl spawn SIMULATOR HARNESS ROOT WORKSPACE TEMP SCRIPT`.
WORKSPACE and TEMP must be separate, absolute directories outside ROOT.
The harness cancels a job after 120 seconds; download packages separately for
slow networks rather than treating that timeout as an emulator failure.

Compile the Linux fixture into WORKSPACE with LLVM clang/lld:

```sh
clang --target=aarch64-linux-musl -nostdlib -static -fuse-ld=lld \
  -O2 -fno-builtin tooling/ios/engine-smoke/guest-mmap-probe.c \
  -o "$WORKSPACE/mmap-probe"
```

Run this SCRIPT in the harness:

```sh
set -eu
/workspace/mmap-probe c
/workspace/mmap-probe x
/workspace/mmap-probe f
for mode in r w p e z; do
  set +e
  /workspace/mmap-probe "$mode"
  status=$?
  set -e
  test "$status" = 135
done
echo MMAP_OK
```

This checks ordinary file creation with Linux st_mode bits, partial EOF zeroing, no file writeback from private writes,
MAP_FIXED replacement, fork inheritance, mprotect, and SIGBUS on whole EOF
pages (including an empty file and a map wholly beyond EOF). It exercises the
actual guest translator and signal delivery, not a mocked page table. Before
the fix, mode x exits 3 because the initial oversized mmap returns EINVAL.
Also run ordinary `cp` and recursive `cp -R` from fakefs into WORKSPACE and
check stderr: directory mode preservation must succeed, not merely leave a
copy behind with a warning. Confined chmod accepts ordinary permissions and
continues to reject special permission bits and writes on readonly mounts.

For a Python integration check, install `python3` and `py3-pip` into the
disposable Alpine root, copy `python-probe.py` into WORKSPACE, and run it with
Python. Also copy libpython and `lib-dynload` into WORKSPACE and select those
copies with `LD_LIBRARY_PATH` and `PYTHONPATH`; this exercises confined host
file mappings rather than only the fakefs mapping path. The probe imports and
uses math, zlib, array, select, socket, ssl, ctypes, sqlite3, datetime, decimal,
csv, and unicodedata without contacting external services.
Run `python-filesystem-probe.py` as well: it verifies recursive copying,
permissions/timestamps, cross-mount moves and Python's fd-safe temporary
directory cleanup. An offline `pip install --no-index --no-deps --target`
of a verified PyPI wheel exercises the same paths as a real package install.

## Readonly fakefs MAP_SHARED regression

Keep all EOF modes above: this is an additional fixture, not their replacement.
`guest-shared-ro-probe.c` is freestanding aarch64 Linux syscall code. Build it
into the separate WORKSPACE using the same clang/lld flags as above, adding
`-fno-stack-protector`, or with an existing native aarch64 Alpine compiler:

```sh
gcc -nostdlib -static -O2 -Wall -Wextra -Werror -fno-builtin \
  -fno-stack-protector -no-pie \
  tooling/ios/engine-smoke/guest-shared-ro-probe.c \
  -o "$WORKSPACE/shared-ro-probe"
```

Use a **new disposable copy**, never a user's installed/live rootfs. Prepare
any optional Node/npm/ICU packages in that copy in the writable stage; no package
installation belongs in the readonly regression. The root fixture's `prepare`
mode creates `/mmap-shared-ro-fixture` with O_EXCL and two 4 KiB pages; it fails
rather than overwriting an existing root file. Run the following as two
successive harness processes, waiting for preparation to settle before check:

```sh
xcrun simctl spawn "$SIMULATOR" "$HARNESS" "$ROOT" "$WORKSPACE" "$TEMP" \
  'set -eu; /workspace/shared-ro-probe prepare; echo SHARED_RO_PREPARED'
xcrun simctl spawn "$SIMULATOR" "$HARNESS" "$ROOT" "$WORKSPACE" "$TEMP" \
  'set -eu; /workspace/shared-ro-probe check; echo SHARED_RO_OK' readonly
```

The optional final `readonly` argument disables the harness's root-write grant;
omitting it preserves the existing writable fixture behavior. Both harness
processes must report `exit=0 settled=1 abandoned=0`. Only `prepare` creates the
root file. `check` opens it O_RDONLY, and first asserts that O_RDWR is refused,
so accidentally running the check with writable permissions cannot pass.
Workspace and temporary storage remain writable and separate from ROOT.

The check asserts shared PROT_READ data at zero and nonzero offsets, rejection
of shared writable mmap (EACCES or EROFS), private RW without file/shared-view writeback, and
mprotect write denial after close and after READ → NONE → RW. A fork child
checks inherited data and the persistent no-write restriction. A mixed two-page
range places an anonymous read-only page before a shared-RO page: failed RW
mprotect must leave the first page unwritable, proven by another fork child's
SIGSEGV (not merely by the returned error). MAP_FIXED anonymous RW replacement
must clear the old restriction while leaving the neighboring shared page intact.
Shared R and RW mappings of both workspace and temporary files must still return
ENOTSUP. Nonzero fixture exit codes identify the failed assertion in its source;
an unexpected signal or timeout is a failure, not a skip.

## Node/npm and ICU acceptance (manual, Apple host/device required)

After the syscall fixture passes, use the same isolated root and readonly
harness mode to exercise the actual installed Alpine Node, npm and ICU files.
Prepare `nodejs`, `npm` and the matching ICU data package (for example
`icu-data-full` when supplied by that Alpine release) during the disposable
writable setup only. Do not use host Node or copy its output as guest evidence.
The standalone C harness bypasses the JS provider's environment construction;
set the same guest-only Node defaults explicitly here. Production guest jobs
receive these defaults from `guestEnvironment`, without a heap-size cap or host
`NODE_OPTIONS` inheritance. They disable guest JIT/WebAssembly compilation and
use one V8 pool worker; a guest shell can override them for a particular command.
Run each script through the harness, with its final `readonly` argument:

```sh
set -eu
export NODE_OPTIONS='--jitless --v8-pool-size=1'
node --version
npm --version
node -e 'const a = require("node:assert/strict"); a.ok(process.versions.icu); a.ok(new Intl.Collator("en").compare("a", "b") < 0); a.equal(Intl.DateTimeFormat.supportedLocalesOf(["zh-CN", "de-DE"]).length, 2); a.equal(new Intl.DateTimeFormat("de-DE", {month:"long", timeZone:"UTC"}).format(new Date("2024-03-01T00:00:00Z")), "März"); a.equal(new Intl.NumberFormat("de-DE").format(1234.5), "1.234,5"); console.log("ICU_OK", process.versions.icu)'
mkdir -p /workspace/npm-shared-ro-smoke
cd /workspace/npm-shared-ro-smoke
npm --cache /tmp/npm-cache --logs-dir /tmp/npm-logs \
  --userconfig /dev/null --globalconfig /dev/null \
  --offline --ignore-scripts --no-audit --no-fund init --yes \
  --prefix /workspace/npm-shared-ro-smoke
node -e 'const a = require("node:assert/strict"); const p = require("/workspace/npm-shared-ro-smoke/package.json"); a.equal(typeof p.name, "string"); console.log("NPM_OK")'
```

The explicit `cd` matters: `--prefix` is not a substitute for npm init's working
directory. Inspect stderr and require zero exit, ICU_OK and NPM_OK, with no mapping errors.
For installation coverage, additionally install a locally verified, dependency-free
npm tarball offline with scripts/audit/funding disabled and cache/logs under
`/tmp`; do not contact the registry or write under root. Record exact guest
Node/npm/ICU versions, framework revision, simulator/device and results. Compilation
alone does not prove guest runtime behavior; these instructions do **not** claim
that Simulator or iPhone acceptance has already run.

The confined workspace/temp mapper still uses anonymous host backing and copies
only private file snapshots. It does not implement coherent observation of later
host truncation or growth, and it never requests host PROT_EXEC.

The iOS guest workflow now compiles and executes the shared-RO syscall fixture
against the production Simulator kernel in a separate disposable installation,
using writable preparation followed by a readonly check. It retains both logs.
The existing private/EOF probe and optional Node/npm acceptance above remain
manual; CI does not silently install Node or contact the npm registry.
