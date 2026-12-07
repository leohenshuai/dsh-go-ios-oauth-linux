#!/usr/bin/env python3
"""Exercise bundle gates with isolated fixtures, never an installed application."""
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

spec = importlib.util.spec_from_file_location('bundle_gate', Path(__file__).with_name('check-feature-bundle.py'))
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class BundleGate(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / 'Runner.app'
        resources = ['Frameworks/' + name + '.framework/' + name for name in
                     ('DshGuest', 'DshGuestBridge', 'NodeMobile', 'DshNodeHost')]
        resources += ['dsh-runtime/auth/' + name for name in
                      ('index.mjs', 'bridge.mjs', 'siwc/oauth.mjs', 'siwc/provider.mjs', 'siwc/store.mjs',
                       'google/index.mjs', 'google/oauth.mjs', 'google/models.json')]
        resources += ['dsh-runtime/phone/plugin.mjs', 'dsh-runtime/browser/actions.mjs', 'dsh-runtime/system/actions.mjs']
        for name in resources:
            path = self.app / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('fixture')
        self.info = {'CFBundleIdentifier': 'io.github.ccch1mneyyy.dshgo', 'CFBundleShortVersionString': '1.7.0'}
        self.write_info()
        self.write_runtime()

    def write_info(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))

    def write_runtime(self, specialized=True):
        with zipfile.ZipFile(self.app / 'dsh-runtime/runtime.zip', 'w') as archive:
            archive.writestr('files/node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js',
                             'createAppGoogleProviders' if specialized else 'upstream')
            for name in ('index.mjs', 'oauth.mjs', 'clients.mjs', 'models.json', 'LICENSE', 'NOTICE.md'):
                archive.writestr('files/runtime/ios/auth/google/' + name, 'fixture')
            archive.writestr('files/runtime/ios/guest/paths.mjs', '--jitless --v8-pool-size=1')
            archive.writestr('manifest.json', json.dumps({'files': [{'path': 'fixture'}]}))

    def test_complete_feature_bundle(self):
        gate.check(self.app)

    def test_missing_linux_framework_is_rejected(self):
        (self.app / 'Frameworks/DshGuest.framework/DshGuest').unlink()
        with self.assertRaisesRegex(ValueError, 'Missing bundle resources'):
            gate.check(self.app)

    def test_missing_auth_resource_is_rejected(self):
        (self.app / 'dsh-runtime/auth/google/oauth.mjs').unlink()
        with self.assertRaisesRegex(ValueError, 'Missing bundle resources'):
            gate.check(self.app)

    def test_wrong_baseline_is_rejected(self):
        self.info['CFBundleShortVersionString'] = '1.8.0'
        self.write_info()
        with self.assertRaisesRegex(ValueError, 'baseline'):
            gate.check(self.app)

    def test_unspecialized_runtime_is_rejected(self):
        self.write_runtime(specialized=False)
        with self.assertRaisesRegex(ValueError, 'specialization'):
            gate.check(self.app)


if __name__ == '__main__':
    unittest.main()
