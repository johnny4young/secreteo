import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  formatDmgLabel,
  formatDmgSize,
  parseAppcastDmgBytes,
  renderSiteHtml,
  runCli,
  verifySiteHtml,
} from '../../scripts/update_site_dmg_size.mjs';

const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const RUN_SCRIPT = args => spawnSync(process.execPath, ['scripts/update_site_dmg_size.mjs', ...args], {
  cwd: ROOT,
  encoding: 'utf8',
});

function appcast(items) {
  return `<?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>${items}</channel></rss>`;
}

function item(version, length, url = `https://example.test/v${version}/Secreteo-${version}.dmg`) {
  return `<item><sparkle:shortVersionString>${version}</sparkle:shortVersionString><enclosure url="${url}" length="${length}" type="application/octet-stream"/></item>`;
}

function withScratchSite(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-site-dmg-'));
  try {
    cpSync(join(ROOT, 'site'), join(dir, 'site'), { recursive: true });
    return fn(dir, join(dir, 'site'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('committed English and Spanish landing pages carry consistent valid DMG metadata', () => {
  const result = runCli(['--check'], ROOT);
  assert.equal(result.checkOnly, true);
  assert.ok(result.bytes > 0);
  assert.equal(result.label, `${formatDmgSize(result.bytes)} .dmg`);
});

test('formats decimal MB matching macOS Finder byte formatting', () => {
  assert.equal(formatDmgSize(11_551_612), '11.6 MB');
  assert.equal(formatDmgSize(11_198_699), '11.2 MB');
  assert.equal(formatDmgSize(950_000), '950 KB');
  assert.equal(formatDmgLabel(11_551_612), '11.6 MB .dmg');
  for (const invalid of [0, -1, 1.5, NaN, Infinity, '11551612']) {
    assert.throws(() => formatDmgSize(invalid));
  }
});

test('parses the newest semantic version enclosure length from appcast XML', () => {
  const xml = appcast([
    item('1.9.0', '10500000'),
    item('1.10.0', '12345678'),
    item('1.5.0', '11551612'),
  ].join('\n'));
  const parsed = parseAppcastDmgBytes(xml);
  assert.equal(parsed.version, '1.10.0');
  assert.equal(parsed.bytes, 12_345_678);
});

test('rejects empty, malformed, zero-byte, or non-dmg appcasts', () => {
  for (const bad of [
    '',
    '   ',
    '<not-an-appcast/>',
    appcast(''),
    appcast('<item><sparkle:shortVersionString>1.0.0</sparkle:shortVersionString></item>'),
    appcast(item('1.0.0', '0')),
    appcast(item('1.0.0', '-42')),
    appcast(item('1.0.0', 'abc')),
    appcast(item('1.0.0', '11551612', 'https://example.test/Secreteo.zip')),
  ]) {
    assert.throws(() => parseAppcastDmgBytes(bad), bad);
  }
});

test('updates both landing pages from appcast or dmg and detects drift', () => {
  withScratchSite((dir, siteDir) => {
    const feedPath = join(dir, 'appcast.xml');
    writeFileSync(feedPath, appcast(item('2.0.0', '12840000')));
    const updated = runCli(['--appcast', feedPath, '--site-dir', siteDir], dir);
    assert.equal(updated.bytes, 12_840_000);
    assert.equal(updated.label, '12.8 MB .dmg');

    const enHtml = readFileSync(join(siteDir, 'index.html'), 'utf8');
    const esHtml = readFileSync(join(siteDir, 'es', 'index.html'), 'utf8');
    assert.equal(verifySiteHtml(enHtml, 'en', 12_840_000), 12_840_000);
    assert.equal(verifySiteHtml(esHtml, 'es', 12_840_000), 12_840_000);

    // Drift between the two pages fails closed in --check.
    writeFileSync(join(siteDir, 'es', 'index.html'), renderSiteHtml(esHtml, 11_551_612, 'es'));
    assert.throws(() => runCli(['--check', '--site-dir', siteDir], dir));

    // Syncing from a real DMG file restores parity.
    const dmgPath = join(dir, 'Secreteo-2.1.0.dmg');
    writeFileSync(dmgPath, Buffer.alloc(13_421_772));
    const dmgSync = runCli(['--dmg', dmgPath, '--site-dir', siteDir], dir);
    assert.equal(dmgSync.bytes, 13_421_772);
    assert.equal(dmgSync.label, '13.4 MB .dmg');
    assert.equal(runCli(['--check', '--dmg', dmgPath, '--site-dir', siteDir], dir).bytes, 13_421_772);
  });
});

test('CLI fails non-zero when given no arguments, empty appcast, or invalid bytes without editing files', () => {
  assert.notEqual(RUN_SCRIPT([]).status, 0);
  assert.notEqual(RUN_SCRIPT(['--bytes', '0']).status, 0);
  assert.notEqual(RUN_SCRIPT(['--bytes', 'invalid']).status, 0);
  withScratchSite((dir, siteDir) => {
    const beforeEn = readFileSync(join(siteDir, 'index.html'), 'utf8');
    const emptyFeed = join(dir, 'empty.xml');
    writeFileSync(emptyFeed, '');
    const res = RUN_SCRIPT(['--appcast', emptyFeed, '--site-dir', siteDir]);
    assert.notEqual(res.status, 0);
    assert.equal(readFileSync(join(siteDir, 'index.html'), 'utf8'), beforeEn);

    const emptyDmg = join(dir, 'empty.dmg');
    writeFileSync(emptyDmg, '');
    assert.notEqual(RUN_SCRIPT(['--dmg', emptyDmg, '--site-dir', siteDir]).status, 0);
  });
});
