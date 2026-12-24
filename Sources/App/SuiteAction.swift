import Foundation
import ZenProductEvents

// The legacy process-local signal is used only without direct product events.
@MainActor
enum SuiteAction {
    private static let client = ZenAnalytics.configured(.ClipboardZen)
    private static var active = false

    static func start() {
        active = true
        client?.launched()
    }

    static func stop() { active = false }

    private static let signal = Notification.Name("com.thezensuite.usage.v1")

    static func completed(_ verified: Bool, bundle: String? = Bundle.main.bundleIdentifier,
                          center: NotificationCenter = .default) {
        guard verified else { return }
        if let client {
            if active { client.completed() }
            return
        }
        guard bundle == "com.thezensuite.ZenSuite" else { return }
        let result: NSMutableDictionary = ["tool": "ClipboardZen", "completed": true]
        center.post(name: signal, object: result)
    }
}
