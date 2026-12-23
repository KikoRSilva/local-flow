import os

package enum Log {
    package static let app = Logger(subsystem: "com.kikorsilva.localflow", category: "app")
    package static let audio = Logger(subsystem: "com.kikorsilva.localflow", category: "audio")
    package static let hotkey = Logger(subsystem: "com.kikorsilva.localflow", category: "hotkey")
    package static let pipeline = Logger(subsystem: "com.kikorsilva.localflow", category: "pipeline")
}
