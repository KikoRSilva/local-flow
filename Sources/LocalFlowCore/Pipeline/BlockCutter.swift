/// Finds where a long recording can be split at pauses.
package struct BlockCutter: Sendable {
    package init(minBlockSeconds: Double = 15, pauseSeconds: Double = 0.6, silenceRMS: Float = 0.004) {}
    package var nextBlockStart: Int { fatalError("not implemented") }
    package func consuming(_ samples: [Float]) -> (cutter: BlockCutter, blocks: [Range<Int>]) { fatalError("not implemented") }
}
