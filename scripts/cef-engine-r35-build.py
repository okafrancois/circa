#!/usr/bin/env python3
"""Build r35: the complete r34 composition on Chromium 160.0.8195.40.

Run cef-engine-security-update.py --version 160.0.8195.40 first. The r33 admission gate
checks the release, dependencies, CEF tree and exact working source; this driver also
requires every r34 fork line, so a roll cannot drop or add fork code.
"""
import importlib.util
import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('r35_composition', REPO / 'scripts/cef-engine-r33-build.py')
composition = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(composition)
composition.PATCHES = REPO / 'native/OrbitChromium/cef-patches/engine-r35'
composition.FLAVOR = 'orbit-engine-extensions-r35'
base_check = composition.check_pins
PRESERVED = ('cef_branch', 'cef_base', 'cef_commit', 'cef_tree', 'cef_patch_sha256', 'dependencies', 'depot_tools',
             'side_api_version', 'wrapper_api_version', 'webauthn_keychain_access_group')


def fork_changes(patch):
    """Every file header and changed line of a patch, without context, positions or blob ids."""
    return [line for line in Path(patch).read_bytes().split(b'\n') if line[:1] in (b'+', b'-')]


def check_pins(pins):
    previous = composition.PATCHES.parent / 'engine-r34'
    before = json.loads((previous / 'source.json').read_text())
    for key in PRESERVED:
        if pins[key] != before[key]:
            raise SystemExit('The r35 roll must preserve r34: ' + key)
    if {name: entry['sha256'] for name, entry in pins['dependency_patches'].items()} \
            != {name: entry['sha256'] for name, entry in before['dependency_patches'].items()}:
        raise SystemExit('The r35 roll must preserve r34: dependency_patches')
    if fork_changes(composition.PATCHES / 'chromium.patch') != fork_changes(previous / 'chromium.patch'):
        raise SystemExit('The rolled Chromium patch must carry exactly the r34 fork changes')
    base_check(pins)


composition.check_pins = check_pins

if __name__ == '__main__':
    raise SystemExit(composition.main(default_logs=Path('/tmp/circa-maintenance-2026-12-13/engine-r35')))
