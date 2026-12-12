"""Exercise migration backups with local Git filters and untracked directories."""
import importlib.util
import ast
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    'milestone_migration_test', Path(__file__).with_name('cef-engine-milestone-migrate.py'))
migration = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(migration)


class MigrationBackupTests(unittest.TestCase):
    def test_source_configuration_preserves_other_solutions_and_settings(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / 'chromium').mkdir()
            logs = root / 'logs'
            logs.mkdir()
            path = root / 'chromium/.gclient'
            original = ("# Synthetic configuration\nsolutions = [{'name': 'src', "
                        "'custom_vars': {'checkout_pgo_profiles': False}}, "
                        "{'name': 'other', 'custom_vars': {'fixture': True}}]\n"
                        "target_os = ['mac']\n")
            path.write_text(original)
            with patch.object(migration.x2, 'FORK', root):
                migration.configure_source_checkout(logs)
                after = path.read_text()
                migration.configure_source_checkout(logs)
            self.assertEqual(path.read_text(), after)
            self.assertEqual((logs / 'gclient-before.txt').read_text(), original)
            tree = ast.parse(after)
            solutions = ast.literal_eval(tree.body[0].value)
            self.assertEqual(solutions[0]['custom_vars'],
                             {'checkout_pgo_profiles': False, 'source_tarball': False})
            self.assertEqual(solutions[1]['custom_vars'], {'fixture': True})
            self.assertIn("target_os = ['mac']", after)
            self.assertTrue(after.startswith('# Synthetic configuration\n'))

    def test_backup_uses_the_build_environment_and_preserves_directory_contents(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            base = root / 'chromium'
            source = base / 'src'
            source.mkdir(parents=True)
            logs = root / 'logs'
            logs.mkdir()
            (base / '.gclient_entries').write_text("entries = {'src': 'synthetic'}\n")
            env = dict(os.environ, ORBIT_MIGRATION_FILTER='ready')

            def git(*args, environment=env):
                return subprocess.run(['git', *args], cwd=source, env=environment,
                                      capture_output=True, text=True, check=True)

            git('init', '-q')
            git('config', 'user.name', 'Synthetic Test')
            git('config', 'user.email', 'synthetic@example.invalid')
            git('config', 'filter.fixture.clean', 'test "$ORBIT_MIGRATION_FILTER" = ready && cat')
            git('config', 'filter.fixture.required', 'true')
            (source / '.gitattributes').write_text('payload filter=fixture\n')
            (source / 'payload').write_text('before\n')
            git('add', '.')
            git('commit', '-qm', 'Create synthetic filter fixture')
            (source / 'payload').write_text('after\n')
            fixture = source / 'untracked' / 'nested'
            fixture.mkdir(parents=True)
            (fixture / 'fixture.bin').write_bytes(b'\x00synthetic\xff')
            outside = root / 'outside'
            outside.write_text('preserve\n')
            (source / 'outside-link').symlink_to(outside)
            with patch.object(migration.x2, 'FORK', root):
                ledger = migration.backup(logs, env)
            self.assertIn('+after', (logs / 'src.diff').read_text())
            self.assertEqual(json.loads((logs / 'ledger.json').read_text()), ledger)
            with tarfile.open(logs / 'src-untracked.tar') as archive:
                self.assertEqual(archive.extractfile('untracked/nested/fixture.bin').read(),
                                 b'\x00synthetic\xff')
                self.assertTrue(archive.getmember('outside-link').issym())
            self.assertTrue(fixture.exists())
            migration.clear_untracked(source, ledger[0]['untracked'])
            self.assertFalse((source / 'untracked').exists())
            self.assertFalse((source / 'outside-link').is_symlink())
            self.assertEqual(outside.read_text(), 'preserve\n')
            self.assertEqual((source / 'payload').read_text(), 'after\n')


if __name__ == '__main__':
    unittest.main()
