#!/usr/bin/env node
// Syncs or verifies the .dmg download size shown in site/index.html and site/es/index.html.
import { readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const DMG_TAG_RE = /<span([^>]*\bdata-dmg-size\b[^>]*)>([^<]*)<\/span>/g;
const DMG_BYTES_ATTR_RE = /\bdata-dmg-bytes="([^"]*)"/;
const ITEM_RE = /<item\b[^>]*>([\s\S]*?)<\/item>/g;
const ENCLOSURE_RE = /<enclosure\b([^>]*?)\/?>/i;
const SHORT_VERSION_RE = /<sparkle:shortVersionString>([^<]+)<\/sparkle:shortVersionString>/;
const BUILD_VERSION_RE = /<sparkle:version>([^<]+)<\/sparkle:version>/;
const ATTR_RE = /([A-Za-z_:][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
const STRICT_UTF8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

function readUtf8(path) {
  return STRICT_UTF8.decode(readFileSync(path));
}

export function formatDmgSize(bytes) {
  if (!Number.isSafeInteger(bytes) || bytes <= 0) {
    throw new Error(`Invalid DMG byte count: ${bytes}`);
  }
  if (bytes < 1000) return `${bytes} B`;
  if (bytes < 1_000_000) return `${Math.round(bytes / 1000)} KB`;
  if (bytes < 1_000_000_000) return `${(bytes / 1_000_000).toFixed(1)} MB`;
  return `${(bytes / 1_000_000_000).toFixed(2)} GB`;
}

export function formatDmgLabel(bytes) {
  return `${formatDmgSize(bytes)} .dmg`;
}

function parsePositiveInt(raw, label) {
  if (typeof raw !== 'string' || !/^[1-9][0-9]*$/.test(raw.trim())) {
    throw new Error(`${label} must be a positive integer, got ${JSON.stringify(raw)}`);
  }
  const value = Number(raw.trim());
  if (!Number.isSafeInteger(value)) {
    throw new Error(`${label} exceeds safe integer range: ${raw}`);
  }
  return value;
}

function parseVersionKey(version) {
  const trimmed = version.trim();
  if (!/^\d+(?:\.\d+)*$/.test(trimmed)) {
    throw new Error(`Invalid semantic version in appcast: ${JSON.stringify(version)}`);
  }
  return trimmed.split('.').map(Number);
}

function compareVersions(a, b) {
  const len = Math.max(a.length, b.length);
  for (let i = 0; i < len; i++) {
    const diff = (a[i] ?? 0) - (b[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

function parseAttributes(raw) {
  const attrs = {};
  for (const match of raw.matchAll(ATTR_RE)) {
    attrs[match[1]] = match[2] ?? match[3] ?? '';
  }
  return attrs;
}

export function parseAppcastDmgBytes(xml) {
  if (typeof xml !== 'string' || !xml.trim()) {
    throw new Error('Appcast XML is empty.');
  }
  if (!/<rss\b/i.test(xml) || !/<channel\b/i.test(xml)) {
    throw new Error('Appcast XML is missing <rss>/<channel> structure.');
  }

  const candidates = [];
  for (const match of xml.matchAll(ITEM_RE)) {
    const item = match[1];
    const versionRaw = SHORT_VERSION_RE.exec(item)?.[1] ?? BUILD_VERSION_RE.exec(item)?.[1];
    if (!versionRaw) {
      throw new Error('Appcast <item> is missing sparkle:shortVersionString / sparkle:version.');
    }
    const enclosureMatch = ENCLOSURE_RE.exec(item);
    if (!enclosureMatch) {
      throw new Error(`Appcast item ${versionRaw.trim()} has no <enclosure>.`);
    }
    const attrs = parseAttributes(enclosureMatch[1]);
    if (!attrs.url || !attrs.url.trim().endsWith('.dmg')) {
      throw new Error(`Appcast item ${versionRaw.trim()} enclosure URL is not a .dmg: ${attrs.url ?? ''}`);
    }
    const bytes = parsePositiveInt(attrs.length ?? '', `Appcast enclosure length for ${versionRaw.trim()}`);
    candidates.push({
      version: versionRaw.trim(),
      versionKey: parseVersionKey(versionRaw),
      bytes,
      url: attrs.url.trim(),
    });
  }

  if (!candidates.length) {
    throw new Error('Appcast XML contains no <item> entries.');
  }
  candidates.sort((a, b) => compareVersions(b.versionKey, a.versionKey));
  const newest = candidates[0];
  return { version: newest.version, bytes: newest.bytes, url: newest.url };
}

export function renderSiteHtml(html, bytes, fileLabel = 'HTML') {
  const expectedText = formatDmgLabel(bytes);
  let count = 0;
  const updated = html.replace(DMG_TAG_RE, (_full, attrs) => {
    if (!DMG_BYTES_ATTR_RE.test(attrs)) {
      throw new Error(`${fileLabel}: [data-dmg-size] element is missing data-dmg-bytes.`);
    }
    count++;
    const nextAttrs = attrs.replace(DMG_BYTES_ATTR_RE, `data-dmg-bytes="${bytes}"`);
    return `<span${nextAttrs}>${expectedText}</span>`;
  });
  if (count < 2) {
    throw new Error(`${fileLabel}: expected at least 2 [data-dmg-size] elements, found ${count}.`);
  }
  return updated;
}

export function verifySiteHtml(html, fileLabel = 'HTML', expectedBytes = null) {
  const matches = [...html.matchAll(DMG_TAG_RE)];
  if (matches.length < 2) {
    throw new Error(`${fileLabel}: expected at least 2 [data-dmg-size] elements, found ${matches.length}.`);
  }
  const seenBytes = new Set();
  for (const match of matches) {
    const attrs = match[1];
    const text = match[2];
    const bytesAttr = DMG_BYTES_ATTR_RE.exec(attrs);
    if (!bytesAttr) {
      throw new Error(`${fileLabel}: [data-dmg-size] element is missing data-dmg-bytes.`);
    }
    const bytes = parsePositiveInt(bytesAttr[1], `${fileLabel} data-dmg-bytes`);
    const expectedText = formatDmgLabel(bytes);
    if (text !== expectedText) {
      throw new Error(`${fileLabel}: displayed ${JSON.stringify(text)}, expected ${JSON.stringify(expectedText)}.`);
    }
    seenBytes.add(bytes);
  }
  if (seenBytes.size !== 1) {
    throw new Error(`${fileLabel}: mismatched data-dmg-bytes values (${[...seenBytes].join(', ')}).`);
  }
  const [bytes] = seenBytes;
  if (expectedBytes !== null && bytes !== expectedBytes) {
    throw new Error(`${fileLabel}: carries ${bytes} bytes, expected ${expectedBytes}.`);
  }
  return bytes;
}

export function syncSiteFiles({ siteDir, bytes = null, checkOnly = false }) {
  const pages = [join(siteDir, 'index.html'), join(siteDir, 'es', 'index.html')];
  if (checkOnly) {
    const values = pages.map(page => verifySiteHtml(readUtf8(page), page, bytes));
    if (new Set(values).size !== 1) {
      throw new Error(`Landing pages disagree on DMG byte size (${values.join(' vs ')}).`);
    }
    return values[0];
  }
  if (bytes === null) {
    throw new Error('Provide --appcast, --dmg, or --bytes when updating site files.');
  }
  for (const page of pages) {
    const original = readUtf8(page);
    const updated = renderSiteHtml(original, bytes, page);
    verifySiteHtml(updated, page, bytes);
    if (updated !== original) {
      writeFileSync(page, updated, 'utf8');
    }
  }
  return bytes;
}

function parseCli(argv) {
  const options = { checkOnly: false, appcast: null, dmg: null, bytes: null, siteDir: null };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${arg}`);
      return argv[++i];
    };
    switch (arg) {
      case '--check':
        options.checkOnly = true;
        break;
      case '--appcast':
        options.appcast = next();
        break;
      case '--dmg':
        options.dmg = next();
        break;
      case '--bytes':
        options.bytes = parsePositiveInt(next(), '--bytes');
        break;
      case '--site-dir':
        options.siteDir = next();
        break;
      default:
        throw new Error(`Unknown option: ${arg}`);
    }
  }
  const sourceCount = [options.appcast, options.dmg, options.bytes].filter(v => v !== null).length;
  if (sourceCount > 1) {
    throw new Error('Specify only one of --appcast, --dmg, or --bytes.');
  }
  if (!options.checkOnly && sourceCount === 0) {
    throw new Error('Usage: update_site_dmg_size.mjs [--check] [--appcast <file> | --dmg <file> | --bytes <n>] [--site-dir <dir>]');
  }
  return options;
}

export function runCli(argv, rootDir = resolve(fileURLToPath(new URL('..', import.meta.url)))) {
  const options = parseCli(argv);
  const siteDir = resolve(rootDir, options.siteDir ?? 'site');
  let bytes = options.bytes;
  if (options.appcast !== null) {
    bytes = parseAppcastDmgBytes(readUtf8(resolve(rootDir, options.appcast))).bytes;
  } else if (options.dmg !== null) {
    const dmgPath = resolve(rootDir, options.dmg);
    const size = statSync(dmgPath).size;
    if (!Number.isSafeInteger(size) || size <= 0) {
      throw new Error(`DMG file is empty: ${dmgPath}`);
    }
    bytes = size;
  }
  const synced = syncSiteFiles({ siteDir, bytes, checkOnly: options.checkOnly });
  return { bytes: synced, label: formatDmgLabel(synced), checkOnly: options.checkOnly };
}

function isMain() {
  const entry = process.argv[1];
  if (!entry || entry === '-') return false;
  try { return realpathSync(entry) === fileURLToPath(import.meta.url); }
  catch { return false; }
}

if (isMain()) {
  try {
    const result = runCli(process.argv.slice(2));
    const verb = result.checkOnly ? 'Verified' : 'Synced';
    process.stdout.write(`${verb} site DMG size: ${result.label} (${result.bytes} bytes)\n`);
  } catch (error) {
    console.error(`error: ${error.message}`);
    process.exitCode = 1;
  }
}
