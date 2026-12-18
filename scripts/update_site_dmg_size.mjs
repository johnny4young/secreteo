#!/usr/bin/env node
// Usage: update_site_dmg_size.mjs <appcast.xml> [site-dir]
// Writes the newest release's .dmg size into every [data-dmg-size] element of both landing pages.
import { readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ITEM = /<item\b[^>]*>([\s\S]*?)<\/item>/g;
const VERSION = /<sparkle:shortVersionString>\s*(\d+(?:\.\d+)*)\s*<\/sparkle:shortVersionString>/;
const LENGTH = /<enclosure\b[^>]*?\blength="([^"]*)"/;
const LABEL = /(<span[^>]*\bdata-dmg-size\b[^>]*>)[^<]*(<\/span>)/g;

export const compareVersions = (a, b) => a.reduce((diff, part, i) => diff || part - (b[i] ?? 0), 0) || a.length - b.length;

// The newest published release in the appcast, its version as numbers.
export function newestRelease(xml) {
  const items = [...xml.matchAll(ITEM)].map(([, body]) => ({
    version: VERSION.exec(body)?.[1].split('.').map(Number),
    length: LENGTH.exec(body)?.[1],
  }));
  return items.filter(item => item.version).sort((a, b) => compareVersions(b.version, a.version))[0];
}

export function newestDmgBytes(xml) {
  const newest = newestRelease(xml);
  if (!newest || !/^[1-9]\d*$/.test(newest.length ?? '')) {
    throw new Error('the appcast has no item with a positive enclosure length');
  }
  return Number(newest.length);
}

export function dmgLabel(bytes) {
  return `${(bytes / 1e6).toFixed(1)} MB .dmg`;
}

export function updateSite(xml, siteDir) {
  const label = dmgLabel(newestDmgBytes(xml));
  const pages = [join(siteDir, 'index.html'), join(siteDir, 'es', 'index.html')];
  const updated = pages.map(page => {
    let count = 0;
    const html = readFileSync(page, 'utf8').replace(LABEL, (_, open, close) => { count++; return `${open}${label}${close}`; });
    if (count === 0) throw new Error(`${page} has no [data-dmg-size] element`);
    return html;
  });
  pages.forEach((page, i) => writeFileSync(page, updated[i]));
  return label;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    const [feed, siteDir = join(fileURLToPath(new URL('..', import.meta.url)), 'site')] = process.argv.slice(2);
    if (!feed) throw new Error('Usage: update_site_dmg_size.mjs <appcast.xml> [site-dir]');
    console.log(`Site .dmg size: ${updateSite(readFileSync(feed, 'utf8'), resolve(siteDir))}`);
  } catch (error) {
    console.error(`error: ${error.message}`);
    process.exitCode = 1;
  }
}
