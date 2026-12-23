package struct PendingWork: Equatable, Sendable {
    package let range: Range<Int>
    package let raw: String
    package let before: String
}

/// The transcribed pieces of one dictation and which of them are cleaned.
package struct PieceList: Sendable {
    package init() {}
    package var pending: PendingWork? { fatalError("not implemented") }
    package var rawText: String { fatalError("not implemented") }
    package var text: String { fatalError("not implemented") }
    package func appending(raw: String) -> PieceList { fatalError("not implemented") }
    package func cleaned(_ range: Range<Int>, as text: String) -> PieceList { fatalError("not implemented") }
}

package enum SelfCorrection {
    package static func startsWithCorrection(_ text: String) -> Bool { fatalError("not implemented") }
}
