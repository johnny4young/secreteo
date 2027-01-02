import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

const directory = new URL('../../.github/workflows/', import.meta.url);
const workflows = Object.fromEntries(readdirSync(directory)
  .filter(name => /\.ya?ml$/.test(name))
  .map(name => [name, readFileSync(new URL(name, directory), 'utf8')]));
const gate = readFileSync(new URL('../../scripts/check-repository-hygiene.sh', import.meta.url), 'utf8');
const command = 'scripts/check-repository-hygiene.sh';
const legacy = "python3 -I -m unittest discover -s Tests/Tooling -p 'test_*.py'";
const PINNED_CHECKOUT = /^[ \t]*(?:-[ \t]+)?uses:[ \t]+actions\/checkout@[0-9a-f]{40}(?=[ \t\r]|#|$)/m;
const WORKFLOW_ACTION_SHA = /^[ \t]*(?:-[ \t]+)?uses:[ \t]+[^ \t\r\n@]+@([0-9a-f]{40})(?=[ \t\r]|#|$)/gm;
const nodeSuites = ['test_log_privacy', 'test_stop_tail_in_tests', 'test_scratch_defaults', 'test_loopback_session', 'test_swift_sources', 'test_ci_reuse', 'test_ci_swift_cache_key', 'test_run_xctest_pool', 'test_run_swift_tests', 'test_ui_inventory', 'test_release_timings'];
const pair = `      - run: ${command}\n      - name: Legacy tooling coverage\n        run: ${legacy}\n`;

function workflowActionShas(sources) {
  const shas = new Set();
  for (const source of Object.values(sources)) {
    for (const match of source.matchAll(WORKFLOW_ACTION_SHA)) {
      shas.add(match[1]);
    }
  }
  return shas;
}

function assertNoHardcodedWorkflowShas(sources, toolingFiles) {
  const shas = workflowActionShas(sources);
  assert.ok(shas.size > 0, 'Expected at least one pinned GitHub Action SHA in workflows');
  for (const [name, content] of Object.entries(toolingFiles)) {
    for (const sha of shas) {
      assert.ok(!content.includes(sha), `${name} must not hardcode workflow action SHA ${sha}`);
    }
  }
}

function job(source, name) {
  const lines = source.split('\n');
  const start = lines.indexOf(`  ${name}:`);
  assert.notEqual(start, -1, `Missing ${name} job`);
  const end = lines.findIndex((line, index) => index > start && /^  \S/.test(line));
  return lines.slice(start, end < 0 ? undefined : end).join('\n');
}

function validate(sources, script) {
  const consumers = Object.entries(sources).flatMap(([name, source]) =>
    [...source.matchAll(/scripts\/check-repository-hygiene\.sh/g)].map(() => name));
  assert.deepEqual(consumers.sort(), ['ci.yml', 'release.yml']);
  const hygiene = job(sources['ci.yml'], 'hygiene');
  const hygieneStep = `      - run: ${command}`;
  assert.ok(hygiene.includes(`${hygieneStep}\n`));
  assert.equal(hygiene.slice(hygiene.indexOf(hygieneStep)).split(/\n      - /)[0].trimEnd(), hygieneStep,
    'Repository hygiene cannot be conditional or allowed to fail');
  assert.doesNotMatch(hygiene, /^    (?:if|continue-on-error|needs):/m,
    'CI hygiene must run independently and unconditionally');
  assert.doesNotMatch(hygiene, /python3/, 'CI legacy coverage runs on an independent runner');
  for (const [file, name] of [['ci.yml', 'legacy-tooling'], ['release.yml', 'verify']]) {
    const block = job(sources[file], name);
    assert.doesNotMatch(block, /^    (?:if|continue-on-error):/m, 'Verification jobs must be unconditional');
    if (file === 'release.yml') {
      assert.ok(block.includes(pair), 'Release keeps repository and legacy checks adjacent');
    } else {
      assert.doesNotMatch(block, /^    needs:/m, 'CI legacy coverage must run independently');
      assert.match(block, /^    runs-on: ubuntu-latest$/m);
      assert.match(block, PINNED_CHECKOUT);
    }
    const tail = block.slice(block.indexOf('      - name: Legacy tooling coverage'));
    const step = tail.split(/\n      - /)[0].trimEnd();
    assert.equal(step, `      - name: Legacy tooling coverage\n        run: ${legacy}`,
      'Legacy checks cannot be conditional or allowed to fail');
  }
  const needs = /needs: \[([^\]]+)\]/.exec(job(sources['ci.yml'], 'gate'))?.[1];
  for (const name of ['hygiene', 'legacy-tooling']) {
    assert.ok(needs?.split(',').map(name => name.trim()).includes(name), `gate must require ${name}`);
  }
  const verifyUI = job(sources['release.yml'], 'verify-ui');
  assert.doesNotMatch(verifyUI, /^    (?:if|continue-on-error):/m, 'UI verification must be unconditional');
  const packaging = job(sources['release.yml'], 'package');
  assert.match(packaging, /^    needs: \[verify, verify-ui\]$/m);
  assert.doesNotMatch(packaging, /^    if:/m, 'Packaging cannot run after a failed verification');
  assert.doesNotMatch(script, /\bpython[\d.]*\b/, 'Repository hygiene must not invoke Python');
  assert.ok(script.includes('  bash Tests/Tooling/test_repository_hygiene.sh\n'));
  assert.ok(script.includes('Tests/Tooling/test_hygiene_coverage.mjs'));
  for (const name of nodeSuites) {
    assert.ok(script.includes(`Tests/Tooling/${name}.mjs`));
  }
}

test('both verification paths retain all legacy tooling while local hygiene uses Bash and Node', () => {
  validate(workflows, gate);
});

test('accepts a bumped 40-hex SHA for actions/checkout in legacy-tooling', () => {
  const bumped = workflows['ci.yml'].replaceAll(
    /actions\/checkout@[0-9a-f]{40}/g,
    `actions/checkout@${'0'.repeat(40)}`,
  );
  assert.doesNotThrow(() => validate({ ...workflows, 'ci.yml': bumped }, gate));
  const indented = workflows['ci.yml'].replaceAll(
    /^([ \t]*)-[ \t]+uses:[ \t]+actions\/checkout@[0-9a-f]{40}/gm,
    `$1- name: Checkout\n$1  uses: actions/checkout@${'0'.repeat(40)}`,
  );
  assert.doesNotThrow(() => validate({ ...workflows, 'ci.yml': indented }, gate));
});

test('tooling tests do not hardcode live GitHub Action SHAs from workflows', () => {
  const toolingDirectory = new URL('.', import.meta.url);
  const toolingFiles = Object.fromEntries(readdirSync(toolingDirectory, { withFileTypes: true })
    .filter(entry => entry.isFile() && /\.(?:mjs|py|sh)$/.test(entry.name))
    .map(entry => [entry.name, readFileSync(new URL(entry.name, toolingDirectory), 'utf8')]));
  assertNoHardcodedWorkflowShas(workflows, toolingFiles);
});

test('rejects a tooling test that embeds a live workflow action SHA', () => {
  const [sha] = workflowActionShas(workflows);
  assert.ok(sha);
  assert.throws(() => assertNoHardcodedWorkflowShas(workflows, {
    'test_example.mjs': `uses: actions/setup-node@${sha}`,
  }), assert.AssertionError);
});

test('workflowActionShas ignores comments and non-40-hex refs while collecting pinned SHAs', () => {
  const shaA = '1'.repeat(40);
  const shaB = '2'.repeat(40);
  const shas = workflowActionShas({
    'fixture.yml': [
      `      - uses: actions/checkout@${shaA} # v7`,
      `        uses: actions/setup-node@${shaB}`,
      `      # - uses: actions/checkout@${'3'.repeat(40)}`,
      '      - uses: actions/checkout@v7',
      `      - uses: actions/checkout@${'4'.repeat(39)}`,
      `      - uses: actions/checkout@${'5'.repeat(40)}-extra`,
      `      - uses: actions/checkout@${'A'.repeat(40)}`,
    ].join('\n'),
  });
  assert.deepEqual([...shas].sort(), [shaA, shaB]);
});

for (const [name, file, mutate] of [
  ['missing checkout in legacy-tooling', 'ci.yml', source => source.replaceAll(/^[ \t]*-[ \t]+uses:[ \t]+actions\/checkout@[^\n]+$/gm, '')],
  ['unpinned checkout tag in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, 'actions/checkout@v7')],
  ['short checkout SHA in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, `actions/checkout@${'0'.repeat(39)}`)],
  ['41-hex checkout SHA in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, `actions/checkout@${'0'.repeat(41)}`)],
  ['uppercase checkout SHA in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, `actions/checkout@${'A'.repeat(40)}`)],
  ['suffixed checkout SHA in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, `actions/checkout@${'0'.repeat(40)}-extra`)],
  ['hyphen-suffix checkout action name in legacy-tooling', 'ci.yml', source => source.replaceAll(/actions\/checkout@[0-9a-f]{40}/g, `actions/checkout-extra@${'0'.repeat(40)}`)],
  ['commented-out checkout in legacy-tooling', 'ci.yml', source => source.replaceAll(/^([ \t]*)(-[ \t]+uses:[ \t]+actions\/checkout@)/gm, '$1# $2')],
  ['missing CI legacy tests', 'ci.yml', source => source.replace(`        run: ${legacy}`, '        run: true')],
  ['missing release legacy tests', 'release.yml', source => source.replace(`        run: ${legacy}`, '        run: true')],
  ['narrower discovery', 'ci.yml', source => source.replace("-p 'test_*.py'", "-p 'test_ci_scripts.py'")],
  ['conditional legacy step', 'ci.yml', source => source.replace(`        run: ${legacy}`, `        run: ${legacy}\n        if: false`)],
  ['allowed legacy failure', 'release.yml', source => source.replace(`        run: ${legacy}`, `        run: ${legacy}\n        continue-on-error: true`)],
  ['conditional verification job', 'ci.yml', source => source.replace('  hygiene:\n', '  hygiene:\n    if: false\n')],
  ['conditional hygiene step', 'ci.yml', source => source.replace(`      - run: ${command}`, `      - run: ${command}\n        if: false`)],
  ['allowed hygiene step failure', 'ci.yml', source => source.replace(`      - run: ${command}`, `      - run: ${command}\n        continue-on-error: true`)],
  ['missing legacy job', 'ci.yml', source => source.replace('  legacy-tooling:\n', '  removed:\n')],
  ['conditional legacy job', 'ci.yml', source => source.replace('  legacy-tooling:\n', '  legacy-tooling:\n    if: false\n')],
  ['allowed legacy job failure', 'ci.yml', source => source.replace('  legacy-tooling:\n', '  legacy-tooling:\n    continue-on-error: true\n')],
  ['serial CI legacy job', 'ci.yml', source => source.replace('  legacy-tooling:\n', '  legacy-tooling:\n    needs: hygiene\n')],
  ['serial CI hygiene job', 'ci.yml', source => source.replace('  hygiene:\n', '  hygiene:\n    needs: legacy-tooling\n')],
  ['allowed verification failure', 'release.yml', source => source.replace('  verify:\n', '  verify:\n    continue-on-error: true\n')],
  ['allowed UI verification failure', 'release.yml', source => source.replace('  verify-ui:\n', '  verify-ui:\n    continue-on-error: true\n')],
  ['missing required hygiene dependency', 'ci.yml', source => source.replace('needs: [hygiene, ', 'needs: [')],
  ['missing required legacy dependency', 'ci.yml', source => source.replace('needs: [hygiene, legacy-tooling, ', 'needs: [hygiene, ')],
  ['release bypassing verification', 'release.yml', source => source.replace('    needs: [verify, verify-ui]', '    needs: [verify-ui]')],
  ['release bypassing UI verification', 'release.yml', source => source.replace('    needs: [verify, verify-ui]', '    needs: [verify]')],
  ['release packaging after failed verification', 'release.yml', source => source.replace('    needs: [verify, verify-ui]\n', '    needs: [verify, verify-ui]\n    if: always()\n')],
]) {
  test(`rejects ${name}`, () => {
    assert.throws(() => validate({ ...workflows, [file]: mutate(workflows[file]) }, gate));
  });
}

test('rejects a new caller without explicit legacy coverage', () => {
  assert.throws(() => validate({ ...workflows, 'new.yml': `- run: ${command}` }, gate));
});

test('rejects silently dropping migrated tests from the local gate', () => {
  assert.throws(() => validate(workflows, gate.replace('  bash Tests/Tooling/test_repository_hygiene.sh\n', '')));
});

test('rejects restoring an implicit Python dependency in local hygiene', () => {
  assert.throws(() => validate(workflows, `${gate}\n${legacy}\n`));
});

for (const name of nodeSuites) {
  test(`rejects dropping ${name} from hygiene`, () => {
    assert.throws(() => validate(workflows, gate.replace(`Tests/Tooling/${name}.mjs`, '')));
  });
}
