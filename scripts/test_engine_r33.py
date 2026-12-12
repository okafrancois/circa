"""Exercise the complete source admission gate with synthetic Git repositories."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('r33_admission_test', Path(__file__).with_name('cef-engine-r33-build.py'))
engine = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(engine)


def git(root, *args):
    return subprocess.check_output(['git', *args], cwd=root, stderr=subprocess.DEVNULL)


def create_repo(root, name, text):
    root.mkdir(parents=True, exist_ok=True)
    git(root, 'init', '-q')
    git(root, 'config', 'user.name', 'Synthetic Test')
    git(root, 'config', 'user.email', 'synthetic@example.invalid')
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    git(root, 'add', '.')
    git(root, 'commit', '-qm', 'Create synthetic source')
    return git(root, 'rev-parse', 'HEAD').decode().strip()


class EngineR33ManifestTests(unittest.TestCase):
    def test_driver_loads_its_own_milestone_and_preserves_the_native_contract(self):
        pins = json.loads((engine.PATCHES / 'source.json').read_text())
        self.assertEqual(pins['flavor'], engine.FLAVOR)
        self.assertEqual(pins['cef_branch'], '8195')
        self.assertEqual(pins['chromium_tag'], '160.0.8195.39')
        self.assertEqual(pins['side_api_version'], 19)
        self.assertEqual(pins['wrapper_api_version'], engine.WRAPPER_API_VERSION)

    def test_every_line_added_by_the_earlier_deltas_remains_in_the_union(self):
        def added(path):
            return [re.sub(r'\s+', '', line[1:]) for line in path.read_text().split('\n')
                    if line.startswith('+') and not line.startswith('+++ ') and re.search(r'\w', line)]
        deltas = {'cef': ('engine-r24/cef-delta.patch', 'engine-r27/cef-delta.patch', 'engine-r30/cef-delta.patch'),
                  'chromium': ('engine-r22/os-crypt-owned-directory.patch', 'engine-r23/system-passkeys.patch',
                               'engine-r24/chromium-delta.patch', 'engine-r26/user-script-listener-shutdown.patch',
                               'engine-r27/chromium-delta.patch', 'engine-r32/cef-dialog-compatibility.patch')}
        for name, patches in deltas.items():
            union = set(added(engine.PATCHES / (name + '.patch')))
            for delta in patches:
                with self.subTest(delta=delta):
                    lines = added(engine.PATCHES.parent / delta)
                    self.assertTrue(lines)
                    self.assertEqual([line for line in lines if line not in union], [])

    def test_release_descriptor_and_registry_select_this_engine(self):
        config = json.loads((engine.REPO / 'release/config.json').read_text())
        descriptor = json.loads((engine.REPO / 'release/engine.json').read_text())
        self.assertEqual(config['cef_flavor'], descriptor['flavor'])
        self.assertGreaterEqual(int(descriptor['flavor'].rsplit('-r', 1)[1]), 33)
        self.assertIn(engine.FLAVOR, engine.x2.PATCHED_FLAVORS)
        cmake = (engine.REPO / 'native/OrbitChromium/CMakeLists.txt').read_text()
        self.assertEqual(re.search(r'CEF_API_VERSION[^0-9]*([0-9]+)', cmake)[1], engine.WRAPPER_API_VERSION)


class EngineR33AdmissionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.src = self.root / 'chromium/src'
        self.version = 'MAJOR=160\nMINOR=0\nBUILD=8195\nPATCH=39\n'
        chromium = create_repo(self.src, 'chrome/VERSION', self.version)
        self.cef = self.src / 'cef'
        base = create_repo(self.cef, 'source.cc', 'base\n')
        (self.cef / 'source.cc').write_text('complete fork\n')
        git(self.cef, 'commit', '-qam', 'Add synthetic fork')
        cef_patch = git(self.cef, 'diff', '--binary', '--full-index', base, 'HEAD')
        depot = create_repo(self.root / 'depot_tools', 'tool.py', '# synthetic\n')
        self.dependency = self.src / 'v8'
        dependency = create_repo(self.dependency, 'source.cc', 'dependency\n')
        (self.dependency / 'source.cc').write_text('dependency patch\n')
        dependency_patch = git(self.dependency, 'diff', '--binary', '--full-index', '--ignore-submodules=all', 'HEAD')
        (self.src / 'chrome/VERSION').write_text(self.version + '# synthetic fork\n')
        chromium_patch = git(self.src, 'diff', '--binary', '--full-index', '--ignore-submodules=all', 'HEAD')
        self.patches = self.root / 'patches'
        self.patches.mkdir()
        for name, data in [('cef.patch', cef_patch), ('chromium.patch', chromium_patch), ('v8.patch', dependency_patch)]:
            (self.patches / name).write_bytes(data)
        digest = lambda data: hashlib.sha256(data).hexdigest()
        self.pins = dict(chromium_commit=chromium, chromium_tag='160.0.8195.39',
                         dependencies={'v8': dependency}, depot_tools=depot,
                         cef_base=base, cef_tree=git(self.cef, 'rev-parse', 'HEAD^{tree}').decode().strip(),
                         cef_patch_sha256=digest(cef_patch), chromium_patch_sha256=digest(chromium_patch),
                         dependency_patches={'v8': {'patch': 'v8.patch', 'sha256': digest(dependency_patch)}})
        fake = SimpleNamespace(SRC=self.src, CEF_REPO=self.cef, FORK=self.root)
        self.x2 = patch.object(engine, 'x2', fake)
        self.x2.start()
        self.addCleanup(self.x2.stop)
        self.paths = patch.object(engine, 'PATCHES', self.patches)
        self.paths.start()
        self.addCleanup(self.paths.stop)

    def test_complete_composition_is_admitted(self):
        engine.check_pins(self.pins)

    def test_extra_chromium_change_is_rejected(self):
        (self.src / 'chrome/VERSION').write_text(self.version + '# unexpected change\n')
        with self.assertRaisesRegex(SystemExit, 'Chromium'):
            engine.check_pins(self.pins)

    def test_untracked_cef_source_cannot_escape_the_recorded_union(self):
        (self.cef / 'unrecorded.inc').write_text('synthetic source\n')
        with self.assertRaisesRegex(SystemExit, 'untracked CEF'):
            engine.check_pins(self.pins)

    def test_dependency_patch_drift_is_rejected(self):
        (self.dependency / 'source.cc').write_text('unexpected dependency patch\n')
        with self.assertRaisesRegex(SystemExit, 'Dependency patch composition'):
            engine.check_pins(self.pins)


if __name__ == '__main__':
    unittest.main()
