import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import {
  BUILD_CONTRACT,
  COMMANDS,
  cacheKey,
  commandOutput,
  graphPrefix,
  main,
  manifestPrefix,
  toolchainPrefix,
} from '../../scripts/ci_swift_cache_key.mjs';

const COMMIT = 'a'.repeat(40);

function withWorkspace(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'swift-cache-key-'));
  try {
    writeFileSync(join(dir, 'Package.swift'), '// manifest\n');
    writeFileSync(join(dir, 'Package.resolved'), '{"pins":[]}\n');
    const baseOptions = {
      env: { DEVELOPER_DIR: dir, ImageOS: 'macos26', ImageVersion: '20261123.0526.1' },
      runCommand: command => command.join(' '),
      machine: () => 'arm64',
    };
    return fn(dir, baseOptions);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function captureIO() {
  let out = '';
  let err = '';
  return {
    stdout: { write(chunk) { out += chunk; } },
    stderr: { write(chunk) { err += chunk; } },
    get out() { return out; },
    get err() { return err; },
  };
}

test('key is deterministic, bounded, and safe for GITHUB_OUTPUT', () => withWorkspace((dir, opts) => {
  const first = cacheKey(dir, COMMIT, opts);
  assert.equal(first, cacheKey(dir, COMMIT, opts));
  assert.match(first, /^swiftpm-build-v2-[a-f0-9]{32}-[a-f0-9]{16}-[a-f0-9]{16}-[0-9a-f]{40}$/);
  assert.ok(first.length < 256);
}));

test('each commit sits under manifest_prefix and graph_prefix', () => withWorkspace((dir, opts) => {
  const manifest = manifestPrefix(dir, opts);
  const graph = graphPrefix(dir, opts);
  const key = cacheKey(dir, COMMIT, opts);
  assert.ok(graph.startsWith(manifest));
  assert.equal(key, graph + COMMIT);
  for (const bad of ['', 'A'.repeat(40), 'a'.repeat(39), 'a'.repeat(41), 'refs/heads/main', `${COMMIT}\nkey=x`]) {
    assert.throws(() => cacheKey(dir, bad, opts));
  }
}));

test('a changed Package.swift changes manifest_prefix; a changed Package.resolved keeps manifest_prefix', () => withWorkspace((dir, opts) => {
  const baseManifest = manifestPrefix(dir, opts);
  const baseGraph = graphPrefix(dir, opts);

  const resolvedFile = join(dir, 'Package.resolved');
  const origResolved = readFileSync(resolvedFile);
  writeFileSync(resolvedFile, '{"pins":[{"identity":"x"}]}\n');
  assert.equal(manifestPrefix(dir, opts), baseManifest);
  assert.notEqual(graphPrefix(dir, opts), baseGraph);
  writeFileSync(resolvedFile, origResolved);

  const manifestFile = join(dir, 'Package.swift');
  writeFileSync(manifestFile, '// changed manifest\n');
  assert.notEqual(manifestPrefix(dir, opts), baseManifest);
  assert.notEqual(graphPrefix(dir, opts), baseGraph);
}));

test('flags, ImageOS, architecture, DEVELOPER_DIR, workspace and every tool command invalidate the key', () => withWorkspace((dir, opts) => {
  const baseline = cacheKey(dir, COMMIT, opts);
  assert.notEqual(cacheKey(dir, COMMIT, { ...opts, buildContract: { ...BUILD_CONTRACT, flags: [] } }), baseline);
  assert.notEqual(cacheKey(dir, COMMIT, { ...opts, env: { ...opts.env, ImageOS: 'macos27' } }), baseline);
  assert.notEqual(cacheKey(dir, COMMIT, { ...opts, machine: () => 'x86_64' }), baseline);
  const otherXcode = join(dir, 'other-xcode');
  mkdirSync(otherXcode);
  assert.notEqual(cacheKey(dir, COMMIT, { ...opts, env: { ...opts.env, DEVELOPER_DIR: otherXcode } }), baseline);
  assert.notEqual(cacheKey(dir, COMMIT, { ...opts, realpath: p => (p === dir ? '/other/workspace' : p) }), baseline);
  for (const changed of COMMANDS) {
    const target = changed.join(' ');
    const mutated = cacheKey(dir, COMMIT, {
      ...opts,
      runCommand: cmd => (cmd.join(' ') === target ? 'changed' : cmd.join(' ')),
    });
    assert.notEqual(mutated, baseline, target);
  }
}));

test('ImageVersion patch rollout and first-party source changes keep the toolchain prefix', () => withWorkspace((dir, opts) => {
  const before = cacheKey(dir, COMMIT, { ...opts, env: { ...opts.env, ImageVersion: '20261123.1' } });
  const after = cacheKey(dir, COMMIT, { ...opts, env: { ...opts.env, ImageVersion: '20261130.2' } });
  assert.equal(before, after);
  mkdirSync(join(dir, 'Sources'));
  writeFileSync(join(dir, 'Sources/A.swift'), 'let x = 1\n');
  assert.equal(cacheKey(dir, COMMIT, opts), before);
}));

test('missing DEVELOPER_DIR, missing manifest, or failed tool command fails closed', () => withWorkspace((dir, opts) => {
  assert.throws(() => cacheKey(dir, COMMIT, { ...opts, env: { ...opts.env, DEVELOPER_DIR: '' } }));
  assert.throws(() => cacheKey(dir, COMMIT, { ...opts, runCommand: () => { throw new Error('xcrun failed'); } }));
  unlinkSync(join(dir, 'Package.resolved'));
  assert.throws(() => cacheKey(dir, COMMIT, opts));
}));

test('CLI reads the toolchain once and emits manifest_prefix, graph_prefix, key', () => withWorkspace((dir, opts) => {
  let calls = 0;
  const io = captureIO();
  const code = main(['--commit', COMMIT], {
    root: dir,
    ...opts,
    ...io,
    prefixOf: (...args) => { calls += 1; return toolchainPrefix(...args); },
  });
  assert.equal(code, 0);
  assert.equal(calls, 1);
  assert.equal(
    io.out,
    `manifest_prefix=${manifestPrefix(dir, opts)}\ngraph_prefix=${graphPrefix(dir, opts)}\nkey=${cacheKey(dir, COMMIT, opts)}\n`,
  );

  const failIO = captureIO();
  assert.equal(main(['--commit', 'not-a-sha'], { root: dir, ...opts, ...failIO }), 1);
  assert.match(failIO.err, /Cannot identify Swift build cache/);
}));

test('commandOutput enforces timeout and rejects empty output', () => {
  let seen = null;
  assert.equal(commandOutput(['xcrun', 'swift', '--version'], (file, args, options) => {
    seen = { file, args, options };
    return 'Swift 6.3.3\n';
  }), 'Swift 6.3.3');
  assert.equal(seen.file, 'xcrun');
  assert.deepEqual(seen.args, ['swift', '--version']);
  assert.equal(seen.options.timeout, 30_000);
  assert.throws(() => commandOutput(['xcrun'], () => '  \n'));
});
