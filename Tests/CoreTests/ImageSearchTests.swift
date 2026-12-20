import AppKit
import CryptoKit
import History
import Vision
import XCTest
@testable import ClipboardModule

final class ImageSearchTests: XCTestCase {
    private let board = NSPasteboard.withUniqueName()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = SymmetricKey(size: .bits256)

    override func tearDown() {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }

    private func fixture(_ text: String, type: NSBitmapImageRep.FileType = .png) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 960, pixelsHigh: 160,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 960, height: 160).fill()
        (text as NSString).draw(at: NSPoint(x: 36, y: 36), withAttributes: [
            .font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black
        ])
        return try XCTUnwrap(bitmap.representation(using: type, properties: [:]))
    }

    @MainActor
    func testVisionReadsEnglishAndKoreanOnDevice() async throws {
        let korean = "\u{C2A4}\u{D0C0}\u{BC85}\u{C2A4}"
        let card = "4242424242424242"
        for (word, type) in [("PINEAPPLE", NSBitmapImageRep.FileType.png), (korean, .tiff),
                             ("Latte " + korean, .png), (card, .png)] {
            let data = try fixture(word, type: type)
            let text: String?
            do {
                text = try await ImageText.recognize(data)
            } catch {
                // Some virtual Macs cannot run even a stock Vision request. Only skip when
                // that independent control fails on the same input, never on a mismatch.
                do {
                    try VNImageRequestHandler(data: data).perform([VNRecognizeTextRequest()])
                } catch {
                    throw XCTSkip("System Vision control failed on this host: \(error as NSError)")
                }
                throw error
            }
            let compact = try XCTUnwrap(text).filter { !$0.isWhitespace }
            XCTAssertTrue(compact.localizedCaseInsensitiveContains(word.filter { !$0.isWhitespace }))
            if word == card {
                XCTAssertTrue(SensitiveContent.matches(try XCTUnwrap(text)))
            }
            if type == .tiff {
                let url = try localFile("Sample.tiff", data)
                let model = makeModel(recognize: ImageText.recognize)
                defer { model.finish() }
                model.setRecording(true)
                model.query = word
                model.filter = "Images"
                copyFiles([url], into: model)
                try await waitFor { model.current != nil }
                XCTAssertEqual(model.current?.paths, [url])
            }
        }
    }

    private func makeModel(recognize: @escaping (Data) async throws -> String?) -> Model {
        Model(defaults: nil, openVault: { [self] _, _ in
            try Vault(root: root, bundle: "fixture") { _, _ in key }
        }, recognize: recognize, makeReader: { [self] in ClipboardReader(board) })
    }

    @MainActor
    private func waitFor(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.coderValueNotFound) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func testCaptureSearchReplayAndReopenEncryptedImage() async throws {
        let data = try fixture("BLUEBERRY")
        let model = makeModel { input in
            XCTAssertEqual(input, data)
            return "BLUEBERRY"
        }
        model.setRecording(true)
        func copy() {
            board.clearContents()
            XCTAssertTrue(board.setData(data, forType: .png))
            model.poll(now: Date()) { ("Canvas", "test.canvas") }
        }
        copy()
        model.query = "blueberry canvas"
        model.filter = "Images"
        try await waitFor { model.current != nil }
        let image = try XCTUnwrap(model.current)
        XCTAssertEqual(image.kind, .image)
        XCTAssertEqual(image.text, "Image · 960 × 160")
        model.pin(image)
        copy()
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(model.results.map(\.id), [image.id])
        XCTAssertTrue(try XCTUnwrap(model.current).pinned)
        XCTAssertTrue(Board.write(image, to: board, plain: false))
        XCTAssertEqual(board.data(forType: .png), data)
        XCTAssertNil(board.string(forType: .string))
        model.finish()

        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        let archive = try Data(contentsOf: vault.location)
        XCTAssertNil(archive.range(of: Data("BLUEBERRY".utf8)))
        let reopened = makeModel { _ in XCTFail("Already indexed"); return nil }
        defer { reopened.finish() }
        reopened.setRecording(true)
        reopened.query = "blueberry canvas"
        reopened.filter = "Pinned"
        XCTAssertEqual(reopened.current?.id, image.id)
        reopened.setRecording(false)
        reopened.remove(try XCTUnwrap(reopened.current))
        XCTAssertTrue(try vault.load().items.isEmpty)
    }

    @MainActor
    func testBackfillPreservesSelectionAndContentBudgetAndSkipsFailures() async throws {
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        var history = History()
        let existing = Clip(.text, "Sample", source: "Test")
        history.insert(existing)
        history.insert(Clip(.image, "Image", source: "Test", data: Data([1])))
        history.insert(Clip(.image, "Image", source: "Test", data: Data([2])))
        let bytes = history.items.map(\.bytes)
        try history.sealed(key: key).write(to: vault.location)
        let model = makeModel { data in
            guard data == Data([1]) else { throw CocoaError(.featureUnsupported) }
            return "Sample " + String(repeating: "A", count: 9000)
        }
        defer { model.finish() }
        XCTAssertTrue(model.loadHistory(create: false))
        XCTAssertTrue(model.history.items.allSatisfy { $0.imageText == nil })
        model.query = "Sample"
        model.setRecording(true)
        try await waitFor { model.results.count == 2 }
        XCTAssertEqual(model.current?.id, existing.id)
        XCTAssertEqual(model.results.first?.imageText?.count, 4096)
        XCTAssertEqual(model.history.items.map(\.bytes), bytes)
        XCTAssertNil(model.history.items.first?.imageText)
        model.query = "Image Test"
        let fallback = try XCTUnwrap(model.results.first)
        XCTAssertTrue(Board.write(fallback, to: board, plain: false))
        XCTAssertEqual(board.data(forType: .tiff), Data([2]))
    }

    @MainActor
    func testPausingCancelsRecognitionAndResumeRetries() async throws {
        let started = expectation(description: "In progress")
        let cancelled = expectation(description: "Cancelled on pause")
        var attempts = 0
        let model = makeModel { @MainActor _ in
            attempts += 1
            if attempts == 1 {
                started.fulfill()
                do {
                    try await Task.sleep(for: .seconds(10))
                    XCTFail("Request should be cancelled")
                } catch {
                    cancelled.fulfill()
                }
                return "Stale"
            }
            return "Retry"
        }
        defer { model.finish() }
        model.setRecording(true)
        board.clearContents()
        XCTAssertTrue(board.setData(try fixture("Example"), forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        await fulfillment(of: [started], timeout: 3)
        model.pause(until: .distantFuture)
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertNil(model.current?.imageText)
        model.resume()
        try await waitFor { model.current?.imageText == "Retry" }
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testExcludedPausedAndDeletedImagesCannotPublishResults() async throws {
        let started = expectation(description: "Recognition started")
        let completed = expectation(description: "Recognition completed after deletion")
        var release: CheckedContinuation<String?, Never>?
        let model = makeModel { @MainActor _ in
            let result = await withCheckedContinuation { continuation in
                release = continuation
                started.fulfill()
            }
            completed.fulfill()
            return result
        }
        defer { model.finish() }
        model.setRecording(true)
        let data = try fixture("Example")
        func copy(_ bundle: String) {
            board.clearContents()
            XCTAssertTrue(board.setData(data, forType: .png))
            model.poll(now: Date()) { ("Canvas", bundle) }
        }
        model.excluded = "test.private"
        copy("test.private")
        model.pause(until: .distantFuture)
        copy("test.paused")
        model.resume()
        XCTAssertTrue(model.history.items.isEmpty)
        // When filtering is off, the image remains immediately available for deletion.
        model.ignoreSensitiveContent = false
        copy("test.canvas")
        await fulfillment(of: [started], timeout: 3)
        model.remove(try XCTUnwrap(model.current))
        release?.resume(returning: "Discard")
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertTrue(model.history.items.isEmpty)
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        XCTAssertTrue(try vault.load().items.isEmpty)
    }
}

extension ImageSearchTests {
    private func localFile(_ name: String, _ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let resolved = try XCTUnwrap(realpath(root.path, nil))
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func copyFiles(_ files: [URL], into model: Model, bundle: String = "com.apple.finder") {
        board.clearContents()
        XCTAssertTrue(board.writeObjects(files as [NSURL]))
        model.poll(now: Date()) { ("Finder", bundle) }
    }

    @MainActor
    func testFinderImageSharesOneRecordAcrossFiltersAndReplaysAsFile() async throws {
        let pixels = try fixture("LIME")
        let url = try localFile("Receipt.PNG", pixels)
        let model = makeModel { data in
            XCTAssertEqual(data, pixels)
            return "LIME"
        }
        model.setRecording(true)
        copyFiles([url], into: model)
        try await waitFor { !model.checkingCopy }
        let clip = try XCTUnwrap(model.current)
        XCTAssertEqual(clip.kind, .files)
        XCTAssertEqual(clip.paths, [url])
        model.filter = "Images"
        model.query = "receipt lime finder"
        try await waitFor { model.current != nil }
        let indexed = try XCTUnwrap(model.current)
        XCTAssertNil(indexed.data)
        let preview = try XCTUnwrap(indexed.fileThumbnail)
        XCTAssertNotNil(NSImage(data: preview))
        XCTAssertLessThanOrEqual(preview.count, 32768)
        model.pin(indexed)
        for filter in ["Files", "Images", "Pinned", "All"] {
            model.filter = filter
            XCTAssertEqual(model.results.map(\.id), [clip.id])
        }
        XCTAssertTrue(Board.write(indexed, to: board, plain: false))
        XCTAssertEqual(board.readObjects(forClasses: [NSURL.self]) as? [URL], [url])
        XCTAssertNil(board.data(forType: .png))
        model.finish()

        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        let ciphertext = try Data(contentsOf: vault.location)
        XCTAssertNil(ciphertext.range(of: preview))
        XCTAssertNil(ciphertext.range(of: Data("LIME".utf8)))
        try FileManager.default.removeItem(at: url)
        let reopened = makeModel { _ in XCTFail("Must not reopen saved file paths"); return nil }
        defer { reopened.finish() }
        reopened.setRecording(true)
        reopened.filter = "Images"
        reopened.query = "lime"
        let saved = try XCTUnwrap(reopened.current)
        XCTAssertEqual(saved.id, clip.id)
        let count = board.changeCount
        XCTAssertFalse(Board.write(saved, to: board, plain: false))
        XCTAssertEqual(board.changeCount, count)
        reopened.remove(saved)
        XCTAssertTrue(try vault.load().items.isEmpty)
    }

    @MainActor
    func testFinderRecopyReplacesOCRAndKeepsPin() async throws {
        let original = try fixture("Old")
        let url = try localFile("Card.png", original)
        let model = makeModel { $0 == original ? "Old" : "New" }
        defer { model.finish() }
        model.setRecording(true)
        copyFiles([url], into: model)
        try await waitFor { model.current?.imageText == "Old" }
        let first = try XCTUnwrap(model.current)
        model.pin(first)
        try fixture("New").write(to: url, options: .atomic)
        copyFiles([url], into: model)
        try await waitFor { model.current?.imageText == "New" }
        XCTAssertEqual(model.results.map(\.id), [first.id])
        XCTAssertTrue(try XCTUnwrap(model.current).pinned)
        model.query = "Old"
        XCTAssertTrue(model.results.isEmpty)
    }

    @MainActor
    func testFinderImageGroupPreservesAllPathsAndMixedCopiesStayFiles() async throws {
        let first = try fixture("One")
        let a = try localFile("A.png", first)
        let b = try localFile("B.tiff", fixture("Two", type: .tiff))
        let c = try localFile("C.txt", Data("Document".utf8))
        let model = makeModel { $0 == first ? "One" : "Two" }
        defer { model.finish() }
        model.setRecording(true)
        copyFiles([a, b], into: model)
        model.filter = "Images"
        model.query = "one two"
        try await waitFor { model.current != nil }
        let group = try XCTUnwrap(model.current)
        XCTAssertTrue(Board.write(group, to: board, plain: false))
        XCTAssertEqual(board.readObjects(forClasses: [NSURL.self]) as? [URL], [a, b])
        copyFiles([a, c], into: model)
        model.query = ""
        XCTAssertEqual(model.results.map(\.id), [group.id])
        model.filter = "Files"
        XCTAssertEqual(model.results.count, 2)
        XCTAssertFalse(FinderImage.accepts([a, c]))
    }

    func testFinderSkipsCloudPlaceholdersRemoteVolumesAndOversizedFiles() {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 1
        let local = UInt32(MNT_LOCAL)
        XCTAssertTrue(FinderImage.eligible(info, volumeFlags: local))
        XCTAssertFalse(FinderImage.eligible(info, volumeFlags: 0))
        info.st_flags = UInt32(SF_DATALESS)
        XCTAssertFalse(FinderImage.eligible(info, volumeFlags: local))
        info.st_flags = 0
        info.st_size = Int64(Board.maxSize + 1)
        XCTAssertFalse(FinderImage.eligible(info, volumeFlags: local))
    }

    @MainActor
    func testFinderRejectsLinksCorruptAndMissingFilesButKeepsThumbnailOnOCRFailure() async throws {
        let source = try localFile("Original.png", fixture("Example"))
        let link = source.deletingLastPathComponent().appendingPathComponent("Alias.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let corrupt = try localFile("Invalid.jpg", Data("invalid".utf8))
        let missing = source.deletingLastPathComponent().appendingPathComponent("Missing.png")
        for path in [link, corrupt, missing] {
            let reader = ImageText(primary: { _ in XCTFail("Unexpected OCR"); return nil })
            let result = await FinderImage.index([path], filtering: true, imageText: reader)
            guard case .unavailable = result else { return XCTFail("Expected an incomplete check") }
        }
        let unavailable = ImageText(primary: { _ in throw CocoaError(.featureUnsupported) })
        let result = await FinderImage.index([source], filtering: true, imageText: unavailable)
        guard case let .indexed(text, thumbnail, incomplete) = result else { return XCTFail("Missing thumbnail") }
        XCTAssertTrue(incomplete)
        XCTAssertEqual(text, "")
        XCTAssertNotNil(thumbnail)
    }
}

extension ImageSearchTests {
    @MainActor
    func testImageWarningFollowsAffectedCopiesAcrossRestartAndRemoval() async throws {
        let pixels = try fixture("Synthetic sample")
        let path = try localFile("PrivateFixture.png", pixels)
        let model = makeModel { _ in throw CocoaError(.featureUnsupported) }
        model.setRecording(true)
        board.clearContents()
        XCTAssertTrue(board.setData(pixels, forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        try await waitFor { !model.checkingCopy }
        let original = try XCTUnwrap(model.current)
        XCTAssertNil(original.imageText)
        XCTAssertEqual(original.imageCheckIncomplete, true)
        XCTAssertTrue(try XCTUnwrap(model.imageWarning).contains("sensitive"))
        copyFiles([path], into: model)
        try await waitFor { !model.checkingCopy }
        let file = try XCTUnwrap(model.current)
        XCTAssertEqual(file.paths, [path])
        XCTAssertNotNil(file.fileThumbnail)
        XCTAssertEqual(file.imageCheckIncomplete, true)
        XCTAssertFalse(try XCTUnwrap(model.imageWarning).contains(path.lastPathComponent))
        model.pause(until: .distantFuture)
        XCTAssertFalse(model.recording)
        model.finish()

        let reopened = makeModel { _ in XCTFail("Recording is off"); return nil }
        defer { reopened.finish() }
        XCTAssertTrue(reopened.loadHistory(create: false))
        XCTAssertNotNil(reopened.imageWarning)
        reopened.remove(file)
        XCTAssertNotNil(reopened.imageWarning)
        reopened.remove(original)
        XCTAssertNil(reopened.imageWarning)
    }

    @MainActor
    func testFinderPartialFailureKeepsGoodTextAndChecksTheRestOfTheGroup() async throws {
        let first = try fixture("First")
        let a = try localFile("First.png", first)
        let b = try localFile("Second.png", fixture("Second"))
        let model = makeModel { data in
            if data == first { throw CocoaError(.featureUnsupported) }
            return "Garden"
        }
        defer { model.finish() }
        model.setRecording(true)
        copyFiles([a, b], into: model)
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(model.current?.imageText, "Garden")
        XCTAssertNotNil(model.imageWarning)
        let reader = ImageText(primary: { data in
            if data == first { throw CocoaError(.featureUnsupported) }
            return "4242424242424242"
        })
        let sensitive = await FinderImage.index([a, b], filtering: true, imageText: reader)
        guard case .sensitive = sensitive else { return XCTFail("Missed a later sensitive file") }
        copyFiles([b], into: model)
        try await waitFor { !model.checkingCopy }
        XCTAssertNotNil(model.imageWarning)
        model.history.items.filter { $0.paths == [a, b] }.forEach(model.remove)
        XCTAssertNil(model.imageWarning)
    }

    func testLimitedRecognitionStillFiltersAndSearchesBothKindsOfCopy() async throws {
        let data = try fixture("Orchard")
        let file = try localFile("Orchard.png", data)
        let image = Clip(.image, "Image", source: "Test", data: data)
        for text in ["Orchard", "4242424242424242", ""] {
            let reader = ImageText(primary: { _ in throw CocoaError(.featureUnsupported) },
                                   fallback: { _ in text })
            let direct = await ClipInspection.inspect(image, filtering: true, imageText: reader)
            let finder = await FinderImage.index([file], filtering: true, imageText: reader)
            for result in [direct, finder] {
                if text == "4242424242424242" {
                    guard case .sensitive = result else { return XCTFail("A fallback match must still be excluded") }
                } else {
                    guard case let .indexed(value, _, incomplete) = result else { return XCTFail("Missing index") }
                    XCTAssertEqual(value, text)
                    XCTAssertTrue(incomplete)
                }
            }
        }
    }

    func testFastRecognitionDoesNotReplaceAnEmptyScanOrRetryCancellation() async throws {
        let unexpected: ImageText.Reader = { _ in XCTFail("Unexpected second request"); return "wrong" }
        let empty = ImageText(primary: { _ in "" }, fallback: unexpected)
        let result = await empty.scan(Data())
        XCTAssertEqual(result?.text, "")
        XCTAssertEqual(result?.incomplete, false)
        let cancelled = ImageText(primary: { _ in throw CancellationError() }, fallback: unexpected)
        let skipped = await cancelled.scan(Data())
        XCTAssertNil(skipped)
        let unreadable = ImageText(primary: { _ in nil }, fallback: unexpected)
        let invalid = await unreadable.scan(Data())
        XCTAssertNil(invalid)
        let failed = ImageText(primary: { _ in throw CocoaError(.featureUnsupported) },
                               fallback: { _ in throw CocoaError(.featureUnsupported) })
        let missing = await failed.scan(Data())
        XCTAssertNil(missing)
    }

    @MainActor
    func testBlankScanIsNotAnErrorAndSuccessfulRecopyClearsWarning() async throws {
        let pixels = try fixture("Blank")
        let path = try localFile("Sample.png", pixels)
        let model = makeModel { $0 == pixels ? nil : "" }
        defer { model.finish() }
        model.setRecording(true)
        copyFiles([path], into: model)
        try await waitFor { !model.checkingCopy }
        XCTAssertNotNil(model.imageWarning)
        model.pin(try XCTUnwrap(model.current))
        try fixture("Other").write(to: path)
        copyFiles([path], into: model)
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(model.history.items.count, 1)
        XCTAssertEqual(model.current?.pinned, true)
        XCTAssertEqual(model.current?.imageText, "")
        XCTAssertNil(model.imageWarning)
    }

    @MainActor
    func testSensitiveImageNeverEntersPickerOrArchiveEvenDuringForcedSave() async throws {
        let started = expectation(description: "Waiting for recognition")
        var release: CheckedContinuation<String?, Never>?
        let model = makeModel { @MainActor _ in
            await withCheckedContinuation { release = $0; started.fulfill() }
        }
        model.setRecording(true)
        board.clearContents()
        XCTAssertTrue(board.setString("Keep", forType: .string))
        model.poll(now: Date()) { ("Editor", "test.editor") }
        model.pin(try XCTUnwrap(model.current))
        board.clearContents()
        let pixels = try fixture("Sensitive")
        XCTAssertTrue(board.setData(pixels, forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(model.checkingCopy)
        XCTAssertEqual(model.results.map(\.text), ["Keep"])
        model.save()
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        try await waitFor { (try? vault.load().items.count) == 1 }
        XCTAssertEqual(try vault.load().items.map(\.text), ["Keep"])
        release?.resume(returning: String(repeating: "x", count: 5000) + "\n4242 4242 4242 4242")
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(board.data(forType: .png), pixels)
        XCTAssertEqual(model.history.items.map(\.text), ["Keep"])
        model.finish()
        XCTAssertEqual(try vault.load().items.map(\.pinned), [true])
    }

    @MainActor
    func testEntireFinderSelectionCheckedEvenBeyondSearchLimit() async throws {
        let first = try fixture("One")
        let a = try localFile("First.png", first)
        let b = try localFile("Second.png", fixture("Two"))
        let model = makeModel { $0 == first ? String(repeating: "a", count: 5000) : "-----BEGIN EC PRIVATE KEY-----" }
        model.setRecording(true)
        copyFiles([a, b], into: model)
        try await waitFor { !model.checkingCopy }
        XCTAssertTrue(model.history.items.isEmpty)
        XCTAssertEqual(board.readObjects(forClasses: [NSURL.self]) as? [URL], [a, b])
        model.finish()
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        XCTAssertTrue(try vault.load().items.isEmpty)
    }

    @MainActor
    func testOldPinnedImageSurvivesWithoutSensitiveSearchText() async throws {
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        var old = History()
        var pin = Clip(.image, "Image", source: "Test", data: Data([1]))
        pin.pinned = true
        old.insert(pin)
        old.insert(Clip(.image, "Image", source: "Test", data: Data([2])))
        try old.sealed(key: key).write(to: vault.location)
        let model = makeModel { data in data == Data([1]) ? "4242424242424242" : "Public" }
        model.setRecording(true)
        model.query = "Public"
        try await waitFor { model.current != nil }
        model.query = "4242"
        XCTAssertTrue(model.results.isEmpty)
        model.finish()
        let retained = try XCTUnwrap(vault.load().items.first { $0.id == pin.id })
        XCTAssertTrue(retained.pinned)
        XCTAssertNil(retained.imageText)
    }

    @MainActor
    func testTextChecksDoNotWaitForVisionOrExposeSensitiveCopies() async throws {
        var release: CheckedContinuation<String?, Never>?
        let model = makeModel { @MainActor _ in await withCheckedContinuation { release = $0 } }
        defer { release?.resume(returning: nil); model.finish() }
        model.setRecording(true)
        board.clearContents()
        XCTAssertTrue(board.setData(try fixture("First image"), forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        try await waitFor { release != nil }
        XCTAssertEqual(model.pendingImage?.fileCount, 0)
        XCTAssertTrue(model.emptyHint.contains("checks finish"))
        let long = String(repeating: "sample sentence ", count: 1600)
        let link = "https://example.org/" + String(repeating: "a", count: 20000)
        for text in [long, long + "\n4242 4242 4242 4242", link, "Short"] {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
            model.poll(now: Date()) { ("Editor", "test.editor") }
        }
        try await waitFor { model.results.contains { $0.text == link } }
        XCTAssertTrue(model.checkingCopy)
        XCTAssertEqual(model.results.map(\.text), ["Short", link, long])
        model.selected = try XCTUnwrap(model.results.last?.id)
        release?.resume(returning: "First image")
        release = nil
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(model.results.map(\.kind), [.text, .link, .text, .image])
        XCTAssertEqual(model.current?.text, long)
        XCTAssertNil(model.pendingImage)
        XCTAssertEqual(board.string(forType: .string), "Short")
    }

    @MainActor
    func testSkipTargetsOnePendingFinderGroupAndIgnoresLateResults() async throws {
        let first = try localFile("First.png", fixture("First"))
        let other = try localFile("Second.png", fixture("Second"))
        var held: [CheckedContinuation<String?, Never>] = []
        let model = makeModel { @MainActor _ in await withCheckedContinuation { held.append($0) } }
        defer { held.forEach { $0.resume(returning: nil) }; model.finish() }
        model.setRecording(true)
        board.clearContents()
        XCTAssertTrue(board.setString("Keep", forType: .string))
        model.poll(now: Date()) { ("Editor", "test.editor") }
        model.pin(try XCTUnwrap(model.current))
        copyFiles([first, other], into: model)
        try await waitFor { held.count == 1 }
        let group = try XCTUnwrap(model.pendingImage)
        XCTAssertEqual(group.fileCount, 2)
        let later = try fixture("Later")
        board.clearContents()
        XCTAssertTrue(board.setData(later, forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        model.skipPendingImage(group.id)
        try await waitFor { held.count == 2 }
        let next = try XCTUnwrap(model.pendingImage)
        XCTAssertNotEqual(next.id, group.id)
        model.skipPendingImage(group.id)
        held.removeFirst().resume(returning: "Late")
        await Task.yield()
        XCTAssertEqual(model.pendingImage?.id, next.id)
        XCTAssertEqual(model.results.map(\.text), ["Keep"])
        held.removeFirst().resume(returning: "Later")
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(board.data(forType: .png), later)
        XCTAssertNil(model.pendingImage)
        model.finish()
        let vault = try Vault(root: root, bundle: "fixture") { _, _ in key }
        let saved = try vault.load().items
        XCTAssertEqual(saved.map(\.kind), [.text, .image])
        XCTAssertEqual(saved.first?.pinned, true)
        XCTAssertEqual(saved.last?.imageText, "Later")
    }

    @MainActor
    func testDroppingOldestPendingImageKeepsNewTextCheckAndItsBudget() async throws {
        var release: CheckedContinuation<String?, Never>?
        let model = makeModel { @MainActor _ in await withCheckedContinuation { release = $0 } }
        defer { release?.resume(returning: nil); model.finish() }
        model.setRecording(true)
        model.limit = 1
        board.clearContents()
        XCTAssertTrue(board.setData(try fixture("Old"), forType: .png))
        model.poll(now: Date()) { ("Canvas", "test.canvas") }
        try await waitFor { release != nil }
        let long = String(repeating: "new copy ", count: 2400)
        board.clearContents()
        XCTAssertTrue(board.setString(long, forType: .string))
        model.poll(now: Date()) { ("Editor", "test.editor") }
        XCTAssertNil(model.pendingImage)
        release?.resume(returning: "Stale")
        release = nil
        try await waitFor { !model.checkingCopy }
        XCTAssertEqual(model.results.map(\.text), [long])
    }

    @MainActor
    func testClearDiscardsPendingCopyEvenIfOCRFinishesLate() async throws {
        var release: CheckedContinuation<String?, Never>?
        let model = makeModel { @MainActor _ in await withCheckedContinuation { release = $0 } }
        defer { model.finish() }
        model.setRecording(true)
        copyFiles([try localFile("Check.png", fixture("Fixture"))], into: model)
        try await waitFor { release != nil }
        model.apply(.clear(includePins: true))
        release?.resume(returning: "Old")
        await Task.yield()
        XCTAssertFalse(model.checkingCopy)
        XCTAssertTrue(model.history.items.isEmpty)
    }
}
