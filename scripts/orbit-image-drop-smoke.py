#!/usr/bin/env python3
"""Exercise the AppKit destination and Chromium renderer with local synthetic image drops."""
import argparse
import base64
import importlib.util
import json
import plistlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time

SPEC = importlib.util.spec_from_file_location('validation', Path(__file__).with_name('orbit-password-store-smoke.py'))
validation = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(validation)
lab = validation.lab

PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
PAGE = b'''<!doctype html><meta charset=utf-8><title>Image drop</title>
<style>img#source {position:fixed;left:8px;top:8px;width:100px;height:100px} #target {position:fixed; inset:20%; width:60%; height:60%; background:#eee}</style>
<img id=source src="/source.png"><textarea id=draft></textarea>
<script>
const kind = location.pathname.slice(1);
const fileField = ['input', 'cancel', 'multiple'].includes(kind);
const target = document.createElement(fileField ? 'input' : 'div');
target.id = 'target';
if (fileField) {
  target.type = 'file'; target.accept = 'image/*'; target.multiple = kind === 'multiple';
}
if (kind === 'editor' || kind === 'rich') { target.contentEditable = 'true'; target.textContent = 'Draft'; }
document.body.append(target);
draft.value = 'Unsaved';
// The browser may commit the new URL before the image has a painted hit target.
source.decode().then(() => requestAnimationFrame(() => requestAnimationFrame(() => {
  window.report = {over:0, drops:0, files:[]};
})));
source.ondragstart = () => report.started = true;
window.readReport = () => ({...report, draft: draft.value, count: target.files?.length,
  inserted: !!target.querySelector('img') && target.textContent.includes('Draft')});
function receive(files) {
  for (const file of files) {
    const reader = new FileReader();
    reader.onload = () => {
      report.files.push([file.type, reader.result.split(',')[1]]);
      if (kind === 'editor') {
        const image = new Image();
        image.onload = () => report.edited = target.textContent === 'Draft' && image.naturalWidth === 1;
        image.src = reader.result;
        target.append(image);
      }
    };
    reader.readAsDataURL(file);
  }
}
target.addEventListener('dragover', e => {
  report.over++;
  if (kind === 'zone' || kind === 'editor') e.preventDefault();
});
target.addEventListener('drop', e => {
  report.drops++;
  if (kind === 'cancel') e.preventDefault();
  report.trusted = e.isTrusted;
  report.uri = e.dataTransfer.getData('text/uri-list');
  if (kind === 'zone' || kind === 'editor') {
    e.preventDefault();
    receive(e.dataTransfer.files);
  }
});
target.addEventListener('change', () => receive(target.files));
</script>'''


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        image = self.path == '/source.png'
        self.send_response(200)
        self.send_header('Content-Type', 'image/png' if image else 'text/html')
        self.end_headers()
        self.wfile.write(base64.b64decode(PNG) if image else PAGE)


def run(app, root, port):
    validation.validate_bundle(app, root)
    with (app / 'Contents/Info.plist').open('rb') as stream:
        if plistlib.load(stream)['CFBundleIdentifier'] != 'lab.orbit.orbit.image-drop':
            raise ValueError('Use the dedicated image-drop test bundle')
    lab.APP = app
    data = root / 'data'
    for name in ('source.png', 'second.png'):
        (data / name).write_bytes(base64.b64decode(PNG))
    state, command = data / 'perf-state.json', data / 'perf-command.json'
    signal.signal(signal.SIGALRM, lambda *_: (_ for _ in ()).throw(TimeoutError('50-second GUI lease')))
    signal.alarm(50)
    results = {}
    with lab.OwnedProcessRun() as owner, (root / 'run.log').open('w') as log:
        process = owner.launch([str(app / 'Contents/MacOS/Orbit'), '--use-mock-keychain',
                                '--perf-probe', f'--orbit-data-root={data}'],
                               stdin=subprocess.DEVNULL, stdout=log, stderr=log)

        def wait(nonce=None):
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                assert process.poll() is None, 'Synthetic app exited early'
                try:
                    current = json.loads(state.read_text())
                    if current['pid'] == process.pid and (nonce is None or current.get('commandNonce') == nonce):
                        return current
                except (OSError, ValueError):
                    pass
                time.sleep(.05)
            raise TimeoutError('No response from synthetic app')

        wait()
        for source, targets in [('web', ('input', 'zone', 'editor', 'rich', 'cancel')),
                                ('finder', ('input', 'zone', 'editor', 'multiple', 'background'))]:
            for target in targets:
                nonce = str(time.monotonic_ns())
                pending = command.with_suffix('.pending')
                pending.write_text(json.dumps(dict(command='local-files', nonce=nonce, operation='web-drop',
                                                   source=source, target=target, port=str(port))))
                pending.replace(command)
                result = wait(nonce)['localFiles']
                results[source + '-' + target] = result
                print(source, target, 'received' if result.get('report', {}).get('drops') == 1
                      else 'opened' if result.get('fileOpened') else result, flush=True)
        command.write_text('{"command":"quit"}')
        assert process.wait(timeout=8) == 0
    assert not owner.remaining and not owner.forced_signals
    (root / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
    for key, result in results.items():
        assert result.get('accepted') and result['ungrantedOnHover'], (key, result)
        if key == 'finder-background':
            assert result['fileOpened'] and result['sameTab'] and not result['ungranted'], key
            continue
        assert result['samePage'] and result['sameTab'] and result['ungranted'], key
        report = result['report']
        assert report['over'] and report['drops'] == 1 and report['trusted'], key
        assert report['draft'] == 'Unsaved', key
        if key.startswith('web-'):
            assert report['started'] and report['uri'] == f'http://127.0.0.1:{port}/source.png', key
        else:
            assert not report['uri'], key
        if key == 'web-cancel':
            assert report['count'] == 0 and not report['files'], key
            continue
        if key == 'web-rich':
            assert report['inserted'], key
            continue
        count = 2 if key.endswith('multiple') else 1
        if key.endswith(('input', 'multiple')):
            assert report['count'] == count, key
        assert report['files'] == [['image/png', PNG]] * count, key
        if key.endswith('editor'):
            assert report['edited'], key


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True, help='Synthetic bundle with data root <app parent>/data')
    parser.add_argument('--port', type=int, help=argparse.SUPPRESS)
    args = parser.parse_args()
    app = args.app.resolve()
    if args.port:
        run(app, app.parent, args.port)
    else:
        with ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            subprocess.run(['/usr/bin/lockf', '-k', '/tmp/orbit-gui-slot.lock', sys.executable, __file__,
                            '--app', str(app), '--port', str(server.server_port)], check=True)
