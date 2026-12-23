/// Owns the single in-flight load of the cleanup model.
package actor ModelReadiness {
    package enum State: Equatable, Sendable { case ready, timedOut, offline }
    package init(cleaner: any Cleaner) {}
    package func prepare(model: String) { fatalError("not implemented") }
    package func wait(model: String, until deadline: ContinuousClock.Instant) async -> State { fatalError("not implemented") }
}
