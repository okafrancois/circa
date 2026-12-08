"""Offline checks of the r30 pins: the r29 composition plus the directory picker mode; no source tree or build is touched."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
PATCHES = ROOT / 'native/OrbitChromium/cef-patches'


def load_builder():
    spec = importlib.util.spec_from_file_location('r30_test', ROOT / 'scripts/cef-engine-r30-build.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class EngineR30Tests(unittest.TestCase):
    def setUp(self):
        self.pins = json.loads((PATCHES / 'engine-r30/source.json').read_text())
        self.r29 = json.loads((PATCHES / 'engine-r29/source.json').read_text())
        self.delta = (PATCHES / 'engine-r30' / self.pins['r30_cef_delta_patch']).read_text()

    def test_same_release_and_complete_r29_composition(self):
        self.assertEqual(self.pins['flavor'], 'orbit-engine-extensions-r30')
        self.assertEqual(self.pins['previous_flavor'], self.r29['flavor'])
        self.assertEqual(self.pins['union_from'], 'engine-r29')
        for key in ('chromium_tag', 'chromium_commit', 'previous_chromium_tag', 'previous_chromium_commit',
                    'cef_branch', 'cef_base', 'cef_tree', 'dependencies', 'depot_tools', 'cef_patch_sha256',
                    'chromium_patch_sha256', 'previous_deltas', 'chromium_delta_patch',
                    'chromium_delta_patch_sha256', 'cef_delta_patch', 'cef_delta_patch_sha256',
                    'side_api_version', 'webauthn_keychain_access_group'):
            self.assertEqual(self.pins[key], self.r29[key], key)
        self.assertEqual(self.pins['side_api_version'], 19)

    def test_cef_delta_only_maps_select_folder_to_the_existing_directory_mode(self):
        path = PATCHES / 'engine-r30' / self.pins['r30_cef_delta_patch']
        self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), self.pins['r30_cef_delta_patch_sha256'])
        self.assertEqual(re.findall(r'^\+\+\+ b/(\S+)', self.delta, re.M), ['libcef/browser/file_dialog_manager.cc'])
        removed = [line for line in self.delta.splitlines() if line.startswith('-') and not line.startswith('---')]
        self.assertEqual(removed, [])
        code = [line[1:].strip() for line in self.delta.splitlines()
                if line.startswith('+') and not line.startswith('+++') and not line[1:].strip().startswith('//')]
        self.assertEqual(code, ['case ui::SelectFileDialog::Type::SELECT_FOLDER:'])
        # It falls through to the existing-directory case, never to the upload folder mode.
        self.assertIn('+    case ui::SelectFileDialog::Type::SELECT_FOLDER:\n', self.delta)
        self.assertRegex(self.delta, r'\n\+ +// [^\n]*\n     case ui::SelectFileDialog::Type::SELECT_EXISTING_FOLDER:\n')

    def test_no_earlier_cef_delta_touches_the_dialog_manager(self):
        previous = self.pins['previous_deltas']
        for patch_path in (PATCHES / previous['r24']['cef']['patch'], PATCHES / 'engine-r27' / self.pins['cef_delta_patch']):
            self.assertNotIn('libcef/browser/file_dialog_manager.cc', patch_path.read_text(), patch_path.name)

    def test_builder_admits_only_the_r30_file_and_requires_the_delta(self):
        module = load_builder()
        self.assertEqual(module.FLAVOR, self.pins['flavor'])
        self.assertIn(module.FLAVOR, module.x2.PATCHED_FLAVORS)
        self.assertEqual(module.FRAMEWORK_MARKERS, module.r29.FRAMEWORK_MARKERS)
        self.assertEqual(module.WRAPPER_API_VERSION, module.r29.WRAPPER_API_VERSION)
        r24_cef = PATCHES / self.pins['previous_deltas']['r24']['cef']['patch']
        seen = []
        with patch.object(module.r29, 'check_r27', side_effect=lambda pins: seen.append(module.r24.patch_files(r24_cef))):
            module.check_r29(self.pins)
        self.assertIn('libcef/browser/file_dialog_manager.cc', seen[0])
        # The admission is scoped to the check.
        self.assertNotIn('libcef/browser/file_dialog_manager.cc', module.r24.patch_files(r24_cef))
        with patch.object(module.r29, 'check_r27', side_effect=SystemExit('r29 composition missing')):
            with self.assertRaises(SystemExit):
                module.check_r29(self.pins)
        self.assertNotIn('libcef/browser/file_dialog_manager.cc', module.r24.patch_files(r24_cef))


if __name__ == '__main__':
    unittest.main()
