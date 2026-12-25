import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import { lineOf, readSwiftSources } from './swift_sources.mjs';

const REPO = fileURLToPath(new URL('../..', import.meta.url));
const HELPER = 'Sources/Polish/LoopbackURLSession.swift';
const SESSION = /(?<![\p{L}\p{N}_])URLSession(?:\s*\.\s*(?:shared|init)(?![\p{L}\p{N}_])|[?!]?\s*=\s*\.|\s*\()/gu;
// Implicit members too: models(session: .shared) never names the type.
const SHARED = /\.\s*shared(?![\p{L}\p{N}_])/gu;
// Code after a leading /* */ still counts.
const COMMENT = /^\s*(?:\/\/|\/\*(?!.*\*\/\s*\S)|\*)/u;

function offenders(files) {
  return files.filter(([name]) => name !== HELPER).flatMap(([name, text]) => {
    const code = text.split('\n').map(line => COMMENT.test(line) ? '' : line).join('\n');
    const patterns = name.startsWith('Sources/Polish/') ? [SESSION, SHARED] : [SESSION];
    const lines = patterns.flatMap(pattern => [...code.matchAll(pattern)].map(match => lineOf(code, match.index)));
    return [...new Set(lines)].sort((a, b) => a - b).map(line => `${name}:${line}`);
  });
}

test('only the loopback session is created in the app', () => {
  const files = readSwiftSources(REPO, ['Sources', 'Apps']);
  assert.notDeepEqual(files, [], 'an empty inventory would pass the check');
  assert.deepEqual(offenders(files), [], 'use LoopbackURLSession: any other session follows the system proxy');
  assert.ok(files.some(([name]) => name === HELPER), 'the helper this check exempts must exist');
});

test('the check catches what it guards', () => {
  for (const [name, text, expected] of [
    ['Sources/Polish/a.swift', 'init(session: URLSession = .shared) {', true],
    ['Sources/Polish/a.swift', 'try await models(session: .shared)', true],
    ['Sources/Polish/a.swift', 'self.session = LoopbackURLSession.session', false],
    ['Sources/A/a.swift', 'URLSession.shared.data(from: url)', true],
    ['Sources/A/a.swift', 'URLSession\n  .shared', true],
    ['Sources/A/a.swift', 'URLSession(configuration: .ephemeral)', true],
    ['Sources/A/a.swift', 'URLSession.init(configuration: .default)', true],
    ['Apps/A/a.swift', 'let s: URLSession = .init(configuration: c)', true],
    ['Sources/A/a.swift', 'let s: URLSession? = .shared', true],
    ['Sources/A/a.swift', 'var s: URLSession! = .shared', true],
    ['Sources/A/a.swift', '/* why */ let s = URLSession.shared', true],
    ['Sources/A/a.swift', 'URLSessionDataEgressGateway()', false],
    ['Sources/A/a.swift', 'NSWorkspace.shared.open(url)', false],
    ['Sources/A/a.swift', '// URLSession.shared', false],
    ['Sources/A/a.swift', '/* URLSession.shared */', false],
    ['Sources/A/a.swift', '/*\n * URLSession.shared\n */', false],
  ]) assert.equal(offenders([[name, text]]).length > 0, expected, text);
  assert.deepEqual(offenders([[HELPER, 'URLSession(configuration: c)']]), []);
});
