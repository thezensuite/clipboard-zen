import AppKit
import SwiftUI
import History

final class Model: ObservableObject {
    let demo: Bool
    private let storageID: String?
    private var finished = false
    private let defaults: UserDefaults?
    @Published var capture: Bool {
        didSet { if !demo && !finished { defaults?.set(capture, forKey: "capture") } }
    }
    @Published var days: Int {
        didSet { if !demo && !finished { defaults?.set(days, forKey: "days") } }
    }
    @Published var limit: Int {
        didSet { if !demo && !finished { defaults?.set(limit, forKey: "limit") } }
    }
    @Published var size: Int {
        didSet { if !demo && !finished { defaults?.set(size, forKey: "size") } }
    }
    @Published var center: Bool {
        didSet { if !demo && !finished { defaults?.set(center, forKey: "center") } }
    }
    @Published var shortcut: Int {
        didSet { if !demo && !finished { defaults?.set(shortcut, forKey: "shortcut") } }
    }
    @Published var ignoreSensitiveContent: Bool {
        didSet {
            guard !demo, !finished else { return }
            defaults?.set(ignoreSensitiveContent, forKey: "ignoreSensitiveContent")
            // Recheck any work started without filtering before adding search metadata.
            if ignoreSensitiveContent && !oldValue {
                stopInspection()
                inspectNextCopy()
            }
        }
    }
    @Published var excluded: String {
        didSet { if !demo && !finished { defaults?.set(excluded, forKey: "excluded") } }
    }
    @Published var history = History()
    @Published var query = ""
    @Published var filter = "All"
    @Published var selected: UUID?
    @Published var preview = false
    @Published var message = ""
    @Published var shortcutError = false
    @Published var limitError = ""
    @Published var deletion: DeletionReview?
    @Published var pasteAction = PasteAction.copy(.noWindow)
    @Published var pickerError = ""
    @Published private(set) var pauseUntil: Date? {
        didSet { if !demo && !finished { defaults?.set(pauseUntil, forKey: "pauseUntil") } }
    }
    var mayHaveUnloadedHistory: Bool { vault == nil && defaults?.object(forKey: "capture") != nil }
    var recording: Bool { capture && pauseUntil == nil }
    var imageWarning: String? {
        guard history.items.contains(where: { $0.imageCheckIncomplete == true }) else { return nil }
        return ignoreSensitiveContent
            ? "Some saved images couldn’t be fully checked. Search and sensitive text detection may miss content."
            : "Some saved images couldn’t be fully read. Image search may miss results."
    }
    var recordingStatus: String {
        guard let until = pauseUntil else { return capture ? "Recording locally" : "Recording off" }
        if until == .distantFuture { return "Recording paused" }
        return "Paused until " + until.formatted(date: .omitted, time: .shortened)
    }
    private let openVault: (String?, Bool) throws -> Vault?
    private let makeReader: () -> ClipboardReader
    var refreshShortcut: () -> Void = {}
    var choose: (Clip, Bool) -> Void = { _,_ in }
    var settings: () -> Void = {}
    var resize: () -> Void = {}
    var excludedIDs: [String] { excluded.split(separator: ",").map(String.init) }
    var results: [Clip] {
        history.items.filter { clip in
            let included = filter == "All" || filter == clip.kind.rawValue || (filter == "Pinned" && clip.pinned)
                || (filter == Kind.image.rawValue && clip.fileThumbnail != nil)
            return included && clip.matches(query)
        }
    }
    var current: Clip? { results.first { $0.id == selected } ?? results.first }
    var filtering: Bool { !query.isEmpty || filter != "All" }
    var emptyHint: String {
        if filtering { return "Try another search or filter." }
        if recording && checkingCopy { return "Copies stay out of history until their checks finish." }
        if recording { return "Copy something to get started." }
        if pauseUntil != nil { return "New copies are not being saved. Choose Resume to start again." }
        if demo || !message.isEmpty { return "New copies are not being saved." }
        return "New copies are not being saved. To start, turn on Save clipboard history in Settings."
    }
    func showAllClips() {
        query = ""
        filter = "All"
        selected = nil
    }
    private var vault: Vault?
    private var reader: ClipboardReader?
    private var saveTimer: Timer?
    private let imageText: ImageText
    // Unchecked copies are never part of History, even for a forced save or a pin.
    private var pendingChecks: [Clip] = [] {
        didSet {
            if oldValue.isEmpty != pendingChecks.isEmpty { checkingCopy = !pendingChecks.isEmpty }
            let next = pendingChecks.first { $0.kind == .image || $0.kind == .files }
            if pendingImage?.id != next?.id {
                pendingImage = next.map { PendingImage(id: $0.id, fileCount: $0.paths.count) }
            }
        }
    }
    struct PendingImage {
        let id: UUID
        let fileCount: Int
    }
    @Published private(set) var pendingImage: PendingImage?
    @Published private(set) var checkingCopy = false
    private enum Worker { case text, media }
    private var inspections: [Worker: (id: UUID, task: Task<Void, Never>)] = [:]
    // Never open paths from old archives just because the user launches the app.
    private var pendingFiles = Set<UUID>()
    private var failedImages = Set<UUID>()
    private var lastPrune = Date()

    // Passing nil gives offscreen fixtures the first-launch values without touching user preferences.
    init(defaults: UserDefaults? = .standard, storageID: String? = Bundle.main.bundleIdentifier,
         demo: Bool = false,
         openVault: @escaping (String?, Bool) throws -> Vault? = Vault.open,
         recognize: ImageText.Reader? = nil,
         makeReader: @escaping () -> ClipboardReader = { ClipboardReader(.general) }) {
        self.imageText = recognize.map { ImageText(primary: $0) } ?? .live
        self.openVault = openVault
        self.makeReader = makeReader
        self.demo = demo
        self.storageID = storageID
        self.defaults = defaults
        let enabled = defaults?.object(forKey: "capture") as? Bool ?? false
        capture = enabled
        pauseUntil = enabled ? defaults?.object(forKey: "pauseUntil") as? Date : nil
        days = defaults?.object(forKey: "days") as? Int ?? 7
        limit = defaults?.object(forKey: "limit") as? Int ?? 200
        size = defaults?.object(forKey: "size") as? Int ?? 50
        center = defaults?.object(forKey: "center") as? Bool ?? false
        shortcut = defaults?.object(forKey: "shortcut") as? Int ?? 0
        ignoreSensitiveContent = defaults?.object(forKey: "ignoreSensitiveContent") as? Bool ?? true
        excluded = defaults?.object(forKey: "excluded") as? String ??
            "com.apple.Passwords,com.apple.keychainaccess,com.agilebits.onepassword7,com.1password.1password,com.bitwarden.desktop"
    }

    func loadHistory(create: Bool) -> Bool {
        guard !finished, !demo else { return false }
        guard vault == nil else { return true }
        do {
            guard let v = try openVault(storageID, create) else { return !create }
            history = try v.load()
            vault = v
            message = ""
            return true
        } catch {
            reader = nil
            capture = false
            pauseUntil = nil
            message = "Cannot open local history. Check Keychain access and try again."
            return false
        }
    }

    func start(now: Date = Date()) {
        guard !finished, !demo, capture else { return }
        if let until = pauseUntil, until <= now { pauseUntil = nil }
        if recording { reader = makeReader() }
        if loadHistory(create: true) { commit() }
    }

    func setRecording(_ enabled: Bool) {
        guard !finished, !demo else { return }
        reader = nil
        pauseUntil = nil
        capture = enabled
        if !enabled { discardPendingCopies() }
        if enabled { message = ""; start() }
    }

    func pause(until: Date) {
        guard !finished, !demo, recording else { return }
        reader = nil
        pauseUntil = until
        stopInspection()
    }

    func resume() {
        guard !finished, !demo, capture, pauseUntil != nil else { return }
        // Start with the current change count so the last paused copy is never imported.
        reader = makeReader()
        pauseUntil = nil
        inspectNextCopy()
    }

    func poll(from source: NSRunningApplication? = nil) {
        poll(now: Date()) {
            let app = source ?? NSWorkspace.shared.frontmostApplication
            return (app?.localizedName, app?.bundleIdentifier)
        }
    }

    func poll(now: Date, source: () -> (String?, String?)) {
        guard !finished, !demo, capture, vault != nil else { return }
        if now.timeIntervalSince(lastPrune) > 3600 { commit() }
        if let until = pauseUntil {
            if now >= until { resume() }
            return
        }
        let (name, bundle) = source()
        guard let clip = reader?.take(source: name, bundle: bundle, excluded: excludedIDs) else { return }
        // A newer copy of a file supersedes any pending read of the same path.
        if clip.kind == .files {
            cancelPendingFiles(at: clip.paths)
        }
        if ignoreSensitiveContent {
            if clip.requiresBackgroundCheck {
                pendingChecks.append(clip)
                trimPendingChecks()
                inspectNextCopy()
                return
            }
            if clip.hasSensitiveText { return }
        }
        history.insert(clip)
        if clip.kind == .files, let id = history.items.first?.id {
            stopInspection(id)
            pendingFiles.remove(id)
            if clip.bundle == "com.apple.finder" { pendingFiles.insert(id) }
        }
        commit()
    }

    func commit() {
        guard !finished else { return }
        let now = Date()
        history.trim(to: limits, now: now)
        persistTrimmed(now: now)
    }

    func persistTrimmed(now: Date) {
        lastPrune = now
        guard vault != nil else { return }
        trimPendingChecks()
        for (id, _) in inspections.values where !pendingChecks.contains(where: { $0.id == id })
            && !history.items.contains(where: { $0.id == id }) { stopInspection(id) }
        if !pendingFiles.isEmpty { pendingFiles.formIntersection(history.items.map(\.id)) }
        if !failedImages.isEmpty { failedImages.formIntersection(history.items.map(\.id)) }
        saveTimer?.invalidate()
        if history.items.isEmpty {
            save()
            vault?.flush()
        } else {
            scheduleSave(after: 0.45)
        }
        inspectNextCopy()
    }

    private func scheduleSave(after delay: TimeInterval) {
        saveTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.save() }
    }

    private func stopInspection(_ id: UUID? = nil) {
        for (worker, active) in inspections where id == nil || active.id == id {
            inspections[worker] = nil
            active.task.cancel()
        }
    }

    // The button targets the copy it displayed, even if a check finishes during a click.
    func skipPendingImage(_ id: UUID) {
        guard recording, !finished, pendingImage?.id == id else { return }
        stopInspection(id)
        pendingChecks.removeAll { $0.id == id }
        inspectNextCopy()
    }

    func discardPendingCopies() {
        stopInspection()
        pendingFiles.removeAll()
        pendingChecks.removeAll()
    }

    private func cancelPendingFiles(at paths: [URL]) {
        if let id = inspections[.media]?.id, pendingChecks.contains(where: { $0.id == id && $0.paths == paths }) {
            stopInspection(id)
        }
        pendingChecks.removeAll { $0.paths == paths }
    }

    private func trimPendingChecks() {
        guard !pendingChecks.isEmpty else { return }
        var bytes = pendingChecks.reduce(0) { $0 + $1.bytes }
        while bytes > limits.bytes || pendingChecks.count > limits.count {
            let dropped = pendingChecks.removeFirst()
            stopInspection(dropped.id)
            bytes -= dropped.bytes
        }
    }

    // Keep one text check moving even if Vision is slow. Both workers share the
    // pending count and byte limits, and only checked copies enter History.
    private func inspectNextCopy() {
        guard recording, !finished, !demo, vault != nil else { return }
        if inspections[.text] == nil,
           let text = pendingChecks.first(where: { $0.kind == .text || $0.kind == .link }) {
            inspect(text, worker: .text, pending: true)
        }
        guard inspections[.media] == nil else { return }
        let pending = pendingChecks.first { $0.id == pendingImage?.id }
        guard let clip = pending ?? history.items.first(where: {
            pendingFiles.contains($0.id) ||
                ($0.kind == .image && $0.imageText == nil && $0.data != nil && !failedImages.contains($0.id))
        }) else { return }
        inspect(clip, worker: .media, pending: pending != nil)
    }

    private func inspect(_ clip: Clip, worker: Worker, pending: Bool) {
        let id = clip.id
        let filtering = pending || ignoreSensitiveContent
        let task = Task(priority: .utility) { @MainActor [weak self, imageText] in
            guard !Task.isCancelled else { return }
            let result = await ClipInspection.inspect(clip, filtering: filtering, imageText: imageText)
            guard let self, !Task.isCancelled, self.inspections[worker]?.id == id else { return }
            self.pendingFiles.remove(id)
            self.inspections[worker] = nil
            defer { self.inspectNextCopy() }
            if pending {
                self.pendingChecks.removeAll { $0.id == id }
                if case .sensitive = result { return }
                var ready = clip
                result.apply(to: &ready)
                self.keepSelection()
                self.history.insert(ready)
                if ready.kind == .image, ready.imageText == nil, let saved = self.history.items.first {
                    self.failedImages.insert(saved.id)
                }
                self.commit()
                return
            }
            // Never delete existing history on upgrade. Suppress sensitive backfill only.
            guard let i = self.history.items.firstIndex(where: { $0.id == id }) else { return }
            if case .indexed = result {
                self.keepSelection()
            } else {
                if clip.kind == .image { self.failedImages.insert(id) }
                guard case .unavailable = result else { return }
            }
            result.apply(to: &self.history.items[i])
            if self.saveTimer?.isValid != true { self.scheduleSave(after: 5) }
        }
        inspections[worker] = (id, task)
    }

    private func keepSelection() {
        // A background result must not change the target of Return during a search.
        if selected == nil, !query.isEmpty || filter == Kind.image.rawValue {
            selected = current?.id
        }
    }

    func save() {
        vault?.save(history) { [weak self] in
            guard self?.finished == false else { return }
            self?.setRecording(false)
            self?.message = "Saving failed. Recording paused. Check disk space."
        }
    }
    func finish() {
        finished = true
        discardPendingCopies()
        reader = nil
        if saveTimer?.isValid == true { save() }
        saveTimer?.invalidate()
        saveTimer = nil
        vault?.flush()
        vault = nil
        deletion = nil
        history = History()
        query = ""
        selected = nil
        refreshShortcut = {}
        settings = {}
        choose = { _, _ in }
        resize = {}
    }
    func pin(_ clip: Clip) {
        guard !finished, deletion == nil else { return }
        guard let i = history.items.firstIndex(where: { $0.id == clip.id }) else { return }
        // Demo clips exist only in memory. Never open history or change retention for them.
        if demo {
            history.items[i].pinned.toggle()
            selected = clip.id
            return
        }
        if history.items[i].pinned { apply(.unpin(clip.id)); return }
        history.items[i].pinned = true
        selected = clip.id
        commit()
    }
    func remove(_ clip: Clip) {
        guard deletion == nil else { return }
        limitError = ""
        if clip.kind == .files { cancelPendingFiles(at: clip.paths) }
        history.items.removeAll { $0.id == clip.id }
        selected = nil
        commit()
    }
    func step(_ delta: Int) {
        let list = results
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == selected } ?? 0
        selected = list[(i + delta + list.count) % list.count].id
    }
    func addExcluded() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
           !excludedIDs.contains(id) { excluded += (excluded.isEmpty ? "" : ",") + id }
    }
}
