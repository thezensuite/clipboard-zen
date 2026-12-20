import History
import SwiftUI
import XCTest
import ZenSnapshots
import ZenSystem
@testable import ClipboardModule

final class PanelTests: XCTestCase {
    @MainActor
    func testDemoPinRoundTripNeverOpensHistoryOrStartsAReader() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var opened = false
        var readerStarted = false
        let model = Model(defaults: nil, demo: true, openVault: { _, _ in opened = true; return nil },
                          makeReader: { readerStarted = true; return ClipboardReader(board) })
        model.start()
        var sample = Clip(.text, "Sample", source: "Fixture")
        sample.pinned = true
        model.history.items = [sample]
        model.filter = "Pinned"
        model.pin(sample)
        XCTAssertNil(model.current)
        XCTAssertNil(model.deletion)
        model.showAllClips()
        XCTAssertEqual(model.current?.pinAction, "Pin")
        model.pin(try XCTUnwrap(model.current))
        XCTAssertEqual(model.current?.pinAction, "Unpin")
        XCTAssertFalse(model.recording)
        XCTAssertFalse(opened)
        XCTAssertFalse(readerStarted)
    }

    @MainActor
    func testEmptyPickerGuidesRecordingAndReturnToAll() throws {
        let model = Model(defaults: nil, openVault: { _, _ in nil })
        XCTAssertEqual(model.recordingStatus, "Recording off")
        XCTAssertTrue(model.emptyHint.contains("Save clipboard history"))
        try render(ClipPicker(model: model), "empty-off", false)
        for filter in ["Pinned", Kind.text.rawValue] {
            model.filter = filter
            XCTAssertTrue(model.filtering)
            XCTAssertEqual(model.emptyHint, "Try another search or filter.")
            model.showAllClips()
            XCTAssertFalse(model.filtering)
            XCTAssertFalse(model.capture)
        }
        model.capture = true
        XCTAssertEqual(model.emptyHint, "Copy something to get started.")
        model.pause(until: .distantFuture)
        XCTAssertTrue(model.emptyHint.contains("Resume"))
        model.history.items = [Clip(.text, "Sample", source: "Fixture")]
        model.query = "missing"
        model.filter = "Pinned"
        XCTAssertTrue(model.results.isEmpty)
        try render(ClipPicker(model: model), "empty-filter", true)
        model.showAllClips()
        XCTAssertEqual(model.current?.text, "Sample")
        XCTAssertEqual(model.recordingStatus, "Recording paused")
    }

    @MainActor
    func testPinActionTracksSelectionAndPinnedFilter() throws {
        let model = Model(defaults: nil, openVault: { _, _ in nil })
        let clip = Clip(.text, "Sample", source: "Fixture")
        model.history.items = [clip]
        XCTAssertEqual(model.current?.pinAction, "Pin")
        model.pin(clip)
        XCTAssertEqual(model.current?.pinAction, "Unpin")
        model.filter = "Pinned"
        XCTAssertEqual(model.current?.pinAction, "Unpin")
        model.pin(try XCTUnwrap(model.current))
        XCTAssertNil(model.current)
        model.filter = "All"
        XCTAssertEqual(model.current?.pinAction, "Pin")
    }

    @MainActor
    func testIncompleteImageNoticeWithPauseAndPreview() throws {
        let model = Model(defaults: nil, openVault: { _, _ in nil })
        var copy = Clip(.image, "Image", source: "Fixture")
        copy.imageCheckIncomplete = true
        model.history.items = [copy]
        model.capture = true
        for dark in [false, true] {
            try render(ClipPicker(model: model), "incomplete-image", dark)
        }
        model.pause(until: .distantFuture)
        model.preview = true
        try render(ClipPicker(model: model), "incomplete-paused", false)
    }

    @MainActor
    func testReviewAndPausedViewsWithSyntheticClips() throws {
        let model = Model(defaults: nil, openVault: { _, _ in nil })
        let services = ZenServices(previewLogin: .off, trusted: false, updates: .unavailable)
        var pinned = Clip(.text, "Older sample", source: "Fixture")
        pinned.pinned = true
        pinned.date = Date().addingTimeInterval(-86400 * 10)
        model.history.items = [pinned, Clip(.text, "New sample", source: "Fixture")]
        model.capture = true
        model.pause(until: .distantFuture)
        model.pasteAction = .paste("Sample Editor")
        for dark in [false, true] {
            try render(ClipPicker(model: model), "paused", dark)
            model.pin(pinned)
            XCTAssertTrue(model.deletion?.isUnpin == true)
            try render(ClipPicker(model: model), "unpin", dark)
            model.deletion = nil
            model.apply(.clear(includePins: false))
            try render(Settings(model: model, services: services, initial: .secondary, applicationName: { _ in nil }),
                       "clear-unpinned", dark)
            model.deletion = nil
        }
    }

    @MainActor
    func testFinderImagePreview() throws {
        let model = Model(defaults: nil)
        let receipt = VStack {
            Text("MARKET").font(.title.bold())
            Divider()
            Text("Blueberries").font(.headline)
            Text("Total  $6.00")
        }.padding().frame(width: 160, height: 160).background(Color.white).foregroundStyle(.black)
        var clip = Clip(.files, "Receipt.png", source: "Finder",
                        paths: [URL(fileURLWithPath: "/Samples/Receipt.png")])
        clip.indexImageText("Blueberries", fileThumbnail: try ZenSnapshot.render(receipt, dark: false))
        model.history.items = [clip]
        model.capture = true
        model.query = "blueberries"
        model.filter = "Images"
        model.preview = true
        for dark in [false, true] {
            try render(ClipPicker(model: model), "finder-image", dark)
        }
    }

    @MainActor
    private func render<V: View>(_ view: V, _ name: String, _ dark: Bool) throws {
        let data = try ZenSnapshot.render(view, dark: dark)
        XCTAssertNotNil(NSImage(data: data))
        if let path = ProcessInfo.processInfo.environment["ZEN_SNAPSHOT_OUTPUT"], !path.isEmpty {
            let output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try data.write(to: output.appendingPathComponent(name + (dark ? "-dark.png" : "-light.png")))
        }
    }
}
