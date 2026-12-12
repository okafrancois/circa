"""Verify that the native toast fix cannot discard or replace the earlier fork union."""
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('r34_test', Path(__file__).with_name('cef-engine-r34-build.py'))
engine = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(engine)


class EngineR34CompositionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        self.source = root / 'source'
        self.source.mkdir()
        self.git('init', '-q')
        self.git('config', 'user.name', 'Synthetic Test')
        self.git('config', 'user.email', 'synthetic@example.invalid')
        source = self.source / 'source.cc'
        source.write_text('base\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'Create synthetic baseline')
        base = self.git('rev-parse', 'HEAD').decode().strip()
        source.write_text('maintained fork\n')
        self.git('commit', '-qam', 'Preserve synthetic fork')
        previous = self.git('rev-parse', 'HEAD').decode().strip()
        source.write_text('maintained fork\nnative guard\n')
        self.git('commit', '-qam', 'Add synthetic compatibility guard')
        current = self.git('rev-parse', 'HEAD').decode().strip()
        before = root / 'engine-r33'
        self.patches = root / 'engine-r34'
        before.mkdir()
        self.patches.mkdir()
        diff = lambda a, b: self.git('diff', '--binary', '--full-index', a, b)
        (before / 'chromium.patch').write_bytes(diff(base, previous))
        (self.patches / 'chromium.patch').write_bytes(diff(base, current))
        delta = diff(previous, current)
        (self.patches / 'views-toast.patch').write_bytes(delta)
        self.pins = {key: key for key in ('chromium_tag', 'chromium_commit', 'cef_base', 'cef_tree',
                     'cef_patch_sha256', 'dependencies', 'dependency_patches', 'depot_tools',
                     'side_api_version', 'wrapper_api_version')}
        (before / 'source.json').write_text(json.dumps(self.pins))
        self.pins['views_toast_patch_sha256'] = hashlib.sha256(delta).hexdigest()
        self.git('checkout', '--detach', base)
        for target, name, value in [(engine, 'base_check', lambda _: None),
                                    (engine.composition, 'PATCHES', self.patches),
                                    (engine.composition, 'x2', SimpleNamespace(SRC=self.source))]:
            mock = patch.object(target, name, value)
            mock.start()
            self.addCleanup(mock.stop)

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.source, stderr=subprocess.DEVNULL)

    def test_exact_previous_union_and_guard_are_admitted(self):
        engine.check_pins(self.pins)

    def test_a_complete_snapshot_that_loses_the_previous_fork_is_rejected(self):
        (self.patches / 'chromium.patch').write_bytes(b'')
        with self.assertRaisesRegex(SystemExit, 'exactly the complete r33 union'):
            engine.check_pins(self.pins)

    def test_changed_native_api_is_rejected(self):
        self.pins['side_api_version'] = 999
        with self.assertRaisesRegex(SystemExit, 'preserve r33: side_api_version'):
            engine.check_pins(self.pins)

    def test_changed_delta_is_rejected(self):
        (self.patches / 'views-toast.patch').write_text('unexpected change')
        with self.assertRaisesRegex(SystemExit, 'checksum mismatch'):
            engine.check_pins(self.pins)


if __name__ == '__main__':
    unittest.main()
