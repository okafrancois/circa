"""Check crash ownership admission and keep unrelated report data out of evidence."""
from datetime import datetime
import json
from pathlib import Path
import tempfile
import unittest

from owned_crash_reports import collect


class OwnedCrashReportsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.evidence = self.root / 'evidence'
        self.diagnostics = self.root / 'diagnostics'
        self.evidence.mkdir()
        self.diagnostics.mkdir()
        launch = '2026-12-12 06:48:44.0450 +0000'
        host = {'pid': 42, 'path': '/synthetic/Orbit.app/Contents/MacOS/Orbit',
                'startSec': int(datetime.strptime(launch, '%Y-%m-%d %H:%M:%S.%f %z').timestamp())}
        (self.evidence / 'ownership.json').write_text(json.dumps({
            'hostExit': -5, 'observations': [{'event': 'launched', 'identity': host}]}))
        self.report = {'pid': 42, 'procPath': host['path'], 'procLaunch': launch,
                       'exception': {'type': 'EXC_BREAKPOINT', 'signal': 'SIGTRAP'},
                       'usedImages': [{'name': 'Orbit', 'path': '/do-not-retain'}],
                       'threads': [{'triggered': True, 'frames': [{'imageIndex': 0, 'imageOffset': 10,
                                   'symbol': 'SyntheticFailure', 'symbolLocation': 2}],
                                   'registers': 'do-not-retain'}], 'environment': 'do-not-retain'}

    def write_report(self):
        (self.diagnostics / 'synthetic.ips').write_text('{}\n' + json.dumps(self.report))

    def test_exact_owned_crash_retains_only_exception_and_frames(self):
        self.write_report()
        self.assertEqual(len(collect(self.evidence, self.diagnostics)), 1)
        result = (self.evidence / 'owned-crash.json').read_text()
        self.assertNotIn('do-not-retain', result)
        self.assertIn('SyntheticFailure', result)
        self.assertIn('SIGTRAP', result)

    def test_other_pid_path_or_process_lifetime_is_rejected(self):
        for key, wrong in [('pid', 99), ('procPath', '/other/Orbit'),
                           ('procLaunch', '2026-12-12 06:47:44.0450 +0000')]:
            original = self.report[key]
            with self.subTest(key=key):
                self.report[key] = wrong
                self.write_report()
                self.assertEqual(collect(self.evidence, self.diagnostics), [])
                self.assertFalse((self.evidence / 'owned-crash.json').exists())
            self.report[key] = original

    def test_normal_exit_does_not_read_matching_report(self):
        self.write_report()
        path = self.evidence / 'ownership.json'
        owner = json.loads(path.read_text())
        owner['hostExit'] = 0
        path.write_text(json.dumps(owner))
        self.assertEqual(collect(self.evidence, self.diagnostics), [])


if __name__ == '__main__':
    unittest.main()
