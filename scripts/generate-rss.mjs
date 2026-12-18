#!/usr/bin/env node
// Usage: generate-rss.mjs [CHANGELOG.md] [site/rss.xml]
// Writes one RSS item per released CHANGELOG section; Pages runs it on deploy, so the feed is never committed.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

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

export function parseChangelog(markdown) {
  const releases = [];
  let current = null;
  for (const line of markdown.split(/\r?\n/)) {
    const heading = /^## (\d+\.\d+\.\d+)\s*$/.exec(line);
    if (heading || line.startsWith('## ')) {
      current = heading ? { version: heading[1], bullets: [] } : null;
      if (current) releases.push(current);
    } else if (current && line.startsWith('- ')) {
      current.bullets.push(line.slice(2).trim());
    }
  }
  return releases.filter(release => release.bullets.length > 0);
}

export function buildRss(markdown) {
  const releases = parseChangelog(markdown);
  if (releases.length === 0) throw new Error('the changelog has no released section with entries');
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
  const [input = join(root, 'CHANGELOG.md'), output = join(root, 'site', 'rss.xml')] = process.argv.slice(2);
  try {
    writeFileSync(output, buildRss(readFileSync(input, 'utf8')));
    console.log(`RSS feed: ${output}`);
  } catch (error) {
    console.error(`error: ${error.message}`);
    process.exitCode = 1;
  }
}
