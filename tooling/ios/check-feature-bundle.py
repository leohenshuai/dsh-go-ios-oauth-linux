#!/usr/bin/env python3
"""Read-only packaging gate for OAuth and iSH; no credentials or network access."""
import json
from pathlib import Path
import plistlib
import sys
import zipfile


def check(app):
    app = Path(app)
    required = [
        'Frameworks/DshGuest.framework/DshGuest',
        'Frameworks/DshGuestBridge.framework/DshGuestBridge',
        'Frameworks/NodeMobile.framework/NodeMobile',
        'Frameworks/DshNodeHost.framework/DshNodeHost',
        'dsh-runtime/runtime.zip',
        'dsh-runtime/auth/index.mjs',
        'dsh-runtime/auth/bridge.mjs',
        'dsh-runtime/auth/siwc/oauth.mjs',
        'dsh-runtime/auth/siwc/provider.mjs',
        'dsh-runtime/auth/siwc/store.mjs',
        'dsh-runtime/auth/google/index.mjs',
        'dsh-runtime/auth/google/oauth.mjs',
        'dsh-runtime/auth/google/models.json',
        'dsh-runtime/phone/plugin.mjs',
        'dsh-runtime/browser/actions.mjs',
        'dsh-runtime/system/actions.mjs',
    ]
    missing = [name for name in required if not (app / name).is_file() or (app / name).stat().st_size == 0]
    if missing:
        raise ValueError('Missing bundle resources: ' + ', '.join(missing))
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != 'io.github.ccch1mneyyy.dshgo':
        raise ValueError('Bundle identifier changed; existing app data would not be preserved')
    if info.get('CFBundleShortVersionString') != '1.7.0':
        raise ValueError('Not the requested 1.7.0 baseline')
    with zipfile.ZipFile(app / 'dsh-runtime/runtime.zip') as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError('Duplicate entries in runtime archive')
        adapter = archive.read('files/node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js').decode()
        if 'createAppGoogleProviders' not in adapter:
            raise ValueError('Google OAuth catalog specialization not embedded')
        for name in ['index.mjs', 'oauth.mjs', 'clients.mjs', 'models.json', 'LICENSE', 'NOTICE.md']:
            if not archive.read('files/runtime/ios/auth/google/' + name):
                raise ValueError('Empty Google provider source: ' + name)
        entry = archive.read('files/runtime/ios/guest/paths.mjs').decode()
        if '--jitless --v8-pool-size=1' not in entry:
            raise ValueError('Guest Node stability options not embedded')
        manifest = json.loads(archive.read('manifest.json'))
        if not manifest.get('files'):
            raise ValueError('Runtime integrity manifest missing')
    print('PASS: 1.7.0 identity, native Linux frameworks, OAuth resources and specialized runtime bundled')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: check-feature-bundle.py /path/to/Runner.app')
    try:
        check(sys.argv[1])
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        sys.exit('FAIL: ' + str(error))
