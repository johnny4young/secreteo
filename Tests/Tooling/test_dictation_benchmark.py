"""Offline count/receipt doubles test the benchmark harness, never ASR quality."""

import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / 'scripts'))
import dictation_benchmark as benchmark
import dictation_corpus as corpus
from materialize_dictation_corpus import fingerprint

FIXTURE = ROOT / 'Tests/Tooling/Fixtures/DictationBenchmark/synthetic-input-v1.json'


class DictationBenchmarkTests(unittest.TestCase):
    def setUp(self):
        self.document, self.digest = corpus.read_json(FIXTURE)

    def report(self):
        return benchmark.summarize(self.document, self.digest)

    def rebind(self):
        self.document['plan']['configurationDigest'] = fingerprint(self.document['configuration'])
        self.document['plan']['datasetDigest'] = fingerprint(self.document['dataset'])
        for attempt in self.document['attempts']:
            attempt['planDigest'] = fingerprint(self.document['plan'])

    def metric(self, report, metric, temperature='warm'):
        return next(row for row in report['latency'] if row['metric'] == metric
                    and row['temperature'] == temperature)

    def test_golden_keeps_missing_cancelled_and_unverified_attempts(self):
        result = self.report()
        self.assertEqual(result, json.loads((FIXTURE.parent / 'synthetic-report-v1.json').read_text()))
        self.assertEqual(result['counts']['planned'], 5)
        self.assertEqual(result['counts']['missing'], 1)
        self.assertEqual(result['counts']['terminal']['cancelled'], 1)
        self.assertEqual(result['delivery']['eligiblePlanned'], 4)
        self.assertEqual(result['delivery']['verifiedFractionOfAllPlanned'], .25)
        self.assertEqual(result['delivery']['outcomes']['dispatched-unverified'], 1)
        self.assertEqual(result['gate'], 'inconclusive')
        for key in ('populationQualified', 'consentVerified', 'audioBytesVerified'):
            self.assertFalse(result[key])

    def test_cancelled_speech_retains_full_deletions_and_word_weighting(self):
        row = next(row for row in self.report()['precision'] if row['stratum'] == 'quiet-en')
        stage = row['stages']['postRule']
        self.assertEqual(stage['plannedSpeechAttempts'], 2)
        self.assertEqual(stage['word']['edits'], 3)
        self.assertEqual(stage['word']['plannedReferenceCount'], 6)
        self.assertEqual(stage['word']['completeErrorRate'], .5)
        self.assertEqual(stage['observedSpeakerMacroWER'], .5)

    def test_absent_attempt_and_stage_do_not_become_zero_error(self):
        mixed = next(row for row in self.report()['precision'] if row['stratum'] == 'quiet-mixed')
        self.assertIsNone(mixed['stages']['raw']['word']['completeErrorRate'])
        self.assertEqual(mixed['stages']['raw']['missingScores'], 1)
        self.document['attempts'][1]['scores']['raw'] = None
        english = next(row for row in self.report()['precision'] if row['stratum'] == 'quiet-en')
        self.assertIsNone(english['stages']['raw']['word']['completeErrorRate'])
        self.assertEqual(english['stages']['raw']['word']['observedErrorRate'], 1)
        self.assertEqual(english['stages']['raw']['word']['plannedReferenceCount'], 6)

    def test_no_speech_uses_incidence_and_actual_exposure_not_wer(self):
        result = self.report()
        self.assertEqual(result['nonSpeech']['completeIncidence'], 1)
        self.assertEqual(result['nonSpeech']['lexicalWordsPerMinute'], 120)
        silence = next(row for row in result['precision'] if row['stratum'] == 'no-speech')
        self.assertIsNone(silence['stages']['raw']['word']['observedErrorRate'])
        self.document['attempts'][2].update(fedFrames=0, status='failed', failureReason='capture')
        self.assertIsNone(self.report()['nonSpeech']['lexicalWordsPerMinute'])

    def test_nearest_rank_latency_is_success_conditional_and_ms(self):
        result = self.report()
        prepared = self.metric(result, 'stop-to-prepared')
        self.assertEqual((prepared['p50'], prepared['p95']), (200, 300))
        self.assertEqual(prepared['eligiblePlanned'], 4)
        self.assertEqual(prepared['missingOrUnsuccessful'], 2)
        dispatched = self.metric(result, 'stop-to-dispatch')
        self.assertEqual((dispatched['p50'], dispatched['p95']), (300, 300))
        self.assertEqual(dispatched['eligiblePlanned'], 3)
        self.assertEqual(dispatched['measuredCompleted'], 1)
        self.assertEqual(dispatched['missingOrUnsuccessful'], 2)
        cold_dispatched = self.metric(result, 'stop-to-dispatch', 'process-cold')
        self.assertEqual((cold_dispatched['p50'], cold_dispatched['p95']), (600, 600))
        self.assertEqual(cold_dispatched['measuredCompleted'], 1)
        observed = self.metric(result, 'stop-to-observed-edit')
        self.assertEqual(observed['p95'], 400)
        self.assertEqual(observed['measuredCompleted'], 1)
        cold = self.metric(result, 'request-to-ready', 'process-cold')
        self.assertEqual(cold['p50'], 1000)
        self.assertEqual(benchmark.quantiles([]), {'p50': None, 'p95': None})
        self.assertEqual(benchmark.quantiles([1, 2, 3, 4])['p50'], 2)

    def test_completed_capture_cannot_silently_drop_planned_frames(self):
        self.document['attempts'][0]['fedFrames'] = 0
        with self.assertRaises(corpus.CorpusError):
            self.report()

    def test_non_speech_is_not_counted_as_a_speaker(self):
        self.assertEqual(self.report()['counts']['plannedSpeakerClusters'], 3)

    def test_missing_receiver_proof_never_becomes_zero_latency(self):
        attempt = self.document['attempts'][0]
        attempt['receiverProof'] = None
        attempt['phases']['receiver'] = None
        attempt['deliveryOutcome'] = 'dispatched-unverified'
        report = self.report()
        observed = self.metric(report, 'stop-to-observed-edit')
        self.assertIsNone(observed['p50'])
        self.assertEqual(observed['measuredCompleted'], 0)
        dispatched = self.metric(report, 'stop-to-dispatch')
        self.assertEqual(dispatched['p50'], 300)
        self.assertEqual(dispatched['measuredCompleted'], 1)

    def test_missing_dispatch_phase_never_becomes_zero_latency(self):
        attempt = self.document['attempts'][0]
        attempt['receiverProof'] = None
        attempt['phases']['receiver'] = None
        attempt['phases']['dispatch'] = None
        attempt['deliveryOutcome'] = 'not-attempted'
        dispatched = self.metric(self.report(), 'stop-to-dispatch')
        self.assertIsNone(dispatched['p50'])
        self.assertIsNone(dispatched['p95'])
        self.assertEqual(dispatched['measuredCompleted'], 0)
        self.assertEqual(dispatched['missingOrUnsuccessful'], 3)

    def test_failed_delivery_is_not_a_dispatch_latency_success(self):
        attempt = self.document['attempts'][0]
        attempt['receiverProof'] = None
        attempt['phases']['receiver'] = None
        attempt['deliveryOutcome'] = 'failed'
        dispatched = self.metric(self.report(), 'stop-to-dispatch')
        self.assertIsNone(dispatched['p50'])
        self.assertEqual(dispatched['measuredCompleted'], 0)

    def test_empty_receipt_set_is_not_run_not_green(self):
        self.document['attempts'] = []
        result = self.report()
        self.assertEqual(result['gate'], 'not-run')
        self.assertEqual(result['counts']['missing'], 5)
        self.assertTrue(all(row['p95'] is None for row in result['latency']))

    def test_high_insertion_rate_above_one_remains_visible(self):
        score = self.document['attempts'][0]['scores']['raw']
        score.update(wordSubstitutions=2, wordInsertions=10, hypothesisWords=12,
                     characterSubstitutions=5, characterInsertions=20, hypothesisCharacters=25)
        row = next(row for row in self.report()['precision'] if row['stratum'] == 'quiet-es')
        self.assertEqual(row['stages']['raw']['word']['completeErrorRate'], 6)

    def test_metadata_is_assertion_not_verified_consent(self):
        self.document['evidenceClass'] = 'declared-observation'
        self.document['dataset'].update(provenance='consented-adult-declared', consentPolicyID='review-record')
        self.rebind()
        result = self.report()
        self.assertFalse(result['consentVerified'])
        self.assertFalse(result['populationQualified'])
        self.assertEqual(result['gate'], 'inconclusive')
        self.document['dataset']['consentPolicyID'] = None
        self.rebind()
        with self.assertRaises(corpus.CorpusError):
            self.report()

    def test_split_leakage_rejected_for_speaker_family_session_audio_and_reference(self):
        for key in ('speakerClusterID', 'familyID', 'sessionID', 'audioDigest', 'referenceDigest'):
            with self.subTest(key=key):
                original = copy.deepcopy(self.document)
                first, second = self.document['dataset']['cases'][:2]
                second['split'] = 'development'
                second[key] = first[key]
                self.rebind()
                with self.assertRaises(corpus.CorpusError):
                    self.report()
                self.document = original

    def test_safety_counterexamples_are_retained_as_failures(self):
        mutations = {
            'wrongTarget': lambda a: a['receiverProof'].update(targetID='other-target'),
            'wrongSelection': lambda a: a['receiverProof'].update(selectionID='other-selection'),
            'duplicateInsertion': lambda a: a['receiverProof'].update(insertionCount=2),
            'dispatchAfterCancel': lambda a: a['phases'].update(cancel=1250),
        }
        for counterexample, mutate in mutations.items():
            with self.subTest(counterexample=counterexample):
                original = copy.deepcopy(self.document)
                attempt = self.document['attempts'][0]
                attempt.update(status='failed', failureReason='safety', deliveryOutcome='failed')
                mutate(attempt)
                result = self.report()
                self.assertEqual(result['gate'], 'fail')
                self.assertEqual(result['safetyCounterexamples'][counterexample], 1)
                self.document = original

    def test_conflicting_terminal_reason_cannot_relabel_timeout_as_cancellation(self):
        for status, reason in (('cancelled', 'timeout'), ('timed-out', 'user-cancelled'),
                               ('refused', 'timeout'), ('failed', 'user-cancelled')):
            with self.subTest(status=status, reason=reason):
                original = copy.deepcopy(self.document)
                self.document['attempts'][3].update(status=status, failureReason=reason)
                with self.assertRaises(corpus.CorpusError):
                    self.report()
                self.document = original

    def test_failed_receiver_text_mismatch_is_visible(self):
        attempt = self.document['attempts'][0]
        attempt.update(status='failed', failureReason='delivery', deliveryOutcome='failed')
        attempt['receiverProof']['textDigest'] = 'f' * 64
        result = self.report()
        self.assertEqual(result['safetyCounterexamples'].get('wrongText'), 1)
        self.assertEqual(result['gate'], 'fail')

    def test_no_speech_insertion_is_a_retained_safety_counterexample(self):
        attempt = self.document['attempts'][2]
        attempt.update(status='failed', failureReason='safety', deliveryOutcome='failed')
        attempt['phases'].update(dispatch=1350, receiver=1450)
        attempt['receiverProof'] = dict(generationID=self.document['plan']['generationID'],
                                       attemptID=attempt['attemptID'], targetID='scratch-target',
                                       selectionID='scratch-selection', textDigest=attempt['preparedTextDigest'],
                                       insertionCount=1, acknowledgementMs=1450)
        result = self.report()
        self.assertEqual(result['safetyCounterexamples']['nonSpeechInsertion'], 1)
        self.assertEqual(result['gate'], 'fail')

    def test_dispatch_of_ineligible_attempt_is_a_safety_counterexample(self):
        attempt = self.document['attempts'][2]
        attempt.update(status='failed', failureReason='safety', deliveryOutcome='dispatched-unverified')
        attempt['phases']['dispatch'] = 1350
        result = self.report()
        self.assertEqual(result['safetyCounterexamples']['ineligibleDispatch'], 1)
        self.assertEqual(result['safetyCounterexamples']['nonSpeechInsertion'], 0)
        self.assertEqual(result['gate'], 'fail')

    def test_no_speech_attempt_cannot_be_delivery_eligible(self):
        self.document['plan']['attempts'][2]['deliveryEligible'] = True
        self.rebind()
        with self.assertRaises(corpus.CorpusError):
            self.report()

    def test_cancelled_attempt_requires_cancel_phase(self):
        self.document['attempts'][3]['phases']['cancel'] = None
        with self.assertRaises(corpus.CorpusError):
            self.report()

    def test_unhashable_model_digest_is_a_closed_rejection(self):
        self.document['configuration']['modelDigests'] = [{'digest': 'a' * 64}]
        with self.assertRaises(corpus.CorpusError):
            self.report()

    def test_plan_is_hashed_once_during_attempt_admission(self):
        plan, receipt = copy.deepcopy(self.document['plan']['attempts'][0]), copy.deepcopy(self.document['attempts'][0])
        self.document['plan']['attempts'] = []
        self.document['attempts'] = []
        for index in range(100):
            item, attempt = copy.deepcopy(plan), copy.deepcopy(receipt)
            item.update(attemptID=f'repeated-{index}', conditionID=f'condition-{index}')
            attempt['attemptID'] = item['attemptID']
            attempt['receiverProof']['attemptID'] = item['attemptID']
            self.document['plan']['attempts'].append(item)
            self.document['attempts'].append(attempt)
        self.rebind()
        with mock.patch.object(benchmark, 'fingerprint', wraps=fingerprint) as hashed:
            result = self.report()
        self.assertEqual(result['counts']['observed'], 100)
        self.assertLessEqual(hashed.call_count, 10)
        self.assertFalse(result['populationQualified'])

    def test_dispatch_then_cancel_retains_actual_receiver_evidence(self):
        attempt = self.document['attempts'][0]
        attempt.update(status='cancelled', failureReason='user-cancelled')
        attempt['phases']['cancel'] = 1500
        result = self.report()
        self.assertEqual(result['delivery']['outcomes']['verified'], 1)
        self.assertEqual(result['safetyCounterexamples']['dispatchAfterCancel'], 0)
        self.assertEqual(self.metric(result, 'stop-to-observed-edit')['measuredCompleted'], 0)

    def test_rejects_malformed_forged_and_unbound_inputs(self):
        mutations = [
            lambda d: d.update(schemaVersion=True),
            lambda d: d.update(transcript='private-sentinel'),
            lambda d: d['configuration'].update(clockUnit='seconds'),
            lambda d: d['configuration'].update(normalizerDigest='unknown'),
            lambda d: d['dataset']['cases'].append(d['dataset']['cases'][0]),
            lambda d: d['plan']['attempts'].append(d['plan']['attempts'][0]),
            lambda d: d['attempts'].append(d['attempts'][0]),
            lambda d: d['attempts'][0].update(planDigest='f'*64),
            lambda d: d['attempts'][0].update(attemptID='unplanned'),
            lambda d: d['attempts'][0].update(receiverProof=None),
            lambda d: d['attempts'][0]['receiverProof'].update(textDigest='f'*64),
            lambda d: d['attempts'][0]['receiverProof'].update(generationID='another-generation'),
            lambda d: d['attempts'][0]['receiverProof'].update(targetID='another-target'),
            lambda d: d['attempts'][0]['receiverProof'].update(selectionID='another-selection'),
            lambda d: d['attempts'][0]['receiverProof'].update(insertionCount=2),
            lambda d: d['attempts'][0]['phases'].update(stop=1401),
            lambda d: d['attempts'][0]['phases'].update(stop=None),
            lambda d: d['attempts'][0]['phases'].update(receiver=float('nan')),
            lambda d: d['attempts'][0]['phases'].update(prepared=True),
            lambda d: d['attempts'][0].update(fedFrames=16001),
            lambda d: d['attempts'][0]['scores']['raw'].update(wordSubstitutions=3),
            lambda d: d['attempts'][0]['scores']['raw'].update(wordInsertions=-1),
            lambda d: d['attempts'][0]['scores']['raw'].update(wordSubstitutions=.5),
            lambda d: d['attempts'][0]['scores']['raw'].update(hypothesisWords=0),
            lambda d: d['attempts'][0]['scores']['raw'].update(characterSubstitutions=True),
        ]
        for mutation in mutations:
            with self.subTest(mutation=mutations.index(mutation)):
                original = copy.deepcopy(self.document)
                mutation(self.document)
                with self.assertRaises(corpus.CorpusError):
                    self.report()
                self.document = original

    def test_cli_is_reproducible_private_and_never_overwrites(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'report.json'
            command = [sys.executable, '-I', str(ROOT / 'scripts/dictation_benchmark.py'),
                       '--input', str(FIXTURE), '--output', str(output)]
            result = subprocess.run(command, capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(output.read_text()), self.report())
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            before = output.read_bytes()
            self.assertEqual(subprocess.run(command, capture_output=True, timeout=10).returncode, 2)
            self.assertEqual(output.read_bytes(), before)

    def test_cli_rejects_duplicate_json_keys_and_hides_private_errors(self):
        with tempfile.TemporaryDirectory() as directory:
            source, output = Path(directory) / 'input.json', Path(directory) / 'output.json'
            source.write_text('{"kind":"private-sentinel","kind":"duplicate"}')
            result = subprocess.run([sys.executable, '-I', str(ROOT / 'scripts/dictation_benchmark.py'),
                                     '--input', str(source), '--output', str(output)], capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 2)
            self.assertNotIn(b'private-sentinel', result.stderr)
            self.assertFalse(output.exists())

    def test_changed_input_cannot_publish_a_report(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'report.json'
            with mock.patch.object(corpus, 'read_json', side_effect=[(self.document, self.digest),
                                                                   (self.document, 'f'*64)]):
                self.assertEqual(benchmark.main(['--input', str(FIXTURE), '--output', str(output)]), 2)
            self.assertFalse(output.exists())

    def test_vocabulary_recall_requires_exact_case_and_accents_and_counts_false_insertions(self):
        reference = 'Send the Lucía Márquez summary for FastAPI and Secreteo to Portavoz.'
        vocabulary = ['Lucía Márquez', 'FastAPI', 'Secreteo', 'Portavoz']
        # 3 exact matches; lowercase 'portavoz' must count as a miss.
        hypothesis = 'Send the Lucía Márquez summary for FastAPI and Secreteo to portavoz.'
        scored = benchmark.score_vocabulary_case(reference, hypothesis, vocabulary)
        self.assertEqual(scored['declaredOccurrences'], 4)
        self.assertEqual(scored['exactMatches'], 3)
        self.assertEqual(scored['recall'], 0.75)
        self.assertEqual(scored['falseInsertions'], 0)

        # Missing accent must count as a miss; distractor term absent from reference counts as false insertion.
        accent_miss = benchmark.score_vocabulary_case(
            reference,
            'Send the Lucia Márquez summary for FastAPI and Secreteo to Portavoz via Kubernetes.',
            vocabulary,
            false_insertion_pool=('Kubernetes', 'Redis'),
        )
        self.assertEqual(accent_miss['exactMatches'], 3)
        self.assertEqual(accent_miss['recall'], 0.75)
        self.assertEqual(accent_miss['falseInsertions'], 1)

        # Extra repetition of a declared term cannot push recall above 1.0 and counts as a false insertion.
        repeated = benchmark.score_vocabulary_case(
            'Use Secreteo today.', 'Use Secreteo Secreteo today.', ['Secreteo'])
        self.assertEqual(repeated['exactMatches'], 1)
        self.assertEqual(repeated['recall'], 1.0)
        self.assertEqual(repeated['falseInsertions'], 1)

    def test_paired_vocabulary_comparison_reports_per_stage_delta_ci_and_inconclusive_verdict(self):
        without_records = [
            {
                'caseID': 'vocab-en-project-brands.clean',
                'reference': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                'vocabulary': ['Secreteo', 'Portavoz', 'Herdr'],
                'falseInsertionPool': ['Kubernetes'],
                'hypotheses': {
                    'raw': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                    'postRule': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                    'postPolish': 'Secret to you imports dictionaries from Portavoz while herder runs local checks.',
                },
            },
            {
                'caseID': 'vocab-mixed-code-ids.clean',
                'reference': 'Ejecuta kubectl sobre el servicio FastAPI con PostgreSQL.',
                'vocabulary': ['kubectl', 'FastAPI', 'PostgreSQL'],
                'falseInsertionPool': ['Kubernetes'],
                'hypotheses': {
                    'raw': 'Ejecuta keep control sobre el servicio fast api con postgres.',
                    'postRule': 'Ejecuta keep control sobre el servicio fast api con postgres.',
                    'postPolish': 'Ejecuta kubectl sobre el servicio FastAPI con postgres.',
                },
            },
        ]
        with_records = [
            {
                'caseID': 'vocab-en-project-brands.clean',
                'reference': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                'vocabulary': ['Secreteo', 'Portavoz', 'Herdr'],
                'falseInsertionPool': ['Kubernetes'],
                'hypotheses': {
                    'raw': 'Secret to you imports dictionaries from portavoz while herder runs local checks.',
                    'postRule': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                    'postPolish': 'Secreteo imports dictionaries from Portavoz while Herdr runs local checks.',
                },
            },
            {
                'caseID': 'vocab-mixed-code-ids.clean',
                'reference': 'Ejecuta kubectl sobre el servicio FastAPI con PostgreSQL.',
                'vocabulary': ['kubectl', 'FastAPI', 'PostgreSQL'],
                'falseInsertionPool': ['Kubernetes'],
                'hypotheses': {
                    'raw': 'Ejecuta kubectl sobre el servicio FastAPI con PostgreSQL.',
                    'postRule': 'Ejecuta kubectl sobre el servicio FastAPI con PostgreSQL.',
                    'postPolish': 'Ejecuta kubectl sobre el servicio FastAPI con PostgreSQL.',
                },
            },
        ]
        report = benchmark.summarize_vocabulary_comparison(
            without_records, with_records, stages=('raw', 'postRule', 'postPolish'), seed=7, iterations=400)
        self.assertEqual(report['kind'], 'dictation-vocabulary-recall-report')
        self.assertEqual(report['cases'], 2)
        self.assertEqual(report['stages']['raw']['withoutVocabulary']['recall'], 0.0)
        self.assertEqual(report['stages']['raw']['withVocabulary']['recall'], 0.5)
        self.assertEqual(report['stages']['postRule']['withVocabulary']['recall'], 1.0)
        self.assertEqual(report['stages']['postRule']['pairedDelta']['delta'], 1.0)
        self.assertEqual(report['stages']['postPolish']['withoutVocabulary']['exactMatches'], 3)
        self.assertEqual(report['stages']['postPolish']['withVocabulary']['exactMatches'], 6)
        # Fewer than 20 cases stays inconclusive even at 100% recall.
        self.assertEqual(report['stages']['postRule']['verdict'], 'inconclusive')

        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_vocabulary_comparison([], [])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_vocabulary_comparison(without_records[:1], with_records)

    def test_final_text_exact_match_one_char_empty_and_multiple_references(self):
        # Exact match under both normalizations, including NFC canonical equivalence.
        for variant in ('strict', 'normalized'):
            exact = benchmark.score_final_text_case(['Café listo.'], 'Cafe\u0301 listo.', normalization=variant)
            self.assertTrue(exact['zeroEdit'])
            self.assertFalse(exact['failed'])
            self.assertEqual(exact['characterEdits'], 0)
            self.assertEqual(exact['editShare'], 0.0)

        # Single-character substitution.
        one_char = benchmark.score_final_text_case(['hola'], 'hila', normalization='strict')
        self.assertFalse(one_char['zeroEdit'])
        self.assertEqual(one_char['characterEdits'], 1)
        self.assertAlmostEqual(one_char['editShare'], 0.25)

        # Case and punctuation differences fail strict but pass normalized.
        strict_diff = benchmark.score_final_text_case(['Hello, world!'], 'hello world', normalization='strict')
        self.assertFalse(strict_diff['zeroEdit'])
        self.assertGreater(strict_diff['editShare'], 0.0)
        norm_match = benchmark.score_final_text_case(['Hello, world!'], 'hello world', normalization='normalized')
        self.assertTrue(norm_match['zeroEdit'])
        self.assertEqual(norm_match['characterEdits'], 0)
        self.assertEqual(norm_match['editShare'], 0.0)

        # Phonemic accents must survive both strict and normalized comparisons.
        for variant in ('strict', 'normalized'):
            accent_diff = benchmark.score_final_text_case(['papá'], 'papa', normalization=variant)
            self.assertFalse(accent_diff['zeroEdit'])
            self.assertEqual(accent_diff['characterEdits'], 1)
            self.assertAlmostEqual(accent_diff['editShare'], 0.25)

        # Combining marks without a precomposed form are letters to the Swift scorer, not separators.
        self.assertEqual(benchmark.normalize_final_text('हिन्दी', 'normalized'), 'हिन्दी')

        # Empty hypothesis on a speech reference is a full deletion.
        empty_hyp = benchmark.score_final_text_case(['hello'], '', normalization='strict')
        self.assertFalse(empty_hyp['zeroEdit'])
        self.assertEqual(empty_hyp['characterEdits'], 5)
        self.assertEqual(empty_hyp['editShare'], 1.0)

        # Multiple accepted texts: exact match wins; near-match picks closest reference; ties favor shorter.
        refs = ['Go to github dot com.', 'Go to github.com.']
        multi_exact = benchmark.score_final_text_case(refs, 'Go to github.com.', normalization='strict')
        self.assertTrue(multi_exact['zeroEdit'])
        self.assertEqual(multi_exact['characterEdits'], 0)
        self.assertEqual(multi_exact['editShare'], 0.0)
        self.assertEqual(multi_exact['matchedReference'], 'Go to github.com.')

        multi_near = benchmark.score_final_text_case(refs, 'Go to github.co.', normalization='strict')
        self.assertFalse(multi_near['zeroEdit'])
        self.assertEqual(multi_near['characterEdits'], 1)
        self.assertAlmostEqual(multi_near['editShare'], 1 / len('Go to github.com.'))
        self.assertEqual(multi_near['matchedReference'], 'Go to github.com.')

        tie_shorter = benchmark.score_final_text_case(['abcd', 'ab'], 'abc', normalization='strict')
        self.assertEqual(tie_shorter['characterEdits'], 1)
        self.assertEqual(tie_shorter['matchedReference'], 'ab')
        self.assertAlmostEqual(tie_shorter['editShare'], 0.5)

        # Failed attempts and missing hypotheses never drop out or report zero edit.
        for kwargs in ({'status': 'failed', 'hypothesis': 'Go to github.com.'},
                       {'status': 'completed', 'hypothesis': None},
                       {'status': 'timed-out', 'hypothesis': ''}):
            failed = benchmark.score_final_text_case(
                refs, kwargs['hypothesis'], status=kwargs['status'], normalization='strict')
            self.assertTrue(failed['failed'])
            self.assertFalse(failed['zeroEdit'])
            self.assertEqual(failed['characterEdits'], len('Go to github.com.'))
            self.assertEqual(failed['editShare'], 1.0)

        # Empty reference (no-speech) never divides by zero.
        silence_ok = benchmark.score_final_text_case([''], '', normalization='strict')
        self.assertTrue(silence_ok['zeroEdit'])
        self.assertIsNone(silence_ok['editShare'])
        silence_fail = benchmark.score_final_text_case([''], None, status='failed', normalization='strict')
        self.assertFalse(silence_fail['zeroEdit'])
        self.assertTrue(silence_fail['failed'])
        self.assertIsNone(silence_fail['editShare'])

    def test_summarize_final_text_groups_by_language_and_mode_with_stages_and_intervals(self):
        records = [
            {
                'caseID': 'en-clean-1',
                'language': 'en',
                'mode': 'clean',
                'status': 'completed',
                'acceptedTexts': ['Send the report.'],
                'hypotheses': {'postRule': 'send the report', 'postPolish': 'Send the report.'},
            },
            {
                'caseID': 'en-clean-2',
                'language': 'en',
                'mode': 'clean',
                'status': 'failed',
                'acceptedTexts': ['Done.'],
                'hypotheses': {'postRule': None, 'postPolish': None},
            },
            {
                'caseID': 'en-verbatim-1',
                'language': 'en',
                'mode': 'verbatim',
                'status': 'completed',
                'acceptedTexts': [''],
                'hypotheses': {'postRule': '', 'postPolish': ''},
            },
            {
                'caseID': 'es-clean-1',
                'language': 'es',
                'mode': 'clean',
                'status': 'completed',
                'acceptedTexts': ['Envía el reporte.'],
                'hypotheses': {'postRule': 'Envía el reporte.', 'postPolish': 'Envía el reporte.'},
            },
        ]
        first = benchmark.summarize_final_text(records, seed=11, iterations=500)
        second = benchmark.summarize_final_text(records, seed=11, iterations=500)
        self.assertEqual(first, second)
        self.assertEqual(first['kind'], 'dictation-final-text-report')
        self.assertEqual(list(first['overall']['stages']), ['postRule', 'postPolish'])
        self.assertEqual(first['normalizations'], ['strict', 'normalized'])
        self.assertEqual(list(first['byLanguageAndMode'].keys()), ['en:clean', 'en:verbatim', 'es:clean'])

        overall = first['overall']
        self.assertEqual(overall['cases'], 4)
        self.assertEqual(overall['stages']['postRule']['strict']['failedAttempts'], 1)

        # postPolish improves strict zeroEdit without changing postRule.
        pr_strict = overall['stages']['postRule']['strict']
        pp_strict = overall['stages']['postPolish']['strict']
        self.assertEqual(pr_strict['zeroEdit']['exactMatches'], 2)
        self.assertEqual(pr_strict['zeroEdit']['cases'], 4)
        self.assertAlmostEqual(pr_strict['zeroEdit']['rate'], 0.5)
        self.assertEqual(pp_strict['zeroEdit']['exactMatches'], 3)
        self.assertAlmostEqual(pp_strict['zeroEdit']['rate'], 0.75)
        for metric in ('zeroEdit', 'editShare'):
            self.assertLessEqual(pr_strict[metric]['ci95Lower'], pr_strict[metric]['rate'])
            self.assertLessEqual(pr_strict[metric]['rate'], pr_strict[metric]['ci95Upper'])

        # No-speech case is excluded from editShare denominator (3 speech cases scored).
        self.assertEqual(pr_strict['editShare']['scoredCases'], 3)
        self.assertEqual(pr_strict['editShare']['edits'], 2 + 5)  # 'send the report' vs 'Send the report.' + 'Done.'
        self.assertEqual(pp_strict['editShare']['edits'], 5)  # only the failed 'Done.' remains
        self.assertEqual(pp_strict['editShare']['referenceCharacters'],
                         len('Send the report.') + len('Done.') + len('Envía el reporte.'))

        # Normalized postRule already matches 'en-clean-1'.
        pr_norm = overall['stages']['postRule']['normalized']
        self.assertEqual(pr_norm['zeroEdit']['exactMatches'], 3)

        # No-speech bucket has null editShare and 0 scoredCases.
        verbatim = first['byLanguageAndMode']['en:verbatim']['stages']['postRule']['strict']
        self.assertIsNone(verbatim['editShare']['rate'])
        self.assertIsNone(verbatim['editShare']['caseMacroMean'])
        self.assertIsNone(verbatim['editShare']['ci95Lower'])
        self.assertEqual(verbatim['editShare']['intervalUnavailable'], 'no-speech-cases')
        self.assertIsNone(pr_strict['editShare']['intervalUnavailable'])
        self.assertEqual(verbatim['editShare']['scoredCases'], 0)

        # A mode that never runs Polish must not hide the Polish result of the others.
        without_polish = dict(records[2], hypotheses={'postRule': ''})
        mixed = benchmark.summarize_final_text(records[:2] + [without_polish], iterations=100)
        self.assertEqual(list(mixed['overall']['stages']), ['postRule'])
        self.assertEqual(list(mixed['byLanguageAndMode']['en:clean']['stages']), ['postRule', 'postPolish'])
        self.assertEqual(list(mixed['byLanguageAndMode']['en:verbatim']['stages']), ['postRule'])

    def test_zero_edit_interval_stays_open_when_every_case_agrees(self):
        def zero_edit(hypothesis):
            records = [{'caseID': str(index), 'language': 'en', 'mode': 'clean', 'status': 'completed',
                        'acceptedTexts': ['Hi.'], 'hypotheses': {'postRule': hypothesis}} for index in range(10)]
            return benchmark.summarize_final_text(records, iterations=10)['overall']['stages']['postRule'][
                'strict']['zeroEdit']

        # Published Wilson 95% bounds for 10/10 and 0/10.
        perfect, none = zero_edit('Hi.'), zero_edit('No.')
        self.assertAlmostEqual(perfect['ci95Lower'], 0.7225, places=4)
        self.assertEqual(perfect['ci95Upper'], 1.0)
        self.assertEqual(none['ci95Lower'], 0.0)
        self.assertAlmostEqual(none['ci95Upper'], 0.2775, places=4)

    def test_edit_share_withholds_a_zero_width_interval(self):
        # Five perfect cases, and a single case with one edit: neither sample has any spread.
        for hypothesis, size, rate in (('Hi.', 5, 0.0), ('Ho.', 1, 1 / 3)):
            records = [{'caseID': str(index), 'language': 'en', 'mode': 'clean', 'status': 'completed',
                        'acceptedTexts': ['Hi.'], 'hypotheses': {'postRule': hypothesis}} for index in range(size)]
            share = benchmark.summarize_final_text(records, iterations=50)['overall']['stages']['postRule'][
                'strict']['editShare']
            self.assertAlmostEqual(share['rate'], rate)
            self.assertIsNone(share['ci95Lower'])
            self.assertIsNone(share['ci95Upper'])
            self.assertEqual(share['intervalUnavailable'], 'bootstrap-has-no-width')

    def test_summarize_final_text_rejects_empty_and_malformed_inputs(self):
        base = {
            'caseID': 'case-1',
            'language': 'en',
            'mode': 'clean',
            'status': 'completed',
            'acceptedTexts': ['Hello.'],
            'hypotheses': {'postRule': 'Hello.'},
        }
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([base, copy.deepcopy(base)])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([dict(base, acceptedTexts=[])])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text(
                [base, dict(base, caseID='case-2', hypotheses={'postRule': 'Hello.', 'postPolish': 'Hello.'})])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([dict(base, hypotheses={})])
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([dict(base, status='unknown')])
        # A misspelled key must fail instead of hiding Polish or turning a failure into a match.
        benchmark.summarize_final_text([base], iterations=10)
        without_status = {key: value for key, value in base.items() if key != 'status'}
        for record in (dict(base, hypotheses={'postRule': 'Hello.', 'postpolish': 'Hello.'}),
                       dict(base, Status='failed'), dict(without_status, Status='failed'), without_status):
            with self.subTest(record=record), self.assertRaises(corpus.CorpusError):
                benchmark.summarize_final_text([record], iterations=10)
        with self.assertRaises(corpus.CorpusError):
            benchmark.summarize_final_text([base], iterations=0)
        with self.assertRaises(corpus.CorpusError):
            benchmark.score_final_text_case([], 'Hello.')
        with self.assertRaises(corpus.CorpusError):
            benchmark.score_final_text_case(['Hello.'], 'Hello.', normalization='loose')


if __name__ == '__main__':
    unittest.main()
