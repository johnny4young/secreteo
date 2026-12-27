import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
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
    const nodeSetup = source.indexOf('uses: actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1');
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

for (const [name, changeUnit, changeCache] of [
  ['different runner', value => value, value => value.replace(/runs-on: [^\n]+/, 'runs-on: incompatible-runner')],
  ['different Xcode', value => value, value => value.replace(/Xcode_[\d.]+\.app/, 'Xcode_0.0.app')],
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

const ALLOWED_EXPR_IDS = new Set([
  'github.event_name',
  'github.repository',
  'github.event.pull_request.head.repo.full_name',
  'vars.USE_LOCAL_MACOS_RUNNER',
  'inputs.runner',
]);

function tokenizeActionsExpr(expr) {
  const tokens = [];
  let i = 0;
  while (i < expr.length) {
    const ch = expr[i];
    if (/\s/.test(ch)) { i += 1; continue; }
    if (expr.startsWith('&&', i) || expr.startsWith('||', i) || expr.startsWith('==', i) || expr.startsWith('!=', i)) {
      tokens.push({ type: expr.slice(i, i + 2) });
      i += 2;
      continue;
    }
    if (ch === '!' || ch === '(' || ch === ')') {
      tokens.push({ type: ch });
      i += 1;
      continue;
    }
    if (ch === "'") {
      let value = '';
      let closed = false;
      i += 1;
      while (i < expr.length) {
        if (expr[i] === "'" && expr[i + 1] === "'") { value += "'"; i += 2; continue; }
        if (expr[i] === "'") { closed = true; i += 1; break; }
        value += expr[i];
        i += 1;
      }
      assert.ok(closed, 'Unterminated string literal in Actions expression');
      tokens.push({ type: 'string', value });
      continue;
    }
    if (/\d/.test(ch)) {
      let j = i;
      while (j < expr.length && /\d/.test(expr[j])) j += 1;
      tokens.push({ type: 'number', value: Number(expr.slice(i, j)) });
      i = j;
      continue;
    }
    if (/[A-Za-z_]/.test(ch)) {
      let j = i;
      while (j < expr.length && /[A-Za-z0-9_.]/.test(expr[j])) j += 1;
      const name = expr.slice(i, j);
      assert.ok(ALLOWED_EXPR_IDS.has(name), `Unsupported identifier in Actions expression: ${name}`);
      tokens.push({ type: 'id', value: name });
      i = j;
      continue;
    }
    assert.fail(`Unexpected token at index ${i} in Actions expression: ${expr.slice(i)}`);
  }
  return tokens;
}

function evalActionsValue(raw, ctx) {
  const trimmed = raw.trim();
  const match = /^\$\{\{([\s\S]+)\}\}$/.exec(trimmed);
  if (!match) return /^\d+$/.test(trimmed) ? Number(trimmed) : trimmed;

  const tokens = tokenizeActionsExpr(match[1]);
  let pos = 0;
  const peek = () => tokens[pos];
  const consume = type => {
    const tok = tokens[pos];
    assert.ok(tok && tok.type === type, `Expected ${type}, got ${tok?.type ?? 'EOF'}`);
    pos += 1;
    return tok;
  };
  const truthy = v => Boolean(v);
  const parseOr = () => {
    let left = parseAnd();
    while (peek()?.type === '||') {
      consume('||');
      const right = parseAnd();
      left = truthy(left) ? left : right;
    }
    return left;
  };
  const parseAnd = () => {
    let left = parseEquality();
    while (peek()?.type === '&&') {
      consume('&&');
      const right = parseEquality();
      left = truthy(left) ? right : left;
    }
    return left;
  };
  const parseEquality = () => {
    let left = parseUnary();
    while (peek()?.type === '==' || peek()?.type === '!=') {
      const op = consume(peek().type).type;
      const right = parseUnary();
      left = op === '==' ? left === right : left !== right;
    }
    return left;
  };
  const parseUnary = () => {
    if (peek()?.type === '!') {
      consume('!');
      return !truthy(parseUnary());
    }
    return parsePrimary();
  };
  const parsePrimary = () => {
    const tok = peek();
    assert.ok(tok, 'Unexpected end of Actions expression');
    if (tok.type === '(') {
      consume('(');
      const value = parseOr();
      consume(')');
      return value;
    }
    if (tok.type === 'string' || tok.type === 'number') {
      pos += 1;
      return tok.value;
    }
    if (tok.type === 'id') {
      pos += 1;
      return ctx[tok.value] ?? '';
    }
    assert.fail(`Unexpected token ${tok.type}`);
  };

  const result = parseOr();
  assert.equal(pos, tokens.length, `Unconsumed tokens in Actions expression: ${JSON.stringify(tokens.slice(pos))}`);
  return result;
}

function validateLocalRunnerContract(ciSource) {
  assert.match(
    ciSource,
    /workflow_dispatch:\n\s+inputs:\n\s+runner:\n(?:\s+#.*\n)*\s+description: .+\n\s+type: choice\n\s+default: auto\n\s+options:\n\s+- auto\n\s+- macos-26\n\s+- tart-macos-26\n/,
    'ci.yml must expose workflow_dispatch.inputs.runner with auto/macos-26/tart-macos-26',
  );
  assert.match(ciSource, /^permissions:\n  contents: read\n/m, 'ci.yml must keep top-level permissions: contents: read');
  assert.doesNotMatch(ciSource, /^\s*administration\s*:/m, 'ci.yml must not request administration permission');

  const unitJob = job(ciSource, 'unit');
  const runsOnRaw = /^    runs-on:\s*(.+)$/m.exec(unitJob)?.[1]?.trim();
  const timeoutRaw = /^    timeout-minutes:\s*(.+)$/m.exec(unitJob)?.[1]?.trim();
  assert.ok(runsOnRaw, 'unit must declare runs-on');
  assert.ok(timeoutRaw, 'unit must declare timeout-minutes');

  for (const eventName of ['pull_request', 'workflow_dispatch', 'push']) {
    for (const sameRepo of [true, false]) {
      for (const useLocal of ['true', 'false', '']) {
        for (const runnerInput of ['', 'auto', 'macos-26', 'tart-macos-26']) {
          const ctx = {
            'github.event_name': eventName,
            'github.repository': 'owner/secreteo',
            'github.event.pull_request.head.repo.full_name': sameRepo ? 'owner/secreteo' : 'fork/secreteo',
            'vars.USE_LOCAL_MACOS_RUNNER': useLocal,
            'inputs.runner': runnerInput,
          };
          const runner = evalActionsValue(runsOnRaw, ctx);
          const timeout = evalActionsValue(timeoutRaw, ctx);

          let expectedLocal;
          if (eventName === 'pull_request' && !sameRepo) {
            expectedLocal = false;
          } else if (eventName === 'workflow_dispatch' && runnerInput === 'tart-macos-26') {
            expectedLocal = true;
          } else if (eventName === 'workflow_dispatch' && runnerInput === 'macos-26') {
            expectedLocal = false;
          } else {
            expectedLocal = useLocal === 'true';
          }

          const label = `${eventName} sameRepo=${sameRepo} local=${useLocal} input=${runnerInput}`;
          assert.equal(runner, expectedLocal ? 'tart-macos-26' : 'macos-26', `runs-on mismatch for ${label}`);
          assert.equal(timeout, expectedLocal ? 20 : 10, `timeout-minutes mismatch for ${label}`);
          assert.ok(runner !== 'tart-macos-26' || timeout > 10, `cold local timeout must exceed hosted limit for ${label}`);
        }
      }
    }
  }
}

function listJobs(source) {
  const lines = source.split('\n');
  const jobsIdx = lines.indexOf('jobs:');
  if (jobsIdx === -1) return [];
  const entries = [];
  for (let i = jobsIdx + 1; i < lines.length; i += 1) {
    if (/^\s*#/.test(lines[i])) continue;
    if (/^\S/.test(lines[i])) break;
    const match = /^  ([A-Za-z0-9_-]+):\s*$/.exec(lines[i]);
    if (!match) continue;
    const end = lines.findIndex((line, j) => j > i && !/^\s*#/.test(line) && (/^  \S/.test(line) || /^\S/.test(line)));
    entries.push([match[1], lines.slice(i, end < 0 ? undefined : end).join('\n')]);
  }
  return entries;
}

function listSteps(jobBlock) {
  const lines = jobBlock.split('\n');
  const stepsIdx = lines.findIndex(line => /^    steps:\s*$/.test(line));
  if (stepsIdx === -1) return [];
  let stepIndent = null;
  const steps = [];
  for (let i = stepsIdx + 1; i < lines.length; i += 1) {
    if (/^\s*#/.test(lines[i])) continue;
    if (/^    [A-Za-z0-9_-]+:/.test(lines[i])) break;
    const item = /^(\s+)-\s/.exec(lines[i]);
    if (item && (stepIndent === null || item[1].length === stepIndent)) {
      stepIndent = item[1].length;
      const nextStep = new RegExp(`^ {${stepIndent}}-\\s`);
      const end = lines.findIndex(
        (line, j) => j > i && !/^\s*#/.test(line) && (/^    [A-Za-z0-9_-]+:/.test(line) || nextStep.test(line)),
      );
      steps.push(lines.slice(i, end < 0 ? undefined : end).join('\n'));
    }
  }
  return steps;
}

function validateSelfHostedWorkflows(workflowMap) {
  for (const [file, source] of Object.entries(workflowMap)) {
    for (const [name, block] of listJobs(source)) {
      if (!/USE_LOCAL_MACOS_RUNNER|tart-|self-hosted/.test(block)) continue;
      assert.ok(!/^(?:build-cache|release)\.ya?ml$/.test(file),
        `${file}:${name} must never route build-cache or release jobs to self-hosted runners`);
      const runsOn = /^    runs-on:\s*(.+)$/m.exec(block)?.[1]?.trim() ?? '';
      assert.match(runsOn, /github\.event\.pull_request\.head\.repo\.full_name\s*==\s*github\.repository/,
        `${file}:${name} must guard self-hosted routing against fork pull requests`);
      if (block.includes('actions/cache/restore@')) {
        const restoreSteps = listSteps(block).filter(step => /^\s*(?:-\s+)?uses:\s*actions\/cache\/restore@/m.test(step));
        assert.ok(restoreSteps.length > 0, `${file}:${name} must parse every actions/cache/restore step`);
        for (const step of restoreSteps) {
          assert.match(step, /^\s*(?:-\s+)?if:\s*runner\.environment == 'github-hosted'\s*$/m,
            `${file}:${name} must skip hosted cache restore on self-hosted runners`);
        }
      }
      const timeout = /^    timeout-minutes:\s*(.+)$/m.exec(block)?.[1]?.trim() ?? '';
      assert.ok(timeout, `${file}:${name} must declare timeout-minutes`);
      if (/^\d+$/.test(timeout)) {
        assert.ok(Number(timeout) > 10, `${file}:${name} must not share a static <=10m timeout for cold local builds`);
      } else {
        assert.match(timeout, /^\$\{\{[\s\S]+\}\}$/, `${file}:${name} timeout-minutes must be static >10 or an expression`);
        const localTimeout = evalActionsValue(timeout, {
          'github.event_name': 'workflow_dispatch',
          'github.repository': 'owner/secreteo',
          'github.event.pull_request.head.repo.full_name': 'owner/secreteo',
          'vars.USE_LOCAL_MACOS_RUNNER': 'true',
          'inputs.runner': 'auto',
        });
        assert.ok(typeof localTimeout === 'number' && localTimeout > 10,
          `${file}:${name} dynamic timeout-minutes must exceed 10 for cold local builds`);
      }
    }
  }
}

test('ci.yml routes local macOS runner safely with dispatch override and 20m cold timeout', () => {
  validateLocalRunnerContract(workflow('ci.yml'));
});

for (const [name, mutate] of [
  ['static 10-minute timeout on unit', s => s.replace(/timeout-minutes: \$\{\{[^\n]+\}\}/, 'timeout-minutes: 10')],
  ['local timeout not greater than hosted timeout', s => s.replace(/&& 20 \|\| 10/, '&& 10 || 10')],
  ['missing fork PR guard', s => s.replaceAll(
    " && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository)",
    '',
  )],
  ['missing workflow_dispatch macos-26 fallback', s => s.replaceAll(
    " && (github.event_name != 'workflow_dispatch' || inputs.runner != 'macos-26')",
    '',
  )],
  ['drifting timeout-minutes condition from runs-on', s => s.replace(
    /timeout-minutes: \$\{\{[^\n]+\}\}/,
    "timeout-minutes: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && 20 || 10 }}",
  )],
  ['administration permission added to ci.yml', s => s.replace(
    'permissions:\n  contents: read\n',
    'permissions:\n  contents: read\n  administration: read\n',
  )],
]) {
  test(`local runner contract rejects ${name}`, () => {
    const ci = workflow('ci.yml');
    const mutated = mutate(ci);
    assert.ok(mutated !== ci, `mutation "${name}" must modify ci.yml`);
    assert.throws(() => validateLocalRunnerContract(mutated), assert.AssertionError);
  });
}

test('every workflow using self-hosted macOS runners keeps fork guard, cache skip and cold timeout headroom', () => {
  const all = Object.fromEntries(
    readdirSync(workflows)
      .filter(name => /\.ya?ml$/.test(name))
      .map(name => [name, workflow(name)]),
  );
  validateSelfHostedWorkflows(all);
});

for (const [name, injected] of [
  ['unguarded tart-macos-26 job with static 10-minute timeout', {
    'extra.yml': 'jobs:\n  build:\n    runs-on: tart-macos-26\n    timeout-minutes: 10\n',
  }],
  ['guarded self-hosted job sharing static 10-minute timeout', {
    'extra.yml': "jobs:\n  build:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    timeout-minutes: 10\n",
  }],
  ['self-hosted job in release.yml', {
    'release.yml': "jobs:\n  pkg:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    timeout-minutes: 20\n",
  }],
  ['self-hosted job restoring hosted cache without runner.environment guard', {
    'extra.yml': "jobs:\n  build:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    timeout-minutes: 20\n    steps:\n      - uses: actions/cache/restore@abc\n",
  }],
  ['self-hosted job placed after a column-0 comment in jobs', {
    'extra.yml': "jobs:\n  lint:\n    runs-on: ubuntu-latest\n# section divider\n  build:\n    runs-on: tart-macos-26\n    timeout-minutes: 10\n",
  }],
  ['self-hosted job with a 2-space comment before an unguarded cache restore', {
    'extra.yml': "jobs:\n  build:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    timeout-minutes: 20\n  # inline job comment\n    steps:\n      - uses: actions/cache/restore@abc\n",
  }],
  ['step-level timeout-minutes masking a missing job-level timeout', {
    'extra.yml': "jobs:\n  build:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    steps:\n      - run: echo ok\n        timeout-minutes: 20\n",
  }],
  ['second unguarded actions/cache/restore step after a guarded restore', {
    'extra.yml': "jobs:\n  build:\n    runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && 'tart-macos-26' || 'macos-26' }}\n    timeout-minutes: 20\n    steps:\n      - if: runner.environment == 'github-hosted'\n        uses: actions/cache/restore@abc\n      - uses: actions/cache/restore@def\n",
  }],
]) {
  test(`workflow-wide self-hosted scan rejects ${name}`, () => {
    assert.throws(() => validateSelfHostedWorkflows(injected), assert.AssertionError);
  });
}
