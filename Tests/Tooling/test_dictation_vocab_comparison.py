"""Unit tests for the paired personal-vocabulary recall comparison CLI."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / 'scripts'))
import run_dictation_vocab_comparison as runner  # noqa: E402


def sample_observation():
    return {
        'kind': 'dictation-vocabulary-recall-observation',
        'schemaVersion': 1,
        'corpusSHA256': 'a' * 64,
        'manifestSHA256': 'b' * 64,
        'engines': [
            {
                'engine': 'parakeet-ultra',
                'revision': 'rev-1',
                'skippedReason': None,
                'withoutVocabulary': [
                    {
                        'caseID': 'vocab-en-project-brands.clean',
                        'familyID': 'vocab-en-project-brands',
                        'cohort': 'vocabulary',
                        'split': 'tuning',
                        'language': 'en',
                        'reference': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                        'vocabulary': ['Secreteo', 'Portavoz', 'Herdr'],
                        'falseInsertionPool': ['Kubernetes'],
                        'hypotheses': {
                            'raw': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                            'postRule': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                        },
                    },
                    {
                        'caseID': 'en-payment-negation.clean',
                        'familyID': 'en-payment-negation',
                        'cohort': 'en',
                        'split': 'tuning',
                        'language': 'en',
                        'reference': 'Do not authorize the payment until I confirm it.',
                        'vocabulary': [],
                        'falseInsertionPool': ['Secreteo', 'Portavoz', 'Herdr', 'Kubernetes'],
                        'hypotheses': {
                            'raw': 'Do not authorize the payment until I confirm it.',
                            'postRule': 'Do not authorize the payment until I confirm it.',
                        },
                    },
                ],
                'withVocabulary': [
                    {
                        'caseID': 'vocab-en-project-brands.clean',
                        'familyID': 'vocab-en-project-brands',
                        'cohort': 'vocabulary',
                        'split': 'tuning',
                        'language': 'en',
                        'reference': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                        'vocabulary': ['Secreteo', 'Portavoz', 'Herdr'],
                        'falseInsertionPool': ['Kubernetes'],
                        'hypotheses': {
                            'raw': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                            'postRule': 'Secret to you imports dictionaries from Portavoz while Herdr runs local checks.',
                        },
                    },
                    {
                        'caseID': 'en-payment-negation.clean',
                        'familyID': 'en-payment-negation',
                        'cohort': 'en',
                        'split': 'tuning',
                        'language': 'en',
                        'reference': 'Do not authorize the payment until I confirm it.',
                        'vocabulary': [],
                        'falseInsertionPool': ['Secreteo', 'Portavoz', 'Herdr', 'Kubernetes'],
                        'hypotheses': {
                            'raw': 'Do not authorize the payment until I confirm it.',
                            'postRule': 'Do not authorize the payment until I confirm it.',
                        },
                    },
                ],
            },
            {
                'engine': 'apple-speech-dictation',
                'revision': 'en_US+es_MX',
                'skippedReason': 'dictation-transcriber-assets-not-installed',
                'withoutVocabulary': [],
                'withVocabulary': [],
            },
        ],
    }


class DictationVocabComparisonTests(unittest.TestCase):
    def test_scores_paired_conditions_per_engine_and_preserves_skipped_engines(self):
        report = runner.score_observation(sample_observation(), seed=1, iterations=200)
        self.assertEqual(report['kind'], 'dictation-vocabulary-recall-comparison')
        self.assertEqual(len(report['engines']), 2)
        ultra = report['engines'][0]
        self.assertEqual(ultra['overall']['stages']['raw']['withoutVocabulary']['exactMatches'], 0)
        self.assertEqual(ultra['overall']['stages']['postRule']['withVocabulary']['exactMatches'], 2)
        self.assertAlmostEqual(ultra['overall']['stages']['postRule']['withVocabulary']['recall'], 2 / 3)
        self.assertEqual(ultra['overall']['stages']['postRule']['withVocabulary']['falseInsertions'], 0)
        self.assertEqual(report['engines'][1]['skippedReason'], 'dictation-transcriber-assets-not-installed')
        table = runner.render_markdown(report)
        self.assertIn('`parakeet-ultra`', table)
        self.assertIn('`apple-speech-dictation`', table)

    def test_cli_fails_closed_on_empty_engines_and_writes_summary_on_valid_input(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            empty_path = root / 'empty.json'
            empty_path.write_text(json.dumps({
                'kind': 'dictation-vocabulary-recall-observation',
                'schemaVersion': 1,
                'engines': [],
            }))
            out_empty = root / 'empty-out.json'
            bad = subprocess.run(
                [sys.executable, '-I', str(ROOT / 'scripts/run_dictation_vocab_comparison.py'),
                 '--observations', str(empty_path), '--output', str(out_empty)],
                capture_output=True, text=True, timeout=10, check=False)
            self.assertEqual(bad.returncode, 2)
            self.assertFalse(out_empty.exists())

            valid_path = root / 'valid.json'
            valid_path.write_text(json.dumps(sample_observation()))
            out_valid = root / 'valid-out.json'
            ok = subprocess.run(
                [sys.executable, '-I', str(ROOT / 'scripts/run_dictation_vocab_comparison.py'),
                 '--observations', str(valid_path), '--output', str(out_valid), '--iterations', '200'],
                capture_output=True, text=True, timeout=10, check=False)
            self.assertEqual(ok.returncode, 0, ok.stderr)
            self.assertTrue(out_valid.is_file())
            self.assertIn('parakeet-ultra', ok.stdout)


if __name__ == '__main__':
    unittest.main()
