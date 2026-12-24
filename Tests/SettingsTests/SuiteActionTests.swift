import XCTest
@testable import ClipboardModule

final class SuiteActionTests: XCTestCase {
    @MainActor func testOnlyVerifiedSuiteActionsSignalTheHost() async {
        let center = NotificationCenter()
        let received = expectation(description: "one verified action")
        received.assertForOverFulfill = true
        let observer = center.addObserver(forName: Notification.Name("com.thezensuite.usage.v1"),
                                          object: nil, queue: nil) { notification in
            let result = notification.object as? NSDictionary
            XCTAssertEqual(result?.count, 2)
            XCTAssertEqual(result?["tool"] as? String, "ClipboardZen")
            XCTAssertEqual(result?["completed"] as? Bool, true)
            received.fulfill()
        }
        defer { center.removeObserver(observer) }
        SuiteAction.completed(false, bundle: "com.thezensuite.ZenSuite", center: center)
        SuiteAction.completed(true, bundle: "com.thezensuite.ClipboardZen", center: center)
        SuiteAction.completed(true, bundle: "com.thezensuite.ZenSuite", center: center)
        await fulfillment(of: [received], timeout: 1)
    }
}
