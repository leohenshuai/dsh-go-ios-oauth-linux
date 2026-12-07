#!/usr/bin/env python3
"""Regress the real guest generator/fixed-loader contract before packaging."""
import importlib.util
import json
from pathlib import Path
import re
import sys
import unittest

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('guest_specialization', Path(__file__).with_name('guest-specialization.py'))
guest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guest)
LOADER = ROOT / 'runtime/ios/guest/overrides.mjs'
PATTERN = rb'const approved = new Set\((\[[\s\S]*?\])\);'
NODES = {'runtime/ohos/process/node-command.mjs', 'runtime/ohos/process/node-script.mjs', 'runtime/ohos/process/node-worker-paths.mjs'}

class GuestOverrideManifest(unittest.TestCase):
    def setUp(self):
        self.loader = LOADER.read_bytes()
        self.mapping = {name: 'runtime/ios/guest/overrides/' + name for name in guest.EDITS}
        self.approved = json.loads(re.search(PATTERN, self.loader).group(1))

    def test_real_generated_manifest_matches_fixed_loader_and_includes_node_overrides(self):
        self.assertTrue(NODES.issubset(self.mapping))
        guest.validate_override_manifest(self.loader, self.mapping)

    def test_pre_fix_nine_entry_whitelist_reproduces_reported_contract_failure(self):
        old = [name for name in self.approved if name not in NODES]
        self.assertEqual(len(old), 9)
        broken = re.sub(PATTERN, lambda _: b'const approved = new Set(' + json.dumps(old).encode() + b');', self.loader)
        with self.assertRaisesRegex(ValueError, 'differs from the fixed loader whitelist'):
            guest.validate_override_manifest(broken, self.mapping)

    def test_missing_mapping_entry_is_rejected(self):
        self.mapping.pop(next(iter(NODES)))
        with self.assertRaises(ValueError): guest.validate_override_manifest(self.loader, self.mapping)

    def test_unknown_mapping_entry_is_rejected(self):
        self.mapping['runtime/unapproved.mjs'] = 'runtime/ios/guest/overrides/runtime/unapproved.mjs'
        with self.assertRaises(ValueError): guest.validate_override_manifest(self.loader, self.mapping)

    def test_redirected_replacement_is_rejected(self):
        self.mapping[next(iter(NODES))] = '../outside.mjs'
        with self.assertRaises(ValueError): guest.validate_override_manifest(self.loader, self.mapping)

    def test_duplicate_fixed_approval_is_rejected(self):
        duplicate = self.approved + [self.approved[0]]
        broken = re.sub(PATTERN, lambda _: b'const approved = new Set(' + json.dumps(duplicate).encode() + b');', self.loader)
        with self.assertRaisesRegex(ValueError, 'whitelist is invalid'): guest.validate_override_manifest(broken, self.mapping)

    def test_missing_or_duplicate_whitelist_declaration_is_rejected(self):
        for broken in (b'// missing declaration', self.loader + self.loader):
            with self.subTest(length=len(broken)):
                with self.assertRaises(ValueError): guest.validate_override_manifest(broken, self.mapping)

if __name__ == '__main__': unittest.main(verbosity=2)
