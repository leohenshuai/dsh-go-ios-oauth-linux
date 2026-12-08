#!/usr/bin/env python3
"""Build isolated Node policy fixtures; never patch the installed runtime."""
import importlib.util
import io
from pathlib import Path
import shutil
import sys
import tarfile

sys.dont_write_bytecode = True
REPO = Path(__file__).resolve().parents[3]


def generate(out):
    spec = importlib.util.spec_from_file_location('guest_specialization', REPO / 'tooling/ios/guest-specialization.py')
    guest = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(guest)
    out.mkdir()  # Fail closed for an existing destination.
    for variant, edits in (('base', guest.BASE_EDITS), ('guest', guest.EDITS)):
        for name in edits:
            if not name.startswith('runtime/'):
                continue  # Upstream packages need the full pinned CI prefix.
            original = (REPO / name).read_bytes()
            generated = guest.specialize(name, original, base_only=variant == 'base')
            target = out / variant / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(generated)
        for name in ('runtime/ohos/process/node-path-table.mjs', 'runtime/ios/process/node-file-policy.mjs'):
            target = out / variant / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPO / name, target)
    fixture = out / 'fixture'
    (fixture / 'workspace').mkdir(parents=True)
    (fixture / 'temporary').mkdir()
    (fixture / 'external').mkdir()
    (fixture / 'external/attachment.txt').write_text('USER_UPLOAD')
    payload = b'USER_UPLOAD'
    with tarfile.open(fixture / 'external/attachment.tar.gz', 'w:gz') as archive:
        entry = tarfile.TarInfo('hello.txt')
        entry.size = len(payload)
        archive.addfile(entry, io.BytesIO(payload))
    (fixture / 'workspace/input.txt').write_text('WORKSPACE')
    try:
        (fixture / 'workspace/escape').symlink_to('../external', target_is_directory=True)
    except OSError as error:
        print('SKIP symlink fixture: ' + str(error), file=sys.stderr)
    print(out.resolve())


if __name__ == '__main__':
    generate(Path(sys.argv[1]).resolve())
