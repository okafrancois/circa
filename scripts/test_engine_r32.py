"""Offline checks of the r32 pins: the complete r31 composition on a newer 158 release; no source tree or build is touched."""
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
PATCHES = ROOT / 'native/OrbitChromium/cef-patches'


def load_builder():
    spec = importlib.util.spec_from_file_location('r32_test', ROOT / 'scripts/cef-engine-r32-build.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class EngineR32Tests(unittest.TestCase):
    def setUp(self):
        self.pins = json.loads((PATCHES / 'engine-r32/source.json').read_text())
        self.r31 = json.loads((PATCHES / 'engine-r31/source.json').read_text())

    def test_complete_r31_union_and_native_contract_are_preserved(self):
        for key in ('cef_branch', 'cef_base', 'cef_tree', 'cef_patch_sha256',
                    'previous_deltas', 'chromium_delta_patch', 'chromium_delta_patch_sha256',
                    'cef_delta_patch', 'cef_delta_patch_sha256', 'r30_cef_delta_patch',
                    'r30_cef_delta_patch_sha256', 'depot_tools', 'side_api_version',
                    'webauthn_keychain_access_group'):
            self.assertEqual(self.pins[key], self.r31[key], key)
        self.assertEqual(self.pins['side_api_version'], 19)
        self.assertEqual(self.pins['flavor'], 'orbit-engine-extensions-r32')
        self.assertEqual(self.pins['previous_flavor'], self.r31['flavor'])
        self.assertEqual(self.pins['union_from'], 'engine-r31')
        delta = PATCHES / 'engine-r30' / self.pins['r30_cef_delta_patch']
        self.assertEqual(hashlib.sha256(delta.read_bytes()).hexdigest(), self.pins['r30_cef_delta_patch_sha256'])
        for name in ('chromium', 'cef'):
            path = PATCHES / 'engine-r27' / self.pins[name + '_delta_patch']
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), self.pins[name + '_delta_patch_sha256'])

    def test_rolls_forward_on_the_same_branch(self):
        self.assertEqual(self.pins['previous_chromium_tag'], self.r31['chromium_tag'])
        self.assertEqual(self.pins['previous_chromium_commit'], self.r31['chromium_commit'])
        self.assertEqual(self.pins['chromium_tag'], '158.0.8127.136')
        self.assertNotEqual(self.pins['chromium_commit'], self.r31['chromium_commit'])
        old = [int(part) for part in self.r31['chromium_tag'].split('.')]
        new = [int(part) for part in self.pins['chromium_tag'].split('.')]
        self.assertEqual(new[:3], old[:3])
        self.assertGreater(new[3], old[3])
        self.assertEqual(set(self.pins['dependencies']), set(self.r31['dependencies']))
        changed = {name for name in self.pins['dependencies']
                   if self.pins['dependencies'][name] != self.r31['dependencies'][name]}
        self.assertEqual(changed, {'third_party/dawn', 'v8'})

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
        with patch.object(module.r30, 'check_r29'), patch.object(module.r30, 'delta_state', return_value='applied'), \
                patch.object(module.r24, 'patch_state', return_value='not-applied'):
            with self.assertRaises(SystemExit):
                module.check_r30(self.pins)
        with patch.object(module.r30, 'check_r29'), patch.object(module.r30, 'delta_state', return_value='applied') as state, \
                patch.object(module.r24, 'patch_state', return_value='applied') as compatibility:
            module.check_r30(self.pins)
            state.assert_called_once_with(self.pins, False)
            compatibility.assert_called_once_with(PATCHES / self.pins['cef_dialog_compatibility_patch'],
                self.pins['cef_dialog_compatibility_patch_sha256'], module.x2.SRC, False, 'CEF dialog compatibility')

    def test_ported_union_preserves_every_original_added_and_removed_line(self):
        def changes(path):
            return [line for line in path.read_text().splitlines()
                    if line[:1] in ('+', '-') and not line.startswith(('+++', '---'))]
        union = PATCHES / self.pins['chromium_union_patch']
        self.assertEqual(changes(union), changes(PATCHES / 'engine-r21/chromium.patch'))
        self.assertEqual(hashlib.sha256(union.read_bytes()).hexdigest(), self.pins['chromium_patch_sha256'])
        compatibility = PATCHES / self.pins['cef_dialog_compatibility_patch']
        self.assertEqual(hashlib.sha256(compatibility.read_bytes()).hexdigest(),
                         self.pins['cef_dialog_compatibility_patch_sha256'])

    def test_unknown_or_large_graph_keeps_the_full_build_disk_guard(self):
        for output in ('[0/1 0.1s] Regenerating ninja files\n', 'ninja: Entering directory `out`\n',
                       '[401/401 0.1s] LINK framework\n'):
            module = load_builder().r22
            with self.subTest(output=output), patch.object(module.x2, 'guard', return_value=80) as full, \
                    patch.object(module, 'delta_guard', return_value=42) as small:
                _, free = module.start_guard(output)
                self.assertEqual(free, 80)
                full.assert_called_once_with()
                small.assert_not_called()

    def test_known_small_graph_can_use_the_incremental_disk_guard(self):
        for output in ('[400/400 0.1s] LINK framework\n', 'ninja: no work to do.\n'):
            module = load_builder().r22
            with self.subTest(output=output), patch.object(module.x2, 'guard') as full, \
                    patch.object(module, 'delta_guard', return_value=42) as small:
                _, free = module.start_guard(output)
                self.assertEqual(free, 42)
                small.assert_called_once_with()
                full.assert_not_called()


if __name__ == '__main__':
    unittest.main()
