"""Retain symbolicated frames only for crashed hosts in synthetic ownership records."""
import argparse
from datetime import datetime
import json
from pathlib import Path


def read_report(path):
    text = path.read_text()
    decoder = json.JSONDecoder()
    documents = []
    while text.strip():
        document, end = decoder.raw_decode(text.lstrip())
        documents.append(document)
        text = text.lstrip()[end:]
    return documents[-1]


def collect(evidence, diagnostics):
    retained = []
    for ownership in evidence.rglob('ownership.json'):
        owner = json.loads(ownership.read_text())
        if not isinstance(owner.get('hostExit'), int) or owner['hostExit'] >= 0:
            continue
        launches = [entry['identity'] for entry in owner.get('observations', [])
                    if entry.get('event') == 'launched' and 'identity' in entry]
        if not launches:
            continue
        host = launches[0]
        # Match the exact attested executable and PID, never a process name.
        for path in diagnostics.glob('*.ips'):
            try:
                report = read_report(path)
            except (OSError, ValueError):
                continue
            if report.get('pid') != host['pid'] or report.get('procPath') != host['path']:
                continue
            try:
                launched = datetime.strptime(report['procLaunch'], '%Y-%m-%d %H:%M:%S.%f %z').timestamp()
                if abs(launched - host['startSec']) > 2:
                    continue
            except (KeyError, TypeError, ValueError):
                continue
            images = report.get('usedImages', [])
            threads = []
            for thread in report.get('threads', []):
                if not thread.get('triggered'):
                    continue
                frames = []
                for frame in thread.get('frames', []):
                    index = frame.get('imageIndex')
                    image = images[index] if isinstance(index, int) and 0 <= index < len(images) else {}
                    frames.append({key: value for key, value in {
                        'image': image.get('name'), 'imageOffset': frame.get('imageOffset'),
                        'symbol': frame.get('symbol'), 'symbolLocation': frame.get('symbolLocation')
                    }.items() if value is not None})
                threads.append({'frames': frames})
            exception = report.get('exception', {})
            summary = {'pid': host['pid'], 'hostExit': owner['hostExit'],
                       'exception': {key: exception[key] for key in ('type', 'signal', 'subtype') if key in exception},
                       'threads': threads}
            destination = ownership.with_name('owned-crash.json')
            destination.write_text(json.dumps(summary, indent=2) + '\n')
            retained.append(str(destination))
    return retained


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--evidence-root', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(collect(args.evidence_root, Path.home() / 'Library/Logs/DiagnosticReports')))
