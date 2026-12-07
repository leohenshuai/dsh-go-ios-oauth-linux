#!/usr/bin/env python3
"""Verify the backport with the real rtbuild parser and hash-pinned tarballs."""
import base64
import hashlib
import importlib.util
import json
import os
import sys
from pathlib import Path
import tarfile
import unittest

sys.dont_write_bytecode = True
REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('rtbuild', REPO / 'runtime/lib/rtbuild.py')
rtbuild = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rtbuild)


class Gpt62Backport(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        archive = os.environ.get('DSH_PI_AI_BASELINE_TAR')
        if not archive:
            raise unittest.SkipTest('Set DSH_PI_AI_BASELINE_TAR to the locked pi-ai 1.5.0 tarball')
        cls.pins = json.loads((REPO / 'runtime/patches/pins.json').read_text())
        cls.expected = cls.pins['patches']['piai-gpt62-models.diff']['0.2.2-rc.1']
        lock = json.loads((REPO / 'runtime/locks/dsh-0.2.2-rc.1/package-lock.json').read_text())
        integrity = 'sha512-' + base64.b64encode(hashlib.sha512(Path(archive).read_bytes()).digest()).decode()
        assert integrity == lock['packages']['node_modules/@earendil-works/pi-ai']['integrity']
        cls.before, cls.after = {}, {}
        changes = rtbuild.parse_unified_diff((REPO / 'runtime/patches/piai-gpt62-models.diff').read_text())
        with tarfile.open(archive) as source:
            for target, hunks in changes:
                entry = 'package/' + target.split('/pi-ai/', 1)[1]
                original = source.extractfile(entry).read().decode()
                if target.endswith('/api/openai-codex-responses.js'):
                    speed_pin = cls.pins['patches']['piai-speed-tier.diff']['0.2.2-rc.1'][target]
                    assert hashlib.sha256(original.encode()).hexdigest() == speed_pin['before']
                    speed_changes = rtbuild.parse_unified_diff((REPO / 'runtime/patches/piai-speed-tier.diff').read_text())
                    speed_hunks = [hunks for path, hunks in speed_changes if path == target]
                    assert len(speed_hunks) == 1
                    original = rtbuild.apply_hunks(original, speed_hunks[0], target)
                    assert hashlib.sha256(original.encode()).hexdigest() == speed_pin['after']
                cls.before[target] = original
                cls.after[target] = rtbuild.apply_hunks(original, hunks, target)
        output = os.environ.get('DSH_GPT62_TEST_ROOT')
        if output:
            root = Path(output)
            root.mkdir()  # Never overwrite another run or the installed engine.
            for target, data in cls.after.items():
                path = root / target
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(data)

    def test_every_hash_and_target_registration_matches(self):
        self.assertEqual(set(self.after), set(self.expected))
        for target, after in self.after.items():
            self.assertEqual(hashlib.sha256(self.before[target].encode()).hexdigest(), self.expected[target]['before'])
            self.assertEqual(hashlib.sha256(after.encode()).hexdigest(), self.expected[target]['after'])
        series = rtbuild.patch_names(str(REPO / 'runtime/patches'))
        self.assertEqual(series.count('piai-gpt62-models.diff'), 1)
        for target in ('android', 'ohos'):
            selected = self.pins['targetSets'][target]
            self.assertEqual(selected.count('piai-gpt62-models.diff'), 1)
            self.assertLess(selected.index('piai-speed-tier.diff'), selected.index('piai-gpt62-models.diff'))
        self.assertLess(series.index('piai-speed-tier.diff'), series.index('piai-gpt62-models.diff'))

    def test_new_catalog_entries_match_verified_snapshot_and_old_models_do_not_change(self):
        snapshot = json.loads((REPO / 'runtime/provider-discovery/gpt62-models.json').read_text())
        for provider in ('openai', 'openai-codex'):
            target = 'node_modules/@earendil-works/pi-ai/dist/providers/data/' + provider + '.json'
            before, after = json.loads(self.before[target]), json.loads(self.after[target])
            for api, entries in before.items():
                for key, model in entries.items():
                    self.assertEqual(after[api][key], model)
            for api, entries in snapshot[provider].items():
                self.assertEqual(set(after[api]) - set(before[api]), set(entries))
                for key, model in entries.items():
                    self.assertEqual(after[api][key], model)
                    self.assertIsNone(model['thinkingLevelMap']['off'])
                    self.assertEqual(model['thinkingLevelMap']['max'], 'max')
                    self.assertEqual(model['input'], ['text', 'image'])

    def test_verified_source_metadata_matches_snapshot(self):
        latest = os.environ.get('DSH_PI_AI_LATEST_TAR')
        if not latest:
            self.skipTest('Set DSH_PI_AI_LATEST_TAR to verify source provenance')
        provenance = json.loads((REPO / 'runtime/provider-discovery/gpt62-provenance.json').read_text())
        actual = 'sha512-' + base64.b64encode(hashlib.sha512(Path(latest).read_bytes()).digest()).decode()
        self.assertEqual(actual, provenance['integrity'])
        snapshot = json.loads((REPO / 'runtime/provider-discovery/gpt62-models.json').read_text())
        with tarfile.open(latest) as source:
            for provider, groups in snapshot.items():
                upstream = json.load(source.extractfile('package/dist/providers/data/' + provider + '.json'))
                for api, entries in groups.items():
                    for key, model in entries.items():
                        self.assertEqual(upstream[api][key], model)


if __name__ == '__main__':
    unittest.main(verbosity=2)
