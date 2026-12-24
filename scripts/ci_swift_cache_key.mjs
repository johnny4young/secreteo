#!/usr/bin/env node
// Identify compatible CI SwiftPM build state; never identify passing tests.

import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readFileSync, realpathSync, statSync} from 'node:fs';
import {machine as osMachine} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));

// Compiled state depends on these flags. Tooling tests tie them to the workflows;
// bump the version when what a seed holds changes.
export const BUILD_CONTRACT = Object.freeze({
  version: 2,
  flags: Object.freeze([
    '--only-use-versions-from-resolved-file',
    '-Xswiftc',
    '-warnings-as-errors',
  ]),
});

export const COMMANDS = Object.freeze([
  Object.freeze(['sw_vers', '-productVersion']),
  Object.freeze(['sw_vers', '-buildVersion']),
  Object.freeze(['xcodebuild', '-version']),
  Object.freeze(['xcrun', 'swift', '--version']),
  Object.freeze(['xcrun', '--sdk', 'macosx', '--show-sdk-path']),
  Object.freeze(['xcrun', '--sdk', 'macosx', '--show-sdk-build-version']),
]);

function canonicalJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map(canonicalJson).join(',')}]`;
  }
  if (value !== null && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    return `{${keys.map(key => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

export function commandOutput(command, exec = execFileSync) {
  const stdout = exec(command[0], command.slice(1), {
    encoding: 'utf8',
    timeout: 30_000,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const value = String(stdout ?? '').trim();
  if (!value) {
    throw new Error(`Empty cache identity from ${command[0]}`);
  }
  return value;
}

function isDirectory(path) {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function fileDigest(root, name) {
  return createHash('sha256')
    .update(name)
    .update('\0')
    .update(readFileSync(join(root, name)))
    .update('\0')
    .digest('hex')
    .slice(0, 16);
}

export function toolchainPrefix(root, options = {}) {
  const {
    env = process.env,
    runCommand = commandOutput,
    machine = osMachine,
    realpath = realpathSync,
    buildContract = BUILD_CONTRACT,
  } = options;
  const developer = env.DEVELOPER_DIR || '';
  if (!developer || !isDirectory(developer)) {
    throw new Error('DEVELOPER_DIR must identify an installed Xcode');
  }
  // ImageVersion is omitted: GitHub rolls runner patches with identical macOS/Xcode/SDK builds.
  const identity = {
    schema: 2,
    contract: buildContract,
    workspace: realpath(root),
    developer: realpath(developer),
    architecture: machine(),
    runnerImage: env.ImageOS || '',
    tools: COMMANDS.map(command => runCommand(command)),
  };
  const digest = createHash('sha256').update(canonicalJson(identity)).digest('hex').slice(0, 32);
  return `swiftpm-build-v2-${digest}-`;
}

export function manifestPrefix(root, options = {}) {
  return `${toolchainPrefix(root, options)}${fileDigest(root, 'Package.swift')}-`;
}

export function graphPrefix(root, options = {}) {
  return `${manifestPrefix(root, options)}${fileDigest(root, 'Package.resolved')}-`;
}

export function checkedCommit(commit) {
  if (typeof commit !== 'string' || !/^[0-9a-f]{40}$/.test(commit)) {
    throw new Error('The cache commit must be a full lowercase SHA-1');
  }
  return commit;
}

export function cacheKey(root, commit, options = {}) {
  return graphPrefix(root, options) + checkedCommit(commit);
}

function parseArgs(argv) {
  const parsed = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (flag !== '--commit' || value === undefined || flag in parsed) {
      throw new Error('Usage: ci_swift_cache_key.mjs --commit <sha>');
    }
    parsed[flag] = value;
  }
  if (!parsed['--commit']) {
    throw new Error('Missing required --commit');
  }
  return {commit: parsed['--commit']};
}

export function main(argv = process.argv.slice(2), options = {}) {
  const {
    root = ROOT,
    stdout = process.stdout,
    stderr = process.stderr,
    prefixOf = toolchainPrefix,
    digestOf = fileDigest,
    ...rest
  } = options;
  try {
    const {commit} = parseArgs(argv);
    const base = prefixOf(root, rest);
    const manifest = `${base}${digestOf(root, 'Package.swift')}-`;
    const graph = `${manifest}${digestOf(root, 'Package.resolved')}-`;
    const checked = checkedCommit(commit);
    stdout.write(`manifest_prefix=${manifest}\ngraph_prefix=${graph}\nkey=${graph}${checked}\n`);
    return 0;
  } catch (error) {
    stderr.write(`Cannot identify Swift build cache: ${error?.message ?? error}\n`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
