import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { compareVersions } from '../../scripts/update_site_dmg_size.mjs';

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

// Download links serve the latest release, so its minimum is the true one, not the one on main.
// The number is how many times each file must state it.
const COPIES = { 'README.md': 1, 'site/index.html': 2, 'site/es/index.html': 2 };

const CLAIM = /macOS ([1-9]\d*(?:\.\d+)*)(?: \([^)]+\))? (?:or later|o posterior)/g;

// compareVersions puts 15.0 after 15, so trailing zeros go first.
const parts = version => version.replace(/(?:\.0+)+$/, '').split('.').map(Number);
const byVersion = (a, b) => compareVersions(parts(a), parts(b));

function setting(projectYml, name) {
  const value = new RegExp(`^\\s*${name}:\\s*"?([1-9]\\d*(?:\\.\\d+)*)"?\\s*$`, 'm').exec(projectYml)?.[1];
  if (!value) throw new Error(`project.yml has no numeric ${name}`);
  return value;
}

function expectedMinimum(workingYml, tags, showAtTag) {
  if (tags.length === 0) throw new Error('no v* tags here; run git fetch --tags');
  const tag = `v${setting(workingYml, 'MARKETING_VERSION')}`;
  if (tags.includes(tag)) return { minimum: setting(showAtTag(tag), 'LSMinimumSystemVersion'), source: tag };
  return {
    minimum: setting(workingYml, 'LSMinimumSystemVersion'),
    source: `project.yml: ${tag} has no tag here, so it counts as a release in preparation; if it is already released, run git fetch --tags`,
  };
}

// Only the lowest claim is the app's minimum: single features may require a later macOS.
function minimumProblems(copies, minimum) {
  return Object.entries(COPIES).flatMap(([file, needed]) => {
    const claims = [...copies[file].matchAll(CLAIM)].map(match => match[1]).sort(byVersion);
    const isMinimum = claim => byVersion(claim, minimum) === 0;
    if (claims.slice(0, needed).filter(isMinimum).length === needed) return [];
    return [`${file}: states macOS ${claims.join(', ') || '(none)'}, expected ${minimum} at least ${needed}x`];
  });
}

const yml = (version, minimum) => `    MARKETING_VERSION: "${version}"\n        LSMinimumSystemVersion: "${minimum}"\n`;
const copy = (claim, count, later) => `${`<p>For macOS ${claim} ${later}.</p>\n`.repeat(count)}Apple Speech requires macOS 26 ${later}.`;
const copies = (readme, en = readme, es = en) => ({
  'README.md': copy(readme, 1, 'or later'),
  'site/index.html': copy(en, 2, 'or later'),
  'site/es/index.html': copy(es, 2, 'o posterior'),
});
const wrongFiles = (texts, minimum) => minimumProblems(texts, minimum).map(problem => problem.split(':')[0]);

test('README and both landing pages state the minimum macOS of the published release', () => {
  const git = (...args) => execFileSync('git', args, { cwd: ROOT, encoding: 'utf8' });
  const tags = git('tag', '--list', 'v*').split('\n').filter(Boolean);
  const { minimum, source } = expectedMinimum(
    readFileSync(join(ROOT, 'project.yml'), 'utf8'), tags, tag => git('show', `${tag}:project.yml`));
  const texts = Object.fromEntries(Object.keys(COPIES).map(file => [file, readFileSync(join(ROOT, file), 'utf8')]));
  const problems = minimumProblems(texts, minimum);
  assert.deepEqual(problems, [], `${problems.join('\n')}\nThe minimum comes from ${source}`);
});

test('every file that states another minimum is reported', () => {
  const all = Object.keys(COPIES);
  assert.deepEqual(wrongFiles(copies('15 (Sequoia)'), '15.0'), []);
  assert.deepEqual(wrongFiles(copies('15 (Sequoia)'), '26.0'), all);
  assert.deepEqual(wrongFiles(copies('15 (Sequoia)'), '14.0'), all);
  assert.deepEqual(wrongFiles(copies('26', '15'), '15.0'), ['README.md']);
  assert.deepEqual(wrongFiles(copies('15', '26', '15'), '15.0'), ['site/index.html']);
  assert.deepEqual(wrongFiles(copies('15', '15', '26'), '15.0'), ['site/es/index.html']);
});

test('a missing or half-updated claim is reported', () => {
  const texts = copies('15');
  assert.deepEqual(wrongFiles({ ...texts, 'README.md': 'No requirements' }, '15.0'), ['README.md']);
  assert.deepEqual(wrongFiles({ ...texts, 'README.md': copy('15', 0, 'or later') }, '15.0'), ['README.md']);
  const half = texts['site/index.html'].replace('macOS 15', 'macOS 14');
  assert.deepEqual(wrongFiles({ ...texts, 'site/index.html': half }, '15.0'), ['site/index.html']);
  assert.deepEqual(wrongFiles({ ...copies('14'), 'site/index.html': half }, '14.0'), ['site/index.html']);
});

test('trailing zeros do not matter and minor versions do', () => {
  assert.deepEqual(wrongFiles(copies('15.4'), '15.4'), []);
  assert.deepEqual(wrongFiles(copies('26'), '26.0'), []);
  assert.deepEqual(wrongFiles(copies('15'), '15.4'), Object.keys(COPIES));
});

test('the published minimum comes from the version tag until a preparation raises the version', () => {
  const show = tag => ({ 'v1.5.0': yml('1.5.0', '26.0'), 'v1.6.0': yml('1.6.0', '15.0') })[tag];
  const expected = (working, tags = ['v1.5.0', 'v1.6.0']) => expectedMinimum(working, tags, show);
  assert.deepEqual(expected(yml('1.6.0', '15.0')), { minimum: '15.0', source: 'v1.6.0' });
  // Changed mid-cycle, then prepared, then withdrawn with the preparation reverted.
  assert.equal(expected(yml('1.6.0', '14.0')).minimum, '15.0');
  const prepared = expected(yml('1.7.0', '14.0'));
  assert.equal(prepared.minimum, '14.0');
  assert.match(prepared.source, /v1\.7\.0 has no tag here.*git fetch --tags/);
  assert.equal(expected(yml('1.5.0', '15.0'), ['v1.5.0']).minimum, '26.0');
});

test('an unreadable version, minimum or tag list fails', () => {
  const read = (working, tags = ['v1.6.0']) => () => expectedMinimum(working, tags, () => '');
  assert.throws(read(yml('1.6.0', '15.0'), []), /git fetch --tags/);
  assert.throws(read(yml('1.6.0', '15.0')), /LSMinimumSystemVersion/);
  assert.throws(read(yml('1.7.0', '$(MINIMUM)')), /LSMinimumSystemVersion/);
  assert.throws(read(yml('', '15.0')), /MARKETING_VERSION/);
});
