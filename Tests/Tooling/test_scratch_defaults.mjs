import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import { lineOf, readSwiftSources } from './swift_sources.mjs';

const REPO = fileURLToPath(new URL('../..', import.meta.url));
const HELPER = /(?:^|\/)Support\/ScratchDefaults\.swift$/u;
const SUITE = /(?<![\p{L}\p{N}_])UserDefaults(?:\.init)?\(\s*suiteName:/gu;

function offenders(files) {
  return files.filter(([name]) => !HELPER.test(name))
    .flatMap(([name, text]) => [...text.matchAll(SUITE)].map(match => `${name}:${lineOf(text, match.index)}`));
}

test('test defaults suites come from the scratch helper', () => {
  const files = readSwiftSources(REPO, ['Tests']);
  assert.notDeepEqual(files, [], 'an empty inventory would pass the check');
  assert.ok(files.some(([name]) => HELPER.test(name)), 'the helper this check exempts must exist');
  assert.deepEqual(offenders(files), [], 'use ScratchDefaults: a named suite leaves a plist in ~/Library/Preferences');
});

test('the check catches what it guards', () => {
  const caught = [
    ['let d = UserDefaults(suiteName: "x-\\(UUID())")!', true],
    ['try #require(UserDefaults(\n    suiteName: name))', true],
    ['UserDefaults.init(suiteName: name)', true],
    ['let d = ScratchDefaults("x").defaults', false],
    ['let d = scratchDefaults("x")', false],
    ['UserDefaults.standard.set(1, forKey: "k")', false],
    ['MyUserDefaults(suiteName: name)', false],
  ];
  for (const [text, expected] of caught) assert.equal(offenders([['Tests/A/a.swift', text]]).length > 0, expected, text);
});

test('only the helper file itself is exempt', () => {
  const call = 'UserDefaults(suiteName: name)';
  assert.deepEqual(offenders([['Tests/A/Support/ScratchDefaults.swift', call]]), []);
  assert.deepEqual(offenders([['Tests/A/ScratchDefaults.swift', call]]), ['Tests/A/ScratchDefaults.swift:1']);
  assert.deepEqual(offenders([['Tests/A/Support/ScratchDefaultsTests.swift', call]]), ['Tests/A/Support/ScratchDefaultsTests.swift:1']);
});
