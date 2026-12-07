#!/usr/bin/env python3
"""Synthetic loopback favicon fixture.

Imported without a socket by the favicon replay harnesses (`native/OrbitChromium/Tests/FaviconR2`,
`ReviewFaviconR1`, `ReviewFaviconR2`) for its PNG encoder and request accounting; served on
127.0.0.1 only when started explicitly for a synthetic two-profile acceptance run. It never starts
as part of a test or build, and no personal profiles or sites are used.
"""
import argparse
import collections
import http.server
import json
import struct
import threading
import urllib.parse
import zlib


def png(red, green, blue, width=16, height=16):
    def chunk(kind, data):
        return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', zlib.crc32(kind + data))
    row = b'\0' + bytes((red, green, blue, 255)) * width
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('!2I5B', width, height, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(row * height)) + chunk(b'IEND', b''))


IMAGES = {'a': png(220, 25, 40), 'b': png(20, 80, 220)}
COUNTERS = collections.Counter()
LOCK = threading.Lock()
RELEASE = threading.Event()
CURRENT = 'a'
# Fixed labels only: arbitrary request targets and queries never enter accounting.
ENDPOINTS = frozenset(('/', '/a', '/b', '/none', '/corrupt', '/oversize', '/delayed',
    '/multiple', '/icon.png', '/a.png', '/b.png', '/corrupt.png', '/oversize.png',
    '/delayed-icon.png', '/fixture/counters', '/fixture/image', '/fixture/release'))


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass  # No request addresses, headers or browsing content in logs.

    def do_GET(self):
        global CURRENT
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        if path not in ENDPOINTS:
            with LOCK:
                COUNTERS['unknown'] += 1
            return self.reply(b'', 'text/plain', status=404)
        query = urllib.parse.parse_qs(parsed.query) if path == '/fixture/image' else {}
        with LOCK:
            COUNTERS[path] += 1
            if self.headers.get('Cookie'):
                COUNTERS[path + ':cookie-present'] += 1
        if path == '/fixture/counters':
            with LOCK:
                data = json.dumps(dict(COUNTERS), sort_keys=True).encode()
            return self.reply(data, 'application/json')
        if path == '/fixture/image':
            CURRENT = 'b' if query.get('value') == ['b'] else 'a'
            return self.reply(b'ok', 'text/plain')
        if path == '/fixture/release':
            RELEASE.set()
            return self.reply(b'ok', 'text/plain')
        if path == '/delayed-icon.png':
            RELEASE.wait(30)
            return self.reply(IMAGES[CURRENT], 'image/png', icon=True)
        if path == '/icon.png':
            return self.reply(IMAGES[CURRENT], 'image/png', icon=True)
        if path in ('/a.png', '/b.png'):
            return self.reply(IMAGES[path[1]], 'image/png', icon=True)
        if path == '/corrupt.png':
            return self.reply(b'not an image', 'image/png', icon=True)
        if path == '/oversize.png':
            return self.reply(png(0, 200, 100, 1024, 1024), 'image/png', icon=True)
        # Exact metadata only. No conventional /favicon.ico is supplied by this fixture.
        icons = {
            '/': '<link rel="icon" href="/icon.png">',
            '/a': '<link rel="icon" href="/a.png">',
            '/b': '<link rel="icon" href="/b.png">',
            '/none': '',
            '/corrupt': '<link rel="icon" href="/corrupt.png">',
            '/oversize': '<link rel="icon" href="/oversize.png">',
            '/delayed': '<link rel="icon" href="/delayed-icon.png">',
            '/multiple': '<link rel="icon" href="/corrupt.png"><link rel="icon" href="/b.png">',
        }
        if path not in icons:
            return self.reply(b'', 'text/plain', status=404)
        page = '<!doctype html><meta charset="utf-8">' + icons[path] + '<title>Synthetic favicon fixture</title><p>Synthetic favicon receipt</p>'
        self.reply(page.encode(), 'text/html; charset=utf-8')

    def reply(self, data, content_type, status=200, icon=False):
        self.send_response(status)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'public, max-age=600' if icon else 'no-store')
        if content_type.startswith('text/html'):
            self.send_header('Set-Cookie', 'synthetic_page=fixture; SameSite=Lax')
        if icon:
            self.send_header('Set-Cookie', 'synthetic_icon=must_not_be_accepted; SameSite=Lax')
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--port', type=int, required=True)
    args = parser.parse_args()
    if args.port in (4318, 4321):
        parser.error('reserved tracking ports are forbidden')
    http.server.ThreadingHTTPServer(('127.0.0.1', args.port), Handler).serve_forever()
