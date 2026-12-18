import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const SCRIPT = join(ROOT, 'scripts/update_site_dmg_size.mjs');
const LABEL = /<span[^>]*\bdata-dmg-size\b[^>]*>([^<]*)<\/span>/g;

const run = (...args) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' });
const labels = path => [...readFileSync(path, 'utf8').matchAll(LABEL)].map(match => match[1]);

function item(version, length) {
  return `<item><sparkle:shortVersionString>${version}</sparkle:shortVersionString><enclosure url="https://example.test/Secreteo-${version}.dmg" length="${length}"/></item>`;
}

function appcast(...items) {
  return `<?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>${items.join('')}</channel></rss>`;
}

function withScratch(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-site-dmg-'));
  try {
    cpSync(join(ROOT, 'site'), join(dir, 'site'), { recursive: true });
    return fn(dir, join(dir, 'site'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('both landing pages show the same size next to a download link', () => {
  const en = labels(join(ROOT, 'site/index.html'));
  const es = labels(join(ROOT, 'site/es/index.html'));
  assert.ok(en.length >= 2);
  assert.deepEqual(new Set([...en, ...es]).size, 1);
});

test('the newest appcast item sets the size on both pages', () => {
  withScratch((dir, site) => {
    const feed = join(dir, 'appcast.xml');
    writeFileSync(feed, appcast(item('1.9.0', 10500000), item('1.10.0', 12345678), item('1.5.0', 11551612)));
    const result = run(feed, site);
    assert.equal(result.status, 0, result.stderr);
    for (const page of ['index.html', 'es/index.html']) {
      assert.ok(labels(join(site, page)).every(label => label === '12.3 MB .dmg'));
    }
  });
});

test('a feed without a usable length fails and leaves the pages alone', () => {
  withScratch((dir, site) => {
    const before = readFileSync(join(site, 'index.html'), 'utf8');
    for (const [name, xml] of [['empty', ''], ['no-items', appcast()], ['zero', appcast(item('1.0.0', 0))], ['text', appcast(item('1.0.0', 'abc'))]]) {
      const feed = join(dir, `${name}.xml`);
      writeFileSync(feed, xml);
      assert.notEqual(run(feed, site).status, 0, name);
    }
    assert.notEqual(run().status, 0);
    assert.equal(readFileSync(join(site, 'index.html'), 'utf8'), before);
  });
});
