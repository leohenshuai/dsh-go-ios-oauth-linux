"""iOS-only Google OAuth catalog specialization; shared runtime stays unchanged."""
from pathlib import Path

ADAPTER = 'node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js'


def specialize_adapter(original: bytes) -> bytes:
    text = original.decode('utf-8')
    edits = (
        ('let providerIndex;', '''// App-local Google providers are loaded before any restored profile is validated.
// These modules ship inside the hash-verified iOS runtime, not user configuration.
const { createGoogleProviders: createAppGoogleProviders } = await import("../../../../runtime/ios/auth/google/index.mjs");
const appCatalogProviders = new Map((await createAppGoogleProviders({
    hostImport: (specifier) => import(specifier),
    project: process.env.GOOGLE_CLOUD_PROJECT || undefined
})).map((provider) => [provider.id, provider]));
let providerIndex;'''),
        ('providerIndex ??= new Map(builtinProviders().filter(servesChat).map((provider) => [provider.id, provider]));',
         'providerIndex ??= new Map([...builtinProviders().filter(servesChat).map((provider) => [provider.id, provider]), ...appCatalogProviders]);'),
        ('const models = getBuiltinModels(provider);',
         'const models = appCatalogProviders.get(provider)?.getModels() ?? getBuiltinModels(provider);'),
    )
    for before, after in edits:
        if text.count(before) != 1:
            raise ValueError('iOS Google OAuth adapter input differs at: ' + before)
        text = text.replace(before, after)
    return text.encode('utf-8')


def google_files(root: Path) -> dict[str, bytes]:
    source = root / 'app/assets/engine/auth/google'
    expected = {
        'index.mjs', 'oauth.mjs', 'clients.mjs', 'models.json', 'package.json', 'LICENSE', 'NOTICE.md',
        'vendor/models.js', 'vendor/providers/google-gemini-cli.js',
        'vendor/providers/google-shared.js', 'vendor/providers/transform-messages.js',
        'vendor/providers/simple-options.js', 'vendor/utils/event-stream.js',
        'vendor/utils/sanitize-unicode.js',
    }
    # Explicit source-only allowlist: never bundle account grants or local config.
    return {'runtime/ios/auth/google/' + name: (source / name).read_bytes()
            for name in sorted(expected)}
