#!/usr/bin/env node
// Usage: generate-rss.mjs <appcast.xml> [CHANGELOG.md] [site/rss.xml]
// Writes one RSS item per CHANGELOG section the appcast has released; Pages runs it on deploy, so the feed is never committed.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compareVersions, newestRelease } from './update_site_dmg_size.mjs';

const REPO = 'https://github.com/johnny4young/secreteo';

export const escapeXml = value => String(value)
  .replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

const INLINE = /`([^`]+)`|\*\*([^*]+)\*\*|\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g;
const inlineHtml = text => {
  let html = '';
  let last = 0;
  for (const match of text.matchAll(INLINE)) {
    const [whole, code, bold, label, href] = match;
    html += escapeXml(text.slice(last, match.index));
    if (code) html += `<code>${escapeXml(code)}</code>`;
    else if (bold) html += `<strong>${escapeXml(bold)}</strong>`;
    else html += `<a href="${escapeXml(href)}">${escapeXml(label)}</a>`;
    last = match.index + whole.length;
  }
  return html + escapeXml(text.slice(last));
};

// Fails loudly on anything the release gate would accept but the feed would drop.
export function parseChangelog(markdown) {
  const releases = [];
  let current = null;
  for (const line of markdown.split(/\r?\n/)) {
    if (line.startsWith('## ')) {
      const version = /^## (\d+\.\d+\.\d+)$/.exec(line.trimEnd())?.[1];
      if (!version && line.trim() !== '## Unreleased') throw new Error(`unexpected changelog heading: ${line}`);
      current = version ? { version, bullets: [] } : null;
      if (current) releases.push(current);
    } else if (current && line.trim()) {
      if (!line.startsWith('- ')) throw new Error(`${current.version} has a line that is not a "- " entry: ${line}`);
      current.bullets.push(line.slice(2).trim());
    }
  }
  const empty = releases.find(release => release.bullets.length === 0);
  if (empty) throw new Error(`${empty.version} has no entries`);
  return releases;
}

export function buildRss(markdown, appcast) {
  const latest = newestRelease(appcast)?.version;
  if (!latest) throw new Error('the appcast has no released version');
  const releases = parseChangelog(markdown)
    .filter(({ version }) => compareVersions(version.split('.').map(Number), latest) <= 0);
  if (releases[0]?.version !== latest.join('.')) throw new Error(`the changelog has no section for ${latest.join('.')}`);
  const items = releases.map(({ version, bullets }) => {
    const link = `${REPO}/releases/tag/v${version}`;
    const description = `<ul>${bullets.map(bullet => `<li>${inlineHtml(bullet)}</li>`).join('')}</ul>`;
    return [
      '    <item>',
      `      <title>Secreteo ${version}</title>`,
      `      <link>${link}</link>`,
      `      <guid isPermaLink="true">${link}</guid>`,
      `      <description>${escapeXml(description)}</description>`,
      '    </item>',
    ].join('\n');
  });
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">',
    '  <channel>',
    '    <title>Secreteo Releases</title>',
    '    <link>https://secreteo.app/</link>',
    '    <description>Release notes for Secreteo, private on-device dictation for macOS.</description>',
    '    <language>en</language>',
    '    <atom:link href="https://secreteo.app/rss.xml" rel="self" type="application/rss+xml" />',
    ...items,
    '  </channel>',
    '</rss>',
    '',
  ].join('\n');
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const root = fileURLToPath(new URL('..', import.meta.url));
  const [appcast, input = join(root, 'CHANGELOG.md'), output = join(root, 'site', 'rss.xml')] = process.argv.slice(2);
  try {
    if (!appcast) throw new Error('Usage: generate-rss.mjs <appcast.xml> [CHANGELOG.md] [site/rss.xml]');
    writeFileSync(output, buildRss(readFileSync(input, 'utf8'), readFileSync(appcast, 'utf8')));
    console.log(`RSS feed: ${output}`);
  } catch (error) {
    console.error(`error: ${error.message}`);
    process.exitCode = 1;
  }
}
