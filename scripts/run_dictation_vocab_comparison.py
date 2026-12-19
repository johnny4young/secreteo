#!/usr/bin/env python3
"""Score paired personal-vocabulary recall observations per engine and language."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

sys.path.append(str(Path(__file__).resolve().parent))  # after stdlib: -I omits this folder

import dictation_benchmark as benchmark
import dictation_corpus as corpus
from materialize_dictation_corpus import publish_json

KIND = 'dictation-vocabulary-recall-observation'


def _validate_records(records):
    corpus.require(type(records) is list and len(records) > 0, 'vocabulary observation has no records')
    for rec in records:
        corpus.require(type(rec) is dict, 'malformed vocabulary record')
        for key in ('caseID', 'familyID', 'cohort', 'split', 'language', 'reference',
                    'vocabulary', 'falseInsertionPool', 'hypotheses'):
            corpus.require(key in rec, f'missing key {key} in vocabulary record')
        corpus.require(type(rec['hypotheses']) is dict and 'raw' in rec['hypotheses']
                       and 'postRule' in rec['hypotheses'], 'vocabulary record lacks raw/postRule hypotheses')


def score_observation(document, *, seed=0, iterations=2000):
    corpus.require(type(document) is dict and document.get('kind') == KIND
                   and document.get('schemaVersion') == 1, 'unsupported vocabulary observation format')
    engines = document.get('engines')
    corpus.require(type(engines) is list and len(engines) > 0, 'observation has no engines')

    results = []
    for entry in engines:
        corpus.require(type(entry) is dict and isinstance(entry.get('engine'), str)
                       and entry['engine'].strip(), 'invalid engine entry')
        if entry.get('skippedReason'):
            results.append({
                'engine': entry['engine'],
                'revision': entry.get('revision', ''),
                'skippedReason': entry['skippedReason'],
                'overall': None,
                'byLanguage': {},
            })
            continue
        wo = entry.get('withoutVocabulary')
        wi = entry.get('withVocabulary')
        _validate_records(wo)
        _validate_records(wi)
        stages = ['raw', 'postRule']
        if all('postPolish' in r['hypotheses'] for r in wo) and all('postPolish' in r['hypotheses'] for r in wi):
            stages.append('postPolish')

        overall = benchmark.summarize_vocabulary_comparison(
            wo, wi, stages=tuple(stages), seed=seed, iterations=iterations)
        by_language = {}
        languages = sorted({r['language'] for r in wo})
        for lang in languages:
            wo_l = [r for r in wo if r['language'] == lang]
            wi_l = [r for r in wi if r['language'] == lang]
            if wo_l and wi_l:
                by_language[lang] = benchmark.summarize_vocabulary_comparison(
                    wo_l, wi_l, stages=tuple(stages), seed=seed, iterations=iterations)

        results.append({
            'engine': entry['engine'],
            'revision': entry.get('revision', ''),
            'skippedReason': None,
            'overall': overall,
            'byLanguage': by_language,
        })

    return {
        'kind': 'dictation-vocabulary-recall-comparison',
        'schemaVersion': 1,
        'corpusSHA256': document.get('corpusSHA256'),
        'manifestSHA256': document.get('manifestSHA256'),
        'engines': results,
    }


def render_markdown(report):
    lines = [
        '| Engine | Stage | Without vocab | With vocab | Delta (95% CI) | False ins. (wo / wi) | Verdict |',
        '|---|---|---:|---:|---:|---:|---|',
    ]
    for entry in report['engines']:
        if entry['skippedReason']:
            lines.append(f"| `{entry['engine']}` | — | skipped (`{entry['skippedReason']}`) | — | — | — | skipped |")
            continue
        for stage, data in entry['overall']['stages'].items():
            wo = data['withoutVocabulary']
            wi = data['withVocabulary']
            delta = data['pairedDelta']
            wo_s = f"{wo['exactMatches']}/{wo['declaredOccurrences']} ({100 * wo['recall']:.1f}%)" if wo['recall'] is not None else 'n/a'
            wi_s = f"{wi['exactMatches']}/{wi['declaredOccurrences']} ({100 * wi['recall']:.1f}%)" if wi['recall'] is not None else 'n/a'
            if delta['delta'] is not None and delta['ci95Lower'] is not None:
                d_s = f"{100 * delta['delta']:+.1f} pp [{100 * delta['ci95Lower']:+.1f}, {100 * delta['ci95Upper']:+.1f}]"
            else:
                d_s = 'n/a'
            lines.append(
                f"| `{entry['engine']}` | `{stage}` | {wo_s} | {wi_s} | {d_s} | "
                f"{wo['falseInsertions']} / {wi['falseInsertions']} | `{data['verdict']}` |"
            )
    return '\n'.join(lines) + '\n'


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--observations', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='New owner-only JSON summary')
    parser.add_argument('--markdown', type=Path, help='Optional Markdown table output')
    parser.add_argument('--seed', type=int, default=0)
    parser.add_argument('--iterations', type=int, default=2000)
    args = parser.parse_args(argv)
    try:
        corpus.require(args.observations.is_file() and not args.observations.is_symlink(),
                       'observations input must be a regular file')
        document, _ = corpus.read_json(args.observations, maximum_bytes=8_000_000)
        summary = score_observation(document, seed=args.seed, iterations=args.iterations)
        publish_json(args.output, summary)
        if args.markdown is not None:
            args.markdown.write_text(render_markdown(summary), encoding='utf-8')
        print(render_markdown(summary), end='')
        return 0
    except (corpus.CorpusError, OSError, TypeError, KeyError, ValueError) as error:
        print(f'dictation vocab comparison: {error}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
