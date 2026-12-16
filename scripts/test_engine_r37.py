"""Offline checks of the r37 roll: the complete r36 fork on a newer 8195 release."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('r37_test', Path(__file__).with_name('cef-engine-r37-build.py'))
engine = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(engine)
PATCHES = engine.composition.PATCHES


class EngineR37Tests(unittest.TestCase):
    def setUp(self):
        self.pins = json.loads((PATCHES / 'source.json').read_text())
        self.before = json.loads((PATCHES.parent / 'engine-r36/source.json').read_text())
        mock = patch.object(engine, 'base_check', lambda _: None)
        mock.start()
        self.addCleanup(mock.stop)
        dependency = patch.object(engine.composition, 'git', lambda root, *args: self.pins['dependencies'][args[-1].split(':', 1)[1]])
        dependency.start()
        self.addCleanup(dependency.stop)

    def test_rolls_forward_on_the_same_branch(self):
        self.assertEqual(self.pins['flavor'], engine.composition.FLAVOR)
        self.assertEqual(self.pins['previous_flavor'], self.before['flavor'])
        self.assertEqual(self.pins['previous_chromium_tag'], self.before['chromium_tag'])
        self.assertEqual(self.pins['previous_chromium_commit'], self.before['chromium_commit'])
        self.assertNotEqual(self.pins['chromium_commit'], self.before['chromium_commit'])
        old, new = ([int(part) for part in pins['chromium_tag'].split('.')] for pins in (self.before, self.pins))
        self.assertEqual(new[:3], old[:3])
        self.assertGreater(new[3], old[3])
        self.assertIn(engine.composition.FLAVOR, engine.composition.x2.PATCHED_FLAVORS)

    def test_every_recorded_patch_exists_and_matches_its_checksum(self):
        entries = [('chromium.patch', self.pins['chromium_patch_sha256']),
                   (self.pins['cef_patch'], self.pins['cef_patch_sha256']),
                   (self.pins['chromium_direct_patch'], self.pins['chromium_direct_patch_sha256'])]
        entries += [(entry['patch'], entry['sha256']) for entry in self.pins['dependency_patches'].values()]
        for name, expected in entries:
            with self.subTest(patch=name):
                self.assertEqual(hashlib.sha256((PATCHES / name).read_bytes()).hexdigest(), expected)

    def test_complete_r36_fork_is_admitted(self):
        engine.check_pins(self.pins)

    def test_changed_contract_is_rejected(self):
        for key in engine.PRESERVED:
            with self.subTest(key=key), self.assertRaisesRegex(SystemExit, 'preserve r36: ' + key):
                engine.check_pins(dict(self.pins, **{key: 'unexpected'}))
        with self.assertRaisesRegex(SystemExit, 'preserve r36: dependency patch set'):
            engine.check_pins(dict(self.pins, dependency_patches={}))
        with self.assertRaisesRegex(SystemExit, 'preserve r36: dependency set'):
            engine.check_pins(dict(self.pins, dependencies={}))

    def test_dependency_revision_outside_the_upstream_release_is_rejected(self):
        with patch.object(engine.composition, 'git', lambda *args: 'unexpected'), \
                self.assertRaisesRegex(SystemExit, 'Dependency must match the pinned Chromium release'):
            engine.check_pins(self.pins)

    def test_dropped_dependency_fork_lines_are_rejected(self):
        entry = dict(self.pins['dependency_patches']['v8'], patch='source.json')
        dependencies = dict(self.pins['dependency_patches'], v8=entry)
        with self.assertRaisesRegex(SystemExit, 'exactly the r36 fork changes: v8'):
            engine.check_pins(dict(self.pins, dependency_patches=dependencies))

    def test_a_dropped_or_added_fork_line_is_rejected(self):
        original = (PATCHES / 'chromium.patch').read_bytes()
        guard = next(line for line in (PATCHES.parent / 'engine-r34/views-toast.patch').read_bytes().split(b'\n')
                     if line.startswith(b'+') and not line.startswith(b'+++'))
        self.assertIn(guard + b'\n', original)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'engine-r37').mkdir()
            for number in (34, 35, 36):
                shutil.copytree(PATCHES.parent / ('engine-r' + str(number)), root / ('engine-r' + str(number)))
            for path in PATCHES.glob('*.patch'):
                shutil.copy(path, root / 'engine-r37' / path.name)
            for changed in (original.replace(guard + b'\n', b'', 1), original + b'+unexpected\n'):
                (root / 'engine-r37/chromium.patch').write_bytes(changed)
                with patch.object(engine.composition, 'PATCHES', root / 'engine-r37'), \
                        self.assertRaisesRegex(SystemExit, 'exactly the r36 fork changes'):
                    engine.check_pins(self.pins)


if __name__ == '__main__':
    unittest.main()
