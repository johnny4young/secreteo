import assert from 'node:assert/strict';
import { test } from 'node:test';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { classify, glob, main as classifyInput } from '../../scripts/ci_changes.mjs';
import { failures } from '../../scripts/ci_gate.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const all = { code: true, update_seam: true, delivery: true, release: true };
const always = ['hygiene', 'legacy-tooling', 'lint', 'changes'];
const scoped = { unit: 'code' };
function needs(scope = {}, results = {}) {
  const payload = Object.fromEntries([...always, ...Object.keys(scoped)].map(name => [name, {
    result: Object.hasOwn(results, name) ? results[name] : 'success',
  }]));
  payload.changes.outputs = { code: 'true', delivery: 'true', release: 'true', ...scope };
  return payload;
}
const run = (script, args = [], input = '') => spawnSync(process.execPath, [`scripts/${script}.mjs`, ...args], {
  cwd: root, input, encoding: 'utf8',
});

test('docs, tooling, UI tests, and packaging metadata skip unit', () => {
  for (const path of [
    'docs/A.md', 'README.md', 'CHANGELOG.md', 'site/index.html', 'project.yml', 'Makefile',
    'Tests/Tooling/test_ci_decisions.mjs', 'Tests/SecreteoUITests/SettingsUITests.swift',
    'Tests/MacOS15Smoke/MacOS15SmokeUITests.swift', 'scripts/verify-macos-15.sh',
    'Tests/Plans/Smoke.txt', 'scripts/ci_time_report.mjs', '.github/centinela.json',
    '.github/workflows/pages.yml', '.github/workflows/nightly.yml',
  ]) {
    assert.equal(classify([path]).code, false, path);
  }
});
test('any source file, fixture, notice, app resource, or Swift CI script is code', () => {
  for (const path of [
    'Sources/AppUI/A.swift', 'THIRD-PARTY-NOTICES.md', 'Apps/Secreteo/Info.plist',
    'Apps/Secreteo/Resources/Fonts/JetBrainsMono-Regular.ttf',
    'Fixtures/DictationValidation/public-synthetic-v1.json',
    'Fixtures/DictationSearch/public-synthetic-v1.json',
    'Package.swift', 'Package.resolved', '.nvmrc',
    'scripts/run-swift-tests.sh', 'scripts/run_xctest_pool.mjs',
    'scripts/ci_swift_cache_key.mjs', 'scripts/ci_swift_source_stamps.py',
    '.github/workflows/build-cache.yml',
  ]) {
    assert.equal(classify(['docs/A.md', path]).code, true, path);
  }
});
test('update_seam tracks DictationSession, DictationOwnership, manifest, updater, and CI machinery', () => {
  for (const path of [
    'Sources/DictationSession/DictationController.swift',
    'Sources/DictationOwnership/Admission.swift',
    'Package.swift', 'Package.resolved',
    'Apps/Secreteo/SparkleUpdater.swift',
    'scripts/package-release.sh',
    '.github/workflows/ci.yml',
  ]) {
    assert.equal(classify([path]).update_seam, true, path);
  }
  for (const path of [
    'Sources/AppUI/A.swift', 'Sources/LiveSpeech/A.swift', 'Sources/DictationStore/A.swift',
    'Sources/Polish/A.swift', 'Tests/DictationSessionTests/Session/DictationControllerTests.swift',
    'docs/QUALITY.md',
  ]) {
    assert.equal(classify([path]).update_seam, false, path);
  }
});
test('every non-Swift repository path read by Swift unit tests classifies as code', () => {
  const discovered = new Set();
  const repoPathPattern = /["']((?:Apps|Fixtures|Sources)\/[^"'\n]+|THIRD-PARTY-NOTICES\.md|Package\.(?:swift|resolved))["']/g;
  const walk = dir => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      if (entry.isDirectory()) {
        if (entry.name === 'Tooling' || entry.name === 'SecreteoUITests' || entry.name === 'MacOS15Smoke' || entry.name === 'Plans') continue;
        walk(full);
      } else if (entry.isFile() && entry.name.endsWith('.swift')) {
        const text = readFileSync(full, 'utf8');
        for (const match of text.matchAll(repoPathPattern)) {
          discovered.add(match[1]);
        }
      }
    }
  };
  walk(join(root, 'Tests'));
  for (const expected of [
    'Apps/Secreteo/Info.plist',
    'THIRD-PARTY-NOTICES.md',
    'Fixtures/DictationValidation/public-synthetic-v1.json',
    'Fixtures/DictationSearch/public-synthetic-v1.json',
  ]) {
    assert.ok(discovered.has(expected), `Scanner missed known reader: ${expected}`);
  }
  for (const path of discovered) {
    assert.equal(classify([path]).code, true, `Unit test reader must trigger unit: ${path}`);
  }
});
test('workflow change is code', () => {
  assert.equal(classify(['.github/workflows/ci.yml']).code, true);
});
test('an empty diff never skips', () => {
  assert.deepEqual(classify([]), all);
});
test('delivery and triggers select the signed lane', () => {
  for (const path of ['Sources/DictationSession/Delivery/TextInserter.swift',
    'Tests/DictationSessionTests/Delivery/TextInsertionTargetTests.swift',
    'Sources/DictationSession/Triggers/GlobalHotkey.swift', 'Tests/DictationSessionTests/Triggers/HotkeySettingTests.swift']) {
    assert.equal(classify([path]).delivery, true, path);
  }
  for (const path of ['Sources/DictationSession/DictationController.swift', 'Sources/AppUI/A.swift']) {
    assert.equal(classify([path]).delivery, false, path);
  }
});
test('ci machinery runs every lane', () => {
  for (const path of ['.github/workflows/ci.yml', 'scripts/ci_changes.mjs', 'scripts/ci_gate.mjs',
    'scripts/ci_reuse_gate.mjs']) assert.deepEqual(classify([path]), all, path);
});
test('packaging selects the release dry run', () => {
  for (const path of ['scripts/package-release.sh', 'scripts/verify-macos-15.sh', 'Tests/MacOS15Smoke/MacOS15SmokeUITests.swift',
    'project.yml', 'scripts/install-ci-xcodegen.sh', 'Apps/Secreteo/SparkleUpdater.swift',
    'Sources/DictationSession/DictationFeature+UpdateDryRun.swift']) {
    assert.equal(classify([path]).release, true, path);
  }
  for (const path of ['Sources/AppUI/A.swift', 'Apps/Secreteo/Localizable.xcstrings']) {
    assert.equal(classify([path]).release, false, path);
  }
});
test('all green passes', () => { assert.deepEqual(failures(needs()), []); });
test('a failure fails', () => { assert.notDeepEqual(failures(needs({}, { unit: 'failure' })), []); });
test('a cancelled job fails', () => { assert.notDeepEqual(failures(needs({}, { unit: 'cancelled' })), []); });
test('skipping unit on a code change fails', () => {
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'skipped' })), []);
});
test('skipping unit on docs passes', () => {
  assert.deepEqual(failures(needs({ code: 'false' }, { unit: 'skipped' })), []);
});
test('a failure on docs still fails', () => {
  assert.notDeepEqual(failures(needs({ code: 'false' }, { unit: 'failure' })), []);
});
test('a missing scope cannot skip', () => {
  const payload = needs({}, { unit: 'skipped' });
  payload.changes.outputs = {};
  assert.notDeepEqual(failures(payload), []);
});
test('hygiene can never be skipped', () => {
  assert.notDeepEqual(failures(needs({ code: 'false' }, { hygiene: 'skipped' })), []);
});
test('a failed scope job fails', () => {
  assert.notDeepEqual(failures(needs({}, { changes: 'failure' })), []);
});
test('a job missing from needs fails in every scope', () => {
  for (const job of Object.keys(scoped)) for (const flag of ['true', 'false']) {
    const payload = needs({ code: flag, delivery: flag, release: flag });
    delete payload[job];
    assert.notDeepEqual(failures(payload), [], `${job} ${flag}`);
  }
});
test('the author is not an input', () => {
  const payload = needs({}, { unit: 'skipped' });
  payload.actor = { result: 'dependabot[bot]' };
  assert.notDeepEqual(failures(payload), []);
});
test('same-repository PRs require unit skipped while fork PRs and dispatches still require unit', () => {
  assert.deepEqual(failures(needs({ code: 'true' }, { unit: 'skipped' }), { eventName: 'pull_request', sameRepo: 'true' }), []);
  assert.deepEqual(failures(needs({ code: 'false' }, { unit: 'skipped' }), { eventName: 'pull_request', sameRepo: 'true' }), []);
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'failure' }), { eventName: 'pull_request', sameRepo: 'true' }), []);
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'success' }), { eventName: 'pull_request', sameRepo: 'true' }), []);
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'skipped' }), { eventName: 'pull_request', sameRepo: 'false' }), []);
  assert.deepEqual(failures(needs({ code: 'true' }, { unit: 'success' }), { eventName: 'pull_request', sameRepo: 'false' }), []);
  assert.deepEqual(failures(needs({ code: 'false' }, { unit: 'skipped' }), { eventName: 'pull_request', sameRepo: 'false' }), []);
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'skipped' }), { eventName: 'pull_request', sameRepo: '' }), []);
  assert.notDeepEqual(failures(needs({ code: 'true' }, { unit: 'skipped' }), { eventName: 'workflow_dispatch', sameRepo: 'true' }), []);
  assert.deepEqual(failures(needs({ code: 'true' }, { unit: 'success' }), { eventName: 'workflow_dispatch', sameRepo: 'false' }), []);
});

test('all combinations of scoped success, skip, failure and cancellation follow their own flags', () => {
  const jobs = Object.keys(scoped);
  const states = ['success', 'skipped', 'failure', 'cancelled'];
  for (let scope = 0; scope < 8; scope++) for (let statuses = 0; statuses < 4 ** jobs.length; statuses++) {
    const flags = Object.fromEntries(['code', 'delivery', 'release'].map((flag, index) =>
      [flag, scope & (1 << index) ? 'true' : 'false']));
    const results = Object.fromEntries(jobs.map((job, index) => [job, states[(statuses >> (index * 2)) & 3]]));
    const expected = jobs.filter(job => results[job] !== 'success'
      && !(results[job] === 'skipped' && flags[scoped[job]] === 'false'));
    assert.deepEqual(failures(needs(flags, results)).map(value => value.split(':')[0]), expected,
      `scope=${scope} statuses=${statuses}`);
  }
});

test('all 256 combinations keep unconditional jobs mandatory', () => {
  for (let mask = 0; mask < 8; mask++) for (const job of always) {
    for (const status of ['success', 'skipped', 'failure', 'cancelled', 'neutral', 'timed_out', null, undefined]) {
      const scope = Object.fromEntries(['code', 'delivery', 'release'].map((flag, index) =>
        [flag, mask & (1 << index) ? 'true' : 'false']));
      assert.equal(failures(needs(scope, { [job]: status })).length === 0, status === 'success');
    }
  }
});

test('missing legacy tooling cannot pass the gate, including docs-only changes', () => {
  for (const flag of ['true', 'false']) {
    const payload = needs({ code: flag, delivery: flag, release: flag });
    delete payload['legacy-tooling'];
    assert.deepEqual(failures(payload), ['legacy-tooling: None']);
    const result = run('ci_gate', [JSON.stringify(payload)]);
    assert.equal(result.status, 1);
    assert.equal(result.stdout, '::error::legacy-tooling: None\n');
  }
});

test('only the exact false string authorizes a skip', () => {
  for (const value of [false, true, 0, null, undefined, '', 'FALSE', '0', [], {}]) {
    for (const [job, flag] of Object.entries(scoped)) {
      assert.notDeepEqual(failures(needs({ [flag]: value }, { [job]: 'skipped' })), []);
    }
  }
});

test('malformed needs shapes never pass', () => {
  for (const payload of [undefined, null, false, 1, 'success', [], {}]) assert.notDeepEqual(failures(payload), []);
  for (const job of [...always, ...Object.keys(scoped)]) for (const value of [null, false, 1, 'success', []]) {
    const payload = needs();
    payload[job] = value;
    assert.notDeepEqual(failures(payload), []);
  }
});

test('malformed outputs cannot pass even when all jobs report success', () => {
  for (const outputs of [null, false, 0, 'false', []]) {
    const payload = needs();
    payload.changes.outputs = outputs;
    assert.notDeepEqual(failures(payload), [], JSON.stringify(outputs));
    assert.equal(run('ci_gate', [JSON.stringify(payload)]).status, 1);
  }
  const missing = needs();
  delete missing.changes.outputs;
  assert.deepEqual(failures(missing), [], 'Missing scope is valid when every job succeeded');
});

test('malformed outputs still report every failed lane', () => {
  const payload = needs({}, { unit: 'failure' });
  payload.changes.outputs = [];
  assert.deepEqual(failures(payload).filter(line => line.startsWith('unit:')), ['unit: failure']);
});
test('patterns keep fnmatch semantics for several wildcards and literal regex characters', () => {
  assert.ok(glob('Sources/*/Delivery/*').test('Sources/X/Delivery/a.swift'));
  assert.ok(glob('docs/?.md').test('docs/a.md'));
  assert.ok(!glob('a.b').test('axb'));
});

test('the fixed glob policy includes nested files and exact literal paths', () => {
  for (const path of ['nested/deep/README.md', 'docs/deep/a.txt', 'site/deep/a.html', '.github/ISSUE_TEMPLATE/new.yml']) {
    assert.equal(classify([path]).code, false, path);
  }
  for (const path of ['LICENSE.backup', 'README.MD', 'site-copy/a.html', 'prefix/docs/a.txt']) {
    assert.equal(classify([path]).code, true, path);
  }
  assert.equal(classify(['Sources/DictationSession/Delivery/deep/file.swift']).delivery, true);
  assert.equal(classify(['Sources/DictationSession/DeliveryCopy/file.swift']).delivery, false);
  assert.equal(classify(['line\nname.md']).code, false);
});

test('a literal trailing newline does not turn an argv path into documentation', () => {
  assert.equal(classify(['LICENSE\n']).code, true);
  assert.equal(classify(['README.md\n']).code, true);
});

test('stdin supports CR-only lines without hiding a source path behind a markdown path', () => {
  assert.equal(classifyInput([], 'Sources/AppUI/A.swift\rdocs/A.md\r'),
    'code=true\nupdate_seam=false\ndelivery=false\nrelease=false\n');
});

test('stdin preserves a BOM rather than silently recognizing LICENSE', () => {
  assert.equal(classifyInput([], '\ufeffLICENSE\n'), 'code=true\nupdate_seam=false\ndelivery=false\nrelease=false\n');
});

test('stdin preserves the original whitespace set and argv remains literal', () => {
  for (const space of ['\t', '\v', '\f', '\u001c', '\u0085', '\u00a0', '\u1680', '\u2028', '\u202f', '\u3000']) {
    assert.equal(classifyInput([], `${space}LICENSE${space}\n`), 'code=false\nupdate_seam=false\ndelivery=false\nrelease=false\n');
  }
  assert.equal(classifyInput([' LICENSE '], 'docs/A.md'), 'code=true\nupdate_seam=false\ndelivery=false\nrelease=false\n');
  assert.equal(classifyInput([], 'LICENSE\u2028Sources/A.swift\n'), 'code=true\nupdate_seam=false\ndelivery=false\nrelease=false\n');
});

test('classifier CLI emits exact outputs for empty, argument and stdin paths', () => {
  for (const input of ['', '\n \t\r\n', ' \u001c\n']) {
    const result = run('ci_changes', [], input);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'code=true\nupdate_seam=true\ndelivery=true\nrelease=true\n');
  }
  for (const input of ['docs/A.md\nLICENSE\n', 'docs/A.md\r\nLICENSE\r\n', 'docs/A.md\rLICENSE\r']) {
    const result = run('ci_changes', [], input);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'code=false\nupdate_seam=false\ndelivery=false\nrelease=false\n');
  }
  const argument = run('ci_changes', ['Sources/AppUI/A.swift'], 'docs/A.md');
  assert.equal(argument.status, 0, argument.stderr);
  assert.equal(argument.stdout, 'code=true\nupdate_seam=false\ndelivery=false\nrelease=false\n');
});

test('classifier CLI rejects malformed UTF-8 without publishing partial scope', () => {
  const result = run('ci_changes', [], Buffer.from([0xff, 0x0a]));
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /Could not classify/);
});

test('gate CLI fails closed on missing or malformed JSON and emits failure annotations', () => {
  for (const args of [[], ['{'], ['null'], ['[]'], ['"success"']]) assert.equal(run('ci_gate', args).status, 1);
  const success = run('ci_gate', [JSON.stringify(needs())]);
  assert.equal(success.status, 0, success.stderr);
  assert.equal(success.stdout, '');
  const result = run('ci_gate', [JSON.stringify(needs({}, { unit: 'failure' }))]);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '::error::unit: failure\n');
});

test('gate error values cannot introduce another workflow command', () => {
  const result = run('ci_gate', [JSON.stringify(needs({}, { unit: 'failure%\r\n::notice::other' }))]);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '::error::unit: failure%25%0D%0A::notice::other\n');
});

test('stdin imports have no CLI side effects and symlinks still invoke both CLIs', () => {
  const imported = spawnSync(process.execPath, ['--input-type=module'], {
    cwd: root, input: "await import('./scripts/ci_changes.mjs'); await import('./scripts/ci_gate.mjs'); console.log('imported');",
    encoding: 'utf8',
  });
  assert.equal(imported.status, 0, imported.stderr);
  assert.equal(imported.stdout, 'imported\n');
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-ci-links-'));
  try {
    for (const script of ['ci_changes', 'ci_gate']) {
      const link = join(dir, `${script} link ü.mjs`);
      symlinkSync(join(root, 'scripts', `${script}.mjs`), link);
      const args = script === 'ci_changes' ? ['LICENSE'] : [JSON.stringify(needs())];
      const result = spawnSync(process.execPath, [link, ...args], { cwd: dir, encoding: 'utf8' });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, script === 'ci_changes' ? 'code=false\nupdate_seam=false\ndelivery=false\nrelease=false\n' : '');
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
const hygiene = readFileSync(new URL('../../scripts/check-repository-hygiene.sh', import.meta.url), 'utf8');
function job(source, name) {
  const lines = source.split('\n');
  const start = lines.indexOf(`  ${name}:`);
  assert.notEqual(start, -1, `Missing ${name} job`);
  const end = lines.findIndex((line, index) => index > start && /^  \S/.test(line));
  return lines.slice(start, end < 0 ? undefined : end).join('\n');
}

const PINNED_SETUP_NODE = /^[ \t]*(?:-[ \t]+)?uses:[ \t]+actions\/setup-node@[0-9a-f]{40}(?=[ \t\r]|#|$)/m;

function validateWiring(source, repositoryGate) {
  for (const [name, script] of [['changes', 'ci_changes'], ['gate', 'ci_gate']]) {
    const block = job(source, name);
    const setup = block.search(PINNED_SETUP_NODE);
    const command = block.indexOf(`node scripts/${script}.mjs`);
    assert.ok(setup >= 0 && command > setup, `${name}: runtime before command`);
    assert.match(block, /node-version-file: \.nvmrc/);
    assert.match(block, /check-latest: true/);
    assert.match(block, /package-manager-cache: false/);
  }
  assert.match(job(source, 'gate'), /NEEDS: \$\{\{ toJSON\(needs\) \}\}/);
  assert.match(job(source, 'gate'), /EVENT_NAME: \$\{\{ github\.event_name \}\}/);
  assert.match(job(source, 'gate'), /PR_IS_SAME_REPO: \$\{\{ github\.event_name == 'pull_request' && github\.event\.pull_request\.head\.repo\.full_name == github\.repository \}\}/);
  assert.match(job(source, 'gate'), /run: node scripts\/ci_gate\.mjs "\$NEEDS"/);
  assert.match(job(source, 'gate'), /if: always\(\)/);
  assert.match(job(source, 'unit'), /github\.event_name != 'pull_request' \|\| github\.event\.pull_request\.head\.repo\.full_name != github\.repository/);
  assert.match(job(source, 'changes'), /set -euo pipefail/);
  assert.ok(repositoryGate.includes('Tests/Tooling/test_ci_decisions.mjs'));
  assert.doesNotMatch(source, /python3 scripts\/ci_(?:changes|gate|reuse_gate)\.py/);
}

test('workflow provisions the pinned Node runtime and keeps scoped gate wiring explicit', () => {
  validateWiring(workflow, hygiene);
});

test('workflow accepts bumped 40-hex SHAs for actions/setup-node', () => {
  const bumped = workflow.replaceAll(
    /actions\/setup-node@[0-9a-f]{40}/g,
    `actions/setup-node@${'0'.repeat(40)}`,
  );
  assert.doesNotThrow(() => validateWiring(bumped, hygiene));
});

for (const [name, mutate] of [
  ['missing runtime setup', value => value.replaceAll('actions/setup-node@', 'actions/unavailable@')],
  ['unpinned runtime tag', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, 'actions/setup-node@v7')],
  ['short runtime SHA', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, `actions/setup-node@${'a'.repeat(39)}`)],
  ['41-hex runtime SHA', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, `actions/setup-node@${'a'.repeat(41)}`)],
  ['uppercase runtime SHA', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, `actions/setup-node@${'A'.repeat(40)}`)],
  ['suffixed runtime SHA', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, `actions/setup-node@${'a'.repeat(40)}-extra`)],
  ['hyphen-suffix runtime action name', value => value.replaceAll(/actions\/setup-node@[0-9a-f]{40}/g, `actions/setup-node-extra@${'a'.repeat(40)}`)],
  ['commented-out runtime setup', value => value.replaceAll(/^([ \t]*)((?:-[ \t]+)?uses:[ \t]+actions\/setup-node@)/gm, '$1# $2')],
  ['different Node version source', value => value.replaceAll('node-version-file: .nvmrc', 'node-version: 1')],
  ['changed scope entry point', value => value.replace('node scripts/ci_changes.mjs', 'node scripts/other.mjs')],
  ['changed gate entry point', value => value.replace('node scripts/ci_gate.mjs', 'node scripts/other.mjs')],
  ['no needs payload', value => value.replace('NEEDS: ${{ toJSON(needs) }}', 'NEEDS: {}')],
  ['gate omitted after failure', value => value.replace('  gate:\n    if: always()', '  gate:\n    if: success()')],
  ['masked pipeline failure', value => value.replace('set -euo pipefail', 'set -eu')],
]) {
  test(`workflow rejects ${name}`, () => {
    assert.throws(() => validateWiring(mutate(workflow), hygiene));
  });
}

test('removing migrated decisions tests from hygiene is rejected', () => {
  assert.throws(() => validateWiring(workflow, hygiene.replace('Tests/Tooling/test_ci_decisions.mjs', '')));
});

test('the actual scope pipeline propagates a classifier failure through tee', () => {
  const scope = job(workflow, 'changes');
  const marker = '        run: |\n';
  assert.ok(scope.includes(marker));
  const script = scope.slice(scope.indexOf(marker) + marker.length).split('\n').map(line => line.slice(10)).join('\n');
  const dir = mkdtempSync(join(tmpdir(), 'secreteo-ci-pipe-'));
  try {
    writeFileSync(join(dir, 'node'), '#!/bin/sh\nexit 42\n', { mode: 0o755 });
    const options = { cwd: dir, encoding: 'utf8', env: {
      PATH: `${dir}:/usr/bin:/bin`, EVENT_NAME: 'pull_request', BASE_SHA: '', HEAD_SHA: 'synthetic',
      GITHUB_REPOSITORY: 'fixture/repo', GITHUB_OUTPUT: join(dir, 'outputs'),
    } };
    assert.equal(spawnSync('/bin/bash', ['-e', '-c', script], options).status, 42);
    assert.equal(spawnSync('/bin/bash', ['-e', '-c', script.replace('set -euo pipefail', '')], options).status, 0,
      'The negative control reproduces tee hiding the failure');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
