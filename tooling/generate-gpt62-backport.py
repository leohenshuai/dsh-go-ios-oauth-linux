#!/usr/bin/env python3
"""Reproducibly backport only verified GPT-6.2 entries; do not upgrade pi-ai."""
import argparse
import base64
import difflib
import hashlib
import importlib.util
import json
import sys
from pathlib import Path
import tarfile

sys.dont_write_bytecode = True
REPO = Path(__file__).resolve().parents[1]
VERSION = '1.8.0'
INTEGRITY = 'sha512-piJgd8RcoF4AmGB2wHXdefCa7ERua9bgnTZTTJNaEfgiTt8Q3mAcvVWSavEk43/S9WG58lK8O36RTJty6EFUDw=='
IDS = {'openai': ['gpt-6.2-astra', 'gpt-6.2-astra-healthcare', 'gpt-6.2-sol', 'gpt-6.2-sol-healthcare'],
       'openai-codex': ['gpt-6.2-astra', 'gpt-6.2-sol']}


def verified(path, integrity):
    data = path.read_bytes()
    actual = 'sha512-' + base64.b64encode(hashlib.sha512(data).digest()).decode()
    if actual != integrity:
        raise ValueError('Package integrity differs: ' + str(path))
    return tarfile.open(path)


def feature_codex_prefix(original):
    """Keep the feature branch's speed/routing patch ahead of this backport."""
    spec = importlib.util.spec_from_file_location('gpt62_rtbuild', REPO / 'runtime/lib/rtbuild.py')
    rtbuild = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(rtbuild)
    target = 'node_modules/@earendil-works/pi-ai/dist/api/openai-codex-responses.js'
    pins = json.loads((REPO / 'runtime/patches/pins.json').read_text())
    expected = pins['patches']['piai-speed-tier.diff']['0.2.2-rc.1'][target]
    if hashlib.sha256(original.encode()).hexdigest() != expected['before']:
        raise ValueError('Unexpected Codex pre-speed source')
    changes = rtbuild.parse_unified_diff((REPO / 'runtime/patches/piai-speed-tier.diff').read_text())
    matches = [hunks for path, hunks in changes if path == target]
    if len(matches) != 1:
        raise ValueError('Expected one Codex speed/routing change')
    data = rtbuild.apply_hunks(original, matches[0], target)
    if hashlib.sha256(data.encode()).hexdigest() != expected['after']:
        raise ValueError('Codex speed prefix hash differs')
    return data


def generate(baseline_path, latest_path):
    lock = json.loads((REPO / 'runtime/locks/dsh-0.2.2-rc.1/package-lock.json').read_text())
    locked = lock['packages']['node_modules/@earendil-works/pi-ai']
    with verified(baseline_path, locked['integrity']) as baseline, verified(latest_path, INTEGRITY) as latest:
        read = lambda archive, name: archive.extractfile('package/' + name).read().decode()
        if json.loads(read(latest, 'package.json'))['version'] != VERSION:
            raise ValueError('Unexpected source package version')
        patch, pins, snapshot = [], {}, {}
        def change(name, before, after):
            target = 'node_modules/@earendil-works/pi-ai/' + name
            patch.extend(difflib.unified_diff(before.splitlines(keepends=True), after.splitlines(keepends=True),
                                            'a/' + target, 'b/' + target))
            pins[target] = {'after': hashlib.sha256(after.encode()).hexdigest(),
                            'before': hashlib.sha256(before.encode()).hexdigest()}
        for provider, ids in IDS.items():
            name = 'dist/providers/data/' + provider + '.json'
            before = read(baseline, name)
            old, new = json.loads(before), json.loads(read(latest, name))
            api = 'openai-responses' if provider == 'openai' else 'openai-codex-responses'
            entries = {('chat:' + id): new[api]['chat:' + id] for id in ids}
            if any(key in old[api] for key in entries):
                raise ValueError('Baseline already contains GPT-6.2; reassess the backport')
            for key, entry in entries.items():
                if entry['provider'] != provider or entry['api'] != api or key != 'chat:' + entry['id']:
                    raise ValueError('Source model identity differs')
            snapshot[provider] = {api: entries}
            old[api].update(entries)
            change(name, before, json.dumps(old, separators=(',', ':'), ensure_ascii=False) + '\n')
        name = 'dist/api/openai-codex-responses.js'
        before = feature_codex_prefix(read(baseline, name))
        needle = '    if (options?.temperature !== undefined) {\n        body.temperature = options.temperature;\n    }'
        if before.count(needle) != 1:
            raise ValueError('Codex request builder changed')
        after = before.replace(needle,
            '    // GPT-6.2 Codex rejects temperature, including reviewer defaults.\n'
            '    if (options?.temperature !== undefined && model.id !== "gpt-6.2-astra" && model.id !== "gpt-6.2-sol") {\n'
            '        body.temperature = options.temperature;\n    }')
        change(name, before, after)
    (REPO / 'runtime/patches/piai-gpt62-models.diff').write_text(''.join(patch))
    (REPO / 'runtime/provider-discovery/gpt62-models.json').write_text(json.dumps(snapshot, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({'piai-gpt62-models.diff': {'0.2.2-rc.1': pins}}, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline-tar', type=Path, required=True)
    parser.add_argument('--latest-tar', type=Path, required=True)
    args = parser.parse_args()
    generate(args.baseline_tar, args.latest_tar)
