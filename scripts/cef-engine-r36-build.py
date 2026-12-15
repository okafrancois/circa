#!/usr/bin/env python3
"""Build r36: the complete r35 composition on Chromium 160.0.8195.43.

Run cef-engine-security-update.py --version 160.0.8195.43 first. Admit only
the pinned upstream Git dependency rolls and the complete existing fork.
"""
import importlib.util
import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('r36_composition', REPO / 'scripts/cef-engine-r33-build.py')
composition = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(composition)
composition.PATCHES = REPO / 'native/OrbitChromium/cef-patches/engine-r36'
composition.FLAVOR = 'orbit-engine-extensions-r36'
base_check = composition.check_pins
PRESERVED = ('cef_branch', 'cef_base', 'cef_commit', 'cef_tree', 'cef_patch_sha256', 'depot_tools',
             'side_api_version', 'wrapper_api_version', 'webauthn_keychain_access_group')


def fork_changes(patch):
    """Every file header and changed line, without upstream context, positions or blob IDs."""
    return [line for line in Path(patch).read_bytes().split(b'\n') if line[:1] in (b'+', b'-')]


def check_pins(pins):
    previous = composition.PATCHES.parent / 'engine-r35'
    before = json.loads((previous / 'source.json').read_text())
    for key in PRESERVED:
        if pins[key] != before[key]:
            raise SystemExit('The r36 roll must preserve r35: ' + key)
    if pins['dependencies'].keys() != before['dependencies'].keys():
        raise SystemExit('The r36 roll must preserve r35: dependency set')
    if pins['dependency_patches'].keys() != before['dependency_patches'].keys():
        raise SystemExit('The r36 roll must preserve r35: dependency patch set')
    for name, revision in pins['dependencies'].items():
        upstream = composition.git(composition.x2.SRC, 'rev-parse', pins['chromium_commit'] + ':' + name)
        if revision != upstream:
            raise SystemExit('Dependency must match the pinned Chromium release: ' + name)
    for name, entry in pins['dependency_patches'].items():
        if fork_changes(composition.PATCHES / entry['patch']) != fork_changes(previous / before['dependency_patches'][name]['patch']):
            raise SystemExit('The rolled dependency patch must carry exactly the r35 fork changes: ' + name)
    if fork_changes(composition.PATCHES / 'chromium.patch') != fork_changes(previous / 'chromium.patch'):
        raise SystemExit('The rolled Chromium patch must carry exactly the r35 fork changes')
    base_check(pins)


composition.check_pins = check_pins

if __name__ == '__main__':
    raise SystemExit(composition.main(default_logs=Path('/tmp/circa-maintenance-2026-12-15-child/engine-r36')))
