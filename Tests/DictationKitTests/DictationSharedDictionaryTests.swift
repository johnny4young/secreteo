import DictationKit
import Foundation
import Testing

struct DictationSharedDictionaryTests {
    private func date(_ iso: String) -> Date {
        let parsed = DictationSharedDictionary.parseTimestamp(iso)
        precondition(parsed != nil, "Invalid test timestamp \(iso)")
        return parsed!
    }

    @Test
    func roundTripsUTCWithMillisecondPrecision() throws {
        let original = date("2026-05-01T12:34:56.789Z")
        let formatted = DictationSharedDictionary.formatTimestamp(original)
        #expect(formatted == "2026-05-01T12:34:56.789Z")
        #expect(DictationSharedDictionary.parseTimestamp(formatted) == original)

        let next = DictationSharedDictionary.monotonicTimestamp(now: original, after: original)
        #expect(DictationSharedDictionary.formatTimestamp(next) == "2026-05-01T12:34:56.790Z")
    }

    @Test
    func mergeResolvesAddEditDeleteRevivalAndSameMillisecondTombstoneTie() throws {
        let t1 = date("2026-05-01T10:00:00.000Z")
        let t2 = date("2026-05-01T10:00:01.000Z")
        let t3 = date("2026-05-01T10:00:02.000Z")

        let peerA = DictationSharedDictionary(
            vocabulary: [
                .init(term: "fastapi", updatedAt: t1),
                .init(term: "Kubernetes", updatedAt: t2),
                .init(term: "DeletedSameMs", updatedAt: t2, deletedAt: t2),
                .init(term: "Revived", updatedAt: t1, deletedAt: t2)
            ],
            replacements: [
                .init(trigger: "fase api", replacement: "OldAPI", updatedAt: t1),
                .init(trigger: "same ms", replacement: "Drop", updatedAt: t2, deletedAt: t2)
            ])
        let peerB = DictationSharedDictionary(
            vocabulary: [
                .init(term: "FastAPI", updatedAt: t2),
                .init(term: "Kubernetes", updatedAt: t1, deletedAt: t3),
                .init(term: "DeletedSameMs", updatedAt: t2),
                .init(term: "Revived", updatedAt: t3),
                .init(term: "Terraform", updatedAt: t1)
            ],
            replacements: [
                .init(trigger: "Fase API", replacement: "FastAPI", updatedAt: t2),
                .init(trigger: "same ms", replacement: "Keep", updatedAt: t2)
            ])

        let ab = peerA.merging(with: peerB)
        let ba = peerB.merging(with: peerA)
        #expect(ab == ba)

        let vocabByKey = Dictionary(uniqueKeysWithValues: ab.vocabulary.map { ($0.key, $0) })
        #expect(vocabByKey["fastapi"]?.term == "FastAPI")
        #expect(vocabByKey["fastapi"]?.isTombstone == false)
        #expect(vocabByKey["kubernetes"]?.isTombstone == true)
        #expect(vocabByKey["deletedsamems"]?.isTombstone == true)
        #expect(vocabByKey["revived"]?.isTombstone == false)
        #expect(vocabByKey["revived"]?.deletedAt == nil)
        #expect(vocabByKey["terraform"]?.term == "Terraform")

        let rulesByKey = Dictionary(uniqueKeysWithValues: ab.replacements.map { ($0.key, $0) })
        #expect(rulesByKey["fase api"]?.trigger == "Fase API")
        #expect(rulesByKey["fase api"]?.replacement == "FastAPI")
        #expect(rulesByKey["same ms"]?.isTombstone == true)
    }

    @Test
    func equalTimestampLiveEntriesBreakTieDeterministically() {
        let t1 = date("2026-05-01T10:00:00.000Z")
        let peerA = DictationSharedDictionary(
            vocabulary: [.init(term: "fastapi", updatedAt: t1)],
            replacements: [.init(trigger: "k8s", replacement: "K8s", updatedAt: t1)])
        let peerB = DictationSharedDictionary(
            vocabulary: [.init(term: "FastAPI", updatedAt: t1)],
            replacements: [.init(trigger: "k8s", replacement: "Kubernetes", updatedAt: t1)])

        let ab = peerA.merging(with: peerB)
        let ba = peerB.merging(with: peerA)
        #expect(ab == ba)
        #expect(ab.vocabulary.first?.term == "FastAPI")
        #expect(ab.replacements.first?.replacement == "K8s")
    }

    @Test
    func preservesPortavozMetadataAndUnknownEntryFieldsAcrossCasingUpdate() throws {
        let json = """
        {
          "version": 1,
          "vocabulary": [
            {
              "key": "johnny",
              "term": "johnny",
              "updatedAt": "2026-05-01T10:00:00.000Z",
              "metadata": {
                "kind": "person",
                "aliases": ["J", "John"],
                "roleOrNote": "Owner",
                "priority": 3
              },
              "futureField": true
            }
          ],
          "replacements": []
        }
        """
        guard case .document(let remote) = DictationSharedDictionary.decode(Data(json.utf8)) else {
            Issue.record("Expected valid v1 document")
            return
        }
        let localEdit = DictationSharedDictionary(
            vocabulary: [.init(term: "Johnny", updatedAt: date("2026-05-01T10:00:05.000Z"))],
            replacements: [])
        let merged = remote.merging(with: localEdit)
        let encoded = try merged.encode()
        guard case .document(let decoded) = DictationSharedDictionary.decode(encoded) else {
            Issue.record("Expected valid re-encoded document")
            return
        }
        let entry = try #require(decoded.vocabulary.first)
        #expect(entry.term == "Johnny")
        #expect(entry.metadata?["kind"] == .string("person"))
        #expect(entry.metadata?["aliases"] == .array([.string("J"), .string("John")]))
        #expect(entry.metadata?["roleOrNote"] == .string("Owner"))
        #expect(entry.metadata?["priority"] == .integer(3))

        let rawObject = try #require(
            try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let rawVocab = try #require(rawObject["vocabulary"] as? [[String: Any]])
        #expect(rawVocab.first?["futureField"] as? Bool == true)
    }

    @Test
    func prunesTombstonesStrictlyOlderThanNinetyDays() {
        let now = date("2026-08-01T12:00:00.000Z")
        let expired = now.addingTimeInterval(-(90 * 86_400 + 1))
        let boundary = now.addingTimeInterval(-(90 * 86_400))

        let doc = DictationSharedDictionary(
            vocabulary: [
                .init(term: "Expired", updatedAt: expired, deletedAt: expired),
                .init(term: "Boundary", updatedAt: boundary, deletedAt: boundary),
                .init(term: "Live", updatedAt: expired)
            ],
            replacements: [
                .init(trigger: "old rule", replacement: "Old", updatedAt: expired, deletedAt: expired),
                .init(trigger: "keep rule", replacement: "Keep", updatedAt: boundary, deletedAt: boundary)
            ])

        let pruned = doc.pruned(now: now)
        #expect(pruned.vocabulary.map(\.key) == ["boundary", "live"])
        #expect(pruned.replacements.map(\.key) == ["keep rule"])
    }

    @Test
    func replacementTombstonesNeedNoTextAndMergeLikeAnyOther() throws {
        let t1 = date("2026-05-01T10:00:00.000Z")
        let t2 = date("2026-05-01T10:00:01.000Z")
        func rule(_ text: String, _ updatedAt: Date, deletedAt: Date? = nil) -> DictationSharedDictionary {
            DictationSharedDictionary(replacements: [
                .init(trigger: "k8s", replacement: text, updatedAt: updatedAt, deletedAt: deletedAt)
            ])
        }

        // A peer may still hold the text, so writing clears it too.
        let withText = rule("Kubernetes", t1, deletedAt: t2)
        let stored = withText.pruned(now: t2)
        #expect(stored.replacements.map(\.replacement) == [""])
        #expect(DictationSharedDictionary.decode(try stored.encode()) == .document(stored))

        for (other, isTombstone, text) in [
            (withText, true, ""), (rule("Live", t2), true, ""), (rule("Newer", t2.addingTimeInterval(1)), false, "Newer")
        ] {
            let merged = stored.merging(with: other)
            #expect(merged == other.merging(with: stored))
            #expect(merged.replacements.map(\.isTombstone) == [isTombstone])
            #expect(merged.replacements.map(\.replacement) == [text])
        }
    }

    @Test
    func unknownDocumentFieldsSurviveMergingAndRewriting() throws {
        func document(_ json: String) throws -> DictationSharedDictionary {
            guard case .document(let document) = DictationSharedDictionary.decode(Data(json.utf8)) else {
                throw DictationDictionaryBackup.Failure.invalidFormat
            }
            return document
        }
        let lhs = try document(#"{"version":1,"vocabulary":[],"future":{"cursor":7},"both":"b"}"#)
        let rhs = try document(#"{"version":1,"replacements":[],"other":[1,null],"both":"a"}"#)
        let merged = lhs.merging(with: rhs)
        #expect(merged == rhs.merging(with: lhs))

        let data = try merged.pruned(now: date("2026-05-01T10:00:00.000Z")).encode()
        #expect(DictationSharedDictionary.decode(data) == .document(merged))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["version", "vocabulary", "replacements", "future", "other", "both"])
        #expect(object["future"] as? [String: Int] == ["cursor": 7])
        #expect(object["both"] as? String == "a")
    }

    @Test
    func decodesNewerVersionWithoutCorruptErrorAndRejectsMalformedPayloads() {
        let v2 = Data(#"{"version":2,"futureLayout":{"entries":[1,2,3]}}"#.utf8)
        #expect(DictationSharedDictionary.decode(v2) == .newerVersion(2))
        #expect(DictationSharedDictionary.decode(Data(#"{"version":0,"vocabulary":[]}"#.utf8)) == .corrupt)
        #expect(DictationSharedDictionary.decode(Data(#"{"version":1,"unrelated":true}"#.utf8)) == .corrupt)
        #expect(DictationSharedDictionary.decode(Data()) == .corrupt)
        #expect(DictationSharedDictionary.decode(Data("{".utf8)) == .corrupt)
        #expect(DictationSharedDictionary.decode(
            Data(repeating: 0x20, count: DictationSharedDictionary.maximumBytes + 1)) == .corrupt)

        let mismatchedVocab = #"{"version":1,"vocabulary":[{"key":"other","term":"FastAPI","updatedAt":"2026-05-01T10:00:00.000Z"}]}"#
        #expect(DictationSharedDictionary.decode(Data(mismatchedVocab.utf8)) == .corrupt)

        let emptyLiveVocab = #"{"version":1,"vocabulary":[{"key":"","term":"","updatedAt":"2026-05-01T10:00:00.000Z"}]}"#
        #expect(DictationSharedDictionary.decode(Data(emptyLiveVocab.utf8)) == .corrupt)

        let mismatchedRule = #"{"version":1,"replacements":[{"key":"other","trigger":"k8s","replacement":"Kubernetes","updatedAt":"2026-05-01T10:00:00.000Z"}]}"#
        #expect(DictationSharedDictionary.decode(Data(mismatchedRule.utf8)) == .corrupt)

        let emptyLiveRule = #"{"version":1,"replacements":[{"key":"k8s","trigger":"k8s","replacement":"   ","updatedAt":"2026-05-01T10:00:00.000Z"}]}"#
        #expect(DictationSharedDictionary.decode(Data(emptyLiveRule.utf8)) == .corrupt)
    }

    @Test
    func equalTimestampMetadataAndTombstoneTiesAreCommutative() {
        let t1 = date("2026-05-01T10:00:00.000Z")
        let t2 = date("2026-05-01T10:00:01.000Z")
        let t3 = date("2026-05-01T10:00:02.000Z")

        let aTomb = DictationSharedDictionary(vocabulary: [.init(term: "Alpha", updatedAt: t1, deletedAt: t3)])
        let bTomb = DictationSharedDictionary(vocabulary: [.init(term: "Alpha", updatedAt: t2, deletedAt: t3)])
        #expect(aTomb.merging(with: bTomb) == bTomb.merging(with: aTomb))
        #expect(aTomb.merging(with: bTomb).vocabulary.first?.updatedAt == t2)

        let aMeta = DictationSharedDictionary(vocabulary: [
            .init(term: "Alpha", updatedAt: t1, metadata: ["kind": .string("person"), "onlyA": .bool(true)])
        ])
        let bMeta = DictationSharedDictionary(vocabulary: [
            .init(term: "Alpha", updatedAt: t1, metadata: ["kind": .string("product"), "onlyB": .bool(true)])
        ])
        let ab = aMeta.merging(with: bMeta)
        let ba = bMeta.merging(with: aMeta)
        #expect(ab == ba)
        #expect(ab.vocabulary.first?.metadata?["onlyA"] == .bool(true))
        #expect(ab.vocabulary.first?.metadata?["onlyB"] == .bool(true))
    }
}
