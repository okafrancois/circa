#!/usr/bin/env python3
"""Build r34 with the complete r33 union and the native context menu toast guard."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('r34_composition', REPO / 'scripts/cef-engine-r33-build.py')
composition = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(composition)
composition.PATCHES = REPO / 'native/OrbitChromium/cef-patches/engine-r34'
composition.FLAVOR = 'orbit-engine-extensions-r34'
base_check = composition.check_pins


def check_pins(pins):
    base_check(pins)
    previous = composition.PATCHES.parent / 'engine-r33'
    before = json.loads((previous / 'source.json').read_text())
    for key in ('chromium_tag', 'chromium_commit', 'cef_base', 'cef_tree', 'cef_patch_sha256',
                'dependencies', 'dependency_patches', 'depot_tools', 'side_api_version', 'wrapper_api_version'):
        if pins[key] != before[key]:
            raise SystemExit('The r34 native toast fix must preserve r33: ' + key)
    delta = composition.PATCHES / 'views-toast.patch'
    if hashlib.sha256(delta.read_bytes()).hexdigest() != pins['views_toast_patch_sha256']:
        raise SystemExit('Native toast delta checksum mismatch')
    with tempfile.TemporaryDirectory(prefix='r34-composition-') as temporary:
        env = dict(os.environ, GIT_INDEX_FILE=str(Path(temporary) / 'index'))
        def git(*args):
            return subprocess.check_output(['git', *args], cwd=composition.x2.SRC, env=env)
        git('read-tree', 'HEAD')
        git('apply', '--cached', str(previous / 'chromium.patch'))
        git('apply', '--cached', str(delta))
        actual = git('diff', '--cached', '--binary', '--full-index', '--ignore-submodules=all', 'HEAD')
        if actual != (composition.PATCHES / 'chromium.patch').read_bytes():
            raise SystemExit('The r34 source must be exactly the complete r33 union plus the native toast fix')


composition.check_pins = check_pins

if __name__ == '__main__':
    raise SystemExit(composition.main(default_logs=Path('/tmp/circa-maintenance-2026-12-12/engine-r34')))
