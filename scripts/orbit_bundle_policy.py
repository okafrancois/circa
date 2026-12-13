"""Strict product bundle layout checks, shared by unsigned CMake staging and signing."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil

FRAMEWORK = 'Chromium Embedded Framework.framework'
HELPERS = ['Orbit Helper' + suffix + '.app' for suffix in ('', ' (GPU)', ' (Renderer)', ' (Plugin)', ' (Alerts)')]
# Dock tile plug-in (NSDockTilePlugIn): draws the chosen app icon while the app is not running.
DOCK_TILE_PLUGIN = 'OrbitDockTile.docktileplugin'
DOCK_TILE_EXECUTABLE = 'OrbitDockTile'
# The `circa` command-line client, next to the app executable (relative to Contents/).
CLI_EXECUTABLE_NAME = 'circa'
CLI_EXECUTABLE_PATH = 'MacOS/' + CLI_EXECUTABLE_NAME
DOCK_TILE_PATHS = frozenset({'', 'Contents', 'Contents/Info.plist', 'Contents/MacOS',
                             'Contents/MacOS/' + DOCK_TILE_EXECUTABLE,
                             'Contents/_CodeSignature', 'Contents/_CodeSignature/CodeResources'})
WELCOME_RESOURCES = frozenset({'welcome-dark.pdf', 'interface-mark.pdf'})
SETUP_RESOURCES = frozenset({
    'setup-day.webp', 'setup-dusk.webp', 'setup-night.webp',
    'setup-youtube.png', 'setup-google.png', 'setup-gmail.png', 'setup-slack.png',
    'setup-github.png', 'setup-figma.png', 'setup-calendar.png', 'setup-spotify.png',
})
ORBIT_RESOURCE_FILES = WELCOME_RESOURCES | SETUP_RESOURCES | frozenset({
    'README.md', 'sign-color.pdf', 'sign-color.svg',
    'vector-provenance.json', 'wordmark.pdf', 'wordmark.svg',
    'planet-work.png', 'planet-home.png', 'planet-read.png', 'planet-side.png', 'planet-sky.png', 'planet-night.png', 'empty-space.png',
    'onboarding-trajectory.png',
    'onboarding-sync-label-first.png', 'onboarding-sync-label-second.png', 'onboarding-sync-star-0.png', 'onboarding-sync-star-1.png', 'onboarding-trajectory-star-0.png', 'onboarding-trajectory-star-1.png', 'onboarding-trajectory-star-2.png', 'onboarding-default-star-0.png', 'onboarding-default-star-1.png', 'onboarding-default.png', 'onboarding-planet-0.png', 'onboarding-planet-1.png', 'onboarding-planet-2.png', 'onboarding-planet-3.png', 'onboarding-moon-body.png', 'onboarding-moon-frame.png', 'onboarding-moon-front.png', 'paper-grain.png',
    'settings-nav-general.png', 'settings-nav-profiles.png', 'settings-nav-spaces.png', 'settings-nav-shortcuts.png', 'settings-nav-links.png', 'settings-nav-ai.png', 'settings-nav-privacy.png', 'settings-nav-advanced.png', 'settings-nav-appearance.png', 'settings-nav-about.png', 'onboarding-sync-first.png', 'onboarding-sync-second.png', 'onboarding-sync-link.png', 'onboarding-horizon-moon.png', 'onboarding-horizon-flag.png', 'onboarding-horizon-satellite.png', 'onboarding-horizon-star-0.png', 'onboarding-horizon-star-1.png', 'onboarding-horizon-star-2.png', 'onboarding-horizon-star-3.png', 'onboarding-horizon-star-4.png', 'sputnik.png',
    'page-crashed.png', 'page-private.png', 'air-traffic-control.png',
})
ICON_CATALOG = json.loads((Path(__file__).resolve().parents[1] /
    'native/Sources/BrowserShell/Icons/catalog.json').read_text())


def icon_resource_sets(catalog):
    files = frozenset({'catalog.json'} | {
        f'template/{size}/{name}.pdf' for size in (16, 20, 24) for name in catalog['template']
    } | {f'color/24/{name}.svg' for name in catalog['color']}
      | {f'ai-marks/{name}.svg' for name in catalog.get('aiMarks', [])}
      | {f'provider-marks/{name}.svg' for name in catalog.get('providerMarks', [])}
      | {'provider-marks/LICENSE.txt'})
    directories = frozenset(str(parent) for name in files
        for parent in Path(name).parents if str(parent) != '.') | {'', 'template', 'color'}
    return files, directories


ICON_RESOURCE_FILES, ICON_RESOURCE_DIRECTORIES = icon_resource_sets(ICON_CATALOG)


def bundled_icon_catalog(bundle):
    """The icon catalog an already-built bundle shipped with (an older release repackaged for tests)."""
    matches = sorted(Path(bundle).glob('Contents/Resources/OrbitLabNative_BrowserShell.bundle/**/Icons/catalog.json'))
    if len(matches) != 1 or matches[0].is_symlink():
        raise RuntimeError('Bundled interface icon catalog missing or ambiguous')
    return json.loads(matches[0].read_text())


BRAND_FONT_FILES = frozenset({
    'mark.pdf', 'BricolageGrotesque-Variable.ttf', 'BricolageGrotesque-ExtraBold.ttf', 'BricolageGrotesque-OFL.txt',
    'DMSans-Variable.ttf', 'DMSans-Regular.ttf', 'DMSans-Medium.ttf', 'DMSans-SemiBold.ttf', 'DMSans-Bold.ttf',
    'DMSans-OFL.txt', 'DMMono-Regular.ttf', 'DMMono-OFL.txt',
})
APP_ICON_IDS = ('stage', 'paper', 'sunset', 'afterglow', 'frost', 'riso', 'ink')
APP_ICON_FILES = frozenset(f'{icon}.{ext}' for icon in APP_ICON_IDS for ext in ('icns', 'png'))
BUILD_SUFFIXES = {'.d', '.o', '.a', '.swiftmodule', '.swiftdoc', '.swiftsourceinfo', '.dia', '.dsym'}


# Built-in content blocking (native/OrbitChromium/ContentBlocker and native/ThirdParty/easylist).
CONTENT_BLOCKER_FILES = {('manifest.json',), ('rulesets', 'easylist.json'), ('rulesets', 'easyprivacy.json'),
                         ('rulesets', 'LICENSE.md')}
# Products before engine r24 also ship the extension's former worker; they remain valid predecessors
# (update qualification re-signs them as fixtures).
LEGACY_CONTENT_BLOCKER_FILES = {('background.js',)}

def helper_bundle_identifier(bundle_id, suffix='', synthetic=False):
    """Keep synthetic helper crash reports outside the product's identifier namespace."""
    if synthetic and (bundle_id == 'io.github.okatech.orbit.test.orbit' or bundle_id.startswith('io.github.okatech.orbit.test.orbit.')):
        bundle_id = 'io.github.okatech.orbit.test.orbit-synthetic' + bundle_id[len('io.github.okatech.orbit.test.orbit'):]
    return bundle_id + '.helper' + suffix


def dock_tile_bundle_identifier(bundle_id, synthetic=False):
    return helper_bundle_identifier(bundle_id, synthetic=synthetic)[:-len('.helper')] + '.docktile'


def set_helper_bundle_identifiers(bundle):
    """Assign identities and notification branding to staged copies before signing."""
    bundle = Path(bundle)
    info = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    for name in HELPERS:
        variant = name[len('Orbit Helper'):-len('.app')].strip(' ()').lower()
        suffix = '.' + variant if variant else ''
        path = bundle / 'Contents/Frameworks' / name / 'Contents/Info.plist'
        helper = plistlib.loads(path.read_bytes())
        helper['CFBundleIdentifier'] = helper_bundle_identifier(
            info['CFBundleIdentifier'], suffix, info.get('OrbitSyntheticBundle', False))
        if variant == 'alerts':
            # The notification service has its own identity but presents the browser's brand.
            helper.update(CFBundleDisplayName=info['CFBundleName'],
                          CFBundleIconFile='Orbit.icns', NSUserNotificationAlertStyle='alert')
            resources = path.parent / 'Resources'
            resources.mkdir(exist_ok=True)
            shutil.copyfile(bundle / 'Contents/Resources/Orbit.icns', resources / 'Orbit.icns')
        path.write_bytes(plistlib.dumps(helper))
    plug_in = bundle / 'Contents/PlugIns' / DOCK_TILE_PLUGIN / 'Contents/Info.plist'
    if plug_in.is_file() and not plug_in.is_symlink():
        values = plistlib.loads(plug_in.read_bytes())
        values['CFBundleIdentifier'] = dock_tile_bundle_identifier(
            info['CFBundleIdentifier'], info.get('OrbitSyntheticBundle', False))
        plug_in.write_bytes(plistlib.dumps(values))


def reject_build_artifacts(bundle):
    for entry in Path(bundle).rglob('*'):
        if any(Path(part).suffix.lower() in BUILD_SUFFIXES for part in entry.relative_to(bundle).parts):
            raise RuntimeError('Build artifact refused in bundle: ' + str(entry.relative_to(bundle)))


def validate_bundle_contents(bundle, own_icon_catalog=False):
    """Reject unknown paths before codesign; vendor runtime resources have a bounded allow-list.

    `own_icon_catalog`: synthetic test bundles repackaged from an older release are checked against
    the icon catalog that release shipped, not the current source tree's. Product builds always use
    the source catalog.
    """
    bundle = Path(bundle)
    icon_files, icon_resource_directories = (icon_resource_sets(bundled_icon_catalog(bundle)) if own_icon_catalog
                                             else (ICON_RESOURCE_FILES, ICON_RESOURCE_DIRECTORIES))
    reject_build_artifacts(bundle)
    orbit_directories = set()
    icon_directories = set()
    app_icon_directories = set()
    for entry in bundle.rglob('*'):
        relative = entry.relative_to(bundle)
        parts = relative.parts
        if any(Path(part).suffix.lower() in BUILD_SUFFIXES for part in parts):
            raise RuntimeError('Build artifact refused in bundle: ' + str(relative))
        if parts == ('Contents',):
            continue
        if not parts or parts[0] != 'Contents' or len(parts) < 2:
            raise RuntimeError('Unexpected bundle content: ' + str(relative))
        path = '/'.join(parts[1:])
        allowed = path in {'Info.plist', 'PkgInfo', 'MacOS', 'MacOS/Orbit', CLI_EXECUTABLE_PATH, 'Resources', 'Frameworks', '_CodeSignature', '_CodeSignature/CodeResources'}
        if path == CLI_EXECUTABLE_PATH and (entry.is_symlink() or not entry.is_file()):
            # The bundled command-line client is signed with the app: a real file, never a link.
            raise RuntimeError('Invalid command-line client type refused: ' + str(relative))
        if parts[1] == 'PlugIns':
            # Only the Dock tile plug-in the Info.plist declares (checked below), in its exact layout.
            allowed = len(parts) == 2 or (parts[2] == DOCK_TILE_PLUGIN and '/'.join(parts[3:]) in DOCK_TILE_PATHS)
            directory = len(parts) <= 3 or parts[-1] in {'Contents', 'MacOS', '_CodeSignature'}
            if allowed and (entry.is_symlink() or (directory and not entry.is_dir()) or (not directory and not entry.is_file())):
                raise RuntimeError('Invalid Dock tile plug-in type refused: ' + str(relative))
        if parts[1] == 'Resources' and len(parts) > 2:
            tail = parts[2:]
            allowed = len(tail) == 1 and tail[0] in {'LICENSE.txt', 'Orbit.icns', 'Circa.sdef', 'OrbitLabNative_BrowserShell.bundle'}
            if tail == ('Circa.sdef',) and (entry.is_symlink() or not entry.is_file()):
                raise RuntimeError('Invalid scripting dictionary resource: ' + str(relative))
            if tail[0] == 'AgentSkills':
                names = {'circa-browser', 'circa-qa', 'circa-mcp'}
                directory = len(tail) == 1 or (len(tail) == 2 and tail[1] in names)
                allowed = directory or (len(tail) == 3 and tail[1] in names and tail[2] == 'SKILL.md')
                if entry.is_symlink() or (directory and not entry.is_dir()) or (not directory and not entry.is_file()):
                    raise RuntimeError('Invalid agent skill resource type: ' + str(relative))
            if tail[0] == 'ContentBlocker':
                resource = tail[1:]
                directory = resource in {(), ('rulesets',)}
                allowed = directory or resource in CONTENT_BLOCKER_FILES or resource in LEGACY_CONTENT_BLOCKER_FILES
                if entry.is_symlink() or (directory and not entry.is_dir()) or (not directory and not entry.is_file()):
                    raise RuntimeError('Invalid content blocker resource type refused: ' + str(relative))
            if tail[0] in {'en.lproj', 'fr.lproj'}:
                allowed = len(tail) == 1 or (len(tail) == 2 and tail[1] == 'InfoPlist.strings')
                if entry.is_symlink() or (len(tail) == 1 and not entry.is_dir()) or (len(tail) == 2 and not entry.is_file()):
                    raise RuntimeError('Invalid app localization resource type refused: ' + str(relative))
            if tail[0] == 'OrbitLabNative_BrowserShell.bundle' and len(tail) > 1:
                resource = tail[1:]
                if resource[:1] == ('Contents',):
                    resource = resource[1:]
                allowed = resource in {(), ('Info.plist',), ('Resources',)}
                if resource[:1] == ('Resources',):
                    resource = resource[1:]
                localized_file = (len(resource) == 2 and resource[0].endswith('.lproj') and
                                  resource[1] in {'Localizable.strings', 'Localizable.stringsdict'})
                allowed = allowed or (len(resource) == 1 and resource[0].endswith('.lproj')) or localized_file
                if resource[:1] == ('AppIcons',):
                    allowed = len(resource) == 1 or (len(resource) == 2 and resource[1] in APP_ICON_FILES)
                    if entry.is_symlink() or (len(resource) == 1 and not entry.is_dir()) or (len(resource) == 2 and not entry.is_file()):
                        raise RuntimeError('Invalid app icon resource type refused: ' + str(relative))
                    if allowed:
                        app_icon_directories.add(entry if len(resource) == 1 else entry.parent)
                if resource[:1] == ('Icons',):
                    icon = '/'.join(resource[1:])
                    icon_file = icon in icon_files
                    icon_directory = icon in icon_resource_directories
                    allowed = icon_file or icon_directory
                    if entry.is_symlink() or (icon_file and not entry.is_file()) or (icon_directory and not entry.is_dir()):
                        raise RuntimeError('Invalid interface icon resource type refused: ' + str(relative))
                    if allowed:
                        icon_directories.add(entry.parents[len(resource) - 2] if len(resource) > 1 else entry)
                if localized_file and (entry.is_symlink() or not entry.is_file()):
                    raise RuntimeError('Invalid shared localization resource type refused: ' + str(relative))
                font_directory = resource == ('BrandFonts',)
                font_file = ((len(resource) == 1 and resource[0] in BRAND_FONT_FILES) or
                             (len(resource) == 2 and resource[0] == 'BrandFonts' and resource[1] in BRAND_FONT_FILES))
                if font_directory or font_file:
                    if entry.is_symlink() or (font_directory and not entry.is_dir()) or (font_file and not entry.is_file()):
                        raise RuntimeError('Invalid onboarding font resource: ' + str(relative))
                    allowed = True
                # CMake retains Orbit/; SwiftPM flattens processed resource filenames.
                # Admit only this exact group, never arbitrary SVG/PDF/JSON/Markdown files.
                orbit_directory = resource == ('Orbit',)
                orbit_file = ((len(resource) == 1 and resource[0] in ORBIT_RESOURCE_FILES) or
                            (len(resource) == 2 and resource[0] == 'Orbit' and resource[1] in ORBIT_RESOURCE_FILES))
                if orbit_directory or orbit_file:
                    # New brand resources are concrete files/directories. In particular, rglob
                    # must not skip the contents of an aliased directory. Existing contained
                    # framework symlinks keep their original policy below.
                    if entry.is_symlink() or (orbit_directory and not entry.is_dir()) or (orbit_file and not entry.is_file()):
                        raise RuntimeError('Invalid Orbit resource type refused: ' + str(relative))
                    orbit_directories.add(entry if orbit_directory else entry.parent)
                    allowed = True
        if parts[1] == 'Frameworks' and len(parts) > 2:
            name, tail = parts[2], parts[3:]
            if name == 'libOrbitNetworkQoS.dylib' and not tail:
                allowed = True
            elif name in HELPERS:
                executable = name[:-4]
                allowed = '/'.join(tail) in {'', 'Contents', 'Contents/Info.plist', 'Contents/PkgInfo',
                    'Contents/MacOS', 'Contents/MacOS/' + executable,
                    'Contents/_CodeSignature', 'Contents/_CodeSignature/CodeResources'}
                if name == 'Orbit Helper (Alerts).app' and tail in {
                    ('Contents', 'Resources'), ('Contents', 'Resources', 'Orbit.icns')
                }:
                    allowed = True
            elif name == 'Sparkle.framework':
                # Pinned upstream runtime: version links, locales, headers and nested signed code.
                allowed = True
            elif name == FRAMEWORK:
                # CEF runtime layout: current version links plus a single private version.
                if tail[:2] == ('Versions', 'A'):
                    tail = tail[2:]
                elif tail == ('Versions',) or tail == ('Versions', 'Current'):
                    tail = ()
                allowed = '/'.join(tail) in {'', 'Chromium Embedded Framework', 'Resources', 'Libraries',
                    '_CodeSignature', '_CodeSignature/CodeResources'}
                if tail and tail[0] == 'Resources' and len(tail) > 1:
                    allowed = (len(tail) == 2 and (Path(tail[-1]).suffix in {'.pak', '.dat', '.bin', '.plist', '.png', '.icns'}
                               or tail[-1].endswith('.lproj'))) or (
                        len(tail) == 3 and tail[1].endswith('.lproj') and Path(tail[2]).suffix in {'.pak', '.strings'})
                if tail and tail[0] == 'Libraries' and len(tail) == 2:
                    allowed = Path(tail[-1]).suffix == '.dylib' or tail[-1] == 'vk_swiftshader_icd.json'
        if not allowed:
            raise RuntimeError('Unexpected bundle content: ' + str(relative))
        if entry.is_symlink() and (not entry.exists() or not entry.resolve().is_relative_to(bundle.resolve())):
            raise RuntimeError('External or broken bundle symlink refused: ' + str(relative))

    declared = None
    if (bundle / 'Contents/Info.plist').is_file():
        declared = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes()).get('NSDockTilePlugIn')
    plug_ins = bundle / 'Contents/PlugIns'
    present = sorted(entry.name for entry in plug_ins.iterdir()) if plug_ins.is_dir() else []
    if declared not in (None, DOCK_TILE_PLUGIN) or present != ([declared] if declared else []):
        raise RuntimeError('Dock tile plug-in and NSDockTilePlugIn declaration differ')
    if declared and not (plug_ins / declared / 'Contents/MacOS' / DOCK_TILE_EXECUTABLE).is_file():
        raise RuntimeError('Declared Dock tile plug-in has no executable')

    if len(app_icon_directories) > 1:
        raise RuntimeError('Ambiguous app icon resource layouts refused')
    for directory in app_icon_directories:
        for name in sorted(APP_ICON_FILES):
            resource = directory / name
            if resource.is_symlink() or not resource.is_file():
                raise RuntimeError('Missing or invalid required app icon resource: ' + str(resource.relative_to(bundle)))

    if len(icon_directories) > 1:
        raise RuntimeError('Ambiguous interface icon resource layouts refused')
    for directory in icon_directories:
        for name in sorted(icon_files):
            resource = directory / name
            if resource.is_symlink() or not resource.is_file():
                raise RuntimeError('Missing or invalid required interface icon resource: ' + str(resource.relative_to(bundle)))

    # Legacy bundles without Orbit remain valid. Require a single complete layout.
    # Synthetic upgrade fixtures can predate an entire artwork set. Partial sets are invalid.
    if len(orbit_directories) > 1:
        raise RuntimeError('Ambiguous Orbit resource layouts refused')
    for directory in orbit_directories:
        required = ORBIT_RESOURCE_FILES
        if own_icon_catalog:
            for group in (WELCOME_RESOURCES, SETUP_RESOURCES):
                if not any((directory / name).exists() for name in group):
                    required = required - group
        for name in sorted(required):
            resource = directory / name
            if resource.is_symlink() or not resource.is_file():
                raise RuntimeError('Missing or invalid required Orbit resource: ' + str(resource.relative_to(bundle)))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    parser.add_argument('--reject-build-artifacts', action='store_true')
    parser.add_argument('--set-helper-identifiers', action='store_true')
    args = parser.parse_args()
    try:
        if args.set_helper_identifiers:
            set_helper_bundle_identifiers(args.bundle)
        elif args.reject_build_artifacts:
            reject_build_artifacts(args.bundle)
        else:
            validate_bundle_contents(args.bundle)
    except RuntimeError as error:
        raise SystemExit(str(error))
