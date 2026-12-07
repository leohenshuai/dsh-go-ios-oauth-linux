# Opt-in practical Linux toolchain smoke

The default `guest-drive.mjs` run still performs the original thirteen rounds and never installs packages.

- `--toolchain`: add a strict verification round; missing tools are a **failure**, not a skip. It does not modify the system disk, but writes fixture files to the isolated workspace and contacts the public Alpine HTTPS mirror.
- `--install-toolchain`: copy the supplied rootfs into the newly created smoke work directory, request the existing one-call `linux_root_write` approval, run `apk add --no-cache git python3 curl ca-certificates` **on that copy only**, then run the verification round. It implies `--toolchain`. The supplied rootfs is not used for package writes. Do not point the smoke driver at app credentials or user data.

Pass these options alongside the existing required simulator/smoke/frameworks/runtime/work/ws/rootfs arguments. `--work` must be a new directory outside the supplied rootfs. The model fixture uses a nonempty reason string, not a boolean, for `linux_root_write`; installation still requires both normal execution approval and system-disk approval. The guest root identity and confinement paths remain owned by the existing native backend.

Installation is bounded by Linux `timeout 180`, a requested bash wait of 240 seconds, and a 300-second installation-round wait. Verification requests a 120-second bash wait; curl has a 15-second connect and 30-second total deadline. A background-start receipt is not success: the driver requires the completion sentinel from the command and a non-error tool result. If the embedded engine clamps the requested wait and returns a background job instead, this smoke fails rather than claiming installation worked.

Verification checks actual apk/Git/Python/curl invocation, the CA bundle, Git repository creation and object round-trip, host → Python → host shared files, Python exit status 7, and a real HTTPS curl download from `https://dl-cdn.alpinelinux.org/alpine/MIRRORS.txt`. It does not prove remote Git authentication, every Python extension, arbitrary Linux syscalls, iPhone background execution, or package availability on all networks. Network/package errors must remain failures in the report.

Lightweight checks (no actual Linux package installation):

```sh
node tooling/ios/guest-tests/toolchain-static.mjs
node tooling/ios/guest-tests/toolchain.mjs
```

The first is read-only and checks command/guide/opt-in wiring; the second additionally uses a mock trusted guest transport and an OS temporary directory for routing, grant and exit-code assertions. Neither substitutes for the real simulator run or an iPhone test. Flutter's existing `app/test/engine/linux_section_test.dart` now asserts the selectable installation guide never invokes installation/execution.
