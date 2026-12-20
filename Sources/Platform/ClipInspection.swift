import Foundation
import History

extension Clip {
    var requiresBackgroundCheck: Bool {
        kind == .image || bytes > 16 * 1024 ||
            (kind == .files && bundle == "com.apple.finder" && FinderImage.accepts(paths))
    }

    var hasSensitiveText: Bool {
        if SensitiveContent.matches(text) || paths.contains(where: { SensitiveContent.matches($0.path) }) {
            return true
        }
        // RTF may include a link destination absent from the plain-text representation.
        if kind == .text || kind == .link, let data {
            return SensitiveContent.matches(String(decoding: data, as: UTF8.self))
        }
        return false
    }
}

enum ClipInspection {
    case sensitive
    case indexed(String, Data?, incomplete: Bool = false)
    case unavailable
    case original

    func apply(to clip: inout Clip) {
        switch self {
        case let .indexed(text, thumbnail, incomplete):
            clip.indexImageText(text, fileThumbnail: thumbnail)
            clip.imageCheckIncomplete = incomplete ? true : nil
        case .unavailable:
            clip.imageCheckIncomplete = true
        case .original, .sensitive:
            break
        }
    }

    // Nonisolated async work keeps Vision, disk reads and large strings off the main actor.
    static func inspect(_ clip: Clip, filtering: Bool, imageText: ImageText) async -> Self {
        if filtering && clip.hasSensitiveText { return .sensitive }
        guard !Task.isCancelled else { return .original }
        if clip.kind == .files && clip.bundle == "com.apple.finder" {
            return await FinderImage.index(clip.paths, filtering: filtering, imageText: imageText)
        }
        guard clip.kind == .image, let data = clip.data else { return .original }
        guard let scan = await imageText.scan(data) else {
            return Task.isCancelled ? .original : .unavailable
        }
        if filtering && SensitiveContent.matches(scan.text) { return .sensitive }
        return .indexed(scan.text, nil, incomplete: scan.incomplete)
    }
}
