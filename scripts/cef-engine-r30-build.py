#!/usr/bin/env python3
"""Build r30: the complete r29 composition plus showDirectoryPicker() directory selection.

CEF translated Chrome's SelectFileDialog types for CefDialogHandler::OnFileDialog without
SELECT_FOLDER, which File System Access uses for showDirectoryPicker(). That request reached
the client as a single-file chooser, so a directory could not be picked. The CEF delta maps it
to the fork's existing-directory mode (no upload enumeration or confirmation). Same release,
pins, side API v19 and wrapper API as r29.

The delta applies to the shared CEF checkout with the earlier ones (uncommitted); --apply adds
it under the shared source lock. The builder refuses any other source state and never
replaces an r30 distribution. Ninja runs at nice 10, at most -j8.
"""
import argparse
from contextlib import contextmanager, redirect_stdout, redirect_stderr
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace

REPO = Path(__file__).resolve().parents[1]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, REPO / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


r29 = load('engine_r29_build', 'scripts/cef-engine-r29-build.py')
r27, r25, r24, r22, build, x2 = r29.r27, r29.r25, r29.r24, r29.r22, r29.build, r29.x2
PATCHES = REPO / 'native/OrbitChromium/cef-patches'
FLAVOR = 'orbit-engine-extensions-r30'
# Must equal CEF_API_VERSION in native/OrbitChromium/CMakeLists.txt (checked by tests).
WRAPPER_API_VERSION = r29.WRAPPER_API_VERSION
FRAMEWORK_MARKERS = r29.FRAMEWORK_MARKERS


def delta_path(pins):
    return PATCHES / 'engine-r30' / pins['r30_cef_delta_patch']


def delta_state(pins, apply):
    return r24.patch_state(delta_path(pins), pins['r30_cef_delta_patch_sha256'], x2.CEF_REPO, apply, 'r30 CEF')


@contextmanager
def r30_files_admitted(pins):
    """The r29 checks admit uncommitted CEF changes only in r24 delta files; add the r30 file."""
    original = r24.patch_files
    extra = original(delta_path(pins))

    def patch_files(path):
        return list(original(path)) + extra
    r24.patch_files = patch_files
    try:
        yield
    finally:
        r24.patch_files = original


def check_r29(pins):
    """The complete r29 source state: release, dependencies, unions and every earlier delta."""
    with r30_files_admitted(pins):
        r29.check_r27(pins)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--jobs', type=int, choices=range(1, 9), default=8)
    parser.add_argument('--logs', type=Path, default=Path('/tmp/circa-maintenance-2026-12-08/engine'))
    parser.add_argument('--dry-run', action='store_true')
    parser.add_argument('--apply', action='store_true', help='Apply the r30 delta to the locked shared tree')
    args = parser.parse_args()
    args.logs.mkdir(parents=True, exist_ok=True)
    pins = json.loads((PATCHES / 'engine-r30/source.json').read_text())
    with x2.source_tree_lock():
        if build.chromium_build_active():
            raise SystemExit('Another Chromium build is active')
        if (x2.DISTRIB / FLAVOR).exists() and not args.dry_run:
            raise SystemExit('Preserve the existing distribution; replacement is refused')
        check_r29(pins)
        state = delta_state(pins, args.apply and not args.dry_run)
        check_r29(pins)
        print('pins and complete r29 union: ok; r30 delta:', state, flush=True)
        if state == 'not-applied' and not args.dry_run:
            raise SystemExit('The r30 delta is not applied; rerun with --apply')
        source_lab = x2.load(x2.MAIN / 'scripts/chromium-source-lab.py', 'r30_source_lab')
        env = dict(source_lab.ENV, ORBIT_CEF_PATCHES='1', NINJA_STATUS='[%f/%t %es] ')
        env.pop('LIBRARY_PATH', None)
        env['PATH'] = str(Path(sys.executable).resolve().parent) + os.pathsep + env['PATH']
        with (args.logs / 'version.log').open('w') as log:
            subprocess.run([sys.executable, 'tools/make_version_header.py',
                            str(x2.SRC / build.CODEC_OUT / 'gen/cef/include/cef_version.h')],
                           cwd=x2.CEF_REPO, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
        command = ['/usr/bin/sandbox-exec', '-f', str(x2.FORK / 'build-codecs-isolation.sb'),
                   'nice', '-n', '10', str(x2.SRC / 'third_party/ninja/ninja'),
                   '-C', build.CODEC_OUT, '-j', str(args.jobs), 'cef']
        dry = subprocess.run(command + ['-n'], cwd=x2.SRC, env=env, capture_output=True, text=True, check=True)
        (args.logs / 'dry-run.log').write_text(dry.stdout + dry.stderr)
        print(dry.stdout.splitlines()[-1] if dry.stdout else '', flush=True)
        print('edges %d, free %.1f GiB' % r22.start_guard(dry.stdout), flush=True)
        if args.dry_run:
            return 0
        build.build_cef(command, env, args.logs)
        os.environ['CMAKE_BUILD_PARALLEL_LEVEL'] = '4'
        with (args.logs / 'distribution.log').open('w') as log, redirect_stdout(log), redirect_stderr(log):
            x2.distrib(SimpleNamespace(flavor=FLAVOR, replace=False, build_dir_suffix='_GN_arm64_codecs',
                                      incremental_build_completed=True,
                                      wrapper_api_version=WRAPPER_API_VERSION))
        path = x2.DISTRIB / FLAVOR / 'manifest.json'
        exported = json.loads(path.read_text())
        framework = Path(exported['root']) / 'Release/Chromium Embedded Framework.framework/Chromium Embedded Framework'
        binary = framework.read_bytes()
        for marker in FRAMEWORK_MARKERS + (pins['webauthn_keychain_access_group'].encode(),
                                           pins['chromium_tag'].encode()):
            if marker not in binary:
                raise SystemExit('The exported framework lacks %r' % marker.decode())
        check_r29(pins)
        if delta_state(pins, False) != 'applied':
            raise SystemExit('The r30 delta changed during the build')
        previous = pins['previous_deltas']
        exported.update(chromium_tag=pins['chromium_tag'], chromium_commit=pins['chromium_commit'],
                        cef_base=pins['cef_base'], cef_tree=pins['cef_tree'],
                        cef_patch_sha256=pins['cef_patch_sha256'],
                        chromium_patch_sha256=pins['chromium_patch_sha256'],
                        previous_deltas={'r22': previous['r22']['sha256'], 'r23': previous['r23']['sha256'],
                                         'r24_chromium': previous['r24']['chromium']['sha256'],
                                         'r24_cef': previous['r24']['cef']['sha256'],
                                         'r26_chromium': previous['r26']['sha256'],
                                         'r27_chromium': pins['chromium_delta_patch_sha256'],
                                         'r27_cef': pins['cef_delta_patch_sha256']},
                        chromium_delta_patch_sha256=pins['chromium_delta_patch_sha256'],
                        cef_delta_patch_sha256=pins['cef_delta_patch_sha256'],
                        r30_cef_delta_patch_sha256=pins['r30_cef_delta_patch_sha256'],
                        side_api_version=pins['side_api_version'])
        path.write_text(json.dumps(exported, indent=2) + '\n')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
