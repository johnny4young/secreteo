import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const SCRIPT = join(ROOT, 'scripts/run-swift-tests.sh');

const FAKE_SWIFT = `#!/bin/sh
echo "swift $*" >> "$FAKE_TRACE"
echo "width:\${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-unset} swift $1 $2" >> "$FAKE_TRACE.width"
case "$1" in
  build)
    if [ "$2" = "--show-bin-path" ]; then
      echo "$FAKE_BIN"
      exit 0
    fi
    exit 0
    ;;
  test)
    if [ "$2" = "list" ]; then
      printf '%s\n' "$FAKE_LISTING"
      exit 0
    fi
    for arg in "$@"; do
      if [ "$arg" = "--disable-xctest" ]; then
        printf '%s\n' "$FAKE_ST_OUTPUT"
        exit "\${FAKE_ST_EXIT:-0}"
      fi
    done
    echo "passthrough:$*"
    exit 0
    ;;
esac
exit 0
`;

const FAKE_XCRUN = `#!/bin/sh
echo "Test Suite 'Selected tests' started at 2026-12-24 00:00:00.000."
echo "Test Suite 'AlphaTests' started at 2026-12-24 00:00:00.000."
verdict=passed
[ "\${FAKE_XC_FAIL:-0}" = 0 ] || verdict=failed
echo "Test Suite 'AlphaTests' $verdict at 2026-12-24 00:00:00.100."
echo "\t Executed 1 test, with \${FAKE_XC_FAIL:-0} failures (0 unexpected) in 0.1 (0.1) seconds"
exit "\${FAKE_XC_FAIL:-0}"
`;

function withFakeEnv(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'run-swift-tests-'));
  try {
    const bin = join(dir, 'bin');
    const products = join(dir, 'products');
    mkdirSync(bin);
    mkdirSync(join(products, 'DemoTests.xctest'), { recursive: true });
    writeFileSync(join(bin, 'swift'), FAKE_SWIFT, 'utf8');
    chmodSync(join(bin, 'swift'), 0o755);
    writeFileSync(join(bin, 'xcrun'), FAKE_XCRUN, 'utf8');
    chmodSync(join(bin, 'xcrun'), 0o755);

    const trace = join(dir, 'trace.log');
    const run = (args = [], extraEnv = {}) => spawnSync('bash', [SCRIPT, ...args], {
      cwd: ROOT,
      encoding: 'utf8',
      timeout: 15_000,
      env: {
        ...process.env,
        PATH: `${bin}:${process.env.PATH}`,
        FAKE_BIN: products,
        FAKE_TRACE: trace,
        FAKE_LISTING: 'DemoTests.AlphaTests/testOne\nDemoTests.BetaSuite/works()',
        FAKE_ST_OUTPUT: '✔ Test run with 1 test in 1 suite passed after 0.01 seconds.',
        FAKE_ST_EXIT: '0',
        FAKE_XC_FAIL: '0',
        SECRETEO_SWIFT_TEST_WORKERS: '2',
        ...extraEnv,
      },
    });
    return fn({ run, trace });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('builds once then runs pooled XCTest and Swift Testing without rebuilding', () => withFakeEnv(({ run, trace }) => {
  const res = run(['--only-use-versions-from-resolved-file']);
  assert.equal(res.status, 0, res.stderr);
  assert.match(res.stdout, /XCTest classes: 1; cases: 1 of 1 listed/);
  assert.match(res.stdout, /Test run with 1 test in 1 suite passed/);
  const calls = readFileSync(trace, 'utf8').trim().split('\n');
  assert.deepEqual(calls, [
    'swift build --build-tests --only-use-versions-from-resolved-file',
    'swift test list --skip-build --only-use-versions-from-resolved-file',
    'swift build --show-bin-path --only-use-versions-from-resolved-file',
    'swift test --skip-build --only-use-versions-from-resolved-file --disable-xctest',
  ]);
}));

test('caps how many Swift Testing cases run at once', () => withFakeEnv(({ run, trace }) => {
  const width = () => readFileSync(`${trace}.width`, 'utf8').trim().split('\n').at(-1);
  const inherited = { SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH: '' };
  assert.equal(run([], inherited).status, 0);
  assert.equal(width(), 'width:4 swift test --skip-build');
  assert.equal(run([], { SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH: '9' }).status, 0);
  assert.equal(width(), 'width:9 swift test --skip-build');
}));

test('fails when Swift Testing exits 0 without running any tests', () => withFakeEnv(({ run }) => {
  const res = run([], { FAKE_ST_OUTPUT: 'Test run with 0 tests in 0 suites passed after 0.001 seconds.' });
  assert.equal(res.status, 2);
  assert.match(res.stderr, /Swift Testing ran no tests/);
}));

test('propagates XCTest failure even when Swift Testing passes', () => withFakeEnv(({ run }) => {
  const res = run([], { FAKE_XC_FAIL: '1' });
  assert.equal(res.status, 1);
  assert.match(res.stdout, /FAILED XCTest class: DemoTests\.AlphaTests/);
}));

test('propagates Swift Testing failure even when XCTest passes', () => withFakeEnv(({ run }) => {
  const res = run([], { FAKE_ST_EXIT: '1' });
  assert.equal(res.status, 1);
}));

test('targeted runs pass straight through to swift test', () => withFakeEnv(({ run }) => {
  const res = run(['--filter', 'AlphaTests']);
  assert.equal(res.status, 0, res.stderr);
  assert.match(res.stdout, /passthrough:test --filter AlphaTests/);
}));
