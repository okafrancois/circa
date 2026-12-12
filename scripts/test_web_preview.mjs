// Run with node --test scripts/test_web_preview.mjs. No browser profile or network needed.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const asset = (path) => readFileSync(new URL('../web/' + path, import.meta.url), 'utf8');
const create = runInNewContext(asset('assets/preview-model.js') + '\ncreatePreview', { URL });
const preview = () => create((en) => en);

test('switching Spaces keeps the selected tab, local edits and independent history', () => {
  const b = preview();
  const [studio, home] = b.spaces;
  const initial = studio.current;
  b.open(b.resolve('example.com/docs'));
  b.open(b.pages.notes, true);
  studio.current.note = 'Curve';
  studio.name = 'Work';
  studio.color = 'sunset';
  b.select(home);
  assert.equal(b.active.current.page, b.pages.home);
  assert.equal(b.matches('Work')[0].entry, studio);
  b.select(studio);
  assert.equal(b.active.current.note, 'Curve');
  assert.equal(b.active.color, 'sunset');
  b.select(studio, initial);
  b.move(-1);
  assert.equal(initial.page, b.pages.studio);
  b.move(1);
  assert.equal(initial.page.url, 'https://example.com/docs');
  b.move(-1);
  b.open(b.pages.index);
  b.move(1);
  assert.equal(initial.page, b.pages.index);
});

test('closing the last tab and restoring it preserves pins and history in its Space', () => {
  const b = preview();
  b.addSpace();
  const space = b.active;
  b.open(b.pages.home);
  b.open(b.pages.route);
  const item = space.current;
  item.pinned = true;
  b.close(item);
  assert.equal(space.current, undefined);
  assert.equal(space.closed[0], item);
  b.select(b.spaces[0]);
  assert.equal(b.active.closed.length, 0);
  b.removeSpace();
  assert.equal(b.spaces.length, 5);
  b.select(space);
  b.restore(item);
  assert.equal(space.current.pinned, true);
  b.move(-1);
  assert.equal(space.current.page, b.pages.home);
  b.removeSpace();
  assert.equal(b.spaces.length, 4);
  assert.ok(b.spaces.includes(b.active));
});

test('addresses, local pages and searches are distinct', () => {
  const b = preview();
  assert.equal(b.resolve('  example.com/a?b=1#c ').url, 'https://example.com/a?b=1#c');
  assert.equal(b.resolve('https://formes.example/motion'), b.pages.studio);
  assert.equal(b.resolve('www.circabrowser.com'), b.pages.side);
  assert.equal(b.resolve('courbes & café').search, 'courbes & café');
  for (const input of [
    'javascript:alert(1)',
    'file:///tmp/test',
    'data:text/html,test',
    'https://user:pass@example.com',
    'https://127.0.0.1',
    'https://192.168.1.1',
    'https://localhost',
    'https://[::1]',
    'https://',
  ]) {
    assert.equal(b.resolve(input), null, input);
  }
});

test('the deployed frame policy allows HTTPS previews without allowing other sites to embed Circa', () => {
  const policy = JSON.parse(asset('vercel.json'))
    .headers.flatMap((r) => r.headers)
    .find((h) => h.key === 'Content-Security-Policy').value;
  assert.match(policy, /frame-src https:;/);
  assert.match(policy, /frame-ancestors 'none'/);
});
