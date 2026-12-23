/// One dictation: owns its blocks, transcripts and cleanup results.
package actor DictationSession {
    package init(
        request: SessionRequest, transcriber: any Transcriber, cleaner: any Cleaner,
        readiness: ModelReadiness, config: SessionConfig = SessionConfig()
    ) {}

    /// Audio in recording order, while the user speaks.
    package func ingest(_ samples: [Float]) { fatalError("not implemented") }
    /// Ends the dictation; `recording` is everything recorded.
    package func finish(_ recording: [Float]) async throws -> SessionResult { fatalError("not implemented") }
    package func cancel() { fatalError("not implemented") }
}
