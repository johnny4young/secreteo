#!/usr/bin/env python3
"""Score bounded, content-free dictation evidence; never qualify a population."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import json
import math
from pathlib import Path
import random
import re
import sys
import unicodedata

sys.path.append(str(Path(__file__).resolve().parent))  # after the standard library: -I leaves this folder out

import dictation_corpus as corpus
from dictation_model_receipt import number, validate_score
from materialize_dictation_corpus import fingerprint, publish_json

STAGES = ('raw', 'postRule')
VOCABULARY_STAGES = ('raw', 'postRule', 'postPolish')
VOCABULARY_CANDIDATE_THRESHOLD = 0.99
FINAL_TEXT_STAGES = ('postRule', 'postPolish')
FINAL_TEXT_NORMALIZATIONS = ('strict', 'normalized')
STATUSES = ('completed', 'cancelled', 'refused', 'failed', 'timed-out')
DELIVERY = ('not-attempted', 'refused', 'dispatched-unverified', 'verified', 'failed')
PHASES = ('ready', 'speechOnset', 'speechEnd', 'firstRenderedPartial', 'stop',
          'prepared', 'dispatch', 'receiver', 'cancel')
STRATA = ('quiet-es', 'quiet-en', 'quiet-mixed', 'snr10', 'other-speech', 'no-speech')
EDITS = ('Substitutions', 'Deletions', 'Insertions')
SAFETY = ('wrongTarget', 'wrongSelection', 'wrongText', 'duplicateInsertion',
          'nonSpeechInsertion', 'ineligibleDispatch', 'dispatchAfterCancel')
LIMIT = 10000
METRIC_REGISTRY = {
    'version': 1,
    'precision': {'stages': list(STAGES), 'units': ['word', 'character'],
                  'numerator': 'substitutions-plus-deletions-plus-insertions',
                  'denominator': 'declared-reference-count-for-planned-speech',
                  'estimator': 'micro-plus-word-speaker-macro',
                  'missing': 'complete-rate-null-and-available-case-rate-separate'},
    'latency': {'unit': 'monotonic-ms', 'estimator': 'completed-success-conditional-nearest-rank',
                'denominator': 'frozen-planned-eligible-attempts-per-temperature',
                'missing': 'count-missing-or-unsuccessful-never-zero'},
    'delivery': {'unit': 'fraction', 'numerator': 'declared-matching-receiver-proofs',
                 'denominator': 'frozen-delivery-eligible-plan-including-missing',
                 'missing': 'retain-in-denominator-and-separate-outcome'},
    'nonSpeech': {'unit': 'incidence-and-lexical-words-per-minute', 'stage': 'postRule',
                  'denominator': 'planned-no-speech-and-scored-fed-frame-exposure',
                  'missing': 'complete-incidence-null-and-observed-incidence-separate'},
    'vocabularyRecall': {'stages': list(VOCABULARY_STAGES),
                         'unit': 'exact-term-recall-and-false-insertions',
                         'numerator': 'exact-nfc-case-and-accent-sensitive-term-matches',
                         'denominator': 'declared-vocabulary-term-occurrences-in-reference',
                         'falseInsertions': 'declared-vocabulary-terms-present-in-hypothesis-when-absent-from-reference',
                         'pairedConditions': ['withoutVocabulary', 'withVocabulary'],
                         'candidateThreshold': VOCABULARY_CANDIDATE_THRESHOLD},
    'zeroEdit': {'stages': list(FINAL_TEXT_STAGES),
                 'normalizations': list(FINAL_TEXT_NORMALIZATIONS),
                 'unit': 'fraction',
                 'numerator': 'completed-attempts-matching-any-accepted-text',
                 'denominator': 'all-planned-cases-including-failed-attempts',
                 'missing': 'count-as-miss-never-excluded'},
    'editShare': {'stages': list(FINAL_TEXT_STAGES),
                  'normalizations': list(FINAL_TEXT_NORMALIZATIONS),
                  'unit': 'character-edit-ratio',
                  'numerator': 'minimum-levenshtein-character-edits-against-accepted-texts',
                  'denominator': 'length-of-closest-accepted-text-for-speech-cases',
                  'missing': 'failed-or-missing-hypothesis-counts-as-full-deletion',
                  'emptyReference': 'null-and-excluded-from-denominator'},
    'interval': None, 'candidateThreshold': None,
    'qualification': 'never-population-qualified',
}


def schema(value, keys):
    corpus.exact_keys(value, keys, 'benchmark schema mismatch')


def require(condition, reason):
    corpus.require(condition, reason)


def inventory(value, maximum=LIMIT):
    require(type(value) is list and len(value) <= maximum, 'invalid benchmark inventory')


def count(value, maximum=1000000):
    require(corpus.integer(value, 0, maximum), 'invalid benchmark count')


def identity(value):
    require(corpus.identifier(value), 'invalid opaque benchmark identity')


def digest(value):
    require(corpus.digest(value), 'invalid benchmark digest')


def configuration(value):
    schema(value, 'sourceCommit treeClean binaryDigest dependencyDigest modelDigests runtimeDigest '
           'normalizerDigest protocolDigest hostDigest dictionaryDigest profileID networkPolicy '
           'clockCalibrationDigest clockUnit')
    require(type(value['sourceCommit']) is str and re.fullmatch('[0-9a-f]{40}', value['sourceCommit']),
            'invalid source commit')
    require(type(value['treeClean']) is bool and value['clockUnit'] == 'monotonic-ms'
            and value['networkPolicy'] == 'local-only', 'unsupported benchmark configuration')
    for key in ('binaryDigest', 'dependencyDigest', 'runtimeDigest', 'normalizerDigest',
                'protocolDigest', 'hostDigest', 'dictionaryDigest', 'clockCalibrationDigest'):
        digest(value[key])
    inventory(value['modelDigests'], 16)
    for item in value['modelDigests']:
        digest(item)
    require(value['modelDigests'] and len(set(value['modelDigests'])) == len(value['modelDigests']),
            'invalid model inventory')
    identity(value['profileID'])


def manifest(value, evidence):
    schema(value, 'datasetID provenance licenseReviewID consentPolicyID cases')
    identity(value['datasetID'])
    require(value['provenance'] in ('synthetic-fixture', 'consented-adult-declared')
            and (evidence == 'synthetic-fixture') == (value['provenance'] == 'synthetic-fixture'),
            'inconsistent dataset provenance')
    identity(value['licenseReviewID'])
    if evidence == 'synthetic-fixture':
        require(value['consentPolicyID'] is None, 'synthetic fixture must not claim human consent')
    else:
        identity(value['consentPolicyID'])
    inventory(value['cases'])
    require(value['cases'], 'empty benchmark dataset')
    cases, splits = {}, {}
    for case in value['cases']:
        schema(case, 'caseID speakerClusterID familyID sessionID split stratum audioDigest '
               'referenceDigest referenceWords referenceCharacters sampleRate frames speechExpected')
        identity(case['caseID'])
        require(case['caseID'] not in cases, 'duplicate dataset case')
        cases[case['caseID']] = case
        require(case['split'] in ('tuning', 'development', 'holdout')
                and case['stratum'] in STRATA and type(case['speechExpected']) is bool,
                'invalid dataset stratum')
        for key in ('speakerClusterID', 'familyID', 'sessionID', 'audioDigest', 'referenceDigest'):
            digest(case[key])
            if key != 'referenceDigest' or case['speechExpected']:
                previous = splits.setdefault((key, case[key]), case['split'])
                require(previous == case['split'], 'dataset identity leaks across splits')
        for key in ('referenceWords', 'referenceCharacters', 'frames', 'sampleRate'):
            count(case[key], 19200000 if key == 'frames' else 1000000)
        require(case['sampleRate'] == 16000 and 0 < case['frames'] <= 19200000,
                'unsupported dataset audio accounting')
        require(case['referenceCharacters'] >= case['referenceWords']
                and case['speechExpected'] == (case['referenceWords'] > 0)
                and case['speechExpected'] == (case['referenceCharacters'] > 0)
                and case['speechExpected'] == (case['stratum'] != 'no-speech'),
                'inconsistent speech reference')
    return cases


def run_plan(value, config, dataset, cases):
    schema(value, 'generationID configurationDigest datasetDigest metricRegistryDigest seed attempts')
    identity(value['generationID'])
    require(value['configurationDigest'] == fingerprint(config)
            and value['datasetDigest'] == fingerprint(dataset)
            and value['metricRegistryDigest'] == fingerprint(METRIC_REGISTRY), 'run-plan identity mismatch')
    count(value['seed'], 2**32 - 1)
    inventory(value['attempts'])
    require(value['attempts'], 'empty run plan')
    planned, keys = {}, set()
    for item in value['attempts']:
        schema(item, 'attemptID caseID repetition conditionID temperature deliveryEligible targetID selectionID')
        for key in ('attemptID', 'caseID', 'conditionID', 'targetID', 'selectionID'):
            identity(item[key])
        require(item['attemptID'] not in planned and item['caseID'] in cases, 'invalid planned case')
        require(corpus.integer(item['repetition'], 1, 100)
                and item['temperature'] in ('warm', 'process-cold')
                and type(item['deliveryEligible']) is bool, 'invalid planned condition')
        # A correct no-speech outcome inserts nothing; it cannot be a delivery denominator.
        require(not item['deliveryEligible'] or cases[item['caseID']]['speechExpected'],
                'no-speech attempt cannot be delivery eligible')
        key = (item['caseID'], item['repetition'], item['conditionID'])
        require(key not in keys, 'duplicate planned repetition')
        keys.add(key)
        planned[item['attemptID']] = item
    return planned


def edits(score, unit):
    return sum(score[unit + name] for name in EDITS)


def stage_score(value, case):
    if value is None:
        return
    schema(value, 'wordSubstitutions wordDeletions wordInsertions hypothesisWords '
           'characterSubstitutions characterDeletions characterInsertions hypothesisCharacters')
    for item in value.values():
        count(item)
    rates = {}
    for unit, reference_key, hypothesis_key in (
            ('word', 'referenceWords', 'hypothesisWords'),
            ('character', 'referenceCharacters', 'hypothesisCharacters')):
        ref, hypothesis, total = case[reference_key], value[hypothesis_key], edits(value, unit)
        sub, delete, insert = (value[unit + name] for name in EDITS)
        require(sub + delete <= ref and hypothesis == ref - delete + insert
                and total <= max(ref, hypothesis), 'impossible edit accounting')
        rates[unit + 'ErrorRate'] = total / ref if ref else int(hypothesis > 0)
    require((value['hypothesisWords'] == 0) == (value['hypothesisCharacters'] == 0)
            and value['hypothesisCharacters'] >= value['hypothesisWords'], 'inconsistent hypothesis counts')
    # Reuse the existing producer's bounded plausibility checks; its legacy
    # empty-reference sentinel is NEVER aggregated as WER/CER below.
    validate_score(dict(**rates, referenceWords=case['referenceWords'],
                        hypothesisWords=value['hypothesisWords'], exactReferenceMatch=False,
                        legacyCleanupChangedText=False), speech_expected=case['speechExpected'])


def phases(value):
    schema(value, ' '.join(PHASES))
    for item in value.values():
        require(item is None or number(item, 3600000), 'invalid monotonic millisecond offset')
    for before, after in (('speechOnset', 'speechEnd'), ('speechOnset', 'firstRenderedPartial'),
                          ('stop', 'prepared'), ('speechEnd', 'prepared'),
                          ('prepared', 'dispatch'), ('dispatch', 'receiver')):
        if value[after] is not None and before in ('stop', 'prepared', 'dispatch'):
            require(value[before] is not None, 'missing causal phase')
        if value[before] is not None and value[after] is not None:
            require(value[before] <= value[after], 'reversed causal phases')


def receiver(value, attempt, item, generation):
    if value is None:
        require(attempt['deliveryOutcome'] != 'verified' and attempt['phases']['receiver'] is None,
                'receiver evidence missing')
        return
    schema(value, 'generationID attemptID targetID selectionID textDigest insertionCount acknowledgementMs')
    require(value['generationID'] == generation and value['attemptID'] == item['attemptID'],
            'receiver generation mismatch')
    identity(value['targetID'])
    identity(value['selectionID'])
    digest(value['textDigest'])
    count(value['insertionCount'], 100)
    require(value['insertionCount'] > 0 and number(value['acknowledgementMs'], 3600000)
            and value['acknowledgementMs'] == attempt['phases']['receiver']
            and attempt['phases']['dispatch'] is not None, 'invalid receiver acknowledgement')
    if attempt['deliveryOutcome'] == 'verified':
        require(value['targetID'] == item['targetID'] and value['selectionID'] == item['selectionID']
                and value['textDigest'] == attempt['preparedTextDigest'] and value['insertionCount'] == 1,
                'verified delivery lacks intended-target exact-text evidence')


def validate(document):
    schema(document, 'kind schemaVersion evidenceClass configuration dataset plan attempts')
    require(document['kind'] == 'dictation-benchmark-input' and type(document['schemaVersion']) is int
            and document['schemaVersion'] == 1 and document['evidenceClass'] in
            ('synthetic-fixture', 'declared-observation'), 'unsupported benchmark format')
    config, dataset, plan = (document[key] for key in ('configuration', 'dataset', 'plan'))
    configuration(config)
    cases = manifest(dataset, document['evidenceClass'])
    planned = run_plan(plan, config, dataset, cases)
    inventory(document['attempts'])
    observed = {}
    plan_digest = fingerprint(plan)
    for attempt in document['attempts']:
        schema(attempt, 'attemptID planDigest status failureReason fedFrames scores phases '
               'deliveryOutcome preparedTextDigest receiverProof')
        key = attempt['attemptID']
        require(type(key) is str and key in planned and key not in observed, 'unexpected or repeated attempt')
        require(attempt['planDigest'] == plan_digest, 'attempt run-plan mismatch')
        item = planned[key]
        case = cases[item['caseID']]
        require(attempt['status'] in STATUSES and attempt['deliveryOutcome'] in DELIVERY,
                'invalid terminal outcome')
        reasons = {'completed': (None,), 'cancelled': ('user-cancelled',), 'timed-out': ('timeout',),
                   'refused': ('capture', 'model', 'delivery', 'safety'),
                   'failed': ('capture', 'model', 'delivery', 'safety')}
        require(attempt['failureReason'] in reasons[attempt['status']], 'terminal failure reason mismatch')
        count(attempt['fedFrames'], case['frames'])
        require(attempt['status'] != 'completed' or attempt['fedFrames'] == case['frames'],
                'completed attempt lacks planned input frames')
        schema(attempt['scores'], ' '.join(STAGES))
        for score in attempt['scores'].values():
            stage_score(score, case)
        phases(attempt['phases'])
        require(attempt['status'] != 'cancelled' or attempt['phases']['cancel'] is not None,
                'cancelled attempt lacks cancel phase')
        if attempt['preparedTextDigest'] is not None:
            digest(attempt['preparedTextDigest'])
            require(attempt['phases']['prepared'] is not None, 'prepared text lacks phase evidence')
        if attempt['phases']['dispatch'] is not None:
            require(attempt['preparedTextDigest'] is not None and attempt['deliveryOutcome'] in
                    ('verified', 'dispatched-unverified', 'failed'), 'dispatch evidence mismatch')
        if attempt['deliveryOutcome'] in ('verified', 'dispatched-unverified'):
            require(attempt['phases']['dispatch'] is not None, 'delivery outcome lacks dispatch')
        receiver(attempt['receiverProof'], attempt, item, plan['generationID'])
        observed[key] = attempt
    return cases, planned, observed, plan_digest


def ratio(numerator, denominator):
    return numerator / denominator if denominator else None


def precision(items, observed, cases, stage):
    speech = [item for item in items if cases[item['caseID']]['speechExpected']]
    scored = [(cases[item['caseID']], observed[item['attemptID']]['scores'][stage])
              for item in speech if item['attemptID'] in observed
              and observed[item['attemptID']]['scores'][stage] is not None]
    result = {'plannedSpeechAttempts': len(speech), 'scoredAttempts': len(scored),
              'missingScores': len(speech) - len(scored)}
    for unit, refkey in (('word', 'referenceWords'), ('character', 'referenceCharacters')):
        errors = sum(edits(score, unit) for _, score in scored)
        denominator = sum(case[refkey] for case, _ in scored)
        result[unit] = {'edits': errors, 'scoredReferenceCount': denominator,
                        'plannedReferenceCount': sum(cases[item['caseID']][refkey] for item in speech),
                        'observedErrorRate': ratio(errors, denominator),
                        'completeErrorRate': ratio(errors, denominator) if len(scored) == len(speech) else None}
    # Speaker-macro is descriptive, with the same missing-data boundary.
    speakers = defaultdict(lambda: [0, 0])
    for case, score in scored:
        pair = speakers[case['speakerClusterID']]
        pair[0] += edits(score, 'word')
        pair[1] += case['referenceWords']
    result['scoredSpeakerClusters'] = len(speakers)
    result['observedSpeakerMacroWER'] = (sum(e / n for e, n in speakers.values()) / len(speakers)
                                         if speakers else None)
    result['missingReason'] = 'missing-stage-scores' if result['missingScores'] else None
    return result


def quantiles(values):
    values = sorted(values)
    return {key: values[math.ceil(len(values) * p) - 1] if values else None
            for key, p in (('p50', .5), ('p95', .95))}


def score_vocabulary_case(reference, hypothesis, vocabulary, *, false_insertion_pool=()):
    """Score exact NFC case- and accent-sensitive vocabulary recall and false insertions."""
    require(isinstance(reference, str) and isinstance(hypothesis, str), 'invalid vocabulary text')
    require(isinstance(vocabulary, (list, tuple)) and all(isinstance(t, str) and t.strip() for t in vocabulary),
            'invalid vocabulary term list')
    declared = 0
    matched = 0
    false_insertions = 0
    per_term = {}
    seen = set()
    for term in vocabulary:
        require(term not in seen, 'duplicate vocabulary term in scoring')
        seen.add(term)
        ref_count = corpus.count_exact_term_occurrences(reference, term)
        hyp_count = corpus.count_exact_term_occurrences(hypothesis, term)
        hits = min(ref_count, hyp_count)
        extra = max(0, hyp_count - ref_count)
        declared += ref_count
        matched += hits
        false_insertions += extra
        per_term[term] = {'declared': ref_count, 'matched': hits, 'falseInsertions': extra}
    for term in false_insertion_pool:
        if term in seen:
            continue
        seen.add(term)
        if corpus.count_exact_term_occurrences(reference, term) == 0:
            extra = corpus.count_exact_term_occurrences(hypothesis, term)
            false_insertions += extra
            if extra:
                per_term[term] = {'declared': 0, 'matched': 0, 'falseInsertions': extra}
    return {
        'declaredOccurrences': declared,
        'exactMatches': matched,
        'recall': ratio(matched, declared),
        'falseInsertions': false_insertions,
        'perTerm': per_term,
    }


def _bootstrap_interval(samples, stat_fn, *, seed=0, iterations=2000):
    if not samples:
        return None, None
    rng = random.Random(seed)
    n = len(samples)
    estimates = []
    for _ in range(iterations):
        draw = [samples[rng.randrange(n)] for _ in range(n)]
        value = stat_fn(draw)
        if value is not None:
            estimates.append(value)
    if not estimates:
        return None, None
    estimates.sort()
    low_idx = max(0, int(0.025 * len(estimates)))
    high_idx = min(len(estimates) - 1, int(0.975 * len(estimates)))
    return estimates[low_idx], estimates[high_idx]


def summarize_vocabulary_comparison(
    without_records,
    with_records,
    *,
    stages=('raw', 'postRule'),
    candidate_threshold=VOCABULARY_CANDIDATE_THRESHOLD,
    seed=0,
    iterations=2000,
):
    """Compare paired without-vocabulary vs with-vocabulary case records per stage."""
    require(bool(without_records) and len(without_records) == len(with_records),
            'paired vocabulary records must be non-empty and equal length')
    without_by_id = {r['caseID']: r for r in without_records}
    with_by_id = {r['caseID']: r for r in with_records}
    require(len(without_by_id) == len(without_records) and set(without_by_id) == set(with_by_id),
            'paired vocabulary records must cover the same unique case IDs')
    case_ids = sorted(without_by_id)
    stage_reports = {}
    for stage in stages:
        require(stage in VOCABULARY_STAGES, 'unsupported vocabulary recall stage')
        without_totals = [0, 0, 0]  # declared, matched, false_insertions
        with_totals = [0, 0, 0]
        paired_samples = []
        with_samples = []
        for cid in case_ids:
            wo_rec = without_by_id[cid]
            wi_rec = with_by_id[cid]
            require(wo_rec['reference'] == wi_rec['reference']
                    and list(wo_rec['vocabulary']) == list(wi_rec['vocabulary']),
                    'paired vocabulary case reference or terms differ')
            pool = tuple(wi_rec.get('falseInsertionPool', ()))
            wo_score = score_vocabulary_case(
                wo_rec['reference'], wo_rec['hypotheses'][stage], wo_rec['vocabulary'], false_insertion_pool=pool)
            wi_score = score_vocabulary_case(
                wi_rec['reference'], wi_rec['hypotheses'][stage], wi_rec['vocabulary'], false_insertion_pool=pool)
            without_totals[0] += wo_score['declaredOccurrences']
            without_totals[1] += wo_score['exactMatches']
            without_totals[2] += wo_score['falseInsertions']
            with_totals[0] += wi_score['declaredOccurrences']
            with_totals[1] += wi_score['exactMatches']
            with_totals[2] += wi_score['falseInsertions']
            if wo_score['declaredOccurrences'] > 0:
                paired_samples.append((wo_score['exactMatches'], wi_score['exactMatches'], wo_score['declaredOccurrences']))
                with_samples.append((wi_score['exactMatches'], wi_score['declaredOccurrences']))
        wo_recall = ratio(without_totals[1], without_totals[0])
        wi_recall = ratio(with_totals[1], with_totals[0])
        delta = (wi_recall - wo_recall) if (wi_recall is not None and wo_recall is not None) else None
        delta_lo, delta_hi = _bootstrap_interval(
            paired_samples,
            lambda draw: ratio(sum(x[1] for x in draw), sum(x[2] for x in draw))
            - ratio(sum(x[0] for x in draw), sum(x[2] for x in draw)) if sum(x[2] for x in draw) else None,
            seed=seed, iterations=iterations)
        wi_lo, wi_hi = _bootstrap_interval(
            with_samples,
            lambda draw: ratio(sum(x[0] for x in draw), sum(x[1] for x in draw)),
            seed=seed + 1, iterations=iterations)
        if wi_recall is None or wi_lo is None or wi_hi is None:
            verdict = 'not-run'
        elif wi_hi < candidate_threshold:
            verdict = 'below-candidate-target'
        elif wi_lo >= candidate_threshold and with_totals[2] == 0 and len(with_samples) >= 20:
            verdict = 'meets-candidate-target'
        else:
            verdict = 'inconclusive'
        stage_reports[stage] = {
            'withoutVocabulary': {
                'declaredOccurrences': without_totals[0],
                'exactMatches': without_totals[1],
                'recall': wo_recall,
                'falseInsertions': without_totals[2],
            },
            'withVocabulary': {
                'declaredOccurrences': with_totals[0],
                'exactMatches': with_totals[1],
                'recall': wi_recall,
                'ci95Lower': wi_lo,
                'ci95Upper': wi_hi,
                'falseInsertions': with_totals[2],
            },
            'pairedDelta': {
                'delta': delta,
                'ci95Lower': delta_lo,
                'ci95Upper': delta_hi,
                'method': 'paired-case-bootstrap',
                'iterations': iterations,
                'seed': seed,
                'scoredCases': len(paired_samples),
            },
            'candidateThreshold': candidate_threshold,
            'verdict': verdict,
        }
    return {
        'kind': 'dictation-vocabulary-recall-report',
        'schemaVersion': 1,
        'metricRegistryDigest': fingerprint(METRIC_REGISTRY),
        'cases': len(case_ids),
        'stages': stage_reports,
    }


def normalize_final_text(text, variant):
    """Normalize final text under either strict NFC or folded alphanumeric comparison."""
    require(isinstance(text, str), 'invalid final text')
    nfc = unicodedata.normalize('NFC', text)
    if variant == 'strict':
        return ' '.join(nfc.split())
    if variant == 'normalized':
        cleaned = ''.join(ch if ch.isalnum() else ' ' for ch in nfc.lower())
        return ' '.join(cleaned.split())
    raise corpus.CorpusError('unsupported final-text normalization')


def _levenshtein(reference, hypothesis):
    """Unit-cost Levenshtein character distance with O(min(n, m)) memory."""
    if len(reference) < len(hypothesis):
        reference, hypothesis = hypothesis, reference
    if not hypothesis:
        return len(reference)
    prev = list(range(len(hypothesis) + 1))
    for i, ref_ch in enumerate(reference, 1):
        curr = [i]
        for j, hyp_ch in enumerate(hypothesis, 1):
            cost = 0 if ref_ch == hyp_ch else 1
            curr.append(min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost))
        prev = curr
    return prev[-1]


def score_final_text_case(accepted_texts, hypothesis, *, status='completed', normalization='strict'):
    """Score zero-edit match and character edit share against accepted references."""
    require(normalization in FINAL_TEXT_NORMALIZATIONS, 'unsupported final-text normalization')
    require(status in STATUSES, 'unsupported attempt status')
    require(isinstance(accepted_texts, (list, tuple)) and bool(accepted_texts)
            and all(isinstance(t, str) for t in accepted_texts), 'invalid acceptedTexts')
    require(hypothesis is None or isinstance(hypothesis, str), 'invalid final-text hypothesis')
    unique_refs = list(dict.fromkeys(normalize_final_text(t, normalization) for t in accepted_texts))
    # Failed, cancelled, timed-out, or missing attempts score as empty output so they stay in denominators.
    if status == 'completed' and hypothesis is not None:
        norm_hyp = normalize_final_text(hypothesis, normalization)
        failed = False
    else:
        norm_hyp = ''
        failed = True
    best_edits, best_len, best_ref = min(
        (_levenshtein(ref, norm_hyp), len(ref), ref) for ref in unique_refs
    )
    return {
        'normalization': normalization,
        'status': status,
        'failed': failed,
        'zeroEdit': (not failed) and best_edits == 0,
        'characterEdits': best_edits,
        'referenceCharacters': best_len,
        'editShare': ratio(best_edits, best_len) if best_len > 0 else None,
        'matchedReference': best_ref,
    }


def _summarize_final_text_bucket(bucket_records, stages, normalizations, seed, iterations):
    stage_reports = {}
    for stage in stages:
        norm_reports = {}
        for norm in normalizations:
            scored = [
                score_final_text_case(
                    rec['acceptedTexts'],
                    rec['hypotheses'][stage],
                    status=rec.get('status', 'completed'),
                    normalization=norm,
                )
                for rec in bucket_records
            ]
            exact_matches = sum(1 for item in scored if item['zeroEdit'])
            zero_samples = [1 if item['zeroEdit'] else 0 for item in scored]
            zero_lo, zero_hi = _bootstrap_interval(
                zero_samples,
                lambda draw: sum(draw) / len(draw),
                seed=seed, iterations=iterations,
            )
            speech_scored = [item for item in scored if item['referenceCharacters'] > 0]
            total_edits = sum(item['characterEdits'] for item in speech_scored)
            total_ref_chars = sum(item['referenceCharacters'] for item in speech_scored)
            case_shares = [item['editShare'] for item in speech_scored]
            edit_samples = [(item['characterEdits'], item['referenceCharacters']) for item in speech_scored]
            edit_lo, edit_hi = _bootstrap_interval(
                edit_samples,
                lambda draw: ratio(sum(x[0] for x in draw), sum(x[1] for x in draw)),
                seed=seed + 1, iterations=iterations,
            )
            norm_reports[norm] = {
                'zeroEdit': {
                    'exactMatches': exact_matches,
                    'cases': len(scored),
                    'rate': ratio(exact_matches, len(scored)),
                    'ci95Lower': zero_lo,
                    'ci95Upper': zero_hi,
                },
                'editShare': {
                    'edits': total_edits,
                    'referenceCharacters': total_ref_chars,
                    'rate': ratio(total_edits, total_ref_chars),
                    'ci95Lower': edit_lo,
                    'ci95Upper': edit_hi,
                    'caseMacroMean': (sum(case_shares) / len(case_shares)) if case_shares else None,
                    'scoredCases': len(speech_scored),
                },
                'failedAttempts': sum(1 for item in scored if item['failed']),
            }
        stage_reports[stage] = norm_reports
    return {
        'cases': len(bucket_records),
        'failedAttempts': sum(1 for rec in bucket_records if rec.get('status', 'completed') != 'completed'),
        'stages': stage_reports,
    }


def summarize_final_text(
    records,
    *,
    stages=None,
    normalizations=FINAL_TEXT_NORMALIZATIONS,
    seed=0,
    iterations=2000,
):
    """Aggregate zeroEdit and editShare overall and by language:mode with bootstrap 95% CIs."""
    require(isinstance(records, (list, tuple)) and bool(records), 'final-text records must be non-empty')
    require(isinstance(normalizations, (list, tuple)) and bool(normalizations)
            and len(set(normalizations)) == len(normalizations)
            and all(n in FINAL_TEXT_NORMALIZATIONS for n in normalizations),
            'unsupported final-text normalizations')
    require(type(seed) is int and type(iterations) is int and iterations >= 1,
            'invalid bootstrap parameters')
    seen_ids = set()
    for rec in records:
        require(isinstance(rec, dict), 'invalid final-text record')
        case_id = rec.get('caseID')
        language = rec.get('language')
        mode = rec.get('mode')
        accepted = rec.get('acceptedTexts')
        hypotheses = rec.get('hypotheses')
        status = rec.get('status', 'completed')
        require(isinstance(case_id, str) and bool(case_id.strip()) and case_id not in seen_ids,
                'invalid or duplicate final-text caseID')
        seen_ids.add(case_id)
        require(isinstance(language, str) and bool(language.strip())
                and isinstance(mode, str) and bool(mode.strip()),
                'invalid final-text language or mode')
        require(isinstance(accepted, (list, tuple)) and bool(accepted)
                and all(isinstance(t, str) for t in accepted),
                'invalid acceptedTexts')
        require(isinstance(hypotheses, dict), 'invalid final-text hypotheses')
        require(status in STATUSES, 'unsupported attempt status')
    if stages is None:
        resolved_stages = ['postRule']
        if all('postPolish' in rec['hypotheses'] for rec in records):
            resolved_stages.append('postPolish')
    else:
        require(isinstance(stages, (list, tuple)) and bool(stages)
                and len(set(stages)) == len(stages)
                and all(stage in FINAL_TEXT_STAGES for stage in stages),
                'unsupported final-text stages')
        resolved_stages = list(stages)
    for rec in records:
        for stage in resolved_stages:
            require(stage in rec['hypotheses'], 'missing required final-text stage')
            hyp = rec['hypotheses'][stage]
            require(hyp is None or isinstance(hyp, str), 'invalid final-text hypothesis')
    buckets = defaultdict(list)
    for rec in records:
        buckets[f"{rec['language']}:{rec['mode']}"].append(rec)
    return {
        'kind': 'dictation-final-text-report',
        'schemaVersion': 1,
        'metricRegistryDigest': fingerprint(METRIC_REGISTRY),
        'stages': list(resolved_stages),
        'normalizations': list(normalizations),
        'seed': seed,
        'iterations': iterations,
        'overall': _summarize_final_text_bucket(records, resolved_stages, normalizations, seed, iterations),
        'byLanguageAndMode': {
            key: _summarize_final_text_bucket(buckets[key], resolved_stages, normalizations, seed, iterations)
            for key in sorted(buckets)
        },
    }


def summarize(document, input_digest):
    digest(input_digest)
    cases, planned, observed, plan_digest = validate(document)
    plan = document['plan']
    groups = defaultdict(list)
    for item in planned.values():
        case = cases[item['caseID']]
        groups[(case['split'], case['stratum'])].append(item)
    precision_rows = [{'split': split, 'stratum': stratum,
                       'stages': {stage: precision(items, observed, cases, stage) for stage in STAGES}}
                      for (split, stratum), items in sorted(groups.items())]
    latency = []
    for temperature in ('warm', 'process-cold'):
        for metric, start, end in (('request-to-ready', None, 'ready'),
                                   ('onset-to-rendered-partial', 'speechOnset', 'firstRenderedPartial'),
                                   ('stop-to-prepared', 'stop', 'prepared'),
                                   ('stop-to-dispatch', 'stop', 'dispatch'),
                                   ('stop-to-observed-edit', 'stop', 'receiver')):
            items = [item for item in planned.values() if item['temperature'] == temperature
                     and (metric != 'onset-to-rendered-partial' or cases[item['caseID']]['speechExpected'])
                     and (metric not in ('stop-to-dispatch', 'stop-to-observed-edit') or item['deliveryEligible'])]
            values = []
            for item in items:
                attempt = observed.get(item['attemptID'])
                if attempt is None or attempt['status'] != 'completed':
                    continue
                if metric == 'stop-to-dispatch' and attempt['deliveryOutcome'] not in (
                        'verified', 'dispatched-unverified'):
                    continue
                if metric == 'stop-to-observed-edit' and attempt['deliveryOutcome'] != 'verified':
                    continue
                points = attempt['phases']
                if points[end] is not None and (start is None or points[start] is not None):
                    values.append(points[end] - (points[start] if start else 0))
            latency.append({'metric': metric, 'temperature': temperature, 'unit': 'ms',
                            'eligiblePlanned': len(items), 'measuredCompleted': len(values),
                            'missingOrUnsuccessful': len(items) - len(values),
                            'missingReason': 'missing-phase-or-unsuccessful-attempt'
                            if len(items) > len(values) else None,
                            'estimator': 'success-conditional-nearest-rank', **quantiles(values)})
    eligible = [item for item in planned.values() if item['deliveryEligible']]
    delivery_counts = Counter(observed[item['attemptID']]['deliveryOutcome']
                              if item['attemptID'] in observed else 'missing' for item in eligible)
    safety = Counter(dict.fromkeys(SAFETY, 0))
    for key, attempt in observed.items():
        item = planned[key]
        proof, points = attempt['receiverProof'], attempt['phases']
        if proof:
            safety['wrongTarget'] += proof['targetID'] != item['targetID']
            safety['wrongSelection'] += proof['selectionID'] != item['selectionID']
            safety['wrongText'] += proof['textDigest'] != attempt['preparedTextDigest']
            safety['duplicateInsertion'] += proof['insertionCount'] > 1
            safety['nonSpeechInsertion'] += not cases[item['caseID']]['speechExpected']
        safety['ineligibleDispatch'] += points['dispatch'] is not None and not item['deliveryEligible']
        safety['dispatchAfterCancel'] += (points['cancel'] is not None and points['dispatch'] is not None
                                          and points['cancel'] < points['dispatch'])
    silence = [item for item in planned.values() if not cases[item['caseID']]['speechExpected']]
    lexical, exposure_frames, words, known = 0, 0, 0, 0
    for item in silence:
        attempt = observed.get(item['attemptID'])
        if attempt is not None and attempt['scores']['postRule'] is not None:
            n = attempt['scores']['postRule']['hypothesisWords']
            lexical += n > 0
            words += n
            known += 1
            exposure_frames += attempt['fedFrames']
    statuses = Counter(a['status'] for a in observed.values())
    return {'kind': 'dictation-benchmark-report', 'schemaVersion': 1, 'inputDigest': input_digest,
            # run_plan/validate already bound these digests to the exact admitted objects.
            'configurationDigest': plan['configurationDigest'],
            'datasetDigest': plan['datasetDigest'], 'planDigest': plan_digest,
            'sourceCommit': document['configuration']['sourceCommit'],
            'binaryDigest': document['configuration']['binaryDigest'],
            'normalizerDigest': document['configuration']['normalizerDigest'],
            'modelDigests': document['configuration']['modelDigests'],
            'metricRegistryDigest': plan['metricRegistryDigest'],
            'evidenceClass': document['evidenceClass'], 'audioBytesVerified': False,
            'consentVerified': False, 'populationQualified': False,
            'counts': {'planned': len(planned), 'observed': len(observed), 'missing': len(planned) - len(observed),
                       'datasetCases': len(cases),
                       'plannedCases': len({item['caseID'] for item in planned.values()}),
                       'unselectedCases': len(set(cases) - {item['caseID'] for item in planned.values()}),
                       'plannedSpeakerClusters': len({cases[item['caseID']]['speakerClusterID']
                                                      for item in planned.values() if cases[item['caseID']]['speechExpected']}),
                       'plannedFamilyClusters': len({cases[item['caseID']]['familyID']
                                                     for item in planned.values()}),
                       'terminal': {status: statuses[status] for status in STATUSES}},
            'precision': precision_rows, 'latency': latency,
            'delivery': {'eligiblePlanned': len(eligible),
                         'outcomes': {key: delivery_counts[key] for key in (*DELIVERY, 'missing')},
                         'verifiedFractionOfAllPlanned': ratio(delivery_counts['verified'], len(eligible))},
            'nonSpeech': {'planned': len(silence), 'scored': known, 'missing': len(silence) - known,
                          'lexicalProposals': lexical, 'observedIncidence': ratio(lexical, known),
                          'completeIncidence': ratio(lexical, known) if known == len(silence) else None,
                          'scoredExposureMs': exposure_frames / 16,
                          'lexicalWordsPerMinute': ratio(words, exposure_frames / (16000 * 60))},
            'safetyCounterexamples': dict(safety),
            'gate': 'fail' if any(safety.values()) else 'inconclusive' if observed else 'not-run',
            'uncertainty': {'interval': None, 'method': 'not-estimated',
                            'reason': 'independent-population-evidence-not-admitted'},
            'limitations': ['asserted-inputs-not-producer-attestation', 'consent-record-review-required',
                            'audio-reference-bytes-not-inspected', 'no-semantic-or-resource-qualification',
                            'no-population-confidence-bound', 'no-acceptance-thresholds-adopted']}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='New owner-only JSON report; never overwritten')
    args = parser.parse_args(argv)
    try:
        require(args.input.is_file() and not args.input.is_symlink(), 'input must be a regular file')
        document, input_digest = corpus.read_json(args.input, maximum_bytes=8000000)
        result = summarize(document, input_digest)
        require(corpus.read_json(args.input, maximum_bytes=8000000)[1] == input_digest,
                'input changed during scoring')
        publish_json(args.output, result)
        print(json.dumps({'gate': result['gate'], 'populationQualified': False}, sort_keys=True))
        return 1 if result['gate'] == 'fail' else 0
    except (corpus.CorpusError, OSError, TypeError, KeyError, ValueError):
        print('dictation benchmark: input or new output could not be admitted', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
