import Foundation

// This process-local signal carries no item, window or user information.
@MainActor
enum SuiteAction {
    private static let signal = Notification.Name("com.thezensuite.usage.v1")

    static func completed(_ verified: Bool, bundle: String? = Bundle.main.bundleIdentifier,
                          center: NotificationCenter = .default) {
        guard verified, bundle == "com.thezensuite.ZenSuite" else { return }
        let result: NSMutableDictionary = ["tool": "ClipboardZen", "completed": true]
        center.post(name: signal, object: result)
    }
}
