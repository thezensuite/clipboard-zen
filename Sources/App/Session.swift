import ZenModule
import ZenCompatibility
import ZenSystem
import ZenUI
import SwiftUI
import Carbon
import History

final class Panel: ZenPanel {
    var demo = false
    var onDismiss: () -> Void = {}
    override func orderOut(_ sender: Any?) {
        onDismiss()
        super.orderOut(sender)
    }
    override func resignKey() {
        super.resignKey()
        if !demo { orderOut(nil) }
    }
}

@MainActor
final class Delegate: NSObject, ZenSession {
    let model: Model
    let context: ZenModuleContext
    private var services: ZenServices { context.services }
    private var demo: Bool { model.demo }
    private var handler: ZenHotKeyHandler?
    private var monitor: Any?
    private var timer: Timer?
    private var active = false
    private let feedback = Feedback()
    private var generation = 0
    private let product = ClipboardModule.product

    init(context: ZenModuleContext) {
        self.context = context
        let fixture = context.standalone && CommandLine.arguments.contains("--demo")
        model = Model(defaults: fixture ? nil : context.defaults, storageID: context.storageID, demo: fixture)
    }

    var item: NSStatusItem!
    var panel: Panel!
    var window: NSWindow?
    var target: PasteTarget?
    var hot: ZenShortcut?
    var anchor = NSPoint.zero

    func start() {
        if !demo && !context.services.isPreview { SuiteAction.start() }
        active = true
        if context.standalone {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            ZenStatusMenu.configure(item, product: product, fallback: "doc.on.doc.fill",
                                    target: self, action: #selector(clicked))
        }
        panel = Panel()
        panel.demo = demo
        panel.onDismiss = { [weak model] in
            if model?.deletion?.isUnpin == true { model?.deletion = nil }
        }
        panel.isFloatingPanel = true
        if !demo { panel.sharingType = .none }
        model.choose = { [weak self] in self?.choose($0, plain: $1) }
        model.settings = { [weak self] in self?.settings() }
        model.resize = { [weak self] in self?.resize() }
        model.refreshShortcut = { [weak self] in self?.register() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.key($0) == true ? nil : $0 }
        if demo {
            seed()
            toggle()
            return
        }
        handler = ZenHotKeyHandler(signature: 0x5A454E56) { [weak self] id in
            guard id == 1 else { return }
            DispatchQueue.main.async { [weak self] in self?.toggle() }
        }
        register()
        model.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in self?.model.poll() }
        if context.standalone && (!model.capture || model.shortcutError) { settings() }
    }

    func register() {
        hot = nil
        model.shortcutError = false
        guard (0...2).contains(model.shortcut), !demo else { return }
        let mods = [cmdKey | shiftKey, cmdKey | optionKey, controlKey | optionKey][model.shortcut]
        if handler != nil {
            hot = ZenShortcut(keyCode: kVK_ANSI_V, modifiers: UInt32(mods), signature: 0x5A454E56)
        }
        model.shortcutError = hot == nil
    }

    @objc private func pauseTenMinutes() { model.pause(until: Date().addingTimeInterval(600)) }
    @objc private func pauseIndefinitely() { model.pause(until: .distantFuture) }
    @objc private func resume() { model.resume() }

    @MainActor @objc func clicked() {
        if ZenStatusMenu.isSecondaryClick(NSApp.currentEvent) {
            panel.orderOut(nil)
            let menu = NSMenu()
            if model.recording {
                menu.addItem(withTitle: "Pause for 10 Minutes", action: #selector(pauseTenMinutes), keyEquivalent: "").target = self
                menu.addItem(withTitle: "Pause Until Resumed", action: #selector(pauseIndefinitely), keyEquivalent: "").target = self
            } else if model.pauseUntil != nil {
                menu.addItem(withTitle: model.recordingStatus, action: nil, keyEquivalent: "")
                menu.addItem(withTitle: "Resume Recording", action: #selector(resume), keyEquivalent: "").target = self
            }
            ZenStatusMenu.append(to: menu, product: product, target: self, settings: #selector(settings))
            ZenStatusMenu.present(menu, on: item)
        } else { toggle() }
    }

    @MainActor @objc func settings() {
        generation += 1
        feedback.dismiss()
        model.deletion = nil
        panel.orderOut(nil)
        target = nil
        if let request = context.requestSettings { request(); return }
        window?.close()
        let newWindow = ZenSettingsWindow.make(product: product) {
            settingsView()
        }
        window = newWindow
        ZenSettingsWindow.show(newWindow)
    }

    func toggle() {
        guard active else { return }
        if panel.isVisible { panel.orderOut(nil); return }
        generation += 1
        feedback.dismiss()
        model.pickerError = ""
        model.deletion = nil
        let front = NSWorkspace.shared.frontmostApplication
        if !demo && !model.capture { _ = model.loadHistory(create: false) }
        target = demo ? nil : PasteTarget.capture(front)
        // Collect a copy made since the last timer tick before showing result 1.
        model.poll(from: front)
        model.pasteAction = .resolve(name: front?.localizedName, trusted: !demo && ZenPermissions.live.isTrusted,
                                     windowVerified: target != nil)
        if case .copy = model.pasteAction { target = nil }
        model.query = ""
        model.filter = "All"
        model.selected = nil
        model.preview = false
        anchor = NSEvent.mouseLocation
        panel.contentView = NSHostingView(rootView: ClipPicker(model: model))
        resize()
        panel.makeKeyAndOrderFront(nil)
    }

    func resize() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width: CGFloat = model.preview ? 731 : 416
        let x = model.center || demo ? area.midX - width/2 : anchor.x - 32
        let y = model.center || demo ? area.midY - 219 : anchor.y - 452
        panel.setFrame(NSRect(x: max(area.minX, min(x, area.maxX - width)),
                              y: max(area.minY, min(y, area.maxY - 438)), width: width, height: 438), display: true)
    }

    @MainActor func key(_ e: NSEvent) -> Bool {
        guard panel.isKeyWindow, (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if model.deletion?.isUnpin == true {
            if e.keyCode == 53 { model.deletion = nil; return true }
            return e.keyCode != 48 && e.keyCode != 49
        }
        let flags = e.modifierFlags.intersection([.command,.option,.shift,.control])
        if flags == .command {
            let s = e.charactersIgnoringModifiers ?? ""
            if let n = Int(s), n > 0, n <= model.results.count { choose(model.results[n-1], plain: false) }
            else if e.keyCode == kVK_ANSI_P, let clip = model.current { model.pin(clip) }
            else if e.keyCode == 51, let clip = model.current { model.remove(clip) }
            else if ZenStatusMenu.isSettingsShortcut(e) { settings() }
            else { return false }
            return true
        }
        guard flags.isEmpty || (flags == .shift && e.keyCode == 36) else { return false }
        switch e.keyCode {
        case 53: panel.orderOut(nil)
        case 125: model.step(1)
        case 126: model.step(-1)
        case 48 where !model.query.isEmpty, 49 where model.query.isEmpty: model.preview.toggle(); resize()
        case 36, 76:
            if let clip = model.current { choose(clip, plain: flags == .shift) }
        default: return false
        }
        return true
    }

    func choose(_ clip: Clip, plain: Bool) {
        guard !demo else { panel.orderOut(nil); return }
        guard model.deletion == nil else { return }
        if let error = Board.writeFailure(clip, to: .general, plain: plain) {
            model.pickerError = error
            return
        }
        SuiteAction.completed(active && !context.services.isPreview)
        let count = NSPasteboard.general.changeCount
        panel.orderOut(nil)
        guard let destination = target else {
            if case .copy(let reason) = model.pasteAction { feedback.show(reason, near: panel.frame) }
            return
        }
        target = nil
        paste(destination, count, attempts: 14, generation: generation)
    }

    private func paste(_ destination: PasteTarget, _ count: Int, attempts: Int, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
            guard let self, self.active, self.generation == generation, !self.panel.isVisible else { return }
            let app = destination.app
            let decision = PasteDecision.evaluate(
                attempts: attempts, clipboardMatches: { NSPasteboard.general.changeCount == count },
                active: { app.isActive },
                modifiersHeld: { !NSEvent.modifierFlags.intersection([.shift, .option, .control, .command]).isEmpty },
                trusted: { ZenPermissions.live.isTrusted }, focused: { destination.windowStillFocused })
            switch decision {
            case .wait:
                self.paste(destination, count, attempts: attempts - 1, generation: generation)
            case .cancel(let reason):
                self.feedback.show(reason, near: self.panel.frame)
            case .send:
                let key = CGKeyCode(kVK_ANSI_V)
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
                    self.feedback.show(.eventFailure, near: self.panel.frame)
                    return
                }
                for event in [down, up] {
                    event.flags = .maskCommand
                    event.postToPid(app.processIdentifier)
                }
            }
        }
    }

    func presentFeature() { toggle() }

    func settingsView() -> AnyView {
        context.settings(Settings(model: model, services: services))
    }

    func stop() async {
        SuiteAction.stop()
        active = false
        feedback.dismiss()
        timer?.invalidate()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hot = nil
        handler = nil
        target = nil
        window?.close()
        window = nil
        panel.orderOut(nil)
        panel.contentView = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        model.finish()
    }

    func seed() {
        let samples: [(String, String, String, Kind)] = [
            ("Agenda for the design review", "Notes", "com.apple.Notes", .text),
            ("https://developer.apple.com/swift/", "Safari", "com.apple.Safari", .link),
            ("swift test --parallel", "Terminal", "com.apple.Terminal", .text),
            ("Let’s meet at 3:30 tomorrow.", "Messages", "com.apple.MobileSMS", .text),
            ("Project brief.pdf", "Finder", "com.apple.finder", .files),
            ("Confirm the meeting time", "Mail", "com.apple.mail", .text)]
        for (i,s) in samples.enumerated() {
            var c = Clip(s.3, s.0, source: s.1, bundle: s.2)
            c.date = Date().addingTimeInterval(-Double(i+1)*180)
            c.pinned = i == 0
            model.history.items.append(c)
        }
    }
}
