import AppKit
import CryptoKit
import History
import XCTest
@testable import ClipboardModule

final class RecordingTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let domain = "RecordingTests." + UUID().uuidString
    let key = SymmetricKey(size: .bits256)
    let board = NSPasteboard.withUniqueName()
    var readerStarts = 0
    var defaults: UserDefaults { UserDefaults(suiteName: domain)! }

    override func tearDown() {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: root)
    }

    func newModel() -> Model {
        Model(defaults: defaults, storageID: BundleMigration.current, openVault: { [self] id, _ in
            try Vault(root: root, bundle: XCTUnwrap(id)) { _, _ in key }
        }, makeReader: { [self] in
            readerStarts += 1
            return ClipboardReader(board)
        })
    }

    func copy(_ text: String) {
        board.clearContents()
        XCTAssertTrue(board.setString(text, forType: .string))
    }

    func testReopeningClipboardZenArchiveDoesNotEnableRecording() throws {
        let standaloneID = "com.thezensuite.ClipboardZen"
        let before = try Vault(root: root, bundle: standaloneID) { _, _ in key }
        var archive = History()
        var item = Clip(.text, "Synthetic pin", source: "Fixture")
        item.pinned = true
        archive.insert(item)
        let sealed = try archive.sealed(key: key)
        try sealed.write(to: before.location)
        defaults.setPersistentDomain(["capture": false, "excluded": "fixture.private",
                                      "shortcut": 3, "days": 30], forName: domain)
        let reopened = Model(defaults: defaults, storageID: BundleMigration.current, openVault: { [self] id, create in
            XCTAssertFalse(create)
            return try Vault(root: root, bundle: XCTUnwrap(id)) { service, mayCreate in
                XCTAssertEqual(service, standaloneID)
                XCTAssertFalse(mayCreate)
                return key
            }
        }, makeReader: { [self] in XCTFail("Recording is off"); return ClipboardReader(board) })
        reopened.start()
        XCTAssertFalse(reopened.recording)
        XCTAssertEqual(reopened.excludedIDs, ["fixture.private"])
        XCTAssertEqual(reopened.shortcut, 3)
        XCTAssertEqual(reopened.days, 30)
        XCTAssertTrue(reopened.loadHistory(create: false))
        XCTAssertEqual(reopened.history.items.filter(\.pinned).map(\.id), [item.id])
        reopened.finish()
        XCTAssertEqual(try Data(contentsOf: before.location), sealed)
    }

    func testEmptyHistoryPromptTracksCaptureAndFirstCopy() {
        let model = newModel()
        defer { model.finish() }
        model.start()
        XCTAssertTrue(model.emptyHint.contains("Save clipboard history"))
        XCTAssertEqual(readerStarts, 0)
        model.setRecording(true)
        XCTAssertEqual(model.emptyHint, "Copy something to get started.")
        model.pause(until: .distantFuture)
        copy("Skipped")
        XCTAssertTrue(model.emptyHint.contains("Resume"))
        model.resume()
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertNil(model.current)
        copy("First sample")
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertEqual(model.current?.text, "First sample")
        model.filter = "Pinned"
        XCTAssertNil(model.current)
        model.showAllClips()
        XCTAssertEqual(model.current?.text, "First sample")
    }

    func testTimedPauseSurvivesRestartAndSkipsPausedCopies() throws {
        let now = Date()
        let model = newModel()
        model.start()
        XCTAssertEqual(readerStarts, 0)
        copy("Before")
        model.setRecording(true)
        model.poll(now: now) { ("Editor", "test.editor") }
        XCTAssertTrue(model.history.items.isEmpty)
        copy("First")
        model.poll(now: now) { ("Editor", "test.editor") }
        model.pause(until: now.addingTimeInterval(600))
        copy("Private")
        model.poll(now: now.addingTimeInterval(599)) { XCTFail(); return (nil, nil) }
        model.finish()
        let second = newModel()
        defer { second.finish() }
        second.start(now: now.addingTimeInterval(599))
        XCTAssertFalse(second.recording)
        XCTAssertEqual(second.history.items.map(\.text), ["First"])
        XCTAssertEqual(readerStarts, 1)
        second.poll(now: now.addingTimeInterval(600)) { XCTFail(); return (nil, nil) }
        XCTAssertTrue(second.recording)
        second.poll(now: now.addingTimeInterval(601)) { ("Editor", "test.editor") }
        XCTAssertEqual(second.history.items.map(\.text), ["First"])
        XCTAssertEqual(readerStarts, 2)
        copy("Next")
        second.poll(now: now.addingTimeInterval(602)) { ("Editor", "test.editor") }
        XCTAssertEqual(second.history.items.map(\.text), ["Next", "First"])
        XCTAssertNil(defaults.object(forKey: "pauseUntil"))
    }

    func testManualPauseAndTurningOffCannotAutoResume() {
        let model = newModel()
        defer { model.finish() }
        model.setRecording(true)
        model.pause(until: .distantFuture)
        copy("Ignored")
        model.poll(now: Date().addingTimeInterval(86400)) { XCTFail(); return (nil, nil) }
        XCTAssertFalse(model.recording)
        model.resume()
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertTrue(model.history.items.isEmpty)
        model.pause(until: Date())
        model.setRecording(false)
        model.resume()
        model.poll(now: Date()) { XCTFail(); return (nil, nil) }
        XCTAssertFalse(model.recording)
        XCTAssertNil(defaults.object(forKey: "pauseUntil"))
        XCTAssertEqual(readerStarts, 2)
    }

    func testUpgradeWithRecordingOffPreservesPinsAndExclusionsAcrossRestart() throws {
        let old = "legacy." + UUID().uuidString
        defer { defaults.removePersistentDomain(forName: old) }
        defaults.setPersistentDomain(["capture": false, "excluded": "test.private", "days": 30,
                                      "shortcut": 2], forName: old)
        BundleMigration.run(defaults: defaults, source: old, target: domain)
        let vault = try Vault(root: root, bundle: BundleMigration.previous) { _, _ in key }
        var clips = History()
        var pin = Clip(.text, "Keep", source: "Fixture")
        pin.pinned = true
        pin.date = .distantPast
        clips.insert(pin)
        clips.insert(Clip(.text, "Recent", source: "Fixture"))
        try clips.sealed(key: key).write(to: vault.location)
        let model = newModel()
        model.start()
        XCTAssertFalse(model.capture)
        XCTAssertEqual(model.excludedIDs, ["test.private"])
        XCTAssertEqual(model.days, 30)
        XCTAssertEqual(model.shortcut, 2)
        model.apply(.clear(includePins: false))
        XCTAssertEqual(model.deletion?.removed.count, 1)
        XCTAssertEqual(model.history.items.count, 2)
        model.confirmDeletion(try XCTUnwrap(model.deletion))
        model.finish()
        let second = newModel()
        defer { second.finish() }
        XCTAssertTrue(second.loadHistory(create: false))
        XCTAssertEqual(second.history.items.map(\.id), [pin.id])
        XCTAssertTrue(second.history.items.first?.pinned == true)
        XCTAssertFalse(second.recording)
        XCTAssertEqual(readerStarts, 0)
        second.apply(.clear(includePins: true))
        XCTAssertEqual(second.deletion?.pins, 1)
        XCTAssertEqual(try vault.load().items.count, 1)
        second.confirmDeletion(try XCTUnwrap(second.deletion))
        XCTAssertTrue(try vault.load().items.isEmpty)
    }

    func testUpgradeWithRecordingOnKeepsTheLegacyKeyAndOnlyAddsNewCopies() throws {
        let old = "legacy." + UUID().uuidString
        defer { defaults.removePersistentDomain(forName: old) }
        defaults.setPersistentDomain(["capture": true, "excluded": "test.private"], forName: old)
        let vault = try Vault(root: root, bundle: BundleMigration.previous) { _, _ in key }
        var history = History()
        var pin = Clip(.text, "Pinned", source: "Fixture")
        pin.pinned = true
        history.insert(pin)
        try history.sealed(key: key).write(to: vault.location)
        BundleMigration.run(defaults: defaults, source: old, target: domain)
        copy("Before upgrade")
        let model = newModel()
        model.start()
        XCTAssertTrue(model.recording)
        model.poll(now: Date()) { ("Editor", "test.editor") }
        copy("Private")
        model.poll(now: Date()) { ("Private", "test.private") }
        copy("New")
        model.poll(now: Date()) { ("Editor", "test.editor") }
        model.setRecording(false)
        model.finish()
        let persisted = try vault.load()
        XCTAssertEqual(persisted.items.map(\.text), ["Pinned", "New"])
        XCTAssertEqual(persisted.items.first?.id, pin.id)
        BundleMigration.run(defaults: defaults, source: old, target: domain)
        XCTAssertFalse(newModel().capture)
        XCTAssertEqual(defaults.persistentDomain(forName: old)?["capture"] as? Bool, true)
    }

    func testNoArchiveIsCreatedForFirstUseWithoutConsent() {
        let model = Model(defaults: defaults, openVault: { _, create in
            XCTAssertFalse(create)
            return nil
        }, makeReader: { [self] in XCTFail("Unexpected clipboard access"); return ClipboardReader(board) })
        model.start()
        model.apply(.limits(Limits(days: 1, count: 50, megabytes: 20)))
        model.apply(.clear(includePins: true))
        XCTAssertEqual(model.days, 1)
        XCTAssertFalse(model.capture)
        XCTAssertNil(model.deletion)
        model.finish()
    }

    func testLockedArchiveBlocksSettingsAndStaysIntact() throws {
        let vault = try Vault(root: root, bundle: BundleMigration.previous) { _, _ in key }
        let ciphertext = try History().sealed(key: SymmetricKey(size: .bits256))
        try ciphertext.write(to: vault.location)
        let model = newModel()
        model.apply(.limits(Limits(days: 1, count: 50, megabytes: 20)))
        model.apply(.clear(includePins: true))
        XCTAssertFalse(model.message.isEmpty)
        XCTAssertNil(model.deletion)
        XCTAssertEqual(model.days, 7)
        model.finish()
        XCTAssertEqual(try Data(contentsOf: vault.location), ciphertext)
    }
}

extension RecordingTests {
    func testSensitiveFilterIsDefaultOnAndNeverReplacesThePasteboard() throws {
        let model = newModel()
        model.setRecording(true)
        let secret = "https://example.invalid/?token=ghp_" + String(repeating: "a", count: 36)
        copy(secret)
        let revision = board.changeCount
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertEqual(board.changeCount, revision)
        XCTAssertEqual(board.string(forType: .string), secret)
        model.ignoreSensitiveContent = false
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertTrue(model.results.isEmpty)
        copy(secret)
        model.poll(now: Date()) { ("Passwords", "com.apple.Passwords") }
        copy(secret)
        board.setString("1", forType: .init("org.nspasteboard.ConcealedType"))
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertTrue(model.results.isEmpty)
        copy(secret)
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertEqual(model.current?.text, secret)
        model.ignoreSensitiveContent = true
        copy("4242424242424242")
        model.poll(now: Date()) { ("Editor", "test.editor") }
        model.finish()
        let reopened = newModel()
        defer { reopened.finish() }
        reopened.start()
        XCTAssertTrue(reopened.ignoreSensitiveContent)
        XCTAssertEqual(reopened.results.map(\.text), [secret])
    }

    @MainActor
    func testLargeTextChecksPastTheFirstBlockWithoutLosingNewerCopies() async throws {
        let model = newModel()
        defer { model.finish() }
        model.setRecording(true)
        let note = String(repeating: "Synthetic entry\n", count: 4096)
        for value in [note + "4242-4242-4242-4242", note, "Next"] {
            copy(value)
            model.poll(now: Date()) { ("Editor", "test.editor") }
        }
        XCTAssertEqual(model.current?.text, "Next")
        for _ in 0..<500 where model.checkingCopy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.checkingCopy)
        XCTAssertEqual(model.history.items.map(\.text), ["Next", note])
    }

    func testRTFLinkIsCheckedEvenWithHarmlessVisibleText() {
        let model = newModel()
        defer { model.finish() }
        model.setRecording(true)
        copy("Link")
        board.setData(Data(#"{\rtf1{\field{\*\fldinst HYPERLINK "https://example.invalid/4242424242424242"}{\fldrslt Link}}}"#.utf8), forType: .rtf)
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertTrue(model.history.items.isEmpty)
    }
}
