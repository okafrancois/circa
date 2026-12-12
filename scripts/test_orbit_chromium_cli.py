"""CLI admission tests; the product runner is replaced, so no process or GUI starts."""
from contextlib import redirect_stderr
import importlib.util
import io
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('chromium_cli', ROOT / 'scripts/orbit-chromium-app.py')
app = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(app)


class ChromiumCLIPrivateProbeTests(unittest.TestCase):
    def test_published_and_new_product_engines_reach_the_confined_private_probe(self):
        for flavor in ('orbit-engine-extensions', 'orbit-engine-extensions-r16',
                       'orbit-engine-extensions-r32', 'orbit-engine-extensions-r33'):
            with self.subTest(flavor=flavor), patch.object(sys, 'argv', [
                    'orbit-chromium-app.py', 'smoke', '--flavor', flavor, '--private-domain-only']), \
                    patch.object(app, 'smoke', side_effect=lambda args: args) as runner:
                args = app.main()
                runner.assert_called_once()
                self.assertEqual(args.flavor, flavor)
                self.assertTrue(args.private_domain_only and args.fresh_only and args.no_extension)

    def test_engines_without_private_support_and_conflicting_probe_are_rejected(self):
        for extra in (['--flavor', 'stock'], ['--flavor', 'orbit-engine-extensions-r1'],
                      ['--flavor', 'orbit-engine-extensions-r33', '--extension-only']):
            with self.subTest(extra=extra), patch.object(sys, 'argv', [
                    'orbit-chromium-app.py', 'smoke', '--private-domain-only', *extra]), \
                    patch.object(app, 'smoke') as runner, redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as failure:
                    app.main()
                self.assertEqual(failure.exception.code, 2)
                runner.assert_not_called()


if __name__ == '__main__':
    unittest.main()
