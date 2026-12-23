import Foundation

/// Snapshot of where the user is typing, captured at dictation start.
package struct TextContext: Sendable {
    package let appName: String?
    package let bundleID: String?
    package let windowTitle: String?
    package let beforeText: String
    package let selectedText: String
    package let afterText: String
    package let isSecureField: Bool

    package var category: AppCategory { AppCategory.classify(bundleID: bundleID, windowTitle: windowTitle) }

    package init(
        appName: String?, bundleID: String?, windowTitle: String?,
        beforeText: String, selectedText: String, afterText: String, isSecureField: Bool
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.beforeText = beforeText
        self.selectedText = selectedText
        self.afterText = afterText
        self.isSecureField = isSecureField
    }

    package static let empty = TextContext(
        appName: nil, bundleID: nil, windowTitle: nil,
        beforeText: "", selectedText: "", afterText: "", isSecureField: false)
}
