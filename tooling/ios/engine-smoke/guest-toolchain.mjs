// Explicit smoke-only commands. Importing this module never runs or installs anything.
export const installToolchainCommand = 'set -eu; timeout 180 apk add --no-cache git python3 curl ca-certificates; printf "\\ntoolchain-install-ok\\n"';
export const verifyToolchainCommand = `set -eu
apk --version
git --version
python3 --version
curl --version
test -s /etc/ssl/certs/ca-certificates.crt
git -c init.defaultBranch=main init /workspace/toolchain-repo
git -C /workspace/toolchain-repo rev-parse --is-inside-work-tree
python3 -c 'from pathlib import Path; p=Path("/workspace/toolchain-host.txt"); assert p.read_text() == "host-to-python"; Path("/workspace/toolchain-python.txt").write_text("python-to-host")'
if python3 -c 'raise SystemExit(7)'; then exit 91; else code=$?; test "$code" -eq 7; fi
hash=$(git -C /workspace/toolchain-repo hash-object -w /workspace/toolchain-python.txt)
test "$(git -C /workspace/toolchain-repo cat-file -p "$hash")" = python-to-host
curl --fail --silent --show-error --connect-timeout 15 --max-time 30 --output /workspace/toolchain-download.txt https://dl-cdn.alpinelinux.org/alpine/MIRRORS.txt
test -s /workspace/toolchain-download.txt
printf '\\ntoolchain-ok\\n'`;
export const toolchainScenarios = ({ toolchain = false, installToolchain = false } = {}) => [
  ...(installToolchain ? ['toolchaininstall'] : []),
  ...(toolchain || installToolchain ? ['toolchain'] : []),
];
