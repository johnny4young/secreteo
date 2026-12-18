#!/usr/bin/env node
import { mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const SITE_URL = 'https://secreteo.app/';
const FEED_URL = 'https://secreteo.app/rss.xml';
const REPO_URL = 'https://github.com/johnny4young/secreteo';
const CHANNEL_TITLE = 'Secreteo Releases';
const CHANNEL_DESCRIPTION = 'Release notes for Secreteo, private on-device dictation for macOS.';

// Strip XML 1.0 illegal control characters before escaping.
const ILLEGAL_XML_CHARS = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g;

export function escapeXml(value) {
  return String(value)
    .replace(ILLEGAL_XML_CHARS, '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function formatInlineHtml(text) {
  const tokens = [];
  const pattern = /(`[^`]+`|\*\*[^*]+\*\*|\[([^\]]+)\]\((https?:\/\/[^\s)]+)\))/g;
  let lastIndex = 0;
  let match;

  while ((match = pattern.exec(text)) !== null) {
    if (match.index > lastIndex) {
      tokens.push(escapeXml(text.slice(lastIndex, match.index)));
    }
    const token = match[0];
    if (token.startsWith('`')) {
      tokens.push(`<code>${escapeXml(token.slice(1, -1))}</code>`);
    } else if (token.startsWith('**')) {
      tokens.push(`<strong>${escapeXml(token.slice(2, -2))}</strong>`);
    } else {
      const label = escapeXml(match[2]);
      const href = escapeXml(match[3]);
      tokens.push(`<a href="${href}">${label}</a>`);
    }
    lastIndex = pattern.lastIndex;
  }

  if (lastIndex < text.length) {
    tokens.push(escapeXml(text.slice(lastIndex)));
  }
  return tokens.join('');
}

export function renderDescriptionHtml(bullets) {
  const items = bullets.map(line => `<li>${formatInlineHtml(line)}</li>`).join('');
  return `<ul>${items}</ul>`;
}

function parseReleaseHeading(rawHeading) {
  const cleaned = rawHeading.trim();
  if (/^\[?unreleased\]?(?:\s|$)/i.test(cleaned)) return null;

  const versionMatch = /^\[?v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)\]?(?:\s*[-–—]\s*(\d{4}-\d{2}-\d{2}))?/.exec(cleaned);
  if (!versionMatch) return null;

  const version = versionMatch[1];
  let pubDate = null;
  if (versionMatch[2]) {
    const parsed = new Date(`${versionMatch[2]}T00:00:00Z`);
    if (!Number.isNaN(parsed.getTime())) {
      pubDate = parsed.toUTCString();
    }
  }
  return { version, pubDate };
}

export function parseChangelog(markdown) {
  const lines = String(markdown).split(/\r?\n/);
  const releases = [];
  let current = null;

  const flush = () => {
    if (!current) return;
    if (current.bullets.length > 0) {
      releases.push(current);
    }
    current = null;
  };

  for (const line of lines) {
    const headingMatch = /^##\s+(.+?)\s*$/.exec(line);
    if (headingMatch) {
      flush();
      const parsed = parseReleaseHeading(headingMatch[1]);
      if (parsed) {
        current = { ...parsed, bullets: [] };
      }
      continue;
    }

    if (!current) continue;

    const bulletMatch = /^\s*[-*]\s+(.+?)\s*$/.exec(line);
    if (bulletMatch) {
      current.bullets.push(bulletMatch[1]);
    } else if (current.bullets.length > 0 && /^\s+\S/.test(line)) {
      current.bullets[current.bullets.length - 1] += ` ${line.trim()}`;
    }
  }

  flush();
  return releases;
}

export function buildRss(markdown) {
  const releases = parseChangelog(markdown);
  if (releases.length === 0) {
    throw new Error('No release entries found in changelog; refusing to write an empty RSS feed.');
  }

  const itemsXml = releases.map(release => {
    const link = `${REPO_URL}/releases/tag/v${release.version}`;
    const description = renderDescriptionHtml(release.bullets);
    const lines = [
      '    <item>',
      `      <title>${escapeXml(`Secreteo ${release.version}`)}</title>`,
      `      <link>${escapeXml(link)}</link>`,
      `      <guid isPermaLink="true">${escapeXml(link)}</guid>`,
    ];
    if (release.pubDate) {
      lines.push(`      <pubDate>${escapeXml(release.pubDate)}</pubDate>`);
    }
    lines.push(`      <description>${escapeXml(description)}</description>`);
    lines.push('    </item>');
    return lines.join('\n');
  }).join('\n');

  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">',
    '  <channel>',
    `    <title>${escapeXml(CHANNEL_TITLE)}</title>`,
    `    <link>${escapeXml(SITE_URL)}</link>`,
    `    <description>${escapeXml(CHANNEL_DESCRIPTION)}</description>`,
    '    <language>en</language>',
    `    <atom:link href="${escapeXml(FEED_URL)}" rel="self" type="application/rss+xml" />`,
    itemsXml,
    '  </channel>',
    '</rss>',
    '',
  ].join('\n');
}

export function generateRss({ inputPath, outputPath }) {
  const markdown = readFileSync(inputPath, 'utf8');
  const xml = buildRss(markdown);
  mkdirSync(dirname(outputPath), { recursive: true });
  writeFileSync(outputPath, xml, 'utf8');
  return xml;
}

function parseCliArgs(argv, repoRoot) {
  let inputPath = resolve(repoRoot, 'CHANGELOG.md');
  let outputPath = resolve(repoRoot, 'site/rss.xml');

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--input' && argv[i + 1]) {
      inputPath = resolve(argv[++i]);
    } else if (arg === '--output' && argv[i + 1]) {
      outputPath = resolve(argv[++i]);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return { inputPath, outputPath };
}

function isMain() {
  const entry = process.argv[1];
  if (!entry || entry === '-') return false;
  try {
    return realpathSync(entry) === fileURLToPath(import.meta.url);
  } catch {
    return false;
  }
}

if (isMain()) {
  const repoRoot = fileURLToPath(new URL('..', import.meta.url));
  try {
    const options = parseCliArgs(process.argv.slice(2), repoRoot);
    generateRss(options);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
