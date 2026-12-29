#!/usr/bin/env node
import { readFileSync, realpathSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const CI = [
  '.github/workflows/ci.yml', '.github/workflows/build-cache.yml',
  'scripts/ci_changes.mjs', 'scripts/ci_gate.mjs', 'scripts/ci_reuse_gate.mjs',
  'scripts/ci_swift_cache_key.mjs', 'scripts/ci_swift_source_stamps.py',
  'scripts/run-swift-tests.sh', 'scripts/run_xctest_pool.mjs', 'scripts/xctest_class_seconds.json',
  'scripts/verify-ci-toolchain.sh',
];
// Paths read by Swift unit tests or controlling Swift compilation must always run unit,
// even when a broader pattern below (such as *.md or scripts/*) would otherwise skip them.
const CODE_REQUIRED = ['THIRD-PARTY-NOTICES.md', 'Sources/*', 'Fixtures/*', 'Apps/*', ...CI];
const NO_CODE = [
  'docs/*', '*.md', 'LICENSE', 'site/*', '.github/ISSUE_TEMPLATE/*',
  'project.yml', 'Makefile', '.gitignore', '.swiftlint.yml',
  'Tests/Tooling/*', 'Tests/SecreteoUITests/*', 'Tests/MacOS15Smoke/*', 'Tests/Plans/*', 'spikes/*', 'packaging/*',
  '.github/CODEOWNERS', '.github/FUNDING.yml', '.github/centinela.json', '.github/dependabot.yml',
  '.github/pull_request_template.md',
  '.github/workflows/centinela.yml', '.github/workflows/centinela-execute.yml',
  '.github/workflows/nightly.yml', '.github/workflows/pages.yml',
  '.github/workflows/release.yml', '.github/workflows/update-cask.yml',
  'scripts/*',
];
const UPDATE_SEAM = [
  'Sources/DictationSession/*', 'Sources/DictationOwnership/*',
  'Package.swift', 'Package.resolved', 'Apps/Secreteo/SparkleUpdater.swift',
  'scripts/package-release.sh', 'scripts/release-dryrun.sh', 'scripts/verify_release.py',
  ...CI,
];
const DELIVERY = ['Sources/DictationSession/Delivery/*', 'Sources/DictationSession/Triggers/*',
  'Tests/DictationSessionTests/Delivery/*', 'Tests/DictationSessionTests/Triggers/*',
  'spikes/tcc-adhoc/*', 'scripts/run-signed-handoff.sh', ...CI];
const RELEASE = ['scripts/package-release.sh', 'scripts/sign-app.sh', 'scripts/release-dryrun.sh',
  'scripts/generate-appcast.sh', 'scripts/verify_release.py', 'scripts/verify_appcast.py',
  'scripts/verify-ed-signature.swift', 'scripts/smoke-launch.sh', 'scripts/verify-macos-15.sh',
  'scripts/enable-gatekeeper.sh', 'scripts/fetch-sparkle.sh', 'scripts/throwaway-sparkle-key.swift',
  'scripts/install-ci-xcodegen.sh', 'Tests/MacOS15Smoke/*', 'project.yml',
  'Apps/Secreteo/Info.plist', 'Apps/Secreteo/Secreteo.entitlements',
  'Apps/Secreteo/SecreteoMain.swift', 'Apps/Secreteo/SparkleUpdater.swift',
  'Sources/DictationSession/DictationFeature+UpdateDryRun.swift', ...CI];

// fnmatch semantics: * and ? also match separators and newlines.
export const glob = pattern => new RegExp(`^${pattern.replace(/[\\^$.|+()[\]{}]/g, '\\$&')
  .replaceAll('*', '[\\s\\S]*').replaceAll('?', '[\\s\\S]')}$`);
const [codeRequired, noCode, updateSeam, delivery, release] = [CODE_REQUIRED, NO_CODE, UPDATE_SEAM, DELIVERY, RELEASE]
  .map(patterns => patterns.map(glob));
const matches = (path, patterns) => patterns.some(pattern => pattern.test(path));
// Python's str.strip() set; BOM is not whitespace.
const space = String.raw`[\t-\r\u001c-\u0020\u0085\p{Zs}\u2028\u2029]`;
const whitespace = new RegExp(`^${space}+|${space}+$`, 'gu');

export function classify(paths) {
  if (!paths.length) return { code: true, update_seam: true, delivery: true, release: true };
  return {
    code: paths.some(path => matches(path, codeRequired) || !matches(path, noCode)),
    update_seam: paths.some(path => matches(path, updateSeam)),
    delivery: paths.some(path => matches(path, delivery)),
    release: paths.some(path => matches(path, release)),
  };
}

export function main(args, input = '') {
  const paths = args.length ? args : input.split(/\r\n|\r|\n/).map(line => line.replace(whitespace, '')).filter(Boolean);
  return Object.entries(classify(paths)).map(([name, value]) => `${name}=${value}\n`).join('');
}

function isMain() {
  const entry = process.argv[1];
  if (!entry || entry === '-') return false;
  try { return realpathSync(entry) === fileURLToPath(import.meta.url); }
  catch { return false; }
}

if (isMain()) {
  try {
    const args = process.argv.slice(2);
    const input = args.length ? '' : new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(0));
    process.stdout.write(main(args, input));
  } catch {
    console.error('Could not classify changed paths.');
    process.exitCode = 1;
  }
}
