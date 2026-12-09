"""Real headless process groups: natural helper drain is bounded and leaks still require cleanup."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('owned_drain_lab', ROOT / 'scripts/orbit-chromium-lab.py')
lab = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lab)


class OwnedHelperDrainTests(unittest.TestCase):
    def run_group(self, helper_seconds, grace):
        with tempfile.TemporaryDirectory(prefix='owned-helper-drain-') as temporary:
            bundle = Path(temporary) / 'Synthetic.app'
            helper = bundle / 'Contents/MacOS/Helper'
            helper.parent.mkdir(parents=True)
            source = b"#include <unistd.h>\n#include <stdlib.h>\nint main(int c, char **v) { sleep(atoi(v[1])); return 0; }\n"
            subprocess.run(['/usr/bin/clang', '-x', 'c', '-', '-o', str(helper)], input=source,
                           check=True, capture_output=True)
            with patch.object(lab, 'APP', bundle):
                owner = lab.OwnedProcessRun()
                owner.child_exit_grace = grace
                with owner:
                    process = owner.launch(['/bin/sh', '-c', 'trap "" HUP; "$1" "$2" & /bin/sleep 0.1; exit 0',
                                            'owned-parent', str(helper), str(helper_seconds)],
                                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                           stderr=subprocess.DEVNULL)
                    process.wait(timeout=2)
                    self.assertTrue(owner.members(process, Path('/bin/sh').resolve()))
                self.assertEqual(process.returncode, 0)
                self.assertEqual(owner.remaining, [])
                self.assertEqual(owner.cleanup_errors, [])
                return owner.forced_signals

    def test_disconnect_handler_can_exit_naturally_inside_the_extended_grace(self):
        self.assertNotEqual(self.run_group(2, 1), [])
        self.assertEqual(self.run_group(2, 3), [])

    def test_a_helper_that_outlives_the_grace_still_requires_forced_cleanup(self):
        self.assertTrue(self.run_group(10, 3))


if __name__ == '__main__':
    unittest.main()
