// Run from the repository root with node --test tools/brand.test.mjs
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const web = new URL('../web/', import.meta.url);
const read = (file) => readFileSync(new URL(file, web), 'utf8');
const colors = Object.fromEntries(
  [...read('assets/landing.css').matchAll(/--circa-([a-z-]+):\s*(#[\da-f]{6})\s*;/gi)]
    .map(([, token, hex]) => [token, hex.toUpperCase()])
);

test('the two lockups and their small icons share the approved inks', () => {
  for (const [suffix, tokens] of [
    ['', ['ink', 'coast', 'sun']],
    ['-night', ['foam', 'mist', 'moon']],
  ]) {
    const logo = read('assets/bay/circa' + suffix + '.svg');
    const icon = read('assets/favicon' + suffix + '.svg');
    assert.match(logo, /viewBox="0 0 370 100"/);
    for (const drawing of [logo, icon]) {
      const fills = [...drawing.matchAll(/fill="(#[\da-f]{6})"/gi)].map(([, hex]) => hex.toUpperCase());
      assert.deepEqual(new Set(fills), new Set(tokens.map((name) => colors[name])));
    }
  }
});

test('home and changelog load the clock before paint and serve both icon pairs', () => {
  for (const page of ['index.html', 'changelog.html']) {
    const head = read(page).split('</head>')[0];
    const clock = head.match(/<script\b[^>]*\bsrc="assets\/clock\.js[^"]*"[^>]*>/)?.[0];
    assert.ok(clock && !/\b(async|defer)\b/.test(clock), page);
    const icons = head.match(/<link\b[^>]*\brel="icon"[^>]*>/g) ?? [];
    for (const file of ['favicon.png', 'assets/favicon.svg']) {
      const icon = icons.find((tag) => tag.includes('href="' + file));
      assert.ok(icon && head.indexOf(icon) < head.indexOf(clock), page + ' ' + file);
      const night = file.replace('favicon.', 'favicon-night.');
      assert.ok(icon.includes('data-night="' + night), page + ' ' + night);
      for (const path of [file, night]) assert.ok(existsSync(new URL(path, web)), path);
    }
  }
});

test('the local sky, theme color and both favicon formats change together across midnight', () => {
  const root = { dataset: {} };
  const theme = {};
  const icons = ['png', 'svg'].map((format) => ({
    href: 'day.' + format,
    dataset: { night: 'night.' + format },
    getAttribute(name) { return this[name]; },
    setAttribute(name, value) { this[name] = value; },
  }));
  let now, refresh;
  const times = [
    [6, 59, 'night', 'midnight'], [7, 0, 'day', 'day-canvas'],
    [17, 59, 'day', 'day-canvas'], [18, 0, 'dusk', 'dusk-canvas'],
    [20, 59, 'dusk', 'dusk-canvas'], [21, 0, 'night', 'midnight'],
    [0, 0, 'night', 'midnight'], [7, 0, 'day', 'day-canvas'],
  ];
  for (const [hour, minute, sky, token] of times) {
    now = new Date(2026, 0, 1, hour, minute);
    if (!refresh) {
      runInNewContext(read('assets/clock.js'), {
        Date: class { constructor() { return now; } },
        document: {
          documentElement: root,
          querySelectorAll: () => icons,
          querySelector: () => theme,
          addEventListener() {},
        },
        window: { addEventListener() {} },
        clearTimeout() {},
        setTimeout(callback) { refresh = callback; },
      });
      assert.equal(typeof refresh, 'function');
    } else {
      refresh();
    }
    assert.equal(root.dataset.sky, sky, now.toString());
    assert.equal(theme.content.toUpperCase(), colors[token]);
    const variant = sky === 'night' ? 'night' : 'day';
    assert.deepEqual(icons.map((icon) => icon.href), [variant + '.png', variant + '.svg']);
  }
});
