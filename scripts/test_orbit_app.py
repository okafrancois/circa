"""Offline packaging defaults; no signing, installation or application launch."""
import importlib.util
from pathlib import Path
import sys
import plistlib
import tempfile
import json
import shutil
import subprocess
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
from orbit_bundle_policy import BRAND_FONT_FILES, HELPERS, SETUP_RESOURCES, set_helper_bundle_identifiers, validate_bundle_contents
spec = importlib.util.spec_from_file_location('orbit_app', Path(__file__).with_name('orbit-app.py'))
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)


class ResourceAssemblyTests(unittest.TestCase):
    def test_agent_skills_are_bounded_regular_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            folder = bundle / 'Contents/Resources/AgentSkills/circa-qa'
            folder.mkdir(parents=True)
            skill = folder / 'SKILL.md'
            skill.write_text('Instructions')
            validate_bundle_contents(bundle)
            extra = folder / 'other.txt'
            extra.touch()
            with self.assertRaises(RuntimeError):
                validate_bundle_contents(bundle)
            extra.unlink()
            skill.unlink()
            skill.symlink_to(Path(temporary) / 'missing')
            with self.assertRaises(RuntimeError):
                validate_bundle_contents(bundle)

    def test_scripting_dictionary_is_an_exact_regular_resource(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            resources = bundle / 'Contents/Resources'
            resources.mkdir(parents=True)
            dictionary = resources / 'Circa.sdef'
            dictionary.write_text('<dictionary/>')
            validate_bundle_contents(bundle)
            unexpected = resources / 'Unexpected.sdef'
            unexpected.write_text('<dictionary/>')
            with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                validate_bundle_contents(bundle)
            unexpected.unlink()
            dictionary.unlink()
            dictionary.mkdir()
            with self.assertRaisesRegex(RuntimeError, 'Invalid scripting dictionary resource'):
                validate_bundle_contents(bundle)
            dictionary.rmdir()
            target = Path(temporary) / 'dictionary.sdef'
            target.write_text('<dictionary/>')
            dictionary.symlink_to(target)
            with self.assertRaisesRegex(RuntimeError, 'Invalid scripting dictionary resource'):
                validate_bundle_contents(bundle)

    def test_bundled_cli_is_an_exact_regular_executable(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            macos = bundle / 'Contents/MacOS'
            macos.mkdir(parents=True)
            (macos / 'Orbit').write_bytes(b'\xcf\xfa\xed\xfe')
            cli = macos / 'circa'
            cli.write_bytes(b'\xcf\xfa\xed\xfe')
            validate_bundle_contents(bundle)
            other = macos / 'circa-helper'
            other.write_bytes(b'\xcf\xfa\xed\xfe')
            with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                validate_bundle_contents(bundle)
            other.unlink()
            cli.unlink()
            cli.symlink_to(macos / 'Orbit')
            with self.assertRaisesRegex(RuntimeError, 'Invalid command-line client'):
                validate_bundle_contents(bundle)
            cli.unlink()
            cli.mkdir()
            with self.assertRaisesRegex(RuntimeError, 'Invalid command-line client'):
                validate_bundle_contents(bundle)

    def test_dock_tile_plug_in_matches_its_declaration_and_follows_the_bundle_identifier(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            info = bundle / 'Contents/Info.plist'
            info.parent.mkdir(parents=True)
            plug_in = bundle / 'Contents/PlugIns/OrbitDockTile.docktileplugin/Contents'
            (plug_in / 'MacOS').mkdir(parents=True)
            (plug_in / 'MacOS/OrbitDockTile').write_bytes(b'\xcf\xfa\xed\xfe')
            (plug_in / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'unpackaged'}))
            info.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'io.github.okatech.orbit'}))
            with self.assertRaisesRegex(RuntimeError, 'NSDockTilePlugIn declaration'):
                validate_bundle_contents(bundle)
            info.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'io.github.okatech.orbit',
                                             'NSDockTilePlugIn': 'OrbitDockTile.docktileplugin'}))
            validate_bundle_contents(bundle)
            extra = plug_in / 'Resources'
            extra.mkdir()
            with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                validate_bundle_contents(bundle)
            extra.rmdir()
            other = bundle / 'Contents/PlugIns/Other.docktileplugin'
            other.mkdir()
            with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                validate_bundle_contents(bundle)
            other.rmdir()
            (plug_in / 'MacOS/OrbitDockTile').unlink()
            with self.assertRaisesRegex(RuntimeError, 'no executable'):
                validate_bundle_contents(bundle)
            (plug_in / 'MacOS/OrbitDockTile').symlink_to('/usr/bin/true')
            with self.assertRaisesRegex(RuntimeError, 'Invalid Dock tile plug-in type'):
                validate_bundle_contents(bundle)
            # The plug-in identifier follows the containing app's, synthetic namespace included.
            (bundle / 'Contents/Frameworks').mkdir()
            with patch('orbit_bundle_policy.HELPERS', []):
                set_helper_bundle_identifiers(bundle)
                self.assertEqual(plistlib.loads((plug_in / 'Info.plist').read_bytes())['CFBundleIdentifier'],
                                 'io.github.okatech.orbit.docktile')
                info.write_bytes(plistlib.dumps({'CFBundleIdentifier': 'io.github.okatech.orbit.test.orbit.dock',
                                                 'OrbitSyntheticBundle': True}))
                set_helper_bundle_identifiers(bundle)
                self.assertEqual(plistlib.loads((plug_in / 'Info.plist').read_bytes())['CFBundleIdentifier'],
                                 'io.github.okatech.orbit.test.orbit-synthetic.dock.docktile')

    def test_product_declares_the_packaged_dock_tile_plug_in(self):
        root = Path(__file__).resolve().parents[1] / 'native/OrbitChromium'
        info = (root / 'App/Info.plist.in').read_text()
        self.assertIn('<key>NSDockTilePlugIn</key><string>OrbitDockTile.docktileplugin</string>', info)
        self.assertNotIn('NSDockTilePlugIn', (root / 'Smoke/Info.plist.in').read_text())
        plug_in = plistlib.loads((root / 'DockTile/Info.plist.in').read_bytes())
        self.assertEqual((plug_in['CFBundleExecutable'], plug_in['CFBundlePackageType'], plug_in['NSPrincipalClass']),
                         ('OrbitDockTile', 'BNDL', 'OrbitDockTilePlugIn'))

    def test_font_allowlist_matches_the_shipped_resources(self):
        directory = Path(__file__).resolve().parents[1] / 'native/Sources/BrowserShell/Resources/BrandFonts'
        self.assertEqual(BRAND_FONT_FILES, frozenset(path.name for path in directory.iterdir() if path.is_file()))

    def test_incremental_assembly_removes_deleted_fonts_icons_and_locales(self):
        script = Path(__file__).resolve().parents[1] / 'native/OrbitChromium/PackageLocalization.cmake'
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / 'source'
            english = source / 'en.lproj'
            english.mkdir(parents=True)
            (english / 'Localizable.strings').write_text('"test" = "Test";')
            fonts = source / 'BrandFonts'
            fonts.mkdir()
            removed = fonts / 'removed.ttf'
            removed.write_bytes(b'synthetic removed font')
            bundle = root / 'Shell.bundle'
            def assemble():
                subprocess.run(['cmake', '-DSOURCE=' + str(source), '-DDESTINATION=' + str(bundle),
                                '-P', str(script)], check=True, capture_output=True)
            assemble()
            resources = bundle / 'Contents/Resources'
            (resources / 'Icons').mkdir()
            (resources / 'Icons/removed.pdf').write_bytes(b'synthetic removed icon')
            (resources / 'removed.lproj').mkdir()
            (resources / 'removed.lproj/Localizable.strings').write_text('stale')
            removed.unlink()
            (fonts / 'current.ttf').write_bytes(b'synthetic current font')
            assemble()
            def inventory(directory):
                return {path.relative_to(directory): path.read_bytes() for path in directory.rglob('*') if path.is_file()}
            self.assertEqual(inventory(resources), inventory(source))


class SyntheticDefaultTests(unittest.TestCase):
    def test_packaged_document_types_are_alternate_viewers(self):
        info = app.bundle_info('0.1.0')
        for uti in ('com.adobe.pdf', 'public.html', 'public.xhtml'):
            claim = next(item for item in info['CFBundleDocumentTypes'] if uti in item['LSItemContentTypes'])
            self.assertEqual(claim['CFBundleTypeRole'], 'Viewer')
            self.assertEqual(claim['LSHandlerRank'], 'Alternate')

    def test_download_quarantine_is_enabled_in_templates_and_packaged_metadata(self):
        root = Path(__file__).resolve().parents[1]
        for variant in ('', 'App', 'Smoke'):
            with self.subTest(template=variant):
                info = plistlib.loads((root / 'native/OrbitChromium' / variant / 'Info.plist.in').read_bytes())
                self.assertIs(info.get('LSFileQuarantineEnabled'), True)
        for bundle_id in (app.BUNDLE_ID, app.LIVE_BUNDLE_ID, 'lab.orbit.orbit.synthetic'):
            with self.subTest(bundle_id=bundle_id):
                self.assertIs(app.bundle_info('0.1.0', bundle_id).get('LSFileQuarantineEnabled'), True)

    def test_alert_service_keeps_its_identity_and_presents_the_browser_name_and_icon(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            resources = bundle / 'Contents/Resources'
            resources.mkdir(parents=True)
            (resources / 'Orbit.icns').write_bytes(b'synthetic icon')
            (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': 'lab.orbit.orbit.notifications', 'CFBundleName': 'Circa',
                'CFBundleDisplayName': 'Orbit', 'OrbitSyntheticBundle': True}))
            for name in HELPERS:
                contents = bundle / 'Contents/Frameworks' / name / 'Contents'
                contents.mkdir(parents=True)
                (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleName': name[:-4]}))
            set_helper_bundle_identifiers(bundle)
            alert = bundle / 'Contents/Frameworks/Orbit Helper (Alerts).app/Contents'
            info = plistlib.loads((alert / 'Info.plist').read_bytes())
            self.assertEqual(info['CFBundleIdentifier'], 'lab.orbit.orbit.notifications.helper.alerts')
            self.assertEqual(info['CFBundleDisplayName'], 'Circa')
            self.assertEqual(info['NSUserNotificationAlertStyle'], 'alert')
            self.assertEqual((alert / 'Resources' / info['CFBundleIconFile']).read_bytes(), b'synthetic icon')
            validate_bundle_contents(bundle)
            (alert / 'Resources/Unexpected.icns').write_bytes(b'unknown')
            with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                validate_bundle_contents(bundle)

    def test_plural_resources_keep_an_exact_file_boundary_in_both_bundle_layouts(self):
        for nested in (True, False):
            with self.subTest(nested=nested), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / 'Orbit.app'
                resources = bundle / 'Contents/Resources/OrbitLabNative_BrowserShell.bundle'
                if nested:
                    resources /= 'Contents/Resources'
                locale = resources / 'en.lproj'
                locale.mkdir(parents=True)
                plural = locale / 'Localizable.stringsdict'
                plural.write_text('<plist version="1.0"><dict/></plist>')
                validate_bundle_contents(bundle)
                unknown = plural.with_name('Unrelated.stringsdict')
                plural.rename(unknown)
                with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                    validate_bundle_contents(bundle)
                unknown.rename(plural)
                plural.unlink()
                plural.mkdir()
                with self.assertRaisesRegex(RuntimeError, 'Invalid shared localization resource type'):
                    validate_bundle_contents(bundle)
                plural.rmdir()
                target = locale / 'Localizable.strings'
                target.write_text('"Test" = "Test";')
                plural.symlink_to(target.name)
                with self.assertRaisesRegex(RuntimeError, 'Invalid shared localization resource type'):
                    validate_bundle_contents(bundle)

    def test_welcome_artwork_is_complete_in_new_packages_and_optional_as_a_pair_in_older_fixtures(self):
        source = Path(__file__).resolve().parents[1] / 'native/Sources/BrowserShell'
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            resources = bundle / 'Contents/Resources/OrbitLabNative_BrowserShell.bundle'
            shutil.copytree(source / 'Icons', resources / 'Icons')
            shutil.copytree(source / 'Resources/Orbit', resources / 'Orbit')
            validate_bundle_contents(bundle)
            (resources / 'Orbit/welcome-dark.pdf').unlink()
            with self.assertRaisesRegex(RuntimeError, 'required Orbit resource'):
                validate_bundle_contents(bundle, own_icon_catalog=True)
            (resources / 'Orbit/interface-mark.pdf').unlink()
            with self.assertRaisesRegex(RuntimeError, 'required Orbit resource'):
                validate_bundle_contents(bundle)
            validate_bundle_contents(bundle, own_icon_catalog=True)

    def test_only_older_fixtures_can_omit_the_entire_setup_artwork_set(self):
        source = Path(__file__).resolve().parents[1] / 'native/Sources/BrowserShell'
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / 'Orbit.app'
            resources = bundle / 'Contents/Resources/OrbitLabNative_BrowserShell.bundle/Contents/Resources'
            shutil.copytree(source / 'Icons', resources / 'Icons')
            artwork = resources / 'Orbit'
            shutil.copytree(source / 'Resources/Orbit', artwork)
            self.assertEqual(SETUP_RESOURCES, {file.name for file in artwork.glob('setup-*')})
            (artwork / 'setup-calendar.png').unlink()
            for fixture in (False, True):
                with self.assertRaisesRegex(RuntimeError, 'required Orbit resource.*setup-calendar'):
                    validate_bundle_contents(bundle, own_icon_catalog=fixture)
            for name in SETUP_RESOURCES:
                (artwork / name).unlink(missing_ok=True)
            validate_bundle_contents(bundle, own_icon_catalog=True)
            with self.assertRaisesRegex(RuntimeError, 'required Orbit resource.*setup-'):
                validate_bundle_contents(bundle)
            (artwork / 'welcome-dark.pdf').unlink()
            with self.assertRaisesRegex(RuntimeError, 'required Orbit resource.*welcome-dark'):
                validate_bundle_contents(bundle, own_icon_catalog=True)

    def test_interface_icons_are_complete_and_bounded_in_both_resource_layouts(self):
        source = Path(__file__).resolve().parents[1] / 'native/Sources/BrowserShell/Icons'
        for nested in (True, False):
            with self.subTest(nested=nested), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / 'Orbit.app'
                resources = bundle / 'Contents/Resources/OrbitLabNative_BrowserShell.bundle'
                if nested:
                    resources /= 'Contents/Resources'
                icons = resources / 'Icons'
                shutil.copytree(source, icons)
                validate_bundle_contents(bundle)
                unknown = icons / 'template/16/unlisted.pdf'
                unknown.write_bytes(b'unknown')
                with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                    validate_bundle_contents(bundle)
                unknown.unlink()
                required = icons / 'template/20/gearshape.pdf'
                saved = required.read_bytes()
                required.unlink()
                with self.assertRaisesRegex(RuntimeError, 'Missing or invalid required interface icon'):
                    validate_bundle_contents(bundle)
                required.symlink_to('../16/gearshape.pdf')
                with self.assertRaisesRegex(RuntimeError, 'Invalid interface icon resource type'):
                    validate_bundle_contents(bundle)
                required.unlink()
                required.write_bytes(saved)
                validate_bundle_contents(bundle)
                # An older release repackaged as a synthetic bundle predates newer icons: it is checked
                # against the catalog it shipped; product checks keep using the source catalog.
                catalog_path = icons / 'catalog.json'
                catalog = json.loads(catalog_path.read_text())
                newest = catalog['color'].pop()
                catalog_path.write_text(json.dumps(catalog))
                (icons / 'color/24' / (newest + '.svg')).unlink()
                validate_bundle_contents(bundle, own_icon_catalog=True)
                with self.assertRaisesRegex(RuntimeError, 'Missing or invalid required interface icon'):
                    validate_bundle_contents(bundle)
                catalog_path.unlink()
                with self.assertRaisesRegex(RuntimeError, 'catalog missing'):
                    validate_bundle_contents(bundle, own_icon_catalog=True)

    def test_app_icon_choices_are_complete_bounded_and_not_symlinks(self):
        source = Path(__file__).resolve().parents[1] / 'native/Sources/BrowserShell/AppIcons'
        for nested in (True, False):
            with self.subTest(nested=nested), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / 'Orbit.app'
                resources = bundle / 'Contents/Resources/OrbitLabNative_BrowserShell.bundle'
                if nested:
                    resources /= 'Contents/Resources'
                icons = resources / 'AppIcons'
                shutil.copytree(source, icons)
                validate_bundle_contents(bundle)
                unknown = icons / 'unlisted.png'
                unknown.write_bytes(b'unknown')
                with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle content'):
                    validate_bundle_contents(bundle)
                unknown.unlink()
                required = icons / 'stage.icns'
                saved = required.read_bytes()
                required.unlink()
                with self.assertRaisesRegex(RuntimeError, 'Missing or invalid required app icon'):
                    validate_bundle_contents(bundle)
                required.symlink_to('paper.icns')
                with self.assertRaisesRegex(RuntimeError, 'Invalid app icon resource type'):
                    validate_bundle_contents(bundle)
                required.unlink()
                required.write_bytes(saved)
                validate_bundle_contents(bundle)

    def test_default_synthetic_identifier_passes_assembly_admission(self):
        class Admitted(Exception):
            pass

        # Stop exactly after identifier admission, before creating a root or copying a bundle.
        with tempfile.TemporaryDirectory() as temporary, \
             patch.object(sys, 'argv', ['orbit-app.py', 'build', '--synthetic', '--output',
                                       str(Path(temporary) / 'Orbit.app')]), \
             patch.object(app, 'prepare_synthetic_root', side_effect=Admitted):
            with self.assertRaises(Admitted):
                app.main()


if __name__ == '__main__':
    unittest.main()
