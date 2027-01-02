# Provenance

Secreteo starts from a fresh git history ([D10](DECISIONS.md#d10-fresh-git-history)). This file maps each copied file to its origin. Both source projects are MIT, by the same author.

## Dictation code

Copied from an export (`git archive`) of one frozen commit of [`johnny4young/portavoz`](https://github.com/johnny4young/portavoz).

**Frozen commit:** `a957253b0a54eb385a400bed0e80d853a8e8b41a`.

`Sources/DictationStore/DictationSchema.swift` is written anew as one v1 ([D3](DECISIONS.md#d3-history-stats-and-search-are-included)). Its tables follow `Sources/StorageKit/Schema+DictationHistory.swift`, `Schema+DictationSearch.swift`, `Schema+DictationAgentAccess.swift` and `Schema+DictationStats.swift`, with no meeting-note link, and add secure delete. Its v2 vector table is Secreteo's own.

`scripts/port_diff.py <export>` compares each row with an unpacked export of that commit. `Renames` must match after the renames in that script, and any other row prints its differences for review.

| Secreteo path | Portavoz path | Change |
|---|---|---|
| `Sources/DictationKit/DictationDeliveryOutcome.swift` | `Sources/PortavozCore/DictationDeliveryOutcome.swift` | Renames |
| `Sources/DictationKit/DictationRecipe.swift` | `Sources/PortavozCore/DictationRecipe.swift` | Renames |
| `Sources/DictationKit/DictationTextMode.swift` | `Sources/PortavozCore/DictationTextMode.swift` | Renames. Later: the unused `DictationLanguageChoice.languageCode` is gone, and more terminal apps are known |
| `Sources/DictationKit/DictationHistory.swift` | `Sources/PortavozCore/DictationHistory.swift` | Seam: imports `SpeechCore`; no meeting-note types ([D2](DECISIONS.md#d2-scope-and-approved-losses)); a comment no longer names Ask |
| `Sources/DictationKit/DictationStats.swift` | `Sources/PortavozCore/DictationStats.swift` | Seam: imports `SpeechCore` |
| `Sources/DictationKit/DictationAssembler.swift` | `Sources/TranscriptionKit/DictationAssembler.swift` | Renames. Later: a comment no longer names meetings |
| `Sources/DictationKit/DictationCorrectionCommand.swift` | `Sources/TranscriptionKit/DictationCorrectionCommand.swift` | Renames |
| `Sources/DictationKit/DictationDictionaryTerms.swift` | `Sources/TranscriptionKit/DictationDictionaryTerms.swift` | Renames. Later: a comment names the separators the field really splits on |
| `Sources/DictationKit/DictationPolishFidelity.swift` | `Sources/TranscriptionKit/DictationPolishFidelity.swift` | Renames. Later: numbers moved to `DictationPolishFidelity+Numbers.swift`, keep their decimal mark and order, and a rewrite may only use numbers that were said, as digits or English or Spanish words; negations other than "ni" and "nor" are counted, except those a self-correction or false start repeats, and informal spellings are in `DictationPolishFidelity+Negations.swift`; a mention keeps its whole path, figures keep their currency, percent sign and scale, and a phrase kept by `literal` may start a sentence; bullets are neither added nor dropped, except when a spoken list becomes one |
| `Sources/DictationKit/DictationTextRules.swift` | `Sources/TranscriptionKit/DictationTextRules.swift` | Renames. Later: spoken web addresses become their dotted form through `DictationSpokenDomains.swift`; fillers keep acronyms, hyphenated words and tag questions, and every trigger check shares one compiled expression; a self-correction still sees the pause a removed filler carried; spoken layout commands stay literal in prose and inside longer user triggers; amounts, code mentions and the `literal` escape run through `DictationSpokenQuantities.swift`, `DictationCodeMentions.swift` and `DictationLiteralEscape.swift`; spoken lists run through `DictationCleanLists.swift` |
| `Sources/SpeechCore/Identifiers.swift` | `Sources/PortavozCore/Identifiers.swift` | Seam: only the four identifiers used so far. Later: `PersonID`, unused, is gone |
| `Tests/DictationKitTests/DictationDictionaryTermsTests.swift` | `Tests/PortavozKitTests/DictationDictionaryTermsTests.swift` | Renames |
| `Tests/DictationKitTests/DictationPolishFidelityTests.swift` | `Tests/PortavozKitTests/DictationPolishFidelityTests.swift` | Renames. Later: covers decimals, number order, number words, counted and respelled negations, and spoken lists |
| `Tests/DictationKitTests/DictationTextRulesTests.swift` | `Tests/PortavozKitTests/DictationTextRulesTests.swift` | Renames. Later: covers spoken web addresses, prose-guarded layout commands and longer user triggers; a case for the fillers that must stay |
| `Tests/DictationKitTests/DictationAssemblerTests.swift` | `Tests/PortavozAppTests/DictationTests.swift` | Extract: the tests with no app |
| `Tests/DictationKitTests/DictationCorrectionCommandTests.swift` | `Tests/PortavozAppTests/DictationCorrectionTests.swift` | Extract: the tests with no app |
| `Tests/DictationKitTests/DictationRecipeFidelityTests.swift` | `Tests/PortavozAppTests/DictationRecipeTests.swift` | Extract: the tests with no app. Later: covers reordered amounts and counted negations under restructuring |
| `Tests/DictationKitTests/DictationStatsTests.swift` | `Tests/PortavozAppTests/DictationStatsTests.swift` | Extract: the tests with no app |
| `Sources/MicCapture/AudioDeviceCatalog.swift` | `Sources/AudioCaptureKit/AudioDeviceCatalog.swift` | Renames. Later: the default input, each input's transport and the Mac's own microphone; the unused output-device and Bluetooth lookups are gone |
| `Sources/MicCapture/Support.swift` | `Sources/AudioCaptureKit/Support.swift` | Renames. Later: four unused capture-file errors are gone |
| `Sources/MicCapture/Downmix.swift` | `Sources/AudioCaptureKit/Downmix.swift` | Renames |
| `Sources/MicCapture/CapturePCMGeometry.swift` | `Sources/AudioCaptureKit/CapturePCMGeometry.swift` | Renames |
| `Sources/MicCapture/CaptureDeliveryBuffer.swift` | `Sources/AudioCaptureKit/CaptureDeliveryBuffer.swift` | Renames. Later: the silence that fills a gap is marked as padding |
| `Sources/MicCapture/AudioCaptureSource.swift` | `Sources/AudioCaptureKit/AudioCaptureSource.swift` | Seam: no `AudioRetentionPolicy`, which only meetings use. Later: the unused recovery protocol is gone |
| `Sources/MicCapture/MicrophoneSource.swift` | `Sources/AudioCaptureKit/MicrophoneSource.swift` | Seam: queue label and two comments name Secreteo. Later: `OSAllocatedUnfairLock` replaces `NSLock` for resampler and mute state; voice processing, never enabled, is gone; warm-up no longer starts the default input when the pinned device cannot be selected |
| `Sources/MicCapture/MicrophonePermissionClient.swift` | `Sources/PlatformKit/MicrophonePermissionClient.swift` | Renames |
| `Sources/SpeechCore/CaptureReport.swift` | `Sources/PortavozCore/CaptureReport.swift` | Renames. Later: the unused `CaptureReport`, its validity checks and `writerFailed` are gone |
| `Sources/SpeechCore/StreamingLinearResampler.swift` | `Sources/PortavozCore/StreamingLinearResampler.swift` | Renames |
| `Sources/SpeechCore/AudioTypes.swift` | `Sources/PortavozCore/AudioTypes.swift` | Seam: a comment about meeting channels is removed. Later: the unused `PersistedAudioLevel` is gone; `AudioChunk` says whether it is padding |
| `Tests/MicCaptureTests/MicrophoneTapTransitionTests.swift` | `Tests/PortavozKitTests/MicrophoneTapTransitionTests.swift` | Renames |
| `Tests/MicCaptureTests/MicrophonePermissionClientTests.swift` | `Tests/PortavozKitTests/MicrophonePermissionClientTests.swift` | Renames |
| `Tests/MicCaptureTests/StreamingLinearResamplerTests.swift` | `Tests/PortavozKitTests/StreamingLinearResamplerTests.swift` | Renames |
| `Tests/MicCaptureTests/CaptureDeliveryBufferTests.swift` | `Tests/PortavozKitTests/CaptureDeliveryBufferTests.swift` | Extract: all but the recording session test. Later: the gap case checks which chunks are padding |
| `Tests/MicCaptureTests/LinearResamplerTests.swift` | `Tests/PortavozKitTests/LinearResamplerTests.swift` | Renames |
| `Tests/MicCaptureTests/CapturePCMGeometryTests.swift` | `Tests/PortavozKitTests/CapturePCMGeometryTests.swift` | Extract: all but the file writer test |
| `Tests/MicCaptureTests/AudioCaptureTests.swift` | `Tests/PortavozKitTests/AudioCaptureTests.swift` | Extract: format, route and downmix tests |
| `Sources/LiveSpeech/ParakeetSegmentMapper.swift` | `Sources/TranscriptionKit/ParakeetSegmentMapper.swift` | Renames |
| `Sources/LiveSpeech/ParakeetTokenRevisionReducer.swift` | `Sources/TranscriptionKit/ParakeetTokenRevisionReducer.swift` | Renames |
| `Sources/LiveSpeech/ParakeetLiveWorkProbe.swift` | `Sources/TranscriptionKit/ParakeetLiveWorkProbe.swift` | Renames |
| `Sources/LiveSpeech/CaptionCoalescer.swift` | `Sources/TranscriptionKit/CaptionCoalescer.swift` | Renames. Later: one helper builds the merged row, and the unused `extendsOpenRow` is gone |
| `Sources/LiveSpeech/MicBleedFilter.swift` | `Sources/TranscriptionKit/MicBleedFilter.swift` | Renames |
| `Sources/LiveSpeech/TranscriptionTextFilter.swift` | `Sources/TranscriptionKit/TranscriptionTextFilter.swift` | Renames. Later: the unused silence-hallucination rules are gone |
| `Sources/LiveSpeech/SpeechAnalyzerLiveEngine.swift` | `Sources/TranscriptionKit/SpeechAnalyzerLiveEngine.swift` | Renames |
| `Sources/LiveSpeech/SpeechAnalyzerEngine.swift` | `Sources/TranscriptionKit/SpeechAnalyzerEngine.swift` | Renames. Later: its error and progress messages are English; the unused `isAvailable` is gone, and the header describes dictation |
| `Sources/LiveSpeech/SpokenLanguageDetector.swift` | `Sources/TranscriptionKit/SpokenLanguageDetector.swift` | Renames |
| `Sources/LiveSpeech/TranscriptionEngine.swift` | `Sources/TranscriptionKit/TranscriptionEngine.swift` | Renames. Later: `allowedLanguages` replaces `filtersLiveScript`; the header names the two engines that exist |
| `Sources/LiveSpeech/FileTranscription.swift` | `Sources/TranscriptionKit/FileTranscription.swift` | Renames. Later: a comment no longer names Whisper |
| `Sources/LiveSpeech/ParakeetEngine.swift` | `Sources/TranscriptionKit/ParakeetEngine.swift` | Seam: loads through `LocalModelStore`, with v3 named directly instead of a routing table, takes seeds, and holds a store lease while loaded. Later: the script filter follows `allowedLanguages`, Auto included; the unused `loadRecommended` is gone, and a failed file transcription releases its manager |
| `Sources/LiveSpeech/SileroVoiceActivityDetector.swift` | `Sources/TranscriptionKit/SileroVoiceActivityDetector.swift` | Seam: loads through `LocalModelStore` and holds a store lease while loaded |
| `Sources/LiveSpeech/ModelCatalog.swift` | `Sources/ModelStoreKit/ModelRegistry.swift` | Extract: the Parakeet v3 pin as a `ModelManifest`, with no task or folder name |
| `Sources/LiveSpeech/ModelCatalog+ParakeetUltra.swift` | `Sources/ModelStoreKit/ModelCatalog+ParakeetUltra.swift` | Seam: a `ModelManifest`, with no task or folder name. Later: the comment says where it is the default |
| `Sources/LiveSpeech/ModelCatalog+SileroVAD.swift` | `Sources/ModelStoreKit/ModelCatalog+SileroVAD.swift` | Seam: a `ModelManifest`, with no task or folder name |
| `Sources/SpeechCore/TranscriptTypes.swift` | `Sources/PortavozCore/TranscriptTypes.swift` | Renames. Later: the unused `Speaker` is gone |
| `Sources/SpeechCore/LanguagePolicy.swift` | `Sources/PortavozCore/LanguagePolicy.swift` | Renames. Later: the unused `SummaryLanguagePolicy` is gone, and a stored `auto` is recognized in any case |
| `Sources/SpeechCore/TranscriptContentPolicy.swift` | `Sources/PortavozCore/TranscriptContentPolicy.swift` | Renames. Later: the unused segment filters are gone |
| `Tests/LiveSpeechTests/CaptionCoalescerTests.swift` | `Tests/PortavozKitTests/CaptionCoalescerTests.swift` | Renames |
| `Tests/LiveSpeechTests/CaptionCoalescerTokenModeTests.swift` | `Tests/PortavozKitTests/CaptionCoalescerTokenModeTests.swift` | Renames |
| `Tests/LiveSpeechTests/ParakeetLanguageConfigurationTests.swift` | `Tests/PortavozKitTests/ParakeetLanguageConfigurationTests.swift` | Renames. Later: cases follow `allowedLanguages` |
| `Tests/LiveSpeechTests/ParakeetTokenRevisionReducerTests.swift` | `Tests/PortavozKitTests/ParakeetTokenRevisionReducerTests.swift` | Renames |
| `Tests/LiveSpeechTests/ParakeetAudioChunkTests.swift` | `Tests/PortavozKitTests/ParakeetAudioChunkTests.swift` | Renames |
| `Tests/LiveSpeechTests/ParakeetLiveWorkProbeTests.swift` | `Tests/PortavozKitTests/ParakeetLiveWorkProbeTests.swift` | Renames |
| `Tests/LiveSpeechTests/SpeechAnalyzerLiveEngineTests.swift` | `Tests/PortavozKitTests/SpeechAnalyzerLiveEngineTests.swift` | Renames |
| `Tests/LiveSpeechTests/SpeechAnalyzerLifetimeTests.swift` | `Tests/PortavozKitTests/SpeechAnalyzerLifetimeTests.swift` | Renames |
| `Tests/LiveSpeechTests/ParakeetIntegrationTests.swift` | `Tests/PortavozKitTests/ParakeetIntegrationTests.swift` | Seam: an explicit scratch store from `SECRETEO_MODEL_ROOT` |
| `Tests/LiveSpeechTests/SileroVoiceActivityDetectorTests.swift` | `Tests/PortavozKitTests/SileroVoiceActivityDetectorTests.swift` | Seam: an explicit scratch store |
| `Tests/LiveSpeechTests/TranscriptionTests.swift` | `Tests/PortavozAppTests/TranscriptionTests.swift` | Extract: the engine tests, without the catalog, store and Whisper ones |
| `Tests/LiveSpeechTests/ModelCatalogTests.swift` | `Tests/PortavozAppTests/TranscriptionTests.swift` | Extract: the three pins, without task or folder name checks |
| `Tests/LiveSpeechTests/ParakeetSegmentMapper+LiveStream.swift` | `Tests/PortavozAppTests/DictationVendorProbe.swift` | Extract: the mapper test helper |
| `Sources/DictationSession/Delivery/CapturedDictationDestination.swift` | `Sources/portavoz-app/CapturedDictationDestination.swift` | Renames. Later: the session route refuses a focused element owned by another process |
| `Sources/DictationSession/Delivery/DictationCaretCase.swift` | `Sources/portavoz-app/DictationCaretCase.swift` | Seam: a sentence start keeps protected and mixed-case spellings. Later: a comment drops a source decision number |
| `Sources/DictationSession/Delivery/DictationCaretJoin.swift` | `Sources/portavoz-app/DictationCaretJoin.swift` | Renames |
| `Sources/DictationSession/Delivery/DictationClipboard.swift` | `Sources/portavoz-app/DictationClipboard.swift` | Seam: a late copy still restores, a borrow is refused during a copy, and an overdue restore outlasts a mutation. Later: a verified paste shortens its pending restore; a copied selection carries what the editor says about it, and text the user copies while a synthetic copy is pending is kept |
| `Sources/DictationSession/Delivery/DictationInsertion.swift` | `Sources/portavoz-app/DictationInsertion.swift` | Seam: a correction range is checked before the field is touched |
| `Sources/DictationSession/Delivery/DictationTextReadback+Accessibility.swift` | `Sources/portavoz-app/DictationTextReadback+Accessibility.swift` | Renames |
| `Sources/DictationSession/Delivery/DictationTextReadback.swift` | `Sources/portavoz-app/DictationTextReadback.swift` | Renames |
| `Sources/DictationSession/Delivery/PasteboardSnapshot.swift` | `Sources/portavoz-app/PasteboardSnapshot.swift` | Renames. Later: a snapshot can be made from text just written |
| `Sources/DictationSession/Delivery/TextInserter.swift` | `Sources/portavoz-app/TextInserter.swift` | Seam: layouts match by exact name, and the copy event runs on the main actor. Later: a verified paste returns the clipboard after 50 ms; the layout lookup passes the no-dead-keys mask instead of its bit index |
| `Tests/DictationSessionTests/Delivery/DictationClipboardBoundaryTests.swift` | `Tests/PortavozAppTests/DictationClipboardBoundaryTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Delivery/DictationClipboardInsertionTests.swift` | `Tests/PortavozAppTests/DictationClipboardInsertionTests.swift` | Renames |
| `Tests/DictationSessionTests/Delivery/DictationCaretCaseTests.swift` | `Tests/PortavozAppTests/DictationCaretCaseTests.swift` | Renames |
| `Tests/DictationSessionTests/Delivery/DictationCaretJoinTests.swift` | `Tests/PortavozAppTests/DictationCaretJoinTests.swift` | Renames |
| `Tests/DictationSessionTests/Delivery/TextInsertionReadbackTests.swift` | `Tests/PortavozAppTests/TextInsertionReadbackTests.swift` | Renames |
| `Tests/DictationSessionTests/Delivery/TextInsertionTargetTests.swift` | `Tests/PortavozAppTests/TextInsertionTargetTests.swift` | Renames |
| `Tests/DictationSessionTests/Support/TestPolling.swift` | `Tests/PortavozTestSupport/TestPolling.swift` | Renames |
| `Tests/DictationSessionTests/Support/ControlledTestSleep.swift` | `Tests/PortavozTestSupport/ControlledTestSleep.swift` | Renames. Later: the unused main-actor event helper is gone |
| `Sources/DictationSession/AppLanguage.swift` | `Sources/portavoz-app/AppLanguage.swift` | Extract: without the view modifier, which arrives with Settings |
| `Sources/DictationSession/DictationAutoStop.swift` | `Sources/portavoz-app/DictationAutoStop.swift` | Seam: imports `LiveSpeech`, uses `LocalModelStore`. Later: a detector reset is reported as a reset |
| `Sources/DictationSession/DictationCaptureOwnership.swift` | `Sources/portavoz-app/DictationCaptureOwnership.swift` | Renames |
| `Sources/DictationSession/DictationCapturePolicy.swift` | `Sources/portavoz-app/DictationCapturePolicy.swift` | Seam: imports `SpeechCore`. Later: a held trigger needs 0.25 s of capture, and the relay bound counts the frames of each queued chunk |
| `Sources/DictationSession/DictationCorrections.swift` | `Sources/portavoz-app/DictationCorrections.swift` | Renames |
| `Sources/DictationSession/DictationFeedbackTimer.swift` | `Sources/portavoz-app/DictationFeedbackTimer.swift` | Renames. Later: the unused `isCounting` is gone |
| `Sources/DictationSession/DictationLastText.swift` | `Sources/portavoz-app/DictationLastText.swift` | Seam: expired text leaves memory on time, and a clear notifies its owner. Later: `renew` keeps the alternate of the same words, and a list is held with and without its formatting |
| `Sources/DictationSession/DictationMicrophoneReadiness.swift` | `Sources/portavoz-app/DictationMicrophoneReadiness.swift` | Seam: imports `SpeechCore`. Later: ready waits for the first audible buffer, or 1.5 s of silent audio; two messages name Dictation settings; a device macOS rejects gets the check-the-microphone message |
| `Sources/DictationSession/DictationPauseDetector.swift` | `Sources/portavoz-app/DictationPauseDetector.swift` | Seam: imports `SpeechCore`. Later: the session's analyses include `DictationTrailingSilence`; a detector reset or the padding over a capture gap restarts the pause |
| `Sources/DictationSession/DictationRuntimeAcquisition.swift` | `Sources/portavoz-app/DictationRuntimeAcquisition.swift` | Renames. Later: a cancelled session does not wait for its load to return |
| `Sources/DictationSession/DictationSessionMeasurement.swift` | `Sources/portavoz-app/DictationSessionMeasurement.swift` | Seam: imports `SpeechCore`. Later: the timing record's `diagnostics`, schema 2 |
| `Sources/DictationSession/DictationSoundCue.swift` | `Sources/portavoz-app/DictationSoundCue.swift` | Renames |
| `Sources/DictationSession/DictationSpeechGate.swift` | `Sources/portavoz-app/DictationSpeechGate.swift` | Seam: imports `SpeechCore`. Later: a comment gives the real duration |
| `Sources/DictationSession/DictationTranscriptProjection.swift` | `Sources/portavoz-app/DictationTranscriptProjection.swift` | Seam: imports `SpeechCore` and `LiveSpeech` |
| `Sources/DictationSession/L10n.swift` | `Sources/portavoz-app/L10n.swift` | Renames |
| `Sources/DictationSession/LiveSpeechSelection.swift` | `Sources/portavoz-app/LiveSpeechSelection.swift` | Seam: imports `LiveSpeech`, dictation only with no meeting lane. Later: names the dictation languages |
| `Sources/DictationSession/MicrophoneInputSelection.swift` | `Sources/portavoz-app/MicrophoneInputSelection.swift` | Renames. Later: a Bluetooth system default gives way to the built-in microphone while the lid is open |
| `Sources/DictationSession/LiveTranscriptionRuntime.swift` | `Sources/portavoz-app/LiveTranscriptionAttacher.swift` | Extract: only the runtime handle, the attacher is meeting code |
| `Sources/DictationSession/DictationSpeechGate+Silero.swift` | `Sources/portavoz-app/AppServices+DictationSpeechGate.swift` | Extract: the gate rules, with `LocalModelStore` |
| `Tests/DictationSessionTests/DictationPauseDetectorTests.swift` | `Tests/PortavozAppTests/DictationPauseDetectorTests.swift` | Seam: imports `SpeechCore`. Later: cases for the detector reset and for padding; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/DictationSpeechGateTests.swift` | `Tests/PortavozAppTests/DictationSpeechGateTests.swift` | Seam: the composition tests build the feature, and the detector test on turning on dictation is rewritten to expect no download, because the detector comes with the speech model. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/DictationTranscriptProjectionTests.swift` | `Tests/PortavozAppTests/DictationTranscriptProjectionTests.swift` | Seam: imports `LiveSpeech` and `SpeechCore` |
| `Tests/DictationSessionTests/LiveSpeechSelectionTests.swift` | `Tests/PortavozAppTests/LiveSpeechSelectionTests.swift` | Extract: the dictation preference and routing, with no meeting lane. The routing tests build the feature, and the Ultra default test is rewritten for v3 readiness and load, because Ultra cannot be selected yet. Later: its defaults live in a scratch directory |
| `Sources/DictationSession/Triggers/DictationShortcut.swift` | `Sources/portavoz-app/DictationShortcut.swift` | Seam: `pause()`, which frees the combination while the recorder listens |
| `Sources/DictationSession/Triggers/EventTapThread.swift` | `Sources/portavoz-app/ModifierKeyPTT.swift` | Extract: the tap handles, shared by the modifier, mouse and Space taps |
| `Sources/DictationSession/Triggers/GlobalHotkey.swift` | `Sources/portavoz-app/GlobalHotkey.swift` | Renames |
| `Sources/DictationSession/Triggers/HotkeySetting.swift` | `Sources/portavoz-app/HotkeySetting.swift` | Seam: its own default shortcut, and without the recorder view, which is in `Settings/HotkeyRecorder.swift`. Later: reads a second set of keys for the one-shot shortcut |
| `Sources/DictationSession/Triggers/HotkeySetting+Labels.swift` | `Sources/portavoz-app/HotkeySetting+Labels.swift` | Renames |
| `Sources/DictationSession/Triggers/ModifierKeyPTT.swift` | `Sources/portavoz-app/ModifierKeyPTT.swift` | Seam: the tap handles are internal for the test. Fixes: the event tap callback is a static closure outside `MainActor`, so the first key event no longer asserts main-queue isolation on the tap thread. Later: `stored` resolves an unknown saved value to the standard key for every reader; the tap thread is shared through `EventTapThread.swift` |
| `Sources/DictationSession/Triggers/MouseButtonPTT.swift` | `Sources/portavoz-app/MouseButtonPTT.swift` | Seam: a lost tap ends a hold, and without the recorder view, which is in `Settings/MouseButtonRecorder.swift`. Later: the tap thread is shared through `EventTapThread.swift` |
| `Sources/DictationSession/Triggers/MousePTTGesture.swift` | `Sources/portavoz-app/MousePTTGesture.swift` | Seam: adds the hold tracker. Later: a comment no longer describes the source app's targets |
| `Tests/DictationSessionTests/Triggers/GlobalHotkeyRoutingTests.swift` | `Tests/PortavozAppTests/GlobalHotkeyRoutingTests.swift` | Renames |
| `Tests/DictationSessionTests/Triggers/DictationShortcutTests.swift` | `Tests/PortavozAppTests/DictationShortcutTests.swift` | Seam: the inert composition test checks the disposable feature instead of a shortcut fixture, which this app does not have. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Triggers/HotkeySettingTests.swift` | `Tests/PortavozAppTests/HotkeySettingTests.swift` | Renames. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Triggers/ModifierKeyGestureTests.swift` | `Tests/PortavozAppTests/ModifierKeyGestureTests.swift` | Renames. Later: a test drives the event tap callback from a background thread; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Triggers/MousePTTGestureTests.swift` | `Tests/PortavozAppTests/MousePTTGestureTests.swift` | Renames. Later: the stop test builds the shared tap thread, and a test drives the tap callback |
| `Sources/DictationSession/DictationController.swift` | `Sources/portavoz-app/DictationController.swift` | Seam: imports the split targets, messages that named Portavoz's engine and panels are rewritten, and the panel is a placeholder for now. Fixes: a cancelled session corrects nothing, an old transform keeps its hands off a new Escape key, a capture failure keeps the words, expired words leave its state, a closed notice frees Paste last, and Paste last says whether it sent anything. Later: the stop tail ends early once the audio after Stop is silent, and a stop while preparing moves the session to listening; the timing log gets the microphone, the first sound and the stop tail's numbers; interrupted words stay in a card no trigger replaces, and a held release finishes as a hold; the unused `toggle(services:)` is gone, and failure notices share one duration; only an engine bound to one language waits for a website rule before loading |
| `Sources/DictationSession/DictationController+Delivery.swift` | `Sources/portavoz-app/DictationController.swift` | Extract: delivery presentation, recovery, replay, Paste last, feedback dismissal and mouse gesture extensions split out of `DictationController.swift`. Later: a replay keeps the alternate of the same words, the unused history-failure helper is gone, and the app that receives a replay decides whether a list is formatted |
| `Sources/DictationSession/DictationController+Transform.swift` | `Sources/portavoz-app/DictationController.swift` | Extract: text mode selection, Polish, translation, stop tail, pause auto-stop and cancel-key extensions split out of `DictationController.swift`. Later: holds the failure notice duration; Polish protects the phrases `literal` kept and starts no list; polishes long dictations in chunks |
| `Sources/DictationSession/DictationController+Corrections.swift` | `Sources/portavoz-app/DictationController.swift` | Extract: spoken corrections and learnable correction extensions split out of `DictationController.swift`, plus opt-in post-paste edit learning. Later: uses the shared notice durations; a correction writes amounts only when the session does; nothing is learned into an unreadable list; a corrected list also keeps a form on one line |
| `Sources/DictationSession/DictationController+History.swift` | `Sources/portavoz-app/DictationController+History.swift` | Seam: imports the split targets, and the draft can be forgotten. Later: a failed save shows its notice through the injected wait, and the spoken interval is required |
| `Sources/DictationSession/DictationController+Hotkey.swift` | `Sources/portavoz-app/DictationController+Hotkey.swift` | Renames. Later: a held release finishes as a hold; a one-shot shortcut that forces the mode of one dictation |
| `Sources/DictationSession/DictationController+ModifierKey.swift` | `Sources/portavoz-app/DictationController+ModifierKey.swift` | Renames. Later: a held release finishes as a hold |
| `Sources/DictationSession/DictationController+Ownership.swift` | `Sources/portavoz-app/DictationController+Ownership.swift` | Renames |
| `Sources/DictationSession/DictationController+PasteLast.swift` | `Sources/portavoz-app/DictationController+PasteLast.swift` | Seam: paste chooses its text by the kind of session, in `DictationController.swift` |
| `Sources/DictationSession/DictationController+Stats.swift` | `Sources/portavoz-app/DictationController+Stats.swift` | Seam: imports the split targets. Later: the spoken interval is required |
| `Sources/DictationSession/DictationSessionDependencies.swift` | `Sources/portavoz-app/DictationSessionDependencies.swift` | Seam: imports the split targets, and caret case reads the injected defaults. Later: dictation sends its allowed languages, and the live microphone reads `SystemInput`; the unused `transcriptionHints(languageOverride:)` is gone; Polish receives the phrases `literal` kept |
| `Sources/DictationSession/DictationAdmission.swift` | `Sources/portavoz-app/DictationAdmission.swift` | Extract: the port and lease, the composition stays out |
| `Sources/DictationSession/DictationTextPreferences.swift` | `Sources/portavoz-app/DictationTextPreferences.swift` | Seam: imports the split targets. Later: lists the phrases `literal` kept, leaves amounts in words while spoken corrections are on, writes no list in a terminal, and tells an unreadable replacement, recipe or profile list from an empty one |
| `Sources/DictationSession/Panel/DictationPanelAnchor.swift` | `Sources/portavoz-app/DictationPanelAnchor.swift` | Renames |
| `Sources/DictationSession/AppleDictationTranslator.swift` | `Sources/portavoz-app/AppleDictationTranslator.swift` | Seam: imports the split targets |
| `Sources/DictationKit/DictationTextPolishing.swift` | `Sources/IntelligenceKit/DictationTextPolishing.swift` | Renames |
| `Sources/DictationKit/PolishDictation.swift` | `Sources/ApplicationKit/PolishDictation.swift` | Seam: imports the split targets. Later: writes amounts as figures again when the model spells them out, unless the session leaves them in words, and starts a list only where the caller allows it; names each skip for the timing log |
| `Sources/DictationKit/TranslateDictation.swift` | `Sources/ApplicationKit/TranslateDictation.swift` | Renames |
| `Sources/Polish/DictationPolishPrompt.swift` | `Sources/IntelligenceKit/DictationPolishPrompt.swift` | Renames. Later: asks for `- ` bullets where a spoken list may start one, and passes the source to the reasoning filter |
| `Sources/Polish/ReasoningEnvelope.swift` | `Sources/IntelligenceKit/ReasoningEnvelope.swift` | Renames. Later: a comment names local models only; also strips `<thought>` blocks and Gemma 4 `<\|channel>thought...<channel\|>` blocks, keeping tags the source already holds |
| `Sources/Polish/GenerationOptions+Greedy.swift` | `Sources/IntelligenceKit/GenerationOptions+Greedy.swift` | Seam: a comment no longer names the source app |
| `Sources/Polish/OpenAICompatibleChatCodec.swift` | `Sources/IntelligenceKit/BYOK.swift` | Extract: the chat codec, with an error of its own and no answer-only parse. Later: the request handles no cookies and skips the local cache |
| `Sources/Polish/OllamaService.swift` | `Sources/IntelligenceKit/OllamaService.swift` | Extract: the endpoint, the model list, which tells a silent Ollama from one with no models, and the Polish client. Later: `/api/tags` refuses redirects through `DataEgressRedirectBlocker`; the list marks cloud and embedding-only models, reads `model` as well as `name`, and throws when unreadable; an Ollama model is found under every name Ollama accepts; it uses `LoopbackURLSession`; it detects the installed app, recommends models by memory, pulls local ones and asks `/api/show` whether a model thinks |
| `Sources/Polish/DictationTextPolishers.swift` | `Sources/IntelligenceKit/DictationTextPolishers.swift` | Seam: imports `DictationKit`, no MLX, no scheduler, and metadata with no meeting, operation or consent fields |
| `Sources/Polish/FoundationModelsAvailability.swift` | `Sources/IntelligenceKit/FoundationModelSummaryProvider.swift` | Extract: the availability check and its reasons |
| `Sources/Polish/DataEgress.swift` | `Sources/PortavozCore/DataEgress.swift` | Extract: destination scope, provider disclosure, request, response, error and port, for Polish only. Later: a comment says why hosts are compared as text |
| `Sources/Polish/URLSessionDataEgressGateway.swift` | `Sources/IntegrationsKit/URLSessionDataEgressGateway.swift` | Extract: the Polish validation and transport, with no receipt journal ([D24](DECISIONS.md#d24-polish-sends-text-only-to-a-loopback-address-and-keeps-no-journal)). Later: it uses `LoopbackURLSession`, checks that the body names the disclosed model and checks Ollama model locality before posting |
| `Sources/DictationSession/FoundationModelsCapability.swift` | `Sources/portavoz-app/FoundationModelsCapability.swift` | Seam: the fallback engine is Ollama instead of MLX |
| `Sources/DictationSession/DictationPolishRouter.swift` | `Sources/portavoz-app/AppServices+DictationPolish.swift` | Seam: two engines with Polish's own preference keys, messages point at Settings, and no MLX or resource governor. Later: the gateway owns the model-list check; says which engines may get text before capture ends |
| `Tests/PolishTests/DictationPolishPromptTests.swift` | `Tests/PortavozKitTests/DictationPolishPromptTests.swift` | Renames. Later: covers the spoken list rule |
| `Tests/PolishTests/OllamaChatTests.swift` | `Tests/PortavozKitTests/IntelligenceTests.swift` | Extract: the chat codec, Ollama model list and reasoning tests, on a loopback endpoint. Later: the chat request handles no cookies and skips the local cache |
| `Tests/PolishTests/DataEgressGatewayTestDoubles.swift` | `Tests/PortavozTestSupport/DataEgressGatewayTestDoubles.swift` | Extract: the capturing gateway |
| `Tests/PolishTests/DictationTextPolisherTests.swift` | `Tests/PortavozKitTests/DictationTextPolisherTests.swift` | Extract: without the MLX tests |
| `Tests/PolishTests/DictationPolishEgressTests.swift` | `Tests/PortavozKitTests/DictationPolishEgressTests.swift` | Extract: the gateway tests, rewritten for one operation with no store or journal |
| `Tests/DictationSessionTests/Session/DictationPolishRouterTests.swift` | `Tests/PortavozAppTests/DictationPolishRouterTests.swift` | Extract: without the MLX tests, plus the default engine. Later: its defaults live in a scratch directory |
| `Sources/DictationSession/Settings/DictationTextSettingsModel.swift` | `Sources/portavoz-app/DictationTextSettingsModel.swift` | Seam: `reload()`, for an import that writes the same keys. Later: the three profile setters share one helper |
| `Sources/DictationSession/Settings/DictationRecipeSettings.swift` | `Sources/portavoz-app/DictationRecipeSettings.swift` | Seam: no helper text, the instruction field named instead of asked about, labels in title case, row identifiers joined from a prefix, and the list always open in its card |
| `Sources/DictationSession/Settings/DictationTranslationSettings.swift` | `Sources/portavoz-app/DictationTranslationSettings.swift` | Seam: a status and the download only when translation is on and needs them, and the label in title case. Later: a redundant main-actor hop is gone |
| `Tests/DictationSessionTests/Session/DictationRecipePreferenceTests.swift` | `Tests/PortavozAppTests/DictationRecipeTests.swift` | Extract: the preference and Settings tests, guarded like the other suites that read the argument domain. Later: its defaults live in a scratch directory; covers lists in a terminal |
| `Tests/PolishTests/DictationRecipePromptTests.swift` | `Tests/PortavozAppTests/DictationRecipeTests.swift` | Extract: the prompt tests |
| `Sources/DictationSession/Rewrite/SelectionRewriteController.swift` | `Sources/portavoz-app/SelectionRewriteController.swift` | Seam: imports the split targets, and two messages name the rewrite and the model instead of the summary engine. Later: a new preview clears Copied; asks before rewriting a doubtful whole line and offers it as Copy only; checks the selection again under the replace lease; and a rewrite starts no list in a terminal |
| `Sources/DictationSession/Rewrite/SelectionCapture.swift` | `Sources/portavoz-app/SelectionCapture.swift` | Seam: imports the split targets. Later: the unused capture source is gone; a ⌘C capture rejects a marked empty selection, flags a doubtful whole line and is checked with a second copy |
| `Sources/DictationSession/Rewrite/SelectionRewritePanel.swift` | `Sources/portavoz-app/SelectionRewritePanel.swift` | Seam: imports the split targets, no helper text and a preview that much shorter, and recipe identifiers joined from a prefix. Later: only the panel window stays here; the view moved out to `SelectionRewriteCard.swift` and its sizes to `SelectionRewriteLayout.swift`, which are Secreteo's own; shares the dictation panel's fallback lift and uses the system floating level |
| `Sources/DictationSession/Rewrite/DictationFeature+SelectionRewrite.swift` | `Sources/portavoz-app/AppServices+SelectionRewrite.swift` | Seam: the feature instead of the app's services, the shortcut as a `HotkeySetting` through the injectable registrar, and its Settings binding. Later: follows the capture without a source; a seed for the doubtful whole line |
| `Tests/DictationSessionTests/Session/SelectionRewriteTests.swift` | `Tests/PortavozAppTests/SelectionRewriteTests.swift` | Seam: imports the split targets. Later: a case for the Copied state; cases for the empty-selection marker, the second copy and the doubtful whole line |
| `Tests/SecreteoUITests/SelectionRewriteUITests.swift` | `Tests/PortavozUITests/SelectionRewriteUITests.swift` | Seam: assertions for choosing again, cancelling and the spoken instruction. Later: recipes are chips, with the overflow menu and the live instruction asserted; the doubtful whole line asserted |
| `Sources/DictationSession/Settings/DictationFeature+TextProfiles.swift` | `Sources/portavoz-app/AppServices+DictationTextProfiles.swift` | Seam: the feature instead of the app's services, and no message in the chooser |
| `Sources/DictationSession/Settings/DictationProfileSettings.swift` | `Sources/portavoz-app/DictationTextSettingsSection.swift` | Extract: the application profiles, without the privacy note, labels in title case, and row identifiers joined from a prefix |
| `Sources/DictationSession/Fixtures/DictationProfilePickerUITestFixture.swift` | `Sources/portavoz-app/AppServices+DictationTextProfileUITestFixture.swift` | Renames |
| `Sources/DictationSession/Fixtures/DictationUITestFixture.swift` | `Sources/portavoz-app/AppServices+DictationUITestFixture.swift` | Extract: without the composition extension, and the ticking clock starts at the current date so retention keeps its records; a capture failure can fail before any caption |
| `Sources/DictationSession/Fixtures/DictationNativeUITestFixture.swift` | `Sources/portavoz-app/AppServices+DictationNativeUITestFixture.swift` | Seam: a line wrapped for the longer identifier |
| `Sources/DictationSession/Fixtures/DictationNativeControllerUITestFixture.swift` | `Sources/portavoz-app/AppServices+DictationNativeControllerUITestFixture.swift` | Renames |
| `Tests/DictationSessionTests/Session/DictationControllerTests.swift` | `Tests/PortavozAppTests/DictationControllerTests.swift` | Seam: imports the split targets. Later: asserts the allowed languages; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Session/DictationSessionLifecycleTests.swift` | `Tests/PortavozAppTests/DictationSessionLifecycleTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationDeliveryOutcomeTests.swift` | `Tests/PortavozAppTests/DictationDeliveryOutcomeTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationDeliveryPhaseTests.swift` | `Tests/PortavozAppTests/DictationDeliveryPhaseTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationStreamingProjectionTests.swift` | `Tests/PortavozAppTests/DictationStreamingProjectionTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationPasteLastTests.swift` | `Tests/PortavozAppTests/DictationPasteLastTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationSpeechGateDeliveryTests.swift` | `Tests/PortavozAppTests/DictationSpeechGateDeliveryTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationSessionMeasurementTests.swift` | `Tests/PortavozAppTests/DictationSessionMeasurementTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationModifierOwnershipTests.swift` | `Tests/PortavozAppTests/DictationModifierOwnershipTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationPolishDeliveryTests.swift` | `Tests/PortavozAppTests/DictationPolishDeliveryTests.swift` | Seam: imports the split targets. Later: cases for Paste Last keeping the alternate, `literal` phrases and spoken lists |
| `Tests/DictationSessionTests/Session/DictationTranslationDeliveryTests.swift` | `Tests/PortavozAppTests/DictationTranslationDeliveryTests.swift` | Seam: imports the split targets. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Session/DictationTextModeDeliveryTests+NativeController.swift` | `Tests/PortavozAppTests/DictationTextModeDeliveryTests+NativeController.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/DictationCorrectionTests.swift` | `Tests/PortavozAppTests/DictationCorrectionTests.swift` | Extract: without the practice test, which arrives with Practice. Later: the parser cases live only in `DictationKitTests`; its defaults live in a scratch directory; cases for amounts |
| `Tests/DictationSessionTests/Session/DictationColdStartTests.swift` | `Tests/PortavozAppTests/DictationColdStartTests.swift` | Extract: without the prewarm tests, which arrive with the composition. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Session/DictationReadinessTests.swift` | `Tests/PortavozAppTests/DictationReadinessTests.swift` | Extract: without the settings file test. The composition tests build the feature, and the microphone tests clear the preference they leave in the argument domain. Later: silent PCM disarms the deadline but leaves the session preparing, and a second press while it stops keeps the words; the Bluetooth default is covered, and the selection tests pin `SystemInput`; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Session/DictationTextModeDeliveryTests.swift` | `Tests/PortavozAppTests/DictationTextModeDeliveryTests.swift` | Seam: the composition and chooser tests build the feature instead of the app's services. The database admission test is rewritten for the feature's start, because a database that cannot open no longer fails it. Later: its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Delivery/DictationDestinationRecoveryTests.swift` | `Tests/PortavozAppTests/DictationDestinationRecoveryTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/DictationAutoStopTests.swift` | `Tests/PortavozAppTests/DictationAutoStopTests.swift` | Seam: imports the split targets |
| `Tests/DictationSessionTests/Session/TranslateDictationTests.swift` | `Tests/PortavozKitTests/TranslateDictationTests.swift` | Seam: imports the split targets |
| `Tests/DictationKitTests/PolishDictationTests.swift` | `Tests/PortavozKitTests/PolishDictationTests.swift` | Seam: imports the split targets. Later: cases for amounts the model spells out, their units and `literal` phrases |
| `Tests/DictationSessionTests/Support/ExclusiveArgumentDomain.swift` | `Tests/PortavozAppTests/ExclusiveArgumentDomain.swift` | Renames |
| `Tests/DictationSessionTests/Support/DictationAdmission+Testing.swift` | `Tests/PortavozAppTests/DictationAdmissionTests.swift` | Extract: only the admission helpers |
| `Sources/DictationSession/DictationOwnershipCoordinator.swift` | `Sources/portavoz-app/DictationOwnershipCoordinator.swift` | Seam: the legacy peers are the other app's builds, not this app's, this app never claims at launch but takes an unowned dictation when its user finishes setup, the user can take ownership and hear why it failed, readiness comes from the composition, a busy turn off retries, and a corrupt file can be seeded and reset |
| `Tests/DictationSessionTests/Session/DictationOwnershipCoordinatorTests.swift` | `Tests/PortavozAppTests/DictationOwnershipCoordinatorTests.swift` | Seam: the composition cases build the feature, and the tests claim the owner themselves. The first run test is inverted, because only Portavoz claims. Later: follows the capture without a source; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/Session/DictationAdmissionTests.swift` | `Tests/PortavozAppTests/DictationAdmissionTests.swift` | Seam: the composition case builds the feature, and the test helpers live in `DictationAdmission+Testing.swift`. Later: follows the capture without a source; its defaults live in a scratch directory; cases for a handoff and a cancel during the second copy |
| `Sources/DictationSession/Panel/DictationPanel.swift` | `Sources/portavoz-app/DictationPanel.swift` | Seam: two comments lose the source's internal identifiers. Fixes: the meter and the icon's pulse stop at Stop. Later: the dictating strip and the height authority moved out to `DictationCapsule.swift` and `DictationPanelLayout.swift`, which are Secreteo's own. Later: the verified confirmation moved out to `DictationResultPill.swift`, Secreteo's own, and outcomes are sized by their measured content; a failure with words opens as a card; uses the system floating level directly |
| `Sources/DictationSession/Panel/DictationCompactIndicator.swift` | `Sources/portavoz-app/DictationCompactIndicator.swift` | Seam. Fixes: the meter and the icon's pulse stop at Stop. Its strip view was later replaced by the glyph-only indicator, which is not ported code. Later: a comment matches the layout |
| `Sources/DictationSession/Panel/DictationCopyStatusLabel.swift` | `Sources/portavoz-app/DictationCopyStatusLabel.swift` | Renames. Later: one line on the card's action row, the Copy result followed by where the words are kept |
| `Sources/DictationSession/Panel/DictationNoSpeechView.swift` | `Sources/portavoz-app/DictationNoSpeechView.swift` | Renames. Later: laid out by `DictationOutcomeCard.swift`, Secreteo's own; the title and its reason are shorter; Discard takes Escape |
| `Sources/DictationSession/Panel/DictationPanelTranscript.swift` | `Sources/portavoz-app/DictationPanelTranscript.swift` | Renames. Later: `DictationCapsuleTranscript`, the one-line view, is Secreteo's own; a comment says why the cut lands on a word |
| `Sources/DictationSession/Panel/DictationRecoveryView.swift` | `Sources/portavoz-app/DictationRecoveryView.swift` | Renames. Later: laid out by `DictationOutcomeCard.swift`; Reinsert shows only when the field can be retried; a clipboard that could not be backed up says so; Reinsert and Discard take Return and Escape; a failure with words has its own card |
| `Sources/DictationSession/Panel/DictationWaveform.swift` | `Sources/portavoz-app/DictationWaveform.swift` | Seam. Fixes: it stops at Stop and its canvas renders asynchronously, because a slow window server blocked the main thread on each frame. Later: only the two waves and the animation rule the light uses remain |
| `Tests/DictationSessionTests/Panel/DictationPanelAnchorTests.swift` | `Tests/PortavozAppTests/DictationPanelAnchorTests.swift` | Seam. Fixes: a new dictation is checked not to keep the last one's anchor |
| `Tests/DictationSessionTests/Panel/DictationCompactIndicatorTests.swift` | `Tests/PortavozAppTests/DictationCompactIndicatorTests.swift` | Seam. Fixes: the settings test clears the shared argument domain, which outranks its suite. Later: a clearer failure message; its defaults live in a scratch directory |
| `Sources/DictationSession/Panel/DictationTextPickers.swift` | `Sources/portavoz-app/DictationTextSettingsSection.swift` | Extract: the two pickers the panel uses |
| `Sources/DictationSession/Settings/DictationSettingsControls.swift` | `Sources/portavoz-app/DictationSection.swift` | Seam: the controls and labels that have behavior here, grouped anew as the Dictation tab's cards, with no helper text, and the microphone picker from `AudioSection.swift`. Later: refreshes when the Settings window becomes key rather than any window, and the hold-key strip resolves an unknown value like the trigger |
| `Sources/DictationSession/Settings/DictationVocabularyEditor.swift` | `Sources/portavoz-app/SettingsView.swift` | Extract: the vocabulary list and add field, with no suggestions from meetings. Later: the field takes several comma or line separated terms and recases a known term in place |
| `Sources/DictationSession/Settings/HotkeyRecorder.swift` | `Sources/portavoz-app/HotkeySetting.swift` | Extract: the recorder view, which hands the setting back instead of saving it and frees the shortcut while listening. Later: stops recording when its window resigns key; also records the optional one-shot shortcut, which can be cleared; its listening state is in `ShortcutCapture.swift`, so only one recorder listens |
| `Sources/DictationSession/Settings/MouseButtonRecorder.swift` | `Sources/portavoz-app/MouseButtonPTT.swift` | Extract: the recorder view, which hands the button back instead of saving it. Later: stops recording when its window resigns key; its listening state is in `ShortcutCapture.swift`, so only one recorder listens |
| `Sources/DictationSession/Settings/DictationShortcutSettings.swift` | `Sources/portavoz-app/DictationShortcutSettings.swift` | Seam: no helper text, and saving goes through the caller |
| `Sources/DictationSession/DictationPracticeField.swift` | `Sources/portavoz-app/DictationPracticeField.swift` | Seam: tells its owner when the words go. Fixes: practice words no longer replace the last dictation |
| `Sources/DictationSession/Settings/DictationPracticeView.swift` | `Sources/portavoz-app/DictationPracticeView.swift` | Seam: reads the feature, literal identifiers per surface instead of a prefix, no helper text, no model preparation, which Settings and onboarding already offer, and the window rather than the row holds the field |
| `Tests/DictationSessionTests/Session/DictationPracticeFieldTests.swift` | `Tests/PortavozAppTests/DictationPracticeFieldTests.swift` | Seam: builds the feature instead of the app's services. Later: its defaults live in a scratch directory |
| `Tests/SecreteoUITests/DictationPracticeUITests.swift` | `Tests/PortavozUITests/DictationPracticeUITests.swift` | Seam: the Settings journey only, and closing the window forgets the words |
| `Sources/AppUI/FirstRunOnboarding.swift` | `Sources/ApplicationKit/FirstRunOnboarding.swift` | Seam: no meeting library, so no decision to remember |
| `Sources/DictationSession/Onboarding/OnboardingModelPreparation.swift` | `Sources/portavoz-app/OnboardingModelPreparation.swift` | Seam: classifies `LocalModelStore` errors, and `DictationFeature` owns the loads |
| `Sources/DictationSession/Onboarding/OnboardingDictationStep.swift` | `Sources/portavoz-app/OnboardingDictationStep.swift` | Seam: binds through the feature, adds the microphone row, shows the permission rows before dictation is on, no helper text, and the practice field and Parakeet Ultra offer are not on this step |
| `Sources/DictationSession/Onboarding/OnboardingView.swift` | `Sources/portavoz-app/OnboardingView.swift` | Extract: the frame, footer and model preparation, around the three dictation steps. The steps' look, the progress and the model and practice steps are Secreteo's own |
| `Tests/DictationSessionTests/Session/OnboardingModelPreparationTests.swift` | `Tests/PortavozAppTests/OnboardingModelPreparationTests.swift` | Seam: `LocalModelStore` errors, plus a busy store and a missing model |
| `Tests/SecreteoUITests/OnboardingUITests.swift` | `Tests/PortavozUITests/OnboardingUITests.swift` | Extract: the model recovery journey, with the dictation steps, Skip, permissions and practice |
| `Sources/DictationSession/Triggers/PasteLastShortcut.swift` | `Sources/portavoz-app/AppServices+PasteLastDictation.swift` | Extract: the key and its default, as a `HotkeySetting`. The registration is in `DictationFeature.swift`, frees the key while a shortcut is being recorded, and is injectable |
| `Sources/DictationSession/Intents/DictationIntents.swift` | `Sources/portavoz-app/PortavozAppIntents.swift` | Extract: the dictation intents and their bridge, which calls one handler instead of posting and holds the search reader instead of an `@AppDependency`. Refusals name ownership, unavailability and Accessibility apart |
| `Sources/DictationSession/Intents/AppServices+DictationIntents.swift` | `Sources/portavoz-app/PortavozAppDelegate.swift` | Extract: the intent outcome, on the controller with the shortcut's dependencies and admission. The feature answers instead of the delegate, a paste in recovery is allowed like the menu's, and a paste that sent nothing says why. The search reader comes from `Sources/portavoz-app/AppServices+DictationIntents.swift` and asks the store directly |
| `Tests/DictationSessionTests/Triggers/DictationIntentTests.swift` | `Tests/PortavozAppTests/DictationIntentTests.swift` | Extract: the tests with no meeting code, plus refusals by ownership. Later: its defaults live in a scratch directory |
| `Sources/DictationAgents/MCPServer.swift` | `Sources/IntegrationsKit/MCPServer.swift` | Seam: the default server name, and a comment no longer names a milestone. Later: valid JSON that is not an object answers invalid request |
| `Sources/DictationAgents/DictationToolbox.swift` | `Sources/portavoz-cli/DictationToolbox.swift` | Seam: imports the split targets, Secreteo's header and consent text, and server instructions of its own instead of a meeting catalog. Later: `list_dictations` reports wrongly typed arguments |
| `Sources/DictationAgents/DictationAgentAccess.swift` | `Sources/ApplicationKit/DictationAgentAccess.swift` | Seam: imports the split targets, with no `ApplicationUseCase` |
| `Sources/DictationStore/DictationStore+Agents.swift` | `Sources/StorageKit/MeetingStore+DictationAgents.swift` | Seam: imports `SpeechCore`. Later: a comment explains how a page is split |
| `Tests/DictationAgentsTests/MCPServerTests.swift` | `Tests/PortavozKitTests/MCPServerTests.swift` | Seam: imports and the server name. Later: a case for JSON that is not a request |
| `Tests/DictationAgentsTests/DictationToolboxTests.swift` | `Tests/PortavozKitTests/DictationToolboxTests.swift` | Seam: imports the split targets, Secreteo's header, and its own server instructions. Later: a case for a wrongly typed argument |
| `Tests/DictationStoreTests/DictationAgentAccessStoreTests.swift` | `Tests/PortavozKitTests/DictationAgentAccessStoreTests.swift` | Extract: without the migration test, because schema v1 already has the column |
| `Sources/DictationSession/DictationModelMemory.swift` | `Sources/portavoz-app/AppServices+DictationPrewarm.swift` | Extract: the prewarm policy, and the profile and dictation's idle delays from `AppModelMemoryPreferences.swift` and `AppModelIdleReleaseScheduler.swift`. Later: `shouldCompile`, the launch load that runs without the prewarm choice, the Always Ready default, and pressure levels; says when Polish may run while listening |
| `Sources/DictationSession/Settings/DictationDictionaryEditor.swift` | `Sources/portavoz-app/DictationDictionaryEditor.swift` | Seam: reads decoded replacements, updates live defaults through callbacks, shows a reset row when unreadable, and imports `DictationKit` |
| `Sources/DictationSession/Panel/DictationPanelSupport.swift` | `Sources/portavoz-app/PVDesign.swift` | Extract: the accent, three symbols, and the locale modifier from `AppLanguage`. Later: the unused symbol and window-level wrappers are gone |
| `Sources/DictationSession/Fixtures/UITestDefaults.swift` | `Sources/portavoz-app/UITestDefaults.swift` | Renames. Later: a comment is corrected |
| `Tests/SecreteoUITests/DictationUITests.swift` | `Tests/PortavozUITests/DictationUITests.swift` | Extract: without the native delivery tests, whose receiver arrives with the signed lane |
| `Tests/SecreteoUITests/DictationCorrectionUITests.swift` | `Tests/PortavozUITests/DictationCorrectionUITests.swift` | Extract: without the dictionary test, which arrives with Settings |
| `Tests/SecreteoUITests/DictationPolishUITests.swift` | `Tests/PortavozUITests/DictationPolishUITests.swift` | Extract: without the Settings tests, which are rewritten for the Polish tab |
| `Tests/SecreteoUITests/DictationTranslationUITests.swift` | `Tests/PortavozUITests/DictationTranslationUITests.swift` | Extract: the Settings test is rewritten for the Polish tab's segments |
| `Tests/SecreteoUITests/DictationTextModeUITests.swift` | `Tests/PortavozUITests/DictationTextModeUITests.swift` | Seam: the Settings tests reach the Text tab, without the privacy note, and drive the chooser with plain keys |
| `Sources/DictationStore/DictationStore+History.swift` | `Sources/StorageKit/MeetingStore+DictationHistory.swift` | Seam: imports `DictationKit` and `SpeechCore`, and deleting, retention, a save that expires rows and a policy change end with a truncating checkpoint |
| `Sources/DictationSession/History/ApplicationUseCase.swift` | `Sources/ApplicationKit/ApplicationUseCase.swift` | Renames. Later: the unused `callAsFunction` is gone |
| `Sources/DictationSession/History/DictationHistoryUseCases.swift` | `Sources/ApplicationKit/DictationHistory.swift` | Seam: imports `SpeechCore` |
| `Sources/DictationSession/History/DictationHistoryModel.swift` | `Sources/portavoz-app/DictationHistoryModel.swift` | Seam: imports `SpeechCore`, with no meeting links or Ask focus ([D2](DECISIONS.md#d2-scope-and-approved-losses)), a change that succeeds clears the last failure, a search from a Shortcut reloads rows already shown, and a search adds dictations close in meaning after every word match ([D25](DECISIONS.md#d25-history-search-adds-meaning-to-words-on-this-mac-and-never-downloads-for-it)). Later: deleting a row the store already purged removes it from the list |
| `Sources/DictationSession/History/DictationFeature+History.swift` | `Sources/portavoz-app/AppServices+DictationSetup.swift` | Extract: the history seed, plus opening the store, and a logged stand-in, which also refuses vector reads and writes, when it cannot open. The statistics seed comes from `DictationStatsModel.swift` |
| `Sources/DictationSession/History/DictationHistoryView.swift` | `Sources/portavoz-app/DictationHistoryView.swift` | Seam: reads the feature in its own window, title case, no helper text, and no meetings or Ask focus. Later: a comment says why a new search lets go of the pinned row |
| `Sources/DictationSession/Settings/DictationHistorySettingsSection.swift` | `Sources/portavoz-app/DictationHistorySettingsSection.swift` | Seam: reads the feature, title case, no helper text, shows a failure, and the agents switch arrives with the MCP server |
| `Sources/DictationStore/DictationStore+Stats.swift` | `Sources/StorageKit/MeetingStore+DictationStats.swift` | Seam: imports `DictationKit` and `SpeechCore`, and deleting ends with a truncating checkpoint |
| `Sources/DictationSession/History/DictationStatsUseCases.swift` | `Sources/ApplicationKit/DictationStats.swift` | Seam: imports `SpeechCore` |
| `Sources/DictationSession/History/DictationStatsModel.swift` | `Sources/portavoz-app/DictationStatsModel.swift` | Seam: imports the split targets, the seed moved to `DictationFeature+History.swift`, a change that succeeds clears the last failure, and nothing is recorded while statistics are off |
| `Sources/DictationSession/History/DictationStatsPanel.swift` | `Sources/portavoz-app/DictationStatsPanel.swift` | Seam: title case, this app's accent, and no typing-speed note. Later: the day tooltip names the weekday and pluralizes the count |
| `Sources/DictationSession/Settings/DictationStatsSettingsSection.swift` | `Sources/portavoz-app/DictationStatsSettingsSection.swift` | Seam: reads the feature, title case, no note, and shows a failure |
| `Tests/DictationStoreTests/DictationStatsStoreTests.swift` | `Tests/PortavozKitTests/DictationStatsStoreTests.swift` | Seam: imports `SpeechCore`, and a new v1 store starts off instead of v58 |
| `Tests/DictationSessionTests/History/DictationStatsTests.swift` | `Tests/PortavozAppTests/DictationStatsTests.swift` | Extract: the tests of the controller and the model |
| `Tests/DictationStoreTests/DictationHistoryStoreTests.swift` | `Tests/PortavozKitTests/DictationHistoryStoreTests.swift` | Seam: v1 instead of v54, imports `SpeechCore`, no `ApplicationKit` |
| `Tests/DictationStoreTests/DictationSearchStoreTests.swift` | `Tests/PortavozKitTests/DictationSearchStoreTests.swift` | Seam: imports `SpeechCore`, and v1 has no migration to index older rows, so a reopened store finds what it saved instead |
| `Tests/DictationSessionTests/History/DictationHistoryModelTests.swift` | `Tests/PortavozAppTests/DictationHistoryModelTests.swift` | Seam: imports `SpeechCore` |
| `Tests/DictationSessionTests/History/DictationHistoryRecordingTests.swift` | `Tests/PortavozAppTests/DictationHistoryRecordingTests.swift` | Seam: builds a `DictationFeature` and reads its store. Later: its defaults live in a scratch directory |
| `Tests/SecreteoUITests/DictationHistoryUITests.swift` | `Tests/PortavozUITests/DictationHistoryUITests.swift` | Seam: opens a window from the menu, English only, filters in the list test, waits for seeded consent, deletes statistics, and no meetings or Ask |
| `Fixtures/DictationSearch/public-synthetic-v1.json` | `Fixtures/DictationSearch/public-synthetic-v1.json` | Renames |
| `Fixtures/DictationValidation/public-synthetic-v1.json` | `Fixtures/DictationValidation/public-synthetic-v1.json` | Seam: adds a twelve-family `stress` cohort of original Secreteo text: spoken web addresses, brands and English inside Spanish |
| `Fixtures/DictationValidation/README.md` | `Fixtures/DictationValidation/README.md` | Seam: `python3 -I` commands, the speech-gate lane runs through `swift test` with `SECRETEO_` variables, the model lanes build with `swift build` and read a scratch store filled by one direct run, the decision rule is named as Portavoz's without its ticket or decision number, and no Dev diagnostics snapshot |
| `Tests/Tooling/Fixtures/DictationBenchmark/README.md` | `Tests/Tooling/Fixtures/DictationBenchmark/README.md` | Seam: `python3 -I` commands, and links the local quality contract and score helper instead of pull requests |
| `Tests/Tooling/Fixtures/DictationBenchmark/synthetic-input-v1.json` | `Tests/Tooling/Fixtures/DictationBenchmark/synthetic-input-v1.json` | Renames |
| `Tests/Tooling/Fixtures/DictationBenchmark/synthetic-report-v1.json` | `Tests/Tooling/Fixtures/DictationBenchmark/synthetic-report-v1.json` | Renames |
| `docs/DICTATION-QUALITY.md` | `docs/DICTATION-QUALITY.md` | Seam: the product is Secreteo, Portavoz's evidence and specs are named as Portavoz's, links that do not exist here are dropped, and the harness section names only what was ported |
| `scripts/dictation_audio.py` | `scripts/dictation_audio.py` | Renames |
| `scripts/dictation_corpus.py` | `scripts/dictation_corpus.py` | Seam: admits the `stress` cohort and pins the extended corpus |
| `scripts/dictation_benchmark.py` | `scripts/dictation_benchmark.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I` |
| `scripts/dictation_field_corpus.py` | `scripts/dictation_field_corpus.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I`; `build` replaces the manifest after a redo, refuses to change its microphone, and reports file errors without paths |
| `scripts/materialize_dictation_corpus.py` | `scripts/materialize_dictation_corpus.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I`; `publish_json` can replace on request, then syncs the directory |
| `scripts/dictation_model_receipt.py` | `scripts/dictation_model_receipt.py` | Renames |
| `scripts/dictation_controller_receipt.py` | `scripts/dictation_controller_receipt.py` | Seam: schema 2 keeps each row's proposed text, which must be valid UTF-8 and match its outcome and exact-match score in NFC. Fixes: an audio-first controller records the microphone before the runtime arrives, so the runtime must follow the microphone and precede the first caption |
| `scripts/run_dictation_model_baseline.py` | `scripts/run_dictation_model_baseline.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I`; passes the scratch store from `--models`; refuses an output inside the repository, compared by file identity |
| `scripts/run_dictation_controller_matrix.py` | `scripts/run_dictation_controller_matrix.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I`; passes the scratch store from `--models`; refuses an output inside the repository, compared by file identity |
| `scripts/run_dictation_model_comparison.py` | `scripts/run_dictation_model_comparison.py` | Seam: finds its siblings after the standard library, so it runs under `python3 -I`, and its comments name no ticket. Fixes: a failed cell counts the words the scorer counts, receipts bind the admitted manifest, and their scores, reference words, critical flags and model metrics are checked against the corpus, a malformed receipt is refused instead of raising, a launcher that cannot start is reported as such, every run that creates its output publishes `outcome.json`, and the decision says when a cohort was not measured or had no v3 errors |
| `Tests/Tooling/test_dictation_model_runner.py` | `Tests/Tooling/test_dictation_model_runner.py` | Seam: imports `scripts` after the standard library and its siblings by name, plus a test that the receivers get only the selected scratch store |
| `Tests/Tooling/test_dictation_controller_runner.py` | `Tests/Tooling/test_dictation_controller_runner.py` | Seam: imports `scripts` after the standard library and its siblings by name, plus tests of audio-first phase order, the proposed text and a refused output inside the repository |
| `Tests/Tooling/test_dictation_controller_matrix.py` | `Tests/Tooling/test_dictation_controller_matrix.py` | Seam: imports `scripts` after the standard library and its siblings by name, and counts the extended corpus |
| `Tests/DictationStoreTests/SentenceEmbedder.swift` | `Sources/IntelligenceKit/SentenceEmbedder.swift` | Seam: no core import, a profile fingerprint string instead of Portavoz's profile type, internal access, shorter comments, and no dimension or asset check, which nothing here reads; test support here, since the app ranks no vectors |
| `Tests/DictationStoreTests/DictationSearchBenchmark.swift` | `Sources/portavoz-cli/CLIDictationSearchBenchmark.swift` | Seam: also takes the observation types from `CLIBenchDictationSearch.swift`; the lexical lane is the history window's search in a `DictationStore` instead of the Ask retrieval, the embedding is a closure, each question is embedded once for both semantic lanes, seeding fails unless every row is kept, a fixture that does not decode says why, and no question parsing or rewrites |
| `scripts/dictation_search_quality.py` | `scripts/dictation_search_quality.py` | Seam: no meeting expansion lane |
| `scripts/record-dictation-field-corpus.swift` | `scripts/record-dictation-field-corpus.swift` | Renames |
| `Tests/Tooling/test_dictation_benchmark.py` | `Tests/Tooling/test_dictation_benchmark.py` | Seam: runs the CLI with `-I`, and imports `scripts` after the standard library |
| `Tests/Tooling/test_dictation_corpus.py` | `Tests/Tooling/test_dictation_corpus.py` | Seam: runs the CLI with `-I`, uses a Secreteo scratch prefix, imports `scripts` after the standard library, and counts the extended corpus |
| `Tests/Tooling/test_dictation_field_corpus.py` | `Tests/Tooling/test_dictation_field_corpus.py` | Extract: admission and recorder tests, without the Ultra comparison, running the CLI with `-I`, and imports `scripts` after the standard library, plus rebuild, microphone and path-free error tests, counting the extended corpus |
| `Tests/Tooling/test_dictation_materialization.py` | `Tests/Tooling/test_dictation_materialization.py` | Seam: renames, imports `scripts` after the standard library, and counts the extended corpus |
| `Tests/Tooling/test_dictation_search_quality.py` | `Tests/Tooling/test_dictation_search_quality.py` | Seam: no meeting expansion lane, and an absent expansion is still reported and never passes |
| `Tests/DictationSessionTests/DictationSpeechGateCorpusTests.swift` | `Tests/PortavozAppTests/DictationSpeechGateCorpusTests.swift` | Seam: an explicit scratch `LocalModelStore`, its manifest revision, and `PrivateJSONWriter` |
| `Tests/DictationSessionTests/DictationModelFixture.swift` | `Tests/PortavozTestSupport/DictationModelFixture.swift` | Seam: pins the extended corpus, and tells whether a path is inside the repository |
| `Tests/DictationSessionTests/DictationModelProbe.swift` | `Tests/PortavozTestSupport/DictationModelProbe.swift` | Seam: imports `SpeechCore` and `LiveSpeech`. Fixes: an empty update of any kind is not first text |
| `Tests/DictationSessionTests/DictationPCMFeeder.swift` | `Tests/PortavozTestSupport/DictationPCMFeeder.swift` | Seam: imports `SpeechCore` |
| `Tests/DictationSessionTests/TranscriptionAccuracy.swift` | `Sources/TranscriptionKit/TranscriptionAccuracy.swift` | Seam: the doc comment names no ticket |
| `Tests/DictationSessionTests/TranscriptionAccuracyTests.swift` | `Tests/PortavozKitTests/TranscriptionAccuracyTests.swift` | Seam: no import, since the scorer is in the same test target |
| `Tests/DictationSessionTests/DictationModelProbeTests.swift` | `Tests/PortavozAppTests/DictationModelProbeTests.swift` | Seam: imports `SpeechCore` and `LiveSpeech`, plus a test for an empty confirmed update |
| `Tests/DictationSessionTests/DictationVendorProbe.swift` | `Tests/PortavozAppTests/DictationVendorProbe.swift` | Seam: no meeting consumer in the parity check, since Secreteo records no meetings |
| `Tests/DictationSessionTests/DictationVendorProbeTests.swift` | `Tests/PortavozAppTests/DictationVendorProbeTests.swift` | Seam: the meeting recorder's assertions go with it; test names keep Portavoz's wording |
| `Tests/DictationSessionTests/DictationModelBaselineTests.swift` | `Tests/PortavozAppTests/DictationModelBaselineTests.swift` | Seam: an explicit scratch `LocalModelStore`, optionally filled by `SECRETEO_DICTATION_BASELINE_INSTALL`, its manifest fields, and `PrivateJSONWriter` |
| `Tests/DictationSessionTests/DictationControllerModelProbe.swift` | `Tests/PortavozAppTests/DictationControllerModelProbe.swift` | Seam: imports `LiveSpeech`, and names the real stop tail, which the repository check asks of every hand-built session; its comment says where the proposed text goes. Later: it stops a session still preparing on silent input; its defaults live in a scratch directory |
| `Tests/DictationSessionTests/DictationControllerModelProbeTests.swift` | `Tests/PortavozAppTests/DictationControllerModelProbeTests.swift` | Seam: imports `SpeechCore` and `LiveSpeech` |
| `Tests/DictationSessionTests/DictationControllerPCMSource.swift` | `Tests/PortavozAppTests/DictationControllerPCMSource.swift` | Seam: imports `SpeechCore` |
| `Tests/DictationSessionTests/DictationControllerModelTests.swift` | `Tests/PortavozAppTests/DictationControllerModelTests.swift` | Seam: the same scratch store as the baseline, its manifest fields, `PrivateJSONWriter`, and receipt schema 2 keeps each row's proposed text, refusing an output inside the repository. Fixes: a cold load that outlives a cancelled cell runs on and the next cell joins it, load time counts only time inside requests, and reuse and fresh requests follow the phases the controller recorded, as the validator reads them |
| `Tests/DictationSessionTests/DictationFootprintObservation.swift` | `Tests/PortavozAppTests/DictationFootprintObservation.swift` | Renames |
| `Tests/DictationSessionTests/DictationModelComparisonTests.swift` | `Tests/PortavozAppTests/DictationModelComparisonTests.swift` | Seam: a scratch `LocalModelStore`, `ModelManifest`, its manifest revision, and `PrivateJSONWriter` |
| `Tests/DictationSessionTests/ResourceProbeUsage.swift` | `Sources/portavoz-app/ResourceRunProbe.swift` | Extract: the usage sample, thermal state, power source and the two errors it throws |
| `Tests/DictationSessionTests/ResourceProbeDiskCapacity.swift` | `Sources/portavoz-app/ResourceProbeDiskCapacity.swift` | Renames |
| `Tests/DictationSessionTests/OwnProcessResourceUsage.swift` | `Sources/PlatformKit/OwnProcessResourceUsage.swift` | Renames |
| `Tests/DictationSessionTests/Support/PrivateJSONWriter.swift` | `Sources/portavoz-cli/CLIPrivateJSONWriter.swift` | Extract: the generic writer, renamed `PrivateJSONWriter`, without the commitment-link wrappers, and always closes its descriptor |

## Repository bootstrap

Adapted from `johnny4young/portavoz@cffa87bb36f800108bd8e366bbaa153e2c9ec88f`.

| Secreteo path | Portavoz path | Change |
|---|---|---|
| `.swiftlint.yml` | `.swiftlint.yml` | Lints `Apps` and `Sources`; drops Portavoz identifier exceptions |
| `.github/dependabot.yml` | `.github/dependabot.yml` | Comment reworded |
| `.github/pull_request_template.md` | `.github/pull_request_template.md` | New structure, with the checklist kept |
| `.github/ISSUE_TEMPLATE/*` | `.github/ISSUE_TEMPLATE/*` | Dictation areas |
| `CODE_OF_CONDUCT.md` | `CODE_OF_CONDUCT.md` | Reports through GitHub; no email |
| `CONTRIBUTING.md` | `CONTRIBUTING.md` | Module rules removed |
| `SECURITY.md` | `SECURITY.md` | Dictation commitments; no email |
| `scripts/verify-ci-toolchain.sh` | `scripts/verify-ci-toolchain.sh` | None |
| `scripts/run-ci-swiftlint.sh` | `scripts/run-ci-swiftlint.sh` | Runs SwiftLint's image pinned by digest instead of a downloaded binary |
| `scripts/install-ci-xcodegen.sh` | `scripts/install-ci-xcodegen.sh` | None |
| `scripts/check-repository-hygiene.sh` | `scripts/check-repository-hygiene.sh` | Keeps tracked-file, ticket and action-pin checks; adds identifier ratchet, license, attribution, accent-bar and Node checks. Legacy tooling, including public dictation fixture checks, runs explicitly in CI and release verification after the Bash/Node repository gate |

## Shell

| Secreteo path | Source | Change |
|---|---|---|
| `scripts/fetch-sparkle.sh` | `johnny4young/gancho`, `scripts/fetch-sparkle.sh` (MIT, same author) | Comments |

## Spikes

| Secreteo path | Source | Change |
|---|---|---|
| `spikes/tcc-adhoc/grant.py` | `johnny4young/gancho`, `scripts/prepare-hosted-handoff-permissions.py` (MIT, same author) | One app, `cdhash` requirements only |

## Other projects compared

Portavoz's dictation sources were compared with [Megaphone](https://github.com/Kuberwastaken/megaphone) (MIT, Copyright Kuber Mehta and Zach Latta) at `5a9136b3`. None of its distinctive types appear in Portavoz, and the 77 long lines the two share are generic SwiftUI, AppKit and Foundation calls. This comparison cannot detect a rewrite. No Megaphone code is knowingly imported, so its notices are not included. If any derivation is found, both copyright lines go in the derived file and in the notices.

## Ownership protocol peers

The [ownership protocol](specs/ownership-protocol.md) has to recognize Portavoz builds that do not cooperate, so it needs these values:

| Value | Portavoz |
|---|---|
| Release identifier | `app.portavoz.mac` |
| Dev identifier | `app.portavoz.mac.dev` |
| Preference key | `globalDictationEnabled`, off when absent |

## Identifier ratchet

These source-app identifiers are rejected everywhere except this file, the notices and `Sources/DictationSession/KnownDictationPeers.swift`, which the protocol needs:

`app.portavoz`, `PORTAVOZ_`, `PVDesign`, `"PVOZ"`, `0x5056_4F5A`, `Apuntador`, `CloudKit`, `PortavozSourceCommit`, `portavozLocalized`, `portavoz-ui-tests`, `Application Support/Portavoz`.

## Release tooling

Adapted from `johnny4young/gancho@d747c028ffb5af4a9430bc43d63f581520a03458`.

| Secreteo path | Gancho path | Change |
|---|---|---|
| `.github/workflows/release.yml` | `.github/workflows/release.yml` | Separates signing from write access; publishes once the approved package passes; no provisioning profile |
| `.github/workflows/update-cask.yml` | `.github/workflows/update-cask.yml` | Runs on publish or when the release job asks, refuses a draft, then verifies what users get |
| `.github/workflows/pages.yml` | `.github/workflows/pages.yml` | Node from `.nvmrc`; no site script |
| `scripts/package-release.sh`, `scripts/sign-app.sh` | `scripts/package-macos-dmg.sh` | Adds the dry-run mode; signs before notarizing with no ignored failures |
| `scripts/generate-appcast.sh` | `scripts/generate-appcast.sh` | Embeds notes; the requirement checks moved to `scripts/verify_appcast.py` |
| `scripts/update-homebrew-tap.sh` | `scripts/update-homebrew-tap.sh` | Cask only; fails without a key; pins GitHub's host key |

## CI tooling

Adapted from `johnny4young/portavoz@5dfa7e24414d0328f25b80e10f4b39de134e1619` (MIT, same author).

| Secreteo path | Portavoz path | Change |
|---|---|---|
| `scripts/run_xctest_pool.mjs` | `scripts/run_xctest_pool.mjs` | Optional nightly allowlist file; homonymous classes across modules run in separate batches |
| `scripts/run-swift-tests.sh` | `scripts/run-swift-tests.sh` | Drops the web fixture and Python filter; uses `--disable-xctest` for Swift Testing |
| `scripts/ci_swift_source_stamps.py` | `scripts/ci_swift_source_stamps.py` | Inventories `Sources`, `Tests`, `Package.swift` and `Package.resolved` |
| `scripts/ci_swift_cache_key.mjs` | `scripts/ci_swift_cache_key.mjs` | Single `unit` lane; keeps `manifest_prefix` separate so a changed `Package.swift` never restores |
