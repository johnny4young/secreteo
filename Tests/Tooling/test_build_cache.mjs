import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { BUILD_CONTRACT } from '../../scripts/ci_swift_cache_key.mjs';

const workflows = new URL('../../.github/workflows/', import.meta.url);
const workflow = name => readFileSync(new URL(name, workflows), 'utf8');
const job = (source, name) => {
  const lines = source.split('\n');
  const start = lines.indexOf(`  ${name}:`);
  assert.notEqual(start, -1, `Missing ${name} job`);
  const end = lines.findIndex((line, i) => i > start && /^  \S/.test(line));
  return lines.slice(start, end < 0 ? undefined : end).join('\n');
};
const unit = job(workflow('ci.yml'), 'unit');
const cache = job(workflow('build-cache.yml'), 'swift-build');
const contractFlags = BUILD_CONTRACT.flags.join(' ');
const PINNED_SETUP_NODE = /^[ \t]*(?:-[ \t]+)?uses:[ \t]+actions\/setup-node@[0-9a-f]{40}(?=[ \t\r]|#|$)/m;

function runnerImage(source) {
  const line = /^\s*runs-on:\s*(.+)$/m.exec(source)?.[1]?.trim();
  if (!line) return undefined;
  const fallback = /\|\|\s*'([^']+)'/.exec(line)?.[1];
  return fallback ?? line;
}

function validate(unitJob, cacheJob) {
  const identity = source => {
    const image = runnerImage(source);
    const xcode = /Xcode_([\d.]+)\.app/.exec(source)?.[1];
    assert.ok(image && xcode, 'Both jobs must declare their toolchain');
    return `${image}-xcode-${xcode}`;
  };
  assert.equal(identity(cacheJob), identity(unitJob));

  const keyStep = 'run: node scripts/ci_swift_cache_key.mjs --commit "$GITHUB_SHA" >> "$GITHUB_OUTPUT"';
  const restoreKeys = 'restore-keys: |\n            ${{ steps.swift_cache_key.outputs.graph_prefix }}\n            ${{ steps.swift_cache_key.outputs.manifest_prefix }}\n';
  const freshnessCheck = 'if ! python3 scripts/ci_swift_source_stamps.py restore || ! swift package --only-use-versions-from-resolved-file resolve; then';

  for (const [name, source] of [['unit', unitJob], ['swift-build', cacheJob]]) {
    const nodeSetup = source.search(PINNED_SETUP_NODE);
    const keyPos = source.indexOf(keyStep);
    assert.ok(nodeSetup >= 0 && keyPos > nodeSetup, `${name}: setup-node must precede cache key`);
    assert.ok(source.includes('key: ${{ steps.swift_cache_key.outputs.key }}-\n'), `${name}: exact commit key`);
    assert.ok(source.includes(restoreKeys), `${name}: restore-keys must never cross a changed Package.swift`);
    assert.ok(source.includes(freshnessCheck), `${name}: must verify source stamps and resolve`);
    assert.ok(source.includes('rm -rf .build'), `${name}: must discard bad cache and build cold`);
  }

  assert.ok(!unitJob.includes('actions/cache/save@'), 'PRs must not evict the main cache');
  assert.match(unitJob, /if: runner\.environment == 'github-hosted'\n\s+uses: actions\/cache\/restore@/,
    'a self-hosted runner never restores a hosted cache');
  assert.match(cacheJob, /^    runs-on: macos-26$/m, 'only hosted runners restore what main saves');

  assert.ok(unitJob.includes(`- run: scripts/run-swift-tests.sh ${contractFlags}\n`),
    'unit must build and test with the cache contract flags');
  assert.ok(unitJob.includes(
    `- if: needs.changes.outputs.update_seam != 'false'\n        run: swift build --target DictationSession --traits UpdateDryRun ${contractFlags}\n`),
    'update seam must stay gated on update_seam with contract flags');

  const cacheBuild = `- run: swift build --build-tests ${contractFlags}\n`;
  const snapshotStep = 'run: python3 scripts/ci_swift_source_stamps.py snapshot';
  const saveKey = 'key: ${{ steps.swift_cache_key.outputs.key }}-${{ github.run_id }}';
  assert.ok(cacheJob.includes(cacheBuild), 'build-cache must compile products and tests in one pass');
  assert.ok(cacheJob.includes(snapshotStep), 'build-cache must record source stamps');
  assert.ok(cacheJob.includes(saveKey), 'build-cache must save a unique key per run');
  assert.ok(cacheJob.indexOf(cacheBuild) < cacheJob.indexOf(snapshotStep), 'snapshot must follow build');
  assert.ok(cacheJob.indexOf(snapshotStep) < cacheJob.indexOf('actions/cache/save@'), 'snapshot must precede save');
  assert.doesNotMatch(cacheJob, /^\s*- run: swift build -Xswiftc/m, 'no redundant default-product build');
}

test('cache keys, source stamps, toolchains and compiler flags agree between unit and build-cache', () => {
  validate(unit, cache);
});

test('accepts bumped 40-hex SHAs for actions/setup-node in unit and build-cache', () => {
  const bump = value => value.replaceAll(
    /actions\/setup-node@[0-9a-f]{40}/g,
    `actions/setup-node@${'0'.repeat(40)}`,
  );
  assert.doesNotThrow(() => validate(bump(unit), bump(cache)));
  const indented = value => value.replace(
    /^([ \t]*)-[ \t]+uses:[ \t]+actions\/setup-node@[0-9a-f]{40}/m,
    `$1- name: Set up Node\n$1  uses: actions/setup-node@${'0'.repeat(40)}`,
  );
  assert.doesNotThrow(() => validate(indented(unit), indented(cache)));
});

for (const [name, changeUnit, changeCache] of [
  ['different runner', value => value, value => value.replace(/runs-on: [^\n]+/, 'runs-on: incompatible-runner')],
  ['different Xcode', value => value, value => value.replace(/Xcode_[\d.]+\.app/, 'Xcode_0.0.app')],
  ['unpinned setup-node tag in unit', value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, 'actions/setup-node@v7'), value => value],
  ['unpinned setup-node tag in build-cache', value => value, value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, 'actions/setup-node@v7')],
  ['short setup-node SHA in unit', value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, `actions/setup-node@${'a'.repeat(39)}`), value => value],
  ['41-hex setup-node SHA in build-cache', value => value, value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, `actions/setup-node@${'a'.repeat(41)}`)],
  ['uppercase setup-node SHA in unit', value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, `actions/setup-node@${'A'.repeat(40)}`), value => value],
  ['suffixed setup-node SHA in unit', value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, `actions/setup-node@${'a'.repeat(40)}-extra`), value => value],
  ['hyphen-suffix setup-node action name in build-cache', value => value, value => value.replace(/actions\/setup-node@[0-9a-f]{40}/, `actions/setup-node-extra@${'a'.repeat(40)}`)],
  ['commented-out setup-node in unit', value => value.replace(/^([ \t]*)(-[ \t]+uses:[ \t]+actions\/setup-node@)/m, '$1# $2'), value => value],
  ['missing setup-node in unit', value => value.replace(/^[ \t]*-[ \t]+uses:[ \t]+actions\/setup-node@[^\n]+$/m, ''), value => value],
  ['setup-node after cache key in build-cache', value => value, value => {
    const line = value.match(/^[ \t]*-[ \t]+uses:[ \t]+actions\/setup-node@[^\n]+$/m)[0];
    return value.replace(`${line}\n`, '') + `\n${line}\n`;
  }],
  ['missing test products', value => value, value => value.replace(' --build-tests', '')],
  ['weakened compiler diagnostics', value => value, value => value.replace(' -warnings-as-errors', '')],
  ['a cache saved by a PR', value => value + '\n      - uses: actions/cache/save@abc', value => value],
  ['a self-hosted restore', value => value.replace("if: runner.environment == 'github-hosted'", 'if: always()'), value => value],
  ['a cache saved on a self-hosted runner', value => value, value => value.replace(
    /runs-on: [^\n]+/, "runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && 'tart-macos-26' || 'macos-26' }}")],
  ['a changed manifest restoring old products', value => value.replace(
    '${{ steps.swift_cache_key.outputs.manifest_prefix }}', 'swiftpm-build-v2-'), value => value],
  ['a cache key shared by different runs', value => value, value => value.replace('${{ github.run_id }}', 'shared')],
  ['missing source stamp restore', value => value.replace('ci_swift_source_stamps.py restore', 'true'), value => value],
  ['missing source stamp snapshot', value => value, value => value.replace('ci_swift_source_stamps.py snapshot', 'true')],
  ['redundant default-product build', value => value, value => value + '\n      - run: swift build -Xswiftc -warnings-as-errors'],
]) {
  test(`rejects ${name}`, () => {
    assert.throws(() => validate(changeUnit(unit), changeCache(cache)), assert.AssertionError);
  });
}

test('a dispatch can fall back to the hosted runner, and routing and timeout stay paired', () => {
  const local = "vars.USE_LOCAL_MACOS_RUNNER == 'true' && inputs.runner != 'macos-26' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository)";
  assert.ok(unit.includes(`runs-on: \${{ ${local} && 'tart-macos-26' || 'macos-26' }}\n`), 'fork PRs and hosted dispatches stay on macos-26');
  assert.ok(unit.includes(`timeout-minutes: \${{ ${local} && 20 || 10 }}\n`), 'only the cold local build gets 20 minutes');
  assert.match(workflow('ci.yml'),
    /^  workflow_dispatch:\n    inputs:\n      runner:\n(?:        .*\n)*?        options:\n          - auto\n          - macos-26\n/m);
});

test('real releases never restore a cache', () => {
  assert.doesNotMatch(workflow('release.yml'), /actions\/cache/);
});

test('build-cache triggers only on dependency-graph pushes to main, off-peak schedule, or dispatch', () => {
  const source = workflow('build-cache.yml');
  assert.match(source, /push:\n\s+branches: \[main\]\n\s+paths:\n\s+- 'Package\.swift'\n\s+- 'Package\.resolved'/);
  assert.match(source, /^\s+schedule:\n(?:\s+#.*\n)*\s+- cron: '0 8 \*\/5 \* \*'/m);
  assert.match(source, /^\s+workflow_dispatch:/m);
});

test('nightly runs only on manual workflow_dispatch', () => {
  const source = workflow('nightly.yml');
  assert.doesNotMatch(source, /^\s+schedule:/m, 'nightly.yml must not run on a cron schedule');
  assert.doesNotMatch(source, /^\s+push:/m, 'nightly.yml must not run on push');
  assert.match(source, /^\s+workflow_dispatch:/m, 'nightly.yml must support manual dispatch');
});
