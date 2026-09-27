import Foundation

protocol Notifier {
    func post(title: String, body: String, identifier: String)
    func remove(identifier: String)
}

extension Notifier {
    /// `criticalCandidate` marks an alarm that would qualify for the critical level if the
    /// entitlement is ever granted. Defaulted here rather than added to the requirement so the
    /// doubles used in tests and the app's no-op notifier keep compiling unchanged.
    func post(
        title: String,
        body: String,
        identifier: String,
        criticalCandidate: Bool
    ) {
        post(title: title, body: body, identifier: identifier)
    }
}
