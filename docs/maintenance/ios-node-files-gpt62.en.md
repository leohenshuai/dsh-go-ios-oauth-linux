# iOS Node file policy and targeted GPT-6.2 backport

[中文](ios-node-files-gpt62.md)

## Baseline and scope

Correct repository baseline: `leohenshuai/dsh-go-ios-oauth-linux`, branch `feature/ios-170-speed-stream-20261207`, commit `ee347e73fc6573d42e9dc42a1fe7f7f7edbee963`. This delivery supersedes the earlier default-branch `02c19cb6` package; do not use that package as the build baseline. Changes were re-ported and verified while retaining the feature branch streaming-attachment and speed-tier work. The installed App/engine has not been overwritten.

## File access

The original iOS Node Worker used workspace/private-temp roots as both read and write allowlists. Consequently, an uploaded attachment outside the workspace could be readable by native file tools but unavailable to Node.

The iOS-only specialization now passes the DSH file policy from the one-use execution ticket through both direct and shell Node paths:

- `read-only`: native-authorized reads, no file mutations.
- `workspace-write`: native reads; mutations confined to the workspace, private temporary directory and explicitly configured additional writable roots.
- `danger-full-access`: native host-accessible file effects, without expanding the iOS container or OS grants.
- Raw/plugin calls without a trusted policy retain the original scoped boundary. Paths and environment variables never create grants.

Copy operations separately authorize source reads and destination writes. Worker-owned FDs and FileHandles retain write authority, so reading an external file does not authorize modifying it. Guards cover FileHandle prototype calls and write-capable `readFile({flag:'w+'})` options.

Default HarmonyOS sources are unchanged; overrides are generated during the iOS build. This remains a partially enforced compatibility boundary, not an OS sandbox against arbitrary malicious JavaScript or path replacement races. Linux guest mounts and independent system-disk approval are unchanged. Cwd/chdir remain confined to the session workspace.

## GPT-6.2

Only model catalog entries are backported from SHA-512-verified `@earendil-works/pi-ai@1.8.0`. The SDK dependency remains locked to `1.5.0`:

- OpenAI API: `gpt-6.2-astra`, `gpt-6.2-sol`, `gpt-6.2-astra-healthcare`, `gpt-6.2-sol-healthcare`.
- Codex OAuth: `gpt-6.2-astra`, `gpt-6.2-sol`.

Upstream context, pricing, image limits, capabilities and reasoning mappings are preserved, including provider-specific context windows. Entries do not grant account entitlement. The separate Sign in with ChatGPT dynamic catalog remains unchanged.

The two GPT-6.2 Codex request builders omit explicit temperature, including reviewer defaults, to avoid the reported unsupported-parameter failure. Existing model behavior is preserved. OpenAI API sampling behavior has not been changed without verification. This backport exposes reasoning levels supported by the pinned engine, up to `max`; the official Codex catalog also lists an `ultra` automatic-delegation mode, which this change does not claim to implement.

See `runtime/provider-discovery/gpt62-provenance.json` and `GPT62-LICENSE.txt` for source integrity and the MIT notice. `tooling/generate-gpt62-backport.py` reproduces the patch from verified baseline/latest tarballs.

The existing speed-tier patch is applied first, followed immediately by the GPT-6.2 patch. The shared Codex hash chain is recomputed from the speed-patched source; existing speed patch bytes and pins are retained. SSE/WebSocket routing hints still use the final payload. The original policy falls back to priority when a 6.2 model does not explicitly declare Ultrafast; its Astra name does not establish entitlement.

## Validation

Actually executed in this environment:

- Node file-policy regressions: 13 passed, 1 skipped. Covers all three modes, sync/callback/promise/stream/blob/FD/FileHandle APIs, copies, parent traversal, read-only behavior, truncating flags, prototype methods and calls without a policy.
- Real symlink test: not executed because the Linux file mapping refuses symlink creation. The skip is not counted as a pass.
- Python patch/hash/target registration/catalog preservation/source metadata tests: 3 passed.
- Node GPT-6.2 payload/speed integration tests: 10 passed. Executes the actual patched builder, speed onPayload callback and SSE/WebSocket routing-hint block; transcript-conversion dependencies are stubbed. This is not a full SDK/service test.
- Original feature speed-policy tests: 6 passed. OAuth source/packaging contracts: 4 passed.
- Original strict patch-tool suite: 33 tests, with 31 passed, 1 optional-source skip and 1 error because the Linux file mapping does not support os.link. This environment error is not counted as a pass; the original test was not edited to hide it.
- Core/new/speed regressions: 32 passed, 1 skipped. Including the original suites: 67 passed, 2 skipped, 1 environment error.
- Full Flutter/Xcode/IPA build, full SDK speed integration, entitled-account requests and installed-App attachment copying: not run. These need the corresponding toolchain, signing environment and account.

Reproduce with Node 24.22.1 and Python 3; output directories must not already exist:

```sh
python3 tooling/ios/tests/node-file-policy-generate.py "$PWD/.node-file-fixture"
DSH_IOS_NODE_TEST_ROOT="$PWD/.node-file-fixture" node --test tooling/ios/tests/node-file-policy.test.mjs
DSH_PI_AI_BASELINE_TAR=/path/pi-ai-1.5.0.tgz DSH_PI_AI_LATEST_TAR=/path/pi-ai-1.8.0.tgz DSH_GPT62_TEST_ROOT="$PWD/.gpt62-fixture" python3 runtime/tests/piai-gpt62-models.test.py
DSH_GPT62_TEST_ROOT="$PWD/.gpt62-fixture" node --test runtime/tests/piai-gpt62-request.test.mjs
```

## Applying

Regenerate the runtime and build/install the App through the existing iOS entry. Both changes must be in that build. New regressions are wired into the existing iOS Actions workflow. An ordinary feature-branch push does not trigger that workflow: dispatch it with ref `feature/ios-170-speed-stream-20261207` and diagnostic=false. Verify the run headSha against the pushed commit; an old run or ipa-candidate alone is not final success.

This execution environment currently has no git, gh, GitHub Token environment variable or gh login configuration. Nothing has been committed, pushed or remotely dispatched. A secure GitHub repository/workflow authorization is required; do not place Tokens in chat or source.

Refreshing the Harness GUI or placing source files in the workspace does not update the installed engine. After installation, verify attachment copying, all three policies, model discovery, text/tool calls on both GPT-6.2 Codex models and requests with automatic review enabled.
