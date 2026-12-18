import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildRss, escapeXml, parseChangelog } from '../../scripts/generate-rss.mjs';
import {
  buildSubscribePayload,
  classifySubscribeResponse,
  isConfiguredSiteKey,
  isValidEmail,
  resolveLang,
} from '../../site/site.js';

const repoRoot = fileURLToPath(new URL('../..', import.meta.url));
const readRepo = rel => readFileSync(join(repoRoot, rel), 'utf8');

test('site/rss.xml matches CHANGELOG.md and is valid RSS 2.0', () => {
  const changelog = readRepo('CHANGELOG.md');
  const rss = readRepo('site/rss.xml');
  const expected = buildRss(changelog);

  assert.equal(rss, expected, 'site/rss.xml is out of sync with CHANGELOG.md; run node scripts/generate-rss.mjs');
  assert.match(rss, /^<\?xml version="1\.0" encoding="UTF-8"\?>/);
  assert.match(rss, /<rss version="2\.0" xmlns:atom="http:\/\/www\.w3\.org\/2005\/Atom">/);
  assert.match(rss, /<atom:link href="https:\/\/secreteo\.app\/rss\.xml" rel="self" type="application\/rss\+xml" \/>/);
  assert.doesNotMatch(rss, /Unreleased/i);

  const releases = parseChangelog(changelog);
  assert.ok(releases.length >= 5, 'expected multiple historical releases');
  for (const release of releases) {
    assert.ok(rss.includes(`<title>Secreteo ${release.version}</title>`), `missing ${release.version}`);
    assert.ok(
      rss.includes(`<link>https://github.com/johnny4young/secreteo/releases/tag/v${release.version}</link>`),
      `missing tag link for ${release.version}`,
    );
  }
});

test('generate-rss escapes XML, formats inline markdown safely, and supports dated headings', () => {
  const sample = [
    '# Changelog',
    '',
    '## Unreleased',
    '',
    '- Should never appear',
    '',
    '## 2.0.0 - 2026-06-01',
    '',
    '- Fix `a < b & c > d` with **bold** & "quotes" and [docs](https://secreteo.app/?a=1&b=2) and [bad](javascript:alert(1)).',
    '',
  ].join('\n');

  const xml = buildRss(sample);
  assert.doesNotMatch(xml, /Should never appear/);
  assert.ok(xml.includes('<pubDate>Mon, 01 Jun 2026 00:00:00 GMT</pubDate>'));
  assert.ok(xml.includes('&lt;code&gt;a &amp;lt; b &amp;amp; c &amp;gt; d&lt;/code&gt;'));
  assert.ok(xml.includes('&lt;strong&gt;bold&lt;/strong&gt;'));
  assert.ok(xml.includes('&lt;a href=&quot;https://secreteo.app/?a=1&amp;amp;b=2&quot;&gt;docs&lt;/a&gt;'));
  assert.doesNotMatch(xml, /href=(?:&quot;|")javascript:/i);
  assert.ok(xml.includes('[bad](javascript:alert(1))'));
  assert.equal(escapeXml('a&b<c>"d\'e\u0000'), 'a&amp;b&lt;c&gt;&quot;d&apos;e');
});

test('generate-rss CLI fails non-zero and writes no output on empty or unreleased-only changelogs', () => {
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-rss-empty-'));
  try {
    const cases = [
      ['empty.md', ''],
      ['unreleased.md', '# Changelog\n\n## Unreleased\n\n- Pending item\n'],
      ['empty-version.md', '# Changelog\n\n## 1.6.0\n\n'],
    ];
    for (const [name, content] of cases) {
      const inputPath = join(dir, name);
      const outputPath = join(dir, `${name}.xml`);
      writeFileSync(inputPath, content, 'utf8');

      const result = spawnSync(
        process.execPath,
        [join(repoRoot, 'scripts/generate-rss.mjs'), '--input', inputPath, '--output', outputPath],
        { encoding: 'utf8' },
      );

      assert.notEqual(result.status, 0, `${name} must fail non-zero`);
      assert.match(result.stderr, /No release entries found/i);
      assert.equal(existsSync(outputPath), false, `${name} must not write an empty RSS file`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('both EN and ES site pages expose RSS autodiscovery, footer link, and privacy-first signup form', () => {
  const pages = [
    {
      path: 'site/index.html',
      lang: 'en',
      checkbox: 'Also notify me when new apps launch',
      submit: 'Subscribe',
    },
    {
      path: 'site/es/index.html',
      lang: 'es',
      checkbox: 'También avísame cuando lance nuevas apps',
      submit: 'Suscribirme',
    },
  ];

  for (const page of pages) {
    const html = readRepo(page.path);
    assert.match(html, new RegExp(`<html lang="${page.lang}">`), page.path);
    assert.match(html, /<link rel="alternate" type="application\/rss\+xml"[^>]+href="\/rss\.xml">/, page.path);
    assert.match(html, /<li><a href="\/rss\.xml">RSS<\/a><\/li>/, page.path);
    assert.match(html, /action="https:\/\/updates\.johnny4young\.dev\/api\/subscribe"/, page.path);
    assert.match(html, /data-subscribe-form/, page.path);
    assert.match(html, /data-product="secreteo"/, page.path);
    assert.match(html, /data-source="site"/, page.path);
    assert.match(html, /data-turnstile-site-key="__TURNSTILE_SITE_KEY__"/, page.path);
    assert.match(html, /<input[^>]+id="updates-email"[^>]+type="email"[^>]+name="email"[^>]+autocomplete="email"/, page.path);
    assert.match(html, /<label[^>]+for="updates-email"/, page.path);
    assert.match(html, /<input[^>]+id="updates-cross-promo"[^>]+type="checkbox"[^>]+name="crossPromo"/, page.path);
    assert.ok(html.includes(page.checkbox), `${page.path} missing checkbox copy`);
    assert.ok(html.includes(`type="submit">${page.submit}</button>`), `${page.path} missing submit label`);
    assert.match(html, /data-form-status[^>]+aria-live="polite"/, page.path);
    assert.match(html, /data-turnstile-slot hidden/, page.path);
    assert.doesNotMatch(html, /challenges\.cloudflare\.com\/turnstile/, `${page.path} must not eagerly load Turnstile`);
  }
});

test('site.js subscription helpers validate inputs, gate Turnstile keys, and classify responses', () => {
  assert.equal(resolveLang('en'), 'en');
  assert.equal(resolveLang('es'), 'es');
  assert.equal(resolveLang('es-CO'), 'es');
  assert.equal(resolveLang(''), 'en');

  assert.equal(isConfiguredSiteKey(''), false);
  assert.equal(isConfiguredSiteKey('   '), false);
  assert.equal(isConfiguredSiteKey('__TURNSTILE_SITE_KEY__'), false);
  assert.equal(isConfiguredSiteKey('0x4AAAAAAAexample'), true);

  assert.equal(isValidEmail('ada@example.com'), true);
  assert.equal(isValidEmail('  ada+news@sub.example.org  '), true);
  assert.equal(isValidEmail(''), false);
  assert.equal(isValidEmail('ada@local'), false);
  assert.equal(isValidEmail('bad email@example.com'), false);

  assert.deepEqual(
    buildSubscribePayload({
      email: '  ada@example.com ',
      lang: 'es-MX',
      crossPromo: true,
      turnstileToken: 'tok_123',
    }),
    {
      email: 'ada@example.com',
      product: 'secreteo',
      lang: 'es',
      crossPromo: true,
      source: 'site',
      turnstileToken: 'tok_123',
    },
  );

  for (const lang of ['en', 'es']) {
    const ok = classifySubscribeResponse(200, { ok: true }, lang);
    assert.equal(ok.state, 'ok');
    assert.equal(ok.resetForm, true);

    const already = classifySubscribeResponse(200, { status: 'already_subscribed' }, lang);
    assert.equal(already.state, 'ok');
    assert.notEqual(already.text, ok.text);

    const rate = classifySubscribeResponse(429, {}, lang);
    assert.equal(rate.state, 'error');
    assert.equal(rate.resetForm, false);

    const bad = classifySubscribeResponse(400, {}, lang);
    assert.equal(bad.state, 'error');
    assert.notEqual(bad.text, rate.text);

    const srv = classifySubscribeResponse(503, null, lang);
    assert.equal(srv.state, 'error');
    assert.equal(srv.withRssLink, true);
  }
});

test('pages workflow regenerates RSS and injects PUBLIC_TURNSTILE_SITE_KEY into both HTML pages', () => {
  const workflow = readRepo('.github/workflows/pages.yml');
  assert.match(workflow, /- "CHANGELOG\.md"/);
  assert.match(workflow, /- "scripts\/generate-rss\.mjs"/);
  assert.match(workflow, /node scripts\/generate-rss\.mjs/);
  assert.match(workflow, /vars\.PUBLIC_TURNSTILE_SITE_KEY/);
  assert.ok(workflow.includes('site/index.html'));
  assert.ok(workflow.includes('site/es/index.html'));
});
