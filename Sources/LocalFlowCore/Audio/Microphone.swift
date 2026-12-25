/// A microphone, as far as choosing one needs to know it.
package struct Microphone: Equatable, Sendable {
    package enum Connection: Sendable { case builtIn, bluetooth, other }

    package let id: String
    package let connection: Connection

    package init(id: String, connection: Connection) {
        self.id = id
        self.connection = connection
    }

    /// The system's choice, except that a Bluetooth headset gives way to the Mac's own microphone.
    ///
    /// Opening a headset's microphone gives silence for most of a second, which loses the first
    /// words, and lowers the quality of whatever is playing.
    package static func pick(
        systemDefault: Microphone?, from all: [Microphone], preferHeadset: Bool, isLidClosed: Bool
    ) -> Microphone? {
        guard systemDefault?.connection == .bluetooth, !preferHeadset, !isLidClosed else { return systemDefault }
        return all.first { $0.connection == .builtIn } ?? systemDefault
    }
}
