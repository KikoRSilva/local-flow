import Foundation
import Testing
@testable import LocalFlowCore

@Suite struct HistoryTests {
    private func file(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")
        try lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func v1(_ text: String) -> String {
        #"{"date":"2026-10-14T12:42:14Z","app":"Notes","bundleID":"com.apple.Notes","rawText":"\#(text)","finalText":"\#(text)","audioSeconds":3.5,"transcribeMs":700,"totalMs":900}"#
    }

    @Test func oldEntryStillLoads() throws {
        let entry = try #require(HistoryStore.recent(limit: 10, from: file([v1("olá")])).first)
        #expect(entry.rawText == "olá" && entry.cleanupMs == nil)
        #expect(entry.whisperModel == nil && entry.cleanupOutcome == nil)
    }

    @Test func newFieldsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")
        HistoryStore.append(HistoryEntry(
            date: Date(timeIntervalSince1970: 1_000), app: nil, bundleID: nil, rawText: "a", finalText: "A",
            audioSeconds: 20, transcribeMs: 1, cleanupMs: 2, totalMs: 3, whisperModel: "m", blocks: 2,
            loadWaitMs: 5, tokensPerSecond: 57.5, slow: true, cleanupOutcome: .timedOut), to: url)
        let entry = try #require(HistoryStore.recent(limit: 1, from: url).first)
        #expect(entry.whisperModel == "m" && entry.blocks == 2 && entry.loadWaitMs == 5)
        #expect(entry.tokensPerSecond == 57.5 && entry.slow == true && entry.cleanupOutcome == .timedOut)
    }

    @Test func recentSkipsBrokenLinesAndKeepsOrder() throws {
        let entries = HistoryStore.recent(limit: 2, from: try file([v1("A"), "{broken", v1("B"), v1("C")]))
        #expect(entries.map(\.rawText) == ["B", "C"])
    }
}
