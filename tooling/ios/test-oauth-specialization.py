#!/usr/bin/env python3
"""Source/packaging regression tests; does not compile or claim real OAuth success."""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('oauth_specialization', Path(__file__).with_name('oauth-specialization.py'))
oauth = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oauth)

FIXTURE = '''let providerIndex;
function catalogProviders() {
 providerIndex ??= new Map(builtinProviders().filter(servesChat).map((provider) => [provider.id, provider]));
 return providerIndex;
}
function catalogModels(provider) {
 const models = getBuiltinModels(provider);
 return models;
}
'''


class OAuthSpecialization(unittest.TestCase):
    def test_catalog_is_registered_before_any_profile_can_be_loaded(self):
        result = oauth.specialize_adapter(FIXTURE.encode()).decode()
        self.assertLess(result.index('await createAppGoogleProviders'), result.index('let providerIndex;'))
        self.assertIn('...appCatalogProviders', result)
        self.assertIn('appCatalogProviders.get(provider)?.getModels() ?? getBuiltinModels(provider)', result)
        self.assertIn('../../../../runtime/ios/auth/google/index.mjs', result)
        self.assertNotIn('registerGoogleProviders', result)  # no duplicate flow registration

    def test_upstream_drift_and_double_specialization_are_rejected(self):
        for source in (FIXTURE.replace('let providerIndex;', 'let providerIndex = null;'),
                       FIXTURE + 'let providerIndex;',
                       oauth.specialize_adapter(FIXTURE.encode()).decode()):
            with self.subTest(source=source[:50]):
                with self.assertRaises(ValueError):
                    oauth.specialize_adapter(source.encode())

    def test_only_declared_google_source_files_are_bundled(self):
        files = oauth.google_files(ROOT)
        self.assertEqual(len(files), 14)
        self.assertIn(b'"type": "module"', files['runtime/ios/auth/google/package.json'])
        self.assertIn('runtime/ios/auth/google/LICENSE', files)
        self.assertIn('runtime/ios/auth/google/models.json', files)
        for name, data in files.items():
            self.assertTrue(data, name)
            self.assertTrue(name.startswith('runtime/ios/auth/google/'))
            self.assertNotIn('credentials', name)

    def test_ios_auth_registration_is_independent_from_phone(self):
        source = (ROOT / 'app/ios/Runner/EngineChannel.swift').read_text()
        block = source.split('private func prepareHostPlugins() throws {', 1)[1].split('// MARK: Phone actions', 1)[0]
        self.assertLess(block.index('"dsh-app-auth"'), block.index('try preparePhone()'))
        self.assertLess(block.index('catch {'), block.index('patch.write'))
        self.assertEqual(block.count('patch.write'), 1)
        self.assertIn('try prepareHostPlugins()', source)
        self.assertNotIn('if (try? preparePhone()) == nil', source)


if __name__ == '__main__':
    unittest.main()
