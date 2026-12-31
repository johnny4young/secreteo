import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import { buildRss } from '../../scripts/generate-rss.mjs';

const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const SCRIPT = join(ROOT, 'scripts/generate-rss.mjs');
const read = rel => readFileSync(join(ROOT, rel), 'utf8');
const ORIGIN = 'https://secreteo.app';
const pages = readdirSync(join(ROOT, 'site'), { recursive: true }).filter(rel => rel.endsWith('.html')).map(rel => `site/${rel}`);
const urlOf = page => new URL(page.replace(/^site\//, '/').replace(/index\.html$/, ''), ORIGIN);
const fileOf = url => `site${url.pathname}${url.pathname.endsWith('/') ? 'index.html' : ''}`;
const langOf = html => /<html lang="([^"]+)"/.exec(html)?.[1];
const formHosts = html => [...html.matchAll(/<form\b[^>]*\baction="([^"]+)"/g)].map(match => new URL(match[1]).host);

// What each notice must say: every value the visitor gives, and when Turnstile loads.
const NOTICE = {
  en: ['your email', "this page's language", 'your new-apps choice', 'a bot-check code', 'The first character you enter loads'],
  es: ['tu correo', 'el idioma de esta página', 'tu elección sobre nuevas apps', 'el código de un control antibots', 'El primer carácter que ingresas carga'],
};
const FIRST_CHARACTER = {
  en: 'The first character you enter in the email field loads Turnstile',
  es: 'El primer carácter que ingresas en el campo de correo carga Turnstile',
};

// Runs site.js with only the page objects it uses, and records what it loads and sends.
function openForm({ lang, crossPromo }) {
  const loaded = [];
  const sent = [];
  const on = {};
  const node = () => ({ dataset: {}, addEventListener(type, run) { on[type] = run; } });
  const form = {
    ...node(), action: 'https://form.example/', dataset: { turnstileSiteKey: 'key' }, querySelector: node, closest: node, reset() {},
    elements: { email: { ...node(), value: 'a@example.com' }, crossPromo: { checked: crossPromo } },
  };
  runInNewContext(read('site/site.js'), {
    document: {
      referrer: 'https://referrer.example/', documentElement: { lang }, createElement: node,
      querySelector: selector => (selector === '[data-subscribe-form]' ? form : null),
      head: { append(script) { loaded.push(script.src); script.onload(); } },
    },
    window: { turnstile: { render: (_, options) => options.callback('token'), reset() {} } },
    matchMedia: () => ({}),
    fetch: async (url, init) => {
      sent.push(JSON.parse(JSON.stringify({ url, ...init, body: JSON.parse(init.body) })));
      return { ok: true };
    },
  });
  return { loaded, sent, on };
}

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

test('both landing pages advertise the feed and keep the signup hidden', () => {
  for (const page of ['site/index.html', 'site/es/index.html']) {
    const html = read(page);
    assert.match(html, /<link rel="alternate" type="application\/rss\+xml" title="[^"]+" href="\/rss\.xml">/, page);
    if (page.includes('/es/')) assert.match(html, /title="[^"]*\(en inglés\)" href="\/rss\.xml"/, page);
    assert.match(html, /<li><a href="\/rss\.xml">RSS<\/a><\/li>/, page);
    assert.match(html, /<div class="updates" data-updates hidden>/, page);
    assert.match(html, /data-turnstile-site-key="__TURNSTILE_SITE_KEY__"/, page);
    assert.match(html, /data-form-status[^>]+data-ok="[^"]+" data-verify="[^"]+" data-error="[^"]+"/, page);
  }
});

test('no page loads a third-party script', () => {
  assert.notEqual(pages.length, 0);
  for (const page of pages) assert.doesNotMatch(read(page), /<script[^>]+src="(?:https?:)?\/\//, page);
});

test('every form that collects an email has a notice and a privacy link', () => {
  const collecting = pages.filter(page => /<input[^>]+type="email"/.test(read(page)));
  assert.notEqual(collecting.length, 0);
  for (const page of collecting) {
    const html = read(page);
    const id = /<input(?=[^>]+type="email")[^>]+aria-describedby="([^"]+)"/.exec(html)?.[1];
    assert.ok(id, `${page}: the email field has no description`);
    const text = new RegExp(`<(\\w+)\\b[^>]* id="${id}"[^>]*>(.*?)</\\1>`, 's').exec(html)?.[2] ?? '';
    for (const words of [...formHosts(html), 'Cloudflare Turnstile', ...NOTICE[langOf(html)]]) assert.ok(text.includes(words), `${page}: the notice does not say "${words}"`);
    for (const block of [/<form\b.*?<\/form>/s, /<section id="privacy".*?<\/section>/s]) {
      assert.match(block.exec(html)?.[0] ?? '', /<a\b[^>]* href="privacy\/"/, `${page}: ${block} has no privacy link`);
    }
    const target = fileOf(new URL('privacy/', urlOf(page)));
    assert.ok(existsSync(join(ROOT, target)), `${target} does not exist`);
    assert.equal(langOf(read(target)), langOf(html), target);
  }
});

test('the form loads Turnstile on the first input, and the privacy pages list all it sends and every host', async () => {
  let body;
  for (const choice of [{ lang: 'en', crossPromo: true }, { lang: 'es', crossPromo: false }]) {
    const { loaded, sent, on } = openForm(choice);
    assert.deepEqual(loaded, [], 'something loads before the visitor enters anything');
    assert.deepEqual(Object.keys(on).sort(), ['input', 'submit'], 'the form reacts to something else: check what it loads');
    on.input();
    assert.equal(loaded.length, 1);
    await on.submit({ preventDefault() {} });
    body = { email: 'a@example.com', product: 'secreteo', ...choice, source: 'site', turnstileToken: 'token' };
    const request = { url: 'https://form.example/', method: 'POST', headers: { 'Content-Type': 'application/json' }, body };
    assert.deepEqual(sent, [request], 'the form sends something else: update both notices and both privacy pages');
  }

  const hosts = new Set([...read('site/site.js').matchAll(/https:\/\/([\w.-]+)/g)].map(match => match[1]).concat(pages.flatMap(page => formHosts(read(page)))));
  for (const page of ['site/privacy/index.html', 'site/es/privacy/index.html']) {
    const html = read(page);
    const listed = Object.fromEntries([...html.matchAll(/ data-field="([^"]+)">(?:<b>[^<]+<\/b>)?([^<]+)</g)].map(match => match.slice(1)));
    assert.deepEqual(Object.keys(listed).sort(), Object.keys(body).sort(), page);
    for (const field of ['product', 'source']) assert.equal(listed[field], body[field], `${page}: ${field}`);
    for (const host of hosts) assert.ok(html.includes(host), `${page} does not name ${host}`);
    assert.ok(html.includes(FIRST_CHARACTER[langOf(html)]), `${page} does not say when Turnstile loads`);
    for (const detail of ['hello@johnny4young.dev', 'Cloudflare D1', 'Cloudflare KV', 'Resend', '48', 'List-Unsubscribe=One-Click']) {
      assert.ok(html.includes(detail), `${page} does not document ${detail}`);
    }
  }
});

// The host answers 200 with the home page for an unknown path, so a broken link only shows here.
test('local links resolve to a file and an id', () => {
  let checked = 0;
  for (const page of pages) {
    for (const [, ref] of read(page).matchAll(/\s(?:href|src)="([^"]+)"/g)) {
      const url = new URL(ref, urlOf(page));
      if (url.origin !== ORIGIN || url.pathname === '/rss.xml') continue;
      const file = fileOf(url);
      assert.ok(existsSync(join(ROOT, file)), `${page}: ${ref} has no file`);
      if (url.hash) assert.ok(read(file).includes(` id="${url.hash.slice(1)}"`), `${page}: ${ref} has no target`);
      checked++;
    }
  }
  assert.notEqual(checked, 0);
});

test('no page loads a third-party image or media resource', () => {
  assert.notEqual(pages.length, 0);
  for (const page of pages) {
    assert.doesNotMatch(read(page), /<(?:img|source|video|audio)\b[^>]+src="(?:https?:)?\/\//i, page);
  }
});

test('README visual previews exist under site/, stay optimized, and include an above-the-fold hero', () => {
  const readme = read('README.md');
  // previews are sized <img> tags; markdown images are only the remote badges
  const extractImages = text => [...text.matchAll(/<img\b[^>]*>/g)].map(match => match[0]);
  const installAt = readme.indexOf('\n## Install');
  assert.ok(installAt > 0, 'README.md is missing ## Install');
  const aboveFold = extractImages(readme.slice(0, installAt));
  assert.ok(aboveFold.length >= 1, 'README.md needs at least one visual preview before ## Install');

  const images = extractImages(readme);
  assert.ok(images.length >= 2, `README.md needs at least 2 visual previews, found ${images.length}`);

  for (const image of images) {
    for (const attribute of ['alt', 'width', 'height']) {
      assert.match(image, new RegExp(`\\s${attribute}="[^"]+"`), `README image needs ${attribute}: ${image}`);
    }
    const src = /\ssrc="([^"]+)"/.exec(image)?.[1] ?? '';
    assert.ok(src.startsWith('site/'), `README image must be self-hosted under site/: ${src}`);
    const fullPath = join(ROOT, src);
    assert.ok(existsSync(fullPath), `README image does not exist: ${src}`);
    const size = statSync(fullPath).size;
    assert.ok(size > 0, `README image is empty: ${src}`);
    assert.ok(size <= 200 * 1024, `README image exceeds 200 KB (${size} bytes): ${src}`);
  }

  const mediaDir = join(ROOT, 'site/media');
  assert.ok(existsSync(mediaDir), 'site/media directory must exist');
  const mediaFiles = readdirSync(mediaDir, { recursive: true })
    .map(rel => join(mediaDir, rel))
    .filter(path => statSync(path).isFile());
  assert.ok(mediaFiles.length >= 2, 'site/media must contain the visual preview assets');
  const totalBytes = mediaFiles.reduce((sum, path) => sum + statSync(path).size, 0);
  assert.ok(totalBytes <= 350 * 1024, `site/media exceeds 350 KB total (${totalBytes} bytes)`);
});

test('both landing pages stay in visual demo parity (bilingual hero, Always Write pill, compact indicator, MCP)', () => {
  const { strings } = JSON.parse(read('Apps/Secreteo/Localizable.xcstrings'));
  const app = (language, key, ...values) =>
    values.reduce((text, value) => text.replace('%@', value), strings[key].localizations[language].stringUnit.value);
  const specs = [
    { page: 'site/index.html', language: 'en',
      agentNote: 'Your client receives the matching text and may send it off your Mac.' },
    { page: 'site/es/index.html', language: 'es',
      agentNote: 'Tu cliente recibe el texto que coincide y puede enviarlo fuera de tu Mac.' },
  ];
  const cardCounts = [];

  for (const { page, language, agentNote } of specs) {
    const html = read(page);
    const cards = html.match(/<article class="card">/g) ?? [];
    assert.ok(cards.length >= 6, `${page}: expected at least 6 feature cards, got ${cards.length}`);
    cardCounts.push(cards.length);

    const hero = /<div class="stage hero-stage" data-dictation>[\s\S]*?<\/section>/.exec(html)?.[0] ?? '';
    const steps = [...hero.matchAll(/<span data-step="[0-5]">([^<]+)<\/span>/g)].map(match => match[1]);
    assert.ok(steps.includes('Kubernetes'), `${page}: hero steps must include Kubernetes`);
    assert.ok(steps.includes('Deploy') && steps.includes('hoy'), `${page}: hero steps must show bilingual ES/EN words`);

    const pills = [...html.matchAll(/<div class="cap cap--pill[^"]*"[\s\S]*?<\/div>/g)].map(match => match[0]);
    // the offer only ever follows a correction, so the pill says what changed
    const offer = [
      app(language, 'Changed “%@” to “%@”.', 'cubernetis', 'Kubernetes'),
      app(language, 'Always write “%@”', 'Kubernetes'),
    ];
    assert.ok(
      pills.some(pill => offer.every(text => pill.includes(text))),
      `${page}: missing cap--pill reading ${offer.join(' + ')}`,
    );
    for (const key of ['While Dictating', 'Show Elapsed Time', 'Show a Backdrop']) {
      assert.ok(html.includes(`>${app(language, key)}<`), `${page}: missing the app's "${key}" label`);
    }

    assert.match(html, /class="[^"]*\bbead\b[^"]*"/, `${page}: missing compact indicator (.bead)`);
    assert.ok(html.includes('secreteo-mcp'), `${page}: missing secreteo-mcp showcase`);
    assert.ok(html.includes('search_dictations'), `${page}: missing search_dictations showcase`);
    assert.ok(html.includes(agentNote), `${page}: the agent card must say the client may send the text off the Mac`);
    assert.doesNotMatch(html, /local AI tools|herramientas de IA locales/i, `${page}: the AI client need not be local`);
  }

  assert.equal(cardCounts[0], cardCounts[1], 'EN and ES landing pages must have the same number of feature cards');
});

test('both landing page FAQs state local, terminal, zero-telemetry, zero-retention, MIT positioning', () => {
  const checks = [
    ['site/index.html', [/terminal/i, /no cloud.*retention/i, /no telemetry|zero telemetry/i, /\bMIT\b/, /secreteo-mcp/]],
    ['site/es/index.html', [/terminal/i, /sin retenci[oó]n de texto en la nube/i, /sin telemetr[ií]a/i, /\bMIT\b/, /secreteo-mcp/]],
  ];
  for (const [page, patterns] of checks) {
    const questions = /<section id="questions"[\s\S]*?<\/section>/.exec(read(page))?.[0] ?? '';
    const answer = /<div><h3>(?:How fast|¿Qué tan rápido)[\s\S]*?<\/p><\/div>/.exec(questions)?.[0] ?? '';
    assert.ok(answer, `${page}: missing comparison FAQ inside #questions`);
    for (const pattern of patterns) assert.match(answer, pattern, `${page}: comparison FAQ missing ${pattern}`);
  }
});
