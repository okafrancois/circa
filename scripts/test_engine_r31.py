"""Offline checks of the r31 pins: the complete r30 composition on a newer 158 release; no source tree or build is touched."""
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
PATCHES = ROOT / 'native/OrbitChromium/cef-patches'


def load_builder():
    spec = importlib.util.spec_from_file_location('r31_test', ROOT / 'scripts/cef-engine-r31-build.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class EngineR31Tests(unittest.TestCase):
    def setUp(self):
        self.pins = json.loads((PATCHES / 'engine-r31/source.json').read_text())
        self.r30 = json.loads((PATCHES / 'engine-r30/source.json').read_text())

    def test_complete_r30_union_and_native_contract_are_preserved(self):
        for key in ('cef_branch', 'cef_base', 'cef_tree', 'cef_patch_sha256', 'chromium_patch_sha256',
                    'previous_deltas', 'chromium_delta_patch', 'chromium_delta_patch_sha256',
                    'cef_delta_patch', 'cef_delta_patch_sha256', 'r30_cef_delta_patch',
                    'r30_cef_delta_patch_sha256', 'depot_tools', 'side_api_version',
                    'webauthn_keychain_access_group'):
            self.assertEqual(self.pins[key], self.r30[key], key)
        self.assertEqual(self.pins['side_api_version'], 19)
        self.assertEqual(self.pins['flavor'], 'orbit-engine-extensions-r31')
        self.assertEqual(self.pins['previous_flavor'], self.r30['flavor'])
        self.assertEqual(self.pins['union_from'], 'engine-r30')
        delta = PATCHES / 'engine-r30' / self.pins['r30_cef_delta_patch']
        self.assertEqual(hashlib.sha256(delta.read_bytes()).hexdigest(), self.pins['r30_cef_delta_patch_sha256'])
        for name in ('chromium', 'cef'):
            path = PATCHES / 'engine-r27' / self.pins[name + '_delta_patch']
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), self.pins[name + '_delta_patch_sha256'])

    def test_rolls_forward_on_the_same_branch(self):
        self.assertEqual(self.pins['previous_chromium_tag'], self.r30['chromium_tag'])
        self.assertEqual(self.pins['previous_chromium_commit'], self.r30['chromium_commit'])
        self.assertEqual(self.pins['chromium_tag'], '158.0.8127.135')
        self.assertNotEqual(self.pins['chromium_commit'], self.r30['chromium_commit'])
        old = [int(part) for part in self.r30['chromium_tag'].split('.')]
        new = [int(part) for part in self.pins['chromium_tag'].split('.')]
        self.assertEqual(new[:3], old[:3])
        self.assertGreater(new[3], old[3])
        self.assertEqual(set(self.pins['dependencies']), set(self.r30['dependencies']))
        changed = {name for name in self.pins['dependencies']
                   if self.pins['dependencies'][name] != self.r30['dependencies'][name]}
        self.assertEqual(changed, {'third_party/angle', 'third_party/dawn', 'third_party/devtools-frontend/src',
                                   'third_party/libvpx/source/libvpx', 'third_party/pdfium',
                                   'third_party/skia', 'v8'})

    def test_builder_requires_the_r30_delta_on_the_rolled_tree(self):
        module = load_builder()
        self.assertEqual(module.FLAVOR, self.pins['flavor'])
        self.assertIn(module.FLAVOR, module.x2.PATCHED_FLAVORS)
        self.assertEqual(module.FRAMEWORK_MARKERS, module.r30.FRAMEWORK_MARKERS)
        self.assertEqual(module.WRAPPER_API_VERSION, module.r30.WRAPPER_API_VERSION)
        with patch.object(module.r30, 'check_r29') as earlier, \
                patch.object(module.r30, 'delta_state', return_value='not-applied'):
            with self.assertRaises(SystemExit):
                module.check_r30(self.pins)
            earlier.assert_called_once_with(self.pins)
        with patch.object(module.r30, 'check_r29', side_effect=SystemExit('r29 composition missing')), \
                patch.object(module.r30, 'delta_state', return_value='applied'):
            with self.assertRaises(SystemExit):
                module.check_r30(self.pins)
        with patch.object(module.r30, 'check_r29'), patch.object(module.r30, 'delta_state', return_value='applied') as state:
            module.check_r30(self.pins)
            state.assert_called_once_with(self.pins, False)


if __name__ == '__main__':
    unittest.main()
