import DictationKit
import Testing

@testable import DictationKit

struct DictationScreenVocabularyTests {
    private static let testLexicon = DictationLexicon { word, spanish in
        if spanish {
            return [
                "archivo", "editar", "ventana", "resumen", "cambios", "nuevo", "proyecto",
                "el", "la", "en", "es", "no", "si", "con", "para", "secreto", "boton"
            ].contains(word)
        }
        return [
            "file", "edit", "window", "welcome", "settings", "overview", "recent", "activity",
            "button", "create", "pull", "request", "review", "summary", "changes", "open",
            "us", "it", "in", "on", "or", "at", "to", "as", "main", "branch", "authorization"
        ].contains(word)
    }

    @Test
    func extractsCamelSnakeAcronymsDotFrameworksAndNonDictionaryNamesInPriorityOrder() {
        let snippets = [
            "file:///Volumes/Workspace/alice/Projects/secreteo/Sources/DictationSession/DictationController.swift",
            "PR #188 · Fix OAuth token refresh in FastAPI & Node.js — Cognosos",
            "OVERVIEW · RECENT ACTIVITY · RBAC · S3 · session_token · 12px · 45ms · v1.4.2",
            "Welcome to Settings — Open Button — Resumen de Cambios"
        ]

        let terms = DictationScreenVocabulary.extractTerms(
            from: snippets, maximumTerms: 24, lexicon: Self.testLexicon)

        #expect(terms.contains("DictationController"))
        #expect(terms.contains("OAuth"))
        #expect(terms.contains("FastAPI"))
        #expect(terms.contains("Node.js"))
        #expect(terms.contains("session_token"))
        #expect(terms.contains("RBAC"))
        #expect(terms.contains("S3"))
        #expect(terms.contains("PR"))
        #expect(terms.contains("Cognosos"))

        // Rejects directory paths, emails/URLs, CSS/UI uppercase headers, dictionary words, units, and versions.
        #expect(!terms.contains("alice"))
        #expect(!terms.contains("Users"))
        #expect(!terms.contains("Projects"))
        #expect(!terms.contains("OVERVIEW"))
        #expect(!terms.contains("RECENT"))
        #expect(!terms.contains("ACTIVITY"))
        #expect(!terms.contains("Welcome"))
        #expect(!terms.contains("Settings"))
        #expect(!terms.contains("Button"))
        #expect(!terms.contains("Resumen"))
        #expect(!terms.contains("Cambios"))
        #expect(!terms.contains("12px"))
        #expect(!terms.contains("45ms"))
        #expect(!terms.contains("v1.4.2"))

        // Structured identifiers rank ahead of plain proper nouns.
        if let controllerIdx = terms.firstIndex(of: "DictationController"),
           let cognososIdx = terms.firstIndex(of: "Cognosos") {
            #expect(controllerIdx < cognososIdx)
        }
    }

    @Test
    func capsExtractedTermsAtTwentyFourAndUpgradesLowerTierDuplicatesToStructuredSpelling() {
        let manyIdentifiers = (1...35).map { "CustomService\($0)Handler" }.joined(separator: " ")
        let snippets = ["Fastapi FastAPI FASTAPI Real-Time Workspace REST RAM Couldn't", manyIdentifiers]

        let terms = DictationScreenVocabulary.extractTerms(
            from: snippets, maximumTerms: 24, lexicon: Self.testLexicon)

        #expect(terms.count == 24)
        let fastMatches = terms.filter { $0.lowercased() == "fastapi" }
        #expect(fastMatches == ["FastAPI"])
        #expect(!terms.contains("Real-Time"))
        #expect(!terms.contains("Workspace"))
        #expect(!terms.contains("REST"))
        #expect(!terms.contains("RAM"))
        #expect(!terms.contains("Couldn't"))
    }

    @Test
    func stripsSecretsEmailsUrlsLongTokensAndSlashKeysBeforeScanning() {
        let longPat = "github_pat_" + String(repeating: "A1b2C3d4", count: 10) + "_TailIdentifier"
        let snippets = [
            "https://internal.example.com/reset?token=AbCdEfGh1234567890&user=john@example.com",
            "postgres://admin@localhost:5432/prod Authorization: Basic dXNlcjpwYXNzd29yZA==",
            "Authorization: bearer MySecretToken Authorization: basic MyBasicPass",
            "aws=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY pat=\(longPat)",
            "contact admin@cognosos.com or Bearer sk-LiveSecretKey998877665544332211 for PostgreSQL"
        ]
        let terms = DictationScreenVocabulary.extractTerms(
            from: snippets, maximumTerms: 24, lexicon: Self.testLexicon)

        #expect(terms == ["PostgreSQL"])
    }

    @Test
    func mergePreservesPersonalVocabularyPrecedenceAndAppliesInNormalizer() {
        let merged = DictationScreenVocabulary.merge(
            personal: ["Fastapi", "Secreteo"],
            screen: ["FastAPI", "Kubernetes", "PostgreSQL"],
            limit: 4)
        #expect(merged == ["Fastapi", "Secreteo", "Kubernetes", "PostgreSQL"])

        let normalized = DictationVocabularyNormalizer.applying(
            merged,
            to: "deploy fastapi and kubernetis with postgre sql on secreteyo",
            lexicon: Self.testLexicon)
        #expect(normalized == "deploy Fastapi and Kubernetes with PostgreSQL on Secreteo")
    }

    @Test
    func recognitionTermsKeepsPersonalVerbatimAndFiltersShortOrNonLatinScreenTokensOutOfDecodeBiasing() {
        let terms = DictationScreenVocabulary.recognitionTerms(
            personal: ["Fastapi", "API", "Node.js", "nodejs"],
            screen: [
                "FastAPI", "PR", "CI", "S3", "SQL", "UI-UX", "CI/CD", "A.W.S.X",
                "東京都庁", "Москва", "A½B²", "Nodejs", "PostgreSQL", "OIDC", "d3.js", "Cognosos"
            ],
            limit: 8)

        // Personal terms stay verbatim; screen terms require Latin script and a >=4-char segment (or vetted .js framework).
        #expect(terms == ["Fastapi", "API", "Node.js", "nodejs", "PostgreSQL", "OIDC", "d3.js", "Cognosos"])
        #expect(DictationScreenVocabulary.recognitionTerms(personal: ["Secreteo"], screen: ["Cognosos"], limit: 0).isEmpty)
    }

    @Test
    func recognitionTermsReservesRoomForScreenTermsWhenPersonalFillsTheLimit() {
        let personal = (1...100).map { "Personal\($0)" }
        let screen = ["Cognosos", "OIDC"]

        let terms = DictationScreenVocabulary.recognitionTerms(personal: personal, screen: screen)

        #expect(terms.count == 100)
        #expect(Array(terms.suffix(2)) == screen)
        #expect(Array(terms.prefix(98)) == Array(personal.prefix(98)))
        #expect(DictationScreenVocabulary.recognitionTerms(personal: personal, screen: []) == personal)

        let flood = (1...40).map { "Screen\($0)Term" }
        let capped = DictationScreenVocabulary.recognitionTerms(personal: personal, screen: flood)
        #expect(capped.count == 100)
        #expect(capped.filter { $0.hasPrefix("Screen") }.count == DictationScreenVocabulary.maximumTerms)
    }
}
