import SwiftUI
import ZenUI
import ZenSystem
import ZenCompatibility
import History

@MainActor
struct Settings: View {
    @ObservedObject var model: Model
    @ObservedObject var services: ZenServices
    var initial: ZenSection = .primary
    var applicationName: (String) -> String? = { id in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent
    }
    private func binding(_ key: WritableKeyPath<Limits, Int>) -> Binding<Int> {
        Binding(get: { model.limits[keyPath: key] }, set: { value in
            var limits = model.limits
            limits[keyPath: key] = value
            model.apply(.limits(limits))
        })
    }

    var body: some View {
        ZenSettings(tabs: ZenTabs("Clipboard", "Privacy"), services: services, height: 532,
                    accessibilityHint: PasteAction.permissionHint(on: .current),
                    initial: initial) { section in
            VStack(spacing: 0) {
                if !model.message.isEmpty {
                    Text(model.message).foregroundStyle(.orange).padding(.horizontal)
                }
                if !model.limitError.isEmpty && section == .primary {
                    Text(model.limitError).foregroundStyle(.orange).padding(.horizontal)
                }
                if let review = model.deletion, !review.isUnpin {
                    Review(model: model, review: review)
                }
                Form {
                    if section == .secondary { privacy } else { clipboard }
                }.disabled(model.deletion != nil)
            }
        } footer: {
            Label(model.recordingStatus, systemImage: model.recording ? "record.circle" : "pause.circle")
                .foregroundStyle(.secondary)
            if model.pauseUntil != nil {
                Button("Resume", action: model.resume)
            } else if model.capture {
                Menu("Pause") {
                    Button("Pause for 10 Minutes") { model.pause(until: Date().addingTimeInterval(600)) }
                    Button("Pause Until Resumed") { model.pause(until: .distantFuture) }
                }.fixedSize()
            }
        }
            .onDisappear {
                if model.deletion?.isUnpin == false { model.deletion = nil }
            }
            .onChange(of: model.shortcut) { model.refreshShortcut() }
    }

    @ViewBuilder var clipboard: some View {
        Section {
            Toggle(isOn: Binding(get: { model.capture }, set: model.setRecording)) { Label("Save clipboard history", systemImage: "clipboard") }
            Picker(selection: $model.shortcut) {
                Text("⇧⌘V").tag(0)
                Text("⌥⌘V").tag(1)
                Text("⌃⌥V").tag(2)
                Text("Menu bar only").tag(3)
            } label: { Label("Open history", systemImage: "keyboard") }
            if model.shortcutError { Text("Shortcut unavailable. Choose another.").foregroundStyle(.orange) }
            Picker(selection: $model.center) {
                Text("Near pointer").tag(false)
                Text("Screen center").tag(true)
            } label: { Label("Show panel", systemImage: "macwindow") }
        } header: { Text("Clipboard") } footer: {
            ZenHint("Copies stay on this Mac. Unmarked passwords can be saved. Exclude sensitive apps in Privacy before recording.")
        }
        Section {
            Picker(selection: binding(\.days)) {
                ForEach([1, 7, 14, 30, 90], id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days") }
            } label: { Label("Keep for", systemImage: "calendar") }
            Picker(selection: binding(\.count)) {
                ForEach([50, 100, 200, 500], id: \.self) { Text("\($0)") }
            } label: { Label("Recent items", systemImage: "clock") }
            Picker(selection: binding(\.megabytes)) {
                ForEach([20, 50, 100], id: \.self) { Text("\($0) MB") }
            } label: { Label("Content limit", systemImage: "internaldrive") }
        } header: { Text("History") } footer: {
            ZenHint("Pins count toward the size limit only. Reducing limits may delete history.")
        }
    }
    @ViewBuilder var privacy: some View {
        Section {
            Toggle("Ignore sensitive content", isOn: $model.ignoreSensitiveContent)
            if let warning = model.imageWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            ZenHint("Checks new text and images for API keys, private keys and card numbers. Some secrets may still be saved.")
        }
        Section {
            ForEach(model.excludedIDs, id: \.self) { id in
                HStack {
                    Text(applicationName(id) ?? id).lineLimit(1)
                    Spacer()
                    Button { model.excluded = model.excludedIDs.filter { $0 != id }.joined(separator: ",") } label: {
                        Image(systemName: "minus.circle")
                    }.buttonStyle(.plain).accessibilityLabel("Remove " + id)
                }
            }
            Button("Add Application…", action: model.addExcluded)
        } header: { Text("Excluded apps") }
        Section {
            if model.mayHaveUnloadedHistory || model.history.items.contains(where: \.pinned) {
                Button("Clear Unpinned History…") { model.apply(.clear(includePins: false)) }
                    .disabled(!model.mayHaveUnloadedHistory && !model.history.items.contains { !$0.pinned })
            }
            Button("Clear All History…", role: .destructive) { model.apply(.clear(includePins: true)) }
        }
    }
}
