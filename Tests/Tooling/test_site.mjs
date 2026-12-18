import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildRss } from '../../scripts/generate-rss.mjs';

const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const SCRIPT = join(ROOT, 'scripts/generate-rss.mjs');
const read = rel => readFileSync(join(ROOT, rel), 'utf8');

function withScratch(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-rss-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const appcast = (...versions) => versions
  .map(version => `<item><sparkle:shortVersionString>${version}</sparkle:shortVersionString><enclosure length="1"/></item>`).join('');
const titles = rss => [...rss.matchAll(/<item>\n      <title>Secreteo (\S+)<\/title>/g)].map(match => match[1]);

test('the feed has one item per CHANGELOG section up to the latest release, newest first', () => {
  const changelog = read('CHANGELOG.md');
  const versions = [...changelog.matchAll(/^## (\d+\.\d+\.\d+)$/gm)].map(match => match[1]);
  const rss = buildRss(changelog, appcast('1.0.0', versions[0]));
  assert.deepEqual(titles(rss), versions);
  assert.ok(rss.includes(`<guid isPermaLink="true">https://github.com/johnny4young/secreteo/releases/tag/v${versions[0]}</guid>`));
  assert.doesNotMatch(rss, /Unreleased/);
});

test('a section prepared before its release stays out of the feed', () => {
  const changelog = '## Unreleased\n\n## 1.6.0\n\n- Next\n\n## 1.5.0\n\n- Now\n\n## 1.4.0\n\n- Before\n';
  assert.deepEqual(titles(buildRss(changelog, appcast('1.4.0', '1.5.0'))), ['1.5.0', '1.4.0']);
  assert.throws(() => buildRss(changelog, appcast('1.7.0')), /no section for 1\.7\.0/);
  assert.throws(() => buildRss(changelog, ''), /no released version/);
});

test('anything the feed would silently drop fails instead', () => {
  for (const [changelog, error] of [
    ['## 1.6.0 - 2027-01-10\n\n- New\n', /unexpected changelog heading/],
    ['## v1.6.0\n\n- New\n', /unexpected changelog heading/],
    ['## 1.6.0\n\n* Star\n', /not a "- " entry/],
    ['## 1.6.0\n\n- One\n  continued\n', /not a "- " entry/],
    ['## 1.6.0\n\n## 1.5.0\n\n- Now\n', /1\.6\.0 has no entries/],
  ]) {
    assert.throws(() => buildRss(changelog, appcast('1.6.0')), error, changelog);
  }
});

test('entries keep code, bold and links, escaped once for the description', () => {
  const rss = buildRss('## Unreleased\n\n- Hidden\n\n## 2.0.0\n\n- Fix `a < b` & **bold** in [docs](https://secreteo.app/?a=1&b=2)\n', appcast('2.0.0'));
  assert.ok(rss.includes(
    '<description>&lt;ul&gt;&lt;li&gt;Fix &lt;code&gt;a &amp;lt; b&lt;/code&gt; &amp;amp; &lt;strong&gt;bold&lt;/strong&gt; in '
    + '&lt;a href=&quot;https://secreteo.app/?a=1&amp;amp;b=2&quot;&gt;docs&lt;/a&gt;&lt;/li&gt;&lt;/ul&gt;</description>',
  ));
  assert.doesNotMatch(rss, /Hidden/);
});

test('the CLI writes the feed, and fails without writing when nothing is released', () => withScratch(dir => {
  const output = join(dir, 'rss.xml');
  const feed = join(dir, 'appcast.xml');
  const changelog = read('CHANGELOG.md');
  writeFileSync(feed, appcast(/^## (\d+\.\d+\.\d+)$/m.exec(changelog)[1]));
  const ok = spawnSync(process.execPath, [SCRIPT, feed, join(ROOT, 'CHANGELOG.md'), output], { encoding: 'utf8' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(readFileSync(output, 'utf8'), buildRss(changelog, readFileSync(feed, 'utf8')));
  rmSync(output);

  for (const [name, content] of [['empty', ''], ['unreleased', '## Unreleased\n\n- Pending\n']]) {
    const input = join(dir, `${name}.md`);
    writeFileSync(input, content);
    const result = spawnSync(process.execPath, [SCRIPT, feed, input, output], { encoding: 'utf8' });
    assert.equal(result.status, 1, name);
    assert.match(result.stderr, /no section for/, name);
    assert.equal(existsSync(output), false, name);
  }
  assert.equal(spawnSync(process.execPath, [SCRIPT], { encoding: 'utf8' }).status, 1);
}));

test('both pages advertise the feed and keep the signup hidden with no third-party script', () => {
  for (const page of ['site/index.html', 'site/es/index.html']) {
    const html = read(page);
    assert.match(html, /<link rel="alternate" type="application\/rss\+xml" title="[^"]+" href="\/rss\.xml">/, page);
    if (page.includes('/es/')) assert.match(html, /title="[^"]*\(en inglés\)" href="\/rss\.xml"/, page);
    assert.match(html, /<li><a href="\/rss\.xml">RSS<\/a><\/li>/, page);
    assert.match(html, /<div class="updates" data-updates hidden>/, page);
    assert.match(html, /data-turnstile-site-key="__TURNSTILE_SITE_KEY__"/, page);
    assert.match(html, /data-form-status[^>]+data-ok="[^"]+" data-verify="[^"]+" data-error="[^"]+"/, page);
    assert.doesNotMatch(html, /<script[^>]+src="https?:/, page);
  }
});
