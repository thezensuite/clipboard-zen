import ZenUI
import SwiftUI
import History

extension Clip {
    var pinAction: String { pinned ? "Unpin" : "Pin" }
}

struct Symbol: View {
    let clip: Clip
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clip.bundle) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "doc.on.clipboard").font(.title2)
        }
    }
}

struct ClipPicker: View {
    @ObservedObject var model: Model
    @FocusState var focus: Bool
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search clipboard", text: $model.query)
                        .textFieldStyle(.plain).font(.system(size: 17)).focused($focus)
                        .onChange(of: model.query) { model.selected = nil }
                    if !model.query.isEmpty {
                        Button { model.query = ""; focus = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.help("Clear search")
                    }
                    ZenSettingsButton(action: model.settings)
                }.padding(.horizontal, 10).frame(height: 34)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                Picker("Filter", selection: $model.filter) {
                    ForEach(["All"] + Kind.allCases.map(\.rawValue) + ["Pinned"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of: model.filter) { model.selected = nil; focus = true }
                if !model.message.isEmpty {
                    Button(model.message, action: model.settings).foregroundStyle(.orange)
                } else if model.pauseUntil != nil {
                    Button(model.recordingStatus + " · Resume", action: model.resume).foregroundStyle(.orange)
                } else if let pending = model.pendingImage {
                    HStack(spacing: 10) {
                        Text(pending.fileCount > 1 ? "Checking \(pending.fileCount) files…" :
                             pending.fileCount == 1 ? "Checking file…" : "Checking image…")
                            .foregroundStyle(.secondary)
                        Button("Skip Copy") { model.skipPendingImage(pending.id) }
                            .buttonStyle(.bordered)
                            .help("Keep this entire copy out of history without changing the clipboard.")
                    }.id(pending.id)
                } else if model.checkingCopy {
                    Text("Checking new copy…").foregroundStyle(.secondary)
                } else if !model.capture && !model.demo {
                    Button(model.recordingStatus + " · Open settings", action: model.settings).foregroundStyle(.orange)
                }
                if let warning = model.imageWarning {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(warning).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if model.recording {
                            Button("Pause") { model.pause(until: .distantFuture) }
                                .buttonStyle(.bordered).accessibilityLabel("Pause recording")
                                .help("Pause until resumed")
                        }
                    }
                }
                if !model.pickerError.isEmpty {
                    Button(model.pickerError) { model.pickerError = "" }.foregroundStyle(.orange)
                }
                let clips = model.results
                let active = model.selected.flatMap { id in clips.first { $0.id == id } } ?? clips.first
                if clips.isEmpty {
                    ContentUnavailableView {
                        Label(model.filtering ? "No results" : "No clips yet", systemImage: "doc.on.clipboard")
                    } description: {
                        Text(model.emptyHint)
                    } actions: {
                        if model.filtering {
                            Button("Show All") {
                                model.showAllClips()
                                focus = true
                            }.buttonStyle(.bordered)
                        }
                    }.frame(maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(Array(clips.enumerated()), id: \.element.id) { i, clip in
                                    row(clip, i, active?.id == clip.id).id(clip.id)
                                }
                            }
                        }.onChange(of: active?.id) { if let id = active?.id { proxy.scrollTo(id) } }
                    }
                }
                Divider()
                HStack {
                    Label(model.pasteAction.title, systemImage: "return")
                        .lineLimit(1).truncationMode(.tail).help(model.pasteAction.title)
                    Spacer()
                    Button { model.preview.toggle(); model.resize() } label: {
                        Label(model.preview ? "Hide" : "Preview", systemImage: model.query.isEmpty ? "space" : "arrow.right.to.line")
                    }
                    Spacer()
                    Text("⌘P  \(active?.pinAction ?? "Pin")    ⌘⌫  Delete")
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 5)
            }.padding(14).frame(width: 416)
            if model.preview {
                Divider()
                if let clip = model.current {
                    ClipDetail(clip: clip).frame(width: 314).id(clip.id)
                } else { Text("Nothing selected").frame(width: 314) }
            }
        }.frame(height: 438).zenPanelStyle().buttonStyle(.plain)
            .disabled(model.deletion != nil)
            .overlay {
                if let review = model.deletion, review.isUnpin {
                    Review(model: model, review: review).frame(width: 320)
                }
            }
            .onChange(of: model.current?.id) { model.pickerError = "" }
            .onAppear { focus = true }
    }

    func row(_ clip: Clip, _ index: Int, _ active: Bool) -> some View {
        HStack(spacing: 9) {
            Button { model.choose(clip, false) } label: {
                HStack(spacing: 9) {
                    if let data = clip.thumbnail, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Symbol(clip: clip).frame(width: 30, height: 30)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(clip.text.prefix(150)).replacingOccurrences(of: "\n", with: " ")).lineLimit(1)
                        HStack(spacing: 4) {
                            Text(clip.source).lineLimit(1)
                            Text("·")
                            Text(clip.date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if clip.imageCheckIncomplete == true {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange).accessibilityLabel("Image check incomplete")
                            .help("Some image text couldn’t be read.")
                    }
                    if index < 9 { Text("⌘\(index + 1)").monospacedDigit().foregroundStyle(.secondary) }
                }.contentShape(Rectangle())
            }
            Button { model.pin(clip) } label: {
                Image(systemName: clip.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(clip.pinned ? Color.orange : Color.secondary)
            }.accessibilityLabel(clip.pinAction).help(clip.pinAction)
        }.padding(.horizontal, 10).frame(height: 46)
            .background(active ? Color.accentColor.opacity(0.21) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .onHover { if $0 { model.selected = clip.id } }
            .contextMenu {
                Button(model.pasteAction.title) { model.choose(clip, false) }
                if case .paste = model.pasteAction, clip.kind == .text || clip.kind == .link { Button("Paste as Plain Text") { model.choose(clip, true) } }
                Button("Delete", role: .destructive) { model.remove(clip) }
            }
    }
}

private struct ClipDetail: View {
    let clip: Clip
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Symbol(clip: clip).frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.source).font(.headline)
                    Text(clip.date.formatted()).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if clip.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
            }
            Group {
                if clip.kind == .image, let data = clip.data, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    ScrollView {
                        if clip.kind == .files {
                            if let data = clip.fileThumbnail, let image = NSImage(data: data) {
                                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 160)
                            }
                            ForEach(clip.paths, id: \.self) { url in
                                Label(url.path, systemImage: "doc").frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            Text(verbatim: clip.text).lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Text(clip.kind.rawValue)
                Spacer()
                if clip.kind == .image { Text(clip.text) }
                else if clip.kind == .files { Text("\(clip.paths.count) selected") }
                else { Text("\(clip.text.count) characters") }
            }.font(.callout).foregroundStyle(.secondary)
        }.padding(16)
    }
}
